# Observations

The ledger: what the models found, what was reproduced on a cluster, what
was not, and what is still open. kubedock `04043bf` (master, 2026-12-11)
unless stated.

Reported 2026-12-11: overview joyrex2001/kubedock#357; finding 1 in #349
(PR #353), 2 in #350 (PR #355, on top of #354), 3 and 4 in #351
(PR #354), 5 in #352 (PR #356). All four PRs were merged the same day
(master 03674b4) and the issues closed. Finding 6: #358, open.

## Reproduced on a cluster

kind v1.37.0, kubedock built with `-race` and run locally against it
(`repro/`). Transcripts in `repro/transcripts/`.

### 1. A start right after a stop or kill takes over the Pod that is being deleted

`ContainerStop` and `ContainerKill` delete the Pod and return; the Pod is
still there, terminating. A start of the same container (testcontainers-go
`Container.Stop` then `Container.Start`, `docker stop` then `docker start`)
creates the Pod under the same name (`types.Container.GetPodName`), gets
`AlreadyExists`, and since #188 (0b6084b, "start container idempotency")
takes it as a duplicate request. `waitReadyState` sees the main container
of the terminating Pod still running (`GetContainerStatus` does not look at
`deletionTimestamp`), the start returns 204, and the Pod disappears a moment
later. kubedock keeps reporting the container as running.

- nginx: 10 of 10 rounds after a stop, 10 of 10 after a kill, 0 and 0 with
  the fix (`loops.txt`). One run in detail (`stop-start-main.txt`): the start
  returns 204 with the Pod `Terminating`; 5 s later there is no Pod; inspect
  says `Running=true` at 35 s.
- Model: `stop;start` and `kill;start`, `PodWhenRunning`, every forwarding
  mode; fixed by `+fresh` only.
- Fix: #353, merged as 715a592: `createPod` waits until a Pod that is being deleted is gone (up to the
  start timeout) and creates it again; an existing Pod that is not being
  deleted is still a duplicate request. Unit tests with the fake clientset
  (the wait test fails with the old behaviour); kind: the start waits for
  the old Pod and the new one keeps running (`stop-start-fixed.txt`).
- Before #188 the same sequence would fail with `pods "..." already
  exists` (code reading of 0b6084b^, not run).

### 2. A remove (or stop, kill) during a start is undone by the start

No handler locks the container. A remove that arrives while a start still
runs deletes the Pod and the database row and returns 204; the start then
saves the container again (`common.StartContainer` ends with
`SaveContainer`, an upsert of the same pointer). The removed container is
back in the list as running, with no Pod.

- With `--reverse-proxy` the start waits up to 5 s for the container port
  after the Pod is running (`tcpproxy.go` `waitUntilRemoteAcceptsConnection`,
  `reverseProxy` waits for all proxies): a remove in that window does it
  5 of 5 runs, 0 of 5 with the lock (`loops.txt`, `start-remove-main.txt`). Without the proxy the window is the
  1 s poll of `waitReadyState` plus the API calls after it.
- A stop and a remove at the same time: in 5 of 30 rounds the container is
  listed again after both returned 204 (`stop-remove.txt`): the stop's
  `SaveContainer` runs after the remove's `DeleteContainer`.
- Model: `start+remove`, `start+stop`, `start+kill` (resurrect,
  leak-removed, leak-stopped, running-no-pod), `stop+remove`,
  `kill+remove` (resurrect). `+recheck` (check the database before saving)
  does not fix it; `+lock` does.

### 3. Lost stop channels: reverse proxies that a stop never reaches

`reverseProxy` starts one goroutine per port, and each appends its stop
channel to `tainr.StopChannels` (`deploy.go:270`) with no lock. A lost
append leaves a proxy whose listener stays bound after the container is
stopped and removed.

- 6 ports, 8 containers: one container kept 4 of its 6 host ports
  listening after stop and remove (`multi-port.txt`); `-race` reports
  `AddStopChannel` races between the per-port goroutines.
- Model: `start;stop` with two ports under `--reverse-proxy`
  (`ProxiesStoppable`, `NothingLeftWhenStopped`), also without any overlap
  between requests.

### 4. Concurrent SignalStop / SignalDetach panic

`SignalStop` and `SignalDetach` send on and close every channel of the
slice, then reset it, with no lock. Two at once (stop and remove, two
removes, an attach's deferred `SignalDetach` and a stop) send on or close
a closed channel.

- Not seen on the cluster: 0 panics in 30 stop+remove rounds (the window is
  the loop over the slice).
- Unit test `TestStopChannelsConcurrent` against the code of `04043bf`:
  fails (channels never signalled) and, with `-race`, `panic: send on
  closed channel` plus data race reports.
- Model: `NoPanic` in `stop+remove`, `kill+remove`, `remove+remove` (with
  forwarding), `attach+stop`, `attach+remove`.

### 5. `--lock`: an instance that lost the Lease keeps serving

`OnStoppedLeading` only logs. The context of `run` is cancelled, but
`server.Run` only removes the unix socket on `ctx.Done`; the gin TCP
listener keeps serving. The other instance takes the Lease and both create
containers in the namespace (`lock-lease.txt`: A cut off from the API
server for longer than the renew deadline logs "lost lock", B takes the
Lease, A still answers and starts a Pod).

- Model `LockLease.tla`: `CutPod`, `CutServes` violated on main;
  `CutExit` (exit on a lost Lease) passes; `PauseExit` shows what exiting
  cannot cover: a holder process that does not run at all for longer than
  the Lease (no fencing in client-go leader election).
- Fix: #356, merged as cb72927: clean up this instance's
  resources (at most 10 s) and exit; a lock released on shutdown is left to
  the exit handler. kind: A logs "lost lock ..., exiting", exits; B takes
  the Lease after that.

### 6. A pod with the container's pod name that something else created

Found from a question, not from the model. The pod name is fixed per
container (`kubedock-<name>-<short id>`); when a pod with that name exists,
the start takes it as a duplicate request (#188) without looking at its
labels (`repro/transcripts/foreign-pod.txt`):

- its container is not called `main`: the start times out (`--timeout`)
  and deletes the pod by name: kubedock deletes a pod it did not create;
- it is called `main`: the start returns 204 at once, inspect says running,
  exec runs in that pod; remove leaves it (delete by label).
- The same on master cb72927, after #353 (an existing pod that is not
  being deleted is still a duplicate request). Reported in #358.
- Fix: branch `fix-start-foreign-pod` 6089a38 on master 03674b4, not
  proposed yet: an existing pod is a duplicate only with the
  container's `kubedock.containerid` label, otherwise the start fails; a
  failed start deletes the pod only if it is the container's, with its UID
  as a precondition. Tests fail without each half, and on cb72927 without the fix.
  kind: start fails at once with a clear error, the foreign pod is untouched. Not changed: exec,
  logs and archive requests still address the pod by name.

## After the models: open issues and small defects (2026-12-11)

Not from the models. Each was reproduced on kind before a fix
(`repro/scenarios.sh`, and `repro/incluster.sh` with
`repro/incluster-scenarios.sh` for kubedock running in the cluster);
regression of every scenario on master and on all fixes together:
`regression-1211.txt`.

- #140 (testcontainers-dotnet `WithResourceMapping`, "pods already
  exists"): 0.18.1 10 of 10 rounds with a file lost; 04043bf and master
  0 of 10. Fixed since #188 (`issue-140-put-archive.txt`).
- #327 (`--reverse-proxy` keeps the container side open): PostgreSQL, 5
  clients that close the socket without Terminate leave 5 backends on
  master, 0 with the half-close from the issue (`issue-327-pg-clients.txt`).
- #347 (README RBAC): `pods/log` has only `get`; the README role also
  lacks `pods/attach` (`docker run -i`, `docker attach` to a running
  container fail) and `pods/portforward` (`--port-forward` fails)
  (`issue-347-rbac.txt`).
- #348 (attached `docker compose up` never ends): no `die` on a natural
  exit, no `Actor.Attributes`, label filters match everything. Fixed:
  `--abort-on-container-exit` ends with the client's code, a project whose
  container exits ends (`issue-348-compose.txt`).
- events: `Publish` reads the subscriber map without the lock and sends
  with a blocking send; `-race` reports it with docker compose on master
  (`events-race-compose.txt`); a blocked publish only in a unit test.
- `docker exec` in a container that is not running exits 0 without
  running anything (`exec-not-running.txt`).
- restart of a container without a pod waits for `--timeout`; with a
  failing watch it never returns and blocks the container (#355 lock)
  (`restart.txt`).
- reaper selector `kubedock.containerid=<pod name>` never matches; tests
  fail with `-race` and on macOS.
- `docker run -i` with stdin from a pipe (`stdin-once.txt`): the pod gets
  `stdin` without `stdinOnce`, so a Kubernetes attach ends when the client's
  stdin ends (the same with `kubectl attach` to such a pod): `echo hi |
  docker run -i --rm alpine cat` hangs, `echo | docker run -i ... loop`
  prints nothing. `docker start -ai` sends no stdin because inspect lacks
  `OpenStdin`. `-race`: `waitConditionMet` reads `AttachChannels` without
  `chMu`. Reported in #365, fix PR #366 (3 commits). The output written
  before the attach connects (`line1` of the loop, `before` of
  `echo before; cat`) was lost too: since #322 an attach that starts the
  container reads the output from the logs except with stdin. Reported in
  #367, fix PR #368 (output from the logs, stdin through an attach of stdin
  only; with a tty unchanged). Transcript `stdin-once.txt`.
- #364 itself: its exit watch (`waitExit`) raced with the wait handler on
  the status fields, `-race` with every `docker run` (4 reports in 5 runs).
  Third commit of #364: a status lock in `types.Container`. Regression of
  every scenario with all open fixes: `regression-all-1211.txt`, clean.
- attach without TTY through `kubectl port-forward` (kubedock in the
  cluster) loses the output after about 1 s: the docker CLI half-closes, and
  the runtime's port-forward ends the forward 1 s (containerd, CRI-O) or
  0.5 s (cri-dockerd, socat) after one direction ends, without passing the
  EOF on (containerd, CRI-O). Not a kubedock defect. `repro/portforward`,
  `portforward-halfclose.txt`. Reported: kubernetes/kubernetes#144892
  (the runtimes compared; a full fix needs `cri-streaming`),
  containerd/containerd#14753, cri-o/cri-o#10696, Mirantis/cri-dockerd#587.

## Fix for 2-4

Merged: #354 (6794d94: channel mutex, atomic `done`) for 3-4 and #355
(03674b4: per-container lock) for 2. The same change as the first single
branch:

- 2b11da8: a lock in `types.Container` held by start, restart, stop, kill,
  remove (docker and libpod), attach while it starts the container,
  put-archive, rename, network connect/disconnect and the reaper; a
  `Removed` flag checked after taking the lock; a mutex for the channel
  slices, `SignalStop`/`SignalDetach` swap the slice out and signal only
  what they took.
- 20013d9: the `done` flag of `reverseproxy.Proxy` is atomic (`-race`
  reported it in every run with `--reverse-proxy`).
- Tests: `TestRemoveDuringStart` (fake backend whose start blocks; fails
  without the lock in `ContainerStart`: "container is back in the database
  after it was removed"), `TestStopChannelsConcurrent`,
  `TestAttachChannelsConcurrent` (fail on `04043bf`).
- kind: start-remove: the remove waits for the start, the container stays
  removed; stop+remove: 0 of 30 listed again; multi-port: 0 of 8.

## Data races without an observed effect

- Two `PUT archive` requests at the same time with `--pre-archive`
  (testcontainers-dotnet copies resource mappings concurrently, #140):
  `-race` reports the append to `tainr.PreArchives`; no file was lost in 20
  rounds. Without `--pre-archive` both requests run `StartContainer`;
  `-race` reports its writes. Both are under the lock
  since #355.
- Reads stay unlocked: inspect, list and wait read the container fields,
  and `UpdateContainerStatus` writes some of them, without the lock. Not
  changed (a larger change; nothing observed).

## Not bugs, or by design

- Every instance's reaper deletes all `kubedock=true` resources older than
  `reapmax` + 15 min, also those of other instances; `--prune-start`
  deletes those of all instances. Both documented in the README.
- `DeleteContainersOlderThan` deletes Services and ConfigMaps by
  `kubedock.containerid=<pod name>`, which never matches (the label is the
  short id); `DeleteServicesOlderThan`/`DeleteConfigMapsOlderThan` remove
  them in the same run anyway. Dead code, no effect.
- Restart of a container that has no Pod (stopped) waits the full timeout
  for a Pod delete event that never comes, then starts (code reading, not
  run). Slow, not wrong.

## Model corrections and notes

- A terminating Pod still reports its main container as running; the first
  model let `waitReadyState` see only "running" or "gone", which hid
  finding 1.
- `-race` misses some races between handlers: klog's mutex orders the
  goroutines that log (both handlers log in `SignalDetach`). Effects were
  checked on the cluster instead.
- With `-race` the existing tests `TestContainerWaitStreamsExitCode`
  (routes/docker) and the reverseproxy tests (`helloServer` helper) report
  races on master too; `copyhelper` `TestExtract` fails on master on macOS.

## Open

- Panics of finding 4 on a cluster (only the unit test so far).
- A lost pre-archive file (only the race report so far).
- #358: the PR. Exec, logs and archive requests still address the pod by
  name.
