# PF06 B25: native host completion experiment

Baseline: Fedora 45 kernel 7.3.11-300.fc45.x86_64, Build 24, KaiT2en
1cda9f9, stock Sidecar srcversion 126C975CE87957D83360B91.
B24 R2 used the exact temporary module 8977AEC5928261484B07C8E.
Both codecs at 1080p60 QP34 decoded independently; all four 600-input
arms completed, with 2 H.264 skips in each arm and 5/4 HEVC skips.
LowLatency specification had no meaningful benefit; use baseline 0.

Build 25: 7a9e015a385cd9349e1d59589f82b264ca629632, workflow
51785883372. The installer verifies successful CI and the exact artifact
digest before installing, with verified Build 24 available for rollback.

The opt-in B25 experiment accepts only successful V4L2 empty completions
matching a pending timestamp and rejects required keyframe skips. A skip
retires exactly one host capture timestamp and encoder credit without
advancing the wire frame sequence. Limits: 2 consecutive skips and 5 in
the trailing 120 completions, no hardware reset after a fault. Startup is
serialized for four inputs. Scene cuts use the B24 sample threshold with
a 30-input minimum interval for automatic scene-induced IDR requests.
Normal Intel-first and AMD fallback are unchanged. Sidecar is not promoted.

The live script requires the exact build and kernel, checks the original
module and pinned patch stack, applies only a temporary module and user
service override, and restores them and the original USB trace settings.
Use one native Android client (Honor Magic 6 Pro), 1080p60, 20 Mbps fixed,
8-bit SDR 4:2:0, HEVC then H.264. Test 2 minutes of motion per codec.
No reconnect after a fault. Verify exact skip indexes and accounting across
host and firmware, fail closed on mismatches, and distinguish zero observed
skips from exercising the actual skip path. A passed accounting gate does
not prove subjective quality, client decode correctness, sustained real
60fps, or end-to-end latency. Upload the single tar.gz generated for each
installer/test. Keep production Intel-first until reviewed.

Local checks: native mocked production C completion cases compiled with
-Wall -Wextra -Werror and passed, also with ASan/UBSan (leak detection
disabled because the local executor does not support LSan). Both shell
scripts pass bash -n, embedded Python compiles, mocked accounting gates
accept matching/zero skips and reject missing host retirement, wrong
indexes, and firmware errors. Rust and Fedora RPM validation are CI gates;
real hardware/live validation is pending.
