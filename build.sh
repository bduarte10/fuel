#!/bin/zsh
# Compila e instala em ~/Applications/Fuel.app
set -e
cd "${0:A:h}"
APP="$HOME/Applications/Fuel.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
ICON="$(mktemp -d)/Fuel.iconset"
swift icon.swift "$ICON"
iconutil -c icns "$ICON" -o "$APP/Contents/Resources/AppIcon.icns"
swiftc -O -swift-version 5 main.swift IslandView.swift -o "$APP/Contents/MacOS/Fuel"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Fuel</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>local.fuel</string>
<key>CFBundleName</key><string>Fuel</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP"
