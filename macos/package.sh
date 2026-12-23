#!/bin/sh
# Builds out/Capillary.dmg on an Apple silicon Mac, then opens it and checks what is inside.
# Needs what app/bundle.sh needs. The app is signed ad hoc, unless these are set:
#   SIGN="Developer ID Application: NAME (TEAM)"   signs with that identity from the keychain
#   NOTARY_PROFILE=NAME   also notarizes, with the credentials that `xcrun notarytool
#                         store-credentials NAME` saved in the keychain. Needs SIGN
set -eu
cd "$(dirname "$0")"
app=app/out/Capillary.app
dmg=out/Capillary.dmg
sign=${SIGN:--}
profile=${NOTARY_PROFILE:-}

die() { echo "package.sh: $*" >&2; exit 1; }

[ $# = 0 ] || die "unknown option $1"
[ -z "$profile" ] || [ "$sign" != - ] || die "NOTARY_PROFILE needs SIGN: Apple does not notarize an ad hoc signature"

SIGN=$sign app/bundle.sh

work=$(mktemp -d)
mounted=
cleanup() {
    [ -z "$mounted" ] || hdiutil detach -quiet -force "$work/mnt" || return 0
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

mkdir -p out "$work/dmg" "$work/mnt"
rm -f "$dmg"
ditto "$app" "$work/dmg/Capillary.app"
ln -s /Applications "$work/dmg/Applications"
hdiutil create -quiet -volname Capillary -srcfolder "$work/dmg" -fs HFS+ -format UDZO "$work/Capillary.dmg"

if [ "$sign" != - ]; then
    codesign --sign "$sign" --timestamp "$work/Capillary.dmg"
fi
if [ -n "$profile" ]; then
    echo "Waiting for Apple to notarize it..."
    {
        xcrun notarytool submit "$work/Capillary.dmg" --keychain-profile "$profile" --wait &&
            xcrun stapler staple "$work/Capillary.dmg"
    } || die "not notarized. See why with: xcrun notarytool log ID --keychain-profile $profile"
fi

echo "Checking the DMG..."
hdiutil verify -quiet "$work/Capillary.dmg" || die "the DMG is damaged"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$work/mnt" "$work/Capillary.dmg"
mounted=yes
inside=$work/mnt/Capillary.app
[ "$(readlink "$work/mnt/Applications")" = /Applications ] || die "the DMG has no Applications link"
codesign --verify --deep --strict "$inside"
codesign -d --entitlements - "$inside" > "$work/entitlements" 2>/dev/null
grep -q com.apple.security.virtualization "$work/entitlements" || die "the app is not allowed to start a VM"
for f in Image initrd.img root.img; do
    cmp "guest/out/$f" "$inside/Contents/Resources/guest/$f"
done
diff -r guest/out/licenses "$inside/Contents/Resources/licenses"
if [ -n "$profile" ]; then
    spctl --assess --type execute "$inside" || die "Gatekeeper does not accept the app"
fi
hdiutil detach -quiet "$work/mnt"
mounted=
mv "$work/Capillary.dmg" "$dmg"

echo "Built macos/$dmg, $(($(wc -c < "$dmg") / 1000000)) MB"
if [ -z "$profile" ]; then
    echo "It is not notarized. Macs that download it block the first launch: see README.md."
fi
