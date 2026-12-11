#!/usr/bin/env bash
# Kubernetes v1.37.0 e2e "Kubectl Port forwarding" against pf-halfclose.
#   e2e-pf.sh LABEL
S=$(cd "$(dirname "$0")" && pwd)
export KUBECONFIG=$S/kubeconfig
echo "# e2e v1.37.0 [sig-cli] Kubectl Port forwarding, $1: containerd $(docker exec pf-halfclose-control-plane containerd --version | awk '{print $3}'), kubectl $(kubectl version --client -o json | python3 -c 'import json,sys;print(json.load(sys.stdin)["clientVersion"]["gitVersion"])'), $(date '+%F %T')"
"$S/e2e.test" --kubeconfig="$KUBECONFIG" --provider=skeleton --ginkgo.focus='Kubectl Port forwarding' \
  --ginkgo.no-color --ginkgo.v --ginkgo.timeout=40m > "$S/e2e-$1.log" 2>&1
echo "exit $?"
grep -E '^\s*\[(sig-cli|FAIL)\]|^(•|Ran |FAIL|SUCCESS|PASS)|\[FAILED\]|Summarizing' "$S/e2e-$1.log" | grep -v '^\s*$' | head -40
