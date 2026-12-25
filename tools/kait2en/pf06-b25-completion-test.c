// Exercise the production V4L2 dequeue path without hardware.
#define _GNU_SOURCE
#include <assert.h>
#include <stdarg.h>
#include <stdio.h>
#include <sys/ioctl.h>
static int mock_ioctl(int fd, unsigned long request, ...);
#define ioctl mock_ioctl
#include "../../crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c"
#undef ioctl

static unsigned bytes, offset, flags, q_count;
static uint64_t timestamp;
static int dq_error;
static unsigned char backing[16];

static int mock_ioctl(int fd, unsigned long request, ...) {
    (void)fd;
    va_list args;
    va_start(args, request);
    struct v4l2_buffer *b = va_arg(args, void *);
    va_end(args);
    if (request == VIDIOC_QBUF) { ++q_count; return 0; }
    assert(request == VIDIOC_DQBUF);
    if (dq_error) { errno = dq_error; return -1; }
    b->index = 0;
    b->length = 1;
    b->flags = flags;
    b->timestamp.tv_sec = timestamp / 1000000;
    b->timestamp.tv_usec = timestamp % 1000000;
    b->m.planes[0].bytesused = bytes;
    b->m.planes[0].data_offset = offset;
    return 0;
}

static struct pf_t2 session(void) {
    struct pf_t2 s = {0};
    s.cap.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
    s.cap.started = 1;
    s.cap.count = 1;
    s.cap.buffers[0] = (struct mapping){backing, sizeof(backing)};
    s.packet_capacity = sizeof(backing);
    s.pending = 1;
    s.tags[0] = 1000010;
    bytes = offset = flags = q_count = 0;
    timestamp = s.tags[0];
    dq_error = 0;
    return s;
}

static int poll_one(struct pf_t2 *s, int enabled) {
    unsigned char payload[sizeof(backing)] = {0};
    size_t len = 999;
    uint64_t tag = 0;
    int key = -1;
    int rc = pf_t2_poll(s, payload, sizeof(payload), &len, &tag, &key, enabled);
    if (rc == 3) {
        assert(len == 0 && key == 0 && tag == timestamp);
        assert(q_count == 1 && s->pending == 0 && !s->tags[0]);
    }
    if (rc == 1) {
        assert(len == bytes && key == !!(flags & V4L2_BUF_FLAG_KEYFRAME) && tag == timestamp);
        assert(q_count == 1 && s->pending == 0 && !s->tags[0]);
    }
    return rc;
}

int main(void) {
    struct pf_t2 s = session();
    assert(poll_one(&s, 0) == -EPROTO && s.failed && s.pending == 1 && !q_count);
    s = session();
    assert(poll_one(&s, 1) == 3 && !s.failed);
    assert(poll_one(&s, 1) == -EPROTO && s.failed); // duplicate
    s = session(); timestamp++;
    assert(poll_one(&s, 1) == -EPROTO && s.failed && s.pending == 1);
    unsigned invalid[] = {V4L2_BUF_FLAG_ERROR, V4L2_BUF_FLAG_KEYFRAME,
        V4L2_BUF_FLAG_PFRAME, V4L2_BUF_FLAG_BFRAME, V4L2_BUF_FLAG_LAST};
    for (unsigned i=0; i<sizeof(invalid)/sizeof(invalid[0]); ++i) {
        s = session(); flags = invalid[i];
        assert(poll_one(&s, 1) == -EPROTO && s.failed && s.pending == 1);
    }
    s = session(); bytes = offset = 2;
    assert(poll_one(&s, 1) == -EPROTO && s.failed && s.pending == 1);
    s = session(); dq_error = ENODEV;
    assert(poll_one(&s, 1) == -ENODEV && s.failed && s.pending == 1);
    s = session(); dq_error = EAGAIN;
    assert(poll_one(&s, 1) == 0 && !s.failed && s.pending == 1);
    s = session(); bytes = 4; flags = V4L2_BUF_FLAG_KEYFRAME;
    assert(poll_one(&s, 0) == 1);
    s = session(); bytes = 4;
    assert(poll_one(&s, 1) == 1);
    s = session(); s.pending = 0; s.tags[0] = 0; s.stopping = 1;
    flags = V4L2_BUF_FLAG_LAST;
    assert(poll_one(&s, 1) == 2 && s.eos && !s.failed && !q_count);
    puts("PF06 B25 production C completion tests PASS");
    return 0;
}
