#!/usr/bin/env bash
# PF06 B14 defaults to an unprivileged build check.
set -Eeuo pipefail
umask 077
if (( EUID == 0 || $# > 1 )); then
    echo "Run as your desktop user with --build-only or --temporary-module." >&2
    exit 1
fi
case ${1:---build-only} in
    --build-only) mode=--b14-build-only;;
    --temporary-module) mode=--b14-temporary-module;;
    *) echo "Usage: $0 [--build-only|--temporary-module]" >&2; exit 1;;
esac
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/2f00b25f848abfaa8774d573c0c18926149368e4
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b14-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B14 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-sidecar-b8.sh \
    3e418d8d02c21b7bdfcb3c221b0a95d03b69e2aa2347641e974f3bd1712b604b
fetch_source tools/kait2en/pf06-v4l2-sidecar-b8.c \
    430b854ced6f61d0d3d7b40adb1d52c4a272128899a536556f5daec23021b44c
fetch_source crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c \
    99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
fetch_source tools/kait2en/pf06-b10-module.sh \
    9ea39e7ad46d7ebb0ba06881bdedcf68bc6f86534be72f4bd0be5472da46b490
fetch_source tools/kait2en/pf06-b10-sidecar.patch \
    4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f
fetch_source tools/kait2en/pf06-b13-sidecar.patch \
    949164c5bbd87f44fd826894908b7ed1262143542a40a2ee156e5800178c58a6
fetch_source tools/kait2en/pf06-b14-sidecar.patch \
    97f15cf97f953c2509e75e5f7d38409649717c0983ff0c543a8f5e0208cc1fe0
fetch_source tools/kait2en/pf06-b10-report.py \
    104821ea87fa9d76f111ffd6d34b4335fddb45b8894889f0f0ea7f536af705e5
bash "$work/pf06-sidecar-b8.sh" "$mode"
