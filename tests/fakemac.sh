#!/bin/bash
# Runs the Mac's program, vm/main.blood, on Linux. fakemac/fake.c takes the place of macOS, with QEMU for the virtual machine. So
# this shows whether the program does the right things in the right order, but not whether macOS does what it is asked to.
# Needs the same as guest.sh, and Blood in ~/.blood/bin or $BLOOD. Name parts to run only those: fakemac.sh sleep
cd "$(dirname "$0")/.." || exit 1
. tests/fakemac/pack.sh
d=$(mktemp -d "${TMPDIR:-/var/tmp}/capfake.XXXXXX") || exit 1
end() { for p in "$d"/*/pid; do kill -9 "$(cat "$p" 2>/dev/null)" 2>/dev/null; done; pkill -9 -f "qemu-system-aarch64.*$d/"; rm -rf "${d:?}"; }
trap end EXIT; trap 'exit 1' INT TERM
export IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
mkdir -p "$d/app/MacOS" "$d/app/Resources" "$d/src"
cp vm/*.blood vm/package.lock tests/fakemac/fake.c "$d/src"; python3 -I tests/fakemac/port.py "$d/src" || exit 1
blood=${BLOOD:-$(command -v blood || echo ~/.blood/bin/blood)}
(cd "$d/src" && "$blood" pkg fetch >/dev/null && "$blood" build vm.main --dev -o "$d/app/MacOS/capillary") >"$d/build" 2>&1 && python3 -I tests/fakemac/port.py "$d/src" "$d/app/MacOS/capillary" || { cat "$d/build"; exit 1; }
pack "$d"; mv "$d/initrd" "$d/app/Resources/"; cp $image "$d/app/Resources/Image"
BIN=$d/app/MacOS/capillary

check() { if [ "$2" == "$3" ]; then echo "ok    $1${4:+  ($4)}"; else printf 'FAIL  %s\n  wanted: %s\n  got:    %s\n' "$1" "$2" "$3"; fi; }
until_ok() { local n=$1; shift; for _ in $(seq $((n * 20))); do "$@" >/dev/null 2>&1 && return; sleep 0.05; done; return 1; }
# Every part has a home, a guest and a virtual clock of its own.
home() { export HOME=$d/$1 FAKE_DIR=$d/$1 FAKE_CID=$2 FAKE_SLEPT=$d/$1/slept; mkdir -p "$HOME"; cd "$HOME" || exit 1; unset DOCKER_CONTEXT
  export DOCKER_HOST=unix://$HOME/.capillary/capillary.sock; vm=$HOME/.capillary/vm; echo 0 >slept; }
start() { "$BIN" --dashboard off --cpus 4 --memory 1g "$@" 2>>log & pid=$!; echo $pid >pid; until_ok 40 docker version; }
stop() { kill $pid; until_ok 30 gone; }
gone() { ! kill -0 $pid 2>/dev/null; }
is() { [ "$(cat "$vm/state")" == "$1" ]; }
ms() { echo $((($(date +%s%N) - since) / 1000000)); }
# Sends the window's request on the socket $1, and waits $2 seconds for the answer.
look() { curl -s -m "$2" --unix-socket "$HOME/.capillary/$1" http://x/containers/json; }

part_sleep() {
  home sleep $((200 + $$ % 1000 * 10)); start --sleep 5; check "starts" 0 $?
  docker pull -q "$IMG" >/dev/null; check "awake at first" awake "$(cat "$vm/state")"
  # The window looks all the time, and that changes nothing.
  (while [ -e pid ]; do look window.sock 60 >/dev/null; sleep 1; done) & eyes=$!
  since=$(date +%s%N); until_ok 20 is asleep; check "sleeps when nothing happens, though the window looks" 0 $? "after $(ms) ms"
  check "the window's requests wait" "" "$(look window.sock 1)"; check "and wake nobody" asleep "$(cat "$vm/state")"
  echo 7200 >slept # The Mac sleeps too, for two hours.
  since=$(date +%s%N); docker version >/dev/null; r=$?; t=$(ms); check "wakes for a client" "0 awake" "$r $(cat "$vm/state")" "$t ms, of which the stand-in waits 100"
  check "within half a second" yes "$([ $((t - 100)) -lt 500 ] && echo yes || echo "$t ms")"
  now=$(docker run --rm "$IMG" date +%s); check "the clock is right" yes "$([ $((now - $(date +%s) - 7200)) -ge -2 ] && [ $((now - $(date +%s) - 7200)) -le 2 ] && echo yes || echo "$now")"
  check "the window sees the engine again" "[]" "$(look window.sock 5)"
  until_ok 20 is asleep; check "sleeps again" 0 $?
  stop; check "stops from its sleep" "0 0" "$? $(grep -c 'did not stop by itself' log)"; rm pid; kill $eyes
}

part_awake() {
  home awake $((203 + $$ % 1000 * 10)); start --sleep 5; docker pull -q "$IMG" >/dev/null; until_ok 20 is asleep
  # Several at once, while it wakes up
  check "ten clients wake it at once" "10" "$(for _ in $(seq 10); do docker version -f '{{.Server.Os}}' & done | grep -c linux)"
  docker run -d --name web -p 18080:80 "$IMG" sh -c 'while :; do echo page | nc -l -p 80; done' >/dev/null
  sleep 14; check "stays awake while a container runs" awake "$(cat "$vm/state")"
  check "published port after waking" page "$(nc -w 3 127.0.0.1 18080 </dev/null)"
  echo 10800 >slept; sleep 6; now=$(docker exec web date +%s); check "the clock after the Mac slept while it was awake" yes "$([ $((now - $(date +%s) - 10800)) -ge -2 ] && [ $((now - $(date +%s) - 10800)) -le 2 ] && echo yes || echo "$now")"
  docker rm -f web >/dev/null; docker events >/dev/null & e=$!; sleep 12; check "stays awake for a connection that is open" awake "$(cat "$vm/state")"; kill $e
  until_ok 20 is asleep; check "sleeps once it is closed" 0 $?; stop
}

part_memory() {
  home memory $((201 + $$ % 1000 * 10)); start --sleep off
  qemu=$(pgrep -f "qemu-system-aarch64.*$HOME/"); resident() { echo $(($(awk '/VmRSS/ {print $2}' "/proc/$qemu/status") / 1024)); }
  docker pull -q "$IMG" >/dev/null; docker run --rm --shm-size 1g "$IMG" dd if=/dev/zero of=/dev/shm/x bs=1M count=500 2>/dev/null; high=$(resident)
  given() { [ "$(resident)" -lt $((high - 350)) ]; }
  until_ok 50 given; check "memory comes back" 0 $? "$high MB, then $(resident) MB"
  check "a large program right after that" ok "$(docker run --rm --shm-size 1g "$IMG" sh -c 'dd if=/dev/zero of=/dev/shm/x bs=1M count=600 2>/dev/null && echo ok')"
  check "never sleeps with --sleep off" awake "$(cat "$vm/state")"
  stop; check "stops" "0 0" "$? $(grep -c 'did not stop by itself' log)"
}

part_rest() {
  home rest $((202 + $$ % 1000 * 10)); mkdir -p .capillary
  refuse() { timeout 5 "$BIN" --dashboard off "$@" 2>&1 | head -1; }
  check "refuses more memory than there is" "capillary: --memory must be between 1g and 16g, which is what this Mac has" "$(refuse --memory 99g)"
  check "refuses what it does not know" "1" "$(refuse --memroy 2g | grep -c 'usage: capillary')"
  echo "--cpus 99" >.capillary/options; check "reads the file with options" "1" "$(refuse | grep -c -- '--cpus must be between')"
  printf '# mine\n--sleep 5\n--disk 9g\n' >.capillary/options
  export FAKE_INSOMNIA=1; start; check "the file and the disk's size" "0 9663676416" "$? $(stat -c %s "$vm/disk.img")"
  check "a second one" "capillary: already running. Open its window with: capillary-dashboard" "$(refuse)"
  until_ok 30 grep -q 'cannot sleep: not today' log; check "goes on if macOS does not let it sleep" "0 awake" "$? $(cat "$vm/state")"
  docker version >/dev/null; check "and still answers" 0 $?
  stop; check "a smaller disk is refused" "1" "$(refuse --disk 8g | grep -c 'has 9g already')"
  # The app's window starts it like this, and it ends together with the window.
  unset FAKE_INSOMNIA; echo "--sleep 5" >.capillary/options
  sh -c '"$1" --app & echo $! >pid; until [ -e closed ]; do sleep 0.2; done' sh "$BIN" & w=$!; until_ok 20 test -s pid; pid=$(cat pid); until_ok 30 is asleep; check "the app's engine sleeps" 0 $?
  touch closed; wait $w; until_ok 20 gone; check "and ends with its window" "0 capillary: ready capillary: stopping" "$? $(xargs <"$vm/capillary.log")"
}

parts=${*:-sleep awake memory rest}
for part in $parts; do mkdir -p "$d/$part"; ("part_$part"; echo "done") >"$d/$part/out" 2>&1 & done; wait
for part in $parts; do echo "== $part"; cat "$d/$part/out"; grep -h "^FAKE" "$d/$part/log" | sed 's/^/FAIL  /' | tee -a "$d/$part/out"
  grep -q "^done" "$d/$part/out" || echo "FAIL  the part $part did not finish" | tee -a "$d/$part/out"
  ! grep -q "^FAIL" "$d/$part/out" || { cat "$d/$part/log"; tail -5 "$d/$part/.capillary/vm/console.log"; }; done
pass=$(cat "$d"/*/out | grep -c '^ok ') fail=$(cat "$d"/*/out | grep -c '^FAIL ')
echo "$pass passed, $fail failed"; [ "$fail" == 0 ]
