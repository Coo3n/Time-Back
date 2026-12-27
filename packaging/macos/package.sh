#!/bin/bash
# Native macOS runner, Xcode Command Line Tools and Python 3.11+. No GUI.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$(uname -s)" == Darwin ]] || { echo "A macOS runner is required." >&2; exit 1; }
arch="$(uname -m)"
case "$arch" in
    arm64)   chip=Apple-Silicon ;;
    x86_64)  chip=Intel ;;
    *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
esac
out="${1:-dist}"
name="TimeBack-Mac-$chip.dmg"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
if [[ -e "$out/$name" ]]; then
    echo "Output already exists: $out/$name" >&2
    exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/timeback.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
# Keep the layout tools separate from the signed bundle. Even a generated
# __pycache__ in its standard library would invalidate a sealed resource.
python3 -I -m venv "$work/tools"
tools="$work/tools/bin/python"
"$tools" -I -m pip install --disable-pip-version-check --only-binary=:all: \
    --require-hashes -r packaging/macos/requirements.txt

stage="$work/image"
if [[ -z "${TIMEBACK_PYTHON_ARCHIVE:-}" ]]; then
    url="$(python3 -c 'import json,sys; print(json.load(open("native/python-runtime.json"))[sys.argv[1]]["url"])' "$arch")"
    TIMEBACK_PYTHON_ARCHIVE="$work/python.tar.gz"
    curl --fail --location --retry 3 --proto '=https' --proto-redir '=https' \
        --output "$TIMEBACK_PYTHON_ARCHIVE" "$url"
fi

# bundle_python.py verifies the pinned SHA-256 before extracting or executing CPython.
export TIMEBACK_PYTHON_ARCHIVE
ARCH="$arch" /bin/bash native/build.sh "$stage"
app="$stage/Time Back.app"
resources="$app/Contents/Resources"
runtime="$resources/python/bin/python3"
for executable in "$app"/Contents/MacOS/{FocusWindow,TimeBackAgent,TimeBackNetwork} "$runtime"; do
    /usr/bin/lipo -verify_arch "$arch" "$executable"
    /usr/bin/codesign --verify --strict "$executable"
done
env -i PATH=/usr/bin:/bin "$runtime" -I -B native/smoke_runtime.py "$resources"

ln -s /Applications "$stage/Applications"
cp assets/TimeBack.icns "$stage/.VolumeIcon.icns"
xcrun SetFile -a C "$stage"
"$tools" -I -B packaging/macos/layout.py "$stage"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$app"
/usr/bin/hdiutil create -quiet -volname 'Time Back' -fs HFS+ -format UDZO \
    -srcfolder "$stage" "$work/$name"
/usr/bin/hdiutil verify -quiet "$work/$name"
mv "$work/$name" "$out/$name"
echo "Verified $out/$name"
