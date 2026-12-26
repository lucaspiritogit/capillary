#!/bin/bash
# Checks the dashboard in a real browser. Needs root, the Docker CLI with Compose, a running capillary daemon, Node 22 or newer, and a
# Chromium: CHROME=/path/to/chrome sudo -E ./tests/dashboard.sh. Takes about a minute. SHOTS=DIR also saves pictures of every view there.
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=unix:///run/capillary.sock DOCKER_BUILDKIT=0
export IMG=${IMG:-mirror.gcr.io/library/alpine:3.20} WEB=${WEB:-18180} P=capdash
CHROME=${CHROME:-$(command -v chromium || command -v chromium-browser || command -v google-chrome)}
[ -x "$CHROME" ] || { echo "no browser found: name one with CHROME=/path/to/chrome"; exit 1; }
command -v node >/dev/null || { echo "this needs node"; exit 1; }
docker version >/dev/null 2>&1 || { echo "capillary is not running, or this user cannot reach it (use sudo)"; exit 1; }
c() { timeout -k 1 $((200*${SLOW:-1})) docker compose -f tests/compose/compose.yaml -p $P "$@" </dev/null; }
clean() { { c down -v --rmi local; docker ps -aq -f name=^capd- | xargs -r docker rm -f; docker image rm capd-image; docker volume ls -q -f name=^capd- | xargs -r docker volume rm; docker network ls -q -f name=^capd- | xargs -r docker network rm; } >/dev/null 2>&1; }
trap clean EXIT; clean
docker image inspect "$IMG" >/dev/null 2>&1 || timeout 100 docker pull -q "$IMG" >/dev/null
c up -d --wait >/dev/null 2>&1 &
{ docker run -d --name capd-sick --health-cmd 'echo no database; exit 1' --health-interval 200ms --health-retries 2 "$IMG" sleep 9999
docker run -d --name capd-flaky --restart always "$IMG" sh -c 'exit 3'
for n in stop again; do docker run -d --name capd-$n --stop-timeout 20 "$IMG" sh -c 'trap "sleep 7; echo saved >>/saved; exit 3" TERM; sleep 9999 & wait'; done
docker run -d --name capd-one --stop-signal KILL --health-cmd 'echo fine' --health-interval 1s -p 127.0.0.1:$((WEB + 1)):80 -p 127.0.0.1:$((WEB + 2)):53/udp -v capd-data:/data "$IMG" sh -c 'echo out; echo err >&2; exec sleep 9999'; } >/dev/null
wait
timeout -k 5 $((200*${SLOW:-1})) node tests/dashboard.mjs "$CHROME" "http://127.0.0.1:${PORT:-7117}"
