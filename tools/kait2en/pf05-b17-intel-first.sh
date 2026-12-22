#!/usr/bin/env bash
# PF-05 Build 17: opt-in Intel-first health startup and live Auto verification.
# The only service change is an owned runtime drop-in, removed on exit.
set -Eeuo pipefail
umask 077
expected=0.49.0-1.kait2en.17.g4ab2fb5.fc45
unit=punktfunk-host.service
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID != 0 && -t 0 ]] || fail "Run from a terminal as your desktop user."
for cmd in rpm punktfunk-host timeout flock tar tee readlink python3 systemctl journalctl; do
    command -v "$cmd" >/dev/null || fail "Missing $cmd"
done
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == "$expected" ]] ||
    fail "Build 17 is required."
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail "Another upgrade or diagnostic is running."
runtime="${XDG_RUNTIME_DIR:?No desktop runtime directory}"
[[ -d "$runtime" && -O "$runtime" ]] || fail "Unexpected runtime directory."
intel=$(readlink -e /dev/dri/by-path/pci-0000:00:02.0-render) || fail "Intel PCI render node missing."
[[ -c "$intel" && $(cat "/sys/class/drm/${intel##*/}/device/vendor") == 0x8086 ]] ||
    fail "Intel render node verification failed."
# Manual console selection takes precedence over the render-node environment.
pref="${XDG_CONFIG_HOME:-$HOME/.config}/punktfunk/gpu-settings.json"
if [[ -f "$pref" ]]; then
    python3 - "$pref" <<'PY' || fail "GPU preference is not Auto. Select GPU Auto and Encoder Auto in the host console before testing."
import json, sys
p = json.load(open(sys.argv[1]))
if p.get("mode", "auto") != "auto":
    raise SystemExit(1)
PY
fi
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
amd=$(readlink -e /dev/dri/by-path/pci-0000:03:00.0-render) || fail "AMD PCI render node missing."
[[ -c "$amd" && $(cat "/sys/class/drm/${amd##*/}/device/vendor") == 0x1002 ]] ||
    fail "AMD render node verification failed."
idle || fail "Host must be active and all clients disconnected."
out=$(mktemp -d "$HOME/Downloads/PF05-B17-INTEL-FIRST-$(date +%Y%m%d-%H%M%S)-XXXXXX")
runtime_test=$(mktemp -d "$runtime/pf05-b17-live-XXXXXX")
dropdir="$runtime/systemd/user/$unit.d"
dropin="$dropdir/zzzz-kait2en-pf05-$(basename "$runtime_test").conf"
start=$(date -Is)
modified=0
exec 3>&1 4>&2
exec > >(tee "$out/results.log") 2>&1
tee_pid=$!
cleanup() {
    local status=$? archive="$out.tar.gz" restored=not-needed
    trap - EXIT INT TERM
    set +e
    if (( modified )); then
        echo "===== CAPTURING LIVE LOGS BEFORE RESTORE ====="
        journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise > "$out/host-test.log" 2>&1
        echo "===== RESTORING ORIGINAL HOST ====="
        # A normal finish requires zero sessions; interruption may end the test session.
        rm -f -- "$dropin"
        rm -rf -- "$runtime_test"
        if systemctl --user daemon-reload && systemctl --user restart "$unit" && wait_idle; then
            restored=yes
            # Never print entire process environments.
            pid=$(systemctl --user show -p MainPID --value "$unit")
            tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null |
                grep -E '^PUNKTFUNK_(RENDER_NODE|VAAPI_INTEL_HEVC_DIAG|VAAPI_INTEL_HEVC_PRESET|KAIT2EN_GPU_HEALTH)=' > "$out/restored-test-vars.txt" || true
            if ! cmp -s <(sort "$out/original-test-vars.txt") <(sort "$out/restored-test-vars.txt"); then
                restored=environment-mismatch
                (( status != 0 )) || status=1
                echo "WARNING: Original encoder environment differs after restore; inspect archived variables."
            fi
        else
            restored=no
            (( status != 0 )) || status=1
            echo "WARNING: Original service configuration has been restored on disk, but host readiness could not be confirmed."
        fi
    else
        rm -rf -- "$runtime_test"
    fi
    printf 'RESTORED=%s EXIT=%s\n' "$restored" "$status" | tee "$out/cleanup-status.txt"
    exec 1>&3 2>&4 3>&- 4>&-
    wait "$tee_pid" || { echo "Warning: failed to flush results.log" >&2; (( status != 0 )) || status=1; }
    if tar -C "$(dirname "$out")" -czf "$archive.partial" "$(basename "$out")" && mv "$archive.partial" "$archive"; then
        printf 'Upload: %s\n' "$archive"
    else
        rm -f "$archive.partial"
        echo "Archive creation failed; logs remain in $out" >&2
        (( status != 0 )) || status=1
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
echo "===== BUILD 17 GPU HEALTH TEST: $(date -Is) ====="
uname -r
rpm -q punktfunk
echo "Intel render node: $intel"
echo "AMD render node: $amd"
pid=$(systemctl --user show -p MainPID --value "$unit")
tr '\0' '\n' < "/proc/$pid/environ" |
    grep -E '^PUNKTFUNK_(RENDER_NODE|VAAPI_INTEL_HEVC_DIAG|VAAPI_INTEL_HEVC_PRESET|KAIT2EN_GPU_HEALTH)=' > "$out/original-test-vars.txt" || true

# The host itself checks Intel on startup and probes AMD only if Intel fails.
# Never force AMD during this Intel-first acceptance test.
idle || fail "Disconnect all clients before changing the runtime service."
mkdir -p "$dropdir"
[[ ! -e "$dropin" ]] || fail "Unexpected existing test drop-in."
modified=1
cat > "$runtime_test/encoder.env" <<EOF
PUNKTFUNK_KAIT2EN_GPU_HEALTH=1
EOF
cat > "$dropin" <<EOF
[Service]
EnvironmentFile=$runtime_test/encoder.env
UnsetEnvironment=PUNKTFUNK_RENDER_NODE PUNKTFUNK_VAAPI_INTEL_HEVC_DIAG PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET
EOF
echo "===== AUTO GPU HEALTH STARTUP ====="
systemctl --user daemon-reload
systemctl --user restart "$unit"
wait_idle || fail "Auto test host did not become ready."
pid=$(systemctl --user show -p MainPID --value "$unit")
tr '\0' '\n' < "/proc/$pid/environ" |
    grep -E '^PUNKTFUNK_(RENDER_NODE|VAAPI_INTEL_HEVC_DIAG|VAAPI_INTEL_HEVC_PRESET|KAIT2EN_GPU_HEALTH)=' > "$out/test-vars.txt"
cat "$out/test-vars.txt"
grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/test-vars.txt" ||
    fail "GPU health startup flag was not applied."
journalctl --user -u "$unit" "_PID=$pid" --since "$start" --no-pager -o short-iso-precise > "$out/auto-startup.log"
grep -F 'PF05 GPU health' "$out/auto-startup.log" || true
decision=$(grep -F 'PF05 GPU health decision' "$out/auto-startup.log" | tail -n1 || true)
[[ -n "$decision" ]] || fail "No GPU health decision. Make sure Encoder and GPU are both Auto."
[[ "$decision" != *neither-fully-healthy-preserve-default* ]] ||
    fail "Neither GPU passed all three default profiles; upload the archive."
selected=$(sed -nE 's/.* selected=([^ ]+).*/\1/p' <<< "$decision")
[[ "$selected" == "$intel" || "$selected" == "$amd" ]] ||
    fail "Unexpected selected GPU in health verdict: $selected"
if [[ "$selected" == "$intel" ]]; then
    [[ "$decision" == *intel-preferred-healthy* && "$decision" == *amd_health=None* ]] ||
        fail "Intel was selected but the reason or skipped-AMD check is inconsistent."
    echo "Intel preferred and healthy; AMD encoder probe skipped."
else
    [[ "$decision" == *intel-failed-amd-healthy* ]] ||
        fail "AMD selected without the expected Intel-failure verdict."
    echo "WARNING: Intel failed a health check; AMD fallback selected. Upload the logs."
fi
printf 'AUTO_SELECTED=%s\n' "$selected" | tee "$out/selection.txt"

phase() {
    local label=$1 observation
    echo
    echo "===== $label LIVE TEST ====="
    echo "Select HEVC at 1920x1080 @60, 20 Mbps on your Android client."
    echo "Play or move continuously for 45-60 s. Check controls, image, audio."
    echo "Capture one client stats screenshot during motion."
    echo "Optional: repeat with HEVC SDR10 if convenient; no need to repeat all resolutions."
    echo "Disconnect ALL clients and press Enter to continue."
    read -r
    idle || {
        echo "A client is still connected. Disconnect and press Enter."
        read -r
        idle || fail "Client still connected; ending test and restoring host."
    }
    echo "Describe any visual issues (or Enter to skip)."
    read -r observation
    printf '%s\n' "$observation" > "$out/$label-observation.txt"
}
phase AUTO
echo "===== GPU HEALTH LIVE TEST COMPLETE ====="
echo "The complete host journal and decision will be archived and original configuration restored."
