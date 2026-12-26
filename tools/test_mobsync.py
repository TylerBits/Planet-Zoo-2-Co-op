"""Offline test for src/ovl_mod/pz2coop.mobsync.lua (run: python tools/test_mobsync.py).

Two independent Lua VMs (host park, guest park with other entity IDs) joined by JSON packets. Verifies:
  1) host roster + poses cross the wire; the guest binds by GUID / name, else nearest of the same species / type
  2) animals: host pose laid over the visual entity, TravelTo steers the body, never a transport order (ANI-02)
  3) staff: host pose on the Visuals child, walk / stand animation, AI untouched (never suspended, never TravelTo),
     out of sight while inside a building, shown on themselves again after the session
  4) only complete, well-formed rosters reconcile; missing is created once, extra removed, nothing is sent back
  5) births / deaths are the host's: quiet settings on while mirroring and the park's own values back afterwards
  6) a host ignores rosters and poses; a guest's rows never reach the host
"""
import json
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.mobsync.lua").read_text(encoding="utf-8")

HARNESS = r"""
log, calls, packets, staffRx, animalRx, settings = {}, {}, {}, {}, {}, {}
role, connected, recent = "host", true, {}
local function call(n, ...) table.insert(calls, {n, ...}) end
local function vec(x, y, z)
  return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}
end
boxed, job = {}, {} -- animal id -> in its transport crate / a keeper is moving it
animals, staff, pos = {}, {}, {} -- id -> {...}; pos[body] = {x, y, z}
local function list(t) local o = {} for id in pairs(t) do o[#o + 1] = id end table.sort(o) return o end
local w = {
  animalsDataHelpers = {AnimalListType_Habitat = 1, GetAllAnimalEntities = function() return list(animals) end},
  animals = setmetatable({
    GetSpecies = function(_, e) return animals[e].sp end,
    EntityIDToAnimalGUID = function(_, e) return animals[e].guid end,
    GetAnimalVisual = function(_, e) return animals[e] and e + 1000 end,
    SetDisableMating = function(_, b) settings.mating = b end,
    IsAnimalBoxed = function(_, e) return boxed[e] == true end,
    IsAnimalUnboxableByPlayer = function(_, e) return boxed[e] == true end,
    GetAnimalTransportData = function(_, e) return {bHasTransportJob = job[e] == true} end,
    ClaimBoxing = function() return true end,
    UnboxAnimal = function(_, e) call("UnboxAnimal", e) boxed[e] = nil end,
  }, {__index = function(_, k) return function() call(k) end end}),
  exhibits = {SetDisableMating = function() end},
  staff = {
    GetAllStaffEntities = function() return list(staff) end,
    WasStaffMemberFired = function(_, e) return staff[e].fired == true end,
    GetStaffRawName = function(_, e) return staff[e].name end,
    IsAtStaffBuilding = function(_, e) return staff[e].inside == true end,
    IsStaffMemberMoveable = function(_, e) return staff[e].busy ~= true end,
    SetStaffMemberSuspended = function(_, e, b) staff[e].suspended = b end,
  },
  transform = {
    HasTransform = function(_, e) return pos[e] ~= nil end,
    CalculateWorldTransform = function(_, e)
      transformCalls = (transformCalls or 0) + 1
      local p = pos[e]
      return {ToLocal = function(_, tr)
          if e ~= 9000 then return tr end -- 9000: a moved frame a visual can be parented to
          return {x = tr.x - p[1], y = tr.y - p[2], z = tr.z - p[3]}
        end, GetPos = function() return vec(p[1], p[2], p[3]) end, GetF = function() return vec(1, 0, 0) end,
        GetU = function() return vec(0, 1, 0) end}
    end,
    GetParent = function(_, e) return parentOf and parentOf[e] end,
    SetTransform = function(_, e, t) call("SetTransform", e, t.x, t.y, t.z, t.own) pos[e] = {t.x, t.y, t.z} end,
    GetTransform = function(_, e) return {x = 0, y = 0, z = 0, own = true} end,
    SetPosition = function(_, e, v) pos[e] = {v:GetX(), v:GetY(), v:GetZ()} end,
  },
  -- CRS-05: the by-name call looks up an engine resource each time and crashed guests; the enum's number is safe.
  motiongraph = {SetEnumVariable = function() error("SetEnumVariable crashes the game") end,
    SetVariable = function(_, e, k, v) assert(k == "StaffState" and not noGraph, "no motiongraph component"); call("State", e, ({[0] = "Normal", "InCrowd"})[v]) end},
  navigationworld = {GetNavigationModeFilter = function() return 911 end, GetAreaCostsFilterID = function() return 32 end},
  navigationrequests = {
    HasNavigationRequests = function(_, e) return boxed[e - 1000] ~= true end, -- the crate has none (live)
    GetNavigationStatus = function() return 1 end,
    TravelTo = function(_, e, v) call("TravelTo", e, v:GetX(), v:GetZ()) end,
    CancelTravelTo = function(_, e) call("Cancel", e) end,
    SetDesiredLocomotionState = function(_, e, p) call("Pace", e, p) end,
    ResetDesiredLocomotionState = function(_, e) call("PaceReset", e) end,
  },
}
api = {
  entity = {FindEntityByName = function(_, e) return staff[e] and e + 5000 end},
  world = {
    GetWorldAPIs = function() return w end,
    GetActive = function() return 1 end,
    GetScript = function()
      return {tEnvironment = {RequestInterface = function() return {GetScenarioSetting = function(_, id) return parkValue[id] end} end}}
    end,
  },
  json = {GetArrayMetatable = function() return {} end},
}
parkValue = {EnableDeath = false}
local Settings = {
  tSettings = setmetatable({}, {__index = function(_, k) return k end}),
  GetSettingDataFromID = function(id) return {fnApply = function(_, _, v) settings[id] = v end} end,
}
local applying = false
local stubs = {
  Vector3 = {new = function(_, x, y, z) return vec(x, y, z) end},
  Quaternion = {FromFU = function(f, u) return {f, u} end},
  TransformQ = {FromOrPos = function(_, v) return {x = v:GetX(), y = v:GetY(), z = v:GetZ()} end},
  ["Helpers.ParkSettingsData"] = Settings,
  ["PZ2Coop.Bridge"] = {
    Log = function(t) table.insert(log, t) end, GetRole = function() return role end,
    IsPeerConnected = function() return connected end, IsLoopback = function() return false end,
    IsApplying = function() return applying end, GetPlayers = function() return PLAYERS or {} end,
    SendPacket = function(n, _, d) table.insert(packets, {n = n, d = d}) end,
  },
  ["PZ2Coop.Presence"] = {GetFriendPose = function(n) return POSES and POSES[n] or friend end},
  ["PZ2Coop.VisitorSync"] = {TakeRows = function() return visitorRows end, OnRows = function(v) visitorRx = v end},
  ["PZ2Coop.BuildSync"] = {Count = function() end, GetTool = function() return "Select" end},
  ["PZ2Coop.StaffSync"] = {
    IsKnown = function(e) return staff[e] ~= nil end, GetType = function(e) return staff[e] and staff[e].type end,
    IsSeeded = function() return true end, IsRecentLocal = function(e) return recent[e] == true end,
    SetHandles = function(a, b) toLocal, toHost = a, b end,
    OnPacket = function(m) table.insert(staffRx, m.tData) return true end,
    RemoveLocal = function(e) call("RemoveStaff", e) staff[e].fired = true end,
  },
  ["PZ2Coop.AnimalSync"] = {
    IsTracked = function(e) return animals[e] ~= nil and not animals[e].untracked end,
    GetSyncId = function(e) return animals[e].sync end, BindSyncId = function(e, id) animals[e].sync = id end,
    Describe = function(e) return animals[e].g or 0, 1, 100, 0, 200 end,
    IsSeeded = function() return true end, IsRecentLocal = function(e) return recent[e] == true end,
    SetGuestMirror = function(b) mirrorFlag = b end,
    OnPacket = function(m) table.insert(animalRx, m.tData) return true end,
    RemoveLocal = function(e) call("RemoveAnimal", e) animals[e] = nil end,
  },
}
require = function(n) return stubs[n] or error("module not stubbed: " .. n) end
local M
module = function() M = {} return M end
load(SOURCE, "mobsync")()
Mob = M
Mob.Install()
function tick(n) for _ = 1, n or 1 do Mob.Update(0.1) end end
function takePackets() local t = packets packets = {} return t end
function deliver(n, d) return Mob.OnPacket({sKind = "packet", nType = n, tData = d}) end
function count(name, e) local n = 0 for _, c in ipairs(calls) do if c[1] == name and (e == nil or c[2] == e) then n = n + 1 end end return n end
function lastCall(name, e) local r for _, c in ipairs(calls) do if c[1] == name and (e == nil or c[2] == e) then r = c end end return r end
function clearCalls() calls = {} end
function addAnimal(id, sp, guid, x, z, g) animals[id] = {sp = sp, guid = guid, g = g or 0, sync = sp .. "_" .. id} pos[id + 1000] = {x, 1, z} end
function addStaff(id, type, name, x, z) staff[id] = {type = type, name = name} pos[id] = {x, 1, z} pos[id + 5000] = {x, 1, z} end
function setPos(id, x, y, z) pos[id] = {x, y, z} end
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
    for _ in range(int(seconds * 10)):
        host.globals().tick(1)
        send(guest, drain(host))
        guest.globals().tick(1)
        assert not drain(guest), "guest sent packets"


def main() -> int:
    host, guest = peer("host"), peer("client")
    h, g = host.globals(), guest.globals()
    # Same save, other entity IDs. Guest has one lion the host lacks; the host's second lion has another GUID here.
    h.addAnimal(11, "Lion", "guid-a", 10, 10)
    h.addAnimal(12, "Lion", "guid-b", 30, 10)
    h.addStaff(21, "Keeper", "Ann", 5, 5)
    h.addStaff(22, "Vendor", "Bob", 6, 6)
    h.addStaff(23, "Keeper", "Cid", 8, 8)
    g.addAnimal(51, "Lion", "guid-other", 31, 11)
    g.addAnimal(52, "Lion", "guid-a", 90, 90)
    g.addStaff(61, "Keeper", "Cid", 80, 80)
    g.addStaff(62, "Vendor", "Bob", 6, 6)
    g.addStaff(63, "Keeper", "Ann", 5.2, 5)

    advance(host, guest, 2)
    M = g.Mob
    assert M.GetEntity(11) == 52 and M.GetEntity(12) == 51, "animals bound by GUID, then nearest"
    assert M.GetEntity(21) == 63 and M.GetEntity(23) == 61 and M.GetEntity(22) == 62, "staff bound by name"
    assert guest.eval("animals[52].sync") == "Lion_11", "host SyncUUID taken over"
    assert g.mirrorFlag is True and guest.eval("settings.EnableDeath") is False and guest.eval("settings.mating") is True
    assert guest.eval("settings.EnableFights") is False

    # 2) animal pose overlay + steering
    advance(host, guest, 3)
    assert abs(guest.eval("pos[1052][1]") - 10) < 0.05 and abs(guest.eval("pos[1052][3]") - 10) < 0.05, "overlay"
    g.clearCalls()
    for i in range(40):  # host lion walks 1 m/s; the guest engine keeps its own simulated spot
        h.setPos(1011, 10 + i * 0.1, 1, 10)
        g.setPos(1052, 10 + i * 0.05, 1, 10)
        advance(host, guest, 0.1)
    assert g.count("TravelTo", 1052) >= 2, "body not steered along"
    assert 13.0 <= to_py(g.lastCall("TravelTo", 1052))[2] <= 16.5, "last walk order not where the host's lion is heading"
    assert abs(guest.eval("pos[1052][1]") - 13.8) < 0.35, guest.eval("pos[1052][1]")
    advance(host, guest, 6)
    assert g.count("Cancel", 1052) >= 1, "host stopped, walk order not cancelled"
    # turning right round: the pose must be laid over every frame (blended heading passes through zero)
    g.clearCalls()
    for i, fx in enumerate((1000, -1000, 1000, -1000)):
        send(guest, [(0x31, {"k": "mobs", "a": [[11, 1380, 100, 1000, fx, 0, 0, 0, 1000, 0, 0]]})])
        g.tick(4)
    assert g.count("SetTransform", 1052) == 16, "pose skipped while turning"
    for name in ("AttemptRequestToTransportAnimalToPosition", "AttemptRequestToTransportAnimalToTarget", "BoxAnimal"):
        assert g.count(name) == 0, "ANI-02: " + name

    # 3) staff: shown child follows, the staff member itself and its AI are left alone
    assert abs(guest.eval("pos[5061][1]") - 8) < 0.05 and guest.eval("pos[61][1]") == 80, "Visuals child on the host's spot"
    assert abs(guest.eval("pos[5062][1]") - 6) < 0.05, "vendors rotate between shops: they follow the host too"
    g.clearCalls()
    for i in range(30):
        h.setPos(21, 5 + i * 0.12, 1, 5)
        advance(host, guest, 0.1)
    assert to_py(g.lastCall("State", 5063))[2] == "InCrowd", "moving staff not shown walking"
    assert abs(guest.eval("pos[5063][1]") - 8.4) < 0.4, guest.eval("pos[5063][1]")
    advance(host, guest, 4)
    assert to_py(g.lastCall("State", 5063))[2] == "Normal" and abs(guest.eval("pos[5063][1]") - 8.48) < 0.06, "standing"
    assert g.count("TravelTo", 63) + g.count("TravelTo", 5063) == 0, "TravelTo throws staff off their path chunk"
    assert guest.eval("staff[63].suspended") is None and guest.eval("pos[63][1]") == 5.2, "staff AI touched"
    guest.execute("noGraph = true")  # a body whose animation is not there yet still follows (live: a vet, 2026-12-27)
    g.tick(5)
    assert g.Mob.GetEntity(23) == 63 or g.Mob.GetEntity(21) == 63, "staff dropped because it has no motion graph"
    guest.execute("noGraph = nil")
    assert g.toLocal(21) == 63 and g.toHost(63) == 21, "fires are addressed by the host's handle"
    host.execute("staff[23].inside = true")
    advance(host, guest, 2)
    assert guest.eval("pos[5061][2]") < -40, "staff inside a building still visible"
    host.execute("staff[23].inside = false")
    advance(host, guest, 2)
    assert abs(guest.eval("pos[5061][2]") - 1) < 0.05, "staff not back from the building"

    # 4) reconcile
    h.addAnimal(13, "Lion", "guid-c", 50, 50, 1)
    h.addStaff(24, "Vet", "Dee", 12, 12)
    g.addAnimal(53, "Zebra", "guid-z", 70, 70)
    g.addAnimal(54, "Zebra", "guid-y", 71, 70)
    guest.execute("recent[54] = true")
    g.addStaff(64, "Janitor", "Eve", 9, 9)
    advance(host, guest, 6)
    assert len(list(g.animalRx)) == 0 and g.count("RemoveAnimal") == 0, "reconciled too early"
    advance(host, guest, 12)
    assert len(list(g.animalRx)) == 1, "missing animal not created once"
    a = to_py(g.animalRx[1])
    assert a["op"] == "add" and a["s"] == "Lion" and a["g"] == 1 and a["id"] == "Lion_13" and a["hx"] == 100, a
    assert len(list(g.staffRx)) == 1 and to_py(g.staffRx[1])["t"] == "Vet", "missing staff not created"
    advance(host, guest, 20)
    assert g.count("RemoveAnimal", 53) == 1 and g.count("RemoveStaff", 64) == 1, "extra not removed"
    assert g.count("RemoveAnimal", 54) == 0, "player's own new animal removed"

    # a roster with a hole or a bad row never removes anything
    g.clearCalls()
    for serial in range(900, 960):
        send(guest, [(0x30, {"k": "roster", "n": serial, "p": 1, "c": 2, "a": []})])
        g.tick(10)
        send(guest, [(0x30, {"k": "roster", "n": serial + 5000, "p": 1, "c": 1, "a": [[1, 1, "x", "../evil", "", 0, 0, 0, 0, 0, 0, 0, 0]]})])
        send(guest, [(0x30, {"k": "roster", "n": "x", "p": 1, "c": 1, "a": []}), (0x31, {"k": "mobs", "a": 5}),
                     (0x31, {"k": "mobs", "a": [[11, "a"], [11], "z", [11, 1e300, 0, 0, 0, 0, 0, 0, 0, 0, 0]]})])
    assert g.count("RemoveAnimal") == 0 and g.count("RemoveStaff") == 0 and M.GetEntity(11) == 52, "bad roster acted on"

    # roster larger than one packet
    big = host.eval("function(M) local t = {} for i = 1, 130 do t[i] = {i} end local n = 0 for _, p in ipairs(M.PackRoster(t)) do n = n + #p.a end return #M.PackRoster(t) * 1000 + n end")(h.Mob)
    assert big == 3130, big

    # park visitors travel in the pose packet, even when no animal or staff row is due
    host.execute("visitorRows = {{7, 1, 2, 3, 4}}")
    host.execute("animals, staff = {}, {}")
    h.tick(2)
    poses = [p for p in drain(host) if p[0] == 0x31]
    assert poses and poses[-1][1]["v"] == [[7, 1, 2, 3, 4]], poses
    send(guest, [poses[-1]])
    assert to_py(g.visitorRx) == [[7, 1, 2, 3, 4]]

    # 5) leaving gives everything back
    g.connected = False
    g.tick(1)
    assert to_py(g.lastCall("SetTransform", 5063))[5] is True, "staff not shown on itself again"
    assert M.GetStats().nBound == 0 and g.mirrorFlag is False
    assert guest.eval("settings.EnableDeath") is False and guest.eval("settings.EnableFights") is True, "own park values"
    assert guest.eval("settings.EnableAging") is True, "mating switches"

    # 6) a host is never steered by a guest
    send(host, [(0x30, {"k": "roster", "n": 1, "p": 1, "c": 1, "a": []}), (0x31, {"k": "mobs", "a": []})])
    h.tick(5)
    assert h.Mob.GetStats().nBound == 0 and host.eval("settings.EnableDeath") is None and not h.mirrorFlag

    # 6b) leaving while the park shuts down (environment Shutdown): the world script has no tEnvironment left
    sh, sg = peer("host"), peer("client")
    sh.globals().addAnimal(11, "Lion", "guid-a", 10, 10)
    sg.globals().addAnimal(52, "Lion", "guid-a", 90, 90)
    advance(sh, sg, 2)
    assert sg.globals().mirrorFlag is True, "quiet guest before shutdown"
    sg.execute("api.world.GetScript = function() return {} end")
    sg.globals().Mob.Uninstall()
    quiet = [t for t in to_py(sg.globals().log) if "births, deaths" in str(t)]
    assert quiet and "error=" not in quiet[-1], quiet

    # 7) compact staff rows (6 numbers), wake-from-idle nDur, distance-tiered streaming & transform budget
    opt_h, opt_g = peer("host"), peer("client")
    oh, og = opt_h.globals(), opt_g.globals()
    oh.friend = opt_h.table(x=0, z=0)
    oh.addAnimal(101, "Lion", "guid-101", 10, 0)
    oh.addStaff(201, "Keeper", "K1", 12, 0)
    og.addAnimal(501, "Lion", "guid-101", 10, 0)
    og.addStaff(601, "Keeper", "K1", 12, 0)
    rows = to_py(oh.Mob.BuildRows())
    by_id = {r[0]: r for r in rows}
    assert len(by_id[101]) == 11 and len(by_id[201]) == 6, by_id
    advance(opt_h, opt_g, 1.5)
    # Stand idle for > 2.5 s, then take one 0.16 m step: must wake immediately (nDur capped at 0.2 s, not 1.0 s)
    advance(opt_h, opt_g, 2.6)
    og.clearCalls()
    oh.setPos(201, 12.16, 1, 0)
    advance(opt_h, opt_g, 0.2)
    assert to_py(og.lastCall("State", 5601))[2] == "InCrowd", "staff did not wake immediately after idle"
    assert abs(opt_g.eval("pos[5601][1]") - 12.16) < 0.03, opt_g.eval("pos[5601][1]")

    # Distance tiers: 15 near (<40m), 20 mid (60m), 25 far (150m) all moving; near gets more updates & far never starves
    tier_h = peer("host")
    th = tier_h.globals()
    th.friend = tier_h.table(x=0, z=0)
    for i in range(1, 16):
        th.addAnimal(i, "Lion", f"g-{i}", 10 + i, 0)
    for i in range(16, 36):
        th.addAnimal(i, "Lion", f"g-{i}", 60 + (i - 16), 0)
    for i in range(36, 61):
        th.addAnimal(i, "Lion", f"g-{i}", 150 + (i - 36), 0)
    th.tick(1)
    drain(tier_h)
    counts = {i: 0 for i in range(1, 61)}
    max_transforms = 0
    for step in range(25):
        for i in range(1, 61):
            x0 = 10 + i if i <= 15 else (60 + (i - 16) if i <= 35 else 150 + (i - 36))
            th.setPos(1000 + i, x0, 1, (step + 1) * 0.2)
        th.transformCalls = 0
        th.tick(1)
        # Skip the 1.0 s cache refresh ticks when measuring steady-state per-tick transform count
        if (step + 1) % 10 != 0:
            max_transforms = max(max_transforms, int(th.transformCalls))
        for n, d in drain(tier_h):
            if n == 0x31:
                for r in d["a"]:
                    counts[r[0]] += 1
    near_avg = sum(counts[i] for i in range(1, 16)) / 15
    mid_avg = sum(counts[i] for i in range(16, 36)) / 20
    far_avg = sum(counts[i] for i in range(36, 61)) / 25
    assert near_avg > mid_avg * 2 and mid_avg > far_avg and min(counts.values()) >= 1, (near_avg, mid_avg, far_avg, min(counts.values()))
    assert max_transforms <= 30, f"transformed too many entities on a pose tick: {max_transforms}"

    # 8) ANI-07: a crated animal. The crate never flies after the host's animal; it is opened once the host's is out
    bh, bg = peer("host"), peer("client")
    hb, gb = bh.globals(), bg.globals()
    hb.addAnimal(11, "Shoebill", "guid-a", 10, 10)
    gb.addAnimal(52, "Shoebill", "guid-a", 40, 40)
    bg.execute("boxed[52], job[52] = true, true")
    advance(bh, bg, 12)
    assert bg.eval("pos[1052][1]") == 40 and gb.count("SetTransform", 1052) == 0, "crate dragged along"
    assert gb.count("UnboxAnimal") == 0, "unboxed while a keeper moves it"
    bg.execute("job[52] = nil")
    advance(bh, bg, 12)
    assert gb.count("UnboxAnimal", 52) == 1, "copy left in its crate while the host's is out"
    assert abs(bg.eval("pos[1052][1]") - 10) < 0.05, "let out, but not following the host"
    bh.execute("boxed[11] = true")
    hb.setPos(1011, 0, 0.1, 0)  # live: a crate can report the map origin
    advance(bh, bg, 4)
    assert abs(bg.eval("pos[1052][1]") - 10) < 0.05, "animal thrown to the host's crate position"
    bg.execute("boxed[52] = true")
    advance(bh, bg, 12)
    assert gb.count("UnboxAnimal", 52) == 1, "unboxed although the host's is still crated"

    # 9) a visual parented to something else (live: an aardvark): SetTransform takes the parent's space
    ph, pg = peer("host"), peer("client")
    ph.globals().addAnimal(11, "Aardvark", "guid-a", 10, 10)
    pg.globals().addAnimal(52, "Aardvark", "guid-a", 40, 40)
    pg.execute("pos[9000] = {100, 0, 0}; parentOf = {[1052] = 9000}")
    advance(ph, pg, 3)
    assert abs(pg.eval("pos[1052][1]") - (10 - 100)) < 0.05, "world pose written into a parented visual"

    for rt in (host, guest, opt_h, opt_g, tier_h, bh, bg, ph, pg):
        assert not rt.globals().hasLog("error"), list(rt.globals().log.values())
    print("ok: mob sync (bind, overlay, staff, reconcile, quiet, trust, lod, crates, parented)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
