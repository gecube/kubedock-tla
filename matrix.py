#!/usr/bin/env python3
"""Generate the configs of the matrix: scenario x forwarding x fix.

    python3 matrix.py gen      # writes cfg/m/*.cfg and jobs.txt
    ./run-matrix.sh            # runs every job, writes out/*.txt
    python3 matrix.py table    # results.md from out/

One TLC run per (config, invariant), so that each cell lists every
invariant the config breaks, each with its own shortest trace.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).parent
CFG = ROOT / "cfg" / "m"
OUT = ROOT / "out"

# Requests that reach kubedock at the same time, for one container.
SCENARIOS = {
    # a client gives up on a slow start and removes the container
    "start+remove": dict(Starts=["s1"], Deletes=["d1"]),
    "start+stop": dict(Starts=["s1"], Stops=["t1"]),
    "start+kill": dict(Starts=["s1"], Kills=["k1"]),
    # two starts: docker run (attach, then start), testcontainers-dotnet
    # copying several files before the start (#140, PUT archive starts the
    # container when --pre-archive is off)
    "start+start": dict(Starts=["s1", "s2"]),
    "attach+start": dict(Starts=["s1"], Attaches=["a1"]),
    # a running container
    "stop+remove": dict(Stops=["t1"], Deletes=["d1"], InitRunning=True),
    "kill+remove": dict(Kills=["k1"], Deletes=["d1"], InitRunning=True),
    "remove+remove": dict(Deletes=["d1", "d2"], InitRunning=True),
    "attach+stop": dict(Attaches=["a1"], Stops=["t1"], InitRunning=True),
    "attach+remove": dict(Attaches=["a1"], Deletes=["d1"], InitRunning=True),
    # sequential requests, no overlap
    "start;stop": dict(Starts=["s1"], Stops=["t1"], Order="starts-first"),
    # stop a running container, then start it again (testcontainers-go
    # Container.Stop then Container.Start)
    "stop;start": dict(Stops=["t1"], Starts=["s1"], InitRunning=True,
                       Order="stops-first"),
    "kill;start": dict(Kills=["k1"], Starts=["s1"], InitRunning=True,
                       Order="stops-first"),
}

FORWARDS = {
    "services": dict(Forward="none", Ports=1),
    "port-forward": dict(Forward="portforward", Ports=1),
    "reverse-proxy": dict(Forward="reverseproxy", Ports=1),
    "reverse-proxy-2": dict(Forward="reverseproxy", Ports=2),
}

FIXES = {
    "main": dict(Fix="none"),
    "+recheck": dict(Fix="recheck"),
    "+chanmu": dict(Fix="chanmu"),
    "+lock": dict(Fix="lock"),
    "+fresh": dict(Fix="none", FixFresh=True),
    "+lock+fresh": dict(Fix="lock", FixFresh=True),
}

INVARIANTS = [
    "NoPanic",
    "RemovedStaysRemoved",
    "NothingLeftWhenRemoved",
    "NothingLeftWhenStopped",
    "PodWhenRunning",
    "ProxiesStoppable",
]

DEFAULTS = dict(Starts=[], Stops=[], Kills=[], Deletes=[], Attaches=[],
                InitRunning=False, Services=True, StartTimeout=True,
                Order="any", FixFresh=False)


def val(v):
    if isinstance(v, bool):
        return "TRUE" if v else "FALSE"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, list):
        return "{" + ", ".join(f'"{x}"' for x in v) + "}"
    return f'"{v}"'


def slug(*parts):
    return "__".join(re.sub(r"[^A-Za-z0-9+-]", "_", p) for p in parts)


def cells():
    for s, sv in SCENARIOS.items():
        for f, fv in FORWARDS.items():
            for x, xv in FIXES.items():
                yield s, f, x, {**DEFAULTS, **sv, **fv, **xv}


def gen():
    CFG.mkdir(parents=True, exist_ok=True)
    for p in CFG.glob("*.cfg"):
        p.unlink()
    jobs = []
    for s, f, x, c in cells():
        body = "SPECIFICATION Spec\nCONSTANTS\n" + "".join(
            f"    {k} = {val(v)}\n" for k, v in c.items())
        for inv in INVARIANTS + ["Reach"]:
            name = slug(s, f, x, inv)
            if inv == "Reach":
                # sanity: the scenario does reach its end states
                if c["Deletes"]:
                    goal = "NotReachedRemoved"
                elif c["Order"] == "starts-first" or not c["Starts"]:
                    goal = "NotReachedStopped"
                else:
                    goal = "NotReachedRunning"
                text = body + f"INVARIANTS TypeOK {goal}\n"
            else:
                text = body + f"INVARIANTS TypeOK {inv}\n"
            (CFG / f"{name}.cfg").write_text(text)
            jobs.append(name)
    (ROOT / "jobs.txt").write_text("\n".join(jobs) + "\n")
    print(f"{len(jobs)} jobs")


def verdict(name):
    p = OUT / f"{name}.txt"
    if not p.exists():
        return "?"
    t = p.read_text()
    m = re.search(r"Invariant (\w+) is violated", t)
    if m:
        return "VIOL"
    if "Deadlock reached" in t:
        return "DEADLOCK"
    if "No error has been found" in t:
        return "ok"
    return "ERR"


SHORT = {
    "NoPanic": "panic",
    "RemovedStaysRemoved": "resurrect",
    "NothingLeftWhenRemoved": "leak-removed",
    "NothingLeftWhenStopped": "leak-stopped",
    "PodWhenRunning": "running-no-pod",
    "ProxiesStoppable": "proxy-unstoppable",
}


def table():
    lines = ["# Results", "",
             "Each cell lists the properties TLC finds violated; `ok` = none.",
             "`!reach` = the sanity check failed (the scenario never reaches",
             "its end state, so an `ok` would be vacuous).", ""]
    fixes = list(FIXES)
    for f in FORWARDS:
        lines += [f"## {f}", "",
                  "| scenario | " + " | ".join(fixes) + " |",
                  "|---|" + "---|" * len(fixes)]
        for s in SCENARIOS:
            row = []
            for x in fixes:
                bad = []
                for inv in INVARIANTS:
                    v = verdict(slug(s, f, x, inv))
                    if v == "VIOL":
                        bad.append(SHORT[inv])
                    elif v != "ok":
                        bad.append(f"{SHORT[inv]}:{v}")
                r = verdict(slug(s, f, x, "Reach"))
                if r != "VIOL":
                    bad.append(f"!reach:{r}")
                row.append(", ".join(bad) or "ok")
            lines.append(f"| {s} | " + " | ".join(row) + " |")
        lines.append("")
    (ROOT / "results.md").write_text("\n".join(lines))
    print("\n".join(lines))


if __name__ == "__main__":
    {"gen": gen, "table": table}[sys.argv[1]]()
