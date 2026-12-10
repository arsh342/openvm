/* ---------- OVMC frame layer -------------------------------------------- */
#include <sys/uio.h>

static void write_reply(int fd, uint16_t type, const uint8_t *body, size_t blen) {
    if (blen > OVMC_MAX_PAYLOAD)
        return;
    /* Header and body written as-is (writev): no allocation, no extra copy of
     * the body just to prefix it — replies are up to 1 MiB on the file path. */
    uint8_t out[OVMC_FRAME_HEADER];
    memcpy(out, OVMC_MAGIC, 4);
    out[4] = 0;
    out[5] = 1; /* version 1 */
    out[6] = (uint8_t)(type >> 8);
    out[7] = (uint8_t)type;
    out[8] = 0;
    out[9] = 0; /* flags 0 */
    out[10] = (uint8_t)(blen >> 24);
    out[11] = (uint8_t)(blen >> 16);
    out[12] = (uint8_t)(blen >> 8);
    out[13] = (uint8_t)blen;
    size_t h = 0, b = 0;
    while (h < OVMC_FRAME_HEADER || b < blen) {
        struct iovec iov[2];
        int cnt = 0;
        if (h < OVMC_FRAME_HEADER) {
            iov[cnt].iov_base = out + h;
            iov[cnt].iov_len = OVMC_FRAME_HEADER - h;
            cnt++;
        }
        if (b < blen) {
            iov[cnt].iov_base = (void *)(body + b);
            iov[cnt].iov_len = blen - b;
            cnt++;
        }
        ssize_t k = writev(fd, iov, cnt);
        if (k < 0) {
            if (errno == EINTR)
                continue;
            return;
        }
        size_t adv = (size_t)k;
        if (h < OVMC_FRAME_HEADER) {
            size_t take = adv < OVMC_FRAME_HEADER - h ? adv : OVMC_FRAME_HEADER - h;
            h += take;
            adv -= take;
        }
        b += adv;
    }
}

static void emit_error(int fd, uint64_t cid, uint64_t errno_val, const char *msg) {
    struct ovmc_out w = {.n = 0, .ok = 1};
    ovmc_whdr(&w, 5, 3); /* errno, message, id */
    ovmc_wtext(&w, "errno");
    ovmc_wuint(&w, errno_val);
    ovmc_wtext(&w, "message");
    ovmc_wtext(&w, msg);
    ovmc_wtext(&w, "id");
    ovmc_wuint(&w, cid);
    if (!w.ok)
        return;
    write_reply(fd, T_ERROR, w.b, w.n);
}
