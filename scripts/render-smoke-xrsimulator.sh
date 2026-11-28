#!/bin/sh
# Renders real pages to PNGs with Ladybird inside a single process on the
# visionOS simulator: the L0 done-when.
#
# Builds Ladybird's libraries (scripts/build-ladybird-xrsimulator.sh, which
# also configures the launcher in launcher/ into the same CMake tree), links
# the launcher, stages it as build/render-smoke/bin/ladybird-avp-render beside
# Ladybird's resources in build/render-smoke/share/Lagom (where LibWebView
# looks for them, relative to the executable), and runs it with simctl spawn
# on a booted Apple Vision Pro simulator. The PNGs land in renders/
# (gitignored); a render is checked by eye. One thing is checked by script:
# the local page puts the current year in its title, the launcher logs it,
# and a year before 2026 (a clock reading zero) fails the run. The local
# page's run also passes --probe (launcher/probe.cpp: the cage and font
# fallback facts, in its log). A third page, tests/render-smoke/wasm.html,
# runs WebAssembly checks and fails the run unless its title says they passed.
# A fourth, tests/render-smoke/cage-full.html, fills the primitive storage
# cage with ArrayBuffers and checks that compiling and the Web APIs that make
# ArrayBuffers report errors rather than abort; it fails the run unless its
# title says every check passed.
#
# Usage: scripts/render-smoke-xrsimulator.sh [simulator-udid]
#   NETWORK_URL=<url>  the network page (default https://example.com/);
#                      empty to render the local page only.
#   REPEAT=n           render each page n times (default 1) and report how
#                      many runs succeeded and their timings.
#   SKIP_BUILD=1       use the launcher already built.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$ROOT/build/ladybird-xrsimulator
STAGE=$ROOT/build/render-smoke
RENDERS=$ROOT/renders
NETWORK_URL=${NETWORK_URL-https://example.com/}
REPEAT=${REPEAT:-1}

if [ "${SKIP_BUILD:-0}" != 1 ]; then
    "$ROOT/scripts/build-ladybird-xrsimulator.sh"
    if [ -f "$HOME/.cargo/env" ]; then
        . "$HOME/.cargo/env"
    fi
    export RUSTUP_TOOLCHAIN=1.98.0
    export PKG_CONFIG_LIBDIR=$ROOT/build/vcpkg_installed-xrsimulator/arm64-xrsimulator/lib/pkgconfig:$ROOT/build/vcpkg_installed-xrsimulator/arm64-xrsimulator/share/pkgconfig
    start=$(date +%s)
    ninja -C "$OUT" ladybird-avp-render > "$OUT/logs/launcher.log" 2>&1 \
        || { grep -E 'error:|FAILED|Undefined' "$OUT/logs/launcher.log" | head -40; exit 1; }
    echo "launcher linked in $(( $(date +%s) - start )) s"
fi

BIN=$OUT/bin/ladybird-avp-render
[ -x "$BIN" ] || { echo "error: $BIN not built" >&2; exit 1; }
vtool -show-build "$BIN" | grep -q 'platform VISIONOSSIMULATOR' || { echo "error: $BIN is not a visionOS simulator binary" >&2; exit 1; }

# Stage: the executable in bin/ and Ladybird's resources (themes, fonts,
# icons, internal pages) in share/Lagom, the layout LibWebView derives its
# resource root from.
rm -rf "$STAGE"
mkdir -p "$STAGE/bin" "$STAGE/share/Lagom" "$RENDERS"
cp "$BIN" "$STAGE/bin/"
cp -R "$ROOT/build/ladybird-src/Base/res/" "$STAGE/share/Lagom/"

UDID=${1:-$(xcrun simctl list devices booted | sed -n 's/.*Apple Vision Pro (\([0-9A-F-]*\)) (Booted).*/\1/p' | head -1)}
[ -n "$UDID" ] || { echo "error: no booted Apple Vision Pro simulator; boot one or pass its UDID" >&2; exit 1; }
echo "simulator $UDID"

# render <name> <url> [launcher options]: renders the page REPEAT times,
# keeps the last PNG as renders/<name>.png and each run's log in
# build/render-smoke.
render() {
    name=$1
    url=$2
    shift 2
    pass=0
    i=1
    while [ "$i" -le "$REPEAT" ]; do
        png=$RENDERS/$name.png
        log=$STAGE/$name-$i.log
        rm -f "$png"
        status=0
        xcrun simctl spawn "$UDID" "$STAGE/bin/ladybird-avp-render" "$url" "$png" --timeout-s 30 "$@" > "$log" 2>&1 || status=$?
        clock=ok
        if [ "$status" -eq 0 ] && [ -s "$png" ] && [ "$name" = local-file ]; then
            # The local page writes its clock into its title, which the launcher logs. A clock that reads zero
            # renders as 1970, so anything before 2026 fails the run.
            year=$(sed -n 's/^\[page\] title: render smoke clock year=\([0-9]*\).*/\1/p' "$log" | tail -1)
            if [ -z "$year" ] || [ "$year" -lt 2026 ]; then
                clock=bad
            fi
            grep '^\[page\] title: render smoke clock' "$log" | tail -1 | sed "s/^/$name run $i: /"
        fi
        if [ "$status" -eq 0 ] && [ -s "$png" ] && [ "$name" = wasm ]; then
            # The WebAssembly page names its verdict in its title.
            grep '^\[page\] title: wasm smoke' "$log" | tail -1 | sed "s/^/$name run $i: /"
            grep -q '^\[page\] title: wasm smoke ok' "$log" || clock=bad-wasm
        fi
        if [ "$status" -eq 0 ] && [ -s "$png" ] && [ "$name" = cage-full ]; then
            # The full cage page names its verdict in its title, after its asynchronous checks.
            grep '^\[page\] title: cage smoke' "$log" | tail -1 | sed "s/^/$name run $i: /"
            grep -q '^\[page\] title: cage smoke ok' "$log" || clock=bad-cage
        fi
        if [ "$status" -eq 0 ] && [ -s "$png" ] && [ "$clock" = ok ]; then
            pass=$((pass + 1))
            grep '^\[timing\]' "$log" | sed "s/^/$name run $i: /"
        elif [ "$clock" = bad-cage ]; then
            echo "$name run $i: FAILED, the full cage checks did not pass, see $log"
        elif [ "$clock" = bad-wasm ]; then
            echo "$name run $i: FAILED, the WebAssembly checks did not pass, see $log"
        elif [ "$clock" = bad ]; then
            echo "$name run $i: FAILED, the page's clock reads year '${year:-none}' (expected 2026 or later), see $log"
        else
            echo "$name run $i: FAILED (exit $status), see $log"
            grep -E 'VERIFICATION FAILED|error|ASSERT' "$log" | head -5
        fi
        i=$((i + 1))
    done
    echo "$name: $pass of $REPEAT runs rendered; last PNG $RENDERS/$name.png"
    [ "$pass" -eq "$REPEAT" ]
}

ok=0
render local-file "file://$ROOT/tests/render-smoke/index.html" --probe || ok=1
render wasm "file://$ROOT/tests/render-smoke/wasm.html" || ok=1
# Its checks run after the load (promises), so the screenshot waits for them.
render cage-full "file://$ROOT/tests/render-smoke/cage-full.html" --settle-ms 5000 || ok=1
if [ -n "$NETWORK_URL" ]; then
    host=$(printf '%s\n' "$NETWORK_URL" | sed -e 's|^[a-z]*://||' -e 's|[/:?#].*||' -e 's|\.|-|g')
    render "$host" "$NETWORK_URL" || ok=1
fi
exit $ok
