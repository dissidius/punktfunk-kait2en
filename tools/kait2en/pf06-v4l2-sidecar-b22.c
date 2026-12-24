// SPDX-License-Identifier: MIT OR Apache-2.0
// Standalone timing/credit probe using the unmodified Build 23 native bridge.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <linux/videodev2.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

static FILE *trace;
static volatile sig_atomic_t interrupted;
static uint64_t now_us(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) < 0) abort();
    return (uint64_t)ts.tv_sec * 1000000 + (uint64_t)ts.tv_nsec / 1000;
}
static uint64_t timestamp(const struct v4l2_buffer *b) {
    return (uint64_t)b->timestamp.tv_sec * 1000000 + (uint64_t)b->timestamp.tv_usec;
}
static int traced_ioctl(int fd, unsigned long request, void *arg) {
    int queue = request == VIDIOC_QBUF || request == VIDIOC_DQBUF;
    struct v4l2_buffer *b = queue ? arg : NULL;
    uint64_t before = queue && request == VIDIOC_QBUF ? timestamp(b) : 0;
    uint64_t start = now_us();
    int rc = ioctl(fd, request, arg), saved = errno;
    uint64_t end = now_us();
    if (queue && (rc == 0 || saved != EAGAIN)) {
        fprintf(trace, "%" PRIu64 "\t%" PRIu64 "\t%s\t%u\t%u\t%" PRIu64 "\t%" PRIu64 "\t%u\t%u\t0x%x\t%d\n",
                start, end, request == VIDIOC_QBUF ? "Q" : "DQ", b->type,
                b->index, before, timestamp(b), b->sequence,
                b->length == 1 && b->m.planes ? b->m.planes[0].bytesused : 0,
                b->flags, rc < 0 ? saved : 0);
    } else if (!queue && rc < 0) {
        fprintf(stderr, "PF06 ioctl request=0x%lx errno=%d (%s)\n", request, saved, strerror(saved));
    }
    errno = saved;
    return rc;
}
#define ioctl traced_ioctl
#include "pf06-t2-sidecar-native-b22.c"
#undef ioctl

#ifndef PF06_GUARD_TEST
#define PF06_GUARD_TEST 0
#endif
#ifndef PF06_WIDTH
#define PF06_WIDTH 1280
#define PF06_HEIGHT 720
#define PF06_PRESSURE_FRAMES 600
#endif
#ifndef PF06_IDR_PLAN
#define PF06_IDR_PLAN 0
#endif
_Static_assert(PF06_IDR_PLAN >= 0 && PF06_IDR_PLAN <= 3, "valid IDR plan");
#ifndef PF06_CONFIG_FPS
#define PF06_CONFIG_FPS 60
#endif
#ifndef PF06_PACE_FPS
#define PF06_PACE_FPS 60
#endif
_Static_assert((PF06_CONFIG_FPS == 30 || PF06_CONFIG_FPS == 60) &&
               (PF06_PACE_FPS == 30 || PF06_PACE_FPS == 60) &&
               PF06_PACE_FPS <= PF06_CONFIG_FPS, "supported cadence pair");
enum { WIDTH = PF06_WIDTH, HEIGHT = PF06_HEIGHT, FPS = PF06_CONFIG_FPS,
       PACE_US = (1000000 + PF06_PACE_FPS - 1) / PF06_PACE_FPS,
       PRESSURE_FRAMES = PF06_PRESSURE_FRAMES,
       FRAMES = PRESSURE_FRAMES > 900 ? PRESSURE_FRAMES : 900 };
_Static_assert(WIDTH % 64 == 0 && HEIGHT % 36 == 0 && WIDTH / 64 == HEIGHT / 36,
               "expected a 64 by 36 sampling grid");
_Static_assert(PRESSURE_FRAMES % 600 == 0, "expected complete pressure cycles");
// Serialize startup to avoid overlapping the first large access unit.
static int serial_at(unsigned frame) { return frame < 4; }
static unsigned pace_at(unsigned frame) { (void)frame; return PACE_US; }
static void on_signal(int sig) { (void)sig; interrupted = 1; }
static void nap(void) { struct timespec ts = {.tv_nsec = 200000}; nanosleep(&ts, NULL); }
static int forced(unsigned i, int pressure) {
    if (!pressure) return i == 173 || i == 503 || i == 733;
    i %= 600;
    // Preserve the pictures and scene-cut IDRs; change only one off-cut request.
    if (i == 263 || i == 503) return 1;
    if (PF06_IDR_PLAN == 2) return i == 95;
    if (PF06_IDR_PLAN == 1) return 0;
    return i == 73 || (PF06_IDR_PLAN == 3 && i == 390);
}
static unsigned force_count(void) {
    return PF06_IDR_PLAN == 1 ? 2 : PF06_IDR_PLAN == 3 ? 4 : 3;
}
static uint64_t interval(unsigned i, int jitter) {
    if (!jitter) return 16667;
    // Sparse gaps without a catch-up burst, as on a variable-cadence desktop.
    if (i % 97 == 0) return 66667;
    if (i % 17 == 0) return 33333;
    if (i % 5 == 0) return 25000;
    return 16667;
}
static uint64_t frame_tag(unsigned i, int elapsed, uint64_t since_start) {
    return 1000000 + (elapsed ? since_start : (uint64_t)i * 1000000 / PF06_PACE_FPS);
}
static void fill(uint8_t *nv12, unsigned frame) {
    uint8_t *uv = nv12 + WIDTH * HEIGHT;
    int light = (frame / 300) % 2;
    if (light) {
        unsigned left = frame * 2 % (WIDTH - 96);
        memset(nv12, 64, WIDTH * HEIGHT);
        memset(uv, 128, WIDTH * HEIGHT / 2);
        for (unsigned y = HEIGHT/3; y < HEIGHT/3 + 96; ++y)
            memset(nv12 + y * WIDTH + left, 200, 96);
    } else {
        for (unsigned y = 0; y < HEIGHT; ++y) {
            for (unsigned x = 0; x < WIDTH;) {
                unsigned bx = x + frame * 7, n = 48 - bx % 48;
                if (n > WIDTH - x) n = WIDTH - x;
                memset(nv12 + y * WIDTH + x, ((bx / 48 + y / 32) & 1) ? 188 : 48, n);
                x += n;
            }
        }
        uint8_t row[WIDTH];
        for (unsigned x = 0; x < WIDTH; x += 2) row[x+1] = 176 - (frame * 2 + x/4) % 80;
        for (unsigned y = 0; y < HEIGHT/2; ++y) {
            for (unsigned x = 0; x < WIDTH; x += 2) row[x] = 80 + (frame * 3 + y) % 80;
            memcpy(uv + y * WIDTH, row, WIDTH);
        }
    }
}
// Deterministic textured tiles pan in separate bands. Each cut changes
// the texture. The moving patch changes independently of camera motion.
static uint8_t texture[HEIGHT][2 * WIDTH];
static uint32_t mix_bits(uint32_t x) {
    x ^= x >> 16;
    x *= 0x7feb352dU;
    x ^= x >> 15;
    x *= 0x846ca68bU;
    return x ^ (x >> 16);
}
static void detail(uint8_t *dst, unsigned frame) {
    if (frame % 150 == 0) {
        unsigned scene = frame / 150;
        for (unsigned y=0; y<HEIGHT; ++y) {
            for (unsigned x=0; x<WIDTH; ++x) {
                unsigned tile = (x/24) + 83 * (y/24) + 7001 * scene;
                unsigned grain = mix_bits(x + WIDTH*y + scene*1000003);
                texture[y][x] = 20 + (mix_bits(tile) & 127) + (grain & 63);
            }
            memcpy(texture[y]+WIDTH, texture[y], WIDTH);
        }
    }
    unsigned left = 2 * ((frame*7) % ((WIDTH-320)/2));
    for (unsigned y=0; y<HEIGHT; ++y) {
        unsigned shift = (frame*(3+2*(y/120)) + y/4) % WIDTH;
        uint8_t *line = dst + y*WIDTH;
        memcpy(line, texture[y]+shift, WIDTH);
        if (y>=240 && y<432) {
            unsigned offset = (frame*37+y*11) % WIDTH;
            memcpy(line+left, texture[(y+frame*13)%HEIGHT]+offset, 320);
        }
    }
    uint8_t *uv = dst + WIDTH*HEIGHT;
    for (unsigned y=0; y<HEIGHT/2; ++y) {
        for (unsigned x=0; x<WIDTH; x+=2) {
            uv[y*WIDTH+x] = 80+((y/8+frame/2)*13+x/32*7)%96;
            uv[y*WIDTH+x+1] = 80+((x/16+frame/3)*7+y/12*11)%96;
        }
    }
}
// Sample the same 64 by 36 luma grid in both arms before submission.
enum { STEP = WIDTH / 64, SAMPLES = WIDTH / STEP * (HEIGHT / STEP), CUT_SUM = 40 * SAMPLES };
struct detector { uint8_t last[SAMPLES]; int valid; };
static unsigned difference(struct detector *d, const uint8_t *input) {
    unsigned sum = 0, k = 0;
    for (unsigned y = STEP/2; y < HEIGHT; y += STEP) {
        for (unsigned x = STEP/2; x < WIDTH; x += STEP) {
            uint8_t value = input[y * WIDTH + x];
            sum += (unsigned)abs((int)value - d->last[k]);
            d->last[k++] = value;
        }
    }
    if (d->valid) return sum;
    d->valid = 1;
    return 0;
}

static const char *probe_stage(void) {
    if (PF06_GUARD_TEST == 4) return "B22";
    if (PF06_GUARD_TEST == 3) return "B15";
    if (PF06_GUARD_TEST == 2) return "B14";
    if (PF06_GUARD_TEST) return "B13";
    return PRESSURE_FRAMES > 600 ? "B12" : "B11";
}

static int cut_selftest(void) {
    struct detector d = {0};
    static uint8_t image[WIDTH * HEIGHT * 3 / 2];
    unsigned cuts = 0, max_normal = 0, min_cut = 255 * SAMPLES;
    for (unsigned i = 0; i < PRESSURE_FRAMES; ++i) {
        detail(image, i);
        unsigned sum = difference(&d, image);
        int expected = i > 0 && i % 150 == 0;
        if ((sum >= CUT_SUM) != expected) return 1;
        if (expected) {
            ++cuts;
            if (sum < min_cut) min_cut = sum;
        } else if (sum > max_normal) max_normal = sum;
    }
    printf("PF06 %s detector cuts=%u max_motion=%.3f min_cut=%.3f threshold=%.1f\n",
           probe_stage(), cuts, (double)max_normal/SAMPLES, (double)min_cut/SAMPLES, (double)CUT_SUM/SAMPLES);
    return cuts != PRESSURE_FRAMES / 150 - 1;
}

struct record { uint64_t tag, accepted, received; int key, request; unsigned sum, dropped; };
static int locate(const struct record *r, unsigned n, uint64_t tag) {
    for (unsigned i = 0; i < n; ++i) if (r[i].tag == tag) return (int)i;
    return -1;
}
static int cmp_u64(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}
static void stats(const struct record *r, unsigned sent) {
    uint64_t delays[FRAMES], gaps[FRAMES]; unsigned n = 0, g = 0;
    for (unsigned i = 0; i < sent; ++i) {
        if (r[i].received && r[i].received >= r[i].accepted) delays[n++] = r[i].received - r[i].accepted;
        if (i) gaps[g++] = r[i].accepted - r[i-1].accepted;
    }
    qsort(delays, n, sizeof(*delays), cmp_u64); qsort(gaps, g, sizeof(*gaps), cmp_u64);
    if (n) printf("PF06 latency_us p50=%" PRIu64 " p95=%" PRIu64 " p99=%" PRIu64 " max=%" PRIu64 "\n", delays[(n-1)*50/100], delays[(n-1)*95/100], delays[(n-1)*99/100], delays[n-1]);
    if (g) printf("PF06 submit_gap_us p50=%" PRIu64 " p95=%" PRIu64 " max=%" PRIu64 " actual_fps=%.2f\n", gaps[(g-1)*50/100], gaps[(g-1)*95/100], gaps[g-1], (double)(sent-1)*1000000/(r[sent-1].accepted-r[0].accepted));
}
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc == 2 && !strcmp(argv[1], "--cut-selftest")) return cut_selftest();
    if (argc == 2 && !strcmp(argv[1], "--selftest")) {
        unsigned nforce=0;
        for (unsigned i=0;i<600;++i) nforce+=forced(i,1);
        if (!serial_at(0) || serial_at(4) || nforce!=force_count() ||
            forced(73,1)!=(PF06_IDR_PLAN==0 || PF06_IDR_PLAN==3) ||
            forced(95,1)!=(PF06_IDR_PLAN==2) || forced(390,1)!=(PF06_IDR_PLAN==3) ||
            frame_tag(123, 0, 567) != 1000000 + UINT64_C(123)*1000000/PF06_PACE_FPS || frame_tag(123, 1, 567) != 1000567 ||
            interval(97,1) != 66667 || interval(97,0) != 16667 || interval(17,1) != 33333 || !forced(503,0) || forced(0,0) || !forced(263,1) || !forced(503,1) || forced(173,1)) return 1;
        uint8_t *p = malloc(WIDTH*HEIGHT*3/2); if (!p) return 1;
        fill(p, 0); if (p[0] != 48 || p[48] != 188 || p[WIDTH*HEIGHT] != 80) { free(p); return 1; }
        fill(p, 300); if (p[0] != 64 || p[WIDTH*HEIGHT] != 128) { free(p); return 1; }
        detail(p,0);
        uint8_t first = p[0];
        detail(p,149); detail(p,150); detail(p,599); detail(p,0);
        if (first != p[0] || p[0] < 16 || p[0] > 235) { free(p); return 1; }
        free(p); puts("PF06 B8/B9 selftest pass"); return 0;
    }
    if (argc != 9) { fprintf(stderr,"Usage: %s DEVICE h264|hevc fixed|jitter|bars|detail|observe|cutidr nominal|elapsed 3|4 BITRATE fast|frame|hold|barrier|queued PREFIX\n",argv[0]); return 4; }
    unsigned codec = !strcmp(argv[2], "h264") ? 1 : !strcmp(argv[2], "hevc") ? 2 : 0;
    int jitter = !strcmp(argv[3],"jitter"), elapsed = !strcmp(argv[4],"elapsed");
    unsigned credit = !strcmp(argv[5],"3") ? 3 : !strcmp(argv[5],"4") ? 4 : 0;
    unsigned bitrate = !strcmp(argv[6],"16946000") ? 16946000 : !strcmp(argv[6],"10000000") ? 10000000 : 0;
    int cut_idr = !strcmp(argv[3],"cutidr");
    int measure = cut_idr || !strcmp(argv[3],"observe");
    int textured = measure || !strcmp(argv[3],"detail");
    if (PF06_GUARD_TEST && !cut_idr) return 4;
    int queued = PF06_GUARD_TEST == 4 && !strcmp(argv[7], "queued");
    int fast = PF06_GUARD_TEST == 4 ? queued || !strcmp(argv[7], "barrier") : !strcmp(argv[7], "fast");
    if (measure && (credit != 4 || bitrate != 16946000 || !fast)) return 4;
    int pressure = textured || !strcmp(argv[3],"bars");
    int hold = !strcmp(argv[7],"hold");
    unsigned target = pressure ? PRESSURE_FRAMES : FRAMES;
    if ((hold && (!pressure || credit != 4)) || (pressure && !elapsed)) return 4;
    int frame_poll = !strcmp(argv[7], "frame");
    if ((!hold && !frame_poll && !fast) || !codec || (!pressure && !jitter && strcmp(argv[3],"fixed")) || (!elapsed && strcmp(argv[4],"nominal")) || !credit || !bitrate) return 4;
    char name[4096];
    if (snprintf(name,sizeof(name),"%s-ioctl.tsv",argv[8]) >= (int)sizeof(name)) return 4;
    trace = fopen(name,"wx"); if (!trace) { perror("trace"); return 4; }
    setvbuf(trace,NULL,_IOLBF,0);
    fprintf(trace,"start_us\tend_us\top\tqueue\tindex\tq_tag\treturned_tag\tsequence\tbytesused\tflags\terrno\n");
    if (snprintf(name,sizeof(name),"%s.%s",argv[8],argv[2]) >= (int)sizeof(name)) return 4;
    FILE *stream = fopen(name,"wbx"); if (!stream) { perror("stream"); return 4; }
    signal(SIGINT,on_signal); signal(SIGTERM,on_signal);
    struct pf_t2 *s = NULL;
    uint8_t *input = NULL, *packet = NULL;
    struct record records[FRAMES] = {0};
    unsigned sent=0, received=0, ordered=0, peak=0, recovery=0, keyfail=0, dropped=0, consecutive=0;
    unsigned gap=0, stall=0, drained=0, fatal=0;
    size_t bytes=0;
    int rc = pf_t2_open(argv[1],codec,WIDTH,HEIGHT,FPS,bitrate,&s), close_rc=0;
    if (rc < 0) { printf("PF06 open rc=%d (%s)\n",rc,strerror(-rc)); fatal=1; goto done; }
    if (pf_t2_credit(s) < credit) { puts("PF06 insufficient native queue credit"); fatal=1; goto done; }
    // The only bridge state change: lower the output-credit limit for one A/B arm.
    s->credit=credit;
    printf("PF06 %s codec=%s cadence=%s tag=%s credit=%u raw=%u cap=%u bitrate=%u poll=%s frames=%u config_fps=%u pace_fps=%u idr_plan=%u startup_serial=1\n",measure ? probe_stage() : pressure ? "B9" : "B8",argv[2],argv[3],argv[4],credit,s->raw.count,s->cap.count,bitrate,argv[7],target,FPS,PF06_PACE_FPS,PF06_IDR_PLAN);
    input=malloc(s->input_size); packet=malloc(s->packet_capacity);
    if(!input || !packet) { fatal=1; goto done; }
    uint64_t start=now_us(), next=start, progress=start, observe_until=0, next_poll=start;
    int prepared=0;
    struct detector detector = {0};
    unsigned sum = 0;
    unsigned hold_start=40, holds=0, last_guard=0;
    uint64_t release_at=0;
    while(!interrupted && received < target) {
        size_t len=0; uint64_t tag=0; int key=0;
        rc=0;
        // Occasionally defer capture dequeue only. Submission remains paced.
        if (hold && !gap && sent >= hold_start && sent < target) {
            if (!release_at) release_at=now_us()+70000;
            if (s->pending>=credit || now_us()>=release_at) {
                printf("PF06 HOLD sent=%u pending=%u duration_us=%" PRIu64 "\n",
                       sent,s->pending,now_us()-(release_at-70000));
                ++holds; hold_start+=60; release_at=0;
            }
        }
        if ((!release_at || gap || sent==target) && (!frame_poll || gap || now_us() >= next_poll)) {
            rc=pf_t2_poll(s,packet,s->packet_capacity,&len,&tag,&key);
            if (rc==0) next_poll=now_us()+16667;
        }
        if(rc<0 || rc==2) { printf("PF06 poll rc=%d\n",rc); fatal=1; break; }
        if(rc==1 || rc==3) {
            uint64_t at=now_us(); int i=locate(records,sent,tag);
            if(i<0 || records[i].received) { printf("PF06 unknown/duplicate tag=%" PRIu64 "\n",tag); fatal=1; break; }
            if((unsigned)i!=received && !gap) {
                gap=1; observe_until=at+500000;
                printf("PF06 GAP expected=%u expected_tag=%" PRIu64 " actual=%d actual_tag=%" PRIu64 " sent=%u pending=%u\n",received,records[received].tag,i,tag,sent,s->pending);
            }
            records[i].received=at; records[i].key=key; ++received;
            if(!gap) ++ordered;
            if (rc==3) {
                records[i].dropped=1; ++dropped; ++consecutive; progress=at;
                printf("PF06 DROP frame=%d tag=%" PRIu64 " consecutive=%u latency_us=%" PRIu64 "\n",
                       i,tag,consecutive,at-records[i].accepted);
                if(!i || records[i].request || key || len || dropped>target/20 || consecutive>=5) {
                    puts("PF06 DROP LIMIT or missing requested IDR"); fatal=1; break;
                }
                continue;
            }
            consecutive=0;
            if(i==0 || records[i].request) {
                printf("PF06 KEY frame=%d flag=%d latency_us=%" PRIu64 "\n",i,key,at-records[i].accepted);
                if(!key) ++keyfail; else if(i) ++recovery;
            }
            if(fwrite(packet,1,len,stream)!=len) { perror("write stream"); fatal=1; break; }
            bytes+=len; progress=at;
            if(gap && received==sent) break;
            continue;
        }
        uint64_t now=now_us();
        if(gap) { if(now>=observe_until) break; nap(); continue; }
        if(now-progress>1500000 || now-start>((uint64_t)target*1000000/PF06_PACE_FPS+25000000)) {
            printf("PF06 STALL sent=%u received=%u pending=%u\n",sent,received,s->pending); stall=1; break;
        }
        // Prepare before the deadline. Avoid accumulating fill time on each period.
        if (pressure && !prepared && sent<target) {
            if (textured) detail(input,sent); else fill(input,sent);
            // Retain the same decision across EAGAIN retries.
            if (measure) sum = difference(&detector, input);
            prepared=1;
            continue;
        }
        if(sent<target && s->pending<credit && now>=next) {
            if(!prepared) { fill(input,sent); prepared=1; }
            int request = forced(sent,pressure) || (cut_idr && sum >= CUT_SUM);
            // Drain before property changes. Only a fixed floor can use the
            // queued comparison, which keeps the same four-credit limit.
            unsigned age = sent - last_guard;
            unsigned last_step = PF06_GUARD_TEST == 2 ? (codec == 1 ? 24 : 18) : 6;
            int boundary = PF06_GUARD_TEST && !queued && (sent == 0 || request ||
                (PF06_GUARD_TEST >= 3 ? age == 24 :
                 (age > 0 && age <= last_step && age % 6 == 0)));
            if ((boundary || serial_at(sent)) && s->pending) { nap(); continue; }
            now=now_us(); tag=frame_tag(sent,elapsed,now-start);
            rc=pf_t2_submit(s,input,s->input_size,tag,request);
            if(rc==0) {
                records[sent]=(struct record){.tag=tag,.accepted=now,.request=request,.sum=sum};
                if (measure && sum >= CUT_SUM)
                    printf("PF06 CUT frame=%u mean_delta=%.3f request=%d\n",sent,(double)sum/SAMPLES,request);
                if (boundary)
                    printf("PF06 BARRIER frame=%u request=%d pending_before=0\n", sent, request);
                if (serial_at(sent)) printf("PF06 SERIAL frame=%u pending_before=0\n",sent);
                if (request) last_guard=sent;
                ++sent;
                if (pressure) {
                    // Never compensate a stall with a burst of compressed intervals.
                    next=now+pace_at(sent);
                } else next=now+interval(sent,jitter);
                prepared=0;
                if(s->pending>peak) peak=s->pending;
            } else if(rc!=-EAGAIN) { printf("PF06 submit rc=%d\n",rc); fatal=1; break; }
        }
        if (pressure && sent<target && s->pending<credit && prepared) {
            uint64_t at=now_us();
            if (next <= at) continue;
            uint64_t us=next-at;
            if (us < 300) {
                struct timespec wait={.tv_nsec=(long)us*1000};
                nanosleep(&wait,NULL);
                continue;
            }
        }
        nap();
    }
    if (hold) printf("PF06 HOLD_COUNT windows=%u peak=%u\n",holds,peak);
    if(!interrupted && !fatal && !gap && !stall && sent==target && received==target) {
        uint64_t deadline=now_us()+2000000;
        while(!interrupted && now_us()<deadline) {
            rc=pf_t2_stop(s);
            if(!rc) break;
            if(rc!=-EAGAIN) { fatal=1; break; }
            nap();
        }
        if(!fatal && rc==0) while(!interrupted && now_us()<deadline) {
            size_t len=0; uint64_t tag=0; int key=0;
            rc=pf_t2_poll(s,packet,s->packet_capacity,&len,&tag,&key);
            if(rc==2) { drained=1; break; }
            if(rc!=0) { fatal=1; break; }
            nap();
        }
        if(!drained) fatal=1;
    }
    stats(records,sent);
    printf("PF06 missing indexes:");
    for(unsigned i=0;i<sent;++i) if(!records[i].received) printf(" %u",i);
    puts("");
    printf("PF06 dropped indexes:");
    for(unsigned i=0;i<sent;++i) if(records[i].dropped) printf(" %u",i);
    puts("");
    if(gap) printf("PF06 post-gap received=%u of %u (no new inputs after first gap)\n",received,sent);
    if (snprintf(name,sizeof(name),"%s-frames.tsv",argv[8]) >= (int)sizeof(name)) { fatal=1; goto done; }
    FILE *frames=fopen(name,"wx");
    if(!frames) { fatal=1; goto done; }
    fprintf(frames,"frame\ttag_us\tsubmit_us\treceive_us\tkey\tdropped%s\n", measure ? "\tluma_sad\trequest" : "");
    for (unsigned i = 0; i < sent; ++i) {
        fprintf(frames,"%u\t%" PRIu64 "\t%" PRIu64 "\t%" PRIu64 "\t%d\t%u",i,records[i].tag,records[i].accepted,records[i].received,records[i].key,records[i].dropped);
        if (measure) fprintf(frames,"\t%u\t%d",records[i].sum,records[i].request);
        fputc('\n',frames);
    }
    if(fclose(frames)<0) fatal=1;
done:
    if(s) close_rc=pf_t2_close(s);
    if(close_rc || ferror(trace) || ferror(stream)) fatal=1;
    if(fclose(stream)<0) fatal=1;
    if(fclose(trace)<0) fatal=1;
    free(input); free(packet);
    int result=interrupted ? 5 : fatal ? 4 : gap || stall || !drained ? 2 : keyfail || recovery!=(pressure ? target/600*force_count() + (cut_idr ? target/150-1 : 0u) : 3u) ? 3 : 0;
    printf("PF06 SUMMARY submitted=%u received=%u ordered=%u dropped=%u pictures=%u bytes=%zu peak=%u gap=%u stall=%u drain=%u forced=%u keyfail=%u close_rc=%d rc=%d\n",sent,received,ordered,dropped,received-dropped,bytes,peak,gap,stall,drained,recovery,keyfail,close_rc,result);
    return result;
}
