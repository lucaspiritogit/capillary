#!/bin/bash
# Checks docker save, load and import, and images for another processor. Needs root, the Docker CLI and a running capillary daemon.
# Takes about half a minute. tests/archive.py writes the archives. REAL=1 also starts a second, private dockerd, if there is one,
# and takes images from it and back. BIG is the size in megabytes of the image that must load with little memory.
# If this computer has an emulator for the other processor, an image for it must run, and otherwise the error must say what to do.
# Name parts to run only those: tests/archive.sh hostile platforms
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock DOCKER_BUILDKIT=0
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}
CAPS=${CAPS:-mirror.gcr.io/library/caddy:2} # its program has a file capability
BIG=${BIG:-1024}
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
SLOW=${SLOW:-1}
ROOT=/var/lib/capillary
case $(uname -m) in x86_64) OWN=amd64; OTHER=arm64; CPU=aarch64 ;; *) OWN=arm64; OTHER=amd64; CPU=x86_64 ;; esac
pass=0; fail=0
t() { timeout -k 1 $((60*SLOW)) docker "$@"; }
run() { t run --rm --network none "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
says() { t "${@:2}" 2>&1 | grep -c -- "$1"; } # how many lines say this
id() { t image inspect -f '{{.Id}}' "$1"; }
look() { t image inspect -f "$2" "$1"; }
arch_of() { # an image and a platform, as a container of it sees them. The CLI asks for a newer API to inspect one platform
  t rm -f "arc$me" >/dev/null 2>&1; t create --platform "linux/$2" --name "arc$me" "$1" x >/dev/null 2>&1; look "$(t inspect -f '{{.Image}}' "arc$me")" '{{.Architecture}}'; t rm "arc$me" >/dev/null; }
inside() { t rm -f "arc$me" >/dev/null 2>&1; t create --name "arc$me" "$1" x >/dev/null && t cp "arc$me:$2" - | tar xO; t rm "arc$me" >/dev/null; } # a file of an image

formats_() { # what other programs write
check "Docker before 25"     "Loaded image: t/old:1 above" "$(t load -q -i "$a/old") $(inside t/old:1 /x)"
check "a layer that is a link" "below 3"  "$(t load -q -i "$a/linked" >/dev/null; inside t/linked:1 /x) $(look t/linked:1 '{{len .RootFS.Layers}}')"
check "podman and skopeo"    "Loaded image: localhost/t/podman:1 below" "$(t load -q -i "$a/podman") $(inside localhost/t/podman:1 /x)"
for i in oci oci-gzip oci-zstd whole-gzip whole-zstd; do
  if [ -e "$a/$i" ]; then t load -q <"$a/$i" >/dev/null; n=t/$i:1; [ $i != oci ] || n=localhost/$n; check "form: $i" "$i" "$(inside $n /x)"; else echo "skipped: $i, because the zstd program is not installed"; fi
done
out=$(t load -q -i "$a/noname"); check "without a name" "Loaded image ID: noname" "${out%: *}: $(inside "${out##* }" /x)"; t rmi "${out##* }" >/dev/null
check "settings"             "[/x] [A=b]" "$(look t/old:1 '{{.Config.Cmd}} {{.Config.Env}}')"
check "load again"           "Loaded image: t/old:1" "$(t load -q -i "$a/old")"
}

hostile() { # nothing of these may stay
state() { ls $ROOT/images $ROOT/layers $ROOT/configs; }
bads=$(cd "$a" && ls -d bad-* | grep -v 'bad-layer-dots')
state >"$d/before"
for i in $bads; do t load -q -i "$a/$i" >"$d/$i" 2>&1; echo "$i $?" >>"$d/codes"; done
state >"$d/after"
check "all are refused"      "0"          "$(grep -c ' 0$' "$d/codes")"
check "nothing stays"        "same"       "$(cmp -s "$d/before" "$d/after" && echo same || diff "$d/before" "$d/after" | head -5)"
why() { check "$1" "1" "$(grep -c -- "$2" "$d/bad-$1")"; }
for i in dots dots-inside absolute link link-absolute hardlink path path-absolute; do why $i 'names a file outside of itself'; done
for i in digest-layer digest-config digest-manifest digest-old; do why $i 'digest does not match'; done
why contents 'does not have the contents that its config names'
why count 'different layers'; why no-layer 'does not have the layer'; why no-config 'does not have the config'
why loop 'has no image'; why cut 'cut off'; why json 'cannot be read'; why name 'invalid reference format\|invalid'; why platform 'invalid platform'
why empty 'no image'; why files 'use docker import'; why noise 'not an archive'; why gzip 'truncated\|cut off'
check "a false name for a layer" "victim" "$(t load -q -i "$a/victim" >/dev/null; inside t/victim:1 /x)"
check "a layer stays inside" "dots 1"     "$(t load -q -i "$a/bad-layer-dots" >/dev/null 2>&1; inside t/layer-dots:1 /x) $(ls /tmp/capillary-escaped >/dev/null 2>&1; echo $(($? != 0)))"
}

back() { # save, remove, load
printf 'FROM %s\nRUN echo built >/f && ln /f /hard && mkfifo /pipe && chown 7:8 /f && rm -r /etc/apk\nCOPY é /\nENV A=b\nUSER 5\nCMD ["cat","/é"]\n' "$CAPS" >"$d/Dockerfile"; echo accent >"$d/é"
t build -q -t t/built:1 "$d" >/dev/null 2>&1; t tag "$CAPS" t/caps:1; t tag "$CAPS" t/caps:2
show='cat /f; ls /etc/apk 2>&1; stat -c "%n %u %g %h %F %Y" /f /hard /pipe /é; id -u'
before=$(run t/built:1 sh -c "$show"); own=$(id "$CAPS")
t save t/built:1 t/caps >"$d/a.tar"; t save -o "$d/b.tar" t/built:1 t/caps; layers=$(look t/built:1 '{{.RootFS.Layers}}') # known now
check "the same every time"  "same"       "$(cmp "$d/a.tar" "$d/b.tar" && echo same)"
check "a layer is in it once" "0"         "$(tar tf "$d/a.tar" | sort | uniq -d | wc -l)"
check "names in it"          "['t/built:1'] ['t/caps:1', 't/caps:2'] 3" "$(python3 -I - "$d/a.tar" <<'P'
import hashlib, json, sys, tarfile
t = tarfile.open(sys.argv[1]); read = lambda n: t.extractfile(n).read()
for m in t.getmembers():
    if m.name.startswith("blobs/sha256/") and m.isfile(): assert hashlib.sha256(read(m.name)).hexdigest() == m.name[13:], m.name
for m in json.loads(read("manifest.json")):
    c = json.loads(read(m["Config"])); assert [hashlib.sha256(read(l)).hexdigest() for l in m["Layers"]] == [d[7:] for d in c["rootfs"]["diff_ids"]]
    print(m["RepoTags"], end=" ")
print(len(json.loads(read("index.json"))["manifests"]))
P
)"
t rmi t/built:1 t/caps:1 t/caps:2 >/dev/null; t builder prune -af >/dev/null 2>&1
check "load it again"        "3"          "$(t load -q -i "$d/a.tar" | grep -c '^Loaded image: t/')"
check "nothing has changed"  "$before $layers" "$(run t/built:1 sh -c "$show") $(look t/built:1 '{{.RootFS.Layers}}')"
check "the settings too"     "accent"     "$(run t/built:1)"
check "images keep their IDs" "$own"      "$(id t/caps:2)"
check "file capabilities"    "1"          "$(t create --name arccap t/built:1 x >/dev/null; t cp arccap:/usr/bin/caddy - | grep -a -c 'SCHILY.xattr.security.capability='; t rm arccap >/dev/null)"
t tag "$CAPS" t/over:1; t save t/over:1 >"$d/o.tar"; t tag t/built:1 t/over:1; t rmi t/built:1 >/dev/null; old=$(id t/over:1); t create --name arcover t/over:1 x >/dev/null; t load -q -i "$d/o.tar" >/dev/null
check "load over a name"     "$own $old []" "$(id t/over:1) $(look "$(t inspect -f '{{.Image}}' arcover)" '{{.Id}} {{.RepoTags}}')"
t rm arcover >/dev/null; t rmi "$old" >/dev/null
check "missing image"        "1"          "$(says 'No such image' save -o "$d/c.tar" t/none)"
}

import() {
got=$(t import -c 'ENV K=v' -c 'CMD ["/bin/x"]' -m 'my note' "$a/files" t/imported:1)
check "import"               "$got from outside [K=v] [/bin/x] my note" "$(id t/imported:1) $(inside t/imported:1 /etc/motd) $(look t/imported:1 '{{.Config.Env}} {{.Config.Cmd}} {{.Comment}}')"
check "import with ONBUILD"    "[RUN x]"    "$(t import -c 'ONBUILD RUN x' "$a/files" t/imported:7 >/dev/null; look t/imported:7 '{{.Config.OnBuild}}')"
check "import from a pipe"   "from outside" "$(t import - t/imported:2 <"$a/files-gzip" >/dev/null; inside t/imported:2 /etc/motd)"
check "import for another processor" "$OTHER" "$(t import --platform linux/$OTHER "$a/files" t/imported:3 >/dev/null; look t/imported:3 '{{.Architecture}}')"
check "import of a container" "yes"       "$(t create --name arcexp "$IMG" >/dev/null; t export arcexp | t import - t/imported:4 >/dev/null; t rm arcexp >/dev/null; run t/imported:4 echo yes)"
(cd "$a" && exec python3 -I -m http.server --bind 127.0.0.1 5020) >/dev/null 2>&1 & p=$!; for _ in $(seq 50); do curl -s --noproxy '*' -o /dev/null http://127.0.0.1:5020/files && break; sleep .1; done
check "import from an address" "from outside" "$(t import http://127.0.0.1:5020/files t/imported:5 >/dev/null; inside t/imported:5 /etc/motd)"
check "import of nothing"    "1 1"        "$(t import http://127.0.0.1:5020/none t/imported:6 2>&1 | grep -c 404) $(t import - t/imported:6 <"$a/bad-noise" 2>&1 | grep -c 'archive')"
kill $p
check "wrong instruction"    "1"          "$(says 'RUN\|run' import -c 'RUN x' "$a/files" t/imported:6)"
}

platforms() { # two of one name, side by side
handler=$(grep -lsx 'flags: .*F.*' /proc/sys/fs/binfmt_misc/* 2>/dev/null | grep -i "$CPU\|rosetta")
n=$IMG; own=$(id "$n")
check "pull for another processor" "ok"   "$(t pull -q --platform linux/$OTHER "$n" >/dev/null && echo ok)"
check "the own one stays"    "$own $OWN" "$(id "$n") $(look "$n" '{{.Architecture}}')"
check "the other one is there" "$OTHER"  "$(arch_of "$n" $OTHER)"
check "it runs as before"    "$(uname -m)" "$(run "$n" uname -m)"
if [ "$handler" ]; then check "runs with an emulator" "$CPU" "$(run --platform linux/$OTHER "$n" uname -m 2>/dev/null)"
else out=$(run --platform linux/$OTHER "$n" uname -m 2>&1); check "without an emulator" "125 1" "$? $(grep -c "cannot run an image for linux/$OTHER .*\(binfmt --install $OTHER\|softwareupdate --install-rosetta\)" <<<"$out")"; fi
check "files of the other one" "1"       "$(t create --platform linux/$OTHER --name arcplat "$n" >/dev/null 2>&1; t cp -L arcplat:/bin/busybox - 2>/dev/null | tar xO | head -c 20 | od -An -tx1 -j18 -N1 | grep -c "$([ $OTHER == arm64 ] && echo b7 || echo 3e)"; t rm arcplat >/dev/null)"
printf 'FROM --platform=$BUILDPLATFORM %s AS a\nARG TARGETARCH BUILDPLATFORM TARGETPLATFORM\nRUN echo "$TARGETARCH $BUILDPLATFORM $TARGETPLATFORM" >/t\nFROM %s\nCOPY --from=a /t /t\n' "$n" "$n" >"$d/Dockerfile"
check "build for another processor" "$OTHER linux/$OWN linux/$OTHER $OTHER" "$(t build -q --platform linux/$OTHER -t t/cross:1 "$d" >/dev/null 2>&1; inside t/cross:1 /t) $(look t/cross:1 '{{.Architecture}}')"
check "build for this one too" "$OWN linux/$OWN linux/$OWN $OWN" "$(t build -q -t t/cross:1 "$d" >/dev/null 2>&1; inside t/cross:1 /t) $(look t/cross:1 '{{.Architecture}}')"
if docker compose version >/dev/null 2>&1; then
  printf 'services:\n  a:\n    image: %s\n    platform: linux/%s\n    network_mode: none\n    command: "true"\n' "$n" $OTHER >"$d/compose.yaml"
  (cd "$d" && t compose -p arcplat create >/dev/null 2>&1); check "Compose" "$OTHER" "$(look "$(t inspect -f '{{.Image}}' arcplat-a-1)" '{{.Architecture}}')"; (cd "$d" && t compose -p arcplat down >/dev/null 2>&1)
fi
check "an archive for two"   "two-own two-other" "$(t load -q -i "$a/two" >/dev/null; inside t/two:1 /x) $(t create --platform linux/$OTHER --name arctwo t/two:1 x >/dev/null 2>&1; t cp arctwo:/x - | tar xO; t rm arctwo >/dev/null)"
t save t/two:1 >"$d/two.tar"; t rmi t/two:1 >/dev/null
check "rmi removes both"     "0"          "$(ls $ROOT/images | grep -c 't%two:1')"
api() { curl -s --unix-socket /run/capillary.sock -X POST --data-binary "@$2" "http://x/images/load?platform=$1"; }
want() { printf '%%7B%%22os%%22:%%22linux%%22,%%22architecture%%22:%%22%s%%22%%7D' "$1"; }
check "only one of them"     "1 $OTHER"   "$(api "$(want $OTHER)" "$d/two.tar" | grep -c 't/two:1') $(look t/two:1 '{{.Architecture}}')"
t rmi t/two:1 >/dev/null; t load -q -i "$d/two.tar" >/dev/null
check "save keeps both"      "$OWN $OTHER" "$(look t/two:1 '{{.Architecture}}') $(arch_of t/two:1 $OTHER)"
check "a platform that is missing" "1"    "$(api "$(want s390x)" "$a/two" | grep -c 'no image for linux/s390x')"
check "not a platform"       "1"          "$(says 'only runs Linux' pull --platform windows/amd64 "$n")"
}

sizes() { # what an image takes on the disk
printf 'FROM %s\nRUN truncate -s 300M /sparse && head -c 30000000 /dev/urandom >/a && ln /a /b\n' "$IMG" >"$d/Dockerfile"
t build -q -t t/sized:1 "$d" >/dev/null 2>&1; key=$(look t/sized:1 '{{.Id}}')
keys() { python3 -I -c 'import json,sys; print(*json.load(open(sys.argv[1]))["layers"])' "$ROOT/images/${1//\//%}.json"; }
near() { local n=0 k; for k in $(keys "$2"); do n=$((n+$(du -s -B1 "$ROOT/layers/$k" | cut -f1))); done; [ $(($1*100/n)) -ge 95 ] && [ $(($1*100/n)) -le 105 ] && echo near || echo "$1 and not $n"; }
of() { curl -s --unix-socket /run/capillary.sock http://x/images/json | python3 -I -c 'import json,sys; print(*[i["Size"] for i in json.load(sys.stdin) if sys.argv[1] in i["RepoTags"]])' "$1"; }
check "holes and hard links" "near"       "$(near "$(look t/sized:1 '{{.Size}}')" t/sized:1)"
check "the same in the list" "$(look t/sized:1 '{{.Size}}')" "$(of t/sized:1)"
check "and in the history"   "yes"        "$(t history --human=false --format '{{.Size}}' t/sized:1 | awk 'NR == 1 { print ($1 >= 30000000 && $1 < 31000000) ? "yes" : $1 }')"
size=$(look "$CAPS" '{{.Size}}'); check "unpacked, not as downloaded" "near" "$(near "$size" "$CAPS")"
# As an older engine left it: the notes of a layer without its size.
f=$ROOT/recipes/$(keys "$CAPS" | tr ' ' '\n' | head -1).json; python3 -I -c 'import json,sys; k=json.load(open(sys.argv[1])); del k["bytes"]; json.dump(k, open(sys.argv[1], "w"))' "$f"
check "layers of older engines" "$size yes" "$(look "$CAPS" '{{.Size}}') $(grep -q '"bytes":[1-9]' "$f" && echo yes)"
printf 'FROM %s\nRUN mkdir /m && cd /m && seq 100000 | xargs touch\n' "$IMG" >"$d/Dockerfile"; t build -q -t t/many:1 "$d" >/dev/null 2>&1
df() { curl -s -o /dev/null -w '%{time_total}' --unix-socket /run/capillary.sock http://x/system/df; }
df >/dev/null; s=$(df); check "system df does not count again" "yes" "$(awk -v s="$s" -v m=$SLOW 'BEGIN { print (s < 0.2*m) ? "yes" : s }')"
}

memory() { # the most that all processes of the engine need at any time, without the cache of the disk
python3 -I tests/archive.py big "$BIG" | t load -q >"$d/out" 2>&1 & p=$!
most=0; looks=0
while kill -0 $p 2>/dev/null; do
  now=0; for q in $(pgrep -x capillary); do n=$(awk '/^(Rss(Anon|Shmem)|VmPTE):/ { s += $2 } END { print s+0 }' /proc/$q/status 2>/dev/null); now=$((now+${n:-0})); done
  [ $now -le $most ] || most=$now; looks=$((looks+1)); sleep .1
done; wait $p
check "a large image"        "Loaded image: t/big:1 $((BIG/64))" "$(cat "$d/out") $(ls $ROOT/layers/"$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["layers"][0])' $ROOT/images/t%big:1.json)" | wc -l)"
check "needs less than 50 MB" "yes"       "$([ $most -lt 50000 ] && [ $looks -gt 5 ] && echo yes || echo "$most KB in $looks looks")"
echo "      $most KB at most while $BIG MB arrived"
}

real() { # from Docker and back
command -v dockerd >/dev/null || { echo "skipped: there is no dockerd"; return; }
mkdir "$d/b"; dockerd --data-root "$d/data" --exec-root "$d/run" --pidfile "$d/pid" -H "unix://$d/sock" --bridge none --iptables=false --ip6tables=false >"$d/log" 2>&1 & p=$!
r() { DOCKER_HOST=unix://$d/sock timeout $((60*SLOW)) docker "$@"; }
for _ in $(seq $((100*SLOW))); do r version >/dev/null 2>&1 && break; sleep .2; done
r pull -q "$CAPS" >/dev/null; r tag "$CAPS" t/real:1
printf 'FROM t/real:1\nCOPY f /f\nCMD ["cat","/f"]\n' >"$d/b/Dockerfile"; echo by-docker >"$d/b/f"; DOCKER_BUILDKIT=0 r build -q -t t/real:2 "$d/b" >/dev/null 2>&1
check "docker save | load"   "2"          "$(r save t/real:1 t/real:2 | t load -q | grep -c 'Loaded image: t/real:')"
check "it runs here"         "by-docker" "$(run t/real:2)"
rl=$(r image inspect -f '{{.RootFS.Layers}}' t/real:2); check "with the same layers" "$rl" "$(look t/real:2 '{{.RootFS.Layers}}')"
check "and the same digest"  "$(r image inspect -f '{{index .RepoDigests 0}}' t/real:1 | cut -d@ -f2)" "$(look t/real:1 '{{index .RepoDigests 0}}' | cut -d@ -f2)"
printf 'FROM t/real:2\nRUN echo by-capillary >/g\nCMD ["cat","/f","/g"]\n' >"$d/b/Dockerfile"; t build -q -t t/real:3 "$d/b" >/dev/null 2>&1
check "save | docker load"   "2"          "$(t save t/real:1 t/real:3 | r load -q | grep -c 'Loaded image: t/real:')"
check "it runs there"        "by-docker by-capillary" "$(r run --rm --network none t/real:3 | xargs)"
check "with a file capability" "1"        "$(r create --name realx --network none t/real:3 true >/dev/null; r cp realx:/usr/bin/caddy - | grep -a -c 'SCHILY.xattr.security.capability=')"
check "and the same layers"  "$(look t/real:3 '{{.RootFS.Layers}}')" "$(r image inspect -f '{{.RootFS.Layers}}' t/real:3)"
r save t/real:3 | t load -q >/dev/null; check "there and back again" "by-docker by-capillary" "$(run t/real:3 | xargs)"
kill $p; wait $p 2>/dev/null; umount "$d/data" 2>/dev/null
}

all=$(mktemp -d) || exit 1; a=$all/archives; mkdir "$a"; rm -f /tmp/capillary-escaped
trap 'kill $(jobs -p) 2>/dev/null; wait 2>/dev/null; rm -rf "${all:?}"' EXIT; trap 'exit 1' INT TERM
for i in "$IMG" "$CAPS"; do docker image inspect "$i" >/dev/null 2>&1 || timeout -k 1 $((120*SLOW)) docker pull -q "$i" >/dev/null & done; wait
python3 -I tests/archive.py "$a" || exit 1
# By itself, because it compares all that is stored before and after.
ALL="hostile formats_ back import platforms sizes memory"; [ -z "$REAL" ] || ALL="$ALL real"; [ $# == 0 ] || ALL=$*
one() { d=$all/$1.d; me=$1; mkdir "$d"; pass=0; fail=0; "$me" >"$all/$me" 2>&1; echo "$pass $fail" >"$all/$me.sum"; }
for i in $ALL; do if [ "$i" == hostile ]; then (one hostile); else (one "$i") & fi; done; wait
for i in $ALL; do cat "$all/$i"; read -r p f <"$all/$i.sum" || { echo "FAIL  $i did not finish"; p=0; f=1; }; pass=$((pass+p)); fail=$((fail+f)); done
for i in $(docker images --format '{{.Repository}}:{{.Tag}}' | grep '^t/\|^localhost/t/'); do docker rmi "$i" >/dev/null 2>&1; done
[ $# != 0 ] || check "no leftover files" "0" "$(ls $ROOT/tmp | wc -l)"
echo "$pass passed, $fail failed"; [ $fail == 0 ]
