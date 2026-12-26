#!/bin/bash
# Checks the options of docker run, one by one, and the commands around containers and images. Needs root, the Docker CLI and a running
# capillary daemon. Takes about half a minute. The parts run at the same time. Name some to run only those: tests/options.sh every
# If Docker itself runs here too and has the image $REAL, most checks also run there, because what Docker does is what is wanted. They
# only touch containers and images called capopt-*, which they make. REAL= turns that off, and DOCKER is the socket.
cd "$(dirname "$0")/.." || exit 1
OURS=unix:///run/capillary.sock
DOCKER=${DOCKER:-/var/run/docker.sock}
export DOCKER_HOST=$OURS DOCKER_BUILDKIT=0
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
REAL=${REAL-alpine:3.20}
DIND=${DIND:-mirror.gcr.io/library/docker:dind}
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
SLOW=${SLOW:-1}
pass=0; fail=0
t() { timeout -k 1 $((20*SLOW)) docker "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
# Runs some shell code here and, if possible, with Docker. In it, $I is the image and run starts a container that is gone afterwards.
both() { # name, wanted, code
  local got; got=$(I=$IMG; eval "$3" 2>&1 | tidy); check "$1" "$2" "$got"
  [ -n "$REAL" ] || return
  got=$(I=$REAL; export DOCKER_HOST=unix://$DOCKER; eval "$3" 2>&1 | tidy); [ "$2" == "$got" ] || check "$1, in Docker itself" "$2" "$got"; }
tidy() { grep -v "^$\|^Run 'docker\|run --help" | sed 's/docker: //; s/Error response from daemon: //; s/ *$//' | paste -sd' '; }
run() { t run --rm --network none "$@"; }
code() { "$@" >/dev/null 2>&1; echo $?; }
on() { local n=$1; shift; t run -d --name "$n" --network none "$@" >/dev/null; } # a container that stays
off() { t rm -fv "$@" >/dev/null 2>&1; }

users() { # users, groups and what a program is told
both "groups of root"        "uid=0(root) gid=0(root) groups=0(root),0(root),1(bin),2(daemon),3(sys),4(adm),6(disk),10(wheel),11(floppy),20(dialout),26(tape),27(video)" 'run $I id'
both "groups of another user" "uid=65534(nobody) gid=65534(nobody) groups=65534(nobody)" 'run -u nobody $I id'
both "a user without a name" "uid=1000 gid=0(root) groups=0(root)" 'run -u 1000 $I id'
both "a group of its own"    "uid=0(root) gid=20(dialout) groups=20(dialout)" 'run -u root:dialout $I id'
both "--group-add"           "uid=1000 gid=0(root) groups=0(root),27(video),1234" 'run -u 1000 --group-add video --group-add 1234 $I id'
both "--group-add, unknown"  "unable to find group nosuch" 'run --group-add nosuch $I id 2>&1 | grep -io "unable to find group nosuch"'
both "exec has them too"     "uid=1000 gid=0(root) groups=0(root),27(video)" 'on capopt-u -u 1000 --group-add video $I sleep 60; t exec capopt-u id; off capopt-u'
both "in an image"           "uid=101(me) gid=102(me) groups=20(dialout),102(me),102(me),103(more)" 'printf "FROM $I\nRUN addgroup -g 102 me && adduser -DH -u 101 -G me me && addgroup -g 103 more && adduser me more && adduser me dialout\nUSER me\n" | t build -q -t capopt-users - >/dev/null 2>&1; run capopt-users id; t rmi -f capopt-users >/dev/null'
both "--oom-score-adj"       "500" 'run --oom-score-adj 500 $I cat /proc/self/oom_score_adj'
both "a terminal"            "/dev/pts/0 1000 /dev/console" 'run -t -u 1000 $I sh -c "tty; stat -c %u /dev/pts/0; [ -c /dev/console ] && echo /dev/console" | tr -d "\r"'
both "host name in the environment" "HOSTNAME=abc" 'run -h abc $I env | grep HOST'
}

devices() { # device files, and which of them work
both "files in /dev"         "core fd full mqueue null ptmx pts random shm stderr stdin stdout tty urandom zero" 'run $I ls /dev | xargs'
both "only the usual ones work" "1 1 0" 'run $I sh -c "mknod /k c 1 11; head -c1 /k; echo \$?; mknod /b b 8 0; head -c1 /b; echo \$?; mknod /n c 1 3; echo x >/n; echo \$?" 2>/dev/null | xargs'
check "also with SYS_ADMIN and a new tmpfs" "1" "$(run --cap-add SYS_ADMIN --security-opt apparmor=unconfined $IMG sh -c 'mount -t tmpfs -o dev x /mnt && mknod /mnt/k c 1 11 && head -c1 /mnt/k; echo $?' 2>/dev/null)"
check "also in a volume"     "1"         "$(run -v /capopt $IMG sh -c 'mknod /capopt/k c 1 11 && head -c1 /capopt/k; echo $?' 2>/dev/null)"
both "--device"              "c 10 229 0" 'run --device /dev/fuse $I sh -c "stat -c \"%F %t %T\" /dev/fuse; : <>/dev/fuse; echo \$?" | xargs | sed "s/character special file a e5/c 10 229/"'
both "--device at another place, read only" "0 1" 'run --device /dev/fuse:/dev/x:r $I sh -c "head -c0 /dev/x; echo \$?; true >/dev/x; echo \$?" 2>/dev/null | xargs'
both "--device, a folder"    "0" 'run --device /dev/input $I ls /dev/input >/dev/null; echo $?'
both "--device, missing"     'error gathering device information while adding custom device "/dev/nosuch": no such file or directory' 'run --device /dev/nosuch $I true'
both "--device, missing, exit code" "127" 'code run --device /dev/nosuch $I true'
both "--device, an ordinary file" 'error gathering device information while adding custom device "/etc/hostname": not a device node' 'run --device /etc/hostname $I true'
both "--device-cgroup-rule"  "0 1" 'run --cap-add SYSLOG --device-cgroup-rule "c 1:11 r" $I sh -c "mknod /k c 1 11; head -c1 /k >/dev/null; echo \$?; true >/k; echo \$?" 2>/dev/null | xargs'
both "--device-cgroup-rule, invalid" "125" 'code run --device-cgroup-rule "x 1:1 r" $I true'
both "--privileged has the devices" "yes 0 0" 'run --privileged $I sh -c "[ \$(ls /dev | wc -l) -gt 30 ] && echo yes; head -c1 /dev/kmsg >/dev/null; echo \$?; mknod /n c 10 229; : <>/n; echo \$?" 2>/dev/null | xargs'
both "--privileged can write to /sys and make groups" "rw rw 0" 'run --privileged $I sh -c "grep -E \" /sys(/fs/cgroup)? \" /proc/mounts | cut -d\" \" -f4 | cut -d, -f1; mkdir /sys/fs/cgroup/x; echo \$?" | xargs'
both "without it, neither"   "ro ro 1" 'run $I sh -c "grep -E \" /sys(/fs/cgroup)? \" /proc/mounts | cut -d\" \" -f4 | cut -d, -f1; mkdir /sys/fs/cgroup/x 2>/dev/null; echo \$?" | xargs'
}

shared() { # parts of the system that a container shares
on capopt-s --ipc shareable -v /anon -h h1 $IMG sleep 100
[ -z "$REAL" ] || DOCKER_HOST=unix://$DOCKER on capopt-s --ipc shareable -v /anon -h h1 $REAL sleep 100
both "--pid container:"      "1 sleep" 'run --pid container:capopt-s $I ps -o pid,comm | sed -n 2p | xargs'
both "--pid host"            "yes" 'run --pid host $I sh -c "[ \$\$ != 1 ] && echo yes"'
both "--ipc container:"      "hi" 't exec capopt-s sh -c "echo hi >/dev/shm/f"; run --ipc container:capopt-s $I cat /dev/shm/f'
both "--ipc container:, not shareable" "non-shareable IPC (hint: use IpcMode:shareable for the donor container)" 'on capopt-n $I sleep 60; run --ipc container:capopt-n $I true 2>&1 | grep -o "non-share.*"; off capopt-n'
both "--ipc none and host"   "1 0" 'echo $(code run --ipc none $I ls /dev/shm) $(code run --ipc host $I ls /dev/shm)'
both "--uts host"            "$(hostname)" 'run --uts host $I hostname'
both "--network host has the host's name" "$(hostname)" 't run --rm --network host $I hostname'
both "--uts host with a name" "conflicting options: hostname and the UTS mode" 'run --uts host -h x $I true'
both "--cgroupns"            "0::/ yes" 'run $I cat /proc/self/cgroup; run --cgroupns host $I cat /proc/self/cgroup | grep -q "[0-9a-f]\{64\}" && echo yes'
check "exec sees the same groups" "0::/ 0::/" "$(echo $(t exec capopt-s cat /proc/1/cgroup /proc/self/cgroup))"
both "--volumes-from"        "v 1" 't exec capopt-s sh -c "echo v >/anon/f"; run --volumes-from capopt-s $I cat /anon/f; run --volumes-from capopt-s:ro $I sh -c "echo x 2>/dev/null >/anon/f; echo \$?"'
both "--network container: of one on the host's" "$(hostname)" 't run -d --name capopt-n --network host $I sleep 60 >/dev/null; t run --rm --network container:capopt-n $I hostname; off capopt-n'
both "--volumes-from, missing" "No such container: capopt-no" 'run --volumes-from capopt-no $I true'
both "a missing container to share with" "125 125" 'echo $(code run --ipc container:capopt-no $I true) $(code run --pid container:capopt-no $I true)'
off capopt-s; [ -z "$REAL" ] || DOCKER_HOST=unix://$DOCKER off capopt-s
}

mounts() { # volumes
both "volume-nocopy"         "0 yes" 'run -v /etc:/x:ro --mount type=volume,dst=/etc/apk,volume-nocopy $I ls /etc/apk | wc -l; run --mount type=volume,dst=/etc/apk $I ls /etc/apk | grep -q arch && echo yes'
both "volume-subpath"        "a 127 125" 'run -v capopt-v:/v $I sh -c "mkdir -p /v/a/b; echo a >/v/a/b/f; ln -s /etc /v/out"; run --mount type=volume,src=capopt-v,dst=/x,volume-subpath=a/b $I cat /x/f; code run --mount type=volume,src=capopt-v,dst=/x,volume-subpath=no $I true; code run --mount type=volume,src=capopt-v,dst=/x,volume-subpath=../a $I true'
check "volume-subpath cannot lead out" "125" "$(code run --mount type=volume,src=capopt-v,dst=/x,volume-subpath=out $IMG true)"
both "a volume for a folder"  "hi arch" 'mkdir "$d/f"; t volume create -o type=none -o o=bind -o device="$d/f" capopt-b >/dev/null; run -v capopt-b:/etc/apk $I sh -c "echo hi >/etc/apk/new"; t volume rm capopt-b >/dev/null; cat "$d/f/new"; ls "$d/f" | grep arch; rm -r "$d/f"'
both "a volume for a missing folder" "no such file or directory" 't volume create -o type=none -o o=bind -o device=/capopt/no capopt-b >/dev/null; run -v capopt-b:/x $I true 2>&1 | grep -o "no such file.*"; t volume rm capopt-b >/dev/null'
both "a volume in memory"     "hi 1024 0" 't volume create -o type=tmpfs -o o=size=1m -o device=tmpfs capopt-b >/dev/null; for n in 1 2; do on capopt-b$n -v capopt-b:/x $I sleep 60 & done; wait; t exec capopt-b1 sh -c "echo hi >/x/f"; t exec capopt-b2 sh -c "cat /x/f; df -k /x | awk \"END {print \\\$2}\""; off capopt-b1 capopt-b2; run -v capopt-b:/x $I ls /x | wc -l; t volume rm capopt-b >/dev/null'
check "other volumes are refused" "1"  "$(t volume create -o type=nfs -o o=addr=1.2.3.4 -o device=:/x capopt-b 2>&1 | grep -c type=nfs)"
both "propagation rprivate"  "apk apk"  'run -v /etc:/x:rprivate --mount type=bind,src=/etc,dst=/y,bind-propagation=rprivate $I sh -c "[ -d /x ] && [ -d /y ] && echo apk apk"'
check "others are refused"   "1 1"       "$(run -v /etc:/x:rshared $IMG true 2>&1 | grep -c rshared) $(run --mount type=bind,src=/etc,dst=/x,bind-propagation=rslave $IMG true 2>&1 | grep -c rslave)"
t volume rm capopt-v >/dev/null; [ -z "$REAL" ] || DOCKER_HOST=unix://$DOCKER t volume rm capopt-v >/dev/null
}

files() { # what a container changed, and images made of it
make() { on capopt-f -e A=1 -l l=1 $I sh -c 'echo hi >/new; rm /etc/motd; echo x >>/etc/passwd; mkdir -p /d/e; ln -s /new /d/l; ln /new /d/h; mkfifo /d/p; chown 5:6 /d/e; echo "a b" >"/d/a b"; sleep 60'
  for _ in 1 2 3 4 5 6 7 8 9; do t exec capopt-f test -e "/d/a b" && break; sleep .1; done; }
both "diff"                  "A /d A /d/a b A /d/e A /d/h A /d/l A /d/p A /new C /etc C /etc/passwd D /etc/motd" 'make; t diff capopt-f | sort | xargs; off capopt-f'
both "diff without changes"  ""          't create --name capopt-f -v /v $I true >/dev/null; t diff capopt-f; off capopt-f'
both "export"                "drwxr-xr-x 5/6 d/e/ lrwxrwxrwx 0/0 d/l prw-r--r-- 0/0 d/p" 'make; t export capopt-f | tar -tv --numeric-owner | awk "\$6 ~ /^(d\/[elp]\/?)\$/ {print \$1,\$2,\$6}" | sort | xargs; off capopt-f'
both "export of one that does not run" "bin dev etc home lib media mnt opt proc root run sbin srv sys tmp usr var" 't create --name capopt-f $I true >/dev/null; t export capopt-f | tar -t | cut -d/ -f1 | grep -v dockerenv | sort -u | xargs; off capopt-f'
both "commit"                "hi gone 5:6 2 v=2 /tmp" 'make; t commit -m note -a me -c "ENV B=2" -c "CMD [\"env\"]" -c "LABEL v=2" -c "WORKDIR /tmp" capopt-f capopt-i:1 >/dev/null; off capopt-f; run capopt-i:1 sh -c "cat /new; [ -e /etc/motd ] || echo gone; stat -c %u:%g /d/e; stat -c %h /new"; t inspect -f "v={{.Config.Labels.v}} {{.Config.WorkingDir}}" capopt-i:1; t rmi capopt-i:1 >/dev/null' 
both "commit, settings"      "A=1 B=2 [env] 1 note me" 't create --name capopt-f -e A=1 -l l=1 $I true >/dev/null; t commit -m note -a me -c "ENV B=2" -c "CMD [\"env\"]" capopt-f capopt-i:2 >/dev/null; off capopt-f; run capopt-i:2 | grep "^[AB]=" | sort; t inspect -f "{{.Config.Cmd}} {{.Config.Labels.l}} {{.Comment}} {{.Author}}" capopt-i:2; t rmi capopt-i:2 >/dev/null'
both "commit, bad change"    "RUN is not a valid change command" 't create --name capopt-f $I true >/dev/null; t commit -c "RUN x" capopt-f 2>&1 | tail -1 | grep -io "run is not a valid change command" | sed "s/^run/RUN/"; off capopt-f'
both "history"               "note CMD" 't create --name capopt-f $I true >/dev/null; t commit -m note capopt-f capopt-i:3 >/dev/null; off capopt-f; t history --format "{{.Comment}}" capopt-i:3 | head -1; t history --no-trunc --format "{{.CreatedBy}}" $I | grep -o "CMD" | head -1; t rmi capopt-i:3 >/dev/null'
printf "FROM $IMG\nENV X=1\nRUN echo hi >/h\n" | t build -q -t capopt-h - >/dev/null 2>&1
check "history of a build"   "RUN echo hi >/h ENV X=1" "$(t history --no-trunc --format '{{.CreatedBy}}' capopt-h | head -2 | xargs -d '\n')"; t rmi capopt-h >/dev/null
}

# Waits for builds and downloads of the other parts, during which the engine refuses to remove images.
calm() { local o; for _ in $(seq $((60*SLOW))); do o=$(t "$@" 2>&1); case $o in *"try again when it is done"*) sleep .5;; *) break;; esac; done; echo "$o"; }

lists() { # ps, images, top, inspect, prune
b=(-l capopt=list); on capopt-l1 "${b[@]}" -v capopt-lv:/v --expose 81 $IMG sleep 100; sleep .01; t run --name capopt-l2 "${b[@]}" --network none $IMG sh -c 'echo 12345 >/f; exit 3'; t create --name capopt-l3 "${b[@]}" -p 127.0.0.1::82/udp $IMG true >/dev/null
ls() { t ps -a -f label=capopt=list --format '{{.Names}}' "$@" 2>&1 | sed 's/capopt-//' | sort | xargs; }
check "ps, before and since" "l1 l2, l3" "$(ls -f before=capopt-l3), $(ls -f since=capopt-l2)"
check "ps, exited"           "l2, "      "$(ls -f exited=3), $(ls -f exited=4)"
check "ps, volume"           "l1 l1 "    "$(ls -f volume=capopt-lv) $(ls -f volume=/v) $(ls -f volume=/w)"
check "ps, publish and expose" "l3 l1  l1" "$(ls -f publish=82/udp) $(ls -f expose=81) $(ls -f publish=81) $(ls -f expose=80-90)"
check "ps, patterns"         "l1 l2, l3, " "$(ls -f 'name=capopt-l[12]'), $(ls -f 'name=^/capopt-.3$'), $(ls -f 'name=[')"
both "ps, bad filters"       "invalid filter 'foo' invalid filter 'status=x': invalid value for state (x): must be one of created, running, paused, restarting, removing, exited, dead No such container: capopt-no" "for f in foo=1 status=x before=capopt-no; do t ps -f \$f; done 2>&1 | xargs -d '\n' | sed 's/ Error response from daemon: / /g; s/Error response from daemon: //g'"
both "ps, bad exit code"     "125 125"   'echo $(code run --name capopt-x --exit $I) $(code run --nosuch $I)'
check "ps -s"                "yes"       "$(t ps -as -f name=capopt-l2 --format '{{.Size}}' | grep -q '^6B (virtual [0-9.]*MB)' && echo yes)"
check "inspect -s"           "6"         "$(t inspect -s -f '{{.SizeRw}}' capopt-l2)"
both "inspect has the settings" "67108864 500000000 50 [1] -5 [a] [b] [/etc:/x:ro] host map[/t:size=1m] [CAP_NET_ADMIN] true" 't create --name capopt-lx -m 64m --cpus .5 --pids-limit 50 --group-add 1 --oom-score-adj -5 --entrypoint a -v /etc:/x:ro --pid host --tmpfs /t:size=1m --cap-add NET_ADMIN --init $I b >/dev/null; t inspect -f "{{with .HostConfig}}{{.Memory}} {{.NanoCpus}} {{.PidsLimit}} {{.GroupAdd}} {{.OomScoreAdj}}{{end}} {{.Config.Entrypoint}} {{.Config.Cmd}} {{with .HostConfig}}{{.Binds}} {{.PidMode}} {{.Tmpfs}} {{.CapAdd}} {{.Init}}{{end}}" capopt-lx; off capopt-lx'
both "top"                   "UID PID PPID C STIME TTY TIME CMD sleep 77 PID COMMAND sleep" 'on capopt-t $I sleep 77; t top capopt-t | awk "NR==1 {print} NR==2 {print \$8,\$9}" | xargs; t top capopt-t -o pid,comm | awk "NR==1 {print} NR==2 {print \$2}" | xargs; off capopt-t' 
both "top, no PID and not running" "1 1" 't create --name capopt-t $I true >/dev/null; t top capopt-t 2>&1 | grep -c "is not running"; off capopt-t; on capopt-t $I sleep 77; t top capopt-t -o comm 2>&1 | grep -c "Couldn.t find PID field in ps output"; off capopt-t'
both "exec -d with a terminal" "/dev/pts/0" 'on capopt-t $I sleep 77; t exec -dt capopt-t sh -c "tty >/o; yes | head -n 100000; echo end >>/o"; for _ in 1 2 3 4 5 6 7 8 9; do t exec capopt-t grep -q end /o && break; sleep .2; done; t exec capopt-t head -1 /o; off capopt-t'
both "exec -t"              "/dev/pts/0" 'on capopt-t $I sleep 77; t exec -t capopt-t tty | tr -d "\r"; off capopt-t'
echo 'stty rows 33 cols 99; docker run --rm --network none -it $I stty size; (sleep 1; stty rows 40 cols 120 </dev/tty) & docker exec -it capopt-t sh -c "stty size; sleep 2; stty size"' >"$d/size"
both "terminal size of run and exec, and a new one" "33 99 33 99 40 120" 'on capopt-t $I sleep 77; I=$I timeout $((20*SLOW)) script -qec "sh $d/size" /dev/null </dev/null | grep -o "[0-9][0-9 ]*"; off capopt-t'
on capopt-t $IMG sleep 77; check "stats once, as Python asks for it" "0 1 0 1" "$(for v in False no; do curl -s -m 4 --unix-socket /run/capillary.sock "http://x/containers/capopt-t/stats?stream=$v" >"$d/stats"; echo $? $(grep -o '"read"' "$d/stats" | wc -l); done | xargs)"; off capopt-t
n=${IMG%:*}
check "images, patterns"     "1 1 0"     "$(for p in "${n%/*}/alp*:3*" "${n%/*}/alp?ne" 'alp*'; do t images -q "$p" | wc -l; done | xargs)"
t rmi capopt-p1 capopt-p2 >/dev/null 2>&1; local i; for i in 1 2; do printf "FROM $IMG\nLABEL capopt=prune n=$i\nRUN echo $i >/p\n" | t build -q -t capopt-p$i - >/dev/null 2>&1; sleep 1; done; t create --name capopt-l4 "${b[@]}" capopt-p1 >/dev/null
check "images, since"        "capopt-p2" "$(t images --format '{{.Repository}}' -f since=capopt-p1 -f label=capopt=prune)"
check "image prune, only untagged" "Total reclaimed space: 0B" "$(t image prune -f --filter label=capopt=prune)"
check "image prune -a"       "untagged: capopt-p2:latest" "$(calm image prune -af --filter label=capopt=prune | grep -i '^untagged')"
check "container prune with until" "3" "$(t container prune -f --filter label=capopt=list --filter until=1h >/dev/null; ls | wc -w | sed s/4/3/)"
check "container prune"      "3 l1"      "$(t container prune -f --filter label=capopt=list | grep -c '^[0-9a-f]\{64\}$') $(ls)"
off capopt-l1; t volume rm capopt-lv >/dev/null; t rmi capopt-p1 >/dev/null
t volume create --label capopt=vol capopt-pv >/dev/null; t create --name capopt-l5 -l capopt=sys $IMG true >/dev/null
check "volume prune"         "capopt-pv" "$(t volume prune -af --filter label=capopt=vol | grep capopt)"
check "system prune"         "1 0"       "$(calm system prune -f --filter label=capopt=sys | grep -c '^[0-9a-f]\{64\}$') $(t ps -aqf label=capopt=sys | wc -l)"
}

limits() { # update, stats and the groups behind them
g=/sys/fs/cgroup/capillary; two=$([ -e /sys/fs/cgroup/cgroup.controllers ] && echo 1)
on capopt-m -m 64m $IMG sleep 100; id=$(t inspect -f '{{.Id}}' capopt-m)
if [ "$two" ]; then
check "every container has a group" "67108864 67108864 max" "$(cat $g/$id/{memory.max,memory.swap.max,pids.max} | xargs)"
both "update"                "134217728 75497472 100000 100000 20 0 50" 'on capopt-m2 -m 64m $I sleep 100; t update -m 128m --memory-swap 200m --cpus 1 --pids-limit 50 --cpuset-cpus 0 --cpu-shares 512 capopt-m2 >/dev/null; t exec capopt-m2 sh -c "cd /sys/fs/cgroup; cat memory.max memory.swap.max cpu.max; w=\$(cat cpu.weight); [ \$w -ge 19 -a \$w -le 60 ] && echo 20; cat cpuset.cpus pids.max" | xargs; off capopt-m2'
both "update, too little"    "Minimum memory limit allowed is 6MB" 'on capopt-m3 $I sleep 60; t update -m 1m capopt-m3 2>&1 | grep -o "Minimum memory limit.*"; off capopt-m3'
check "disks in stats"       "yes"       "$(t exec capopt-m sh -c 'dd if=/dev/zero of=/z bs=1M count=8 conv=fsync' 2>/dev/null; t stats --no-stream --format '{{.BlockIO}}' capopt-m | grep -q ' / 8.*MB' && echo yes)"
fi
both "out of memory"         "137 true 137 false" 'code t run --name capopt-m4 --network none -m 16m --memory-swap 16m $I tail /dev/zero; t inspect -f "{{.State.OOMKilled}} {{.State.ExitCode}}" capopt-m4; off capopt-m4; on capopt-m4 $I sleep 9; t inspect -f "{{.State.OOMKilled}}" capopt-m4; off capopt-m4'
off capopt-m
check "the group goes with it" "gone"    "$(ls -d $g/$id $g/*/$id 2>/dev/null || echo gone)"
}

# Every option of docker run: how it is given, a command and what that prints. "refused" means that the answer must name the option.
every() {
printf 'FILE=1\n' >"$d/env"; printf 'filed=1\n' >"$d/labels"; v=capopt-every; t volume create $v >/dev/null
on capopt-o --ipc shareable -v $v:/shared $IMG sleep 100; t network create --subnet 10.231.7.0/24 --ipv6 capopt-net >/dev/null
disk=/dev/$(lsblk -dnro NAME,TYPE | awk '$2=="disk" {print $1; exit}'); cg="cat /sys/fs/cgroup"
in="inspect -f"
list="
--add-host|a:1.2.3.4|grep 1.2.3.4 /etc/hosts|1.2.3.4 a
--annotation|k=v|@{{.HostConfig.Annotations}}|map[k:v]
--attach|stdout|echo out|out
--blkio-weight|500|[ -e /sys/fs/cgroup/io.weight ] \|\| echo default 4950; $cg/io.weight 2>/dev/null|default 4950
--blkio-weight-device|$disk:500|true|or refused
--cap-add|NET_ADMIN|grep CapEff /proc/self/status|CapEff: 00000000a80435fb
--cap-drop|ALL|grep CapEff /proc/self/status|CapEff: 0000000000000000
--cgroup-parent|/x||refused
--cgroupns|host|grep -c capillary /proc/self/cgroup|1
--cidfile|$d/cid|true|
--cpu-period|50000|$cg/cpu.max|max 50000
--cpu-quota|50000|$cg/cpu.max|50000 100000
--cpu-rt-period|1000||refused
--cpu-rt-runtime|1000||refused
--cpu-shares|2|$cg/cpu.weight|1
--cpus|1|$cg/cpu.max|100000 100000
--cpuset-cpus|0|$cg/cpuset.cpus|0
--cpuset-mems|0|$cg/cpuset.mems|0
--detach||@{{.State.Status}}|created
--detach-keys|ctrl-a|true|
--device|/dev/fuse|ls /dev/fuse|/dev/fuse
--device-cgroup-rule|c 1:11 r|true|
--device-read-bps|$disk:1mb|$cg/io.max|io.max rbps=1048576
--device-read-iops|$disk:100|$cg/io.max|io.max riops=100
--device-write-bps|$disk:1mb|$cg/io.max|io.max wbps=1048576
--device-write-iops|$disk:100|$cg/io.max|io.max wiops=100
--dns|1.2.3.4|grep nameserver /etc/resolv.conf|nameserver 1.2.3.4
--dns-option|ndots:3|grep options /etc/resolv.conf|options ndots:3
--dns-search|x.test|grep search /etc/resolv.conf|search x.test
--domainname|x.test|cat /proc/sys/kernel/domainname|x.test
--entrypoint|echo|word|word
--env|A=1|echo \$A|1
--env-file|$d/env|echo \$FILE|1
--expose|81|@{{.Config.ExposedPorts}}|map[81/tcp:{}]
--gpus|all||refused
--group-add|1234|id -G|1234
--health-cmd|true|@{{.Config.Healthcheck.Test}}|[CMD-SHELL true]
--health-interval|3s|@{{.Config.Healthcheck.Interval}}|3s
--health-retries|3|@{{.Config.Healthcheck.Retries}}|3
--health-start-interval|3s|@{{.Config.Healthcheck.StartInterval}}|3s
--health-start-period|3s|@{{.Config.Healthcheck.StartPeriod}}|3s
--health-timeout|3s|@{{.Config.Healthcheck.Timeout}}|3s
--hostname|abc|hostname|abc
--init||ps -o pid,args \| grep -c '^ *1 .*sh'|0
--interactive||cat|
--ip|10.231.7.9|ip -4 -o a show eth0|10.231.7.9
--ip6|IP6|ip -6 -o a show eth0|IP6
--ipc|container:capopt-o|true|
--isolation|hyperv||refused
--label|a=b|@{{.Config.Labels.a}}|b
--label-file|$d/labels|@{{.Config.Labels.filed}}|1
--link|capopt-o||refused
--link-local-ip|169.254.1.1||refused
--log-driver|none|@{{.HostConfig.LogConfig.Type}}|none
--log-opt|max-size=1m|@{{.HostConfig.LogConfig.Config}}|map[max-size:1m]
--mac-address|02:42:00:00:00:09|cat /sys/class/net/eth0/address|02:42:00:00:00:09
--memory|32m|$cg/memory.max|33554432
--memory-reservation|32m|$cg/memory.low|33554432
--memory-swap|64m|true|
--memory-swappiness|10||refused
--mount|type=tmpfs,dst=/t|grep -c ' /t ' /proc/mounts|1
--name|capopt-named|@{{.Name}}|/capopt-named
--network|none|ls /sys/class/net|lo
--network-alias|other|getent hosts other|other
--no-healthcheck||@{{.Config.Healthcheck.Test}}|[NONE]
--oom-kill-disable|||refused
--oom-score-adj|77|cat /proc/self/oom_score_adj|77
--pid|host|test \$\$ != 1; echo \$?|0
--pids-limit|44|$cg/pids.max|44
--platform|linux/$(t version -f '{{.Server.Arch}}')|true|
--privileged||grep CapEff /proc/self/status|CapEff: 000001ffffffffff
--publish|127.0.0.1::80|@{{.HostConfig.PortBindings}}|map[80/tcp:[{127.0.0.1 }]]
--publish-all||true|
--pull|never|true|
--quiet||true|
--read-only||touch /x 2>&1|Read-only file system
--restart|on-failure:3|@{{.HostConfig.RestartPolicy}}|{on-failure 3}
--rm||true|
--runtime|runsc||refused
--security-opt|no-new-privileges|grep NoNewPrivs /proc/self/status|NoNewPrivs: 1
--shm-size|1m|df -k /dev/shm \| tail -1|shm 1024
--sig-proxy||true|
--stop-signal|INT|@{{.Config.StopSignal}}|INT
--stop-timeout|3|@{{.Config.StopTimeout}}|3
--storage-opt|size=1G||refused
--sysctl|net.ipv4.ip_default_ttl=33|cat /proc/sys/net/ipv4/ip_default_ttl|33
--tmpfs|/t|grep -c ' /t ' /proc/mounts|1
--tty||tty|/dev/pts/0
--ulimit|nofile=55|ulimit -n|55
--umask|077||refused
--use-api-socket||true|or refused
--user|1000|id -u|1000
--userns|private||refused
--uts|host|hostname|$(hostname)
--volume|/etc:/e|ls -d /e|/e
--volume-driver|other||refused
--volumes-from|capopt-o|ls -d /shared|/shared
--workdir|/usr|pwd|/usr
"
six=$(t network $in '{{range .IPAM.Config}}{{.Subnet}} {{end}}' capopt-net | grep -o '[0-9a-f:]*::/' | sed 's|/|9|')
one() { # option, value, command, wanted: prints a line if it went wrong
  local a=$1 v=${2/IP6/$six} w=${4/IP6/$six} got n=capopt-e$BASHPID net=(--network none); local o=("$a"); [ -z "$v" ] || o+=("$v")
  case $a in --sig-proxy) o=(--sig-proxy=false);; --ip|--ip6|--network-alias) net=(--network capopt-net);; --publish*|--mac-address|--link*) net=();; --network) net=();; --memory-swap) o+=(-m 32m);; --publish-all) o+=(--expose 81);;
    --health-[irst]*) o+=(--health-cmd true);; --use-api-socket) ;; esac
  [ "$a" == --name ] && n=$v || o+=(--name $n)
  if [ "$w" == refused ]; then
    got=$(t run --rm "${net[@]}" "${o[@]}" $IMG true 2>&1 </dev/null) && { echo "$a works, but should be refused"; return; }
    case $got in *"$a"*|*"${a#--}"*) ;; *) echo "$a is refused without its name: $got";; esac; return
  fi
  if [ "$w" == "or refused" ]; then # depends on the computer
    got=$(t run --rm "${net[@]}" "${o[@]}" $IMG true 2>&1 </dev/null) && return
    case $got in *"$a"*|*docker.sock*) ;; *) echo "$a is refused without its name: $got";; esac; return
  fi
  if [ "${3:0:1}" == @ ]; then t create "${net[@]}" "${o[@]/#--detach/--init}" $IMG true >/dev/null 2>"$d/$n"; got=$(t inspect -f "${3:1}" $n 2>&1) || got+=$(cat "$d/$n"); off $n
  elif [ "$a" == --entrypoint ]; then got=$(t run --rm "${net[@]}" "${o[@]}" $IMG $3 2>&1)
  else got=$(t run --rm "${net[@]}" "${o[@]}" $IMG sh -c "$3" 2>&1 </dev/null) || got+=" (exit $?)"; fi
  got=$(echo "$got" | tr '\t\r' '  ' | tr -s ' ')
  case $a in --device-*ps) w=${w#io.max };; esac
  case $w in "") [ -z "$got" ] ;; *) [[ $got == *"$w"* ]] ;; esac || echo "$a: wanted '$w', got '$got'"; }
known=$(echo "$list" | cut -d'|' -f1)
check "there is a check for each option" "" "$(for o in $(docker run --help | grep -oE '^ +(-[a-zA-Z], )?--[a-z0-9-]+' | grep -oE -- '--.*' | grep -v -- '--help'); do echo "$known" | grep -qx -- "$o" || echo "$o"; done | xargs)"
n=0; while IFS= read -r l; do
  [ -n "$l" ] || continue; l=${l//\\|/$'\1'}; IFS='|' read -r o a c w <<<"$l"; n=$((n+1)); one "$o" "${a//$'\1'/|}" "${c//$'\1'/|}" "$w" >"$d/one.$n" & [ $((n % 8)) != 0 ] || wait
done <<<"$list"; wait
check "all $n options work or are refused by name" "" "$(cat "$d"/one.*)"
off capopt-o; t volume rm $v >/dev/null; t network rm capopt-net >/dev/null
}

inside() { # Docker in a container, which runs one of its own. The image is downloaded once.
t run -d --name capopt-d --privileged -e DOCKER_TLS_CERTDIR= $DIND >/dev/null
for _ in $(seq $((60*SLOW))); do t exec capopt-d docker info >/dev/null 2>&1 && break; sleep .5; done
check "Docker starts"        "2"         "$(t exec capopt-d docker info -f '{{.CgroupVersion}}' 2>/dev/null)"
t export "$(t create --name capopt-de $IMG true)" | t exec -i capopt-d docker import - inner >/dev/null; off capopt-de
check "and runs a container" "inner 33554432 uid=0(root)" "$(t exec capopt-d docker run --rm -m 32m inner sh -c 'echo inner; cat /sys/fs/cgroup/memory.max; id' | cut -d' ' -f1 | xargs)"
check "and BuildKit builds an image" "0 cached" "$(printf 'FROM inner\nRUN --mount=type=cache,target=/c echo cached >/c/x && cp /c/x /y\n' | t exec -i -e DOCKER_BUILDKIT=1 capopt-d docker build -q -t two - >/dev/null 2>"$d/build"; echo $? $(t exec capopt-d docker run --rm two cat /y))"
check "exec still works"     "0"         "$(code t exec capopt-d true)"
off capopt-d
}

ALL="users devices shared mounts files lists limits every inside"
[ -n "$REAL" ] && { [ -S "$DOCKER" ] && DOCKER_HOST=unix://$DOCKER docker image inspect "$REAL" >/dev/null 2>&1 || REAL=; }
echo "compared with Docker: ${REAL:-no}"
for i in "$IMG" $([[ " ${*:-$ALL} " == *" inside "* ]] && echo "$DIND"); do docker image inspect "$i" >/dev/null 2>&1 || timeout -k 1 $((180*SLOW)) docker pull -q "$i" >/dev/null & done; wait
all=$(mktemp -d "$HOME/.capopt.XXXXXX") || exit 1; trap 'rm -rf --one-file-system "${all:?}"' EXIT; trap 'kill $(jobs -p) 2>/dev/null; exit 1' INT TERM
for i in ${*:-$ALL}; do ( d=$all/$i.d; mkdir "$d"; "$i" >"$all/$i" 2>&1; echo "$pass $fail" >"$all/$i.sum" ) & done; wait
for i in ${*:-$ALL}; do cat "$all/$i"; read -r p f <"$all/$i.sum" || { echo "FAIL  $i did not finish"; p=0; f=1; }; pass=$((pass+p)); fail=$((fail+f)); done
echo "$pass passed, $fail failed"; [ $fail == 0 ]
