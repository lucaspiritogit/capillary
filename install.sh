#!/bin/sh
# Builds capillary and installs it to /usr/local/bin. Run as your normal user, on Linux or in WSL2.
set -eu
cd "$(dirname "$0")"
BLOOD=0.0.19
export PATH="$HOME/.blood/bin:$PATH"

missing=
for t in clang curl git ip:iproute2 iptables; do
    PATH="$PATH:/usr/sbin:/sbin" command -v "${t%:*}" >/dev/null || missing="$missing ${t#*:}"
done
if [ -n "$missing" ]; then
    echo "Installing$missing..."
    sudo apt-get update && sudo apt-get install -y $missing
fi
major=$(clang -dumpversion | cut -d. -f1)
if [ "$major" -lt 16 ]; then
    echo "Blood needs clang 16 or newer, and this system has $major. Ubuntu 24.04 has a new enough one." >&2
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
sudo install -m 755 ./capillary ./cap-docker /usr/local/bin/
echo "Done. Start it with: sudo capillary"
