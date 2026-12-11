#!/usr/bin/env bash
# Put a containerd binary into the kind node and restart containerd.
#   swap.sh FILE|stock
set -eu
N=pf-halfclose-control-plane
docker exec $N sh -c '[ -f /usr/local/bin/containerd.stock ] || cp /usr/local/bin/containerd /usr/local/bin/containerd.stock'
if [ "$1" = stock ]; then
  docker exec $N sh -c "cp /usr/local/bin/containerd.stock /usr/local/bin/containerd.new && mv /usr/local/bin/containerd.new /usr/local/bin/containerd"
else
  docker cp "$1" $N:/usr/local/bin/containerd.new
  docker exec $N mv /usr/local/bin/containerd.new /usr/local/bin/containerd
fi
docker exec $N systemctl restart containerd
for _ in $(seq 30); do docker exec $N crictl info >/dev/null 2>&1 && break; sleep 1; done
docker exec $N containerd --version
