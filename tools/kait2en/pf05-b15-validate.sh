#!/usr/bin/env bash
# PF-05 Build 15: default native encode matrix and Intel HEVC live-stream validation.
# The only service change is an owned runtime drop-in, removed on exit.
set -Eeuo pipefail
umask 077
expected=0.49.0-1.kait2en.15.g362e8d1.fc45
unit=punktfunk-host.service
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID != 0 && -t 0 ]] || fail "Run from a terminal as your desktop user."
for cmd in rpm punktfunk-host timeout flock tar tee readlink python3 systemctl journalctl; do
    command -v "$cmd" >/dev/null || fail "Missing $cmd"
done
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == "$expected" ]] ||
    fail "Build 15 is required."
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
    python3 - "$pref" <<'PY' || fail "GPU preference is not Auto/Intel. Select Auto in the host console; restore your preference after this test."
import json, sys
p = json.load(open(sys.argv[1]))
gpu = p.get("gpu") or {}
if p.get("mode", "auto") == "manual" and gpu.get("vendor_id") != 0x8086:
    raise SystemExit(1)
PY
fi
idle() {
    systemctl --user is-active --quiet "$unit" &&
        timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
}
wait_idle() {
    for ((i=0;i<30;i++)); do
        if idle; then return 0; fi
        sleep 1
    done
    return 1
}
amd=$(readlink -e /dev/dri/by-path/pci-0000:03:00.0-render) || fail "AMD PCI render node missing."
[[ -c "$amd" && $(cat "/sys/class/drm/${amd##*/}/device/vendor") == 0x1002 ]] ||
    fail "AMD render node verification failed."
idle || fail "Host must be active and all clients disconnected."
out=$(mktemp -d "$HOME/Downloads/PF05-B15-INTEL-LIVE-$(date +%Y%m%d-%H%M%S)-XXXXXX")
runtime_test=$(mktemp -d "$runtime/pf05-b15-live-XXXXXX")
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
                grep -E '^PUNKTFUNK_(RENDER_NODE|VAAPI_INTEL_HEVC_DIAG|VAAPI_INTEL_HEVC_PRESET)=' > "$out/restored-test-vars.txt" || true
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
echo "===== BUILD 15 INTEL LIVE TEST: $(date -Is) ====="
uname -r
rpm -q punktfunk
echo "Intel render node: $intel"
echo "AMD render node: $amd"
pid=$(systemctl --user show -p MainPID --value "$unit")
tr '\0' '\n' < "/proc/$pid/environ" |
    grep -E '^PUNKTFUNK_(RENDER_NODE|VAAPI_INTEL_HEVC_DIAG|VAAPI_INTEL_HEVC_PRESET)=' > "$out/original-test-vars.txt" || true

# Check both GPUs and all three native codec profiles with no diagnostic/preset
# overrides. Retain all six logs even if one fails; do not start live testing
# unless each produces 60 AUs and the Intel HEVC default geometry is confirmed.
matrix_ok=1
for gpu in amd intel; do
    node=$amd
    [[ "$gpu" != intel ]] || node=$intel
    for codec in h264 hevc hevc10; do
        idle || fail "A client connected during the encoder selftests."
        label="$gpu-$codec-default"
        echo "===== $label ====="
        rc=0
        timeout --kill-after=3s 20s env -u PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET \
            -u PUNKTFUNK_VAAPI_INTEL_HEVC_DIAG \
            punktfunk-host vaapi-selftest "$node" "$codec" > "$out/$label.log" 2>&1 || rc=$?
        cat "$out/$label.log"
        if (( rc == 0 )) && grep -Eq "^PF05: PASS profile=${codec} frames=60( |$)" "$out/$label.log" &&
            { [[ "$gpu" != intel || "$codec" == h264 ]] ||
                grep -Fq 'Intel full HEVC coded geometry policy exact_size=false guessed_capabilities=true' "$out/$label.log"; }; then
            printf '%s PASS (exit=%s)\n' "$label" "$rc" | tee -a "$out/summary.txt"
        else
            printf '%s FAIL/UNCONFIRMED (exit=%s)\n' "$label" "$rc" | tee -a "$out/summary.txt"
            matrix_ok=0
        fi
    done
done
cat "$out/summary.txt"
(( matrix_ok )) || fail "Default GPU/codec matrix did not pass; upload archive before live testing."
echo "===== TEMPORARY INTEL LIVE CONFIG (automatic preset, no diagnostic override) ====="
idle || fail "Disconnect all clients before changing the runtime service."
mkdir -p "$dropdir"
[[ ! -e "$dropin" ]] || fail "Unexpected existing test drop-in."
cat > "$runtime_test/encoder.env" <<EOF
PUNKTFUNK_RENDER_NODE=/dev/dri/by-path/pci-0000:00:02.0-render
EOF
# EnvironmentFile entries are applied in order; verify the actual process
# values after restart, rather than assuming this overrides other settings.
modified=1
cat > "$dropin" <<EOF
[Service]
EnvironmentFile=$runtime_test/encoder.env
UnsetEnvironment=PUNKTFUNK_VAAPI_INTEL_HEVC_DIAG PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET
EOF
systemctl --user daemon-reload
systemctl --user restart "$unit"
wait_idle || fail "Test host did not become ready."
pid=$(systemctl --user show -p MainPID --value "$unit")
tr '\0' '\n' < "/proc/$pid/environ" |
    grep -E '^PUNKTFUNK_(RENDER_NODE|VAAPI_INTEL_HEVC_DIAG|VAAPI_INTEL_HEVC_PRESET)=' > "$out/test-vars.txt"
cat "$out/test-vars.txt"
grep -qx 'PUNKTFUNK_RENDER_NODE=/dev/dri/by-path/pci-0000:00:02.0-render' "$out/test-vars.txt" &&
    ! grep -Eq '^PUNKTFUNK_VAAPI_INTEL_HEVC_(DIAG|PRESET)=' "$out/test-vars.txt" ||
    fail "Runtime test variables were not applied."
echo
echo "===== LIVE TEST: keep this terminal open ====="
echo "Use your Android client and select HEVC, not Auto/H.264/PyroWave."
echo "Test each resolution separately; move windows/play continuously for 30-60 s."
echo "1. 1920x1080 @ 60, 20 Mbps; check image/edges, controls, audio, headless recovery."
echo "2. 1600x900 @ 60, 20 Mbps; check image particularly at the bottom edge."
echo "3. 2560x1440 @ 60, 20 Mbps; check image and responsiveness."
echo "Optional: HEVC Main10 only if your client exposes this setting."
echo "If possible, capture one screenshot during continuous gameplay/motion at 1080p."
echo "Disconnect ALL clients when finished, then press Enter here."
read -r
idle || {
    echo "A streaming client is still connected. Disconnect every client and press Enter."
    read -r
    idle || fail "Active client remains; ending test and restoring host."
}
echo "Briefly describe the visual results/errors (or press Enter to skip):"
read -r observation
printf '%s\n' "$observation" > "$out/user-observation.txt"
echo "===== LIVE TEST COMPLETE ====="
echo "The host journal will be archived for verification of actual GPU, default policy and teardown."
