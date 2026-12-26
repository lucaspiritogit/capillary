#!/bin/bash
# End-to-end checks for macOS with the real Docker CLI. Needs no root. Build first: vm/package.sh app
# Starts its own VM with a home folder of its own, so a Capillary that is in use is not touched.
cd "$(dirname "$0")/.." || exit 1
BIN=${BIN:-vm/out/Capillary.app/Contents/MacOS/capillary}
IMG=${IMG:-mirror.gcr.io/library/python:3.12-alpine}
[ -x "$BIN" ] || { echo "$BIN is missing: run vm/package.sh app"; exit 1; }
d=$(mktemp -d "$HOME/.capmac.XXXXXX") || exit 1 # In /Users, which the VM shares. Short, because socket paths are limited.
unset DOCKER_CONTEXT
# The default context may lead to an engine that is in use. With this, a command that forgets --context fails.
export HOME=$d DOCKER_CONFIG=$d/.docker DOCKER_HOST=unix:///dev/null
PORT=$((20000 + $$ % 20000)); LOW=$((600 + $$ % 300))
pid=
# macOS has no timeout command, and the Docker CLI ignores SIGALRM. A timeout is printed so that the check fails.
limit() { perl -e '$t = shift; $p = fork; exec @ARGV or exit 127 if !$p; $SIG{ALRM} = sub { kill 9, $p; print "timed out\n"; exit 124 };
  alarm $t; waitpid $p, 0; exit($? & 127 ? 1 : $? >> 8)' "$@"; }
t() { limit 30 docker --context capillary "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then echo "ok    $1"; else printf 'FAIL  %s\n  wanted: %s\n  got:    %s\n' "$1" "$2" "$3"; fi | tee -a "$d/results"; }
run() { t run --rm "$@"; }
until_ok() { for _ in $(seq ${tries:-100}); do "$@" >/dev/null 2>&1 && return; sleep 0.1; done; return 1; }
start() { "$BIN" --dashboard off "$@" 2>>"$d/log" & pid=$!; disown; until_ok t version; }
stop() { kill "$pid"; for _ in $(seq 250); do kill -0 "$pid" 2>/dev/null || { pid=; return; }; sleep 0.1; done; }
listens() { nc -z 127.0.0.1 "$1" 2>/dev/null; }
ended() { ! kill -0 "$1" 2>/dev/null; }
closed() { ! listens "$1"; }
trap '[ -z "$pid" ] || stop; rm -rf "${d:?}"' EXIT
trap 'exit 1' INT TERM

# A server that acts on the first line it gets.
cat >"$d/server.py" <<'P'
import socketserver, time
class H(socketserver.StreamRequestHandler):
    def handle(s):
        what = s.rfile.readline().split()[0].decode()
        if what == "GET":
            while s.rfile.readline().strip(): pass
            s.wfile.write(b"HTTP/1.0 200 OK\r\n\r\npage")
        if what == "count": n = len(s.rfile.read()); time.sleep(1); s.wfile.write(b"%d" % n)
        if what == "half": s.wfile.write(b"first"); s.request.shutdown(1); print("half", len(s.rfile.read()), flush=True)
        if what == "quiet": time.sleep(8); s.wfile.write(b"still here")
        if what == "big": s.wfile.write(bytes(50000000))
        if what == "hold": s.rfile.read(); print("client left", flush=True)
class S(socketserver.ThreadingTCPServer): allow_reuse_address = True; request_queue_size = 128; daemon_threads = True
S(("", 80), H).serve_forever()
P
# Sends a line and then maybe more, and prints how much came back before the server closed the connection.
cat >"$d/client.py" <<'P'
import socket, sys
mode, port = sys.argv[1], int(sys.argv[2])
c = socket.create_connection(("127.0.0.1", port)); c.settimeout(20)
def rest():
    out = b""
    while (b := c.recv(65536)): out += b
    return out
c.sendall(mode.encode() + b"\n")
if mode == "count": c.sendall(bytes(3000000)); c.shutdown(1)
if mode == "hold": sys.exit()
out = rest()
if mode == "half": c.sendall(bytes(3000000))
print(len(out) if len(out) > 99 else out.decode())
P
client() { limit 30 python3 "$d/client.py" "$@"; }

start; check "starts" 0 $?
limit 200 docker --context capillary pull -q "$IMG" >/dev/null; check "pull" 0 $?
refused() { limit 5 "$BIN" "$@" 2>&1 | head -1; }
check "sizes refused" "--memory --cpus --disk --sleep --sync" "$({ refused --memory 9999g; refused --cpus 0; refused --disk 1g; refused --sleep 1; refused --sync fast; } | sed -n 's/^capillary: \(--[a-z]*\) [mn].*/\1/p' | xargs)"
check "private files" "700 600" "$(/usr/bin/stat -f %Lp "$HOME/.capillary" "$HOME/.capillary/capillary.sock" | xargs)"
check "no port for the dashboard" "" "$(/usr/sbin/lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN)"
check "context is not selected" "default" "$(docker context show)"
o=$(limit 5 "$BIN" --dashboard 8000 2>&1); check "dashboard port refused" "1 1" "$? $(echo "$o" | grep -c '^capillary: usage')"
o=$(limit 5 "$BIN" --dashboard off 2>&1); check "second start refused" "1 1" "$? $(echo "$o" | grep -c '^capillary: already running')"
t run -d --name web -p $PORT:80 -p $LOW:80 "$IMG" python3 -c "$(cat "$d/server.py")" >/dev/null
until_ok listens $PORT; check "port opens" 0 $?
until_ok curl -s -m 5 "http://127.0.0.1:$PORT/"

check "stdout"              "hi"         "$(run "$IMG" echo hi)" &
check "stderr"              "oops"       "$(run "$IMG" sh -c 'echo oops >&2' 2>&1 >/dev/null)" &
check "no signal is ignored" "0000000000000000" "$(run "$IMG" awk '/^SigIgn/ {print $2}' /proc/self/status)" &
check "exit code"           "7"          "$(run "$IMG" sh -c 'exit 7'; echo $?)" &
check "stdin"               "piped"      "$(echo piped | run -i "$IMG" cat)" &
check "large stdin"         "30000000"   "$(head -c 30000000 /dev/zero | run -i "$IMG" wc -c)" &
check "large stdout"        "30000000"   "$(run "$IMG" head -c 30000000 /dev/zero | wc -c | xargs)" &
check "quiet for 7 seconds" "late"       "$(run "$IMG" sh -c 'sleep 7; echo late')" &
check "bind mount"          "from-host"  "$(echo from-host >"$d/f"; run -v "$d:/m" "$IMG" cat /m/f)" &
check "exec stdin"          "zz"         "$(echo zz | t exec -i web cat)" &
check "page"                "page"       "$(curl -s -m 5 "http://127.0.0.1:$PORT/")" &
check "port below 1024"     "page"       "$(curl -s -m 5 "http://127.0.0.1:$LOW/")" &
check "server closes"       "50000000"   "$(client big $PORT)" &
check "client half-closes"  "3000000"    "$(client count $PORT)" &
check "server half-closes"  "first half 3000000" "$(echo $(client half $PORT; sleep 1; t logs web 2>/dev/null | grep half))" &
check "quiet connection"    "still here" "$(client quiet $PORT)" &
check "client leaves"       "client left" "$(client hold $PORT; sleep 1; t logs web 2>/dev/null | grep left)" &
check "200 without keep-alive" "200"     "$(limit 60 ab -q -n 200 -c 20 "http://127.0.0.1:$PORT/" 2>/dev/null | awk '/^Complete requests/ {print $3}')" &
wait
check "20 at once"          "210"        "$(for i in $(seq 20); do run "$IMG" echo $i & done | awk '{s+=$1} END {print s}')"
ip=$(ipconfig getifaddr en0 || ipconfig getifaddr en1)
[ -z "$ip" ] || check "not on the network" "" "$(for p in $PORT $LOW; do curl -s -m 2 "http://$ip:$p/"; done)"

# UDP, ranges, and an address that lets other computers in
cat >"$d/udp.py" <<'P'
import socket, socketserver, threading
class U(socketserver.BaseRequestHandler):
    def handle(s): s.request[1].sendto(s.request[0], s.client_address)
class T(socketserver.BaseRequestHandler):
    def handle(s): s.request.sendall(b"open")
class S(socketserver.UDPServer): max_packet_size = 65535
threading.Thread(target=S(("", 53), U).serve_forever).start()
socketserver.ThreadingTCPServer(("", 80), T).serve_forever()
P
# Prints how many of 20 datagrams of a size came back whole.
cat >"$d/echo.py" <<'P'
import os, socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(2); n = 0
for what in socket.SO_SNDBUF, socket.SO_RCVBUF: s.setsockopt(socket.SOL_SOCKET, what, 100000)
for _ in range(20):
    d = os.urandom(int(sys.argv[3])); s.sendto(d, (sys.argv[1], int(sys.argv[2])))
    try: n += s.recv(65535) == d
    except OSError: pass
print(n)
P
echo_udp() { limit 50 python3 "$d/echo.py" "$@"; }
U=$((PORT + 3)); LAN=$((PORT + 4)); R=$((PORT + 5))
t run -d --name udp -p $U:53/udp -p $((LOW + 1)):53/udp -p 0.0.0.0:$LAN:80 -p $LAN:53/udp -p $R-$((R + 2)):$R-$((R + 2)) -p $R-$((R + 4)):80 "$IMG" python3 -c "$(cat "$d/udp.py")" >/dev/null
until_ok listens $LAN; sleep 1
check "UDP"                 "20"         "$(echo_udp 127.0.0.1 $U 100)"
check "UDP port below 1024" "20"         "$(echo_udp 127.0.0.1 $((LOW + 1)) 100)"
check "large datagrams"     "20"         "$(echo_udp 127.0.0.1 $U 9000)"
check "range of ports"      "open"       "$(listens $R && listens $((R + 1)) && listens $((R + 2)) && echo open)"
check "first free of a range" "127.0.0.1:$((R + 3)) open" "$(t port udp 80 | grep -v 0.0.0.0) $(nc -w 2 127.0.0.1 $((R + 3)) </dev/null)"
check "IPv6 address refused" "1"         "$(run -p '[::1]:80:80' "$IMG" true 2>&1 | grep -c 'only publish ports on IPv4')"
[ -z "$ip" ] || check "0.0.0.0 is on the network, the rest is not" "open 0" "$(nc -w 2 "$ip" $LAN </dev/null) $(echo_udp "$ip" $U 100)"
t rm -f udp >/dev/null; until_ok closed $LAN; check "they close" 0 "$(closed $LAN; echo $?)"

# Images for Intel processors, and archives
o=$(limit 200 docker --context capillary run --rm --platform linux/amd64 "$IMG" sh -c 'uname -m; python3 -c "import ssl; print(6 * 7)"' 2>&1)
if [ -e /Library/Apple/usr/libexec/oah/libRosettaRuntime ]; then check "Intel image with Rosetta" "x86_64 42" "$(echo "$o" | tail -2 | xargs)"
else check "Intel image without Rosetta" "1" "$(echo "$o" | grep -c 'softwareupdate --install-rosetta')"; fi
check "own image stays" "aarch64" "$(run "$IMG" uname -m)"
t save -o "$d/image.tar" "$IMG"; check "save and load" "Loaded image: $IMG" "$(t load -q -i "$d/image.tar" | sort -u)"; rm -f "$d/image.tar"

# Networks
t network create apart >/dev/null; t network create --internal inside >/dev/null
t run -d --name one --network apart --network inside --network-alias uno -p $((PORT + 2)):80 "$IMG" python3 -m http.server 80 >/dev/null
check "names on a network"  "yes"        "$(run --network apart "$IMG" sh -c 'getent hosts one uno mirror.gcr.io >/dev/null && echo yes')"
check "internal network"    "one no"     "$(run --network inside "$IMG" sh -c 'getent hosts one >/dev/null && echo one $(getent hosts mirror.gcr.io || echo no)')"
until_ok curl -sf -m 5 "http://127.0.0.1:$((PORT + 2))/"; check "port on a network" 0 $?
t rm -f one >/dev/null; check "network prune" "apart inside" "$(t network prune -f | sed 1d | sort | xargs)"

# Compose, with the plugin that is on this Mac
if plugin=$(command -v docker-compose); then
  mkdir "$DOCKER_CONFIG/cli-plugins"; ln -s "$plugin" "$DOCKER_CONFIG/cli-plugins/docker-compose"
  dk() { t "$@"; }; dc() { limit 300 docker --context capillary compose "$@"; }; WEB=$((PORT + 10))
  . tests/compose.sh; compose_stack; compose_options; rm -rf "${s:?}"
else echo "skipped: docker-compose is not installed"; fi

# Folders that the VM does not have
mkdir "$d/new"; run -v "$d/new:/m" "$IMG" touch /m/out; check "bind mount is written to" "out" "$(ls "$d/new")"
other=$(mktemp -d /private/tmp/capmac.XXXXXX); echo from-host >"$other/f"
for p in "$other" "$other/none" /tmp /Volumes /opt/capmac /etc /var/lib/x; do
  o=$(run -v "$p:/m" "$IMG" echo ran 2>&1); check "refuses -v $p" "failed, named" "$([ $? = 0 ] || printf 'failed, '; [[ $o == *"$p"* && $o != ran* ]] && echo named)"
done
rm -r "$other"

# A port that another program has
python3 -m http.server $((PORT + 1)) >/dev/null 2>&1 & other=$!; disown
until_ok listens $((PORT + 1))
t run -d --name taken -p $((PORT + 1)):80 "$IMG" sleep 60 >/dev/null; sleep 0.5
check "taken port is reported" "2" "$(cat "$d/log" "$HOME/.capillary/vm/problems" | grep -c "Port $((PORT + 1)) of taken is not open: another program")"
kill $other
t rm -f taken >/dev/null; sleep 0.5; check "report is taken back" "" "$(cat "$HOME/.capillary/vm/problems")"

t stop -t 1 web >/dev/null; until_ok closed $PORT; check "port closes" "0" "$(listens $LOW; echo $((1 - $?)))"
t start web >/dev/null; until_ok listens $PORT; check "port opens again" 0 $?
t run -d --name tidy "$IMG" sh -c 'trap "echo bye; exit 3" TERM; while :; do sleep 0.1; done' >/dev/null
t run -d --name again --restart always "$IMG" sleep 1000 >/dev/null
t run -d --name beside --restart always --network container:again "$IMG" sleep 1000 >/dev/null
stop; check "stops" "" "$pid"
check "port is closed after a stop" 0 "$(closed $PORT; echo $?)"
start; check "starts again" 0 $?
up_again() { [ "$(t ps --format '{{.Names}} {{.State}}' | sort | xargs)" == "again running${1:+ $1 running}" ]; }
until_ok up_again beside; check "restart policy after a stop" 0 $?
t rm -f again beside >/dev/null
check "containers are kept" "tidy Exited (3) web Exited" "$(t ps -a --format '{{.Names}} {{.Status}}' | sort | sed 's/ [0-9a-zA-Z ]* ago//; s/^\(web Exited\).*/\1/' | xargs)"
check "containers could finish" "bye" "$(t logs tidy)"
t start web >/dev/null; until_ok curl -s -m 5 "http://127.0.0.1:$PORT/"; check "page after a restart" "page" "$(curl -s -m 5 "http://127.0.0.1:$PORT/")"

# Syncs in the guest, which the Mac keeps in order. They need the kernel with the patches from vm/kernel
order() { /usr/sbin/lsof -t "$HOME/.capillary/vm/order.sock"; }
save() { t exec web python3 -c 'import os; f = open("/saved", "a"); f.write("one\n"); f.flush(); os.fsync(f.fileno()); print("saved")'; }
check "a sync" saved "$(save)"
kill -STOP "$(order)"; save >"$d/saved" & e=$!; sleep 3; o=$(cat "$d/saved"); kill -CONT "$(order)"; wait $e
check "a sync waits until the Mac has done it" "nothing, then saved" "${o:-nothing}, then $(cat "$d/saved")"
kill -9 "$(order)"; until_ok ended "$pid"; check "no VM without syncs" "0 1" "$? $(grep -c "process for the disk's syncs has ended" "$d/log")"; pid=; sleep 1
start; t start web >/dev/null; check "what was synced is still there" 2 "$(t exec web grep -c one /saved)"

# The VM ends without a warning, right after a pull and a new container
crash() { kill -9 "$pid"; until_ok ended "$pid"; pid=; sleep 1; } # macOS lets go of the files a little later.
t rm -f web tidy >/dev/null; t rmi "$IMG" >/dev/null; check "image is removed" "" "$(t images -q "$IMG")"
limit 200 docker --context capillary pull -q "$IMG" >/dev/null
t run -d --name again --restart unless-stopped "$IMG" sleep 1000 >/dev/null
t run -d --name fresh "$IMG" sleep 1000 >/dev/null; sleep 4
t network create late >/dev/null; sleep 4
run -v kept:/v "$IMG" sh -c "echo whole >/v/f"; t create --name sudden --network late "$IMG" true >/dev/null
crash; start; check "starts after a crash" 0 $?
until_ok up_again; check "restart policy after a crash" 0 $?
check "container is kept after a crash" "fresh Exited (137) seconds ago" "$(t ps -a -f name=fresh --format '{{.Names}} {{.Status}}' | sed 's/) [0-9]* second[s]* /) seconds /')"
check "container is kept if it was made just before" "sudden late" "$(t ps -a -f name=sudden --format '{{.Names}} {{.Networks}}')"
check "volume is whole after a crash" "whole" "$(run -v kept:/v "$IMG" cat /v/f)"
check "image is whole after a crash" "42" "$(run "$IMG" python3 -c 'import json, ssl, sqlite3; print(42)')"

# Memory goes back to macOS, and the VM sleeps when nobody uses it
vm=$HOME/.capillary/vm; is() { [ "$(cat "$vm/state")" == "$1" ]; }
vms() { pgrep -f com.apple.Virtualization.VirtualMachine | sort; }
used() { echo $(($(ps -o rss= -p "$mine") / 1024)); } # The memory of this VM's process, in MB
ping() { curl -s -m 5 -w ' %{time_total}' --unix-socket "$HOME/.capillary/$1.sock" http://x/_ping; }
near() { [ $(($1 - $(date +%s))) -ge -2 ] && [ $(($1 - $(date +%s))) -le 2 ] && echo right || echo "wrong: $1"; }
t rm -f again fresh sudden >/dev/null; stop; vms >"$d/others"
start --memory 2g --cpus 2 --disk 70g --sleep 6; check "starts with sizes" 0 $?
mine=$(vms | comm -13 "$d/others" - | head -1)
check "sizes" "2 70" "$(run "$IMG" nproc) $(($(/usr/bin/stat -f %z "$vm/disk.img") >> 30))"
eat() { limit 90 docker --context capillary run --rm "$IMG" python3 -c "b = b'x' * ($1 << 20); import time; time.sleep($2); print('fits')"; }
eat 700 6 >"$d/eaten" & e=$!; high=0
while kill -0 $e 2>/dev/null; do now=$(used); [ "$now" -le $high ] || high=$now; sleep 0.5; done
check "a program with 700 MB" fits "$(cat "$d/eaten")"
tries=300; until_ok is asleep; check "sleeps when nothing happens" 0 $?
low=$(used); check "memory does not grow when nothing runs: $high MB, then $low MB" yes "$([ $((low - high)) -le 100 ] && echo yes)"
check "the window does not wake it" "asleep" "$(curl -s -m 2 --unix-socket "$HOME/.capillary/window.sock" http://x/_ping; cat "$vm/state")"
sleep 5; o=$(ping capillary); check "wakes within 0.5 s:${o#OK}" "OK yes" "${o% *} $(awk -v t="${o#* }" 'BEGIN { print (t < 0.5) ? "yes" : "no" }')"
check "clock after waking" right "$(near "$(run "$IMG" date +%s)")"
check "the window gets an answer again" OK "$(o=$(ping window); echo "${o% *}")"
until_ok is asleep; check "sleeps again" 0 $?
check "a large program right after waking" fits "$(eat 1300 0)"
until_ok is asleep; t run -d --name web -p $PORT:80 "$IMG" python3 -c "$(cat "$d/server.py")" >/dev/null
until_ok curl -s -m 5 "http://127.0.0.1:$PORT/"; check "published port after waking" page "$(curl -s -m 5 "http://127.0.0.1:$PORT/")"
check "a sync after waking" saved "$(save)"
sleep 20; check "awake while a container runs" "awake page" "$(cat "$vm/state") $(curl -s -m 5 "http://127.0.0.1:$PORT/")"
t rm -f web >/dev/null; docker --context capillary events >/dev/null 2>&1 & follower=$!; disown
sleep 20; check "awake while somebody follows events" awake "$(cat "$vm/state")"; kill $follower
until_ok is asleep; check "sleeps after that" 0 $?
stop; check "stops from its sleep" " 0" "$pid $(tail -3 "$d/log" | grep -c 'did not stop by itself')"
check "disk does not shrink" 1 "$(refused --dashboard off --disk 65g | grep -c 'has 70g already')"
# The Mac's own sleep. This turns the screen off and needs somebody to wake the Mac, so it only runs with NAP=1
if [ -n "$NAP" ]; then
  start --sleep off; t run -d --name web -p $PORT:80 "$IMG" python3 -c "$(cat "$d/server.py")" >/dev/null; until_ok listens $PORT
  echo "The Mac sleeps now. Wake it after a minute or more."; before=$(date +%s); pmset sleepnow >/dev/null; sleep 20
  echo "It slept for about $(($(date +%s) - before - 20)) s."
  check "clock after the Mac slept" right "$(near "$(t exec web date +%s)")"
  check "published port after the Mac slept" page "$(curl -s -m 5 "http://127.0.0.1:$PORT/")"
  t rm -f web >/dev/null; stop
fi
tries=; start --sync full; check "starts with its usual sizes" 0 $?
check "full syncs need no second disk" "vda" "$(run "$IMG" ls /sys/block | grep -v 'loop\|ram' | xargs)"

# The window's engine waits for the VM before it. If the window goes in the meantime, or later, the engine goes too
app() { sh -c '"$1" --app >/dev/null 2>&1 & echo $!; sleep '"$1" sh "$BIN"; }
late=$(app 0.5); ended "$late"; check "the next engine waits" 1 $?
stop; until_ok ended "$late"; check "it ends if its window has gone" 0 $?
ended "$late" || kill "$late"
now=$(app 0.3); until_ok ended "$now"; check "it ends if its window goes while it starts" 0 $?
ended "$now" || kill "$now"
now=$(app 4); until_ok ended "$now"; check "it ends with its window" "0 capillary: ready capillary: stopping" "$? $(xargs <"$HOME/.capillary/vm/capillary.log")"
ended "$now" || kill "$now"

pass=$(grep -c '^ok ' "$d/results"); fail=$(grep -c '^FAIL ' "$d/results")
echo "$pass passed, $fail failed"; [ "$fail" == 0 ]
