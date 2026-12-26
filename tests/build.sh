#!/bin/bash
# Checks builds: Capillary's own builder against BuildKit, BuildKit through buildx and Compose, and its idle stop. Needs root, the
# Docker CLI with the buildx and Compose plugins, internet, and a running capillary daemon. Takes about a minute, and two the first
# time, because it downloads BuildKit (114 MB) and removes it again if it was not there.
# `plain` comes first, because it checks that no BuildKit was needed. Then `same`, `kit` and `wire` run at the same time, and at the
# end `idle`. Name some to run only those: tests/build.sh plain same
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock
unset DOCKER_BUILDKIT BUILDX_BUILDER
IMG=${IMG:-mirror.gcr.io/library/alpine:3.20}; NODE=${NODE:-mirror.gcr.io/library/node:22-alpine}
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
docker buildx version >/dev/null 2>&1 || { echo "these checks need the buildx plugin"; exit 1; }
SLOW=${SLOW:-1}; ROOT=/var/lib/capillary; CAP=$PWD/cli.sh; BOX=buildx_buildkit_capillary
pass=0; fail=0
all=$(mktemp -d); export BUILDX_CONFIG=$all/buildx # so that the user's own list of builders stays as it is
t() { timeout -k 1 $((60*SLOW)) "$@"; }
run() { t docker run --rm --network none "$@"; }
check() { # name, wanted, got
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1"; echo "  wanted: $2"; echo "  got:    $3"; fi; }
own() { t "$CAP" build "$@" 2>&1; }
# The first build with BuildKit also downloads it, and its images.
kit() { DOCKER_BUILDKIT=1 timeout -k 1 $((240*SLOW)) "$CAP" build --progress plain "$@" 2>&1; }
file() { printf "FROM $IMG\n$1\n" >"$d/Dockerfile"; }
had_box=$(docker ps -aq --no-trunc -f "name=^$BOX\$"); had_image=$(docker images -q moby/buildkit | head -1)
traces() { echo "$(docker ps -aq -f name=buildx_buildkit_ | wc -l) $(docker images -q moby/buildkit | wc -l) $(docker volume ls -q -f name=buildx_buildkit_ | wc -l)"; }

context() { # files for the builds in tests/build
  mkdir -p src/sub/deep src/logs pk/etc empty; echo a >src/a.txt; echo b >src/b.md; echo c >src/sub/c.txt; echo d >src/sub/deep/d.md; echo l >src/logs/l.log; echo r >root.txt; echo s >root.md
  chmod 750 src/sub; chmod 700 src/sub/deep; ln -s a.txt src/link; echo conf >pk/etc/conf; echo x >pk/run.sh; echo n >'arr[0].txt'; chmod 755 pk/run.sh; ln -s run.sh pk/ln
  tar -C pk --owner=7 --group=8 --mtime=@1000000000 -cf t.tar .; gzip -nkf t.tar; mv t.tar.gz t.tgz; zstd -qf t.tar -o t.tar.zst 2>/dev/null || cp t.tar t.tar.zst; cp t.tgz noext
  echo plain | gzip -n >data.gz; printf 'not a tar' >fake.tar
}
# Runs in an image, and lists what is in it, without what every container gets.
LIST='cd / && find . -xdev \( -path ./proc -o -path ./sys -o -path ./dev -o -path ./lib -o -path ./etc/hosts -o -path ./etc/hostname -o -path ./etc/resolv.conf \) -prune -o -print |
  grep -v "^./\(bin\|sbin\|usr/\(bin\|sbin\|lib\|share\)\|lib\|media\|srv\|home\|opt\|mnt\)/" | sort | while read -r f; do
  if [ -L "$f" ]; then stat -c "%N %u:%g" "$f"; elif [ -f "$f" ]; then echo "$(stat -c "%n %A %u:%g" "$f") $(md5sum <"$f" | cut -c1-8)"; else stat -c "%n %A %u:%g" "$f"; fi; done'

plain() { # what the own builder refuses, what it keeps, and that nothing of BuildKit appears without a build that needs it
local before; before=$(traces)
echo x >"$d/f"; tar -cJf "$d/x.tar.xz" -C "$d" f; tar -cf "$d/f.tar" -C "$d" f; ln -s /etc "$d/out"; ln -s /etc/passwd "$d/pw"
no() { file "$2"; check "refused: $1" "1 1" "$(own "${@:3}" "$d" | awk '/capillary does not support/ {a++} /DOCKER_BUILDKIT=1 in front/ {b++} END {print a+0, b+0}')"; }
no "a secret" 'RUN --mount=type=secret,id=x true'
no "SSH" 'RUN --mount=type=ssh true'
no "RUN --security" 'RUN --security=insecure true'
no "a filled cache" 'RUN --mount=type=cache,target=/x,from=busybox true'
no "xz archives" 'ADD x.tar.xz /x'
no "Git repositories" 'ADD https://github.com/moby/moby.git /x'
no "an address without https" 'ADD http://example.com/ /x'
no "a heredoc behind ONBUILD" 'ONBUILD RUN <<X\ntrue\nX'
no "an archive with --chmod" 'ADD --chmod=700 f.tar /x'
no "exceptions in --exclude" 'COPY --exclude=!f . /x'
DOCKER_BUILDKIT=0 no "a cache in a registry" 'RUN true' --cache-from type=registry,ref=x
sed -i '1i # syntax=example.com/other' "$d/Dockerfile"; check "refused: another syntax" "1" "$(DOCKER_BUILDKIT=0 own "$d" | grep -c 'DOCKER_BUILDKIT=1 in front')"
file 'RUN --mount=type=what,target=/x true'; check "refused: unknown mount" "1" "$(own "$d" | grep -c "unsupported mount type 'what'")"
file 'ADD --checksum=sha256:0000000000000000000000000000000000000000000000000000000000000000 https://raw.githubusercontent.com/moby/moby/v28.0.0/LICENSE /x'
check "refused: wrong checksum" "1 0" "$(own -t cap-build-bad "$d" | grep -c '^Error.*\|checksum.*') $(docker images -q cap-build-bad | wc -l)"
file 'ADD https://127.0.0.1/x /x'; check "a failed download ends the build" "0" "$(own -t cap-build-bad "$d" >/dev/null; docker images -q cap-build-bad | wc -l)"
file 'RUN --mount=type=bind,target=/ctx cat /ctx/pw /ctx/out/hostname | md5sum\nRUN --mount=type=bind,source=out,target=/o ls /o\nRUN echo reached'
check "links in a mount cannot reach this computer" "0 0" "$(o=$(own --no-cache "$d"); echo "$o" | grep -c '^reached') $(echo "$o" | grep -c "$(cat /etc/passwd /etc/hostname | md5sum | cut -c1-32)")"
file 'RUN --mount=type=bind,source=pw,target=/o cat /o\nRUN echo reached'; check "nor as the source of one" "0" "$(own --no-cache "$d" | grep -c '^reached\|^root:')"
# What --no-cache made counts from then on, also below a step that changed.
again() { file "RUN echo \$RANDOM\$RANDOM$$ >/n\nRUN cat /n /n >/m\nRUN echo $1"; own ${2:+"$2"} --label capbuild=again -t cap-build-again "$d" >/dev/null; run cap-build-again cat /m | xargs; }
notes() { find $ROOT/layers -maxdepth 1 -name '*.now' | wc -l; }
local one two three notes; notes=$(notes); one=$(again x); docker tag cap-build-again cap-build-again:old; two=$(again x --no-cache)
check "--no-cache makes new layers"  "yes"       "$([ -n "$one" ] && [ "$one" != "$two" ] && echo yes)"
check "and later builds use them"    "$two $two" "$(again x) $(again y)"
docker rmi cap-build-again >/dev/null; docker image prune -f --filter label=capbuild=again >/dev/null; three=$(again x)
check "but never an older one"       "yes"       "$([ -n "$three" ] && [ "$three" != "$one" ] && [ "$three" != "$two" ] && echo yes)"
docker rmi cap-build-again cap-build-again:old >/dev/null; docker image prune -f --filter label=capbuild=again >/dev/null; "$CAP" builder prune -af >/dev/null 2>&1
check "nothing of that stays"        "yes"       "$([ "$(notes)" -le "$notes" ] && echo yes)"
# Only what is needed is built, and mistakes are found before that.
stages() { printf "FROM $IMG AS dev\nRUN false\nFROM $IMG\nRUN echo $1 >/f\nFROM $IMG AS prod\n$2COPY --from=$3 /f /f\n$4" >"$d/Dockerfile"; own "${@:5}" -t cap-build-stages "$d" >"$d/log"; run cap-build-stages cat /f; docker rmi cap-build-stages >/dev/null; }
check "a stage that nothing needs"       "a 4" "$(stages a "" 1 "") $(grep -c '^Step ./4 ' "$d/log")"
check "stages after the target"          "b"   "$(stages b "" 1 "FROM prod AS test\nRUN false\n" --target PROD)"
sed 's/RUN false/RUN true/; s/^COPY.*/ARG S=1\nCOPY --from=$S \/f \/f/' "$d/Dockerfile" >"$d/sure.df"
check "a stage that a variable names"    "b"   "$(own -t cap-build-stages --target prod -f "$d/sure.df" "$d" >/dev/null; run cap-build-stages cat /f; docker rmi cap-build-stages >/dev/null)"
early() { file "RUN true\n$1"; own "${@:3}" "$d" >"$d/log"; echo "$(grep -c "$2" "$d/log") $(grep -c '^Step' "$d/log")"; }
check "early: an unknown instruction"    "1 0" "$(early 'RUNN true' 'unknown instruction: RUNN')"
check "early: an unknown target"         "1 0" "$(early 'RUN true' 'no build stage called what' --target what)"
check "early: an unknown mount"          "1 0" "$(early 'RUN --mount=type=what,target=/x true' "unsupported mount type 'what'")"
check "early: an option of BuildKit"     "1 0" "$(early 'COPY --what . /' 'does not support COPY --what')"
raw() { file 'RUN true'; tar -C "$d" -c Dockerfile | curl -s --unix-socket /run/capillary.sock -H 'Content-Type: application/x-tar' --data-binary @- "http://x/v1.44/build?$1" >"$d/log"; echo "$(grep -c '^{"errorDetail"' "$d/log") $(grep -c Step "$d/log")"; }
check "early: a wrong tag"               "1 0 1 0" "$(raw t=Not%20one) $(raw t=a:b:c)"
check "early: an empty extra host"       "1 0" "$(raw extrahosts=)"
# What the steps get
steps() { own --no-cache "$@" "$d" | sed '1,/^Step 2/d' | grep -v '^Step\|^ --->\|^Success' | xargs; }
file 'RUN grep there /etc/hosts | xargs; ulimit -Sn; ulimit -Hn; df -k /dev/shm | tail -1 | tr -s " " | cut -d" " -f2'
check "hosts, limits and shared memory" "10.9.8.7 there 321 654 10240" "$(steps --add-host there:10.9.8.7 --ulimit nofile=321:654 --shm-size 10m)"
file 'RUN echo $RANDOM$RANDOM'; count() { own "$@" "$d" | grep -c 'Using cache'; }
own --add-host there:10.9.8.7 "$d" >/dev/null; check "only other hosts are a change" "1 0" "$(count --add-host there:10.9.8.7 --ulimit nofile=99) $(count --add-host there:10.9.8.6)"
check "--cache-from with a name" "1 1" "$(own --cache-from what "$d" | grep -c -- '--cache-from what has no effect\|^Successfully built' | awk '{print ($1 == 2)}') $(count --cache-from what)"
file 'RUN cat /sys/fs/cgroup/cpu.max /sys/fs/cgroup/memory.max'
if [ "$(stat -fc %T /sys/fs/cgroup)" == cgroup2fs ]; then check "limits for the processor and memory" "50000 100000 67108864" "$(steps --cpu-quota 50000 --cpu-period 100000 -m 64m)"
else check "refused: processor limits" "1" "$(own --cpu-quota 50000 "$d" | grep -c 'capillary only supports CPU limits on a system with cgroup v2')"; fi
docker network create capbuild >/dev/null; docker run -d --rm --name capbuild-other --network capbuild $IMG sleep 300 >/dev/null
file 'RUN getent hosts capbuild-other | tr -s " " | cut -d" " -f2'
check "a network of the user" "capbuild-other 0" "$(steps --network capbuild) $(steps --network none | grep -c '^capbuild-other')"
check "refused: a container's network" "1" "$(own --network container:capbuild-other "$d" | grep -c 'does not support builds in the network of another container')"
mkdir "$d/nets"; printf "FROM $IMG\nRUN getent hosts capbuild-other && grep there /etc/hosts >/f\nCMD cat /f\n" >"$d/nets/Dockerfile"
cat >"$d/nets/compose.yaml" <<P
name: capbuildnets
services: {app: {image: cap-build-nets, network_mode: none, build: {context: ., network: capbuild, extra_hosts: ["there:10.9.8.7"]}}}
P
check "Compose with network and extra_hosts" "10.9.8.7 there" "$(cd "$d/nets" && t "$CAP" compose build >"$d/log" 2>&1 || tail -5 "$d/log"; run cap-build-nets | xargs)"
docker rm -f capbuild-other >/dev/null; docker network rm capbuild >/dev/null; docker rmi cap-build-nets >/dev/null 2>&1
mkdir "$d/left"; echo x >"$d/left/secret.env"; echo secret.env >"$d/left/app.df.dockerignore"; printf "FROM $IMG\nCOPY . /all\n" >"$d/left/app.df"
check "refused: app.df.dockerignore" "1" "$(DOCKER_BUILDKIT=0 own -f "$d/left/app.df" "$d/left" | grep -c 'capillary does not support app.df.dockerignore .*DOCKER_BUILDKIT=1')"
file 'RUN echo loud >/f'
check "options without a meaning here" "2 loud" "$(own --progress=plain --provenance=false --sbom false -t cap-build-again "$d" | grep -c '^capillary: left out --progress=plain --provenance=false --sbom false,\|^Successfully built') $(run cap-build-again cat /f; docker rmi cap-build-again >/dev/null)"
check "an option without its value" "1" "$(own "$d" --progress | grep -ci 'flag.*progress')"
file 'RUN echo dashes'; check "a folder behind --" "1" "$(own --no-cache -- "$d" | grep -c '^dashes')"
printf '# syntax=example.com/other\nFROM %s\n' "$IMG" >"$d/Dockerfile"; check "another syntax behind --" "BuildKit" "$(mkdir "$d/bin"; printf '#!/bin/sh\n[ "$1" = buildx ] || [ "$DOCKER_BUILDKIT" = 0 ] || echo BuildKit\n' >"$d/bin/docker"; chmod +x "$d/bin/docker"; sed "s#^PATH=#PATH=$d/bin:#" "$CAP" >"$d/cli"; sh "$d/cli" build -- "$d")"
# Lines that wait in an image for the builds from it
file 'WORKDIR /w\nONBUILD COPY f .\nONBUILD RUN echo "$0" >/shell\nSHELL ["/bin/ash", "-c"]\nENTRYPOINT ["cat"]'; own -t cap-build-base "$d" >/dev/null
check "ONBUILD waits in the image" '["COPY f .","RUN echo \"$0\" \u003e/shell"] ["/bin/ash","-c"]' "$(docker image inspect -f '{{json .Config.OnBuild}} {{json .Config.Shell}}' cap-build-base | sed 's/>/\\u003e/')"
echo 'FROM cap-build-base' >"$d/child.df"
child() { own --no-cache -t cap-build-child -f "$d/child.df" "$d" >"$d/log"; echo "$(run cap-build-child /w/f /shell | xargs) $(docker image inspect -f '{{len .Config.OnBuild}}' cap-build-child)"; }
check "and runs in a build from it" "x /bin/ash 0 1" "$(child) $(grep -c '^# Executing 2 build triggers' "$d/log")"
docker save cap-build-base -o "$d/base.tar"; docker rmi cap-build-child cap-build-base >/dev/null; docker load -q -i "$d/base.tar" >/dev/null
check "also after save and load" "x /bin/ash 0" "$(child)"; docker rmi cap-build-child cap-build-base >/dev/null
# Whoever made an image can have put anything there.
odd() { rm -rf "$d/odd"; mkdir "$d/odd"; tar -xf "$d/base.tar" -C "$d/odd"; rm -f "$d/odd/index.json" "$d/odd/oci-layout"
  local c; c=$(grep -rl '"OnBuild":\["COPY f \.",[^]]*\]' "$d/odd" | head -1); sed -i 's/"OnBuild":\["COPY f \.",[^]]*\]/"OnBuild":["'"$1"'"]/' "$c"
  # Its name is its digest.
  local n; n=$(sha256sum <"$c" | cut -c1-64); mv "$c" "$(dirname "$c")/$n"; sed -i "s/$(basename "$c" .json)\(\.json\)\?\"/$n\"/" "$d/odd/manifest.json"
  tar -cf - -C "$d/odd" . | docker load -q >/dev/null; own -t cap-build-child -f "$d/child.df" "$d" | grep -v '^#' | tail -1; docker rmi cap-build-child cap-build-base >/dev/null 2>&1; }
check "refused: a FROM in an image's ONBUILD" "FROM as an ONBUILD trigger isn't allowed" "$(odd 'FROM cap-build-base')"
check "refused: an unknown word there"        "unknown instruction: RUNN" "$(odd 'RUNN x')"
check "refused: a heredoc there"              "1" "$(odd 'RUN <<EOF' | grep -c 'does not support a heredoc behind ONBUILD')"
file 'ONBUILD FROM x'; check "refused: ONBUILD FROM" "1" "$(own "$d" | grep -c "FROM as an ONBUILD trigger isn't allowed")"
file 'COPY --chmod=u+q f /x'; check "refused: an unknown mode" "1" "$(own "$d" | grep -c 'invalid mode for --chmod: u+q')"
file 'COPY f[ /x'; check "refused: a pattern without an end" "1" "$(own "$d" | grep -c 'syntax error in pattern: f\[')"
file 'COPY nodir/*.x /x'; check "refused: a pattern in a folder that is not there" "1" "$(own "$d" | grep -c 'nodir: no such file')"
file 'SHELL []'; check "refused: an empty SHELL" "1" "$(own "$d" | grep -c 'SHELL needs the')"
mkdir "$d/ign"; printf 'left\nDockerfile\n.dockerignore\n' >"$d/ign/.dockerignore"; echo x >"$d/ign/f"; printf "FROM $IMG\nCOPY . /all\n" | tee "$d/ign/Dockerfile" >"$d/apart.df"
check "a Dockerfile that .dockerignore names" "f f" "$(for f in "$d/ign/Dockerfile" "$d/apart.df"; do own -t cap-build-again -f "$f" "$d/ign" >/dev/null; run cap-build-again ls -A /all; done | xargs; docker rmi cap-build-again >/dev/null)"
printf '\xef\xbb\xbf# a comment\nFROM %s\nRUN echo marked >/f\n' "$IMG" >"$d/Dockerfile"
check "a file with a byte order mark" "marked" "$(own -t cap-build-again "$d" >/dev/null; run cap-build-again cat /f; docker rmi cap-build-again >/dev/null)"
file 'ARG X\nENV Y=${X:?we need it}'; check "a variable that must be there" "1" "$(own "$d" | grep -c 'X: we need it')"
file 'ENV Y=${PATH%%:*}'; check "refused: cutting a variable" "1" "$(own "$d" | grep -c 'this form of a variable: ${PATH%:\*}, in its own builder.*DOCKER_BUILDKIT=1')"
mkdir "$d/two"; echo there >"$d/two/f"; printf "FROM $IMG\nCOPY f /f\n" >"$d/apart.df"
check "Dockerfile outside of the context" "there" "$(own -q -t cap-build-apart -f "$d/apart.df" "$d/two" >/dev/null; run cap-build-apart cat /f)"
# Caches of the own builder
file "RUN --mount=type=cache,id=capbuild$$,target=/c echo \$RANDOM\$RANDOM >>/c/n; wc -l </c/n"
one() { own --no-cache "$d" | grep -xE '[0-9]+'; }
check "a cache stays"         "1 2"      "$(one) $(one)"
check "unused step is reused" "1"        "$(own "$d" >/dev/null; own "$d" | grep -c 'Using cache')"
check "caches in system df"   "1"        "$(docker system df -v 2>/dev/null | grep -c 'exec.cachemount' | awk '{print ($1 > 0)}')"
"$CAP" builder prune -af --filter until=1h >/dev/null 2>&1; check "prune by age keeps it" "3" "$(one)"
"$CAP" builder prune -af >/dev/null 2>&1; check "prune removes it" "1" "$(one)"
file 'RUN --mount=type=cache,target=/c,sharing=locked if mkdir /c/lock; then sleep .4; rmdir /c/lock; else echo clash; fi'
check "locked caches take turns" "0" "$( (own --no-cache "$d" & own --no-cache "$d" & own --no-cache "$d" & wait) | grep -c '^clash')"
"$CAP" buildx ls >/dev/null 2>&1; docker buildx ls >/dev/null 2>&1; docker system df >/dev/null
check "no BuildKit without need" "$before" "$(traces)"
docker rmi cap-build-apart >/dev/null 2>&1
}

same() { # each file in tests/build, by both builders
one() { local c=$1 w=$2
  sed "s,BASE,$IMG," "tests/build/$c.df" >"$d/$c.$w"
  "$w" -t "cap-build-$c-$w" -f "$d/$c.$w" "$d/ctx" >"$d/$c.$w.log" || { tail -5 "$d/$c.$w.log" >"$d/$c.$w.txt"; return; }
  run "cap-build-$c-$w" sh -c "$LIST" >"$d/$c.$w.txt" 2>&1; docker rmi "cap-build-$c-$w" >/dev/null; }
mkdir "$d/ctx"; (cd "$d/ctx" && context)
for c in heredoc copy add mounts stage vars forms escape; do one $c own & done; wait
for c in heredoc copy add mounts stage vars forms escape; do one $c kit & done; wait
for c in heredoc copy add mounts stage vars forms escape; do check "same result as BuildKit: $c" "yes" "$([ "$(wc -l <"$d/$c.own.txt")" -gt 50 ] && diff "$d/$c.kit.txt" "$d/$c.own.txt" >"$d/diff" && echo yes || head -12 "$d/diff" "$d/$c.own.txt")"; done
}

kit_() { # what a project of today needs, through buildx and Compose
printf 'very-secret-%s' $$ >"$d/token"; mkdir "$d/app" "$d/inline"
cat >"$d/app/package.json" <<'P'
{"name": "app", "version": "1.0.0", "dependencies": {"is-odd": "3.0.1"}, "scripts": {"build": "mkdir -p dist && cp main.js dist/ && cp -r node_modules dist/"}}
P
echo 'console.log("odd", require("is-odd")(7), require("fs").readFileSync("/size", "utf8").trim())' >"$d/app/main.js"
cat >"$d/app/Dockerfile" <<P
# syntax=docker/dockerfile:1
FROM $NODE AS deps
WORKDIR /app
COPY package.json .
ENV NODE_EXTRA_CA_CERTS=/run/secrets/trusted
RUN --mount=type=cache,target=/root/.npm --mount=type=secret,id=trusted npm install --no-audit --no-fund
FROM deps AS build
COPY . .
RUN npm run build
FROM $NODE
COPY --from=build /app/dist /app
RUN --mount=type=secret,id=token <<EOF
wc -c </run/secrets/token >/size
echo heredoc >/doc
EOF
CMD ["node", "/app/main.js"]
P
# Behind a proxy that signs again, npm needs the certificates too. BuildKit itself gets them from the engine.
local trusted; for trusted in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem /etc/ssl/cert.pem; do [ -s $trusted ] && break; done
# A step does not get the proxy that BuildKit itself has, as in Docker.
local proxy=(); case ${https_proxy:-localhost} in *localhost*|*127.*|*::1*) ;; *) proxy=(--build-arg https_proxy);; esac
kit "${proxy[@]}" -t cap-build-node --secret id=token,src="$d/token" --secret id=trusted,src=$trusted "$d/app" >"$d/log"; check "a Node project builds with BuildKit" "0" $?
[ -s "$d/log" ] && tail -3 "$d/log" | grep -i error
check "and runs"              "odd true $(wc -c <"$d/token") heredoc" "$(run cap-build-node) $(run cap-build-node cat /doc)"
docker save cap-build-node -o "$d/image.tar"; mkdir "$d/image"; tar -xf "$d/image.tar" -C "$d/image"
hits() { LC_ALL=C grep -aoF "$1" | wc -l; }
unpacked() { find "$d/image" -type f | while read -r f; do gzip -dcq "$f" 2>/dev/null || cat "$f"; done; } # a layer may be packed
check "the secret is not in the image" "0 0 yes" "$(docker history --no-trunc cap-build-node | hits very-secret) $(unpacked | hits "$(cat "$d/token")") $([ "$(unpacked | hits is-odd)" -gt 0 ] && echo yes)"
check "a second build is reused" "yes" "$([ "$(kit -t cap-build-node --secret id=token,src="$d/token" "$d/app" | grep -c CACHED)" -ge 8 ] && echo yes)"
# The proxy settings of the engine without those that only lead to this computer itself.
proxies() { tr '\0' '\n' | grep -iE '^(https?|no)_proxy=.' | grep -viE '^https?_proxy=([a-z]*://)?([^/]*@)?(localhost|127\.|\[::1)' | sort | md5sum; }
theirs() { docker exec $BOX sh -c "$1" 2>/dev/null; }
check "BuildKit has the certificates of this computer" "$(md5sum <$trusted) read-only" "$(theirs 'cat /etc/ssl/certs/ca-certificates.crt' | md5sum) $(theirs ': >>/etc/ssl/certs/ca-certificates.crt' || echo read-only)"
check "and the engine's proxy settings" "$(proxies <"/proc/$(ss -xlpH src unix:/run/capillary.sock | grep -o 'pid=[0-9]*' | head -1 | cut -c5-)/environ")" "$(theirs 'cat /proc/1/environ' | proxies)"
check "which no other container gets" "0 0" "$(run -e X=1 $IMG env | grep -ic _proxy=) $(run --name buildx_buildkit_other $IMG grep -c ' /etc/ssl' /proc/mounts)"
file 'RUN --mount=type=secret,id=token wc -c </run/secrets/token'
check "capillary sees that --secret needs BuildKit" "$(wc -c <"$d/token")" "$(t "$CAP" build --progress plain --no-cache --secret id=token,src="$d/token" "$d" 2>&1 | awk '$3 ~ /^[0-9]+$/ && NF == 3 {print $3}')"
check "and with image build and --metadata-file" "$(wc -c <"$d/token") yes" "$(t "$CAP" image build --progress plain --no-cache --secret id=token,src="$d/token" "$d" 2>&1 | awk '$3 ~ /^[0-9]+$/ && NF == 3 {print $3}') $(t "$CAP" build --metadata-file "$d/meta" "$d" --secret id=token,src="$d/token" >/dev/null 2>&1; grep -q containerimage "$d/meta" && echo yes)"
mkdir "$d/left"; echo x >"$d/left/secret.env"; echo secret.env >"$d/left/app.df.dockerignore"; printf "FROM $IMG\nCOPY . /all\n" >"$d/left/app.df"
check "app.df.dockerignore keeps files out" "app.df app.df.dockerignore" "$(own -t cap-build-left -f "$d/left/app.df" "$d/left" >"$d/log"; run cap-build-left ls /all | xargs)"
check "BuildKit's container"  "true $BOX" "$(docker inspect -f '{{.State.Running}} {{slice .Name 1}}' $BOX)"
cp "$d/token" "$d/inline/"
cat >"$d/inline/compose.yaml" <<P
name: capbuild
services:
  app:
    image: cap-build-inline
    network_mode: none
    build:
      context: .
      dockerfile_inline: |
        FROM $IMG
        RUN --mount=type=cache,target=/c --mount=type=secret,id=token <<EOF
        wc -c </run/secrets/token >/size
        EOF
        CMD ["cat", "/size"]
      secrets: [token]
secrets: {token: {file: ./token}}
P
printf "FROM $IMG\nCMD echo wrong\n" >"$d/inline/Dockerfile"
check "Compose with dockerfile_inline" "$(wc -c <"$d/token")" "$(cd "$d/inline" && DOCKER_BUILDKIT=1 t "$CAP" compose build >"$d/log" 2>&1 || tail -5 "$d/log"; DOCKER_BUILDKIT=1 t "$CAP" compose run --rm -T app 2>/dev/null)"
(cd "$d/inline" && "$CAP" compose down >/dev/null 2>&1)
# A context with a builder of its name, as the Mac app makes them: `docker build` alone then keeps the image.
file 'RUN echo plain >/p'
( export DOCKER_CONFIG=$d/config; mkdir -p "$DOCKER_CONFIG/cli-plugins"
  for p in ~/.docker/cli-plugins /usr/local/lib/docker/cli-plugins /usr/libexec/docker/cli-plugins /usr/lib/docker/cli-plugins; do [ -d $p ] && cp -sn $p/* "$DOCKER_CONFIG/cli-plugins/" 2>/dev/null; done
  unset DOCKER_HOST
  docker buildx create --name capillary --node capillary --driver docker-container --driver-opt default-load=true unix:///run/capillary.sock
  docker context create capillary --docker host=unix:///run/capillary.sock; docker context use capillary
  t docker build -t cap-build-context "$d" ) >"$d/log" 2>&1
check "plain docker with the context" "plain" "$(run cap-build-context cat /p)"
docker rmi cap-build-node cap-build-inline cap-build-left cap-build-context >/dev/null 2>&1
}

wire() { # how requests are read, and programs whose client leaves
python3 -I - "$d" "$IMG" <<'P' >"$d/wire"
import io, json, re, socket, sys, tarfile, threading, time
def dial():
    s = socket.socket(socket.AF_UNIX); s.settimeout(30); s.connect("/run/capillary.sock"); return s
def ask(s, method, path, body=b"", chunks=None, extra=""):
    head = f"{method} {path} HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\n{extra}"
    if chunks is None: s.sendall(f"{head}Content-Length: {len(body)}\r\n\r\n".encode() + body)
    else:
        s.sendall(f"{head}Transfer-Encoding: chunked\r\n\r\n".encode())
        for c in chunks: s.sendall(b"%x\r\n%s\r\n" % (len(c), c))
        s.sendall(b"0\r\n\r\n")
    got = b""
    while b"\r\n\r\n" not in got:
        x = s.recv(1)
        if not x: return 0, b""
        got += x
    if b" 204 " in got.split(b"\r\n")[0] or b" 101 " in got.split(b"\r\n")[0]: return int(got.split()[1]), b""
    n = re.search(rb"content-length: (\d+)", got, re.I); out = b""
    while n and len(out) < int(n[1]): out += s.recv(65536)
    return int(got.split()[1]), out
s = dial()
code, out = ask(s, "POST", "/v1.44/containers/create?name=capbuild_buildx_build", json.dumps({"Image": sys.argv[2], "Cmd": ["sleep", "1000"], "HostConfig": {"NetworkMode": "none"}}).encode())
print("create", code)
b = io.BytesIO(); a = tarfile.open(fileobj=b, mode="w"); i = tarfile.TarInfo("f"); i.size = 3; a.addfile(i, io.BytesIO(b"abc")); a.close()
raw = b.getvalue()
print("upload", ask(s, "PUT", "/v1.44/containers/capbuild_buildx_build/archive?path=/", chunks=[raw[:700], raw[700:]], extra="")[0])
print("start on the same connection", ask(s, "POST", "/v1.44/containers/capbuild_buildx_build/start")[0])
code, out = ask(dial(), "POST", "/v1.44/containers/capbuild_buildx_build/exec", json.dumps({"AttachStdin": True, "AttachStdout": True, "Cmd": ["sh", "-c", "yes | head -c 9000000; cat; echo end >/ended"]}).encode())
print("exec", code); e = json.loads(out)["Id"]
s = dial(); ask(s, "POST", f"/v1.44/exec/{e}/start", b'{"Detach":false,"Tty":false}', extra="Connection: Upgrade\r\nUpgrade: tcp\r\n"); s.recv(1000); s.close()
for _ in range(100):
    on = json.loads(ask(dial(), "GET", f"/v1.44/exec/{e}/json")[1])["Running"]
    if not on: break
    time.sleep(.1)
print("still running", on)
def web(path): # a WebSocket, and a function that reads the next frame
    s = dial(); s.sendall(f"GET {path} HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: MDEyMzQ1Njc4OWFiY2RlZg==\r\n\r\n".encode()); f = s.makefile("rb"); code = f.readline().split()[1].decode()
    while f.readline().strip(): pass
    def read():
        a, n = f.read(2); n = n if n < 126 else int.from_bytes(f.read(2), "big"); return a & 15, f.read(n)
    return code, s, read
def put(s, first, data): m = b"wxyz"; s.sendall(bytes([first, 128 | len(data)] if len(data) < 126 else [first, 254, len(data) >> 8, len(data) & 255]) + m + bytes(c ^ m[i % 4] for i, c in enumerate(data)))
def until(read, end):
    got = b""
    while not end(got):
        op, data = read()
        if op == 8: return got, int.from_bytes(data, "big")
        got += data
    return got, 0
def new_exec(*cmd, tty=True): return json.loads(ask(dial(), "POST", "/v1.44/containers/capbuild_buildx_build/exec", json.dumps({"AttachStdin": True, "Tty": tty, "Cmd": cmd}).encode())[1])["Id"]
e = new_exec("sh", "-c", "stty -echo raw; printf ready; head -c 40011 | tail -c 11; exit 5"); code, s, read = web(f"/v1.44/exec/{e}/ws"); until(read, lambda g: b"ready" in g)
put(s, 0x89, b"are you there"); print("| ping", *read()); put(s, 0x02, b"x" * 40000); put(s, 0x00, b"hello "); put(s, 0x8a, b""); put(s, 0x80, b"world")
got, end = until(read, lambda g: False); print("message", got, end, json.loads(ask(dial(), "GET", f"/v1.44/exec/{e}/json")[1])["ExitCode"])
e = new_exec("sh", "-c", "echo $$ >/pid; exec cat"); code, s, read = web(f"/v1.44/exec/{e}/ws"); time.sleep(1); put(s, 0x88, b"\x03\xe8"); print("close", until(read, lambda g: False)[1], s.recv(1))
for _ in range(100):
    on = json.loads(ask(dial(), "GET", f"/v1.44/exec/{e}/json")[1])["Running"]
    if not on: break
    time.sleep(.1)
print("then running", on, "| refused", web(f"/v1.44/exec/{new_exec('true', tty=False)}/ws")[0], web("/v1.44/exec/abc/ws")[0], ask(dial(), "GET", f"/v1.44/exec/{new_exec('true')}/ws")[0], web("/v1.44/containers/capbuild_buildx_build/attach/ws")[0])
ask(dial(), "POST", "/v1.44/containers/create?name=capbuild_ws", json.dumps({"Image": sys.argv[2], "OpenStdin": True, "Cmd": ["sh", "-c", "read x; echo got $x; echo err >&2; exit 2"], "HostConfig": {"NetworkMode": "none"}}).encode())
two = [web(f"/v1.44/containers/capbuild_ws/attach/ws?stream=1&stdout=1{more}") for more in ("&stdin=1&stderr=1", "")]
ask(dial(), "POST", "/v1.44/containers/capbuild_ws/start"); put(two[1][1], 0x81, b"no\n"); time.sleep(1); put(two[0][1], 0x81, b"it\n")
def flood(s, n):
    def go():
        try:
            for _ in range(n): put(s, 0x82, b"x" * 15000)
        except OSError: pass
    threading.Thread(target=go, daemon=True).start()
e = new_exec("sh", "-c", "stty -echo raw; printf ready; head -c 600000 | od -v -An -c"); code, s, read = web(f"/v1.44/exec/{e}/ws"); until(read, lambda g: b"ready" in g); flood(s, 40); s.settimeout(20)
try: print("| flood", until(read, lambda g: False)[0].count(b"x"))
except OSError: print("| flood stuck")
e = new_exec("sh", "-c", "stty -echo raw; printf ready; sleep 100"); code, s, read = web(f"/v1.44/exec/{e}/ws"); until(read, lambda g: b"ready" in g); flood(s, 40); time.sleep(2); s.shutdown(2); s.close()
for _ in range(100):
    on = json.loads(ask(dial(), "GET", f"/v1.44/exec/{e}/json")[1])["Running"]
    if not on: break
    time.sleep(.1)
print("| gone, still running", on)
print("| attach", *(sorted(g.split(b"\n")) + [c] for g, c in (until(x[2], lambda g: False) for x in two)))
P
t docker exec capbuild_buildx_build cat /ended /f >>"$d/wire"
check "names with build, uploads, and a client that leaves" "create 201 upload 200 start on the same connection 204 exec 201 still running False end abc" "$(grep -v '[|]' "$d/wire" | grep -v '^message\|^close' | xargs)"
web() { grep -h "$1" "$d/wire"; }
check "a WebSocket answers a ping" "| ping 10 b'are you there'" "$(web '^| ping')"
check "it passes on a message in pieces, and the end" "message b'hello world' 1000 5" "$(web '^message')"
check "closing it ends the program" "close 1000 b''; then running False | refused 400 404 400 501" "$(web '^close'); $(web '^then')"
check "attached with a WebSocket" "| attach [b'', b'err', b'got it', 1000] [b'', b'got it', 1000]" "$(web '^| attach')"
check "much input for a program that writes more" "| flood 600000" "$(web '^| flood')"
check "a page that goes while the program does not read" "| gone, still running False" "$(web '^| gone')"
check "the same with docker exec -i" "3000000" "$(head -c 3000000 /dev/zero | tr '\0' x | t docker exec -i capbuild_buildx_build od -v -An -c | tr -cd x | wc -c)"
docker rm -f capbuild_ws capbuild_buildx_build >/dev/null
}

idle() { # BuildKit stops after some minutes without a build, and the next build starts it
local id due; file 'RUN echo first >/f'
kit "$d" >/dev/null; id=$(docker inspect -f '{{.Id}}' $BOX); due=$ROOT/due/sleep-$id
state() { docker inspect -f '{{.State.Status}}' $BOX; }
left() { echo $(( ($(cat "$due") - $(awk '{printf "%d", $1 * 1000}' /proc/uptime)) / 60000 )); }
hurry() { echo 1 >"$due.x"; mv "$due.x" "$due"; } # as if the time were over
check "BuildKit has minutes left" "4" "$(left)"
file "RUN sleep $((3*SLOW)); echo slow"; kit --no-cache "$d" >"$d/log" &
for _ in $(seq $((100*SLOW))); do grep -q '^#.*\] RUN sleep' "$d/log" && break; sleep .1; done; hurry; sleep .5
check "a long build goes on"  "running"  "$(state)"
wait $!; check "and ends well" "1" "$(grep -c '^#[0-9]* [0-9.]* slow' "$d/log")"
hurry; for _ in $(seq $((150*SLOW))); do [ "$(state)" == exited ] && break; sleep .1; done
check "BuildKit stops when idle" "exited 1" "$(state) $(docker volume ls -q -f name=${BOX}_state | wc -l)"
file 'RUN echo first >/f'
check "the next build starts it, with its cache" "running 1" "$(o=$(kit "$d"); echo "$(state) $(echo "$o" | grep -c CACHED)")"
}

part() { d=$all/$1; mkdir "$d"; shift; "$@"; echo "$pass $fail" >"$d/count"; }
want=("$@"); [ $# == 0 ] && want=(plain same kit wire idle)
has() { [[ " ${want[*]} " == *" $1 "* ]]; }
[ -z "$had_box" ] || echo "note: BuildKit is here already, and stays"
has plain && (part plain plain)
has same && (part same same) >"$all/same.out" &
has kit && (part kit kit_) >"$all/kit.out" &
has wire && (part wire wire) >"$all/wire.out" &
wait; cat "$all"/{same,kit,wire}.out 2>/dev/null
has idle && (part idle idle)
if [ -z "$had_box" ]; then docker buildx rm capillary >/dev/null 2>&1; docker rm -f $BOX >/dev/null 2>&1; docker volume rm ${BOX}_state >/dev/null 2>&1; fi
docker images --format '{{.Repository}}' 'cap-build-*' | sort -u | xargs -r docker rmi >/dev/null 2>&1 # of a part that broke off
[ -z "$had_image" ] && docker rmi moby/buildkit:buildx-stable-1 >/dev/null 2>&1
read -r pass fail < <(cat "$all"/*/count | awk '{p += $1; f += $2} END {print p+0, f+0}')
echo; echo "$pass passed, $fail failed"
[ -n "$KEEP" ] && echo "$all" || rm -rf "$all"
[ "$fail" == 0 ]
