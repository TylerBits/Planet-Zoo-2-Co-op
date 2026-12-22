#!/usr/bin/env python3
"""Offline check of tools/seat_trace.py on a small hand-made SEATTRACE log."""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import seat_trace  # noqa: E402

# who kind sess t phase clip fwd side up yaw hip root hipstep slot
LOG = """\
[0001] AT: SEATTRACE npc bench 1 0.00 walk - 150 0 0 30 na 3 0 2
[0002] AT: SEATTRACE npc bench 1 0.25 near - 20 0 0 5 55 2 2 2
[0003] AT: SEATTRACE npc bench 1 0.50 near - 5 0 0 0 30 1 3 2
[0004] AT: SEATTRACE npc bench 1 1.00 still - -4 0 0 0 10 0 0 2
[0005] AT: SEATTRACE npc bench 1 1.25 still - -4 0 0 0 10 0 0 2
[0006] AT: SEATTRACE npc bench 1 1.50 still - -4 0 0 0 10 0 0 2
[0007] AT: SEATTRACE npc bench 1 1.75 still - -4 0 0 0 10 0 0 2
[0008] AT: SEATTRACE npc bench 1 2.50 walk - 60 0 0 0 50 2 2 2
[0009] AT: SEATTRACE npc bench 2 0.00 walk - 180 0 0 0 na 3 0 1
[0010] AT: SEATTRACE npc bench 2 0.25 near - 25 0 0 0 na 3 0 1
[0011] AT: SEATTRACE own bench 3 0.00 approaching - 100 0 0 0 60 2 1 1
[0012] AT: SEATTRACE own bench 3 1.00 entering $SitBenchIn 40 0 0 0 40 3 2 1
[0013] AT: SEATTRACE own bench 3 1.40 entering $SitBenchIn 0 0 0 0 5 12 3 1
[0014] AT: SEATTRACE own bench 3 2.80 seated $SitBenchIdle 0 0 0 0 4 0 0 1
[0015] AT: SEATTRACE own bench 3 3.05 seated $SitBenchIdle 0 0 0 0 4 0 0 1
[0016] AT: SEATTRACE own bench 3 5.80 exiting $SitBenchOut 10 0 0 0 20 1 9 1
[0017] AT: SEATTRACE own bench 3 7.30 free - 50 0 0 0 60 1 1 1
"""


def main() -> int:
    rows = seat_trace.parse(LOG)
    assert len(rows) == 17, len(rows)
    out = seat_trace.summarise(rows)
    text = "\n".join(out)
    # Session 2 never sat: skipped, not averaged in.
    assert "3 sessions (1 without a seated part" in out[0], out[0]
    npc = next(line for line in out if line.startswith("[npc bench]"))
    assert "n=1" in npc and "enter=0.75s" in npc and "exit=0.75s" in npc and "fwd=-4" in npc and "hip=10" in npc, npc
    own = next(line for line in out if line.startswith("[own bench]"))
    assert "enter=1.80s" in own and "exit=1.50s" in own and "fwd=0" in own and "hip=4" in own, own
    # 12 cm root jump while entering, 9 cm hip jump while exiting
    assert "pops>8cm: 2 (1.40s enter root=12 hip=3, 5.80s exit root=1 hip=9)" in text, text
    assert "vs npc: fwd=4 up=0 hip=-6 enter=1.05s exit=0.75s  CLIPS" in text, text
    assert len(out) <= 30, len(out)
    print("test_seat_trace: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
