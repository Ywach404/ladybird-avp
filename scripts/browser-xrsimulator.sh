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
#   WAIT_S=n                       how long to wait (default 30; with a
#                                  script, until it logs done or this runs out).
#   SKIP_BUILD=1                   use the app already built.
#   LADYBIRD_AVP_SCALE=n           pixels per point instead of the window's.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
if [ -n "${UI_SCRIPT_FILE:-}" ]; then
    UI_SCRIPT=$(grep -v '^[[:space:]]*#' "$UI_SCRIPT_FILE" | grep -v '^[[:space:]]*$' | tr '\n' ';')
fi
NAME=${1:-session}
STAGE=$ROOT/build/app-xrsimulator
RENDERS=$ROOT/renders
WAIT_S=${WAIT_S:-30}
BUNDLE_ID=local.port.ladybird

if [ "${SKIP_BUILD:-0}" != 1 ]; then
    PLATFORM=xrsimulator "$ROOT/scripts/build-app.sh"
else
    PLATFORM=xrsimulator SKIP_BUILD=1 "$ROOT/scripts/build-app.sh" > /dev/null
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
    xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" > /dev/null
start=$(date +%s)
log=$DATA/Documents/ui.log
while [ $(( $(date +%s) - start )) -lt "$WAIT_S" ]; do
    if [ -n "${UI_SCRIPT:-}" ] && grep -q "^$nonce \[script\] done\$" "$log" 2>/dev/null; then
        break
    fi
    if grep -qE 'VERIFICATION FAILED|ASSERTION FAILED|UNEXPECTED ERROR|panicked at' "$log" 2>/dev/null; then
        echo "FAILED: the app aborted"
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
grep -E '^\[frames\]|^\[ui\]|VERIFICATION|ASSERTION|UNEXPECTED|panicked' "$STAGE/$NAME.log" | sed "s/^/$NAME: (engine) /"
sed "s/^/$NAME: /" "$trusted"
echo "$NAME: screenshot $RENDERS/ui-sim-$NAME.png, log $STAGE/$NAME.log"
passed=$(grep -c '^\[check\] PASS' "$trusted" || true)
failed=$(grep -c '^\[check\] FAIL' "$trusted" || true)
if [ $(( passed + failed )) -gt 0 ]; then
    echo "$NAME: checks: $passed passed, $failed failed"
fi
if ! pgrep -f "ladybird-avp.app/ladybird-avp" > /dev/null; then
    echo "$NAME: FAILED, the app is no longer running"
    exit 1
fi
[ "$failed" -eq 0 ] || exit 1
