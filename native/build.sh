#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
destination="${1:?Provide a destination directory}"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
app="$destination/Time Back.app"
test ! -e "$app"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/Time Back.app/Contents"
agent="$bundle/Helpers/TimeBackAgent.app"
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$bundle/Library/LaunchAgents" "$bundle/Library/LaunchDaemons" "$agent/Contents/MacOS"
arch="${ARCH:-$(uname -m)}"
sign_identity="${TIMEBACK_SIGN_IDENTITY:--}"
cp native/AgentInfo.plist "$agent/Contents/Info.plist"
cp native/Info.plist "$bundle/Info.plist"
/usr/bin/plutil -insert CFBundleShortVersionString -string "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$bundle/Info.plist")" "$agent/Contents/Info.plist"
group_sign_args=()
if [[ -n "${TIMEBACK_APP_GROUP:-}" ]]; then
    python3 - "$agent/Contents/Info.plist" "$bundle/Info.plist" "$scratch/AppGroup.entitlements" <<'PY'
import os, plistlib, sys
group = os.environ['TIMEBACK_APP_GROUP'].strip()
if not group or any(c.isspace() for c in group):
    raise SystemExit('TIMEBACK_APP_GROUP must be a real, whitespace-free App Group identifier')
for file in sys.argv[1:3]:
    with open(file, 'rb') as stream: value = plistlib.load(stream)
    value['TimeBackAppGroup'] = group
    with open(file, 'wb') as stream: plistlib.dump(value, stream)
with open(sys.argv[3], 'wb') as stream:
    plistlib.dump({'com.apple.security.application-groups': [group]}, stream)
PY
    group_sign_args=(--entitlements "$scratch/AppGroup.entitlements")
fi
runtime_archive="${TIMEBACK_PYTHON_ARCHIVE:?Set TIMEBACK_PYTHON_ARCHIVE to the pinned standalone Python archive (native/python-runtime.json)}"
python3 native/bundle_python.py --archive "$runtime_archive" --arch "$arch" --resources "$bundle/Resources" --sign-identity "$sign_identity"
swiftc -parse-as-library -target "$arch-apple-macos14.0" -O -module-cache-path "$scratch/cache" native/BundledPython.swift native/Policy.swift native/AttemptLog.swift native/Catalog.swift native/SiteIcon.swift native/SystemProxyPolicy.swift native/SystemProxy.swift native/NetworkService.swift native/NetworkControl.swift native/FocusModel.swift native/DesktopApp.swift -o "$bundle/MacOS/FocusWindow"
swiftc -parse-as-library -target "$arch-apple-macos14.0" -O -module-cache-path "$scratch/cache" native/SystemProxyPolicy.swift native/RuntimeProxy.swift native/NetworkControl.swift native/NetworkDaemon.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PWD/native/NetworkInfo.plist" -o "$bundle/MacOS/TimeBackNetwork"
cp native/local.timeback.network.plist "$bundle/Library/LaunchDaemons/"
cp native/Agent.swift "$scratch/main.swift"
swiftc -target "$arch-apple-macos14.0" -O -module-cache-path "$scratch/cache" native/BundledPython.swift native/Policy.swift native/AttemptLog.swift native/ClosingWarning.swift native/WarningTargets.swift native/SeriesDetector.swift native/BrowserGuard.swift native/BrowserActivity.swift native/SafariAgentSnapshot.swift browser/safari/native/SafariPulse.swift browser/safari/native/SafariGroupBridge.swift "$scratch/main.swift" -o "$agent/Contents/MacOS/TimeBackAgent"
cp assets/TimeBack.icns "$bundle/Resources/FocusWindow.icns"
cp native/local.focuswindow.agent.plist native/local.timeback.agent.plist "$bundle/Library/LaunchAgents/"
# Only runtime files belong in the app. Safari's optional extension has its own build.
resources="$bundle/Resources"
mkdir -p "$resources/mac" "$resources/shared" "$resources/browser"
cp mac/focus.py "$resources/mac/"
cp shared/*.py "$resources/shared/"
cp browser/{extension-id.txt,host.py,install_browser.py} "$resources/browser/"
rsync -a --exclude='.DS_Store' desktop "$resources/"
rsync -a --exclude='.DS_Store' browser/extension "$resources/browser/"
codesign --force --sign "$sign_identity" ${group_sign_args[@]+"${group_sign_args[@]}"} "$agent"
codesign --force --sign "$sign_identity" "$bundle/MacOS/TimeBackNetwork"
codesign --force --sign "$sign_identity" ${group_sign_args[@]+"${group_sign_args[@]}"} "${bundle%/Contents}"
codesign --verify --deep --strict "${bundle%/Contents}"
mv "${bundle%/Contents}" "$app"
