#!/bin/bash
# Checks what happens when the engine stops and starts again. Needs root, the Docker CLI and a running capillary daemon.
# It restarts that daemon with the same arguments, which stops all of its containers. Where systemd runs, it also tries capillary.service,
# under another name.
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
d=$(mktemp -d); trap 'rm -rf "${d:?}"; ip address del 198.18.9.1/32 dev lo 2>/dev/null; groupdel cap-test-group 2>/dev/null; rm -f /run/systemd/system/captest.service' EXIT
! systemctl -q is-active capillary 2>/dev/null || { echo "systemd would start the engine again behind the back of this test: sudo systemctl stop capillary, and start it by hand"; exit 1; }
pid=$(pgrep -xo capillary); mapfile -d '' -t args <"/proc/$pid/cmdline"; cp "/proc/$pid/exe" "$d/capillary"
stop() { kill -"$1" "$pid"; while [ -d "/proc/$pid" ]; do sleep .02; done; } # signal
begin() { (umask 077; exec setsid "$d/capillary" "${args[@]:1}" >>"$d/engine.log" 2>&1 </dev/null) & pid=$!; disown
  for _ in $(seq $((100*SLOW))); do t version >/dev/null 2>&1 && break; sleep .05; done; }
again() { stop "$1"; "${@:2}"; begin; } # signal, and what to do before the next start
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
  check "$sig: both run again"  "e2e e2e-net" "$(until_ "docker ps --filter status=running --format '{{.Names}}' | sort | xargs" 'e2e e2e-net')"
  check "$sig: same network"    "yes" "$([ -n "$(net e2e)" ] && [ "$(net e2e)" == "$(net e2e-net)" ] && echo yes || echo "$(net e2e) and $(net e2e-net)" "$(t exec e2e true 2>&1)")"
  check "$sig: nothing is left of the build" "2 0" "$(docker ps -aq | wc -l) $(ls /var/lib/capillary/tmp | wc -l)"
done
t stop -t 1 e2e-net >/dev/null; again TERM; sleep .5
check "without its network it stays down" "" "$(docker ps -q)"
t rm -f e2e e2e-net >/dev/null

# Containers of an older engine, which kept the output in two plain files and times in seconds
t run -d --init --name e2e --network none --restart unless-stopped "$IMG" sh -c 'i=0; while :; do i=$((i+1)); echo $i; sleep .01; done' >/dev/null
t run --name e2e-old --network none "$IMG" echo new >/dev/null
o=/var/lib/capillary/containers/$(docker inspect -f '{{.Id}}' e2e-old); rm "$o"/log.*; echo "old out" >"$o/stdout.log"; echo "old err" >"$o/stderr.log"; echo 1700000000 >"$o/started"
python3 -I - "$o/spec.json" <<'P'
import json, sys
s = json.load(open(sys.argv[1])); [s.pop(k) for k in ("log", "log_size", "log_files", "log_opts")]; json.dump(s, open(sys.argv[1], "w"))
P
again KILL
check "an older log stays readable" "old out old err 2" "$(t logs e2e-old 2>/dev/null) $(t logs e2e-old 2>&1 >/dev/null) $(t logs -t e2e-old 2>&1 | grep -c "^$(date -u +%Y)")"
check "and goes on"          "old out new 2023" "$(t start -a e2e-old >/dev/null; t logs e2e-old 2>/dev/null | xargs) $(grep -q . "$o/log.1" && date -ud @1700000000 +%Y)"
check "the log survives a killed engine" "whole" "$(sleep .5; t logs e2e | awk '$1 != n + 1 {if ($1 == 1) runs++; else bad = 1} {n = $1} END {print (runs == 1 && !bad ? "whole" : runs " " bad)}')"
t rm -f e2e e2e-old >/dev/null

# A web server without TLS, on an address that is not this computer's own localhost. It looks like a registry that is open to all.
mkdir -p "$d/web/v2"; : >"$d/web/v2/index.html"; ip=198.18.9.1; ip address add $ip/32 dev lo
python3 -I -m http.server -d "$d/web" --bind "$ip" 5031 >/dev/null 2>&1 & web=$!; until_ "curl -s --noproxy '*' -o /dev/null -w '%{http_code}' http://$ip:5031/v2/" 200 >/dev/null
into() { echo x | DOCKER_CONFIG=$d/config t login -u x --password-stdin "$ip:5031" 2>&1 | grep -c -e "$1"; }
check "a registry without TLS is refused" "1" "$(into "--insecure-registry $ip:5031")"
args+=(--insecure-registry "$ip:5031"); again TERM
check "--insecure-registry allows it" "1 1" "$(into Succeeded) $(t info | grep -c "^ *$ip:5031$")"

# The file with settings. A mistake in it stops the start, and says where it is.
bad() { echo "$1" >"$d/bad.json"; "$d/capillary" --check-config --config "$d/bad.json" 2>&1 | grep -c -- "bad.json: .*$2"; }
check "mistakes in the settings" "1 1 1 1 1 1 1 1" "$(bad '{"bip":"1.2.3.4/8"}' 'the setting bip') $(bad '{"dns":"1.1.1.1"}' 'dns needs a list') $(bad '{"dns":["one"]}' 'dns needs IP') $(bad '{"log-driver":"syslog"}' syslog) $(
  bad '{"log-opts":{"max-size":"x"}}' "size: 'x'") $(bad '{"log-opts":{"max-file":3}}' 'max-file needs a text') $(bad '{"insecure-registries":["10.0.0.0/8"]}' 10.0.0.0/8) $(printf '{"dns":[],\n"dashboard" 1}' >"$d/bad.json"; "$d/capillary" --check-config --config "$d/bad.json" 2>&1 | grep -c 'JSON in line 2')"
check "a wrong port"         "1 1 0"     "$(bad '{"domains":70000}' 'domains needs a port') $("$d/capillary" --check-config --domains x 2>&1 | grep -c 'domains needs a port') $("$d/capillary" --check-config --domains off >/dev/null; echo $?)"
check "a mirror without https" "1 0"     "$(echo '{"registry-mirrors":["http://a.lan"]}' >"$d/bad.json"; "$d/capillary" --check-config --config "$d/bad.json" 2>&1 | grep -c 'insecure-registries has to name a.lan') $("$d/capillary" --check-config --config "$d/bad.json" --insecure-registry a.lan >/dev/null; echo $?)"
echo '{"bip":"1.2.3.4/8"}' >"$d/bad.json"
check "they stop the start"  "1 1"       "$("$d/capillary" --config "$d/bad.json" 2>&1 | grep -c bip) $("$d/capillary" --config "$d/bad.json" >/dev/null 2>&1; echo $?)"
echo '{"registry-mirrors":["https://m.example"], "dns":["9.8.7.6"], "dns-search":["my.lan"], "dns-opts":["ndots:3"], "log-driver":"local", "log-opts":{"max-size":"2m","max-file":"3"}, "dashboard":7999, "domains":7998}' >"$d/config.json"
args+=(--config "$d/config.json"); again TERM
check "settings in info"     "local [https://m.example]" "$(t info -f '{{.LoggingDriver}} {{.RegistryConfig.Mirrors}}')"
check "the dashboard's port" "200"       "$(curl -s --noproxy '*' -o /dev/null -w '%{http_code}' http://127.0.0.1:7999/)"
check "the port for names"   "127.0.0.1:7998" "$(ss -Hltn "sport = :7998" | awk '{print $4}')"
sed -i s/7998/7997/ "$d/config.json"; noted=$(cat /run/capillary.domains)
sed -i 's/"domains":7997/"domains":"off"/' "$d/config.json"; again TERM
check "the port that is open" "7998 gone" "$noted $([ -e /run/capillary.domains ] || echo gone)"
check "name servers"         "nameserver 9.8.7.6 options ndots:3 search my.lan" "$(t run --rm "$IMG" cat /etc/resolv.conf | sort | xargs)"
check "a container's own win" "nameserver 9.9.9.9 options ndots:3 search my.lan" "$(t run --rm --dns 9.9.9.9 "$IMG" cat /etc/resolv.conf | sort | xargs)"
log() { t create --name e2e "$@" "$IMG" true >/dev/null; t inspect -f '{{.HostConfig.LogConfig}}' e2e; t rm e2e >/dev/null; }
check "logs"                 "{local map[max-file:3 max-size:2m]} {local map[max-file:1 max-size:2m]} {json-file map[]}" "$(log) $(log --log-opt max-file=1) $(log --log-driver json-file)"
echo '{"dns":["9.8.7.5"]}' >"$d/config.json"
check "a change works at once" "nameserver 9.8.7.5" "$(t run --rm "$IMG" grep nameserver /etc/resolv.conf)"
args=("${args[@]:0:${#args[@]}-2}")

# A group that may use the engine without sudo
as() { local g=--clear-groups; [ -z "$2" ] || g=--groups=$2; setpriv --reuid "$1" --regid "$1" "$g" docker ps -q >/dev/null 2>&1 && echo yes || echo no; }
check "an unknown group"     "1 no"      "$("$d/capillary" --group cap-none 2>&1 | grep -c 'there is no group cap-none') $(as 65534)"
again TERM; check "only root by default" "600 0:0 no" "$(stat -c '%a %u:%g' /run/capillary.sock) $(as 65534)"
groupadd cap-test-group; gid=$(getent group cap-test-group | cut -d: -f3)
args+=(--group cap-test-group); again TERM
check "--group"              "660 0:$gid yes no" "$(stat -c '%a %u:%g' /run/capillary.sock) $(as 65534 "$gid") $(as 65534)"
args=("${args[@]:0:${#args[@]}-2}" --group root); again TERM
check "--group root"         "660 0:0"   "$(stat -c '%a %u:%g' /run/capillary.sock)"
args=("${args[@]:0:${#args[@]}-2}"); again TERM; groupdel cap-test-group

# What the engine says about itself, and to systemd
check "--version and --help" "capillary $(t version -f '{{.Server.Version}}') 0 1 0" "$(echo $("$d/capillary" --version; echo $?)) $(echo $("$d/capillary" --help 2>/dev/null | grep -c -- '^  --config FILE'; echo ${PIPESTATUS[0]}))"
token=$(cat /var/lib/capillary/token)
check "no token in a log"    "1 0"       "$(sort -u "$d/engine.log" | grep -c 'capillary --link') $(grep -c '[0-9a-f]\{64\}' "$d/engine.log")"
check "--link"               "200 1 no"  "$(l=$("$d/capillary" --link); [ "${l#*#token=}" == "$token" ] && curl -s --noproxy '*' -o /dev/null -w '%{http_code}' "${l%#*}") $(
  setpriv --reuid 65534 --clear-groups "$d/capillary" --link >"$d/link" 2>&1; echo $?) $(grep -q "$token" "$d/link" && echo yes || echo no)"
cat >"$d/notify.py" <<'P'
import socket, subprocess, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM); s.bind(sys.argv[1].replace("@", "\0")); s.settimeout(300); print("bound", flush=True)
said = s.recv(99).decode(); up = subprocess.run(["curl", "-s", "-m", "60", "--unix-socket", "/run/capillary.sock", "http://x/version"], stdout=subprocess.PIPE).stdout
print(said, b"ApiVersion" in up, flush=True); print(s.recv(99).decode(), flush=True)
P
for to in "$d/notify" "@capillary-test-$$"; do
  python3 -I "$d/notify.py" "$to" >"$d/said" & until_ "head -1 '$d/said'" bound >/dev/null
  export NOTIFY_SOCKET=$to; again TERM; unset NOTIFY_SOCKET
  check "tells systemd: $(basename "$to" -$$)" "READY=1 True 0" "$(until_ "sed -n 2p '$d/said'" 'READY=1 True') $(t run --rm --network none "$IMG" env | grep -c NOTIFY)"
  again TERM; check "and at the end" "STOPPING=1" "$(until_ "sed -n 3p '$d/said'" STOPPING=1)"
done
if [ -d /run/systemd/system ]; then
  stop TERM; unit=/run/systemd/system/captest.service; sed "s,^ExecStart=.*,ExecStart=$d/capillary," capillary.service >"$unit"; systemctl daemon-reload
  check "the unit has no mistakes" ""    "$(systemd-analyze verify "$unit" 2>&1 | grep captest)"
  systemctl start captest; main() { systemctl show -p MainPID --value captest; }
  journalctl --sync; journalctl -u captest >"$d/journal"
  check "as a service"       "active 1 0" "$(systemctl is-active captest) $(grep -c 'capillary --link' "$d/journal") $(grep -c '[0-9a-f]\{64\}' "$d/journal")"
  # systemd puts its groups in order after changes. New containers must still be able to have limits then.
  systemctl daemon-reload; systemd-run -q --wait -p MemoryMax=100M true
  t run -d --init --name e2e --restart always --memory 64m "$IMG" sleep 1000 >/dev/null; t run -d --init --name e2e-net "$IMG" sleep 1000 >/dev/null
  limit() { cat "/sys/fs/cgroup/capillary/$(t inspect -f '{{.Id}}' e2e)/memory.max" 2>/dev/null; } # with cgroup v2
  most=$([ ! -e /sys/fs/cgroup/cgroup.controllers ] || echo 67108864)
  check "limits after a reload" "$most"  "$(limit)"
  up() { until_ "docker ps --format '{{.Names}}'" e2e; }
  systemctl restart captest; check "after a restart of the service" "e2e $most" "$(up) $(limit)"
  old=$(main); kill -9 "$old"; until_ '[ "$(main)" != "'"$old"'" ] && t version >/dev/null 2>&1 && echo up' up >/dev/null
  check "after a crash"      "e2e active" "$(up) $(systemctl is-active captest)"
  systemctl stop captest
  check "after a stop"       "success 0 0" "$(systemctl show -p Result --value captest) $(pgrep -xc capillary) $(cat /sys/fs/cgroup/capillary/*/cgroup.procs 2>/dev/null | wc -l)"
  rm "$unit"; systemctl daemon-reload; begin; t rm -f e2e e2e-net >/dev/null
else echo "skipped: the service, because systemd does not run here"; fi
kill $web; ip address del $ip/32 dev lo; args=("${args[@]:0:${#args[@]}-2}"); again TERM

# A full disk: a small one of its own for a while, in memory and with ext4. What the engine writes then needs the room that it keeps.
R=/var/lib/capillary; docker save "$IMG" >"$d/image.tar"
off() { mountpoint -q $R && again TERM umount $R; }
trap 'kill $eats 2>/dev/null; off; rm -rf "${d:?}"; ip address del 198.18.9.1/32 dev lo 2>/dev/null' EXIT
fill() { cat /dev/zero >>$R/fill; dd if=/dev/zero bs=1 count=5000 >>$R/fill; } 2>/dev/null
fds() { ls "/proc/$pid/fd" | wc -l; }
ends='trap "exit 3" TERM; while :; do sleep .1; done'
full() { # kind of file system
check "$1: there is room to spare" "4194304" "$(stat -c %s $R/ballast)"
docker load -q <"$d/image.tar" >/dev/null; had=$(fds)
for i in a b c d f g; do t run -d --name e2e-$i --network none --restart always "$IMG" sh -c "$ends" >/dev/null; done
docker run --rm --network none --name e2e-e "$IMG" sh -c "$ends" & e=$!; until_ 'docker inspect -f "{{.State.Running}}" e2e-e 2>/dev/null' true >/dev/null
docker wait e2e-a >"$d/wait" & sleep 1; fill
check "$1: it is full" "1" "$(echo x 2>&1 >$R/more | grep -c 'No space')"
check "$1: stop"             "e2e-a 3 3" "$(t stop -t 9 e2e-a) $(until_ "cat $d/wait" 3) $(docker inspect -f '{{.State.ExitCode}}' e2e-a)"
check "$1: kill"             "e2e-b exited 137" "$(t kill e2e-b) $(until_ 'docker inspect -f "{{.State.Status}} {{.State.ExitCode}}" e2e-b' 'exited 137')"
t kill -s TERM e2e-e >/dev/null; wait $e; check "$1: the end of run" "3" "$?"
check "$1: rm -f"            "e2e-c gone" "$(t rm -f e2e-c) $([ -z "$(docker ps -aqf name=e2e-c)" ] && echo gone)"
# Without that room, the end of a container is written down as soon as there is some. Somebody takes every byte that gets free, also
# those of the files that the engine deletes when a container ends.
: >$R/ballast; fill; python3 -I -c 'import os, sys
f = os.open(sys.argv[1], os.O_WRONLY | os.O_APPEND | os.O_CREAT)
while True:
    for n in (4096, 1):
        try: os.write(f, bytes(n))
        except OSError: pass' $R/fill & eats=$!; sleep 1; s=$SECONDS
check "$1: stop and rm -f without that room" "e2e-f e2e-g yes" "$(timeout $((60*SLOW)) docker stop -t 60 e2e-f) $(t rm -f e2e-g) $([ $((SECONDS-s)) -lt $((10*SLOW)) ] && echo yes)"
docker wait e2e-d >"$d/wait" & t kill -s TERM e2e-d >/dev/null; sleep $((1+SLOW)); check "$1: nobody makes up an end" "" "$(cat "$d/wait")"
kill $eats; rm $R/fill
check "$1: an end that had to wait" "3"  "$(until_ "cat $d/wait" 3)"
t version >/dev/null; check "$1: the room is there again" "4194304" "$(until_ "stat -c %s $R/ballast" 4194304)"
fill; head -c 9000000 /dev/zero >"$d/much"; printf 'FROM %s\nCOPY much /\n' "$IMG" >"$d/Dockerfile"
check "$1: pull says why"    "1"         "$(timeout $((60*SLOW)) docker pull mirror.gcr.io/library/busybox:latest 2>&1 | grep -c 'no space left on device.*system prune')"
check "$1: build says why"   "1"         "$(t build "$d" >"$d/said" 2>&1; grep -c 'no space left on device.*system prune' "$d/said" || tail -n 2 "$d/said")"
check "$1: nothing is left of them" "0 0" "$(ls $R/tmp | wc -l) $(find $R -name '*.tmp*' ! -name 'e2e*' | grep -vc "^$R/tmp$")"
check "$1: system prune"     "yes 0"     "$(t system prune -f | grep -q 'Total reclaimed space' && echo yes) $(docker ps -aq | wc -l)"
check "$1: the engine keeps nothing open" "$had" "$(until_ fds "$had")"; }
again TERM mount -t tmpfs -o size=80m x $R; full tmpfs
truncate -s 120M "$d/disk"; mkfs.ext4 -q -m 0 "$d/disk"
again TERM umount $R; again TERM mount -o loop "$d/disk" $R
if mountpoint -q $R; then full ext4; else echo "skipped: ext4, which this computer cannot mount from a file"; fi
off
echo "$pass passed, $fail failed"; [ $fail == 0 ]
