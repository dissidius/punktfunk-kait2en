#!/usr/bin/env bash
set -euo pipefail
git config --global --add safe.directory /src
version="$(grep -m1 '^version = "' Cargo.toml | cut -d '"' -f2)"
test -n "$version"
export PF_VERSION="$version"
export PF_RELEASE="1.kait2en.${GITHUB_RUN_NUMBER:-0}.g$(git rev-parse --short HEAD)"
export PF_WITH_WEB=1 PF_WITH_SCRIPTING=1
# Stable in-container build path for compiler-cache keys.
export PF_RPM_TOPDIR=/tmp/kait2en-rpm
trap 'sccache --show-stats || true' EXIT
bash packaging/rpm/build-rpm.sh
cd dist
sha256sum *.rpm > SHA256SUMS
rpm -qp --qf '%{NAME} %{VERSION}-%{RELEASE} %{ARCH}\n' *.rpm > PACKAGES.txt
