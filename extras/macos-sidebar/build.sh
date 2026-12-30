#!/bin/sh
# Compila la barra lateral y la deja en ~/Applications/Diseños.app
set -eu
cd "$(dirname "$0")"
A="$HOME/Applications/Diseños.app"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
swiftc -O -swift-version 5 main.swift -o "$A/Contents/MacOS/disenos"
cp "/Applications/Napkin Canvas.app/Contents/Resources/AppIcon.icns" "$A/Contents/Resources/" 2>/dev/null || true
cat > "$A/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>disenos</string>
<key>CFBundleIdentifier</key><string>local.napkin.disenos</string>
<key>CFBundleName</key><string>Diseños</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSDesktopFolderUsageDescription</key><string>Para listar y crear tus diseños.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
P
codesign --force -s - "$A"
echo "Lista: $A"
