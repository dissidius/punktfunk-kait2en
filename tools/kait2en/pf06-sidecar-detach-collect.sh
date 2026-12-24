#!/usr/bin/env bash
# Read-only evidence collection. Run before rebooting or repeating a failed probe.
set -Eeuo pipefail
umask 077
usage() { printf 'Usage: %s "YYYY-MM-DD HH:MM:SS +HHMM"\n' "$0" >&2; exit 1; }
[[ $# == 1 && $EUID != 0 ]] || usage
event=$(date -d "$1" +%s 2>/dev/null) || usage
[[ $event =~ ^[0-9]+$ ]] && (( event >= 86400 )) || usage
for cmd in journalctl date tar timeout grep sed stat readlink find; do
    command -v "$cmd" >/dev/null || { echo "Missing $cmd" >&2; exit 1; }
done
from=$(date -d "@$((event-60))" '+%Y-%m-%d %H:%M:%S %z')
until=$(date -d "@$((event+60))" '+%Y-%m-%d %H:%M:%S %z')
history=$(date -d "@$((event-86400))" '+%Y-%m-%d %H:%M:%S %z')
mkdir -p "$HOME/Downloads"
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-DETACH-$(date +%Y%m%d-%H%M%S)-XXXXXX")
finish() {
    local rc=$?
    trap - EXIT
    if tar -C "$(dirname "$out")" -czf "$out.tar.gz.partial" "$(basename "$out")" &&
       mv "$out.tar.gz.partial" "$out.tar.gz"; then
        printf 'Upload: %s.tar.gz\n' "$out"
    else
        printf 'Archive failed. Files remain in %s\n' "$out" >&2
        rc=1
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
{
    printf 'Collected: %s\nEvent: %s\nWindow: %s through %s\n' "$(date -Is)" "$1" "$from" "$until"
    uname -r
    rpm -q punktfunk kernel-core 2>/dev/null || true
    printf 'Uptime: '; cat /proc/uptime
    printf 'Boot ID: '; cat /proc/sys/kernel/random/boot_id
    printf 'Driver modules:\n'
    grep -Ei '^(apple_t2|t2_sidecar|vhci_hcd|usbcore|v4l2_mem2mem|videodev)' /proc/modules || true
    for m in /sys/module/t2_sidecar /sys/module/apple_t2_bridge /sys/module/apple_t2_vhci_hcd; do
        [[ -d $m ]] || continue
        printf '\n%s\n' "$m"
        for a in srcversion version refcnt initstate taint; do
            if [[ -r $m/$a ]]; then printf '%s=' "$a"; cat "$m/$a"; fi
        done
        if [[ -d $m/parameters ]]; then
            # List only parameter names, not arbitrary values.
            printf 'parameters: '; ls "$m/parameters" | tr '\n' ' '; echo
        fi
    done
    printf '\nInstalled module:\n'
    modinfo t2_sidecar 2>/dev/null || true
    printf '\nHost sessions:\n'
    timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -E "^sessions[[:space:]]+[0-9]+[[:space:]]*$" || true
} > "$out/state.txt" 2>&1
# Do not use -k here: match kernel messages across retained boots as well.
# Keep the whole short window, including USB core, VHCI and power messages.
if timeout 30 journalctl --no-pager -o short-precise --since "$from" --until "$until" _TRANSPORT=kernel \
       2> "$out/kernel-window.err" | sed -E 's/(SerialNumber: ).*/\1[redacted]/' > "$out/kernel-window.log"; then
    if grep -Eq 'SideCar AVE encoder detached|not taken by the T2' "$out/kernel-window.log"; then
        echo "Captured kernel messages at the Sidecar failure."
    else
        echo "WARNING: Event not found in available journal. Check timestamps or journal access."
    fi
else
    echo "WARNING: Kernel journal query failed; see kernel-window.err."
fi
# Only transport-related historical messages, bounded to the preceding day.
timeout 45 journalctl --no-pager -o short-precise --since "$history" --until "$until" _TRANSPORT=kernel \
    2> "$out/kernel-history.err" | grep -Ei 't2.sidecar|SideCar AVE|apple[_-]t2[_-](vhci|bridge)|vhci.*(disconnect|error|reset|suspend|resume)|usb 9-11[: ]|USB disconnect|PM: (suspend|resume)' \
    | sed -E 's/(SerialNumber: ).*/\1[redacted]/' > "$out/kernel-history.log" || true
{
    printf 'Video device inventory:\n'
    for v in /sys/class/video4linux/video*; do
        [[ -r $v/name ]] || continue
        printf '%s name=%s sysfs=%s driver=%s\n' "${v##*/}" "$(cat "$v/name")" "$(readlink -f "$v")" "$(readlink "$v/device/driver" || true)"
    done
    printf '\nUSB topology:\n'
    if command -v lsusb >/dev/null; then timeout 5 lsusb -t || true; fi
    printf '\nCurrent Sidecar USB device and interfaces:\n'
    for u in /sys/bus/usb/devices/*; do
        [[ -r $u/idVendor && -r $u/idProduct ]] || continue
        [[ $(cat "$u/idVendor") == 05ac && $(cat "$u/idProduct") == 9312 ]] || continue
        for node in "$u" "$u":*; do
            [[ -d $node ]] || continue
            printf '\n%s path=%s driver=%s\n' "${node##*/}" "$(readlink -f "$node")" "$(readlink "$node/driver" || true)"
            for a in busnum devnum devpath speed authorized bConfigurationValue bInterfaceNumber \
                power/control power/runtime_status power/runtime_active_time power/runtime_suspended_time power/autosuspend_delay_ms power/wakeup; do
                if [[ -r $node/$a ]]; then printf '%s=' "$a"; cat "$node/$a" || true; fi
            done
        done
    done
} > "$out/usb-state.txt" 2>&1
printf 'Read-only collection complete. No module, power, USB or host settings changed.\n'
