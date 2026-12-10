/* ---------- persistent session helper (--serve) ---------------------------
 * One helper process in the user's session answering framed requests over its
 * stdin/stdout pipes, instead of a fresh CreateProcessAsUser per op (clipboard
 * reads/writes are frequent; process creation plus the environment token block
 * cost tens of ms each).
 *
 * Request:  u32le mode_len, mode bytes, u32le input_len, input bytes.
 * Reply:    u32le body_len, u8 status (0 = the op succeeded), stdout bytes.
 *
 * Each op runs with stdout/stderr (and stdin, when input is present) redirected
 * to temp files, so the existing one-shot helper functions work unmodified and
 * everything they print becomes the reply body — a failure's reason included,
 * exactly as the agent reads it from a one-shot child's pipe today. */

static int serve_read_exact(HANDLE pipe, uint8_t *buf, size_t n) {
    size_t got = 0;
    while (got < n) {
        DWORD did = 0;
        if (!ReadFile(pipe, buf + got, (DWORD)(n - got), &did, NULL) || did == 0)
            return 0;
        got += did;
    }
    return 1;
}

static int serve_write_all(HANDLE pipe, const uint8_t *buf, size_t n) {
    size_t sent = 0;
    while (sent < n) {
        DWORD did = 0;
        if (!WriteFile(pipe, buf + sent, (DWORD)(n - sent), &did, NULL) || did == 0)
            return 0;
        sent += did;
    }
    return 1;
}

static uint32_t serve_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static void serve_put32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16);
    p[3] = (uint8_t)(v >> 24);
}

/* Runs one op with its standard handles pointed at temp files; returns the
 * op's own return code. The captured stdout is left in `out_path` for the
 * caller to frame back. */
static int serve_dispatch(const char *mode, const uint8_t *input, size_t input_len,
                          const WCHAR *out_path) {
    WCHAR in_path[MAX_PATH];
    HANDLE saved_in = GetStdHandle(STD_INPUT_HANDLE);
    HANDLE saved_out = GetStdHandle(STD_OUTPUT_HANDLE);
    HANDLE saved_err = GetStdHandle(STD_ERROR_HANDLE);
    HANDLE out_file = CreateFileW(out_path, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS,
                                  FILE_ATTRIBUTE_TEMPORARY, NULL);
    if (out_file == INVALID_HANDLE_VALUE)
        return 1;
    /* The input temp file is installed even when empty: an op reading stdin
     * (clipboard write) must see EOF, not the live request pipe. */
    HANDLE in_file = INVALID_HANDLE_VALUE;
    if (GetTempFileNameW(NULL, L"ovm", 0, in_path) == 0) {
        CloseHandle(out_file);
        return 1;
    }
    in_file = CreateFileW(in_path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS,
                          FILE_ATTRIBUTE_TEMPORARY, NULL);
    if (in_file == INVALID_HANDLE_VALUE ||
        !serve_write_all(in_file, input, input_len)) {
        if (in_file != INVALID_HANDLE_VALUE)
            CloseHandle(in_file);
        DeleteFileW(in_path);
        CloseHandle(out_file);
        return 1;
    }
    CloseHandle(in_file);
    in_file = CreateFileW(in_path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                          FILE_ATTRIBUTE_TEMPORARY, NULL);
    if (in_file == INVALID_HANDLE_VALUE) {
        DeleteFileW(in_path);
        CloseHandle(out_file);
        return 1;
    }
    SetStdHandle(STD_INPUT_HANDLE, in_file);
    SetStdHandle(STD_OUTPUT_HANDLE, out_file);
    SetStdHandle(STD_ERROR_HANDLE, out_file);

    int rc;
    if (ovmc_strcmp(mode, "--clipboard-read") == 0)
        rc = helper_clipboard_read();
    else if (ovmc_strcmp(mode, "--clipboard-write") == 0)
        rc = helper_clipboard_write();
    else if (ovmc_strcmp(mode, "--capture") == 0)
        rc = helper_capture();
    else if (ovmc_strcmp(mode, "--audio-test") == 0)
        rc = helper_audio_test();
    else if (ovmc_strstr(mode, "--default-printer ") == mode)
        rc = helper_default_printer(mode + 18);
    else if (ovmc_strstr(mode, "--print-test ") == mode)
        rc = helper_print_test(mode + 13);
    else if (ovmc_strstr(mode, "--display ") == mode) {
        unsigned long w = 0, h = 0, s = 0;
        if (sscanf(mode + 10, "%lu %lu %lu", &w, &h, &s) == 3) {
            rc = helper_display(w, h, s);
        } else {
            const char *why = "bad serve display mode";
            DWORD did = 0;
            WriteFile(out_file, why, (DWORD)ovmc_strlen(why), &did, NULL);
            rc = 1;
        }
    } else {
        const char *why = "unknown serve op";
        DWORD did = 0;
        WriteFile(out_file, why, (DWORD)ovmc_strlen(why), &did, NULL);
        rc = 1;
    }

    SetStdHandle(STD_INPUT_HANDLE, saved_in);
    SetStdHandle(STD_OUTPUT_HANDLE, saved_out);
    SetStdHandle(STD_ERROR_HANDLE, saved_err);
    CloseHandle(out_file);
    if (in_file != INVALID_HANDLE_VALUE) {
        CloseHandle(in_file);
        DeleteFileW(in_path);
    }
    return rc;
}

static int helper_serve(void) {
    /* The display op reads the held mode from a DPI-aware process; one-shot
     * helpers set this per process, and a serve process sets it once for all. */
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    for (;;) {
        uint8_t hdr[8];
        if (!serve_read_exact(in, hdr, sizeof hdr))
            return 0; /* the agent went away: pipe closed, nothing left to serve */
        uint32_t mode_len = serve_le32(hdr);
        uint32_t input_len = serve_le32(hdr + 4);
        if (mode_len > 256 || input_len > (1u << 20))
            return 1;
        char mode[257];
        if (!serve_read_exact(in, (uint8_t *)mode, mode_len))
            return 0;
        mode[mode_len] = '\0';
        uint8_t *input = malloc(input_len ? input_len : 1);
        if (input == NULL)
            return 1;
        if (input_len > 0 && !serve_read_exact(in, input, input_len)) {
            free(input);
            return 0;
        }

        WCHAR out_path[MAX_PATH];
        if (GetTempFileNameW(NULL, L"ovm", 0, out_path) == 0) {
            free(input);
            return 1;
        }
        int rc = serve_dispatch(mode, input, input_len, out_path);
        free(input);

        /* The captured stdout becomes the reply body (status byte first). */
        uint8_t *body = NULL;
        size_t body_len = 0;
        HANDLE f = CreateFileW(out_path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                               OPEN_EXISTING, FILE_ATTRIBUTE_TEMPORARY, NULL);
        if (f != INVALID_HANDLE_VALUE) {
            BY_HANDLE_FILE_INFORMATION info;
            if (GetFileInformationByHandle(f, &info)) {
                ULONGLONG size = ((ULONGLONG)info.nFileSizeHigh << 32) | info.nFileSizeLow;
                if (size <= (1ull << 20)) {
                    body = malloc((size_t)size + 1);
                    if (body != NULL && serve_read_exact(f, body + 1, (size_t)size))
                        body_len = (size_t)size + 1;
                }
            }
            CloseHandle(f);
        }
        DeleteFileW(out_path);
        if (body == NULL)
            return 1;
        body[0] = rc != 0 ? 1 : 0;
        uint8_t len_bytes[4];
        serve_put32(len_bytes, (uint32_t)body_len);
        int sent = serve_write_all(out, len_bytes, sizeof len_bytes) &&
                   serve_write_all(out, body, body_len);
        free(body);
        if (!sent)
            return 0;
    }
}
