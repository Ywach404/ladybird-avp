#!/bin/sh
# Runs the browser in the visionOS simulator: builds and bundles the app
# (scripts/build-app.sh), installs it, launches it, and keeps a screenshot of
# the simulator's view (renders/ui-sim-<name>.png) and the app's log
# (build/app-xrsimulator/<name>.log).
#
# With UI_SCRIPT set, the launch runs that script (launcher/ui/UIScript.swift
# lists the commands) and its snapshots are copied to renders/ui-sim-*.png
# too. The simulator's command line cannot pinch or type, so the script calls
# what the gestures and the keyboard call; it proves the bridge and the
# engine, not the gesture recognizers.
#
# Usage: scripts/browser-xrsimulator.sh [name] [simulator-udid]
#   START_URL=<url | bundle:path>  the first page (default: the start page).
#   UI_SCRIPT="cmd; cmd; ..."      commands to run once the window is up.
#   UI_SCRIPT_FILE=<path>          the same, one command per line, from a file
#                                  (lines starting with # are left out);
#                                  tests/ui-smoke/spatial.uiscript is one.
#   SHOW_TARGETS=1                 outline the gaze targets, so that a
#                                  screenshot shows where they are.
#   SHOW_HOVER=1                   outline the ornament's hover shapes, which
#                                  the simulator's command line cannot show,
#                                  so that a screenshot shows any that are cut.
#   WAIT_S=n                       how long to wait (default 30; with a
#                                  script, until it logs done or this runs out).
#   SKIP_BUILD=1                   use the app already built.
#   LADYBIRD_AVP_SCALE=n           pixels per point instead of the window's.
#   PANORAMA_WIDTH=n               the widest window panorama asks for, in points, so that
#                                  both sides of the row are in the screenshot.
#   WINDOW_HEIGHT=n                the window's height in points (default 860), lower to
#                                  get the ornament into the simulator's screenshot.
#   TSAN=1 / ASAN=1                the app built with ThreadSanitizer or
#                                  AddressSanitizer (build/app-xrsimulator-tsan,
#                                  -asan); a report in the log fails the run.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
if [ -n "${UI_SCRIPT_FILE:-}" ]; then
    UI_SCRIPT=$(grep -v '^[[:space:]]*#' "$UI_SCRIPT_FILE" | grep -v '^[[:space:]]*$' | tr '\n' ';')
fi
NAME=${1:-session}
STAGE=$ROOT/build/app-xrsimulator
if [ "${TSAN:-0}" = 1 ]; then
    STAGE=$STAGE-tsan
elif [ "${ASAN:-0}" = 1 ]; then
    STAGE=$STAGE-asan
fi
RENDERS=$ROOT/renders
WAIT_S=${WAIT_S:-30}
BUNDLE_ID=local.port.ladybird

if [ "${SKIP_BUILD:-0}" != 1 ]; then
    PLATFORM=xrsimulator TSAN=${TSAN:-0} ASAN=${ASAN:-0} "$ROOT/scripts/build-app.sh"
else
    PLATFORM=xrsimulator TSAN=${TSAN:-0} ASAN=${ASAN:-0} SKIP_BUILD=1 "$ROOT/scripts/build-app.sh" > /dev/null
fi

UDID=${2:-$(xcrun simctl list devices booted | sed -n 's/.*Apple Vision Pro (\([0-9A-F-]*\)) (Booted).*/\1/p' | head -1)}
[ -n "$UDID" ] || { echo "error: no booted Apple Vision Pro simulator; boot one or pass its UDID" >&2; exit 1; }
echo "simulator $UDID"

xcrun simctl install "$UDID" "$STAGE/ladybird-avp.app"
DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data)
rm -f "$DATA/Documents/"*.png "$DATA/Documents/ui.log"

run=$NAME-$(date +%s)-$$
# The app starts every line of the scripted session with this secret, and only
# those lines are believed: a page can write to the same log (its console, an
# error it throws), and could otherwise forge "[check] PASS" or "done".
nonce=$(openssl rand -hex 16)
SIMCTL_CHILD_LADYBIRD_AVP_RUN=$run \
SIMCTL_CHILD_LADYBIRD_AVP_LOG_NONCE=$nonce \
SIMCTL_CHILD_LADYBIRD_AVP_START_URL=${START_URL:-} \
SIMCTL_CHILD_LADYBIRD_AVP_UI_SCRIPT=${UI_SCRIPT:-} \
SIMCTL_CHILD_LADYBIRD_AVP_SCALE=${LADYBIRD_AVP_SCALE:-} \
SIMCTL_CHILD_LADYBIRD_AVP_SHOW_TARGETS=${SHOW_TARGETS:-} \
SIMCTL_CHILD_LADYBIRD_AVP_SHOW_HOVER=${SHOW_HOVER:-} \
SIMCTL_CHILD_LADYBIRD_AVP_WINDOW_HEIGHT=${WINDOW_HEIGHT:-} \
SIMCTL_CHILD_LADYBIRD_AVP_PANORAMA_WIDTH=${PANORAMA_WIDTH:-} \
    xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" > /dev/null
# A crash marker counts only at the start of a line, where AK's verification
# and assertion failures, unexpected errors and Rust panics print it. A page's
# console output and exceptions start with a timestamp and cannot start a
# line of their own (patches/ladybird/0052), so a page cannot fake an abort.
esc=$(printf '\033')
abort_pattern="^($esc\\[[0-9;]*m)?(VERIFICATION FAILED|ASSERTION FAILED|UNEXPECTED ERROR)|^thread '.*panicked at"
start=$(date +%s)
log=$DATA/Documents/ui.log
aborted=0
done_seen=0
while [ $(( $(date +%s) - start )) -lt "$WAIT_S" ]; do
    if [ -n "${UI_SCRIPT:-}" ] && grep -q "^$nonce \[script\] done\$" "$log" 2>/dev/null; then
        done_seen=1
        break
    fi
    if grep -qE "$abort_pattern" "$log" 2>/dev/null; then
        echo "$NAME: FAILED, the app aborted"
        aborted=1
        break
    fi
    sleep 1
done
[ -n "${UI_SCRIPT:-}" ] || sleep 2

mkdir -p "$RENDERS"
cp "$log" "$STAGE/$NAME.log"
# The session's own lines, without the secret; the engine's lines ([ui] and
# [frames], from C++) are shown as they are but never counted.
trusted=$STAGE/$NAME.session.log
sed -n "s/^$nonce //p" "$STAGE/$NAME.log" > "$trusted"
xcrun simctl io "$UDID" screenshot "$RENDERS/ui-sim-$NAME.png" > /dev/null 2>&1
for png in "$DATA/Documents/"*.png; do
    [ -f "$png" ] || continue
    base=$(basename "$png")
    case $base in
        *[!A-Za-z0-9_.-]* | *..*) echo "$NAME: skipped a snapshot named $base"; continue ;;
    esac
    cp "$png" "$RENDERS/ui-sim-$NAME-$base"
done
grep -E "^\[frames\]|^\[ui\]|$abort_pattern" "$STAGE/$NAME.log" | sed "s/^/$NAME: (engine) /"
sed "s/^/$NAME: /" "$trusted"
echo "$NAME: screenshot $RENDERS/ui-sim-$NAME.png, log $STAGE/$NAME.log"
passed=$(grep -c '^\[check\] PASS' "$trusted" || true)
failed=$(grep -c '^\[check\] FAIL' "$trusted" || true)
if [ $(( passed + failed )) -gt 0 ]; then
    echo "$NAME: checks: $passed passed, $failed failed"
fi
status=0
if ! grep -qx "\[app\] run $run" "$STAGE/$NAME.log"; then
    echo "$NAME: FAILED, the log is not from this launch"
    status=1
fi
if [ -n "${UI_SCRIPT:-}" ] && [ "$done_seen" -eq 0 ] && [ "$aborted" -eq 0 ]; then
    echo "$NAME: FAILED, the script did not finish in $WAIT_S s (timed out, or the log stops short)"
    status=1
fi
[ "$aborted" -eq 0 ] || status=1
# This simulator's app only: other simulators may run the same bundle.
if ! pgrep -f "$UDID/.*ladybird-avp.app/ladybird-avp" > /dev/null; then
    echo "$NAME: FAILED, the app is no longer running"
    status=1
fi
[ "$failed" -eq 0 ] || status=1
# As scripts/multi-view-smoke-xrsimulator.sh counts them: TSan's warning, and ASan's "==pid==ERROR" header.
reports=$(grep -acE 'WARNING: ThreadSanitizer|^==[0-9]+==ERROR: AddressSanitizer' "$STAGE/$NAME.log" || true)
if [ "${TSAN:-0}" = 1 ] || [ "${ASAN:-0}" = 1 ]; then
    echo "$NAME: sanitizer reports: $reports"
    [ "$reports" -eq 0 ] || status=1
fi
exit $status
