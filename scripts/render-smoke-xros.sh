#!/bin/sh
# Renders the smoke pages to PNGs with Ladybird inside a single process on the
# Apple Vision Pro itself: the L1 done-when, the device twin of
# scripts/render-smoke-xrsimulator.sh.
#
# Builds and signs the app for the device (PLATFORM=xros
# scripts/build-app.sh: Ladybird's libraries, the app executable, the bundle
# with Ladybird's resources and the local smoke page inside, signed with the
# development team's provisioning profile), installs it, and launches it
# once per page with the page as its arguments, detached (lldb breaks the compositor XPC on visionOS). Each
# launch writes Documents/<name>.png and Documents/<name>.log in the app's
# data container; they are copied off to renders/device-<name>.png
# (gitignored) and build/render-device/<name>.log. As on the simulator, a
# local page whose clock reads a year before 2026 fails the run. The local
# page's launch also passes --probe (launcher/probe.cpp), and a third page,
# tests/render-smoke/wasm.html, fails the run unless its title says its
# WebAssembly checks passed, and so does a fourth,
# tests/render-smoke/cage-full.html, for its full cage checks.
#
# Usage: scripts/render-smoke-xros.sh [device]
#   device: a devicectl device identifier or name; default the first
#           connected physical Apple Vision Pro.
#   NETWORK_URL=<url>  the network page (default https://example.com/);
#                      empty to render the local page only.
#   SKIP_BUILD, TEAM, PROFILE: as scripts/build-app.sh takes them.
#   WAIT_S=n           how long to wait for a render (default 120).
#
# The bundle identifier is neutral on purpose: no person's name or domain.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
STAGE=$ROOT/build/render-device
RENDERS=$ROOT/renders
NETWORK_URL=${NETWORK_URL-https://example.com/}
WAIT_S=${WAIT_S:-120}
BUNDLE_ID=local.port.ladybird

# The app is the browser's (scripts/build-app.sh): launched with a page to
# render, its entry point (launcher/app_main.cpp) runs the render instead.
PLATFORM=xros "$ROOT/scripts/build-app.sh"
APP=$ROOT/build/app-xros/ladybird-avp.app
rm -rf "$STAGE"
mkdir -p "$STAGE" "$RENDERS"

# The device.
DEVICE=${1:-$(xcrun devicectl list devices 2>/dev/null | awk '/Apple Vision Pro/ && /physical/ && / connected / { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{4}-/) { print $i; exit } }')}
[ -n "$DEVICE" ] || { echo "error: no connected Apple Vision Pro; connect one or pass its identifier" >&2; exit 1; }
echo "device $DEVICE"
# A locked headset (not worn) accepts an install but blocks every launch for
# minutes and then fails with CoreDeviceError 3, "connection was
# invalidated", so a launch is not attempted, or retried, until it is
# unlocked. It is checked before the install and before every launch call,
# since the headset can lock again mid-run when it is taken off. A lock state
# that cannot be read is not taken as locked.
stop_if_locked() {
    lock_state=$(xcrun devicectl device info lockState --device "$DEVICE" 2>&1 || true)
    if printf '%s\n' "$lock_state" | grep -q 'passcodeRequired: true'; then
        echo "the headset is locked: put it on and unlock it" >&2
        exit 1
    fi
}
stop_if_locked
start=$(date +%s)
xcrun devicectl device install app --device "$DEVICE" "$APP" > "$STAGE/install.log" 2>&1 \
    || { cat "$STAGE/install.log"; exit 1; }
echo "installed in $(( $(date +%s) - start )) s"

copy_from() {
    xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
        --domain-identifier "$BUNDLE_ID" --source "Documents/$1" --destination "$2" > /dev/null 2>&1
}

# render <name> <url | local>: one launch, detached, then the log is copied
# off until it shows the launcher's timing line (done) or an error, or the
# wait runs out.
render() {
    name=$1
    page=$2
    shift 2
    log=$STAGE/$name.log
    png=$RENDERS/device-$name.png
    rm -f "$log" "$png"
    # The launch call itself has once blocked for minutes before the process
    # ran (cause not known), so the render's wait starts once it returns.
    # A launch call from this script has failed with CoreDeviceError 3,
    # "connection was invalidated"; a locked headset caused it (stop_if_locked
    # ends the run then), and other failures are retried a few times.
    launch_start=$(date +%s)
    run=$name-$(date +%s)-$$
    attempt=1
    stop_if_locked
    until xcrun devicectl device process launch --device "$DEVICE" --terminate-existing \
            --environment-variables "{\"LADYBIRD_AVP_RUN\": \"$run\"}" "$BUNDLE_ID" "$name" "$page" --timeout-s 60 "$@" \
            > "$STAGE/$name-launch.log" 2>&1; do
        echo "$name: launch attempt $attempt failed: $(grep -m1 -iE 'error|invalid' "$STAGE/$name-launch.log")"
        if [ "$attempt" -ge 4 ]; then
            cat "$STAGE/$name-launch.log"
            return 1
        fi
        attempt=$((attempt + 1))
        sleep 3
        stop_if_locked
    done
    started=$(date +%s)
    echo "$name: launched (the launch call took $(( started - launch_start )) s)"
    state=waiting
    while [ $(( $(date +%s) - started )) -lt "$WAIT_S" ]; do
        # A log from an earlier launch is ignored: the app writes this launch's name first.
        if copy_from "$name.log" "$log" && grep -qx "\[app\] run $run" "$log"; then
            if grep -q '^\[timing\]' "$log"; then
                state=done
                break
            fi
            if grep -qE '^\[launcher\] (error|screenshot failed)|VERIFICATION FAILED|ASSERTION FAILED|UNEXPECTED ERROR|panicked at' "$log"; then
                state=failed
                break
            fi
        fi
        sleep 2
    done
    if [ "$state" = done ] && [ "$name" = local-file ]; then
        # As on the simulator: the local page puts its clock's year in its
        # title, and a clock reading zero (1970) fails the run.
        year=$(sed -n 's/^\[page\] title: render smoke clock year=\([0-9]*\).*/\1/p' "$log" | tail -1)
        if [ -z "$year" ] || [ "$year" -lt 2026 ]; then
            echo "$name: the page's clock reads year '${year:-none}' (expected 2026 or later)"
            state=bad-clock
        fi
    fi
    if [ "$state" = done ] && [ "$name" = wasm ]; then
        grep '^\[page\] title: wasm smoke' "$log" | tail -1 | sed "s/^/$name: /"
        grep -q '^\[page\] title: wasm smoke ok' "$log" || state=wasm-checks-failed
    fi
    if [ "$state" = done ] && [ "$name" = cage-full ]; then
        grep '^\[page\] title: cage smoke' "$log" | tail -1 | sed "s/^/$name: /"
        grep -q '^\[page\] title: cage smoke ok' "$log" || state=cage-checks-failed
    fi
    if [ "$state" = done ] && copy_from "$name.png" "$png" && [ -s "$png" ]; then
        grep -E '^\[timing\]|^\[page\] title: render smoke clock' "$log" | tail -2 | sed "s/^/$name: /"
        echo "$name: rendered on the device in $(( $(date +%s) - started )) s wall; PNG $png"
        return 0
    fi
    echo "$name: FAILED ($state after $(( $(date +%s) - started )) s), see $log"
    [ -f "$log" ] && tail -15 "$log"
    return 1
}

pages="local-file wasm cage-full"
render local-file local --probe || true
render wasm local:wasm.html || true
# Its checks run after the load (promises), so the screenshot waits for them.
render cage-full local:cage-full.html --settle-ms 5000 || true
if [ -n "$NETWORK_URL" ]; then
    host=$(printf '%s\n' "$NETWORK_URL" | sed -e 's|^[a-z]*://||' -e 's|[/:?#].*||' -e 's|\.|-|g')
    pages="$pages $host"
    render "$host" "$NETWORK_URL" || true
fi

# The verdict comes from what is on disk, not from the render function's
# status: a page without a fresh PNG fails the run.
failed=0
for page in $pages; do
    if [ ! -s "$RENDERS/device-$page.png" ]; then
        echo "FAILED: no renders/device-$page.png"
        failed=$((failed + 1))
    fi
done
if [ "$failed" -ne 0 ]; then
    echo "$failed of $(echo $pages | wc -w | tr -d ' ') pages failed on the device"
    exit 1
fi
echo "all pages rendered on the device"
