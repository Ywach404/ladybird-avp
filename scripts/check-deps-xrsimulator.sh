#!/bin/sh
# Checks the visionOS simulator dependency tree built by
# build-deps-xrsimulator.sh (PLATFORM=xros: the device tree):
#
#  1. every member of every static archive (and any dylib) under the
#     installed lib/ carries LC_BUILD_VERSION platform 12 (XROS_SIMULATOR;
#     11, XROS, for the device) and none carries an LC_VERSION_MIN_*
#     command, which would mean an object was built for another Apple platform;
#  2. nothing in the installed pkg-config files, CMake package files, or
#     the per-port configure caches and logs refers to /opt/homebrew, which
#     would mean a target build found a Homebrew (macOS) header or library.
#
# Prints one line per library and exits non-zero on any failure.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PLATFORM=${PLATFORM:-xrsimulator}
case $PLATFORM in
    xrsimulator) MACHO_PLATFORM=12 ;;
    xros) MACHO_PLATFORM=11 ;;
    *) echo "error: PLATFORM must be xrsimulator or xros, not $PLATFORM" >&2; exit 1 ;;
esac
PREFIX=$ROOT/build/vcpkg_installed-$PLATFORM/arm64-$PLATFORM
BUILDTREES=$ROOT/build/vcpkg/buildtrees
fail=0

for lib in "$PREFIX"/lib/*.a "$PREFIX"/lib/*.dylib; do
    [ -e "$lib" ] || continue
    out=$(otool -l "$lib" 2>/dev/null)
    objects=$(printf '%s\n' "$out" | grep -c 'cmd LC_BUILD_VERSION' || true)
    other=$(printf '%s\n' "$out" | awk -v want="$MACHO_PLATFORM" '/cmd LC_BUILD_VERSION/{getline; getline; if ($1=="platform" && $2!=want) n++} END{print n+0}')
    vmin=$(printf '%s\n' "$out" | grep -c 'cmd LC_VERSION_MIN' || true)
    minos=$(printf '%s\n' "$out" | awk '/cmd LC_BUILD_VERSION/{getline; getline; getline; if ($1=="minos") print $2}' | sort -u | tr '\n' ' ')
    # Every member must carry the load command: an object with none at all
    # would otherwise pass the platform test silently.
    members=$objects
    case $lib in
        *.a) members=$(ar t "$lib" | grep -vc SYMDEF || true) ;;
    esac
    status=ok
    if [ "$objects" -eq 0 ] || [ "$objects" -ne "$members" ] || [ "$other" -ne 0 ] || [ "$vmin" -ne 0 ]; then
        status=FAIL
        fail=1
    fi
    printf '%-4s %-32s objects %5s/%-5s other-platform %s  version-min %s  minos %s\n' \
        "$status" "$(basename "$lib")" "$objects" "$members" "$other" "$vmin" "$minos"
done

# Only ports that are installed now count; buildtrees of removed ports stay
# behind with whatever they found at the time. CMake's configure log (yaml)
# lists every candidate path it searched, so it is not checked: the cache
# holds what was actually found.
# Info files are <port>_<version>_<triplet>.list; port names have no
# underscores, versions can (angle_chromium_7258).
ports=$(ls "$PREFIX/../vcpkg/info" | grep "_arm64-$PLATFORM\\.list\$" | sed 's/_.*//' | sort -u)
hits=$(
    {
        grep -rlE --include='*.pc' --include='*.cmake' '/opt/homebrew/(include|lib|Cellar|opt)' \
            "$PREFIX/lib/pkgconfig" "$PREFIX/share" 2>/dev/null || true
        for port in $ports; do
            [ -d "$BUILDTREES/$port" ] || continue
            find "$BUILDTREES/$port" -maxdepth 1 \( -name "*$PLATFORM-*CMakeCache.txt.log" \
                -o -name "*$PLATFORM-*meson-log.txt.log" -o -name "*$PLATFORM-*config.log" \) \
                -exec grep -lE '(=|-I|-L|-isystem ?)/opt/homebrew/(include|lib|Cellar|opt)' {} + 2>/dev/null || true
        done
    } | sort -u
)
if [ -n "$hits" ]; then
    echo "FAIL /opt/homebrew referenced in:"
    printf '  %s\n' $hits
    fail=1
else
    echo "ok   no /opt/homebrew in installed package files or target configure logs"
fi
exit $fail
