/* ---------- tools install (26/27) ------------------------------------------
 * The host stages the tools payload into the file service's staging directory
 * (flat files, committed by the agent itself, so root-owned) and asks for an
 * install: this agent — running as root — runs the staged install.sh. It is
 * the Mac-side "Install / update tools" action made possible once an agent
 * exists to answer; a first install still happens from the tools ISO inside
 * the guest, because before it there is no agent to ask.
 *
 * The install runs in a background child (like a drop): `install` answers
 * pending at once and `status` reports the finish, so a multi-minute package
 * install never wedges the serve thread — ping and clipboard keep answering
 * while dnf/apt runs. The staged files are the host's own payload, pushed
 * over this same channel at the person's explicit request on the Mac.
 * Checks before running anything: the script (and the agent binary beside
 * it) must be a plain file owned by this process's user — a guest user
 * cannot modify root-owned staged files, and anything staged some other way
 * is refused. */

static struct {
    pid_t pid;
    int results;
} g_install;

static void tools_reply2(int fd, uint64_t cid, const char *error, int pending) {
    struct ovmc_out w;
    w.n = 0;
    w.ok = 1;
    ovmc_whdr(&w, 5, 1 + (error ? 1 : 0) + (pending >= 0 ? 1 : 0));
    if (error) {
        ovmc_wtext(&w, "error");
        ovmc_wtext(&w, error);
    }
    if (pending >= 0) {
        ovmc_wtext(&w, "pending");
        ovmc_wbool(&w, pending != 0);
    }
    ovmc_wtext(&w, "id");
    ovmc_wuint(&w, cid);
    if (w.ok)
        write_reply(fd, T_TOOLS_REPLY, w.b, w.n);
}

/* A staged file, plain and ours: what the file service commits. */
static int tools_staged_plain(const char *path) {
    struct stat st;
    return lstat(path, &st) == 0 && S_ISREG(st.st_mode) && st.st_uid == geteuid() && st.st_size > 0;
}

/* The installer's last output lines, for the failure message. */
static void tools_install_tail(char *out, size_t cap) {
    out[0] = '\0';
    if (g_install.results < 0)
        return;
    char buf[1024];
    ssize_t got = pread(g_install.results, buf, sizeof buf - 1, 0);
    if (got <= 0)
        return;
    buf[got] = '\0';
    const char *tail = buf;
    /* Last two non-empty lines, flattened. */
    for (int i = 0; i < 2; i++) {
        const char *prev = NULL;
        for (const char *p = tail; *p; p++)
            if (*p == '\n' && p[1] != '\0')
                prev = p + 1;
        if (prev != NULL)
            tail = prev;
    }
    size_t n = 0;
    for (const char *p = tail; *p && n + 1 < cap; p++)
        out[n++] = *p == '\n' || *p == '\r' ? ' ' : *p;
    out[n] = '\0';
}

static void handle_tools(int fd, const uint8_t *body, const struct ovmc_pair *pairs, size_t count,
                         uint64_t cid) {
    char op[16];
    if (!text_field(body, pairs, count, "op", op, sizeof op)) {
        tools_reply2(fd, cid, "tools request has no usable op", -1);
        return;
    }
    if (strcmp(op, "status") == 0) {
        if (g_install.pid == 0) {
            tools_reply2(fd, cid, NULL, 0);
            return;
        }
        int status = 0;
        if (waitpid(g_install.pid, &status, WNOHANG) == 0) {
            tools_reply2(fd, cid, NULL, 1);
            return;
        }
        g_install.pid = 0;
        int ok = WIFEXITED(status) && WEXITSTATUS(status) == 0;
        char tail[256];
        tools_install_tail(tail, sizeof tail);
        if (g_install.results >= 0) {
            close(g_install.results);
            g_install.results = -1;
        }
        fprintf(stderr, "openvm-tools: staged tools install %s\n", ok ? "succeeded" : "failed");
        if (!ok) {
            char why[320];
            snprintf(why, sizeof why, "the tools installer failed (exit %d): %s",
                     WIFEXITED(status) ? WEXITSTATUS(status) : -1, tail);
            tools_reply2(fd, cid, why, 0);
            return;
        }
        /* The installer replaced our binary under us and (OPENVM_NO_RESTART) did
         * not restart the service: do it now, just after this reply goes out, via
         * a short-lived delayed child (killed with this process as the restart
         * lands, by which time systemctl has already told the manager). */
        pid_t restarter = fork();
        if (restarter == 0) {
            for (int c = 3; c < 256; c++)
                close(c);
            usleep(500000);
            execlp("systemctl", "systemctl", "restart", "openvm-tools.service", (char *)NULL);
            _exit(127);
        }
        tools_reply2(fd, cid, NULL, 0);
        return;
    }
    if (strcmp(op, "install") != 0) {
        tools_reply2(fd, cid, "tools op must be install or status", -1);
        return;
    }
    if (g_install.pid != 0) {
        tools_reply2(fd, cid, NULL, 1); /* already running: the host polls status */
        return;
    }
    char script[512], binary[512];
    snprintf(script, sizeof script, "%s/%s/install.sh", OPENVM_SHARE_PARENT, OPENVM_SHARE_NAME);
    snprintf(binary, sizeof binary, "%s/%s/openvm-tools", OPENVM_SHARE_PARENT, OPENVM_SHARE_NAME);
    if (!tools_staged_plain(script) || !tools_staged_plain(binary)) {
        tools_reply2(fd, cid, "no staged tools payload to install", -1);
        return;
    }
    /* The installer puts the desktop-session hook in the account that invoked
     * sudo; as root under the service there is no SUDO_USER, so name the
     * logged-on desktop user ourselves. */
    char sudo_user[64] = "";
    uid_t uid = 0;
    if (drop_session_user(&uid)) {
        struct passwd *pw = getpwuid(uid);
        if (pw != NULL)
            snprintf(sudo_user, sizeof sudo_user, "%s", pw->pw_name);
    }
    FILE *results = tmpfile();
    if (results == NULL) {
        tools_reply2(fd, cid, "could not record the install", -1);
        return;
    }
    int results_fd = dup(fileno(results));
    fclose(results);
    pid_t pid = fork();
    if (pid < 0) {
        close(results_fd);
        tools_reply2(fd, cid, "could not start the installer", -1);
        return;
    }
    if (pid == 0) {
        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            if (devnull > STDERR_FILENO)
                close(devnull);
        }
        if (results_fd >= 0 && dup2(results_fd, STDOUT_FILENO) >= 0)
            dup2(STDOUT_FILENO, STDERR_FILENO);
        for (int c = 3; c < 256; c++)
            close(c);
        setenv("OPENVM_NO_RESTART", "1", 1);
        if (sudo_user[0])
            setenv("SUDO_USER", sudo_user, 1);
        execl("/bin/sh", "sh", script, (char *)NULL);
        _exit(127);
    }
    g_install.pid = pid;
    g_install.results = results_fd;
    fprintf(stderr, "openvm-tools: staged tools install started\n");
    tools_reply2(fd, cid, NULL, 1);
}
