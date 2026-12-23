#!/bin/sh
# Builds out/Capillary.app on an Apple silicon Mac. Needs Xcode or its command line tools, and the
# VM from ../guest/build.sh in ../guest/out. SIGN=identity signs with that instead of ad hoc,
# with the hardened runtime and timestamp that Apple's notary service asks for.
set -eu
cd "$(dirname "$0")"
guest=../guest/out
app=out/Capillary.app

die() { echo "bundle.sh: $*" >&2; exit 1; }

[ "$(uname -sm)" = "Darwin arm64" ] || die "this needs an Apple silicon Mac"
[ $# = 0 ] || die "unknown option $1"
for f in Image initrd.img root.img licenses/PACKAGES.txt; do
    [ -e "$guest/$f" ] || die "macos/guest/out/$f is missing: run macos/guest/build.sh on Linux and copy its out folder here"
done

swift build -c release
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/guest"
cp "$(swift build -c release --show-bin-path)/Capillary" "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
cp AppIcon.icns "$app/Contents/Resources/"
cp "$guest/Image" "$guest/initrd.img" "$guest/root.img" "$app/Contents/Resources/guest/"
cp -R "$guest/licenses" "$app/Contents/Resources/"
plutil -lint -s "$app/Contents/Info.plist"
# Copying from another machine can leave attributes that codesign refuses, or files only you can read.
chmod -R u=rwX,go=rX "$app"
xattr -cr "$app"
set -- --force --entitlements Capillary.entitlements --sign "${SIGN:--}"
[ "${SIGN:--}" = - ] || set -- "$@" --options runtime --timestamp
codesign "$@" "$app"
codesign --verify --strict "$app"
echo "Built macos/app/$app"
