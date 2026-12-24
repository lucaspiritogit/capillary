#!/bin/bash
# Checks the guest of the Mac's virtual machine on Linux, in QEMU. guest.py plays the Mac. Needs root, qemu-system-aarch64,
# cpio, the docker command, vhost-vsock, and the guest: run vm/guest/build.sh first.
cd "$(dirname "$0")/.." || exit 1
. tests/fakemac/pack.sh
d=$(mktemp -d "${TMPDIR:-/var/tmp}/capguest.XXXXXX") || exit 1
trap 'rm -rf "${d:?}"' EXIT
trap 'exit 1' INT TERM
pack "$d"
parts=${*:-memory sleep disk}; n=0
for part in $parts; do n=$((n + 1)); mkdir "$d/$part"; python3 -I tests/guest.py "$part" $image "$d/initrd" "$d/$part" $((90 + n + $$ % 1000 * 10)) >"$d/$part.txt" 2>&1 & done
wait
if [ "$KEEP" ]; then for part in $parts; do cp "$d/$part/console" "$KEEP/$part.console"; done; fi
for part in $parts; do cat "$d/$part.txt"; tail -1 "$d/$part.txt" | grep -q "^done" || { echo "FAIL  the part $part did not finish"; tail -20 "$d/$part/console"; } | tee -a "$d/$part.txt"; done
pass=$(cat "$d"/*.txt | grep -c '^ok ') fail=$(cat "$d"/*.txt | grep -c '^FAIL ')
echo "$pass passed, $fail failed"; [ "$fail" = 0 ]
