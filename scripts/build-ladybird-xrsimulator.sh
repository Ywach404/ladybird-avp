#!/bin/sh
# Configures Ladybird's own CMake build for the visionOS simulator (or, with
# PLATFORM=xros, for the Apple Vision Pro) and builds its C++ libraries and
# service libraries as static archives (no executables, no app, no Qt UI),
# then checks every object of every archive for LC_BUILD_VERSION platform 12
# (XROS_SIMULATOR) or 11 (XROS), minos 26.0.
#
# Usage: scripts/build-ladybird-xrsimulator.sh [target ...]
#   default: every target in TARGETS below.
#   CONFIGURE_ONLY=1 stops after CMake.
#   VERIFY_ONLY=1 skips configure and build and only checks the archives.
#   JOBS=n limits ninja's parallelism (default: ninja's own).
#   TSAN=1 builds with ThreadSanitizer (upstream's ENABLE_THREAD_SANITIZER,
#   which also turns on the Rust crates' thread-sanitizer annotations) into
#   build/ladybird-xrsimulator-tsan, from the same source copy; ASAN=1 with
#   AddressSanitizer into build/ladybird-xrsimulator-asan. Simulator only.
#   The dependency tree stays uninstrumented.
#   PLATFORM=xrsimulator (the default) or xros (the device). The device
#   build has its own dependency tree, source copy and build tree
#   (build/vcpkg_installed-xros, build/ladybird-src-xros,
#   build/ladybird-xros), so building one platform never re-exports or
#   cleans the other's.
#
# Reproduces from a clean checkout: fetches upstream at the pin if missing,
# builds the vcpkg dependency tree with scripts/build-deps-xrsimulator.sh if
# it is missing, exports the pinned tree (git archive, so nothing local leaks
# in) into build/ladybird-src, applies patches/rust/*.patch and then
# patches/ladybird/*.patch there with patch -p1 (the patches are written
# against upstream paths; upstream is never edited in place), and builds
# into build/ladybird-xrsimulator. CMake builds the Rust crates itself
# through Meta/CMake/rust_crate.cmake, so scripts/build-rust-xrsimulator.sh
# is not needed here; it stays the quick way to build the crates alone.
#
# The single-process launcher in launcher/ is configured into the same tree
# (patches/ladybird/0006 adds it when LADYBIRD_AVP_LAUNCHER_DIR is set) but
# not built here: scripts/render-smoke-xrsimulator.sh links and runs it.
#
# No Qt: upstream has no switch for the UI alone, so patches/ladybird/0001
# leaves UI/ and the Qt package search out when building for visionOS.
#
# No host tools build: at this pin every code generator Ladybird runs at
# build time is a Python script under Meta/Generators, so nothing has to be
# compiled for the Mac besides what vcpkg already built for arm64-osx.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
LADYBIRD=$ROOT/third_party/ladybird
PIN=30f24c932e5b0e45f13a39482ac89a4dc1e29ec1
PLATFORM=${PLATFORM:-xrsimulator}
case $PLATFORM in
    xrsimulator)
        SRC=$ROOT/build/ladybird-src
        RUST_TRIPLE=aarch64-apple-visionos-sim
        MACHO_PLATFORM=12
        ;;
    xros)
        SRC=$ROOT/build/ladybird-src-xros
        RUST_TRIPLE=aarch64-apple-visionos
        MACHO_PLATFORM=11
        ;;
    *) echo "error: PLATFORM must be xrsimulator or xros, not $PLATFORM" >&2; exit 1 ;;
esac
OUT=$ROOT/build/ladybird-$PLATFORM
SANITIZER_FLAGS=
if [ "${TSAN:-0}" = 1 ] && [ "${ASAN:-0}" = 1 ]; then
    echo "error: TSAN=1 and ASAN=1 do not go together" >&2; exit 1
fi
if [ "${TSAN:-0}" = 1 ]; then
    [ "$PLATFORM" = xrsimulator ] || { echo "error: TSAN=1 is for the simulator" >&2; exit 1; }
    OUT=$ROOT/build/ladybird-$PLATFORM-tsan
    SANITIZER_FLAGS=-DENABLE_THREAD_SANITIZER=ON
fi
if [ "${ASAN:-0}" = 1 ]; then
    [ "$PLATFORM" = xrsimulator ] || { echo "error: ASAN=1 is for the simulator" >&2; exit 1; }
    OUT=$ROOT/build/ladybird-$PLATFORM-asan
    SANITIZER_FLAGS=-DENABLE_ADDRESS_SANITIZER=ON
fi
VCPKG_DIR=$ROOT/build/vcpkg
INSTALLED=$ROOT/build/vcpkg_installed-$PLATFORM
TRIPLET=arm64-$PLATFORM
TOOLCHAIN=1.98.0
MINOS=26.0

# The libraries the single-process app links. Not here: WebRTCClient (its
# Rust crate does not build for visionOS, see rust/NOTES.md), and every
# executable. LibJS has no archive of its own in a build with GUI targets:
# upstream folds its objects (LibJSObjects) and its Rust runtime into
# LibWeb's archive so a process holds one copy of the runtime
# (LIBJS_FOLDED_INTO_LIBWEB in Libraries/CMakeLists.txt), so LibJSObjects
# is built and then looked for inside LibWeb's archive.
TARGETS='
AK
LibCore
LibIPC
LibGfx
LibJSObjects
LibWeb
LibWebView
webcontentservice
requestserverservice
imagedecoderservice
compositorservice
hubservice
hubipc
mediaserverservice
audioserverservice
videodecoderserverservice
'
if [ $# -gt 0 ]; then
    TARGETS=$*
fi

if [ -f "$HOME/.cargo/env" ]; then
    . "$HOME/.cargo/env"
fi
command -v cargo >/dev/null || { echo "error: cargo not found; install rustup" >&2; exit 1; }
command -v ninja >/dev/null || { echo "error: ninja not found" >&2; exit 1; }

LOGS=$OUT/logs
if [ "${VERIFY_ONLY:-0}" != 1 ]; then

# 1. Upstream at the pin.
if [ ! -d "$LADYBIRD/.git" ]; then
    git clone --filter=blob:none https://github.com/LadybirdBrowser/ladybird "$LADYBIRD"
fi
git -C "$LADYBIRD" cat-file -e "$PIN^{commit}" 2>/dev/null || git -C "$LADYBIRD" fetch -q origin "$PIN"

# 2. The dependency tree, if it is not there yet.
if [ ! -f "$INSTALLED/$TRIPLET/include/llvm-libc/shared/math.h" ] || [ ! -f "$INSTALLED/$TRIPLET/lib/libskia.a" ]; then
    PLATFORM=$PLATFORM "$ROOT/scripts/build-deps-xrsimulator.sh"
fi

# 3. A patched copy of the pinned tree, re-exported whenever a patch set
# changes so a removed or edited patch never lingers. The Rust patches go in
# too: CMake builds the crates from this copy. REVISION is how upstream's
# source tarballs, which have no Git history either, name their commit to
# generate-build-information.py and revision.cmake.
stamp=$(cat "$ROOT"/patches/rust/*.patch "$ROOT"/patches/ladybird/*.patch 2>/dev/null | shasum | cut -d' ' -f1)
if [ ! -f "$SRC/.patch-stamp" ] || [ "$(cat "$SRC/.patch-stamp")" != "$PIN $stamp" ]; then
    rm -rf "$SRC"
    mkdir -p "$SRC"
    git -C "$LADYBIRD" archive --format=tar "$PIN" | tar -x -C "$SRC"
    for p in "$ROOT"/patches/rust/*.patch "$ROOT"/patches/ladybird/*.patch; do
        [ -e "$p" ] || continue
        echo "applying $(basename "$(dirname "$p")")/$(basename "$p")"
        patch -s -p1 -d "$SRC" < "$p"
    done
    echo "$PIN" > "$SRC/REVISION"
    echo "$PIN $stamp" > "$SRC/.patch-stamp"
    # git archive stamps every file with the commit time; a new tree gets a
    # clean build so no object outlives the source it came from, in every
    # tree built from this copy.
    rm -rf "$ROOT/build/ladybird-$PLATFORM" "$ROOT/build/ladybird-$PLATFORM-tsan" "$ROOT/build/ladybird-$PLATFORM-asan"
fi

# 4. Configure. vcpkg's toolchain in classic mode over the existing install
# tree: it puts the tree on CMAKE_PREFIX_PATH and CMAKE_FIND_ROOT_PATH and
# installs nothing. pkg-config is vcpkg's host pkgconf with its search path
# pinned to the target tree, so it cannot fall back to Homebrew's .pc files
# (which handed macOS libraries to the dependency build once already).
# Downloads stay on: LibHTTP's HSTS preload list is fetched at configure time
# (Meta/CMake/hsts_preload.cmake). Its cache sits outside the exported tree
# so a re-export does not fetch it again. BROTLI_EXECUTABLE is cleared so
# the licence file is not compressed by whatever brotli a Mac has on PATH.
SDK=$(xcrun --sdk "$PLATFORM" --show-sdk-path)
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3 || command -v python3)}
PKGCONF=$INSTALLED/arm64-osx/tools/pkgconf/pkgconf
export PKG_CONFIG_LIBDIR=$INSTALLED/$TRIPLET/lib/pkgconfig:$INSTALLED/$TRIPLET/share/pkgconfig
unset PKG_CONFIG_PATH 2>/dev/null || true
# cargo runs in the build directory, outside the source tree, where rustup
# would not find rust-toolchain.toml.
export RUSTUP_TOOLCHAIN=$TOOLCHAIN
unset MACOSX_DEPLOYMENT_TARGET IPHONEOS_DEPLOYMENT_TARGET XROS_DEPLOYMENT_TARGET SDKROOT 2>/dev/null || true

mkdir -p "$OUT" "$LOGS"
if [ ! -f "$OUT/build.ninja" ]; then
    start=$(date +%s)
    cmake -S "$SRC" -B "$OUT" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_TOOLCHAIN_FILE="$VCPKG_DIR/scripts/buildsystems/vcpkg.cmake" \
        -DVCPKG_MANIFEST_MODE=OFF \
        -DVCPKG_INSTALLED_DIR="$INSTALLED" \
        -DVCPKG_TARGET_TRIPLET=$TRIPLET \
        -DVCPKG_HOST_TRIPLET=arm64-osx \
        -DVCPKG_APPLOCAL_DEPS=OFF \
        -DCMAKE_SYSTEM_NAME=visionOS \
        -DCMAKE_OSX_SYSROOT="$SDK" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=$MINOS \
        -DCMAKE_MACOSX_BUNDLE=OFF \
        -DRUST_TARGET_TRIPLE=$RUST_TRIPLE \
        -DENABLE_JS_JIT=OFF \
        -DBUILD_SHARED_LIBS=OFF \
        -DLADYBIRD_BASELINE_CPU_TARGET=OFF \
        -DBROTLI_EXECUTABLE=BROTLI_EXECUTABLE-NOTFOUND \
        -DLADYBIRD_ENABLE_CPPTRACE=OFF \
        -DLADYBIRD_ENABLE_UPDATE_CHECK=OFF \
        -DLADYBIRD_ENABLE_SPARKLE=OFF \
        -DLADYBIRD_ENABLE_CCACHE=OFF \
        -DENABLE_INSTALL_HEADERS=OFF \
        -DLADYBIRD_CACHE_DIR="$ROOT/build/ladybird-caches" \
        -DPKG_CONFIG_EXECUTABLE="$PKGCONF" \
        -DPython3_EXECUTABLE="$PYTHON" \
        -DLADYBIRD_AVP_LAUNCHER_DIR="$ROOT/launcher" \
        $SANITIZER_FLAGS \
        > "$LOGS/configure.log" 2>&1 || { tail -40 "$LOGS/configure.log"; exit 1; }
    echo "configured in $(( $(date +%s) - start )) s"
fi
[ "${CONFIGURE_ONLY:-0}" != 1 ] || exit 0

# 5. Build only the named library targets; "all" would also build the
# executables, sign them and build the WebRTC crate.
start=$(date +%s)
# shellcheck disable=SC2086
ninja -C "$OUT" -k 0 ${JOBS:+-j "$JOBS"} $TARGETS > "$LOGS/build.log" 2>&1 \
    || { grep -E 'error:|FAILED' "$LOGS/build.log" | head -40; echo "build failed after $(( $(date +%s) - start )) s, see $LOGS/build.log"; exit 1; }
echo "built in $(( $(date +%s) - start )) s"

fi

# 6. Every object in every built archive: LC_BUILD_VERSION platform 12 (11 on
# the device), minos 26.0, none with LC_VERSION_MIN, and as many build version commands as the
# archive has members (an object with no load command would otherwise pass).
# The Rust archives that CMake folds into LibWeb and LibCompositing carry
# the prebuilt std, whose objects are minos 1.0 (see rust/NOTES.md), so
# minos is reported per archive and only the platform is required.
mkdir -p "$LOGS"
fail=0
# The archive of each target is whatever ninja names for its static link
# rule (ladybird_lib() calls LibCore liblagom-core.a, for example).
targets_list=$(ninja -C "$OUT" -t targets all)
for target in $TARGETS; do
    if [ "$target" = LibJSObjects ]; then
        # Every LibJS object must be an input of LibWeb's archive, by path,
        # not by name (LibWeb has objects of the same base names).
        count=$(find "$OUT/Libraries/LibJS/CMakeFiles/LibJSObjects.dir" -name '*.o' 2>/dev/null | wc -l | tr -d ' ')
        inputs=$(ninja -C "$OUT" -t inputs lib/liblagom-web.a | grep -c 'LibJSObjects\.dir/.*\.o$' || true)
        if [ "$count" -eq 0 ] || [ "$inputs" -ne "$count" ]; then
            printf 'FAIL %-26s %s objects, %s of them inputs of liblagom-web.a\n' "$target" "$count" "$inputs"
            fail=1
        else
            printf 'ok   %-26s %s objects, all inputs of liblagom-web.a (checked there)\n' "$target" "$count"
        fi
        continue
    fi
    rel=$(printf '%s\n' "$targets_list" | sed -n "s/^\([^ ]*\.a\): CXX_STATIC_LIBRARY_LINKER__${target}_Release\$/\1/p" | head -1)
    lib=$OUT/$rel
    if [ -z "$rel" ] || [ ! -f "$lib" ]; then
        printf 'MISS %-28s no archive\n' "$target"
        fail=1
        continue
    fi
    out=$(otool -l "$lib" 2>/dev/null)
    objects=$(printf '%s\n' "$out" | grep -c 'cmd LC_BUILD_VERSION' || true)
    other=$(printf '%s\n' "$out" | awk -v want="$MACHO_PLATFORM" '/cmd LC_BUILD_VERSION/{getline; getline; if ($1=="platform" && $2!=want) n++} END{print n+0}')
    vmin=$(printf '%s\n' "$out" | grep -c 'cmd LC_VERSION_MIN' || true)
    minos=$(printf '%s\n' "$out" | awk '/cmd LC_BUILD_VERSION/{getline; getline; getline; if ($1=="minos") c[$2]++} END{for (k in c) printf "%s:%d ", k, c[k]}')
    members=$(ar t "$lib" | grep -vc SYMDEF || true)
    status=ok
    if [ "$objects" -eq 0 ] || [ "$objects" -ne "$members" ] || [ "$other" -ne 0 ] || [ "$vmin" -ne 0 ]; then
        status=FAIL
        fail=1
    fi
    printf '%-4s %-26s %-30s %10s bytes  objects %5s/%-5s other-platform %s  version-min %s  minos %s\n' \
        "$status" "$target" "$(basename "$lib")" "$(stat -f %z "$lib")" "$objects" "$members" "$other" "$vmin" "$minos"
done
exit $fail
