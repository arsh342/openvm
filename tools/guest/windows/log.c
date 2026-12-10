/* ---------- log ----------------------------------------------------------- */

/* agent.log beside the executable (C:\openvm\agent.log). The host reads it
 * off the guest disk when something does not answer, so every state change of
 * the channel is written; per-request traffic is not. */
static WCHAR g_log_path[MAX_PATH];
static int g_console;
/* One handle for the service's lifetime, opened by log_init — not an open/close
 * per line. g_log_bytes tracks its size so the 1 MiB cap still rolls over
 * without waiting for a restart. */
static HANDLE g_log_file = INVALID_HANDLE_VALUE;
static ULONGLONG g_log_bytes;

static void log_open(void) {
    g_log_file = CreateFileW(g_log_path, FILE_APPEND_DATA, FILE_SHARE_READ, NULL, OPEN_ALWAYS,
                             FILE_ATTRIBUTE_NORMAL, NULL);
    if (g_log_file == INVALID_HANDLE_VALUE)
        g_log_bytes = 0;
}

static void log_rollover(void) {
    if (g_log_file != INVALID_HANDLE_VALUE) {
        CloseHandle(g_log_file);
        g_log_file = INVALID_HANDLE_VALUE;
    }
    DeleteFileW(g_log_path);
    g_log_bytes = 0;
    log_open();
}

static void agent_log(const char *fmt, ...) {
    char line[512];
    SYSTEMTIME t;
    GetLocalTime(&t);
    int n = snprintf(line, sizeof line, "%04u-%02u-%02u %02u:%02u:%02u ", t.wYear, t.wMonth, t.wDay,
                     t.wHour, t.wMinute, t.wSecond);
    if (n < 0)
        return;
    va_list ap;
    va_start(ap, fmt);
    int m = vsnprintf(line + n, sizeof line - (size_t)n - 2, fmt, ap);
    va_end(ap);
    if (m < 0)
        return;
    size_t len =
        (size_t)n +
        ((size_t)m < sizeof line - (size_t)n - 2 ? (size_t)m : sizeof line - (size_t)n - 3);
    line[len++] = '\r';
    line[len++] = '\n';
    if (g_console)
        fwrite(line, 1, len, stderr);
    if (!g_log_path[0] || g_log_file == INVALID_HANDLE_VALUE)
        return;
    if (g_log_bytes > (1ull << 20))
        log_rollover();
    if (g_log_file == INVALID_HANDLE_VALUE)
        return;
    DWORD did = 0;
    if (WriteFile(g_log_file, line, (DWORD)len, &did, NULL))
        g_log_bytes += did;
}

static void log_init(void) {
    DWORD n = GetModuleFileNameW(NULL, g_log_path, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) {
        g_log_path[0] = 0;
        return;
    }
    while (n > 0 && g_log_path[n - 1] != L'\\')
        n--;
    static const WCHAR name[] = L"agent.log";
    if (n + sizeof name / sizeof name[0] > MAX_PATH) {
        g_log_path[0] = 0;
        return;
    }
    for (size_t i = 0; i < sizeof name / sizeof name[0]; i++)
        g_log_path[n + i] = name[i];
    /* Start over past 1 MiB rather than grow without bound. */
    WIN32_FILE_ATTRIBUTE_DATA info;
    if (GetFileAttributesExW(g_log_path, GetFileExInfoStandard, &info)) {
        ULONGLONG size = ((ULONGLONG)info.nFileSizeHigh << 32) | info.nFileSizeLow;
        if (size > (1ull << 20)) {
            DeleteFileW(g_log_path);
            size = 0;
        }
        g_log_bytes = size;
    }
    log_open();
}
