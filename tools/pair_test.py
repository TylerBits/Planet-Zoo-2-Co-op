#!/usr/bin/env python3
"""Real two-PC tests: this PC and the laptop in one Steam room (tools/peer.py is the link, tools/pair_cases.py the cases).

  python tools/pair_test.py --build                 build, install on both PCs, run every case
  python tools/pair_test.py --case session          one case (never stamped)
  python tools/pair_test.py --host laptop           the laptop hosts, this PC joins
  python tools/pair_test.py --repeat 5              the whole run again, stops at the first failure
  python tools/pair_test.py --soak-min 30           cases over and over in one session, to find rare crashes
  python tools/pair_test.py --status                is build/pair_stamp.json valid for this code?
  python tools/pair_test.py --report                rewrite tonight's report only

Refuses to close a game that is open on this PC unless --close-game is given. A timeout, crash, Lua error or lost
connection on either side is a FAIL. Logs of both PCs go to build/pair/<time>/. With --night DIR every result is also
added to DIR/results.jsonl and DIR/report.md is rewritten.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import pathlib
import re
import subprocess
import sys
import time
import urllib.parse
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import dev_cycle  # noqa: E402
import pair_build_cases  # noqa: E402,F401  (adds its cases to pair_cases.CASES)
import pair_life_cases  # noqa: E402,F401
import pair_cases  # noqa: E402
import pair_side  # noqa: E402
import peer  # noqa: E402
import test_live_game as live  # noqa: E402
import verify_gate  # noqa: E402

STAMP = ROOT / "build" / "pair_stamp.json"
CASE_FILES = ("tools/pair_cases.py", "tools/pair_build_cases.py", "tools/pair_life_cases.py", "tools/pair_test.py", "tools/pair_side.py")
BOOT_TIMEOUT, HOST_TIMEOUT, JOIN_TIMEOUT, STEP_TIMEOUT = 120, 180, 330, 130
STEP_RE = re.compile(r"AUTOTEST_STEP (\S+) (OK|ERR) (.*)$")
CHECK_RE = re.compile(r"AUTOTEST_CHECK (\S+) (PASS|FAIL)(?: \| (.*))?$")
CODE_RE = re.compile(r"code=(PZ-[\w-]+)")
CLOCK_RE = re.compile(r"clock: room=([0-9A-Fa-f]+) ")
READY = "is ready in zoo"


class PairFail(Exception):
    """The run cannot go on: crash, lost connection, timeout."""


class Pc:
    """One PC during a run: what its log said so far, and steps on it."""

    def __init__(self, role: str, where: str, side, run: "Run") -> None:
        self.role, self.where, self.side, self.run = role, where, side, run
        self.lines: list[str] = []
        self.checks: dict[str, tuple[bool, str]] = {}
        self.steps: dict[str, tuple[bool, str]] = {}
        self.meta: dict | None = None
        self.seen_running = False
        self.gone = 0
        self.loss_wanted = False

    def __str__(self) -> str:
        return f"{self.role} ({self.where})"

    def pump(self) -> None:
        got = self.side.poll()
        for line in got["lines"]:
            self.lines.append(line)
            if "AUTOTEST_META " in line:
                meta = live.parse_meta(line)
                if meta and meta.get("run_id") == self.run.run_id:
                    self.meta = meta
                    problem = verify_gate.check_run_meta(ROOT, meta, self.run.run_id)
                    if problem:
                        raise PairFail(f"{self}: {problem}")
            elif m := STEP_RE.search(line):
                self.steps[m.group(1)] = (m.group(2) == "OK", m.group(3))
            elif m := CHECK_RE.search(line):
                self.checks[m.group(1)] = (m.group(2) == "PASS", m.group(3) or "")
            elif "AUTOTEST_PAIR lost" in line and not self.loss_wanted:
                raise PairFail(f"{self}: connection lost: {line.split('AUTOTEST_PAIR ', 1)[1]}")
            elif "lua: error in " in line:
                raise PairFail(f"{self}: {line.strip()}")
        if got["dumps"]:
            raise PairFail(f"{self}: crash dump {', '.join(got['dumps'])}")
        # tasklist can miss a process once: two misses in a row count.
        self.gone = 0 if got["running"] else self.gone + 1
        self.seen_running = self.seen_running or got["running"]
        if self.seen_running and self.gone >= 2:
            raise PairFail(f"{self}: the game closed by itself (exit code {got.get('exit')})")

    def step(self, name: str, code: str = "", extra: str = ""):
        sid = uuid.uuid4().hex[:12]
        self.side.send(f"pairstep,run.{sid},case.{name}{extra}", code)
        self.run.until(lambda: sid in self.steps, STEP_TIMEOUT, f"{self}: no answer to step {name}")
        ok, text = self.steps[sid]
        if not ok:
            raise PairFail(f"{self}: step {name}: {text}")
        return json.loads(urllib.parse.unquote(text)).get("v")


class Run:
    def __init__(self, sides: dict[str, tuple[str, object]], zoo_flat: bool = True, clock=time, career: bool = False) -> None:
        """sides: {"host": (where, side), "guest": (where, side)}."""
        self.run_id = uuid.uuid4().hex
        self.clock = clock
        self.flat = zoo_flat
        self.plan = "pair_host_career" if career else "pair_host"
        self.host = Pc("host", *sides["host"], self)
        self.guest = Pc("guest", *sides["guest"], self)
        self.results: list[tuple[str, bool, str]] = []
        self.code = ""
        self.sync_off = False

    def pump(self) -> None:
        self.host.pump()
        self.guest.pump()

    def until(self, done, seconds: float, what: str) -> None:
        end = self.clock.monotonic() + seconds
        while True:
            self.pump()
            if done():
                return
            if self.clock.monotonic() >= end:
                raise PairFail(f"{what} within {seconds:.0f}s")
            self.clock.sleep(0.25)

    def wait(self, look, seconds: float) -> tuple[bool, str]:
        """look() -> (ok, detail), asked again until ok or the time is up."""
        end = self.clock.monotonic() + seconds
        while True:
            ok, detail = look()
            if ok or self.clock.monotonic() >= end:
                return ok, detail
            self.settle(1)

    def settle(self, seconds: float) -> None:
        end = self.clock.monotonic() + seconds
        while self.clock.monotonic() < end:
            self.pump()
            self.clock.sleep(0.25)

    def check(self, name: str, ok: bool, detail: str) -> None:
        self.results.append((name, bool(ok), detail))
        print(f"PAIR_CHECK {name} {'PASS' if ok else 'FAIL'} | {detail}", flush=True)

    def expect_loss(self) -> None:
        for pc in (self.host, self.guest):
            pc.step("loss")
            pc.loss_wanted = True

    def _own_check(self, pc: Pc, name: str, seconds: float) -> str:
        """Waits for a check the game itself makes; fails as soon as any of that PC's own checks fails."""
        def done() -> bool:
            bad = next((f"{k}: {d}" for k, (ok, d) in pc.checks.items() if not ok), None)
            if bad:
                raise PairFail(f"{pc}: {bad}")
            return name in pc.checks
        self.until(done, seconds, f"{pc}: no {name}")
        return pc.checks[name][1]

    def _wait_joined(self, ready_before: int) -> None:
        detail = self._own_check(self.guest, "pair_joined", JOIN_TIMEOUT)
        # The guest's own word is not enough: the host must have seen it arrive in the zoo.
        self.until(lambda: sum(READY in x for x in self.host.lines) > ready_before, 60, f"{self.host}: no '{READY}'")
        self.host.loss_wanted = self.guest.loss_wanted = False
        self.check("joined", True, detail)

    def start(self) -> None:
        for pc in (self.host, self.guest):
            pc.side.launch()
        self.host.side.send(f"{self.plan},run.{self.run_id}" + (",flat" if self.flat and self.plan == "pair_host" else ""))
        self.until(lambda: self.host.meta is not None, BOOT_TIMEOUT, f"{self.host}: the game did not start the test")
        detail = self._own_check(self.host, "host_room", HOST_TIMEOUT)
        m = CODE_RE.search(detail)
        if m is None:
            raise PairFail(f"{self.host}: no room code in {detail!r}")
        self.code = m.group(1)
        self.guest.side.send(f"pair_guest,run.{self.run_id},join.{self.code}")
        self.until(lambda: self.guest.meta is not None, BOOT_TIMEOUT, f"{self.guest}: the game did not start the test")
        self._wait_joined(0)

    def join(self) -> None:
        """The guest joins the room again (after a leave or kick)."""
        ready = sum(READY in x for x in self.host.lines)
        self.guest.checks.pop("pair_joined", None)
        self.guest.step("join", extra=f",join.{self.code}")
        self._wait_joined(ready)

    def same_clock(self) -> None:
        """Both logs name the same room once a minute (LOG-08), so they can be laid side by side."""
        def look() -> tuple[bool, str]:
            h, g = ({m.group(1) for x in pc.lines if (m := CLOCK_RE.search(x))} for pc in (self.host, self.guest))
            return bool(h & g), f"host={sorted(h)} guest={sorted(g)}"
        self.check("same_clock", *self.wait(look, 75))

    def play(self, names: list[str], soak_s: float = 0) -> bool:
        """Starts both games and runs the cases. True when every check passed."""
        name = "start"
        try:
            self.start()
            if self.sync_off:
                pair_cases.session(self)
                for pc in (self.host, self.guest):
                    pc.step("mute", pair_cases.MUTE)
            end = self.clock.monotonic() + soak_s
            while True:
                for name in names:
                    pair_cases.CASES[name](self)
                if self.clock.monotonic() >= end or not self.ok():
                    break
            name = "same_clock"
            self.same_clock()
        except (PairFail, peer.PeerError) as exc:
            self.check(f"{name}_run", False, str(exc))
        except Exception as exc:  # noqa: BLE001 - a broken case is a FAIL with its reason, and both games still close
            self.check(f"{name}_run", False, f"{type(exc).__name__}: {exc}")
        return self.ok()

    def ok(self) -> bool:
        return bool(self.results) and all(ok for _, ok, _ in self.results)


# ---- stamp ------------------------------------------------------------------------------------------------
def code_hashes(root: pathlib.Path = ROOT) -> dict:
    return {"mod_hash": verify_gate.compute_mod_hash(root), "test_hash": verify_gate.compute_test_hash(root),
            "cases_hash": verify_gate._hash_files(root, [f for f in CASE_FILES if (root / f).is_file()])}


def write_stamp(path: pathlib.Path, hashes: dict, names: list[str], host: str) -> bool:
    """Only for a passed run of every case; keeps which PC hosted, for the same code."""
    if set(names) != set(pair_cases.CASES):
        return False
    old = _load(path)
    hosts = set(old.get("hosts", [])) if all(old.get(k) == v for k, v in hashes.items()) else set()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({**hashes, "hosts": sorted(hosts | {host}), "cases": sorted(names),
                                "timestamp_utc": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")},
                               indent=2), encoding="utf-8")
    return True


def stamp_problem(path: pathlib.Path, hashes: dict) -> str | None:
    """None when both PCs have hosted a passed full run of exactly this code."""
    old = _load(path)
    if not old:
        return "no passed two-PC run yet"
    if any(old.get(k) != v for k, v in hashes.items()) or set(old.get("cases", [])) != set(pair_cases.CASES):
        return "code changed since the last passed two-PC run"
    missing = {"pc", "laptop"} - set(old.get("hosts", []))
    return f"no passed run with the {' and '.join(sorted(missing))} as host" if missing else None


def _load(path: pathlib.Path) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


# ---- report -----------------------------------------------------------------------------------------------
def add_result(night: pathlib.Path, title: str, ok: bool, results: list, logs: str) -> None:
    night.mkdir(parents=True, exist_ok=True)
    row = {"at": dt.datetime.now().strftime("%H:%M"), "title": title, "ok": ok, "logs": logs, "checks": results}
    with (night / "results.jsonl").open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(row) + "\n")


def eyes_list(text: str) -> list[str]:
    """Open items of docs/PENDING_2PC.md that a person has to look at (tagged `eyes`)."""
    return [m.group(1).strip() for m in re.finditer(r"^- \[ \] (.*`eyes`.*)$", text, re.M)]


def write_report(night: pathlib.Path, commits: list[str], stamp: str | None, eyes: list[str]) -> pathlib.Path:
    path = night / "results.jsonl"
    rows = [json.loads(x) for x in path.read_text(encoding="utf-8").splitlines() if x] if path.is_file() else []
    latest = {r["title"]: r for r in rows}
    failed = [r for r in latest.values() if not r["ok"]]
    notes = night / "notes.md"
    out = [f"# Night run {night.name}", "",
           f"{len(rows)} runs, last at {rows[-1]['at'] if rows else '-'}. "
           f"{len(latest) - len(failed)} of {len(latest)} kinds of run passed the last time they ran.", "",
           "Two-PC proof for the current code: " + ("**complete**" if stamp is None else f"**missing** ({stamp})"), ""]
    if notes.is_file():
        out += ["## Notes from Claude", "", notes.read_text(encoding="utf-8").strip(), ""]
    out += ["## Still failing", ""]
    for r in failed:
        out.append(f"- **{r['title']}** ({r['at']}, logs `{r['logs']}`)")
        out += [f"  - `{n}` {d[:300]}" for n, ok, d in r["checks"] if not ok]
    out += ["- nothing"] if not failed else []
    out += ["", "## Changes made", ""] + ([f"- {c}" for c in commits] or ["- none"])
    out += ["", "## For your eyes", ""] + ([f"- [ ] {e}" for e in eyes] or ["- nothing tagged"])
    out += ["", "## Passed checks (latest run of each)", ""]
    for r in latest.values():
        out += [f"- {r['title']} {r['at']}: `{n} PASS` {d[:160]}" for n, ok, d in r["checks"] if ok]
    report = night / "report.md"
    report.write_text("\n".join(out) + "\n", encoding="utf-8")
    return report


def refresh_report(night: pathlib.Path) -> pathlib.Path:
    night.mkdir(parents=True, exist_ok=True)
    commits = subprocess.run(["git", "log", "--oneline", "main..HEAD"], cwd=ROOT, capture_output=True, text=True,
                             encoding="utf-8").stdout.splitlines()
    pending = ROOT / "docs" / "PENDING_2PC.md"
    eyes = eyes_list(pending.read_text(encoding="utf-8")) if pending.is_file() else []
    return write_report(night, commits, stamp_problem(STAMP, code_hashes()), eyes)


# ---- command line -----------------------------------------------------------------------------------------
def save_logs(run: Run) -> pathlib.Path:
    out = ROOT / "build" / "pair" / dt.datetime.now().strftime("%Y%m%d_%H%M%S")
    out.mkdir(parents=True, exist_ok=True)
    for pc in (run.host, run.guest):
        (out / f"{pc.role}.log").write_text("\n".join(pc.lines) + "\n", encoding="utf-8")
    res = subprocess.run([sys.executable, str(ROOT / "tools" / "analyze_2pc_logs.py"), "--host", str(out / "host.log"),
                          "--guest", str(out / "guest.log")], capture_output=True, text=True, encoding="utf-8",
                         errors="replace")
    (out / "timeline.txt").write_text(res.stdout + res.stderr, encoding="utf-8")
    return out


def build_and_install(cfg: dict) -> int:
    code = dev_cycle.build(install=True)
    if code == 0:
        peer.push(cfg)
    return code


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--build", action="store_true", help="build and install on both PCs first")
    parser.add_argument("--case", action="append", choices=list(pair_cases.CASES))
    parser.add_argument("--host", choices=("pc", "laptop"), default="pc")
    parser.add_argument("--test-zoo", action="store_true", help="host the test zoo instead of the flat one")
    parser.add_argument("--career", action="store_true", help="this PC hosts its own Career Zoo 2 (no stamp)")
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--soak-min", type=float, default=0)
    parser.add_argument("--sync-off", action="store_true",
                        help="nobody sends edits: proves that the cases can FAIL (no stamp, not in the night report)")
    parser.add_argument("--close-game", action="store_true", help="close a game that is open on this PC")
    parser.add_argument("--night", type=pathlib.Path, help="report folder, e.g. build/night/2026-12-27")
    parser.add_argument("--status", action="store_true")
    parser.add_argument("--report", action="store_true")
    args = parser.parse_args()

    if args.status:
        why = stamp_problem(STAMP, code_hashes())
        print("PAIR STAMP VALID" if why is None else f"PAIR STAMP MISSING: {why}")
        return 0 if why is None else 1
    if args.report:
        if args.night is None:
            parser.error("--report needs --night")
        print(refresh_report(args.night))
        return 0
    if live.is_game_running() and not args.close_game:
        print("REFUSED: Planet Zoo 2 is open on this PC (--close-game closes it, unsaved progress is lost)")
        return 2

    if args.career and args.host != "pc":
        parser.error("--career needs --host pc: the laptop's account has no such save")
    if args.sync_off:
        args.night = None
    peer.keep_awake()
    names = args.case or list(pair_cases.CASES)
    title = f"pair {'+'.join(names) if args.case else 'all'}, {args.host} hosts" + (" (career)" if args.career else "") + \
        (" (soak)" if args.soak_min else "")
    ok = False
    try:
        cfg = peer.load_config()
        problems = [p for p in peer.check(cfg) if not (args.build and p.startswith("first copy"))]
        if problems:
            raise peer.PeerError("; ".join(problems))
        if args.build and build_and_install(cfg) != 0:
            return 1
        for n in range(args.repeat):
            sides = {"pc": pair_side.LocalSide(), "laptop": pair_side.RemoteSide(cfg)}
            other = "laptop" if args.host == "pc" else "pc"
            run = Run({"host": (args.host, sides[args.host]), "guest": (other, sides[other])}, not args.test_zoo, career=args.career)
            run.sync_off = args.sync_off
            try:
                ok = run.play(names, args.soak_min * 60)
            finally:
                for side in sides.values():
                    try:
                        side.close()
                    except peer.PeerError as exc:
                        print(f"[pair] {exc}")
            logs = save_logs(run).relative_to(ROOT).as_posix()
            stamped = ok and not args.test_zoo and not args.career and not args.sync_off and write_stamp(STAMP, code_hashes(), names, args.host)
            passed = sum(r[1] for r in run.results)
            print(f"{'ALL PASSED' if ok else 'FAILED'} run {n + 1}/{args.repeat} ({passed}/{len(run.results)})"
                  f"{' (pair stamp written)' if stamped else ''} logs: {logs}")
            if args.night:
                add_result(args.night, title, ok, run.results, logs)
                refresh_report(args.night)
            if not ok:
                break
    except peer.PeerError as exc:
        print(f"NOT READY {exc}")
        if args.night:
            add_result(args.night, title, False, [("laptop", False, str(exc))], "-")
            refresh_report(args.night)
        return 1
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
