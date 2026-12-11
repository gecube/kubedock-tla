#!/bin/sh
# LockLease.tla: every bug config finds its bug, every fix config passes,
# every Reach* config fails (so the passing ones are not vacuous).
set -u
cd "$(dirname "$0")"
fail=0
check() {
  out=$(MODULE=LockLease ./run.sh "cfg/lock/$1.cfg" 2>&1)
  if printf '%s\n' "$out" | grep -q "$2"; then printf 'ok    %s\n' "$1"
  else printf 'FAIL  %s expected: %s\n' "$1" "$2"; fail=1; fi
}
check CutPod        "Invariant NoPodFromLoser is violated"   # main: A keeps serving
check CutServes     "Invariant OneServer is violated"
check CutExit       "No error has been found"                # exit on lost lease
check PauseExit     "Invariant NoPodFromLoser is violated"   # what exit cannot fix
check ReachCut      "Invariant NotReachedTakeover is violated"
check ReachCutExit  "Invariant NotReachedTakeover is violated"
exit $fail
