#!/bin/sh
# Turns web/index.html into page.blood, so the dashboard is part of the binary. Run after editing it.
cd "$(dirname "$0")"
{
    printf '/// The dashboard page. Generated from web/index.html by web/embed.sh: do not edit.\nnamespace capillary\n\npub const PAGE: str = "'
    sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\$/$$/g' index.html | awk '{ printf "%s\\n", $0 }'
    printf '"\n'
} > ../page.blood
