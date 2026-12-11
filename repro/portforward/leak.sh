#!/usr/bin/env bash
# What is left of a forwarded connection once the client is gone, with a pod
# server that ignores the client's EOF (pod hcleak: 8082 hold, 8083 flood).
#   leak.sh LABEL
set -u
S=$(cd "$(dirname "$0")" && pwd)
export KUBECONFIG=$S/kubeconfig
N=pf-halfclose-control-plane
PID=$(docker exec $N sh -c "crictl inspect -o go-template --template '{{.info.pid}}' \$(crictl ps -q --name hcleak)")
# the forwarding side of each connection (containerd's socket in the pod
# netns), by TCP state; the server's side is held open by hcleak
conns() { docker exec $N nsenter -t "$PID" -n ss -tanp "( dport = :8082 or dport = :8083 )" | tail -n +2 | awk '{split($5,a,":"); o=($6 ~ /containerd/) ? "held by containerd" : "orphaned"; print a[2]" "$1" "o}' | sort | uniq -c | awk '{c=$1; $1=""; printf "%s x%s, ", substr($0,2), c}' | sed 's/, $//'; echo; }
gor() { docker exec $N sh -c 'ctr pprof goroutines 2>/dev/null | grep -c "^goroutine "'; }
echo "# $1: containerd $(docker exec $N containerd --version | awk '{print $3}'), $(date '+%F %T')"
echo "forwarder sockets in the pod netns: before: $(conns), containerd goroutines: $(gor)"
for ws in false true; do
  KUBECTL_PORT_FORWARD_WEBSOCKETS=$ws kubectl port-forward pod/hcleak 38082:8082 38083:8083 >"$S/pf-leak-$ws.log" 2>&1 &
  pf=$!
  for _ in $(seq 50); do kubectl logs hcleak >/dev/null 2>&1; nc -z 127.0.0.1 38082 2>/dev/null && break; sleep 0.2; done
  sleep 1
  echo "## websockets=$ws "
  python3 "$S/hcabort.py" 127.0.0.1 38082 hello 0 | sed 's/^/hold:  /'
  python3 "$S/hcabort.py" 127.0.0.1 38083 - 3 | sed 's/^/flood: /'
  sleep 5
  echo "5 s after both clients closed: forwarder sockets in the pod netns: $(conns), containerd goroutines $(gor)"
  kill $pf; wait $pf 2>/dev/null
  sleep 5
  echo "5 s after kubectl port-forward exited: forwarder sockets in the pod netns: $(conns), containerd goroutines $(gor)"
done
echo "## hcleak log (last lines)"
kubectl logs hcleak --since=90s | tail -8
