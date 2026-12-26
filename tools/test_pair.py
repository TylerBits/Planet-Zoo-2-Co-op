#!/usr/bin/env python3
"""Offline tests for the two-PC runner (run: python tools/test_pair.py): tools/pair_test.py with two fake PCs, the real
src/ovl_mod/pz2coop.at_pair.lua in Lua, and the laptop link's checks in tools/peer.py."""
from __future__ import annotations

import contextlib
import datetime as dt
import io
import json
import pathlib
import re
import sys
import tarfile
import tempfile
import urllib.parse

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import pair_build_cases  # noqa: E402
import pair_cases  # noqa: E402
import pair_life_cases  # noqa: E402
import pair_side  # noqa: E402
import pair_test  # noqa: E402
import peer  # noqa: E402
import test_live_game as live  # noqa: E402
import verify_gate  # noqa: E402

HASHES = (verify_gate.compute_mod_hash(ROOT), verify_gate.compute_test_hash(ROOT))


class Clock:
    def __init__(self) -> None:
        self.t = 0.0

    def monotonic(self) -> float:
        return self.t

    def sleep(self, s: float) -> None:
        self.t += s


class World:
    """What the two fake games share: the room, and which edits reach the other PC."""

    def __init__(self) -> None:
        self.linked = False
        self.sync = True
        self.viewer = False
        self.tool = ""
        self.host = self.guest = None


def at_z(code: str) -> float:
    """The z of the spot a habitat or area step was made for."""
    if m := re.search(r"-- at z (-?[\d.]+)", code):
        return float(m[1])
    return float(re.search(r"SphereQuery\(Vector3:new\([^,]+, [^,]+, (-?[\d.]+)\)|nY, (-?[\d.]+)\)", code).group(1, 2)[0] or
                 re.search(r"nY, (-?[\d.]+)\)", code)[1])


class FakeSide:
    def __init__(self, role: str, world: World) -> None:
        self.role, self.world = role, world
        setattr(world, role, self)
        self.out: list[str] = []
        self.running = False
        self.dumps: list[str] = []
        self.parts: list = []
        self.undone: list = []
        self.price = 1000
        self.cars, self.seat, self.taken = {}, 0, []
        self.staff, self.colours = 2, {"Shirt": "1.00,1.00,1.00"}
        self.ground, self.built, self.redo = [0] * 25, [], []
        self.park = {"adult": 1000, "child": 300, "open": 300, "close": 1380}
        self.sky = {"weather": 1, "season": 0.5, "time": 12.0, "speed": 1, "fixed": {"1": False, "2": False, "3": False}}
        self.money = {"cash": 1000, "credits": 5, "unlimited": True}
        self.mute = self.die_on = None
        self.hashes = HASHES
        self.closed = False

    def launch(self) -> bool:
        self.running = True
        return True

    def close(self) -> None:
        self.closed = True

    def poll(self) -> dict:
        lines, self.out = self.out, []
        return {"lines": lines, "running": self.running, "dumps": self.dumps}

    def other(self) -> "FakeSide":
        return self.world.guest if self.role == "host" else self.world.host

    def _joined(self) -> None:
        self.world.linked = True
        self.out.append("9 INFO lua: AUTOTEST_CHECK pair_joined PASS | in the host's zoo after 20.0 s")
        self.world.host.out.append("9 INFO lua: join: guest slot 1 is ready in zoo")
        for side in (self, self.world.host):
            side.out.append("9 INFO clock: room=AB12 utc=2026-12-26T01:00:00.000Z")

    def _drop(self) -> None:
        self.world.linked = False

    def send(self, trigger: str, code: str = "") -> bool:
        plan, rid = trigger.split(",")[0], re.search(r",run\.([\w-]+)", trigger).group(1)
        if plan != "pairstep":
            self.out.append(f"1 INFO lua: AUTOTEST_META run_id={rid} build_hash={self.hashes[0]} "
                            f"test_hash={self.hashes[1]} plan={plan}")
            if plan == "pair_host":
                self.out.append("2 INFO lua: AUTOTEST_CHECK host_room PASS | code=PZ-ABC123")
            else:
                assert ",join.PZ-ABC123" in trigger
                self._joined()
            return True
        name = re.search(r",case\.(\w+)", trigger).group(1)
        if name == self.die_on:
            self.running = False
            return True
        if name == self.mute:
            return True
        self.out.append(f"3 INFO lua: AUTOTEST_STEP {rid} OK " +
                        urllib.parse.quote(json.dumps({"v": self.answer(name, code)}), safe=" {}[]:,"))
        if name == "join":
            self._joined()
        return True

    def answer(self, name: str, code: str):
        sides = [self] + ([self.other()] if self.world.sync else [])
        if name == "session":
            up = self.world.linked
            return {"role": self.role.replace("guest", "client") if up or self.role == "host" else "none",
                    "connected": up, "park": True, "players": "0:host,1:builder"}
        if name in ("leave", "kick"):
            self._drop()
        elif name == "spot":
            return {"x": 1, "y": 0.5, "z": int(re.search(r"GetZ\(\) \+ (-?\d+)", code)[1])}
        elif name == "cars":
            return {"n": len(self.cars), "cars": self.cars, "seat": self.seat, "taken": self.taken}
        elif name in ("sit", "get_out"):
            self.seat = int(re.search(r"nSeat = (\d)", code)[1]) if name == "sit" else 0
            for s in sides:
                s.taken = [x for x in {self.seat, self.other().seat} if x]
        elif name == "place" and "ResearchOutpost" in code:
            self.world.tool = "car"
            for s in sides:
                s.cars = {"v1": [1, 2, 3]}
        elif name == "undo" and self.world.tool == "car":
            for s in sides:
                s.cars = {}
        elif name == "place":
            self.world.tool = "part"
            for s in sides:
                s.parts = [["PL_WaterButt" if s is self else "pl_waterbutt", 100, 50, 200]]
        elif name == "ground":
            return self.ground
        elif name == "area":
            n = sum(z == at_z(code) for _, z in self.built)
            return {"n": n, "names": {"a": n} if n else {}, "centre": [0, 0, 0], "posts": n, "panels": n, "lakes": 0, "idle": True}
        elif name == "edit":
            self.world.tool = "ground"
            for s in sides:
                s.ground = [-100] * 25
        elif name == "paths":
            n = sum(z == at_z(code) for _, z in self.built)
            return {"n": n, "squares": {"0,0": 50} if n else {}, "idle": True}
        elif name == "lakes":
            return sum(z == at_z(code) for _, z in self.built)
        elif name in ("habitat", "path", "lake"):
            self.world.tool = "habitat"
            for s in sides:
                s.built, s.redo = [*s.built, (self.role, at_z(code))], []
        elif name in ("undo", "redo") and self.world.tool == "ground":
            for s in sides:
                s.ground = [0 if name == "undo" else -100] * 25
        elif name in ("undo", "redo") and self.world.tool == "habitat":
            for s in sides:
                a, b = (s.built, s.redo) if name == "undo" else (s.redo, s.built)
                own = [e for e in a if e[0] == self.role][-1]
                a.remove(own)
                b.append(own)
        elif name == "undo":
            for s in sides:
                s.undone, s.parts = s.parts, []
        elif name == "redo":
            for s in sides:
                s.parts = s.undone
        elif name == "list":
            return {"n": len(self.parts), "objects": self.parts}
        elif name in ("park", "sky", "money"):
            return dict(getattr(self, name))
        elif name in ("viewer", "builder"):
            self.world.viewer = name == "viewer"
        elif name.removeprefix("set_") in self.park:
            field = name.removeprefix("set_")
            for s in sides if self.role == "host" or not self.world.viewer else []:
                s.park[field] = int(re.search(r":Set\w+\((\d+)", code).group(1))
        elif name in ("set_weather", "set_season", "set_time"):
            field = name.removeprefix("set_")
            want = 5 if field == "weather" else float(re.search(r"return ([\d.]+)\n$", code).group(1))
            for s in sides:
                s.sky[field] = want
            return want
        elif name in ("set_speed", "pause", "set_pause", "run"):
            m = re.search(r"Settings\((\w+), (\w+)\)", code)
            for s in sides:
                s.sky["speed"] = 0 if m.group(1) == "true" else int(m.group(2))
        elif name == "staff":
            return {"n": self.staff, "colours": dict(self.colours)}
        elif name in ("hire", "fire", "rehire", "fire_again"):
            for s in sides:
                s.staff += 1 if "hire" in name else -1
        elif name == "uniform":
            tag, rgb = re.search(r'"(\w+)", Vector3:new\(([^)]+)\)', code).groups()
            for s in sides:
                s.colours[tag] = rgb.replace(" ", "")
        elif name == "unlimited":
            self.money["unlimited"] = "Cash(true)" in code
        elif name in ("credits", "cash"):
            field, by = ("credits", 1) if name == "credits" else ("cash", 1)
            for s in sides if self.role == "host" else []:  # the ledger overwrites what a guest makes up
                s.money[field] += by * int(re.search(r"(\d+)[,)]", code.rsplit("Cash(", 1)[-1].rsplit("+ ", 1)[-1]).group(1))
        elif name == "price":
            return self.price
        elif name == "set_price":
            for s in sides:
                s.price = int(re.search(r"TicketPrice\((\d+)\)", code).group(1))
        return True


def play(names=None, setup=None) -> tuple[bool, list, World]:
    world = World()
    host, guest = FakeSide("host", world), FakeSide("guest", world)
    if setup:
        setup(host, guest, world)
    run = pair_test.Run({"host": ("pc", host), "guest": ("laptop", guest)}, clock=Clock())
    with contextlib.redirect_stdout(io.StringIO()):
        ok = run.play(names or list(pair_cases.CASES))
    return ok, run.results, world


def failure(results: list) -> str:
    return " / ".join(f"{n}: {d}" for n, ok, d in results if not ok)


def test_all_cases_pass_with_working_sync():
    ok, results, _ = play()
    assert ok, failure(results)
    names = [n for n, _, _ in results]
    assert names.count("joined") == 3 and "part_guest_redo" in names and names[-1] == "same_clock", names


def test_broken_sync_fails():
    def off(_h, _g, w):
        w.sync = False
    for case, want in (("parts", "part_host_place"), ("prices", "price_host"), ("park_hours", "park_child_host"),
                       ("sky", "sky_weather_host"), ("money", "money_credits_host"),
                       ("terrain", "dig_host"), ("habitats", "habitats_host_place"), ("paths", "paths_host_draw_1"),
                       ("lakes", "lake_host"), ("staff", "staff_host_hire"), ("car", "car_outpost")):
        ok, results, _ = play([case], off)
        assert not ok and want in failure(results), results


def test_crash_exit_timeout_loss_and_lua_error_fail():
    def dump(_h, g, _w):
        g.dumps = ["x.dmp"]

    def dies(_h, g, _w):
        g.die_on = "session"

    def mute(h, _g, _w):
        h.mute = "session"

    def lua_error(h, _g, _w):
        h.out.append("5 INFO lua: error in Update: boom")

    def lost(h, _g, _w):
        h.out.append("5 INFO lua: AUTOTEST_PAIR lost reason=connection_lost")

    for setup, want in ((dump, "crash dump x.dmp"), (dies, "closed by itself"), (mute, "no answer to step session"),
                        (lua_error, "boom"), (lost, "connection lost")):
        ok, results, _ = play(["session"], setup)
        assert not ok and want in failure(results), (want, results)


def test_stale_build_on_either_pc_fails():
    def old(_h, g, _w):
        g.hashes = ("0" * 64, HASHES[1])
    ok, results, _ = play(["session"], old)
    assert not ok and "guest (laptop): STALE BUILD" in failure(results), results


def test_empty_startup_dump_is_no_crash():
    old = live.CRASH_DIR
    with tempfile.TemporaryDirectory() as tmp:
        live.CRASH_DIR = pathlib.Path(tmp)
        try:
            (live.CRASH_DIR / "old.dmp").write_bytes(b"x")
            before = live.list_dumps()
            (live.CRASH_DIR / "empty.dmp").touch()
            assert pair_side.new_dumps(before) == []
            (live.CRASH_DIR / "real.dmp").write_bytes(b"MDMP")
            assert pair_side.new_dumps(before) == ["real.dmp"]
        finally:
            live.CRASH_DIR = old


def test_no_checks_is_no_pass():
    assert not pair_test.Run({"host": ("pc", None), "guest": ("laptop", None)}).ok()


def test_objects_differ():
    a = {"objects": [["p", 0, 0, 0], ["p", 0, 0, 0]]}
    assert pair_cases.objects_differ(a, a) is None
    assert pair_cases.objects_differ(a, {"objects": [["p", 0, 0, 0]]})
    assert pair_cases.objects_differ(a, {"objects": [["p", 0, 0, 0], ["p", 0, 0, 6]]})
    assert pair_cases.objects_differ(a, {"objects": [["p", 0, 0, 0], ["q", 0, 0, 0]]})


def test_stamp_needs_all_cases_both_hosts_and_this_code():
    with tempfile.TemporaryDirectory() as tmp:
        p, every, h = pathlib.Path(tmp) / "s.json", list(pair_cases.CASES), {"mod_hash": "a", "test_hash": "b", "cases_hash": "c"}
        assert not pair_test.write_stamp(p, h, ["session"], "pc") and not p.exists()
        assert pair_test.write_stamp(p, h, every, "pc") and "laptop" in pair_test.stamp_problem(p, h)
        assert pair_test.write_stamp(p, h, every, "laptop") and pair_test.stamp_problem(p, h) is None
        new = {**h, "mod_hash": "z"}
        assert "changed" in pair_test.stamp_problem(p, new)
        pair_test.write_stamp(p, new, every, "pc")
        assert "laptop" in pair_test.stamp_problem(p, new), "a host of older code must not count"


def test_report():
    with tempfile.TemporaryDirectory() as tmp:
        night = pathlib.Path(tmp) / "2026-12-27"
        pair_test.add_result(night, "pair all", False, [("joined", True, "ok"), ("part_host_undo", False, "own=1")], "build/x")
        pair_test.add_result(night, "pair all", True, [("joined", True, "ok")], "build/y")
        pair_test.add_result(night, "soak", False, [("soak_run", False, "crash dump a.dmp")], "build/z")
        eyes = pair_test.eyes_list("- [ ] **A** `eyes` look\n- [ ] **B** `auto` no\n- [x] **C** `eyes` done\n")
        text = pair_test.write_report(night, ["abc fix"], "no run", eyes).read_text(encoding="utf-8")
        assert "crash dump a.dmp" in text and "part_host_undo" not in text and "abc fix" in text
        assert "**A**" in text and "**B**" not in text and "**C**" not in text and "**missing** (no run)" in text


# ---- the Lua side -----------------------------------------------------------------------------------------
def lua_pair():
    rt = lupa.LuaRuntime(unpack_returned_tuples=True)
    boot = rt.eval("""function(evalSrc, pairSrc)
      local logs, sent, mods = {}, {}, {}
      hex = nil
      connected, role, screen = false, "none", true
      local Session = {}
      local Bridge = {
        Log = function(m) logs[#logs + 1] = string.gsub(m, '["\\\\]', "'") end, Flush = function() end,
        SendCommand = function(c, t) sent[#sent + 1] = c .. ":" .. tostring(t and t.code) end,
        TakeAutotestEvalHex = function() local h = hex hex = nil return h end,
        IsPeerConnected = function() return connected end, GetRole = function() return role end,
        GetSession = function() return Session end, ClearDisconnectReason = function() Session.sDisconnectReason = nil end,
        IsSyncedPark = function() return not screen end, IsStartScreenActive = function() return screen end,
        IsLoading = function() return false end, IsTransferring = function() return false end}
      mods["PZ2Coop.Bridge"] = Bridge
      api = {json = {Stringify = function(t) return true, '{"v":' .. tostring(t.v) .. '}' end}}
      require = function(n) return mods[n] end
      module = function(n) mods[n] = mods[n] or {} return mods[n] end
      assert(load(evalSrc))("PZ2Coop.AT_Eval")
      assert(load(pairSrc))("PZ2Coop.AT_Pair")
      s = {sStage = "", nStageTime = 0}
      checks = {}
      local stages = mods["PZ2Coop.AT_Pair"].Register({s = s, Log = Bridge.Log,
        Record = function(n, ok, d) checks[n] = ok s.sDetail = d end,
        SetStage = function(n) s.sStage, s.nStageTime = n, 0 end})
      Tick = function(dt) s.nStageTime = s.nStageTime + dt if stages[s.sStage] then stages[s.sStage]() end end
      Trigger = function(t, h) hex = h s.pair.OnTrigger(t) end
      return logs, sent, Session
    end""")
    read = lambda n: (ROOT / "src" / "ovl_mod" / n).read_text(encoding="utf-8")  # noqa: E731
    logs, sent, session = boot(read("pz2coop.at_eval.lua"), read("pz2coop.at_pair.lua"))
    return rt.globals(), logs, sent, session


def last(logs) -> str:
    return logs[len(logs)]


def test_lua_steps():
    g, logs, _, _ = lua_pair()
    step = lambda n, code: g.Trigger(f"pairstep,run.{n},case.x", code.encode().hex())  # noqa: E731
    step("a1", "return 1")
    assert "AUTOTEST_STEP a1 ERR not ready" in last(logs)
    g.s.sStage = "pair_idle"
    step("a2", "return 7")
    assert last(logs) == 'AUTOTEST_STEP a2 OK {%22v%22:7}', last(logs)
    step("a5", """return '50% "a\\\\b"'""")
    assert urllib.parse.unquote(last(logs)).endswith('{"v":50% "a\\b"}'), last(logs)
    step("a3", "return function(nT) if nT > 1 then return 9 end end")
    g.Tick(0.5)
    step("a4", "return 1")
    assert "still running" in last(logs)
    g.Tick(0.6)
    assert last(logs) == 'AUTOTEST_STEP a3 OK {%22v%22:9}'
    for n, code, want in (("b1", "return (", "compile error"), ("b2", "error('boom\\nx')", "boom x")):
        step(n, code)
        assert f"AUTOTEST_STEP {n} ERR" in last(logs) and want in last(logs), last(logs)
    step("b3", "return function() end")
    g.Tick(121)
    assert "gave no answer" in last(logs)
    step("b4", "return 3")
    assert last(logs).endswith('{%22v%22:3}'), "a dead step must not block the next one"


def test_lua_link_watch():
    g, logs, _, _ = lua_pair()
    g.s.sStage, g.connected = "pair_idle", True
    g.Tick(0.1)
    g.Trigger("pairstep,run.c1,case.loss", None)
    g.connected = False
    g.Tick(0.1)
    assert "AUTOTEST_PAIR closed" in last(logs)
    g.connected = True
    g.Tick(0.1)
    g.connected = False
    g.Tick(0.1)
    assert "AUTOTEST_PAIR lost" in last(logs)


def test_lua_join():
    g, _, sent, session = lua_pair()
    g.s.sStage, g.s.sJoin = "pair_join", "PZ-ABC"
    g.Tick(0.1)
    assert sent[1] == "join:PZ-ABC"
    g.role, g.connected = "client", True
    g.Tick(6)
    assert g.checks.pair_joined is None, "connected but still at the main menu is not joined"
    g.screen = False
    for _ in range(3):
        g.Tick(2)
    assert g.checks.pair_joined is True and g.s.sStage == "pair_idle"
    g.Trigger("pairstep,run.d1,case.join,join.PZ-DEF", None)
    g.checks.pair_joined = None
    session.sError = "session_full"
    g.Tick(0.1)
    assert sent[2] == "join:PZ-DEF" and session.sError is None
    session.sError = "session_full"
    g.Tick(0.1)
    assert g.checks.pair_joined is False and "session_full" in g.s.sDetail


def test_list_answer_is_marked_as_arrays():
    """The game serialises an unmarked list as an object (live 2026-12-26: "not enough values to unpack")."""
    rt = lupa.LuaRuntime()
    ok = rt.eval("""function(code)
      local mark = {}
      _G.global = _G
      api = {json = {GetArrayMetatable = function() return mark end}, world = {GetWorldAPIs = function() return {} end}}
      require = function() return {Yielding_ListNear = function() return {{sName = "p", x = 1.4, y = 2, z = 3}}, false end} end
      local v = assert(load(code))()()
      return getmetatable(v.objects) == mark and getmetatable(v.objects[1]) == mark and v.n == 1 and v.objects[1][2] == 1
    end""")(pair_cases.LIST % {"x": 0, "y": 0, "z": 0})
    assert ok


def test_case_lua_compiles_and_fits():
    rt = lupa.LuaRuntime()
    fields = {"x": 1.5, "y": 2.5, "z": 3.5, "dx": 1, "dz": 2, "part": "p", "undo": "true", "price": 5,
              "role": "viewer", "kind": "Rain", "button": "rain", "value": 1, "paused": "false", "index": 1, "on": "true", "n": 1,
              "step": 3, "first": 1, "last": 2, "seat": 1, "tag": "Shirt", "rgb": "1, 2, 3", "id": 7, "name": "HAB", "yaw": 0.5, "r": 40}
    n = 0
    for name, text in {**vars(pair_cases), **vars(pair_build_cases), **vars(pair_life_cases)}.items():
        if name.isupper() and isinstance(text, str) and "return" in text:
            code = text % fields if "%(" in text else text
            assert len(code) < 16384 and rt.eval("function(c) return load(c) ~= nil end")(code), name
            n += 1
    assert n >= 10, n


# ---- the link ---------------------------------------------------------------------------------------------
def good_info() -> dict:
    return {"desktop": True, "locked": False, "steam": True, "game": True, "game_state": None, "buildid": "1",
            "free_gb": 50, "on_ac": True, "job": None}


def test_check_problems():
    assert peer.check_problems(good_info(), {"buildid": "1"}) == []
    for change, want in (({"locked": True}, "locked"), ({"steam": False}, "Steam"), ({"buildid": "2"}, "versions differ"),
                         ({"desktop": False}, "signed in"), ({"free_gb": 1}, "disk"), ({"on_ac": False}, "plugged"),
                         ({"job": "ab"}, "busy"), ({"game": False}, "not installed")):
        got = peer.check_problems({**good_info(), **change}, {"buildid": "1"})
        assert len(got) == 1 and want in got[0], (change, got)


def test_config_is_checked():
    good = {"host": "LAPTOP-1", "user": "me", "python": "C:\\Program Files\\Python311\\python.exe",
            "hostKey": "ssh-ed25519 AAAA", "addresses": "192.168.1.5"}
    with tempfile.TemporaryDirectory() as tmp:
        p = pathlib.Path(tmp) / "peer.json"
        p.write_text(json.dumps(good), encoding="utf-8-sig")  # Windows PowerShell writes a BOM
        assert peer.load_config(p)["addresses"] == ["192.168.1.5"]
        for bad in ({"host": "a & del x"}, {"user": '"'}, {"python": "python"}, {"hostKey": "x"}, {"addresses": ["-oX"]}):
            p.write_text(json.dumps({**good, **bad}), encoding="utf-8")
            try:
                peer.load_config(p)
            except peer.PeerError:
                continue
            raise AssertionError(f"accepted {bad}")


def test_bundle_and_prune():
    with tempfile.TemporaryDirectory() as tmp:
        src, dst = pathlib.Path(tmp) / "a", pathlib.Path(tmp) / "b"
        for rel in ("src/x.lua", f"{peer.PACK_REL}/Main.ovl", peer.DLL_REL, "build/fixtures/test_path.bin"):
            (src / rel).parent.mkdir(parents=True, exist_ok=True)
            (src / rel).write_bytes(rel.encode())
        import subprocess
        subprocess.run(["git", "init", "-q", str(src)], check=True)
        files = peer.pack_bundle(src / "out.tar", src)
        assert files == ["src/x.lua"], files
        with tarfile.open(src / "out.tar") as tar:
            assert {peer.DLL_REL, "build/peer_manifest.json", "build/fixtures/test_path.bin"} <= set(tar.getnames())
        for rel in ("src/x.lua", "src/pz2coop.at_old.lua", "build/verify_stamp.json"):
            (dst / rel).parent.mkdir(parents=True, exist_ok=True)
            (dst / rel).write_text("x")
        assert peer.prune_sources(dst, files) == 1
        assert not (dst / "src/pz2coop.at_old.lua").exists() and (dst / "build/verify_stamp.json").exists()


def test_target_and_clock():
    with tempfile.TemporaryDirectory() as tmp:
        p = pathlib.Path(tmp) / "t.txt"
        assert peer.default_target(p) == "pc"
        p.write_text("laptop\n")
        assert peer.default_target(p) == "laptop"
    now = dt.datetime(2026, 12, 26, 23, 0)
    assert peer.seconds_until("07:00", now) == 8 * 3600 and peer.seconds_until("23:30", now) == 1800


def test_laptop_verdict_needs_this_pcs_code():
    meta = "AUTOTEST_META run_id=r1 build_hash={} test_hash={} plan=players (match)"
    with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
        root = pathlib.Path(tmp)
        (root / "src/ovl_mod").mkdir(parents=True)
        (root / "src/ovl_mod/pz2coop.bridge.lua").write_text("--")
        mine = meta.format(verify_gate.compute_mod_hash(root), verify_gate.compute_test_hash(root))
        stamp = root / verify_gate.STAMP_REL
        done = "ALL PASSED (stamp written)"
        assert live.laptop_verdict("players", 1, [mine, "FAILED (1/2)"], root)[0] is False
        assert live.laptop_verdict("players", 0, [mine], root)[0] is False
        assert live.laptop_verdict("seats", 0, [mine, done], root)[0] is False
        live.laptop_verdict("players", 0, [meta.format("0", "0"), done], root)
        assert not stamp.exists(), "other code must not stamp"
        ok, text = live.laptop_verdict("players", 0, [mine, done], root)
        assert ok and "written" in text and stamp.exists()
        lost = "AUTOTEST_CHECK park_load FAIL career save CAREER_0_X not loaded: missing"
        assert live.laptop_verdict("x_career", 1, [mine, lost], root)[1].startswith("SKIPPED")


def main() -> int:
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_") and callable(v)]
    failed = 0
    for fn in tests:
        try:
            fn()
        except Exception as exc:  # noqa: BLE001
            failed += 1
            print(f"FAIL {fn.__name__}: {type(exc).__name__}: {exc}")
    print(f"{len(tests) - failed}/{len(tests)} two-PC runner tests passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
