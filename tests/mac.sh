#!/bin/bash
# End-to-end checks for macOS with the real Docker CLI. Needs no root.
# Start the daemon first, without its window: ./capillary --dashboard off
# Docker holds the user's own containers too, so this only touches names that start with capmac-e2e.
cd "$(dirname "$0")/.." || exit 1
BIN=${BIN:-./capillary}
SOCK=${SOCK:-$HOME/.capillary/capillary.sock}
export DOCKER_HOST=unix://$SOCK BUILDX_BUILDER=default
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
N=capmac-e2e
docker version >/dev/null 2>&1 || { echo "capillary is not running, or Docker is not"; exit 1; }
# macOS has no timeout command, and the Docker CLI ignores SIGALRM. A timeout is printed so that the check fails.
limit() { perl -e '$t = shift; $p = fork; exec @ARGV or exit 127 if !$p; $SIG{ALRM} = sub { kill 9, $p; print "timed out\n"; exit 124 };
  alarm $t; waitpid $p, 0; exit($? & 127 ? 1 : $? >> 8)' "$@"; }
t() { limit 20 "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then echo "ok    $1"; else printf 'FAIL  %s\n  wanted: %s\n  got:    %s\n' "$1" "$2" "$3"; fi; }
run() { local name=$1; shift; t docker run --rm --name $N-$name "$@"; }
clean() { docker ps -aq -f "name=^/$N" | xargs docker rm -f >/dev/null 2>&1; docker rmi $N >/dev/null 2>&1; }

clean
d=$(mktemp -d "$HOME/.$N.XXXXXX") || exit 1 # In the home folder, because every Docker VM shares that one.
trap 'clean; rm -rf "${d:?}"' EXIT
trap 'sleep 3; exit 1' INT TERM # Lets the containers that are just starting appear, so that clean finds them.
docker image inspect $IMG >/dev/null 2>&1 || limit 60 docker pull -q $IMG >/dev/null
echo from-host >"$d/f"; echo "built $$" >"$d/b"; printf "FROM $IMG\nCOPY b /b\nRUN cat /b /b > /c\nCMD cat /c\n" >"$d/Dockerfile"
t docker run -d --name $N -p 127.0.0.1::80 $IMG sh -c \
  'echo one; echo two >&2; exec nc -lk -p 80 -e sh -c "read x; printf \"HTTP/1.0 200 OK\r\n\r\npage\""' >/dev/null

{ # Independent checks run side by side.
check "stdout"            "hi"        "$(run out $IMG echo hi 2>/dev/null)" &
check "stderr"            "oops"      "$(run err $IMG sh -c 'echo oops >&2' 2>&1 >/dev/null)" &
check "exit code"         "7"         "$(run code $IMG sh -c 'exit 7'; echo $?)" &
check "stdin"             "piped"     "$(echo piped | run in -i $IMG cat)" &
check "large stdin"       "30000000"  "$(head -c 30000000 /dev/zero | run bigin -i $IMG wc -c)" &
check "large stdout"      "30000000"  "$(run bigout $IMG head -c 30000000 /dev/zero | wc -c | xargs)" &
check "terminal"          "is a tty"  "$(t script -q /dev/null docker run --rm --name $N-tty -it $IMG \
  sh -c 'test -t 0 && test -t 1 && echo is a tty' </dev/null | tr -d '\r\b' | sed 's/^^D//')" &
check "bind mount"        "from-host" "$(run mount -v "$d:/m" $IMG cat /m/f)" &
check "bind mount write"  "back"      "$(run write -v "$d:/m" $IMG sh -c 'echo back > /m/g'; cat "$d/g")" &
check "published port"    "page"      "$(curl -s --noproxy '*' --retry 5 --retry-all-errors --retry-delay 1 -m 10 "http://$(docker port $N 80)/")" &
check "logs"              "one two"   "$(t docker logs $N 2>&1 | sort | xargs)" &
check "exec stdin"        "zz"        "$(echo zz | t docker exec -i $N cat)" &
check "exec exit code"    "5"         "$(t docker exec $N sh -c 'exit 5'; echo $?)" &
check "logs -f ends"      "one two 0" "$(t docker run -d --name $N-logs $IMG sh -c 'echo one; sleep 2; echo two' >/dev/null
  echo $(t docker logs -f $N-logs; echo $?))" &
check "build"             "built $$ built $$" "$(limit 50 docker build -q -t $N "$d" >/dev/null 2>"$d/err" || cat "$d/err"
  run build $N | xargs)" &
wait
check "20 at once"        "210"       "$(for i in $(seq 20); do run $i $IMG echo $i & done | awk '{s+=$1} END {print s}')"

# The daemon itself
check "private files"     "700 600"   "$(/usr/bin/stat -f %Lp "$HOME/.capillary" "$HOME/.capillary/capillary.sock" | xargs)"
o=$(limit 5 "$BIN" --dashboard 8000 2>&1); check "dashboard port refused" "1 1" "$? $(echo "$o" | grep -c '^capillary: .*--dashboard')"
o=$(limit 5 "$BIN" --dashboard off 2>&1); check "second daemon refused" "1 1" "$? $(echo "$o" | grep -c '^capillary: already running on')"
} | tee "$d/results"

pass=$(grep -c '^ok ' "$d/results"); fail=$(grep -c '^FAIL ' "$d/results")
echo "$pass passed, $fail failed"; [ $fail == 0 ]
