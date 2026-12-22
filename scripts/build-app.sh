#!/bin/sh
# Builds build/RingBar.app from the SwiftPM release product. Never installs or registers it anywhere.
#   --dev  builds build/RingBar-dev.app with its own bundle id (me.jkdev.RingBar.dev), so it can run
#          beside another RingBar; give it its own config with --config.
# Requires full Xcode. Command Line Tools alone cannot compile the MacReactions dependency:
# its SwiftUI @State macro plugin ships with Xcode.app.
set -eu
cd "$(dirname "$0")/.."

# The celebrations dependency uses SwiftUI macros, which ship only with Xcode, not the Command Line Tools.
if [ -z "${DEVELOPER_DIR:-}" ] && [ "$(xcode-select -p 2>/dev/null)" = /Library/Developer/CommandLineTools ] \
    && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

name=RingBar
bundle_id=me.jkdev.RingBar
case "${1:-}" in
    "") ;;
    --dev) name=RingBar-dev; bundle_id=me.jkdev.RingBar.dev ;;
    *) echo "usage: $0 [--dev]" >&2; exit 2 ;;
esac

swift build -c release --product RingBar
bin="$(swift build -c release --show-bin-path)/RingBar"

app="build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/RingBar"
cp Packaging/RingBar.icns "$app/Contents/Resources/RingBar.icns"
# The celebrations' pictures.
cp -R "$(dirname "$bin")/RingBar_RingBarCelebrations.bundle" "$app/Contents/Resources/"
cp Packaging/Info.plist "$app/Contents/Info.plist"
if [ "$name" != RingBar ]; then
    plutil -replace CFBundleIdentifier -string "$bundle_id" "$app/Contents/Info.plist"
    plutil -replace CFBundleName -string "$name" "$app/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string "$name" "$app/Contents/Info.plist"
fi
codesign --force --sign - --timestamp=none "$app" >/dev/null
echo "built $app"
