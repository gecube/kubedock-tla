#!/usr/bin/env bash
# Scenarios against kubedock in the cluster (repro/incluster.sh up ...).
set -uo pipefail
source "$(dirname "$0")/env.sh"

# PostgreSQL behind --reverse-proxy: clients that close their socket without
# a Terminate message (joyrex2001/kubedock#327).  Needs the client pod.
sc_pg_clients() {
  id=$(d POST "/containers/create?name=pg" '{"Image":"postgres:16-alpine","Env":["POSTGRES_HOST_AUTH_METHOD=trust"],"ExposedPorts":{"5432/tcp":{}},"HostConfig":{"PortBindings":{"5432/tcp":[{"HostPort":"15432"}]}}}' | sed -n 's/.*"Id":"\([0-9a-f]*\)".*/\1/p')
  echo "start: $(d POST "/containers/$id/start")"
  pod="kubedock-pg-${id:0:12}"
  for _ in $(seq 60); do k exec "$pod" -c main -- pg_isready -q -U postgres 2>/dev/null && break; sleep 1; done
  kip=$(k get pod kubedock -o jsonpath='{.status.podIP}')
  count() { k exec "$pod" -c main -- psql -U postgres -tAc "select count(*) from pg_stat_activity where backend_type = 'client backend' and pid <> pg_backend_pid()"; }
  echo "client backends before: $(count)"
  for mode in terminate close; do
    k exec -i client -- python - "$kip" 15432 "$mode" 5 < "$REPRO/pgclient.py"
    sleep 3
    echo "  client backends left after '$mode': $(count)"
  done
  echo "remove: $(d DELETE "/containers/$id?force=1")"
}

# What the role allows: logs, exec, attach with stdin (docker run -i), with
# the docker CLI.
sc_rbac() {
  export DOCKER_HOST=${API/http/tcp}
  echo "run -d: $(docker run -d --name hello alpine:3.20 sh -c 'echo hello-from-logs; while true; do echo tick; sleep 1; done' 2>&1 | cut -c1-12)"
  sleep 2
  echo "logs: $(docker logs hello 2>&1 | head -2 | tr '\n' ' ')"
  echo "exec: $(docker exec hello echo exec-ok 2>&1 | head -2 | tr '\n' ' ')"
  # the docker CLI ignores SIGALRM; stop it from here after 60 s
  (echo hi | docker run -i --rm --name stdin alpine:3.20 sh -c 'read x; echo got-$x' >"$OUTDIR/stdin.out" 2>&1) &
  p=$!; for _ in $(seq 60); do kill -0 "$p" 2>/dev/null || break; sleep 1; done
  if kill -0 "$p" 2>/dev/null; then
    pkill -f 'docker run -i --rm --name stdin'; echo "run -i (attach with stdin): no answer in 60 s"
  else
    echo "run -i (attach with stdin): $(head -3 "$OUTDIR/stdin.out" | tr '\n' ' ')"
  fi
  (docker attach --no-stdin hello >"$OUTDIR/attach.out" 2>&1) & p=$!
  sleep 8; pkill -f 'docker attach --no-stdin hello'; wait "$p" 2>/dev/null
  echo "attach --no-stdin to the running container, 8 s: $(grep -c . "$OUTDIR/attach.out") lines"
  echo "kubedock log, forbidden: $(k logs kubedock 2>&1 | grep -o 'forbidden: User "[^"]*" cannot [a-z]* resource "[^"]*"' | sort -u | tr '\n' ' ')"
  docker rm -f hello stdin >/dev/null 2>&1
}

# --port-forward: a container port forwarded by kubedock, reached from
# inside the kubedock pod.
sc_portforward() {
  export DOCKER_HOST=${API/http/tcp}
  echo "run -d -p 18080:80: $(docker run -d --name web -p 18080:80 nginx:1.27-alpine 2>&1 | cut -c1-12)"
  sleep 5
  echo "wget in the kubedock pod: $(k exec kubedock -- wget -q -T 5 -O- http://127.0.0.1:18080/ 2>&1 | grep -o '<title>[^<]*' | head -1)$(k exec kubedock -- wget -q -T 5 -O /dev/null http://127.0.0.1:18080/ 2>&1 | head -1)"
  echo "kubedock log, forbidden: $(k logs kubedock 2>&1 | grep -o 'cannot [a-z]* resource "[^"]*"' | sort -u | tr '\n' ' ')"
  docker rm -f web >/dev/null 2>&1
}

# Restart of a running container; with a role without watch on pods, the
# watch for the pod delete fails.  The restart is cut off after 90 s.
sc_restart() {
  id=$(create rs alpine:3.20 '["sleep","3600"]')
  echo "start: $(d POST "/containers/$id/start")"
  t0=$(date +%s)
  echo "restart: $(curl -s -m 90 -w ' %{http_code}' -X POST "$API/containers/$id/restart?t=0") ($(( $(date +%s) - t0 )) s)"
  t0=$(date +%s)
  echo "stop of the same container: $(curl -s -m 30 -o /dev/null -w '%{http_code}' -X POST "$API/containers/$id/stop?t=0") ($(( $(date +%s) - t0 )) s)"
  echo "kubedock log: $(k logs kubedock 2>&1 | grep -o 'error while watching[^"]*' | head -1)"
  curl -s -m 30 -o /dev/null -X DELETE "$API/containers/$id?force=1"
}

for s in "$@"; do echo "=== $s"; "sc_${s//-/_}"; done
