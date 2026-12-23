#!/usr/bin/env bash
# Install the verified Fedora 45 build 4 without losing the working host or its settings.
set -Eeuo pipefail
umask 077
repo=dissidius/punktfunk-kait2en
artifact=16950379282
digest=04165a62532c8c59ae68f53f13941bbe84829c368c8883301a7b853014eb0526
release=0.49.0-1.kait2en.4.g3072d88.fc45
name=punktfunk-kait2en-fedora45-3072d8831a0542c007e075ebb4bf4cb54db45816
state="$HOME/.local/state/punktfunk-kait2en"
conf="$HOME/.config/punktfunk"
units=(punktfunk-host.service punktfunk-web.service punktfunk-scripting.service)
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail 'Run as your desktop user, not root.'
[[ $(rpm -E '%fedora') == 45 && $(uname -m) == x86_64 ]] || fail 'Requires Fedora 45 x86_64.'
command -v dnf5 >/dev/null || fail 'dnf5 is required.'
command -v python3 >/dev/null || fail 'python3 is required.'
mkdir -p "$state"
chmod 700 "$state"

idle() {
    if systemctl --user is-active --quiet punktfunk-host.service; then
        punktfunk-host ctl sessions | grep -Eq '^sessions[[:space:]]+0[[:space:]]*$' ||
            fail 'Disconnect all streaming clients first.'
    fi
}
stop_units() { systemctl --user stop "${units[@]}"; }
start_units() {
    local list=$1
    mapfile -t running < "$list"
    systemctl --user daemon-reload
    if (( ${#running[@]} )); then systemctl --user start "${running[@]}"; fi
}
restore_config() {
    local dir=$1 f
    for f in host.env hooks.json; do
        if [[ -f "$dir/$f" ]]; then
            cp -a "$dir/$f" "$conf/$f"
        elif [[ -f "$dir/$f.absent" ]]; then
            rm -f "$conf/$f"
        fi
    done
}
if [[ ${1:-} == --rollback ]]; then
    dir=$(realpath "${2:?Specify the backup directory printed by the installer}")
    [[ "$dir" == "$state"/backup-* && -f "$dir/active-units" && -d "$dir/official-rpms" ]] ||
        fail 'Invalid rollback directory.'
    shopt -s nullglob
    old=("$dir"/official-rpms/*.rpm)
    (( ${#old[@]} >= 5 )) || fail 'Rollback RPM set is incomplete.'
    idle
    sudo -v
    stop_units
    trap 'start_units "$dir/active-units" || true' EXIT
    sudo dnf5 --disable-repo=punktfunk --setopt=install_weak_deps=False install "${old[@]}"
    restore_config "$dir"
    start_units "$dir/active-units"
    trap - EXIT
    rpm -q punktfunk
    echo 'Official RPMs and original hook/config restored.'
    exit
fi

idle
mkdir -p "$state/artifacts" "$conf"
zip="$state/artifacts/$name.zip"
if [[ -n ${1:-} ]]; then
    zip=$(realpath "$1")
elif [[ ! -f "$zip" ]]; then
    if [[ -f "$HOME/Downloads/$name.zip" ]]; then
        zip="$HOME/Downloads/$name.zip"
    elif command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
        gh api "repos/$repo/actions/artifacts/$artifact/zip" > "$zip.partial" ||
            fail 'GitHub CLI download failed; download the ZIP in your browser and pass its path.'
        mv "$zip.partial" "$zip"
    else
        fail "Download https://github.com/$repo/actions/runs/49688609191/artifacts/$artifact then run this script with the ZIP path."
    fi
fi
[[ -f "$zip" ]] || fail "ZIP not found: $zip"
printf '%s  %s\n' "$digest" "$zip" | sha256sum -c -
pkgs="$state/artifacts/$name"
mkdir -p "$pkgs"
python3 - "$zip" "$pkgs" <<'PY'
import pathlib, sys, zipfile
archive, dest = sys.argv[1:]
with zipfile.ZipFile(archive) as z:
    for member in z.infolist():
        p = pathlib.PurePosixPath(member.filename)
        if member.is_dir():
            continue
        if len(p.parts) != 1 or p.name != member.filename:
            raise SystemExit("Unexpected archive path: " + member.filename)
        if not (p.name.endswith(".rpm") or p.name in ("SHA256SUMS", "PACKAGES.txt")):
            raise SystemExit("Unexpected archive member: " + p.name)
        (pathlib.Path(dest) / p.name).write_bytes(z.read(member))
PY
(cd "$pkgs"; sha256sum -c SHA256SUMS)

# Only update the installed host stack; do not add the desktop client.
packages=(punktfunk punktfunk-seats punktfunk-web punktfunk-scripting punktfunk-bun)
if rpm -q punktfunk-client >/dev/null 2>&1; then packages+=(punktfunk-client); fi
dir=$(mktemp -d "$state/backup-$(date +%Y%m%d-%H%M%S)-XXXXXX")
mkdir "$dir/official-rpms" "$dir/archived-hook"
for f in host.env hooks.json; do
    if [[ -f "$conf/$f" ]]; then cp -a "$conf/$f" "$dir/$f"; else touch "$dir/$f.absent"; fi
done
for u in "${units[@]}"; do
    if systemctl --user is-active --quiet "$u"; then echo "$u"; fi
done > "$dir/active-units"
new=()
missing=()
for pkg in "${packages[@]}"; do
    installed=$(rpm -q --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$pkg") ||
        fail "Expected installed package: $pkg"
    [[ "$installed" != *kait2en* ]] || fail 'A custom build is already installed; do not overwrite the original rollback baseline.'
    echo "$installed" >> "$dir/original-packages.txt"
    file="$pkgs/$pkg-$release.x86_64.rpm"
    [[ -f "$file" && $(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "$file") == "$pkg-$release.x86_64" ]] ||
        fail "Unexpected/missing RPM: $file"
    new+=("$file")
    # Reuse earlier verified downloads before contacting the official repo.
    cached=$(find "$state" -type f -path "*/official-rpms/$installed.rpm" -print -quit)
    if [[ -n "$cached" && $(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "$cached") == "$installed" ]]; then
        cp -a "$cached" "$dir/official-rpms/"
    else
        missing+=("$installed")
    fi
done
if (( ${#missing[@]} )); then
    dnf5 download --from-repo=punktfunk --destdir="$dir/official-rpms" "${missing[@]}" ||
        fail 'Cannot fetch exact official rollback RPMs. No installed packages have been changed.'
fi
while IFS= read -r installed; do
    f="$dir/official-rpms/$installed.rpm"
    [[ -f "$f" && $(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "$f") == "$installed" ]] ||
        fail "Rollback RPM missing: $installed"
    rpmkeys --checksig "$f" || fail "Official RPM signature check failed: $installed"
done < "$dir/original-packages.txt"
echo "Backup/rollback directory: $dir"
printf 'Rollback: bash %q --rollback %q\n' "$0" "$dir"

# Validate and prepare the replacement files without touching live settings.
python3 - "$conf" "$dir" "$HOME/.local/bin/punktfunk-headless-fix" <<'PY'
import json, pathlib, re, shlex, sys
conf, backup, target = map(pathlib.Path, sys.argv[1:])
p = conf / "hooks.json"
if p.exists():
    data = json.loads(p.read_text())
    if not isinstance(data.get("hooks"), list):
        raise SystemExit("Unexpected hooks.json format")
    kept = []
    count = 0
    for hook in data["hooks"]:
        run = hook.get("run") or ""
        if str(target) in run:
            if shlex.split(run) != [str(target)] or hook.get("webhook"):
                raise SystemExit("Nonstandard headless hook; disable it manually before installing.")
            count += 1
        else:
            kept.append(hook)
    data["hooks"] = kept
    (backup / "hooks.new").write_text(json.dumps(data, indent=2) + "\n")
    print(f"Temporary headless hook entries to remove: {count}")
p = conf / "host.env"
lines = p.read_text().splitlines() if p.exists() else []
lines = [line for line in lines if not re.match(r"^\s*(?:export\s+)?PUNKTFUNK_MUTTER_HEADLESS_POWER_CYCLE\s*=", line)]
lines += ["", "# KaiT2en native Mutter headless test (build 4)", "PUNKTFUNK_MUTTER_HEADLESS_POWER_CYCLE=1"]
(backup / "host.new").write_text("\n".join(lines) + "\n")
PY
sudo -v
idle
stop_units
trap 'echo "Install interrupted. Backup: $dir" >&2; start_units "$dir/active-units" || true' EXIT

# Local CI RPMs are unsigned; the pinned artifact digest and SHA256SUMS were verified above.
# Limit the signature exception to this transaction. Do not change global DNF policy.
sudo dnf5 --disable-repo=punktfunk --setopt=install_weak_deps=False \
    --setopt=localpkg_gpgcheck=False install "${new[@]}"

if [[ -f "$dir/hooks.new" ]]; then install -m 600 "$dir/hooks.new" "$conf/hooks.json"; fi
install -m 600 "$dir/host.new" "$conf/host.env"
# Preserve the actual fallback script; archive only our obsolete debug copies and log.
for f in "$HOME/.local/bin/punktfunk-headless-fix.pre-debug.bak" \
         "$HOME/.local/bin/punktfunk-headless-fix.pre-usb-fix.bak" \
         "$HOME/.local/state/punktfunk-headless-debug.log"; do
    if [[ -f "$f" ]]; then mv "$f" "$dir/archived-hook/"; fi
done
# The transient recovery units are no longer needed. Leave unrelated timers untouched.
while read -r unit _; do
    [[ "$unit" == punktfunk-panel-recovery*.timer ]] || continue
    systemctl --user stop "$unit" || true
done < <(systemctl --user list-units --all --type=timer --no-legend --plain)
start_units "$dir/active-units"
trap - EXIT

echo '===== Installed versions ====='
rpm -q "${packages[@]}"
echo '===== Host ====='
systemctl --user is-active punktfunk-host.service
pid=$(systemctl --user show -p MainPID --value punktfunk-host.service)
tr '\0' '\n' < "/proc/$pid/environ" | grep -x 'PUNKTFUNK_MUTTER_HEADLESS_POWER_CYCLE=1'
punktfunk-host ctl sessions
printf 'Rollback: bash %q --rollback %q\n' "$0" "$dir"
echo 'Ready for a single-client Only screen test.'
