#!/usr/bin/env python3
"""Offline tests for tools/analyze_2pc_logs.py on synthetic host/guest diag.log snippets."""
from __future__ import annotations

import contextlib
import io
import pathlib
import re
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import analyze_2pc_logs as a  # noqa: E402

# Host booted ~1000 s before the guest's PC: host tick = guest tick + 1_000_000 (anchors 5_000_000 vs 4_000_100;
# the guest saw the connection 100 ms after the host, so the measured offset is 999_900).
HOST = """﻿5000000 LOG  lua: event joined -> role=host connected=true
5000200 LOG  vehicle_patch: multiple outposts enabled
5001000 LOG  lua: [PhysicsSync] lease grant h=7 slot=1 seq=3 (owner 0 -> 1)
5001500 LOG  lua: [PhysicsSync] lease expire h=7 slot=1 seq=3
5002000 LOG  lua: vehicles: friend entered vehicle V1 seat 2
5003000 LOG  lua: build sync: remote part FAC_Wild_ResearchOutpost refused by the active editor
5003050 LOG  lua: build sync: remote change refused by the editor, reasons: bMultipleOutposts
5003900 LOG  lua: build sync: undo history cleared (remote action applied)
5020000 LOG  lua: build sync: undo history cleared (remote action applied)
5004000 LOG  lua: vehicles: friend exited vehicle
5005000 LOG  lua: alive: role=host
"""
GUEST = """4000100 LOG  lua: event players -> role=client connected=true
4000900 LOG  lua: [PhysicsSync] claim sent h=7 slot=1 seq=3
4001200 LOG  lua: [PhysicsSync] lease granted h=7 slot=1 seq=3
4001300 LOG  lua: [PhysicsSync] re-seat h=7 25357 -> 25370
4001400 LOG  lua: [PhysicsSync] re-seat h=7 waits: walker on old body 25357
4001800 LOG  lua: [PhysicsSync] re-seat h=7 aborted after 2.0s: walker stays on 25357, dropped 25370
4001950 LOG  lua: vehicles: entered vehicle 12 (V1) in seat 2
  (wrapped continuation)
4002500 LOG  lua: vehicles: swapped seat 2 -> 3 (Rear left)
4002600 LOG  lua: vehicles: friend driver rig build timed out
"""


def run(args: list[str]) -> str:
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        assert a.main(args) == 0
    return buf.getvalue()


def timeline(out: str) -> list[str]:
    return [ln for ln in out.splitlines() if re.match(r"^[! ] +-?\d+\.\d{3}  ", ln)]


def main() -> int:
    host, guest = a.parse(HOST, "HOST"), a.parse(GUEST, "GUEST")
    assert len(host) == 11 and host[0].tick == 5000000, "BOM line parsed"
    assert guest[6].text.endswith("(wrapped continuation)") and len(guest) == 9, "continuation joins the line before"

    off, how = a.align(host, guest, None, re.compile(a.DEFAULT_ANCHOR))
    assert off == 999_900 and "host line 1, guest line 1" in how, (off, how)
    off, how = a.align(host, guest, 1_000_000, re.compile(a.DEFAULT_ANCHOR))
    assert off == 1_000_000 and guest[1].at == 5000900 and "--offset-ms" in how
    off, how = a.align(host, [ln for ln in guest if "connected" not in ln.text], None, re.compile(a.DEFAULT_ANCHOR))
    assert off == 0 and how.startswith("NOT ALIGNED") and "guest" in how

    with tempfile.TemporaryDirectory() as td:
        hp, gp = pathlib.Path(td, "host.log"), pathlib.Path(td, "guest.log")
        hp.write_text(HOST, encoding="utf-8")
        gp.write_text(GUEST.replace("\n", "\r\n"), encoding="utf-8")
        base = ["--host", str(hp), "--guest", str(gp)]

        # physics: merged chronologically across PCs on the host's clock; claim (guest) before grant (host).
        out = run(base + ["--topic", "physics"])
        tl = timeline(out)
        texts = [ln.split(None, 5)[-1] if ln.startswith("!") else ln.split(None, 4)[-1] for ln in tl]
        order = [t for t in texts]
        assert len(tl) == 7, out
        i_claim = next(i for i, t in enumerate(order) if "claim sent" in t)
        i_grant = next(i for i, t in enumerate(order) if "lease grant h" in t)
        i_granted = next(i for i, t in enumerate(order) if "lease granted" in t)
        assert i_claim < i_grant < i_granted, order
        assert all(" GUEST " in tl[i] for i in (i_claim, i_granted)) and " HOST " in tl[i_grant]
        assert tl[i_claim].lstrip("! ").startswith("0.000"), "t=0 at the first timeline line"
        assert any(ln.startswith("!") and "lease expire" in ln for ln in tl), "expiry highlighted"
        assert any(ln.startswith("!") and "aborted" in ln for ln in tl), "re-seat abort highlighted"
        assert not any(ln.startswith("!") and "claim sent" in ln for ln in tl), "plain claim not highlighted"
        assert "physics   HOST  claims sent=0 lease grant=1 lease refuse=0" in out and "lease expire=1" in out, out
        assert re.search(r"physics   GUEST claims sent=1 .*lease granted=1 .*re-seat start=1 re-seat done=0 "
                         r"re-seat aborted=1 slots=1", out), out
        assert "vehicles" not in "\n".join(tl), "topic filter"

        # vehicles
        out = run(base + ["--topic", "vehicles"])
        tl = timeline(out)
        assert any("entered vehicle 12 (V1) in seat 2" in ln for ln in tl) and any("swapped seat" in ln for ln in tl)
        assert any(ln.startswith("!") and "rig build timed out" in ln for ln in tl)
        assert "vehicles  GUEST entered=1 friend entered=0 friend exited=0 seat swaps=1 driver rig problems=1" in out, out
        assert "vehicles  HOST  entered=0 friend entered=1 friend exited=1" in out, out
        assert not any("PhysicsSync" in ln for ln in tl)

        # outposts: refusals + build-sync context within 3 s (5003900 yes, 5020000 no).
        out = run(base + ["--topic", "outposts"])
        tl = timeline(out)
        assert sum(1 for ln in tl if ln.startswith("!") and "refused" in ln) == 2, out
        ctx = [ln for ln in tl if " ctx " in ln]
        assert len(ctx) == 1 and "undo history cleared" in ctx[0] and not ctx[0].startswith("!"), out
        assert "outposts  HOST  refusals=2 patch enabled=1" in out, out
        out = run(base + ["--topic", "outposts", "--context-s", "0"])
        assert not any(" ctx " in ln for ln in timeline(out))

        # all + summary-only + explicit offset
        out = run(base + ["--offset-ms", "1000000"])
        assert len(timeline(out)) == 7 + 6 + 2 + 1, out  # physics + vehicles + refusals + ctx; patch line once
        assert "vehicles,outposts" in out
        out = run(base + ["--summary-only"])
        assert timeline(out) == [] and "physics   HOST" in out and "outposts  GUEST" in out
        assert a.main(["--host", str(hp), "--guest", str(pathlib.Path(td, "missing.log"))]) == 2

    # Newer logs: shared clock lines beat the anchor; packets seen on both sides beat the clocks.
    clock = "{} LOG  clock: room=ab12 utc=2026-12-25T10:00:{}Z"
    h = a.parse(clock.format(1000, "00.000") + "\n9000 LOG  trace @3000 tx 0x20 k=part op=add q=1\n"
                "9000 LOG  trace @4040 rx 0x21 from=1 k=path op=add q=5\n9001 LOG  lua: connected=true", "HOST")
    g_clock = clock.format(500, "00.700")
    g = a.parse(g_clock + "\n700 LOG  lua: connected=true", "GUEST")
    assert a.align(h, g, None, re.compile("connected=true")) == (1200, "room ab12, PC clocks (may be off by a second or so)")
    g = a.parse(g_clock + "\n8000 LOG  trace @2540 rx 0x20 from=0 k=part op=add q=1\n"
                "8000 LOG  trace @3500 tx 0x21 k=path op=add q=5", "GUEST")
    assert a.align(h, g, None, re.compile("connected=true")) == (500, "room ab12, 2 shared packets")
    assert g[1].at == 3040 and h[1].tick == 3000, "history lines sit at the moment they happened"
    other = a.parse(g_clock.replace("ab12", "ffff"), "GUEST")
    assert a.clock_offset(h, other) is None, "different rooms are never aligned"

    print("PASS analyze_2pc_logs: clock, parse, align, merge, topics, highlights, context, summary")
    return 0


if __name__ == "__main__":
    sys.exit(main())
