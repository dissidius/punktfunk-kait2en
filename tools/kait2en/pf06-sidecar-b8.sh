#!/usr/bin/env bash
# PF06 B8: native transport diagnostic only. No service, configuration or driver changes.
set -Eeuo pipefail
umask 077
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $EUID != 0 && $# == 0 ]] || fail "Run without sudo or arguments."
for c in cc ffprobe ffmpeg python3 timeout flock tar tee systemctl journalctl punktfunk-host fuser; do
    command -v "$c" >/dev/null || fail "Missing $c."
done
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
src="$here/pf06-v4l2-sidecar-b8.c"
bridge="$here/t2_sidecar_native.c"
[[ -f "$src" && -f "$bridge" ]] || fail "Download both C files beside this script."
# The source is pinned in the download instructions; also verify the bridge bytes.
expected_bridge=99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
actual_bridge=$(sha256sum "$bridge" | cut -d ' ' -f 1)
[[ "$actual_bridge" == "$expected_bridge" ]] || fail "Native bridge SHA256 differs from Build 23."
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail "Another upgrade or diagnostic is running."
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B8-TRANSPORT-$(date +%Y%m%d-%H%M%S)-XXXXXX")
start=$(date '+%Y-%m-%d %H:%M:%S.%6N')
exec 3>&1 4>&2
exec > >(tee "$out/results.log") 2>&1
tee_pid=$!
kernel_slice() {
    journalctl -k --since "$1" --no-pager -o short-precise 2>&1 |
        grep -Ei 't2.sidecar|apple.ave|apple.t2.bridge|video4linux|permission|journal|access|no entries|no data' || true
}
inventory() {
    local s name drv
    for s in /sys/class/video4linux/video*; do
        [[ -f "$s/name" ]] || continue
        name=$(cat "$s/name" 2>/dev/null) || continue
        drv=$(readlink "$s/device/driver" 2>/dev/null || true)
        printf '%s name=%s driver=%s\n' "/dev/${s##*/}" "$name" "${drv##*/}"
    done
}
finish() {
    local rc=$?
    trap - EXIT INT TERM
    set +e
    kernel_slice "$start" > "$out/kernel-sidecar.log"
    inventory > "$out/video-nodes-after.txt"
    timeout 5 punktfunk-host ctl sessions > "$out/host-sessions-after.txt" 2>&1 || true
    rm -f "$out/probe"
    echo "EXIT=$rc (no host settings changed)"
    exec 1>&3 2>&4 3>&- 4>&-
    wait "$tee_pid" || rc=1
    if tar -C "$(dirname "$out")" -czf "$out.tar.gz.partial" "$(basename "$out")" && mv "$out.tar.gz.partial" "$out.tar.gz"; then
        printf 'Upload: %s.tar.gz\n' "$out"
    else
        echo "Archive failed; logs remain in $out" >&2; rc=1
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
idle() {
    systemctl --user is-active --quiet punktfunk-host.service &&
    timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
}
find_sidecar() {
    local s name drv
    local -a nodes=()
    for s in /sys/class/video4linux/video*; do
        [[ -f "$s/name" && -c "/dev/${s##*/}" ]] || continue
        name=$(cat "$s/name" 2>/dev/null) || continue
        drv=$(readlink "$s/device/driver" 2>/dev/null || true)
        if [[ ( "$name" == t2-sidecar || "$name" == 'Apple T2 Sidecar Encoder' ) &&
              ( "${drv##*/}" == t2-sidecar || -z "$drv" ) ]]; then
            nodes+=("/dev/${s##*/}")
        fi
    done
    (("${#nodes[@]}" == 1)) || return 1
    printf '%s\n' "${nodes[0]}"
}
check_node() {
    local current identity
    current=$(find_sidecar) || fail "Sidecar unavailable; no automatic reset/retry."
    [[ "$current" == "$dev" ]] || fail "Sidecar device changed."
    identity=$(stat -Lc '%d:%i:%t:%T' "$dev") || fail "Sidecar disappeared."
    [[ "$identity" == "$initial_identity" ]] || fail "Sidecar device re-enumerated."
}
check_idle() {
    idle || fail "Disconnect all Punktfunk clients; leave the host running."
    for unit in app-io.github.jacksonpate.Zenith.service sunshine.service; do
        if systemctl --user is-active --quiet "$unit"; then fail "$unit active; stop it yourself before this test."; fi
    done
}
echo "===== PF06 B8 transport matrix $(date -Is) ====="
uname -r
rpm -q punktfunk ffmpeg ffmpeg-free gcc v4l-utils || true
echo "Bridge SHA256=$actual_bridge"
echo "Keep all clients disconnected until the archive is written."
check_idle
inventory | tee "$out/video-nodes-before.txt"
dev=$(find_sidecar) || fail "Expected exactly one Sidecar. Will not open Apple AVE or camera devices."
[[ -r "$dev" && -w "$dev" ]] || fail "No read/write access to $dev."
initial_identity=$(stat -Lc '%d:%i:%t:%T' "$dev")
echo "Sidecar: $dev identity=$initial_identity"
if fuser "$dev" >/dev/null 2>&1; then fail "$dev is already in use."; fi
modinfo t2-sidecar > "$out/module.txt" 2>&1 || true
if command -v v4l2-ctl >/dev/null; then
    timeout --kill-after=2s 5s v4l2-ctl -d "$dev" --all > "$out/v4l2-all.txt" 2>&1 || true
fi
journalctl -k -n 1 --no-pager > "$out/kernel-access.txt" 2>&1 || true
cp "$src" "$bridge" "$out/"
cc -std=c11 -O2 -Wall -Wextra -Werror "$out/pf06-v4l2-sidecar-b8.c" -o "$out/probe"
"$out/probe" --selftest
ffmpeg -hide_banner -decoders > "$out/ffmpeg-decoders.txt" 2>&1 || true
printf 'case\tnative_rc\tsubmitted\treceived\tordered\tdecode\tverdict\n' > "$out/summary.tsv"
passes=0; failures=0; pending=0
run_case() {
    local codec=$1 cadence=$2 tag=$3 credit=$4 bitrate=$5 poll=$6
    local label="$1-$2-$3-c$4-$5-$6" prefix case_start native=0 summary sent received ordered
    local decoder_pattern decode=not-run verdict probe_rc=0 decode_rc=0 validate_rc=0
    check_idle; check_node
    if fuser "$dev" >/dev/null 2>&1; then fail "$dev already in use."; fi
    case_start=$(date '+%Y-%m-%d %H:%M:%S.%6N')
    prefix="$out/$label"
    echo "===== $label (900 frames, 720p, SDR 8-bit 4:2:0) ====="
    timeout --kill-after=5s 50s "$out/probe" "$dev" "$codec" "$cadence" "$tag" "$credit" "$bitrate" "$poll" "$prefix" > "$prefix-native.log" 2>&1 || native=$?
    cat "$prefix-native.log"
    summary=$(grep '^PF06 SUMMARY ' "$prefix-native.log" | tail -n1 || true)
    sent=$(sed -nE 's/.* submitted=([0-9]+).*/\1/p' <<< "$summary")
    received=$(sed -nE 's/.* received=([0-9]+).*/\1/p' <<< "$summary")
    ordered=$(sed -nE 's/.* ordered=([0-9]+).*/\1/p' <<< "$summary")
    sent=${sent:-0}; received=${received:-0}; ordered=${ordered:-0}
    kernel_slice "$case_start" > "$prefix-kernel.log"
    inventory > "$prefix-video-nodes.txt"
    if (( native == 0 || native == 3 )); then
        if [[ "$sent" != 900 || "$received" != 900 || "$ordered" != 900 ]] || ! grep -q ' drain=1 ' <<< "$summary"; then
            verdict=invalid-summary; failures=$((failures+1)); native=4
        else
            if [[ "$codec" == h264 ]]; then decoder_pattern='^[[:space:]]*V[^[:space:]]*[[:space:]]+(h264|libopenh264)[[:space:]]'
            else decoder_pattern='^[[:space:]]*V[^[:space:]]*[[:space:]]+(hevc|libde265)[[:space:]]'; fi
            if grep -Eq "$decoder_pattern" "$out/ffmpeg-decoders.txt"; then
                timeout --kill-after=2s 90s ffprobe -v error -f "$codec" -select_streams v:0 -show_streams -show_frames -show_entries stream=codec_name,width,height,pix_fmt:frame=key_frame -of json "$prefix.$codec" > "$prefix-decode.json" 2> "$prefix-ffprobe.log" || probe_rc=$?
                timeout --kill-after=2s 90s ffmpeg -nostdin -v error -xerror -hwaccel none -f "$codec" -i "$prefix.$codec" -f null - > "$prefix-decode.log" 2>&1 || decode_rc=$?
                python3 - "$prefix-decode.json" "$codec" <<'PY' || validate_rc=$?
import json, sys
data = json.load(open(sys.argv[1]))
s = data["streams"][0]
frames = data["frames"]
keys = [i for i, f in enumerate(frames) if int(f.get("key_frame", 0)) == 1]
print("PF06 decoded:", len(frames), "keyframes:", keys, "format:", s)
assert (s["codec_name"], s["width"], s["height"]) == (sys.argv[2], 1280, 720)
assert s["pix_fmt"] in ("yuv420p", "yuvj420p")
assert len(frames) == 900 and all(i in keys for i in (0, 173, 503, 733))
PY
                if (( probe_rc == 0 && decode_rc == 0 && validate_rc == 0 )); then decode=pass; else decode=fail; fi
            else
                decode=independent-pending
            fi
            if (( native == 0 )) && [[ "$decode" == pass ]]; then verdict=pass; passes=$((passes+1))
            elif (( native == 0 )) && [[ "$decode" == independent-pending ]]; then verdict=native-pass-decode-pending; pending=$((pending+1))
            else verdict=keyframe-or-decode-fail; failures=$((failures+1)); fi
        fi
    else
        verdict=transport-fail; failures=$((failures+1))
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$native" "$sent" "$received" "$ordered" "$decode" "$verdict" | tee -a "$out/summary.tsv"
    check_node
    if grep -Ei 'encoder detached|no CAPTURE buffer queued|frame .*not taken by the T2|EncodeFrame .*failed|frame .*encoder status|bad bitstream|receive failed|packet over .*dropping|USB disconnect' "$prefix-kernel.log"; then
        fail "Kernel transport/queue fault; stopping instead of reopening the device."
    fi
    check_idle
    # Ordinary timestamp gaps/stalls can continue to the next distinct arm only after a clean close.
    [[ "$native" == 0 || "$native" == 2 || "$native" == 3 ]] || fail "Native I/O/close error or timeout; stopping matrix."
    grep -q ' close_rc=0 ' <<< "$summary" || fail "No clean native close."
    sleep 2
}
for codec in h264 hevc; do
    run_case "$codec" fixed nominal 4 16946000 fast
    run_case "$codec" fixed elapsed 4 16946000 fast
    run_case "$codec" jitter nominal 4 16946000 fast
    run_case "$codec" jitter elapsed 4 16946000 fast
    run_case "$codec" jitter elapsed 3 16946000 fast
    run_case "$codec" jitter elapsed 4 10000000 fast
    run_case "$codec" jitter elapsed 4 16946000 frame
done
echo "PF06 B8 MATRIX: full_local_passes=$passes failures=$failures independent_decode_pending=$pending"
if (( failures )); then exit 1; elif (( pending )); then exit 2; fi
