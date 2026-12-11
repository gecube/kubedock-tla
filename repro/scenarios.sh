#!/bin/bash
# repro/scenarios.sh NAME...   (after repro/setup.sh)
# Each scenario starts its own kubedock (built with -race) and prints what
# the docker API and Kubernetes report.  Logs: repro/out/NAME.log.
set -uo pipefail
. "$(dirname "$0")/env.sh"

cleanup_ns() { k delete pods,svc,cm -l kubedock=true --wait=false >/dev/null 2>&1; }

# Stop a running container, then start it again right away (testcontainers-go
# Container.Stop, then Container.Start).  IMAGE/CMD pick how fast the old Pod
# goes away: nginx exits on SIGTERM, "sleep" as PID 1 ignores it (30 s grace).
# OP=kill uses kill instead of stop.
sc_stop_start() {
  img=${IMAGE:-nginx:1.27-alpine}; cmd=${CMD:-null}
  start_kubedock "${LOG:-stop-start}" "$@" || return 1
  id=$(create stopstart "$img" "$cmd" 80); echo "created ${id:0:12} ($img $cmd)"
  echo "start: $(d POST /containers/$id/start)"; state "$id"; pods "$id"
  op=${OP:-stop}
  echo "$op:  $(d POST /containers/$id/$op)"
  echo "start: $(d POST /containers/$id/start)"; state "$id"; pods "$id"
  for t in 5 15 35; do
    sleep $(( t - ${prev:-0} )); prev=$t
    echo "after ${t}s:"; state "$id"; pods "$id"
  done
  echo "exec:  $(d POST /containers/$id/exec '{"Cmd":["true"],"AttachStdout":true}')"
  echo "remove: $(d DELETE "/containers/$id?force=1")"
  stop_kubedock; cleanup_ns
}

# Remove a container while its start is still running.  With --reverse-proxy
# StartContainer waits up to 5 s for the container port before it saves the
# container (tcpproxy.go waitUntilRemoteAcceptsConnection); nothing listens on
# port 8080 here, so the remove lands inside that window.
sc_start_remove() {
  start_kubedock "${LOG:-start-remove}" --reverse-proxy "$@" || return 1
  id=$(create startremove alpine:3.20 '["sleep","3600"]' 8080); echo "created ${id:0:12}"
  ( echo "start (async): $(d POST /containers/$id/start)" ) & spid=$!
  for _ in $(seq 100); do
    k get pod -l "kubedock.containerid=${id:0:12}" -o jsonpath='{.items[0].status.phase}' 2>/dev/null | grep -q Running && break
    sleep 0.2
  done
  sleep 1
  echo "remove: $(d DELETE "/containers/$id?force=1")"
  state "$id"
  wait $spid
  echo "after the start returned:"; state "$id"; pods "$id"; svcs "$id"
  echo "list: $(d GET '/containers/json?all=1' | cut -c1-160)"
  port=$(grep -o 'reverse proxy for [0-9]*' "$OUTDIR/${LOG:-start-remove}.log" | head -1 | awk '{print $4}')
  echo "reverse proxy port $port: $(lsof -nP -iTCP:$port -sTCP:LISTEN 2>/dev/null | tail -n +2 | awk '{print $1, $9}')"
  stop_kubedock; cleanup_ns
}

# Start, then stop, a container with several ports, with --reverse-proxy.
# reverseProxy appends each proxy's stop channel from its own goroutine
# (deploy.go:270); an append lost to the race leaves a proxy that the stop
# never reaches, and its port stays bound.  N containers, P ports each.
sc_multi_port() {
  n=${N:-10}; np=${P:-6}
  start_kubedock "${LOG:-multi-port}" --reverse-proxy "$@" || return 1
  ports=$(python3 -c "import json; print(json.dumps({f'{8000+i}/tcp':{} for i in range($np)}))")
  leaked=0
  for i in $(seq "$n"); do
    out=$(d POST "/containers/create?name=mp$i" "{\"Image\":\"alpine:3.20\",\"Cmd\":[\"sleep\",\"3600\"],\"ExposedPorts\":$ports}")
    id=$(printf '%s' "$out" | sed -n 's/.*"Id":"\([0-9a-f]*\)".*/\1/p')
    d POST "/containers/$id/start" >/dev/null
    hp=$(d GET "/containers/$id/json" | python3 -c 'import json,sys
r=json.loads(sys.stdin.read().split(" ",1)[1])
print(" ".join(p["HostPort"] for v in r["NetworkSettings"]["Ports"].values() for p in v))')
    d POST "/containers/$id/stop" >/dev/null
    d DELETE "/containers/$id" >/dev/null
    sleep 7   # the proxies stop after their 5 s initial wait
    still=""
    for p in $hp; do lsof -nP -iTCP:"$p" -sTCP:LISTEN >/dev/null 2>&1 && still="$still $p"; done
    stopped=$(grep -c "stopped reverse-proxy" "$OUTDIR/${LOG:-multi-port}.log")
    echo "container $i (${id:0:12}): ports [$hp] still listening after stop+remove: [${still# }]"
    [ -n "$still" ] && leaked=$((leaked+1))
  done
  echo "containers with a proxy left listening: $leaked of $n"
  echo "DATA RACE reports: $(grep -c 'WARNING: DATA RACE' "$OUTDIR/${LOG:-multi-port}.log")"
  stop_kubedock; cleanup_ns
}

# Stop and remove a running container at the same time (both requests run
# SignalDetach/SignalStop on the same slices).  N rounds, with --reverse-proxy
# so that StopChannels is not empty.
sc_stop_remove() {
  n=${N:-30}; log=${LOG:-stop-remove}
  start_kubedock "$log" --reverse-proxy "$@" || return 1
  codes=""
  for i in $(seq "$n"); do
    id=$(create sr$i nginx:1.27-alpine null 80)
    d POST "/containers/$id/start" >/dev/null
    d POST "/containers/$id/stop" > "$OUTDIR/sr.stop" & a=$!
    d DELETE "/containers/$id" > "$OUTDIR/sr.del" & b=$!
    wait $a $b
    codes="$codes $(cut -c1-3 "$OUTDIR/sr.stop")/$(cut -c1-3 "$OUTDIR/sr.del")"
  done
  echo "stop/remove HTTP codes per round:$codes"
  echo "rounds where the container is listed again: $(d GET '/containers/json?all=1' | grep -o '"Id":"' | wc -l | tr -d ' ')"
  echo "panics recovered by gin: $(grep -c 'panic recovered' "$OUTDIR/$log.log")"
  grep -h -A1 'panic recovered' "$OUTDIR/$log.log" | grep -o 'send on closed channel\|close of closed channel' | sort | uniq -c
  echo "DATA RACE reports: $(grep -c 'WARNING: DATA RACE' "$OUTDIR/$log.log")"
  stop_kubedock; cleanup_ns
}

# Copy two files into a created container at the same time, then start it
# (testcontainers-dotnet copies its resource mappings concurrently, #140).
# PRE=1 runs kubedock with --pre-archive (PutArchive appends to
# tainr.PreArchives); otherwise each PutArchive starts the container itself.
sc_put_archive() {
  n=${N:-20}; log=${LOG:-put-archive}
  flags=(); [ "${PRE:-}" = 1 ] && flags=(--pre-archive)
  start_kubedock "$log" ${flags[@]+"${flags[@]}"} "$@" || return 1
  python3 -c '
import io, tarfile, sys
for name in ("a.txt", "b.txt"):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tf:
        data = (name + "\n").encode()
        ti = tarfile.TarInfo(name); ti.size = len(data); tf.addfile(ti, io.BytesIO(data))
    open(sys.argv[1] + "/" + name + ".tar", "wb").write(buf.getvalue())' "$OUTDIR"
  lost=0
  for i in $(seq "$n"); do
    id=$(create pa$i alpine:3.20 '["sleep","3600"]')
    for f in a b; do
      curl -s -o /dev/null -w '%{http_code}\n' -X PUT -H 'Content-Type: application/x-tar' \
        --data-binary @"$OUTDIR/$f.txt.tar" "$API/containers/$id/archive?path=/tmp" > "$OUTDIR/pa.$f" &
    done
    wait $(jobs -p | grep -v "$(cat "$OUTDIR/kubedock.pid")") 2>/dev/null
    st=$(d POST "/containers/$id/start" | cut -c1-3)
    files=$(k exec "kubedock-pa$i-${id:0:12}" -- sh -c 'ls /tmp' 2>/dev/null | tr '\n' ' ')
    echo "round $i: put $(cat "$OUTDIR/pa.a")/$(cat "$OUTDIR/pa.b"), start $st, /tmp: [${files% }]"
    case "$files" in *a.txt*b.txt*) ;; *) lost=$((lost+1));; esac
    d DELETE "/containers/$id" >/dev/null
  done
  echo "rounds with a file missing: $lost of $n"
  echo "DATA RACE reports: $(grep -c 'WARNING: DATA RACE' "$OUTDIR/$log.log"), fatal: $(grep -c '^fatal error' "$OUTDIR/$log.log")"
  stop_kubedock; cleanup_ns
}

# --lock: kubedock A holds the lease; A loses its connection to the API
# server for longer than the renew deadline (15 s); B, also with --lock,
# takes the lease.  Does A stop serving the docker API?
sc_lock_lease() {
  log=${LOG:-lock}
  server=$(kubectl config view --raw -o jsonpath='{.clusters[0].cluster.server}')
  hostport=${server#https://}; host=${hostport%:*}; port=${hostport##*:}
  python3 "$REPRO/tcpfreeze.py" 16443 "$host" "$port" & fpid=$!
  sed "s#$server#https://127.0.0.1:16443#" "$KUBECONFIG" > "$OUTDIR/kubeconfig-a"
  "$BIN" server --kubeconfig "$OUTDIR/kubeconfig-a" -n "$NS" -v 3 --lock --listen-addr :2475 >"$OUTDIR/$log-a.log" 2>&1 & apid=$!
  for _ in $(seq 60); do   # B starts once A holds the lease
    aid=$(grep -o 'kubedock.id=[0-9a-f]*' "$OUTDIR/$log-a.log" | head -1 | cut -d= -f2)
    [ -n "$aid" ] && [ "$(k get lease kubedock-lock -o jsonpath='{.spec.holderIdentity}' 2>/dev/null)" = "$aid" ] && break
    sleep 1
  done
  "$BIN" server --kubeconfig "$KUBECONFIG" -n "$NS" -v 3 --lock --listen-addr :2476 >"$OUTDIR/$log-b.log" 2>&1 & bpid=$!
  sleep 5
  echo "lease holder: $(k get lease kubedock-lock -o jsonpath='{.spec.holderIdentity}')"
  echo "A ping: $(API=http://127.0.0.1:2475 d GET /_ping)   B ping: $(API=http://127.0.0.1:2476 d GET /_ping)"
  echo "freeze A's connection to the API server"; kill -USR1 $fpid
  for _ in $(seq 120); do
    grep -q "lost lock\|failed to renew\|leaderelection lost" "$OUTDIR/$log-a.log" && break; sleep 1
  done
  echo "A log: $(grep -o 'lost lock.*\|failed to renew.*\|leaderelection lost.*' "$OUTDIR/$log-a.log" | head -2 | tr '\n' ' ')"
  for _ in $(seq 120); do
    h=$(k get lease kubedock-lock -o jsonpath='{.spec.holderIdentity}')
    [ "$h" != "$(grep -o 'kubedock.id=[0-9a-f]*' "$OUTDIR/$log-a.log" | head -1 | cut -d= -f2)" ] && break; sleep 1
  done
  echo "lease holder now: $h (B: $(grep -o 'kubedock.id=[0-9a-f]*' "$OUTDIR/$log-b.log" | head -1))"
  echo "thaw A's connection"; kill -USR2 $fpid; sleep 2
  echo "A ping: $(API=http://127.0.0.1:2475 d GET /_ping)   B ping: $(API=http://127.0.0.1:2476 d GET /_ping)"
  id=$(API=http://127.0.0.1:2475 create afterloss nginx:1.27-alpine null 80)
  echo "A create: ${id:0:12}, start: $(API=http://127.0.0.1:2475 d POST /containers/$id/start)"
  pods "$id"
  echo "A process alive: $(kill -0 $apid 2>/dev/null && echo yes || echo no)"
  kill $apid $bpid $fpid 2>/dev/null; wait $apid $bpid $fpid 2>/dev/null
  cleanup_ns; k delete lease kubedock-lock --ignore-not-found >/dev/null
}

# N rounds of: start, stop (OP=kill: kill), start again, then 8 s later
# check whether the container still has a pod while kubedock reports it.
sc_stop_start_loop() {
  n=${N:-10}; op=${OP:-stop}; log=${LOG:-stop-start-loop}
  start_kubedock "$log" "$@" || return 1
  bad=0
  for i in $(seq "$n"); do
    id=$(create ssl$i nginx:1.27-alpine null 80)
    d POST /containers/$id/start >/dev/null
    d POST /containers/$id/$op >/dev/null
    s2=$(d POST /containers/$id/start | cut -c1-3)
    sleep 8
    st=$(state "$id"); np=$(k get pods -l "kubedock.containerid=${id:0:12}" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    echo "round $i: second start $s2, $st, pods: $np"
    [ "$np" = 0 ] && bad=$((bad+1))
    d DELETE "/containers/$id?force=1" >/dev/null
  done
  echo "rounds where the started container has no pod: $bad of $n"
  stop_kubedock; cleanup_ns
}

# N rounds of start-remove; counts the rounds where the removed container
# is listed again.
sc_start_remove_loop() {
  n=${N:-5}; back=0
  for i in $(seq "$n"); do
    out=$(LOG=start-remove-loop-$i sc_start_remove "$@")
    printf '%s\n' "$out" | grep -q "after the start returned:" || { echo "round $i: incomplete"; continue; }
    if printf '%s\n' "$out" | sed -n '/after the start returned:/,$p' | grep -q "Running=True"; then back=$((back+1)); r=back; else r=gone; fi
    echo "round $i: remove $(printf '%s\n' "$out" | grep -o 'remove: [0-9]*'), removed container after the start: $r"
  done
  echo "rounds where the removed container is back: $back of $n"
}

# A pod with the name kubedock will use for a container already exists in
# the namespace, created by something else (no kubedock labels).
# MAIN=1: its container is called "main" (as kubedock's own is).
sc_foreign_pod() {
  log=${LOG:-foreign-pod}; cname=${MAIN:+main}; cname=${cname:-app}
  start_kubedock "$log" --timeout 20s "$@" || return 1
  id=$(create foreign alpine:3.20 '["sleep","3600"]'); pod="kubedock-foreign-${id:0:12}"
  k run "$pod" --image=nginx:1.27-alpine --labels=owner=someone-else --env=FOREIGN=yes \
    --overrides="{\"spec\":{\"containers\":[{\"name\":\"$cname\",\"image\":\"nginx:1.27-alpine\",\"env\":[{\"name\":\"FOREIGN\",\"value\":\"yes\"}]}]}}" >/dev/null
  k wait --for=condition=Ready "pod/$pod" --timeout=60s >/dev/null
  echo "foreign pod: $(k get pod "$pod" --no-headers -o custom-columns=NAME:.metadata.name,UID:.metadata.uid,LABELS:.metadata.labels,CONTAINER:.spec.containers[0].name)"
  t0=$(date +%s)
  echo "start: $(d POST /containers/$id/start) ($(( $(date +%s) - t0 )) s)"
  state "$id"
  echo "foreign pod after the start: $(k get pod "$pod" --no-headers -o custom-columns=UID:.metadata.uid,DEL:.metadata.deletionTimestamp 2>&1)"
  ex=$(d POST /containers/$id/exec '{"Cmd":["printenv","FOREIGN"],"AttachStdout":true,"Tty":true}')
  echo "exec create: $ex"
  eid=$(printf '%s' "$ex" | sed -n 's/.*"Id":"\([0-9a-f]*\)".*/\1/p')
  [ -n "$eid" ] && echo "exec printenv FOREIGN in the container: $(curl -s -X POST -H 'Content-Type: application/json' --data '{"Detach":false,"Tty":true}' "$API/exec/$eid/start" | tr -d '\r')"
  echo "remove: $(d DELETE "/containers/$id")"
  sleep 3
  echo "foreign pod after the remove: $(k get pod "$pod" --no-headers -o custom-columns=UID:.metadata.uid,DEL:.metadata.deletionTimestamp 2>&1)"
  echo "services selecting the container: $(k get svc -l kubedock.containerid=${id:0:12} --no-headers 2>&1)"
  k delete pod "$pod" --ignore-not-found --wait=false >/dev/null
  stop_kubedock; cleanup_ns
}

# Restart of a container that was stopped, so it has no pod, then of a
# running one.  --timeout 20s.
sc_restart_stopped() {
  log=${LOG:-restart-stopped}
  start_kubedock "$log" --timeout 20s "$@" || return 1
  id=$(create rs alpine:3.20 '["sleep","3600"]')
  echo "start: $(d POST "/containers/$id/start")"
  echo "stop: $(d POST "/containers/$id/stop?t=0")"
  k wait --for=delete pod -l "kubedock.containerid=${id:0:12}" --timeout=90s >/dev/null 2>&1
  echo "pods before the restart: $(k get pods -l "kubedock.containerid=${id:0:12}" --no-headers 2>&1)"
  t0=$(date +%s); echo "restart: $(d POST "/containers/$id/restart?t=0") ($(( $(date +%s) - t0 )) s)"
  state "$id"; pods "$id"
  t0=$(date +%s); echo "restart while running: $(d POST "/containers/$id/restart?t=0") ($(( $(date +%s) - t0 )) s)"
  state "$id"; pods "$id"
  d DELETE "/containers/$id?force=1" >/dev/null
  stop_kubedock; cleanup_ns
}

# docker compose up, attached, against kubedock (joyrex2001/kubedock#348):
# with --abort-on-container-exit, and with a project whose only container
# exits.  Each is cut off after 90 s.
sc_compose() {
  start_kubedock "${LOG:-compose}" "$@" || return 1
  export DOCKER_HOST=${API/http/tcp}
  run90() {   # run90 LABEL ARGS...: docker compose ARGS, cut off after 90 s
    local label=$1; shift
    local t0; t0=$(date +%s)
    docker compose "$@" >"$OUTDIR/compose.out" 2>&1 & local cp=$!
    for _ in $(seq 90); do kill -0 "$cp" 2>/dev/null || break; sleep 1; done
    if kill -0 "$cp" 2>/dev/null; then
      kill -9 "$cp"; echo "$label: still running after 90 s"
    else
      wait "$cp"; echo "$label: exit $? after $(( $(date +%s) - t0 )) s"
    fi
    grep -E 'exited with code' "$OUTDIR/compose.out" | sed 's/^.*\[K//; s/^/  /'
  }
  run90 "up --abort-on-container-exit --exit-code-from client" -p t348 -f "$REPRO/compose-348.yaml" up --abort-on-container-exit --exit-code-from client
  docker compose -p t348 -f "$REPRO/compose-348.yaml" down -t 0 >/dev/null 2>&1
  run90 "up (one container that exits)" -p c348 -f "$REPRO/compose-348-client.yaml" up
  docker compose -p c348 -f "$REPRO/compose-348-client.yaml" down -t 0 >/dev/null 2>&1
  unset DOCKER_HOST
  echo "DATA RACE reports: $(grep -c 'WARNING: DATA RACE' "$OUTDIR/${LOG:-compose}.log")"
  stop_kubedock; cleanup_ns
}

# docker run -i with stdin from a pipe: the client's stdin ends, the
# container's stdin should be closed (Docker sets StdinOnce for -i).  Each
# run is cut off after 60 s; prints the output, exit code and time, and the
# pods left behind.  Also a run whose stdin stays open for a while, and a
# run without -i.
sc_stdin() {
  start_kubedock "${LOG:-stdin}" "$@" || return 1
  export DOCKER_HOST=${API/http/tcp}
  local n=0
  run60() {   # run60 LABEL SHELL-COMMAND
    # in its own process group, so that a cut-off run leaves no docker
    # client behind; each run has its own output file
    local label=$1 t0 out; t0=$(date +%s); n=$((n + 1)); out=$OUTDIR/stdin.$n.out
    perl -e 'setpgrp(0, 0); exec @ARGV' sh -c "$2" >"$out" 2>&1 & local cp=$!
    for _ in $(seq 60); do kill -0 "$cp" 2>/dev/null || break; sleep 1; done
    if kill -0 "$cp" 2>/dev/null; then
      kill -9 -- "-$cp"; echo "$label: still running after 60 s"
    else
      wait "$cp"; echo "$label: exit $? after $(( $(date +%s) - t0 )) s"
    fi
    echo "  output: $(tr '\n' ' ' <"$out")"
    echo "  pods: $(k get pods -l kubedock=true --no-headers 2>/dev/null | awk '{print $3}' | sort | uniq -c | tr -s ' ' | tr '\n' ' ')"
    cleanup_ns; sleep 2
  }
  run60 "script on stdin" "echo 'echo first; sleep 2; echo done' | docker run -i --rm alpine:3.20 sh"
  run60 "echo | loop of 5 lines" "echo | docker run -i --rm alpine:3.20 sh -c 'for i in 1 2 3 4 5; do echo line\$i; sleep 1; done'"
  run60 "echo hi | cat" "echo hi | docker run -i --rm alpine:3.20 cat"
  run60 "stdin open for 3 s" "(echo 'echo a'; sleep 3; echo 'echo b') | docker run -i --rm alpine:3.20 sh"
  run60 "echo hi | print, then cat" "echo hi | docker run -i --rm alpine:3.20 sh -c 'echo before; cat'"
  run60 "tty (script)" "script -q /dev/null docker run -it --rm alpine:3.20 sh -c 'echo t1; sleep 1; echo t2' </dev/null | tr -d '\\r\\004'"
  run60 "no -i" "docker run --rm alpine:3.20 sh -c 'echo x; sleep 1; echo y'"
  run60 "create -i, start -ai" "id=\$(docker create -i alpine:3.20 sh) && echo 'echo s1; echo s2' | docker start -ai \$id; docker rm -f \$id >/dev/null"
  unset DOCKER_HOST
  echo "DATA RACE reports: $(grep -c 'WARNING: DATA RACE' "$OUTDIR/${LOG:-stdin}.log")"
  stop_kubedock; cleanup_ns
}

for s in "$@"; do echo "=== $s"; "sc_${s//-/_}"; done
