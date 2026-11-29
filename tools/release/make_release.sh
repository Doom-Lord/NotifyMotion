#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the Release app (ad-hoc signed, hardened runtime), checks it, and packs
# dist/NotifyMotion-<version>.dmg + dist/SHA256SUMS.txt. Usage: tools/release/make_release.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT=$PWD
DD=build/release
DIST=dist

xcodegen generate >/dev/null
xcodebuild -project NotifyMotion.xcodeproj -scheme NotifyMotion -configuration Release \
  -derivedDataPath "$DD" clean build | grep -E "error|warning: .*NotifyMotion|BUILD" || true
APP="$DD/Build/Products/Release/NotifyMotion.app"
[[ -d "$APP" ]] || { echo "build failed"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Contents/Info.plist")
echo "NotifyMotion $VERSION ($BUILD)"

# --- checks: signature, hardened runtime, exactly the documented entitlements, no debug hooks
codesign --verify --deep --strict "$APP"
FLAGS=$(codesign -dv "$APP" 2>&1 | sed -n 's/.*flags=\(0x[0-9a-f]*\)(\(.*\)).*/\2/p')
[[ "$FLAGS" == *runtime* ]] || { echo "hardened runtime missing: $FLAGS"; exit 1; }
ENTS=$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert json -o - - | python3 -c 'import json,sys; print(" ".join(sorted(k for k,v in json.load(sys.stdin).items() if v)))')
EXPECTED="com.apple.security.app-sandbox com.apple.security.device.camera com.apple.security.device.usb com.apple.security.files.user-selected.read-write com.apple.security.network.client"
[[ "$ENTS" == "$EXPECTED" ]] || { echo "unexpected entitlements: $ENTS"; exit 1; }
if strings "$APP/Contents/MacOS/NotifyMotion" | grep -q -E "NOTIFYMOTION_DEBUG|Simulate 100 Snapshot"; then
  echo "Debug-only code in the Release binary"; exit 1
fi
otool -L "$APP/Contents/MacOS/NotifyMotion" | tail -n +2 | grep -v -E "^\s+(/System/Library|/usr/lib)/" && { echo "non-system library linked"; exit 1; }
echo "checks OK: flags=$FLAGS, 5 entitlements, no debug hooks, system libraries only"

# --- DMG: the app, an Applications link, licence + notices
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/NotifyMotion.app"
ln -s /Applications "$STAGE/Applications"
cp LICENSE "$STAGE/LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$STAGE/THIRD_PARTY_NOTICES.md"
cat > "$STAGE/READ ME FIRST.txt" <<TXT
NotifyMotion $VERSION — drag NotifyMotion to Applications.

This build is ad-hoc signed and not notarised. The first time macOS blocks it:
open it once, click Done, then System Settings → Privacy & Security → "Open Anyway".
Or in Terminal: xattr -dr com.apple.quarantine /Applications/NotifyMotion.app

Setup guide, privacy, where data lives and how to uninstall:
https://github.com/Doom-Lord/NotifyMotion#readme
Source code (GPL-3.0-or-later): https://github.com/Doom-Lord/NotifyMotion
TXT
mkdir -p "$DIST"
DMG="$DIST/NotifyMotion-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "NotifyMotion $VERSION" -srcfolder "$STAGE" -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
(cd "$DIST" && shasum -a 256 "NotifyMotion-$VERSION.dmg" > SHA256SUMS.txt)
ls -l "$DMG"; cat "$DIST/SHA256SUMS.txt"
