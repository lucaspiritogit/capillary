#!/bin/bash
# End-to-end checks with the real Docker CLI. Needs root and a running capillary daemon.
# On a slow machine, such as an emulated one, SLOW=5 makes every pause and time limit 5 times longer.
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
BIG=${BIG:-mirror.gcr.io/library/python:3.12-slim}
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
SLOW=${SLOW:-1}
pass=0; fail=0
t() { timeout -k 1 $((15*SLOW)) "$@"; }
nap() { sleep "$(awk "BEGIN {print $1*$SLOW}")"; }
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
check "root folder is open" "755"     "$(run -u nobody $IMG stat -c %a /)"
check "host name"         "box"       "$(run --hostname box $IMG hostname)"
check "domain name"       "box.foo.com box foo.com" "$(run --hostname box --domainname foo.com $IMG sh -c 'echo $(hostname -f; hostname; cat /proc/sys/kernel/domainname)')"
check "entrypoint"        "a b"       "$(run --entrypoint echo $IMG a b)"
run $IMG nosuchprogram >/dev/null 2>&1; check "missing program" 127 $?
check "terminal"          "/dev/"     "$(script -qec "timeout --foreground -k 1 $((10*SLOW)) docker run --rm --network none -it $IMG sh -c 'test -t 0 && echo /dev/'" /dev/null </dev/null | tr -d '\r\n\0' | sed 's/^^@//')"

check "right processor"   "$(uname -m)" "$(run $IMG cat /etc/apk/arch)"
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
check "volumes wait for the disk" "0" "$(run -v e2evol:/v $IMG grep -c volatile /proc/mounts)"
check "memory limit"      "killed"    "$(run -m 20m $IMG sh -c 'head -c 60000000 /dev/zero | tail >/dev/null; [ $? -ne 0 ] && echo killed' 2>/dev/null)"
for o in "--pid host" "--log-opt max-size=1m" "--device /dev/fuse" "--security-opt systempaths=unconfined" "--sysctl kernel.shmmax=1 --tmpfs /x:foo"; do run $o $IMG true >/dev/null 2>&1; check "refused: $o" 125 $?; done
check "limits"            "50000 100000 0-0 31457280 1000 2000" "$(docker rm -f e2e >/dev/null 2>&1; t docker run -d --name e2e --network none --cpus .5 --cpuset-cpus 0-0 -m 20m --memory-swap 50m --ulimit nofile=1000:2000 $IMG sleep 9 >/dev/null; cat /sys/fs/cgroup/capillary-$(docker inspect -f '{{.Id}}' e2e)/{cpu.max,cpuset.cpus,memory.swap.max} | sed 's/^0$/0-0/' | xargs) $(t docker exec e2e sh -c 'ulimit -n; ulimit -Hn' | xargs)"
check "memory folders"    "noexec,relatime,size=1024k,mode=700 exec 2048" "$(run --shm-size 2m --tmpfs /run/a:size=1m,mode=700 --mount type=tmpfs,dst=/b --tmpfs /c:exec $IMG sh -c 'mount | sed -n "s/.* .run.a .*nodev,\(.*\)).*/\1/p"; cp /bin/busybox /c/echo; /c/echo exec; df -k /dev/shm | awk "NR > 1 {print \$2}"' | xargs)"
check "capabilities"      "0000000000000400 000001ffffdfffff" "$(cap() { run "$@" $IMG awk '/CapEff/ {print $2}' /proc/self/status; }; echo $(cap --cap-drop ALL --cap-add NET_BIND_SERVICE; cap --cap-add ALL --cap-drop cap_sys_admin))"
check "low ports for everyone" "ok"       "$(run -u nobody $IMG sh -c 'nc -l -p 80 2>/dev/null & sleep .2; kill $! && echo ok')"
run --init $IMG sh -c 'exit 7'; check "init: exit code" 7 $?
run --init $IMG nosuchprogram >/dev/null 2>&1; check "init: missing program" 127 $?
t docker rm -f e2e >/dev/null; t docker run -d --name e2e --network none --init $IMG sh -c 'trap "echo bye; exit 3" TERM; (true &); while :; do sleep .1; done' >/dev/null; nap .3
check "init: no dead processes" "0"       "$(t docker exec e2e ps -o stat | grep -c Z)"
t docker exec e2e cat /proc/1/exe >/dev/null 2>&1; check "init: engine cannot be opened" 1 $?
t docker stop e2e >/dev/null;  check "init: signals are passed on" "bye 3" "$(docker logs e2e) $(docker inspect -f '{{.State.ExitCode}}' e2e)"

docker rm -f e2e >/dev/null 2>&1
t docker run -d --name e2e --network none $IMG sh -c 'echo one; echo two; trap "exit 0" TERM; while :; do sleep 0.1; done' >/dev/null 2>&1
nap 0.3
check "ps"                "e2e"       "$(docker ps --format '{{.Names}}' | grep -x e2e)"
check "logs"              "one two"   "$(docker logs e2e | xargs)"
check "logs --tail"       "two"       "$(docker logs --tail 1 e2e)"
check "logs --until refused" "1"      "$(docker logs --until 2020-01-01T00:00:00Z e2e 2>&1 | grep -c 'does not support logs --until')"
check "exec"              "in 1"      "$(t docker exec e2e sh -c 'echo in $(cat /proc/1/comm | wc -l)')"
t docker exec e2e sh -c 'exit 5'; check "exec exit code" 5 $?
t docker exec -d e2e sh -c 'head -c 200000 /dev/zero; echo done > /d'; nap .2; check "exec -d" "done" "$(t docker exec e2e cat /d)"
check "exec stdin"        "zz"        "$(echo zz | t docker exec -i e2e cat)"
check "exec cannot mount" "denied"    "$(t docker exec e2e sh -c 'mount -t tmpfs x /mnt 2>/dev/null || echo denied')"
s=$(date +%s); t docker stop e2e >/dev/null; check "stop is quick" "1" "$(( $(date +%s)-s < (SLOW > 1 ? 9 : 3) ))"
check "ps shows exit"     "exited 0"  "$(docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' e2e)"
t docker start e2e >/dev/null; check "start again" "running" "$(docker inspect -f '{{.State.Status}}' e2e)"
left() { ls /var/lib/capillary/execs | wc -l; }
had=$(left); touch -d '2 minutes ago' /var/lib/capillary/execs/*.exit; t docker exec -e A=secret e2e true; check "old exec files go" "1 1" "$((had > 2)) $(($(left) <= 3))"
t docker rm -f e2e >/dev/null; check "rm" "" "$(docker ps -a --format '{{.Names}}' | grep -x e2e)"
check "rm takes the exec files" "0"   "$(grep -ls secret /var/lib/capillary/execs/* | wc -l)"

out=$(for i in $(seq 20); do run $IMG echo $i & done; wait); check "20 at once" "210" "$(echo "$out" | awk '{s+=$1} END {print s}')"
check "bad digest name refused" "1" "$(t docker pull "mirror.gcr.io/library/alpine:nope-$$" >/dev/null 2>&1; echo $?)"
docker image inspect $BIG >/dev/null 2>&1 || timeout -k 1 $((120*SLOW)) docker pull -q $BIG >/dev/null
check "image with large layers" "3.12" "$(run $BIG python -c 'import ssl, sqlite3, sys; print("%d.%d" % sys.version_info[:2])')"
DEV=${DEV:-mirror.gcr.io/library/oraclelinux:9-slim} # its layer has device files
docker image inspect $DEV >/dev/null 2>&1 || timeout -k 1 $((120*SLOW)) docker pull -q $DEV >/dev/null
check "image with device files" "9 bash"  "$(echo $(run $DEV sh -c '. /etc/os-release; echo ${VERSION_ID%.*}; rpm -q --qf "%{NAME}" bash'))"
check "device files left out" "0"         "$(find /var/lib/capillary/layers/*/dev -type b -o -type c -o -type p 2>/dev/null | wc -l)"
# Networking
n() { t docker run --rm "$@"; }
code() { curl -s --noproxy '*' -m $((5*SLOW)) -o /dev/null -w '%{http_code}' "$@"; }
up() { for _ in $(seq 100); do [ "$(code "$1")" == 200 ] && return; nap .1; done; } # waits for a server to answer
SRV='mkdir /w; cd /w; echo page > index.html; head -c 20000000 /dev/zero > big; exec python -m http.server 80'
t docker run -d --name e2e-one --label a=1 $IMG sleep 300 >/dev/null; t docker run -d --name e2e-two --label a=2 $IMG true >/dev/null; nap .2
names() { docker ps -a --format '{{.Names}}' "$@" | sort | xargs; }
check "filter by name"       "e2e-one"   "$(names -f name=one)"
check "filter without match" ""          "$(names -f name=zzz)"
check "filter by exact name" "e2e-two"   "$(names -f 'name=^/e2e-two$')"
check "filter by label"      "e2e-two"   "$(names -f label=a=2)"
check "filter by status"     "e2e-two"   "$(names -f status=exited)"
check "filter by image"      "e2e-one e2e-two" "$(names -f ancestor=$IMG)"
check "filter by missing network" "0"    "$(docker ps -q -f network=nosuchnet | wc -l; [ ${PIPESTATUS[0]} == 0 ] || echo failed)"
docker ps -f before=e2e-one >/dev/null 2>&1; check "unknown filter refused" 1 $?
check "ps -n and -l"         "2 e2e-two" "$(docker ps -q -n 2 | wc -l) $(docker ps -l --format '{{.Names}}')"
check "images filter"        "$IMG"      "$(docker images --format '{{.Repository}}:{{.Tag}}' $IMG)"
check "images without match" ""          "$(docker images -q nosuchimage)"
t docker rm -f e2e-one e2e-two >/dev/null
for o in "-v e2evol:/x:odd" "--platform linux/s390x" "--mount type=bind,src=$d/none,dst=/x"; do run $o $IMG true >/dev/null 2>&1; check "refused: $o" 125 $?; done
check "missing folder is not made" "1"   "$([ -e "$d/none" ]; echo $?)"
[ "$(uname -m)" != aarch64 ] || check "platform with v8" "ok" "$(run --platform linux/arm64/v8 $IMG echo ok)"
check "own address"          "10.213."   "$(n $IMG hostname -i | grep -o '^10\.213\.')"
check "none stays offline"   "lo"        "$(run $IMG ls /sys/class/net | xargs)"
t docker run -d --name e2e -p 18080:80 -p 127.0.0.1::80 $BIG sh -c "$SRV" >/dev/null; up http://127.0.0.1:18080/
ip=$(docker inspect -f '{{.NetworkSettings.IPAddress}}' e2e); free=$(docker port e2e 80 | sed -n 's/^127.0.0.1://p')
check "published port"       "page"      "$(curl -s --noproxy '*' -m $((5*SLOW)) http://127.0.0.1:18080/)"
check "free port chosen"     "200"       "$(code http://127.0.0.1:$free/)"
check "port in ps"           "1"         "$(docker ps --format '{{.Ports}}' | grep -c '0.0.0.0:18080->80/tcp')"
check "large download"       "20000000"  "$(curl -s --noproxy '*' -m $((10*SLOW)) http://127.0.0.1:18080/big | wc -c)"
check "50 at once"           "50"        "$(for i in $(seq 50); do curl -s --noproxy '*' -m $((10*SLOW)) http://127.0.0.1:18080/ & done | grep -c page)"
check "container to container" "page"    "$(n $IMG wget -qO- -T $((5*SLOW)) http://$ip/)"
check "taken port refused"   "125 1"     "$(o=$(n -p 18080:80 $IMG true 2>&1); echo $? $(echo "$o" | grep -c 'port is already allocated'))"
check "UDP refused"          "1"         "$(n -p 18081:80/udp $IMG true 2>&1 | grep -c 'only publish TCP')"
t docker restart -t 1 e2e >/dev/null; up http://127.0.0.1:18080/; check "port after restart" "200" "$(code http://127.0.0.1:18080/)"
check "10 quick restarts"    "10"        "$(for i in $(seq 10); do t docker restart -t 0 e2e; done 2>/dev/null | grep -cx e2e)"
t docker rm -f e2e >/dev/null; check "port reused at once" "ok" "$(n -p 18080:80 $IMG echo ok)"
check "nothing answers after rm" "000"   "$(code http://127.0.0.1:18080/)"
t docker run -d --name e2e -p 18080:9 $IMG sh -c 'nc -l -p 9 | wc -c; sleep 99' >/dev/null; nap .5
head -c 3000000 /dev/zero | timeout $((5*SLOW)) python3 -c 'import socket,sys; s=socket.create_connection(("127.0.0.1",18080)); s.sendall(sys.stdin.buffer.read()); s.shutdown(1); s.recv(1)'
check "upload with early end" "3000000"  "$(docker logs e2e)"
t docker rm -f e2e >/dev/null
if command -v ip >/dev/null; then # A second network stands in for the outside world.
  ip netns add cape2e; ip link add capw0 type veth peer name capw1 netns cape2e; ip addr add 198.18.7.1/24 dev capw0; ip link set capw0 up
  ip -n cape2e addr add 198.18.7.2/24 dev capw1; ip -n cape2e link set capw1 up; ip -n cape2e route add 10.213.0.0/16 via 198.18.7.1
  ip netns exec cape2e python3 -I -m http.server 9000 --bind 198.18.7.2 >/dev/null 2>&1 & world=$!
  t docker run -d --name e2e -p 18080:80 $BIG sh -c "$SRV" >/dev/null; up http://127.0.0.1:18080/; ip=$(docker inspect -f '{{.NetworkSettings.IPAddress}}' e2e)
  check "reaches the outside" "1"        "$(n $IMG wget -qO- -T $((5*SLOW)) http://198.18.7.2:9000/ | grep -ci '<!doctype')"
  check "published to the outside" "200" "$(ip netns exec cape2e curl -s -m $((5*SLOW)) -o /dev/null -w '%{http_code}' http://198.18.7.1:18080/)"
  check "unpublished stays closed" "000" "$(ip netns exec cape2e curl -s -m $((2*SLOW)) -o /dev/null -w '%{http_code}' http://$ip/)"
  kill $world; wait $world 2>/dev/null; t docker rm -f e2e >/dev/null; ip link del capw0; ip netns del cape2e
fi

# Networks
docker rm -f e2e-1 e2e-2 e2e-3 e2e-4 >/dev/null 2>&1; docker network rm e2e-a e2e-b >/dev/null 2>&1
nets() { docker network ls --format '{{.Name}}' "$@" | sort | xargs; }
addr() { docker inspect -f "{{(index .NetworkSettings.Networks \"$2\").IPAddress}}" "$1"; }
ask() { t docker exec "$1" getent ahostsv4 "$2" | awk '/STREAM/ {print $1}' | sort | xargs; } # container and name
reach() { t docker exec "$1" ping -c1 -W"$3" "$2" >/dev/null 2>&1 && echo open || echo closed; }
docker network create e2e-a >/dev/null; docker network create --internal --subnet 10.99.1.0/24 --label k=v e2e-b >/dev/null
check "networks"             "bridge e2e-a e2e-b host none" "$(nets)"
check "network filters"      "e2e-b e2e-a e2e-a e2e-b bridge host none" "$(echo $(nets -f label=k=v) $(nets -f 'name=^e2e-a$') $(nets -f type=custom) $(nets -f type=builtin))"
check "network inspect"      "10.99.1.0/24 10.99.1.1 true v bridge" "$(docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{.Gateway}}{{end}} {{.Internal}} {{.Labels.k}} {{.Driver}}' e2e-b)"
for o in "-d overlay" --ipv6 "-o a=b" "--subnet 10.99.1.128/25" "--subnet 10.99.2.1/24" "--ip-range 10.9.0.0/25 --subnet 10.9.0.0/24"; do docker network create $o e2e-c >/dev/null 2>&1; check "refused: network $o" 1 $?; done
check "attachable"           "true"      "$(docker network create --attachable e2e-c >/dev/null; docker network inspect -f '{{.Attachable}}' e2e-c; docker network rm e2e-c >/dev/null)"
ip link add capd0 type dummy; ip addr add 10.214.77.1/16 dev capd0; ip link set capd0 up
check "host routes are avoided" "192.168." "$(docker network create e2e-c >/dev/null; docker network inspect -f '{{(index .IPAM.Config 0).Subnet}}' e2e-c | grep -o '^192\.168\.'; docker network rm e2e-c >/dev/null)"
ip link del capd0
check "built-in networks stay" "1 1 1"   "$(for i in bridge host none; do docker network rm $i >/dev/null 2>&1; echo $?; done | xargs)"
t docker run -d --name e2e-1 --network e2e-a --network-alias twin $IMG sleep 300 >/dev/null
t docker run -d --name e2e-2 --network e2e-a --network-alias twin --add-host far:10.1.2.3 --add-host up:host-gateway -p 127.0.0.1:18080:80 $BIG sh -c "$SRV" >/dev/null
t docker run -d --name e2e-3 --network e2e-b --ip 10.99.1.77 $IMG sleep 300 >/dev/null
one=$(addr e2e-1 e2e-a); two=$(addr e2e-2 e2e-a)
check "names"                "$two $two $one" "$(ask e2e-1 e2e-2) $(ask e2e-1 "$(docker ps -qf name=e2e-2)") $(ask e2e-2 E2E-1.e2e-a)"
check "one alias for two"    "$(printf '%s\n' $one $two | sort | xargs)" "$(ask e2e-1 twin)"
check "reverse lookup"       "e2e-2.e2e-a" "$(t docker exec e2e-1 nslookup $two | sed -n 's/.*name = //p')"
check "extra hosts"          "10.1.2.3 $(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' e2e-a)" "$(ask e2e-2 far) $(ask e2e-2 up)"
check "fixed address"        "10.99.1.77 refused" "$(addr e2e-3 e2e-b) $(n --network e2e-b --ip 10.99.1.77 $IMG true 2>&1 | grep -q 'already in use' && echo refused)"
check "outside names"        "yes no"    "$(for c in e2e-1 e2e-3; do [ "$(ask $c mirror.gcr.io)" ] && echo yes || echo no; done | xargs)"
up http://127.0.0.1:18080/;  check "port on a network" "page" "$(curl -s --noproxy '*' -m $((5*SLOW)) http://127.0.0.1:18080/)"
check "networks are apart"   "open closed closed" "$(reach e2e-1 $two $((5*SLOW))) $(reach e2e-1 10.99.1.77 1) $(reach e2e-3 $one 1)"
check "names are apart"      ""          "$(ask e2e-1 e2e-3)"
out=$(t docker run -d --name e2e-4 --network e2e-b -p 127.0.0.1:18081:80 $BIG python -m http.server 80 2>&1 >/dev/null); nap .5
check "internal publishes nothing" "1 000" "$(echo "$out" | grep -c 'ignored with an internal network') $(docker port e2e-4)$(code http://127.0.0.1:18081/)"
t docker rm -f e2e-4 >/dev/null
# One container keeps far more connections to the name server than it may
t docker run -d --name e2e-4 --network e2e-a -u nobody $BIG python -c '
import socket, threading, time
def hold():
    while True:
        try: s = socket.create_connection(("127.0.0.11", 53)); s.recv(1); s.close()
        except OSError: time.sleep(.05)
for _ in range(400): threading.Thread(target=hold).start()' >/dev/null; nap 1.5
check "one cannot block the names of others" "10.99.1.77 10.99.1.77 10.99.1.77" "$(for i in 1 2 3; do timeout $((2*SLOW)) docker exec e2e-3 getent hosts e2e-3.e2e-b | cut -d' ' -f1; done | xargs)"
t docker rm -f e2e-4 >/dev/null
check "internal has no way out" "0"      "$(t docker exec e2e-3 ip route | grep -c default)"
docker network connect --alias late e2e-b e2e-1
check "connect while running" "10.99.1.77 $(addr e2e-1 e2e-b) open" "$(ask e2e-1 e2e-3) $(ask e2e-3 late) $(reach e2e-3 late $((5*SLOW)))"
check "network in use is kept" "1 e2e-1 e2e-3" "$(docker network rm e2e-b >/dev/null 2>&1; echo $? $(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' e2e-b | xargs -n1 | sort))"
docker network disconnect e2e-a e2e-1
check "disconnect"           "e2e-b 0"   "$(docker ps -f name=e2e-1 --format '{{.Networks}}') $(t docker exec e2e-1 ip route | grep -c default)"
docker network connect e2e-a e2e-1; t docker rm -f e2e-2 >/dev/null
check "names follow"         "$(addr e2e-1 e2e-a) none" "$(n --network e2e-a $IMG sh -c 'echo $(getent hosts e2e-1 | cut -d" " -f1) $(getent hosts twin || echo none)')"
check "shared network"       "$(addr e2e-1 e2e-b)" "$(n --network container:e2e-3 $IMG sh -c 'getent hosts late | cut -d" " -f1')"
t docker create --name e2e-2 --network e2e-a $IMG sleep 300 >/dev/null; docker network connect --alias early e2e-b e2e-2; t docker start e2e-2 >/dev/null
check "connect before start" "$(addr e2e-2 e2e-b)" "$(ask e2e-3 early)"
id=$(docker network inspect -f '{{.Id}}' e2e-b)
check "networks in inspect and ps" "$id e2e-a 1" "$(docker inspect -f '{{(index .NetworkSettings.Networks "e2e-b").NetworkID}} {{.HostConfig.NetworkMode}}' e2e-2) $(curl -s --unix-socket /run/capillary.sock http://x/containers/json | grep -c "\"NetworkID\":\"$id\"")"
docker rename e2e-2 e2e-4;   check "rename"  "$(addr e2e-4 e2e-b)" "$(ask e2e-1 e2e-4)"
t docker rm -f e2e-1 e2e-3 e2e-4 >/dev/null
# A connection to the name server that outlives its container must not hold up the next start
t docker run -d --name e2e-1 --network e2e-a $IMG sleep 300 >/dev/null
t docker run -d --name e2e-2 --network container:e2e-1 $BIG python -c 'import socket, time; s = socket.create_connection(("127.0.0.11", 53)); time.sleep(300)' >/dev/null; nap .5
t docker rm -f e2e-1 >/dev/null; s=$(date +%s)
check "start after the last named one" "ok 1" "$(n --network e2e-a $IMG echo ok) $(( $(date +%s)-s < 2*SLOW ))"
t docker rm -f e2e-2 >/dev/null
# The first containers on networks, all at once: the name server starts while others are half ready
check "names right after a start" "20" "$(for i in 1 2 3 4; do for j in 1 2 3 4 5; do n --network e2e-a $IMG sh -c 'nslookup -timeout=2 $(hostname) | grep -c "^Address: *10"' 2>/dev/null & done; wait; done | grep -c 1)"
if docker compose version >/dev/null 2>&1; then
  c=$(mktemp -d) || exit 1
  cat >"$c/compose.yaml" <<EOF
services:
  web: {image: "$IMG", command: sleep 300, networks: [front, back], depends_on: [db], links: ["db:database"]}
  db: {image: "$IMG", command: sleep 300, networks: {back: {aliases: [store]}}}
  side: {image: "$IMG", command: sleep 300, network_mode: "service:db"}
networks: {front: {}, back: {internal: true}}
EOF
  dc() { t docker compose --project-directory "$c" -p e2ec "$@" 2>/dev/null; }
  look() { dc exec -T $1 getent ahostsv4 $2 | grep -c STREAM; }
  dc up -d; check "compose up" "3"       "$(dc ps -q | wc -l)"
  check "compose names"      "1 1 1 1"   "$(echo $(look web db) $(look web store) $(look web database) $(look side web))"
  was=$(dc ps -q | sort); dc up -d; check "compose keeps what fits" "$was" "$(dc ps -q | sort)"
  sed -i '/web:/s/300/301/' "$c/compose.yaml"; dc up -d -t 0
  check "compose replaces one" "1 e2ec-web-1" "$(comm -13 <(echo "$was") <(dc ps -q | sort) | wc -l) $(dc ps --format '{{.Name}}' web)"
  dc down -t 0; check "compose down" "0 0" "$? $(docker ps -aq -f name=e2ec | wc -l)"
  rm -rf "${c:?}"
  dk() { t docker "$@"; }; dc() { timeout $((300*SLOW)) docker compose "$@"; }; WEB=18082
  . tests/compose.sh
else echo "skipped: the docker compose plugin is not installed"; fi
check "network prune"        "bridge host none" "$(docker network prune -f >/dev/null; nets)"
check "bridges and rules are gone" "0 0" "$(ls /sys/class/net | grep -c '^capn-') $( (iptables -S; iptables -t nat -S) | grep -c 'capn-')"

# Life cycle
up_() { t docker run -d --network none "$@" >/dev/null; }
is() { docker inspect -f "$1" "$2"; }
until_() { for _ in $(seq 100); do [ "$(is "$1" "$2")" == "$3" ] && break; nap .05; done; is "$1" "$2"; } # waits for a value
docker events -f container=e2e --format '{{.Action}}' >/tmp/e2e-events & ev=$!
H='--health-interval 100ms --health-timeout 300ms --health-retries 2'; L='while :; do sleep .1; done'
up_ --name patient --stop-timeout -1 $IMG sh -c "trap 'sleep 11; exit 5' TERM; $L"; nap .2; docker stop patient >/dev/null & patient=$!
up_ --name e2e --health-cmd 'echo looked; test -f /ok' $H $IMG sh -c "$L"
check "health is starting"   "starting (health: starting)" "$(is '{{.State.Health.Status}}' e2e) $(docker ps -f name=e2e --format '{{.Status}}' | grep -o '(.*')"
check "failed checks"        "unhealthy" "$(until_ '{{.State.Health.Status}}' e2e unhealthy)"
check "health log"           "1 looked"  "$(is '{{(index .State.Health.Log 0).ExitCode}} {{(index .State.Health.Log 0).Output}}' e2e | xargs)"
t docker exec e2e touch /ok
check "healthy again"        "healthy 0" "$(until_ '{{.State.Health.Status}} {{.State.Health.FailingStreak}}' e2e 'healthy 0')"
check "health filter"        "e2e (healthy)" "$(docker ps -f health=healthy --format '{{.Names}} {{.Status}}' | sed 's/ Up.*(/ (/')"
t docker pause e2e >/dev/null;  check "pause" "paused true 1" "$(is '{{.State.Status}} {{.State.Paused}}' e2e) $(t docker exec e2e true 2>/dev/null; echo $?)"
t docker unpause e2e >/dev/null; r=/var/lib/capillary/containers/$(is '{{.Id}}' e2e)/ready; mv $r $r.off
check "exec waits for the start" "1"     "$(t docker exec e2e true 2>&1 | grep -c 'starting or stopping')"; mv $r.off $r
check "unpause" "running ok" "$(is '{{.State.Status}}' e2e) $(t docker exec e2e echo ok)"
t docker rename e2e e2e-new; check "rename" "/e2e-new 1" "$(is '{{.Name}}' e2e-new) $(docker inspect e2e >/dev/null 2>&1; echo $?)"
t docker rename e2e-new e2e; t docker rm -f e2e >/dev/null
nap .1; kill $ev; wait $ev 2>/dev/null
check "events"               "create start health_status: unhealthy health_status: healthy pause unpause rename die destroy" "$(grep -v '^exec\|^kill' /tmp/e2e-events | xargs)"; rm -f /tmp/e2e-events
up_ --name e2e --health-cmd 'sleep 76 & sleep 77' $H $IMG sh -c "$L"
check "hanging check is ended" "-1 true" "$(until_ '{{len .State.Health.Log}}' e2e 2 >/dev/null; is '{{(index .State.Health.Log 0).ExitCode}}' e2e) $([ "$(pgrep -cf '^sleep 7[67]')" -le 2 ] && echo true)"
t docker rm -f e2e >/dev/null
check "restart on failure"   "2 exited 4" "$(up_ --name e2e --restart on-failure:2 $IMG sh -c 'echo ran; exit 4'; docker wait e2e >/dev/null; is '{{.RestartCount}} {{.State.Status}} {{.State.ExitCode}}' e2e)"
check "every run is logged"  "3 1"       "$(docker logs e2e | wc -l) $(docker logs --since "$(is '{{.State.StartedAt}}' e2e)" e2e | tail -1 | wc -l)"
t docker update --restart always e2e >/dev/null; t docker start e2e >/dev/null
check "update --restart"     "always restarting" "$(is '{{.HostConfig.RestartPolicy.Name}}' e2e) $(until_ '{{.State.Status}}' e2e restarting)"
for o in --memory --pids-limit; do t docker update $o 0 e2e >/dev/null 2>&1; check "update refuses $o 0" "1 always" "$? $(is '{{.HostConfig.RestartPolicy.Name}}' e2e)"; done
t docker rm e2e >/dev/null 2>&1; c=$?; t docker stop e2e >/dev/null; nap .5
check "stop ends the restarts" "1 exited" "$c $(is '{{.State.Status}}' e2e)"; t docker rm e2e >/dev/null
u() { curl -s -o /dev/null -w '%{http_code}' -m 10 --unix-socket /run/capillary.sock -H 'Content-Type: application/json' "$@"; }
check "--rm with --restart refused" "400" "$(u -d "{\"Image\":\"$IMG\",\"HostConfig\":{\"AutoRemove\":true,\"RestartPolicy\":{\"Name\":\"always\"}}}" http://x/containers/create)"
for o in "--memory 9m" "--cpus 1"; do t docker create --name e2e $IMG >/dev/null; t docker update $o e2e >/dev/null 2>&1; check "update refuses $o" 1 $?; t docker rm e2e >/dev/null; done
up_ --name e2e --stop-signal USR1 --stop-timeout 1 $IMG sh -c "trap 'exit 9' USR1; $L"; nap .2
docker wait e2e >/tmp/e2e-wait & w=$!; nap .1; t docker restart e2e >/dev/null; wait $w
check "wait sees a quick restart" "9 running" "$(cat /tmp/e2e-wait) $(is '{{.State.Status}}' e2e)"; rm -f /tmp/e2e-wait; nap .2
t docker stop e2e >/dev/null;  check "stop signal" "9 USR1 1" "$(is '{{.State.ExitCode}} {{.Config.StopSignal}} {{.Config.StopTimeout}}' e2e)"
t docker start -a e2e & w=$!; nap .4; t docker kill -s USR1 e2e >/dev/null; wait $w; check "start -a" 9 $?
t docker rm e2e >/dev/null
check "no signal is ignored" "0000000000000000" "$(run $IMG awk '/^SigIgn/ {print $2}' /proc/self/status)"
up_ --name e2e --restart always $IMG sh -c "trap 'exit 6' INT; $L"; nap .2; t docker kill -s INT e2e >/dev/null; nap .5
check "kill ends the restarts" "exited 6 0" "$(is '{{.State.Status}} {{.State.ExitCode}} {{.RestartCount}}' e2e)"; t docker rm -f e2e >/dev/null
up_ --name e2e --privileged $IMG unshare -pf sh -c 'while :; do echo >>/x; sleep .05; done'; nap .2; t docker pause e2e >/dev/null
x=/proc/$(is '{{.State.Pid}}' e2e)/root/x; a=$(stat -c %s $x); nap .4; check "pause reaches nested namespaces" "$a" "$(stat -c %s $x)"; t docker rm -f e2e >/dev/null
t docker run -d --rm --name e2e --network none $IMG sh -c "$L" >/dev/null; t docker restart -s BOGUS e2e >/dev/null 2>&1; t docker kill e2e >/dev/null; nap .5
check "failed restart keeps --rm" "0"    "$(docker ps -aq -f name=e2e | wc -l)"; t docker rm -f e2e >/dev/null 2>&1
t docker run -d --rm --name e2e --network none $IMG sh -c "echo run >>/f; $L" >/dev/null; nap .2; t docker restart -t 0 e2e >/dev/null; nap .2
check "restart keeps a --rm container" "running run run" "$(is '{{.State.Status}}' e2e) $(t docker exec e2e cat /f | xargs)"
check "wait for removal"     "137"       "$(curl -s -m $((10*SLOW)) --unix-socket /run/capillary.sock -X POST 'http://x/containers/e2e/wait?condition=removed' | grep -o '[0-9]*' & nap .2; docker kill e2e >/dev/null; wait)"
check "removed after its end" "0"        "$(docker ps -aq -f name=e2e | wc -l)"
wait $patient; check "stop without a time limit" "5 -1" "$(is '{{.State.ExitCode}} {{.Config.StopTimeout}}' patient)"; t docker rm patient >/dev/null
check "past events"          "start"     "$(docker events --since $((SLOW*10))s --until 0s -f event=start -f container=e2e --format '{{.Action}}' | head -1)"
check "nothing is left planned" "0"      "$(nap .3; ls /var/lib/capillary/due | wc -l)"

# Image builds
export DOCKER_BUILDKIT=0
d=$(mktemp -d) || exit 1; trap 'rm -rf "${d:?}"' EXIT
b() { t docker build "$@" 2>&1; }
file() { printf "FROM $IMG\n$1\n" > "$d/Dockerfile"; }
mkdir -p "$d/app/sub"; echo hello >"$d/app/a.txt"; echo two >"$d/app/sub/b.txt"; ln -s a.txt "$d/app/link"; chmod 755 "$d/app/sub/b.txt"
echo one >"$d/1.conf"; echo two >"$d/2.conf"; echo s >"$d/secret"; echo secret >"$d/.dockerignore"; echo k >"$d/.wh.keep"
cat >"$d/Dockerfile" <<'EOF'
# a comment
ARG BASE=none
FROM $BASE AS first
ENV GREETING="hi there" \
    OTHER=${UNSET:-fallback}
ARG WHO=nobody
WORKDIR /srv/app
COPY app .
RUN echo "$GREETING $WHO $OTHER" > out && \
    # a comment inside
    rm -f /etc/motd && adduser -D bob
COPY --chown=bob:bob --chmod=640 *.conf /cfg/
FROM scratch AS second
COPY --from=first /srv/app/out /out
FROM first
COPY --from=second /out /final
COPY .wh.keep /
USER bob
LABEL k=v
EXPOSE 7000
ENTRYPOINT ["cat"]
CMD ["/final"]
EOF
B="--build-arg BASE=$IMG --build-arg WHO=me -t capillary-e2e $d"
out=$(b --no-cache $B); check "build" "Successfully tagged capillary-e2e:latest" "$(echo "$out" | tail -1)"
b $B >/dev/null
check "built image runs"     "hi there me fallback" "$(run capillary-e2e)"
check "build cache"          "6"         "$(b $B | grep -c 'Using cache')"
echo changed >"$d/app/a.txt"; date +%s%N >"$d/app/unique"
# Only the copy whose input came out the same may be reused.
check "changed file rebuilds" "1"        "$(b $B | grep -c 'Using cache')"
r() { run --entrypoint sh capillary-e2e -c "$1"; }
check "copied files"         "changed 755 changed" "$(r 'cd /srv/app; echo $(cat a.txt; stat -c %a sub/b.txt; cat link)')"
check "copy owner and mode"  "bob 640 2" "$(r 'echo $(stat -c "%U %a" /cfg/1.conf; ls /cfg | wc -l)')"
check "deleted file is gone" "gone"      "$(r 'test -e /etc/motd || echo gone')"
check "copied odd name"      "k"         "$(r 'cat /.wh.keep')"
t docker run -d -P --name e2e --entrypoint sleep capillary-e2e 99 >/dev/null; check "publish all" "7000/tcp" "$(docker port e2e | cut -d' ' -f1)"; t docker rm -f e2e >/dev/null
check "build user"           "bob"       "$(r 'id -un')"
file 'WORKDIR /srv/w\nCOPY 1.conf /srv/w\nCOPY 2.conf /srv\nRUN cat /srv/w/1.conf /srv/2.conf'
check "copy into WORKDIR"     "one two"   "$(b --no-cache "$d" | grep -x 'one\|two' | xargs)"
file 'RUN echo no; exit 9'
check "failed step"          "1 1"       "$(o=$(b "$d"); c=$?; echo $c $(echo "$o" | grep -c 'returned a non-zero code: 9'))"
file 'RUN echo 127.0.0.9 leak >> /etc/hosts\nRUN grep -c leak /etc/hosts || true'
check "hosts file not saved" "0"         "$(b --no-cache "$d" | grep -x '[0-9]')"
file 'COPY ../../../../etc/shadow /x'
check "no copying from outside" "1"      "$(b "$d" | grep -c 'no such file')"
ln -s /etc/hostname "$d/evil"; ln -s /etc "$d/evildir"
file 'COPY evildir/passwd /x\nRUN wc -l < /x'
check "links cannot reach the host" "$(run $IMG sh -c 'wc -l < /etc/passwd')" "$(b --no-cache "$d" | grep -xE '[0-9]+')"
file 'COPY secret /';        check "dockerignore" "1" "$(b "$d" | grep -c 'no such file')"
file 'RUN --mount=type=cache,target=/x true'
check "unsupported is refused" "1"       "$(b "$d" | grep -c 'does not support RUN --mount')"
file 'RUN true'
for o in "--add-host a:1.2.3.4" "--platform linux/s390x" "--ulimit nofile=77" "--cpuset-cpus 0" "--cgroup-parent x" "--cache-from x"; do out=$(b $o "$d"); check "build refused: $o" "1 1" "$? $(echo "$out" | grep -c 'capillary .*support')"; done
check "build --pull"         "1"         "$(b --pull "$d" | grep -c "^Pulling $IMG")"
file 'HEALTHCHECK --interval=1m30s --retries=5 CMD ["true"]\nSTOPSIGNAL SIGQUIT'; b -t capillary-e2e:h "$d" >/dev/null
t docker create --name e2e --health-timeout 2s capillary-e2e:h true >/dev/null
check "HEALTHCHECK and STOPSIGNAL" "[CMD true] 1m30s 2s 5 SIGQUIT" "$(docker inspect -f '{{with .Config.Healthcheck}}{{.Test}} {{.Interval}} {{.Timeout}} {{.Retries}}{{end}} {{.Config.StopSignal}}' e2e)"
t docker rm e2e >/dev/null; t docker rmi capillary-e2e:h >/dev/null
file 'RUN echo aaa\nFROM '"$IMG"'\nRUN <<EOF\necho bbb\nEOF'
check "heredoc is refused"   "1"         "$(b "$d" | grep -c 'does not support heredocs')"
check "heredoc in a later stage" "0"     "$(b --target 0 "$d" >/dev/null; echo $?)"
file 'RUN echo aaa\nFROM '"$IMG"'\nRUN echo bbb'
check "target"               "1 0"       "$(b --no-cache --target 0 "$d" | awk '/^aaa/{a++} /^bbb/{b++} END{print a+0, b+0}')"
id=$(b -q "$d" | tail -1);            check "untagged image runs" "ok" "$(run "$id" echo ok)"
t docker rmi "$id" >/dev/null 2>&1; check "remove untagged" "0" $?
t docker tag capillary-e2e capillary-e2e:two; t docker rmi capillary-e2e >/dev/null
check "tag"                  "hi there me fallback" "$(run capillary-e2e:two)"
t docker rmi capillary-e2e:two >/dev/null
# Volumes
vols() { docker volume ls -q "$@" | grep -vx e2evol | wc -l; }
docker volume rm -f e2e-a e2e-b >/dev/null; had=$(vols)
file 'RUN mkdir -p /data/sub && echo seed > /data/sub/f && chown -R 5:6 /data && chmod 750 /data && ln -s /data /link\nVOLUME ["/data"]'
b -t capillary-e2e:vol "$d" >/dev/null
own='echo $(cat /data/sub/f; stat -c "%u:%g %a" /data; stat -c %u:%g /data/sub/f)'
check "volume create"        "e2e-a k"   "$(docker volume create --label k=v e2e-a) $(docker volume inspect -f '{{range $k, $v := .Labels}}{{$k}}{{end}}' e2e-a)"
check "new volume is filled" "seed 5:6 750 5:6" "$(run -v e2e-a:/data capillary-e2e:vol sh -c "$own")"
run -v e2e-a:/data capillary-e2e:vol sh -c 'echo mine > /data/sub/f'
check "volume is kept"       "mine"      "$(run -v e2e-a:/data capillary-e2e:vol cat /data/sub/f)"
check "filled through a link" "seed"     "$(run -v e2e-b:/link capillary-e2e:vol cat /link/sub/f)"
docker volume rm e2e-b >/dev/null
check "nocopy"               "0"         "$(run -v e2e-b:/data:nocopy capillary-e2e:vol ls /data | wc -l)"
nap .3; check "--rm takes unnamed volumes" "$((had + 2))" "$(run -v /more capillary-e2e:vol true; nap .3; vols)"
t docker run -d --name e2e --network none -v e2e-a:/a:ro -v $d:/more/b -v /more capillary-e2e:vol ls /more/b >/dev/null
check "mounts in inspect"    "volume e2e-a /a false;volume /data true;volume /more true;bind  /more/b true; app" "$(docker inspect -f '{{range .Mounts}}{{.Type}} {{if lt (len .Name) 64}}{{.Name}} {{end}}{{.Destination}} {{.RW}};{{end}}' e2e) $(docker logs e2e | grep -x app)"
docker volume rm e2e-a >/dev/null 2>&1; check "volume in use is kept" "1 $((had + 4))" "$? $(vols)"
t docker rm e2e >/dev/null; check "rm keeps volumes" "$((had + 4))" "$(vols)"
t docker run -d --name e2e --network none -v /more capillary-e2e:vol true >/dev/null; nap .2
t docker rm -v e2e >/dev/null; check "rm -v takes unnamed ones" "$((had + 4))" "$(vols)"
check "filter volumes"       "e2e-a"     "$(docker volume ls -q -f label=k=v -f dangling=true)"
t docker volume prune -f >/dev/null; check "volume prune keeps named ones" "e2e-a e2e-b" "$(echo $(docker volume ls -q -f name=e2e-))"
docker volume rm e2e-a e2e-b >/dev/null; check "volume rm" "0 1" "$? $(docker volume rm e2e-a >/dev/null 2>&1; echo $?)"
docker volume create ../x >/dev/null 2>&1; check "bad volume name refused" 1 $?
for m in "type=volume,src=/etc,dst=/h" "type=bind,src=/var/lib/capillary/volumes/../volumes/a/b,dst=/h"; do run --mount "$m" $IMG true >/dev/null 2>&1; check "refused: $m" 125 $?; done
t docker rmi capillary-e2e:vol >/dev/null
# docker cp, first with a container that has not started and then while it runs
mkdir "$d/cp"; echo in >"$d/cp/f"; ln -s f "$d/cp/l"; chmod 640 "$d/cp/f"; echo evil >"$d/ev"; head -c 5000000 /dev/urandom >"$d/r"
t docker create --name e2e --network none -v e2evol:/v $IMG sh -c 'ln -s / /up; ln -s /etc /abs; ln -s ../../../../etc /rel; mkfifo /tmp/p; sleep 99' >/dev/null
for when in created running; do
  cp_() { t docker cp "$@" 2>/dev/null; }
  cp_ "$d/cp" e2e:/$when; cp_ "$d/r" e2e:/v/r; cp_ e2e:/v/r "$d/r2"; rm -rf "$d/out"; cp_ e2e:/$when "$d/out"
  check "cp both ways ($when)" "in 640 f" "$(echo $(cat "$d/out/f"; stat -c %a "$d/out/f"; readlink "$d/out/l"))"
  check "cp keeps contents ($when)" "same" "$(cmp "$d/r" "$d/r2" && echo same)"
  check "cp to stdout ($when)" "in"      "$(cp_ e2e:/$when/f - | tar xO)"
  o=$(t docker cp e2e:/nope "$d/x" 2>&1); check "cp of a missing file ($when)" "1 1" "$? $(echo "$o" | grep -c 'Could not find')"
  [ $when == created ] && { t docker start e2e >/dev/null; nap .3; }
done
check "cp of everything skips /proc" "0 0" "$(cp_ e2e:/ - >"$d/all.tar"; echo $? $(tar tf "$d/all.tar" 2>/dev/null | grep -c '^/*proc/.'))"
for l in up/etc abs rel; do cp_ "$d/ev" e2e:/$l/e2e-$(basename $l); done
check "cp follows links inside only" "0 3" "$(ls /etc | grep -c '^e2e-') $(t docker exec e2e ls /etc | grep -c '^e2e-')"
python3 -I - "$d" <<'P'
import tarfile, io, sys
def f(t, n, kind=tarfile.REGTYPE, to=''):
    i = tarfile.TarInfo(n); i.type = kind; i.linkname = to; i.size = 4 if kind == tarfile.REGTYPE else 0; t.addfile(i, io.BytesIO(b'evil'))
with tarfile.open(sys.argv[1] + '/evil.tar', 'w') as t: f(t, '../../../../tmp/e2e-1'); f(t, 's', tarfile.SYMTYPE, '/../../../../tmp'); f(t, 's/e2e-2')
with tarfile.open(sys.argv[1] + '/dev.tar', 'w') as t: f(t, 'dev', tarfile.CHRTYPE)
P
cp_ - e2e:/mnt <"$d/evil.tar"
check "cp archive cannot escape" "0 /mnt/tmp/e2e-1 /tmp/e2e-2" "$(ls /tmp | grep -c '^e2e-') $(echo $(t docker exec e2e ls /mnt/tmp/e2e-1 /tmp/e2e-2))"
cp_ - e2e:/mnt <"$d/dev.tar"; check "cp refuses device files" "1" $?
t docker rm -f e2e >/dev/null
t docker create --name e2e --read-only $IMG true >/dev/null; cp_ "$d/ev" e2e:/x; check "cp respects --read-only" "1" $?
t docker rm e2e >/dev/null
# Start and remove a container while a slow client still copies from it, in both orders
for first in start "rm -f"; do
  id=$(t docker create --name e2e --network none $IMG sleep 7654); cp_ "$d/r" e2e:/r
  curl -s -o /dev/null --limit-rate 2M --unix-socket /run/capillary.sock "http://x/containers/e2e/archive?path=/r" & nap .3
  t docker $first e2e >/dev/null 2>&1 & nap .3
  if [ "$first" == start ]; then t docker rm -f e2e >/dev/null; else t docker start e2e >/dev/null 2>&1; fi; code=$?; wait
  check "$first and its opposite during cp" "$([ "$first" == start ] && echo 0 || echo 1) 0 0 0" "$code $(pgrep -fxc 'sleep 7654') $(docker ps -aq | wc -l) $(ls -d /var/lib/capillary/containers/$id 2>/dev/null | wc -l)"
done
rm -rf "$d/cp" "$d/out" "$d"/r "$d"/r2 "$d/ev" "$d"/*.tar
file 'RUN sleep 60';         timeout $((2*SLOW)) docker build "$d" >/dev/null 2>&1; nap .5
check "cancelled build stops" "0 0"      "$(echo $(docker ps -q | wc -l) $(ls /var/lib/capillary/tmp | wc -l))"
head -c 60000000 /dev/urandom >"$d/big"; printf 'FROM scratch\nCOPY big /\n' >"$d/Dockerfile"
check "large context"        "1"         "$(b -t capillary-e2e:big "$d" | grep -c 'Successfully tagged')"
check "large file is intact" "$(sha256sum <"$d/big")" "$(sha256sum <"$(ls -t /var/lib/capillary/layers/*/big | head -1)")"
t docker rmi capillary-e2e:big >/dev/null
head -c 3000 /dev/urandom | curl -s -o /dev/null --unix-socket /run/capillary.sock -X POST -H "Content-Type: application/x-tar" --data-binary @- http://x/build
t docker pull -q mirror.gcr.io/library/busybox:latest >/dev/null; t docker rmi mirror.gcr.io/library/busybox:latest >/dev/null
check "no leftover files"    "0"         "$(ls /var/lib/capillary/tmp | wc -l)"
t docker image prune -f >/dev/null 2>&1
check "clear build cache"    "0 0"       "$(t docker builder prune -af >/dev/null 2>&1; echo $? $(ls /var/lib/capillary/layers/*.built 2>/dev/null | wc -l))"

# Usage
t docker run -d --name e2e -m 100m $IMG sh -c 'while :; do :; done' >/dev/null
check "stats"                "busy 100MiB 1" "$(t docker stats --no-stream --format '{{.CPUPerc}} {{.MemUsage}} {{.PIDs}}' e2e | awk '{print ($1+0 > 30 ? "busy" : $1), $4, $5}')"
check "stats keep coming"    "yes"       "$(curl -s -m $((5*SLOW)) --unix-socket /run/capillary.sock http://x/containers/e2e/stats | awk 'END {print (NR > 1 ? "yes" : NR)}')"
check "stats without names"  "e2e"       "$(timeout $((4*SLOW)) script -qec 'docker stats --format "{{.Name}}"' /dev/null </dev/null 2>/dev/null | grep -ao e2e | head -1)"
t docker rm -f e2e >/dev/null; t docker create --name e2e -v e2evol:/v $IMG true >/dev/null
check "system df"            "0/1 1/$(docker volume ls -q | wc -l)" "$(t docker system df --format '{{.Type}} {{.Active}}/{{.TotalCount}}' | awk '/^Containers|^Local/ {print $NF}' | xargs)"
t docker rm e2e >/dev/null

# Dashboard
W=http://127.0.0.1:${PORT:-7117}; T="X-Capillary-Token: $(cat /var/lib/capillary/token)"
w() { curl -s --noproxy '*' -m $((10*SLOW)) -o /dev/null -w '%{http_code}' "$@"; }
check "dashboard page"       "200"       "$(w $W/)"
check "token needed"         "401"       "$(w $W/containers/json)"
check "wrong token"          "401"       "$(w -H 'X-Capillary-Token: x' $W/containers/json)"
check "token works"          "200"       "$(w -H "$T" $W/containers/json)"
check "other host names refused" "403"   "$(w -H "$T" -H 'Host: evil.example' $W/containers/json)"
check "token file is private" "600"      "$(stat -c %a /var/lib/capillary/token)"
t docker run -d --name e2e --network none $IMG sh -c 'x=$(head -c 30000000 /dev/zero | tr "\0" a); while :; do :; done' >/dev/null; nap 2
check "memory and CPU shown" "yes"       "$(curl -s --noproxy '*' -H "$T" $W/capillary/stats | grep -qE '"mem":[0-9]{8,9},"cpu":[0-9]{2,5}\}' && echo yes)"
t docker rm -f e2e >/dev/null
j() { curl -s --noproxy '*' -m 10 -H "$T" "$W$1" | python3 -I -c "import json,sys; d=json.load(sys.stdin); $2"; }
api() { w -H "$T" -X "$@"; } # method and address; prints the status
check "page allows no other site" "1"    "$(curl -s --noproxy '*' -D - -o /dev/null $W/ | grep -ci "^content-security-policy: default-src 'none'")"
t docker run -d --name e2e -p 127.0.0.1:18080:80 -e 'A=x y' -l k=v -w /tmp -u nobody $IMG sh -c 'echo out; echo err >&2; sleep 2; exit 3' >/dev/null; sleep .3
check "details while running" "running True nobody /tmp v True 10.213. 18080 bridge sh -c" "$(j /containers/e2e/json 'c=d["Config"]; n=d["NetworkSettings"]; print(d["State"]["Status"], d["State"]["Running"], c["User"], c["WorkingDir"], c["Labels"]["k"], "A=x y" in c["Env"], n["IPAddress"][:7], n["Ports"]["80/tcp"][0]["HostPort"], *n["Networks"], d["Path"], d["Args"][0])')"
check "list names the image" "True 18080 80 running" "$(j '/containers/json?all=1' "c=[c for c in d if c['Names']==['/e2e']][0]; p=c['Ports'][0]; print(c['ImageID']=='$(docker image inspect -f '{{.Id}}' $IMG)', p['PublicPort'], p['PrivatePort'], c['State'])")"
check "running one is kept"  "409"       "$(api DELETE $W/containers/e2e)"
check "image in use is kept" "409"       "$(api DELETE $W/images/$IMG)"
docker wait e2e >/dev/null
check "details after exit"   "exited 3 True 18080" "$(j /containers/e2e/json 's=d["State"]; print(s["Status"], s["ExitCode"], "2000" < s["StartedAt"] <= s["FinishedAt"], d["HostConfig"]["PortBindings"]["80/tcp"][0]["HostPort"])')"
out=$(curl -s --noproxy '*' -m 10 -D "$d/h" -H "$T" "$W/containers/e2e/logs?stdout=1&stderr=1&follow=1&tail=1000" | python3 -I -c '
import sys; b=sys.stdin.buffer.read(); o=[]
while b: n=int.from_bytes(b[4:8],"big"); o.append("%d:%s"%(b[0],b[8:8+n].decode().strip())); b=b[8+n:]
print(*sorted(o))')
check "log tells stderr apart" "multiplexed 1:out 2:err" "$(grep -o multiplexed "$d/h") $out"
t docker rm -f e2e >/dev/null; t docker run -d -t --name e2e --network none $IMG echo hi >/dev/null; sleep .3
out=$(curl -s --noproxy '*' -m 10 -D "$d/h" -H "$T" "$W/containers/e2e/logs?stdout=1&stderr=1&tail=1000" | tr -d '\r\n')
check "log of a terminal is raw" "raw hi" "$(grep -o raw "$d/h" | head -1) $out"
t docker rm -f e2e >/dev/null
check "image details"        "linux /bin/sh  True True" "$(j /images/$IMG/json 'c=d["Config"]; print(d["Os"], c["Cmd"][0], c["User"], c["Entrypoint"]==[], c["Env"][0].startswith("PATH="))')"
make() { curl -s --noproxy '*' -m 10 -H "$T" -H 'Content-Type: application/json' -w ' %{http_code}' -d "$1" "$W/containers/create?name=e2e"; }
check "unknown image is a 404" "404"     "$(make '{"Image":"nosuchimage:1"}' | grep -o '[0-9]*$')"
check "failed start is reported" "201 yes 204" "$(echo $(make "{\"Image\":\"$IMG\",\"Cmd\":[\"nosuchprogram\"]}" | grep -o '[0-9]*$') $([ $(api POST $W/containers/e2e/start) -ge 400 ] && echo yes) $(api DELETE "$W/containers/e2e?force=1"))"
pulls() { curl -s --noproxy '*' -m 15 -H "$T" -X POST -w '{"code":%{http_code}}' "$W/images/create?fromImage=$1" | python3 -I -c 'import json,sys; m=[json.loads(l) for l in sys.stdin if l.strip()]; print(m[-1]["code"], "error" in m[-2], m[-2].get("status","")[:6], *sorted({x["status"] for x in m if x.get("id")}))'; }
check "pull counts layers"   "200 False Digest Already exists" "$(pulls "$IMG")"
check "pull error is in the stream" "200 True" "$(pulls 127.0.0.1:1/none:1 | xargs)"
file 'RUN echo e2e-used';   used=$(b -q "$d" | tail -1); t docker run -d --name e2e --network none "$used" true >/dev/null
file 'RUN echo e2e-unused'; odd=$(b -q "$d" | tail -1)
check "clean-up takes unused untagged images" "True False" "$(curl -s --noproxy '*' -m 10 -H "$T" -X POST $W/images/prune | python3 -I -c 'import json,sys; g=[i["Deleted"] for i in json.load(sys.stdin)["ImagesDeleted"]]; print(sys.argv[1] in g, sys.argv[2] in g)' "$odd" "$used")"
check "clean-up keeps the rest" "True True False" "$(j /images/json "i=[x['Id'] for x in d]; print('$used' in i, any('$IMG' in x['RepoTags'] for x in d), '$odd' in i)")"
t docker rm -f e2e >/dev/null; t docker rmi "$used" >/dev/null; t docker builder prune -af >/dev/null 2>&1
check "page is up to date"   ""          "$(cp page.blood "$d/p"; web/embed.sh; cmp page.blood "$d/p" 2>&1)"

nap 0.3; check "nothing left running" "1" "$(pgrep -cx capillary)"
rm -rf "$d"; echo "$pass passed, $fail failed"; [ $fail == 0 ]
