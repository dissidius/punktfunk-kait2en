#!/usr/bin/env bash
# Temporary live Sidecar opt-in. Never change the persistent encoder/GPU policy.
set -Eeuo pipefail
umask 077
unit=punktfunk-host.service
state="$HOME/.local/state/punktfunk-kait2en"
dropdir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$unit.d"
drop="$dropdir/93-kait2en-pf06-sidecar-test.conf"
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail 'Run as your desktop user, not root.'
for c in rpm punktfunk-host timeout flock tar systemctl journalctl; do command -v "$c" >/dev/null || fail "Missing $c"; done
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail 'Another update or diagnostic is running.'
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B6-LIVE-$(date +%Y%m%d-%H%M%S)-XXXXXX")
start=$(date -Is)
changed=0
printf '[Service]\nEnvironment=PUNKTFUNK_KAIT2EN_SIDECAR=1\nEnvironment=PUNKTFUNK_PERF=1\n' > "$out/expected.conf"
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
    tr '\0' '\n' <"/proc/$pid/environ" | grep -E '^PUNKTFUNK_(KAIT2EN_SIDECAR|KAIT2EN_GPU_HEALTH|MUTTER_HEADLESS_POWER_CYCLE|RENDER_NODE|ENCODER|PERF)=' || true
}
finish() {
    local rc=$? restored=not-needed
    trap - EXIT INT TERM
    set +e
    journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise >"$out/live-host.log" 2>&1
    journalctl -k --since "$start" --no-pager >"$out/kernel.log" 2>&1
    grep -Ei 'sidecar|apple.t2|video.*(error|drop)|vhci' "$out/kernel.log" >"$out/kernel-sidecar.log" || true
    if (( changed )); then
        echo '===== RESTORING ORIGINAL INTEL-FIRST HOST ====='
        if [[ ! -L "$drop" ]] && cmp -s "$drop" "$out/expected.conf"; then
            rm -- "$drop"
            if systemctl --user daemon-reload && systemctl --user restart "$unit" && wait_idle; then
                read_vars >"$out/restored-vars.txt"
                if grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/restored-vars.txt" &&
                    ! grep -q '^PUNKTFUNK_KAIT2EN_SIDECAR=' "$out/restored-vars.txt"; then
                    restored=yes
                else restored=no; rc=1; fi
            else restored=no; rc=1; fi
        else
            echo "ERROR: Test drop-in was modified externally; not removing $drop" >&2
            restored=no; rc=1
        fi
    fi
    journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise >"$out/all-host.log" 2>&1
    grep -E 'PF06 Sidecar|PF05 GPU health decision|encoder session|stage perf|capture diag|encoding stats' "$out/live-host.log" >"$out/encoder-summary.log" || true
    cat "$out/encoder-summary.log" | grep -E 'PF06 Sidecar|PF05 GPU health decision' || true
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
    echo "===== PF06 B6 LIVE: $start ====="
    uname -r
    rpm -q punktfunk
} | tee "$out/results.log"
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.19.gee6791d.fc45 ]] || fail 'This test requires Build 19.'
[[ ! -e "$drop" && ! -L "$drop" ]] || fail "Existing test drop-in: $drop"
idle || fail 'Disconnect all clients and ensure the host management API is ready.'
read_vars | tee "$out/before-vars.txt"
grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/before-vars.txt" || fail 'Expected persistent Intel-first policy is not active.'
! grep -q '^PUNKTFUNK_KAIT2EN_SIDECAR=' "$out/before-vars.txt" || fail 'Sidecar is already explicitly configured.'
pref=$(sed -n 's/^PUNKTFUNK_ENCODER=//p' "$out/before-vars.txt")
[[ -z "$pref" || "$pref" == auto ]] || fail "Set host Encoder to Auto first (currently $pref)."
for dev in /sys/class/video4linux/video*; do
    [[ -r "$dev/name" ]] || continue
    printf '%s name=%s\n' "/dev/${dev##*/}" "$(cat "$dev/name")"
done | tee "$out/video-nodes.txt"
grep -Eq 'name=(t2-sidecar|Apple T2 Sidecar Encoder)$' "$out/video-nodes.txt" || fail 'Sidecar device not present.'
mkdir -p "$dropdir"
# Noclobber is important: this script owns only its new, temporary file.
( set -C; cat "$out/expected.conf" >"$drop" )
changed=1
systemctl --user daemon-reload
systemctl --user restart "$unit"
wait_idle || fail 'Host did not become ready with the temporary opt-in.'
read_vars | tee "$out/live-vars.txt"
grep -qx 'PUNKTFUNK_KAIT2EN_SIDECAR=1' "$out/live-vars.txt" || fail 'The temporary flag is not active.'
grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/live-vars.txt" || fail 'Intel-first startup policy is not active.'
cat <<'GUIDE'
===== LIVE TEST: keep this terminal open =====
Use one Android client at a time. Disable HDR, 10-bit SDR and 4:4:4.
Use fixed/manual bitrate, not Auto bitrate, and select the codec explicitly.

1. H.264, 1920x1080 @ 60, 30 Mbps: move windows/game for 30-60 s.
2. HEVC, 1920x1080 @ 60, 30 Mbps: repeat.
   Confirm image/color, controls, audio, FPS and host/decoder latency.
   Disconnect between tests; check headless recovery and reconnect.
3. Optional HEVC/H.264 1280x720 @ 60, 15 Mbps.
   (Wire bitrate includes overhead; the hardware floor is 20/10 Mbps.)

Note: higher modes/unsupported settings can fall back to the selected VAAPI
encoder. The archive will identify what actually opened. Disconnect ALL
clients when finished. Press Enter after disconnecting.
GUIDE
while :; do
    read -r -p 'All clients disconnected? Press Enter: ' _
    if idle; then break; fi
    echo 'A session is active or the host API is not ready; retry after disconnecting.'
done
read -r -p 'Visual/performance notes or Enter to skip: ' notes
printf '%s\n' "$notes" > "$out/notes.txt"
journalctl --user -u "$unit" --since "$start" --no-pager >"$out/live-check.log"
grep -Ei 'PF06 Sidecar live encoder opened.*codec="?H264|codec="?H264.*PF06 Sidecar live encoder opened' "$out/live-check.log" >/dev/null ||
    fail 'No H.264 Sidecar live open found; upload archive for diagnosis.'
grep -Ei 'PF06 Sidecar live encoder opened.*codec="?H265|codec="?H265.*PF06 Sidecar live encoder opened' "$out/live-check.log" >/dev/null ||
    fail 'No HEVC Sidecar live open found; upload archive for diagnosis.'
echo 'Both live Sidecar opens found; quality, frame cadence and recovery need log review.' | tee -a "$out/results.log"
