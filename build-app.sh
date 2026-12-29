#!/bin/sh
set -eu

cd "$(dirname "$0")"
swift build -c release
bin_dir=$(swift build -c release --show-bin-path)
mkdir -p dist
stage=$(mktemp -d dist/.build-app.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM

app="$stage/mbcc.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 644 Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
install -m 755 "$bin_dir/mbcc" "$app/Contents/MacOS/mbcc"
install -m 644 Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"

# Replace the generated bundle only after the fresh one is ready.
if [ -e dist/mbcc.app ] || [ -L dist/mbcc.app ]; then
    mv dist/mbcc.app "$stage/previous.app"
fi
if ! mv "$app" dist/mbcc.app; then
    if [ -e "$stage/previous.app" ] || [ -L "$stage/previous.app" ]; then
        mv "$stage/previous.app" dist/mbcc.app || trap - EXIT
    fi
    exit 1
fi
printf 'Built %s\n' dist/mbcc.app
