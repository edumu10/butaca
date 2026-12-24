#!/bin/bash
# Descarga el TVVLCKit oficial de VideoLAN (LGPL 2.1) y comprueba que no esté alterado.
# URL y SHA-256 del podspec oficial de TVVLCKit 3.7.4.
set -euo pipefail
cd "$(dirname "$0")/.."

URL="https://download.videolan.org/cocoapods/prod/TVVLCKit-3.0-20260930-0854.tar.xz"
SHA="07892cae8e59e95a23f1fcf11692f802eae106312aa5ad9782faa2556b2d65d5"

[ -d Vendor/TVVLCKit.xcframework ] && exit 0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
curl -fL --retry 3 -o "$TMP/vlc.tar.xz" "$URL"
echo "$SHA  $TMP/vlc.tar.xz" | shasum -a 256 -c -
tar -xJf "$TMP/vlc.tar.xz" -C "$TMP"
FOUND=$(find "$TMP" -type d -name TVVLCKit.xcframework | head -1)
test -n "$FOUND"
mkdir -p Vendor
mv "$FOUND" Vendor/
