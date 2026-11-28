#!/bin/sh
# Runs the browser on the Apple Vision Pro: builds and signs the app
# (PLATFORM=xros scripts/build-app.sh), installs it, and launches it with no
# page to render, detached (lldb breaks the compositor XPC on visionOS), so
# it opens as the browser, the same as a tap in the Home View.
#
# The app logs to Documents/ui.log in its container; it is copied off to
# build/app-xros/<name>.log. With UI_SCRIPT set, the launch runs that script
# (launcher/ui/UIScript.swift lists the commands), the wait ends when it logs
# done, and its snapshots are copied to renders/ui-device-<name>-*.png.
# There is no screenshot of the headset's view from here: what the window
# looks like is checked on the headset.
#
# Usage: scripts/browser-xros.sh [name] [device]
#   START_URL=<url | bundle:path>  the first page (default: the start page).
#   UI_SCRIPT="cmd; cmd; ..."      commands to run once the window is up.
#   UI_SCRIPT_FILE=<path>          the same, one command per line, from a file
#                                  (lines starting with # are left out);
#                                  tests/ui-smoke/spatial.uiscript is one.
#   SHOW_TARGETS=1                 outline the gaze targets, so that a
#                                  screenshot shows where they are.
#   WAIT_S=n                       how long to wait (default 60).
#   SKIP_BUILD, TEAM, PROFILE:     as scripts/build-app.sh takes them.
#   LADYBIRD_AVP_SCALE=n           pixels per point instead of the window's.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
if [ -n "${UI_SCRIPT_FILE:-}" ]; then
    UI_SCRIPT=$(grep -v '^[[:space:]]*#' "$UI_SCRIPT_FILE" | grep -v '^[[:space:]]*$' | tr '\n' ';')
fi
NAME=${1:-session}
STAGE=$ROOT/build/app-xros
RENDERS=$ROOT/renders
WAIT_S=${WAIT_S:-60}
BUNDLE_ID=local.port.ladybird

PLATFORM=xros "$ROOT/scripts/build-app.sh"

DEVICE=${2:-$(xcrun devicectl list devices 2>/dev/null | awk '/Apple Vision Pro/ && /physical/ && / connected / { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{4}-/) { print $i; exit } }')}
[ -n "$DEVICE" ] || { echo "error: no connected Apple Vision Pro; connect one or pass its identifier" >&2; exit 1; }
echo "device $DEVICE"
# A locked headset (not worn) accepts an install but blocks every launch for
# minutes and then fails with CoreDeviceError 3, "connection was
# invalidated", so a launch is not attempted, or retried, until it is
# unlocked.
lock_state=$(xcrun devicectl device info lockState --device "$DEVICE" 2>&1 || true)
if printf '%s\n' "$lock_state" | grep -q 'passcodeRequired: true'; then
    echo "the headset is locked: put it on and unlock it" >&2
    exit 1
fi
start=$(date +%s)
xcrun devicectl device install app --device "$DEVICE" "$STAGE/ladybird-avp.app" > "$STAGE/install.log" 2>&1 \
    || { cat "$STAGE/install.log"; exit 1; }
echo "installed in $(( $(date +%s) - start )) s"

copy_from() {
    xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
        --domain-identifier "$BUNDLE_ID" --source "Documents/$1" --destination "$2" > /dev/null 2>&1
}

run=$NAME-$(date +%s)-$$
# The app starts every line of the scripted session with this secret, and only
# those lines are believed: a page can write to the same log and could
# otherwise forge "[check] PASS", "done" or a snapshot line.
nonce=$(openssl rand -hex 16)
env_json=$(python3 -c 'import json, sys; print(json.dumps({k: v for k, v in zip(sys.argv[1::2], sys.argv[2::2]) if v}))' \
    LADYBIRD_AVP_RUN "$run" LADYBIRD_AVP_LOG_NONCE "$nonce" LADYBIRD_AVP_START_URL "${START_URL:-}" LADYBIRD_AVP_UI_SCRIPT "${UI_SCRIPT:-}" \
    LADYBIRD_AVP_SCALE "${LADYBIRD_AVP_SCALE:-}" LADYBIRD_AVP_SHOW_TARGETS "${SHOW_TARGETS:-}")
xcrun devicectl device process launch --device "$DEVICE" --terminate-existing \
    --environment-variables "$env_json" "$BUNDLE_ID" > "$STAGE/$NAME-launch.log" 2>&1 \
    || { cat "$STAGE/$NAME-launch.log"; exit 1; }
started=$(date +%s)
echo "$NAME: launched"

log=$STAGE/$NAME.log
rm -f "$log"
while [ $(( $(date +%s) - started )) -lt "$WAIT_S" ]; do
    sleep 3
    copy_from ui.log "$log" || continue
    grep -qx "\[app\] run $run" "$log" || continue
    if [ -n "${UI_SCRIPT:-}" ] && grep -q "^$nonce \[script\] done\$" "$log"; then
        break
    fi
    if grep -qE 'VERIFICATION FAILED|ASSERTION FAILED|UNEXPECTED ERROR|panicked at' "$log"; then
        echo "$NAME: FAILED, the app aborted"
        break
    fi
done

mkdir -p "$RENDERS"
if [ -f "$log" ]; then
    trusted=$STAGE/$NAME.session.log
    sed -n "s/^$nonce //p" "$log" > "$trusted"
    sed -n 's|^\[script\] snapshot [0-9x]* to .*/Documents/\([^/]*\.png\)$|\1|p' "$trusted" | while IFS= read -r snapshot; do
        case $snapshot in
            *[!A-Za-z0-9_.-]* | *..*) echo "$NAME: skipped a snapshot named $snapshot"; continue ;;
        esac
        copy_from "$snapshot" "$RENDERS/ui-device-$NAME-$snapshot" && echo "$NAME: snapshot $RENDERS/ui-device-$NAME-$snapshot"
    done
    grep -E '^\[frames\]|^\[ui\]|VERIFICATION|ASSERTION|UNEXPECTED|panicked' "$log" | sed "s/^/$NAME: (engine) /"
    sed "s/^/$NAME: /" "$trusted"
    echo "$NAME: log $log"
    passed=$(grep -c '^\[check\] PASS' "$trusted" || true)
    failed=$(grep -c '^\[check\] FAIL' "$trusted" || true)
    if [ $(( passed + failed )) -gt 0 ]; then
        echo "$NAME: checks: $passed passed, $failed failed"
    fi
    [ "$failed" -eq 0 ] || exit 1
else
    echo "$NAME: FAILED, no log from this launch after $WAIT_S s"
    exit 1
fi
