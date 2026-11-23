#!/bin/sh
# Builds build/RingBar.app from the SwiftPM release product. Never installs or registers it anywhere.
# Requires full Xcode. Command Line Tools alone cannot compile the MacReactions dependency:
# its SwiftUI @State macro plugin ships with Xcode.app.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product RingBar
bin="$(swift build -c release --show-bin-path)/RingBar"

app=build/RingBar.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/RingBar"
cp Packaging/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app" >/dev/null
echo "built $app"
