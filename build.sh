#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
ls -ld "$ROOT" "$ROOT/Sources" "$ROOT/Tests" >/dev/null
mkdir -p "$ROOT/build/release-1.7/Orca Dashboard.app/Contents/MacOS" "$ROOT/build/release-1.7/Orca Dashboard.app/Contents/Resources"
APP="$ROOT/build/release-1.7/Orca Dashboard.app"
xcrun swiftc -swift-version 5 -O -target arm64-apple-macosx13.0 \
  "$ROOT/Sources/EdgeDock.swift" "$ROOT/Sources/DashboardCore.swift" "$ROOT/Sources/DashboardStats.swift" "$ROOT/Sources/DashboardNeedsYou.swift" "$ROOT/Sources/NeedsYouView.swift" "$ROOT/Sources/DashboardInteraction.swift" "$ROOT/Sources/InteractionView.swift" "$ROOT/Sources/StatsView.swift" "$ROOT/Sources/DashboardApp.swift" \
  -framework AppKit -framework SwiftUI -framework Charts -o "$APP/Contents/MacOS/OrcaDashboard"
cp "$ROOT/Sources/orca-stats.cjs" "$APP/Contents/Resources/orca-stats.cjs"
cp "$ROOT/Sources/orca-interaction.cjs" "$APP/Contents/Resources/orca-interaction.cjs"
xcrun swift "$ROOT/tools/make-icon.swift" "$ROOT/Assets/IconArtwork.png" "$ROOT/build/AppIcon.iconset"
iconutil -c icns "$ROOT/build/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
/usr/bin/python3 - "$APP/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1], 'wb') as f:
    plistlib.dump({
        'CFBundleName':'Orca Dashboard', 'CFBundleDisplayName':'Orca Dashboard',
        'CFBundleIdentifier':'dev.orca.fleet-dashboard', 'CFBundleExecutable':'OrcaDashboard',
        'CFBundlePackageType':'APPL', 'CFBundleVersion':'12', 'CFBundleShortVersionString':'1.7.3',
        'CFBundleIconFile':'AppIcon',
        'LSMinimumSystemVersion':'13.0', 'LSUIElement':True, 'NSHighResolutionCapable':True,
        'NSPrincipalClass':'NSApplication'
    }, f)
PY
codesign --force --sign - "$APP"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 \
  "$ROOT/Sources/EdgeDock.swift" "$ROOT/Sources/DashboardCore.swift" "$ROOT/Sources/DashboardStats.swift" "$ROOT/Sources/DashboardNeedsYou.swift" "$ROOT/Sources/DashboardInteraction.swift" "$ROOT/Tests/CoreTests.swift" \
  -o "$ROOT/build/CoreTests"
"$ROOT/build/CoreTests" "$ROOT/Tests/fake-orca.py"
"$APP/Contents/MacOS/OrcaDashboard" --test-behavior
if [[ -x /Applications/Orca.app/Contents/MacOS/Orca ]]; then
  ELECTRON_RUN_AS_NODE=1 /Applications/Orca.app/Contents/MacOS/Orca "$ROOT/Tests/InteractionTests.cjs"
fi
printf '\nBuilt: %s\n' "$APP"
