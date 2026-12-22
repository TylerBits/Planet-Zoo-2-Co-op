#!/usr/bin/env python3
"""Summarise SEATTRACE rows (plan seat_trace_career / seat_film_career, AVA-07) into ~30 lines.

Row: SEATTRACE who kind sess t phase clip fwd side up yawErr hipUp popRoot popHip slot
     (cm / deg, in the seat slot's frame; pop* = largest one-frame move in that 250 ms window minus the
     window's mean move, so steady walking is ~0 at any frame rate)

Per (who, kind): enter / exit time, seated pose, pops (one-frame jump > 8 cm), lowest hip per phase, and for own /
friend the difference to the NPC median on the same seat kind. NPC sessions count only if the NPC really sat
(Lua marks rows "still": near the slot, not moving for 0.5 s); their phase comes from movement, there is no NPC clip API.

  python tools/seat_trace.py <diag.log>                 summary
  python tools/seat_trace.py <diag.log> --raw own bench  rows of that subject
"""
from __future__ import annotations

import argparse
import re
import statistics
import sys
from collections import defaultdict
from pathlib import Path

ROW = re.compile(r"SEATTRACE (\S+) (\S+) (\d+) ([\d.]+) (\S+) (\S+) (-?\d+) (-?\d+) (-?\d+) (-?\d+) (\S+) (\d+) (\d+) (\S+)")
POP_CM = 8


def parse(text: str) -> list[dict]:
    rows = []
    for m in ROW.finditer(text):
        who, kind, sess, t, phase, clip, fwd, side, up, yaw, hip, mroot, mhip, slot = m.groups()
        rows.append({"who": who, "kind": kind, "sess": int(sess), "t": float(t), "phase": phase, "clip": clip,
                     "fwd": int(fwd), "side": int(side), "up": int(up), "yaw": int(yaw),
                     "hip": None if hip == "na" else int(hip), "root": int(mroot), "hipstep": int(mhip), "slot": slot})
    return rows


def npc_segments(rows: list[dict]) -> tuple[int, int] | None:
    """Index range of the first run of "still" rows (Lua: near the slot, not moving for 0.5 s), or None."""
    start = next((i for i, r in enumerate(rows) if r["phase"] == "still"), None)
    if start is None:
        return None
    end = start
    while end + 1 < len(rows) and rows[end + 1]["phase"] == "still":
        end += 1
    return start, end


def session_stats(who: str, rows: list[dict]) -> dict | None:
    if who == "npc":
        seg = npc_segments(rows)
        if seg is None:
            return None
        s0, s1 = seg
        first_near = next((i for i, r in enumerate(rows) if r["phase"] in ("near", "still")), s0)
        seated = rows[s0:s1 + 1]
        enter = rows[s0]["t"] - rows[first_near]["t"] if first_near < s0 else None
        after = next((r for r in rows[s1 + 1:] if r["phase"] == "walk"), None)
        exit_t = after["t"] - rows[s1]["t"] if after else None
        phase_of = lambda i: "enter" if i < s0 else ("seated" if i <= s1 else "exit")  # noqa: E731
    else:
        seated = [r for r in rows if r["phase"] == "seated"]
        if not seated:
            return None
        t_in = next((r["t"] for r in rows if r["phase"] == "entering"), None)
        t_seat = seated[0]["t"]
        t_out = next((r["t"] for r in rows if r["phase"] == "exiting"), None)
        t_free = next((r["t"] for r in rows if r["phase"] == "free" and t_out is not None and r["t"] > t_out), None)
        enter = t_seat - t_in if t_in is not None else None
        exit_t = t_free - t_out if t_out is not None and t_free is not None else None
        names = {"approaching": "walk", "entering": "enter", "seated": "seated", "exiting": "exit", "free": "free"}
        phase_of = lambda i: names.get(rows[i]["phase"], rows[i]["phase"])  # noqa: E731
    med = lambda k: statistics.median(v for v in (r[k] for r in seated) if v is not None) if any(r[k] is not None for r in seated) else None  # noqa: E731
    pops = [(r["t"], phase_of(i), r["root"], r["hipstep"]) for i, r in enumerate(rows)
            if r["root"] > POP_CM or r["hipstep"] > POP_CM]
    low_hip: dict[str, int] = {}
    for i, r in enumerate(rows):
        if r["hip"] is not None:
            p = phase_of(i)
            low_hip[p] = min(low_hip.get(p, 999), r["hip"])
    return {"enter": enter, "exit": exit_t, "fwd": med("fwd"), "side": med("side"), "up": med("up"),
            "yaw": med("yaw"), "hip": med("hip"), "pops": pops, "low_hip": low_hip}


def fmt(v, unit: str = "") -> str:
    if v is None:
        return "?"
    return f"{v:.2f}{unit}" if isinstance(v, float) and unit == "s" else f"{v:g}{unit}"


def summarise(rows: list[dict]) -> list[str]:
    sessions: dict[tuple, list[dict]] = defaultdict(list)
    for r in rows:
        sessions[(r["who"], r["kind"], r["sess"])].append(r)
    groups: dict[tuple, list[dict]] = defaultdict(list)
    skipped = 0
    for (who, kind, _sess), srows in sessions.items():
        st = session_stats(who, srows)
        if st is None:
            skipped += 1
        else:
            groups[(who, kind)].append(st)

    def agg(sts: list[dict], k: str):
        vals = [s[k] for s in sts if s[k] is not None]
        return statistics.median(vals) if vals else None

    out = [f"seat_trace: {len(rows)} rows, {len(sessions)} sessions ({skipped} without a seated part: NPCs walking past)",
           "units cm / deg / s, slot frame: fwd + = out of the seat, up = root over seat, hip = hips joint over seat"]
    order = {"npc": 0, "own": 1, "friend": 2}
    for (who, kind) in sorted(groups, key=lambda g: (g[1], order.get(g[0], 9))):
        sts = groups[(who, kind)]
        a = {k: agg(sts, k) for k in ("enter", "exit", "fwd", "side", "up", "yaw", "hip")}
        out.append(f"[{who} {kind}] n={len(sts)} enter={fmt(a['enter'], 's')} exit={fmt(a['exit'], 's')} "
                   f"seated fwd={fmt(a['fwd'])} side={fmt(a['side'])} up={fmt(a['up'])} yaw={fmt(a['yaw'])} hip={fmt(a['hip'])}")
        pops = [p for s in sts for p in s["pops"]]
        if pops:
            shown = ", ".join(f"{t:.2f}s {ph} root={r} hip={h}" for t, ph, r, h in pops[:4])
            out.append(f"  pops>{POP_CM}cm: {len(pops)} ({shown}{', ...' if len(pops) > 4 else ''})")
        low: dict[str, int] = {}
        for s in sts:
            for p, v in s["low_hip"].items():
                low[p] = min(low.get(p, 999), v)
        if low:
            out.append("  lowest hip: " + " ".join(f"{p}={v}" for p, v in sorted(low.items())))
        ref = groups.get(("npc", kind))
        if who != "npc" and ref:
            r = {k: agg(ref, k) for k in ("enter", "exit", "fwd", "up", "hip")}
            d = lambda k: None if a[k] is None or r[k] is None else round(a[k] - r[k], 2)  # noqa: E731
            clip = "" if a["hip"] is None or r["hip"] is None or a["hip"] >= r["hip"] - 3 else "  CLIPS (hip > 3 cm under NPC)"
            out.append(f"  vs npc: fwd={fmt(d('fwd'))} up={fmt(d('up'))} hip={fmt(d('hip'))} "
                       f"enter={fmt(d('enter'), 's')} exit={fmt(d('exit'), 's')}{clip}")
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("log", type=Path)
    ap.add_argument("--raw", nargs=2, metavar=("WHO", "KIND"))
    args = ap.parse_args()
    rows = parse(args.log.read_text(encoding="utf-8", errors="replace"))
    if not rows:
        print("seat_trace: no SEATTRACE rows")
        return 1
    if args.raw:
        for r in rows:
            if r["who"] == args.raw[0] and r["kind"] == args.raw[1]:
                print(" ".join(str(r[k]) for k in ("sess", "t", "phase", "clip", "fwd", "side", "up", "yaw", "hip", "root", "hipstep", "slot")))
        return 0
    print("\n".join(summarise(rows)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
