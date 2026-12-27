#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
output="${1:?Provide a new Xcode project output directory}"
converter="$(xcrun --find safari-web-extension-converter)"
"$converter" "$PWD/extension" --project-location "$output" --app-name 'Time Back Safari' --bundle-identifier local.timeback.safari --macos-only --no-open --no-prompt
printf '%s\n' 'Project generated. Follow README for App Group and native source integration; it is not yet a functional signed build.'
