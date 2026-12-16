#!/usr/bin/env bash
# PF-02C: bounded pre-blank experiment on the working build 7.
# No RPM, settings, hooks, kernel or driver changes.
set -Eeuo pipefail
umask 077
[[ $EUID != 0 ]] || { echo 'Run as your desktop user, not root.' >&2; exit 1; }
dest=org.gnome.Mutter.DisplayConfig
obj=/org/gnome/Mutter/DisplayConfig
state="$HOME/.local/state/punktfunk-kait2en"
mkdir -p "$state"
log="$state/pf02c-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee "$log") 2>&1
fail() { echo "ERROR: $*" >&2; exit 1; }
power() { busctl --user --timeout=3s set-property "$dest" "$obj" "$dest" PowerSaveMode i "$1"; }
mode() { busctl --user --timeout=1s get-property "$dest" "$obj" "$dest" PowerSaveMode; }
sessions() { timeout 3s punktfunk-host ctl sessions; }
count() { sessions | awk '$1=="sessions"{print $2}'; }
snapshot() {
    local f d driver enabled dpms
    printf '%s power=%s' "$(date +%T.%3N)" "$(mode 2>/dev/null || echo unknown)"
    for f in /sys/class/drm/card*-*/status; do
        [[ $(cat "$f") == connected ]] || continue
        d="${f%/status}"
        enabled=$(cat "$d/enabled" 2>/dev/null || echo unknown)
        dpms=$(cat "$d/dpms" 2>/dev/null || echo unknown)
        printf ' %s=%s/%s' "${d##*/}" "$enabled" "$dpms"
    done
    printf '\n'
}
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.7.gf62e846.fc45 ]] ||
    fail 'This experiment requires the tested build 7.'
[[ $(count) == 2 ]] || fail 'Connect exactly two Only screen clients first.'
[[ $(mode) == 'i 0' ]] || fail 'Global power must start on.'
n=0
for f in /sys/class/drm/card*-*/status; do
    [[ $(cat "$f") == connected ]] || continue
    d="${f%/status}"
    card="${d##*/}"
    card="${card%%-*}"
    driver=$(basename "$(readlink -f "/sys/class/drm/$card/device/driver")")
    case "$driver" in
        t2bdrm) continue ;;
        i915|amdgpu) ;;
        *) fail "Unexpected connected DRM driver: $driver" ;;
    esac
    [[ $(cat "$d/enabled") == disabled && $(cat "$d/dpms") == Off ]] ||
        fail "Physical display is not off: $d"
    n=$((n+1))
done
(( n > 0 )) || fail 'No known physical displays to test.'
echo '===== BEFORE ====='
rpm -q punktfunk
sessions
gdctl show
snapshot
echo
echo 'Disconnect ONE phone when the script says DISCONNECT NOW.'
echo 'Do not touch the surviving phone or local keyboard/mouse during the 12-second window.'
echo 'Watch the physical monitors and surviving stream. Power will restore automatically.'
echo 'Beginning in 3 seconds...'
sleep 3
[[ $(count) == 2 && $(mode) == 'i 0' ]] || fail 'Session or power state changed.'
since=$(date '+%Y-%m-%d %H:%M:%S')
unit="punktfunk-pf02c-recovery-$(date +%s)"
# A separate user-systemd timer restores power even if this shell exits unexpectedly.
systemd-run --user --unit="$unit" --on-active=22s --collect \
    /usr/bin/busctl --user --timeout=5s set-property "$dest" "$obj" "$dest" PowerSaveMode i 0
restore() {
    if power 0; then
        systemctl --user stop "$unit.timer" || true
    else
        echo 'Immediate restoration failed; independent recovery timer remains armed.' >&2
    fi
}
trap restore EXIT
trap 'exit 130' INT TERM HUP
power 3
echo '===== DISCONNECT NOW: ONE PHONE ONLY ====='
start=$SECONDS
while (( SECONDS-start < 12 )); do
    snapshot
    sleep 0.25
done
echo '===== RESTORE GLOBAL POWER ====='
power 0
systemctl --user stop "$unit.timer" || true
trap - EXIT
sleep 2
snapshot
echo '===== SURVIVOR ====='
sessions
gdctl show
echo '===== HOST LOG ====='
journalctl --user -u punktfunk-host --since "$since" --no-pager |
    grep -Ei 'headless|exclusive|screen role|topology|regions=|torn down|session complete|encode stall|virtual stream complete' || true
echo "Log: $log"
echo 'Check the surviving phone now. Disconnect it normally and verify all physical displays restore.'
