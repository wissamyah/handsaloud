#!/bin/bash
# Builds build/Handsaloud.dmg for Apple silicon and Intel, with a checksum beside it.
#
#   HANDSALOUD_SIGN_IDENTITY    A "Developer ID Application" certificate. Default: none.
#   HANDSALOUD_NOTARY_PROFILE   Name of a profile saved with "xcrun notarytool store-credentials".
#                               With both, Apple checks the file and it opens without a warning.
set -euo pipefail
cd "$(dirname "$0")/.."

# Without a Developer ID, no certificate is better than a development one, which holds a personal name.
export HANDSALOUD_SIGN_IDENTITY="${HANDSALOUD_SIGN_IDENTITY:--}"
export HANDSALOUD_UNIVERSAL=1 HANDSALOUD_RELEASE=1
scripts/build-app.sh

app="build/Handsaloud.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
# The same name every time, so that one link always leads to the newest version.
image="build/Handsaloud.dmg"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

for chip in arm64 x86_64; do
    lipo "$app/Contents/MacOS/Handsaloud" -verify_arch "$chip" || { echo "The app has no $chip part." >&2; exit 1; }
done
# Nothing about the computer it was built on belongs in a public file.
if strings -a "$app/Contents/MacOS/Handsaloud" | grep -qF "$HOME"; then
    echo "The app contains the path of your home folder." >&2
    exit 1
fi

if [ -n "${HANDSALOUD_NOTARY_PROFILE:-}" ]; then
    ditto -c -k --keepParent "$app" "$stage/app.zip"
    xcrun notarytool submit "$stage/app.zip" --keychain-profile "$HANDSALOUD_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    rm "$stage/app.zip"
fi

mkdir "$stage/disk"
cp -R "$app" "$stage/disk/"
ln -s /Applications "$stage/disk/Applications"
if [ -z "${HANDSALOUD_NOTARY_PROFILE:-}" ]; then
    cat > "$stage/disk/Read me first.txt" <<'TEXT'
1. Drag Handsaloud onto Applications.
2. Open it. macOS says it cannot check the app, because it was not notarized by Apple.
   Choose Done.
3. Open System Settings, Privacy & Security. Near the bottom, choose Open Anyway.

You only do this once for each version. If you would rather not, build it yourself
from the source. That takes one command.
TEXT
fi
rm -f "$image" "$image.sha256"
hdiutil create -quiet -volname "Handsaloud $version" -srcfolder "$stage/disk" -format ULFO -ov "$image"
if [ "$HANDSALOUD_SIGN_IDENTITY" != "-" ]; then codesign --sign "$HANDSALOUD_SIGN_IDENTITY" --timestamp "$image"; fi
if [ -n "${HANDSALOUD_NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$image" --keychain-profile "$HANDSALOUD_NOTARY_PROFILE" --wait
    xcrun stapler staple "$image"
fi
(cd build && shasum -a 256 "$(basename "$image")" > "$(basename "$image").sha256")
echo "Built $image"
