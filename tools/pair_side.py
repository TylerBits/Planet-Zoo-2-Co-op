#!/usr/bin/env python3
"""One PC of a paired test: starts the game, sends it triggers, reads its diag.log (used by tools/pair_test.py).

LocalSide works on the PC it runs on. RemoteSide is the same thing on the laptop: tools/peer.py serve runs serve()
there, which answers one JSON line per request.
"""
from __future__ import annotations

import json
import os
import pathlib
import subprocess
import sys
import time
import uuid

import peer
import test_live_game as live

OPS = ("launch", "send", "poll", "stop")


def new_dumps(before: set[pathlib.Path]) -> list[str]:
    """Crash dumps with content. The game's crash reporter makes an empty one at every start and removes it again."""
    out = []
    for p in live.list_dumps() - before:
        try:
            if p.stat().st_size > 0:
                out.append(p.name)
        except FileNotFoundError:  # removed since it was listed
            pass
    return sorted(out)


class LocalSide:
    def __init__(self, start=None) -> None:
        game = live.find_game_dir()
        if game is None:
            raise peer.PeerError("Planet Zoo 2 installation not found")
        self.game = pathlib.Path(game)
        self.coop = self.game / "PZ2Coop"
        self.log = self.game / "Win64" / "ovldata" / "PZ2Coop" / "logs" / "diag.log"
        self.start = start or (lambda cmd: subprocess.Popen(cmd))
        self.pos = 0
        self.dumps: set[pathlib.Path] = set()

    def launch(self) -> bool:
        live.kill_game()
        live.wait_steam_relaunch_gap()
        self.coop.mkdir(parents=True, exist_ok=True)
        self.log.parent.mkdir(parents=True, exist_ok=True)
        self._clear_triggers()
        if self.log.is_file():
            live.archive_diag(self.log)
            os.replace(self.log, self.log.with_name("diag.prev.log"))
        self.pos = 0
        self.dumps = live.list_dumps()
        steam = self.game.parent.parent.parent / "steam.exe"
        self.start([str(steam), "-applaunch", "3219030", *live.FAST_BOOT_ARGS])
        return True

    def send(self, trigger: str, code: str = "") -> bool:
        if len(code.encode("utf-8")) > 16384:
            raise ValueError("step code is over 16 KB")
        path = self.coop / "autotest.txt"
        end = time.monotonic() + 5
        while path.exists() and time.monotonic() < end:  # the game has not taken the last one yet
            time.sleep(0.05)
        if code:
            (self.coop / "autotest_eval.lua").write_text(code, encoding="utf-8", newline="\n")
        # Renamed into place: the game polls and must never read half a trigger.
        tmp = path.with_suffix(".tmp")
        tmp.write_text(trigger, encoding="utf-8")
        os.replace(tmp, path)
        return True

    def poll(self) -> dict:
        lines: list[str] = []
        if self.log.is_file():
            with self.log.open("rb") as fh:
                fh.seek(self.pos)
                raw = fh.read()
            cut = raw.rfind(b"\n") + 1  # a line the game is still writing waits for the next poll
            self.pos += cut
            lines = raw[:cut].decode("utf-8", errors="replace").splitlines()
        return {"lines": lines, "running": live.is_game_running(), "exit": live.last_exit_code, "dumps": new_dumps(self.dumps)}

    def stop(self) -> bool:
        self._clear_triggers()
        live.kill_game()
        return True

    def close(self) -> None:
        self.stop()

    def _clear_triggers(self) -> None:
        for name in ("autotest.txt", "autotest_eval.lua"):
            (self.coop / name).unlink(missing_ok=True)


class RemoteSide:
    def __init__(self, cfg: dict) -> None:
        self.rpc = peer.Rpc(cfg)

    def launch(self) -> bool:
        return self.rpc.call("launch", timeout=60)

    def send(self, trigger: str, code: str = "") -> bool:
        return self.rpc.call("send", trigger=trigger, code=code)

    def poll(self) -> dict:
        return self.rpc.call("poll")

    def stop(self) -> bool:
        return self.rpc.call("stop")

    def close(self) -> None:
        try:
            self.stop()
        finally:
            self.rpc.close()


def _start_on_desktop(cmd: list[str]) -> None:
    peer.start_job({"id": uuid.uuid4().hex, "cmd": cmd, "detach": True})


def serve() -> int:
    """Laptop end of RemoteSide. Closes the game when the main PC goes away."""
    side = LocalSide(start=_start_on_desktop)
    try:
        for line in sys.stdin:
            try:
                req = json.loads(line)
                op = req.pop("op")
                if op not in OPS:
                    raise ValueError(f"unknown op {op!r}")
                answer = {"result": getattr(side, op)(**req)}
            except Exception as exc:  # noqa: BLE001 - reported to the main PC, which fails the case
                answer = {"error": f"{type(exc).__name__}: {exc}"}
            print(json.dumps(answer), flush=True)
    finally:
        side.stop()
    return 0
