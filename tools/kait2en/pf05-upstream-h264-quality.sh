#!/usr/bin/env bash
# Compare GPU encoders with identical synthetic input, without starting a stream.
set -Eeuo pipefail
umask 077
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail 'Run as the desktop user, not root.'
for c in rpm punktfunk-host ffmpeg ffprobe timeout flock tar python3 systemctl df sha256sum; do
    command -v "$c" >/dev/null || fail "Missing $c"
done
[[ $# == 1 && $1 == *kait2en.* ]] || fail 'Usage: pf05-upstream-h264-quality.sh EXPECTED_VERSION_RELEASE'
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == "$1" ]] ||
    fail 'Installed package does not match the explicitly verified upstream-sync build.'
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail 'Another upgrade or diagnostic is running.'
idle() {
    if systemctl --user is-active --quiet punktfunk-host.service; then
        timeout 5 punktfunk-host ctl sessions 2>/dev/null |
            grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
    else
        return 0
    fi
}
idle || fail 'Disconnect all clients and verify the management API.'
available=$(df -Pk "$HOME/Downloads" | awk 'END {print $4}')
(( available >= 1500000 )) || fail 'At least 1.5 GB of free space in Downloads is required.'
out=$(mktemp -d "$HOME/Downloads/PF05-UPSTREAM-H264-QUALITY-$(date +%Y%m%d-%H%M%S)-XXXXXX")
archive="$out.tar.gz"
cd "$out"
finish() {
    rc=$?
    trap - EXIT
    rm -f input.bgrx
    printf 'EXIT=%s (no host settings changed)\n' "$rc" | tee -a summary.log
    exec >&3 2>&4
    wait "$tee_pid" || true
    if tar -C "$(dirname "$out")" -czf "$archive" "$(basename "$out")"; then
        echo "Upload: $archive"
    else
        echo "Archive creation failed; logs remain in $out" >&2
        rc=1
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
exec 3>&1 4>&2
exec > >(tee console.log) 2>&1
tee_pid=$!
echo "===== PF05 B22 OFFLINE QUALITY $(date -Is) ====="
uname -r
rpm -q punktfunk ffmpeg-free ffmpeg libva mesa-va-drivers intel-media-driver || true
ffmpeg -version
intel=()
amd=()
for sys in /sys/class/drm/renderD*; do
    [[ -r "$sys/device/vendor" ]] || continue
    node="/dev/dri/${sys##*/}"
    vendor=$(cat "$sys/device/vendor")
    echo "$node vendor=$vendor"
    case $vendor in
        0x8086) intel+=("$node");;
        0x1002) amd+=("$node");;
    esac
done
[[ ${#intel[@]} == 1 && ${#amd[@]} == 1 ]] || fail 'Expected exactly one Intel and one AMD render node.'
rate=16946000
frames=120
# Fixed-seed moving detail; the same raw bytes are reused for every encoder.
ffmpeg -nostdin -v error -xerror -f lavfi \
    -i 'testsrc2=size=1920x1080:rate=60:duration=2,noise=alls=5:allf=t+u:all_seed=1234' \
    -vf 'scale=in_color_matrix=bt709:out_range=pc,format=bgr0' \
    -frames:v "$frames" -c:v rawvideo -threads:v 1 -f rawvideo -n input.bgrx
[[ $(stat -c %s input.bgrx) == 995328000 ]] || fail 'Incorrect synthetic input length.'
sha256sum input.bgrx > input.sha256
printf 'case\tstatus\tbytes\tactual_mbps\n' > matrix.tsv
validate() {
    local name=$1 range=$2 size ff_range=tv
    [[ $range != full ]] || ff_range=pc
    ffmpeg -nostdin -v error -xerror -i "$name.h264" -f null - >"$name.decode.log" 2>&1 || return 1
    ffprobe -v error -count_frames -select_streams v:0 \
        -show_entries stream=codec_name,width,height,pix_fmt,nb_read_frames,color_range,color_space,profile,has_b_frames \
        -of json "$name.h264" > "$name.probe.json" || return 1
    python3 - "$name.probe.json" "$ff_range" <<'PY' || return 1
import json,sys
s=json.load(open(sys.argv[1]))['streams'][0]
assert (s['codec_name'],s['width'],s['height'],int(s['nb_read_frames'])) == ('h264',1920,1080,120),s
assert s['pix_fmt'] in ('yuv420p','yuvj420p'),s
if s.get('color_range') not in (None, 'unknown', 'unspecified'):
    assert s['color_range'] == sys.argv[2],s
PY
    # Fedora's FFprobe may omit VUI metadata. Verify the SPS field itself.
    if ffmpeg -hide_banner -bsfs 2>/dev/null | grep -Fx trace_headers >/dev/null; then
        ffmpeg -nostdin -v info -xerror -i "$name.h264" -map 0:v:0 -c:v copy \
            -bsf:v trace_headers -frames:v 1 -f null - >"$name.headers.log" 2>&1 || return 1
        python3 - "$name.headers.log" "$ff_range" <<'PYHEAD' || return 1
import re,sys
text=open(sys.argv[1]).read()
flags=re.findall(r'\bvideo_full_range_flag\s+\d+\s*=\s*([01])\b',text)
assert flags and all(v==('1' if sys.argv[2]=='pc' else '0') for v in flags),flags
PYHEAD
    else
        python3 - "$name.probe.json" "$ff_range" <<'PYRANGE' || return 1
import json,sys
assert json.load(open(sys.argv[1]))['streams'][0].get('color_range') == sys.argv[2]
PYRANGE
    fi
    ffprobe -v error -select_streams v:0 -show_entries packet=size,flags \
        -of csv=p=0 "$name.h264" > "$name.packets.csv" || return 1
    # Reset timestamps by decoded frame index; evaluate the same 120 pictures.
    # Compare in the requested BT.709 range, not a phone's postprocessing.
    ffmpeg -nostdin -v info -xerror -r 60 -i "$name.h264" \
        -f rawvideo -pixel_format bgr0 -video_size 1920x1080 -framerate 60 -i input.bgrx \
        -filter_complex "[0:v]scale=in_range=$ff_range:out_range=$ff_range,format=yuv420p,setpts=N/(60*TB),split[d1][d2];[1:v]scale=out_color_matrix=bt709:out_range=$ff_range,format=yuv420p,setpts=N/(60*TB),split[r1][r2];[d1][r1]psnr=stats_file=$name.psnr:shortest=1[p];[d2][r2]ssim=stats_file=$name.ssim:shortest=1[s]" \
        -map '[p]' -map '[s]' -f null - > "$name.metrics.log" 2>&1 || return 1
    [[ $(wc -l < "$name.psnr") == "$frames" && $(wc -l < "$name.ssim") == "$frames" ]] || return 1
    size=$(stat -c %s "$name.h264")
    printf '%s\tPASS\t%s\t%.3f\n' "$name" "$size" "$(awk -v s="$size" 'BEGIN{print s*8/2/1000000}')" >> matrix.tsv
    grep -E 'PSNR |SSIM ' "$name.metrics.log" || true
}
native() {
    local name=$1 node=$2 lp=$3 vbv=$4 expected=$5 range=$6
    idle || fail 'A streaming client connected; stopping the offline test.'
    echo "===== $name ====="
    if timeout -k 5 120 env -u PUNKTFUNK_VAAPI_DUMP \
        PUNKTFUNK_VAAPI_LOW_POWER="$lp" PUNKTFUNK_VBV_FRAMES="$vbv" \
        punktfunk-host vaapi-quality-probe "$node" input.bgrx "$name.h264" "$range" >"$name.encode.log" 2>&1 &&
        grep -Eq "PF05 QUALITY path=.* low_power=$expected vbv_frames=$vbv(\.0)? bitrate_bps=$rate range=$range" "$name.encode.log" &&
        grep -q 'PF05 QUALITY PASS frames=120' "$name.encode.log" &&
        validate "$name" "$range"; then
        cat "$name.encode.log"
    else
        cat "$name.encode.log" || true
        printf '%s\tFAIL\t-\t-\n' "$name" >> matrix.tsv
        failures=$((failures+1))
    fi
}
reference() {
    local name=$1 node=$2 lp=$3 vbv=1
    idle || fail 'A streaming client connected; stopping the offline test.'
    echo "===== $name (optional FFmpeg reference) ====="
    if timeout -k 5 120 ffmpeg -nostdin -v info -xerror -vaapi_device "$node" \
        -f rawvideo -pixel_format bgr0 -video_size 1920x1080 -framerate 60 -i input.bgrx \
        -vf 'scale=out_color_matrix=bt709:out_range=pc,format=nv12,hwupload' \
        -c:v h264_vaapi -low_power "$lp" -rc_mode CBR -b:v "$rate" -maxrate "$rate" \
        -bufsize "$((rate*vbv/60))" -g 60 -bf 0 -colorspace bt709 -color_range pc \
        -color_primaries bt709 -color_trc bt709 -frames:v "$frames" -f h264 -n "$name.h264" \
        >"$name.encode.log" 2>&1 && validate "$name" full; then
        echo "$name: reference decoded"
    else
        printf '%s\tREFERENCE_UNAVAILABLE\t-\t-\n' "$name" >> matrix.tsv
        tail -n 12 "$name.encode.log" || true
    fi
}
failures=0
native intel-lp-vbv1 "${intel[0]}" 1 1 true full
native intel-full-vbv1 "${intel[0]}" 0 1 false full
native intel-lp-vbv4 "${intel[0]}" 1 4 true full
native intel-full-vbv4 "${intel[0]}" 0 4 false full
native amd-full-vbv1 "${amd[0]}" 0 1 false full
native intel-lp-studio-vbv1 "${intel[0]}" 1 1 true studio
native amd-full-studio-vbv1 "${amd[0]}" 0 1 false studio
if ffmpeg -hide_banner -encoders 2>/dev/null | grep -E ' h264_vaapi ' > /dev/null; then
    reference ffmpeg-intel-full "${intel[0]}" 0
    reference ffmpeg-amd-full "${amd[0]}" 0
else
    echo 'FFmpeg h264_vaapi unavailable; optional references skipped.'
fi
cat matrix.tsv
(( failures == 0 )) || fail "$failures native cases failed; archive partial results."
