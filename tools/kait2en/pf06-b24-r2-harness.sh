#!/usr/bin/env bash
# PF06 transport tests. Only an explicit temporary-module option switches the driver.
set -Eeuo pipefail
umask 077
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail "Run without sudo."
stage=B16
[[ $# == 1 && ( $1 == --build-only || $1 == --temporary-module ) ]] || fail "Use --build-only or --temporary-module."
for c in cc ffprobe ffmpeg python3 timeout flock tar tee systemctl journalctl punktfunk-host fuser; do
    command -v "$c" >/dev/null || fail "Missing $c."
done
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
src="$here/pf06-v4l2-sidecar-b22.c"
bridge="$here/pf06-t2-sidecar-native-b22.c"
[[ -f "$src" && -f "$bridge" ]] || fail "Download both C files beside this script."
# The source is pinned in the download instructions; also verify the bridge bytes.
expected_bridge=12461f7865cb8d0237ec2cfd0e703aaf7d5bb8f7334ecb2375d9c9f9fb55575a
actual_bridge=$(sha256sum "$bridge" | cut -d ' ' -f 1)
[[ "$actual_bridge" == "$expected_bridge" ]] || fail "Diagnostic bridge checksum mismatch."
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail "Another upgrade or diagnostic is running."
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B24-R2-LOW-LATENCY-$(date +%Y%m%d-%H%M%S)-XXXXXX")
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
    rm -f "$out/probe" "$out/quality" "$out"/probe-{600,1800} "$out"/quality-{600,1800} "$out"/probe-{720,1080} "$out"/probe-{30-30-1,30-30-2,60-60-0,60-60-1,60-60-2,60-60-3} "$out"/quality-{720,1080}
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
echo "===== PF06 B24 R2 encoder specification A/B $(date -Is) ====="
kernel=$(uname -r)
# Capture enough to diagnose a changed kernel/module baseline without altering it.
{
    echo "kernel=$kernel"
    echo "KaiT2en checkout:"
    git -C /usr/local/src/KaiT2en-Fedora rev-parse HEAD || true
    echo "Relevant installed RPMs (including install times):"
    rpm -q --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}  %{INSTALLTIME:date}\n' \
        kernel-core kernel-devel punktfunk mutter gnome-shell mesa-dri-drivers mesa-vulkan-drivers \
        mesa-va-drivers mesa-va-drivers-freeworld libva libva-intel-media-driver \
        intel-media-driver pipewire wireplumber ffmpeg ffmpeg-free gcc v4l-utils || true
    echo "DKMS:"
    if command -v dkms >/dev/null; then timeout 10 dkms status -k "$kernel" || true; fi
    echo "Module files and loaded source versions:"
    for module in t2_sidecar apple_t2_bridge apple_t2_vhci_hcd i915 amdgpu brcmfmac thunderbolt; do
        echo "[$module]"
        modinfo -n "$module" || true
        modinfo -F srcversion "$module" || true
        modinfo -F vermagic "$module" || true
        if [[ -r /sys/module/$module/srcversion ]]; then
            printf 'loaded_srcversion='
            cat "/sys/module/$module/srcversion"
        else
            echo "loaded_srcversion=unavailable"
        fi
    done
    echo "BTF/build files:"
    for p in "/lib/modules/$kernel/build/vmlinux" "/lib/modules/$kernel/build/vmlinux.unstripped" /sys/kernel/btf/vmlinux; do
        if [[ -r $p ]]; then echo "present $p"; else echo "unavailable $p"; fi
    done
} > "$out/platform-baseline.txt" 2>&1
cat "$out/platform-baseline.txt"
if command -v dnf >/dev/null; then
    timeout 15 dnf history info last > "$out/dnf-last-transaction.txt" 2>&1 || true
fi
# Accept only the previous exact kernel or Fedora's verified 7.3.11 update.
# The original strict stock module identity check in b10_build remains intact.
case "$kernel" in
    7.3.9-300.fc45.x86_64|7.3.11-300.fc45.x86_64) ;;
    *) fail "Unsupported kernel $kernel; archive baseline for review.";;
esac
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.24.g3bd61bf.fc45 ]] || fail "Expected Build 24; archive baseline for review."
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
cp "$src" "$bridge" "$out/"
available=$(df -Pk "$out" | awk 'END {print $4}')
[[ $available =~ ^[0-9]+$ ]] && (( available >= 3145728 )) || fail "Need at least 3 GiB free in Downloads."
ffmpeg -hide_banner -decoders > "$out/ffmpeg-decoders.txt" 2>&1 || true
cp "$here/pf06-b22-quality.c" "$here/pf06-b24-module.sh" "$here/pf06-b23-validate.py" "$here/pf06-b16-trace.sh" "$here/pf06-b24-r2-harness.sh" "$out/"
for target in 600; do
    cc -std=c11 -O2 -Wall -Wextra -Werror -DPF06_WIDTH=1920 -DPF06_HEIGHT=1080 \
        -DPF06_PRESSURE_FRAMES="$target" -DPF06_GUARD_TEST=4 -DPF06_CONFIG_FPS=60 \
        -DPF06_PACE_FPS=60 -DPF06_IDR_PLAN=0 "$out/pf06-v4l2-sidecar-b22.c" -o "$out/probe-$target"
    "$out/probe-$target" --selftest
    "$out/probe-$target" --cut-selftest
    cc -std=c11 -O2 -Wall -Wextra -Werror -DPF06_WIDTH=1920 -DPF06_HEIGHT=1080 \
        -DPF06_PRESSURE_FRAMES="$target" -DPF06_GUARD_TEST=4 "$out/pf06-b22-quality.c" -lm -o "$out/quality-$target"
done
source "$here/pf06-b24-module.sh"
source "$here/pf06-b16-trace.sh"
b10_build
[[ $1 == --temporary-module ]] || { echo "Build-only check complete."; exit 0; }
b16_trace_begin
b10_load
printf 'case\tcodec\tqp\ttarget\tnative\tdrops\tpictures\tlow_latency\n' > "$out/arms.tsv"
set_param() {
    local path="$b10_sys/parameters/$1"
    printf '%s\n' "$2" | sudo tee "$path" >/dev/null
    [[ $(sudo cat "$path") == "$2" ]] || fail "Parameter readback mismatch: $1."
}
run_arm() {
    local codec=$1 qp=34 target=600 mode=$2 native=0 label prefix since attempt drops pics
    check_idle; check_node; b16_check_usb
    b10_test_loaded || fail "Module identity changed."
    [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail "Sidecar is busy."
    if sudo fuser "$dev" >/dev/null 2>&1; then fail "Sidecar in use."; fi
    set_param pf06_report_empty Y
    set_param pf06_min_qp "$qp"
    set_param pf06_guard_qp 0
    set_param pf06_guard_frames 0
    set_param pf06_ramp_step 0
    set_param pf06_realtime 1
    set_param pf06_limit_125ms 0
    set_param pf06_low_latency "$mode"
    label="$codec-cutidr-elapsed-c4-16946000-queued-1080p-qp$qp-config60-pace60-n$target-ll$mode"
    prefix="$out/$label"
    since=$(date '+%Y-%m-%d %H:%M:%S.%6N')
    echo "===== B24 $label ($target frames) ====="
    timeout --kill-after=5s 90s "$out/probe-$target" "$dev" "$codec" cutidr elapsed 4 16946000 queued "$prefix" > "$prefix-native.log" 2>&1 || native=$?
    cat "$prefix-native.log"
    for ((attempt=0;attempt<10;attempt++)); do
        kernel_slice "$since" > "$prefix-kernel.log"
        if grep -q 'PF06_B10 close ' "$prefix-kernel.log"; then break; fi
        sleep 0.1
    done
    drops=$(sed -nE 's/.* dropped=([0-9]+).*/\1/p' "$prefix-native.log" | tail -1)
    pics=$(sed -nE 's/.* pictures=([0-9]+).*/\1/p' "$prefix-native.log" | tail -1)
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$codec" "$qp" "$target" "$native" "${drops:-unknown}" "${pics:-unknown}" "$mode" >> "$out/arms.tsv"
    check_node; b16_check_usb; check_idle
    [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail "Sidecar did not release the device."
    if grep -Ei 'port state change event: port=11 state=disconnected|encoder detached|no CAPTURE buffer queued|frame .*not taken by the T2|EncodeFrame .*failed|frame .*encoder status|bad bitstream|receive failed|packet over .*dropping' "$prefix-kernel.log"; then
        fail "Kernel transport/queue fault. Stop before reopening."
    fi
    [[ $native == 0 ]] || fail "Unknown gap, missing requested IDR, drop limit, I/O error or timeout. Stop without retry."
    [[ $drops =~ ^[0-9]+$ && $pics =~ ^[0-9]+$ ]] || fail "No completion counters."
    grep -q ' close_rc=0 ' "$prefix-native.log" || fail "No clean native close."
    grep -q "PF06_B24 spec low_latency=$mode ret=0" "$prefix-kernel.log" || fail "OpenSession spec not acknowledged."
    grep -q "PF06_B10 open qp=$qp ret=0" "$prefix-kernel.log" || fail "QP not acknowledged."
    grep -q "PF06_B18 realtime=1 ret=0" "$prefix-kernel.log" || fail "RealTime not acknowledged."
    ! grep -q 'PF06_B18 rate_limit_bytes=' "$prefix-kernel.log" || fail "Unexpected rate limit."
    grep -Eq "session .*: 1920x1080 (H.264|HEVC), 60 fps, 16946000 bit/s" "$prefix-kernel.log" || fail "Firmware cadence mismatch."
    grep -q "PF06_B10 close replies=$target empty=$drops errors=0" "$prefix-kernel.log" || fail "Firmware reply counters mismatch."
    python3 "$here/pf06-b23-validate.py" "$prefix" "$codec" "$target" no | tee "$prefix-accounting.log"
    sleep 2
}
# Baseline controls omit the specification key. The other settings are identical.
# Fail closed on transport/USB/open/IDR faults, not on explicitly accounted skips.
run_arm h264 0
run_arm hevc 0
run_arm h264 1
run_arm hevc 1
set_param pf06_low_latency 0
set_param pf06_report_empty N
b10_restore || fail "Stock module restoration needs attention."
b16_trace_end || fail "Trace or USB identity restoration needs attention."
pending=0; with_drops=0; lossless=0; failure=0
printf 'case\tdecode\tverdict\n' > "$out/summary.tsv"
while IFS=$'\t' read -r label codec qp target native drops pics mode; do
    [[ $label != case ]] || continue
    prefix="$out/$label"
    decode=independent-pending
    if grep -Eq "^[[:space:]]*V[^[:space:]]*[[:space:]]+$codec[[:space:]]" "$out/ffmpeg-decoders.txt"; then
        if timeout --kill-after=2s 300s ffprobe -v error -f "$codec" -select_streams v:0 -show_streams -show_frames -show_entries stream=codec_name,width,height,pix_fmt:frame=key_frame -of json "$prefix.$codec" > "$prefix-decode.json" 2> "$prefix-ffprobe.log" &&
           timeout --kill-after=2s 300s ffmpeg -nostdin -v error -xerror -hwaccel none -f "$codec" -i "$prefix.$codec" -f null - > "$prefix-decode.log" 2>&1 &&
           python3 "$here/pf06-b23-validate.py" "$prefix" "$codec" "$target" yes; then
            if timeout --kill-after=2s 300s ffmpeg -nostdin -v error -xerror -hwaccel none \
                -f "$codec" -c:v "$codec" -i "$prefix.$codec" -pix_fmt yuv420p -fps_mode passthrough -f rawvideo - \
                2>"$prefix-quality.log" | "$out/quality-$target" "$prefix-map.txt" > "$prefix-quality.tsv.partial"; then
                mv "$prefix-quality.tsv.partial" "$prefix-quality.tsv"
                tail -1 "$prefix-quality.tsv"
                decode=pass
            else
                decode=fail
            fi
        else
            decode=fail
        fi
    fi
    if [[ $decode == fail ]]; then verdict=decode-failed; failure=$((failure+1))
    elif [[ $decode == independent-pending ]]; then
        verdict=decode-pending; pending=$((pending+1))
        if (( drops )); then verdict=explicit-drops-decode-pending; with_drops=$((with_drops+1)); fi
    elif (( drops )); then verdict=decoded-with-explicit-drops; with_drops=$((with_drops+1))
    else verdict=no-drop-count-decode-pass; lossless=$((lossless+1)); fi
    printf '%s\t%s\t%s\n' "$label" "$decode" "$verdict" | tee -a "$out/summary.tsv"
done < "$out/arms.tsv"
echo "B24 matrix: no-drop-decoded=$lossless explicit-drop-cases=$with_drops independent-decode-pending=$pending decode-failure=$failure"
echo "This diagnostic never synthesizes missing pictures. Stock restored; no live host settings changed."
if (( failure )); then exit 1; elif (( with_drops || pending )); then exit 2; fi
