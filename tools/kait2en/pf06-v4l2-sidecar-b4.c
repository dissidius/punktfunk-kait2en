// SPDX-License-Identifier: MIT
// PF-06 B4: paced explicit-device V4L2 M2M smoke test. No capture or
// transport, no resets, no FFmpeg device autodiscovery, no persistent settings.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <time.h>
#include <linux/videodev2.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

enum { FRAMES = 1200, MAX_BUFS = 32, MAX_IN_FLIGHT = 4 };
struct mapping { void *ptr; size_t len; };
struct queue {
    enum v4l2_buf_type type;
    unsigned count;
    int started;
    struct mapping bufs[MAX_BUFS];
};

static int xioctl(int fd, unsigned long req, void *arg) {
    int r;
    do { r = ioctl(fd, req, arg); } while (r < 0 && errno == EINTR);
    return r;
}

static int err(const char *what) {
    fprintf(stderr, "PF06: %s: %s\n", what, strerror(errno));
    return -1;
}

static int force_at(unsigned frame) {
    return frame == 173 || frame == 503 || frame == 833 || frame == 1163;
}
static int i64_cmp(const void *a, const void *b) {
    int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
    return (x > y) - (x < y);
}
static int64_t percentile(const int64_t *a, unsigned n, unsigned pct) {
    return n ? a[((size_t)n * pct + 99) / 100 - 1] : 0;
}

static int64_t now_us(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return -1;
    return (int64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
}

static void fourcc(uint32_t code, char s[5]) {
    for (unsigned i = 0; i < 4; ++i) s[i] = (char)((code >> (8*i)) & 255);
    s[4] = 0;
}

static void show_format(const char *tag, const struct v4l2_format *f) {
    const struct v4l2_pix_format_mplane *p = &f->fmt.pix_mp;
    char s[5];
    fourcc(p->pixelformat, s);
    printf("PF06 %s: %ux%u %s planes=%u stride=%u sizeimage=%u\n",
           tag, p->width, p->height, s, p->num_planes,
           p->plane_fmt[0].bytesperline, p->plane_fmt[0].sizeimage);
}

static int setup_format(int fd, struct v4l2_format *f, enum v4l2_buf_type type,
                        unsigned w, unsigned h, uint32_t pix) {
    memset(f, 0, sizeof(*f));
    f->type = type;
    f->fmt.pix_mp.width = w;
    f->fmt.pix_mp.height = h;
    f->fmt.pix_mp.pixelformat = pix;
    f->fmt.pix_mp.field = V4L2_FIELD_NONE;
    f->fmt.pix_mp.num_planes = 1;
    if (xioctl(fd, VIDIOC_S_FMT, f) < 0) return err("VIDIOC_S_FMT");
    show_format(type == V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE ? "capture" : "output", f);
    if (f->fmt.pix_mp.pixelformat != pix || f->fmt.pix_mp.num_planes != 1) {
        fprintf(stderr, "PF06: driver did not negotiate requested single-plane format\n");
        return -1;
    }
    return 0;
}

static void try_control(int fd, uint32_t id, int32_t value, const char *name) {
    struct v4l2_queryctrl q = { .id = id };
    struct v4l2_control c = { .id = id, .value = value };
    if (xioctl(fd, VIDIOC_QUERYCTRL, &q) < 0 ||
        (q.flags & (V4L2_CTRL_FLAG_DISABLED | V4L2_CTRL_FLAG_READ_ONLY)) ||
        value < q.minimum || value > q.maximum) {
        printf("PF06 control %s: requested=%d unavailable\n", name, value);
        return;
    }
    if (xioctl(fd, VIDIOC_S_CTRL, &c) < 0) {
        printf("PF06 control %s: requested=%d refused=%s\n", name, value, strerror(errno));
        return;
    }
    if (xioctl(fd, VIDIOC_G_CTRL, &c) == 0)
        printf("PF06 control %s: requested=%d actual=%d\n", name, value, c.value);
    else
        printf("PF06 control %s: requested=%d accepted, readback unavailable\n", name, value);
}

static void init_buffer(struct v4l2_buffer *b, struct v4l2_plane *p,
                        enum v4l2_buf_type type, unsigned i) {
    memset(b, 0, sizeof(*b));
    memset(p, 0, sizeof(*p));
    b->type = type;
    b->memory = V4L2_MEMORY_MMAP;
    b->index = i;
    b->length = 1;
    b->m.planes = p;
}

static int alloc_queue(int fd, struct queue *q, unsigned wanted) {
    struct v4l2_requestbuffers req = {
        .count = wanted, .type = q->type, .memory = V4L2_MEMORY_MMAP
    };
    if (xioctl(fd, VIDIOC_REQBUFS, &req) < 0) return err("VIDIOC_REQBUFS");
    if (req.count == 0 || req.count > MAX_BUFS) {
        fprintf(stderr, "PF06: invalid buffer count %u\n", req.count);
        return -1;
    }
    q->count = req.count;
    printf("PF06 buffers: queue=%u requested=%u actual=%u\n", q->type, wanted, q->count);
    for (unsigned i = 0; i < q->count; ++i) {
        struct v4l2_buffer b;
        struct v4l2_plane p;
        init_buffer(&b, &p, q->type, i);
        if (xioctl(fd, VIDIOC_QUERYBUF, &b) < 0) return err("VIDIOC_QUERYBUF");
        if (b.length != 1 || p.length == 0) {
            fprintf(stderr, "PF06: invalid buffer plane layout\n");
            return -1;
        }
        void *ptr = mmap(NULL, p.length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, p.m.mem_offset);
        if (ptr == MAP_FAILED) return err("mmap");
        q->bufs[i] = (struct mapping){ .ptr = ptr, .len = p.length };
    }
    return 0;
}

static int queue_capture(int fd, struct queue *q, unsigned index) {
    struct v4l2_buffer b;
    struct v4l2_plane p;
    init_buffer(&b, &p, q->type, index);
    p.length = (uint32_t)q->bufs[index].len;
    return xioctl(fd, VIDIOC_QBUF, &b) < 0 ? err("capture VIDIOC_QBUF") : 0;
}

static int queue_output(int fd, struct queue *q, unsigned index, unsigned frame,
                        unsigned width, unsigned height, unsigned stride, size_t payload, unsigned fps, int pattern) {
    struct v4l2_buffer b;
    struct v4l2_plane p;
    struct mapping *m = &q->bufs[index];
    if (!m->ptr || payload > m->len || (size_t)stride * height * 3/2 > payload) {
        fprintf(stderr, "PF06: output size/stride exceeds buffer\n");
        return -1;
    }
    unsigned char *y = m->ptr;
    unsigned char *uv = y + (size_t)stride * height;
    memset(y, 16, (size_t)stride * height);
    memset(uv, 128, payload - (size_t)stride * height);
    // The original high-motion pattern is kept byte-for-byte for A/B tests.
    // Low-complexity control: constant chroma and a slowly moving square.
    int light = pattern == 1 || (pattern == 2 && (frame / (fps*5)) % 2);
    if (light) {
        unsigned left = (frame * 2) % (width - 96);
        for (unsigned row = 0; row < height; ++row) {
            memset(y + (size_t)row * stride, 64, width);
            if (row >= height/3 && row < height/3 + 96)
                memset(y + (size_t)row * stride + left, 200, 96);
        }
    } else {
    for (unsigned row = 0; row < height; ++row)
        for (unsigned x = 0; x < width; ++x)
            y[(size_t)row * stride + x] =
                (unsigned char)((((x + frame * 7) / 48 + row / 32) & 1) ? 188 : 48);
    for (unsigned row = 0; row < height/2; ++row)
        for (unsigned x = 0; x + 1 < width; x += 2) {
            uv[(size_t)row * stride + x] = (unsigned char)(80 + (frame * 3 + row) % 80);
            uv[(size_t)row * stride + x + 1] = (unsigned char)(176 - (frame * 2 + x/4) % 80);
        }
    }
    init_buffer(&b, &p, q->type, index);
    p.length = (uint32_t)m->len;
    p.bytesused = (uint32_t)payload;
    int64_t usec = 1000000 + (int64_t)frame * 1000000 / fps;
    b.timestamp.tv_sec = usec / 1000000;
    b.timestamp.tv_usec = usec % 1000000;
    return xioctl(fd, VIDIOC_QBUF, &b) < 0 ? err("output VIDIOC_QBUF") : 0;
}

// Returns 1 for a buffer, 0 when the non-blocking queue is empty, -1 for error.
static int dequeue(int fd, struct queue *q, struct v4l2_buffer *b, struct v4l2_plane *p) {
    init_buffer(b, p, q->type, 0);
    if (xioctl(fd, VIDIOC_DQBUF, b) == 0) {
        if (b->index >= q->count || b->length != 1) {
            fprintf(stderr, "PF06: invalid dequeued index or plane count\n");
            return -1;
        }
        return 1;
    }
    if (errno == EAGAIN) return 0;
    return err("VIDIOC_DQBUF");
}

static int stream_on(int fd, struct queue *q) {
    if (xioctl(fd, VIDIOC_STREAMON, &q->type) < 0) return err("VIDIOC_STREAMON");
    q->started = 1;
    return 0;
}

static int free_queue(int fd, struct queue *q) {
    int rc = 0;
    if (q->started && xioctl(fd, VIDIOC_STREAMOFF, &q->type) < 0) {
        err("VIDIOC_STREAMOFF"); rc = -1;
    }
    for (unsigned i = 0; i < q->count; ++i)
        if (q->bufs[i].ptr) munmap(q->bufs[i].ptr, q->bufs[i].len);
    if (q->count) {
        struct v4l2_requestbuffers req = {
            .count = 0, .type = q->type, .memory = V4L2_MEMORY_MMAP
        };
        if (xioctl(fd, VIDIOC_REQBUFS, &req) < 0) { err("release VIDIOC_REQBUFS"); rc = -1; }
    }
    return rc;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc != 9) {
        fprintf(stderr, "usage: %s /dev/videoN h264|hevc WIDTH HEIGHT output.es FPS BITRATE heavy|light|mixed\n", argv[0]);
        return 2;
    }
    uint32_t codec = !strcmp(argv[2], "h264") ? V4L2_PIX_FMT_H264 :
                     !strcmp(argv[2], "hevc") ? V4L2_PIX_FMT_HEVC : 0;
    unsigned w = (unsigned)strtoul(argv[3], NULL, 10);
    unsigned h = (unsigned)strtoul(argv[4], NULL, 10);
    unsigned fps = (unsigned)strtoul(argv[6], NULL, 10);
    unsigned bitrate = (unsigned)strtoul(argv[7], NULL, 10);
    int pattern = !strcmp(argv[8], "light") ? 1 : !strcmp(argv[8], "mixed") ? 2 : 0;
    if (!codec || !((w == 1280 && h == 720) || (w == 1920 && h == 1080)) ||
        (fps != 30 && fps != 60) ||
        (bitrate != 3428000 && bitrate != 10000000 && bitrate != 20000000) ||
        (!pattern && strcmp(argv[8], "heavy"))) {
        fprintf(stderr, "PF06: unsupported diagnostic codec/dimensions\n");
        return 2;
    }
    int fd = open(argv[1], O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return err("open Sidecar") != 0;
    int rc = 1;
    FILE *out = NULL;
    unsigned char *owned_packet = NULL;
    struct queue raw = {.type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE};
    struct queue cap = {.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE};
    struct v4l2_capability info = {0};
    if (xioctl(fd, VIDIOC_QUERYCAP, &info) < 0) { err("VIDIOC_QUERYCAP"); goto done; }
    printf("PF06 device=%s driver=%.16s card=%.32s bus=%.32s\n", argv[1], info.driver, info.card, info.bus_info);
    if (info.driver[0] ? strncmp((const char *)info.driver, "t2-sidecar", sizeof(info.driver)) != 0 :
        (strncmp((const char *)info.card, "Apple T2 Sidecar Encoder", sizeof(info.card)) != 0 &&
         strncmp((const char *)info.card, "t2-sidecar", sizeof(info.card)) != 0)) {
        fprintf(stderr, "PF06: refusing non-Sidecar device\n"); goto done;
    }
    uint32_t caps = (info.capabilities & V4L2_CAP_DEVICE_CAPS) ? info.device_caps : info.capabilities;
    if ((caps & (V4L2_CAP_VIDEO_M2M_MPLANE | V4L2_CAP_STREAMING)) !=
        (V4L2_CAP_VIDEO_M2M_MPLANE | V4L2_CAP_STREAMING)) {
        fprintf(stderr, "PF06: not a streaming multiplanar M2M encoder\n"); goto done;
    }
    struct v4l2_format cf, rf;
    if (setup_format(fd, &cf, cap.type, w, h, codec) < 0 ||
        setup_format(fd, &rf, raw.type, w, h, V4L2_PIX_FMT_NV12) < 0) goto done;
    if (xioctl(fd, VIDIOC_G_FMT, &cf) < 0) { err("capture VIDIOC_G_FMT"); goto done; }
    show_format("capture after output format", &cf);
    if (cf.fmt.pix_mp.pixelformat != codec || cf.fmt.pix_mp.num_planes != 1) goto done;
    unsigned rw = rf.fmt.pix_mp.width, rh = rf.fmt.pix_mp.height;
    unsigned stride = rf.fmt.pix_mp.plane_fmt[0].bytesperline;
    size_t payload = rf.fmt.pix_mp.plane_fmt[0].sizeimage;
    if (!stride) stride = rw;
    if (!payload || rw < w || rh < h || rw > 2048 || rh > 1152 ||
        (rw & 1) || (rh & 1) || stride < rw || stride > 8192 ||
        payload < (size_t)stride * rh * 3/2 || payload > 32*1024*1024) {
        fprintf(stderr, "PF06: unsupported negotiated NV12 layout\n"); goto done;
    }
    struct v4l2_streamparm parm = {.type = raw.type};
    parm.parm.output.timeperframe.numerator = 1;
    parm.parm.output.timeperframe.denominator = fps;
    if (xioctl(fd, VIDIOC_S_PARM, &parm) < 0) { err("S_PARM"); goto done; }
    printf("PF06 requested %ufps, driver timeperframe=%u/%u\n", fps,
           parm.parm.output.timeperframe.numerator, parm.parm.output.timeperframe.denominator);
    if (parm.parm.output.timeperframe.numerator != 1 ||
        parm.parm.output.timeperframe.denominator != fps) {
        fprintf(stderr, "PF06 frame rate readback mismatch\n"); goto done;
    }
    try_control(fd, V4L2_CID_MPEG_VIDEO_BITRATE_MODE, V4L2_MPEG_VIDEO_BITRATE_MODE_VBR, "VBR");
    try_control(fd, V4L2_CID_MPEG_VIDEO_BITRATE, (int32_t)bitrate, "bitrate");
    try_control(fd, V4L2_CID_MPEG_VIDEO_GOP_SIZE, 120, "GOP");
    try_control(fd, V4L2_CID_MPEG_VIDEO_B_FRAMES, 0, "B-frames");
    struct v4l2_control readback = {.id = V4L2_CID_MPEG_VIDEO_BITRATE};
    if (xioctl(fd, VIDIOC_G_CTRL, &readback) < 0 || readback.value != (int32_t)bitrate) {
        fprintf(stderr, "PF06 bitrate readback mismatch\n"); goto done;
    }
    printf("PF06 B4 requested/confirmed bitrate=%u pattern=%s fps=%u\n", bitrate, argv[8], fps);

    if (alloc_queue(fd, &raw, 4) < 0 || alloc_queue(fd, &cap, 16) < 0) goto done;
    if (cap.count < 4) {
        fprintf(stderr, "PF06 insufficient capture buffer count\n"); goto done;
    }
    unsigned credit = cap.count - 2;
    if (credit > MAX_IN_FLIGHT) credit = MAX_IN_FLIGHT;
    size_t packet_size = 0;
    for (unsigned i = 0; i < cap.count; ++i)
        if (cap.bufs[i].len > packet_size) packet_size = cap.bufs[i].len;
    if (!packet_size || packet_size > 32*1024*1024) goto done;
    owned_packet = malloc(packet_size);
    if (!owned_packet) { err("allocate detached packet"); goto done; }
    printf("PF06 paced mode: %u fps, %u frames, raw=%u capture=%u max outstanding=%u\n",
           fps, FRAMES, raw.count, cap.count, credit);
    out = fopen(argv[5], "wb");
    if (!out) { err("open synthetic bitstream output"); goto done; }
    unsigned sent = 0, reclaimed = 0, packets = 0, keys = 0, errors = 0, last = 0;
    unsigned matched = 0, unmatched = 0, duplicates = 0, max_in_flight = 0;
    int raw_free[MAX_BUFS] = {0}, seen[FRAMES] = {0};
    int64_t submitted_at[FRAMES] = {0}, packet_latencies[FRAMES] = {0}, latency_sum = 0, latency_max = 0;
    int64_t steady_latencies[FRAMES] = {0};
    unsigned steady_count = 0, forced_requests = 0, forced_confirmed = 0, long_gaps = 0;
    int64_t max_gap = 0;
    size_t total = 0;
    for (unsigned i = 0; i < cap.count; ++i)
        if (queue_capture(fd, &cap, i) < 0) goto done;
    for (unsigned i = 0; i < raw.count; ++i) raw_free[i] = 1;
    // Prequeue only one input to start the driver; do not fill every raw slot.
    if (queue_output(fd, &raw, 0, 0, rw, rh, stride, payload, fps, pattern) < 0) goto done;
    raw_free[0] = 0;
    sent = 1;
    max_in_flight = 1;
    int64_t begin = now_us();
    submitted_at[0] = begin;
    if (stream_on(fd, &cap) < 0 || stream_on(fd, &raw) < 0) goto done;

    int drain = 0;
    int64_t start = now_us(), last_submit = start, progress = start;
    int64_t next_submit = start + 1000000 / fps;
    unsigned stalled = 0;
    while (now_us() - start < 40000000) {
        int work = 0, n = 0;
        struct v4l2_buffer b;
        struct v4l2_plane p;
        // Receive first; never let raw-buffer availability drive unlimited sends.
        while (!last && (n = dequeue(fd, &cap, &b, &p)) > 0) {
            work = 1;
            if (b.flags & V4L2_BUF_FLAG_ERROR) { ++errors; goto summary; }
            if (p.bytesused > cap.bufs[b.index].len || p.data_offset > p.bytesused) {
                fprintf(stderr, "PF06 invalid capture payload bounds\n"); ++errors; goto summary;
            }
            size_t len = p.bytesused - p.data_offset;
            if (len > packet_size) { ++errors; goto summary; }
            if (len) memcpy(owned_packet, (unsigned char *)cap.bufs[b.index].ptr + p.data_offset, len);
            // Copy and relinquish CAPTURE immediately, prior to disk I/O and logging.
            if (b.flags & V4L2_BUF_FLAG_LAST) last = 1;
            else if (queue_capture(fd, &cap, b.index) < 0) goto summary;
            if (len) {
                int64_t stamp = (int64_t)b.timestamp.tv_sec * 1000000 + b.timestamp.tv_usec;
                int frame = -1;
                for (unsigned i = 0; i < sent; ++i)
                    if (stamp == 1000000 + (int64_t)i * 1000000 / fps) { frame = (int)i; break; }
                if (frame < 0) ++unmatched;
                else if (seen[frame]) ++duplicates;
                else {
                    seen[frame] = 1; ++matched;
                    int64_t latency = now_us() - submitted_at[frame];
                    packet_latencies[frame] = latency;
                    if (frame > 0) steady_latencies[steady_count++] = latency;
                    if (force_at((unsigned)frame)) {
                        int key = !!(b.flags & V4L2_BUF_FLAG_KEYFRAME);
                        if (key) ++forced_confirmed;
                        printf("PF06 FORCE_RESULT frame=%d keyflag=%d latency_us=%lld\n",
                               frame, key, (long long)latency);
                    }
                    latency_sum += latency;
                    if (latency > latency_max) latency_max = latency;
                    progress = now_us();
                }
                if (fwrite(owned_packet, 1, len, out) != len) { err("write bitstream"); goto summary; }
                total += len; ++packets;
                keys += !!(b.flags & V4L2_BUF_FLAG_KEYFRAME);
                printf("PF06 packet=%u bytes=%zu frame=%d ts=%ld.%06ld flags=%#x sent=%u matched=%u latency_us=%lld\n",
                       packets, len, frame, (long)b.timestamp.tv_sec, (long)b.timestamp.tv_usec,
                       b.flags, sent, matched, (long long)(frame >= 0 ? packet_latencies[frame] : -1));
            }
        }
        if (n < 0) goto summary;
        // Reclaimed raw buffers are reusable, but do not restore encode credits.
        while ((n = dequeue(fd, &raw, &b, &p)) > 0) {
            if (raw_free[b.index] || (b.flags & V4L2_BUF_FLAG_ERROR)) { ++errors; goto summary; }
            raw_free[b.index] = 1;
            ++reclaimed; work = 1;
        }
        if (n < 0) goto summary;
        int64_t now = now_us();
        if (!drain && !stalled && sent < FRAMES && now >= next_submit && sent - matched < credit) {
            for (unsigned i = 0; i < raw.count; ++i) {
                if (!raw_free[i]) continue;
                // Start-to-start spacing. Never catch up by bursting late frames.
                submitted_at[sent] = now_us();
                if (force_at(sent)) {
                    struct v4l2_control force = {.id = V4L2_CID_MPEG_VIDEO_FORCE_KEY_FRAME, .value = 0};
                    if (xioctl(fd, VIDIOC_S_CTRL, &force) < 0) {
                        err("force keyframe"); ++errors; goto summary;
                    }
                    ++forced_requests;
                    printf("PF06 FORCE_REQUEST frame=%u\n", sent);
                }
                int64_t gap = submitted_at[sent] - last_submit;
                if (gap > max_gap) max_gap = gap;
                if (gap > 2*1000000/fps) ++long_gaps;
                if (queue_output(fd, &raw, i, sent, rw, rh, stride, payload, fps, pattern) < 0) goto summary;
                raw_free[i] = 0;
                last_submit = submitted_at[sent];
                next_submit = last_submit + 1000000 / fps;
                ++sent; work = 1;
                if (sent - matched > max_in_flight) max_in_flight = sent - matched;
                break;
            }
        }
        // Wait for credited pictures (not just raw consumption) before STOP.
        // If missing output stalls progress, allow one bounded drain to capture
        // any delayed frames; partial submission remains a failure.
        now = now_us();
        if (sent < FRAMES && now - progress >= 2000000 && now - last_submit >= 2000000) stalled = 1;
        if (!drain && (sent == FRAMES || stalled) && reclaimed == sent &&
            (matched == sent || now - last_submit >= 2000000)) {
            struct v4l2_encoder_cmd stop = {.cmd = V4L2_ENC_CMD_STOP};
            if (xioctl(fd, VIDIOC_ENCODER_CMD, &stop) == 0) {
                drain = 1; printf("PF06 drain STOP accepted, submitted=%u matched=%u\n", sent, matched);
            } else {
                drain = -1; printf("PF06 drain STOP unavailable: %s\n", strerror(errno));
            }
            progress = now_us();
        }
        if (last && reclaimed == sent) break;
        if (drain != 0 && reclaimed == sent && now_us() - progress >= 2000000) {
            printf("PF06 drain idle deadline reached\n"); break;
        }
        // Poll capture only; POLLOUT can stay ready when pacing prevents a send.
        struct pollfd pd = {.fd = fd, .events = POLLIN};
        int64_t wait_us = work ? 0 : 1000;
        if (!work && !drain && !stalled && sent < FRAMES && sent - matched < credit) {
            int64_t until = next_submit - now_us();
            if (until > 0 && until < wait_us) wait_us = until;
        }
        struct timespec poll_timeout = {.tv_nsec = wait_us * 1000};
        int pr = ppoll(&pd, 1, &poll_timeout, NULL);
        if (pr < 0 && errno != EINTR) { err("poll"); goto summary; }
        if (pd.revents & (POLLHUP | POLLNVAL)) { fprintf(stderr, "PF06 device disconnected\n"); goto summary; }
        if (!work && pr > 0 && !(pd.revents & POLLIN)) {
            struct timespec ts = {.tv_nsec = (wait_us > 0 && wait_us < 200 ? wait_us : 200) * 1000}; nanosleep(&ts, NULL);
        }
    }
    if (sent == FRAMES && reclaimed == FRAMES && matched == FRAMES && !unmatched && !duplicates &&
        total && !errors && last && drain == 1)
        rc = (forced_requests == 4 && forced_confirmed == 4) ? 0 : 4;
    // Only continue the matrix on an explicitly clean drain with missing
    // pictures. IOCTL, transport, timeout and unknown timestamp failures remain fatal.
    else if (sent && reclaimed == sent && matched < sent && !unmatched && !duplicates &&
             total && !errors && last && drain == 1) rc = 3;
summary:
    qsort(steady_latencies, steady_count, sizeof(steady_latencies[0]), i64_cmp);
    printf("PF06 TIMING startup_packet_ms=%.3f steady_samples=%u p50_ms=%.3f p95_ms=%.3f p99_ms=%.3f max_gap_ms=%.3f gaps_gt_two_periods=%u\n",
           packet_latencies[0]/1000.0, steady_count,
           percentile(steady_latencies, steady_count, 50)/1000.0,
           percentile(steady_latencies, steady_count, 95)/1000.0,
           percentile(steady_latencies, steady_count, 99)/1000.0,
           max_gap/1000.0, long_gaps);
    printf("PF06 RECOVERY forced_requests=%u matched_keyflags=%u\n", forced_requests, forced_confirmed);
    printf("PF06 SUMMARY submitted=%u reclaimed=%u packets=%u matched=%u unmatched=%u duplicates=%u "
           "bytes=%zu keyflags=%u errors=%u max_in_flight=%u drain=%d last=%u stalled=%u elapsed_ms=%.3f "
           "submit_span_ms=%.3f paced_submit_fps=%.2f mean_packet_ms=%.3f max_packet_ms=%.3f rc=%d\n",
           sent, reclaimed, packets, matched, unmatched, duplicates, total, keys, errors, max_in_flight,
           drain, last, stalled, (now_us()-start)/1000.0, (last_submit-start)/1000.0,
           last_submit > start ? (sent-1)*1000000.0/(last_submit-start) : 0.0,
           matched ? latency_sum/1000.0/matched : 0.0, latency_max/1000.0, rc);
    printf("PF06 missing frame indexes:");
    for (unsigned i = 0; i < sent; ++i) if (!seen[i]) printf(" %u", i);
    printf("\n");
    if (fflush(out) != 0) rc = 1;
done:
    free(owned_packet);
    if (free_queue(fd, &raw) < 0) rc = 1;
    if (free_queue(fd, &cap) < 0) rc = 1;
    if (out && fclose(out) != 0) rc = 1;
    close(fd);
    return rc;
}
