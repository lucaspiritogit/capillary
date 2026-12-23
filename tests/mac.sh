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
until_ok() { for _ in $(seq 100); do "$@" >/dev/null 2>&1 && return; sleep 0.1; done; return 1; }
start() { "$BIN" --dashboard off 2>>"$d/log" & pid=$!; disown; until_ok t version; }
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
  . tests/compose.sh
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
