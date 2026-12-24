#!/usr/bin/env bash
# PF06 B11 defaults to an unprivileged build check.
set -Eeuo pipefail
umask 077
if (( EUID == 0 || $# > 1 )); then
    echo "Run as your desktop user with --build-only or --temporary-module." >&2
    exit 1
fi
case ${1:---build-only} in
    --build-only) mode=--b11-build-only;;
    --temporary-module) mode=--b11-temporary-module;;
    *) echo "Usage: $0 [--build-only|--temporary-module]" >&2; exit 1;;
esac
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/2a27ea05af2ee17d48679abfae5e3689b218e1e6
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b11-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B11 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-sidecar-b8.sh \
    5fb65c485a4d6c91ea99cb22219ef5d68df1e30b986c602a365260e1115e285f
fetch_source tools/kait2en/pf06-v4l2-sidecar-b8.c \
    45eea0c3fc6f1aff6397a2e173abd53dc5ac1d2f80352acfff678abc9022f515
fetch_source crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c \
    99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
fetch_source tools/kait2en/pf06-b10-module.sh \
    f364f93d492f3b41ae840c9ae6ae71f8db9000d7f8225a740ded191e4beaf718
fetch_source tools/kait2en/pf06-b10-sidecar.patch \
    4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f
fetch_source tools/kait2en/pf06-b10-report.py \
    ea4509b4f70729e7ac10f6512f70093854854493242a079c853691b123e1f503
bash "$work/pf06-sidecar-b8.sh" "$mode"
