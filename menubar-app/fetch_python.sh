#!/bin/bash
# Downloads the pinned standalone CPython (python-build-standalone, PSF license) into vendor/python.
# The archive is verified against a pinned SHA-256 before extraction; nothing is executed here.
set -euo pipefail
cd "$(dirname "$0")"
[ -x vendor/python/bin/python3 ] && exit 0
TAG=20261215
NAME="cpython-3.12.16+${TAG}-aarch64-apple-darwin-install_only.tar.gz"
SHA=8f49cf65aeaf5f9e412ba809c8fd298bdd062e51995dcbe68fc566d70495ead4
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
curl -fsSL -o "$T/py.tar.gz" "https://github.com/astral-sh/python-build-standalone/releases/download/${TAG}/${NAME//+/%2B}"
[ "$(shasum -a 256 "$T/py.tar.gz" | cut -d' ' -f1)" = "$SHA" ] || { echo "SHA-256 mismatch, aborting" >&2; exit 1; }
mkdir -p "$T/x" vendor && tar -xzf "$T/py.tar.gz" -C "$T/x"
rm -rf vendor/python && mv "$T/x/python" vendor/python
echo "Python ready: vendor/python"
