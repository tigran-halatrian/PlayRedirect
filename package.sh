#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
work="$(mktemp -d "$PWD/build/package.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
folder="$work/PlayRedirect"
mkdir "$folder"
ARCHS="arm64 x86_64" ./build.sh "$folder/PlayRedirect.app"
cp Install.command install.sh README*.md LICENSE "$folder/"
archive="$PWD/build/PlayRedirect-macOS.zip"
(cd "$work" && /usr/bin/zip -Xqr PlayRedirect-macOS.zip PlayRedirect)
mv "$work/PlayRedirect-macOS.zip" "$archive"
(cd build && shasum -a 256 PlayRedirect-macOS.zip > SHA256SUMS)
