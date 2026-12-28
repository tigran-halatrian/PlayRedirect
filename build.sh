#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
output="${1:-$root/build/PlayRedirect.app}"
archs=()
for arch in ${ARCHS:-$(uname -m)}; do
    case "$arch" in arm64|x86_64) archs+=(-arch "$arch");; *) exit 2;; esac
done
mkdir -p "$output/Contents/MacOS" "$output/Contents/Resources"
cp "$root/Sources/Info.plist" "$output/Contents/Info.plist"
ditto "$root/Resources" "$output/Contents/Resources"
/usr/bin/xcrun clang "${archs[@]}" -mmacosx-version-min=13.0 \
    -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -Wno-unused-parameter \
    -framework Cocoa -framework ApplicationServices -framework UniformTypeIdentifiers \
    "$root/Sources/main.m" "$root/Sources/PlayerControl.m" "$root/Sources/Settings.m" \
    -o "$output/Contents/MacOS/PlayRedirect"
/usr/bin/codesign --force --sign "${SIGN_IDENTITY:--}" "$output"
/usr/bin/codesign --verify --strict "$output"
