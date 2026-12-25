# PF06 B24 R2 — Fedora 45 kernel 7.3.11

The B24 launch guard intentionally rejected the new Fedora kernel before
any module switch or host change. The KaiT2en checkout moved from
1a4aa1c14ac179f43d55f5c8bbe926db051066f5 to 1cda9f9; repository comparison
shows only website feature and Discord metadata changes. All seven
Sidecar build source files (Makefile, session.c, sidecar.h, bplist.c,
bplist.h, usb.c, video.c) were independently fetched from both revisions
and compared byte for byte; all match. The seven source checksums, patch
sequence, bridge and test matrix therefore remain unchanged.

The updated harness accepts only known 7.3.9-300.fc45.x86_64 and
7.3.11-300.fc45.x86_64 kernels. The strict stock module source-version
check, installed-versus-loaded verification, exact kernel vermagic,
signature check, USB identity and trace restoration are retained.
A new module srcversion is not assumed: a mismatch stops before loading
the diagnostic module. Platform baseline and the recent DNF transaction
(if readable) are included in one tar.gz even if the kernel or Punktfunk
version gate fails. No package is installed, no persistent configuration
is changed. B24 R2 still tests the same 600-frame H.264/HEVC A/B arms at
QP34, 1080p60, 16946000 video bps.

Validation: shell syntax, both unsupported-kernel and unexpected-Punktfunk
guard failure paths with mock commands, including generated archive.
Actual updated-kernel module build and runtime validation completed on 2026-12-25.


## Hardware and independent validation — 2026-12-25

Host running 7.3.11-300.fc45.x86_64, KaiT2en
1cda9f9dd576accd71a20a077f04daf7d9f30f8b, Punktfunk Build 24
(3bd61bf). Stock installed/loaded Sidecar srcversion 126C975CE87957D83360B91
matched; temporary module compiled with srcversion 8977AEC5928261484B07C8E.
All four arms ran; stock and dynamic debug restored, USB identity unchanged.
The missing build-directory vmlinux skipped module BTF generation, but
/sys/kernel/btf/vmlinux exists and module build/sign/load succeeded.

Archive: PF06-SIDECAR-B24-R2-LOW-LATENCY-20261225-131716-KrG9i4.tar.gz.
600 inputs per arm, 1080p60 SDR 8-bit NV12, floor QP34, target 16946000 bps.
All completed (including explicit firmware skips), no queue, ordering,
transport or forced-keyframe failure. Independent FFprobe / FFmpeg -xerror
software decode and per-index reference luma PSNR scoring passed all four arms.
All 8 IDRs per arm (6 requested + startup + periodic) verified in VCL NALs;
the longest consecutive skip run was 1.

| Codec | Low-latency spec | Pictures | Skips | Delivered fps | Avg Mbps | p50 ms | p95 ms | Y PSNR dB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| H264 | omit | 598 | 2 | 59.01 | 14.797 | 21.015 | 22.502 | 27.397 |
| H264 | request | 598 | 2 | 59.11 | 14.815 | 20.904 | 22.439 | 27.388 |
| HEVC | omit | 595 | 5 | 58.74 | 15.796 | 21.842 | 24.715 | 25.637 |
| HEVC | request | 596 | 4 | 58.88 | 15.865 | 21.865 | 24.528 | 25.704 |

Empty reply indexes: H264 both 421,504; HEVC omit 75,152,265,310,422;
HEVC requested 75,152,265,422. All exactly matched marked completions.
Session specification request succeeded, but does not prove firmware honors
the boolean. No material latency, quality or skip-rate improvement shown;
keep omitted in subsequent tests. A single arm per configuration is not a
statistical proof of equivalence. Exit 2 denotes explicit skips and deferred
independent decoding, not a transport failure; independent decoding now
passed. These are not lossless 60-fps passes or live gameplay quality passes.

DNF transaction 95: successful kernel 7.3.11 plus Faugus 2.7.2, Git 2.98.0,
LibreOffice 26.8.4.1; no Mesa/Mutter/Intel media/PipeWire change. Keep 7.3.11.

## Next gate: opt-in drop-aware live integration (proposed B25)

The shipped C bridge currently treats any non-LAST zero payload as EPROTO.
The shipped Rust Sidecar poll/collect path assumes every completion is an AU.
Do not turn this into a blind timestamp-gap tolerance. Introduce a distinct
completion type for an explicitly marked, correctly timestamped, successful
empty firmware reply; only enable this with the exact verified temporary
driver and a guarded test flag. Retire input credit and pending timing for
that input, never send an empty AU, never infer a skip from a timeout or gap.
Preserve forced/initial-IDR hard failure and bounded consecutive/sliding
skip limits. Inspect host pipeline submitted-frame metadata, output pacing,
wire packet/frame sequencing and telemetry before defining the integration:
a firmware skip must neither leave host state pending indefinitely nor
appear as a network loss or fabricate a picture. Abort and restore on
device detach, unknown/duplicate/out-of-order timestamp, unexpected error,
or excessive skips. No automatic module reset/retry. Validate strict stock
and experimental paths, including simulated explicit skips, burst skips,
missing keyframes, and teardown, before a hardware live test.

Scope first live trial to 1080p60 8-bit SDR 4:2:0, QP34, 20 Mbps client
budget (16946000 encoder bps), no HDR/Main10/4:4:4 claim. Run H264+HEVC
with controlled same-scene comparison, keyframe recovery, frame accounting,
headless recovery and sustained motion. Intel remains primary, AMD fallback;
T2 remains opt-in. Do not replace production encoder or alter installed
kernel module until quality, latency, sustained behavior and recovery
are independently accepted.
