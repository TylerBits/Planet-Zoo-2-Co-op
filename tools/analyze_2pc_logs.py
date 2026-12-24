#!/usr/bin/env python3
"""Merge a 2-PC session's two diag.log files into one timeline for the open 2-PC bugs.

  python tools/analyze_2pc_logs.py --host host_diag.log --guest guest_diag.log [--topic physics|vehicles|outposts|all]
                                   [--offset-ms N] [--anchor REGEX] [--context-s S] [--summary-only]

diag.log lines are "<GetTickCount ms> <TAG> <text>". Each PC counts from its own boot, so the guest's ticks are shifted
onto the host's clock: by --offset-ms (guest + offset = host) when given, else by the "clock: room=<hash> utc=<time>"
lines of a room both logs share, made exact by packets found in both mod histories ("trace @<ms> tx/rx ..."), else
(older logs) by the first line matching --anchor on each side (default: the bridge's first "connected=true" event, which both sides log within one round trip of each
other). Topics:
  physics   [PhysicsSync] claims, lease grant/refuse/granted/released/expire, re-seats, slot ids (PHY-01)
  vehicles  vehicle enter/exit/seat swap/driver rigs/ownership (VEH-01, VEH-03)
  outposts  bMultipleOutposts / ResearchOutpost refusals plus the remote-build lines around them
Lines worth a look (refused, expired, aborted, timed out, failed, ...) are marked "!".
"""
from __future__ import annotations

import argparse
import dataclasses
import datetime
import pathlib
import re
import statistics
import sys

LINE_RE = re.compile(r"^﻿?(\d+)\s+([A-Z]+)\s+(.*)$")
DEFAULT_ANCHOR = r"connected=true"
TRACE_RE = re.compile(r"^trace @(\d+) (.*)$")
CLOCK_RE = re.compile(r"^clock: room=([0-9A-Fa-f]+) utc=(\S+)Z$")
PACKET_RE = re.compile(r"^trace @\d+ (tx|rx) (0x\w+)(?: from=\d+)? (k=\S+ op=\S+ q=\d+)")
PACKET_WINDOW_MS = 30_000  # PC clocks are rarely further apart than this

TOPICS: dict[str, re.Pattern[str]] = {
    "physics": re.compile(r"\[PhysicsSync\]"),
    "vehicles": re.compile(r"lua: vehicles: |vehicle_patch:"),
    "outposts": re.compile(r"bMultipleOutposts|ResearchOutpost|multiple outposts", re.I),
}
CONTEXT_RE = re.compile(r"lua: build sync: ")  # remote-build lines shown around an outpost hit
ALERT_RE = re.compile(r"refuse|expire|abort|timed out|time out|timeout|fail|error|waits|teleport|removed|ignored",
                      re.I)

# (topic, counter name, pattern) for the per-side summary.
COUNTERS: list[tuple[str, str, re.Pattern[str]]] = [
    ("physics", "claims sent", re.compile(r"\[PhysicsSync\] claim sent")),
    ("physics", "lease grant", re.compile(r"\[PhysicsSync\] lease grant ")),
    ("physics", "lease refuse", re.compile(r"\[PhysicsSync\] lease refuse ")),
    ("physics", "lease granted", re.compile(r"\[PhysicsSync\] lease granted ")),
    ("physics", "lease released", re.compile(r"\[PhysicsSync\] lease released ")),
    ("physics", "lease expire", re.compile(r"\[PhysicsSync\] lease expire ")),
    ("physics", "re-seat start", re.compile(r"\[PhysicsSync\] re-seat h=\S+ \S+ -> ")),
    ("physics", "re-seat done", re.compile(r"\[PhysicsSync\] re-seat h=\S+ done")),
    ("physics", "re-seat aborted", re.compile(r"\[PhysicsSync\] re-seat h=\S+ aborted")),
    ("vehicles", "entered", re.compile(r"vehicles: entered vehicle")),
    ("vehicles", "friend entered", re.compile(r"vehicles: friend entered vehicle")),
    ("vehicles", "friend exited", re.compile(r"vehicles: friend exited vehicle")),
    ("vehicles", "seat swaps", re.compile(r"vehicles: swapped seat")),
    ("vehicles", "driver rig problems", re.compile(r"vehicles: .*(rig build|holder spawn failed|returned no avatar|"
                                                    r"avatar build (timed out|error))")),
    ("outposts", "refusals", re.compile(r"refused.*(bMultipleOutposts|ResearchOutpost)|"
                                        r"(bMultipleOutposts|ResearchOutpost).*refused")),
    ("outposts", "patch enabled", re.compile(r"multiple outposts enabled|bMultipleOutposts cleared")),
]
SLOT_RE = re.compile(r"\bslot=(\d+)")


@dataclasses.dataclass
class Line:
    side: str  # "HOST" / "GUEST"
    no: int    # 1-based line number in its file
    tick: int  # own PC's ms
    tag: str
    text: str
    at: int = 0  # on the host's clock


def parse(text: str, side: str) -> list[Line]:
    """Lines without a tick (wrapped output) are appended to the line before."""
    out: list[Line] = []
    for no, raw in enumerate(text.splitlines(), 1):
        m = LINE_RE.match(raw.rstrip("\r"))
        if m:
            text = m.group(3).strip()
            past = TRACE_RE.match(text)  # written with a report, happened earlier
            out.append(Line(side, no, int(past.group(1) if past else m.group(1)), m.group(2), text))
        elif out and raw.strip():
            out[-1].text += " " + raw.strip()
    return out


def read_log(path: pathlib.Path, side: str) -> list[Line]:
    return parse(path.read_text(encoding="utf-8-sig", errors="replace"), side)


def find_anchor(lines: list[Line], anchor: re.Pattern[str]) -> Line | None:
    return next((ln for ln in lines if anchor.search(ln.text)), None)


def clocks(lines: list[Line]) -> dict[str, int]:
    """room -> (UTC ms - own tick), from the last clock line of each room."""
    out = {}
    for ln in lines:
        m = CLOCK_RE.match(ln.text)
        if m:
            when = datetime.datetime.fromisoformat(m.group(2)).replace(tzinfo=datetime.timezone.utc)
            out[m.group(1)] = round(when.timestamp() * 1000) - ln.tick
    return out


def clock_offset(host: list[Line], guest: list[Line]) -> tuple[int, str] | None:
    h, g = clocks(host), clocks(guest)
    room = next((r for r in reversed(h) if r in g), None)
    if room is None:
        return None
    rough = g[room] - h[room]
    # The same packet in both histories: sent here, received there. Both directions together cancel the travel time.
    seen: dict[tuple, dict[str, int]] = {}
    for side, lines in (("h", host), ("g", guest)):
        for ln in lines:
            m = PACKET_RE.match(ln.text)
            if m:
                sender = side if m.group(1) == "tx" else ("g" if side == "h" else "h")
                seen.setdefault((sender, m.group(2), m.group(3)), {})[side] = ln.tick
    gaps = {who: [t["h"] - t["g"] for (sender, *_), t in seen.items() if sender == who and len(t) == 2
                  and abs(t["h"] - t["g"] - rough) <= PACKET_WINDOW_MS] for who in "hg"}
    mids = [statistics.median(v) for v in gaps.values() if v]
    if not mids:
        return rough, f"room {room}, PC clocks (may be off by a second or so)"
    return round(sum(mids) / len(mids)), f"room {room}, {sum(map(len, gaps.values()))} shared packets"


def align(host: list[Line], guest: list[Line], offset_ms: int | None, anchor: re.Pattern[str]) -> tuple[int, str]:
    """Sets .at on every line; returns (guest offset ms, how it was found)."""
    if offset_ms is not None:
        how = f"--offset-ms {offset_ms}"
    elif (found := clock_offset(host, guest)) is not None:
        offset_ms, how = found
    else:
        ha, ga = find_anchor(host, anchor), find_anchor(guest, anchor)
        if ha is not None and ga is not None:
            offset_ms = ha.tick - ga.tick
            how = f"anchor /{anchor.pattern}/: host line {ha.no}, guest line {ga.no}"
        else:
            offset_ms = 0
            how = f"NOT ALIGNED: /{anchor.pattern}/ missing on {'host' if ha is None else 'guest'}; pass --offset-ms"
    for ln in host:
        ln.at = ln.tick
    for ln in guest:
        ln.at = ln.tick + offset_ms
    return offset_ms, how


def topics_of(ln: Line) -> list[str]:
    return [name for name, rx in TOPICS.items() if rx.search(ln.text)]


def select(merged: list[Line], wanted: list[str], context_ms: int) -> list[tuple[Line, str, bool]]:
    """(line, topic label, is context) for the timeline; outpost hits pull in nearby remote-build lines."""
    picked: dict[int, tuple[Line, str, bool]] = {}
    hits_at: list[int] = []
    for i, ln in enumerate(merged):
        mine = [t for t in topics_of(ln) if t in wanted]
        if mine:
            picked[i] = (ln, ",".join(mine), False)
            if "outposts" in mine and ALERT_RE.search(ln.text):
                hits_at.append(ln.at)
    if hits_at:
        for i, ln in enumerate(merged):
            if i not in picked and CONTEXT_RE.search(ln.text) and any(abs(ln.at - t) <= context_ms for t in hits_at):
                picked[i] = (ln, "ctx", True)
    return [picked[i] for i in sorted(picked)]


def summarize(lines: list[Line], wanted: list[str]) -> list[str]:
    out = []
    for topic in wanted:
        for side in ("HOST", "GUEST"):
            mine = [ln for ln in lines if ln.side == side]
            counts = [f"{name}={sum(1 for ln in mine if rx.search(ln.text))}" for t, name, rx in COUNTERS if t == topic]
            extra = ""
            if topic == "physics":
                slots = sorted({int(s) for ln in mine if TOPICS["physics"].search(ln.text) for s in SLOT_RE.findall(ln.text)})
                extra = " slots=" + (",".join(map(str, slots)) or "-")
            out.append(f"{topic:<9} {side:<5} " + " ".join(counts) + extra)
    return out


def render(host: list[Line], guest: list[Line], topic: str, context_s: float, offset_info: tuple[int, str],
           summary_only: bool = False) -> str:
    wanted = list(TOPICS) if topic == "all" else [topic]
    merged = sorted(host + guest, key=lambda ln: (ln.at, ln.side != "HOST", ln.no))
    rows = select(merged, wanted, int(context_s * 1000))
    offset_ms, how = offset_info
    t0 = rows[0][0].at if rows else 0
    out = [f"host {len(host)} lines, guest {len(guest)} lines; guest offset {offset_ms:+d} ms ({how})",
           f"topic {topic}: {len(rows)} timeline lines, t=0 at the first one", ""]
    out += summarize(host + guest, wanted)
    if not summary_only:
        out += ["", "   +t(s)    side  topic     line   text"]
        for ln, label, ctx in rows:
            mark = "!" if ALERT_RE.search(ln.text) and not ctx else " "
            text = re.sub(r"^lua: ", "", ln.text)
            out.append(f"{mark} {(ln.at - t0) / 1000:8.3f}  {ln.side:<5} {label:<9} {ln.no:>6}  {text}")
    return "\n".join(out)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--host", required=True, type=pathlib.Path, help="the host's diag.log")
    ap.add_argument("--guest", required=True, type=pathlib.Path, help="the guest's diag.log")
    ap.add_argument("--topic", choices=["physics", "vehicles", "outposts", "all"], default="all")
    ap.add_argument("--offset-ms", type=int, default=None, help="guest tick + this = host tick (skips the anchor)")
    ap.add_argument("--anchor", default=DEFAULT_ANCHOR, help=f"regex logged on both PCs at one moment ({DEFAULT_ANCHOR})")
    ap.add_argument("--context-s", type=float, default=3.0, help="remote-build lines kept around an outpost refusal")
    ap.add_argument("--summary-only", action="store_true", help="counts only, no timeline")
    args = ap.parse_args(argv)
    for p in (args.host, args.guest):
        if not p.is_file():
            print(f"not a file: {p}", file=sys.stderr)
            return 2
    host, guest = read_log(args.host, "HOST"), read_log(args.guest, "GUEST")
    info = align(host, guest, args.offset_ms, re.compile(args.anchor))
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    print(render(host, guest, args.topic, args.context_s, info, args.summary_only))
    return 0


if __name__ == "__main__":
    sys.exit(main())
