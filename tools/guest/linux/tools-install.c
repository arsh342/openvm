/* ---------- tools install (26/27) ------------------------------------------
 * The host stages the tools payload into the file service's staging directory
 * (flat files, committed by the agent itself, so root-owned) and asks for an
 * install: this agent — running as root — runs the staged install.sh. It is
 * the Mac-side "Install / update tools" action made possible once an agent
 * exists to answer; a first install still happens from the tools ISO inside
 * the guest, because before it there is no agent to ask.
 *
 * The staged files are the host's own payload, pushed over this same channel
 * at the person's explicit request on the Mac. Checks before running
 * anything: the script (and the agent binary beside it) must be a plain file
 * owned by this process's user — a guest user cannot modify root-owned staged
 * files, and anything staged some other way is refused. */

static void tools_response(int fd, uint64_t cid, const char *error) {
    struct ovmc_out w;
    w.n = 0;
    w.ok = 1;
    ovmc_whdr(&w, 5, error ? 2 : 1);
    if (error) {
        ovmc_wtext(&w, "error");
        ovmc_wtext(&w, error);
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

static void handle_tools(int fd, const uint8_t *body, const struct ovmc_pair *pairs, size_t count,
                         uint64_t cid) {
    char op[16];
    if (!text_field(body, pairs, count, "op", op, sizeof op) || strcmp(op, "install") != 0) {
        tools_response(fd, cid, "tools op must be install");
        return;
    }
    char script[512], binary[512];
    snprintf(script, sizeof script, "%s/%s/install.sh", OPENVM_SHARE_PARENT, OPENVM_SHARE_NAME);
    snprintf(binary, sizeof binary, "%s/%s/openvm-tools", OPENVM_SHARE_PARENT, OPENVM_SHARE_NAME);
    if (!tools_staged_plain(script) || !tools_staged_plain(binary)) {
        tools_response(fd, cid, "no staged tools payload to install");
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
    pid_t pid = fork();
    if (pid < 0) {
        tools_response(fd, cid, "could not start the installer");
        return;
    }
    if (pid == 0) {
        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            if (devnull > STDERR_FILENO)
                close(devnull);
        }
        setenv("OPENVM_NO_RESTART", "1", 1);
        if (sudo_user[0])
            setenv("SUDO_USER", sudo_user, 1);
        execl("/bin/sh", "sh", script, (char *)NULL);
        _exit(127);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
    }
    int ok = WIFEXITED(status) && WEXITSTATUS(status) == 0;
    fprintf(stderr, "openvm-tools: staged tools install %s\n", ok ? "succeeded" : "failed");
    if (!ok) {
        tools_response(fd, cid, "the tools installer failed (see the guest journal)");
        return;
    }
    /* The installer replaced our binary under us and (OPENVM_NO_RESTART) did
     * not restart the service: do it now, just after the reply goes out, via a
     * short-lived delayed child (killed with this process as the restart
     * lands, by which time systemctl has already told the manager). */
    pid_t restarter = fork();
    if (restarter == 0) {
        for (int c = 3; c < 256; c++)
            close(c);
        usleep(500000);
        execlp("systemctl", "systemctl", "restart", "openvm-tools.service", (char *)NULL);
        _exit(127);
    }
    tools_response(fd, cid, NULL);
}
