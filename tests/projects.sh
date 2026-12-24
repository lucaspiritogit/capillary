#!/bin/bash
# Runs real Compose projects from github.com/docker/awesome-compose, unchanged, and checks that each answers as its README says.
# Needs root, git, the Docker CLI with Compose, a running capillary daemon and the internet. Downloads about 5 GB. The projects use ports such as 80, so one runs
# at a time. Each result is written to $RESULTS at once, and what is "ok" there is not run again. NEW=1 starts from the beginning.
# Name projects to run only those: tests/projects.sh flask-redis. KEEP=1 keeps their images. ENGINE=unix:///PATH uses another engine.
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=${ENGINE:-unix:///run/capillary.sock} COMPOSE_PROGRESS=plain COMPOSE_MENU=false
MIRROR=${MIRROR-mirror.gcr.io} # asked first for images of Docker Hub, which limits how much one may pull
RESULTS=${RESULTS:-/var/tmp/capillary-projects.tsv}; COMMIT=2fee7d3e736cd8a6576bdbc8ac8b85508b5f5959
docker compose version >/dev/null 2>&1 && docker version >/dev/null 2>&1 || { echo "needs Compose and a running engine that this user can reach (use sudo)"; exit 1; }
[ -z "$NEW" ] || rm -f "$RESULTS"
touch "$RESULTS" || exit 1
SLOW=${SLOW:-1}; names=" $* "; all=$(mktemp -d); p=; dc() { timeout -k 5 $((${T:-900}*SLOW)) docker compose -p capreal --project-directory "$all/src/$p" "$@"; }
tidy() { [ -z "$p" ] || { dc down -v -t 2 ${KEEP:---rmi all} --remove-orphans; [ "$KEEP" ] || docker builder prune -af; } >/dev/null 2>&1; }
[ -z "$KEEP" ] || KEEP=--remove-orphans
trap 'tidy; rm -rf "$all"' EXIT; trap 'exit 130' INT TERM
git init -q "$all/src" && git -C "$all/src" fetch -q --depth 1 https://github.com/docker/awesome-compose $COMMIT && git -C "$all/src" checkout -q FETCH_HEAD || exit 1

get() { # port, path and options for curl. Tries for up to $W seconds until the answer has $want in it
  local n=$((SECONDS + ${W:-120}*SLOW)) o; while :; do o=$(curl -sSL --noproxy '*' -m 20 "${@:3}" "http://127.0.0.1:$1$2" 2>&1); grep -qE -- "$want" <<<"$o" && { echo "$o"; return; }; [ $SECONDS -lt $n ] || { echo "$o"; return 1; }; sleep 1; done; }
pr() { # project, what the answer must have in it, port, path and options for curl
  if [ "$names" != "  " ]; then case $names in *" $1 "*) ;; *) return ;; esac
  elif grep -q "^ok	$1	" "$RESULTS"; then return; fi
  local want=$2 start=$SECONDS up out state i; p=$1; fail=
  for i in $(dc config --images 2>/dev/null | grep -v ^capreal); do case $i in *.*/*) continue ;; */*) m=$MIRROR/$i ;; *) m=$MIRROR/library/$i ;; esac
    [ -z "$MIRROR" ] || docker image inspect "$i" >/dev/null 2>&1 || { timeout 600 docker pull -q "$m" && docker tag "$m" "$i" && docker rmi "$m"; } >/dev/null 2>&1; done
  if out=$(dc up -d --build 2>&1); then [ -z "$AGAIN" ] || { sleep 20; dc ps -a --format '{{.Service}}: {{.Status}}'; dc up -d 2>/dev/null; }; up=$((SECONDS - start)); out=$(get "${@:3}") && state=ok || state=FAIL; else up=$((SECONDS - start)); state=UP; fi
  { grep -v "^[A-Z]*	$1	\|^ok	$1	" "$RESULTS" >"$all/r"; printf '%s\t%s\t%s services\tup in %s s\tanswer after %s s\n' $state "$1" "$(dc config --services 2>/dev/null | wc -l)" $up $((SECONDS - start - up)) >>"$all/r"; cat "$all/r" >"$RESULTS"; tail -1 "$all/r"; }
  [ $state = ok ] || { bad=1; echo "  wanted: $2"; tail -c 1500 <<<"$out" | sed 's/^/  got: /'; dc ps -a | sed 's/^/  ps: /'; dc logs --tail 12 2>&1 | cut -c1-250 | sed 's/^/  log: /'; }
  tidy; p=; }

pr flask-redis 'This webpage has been viewed [2-9] time' 8000 /
pr nginx-golang-postgres '"Blog post #4"' 80 /
pr nginx-golang '██' 80 /
pr traefik-golang '██' 80 / # Traefik finds the other container through the engine's API at /var/run/docker.sock
pr apache-php 'Hello World!' 80 /
pr fastapi '"message": *"OK"' 8000 /
pr django 'The install worked successfully' 8000 /
pr nginx-flask-mongo 'Hello from the MongoDB client!' 80 /
pr nginx-flask-mysql 'Blog post #4' 80 /
pr nginx-nodejs-redis 'web2: Number of visits is: [0-9]+' 80 /
pr nginx-wsgi-flask 'Hello World!' 80 /
pr react-express-mongodb '<div id="root">' 3000 /
pr wordpress-mysql 'WordPress' 80 /wp-admin/install.php
pr prometheus-grafana '"database": *"ok"' 3000 /api/health
pr gitea-postgres 'Gitea' 3000 /
W=300 pr postgresql-pgadmin 'pgAdmin' 5050 /
pr sparkjava-mysql '"Blog post #4"' 8080 /
# Its backend starts together with the database and gives up if that is not ready within seconds. A second `up` starts it again.
AGAIN=1 pr spring-postgres 'Hello from Docker!' 8080 /

echo; echo "$(grep -c '^ok	' "$RESULTS") ok, $(grep -vc '^ok	' "$RESULTS") not. All results are in $RESULTS"
[ -z "$bad" ]
