#!/usr/bin/env bash
# PF06 B16 defaults to an unprivileged build check.
set -Eeuo pipefail
umask 077
if (( EUID == 0 || $# > 1 )); then
    echo "Run as your desktop user with --build-only or --temporary-module." >&2
    exit 1
fi
case ${1:---build-only} in
    --build-only) mode=--b16-build-only;;
    --temporary-module) mode=--b16-temporary-module;;
    *) echo "Usage: $0 [--build-only|--temporary-module]" >&2; exit 1;;
esac
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/8437b910a119231ca6a2e48e7d7c4aa76386a1a8
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b16-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B16 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-sidecar-b8.sh \
    aff24cd101bf5e66f7bbefa43419368b13731b23aa509c4bbbd545756a9677fb
fetch_source tools/kait2en/pf06-v4l2-sidecar-b8.c \
    e2ba907c74df4e91176acd897adb3df2978674c46b5e509940e6b50152b571dc
fetch_source crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c \
    99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
fetch_source tools/kait2en/pf06-b10-module.sh \
    1fb6c2c9f0e3049de2a867ee53df778e105773b81aea727e761cc67c5843fbf5
fetch_source tools/kait2en/pf06-b10-sidecar.patch \
    4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f
fetch_source tools/kait2en/pf06-b13-sidecar.patch \
    949164c5bbd87f44fd826894908b7ed1262143542a40a2ee156e5800178c58a6
fetch_source tools/kait2en/pf06-b14-sidecar.patch \
    97f15cf97f953c2509e75e5f7d38409649717c0983ff0c543a8f5e0208cc1fe0
fetch_source tools/kait2en/pf06-b10-report.py \
    217a3f20ac68e6221ce1e7524aebbb253863e7782657039d0f73610278e1ad24
fetch_source tools/kait2en/pf06-b16-trace.sh \
    ba6535baece514c7294e341428cbef542a823cf11e029b20a3ac451307e077b1
bash "$work/pf06-sidecar-b8.sh" "$mode"
