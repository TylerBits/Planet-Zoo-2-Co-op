r"""Group fetched crash logs by crash site: counts, versions, roles, what the mod was doing, same-moment clusters.

Run: python tools/crash_triage.py [dir ...]    (default build/reports, one sub-folder per report)
     python tools/crash_triage.py --exe "<path to PlanetZoo2.exe>"   (default: the installed game)
     python tools/crash_triage.py --seed    (prints crash_symbols.js entries for the groups)

Old logs have no `signature:` line, so the top three PlanetZoo2.exe frames are taken from the stack. With the game exe
present, each frame becomes a function start (from the exe's .pdata), so the same function groups together even when
the crash lands on a different instruction. Report text is untrusted data: it is only parsed and printed, never run.
"""
import argparse
import collections
import datetime
import mmap
import pathlib
import re
import struct
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

ROOT = pathlib.Path(__file__).resolve().parent.parent
CLUSTER_SECONDS = 15


class Exe:
    """Function starts from the exe's .pdata (RUNTIME_FUNCTION table), plus the build stamp the crash log prints."""

    def __init__(self, path: pathlib.Path):
        self.f = open(path, "rb")
        self.m = mmap.mmap(self.f.fileno(), 0, access=mmap.ACCESS_READ)
        pe = struct.unpack_from("<I", self.m, 0x3C)[0]
        self.stamp = struct.unpack_from("<I", self.m, pe + 8)[0]
        nsec = struct.unpack_from("<H", self.m, pe + 6)[0]
        opt = struct.unpack_from("<H", self.m, pe + 20)[0]
        self.size = struct.unpack_from("<I", self.m, pe + 24 + 56)[0]
        exc_rva, exc_size = struct.unpack_from("<II", self.m, pe + 24 + 112 + 3 * 8)
        sec = pe + 24 + opt
        self.sections = [struct.unpack_from("<IIII", self.m, sec + 40 * i + 8) for i in range(nsec)]  # vsize,va,rawsize,raw
        self.pdata = self._offset(exc_rva)
        self.count = exc_size // 12

    def _offset(self, rva: int) -> int:
        for vsize, va, rawsize, raw in self.sections:
            if va <= rva < va + max(vsize, rawsize):
                return raw + rva - va
        raise ValueError(f"rva 0x{rva:x} is in no section")

    def build_id(self) -> str:
        return f"stamp=0x{self.stamp:08X} size=0x{self.size:X}"

    def function_start(self, rva: int) -> int:
        lo, hi = 0, self.count - 1
        while lo <= hi:
            mid = (lo + hi) // 2
            begin, end = struct.unpack_from("<II", self.m, self.pdata + mid * 12)
            if rva < begin:
                hi = mid - 1
            elif rva >= end:
                lo = mid + 1
            else:
                return begin
        return rva  # leaf function without unwind data


def field(text: str, key: str) -> str:
    m = re.search(rf"^{key}: (.+)$", text, re.M)
    return m.group(1).strip() if m else ""


def parse(path: pathlib.Path) -> dict:
    text = path.read_text(encoding="utf-8", errors="replace").replace("\r", "")
    frames = [int(x, 16) for x in re.findall(r"^\s+#\d+ PlanetZoo2\.exe\+0x([0-9A-Fa-f]+)", text, re.M)][:3]
    if not frames:
        m = re.search(r"at PlanetZoo2\.exe\+0x([0-9A-Fa-f]+)", field(text, "exception"))
        frames = [int(m.group(1), 16)] if m else []
    when = field(text, "utc")
    if when:
        t = datetime.datetime.strptime(when, "%Y-%m-%dT%H:%M:%SZ")
    else:  # older logs: local time, only good for ordering within one machine
        t = datetime.datetime.strptime(field(text, "timestamp") or "1970-01-01 00:00:00", "%Y-%m-%d %H:%M:%S")
    actions = re.search(r"^--- Last Actions.*?\n(.*?)\n\s*\n", text, re.M | re.S)
    last = (actions.group(1).strip().splitlines() or [""])[-1].strip() if actions else ""
    return {
        "path": path, "time": t, "utc": bool(when), "frames": frames, "room": field(text, "room"),
        "build": field(text, "game_build"), "kind": field(text, "fault_kind") or field(text, "exception"),
        "inflight": re.sub(r" \(set .*", "", field(text, "in_flight")), "ver": field(text, "mod_version"),
        "role": field(text, "coop_role").split(" ")[0], "trigger": field(text, "trigger"), "last": last[:90],
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("dirs", nargs="*", type=pathlib.Path)
    ap.add_argument("--exe", type=pathlib.Path)
    ap.add_argument("--seed", action="store_true")
    ns = ap.parse_args()
    exe_path = ns.exe
    if exe_path is None:
        from extract_all_lua import find_game_dir
        game = find_game_dir()
        exe_path = game / "PlanetZoo2.exe" if game else None
    exe = Exe(exe_path) if exe_path and exe_path.is_file() else None
    logs = [parse(p) for d in (ns.dirs or [ROOT / "build" / "reports"]) for p in sorted(d.rglob("crash_*.log"))]
    if not logs:
        print("no crash logs found")
        return 1
    groups = collections.defaultdict(list)
    for log in logs:
        key = tuple(exe.function_start(r) for r in log["frames"]) if exe else tuple(log["frames"][:1])
        groups[key].append(log)
    print(f"{len(logs)} crash logs, {len(groups)} sites" + (f", exe {exe.build_id()}" if exe else ", no game exe (raw offsets)"))
    for key, items in sorted(groups.items(), key=lambda kv: -len(kv[1])):
        label = ">".join(f"{k:X}" for k in key) or "no game frame"
        vers = sorted({i["ver"] for i in items})
        roles = collections.Counter(i["role"] for i in items)
        busy = collections.Counter(i["inflight"] for i in items if i["inflight"])
        last = collections.Counter(i["last"] for i in items if i["last"])
        print(f"\n[{len(items)}x] {label}  {items[0]['kind'][:70]}")
        print(f"   versions {', '.join(vers)}; roles {dict(roles)}; reports {', '.join(i['path'].parent.name for i in items)}")
        if busy:
            print(f"   in flight: {busy.most_common(2)}")
        if last:
            print(f"   last action: {last.most_common(2)}")
    print("\nSame-moment crashes (one host action can take down every player):")
    ordered = sorted(logs, key=lambda x: x["time"])
    cluster = [ordered[0]]
    found = False
    for log in ordered[1:] + [None]:
        if log is not None and (log["time"] - cluster[-1]["time"]).total_seconds() <= CLUSTER_SECONDS:
            cluster.append(log)
            continue
        if len(cluster) > 1:
            found = True
            kind = "same room" if len({c["room"] for c in cluster if c["room"]}) == 1 else "close in time"
            print(f"   {cluster[0]['time']}  {len(cluster)} logs ({kind}): " + ", ".join(c["path"].parent.name for c in cluster))
        cluster = [log] if log is not None else []
    if not found:
        print("   none")
    if ns.seed and exe:
        print("\n// paste into tools/report_worker/crash_symbols.js SYMBOLS['" + f"{exe.stamp:08X}" + "']:")
        for key, items in groups.items():
            if key:
                print(f"    '{key[0]:X}': {{ label: 'TODO: describe', status: 'open', firstSeen: '{min(i['ver'] for i in items)}' }},")
    return 0


if __name__ == "__main__":
    sys.exit(main())
