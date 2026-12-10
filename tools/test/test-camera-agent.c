#define main openvm_tools_main
#include "../guest/openvm-tools.c"
#undef main

#include <assert.h>
#include <sys/socket.h>

/* Camera harness: drives handle_camera against a stand-in device file (the
 * format ioctls fail ENOTTY there and are tolerated, as on the macOS host
 * build). What matters is the contract: status/start find the device, frames
 * land byte-exact, wrong sizes are refused, and nothing pretends to work
 * when no loopback device exists. */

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

static void key(struct request *r, const char *name) {
    struct ovmc_pair *p = &r->pairs[r->count];
    p->k0 = r->body.n;
    ovmc_wtext(&r->body, name);
    p->k1 = r->body.n;
    p->v0 = r->body.n;
}

static void end_value(struct request *r) {
    r->pairs[r->count].v1 = r->body.n;
    r->pairs[r->count].drop = 0;
    r->count++;
}

static void add_text(struct request *r, const char *name, const char *value) {
    key(r, name);
    ovmc_wtext(&r->body, value);
    end_value(r);
}

static void add_uint(struct request *r, const char *name, uint64_t value) {
    key(r, name);
    ovmc_wuint(&r->body, value);
    end_value(r);
}

static void add_bytes(struct request *r, const char *name, const uint8_t *data, size_t len) {
    key(r, name);
    ovmc_wbytes(&r->body, data, len);
    end_value(r);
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
    handle_camera(s[0], r->body.b, r->pairs, r->count, 77);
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
    assert(((uint16_t)g_reply[6] << 8 | g_reply[7]) == T_CAMERA_REPLY);
    g_reply_len = got;
}

static void op_nofields(const char *name) {
    static struct request r;
    begin(&r);
    add_text(&r, "op", name);
    dispatch(&r);
}

static void op_start(uint64_t w, uint64_t h) {
    static struct request r;
    begin(&r);
    add_text(&r, "op", "start");
    add_uint(&r, "width", w);
    add_uint(&r, "height", h);
    dispatch(&r);
}

static void op_frame(uint64_t w, uint64_t h, size_t bytes) {
    static struct request r;
    static uint8_t data[640 * 480 * 2];
    memset(data, 0xAB, sizeof data);
    begin(&r);
    add_text(&r, "op", "frame");
    add_uint(&r, "width", w);
    add_uint(&r, "height", h);
    add_bytes(&r, "data", data, bytes);
    dispatch(&r);
}

static long device_bytes(void) {
    struct stat st;
    assert(stat(getenv("OPENVM_CAMERA_DEV"), &st) == 0);
    return (long)st.st_size;
}

static void test_no_device_says_so(void) {
    setenv("OPENVM_CAMERA_DEV", "", 1);
    op_nofields("status");
    /* CBOR false is 0xf4; the reply also carries the plain explanation. */
    assert(reply_has("v4l2loopback"));
    op_start(640, 480);
    assert(reply_has("v4l2loopback"));
}

static void test_frames_land_in_the_device(void) {
    setenv("OPENVM_CAMERA_DEV", getenv("OVM_TEST_VIDEO"), 1);
    op_nofields("status");
    assert(!reply_has("error"));
    op_start(640, 480);
    assert(!reply_has("error"));
    assert(reply_has("ready"));
    op_frame(640, 480, 640 * 480 * 2);
    assert(!reply_has("error"));
    assert(device_bytes() == 640 * 480 * 2);
    /* A different size reformats instead of failing. */
    op_frame(320, 240, 320 * 240 * 2);
    assert(!reply_has("error"));
    assert(device_bytes() == 640 * 480 * 2 + 320 * 240 * 2);
    /* A frame that lies about its size is refused, not written. */
    op_frame(320, 240, 1000);
    assert(reply_has("dimensions"));
    assert(device_bytes() == 640 * 480 * 2 + 320 * 240 * 2);
    op_nofields("stop");
    assert(!reply_has("error"));
    op_frame(320, 240, 320 * 240 * 2);
    assert(reply_has("not started"));
}

int main(void) {
    test_no_device_says_so();
    test_frames_land_in_the_device();
    puts("test-camera-agent: all checks passed");
    return 0;
}
