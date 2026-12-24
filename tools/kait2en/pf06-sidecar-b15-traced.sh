#!/usr/bin/env bash
# One monitored B15 retry. Only selected dynamic-debug print flags are temporary.
set -Eeuo pipefail
umask 077
[[ $# == 0 && $EUID != 0 ]] || { echo "Run as your desktop user, without arguments." >&2; exit 1; }
for c in sudo journalctl awk stat curl sha256sum tar tee timeout flock; do
    command -v "$c" >/dev/null || { echo "Missing $c" >&2; exit 1; }
done
mkdir -p "$HOME/Downloads" "$HOME/.local/state/punktfunk-kait2en"
exec 8>"$HOME/.local/state/punktfunk-kait2en/sidecar-trace.lock"
flock -n 8 || { echo "Another Sidecar trace is running." >&2; exit 1; }
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B15-TRACED-$(date +%Y%m%d-%H%M%S)-XXXXXX")
work=$(mktemp -d "$HOME/Downloads/.pf06-b15-traced-XXXXXXXX")
start=$(date '+%Y-%m-%d %H:%M:%S.%6N')
ctl=
declare -a changed=()
# Read only the VHCI callsites whose format strings relate to port status/power.
select_sites() {
    sudo cat "$ctl" | awk '
      $1 ~ /(^|\/)apple-t2-vhci\.c:[0-9]+$/ &&
      $2 ~ /^\[apple_t2_vhci_hcd\]/ &&
      /port state change event:|hub SetPortFeature (RESET|SUSPEND)|hub ClearPortFeature SUSPEND|hub reporting port=/ {print}
    '
}
snapshot_sites() {
    local dest=$1
    select_sites > "$dest"
    [[ -s $dest ]]
}
write_flag() {
    local site=$1 op=$2 file=${1%:*} line=${1##*:}
    [[ $file =~ ^[A-Za-z0-9_./+-]+$ && $line =~ ^[0-9]+$ ]] || return 1
    printf 'module apple_t2_vhci_hcd file %s line %s %s\n' "$file" "$line" "$op" |
        sudo tee "$ctl" >/dev/null
}
finish() {
    local rc=$? cleanup_ok=1 site archive
    trap - EXIT
    trap '' INT TERM HUP
    set +e
    # Restore only p on sites we changed; preserve flags that were already enabled.
    if (( ${#changed[@]} )); then
        for site in "${changed[@]}"; do write_flag "$site" -p || cleanup_ok=0; done
        snapshot_sites "$out/dyndbg-after.txt" || cleanup_ok=0
        # Verify the complete selected flags against their original values.
        awk '{print $1,$3}' "$out/dyndbg-before.txt" > "$out/.flags-before"
        awk '{print $1,$3}' "$out/dyndbg-after.txt" > "$out/.flags-after"
        cmp -s "$out/.flags-before" "$out/.flags-after" || cleanup_ok=0
        rm -f "$out/.flags-before" "$out/.flags-after"
    fi
    printf 'TRACE_RESTORED=%s\n' "$([[ $cleanup_ok == 1 ]] && echo yes || echo no)" | tee "$out/trace-restore.txt"
    (( cleanup_ok )) || rc=1
    # Do not filter down to t2-sidecar: the USB-core and firmware port events matter.
    timeout 30 journalctl -k --since "$start" --no-pager -o short-precise 2>"$out/kernel.err" |
        sed -E 's/(SerialNumber: ).*/\1[redacted]/' > "$out/kernel-full.log" || true
    grep -Ei 'port state change event|hub (SetPortFeature|ClearPortFeature|reporting port)|apple[_-]t2|t2.sidecar|USB disconnect|new high-speed USB device' "$out/kernel-full.log" > "$out/kernel-transport.log" || true
    if [[ -f $out/b15-console.log ]]; then
        archive=$(sed -n 's/^Upload: //p' "$out/b15-console.log" | tail -1)
        if [[ $archive == "$HOME"/Downloads/PF06-SIDECAR-B15-TRANSPORT-*.tar.gz && -f $archive && ! -L $archive ]]; then
            cp -- "$archive" "$out/" || rc=1
        else
            echo "B15 archive missing; inspect b15-console.log." >&2
            rc=1
        fi
    fi
    rm -rf -- "$work"
    if tar -C "$(dirname "$out")" -czf "$out.tar.gz.partial" "$(basename "$out")" &&
       mv "$out.tar.gz.partial" "$out.tar.gz"; then
        printf 'Upload: %s.tar.gz\n' "$out"
    else
        echo "Archive failed; files remain in $out" >&2
        rc=1
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
fail() { echo "ERROR: $*" >&2; exit 1; }
idle() {
    systemctl --user is-active --quiet punktfunk-host.service &&
        timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
}
stock_identity() {
    [[ $(cat /sys/module/t2_sidecar/srcversion 2>/dev/null) == 126C975CE87957D83360B91 &&
       $(cat /sys/module/t2_sidecar/refcnt 2>/dev/null) == 0 ]] || return 1
    local d vendor product found=0
    for d in /sys/bus/usb/devices/*; do
        [[ -r $d/idVendor && -r $d/idProduct ]] || continue
        vendor=$(cat "$d/idVendor"); product=$(cat "$d/idProduct")
        [[ $vendor == 05ac && $product == 9312 ]] || continue
        printf '%s devnum=%s port=%s power=%s\n' "$(readlink -f "$d")" "$(cat "$d/devnum")" "$(cat "$d/devpath")" "$(cat "$d/power/control")"
        found=$((found+1))
    done
    [[ $found == 1 ]]
}
idle || fail "Disconnect all clients and leave Punktfunk running."
before=$(stock_identity) || fail "Expected idle restored stock Sidecar and exactly one USB device."
printf '%s\n' "$before" | tee "$out/usb-before.txt"
sleep 10
idle || fail "Host no longer idle."
[[ $(stock_identity) == "$before" ]] || fail "Sidecar changed during idle observation."
src=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/07d2309f3d6df99989aa2f6833e6e9d1d69125a5/tools/kait2en/pf06-sidecar-b15.sh
curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 --retry 2 -fsSL "$src" -o "$work/b15.sh"
expected=95a8f83a6cd2b7876b39317c391b50507fb872b0c22f88cc830b97a513855dba
actual=$(sha256sum < "$work/b15.sh")
[[ ${actual%% *} == "$expected" ]] || fail "B15 launcher checksum differs."
sudo -v
for candidate in /proc/dynamic_debug/control /sys/kernel/debug/dynamic_debug/control; do
    if sudo test -r "$candidate" && sudo test -w "$candidate"; then ctl=$candidate; break; fi
done
[[ -n $ctl ]] || fail "Dynamic debug control unavailable; no retry performed."
snapshot_sites "$out/dyndbg-before.txt" || fail "No matching VHCI debug callsites; no retry performed."
grep -q 'port state change event:' "$out/dyndbg-before.txt" || fail "Firmware event callsite missing; no retry performed."
while read -r site function flags rest; do
    [[ $flags =~ ^=([_a-zA-Z]+)$ ]] || fail "Unrecognized dynamic-debug flags at $site"
    if [[ $flags != *p* ]]; then
        # Record before writing so cleanup covers an interrupted write.
        changed+=("$site")
        write_flag "$site" +p || fail "Could not enable $site"
    fi
done < "$out/dyndbg-before.txt"
snapshot_sites "$out/dyndbg-enabled.txt" || fail "Debug readback unavailable."
awk '$3 !~ /p/ {bad=1} END {exit bad}' "$out/dyndbg-enabled.txt" || fail "Debug flag readback differs."
[[ $(stock_identity) == "$before" ]] && idle || fail "Device or host state changed."
echo "Starting one B15 matrix with VHCI port-event tracing; no automatic retry."
echo "Keep terminal open until both RESTORED=yes and TRACE_RESTORED=yes."
set +e
bash "$work/b15.sh" --temporary-module 2>&1 | tee "$out/b15-console.log"
statuses=("${PIPESTATUS[@]}")
set -e
[[ ${statuses[1]} == 0 ]] || fail "Could not record console."
printf 'B15_EXIT=%s\n' "${statuses[0]}" | tee "$out/b15-exit.txt"
stock_identity > "$out/usb-after.txt" || echo "WARNING: stock device not idle or available; see B15 restoration."
exit "${statuses[0]}"
