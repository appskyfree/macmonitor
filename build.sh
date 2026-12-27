#!/bin/sh
# Builds "Devyard.app" next to this script and installs it in /Applications.
set -e
cd "$(dirname "$0")"
APP="build/Devyard.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
# one app for both Apple silicon and Intel Macs
for arch in arm64 x86_64; do
  swiftc -O -parse-as-library -target "$arch-apple-macos15.0" Sources/*.swift -o "build/MacMonitor-$arch"
done
lipo -create build/MacMonitor-arm64 build/MacMonitor-x86_64 -output "$APP/Contents/MacOS/MacMonitor"
mkdir -p "$APP/Contents/Resources"
swift MakeIcon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>Devyard</string>
  <key>CFBundleIdentifier</key><string>local.macmonitor</string>
  <key>CFBundleExecutable</key><string>MacMonitor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Sky Free Research Solutions LLC</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
if [ "$1" = "zip" ]; then
  ditto -c -k --keepParent "$APP" build/Devyard.zip
  echo "Made build/Devyard.zip"
  exit 0
fi
ditto "$APP" "/Applications/Devyard.app"
echo "Installed /Applications/Devyard.app"
