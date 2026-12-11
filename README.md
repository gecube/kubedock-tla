# kubedock-tla

An experiment in finding defects in [kubedock](https://github.com/joyrex2001/kubedock)
with TLA+, the same way as [gecube/flux-tla](https://github.com/gecube/flux-tla)
and [gecube/ack-tla](https://github.com/gecube/ack-tla): model the code, let
TLC look for the interleavings that break it, then check each finding on a
cluster with the real code before believing it.

The models follow joyrex2001/kubedock `04043bf`. The header of each module
maps its steps to lines in the code.

What was found, what was reproduced and how, and what is still open:
[OBSERVATIONS.md](OBSERVATIONS.md). Reported in
[joyrex2001/kubedock#357](https://github.com/joyrex2001/kubedock/issues/357)
(issues #349-#352 and #358). The fixes for #349-#352 are merged
(PRs #353-#356, master 03674b4).

## Models

`KubedockContainer.tla`: the API requests that change one container (start,
stop, kill, remove, attach) running at the same time. kubedock serves every
request in its own goroutine, and every handler works on the same
`*types.Container` that the in-memory database returns, with no lock. The
model has the shared record and its database row, the Pod and its
Services, the stop and attach channel slices (send, then close, then reset;
a send or close on a closed channel panics), and the proxy goroutines that
wait on those channels.

`matrix.py` crosses 13 request patterns with 4 ways of exposing ports
(services only, `--port-forward`, `--reverse-proxy` with one and with two
ports) and 6 variants of the code (main and the fixes below), and checks
each against six properties:

| property | meaning |
|---|---|
| `NoPanic` | no handler panics |
| `RemovedStaysRemoved` | a remove that returned 204 is not undone |
| `NothingLeftWhenRemoved` | no Pod, Service or proxy is left for a container kubedock forgot |
| `NothingLeftWhenStopped` | a stopped or killed container has no Pod, Service or proxy |
| `PodWhenRunning` | a container kubedock reports running has a Pod |
| `ProxiesStoppable` | every live proxy can be reached by the next stop |

Fixes: `+chanmu` (a mutex around the channel slices), `+recheck` (start
checks the database again before it saves), `+lock` (`+chanmu` and a
per-container lock held by start, stop, kill and remove), `+fresh` (a start
does not take over a Pod that is being deleted), `+lock+fresh`.
`results.md` is the table; `+lock+fresh` passes every cell.

`LockLease.tla`: `--lock`, two instances and the Lease, in ticks of the
leader election retry period. The holder may lose the API server for a
while (`MaxCut`) or not run at all (`MaxPause`).

## Run

```sh
python3 matrix.py gen    # cfg/m/*.cfg and jobs.txt, one job per (config, property)
./run-matrix.sh          # TLC on all of them in one container (~3 min)
python3 matrix.py table  # results.md
./run.sh cfg/m/NAME.cfg  # one config, with the counterexample trace
./check-lock.sh          # LockLease.tla: bug configs fail, fix configs pass
```

TLC is `tla2tools.jar` v1.7.4 from `~/.cache/tla-tools`. Without a local
Java it runs in the `eclipse-temurin:21-jre` image.

On a cluster (`repro/`): a kind cluster with its own kubeconfig, kubedock
built with `-race` and run locally against it, and the docker API driven
with curl.

```sh
repro/setup.sh                      # kind, namespace, images, kubedock -race
repro/scenarios.sh stop-start       # stop, then start again
repro/scenarios.sh start-remove     # remove while the start still runs
N=30 repro/scenarios.sh stop-remove # stop and remove at the same time
N=8 P=6 repro/scenarios.sh multi-port
PRE=1 repro/scenarios.sh put-archive
repro/scenarios.sh lock-lease       # --lock, one instance cut off
BIN=path/to/fixed/kubedock repro/scenarios.sh ...
repro/setup.sh down
```

kubedock running in the cluster, with the README's role or a variant of it
(`readme`, `readme-nowatch`, `full`); give the port-forward another port than
a local kubedock:

```sh
API=http://127.0.0.1:2485 repro/incluster.sh up master readme --reverse-proxy
API=http://127.0.0.1:2485 repro/incluster-scenarios.sh pg-clients   # needs a "client" python pod
API=http://127.0.0.1:2485 repro/incluster-scenarios.sh rbac restart portforward
API=http://127.0.0.1:2485 repro/incluster.sh down
repro/scenarios.sh compose restart-stopped                    # local kubedock
```

The transcripts of the runs are in `repro/transcripts/`.
