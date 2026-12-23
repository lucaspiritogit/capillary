#!/bin/sh
# Chooses the Debian packages build.sh uses and writes packages.lock. Run it to pick up security
# updates: ./pin.sh 20261220T000000Z takes the packages as they were at that time. Needs apt and
# debian-archive-keyring. Rebuild and run test.py before committing the result.
set -eu
cd "$(dirname "$0")"
[ $# = 1 ] || { echo "usage: $0 YYYYMMDDTHHMMSSZ (a time from snapshot.debian.org)" >&2; exit 1; }
when=$1
tmp=$(mktemp -d)
trap 'rm -rf "${tmp:?}"' EXIT
mkdir -p "$tmp/lists/partial" "$tmp/cache/archives/partial" "$tmp/none"
: > "$tmp/status"
key="signed-by=/usr/share/keyrings/debian-archive-keyring.gpg check-valid-until=no"
cat > "$tmp/sources.list" <<END
deb [$key] https://snapshot.debian.org/archive/debian/$when trixie main
deb [$key] https://snapshot.debian.org/archive/debian/$when trixie-updates main
deb [$key] https://snapshot.debian.org/archive/debian-security/$when trixie-security main
END
cat > "$tmp/apt.conf" <<END
APT::Architecture "arm64"; APT::Architectures { "arm64"; }; APT::Install-Recommends "false";
Dir::State "$tmp"; Dir::State::status "$tmp/status"; Dir::Cache "$tmp/cache";
Dir::Etc::main "/dev/null"; Dir::Etc::parts "$tmp/none"; Dir::Etc::sourcelist "$tmp/sources.list";
Dir::Etc::sourceparts "$tmp/none"; Dir::Etc::preferences "/dev/null"; Dir::Etc::preferencesparts "$tmp/none";
Acquire::Languages "none"; Acquire::ForceHash "SHA256"; APT::Sandbox::User "";
END
export APT_CONFIG="$tmp/apt.conf"
apt-get -qq update

# The kernel is fetched alone: what it depends on makes an initrd, which build.sh does itself.
kernel=$(apt-cache depends linux-image-arm64 | sed -n 's/.*Depends: \(linux-image-[0-9].*\)/\1/p')
{
    apt-get --print-uris download "$kernel" base-files
    apt-get --print-uris -y install busybox-static ca-certificates coreutils curl dash e2fsprogs iproute2 iptables socat
} > "$tmp/uris"
sed -n "s/^'\([^']*\)' .* SHA256:\([0-9a-f]*\)\$/\2 \1/p" "$tmp/uris" | sort -k 2 > "$tmp/lock"
[ "$(grep -c "^'" "$tmp/uris")" = "$(wc -l < "$tmp/lock")" ] || { echo "some packages have no SHA-256" >&2; exit 1; }
{
    echo "# Written by pin.sh $when. SHA-256 and address of each Debian package."
    cat "$tmp/lock"
} > packages.lock
echo "Pinned $(wc -l < "$tmp/lock") packages, with $kernel."
