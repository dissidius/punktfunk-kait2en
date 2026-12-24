#!/usr/bin/env bash
# PF06 transport tests. Only an explicit temporary-module option switches the driver.
set -Eeuo pipefail
umask 077
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail "Run without sudo."
stage=B16; target=600
[[ $# == 1 && ( $1 == --build-only || $1 == --temporary-module ) ]] || fail "Use --build-only or --temporary-module."
[[ $(uname -r) == 7.3.9-300.fc45.x86_64 ]] || fail "Expected the B17 kernel."
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.24.g3bd61bf.fc45 ]] || fail "Expected Build 24."
for c in cc ffprobe ffmpeg python3 timeout flock tar tee systemctl journalctl punktfunk-host fuser; do
    command -v "$c" >/dev/null || fail "Missing $c."
done
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
src="$here/pf06-v4l2-sidecar-b20.c"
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
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B20-IDR-PACING-$(date +%Y%m%d-%H%M%S)-XXXXXX")
start=$(date '+%Y-%m-%d %H:%M:%S.%6N')
exec 3>&1 4>&2
exec > >(trap '' HUP TERM INT; exec tee -i --output-error=warn "$out/results.log") 2>&1
tee_pid=$!
kernel_slice() {
    journalctl -k --since "$1" --no-pager -o short-precise 2>&1 |
        grep -Ei 't2.sidecar|apple.ave|apple.t2.bridge|apple_t2_vhci_hcd.*port=11|usb .*USB disconnect|video4linux|permission|journal|access|no entries|no data' || true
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
    trap - EXIT
    trap '' INT TERM HUP
    set +e
    if [[ $stage == B16 ]] && declare -F b10_cleanup >/dev/null; then
        b10_cleanup || rc=1
        if declare -F b16_trace_end >/dev/null; then b16_trace_end || rc=1; fi
        kernel_slice "$start" > "$out/kernel-through-restore.log"
    else
        kernel_slice "$start" > "$out/kernel-sidecar.log"
    fi
    inventory > "$out/video-nodes-after.txt"
    timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -E '^sessions[[:space:]]+[0-9]+[[:space:]]*$' > "$out/host-sessions-after.txt" || true
    rm -f "$out/probe" "$out/quality" "$out"/probe-{720,1080} "$out"/probe-{60-60-1,60-30-0,30-30-0} "$out"/quality-{720,1080}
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
trap 'exit 129' HUP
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
echo "===== PF06 B20 IDR pacing matrix $(date -Is) ====="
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
# Only store the access result, never an arbitrary kernel message.
if journalctl -k -n 1 -q --no-pager 2>/dev/null | grep -q .; then
    echo available > "$out/kernel-access.txt"
else
    echo unavailable > "$out/kernel-access.txt"
    echo "Kernel log access unavailable. Queue traces remain active."
fi
cp "$src" "$out/pf06-v4l2-sidecar-b8.c"
cp "$src" "$bridge" "$out/"
# Use identical pictures and bitrate; all arms serialize the first four inputs.
for pair in 60-60-1 60-30-0 30-30-0; do
    IFS=- read -r config pace window <<< "$pair"
    cc -std=c11 -O2 -Wall -Wextra -Werror -DPF06_WIDTH=1920 -DPF06_HEIGHT=1080 \
        -DPF06_PRESSURE_FRAMES="$target" -DPF06_GUARD_TEST=4 -DPF06_CONFIG_FPS="$config" \
        -DPF06_PACE_FPS="$pace" -DPF06_IDR_WINDOW="$window" "$out/pf06-v4l2-sidecar-b8.c" -o "$out/probe-$pair"
    "$out/probe-$pair" --selftest
    "$out/probe-$pair" --cut-selftest
done
available=$(df -Pk "$out" | awk 'END {print $4}')
[[ $available =~ ^[0-9]+$ ]] && (( available >= 2097152 )) || fail "Need at least 2 GiB free in Downloads."
ffmpeg -hide_banner -decoders > "$out/ffmpeg-decoders.txt" 2>&1 || true
printf 'case\tnative_rc\tsubmitted\treceived\tordered\tdecode\tverdict\n' > "$out/summary.tsv"
cat > "$out/validate.py" <<'PYVALIDATE'
import csv, json, re, sys

prefix, codec, count, check_decode, poll, *dimensions = sys.argv[1:]
count = int(count)
height = int(dimensions[0]) if dimensions else 720
guard_stage = dimensions[1] if len(dimensions) > 1 else ""
pace = int(dimensions[2])
config = int(dimensions[3])
window_mode = int(dimensions[4])
expected_keys = {0,73,150,263,300,420,450,503}
def guarded(i):
    return any(k-1 <= i <= k+3 for k in expected_keys)
guard_test = guard_stage in ("B13","B14","B15","B16")
width = height * 16 // 9
def require(ok, message):
    if not ok:
        raise SystemExit("PF06 validation error: " + message)

def rows(suffix):
    with open(prefix + suffix) as f:
        return list(csv.DictReader(f, delimiter="\t"))

events = rows("-ioctl.tsv")
frames = rows("-frames.tsv")
raw = [e for e in events if e["queue"] == "10" and e["op"] == "Q"]
reclaimed = [e for e in events if e["queue"] == "10" and e["op"] == "DQ"]
cap = [e for e in events if e["queue"] == "9" and e["op"] == "DQ" and int(e["bytesused"])]
require(len(raw) == len(reclaimed) == len(cap) == len(frames) == count, "queue counts")
require(all(int(e["errno"]) == 0 for e in events), "queue ioctl")
tags = [int(r["q_tag"]) for r in raw]
require(tags == sorted(set(tags)), "input timestamps")
require(tags == [int(e["returned_tag"]) for e in cap] == [int(f["tag_us"]) for f in frames], "capture timestamps")
require(tags == sorted(int(e["returned_tag"]) for e in reclaimed), "raw reclaim timestamps")
sizes = [int(e["bytesused"]) for e in cap]
keys = []
with open(prefix+"."+codec, "rb") as stream:
    for i, size in enumerate(sizes):
        au = stream.read(size)
        require(len(au) == size, f"short access unit {i}")
        units = [n for n in re.split(b"\x00\x00\x01", au)[1:] if n]
        if codec == "h264":
            vcl = [n[0] & 31 for n in units if 1 <= (n[0] & 31) <= 5]
            idr = {5}
        else:
            vcl = [(n[0] >> 1) & 63 for n in units if len(n)>=2 and ((n[0] >> 1) & 63) <= 31]
            idr = {19,20}
        require(vcl, f"no video slice at {i}")
        if all(t in idr for t in vcl):
            keys.append(i)
    require(not stream.read(1), "trailing bytes")
requested = {0,173,503,733} if count == 900 else {0} | {
    base + offset for base in range(0, count, 600) for offset in (73,263,503)
    if base + offset < count}
if poll in ("cutidr","observe"):
    cuts = set(range(150, count, 150))
    found = {i for i,f in enumerate(frames) if int(f["luma_sad"]) >= 40*64*36}
    require(found == cuts, "scene detector coverage")
    if poll == "cutidr":
        requested |= cuts
    require({i for i,f in enumerate(frames) if int(f["request"])} == requested - {0}, "force requests")
print("PF06 bitstream IDR indexes:", keys)
require(requested.issubset(keys), "missing requested IDR")
if window_mode:
    require(set(keys) == expected_keys, "planned IDR pattern changed")
require(all((int(cap[i]["flags"],16) & 8) and int(frames[i]["key"]) for i in requested), "missing keyframe flag")
span = int(frames[-1]["submit_us"]) - int(frames[0]["submit_us"])
require(span>0,"submission interval")
fps = (count-1)*1e6/span
print(f"PF06 output avg_mbps={sum(sizes)*8*fps/count/1e6:.3f} max_AU_bytes={max(sizes)} actual_fps={fps:.2f}")
if check_decode == "yes":
    data = json.load(open(prefix+"-decode.json"))
    s = data["streams"][0]
    pics = data["frames"]
    require((s["codec_name"],s["width"],s["height"]) == (codec,width,height), "decoded format")
    require(s["pix_fmt"] in ("yuv420p","yuvj420p") and len(pics)==count,"decoded frames")
    print("PF06 decoded pictures:",len(pics),"decoder key flags:",sum(int(f.get("key_frame",0)) for f in pics))
if count in (600,1800):
    pending=peak=hits=idx=overlap=0
    queued = False
    if guard_stage == "B16":
        label = prefix.rsplit("/", 1)[-1]
        mode = label.split("-")[5]
        require(mode in ("queued","barrier") and poll == "cutidr" and count == 600, "queue mode")
        queued = mode == "queued"
        with open(prefix+"-native.log") as f:
            runs = [line for line in f if line.startswith("PF06 B20 codec=")]
        require(len(runs) == 1 and f" poll={mode} " in runs[0] and f" config_fps={config} pace_fps={pace} idr_window={window_mode} startup_serial=1" in runs[0], "probe mode")
    last_step = (24 if codec == "h264" else 18) if guard_stage == "B14" else 6
    offsets = (24,) if guard_stage in ("B15","B16") else range(6,last_step+1,6)
    boundaries = requested | {i+offset for i in requested for offset in offsets if i+offset < count}
    for e in events:
        if e["queue"]=="10" and e["op"]=="Q":
            if idx in requested and pending:
                overlap += 1
            if guard_test and not queued and idx in boundaries:
                require(pending == 0, f"undrained QP boundary at {idx}")
            if idx < 4 or (window_mode and guarded(idx)):
                require(pending == 0, f"unserialized frame {idx}")
            idx+=1
            pending+=1
            peak=max(peak,pending)
            hits+=int(pending==4)
        if e["queue"]=="9" and e["op"]=="DQ" and int(e["bytesused"]):
            pending-=1
        require(0<=pending<=4,"in-flight count")
    print(f"PF06 pending_peak={peak} four_outstanding_events={hits}")
    if count == 1800 or guard_test:
        window = 0
        max_window = 0
        left = 0
        for i,f in enumerate(frames):
            window += sizes[i]
            while int(f["submit_us"]) - int(frames[left]["submit_us"]) >= 1000000:
                window -= sizes[left]
                left += 1
            max_window = max(max_window, window)
        print(f"PF06 peak one-second submitted-time Mbps={max_window*8/1e6:.3f}")
    if guard_stage == "B16":
        require(idx == count and pending == 0, "final queue state")
        print(f"PF06 {mode} requests_with_pending_output={overlap}/{len(requested)-1}")
        if queued and pace == 60 and not window_mode and not overlap:
            print("PF06 coverage incomplete. No keyframe request overlapped a pending output.")
            sys.exit(42)
    if window_mode:
        stamps = [int(f["submit_us"]) for f in frames]
        for i in range(1,count):
            lower = 33334 if guarded(i) else 16667
            require(stamps[i]-stamps[i-1] >= lower, f"short guarded gap at {i}")
        ideal = (count-1)*1e6/sum(33334 if guarded(i) else 16667 for i in range(1,count))
        print(f"PF06 guarded cadence ideal={ideal:.2f} measured={fps:.2f}; not a 60fps pass")
        if not (ideal*0.96 <= fps <= ideal*1.01):
            sys.exit(42)
    elif not (pace*0.97 <= fps <= pace*1.01):
        print(f"PF06 coverage note: average submission rate outside requested {pace} fps tolerance")
        sys.exit(42)
    if poll=="hold":
        with open(prefix+"-native.log") as f:
            windows = [line for line in f if line.startswith("PF06 HOLD sent=")]
        print("PF06 four-credit windows:",sum(" pending=4 " in w for w in windows))
    if poll=="hold" and (hits<10 or sum(" pending=4 " in w for w in windows)!=10):
        print("PF06 incomplete coverage: four outstanding outputs did not occur in every hold window")
        sys.exit(42)
PYVALIDATE
passes=0; failures=0; pending=0; incomplete=0
validate_case() {
    local label=$1 codec=$2 native=$3 poll=$4 config=$5 pace=$6 window=$7 prefix="$out/$1" summary sent received ordered
    local decoder_pattern decode=not-run verdict probe_rc=0 decode_rc=0 validate_rc=0 height=720
    if [[ $stage == B1[2-6] && $label == *-1080p-* ]]; then height=1080; fi
    summary=$(grep '^PF06 SUMMARY ' "$prefix-native.log" | tail -n1 || true)
    sent=$(sed -nE 's/.* submitted=([0-9]+).*/\1/p' <<< "$summary")
    received=$(sed -nE 's/.* received=([0-9]+).*/\1/p' <<< "$summary")
    ordered=$(sed -nE 's/.* ordered=([0-9]+).*/\1/p' <<< "$summary")
    sent=${sent:-0}; received=${received:-0}; ordered=${ordered:-0}
    if (( native == 0 || native == 3 )); then
        if [[ "$sent" != "$target" || "$received" != "$target" || "$ordered" != "$target" ]] || ! grep -q ' drain=1 ' <<< "$summary"; then
            verdict=invalid-summary; failures=$((failures+1)); native=4
        else
            if [[ "$codec" == h264 ]]; then decoder_pattern='^[[:space:]]*V[^[:space:]]*[[:space:]]+(h264|libopenh264)[[:space:]]'
            else decoder_pattern='^[[:space:]]*V[^[:space:]]*[[:space:]]+(hevc|libde265)[[:space:]]'; fi
            if [[ $stage == B1[1-6] ]]; then
                # OpenH264 and native FFmpeg decode the B10 P pictures differently.
                decoder_pattern="^[[:space:]]*V[^[:space:]]*[[:space:]]+$codec[[:space:]]"
            fi
            if grep -Eq "$decoder_pattern" "$out/ffmpeg-decoders.txt"; then
                timeout --kill-after=2s 180s ffprobe -v error -f "$codec" -select_streams v:0 -show_streams -show_frames -show_entries stream=codec_name,width,height,pix_fmt:frame=key_frame -of json "$prefix.$codec" > "$prefix-decode.json" 2> "$prefix-ffprobe.log" || probe_rc=$?
                timeout --kill-after=2s 180s ffmpeg -nostdin -v error -xerror -hwaccel none -f "$codec" -i "$prefix.$codec" -f null - > "$prefix-decode.log" 2>&1 || decode_rc=$?
                if (( probe_rc == 0 && decode_rc == 0 )); then decode=pass; else decode=fail; fi
            else
                decode=independent-pending
            fi
            local check_decode=no
            if [[ $decode == pass ]]; then check_decode=yes; fi
            python3 "$out/validate.py" "$prefix" "$codec" "$target" "$check_decode" "$poll" "$height" "$stage" "$pace" "$config" "$window" || validate_rc=$?
            if (( native != 0 || (validate_rc != 0 && validate_rc != 42) )) || [[ "$decode" == fail ]]; then
                verdict=keyframe-or-decode-or-trace-fail; failures=$((failures+1))
            elif (( validate_rc == 42 )); then
                verdict=coverage-incomplete; incomplete=$((incomplete+1))
            elif [[ "$decode" == independent-pending ]]; then
                verdict=native-idr-pass-decode-pending; pending=$((pending+1))
            else
                verdict=pass; passes=$((passes+1))
            fi
        fi
    else
        verdict=transport-fail; failures=$((failures+1))
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$native" "$sent" "$received" "$ordered" "$decode" "$verdict" | tee -a "$out/summary.tsv"
}
# All arms retain B18's input generator, bitrate, driver and four-credit transport.
cp "$here/pf06-b18-module.sh" "$here/pf06-b16-trace.sh" "$here/pf06-b20-report.py" "$here/pf06-b20-harness.sh" "$out/"
source "$here/pf06-b18-module.sh"
source "$here/pf06-b16-trace.sh"
b10_build
b10_quality_build
[[ $1 == --temporary-module ]] || { echo "Build-only check complete."; exit 0; }
b16_trace_begin
b10_load
printf 'case\tcodec\tnative\tqp\tconfig_fps\tpace_fps\tidr_window\n' > "$out/arms.tsv"
# Only the temporary module carries these parameters. No host flags are changed.
set_param() {
    local path="$b10_sys/parameters/$1"
    printf '%s\n' "$2" | sudo tee "$path" >/dev/null
    [[ $(sudo cat "$path") == "$2" ]] || fail "Parameter readback mismatch: $1."
}
run_arm() {
    local codec=$1 qp=$2 config=$3 pace=$4 window=$5 native=0 label prefix since attempt
    check_idle; check_node; b16_check_usb
    b10_test_loaded || fail "Module identity changed."
    [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail "Sidecar is busy."
    if sudo fuser "$dev" >/dev/null 2>&1; then fail "Sidecar in use."; fi
    set_param pf06_min_qp "$qp"
    set_param pf06_guard_qp 0
    set_param pf06_guard_frames 0
    set_param pf06_ramp_step 0
    set_param pf06_realtime 1
    set_param pf06_limit_125ms 0
    label="$codec-cutidr-elapsed-c4-16946000-queued-1080p-qp$qp-config$config-pace$pace-window$window"
    prefix="$out/$label"
    since=$(date '+%Y-%m-%d %H:%M:%S.%6N')
    echo "===== B20 $label ($target frames) ====="
    timeout --kill-after=5s 60s "$out/probe-$config-$pace-$window" "$dev" "$codec" cutidr elapsed 4 16946000 queued "$prefix" > "$prefix-native.log" 2>&1 || native=$?
    cat "$prefix-native.log"
    # Journal events can lag the ioctl exit.
    for ((attempt=0;attempt<10;attempt++)); do
        kernel_slice "$since" > "$prefix-kernel.log"
        if grep -q 'PF06_B10 close ' "$prefix-kernel.log"; then break; fi
        sleep 0.1
    done
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$codec" "$native" "$qp" "$config" "$pace" "$window" >> "$out/arms.tsv"
    check_node; b16_check_usb; check_idle
    [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail "Sidecar did not release the device."
    # Do not continue after an unexpected device failure. Distinct ordinary synthetic
    # gaps can be compared only when the session closed cleanly.
    if grep -Ei 'port state change event: port=11 state=disconnected|encoder detached|no CAPTURE buffer queued|frame .*not taken by the T2|EncodeFrame .*failed|frame .*encoder status|bad bitstream|receive failed|packet over .*dropping' "$prefix-kernel.log"; then
        fail "Kernel transport/queue fault. Stop before reopening."
    fi
    [[ $native == 0 || $native == 2 || $native == 3 ]] || fail "Native I/O/close error or timeout. Stop."
    grep -q ' close_rc=0 ' "$prefix-native.log" || fail "No clean native close."
    grep -q "PF06_B10 open qp=$qp ret=0" "$prefix-kernel.log" || fail "QP not acknowledged."
    grep -q "PF06_B18 realtime=1 ret=0" "$prefix-kernel.log" || fail "RealTime not acknowledged."
    ! grep -q 'PF06_B18 rate_limit_bytes=' "$prefix-kernel.log" || fail "Unexpected rate limit."
    grep -Eq "session .*: 1920x1080 (H.264|HEVC), $config fps, 16946000 bit/s" "$prefix-kernel.log" || fail "Firmware session cadence mismatch."
    grep -q 'PF06_B10 close ' "$prefix-kernel.log" || fail "No close counter evidence."
    if [[ $native == 0 ]]; then
        grep -q "PF06_B10 close replies=$target empty=0 errors=0" "$prefix-kernel.log" ||
            fail "Complete probe lacks matching firmware reply counters."
    fi
    echo "B20 arm native_rc=$native"
    last_native=$native
    sleep 2
}
# Complete the missing HEVC low-cadence cases before the near-60fps arms.
# Stop on detach, never retry a fault. A low-cadence gap disqualifies HEVC's window test.
hevc_low_ok=1
run_arm hevc 34 30 30 0
[[ $last_native == 0 ]] || hevc_low_ok=0
run_arm hevc 34 60 30 0
[[ $last_native == 0 ]] || hevc_low_ok=0
run_arm h264 34 60 60 1
if (( hevc_low_ok )); then
    run_arm hevc 34 60 60 1
else
    echo "HEVC slow-cadence failure; skip the HEVC window arm."
fi
b10_restore || fail "Stock module restoration needs attention."
b16_trace_end || fail "Trace or USB identity restoration needs attention."
while IFS=$'\t' read -r label codec native qp config pace window; do
    [[ $label != case ]] || continue
    validate_case "$label" "$codec" "$native" cutidr "$config" "$pace" "$window"
done < "$out/arms.tsv"
# Use a native decoder if present; archive every stream for independent review.
while IFS=$'\t' read -r label codec native qp config pace window; do
    [[ $label != case && $native == 0 ]] || continue
    prefix="$out/$label"
    if grep -Eq "^[[:space:]]*V[^[:space:]]*[[:space:]]+$codec[[:space:]]" "$out/ffmpeg-decoders.txt"; then
        if timeout --kill-after=2s 180s ffmpeg -nostdin -v error -xerror -hwaccel none \
            -f "$codec" -c:v "$codec" -i "$prefix.$codec" -pix_fmt yuv420p -fps_mode passthrough -f rawvideo - \
            2>"$prefix-quality.log" | "$out/quality-1080" > "$prefix-quality.tsv.partial"; then
            mv "$prefix-quality.tsv.partial" "$prefix-quality.tsv"
            tail -1 "$prefix-quality.tsv"
        else
            echo "Luma comparison pending for $label."
            incomplete=$((incomplete+1))
        fi
    fi
done < "$out/arms.tsv"
python3 "$here/pf06-b20-report.py" "$out" | tee "$out/cadence.tsv"
if (( ! hevc_low_ok )); then incomplete=$((incomplete+1)); fi
echo "B20 matrix: local_passes=$passes transport_or_validation_failures=$failures independent_decode_pending=$pending coverage_incomplete=$incomplete"
echo "B20 is a diagnostic comparison; guarded cadence is variable, not full 60 fps. Stock is restored; no live host settings changed."
if (( failures )); then exit 1; elif (( pending || incomplete )); then exit 2; fi
