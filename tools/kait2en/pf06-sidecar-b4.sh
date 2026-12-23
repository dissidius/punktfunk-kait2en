#!/usr/bin/env bash
# Explicit V4L2 Sidecar probe. No host changes, driver reload, or AVE probing.
set -Eeuo pipefail
umask 077
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail "Run as your desktop user."
[[ $# == 0 ]] || fail "Usage: $0"
for c in cc ffmpeg ffprobe python3 timeout flock tar tee systemctl journalctl punktfunk-host; do
    command -v "$c" >/dev/null || fail "Missing $c (install its Fedora package before retrying)."
done
source_file="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/pf06-v4l2-sidecar-b4.c"
[[ -f "$source_file" ]] || fail "Download pf06-v4l2-sidecar-b4.c beside this script."
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail "Another upgrade or diagnostic is running."
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B4-SUSTAINED-$(date +%Y%m%d-%H%M%S)-XXXXXX")
start=$(date -Is)
exec 3>&1 4>&2
exec > >(tee "$out/results.log") 2>&1
tee_pid=$!
finish() {
    local rc=$?
    trap - EXIT INT TERM
    set +e
    journalctl -k --since "$start" --no-pager 2>&1 | grep -Ei 't2.sidecar|apple.ave|video4linux|permission|journal|access|no entries|no journal' > "$out/kernel-sidecar.log" || true
    rm -f "$out/probe"
    echo "EXIT=$rc (no host settings changed)"
    exec 1>&3 2>&4 3>&- 4>&-
    wait "$tee_pid" || rc=1
    if tar -C "$(dirname "$out")" -czf "$out.tar.gz.partial" "$(basename "$out")" && mv "$out.tar.gz.partial" "$out.tar.gz"; then
        printf 'Upload: %s.tar.gz\n' "$out"
    else echo "Archive failed; logs remain in $out" >&2; rc=1; fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
idle() {
    systemctl --user is-active --quiet punktfunk-host.service &&
    timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
}
inventory() {
    local s name drv
    for s in /sys/class/video4linux/video*; do
        [[ -f "$s/name" ]] || continue
        name=$(cat "$s/name")
        drv=$(readlink "$s/device/driver" 2>/dev/null || true)
        printf '%s name=%s driver=%s\n' "/dev/${s##*/}" "$name" "${drv##*/}"
    done
}
find_sidecar() {
    local s name drv
    local -a preferred=() named=()
    for s in /sys/class/video4linux/video*; do
        [[ -f "$s/name" && -c "/dev/${s##*/}" ]] || continue
        name=$(cat "$s/name")
        drv=$(readlink "$s/device/driver" 2>/dev/null || true)
        if [[ "${drv##*/}" == t2-sidecar ]]; then preferred+=("/dev/${s##*/}")
        elif [[ -z "$drv" && ( "$name" == t2-sidecar || "$name" == 'Apple T2 Sidecar Encoder' ) ]]; then named+=("/dev/${s##*/}")
        fi
    done
    if ((${#preferred[@]} == 1)); then printf '%s\n' "${preferred[0]}"
    elif ((${#preferred[@]} == 0 && ${#named[@]} == 1)); then printf '%s\n' "${named[0]}"
    else return 1; fi
}
echo "===== PF06 B4 Sidecar sustained/recovery diagnostic $(date -Is) ====="
uname -r
rpm -q punktfunk ffmpeg ffmpeg-free v4l-utils gcc || true
inventory | tee "$out/video-nodes-before.txt"
modinfo t2-sidecar > "$out/module.txt" 2>&1 || true
idle || fail "Disconnect all Punktfunk clients; host must remain ready."
for unit in app-io.github.jacksonpate.Zenith.service sunshine.service; do
    if systemctl --user is-active --quiet "$unit"; then fail "$unit active; stop it yourself before this probe."; fi
done
dev=$(find_sidecar) || fail "No uniquely identified Sidecar; will not open Apple AVE or other video devices."
[[ -r "$dev" && -w "$dev" ]] || fail "No read/write access to $dev."
if command -v fuser >/dev/null && fuser "$dev" >/dev/null 2>&1; then fail "$dev already in use."; fi
echo "Sidecar: $dev"
if command -v v4l2-ctl >/dev/null; then
    for option in --all --list-formats --list-formats-out --list-ctrls-menus; do
        timeout --kill-after=2s 5s v4l2-ctl -d "$dev" "$option" > "$out/v4l2-${option#--}.txt" 2>&1 || true
    done
fi
cp "$source_file" "$out/probe-source.c"
cc -std=c11 -O2 -Wall -Wextra -Werror "$source_file" -o "$out/probe"
ffmpeg -hide_banner -decoders > "$out/ffmpeg-decoders.txt" 2>&1 || true
printf 'case\tnative_rc\tsubmitted\tmatched\tffprobe_rc\tdecode_rc\tformat_rc\tlocal_decode\n' > "$out/summary.tsv"
pending=0; partials=0; passes=0; recovery_failures=0; last_native=1
run_case() {
    local codec=$1 size=$2 fps=$3 bitrate=$4 pattern=$5
    local current w h label stream native probe decode format local_decode matched submitted case_start decoder_pattern verdict recovery
    idle || fail "A streaming client connected; stopping diagnostic."
    current=$(find_sidecar) || fail "Sidecar detached; no automatic reset or retry."
    [[ "$current" == "$dev" ]] || fail "Sidecar re-enumerated; stopping."
    if command -v fuser >/dev/null && fuser "$dev" >/dev/null 2>&1; then fail "$dev already in use."; fi
    if [[ "$size" == 720 ]]; then w=1280; h=720; else w=1920; h=1080; fi
    label="$codec-${w}x${h}-${fps}fps-${bitrate}bps-$pattern"
    stream="$out/$label.$codec"
    case_start=$(date -Is)
    echo "===== $label (1200 frames) ====="
    native=0; probe=99; decode=99; format=99; local_decode=not-run
    timeout --kill-after=3s 50s "$out/probe" "$dev" "$codec" "$w" "$h" "$stream" "$fps" "$bitrate" "$pattern" > "$out/$label-native.log" 2>&1 || native=$?
    verdict=$(grep '^PF06 SUMMARY ' "$out/$label-native.log" | tail -n1 || true)
    if [[ -n "$verdict" ]]; then
        grep -E '^PF06 (device=|B4 requested|paced mode|drain|TIMING|RECOVERY|FORCE_|SUMMARY|missing frame)' "$out/$label-native.log" || true
    else
        tail -n 30 "$out/$label-native.log"
    fi
    submitted=$(sed -nE 's/.* submitted=([0-9]+).*/\1/p' <<< "$verdict")
    matched=$(sed -nE 's/.* matched=([0-9]+).*/\1/p' <<< "$verdict")
    submitted=${submitted:-0}; matched=${matched:-0}
    if [[ "$codec" == h264 ]]; then
        decoder_pattern='^[[:space:]]*V[^[:space:]]*[[:space:]]+(h264|libopenh264)[[:space:]]'
    else
        decoder_pattern='^[[:space:]]*V[^[:space:]]*[[:space:]]+(hevc|libde265)[[:space:]]'
    fi
    if [[ -s "$stream" ]] && grep -Eq "$decoder_pattern" "$out/ffmpeg-decoders.txt"; then
        probe=0; decode=0; format=0
        timeout --kill-after=2s 90s ffprobe -v error -f "$codec" -count_frames -select_streams v:0 -show_entries stream=codec_name,width,height,pix_fmt,nb_read_frames -of json "$stream" > "$out/$label-ffprobe.json" 2> "$out/$label-ffprobe.log" || probe=$?
        timeout --kill-after=2s 90s ffmpeg -nostdin -v error -xerror -hwaccel none -f "$codec" -i "$stream" -f null - > "$out/$label-decode.log" 2>&1 || decode=$?
        python3 - "$out/$label-ffprobe.json" "$codec" "$w" "$h" "$matched" <<'PYFORMAT' || format=$?
import json, sys
s = json.load(open(sys.argv[1]))["streams"][0]
assert s["codec_name"] == sys.argv[2], s
assert (s["width"],s["height"]) == (int(sys.argv[3]),int(sys.argv[4])), s
assert s["pix_fmt"] in ("yuv420p","yuvj420p"), s
assert int(s["nb_read_frames"]) == int(sys.argv[5]), s
print("PF06 decoded matched pictures:",s)
PYFORMAT
        recovery=0
        if (( native == 0 || native == 4 )); then
            timeout --kill-after=2s 90s ffprobe -v error -f "$codec" -select_streams v:0 -show_frames -show_entries frame=key_frame,pict_type -of json "$stream" > "$out/$label-keyframes.json" 2> "$out/$label-keyframes.log" || recovery=$?
            if (( recovery == 0 )); then
                python3 - "$out/$label-keyframes.json" <<'PYKEYS' || recovery=$?
import json, sys
frames = json.load(open(sys.argv[1]))["frames"]
keys = [i for i,f in enumerate(frames) if f.get("key_frame") == 1]
print("PF06 decoded keyframe indexes:", keys)
assert len(frames) == 1200 and all(i in keys for i in (173,503,833,1163)), "Missing requested keyframe in decoded bitstream"
PYKEYS
            fi
        fi
        if (( probe == 0 && decode == 0 && format == 0 )); then local_decode=pass; else local_decode=fail; fi
        if (( recovery != 0 )); then
            echo "WARNING: Independent keyframe validation did not pass (rc=$recovery)."
            recovery_failures=$((recovery_failures+1))
        fi
    elif [[ -s "$stream" ]]; then
        local_decode=no-software-decoder
        echo "No listed software decoder for $codec; archive stream for independent validation."
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$native" "$submitted" "$matched" "$probe" "$decode" "$format" "$local_decode" | tee -a "$out/summary.tsv"
    inventory > "$out/$label-video-nodes-after.txt"
    journalctl -k --since "$case_start" --no-pager > "$out/$label-kernel.log" 2>&1 || true
    # The kernel log is restricted to Sidecar-/bridge-related lines for sharing.
    grep -Ei 't2.sidecar|apple.ave|apple.t2.bridge|permission|journal|access|no entries|no journal|no data' "$out/$label-kernel.log" > "$out/$label-kernel-filtered.log" || true
    rm -f "$out/$label-kernel.log"
    [[ $(find_sidecar) == "$dev" ]] || fail "Sidecar detached or changed after $label."
    if grep -Ei 'no CAPTURE buffer queued|frame .*not taken by the T2|EncodeFrame .*failed|frame .*encoder status|bad bitstream|receive failed|packet over .*dropping' "$out/$label-kernel-filtered.log"; then
        fail "Kernel-side transport/queue error; stopping instead of retrying."
    fi
    last_native=$native
    if (( native == 0 || native == 4 )); then
        [[ "$submitted" == 1200 && "$matched" == 1200 ]] || fail "Native success without all expected frames."
        if (( native == 4 )); then
            recovery_failures=$((recovery_failures+1))
            echo "NATIVE OUTPUT COMPLETE, but one or more forced keyframes were not confirmed."
        fi
        if [[ "$local_decode" == no-software-decoder ]]; then
            pending=$((pending+1))
            echo "NATIVE OUTPUT COMPLETE; independent decode/keyframe validation pending."
        elif [[ "$local_decode" == pass ]]; then
            if (( native == 0 && recovery == 0 )); then
                passes=$((passes+1))
                echo "PASS $label"
            else echo "DECODE PASS; KEYFRAME VALIDATION FAILED $label"; fi
        else fail "$label complete native output but decode validation failed; stopping."; fi
    elif (( native == 3 )); then
        # Exit 3 is reserved for an incomplete stream with an otherwise clean drain.
        (( submitted > 0 && matched < submitted )) || fail "Inconsistent partial result."
        partials=$((partials+1))
        echo "PARTIAL $label; clean shutdown with missing pictures. Continue only the controlled matrix."
    else
        fail "$label native I/O/drain/timeout error ($native); stopping."
    fi
}
# Fixed 20 Mbit/s and identical alternating 5-second heavy/light scenes.
# Both codecs get 4 explicit recovery requests at the same frame indexes.
run_case h264 1080 60 20000000 mixed
run_case hevc 1080 60 20000000 mixed
echo "PF06 B4 MATRIX: full_local_passes=$passes missing_output_cases=$partials independent_decode_pending=$pending recovery_failure_checks=$recovery_failures"
if (( partials || pending || recovery_failures )); then
    echo "B4 matrix collected; missing, recovery-failed or undecoded cases are not full passes."
    exit 2
fi
echo "B4 sustained native output and recovery tests passed; no streaming integration performed."
