#!/bin/bash
# Checks logs: times, order, rotation, drivers, and the collector that writes them. Needs root, the Docker CLI and a running
# capillary daemon. Takes about a minute. The parts run at the same time, and after them
# `killed`, which ends the collector, and `watchers`, which lets nobody watch files for a while.
# REAL=1 also starts a private dockerd, if there is one, and expects the same from it. Name parts to run only those: tests/logs.sh same loss
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
SLOW=${SLOW:-1}; ROOT=/var/lib/capillary
pass=0; fail=0
t() { timeout -k 1 $((30*SLOW)) docker "$@"; }
run() { t run --rm --network none "$@"; }
up() { t run -d --network none "$@" >/dev/null; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
says() { t "${@:2}" 2>&1 | grep -c -- "$1"; } # how many lines say this
dir() { echo "$ROOT/containers/$(t inspect -f '{{.Id}}' "$1")"; }
size() { cat "$(dir "$1")"/log.* | wc -c; }
until_() { for _ in $(seq $((100*SLOW))); do [ "$(eval "$1")" == "$2" ] && break; sleep .05; done; eval "$1"; }

# Six lines, one of them on stderr, and one without an end. There is a pause around stderr, because no engine knows the order of two
# pipes that both have something, as after a moment on a busy disk. The same commands for every engine: name of the container.
PROG='for i in 1 2 3 4 5 6; do echo line $i; if [ $i = 3 ]; then sleep .4; echo err $i >&2; sleep .3; fi; sleep .1; done; printf end'
cases() { local n=$1
  l() { t logs "$@" "$n" 2>&1 | xargs; }
  at() { t logs -t "$n" 2>/dev/null | sed -n "$1p" | cut -d' ' -f1; } # the time of a line of stdout
  local two four; two=$(at 2); four=$(at 4)
  echo "all: $(l)"
  echo "times: $(t logs -t "$n" 2>&1 | sed -E 's/^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{9}Z /T /' | xargs)"
  echo "times go up: $(t logs -t "$n" 2>&1 | cut -d' ' -f1 | sort -C && echo yes)"
  echo "since: $(l --since "$four")"
  echo "until: $(l --until "$four")"
  echo "since and until: $(l --since "$two" --until "$four")"
  echo "since the start: $(l --since "$(t inspect -f '{{.State.StartedAt}}' "$n")" | wc -w)"
  echo "since later: $(l --since 2100-01-01T00:00:00Z)"
  echo "until 1970: $(l --until 1970-01-02T00:00:00Z)"
  for i in 0 1 2 3 5 100 all -1; do echo "tail $i: $(l --tail $i)"; done
  echo "tail, then until: $(l --tail 3 --until "$four")"
  echo "tail, then since: $(l --tail 5 --since "$four")"
  echo "tail with times: $(t logs -t --tail 2 "$n" | cut -d' ' -f2- | xargs)"
  echo "only stderr: $(t logs "$n" 2>&1 >/dev/null | xargs)"
  echo "follow, ended: $(l -f)"
  echo "follow until: $(l -f --until "$two")"
  echo "details: $(t logs --details --tail 2 "$n" | tr '\n' '|')"
}
WANTED='all: line 1 line 2 line 3 err 3 line 4 line 5 line 6 end
times: T line 1 T line 2 T line 3 T err 3 T line 4 T line 5 T line 6 T end
times go up: yes
since: line 4 line 5 line 6 end
until: line 1 line 2 line 3 err 3 line 4
since and until: line 2 line 3 err 3 line 4
since the start: 15
since later: 
until 1970: 
tail 0: 
tail 1: end
tail 2: line 6 end
tail 3: line 5 line 6 end
tail 5: err 3 line 4 line 5 line 6 end
tail 100: line 1 line 2 line 3 err 3 line 4 line 5 line 6 end
tail all: line 1 line 2 line 3 err 3 line 4 line 5 line 6 end
tail -1: line 1 line 2 line 3 err 3 line 4 line 5 line 6 end
tail, then until: 
tail, then since: line 4 line 5 line 6 end
tail with times: line 6 end
only stderr: err 3
follow, ended: line 1 line 2 line 3 err 3 line 4 line 5 line 6 end
follow until: line 1 line 2
details:  line 6| end'

same() { # what docker logs shows, compared with Docker
for i in json-file local; do t run --name logsa-$i --log-driver $i --network none $IMG sh -c "$PROG" >/dev/null 2>&1; check "logs, $i" "$WANTED" "$(cases logsa-$i)"; t rm logsa-$i >/dev/null; done
# With files so small that every few lines begin a new one, all of this must work across files.
t run --name logsa --log-opt max-size=40 --log-opt max-file=100 --network none $IMG sh -c "$PROG" >/dev/null 2>&1
check "logs in many files"   "$WANTED"   "$(cases logsa)"; check "there are many files" "yes" "$([ "$(ls "$(dir logsa)" | grep -c '^log\.')" -gt 6 ] && echo yes)"; t rm logsa >/dev/null
if [ "$REAL" ]; then
  mkdir "$d/docker"; dockerd --data-root "$d/docker/data" --exec-root "$d/docker/run" --pidfile "$d/docker/pid" -H "unix://$d/docker/sock" --bridge none --iptables=false --ip6tables=false >"$d/docker/log" 2>&1 & p=$!
  export DOCKER_HOST=unix://$d/docker/sock; for _ in $(seq $((100*SLOW))); do t version >/dev/null 2>&1 && break; sleep .2; done
  t pull -q $IMG >/dev/null; t run --name logsa --network none $IMG sh -c "$PROG" >/dev/null 2>&1
  check "real Docker shows the same" "$WANTED" "$(cases logsa)"
  t rm logsa >/dev/null; export DOCKER_HOST=unix:///run/capillary.sock; kill $p; wait $p 2>/dev/null; umount "$d/docker/data" 2>/dev/null
else echo "skipped: real Docker. REAL=1 tries it"; fi
}

rotate() { # limits on size
up --name logsb-other $IMG sh -c 'while :; do echo tick; sleep .1; done'
up --name logsb --log-opt max-size=1m --log-opt max-file=3 $IMG sh -c 'yes 0123456789abcdef | head -c 200000002; echo last'
most=0; slow=0; while [ "$(t inspect -f '{{.State.Running}}' logsb)" == true ]; do
  n=$(size logsb 2>/dev/null); [ "$n" -gt $most ] && most=$n; s=$(date +%s%N); t logs --tail 1 logsb-other >/dev/null; s=$((($(date +%s%N)-s)/1000000)); [ $s -gt $slow ] && slow=$s; done
echo "      200 MB of output: about $most bytes on disk, others answered within $slow ms"
# While it runs, a file can be counted that is deleted a moment later, so there can seem to be one more.
check "200 MB stay below 3 MB" "yes yes 3 last" "$([ $most -le 4000000 ] && echo yes) $(size logsb | awk '$1 > 1900000 && $1 <= 3000000 {print "yes"}') $(ls "$(dir logsb)" | grep -c '^log\.') $(t logs --tail 1 logsb)"
check "others go on meanwhile" "yes"     "$([ $slow -lt $((2000*SLOW)) ] && t logs --since 1s logsb-other | grep -c tick | awk '{print ($1 > 5 ? "yes" : $1)}')"
check "whole lines are left" "1"         "$(t logs logsb | sort -u | grep -vc last)"
t rm -f logsb logsb-other >/dev/null
t run --name logsb --log-opt max-size=10k --network none $IMG seq 5000 >/dev/null
check "only max-size keeps one file" "1 5000" "$(ls "$(dir logsb)" | grep -c '^log\.') $(t logs --tail 1 logsb)"; t rm logsb >/dev/null
t run --name logsb --log-opt max-size=1m --log-opt max-file=2 --network none $IMG sh -c 'head -c 3000000 /dev/zero | tr "\0" a' >/dev/null
check "a line without an end" "yes"      "$([ "$(t logs logsb | wc -c)" -gt 900000 ] && echo yes)"; t rm logsb >/dev/null
# A client that stops reading holds up its container, as in Docker, and nobody else. It must get everything in the end.
mkfifo "$d/f"; (run --name logsb-slow --log-opt max-size=100k $IMG seq 300000 >"$d/f") & exec 7<"$d/f"; sleep 1
check "a slow client holds its container" "true hi" "$(t inspect -f '{{.State.Running}}' logsb-slow) $(run $IMG echo hi)"
check "a slow client gets all" "$(seq 300000 | md5sum)" "$(md5sum <&7)"; exec 7<&-; wait
check "the default is a limit" "json-file map[] json-file" "$(up --name logsb $IMG true; t inspect -f '{{.HostConfig.LogConfig.Type}} {{.HostConfig.LogConfig.Config}}' logsb) $(t info -f '{{.LoggingDriver}}')"; t rm logsb >/dev/null
}

drivers() { # and their options
check "none shows but keeps nothing" "shown 1 0" "$(t run --name logsc --log-driver none --network none $IMG echo shown) $(says 'configured logging driver does not support reading' logs logsc) $(ls "$(dir logsc)" | grep -c '^log\.')"
check "none, started again"  "shown"     "$(t start -a logsc)"; t rm logsc >/dev/null
check "none loses nothing"   "5000000"   "$(run --log-driver none $IMG head -c 5000000 /dev/zero | wc -c)"
t create --name logsc --log-driver local --log-opt max-size=1.5m --log-opt max-file=2 $IMG true >/dev/null
check "options in inspect"   "local map[max-file:2 max-size:1.5m]" "$(t inspect -f '{{.HostConfig.LogConfig.Type}} {{.HostConfig.LogConfig.Config}}' logsc)"; t rm logsc >/dev/null
for i in syslog journald fluentd nosuch; do check "refused: $i" "1" "$(says "does not support the logging driver $i" create --log-driver $i $IMG true)"; done
for i in tag=x labels=a compress=true mode=non-blocking; do check "refused: $i" "1" "$(says "does not support the logging option ${i%=*}" create --log-opt $i $IMG true)"; done
check "wrong options"        "1 1 1 1"   "$(echo $(says 'must be a positive number' create --log-opt max-size=0 $IMG true; says "invalid size: 'x'" create --log-opt max-size=x $IMG true; says "invalid size: '-1'" create --log-opt max-size=-1 $IMG true; says 'max-file cannot be less than 1' create --log-opt max-file=0 $IMG true))"
api() { curl -s --unix-socket /run/capillary.sock "http://d/v1.44/containers/logsc/$1"; }
up --name logsc $IMG sh -c 'echo out; echo err >&2'; t wait logsc >/dev/null
check "no stream asked for"  "1"         "$(api logs | grep -c "at least one of 'stdout' or 'stderr'")"
check "one stream asked for" "err"       "$(api 'logs?stderr=1' | tail -c 4)"; t rm logsc >/dev/null
}

streams() { # /dev/stdout, users and terminals
check "/dev/stdout does not clear the log" "a b c" "$(t run --name logsd --network none $IMG sh -c 'echo a; echo b >/dev/stdout; echo c >/dev/stdout' >/dev/null; t logs logsd | xargs)"; t rm logsd >/dev/null
check "a normal user opens it again" "a 65534 b" "$(run -u nobody $IMG sh -c 'echo a >/dev/stdout; stat -L -c %u /proc/self/fd/1; sleep .3; echo b >/dev/stderr' 2>&1 | xargs)"
check "and one that root became" "a b"   "$(run $IMG su nobody -s /bin/sh -c 'echo a >/dev/stdout; sleep .3; echo b >/dev/stderr' 2>&1 | xargs)"
check "and in exec"          "a"         "$(up --name logsd $IMG sleep 100; t exec -u nobody logsd sh -c 'echo a >/dev/stdout')"; t rm -f logsd >/dev/null
check "a pipe, not a file"   "fifo"      "$(run $IMG stat -L -c %F /dev/stdout)"
pty() { script -qec "timeout --foreground -k 1 $((20*SLOW)) docker $*" /dev/null; }
check "a terminal"           "in 65534"  "$(pty run --rm --network none -it -u nobody $IMG "sh -c 'read x; test -t 1 && echo \$x \$(stat -L -c %u /dev/stdin) >/dev/stdout'" <<<in | tr -d '\r' | tail -1)"
check "much from a terminal" "100001"    "$(pty run --rm --network none -it $IMG seq 0 100000 </dev/null | tr -d '\r\0' | sed 's/^^@//; s/^\x08*//' | grep -c '^[0-9]*$')"
up -t --name logsd $IMG sh -c 'echo one; echo two >&2'; t wait logsd >/dev/null
check "a terminal has one stream" "one two " "$(t logs logsd 2>/dev/null | tr '\r\n' ' ' | tr -s ' ')"; t rm logsd >/dev/null
up -it --name logsd $IMG sh -c 'stty raw -echo; echo up; sleep 100'; until_ 't logs logsd | grep -c up' 1 >/dev/null
(head -c 300000 /dev/zero; sleep 2) | timeout 4 curl -sN -X POST --unix-socket /run/capillary.sock -H 'Upgrade: tcp' -H 'Connection: Upgrade' -T - "http://d/containers/logsd/attach?stream=1&stdin=1" >/dev/null 2>&1 & sleep 1
check "a terminal that nobody reads holds up nobody" "hi" "$(run $IMG echo hi)"; t rm -f logsd >/dev/null; wait
check "a program that closes its output" "early 7" "$(echo $(run $IMG sh -c 'echo early; exec >&- 2>&-; sleep .5; exit 7' | xargs; echo ${PIPESTATUS[0]}))"
}

live() { # those who watch
up --name logse $IMG sh -c 'for i in 1 2 3; do echo $i; echo e$i >&2; sleep .3; done; sleep .3; printf "no end"; sleep 3'
until_ 't logs logse 2>&1 | grep -c e3' 1 >/dev/null; at=$(t logs -t logse 2>&1 | sed -n 's/ e3$//p')
check "follow, from a time on" "e3 no end" "$(timeout 2 docker logs -f --since "$at" logse 2>&1 | xargs)"
check "a line without an end is shown at once" "no end" "$(t logs --tail 1 logse)"
check "follow ends with the container" "1 2 3 no end" "$(t logs -f logse 2>/dev/null | xargs)"; t rm -f logse >/dev/null
up --name logse $IMG sh -c 'echo first; sleep 100'; until_ 't logs logse' first >/dev/null
(t attach --no-stdin logse >"$d/a"; echo "ended" >>"$d/a") & sleep $SLOW; t restart -t 0 logse >/dev/null; wait
check "attach ends with the run" "ended" "$(cat "$d/a")"
check "every run is in the log" "first first" "$(until_ 't logs logse | xargs' 'first first')"
check "one run, by its start" "first"    "$(t logs --since "$(t inspect -f '{{.State.StartedAt}}' logse)" logse)"; t rm -f logse >/dev/null
check "more input than the program takes" "0 5" "$(for c in true 'sleep .5; exit 5'; do head -c 3000000 /dev/zero | run -i $IMG sh -c "$c"; echo $?; done | xargs)"
check "much input for a program that writes more" "3000000" "$(head -c 3000000 /dev/zero | tr '\0' x | run -i $IMG od -v -An -c | tr -cd x | wc -c)"
check "the end waits for the log" "20"   "$(for i in $(seq 20); do up --name logse$i $IMG sh -c 'seq 20000; echo done'; t wait logse$i >/dev/null; t logs --tail 1 logse$i; t rm logse$i >/dev/null; done | grep -c done)"
}

loss() { # 50 runs with 5 MB each, five at a time
want=$(seq 1 830000 | head -c 5000000 | md5sum)
five() { for i in $(seq 10); do run $IMG sh -c 'seq 1 830000 | head -c 5000000' | md5sum; done; }
check "50 runs lose nothing" "50"        "$(for i in 1 2 3 4 5; do five & done | grep -cx -- "$want")"
}

killed() { # the collector ends while containers write
collector() { for p in $(pgrep -x capillary); do for f in /proc/$p/fd/*; do [ "$(readlink "$f")" == $ROOT/logs.lock ] && echo $p; done; done; }
up --name logsf --init $IMG sh -c 'i=0; while :; do i=$((i+1)); echo $i; sleep .02; done'
up --name logsf-t -t $IMG sh -c 'i=0; while :; do i=$((i+1)); echo $i; sleep .02; done'
# This one writes without a pause, so the collector is nearly always at work when it ends.
up --name logsf-busy --log-opt max-size=2m --log-opt max-file=50 $IMG sh -c 'i=0; while [ $i -lt 400000 ]; do i=$((i+1)); echo $i; done; sleep 100'
up --name logsf-last $IMG sh -c 'sleep 1.5; echo last words'
(t attach --no-stdin logsf >"$d/seen") & was=""
for i in 1 2 3 4 5 6; do sleep .4; p=$(collector); kill -9 $p; was="$was$p "; done; sleep .3
check "there is one collector" "1 7"     "$(collector | wc -w) $(echo $was $(collector) | tr ' ' '\n' | sort -u | wc -l)"
check "containers go on"     "true true" "$(t inspect -f '{{.State.Running}}' logsf logsf-t | xargs)"
check "nothing is lost of the end" "last words" "$(t logs logsf-last)"
until_ 't logs --tail 1 logsf-busy' 400000 >/dev/null; t stop -t 1 logsf logsf-t >/dev/null; wait
whole() { tr -d '\r' | awk '$1 != NR {bad = 1} END {print (NR > 50 && !bad ? "whole" : NR " " bad)}'; }
check "nothing is lost of the rest" "whole whole whole" "$(t logs logsf | whole) $(t logs logsf-t | whole) $(t logs logsf-busy | whole)"
check "attach goes on"       "yes"       "$(cmp <(t logs logsf | tail -n +$(head -1 "$d/seen")) "$d/seen" && echo yes)"
t rm -f logsf logsf-t logsf-last logsf-busy >/dev/null
check "it ends with the last container" "0" "$(until_ '[ "$(docker ps -q | wc -l)" == 0 ] && collector | wc -w' 0)"
check "nothing is held" "0"              "$(until_ "ls -l /proc/\$(pgrep -ox capillary)/fd | grep -c 'pipe:\|ptmx'" 0)"
# With one processor, the daemon often hears of the end of a collector before it hears what that finished. The log must not begin
# again then, or the container is never quite gone.
p=$(pgrep -ox capillary); cpus=$(taskset -cp $p | sed 's/.*: //'); taskset -acp 0 $p >/dev/null; end=$((SECONDS + 12))
many() { while [ $SECONDS -lt $end ]; do timeout -k 1 $((8*SLOW)) docker run --rm --network none $IMG echo fits || echo stuck; done; }
check "containers are gone when they end" "fits" "$( (many & many; wait) 2>&1 | sort -u | xargs)"; taskset -acp "$cpus" $p >/dev/null
}

watchers() { # the engine works also when other programs have used up what the kernel gives for watching files
# Nobody else must work meanwhile: the limit is for all of this user's programs, and the last check counts how often the daemon wakes up.
n=/proc/sys/fs/inotify/max_user_instances; had=$(cat $n)
check "the engine asks for enough" "yes" "$([ "$had" -ge 1024 ] && [ "$(cat ${n%instances}watches)" -ge 524288 ] && echo yes)"
within() { local s; s=$(date +%s%N); "$@"; [ $((($(date +%s%N)-s)/1000000)) -lt $((2000*SLOW)) ] && echo soon; }
trap 'echo "$had" >$n; exit 1' INT TERM; echo 1 >$n
check "run without inotify"  "x soon"    "$(within run $IMG echo x | xargs)"
up --name logsg $IMG sleep 1; check "wait without inotify" "0 soon" "$(within t wait logsg | xargs)"; t rm logsg >/dev/null
up --name logsg $IMG sh -c 'echo a; sleep 1; echo b'; check "logs -f without inotify" "a b soon" "$(within t logs -f logsg | xargs)"; t rm logsg >/dev/null
up --name logsg --init $IMG sleep 100
check "stop without inotify" "logsg soon" "$(within t stop -t 10 logsg | xargs)"
# The file with the events is full on the way, so that they go on in a new one.
(t events --filter container=logsg --filter event=start --filter event=destroy --format '{{.Action}}' --until $(($(date +%s)+3+3*SLOW)) >"$d/e") & e=$!; sleep 1
t start logsg >/dev/null; head -c 1100000 /dev/zero | tr '\0' ' ' >>$ROOT/events.log; echo >>$ROOT/events.log; t rm -f logsg >/dev/null; s=$SECONDS
wait $e; check "events without inotify" "start destroy yes" "$(xargs <"$d/e") $([ $((SECONDS-s)) -le $((3+5*SLOW)) ] && echo yes)"
echo "$had" >$n
up --name logsg $IMG sleep 100; (t logs -f logsg; t wait logsg) & sleep $((1+SLOW))
naps() { for p in $(pgrep -x capillary); do awk '/^voluntary/ {print $2}' "/proc/$p/status"; done; }
was=$(naps); sleep 3; check "nobody wakes up with it" "$was" "$(naps)"; t rm -f logsg >/dev/null; wait
}

docker image inspect $IMG >/dev/null 2>&1 || timeout $((120*SLOW)) docker pull -q $IMG >/dev/null
all=$(mktemp -d) || exit 1; trap 'rm -rf "${all:?}"' EXIT; trap 'kill $(jobs -p) 2>/dev/null; exit 1' INT TERM
ALL="same rotate drivers streams live loss killed watchers"; [ $# == 0 ] || ALL=$*
part() { d=$all/$1.d; mkdir "$d"; pass=0; fail=0; "$1" >"$all/$1" 2>&1; echo "$pass $fail" >"$all/$1.sum"; }
for i in $ALL; do [ $i == killed ] || [ $i == watchers ] || part $i & done; wait
for i in killed watchers; do [[ " $ALL " != *" $i "* ]] || (part $i); done
for i in $ALL; do cat "$all/$i"; read -r p f <"$all/$i.sum" || { echo "FAIL  $i did not finish"; p=0; f=1; }; pass=$((pass+p)); fail=$((fail+f)); done
echo "$pass passed, $fail failed"; [ $fail == 0 ]
