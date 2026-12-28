#!/bin/bash
# Builds build/Handsaloud.app.
#
#   HANDSALOUD_SIGN_IDENTITY   Certificate to sign with. "-" signs without one.
#                              Default: your first code-signing certificate, if any.
#   HANDSALOUD_UNIVERSAL=1     Build for both Apple silicon and Intel.
#   HANDSALOUD_RELEASE=1       For a download: no local paths inside, and a certificate must work.
set -euo pipefail
cd "$(dirname "$0")/.."

app="build/Handsaloud.app"
flags=(-c release --product Handsaloud)
[ "${HANDSALOUD_UNIVERSAL:-0}" = 1 ] && flags+=(--arch arm64 --arch x86_64)
[ "${HANDSALOUD_RELEASE:-0}" = 1 ] && flags+=(-Xswiftc -file-prefix-map -Xswiftc "$PWD=." -debug-info-format none)

echo "Building…"
swift build "${flags[@]}"
binary="$(swift build "${flags[@]}" --show-bin-path)/Handsaloud"

if [ ! -f build/AppIcon.icns ] || [ Resources/AppIcon.png -nt build/AppIcon.icns ] || [ scripts/make-icon.swift -nt build/AppIcon.icns ]; then
    rm -rf build/AppIcon.iconset
    swift scripts/make-icon.swift Resources/AppIcon.png build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/Handsaloud"
if [ "${HANDSALOUD_RELEASE:-0}" = 1 ]; then strip -Sx "$app/Contents/MacOS/Handsaloud"; fi
cp Resources/Info.plist "$app/Contents/Info.plist"
cp build/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp LICENSE "$app/Contents/Resources/LICENSE"

# macOS ties permissions to the signature. A certificate keeps them across rebuilds;
# without one, macOS asks again after every build.
identity="${HANDSALOUD_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/[0-9]+\)/ {print $2; exit}')}"
# The keychain may show a question. The alarm stops the script from waiting forever.
sign() {
    local stamp=()
    [ "${HANDSALOUD_RELEASE:-0}" = 1 ] && [ "$1" != "-" ] && stamp=(--timestamp)
    perl -e 'alarm shift; exec @ARGV' 60 \
        codesign --force ${stamp[@]+"${stamp[@]}"} --options runtime --entitlements Resources/Handsaloud.entitlements --sign "$1" "$app" 2>/dev/null
}

if [ -z "$identity" ] || [ "$identity" = "-" ] || ! sign "$identity"; then
    if [ "${HANDSALOUD_RELEASE:-0}" = 1 ] && [ "$identity" != "-" ]; then echo "Signing with $identity failed." >&2; exit 1; fi
    sign "-"
    echo "Signed without a certificate. macOS will ask for permissions again after each build."
fi
codesign --verify --strict "$app"
echo "Built $app"
