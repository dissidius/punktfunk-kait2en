#!/usr/bin/env bash
# Read-only live regression collection for the upstream-synced Build 29.
set -Eeuo pipefail
umask 077
[[ $EUID != 0 ]] || { echo 'Run as your desktop user, not root.' >&2; exit 2; }
for cmd in rpm punktfunk-host timeout flock tar systemctl journalctl gdctl busctl; do
    command -v "$cmd" >/dev/null || { echo "Missing $cmd" >&2; exit 2; }
done
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || { echo 'Another upgrade or diagnostic is running.' >&2; exit 2; }
out=$(mktemp -d "$HOME/Downloads/PF-B29-LIVE-$(date +%Y%m%d-%H%M%S)-XXXXXX")
start=$(date -Is)
unit=punktfunk-host.service
poll_pid=
snapshot() {
    printf '\n===== %s =====\n' "$(date -Is)"
    systemctl --user show "$unit" -p ActiveState -p SubState -p MainPID -p NRestarts || true
    timeout 3s punktfunk-host ctl sessions || true
    timeout 3s gdctl show || true
    timeout 2s busctl --user get-property org.gnome.Mutter.DisplayConfig \
        /org/gnome/Mutter/DisplayConfig org.gnome.Mutter.DisplayConfig PowerSaveMode || true
    local f d
    for f in /sys/class/drm/card*-*/status; do
        [[ -r "$f" ]] || continue
        d=${f%/status}
        printf '%s status=%s enabled=%s dpms=%s\n' "${d##*/}" \
            "$(cat "$f" 2>/dev/null || echo unknown)" \
            "$(cat "$d/enabled" 2>/dev/null || echo unknown)" \
            "$(cat "$d/dpms" 2>/dev/null || echo unknown)"
    done
}
stop_poll() {
    if [[ -n $poll_pid ]]; then
        kill "$poll_pid" 2>/dev/null || true
        wait "$poll_pid" 2>/dev/null || true
        poll_pid=
    fi
}
finish() {
    local rc=$?
    trap - EXIT
    trap '' INT TERM HUP
    set +e
    stop_poll
    snapshot > "$out/after.txt" 2>&1
    journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise > "$out/host.log" 2>&1
    journalctl --user -u punktfunk-web.service -u punktfunk-scripting.service \
        --since "$start" --no-pager -o short-iso-precise > "$out/other-services.log" 2>&1
    journalctl -b -k --since "$start" --no-pager -o short-iso-precise 2>&1 |
        grep -Ei 'i915|amdgpu|drm|gpu|mutter|edp|apple[_-]t2|t2.sidecar|usb disconnect|permission|journal|no entries' \
        > "$out/kernel-filtered.log" || true
    printf 'EXIT=%s (no host configuration changed by collector)\n' "$rc" | tee -a "$out/results.txt"
    if tar -C "$(dirname "$out")" -czf "$out.tar.gz" "$(basename "$out")"; then
        echo "Upload: $out.tar.gz"
    else
        echo "Archive creation failed. Logs retained in $out" >&2
        rc=1
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
fail() { echo "ERROR: $*" | tee -a "$out/results.txt" >&2; exit 1; }
idle() {
    systemctl --user is-active --quiet "$unit" &&
        timeout 5s punktfunk-host ctl sessions 2>/dev/null | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
}
wait_idle() {
    local i
    for ((i=0;i<10;i++)); do
        idle && return 0
        sleep 1
    done
    return 1
}
read_vars() {
    local pid
    pid=$(systemctl --user show -p MainPID --value "$unit")
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    # Only these non-secret settings are recorded.
    tr '\0' '\n' < "/proc/$pid/environ" |
        grep -E '^PUNKTFUNK_(KAIT2EN_GPU_HEALTH|MUTTER_HEADLESS_POWER_CYCLE|KAIT2EN_SIDECAR(_B25_TEST|_QP38_TEST)?|RENDER_NODE|ENCODER)=' |
        sort || true
}
expected=0.49.0-1.kait2en.29.g73368a7.fc45
{
    date -Is
    uname -r
    cat /etc/fedora-release 2>/dev/null || cat /etc/os-release || true
    rpm -q punktfunk punktfunk-web punktfunk-seats punktfunk-bun punktfunk-scripting
    echo "===== GPU devices ====="
    ls -l /dev/dri/by-path/ 2>&1 || true
    echo "===== Driver identities ====="
    for m in i915 amdgpu drm_display_helper apple_t2_bridge t2_sidecar; do
        echo "--- $m ---"
        modinfo -F srcversion "$m" 2>/dev/null || true
        cat "/sys/module/$m/srcversion" 2>/dev/null || true
    done
    echo "===== Host settings (allowlist) ====="
    read_vars
    echo "===== Startup GPU health ====="
    journalctl --user -u "$unit" -b --no-pager -o short-iso |
        grep -E 'PF05 GPU health decision|PF05 startup GPU health selection applied' | tail -6 || true
} > "$out/baseline.txt" 2>&1 || fail 'Baseline collection failed.'
snapshot > "$out/before.txt" 2>&1 || true
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == "$expected" ]] ||
    fail 'Requires Build 29.'
idle || fail 'Disconnect every client and ensure the host is running.'
vars=$(read_vars)
grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' <<< "$vars" || fail 'Intel-first policy missing.'
grep -qx 'PUNKTFUNK_MUTTER_HEADLESS_POWER_CYCLE=1' <<< "$vars" || fail 'Native headless policy missing.'
if grep -Eq '^PUNKTFUNK_KAIT2EN_SIDECAR(_B25_TEST|_QP38_TEST)?=(1|true|yes|on)$' <<< "$vars"; then
    fail 'Sidecar test override is active; restore normal Intel-first operation first.'
fi
pref=$(sed -n 's/^PUNKTFUNK_ENCODER=//p' <<< "$vars")
[[ -z $pref || $pref == auto ]] || fail 'Host encoder must be Auto for this regression.'
echo '===== BUILD 29 LIVE REGRESSION =====' | tee "$out/results.txt"
echo 'Default for every phase: 1080p60, fixed 20 Mbps, SDR 8-bit, 4:4:4 OFF unless specified.'
echo 'Keep this terminal open. Do not change pairing or the host encoder policy.'
echo 'If a physical display fails to restore, disconnect all clients and stop the test.'
echo 'No package, driver, power, or host settings are changed by the collector.'
echo 'Only client settings and your dock/display choices change during the test.'
echo 'Logs may include device names and private network addresses; review before sharing.'
run_phase() {
    local id=$1 label=$2 instructions=$3 answer verdict notes
    printf '\n===== %s: %s =====\n%s\n' "$id" "$label" "$instructions"
    read -r -p 'Enter to start; s to skip; q to stop: ' answer || exit 1
    case "$answer" in
        s|S) printf '%s\tSKIPPED\n' "$id" | tee -a "$out/results.txt"; return ;;
        q|Q) exit 0 ;;
    esac
    wait_idle || fail 'Previous session is still active.'
    printf '%s\tBEGIN\t%s\n' "$id" "$(date -Is)" | tee -a "$out/results.txt"
    (
        trap 'exit 0' TERM INT HUP
        while :; do snapshot; sleep 4; done
    ) > "$out/$id-snapshots.txt" 2>&1 &
    poll_pid=$!
    echo 'Test now. Disconnect all clients at the end, then return to this terminal.'
    read -r -p 'Press Enter when the test is finished: ' answer || exit 1
    stop_poll
    snapshot > "$out/$id-after.txt" 2>&1 || true
    wait_idle || fail 'Host is not idle after the test; stopping without further tests.'
    while :; do
        read -r -p 'Result [pass/fail/partial]: ' verdict || exit 1
        case "$verdict" in pass|fail|partial) break ;; esac
    done
    read -r -p 'Notes (quality, fps, audio, input, display restore): ' notes || exit 1
    printf '%s\t%s\t%s\t%s\n' "$id" "$verdict" "$(date -Is)" "$notes" | tee -a "$out/results.txt"
    if [[ $verdict == fail ]]; then
        echo 'A regression was reported. Stop here and upload the archive for review.'
        exit 1
    fi
}
run_phase A 'Honor Magic 6 Pro — Intel HEVC' \
    'Docked, normal/mirrored desktop. Existing pairing, HEVC 8-bit. Play a moving game scene for 45–60 seconds; check image, audio, input, fps.'
run_phase B 'Huawei P40 Pro — Intel H.264' \
    'Same game/scene, H.264 8-bit. Check old blurry/foggy issue and decoding latency. Disconnect normally.'
run_phase C 'Honor Magic 6 Pro — headless docked' \
    'HEVC 1080p60, Only screen/headless. Verify physical monitors dark, stream usable. Disconnect; wait 10 seconds; check every original monitor and scaling restore.'
run_phase D 'Honor Magic 6 Pro — headless undocked' \
    'Undock while idle before pressing Enter. Internal display on. HEVC Only screen at 1600x900@60, then repeat 1080p60. After each disconnect wait 10 seconds; check panel recovery and original scale.'
run_phase E 'Two clients — transition' \
    'While idle, dock if desired. Client 1 Honor HEVC Only screen at 1080p60; wait 10s. Connect client 2 Huawei HEVC at 720p60 Only screen if supported; wait 10s. Disconnect Honor first. Wait 10s; verify Huawei survives and physical outputs remain appropriate. Disconnect Huawei; wait 10s; verify restoration.'
run_phase F 'Honor Magic 6 Pro — PyroWave' \
    '1080p60, 20 Mbps, 8-bit SDR, normal streaming. Check moving content, audio and controls, then disconnect.'
run_phase G 'Honor Magic 6 Pro — HEVC Main10 (optional)' \
    'If available, test 10-bit SDR and then HDR separately at 1080p60; verify negotiated 10-bit, image/colors and restoration. Report separately in notes. Skip if unavailable.'
echo '===== MATRIX FINISHED ====='
echo 'User observations are not automatic hardware passes; journal review is still required.'
