#!/bin/sh
# Builds Ladybird's vcpkg dependencies for the visionOS simulator (arm64),
# or for the Apple Vision Pro itself with PLATFORM=xros.
#
# Usage: scripts/build-deps-xrsimulator.sh [all | port ...]
#   PLATFORM=xrsimulator (the default) or xros (the device): picks the
#                 triplet (vcpkg/triplets/arm64-<PLATFORM>.cmake) and the
#                 install tree, build/vcpkg_installed-<PLATFORM>. The same
#                 patches serve both; they key on visionOS, not on the
#                 simulator.
#   all (the default): every dependency upstream's vcpkg.json lists for
#                 macOS, with upstream's features, minus SKIPPED below.
#   e.g.          scripts/build-deps-xrsimulator.sh skia 'harfbuzz[icu]' icu
#   A port may name features as port[a,b] (then without default features);
#   skia always gets Ladybird's set.
#   vcpkg runs in manifest mode, so a run removes installed ports it does not
#   list: the tree always holds exactly the last run's set.
#   ALLOW_UNSUPPORTED=1 passes --allow-unsupported, for ports whose
#   "supports" expression does not list visionOS yet.
#   KEEP_GOING=1 passes --keep-going.
#
# Reproduces from a clean checkout: fetches upstream at the pinned commit if
# missing, bootstraps vcpkg at the baseline Ladybird's vcpkg.json names, copies
# Ladybird's overlay ports into build/ and applies patches/vcpkg-overlay/ to
# the copy (upstream files are never edited in place), exports the vcpkg
# ports patches/vcpkg-registry/ fixes and patches those copies, builds GNU
# autotools for the host into build/host-tools, then installs into
# build/vcpkg_installed-<PLATFORM>/. Check the result with
# scripts/check-deps-xrsimulator.sh and the *-smoke-xrsimulator.sh scripts.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
LADYBIRD=$ROOT/third_party/ladybird
PIN=30f24c932e5b0e45f13a39482ac89a4dc1e29ec1
BUILD=$ROOT/build
VCPKG_DIR=$BUILD/vcpkg
OVERLAY=$BUILD/overlay-ports
PLATFORM=${PLATFORM:-xrsimulator}
case $PLATFORM in
    xrsimulator|xros) ;;
    *) echo "error: PLATFORM must be xrsimulator or xros, not $PLATFORM" >&2; exit 1 ;;
esac
MANIFEST=$BUILD/manifest-$PLATFORM
INSTALLED=$BUILD/vcpkg_installed-$PLATFORM
TRIPLET=arm64-$PLATFORM

if [ $# -eq 0 ]; then
    set -- all
fi
# The full set needs it: harfbuzz's coretext feature declares osx only.
if [ "$*" = all ]; then
    ALLOW_UNSUPPORTED=${ALLOW_UNSUPPORTED:-1}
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

# 2b. GNU autotools for the build host. Upstream's macOS instructions
# install them from Homebrew; several ports (libunistring among them) run
# autoreconf. GNU m4 comes first: macOS ships m4 1.4.6, which autoconf 2.72
# rejects. They are built here into build/host-tools instead, so the
# build does not depend on what a given Mac has installed. GNU libtool is
# installed as glibtool, as Homebrew does, so Apple's libtool keeps its name;
# only libtoolize, which autoreconf calls, gets the plain name.
HOST_TOOLS=$BUILD/host-tools
if [ ! -x "$HOST_TOOLS/bin/libtoolize" ]; then
    src=$BUILD/host-tools-src
    rm -rf "$src"
    mkdir -p "$src"
    for spec in \
        m4-1.4.19:63aede5c6d33b6d9b13511cd0be2cac046f2e70fd0a07aa9573a04a82783af96:m4 \
        autoconf-2.72:ba885c1319578d6c94d46e9b0dceb4014caafe2490e437a0dbca3f270a223f5a:autoconf \
        automake-1.17:8920c1fc411e13b90bf704ef9db6f29d540e76d232cb3b2c9f4dc4cc599bd990:automake \
        libtool-2.5.4:f81f5860666b0bc7d84baddefa60d1cb9fa6fceb2398cc3baca6afaa60266675:libtool \
        autoconf-archive-2024.10.16:7bcd5d001916f3a50ed7436f4f700e3d2b1bade3ed803219c592d62502a57363:autoconf-archive
    do
        name=${spec%%:*}
        rest=${spec#*:}
        sum=${rest%%:*}
        dir=${rest#*:}
        curl -sSfL -o "$src/$name.tar.xz" "https://ftpmirror.gnu.org/gnu/$dir/$name.tar.xz"
        echo "$sum  $src/$name.tar.xz" | shasum -a 256 -c -
        tar -xJf "$src/$name.tar.xz" -C "$src"
        extra=
        [ "$dir" = libtool ] && extra=--program-prefix=g
        (cd "$src/$name" && PATH="$HOST_TOOLS/bin:$PATH" ./configure -q --prefix="$HOST_TOOLS" $extra \
            && PATH="$HOST_TOOLS/bin:$PATH" make -s -j8 install >/dev/null)
    done
    ln -sf glibtoolize "$HOST_TOOLS/bin/libtoolize"
    rm -rf "$src"
fi
export PATH="$HOST_TOOLS/bin:$PATH"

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

# 3b. Registry ports that need real fixes. Each patch under
# patches/vcpkg-registry/ is written against the vcpkg tree (a/ports/<port>/
# ...), so it also applies to build/vcpkg itself with patch -p1. The port is
# exported from vcpkg's own git at the exact version Ladybird pins (its
# override, else the baseline), so an overlay never moves a version; -p2
# then strips the patch down to the overlay directory.
for p in "$ROOT"/patches/vcpkg-registry/*.patch; do
    [ -e "$p" ] || continue
    for port in $(sed -n 's|^+++ b/ports/\([^/]*\)/.*|\1|p' "$p" | sort -u); do
        [ -e "$OVERLAY/$port/.registry-export" ] && continue
        if [ -e "$OVERLAY/$port" ]; then
            # Upstream already overlays this port; replacing it here would
            # silently drop upstream's patches. Fix it under vcpkg-overlay/.
            echo "error: $(basename "$p") patches $port, which upstream overlays; use patches/vcpkg-overlay/" >&2
            exit 1
        fi
        tree=$(python3 - "$LADYBIRD/vcpkg.json" "$VCPKG_DIR" "$port" <<'EOF'
import json, sys
upstream, vcpkg, port = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3]
want = next((o["version"] for o in upstream.get("overrides", []) if o["name"] == port), None)
if want is None:
    b = json.load(open(f"{vcpkg}/versions/baseline.json"))["default"][port]
    want = f'{b["baseline"]}#{b["port-version"]}'
ver, _, pv = want.partition("#")
pv = int(pv or 0)
for v in json.load(open(f"{vcpkg}/versions/{port[0]}-/{port}.json"))["versions"]:
    name = next(v[k] for k in ("version", "version-date", "version-string", "version-semver") if k in v)
    if name == ver and v.get("port-version", 0) == pv:
        print(v["git-tree"])
        break
else:
    sys.exit(f"{port} {want} not found in vcpkg's version database")
EOF
)
        echo "exporting registry port $port ($tree)"
        rm -rf "${OVERLAY:?}/$port"
        mkdir -p "$OVERLAY/$port"
        git -C "$VCPKG_DIR" archive "$tree" | tar -x -C "$OVERLAY/$port"
        touch "$OVERLAY/$port/.registry-export"
    done
    echo "applying $(basename "$p")"
    patch -s -p2 -d "$OVERLAY" < "$p"
done

# 4. A manifest with Ladybird's baseline and version overrides. skia takes
# the features Ladybird uses on macOS, minus fontconfig (CoreText is the font
# backend on Apple's mobile platforms). "all" reads upstream's dependency list
# and keeps each entry whose platform expression holds on macOS, which is the
# platform visionOS stands in for, minus SKIPPED:
#   qtbase      the Qt UI; this port's shell is SwiftUI
#   cpptrace    optional (find_package without REQUIRED); stack traces only
#   libdwarf    only cpptrace uses it
#   fontconfig  optional on Apple (USE_FONTCONFIG is off for APPLE)
#   libedit     only the js REPL links it, and the visionOS SDK has no
#               curses or termcap headers for it to build against;
#               Ladybird's CMake requires it everywhere but Windows and
#               Android, so configuring Ladybird needs that check relaxed
mkdir -p "$MANIFEST"
python3 - "$LADYBIRD/vcpkg.json" "$MANIFEST/vcpkg.json" "$@" <<'EOF'
import json, re, sys
upstream = json.load(open(sys.argv[1]))
SKIA = {"name": "skia", "default-features": False,
        "features": ["metal", "harfbuzz", "icu"]}
SKIPPED = {"qtbase", "cpptrace", "libdwarf", "fontconfig", "libedit"}

def on_macos(expr):
    # vcpkg platform expressions: identifiers, !, &, |, parentheses.
    py = re.sub(r"[a-z0-9-]+", lambda m: str(m.group(0) == "osx"), expr)
    py = py.replace("!", " not ").replace("&", " and ").replace("|", " or ")
    return eval(py)

deps = []
if sys.argv[3:] == ["all"]:
    for d in upstream["dependencies"]:
        if isinstance(d, str):
            d = {"name": d}
        if d["name"] in SKIPPED or not on_macos(d.get("platform", "osx")):
            continue
        d = {k: v for k, v in d.items() if k != "platform"}
        deps.append(SKIA if d["name"] == "skia" else d)
else:
    for name in sys.argv[3:]:
        if name == "skia":
            deps.append(SKIA)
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
# KEEP_GOING=1 builds every port it can and lists the failures at the end,
# instead of stopping at the first one.
if [ "${KEEP_GOING:-0}" = 1 ]; then
    EXTRA="$EXTRA --keep-going"
fi
exec "$VCPKG_DIR/vcpkg" install $EXTRA \
    --x-manifest-root="$MANIFEST" \
    --x-install-root="$INSTALLED" \
    --overlay-ports="$OVERLAY" \
    --overlay-triplets="$ROOT/vcpkg/triplets" \
    --triplet="$TRIPLET" \
    --host-triplet=arm64-osx \
    --no-print-usage
