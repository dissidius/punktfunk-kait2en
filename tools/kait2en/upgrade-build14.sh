#!/usr/bin/env bash
# Upgrade build 13 to build 14 for PF-05 Intel HEVC geometry, VBV and GOP diagnostics; retain rollback.
set -Eeuo pipefail
umask 077
repo=dissidius/punktfunk-kait2en
state="$HOME/.local/state/punktfunk-kait2en"
conf="$HOME/.config/punktfunk"
oldsha=a9accb0c5fd81a40ba13c2d5751509e2d796a729
newsha=98c3fd4a94ff632f43c5ba8fb7383cbb4f15c773
old_digest=ffbcba3b7bed8b63741607a5457866fad85c642e89311a4880082515803ea21b
run_id=50897958674
oldrel=0.49.0-1.kait2en.13.ga9accb0.fc45
newrel=0.49.0-1.kait2en.14.g98c3fd4.fc45

units=(punktfunk-host.service punktfunk-web.service punktfunk-scripting.service)
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail 'Run as your desktop user, not root.'
[[ $(rpm -E '%fedora') == 45 && $(uname -m) == x86_64 ]] || fail 'Requires Fedora 45 x86_64.'
for cmd in dnf5 python3 sha256sum flock; do command -v "$cmd" >/dev/null || fail "Missing $cmd"; done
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
    for ((i=0;i<30;i++)); do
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
if [[ ${1:-} == --test ]]; then
    # No package, persistent environment, service or GPU policy changes.
    idle
    for pkg in "${packages[@]}"; do
        [[ $(rpm -q --qf '%{VERSION}-%{RELEASE}' "$pkg") == "$newrel" ]] ||
            fail "Expected Build 14 for diagnostic: $pkg"
    done
    intel=$(readlink -e /dev/dri/by-path/pci-0000:00:02.0-render) || fail "Intel PCI render node not found."
    amd=$(readlink -e /dev/dri/by-path/pci-0000:03:00.0-render) || fail "AMD PCI render node not found."
    [[ -c "$intel" && $(cat "/sys/class/drm/${intel##*/}/device/vendor") == 0x8086 ]] || fail "Intel render node verification failed."
    [[ -c "$amd" && $(cat "/sys/class/drm/${amd##*/}/device/vendor") == 0x1002 ]] || fail "AMD render node verification failed."
    command -v tar >/dev/null || fail "Missing tar"
    logdir=$(mktemp -d "$HOME/Downloads/PF05-build14-$(date +%Y%m%d-%H%M%S)-XXXXXX")
    exec 3>&1 4>&2
    exec > >(tee "$logdir/results.log") 2>&1
    tee_pid=$!
    archive_logs() {
        local status=$? archive="${logdir}.tar.gz"
        trap - EXIT INT TERM
        set +e
        exec 1>&3 2>&4 3>&- 4>&-
        wait "$tee_pid" || { echo "Warning: failed to finish results.log" >&2; (( status != 0 )) || status=1; }
        if tar -C "$(dirname "$logdir")" -czf "$archive.partial" "$(basename "$logdir")" && mv "$archive.partial" "$archive"; then
            printf 'Upload: %s\n' "$archive"
        else
            rm -f "$archive.partial"
            echo "Archive creation failed; logs remain in $logdir" >&2
            (( status != 0 )) || status=1
        fi
        exit "$status"
    }
    trap archive_logs EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    echo "===== PF-05 BUILD 14: $(date -Is) ====="
    uname -r
    rpm -q "${packages[@]}"
    printf 'Intel: %s\nAMD: %s\n' "$intel" "$amd"
    run_case() {
        local gpu=$1 node=$2 codec=$3 mode=$4 label rc=0
        label="${gpu}-${codec}-${mode}"
        idle
        echo "===== $label ====="
        local -a local_env=(env -u PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET -u PUNKTFUNK_VAAPI_INTEL_HEVC_DIAG)
        if [[ "$gpu" == intel && "$codec" == hevc* ]]; then
            local_env+=(PUNKTFUNK_VAAPI_INTEL_HEVC_PRESET=default)
            if [[ "$mode" != baseline ]]; then local_env+=("PUNKTFUNK_VAAPI_INTEL_HEVC_DIAG=$mode"); fi
        fi
        timeout --kill-after=3s 20s "${local_env[@]}" punktfunk-host vaapi-selftest "$node" "$codec" > "$logdir/$label.log" 2>&1 || rc=$?
        cat "$logdir/$label.log"
        if (( rc == 0 )) && grep -Eq "^PF05: PASS profile=${codec} frames=60( |$)" "$logdir/$label.log"; then
            printf '%s PASS (exit=%s)\n' "$label" "$rc" | tee -a "$logdir/summary.txt"
        else
            printf '%s FAIL/UNCONFIRMED (exit=%s)\n' "$label" "$rc" | tee -a "$logdir/summary.txt"
        fi
    }
    run_case amd "$amd" h264 baseline
    run_case amd "$amd" hevc baseline
    run_case amd "$amd" hevc10 baseline
    run_case intel "$intel" h264 baseline
    # All Intel HEVC cases use the default preset; only the named factor changes.
    for codec in hevc hevc10; do
        for mode in baseline aligned long-vbv gop60 combined; do
            run_case intel "$intel" "$codec" "$mode"
        done
    done
    echo "===== SUMMARY ====="
    cat "$logdir/summary.txt"
    printf 'Full diagnostic log: %s/results.log\n' "$logdir"
    echo "Diagnostic matrix finished; no persistent encoder setting changed."
    exit 0
fi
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
    echo 'Downloading build 13 rollback archive using GitHub CLI.'
    gh api "repos/$repo/actions/artifacts/17460215846/zip" > "$oldzip.partial" ||
        fail 'Build 13 rollback download failed; place the archive in Downloads.'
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
    # Require the exact immutable source commit and successful CI run.
    # Retrieve the artifact digest from the authenticated GitHub API.
    command -v gh >/dev/null && gh auth status >/dev/null 2>&1 ||
        fail "Authenticated GitHub CLI required to verify Build 14's artifact digest."
    run_meta=$(gh api "repos/$repo/actions/runs/$run_id" --jq '[.head_sha,.status,.conclusion,.run_number] | @tsv') ||
        fail "Cannot verify Build 14 workflow."
    IFS=$'\t' read -r head status conclusion number <<< "$run_meta"
    [[ "$head" == "$newsha" && "$status" == completed && "$conclusion" == success && "$number" == 14 ]] ||
        fail "Build 14 CI is not verified successful yet: https://github.com/$repo/actions/runs/$run_id"
    artifact_meta=$(gh api "repos/$repo/actions/runs/$run_id/artifacts" --jq ".artifacts[] | select(.name == \"$newname\" and .expired == false) | [.id,.digest,.workflow_run.head_sha] | @tsv") ||
        fail "Cannot query Build 14 artifact."
    [[ -n "$artifact_meta" && "$artifact_meta" != *$'\n'* ]] || fail "Expected exactly one Build 14 artifact."
    IFS=$'\t' read -r artifact digest artifact_head <<< "$artifact_meta"
    [[ "$artifact" =~ ^[0-9]+$ && "$digest" =~ ^sha256:[0-9a-f]{64}$ && "$artifact_head" == "$newsha" ]] ||
        fail "Build 14 artifact metadata mismatch."
    new_digest=${digest#sha256:}
    if [[ -n ${1:-} ]]; then
        newzip=$(realpath "$1")
    elif [[ ! -f "$newzip" ]]; then
        if [[ -f "$HOME/Downloads/$newname.zip" ]]; then
            newzip="$HOME/Downloads/$newname.zip"
        elif command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
            echo 'Downloading build 14 using GitHub CLI.'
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
for f in 90-kait2en-pf04.conf 91-kait2en-pf04b.conf; do
    dropin="$HOME/.config/systemd/user/punktfunk-host.service.d/$f"
    if [[ -f "$dropin" ]]; then cp -a "$dropin" "$dir/"; fi
done
rpm -q "${packages[@]}" > "$dir/previous-packages.txt"
running=()
for u in "${units[@]}"; do
    if systemctl --user is-active --quiet "$u"; then running+=("$u"); fi
done
printf '%s\n' "${running[@]}" > "$dir/active-units"
echo "Configuration snapshot: $dir"
printf 'Return to build 13: bash %q --rollback\n' "$0"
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
echo '===== SERVICES ====='
systemctl --user is-active "${units[@]}"
echo '===== READY ====='
printf 'Return to build 13: bash %q --rollback\n' "$0"
if [[ "$target" == "$newrel" ]]; then
    echo 'Build 14 installed. Existing display, input and audio configuration preserved. With no active streams, run this same script with --test to compare Intel HEVC alignment, VBV and GOP diagnostics.'
fi
