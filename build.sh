#!/bin/sh
# Builds "Mac Monitor.app" next to this script and installs it in /Applications.
set -e
cd "$(dirname "$0")"
APP="build/Mac Monitor.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library -target "$(uname -m)-apple-macos15.0" Sources/*.swift -o "$APP/Contents/MacOS/MacMonitor"
mkdir -p "$APP/Contents/Resources"
swift MakeIcon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>Mac Monitor</string>
  <key>CFBundleIdentifier</key><string>local.macmonitor</string>
  <key>CFBundleExecutable</key><string>MacMonitor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
ditto "$APP" "/Applications/Mac Monitor.app"
echo "Installed /Applications/Mac Monitor.app"
