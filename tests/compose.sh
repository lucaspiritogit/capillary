# Checks with the real Docker Compose. Both e2e.sh and mac.sh read this file, and have set up:
# check, `dk` (docker), `dc` (docker compose, with a longer time limit), IMG, and WEB, a free port with another one after it.
# Then they call compose_stack and compose_options, which can run at the same time, and remove the folder $s.
s=$(mktemp -d "$HOME/.capcompose.XXXXXX") || exit 1; cp tests/compose/* "$s"
export WEB IMG DOCKER_BUILDKIT=0
p() { dc -f "$s/compose.yaml" -p "$@" 2>/dev/null </dev/null; }; q() { p cape2e "$@"; }
page() { curl -s --noproxy '*' --retry 20 --retry-all-errors --retry-delay 1 -m 60 "http://127.0.0.1:${1:-$WEB}/"; }
ids() { q ps -q "$@" | sort | xargs; }

compose_stack() { # Postgres, Redis and a web app
q down -v >/dev/null
q up -d --wait >"$s/out" 2>&1; check "compose: stack is healthy" "0 3" "$? $(q ps --format '{{.Health}}' | grep -c '^healthy')"
check "compose: stack works"     "hello 1 1" "$(page)"
was=$(ids); q up -d --build >/dev/null
check "compose: nothing changed" "$was hello 2 2" "$(ids) $(page)"
q exec -T web sh -c 'kill 1'
check "compose: restart policy"  "1 hello 3 3" "$(for _ in $(seq 50); do n=$(dk inspect -f '{{.RestartCount}}' cape2e-web-1); [ "$n" == 1 ] && break; sleep .1; done; echo "$n $(page)")"
db=$(ids db cache); GREETING=hey q up -d --wait >/dev/null
check "compose: one is replaced" "$db hey 4 4" "$(ids db cache) $(page)"
q down; check "compose: down"    "0 0 2"     "$? $(dk ps -aq -f name=cape2e | wc -l | xargs) $(dk volume ls -q -f name=cape2e | wc -l | xargs)"
q up -d --wait >/dev/null; check "compose: data survives" "hello 5 5" "$(page)"
WEB=$((WEB + 1)) p cape2e-two up -d --wait >/dev/null
check "compose: two projects"    "hello 1 1 hello 6 6" "$(page $((WEB + 1))) $(page)"
WEB=$((WEB + 1)) p cape2e-two down -v --rmi local; q down -v --rmi local
check "compose: nothing is left" "0 0 0 0"   "$(echo $(dk ps -aq -f name=cape2e | wc -l; dk volume ls -q -f name=cape2e | wc -l; dk network ls -q -f name=cape2e | wc -l; dk images | grep -c cape2e))"
}

compose_options() { # Options, one by one
o() { dc -f "$s/options.yaml" -p capopt "$@" 2>/dev/null </dev/null; }
o up -d --wait --scale many=2 >/dev/null
check "compose: conditions and scale" "beat job main many many" "$(o ps -a --format '{{.Service}}' | sort | xargs)"
in_() { o exec -T main sh -c "$1" | xargs; }
check "compose: files"           "FROM_FILE=yes in the file not-really-secret yes" "$(in_ 'cat /etc/conf /etc/inline; echo; cat /run/secrets/renamed; echo $FROM_FILE')"
check "compose: memory folders"  "/dev/shm 10240 /mem 2048 /memory 3072 /run 1024" "$(in_ "df -k /dev/shm /mem /memory /run | awk 'NR > 1 {print \$6, \$2}'")"
check "compose: limits"          "1000 2000 777" "$(in_ 'ulimit -n; ulimit -Hn; cat /proc/sys/net/core/somaxconn')"
check "compose: rights"          "0000000000000001 10.1.2.3" "$(in_ "awk '/CapEff/ {print \$2}' /proc/self/status; getent hosts far | cut -d' ' -f1")"
check "compose: init and hook"   "2 /hooked" "$(in_ 'pgrep -x sleep; ls /hooked')"
check "compose: run"             "ran 7"     "$(echo $(o run --rm -T many sh -c 'echo ran; exit 7'; echo $?))"
check "compose: logs"            "job done"  "$(o logs --no-log-prefix job)"
check "compose: log limits"      "json-file map[max-file:3 max-size:10m]" "$(dk inspect -f '{{.HostConfig.LogConfig.Type}} {{.HostConfig.LogConfig.Config}}' "$(o ps -q main)")"
check "compose: attached"        "0 job-1 | job done" "$(o up --exit-code-from job job >"$s/out"; echo $?) $(grep -a 'job done' "$s/out" | xargs)"
check "compose: profile"         "0 1"       "$(o ps -q extra | wc -l | xargs) $(o --profile more up -d extra; o ps -q extra | wc -l | xargs)"
printf 'services: {a: {image: "%s", logging: {options: {tag: x}}}}' "$IMG" >"$s/bad.yaml"
check "compose: refusal names the option" "1" "$(dc -f "$s/bad.yaml" -p capopt-bad up -d 2>&1 </dev/null | grep -q 'logging option tag'; echo $((1 - $?)))"
printf 'services: {a: {image: "%s", volumes: [{type: bind, source: ./none, target: /x, bind: {create_host_path: false}}]}}' "$IMG" >"$s/bad.yaml"
check "compose: missing folder is refused" "path does not exist 1" "$(dc -f "$s/bad.yaml" -p capopt-bad up -d 2>&1 </dev/null | grep -o 'path does not exist' | head -1) $([ -e "$s/none" ]; echo $?)"
dc -f "$s/bad.yaml" -p capopt-bad down >/dev/null 2>&1; o --profile more down -v
check "compose: options are gone" "0 0"      "$(echo $(dk ps -aq -f name=capopt | wc -l; dk volume ls -q -f name=capopt | wc -l))"
}
