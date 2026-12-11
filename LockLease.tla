---------------------------- MODULE LockLease -----------------------------
(***************************************************************************)
(* kubedock --lock: two instances share a namespace; the one holding the  *)
(* kubedock-lock Lease serves the docker API, the other waits.             *)
(*                                                                         *)
(* joyrex2001/kubedock 04043bf, internal/main.go:                          *)
(*   70-88   leaderelection.RunOrDie, LeaseDuration 60 s, RenewDeadline   *)
(*           15 s, RetryPeriod 5 s; OnStartedLeading runs run(ctx, kub)    *)
(*   81-83   OnStoppedLeading only logs "lost lock"                        *)
(*   89      after RunOrDie returns: select {}                             *)
(* internal/server/main.go 45-76: Run starts the gin listeners in          *)
(*   goroutines; on ctx.Done it removes the unix socket and returns; the   *)
(*   TCP listener keeps serving                                            *)
(*                                                                         *)
(* Time is discrete: one tick = one RetryPeriod (5 s), so the lease lasts  *)
(* LeaseTicks = 12 and the renew deadline is DeadlineTicks = 3.  The       *)
(* holder renews every tick while it reaches the API server.  The waiting *)
(* instance takes the lease once LeaseTicks passed since the last renew   *)
(* it saw.  Pauses (MaxPause ticks): the holder process does not run at   *)
(* all (CPU starvation, a stopped container), its timers included.        *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS
    LeaseTicks, DeadlineTicks,
    MaxTime,
    MaxCut,       \* ticks the holder may be cut off from the API server
    MaxPause,     \* ticks the holder process may be paused
    Fix           \* "none" | "exit": OnStoppedLeading stops serving (exits)

VARIABLES
    now,
    renewed,      \* time of the holder's last successful renew
    holder,       \* "A" | "B": who the Lease names
    aServes,      \* A's docker API answers (and may create Pods)
    aLeads,       \* A's leader election loop believes it leads
    bServes,
    cut, paused,  \* ticks used so far
    aCut,         \* A cannot reach the API server now
    aPaused,
    aPod, bPod    \* A or B created a Pod while the other held the Lease

vars == <<now, renewed, holder, aServes, aLeads, bServes, cut, paused,
          aCut, aPaused, aPod, bPod>>

Init ==
    /\ now = 0 /\ renewed = 0 /\ holder = "A"
    /\ aServes = TRUE /\ aLeads = TRUE /\ bServes = FALSE
    /\ cut = 0 /\ paused = 0 /\ aCut = FALSE /\ aPaused = FALSE
    /\ aPod = FALSE /\ bPod = FALSE

\* A renews (RetryPeriod); needs the API server and a running process.
Renew ==
    /\ aLeads /\ ~aCut /\ ~aPaused /\ holder = "A"
    /\ renewed # now
    /\ renewed' = now
    /\ UNCHANGED <<now, holder, aServes, aLeads, bServes, cut, paused,
                   aCut, aPaused, aPod, bPod>>

\* A gives up after RenewDeadline without a renew: OnStoppedLeading.
GiveUp ==
    /\ aLeads /\ ~aPaused
    /\ now - renewed >= DeadlineTicks
    /\ aLeads' = FALSE
    /\ aServes' = IF Fix = "exit" THEN FALSE ELSE aServes
    /\ UNCHANGED <<now, renewed, holder, bServes, cut, paused, aCut,
                   aPaused, aPod, bPod>>

\* B takes the Lease once it expired (B reaches the API server).
Acquire ==
    /\ holder = "A" /\ now - renewed >= LeaseTicks
    /\ holder' = "B" /\ bServes' = TRUE
    /\ UNCHANGED <<now, renewed, aServes, aLeads, cut, paused, aCut,
                   aPaused, aPod, bPod>>

\* A docker client request to A creates a Pod (A must run and reach the
\* API server).
ACreates ==
    /\ aServes /\ ~aPaused /\ ~aCut
    /\ aPod' = (aPod \/ holder # "A")
    /\ UNCHANGED <<now, renewed, holder, aServes, aLeads, bServes, cut,
                   paused, aCut, aPaused, bPod>>

Tick ==
    /\ now < MaxTime
    /\ now' = now + 1
    /\ \/ /\ aCut /\ cut < MaxCut /\ cut' = cut + 1 /\ UNCHANGED aCut
       \/ /\ aCut' = FALSE /\ UNCHANGED cut
       \/ /\ ~aCut /\ cut < MaxCut /\ aCut' = TRUE /\ cut' = cut + 1
    /\ \/ /\ aPaused /\ paused < MaxPause /\ paused' = paused + 1
          /\ UNCHANGED aPaused
       \/ /\ aPaused' = FALSE /\ UNCHANGED paused
       \/ /\ ~aPaused /\ paused < MaxPause /\ aPaused' = TRUE
          /\ paused' = paused + 1
    \* a renew that is due must not be skipped when A can do it
    /\ (aLeads /\ ~aCut /\ ~aPaused /\ holder = "A") => renewed = now
    \* nor a due give-up
    /\ (aLeads /\ ~aPaused) => now - renewed < DeadlineTicks
    /\ UNCHANGED <<renewed, holder, aServes, aLeads, bServes, aPod, bPod>>

Next == Renew \/ GiveUp \/ Acquire \/ ACreates \/ Tick
         \/ (now = MaxTime /\ UNCHANGED vars)

Spec == Init /\ [][Next]_vars

\* --lock: while B holds the namespace, A creates no Pods.
NoPodFromLoser == ~aPod
\* and A's docker API is down once B serves.
OneServer == ~(aServes /\ bServes)

\* sanity: B does take over
NotReachedTakeover == holder = "A"
=============================================================================
