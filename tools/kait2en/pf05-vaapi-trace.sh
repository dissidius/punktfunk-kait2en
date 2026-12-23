#!/usr/bin/env bash
# PF-05: compare native Intel HEVC against FFmpeg's VAAPI submission on synthetic frames.
# No packages, modules, configuration, services, or default GPU policy are modified.
set -Eeuo pipefail
umask 077
expected=0.49.0-1.kait2en.13.ga9accb0.fc45
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail "Run as your desktop user, not root."
for cmd in rpm ffmpeg punktfunk-host timeout flock tar tee readlink; do
    command -v "$cmd" >/dev/null || fail "Missing $cmd"
done
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == "$expected" ]] ||
    fail "Build 13 required; no package changes have been made."
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail "Another upgrade or diagnostic is running."
idle() {
    if systemctl --user is-active --quiet punktfunk-host.service; then
        timeout 5 punktfunk-host ctl sessions | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$' ||
            fail "Disconnect all clients before testing; keep them disconnected."
    fi
}
idle
intel=$(readlink -e /dev/dri/by-path/pci-0000:00:02.0-render) || fail "Intel PCI render node missing."
[[ -c "$intel" && $(cat "/sys/class/drm/${intel##*/}/device/vendor") == 0x8086 ]] ||
    fail "Intel render node verification failed."

out=$(mktemp -d "$HOME/Downloads/PF05-B13-VAAPI-TRACE-$(date +%Y%m%d-%H%M%S)-XXXXXX")
exec 3>&1 4>&2
exec > >(tee "$out/results.log") 2>&1
tee_pid=$!
archive_logs() {
    local status=$? archive="$out.tar.gz"
    trap - EXIT INT TERM
    set +e
    exec 1>&3 2>&4 3>&- 4>&-
    wait "$tee_pid" || { echo "Warning: failed to finish results.log" >&2; (( status != 0 )) || status=1; }
    if tar -C "$(dirname "$out")" -czf "$archive.partial" "$(basename "$out")" && mv "$archive.partial" "$archive"; then
        printf 'Upload: %s\n' "$archive"
    else
        rm -f "$archive.partial"
        echo "Archive creation failed; logs remain in $out" >&2
        (( status != 0 )) || status=1
    fi
    exit "$status"
}
trap archive_logs EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
echo "===== PF-05 BUILD 13 VAAPI TRACE: $(date -Is) ====="
uname -r
rpm -q punktfunk libva libva-utils intel-media-driver ffmpeg ffmpeg-free libavcodec-free libavcodec-freeworld || true
echo "Intel node: $intel"
ffmpeg -version
ffmpeg -hide_banner -h encoder=hevc_vaapi > "$out/ffmpeg-hevc-options.txt" 2>&1 || true
if command -v vainfo >/dev/null; then
    timeout 10 vainfo --display drm --device "$intel" > "$out/intel-vainfo.txt" 2>&1 || true
fi

run_trace() {
    local label=$1 seconds=$2 rc=0
    shift 2
    idle
    local case_dir="$out/$label"
    mkdir -p "$case_dir"
    echo "===== $label ====="
    # Trace only the synthetic encode in this subprocess. No surface/coded-buffer
    # dumps; cap each generated file to limit runaway trace output.
    (
        ulimit -c 0
        ulimit -f 131072
        timeout --kill-after=3s "${seconds}s" env \
            -u LIBVA_TRACE_SURFACE -u LIBVA_TRACE_CODEDBUF -u LIBVA_TRACE_FTRACE \
            -u PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET \
            LIBVA_TRACE="$case_dir/va" LIBVA_TRACE_BUFDATA=1 "$@"
    ) > "$case_dir/command.log" 2>&1 || rc=$?
    cat "$case_dir/command.log"
    local count
    count=$(find "$case_dir" -maxdepth 1 -type f -name 'va*' -size +0c | wc -l)
    printf '%s exit=%s trace_files=%s\n' "$label" "$rc" "$count" | tee -a "$out/summary.txt"
    # Absence of a trace is recorded explicitly even if the command succeeds.
    if (( count == 0 )); then echo "WARNING: no libva trace file was produced for $label"; fi
    find "$case_dir" -maxdepth 1 -type f -printf '%f %s bytes\n'
    return 0
}

run_trace native-hevc 20 env PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET=default \
    punktfunk-host vaapi-selftest "$intel" hevc
run_trace native-hevc10 20 env PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET=default \
    punktfunk-host vaapi-selftest "$intel" hevc10

# FFmpeg software-generated NV12/P010, hardware-uploaded to the same device.
# Full entrypoint, CBR, 10 Mbit/s, 60 fps, three encoded frames per case.
# Compare traces; do not infer parity solely from the command-line options.
run_trace ffmpeg-hevc-cbr 30 ffmpeg -nostdin -hide_banner -loglevel verbose -nostats \
    -vaapi_device "$intel" -f lavfi -i 'testsrc2=size=1920x1080:rate=60' \
    -vf 'format=nv12,hwupload' -c:v hevc_vaapi -profile:v main -low_power 0 \
    -rc_mode CBR -b:v 10M -maxrate:v 10M -bufsize:v 10M \
    -bf 0 -g 60 -frames:v 3 -f null -
run_trace ffmpeg-hevc10-cbr 30 ffmpeg -nostdin -hide_banner -loglevel verbose -nostats \
    -vaapi_device "$intel" -f lavfi -i 'testsrc2=size=1920x1080:rate=60' \
    -vf 'format=p010le,hwupload' -c:v hevc_vaapi -profile:v main10 -low_power 0 \
    -rc_mode CBR -b:v 10M -maxrate:v 10M -bufsize:v 10M \
    -bf 0 -g 60 -frames:v 3 -f null -
echo "===== SUMMARY ====="
cat "$out/summary.txt"
echo "Diagnostic complete; no persistent encoding policy changed."
