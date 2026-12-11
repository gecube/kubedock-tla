#!/usr/bin/env bash
# kubedock running in the cluster (as in sidecar or in-cluster setups), with
# a service account bound to the role from the README, or a variant of it.
# The docker API is reached through kubectl port-forward on $API; give it
# another port than a local kubedock, e.g. API=http://127.0.0.1:2485.
#
#   repro/incluster.sh up TAG ROLE [kubedock flags...]   TAG: image kubedock-test:TAG
#   repro/incluster.sh down
#
# ROLE: readme         the README role as it is
#       readme-nowatch the README role without watch on pods
#       full           the README role with pods/attach and pods/portforward
#       docs           the README role of the docs fix: pods/log get only, with
#                      pods/attach and pods/portforward
set -euo pipefail
source "$(dirname "$0")/env.sh"

role() {
  local watch='"watch", ' extra=''
  [ "$1" = readme-nowatch ] && watch=''
  local logverbs='"list", "get"'
  [ "$1" = full ] && extra='
  - apiGroups: [""]
    resources: ["pods/attach", "pods/portforward"]
    verbs: ["create"]'
  # docs: the role as the README has it after joyrex2001/kubedock#347, with
  # its optional pods/attach and pods/portforward rules
  [ "$1" = docs ] && { logverbs='"get"'; extra='
  - apiGroups: [""]
    resources: ["pods/attach"]
    verbs: ["create"]
  - apiGroups: [""]
    resources: ["pods/portforward"]
    verbs: ["create"]'; }
  cat <<EOF
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: kubedock
  namespace: $NS
rules:
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["create", "get", "list", "delete", ${watch}]
  - apiGroups: [""]
    resources: ["pods/log"]
    verbs: [${logverbs}]
  - apiGroups: [""]
    resources: ["pods/exec"]
    verbs: ["create"]
  - apiGroups: [""]
    resources: ["services"]
    verbs: ["create", "get", "list", "delete"]
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["create", "get", "list", "delete"]$extra
EOF
}

up() {
  local tag=$1 r=$2; shift 2
  down
  k create serviceaccount kubedock >/dev/null
  role "$r" | sed 's/, \]/]/' | kubectl apply -f - >/dev/null
  k create rolebinding kubedock --role=kubedock --serviceaccount="$NS:kubedock" >/dev/null
  local args='"server", "-n", "'"$NS"'", "-v", "2"'
  for a in "$@"; do args="$args, \"$a\""; done
  kubectl apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: kubedock
  namespace: $NS
  labels: {app: kubedock-under-test}
spec:
  serviceAccountName: kubedock
  containers:
    - name: kubedock
      image: kubedock-test:$tag
      imagePullPolicy: Never
      args: [$args]
EOF
  k wait --for=condition=Ready pod/kubedock --timeout=60s >/dev/null
  # local port from $API (use another one than a local kubedock, e.g.
  # API=http://127.0.0.1:2485)
  kubectl -n "$NS" port-forward pod/kubedock "${API##*:}:2475" >"$OUTDIR/port-forward.log" 2>&1 &
  echo $! >"$OUTDIR/port-forward.pid"
  # kubedock listens a moment after the pod is ready; restart the
  # port-forward until it answers
  for _ in $(seq 10); do
    for _ in $(seq 10); do curl -s "$API/_ping" >/dev/null && break 2; sleep 0.5; done
    kill "$(cat "$OUTDIR/port-forward.pid")" 2>/dev/null; sleep 1
    kubectl -n "$NS" port-forward pod/kubedock "${API##*:}:2475" >"$OUTDIR/port-forward.log" 2>&1 &
    echo $! >"$OUTDIR/port-forward.pid"
  done
  curl -sf "$API/_ping" >/dev/null || { echo "no docker API on $API"; tail -3 "$OUTDIR/port-forward.log"; exit 1; }
  echo "kubedock-test:$tag in the cluster, role $r, flags: $*, pod IP $(k get pod kubedock -o jsonpath='{.status.podIP}')"
}

down() {
  if [ -f "$OUTDIR/port-forward.pid" ]; then
    pf=$(cat "$OUTDIR/port-forward.pid")
    kill "$pf" 2>/dev/null || true
    for _ in $(seq 20); do kill -0 "$pf" 2>/dev/null || break; sleep 0.5; done
    rm -f "$OUTDIR/port-forward.pid"
  fi
  k logs kubedock >"$OUTDIR/incluster-kubedock.log" 2>&1 || true
  k delete pod kubedock --ignore-not-found --wait=true >/dev/null 2>&1 || true
  k delete rolebinding kubedock --ignore-not-found >/dev/null
  k delete role kubedock --ignore-not-found >/dev/null
  k delete serviceaccount kubedock --ignore-not-found >/dev/null
  k delete pods,svc,configmaps -l kubedock=true --ignore-not-found --wait=false >/dev/null 2>&1 || true
}

"$@"
