#!/bin/sh
set -e
cd "$(dirname "$0")"

APP_DIR="/Applications/AayushOS.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RES="$CONTENTS/Resources"

mkdir -p "$MACOS" "$RES"

echo "Compiling BoatFlashMac BLE helper..."
swiftc -O BoatFlashMac.swift -framework CoreBluetooth -framework AppKit -framework CoreGraphics -o "$RES/BoatFlashMac"
cp "$RES/BoatFlashMac" ./BoatFlashMac

echo "Compiling AayushOS.app..."
swiftc -O -parse-as-library AayushOSApp.swift -framework SwiftUI -framework AppKit -framework UniformTypeIdentifiers -framework IOBluetooth -o "$MACOS/AayushOS"

cp ../res/raw/*.bin "$RES/"

cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>Aayush OS</string>
  <key>CFBundleDisplayName</key>
  <string>Aayush OS</string>
  <key>CFBundleIdentifier</key>
  <string>dev.aayush.os.mac</string>
  <key>CFBundleVersion</key>
  <string>3.1</string>
  <key>CFBundleShortVersionString</key>
  <string>3.1</string>
  <key>CFBundleExecutable</key>
  <string>AayushOS</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>Aayush OS connects to your boAt Watch Flash (FLASH) over Bluetooth LE to sync time, read stats, and flash watchfaces.</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
echo "Built $APP_DIR"
