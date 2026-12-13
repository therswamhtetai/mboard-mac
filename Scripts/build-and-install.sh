#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/5] Generating app icon & Xcode project"
python3 Scripts/generate-app-icon.py
xcodegen generate

echo "==> [2/5] Running MBoardCore unit tests"
swift test --package-path Package

echo "==> [3/5] Running MBoardApp tests"
xcodebuild -project MBoard.xcodeproj -scheme MBoard -configuration Debug test \
  -derivedDataPath "$ROOT_DIR/.build/DerivedData" \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES \
  | xcpretty 2>/dev/null || xcodebuild -project MBoard.xcodeproj -scheme MBoard -configuration Debug test \
  -derivedDataPath "$ROOT_DIR/.build/DerivedData" \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES

echo "==> [4/5] Building Release MBoard.app"
SIGN_ID="-"
if security find-identity -v -p codesigning | grep -Fq "\"MBoard Local Dev\""; then
  SIGN_ID="MBoard Local Dev"
  echo "Using persistent local identity: $SIGN_ID"
else
  echo "Using ad-hoc signing (-) — run Scripts/create-local-cert.sh for persistent permission survival."
fi

xcodebuild -project MBoard.xcodeproj -scheme MBoard -configuration Release build \
  -derivedDataPath "$ROOT_DIR/.build/DerivedData" \
  CODE_SIGN_IDENTITY="$SIGN_ID" CODE_SIGNING_ALLOWED=YES \
  | tail -n 20

BUILT_APP="$ROOT_DIR/.build/DerivedData/Build/Products/Release/MBoard.app"
INSTALL_APP="/Applications/MBoard.app"

echo "==> [5/5] Installing & verifying $INSTALL_APP"
rm -rf "$INSTALL_APP"
ditto "$BUILT_APP" "$INSTALL_APP"
codesign --force --deep --sign "$SIGN_ID" --entitlements MBoardApp/MBoard.entitlements "$INSTALL_APP"
codesign --verify --deep --strict --verbose=2 "$INSTALL_APP"

echo "Installed cleanly at $INSTALL_APP"
ls -la "$INSTALL_APP/Contents/Resources/"
