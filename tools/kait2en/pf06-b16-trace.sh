#!/usr/bin/env bash
# The transport harness owns the exit trap and the single archive.
b16_active=0
b16_ctl=
b16_before=
b16_start=
# Cleanup also runs after the matrix function returns.
declare -ga b16_changed=()

b16_usb_identity() {
    local d found=0 path num port power
    for d in /sys/bus/usb/devices/*; do
        [[ -r $d/idVendor && -r $d/idProduct ]] || continue
        [[ $(cat "$d/idVendor") == 05ac && $(cat "$d/idProduct") == 9312 ]] || continue
        path=$(readlink -f "$d") && num=$(cat "$d/devnum") &&
            port=$(cat "$d/devpath") && power=$(cat "$d/power/control") || return 1
        printf '%s devnum=%s port=%s power=%s\n' "$path" "$num" "$port" "$power"
        found=$((found+1))
    done
    [[ $found == 1 ]]
}
b16_check_usb() {
    local now
    now=$(b16_usb_identity) && [[ $now == "$b16_before" ]] ||
        fail "Sidecar USB identity or power state changed. Stopping the test."
}
b16_snapshot() {
    sudo cat "$b16_ctl" | awk '
      $1 ~ /(^|\/)apple-t2-vhci\.c:[0-9]+$/ &&
      $2 ~ /^\[apple_t2_vhci_hcd\]/ &&
      /port state change event:|hub SetPortFeature (RESET|SUSPEND)|hub ClearPortFeature SUSPEND|hub reporting port=/ {print}
    ' > "$1" || return 1
    [[ -s $1 ]]
}
b16_print_flag() {
    local file=${1%:*} line=${1##*:} op=$2
    [[ $file =~ ^[A-Za-z0-9_./+-]+$ && $line =~ ^[0-9]+$ ]] || return 1
    printf 'module apple_t2_vhci_hcd file %s line %s %s\n' "$file" "$line" "$op" |
        sudo tee "$b16_ctl" >/dev/null
}
b16_trace_begin() {
    local candidate site fn flags rest
    exec 8>"$state/sidecar-trace.lock"
    flock -n 8 || fail "Another Sidecar trace is running."
    check_idle; check_node
    b10_stock_loaded && [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail "Stock Sidecar is busy or unavailable."
    b16_before=$(b16_usb_identity) || fail "Expected one Apple Sidecar USB device."
    printf '%s\n' "$b16_before" | tee "$out/usb-before.txt"
    echo "Checking USB stability for ten seconds before the temporary module switch."
    sleep 10
    b16_check_usb
    check_idle; check_node
    echo "B16 temporarily enables VHCI port messages. Keep this terminal open through archive creation."
    sudo -v
    for candidate in /proc/dynamic_debug/control /sys/kernel/debug/dynamic_debug/control; do
        if sudo test -r "$candidate" && sudo test -w "$candidate"; then b16_ctl=$candidate; break; fi
    done
    [[ -n $b16_ctl ]] || fail "Dynamic debug is unavailable. Skipping the module switch."
    b16_snapshot "$out/dyndbg-before.txt" || fail "No matching VHCI port messages."
    grep -q 'port state change event:' "$out/dyndbg-before.txt" || fail "Firmware event tracing is unavailable."
    b16_start=$(date '+%Y-%m-%d %H:%M:%S.%6N')
    b16_active=1
    while read -r site fn flags rest; do
        [[ $flags =~ ^=([_a-zA-Z]+)$ ]] || fail "Unrecognized debug flags at $site."
        if [[ $flags != *p* ]]; then
            # Record each site before writing to cover interrupted writes.
            b16_changed+=("$site")
            b16_print_flag "$site" +p || fail "Can't enable tracing at $site."
        fi
    done < "$out/dyndbg-before.txt"
    b16_snapshot "$out/dyndbg-enabled.txt" || fail "Debug readback is unavailable."
    awk '$3 !~ /p/ {bad=1} END {exit bad}' "$out/dyndbg-enabled.txt" &&
        cmp -s <(awk '{print $1}' "$out/dyndbg-before.txt") <(awk '{print $1}' "$out/dyndbg-enabled.txt") ||
        fail "Debug readback differs from the requested sites."
    b16_check_usb
}
b16_trace_end() {
    (( b16_active )) || return 0
    local site restored=yes usb=unchanged rc=0
    # Only remove print flags this run added. Preserve pre-existing flags.
    for site in "${b16_changed[@]}"; do b16_print_flag "$site" -p || restored=no; done
    b16_snapshot "$out/dyndbg-after.txt" &&
        cmp -s "$out/dyndbg-before.txt" "$out/dyndbg-after.txt" || restored=no
    b16_active=0
    printf 'TRACE_RESTORED=%s\n' "$restored" | tee "$out/trace-restore.txt" || rc=1
    b16_usb_identity > "$out/usb-after.txt" &&
        cmp -s "$out/usb-before.txt" "$out/usb-after.txt" || usb=changed-or-unavailable
    printf 'USB_IDENTITY=%s\n' "$usb" | tee "$out/usb-result.txt" || rc=1
    [[ $restored == yes && $usb == unchanged ]] || rc=1
    # Limit kernel evidence to bridge, port and enumeration events during the switch and test.
    timeout 30 journalctl -k --since "$b16_start" --no-pager -o short-precise 2>"$out/kernel-transport.err" |
        sed -En 's/(SerialNumber: ).*/\1[redacted]/; /port state change event|hub (SetPortFeature|ClearPortFeature|reporting port)|apple[_-]t2|t2.sidecar|USB disconnect|new high-speed USB device/Ip' \
        > "$out/kernel-transport.log" || rc=1
    if (( b10_restored )) && [[ ! -s $out/kernel-transport.log ]]; then
        echo "The USB trace has no matching messages."
        rc=1
    fi
    return "$rc"
}
