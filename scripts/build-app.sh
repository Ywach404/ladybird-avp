#!/bin/sh
# Builds the visionOS app: Ladybird's libraries, the app executable
# (launcher/app_main.cpp, the SwiftUI shell in launcher/ui, every service
# main), and the app bundle around it, signed.
#
# One app, two modes: launched with no arguments (a tap in the Home View) it
# is the browser; launched with a page to render it is the render smoke test
# (scripts/render-smoke-xros.sh). See launcher/app_main.cpp.
#
# Usage: scripts/build-app.sh
#   PLATFORM=xrsimulator (the default) or xros (the Apple Vision Pro).
#   SKIP_BUILD=1       bundle the executable already built.
#   TEAM=<id>          xros: the development team (default: the team of the
#                      only Apple Development identity in the keychain).
#   TSAN=1             xrsimulator: the app built with ThreadSanitizer, from
#                      build/ladybird-xrsimulator-tsan into
#                      build/app-xrsimulator-tsan (for
#                      scripts/multi-view-smoke-xrsimulator.sh; not installed).
#   ASAN=1             the same with AddressSanitizer, build/app-xrsimulator-asan.
#   PROFILE=<path>     xros: the provisioning profile (default: the newest
#                      unexpired one of TEAM for BUNDLE_ID, else the team's
#                      wildcard).
#
# Output: build/app-$PLATFORM/ladybird-avp.app. The bundle carries Ladybird's
# own resources (BSD 2-Clause, from the pinned checkout), the start page and
# the smoke pages from this repository, the synthetic media the media smoke
# page plays (scripts/make-media-fixtures.sh), and nothing else.
#
# The bundle identifier is neutral on purpose: no person's name or domain.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PLATFORM=${PLATFORM:-xrsimulator}
case $PLATFORM in
    xrsimulator) SRC=$ROOT/build/ladybird-src; VTOOL_PLATFORM=VISIONOSSIMULATOR ;;
    xros) SRC=$ROOT/build/ladybird-src-xros; VTOOL_PLATFORM=VISIONOS ;;
    *) echo "error: PLATFORM must be xrsimulator or xros, not $PLATFORM" >&2; exit 1 ;;
esac
OUT=$ROOT/build/ladybird-$PLATFORM
STAGE=$ROOT/build/app-$PLATFORM
if [ "${TSAN:-0}" = 1 ]; then
    [ "$PLATFORM" = xrsimulator ] || { echo "error: TSAN=1 is for the simulator" >&2; exit 1; }
    OUT=$OUT-tsan
    STAGE=$STAGE-tsan
fi
if [ "${ASAN:-0}" = 1 ]; then
    [ "$PLATFORM" = xrsimulator ] || { echo "error: ASAN=1 is for the simulator" >&2; exit 1; }
    OUT=$OUT-asan
    STAGE=$STAGE-asan
fi
BUNDLE_ID=local.port.ladybird
EXE=ladybird-avp
APP=$STAGE/$EXE.app

if [ "${SKIP_BUILD:-0}" != 1 ]; then
    PLATFORM=$PLATFORM TSAN=${TSAN:-0} ASAN=${ASAN:-0} "$ROOT/scripts/build-ladybird-xrsimulator.sh"
    if [ -f "$HOME/.cargo/env" ]; then
        . "$HOME/.cargo/env"
    fi
    export RUSTUP_TOOLCHAIN=1.98.0
    export PKG_CONFIG_LIBDIR=$ROOT/build/vcpkg_installed-$PLATFORM/arm64-$PLATFORM/lib/pkgconfig:$ROOT/build/vcpkg_installed-$PLATFORM/arm64-$PLATFORM/share/pkgconfig
    start=$(date +%s)
    ninja -C "$OUT" ladybird-avp-app > "$OUT/logs/app.log" 2>&1 \
        || { grep -E 'error:|FAILED|Undefined' "$OUT/logs/app.log" | head -40; exit 1; }
    echo "app executable linked in $(( $(date +%s) - start )) s"
fi

BIN=$OUT/bin/ladybird-avp-app
[ -x "$BIN" ] || { echo "error: $BIN not built" >&2; exit 1; }
vtool -show-build "$BIN" | grep -q "platform $VTOOL_PLATFORM\$" || { echo "error: $BIN is not a $PLATFORM binary" >&2; vtool -show-build "$BIN" >&2; exit 1; }

# 1. The bundle: a flat app with the executable at the top, Ladybird's
# resources in share/Lagom (patches/ladybird/0008 looks there when the
# executable sits in an .app), the start page, and the smoke pages.
# Only the bundle is replaced: the run scripts keep their logs beside it.
rm -rf "$APP"
mkdir -p "$APP/share/Lagom" "$APP/start" "$APP/render-smoke" "$APP/ui-smoke"
cp "$BIN" "$APP/$EXE"
cp -R "$SRC/Base/res/" "$APP/share/Lagom/"
cp -R "$ROOT/launcher/ui/start/" "$APP/start/"
cp -R "$ROOT/tests/render-smoke/" "$APP/render-smoke/"
cp -R "$ROOT/tests/ui-smoke/" "$APP/ui-smoke/"
"$ROOT/scripts/make-media-fixtures.sh" "$APP/ui-smoke/media"
case $PLATFORM in
    xrsimulator) SUPPORTED=XRSimulator ;;
    xros) SUPPORTED=XROS ;;
esac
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
	<key>CFBundleDisplayName</key>
	<string>Ladybird</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.2</string>
	<key>CFBundleVersion</key>
	<string>2</string>
	<key>CFBundleSupportedPlatforms</key>
	<array>
		<string>$SUPPORTED</string>
	</array>
	<key>MinimumOSVersion</key>
	<string>26.0</string>
	<key>UIDeviceFamily</key>
	<array>
		<integer>7</integer>
	</array>
	<key>UIFileSharingEnabled</key>
	<true/>
	<key>UIApplicationSceneManifest</key>
	<dict>
		<key>UIApplicationSupportsMultipleScenes</key>
		<true/>
		<key>UIApplicationPreferredDefaultSceneSessionRole</key>
		<string>UIWindowSceneSessionRoleApplication</string>
		<key>UISceneConfigurations</key>
		<dict/>
	</dict>
	<key>UILaunchScreen</key>
	<dict/>
	<key>UTExportedTypeDeclarations</key>
	<array>
		<dict>
			<key>UTTypeIdentifier</key>
			<string>$BUNDLE_ID.tab</string>
			<key>UTTypeDescription</key>
			<string>Browser tab</string>
			<key>UTTypeConformsTo</key>
			<array>
				<string>public.data</string>
			</array>
		</dict>
	</array>
</dict>
</plist>
EOF
plutil -lint -s "$APP/Info.plist"

# 2. Signing. The simulator takes an ad hoc signature. The device takes the
# profile's own entitlements, with the concrete application identifier when
# the profile is a wildcard: installd rejects an app signed with TEAM.* as
# its identifier, and one that claims an entitlement the profile does not
# grant.
if [ "$PLATFORM" = xrsimulator ]; then
    codesign --force --sign - --timestamp=none "$APP"
    echo "bundled $APP ($(du -sh "$APP" | cut -f1))"
    exit 0
fi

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
    echo "         WebContent will abort when LibGC reserves its heap region. See DEVLOG (L1)."
fi
cp "$PROFILE" "$APP/embedded.mobileprovision"
codesign --force --timestamp=none --entitlements "$ENT" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "bundled and signed $APP ($(du -sh "$APP" | cut -f1))"
