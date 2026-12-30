#!/bin/sh
# Makes build/RingBar-<version>.dmg (drag RingBar to Applications) and build/ringbar.rb, the Homebrew cask for it.
# Publishes nothing. The version comes from Packaging/Info.plist.
#   RINGBAR_SIGN_IDENTITY="Developer ID Application: …"   the certificate to sign with
#   RINGBAR_NOTARY_PROFILE=…   a keychain profile made once with `xcrun notarytool store-credentials`
# Without both, Gatekeeper blocks a downloaded copy until its user allows it in System Settings > Privacy & Security.
set -eu
cd "$(dirname "$0")/.."

if [ $# -gt 0 ]; then echo "usage: $0 (no arguments; see its first lines for the settings)" >&2; exit 2; fi

identity="${RINGBAR_SIGN_IDENTITY:-}"
profile="${RINGBAR_NOTARY_PROFILE:-}"
if [ -n "$profile" ] && [ -z "$identity" ]; then
    echo "RINGBAR_NOTARY_PROFILE needs RINGBAR_SIGN_IDENTITY: Apple notarizes only Developer ID signatures." >&2
    exit 2
fi

RINGBAR_UNIVERSAL=1 ./scripts/build-app.sh
app=build/RingBar.app
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
dmg="build/RingBar-$version.dmg"
codesign --verify --deep --strict "$app"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -R "$app" "$stage/RingBar.app"
ln -s /Applications "$stage/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname RingBar -srcfolder "$stage" -format UDZO -fs HFS+ "$dmg"

if [ -n "$identity" ]; then codesign --force --timestamp --sign "$identity" "$dmg"; fi
if [ -n "$profile" ]; then
    xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
    xcrun stapler staple "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose "$dmg"
fi

# After stapling, which changes the file.
sha="$(shasum -a 256 "$dmg")"
sha="${sha%% *}"
[ ${#sha} -eq 64 ] || { echo "no checksum for $dmg" >&2; exit 1; }
sed -e "s/@VERSION@/$version/" -e "s/@SHA256@/$sha/" Packaging/ringbar.rb.in > build/ringbar.rb
echo "built $dmg and build/ringbar.rb"
if [ -z "$profile" ]; then echo "Not notarized: on other Macs, people must allow it once under System Settings > Privacy & Security." >&2; fi
