#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MacToolbox"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
BUILD_CONFIG="${1:-release}"
ARCH_MODE="${2:-universal}" # universal (arm64 + x86_64) | native

cd "$ROOT_DIR"

if [[ "$ARCH_MODE" == "universal" ]]; then
  echo "==> Building ${APP_NAME} (${BUILD_CONFIG}, Universal: arm64 + x86_64)..."
  swift build -c "$BUILD_CONFIG" --arch arm64 --arch x86_64
  BIN_PATH="$(swift build -c "$BUILD_CONFIG" --arch arm64 --arch x86_64 --show-bin-path)/${APP_NAME}"
else
  echo "==> Building ${APP_NAME} (${BUILD_CONFIG}, native)..."
  swift build -c "$BUILD_CONFIG"
  BIN_PATH="$(swift build -c "$BUILD_CONFIG" --show-bin-path)/${APP_NAME}"
fi

if [[ ! -x "$BIN_PATH" ]]; then
  echo "Error: executable not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Binary architectures:"
lipo -info "$BIN_PATH" || true

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

# 生成原生 AppIcon.icns
TMP_ICON_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_ICON_DIR"' EXIT
BASE_PNG="$TMP_ICON_DIR/base.png"
ICONSET="$TMP_ICON_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"

if swift "$ROOT_DIR/Scripts/generate-icon.swift" "$BASE_PNG" >/dev/null 2>&1; then
  for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$BASE_PNG" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$BASE_PNG" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>MacToolbox</string>
    <key>CFBundleExecutable</key>
    <string>MacToolbox</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.mactoolbox.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MacToolbox</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

if command -v codesign >/dev/null 2>&1; then
  echo "==> Applying ad-hoc signature..."
  codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

if [[ "$ARCH_MODE" == "universal" ]]; then
  ZIP_PATH="$DIST_DIR/${APP_NAME}-Universal.zip"
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  ZIP_SIZE="$(du -sh "$ZIP_PATH" | awk '{print $1}')"
  echo "==> Universal archive ready for AirDrop/Intel Macs: $ZIP_PATH ($ZIP_SIZE)"
fi

SIZE="$(du -sh "$APP_BUNDLE" | awk '{print $1}')"
echo "==> Done! App bundle created at: $APP_BUNDLE ($SIZE)"
