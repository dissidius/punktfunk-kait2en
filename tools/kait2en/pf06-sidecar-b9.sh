#!/usr/bin/env bash
# PF06 B9 uses the shared B8/B9 harness pinned to this source revision.
set -Eeuo pipefail
umask 077
[[ $EUID != 0 && $# == 0 ]] || { echo "Run without sudo or arguments." >&2; exit 1; }
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/bfb86718fe223f49ca12bea70c1fd854096675e6
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b9-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}"
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    local digest
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B9 downloading and checking the diagnostic sources..."
fetch_source tools/kait2en/pf06-sidecar-b8.sh \
    21399c8bd4286c933f539fa5866a0ef384d89680c06359d8ef14989cddcece11
fetch_source tools/kait2en/pf06-v4l2-sidecar-b8.c \
    9eceb8f0e84b9d725d5caa3a028f373d1ad90901dcaaa841b2cfd42f5ff0ead4
fetch_source crates/host/pf-encode/src/enc/linux/t2_sidecar_native.c \
    99a390c87e51b60de77f0ec822faaa73f61de804ca86b519f29101d78b3caf10
bash "$work/pf06-sidecar-b8.sh" --b9
