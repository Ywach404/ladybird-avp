#!/bin/sh
# Renders the smoke pages to PNGs with Ladybird inside a single process on the
# Apple Vision Pro itself: the L1 done-when, the device twin of
# scripts/render-smoke-xrsimulator.sh.
#
# Builds Ladybird for the device (PLATFORM=xros
# scripts/build-ladybird-xrsimulator.sh), links the launcher as an app
# executable (launcher/app_main.cpp), assembles a minimal app bundle around
# it with Ladybird's resources and the local smoke page inside, signs it with
# the development team's provisioning profile, installs it, and launches it
# once per page, detached (lldb breaks the compositor XPC on visionOS). Each
# launch writes Documents/<name>.png and Documents/<name>.log in the app's
# data container; they are copied off to renders/device-<name>.png
# (gitignored) and build/render-device/<name>.log. As on the simulator, a
# local page whose clock reads a year before 2026 fails the run. The local
# page's launch also passes --probe (launcher/probe.cpp), and a third page,
# tests/render-smoke/wasm.html, fails the run unless its title says its
# WebAssembly checks passed.
#
# Usage: scripts/render-smoke-xros.sh [device]
#   device: a devicectl device identifier or name; default the first
#           connected physical Apple Vision Pro.
#   NETWORK_URL=<url>  the network page (default https://example.com/);
#                      empty to render the local page only.
#   SKIP_BUILD=1       use the app executable already built.
#   TEAM=<id>          the development team (default: the team of the only
#                      Apple Development identity in the keychain).
#   PROFILE=<path>     the provisioning profile (default: the newest
#                      unexpired one of TEAM for BUNDLE_ID, else the team's
#                      wildcard).
#   WAIT_S=n           how long to wait for a render (default 120).
#
# The bundle identifier is neutral on purpose: no person's name or domain.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$ROOT/build/ladybird-xros
STAGE=$ROOT/build/render-device
RENDERS=$ROOT/renders
NETWORK_URL=${NETWORK_URL-https://example.com/}
WAIT_S=${WAIT_S:-120}
BUNDLE_ID=local.port.ladybird
EXE=ladybird-avp-render
APP=$STAGE/$EXE.app

if [ "${SKIP_BUILD:-0}" != 1 ]; then
    PLATFORM=xros "$ROOT/scripts/build-ladybird-xrsimulator.sh"
    if [ -f "$HOME/.cargo/env" ]; then
        . "$HOME/.cargo/env"
    fi
    export RUSTUP_TOOLCHAIN=1.98.0
    export PKG_CONFIG_LIBDIR=$ROOT/build/vcpkg_installed-xros/arm64-xros/lib/pkgconfig:$ROOT/build/vcpkg_installed-xros/arm64-xros/share/pkgconfig
    start=$(date +%s)
    ninja -C "$OUT" ladybird-avp-render-app > "$OUT/logs/launcher-app.log" 2>&1 \
        || { grep -E 'error:|FAILED|Undefined' "$OUT/logs/launcher-app.log" | head -40; exit 1; }
    echo "app executable linked in $(( $(date +%s) - start )) s"
fi

BIN=$OUT/bin/ladybird-avp-render-app
[ -x "$BIN" ] || { echo "error: $BIN not built" >&2; exit 1; }
# platform 11 is XROS; vtool prints its name.
vtool -show-build "$BIN" | grep -q 'platform VISIONOS$' || { echo "error: $BIN is not a visionOS device binary" >&2; vtool -show-build "$BIN" >&2; exit 1; }

# 1. The bundle: a flat iOS-style app with the executable at the top, Ladybird's
# resources in share/Lagom (patches/ladybird/0008 looks there when the
# executable sits in an .app) and the smoke page in render-smoke/.
rm -rf "$STAGE"
mkdir -p "$APP/share/Lagom" "$APP/render-smoke" "$RENDERS"
cp "$BIN" "$APP/$EXE"
cp -R "$ROOT/build/ladybird-src-xros/Base/res/" "$APP/share/Lagom/"
cp -R "$ROOT/tests/render-smoke/" "$APP/render-smoke/"
cat > "$APP/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>$EXE</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleName</key>
	<string>ladybird-avp</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.1</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>CFBundleSupportedPlatforms</key>
	<array>
		<string>XROS</string>
	</array>
	<key>MinimumOSVersion</key>
	<string>26.0</string>
	<key>UIDeviceFamily</key>
	<array>
		<integer>7</integer>
	</array>
	<key>UIFileSharingEnabled</key>
	<true/>
</dict>
</plist>
EOF
plutil -lint -s "$APP/Info.plist"

# 2. Signing. The profile's own entitlements, with the concrete application
# identifier when the profile is a wildcard: installd rejects an app signed
# with TEAM.* as its identifier, and one that claims an entitlement the
# profile does not grant.
IDENTITY_LINE=$(security find-identity -v -p codesigning | grep '"Apple Development' | head -1)
IDENTITY=$(echo "$IDENTITY_LINE" | awk '{print $2}')
[ -n "$IDENTITY" ] || { echo "error: no Apple Development signing identity in the keychain" >&2; exit 1; }
if [ -z "${TEAM:-}" ]; then
    TEAM=$(security find-certificate -c "$(echo "$IDENTITY_LINE" | sed 's/.*"\(.*\)"/\1/')" -p \
        | openssl x509 -noout -subject -nameopt multiline | sed -n 's/ *organizationalUnitName *= *//p' | head -1)
fi
[ -n "$TEAM" ] || { echo "error: no team id; set TEAM" >&2; exit 1; }
ENT=$STAGE/entitlements.plist
if [ -z "${PROFILE:-}" ]; then
    PROFILE=$(python3 - "$TEAM" "$BUNDLE_ID" <<'PY'
import datetime, glob, os, plistlib, subprocess, sys
team, bundle = sys.argv[1:]
best = {}
for path in glob.glob(os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles/*.mobileprovision")) + \
        glob.glob(os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles/*.mobileprovision")):
    data = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True).stdout
    try:
        p = plistlib.loads(data)
    except Exception:
        continue
    if team not in p.get("TeamIdentifier", []) or "xrOS" not in p.get("Platform", []):
        continue
    if p["ExpirationDate"] < datetime.datetime.now():
        continue
    app_id = p["Entitlements"].get("application-identifier", "")
    kind = "exact" if app_id == f"{team}.{bundle}" else "wild" if app_id == f"{team}.*" else None
    if kind and (kind not in best or p["CreationDate"] > best[kind][0]):
        best[kind] = (p["CreationDate"], path)
for kind in ("exact", "wild"):
    if kind in best:
        print(best[kind][1])
        break
PY
)
fi
[ -n "$PROFILE" ] || { echo "error: no unexpired visionOS profile of team $TEAM for $BUNDLE_ID or *; set PROFILE" >&2; exit 1; }
echo "profile $(basename "$PROFILE")"
security cms -D -i "$PROFILE" | plutil -extract Entitlements xml1 -o "$ENT" -
/usr/libexec/PlistBuddy -c "Set :application-identifier $TEAM.$BUNDLE_ID" "$ENT"
if /usr/libexec/PlistBuddy -c "Print :keychain-access-groups" "$ENT" >/dev/null 2>&1; then
    /usr/libexec/PlistBuddy -c "Delete :keychain-access-groups" -c "Add :keychain-access-groups array" \
        -c "Add :keychain-access-groups:0 string $TEAM.$BUNDLE_ID" "$ENT"
fi
# LibGC reserves its 32 GiB heap region at startup (patches/ladybird/0011
# reserves it alone at an aligned address). Without this entitlement an app
# on the device gets at most about 14 GiB in one reservation, and WebContent
# aborts in GC::BlockAllocator::heap_region_start() with ENOMEM. The team's
# wildcard profile cannot carry it; a profile for BUNDLE_ID itself can.
if ! /usr/libexec/PlistBuddy -c "Print :com.apple.developer.kernel.extended-virtual-addressing" "$ENT" >/dev/null 2>&1; then
    echo "warning: $(basename "$PROFILE") does not grant com.apple.developer.kernel.extended-virtual-addressing;"
    echo "         the render will abort when LibGC reserves its heap region. See DEVLOG (L1)."
fi
cp "$PROFILE" "$APP/embedded.mobileprovision"
codesign --force --timestamp=none --entitlements "$ENT" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

# 3. The device.
DEVICE=${1:-$(xcrun devicectl list devices 2>/dev/null | awk '/Apple Vision Pro/ && /physical/ && / connected / { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{4}-/) { print $i; exit } }')}
[ -n "$DEVICE" ] || { echo "error: no connected Apple Vision Pro; connect one or pass its identifier" >&2; exit 1; }
echo "device $DEVICE"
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
    # "connection was invalidated", where the same command by hand worked
    # (cause not known), so a failed launch call is retried a few times.
    launch_start=$(date +%s)
    run=$name-$(date +%s)-$$
    attempt=1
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
    if [ "$state" = done ] && copy_from "$name.png" "$png" && [ -s "$png" ]; then
        grep -E '^\[timing\]|^\[page\] title: render smoke clock' "$log" | tail -2 | sed "s/^/$name: /"
        echo "$name: rendered on the device in $(( $(date +%s) - started )) s wall; PNG $png"
        return 0
    fi
    echo "$name: FAILED ($state after $(( $(date +%s) - started )) s), see $log"
    [ -f "$log" ] && tail -15 "$log"
    return 1
}

pages="local-file wasm"
render local-file local --probe || true
render wasm local:wasm.html || true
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
