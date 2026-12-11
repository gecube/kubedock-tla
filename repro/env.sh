# Sourced by the repro scripts.
REPRO=$(cd "$(dirname "$0")" && pwd)
OUTDIR=$REPRO/out
mkdir -p "$OUTDIR"
CLUSTER=${CLUSTER:-kubedock-tla}
NS=${NS:-kd}
export KUBECONFIG=$OUTDIR/kubeconfig
KUBEDOCK_SRC=${KUBEDOCK_SRC:-$HOME/src/kubedock}
BIN=${BIN:-$OUTDIR/kubedock-race}
API=${API:-http://127.0.0.1:2475}

k() { kubectl -n "$NS" "$@"; }

# docker API over curl: d METHOD PATH [JSON]  -> prints "CODE BODY"
d() {
  if [ -n "${3:-}" ]; then
    curl -s -o "$OUTDIR/body.$$" -w '%{http_code}' -X "$1" -H 'Content-Type: application/json' \
      --data "$3" "$API$2"
  else
    curl -s -o "$OUTDIR/body.$$" -w '%{http_code}' -X "$1" "$API$2"
  fi
  printf ' %s\n' "$(cat "$OUTDIR/body.$$" 2>/dev/null)"; rm -f "$OUTDIR/body.$$"
}

# create NAME IMAGE [CMD-JSON] [PORT]: prints the container id
create() {
  cmd=${3:-null}; port=${4:-}
  ports=null; [ -n "$port" ] && ports="{\"$port/tcp\":{}}"
  d POST "/containers/create?name=$1" \
    "{\"Image\":\"$2\",\"Cmd\":$cmd,\"ExposedPorts\":$ports}" |
    sed -n 's/.*"Id":"\([0-9a-f]*\)".*/\1/p'
}

state() {   # one line: Running/Status from inspect, or the HTTP code
  out=$(d GET "/containers/$1/json")
  case "$out" in
    200*) printf '%s\n' "$out" | python3 -c 'import json,sys
r=json.loads(sys.stdin.read().split(" ",1)[1]); s=r["State"]
print("inspect: Running=%s Status=%s ExitCode=%s" % (s["Running"], s["Status"], s["ExitCode"]))';;
    *) echo "inspect: $out";;
  esac
}

pods() { k get pods -l "kubedock.containerid=${1:0:12}" --no-headers 2>&1 | sed 's/^/  pod: /'; }
svcs() { k get svc -l "kubedock.containerid=${1:0:12}" --no-headers 2>&1 | sed 's/^/  svc: /'; }

start_kubedock() {   # start_kubedock NAME [flags...]: logs to out/NAME.log
  name=$1; shift
  stop_kubedock
  "$BIN" server --kubeconfig "$KUBECONFIG" -n "$NS" -v 2 "$@" >"$OUTDIR/$name.log" 2>&1 &
  echo $! >"$OUTDIR/kubedock.pid"
  for _ in $(seq 50); do curl -s "$API/_ping" >/dev/null && return 0; sleep 0.2; done
  echo "kubedock did not start"; tail "$OUTDIR/$name.log"; return 1
}

stop_kubedock() {
  [ -f "$OUTDIR/kubedock.pid" ] || return 0
  pid=$(cat "$OUTDIR/kubedock.pid")
  kill "$pid" 2>/dev/null
  # kubedock cleans up on exit and keeps the port until then
  for _ in $(seq 60); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
  rm -f "$OUTDIR/kubedock.pid"
}
