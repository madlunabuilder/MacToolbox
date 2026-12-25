#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MacToolbox"
SRC_APP="$ROOT_DIR/dist/${APP_NAME}.app"
DEST_APP="/Applications/${APP_NAME}.app"

# 若有旧实例在运行则先优雅退出
pkill -x "$APP_NAME" >/dev/null 2>&1 || true

# 重新打包（默认构建 arm64 + x86_64 通用包，可传第二个参数 native 加速单架构调试）
"$ROOT_DIR/Scripts/bundle-app.sh" "${1:-release}" "${2:-universal}"

echo "==> Installing to ${DEST_APP}..."
rm -rf "$DEST_APP"
cp -R "$SRC_APP" "$DEST_APP"

# 检查是否已固定在 Dock，避免重复添加
if ! defaults read com.apple.dock persistent-apps | grep -q "MacToolbox.app"; then
  echo "==> Pinning ${APP_NAME} to Dock..."
  defaults write com.apple.dock persistent-apps -array-add "<dict>
    <key>tile-data</key>
    <dict>
      <key>file-data</key>
      <dict>
        <key>_CFURLString</key>
        <string>file:///Applications/${APP_NAME}.app/</string>
        <key>_CFURLStringType</key>
        <integer>15</integer>
      </dict>
    </dict>
  </dict>"
  killall Dock
else
  echo "==> ${APP_NAME} is already pinned in Dock, refreshing Dock..."
  killall Dock
fi

echo "==> Installed and pinned to Dock successfully!"
