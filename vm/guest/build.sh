#!/bin/bash
# Builds the Linux guest that Capillary runs on a Mac: vm/guest/out/Image and vm/guest/out/initrd.
# Needs only Blood, the Xcode command line tools, and GitHub's gh for the downloads. Nothing downloaded is run here.
set -eu
cd "$(dirname "$0")"
PATH="$HOME/.blood/bin:$PATH"
mkdir -p out/apk
rm -rf out/alpine out/root out/musl out/src
mkdir -p out/alpine out/root out/musl/usr/lib out/src

# Gets the file that a list names, with its hash, from the releases of this repository, unless it is already in out/apk. Sets f to it.
fetch() {
    read -r sum name <"$1"
    f=out/apk/$name
    [ -f "$f" ] || { gh release download "${name%.*}" -R lucaspiritogit/capillary -p "$name" --clobber -O "$f.part" && mv "$f.part" "$f"; } || {
        rm -f "$f.part"
        echo "Could not download $name. The repository is private, so this needs GitHub's gh, signed in to an account that can read it:" \
            "brew install gh, then gh auth login. Or copy it to vm/guest/out/apk. vm/kernel/build.sh makes the kernel." >&2
        exit 1
    }
    echo "$sum  $f" | shasum -a 256 -c - >/dev/null || { echo "vm/guest/$f does not have the expected contents. Remove it to download it again" >&2; exit 1; }
}

# Alpine packages, checked against packages.txt, then unpacked over each other as on a real system. All of them are in one archive in
# a release, because Alpine deletes old versions. For newer ones, put the files from https://dl-cdn.alpinelinux.org/alpine/v3.25/main/aarch64
# into out/apk and their hashes into packages.txt. Then make packages-N.tar of them, and put its hash into packages.sha256.
for f in $(sed "s|.* \(.*\)|out/apk/\1.apk|" packages.txt); do
    [ -f "$f" ] || { fetch packages.sha256; tar -xf "$f" -C out/apk; break; }
done
while read -r sum name; do
    f=out/apk/$name.apk
    echo "$sum  $f" | shasum -a 256 -c - >/dev/null || { rm -f "$f"; echo "$name does not have the expected contents" >&2; exit 1; }
    tar -xf "$f" -C out/alpine
done <packages.txt

# The kernel, which ../kernel/build.sh makes on Linux.
fetch ../kernel/release.sha256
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
    usr/share/udhcpc usr/bin/curl usr/sbin/{iptables,ip6tables}{,-restore,-save} usr/sbin/xtables-nft-multi \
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
