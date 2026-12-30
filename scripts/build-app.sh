#!/bin/bash
# Bud.app paketini oluşturur: build/Bud.app
# Kullanım: scripts/build-app.sh [debug|release]   (varsayılan: release)
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Bud"
BUNDLE_ID="${BUNDLE_ID:-com.bud.app}"
VERSION="${VERSION:-0.1.0}"
OUT="$ROOT/build/$APP_NAME.app"

cd "$ROOT"
echo "→ swift build ($CONFIG)"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

echo "→ Paket hazırlanıyor: $OUT"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$OUT/Contents/MacOS/$APP_NAME"
[ -f "$ROOT/Resources/AppIcon.icns" ] && cp "$ROOT/Resources/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <!-- http yalnızca yerel ağdaki ntfy sunucuları için; internette https zorunlu kalır -->
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key><true/>
    <key>NSExceptionDomains</key>
    <dict>
      <key>10.0.0.0/8</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
      <key>172.16.0.0/12</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
      <key>192.168.0.0/16</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
      <key>100.64.0.0/10</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
    </dict>
  </dict>
  <key>NSLocalNetworkUsageDescription</key>
  <string>Bud, yerel ağındaki ntfy sunucularına bağlanmak için izin ister.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Bud, agent'ın çalıştığı terminal sekmesini öne getirmek için izin ister.</string>
</dict>
</plist>
PLIST

# Yerel kullanım için geçici (ad-hoc) imza. Dağıtım için Developer ID ile imzalayıp notarize edin (README).
SIGN_ID="${SIGN_ID:--}"
echo "→ İmzalanıyor ($SIGN_ID)"
codesign --force --deep --sign "$SIGN_ID" "$OUT"

echo "✓ Hazır: $OUT"
echo "  Çalıştırmak için: open \"$OUT\""
