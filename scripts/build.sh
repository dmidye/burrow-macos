#!/bin/bash
# Builds build/Burrow.app (release, ad-hoc signed).
#   scripts/build.sh            build only
#   scripts/build.sh --install  build, quit the running copy, replace /Applications/Burrow.app
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/Burrow.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Burrow "$APP/Contents/MacOS/Burrow"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    if pgrep -x Burrow >/dev/null; then
        pkill -x Burrow || true
        for _ in {1..50}; do pgrep -x Burrow >/dev/null || break; sleep 0.1; done
    fi
    rm -rf /Applications/Burrow.app
    cp -R "$APP" /Applications/
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Burrow.app
    echo "Installed /Applications/Burrow.app"
fi
