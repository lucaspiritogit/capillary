#!/bin/sh
# Builds capillary and installs it to /usr/local/bin. Run as your normal user, on Linux, in WSL2 or on macOS.
set -eu
cd "$(dirname "$0")"
BLOOD=0.0.19
export PATH="$HOME/.blood/bin:$PATH"

mac=
min=16
hint='Ubuntu 24.04 has a new enough one.'
if [ "$(uname)" = Darwin ]; then
    mac=1
    min=17 # From the Xcode command line tools 16.3, which the window needs.
    hint='Update the Xcode command line tools to 16.3 or newer.'
    # Without the developer tools, macOS still has clang and git commands, but they only offer to install the tools.
    if ! xcode-select -p >/dev/null 2>&1 || ! clang --version >/dev/null 2>&1; then
        echo "Blood needs clang and git. Run this, then try again: xcode-select --install" >&2
        exit 1
    fi
    for t in git curl docker; do
        command -v "$t" >/dev/null || { echo "$t is missing. Install it, then try again." >&2; exit 1; }
    done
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
blood pkg fetch
blood build capillary.main -o ./capillary
if [ "$mac" ]; then
    (cd mac && blood pkg fetch && blood build dashboard.main -o ../capillary-dashboard)
    sudo mkdir -p /usr/local/bin
fi
sudo install -m 755 ./capillary ./cap-docker ${mac:+./capillary-dashboard} /usr/local/bin/
if [ "$mac" ]; then
    echo "Done. Start Docker, then run: capillary"
else
    echo "Done. Start it with: sudo capillary"
fi
