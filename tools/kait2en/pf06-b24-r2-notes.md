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
Actual updated-kernel module build and runtime validation remain pending.
