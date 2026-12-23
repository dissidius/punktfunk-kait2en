#!/usr/bin/env bash
# Upgrade Build 22 to the upstream-synchronized Build 23; preserve Intel-first and rollback.
set -Eeuo pipefail
umask 077
repo=dissidius/punktfunk-kait2en
state="$HOME/.local/state/punktfunk-kait2en"
conf="$HOME/.config/punktfunk"
oldsha=2aeb3ae1db5f4e4c218f1385269f32caaafde705
newsha=7385c69ccb24e1794a30bfb612cd7cd6d14bdd61
old_digest=17def328df94bdef4500eab45d5926ef97b3e7c3f5367a0c1042f993b58faa1b
new_digest=bea4a557d048a3a18e02a32dc9223ffd21bb104639c877004413919325dde5d1
run_id=51379444146
artifact=17685219174
oldrel=0.49.0-1.kait2en.22.g2aeb3ae.fc45
newrel=0.49.0-1.kait2en.23.g7385c69.fc45

units=(punktfunk-host.service punktfunk-web.service punktfunk-scripting.service)
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $# -le 1 ]] || fail "Usage: $0 [--rollback|ARTIFACT.zip]"
[[ $EUID != 0 ]] || fail 'Run as your desktop user, not root.'
[[ $(rpm -E '%fedora') == 45 && $(uname -m) == x86_64 ]] || fail 'Requires Fedora 45 x86_64.'
for cmd in dnf5 python3 sha256sum flock timeout tar; do command -v "$cmd" >/dev/null || fail "Missing $cmd"; done
# Record the installer transcript only, not host.env or rollback configuration.
if [[ ${PF_B23_LOG_INNER:-} != 1 ]]; then
    mkdir -p "$HOME/Downloads"
    logdir=$(mktemp -d "$HOME/Downloads/PF-UPSTREAM-B23-INSTALL-$(date +%Y%m%d-%H%M%S)-XXXXXX")
    set +e
    PF_B23_LOG_INNER=1 bash "$0" "$@" 2>&1 | tee "$logdir/install.log"
    rc=${PIPESTATUS[0]}
    set -e
    printf 'EXIT=%s\n' "$rc" >> "$logdir/install.log"
    tar -C "$(dirname "$logdir")" -czf "$logdir.tar.gz" "$(basename "$logdir")"
    echo "Upload: $logdir.tar.gz"
    exit "$rc"
fi
mkdir -p "$state/artifacts"
chmod 700 "$state"
exec 9>"$state/upgrade.lock"
flock -n 9 || fail 'Another upgrade is running.'

idle() {
    if systemctl --user is-active --quiet punktfunk-host.service; then
        timeout 5 punktfunk-host ctl sessions | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$' ||
            fail 'Disconnect all streaming clients and verify the management API first.'
    fi
}
start_units() {
    systemctl --user daemon-reload
    if (( ${#running[@]} )); then systemctl --user start "${running[@]}"; fi
}
wait_host() {
    for ((i=0;i<60;i++)); do
        if systemctl --user is-active --quiet punktfunk-host.service &&
            timeout 3 punktfunk-host ctl sessions; then
            return 0
        fi
        sleep 1
    done
    return 1
}
verify_extract() {
    local sha=$1 digest=$2 zip=$3
    local dest="$state/artifacts/punktfunk-kait2en-fedora45-$sha"
    [[ -f "$zip" ]] || fail "Archive not found: $zip"
    printf '%s  %s\n' "$digest" "$zip" | sha256sum -c -
    mkdir -p "$dest"
    [[ ! -L "$dest" ]] || fail "Unexpected symlink: $dest"
    # Check the complete package set before using any cached RPM.
    python3 - "$zip" "$dest" <<'PY'
import hashlib, pathlib, sys, zipfile
archive, dest = sys.argv[1:]
root = pathlib.Path(dest)
with zipfile.ZipFile(archive) as z:
    names = [m.filename for m in z.infolist() if not m.is_dir()]
    if len(names) != len(set(names)) or "SHA256SUMS" not in names:
        raise SystemExit("Invalid archive manifest")
    if {p.name for p in root.glob("*.rpm")} - set(names):
        raise SystemExit("Unexpected cached RPM in " + str(root))
    for member in z.infolist():
        if member.is_dir():
            continue
        p = pathlib.PurePosixPath(member.filename)
        if len(p.parts) != 1 or p.name != member.filename or not (
            p.name.endswith(".rpm") or p.name in ("SHA256SUMS", "PACKAGES.txt")
        ):
            raise SystemExit("Unexpected archive member: " + member.filename)
        data = z.read(member)
        target = root / p.name
        if target.is_symlink():
            raise SystemExit("Unexpected symlink: " + str(target))
        if target.is_file() and hashlib.sha256(target.read_bytes()).digest() == hashlib.sha256(data).digest():
            continue
        target.write_bytes(data)
PY
    (cd "$dest"; sha256sum -c SHA256SUMS)
}
packages=(punktfunk punktfunk-seats punktfunk-web punktfunk-scripting punktfunk-bun)
if rpm -q punktfunk-client >/dev/null 2>&1; then packages+=(punktfunk-client); fi
idle
oldname=punktfunk-kait2en-fedora45-$oldsha
newname=punktfunk-kait2en-fedora45-$newsha
oldzip="$state/artifacts/$oldname.zip"
newzip="$state/artifacts/$newname.zip"
if [[ ! -f "$oldzip" && -f "$HOME/Downloads/$oldname.zip" ]]; then
    oldzip="$HOME/Downloads/$oldname.zip"
fi
# Locate the previous verified artifact for immediate rollback.
if [[ ! -f "$oldzip" ]] && command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
    echo 'Downloading build 22 rollback archive using GitHub CLI.'
    gh api "repos/$repo/actions/artifacts/17677892068/zip" > "$oldzip.partial" ||
        fail 'Build 22 rollback download failed; place the archive in Downloads.'
    mv "$oldzip.partial" "$oldzip"
fi
# Never proceed without a verified immediate rollback.
verify_extract "$oldsha" "$old_digest" "$oldzip"
target=$newrel
targetdir="$state/artifacts/$newname"
if [[ ${1:-} == --rollback ]]; then
    target=$oldrel
    targetdir="$state/artifacts/$oldname"
else
    # Immutable successful CI artifact, pinned to the verified ZIP digest above.
    # A browser-downloaded ZIP does not require GitHub CLI authentication.
    if [[ -n ${1:-} ]]; then
        newzip=$(realpath "$1")
    elif [[ ! -f "$newzip" ]]; then
        if [[ -f "$HOME/Downloads/$newname.zip" ]]; then
            newzip="$HOME/Downloads/$newname.zip"
        elif command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
            echo 'Downloading build 23 using GitHub CLI.'
            gh api "repos/$repo/actions/artifacts/$artifact/zip" > "$newzip.partial" ||
                fail 'GitHub download failed; download the archive in a browser and pass its path.'
            mv "$newzip.partial" "$newzip"
        else
            fail "Download https://github.com/$repo/actions/runs/$run_id/artifacts/$artifact and pass its path."
        fi
    fi
    verify_extract "$newsha" "$new_digest" "$newzip"
fi
# Confirm the five signed original RPMs remain available for official rollback.
official="$state/backup-20261216-131137-JQWcOF/official-rpms"
for pkg in "${packages[@]}"; do
    f="$official/$pkg-0.49.0-1.fc45.x86_64.rpm"
    [[ -f "$f" && $(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "$f") == "$pkg-0.49.0-1.fc45.x86_64" ]] ||
        fail "Original rollback RPM missing: $pkg"
    rpmkeys --checksig "$f"
done

# Preserve the working configuration. Build 4 already did the hook cleanup.
grep -qx 'PUNKTFUNK_MUTTER_HEADLESS_POWER_CYCLE=1' "$conf/host.env" ||
    fail 'Expected native headless opt-in is missing. No packages changed.'
if [[ -f "$conf/hooks.json" ]] && grep -q 'punktfunk-headless-fix' "$conf/hooks.json"; then
    fail 'Old shell hook is still configured; remove it before testing the native fix.'
fi

new=()
changed=0
baseline=$(rpm -q --qf '%{VERSION}-%{RELEASE}' punktfunk)
for pkg in "${packages[@]}"; do
    installed=$(rpm -q --qf '%{VERSION}-%{RELEASE}' "$pkg")
    [[ "$installed" == "$oldrel" || "$installed" == "$newrel" ]] ||
        fail "Unexpected installed version: $pkg $installed"
    [[ "$installed" == "$baseline" ]] || fail "Mixed installed build versions: $pkg $installed"
    f="$targetdir/$pkg-$target.x86_64.rpm"
    [[ -f "$f" && $(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "$f") == "$pkg-$target.x86_64" ]] ||
        fail "Unexpected/missing RPM: $f"
    new+=("$f")
    if [[ "$installed" != "$target" ]]; then changed=1; fi
done
dir=$(mktemp -d "$state/upgrade-$(date +%Y%m%d-%H%M%S)-XXXXXX")
for f in host.env hooks.json; do
    if [[ -f "$conf/$f" ]]; then cp -a "$conf/$f" "$dir/"; fi
done
for f in 90-kait2en-pf04.conf 91-kait2en-pf04b.conf 92-kait2en-pf05-intel-first.conf; do
    dropin="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/punktfunk-host.service.d/$f"
    if [[ -f "$dropin" ]]; then cp -a "$dropin" "$dir/"; fi
done
rpm -q "${packages[@]}" > "$dir/previous-packages.txt"
running=()
for u in "${units[@]}"; do
    if systemctl --user is-active --quiet "$u"; then running+=("$u"); fi
done
printf '%s\n' "${running[@]}" > "$dir/active-units"
echo "Configuration snapshot: $dir"
printf 'Return to build 22: bash %q --rollback\n' "$0"
echo "Original signed RPMs: $official"
if (( changed )); then
    sudo -v
    idle
    trap 'echo "Upgrade interrupted; snapshot: $dir" >&2; start_units || true' EXIT
    systemctl --user stop "${units[@]}"
    # Local packages only; no repo refresh or dependency downloads.
    # CI RPMs are unsigned but verified against the pinned artifact SHA256.
    action=install
    if [[ "$target" == "$oldrel" ]]; then action=downgrade; fi
    sudo dnf5 --disable-repo='*' --setopt=install_weak_deps=False \
        --setopt=localpkg_gpgcheck=False "$action" "${new[@]}"
    start_units
    trap - EXIT
fi
echo '===== INSTALLED VERSIONS ====='
rpm -q "${packages[@]}"
for pkg in "${packages[@]}"; do
    [[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' "$pkg") == "$target" ]] ||
        fail "Package version mismatch: $pkg"
done
echo '===== HOST READINESS ====='
wait_host || fail "Host did not become ready. Inspect journalctl --user -u punktfunk-host -n 80; rollback: bash $0 --rollback"
pid=$(systemctl --user show -p MainPID --value punktfunk-host.service)
tr '\0' '\n' < "/proc/$pid/environ" | grep -x 'PUNKTFUNK_MUTTER_HEADLESS_POWER_CYCLE=1'
tr '\0' '\n' < "/proc/$pid/environ" | grep -x 'PUNKTFUNK_KAIT2EN_GPU_HEALTH=1' || fail 'Intel-first setting missing after restart; check the existing PF05 drop-in.'
echo '===== GPU HEALTH DECISION ====='
journalctl --user -u punktfunk-host.service _PID="$pid" --no-pager -o short-iso | grep -E 'PF05 GPU health decision|PF05 startup GPU health selection applied|PF05 startup GPU health policy skipped' || echo 'No matching startup health lines; review service journal locally.'
echo '===== SERVICES ====='
systemctl --user is-active "${units[@]}"
echo '===== READY ====='
printf 'Return to build 22: bash %q --rollback\n' "$0"
if [[ "$target" == "$newrel" ]]; then
    echo 'Build 23 installed. Existing configuration preserved; hardware validation still pending. With no active streams, run pf05-upstream-h264-quality.sh with the expected version-release. Normal routing remains Intel-first.'
fi


