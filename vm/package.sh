#!/bin/sh
# Builds vm/out/Capillary.app and vm/out/Capillary.dmg on an Apple silicon Mac. Needs Blood and the
# Xcode command line tools. `package.sh app` leaves out the DMG. The app is signed ad hoc, unless
# SIGN="Developer ID Application: NAME (TEAM)" names an identity from the keychain.
set -eu
cd "$(dirname "$0")"
PATH="$HOME/.blood/bin:$PATH"
app=out/Capillary.app
sign=${SIGN:--}
only=${1:-}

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
cp guest/out/Image guest/out/initrd AppIcon.icns ../cli.sh "$app/Contents/Resources/"
{
    echo "The Linux system inside Capillary is made of files from these Alpine Linux 3.25 packages, unchanged."
    echo "Their source is at https://gitlab.alpinelinux.org/alpine/aports, in the branch 3.25-stable."
    echo
    cat guest/out/packages
    echo
    echo "The kernel is Linux, changed by Capillary: $(awk '{ print $2 }' kernel/release.sha256), under the GNU General Public License, version 2 only"
    echo "(GPL-2.0-only WITH Linux-syscall-note). Its source is at https://cdn.kernel.org/pub/linux/kernel. The changes, the configuration and"
    echo "the script that builds it are in https://github.com/lucaspiritogit/capillary, in the folder vm/kernel."
    echo
    cat "$HOME/.blood/default/THIRD-PARTY-NOTICES.md"
} >"$app/Contents/Resources/licenses.txt"

set -- --force --sign "$sign"
[ "$sign" = - ] || set -- "$@" --options runtime --timestamp
codesign "$@" --entitlements vm.entitlements "$bin/capillary"
codesign "$@" "$app"
codesign --verify --deep --strict "$app"
echo "Built vm/$app"
[ -z "$only" ] || exit 0

rm -rf out/dmg out/Capillary.dmg
mkdir out/dmg
ditto "$app" out/dmg/Capillary.app
ln -s /Applications out/dmg/Applications
hdiutil create -quiet -volname Capillary -srcfolder out/dmg -fs HFS+ -format UDZO out/Capillary.dmg
rm -r out/dmg
[ "$sign" = - ] || codesign --sign "$sign" --timestamp out/Capillary.dmg
hdiutil verify -quiet out/Capillary.dmg
echo "Built vm/out/Capillary.dmg. It is not notarized, so Macs that download it block the first launch."
