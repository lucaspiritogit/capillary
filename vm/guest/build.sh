#!/bin/bash
# Builds the Linux guest that Capillary runs on a Mac: vm/guest/out/Image and vm/guest/out/initrd.
# Needs only Blood, curl, the Xcode command line tools, and GitHub's gh for the kernel. Nothing downloaded is run here.
set -eu
cd "$(dirname "$0")"
PATH="$HOME/.blood/bin:$PATH"
url=https://dl-cdn.alpinelinux.org/alpine/v3.25/main/aarch64
mkdir -p out/apk
rm -rf out/alpine out/root out/musl out/src
mkdir -p out/alpine out/root out/musl/usr/lib out/src

# Alpine packages, checked against packages.txt, then unpacked over each other as on a real system.
while read -r sum name; do
    f=out/apk/$name.apk
    [ -f "$f" ] || { curl -fsS -o "$f.part" "$url/$name.apk" && mv "$f.part" "$f"; }
    echo "$sum  $f" | shasum -a 256 -c - >/dev/null || { rm -f "$f"; echo "$name does not have the expected contents" >&2; exit 1; }
    tar -xf "$f" -C out/alpine
done <packages.txt

# The kernel, which ../kernel/build.sh makes on Linux. It is in the releases of this repository, or already in out/apk.
read -r sum name <../kernel/release.sha256
f=out/apk/$name
[ -f "$f" ] || { gh release download "${name%.gz}" -R lucaspiritogit/capillary -p "$name" --clobber -O "$f.part" && mv "$f.part" "$f"; } || {
    rm -f "$f.part"
    echo "Could not download the kernel $name. The repository is private, so this needs GitHub's gh, signed in to an account that can read it:" \
        "brew install gh, then gh auth login. Or make the kernel with vm/kernel/build.sh and copy it to vm/guest/out/apk." >&2
    exit 1
}
echo "$sum  $f" | shasum -a 256 -c - >/dev/null || { echo "vm/guest/$f does not have the contents that vm/kernel/release.sha256 names. Remove it to download it again" >&2; exit 1; }
gunzip -c "$f" >out/Image.part

# Blood links static Linux programs by itself, given a C library.
lib=out/musl/usr/lib/aarch64-linux-musl
gcc=$(echo out/alpine/usr/lib/gcc/*/*)
mkdir $lib
cp out/alpine/usr/lib/*.[ao] "$gcc/libgcc.a" $lib
cp "$gcc/crtbegin.o" $lib/crtbeginT.o
cp "$gcc/crtendS.o" $lib/crtend.o
printf '!<arch>\n' >$lib/libgcc_eh.a # For C++ exceptions, which nothing here uses.
export BLOOD_MUSL_SYSROOT="$PWD/out/musl"
bin=$PWD/out/root/usr/bin
mkdir -p "$bin" out/src/engine out/src/guest
cp ../../*.blood ../../package.lock out/src/engine
cp ./*.blood out/src/guest
(cd out/src/engine && blood pkg fetch && blood build capillary.main --target aarch64-unknown-linux-musl -o "$bin/capillary")
(cd out/src/guest && blood build guest.main --target aarch64-unknown-linux-musl -o "$bin/guest")

# What is inside, for the app.
for f in $(sed "s|.* \(.*\)|out/apk/\1.apk|" packages.txt); do
    tar -xOf "$f" .PKGINFO | awk -F' = ' '{ v[$1] = $2 } END { print v["pkgname"], v["pkgver"] ": " v["license"] ", " v["url"] }'
done >out/packages

# Only the files the guest needs.
(cd out/alpine && tar -cf - bin/busybox lib/ld-musl-* sbin/ip sbin/mke2fs etc/mke2fs.conf etc/ssl \
    usr/share/udhcpc usr/bin/curl usr/sbin/{iptables,ip6tables}{,-restore} usr/sbin/xtables-nft-multi \
    usr/lib/xtables/libxt_{standard,conntrack,addrtype,tcp,udp,MASQUERADE,NAT,DNAT}.so \
    usr/lib/lib{curl,brotlicommon,brotlidec,cares,crypto,idn2,unistring,nghttp2,psl,ssl,z,zstd}.so.* \
    usr/lib/lib{mnl,nftnl,xtables,cap,elf,blkid,econf,com_err,e2p,ext2fs,uuid}*.so*) | tar -xf - -C out/root
ln -s busybox out/root/bin/sh
# The root folder is read-only once the guest runs, and DHCP can bring new name servers at any time.
ln -s /run/resolv.conf out/root/etc/resolv.conf
mkdir out/root/etc/udhcpc
echo RESOLV_CONF=/run/resolv.conf >out/root/etc/udhcpc/udhcpc.conf
install -m 755 init out/root/init

tar --format newc --uid 0 --gid 0 -C out/root -cf - . | gzip -9 >out/initrd.part
mv out/Image.part out/Image
mv out/initrd.part out/initrd
ls -l out/Image out/initrd
