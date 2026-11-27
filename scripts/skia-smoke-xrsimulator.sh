#!/bin/sh
# Links tests/skia-smoke against the arm64-xrsimulator install and, if a
# visionOS simulator is booted, runs it there.
#
# Usage: scripts/skia-smoke-xrsimulator.sh [simulator-udid]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PREFIX=$ROOT/build/vcpkg_installed-xrsimulator/arm64-xrsimulator
OUT=$ROOT/build/skia-smoke
mkdir -p "$OUT"

ABSL=$(ls "$PREFIX/lib" | sed -n 's/^lib\(absl_.*\)\.a$/-l\1/p')

# shellcheck disable=SC2086
xcrun --sdk xrsimulator clang++ -std=c++20 -fobjc-arc \
    --target=arm64-apple-xros26.0-simulator \
    -DSK_METAL -DSK_GANESH \
    -I"$PREFIX/include/skia" -I"$PREFIX/include" \
    "$ROOT/tests/skia-smoke/main.mm" -o "$OUT/skia-smoke" \
    -L"$PREFIX/lib" -lskia -lskshaper -lskunicode_icu -lskunicode_core \
    -lharfbuzz -lharfbuzz-subset -licui18n -licuuc -licudata -lexpat -lz \
    $ABSL \
    -framework Metal -framework Foundation -framework CoreText \
    -framework CoreGraphics -framework CoreFoundation -framework ImageIO \
    -framework UIKit
codesign -s - -f "$OUT/skia-smoke" >/dev/null 2>&1
vtool -show-build "$OUT/skia-smoke" | grep -E 'platform|minos'

UDID=${1:-$(xcrun simctl list devices booted | sed -n 's/.*Apple Vision Pro (\([0-9A-F-]*\)) (Booted).*/\1/p' | head -1)}
if [ -z "$UDID" ]; then
    echo "linked; no booted visionOS simulator, so not run"
    exit 0
fi
xcrun simctl spawn "$UDID" "$OUT/skia-smoke"
