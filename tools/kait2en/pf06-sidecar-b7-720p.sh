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
for c in rpm punktfunk-host timeout flock tar systemctl journalctl python3; do command -v "$c" >/dev/null || fail "Missing $c"; done
mkdir -p "$state" "$HOME/Downloads"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail 'Another update or diagnostic is running.'
out=$(mktemp -d "$HOME/Downloads/PF06-SIDECAR-B7-720P-$(date +%Y%m%d-%H%M%S)-XXXXXX")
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
                pid=$(systemctl --user show -p MainPID --value "$unit")
                journalctl --user -u "$unit" "_PID=$pid" --since "$start" --no-pager >"$out/restored-startup.log"
                if grep -qx 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' "$out/restored-vars.txt" &&
                    ! grep -q '^PUNKTFUNK_KAIT2EN_SIDECAR=' "$out/restored-vars.txt" &&
                    grep -q 'reason="intel-preferred-healthy"' "$out/restored-startup.log"; then
                    restored=yes
                else restored=no; rc=1; fi
            else restored=no; rc=1; fi
        else
            echo "ERROR: Test drop-in was modified externally; not removing $drop" >&2
            restored=no; rc=1
        fi
    fi
    journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise >"$out/all-host.log" 2>&1
    grep -E 'PF06 Sidecar|PF05 GPU health decision|encoder session|stage perf|capture diag|encoding stats|encode stall detected|encoder submit failed|perf tx_mbps' "$out/live-host.log" >"$out/encoder-summary.log" || true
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
    echo "===== PF06 B7 720P LIVE: $start ====="
    uname -r
    rpm -q punktfunk
} | tee "$out/results.log"
[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk) == 0.49.0-1.kait2en.20.gf44b8d2.fc45 ]] || fail 'This test requires Build 20.'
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
pid=$(systemctl --user show -p MainPID --value "$unit")
journalctl --user -u "$unit" "_PID=$pid" --since "$start" --no-pager >"$out/startup.log"
grep -q 'reason="intel-preferred-healthy"' "$out/startup.log" ||
    fail 'Set host GPU to Auto and ensure Intel health passes before testing.'

cat <<'GUIDE'
===== PF06 B7 720P LIVE: keep this terminal open =====
Use one Android client at a time, with SDR 8-bit 4:2:0.
Disable HDR, 10-bit SDR and 4:4:4. Select each codec explicitly.
Set fixed/manual 20 Mbps for BOTH codecs (not Auto).

1. H.264, 1280x720 @ 60, 20 Mbps, for at least 2 minutes:
   start with 15 s idle, then move windows or play a game for 90 s,
   then idle for 15 s. Check image, controls, sound and overlay.
2. Disconnect; check local display/audio recovery. Repeat
   the same test at 1280x720 @ 60 and 20 Mbps with HEVC.
3. Disconnect ALL clients. If a session crashes, do not repeatedly
   reconnect; record what happened. Finish both codec attempts if possible.

Please take screenshots during motion. Enter notes or upload screenshots
alongside the archive. This test does not change the persistent policy.
GUIDE
while :; do
    read -r -p 'All clients disconnected? Press Enter: ' _
    if idle; then break; fi
    echo 'A session is active or the host API is not ready; retry after disconnecting.'
done
read -r -p 'Visual/performance notes or Enter to skip: ' notes
printf '%s\n' "$notes" > "$out/notes.txt"
journalctl --user -u "$unit" --since "$start" --no-pager -o short-iso-precise >"$out/live-check.log"
python3 - "$out/live-check.log" <<'PYVERIFY' | tee -a "$out/results.log"
import pathlib, re, sys
lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
bad = [l for l in lines if any(x in l for x in (
    "PF06 Sidecar live encoder reset", "PF06 Sidecar timestamp gap",
    "PF06 Sidecar lifetime reset limit", "PF06 Sidecar open declined",
    "PF06 Sidecar reset close", "PF06 Sidecar reset open",
    "PF06 Sidecar teardown close",
    "Sidecar output order mismatch", "Sidecar forced keyframe missing",
    "Sidecar pending AU timeout", "Sidecar output credit timeout",
))]
def fields(line):
    return dict(re.findall(r'\b(\w+)="?([\w]+)"?', line))
passed = True
for codec in ("H264", "H265"):
    opens = [fields(l) for l in lines if "PF06 Sidecar live encoder opened" in l]
    closes = [fields(l) for l in lines if "PF06 Sidecar live encoder closed" in l]
    valid_open = [x for x in opens if x.get("codec") == codec
                  and x.get("width") == "1280" and x.get("height") == "720"
                  and x.get("fps") == "60" and int(x.get("bitrate_bps", 0)) >= 10000000]
    valid_close = [x for x in closes if x.get("codec") == codec
                   and x.get("width") == "1280" and x.get("height") == "720"]
    def clean(x):
        try:
            submitted, collected, pending, ready, resets, abandoned = (
                int(x[k]) for k in ("submitted", "collected", "pending", "ready", "resets", "abandoned"))
            return (collected >= 900 and submitted - collected == pending
                    and 0 <= pending <= 4 and 0 <= ready <= 8
                    and resets == abandoned == 0)
        except (KeyError, ValueError):
            return False
    ok = bool(valid_open and valid_close and len(valid_open) == len(valid_close)
              and all(clean(x) for x in valid_close))
    print(f"{codec}: 720p60 opens={len(valid_open)} closes={len(valid_close)} "
          f"ordered_au_counts={[x.get('collected') for x in valid_close]} "
          f"transport_gate={'PASS' if ok else 'FAIL'}")
    passed &= ok
print(f"Sidecar error/reset/fallback records={len(bad)}")
for line in bad:
    print(line)
if not passed or bad:
    raise SystemExit("B7 transport gate failed; inspect the archive.")
print("B7 transport gate passed; visual quality, sustained cadence and recovery still require review.")
PYVERIFY

