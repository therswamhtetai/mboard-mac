#!/usr/bin/env bash
# Builds a lightweight distributable macOS .dmg for MBoard (without bundled model weights;
# users download their preferred local speech models directly from MBoard -> Models).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="$(awk '/MARKETING_VERSION:/ { gsub(/"/, "", $2); print $2; exit }' project.yml)"
VERSION="${VERSION:-0.1.0}"
ARCH="$(uname -m)"
DIST_DIR="$ROOT_DIR/dist"
STAGE_DIR="$ROOT_DIR/.build/dmg-stage"
DMG_NAME="MBoard-${VERSION}-${ARCH}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
BUILT_APP="$ROOT_DIR/.build/DerivedData/Build/Products/Release/MBoard.app"

echo "==> [1/4] Generating app icon & Xcode project"
python3 Scripts/generate-app-icon.py
xcodegen generate

echo "==> [2/4] Building Release MBoard.app"
SIGN_ID="-"
if security find-identity -v -p codesigning | grep -Fq "\"MBoard Local Dev\""; then
  SIGN_ID="MBoard Local Dev"
  echo "Using persistent local identity: $SIGN_ID"
else
  echo "Using ad-hoc signing (-)"
fi

xcodebuild -project MBoard.xcodeproj -scheme MBoard -configuration Release build \
  -derivedDataPath "$ROOT_DIR/.build/DerivedData" \
  CODE_SIGN_IDENTITY="$SIGN_ID" CODE_SIGNING_ALLOWED=YES \
  | tail -n 20

if [ ! -d "$BUILT_APP" ]; then
  echo "ERROR: Expected Release app bundle at $BUILT_APP" >&2
  exit 1
fi

echo "==> [3/4] Preparing clean DMG staging directory"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR" "$DIST_DIR"

ditto "$BUILT_APP" "$STAGE_DIR/MBoard.app"
codesign --force --deep --sign "$SIGN_ID" --entitlements MBoardApp/MBoard.entitlements "$STAGE_DIR/MBoard.app"
codesign --verify --deep --strict --verbose=2 "$STAGE_DIR/MBoard.app"
ln -s /Applications "$STAGE_DIR/Applications"

# Clean stray Finder metadata if any
find "$STAGE_DIR" -name '.DS_Store' -delete

echo "==> [4/4] Creating compressed UDZO disk image at $DMG_PATH"
rm -f "$DMG_PATH"
hdiutil create \
  -volname "MBoard" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

rm -rf "$STAGE_DIR"

echo "==> Verifying mounted DMG contents & app signature"
MOUNT_DIR="$(mktemp -d /tmp/mboard-dmg-verify.XXXXXX)"
cleanup_mount() {
  hdiutil detach "$MOUNT_DIR" -quiet 2>/dev/null || true
  rmdir "$MOUNT_DIR" 2>/dev/null || true
}
trap cleanup_mount EXIT

hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MOUNT_DIR" -quiet
test -d "$MOUNT_DIR/MBoard.app"
test -L "$MOUNT_DIR/Applications"
codesign --verify --deep --strict "$MOUNT_DIR/MBoard.app"
cleanup_mount
trap - EXIT

echo ""
echo "DMG created and verified successfully:"
ls -lh "$DMG_PATH"
