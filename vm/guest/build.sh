#!/bin/bash
# Builds the Linux guest that Capillary runs on a Mac: vm/guest/out/Image and vm/guest/out/initrd.
# Needs only Blood, curl and the Xcode command line tools. Nothing downloaded is run here.
set -eu
cd "$(dirname "$0")"
PATH="$HOME/.blood/bin:$PATH"
url=https://dl-cdn.alpinelinux.org/alpine/v3.25/main/aarch64
mkdir -p out/apk
rm -rf out/alpine out/root out/musl out/src
mkdir -p out/alpine out/root/modules out/musl/usr/lib out/src

# Alpine packages, checked against packages.txt, then unpacked over each other as on a real system.
while read -r sum name; do
    f=out/apk/$name.apk
    [ -f "$f" ] || { curl -fsS -o "$f.part" "$url/$name.apk" && mv "$f.part" "$f"; }
    echo "$sum  $f" | shasum -a 256 -c - >/dev/null || { rm -f "$f"; echo "$name does not have the expected contents" >&2; exit 1; }
    tar -xf "$f" -C out/alpine
done <packages.txt

# The kernel comes as a program that unpacks itself, which Apple's boot loader cannot run. Its header
# says where the gzipped kernel is.
zimg=out/alpine/boot/vmlinuz-virt
word() { od -An -tu4 -j"$1" -N4 $zimg | tr -d ' '; }
tail -c +$(($(word 8) + 1)) $zimg | head -c "$(word 12)" | gunzip >out/Image.part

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

# Kernel modules, each after the ones it depends on.
mods=$(echo out/alpine/lib/modules/*)
for m in virtio_blk ext4 overlay binfmt_misc virtio_net af_packet virtiofs vmw_vsock_virtio_transport virtio_balloon virtio-rng gpio-pl061 \
    bridge veth nft_compat nft_chain_nat xt_conntrack xt_MASQUERADE \
    xt_nat xt_tcpudp xt_addrtype nf_conntrack_netlink; do
    awk -v m="/$m.ko.gz:" 'index($1, m) { for (i = NF; i > 1; i--) print $i; sub(":", "", $1); print $1; ok = 1 } END { exit !ok }' \
        "$mods/modules.dep" || { echo "no module $m" >&2; exit 1; }
done | awk '!seen[$0]++' | while read -r f; do
    gunzip -c "$mods/$f" >"out/root/modules/$(basename "$f" .gz)"
    basename "$f" .gz
done >out/order
mv out/order out/root/modules/order

tar --format newc --uid 0 --gid 0 -C out/root -cf - . | gzip -9 >out/initrd.part
mv out/Image.part out/Image
mv out/initrd.part out/initrd
ls -l out/Image out/initrd
