#!/bin/bash
# Checks logins, private pulls, push, and downloads that go wrong. Needs root, the Docker CLI and a running capillary daemon.
# Takes less than a minute. It uses a registry:2 container with a login on port 5017, and tests/registry.py on 5018 and 5019.
# REAL=1 also starts a second, private dockerd, if there is one, to pull and run what was pushed. LOG=FILE names the engine's log,
# to look for passwords in it. Name parts to run only those: tests/registry.sh push broken
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock DOCKER_BUILDKIT=0
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
REG=${REG:-mirror.gcr.io/library/registry:2}
CAPS=${CAPS:-mirror.gcr.io/library/caddy:2} # its program has a file capability
DEV=${DEV:-mirror.gcr.io/library/oraclelinux:9-slim} # its layer has device files
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
SLOW=${SLOW:-1}
PASS=geheim-7Kq; R=localhost:5017; F=localhost:5018; ROOT=/var/lib/capillary
pass=0; fail=0
t() { timeout -k 1 $((40*SLOW)) docker "$@"; }
run() { t run --rm --network none "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
login() { printf %s "$2" | t login -u "$1" --password-stdin "$3" 2>&1; }
says() { t "${@:2}" 2>&1 | grep -c -- "$1"; } # how many lines say this
id() { t image inspect -f '{{.Id}}' "$1"; }
as_nobody() { DOCKER_CONFIG=$all/none "$@"; }
file() { cat "$ROOT/layers/$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["layers"][-1])' "$ROOT/images/${1//\//%}.json")/$2"; } # of an image's last layer

login_() {
check "wrong password"       "1"         "$(DOCKER_CONFIG=$all/none login tester wrong $R | grep -c 'incorrect username or password')"
check "wrong user"           "1"         "$(DOCKER_CONFIG=$all/none login nobody $PASS $R | grep -c 'incorrect username or password')"
check "wrong password with tokens" "1"   "$(DOCKER_CONFIG=$all/none login tester wrong $F | grep -c 'incorrect username or password')"
check "not a registry"       "1"         "$(DOCKER_CONFIG=$all/none login a b localhost:1 | grep -c 'could not reach localhost:1')"
ip=$(t inspect -f '{{.NetworkSettings.IPAddress}}' regserver)
check "no plain http to other addresses" "1 1" "$(DOCKER_CONFIG=$all/none login tester $PASS "$ip:5000" | grep -c -- "--insecure-registry $ip:5000") $(says "--insecure-registry $ip:5000" pull "$ip:5000/t/x")"
check "closed without a login" "1 1"     "$(as_nobody says 'needs a login' pull $F/private/x) $(as_nobody says 'needs a login\|wants a login\|not found' pull $R/no/x)"
check "pull with a token"    "ok"        "$(t pull -q $F/private/x >/dev/null && echo ok)"
# As `az acr login` leaves it behind.
mkdir "$d/token"; echo "{\"auths\":{\"$F\":{\"auth\":\"$(printf '00000000-0000-0000-0000-000000000000:' | base64 -w0)\",\"identitytoken\":\"erneuert-3Zx\"}}}" >"$d/token/config.json"
check "pull with an identity token" "ok" "$(DOCKER_CONFIG=$d/token t pull -q $F/refresh/x >/dev/null && echo ok)"
}

push() { # to a registry with a login, and back
for i in "$IMG" "$CAPS" "$DEV"; do t tag "$i" "$R/t/$(basename "$i")"; done
a=$R/t/$(basename "$IMG"); c=$R/t/$(basename "$CAPS"); e=$R/t/$(basename "$DEV")
check "push needs a login"   "1"         "$(as_nobody says 'push access denied' push "$a")"
t push -q "$a" >/dev/null & t push -q "$c" >/dev/null & t push "$e" >"$d/dev"; wait
check "push says the digest" "1"         "$(grep -c 'digest: sha256:[0-9a-f]* size: [0-9]*$' "$d/dev")"
check "digest in inspect"    "$(sed -n 's/.*digest: \(sha256:[0-9a-f]*\) .*/\1/p' "$d/dev")" "$(t image inspect -f '{{index .RepoDigests 0}}' "$e" | cut -d@ -f2)"
check "nothing goes up twice" "0 yes"    "$(t push "$c" >"$d/again"; echo -n "$(grep -c ": Pushed" "$d/again") "; grep -q 'already exists' "$d/again" && echo yes)"
check "missing image"        "1"         "$(says 'does not exist locally' push $R/t/none)"
printf 'FROM %s\nRUN mkdir -p /opt/deep/a /gone && echo built >/opt/deep/a/f && ln /opt/deep/a/f /opt/hard && ln -s f /opt/deep/a/soft && mkfifo /opt/pipe && chown 7:8 /opt/hard\nRUN rm -r /etc/apk /gone && rm -r /opt/deep && mkdir /opt/deep && echo new >/opt/deep/n\nCOPY --chown=5:6 é long /to/\nENV A=b\nLABEL k=v\nEXPOSE 80\nUSER 5\nCMD ["cat","/to/é"]\n' "$IMG" >"$d/Dockerfile"
mkdir "$d/long"; echo accent >"$d/é"; echo l >"$d/long/$(printf 'n%.0s' $(seq 130))"
t build -q -t $R/t/own "$d" >/dev/null 2>&1
look='cat /opt/deep/n; ls /opt/deep /etc/apk /gone 2>/dev/null | xargs; stat -c "%u %g %h %F" /opt/hard /opt/pipe /to/*; ls /to; echo $A; id -u'
before=$(run $R/t/own sh -c "$look")
check "push an image built here" "1"     "$(says 'digest: sha256' push $R/t/own)"
check "the base is not uploaded again" "0" "$(t push $R/t/own | grep -c ': Pushed')"
# Two platforms under one name go up as one image.
for i in amd64 arm64; do echo $i >"$d/for"; tar c -C "$d" for | t import --platform linux/$i - $R/t/both >/dev/null; done
t push -q $R/t/both >/dev/null; t rmi $R/t/both >/dev/null
both=$(for i in arm64 amd64; do t pull -q --platform linux/$i $R/t/both >/dev/null; t create --platform linux/$i --name regboth $R/t/both x >/dev/null 2>&1; t cp regboth:/for - | tar xO; t rm regboth >/dev/null; done | xargs)
check "push for two platforms" "arm64 amd64" "$both"
ids="$(id "$IMG") $(id "$CAPS") $(id "$DEV")"
t rmi "$IMG" "$CAPS" "$DEV" "$a" "$c" "$e" $R/t/own >/dev/null; t builder prune -af >/dev/null 2>&1
as_nobody t pull -q "$a" >/dev/null 2>&1; check "pull needs a login" "1" "$?"
t pull -q "$a" >/dev/null & t pull -q "$c" >/dev/null & t pull -q "$e" >/dev/null & t pull -q $R/t/own >/dev/null; wait
check "images keep their IDs" "$ids"     "$(id "$a") $(id "$c") $(id "$e")"
check "run after a pull"     "hi"        "$(run "$a" echo hi)"
check "built image is the same" "$before" "$(run $R/t/own sh -c "$look")"
check "built image, settings" "accent v" "$(run $R/t/own) $(t image inspect -f '{{.Config.Labels.k}}' $R/t/own)"
check "file capabilities"    "cap_net_bind_service" "$(caps_of "$c" /usr/bin/caddy)"
check "device files stay in the image" "1" "$(t rmi "$e" >/dev/null; says 'Left out .* device files' pull "$e")"
t tag "$a" "$IMG"; t tag "$c" "$CAPS"; t tag "$e" "$DEV"
printf 'FROM %s\nCOPY --from=%s /usr/bin/caddy /c\n' "$a" "$c" >"$d/Dockerfile"
check "build from private images" "cap_net_bind_service" "$(t rmi "$a" >/dev/null; t build -q -t $R/t/two "$d" >/dev/null 2>&1; caps_of $R/t/two /c)"
as_nobody t rmi "$a" >/dev/null 2>&1; check "build without a login" "1" "$(as_nobody says 'needs a login' build --pull "$d")"
t create --name regcp --network none "$c" true >/dev/null; t cp regcp:/usr/bin/caddy - >"$d/c.tar"; t rm regcp >/dev/null
t create --name regcp --network none "$IMG" true >/dev/null; t cp - regcp:/opt <"$d/c.tar"; t commit regcp >/dev/null 2>&1
check "docker cp keeps capabilities" "1 cap_net_bind_service" "$(grep -a -c 'SCHILY.xattr.security.capability=' "$d/c.tar") $(cap "$(ls $ROOT/containers/"$(t inspect -f '{{.Id}}' regcp)"/upper/opt/caddy)")"
t rm regcp >/dev/null
if docker compose version >/dev/null 2>&1; then
  mkdir "$d/comp"; printf 'services:\n  a:\n    image: %s\n    command: echo from-compose\n    network_mode: none\n  b:\n    build: .\n    image: %s/t/composed\n    network_mode: none\n    command: "true"\n' "$c" $R >"$d/comp/compose.yaml"; printf 'FROM %s\n' "$a" >"$d/comp/Dockerfile"
  t rmi "$c" "$a" >/dev/null 2>&1
  check "Compose pulls and builds" "1"   "$(cd "$d/comp" && t compose -p regcomp up 2>&1 | grep -c '| from-compose')"
  check "Compose pushes"     "ok"        "$(cd "$d/comp" && t compose -p regcomp push b >/dev/null 2>&1 && echo ok)"
  (cd "$d/comp" && t compose -p regcomp down >/dev/null 2>&1)
fi
}
cap() { python3 -I -c 'import os,struct,sys
v = os.getxattr(sys.argv[1], "security.capability"); print("cap_net_bind_service" if struct.unpack("<I", v[4:8])[0] == 1 << 10 else v.hex())' "$1" 2>&1 | tail -1; }
caps_of() { # an image and a file in it, as a container sees it
  local c; c=$(t run -d --network none "$1" sleep 30); cap "/proc/$(t inspect -f '{{.State.Pid}}' "$c")/root$2"; t rm -f "$c" >/dev/null; }

formats() { # what a layer can be
if command -v zstd >/dev/null; then
  for i in plain named-gzip window; do t pull -q $F/zstd/$i >/dev/null; check "zstd: $i" "400000 fine" "$(file $F/zstd/$i:latest words | wc -l) $(file $F/zstd/$i:latest x)"; done
  t tag $F/zstd/plain $R/z/x; t push -q $R/z/x >/dev/null; want=$(id $F/zstd/plain); t rmi $F/zstd/plain $R/z/x >/dev/null
  check "zstd image after a push" "$want" "$(t pull -q $R/z/x >/dev/null; id $R/z/x)"
  check "zstd: cut off"      "1"         "$(says 'truncated zstd\|corrupt zstd' pull $F/bad/zstd)"
  check "zstd: too much memory" "1"      "$(says 'more than 128 MiB' pull $F/bad/window)"
else echo "skipped: zstd layers, because the zstd program is not installed"; fi
check "left out by name"     "1"         "$(says '1 device file, the attribute security.selinux, the attribute trusted.overlay.redirect\|1 device file, the attribute trusted.overlay.redirect, the attribute security.selinux' pull $F/odd/x)"
l=$ROOT/layers/$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["layers"][0])' "$ROOT/images/${F//\//%}%odd%x:latest.json")
check "attributes"           "kept ['user.note']" "$(python3 -I -c 'import os,sys; print(os.getxattr(sys.argv[1], "user.note").decode(), os.listxattr(sys.argv[1]))' "$l/d/x")"
check "date of a folder"     "1000000000" "$(stat -c %Y "$l/d")"
check "a file that comes twice" "the second" "$(cat "$l/x")"
t tag $F/odd/x $R/odd/x; t push -q $R/odd/x >/dev/null; t rmi $F/odd/x $R/odd/x >/dev/null; t pull -q $R/odd/x >/dev/null
l=$ROOT/layers/$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["layers"][0])' "$ROOT/images/${R//\//%}%odd%x:latest.json")
check "a named pipe"         "fifo 7 620 1000000000" "$(stat -c '%F %u %a %Y' "$l/pipe")"
check "the same after a push" "kept the second 2 long accent" "$(python3 -I -c 'import os,sys; print(os.getxattr(sys.argv[1], "user.note").decode())' "$l/d/x") $(cat "$l/x") $(stat -c %h "$l/same") $(cat "$l/$(printf 'n%.0s' $(seq 120))") $(cat "$l/é")"
check "a layer that comes twice" "below" "$(t pull -q $F/odd/twice >/dev/null; t create --name regtwice --network none $F/odd/twice >/dev/null; t cp regtwice:/x - | tar xO; t rm regtwice >/dev/null)"
}

shared() { # an image goes while another one that is on its way needs its layer
t pull -q $F/late/one >/dev/null; t pull -q $F/late/two >/dev/null & sleep 1
t rmi $F/late/one >/dev/null; [ -z "$(t images -q $F/late/two)" ] || echo "the pull was over too early"; wait $!
t create --name regcp --network none $F/late/two x >/dev/null; k=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["layers"][0])' "$ROOT/images/${F}%late%two:latest.json")
check "a layer that a pull relies on stays" "kept" "$(t cp regcp:/common - | tar xO)"
t rm regcp >/dev/null; t rmi $F/late/two >/dev/null; check "the layer goes with the last image" "0 0" "$(cat $ROOT/holds/* 2>/dev/null | grep -c "$k") $(ls $ROOT/layers | grep -c "$k")"
}

moved() { # a tag that is another image the next time
t pull -q $F/moved/x >/dev/null; one=$(id $F/moved/x); t create --name regmoved --network none $F/moved/x x >/dev/null
t pull -q $F/moved/x >/dev/null; c=$(t inspect -f '{{.Image}}' regmoved)
check "the old image stays"  "$one [] 2" "$(t image inspect -f '{{.Id}} {{.RepoTags}}' "$c") $(file $F/moved/x:latest x)"
t rm regmoved >/dev/null; check "until it is removed" "Deleted: $one" "$(t rmi "$one")"
}

pulls() { # how layers arrive: progress, side by side, and only once
api() { exec curl -s -X POST --unix-socket /run/capillary.sock "http://x/images/create?fromImage=$1"; }
(api $F/steps/x:latest) >"$d/steps"
check "progress in bytes"    "rises to the end" "$(python3 -I - "$d/steps" <<'P'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
of = {}
for r in rows:
    if r.get("status") == "Downloading": of.setdefault(r["id"], []).append((r["progressDetail"]["current"], r["progressDetail"]["total"]))
big = max(of.values(), key=lambda v: v[0][1])
now = [c for c, _ in big]
print("rises" if now == sorted(set(now)) and len(now) > 3 else now, "to the end" if now[-1] == big[0][1] > 3000000 else big)
P
)"
gets() { grep -c "^5018 GET /v2/$1/.*/blobs/sha256:$2.* $" "$all/log"; }
key() { curl -s -H 'Authorization: Bearer tok-nobody' --noproxy '*' http://$F/v2/$1/manifests/latest | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["layers"][0]["digest"][7:39])'; }
until_() { local n; for n in $(seq $((100*SLOW))); do "$@" && return; sleep .05; done; return 1; } # at most 5 seconds
t pull -q $F/ten/x >/dev/null
check "nobody waits for the oldest layer" "10" "$(grep '/v2/ten/x/blobs/' "$all/log" | awk -v k="$(key ten/x)" '$0 ~ k { if (/ whole$/) exit; next } / $/ { n++ } END { print n+0 }')" # with the config
k=$(key both/left); t pull -q $F/both/left >/dev/null & t pull -q $F/both/right >/dev/null; wait $!
check "two pulls fetch a layer once" "1 yes yes" "$(gets both "$k") $(for i in left right; do t image inspect $F/both/$i >/dev/null && echo yes; done | xargs)"
k=$(key wait/left); got() { [ "$(gets wait "$1")" == "$2" ]; }; jobs_of() { [ "$(ls -d $ROOT/tmp/"$1".[0-9]* 2>/dev/null | wc -l)" == "$2" ]; }
api $F/wait/left:latest >/dev/null & one=$!; until_ got "$k" 1
api $F/wait/right:latest >/dev/null & two=$!; until_ jobs_of "$k" 2; sleep .3; first=$(gets wait "$k")
kill -9 $one; wait $one 2>/dev/null; wait $two
check "a pull goes on for one that was killed" "1 2 yes" "$first $(gets wait "$k") $(t image inspect $F/wait/right >/dev/null && echo yes)"
k=$(key wait/quit); api $F/wait/quit:latest >/dev/null & one=$!; until_ got "$k" 1; sleep .3
kill -9 $one; wait $one 2>/dev/null; s=$(date +%s%N); until_ jobs_of "$k" 0; ms=$(( ($(date +%s%N)-s)/1000000 ))
check "a pull ends with its client" "yes 0 yes" "$([ $ms -lt $((1000*SLOW)) ] && echo yes || echo "$ms ms") $(ls $ROOT/tmp | grep -c "$k") $(until_ grep -q "^5018 GET /v2/wait/quit/.* broke off" "$all/log" && echo yes)"
}

broken() { # connections that break, and archives that want to do harm
for i in cut whole busy; do check "goes on after a break: $i" "fine" "$(t pull -q $F/$i/x >/dev/null; file $F/$i/x:latest x)"; done
check "goes on where it stopped" "2 0"   "$(grep -c 'GET /v2/cut/.*\[bytes=[1-9]' "$all/log") $(grep 'GET /v2/busy/' "$all/log" | grep -c 'bytes=')"
check "no login for another host" "fine 1 0" "$(t pull -q $F/away/x >/dev/null; file $F/away/x:latest x) $(grep -c '^5019 GET.*signature=abc \[\]' "$all/log") $(grep -c '^5019 .*\[B' "$all/log")"
check "wrong digest"         "1"         "$(says 'digest does not match\|corrupt gzip' pull $F/changed/x)"
check "cut off"              "1 1"       "$(says 'truncated gzip' pull $F/bad/gzip) $(says 'cut off' pull $F/bad/tar)"
check "larger than it says"  "1"         "$(says 'larger than its manifest' pull $F/bad/size)"
check "another number of layers" "1"     "$(says 'different layers' pull $F/bad/count)"
check "not an archive"       "1 1"       "$(says 'bad archive' pull $F/bad/header) $(says 'does not support archives in xz' pull $F/bad/xz)"
check "a hard link to outside" "1"       "$(says '^link /h' pull $F/bad/hard || true)"
for i in dots link; do t pull -q $F/bad/$i >/dev/null; check "stays inside: $i" "inside" "$(file $F/bad/$i:latest x)"; done
check "nothing got out"      "1"         "$(ls /tmp/capillary-escaped >/dev/null 2>&1; echo $(($? != 0)))"
check "another processor"    "1 1 s390x" "$(says 'only for linux/s390x' pull $F/list/s390x) $(says 'only for linux/s390x' pull --platform linux/amd64 $F/only/s390x) $(t pull -q $F/only/s390x >/dev/null; t image inspect -f '{{.Architecture}}' $F/only/s390x)"
check "contents that the config does not name" "1" "$(says 'does not have the contents that the image config names' pull $F/bad/inside)"
check "unknown image"        "1"         "$(says 'not found: manifest unknown' pull $F/no/x)"
}

settings() { # in the file that the engine reads
  mkdir -p "${set%/*}"; echo "$1" >"$set.new"; mv "$set.new" "$set"; }
mirrors() { # registry.py stands in for two mirrors of Docker Hub: the first one fails in the way that the name says, the second one helps out
pid=$(pgrep -xo capillary); set=$(tr '\0' '\n' <"/proc/$pid/cmdline" | grep -A1 -x -e --config | tail -n +2); set=${set:-/etc/capillary/config.json}
[ ! -e "$set" ] || cp -p "$set" "$all/settings"; echo "$set" >"$all/set"
settings '{"registry-mirrors": ["http://localhost:5018/", "http://127.0.0.2:5019"]}'
check "mirrors are in info"  "[http://localhost:5018 http://127.0.0.2:5019]" "$(t info -f '{{.RegistryConfig.Mirrors}}')"
mkdir "$d/hub"; echo "{\"auths\":{\"https://index.docker.io/v1/\":{\"auth\":\"$(printf 'hub:%s' $PASS | base64 -w0)\"}}}" >"$d/hub/config.json"
DOCKER_CONFIG=$d/hub t pull here/x >"$d/out" 2>&1
check "a mirror has it"      "fine 0 0"  "$(file here/x:latest x) $(grep -c Mirror "$d/out") $(grep -c '^5019 .*/here/' "$all/log")"
for i in gone sick half limit torn; do t pull $i/x >"$d/$i" 2>&1; check "the next one helps out: $i" "fine" "$(file $i/x:latest x)"; done
check "and the client hears why" "1 1"   "$(grep -c 'Mirror localhost:5018: .*not found: not here' "$d/gone") $(grep -c 'Mirror localhost:5018: .*answered 500: not now' "$d/sick")"
check "in the middle of a layer" "1"     "$(grep -c '^5019 GET /v2/torn/x/blobs/.*\[bytes=[1-9]' "$all/log")"
check "wrong contents of a mirror" "1 0" "$(says 'digest does not match\|corrupt gzip' pull changed/x) $(t images -q changed/x | wc -l)"
check "no login for Docker Hub at a mirror" "0" "$(grep -c "$(printf 'hub:%s' $PASS | base64 -w0)" "$all/log")"
settings '{"registry-mirrors": ["http://localhost:1"]}'
t pull no-such-user-here/x >"$d/down" 2>&1
check "Docker Hub is the last" "1 1"     "$(grep -c 'Mirror localhost:1: could not reach' "$d/down") $(tail -1 "$d/down" | grep -c 'not found\|docker.io\|no more requests')"
settings '{"registry-mirrors": "http://localhost:1"}'
check "a mistake in the settings" "1"    "$(says "$set: registry-mirrors needs a list" pull here/x)"
t rmi here/x gone/x sick/x half/x limit/x torn/x >/dev/null
restore
}
restore() { [ -s "$all/set" ] || return; set=$(cat "$all/set"); if [ -e "$all/settings" ]; then cp -p "$all/settings" "$set"; else rm -f "$set"; fi; rm "$all/set"; }

secret() { # where a password must not be
t pull -q $F/slow/x >/dev/null & p=$!
b64=$(printf 'tester:%s' $PASS | base64 -w0); hits=0; looks=0
while kill -0 $p 2>/dev/null; do
  # Not in the client that this test runs, which has it from its own file.
  for f in /proc/[0-9]*/cmdline /proc/[0-9]*/environ; do tr '\0' ' ' 2>/dev/null <"$f"; echo; done 2>/dev/null | grep -v grep | grep -q -e "$PASS" -e "$b64" -e tok-tester && hits=$((hits+1)); looks=$((looks+1)); sleep .1
done; wait $p
check "not in the processes" "0 yes ok"  "$hits $([ $looks -gt 3 ] && echo yes) $(t image inspect $F/slow/x >/dev/null && echo ok)"
}
nowhere() { # at the end, when everything has had its login
b64=$(printf 'tester:%s' $PASS | base64 -w0)
check "not on the disk"      "0"         "$(grep -rlsa -e "$PASS" -e "$b64" -e tok-tester -e erneuert-3Zx $ROOT --exclude-dir=layers --exclude-dir=volumes | wc -l)"
[ -z "$LOG" ] || check "not in the log" "0" "$(grep -c -e "$PASS" -e "$b64" -e tok-tester -e erneuert-3Zx "$LOG")"
check "no leftover files"    "0"         "$(ls $ROOT/tmp | wc -l)"
if [ "$REAL" ]; then
  mkdir "$all/docker"; dockerd --data-root "$all/docker/data" --exec-root "$all/docker/run" --pidfile "$all/docker/pid" -H "unix://$all/docker/sock" --bridge none --iptables=false --ip6tables=false >"$all/docker/log" 2>&1 & p=$!
  real() { DOCKER_HOST=unix://$all/docker/sock timeout $((60*SLOW)) docker "$@"; }
  for _ in $(seq $((100*SLOW))); do real version >/dev/null 2>&1 && break; sleep .2; done
  c=$R/t/$(basename "$CAPS")
  for i in "$c" $R/t/own $R/z/x; do real pull -q "$i" >/dev/null || echo "real Docker could not pull $i"; done
  check "real Docker runs an image built here" "accent" "$(real run --rm --network none $R/t/own)"
  check "real Docker sees the capability" "1" "$(real create --name realx --network none "$c" true >/dev/null; real cp realx:/usr/bin/caddy - | grep -a -c 'SCHILY.xattr.security.capability=')"
  check "real Docker takes the zstd image" "ok" "$(real image inspect $R/z/x >/dev/null && echo ok)"
  kill $p; wait $p 2>/dev/null; umount "$all/docker/data" 2>/dev/null
else echo "skipped: real Docker. REAL=1 tries it"; fi
}

all=$(mktemp -d) || exit 1; mkdir "$all/none" "$all/auth" "$all/config"; export DOCKER_CONFIG=$all/config
[ ! -d ~/.docker/cli-plugins ] || { mkdir -p "$all/config/cli-plugins"; cp -r ~/.docker/cli-plugins/. "$all/config/cli-plugins/"; }
trap 'restore; docker rm -fv regserver >/dev/null 2>&1; kill $(jobs -p) 2>/dev/null; wait 2>/dev/null; rm -rf "${all:?}"' EXIT; trap 'exit 1' INT TERM
for i in "$IMG" "$REG" "$CAPS" "$DEV"; do docker image inspect "$i" >/dev/null 2>&1 || timeout -k 1 $((120*SLOW)) docker pull -q "$i" >/dev/null & done; wait
# The hash of the password above, by bcrypt with little work.
echo 'tester:$2b$05$abcdefghijklmnopqrstuu2zE97znrEsIndGfyCxPi7hUwTKg/86a' >"$all/auth/htpasswd"
docker rm -fv regserver >/dev/null 2>&1
t run -d --name regserver -p 127.0.0.1:5017:5000 -v "$all/auth:/auth:ro" -e REGISTRY_AUTH=htpasswd -e REGISTRY_AUTH_HTPASSWD_REALM=test -e REGISTRY_AUTH_HTPASSWD_PATH=/auth/htpasswd "$REG" >/dev/null || exit 1
python3 -I tests/registry.py 5018 "$all" >"$all/ready" 2>"$all/errors" &
for _ in $(seq $((300*SLOW))); do grep -q ready "$all/ready" && [ "$(curl -s --noproxy '*' -o /dev/null -w '%{http_code}' http://$R/v2/)" == 401 ] && break; sleep .1; done
grep -q ready "$all/ready" || { echo "tests/registry.py did not start"; cat "$all/errors"; exit 1; }
check "login"                "1 1"       "$(login tester $PASS $R | grep -c Succeeded) $(login tester $PASS $F | grep -c Succeeded)"
ALL="login_ push formats shared pulls moved broken mirrors secret"; [ $# == 0 ] || ALL=$*
for i in $ALL; do ( d=$all/$i.d; me=$i; mkdir "$d"; pass=0; fail=0; "$me" >"$all/$me" 2>&1; echo "$pass $fail" >"$all/$me.sum" ) & pids="$pids$! "; done
for i in $ALL; do wait ${pids%% *} 2>/dev/null; pids=${pids#* }; cat "$all/$i"; read -r p f <"$all/$i.sum" || { echo "FAIL  $i did not finish"; p=0; f=1; }; pass=$((pass+p)); fail=$((fail+f)); done
[ $# != 0 ] || nowhere
for i in $(docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$R/\|^$F/"); do docker rmi "$i" >/dev/null 2>&1; done
echo "$pass passed, $fail failed"; [ $fail == 0 ]
