#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="${LOW_SIGNAL_APP_PATH:-$HOME/Applications/Low Signal Usage.app}"
DUCKDB="$(./scripts/duckdb-dep.sh)"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp Resources/*.svg scripts/claude-statusline.sh "$APP/Contents/Resources/"
lipo -thin "$(uname -m)" "$DUCKDB/libduckdb.dylib" -output "$APP/Contents/Frameworks/libduckdb.dylib"
swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos26.0" main.swift ClaudeProfile.swift UsageTracking.swift Providers/*.swift DashboardLayout.swift UsagePanel.swift GlassPanel.swift NotchLayout.swift NotchIsland.swift LimitsView.swift Theme.swift TokenUsage.swift UsageIndex.swift PricingCatalog.swift ActivityGrouping.swift ActivityView.swift \
  -I "$DUCKDB" -L "$DUCKDB" -lduckdb -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -lsqlite3 -o "$APP/Contents/MacOS/LowSignalUsage" -framework AppKit -framework Security
/usr/libexec/PlistBuddy -c 'Clear dict' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string local.lowsignal.usage' -c 'Add :CFBundleName string Low Signal Usage' -c 'Add :CFBundleExecutable string LowSignalUsage' -c 'Add :CFBundlePackageType string APPL' -c 'Add :CFBundleShortVersionString string 1.1.0' -c 'Add :CFBundleVersion string 1.1.0' -c 'Add :LSUIElement bool true' -c 'Add :LSMinimumSystemVersion string 26.0' "$APP/Contents/Info.plist"
codesign --force --sign - "$APP/Contents/Frameworks/libduckdb.dylib"
codesign --force --sign - "$APP"
echo "Built $APP"
