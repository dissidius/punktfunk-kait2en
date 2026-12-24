#!/usr/bin/env bash
# B22 remains an isolated temporary-module experiment.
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
base=https://raw.githubusercontent.com/dissidius/punktfunk-kait2en/2a81650aa37874e50d57378b8c4a716af0d86741
mkdir -p "$HOME/Downloads"
work=$(mktemp -d "$HOME/Downloads/.pf06-b22-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fetch_source() {
    local path=$1 expected=$2 dest="$work/${1##*/}" digest
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -fsSL "$base/$path" -o "$dest"
    digest=$(sha256sum < "$dest")
    [[ ${digest%% *} == "$expected" ]] || { echo "Checksum mismatch for $path" >&2; exit 1; }
}
echo "PF06 B22 revision 1 checking the pinned diagnostic sources..."
fetch_source tools/kait2en/pf06-b22-harness.sh \
    dbc7e86eb54dd622f892964ca190f3d8a2603b7841c033fe2203f7b53d05a1be
fetch_source tools/kait2en/pf06-b22-module.sh \
    14f6e6d9c3b71398716d2bf250404cfbce808d329ee1b9a5171d3538615da94f
fetch_source tools/kait2en/pf06-b22-empty.patch \
    0a16b3416c0662cab63d0d6d6a902b09f8e24b628a9cce0bff7aa305c2174035
fetch_source tools/kait2en/pf06-b22-validate.py \
    152f81a97e16d11c431a38d786da0922aafbaa802ee66c73e67f73da3cadcb44
fetch_source tools/kait2en/pf06-b22-quality.c \
    5f96b60e25d69fe568de8d6cc4b06ae928b13ab5d60a202228510c75660b9093
fetch_source tools/kait2en/pf06-v4l2-sidecar-b22.c \
    bf5a8c757fe3a9102727667c148d971a02aed3a8349539a92879b13455b69b5a
fetch_source tools/kait2en/pf06-t2-sidecar-native-b22.c \
    12461f7865cb8d0237ec2cfd0e703aaf7d5bb8f7334ecb2375d9c9f9fb55575a
fetch_source tools/kait2en/pf06-b18-ratelimit.patch \
    a4cdb49c9499d571704f1dc5720aa22332af0e61a1b8da67e1008958c8b97bfe
fetch_source tools/kait2en/pf06-b10-sidecar.patch \
    4084f81a9d452c1be25c93c1cf506f2d7ab6217700134a55549fa8c2c03e7e9f
fetch_source tools/kait2en/pf06-b13-sidecar.patch \
    949164c5bbd87f44fd826894908b7ed1262143542a40a2ee156e5800178c58a6
fetch_source tools/kait2en/pf06-b14-sidecar.patch \
    97f15cf97f953c2509e75e5f7d38409649717c0983ff0c543a8f5e0208cc1fe0
fetch_source tools/kait2en/pf06-b16-trace.sh \
    ba6535baece514c7294e341428cbef542a823cf11e029b20a3ac451307e077b1
bash "$work/pf06-b22-harness.sh" "$mode"
