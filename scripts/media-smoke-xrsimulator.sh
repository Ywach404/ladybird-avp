#!/bin/sh
# The media smoke test in the visionOS simulator: tests/ui-smoke/media.uiscript
# on tests/ui-smoke/media.html through scripts/browser-xrsimulator.sh, and
# then the audio backend's own word in the log, which the AudioServer prints
# at the start of a line, where a page cannot (patch ladybird/0052): a line
# "[audio] RemoteIO stream opened" for each tab that played (three), and for
# each of the two tabs closed mid playback "[audio] RemoteIO stream closed"
# with at least a second of frames with sound at a peak near the fixtures'
# -40 dBFS. Sound is checked by these counts, never by ear; the app is ended
# when the run is over, so nothing keeps playing through the Mac's speakers.
#
# Usage: scripts/media-smoke-xrsimulator.sh [simulator-udid]
#   SKIP_BUILD=1, TSAN=1, ASAN=1 as for browser-xrsimulator.sh.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
NAME=${NAME:-media}
status=0
START_URL=bundle:ui-smoke/media.html UI_SCRIPT_FILE=$ROOT/tests/ui-smoke/media.uiscript WAIT_S=${WAIT_S:-240} \
    "$ROOT/scripts/browser-xrsimulator.sh" "$NAME" "$@" || status=1
UDID=${1:-$(xcrun simctl list devices booted | sed -n 's/.*Apple Vision Pro (\([0-9A-F-]*\)) (Booted).*/\1/p' | head -1)}
xcrun simctl terminate "$UDID" local.port.ladybird > /dev/null 2>&1 || true

stage=$ROOT/build/app-xrsimulator
if [ "${TSAN:-0}" = 1 ]; then
    stage=$stage-tsan
elif [ "${ASAN:-0}" = 1 ]; then
    stage=$stage-asan
fi
log=$stage/$NAME.log
grep -a '^\[audio\]' "$log" | sed "s/^/$NAME: (engine) /" || true
opened=$(grep -ac '^\[audio\] RemoteIO stream opened' "$log" || true)
if [ "$opened" -ge 3 ]; then
    echo "$NAME: audio output opened $opened times (one per tab that played)"
else
    echo "$NAME: FAILED, the audio output opened $opened times, not 3"
    status=1
fi
# "closed: 9.8 s rendered, 7.2 s with sound, peak -41.0 dBFS"
closed=$(grep -a '^\[audio\] RemoteIO stream closed' "$log" \
    | awk '{ for (i = 1; i <= NF; i++) { if ($i == "with") sound = $(i - 2); if ($i == "dBFS") peak = $(i - 1) }
             if (sound + 0 >= 1.0 && peak + 0 > -60 && peak + 0 < -20) n++ } END { print n + 0 }')
if [ "$closed" -ge 2 ]; then
    echo "$NAME: $closed closed streams played at least a second of sound at the fixtures' level"
else
    echo "$NAME: FAILED, $closed closed streams with a second of sound at the fixtures' level, not 2"
    status=1
fi
exit $status
