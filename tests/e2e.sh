#!/bin/bash
# End-to-end checks with the real Docker CLI. Needs root and a running capillary daemon.
export DOCKER_HOST=unix:///run/capillary.sock
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
pass=0; fail=0
t() { timeout -k 1 15 "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
run() { t docker run --rm --network none "$@"; }

docker image inspect "$IMG" >/dev/null 2>&1 || t docker pull -q "$IMG" >/dev/null
check "stdout"            "hi"        "$(run $IMG echo hi 2>/dev/null)"
check "stderr"            "oops"      "$(run $IMG sh -c 'echo oops >&2' 2>&1 >/dev/null)"
run $IMG sh -c 'exit 7';   check "exit code" 7 $?
check "stdin"             "piped"     "$(echo piped | run -i $IMG cat)"
check "large stdin"       "3000000"   "$(head -c 3000000 /dev/zero | run -i $IMG wc -c)"
check "large stdout"      "5000000"   "$(run $IMG head -c 5000000 /dev/zero | wc -c)"
check "env and workdir"   "x /tmp"    "$(run -e A=x -w /tmp $IMG sh -c 'echo $A $PWD')"
check "user"              "65534"     "$(run -u nobody $IMG id -u)"
check "host name"         "box"       "$(run --hostname box $IMG hostname)"
check "entrypoint"        "a b"       "$(run --entrypoint echo $IMG a b)"
run $IMG nosuchprogram >/dev/null 2>&1; check "missing program" 127 $?
check "terminal"          "/dev/"     "$(script -qec "timeout -k 1 10 docker run --rm --network none -it $IMG sh -c 'test -t 0 && echo /dev/'" /dev/null </dev/null | tr -d '\r\n\0' | sed 's/^^@//')"

check "own processes only" "1"        "$(run $IMG sh -c 'ls /proc | grep -c "^[0-9]*$" | awk "{print (\$1<5)}"')"
check "host files hidden" "0"         "$(run $IMG sh -c 'ls /var/lib/capillary 2>/dev/null | wc -l')"
check "no device access"  "denied"    "$(run $IMG sh -c 'mknod /tmp/d b 8 0 2>/dev/null || echo denied')"
check "no mounting"       "denied"    "$(run $IMG sh -c 'mount -t tmpfs x /mnt 2>/dev/null || echo denied')"
check "kernel settings read-only" "denied" "$(run $IMG sh -c 'echo x 2>/dev/null > /proc/sys/kernel/hostname || echo denied' 2>/dev/null)"
check "only loopback"     "lo"        "$(run $IMG sh -c 'ls /sys/class/net | tr -d "\n"')"
check "loopback works"    "yes"       "$(run $IMG sh -c 'ping -c1 -W1 127.0.0.1 >/dev/null && echo yes')"
check "root file system read-only" "denied" "$(run --read-only $IMG sh -c 'touch /x 2>/dev/null || echo denied')"

d=$(mktemp -d); echo from-host > $d/f
check "bind mount"        "from-host" "$(run -v $d:/m $IMG cat /m/f)"
run -v $d:/m $IMG sh -c 'echo back > /m/g'; check "bind mount write" "back" "$(cat $d/g)"
check "read-only bind"    "denied"    "$(run -v $d:/m:ro $IMG sh -c 'touch /m/x 2>/dev/null || echo denied')"
run -v e2evol:/v $IMG sh -c 'echo kept > /v/a'
check "named volume"      "kept"      "$(run -v e2evol:/v $IMG cat /v/a)"
check "memory limit"      "killed"    "$(run -m 20m $IMG sh -c 'head -c 60000000 /dev/zero | tail >/dev/null; [ $? -ne 0 ] && echo killed' 2>/dev/null)"
t docker run --rm -p 8080:80 $IMG true >/dev/null 2>&1; check "unsupported option is refused" 125 $?

docker rm -f e2e >/dev/null 2>&1
t docker run -d --name e2e --network none $IMG sh -c 'echo one; echo two; trap "exit 0" TERM; while :; do sleep 0.1; done' >/dev/null 2>&1
sleep 0.3
check "ps"                "e2e"       "$(docker ps --format '{{.Names}}' | grep -x e2e)"
check "logs"              "one two"   "$(docker logs e2e | xargs)"
check "logs --tail"       "two"       "$(docker logs --tail 1 e2e)"
check "exec"              "in 1"      "$(t docker exec e2e sh -c 'echo in $(cat /proc/1/comm | wc -l)')"
t docker exec e2e sh -c 'exit 5'; check "exec exit code" 5 $?
check "exec stdin"        "zz"        "$(echo zz | t docker exec -i e2e cat)"
check "exec cannot mount" "denied"    "$(t docker exec e2e sh -c 'mount -t tmpfs x /mnt 2>/dev/null || echo denied')"
s=$(date +%s); t docker stop e2e >/dev/null; check "stop is quick" "1" "$(( $(date +%s)-s < 3 ))"
check "ps shows exit"     "exited 0"  "$(docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' e2e)"
t docker start e2e >/dev/null; check "start again" "running" "$(docker inspect -f '{{.State.Status}}' e2e)"
t docker rm -f e2e >/dev/null; check "rm" "" "$(docker ps -a --format '{{.Names}}' | grep -x e2e)"

out=$(for i in $(seq 20); do run $IMG echo $i & done; wait); check "20 at once" "210" "$(echo "$out" | awk '{s+=$1} END {print s}')"
check "bad digest name refused" "1" "$(t docker pull "mirror.gcr.io/library/alpine:nope-$$" >/dev/null 2>&1; echo $?)"
BIG=${BIG:-mirror.gcr.io/library/python:3.12-slim}
docker image inspect $BIG >/dev/null 2>&1 || timeout -k 1 120 docker pull -q $BIG >/dev/null
check "image with large layers" "3.12" "$(run $BIG python -c 'import ssl, sqlite3, sys; print("%d.%d" % sys.version_info[:2])')"
sleep 0.3; check "nothing left running" "1" "$(pgrep -cx capillary)"
rm -rf "$d"; echo "$pass passed, $fail failed"; [ $fail == 0 ]
