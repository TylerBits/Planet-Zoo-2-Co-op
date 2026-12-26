#!/usr/bin/env python3
"""The link to the second test PC (the laptop). The only file that knows SSH.

On the main PC:
  python tools/peer.py key            make the SSH key once (build/peer_key.pub is what laptop_setup.ps1 installs)
  python tools/peer.py check          is the laptop ready? One line per check, exit 1 when not
  python tools/peer.py push           copy sources, test files and the built mod, then install the mod there
  python tools/peer.py stop           end the laptop's current job and its game
  python tools/peer.py awake --until 07:00    keep the main PC from sleeping until then

On the laptop (started through SSH or the PZ2CoopPeer task, never by hand): worker, agent <verb>, serve.

SSH has no desktop, so whatever opens the game window runs through the scheduled task (laptop_setup.ps1): the job is
written to job.json, the task's worker runs it on the signed-in desktop.
"""
from __future__ import annotations

import argparse
import ctypes
import datetime as dt
import hashlib
import json
import os
import pathlib
import queue
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from extract_all_lua import find_game_dir, install_state  # noqa: E402

PEER_DIR = pathlib.Path("C:/PZ2CoopPeer")
REMOTE_REPO = "C:/PZ2CoopPeer/repo"
TASK = "PZ2CoopPeer"
CONFIG = ROOT / "build" / "peer.json"
PUBLIC_KEY = ROOT / "build" / "peer_key.pub"
MAIN_PC = ROOT / "build" / "main_pc.txt"  # the project folder is on both PCs: this says which one is which
TARGET_FILE = ROOT / "build" / "live_target.txt"
KEY = pathlib.Path.home() / ".ssh" / "pz2coop_peer"  # outside OneDrive: the private half never leaves this PC
KNOWN_HOSTS = pathlib.Path.home() / ".ssh" / "pz2coop_peer_hosts"
PACK_REL = "build/ovl_mod/PZ2Coop"
DLL_REL = "build/proxy_dll/Release/version.dll"
ZOO = "PZ2Coop_TestZoo.bin"
ZOO_REL = f"build/peer_zoo/{ZOO}"
SOURCE_DIRS = ("src", "tools", "assets")
MIN_FREE_GB = 5


class PeerError(RuntimeError):
    """The laptop cannot be used right now; the message says why."""


# ---- main PC ----------------------------------------------------------------------------------------------
def load_config(path: pathlib.Path = CONFIG) -> dict:
    try:
        cfg = json.loads(path.read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        raise PeerError("laptop not linked yet: run tools/laptop_setup.ps1 on it (as administrator)") from None
    except ValueError as exc:
        raise PeerError(f"{path.name} is damaged ({exc}): run laptop_setup.ps1 again") from None
    # These end up in a command line.
    rules = {"host": r"[\w-]+", "user": r"[\w. -]+", "python": r"[A-Za-z]:\\[\w\\ .()-]+python\.exe",
             "hostKey": r"ssh-ed25519 [A-Za-z0-9+/=]+"}
    for name, rule in rules.items():
        if not re.fullmatch(rule, str(cfg.get(name, ""))):
            raise PeerError(f"{path.name}: bad {name!r}")
    addresses = cfg.get("addresses") or []
    cfg["addresses"] = [addresses] if isinstance(addresses, str) else list(addresses)
    if any(not re.fullmatch(r"\d{1,3}(\.\d{1,3}){3}", a) for a in cfg["addresses"]):
        raise PeerError(f"{path.name}: bad address")
    return cfg


def _quoted(value: str) -> str:
    """ssh -o value: quotes only where a space needs them (Windows ssh refuses them otherwise: "invalid quotes")."""
    return f'"{value}"' if " " in value else value


def ssh_options(cfg: dict) -> list[str]:
    # One name for the host key, whichever address answers.
    line = f"pz2coop-peer {cfg['hostKey']}\n"
    if not KNOWN_HOSTS.is_file() or KNOWN_HOSTS.read_text(encoding="ascii") != line:
        KNOWN_HOSTS.parent.mkdir(parents=True, exist_ok=True)
        KNOWN_HOSTS.write_text(line, encoding="ascii")
    return ["-i", str(KEY), "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6",
            "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3", "-o", "StrictHostKeyChecking=yes",
            "-o", "HostKeyAlias=pz2coop-peer", "-o", "UserKnownHostsFile=" + _quoted(KNOWN_HOSTS.as_posix())]


_address: str | None = None


def ssh_target(cfg: dict) -> str:
    """The first address that answers. The name comes last: it resolves only now and then on a home network
    (2026-12-26), but still finds the laptop after the router gave it a new address."""
    global _address
    if _address is None:
        why = "no address"
        for address in [*cfg["addresses"], cfg["host"]]:
            res = subprocess.run(["ssh", *ssh_options(cfg), "-l", cfg["user"], address, "exit 0"], capture_output=True,
                                 text=True, stdin=subprocess.DEVNULL)
            if res.returncode == 0:
                _address = address
                break
            why = (res.stderr.strip().splitlines() or ["no answer"])[-1]
        else:
            raise PeerError(f"laptop not reachable ({why}): is it on, signed in and on the home network?")
    return _address


def ssh_cmd(cfg: dict, remote: str) -> list[str]:
    target = ssh_target(cfg)
    return ["ssh", *ssh_options(cfg), "-l", cfg["user"], target, remote]


def ssh_run(cfg: dict, remote: str, data: str = "", timeout: float = 60) -> str:
    try:
        res = subprocess.run(ssh_cmd(cfg, remote), input=data, capture_output=True, text=True, encoding="utf-8",
                             errors="replace", timeout=timeout)
    except subprocess.TimeoutExpired:
        raise PeerError(f"laptop did not answer within {timeout:.0f}s") from None
    if res.returncode != 0:
        tail = (res.stderr.strip() or res.stdout.strip()).splitlines()[-3:]
        raise PeerError(f"laptop command failed ({res.returncode}): {' / '.join(tail)}")
    return res.stdout


def remote_python(cfg: dict, *args: str) -> str:
    return " ".join([f'"{cfg["python"]}"', f"{REMOTE_REPO}/tools/peer.py", *args])


def agent(cfg: dict, verb: str, payload: dict | None = None, timeout: float = 60) -> dict:
    out = ssh_run(cfg, remote_python(cfg, "agent", verb), json.dumps(payload or {}), timeout)
    try:
        return json.loads(out.strip().splitlines()[-1])
    except (IndexError, ValueError):
        raise PeerError(f"laptop gave no readable answer to {verb!r}") from None


def make_key() -> None:
    if not KEY.is_file():
        KEY.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "pz2coop-peer", "-f", str(KEY)], check=True)
    PUBLIC_KEY.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(KEY.with_suffix(".pub"), PUBLIC_KEY)
    MAIN_PC.write_text(os.environ["COMPUTERNAME"] + "\n", encoding="ascii")
    print(f"[peer] public key ready: {PUBLIC_KEY.relative_to(ROOT).as_posix()}")


def source_files(root: pathlib.Path = ROOT) -> list[str]:
    """Tracked and new files, as they are on disk now (not as committed)."""
    out = subprocess.run(["git", "-c", "core.quotepath=off", "ls-files", "-co", "--exclude-standard", "--", *SOURCE_DIRS],
                         cwd=root, capture_output=True, text=True, encoding="utf-8", check=True).stdout
    return sorted({r for r in out.splitlines() if r and (root / r).is_file()})


def pack_bundle(out: pathlib.Path, root: pathlib.Path = ROOT, zoo: pathlib.Path | None = None) -> list[str]:
    """Writes the tar for the laptop; returns the source files in it (the laptop deletes any other old source)."""
    for need in (f"{PACK_REL}/Main.ovl", DLL_REL):
        if not (root / need).is_file():
            raise PeerError(f"{need} is not built yet (tools/dev_cycle.py --on laptop builds it)")
    sources = source_files(root)
    built = [p.relative_to(root).as_posix() for d in (PACK_REL, "build/fixtures") for p in sorted((root / d).rglob("*"))
             if p.is_file()]
    manifest = json.dumps({"sources": sources}).encode("utf-8")
    with tarfile.open(out, "w") as tar:
        for rel in [*sources, *built, DLL_REL]:
            tar.add(root / rel, arcname=rel)
        if zoo is not None and zoo.is_file():
            tar.add(zoo, arcname=ZOO_REL)
        with tempfile.TemporaryDirectory() as tmp:
            m = pathlib.Path(tmp) / "m.json"
            m.write_bytes(manifest)
            tar.add(m, arcname="build/peer_manifest.json")
    return sources


def push(cfg: dict) -> None:
    game = find_game_dir()
    zoo = pathlib.Path(game) / "PZ2Coop" / ZOO if game else None
    with tempfile.TemporaryDirectory() as tmp:
        bundle = pathlib.Path(tmp) / "bundle.tar"
        sources = pack_bundle(bundle, zoo=zoo)
        ssh_run(cfg, 'if not exist C:\\PZ2CoopPeer\\repo mkdir C:\\PZ2CoopPeer\\repo')
        address = ssh_target(cfg)
        res = subprocess.run(["scp", "-q", *ssh_options(cfg), "-o", "User=" + _quoted(cfg["user"]), str(bundle),
                              f"{address}:C:/PZ2CoopPeer/bundle.tar"], capture_output=True, text=True, timeout=600)
        if res.returncode != 0:
            raise PeerError(f"copy to the laptop failed: {res.stderr.strip()[-200:]}")
    ssh_run(cfg, "tar -xf C:\\PZ2CoopPeer\\bundle.tar -C C:\\PZ2CoopPeer\\repo", timeout=300)
    got = agent(cfg, "install", timeout=120)
    if not got.get("ok"):
        raise PeerError(f"install on the laptop failed: {got.get('why')}")
    want = built_hashes()
    if got.get("installed") != want:
        raise PeerError(f"the laptop's installed mod differs from this build: {got.get('installed')} != {want}")
    print(f"[peer] pushed {len(sources)} source files, mod installed and compared")


def built_hashes(root: pathlib.Path = ROOT) -> dict:
    return {"ovl": _digest(root / PACK_REL / "Main.ovl"), "dll": _digest(root / DLL_REL)}


def check_problems(info: dict, local: dict) -> list[str]:
    """What stops a test run on the laptop. info: agent 'info' there; local: the same facts of this PC."""
    out = []
    if not info.get("desktop"):
        out.append("nobody is signed in at the laptop's desktop")
    if info.get("locked"):
        out.append("the laptop is locked: unlock it")
    if not info.get("steam"):
        out.append("Steam is not running on the laptop")
    if not info.get("game"):
        out.append("Planet Zoo 2 is not installed on the laptop")
    elif info.get("game_state"):
        out.append(f"laptop game install: {info['game_state']}")
    elif info.get("buildid") != local.get("buildid"):
        out.append(f"game versions differ: laptop {info.get('buildid')}, this PC {local.get('buildid')} (update both)")
    if info.get("free_gb", 0) < MIN_FREE_GB:
        out.append(f"laptop disk almost full ({info.get('free_gb')} GB free)")
    if not info.get("on_ac", True):
        out.append("the laptop is not plugged in")
    if info.get("job"):
        out.append(f"the laptop is busy with a job ({info['job']}): python tools/peer.py stop")
    return out


def check(cfg: dict) -> list[str]:
    ssh_target(cfg)
    probe = ssh_run(cfg, f'if exist {REMOTE_REPO.replace("/", chr(92))}\\tools\\peer.py (echo yes) else (echo no)')
    if "yes" not in probe:
        return ["first copy not made yet: python tools/peer.py push"]
    return check_problems(agent(cfg, "info"), {"buildid": game_buildid(find_game_dir())})


def run_job(cfg: dict, cmd: list[str], timeout: float, on_line) -> int:
    """Runs cmd (args after python) on the laptop's desktop and passes on its output. Returns its exit code."""
    job = {"id": uuid.uuid4().hex, "cmd": ["{python}", *cmd], "detach": False}
    proc = subprocess.Popen(ssh_cmd(cfg, remote_python(cfg, "agent", "run")), stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, encoding="utf-8",
                            errors="replace")
    lines = _reader(proc.stdout)
    proc.stdin.write(json.dumps(job))
    proc.stdin.close()
    end = time.monotonic() + timeout
    code: int | None = None
    try:
        while True:
            try:
                line = lines.get(timeout=max(0.0, end - time.monotonic()))
            except queue.Empty:
                raise PeerError(f"the laptop's run did not finish within {timeout:.0f}s") from None
            if line is None:
                break
            if line.startswith("PEER_EXIT "):
                code = int(line.split()[1])
            elif line.startswith("PEER_ERROR "):
                raise PeerError(line[11:])
            else:
                on_line(line)
    except BaseException:
        proc.kill()
        try:
            agent(cfg, "stop", timeout=30)
        except PeerError as exc:
            print(f"[peer] could not stop the laptop's job: {exc}")
        raise
    if code is None:
        raise PeerError("lost the connection to the laptop during the run")
    return code


def _reader(stream) -> queue.Queue:
    q: queue.Queue = queue.Queue()

    def pump() -> None:
        for line in stream:
            q.put(line.rstrip("\r\n"))
        q.put(None)

    threading.Thread(target=pump, daemon=True).start()
    return q


class Rpc:
    """One JSON request per line to pair_side.serve() on the laptop, one JSON answer per line back."""

    def __init__(self, cfg: dict) -> None:
        self.proc = subprocess.Popen(ssh_cmd(cfg, remote_python(cfg, "serve")), stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, encoding="utf-8",
                                     errors="replace", bufsize=1)
        self.lines = _reader(self.proc.stdout)

    def call(self, op: str, timeout: float = 30, **kw):
        try:
            self.proc.stdin.write(json.dumps({"op": op, **kw}) + "\n")
            self.proc.stdin.flush()
            line = self.lines.get(timeout=timeout)
        except (OSError, queue.Empty):
            raise PeerError(f"no answer from the laptop to {op!r}") from None
        if line is None:
            raise PeerError(f"lost the connection to the laptop at {op!r}")
        got = json.loads(line)
        if "error" in got:
            raise PeerError(f"laptop {op}: {got['error']}")
        return got.get("result")

    def close(self) -> None:
        try:
            self.proc.stdin.close()
            self.proc.wait(timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()


def default_target(path: pathlib.Path = TARGET_FILE) -> str:
    """Where live tests run when --on is not given: "laptop" once it is linked, so nobody's game on the PC is closed."""
    try:
        name = path.read_text(encoding="utf-8-sig").strip()
    except FileNotFoundError:
        return "pc"
    if name not in ("pc", "laptop"):
        sys.exit(f"{path}: expected pc or laptop, got {name!r}")
    return name


def keep_awake(on: bool = True) -> None:
    """No sleep and no dark screen while this process (thread) lives."""
    if os.name == "nt":
        ctypes.windll.kernel32.SetThreadExecutionState(0x80000000 | (0x3 if on else 0))


def seconds_until(clock: str, now: dt.datetime) -> float:
    h, m = (int(x) for x in clock.split(":"))
    end = now.replace(hour=h, minute=m, second=0, microsecond=0)
    if end <= now:
        end += dt.timedelta(days=1)
    return (end - now).total_seconds()


# ---- both PCs ---------------------------------------------------------------------------------------------
def _digest(path: pathlib.Path) -> str | None:
    return hashlib.sha256(path.read_bytes()).hexdigest()[:16] if path.is_file() else None


def game_buildid(game) -> str | None:
    if game is None:
        return None
    manifest = pathlib.Path(game).parent.parent / "appmanifest_3219030.acf"
    if not manifest.is_file():
        return None
    m = re.search(r'"buildid"\s+"(\d+)"', manifest.read_text(encoding="utf-8", errors="replace"))
    return m.group(1) if m else None


def _running(image: str) -> bool:
    out = subprocess.run(["tasklist", "/FI", f"IMAGENAME eq {image}", "/NH"], capture_output=True, text=True).stdout
    return image.lower() in out.lower()


# ---- laptop -----------------------------------------------------------------------------------------------
def _read_json(name: str) -> dict | None:
    try:
        return json.loads((PEER_DIR / name).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def _write_json(name: str, data: dict) -> None:
    tmp = PEER_DIR / (name + ".tmp")
    tmp.write_text(json.dumps(data), encoding="utf-8")
    os.replace(tmp, PEER_DIR / name)


def _pid_alive(pid: int) -> bool:
    out = subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/FO", "CSV", "/NH"], capture_output=True, text=True).stdout
    return f'"{pid}"' in out


def current_job() -> str | None:
    st = _read_json("state.json")
    return st["id"][:8] if st and "code" not in st and _pid_alive(st.get("pid", -1)) else None


def agent_info() -> dict:
    game = find_game_dir()

    class Power(ctypes.Structure):
        _fields_ = [("ac", ctypes.c_ubyte), ("flag", ctypes.c_ubyte), ("pct", ctypes.c_ubyte), ("saver", ctypes.c_ubyte),
                    ("life", ctypes.c_ulong), ("full", ctypes.c_ulong)]

    power = Power()
    ctypes.windll.kernel32.GetSystemPowerStatus(ctypes.byref(power))
    return {
        "desktop": _running("explorer.exe"),
        "locked": _running("LogonUI.exe"),  # the lock screen's own process
        "steam": _running("steam.exe"),
        "game": game is not None,
        "game_state": install_state(game) if game else None,
        "buildid": game_buildid(game),
        "free_gb": shutil.disk_usage("C:/").free // 2**30,
        "on_ac": power.ac != 0,
        "job": current_job(),
    }


def prune_sources(root: pathlib.Path, keep: list[str]) -> int:
    """Deletes old copies of source files that no longer exist on the main PC (they would change the build hash)."""
    wanted, n = set(keep), 0
    for d in SOURCE_DIRS:
        for p in (root / d).rglob("*"):
            if p.is_file() and "__pycache__" not in p.parts and p.relative_to(root).as_posix() not in wanted:
                p.unlink()
                n += 1
    return n


def agent_install() -> dict:
    root = pathlib.Path(REMOTE_REPO)
    if ROOT.resolve() != root.resolve():
        return {"ok": False, "why": f"runs only in {root}"}
    game = find_game_dir()
    if game is None:
        return {"ok": False, "why": "Planet Zoo 2 not found"}
    game = pathlib.Path(game)
    manifest = json.loads((root / "build" / "peer_manifest.json").read_text(encoding="utf-8"))
    prune_sources(root, manifest["sources"])
    subprocess.run(["taskkill", "/IM", "PlanetZoo2.exe", "/F"], capture_output=True)  # it locks version.dll
    pack, dll = game / "Win64" / "ovldata" / "PZ2Coop", game / "version.dll"
    for attempt in range(10):
        try:
            shutil.copytree(root / PACK_REL, pack, dirs_exist_ok=True)
            shutil.copyfile(root / DLL_REL, dll)
            break
        except PermissionError as exc:
            if attempt == 9:
                return {"ok": False, "why": str(exc)}
            time.sleep(0.5)
    (game / "PZ2Coop").mkdir(exist_ok=True)
    if (root / ZOO_REL).is_file():
        shutil.copyfile(root / ZOO_REL, game / "PZ2Coop" / ZOO)
    return {"ok": True, "installed": {"ovl": _digest(pack / "Main.ovl"), "dll": _digest(dll)}}


def start_job(job: dict) -> None:
    """Hands the job to the desktop worker and waits until it has it."""
    busy = current_job()
    if busy:
        raise PeerError(f"busy with job {busy}")
    _write_json("job.json", job)
    res = subprocess.run(["schtasks", "/run", "/tn", TASK], capture_output=True, text=True)
    if res.returncode != 0:
        raise PeerError(f"task {TASK} did not start: {(res.stderr or res.stdout).strip()}")
    for _ in range(60):
        st = _read_json("state.json")
        if st and st.get("id") == job["id"]:
            return
        time.sleep(0.25)
    raise PeerError("the desktop worker did not start (laptop signed in and unlocked?)")


def agent_run(job: dict) -> None:
    try:
        start_job(job)
    except PeerError as exc:
        print(f"PEER_ERROR {exc}", flush=True)
        return
    pos, out = 0, PEER_DIR / "out.txt"
    while True:
        st = _read_json("state.json") or {}
        with out.open("rb") as fh:
            fh.seek(pos)
            raw = fh.read()
        cut = len(raw) if "code" in st else raw.rfind(b"\n") + 1
        if cut:
            sys.stdout.buffer.write(raw[:cut])
            sys.stdout.flush()
            pos += cut
        if "code" in st:
            print(f"\nPEER_EXIT {st['code']}", flush=True)
            return
        if not _pid_alive(st.get("pid", -1)) and "code" not in (_read_json("state.json") or {}):
            print("PEER_ERROR the job died on the laptop", flush=True)
            return
        time.sleep(0.5)


def agent_stop() -> dict:
    st = _read_json("state.json")
    if st and "code" not in st and _pid_alive(st.get("pid", -1)):
        subprocess.run(["taskkill", "/PID", str(st["pid"]), "/T", "/F"], capture_output=True)
        _write_json("state.json", {**st, "code": -1})
    subprocess.run(["taskkill", "/IM", "PlanetZoo2.exe", "/F"], capture_output=True)
    return {"ok": True}


def worker() -> int:
    """Runs job.json on the signed-in desktop (scheduled task PZ2CoopPeer)."""
    job = _read_json("job.json")
    if job is None:
        return 1
    (PEER_DIR / "job.json").unlink()  # run once: a task started by hand later does nothing
    keep_awake()
    cmd = [sys.executable if c == "{python}" else c for c in job["cmd"]]
    if job.get("detach"):  # Steam start: it hands over to the running Steam and ends
        subprocess.Popen(cmd, cwd=REMOTE_REPO)
        _write_json("state.json", {"id": job["id"], "pid": os.getpid(), "code": 0})
        return 0
    with (PEER_DIR / "out.txt").open("wb") as out:
        proc = subprocess.Popen(cmd, cwd=REMOTE_REPO, stdout=out, stderr=subprocess.STDOUT,
                                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                                env={**os.environ, "PYTHONUNBUFFERED": "1", "PYTHONUTF8": "1"})
        state = {"id": job["id"], "pid": os.getpid()}
        _write_json("state.json", state)
        code = proc.wait()
    _write_json("state.json", {**state, "code": code})
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    for name in ("key", "check", "push", "stop", "worker", "serve"):
        sub.add_parser(name)
    sub.add_parser("awake").add_argument("--until", required=True, metavar="HH:MM")
    sub.add_parser("agent").add_argument("verb", choices=("info", "install", "run", "stop"))
    args = parser.parse_args()

    if args.cmd == "worker":
        return worker()
    if args.cmd == "agent":
        payload = json.loads(sys.stdin.read() or "{}")
        if args.verb == "run":
            agent_run(payload)
        else:
            print(json.dumps({"info": agent_info, "install": agent_install, "stop": agent_stop}[args.verb]()))
        return 0
    if args.cmd == "serve":
        import pair_side
        return pair_side.serve()
    if args.cmd == "key":
        make_key()
        return 0
    if args.cmd == "awake":
        keep_awake()
        time.sleep(seconds_until(args.until, dt.datetime.now()))
        return 0
    try:
        cfg = load_config()
        if args.cmd == "push":
            push(cfg)
            if not TARGET_FILE.is_file():
                TARGET_FILE.write_text("laptop\n", encoding="utf-8")
                print("[peer] live tests now run on the laptop by default (build/live_target.txt)")
        elif args.cmd == "stop":
            agent(cfg, "stop")
        else:
            problems = check(cfg)
            for p in problems:
                print(f"NOT READY {p}")
            if problems:
                return 1
            print("READY laptop: signed in, unlocked, plugged in, Steam running, same game version")
    except PeerError as exc:
        print(f"NOT READY {exc}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
