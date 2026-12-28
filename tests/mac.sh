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
        if what == "part": s.wfile.write(bytes(10000000))
        if what == "hold": s.rfile.read(); print("client left", flush=True)
        if what == "same":
            while (b := s.request.recv(1 << 20)): s.request.sendall(b)
class S(socketserver.ThreadingTCPServer): allow_reuse_address = True; request_queue_size = 128; daemon_threads = True
S(("", 80), H).serve_forever()
P
# Sends a line and then maybe more, and prints how much came back before the server closed the connection.
cat >"$d/client.py" <<'P'
import socket, sys, time
mode, port = sys.argv[1], int(sys.argv[2])
c = socket.create_connection(("127.0.0.1", port)); c.settimeout(20)
def rest():
    out = bytearray()
    while (b := c.recv(1 << 20)): out += b
    return bytes(out)
c.sendall({"stuck": b"big\n"}.get(mode, mode.encode() + b"\n"))
if mode == "count": c.sendall(bytes(3000000)); c.shutdown(1)
if mode == "stuck": time.sleep(20); sys.exit()
if mode == "same": # A lot both ways at the same time
    import os, threading
    b = os.urandom(10000000)
    def give():
        for _ in range(20): c.sendall(b)
        c.shutdown(1)
    threading.Thread(target=give).start(); print(rest() == b * 20); sys.exit()
if mode == "crowd": # 100 that read nothing, and 100 that take breaks. Prints how many of those got everything.
    import threading
    cs = [socket.create_connection(("127.0.0.1", port)) for _ in range(200)]; got = [0] * 100
    def slow(i):
        cs[i].settimeout(20)
        while (b := cs[i].recv(1 << 20)): got[i] += len(b); time.sleep(0.05)
    for s in cs: s.sendall(b"part\n")
    ts = [threading.Thread(target=slow, args=(i,)) for i in range(100)]
    for x in ts: x.start()
    for x in ts: x.join()
    print(got.count(10000000)); sys.exit()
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
check "a command" "a  b 7" "$(limit 20 "$BIN" run --rm "$IMG" sh -c 'echo "a  b"; exit 7') $?"
check "a command without the Docker CLI" "1 127" "$(o=$(grep -v '^PATH=' cli.sh | PATH=/usr/bin:/bin sh -s ps 2>&1); c=$?; echo "$(echo "$o" | grep -c 'need the Docker CLI') $c")"
t run -d --name web -p $PORT:80 -p $LOW:80 "$IMG" python3 -c "$(cat "$d/server.py")" >/dev/null
until_ok listens $PORT; check "port opens" 0 $?
until_ok curl -s -m 5 "http://127.0.0.1:$PORT/"

check "stdout"              "hi"         "$(run "$IMG" echo hi)" &
check "stderr"              "oops"       "$(run "$IMG" sh -c 'echo oops >&2' 2>&1 >/dev/null)" &
check "no signal is ignored" "0000000000000000" "$(run "$IMG" awk '/^SigIgn/ {print $2}' /proc/self/status)" &
check "exit code"           "7"          "$(run "$IMG" sh -c 'exit 7'; echo $?)" &
check "stdin"               "piped"      "$(echo piped | run -i "$IMG" cat)" &
check "large stdin"         "30000000"   "$(head -c 30000000 /dev/zero | run -i "$IMG" wc -c)" &
check "large stdout, 8 times" "240000000" "$(for _ in 1 2 3 4 5 6 7 8; do run "$IMG" head -c 30000000 /dev/zero & done | wc -c | xargs)" &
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
check "200 MB there and back"  "True"    "$(client same $PORT)"
client stuck $PORT & stuck=$!
check "5000 while one client does not read" "5000 page" "$(limit 25 ab -q -r -n 5000 -c 50 "http://127.0.0.1:$PORT/" 2>/dev/null | awk '/^Complete requests/ {n = $3} /^Failed requests/ {n -= $3} END {print n}') $(curl -s -m 5 "http://127.0.0.1:$PORT/")"
wait $stuck
client crowd $PORT >"$d/crowd" 2>/dev/null & crowd=$!; sleep 1
check "docker and a page next to 200 slow clients" "1 page" "$(t ps -q | wc -l | xargs) $(curl -s -m 5 "http://127.0.0.1:$PORT/")"
wait $crowd; check "those that read get everything" "100" "$(cat "$d/crowd")"
# More connections than there are port numbers, so each number is used again soon.
check "80000 connections" "80000 0" "$(limit 60 ab -q -r -n 80000 -c 50 "http://127.0.0.1:$PORT/" 2>/dev/null | awk '/^(Complete|Failed) requests/ {print $3}' | xargs)"
run --privileged "$IMG" python3 -c 'import time; time.clock_settime(0, time.time() - 10)' # The Mac sets this right within a minute. See below.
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

check "the address of the Mac's own card is refused" "1" "$(t network create --subnet 240.0.0.0/8 no 2>&1 | grep -c 'Capillary itself needs')"

# Compose, with the plugin that is on this Mac
if plugin=$(command -v docker-compose); then
  mkdir "$DOCKER_CONFIG/cli-plugins"; ln -s "$plugin" "$DOCKER_CONFIG/cli-plugins/docker-compose"
  dk() { t "$@"; }; dc() { limit 300 docker --context capillary compose "$@"; }; WEB=$((PORT + 10))
  . tests/compose.sh; compose_stack; compose_options; rm -rf "${s:?}"
else echo "skipped: docker-compose is not installed"; fi

# What containers and tools expect of a Mac: its name, the engine's socket under the path on the Mac, and terminals
check "the engine's socket"  "OK OK" "$(for p in "$HOME/.capillary/capillary.sock" /var/run/docker.sock; do run -v "$p:/s" "$IMG" python3 -c 'import socket; s = socket.socket(socket.AF_UNIX); s.connect("/s"); s.sendall(b"GET /_ping HTTP/1.0\r\n\r\n"); print(s.recv(999).decode()[-2:])'; done | xargs)"
echo from-mac >"$d/new.txt"; python3 -m http.server -d "$d" $((PORT + 6)) >/dev/null 2>&1 & other=$!; disown; until_ok listens $((PORT + 6)); t network create own >/dev/null
check "names for the Mac"    "from-mac from-mac from-mac from-mac" "$(for n in bridge own; do run --network $n "$IMG" sh -c "for h in host gateway; do wget -qO- -T 5 http://\$h.docker.internal:$((PORT + 6))/new.txt; done"; done | xargs)"
check "the user's own wins"  "1.2.3.4" "$(run --network own --add-host host.docker.internal:1.2.3.4 "$IMG" getent hosts host.docker.internal | cut -d' ' -f1)"
kill $other; t network rm own >/dev/null
echo 'stty rows 33 cols 99; (sleep 1; stty rows 40 cols 120 </dev/tty) & docker --context capillary exec -it web sh -c "stty size; sleep 2; stty size"' >"$d/size"
check "terminal size of exec" "33 99 40 120" "$(limit 20 script -q /dev/null sh "$d/size" </dev/null | tr -d '\r\b' | sed 's/^^D//' | xargs)"
check "--ipc host, more maps and a tunnel" "ok 1048576 10 200" "$(run --ipc host "$IMG" sh -c 'echo ok >/dev/shm/capmac && cat /dev/shm/capmac && rm /dev/shm/capmac; cat /proc/sys/vm/max_map_count' | xargs) $(run --device /dev/net/tun --cap-add NET_ADMIN "$IMG" python3 -c 'import fcntl, os, struct; f = os.open("/dev/net/tun", 2); fcntl.ioctl(f, 0x400454ca, struct.pack("16sH22x", b"tun0", 0x1001)); s = os.fstat(f).st_rdev; print(os.major(s), os.minor(s))')"

# Folders that the VM does not have
mkdir "$d/new"; run -v "$d/new:/m" "$IMG" touch /m/out; check "bind mount is written to" "out" "$(ls "$d/new")"
other=$(mktemp -d /private/tmp/capmac.XXXXXX); echo from-host >"$other/f"
tmp=$(mktemp -d); echo from-tmp >"$tmp/f"; ln -s "$tmp" "$other/link"; ln -s /etc "$other/bad"; ln -s /var/lib/capillary/volumes "$other/worse"
check "folders for temporary files" "from-host from-host from-tmp from-tmp from-tmp new" "$(echo $(for p in "$other" "${other#/private}" "$tmp" "/private$tmp" "$other/link"; do run --mount "type=bind,src=$p,dst=/m" "$IMG" cat /m/f; done; run -v "${other#/private}/a/b:/m" "$IMG" touch /m/new; ls "$other/a/b"))"
t volume create -o type=none -o o=bind -o device="$tmp" there >/dev/null; check "a volume for a folder" "from-tmp" "$(run -v there:/m "$IMG" cat /m/f)"; t volume rm there >/dev/null
for p in "$other/bad" "$other/worse" "$other/worse/x" /private /private/etc /private/var/db /var/tmp / /run /Volumes /opt/capmac /etc /var/lib/x; do
  o=$(run -v "$p:/m" "$IMG" echo ran 2>&1); check "refuses -v $p" "failed, named" "$([ $? = 0 ] || printf 'failed, '; [[ $o == *"$p"* && $o != ran* ]] && echo named)"
done
mkdir "$other/swap"; t create --name swap -v "$other/swap:/m" "$IMG" ls /m >/dev/null; rmdir "$other/swap"; ln -s /var/lib/capillary/layers "$other/swap"; sleep 3 # The VM remembers the folder for a moment.
check "refuses a folder that became a link" 1 "$(t start -a swap 2>&1 | grep -c 'not a folder of the Mac any more')"; t rm swap >/dev/null
rm -r "$other" "$tmp"

# Capillary's own builder mounts folders that are the VM's
mkdir "$d/build"; echo context >"$d/build/f"
cat >"$d/build/Dockerfile" <<D
FROM $IMG AS one
RUN echo stage >/s
FROM $IMG
RUN --mount=type=bind,source=f,target=/f --mount=type=bind,target=/all,rw --mount=type=bind,from=one,source=s,target=/s cat /f /all/f /s >/out
RUN --mount=type=cache,target=/c echo cache >/c/x && cat /c/x >>/out
RUN <<X
#!/usr/bin/env python3
open("/out", "a").write("script")
X
D
limit 100 "$BIN" build -t capmac-build "$d/build" >"$d/built" 2>&1 || tail -3 "$d/built"
check "mounts of a build" "context context stage cache script" "$(run capmac-build cat /out | xargs)"; t rmi capmac-build >/dev/null

# A port that another program has
python3 -m http.server $((PORT + 1)) >/dev/null 2>&1 & other=$!; disown
until_ok listens $((PORT + 1))
t run -d --name taken -p $((PORT + 1)):80 "$IMG" sleep 60 >/dev/null; sleep 0.5
check "taken port is reported" "2" "$(cat "$d/log" "$HOME/.capillary/vm/problems" | grep -c "Port $((PORT + 1)) of taken is not open: another program")"
kill $other
t rm -f taken >/dev/null; sleep 0.5; check "report is taken back" "" "$(cat "$HOME/.capillary/vm/problems")"

same_time() { local off=$(($(t exec web date +%s) - $(date +%s))); [ ${off#-} -le 2 ]; }
tries=700 until_ok same_time; check "a wrong clock is set right" 0 $?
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

# The VM stops when nobody uses it, which gives its memory back to macOS, and starts again for the next command
vm=$HOME/.capillary/vm; is() { [ "$(cat "$vm/state")" == "$1" ]; }
machine() { for p in $(/usr/sbin/lsof -t "$vm/disk.img" 2>/dev/null); do ps -o comm= -p $p; done | grep -c VirtualMachine; }
gone() { [ "$(machine)" == 0 ]; }
ping() { curl -s -m 20 -w ' %{time_total}' --unix-socket "$HOME/.capillary/$1.sock" http://x/_ping; }
near() { [ $(($1 - $(date +%s))) -ge -2 ] && [ $(($1 - $(date +%s))) -le 2 ] && echo right || echo "wrong: $1"; }
t rm -f again fresh sudden >/dev/null; stop
start --memory 2g --cpus 2 --disk 70g --sleep 6; check "starts with sizes" 0 $?
check "sizes" "2 70" "$(run "$IMG" nproc) $(($(/usr/bin/stat -f %z "$vm/disk.img") >> 30))"
check "a program with 1300 MB" fits "$(limit 90 docker --context capillary run --rm "$IMG" python3 -c "b = b'x' * (1300 << 20); print('fits')")"
t run -d --name ended --restart always "$IMG" sleep 1000 >/dev/null; t stop -t 0 ended >/dev/null; run -v kept:/v "$IMG" sh -c "echo rested >/v/f"
tries=300; until_ok is asleep; check "sleeps when nothing happens" 0 $?
until_ok gone; check "its memory is free" "0" "$(machine)"
check "the window does not wake it" "asleep" "$(curl -s -m 2 --unix-socket "$HOME/.capillary/window.sock" http://x/_ping; cat "$vm/state")"
sleep 2; o=$(ping capillary); check "wakes within 2 s:${o#OK}" "OK yes" "${o% *} $(awk -v t="${o#* }" 'BEGIN { print (t < 2) ? "yes" : "no" }')"
check "nothing is lost, and what was stopped stays so" "ended Exited (137) rested" "$(t ps -a -f name=ended --format '{{.Names}} {{.Status}}' | cut -d ' ' -f 1-3) $(run -v kept:/v "$IMG" cat /v/f)"
t rm ended >/dev/null
check "clock after waking" right "$(near "$(run "$IMG" date +%s)")"
check "the window gets an answer again" OK "$(o=$(ping window); echo "${o% *}")"
until_ok is asleep; check "sleeps again" 0 $?
# The next one comes while the VM still stops.
check "a command while it falls asleep" "hi" "$(run "$IMG" echo hi)"
until_ok is asleep; t run -d --name web -p $PORT:80 "$IMG" python3 -c "$(cat "$d/server.py")" >/dev/null
until_ok curl -s -m 5 "http://127.0.0.1:$PORT/"; check "published port after waking" page "$(curl -s -m 5 "http://127.0.0.1:$PORT/")"
check "a sync after waking" saved "$(save)"
sleep 20; check "awake while a container runs" "awake page" "$(cat "$vm/state") $(curl -s -m 5 "http://127.0.0.1:$PORT/")"
t rm -f web >/dev/null; t run -d --name later --restart always "$IMG" sh -c 'sleep 1; exit 1' >/dev/null
sleep 20; check "awake while a container waits for its restart" "awake" "$(cat "$vm/state")"
t rm -f later >/dev/null; docker --context capillary events >/dev/null 2>&1 & follower=$!; disown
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

check "a command starts the engine" bridge "$(limit 20 "$BIN" network ls -q -f name=bridge --format '{{.Name}}')"
pid=$(/usr/sbin/lsof -t "$HOME/.capillary/capillary.sock" | head -1); check "which then goes on" 0 "$(sleep 1; kill -0 "$pid"; echo $?)"
stop

pass=$(grep -c '^ok ' "$d/results"); fail=$(grep -c '^FAIL ' "$d/results")
echo "$pass passed, $fail failed"; [ "$fail" == 0 ]
