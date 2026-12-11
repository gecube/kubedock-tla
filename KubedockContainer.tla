------------------------- MODULE KubedockContainer -------------------------
(***************************************************************************)
(* kubedock: the API requests that change one container, run at the same   *)
(* time.  gin serves every request in its own goroutine, and every handler *)
(* works on the same *types.Container: the in-memory database (go-memdb)   *)
(* stores the pointer, and GetContainer returns it.  No handler takes a    *)
(* lock, so the fields, the StopChannels and AttachChannels slices and the *)
(* database row are read and written by several goroutines at once.        *)
(*                                                                         *)
(* The model follows joyrex2001/kubedock 04043bf:                          *)
(*                                                                         *)
(*   internal/server/routes/common/containers.go                           *)
(*     24-43   ContainerStart: GetContainer, !Running -> StartContainer    *)
(*     99-128  ContainerStop: SignalDetach, SignalStop, DeleteContainer    *)
(*             if !Stopped && !Killed, then Stopped = true, SaveContainer  *)
(*     135-180 ContainerKill: the same, Killed = true                      *)
(*     186-     ContainerAttach: StartContainer if not running,            *)
(*             AddAttachChannel, wait, deferred SignalDetach               *)
(*   internal/server/routes/docker/containers.go 277-289 removeContainer:  *)
(*     SignalDetach, SignalStop, DeleteContainer if !Stopped && !Killed,   *)
(*     DB.DeleteContainer (libpod/containers.go 162-190 is the same)       *)
(*   internal/server/routes/common/util.go 14-47 StartContainer:           *)
(*     Backend.StartContainer, then port-forwards or reverse proxies, then *)
(*     Running = true and SaveContainer (an upsert of the pointer)         *)
(*   internal/backend/deploy.go                                            *)
(*     50-67   StartContainer: on DeployFailed delete the Pod by name      *)
(*     169-174 Pod Create; AlreadyExists -> duplicateRequest               *)
(*     181     waitReadyState: GetContainerStatus once a second; a Pod     *)
(*             that is being deleted still reports its container Running *)
(*             (no DeletionTimestamp check, 445-482)                       *)
(*     197     createServices; AlreadyExists is an error unless duplicate  *)
(*     222-245 portForward: AddStopChannel in the handler goroutine        *)
(*     259-286 reverseProxy: AddStopChannel inside one goroutine per port *)
(*   internal/backend/delete.go 58-77 DeleteContainer: List then Delete    *)
(*     services, configmaps, pods by the kubedock.containerid label        *)
(*   internal/model/types/container.go                                     *)
(*     493-498 AddStopChannel: append, no lock                             *)
(*     501-507 SignalStop: for each channel: send, close; then reset the   *)
(*             slice (511-526 AddAttachChannel / SignalDetach: the same)   *)
(*   internal/util/reverseproxy/tcpproxy.go 57-62: the proxy closes its    *)
(*     listener only when its stop channel fires                           *)
(*   internal/server/main.go 87: gin.Recovery turns a handler panic into  *)
(*     a 500                                                               *)
(*                                                                         *)
(* A stop channel is buffered (size 1).  Sending on a closed channel and   *)
(* closing a closed channel panic; a send blocked on a full channel        *)
(* panics when the channel is closed.                                      *)
(*                                                                         *)
(* Simplifications: one container; the Pod is one object (its name is     *)
(* fixed per container); configmaps are left out (they are deleted with   *)
(* the services); the container does not exit on its own; with            *)
(* --port-forward the forwarder also ends when the Pod is gone.            *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets, Sequences

CONSTANTS
    Starts,       \* POST /containers/{id}/start requests
    Stops,        \* POST /containers/{id}/stop
    Kills,        \* POST /containers/{id}/kill
    Deletes,      \* DELETE /containers/{id}
    Attaches,     \* POST /containers/{id}/attach?stream=1
    InitRunning,  \* the container is already running when the requests come
    Ports,        \* mapped ports of the container
    Forward,      \* "none" | "portforward" | "reverseproxy"
    Services,     \* kubedock creates Services (not --disable-services)
    StartTimeout, \* waitReadyState may time out on a Pod that is not running
    Order,        \* "any": the requests overlap
                  \* "starts-first": stop, kill and remove are sent after
                  \*   the starts returned
                  \* "stops-first": the starts are sent after stop, kill
                  \*   and remove returned (stop, then start again)
    FixFresh,     \* on AlreadyExists, a Pod that is being deleted is not
                  \* taken over: wait until it is gone, then create it
    Fix           \* "none"
                  \* "chanmu"  a mutex in Container around the channel
                  \*           slices; Signal* swaps the slice out and only
                  \*           closes the channels
                  \* "recheck" StartContainer checks the database again
                  \*           before SaveContainer
                  \* "lock"    chanmu, plus a per-container lock held by
                  \*           start, stop, kill, remove; after taking it the
                  \*           handler checks that the container is still in
                  \*           the database

Reqs == Starts \cup Stops \cup Kills \cup Deletes \cup Attaches
Starters == Starts \cup Attaches
Removers == Stops \cup Kills \cup Deletes
PortIds == 1..Ports
Owners == Starters \cup {"init"}
\* a stop channel is <<owner, port>>; an attach channel is <<attach, 0>>
AllChans == (Owners \X PortIds) \cup (Attaches \X {0})
NoChan == <<"-", 0>>
New(r) == {<<r, p>> : p \in PortIds}
InitChans == IF InitRunning /\ Forward # "none" THEN New("init") ELSE {}
Guarded == Fix \in {"chanmu", "lock"}

PodStates == {"none", "pending", "running", "termP", "termR"}
\* termP / termR: deletionTimestamp set, containers not started / running
Del(p) == CASE p = "pending" -> "termP"
            [] p = "running" -> "termR"
            [] OTHER -> p

VARIABLES
    pc,        \* [Reqs -> label]
    rec,       \* the shared *types.Container and its database row
    kube,      \* the Pod and the Services
    lists,     \* tainr.StopChannels and tainr.AttachChannels
    ch,        \* [AllChans -> "unused" | "open" | "full" | "closed"]
    fwd,       \* [AllChans -> "none" | "live" | "gone"]: proxy goroutines
    loc,       \* per request: slice copy, channel in hand, duplicate, listed
    resp,      \* [Reqs -> "none" | "ok" | "err" | "404"]
    panicked,  \* requests that panicked
    lock       \* Fix = "lock": the request holding the container lock

vars == <<pc, rec, kube, lists, ch, fwd, loc, resp, panicked, lock>>

First(r) == CASE r \in Starters -> "s_get"
              [] r \in Removers -> "t_get"

Init ==
    /\ pc = [r \in Reqs |-> First(r)]
    /\ rec = [db |-> TRUE, running |-> InitRunning,
              stopped |-> FALSE, killed |-> FALSE]
    /\ kube = [pod |-> IF InitRunning THEN "running" ELSE "none",
               svc |-> InitRunning /\ Services]
    /\ lists = [stop |-> InitChans, att |-> {}]
    /\ ch = [c \in AllChans |-> IF c \in InitChans THEN "open" ELSE "unused"]
    /\ fwd = [c \in AllChans |-> IF c \in InitChans THEN "live" ELSE "none"]
    /\ loc = [r \in Reqs |-> [snap |-> {}, cur |-> NoChan,
                               dup |-> FALSE, listed |-> FALSE]]
    /\ resp = [r \in Reqs |-> "none"]
    /\ panicked = {}
    /\ lock = "-"

----------------------------------------------------------------------------
Goto(r, l) == pc' = [pc EXCEPT ![r] = l]
LockFree(r) == Fix # "lock" \/ lock \in {"-", r}
Take(r) == lock' = IF Fix = "lock" THEN r ELSE lock
Rel(r) == lock' = IF lock = r THEN "-" ELSE lock
Finish(r, res) ==
    /\ Goto(r, "done")
    /\ resp' = [resp EXCEPT ![r] = res]
    /\ Rel(r)
SetLoc(r, f, v) == loc' = [loc EXCEPT ![r][f] = v]

Panic(r) ==
    /\ panicked' = panicked \cup {r}
    /\ Finish(r, "err")
    /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc>>

\* Where a request goes after the signalling in its handler.
AfterDetach(r) == IF r \in Attaches THEN "done" ELSE "S_snap"
AfterStop(r) == "t_chk"
Final(r) == IF r \in Deletes THEN "d_db" ELSE "t_save"
AfterStart(r) == IF Fix = "recheck" THEN "s_recheck" ELSE "s_save"

----------------------------------------------------------------------------
(* StartContainer (start, and attach to a container that is not running) *)

SGet(r) ==
    /\ pc[r] = "s_get" /\ LockFree(r)
    /\ Order = "stops-first" => \A t \in Removers : pc[t] = "done"
    /\ IF ~rec.db
       THEN /\ Finish(r, "404")
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, panicked>>
       ELSE IF rec.running
       THEN IF r \in Attaches
            THEN /\ Goto(r, "a_add1")
                 /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp,
                                panicked, lock>>
            ELSE /\ Finish(r, "ok")          \* "already running"
                 /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, panicked>>
       ELSE /\ Goto(r, "s_create")
            /\ Take(r)
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp, panicked>>

SCreate(r) ==
    /\ pc[r] = "s_create"
    /\ FixFresh => kube.pod \notin {"termP", "termR"}
    /\ IF kube.pod = "none"
       THEN /\ kube' = [kube EXCEPT !.pod = "pending"]
            /\ SetLoc(r, "dup", FALSE)
       ELSE /\ SetLoc(r, "dup", TRUE)          \* AlreadyExists
            /\ UNCHANGED kube
    /\ Goto(r, "s_wait")
    /\ UNCHANGED <<rec, lists, ch, fwd, resp, panicked, lock>>

SWait(r) ==
    /\ pc[r] = "s_wait"
    /\ \/ kube.pod = "none" /\ Goto(r, "s_fail")             \* NotFound
       \/ kube.pod \in {"running", "termR"} /\ Goto(r, "s_svc")
       \/ kube.pod \in {"pending", "termP"} /\ StartTimeout
          /\ Goto(r, "s_fail")
    /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp, panicked, lock>>

SFail(r) ==                       \* DeployFailed: delete the Pod by name
    /\ pc[r] = "s_fail"
    /\ kube' = [kube EXCEPT !.pod = Del(kube.pod)]
    /\ Finish(r, "err")
    /\ UNCHANGED <<rec, lists, ch, fwd, loc, panicked>>

SSvc(r) ==
    /\ pc[r] = "s_svc"
    /\ IF Services /\ kube.svc /\ ~loc[r].dup
       THEN \* AlreadyExists, not a duplicate request: an error, but the
            \* state is DeployRunning, so the Pod is not deleted
            /\ Finish(r, "err")
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, panicked>>
       ELSE /\ kube' = [kube EXCEPT !.svc = kube.svc \/ Services]
            /\ Goto(r, "s_fwd1")
            /\ UNCHANGED <<rec, lists, ch, fwd, loc, resp, panicked, lock>>

\* A proxy for a port that another live proxy holds cannot bind it and ends.
Bound(p) == \E c \in AllChans : c[2] = p /\ fwd[c] = "live"
Started(r, keep) ==
    /\ ch' = [c \in AllChans |-> IF c \in New(r) THEN "open" ELSE ch[c]]
    /\ fwd' = [c \in AllChans |->
                 IF c \in New(r)
                 THEN IF Bound(c[2]) THEN "gone" ELSE "live"
                 ELSE fwd[c]]

SFwd1(r) ==
    /\ pc[r] = "s_fwd1"
    /\ IF Forward = "none" \/ Ports = 0
       THEN /\ Goto(r, AfterStart(r))
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp, panicked, lock>>
       ELSE IF kube.pod = "none"
       THEN IF Forward = "portforward"
            THEN \* portForward: Get pod fails, the error is only logged
                 /\ Goto(r, AfterStart(r))
                 /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp,
                                panicked, lock>>
            ELSE \* GetPodIP fails: StartContainer returns the error
                 /\ Finish(r, "err")
                 /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, panicked>>
       ELSE IF Guarded
       THEN /\ lists' = [lists EXCEPT !.stop = lists.stop \cup New(r)]
            /\ Started(r, New(r))
            /\ Goto(r, AfterStart(r))
            /\ UNCHANGED <<rec, kube, loc, resp, panicked, lock>>
       ELSE /\ SetLoc(r, "snap", lists.stop)  \* append reads the slice
            /\ Goto(r, "s_fwd2")
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, resp, panicked, lock>>

SFwd2(r) ==                                  \* ... and writes it back
    /\ pc[r] = "s_fwd2"
    /\ \E keep \in IF Forward = "reverseproxy" /\ Ports >= 2
                   \* the per-port goroutines append at the same time
                   THEN {New(r)} \cup {New(r) \ {c} : c \in New(r)}
                   ELSE {New(r)} :
         /\ lists' = [lists EXCEPT !.stop = loc[r].snap \cup keep]
         /\ Started(r, keep)
    /\ Goto(r, AfterStart(r))
    /\ UNCHANGED <<rec, kube, loc, resp, panicked, lock>>

SRecheck(r) ==
    /\ pc[r] = "s_recheck"
    /\ IF rec.db
       THEN /\ Goto(r, "s_save")
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp, panicked, lock>>
       ELSE \* removed meanwhile: clean up what this start made, fail
            /\ kube' = [pod |-> Del(kube.pod), svc |-> FALSE]
            /\ ch' = [c \in AllChans |-> IF c \in New(r) THEN "closed" ELSE ch[c]]
            /\ lists' = [lists EXCEPT !.stop = @ \ New(r)]
            /\ Finish(r, "err")
            /\ UNCHANGED <<rec, fwd, loc, panicked>>

SSave(r) ==
    /\ pc[r] = "s_save"
    /\ rec' = [db |-> TRUE, running |-> TRUE, stopped |-> FALSE, killed |-> FALSE]
    /\ IF r \in Attaches
       THEN /\ Goto(r, "a_add1") /\ Rel(r)
            /\ UNCHANGED resp
       ELSE Finish(r, "ok")
    /\ UNCHANGED <<kube, lists, ch, fwd, loc, panicked>>

----------------------------------------------------------------------------
(* Attach: AddAttachChannel, wait for a detach or the end of the stream,   *)
(* then the deferred SignalDetach.                                         *)

Own(r) == <<r, 0>>

AAdd1(r) ==
    /\ pc[r] = "a_add1"
    /\ IF Guarded
       THEN /\ lists' = [lists EXCEPT !.att = lists.att \cup {Own(r)}]
            /\ ch' = [ch EXCEPT ![Own(r)] = "open"]
            /\ Goto(r, "a_wait")
            /\ UNCHANGED loc
       ELSE /\ SetLoc(r, "snap", lists.att)
            /\ Goto(r, "a_add2")
            /\ UNCHANGED <<lists, ch>>
    /\ UNCHANGED <<rec, kube, fwd, resp, panicked, lock>>

AAdd2(r) ==
    /\ pc[r] = "a_add2"
    /\ lists' = [lists EXCEPT !.att = loc[r].snap \cup {Own(r)}]
    /\ ch' = [ch EXCEPT ![Own(r)] = "open"]
    /\ Goto(r, "a_wait")
    /\ UNCHANGED <<rec, kube, fwd, loc, resp, panicked, lock>>

AWait(r) ==
    /\ pc[r] = "a_wait"
    /\ \/ /\ ch[Own(r)] \in {"full", "closed"}   \* detach signal
          /\ ch' = [ch EXCEPT ![Own(r)] = IF @ = "full" THEN "open" ELSE @]
       \/ /\ UNCHANGED ch                        \* the stream ended
    /\ Goto(r, "A_snap")
    /\ UNCHANGED <<rec, kube, lists, fwd, loc, resp, panicked, lock>>

----------------------------------------------------------------------------
(* stop, kill, remove                                                      *)

TGet(r) ==
    /\ pc[r] = "t_get" /\ LockFree(r)
    /\ Order = "starts-first" => \A s \in Starters : pc[s] = "done"
    /\ IF ~rec.db
       THEN /\ Finish(r, "404")
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, panicked>>
       ELSE /\ Goto(r, "A_snap")
            /\ Take(r)
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp, panicked>>

(* SignalDetach (list "att", label prefix A) and SignalStop ("stop", S).   *)
Next1(r, L) == IF L = "att" THEN AfterDetach(r) ELSE AfterStop(r)
Pre(L) == IF L = "att" THEN "A" ELSE "S"

XSnap(r, L) ==
    /\ pc[r] = Pre(L) \o "_snap"
    /\ IF Guarded
       THEN \* swap the slice out under the mutex, close what was in it
            /\ ch' = [c \in AllChans |-> IF c \in lists[L] THEN "closed" ELSE ch[c]]
            /\ lists' = [lists EXCEPT ![L] = {}]
            /\ Goto(r, Next1(r, L))
            /\ UNCHANGED loc
            /\ IF Next1(r, L) = "done"
               THEN resp' = [resp EXCEPT ![r] = "ok"] /\ Rel(r)
               ELSE UNCHANGED <<resp, lock>>
       ELSE /\ SetLoc(r, "snap", lists[L])
            /\ Goto(r, Pre(L) \o "_send")
            /\ UNCHANGED <<ch, lists, resp, lock>>
    /\ UNCHANGED <<rec, kube, fwd, panicked>>

XSend(r, L) ==
    /\ pc[r] = Pre(L) \o "_send"
    /\ IF loc[r].snap = {}
       THEN /\ Goto(r, Pre(L) \o "_reset")
            /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp, panicked, lock>>
       ELSE LET c == CHOOSE c \in loc[r].snap : TRUE IN
            CASE ch[c] = "closed" -> Panic(r)          \* send on closed
              [] ch[c] = "open" ->
                   /\ ch' = [ch EXCEPT ![c] = "full"]
                   /\ SetLoc(r, "cur", c)
                   /\ Goto(r, Pre(L) \o "_close")
                   /\ UNCHANGED <<rec, kube, lists, fwd, resp, panicked, lock>>
              \* "full": the send blocks until a receiver drains it, or
              \* panics when the channel gets closed
              [] OTHER -> FALSE

XClose(r, L) ==
    /\ pc[r] = Pre(L) \o "_close"
    /\ LET c == loc[r].cur IN
       IF ch[c] = "closed"
       THEN Panic(r)                                    \* close of closed
       ELSE /\ ch' = [ch EXCEPT ![c] = "closed"]
            /\ loc' = [loc EXCEPT ![r].snap = @ \ {c}, ![r].cur = NoChan]
            /\ Goto(r, Pre(L) \o "_send")
            /\ UNCHANGED <<rec, kube, lists, fwd, resp, panicked, lock>>

XReset(r, L) ==
    /\ pc[r] = Pre(L) \o "_reset"
    /\ lists' = [lists EXCEPT ![L] = {}]        \* = []chan struct{}{}
    /\ Goto(r, Next1(r, L))
    /\ IF Next1(r, L) = "done"
       THEN resp' = [resp EXCEPT ![r] = "ok"] /\ Rel(r)
       ELSE UNCHANGED <<resp, lock>>
    /\ UNCHANGED <<rec, kube, ch, fwd, loc, panicked>>

TChk(r) ==
    /\ pc[r] = "t_chk"
    /\ Goto(r, IF ~rec.stopped /\ ~rec.killed THEN "D_svc" ELSE Final(r))
    /\ UNCHANGED <<rec, kube, lists, ch, fwd, loc, resp, panicked, lock>>

(* Backend.DeleteContainer: services, then pods, by label (List, Delete). *)
DSvc(r) ==
    /\ pc[r] = "D_svc"
    /\ kube' = [kube EXCEPT !.svc = FALSE]
    /\ Goto(r, "D_plist")
    /\ UNCHANGED <<rec, lists, ch, fwd, loc, resp, panicked, lock>>

DPList(r) ==
    /\ pc[r] = "D_plist"
    /\ SetLoc(r, "listed", kube.pod # "none")
    /\ Goto(r, "D_pdel")
    /\ UNCHANGED <<rec, kube, lists, ch, fwd, resp, panicked, lock>>

DPDel(r) ==
    /\ pc[r] = "D_pdel"
    /\ kube' = [kube EXCEPT !.pod = IF loc[r].listed THEN Del(@) ELSE @]
    /\ Goto(r, Final(r))
    /\ UNCHANGED <<rec, lists, ch, fwd, loc, resp, panicked, lock>>

TSave(r) ==                               \* stop / kill: SaveContainer
    /\ pc[r] = "t_save"
    /\ rec' = [db |-> TRUE, running |-> FALSE,
               stopped |-> rec.stopped \/ r \in Stops,
               killed |-> rec.killed \/ r \in Kills]
    /\ Finish(r, "ok")
    /\ UNCHANGED <<kube, lists, ch, fwd, loc, panicked>>

DDb(r) ==                                 \* remove: DB.DeleteContainer
    /\ pc[r] = "d_db"
    /\ IF rec.db
       THEN /\ rec' = [rec EXCEPT !.db = FALSE]
            /\ Finish(r, "ok")
       ELSE /\ Finish(r, "404")                   \* memdb: not found
            /\ UNCHANGED rec
    /\ UNCHANGED <<kube, lists, ch, fwd, loc, panicked>>

----------------------------------------------------------------------------
(* Kubernetes and the proxy goroutines                                     *)

Schedule ==
    /\ kube.pod = "pending"
    /\ kube' = [kube EXCEPT !.pod = "running"]
    /\ UNCHANGED <<pc, rec, lists, ch, fwd, loc, resp, panicked, lock>>

PodGone ==
    /\ kube.pod \in {"termP", "termR"}
    /\ kube' = [kube EXCEPT !.pod = "none"]
    /\ UNCHANGED <<pc, rec, lists, ch, fwd, loc, resp, panicked, lock>>

ProxyStops(c) ==
    /\ c[2] # 0 /\ fwd[c] = "live"
    /\ \/ ch[c] \in {"full", "closed"}
       \/ Forward = "portforward" /\ kube.pod = "none"
    /\ fwd' = [fwd EXCEPT ![c] = "gone"]
    /\ ch' = [ch EXCEPT ![c] = IF @ = "full" THEN "open" ELSE @]
    /\ UNCHANGED <<pc, rec, kube, lists, loc, resp, panicked, lock>>

Done == \A r \in Reqs : pc[r] = "done"
Terminating == Done /\ UNCHANGED vars

Step(r) ==
    \/ SGet(r) \/ SCreate(r) \/ SWait(r) \/ SFail(r) \/ SSvc(r)
    \/ SFwd1(r) \/ SFwd2(r) \/ SRecheck(r) \/ SSave(r)
    \/ AAdd1(r) \/ AAdd2(r) \/ AWait(r)
    \/ TGet(r) \/ TChk(r) \/ DSvc(r) \/ DPList(r) \/ DPDel(r)
    \/ TSave(r) \/ DDb(r)
    \/ \E L \in {"att", "stop"} : XSnap(r, L) \/ XSend(r, L) \/ XClose(r, L)
                                  \/ XReset(r, L)

Next ==
    \/ \E r \in Reqs : Step(r)
    \/ Schedule \/ PodGone
    \/ \E c \in AllChans : ProxyStops(c)
    \/ Terminating

Spec == Init /\ [][Next]_vars

----------------------------------------------------------------------------
(* Properties, checked once every request has returned and Kubernetes and  *)
(* the proxies have settled.                                               *)

LiveProxies == {c \in AllChans : c[2] # 0 /\ fwd[c] = "live"}
Quiet ==
    /\ Done
    /\ kube.pod \in {"none", "running"}
    /\ \A c \in LiveProxies : ch[c] = "open"
    /\ ~(Forward = "portforward" /\ kube.pod = "none" /\ LiveProxies # {})

TypeOK ==
    /\ kube.pod \in PodStates
    /\ lists.stop \subseteq AllChans /\ lists.att \subseteq AllChans
    /\ ch \in [AllChans -> {"unused", "open", "full", "closed"}]
    /\ resp \in [Reqs -> {"none", "ok", "err", "404"}]

\* No handler panics (gin recovers it, the client gets a 500 and the rest of
\* the handler does not run).
NoPanic == panicked = {}

\* A remove that returned 204 sticks: the container does not come back.
RemovedStaysRemoved ==
    Quiet => ~(rec.db /\ \E d \in Deletes : resp[d] = "ok")

\* Nothing is left for a container kubedock no longer knows: only the
\* reaper (by age, 60 min by default, never with --reapmax 0) or the exit
\* of kubedock would remove it.
NothingLeftWhenRemoved ==
    Quiet /\ ~rec.db => kube.pod = "none" /\ ~kube.svc /\ LiveProxies = {}

\* A stopped or killed container has no Pod, Services or proxies.
NothingLeftWhenStopped ==
    Quiet /\ rec.db /\ (rec.stopped \/ rec.killed) =>
        kube.pod = "none" /\ ~kube.svc /\ LiveProxies = {}

\* A container the database says is running has a Pod.
PodWhenRunning ==
    Quiet /\ rec.db /\ rec.running => kube.pod = "running"

\* Every live proxy can be stopped: its channel is in StopChannels.
ProxiesStoppable == Quiet => LiveProxies \subseteq lists.stop

\* Sanity: these must be violated (the configs are not vacuous).
NotReachedRemoved == ~(Quiet /\ \E d \in Deletes : resp[d] = "ok")
NotReachedRunning == ~(Quiet /\ rec.db /\ rec.running)
NotReachedStopped == ~(Quiet /\ rec.db /\ (rec.stopped \/ rec.killed))
=============================================================================
