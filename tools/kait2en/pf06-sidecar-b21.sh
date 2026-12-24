#!/usr/bin/env bash
# B21 remains an isolated temporary-module experiment.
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
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/9849012abd5d27e64761ef6a994fb20e48cf8483
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b21-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B21 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-b21-harness.sh \
    d0a082b4e4483d384e3d76a341eed00d89e4f21217b4a3199a573dd57677f3be
fetch_source tools/kait2en/pf06-b18-module.sh \
    3baa6fb171c8613c1406fd5894ffefdcf41611a51fb6ee46c99d6f0bc49a0029
fetch_source tools/kait2en/pf06-b18-ratelimit.patch \
    a4cdb49c9499d571704f1dc5720aa22332af0e61a1b8da67e1008958c8b97bfe
fetch_source tools/kait2en/pf06-b21-report.py \
    a80f8a8a51c433779b6b68564440314c04a2ff38301b0ba23725c9e55f3d1624
fetch_source tools/kait2en/pf06-v4l2-sidecar-b21.c \
    d54d6014fb1737dcb67c13ae282b14e3f882c108b39557b68220cf90de4d6ff0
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
bash "$work/pf06-b21-harness.sh" "$mode"
