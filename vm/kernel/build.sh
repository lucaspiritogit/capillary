#!/bin/bash
# Builds the kernel of the Mac's virtual machine, on ARM64 Linux: vm/kernel/out/NAME.gz, and NAME.gz.sha256 with its hash. It takes
# a few minutes and about 4 GB in /var/tmp, or in $TMPDIR, whose file system must tell capital letters from small ones.
# Ubuntu has what it needs with: apt install build-essential flex bison bc cpio python3 libelf-dev libssl-dev dwarves xz-utils curl
# To publish: attach NAME.gz to a GitHub release called NAME, and copy NAME.gz.sha256 over vm/kernel/release.sha256.
set -eu
cd "$(dirname "$0")"
version=7.3.10
sum=42d0e97a7573f377b98f372b69a71c4e7551c9694937917134f076d4961030a1
# The last number goes up whenever a patch or the configuration changes.
name=kernel-$version-3
[ "$(uname -sm)" = "Linux aarch64" ] || { echo "build.sh: this needs ARM64 Linux" >&2; exit 1; }
here=$PWD
mkdir -p out
src=out/linux-$version.tar.xz
[ -f "$src" ] || { curl -fsS -o "$src.part" "https://cdn.kernel.org/pub/linux/kernel/v${version%%.*}.x/linux-$version.tar.xz" && mv "$src.part" "$src"; }
echo "$sum  $src" | sha256sum -c --quiet - || { rm -f "$src"; echo "build.sh: the source of Linux does not have the expected contents" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/var/tmp}/capkernel.XXXXXX")
trap 'rm -rf "${work:?}"' EXIT
tar -xf "$src" -C "$work"
cd "$work/linux-$version"
for p in "$here"/*.patch; do patch -p1 --fuzz=0 <"$p"; done

# The same source and tools give the same file.
export ARCH=arm64 LC_ALL=C KBUILD_BUILD_USER=capillary KBUILD_BUILD_HOST=capillary KBUILD_BUILD_VERSION=1 KBUILD_BUILD_TIMESTAMP="2026-01-01 00:00:00 UTC"
KCONFIG_ALLCONFIG=$here/config make -s alldefconfig
# A line of the configuration has no effect if something it needs is missing or if this Linux does not know it.
grep -E '^(CONFIG_|# CONFIG_.* is not set)' "$here/config" | while read -r line; do
    grep -qxF "$line" .config || { opt=${line#\# }; opt=${opt%%[ =]*}; [ "${line:0:1}" = "#" ] && ! grep -q "^$opt=" .config || echo "$line"; }
done >"$work/ignored"
[ ! -s "$work/ignored" ] || { echo "build.sh: these lines of vm/kernel/config have no effect:" >&2; cat "$work/ignored" >&2; exit 1; }
# The folder's name must not get into the debug information, whose hash is in the kernel. With more than one job, pahole would write
# the types in another order each time.
map=-ffile-prefix-map=$work=.
make -s -j"$(nproc)" JOBS=1 KCFLAGS="$map" KAFLAGS="$map" Image

cd "$here/out"
gzip -9n <"$work/linux-$version/arch/arm64/boot/Image" >"$name.gz.part"
mv "$name.gz.part" "$name.gz"
sha256sum "$name.gz" | tee "$name.gz.sha256"
