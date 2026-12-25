// SPDX-License-Identifier: MIT OR Apache-2.0
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <linux/videodev2.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

enum { MAX_BUFS = 32, MAX_PENDING = 4 };
struct mapping { void *ptr; size_t len; };
struct queue {
    unsigned type, count;
    int started;
    struct mapping buffers[MAX_BUFS];
};
struct pf_t2 {
    int fd, failed, stopping, eos;
    struct queue raw, cap;
    unsigned width, height, stride;
    size_t input_size, image_size, packet_capacity;
    unsigned pending, credit;
    uint64_t tags[MAX_PENDING], last_tag;
    int free_raw[MAX_BUFS];
};

static int ctl(int fd, unsigned long request, void *arg) {
    int r;
    do { r = ioctl(fd, request, arg); } while (r < 0 && errno == EINTR);
    return r < 0 ? -errno : 0;
}
static int poison(struct pf_t2 *s, int r) {
    s->failed = 1;
    return r < 0 && r != -EAGAIN ? r : -EIO;
}
static void buffer(struct v4l2_buffer *b, struct v4l2_plane *p, unsigned type, unsigned index) {
    memset(b, 0, sizeof(*b)); memset(p, 0, sizeof(*p));
    b->type = type; b->memory = V4L2_MEMORY_MMAP; b->index = index;
    b->length = 1; b->m.planes = p;
}
static int alloc_queue(int fd, struct queue *q, unsigned requested) {
    struct v4l2_requestbuffers req = {
        .count = requested, .type = q->type, .memory = V4L2_MEMORY_MMAP
    };
    int rc = ctl(fd, VIDIOC_REQBUFS, &req);
    if (rc < 0) return rc;
    if (!req.count || req.count > MAX_BUFS) return -EPROTO;
    q->count = req.count;
    for (unsigned i=0; i<q->count; ++i) {
        struct v4l2_buffer b; struct v4l2_plane p;
        buffer(&b, &p, q->type, i);
        rc = ctl(fd, VIDIOC_QUERYBUF, &b);
        if (rc < 0) return rc;
        if (b.length != 1 || !p.length || p.length > 32u*1024*1024) return -EPROTO;
        void *m = mmap(NULL, p.length, PROT_READ|PROT_WRITE, MAP_SHARED, fd, p.m.mem_offset);
        if (m == MAP_FAILED) return -errno;
        q->buffers[i] = (struct mapping){ m, p.length };
    }
    return 0;
}
static int release_queue(int fd, struct queue *q) {
    int rc=0;
    if (q->started) rc=ctl(fd, VIDIOC_STREAMOFF, &q->type);
    for (unsigned i=0; i<q->count; ++i)
        if (q->buffers[i].ptr && munmap(q->buffers[i].ptr,q->buffers[i].len)<0 && !rc) rc=-errno;
    if (q->count) {
        struct v4l2_requestbuffers req = {.type=q->type,.memory=V4L2_MEMORY_MMAP};
        int r=ctl(fd,VIDIOC_REQBUFS,&req); if (!rc) rc=r;
    }
    return rc;
}
int pf_t2_close(struct pf_t2 *s) {
    if (!s) return 0;
    int raw=release_queue(s->fd,&s->raw), cap=release_queue(s->fd,&s->cap);
    int rc=close(s->fd)<0 ? -errno : 0;
    free(s);
    return raw ? raw : cap ? cap : rc;
}
static int capture_q(struct pf_t2 *s,unsigned i) {
    struct v4l2_buffer b; struct v4l2_plane p;
    buffer(&b,&p,s->cap.type,i);
    p.length=(uint32_t)s->cap.buffers[i].len;
    return ctl(s->fd,VIDIOC_QBUF,&b);
}
static int get_format(int fd, unsigned type, unsigned w,unsigned h,unsigned pix,struct v4l2_format *fmt) {
    *fmt=(struct v4l2_format){.type=type};
    fmt->fmt.pix_mp.width=w; fmt->fmt.pix_mp.height=h;
    fmt->fmt.pix_mp.pixelformat=pix; fmt->fmt.pix_mp.field=V4L2_FIELD_NONE;
    fmt->fmt.pix_mp.num_planes=1;
    int rc=ctl(fd,VIDIOC_S_FMT,fmt);
    if (rc<0) return rc;
    return fmt->fmt.pix_mp.pixelformat==pix && fmt->fmt.pix_mp.num_planes==1 ? 0 : -EPROTO;
}
static int control(int fd,unsigned id,int value) {
    struct v4l2_control c={.id=id,.value=value};
    int rc=ctl(fd,VIDIOC_S_CTRL,&c);
    if (rc<0) return rc;
    rc=ctl(fd,VIDIOC_G_CTRL,&c);
    if (rc<0) return rc;
    return c.value==value ? 0 : -EPROTO;
}

// Owns the fd, mappings and all queue state. No implicit device selection.
int pf_t2_open(const char *path,unsigned codec,unsigned w,unsigned h,unsigned fps,unsigned bitrate,
               struct pf_t2 **out) {
    if (!out) return -EINVAL;
    *out=NULL;
    if (!path || (codec!=1 && codec!=2) || !((w==1280 && h==720)||(w==1920 && h==1080)) ||
        (fps!=30 && fps!=60) || bitrate<100000 || bitrate>100000000) return -EINVAL;
    int fd=open(path,O_RDWR|O_NONBLOCK|O_CLOEXEC);
    if (fd<0) return -errno;
    struct pf_t2 *s=calloc(1,sizeof(*s));
    if (!s) {close(fd);return -ENOMEM;}
    s->fd=fd; s->raw.type=V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE; s->cap.type=V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
    struct v4l2_capability info={0};
    int rc=ctl(fd,VIDIOC_QUERYCAP,&info);
    if (rc<0) goto fail;
    if (strncmp((const char *)info.driver,"t2-sidecar",sizeof(info.driver))!=0 ||
        strncmp((const char *)info.card,"Apple T2 Sidecar Encoder",sizeof(info.card))!=0) {
        rc=-ENODEV;goto fail;
    }
    uint32_t caps=(info.capabilities&V4L2_CAP_DEVICE_CAPS)?info.device_caps:info.capabilities;
    if ((caps&(V4L2_CAP_VIDEO_M2M_MPLANE|V4L2_CAP_STREAMING)) !=
        (V4L2_CAP_VIDEO_M2M_MPLANE|V4L2_CAP_STREAMING)) {rc=-ENOTSUP;goto fail;}
    unsigned coded=codec==1?V4L2_PIX_FMT_H264:V4L2_PIX_FMT_HEVC;
    struct v4l2_format cap,raw;
    if ((rc=get_format(fd,s->cap.type,w,h,coded,&cap))<0 ||
        (rc=get_format(fd,s->raw.type,w,h,V4L2_PIX_FMT_NV12,&raw))<0 ||
        (rc=ctl(fd,VIDIOC_G_FMT,&cap))<0) goto fail;
    if (cap.fmt.pix_mp.pixelformat!=coded || cap.fmt.pix_mp.num_planes!=1 ||
        cap.fmt.pix_mp.width!=w || cap.fmt.pix_mp.height!=h ||
        raw.fmt.pix_mp.width!=w || raw.fmt.pix_mp.height!=h) {rc=-EPROTO;goto fail;}
    s->width=w; s->height=h; s->stride=raw.fmt.pix_mp.plane_fmt[0].bytesperline;
    s->image_size=raw.fmt.pix_mp.plane_fmt[0].sizeimage; s->input_size=(size_t)w*h*3/2;
    if (s->stride<w || s->stride>8192 || s->image_size<(size_t)s->stride*h*3/2 ||
        s->image_size>32u*1024*1024) {rc=-EPROTO;goto fail;}
    struct v4l2_streamparm parm={.type=s->raw.type};
    parm.parm.output.timeperframe=(struct v4l2_fract){1,fps};
    if ((rc=ctl(fd,VIDIOC_S_PARM,&parm))<0) goto fail;
    if (parm.parm.output.timeperframe.numerator!=1 || parm.parm.output.timeperframe.denominator!=fps) {
        rc=-EPROTO;goto fail;
    }
    if ((rc=control(fd,V4L2_CID_MPEG_VIDEO_BITRATE_MODE,V4L2_MPEG_VIDEO_BITRATE_MODE_VBR))<0 ||
        (rc=control(fd,V4L2_CID_MPEG_VIDEO_BITRATE,(int)bitrate))<0 ||
        (rc=control(fd,V4L2_CID_MPEG_VIDEO_GOP_SIZE,120))<0 ||
        (rc=control(fd,V4L2_CID_MPEG_VIDEO_B_FRAMES,0))<0) goto fail;
    if ((rc=alloc_queue(fd,&s->raw,4))<0 || (rc=alloc_queue(fd,&s->cap,16))<0) goto fail;
    if (s->cap.count<4) {rc=-ENOSPC;goto fail;}
    s->credit=s->cap.count-2;
    if (s->credit>MAX_PENDING) s->credit=MAX_PENDING;
    for (unsigned i=0;i<s->raw.count;++i) {
        if (s->raw.buffers[i].len<s->image_size) {rc=-EPROTO;goto fail;}
        s->free_raw[i]=1;
    }
    for(unsigned i=0;i<s->cap.count;++i) {
        if(s->cap.buffers[i].len>s->packet_capacity) s->packet_capacity=s->cap.buffers[i].len;
        if ((rc=capture_q(s,i))<0) goto fail;
    }
    *out=s;return 0;
fail:
    pf_t2_close(s);return rc;
}
size_t pf_t2_packet_capacity(const struct pf_t2 *s) {return s->packet_capacity;}
unsigned pf_t2_credit(const struct pf_t2 *s) {return s->credit;}

static int reclaim(struct pf_t2 *s) {
    if (!s->raw.started) return 0;
    for (;;) {
        struct v4l2_buffer b;struct v4l2_plane p;
        buffer(&b,&p,s->raw.type,0);
        int rc=ctl(s->fd,VIDIOC_DQBUF,&b);
        if (rc==-EAGAIN) return 0;
        if (rc<0) return poison(s,rc);
        if (b.index>=s->raw.count || b.length!=1 || s->free_raw[b.index] ||
            (b.flags&V4L2_BUF_FLAG_ERROR)) return poison(s,-EPROTO);
        s->free_raw[b.index]=1;
    }
}

// Copies tight NV12 into a free MMAP slot. Credits retire on encoded output.
int pf_t2_submit(struct pf_t2 *s,const uint8_t *input,size_t len,uint64_t tag,int force) {
    if (!s || !input || len!=s->input_size || !tag || tag<=s->last_tag ||
        tag>INT64_MAX || s->stopping || s->failed) return -EINVAL;
    int rc=reclaim(s);if(rc<0)return rc;
    if (s->pending>=s->credit) return -EAGAIN;
    unsigned i=0,j=0;
    while(i<s->raw.count&&!s->free_raw[i])++i;
    while(j<MAX_PENDING&&s->tags[j])++j;
    if(i==s->raw.count) return -EAGAIN;
    if(j==MAX_PENDING) return poison(s,-EPROTO);
    unsigned char *dst=s->raw.buffers[i].ptr;
    size_t plane=(size_t)s->stride*s->height;
    memset(dst,16,plane);memset(dst+plane,128,s->image_size-plane);
    for(unsigned row=0;row<s->height;++row)
        memcpy(dst+(size_t)row*s->stride,input+(size_t)row*s->width,s->width);
    const unsigned char *uv=input+(size_t)s->width*s->height;
    for(unsigned row=0;row<s->height/2;++row)
        memcpy(dst+plane+(size_t)row*s->stride,uv+(size_t)row*s->width,s->width);
    if(force) {
        struct v4l2_control c={.id=V4L2_CID_MPEG_VIDEO_FORCE_KEY_FRAME};
        if((rc=ctl(s->fd,VIDIOC_S_CTRL,&c))<0)return poison(s,rc);
    }
    struct v4l2_buffer b;struct v4l2_plane p;
    buffer(&b,&p,s->raw.type,i);
    p.length=(uint32_t)s->raw.buffers[i].len;p.bytesused=(uint32_t)s->image_size;
    b.timestamp.tv_sec=tag/1000000;b.timestamp.tv_usec=tag%1000000;
    if((rc=ctl(s->fd,VIDIOC_QBUF,&b))<0)return poison(s,rc);
    s->free_raw[i]=0;s->tags[j]=tag;s->last_tag=tag;++s->pending;
    if(!s->raw.started) {
        if((rc=ctl(s->fd,VIDIOC_STREAMON,&s->cap.type))<0)return poison(s,rc);
        s->cap.started=1;
        if((rc=ctl(s->fd,VIDIOC_STREAMON,&s->raw.type))<0)return poison(s,rc);
        s->raw.started=1;
    }
    return 0;
}

// Returns 1 for an AU, 0 for not ready, 2 for EOS, 3 for an explicit skip.
int pf_t2_poll(struct pf_t2 *s,uint8_t *dst,size_t capacity,size_t *len,uint64_t *tag,int *key,int allow_empty) {
    if(!s||!dst||!len||!tag||!key||capacity<s->packet_capacity||s->failed)return -EINVAL;
    if(s->eos)return 2;
    if(!s->cap.started)return 0;
    struct v4l2_buffer b;struct v4l2_plane p;
    buffer(&b,&p,s->cap.type,0);
    int rc=ctl(s->fd,VIDIOC_DQBUF,&b);
    if (rc==-EAGAIN) return reclaim(s);
    if(rc<0)return poison(s,rc);
    if(b.index>=s->cap.count||b.length!=1||(b.flags&V4L2_BUF_FLAG_ERROR)||
       p.bytesused>s->cap.buffers[b.index].len||p.data_offset>p.bytesused) return poison(s,-EPROTO);
    *len=p.bytesused-p.data_offset;
    int last=!!(b.flags&V4L2_BUF_FLAG_LAST);
    if(last&&!s->stopping)return poison(s,-EPROTO);
    // Only the verified diagnostic module exposes successful empty replies.
    int empty=!*len && !last;
    if(empty && (!allow_empty || p.bytesused || p.data_offset ||
        (b.flags & (V4L2_BUF_FLAG_KEYFRAME|V4L2_BUF_FLAG_PFRAME|
                    V4L2_BUF_FLAG_BFRAME))))
        return poison(s,-EPROTO);
    if(*len || empty) {
        if(b.timestamp.tv_sec<0 || b.timestamp.tv_usec<0 || b.timestamp.tv_usec>=1000000 ||
           (uint64_t)b.timestamp.tv_sec>INT64_MAX/1000000) return poison(s,-EPROTO);
        *tag=(uint64_t)b.timestamp.tv_sec*1000000+(uint64_t)b.timestamp.tv_usec;
        unsigned j=0;while(j<MAX_PENDING&&s->tags[j]!=*tag)++j;
        if(!*tag||j==MAX_PENDING||!s->pending)return poison(s,-EPROTO);
        if(*len) memcpy(dst,(uint8_t*)s->cap.buffers[b.index].ptr+p.data_offset,*len);
        *key=!!(b.flags&V4L2_BUF_FLAG_KEYFRAME);
        s->tags[j]=0;--s->pending;
    }
    if(!last) {
        if((rc=capture_q(s,b.index))<0)return poison(s,rc);
    } else {
        if(s->pending)return poison(s,-EPROTO);
        s->eos=1;
    }
    if((rc=reclaim(s))<0)return rc;
    return empty?3:*len?1:2;
}

// Drain after every submitted timestamp has returned, as in the hardware probe.
int pf_t2_stop(struct pf_t2 *s) {
    if(!s||s->failed||!s->raw.started)return -EINVAL;
    if(s->stopping)return 0;
    int rc=reclaim(s);if(rc<0)return rc;
    if(s->pending)return -EAGAIN;
    for(unsigned i=0;i<s->raw.count;++i)if(!s->free_raw[i])return -EAGAIN;
    struct v4l2_encoder_cmd stop={.cmd=V4L2_ENC_CMD_STOP};
    if((rc=ctl(s->fd,VIDIOC_ENCODER_CMD,&stop))<0)return poison(s,rc);
    s->stopping=1;return 0;
}
