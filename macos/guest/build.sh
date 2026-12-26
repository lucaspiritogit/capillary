#!/bin/sh
# Builds the Linux VM that runs the engine on a Mac: out/Image (kernel), out/initrd.img, out/root.img
# and out/licenses. README.md describes what the Mac app can rely on.
# Runs on Debian or Ubuntu, on x86-64 or ARM64. Needs the Blood compiler: ../../install.sh sets that up.
set -eu
umask 022
export LC_ALL=C
cd "$(dirname "$0")"
here=$PWD
PATH="$PATH:/usr/sbin:/sbin"

# Kernel modules. The initrd only finds the root disk, and the running system loads the rest.
EARLY="virtio_blk squashfs"
MODULES="ext4 overlay virtio_net virtio_rng vmw_vsock_virtio_transport gpio_keys evdev
    bridge veth nf_nat nft_compat nft_chain_nat xt_conntrack xt_MASQUERADE
    xt_nat xt_tcpudp xt_addrtype nf_conntrack_netlink"
# busybox gives the small tools. Its shell and its "env" would run its own limited "ip" and "mke2fs"
# instead of the real ones, so those two come from elsewhere.
PROGRAMS="usr/bin/dash usr/bin/env usr/bin/curl usr/bin/socat usr/bin/ip usr/sbin/xtables-nft-multi usr/sbin/mke2fs usr/sbin/e2fsck"
LIB=usr/lib/aarch64-linux-gnu
PLUGINS="$LIB/xtables/libxt_conntrack.so $LIB/xtables/libxt_standard.so $LIB/xtables/libxt_MASQUERADE.so
    $LIB/xtables/libxt_NAT.so $LIB/xtables/libxt_DNAT.so $LIB/xtables/libxt_addrtype.so $LIB/xtables/libxt_tcp.so $LIB/xtables/libxt_udp.so
    $LIB/libgcc_s.so.1"
APPLETS="cat chmod cut date dmesg grep head hexdump hostname kill killall ln ls mkdir mkfifo
    mount mv ps rm sleep sync tr umount usleep wc"
ADMIN_APPLETS="init modprobe poweroff udhcpc"

die() { echo "build.sh: $*" >&2; exit 1; }

missing=
for t in curl zstd xz:xz-utils cpio depmod:kmod readelf:binutils mksquashfs:squashfs-tools; do
    command -v "${t%:*}" >/dev/null || missing="$missing ${t#*:}"
done
if [ -n "$missing" ]; then
    echo "Installing$missing..."
    sudo apt-get update && sudo apt-get install -y --no-install-recommends $missing
fi

../../build-arm64.sh

# Downloads are kept by checksum, and checked again on every build.
mkdir -p cache out
grep -v '^#' packages.lock > out/lock
while read -r sum url; do
    [ -e "cache/$sum.deb" ] || printf 'url = "%s"\noutput = "cache/%s.part"\n' "$url" "$sum"
done < out/lock > out/wanted
if [ -s out/wanted ]; then
    echo "Downloading $(grep -c '^url' out/wanted) packages..."
    curl -fsSL --retry 5 --parallel --parallel-max 6 --config out/wanted
fi
while read -r sum url; do
    f=cache/$sum.deb
    [ -e "$f" ] || f=cache/$sum.part
    echo "$sum  $f" | sha256sum -c --quiet || { rm -f "$f"; die "wrong checksum for $url"; }
    [ "$f" = "cache/$sum.deb" ] || mv "$f" "cache/$sum.deb"
done < out/lock

work=$here/out/work
rm -rf "${work:?}"
trap 'rm -rf "${work:?}"' EXIT
root=$work/root
mkdir -p "$work/pkg" "$work/doc" "$work/initrd/bin" "$root"
while read -r sum url; do
    name=$(dpkg-deb -f "cache/$sum.deb" Package)
    mkdir "$work/pkg/$name"
    dpkg-deb -x "cache/$sum.deb" "$work/pkg/$name"
    dpkg-deb -f "cache/$sum.deb" > "$work/pkg/$name/control"
    [ ! -d "$work/pkg/$name/usr/share/doc" ] || cp -a "$work/pkg/$name/usr/share/doc/." "$work/doc/"
done < out/lock
rm out/lock out/wanted

# Copies a file from whichever package has it, then the libraries it needs.
: > "$work/used"
take() {
    [ ! -e "$root/$1" ] || return 0
    set -- "$1" "$work"/pkg/*/"$1"
    [ -e "$2" ] || die "no package in packages.lock has $1"
    from=${2#"$work/pkg/"}
    echo "${from%%/*}" >> "$work/used"
    mkdir -p "$root/${1%/*}"
    cp -L "$2" "$root/$1"
    libraries "$root/$1"
}
libraries() {
    readelf -d "$1" > "$work/elf" || die "cannot read $1"
    for so in $(sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' "$work/elf"); do
        case $so in ld-linux-*) take "usr/lib/$so" ;; *) take "$LIB/$so" ;; esac
    done
}

# The kernel. VZLinuxBootLoader takes only a plain Image, which has "ARMd" at byte 56.
linux=$(basename "$work"/pkg/linux-image-*)
version=${linux#linux-image-}
kernel=$work/pkg/$linux
echo "$linux" >> "$work/used"
cp "$kernel/boot/vmlinuz-$version" out/Image
[ "$(dd if=out/Image bs=1 skip=56 count=4 2>/dev/null)" = ARMd ] || die "this kernel is compressed: unpack it here first"

mods=usr/lib/modules/$version
depmod -b "$kernel/usr" "$version"
with_needs() { # prints the files of the modules named, each after the ones it needs
    for m in "$@"; do
        modprobe -C /dev/null -d "$kernel/usr" -S "$version" --show-depends "$m" || echo "missing $m"
    done | awk '$1 == "insmod" && !seen[$2]++ { print $2 }  $1 == "missing" { print "/no-module-" $2 }'
}

# The initrd.
cp "$work/pkg/busybox-static/usr/bin/busybox" "$work/initrd/bin/"
echo busybox-static >> "$work/used"
for d in dev proc sys root modules; do mkdir "$work/initrd/$d"; done
n=10
for f in $(with_needs $EARLY); do
    xz -dc "$f" > "$work/initrd/modules/$n-$(basename "$f" .xz)"
    n=$((n + 1))
done
install -m 755 initrd-init "$work/initrd/init"

# The root image.
mkdir -p "$root/usr/bin" "$root/usr/sbin" "$root/usr/lib" "$root/$mods"
for d in bin sbin lib; do ln -s "usr/$d" "$root/$d"; done
for d in dev proc sys run tmp var/lib/capillary etc/ssl/certs; do mkdir -p "$root/$d"; done
for f in $PROGRAMS $PLUGINS; do take "$f"; done
for t in iptables iptables-restore iptables-save ip6tables ip6tables-restore ip6tables-save; do ln -s xtables-nft-multi "$root/usr/sbin/$t"; done
ln -s dash "$root/usr/bin/sh"
cp "$work/initrd/bin/busybox" "$root/usr/bin/"
for a in $APPLETS; do ln -s busybox "$root/usr/bin/$a"; done
for a in $ADMIN_APPLETS; do ln -s ../bin/busybox "$root/usr/sbin/$a"; done
install -m 755 ../../capillary-arm64 "$root/usr/bin/capillary"
libraries "$root/usr/bin/capillary"
cp "$work/pkg/e2fsprogs/etc/mke2fs.conf" "$root/etc/"
find "$work/pkg/ca-certificates/usr/share/ca-certificates" -name '*.crt' | sort | xargs cat > "$root/etc/ssl/certs/ca-certificates.crt"
echo ca-certificates >> "$work/used"
cp -R rootfs/. "$root/"
chmod -R u=rwX,go=rX "$root"
chmod 755 "$root"/usr/lib/capillary/*
ln -s /run/resolv.conf "$root/etc/resolv.conf"
ln -s /proc/self/mounts "$root/etc/mtab"

for f in $(with_needs $MODULES); do
    to=$root/$mods/${f#"$kernel/$mods/"}
    mkdir -p "${to%/*}"
    xz -dc "$f" > "${to%.xz}"
done
echo $MODULES > "$root/etc/modules"
for f in order builtin builtin.modinfo; do cp "$kernel/$mods/modules.$f" "$root/$mods/"; done
depmod -b "$root/usr" "$version"
# busybox reads the text versions of these.
rm -f "${root:?}/${mods:?}"/*.bin

# Licences of everything that went in, and where its source is.
rm -rf out/licenses
mkdir -p out/licenses/blood
sort -u "$work/used" > "$work/packages"
cp -RL "$work/pkg/base-files/usr/share/common-licenses" out/licenses/
blood=$HOME/.blood/toolchains/v$(sed -n 's/^BLOOD=//p' ../../install.sh)
cp "$blood/LICENSE" "$blood/THIRD-PARTY-NOTICES.md" "$blood/UNICODE-LICENSE.txt" out/licenses/blood/
field() { sed -n "s/^$2: //p" "$work/pkg/$1/control"; }
source_line() { echo "    source: $1 $2, https://snapshot.debian.org/package/$1/$2/"; }
{
    echo "The Linux system inside Capillary for Mac is made of files, unchanged, from these Debian 13"
    echo "packages. NAME.txt has each package's copyright and licence, and common-licenses has the"
    echo "licence texts they refer to. The engine is built with Blood: see the blood folder."
    while read -r p; do
        echo
        echo "$p $(field "$p" Version)"
        src=$(field "$p" Source)
        name=${src%% *}
        ver=$(echo "$src" | sed -n 's/.*(\(.*\)).*/\1/p')
        source_line "${name:-$p}" "${ver:-$(field "$p" Version)}"
        # Code from other packages that was compiled in.
        { field "$p" Built-Using; field "$p" Static-Built-Using; } | tr ',' '\n' |
            sed -n 's/^ *\([^ ]*\) (= \(.*\)).*/\1 \2/p' | sort -u |
            while read -r n v; do source_line "$n" "$v"; done
    done < "$work/packages"
} > out/licenses/PACKAGES.txt
while read -r p; do
    cp -L "$work/doc/$p/copyright" "out/licenses/$p.txt" || die "no copyright file for $p"
done < "$work/packages"

# Fixed times, order and owners, so the same inputs give the same bytes.
stamp=$(date -u -d "$(sed -n 's/^# Written by pin.sh \(....\)\(..\)\(..\)T.*/\1-\2-\3/p' packages.lock)" +%s)
find "$work/initrd" -exec touch -h -d "@$stamp" {} +
(cd "$work/initrd" && find . | sort | cpio -o -H newc -R 0:0 --reproducible --quiet) | zstd -q -19 > out/initrd.img
rm -f out/root.img
mksquashfs "$root" out/root.img -noappend -all-root -no-xattrs -comp zstd -Xcompression-level 19 -b 256K \
    -mkfs-time "$stamp" -all-time "$stamp" -quiet -no-progress

echo
total=0
for f in Image initrd.img root.img; do zstd -q -19 -c "out/$f" | wc -c > "$work/$f.size" & done
wait
for f in Image initrd.img root.img; do
    small=$(cat "$work/$f.size")
    total=$((total + small))
    echo "out/$f: $(($(wc -c < "out/$f") / 1000)) kB, $((small / 1000)) kB compressed, sha256 $(sha256sum "out/$f" | cut -c 1-16)"
done
echo "Compressed total: $((total / 1000)) kB"
