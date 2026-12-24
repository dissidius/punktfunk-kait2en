#!/usr/bin/env bash
# PF06 B15 defaults to an unprivileged build check.
set -Eeuo pipefail
umask 077
if (( EUID == 0 || $# > 1 )); then
    echo "Run as your desktop user with --build-only or --temporary-module." >&2
    exit 1
fi
case ${1:---build-only} in
    --build-only) mode=--b15-build-only;;
    --temporary-module) mode=--b15-temporary-module;;
    *) echo "Usage: $0 [--build-only|--temporary-module]" >&2; exit 1;;
esac
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/a283a3806fda9de9c4b34ed5493fa787c9e3eeac
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b15-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B15 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-sidecar-b8.sh \
    8f8f9ceaa0d69d9917fa4efb641d82d6bc068ef9c8f734ce28ae91cabfc9d34c
fetch_source tools/kait2en/pf06-v4l2-sidecar-b8.c \
    2020ed09944a7c1a295a02f7a5e855f28d9702af4747d7663ba75c10b643dffc
fetch_source crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c \
    99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
fetch_source tools/kait2en/pf06-b10-module.sh \
    3fa2d567086aaf39cfd9346e3262cf28bfbbaf33a0a15a600638d345280557f8
fetch_source tools/kait2en/pf06-b10-sidecar.patch \
    4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f
fetch_source tools/kait2en/pf06-b13-sidecar.patch \
    949164c5bbd87f44fd826894908b7ed1262143542a40a2ee156e5800178c58a6
fetch_source tools/kait2en/pf06-b14-sidecar.patch \
    97f15cf97f953c2509e75e5f7d38409649717c0983ff0c543a8f5e0208cc1fe0
fetch_source tools/kait2en/pf06-b10-report.py \
    adb3c3b9dd69a95a7302e82f631843aab02e7c3fce282c3d2d807bb982c662c8
bash "$work/pf06-sidecar-b8.sh" "$mode"
