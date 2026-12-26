#!/bin/bash
# Checks published ports and networks over IPv4 and IPv6, with a second network namespace as another computer.
# Needs root, the Docker CLI, python3, iproute2 and a running capillary daemon, which it restarts: that stops all of its containers.
# In a network namespace of its own, PRIVATE=1 also tries both ways in which a bridge can treat its own traffic.
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock DOCKER_BUILDKIT=0
IMG=${IMG:-mirror.gcr.io/library/python:3.12-slim}
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
SLOW=${SLOW:-1}
pass=0; fail=0
t() { timeout -k 1 $((20*SLOW)) docker "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
until_() { local v; for _ in $(seq $((50*SLOW))); do v=$(eval "$1"); [ "$v" == "$2" ] && break; sleep .1; done; echo "$v"; }
d=$(mktemp -d); O=capnet # the namespace that is the other computer
back() { [ -e "$d/resolv.conf" ] || [ -L "$d/resolv.conf" ] || return; cp -P "$d/resolv.conf" /etc/resolv.capt && mv -T /etc/resolv.capt /etc/resolv.conf && rm "$d/resolv.conf"; }
now=; tidy() { back; [ "$now" ] && pick "${now%/*}" -nft; kill $(jobs -p) 2>/dev/null; ip link del capo0 2>/dev/null; ip netns del $O 2>/dev/null; rm -rf "${d:?}"; }
trap tidy EXIT
six=; [ "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null)" == 0 ] && six=1

# Answers over TCP and UDP on each port it gets, with the client's address and the port.
cat >"$d/who.py" <<'P'
import select, socket, sys
all = {}
for p in map(int, sys.argv[1:]):
    for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
        s = socket.socket(socket.AF_INET6, kind); s.setsockopt(41, 26, 0); s.setsockopt(1, 2, 1); s.bind(("::", p)); all[s] = p
        if kind == socket.SOCK_STREAM: s.listen(50)
while True:
    for s in select.select(list(all), [], [])[0]:
        say = lambda a: ("%s %d" % (a[0].replace("::ffff:", ""), all[s])).encode()
        if s.type == socket.SOCK_STREAM: c, a = s.accept(); c.sendall(say(a)); c.close()
        else: _, a = s.recvfrom(99); s.sendto(say(a), a)
P
# Asks PROTOCOL/ADDRESS/PORT and prints each answer, or - if there is none.
cat >"$d/ask.py" <<'P'
import socket, sys
for what in sys.argv[1:]:
    proto, ip, port = what.split("/")
    try:
        s = socket.socket(socket.AF_INET6 if ":" in ip else socket.AF_INET, socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM)
        s.settimeout(1.5); s.connect((ip, int(port))); s.send(b"x") if proto == "udp" else None; print(s.recv(99).decode() or "-")
    except OSError: print("-")
P
# A web server with connections that stay, which says its name, the method, the path, the length of a body, and what it was told about the
# connection. It speaks back what a WebSocket says.
cat >"$d/web.py" <<'P'
import http.server, sys
class Page(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def body(self):
        if self.headers.get("Transfer-Encoding") != "chunked": return self.rfile.read(int(self.headers.get("Content-Length", 0)))
        all = b""
        while n := int(self.rfile.readline().split(b";")[0], 16): all += self.rfile.read(n); self.rfile.readline()
        while self.rfile.readline().strip(): pass
        return all
    def do_GET(self):
        if self.headers.get("Upgrade") == "websocket":
            self.send_response(101); self.send_header("Upgrade", "websocket"); self.send_header("Connection", "Upgrade"); self.end_headers()
            while said := self.rfile.read1(99): self.wfile.write(sys.argv[1].encode() + b" " + said)
            self.close_connection = True; return
        if self.headers.get("Expect"): self.send_response_only(103); self.end_headers()
        said = " ".join([sys.argv[1], self.command, self.path, str(len(self.body())), self.headers.get("Connection", "-")]).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(said))); self.send_header("Connection", "keep-alive"); self.end_headers(); self.wfile.write(said)
    do_POST = do_GET
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("", int(sys.argv[2])), Page).serve_forever()
P
here() { python3 -I "$d/ask.py" "$@" | xargs; }
away() { ip netns exec $O python3 -I "$d/ask.py" "$@" | xargs; }
in_() { local c=$1; shift; nsenter -t "$(docker inspect -f '{{.State.Pid}}' "$c")" -n python3 -I "$d/ask.py" "$@" | xargs; }
who() { local n=$1 p=$2; shift 2; t run -d --name "$n" -v "$d:/t:ro" "$@" "$IMG" python3 -I /t/who.py $p; } # name, ports, options
addr() { docker inspect -f "{{(index .NetworkSettings.Networks \"$2\").${3:-IPAddress}}}" "$1"; }
listens() { until_ "in_ $1 tcp/127.0.0.1/$2" "127.0.0.1 $2" >/dev/null; }

! systemctl -q is-active capillary 2>/dev/null || { echo "systemd would start the engine again behind the back of this test: sudo systemctl stop capillary, and start it by hand"; exit 1; }
pid=$(pgrep -xo capillary); mapfile -d '' -t args <"/proc/$pid/cmdline"; cp "/proc/$pid/exe" "$d/capillary"
stop() { kill -"$1" "$pid"; while [ -d "/proc/$pid" ]; do sleep .02; done; }
start() { (umask 077; exec setsid "$d/capillary" "${args[@]:1}" >"$d/engine.log" 2>&1 </dev/null) & pid=$!; disown
  for _ in $(seq $((100*SLOW))); do t version >/dev/null 2>&1 && break; sleep .05; done; }
# The firewall without counters and empty tables, the settings the engine changes, and its bridges
rules() { for x in iptables ip6tables; do $x-save 2>/dev/null | sed -n -e 's/ \[[0-9:]*\]$//' -e '/^-A/p' -e '/^:/p' | grep -v '^:[A-Z]* ACCEPT$'; done
  cat /proc/sys/net/ipv4/ip_forward /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null; ls /sys/class/net | grep '^cap[0n]' ; }

docker image inspect "$IMG" >/dev/null 2>&1 || timeout 200 docker pull -q "$IMG" >/dev/null
docker rm -f $(docker ps -aq -f name=capt-) >/dev/null 2>&1; docker network rm capt-a capt-b capt-in capt-4 capt-s >/dev/null 2>&1
D=18190; quiet=$(ss -Hltn "sport = :$D"); args+=(--domains $D)
stop TERM; rules >"$d/before"; start

ip netns add $O; ip link add capo0 type veth peer name capo1 netns $O; ip addr add 198.18.7.1/24 dev capo0; ip link set capo0 up
ip -n $O addr add 198.18.7.2/24 dev capo1; ip -n $O link set capo1 up; ip -n $O link set lo up
H4=198.18.7.1; H6=2001:db8:7::1
[ $six ] && { ip addr add $H6/64 dev capo0 nodad; ip -n $O addr add 2001:db8:7::2/64 dev capo1 nodad; }

if [ $six ]; then v6=--ipv6; else v6=; echo "skipped: IPv6, which this computer has turned off"; fi
docker network create $v6 capt-a >/dev/null; docker network create $v6 capt-b >/dev/null
docker network create --internal $v6 capt-in >/dev/null; docker network create capt-4 >/dev/null
still() { local a=; until [ "$a" == "$($1)" ]; do a=$($1); sleep $SLOW; done; echo "$a"; } # waits until it no longer changes
engines() { pgrep -xc capillary; }; was=$(still engines)
who capt-1 "80 81 90 91 92" --network capt-a -p 18100:80 -p 18100:80/udp -p 127.0.0.1:18101:81 -p 127.0.0.1:18101:81/udp -p 18110-18112:90-92 -p 18110-18112:90-92/udp -p $H4:18103:80 >/dev/null &
who capt-2 80 --network capt-b -p 18120-18121:80 >/dev/null &
who capt-3 80 --network capt-b -p 18120-18121:80 >/dev/null &
who capt-4 80 --network capt-4 -p 18130:80 -p 18130:80/udp >/dev/null &
who capt-5 80 --network capt-in >/dev/null &
who capt-6 80 --network capt-a >/dev/null &
wait; for c in 1 2 3 4 5 6; do listens capt-$c 80 & done; wait

# ---- Who the container sees
check "client address"           "198.18.7.2 80 198.18.7.2 80" "$(away tcp/$H4/18100 udp/$H4/18100)"
[ $six ] && check "client address, IPv6" "2001:db8:7::2 80 2001:db8:7::2 80" "$(away tcp/$H6/18100 udp/$H6/18100)"
g=$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' capt-a)
check "from localhost"           "$g 80 $g 80 $g 81 $g 81" "$(here tcp/127.0.0.1/18100 udp/127.0.0.1/18100 tcp/127.0.0.1/18101 udp/127.0.0.1/18101)"
check "one address only"         "$H4 80 -" "$(here tcp/$H4/18103 tcp/127.0.0.1/18103)"
check "range to range"           "90 91 92 90 91 92" "$(away {tcp,udp}/$H4/1811{0,1,2} | xargs -n2 | cut -d' ' -f2 | xargs)"
two=$(docker port capt-2 80 | sed -n 's/^0.0.0.0://p'); three=$(docker port capt-3 80 | sed -n 's/^0.0.0.0://p')
check "one of a range"           "18120 18121 80 80" "$(printf '%s\n' "$two" "$three" | sort | xargs) $(away tcp/$H4/18120 tcp/$H4/18121 | xargs -n2 | cut -d' ' -f2 | xargs)"
check "a range that is full"     "125 1" "$(o=$(t run --rm -p 18120-18121:80 "$IMG" true 2>&1); echo $? $(echo "$o" | grep -c 'all of these ports are already allocated'))"
check "no process for a port"    "0" "$(($(until_ 'pgrep -xc capillary' $((was+2))) - was - 2))" # those for logs and names

# ---- What needs a relay, because the kernel cannot translate it
if [ $six ]; then
  check "from ::1"               "80 80" "$(here tcp/::1/18100 udp/::1/18100 | xargs -n2 | cut -d' ' -f2 | xargs)"
  check "IPv6 to a container without" "80 80 80" "$(away tcp/$H6/18130 udp/$H6/18130 tcp/$H6/18130 | xargs -n2 | cut -d' ' -f2 | xargs)"
  who capt-r 80 --network capt-4 -p 18160:80 >/dev/null; listens capt-r 80
  here tcp/::1/18160 >/dev/null; relayed=$(date +%s); relay=$(pgrep -xn capillary)
fi

# ---- What must stay closed
echo 1 >/proc/sys/net/ipv4/conf/capo0/route_localnet # The worst case, which Kubernetes sets for all.
ip netns exec $O sh -c "echo 1 >/proc/sys/net/ipv4/conf/all/route_localnet; ip route del local 127.0.0.0/8; ip route del local 127.0.0.1; ip route add 127.0.0.0/8 via $H4" 2>/dev/null
python3 -I "$d/who.py" 18199 & until_ 'here tcp/127.0.0.1/18199' '127.0.0.1 18199' >/dev/null
check "localhost only"           "- - 127.0.0.1" "$(away tcp/$H4/18101 udp/$H4/18101) $(ip netns exec $O ip route get 127.0.0.1 | grep -o '^127.0.0.1')"
check "localhost only, from a neighbour that asks for 127.0.0.1" "198.18.7.2 18199 - -" "$(away tcp/127.0.0.1/18199 tcp/127.0.0.1/18101 udp/127.0.0.1/18101)"
p=$(docker inspect -f '{{.State.Pid}}' capt-6)
nsenter -t "$p" -n sh -c "ip route add 127.0.0.0/8 via $g; ip route del local 127.0.0.0/8; ip route del local 127.0.0.1" 2>/dev/null
check "a container cannot reach localhost" "- -" "$(in_ capt-6 tcp/127.0.0.1/18199 tcp/127.0.0.1/18101)"
nsenter -t "$p" -n ip route del 127.0.0.0/8 via "$g"
on() { cat "/proc/sys/net/ipv4/conf/$(ls /sys/class/net | grep "$(docker network inspect -f '{{.Id}}' "$1" | cut -c1-10)")/route_localnet"; }
docker network create capt-s >/dev/null; who capt-n 80 --network capt-s >/dev/null; without=$(on capt-s); t rm -f capt-n >/dev/null
# A neighbour that never ends its connection. What the kernel still knows of it would pass the firewall, also when another container
# with ports that are not published has the address.
who capt-o 80 --network capt-s -p 18170:80 >/dev/null; listens capt-o 80; old=$(addr capt-o capt-s)
check "only networks with published ports lead to localhost" "0 1" "$without $(on capt-s)"
ip netns exec $O iptables -A OUTPUT -p tcp --sport 45678 --tcp-flags RST RST -j DROP
ip netns exec $O python3 -I -c 'import socket, struct, sys
s = socket.socket(); s.bind(("", 45678)); s.connect((sys.argv[1], 18170)); s.recv(99); s.setsockopt(1, 13, struct.pack("ii", 1, 0)); s.close()' $H4
flows() { grep -c 'sport=45678 ' /proc/net/nf_conntrack; }
if [ -r /proc/net/nf_conntrack ]; then
  known=$(flows); t rm -f capt-o >/dev/null; who capt-n 80 --network capt-s >/dev/null
  check "the next container with an address gets no old connections" "1, then 0 at the same address" "$known, then $(flows) at $([ "$old" == "$(addr capt-n capt-s)" ] && echo the same) address"
else echo "skipped: old connections, because this kernel does not list them"; fi
t rm -f capt-o capt-n >/dev/null 2>&1; docker network rm capt-s >/dev/null
one=$(addr capt-1 capt-a); b2=$(addr capt-2 capt-b); in5=$(addr capt-5 capt-in)
ip -n $O route add 10.0.0.0/8 via $H4; ip -n $O route add 192.168.0.0/16 via $H4
check "not published, from outside" "- - -" "$(away tcp/$one/80 udp/$one/80 tcp/$in5/80)"
check "networks are apart"       "- - - $one 80" "$(in_ capt-1 tcp/$b2/80 udp/$b2/80 tcp/$in5/80 tcp/$one/80)"
check "internal has no way out through a port" "- -" "$(in_ capt-5 tcp/$H4/18100 tcp/198.18.7.2/80)"
if [ $six ]; then
  one6=$(addr capt-1 capt-a GlobalIPv6Address); b6=$(addr capt-2 capt-b GlobalIPv6Address); in6=$(addr capt-5 capt-in GlobalIPv6Address)
  ip -n $O -6 route add fd00::/8 via $H6
  check "not published, IPv6"    "- - -" "$(away tcp/$one6/80 udp/$one6/80 tcp/$in6/80)"
  check "networks are apart, IPv6" "- - - $one6 80" "$(in_ capt-1 tcp/$b6/80 udp/$b6/80 tcp/$in6/80 tcp/$one6/80)"
  check "internal has no way out, IPv6" "- 0" "$(in_ capt-5 tcp/$H6/18100) $(nsenter -t "$(docker inspect -f '{{.State.Pid}}' capt-5)" -n ip -6 route | grep -c default)"
  check "no IPv6 where there is none" "0" "$(nsenter -t "$(docker inspect -f '{{.State.Pid}}' capt-4)" -n ip -6 addr show dev eth0 | grep -c inet6)"
fi

# ---- Between containers, through this computer's address
through() {
  check "another network's port$1" "80 80 80" "$(in_ capt-2 tcp/$H4/18100 udp/$H4/18100 tcp/$H4/18130 | xargs -n2 | cut -d' ' -f2 | xargs)"
  check "a neighbour's port$1"   "80 80" "$(in_ capt-6 tcp/$H4/18100 udp/$H4/18100 | xargs -n2 | cut -d' ' -f2 | xargs)"
  check "its own port$1"         "80 80" "$(in_ capt-1 tcp/$H4/18100 udp/$H4/18100 | xargs -n2 | cut -d' ' -f2 | xargs)"
  [ $six ] && check "the same with IPv6$1" "80 80 80" "$(for c in 2 6 1; do in_ capt-$c tcp/$H6/18100; done | cut -d' ' -f2 | xargs)"; }
b=/proc/sys/net/bridge/bridge-nf-call
if [ "$PRIVATE" ] && [ -e $b-iptables ]; then
  for v in 0 1; do echo $v >$b-iptables; echo $v >$b-ip6tables; through ", bridge-nf-call $v"; done
else through ""; fi

# ---- Names and addresses
if [ $six ]; then
  hosts() { t exec "$1" python3 -I -c 'import socket,sys; print(*sorted({a[4][0] for a in socket.getaddrinfo(sys.argv[1], 80, socket.AF_INET6)}))' "$2"; }
  check "AAAA"                   "$(addr capt-6 capt-a GlobalIPv6Address)" "$(hosts capt-1 capt-6)"
  check "IPv6 address to name"   "capt-6.capt-a" "$(t exec capt-1 python3 -I -c 'import socket,sys; print(socket.gethostbyaddr(sys.argv[1])[0])' "$(addr capt-6 capt-a GlobalIPv6Address)")"
  docker network create --ipv6 --subnet 2001:db8:99::/64 --gateway 2001:db8:99::fe --subnet 10.98.0.0/24 capt-c >/dev/null
  t run -d --name capt-7 --network capt-c --ip6 2001:DB8:99:0::0077 "$IMG" sleep 99 >/dev/null
  check "subnet and --ip6"       "2001:db8:99::77 2001:db8:99::fe true 2001:db8:99::77/64" "$(addr capt-7 capt-c GlobalIPv6Address) $(addr capt-7 capt-c IPv6Gateway) $(docker network inspect -f '{{.EnableIPv6}} {{range .Containers}}{{.IPv6Address}}{{end}}' capt-c)"
  for o in "--ipv6 --subnet 2001:db8:99:0:1::/80" "--ipv6 --subnet 2001:db8::1/64" "--subnet 2001:db8:98::/64" "--ipv6 --subnet 2001:db8:98::/64 --gateway 2001:db8:97::1"; do docker network create $o capt-x >/dev/null 2>&1; check "refused: $o" 1 $?; done
  check "--ip6 without IPv6"     "125" "$(t run --rm --network capt-4 --ip6 fd00::7 "$IMG" true >/dev/null 2>&1; echo $?)"
  docker network connect capt-c capt-4; check "connect to IPv6 later" "2001:db8:99::3" "$(addr capt-4 capt-c GlobalIPv6Address)"
  docker network disconnect capt-4 capt-4; listens capt-4 80
  check "ports follow to the network that is left" "198.18.7.2 80 2001:db8:7::2 80" "$(away tcp/$H4/18130 tcp/$H6/18130)"
fi

# ---- Ports that others have
check "taken by a container"     "125 1" "$(o=$(t run --rm -p 18100:80/udp "$IMG" true 2>&1); echo $? $(echo "$o" | grep -c '18100/udp: port is already allocated'))"
check "taken by another program" "125 1 125 1" "$(for p in tcp udp; do o=$(t run --rm -p 127.0.0.1:18199:80/$p "$IMG" true 2>&1); echo $? $(echo "$o" | grep -c "18199/$p: port is already allocated"); done | xargs)"
check "refused: sctp"            "125 1" "$(o=$(t run --rm -p 18198:80/sctp "$IMG" true 2>&1); echo $? $(echo "$o" | grep -c 'only publish TCP and UDP'))"
check "an address that is not here" "125 1" "$(o=$(t run --rm -p 198.18.99.1:18198:80 "$IMG" true 2>&1); echo $? $(echo "$o" | grep -c 'does not have that address'))"

# ---- EXPOSE and -P
printf 'FROM %s\nEXPOSE 7000-7001/udp 7002\nEXPOSE 7002/TCP\n' "$IMG" >"$d/Dockerfile"; t build -q -t capt-image "$d" >/dev/null 2>&1
check "EXPOSE"                   "7000/udp 7001/udp 7002/tcp" "$(docker image inspect -f '{{range $k, $v := .Config.ExposedPorts}}{{$k}} {{end}}' capt-image | xargs)"
t run -d -P --expose 7003/udp --name capt-8 capt-image sleep 99 >/dev/null
check "-P"                       "7000/udp 7001/udp 7002/tcp 7003/udp" "$(docker port capt-8 | cut -d' ' -f1 | sort -u | xargs)"
[ $six ] && check "the same port in both" "4" "$(docker port capt-8 | sed 's/.*://' | sort | uniq -c | awk '$1 == 2' | wc -l)"

# ---- Names in the browser, with --domains
page() { local n=$1 p=$2; shift 2; t run -d --name "$n" -v "$d:/t:ro" "$@" "$IMG" python3 -I /t/web.py "$n" "$p" >/dev/null; } # name, port, options
at() { local h=$1; shift; curl -s --noproxy '*' -m $((10*SLOW)) --resolve "*:$D:127.0.0.1" "$@" "http://$h.capillary.localhost:$D${path-/}"; }
code() { at "$@" -o /dev/null -w '%{http_code}'; }
# Sends one text, and then each of the others once something new has come. Prints all that comes, with what the server says about itself cut out.
raw() { python3 -I - $D "$@" <<'P'
import re, socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 20); got = ""
for say in sys.argv[2:]: s.sendall(say.encode().decode("unicode_escape").encode("latin1")); got += s.recv(9999).decode()
s.shutdown(1)
while d := s.recv(9999): got += d.decode()
print(re.sub(r"(Server|Date|Content-[\w-]*|Api-Version|Ostype): .*\r\n", "", got).replace("\r\n", "|"), end="")
P
}
# In a group of its own, because others still run here.
( page capt-W1 80 & page capt-w2 8000 --expose 8000 --expose 8000/udp & page capt-w3 81 --expose 80 --expose 81 --label capillary.port=81 &
page capt-w4 80 --label com.docker.compose.project=capt --label com.docker.compose.service=api --label com.docker.compose.container-number=2 &
page capt-w5 80 --network capt-in & page capt-w6 80 --network host --label capillary.port=${PORT:-7117} & page capt-w7 80 & page capt-w8 80 --label capillary.port=9 --label com.docker.compose.project=capt --label com.docker.compose.service=api & wait )
docker stop -t 0 capt-w7 >/dev/null; for c in 1 2 3 4; do until_ "code capt-w$c" 200 >/dev/null; done
check "only with --domains"      ", then 127.0.0.1:$D" "$quiet, then $(ss -Hltn "sport = :$D" | awk '{print $4}' | xargs)"
check "a page by name"           "capt-W1 GET /a?b=c 0 close" "$(path='/a?b=c' at capt-w1)"
check "its port"                 "capt-w2 capt-w3" "$(for c in 2 3; do at capt-w$c; echo; done | cut -d' ' -f1 | xargs)"
check "a page by Compose service" "capt-w4 GET / 0 close" "$(at api.capt)"
head -c 3000000 /dev/zero >"$d/big"
check "bodies"                   "capt-W1 POST / 3000000 close, capt-W1 POST / 3000000 close" "$(at capt-w1 --data-binary @"$d/big"), $(at capt-w1 --data-binary @"$d/big" -H 'Transfer-Encoding: chunked')"
check "a WebSocket"              "HTTP/1.1 101 Switching Protocols|Upgrade: websocket|Connection: Upgrade||capt-W1 onecapt-W1 two" "$(raw "GET / HTTP/1.1\r\nHost: capt-w1.capillary.localhost:$D\r\nConnection: keep-alive, Upgrade\r\nUpgrade: websocket\r\nOrigin: http://localhost:3000\r\n\r\n" one two)"
one="GET /1 HTTP/1.1\r\nHost: capt-w1.capillary.localhost\r\nConnection: keep-alive\r\n\r\n"; two="GET /2 HTTP/1.1\r\nHost: capt-w2.capillary.localhost\r\n\r\n"
check "a connection has one request" "HTTP/1.1 200 OK|Connection: close||capt-W1 GET /1 0 close" "$(raw "$one$two")"
check "two containers for a client that keeps connections" "capt-W1 GET / 0 closecapt-w2 GET / 0 close" "$(curl -s --noproxy '*' --resolve "*:$D:127.0.0.1" "http://capt-w1.capillary.localhost:$D/" "http://capt-w2.capillary.localhost:$D/")"
check "nothing after a chunked body" "HTTP/1.1 103 Early Hints||HTTP/1.1 200 OK|Connection: close||capt-W1 POST /3 5 close" "$(raw "POST /3 HTTP/1.1\r\nHost: capt-w1.capillary.localhost\r\nExpect: x\r\nTransfer-Encoding: chunked\r\n\r\n2;x=y\r\nab\r\n3\r\ncde\r\n0\r\nA: b\r\n\r\n$two")"
check "an unknown name, and a stopped container" "404 404 503" "$(code capt-w9) $(code web.capt) $(code capt-w7)"
check "internal, and this computer's network" "502 502" "$(code capt-w5) $(code capt-w6)"
check "a port where nothing answers" "502 1" "$(code capt-w8) $(at capt-w8 | grep -c 'port 9 of container capt-w8')"
for h in "localhost:$D" "127.0.0.1:$D" "capillary.localhost:$D" "capt-w1.capillary.localhost.evil.example" "capt-w1.localhost" "$(addr capt-W1 bridge)" ""; do check "refused: Host '$h'" 403 "$(code capt-w1 -H "Host:${h:+ $h}")"; done
check "refused: a website"       "403 403 200 200" "$(code capt-w1 -d x -H 'Origin: https://evil.example') $(code capt-w1 -d x -H 'Origin: null') $(code capt-w1 -d x -H 'Origin: null' -H 'Sec-Fetch-Site: same-origin') $(code capt-w1 -d x -H 'Origin: http://localhost:3000')"
check "pages of containers"      "200 200 403 403" "$(for o in capt-w1 capt-w2 capt-w5 capt-w9; do code capt-w1 -d x -H "Origin: http://$o.capillary.localhost:$D"; echo; done | xargs)"
check "refused: two hosts, or two lengths" "400 400" "$(raw "GET / HTTP/1.1\r\nHost: capt-w1.capillary.localhost\r\nHost: capt-w2.capillary.localhost\r\n\r\n" | cut -c10-12) $(code capt-w1 -d x -H 'Transfer-Encoding: chunked' -H 'Content-Length: 1')"
check "not from outside"         "-" "$(away tcp/$H4/$D)"
python3 -I - $D <<'P' &
import socket, sys, time
all = [socket.create_connection(("127.0.0.1", int(sys.argv[1])), 20) for _ in range(300)]; time.sleep(60)
P
until_ '[ $(pgrep -xc capillary) -gt 256 ] && echo yes' yes >/dev/null; sleep 1; check "no more processes than 256" "yes" "$(n=$(pgrep -xc capillary); [ $n -gt 256 ] && [ $n -lt 290 ] && echo yes || echo $n)"; kill $!; wait $! 2>/dev/null
check "and then it goes on"      "capt-W1 GET / 0 close" "$(at capt-w1)"
t rm -f capt-W1 capt-w{2..8} >/dev/null 2>&1

# ---- After the end
flow() { python3 -I - "$1" <<'P'
import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("0.0.0.0", 18555)); s.settimeout(.05); end = time.time() + float(sys.argv[1]); last = ""
while time.time() < end:
    s.sendto(b"x", ("198.18.7.1", 18140))
    try: got = s.recv(99).decode()
    except OSError: got = "-"
    if got != last: print(got, flush=True); last = got
    time.sleep(.02)
P
}
export -f flow; ip netns exec $O bash -c "flow $((7*SLOW))" >"$d/flow" & f=$!
sleep .5; who capt-9 80 --network capt-a -p 18140:80/udp >/dev/null; sleep 1.5; t rm -f capt-9 >/dev/null
# Its address goes to another one, which must not get the traffic. The next container has another address.
t run -d --name capt-9 --network capt-a "$IMG" sleep 99 >/dev/null; who capt-10 81 --network capt-a -p 18140:81/udp >/dev/null
# What arrives before the kernel has the rule goes through a relay, which the container sees as the client.
wait $f; check "a UDP client that never pauses" "- 198.18.7.2 80 - 198.18.7.2 81" "$(grep -vx "$g 8[01]" "$d/flow" | xargs)"
t rm -f capt-1 >/dev/null
check "a port is free at once"   "free free" "$(python3 -I -c '
import socket
for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM): s = socket.socket(socket.AF_INET, kind); s.bind(("0.0.0.0", 18100)); print("free")' | xargs)"
check "its rules are gone"       "0" "$( (iptables-save; ip6tables-save) 2>/dev/null | grep -c -- '--dport 181[01]')"

# ---- Killed while it starts, at any moment: before it has its port, which somebody else holds for a while, or after
# Those that would end by themselves meanwhile
t rm -f capt-7 capt-8 capt-9 >/dev/null 2>&1
t create --name capt-k --network capt-a -p 18190:80 -p 18191-18196:81-86/udp "$IMG" sleep 99 >/dev/null
rounds=$((SLOW > 1 ? 40 : 100)); fds() { ls "/proc/$pid/fd" | wc -l; }
had=$(still fds)
cat >"$d/kill.py" <<'P'
import http.client, os, random, socket, sys, threading, time
def call(what):
    c = http.client.HTTPConnection("d"); c.sock = socket.socket(socket.AF_UNIX); c.sock.connect("/run/capillary.sock")
    c.request("POST", "/containers/capt-k/" + what); r = c.getresponse(); r.read(); return r.status
done = 0
for i in range(int(sys.argv[1])):
    s = socket.socket(); s.setsockopt(1, 2, 1); end = time.time() + 20
    while True: # the last run may need a moment to let go
        try: s.bind(("0.0.0.0", 18190)); break
        except OSError:
            if time.time() > end: raise
            time.sleep(.01)
    s.listen()
    threading.Timer(random.random() / 5, s.close).start()
    t = threading.Thread(target=call, args=("start",)); t.start()
    if i % 2: time.sleep(random.random() * float(sys.argv[3]))
    while call("kill") != 204 and t.is_alive(): pass
    t.join(); call("kill"); done += call("wait") == 200 and not any(os.path.exists(sys.argv[2] + f) for f in ("ip", "ready", "pid"))
print(done)
P
file=/var/lib/capillary/containers/$(docker inspect -f '{{.Id}}' capt-k)/ports.json
check "killed while it starts"   "$rounds" "$(python3 -I "$d/kill.py" $rounds "${file%ports.json}" $((SLOW > 1 ? 2 : 1)))"
check "leaves nothing"           "gone free 0 $had" "$(until_ "[ -e $file ] || echo gone" gone) $(python3 -I -c 'import socket; s = socket.socket(); s.setsockopt(1, 2, 1); s.bind(("0.0.0.0", 18190)); s.listen(); print("free")') $(iptables-save | grep -c 'dport 1819') $(until_ fds "$had")"
s=$(date +%s%N); t start capt-k >/dev/null
check "and the next start is quick" "true yes" "$(docker inspect -f '{{.State.Running}}' capt-k) $([ $((($(date +%s%N)-s)/1000000)) -lt $((2000*SLOW)) ] && echo yes)"
t rm -f capt-k >/dev/null

# ---- Thousands of ports
until_ fds "$had" >/dev/null; s=$(date +%s%N)
t run -d --name capt-many --network capt-a -p 20000-21999:20000-21999 -p 20000-21999:30000-31999/udp -v "$d:/t:ro" "$IMG" python3 -I /t/who.py 20000 21999 30000 31999 >/dev/null
check "2000 TCP and 2000 UDP ports start in a few seconds" "yes" "$([ $((($(date +%s%N)-s)/1000000)) -lt $((5000*SLOW)) ] && echo yes)"
listens capt-many 31999
check "the first and the last answer" "198.18.7.2 20000 198.18.7.2 21999 198.18.7.2 30000 198.18.7.2 31999" "$(away tcp/$H4/20000 tcp/$H4/21999 udp/$H4/20000 udp/$H4/21999)"
[ $six ] && check "also over ::1"  "21999 31999" "$(here tcp/::1/21999 udp/::1/21999 | awk '{print $2, $4}')"
check "networks come and go meanwhile" "0 0" "$(t network create capt-q >/dev/null; echo $?) $(t network rm capt-q >/dev/null; echo $?)"
check "one rule for each range"  "2" "$(iptables-save | grep -c -- '--dport 2[01][0-9][0-9][0-9]')"
t rm -f capt-many >/dev/null
check "nothing is left of them"  "0 $had free" "$( (iptables-save; ip6tables-save) 2>/dev/null | grep -c -- '--dport 2[01][0-9][0-9][0-9]') $(until_ fds "$had") $(python3 -I -c 'import socket; s = socket.create_server(("0.0.0.0", 21999)); print("free")')"

# ---- Another program clears the firewall
who capt-f1 "80 81" --network capt-a -p 18200:80 -p 127.0.0.1:18201:81 >/dev/null; who capt-f2 80 --network capt-b >/dev/null; listens capt-f1 81; listens capt-f2 80
answers() { echo "$(away tcp/$H4/18200) $(here tcp/127.0.0.1/18201 | cut -d' ' -f2) $(away tcp/$H4/18201) $(in_ capt-f1 tcp/$(addr capt-f2 capt-b)/80) $(iptables -S FORWARD | head -1)"; }
own() { rules | sort; }
own >"$d/full"; good="198.18.7.2 80 81 - - $(iptables -S FORWARD | head -1)"
check "before the firewall is cleared" "$good" "$(answers)"
for how in "iptables -F" "iptables -t nat -F" "ip6tables -F" "iptables -t raw -D PREROUTING -j CAPILLARY" "nft flush ruleset"; do
  [ $six ] || [ "${how%% *}" != ip6tables ] || continue
  command -v ${how%% *} >/dev/null || { echo "skipped: $how, which is not installed here"; continue; }
  $how; s=$(date +%s%N); left=$(until_ 'own | diff "$d/full" -' ""); ms=$((($(date +%s%N)-s)/1000000))
  check "$how"                   "$good yes" "$(answers) $([ $ms -lt $((2000*SLOW)) ] && echo yes)$left"
  who capt-f3 80 --network capt-a -p 18202:80 >/dev/null; listens capt-f3 80
  check "a new port after that"  "198.18.7.2 80" "$(away tcp/$H4/18202)"; t rm -f capt-f3 >/dev/null; until_ 'own | diff "$d/full" -' "" >/dev/null
done
sleep $((2*SLOW)); turns() { sed -n 's/^voluntary_ctxt_switches:\t//p' "/proc/$pid/status"; }
s=$(turns); sleep 5; check "an idle engine sleeps" "$s" "$(turns)"
t rm -f capt-f1 capt-f2 >/dev/null

if [ $six ]; then
  left=$((relayed + 12*SLOW - $(date +%s))); [ $left -gt 0 ] && sleep $left
  check "a relay ends when nobody uses it" "gone 80" "$([ -d "/proc/$relay" ] || echo gone) $(here tcp/::1/18160 | cut -d' ' -f2)"
fi
n=$(docker network inspect -f '{{.Id}}' capt-b | cut -c1-10); t rm -f capt-2 capt-3 >/dev/null; docker network rm capt-b >/dev/null
check "a removed network leaves nothing" "0 0" "$( (iptables-save; ip6tables-save) 2>/dev/null | grep -c "$n") $(ls /sys/class/net | grep -c "$n")"

# ---- Another Wi-Fi or VPN: new name servers for this computer
mine() { docker exec "$1" sed -n 's/^nameserver //p' /etc/resolv.conf | xargs; }
for c in plain own edited; do t run -d --init --name capt-$c $([ $c != own ] || echo --dns 9.9.9.9) "$IMG" sleep 1000 >/dev/null; done
docker exec capt-edited sh -c 'echo nameserver 5.5.5.5 >/etc/resolv.conf'
cp -P /etc/resolv.conf "$d/resolv.conf"; mkdir "$d/lan"
swap() { "$@" /etc/resolv.capt && mv -T /etc/resolv.capt /etc/resolv.conf; } # as the programs that manage it do
two() { for _ in $(seq $((20*SLOW))); do [ "$(mine capt-plain)" == "$1" ] && break; sleep .1; done; mine capt-plain; } # within two seconds
echo nameserver 198.18.0.1 >"$d/lan/one"; swap cp "$d/lan/one"
check "a new file with name servers" "198.18.0.1" "$(two 198.18.0.1)"
echo nameserver 198.18.0.2 >/etc/resolv.conf
check "written in place"         "198.18.0.2" "$(two 198.18.0.2)"
echo nameserver 198.18.0.3 >"$d/lan/link"; swap ln -s "$d/lan/link"
check "a link to another place"  "198.18.0.3" "$(two 198.18.0.3)"
echo nameserver 198.18.0.4 >"$d/lan/new"; mv "$d/lan/new" "$d/lan/link"
check "a change behind the link" "198.18.0.4" "$(two 198.18.0.4)"
echo nameserver 198.18.0.5 >"$d/lan/resolv.conf"; swap ln -s "$d/lan/resolv.conf"; two 198.18.0.5 >/dev/null
rm "$d/lan/resolv.conf"; sleep 2; echo nameserver 198.18.0.6 >"$d/lan/resolv.conf"
check "away for a while"         "198.18.0.6" "$(two 198.18.0.6)"
# A container can make the file as large as it likes. The engine must not read all of that.
t run -d --init --name capt-huge "$IMG" sh -c 'truncate -s 100G /etc/resolv.conf; sleep 1000' >/dev/null; until_ "docker exec capt-huge stat -c %s /etc/resolv.conf" 107374182400 >/dev/null
echo nameserver 198.18.0.7 >"$d/lan/resolv.conf"; most=0
for _ in $(seq 30); do n=$(ps -C capillary -o rss= | sort -n | tail -1); [ "$n" -gt $most ] && most=$n; sleep .1; done
check "a huge file in a container" "198.18.0.7 small" "$(two 198.18.0.7) $([ $most -lt 100000 ] && echo small || echo "$most kB")"
docker rm -f capt-huge >/dev/null
check "own choices stay"         "9.9.9.9 5.5.5.5" "$(mine capt-own) $(mine capt-edited)"
ticks() { awk '/^voluntary/ {print $2}' "/proc/$pid/status"; } # how often the engine went back to sleep
# What came before can take a moment to end. Something that comes back every second would show up each time.
for _ in $(seq 10); do n=$(ticks); sleep 3; n=$(($(ticks) - n)); [ $n != 0 ] || break; done
check "nothing wakes up while idle" "0"  "$n"
back; docker rm -f capt-plain capt-own capt-edited >/dev/null

# ---- Compose
if docker compose version >/dev/null 2>&1; then
  printf 'services:\n  a: {image: "%s", command: sleep 99, networks: [out]}\nnetworks: {out: {name: host, external: true}}\n' "$IMG" >"$d/compose.yaml"
  dc() { t compose -p captc --project-directory "$d" "$@" 2>&1; }
  dc up -d >/dev/null; check "Compose with the host's network" "$(readlink /proc/self/ns/net)" "$(dc exec -T a readlink /proc/self/ns/net)"; dc down -t 0 >/dev/null
fi
check "only one host network"    "1 1" "$(o=$(docker network create -d host capt-x 2>&1); echo $? $(echo "$o" | grep -c 'only one instance'))"
docker network create --label capt=1 capt-p1 >/dev/null; docker network create capt-p2 >/dev/null
check "network prune"            "capt-p1 capt-p2" "$(for o in label=capt "until=1h" "label!=capt=1"; do docker network prune -f --filter "$o" | grep -o 'capt-p[12]\|capt-in'; done | sort | xargs)"

# ---- The process that answers for names dies
docker rm -f $(docker ps -aq -f name=capt-) >/dev/null 2>&1
namer() { cat /run/capillary.dns 2>/dev/null; }
# A name server for the outside, which knows every name.
cat >"$d/dns.py" <<'P'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("127.0.0.9", 53))
while True:
    q, a = s.recvfrom(999); end = q.index(0, 12) + 5; four = q[end - 3] == 1
    s.sendto(q[:2] + b"\x81\x80\0\1\0" + bytes([four]) + bytes(4) + q[12:end] + (b"\xc0\x0c\0\1\0\1\0\0\0\1\0\4\xc0\0\2\7" if four else b""), a)
P
python3 -I "$d/dns.py" & fake=$!
# Asks all the time, and says at the end what the answers were and how long there was none at most, in milliseconds.
cat >"$d/names.py" <<'P'
import os, socket, time
last = time.time(); worst = 0; seen = set()
while not os.path.exists("/t/stop"):
    try: seen.add(" ".join(socket.gethostbyname(n) for n in ("capt-n2", "outside.example")))
    except OSError: time.sleep(.02); continue
    now = time.time(); worst = max(worst, now - last); last = now; time.sleep(.02)
print(*seen, int(max(worst, time.time() - last) * 1000))
P
for i in 1 2; do t run -d --init --name capt-n$i --network capt-4 --dns 127.0.0.9 --dns-option timeout:1 -v "$d:/t:ro" "$IMG" sleep 999 >/dev/null; done
timeout $((60*SLOW)) docker exec capt-n1 python3 -I /t/names.py >"$d/names" & asks=$!
sleep $((1+SLOW)); died=0; for i in 1 2 3 4 5; do p=$(namer); kill -9 "$p" && died=$((died+1)); until_ '[ "$(namer)" ] && [ "$(namer)" != "$p" ] && echo new' new >/dev/null; sleep $((1+SLOW)); done
touch "$d/stop"; wait $asks; read -r one two ms <"$d/names"
check "names are back within a second" "$(addr capt-n2 capt-4) 192.0.2.7 5 yes" "$one $two $died $([ "$ms" -lt $((1000*SLOW)) ] && echo yes || cat "$d/names")"
p=$(namer); docker rm -f capt-n1 capt-n2 >/dev/null
check "the last container takes it along" "gone 0" "$(until_ "[ -d /proc/${p:-self} ] || echo gone" gone) $(until_ 'namer | wc -w' 0)"
kill $fake

# ---- After the engine
stop KILL; check "a crash leaves rules" "yes" "$([ "$( (iptables-save) | grep -c CAPILLARY)" -gt 0 ] && echo yes)"
start; check "the next start removes them" "" "$(rules | diff "$d/before" - )"
t run -d --name capt-11 -p 18150:80 "$IMG" sleep 99 >/dev/null; docker network create $v6 capt-z >/dev/null; stop TERM
check "a stop leaves nothing"    "" "$(rules | diff "$d/before" -)"
# The kernel does not report what the older tool changes, so the next start looks.
pick() { for x in iptables ip6tables; do update-alternatives --set $x "$1/$x$2"; done >/dev/null 2>&1; }
now=$(readlink /etc/alternatives/iptables 2>/dev/null)
if [ "${now##*/}" == iptables-nft ] && iptables-legacy -t nat -S >/dev/null 2>&1 && pick "${now%/*}" -legacy; then
  start; t run -d --name capt-l1 --network capt-a -p 18210:80 "$IMG" sleep 99 >/dev/null; rules | sort >"$d/full"
  iptables -F; iptables -t nat -F; t run -d --name capt-l2 --network capt-a "$IMG" sleep 99 >/dev/null
  check "iptables-legacy: the next start repairs it" "0 " "$(grep -c CAPILLARY "$d/full" | grep -cx 0) $(rules | sort | diff "$d/full" -)"
  stop TERM; pick "${now%/*}" -nft; now=
else now=; echo "skipped: iptables-legacy, which does not work here"; fi
args=("${args[@]:0:${#args[@]}-2}") # the engine goes on as it was before
start; check "containers ended with it" "exited" "$(docker inspect -f '{{.State.Status}}' capt-11)"
docker rm -f $(docker ps -aq -f name=capt-) >/dev/null 2>&1; docker network rm capt-a capt-4 capt-c capt-z >/dev/null 2>&1; docker rmi capt-image >/dev/null 2>&1
echo "$pass passed, $fail failed"; [ $fail == 0 ]
