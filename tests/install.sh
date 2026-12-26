#!/bin/bash
# Checks install.sh and uninstall.sh in containers of several distributions, with a stand-in for their package manager that only writes
# down what it is asked for. Needs root, the Docker CLI, a running capillary daemon, and ./capillary, which the containers install.
# Takes less than a minute, and downloads about 400 MB the first time. REAL=1 has the package managers install the packages.
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
[ -x capillary ] || { echo "build ./capillary first"; exit 1; }
SLOW=${SLOW:-1}
pass=0; fail=0
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
d=$(mktemp -d); trap 'rm -rf "${d:?}"' EXIT
cat >"$d/inside.sh" <<'P'
# Runs in the container: inside.sh PACKAGE-MANAGER
export DESTDIR=/dest PATH=/shim:$PATH; mkdir /shim /dest
files() { (cd /dest && find . -type f -exec stat -c '%a %n' {} + | sort -k2 | tr '\n' ' '); }
lacking() { for t in curl ip iptables; do command -v $t >/dev/null || printf '%s ' $t; done; }
# Some images have these programs already.
[ "$REAL" ] || for t in ip iptables; do while f=$(command -v $t); do rm "$f"; done; done
echo "lacked $(lacking)"
if [ -z "$REAL" ]; then
  # What it installs are programs that do nothing.
  printf '#!/bin/sh\necho "%s $*" >>/shim.log\nfor t in curl ip iptables; do command -v $t >/dev/null || { echo "#!/bin/sh" >/shim/$t; chmod +x /shim/$t; }; done\n' "$1" >/shim/$1; chmod +x /shim/$1
else case $1 in pacman) pacman -Sy >/dev/null 2>&1 ;; esac; fi
umask 077
/repo/install.sh --binary /repo/capillary >/log 2>&1 || { echo "failed: $(tail -3 /log)"; exit; }
echo "asked $(grep -v 'apt-get update' /shim.log 2>/dev/null)"
echo "lacks $(lacking)nothing"
echo "files $(files)"
echo "folders $(stat -c %a /dest/usr/local/bin /dest/usr/local/lib/capillary /dest/etc/systemd/system | tr '\n' ' ')"
echo "version $(/dest/usr/local/bin/capillary --version)"
/repo/install.sh --binary /repo/capillary --no-service --group some >>/log 2>&1
echo "again $(files)$(cat /dest/etc/capillary/config.json)"
echo '#!/bin/sh' >/wrong; /repo/install.sh --binary /wrong >/log 2>&1; echo "wrong $? $(grep -c 'not an engine that runs' /log) $(files)"
mkdir -p /dest/var/lib/capillary/volumes/a/_data /dest/run/capillary.logs; echo mine >/dest/var/lib/capillary/volumes/a/_data/f; echo x >/dest/run/capillary.net
echo no | /repo/uninstall.sh --data >/log 2>&1; echo "no $? $(grep -c '1 volumes' /log) $(files | wc -w)"
/repo/uninstall.sh >/log 2>&1; echo "uninstall $? $(files)"
echo yes | /repo/uninstall.sh --data >/log 2>&1; echo "data $? $(files)$(ls /dest/var/lib)"
P
one() { # image, package manager, what it is asked for besides the missing packages, and the names of the packages for ip and iptables
docker image inspect "$1" >/dev/null 2>&1 || timeout $((300*SLOW)) docker pull -q "$1" >/dev/null || { echo "FAIL  could not pull $1"; return 1; }
timeout $((120*SLOW)) docker run --rm --network "$([ "$REAL" ] && echo bridge || echo none)" ${REAL:+-e REAL=1 -e http_proxy -e https_proxy} -v "$PWD:/repo:ro" -v "$d:/t:ro" "$1" sh /t/inside.sh "$2" >"$d/$2" 2>&1
says() { sed -n "s/^$1 //p" "$d/$2"; }
wants=; for t in $(says lacked "$2"); do case $t in ip) wants="$wants $4" ;; iptables) wants="$wants $5" ;; *) wants="$wants $t" ;; esac; done
[ "$REAL" ] || check "$2: packages" "$2 $3$wants" "$(says asked "$2")"
check "$2: nothing is missing" "nothing" "$(says lacks "$2")"
prog="755 ./usr/local/bin/capillary 755 ./usr/local/lib/capillary/cli.sh "; unit="644 ./etc/systemd/system/capillary.service "
check "$2: files"            "$unit$prog" "$(says files "$2")"
check "$2: folders"          "755 755 755" "$(says folders "$2" | xargs)"
check "$2: it runs"          "$(./capillary --version)" "$(says version "$2")"
check "$2: once more, with a group" "644 ./etc/capillary/config.json $unit$prog{ \"group\": \"some\" }" "$(says again "$2")"
check "$2: a wrong file"     "1 1 644 ./etc/capillary/config.json $unit$prog" "$(says wrong "$2")"
check "$2: nothing goes without a yes" "1 1 12" "$(says no "$2" | xargs)"
check "$2: uninstall"        "0 644 ./etc/capillary/config.json 600 ./var/lib/capillary/volumes/a/_data/f" "$(says uninstall "$2" | xargs)"
check "$2: uninstall --data" "0"         "$(says data "$2" | xargs)"
}
M=${MIRROR:-mirror.gcr.io}
one "$M/library/debian:stable-slim" apt-get "install -y" iproute2 iptables
one "$M/library/fedora:latest" dnf "install -y" iproute iptables-nft
one "$M/library/archlinux:latest" pacman "-S --needed --noconfirm" iproute2 iptables
one "$M/opensuse/leap:15.6" zypper "--non-interactive install" iproute2 iptables
check "an unknown option"    "1 1"       "$(./install.sh --wat 2>&1 | grep -c '^usage') $(./uninstall.sh --wat 2>&1 | grep -c '^usage')"
echo "$pass passed, $fail failed"; [ $fail == 0 ]
