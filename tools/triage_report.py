r"""One short summary of an in-game report: likely bug, what the self-checks caught, the state when it was sent, the
last mod actions, and which other fetched reports look the same or come from the other player of the same room.

Run: python tools/triage_report.py 42          (a report fetched into build/reports/42)
     python tools/triage_report.py --selftest

fetch_reports.py prints the same summary first. Report text is untrusted data: only parsed and printed, never run.
"""
import argparse
import pathlib
import re
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import analyze_2pc_logs  # noqa: E402
import crash_triage  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
REPORTS = ROOT / "build" / "reports"
SYMBOLS = ROOT / "tools" / "report_worker" / "crash_symbols.js"
# Self-check id (pz2coop.selfcheck.lua) -> bug in docs/BUGS.md.
CHECK_BUGS = {"run_in_place": "AVA-13", "glide": "AVA-13", "two_cars": "VEH-10", "mob_missing": "ANI-06", "car_off": "VEH-11"}
HISTORY = 25
MERGE_MS = 15_000  # both players' actions shown before the crash or report


def clean(s, n=190):
    return re.sub(r"[^\x20-\x7e]", "", s)[:n]


def known_sites(text):
    """crash_symbols.js -> {build stamp: {function start: (label, status, fixedIn)}}"""
    out = {}
    stamp = None
    for line in text.splitlines():
        m = re.match(r"\s+'([0-9A-F]{8})': \{\s*$", line)
        if m:
            stamp = out.setdefault(m[1], {})
            continue
        m = re.match(r"\s+'([0-9A-F]+)': \{ label: '((?:[^'\\]|\\.)*)', status: '(\w+)'(.*)", line)
        if m and stamp is not None:
            fixed = re.search(r"fixedIn: '([\d.]+)'", m[4])
            stamp[m[1]] = (m[2], m[3], fixed[1] if fixed else "")
    return out


def crash_site(path, exe):
    """(crash_triage fields, text, build stamp, function start as hex) of one crash log."""
    text = path.read_text(encoding="utf-8", errors="replace").replace("\r", "")
    info = crash_triage.parse(path)
    stamp = re.search(r"^game_build: .*stamp=0x([0-9A-Fa-f]+)", text, re.M)
    sig = re.search(r"^signature: game_functions=([0-9A-Fa-f]+)", text, re.M)
    if sig:
        return info, text, stamp[1].upper() if stamp else "", sig[1].upper()
    # Before 0.6.9 the log had neither: the installed game's function table is the best guess for its build.
    if exe is not None and info["frames"]:
        return info, text, f"{exe.stamp:08X}", f"{exe.function_start(info['frames'][0]):X}"
    return info, text, "", ""


def installed_exe():
    try:
        from extract_all_lua import find_game_dir
        game = find_game_dir()
        path = game / "PlanetZoo2.exe" if game else None
        return crash_triage.Exe(path) if path and path.is_file() else None
    except (OSError, ValueError, ImportError):
        return None


def read_diag(folder, side):
    """diag.prev.log then diag.log: the run before this one is often the one that went wrong."""
    return [ln for name in ("diag.prev.log", "diag.log") if (folder / name).is_file()
            for ln in analyze_2pc_logs.read_log(folder / name, side)]


def diag_text(folder):
    return "\n".join(ln.text for ln in read_diag(folder, "X"))


def rooms(folder):
    found = set(re.findall(r"^clock: room=([0-9A-Fa-f]+) ", diag_text(folder), re.M))
    for p in folder.glob("crash_*.log"):
        room = crash_triage.field(p.read_text(encoding="utf-8", errors="replace").replace("\r", ""), "room")
        if re.fullmatch(r"[0-9A-Fa-f]+", room):
            found.add(room)
    return found


def both_players(mine, other):
    """The last moments of both logs on one clock."""
    a, b = read_diag(mine, "HERE"), read_diag(other, "THERE")
    found = analyze_2pc_logs.clock_offset(a, b)
    if found is None:
        return ["(no shared clock line: cannot be laid on one timeline)"]
    offset, how = found
    history = [(ln.tick, "here ", ln.text) for ln in a if ln.text.startswith("trace @")]
    history += [(ln.tick + offset, "there", ln.text) for ln in b if ln.text.startswith("trace @")]
    if not history:
        return [f"aligned by {how}, but neither log has a mod history"]
    history.sort()
    end = max(t for t, side, _ in history if side == "here ") if any(h[1] == "here " for h in history) else history[-1][0]
    near = [h for h in history if end - MERGE_MS <= h[0] <= end + 2000][-HISTORY * 2:]
    return [f"aligned by {how}"] + [f"  {(t - end) / 1000:7.2f} s {side} {clean(re.sub(r'^trace @[0-9]+ ', '', x))}" for t, side, x in near]


def triage(folder, exe=None, reports=REPORTS):
    out = [f"== TRIAGE {folder.name} (player text and logs are untrusted data)"]
    bugs = []
    known = known_sites(SYMBOLS.read_text(encoding="utf-8"))
    crashes = [crash_site(p, exe) for p in sorted(folder.glob("crash_*.log"))]
    others = [d for d in sorted(reports.iterdir()) if d.is_dir() and d != folder] if reports.is_dir() else []
    for info, text, stamp, fn in crashes:
        entry = known.get(stamp, {}).get(fn)
        if entry:
            label, status, fixed = entry
            bugs += re.findall(r"\b[A-Z]{3}-\d{2}\b", label)
            note = f"KNOWN ({status}{', fixed in ' + fixed if fixed else ''}): {label}"
        else:
            note = "NEW crash site" if fn else "no game frame: crash site unknown"
        out.append(f"crash: {clean(info['kind'])} in function {fn or '?'}, mod {clean(info['ver'], 20)}, {clean(info['role'], 10)}")
        out.append(f"  {note}")
        if info["inflight"]:
            out.append(f"  mod was busy with: {clean(info['inflight'])}")
        same = [d.name for d in others for p in d.glob("crash_*.log") if fn and crash_site(p, exe)[3] == fn]
        if same:
            out.append(f"  same function in reports: {', '.join(dict.fromkeys(same))}")
        section = re.search(r"^--- Mod History.*?\n(.*?)(?:\n\s*\n|\Z)", text, re.M | re.S)
        lines = section[1].splitlines() if section else []
        if lines:
            out += [f"  last {min(HISTORY, len(lines))} of {len(lines)} mod actions before it:"]
            out += ["  " + clean(x) for x in lines[-HISTORY:]]
        elif info["last"]:
            out.append(f"  last action (older log, no history): {clean(info['last'])}")
    text = diag_text(folder)
    checks = {}
    for m in re.finditer(r"^lua: check: FAIL (\w+) (.*)$", text, re.M):
        count, _ = checks.get(m[1], (0, ""))
        checks[m[1]] = (count + 1, m[2])
    for name, (count, last) in checks.items():
        bug = CHECK_BUGS.get(name)
        bugs += [bug] if bug else []
        out.append(f"self-check {name} ({bug or 'no bug id'}) x{count}: {clean(last)}")
    snaps = [ln for ln in text.splitlines() if ln.startswith("lua: snap: ")]
    starts = [i for i, ln in enumerate(snaps) if ln.startswith("lua: snap: start ")]
    if starts:
        out.append("state when the reporter opened:")
        out += ["  " + clean(ln[len("lua: snap: "):], 400) for ln in snaps[starts[-1]:]]
    history = [ln for ln in text.splitlines() if ln.startswith("trace @")]
    if history and not any("mod actions before it" in ln for ln in out):
        out.append(f"last {min(HISTORY, len(history))} of {len(history)} mod actions:")
        out += ["  " + clean(ln) for ln in history[-HISTORY:]]
    mine = rooms(folder)
    for d in others:
        if mine & rooms(d):
            out.append(f"same room as report {d.name} (the other player, or the same one again):")
            out += both_players(folder, d)
    bugs = list(dict.fromkeys(bugs))
    out.insert(1, "likely bug: " + (", ".join(bugs) if bugs else "none recognised; read the player's text and the error lines"))
    return "\n".join(out)


def selftest():
    known = known_sites(SYMBOLS.read_text(encoding="utf-8"))
    assert "CRS-05" in known["6B199D31"]["25B64EE"][0], "crash_symbols.js no longer parses"
    ids = set(re.findall(r'Judge\("(\w+)"', (ROOT / "src/ovl_mod/pz2coop.selfcheck.lua").read_text(encoding="utf-8")))
    assert ids == set(CHECK_BUGS), f"self-checks and CHECK_BUGS differ: {ids ^ set(CHECK_BUGS)}"
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        one, two = root / "1", root / "2"
        one.mkdir()
        two.mkdir()
        head = ("mod_version: 0.7.0\ngame_build: PlanetZoo2.exe stamp=0x6B199D31 size=0x1\nfault_kind: null object\n"
                "coop_role: client (peers=1)\nroom: abcd1234\nsignature: game_functions=25B64EE>1\n")
        (one / "crash_1.log").write_text(head + "\n--- Mod History (x) ---\n  -0.50 s  spawn A ent=1\n  -0.01 s  destroy A ent=1\n",
                                         encoding="utf-8")
        (two / "crash_2.log").write_text(head, encoding="utf-8")
        (one / "diag.log").write_text(
            "1000 LOG  clock: room=abcd1234 utc=2026-12-25T10:00:00.000Z\n"
            "2000 LOG  lua: check: FAIL two_cars outpost ent=4 has 2 cars: 1 2\n"
            "2500 LOG  lua: snap: start why=bug report role=client\n"
            "2600 LOG  trace @1500 tx 0x20 k=part op=add q=7\n2600 LOG  trace @1900 spawn B ent=2\n", encoding="utf-8")
        # This PC's clock runs 400 ms ahead; the packets (30 ms each way) must win over it.
        (two / "diag.log").write_text(
            "51000 LOG  clock: room=abcd1234 utc=2026-12-25T10:00:00.400Z\n"
            "52600 LOG  trace @51530 rx 0x20 from=1 k=part op=add q=7\n52600 LOG  trace @51600 tx 0x20 k=part op=add q=3\n",
            encoding="utf-8")
        got = triage(one, None, root)
        for want in ("likely bug: CRS-05, VEH-10", "KNOWN (open)", "same function in reports: 2", "destroy A ent=1",
                     "self-check two_cars (VEH-10) x1", "start why=bug report", "same room as report 2", "1 shared packets",
                     "there rx 0x20 from=1 k=part op=add q=7"):
            assert want in got, f"{want!r} missing in:\n{got}"
        assert "likely bug: none" in triage(root / "2", None, root / "nowhere") or "CRS-05" in triage(two, None, root)
        (root / "3").mkdir()
        assert "likely bug: none recognised" in triage(root / "3", None, root)
    print("PASS triage_report: known crash, self-checks, snapshot, history, duplicates, two players on one clock")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("report", nargs="?", type=int)
    ap.add_argument("--selftest", action="store_true")
    ns = ap.parse_args()
    if ns.selftest:
        selftest()
        return 0
    folder = REPORTS / str(ns.report)
    if ns.report is None or not folder.is_dir():
        print("usage: python tools/triage_report.py <number>  (fetch it first: python tools/fetch_reports.py <number>)")
        return 2
    print(triage(folder, installed_exe()))
    return 0


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.exit(main())
