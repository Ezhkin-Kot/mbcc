#!/bin/sh
set -eu

cd "$(dirname "$0")"

if [ "$(uname -m)" != arm64 ]; then
    printf '%s\n' 'Build the Apple silicon release on an arm64 Mac, outside Rosetta.' >&2
    exit 1
fi

sh build-app.sh
app=dist/mbcc.app
binary="$app/Contents/MacOS/mbcc"
plutil -lint "$app/Contents/Info.plist"
[ "$(lipo -archs "$binary")" = arm64 ]
codesign --verify --strict "$app"

asset=mbcc-macos-arm64.zip
stage=$(mktemp -d dist/.release.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM

ditto -c -k --keepParent "$app" "$stage/$asset"
ditto -x -k "$stage/$asset" "$stage/unpacked"
codesign --verify --strict "$stage/unpacked/mbcc.app"
(cd "$stage" && shasum -a 256 "$asset" > "$asset.sha256")
mv -f "$stage/$asset" "$stage/$asset.sha256" dist/
printf 'Packaged dist/%s and dist/%s.sha256\n' "$asset" "$asset"
