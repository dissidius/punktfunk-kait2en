# PF06 B24: encoder specification A/B

## B23 hardware results, 24 December 2026

1080p60, 16,946,000 video bit/s (20 Mbps client setting), deterministic
detailed/moving patterns and scene cuts. Eight ordered arms completed;
stock Sidecar, trace state and USB identity restored. Every captured
stream was independently software-decoded and compared to its original
input indexes. No unidentified gaps, stalls, failed requested IDRs or
firmware status errors.

| Codec | QP floor | Frames decoded | Explicit skips | Average Mb/s | Y PSNR dB |
|---|---:|---:|---:|---:|---:|
| H.264 | 35 | 598/600 | 2 | 13.867 | 27.019 |
| H.264 | 36 | 594/600 | 6 | 12.601 | 26.444 |
| H.264 | 37 | 594/600 | 6 | 11.550 | 25.964 |
| H.264 | 38 | 1800/1800 | 0 | 10.602 | 25.323 |
| HEVC | 35 | 592/600 | 8 | 14.849 | 25.225 |
| HEVC | 36 | 596/600 | 4 | 13.889 | 24.850 |
| HEVC | 37 | 598/600 | 2 | 12.916 | 24.246 |
| HEVC | 38 | 1800/1800 | 0 | 11.556 | 23.468 |

QP38 sustained ~59.5 FPS with 24 IDRs per codec, but the previous live
QP38 trial had unacceptable blurry quality. It is a reliability
reference, not a production recommendation. B22 QP34 was 598/600 H264
(27.385 dB) and 595/600 HEVC (25.645 dB).

## B24 approach

Test one independent setting while keeping the B22 drop-accounting
protocol, source, candidate floor (34), 600-input sequence, 60 FPS
configured/submission cadence, bitrate, requested IDR schedule, and
other settings unchanged. The baseline omits the new spec entry;
the opt-in arm adds boolean EnableLowLatencyRateControl at OpenSession.
This is an Apple VideoToolbox encoder selection specification, not a
SetProperties command. Apple's documentation does not establish that
the Sidecar firmware or its HEVC implementation supports it.
OpenSession success alone is not evidence the key was honored.
Measure decoded frame counts, exact skip indexes, actual emitted IDRs
(including automatic ones, which may differ), rate, latency and PSNR.
Controls precede enabled H.264 and HEVC arms; any transport/USB/open/
requested-IDR fault stops and restores with no automatic retry.

References:
- https://developer.apple.com/documentation/videotoolbox/kvtvideoencoderspecification_enablelowlatencyratecontrol
- https://developer.apple.com/videos/play/wwdc2021/10158/

No production changes: Build 24, Intel-first / AMD-fallback, and stock
kernel module remain in place. The experimental module is not installed.
If this mode is unsupported or ineffective, prefer bounded, explicit
drop-aware live integration assessment rather than indefinite QP sweeps.
