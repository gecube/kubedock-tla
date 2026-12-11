# Half-close through kubectl port-forward

A kind cluster of its own (`pf-halfclose`, kubeconfig next to the scripts),
pods from image `hc-test` (python:3.12-alpine with the scripts in `/s`).

- `hcserver.py` (pod `hcserver`): on 8080 reads the request until the
  client's EOF and answers: `instant`, `delay3` (3 s after the EOF),
  `stream5` (a line a second for 5 s); on 8081 sends a line and closes
  without reading.
- `hcclient.py`, `hcfirst.py`: the clients for 8080 and 8081.
- `measure.sh LABEL`: pod to pod, then through `kubectl port-forward` with
  SPDY (`KUBECTL_PORT_FORWARD_WEBSOCKETS=false`) and WebSocket.
- `hcleak.py` (pod `hcleak`): servers that ignore the client's EOF, 8082
  holds the connection, 8083 writes a line every 0.1 s.
- `hcabort.py`, `leak.sh LABEL`: a client closes its socket; what the
  forwarder keeps in the pod netns and containerd's goroutine count, before
  and after kubectl port-forward exits. The `nc -z` readiness probe is a
  connection too (one more on 8082 per mode).
- `swap.sh FILE|stock`: put a containerd binary into the node, restart it.
- `containerd-fixA.diff`: pass each EOF on, keep the 1 s cut.
  `containerd-fixB.diff`: pass each EOF on, wait for both directions.
  `cri-streaming-fixC.diff` (with B): cancel the forward when the client
  connection closes.

- `e2e-pf.sh LABEL`: the Kubernetes v1.37.0 e2e specs "Kubectl Port
  forwarding" (`e2e.test` built from the tag, next to the script).
- `measure-any.sh LABEL`: `measure.sh` for any cluster (`KUBECONFIG` from
  the caller), used with minikube `--container-runtime=cri-o` and `docker`.

Transcript: `../transcripts/portforward-halfclose.txt`.
