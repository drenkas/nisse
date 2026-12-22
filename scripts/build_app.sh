#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="Nisse"
BUNDLE_ID="com.nisse.monitor"
MIN_MACOS="14.0"
VERSION="0.1.0"
BUILD_NUMBER="1"

echo "Building release binaries..."
swift build -c release --product NisseApp
swift build -c release --product NisseFanHelper

BIN_DIR="$(swift build -c release --show-bin-path)"
APP_BIN="$BIN_DIR/NisseApp"
HELPER_BIN="$BIN_DIR/NisseFanHelper"

APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
HELPERS_DIR="$CONTENTS_DIR/Helpers"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Packaging ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$HELPERS_DIR" "$RESOURCES_DIR"

cp "$APP_BIN" "$MACOS_DIR/NisseApp"
chmod +x "$MACOS_DIR/NisseApp"

cp "$HELPER_BIN" "$HELPERS_DIR/nisse-fan-helper"
chmod +x "$HELPERS_DIR/nisse-fan-helper"

ICON_PLIST_ENTRY=""
if [[ -f "$ROOT_DIR/assets/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/assets/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
    ICON_PLIST_ENTRY="    <key>CFBundleIconFile</key>
    <string>AppIcon</string>"
elif [[ -f "$ROOT_DIR/assets/icon.svg" ]]; then
    # Attempt to convert SVG to AppIcon.icns using available macOS tools.
    TMP_ICON_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_ICON_DIR"' EXIT
    BASE_PNG="$TMP_ICON_DIR/icon_1024.png"

    if command -v rsvg-convert >/dev/null 2>&1; then
        rsvg-convert -w 1024 -h 1024 "$ROOT_DIR/assets/icon.svg" -o "$BASE_PNG" || true
    elif command -v qlmanage >/dev/null 2>&1; then
        qlmanage -t -s 1024 -o "$TMP_ICON_DIR" "$ROOT_DIR/assets/icon.svg" >/dev/null 2>&1 || true
        if [[ -f "$TMP_ICON_DIR/icon.svg.png" ]]; then
            mv "$TMP_ICON_DIR/icon.svg.png" "$BASE_PNG"
        fi
    fi

    if [[ -f "$BASE_PNG" ]] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
        ICONSET_DIR="$TMP_ICON_DIR/AppIcon.iconset"
        mkdir -p "$ICONSET_DIR"
        for SIZE in 16 32 128 256 512; do
            DOUBLE_SIZE=$((SIZE * 2))
            sips -z "$SIZE" "$SIZE" "$BASE_PNG" --out "$ICONSET_DIR/icon_${SIZE}x${SIZE}.png" >/dev/null 2>&1 || true
            sips -z "$DOUBLE_SIZE" "$DOUBLE_SIZE" "$BASE_PNG" --out "$ICONSET_DIR/icon_${SIZE}x${SIZE}@2x.png" >/dev/null 2>&1 || true
        done
        if iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" >/dev/null 2>&1; then
            ICON_PLIST_ENTRY="    <key>CFBundleIconFile</key>
    <string>AppIcon</string>"
        fi
    fi
fi

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>NisseApp</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
${ICON_PLIST_ENTRY}
</dict>
</plist>
EOF

echo "Ad-hoc signing helper and app bundle..."
codesign --force --sign - "$HELPERS_DIR/nisse-fan-helper"
codesign --force --sign - "$APP_BUNDLE"

echo "Packaged ${APP_BUNDLE} successfully."
