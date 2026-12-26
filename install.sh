#!/bin/sh
# Builds capillary and installs it to /usr/local/bin. Run as your normal user, on Linux, in WSL2 or on macOS. For Linux:
#   --binary FILE  installs an engine that was built elsewhere, so this computer needs no compiler.
#   --group NAME   lets the members of this group use the engine without sudo, makes it if needed, and adds you to it.
#                  Every member can do what root can.
#   --no-service   does not make a service of it, so that you start it yourself.
# With DESTDIR=FOLDER, the files go below that folder, and nothing is started. uninstall.sh takes everything away again.
set -eu
umask 022
fail() { echo "$1" >&2; exit 1; }
binary= group= service=1 D=${DESTDIR:-}
while [ $# != 0 ]; do
    [ "$(uname)" != Darwin ] || fail "install.sh has no options on a Mac"
    case $1 in
        --binary) [ -f "${2:-}" ] || fail "--binary needs a file"
            binary=$(realpath "$2"); shift 2 ;;
        --group) group=${2:-}
            case $group in '' | -* | *[!a-z0-9_-]*) fail "--group needs the name of a group" ;; esac
            shift 2 ;;
        --no-service) service=; shift ;;
        *) fail "usage: ./install.sh [--binary FILE] [--group NAME] [--no-service]" ;;
    esac
done
cd "$(dirname "$0")"
BLOOD=0.0.23
export PATH="$HOME/.blood/bin:$PATH"
sudo=sudo; [ "$(id -u)" != 0 ] || sudo=

mac=
min=16
hint='Ubuntu 24.04 has a new enough one.'
if [ "$(uname)" = Darwin ]; then
    mac=1
    [ "$(uname -m)" = arm64 ] || { echo "Capillary needs a Mac with Apple silicon." >&2; exit 1; }
    min=17 # From the Xcode command line tools 16.3, which the window needs.
    hint='Update the Xcode command line tools to 16.3 or newer.'
    # Without the developer tools, macOS still has clang and git commands, but they only offer to install the tools.
    if ! xcode-select -p >/dev/null 2>&1 || ! clang --version >/dev/null 2>&1; then
        echo "Blood needs clang and git. Run this, then try again: xcode-select --install" >&2
        exit 1
    fi
    # vm/guest/build.sh gets the kernel with it, after everything else.
    if [ ! -f "vm/guest/out/apk/$(awk '{ print $2 }' vm/kernel/release.sha256)" ] && ! gh auth token >/dev/null 2>&1; then
        echo "The build downloads Capillary's kernel with GitHub's gh. Run this, then try again: brew install gh && gh auth login" >&2
        exit 1
    fi
fi

missing=
if [ -z "$mac" ]; then
    tools="curl ip iptables"
    [ -n "$binary" ] || tools="clang git $tools"
    lacks() { for t in $tools; do PATH="$PATH:/usr/sbin:/sbin" command -v "$t" >/dev/null || echo "$t"; done; }
    missing=$(echo $(lacks))
fi
if [ -n "$missing" ]; then
    # Most packages have the name of their program.
    by=
    for p in apt-get dnf pacman zypper; do [ -n "$by" ] || ! command -v $p >/dev/null || by=$p; done
    iproute=iproute2 iptables=iptables
    [ "$by" != dnf ] || { iproute=iproute iptables=iptables-nft; }
    packages=$(for t in $missing; do case $t in ip) echo $iproute ;; iptables) echo $iptables ;; *) echo "$t" ;; esac; done)
    packages=$(echo $packages)
    echo "Installing $packages..."
    case $by in
        apt-get) $sudo apt-get update && $sudo apt-get install -y $packages ;;
        dnf) $sudo dnf install -y $packages ;;
        # Without -y, because that could bring packages that are newer than the rest of the system.
        pacman) $sudo pacman -S --needed --noconfirm $packages ;;
        zypper) $sudo zypper --non-interactive install $packages ;;
        *) fail "Capillary needs these programs: $missing. install.sh does not know how to install them here, so do that first." ;;
    esac || fail "The packages could not be installed. Install them yourself, then try again: $packages"
    missing=$(echo $(lacks))
    [ -z "$missing" ] || fail "These programs are still missing: $missing"
fi
if [ -z "$binary" ]; then
    major=$(clang -dumpversion | cut -d. -f1)
    if [ "$major" -lt "$min" ]; then
        echo "Blood needs clang $min or newer, and this system has $major. $hint" >&2
        exit 1
    fi
    if [ "$(blood --version 2>/dev/null | cut -d' ' -f2)" != "$BLOOD" ]; then
        echo "Installing the Blood $BLOOD compiler into ~/.blood..."
        tmp=$(mktemp -d)
        git clone -q --depth 1 https://github.com/anomalyco/blood "$tmp/blood"
        sh "$tmp/blood/tools/install/install.sh" --version "$BLOOD"
        rm -rf "$tmp"
    fi
fi
if [ "$mac" ]; then
    vm/package.sh app
    app=/usr/local/lib/Capillary.app
    sudo mkdir -p /usr/local/bin /usr/local/lib
    sudo rm -rf "$app"
    sudo ditto vm/out/Capillary.app "$app"
    sudo ln -sf "$app/Contents/MacOS/capillary" "$app/Contents/MacOS/capillary-dashboard" /usr/local/bin/
    sudo rm -f /usr/local/bin/cap-docker # what `capillary COMMAND` was before
    echo "Done. Start it with: capillary"
    exit
fi
if [ -z "$binary" ]; then
    blood pkg fetch
    blood build capillary.main -o ./capillary
    binary=./capillary
fi

# Puts a file next to its place and then renames it, so that nobody ever meets half of it.
put() { # mode, file, place
    $sudo install -D -m "$1" "$2" "$D$3.new"
    $sudo mv -f "$D$3.new" "$D$3"
}
# One that was built for another processor or a newer system does not run here.
$sudo install -D -m 755 "$binary" "$D/usr/local/bin/capillary.new"
case $("$D/usr/local/bin/capillary.new" --version 2>&1) in
    "capillary "*) ;;
    *) $sudo rm -f "$D/usr/local/bin/capillary.new"; fail "$binary is not an engine that runs on this computer" ;;
esac
$sudo mv -f "$D/usr/local/bin/capillary.new" "$D/usr/local/bin/capillary"
put 755 cli.sh /usr/local/lib/capillary/cli.sh
$sudo rm -f "$D/usr/local/bin/cap-docker" # what `capillary COMMAND` was before
if [ -n "$group" ]; then
    set=$D/etc/capillary/config.json
    if [ -z "$D" ]; then
        me=${SUDO_USER:-$(id -un)}
        getent group "$group" >/dev/null || $sudo groupadd --system "$group"
        [ "$me" = root ] || $sudo usermod -aG "$group" "$me"
    fi
    if [ ! -e "$set" ]; then
        $sudo mkdir -p "$D/etc/capillary"
        echo "{ \"group\": \"$group\" }" | $sudo tee "$set" >/dev/null
    elif ! grep -q "\"group\": *\"$group\"" "$set"; then echo "Add this to $set: \"group\": \"$group\""; fi
    echo "Members of the group $group can use Capillary without sudo after their next login. Each of them can do everything that root can on this computer."
fi
[ -d /run/systemd/system ] || [ -n "$D" ] || service=
[ -z "$service" ] || put 644 capillary.service /etc/systemd/system/capillary.service
if [ -n "$D" ]; then echo "Done. The files are in $D"; exit; fi
if [ -n "$service" ]; then
    $sudo systemctl daemon-reload
    $sudo systemctl enable capillary
fi
# One that runs is left alone, because stopping it stops all containers.
if up=$($sudo curl -s -m 5 --unix-socket /run/capillary.sock http://x/containers/json); then
    echo "Done. The engine that runs is still the old one, until you restart it. That stops all containers. Those with a restart policy start again."
    names=$(echo $(echo "$up" | grep -o '"Names":\["/[^"]*' | cut -d/ -f2))
    [ -z "$names" ] || echo "These run now: $names"
    if [ -z "$service" ]; then echo "End it, and start it again with: sudo capillary"
    elif systemctl -q is-active capillary; then echo "To restart it: sudo systemctl restart capillary"
    else echo "It was started by hand. End it, and then run: sudo systemctl start capillary"; fi
elif [ -n "$service" ]; then
    $sudo systemctl start capillary
    echo "Done. Capillary runs now, and starts with this computer. Its log: journalctl -u capillary"
else echo "Done. Start it with: sudo capillary"; fi
