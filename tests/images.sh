#!/bin/bash
# Runs popular images and checks that each really works: a database answers a query, a web server a request,
# a language runs a program. Needs root, the Docker CLI, a running capillary daemon and the internet. Downloads about 12 GB.
# $JOBS images are checked at a time (4). Those marked `big` need more memory: they come last, $BIG at a time (2).
# Each result is written to $RESULTS at once, and what is "ok" there is not run again: after a stop, just start it again. NEW=1 starts
# from the beginning. Name images to run only those: tests/images.sh postgres nginx. An image is removed after its check, unless it
# was there before. KEEP=1 keeps them. ENGINE=unix:///PATH runs the same checks with another engine, such as Docker.
cd "$(dirname "$0")/.." || exit 1
export DOCKER_HOST=${ENGINE:-unix:///run/capillary.sock} DOCKER_BUILDKIT=0
MIRROR=${MIRROR-mirror.gcr.io} # asked first for images of Docker Hub, which limits how much one may pull
RESULTS=${RESULTS:-/var/tmp/capillary-images.tsv}
docker version >/dev/null 2>&1 || { echo "the engine is not running, or this user cannot reach it (use sudo)"; exit 1; }
[ -z "$NEW" ] || rm -f "$RESULTS"
touch "$RESULTS" || exit 1
SLOW=${SLOW:-1}; JOBS=${JOBS:-4}; BIG=${BIG:-2}; names=" $* "; all=$(mktemp -d); chmod 755 "$all"
trap 'kill $(jobs -p) 2>/dev/null; wait; d rm -fv $(d ps -aq -f name=^capimg-) >/dev/null 2>&1; rm -rf "$all"' EXIT; trap 'exit 130' INT TERM

d() { timeout -k 1 $((${T:-180}*SLOW)) docker "$@"; }
up() { d run -d --name $c "$@" >/dev/null; }                  # the container that is checked
one() { d run --rm "$@"; }
in_() { d exec $c "$@"; }
try() { # until it works, for up to $W seconds
  local o n=$((SECONDS + ${W:-120}*SLOW)); until o=$("$@" 2>&1); do [ $SECONDS -lt $n ] || { echo "$o"; return 1; }; [ -n "$(d ps -q -f name=^$c\$)" ] || { echo "$o; the container ended"; return 1; }; sleep 1; done; echo "$o"; }
web() { # container port, path and options for curl. Goes through a published port
  local p; p=$(d port $c "$1" | head -1); curl -fsS --noproxy '*' -m 20 "${@:3}" "http://$p$2"; }
clean() { d rm -fv $c $c-2; d network rm $c; } >/dev/null 2>&1
pull() { # finds the image, and sets $I
  case $1 in *.*/*) I=$1 ;; *) I=${MIRROR:-docker.io}/$1 ;; esac
  if d image inspect "$I" >/dev/null 2>&1; then had=1; return; fi
  had=; T=1500 d pull -q "$I" >"$work/pull" 2>&1 && return
  case $1 in *.*/*) false ;; *) I=docker.io/$1; T=1500 d pull -q "$I" >"$work/pull" 2>&1 ;; esac; }
im() { # name, image, what the output must have in it (an extended regular expression). The check is on stdin
  local code; code=$(cat)
  if [ "$names" != "  " ]; then case $names in *" $1 "*) ;; *) return ;; esac
  elif grep -q "^ok	$1	" "$RESULTS"; then return; fi
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done
  check "$1" "$2" "$3" "$code" & }
big() { [ -n "$bigs" ] || { wait; bigs=1; JOBS=$BIG; }; im "$@"; }
check() {
  local c=capimg-$1 work=$all/$1 start pulled size out state line
  mkdir "$work"; clean; start=$SECONDS
  if pull "$2"; then
    pulled=$((SECONDS - start)); size=$(($(d image inspect -f '{{.Size}}' "$I") / 1000000)); start=$SECONDS
    out=$(eval "$4" 2>&1 </dev/null)
    if grep -qE -- "$3" <<<"$out"; then state=ok; else state=FAIL; fi
  else state=PULL; pulled=$((SECONDS - start)); size=0; out=$(cat "$work/pull"); fi
  line=$(printf '%s\t%s\t%s\t%s MB\t%s s\t%s s' "$state" "$1" "${I#"$MIRROR"/}" "$size" "$pulled" "$((SECONDS - start))")
  { flock 9; grep -v "^[A-Z]*	$1	\|^ok	$1	" "$RESULTS" >"$work/r"; echo "$line" >>"$work/r"; cat "$work/r" >"$RESULTS"
    printf '%-4s  %-15s %-46s %5s MB, pulled in %s s, checked in %s s\n' "$state" "$1" "${I#"$MIRROR"/}" "$size" "$pulled" "$((SECONDS - start))"
    [ $state = ok ] || { : >"$all/failed"; echo "  wanted: $3"; tail -c 1500 <<<"$out" | sed 's/^/  got: /'; d logs --tail 15 $c 2>&1 | cut -c1-300 | sed 's/^/  log: /'; }
  } 9>>"$all/lock"
  clean; [ -n "$had$KEEP" ] || d rmi -f "$I" >/dev/null 2>&1; }

# --- Databases and queues
im postgres library/postgres:17 '^ *42$' <<'X'
up -e POSTGRES_PASSWORD=x $I; try in_ psql -h 127.0.0.1 -U postgres -tc 'create table t as select 40 + 2 as n'; in_ psql -U postgres -tc 'select n from t'
X
im mariadb library/mariadb:11 '^42$' <<'X'
up -e MARIADB_ROOT_PASSWORD=x -e MARIADB_DATABASE=a $I; try in_ mariadb -h 127.0.0.1 -px a -e 'create table t (n int); insert into t values (42)'; in_ mariadb -px a -Ne 'select n from t'
X
im redis library/redis:7 '^42$' <<'X'
up $I redis-server --appendonly yes; try in_ redis-cli set a 41; in_ redis-cli incr a
X
im valkey valkey/valkey:8 '^42$' <<'X'
up $I; try in_ valkey-cli set a 41; in_ valkey-cli incr a
X
im memcached library/memcached:1-alpine '^VALUE a 0 2' <<'X'
up $I; try in_ sh -c 'printf "set a 0 0 2\r\n42\r\nget a\r\nquit\r\n" | nc 127.0.0.1 11211'
X
im mongo library/mongo:7 '^42$' <<'X'
up $I; try in_ mongosh --quiet --eval 'db.t.insertOne({n: 42}); db.t.findOne().n'
X
im rabbitmq library/rabbitmq:4-management '"payload":"42"' <<'X'
up -p 127.0.0.1::15672 -e RABBITMQ_DEFAULT_USER=me -e RABBITMQ_DEFAULT_PASS=x $I; r() { web 15672 "/api/$1" -u me:x -H 'Content-Type: application/json' "${@:2}"; }
W=180 try r queues/%2f/jobs -X PUT -d '{"durable":true}'; r exchanges/%2f/amq.default/publish -d '{"properties":{},"routing_key":"jobs","payload":"42","payload_encoding":"string"}'
r queues/%2f/jobs/get -d '{"count":1,"ackmode":"ack_requeue_false","encoding":"auto"}'
X
im influxdb library/influxdb:2-alpine 'i:42' <<'X'
up -p 127.0.0.1::8086 -e DOCKER_INFLUXDB_INIT_MODE=setup -e DOCKER_INFLUXDB_INIT_USERNAME=me -e DOCKER_INFLUXDB_INIT_PASSWORD=geheim123 -e DOCKER_INFLUXDB_INIT_ORG=o -e DOCKER_INFLUXDB_INIT_BUCKET=b $I
try in_ influx write -b b 't n=42i' >/dev/null; sleep 1; in_ influx query --raw 'from(bucket: "b") |> range(start: -1h)' | grep -q ',42,' && echo i:42
X
im couchdb library/couchdb:3 '"n":42' <<'X'
up -p 127.0.0.1::5984 -e COUCHDB_USER=me -e COUCHDB_PASSWORD=x $I; try web 5984 /t -u me:x -X PUT; web 5984 /t/a -u me:x -X PUT -d '{"n":42}'; web 5984 /t/a -u me:x
X
im etcd quay.io/coreos/etcd:v3.5.17 '^42$' <<'X'
up $I; try in_ etcdctl put a 42; in_ etcdctl get a --print-value-only
X
im nats library/nats:2-alpine '"connections"' <<'X'
up -p 127.0.0.1::8222 $I -js -m 8222; try web 8222 /varz
X
im mosquitto library/eclipse-mosquitto:2 '^42$' <<'X'
up $I; try in_ mosquitto_pub -t a -m 42 -r; in_ mosquitto_sub -t a -C 1 -W 5
X
# --- Web servers and proxies
im nginx library/nginx:1.27 'Welcome to nginx' <<'X'
up -p 127.0.0.1::80 $I; try web 80 /; in_ nginx -s reload; sleep 1; web 80 /
X
im httpd library/httpd:2.4 'It works!' <<'X'
up -p 127.0.0.1::80 $I; try web 80 /
X
im caddy library/caddy:2 '^hello from caddy$' <<'X'
up -p 127.0.0.1::80 $I sh -c 'printf ":80\nrespond \"hello from caddy\"\n" >/etc/caddy/Caddyfile; exec caddy run -c /etc/caddy/Caddyfile'; try web 80 /
X
im traefik library/traefik:v3.2 '^OK$' <<'X'
up -p 127.0.0.1::8080 $I --ping=true --entrypoints.traefik.address=:8080 --api.insecure=true; try web 8080 /ping
X
im haproxy library/haproxy:3.0 'hello from haproxy' <<'X'
printf 'defaults\n mode http\n timeout client 5s\n timeout server 5s\n timeout connect 5s\nfrontend a\n bind :80\n http-request return status 200 content-type text/plain string "hello from haproxy"\n' >"$work/haproxy.cfg"; chmod 755 "$work"
up -p 127.0.0.1::80 -v "$work/haproxy.cfg:/usr/local/etc/haproxy/haproxy.cfg:ro" --sysctl net.ipv4.ip_unprivileged_port_start=0 $I; try web 80 /
X
im whoami traefik/whoami:v1.10 '^Hostname: box$' <<'X'
up -h box -p 127.0.0.1::80 $I; try web 80 /
X
# --- Languages
im node library/node:22 '^hello 42 [0-9]+$' <<'X'
one $I sh -c 'cd /tmp && npm init -y >/dev/null && npm install --silent left-pad@1.3.0 && node -e "const p = require(\"left-pad\"); fetch(\"https://registry.npmjs.org/left-pad\").then(r => r.text()).then(t => console.log(p(\"hello\", 5), 42, t.length))"'
X
im python library/python:3.12 '^42 [0-9.]+$' <<'X'
one $I sh -c 'pip install -q --root-user-action ignore requests && python -c "import requests, sqlite3, ssl; from concurrent.futures import ProcessPoolExecutor as P; print(sum(P(4).map(abs, [-20, -22])), requests.__version__)"'
X
im golang library/golang:1.23 '^hello 42$' <<'X'
one -w /w $I sh -c 'printf "package main\nimport \"fmt\"\nfunc main() { c := make(chan int); go func() { c <- 42 }(); fmt.Println(\"hello\", <-c) }\n" >main.go && go run main.go'
X
im rust library/rust:1-slim '^hello 42$' <<'X'
one -w /w $I sh -c 'cargo init -q --name w . && printf "fn main() { println!(\"hello {}\", std::thread::spawn(|| 42).join().unwrap()); }\n" >src/main.rs && cargo run -q'
X
im temurin library/eclipse-temurin:21-jdk '^hello 42$' <<'X'
one -w /w --memory 512m $I sh -c 'printf "class A { public static void main(String[] a) throws Exception { var e = java.util.concurrent.Executors.newVirtualThreadPerTaskExecutor(); System.out.println(\"hello \" + e.submit(() -> 42).get()); System.exit(0); } }\n" >A.java && javac A.java && java A'
X
im php library/php:8.3-apache '^hello 42$' <<'X'
up -p 127.0.0.1::80 $I sh -c 'echo "<?php echo \"hello \", 40 + 2, \"\n\";" >/var/www/html/index.php; exec apache2-foreground'; try web 80 /
X
im ruby library/ruby:3.3-slim '^hello 42$' <<'X'
one $I sh -c 'gem install --silent rake >/dev/null && ruby -rjson -ropenssl -e "puts \"hello #{JSON.parse(%q([42]))[0]}\""'
X
im perl library/perl:5.40-slim '^hello 42$' <<'X'
one $I perl -MJSON::PP -e 'print "hello ", decode_json("[42]")->[0], "\n"'
X
im elixir library/elixir:1.17-slim '^hello 42$' <<'X'
one $I elixir -e 'IO.puts("hello #{Task.await(Task.async(fn -> 42 end))}")'
X
im bun oven/bun:1 '^hello 42$' <<'X'
one $I bun -e 'console.log("hello", await Promise.resolve(42))'
X
im deno denoland/deno:2.1.4 '^hello 42$' <<'X'
one $I eval 'console.log("hello " + await Promise.resolve(42))'
X
# --- Systems. Each installs a package, which needs names, the network, users and many small files
im debian library/debian:12 '^ii +hello ' <<'X'
one $I sh -c 'apt-get update -q && apt-get install -yq sudo hello iputils-ping && useradd -m me && echo "me ALL=(ALL) NOPASSWD: ALL" >/etc/sudoers.d/me && su me -c "sudo dpkg -l hello" && su me -c "ping -c1 127.0.0.1"'
X
im ubuntu library/ubuntu:24.04 '^Hello, world!$' <<'X'
one $I sh -c 'apt-get update -q && apt-get install -yq hello && hello'
X
im fedora library/fedora:41 '^Hello, world!$' <<'X'
one $I sh -c 'dnf install -yq --setopt=install_weak_deps=False hello && hello'
X
im archlinux library/archlinux:latest '^tree v' <<'X'
one $I sh -c 'pacman -Sy --noconfirm tree && tree --version'
X
im alpine library/alpine:3.21 '^tree v' <<'X'
one $I sh -c 'apk add -q --no-cache tree && tree --version'
X
im busybox library/busybox:1.37 '^hello 42$' <<'X'
up $I sh -c 'mkdir /w; echo hello 42 >/w/index.html; exec httpd -f -p 80 -h /w'; try in_ wget -qO- http://127.0.0.1/
X
im rockylinux rockylinux/rockylinux:9 '^tree v' <<'X'
one $I sh -c 'dnf install -yq tree && tree --version'
X
im opensuse opensuse/leap:15.6 '^tree v' <<'X'
one $I sh -c 'zypper -qn install tree >/dev/null && tree --version'
X
im amazonlinux public.ecr.aws/amazonlinux/amazonlinux:2023 '^tree v' <<'X'
one $I sh -c 'dnf install -yq tree && tree --version'
X
im distroless gcr.io/distroless/python3-debian12 '^42 65532$' <<'X'
one -u nonroot $I -c 'import os, ssl; print(42, os.getuid())'
X
im hello-world library/hello-world:latest 'Hello from Docker!' <<'X'
one $I
X
im yq mikefarah/yq:4 '^42$' <<'X'
one $I -n '40 + 2'
X
im systemd registry.access.redhat.com/ubi9-init '^active$' <<'X'
up --privileged $I; try in_ systemctl is-active multi-user.target
X
# --- Applications
im gitea gitea/gitea:1.22 '"full_name":"me/r"' <<'X'
up -p 127.0.0.1::3000 -e GITEA__security__INSTALL_LOCK=true -e GITEA__database__DB_TYPE=sqlite3 $I; try web 3000 /api/v1/version
d exec -u git $c gitea admin user create --username me --password geheim-7Kq --email a@example.com; web 3000 /api/v1/user/repos -u me:geheim-7Kq -H 'Content-Type: application/json' -d '{"name":"r","auto_init":true}' | grep -o '"full_name":"me/r"'
X
im grafana grafana/grafana:11.4.0 '"database": *"ok"' <<'X'
up -p 127.0.0.1::3000 $I; try web 3000 /api/health; web 3000 /api/org -u admin:admin
X
im prometheus prom/prometheus:v3.0.1 '"value":\[[0-9.]+,"1"\]' <<'X'
up -p 127.0.0.1::9090 $I; W=30 try web 9090 /-/ready; for _ in $(seq 40); do o=$(web 9090 '/api/v1/query?query=up'); case $o in *'"1"]'*) break ;; esac; sleep 1; done; echo "$o"
X
im vault hashicorp/vault:1.18 '^42$' <<'X'
up --cap-add IPC_LOCK -e VAULT_DEV_ROOT_TOKEN_ID=x $I; try in_ env VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN=x vault kv put secret/a n=42; in_ env VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN=x vault kv get -field=n secret/a
X
im minio cgr.dev/chainguard/minio:latest '^42$' <<'X' # MinIO itself no longer publishes images
up -v /data $I server /data; echo 42 >"$work/a"; chmod 755 "$work"
mc() { one --network container:$c -v "$work:/w:ro" -e MC_HOST_me=http://minioadmin:minioadmin@127.0.0.1:9000 cgr.dev/chainguard/minio-client:latest "$@"; }
W=60 try mc mb me/box; mc cp /w/a me/box/a; mc cat me/box/a; [ -n "$KEEP" ] || d rmi cgr.dev/chainguard/minio-client:latest >/dev/null
X
im registry library/registry:2 '"repositories":\["t"\]' <<'X'
up -p 127.0.0.1:5029:5000 $I; try web 5000 /v2/; d tag $I localhost:5029/t:1; d push -q localhost:5029/t:1; web 5000 /v2/_catalog; d rmi localhost:5029/t:1 >/dev/null
X
im adminer library/adminer:5 '<title>Login - Adminer' <<'X'
up -p 127.0.0.1::8080 $I; try web 8080 /
X
im uptime-kuma louislam/uptime-kuma:1 'Uptime Kuma|entryPage' <<'X'
up -p 127.0.0.1::3001 $I; try web 3001 /dashboard -L
X
im uv ghcr.io/astral-sh/uv:python3.12-bookworm-slim '^42$' <<'X'
one $I uv run --with requests python -c 'import requests; print(42)'
X
im powershell mcr.microsoft.com/powershell:latest '^hello 42$' <<'X'
one $I pwsh -NoLogo -Command 'Write-Output "hello $(40 + 2)"'
X
im node-red nodered/node-red:4.0 '"version":' <<'X'
up -p 127.0.0.1::1880 $I; try web 1880 /settings -H 'Accept: application/json'
X
# --- These need more memory
big mysql library/mysql:8.4 '^42$' <<'X'
up -e MYSQL_ROOT_PASSWORD=x -e MYSQL_DATABASE=a $I; try in_ mysql -h 127.0.0.1 -px a -e 'create table t (n int); insert into t values (42)'; in_ mysql -px a -Ne 'select n from t'
X
big elasticsearch library/elasticsearch:8.17.0 '"answer":42' <<'X'
up -p 127.0.0.1::9200 -e discovery.type=single-node -e xpack.security.enabled=false -e xpack.ml.enabled=false -e ES_JAVA_OPTS='-Xms512m -Xmx512m' $I; W=240 try web 9200 '/_cluster/health?wait_for_status=yellow' >/dev/null
web 9200 '/t/_doc/1?refresh=true' -X PUT -H 'Content-Type: application/json' -d '{"answer":42}'; echo; web 9200 '/t/_search?q=answer:42'
X
big clickhouse clickhouse/clickhouse-server:24.8-alpine '^42$' <<'X'
up --ulimit nofile=262144:262144 -e CLICKHOUSE_PASSWORD=x $I; try in_ clickhouse-client --password x -q 'select sum(number) from numbers(9) where number > 2 or 1 having 1 format Null'; in_ clickhouse-client --password x -mn -q 'create table t (n Int32) engine = MergeTree order by n; insert into t select 40 + number from numbers(3); select max(n) from t'
X
big dotnet mcr.microsoft.com/dotnet/sdk:8.0 '^Hello, World!$' <<'X'
one -w /w $I sh -c 'dotnet new console --no-restore >/dev/null && dotnet run'
X
big gcc library/gcc:14 '^hello 42$' <<'X'
one -w /w $I sh -c 'printf "#include <iostream>\n#include <thread>\nint main() { int n = 0; std::thread([&] { n = 42; }).join(); std::cout << \"hello \" << n << std::endl; }\n" >a.cc && g++ -o a a.cc && ./a'
X
big systemd-default almalinux/9-init '^active$' <<'X'
up --cgroupns private --cap-add SYS_ADMIN --security-opt apparmor=unconfined --security-opt seccomp=unconfined --tmpfs /run --tmpfs /tmp -v /sys/fs/cgroup:/sys/fs/cgroup:rw --cgroupns host $I; try in_ systemctl is-active multi-user.target
X
big s6 lscr.io/linuxserver/nginx:latest 'Welcome to your.*(server|SWAG|nginx)|<title>' <<'X'
up -e PUID=1000 -e PGID=1000 -p 127.0.0.1::80 $I; try web 80 /
X
big wordpress library/wordpress:6-apache 'Success!' <<'X'
D=${I%/wordpress*}/mariadb:11; d network create $c >/dev/null
d run -d --name $c-2 --network $c -e MARIADB_ROOT_PASSWORD=x -e MARIADB_DATABASE=wp "$D" >/dev/null
up --network $c -p 127.0.0.1::80 -e WORDPRESS_DB_HOST=$c-2 -e WORDPRESS_DB_USER=root -e WORDPRESS_DB_PASSWORD=x -e WORDPRESS_DB_NAME=wp $I; try web 80 /wp-admin/install.php >/dev/null
web 80 '/wp-admin/install.php?step=2' -d 'weblog_title=t&user_name=me&admin_password=geheim-7Kq&admin_password2=geheim-7Kq&admin_email=a@example.com&blog_public=0&Submit=Install'
d rm -fv $c-2 >/dev/null; [ -n "$KEEP" ] || d rmi "$D" >/dev/null
X
big nextcloud library/nextcloud:30-apache '"installed":true' <<'X'
up -p 127.0.0.1::80 $I; try in_ test -e /var/www/html/version.php; sleep 3; try web 80 /status.php >/dev/null
d exec -u www-data $c php occ maintenance:install --admin-user me --admin-pass geheim-7Kq; d exec -u www-data $c php occ status --output=json
X
big dind library/docker:27-dind '^hello from inside$' <<'X'
up --privileged -e DOCKER_TLS_CERTDIR= $I; try in_ docker version >/dev/null; in_ docker run --rm public.ecr.aws/docker/library/alpine:3.20 echo hello from inside
X
big jenkins jenkins/jenkins:lts-alpine 'Unlock Jenkins|Authentication required' <<'X'
up -p 127.0.0.1::8080 $I; W=200 try web 8080 /login
X
big keycloak quay.io/keycloak/keycloak:26.0 '"access_token"' <<'X'
up -p 127.0.0.1::8080 -e KC_BOOTSTRAP_ADMIN_USERNAME=me -e KC_BOOTSTRAP_ADMIN_PASSWORD=x $I start-dev; W=240 try web 8080 /realms/master >/dev/null; web 8080 /realms/master/protocol/openid-connect/token -d 'client_id=admin-cli&grant_type=password&username=me&password=x'
X
big chrome selenium/standalone-chrome:131.0 'hello 42' <<'X'
up --shm-size 1g $I; try in_ sh -c 'echo "<h1>hello 42</h1>" >/tmp/a.html; google-chrome --headless=new --disable-gpu --dump-dom file:///tmp/a.html 2>/dev/null | grep "hello 42"'
X

wait; echo; echo "$(grep -c '^ok	' "$RESULTS") ok, $(grep -vc '^ok	' "$RESULTS") not. All results are in $RESULTS"
[ ! -e "$all/failed" ]
