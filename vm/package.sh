#!/bin/sh
# Builds vm/out/Capillary.app and vm/out/Capillary.dmg on an Apple silicon Mac. Needs Blood and the
# Xcode command line tools. `package.sh app` leaves out the DMG. The app is signed ad hoc, unless
# SIGN="Developer ID Application: NAME (TEAM)" names an identity from the keychain.
set -eu
cd "$(dirname "$0")"
PATH="$HOME/.blood/bin:$PATH"
app=out/Capillary.app
sign=${SIGN:--}

die() { echo "package.sh: $*" >&2; exit 1; }

[ "$(uname -sm)" = "Darwin arm64" ] || die "this needs an Apple silicon Mac"
[ $# = 0 ] || [ "$*" = app ] || die "usage: package.sh [app]"

guest/build.sh
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
bin=$PWD/$app/Contents/MacOS
blood pkg fetch
blood build vm.main -o "$bin/capillary"
(cd ../mac && blood pkg fetch && blood build dashboard.main -o "$bin/capillary-dashboard")
cp Info.plist "$app/Contents/"
cp guest/out/Image guest/out/initrd AppIcon.icns "$app/Contents/Resources/"

set -- --force --sign "$sign"
[ "$sign" = - ] || set -- "$@" --options runtime --timestamp
codesign "$@" --entitlements vm.entitlements "$bin/capillary"
codesign "$@" "$app"
codesign --verify --deep --strict "$app"
echo "Built vm/$app"
