#!/bin/bash
# Build a universal (Apple Silicon + Intel) Bufer.app and pack it as dist/Bufer.dmg and dist/Bufer.zip.
# Usage: scripts/package.sh [version]
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-}"

ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/Bufer"

rm -rf dist
APP=dist/Bufer.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Bufer"
cp Info.plist "$APP/Contents/Info.plist"
# Rendered from assets/AppIcon.svg (see the note in that file).
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [ -n "$VERSION" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
fi

# Signed with "Bufer Dev" (BUFER_SIGN_IDENTITY overrides): the in-app updater installs nothing
# else. Without an Apple Developer ID macOS still asks once to confirm the first launch (see README).
IDENTITY="${BUFER_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && security find-certificate -c "Bufer Dev" >/dev/null 2>&1; then
    IDENTITY="Bufer Dev"
fi
codesign --force --sign "${IDENTITY:--}" "$APP"
scripts/check-release-signature.sh "$APP"

ditto -c -k --keepParent "$APP" dist/Bufer.zip

STAGE=dist/dmg
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname Bufer -srcfolder "$STAGE" -ov -format UDZO dist/Bufer.dmg
rm -rf "$STAGE"
echo "Packed: dist/Bufer.dmg, dist/Bufer.zip"
