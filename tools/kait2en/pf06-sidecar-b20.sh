#!/usr/bin/env bash
# B20 remains an isolated temporary-module experiment.
set -Eeuo pipefail
umask 077
if (( EUID == 0 || $# > 1 )); then
    echo "Run as your desktop user with --build-only or --temporary-module." >&2
    exit 1
fi
case ${1:---build-only} in
    --build-only|--temporary-module) mode=${1:---build-only};;
    *) echo "Usage: $0 [--build-only|--temporary-module]" >&2; exit 1;;
esac
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/30ee1c1d5b1565262e24b84dbb5170ce434f9b61
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b20-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B20 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-b20-harness.sh \
    aefd61ba6adda4b8db5dc475153e201bb7fb414b5b4528c962b7a2ec471c8235
fetch_source tools/kait2en/pf06-b18-module.sh \
    3baa6fb171c8613c1406fd5894ffefdcf41611a51fb6ee46c99d6f0bc49a0029
fetch_source tools/kait2en/pf06-b18-ratelimit.patch \
    a4cdb49c9499d571704f1dc5720aa22332af0e61a1b8da67e1008958c8b97bfe
fetch_source tools/kait2en/pf06-b20-report.py \
    19838d05f6f46757e0eb618df4af0f82742e866581c4a5874a2a4c8f931ab4c3
fetch_source tools/kait2en/pf06-v4l2-sidecar-b20.c \
    5bba177babc48a85a801508b8b1f5b83548c3100e72b92087447596149dc4ecd
fetch_source crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c \
    99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
fetch_source tools/kait2en/pf06-b10-sidecar.patch \
    4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f
fetch_source tools/kait2en/pf06-b13-sidecar.patch \
    949164c5bbd87f44fd826894908b7ed1262143542a40a2ee156e5800178c58a6
fetch_source tools/kait2en/pf06-b14-sidecar.patch \
    97f15cf97f953c2509e75e5f7d38409649717c0983ff0c543a8f5e0208cc1fe0
fetch_source tools/kait2en/pf06-b16-trace.sh \
    ba6535baece514c7294e341428cbef542a823cf11e029b20a3ac451307e077b1
bash "$work/pf06-b20-harness.sh" "$mode"
