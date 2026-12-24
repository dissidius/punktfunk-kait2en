# PF06 B22: explicit firmware completion experiment

Build 24 remains the production baseline (Intel-first, AMD fallback). No
production encoder, installed module, kernel or host configuration is changed.

B21 moved the loss with the IDR phase. HEVC at 1080p30/QP34 skipped inputs
122–123 after automatic IDR 120, and 97–98 after forced IDR 95. H.264 at
1080p60/QP34 skipped input 421 after automatic IDR 420, and 391 after
forced IDR 390. The matching firmware replies had status zero and no
payload. USB identity and stock module restoration were confirmed. This
does not prove the firmware's internal reason for skipping pictures.

The stock driver drops those replies. The temporary B22 module exposes
them as timestamped zero-payload, non-LAST capture completions **only**
when the root-only diagnostic parameter is enabled. The diagnostic bridge
retires the exact outstanding tag without creating an access unit. It does
not change the production bridge or establish a new production V4L2 ABI.
Unmarked gaps, invalid tags, driver/USB errors, missing requested IDRs and
more than 30 drops per 600 inputs or five consecutive drops terminate the
probe. No restart/reset/retry is attempted. Stock restoration uses the
existing B16/B18 mechanism.

For each codec, the QP38 control must complete without drops before QP34
is tested at 1080p60, 16,946,000 bps video budget (20 Mbps client setting).
All inputs, picture count, explicit skips, firmware counters, IDRs,
submission/delivery rates and queue accounting are compared. Decode and
PSNR use only the actual access units, matched to original input indexes.
A dropped picture is not a successful picture; a complete diagnostic is
not a full-rate encoder pass. Streams without local software decoders
remain pending independent validation. The archive includes partial
evidence on a failure. The hardware test is still required before any
live integration can be considered.

## B22 revision 1 (2026-12-24)

The first B22 run stopped before compiling/loading its temporary module:
the final session.c checksum was derived from the B14 source instead of
the B18 rate-limit-patched source. Reproduced the complete stock → B10 →
B13 → B14 → B18 → B22 patch sequence, verified the intended one-line
session.c change and pinned the resulting SHA256. The patch hunk now
references the B18 line number. No diagnostic behavior or matrix changes.
The hash safeguard remains mandatory and prints computed hashes on failure.
