#!/usr/bin/env bash
# PF06 B13 defaults to an unprivileged build check.
set -Eeuo pipefail
umask 077
if (( EUID == 0 || $# > 1 )); then
    echo "Run as your desktop user with --build-only or --temporary-module." >&2
    exit 1
fi
case ${1:---build-only} in
    --build-only) mode=--b13-build-only;;
    --temporary-module) mode=--b13-temporary-module;;
    *) echo "Usage: $0 [--build-only|--temporary-module]" >&2; exit 1;;
esac
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/e852c1fe162f01f8a5d42357b50ef996a8c30b84
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b13-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B13 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-sidecar-b8.sh \
    0255b6149aec2af8d827631a2c9a8bbfafea60d92de7c07c02e12a1c25ead2e3
fetch_source tools/kait2en/pf06-v4l2-sidecar-b8.c \
    3d2762dbc1d9acfcd1c72a2f11e1df80ab0fead55dec1a5aab5dece9b28e019a
fetch_source crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c \
    99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
fetch_source tools/kait2en/pf06-b10-module.sh \
    5620465da08f3c0a8be0afce6d6bf9c2b5c39920e293f46837e87e014a4dce5c
fetch_source tools/kait2en/pf06-b10-sidecar.patch \
    4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f
fetch_source tools/kait2en/pf06-b13-sidecar.patch \
    949164c5bbd87f44fd826894908b7ed1262143542a40a2ee156e5800178c58a6
fetch_source tools/kait2en/pf06-b10-report.py \
    e0caca06c9d20cac63c51b6f8c528a41b8cd33c137b3576e8ec83e86a4e06605
bash "$work/pf06-sidecar-b8.sh" "$mode"
