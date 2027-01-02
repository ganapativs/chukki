#!/usr/bin/env python3
"""Reads what Debug Mode wrote (Sources/Perf.swift) and says what was slow, where and beside what.

scripts/perf.py                  the last 60 minutes
scripts/perf.py --last 1d        the last day (30m, 6h, 7d)
scripts/perf.py --at 10:28       two minutes around that time today, row by row
scripts/perf.py --dir <folder>   other files
Rows of different versions of the app are counted apart, so a new build can be held against the one before.
"""
import argparse
import collections
import datetime
import glob
import json
import os
import sys


def rows(folder, since, until):
    for path in sorted(glob.glob(os.path.join(folder, "perf-*.jsonl"))):
        if os.path.getmtime(path) < since:
            continue
        build = "?"
        with open(path, errors="replace") as f:
            for line in f:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue  # the last line of a run that was cut off
                if r.get("k") == "run":
                    build = f"{r.get('version')} ({r.get('build')})"
                if since <= r.get("t", 0) <= until:
                    r["who"] = build
                    yield r


def part(values, p):
    v = sorted(values)
    return v[min(len(v) - 1, int(len(v) * p))] if v else 0


def spread(values):
    return f"middle {part(values, 0.5):.1f}, 95% under {part(values, 0.95):.1f}, worst {max(values):.1f} ms" if values else "none"


def clock(t):
    return datetime.datetime.fromtimestamp(t).strftime("%H:%M:%S")


def frames(rs, key):
    """Late frames of all moves or swipes: over one and a half frames of the screen. Not glassLost: Metal says of some
    pictures at both ends that they never came, and there is no gap. A gap of 250 ms or more is the dot standing still,
    not a frame: those are counted apart (still), so a real freeze is still seen."""
    n = late = still = 0
    worst = 0
    for r in rs:
        period = 1000 / (r.get("hz") or 120)
        g = r.get(key) or []
        still += sum(x >= 250 for x in g)
        g = [x for x in g if x < 250]
        n += len(g)
        late += sum(x > period * 1.5 for x in g)
        worst = max([worst, *g])
    return n, late, worst, still


def report(who, rs):
    kinds = collections.defaultdict(list)
    for r in rs:
        kinds[r["k"]].append(r)
    sec, sys_ = kinds["sec"], kinds["sys"]
    print(f"\n== {who}: {clock(rs[0]['t'])} to {clock(rs[-1]['t'])}, {len(sec)} s recorded")

    for name, some in [("swipes between desktops", kinds["swipe"])] + [
        (w + "s", [m for m in kinds["move"] if m["what"] == w]) for w in ("flight", "pan", "drag", "resize", "seam")
    ]:
        if not some:
            continue
        n, late, worst, still = frames(some, "glass")
        line = f"{name}: {len(some)}"
        if n:
            line += f", on the glass {late} of {n} frames late ({100 * late / n:.1f}%), worst {worst:.0f} ms"
        if still:
            line += f", the dot stood still {still} times (250 ms or more, not counted)"
        g = [x for m in some for x in m.get("gaps", [])]
        if g:
            line += f"; here {spread(g)}, own work at most {max(m.get('work', 0) for m in some):.1f}, commit {max(m.get('commit', 0) for m in some):.1f}"
        cpu = [m["serverCpu"] for m in some if "serverCpu" in m]
        if cpu:
            line += f"; window server {part(cpu, 0.5):.0f}% of a core"
        print(line)

    for via, what in (("metal", "on the glass"), ("layer", "committed, one or two frames before the glass")):
        k = [r for r in kinds["key"] if r["via"] == via]
        if k:
            print(f"typing, {via}: {len(k)} keys; picture here {spread([r['came'] for r in k])}; {what} {spread([r['shown'] for r in k])}")

    late = kinds["late"]
    if late:
        by = collections.Counter(r["doing"] for r in late)
        own = sum(r["work"] > 6 for r in late)
        held = sum(r["commit"] > 6 and r["work"] <= 6 for r in late)
        print(
            f"late frames of the canvas: {len(late)} ({', '.join(f'{k} {n}' for k, n in by.most_common())});"
            f" own work {own}, commit held up {held}, neither (the Mac was late) {len(late) - own - held}"
        )
    for k, name in (("slow", "slow work on the main thread"), ("stall", "main thread stood still")):
        if kinds[k]:
            c = collections.defaultdict(list)
            for r in kinds[k]:
                c[r.get("what", "")].append(r["ms"])
            top = sorted(c.items(), key=lambda x: -sum(x[1]))[:6]
            print(f"{name}: " + "; ".join(f"{w or 'over 50 ms'} {len(v)} times, worst {max(v):.0f} ms" for w, v in top))

    tiles = collections.defaultdict(list)
    for s in sec:
        for t in s.get("tiles", ()):
            tiles[t["id"]].append(t)
    for i, ts in sorted(tiles.items(), key=lambda x: -sum(t.get("pics", 0) for t in x[1]))[:8]:
        live = [t for t in ts if t.get("pics", 0) > 0]
        if not live:
            continue
        # a quarter of a second is a page that stood still, not a late picture
        g = [x for t in live if t.get("fast") and t.get("pics", 0) > 60 for x in t.get("gaps", ()) if x < 250]
        lag = [t["lag"] for t in live if t.get("lagMost", 0) > 0 or t.get("lag", -1) != -1]
        print(
            f"window {i} ({ts[-1].get('app') or '?'}): live {len(live)} s, {part([t.get('pics', 0) for t in live], 0.5)} pictures/s,"
            f" not sent {sum(t.get('notSent', 0) for t in live)}, replaced {sum(t.get('replaced', 0) for t in live)}"
            + (f"; while it moved: {spread(g)}" if g else "")
            + (f"; from its display to here {part(lag, 0.5):.1f} ms" if lag else "")
        )

    if sys_:
        col = lambda k: [r[k] for r in sys_ if k in r]
        srv = [r["server"] for r in sys_ if "server" in r]
        app = [r["app"] for r in sys_ if "app" in r]
        print(
            f"the Mac: CPU {part(col('cpu'), 0.5):.0f}% (95% under {part(col('cpu'), 0.95):.0f}), GPU {part(col('gpu'), 0.5)}%"
            f" (95% under {part(col('gpu'), 0.95)}), memory pressure up to {max(col('memPressure') or [0])}, swap {max(col('swapMB') or [0])} MB,"
            f" heat {', '.join(sorted(set(col('thermal'))))}"
        )
        for name, v in (("window server", srv), ("Chukki", app)):
            if v:
                print(f"{name}: CPU {part([x['cpu'] for x in v], 0.5):.0f}% of a core (95% under {part([x['cpu'] for x in v], 0.95):.0f}), {max(x['mb'] for x in v)} MB at most")
        top = collections.Counter()
        for r in sys_:
            for p in r.get("top", []):
                top[p["name"]] += p["cpu"] / len(sys_)
        print("busiest: " + ", ".join(f"{n} {c:.0f}%" for n, c in top.most_common(8)))
        # was the Mac busy when frames were late?
        bad = {int(r["t"]) for r in late}
        a = [r["cpu"] for r in sys_ if "cpu" in r and any(int(r["t"]) - d in bad for d in range(3))]
        b = [r["cpu"] for r in sys_ if "cpu" in r and not any(int(r["t"]) - d in bad for d in range(3))]
        if a and b:
            print(f"CPU of the Mac beside late frames {part(a, 0.5):.0f}%, else {part(b, 0.5):.0f}%")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--last", default="60m")
    p.add_argument("--at")
    p.add_argument("--dir", default=os.path.expanduser("~/Library/Logs/Chukki/perf"))
    a = p.parse_args()
    now = datetime.datetime.now()
    if a.at:
        h, m = map(int, a.at.split(":")[:2])
        mid = now.replace(hour=h, minute=m, second=0).timestamp()
        for r in rows(a.dir, mid - 60, mid + 60):
            r.pop("who")
            t, k = r.pop("t"), r.pop("k")
            print(clock(t), k, json.dumps(r)[:400])
        return
    since = now.timestamp() - float(a.last[:-1]) * {"m": 60, "h": 3600, "d": 86400}[a.last[-1]]
    groups = collections.OrderedDict()
    for r in rows(a.dir, since, now.timestamp() + 1):
        groups.setdefault(r["who"], []).append(r)
    if not groups:
        sys.exit("No rows. Turn on Settings > General > Debug Mode, or look further back with --last 1d.")
    for who, rs in groups.items():
        report(who, rs)


if __name__ == "__main__":
    main()
