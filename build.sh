#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="$HOME/Applications/Low Signal Usage.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/*.svg "$APP/Contents/Resources/"
swiftc -swift-version 5 -O main.swift GhosttyPalette.swift Theme.swift TokenUsage.swift PricingCatalog.swift ActivityView.swift -lsqlite3 -o "$APP/Contents/MacOS/LowSignalUsage" -framework AppKit -framework Security
/usr/libexec/PlistBuddy -c 'Clear dict' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string local.lowsignal.usage' -c 'Add :CFBundleName string Low Signal Usage' -c 'Add :CFBundleExecutable string LowSignalUsage' -c 'Add :CFBundlePackageType string APPL' -c 'Add :CFBundleShortVersionString string 1.0' -c 'Add :LSUIElement bool true' "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"
