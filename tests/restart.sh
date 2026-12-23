#!/bin/bash
# Checks what happens when the engine stops and starts again. Needs root, the Docker CLI and a running capillary daemon.
# It restarts that daemon with the same arguments, which stops all of its containers.
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock DOCKER_BUILDKIT=0
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
SLOW=${SLOW:-1}
pass=0; fail=0
t() { timeout -k 1 $((15*SLOW)) docker "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
until_() { for _ in $(seq $((100*SLOW))); do [ "$(eval "$1")" == "$2" ] && break; sleep .1; done; eval "$1"; }
d=$(mktemp -d); trap 'rm -rf "${d:?}"' EXIT
pid=$(pgrep -xo capillary); mapfile -d '' -t args <"/proc/$pid/cmdline"; cp "/proc/$pid/exe" "$d/capillary"
again() { # signal
  kill -"$1" "$pid"; while [ -d "/proc/$pid" ]; do sleep .02; done
  (umask 077; exec setsid "$d/capillary" "${args[@]:1}" >/dev/null 2>&1 </dev/null) & pid=$!; disown
  for _ in $(seq $((100*SLOW))); do t version >/dev/null 2>&1 && break; sleep .05; done; }
docker image inspect "$IMG" >/dev/null 2>&1 || t pull -q "$IMG" >/dev/null
t rm -f e2e e2e-net >/dev/null 2>&1

# The one that shares the network is newer, so it is the first to be started again.
t run -d --init --name e2e-net --restart unless-stopped "$IMG" sleep 1000 >/dev/null
t run -d --init --name e2e --restart unless-stopped --network container:e2e-net "$IMG" sleep 1000 >/dev/null
net() { t exec "$1" readlink /proc/self/ns/net 2>/dev/null; }
printf 'FROM %s\nRUN sleep 60\n' "$IMG" >"$d/Dockerfile"
for sig in TERM KILL; do
  docker wait e2e >/dev/null 2>&1 & wait=$!
  docker build --no-cache "$d" >/dev/null 2>&1 & build=$!
  until_ 'docker ps -q | wc -l' 3 >/dev/null
  again $sig
  check "$sig ends the requests" "0" "$(until_ 'ps -o pid= -p '"$wait,$build"' | wc -l' 0)"
  check "$sig: both run again"  "e2e e2e-net" "$(until_ "docker ps --format '{{.Names}}' | sort | xargs" 'e2e e2e-net')"
  check "$sig: same network"    "yes" "$([ -n "$(net e2e)" ] && [ "$(net e2e)" == "$(net e2e-net)" ] && echo yes)"
  check "$sig: nothing is left of the build" "2 0" "$(docker ps -aq | wc -l) $(ls /var/lib/capillary/tmp | wc -l)"
done
t stop -t 1 e2e-net >/dev/null; again TERM; sleep .5
check "without its network it stays down" "" "$(docker ps -q)"
t rm -f e2e e2e-net >/dev/null
echo "$pass passed, $fail failed"; [ $fail == 0 ]
