#!/usr/bin/env bash
# Half-close through kubectl port-forward, against pod hcserver (8080: the
# client half-closes and reads the reply; 8081: the server sends and closes).
#   measure.sh LABEL
set -u
S=$(cd "$(dirname "$0")" && pwd)
export KUBECONFIG=$S/kubeconfig
echo "# $1: containerd $(docker exec pf-halfclose-control-plane containerd --version | awk '{print $3}'), kubectl $(kubectl version --client -o json | python3 -c 'import json,sys;print(json.load(sys.stdin)["clientVersion"]["gitVersion"])'), $(date '+%F %T')"
SIP=$(kubectl get pod hcserver -o jsonpath='{.status.podIP}')
echo "## pod to pod (hcclient -> $SIP)"
for r in instant delay3 stream5; do kubectl exec hcclient -- python3 /s/hcclient.py "$SIP" 8080 $r; done
kubectl exec hcclient -- python3 /s/hcfirst.py "$SIP" 8081
for ws in false true; do
  echo "## kubectl port-forward, KUBECTL_PORT_FORWARD_WEBSOCKETS=$ws"
  KUBECTL_PORT_FORWARD_WEBSOCKETS=$ws kubectl port-forward pod/hcserver 38080:8080 38081:8081 >"$S/pf-$ws.log" 2>&1 &
  pf=$!
  for _ in $(seq 50); do nc -z 127.0.0.1 38080 2>/dev/null && break; sleep 0.2; done
  for r in instant delay3 stream5; do python3 "$S/hcclient.py" 127.0.0.1 38080 $r; done
  python3 "$S/hcfirst.py" 127.0.0.1 38081
  kill $pf; wait $pf 2>/dev/null
done
echo "## server log"
kubectl logs hcserver --since=2m | grep -v '^$' | tail -14
