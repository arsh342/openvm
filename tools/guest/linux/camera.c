/* ---------- webcam (28/29) --------------------------------------------------
 * The host captures the Mac's camera and sends YUY2 frames; this agent writes
 * them into a v4l2loopback device ("openVM Camera"), so guest apps see an
 * ordinary webcam. The module itself is installed by install.sh (best
 * effort, best-effort modprobe): without it there is no device to write to
 * and `status`/`start` say so plainly.
 *
 * On macOS (the host harness) there is no videodev2: minimal stand-ins keep it
 * compiling, the format ioctl fails ENOTTY on the harness's regular test
 * file, and that is treated as "no device to configure" rather than fatal. */

#include <sys/ioctl.h>

#ifdef __APPLE__
struct v4l2_pix_format {
    uint32_t width, height, pixelformat, field, bytesperline, sizeimage, priv, flags;
};
struct v4l2_format {
    uint32_t type;
    union {
        struct v4l2_pix_format pix;
    } fmt;
};
struct v4l2_capability {
    char driver[16], card[32], bus[32];
    uint32_t version, capabilities, device_caps;
};
#define V4L2_BUF_TYPE_VIDEO_OUTPUT 2
#define V4L2_PIX_FMT_YUYV 0x56595559u
#define V4L2_FIELD_NONE 1
#define V4L2_CAP_VIDEO_OUTPUT 0x00000004u
#define VIDIOC_QUERYCAP 0x80685600u
#define VIDIOC_S_FMT 0x80685605u
#define VIDIOC_STREAMON 0x40045612u
#else
#include <linux/videodev2.h>
#endif

#define CAMERA_LABEL "openVM Camera"

static int g_camera_fd = -1;
static uint32_t g_camera_w, g_camera_h;
static char g_camera_device[128];

/* The loopback output device: the one labelled as ours (an exclusive_caps
 * loopback splits capture/output nodes under one label — the output node is
 * the writable one), else any v4l2loopback node. OPENVM_CAMERA_DEV overrides
 * discovery (the harness's stand-in device). */
static int camera_find_device(char *out, size_t cap) {
    const char *env = getenv("OPENVM_CAMERA_DEV");
    if (env != NULL && env[0] != '\0') {
        snprintf(out, cap, "%s", env);
        return 1;
    }
    DIR *dir = opendir("/sys/class/video4linux");
    if (dir == NULL)
        return 0;
    char labelled[64] = "";
    char fallback[64] = "";
    struct dirent *e;
    while ((e = readdir(dir)) != NULL) {
        if (strncmp(e->d_name, "video", 5) != 0)
            continue;
        char path[256];
        snprintf(path, sizeof path, "/sys/class/video4linux/%s/name", e->d_name);
        char name[128];
        FILE *f = fopen(path, "r");
        if (f == NULL)
            continue;
        size_t got = fread(name, 1, sizeof name - 1, f);
        fclose(f);
        if (got == 0)
            continue;
        name[got] = '\0';
        name[strcspn(name, "\r\n")] = '\0';
        if (strcmp(name, CAMERA_LABEL) == 0) {
            /* Prefer an output-capable node; keep the first label match anyway. */
            char dev[128];
            snprintf(dev, sizeof dev, "/dev/%s", e->d_name);
            int fd = open(dev, O_RDWR | O_CLOEXEC);
            if (fd >= 0) {
                struct v4l2_capability caps;
                int usable = ioctl(fd, VIDIOC_QUERYCAP, &caps) == 0 &&
                             (caps.capabilities & V4L2_CAP_VIDEO_OUTPUT) != 0;
                close(fd);
                if (usable) {
                    snprintf(labelled, sizeof labelled, "%s", e->d_name);
                    break;
                }
            }
            if (labelled[0] == '\0')
                snprintf(labelled, sizeof labelled, "%s", e->d_name);
        } else if (strstr(name, "v4l2loopback") != NULL && fallback[0] == '\0') {
            snprintf(fallback, sizeof fallback, "%s", e->d_name);
        }
    }
    closedir(dir);
    const char *chosen = labelled[0] ? labelled : fallback;
    if (chosen[0] == '\0')
        return 0;
    snprintf(out, cap, "/dev/%s", chosen);
    return 1;
}

static int camera_set_format(int fd, uint32_t w, uint32_t h) {
    struct v4l2_format fmt;
    memset(&fmt, 0, sizeof fmt);
    fmt.type = V4L2_BUF_TYPE_VIDEO_OUTPUT;
    fmt.fmt.pix.width = w;
    fmt.fmt.pix.height = h;
    fmt.fmt.pix.pixelformat = V4L2_PIX_FMT_YUYV;
    fmt.fmt.pix.field = V4L2_FIELD_NONE;
    if (ioctl(fd, VIDIOC_S_FMT, &fmt) < 0)
        return errno == ENOTTY ? 0 : -1; /* harness stand-in file: nothing to configure */
    int on = V4L2_BUF_TYPE_VIDEO_OUTPUT;
    (void)ioctl(fd, VIDIOC_STREAMON, &on); /* loopback writes work either way */
    return 0;
}

static void camera_reply(int fd, uint64_t cid, const char *error, int ready, const char *device) {
    struct ovmc_out w;
    w.n = 0;
    w.ok = 1;
    ovmc_whdr(&w, 5, 1 + (error ? 1 : 0) + (device != NULL ? 1 : 0) + (ready >= 0 ? 1 : 0));
    if (error != NULL) {
        ovmc_wtext(&w, "error");
        ovmc_wtext(&w, error);
    }
    if (ready >= 0) {
        ovmc_wtext(&w, "ready");
        ovmc_wbool(&w, ready != 0);
    }
    if (device != NULL) {
        ovmc_wtext(&w, "device");
        ovmc_wtext(&w, device);
    }
    ovmc_wtext(&w, "id");
    ovmc_wuint(&w, cid);
    if (w.ok)
        write_reply(fd, T_CAMERA_REPLY, w.b, w.n);
}

static const char *camera_missing =
    "no v4l2loopback camera device in this guest (install the camera support with the tools installer, then restart the VM)";

static void camera_close(void) {
    if (g_camera_fd >= 0)
        close(g_camera_fd);
    g_camera_fd = -1;
    g_camera_w = g_camera_h = 0;
}

static void handle_camera(int fd, const uint8_t *body, const struct ovmc_pair *pairs, size_t count,
                          uint64_t cid) {
    char op[16];
    if (!text_field(body, pairs, count, "op", op, sizeof op)) {
        camera_reply(fd, cid, "camera request has no usable op", -1, NULL);
        return;
    }
    if (strcmp(op, "status") == 0) {
        if (g_camera_fd >= 0) {
            camera_reply(fd, cid, NULL, 1, g_camera_device);
            return;
        }
        char dev[128];
        if (camera_find_device(dev, sizeof dev))
            camera_reply(fd, cid, NULL, 1, dev);
        else
            camera_reply(fd, cid, camera_missing, 0, NULL);
        return;
    }
    if (strcmp(op, "stop") == 0) {
        camera_close();
        camera_reply(fd, cid, NULL, 0, NULL);
        return;
    }
    if (strcmp(op, "start") == 0) {
        uint64_t w = 640, h = 480;
        decode_uint_pair(body, find_pair(body, pairs, count, "width"), &w);
        decode_uint_pair(body, find_pair(body, pairs, count, "height"), &h);
        if (w < 16 || w > 1920 || h < 16 || h > 1080) {
            camera_reply(fd, cid, "camera size out of range", 0, NULL);
            return;
        }
        char dev[128];
        if (!camera_find_device(dev, sizeof dev)) {
            camera_reply(fd, cid, camera_missing, 0, NULL);
            return;
        }
        camera_close();
        /* Non-blocking: a write with no consumer attached must never wedge the
         * serve thread (the host drops frames latest-wins anyway). */
        int out = open(dev, O_WRONLY | O_NONBLOCK | O_CLOEXEC);
        if (out < 0 || camera_set_format(out, (uint32_t)w, (uint32_t)h) != 0) {
            if (out >= 0)
                close(out);
            camera_reply(fd, cid, "could not open the virtual camera device", 0, NULL);
            return;
        }
        g_camera_fd = out;
        g_camera_w = (uint32_t)w;
        g_camera_h = (uint32_t)h;
        snprintf(g_camera_device, sizeof g_camera_device, "%s", dev);
        fprintf(stderr, "openvm-tools: virtual camera started (%s %llux%llu)\n", dev,
                (unsigned long long)w, (unsigned long long)h);
        camera_reply(fd, cid, NULL, 1, dev);
        return;
    }
    if (strcmp(op, "frame") == 0) {
        if (g_camera_fd < 0) {
            camera_reply(fd, cid, "camera not started", -1, NULL);
            return;
        }
        uint64_t w = 0, h = 0;
        const uint8_t *data = NULL;
        size_t data_len = 0;
        const struct ovmc_pair *data_pair = find_pair(body, pairs, count, "data");
        if (!decode_uint_pair(body, find_pair(body, pairs, count, "width"), &w) ||
            !decode_uint_pair(body, find_pair(body, pairs, count, "height"), &h) ||
            data_pair == NULL ||
            !ovmc_bytes_span(body + data_pair->v0, data_pair->v1 - data_pair->v0, &data, &data_len) ||
            w == 0 || h == 0 || data_len != (size_t)(w * h * 2)) {
            camera_reply(fd, cid, "frame does not match its dimensions", -1, NULL);
            return;
        }
        if ((uint32_t)w != g_camera_w || (uint32_t)h != g_camera_h) {
            if (camera_set_format(g_camera_fd, (uint32_t)w, (uint32_t)h) != 0) {
                camera_reply(fd, cid, "could not resize the virtual camera", -1, NULL);
                return;
            }
            g_camera_w = (uint32_t)w;
            g_camera_h = (uint32_t)h;
        }
        size_t sent = 0;
        while (sent < data_len) {
            ssize_t n = write(g_camera_fd, data + sent, data_len - sent);
            if (n < 0) {
                if (errno == EINTR)
                    continue;
                if (errno == EAGAIN)
                    break; /* no consumer ready: drop the rest of this frame */
                camera_reply(fd, cid, "writing to the virtual camera failed", -1, NULL);
                return;
            }
            sent += (size_t)n;
        }
        camera_reply(fd, cid, NULL, -1, NULL);
        return;
    }
    camera_reply(fd, cid, "camera op must be start, frame, stop or status", -1, NULL);
}
