#!/usr/bin/env bash
# B17: actual game capture on the exact B16 temporary module. No permanent driver or policy change.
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
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B17-LIVE-$(date +%Y%m%d-%H%M%S)-XXXXXX")
here="$out/sources"
mkdir "$here"
started=$(date '+%Y-%m-%d %H:%M:%S.%6N')
start=$started
# Reuse the exact, checksum-verified B16 build and trace helpers.
stage=B16
changed=0
module_helper=0
trace_helper=0
dev=
initial_identity=
printf '[Service]\nEnvironment=PUNKTFUNK_KAIT2EN_SIDECAR=1\nEnvironment=PUNKTFUNK_KAIT2EN_SIDECAR_QP38_TEST=1\nEnvironment=PUNKTFUNK_PERF=1\n' > "$out/expected.conf"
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
    b"KAIT2EN_SIDECAR", b"KAIT2EN_SIDECAR_QP38_TEST", b"KAIT2EN_GPU_HEALTH",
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
verify_params() {
    local p expected value
    b10_test_loaded && [[ $b10_src == E42140120BA259A1EE972F3 ]] || fail 'Temporary module identity changed.'
    for p in pf06_min_qp pf06_guard_qp pf06_guard_frames pf06_ramp_step; do
        expected=0
        [[ $p != pf06_min_qp ]] || expected=38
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
    echo "===== PF06 B17 LIVE: $started ====="
    uname -r
    rpm -q punktfunk
} | tee "$out/results.log"
[[ $(uname -r) == 7.3.9-300.fc45.x86_64 ]] || fail 'Kernel differs from B16.'
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.24.g3bd61bf.fc45 ]] || fail 'Requires the B17-enabled Build 24.'
[[ ! -e "$drop" && ! -L "$drop" ]] || fail "Existing test drop-in: $drop"
check_idle
read_vars | tee "$out/before-vars.txt"
grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/before-vars.txt" || fail 'Intel-first policy is missing.'
! grep -Eq '^PUNKTFUNK_KAIT2EN_SIDECAR(_QP38_TEST)?=' "$out/before-vars.txt" || fail 'Sidecar is already configured.'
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
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/6a2c44926c5412dd86506c45d5442a2bfc8c12d3/tools/kait2en
while read -r hash file; do
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$file" -o "$here/$file"
    printf '%s  %s\n' "$hash" "$here/$file" | sha256sum -c -
done <<'SUMS'
1fb6c2c9f0e3049de2a867ee53df778e105773b81aea727e761cc67c5843fbf5 pf06-b10-module.sh
ba6535baece514c7294e341428cbef542a823cf11e029b20a3ac451307e077b1 pf06-b16-trace.sh
4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f pf06-b10-sidecar.patch
949164c5bbd87f44fd826894908b7ed1262143542a40a2ee156e5800178c58a6 pf06-b13-sidecar.patch
97f15cf97f953c2509e75e5f7d38409649717c0983ff0c543a8f5e0208cc1fe0 pf06-b14-sidecar.patch
SUMS
source "$here/pf06-b10-module.sh"
module_helper=1
source "$here/pf06-b16-trace.sh"
trace_helper=1
b10_build
[[ $b10_src == E42140120BA259A1EE972F3 ]] || fail 'Built module differs from B16.'
b16_trace_begin
b10_load
for p in pf06_min_qp pf06_guard_qp pf06_guard_frames pf06_ramp_step; do
    value=0; [[ $p != pf06_min_qp ]] || value=38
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
for v in PUNKTFUNK_KAIT2EN_SIDECAR=1 PUNKTFUNK_KAIT2EN_SIDECAR_QP38_TEST=1 PUNKTFUNK_KAIT2EN_GPU_HEALTH=1; do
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
    "PF06 Sidecar QP38 test stopped", "PF06 Sidecar timestamp gap",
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
wanted = dict(codec=codec, width="1920", height="1080", fps="60", bitrate_bps="16946000", qp38_test="true")
ok = len(opened) == len(closed) == len(configs) == len(qp) == len(ramps) == len(replies) == 1 and not bad
try:
    o, c, r = opened[0], closed[0], replies[0]
    submitted, collected, pending, ready, resets, abandoned = (
        int(c[k]) for k in ("submitted", "collected", "pending", "ready", "resets", "abandoned"))
    ok = ok and all(o.get(k) == v for k, v in wanted.items())
    ok = ok and c.get("codec") == codec and c.get("width") == "1920" and c.get("height") == "1080"
    ok = ok and collected >= 1800 and submitted-collected == pending and 0 <= pending <= 4 and 0 <= ready <= 8 and resets == abandoned == 0
    ok = ok and collected <= int(r["replies"]) <= submitted and r["empty"] == r["errors"] == "0"
    ok = ok and "qp=38 ret=0" in qp[0] and "base=38 guard_qp=0 guard_frames=0 initial=38 ret=0" in configs[0] and "step=0" in ramps[0]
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
===== PF06 B17 LIVE: keep this terminal open =====
Use the Honor Magic 6 Pro for both cases, one client at a time.
1920x1080 @ 60, fixed 20 Mbps, SDR 8-bit 4:2:0.
Disable HDR, 10-bit SDR and full colour 4:4:4. Select each codec explicitly.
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
    [[ $(cat "$b10_sys/refcnt") == 0 ]] || fail 'Sidecar still busy after client disconnect.'
    verify_params > "$out/$label-params-after.txt"
    cmp -s "$out/$label-params-before.txt" "$out/$label-params-after.txt" || fail 'Module parameters changed.'
    read -r -p 'Visual/performance notes (Enter to skip): ' notes
    printf '%s\n' "$notes" > "$out/$label-notes.txt"
    check_case "$codec" "$label" "$since"
done
echo 'B17 transport gates passed; phone image quality, cadence and latency still require review.' | tee -a "$out/results.log"
