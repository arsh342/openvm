/* ---------- shared folders: mount a host export over virtio-fs ------------
 * The host exports a directory set on one virtio-fs tag; the guest mounts the
 * tag once and bind-mounts each entry where the host asks. Every field is
 * validated before it reaches a shell, and the agent runs as root under its
 * service, so mount/umount are available. */

/* The desktop user's ids, from the session env file the clipboard hook
 * publishes (its owner is that user). Used to mount virtio-fs with uid=/gid=
 * so host-owned folders arrive owned by the desktop user — normally they map
 * to guest root, and a 0755 Mac folder is then read-only for the user. */
static int desktop_session_ids(uid_t *uid, gid_t *gid) {
    DIR *dir = opendir("/run/user");
    if (!dir)
        return 0;
    struct dirent *e;
    int found = 0;
    while ((e = readdir(dir)) != NULL) {
        if (e->d_name[0] == '.')
            continue;
        char path[256];
        snprintf(path, sizeof path, "/run/user/%s/openvm-clipboard.env", e->d_name);
        struct stat st;
        if (stat(path, &st) == 0 && st.st_uid >= 1000) {
            struct passwd *pw = getpwuid(st.st_uid);
            if (pw) {
                *uid = st.st_uid;
                *gid = pw->pw_gid;
                found = 1;
                break;
            }
        }
    }
    closedir(dir);
    return found;
}

/* Mount options mapping the tag to the desktop user, or "" when no desktop
 * session is logged in (headless guest: mount plainly, as before). */
static void virtiofs_mount_opts(char *out, size_t cap) {
    uid_t uid;
    gid_t gid;
    if (cap)
        out[0] = '\0';
    if (desktop_session_ids(&uid, &gid))
        snprintf(out, cap, " -o uid=%lu,gid=%lu", (unsigned long)uid, (unsigned long)gid);
}
static void shared_response(int fd, uint64_t cid, const char *error, const char *content) {
    struct ovmc_out *w = malloc(sizeof *w); /* heap: 1 MiB stack frames crash worker threads */
    if (!w)
        return;
    w->n = 0;
    w->ok = 1;
    ovmc_whdr(w, 5, error ? 2 : (content ? 2 : 1));
    if (error) {
        ovmc_wtext(w, "error");
        ovmc_wtext(w, error);
    } else if (content) {
        ovmc_wtext(w, "content");
        ovmc_wtext(w, content);
    }
    ovmc_wtext(w, "id");
    ovmc_wuint(w, cid);
    if (w->ok)
        write_reply(fd, T_SHARED_REPLY, w->b, w->n);
    free(w);
}

static int text_field(const uint8_t *body, const struct ovmc_pair *pairs, size_t count,
                      const char *key, char *out, size_t cap) {
    const struct ovmc_pair *p = find_pair(body, pairs, count, key);
    if (!p)
        return 0;
    const uint8_t *t = NULL;
    size_t tlen = 0;
    if (!ovmc_text_span(body + p->v0, p->v1 - p->v0, &t, &tlen))
        return 0;
    if (tlen == 0 || tlen >= cap)
        return 0;
    memcpy(out, t, tlen);
    out[tlen] = '\0';
    return 1;
}

/* A share name inside the virtio-fs device: the host derives it from the host
 * path ("s" + 16 lowercase hex), so anything else is refused. */
static int valid_share_name(const char *s) {
    size_t n = strlen(s);
    if (n == 0 || n > 40)
        return 0;
    for (size_t i = 0; i < n; i++)
        if (!((s[i] >= 'a' && s[i] <= 'z') || (s[i] >= '0' && s[i] <= '9')))
            return 0;
    return 1;
}

static int valid_guest_path(const char *s) { /* absolute, no "..", strict charset */
    size_t n = strlen(s);
    if (n == 0 || n > 240 || s[0] != '/')
        return 0;
    size_t i = 1;
    while (i < n) {
        size_t start = i;
        while (i < n && s[i] != '/')
            i++;
        size_t len = i - start;
        if (len == 0)
            return 0; /* "//" */
        if (len == 2 && s[start] == '.' && s[start + 1] == '.')
            return 0;
        for (size_t j = start; j < i; j++) {
            char c = s[j];
            if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
                  c == '_' || c == '-' || c == '.'))
                return 0;
        }
        if (i == n)
            return 1;
        i++; /* skip '/' */
        if (i == n)
            return 0; /* trailing slash */
    }
    return 1;
}

static int valid_probe_name(const char *s) { /* basename, no separators */
    size_t n = strlen(s);
    if (n == 0 || n > 240)
        return 0;
    if ((n == 1 && s[0] == '.') || (n == 2 && s[0] == '.' && s[1] == '.'))
        return 0;
    for (size_t i = 0; i < n; i++) {
        char c = s[i];
        if (c == '/')
            return 0;
        if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
              c == '_' || c == '-' || c == '.'))
            return 0;
    }
    return 1;
}

static void trim_eol(char *s) {
    size_t n = strlen(s);
    while (n > 0 && (s[n - 1] == '\n' || s[n - 1] == '\r'))
        s[--n] = '\0';
}

/* Decisive facts about the guest's 9p client: whether the filesystem type is
 * registered, which 9p modules the kernel actually ships, the last kernel
 * messages, and how a mount with an unknown or alternative transport behaves.
 * An unknown transport that fails instantly means the option parser is
 * reached; one that hangs means the kernel is waiting on a module autoload. */
