#!/bin/sh
# Stops Capillary and takes away what install.sh has installed on Linux. Images, containers, volumes and settings stay, unless you add
# --data. That asks before it deletes them. DESTDIR=FOLDER is for files that install.sh has put below that folder.
set -eu
fail() { echo "$1" >&2; exit 1; }
data= D=${DESTDIR:-}
for a; do case $a in --data) data=1 ;; *) fail "usage: ./uninstall.sh [--data]" ;; esac; done
[ "$(uname)" != Darwin ] || fail "On a Mac, quit Capillary, and then: sudo rm -r /usr/local/lib/Capillary.app /usr/local/bin/capillary /usr/local/bin/capillary-dashboard. Your images, containers and volumes are in ~/.capillary."
sudo=sudo; [ "$(id -u)" != 0 ] || sudo=
root=$D/var/lib/capillary

if [ -n "$data" ] && $sudo test -d "$root"; then
    count() { $sudo ls "$root/$1" 2>/dev/null | wc -l; }
    echo "This deletes $root for good, with $($sudo du -shx "$root/" 2>/dev/null | cut -f1) of files: $(count containers) containers, $(count images) images and $(count volumes) volumes."
    echo "All that your programs have stored in those volumes is lost. The settings in $D/etc/capillary go too."
    printf "Type yes to delete all of this: "
    read -r answer || answer=
    [ "$answer" = yes ] || fail "Nothing was changed."
fi

if [ -z "$D" ]; then
    if [ -d /run/systemd/system ] && [ -e /etc/systemd/system/capillary.service ]; then $sudo systemctl disable --now capillary; fi
    # One that was started by hand. It gives its containers ten seconds to end.
    if $sudo curl -s -m 5 -o /dev/null --unix-socket /run/capillary.sock http://x/_ping; then
        pid=$(pgrep -xo capillary) || fail "The engine runs, but pgrep does not find it. End it, then try again."
        echo "Stopping the engine and its containers..."
        $sudo kill "$pid"
        n=0
        while [ -d "/proc/$pid" ]; do
            [ $n -lt 200 ] || fail "The engine, process $pid, does not end. Nothing was removed."
            sleep 0.1; n=$((n + 1))
        done
    fi
    # Containers go on if their engine crashed and did not start again.
    left=$($sudo sh -c 'cat /sys/fs/cgroup/capillary/*/cgroup.procs /sys/fs/cgroup/pids/capillary/*/cgroup.procs' 2>/dev/null) || :
    [ -z "$left" ] || $sudo kill -9 $left 2>/dev/null || :
fi
$sudo rm -f "$D/usr/local/bin/capillary" "$D/usr/local/bin/cap-docker" "$D/usr/local/lib/capillary/cli.sh" "$D/etc/systemd/system/capillary.service"
! $sudo test -d "$D/usr/local/lib/capillary" || $sudo rmdir "$D/usr/local/lib/capillary"
$sudo rm -rf "$D"/run/capillary.*
[ -n "$D" ] || [ ! -d /run/systemd/system ] || $sudo systemctl daemon-reload
group=$(sed -n 's/.*"group": *"\([^"]*\)".*/\1/p' "$D/etc/capillary/config.json" 2>/dev/null) || group=
[ -z "$group" ] || echo "The group $group stays. If nothing else needs it: sudo groupdel $group"

if [ -n "$data" ]; then
    # The folder can be a disk of its own, or a link to another place.
    ! $sudo test -d "$root" || $sudo find "$root/" -xdev -mindepth 1 -delete
    ! $sudo test -d "$root" || $sudo rmdir "$root" 2>/dev/null || echo "$root itself stays, because it is a link or a disk of its own."
    $sudo rm -rf "$D/etc/capillary"
    echo "Capillary and its data are gone."
else
    echo "Capillary is gone."
    for f in "$root" "$D/etc/capillary"; do ! $sudo test -e "$f" || echo "Still there: $f"; done
    echo "To delete that too: ./uninstall.sh --data"
fi
