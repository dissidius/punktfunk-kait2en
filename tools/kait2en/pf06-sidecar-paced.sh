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
source_file="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/pf06-v4l2-sidecar-paced.c"
[[ -f "$source_file" ]] || fail "Download pf06-v4l2-sidecar-paced.c beside this script."
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail "Another upgrade or diagnostic is running."
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B2-PACED-$(date +%Y%m%d-%H%M%S)-XXXXXX")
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
echo "===== PF06 B2 paced Sidecar hardware diagnostic $(date -Is) ====="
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
printf 'case\tnative_rc\tffprobe_rc\tdecode_rc\tformat_rc\tlocal_decode\n' > "$out/summary.tsv"
pending=0
for codec in h264 hevc; do
    for size in 720 1080; do
        idle || fail "A streaming client connected; stopping diagnostic."
        current=$(find_sidecar) || fail "Sidecar detached; no automatic reset or retry."
        [[ "$current" == "$dev" ]] || fail "Sidecar re-enumerated; stopping for inspection."
        if command -v fuser >/dev/null && fuser "$dev" >/dev/null 2>&1; then fail "$dev already in use."; fi
        if [[ "$size" == 720 ]]; then w=1280; h=720; else w=1920; h=1080; fi
        label="$codec-${w}x${h}"
        stream="$out/$label.$codec"
        echo "===== $label: 120 synthetic NV12 frames at 60 fps ====="
        native=0; probe=99; decode=99; format=99; local_decode=not-run
        timeout --kill-after=3s 25s "$out/probe" "$dev" "$codec" "$w" "$h" "$stream" > "$out/$label-native.log" 2>&1 || native=$?
        cat "$out/$label-native.log"
        if [[ "$codec" == h264 ]]; then
            decoder_pattern='^[[:space:]]*V[^[:space:]]*[[:space:]]+(h264|libopenh264)[[:space:]]'
        else
            decoder_pattern='^[[:space:]]*V[^[:space:]]*[[:space:]]+(hevc|libde265)[[:space:]]'
        fi
        if [[ -s "$stream" ]] && grep -Eq "$decoder_pattern" "$out/ffmpeg-decoders.txt"; then
            local_decode=attempted
            probe=0; decode=0; format=0
            timeout --kill-after=2s 15s ffprobe -v error -f "$codec" -count_frames -select_streams v:0 -show_entries stream=codec_name,width,height,pix_fmt,nb_read_frames -of json "$stream" > "$out/$label-ffprobe.json" 2> "$out/$label-ffprobe.log" || probe=$?
            timeout --kill-after=2s 15s ffmpeg -nostdin -v error -xerror -hwaccel none -f "$codec" -i "$stream" -f null - > "$out/$label-decode.log" 2>&1 || decode=$?
            python3 - "$out/$label-ffprobe.json" "$codec" "$w" "$h" <<'PY' || format=$?
import json, sys
s = json.load(open(sys.argv[1]))["streams"][0]
assert s["codec_name"] == sys.argv[2], s
assert (s["width"],s["height"]) == (int(sys.argv[3]),int(sys.argv[4])), s
assert s["pix_fmt"] in ("yuv420p","yuvj420p"), s
assert int(s["nb_read_frames"]) == 120, s
print("PF06 decoded exactly 120 frames at expected format:",s)
PY
            if (( probe == 0 && decode == 0 && format == 0 )); then local_decode=pass; else local_decode=fail; fi
        elif [[ -s "$stream" ]]; then
            local_decode=no-software-decoder
            echo "No listed software decoder for $codec; stream archived for independent validation."
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$native" "$probe" "$decode" "$format" "$local_decode" | tee -a "$out/summary.tsv"
        inventory > "$out/$label-video-nodes-after.txt"
        (( native == 0 )) || fail "$label incomplete native timestamp/queue validation; stopping."
        if [[ "$local_decode" == no-software-decoder ]]; then
            pending=1
            echo "NATIVE PASS $label; decode pending"
        elif [[ "$local_decode" != pass ]]; then fail "$label failed decode validation; stopping."; fi
        [[ $(find_sidecar) == "$dev" ]] || fail "Sidecar detached or changed after $label."
        if [[ "$local_decode" == pass ]]; then echo "PASS $label"; fi
    done
done
if (( pending )); then
    echo "PF06: all native cases passed; some streams require independent software decode."
    exit 2
fi
echo "PF06: all four paced Sidecar encode/decode cases passed; no streaming integration performed."
