#!/usr/bin/env bash
# PF06 B10 defaults to an unprivileged build check.
set -Eeuo pipefail
umask 077
if (( EUID == 0 || $# > 1 )); then
    echo "Run as your desktop user with --build-only or --temporary-module." >&2
    exit 1
fi
case ${1:---build-only} in
    --build-only) mode=--b10-build-only;;
    --temporary-module) mode=--b10-temporary-module;;
    *) echo "Usage: $0 [--build-only|--temporary-module]" >&2; exit 1;;
esac
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/c85032ff87b9d19d9ee9cc3a6b09defdb5e1fe1c
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b10-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B10 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-sidecar-b8.sh \
    44d435fb4bddb94f10a69613933126f8a61d319493fa4f7c2bb4d7fd145204b1
fetch_source tools/kait2en/pf06-v4l2-sidecar-b8.c \
    9eceb8f0e84b9d725d5caa3a028f373d1ad90901dcaaa841b2cfd42f5ff0ead4
fetch_source crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c \
    99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
fetch_source tools/kait2en/pf06-b10-module.sh \
    d95f9c2044668fafbdce5936afececa959078085acd14c65b7c11ea7c5b96541
fetch_source tools/kait2en/pf06-b10-sidecar.patch \
    4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f
fetch_source tools/kait2en/pf06-b10-report.py \
    81cdafa16a2ab5704abb7af135ff70c1d9d288bd1dcee79f6901b67e9bb4c641
bash "$work/pf06-sidecar-b8.sh" "$mode"
