#!/bin/sh
# Builds Ladybird's Rust static libraries for the visionOS simulator
# (aarch64-apple-visionos-sim), or with PLATFORM=xros for the device
# (aarch64-apple-visionos), the way Meta/CMake/rust_crate.cmake invokes
# cargo, with the JS JIT off, then checks every object in every archive for
# LC_BUILD_VERSION platform 12 (XROS_SIMULATOR) or 11 (XROS), minos 26.0.
#
# Usage: scripts/build-rust-xrsimulator.sh [crate ...]
#   default: every crate in CRATES below, in order, except
#            webrtcclient_service, which is built only when named: it does
#            not build for visionOS yet (nix 0.26, see rust/NOTES.md).
#   VERIFY_ONLY=1 skips the builds and only checks the archives.
#   PLATFORM=xrsimulator (the default) or xros (the device).
#
# Needs rustup with toolchain 1.98.0 (upstream's rust-toolchain.toml) and its
# visionOS targets:
#   rustup toolchain install 1.98.0 --profile minimal
#   rustup target add aarch64-apple-visionos-sim --toolchain 1.98.0
#   rustup target add aarch64-apple-visionos --toolchain 1.98.0
#
# Reproduces from a clean checkout: fetches upstream at the pin if missing,
# exports the pinned tree (git archive, so nothing local leaks in) into
# build/rust-src (build/rust-src-xros for the device, so a build of one
# platform never re-exports the tree under the other's), applies
# patches/rust/*.patch there with patch -p1 (the patches are written against
# upstream paths, upstream is never edited in place), and builds into
# build/rust-<PLATFORM>.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
LADYBIRD=$ROOT/third_party/ladybird
PIN=30f24c932e5b0e45f13a39482ac89a4dc1e29ec1
PLATFORM=${PLATFORM:-xrsimulator}
case $PLATFORM in
    xrsimulator)
        SRC=$ROOT/build/rust-src
        TRIPLE=aarch64-apple-visionos-sim
        MACHO_PLATFORM=12
        ;;
    xros)
        SRC=$ROOT/build/rust-src-xros
        TRIPLE=aarch64-apple-visionos
        MACHO_PLATFORM=11
        ;;
    *) echo "error: PLATFORM must be xrsimulator or xros, not $PLATFORM" >&2; exit 1 ;;
esac
OUT=$ROOT/build/rust-$PLATFORM
TRIPLE_US=$(echo "$TRIPLE" | tr - _)
TRIPLE_UP=$(echo "$TRIPLE_US" | tr '[:lower:]' '[:upper:]')
TOOLCHAIN=1.98.0
MINOS=26.0

# Crate, then the cargo feature flags rust_crate.cmake passes for it. The JS
# runtime crates are imported with NO_DEFAULT_FEATURES, and with
# ENABLE_JS_JIT=OFF LIBJS_RUST_FEATURES is just "allocator", so their default
# "jit" feature goes. libweb_content_blocker_rust takes "allocator" in static
# builds only, which this is. PANIC_UNWIND is import_rust_crate()'s flag of
# that name: the release profile with panic=unwind. webrtcclient_service
# last, and only when named: it pulls in the webrtc stack.
CRATES='
libgc_rust:Libraries/LibGC/Rust:--features=allocator
libtextcodec_rust:Libraries/LibTextCodec/Rust:--features=allocator
libunicode_rust:Libraries/LibUnicode/Rust:--features=allocator,idna
libregex_rust:Libraries/LibRegex/Rust:--features=allocator
liburl_rust:Libraries/LibURL/Rust:--features=allocator
libxml_rust:Libraries/LibXML/Rust:--features=allocator
libdns_rust:Libraries/LibDNS/Rust:--features=allocator
libgfx_rust:Libraries/LibGfx/Rust:--features=allocator
libipc_rust:Libraries/LibIPC/Rust:--features=allocator,cpp_transport
libimagedecoders_rust:Libraries/LibImageDecoders/Rust:--features=allocator PANIC_UNWIND
libcompositing_rust:Libraries/LibCompositing/Rust:--features=allocator
libwebcommon_rust:Libraries/LibWebCommon/Rust:--features=allocator
libwasm_engine:Libraries/LibWasm/Engine:--features=allocator,capi
libjs_embedding_headers:Libraries/LibJS/Rust/embedding_headers:
libjs_rust:Libraries/LibJS/Rust:--no-default-features --features=allocator
libweb_bindings_rust:Libraries/LibWeb/Bindings/Rust:--no-default-features --features=allocator
libweb_content_blocker_rust:Libraries/LibWeb/ContentBlocker/Rust:--features=allocator
compositor_core:Services/Compositor/Rust:--features=allocator
webrtcclient_service:Services/WebRTCClient:--features=allocator
'

if [ -f "$HOME/.cargo/env" ]; then
    . "$HOME/.cargo/env"
fi
command -v cargo >/dev/null || { echo "error: cargo not found; install rustup" >&2; exit 1; }

# 1. Upstream at the pin.
if [ ! -d "$LADYBIRD/.git" ]; then
    git clone --filter=blob:none https://github.com/LadybirdBrowser/ladybird "$LADYBIRD"
fi
git -C "$LADYBIRD" cat-file -e "$PIN^{commit}" 2>/dev/null || git -C "$LADYBIRD" fetch -q origin "$PIN"

# 2. A patched copy of the pinned tree. It is re-exported whenever the patch
# set changes, so a removed or edited patch never lingers in it.
stamp=$(cat "$ROOT"/patches/rust/*.patch 2>/dev/null | shasum | cut -d' ' -f1)
if [ ! -f "$SRC/.patch-stamp" ] || [ "$(cat "$SRC/.patch-stamp")" != "$PIN $stamp" ]; then
    rm -rf "$SRC"
    mkdir -p "$SRC"
    git -C "$LADYBIRD" archive --format=tar "$PIN" | tar -x -C "$SRC"
    for p in "$ROOT"/patches/rust/*.patch; do
        [ -e "$p" ] || continue
        echo "applying $(basename "$p")"
        patch -s -p1 -d "$SRC" < "$p"
    done
    echo "$PIN $stamp" > "$SRC/.patch-stamp"
    # git archive stamps every file with the commit's time, so a file a
    # dropped patch reverts would look older than its build and cargo would
    # keep the stale object. A new tree gets a clean build.
    rm -rf "$OUT/cargo"
fi

# 3. The environment rust_crate.cmake gives cargo. RUSTUP_TOOLCHAIN because
# cargo runs outside the source tree, where rustup would not find
# rust-toolchain.toml. XROS_DEPLOYMENT_TARGET because rustc and the cc crate
# read it for visionOS, not MACOSX_DEPLOYMENT_TARGET. LADYBIRD_LINKS_AK
# because the app links AK, which has the math functions. RUSTFLAGS is
# RUSTC_TARGET_FLAGS of a cross build: -Dwarnings and no target-cpu.
SDK=$(xcrun --sdk "$PLATFORM" --show-sdk-path)
CC_PATH=$(xcrun --sdk "$PLATFORM" -f clang)
CXX_PATH=$(xcrun --sdk "$PLATFORM" -f clang++)
AR_PATH=$(xcrun --sdk "$PLATFORM" -f ar)
PYTHON=${PYTHON:-$(command -v python3.12 || command -v /opt/homebrew/bin/python3 || command -v python3)}
export RUSTUP_TOOLCHAIN=$TOOLCHAIN
export XROS_DEPLOYMENT_TARGET=$MINOS
export SDKROOT=$SDK
export LADYBIRD_LINKS_AK=1
export PYTHON
export CARGO_BUILD_RUSTC="$(rustup which --toolchain "$TOOLCHAIN" rustc)"
export "CC_$TRIPLE_US=$CC_PATH"
export "CXX_$TRIPLE_US=$CXX_PATH"
export "AR_$TRIPLE_US=$AR_PATH"
export "CARGO_TARGET_${TRIPLE_UP}_LINKER=$CC_PATH"
export "CARGO_TARGET_${TRIPLE_UP}_RUSTFLAGS=-Dwarnings"
export CARGO_TERM_PROGRESS_WHEN=never
unset MACOSX_DEPLOYMENT_TARGET IPHONEOS_DEPLOYMENT_TARGET 2>/dev/null || true

# 3b. LibWeb's generated bindings of the interfaces implemented in Rust,
# which a CMake build writes before it builds libweb_bindings_rust and hands
# over in LIBWEB_RUST_BINDINGS (Meta/CMake/libweb_generators.cmake). Without
# them the crate builds a different, smaller crate, which -Dwarnings fails
# on dead code. Both generators are Python; the IDL list is the one
# idl_files.cmake gives, with the one generated IDL file taken from here.
GEN=$OUT/libweb-bindings
if [ ! -f "$GEN/Bindings/RustBindings.rs" ] || [ "$SRC/.patch-stamp" -nt "$GEN/Bindings/RustBindings.rs" ]; then
    rm -rf "$GEN"
    mkdir -p "$GEN/CSS" "$GEN/Bindings" "$GEN/common"
    "$PYTHON" "$SRC/Meta/Generators/generate_libweb_css_numeric_factory_methods.py" \
        -i "$GEN/CSS/GeneratedCSSNumericFactoryMethods.idl" -j "$SRC/Libraries/LibWeb/CSS/Units.json"
    sed -n 's/^libweb_js_bindings(\([^ )]*\).*/\1/p' "$SRC/Libraries/LibWeb/idl_files.cmake" | while read -r class; do
        if [ -f "$GEN/$class.idl" ]; then echo "$GEN/$class.idl"; else echo "$SRC/Libraries/LibWeb/$class.idl"; fi
    done | awk '!seen[$0]++' > "$GEN/idl-files.txt"
    (cd "$GEN" && "$PYTHON" "$SRC/Meta/Generators/generate_libweb_bindings.py" \
        -o Bindings --common-output-path common "@$GEN/idl-files.txt")
fi
export LIBWEB_RUST_BINDINGS=$GEN/Bindings/RustBindings.rs

# BUILD_STD=1 rebuilds the standard library for the target too, so that its
# objects carry minos 26.0 rather than the 1.0 the prebuilt std was built
# for. -Zbuild-std is unstable, and RUSTC_BOOTSTRAP=1 lets the pinned stable
# toolchain take it; it needs the rust-src component. Off by default: the
# prebuilt std links into a 26.0 binary as it is.
TARGET_DIR=$OUT/cargo/build
BUILD_STD_FLAGS=
if [ "${BUILD_STD:-0}" = 1 ]; then
    TARGET_DIR=$OUT/cargo/build-std
    BUILD_STD_FLAGS=-Zbuild-std=std,panic_abort
    export RUSTC_BOOTSTRAP=1
fi
LIBDIR=$TARGET_DIR/$TRIPLE/release
LOGS=$OUT/logs
mkdir -p "$LOGS"
rm -f "$LOGS/failed" "$LOGS/off-target"

if [ $# -gt 0 ]; then
    wanted=" $* "
else
    wanted=
fi

status=0
if [ "${VERIFY_ONLY:-0}" != 1 ]; then
    echo "$CRATES" | while IFS=: read -r crate dir flags; do
        [ -n "$crate" ] || continue
        if [ -n "$wanted" ] && ! echo "$wanted" | grep -q " $crate "; then
            continue
        fi
        if [ -z "$wanted" ] && [ "$crate" = webrtcclient_service ]; then
            continue
        fi
        mkdir -p "$OUT/ffi/$crate"
        panic=abort
        case " $flags " in *" PANIC_UNWIND "*) panic=unwind; flags=$(echo "$flags" | sed 's/ *PANIC_UNWIND//') ;; esac
        start=$(date +%s)
        # shellcheck disable=SC2086
        if CARGO_PROFILE_RELEASE_PANIC=$panic FFI_OUTPUT_DIR="$OUT/ffi/$crate" cargo rustc --lib $flags $BUILD_STD_FLAGS \
                --target="$TRIPLE" --package "$crate" \
                --manifest-path "$SRC/$dir/Cargo.toml" \
                --target-dir "$TARGET_DIR" --release \
                -- -Cdefault-linker-libraries=yes --emit=dep-info \
                > "$LOGS/$crate.log" 2>&1; then
            echo "built   $crate ($(( $(date +%s) - start )) s)"
        else
            echo "FAILED  $crate ($(( $(date +%s) - start )) s), see $LOGS/$crate.log"
            grep -E '^(error|warning)' "$LOGS/$crate.log" | sort | uniq -c | head -20
            echo "$crate" >> "$LOGS/failed"
        fi
    done
fi

# 4. Every object in every archive: LC_BUILD_VERSION platform 12 (11 on the
# device), minos 26.0.
# otool -l prints a header line per member, "lib.a(member.o):".
echo "checking archives in $LIBDIR"
for lib in "$LIBDIR"/*.a; do
    [ -e "$lib" ] || continue
    otool -l "$lib" | awk -v lib="$(basename "$lib")" -v minos="$MINOS" -v want="$MACHO_PLATFORM" '
        /^.*\(.*\):$/ { if (member != "") tally(); member = $0; platform = ""; os = ""; next }
        /cmd LC_BUILD_VERSION/ { inbv = 1; next }
        inbv && $1 == "platform" { platform = $2 }
        inbv && $1 == "minos" { os = $2; inbv = 0 }
        /cmd LC_VERSION_MIN/ { platform = "versionmin" }
        function tally() {
            total++
            if (platform == want && os == minos) ok++
            else { bad++; key = (platform == "" ? "none" : platform) "/" (os == "" ? "none" : os); kinds[key]++
                   if (!(key in example)) example[key] = member }
        }
        END {
            if (member != "") tally()
            printf "%-40s %6d objects, %6d ok", lib, total, ok
            for (k in kinds) printf ", %d with platform/minos %s (e.g. %s)", kinds[k], k, example[k]
            printf "\n"
            if (bad > 0) print lib > "/dev/stderr"
        }' 2>> "$LOGS/off-target"
done
# With BUILD_STD=1 every object must be 26.0; by default the prebuilt std's
# objects are 1.0 and only reported.
if [ "${BUILD_STD:-0}" = 1 ] && [ -s "$LOGS/off-target" ]; then
    echo "archives with objects off platform $MACHO_PLATFORM / minos $MINOS:"; cat "$LOGS/off-target"
    status=1
fi
[ ! -s "$LOGS/failed" ] || { echo "failed crates:"; cat "$LOGS/failed"; rm -f "$LOGS/failed"; exit 1; }
exit $status
