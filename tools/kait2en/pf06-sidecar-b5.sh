#!/usr/bin/env bash
# Isolated package self-test; never changes the host configuration.
set -Eeuo pipefail
umask 077
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B5-NATIVE-$(date +%Y%m%d-%H%M%S)-XXXXXX")
archive="$work.tar.gz"
started=$(date --iso-8601=seconds)
finish() {
    rc=$?
    trap - EXIT
    journalctl -k --since "$started" --no-pager >"$work/kernel.log" 2>&1 || true
    grep -Ei 'sidecar|apple.t2|video.*(error|drop)|vhci' "$work/kernel.log" >"$work/kernel-sidecar.log" || true
    printf 'EXIT=%s (no host settings changed)\n' "$rc" | tee -a "$work/results.log"
    if tar -C "$(dirname "$work")" -czf "$archive" "$(basename "$work")"; then
        echo "Upload: $archive"
    else
        echo "Archive creation failed; uncompressed logs: $work" >&2
        rc=1
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
{
    echo "===== PF06 B5 native package self-test: $started ====="
    uname -r
    rpm -q punktfunk ffmpeg-free || true
    command -v punktfunk-host
    for dev in /sys/class/video4linux/video*; do
        [[ -r "$dev/name" ]] || continue
        printf '%s name=%s\n' "/dev/${dev##*/}" "$(cat "$dev/name")"
    done
} | tee "$work/results.log"
# Refuse older packages before invoking the new diagnostic.
installed=$(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk)
[[ "$installed" == '0.49.0-1.kait2en.18.g5198aaa.fc45' ]] || { echo "ERROR: Build 18 required (installed: $installed)" >&2; exit 1; }
for codec in h264 hevc; do
    echo "===== $codec 1920x1080@60 20Mbps =====" | tee -a "$work/results.log"
    timeout --signal=TERM --kill-after=5s 30s punktfunk-host sidecar-selftest "$codec" "$work/$codec.$codec" 2>&1 | tee "$work/$codec-native.log"
    grep -q 'PF06-NATIVE PASS' "$work/$codec-native.log"
    if command -v ffprobe >/dev/null; then
        ffprobe -v error -count_frames -select_streams v:0 \
            -show_entries stream=codec_name,width,height,pix_fmt,nb_read_frames \
            -of json "$work/$codec.$codec" >"$work/$codec-ffprobe.json" 2>"$work/$codec-ffprobe.log" || true
    fi
done
echo "NATIVE PASS: independent bitstream decode and recovery validation pending." | tee -a "$work/results.log"
