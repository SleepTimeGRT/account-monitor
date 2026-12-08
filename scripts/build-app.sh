#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product AccountMonitor
binary_dir="$(swift build -c release --show-bin-path)"
app_dir="${MONITOR_APP_OUTPUT:-$PWD/dist/account-monitor.app}"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
cp "$binary_dir/AccountMonitor" "$app_dir/Contents/MacOS/AccountMonitor"
# Remove debug symbols that preserve absolute paths from the build machine.
/usr/bin/strip -S "$app_dir/Contents/MacOS/AccountMonitor"
cp Resources/Info.plist "$app_dir/Contents/Info.plist"
cp Resources/AppIcon.icns "$app_dir/Contents/Resources/AppIcon.icns"
cp Resources/StatusBarIcon.png "$app_dir/Contents/Resources/StatusBarIcon.png"
cp Resources/StatusBarIcon@2x.png "$app_dir/Contents/Resources/StatusBarIcon@2x.png"
# Remove the superseded bundled browser from earlier build output.
if [ -d "$app_dir/Contents/Helpers/Claude Account Browser.app" ]; then
    rm -rf "$app_dir/Contents/Helpers/Claude Account Browser.app"
fi
mkdir -p "$app_dir/Contents/Resources/ThirdParty"
/usr/bin/install -m 644 Resources/ThirdParty/SwiftTerm-LICENSE.txt "$app_dir/Contents/Resources/ThirdParty/SwiftTerm-LICENSE.txt"
/usr/bin/plutil -lint "$app_dir/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app_dir"
printf '%s\n' "$app_dir"
