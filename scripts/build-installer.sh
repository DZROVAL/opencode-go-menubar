#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
STAGE="$DIST/opencode-go-menubar-installer"
APP="$STAGE/OpenCodeGoMenuBar.app"
BUILD="$ROOT/build"

command -v swiftc >/dev/null 2>&1 || {
  echo "需要 Xcode Command Line Tools（swiftc）。" >&2
  exit 1
}

rm -rf "$DIST" "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$BUILD"

cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

swiftc -O -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI \
  "$ROOT/Sources/main.swift" \
  -o "$BUILD/OpenCodeGoMenuBar-arm64"

swiftc -O -target x86_64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI \
  "$ROOT/Sources/main.swift" \
  -o "$BUILD/OpenCodeGoMenuBar-x86_64"

lipo -create \
  "$BUILD/OpenCodeGoMenuBar-arm64" \
  "$BUILD/OpenCodeGoMenuBar-x86_64" \
  -output "$APP/Contents/MacOS/OpenCodeGoMenuBar"

codesign --force --deep --sign - "$APP"

cp "$ROOT/README.md" \
  "$ROOT/scripts/install.sh" \
  "$ROOT/scripts/uninstall.sh" \
  "$ROOT/scripts/install.command" \
  "$ROOT/scripts/uninstall.command" \
  "$ROOT/scripts/status.mjs" \
  "$STAGE/"

chmod 755 \
  "$STAGE/install.sh" \
  "$STAGE/uninstall.sh" \
  "$STAGE/install.command" \
  "$STAGE/uninstall.command" \
  "$STAGE/status.mjs" \
  "$APP/Contents/MacOS/OpenCodeGoMenuBar"

(
  cd "$DIST"
  ditto -c -k --sequesterRsrc --keepParent \
    opencode-go-menubar-installer \
    opencode-go-menubar-installer.zip
)

echo "Built: $DIST/opencode-go-menubar-installer.zip"
