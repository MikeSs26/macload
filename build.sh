#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"

mkdir -p build
swiftc -swift-version 5 -O -o build/tests \
  Sources/Models.swift Sources/Classification.swift Sources/Grouping.swift Tests/main.swift
./build/tests

APP=build/MacLoad.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS
swiftc -swift-version 5 -O -o $APP/Contents/MacOS/MacLoad Sources/*.swift -framework AppKit -framework UserNotifications

cat > $APP/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.macload</string>
  <key>CFBundleName</key><string>MacLoad</string>
  <key>CFBundleExecutable</key><string>MacLoad</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - $APP
echo "Built: $PWD/$APP"
