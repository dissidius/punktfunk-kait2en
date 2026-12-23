#!/usr/bin/env bash
# Compare Intel's two VAAPI H.264 entrypoints at the same wire budget.
set -Eeuo pipefail
umask 077
unit=punktfunk-host.service
state="$HOME/.local/state/punktfunk-kait2en"
dropdir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$unit.d"
drop="$dropdir/94-kait2en-pf05-h264-ab.conf"
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail 'Run as your desktop user, not root.'
for c in rpm punktfunk-host timeout flock tar systemctl journalctl; do command -v "$c" >/dev/null || fail "Missing $c"; done
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail 'Another upgrade or diagnostic is running.'
out=$(mktemp -d "$HOME/Downloads/PF05-INTEL-H264-AB-$(date +%Y%m%d-%H%M%S)-XXXXXX")
start=$(date -Is)
owned=0
idle() {
    systemctl --user is-active --quiet "$unit" &&
    timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
}
wait_idle() {
    for ((i=0;i<60;i++)); do
        if idle; then return 0; fi
        sleep 1
    done
    return 1
}
read_vars() {
    local pid
    pid=$(systemctl --user show -p MainPID --value "$unit")
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    tr '\0' '\n' <"/proc/$pid/environ" | grep -E '^PUNKTFUNK_(KAIT2EN_SIDECAR|KAIT2EN_GPU_HEALTH|MUTTER_HEADLESS_POWER_CYCLE|RENDER_NODE|ENCODER|PERF|VAAPI_LOW_POWER)=' || true
}
capture() {
    local pid=$1 filename=$2
    journalctl --user -u "$unit" "_PID=$pid" --since "$start" --no-pager -o short-iso-precise >"$filename"
}
finish() {
    local rc=$? restored=not-needed
    trap - EXIT INT TERM
    set +e
    journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise >"$out/test-host.log" 2>&1
    journalctl -k --since "$start" --no-pager >"$out/kernel.log" 2>&1
    if (( owned )); then
        echo '===== RESTORING ORIGINAL HOST ====='
        if [[ ! -L "$drop" ]] && cmp -s "$drop" "$out/expected.conf"; then
            rm -- "$drop"
            if systemctl --user daemon-reload && systemctl --user restart "$unit" && wait_idle; then
                read_vars >"$out/restored-vars.txt"
                pid=$(systemctl --user show -p MainPID --value "$unit")
                capture "$pid" "$out/restored-startup.log"
                if grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/restored-vars.txt" &&
                    ! grep -q '^PUNKTFUNK_VAAPI_LOW_POWER=' "$out/restored-vars.txt" &&
                    ! grep -q '^PUNKTFUNK_KAIT2EN_SIDECAR=' "$out/restored-vars.txt" &&
                    grep -q 'reason="intel-preferred-healthy"' "$out/restored-startup.log"; then
                    restored=yes
                else restored=no; rc=1; fi
            else restored=no; rc=1; fi
        else
            echo "ERROR: Test drop-in was modified externally; not removing $drop" >&2
            restored=no; rc=1
        fi
    fi
    journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise >"$out/all-host.log" 2>&1
    grep -E 'GPU health decision|VAAPI encode entrypoint|native VAAPI encode session open|stage perf|perf tx_mbps|encode stall detected|encoder submit failed' "$out/test-host.log" >"$out/encoder-summary.log" || true
    printf 'RESTORED=%s EXIT=%d\n' "$restored" "$rc" | tee -a "$out/results.log"
    if tar -C "$(dirname "$out")" -czf "$out.tar.gz" "$(basename "$out")"; then
        echo "Upload: $out.tar.gz"
    else
        echo "Archive creation failed; logs retained in $out" >&2
        rc=1
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
{
    echo "===== PF05 INTEL H264 A/B: $start ====="
    uname -r
    rpm -q punktfunk
} | tee "$out/results.log"
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.20.gf44b8d2.fc45 ]] || fail 'This test requires Build 20.'
[[ ! -e "$drop" && ! -L "$drop" ]] || fail "Existing test drop-in: $drop"
idle || fail 'Disconnect all clients and ensure the management API is ready.'
read_vars | tee "$out/before-vars.txt"
grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/before-vars.txt" ||
    fail 'Expected persistent Intel-first policy is not active.'
! grep -Eq '^PUNKTFUNK_(VAAPI_LOW_POWER|KAIT2EN_SIDECAR)=' "$out/before-vars.txt" ||
    fail 'A low-power or Sidecar override already exists; disable it before testing.'
mkdir -p "$dropdir"
test_stage() {
    local mode=$1 lp=$2 expected=$3 entrypoint=$4 pid notes
    idle || fail 'Disconnect all clients before switching test phases.'
    if (( owned )); then
        [[ ! -L "$drop" ]] && cmp -s "$drop" "$out/expected.conf" ||
            fail 'Test drop-in changed externally.'
        rm -- "$drop"
        owned=0
    fi
    printf '[Service]\nEnvironment=PUNKTFUNK_VAAPI_LOW_POWER=%s\nEnvironment=PUNKTFUNK_PERF=1\n' "$lp" >"$out/expected.conf"
    ( set -C; cat "$out/expected.conf" >"$drop" )
    owned=1
    systemctl --user daemon-reload
    systemctl --user restart "$unit"
    wait_idle || fail 'Host failed to become ready.'
    read_vars >"$out/$mode-vars.txt"
    grep -qx "PUNKTFUNK_VAAPI_LOW_POWER=$lp" "$out/$mode-vars.txt" ||
        fail 'Test entrypoint override is not active.'
    pid=$(systemctl --user show -p MainPID --value "$unit")
    capture "$pid" "$out/$mode-startup.log"
    grep -q 'reason="intel-preferred-healthy"' "$out/$mode-startup.log" ||
        fail 'Set host GPU and Encoder to Auto; Intel health must pass.'
    echo "===== $mode: Intel H.264 (expected low_power=$expected) ====="
    cat <<'GUIDE'
Huawei P40 Pro first; use 1920x1080 @ 60, H.264, fixed 20 Mbps.
Disable HDR, 10-bit SDR and 4:4:4. Repeat the same game scene if possible.
Play for 60-90 seconds, take phone screenshots and note blur/latency.
Optional: repeat using the Honor Magic 6 Pro at the same settings.
Disconnect ALL clients before continuing.
GUIDE
    while :; do
        read -r -p 'All clients disconnected? Press Enter: ' _
        if idle; then break; fi
        echo 'A session is active or the API is not ready.'
    done
    read -r -p 'Visual/performance notes: ' notes
    printf '%s\n' "$notes" >"$out/$mode-notes.txt"
    capture "$pid" "$out/$mode-live.log"
    if grep -E "native VAAPI encode session open codec=H264 width=1920 height=1080 fps=60 bitrate_bps=[0-9]+.*vendor=Some\(32902\) low_power=$expected" "$out/$mode-live.log" &&
        grep -q "VAAPI encode entrypoint profile=7 entrypoint=$entrypoint" "$out/$mode-live.log" &&
        grep -q 'session complete' "$out/$mode-live.log"; then
        printf '%s=PATH_CONFIRMED\n' "$mode" | tee -a "$out/results.log"
    else
        printf '%s=PATH_NOT_CONFIRMED\n' "$mode" | tee -a "$out/results.log"
        return 1
    fi
}
test_stage A-LOW-POWER 1 true 8
test_stage B-FULL 0 false 6
echo 'Both Intel H.264 paths confirmed; image quality and latency require review.' | tee -a "$out/results.log"
