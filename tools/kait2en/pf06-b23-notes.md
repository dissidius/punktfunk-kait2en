# PF06 B23: quality versus frame delivery

## B22 outcome (2026-12-24, 1080p60, 16946000 video bps)

The corrected B22 temporary module built, signed, loaded and restored on
the actual 7.3.9-300.fc45.x86_64 host. All four 600-input arms completed
exactly 600 timestamped replies; no transport gaps, stalls, requested IDR
failures or firmware status errors. The stock module, trace state and USB
identity were restored. Fedora's decoder check was pending; independently
decoded all four supplied streams with FFmpeg and scored the actual
decoded pictures against their original input indexes.

| Codec | QP floor | Pictures | Explicit skips | Video Mb/s | Y PSNR dB |
|---|---:|---:|---:|---:|---:|
| H.264 | 38 | 600/600 | 0 | 10.537 | 25.319 |
| H.264 | 34 | 598/600 | 2 | 14.814 | 27.385 |
| HEVC | 38 | 600/600 | 0 | 11.520 | 23.513 |
| HEVC | 34 | 595/600 | 5 | 15.797 | 25.645 |

The QP34 H.264 empty replies occurred at 421 and 504 (both IDR+1).
HEVC: 75, 152, 265, 310 and 422 (four IDR+2, one IDR+10).
All seven matches were status-zero/zero-payload firmware replies and exact
timestamped non-LAST completions. All encoded pictures decoded without
reported errors, including subsequent pictures. That validates drop
accounting, not lossless frame delivery or live game-streaming readiness.
The source does not establish the firmware's internal reason for skipping.

## B23 plan

Reuse the hardware-tested B22 diagnostic module, patch stack, bridge and
generator unchanged. At the same 1080p60/16,946,000 video bps (20 Mbps
client setting), screen QP floors 35, 36, 37 for 600 inputs per codec.
Test the lowest zero-drop screen candidate at 1,800 inputs with the same
deterministic scene sequence extended to 11 cuts. If it has explicit
drops, test the next screened candidate, at most two long arms per codec;
use QP38 as the known B22 short no-drop control if necessary. Candidate
selection is based on transport evidence, not a guarantee of quality.
Archive streams for independent decoding/PSNR and preserve all results,
including failures. A sustained zero-drop candidate is not a promise of
zero drops in games, or a reason to deploy an experimental V4L2 ABI.

Production Build 24/Intel-first/AMD-fallback remain unchanged. No permanent
module, host setting or package is installed. True transport/driver/USB
faults still stop and restore without resets/retries.
