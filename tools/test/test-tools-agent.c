#define main openvm_tools_main
#include "../guest/openvm-tools.c"
#undef main

#include <assert.h>
#include <sys/socket.h>

/* Tools-install harness: drives handle_tools against a staged payload whose
 * install.sh is a fake that records how it was invoked. The real installer is
 * exercised in guests; what matters here is the agent-side contract — refuse
 * anything but a plain staged install, run it as root with the session user
 * named, and answer only on its real exit. */

struct request {
    struct ovmc_out body;
    struct ovmc_pair pairs[8];
    size_t count;
};

static struct request *begin(struct request *r) {
    memset(r, 0, sizeof *r);
    r->body.ok = 1;
    ovmc_whdr(&r->body, 5, 0);
    return r;
}

static void add_text(struct request *r, const char *name, const char *value) {
    struct ovmc_pair *p = &r->pairs[r->count];
    p->k0 = r->body.n;
    ovmc_wtext(&r->body, name);
    p->k1 = r->body.n;
    p->v0 = r->body.n;
    ovmc_wtext(&r->body, value);
    p->v1 = r->body.n;
    p->drop = 0;
    r->count++;
}

static uint8_t g_reply[1 << 16];
static size_t g_reply_len;

static int reply_has(const char *needle) {
    size_t n = strlen(needle);
    for (size_t i = 0; i + n <= g_reply_len; i++)
        if (memcmp(g_reply + i, needle, n) == 0)
            return 1;
    return 0;
}

static void dispatch(struct request *r) {
    r->body.b[0] = (uint8_t)(0xa0 | r->count);
    int s[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0);
    handle_tools(s[0], r->body.b, r->pairs, r->count, 77);
    close(s[0]);
    size_t got = 0;
    for (;;) {
        ssize_t n = read(s[1], g_reply + got, sizeof g_reply - got);
        if (n <= 0)
            break;
        got += (size_t)n;
    }
    close(s[1]);
    assert(got >= OVMC_FRAME_HEADER);
    assert(((uint16_t)g_reply[6] << 8 | g_reply[7]) == T_TOOLS_REPLY);
    g_reply_len = got;
}

static void op(const char *name) {
    static struct request r;
    begin(&r);
    add_text(&r, "op", name);
    dispatch(&r);
}

static void staged_path(char *out, size_t cap, const char *file) {
    snprintf(out, cap, "%s/%s/%s", OPENVM_SHARE_PARENT, OPENVM_SHARE_NAME, file);
}

static void test_unknown_op(void) {
    op("wipe");
    assert(reply_has("tools op must be install"));
}

static void test_missing_staging_is_refused(void) {
    char script[512], moved[520];
    staged_path(script, sizeof script, "install.sh");
    snprintf(moved, sizeof moved, "%s.bak", script);
    assert(rename(script, moved) == 0);
    op("install");
    assert(reply_has("no staged"));
    assert(rename(moved, script) == 0);
}

static void test_install_runs_the_staged_script(void) {
    char marker[512], envfile[512];
    snprintf(marker, sizeof marker, "%s/installed-marker", OPENVM_SHARE_PARENT);
    snprintf(envfile, sizeof envfile, "%s/install-env.txt", OPENVM_SHARE_PARENT);
    op("install");
    /* Backgrounded: pending at once, the finish arrives through status. */
    assert(!reply_has("error"));
    assert(reply_has("pending"));
    for (int i = 0; i < 100 && access(marker, F_OK) != 0; i++) {
        op("status");
        assert(!reply_has("error"));
        usleep(100000);
    }
    op("status");
    assert(!reply_has("error"));
    assert(access(marker, F_OK) == 0);
    char contents[512];
    FILE *f = fopen(envfile, "r");
    assert(f);
    size_t got = fread(contents, 1, sizeof contents - 1, f);
    fclose(f);
    contents[got] = '\0';
    /* The deferred-restart handshake and the desktop user named for the hook. */
    assert(strstr(contents, "no_restart=1") != NULL);
    const char *user = strstr(contents, "sudo_user=");
    assert(user != NULL && user[10] != '\n' && user[10] != '\0');
}

int main(void) {
    test_unknown_op();
    test_missing_staging_is_refused();
    test_install_runs_the_staged_script();
    puts("test-tools-agent: all checks passed");
    return 0;
}
