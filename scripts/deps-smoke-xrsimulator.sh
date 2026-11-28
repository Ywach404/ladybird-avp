#!/bin/sh
# Links tests/deps-smoke with each library's installed pkg-config link line
# and, if a visionOS simulator is booted, runs it there.
#
# Usage: scripts/deps-smoke-xrsimulator.sh [simulator-udid]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PREFIX=$ROOT/build/vcpkg_installed-xrsimulator/arm64-xrsimulator
OUT=$ROOT/build/deps-smoke
mkdir -p "$OUT"

# Only the installed .pc files: PKG_CONFIG_LIBDIR replaces pkg-config's
# default search path, which on this Mac would include Homebrew's.
MODULES="libcurl openssl libavcodec-ladybird libavutil-ladybird libswresample-ladybird
    sqlite3 sdl3 mimalloc libpsl libwoff2dec libavif simdjson simdutf"
# shellcheck disable=SC2086
CFLAGS=$(PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" pkg-config --cflags $MODULES)
# shellcheck disable=SC2086
LIBS=$(PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" pkg-config --static --libs $MODULES)

# shellcheck disable=SC2086
xcrun --sdk xrsimulator clang++ -std=c++20 \
    --target=arm64-apple-xros26.0-simulator \
    -DCURL_STATICLIB $CFLAGS \
    "$ROOT/tests/deps-smoke/main.cpp" -o "$OUT/deps-smoke" \
    $LIBS
codesign -s - -f "$OUT/deps-smoke" >/dev/null 2>&1
vtool -show-build "$OUT/deps-smoke" | grep -E 'platform|minos'

UDID=${1:-$(xcrun simctl list devices booted | sed -n 's/.*Apple Vision Pro (\([0-9A-F-]*\)) (Booted).*/\1/p' | head -1)}
if [ -z "$UDID" ]; then
    echo "linked; no booted visionOS simulator, so not run"
    exit 0
fi
xcrun simctl spawn "$UDID" "$OUT/deps-smoke"
