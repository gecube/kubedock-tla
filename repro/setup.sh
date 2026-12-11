#!/bin/bash
# kind cluster, namespace, images, and kubedock built with -race.
#   repro/setup.sh        create
#   repro/setup.sh down   delete the cluster
set -euo pipefail
. "$(dirname "$0")/env.sh"
if [ "${1:-}" = down ]; then
  stop_kubedock; kind delete cluster --name "$CLUSTER"; exit 0
fi
# a kubeconfig of its own: kind would otherwise switch ~/.kube/config
kind get clusters | grep -qx "$CLUSTER" ||
  kind create cluster --name "$CLUSTER" --kubeconfig "$KUBECONFIG" --wait 120s
kind get kubeconfig --name "$CLUSTER" >"$KUBECONFIG"
kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"
for i in nginx:1.27-alpine alpine:3.20 joyrex2001/kubedock:latest; do
  docker exec "$CLUSTER-control-plane" crictl pull "docker.io/library/${i#*/}" >/dev/null 2>&1 ||
    docker exec "$CLUSTER-control-plane" crictl pull "docker.io/$i" >/dev/null
done
(cd "$KUBEDOCK_SRC" && git log --oneline -1 && go build -race -o "$BIN" .)
echo "ready: $BIN, namespace $NS"
