#!/bin/sh
# Links tests/angle-smoke against the arm64-xrsimulator install and, if a
# visionOS simulator is booted, runs it there.
#
# Usage: scripts/angle-smoke-xrsimulator.sh [simulator-udid]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PREFIX=$ROOT/build/vcpkg_installed-xrsimulator/arm64-xrsimulator
OUT=$ROOT/build/angle-smoke
mkdir -p "$OUT"

# The archives are static, so KHRONOS_STATIC keeps the headers from marking
# the entry points dllimport-style; the link line is the one
# unofficial-angle-targets.cmake exports.
xcrun --sdk xrsimulator clang++ -std=c++20 \
    --target=arm64-apple-xros26.0-simulator \
    -DKHRONOS_STATIC -I"$PREFIX/include" \
    "$ROOT/tests/angle-smoke/main.mm" -o "$OUT/angle-smoke" \
    -L"$PREFIX/lib" -lEGL_angle -lGLESv2_angle "$PREFIX/lib/ANGLE.a" -lz \
    -framework CoreGraphics -framework Foundation -framework IOSurface \
    -framework QuartzCore -framework Metal
codesign -s - -f "$OUT/angle-smoke" >/dev/null 2>&1
vtool -show-build "$OUT/angle-smoke" | grep -E 'platform|minos'

UDID=${1:-$(xcrun simctl list devices booted | sed -n 's/.*Apple Vision Pro (\([0-9A-F-]*\)) (Booted).*/\1/p' | head -1)}
if [ -z "$UDID" ]; then
    echo "linked; no booted visionOS simulator, so not run"
    exit 0
fi
xcrun simctl spawn "$UDID" "$OUT/angle-smoke"
