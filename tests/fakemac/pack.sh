# Packs the Mac's guest for QEMU, for guest.sh and fakemac.sh: pack FOLDER. On Linux, vm/guest/build.sh fails at its last step,
# which does this, so everything else is there. There is no folder of a Mac to share here.
pack() {
  [ "$(id -u)" = 0 ] || { echo "run this as root"; exit 1; }
  for t in qemu-system-aarch64 cpio docker python3; do command -v $t >/dev/null || { echo "$t is missing"; exit 1; }; done
  modprobe -q vhost_vsock; [ -e /dev/vhost-vsock ] || { echo "/dev/vhost-vsock is missing"; exit 1; }
  image=vm/guest/out/Image; [ -s $image ] || image=vm/guest/out/Image.part
  [ -x vm/guest/out/root/usr/bin/guest ] && [ -s $image ] || { echo "run vm/guest/build.sh first"; exit 1; }
  cp -a vm/guest/out/root "$1/root"; sed '/^mount -t virtiofs users/d' vm/guest/init >"$1/root/init"
  (cd "$1/root" && find . | cpio -o -H newc --quiet) >"$1/initrd"; rm -rf "${1:?}/root"
}
