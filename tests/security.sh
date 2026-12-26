#!/bin/bash
# Checks what keeps containers apart from this computer, one check for each protection. Needs root, the Docker CLI and a running
# capillary daemon. Takes about half a minute. The parts run at the same time. Name some to run only those: tests/security.sh filter
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock DOCKER_BUILDKIT=0
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
BIG=${BIG:-mirror.gcr.io/library/python:3.12-slim} # Debian
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
SLOW=${SLOW:-1}
pass=0; fail=0
t() { timeout -k 1 $((15*SLOW)) docker "$@"; }
run() { t run --rm --network none "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
state() { awk '/^(CapBnd|NoNewPrivs|Seccomp):/ {printf "%s ", $2}'; } # of a /proc/PID/status
LOOK="cat /proc/self/status"
DEFAULT="00000000a80425fb 0 2 "
b() { timeout -k 1 $((90*SLOW)) docker build "$@" 2>&1; }

filter() { # the system call filter, everywhere a program can start
check "container"            "$DEFAULT"  "$(run $IMG $LOOK | state)"
check "normal user"          "$DEFAULT"  "$(run -u nobody $IMG $LOOK | state)"
check "--init, both processes" "$DEFAULT$DEFAULT" "$(run --init $IMG cat /proc/1/status /proc/self/status | state)"
t rm -f secf >/dev/null 2>&1
t run -d --name secf --network none --health-interval 1s --health-cmd "$LOOK | grep Seccomp:" $IMG sleep 100 >/dev/null
check "exec"                 "$DEFAULT"  "$(t exec secf $LOOK | state)"
check "exec --privileged keeps the filter" "000001ffffffffff 0 2 " "$(t exec --privileged secf $LOOK | state)"
for _ in $(seq $((50*SLOW))); do [ "$(t inspect -f '{{len .State.Health.Log}}' secf)" != 0 ] && break; sleep .1; done
check "health check"         "Seccomp: 2" "$(t inspect -f '{{(index .State.Health.Log 0).Output}}' secf | xargs)"
t rm -f secf >/dev/null
printf "FROM $IMG\nRUN $LOOK > /s\n" >"$d/Dockerfile"; b --no-cache -t secimage "$d" >/dev/null
check "step of a build"      "$DEFAULT"  "$(run secimage cat /s | state)"; t rmi secimage >/dev/null
check "none with --privileged" "000001ffffffffff 0 0 " "$(run --privileged $IMG $LOOK | state)"
check "none with unconfined" "00000000a80425fb 0 0 " "$(run --security-opt seccomp=unconfined $IMG $LOOK | state)"
check "no namespaces or mounts" "1 1 1"  "$(run $IMG sh -c 'unshare -U true; echo $?; unshare -m true; echo $?; mount -t tmpfs x /mnt; echo $?' 2>/dev/null | xargs | sed 's/255/1/g')"
# 1 is EPERM and 38 is ENOSYS. Numbers for x86-64, or ARM64 after the slash: keyctl, bpf, unshare of a user namespace, clone3, a call
# that does not exist yet, a socket for the kernel's cryptography, and an ordinary call. Then keyctl as a 32-bit call and as an x32 one.
cat >"$d/calls.py" <<'P'
import ctypes, mmap, platform
c = ctypes.CDLL(None, use_errno=True)
def call(*a):
    ctypes.set_errno(0); c.syscall(*map(ctypes.c_long, a)); return ctypes.get_errno()
x = platform.machine() == "x86_64"
n = dict(keyctl=250, bpf=321, unshare=272, socket=41, getpid=39) if x else dict(keyctl=219, bpf=280, unshare=97, socket=198, getpid=172)
print(call(n["keyctl"], 0, -3, 0), call(n["bpf"], 0, 0, 0), call(n["unshare"], 0x10000000), call(435, 0, 0), call(900), call(n["socket"], 38, 5, 0), call(n["getpid"]), end=" ")
if x:
    m = mmap.mmap(-1, 4096, prot=7)
    def old(nr, arg):  # push rbx; mov eax, nr; mov ebx, arg; int 0x80; pop rbx; ret
        m.seek(0); m.write(b"\x53\xb8" + nr.to_bytes(4, "little") + b"\xbb" + arg.to_bytes(4, "little") + b"\xcd\x80\x5b\xc3")
        return ctypes.CFUNCTYPE(ctypes.c_int)(ctypes.addressof(ctypes.c_char.from_buffer(m)))()
    print(-old(288, 0), -old(310, 0x10000000), old(20, 0) > 0, call(250 | 0x40000000, 0, -3, 0), call(39 | 0x40000000))
else: print("1 1 True 38 38")
P
check "refused system calls, also as 32-bit and x32" "1 1 1 38 38 1 0 1 1 True 38 38" "$(run -v "$d":/t:ro $BIG python /t/calls.py)"
check "rules follow the capabilities" "22 0 1" "$(run --cap-add SYS_ADMIN -v "$d":/t:ro $BIG python /t/calls.py | cut -d' ' -f2,3) $(run --cap-drop SYS_CHROOT $IMG chroot / true >/dev/null 2>&1; echo $(($? != 0)))"
echo '{"defaultAction":"SCMP_ACT_ALLOW","syscalls":[{"names":["mkdir","mkdirat"],"action":"SCMP_ACT_ERRNO","errnoRet":28}]}' >"$d/own.json"
check "own profile"          "No space left on device" "$(run --security-opt seccomp="$d/own.json" $IMG mkdir /x 2>&1 | sed 's/.*: //')"
check "own profile is in inspect" "1"    "$(t create --name secf --security-opt seccomp="$d/own.json" $IMG true >/dev/null; t inspect -f '{{.HostConfig.SecurityOpt}}' secf | grep -c mkdirat; t rm secf >/dev/null)"
bad() { echo "$1" >"$d/bad.json"; run --security-opt seccomp="$d/bad.json" $IMG true 2>&1 | grep -c "$2"; }
check "bad profiles are refused by name" "1 1 1 1" "$(bad '{"defaultAction":"SCMP_ACT_NOTIFY"}' 'action SCMP_ACT_NOTIFY') $(bad '{"defaultAction":"SCMP_ACT_ALLOW","listenerPath":"/x"}' listenerPath
) $(bad '{"defaultAction":"SCMP_ACT_ALLOW","syscalls":[{"names":["nosuch"],"action":"SCMP_ACT_ERRNO"}]}' 'call in the seccomp profile: nosuch') $(bad '{}' 'could not read the seccomp profile')"
}

rights() { # capabilities, set-user-ID programs, AppArmor, and what of the kernel can be seen
own='id -u; cp /usr/bin/id /i; chmod 4755 /i; exec setpriv --reuid 1000 --clear-groups /i -u'
check "set-user-ID program"  "0 0"       "$(run $BIG sh -c "$own" | xargs)"
check "no-new-privileges"    "0 1000"    "$(run --security-opt no-new-privileges $BIG sh -c "$own" | xargs)"
check "no-new-privileges in the status" "00000000a80425fb 1 2 " "$(run --security-opt no-new-privileges:true $IMG $LOOK | state)"
check "no way back to dropped capabilities" "0000000000000000" "$(run --cap-drop ALL $BIG sh -c 'cp /bin/cat /c; chmod 4755 /c; /c /proc/self/status' | awk '/^CapEff/ {print $2}')"
if [ -e /sys/kernel/security/apparmor/profiles ] && grep -qE '^(docker|capillary)-default \(' /sys/kernel/security/apparmor/profiles; then
  aa() { grep -cE '^(docker|capillary)-default \(enforce\)$'; }
  t rm -f secr >/dev/null 2>&1; t run -d --name secr --network none --init $IMG sleep 100 >/dev/null
  check "AppArmor"           "2 1 0"     "$({ t exec secr cat /proc/1/attr/current; run $IMG cat /proc/self/attr/current; } | aa) $(t exec secr cat /proc/self/attr/current | aa) $(run --privileged $IMG cat /proc/self/attr/current | aa)"
  check "AppArmor refuses mounts" "1 ok" "$(run --cap-add SYS_ADMIN $IMG mount -t tmpfs x /mnt 2>&1 | grep -c 'ermission denied') $(run --cap-add SYS_ADMIN --security-opt apparmor=unconfined $IMG sh -c 'mount -t tmpfs x /mnt && echo ok')"
  t rm -f secr >/dev/null
else echo "skipped: AppArmor is not active here"; fi
t rm -f secl >/dev/null 2>&1; t run -d --name secl --network none --memory 64m --pids-limit 20 --health-cmd 'sleep 77' --health-interval 1s $IMG sleep 100 >/dev/null
check "exec has the limits too" "refused" "$(t exec secl sh -c 'for i in $(seq 40); do sleep 1 & done; echo all' 2>&1 | grep -q "can't fork" && echo refused)"
check "health checks have the limits too" "yes" "$(for _ in $(seq 50); do p=$(pgrep -xf 'sleep 77' | head -1); [ -n "$p" ] && break; sleep .1; done; [ "$(cat "/proc/$p/cgroup")" == "$(cat "/proc/$(t inspect -f '{{.State.Pid}}' secl)/cgroup")" ] && echo yes)"
t rm -f secl >/dev/null
check "unknown AppArmor profile" "125"   "$(run --security-opt apparmor=nosuch $IMG true >/dev/null 2>&1; echo $?)"
check "hidden files are empty" "0"       "$(run $IMG sh -c 'cd /proc; cat kcore keys timer_list interrupts sched_debug latency_stats 2>/dev/null | head -c 100 | wc -c')"
check "hidden folders are empty" "0"     "$(run $IMG sh -c 'ls -A /proc/acpi /proc/asound /proc/scsi /sys/firmware /sys/devices/virtual/powercap /sys/devices/system/cpu/cpu*/thermal_throttle 2>/dev/null | grep -vc ":$\|^$"')"
check "settings are read-only" "5"       "$(run $IMG sh -c 'grep -cE "^proc /proc/(bus|fs|irq|sys|sysrq-trigger) proc ro," /proc/mounts')"
check "/dev as a volume does not undo this" "0" "$(run -v /dev $IMG sh -c 'cat /proc/kcore 2>/dev/null | head -c 100 | wc -c')"
node='mknod $p/n b 8 0; mknod $p/f c 10 229; cat $p/n $p/f >/dev/null 2>&1 && echo open'
check "new device files do not work" ""  "$(run -v "$d":/v -v /w --tmpfs /x $IMG sh -c "for p in / /dev /v /w /x; do $node; done" 2>&1)"; rm -f "$d/n" "$d/f"
check "usual devices work"   "4 ok ok"   "$(run $IMG sh -c 'echo x >/dev/null; head -c 4 /dev/urandom | wc -c; echo ok >/dev/stderr' 2>&1 | xargs) $(run -v /dev/null:/n $IMG sh -c 'echo x >/n && echo ok')"
check "/dev of the host"     "ok no"     "$(run -v /dev:/dev $IMG sh -c 'echo x >/dev/null && echo ok; head -c 1 /dev/kmsg >/dev/null 2>&1 || echo no' | xargs)"
check "read-only includes what is below" "0" "$(mkdir -p "$d/r/s"; mount -t tmpfs x "$d/r/s"; run -v "$d/r":/r:ro $IMG touch /r/s/x 2>/dev/null; ls "$d/r/s" | wc -l; umount "$d/r/s")"
}

memory() { # who ends first when memory runs out
adj() { for p in "$@"; do cat "/proc/$p/oom_score_adj"; done | xargs; }
t rm -f secm >/dev/null 2>&1; t run -d --name secm --network none --health-interval 1s --health-cmd 'cat /proc/self/oom_score_adj' $IMG sleep 100 >/dev/null
check "the engine and its log collector come last" "-500 -500" "$(adj "$(pgrep -ox capillary)" $(for p in $(pgrep -x capillary); do for f in /proc/$p/fd/*; do [ "$(readlink "$f")" == /var/lib/capillary/logs.lock ] && echo $p; done; done))"
for _ in $(seq $((50*SLOW))); do [ "$(t inspect -f '{{len .State.Health.Log}}' secm)" != 0 ] && break; sleep .1; done
printf "FROM $IMG\nRUN echo in a step: \$(cat /proc/self/oom_score_adj)\n" >"$d/Dockerfile"
check "containers do not"    "0 0 0 in a step: 0" "$(run $IMG cat /proc/self/oom_score_adj) $(t exec secm cat /proc/self/oom_score_adj) $(t inspect -f '{{(index .State.Health.Log 0).Output}}' secm | xargs) $(b --no-cache "$d" | grep -o '^in a step.*')"
check "--oom-score-adj"      "-300 -300 300" "$(run --init --oom-score-adj -300 $IMG cat /proc/1/oom_score_adj /proc/self/oom_score_adj | xargs) $(run --oom-score-adj 300 $IMG cat /proc/self/oom_score_adj)"
# A registry that never answers holds a pull.
python3 -I -c 'import socket, time; s = socket.create_server(("127.0.0.1", 5067)); c = s.accept(); time.sleep(99)' & r=$!; sleep 1
docker pull 127.0.0.1:5067/x >/dev/null 2>&1 & p=$!
of() { ss -Htnp state established "dport = :5067" | grep -o 'pid=[0-9]*' | cut -d= -f2 | head -1; }
for _ in $(seq $((50*SLOW))); do [ "$(of)" ] && break; sleep .1; done; c=$(of)
check "nor does a pull"      "0 0"       "$(adj "$c" "$(awk '{print $4}' "/proc/$c/stat")")"
kill $p $r; t rm -f secm >/dev/null
}

escape() { # ways out through the engine's own processes and files
t rm -f sece >/dev/null 2>&1; t run -d --name sece --network none --init --cap-add SYS_PTRACE $IMG sleep 100 >/dev/null
none() { for i in $(seq 3 20); do t "$@" -w /proc/self/fd/$i ${N:-$IMG} ls -d ../containers ../../containers ../../../lib/capillary 2>/dev/null; done; }
check "working folder in a file of the engine" "" "$(none run --rm --network none; N=sece none exec)"
check "engine's file is read-only" "1"   "$(python3 -I -c 'import os,sys; print(os.statvfs("/proc/%s/exe" % sys.argv[1]).f_flag & 1)' "$(t inspect -f '{{.State.Pid}}' sece)")"
check "first process holds no folders" "" "$(t exec sece sh -c 'for f in /proc/1/fd/*; do [ -d $f ] && echo $f; done')"
check "token is not in the first process" "0" "$(tok=$(cat /var/lib/capillary/token) python3 -I - "$(t inspect -f '{{.State.Pid}}' sece)" <<'P'
import os, sys
n, token = 0, os.environ["tok"].encode()
with open("/proc/%s/mem" % sys.argv[1], "rb", 0) as m:
    for l in open("/proc/%s/maps" % sys.argv[1]):
        a, b = (int(x, 16) for x in l.split()[0].split("-"))
        if " r" in l and "[v" not in l:
            try: m.seek(a); n += m.read(b - a).count(token)
            except OSError: pass
print(n)
P
)"
t rm -f sece >/dev/null; t run -d --name sece --network none --init $IMG sleep 100 >/dev/null
check "first process is closed to others" "1 1 1" "$(t exec sece sh -c 'cat /proc/1/exe; echo $?; cat /proc/1/fd/0; echo $?; cat /proc/1/environ; echo $?' 2>/dev/null | xargs)"
t rm -f sece >/dev/null
for p in /proc /proc/self/attr /proc/sys/kernel; do run --tmpfs $p $IMG true >/dev/null 2>&1; check "nothing mounts at $p" 125 $?; done
ln -s /etc/shadow "$d/Dockerfile"; check "Dockerfile that links outside" "1" "$(tar -c -C "$d" Dockerfile | b - | grep -c 'cannot find Dockerfile')"; rm "$d/Dockerfile"
echo "secret $$" >"$d.out"; mkdir "$d/c"; ln -s "$d.out" "$d/c/abs"; ln -s "../../../../../../..$d.out" "$d/c/rel"
for f in abs rel; do printf "FROM $IMG\nCOPY $f /f\n" >"$d/c/Dockerfile"; check "COPY of a link outside: $f" "1" "$(b "$d/c" | grep -c 'no such file')"; done
printf "FROM $IMG\nCOPY ../../../../../../../../../../etc/hostname /f\n" >"$d/c/Dockerfile"; check "COPY of .." "1" "$(b "$d/c" | grep -c 'no such file')"
python3 -I - "$d/bad.tar" <<'P'
import io, sys, tarfile
t = tarfile.open(sys.argv[1], "w")
def add(name, data=b"", **k):
    i = tarfile.TarInfo(name); i.size = len(data)
    for a, b in k.items(): setattr(i, a, b)
    t.addfile(i, io.BytesIO(data))
add("Dockerfile", b"FROM scratch\nCOPY . /\n")
add("../../../../../../../../tmp/sec-1", b"x"); add("/tmp/sec-2", b"x")
add("l", type=tarfile.SYMTYPE, linkname="/tmp"); add("l/sec-3", b"x"); add("h", type=tarfile.LNKTYPE, linkname="/etc/hostname")
P
api() { curl -s --unix-socket /run/capillary.sock -m $((20*SLOW)) -o /dev/null -w '%{http_code} ' "$@"; }
api -X POST -H 'Content-Type: application/x-tar' --data-binary @"$d/bad.tar" 'http://x/build?q=1' >/dev/null
t create --name sece $IMG true >/dev/null; t cp - sece:/ <"$d/bad.tar" >/dev/null 2>&1; t rm sece >/dev/null
check "archives stay in their folder" "0" "$(ls -d /tmp/sec-[123] 2>/dev/null | wc -l)"
}

surface() { # who can talk to the engine, and names that become paths
check "socket and files are private" "600 0 700 600" "$(stat -c '%a %u' /run/capillary.sock) $(stat -c %a /var/lib/capillary /var/lib/capillary/token | xargs)"
check "other users cannot connect" "0"   "$(setpriv --reuid 65534 --clear-groups curl -s -m 5 --unix-socket /run/capillary.sock http://x/_ping | wc -c)"
W=127.0.0.1:${PORT:-7117}; T="X-Capillary-Token: $(cat /var/lib/capillary/token)"
w() { curl -s --noproxy '*' -m $((10*SLOW)) -o /dev/null -w '%{http_code} ' "$@" "http://$W/containers/json"; }
check "dashboard: token"     "200 401 401 401 " "$(w -H "$T"; w; w -H 'X-Capillary-Token;'; w -H "${T}0")"
check "dashboard: host name" "403 403 403 200 " "$(w -H "$T" -H 'Host: evil.example'; w -H "$T" -H 'Host: 127.0.0.1.evil.example:7117'; w -H "$T" -H 'Host;'; w -H "$T" -H "Host: localhost:${W#*:}")"
check "dashboard: origin"    "403 403 403 200 " "$(w -H "$T" -H 'Origin: http://evil.example'; w -H "$T" -H 'Origin: null'; w -H "$T" -H 'Origin: http://127.0.0.1:1'; w -H "$T" -H "Origin: http://$W")"
check "dashboard: what its page may do" "default-src 'none' script-src 'unsafe-inline' connect-src 'self' ws://$W frame-ancestors 'none'" "$(curl -si --noproxy '*' "http://$W/" | tr -d '\r' | sed -n 's/^Content-Security-Policy: //p' | tr ';' '\n' | grep -E 'default|script|connect|frame' | xargs -d '\n' | tr -s ' ' | sed 's/^ //')"
check "dashboard is only here" "127.0.0.1:${W#*:}" "$(ss -Hltn "sport = :${W#*:}" | awk '{print $4}' | xargs)"
t rm -f secw >/dev/null 2>&1; t run -d --name secw --network none $IMG sleep 100 >/dev/null
tok=${T#*: } python3 -I - "$W" >"$d/ws" <<'P'
import base64, hashlib, http.client, json, os, socket, struct, sys
W, tok = sys.argv[1], os.environ["tok"]; host, port = W.split(":")
def new():
    c = http.client.HTTPConnection(host, int(port), timeout=60)
    c.request("POST", "/containers/secw/exec", json.dumps({"Tty": True, "AttachStdin": True, "Cmd": ["cat"]}), {"X-Capillary-Token": tok, "Content-Type": "application/json"})
    return json.loads(c.getresponse().read())["Id"]
key = base64.b64encode(b"0123456789abcdef").decode(); wanted = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
def dial(path=None, send=b"", **change):
    h = {"Host": W, "Origin": "http://" + W, "Upgrade": "websocket", "Connection": "Upgrade", "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": key, "Sec-WebSocket-Protocol": "capillary, token." + tok}
    for k, v in change.items(): h[k.replace("_", "-")] = v
    s = socket.create_connection((host, int(port)), 60)
    s.sendall((f"GET {path or '/exec/' + new() + '/ws'} HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in h.items() if v is not None) + "\r\n").encode() + send)
    f = s.makefile("rb"); code = f.readline().split()[1].decode(); head = {}
    while (l := f.readline().strip()): k, v = l.decode().split(": ", 1); head[k.lower()] = v
    return code, head, f, s
def end(frame): # the code that the engine closes with after such a frame
    _, _, f, s = dial(send=frame)
    while True:
        a, n = f.read(2); n = n if n < 126 else struct.unpack(">H", f.read(2))[0]; data = f.read(n)
        if a == 0x88: return struct.unpack(">H", data[:2])[0]
def codes(*all): print(*(c if isinstance(c, (str, int)) else c[0] for c in all))
c = dial(); print(c[0], c[1]["sec-websocket-accept"] == wanted, c[1]["sec-websocket-protocol"], tok in str(c[1]))
codes(*(dial(Sec_WebSocket_Protocol=p) for p in ("capillary", "capillary, token." + tok + "0", "capillary, token.", tok, None)), dial(Sec_WebSocket_Protocol="capillary", X_Capillary_Token=tok))
codes(*(dial(Origin=o) for o in (None, "null", "http://evil.example", "http://127.0.0.1:1", "http://secw.capillary.localhost:8000", "https://" + W)))
codes(*(dial(Host=o) for o in ("evil.example", "secw.capillary.localhost:" + port, None)), dial(Host="evil.example", Origin="http://evil.example"))
codes(dial("/containers/json"), dial("/containers/secw/attach/ws?stream=1", Origin=None), dial("/v1.44/containers/secw/attach/ws?stream=1", Sec_WebSocket_Protocol=None))
codes(end(b"\x82\x01a"), end(b"\x82\xff" + struct.pack(">Q", 65537)), end(b"\x82\xff\xff" + b"\xff" * 7), end(b"\xc2\x80abcd"), end(b"\x09\x80abcd"), end(b"\x80\x80abcd"), end(b"\x83\x80abcd"))
P
ws() { sed -n "$1p" "$d/ws"; }
check "a terminal in the dashboard" "101 True capillary False" "$(ws 1)"
check "refused: a wrong token" "401 401 401 401 401 401" "$(ws 2)"
check "refused: another origin, or none" "403 403 403 403 403 403" "$(ws 3)"
check "refused: another host" "403 403 403 403" "$(ws 4)"
check "that token is for terminals, which are strict" "401 403 401" "$(ws 5)"
check "refused: frames without a mask, too long or malformed" "1002 1009 1009 1002 1002 1002 1002" "$(ws 6)"
t rm -f secw >/dev/null
api() { curl -s --path-as-is --unix-socket /run/capillary.sock -m $((20*SLOW)) -o /dev/null -w '%{http_code} ' "$@"; }
new() { api -X POST -H 'Content-Type: application/json' "http://x/$1" -d "$2"; }
check "volume names"         "400 400 400 400 " "$(for n in .. ../x a/b .x; do new volumes/create "{\"Name\":\"$n\"}"; done)"
check "volumes to delete"    "400 400 " "$(api -X DELETE http://x/volumes/..%2fcontainers; api -X DELETE http://x/volumes/..)"
check "network names"        "400 400 400 " "$(for n in ../x a/b ..; do new networks/create "{\"Name\":\"$n\"}"; done)"
check "container names"      "400 400 400 " "$(for n in ../x a%2fb a%0ab; do new "containers/create?name=$n" "{\"Image\":\"$IMG\"}"; done)"
check "containers by path"   "404 404 404 " "$(for n in .. ..%2fimages .; do api "http://x/containers/$n/json"; done)"
check "exec by path"         "404 404 "  "$(for n in ..%2ftoken ..; do api "http://x/exec/$n/json"; done)"
check "image names"          "400 400 400 " "$(for n in ../x a/../../b 'a%0ab'; do api -X POST "http://x/images/$IMG/tag?repo=$n&tag=1"; done)"
check "host folder that is a volume" "400 " "$(new containers/create "{\"Image\":\"$IMG\",\"HostConfig\":{\"Binds\":[\"/var/lib/capillary/volumes/../volumes/a/b:/x\"]}}")"
}

programs() { # real set-user-ID programs from packages, which needs the internet
mkdir "$d/p"; printf "FROM $BIG\nRUN apt-get update -qq && apt-get install -qq -y --no-install-recommends sudo iputils-ping >/dev/null\nRUN useradd me && echo 'me ALL=(ALL) NOPASSWD: ALL' >/etc/sudoers.d/me\nUSER me\n" >"$d/p/Dockerfile"
b -t secsudo "$d/p" >"$d/log" || { tail -3 "$d/log"; }
check "sudo"                 "0"         "$(run secsudo sudo id -u 2>/dev/null)"
check "sudo with no-new-privileges" "1 1" "$(o=$(run --security-opt no-new-privileges secsudo sudo id -u 2>&1); echo $? $(echo "$o" | grep -c 'no new privileges'))"
check "ping as a normal user" "1 received" "$(t run --rm secsudo ping -c 1 -W 2 127.0.0.1 | grep -o '1 received')"
check "ping with su's rights" "1 received" "$(run -u 0 secsudo sh -c 'chmod 4755 /bin/ping; su me -c "ping -c 1 -W 2 127.0.0.1"' | grep -o '1 received')"
t rmi secsudo >/dev/null
}

ALL="filter rights memory escape surface programs"
for i in "$IMG" "$BIG"; do docker image inspect "$i" >/dev/null 2>&1 || timeout -k 1 $((120*SLOW)) docker pull -q "$i" >/dev/null & done; wait
all=$(mktemp -d "$HOME/.capsec.XXXXXX") || exit 1; trap 'rm -rf --one-file-system "${all:?}"' EXIT; trap 'kill $(jobs -p) 2>/dev/null; exit 1' INT TERM
for i in ${*:-$ALL}; do ( d=$all/$i.d; mkdir "$d"; "$i" >"$all/$i" 2>&1; echo "$pass $fail" >"$all/$i.sum" ) & done; wait
for i in ${*:-$ALL}; do cat "$all/$i"; read -r p f <"$all/$i.sum" || { echo "FAIL  $i did not finish"; p=0; f=1; }; pass=$((pass+p)); fail=$((fail+f)); done
echo "$pass passed, $fail failed"; [ $fail == 0 ]
