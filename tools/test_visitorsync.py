"""Offline test for src/ovl_mod/pz2coop.visitorsync.lua (run: python tools/test_visitorsync.py).

Two independent Lua VMs (host park, guest park with other entity IDs) joined by JSON packets. Verifies:
  1) visitors around the friend's camera cross the wire; the guest binds by name, else same age and gender, never by ID
  2) the host pose is shown on the Visuals child with the walk / stand clip; turning never spins the long way round
  3) local visitors the host does not have in the area are hidden, outside it left alone; a real match replaces a stand-in
  4) the cap follows the host's number; everything is given back on leaving
  5) bad packets and incomplete rosters change nothing; a host ignores them; a guest sends nothing
  6) at most 200 visitors, 40 rows per tick, everybody in turn; the covered radius shrinks when the list is cut
"""
import json
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.visitorsync.lua").read_text(encoding="utf-8")

HARNESS = r"""
log, packets, clips = {}, {}, {}
role, connected, friend = "host", true, {x = 0, z = 0}
visitors, pos, shownAt, hidden = {}, {}, {}, {} -- visitors[id] = {age, gender, name}; pos[id] = {x, y, z, yaw}
cap, useCap = 10000, false
local function vec(x, y, z)
  return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}
end
local comp = {tEntities = {[7] = "Staff", [8] = "ModularScenery"}}
local Component = {FindParentWithComponent = function() return nil end}
local w = {
  SelectAndEditComponent = {GetTypeOfEntity = function(_, e)
    for id in pairs(visitors) do comp.tEntities[id] = "Guest" end
    for id, t in pairs(comp.tEntities) do if t == "Guest" and not visitors[id] then comp.tEntities[id] = nil end end
    return comp.tEntities[e] or Component.FindParentWithComponent(comp, e)
  end},
  guests = {
    GetGuestVisualEntityID = function(_, e) assert(visitors[e], "dead visitor") return not visitors[e].novis and e + 1000 or nil end,
    GetGuestData = function(_, e) return {nAge = visitors[e].age, nGender = visitors[e].gender} end,
    GetGuestUIName = function(_, e) return visitors[e].name end,
    GetNumGuests = function() local n = 0 for _ in pairs(visitors) do n = n + 1 end return n end,
    SetPeepHidden = function(_, e, b) hidden[e] = b or nil end,
  },
  transform = {
    HasTransform = function() return true end,
    CalculateWorldTransform = function(_, e)
      transformCalls = (transformCalls or 0) + 1
      local p = pos[e]
      return {ToLocal = function(_, tr) return tr end, GetPos = function() return vec(p[1], p[2], p[3]) end,
        GetF = function() return vec(math.sin(p[4]), 0, math.cos(p[4])) end}
    end,
    GetTransform = function() return {own = true} end,
    SetTransform = function(_, e, t) shownAt[e] = t end,
  },
}
api = {
  animationcontrol = {
    SetBaseAnimation = function(v, c, rate, wait, blend, skip) assert(blend == 0.0 and skip == true) clips[v] = {c, rate} end,
    SetPlaybackRate = function(v, rate) clips[v][2] = rate end,
  },
  world = {
    GetWorldAPIs = function() return w end, GetActive = function() return 1 end,
    GetScript = function() return {tEnvironment = {RequestInterface = function(_, n)
      assert(n == "Interfaces.IParkRatingManager")
      return {GetGuestCap = function() return cap, useCap end, SetGuestCap = function(_, n, b) cap, useCap = n, b end}
    end}} end,
  },
  json = {GetArrayMetatable = function() return {} end},
}
local stubs = {
  Vector3 = {new = function(_, x, y, z) return vec(x, y, z) end},
  Quaternion = {FromYawPitchRoll = function(v) return v:GetX() end},
  TransformQ = {FromOrPos = function(q, v) return {yaw = q, x = v:GetX(), y = v:GetY(), z = v:GetZ()} end},
  ["Components.UI.SelectAndEditComponent"] = Component,
  ["PZ2Coop.Presence"] = {GetFriendPose = function(n) return POSES and POSES[n] or friend end},
  ["PZ2Coop.Bridge"] = {
    Log = function(t) table.insert(log, t) end, GetRole = function() return role end,
    IsPeerConnected = function() return connected end, IsLoopback = function() return false end,
    IsApplying = function() return false end, GetPlayers = function() return PLAYERS or {} end,
    SendPacket = function(n, _, d) table.insert(packets, {n = n, d = d}) end,
  },
}
require = function(n) return stubs[n] or error("module not stubbed: " .. n) end
local M
module = function() M = {} return M end
load(SOURCE, "visitorsync")()
V = M
V.Install()
-- MobSync's part of the job: field v of its pose packet
function tick(n) for _ = 1, n or 1 do V.Update(0.1) local v = role == "host" and V.TakeRows() if v then
  table.insert(packets, {n = 0x31, d = {k = "mobs", a = {}, v = v}}) end end end
function takePackets() local t = packets packets = {} return t end
function deliver(n, d) if n == 0x31 then V.OnRows(d.v) return true end return V.OnPacket({sKind = "packet", nType = n, tData = d}) end
function add(id, age, gender, fore, sur, x, z)
  local name = fore == "" and "Custom" or string.format("[GuestName_Default:Forename=[GuestName_Forename_%s]:Surname=[GuestName_Surname_%s]]", fore, sur)
  visitors[id] = {age = age, gender = gender, name = name} pos[id] = {x, 1, z, 0}
end
function setPos(id, x, z, yaw) pos[id] = {x, 1, z, yaw} end
function remove(id) visitors[id] = nil end
function shown(id) local t = shownAt[id + 1000] return t and t.x, t and t.z, t and t.yaw, t and t.own end
function clip(id) return clips[id + 1000][1], clips[id + 1000][2] end
function hasLog(p) for _, l in ipairs(log) do if string.find(l, p, 1, true) then return true end end return false end
"""


def to_py(v):
    if lupa.lua_type(v) != "table":
        return v
    keys = list(v.keys())
    if keys == list(range(1, len(keys) + 1)):
        return [to_py(v[k]) for k in keys]
    return {str(k): to_py(v[k]) for k in keys}


def to_lua(rt, v):
    if isinstance(v, list):
        t = rt.table()
        for i, x in enumerate(v, 1):
            t[i] = to_lua(rt, x)
        return t
    if isinstance(v, dict):
        t = rt.table()
        for k, x in v.items():
            t[k] = to_lua(rt, x)
        return t
    return v


def peer(role):
    rt = lupa.LuaRuntime()
    rt.globals().SOURCE = SOURCE
    rt.execute(HARNESS)
    rt.globals().role = role
    return rt


def drain(rt):
    return [(p["n"], p["d"]) for p in json.loads(json.dumps(to_py(rt.globals().takePackets()) or []))]


def send(rt, pkts):
    for n, d in pkts:
        assert rt.globals().deliver(n, to_lua(rt, d)) is True, d


def advance(host, guest, seconds):
    """Both sims run; host packets reach the guest; the guest must never send anything."""
    sent = []
    for _ in range(round(seconds * 10)):
        host.globals().tick(1)
        pkts = drain(host)
        sent += pkts
        send(guest, pkts)
        guest.globals().tick(1)
        assert not drain(guest), "guest sent packets"
    return sent


def near(a, b, tol=0.06):
    return a is not None and abs(a - b) <= tol


def main() -> int:
    host, guest = peer("host"), peer("client")
    h, g = host.globals(), guest.globals()
    V = g.V
    # Same save, other entity IDs. 14 is somewhere else entirely on the guest; 15 is only on the host; 16 is far away.
    h.add(11, 2, 0, "Male_00001", "00001", 10, 0)
    h.add(12, 0, 1, "Female_00002", "00002", 20, 0)
    h.add(14, 2, 0, "Male_00004", "00004", 30, 0)
    h.add(15, 1, 1, "Female_00005", "00005", 40, 0)
    h.add(16, 2, 1, "Female_00006", "00006", 400, 0)
    g.add(51, 0, 1, "Female_00002", "00002", 21, 5)
    g.add(52, 2, 0, "Male_00001", "00001", 10, 9)
    g.add(53, 2, 0, "Male_00004", "00004", 300, 300)
    g.add(54, 1, 1, "Female_00077", "00077", 60, 0)  # newcomer here: stands in for 15
    g.add(55, 2, 1, "Female_00088", "00088", 50, 0)  # nobody the host has here: hidden
    g.add(56, 2, 1, "Female_00006", "00006", 200, 0)  # outside the area: left alone
    g.add(57, 0, 0, "Male_00099", "00099", 12, 0)  # a boy; the host has none here: hidden
    # An entity ID that happens to be the same number means nothing.
    g.add(11, 2, 0, "Male_00123", "00123", 180, 0)

    # 1) + 3) + 4)
    advance(host, guest, 2)
    bound = [V.GetEntity(i) for i in (11, 12, 14, 15)]
    assert bound == [52, 51, 53, 54], bound
    assert V.GetEntity(16) is None, "far visitor sent"
    assert to_py(g.hidden) == {"55": True, "57": True}, to_py(g.hidden)
    assert guest.eval("cap") == 5 and guest.eval("useCap") is True
    x, z, _, _ = g.shown(52)
    assert near(x, 10) and near(z, 0), (x, z)
    assert g.clip(52)[0] == "AM$StandBaseIdle01" and g.clip(51)[0] == "CF$StandBaseIdle01" and g.clip(54)[0] == "TF$StandBaseIdle01"

    # 2) walk along z, then stop; the guest's own visitor does something else
    for i in range(40):
        h.setPos(11, 10, i * 0.12, 0)
        g.setPos(52, 100 - i, 50, 1)
        advance(host, guest, 0.1)
    x, z, _, _ = g.shown(52)
    assert near(x, 10) and near(z, 4.6, 0.35), (x, z)
    assert g.clip(52)[0] == "AM$WalkBase" and 0.6 <= g.clip(52)[1] <= 1.6, g.clip(52)
    advance(host, guest, 3)
    assert near(g.shown(52)[1], 4.68) and g.clip(52) == ("AM$StandBaseIdle01", 1.0), g.clip(52)
    h.setPos(11, 10, 4.68, 3.0)
    advance(host, guest, 1)
    yaws = []
    h.setPos(11, 10, 4.68, -3.0)
    for _ in range(10):
        advance(host, guest, 0.1)
        yaws.append(g.shown(52)[2])
    assert all(2.95 <= y <= 3.35 for y in yaws), yaws  # 3.0 -> -3.0 is 0.28 rad, not a full turn
    h.setPos(11, 60, 60, 0)  # teleport (picked up, left a ride): no gliding across the park
    advance(host, guest, 0.2)
    assert near(g.shown(52)[0], 60) and g.clip(52)[0] == "AM$StandBaseIdle01"

    # a stand-in gives way when the real one shows up by name, and finds nobody else: 15 is not shown
    h.add(17, 1, 1, "Female_00077", "00077", 45, 0)
    advance(host, guest, 6)
    assert V.GetEntity(17) == 54 and V.GetEntity(15) is None, "name match must win over a stand-in"
    # the guest's visitor leaves the park, the host's stays
    guest.execute("remove(51)")
    advance(host, guest, 6)
    assert V.GetEntity(12) is None and not g.hasLog("error"), list(g.log.values())
    # the host's visitor leaves: the guest's copy is itself again, and hidden (nobody there on the host)
    g.setPos(54, 46, 0, 0)
    host.execute("remove(17)")
    advance(host, guest, 6)
    assert V.GetEntity(15) == 54, "free again: stands in"
    host.execute("remove(15)")
    advance(host, guest, 6)
    assert V.GetEntity(15) is None and g.shown(54)[3] is True and guest.eval("hidden[54]") is True

    # the friend looks elsewhere: hidden visitors there come back here, the other one is followed
    h.friend = host.table(px=400, pz=0)
    advance(host, guest, 7)
    assert V.GetEntity(16) == 56 and len(list(g.hidden.keys())) == 0, to_py(g.hidden)
    assert V.GetEntity(11) is None and g.shown(52)[3] is True
    h.friend = None  # no pose of the friend yet: only the number is kept
    advance(host, guest, 6)
    assert V.GetStats().nBound == 0 and guest.eval("cap") == 4
    h.friend = host.table(x=0, z=0)
    advance(host, guest, 6)
    assert V.GetEntity(11) == 52

    # 5) bad packets
    before = to_py(V.GetStats())
    good = {"k": "crowd", "n": 900, "p": 1, "c": 1, "t": 4, "x": 0, "z": 0, "r": 120, "a": []}
    for bad in ({"n": "x"}, {"c": 99}, {"p": 2}, {"t": -1}, {"t": 1e9}, {"r": 5000}, {"x": 1e300}, {"a": 5}, {"a": [[0] * 8] * 51},
                {"a": [[11, 2, 0, "k", 0, 0, 0]]}, {"a": [[11, 3, 0, "k", 0, 0, 0, 0]]}, {"a": [[11, 2, 2, "k", 0, 0, 0, 0]]},
                {"a": [[11, 2, 0, "k" * 65, 0, 0, 0, 0]]}, {"a": [[1.5, 2, 0, "k", 0, 0, 0, 0]]},
                {"a": [[11, 2, 0, "k", 1e300, 0, 0, 0]]}, {"a": ["z"]}, {"c": 2}):
        send(guest, [(0x30, {**good, **bad})])
        g.tick(1)
        assert to_py(V.GetStats()) == before and guest.eval("cap") == 4, bad
        good["n"] += 1
    send(guest, [(0x31, {"k": "mobs", "v": v}) for v in (5, ["z"], [[11]], [[11, "a", 0, 0, 0]], [[11, 1e300, 0, 0, 0]],
                                                        [[999, 0, 0, 0, 0]], [[11, 0, 0, 0, 1e9]])])
    g.tick(3)
    assert near(g.shown(52)[0], 60), "bad pose applied"
    assert g.hasLog("bad rows") and g.hasLog("malformed")

    # 4) leaving gives everything back
    g.connected = False
    g.tick(1)
    assert g.shown(52)[3] is True and to_py(V.GetStats()) == {"nSeen": 0, "nBound": 0, "nShown": 0, "nHidden": 0}
    assert len(list(g.hidden.keys())) == 0 and guest.eval("cap") == 10000 and guest.eval("useCap") is False

    # 5) a host is never steered by a guest
    send(host, [(0x30, good), (0x31, {"k": "mobs", "v": [[11, 0, 0, 0, 0]]})])
    assert host.eval("cap") == 10000, "roster applied on the host"
    h.tick(2)
    assert h.V.GetStats().nSeen == 0 and host.eval("cap") == 10000 and len(list(h.shownAt.keys())) == 0

    # 6) a big crowd
    big, bg = peer("host"), peer("client")
    for i in range(1, 301):
        big.globals().add(i, 2, 0, f"Male_{i:05d}", "00001", i * 0.3, 0)
        bg.globals().add(5000 + i, 2, 0, f"Male_{i:05d}", "00001", 0, 0)
    sent = advance(big, bg, 1.6)
    rosters = [d for n, d in sent if n == 0x30]
    assert [len(d["a"]) for d in rosters] == [50] * 4 and 60 <= rosters[0]["r"] <= 61, [(len(d["a"]), d["r"]) for d in rosters]
    poses = [d["v"] for n, d in sent if n == 0x31]
    assert max(len(v) for v in poses) == 40 and len({r[0] for v in poses for r in v}) == 200, "not everybody in turn"
    assert bg.globals().V.GetStats().nBound == 200 and bg.globals().V.GetEntity(200) == 5200
    assert bg.globals().V.GetStats().nHidden == 100, "visitors beyond the list, at the host's busy spot here"
    got = {}
    for k in range(20):  # everybody walks all the time: more rows than fit in a packet
        for i in range(1, 301):
            big.globals().setPos(i, i * 0.3, (k + 1) * 0.1, 0)
        for n, d in advance(big, bg, 0.1):
            for r in (d["v"] if n == 0x31 else []):
                got[r[0]] = got.get(r[0], 0) + 1
    assert len(got) == 200 and min(got.values()) >= 3, "not everybody in turn"
    # two players 400 m apart share the cap fairly; two beside each other share one set; a guest hides in every area
    two, tg = peer("host"), peer("client")
    two.execute('PLAYERS = {[1] = {}, [2] = {}} POSES = {[1] = {x = 0, z = 0}, [2] = {x = 400, z = 0}}')
    for i in range(1, 301):
        two.globals().add(i, 2, 0, f"Male_{i:05d}", "00001", (i % 2) * 400 + i * 0.1, 0)
        tg.globals().add(5000 + i, 2, 0, f"Male_{i:05d}", "00001", (i % 2) * 400, 0)
    rosters = [d for n, d in advance(two, tg, 1.6) if n == 0x30]
    rows = [r for d in rosters for r in d["a"]]
    assert len(rows) == len({r[0] for r in rows}) == 200 and sum(r[0] % 2 for r in rows) == 100, "no fair share"
    assert rosters[0]["m"][0][:2] == [400, 0] and 15 <= rosters[0]["m"][0][2] <= 22, rosters[0]["m"]
    assert tg.globals().V.GetStats().nBound == 200 and tg.globals().V.GetStats().nHidden == 100
    two.execute('POSES[2] = {x = 1, z = 0}')
    rosters = [d for n, d in advance(two, tg, 7) if n == 0x30]
    assert all(r[0] % 2 == 0 for d in rosters[-3:] for r in d["a"]), "one set for both"
    # edge of the area: kept until 150 m
    edge, eg = peer("host"), peer("client")
    edge.globals().add(1, 2, 0, "Male_00001", "00001", 119, 0)
    eg.globals().add(9, 2, 0, "Male_00001", "00001", 0, 0)
    advance(edge, eg, 1)
    for x, want in ((140, 9), (151, None), (140, None), (119, 9)):
        edge.globals().setPos(1, x, 0, 0)
        advance(edge, eg, 6)
        assert eg.globals().V.GetEntity(1) == want, (x, want)

    # 7) hot-swap on shop entry (novis), wake-from-idle nDur, time-sliced 750-visitor scan, and close-range priority
    hs_h, hs_g = peer("host"), peer("client")
    hs_h.globals().add(1, 2, 0, "Male_00001", "00001", 10, 0)
    hs_g.globals().add(51, 2, 0, "Male_00001", "00001", 10, 0)
    hs_g.globals().add(52, 2, 0, "Male_00099", "00099", 15, 0)  # extra local inside area -> starts hidden
    advance(hs_h, hs_g, 1.5)
    assert hs_g.globals().V.GetEntity(1) == 51 and hs_g.eval("hidden[52]") is True
    # Local 51 walks into a shop (visual disappears): must hot-swap to 52 on the very next tick and unhide 52
    hs_g.execute("visitors[51].novis = true")
    hs_g.globals().tick(1)
    assert hs_g.globals().V.GetEntity(1) == 52 and hs_g.eval("hidden[52]") is None, "failed to hot-swap on shop entry"
    assert near(hs_g.globals().shown(52)[0], 10), hs_g.globals().shown(52)

    # Wake-from-idle nDur: stand still for 2.6 s, then take one 0.2 m step -> $WalkBase immediately
    advance(hs_h, hs_g, 2.6)
    hs_h.globals().setPos(1, 10.2, 0, 0)
    advance(hs_h, hs_g, 0.2)
    assert hs_g.globals().clip(52)[0] == "AM$WalkBase", hs_g.globals().clip(52)
    assert near(hs_g.globals().shown(52)[0], 10.2, 0.03), hs_g.globals().shown(52)

    # A stand-in stuck in a shop with nobody to swap to retries every 0.5 s, but the pool of free visitors (a read of
    # every visitor: 13 ms for 1,129 in a Career zoo, live 2026-12-07) is rebuilt at most every 5 s.
    hs_g.globals().add(53, 2, 1, "Female_00003", "00003", 200, 0)
    hs_g.globals().add(54, 2, 1, "Female_00004", "00004", 210, 0)
    hs_g.execute("""
      dataCalls = 0
      local g = api.world.GetWorldAPIs().guests
      local f = g.GetGuestData
      g.GetGuestData = function(...) dataCalls = dataCalls + 1 return f(...) end
      visitors[52].novis = true
    """)
    hs_g.globals().tick(40)
    assert hs_g.globals().V.GetEntity(1) == 52, "swapped to a visitor of another gender"
    assert 1 <= hs_g.globals().dataCalls <= 4, f"swap pool rebuilt too often: {hs_g.globals().dataCalls} visitor reads in 4 s"
    hs_g.execute("visitors[52].novis = nil")


    # Time-sliced crowd scan: 750 visitors must spread across 3 ticks (<= 300 scanned on tick 1) and deliver full roster
    ts_h, ts_g = peer("host"), peer("client")
    for i in range(1, 751):
        # 20 close (<= 25 m), 180 outer (30..115 m), 550 outside (> 160 m)
        x = i if i <= 20 else (30 + (i - 20) * 0.45 if i <= 200 else 160 + i)
        ts_h.globals().add(i, 2, 0, f"Male_{i:05d}", "00001", x, 0)
    ts_h.globals().transformCalls = 0
    ts_h.globals().tick(1)
    first_tick_calls = int(ts_h.globals().transformCalls)
    assert 1 <= first_tick_calls <= 320, f"crowd scan was not time-sliced: {first_tick_calls}"
    # Remaining scan ticks + roster delivery
    pkts = drain(ts_h) + advance(ts_h, ts_g, 2.0)
    rosters = [d for n, d in pkts if n == 0x30]
    assert sum(len(d["a"]) for d in rosters) == 200, [len(d["a"]) for d in rosters]

    # Close-range priority: 20 close vs 180 outer all moving -> close updates much faster while outer never starves
    got_prio = {}
    for k in range(20):
        for i in range(1, 201):
            x = i if i <= 20 else 30 + (i - 20) * 0.45
            ts_h.globals().setPos(i, x, (k + 1) * 0.15, 0)
        for n, d in advance(ts_h, ts_g, 0.1):
            for r in (d["v"] if n == 0x31 else []):
                got_prio[r[0]] = got_prio.get(r[0], 0) + 1
    close_avg = sum(got_prio.get(i, 0) for i in range(1, 21)) / 20
    outer_avg = sum(got_prio.get(i, 0) for i in range(21, 201)) / 180
    assert close_avg > outer_avg * 2.5 and min(got_prio.get(i, 0) for i in range(1, 201)) >= 2, (close_avg, outer_avg)

    for rt in (host, guest, big, bg, edge, eg, hs_h, hs_g, ts_h, ts_g):
        assert not rt.globals().hasLog("error"), list(rt.globals().log.values())
    print("ok: visitor sync (bind, show, hide, cap, trust, big crowd, opt)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
