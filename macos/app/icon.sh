#!/bin/sh
# Turns AppIcon.svg into AppIcon.icns. Run after editing it. Needs rsvg-convert (librsvg) and python3.
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for size in 32 64 128 256 512 1024; do
    rsvg-convert -w $size -h $size AppIcon.svg -o "$work/$size.png"
done
# An .icns file is a list of PNGs, each with a four-letter code for its size and its length.
python3 - "$work" > "$work/icns" <<'EOF'
import struct, sys
sizes = {"ic11": 32, "ic12": 64, "ic07": 128, "ic13": 256, "ic08": 256, "ic14": 512, "ic09": 512, "ic10": 1024}
body = b""
for code, size in sizes.items():
    png = open(f"{sys.argv[1]}/{size}.png", "rb").read()
    body += code.encode() + struct.pack(">I", len(png) + 8) + png
sys.stdout.buffer.write(b"icns" + struct.pack(">I", len(body) + 8) + body)
EOF
cp "$work/icns" AppIcon.icns
