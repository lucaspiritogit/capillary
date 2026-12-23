#!/bin/sh
# Builds the engine for ARM64 Linux as ./capillary-arm64. Run on ARM64 Linux, or on x86-64 Debian or
# Ubuntu, where it cross-compiles. Needs the Blood compiler: install.sh sets that up.
set -eu
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
command -v blood >/dev/null || { echo "The Blood compiler is missing. Run ./install.sh first." >&2; exit 1; }
[ "$(uname -s)" = Linux ] || { echo "This script runs on Linux only." >&2; exit 1; }

blood pkg fetch
case $(uname -m) in
aarch64 | arm64)
    blood build capillary.main -o ./capillary-arm64
    ;;
x86_64)
    missing=
    command -v ld.lld >/dev/null || missing="$missing lld"
    command -v file >/dev/null || missing="$missing file"
    [ -e /usr/aarch64-linux-gnu/lib/libc.so ] || missing="$missing libc6-dev-arm64-cross"
    command -v aarch64-linux-gnu-gcc >/dev/null || missing="$missing gcc-aarch64-linux-gnu"
    if [ -n "$missing" ]; then
        echo "Installing$missing..."
        sudo apt-get update && sudo apt-get install -y --no-install-recommends $missing
    fi
    # Its own database keeps this build apart from the one for this machine.
    blood --db .blood/arm64 build --target aarch64-unknown-linux-gnu capillary.main -o ./capillary-arm64
    ;;
*)
    echo "Building on $(uname -m) is not supported." >&2
    exit 1
    ;;
esac
file ./capillary-arm64 2>/dev/null || true
