# Results

Each cell lists the properties TLC finds violated; `ok` = none.
`!reach` = the sanity check failed (the scenario never reaches
its end state, so an `ok` would be vacuous).

## services

| scenario | main | +recheck | +chanmu | +lock | +fresh | +lock+fresh |
|---|---|---|---|---|---|---|
| start+remove | resurrect, leak-removed, running-no-pod | resurrect, leak-removed, running-no-pod | resurrect, leak-removed, running-no-pod | ok | resurrect, leak-removed, running-no-pod | ok |
| start+stop | leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | ok | leak-stopped, running-no-pod | ok |
| start+kill | leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | ok | leak-stopped, running-no-pod | ok |
| start+start | running-no-pod | running-no-pod | running-no-pod | running-no-pod | running-no-pod | ok |
| attach+start | running-no-pod | running-no-pod | running-no-pod | running-no-pod | running-no-pod | ok |
| stop+remove | resurrect | resurrect | resurrect | ok | resurrect | ok |
| kill+remove | resurrect | resurrect | resurrect | ok | resurrect | ok |
| remove+remove | ok | ok | ok | ok | ok | ok |
| attach+stop | panic, running-no-pod | panic, running-no-pod | running-no-pod | running-no-pod | panic | ok |
| attach+remove | panic | panic | ok | ok | panic | ok |
| start;stop | ok | ok | ok | ok | ok | ok |
| stop;start | running-no-pod | running-no-pod | running-no-pod | running-no-pod | ok | ok |
| kill;start | running-no-pod | running-no-pod | running-no-pod | running-no-pod | ok | ok |

## port-forward

| scenario | main | +recheck | +chanmu | +lock | +fresh | +lock+fresh |
|---|---|---|---|---|---|---|
| start+remove | resurrect, leak-removed, running-no-pod | resurrect, leak-removed, running-no-pod | resurrect, leak-removed, running-no-pod | ok | resurrect, leak-removed, running-no-pod | ok |
| start+stop | leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | ok | leak-stopped, running-no-pod | ok |
| start+kill | leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | ok | leak-stopped, running-no-pod | ok |
| start+start | running-no-pod, proxy-unstoppable | running-no-pod, proxy-unstoppable | running-no-pod | running-no-pod | running-no-pod, proxy-unstoppable | ok |
| attach+start | running-no-pod, proxy-unstoppable | running-no-pod, proxy-unstoppable | running-no-pod | running-no-pod | running-no-pod, proxy-unstoppable | ok |
| stop+remove | panic, resurrect | panic, resurrect | resurrect | ok | panic, resurrect | ok |
| kill+remove | panic, resurrect | panic, resurrect | resurrect | ok | panic, resurrect | ok |
| remove+remove | panic | panic | ok | ok | panic | ok |
| attach+stop | panic, running-no-pod | panic, running-no-pod | running-no-pod | running-no-pod | panic | ok |
| attach+remove | panic | panic | ok | ok | panic | ok |
| start;stop | ok | ok | ok | ok | ok | ok |
| stop;start | running-no-pod | running-no-pod | running-no-pod | running-no-pod | ok | ok |
| kill;start | running-no-pod | running-no-pod | running-no-pod | running-no-pod | ok | ok |

## reverse-proxy

| scenario | main | +recheck | +chanmu | +lock | +fresh | +lock+fresh |
|---|---|---|---|---|---|---|
| start+remove | resurrect, leak-removed, running-no-pod, proxy-unstoppable | resurrect, leak-removed, running-no-pod, proxy-unstoppable | resurrect, leak-removed, running-no-pod | ok | resurrect, leak-removed, running-no-pod, proxy-unstoppable | ok |
| start+stop | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod | ok | leak-stopped, running-no-pod, proxy-unstoppable | ok |
| start+kill | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod | ok | leak-stopped, running-no-pod, proxy-unstoppable | ok |
| start+start | running-no-pod, proxy-unstoppable | running-no-pod, proxy-unstoppable | running-no-pod | running-no-pod | running-no-pod, proxy-unstoppable | ok |
| attach+start | running-no-pod, proxy-unstoppable | running-no-pod, proxy-unstoppable | running-no-pod | running-no-pod | running-no-pod, proxy-unstoppable | ok |
| stop+remove | panic, resurrect | panic, resurrect | resurrect | ok | panic, resurrect | ok |
| kill+remove | panic, resurrect | panic, resurrect | resurrect | ok | panic, resurrect | ok |
| remove+remove | panic | panic | ok | ok | panic | ok |
| attach+stop | panic, leak-stopped, running-no-pod | panic, leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | panic | ok |
| attach+remove | panic | panic | ok | ok | panic | ok |
| start;stop | ok | ok | ok | ok | ok | ok |
| stop;start | leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | ok | ok |
| kill;start | leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | leak-stopped, running-no-pod | ok | ok |

## reverse-proxy-2

| scenario | main | +recheck | +chanmu | +lock | +fresh | +lock+fresh |
|---|---|---|---|---|---|---|
| start+remove | resurrect, leak-removed, running-no-pod, proxy-unstoppable | resurrect, leak-removed, running-no-pod, proxy-unstoppable | resurrect, leak-removed, running-no-pod | ok | resurrect, leak-removed, running-no-pod, proxy-unstoppable | ok |
| start+stop | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod | ok | leak-stopped, running-no-pod, proxy-unstoppable | ok |
| start+kill | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod | ok | leak-stopped, running-no-pod, proxy-unstoppable | ok |
| start+start | running-no-pod, proxy-unstoppable | running-no-pod, proxy-unstoppable | running-no-pod | running-no-pod | running-no-pod, proxy-unstoppable | ok |
| attach+start | running-no-pod, proxy-unstoppable | running-no-pod, proxy-unstoppable | running-no-pod | running-no-pod | running-no-pod, proxy-unstoppable | ok |
| stop+remove | panic, resurrect | panic, resurrect | resurrect | ok | panic, resurrect | ok |
| kill+remove | panic, resurrect | panic, resurrect | resurrect | ok | panic, resurrect | ok |
| remove+remove | panic | panic | ok | ok | panic | ok |
| attach+stop | panic, leak-stopped, running-no-pod, proxy-unstoppable | panic, leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod | leak-stopped, running-no-pod | panic, proxy-unstoppable | ok |
| attach+remove | panic | panic | ok | ok | panic | ok |
| start;stop | leak-stopped, proxy-unstoppable | leak-stopped, proxy-unstoppable | ok | ok | leak-stopped, proxy-unstoppable | ok |
| stop;start | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod | leak-stopped, running-no-pod | proxy-unstoppable | ok |
| kill;start | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod, proxy-unstoppable | leak-stopped, running-no-pod | leak-stopped, running-no-pod | proxy-unstoppable | ok |
