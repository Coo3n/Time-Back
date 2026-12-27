#!/bin/bash
# Builds the native Safari extension bundle using Apple's installed template layout.
# This is an unsigned integration artifact, not an installed/registered extension.
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd)"
destination="${1:?Provide a new output directory}"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
bundle="$destination/Time Back Safari.appex"
test ! -e "$bundle"
arch="${ARCH:-$(uname -m)}"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$destination/module-cache"
xcrun swiftc -parse-as-library -application-extension -module-name TimeBackSafari \
  -target "$arch-apple-macos14.0" -sdk "$sdk" -O \
  -module-cache-path "$destination/module-cache" \
  "$source_dir/native/SafariPulse.swift" "$source_dir/native/SafariWebExtensionHandler.swift" \
  -framework SafariServices -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$bundle/Contents/MacOS/TimeBackSafari"
cp -R "$source_dir/extension/." "$bundle/Contents/Resources/"
/usr/bin/python3 - "$bundle" "${TIMEBACK_APP_GROUP:-}" <<'PY'
import plistlib,sys
from pathlib import Path
bundle=Path(sys.argv[1]);group=sys.argv[2]
info=dict(CFBundleDevelopmentRegion='en',CFBundleDisplayName='Time Back Safari',
 CFBundleExecutable='TimeBackSafari',CFBundleIdentifier='local.focuswindow.mac.Safari',
 CFBundleInfoDictionaryVersion='6.0',CFBundleName='Time Back Safari',CFBundlePackageType='XPC!',
 CFBundleShortVersionString='0.1.0',CFBundleVersion='1',LSMinimumSystemVersion='14.0',
 NSExtension=dict(NSExtensionPointIdentifier='com.apple.Safari.web-extension',
 NSExtensionPrincipalClass='TimeBackSafari.SafariWebExtensionHandler'))
if group:info['TimeBackAppGroup']=group
(bundle/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
entitlements={'com.apple.security.app-sandbox':True}
if group:entitlements['com.apple.security.application-groups']=[group]
(bundle.parent/'Safari.entitlements').write_bytes(plistlib.dumps(entitlements))
PY
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
/usr/bin/otool -L "$bundle/Contents/MacOS/TimeBackSafari"
printf '%s\n' "Compiled unsigned Safari extension: $bundle" 'No registration, signing identity, or App Group access was configured.'
