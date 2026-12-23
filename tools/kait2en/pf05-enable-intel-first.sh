#!/usr/bin/env bash
# Persist the Build 17 Intel-first Auto policy without pinning a GPU.
set -Eeuo pipefail
umask 077
unit=punktfunk-host.service
mode="${1:---enable}"
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $# -le 1 && ( "$mode" == --enable || "$mode" == --disable ) ]] || fail "Usage: $0 [--enable|--disable]"
[[ $EUID != 0 ]] || fail "Run as your desktop user."
for c in rpm punktfunk-host timeout flock tar python3 systemctl journalctl; do command -v "$c" >/dev/null || fail "Missing $c"; done
if [[ $mode == --enable ]]; then
    [[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.17.g4ab2fb5.fc45 ]] || fail "This activation helper is validated for Build 17 only."
fi
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail "Another upgrade or diagnostic is running."
out=$(mktemp -d "$HOME/Downloads/PF05-INTEL-FIRST-PERSIST-$(date +%Y%m%d-%H%M%S)-XXXXXX")
dropdir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$unit.d"
drop="$dropdir/92-kait2en-pf05-intel-first.conf"
printf '[Service]\nEnvironment=PUNKTFUNK_KAIT2EN_GPU_HEALTH=1\n' > "$out/expected.conf"
start=$(date -Is)
changed=0
idle() {
    systemctl --user is-active --quiet "$unit" &&
    timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
}
wait_idle() { for ((i=0;i<60;i++)); do if idle; then return 0; fi; sleep 1; done; return 1; }
read_vars() {
    local pid
    pid=$(systemctl --user show -p MainPID --value "$unit")
    tr '\0' '\n' < "/proc/$pid/environ" | grep -E '^PUNKTFUNK_(RENDER_NODE|VAAPI_INTEL_HEVC_DIAG|VAAPI_INTEL_HEVC_PRESET|KAIT2EN_GPU_HEALTH)=' || true
}
exec 3>&1 4>&2
exec > >(tee "$out/results.log") 2>&1
tee_pid=$!
finish() {
    local rc=$? restored=not-needed
    trap - EXIT INT TERM
    set +e
    journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise > "$out/host.log" 2>&1
    if ((rc != 0 && changed)); then
        echo "Activation/removal failed; restoring original owned drop-in."
        if [[ "$mode" == --enable ]]; then rm -f -- "$drop"; else cp -- "$out/expected.conf" "$drop"; fi
        if systemctl --user daemon-reload && systemctl --user restart "$unit" && wait_idle; then restored=yes; else restored=not-confirmed; fi
        journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise > "$out/host-after-restore.log" 2>&1
    fi
    printf 'MODE=%s RESTORED=%s EXIT=%s\n' "$mode" "$restored" "$rc"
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
echo "===== Intel-first persistent policy $(date -Is) ====="
rpm -q punktfunk
idle || fail "Host must be ready and all clients disconnected."
read_vars > "$out/before-vars.txt"
if [[ -e "$drop" || -L "$drop" ]]; then
    [[ -f "$drop" && ! -L "$drop" ]] && cmp -s "$drop" "$out/expected.conf" || fail "Existing drop-in differs; will not overwrite it."
fi
if [[ "$mode" == --enable ]]; then
    pref="${XDG_CONFIG_HOME:-$HOME/.config}/punktfunk/gpu-settings.json"
    if [[ -f "$pref" ]]; then
        python3 - "$pref" <<'PY' || fail "Select GPU and Encoder Auto before enabling."
import json, sys
raise SystemExit(json.load(open(sys.argv[1])).get("mode", "auto") != "auto")
PY
    fi
    if grep -Eq '^PUNKTFUNK_(RENDER_NODE|VAAPI_INTEL_HEVC_DIAG|VAAPI_INTEL_HEVC_PRESET)=' "$out/before-vars.txt"; then
        fail "Existing GPU/diagnostic override; remove it explicitly before using Auto."
    fi
    mkdir -p "$dropdir"
    if [[ ! -e "$drop" ]]; then
        # noclobber ensures no unrelated existing file is replaced.
        (set -o noclobber; cat "$out/expected.conf" > "$drop")
        changed=1
    fi
else
    [[ -e "$drop" ]] || { echo "Owned policy already absent."; exit 0; }
    rm -- "$drop"
    changed=1
fi
systemctl --user daemon-reload
systemctl --user restart "$unit"
wait_idle || fail "Host did not become ready."
read_vars > "$out/after-vars.txt"
if [[ "$mode" == --enable ]]; then
    grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/after-vars.txt" || fail "Policy flag not applied."
    pid=$(systemctl --user show -p MainPID --value "$unit")
    journalctl --user -u "$unit" "_PID=$pid" --since "$start" --no-pager > "$out/startup.log"
    decision=$(grep -F 'PF05 GPU health decision' "$out/startup.log" | tail -n1 || true)
    echo "$decision"
    selected=$(sed -nE 's/.* selected=([^ ]+).*/\1/p' <<< "$decision")
    intel=$(readlink -e /dev/dri/by-path/pci-0000:00:02.0-render) || fail "Intel node missing."
    if [[ "$selected" == "$intel" && "$decision" == *intel-preferred-healthy* && "$decision" == *amd_health=None* ]]; then
        echo "PERSISTED=yes Intel healthy; AMD not probed."
    elif [[ "$decision" == *intel-failed-amd-healthy* && -c "$selected" && $(cat "/sys/class/drm/${selected##*/}/device/vendor") == 0x1002 ]]; then
        echo "PERSISTED=yes WARNING: Intel unhealthy; AMD fallback selected."
    else fail "No confirmed healthy Auto decision; check GPU and Encoder Auto."; fi
else
    if grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/after-vars.txt"; then fail "Another configuration still enables the policy."; fi
    echo "PERSISTED=no owned policy removed."
fi
