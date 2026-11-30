#!/bin/bash
# Builds Claude Bootstrap v3 cleanly in an isolated output directory.
# Zero manual path flags; never touches ~/Applications/Claude Bootstrap.app or /Applications/Claude.app.
set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
OUT_DIR="${1:-$REPO/build}"
mkdir -p "$OUT_DIR"

MODULE_CACHE="$OUT_DIR/swift-module-cache"
mkdir -p "$MODULE_CACHE"

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/claude-bootstrap-build.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT

APP="$STAGE/Claude Bootstrap.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/helpers"

cp "$REPO/native/Info.plist" "$APP/Contents/Info.plist"
cp "$REPO/daily/usage.py" "$APP/Contents/Resources/helpers/usage.py"
cp "$REPO/daily/cc_switch_readonly.py" "$APP/Contents/Resources/helpers/cc_switch_readonly.py"
cp "$REPO/daily/context_guard.py" "$APP/Contents/Resources/helpers/context_guard.py"
cp "$REPO/daily/pdf_read_hook.py" "$APP/Contents/Resources/helpers/pdf_read_hook.py"

echo "[build] Generating macOS squircle app icon..."
swift "$REPO/scripts/generate-app-icon.swift" "$STAGE/AppIcon.png"
ICONSET="$STAGE/AppIcon.iconset"
mkdir -p "$ICONSET"
for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$STAGE/AppIcon.png" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    dbl=$((sz * 2))
    sips -z "$dbl" "$dbl" "$STAGE/AppIcon.png" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

SDK=$(xcrun --sdk macosx --show-sdk-path)
ARCH=$(uname -m)

echo "[build] Compiling native PDFKit helper (BootstrapPDF)..."
swiftc -target "${ARCH}-apple-macosx14.0" -sdk "$SDK" \
    -module-cache-path "$MODULE_CACHE" \
    "$REPO/native/PDFTool.swift" \
    -o "$APP/Contents/MacOS/BootstrapPDF" \
    -framework AppKit -framework PDFKit -framework CryptoKit

echo "[build] Compiling Claude Bootstrap v3 SwiftUI console..."
swiftc -target "${ARCH}-apple-macosx14.0" -sdk "$SDK" \
    -module-cache-path "$MODULE_CACHE" \
    "$REPO"/native/src/*.swift \
    -o "$APP/Contents/MacOS/ClaudeBootstrap" \
    -framework AppKit -framework SwiftUI -framework Combine -framework CoreImage

SIGN_IDENTITY="${BOOTSTRAP_SIGN_IDENTITY:--}"
echo "[build] Signing bundle (identity: $SIGN_IDENTITY)..."
codesign --force --sign "$SIGN_IDENTITY" "$APP/Contents/MacOS/BootstrapPDF"
codesign --force --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

echo "[build] Running --self-test..."
"$APP/Contents/MacOS/ClaudeBootstrap" --self-test
"$APP/Contents/MacOS/BootstrapPDF" --version

TARGET_APP="$OUT_DIR/Claude Bootstrap.app"
rm -rf "$TARGET_APP"
ditto "$APP" "$TARGET_APP"
codesign --verify --deep --strict "$TARGET_APP"
echo "[build] Success: $TARGET_APP"
