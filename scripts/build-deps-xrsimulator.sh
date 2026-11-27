#!/bin/sh
# Builds Ladybird's vcpkg dependencies for the visionOS simulator (arm64).
#
# Usage: scripts/build-deps-xrsimulator.sh [port ...]
#   default ports: skia
#   e.g.          scripts/build-deps-xrsimulator.sh skia 'harfbuzz[icu]' icu libjpeg-turbo
#   A port may name features as port[a,b]; skia always gets Ladybird's set.
#   ALLOW_UNSUPPORTED=1 passes --allow-unsupported, for ports whose
#   "supports" expression does not list visionOS yet.
#
# Reproduces from a clean checkout: fetches upstream at the pinned commit if
# missing, bootstraps vcpkg at the baseline Ladybird's vcpkg.json names, copies
# Ladybird's overlay ports into build/ and applies patches/vcpkg-overlay/ to
# the copy (upstream files are never edited in place), then installs into
# build/vcpkg_installed-xrsimulator/.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
LADYBIRD=$ROOT/third_party/ladybird
PIN=30f24c932e5b0e45f13a39482ac89a4dc1e29ec1
BUILD=$ROOT/build
VCPKG_DIR=$BUILD/vcpkg
OVERLAY=$BUILD/overlay-ports
MANIFEST=$BUILD/manifest-xrsimulator
INSTALLED=$BUILD/vcpkg_installed-xrsimulator
TRIPLET=arm64-xrsimulator

if [ $# -eq 0 ]; then
    set -- skia
fi

# 1. Upstream at the pin.
if [ ! -d "$LADYBIRD/.git" ]; then
    git clone --filter=blob:none https://github.com/LadybirdBrowser/ladybird "$LADYBIRD"
fi
if [ "$(git -C "$LADYBIRD" rev-parse HEAD)" != "$PIN" ]; then
    git -C "$LADYBIRD" checkout -q "$PIN"
fi

# 2. vcpkg at Ladybird's baseline (what Meta/Utils/build_vcpkg.py does).
BASELINE=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["builtin-baseline"])' "$LADYBIRD/vcpkg.json")
mkdir -p "$BUILD"
if [ ! -d "$VCPKG_DIR/.git" ]; then
    git clone https://github.com/microsoft/vcpkg.git "$VCPKG_DIR"
fi
if [ "$(git -C "$VCPKG_DIR" rev-parse HEAD)" != "$BASELINE" ] || [ ! -x "$VCPKG_DIR/vcpkg" ]; then
    git -C "$VCPKG_DIR" fetch -q origin
    git -C "$VCPKG_DIR" checkout -q "$BASELINE"
    "$VCPKG_DIR/bootstrap-vcpkg.sh" -disableMetrics
fi

# 3. Overlay ports: a fresh copy of upstream's, plus this repo's patches.
# Patches are written against the upstream tree (a/Meta/CMake/vcpkg/
# overlay-ports/...), so -p5 strips them down to the port directory.
rm -rf "$OVERLAY"
cp -R "$LADYBIRD/Meta/CMake/vcpkg/overlay-ports" "$OVERLAY"
for p in "$ROOT"/patches/vcpkg-overlay/*.patch; do
    [ -e "$p" ] || continue
    echo "applying $(basename "$p")"
    patch -s -p5 -d "$OVERLAY" < "$p"
done

# 4. A manifest with Ladybird's baseline and version overrides, listing only
# the requested ports. skia takes the features Ladybird uses on macOS, minus
# fontconfig (CoreText is the font backend on Apple's mobile platforms).
mkdir -p "$MANIFEST"
python3 - "$LADYBIRD/vcpkg.json" "$MANIFEST/vcpkg.json" "$@" <<'EOF'
import json, sys
upstream = json.load(open(sys.argv[1]))
deps = []
for name in sys.argv[3:]:
    if name == "skia":
        deps.append({"name": "skia", "default-features": False,
                     "features": ["metal", "harfbuzz", "icu"]})
    elif "[" in name:
        port, feats = name.rstrip("]").split("[", 1)
        deps.append({"name": port, "default-features": False,
                     "features": [f for f in feats.split(",") if f]})
    else:
        deps.append(name)
manifest = {
    "name": "ladybird-avp-deps",
    "version-string": "0",
    "builtin-baseline": upstream["builtin-baseline"],
    "dependencies": deps,
    "overrides": upstream.get("overrides", []),
}
json.dump(manifest, open(sys.argv[2], "w"), indent=2)
EOF

# 5. Install. Host tools (gn and friends) build for the Mac.
export VCPKG_ROOT="$VCPKG_DIR"
export VCPKG_DISABLE_METRICS=1
EXTRA=
if [ "${ALLOW_UNSUPPORTED:-0}" = 1 ]; then
    EXTRA=--allow-unsupported
fi
exec "$VCPKG_DIR/vcpkg" install $EXTRA \
    --x-manifest-root="$MANIFEST" \
    --x-install-root="$INSTALLED" \
    --overlay-ports="$OVERLAY" \
    --overlay-triplets="$ROOT/vcpkg/triplets" \
    --triplet="$TRIPLET" \
    --host-triplet=arm64-osx \
    --no-print-usage
