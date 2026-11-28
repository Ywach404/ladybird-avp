#!/bin/sh
# Runs several views at once in the visionOS simulator, each with a
# WebContent thread of its own, through the engine bridge a window UI uses
# (launcher/multi_view_smoke.mm): three views on three pages of
# tests/multi-view/ at once (one runs a dedicated worker, one builds a heavy
# page), a PNG of each, one closed and another opened, and a footprint after
# each of CYCLES views created and destroyed. Each page has a background of
# its own, which the test reads back from each view's frame, so a view that
# shows another's page fails the run; the PNGs are for looking at.
#
# The app's executable is spawned from the bundle build-app.sh makes, with a
# command line; nothing is installed, so a run never replaces the browser
# another checkout installed in the same simulator.
#
# Usage: scripts/multi-view-smoke-xrsimulator.sh [simulator-udid]
#   SKIP_BUILD=1   use the app already built.
#   CYCLES=n       create and destroy cycles (default 10).
#   CYCLE_PAGE=p   the page each cycle opens: heavy.html (default) or colors.html.
#   TSAN=1         the app built with ThreadSanitizer (TSAN=1 scripts/build-app.sh,
#                  into build/app-xrsimulator-tsan); its reports go to the log.
#
# Output: renders/multi-view-*.png and build/app-xrsimulator/multi-view.log
# (multi-view-tsan.log with TSAN=1).
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
RENDERS=$ROOT/renders
CYCLES=${CYCLES:-10}

if [ "${TSAN:-0}" = 1 ]; then
    STAGE=$ROOT/build/app-xrsimulator-tsan
    LOG=$STAGE/multi-view-tsan.log
else
    STAGE=$ROOT/build/app-xrsimulator
    LOG=$STAGE/multi-view.log
fi
if [ "${SKIP_BUILD:-0}" != 1 ]; then
    PLATFORM=xrsimulator TSAN=${TSAN:-0} "$ROOT/scripts/build-app.sh"
fi
APP=$STAGE/ladybird-avp.app
[ -x "$APP/ladybird-avp" ] || { echo "error: $APP not built" >&2; exit 1; }

UDID=${1:-$(xcrun simctl list devices booted | sed -n 's/.*Apple Vision Pro (\([0-9A-F-]*\)) (Booted).*/\1/p' | head -1)}
[ -n "$UDID" ] || { echo "error: no booted Apple Vision Pro simulator; boot one or pass its UDID" >&2; exit 1; }
echo "simulator $UDID"

mkdir -p "$RENDERS"
rm -f "$RENDERS"/multi-view-*.png
status=0
# TSan's report, if any, goes to the log beside the test's own lines; halt_on_error=0 keeps the run going so that
# every report is seen, and the run fails at the end if there was one.
SIMCTL_CHILD_TSAN_OPTIONS="halt_on_error=0 second_deadlock_stack=1 history_size=4" \
    xcrun simctl spawn "$UDID" "$APP/ladybird-avp" --multi-view-smoke "$RENDERS" "$ROOT/tests/multi-view" "$CYCLES" "${CYCLE_PAGE:-heavy.html}" > "$LOG" 2>&1 || status=$?

grep -E '^\[smoke\]|^\[memory\]|^\[teardown\]|VERIFICATION FAILED|ASSERTION FAILED|panicked at|WARNING: ThreadSanitizer|SUMMARY: ThreadSanitizer' "$LOG" || true
races=$(grep -c 'WARNING: ThreadSanitizer' "$LOG" || true)
echo "exit $status; ThreadSanitizer reports: $races; log $LOG"
ls "$RENDERS"/multi-view-*.png 2>/dev/null || true
[ "$status" -eq 0 ] && grep -q '^\[smoke\] done: 0 failures' "$LOG"
