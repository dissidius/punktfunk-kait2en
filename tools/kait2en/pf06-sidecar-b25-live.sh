#!/usr/bin/env bash
# B25: actual game capture on the exact B24 R2 temporary module. No permanent driver or policy change.
set -Eeuo pipefail
umask 077
[[ $EUID != 0 ]] || { echo 'Run as your desktop user, not root.'; exit 1; }
[[ $# == 1 && $1 == --temporary-module ]] || {
    echo "Usage: bash $0 --temporary-module"; exit 2;
}
unit=punktfunk-host.service
state="$HOME/.local/state/punktfunk-kait2en"
dropdir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$unit.d"
drop="$dropdir/93-kait2en-pf06-sidecar-test.conf"
fail() { echo "ERROR: $*" >&2; exit 1; }
for c in rpm punktfunk-host timeout flock tar systemctl journalctl python3 sudo curl     sha256sum fuser modinfo make git udevadm; do command -v "$c" >/dev/null || fail "Missing $c"; done
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail 'Another update or diagnostic is running.'
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B25-LIVE-$(date +%Y%m%d-%H%M%S)-XXXXXX")
here="$out/sources"
mkdir "$here"
started=$(date '+%Y-%m-%d %H:%M:%S.%6N')
start=$started
# Reuse B24 R2 module source and B16 trace helpers; stage selects the B13/B14 patches.
stage=B16
changed=0
module_helper=0
trace_helper=0
dev=
initial_identity=
printf '[Service]\nEnvironment=PUNKTFUNK_KAIT2EN_SIDECAR=1\nEnvironment=PUNKTFUNK_KAIT2EN_SIDECAR_B25_TEST=1\nEnvironment=PUNKTFUNK_PERF=1\n' > "$out/expected.conf"
idle() {
    systemctl --user is-active --quiet "$unit" &&
    timeout 5 punktfunk-host ctl sessions 2>/dev/null | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$'
}
wait_idle() {
    local i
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
    python3 - "$pid" <<'PY'
import pathlib, sys
prefixes = tuple(b"PUNKTFUNK_" + k + b"=" for k in (
    b"KAIT2EN_SIDECAR", b"KAIT2EN_SIDECAR_QP38_TEST", b"KAIT2EN_SIDECAR_B25_TEST", b"KAIT2EN_GPU_HEALTH",
    b"MUTTER_HEADLESS_POWER_CYCLE", b"RENDER_NODE", b"ENCODER", b"PERF"))
env = pathlib.Path("/proc", sys.argv[1], "environ").read_bytes().split(b"\0")
for item in sorted(e for e in env if e.startswith(prefixes)):
    print(item.decode("utf-8"))
PY
}
check_idle() {
    idle || fail 'Disconnect all clients; leave the host running.'
    local u
    for u in app-io.github.jacksonpate.Zenith.service sunshine.service; do
        if systemctl --user is-active --quiet "$u"; then fail "$u active; stop it before this test."; fi
    done
}
find_sidecar() {
    local s name drv
    local -a nodes=()
    for s in /sys/class/video4linux/video*; do
        [[ -f "$s/name" && -c "/dev/${s##*/}" ]] || continue
        name=$(cat "$s/name" 2>/dev/null) || continue
        drv=$(readlink "$s/device/driver" 2>/dev/null || true)
        if [[ ( "$name" == t2-sidecar || "$name" == 'Apple T2 Sidecar Encoder' ) &&
              ( "${drv##*/}" == t2-sidecar || -z "$drv" ) ]]; then
            nodes+=("/dev/${s##*/}")
        fi
    done
    (( ${#nodes[@]} == 1 )) || return 1
    printf '%s\n' "${nodes[0]}"
}
check_node() {
    local current identity
    current=$(find_sidecar) || fail 'Sidecar unavailable. No reset or retry.'
    [[ $current == "$dev" ]] || fail 'Sidecar node changed.'
    identity=$(stat -Lc '%d:%i:%t:%T' "$dev") || fail 'Sidecar disappeared.'
    [[ $identity == "$initial_identity" ]] || fail 'Sidecar re-enumerated.'
}
kernel_slice() {
    journalctl -k --since "$1" --no-pager -o short-precise 2>&1 |
        sed -En 's/(SerialNumber: ).*/\1[redacted]/; /t2.sidecar|apple.ave|apple[_-]t2|video4linux|USB disconnect|new high-speed USB device|port state change event|hub (SetPortFeature|ClearPortFeature)|permission|journal|access/Ip'
}
param_values=(
    pf06_min_qp=34 pf06_guard_qp=0 pf06_guard_frames=0 pf06_ramp_step=0
    pf06_realtime=1 pf06_limit_125ms=0 pf06_report_empty=Y pf06_low_latency=0
)
verify_params() {
    local p expected value pair
    b10_test_loaded && [[ $b10_src == 8977AEC5928261484B07C8E ]] || fail 'Temporary module identity changed.'
    for pair in "${param_values[@]}"; do
        p=${pair%%=*}; expected=${pair#*=}
        value=$(sudo cat "$b10_sys/parameters/$p") || fail "Cannot read $p."
        [[ $value == "$expected" ]] || fail "Unexpected $p=$value."
        printf '%s=%s\n' "$p" "$value"
    done
}
finish() {
    local rc=$? restored=not-needed module_ok=1
    trap - EXIT
    trap '' INT TERM HUP
    set +e
    journalctl --user -u "$unit" --since "$started" --no-pager -o short-iso-precise > "$out/live-host.log" 2>&1
    kernel_slice "$started" > "$out/kernel-sidecar.log"
    if (( changed )); then
        echo '===== RESTORING ORIGINAL INTEL-FIRST HOST ====='
        # Stop our live host before attempting the non-forced module switch.
        systemctl --user stop "$unit" || rc=1
        if [[ ! -L "$drop" ]] && cmp -s "$drop" "$out/expected.conf"; then
            rm -- "$drop" || rc=1
        else
            echo "ERROR: Temporary drop-in changed externally; leaving it untouched." >&2
            restored=no
            rc=1
        fi
        systemctl --user daemon-reload || rc=1
    fi
    if (( module_helper )); then
        b10_cleanup || { rc=1; module_ok=0; }
    fi
    if (( trace_helper )); then
        b16_trace_end || rc=1
    fi
    if (( changed )); then
        if (( module_ok )) && [[ $restored != no && ! -e "$drop" && ! -L "$drop" ]] &&
            systemctl --user start "$unit" && wait_idle &&
            read_vars > "$out/restored-vars.txt" && cmp -s "$out/before-vars.txt" "$out/restored-vars.txt"; then
            restored=yes
        else
            restored=no
            rc=1
            echo 'Host restoration needs attention. Do not reconnect until stock and the original host are restored.' >&2
        fi
    fi
    kernel_slice "$started" > "$out/kernel-through-restore.log"
    journalctl --user -u "$unit" --since "$started" --no-pager -o short-iso-precise > "$out/all-host.log" 2>&1
    printf 'HOST_RESTORED=%s EXIT=%d\n' "$restored" "$rc" | tee -a "$out/results.log"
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
trap 'exit 129' HUP
{
    echo "===== PF06 B25 LIVE: $started ====="
    uname -r
    rpm -q punktfunk
} | tee "$out/results.log"
[[ $(uname -r) == 7.3.11-300.fc45.x86_64 ]] || fail 'Kernel differs from B24 R2.'
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.25.g7a9e015.fc45 ]] || fail 'Requires the B25-enabled Build 25.'
[[ ! -e "$drop" && ! -L "$drop" ]] || fail "Existing test drop-in: $drop"
check_idle
read_vars | tee "$out/before-vars.txt"
grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/before-vars.txt" || fail 'Intel-first policy is missing.'
! grep -Eq '^PUNKTFUNK_KAIT2EN_SIDECAR(_QP38_TEST|_B25_TEST)?=' "$out/before-vars.txt" || fail 'Sidecar is already configured.'
pref=$(sed -n 's/^PUNKTFUNK_ENCODER=//p' "$out/before-vars.txt")
[[ -z $pref || $pref == auto ]] || fail "Set host Encoder to Auto first (currently $pref)."
dev=$(find_sidecar) || fail 'Expected exactly one Sidecar.'
[[ -r $dev && -w $dev ]] || fail 'No Sidecar access.'
initial_identity=$(stat -Lc '%d:%i:%t:%T' "$dev")
echo "Sidecar: $dev identity=$initial_identity" | tee "$out/device-before.txt"
if fuser "$dev" >/dev/null 2>&1; then fail 'Sidecar is busy.'; fi
if journalctl -k -n 1 -q --no-pager 2>/dev/null | grep -q .; then
    echo available > "$out/kernel-access.txt"
else
    fail 'Kernel journal not readable; cannot verify the test.'
fi
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/5f8fbd55884dce4c4301b9f109a2ba20549d7733/tools/kait2en
while read -r hash file; do
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$file" -o "$here/$file"
    printf '%s  %s\n' "$hash" "$here/$file" | sha256sum -c -
done <<'SUMS'
4eddadbb89a6283105dad01b2be33c30aded7ff6070f3fc1517f9fcec4a3ca12 pf06-b24-module.sh
a4cdb49c9499d571704f1dc5720aa22332af0e61a1b8da67e1008958c8b97bfe pf06-b18-ratelimit.patch
0a16b3416c0662cab63d0d6d6a902b09f8e24b628a9cce0bff7aa305c2174035 pf06-b22-empty.patch
2db27d057c452a9508efbdd2c7864b1546d2fd41ef0e7a83e8cee6ff9b9b31ca pf06-b24-lowlatency.patch
ba6535baece514c7294e341428cbef542a823cf11e029b20a3ac451307e077b1 pf06-b16-trace.sh
4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f pf06-b10-sidecar.patch
949164c5bbd87f44fd826894908b7ed1262143542a40a2ee156e5800178c58a6 pf06-b13-sidecar.patch
97f15cf97f953c2509e75e5f7d38409649717c0983ff0c543a8f5e0208cc1fe0 pf06-b14-sidecar.patch
SUMS
source "$here/pf06-b24-module.sh"
module_helper=1
source "$here/pf06-b16-trace.sh"
trace_helper=1
b10_build
[[ $b10_src == 8977AEC5928261484B07C8E ]] || fail 'Built module differs from B24 R2.'
b16_trace_begin
b10_load
for pair in "${param_values[@]}"; do
    p=${pair%%=*}; value=${pair#*=}
    printf '%s\n' "$value" | sudo tee "$b10_sys/parameters/$p" >/dev/null
done
verify_params | tee "$out/params-before.txt"
check_idle; check_node; b16_check_usb
mkdir -p "$dropdir"
( set -C; cat "$out/expected.conf" > "$drop" )
changed=1
systemctl --user daemon-reload
systemctl --user restart "$unit"
wait_idle || fail 'Temporary host did not become ready.'
read_vars | tee "$out/live-vars.txt"
for v in PUNKTFUNK_KAIT2EN_SIDECAR=1 PUNKTFUNK_KAIT2EN_SIDECAR_B25_TEST=1 PUNKTFUNK_KAIT2EN_GPU_HEALTH=1; do
    grep -qx "$v" "$out/live-vars.txt" || fail "Expected host flag missing: $v."
done
test_pid=$(systemctl --user show -p MainPID --value "$unit")
check_case() {
    local codec=$1 label=$2 since=$3
    journalctl --user -u "$unit" --since "$since" --no-pager -o short-iso-precise > "$out/$label-host.log"
    kernel_slice "$since" > "$out/$label-kernel.log"
    python3 - "$out/$label-host.log" "$out/$label-kernel.log" "$codec" <<'PY' | tee -a "$out/results.log"
import pathlib, re, sys
host, kernel = (pathlib.Path(p).read_text().splitlines() for p in sys.argv[1:3])
codec = sys.argv[3]
def fields(line):
    return dict(re.findall(r'\b(\w+)="?([\w-]+)"?', line))
opened = [fields(l) for l in host if "PF06 Sidecar live encoder opened" in l]
closed = [fields(l) for l in host if "PF06 Sidecar live encoder closed" in l]
bad = [l for l in host if any(x in l for x in (
    "PF06 Sidecar B25 test stopped", "PF06 Sidecar timestamp gap",
    "Sidecar required keyframe missing", "Sidecar skip requires",
    "Sidecar firmware skip budget", "firmware skip without", "firmware skip outside",
    "Sidecar skip budget", "Sidecar B25 open",
    "PF06 Sidecar live encoder reset", "PF06 Sidecar open declined",
    "PF06 Sidecar teardown close", "PF06 Sidecar QP38 teardown drain",
    "Sidecar output order mismatch", "Sidecar forced keyframe missing",
    "Sidecar pending AU timeout", "Sidecar output credit timeout",
    "encoder submit failed", "encode stall detected",
    "native VAAPI encode session open",
))]
configs = [l for l in kernel if "PF06_B13 config " in l]
qp = [l for l in kernel if "PF06_B10 open " in l]
ramps = [l for l in kernel if "PF06_B14 ramp " in l]
replies = [fields(l) for l in kernel if "PF06_B10 close " in l]
wanted = dict(codec=codec, width="1920", height="1080", fps="60", bitrate_bps="16946000", qp38_test="false", b25_test="true")
ok = len(opened) == len(closed) == len(configs) == len(qp) == len(ramps) == len(replies) == 1 and not bad
try:
    o, c, r = opened[0], closed[0], replies[0]
    submitted, collected, pending, ready, resets, abandoned = (
        int(c[k]) for k in ("submitted", "collected", "pending", "ready", "resets", "abandoned"))
    ok = ok and all(o.get(k) == v for k, v in wanted.items())
    ok = ok and c.get("codec") == codec and c.get("width") == "1920" and c.get("height") == "1080"
    skipped, pictures = int(c["skipped"]), int(c["pictures"])
    host_skips = [l for l in host if "PF06 Sidecar explicit firmware skip" in l]
    retired = [l for l in host if "PF06 host retired firmware skip" in l]
    completions = [fields(l)["frame"] for l in kernel if "PF06_B22 completion " in l]
    empties = [fields(l)["frame"] for l in kernel if "PF06_B10 reply " in l and "status=0 bytes=0" in l]
    ok = ok and c.get("b25_test") == "true" and c.get("b25_failed") == "false"
    ok = ok and pictures >= 1800 and collected == pictures + skipped and submitted == collected and pending == ready == resets == abandoned == 0
    ok = ok and int(r["replies"]) == collected and int(r["empty"]) == skipped and r["errors"] == "0"
    ok = ok and len(host_skips) == len(retired) == len(completions) == len(empties) == skipped and completions == empties
    indices = [int(fields(l)["frame"]) for l in host_skips]
    ok = ok and indices == [int(x) for x in completions] and indices == sorted(set(indices))
    ok = ok and all(0 <= i < collected for i in indices)
    # Check the same trailing-120 and consecutive limits independently of the host.
    drop_set = set(indices)
    run = 0
    from collections import deque
    recent = deque(maxlen=120)
    for i in range(collected):
        drop = i in drop_set
        recent.append(drop)
        run = run + 1 if drop else 0
        if run > 2 or sum(recent) > 5:
            ok = False
    wire = [int(fields(l)["next_wire_index"]) for l in retired]
    ok = ok and all(b >= a for a, b in zip(wire, wire[1:]))
    ok = ok and "qp=34 ret=0" in qp[0] and "base=34 guard_qp=0 guard_frames=0 initial=34 ret=0" in configs[0] and "step=0" in ramps[0]
    ok = ok and sum("PF06_B24 spec low_latency=0 ret=0" in l for l in kernel) == 1
    ok = ok and sum("PF06_B18 realtime=1 ret=0" in l for l in kernel) == 1
    ok = ok and not any("PF06_B18 rate_limit_bytes=" in l for l in kernel)
    ok = ok and any(re.search(r"session .*: 1920x1080 (H\.264|HEVC), 60 fps, 16946000 bit/s", l) for l in kernel)
    ok = ok and not any(re.search(r"port state change event: port=11 state=disconnected|encoder detached|no CAPTURE buffer queued|frame .*not taken by the T2|EncodeFrame .*failed|frame .*encoder status|bad bitstream|receive failed|packet over .*dropping", l, re.I) for l in kernel)
    print(f"{codec}: explicit_skips={skipped} host_retired={len(retired)} kernel_empty={len(empties)} skip_coverage={'exercised' if skipped else 'not-exercised'}")
except (KeyError, ValueError, IndexError):
    ok = False
print(f"{codec}: opens={opened} closes={closed} replies={replies}")
for line in bad:
    print(line)
print(f"{codec}: live_transport_gate={'PASS' if ok else 'FAIL'}")
if not ok:
    raise SystemExit("Live test failed or lacked coverage. Do not reconnect; restoring stock.")
PY
}
cat <<'GUIDE'
===== PF06 B25 LIVE: keep this terminal open =====
Use the Honor Magic 6 Pro for both cases, one client at a time.
1920x1080 @ 60, fixed 20 Mbps (adaptive bitrate off), SDR 8-bit 4:2:0.
Use the native Punktfunk client, not Moonlight. Disable HDR, 10-bit SDR and full colour 4:4:4. Select each codec explicitly.
Play a detailed game for at least 2 minutes per case, including
90 seconds of continuous motion and scene/menu transitions.
Take screenshots during motion. Check image, FPS, latency, input,
audio and local display recovery. Stop immediately if the stream fails;
do not reconnect. Ctrl-C restores stock and archives any partial run.
GUIDE
for entry in 'H265 hevc' 'H264 h264'; do
    read -r codec label <<< "$entry"
    check_idle; check_node; b16_check_usb
    verify_params > "$out/$label-params-before.txt"
    since=$(date '+%Y-%m-%d %H:%M:%S.%6N')
    printf '\n===== %s: test now, then disconnect ALL clients =====\n' "$label"
    read -r -p 'Disconnected? Press Enter: ' _
    check_idle; check_node; b16_check_usb
    [[ $(systemctl --user show -p MainPID --value "$unit") == "$test_pid" ]] || fail 'Host process restarted.'
    for ((i=0;i<20;i++)); do
        [[ $(cat "$b10_sys/refcnt") == 0 ]] && break
        sleep 0.25
    done
    [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail 'Sidecar still busy after client disconnect.'
    verify_params > "$out/$label-params-after.txt"
    cmp -s "$out/$label-params-before.txt" "$out/$label-params-after.txt" || fail 'Module parameters changed.'
    read -r -p 'Visual/performance notes (Enter to skip): ' notes
    printf '%s\n' "$notes" > "$out/$label-notes.txt"
    check_case "$codec" "$label" "$since"
done
echo 'B25 accounting gates passed; skip coverage, phone image quality, cadence and latency still require review.' | tee -a "$out/results.log"
