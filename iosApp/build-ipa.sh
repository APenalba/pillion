#!/usr/bin/env bash
#
# Build a sideloadable, ad-hoc inside-out signed .ipa of Pillion (app + broadcast extension) for
# distribution *without* the App Store. Users install it with SideStore / AltStore / Sideloadly /
# TrollStore, which re-sign it with their own Apple ID on device.
#
# Usage:  ./build-ipa.sh [Debug|Release]   (default Release)
#
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

CONFIG="${1:-Release}"
DD="build/ipa"
SPM_CACHE="build/spm-cache"

# Assert app & extension Info.plist versions match (mismatch silently breaks the broadcast picker / widgets).
APP_VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' iosApp/Info.plist)
EXT_VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Extension/Info.plist)
WGT_VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' WidgetExtension/Info.plist)
APP_BLD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' iosApp/Info.plist)
EXT_BLD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Extension/Info.plist)
WGT_BLD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' WidgetExtension/Info.plist)
if [ "$APP_VER" != "$EXT_VER" ] || [ "$APP_BLD" != "$EXT_BLD" ] || [ "$APP_VER" != "$WGT_VER" ] || [ "$APP_BLD" != "$WGT_BLD" ]; then
  echo "error: version mismatch between iosApp ($APP_VER/$APP_BLD), Extension ($EXT_VER/$EXT_BLD), and WidgetExtension ($WGT_VER/$WGT_BLD)" >&2
  exit 1
fi

# CI / fresh clone: project.yml references the gitignored Signing.xcconfig, which xcodegen requires to
# exist. The IPA is built unsigned (CODE_SIGNING_ALLOWED=NO) then ad-hoc signed, so a no-signing stub is
# fine; a developer's real Signing.xcconfig (with their team) is kept when present.
[ -f Signing.xcconfig ] || printf 'CODE_SIGN_STYLE = Manual\nCODE_SIGNING_ALLOWED = NO\nDEVELOPMENT_TEAM =\n' > Signing.xcconfig

xcodegen generate >/dev/null
rm -rf "$DD" Payload Pillion.ipa

xcodebuild -project iosApp.xcodeproj -scheme iosApp -configuration "$CONFIG" \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DD" \
  -clonedSourcePackagesDirPath "$SPM_CACHE" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  build

APP=$(find "$DD/Build/Products" -maxdepth 2 -name 'iosApp.app' | head -1)
[ -n "$APP" ] || { echo "error: build produced no .app" >&2; exit 1; }

mkdir -p Payload
cp -R "$APP" Payload/

PAYAPP="Payload/iosApp.app"

# Strip non-global symbols in Release builds BEFORE codesigning to shrink the IPA and speed up
# SideStore/AltStore on-device re-signing.
if [ "$CONFIG" = "Release" ]; then
  strip -x "$PAYAPP/iosApp" 2>/dev/null || true
  find "$PAYAPP/PlugIns" -name '*.appex' -print0 2>/dev/null | while IFS= read -r -d '' appex; do
    BIN=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$appex/Info.plist" 2>/dev/null || true)
    [ -n "$BIN" ] && [ -f "$appex/$BIN" ] && strip -x "$appex/$BIN" 2>/dev/null || true
  done
fi

# Ad-hoc sign inside-out (embedded frameworks -> appex -> app) WITH --entitlements so:
# 1) Every Mach-O has a well-formed nested signature slot (re-signers replace cleanly rather than
#    synthesizing a broken appex seal that SIGKILLs on launch), and
# 2) The App Group entitlement survives CODE_SIGNING_ALLOWED=NO so SideStore/AltStore/Sideloadly
#    know to provision the shared container (live FPS telemetry, settings sync, debug logs).
if [ -d "$PAYAPP/Frameworks" ]; then
  find "$PAYAPP/Frameworks" \( -name '*.framework' -o -name '*.dylib' \) -print0 2>/dev/null | while IFS= read -r -d '' fw; do
    codesign --force --sign - --timestamp=none "$fw"
  done
fi

find "$PAYAPP/PlugIns" -name '*.appex' -print0 2>/dev/null | while IFS= read -r -d '' appex; do
  case "$(basename "$appex")" in
    PillionWidgets.appex) ENT_FILE="WidgetExtension/PillionWidgets.entitlements" ;;
    *) ENT_FILE="Extension/PillionBroadcast.entitlements" ;;
  esac
  codesign --force --sign - --timestamp=none --entitlements "$ENT_FILE" "$appex"
done
codesign --force --sign - --timestamp=none --entitlements iosApp/iosApp.entitlements "$PAYAPP"

# Verify signature integrity & embedded App Group entitlements on BOTH app and extension.
codesign --verify --deep --strict "$PAYAPP"
APP_ENTS=$(codesign -d --entitlements - --xml "$PAYAPP" 2>/dev/null || true)
grep -q 'group.app.pillion' <<< "$APP_ENTS" \
  || { echo "error: app missing group.app.pillion entitlement" >&2; exit 1; }
find "$PAYAPP/PlugIns" -name '*.appex' -print0 2>/dev/null | while IFS= read -r -d '' appex; do
  EXT_ENTS=$(codesign -d --entitlements - --xml "$appex" 2>/dev/null || true)
  grep -q 'group.app.pillion' <<< "$EXT_ENTS" \
    || { echo "error: $appex missing group.app.pillion entitlement" >&2; exit 1; }
done

[ -d "$PAYAPP/PlugIns/PillionBroadcast.appex" ] \
  || { echo "error: PillionBroadcast.appex missing from PlugIns" >&2; exit 1; }
[ -d "$PAYAPP/PlugIns/PillionWidgets.appex" ] \
  || { echo "error: PillionWidgets.appex missing from PlugIns" >&2; exit 1; }

[ -d "$PAYAPP/compose-resources/composeResources" ] \
  || { echo "error: Compose resources missing from app bundle" >&2; exit 1; }

echo "verified inside-out ad-hoc signature + App Group entitlements on app & extension"
lipo -info "$PAYAPP/iosApp" 2>/dev/null || true

zip -qry Pillion.ipa Payload
rm -rf Payload

echo "built: $(pwd)/Pillion.ipa  ($(du -h Pillion.ipa | cut -f1))"
echo "embedded extension: $(unzip -l Pillion.ipa | grep -c '\.appex/') files"
