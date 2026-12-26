#!/bin/sh
# Builds capillary and installs it to /usr/local/bin. Run as your normal user, on Linux, in WSL2 or on macOS.
set -eu
cd "$(dirname "$0")"
BLOOD=0.0.23
export PATH="$HOME/.blood/bin:$PATH"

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
[ "$mac" ] || for t in clang curl git ip:iproute2 iptables; do
    PATH="$PATH:/usr/sbin:/sbin" command -v "${t%:*}" >/dev/null || missing="$missing ${t#*:}"
done
if [ -n "$missing" ]; then
    echo "Installing$missing..."
    sudo apt-get update && sudo apt-get install -y $missing
fi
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
blood pkg fetch
blood build capillary.main -o ./capillary
sudo install -m 755 ./capillary /usr/local/bin/
sudo install -D -m 755 ./cli.sh /usr/local/lib/capillary/cli.sh
sudo rm -f /usr/local/bin/cap-docker # what `capillary COMMAND` was before
echo "Done. Start it with: sudo capillary"
