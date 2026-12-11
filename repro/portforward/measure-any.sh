#!/usr/bin/env bash
# measure.sh for any cluster: KUBECONFIG set by the caller, pods hcserver and
# hcclient from image hc-test:3 created here.
#   measure-any.sh LABEL
set -u
S=$(cd "$(dirname "$0")" && pwd)
kubectl delete pod hcserver hcclient --ignore-not-found --wait=true >/dev/null 2>&1
kubectl run hcserver --image=${HCIMG:-localhost/hc-test:3} --image-pull-policy=Never --restart=Never -- python3 -u /s/hcserver.py 8080 >/dev/null
kubectl run hcclient --image=${HCIMG:-localhost/hc-test:3} --image-pull-policy=Never --restart=Never -- sleep infinity >/dev/null
kubectl wait --for=condition=Ready pod/hcserver pod/hcclient --timeout=120s >/dev/null
echo "# $1: $(kubectl get node -o jsonpath='{.items[0].status.nodeInfo.containerRuntimeVersion} {.items[0].status.nodeInfo.kubeletVersion}'), kubectl $(kubectl version --client -o json | python3 -c 'import json,sys;print(json.load(sys.stdin)["clientVersion"]["gitVersion"])'), $(date '+%F %T')"
SIP=$(kubectl get pod hcserver -o jsonpath='{.status.podIP}')
echo "## pod to pod (hcclient -> $SIP)"
for r in instant delay3 stream5; do kubectl exec hcclient -- python3 /s/hcclient.py "$SIP" 8080 $r; done
kubectl exec hcclient -- python3 /s/hcfirst.py "$SIP" 8081
for ws in false true; do
  echo "## kubectl port-forward, KUBECTL_PORT_FORWARD_WEBSOCKETS=$ws"
  KUBECTL_PORT_FORWARD_WEBSOCKETS=$ws kubectl port-forward pod/hcserver 38080:8080 38081:8081 >"$S/pf-any-$ws.log" 2>&1 &
  pf=$!
  for _ in $(seq 50); do nc -z 127.0.0.1 38080 2>/dev/null && break; sleep 0.2; done
  for r in instant delay3 stream5; do python3 "$S/hcclient.py" 127.0.0.1 38080 $r; done
  python3 "$S/hcfirst.py" 127.0.0.1 38081
  kill $pf; wait $pf 2>/dev/null
done
echo "## server log"
kubectl logs hcserver --since=2m | grep -v '^$' | tail -14
