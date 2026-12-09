"""Offline test for src/ovl_mod/pz2coop.conflictsync.lua and pz2coop.driftsync.lua
(run: python tools/test_drift_conflict.py).

Both modules are loaded twice (a host and a guest copy), each against its own stub zoo (Bridge, BuildSync,
RegionSync, TerrainSync); packets are handed between them by hand.

ConflictSync (host only):
  1) Edits are ignored on a guest, without q, or as the host's own repair (rp = 1).
  2) Two path edits in one area made without seeing each other -> one repair after 1.5 s quiet, area in metres.
     An edit that had seen the other, or another area, is no conflict.
  3) Touching repairs merge; a repair larger than 200 m is reported instead of sent.
  4) More than 20 conflicts a minute from one guest are reported, not repaired.
  5) Moves: the later of two unseen moves of one object loses and its copy is removed; delete vs move is reported;
     delete vs delete is no conflict.
  6) ForgetSlot clears a player's edits; a lost peer drops pending repairs.

DriftSync:
  7) The host sends a digest of an edited cell 8 s after the edit; equal zoos compare clean (nothing sent).
  8) A missing object is reported twice (first, then for real); the host rechecks first, then reports.
     Offsets within 60 cm match, 100 cm does not.
  9) A missing path is repaired by the host through ConflictSync (at most 2 per cell, then reported).
 10) A guest with other edit counts does not compare; skipped areas are not sent; bad digests are dropped.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCES = {
    "PZ2Coop.ConflictSync": (ROOT / "src" / "ovl_mod" / "pz2coop.conflictsync.lua").read_text(encoding="utf-8"),
    "PZ2Coop.DriftSync": (ROOT / "src" / "ovl_mod" / "pz2coop.driftsync.lua").read_text(encoding="utf-8"),
}

HARNESS = r"""
api = {json = {GetArrayMetatable = function() return {} end}}

-- One zoo: its stubs and the two real modules loaded against them.
function World(sRole)
  local w = {role = sRole, connected = true, idle = true, base = {5, 3}, players = {[0] = {sId = "h"}, [1] = {sId = "g"}},
    objs = {}, posts = {}, paths = {}, packets = {}, log = {}, repairs = {}, removed = {}, reports = {}}
  local Bridge = {
    Log = function(s) table.insert(w.log, s) end,
    GetRole = function() return w.role end,
    IsLoopback = function() return false end,
    IsPeerConnected = function() return w.connected end,
    IsApplying = function() return false end,
    IsFenced = function() return false end,
    GetPlayers = function() return w.players end,
    GetBase = function() return w.base end,
    SendPacket = function(n, f, d) table.insert(w.packets, {n = n, d = d}) return true end,
  }
  local Near = function(t, x, z, r) return math.abs(t.x - x) <= r and math.abs(t.z - z) <= r end
  local BuildSync = {
    IsIdle = function() return w.idle end,
    AreaAround = function(x, z, r) return {x0 = x - r, x1 = x + r, z0 = z - r, z1 = z + r} end,
    RemoveMoved = function(d, fn) table.insert(w.removed, d.mv) end,
    Yielding_ListNear = function(x, y, z, r)
      local t = {}
      for _, o in ipairs(w.objs) do if Near(o, x, z, r) then table.insert(t, o) end end
      return t, w.truncated == true
    end,
    HasObjects = function(x, y, z, r)
      for _, o in ipairs(w.objs) do if Near(o, x, z, r) then return true end end
      return false
    end,
  }
  local RegionSync = {
    IsIdle = function() return w.idle end,
    GroundY = function() return 0 end,
    ListPosts = function() return w.posts end,
    HasPath = function(r) -- r in metres, paths are {x, z} in metres
      for _, p in ipairs(w.paths) do
        if p.x >= r.x0 and p.x <= r.x1 and p.z >= r.z0 and p.z <= r.z1 then return true end
      end
      return false
    end,
    SendRepair = function(r, bPath, bFence, fn) table.insert(w.repairs, {r = r, bPath = bPath, bFence = bFence}) end,
  }
  local TerrainSync = {IsIdle = function() return w.idle end, PacketArea = function() return nil end}
  local stubs = {["PZ2Coop.Bridge"] = Bridge, ["PZ2Coop.BuildSync"] = BuildSync, ["PZ2Coop.RegionSync"] = RegionSync,
    ["PZ2Coop.TerrainSync"] = TerrainSync}
  local prev = require
  require = function(name)
    if stubs[name] then return stubs[name] end
    if SOURCES[name] then
      local mod
      local prevModule = module
      module = function() mod = {} return mod end
      load(SOURCES[name], name)()
      module = prevModule
      stubs[name] = mod
      return mod
    end
    error("module not stubbed: " .. name)
  end
  w.Conflict = require("PZ2Coop.ConflictSync")
  w.Drift = require("PZ2Coop.DriftSync")
  require = prev
  w.Conflict.SetReportListener(function(tSlots, sWhat) table.insert(w.reports, sWhat) end)
  w.dump = function() return table.concat(w.log, "\n") end
  return w
end
"""

CONFLICT = r"""
local h = World("host")
local C = h.Conflict
local function tick(n) for _ = 1, n do C.Update(0.25) end end
local function path(q, b, x0, x1, extra)
  local d = {k = "path", q = q, b = b, x0 = x0, x1 = x1, z0 = 0, z1 = 1000, y0 = 0, y1 = 100}
  for k, v in pairs(extra or {}) do d[k] = v end
  return d
end

-- 1) ignored edits
h.role = "client"
C.OnEdit(0, 0x22, path(1, {0, 0}, 0, 1000))
C.OnEdit(1, 0x22, path(1, {0, 0}, 0, 1000))
h.role = "host"
C.OnEdit(0, 0x22, {k = "path", b = {0, 0}, x0 = 0, x1 = 1000, z0 = 0, z1 = 1000})
C.OnEdit(1, 0x22, {k = "path", b = {0, 0}, x0 = 0, x1 = 1000, z0 = 0, z1 = 1000})
C.OnEdit(0, 0x22, path(1, {0, 0}, 0, 1000, {rp = 1}))
C.OnEdit(1, 0x22, path(1, {0, 0}, 0, 1000))
tick(10)
assert(C.IsIdle() and #h.repairs == 0, "an ignored edit caused a repair:\n" .. h.dump())

-- 2) unseen overlapping path edits -> one repair after quiet
C.Reset()
C.OnEdit(0, 0x22, path(1, {0, 0}, 0, 1000))
C.OnEdit(1, 0x22, path(1, {1, 0}, 500, 1500)) -- had seen the host's edit
assert(C.IsIdle(), "a seen edit conflicted")
C.OnEdit(1, 0x22, path(2, {0, 0}, 5000, 6000)) -- another area
assert(C.IsIdle(), "edits in different areas conflicted")
C.OnEdit(1, 0x22, path(3, {0, 0}, 800, 1800)) -- unseen, overlapping
assert(not C.IsIdle(), "unseen overlapping path edits did not conflict:\n" .. h.dump())
tick(5) -- 1.25 s
assert(#h.repairs == 0, "repair sent before the area was quiet")
h.idle = false
tick(4)
assert(#h.repairs == 0, "repair sent while edits were still applying")
h.idle = true
tick(1)
assert(#h.repairs == 1 and C.CountRepairs() == 1, "expected one repair, got " .. #h.repairs .. ":\n" .. h.dump())
local r = h.repairs[1]
assert(r.r.x0 == 0 and r.r.x1 == 18 and r.r.z0 == 0 and r.r.z1 == 10 and r.r.y0 == 0 and r.r.y1 == 1 and r.bPath,
  "repair area: " .. r.r.x0 .. ".." .. r.r.x1 .. " y " .. r.r.y0 .. ".." .. r.r.y1)
assert(C.IsIdle(), "repair not taken off the queue")

-- 3) merge; large area reported
C.Reset()
h.repairs = {}
C.RequestRepair({x0 = 0, x1 = 1000, z0 = 0, z1 = 1000}, nil, nil, true, false, {[1] = true})
C.RequestRepair({x0 = 3000, x1 = 4000, z0 = 0, z1 = 1000}, nil, nil, false, true, {[2] = true})
C.RequestRepair({x0 = 900, x1 = 3100, z0 = 0, z1 = 1000}, nil, nil, false, false, {[1] = true}) -- bridges both
tick(8)
assert(#h.repairs == 1, "touching repairs did not merge: " .. #h.repairs)
r = h.repairs[1]
assert(r.r.x0 == 0 and r.r.x1 == 40 and r.bPath and r.bFence and r.r.y0 == -1000 and r.r.y1 == 1000, "merged repair")
h.reports = {}
C.RequestRepair({x0 = 0, x1 = 25000, z0 = 0, z1 = 1000}, nil, nil, true, false, {[1] = true})
tick(8)
assert(#h.repairs == 1 and h.reports[1] == "edits in a large area", "a large repair was sent")

-- 4) repair budget per guest
C.Reset()
h.repairs, h.reports = {}, {}
C.OnEdit(0, 0x22, path(1, {0, 0}, 0, 1000))
for q = 1, 21 do
  C.OnEdit(1, 0x22, path(q, {0, 0}, 0, 1000))
end
assert(#h.reports == 1 and h.reports[1] == "edits", "conflict 21 in a minute was not reported: " .. #h.reports)
tick(8)
assert(#h.repairs == 1, "merged repairs of one area: " .. #h.repairs)

-- 5) moves and deletes
C.Reset()
h.reports = {}
local spot = {n = "Bench", x = 100, y = 0, z = 100}
local function at(t, extra)
  local d = {}
  for k, v in pairs(spot) do d[k] = v end
  for k, v in pairs(t) do d[k] = v end
  for k, v in pairs(extra or {}) do d[k] = v end
  return d
end
C.OnEdit(0, 0x21, at({q = 1, b = {0, 0}, mv = 4}))
C.OnEdit(1, 0x21, at({q = 1, b = {0, 0}, mv = 7}, {x = 110})) -- same object, 10 cm off, unseen
assert(#h.removed == 0, "removed before the loser's placement arrived")
C.OnEdit(1, 0x20, {q = 2, mv = 7})
assert(#h.removed == 1 and h.removed[1] == 7, "the losing move's copy was not removed:\n" .. h.dump())
C.OnEdit(1, 0x20, {q = 3, mv = 7})
assert(#h.removed == 1, "a lost move was removed twice")
C.OnEdit(1, 0x21, at({q = 4, b = {0, 0}, mv = 9}, {n = "Lamp"})) -- other object
C.OnEdit(1, 0x20, {q = 5, mv = 9})
assert(#h.removed == 1, "a move of another object lost")
C.Reset()
C.OnEdit(0, 0x21, at({q = 1, b = {0, 0}, mv = 4}))
C.OnEdit(1, 0x21, at({q = 1, b = {0, 0}})) -- guest deletes what the host moved
assert(h.reports[1] == "deleted/moved object", "delete vs move not reported")
C.OnEdit(0, 0x20, {q = 2, mv = 4})
assert(#h.removed == 2 and h.removed[2] == 4, "the move a delete raced was not removed")
C.Reset()
h.reports = {}
C.OnEdit(0, 0x21, at({q = 1, b = {0, 0}}))
C.OnEdit(1, 0x21, at({q = 1, b = {0, 0}}))
assert(#h.reports == 0 and C.IsIdle(), "delete vs delete conflicted")
-- BLD-05: gmove with mv set must NOT be short-circuited before EntryOf; peer building nearby must NOT conflict with a move
C.Reset()
h.reports, h.removed = {}, {}
C.OnEdit(0, 0x20, {k = "gmove", q = 1, b = {0, 0}, mv = 11, x = 1000, y = 0, z = 1000, nx = 2000, ny = 0, nz = 1000})
C.OnEdit(1, 0x20, {k = "p", n = "Lamp_Near", q = 1, b = {0, 0}, x = 1050, y = 0, z = 1000}) -- peer places nearby: no conflict
assert(#h.reports == 0 and #h.removed == 0, "BLD-05: peer build nearby falsely conflicted with gmove")
C.OnEdit(1, 0x20, {k = "gmove", q = 2, b = {0, 0}, mv = 12, x = 1005, y = 0, z = 1000, nx = 3000, ny = 0, nz = 1000}) -- same group moved concurrently
assert(#h.reports == 1 and h.reports[1] == "moved object", "BLD-05: concurrent gmove with mv was skipped before EntryOf")
-- BLD-14: host RemoveMoved repair delete carries rp=1 and never re-enters ConflictSync as a conflicting delete
C.Reset()
h.reports, h.removed = {}, {}
C.OnEdit(1, 0x21, at({q = 1, b = {0, 0}, mv = 21}))
C.OnEdit(0, 0x21, at({q = 1, b = {0, 0}, rp = 1}))
assert(#h.reports == 0 and #h.removed == 0, "BLD-14: host rp=1 repair delete falsely triggered conflict")

-- 6) ForgetSlot, lost peer
C.Reset()
h.repairs = {}
C.OnEdit(1, 0x22, path(1, {0, 0}, 0, 1000))
C.ForgetSlot(1)
C.OnEdit(0, 0x22, path(1, {0, 0}, 0, 1000))
assert(C.IsIdle(), "a forgotten player's edit still conflicted")
C.OnEdit(1, 0x22, path(1, {0, 0}, 0, 1000))
assert(not C.IsIdle(), "no conflict after ForgetSlot")
h.connected = false
tick(8)
h.connected = true
assert(C.IsIdle() and #h.repairs == 0, "repairs kept or sent without a peer")
return "ok: conflict sync"
"""

DRIFT = r"""
local h, g = World("host"), World("client")
local function run(w, n) for _ = 1, n do w.Drift.Update(0.25) w.Conflict.Update(0.25) end end
local function digest()
  -- host: the cell around (5 m, 5 m) was edited; its digest is sent 8 s later
  h.packets = {}
  h.Drift.NoteArea({x0 = 500, x1 = 600, z0 = 500, z1 = 600})
  run(h, 31)
  assert(#h.packets == 0, "digest sent before the edit delay")
  run(h, 40)
  assert(#h.packets == 1 and h.packets[1].n == 0x30 and h.packets[1].d.k == "digest", "no digest:\n" .. h.dump())
  return h.packets[1].d
end
local function compare(d)
  g.packets = {}
  assert(g.Drift.OnPacket({nType = 0x30, nSender = 0, tData = d}) == true)
  local _, nBefore = g.Drift.Counts()
  run(g, 40)
  local _, nAfter = g.Drift.Counts()
  return nAfter - nBefore
end
local function report(w) -- the guest's drift packets, handed to the host
  local t = {}
  for _, p in ipairs(g.packets) do
    if p.n == 0x12 and p.d.op == "drift" then table.insert(t, p.d) end
  end
  return t
end
local function zoo(w, dx)
  w.objs = {{sName = "Bench", x = 500 + (dx or 0), y = 0, z = 700}, {sName = "", x = 1500, y = 0, z = 1500}}
  w.posts = {{sName = "", x = 900, y = 0, z = 900}} -- as RegionSync.ListPosts
  w.paths = {}
  for i = 3, 8 do table.insert(w.paths, {x = 2 * i + 1, z = 11}) end -- 2 m sample centres
end
zoo(h)
zoo(g)

-- 7) equal zoos
local d = digest()
assert(d.x == 0 and d.z == 0 and d.y == 0 and #d.o == 8 and #d.f == 3 and #d.p == 256, "digest shape")
assert(compare(d) == 1, "equal zoos not compared:\n" .. g.dump())
assert(#report() == 0, "equal zoos differ:\n" .. g.dump())

-- 8) missing / moved object
g.objs[1].x = 540 -- 40 cm off: within tolerance
assert(compare(d) == 1 and #report() == 0, "40 cm offset reported")
g.objs[1].x = 600 -- 100 cm off
compare(d)
local t = report()
assert(#t == 1 and t[1].w == "object" and t[1].first == true and t[1].cx == 0 and t[1].cz == 0,
  "first object difference not sent:\n" .. g.dump())
h.reports = {}
local fnReport = function(tSlots, sWhat) table.insert(h.reports, sWhat) end
h.Drift.OnReport(t[1], 1, fnReport)
assert(#h.reports == 0, "a first look was reported")
h.packets = {}
run(h, 19)
assert(#h.packets == 0, "rechecked before 5 s")
run(h, 30) -- recheck after 5 s
assert(#h.packets == 1, "host did not recheck the cell")
compare(h.packets[1].d)
t = report()
assert(#t == 1 and t[1].w == "object" and t[1].first == false, "second object difference not sent")
h.Drift.OnReport(t[1], 1, fnReport)
assert(h.reports[1] == "objects", "object drift not reported to the host")
compare(d)
assert(#report() == 0, "a told difference was sent again")
g.objs[1].x = 500
compare(d)
g.objs[1].x = 600
compare(d)
assert(#report() == 1 and report()[1].first == true, "a fixed then broken cell did not start over")
g.objs[1].x = 500

-- 9) missing path -> repair through ConflictSync, at most 2 per cell
g.paths = {}
compare(d)
t = report()
assert(#t == 1 and t[1].w == "path", "missing path not found:\n" .. g.dump())
h.reports, h.repairs = {}, {}
local miss = {k = "session", op = "drift", cx = 0, cz = 0, w = "path", first = false}
h.Drift.OnReport(miss, 1, fnReport)
run(h, 8)
assert(#h.repairs == 1 and h.repairs[1].bPath and h.repairs[1].r.x0 == 0 and h.repairs[1].r.x1 == 32 and
  h.repairs[1].r.y0 == -25 and h.repairs[1].r.y1 == 25, "path drift not repaired:\n" .. h.dump())
h.Drift.OnReport(miss, 1, fnReport)
run(h, 8)
h.Drift.OnReport(miss, 1, fnReport)
run(h, 8)
assert(#h.repairs == 2 and h.reports[1] == "paths", "third path repair of one cell not reported")
h.Drift.ForgetSlot(1)
h.Drift.OnReport(miss, 1, fnReport)
run(h, 8)
assert(#h.repairs == 3, "ForgetSlot kept the repair count")
assert(h.Drift.OnReport(miss, 0, fnReport) == nil and #h.repairs == 3, "the host's own report was taken")
h.Drift.OnReport({cx = 1.5, cz = 0, w = "path"}, 1, fnReport)
run(h, 8)
assert(#h.repairs == 3, "a fractional cell was repaired")
zoo(g)

-- 10) other edit counts, skipped areas, bad digests
g.base = {5, 4}
assert(compare(d) == 0, "compared with other edit counts")
g.base = {5, 3}
h.Drift.SkipArea({x0 = 0, x1 = 100, z0 = 0, z1 = 100})
h.packets = {}
h.Drift.NoteArea({x0 = 500, x1 = 600, z0 = 500, z1 = 600})
run(h, 71)
assert(#h.packets == 0, "a skipped area was sent")
h.Drift.ClearSkips()
local bad = {}
for k, v in pairs(d) do bad[k] = v end
bad.p = "0101"
assert(compare(bad) == 0, "a digest with a short path list was compared")
bad.p, bad.o = d.p, {1, 2, 3, 4}
assert(compare(bad) == 0, "a digest with an unnamed object was compared")
assert(g.Drift.OnPacket({nType = 0x30, nSender = 1, tData = d}) == true)
run(g, 40)
assert(g.Drift.OnPacket({nType = 0x31, nSender = 0, tData = d}) == false, "another packet type was taken")
assert(g.Drift.OnPacket({nType = 0x30, nSender = 0, tData = {k = "research"}}) == false, "another 0x30 kind was taken")
local _, nCompared = g.Drift.Counts()
assert(compare(d) == 1, "a good digest after bad ones was not compared")

-- 11) PERF-01: truncated spatial query (>4096 hits) must NEVER send a truncated digest or emit false-positive drift!
h.packets = {}
h.truncated = true
h.Drift.NoteArea({x0 = 500, x1 = 600, z0 = 500, z1 = 600})
run(h, 71)
assert(#h.packets == 0, "PERF-01: host sent a truncated cell digest (would cause 441-515 false-positive missing objects!)")
h.truncated = false
g.truncated = true
g.objs = {}
assert(compare(d) == 0 and #report() == 0, "PERF-01: guest compared a truncated cell and emitted false-positive drift!")
g.truncated = false

-- 12) PERF-01: dense synced cell (500 objects) compares cleanly with 0 false positives and fast O(N+M) compare
h.objs, g.objs = {}, {}
for i = 1, 500 do
  local ox = 100 + (i % 25) * 120
  local oz = 100 + math.floor(i / 25) * 140
  table.insert(h.objs, {sName = "Nature_Rock_" .. (i % 5), x = ox, y = 0, z = oz})
  table.insert(g.objs, {sName = "Nature_Rock_" .. (i % 5), x = ox + 5, y = 0, z = oz - 5})
end
local dDense = digest()
assert(#dDense.o == 500 * 4, "dense digest missing objects: " .. #dDense.o)
assert(compare(dDense) == 1 and #report() == 0, "PERF-01: synced dense cell (500 objs) reported false-positive drift")
return "ok: drift sync (" .. nCompared + 2 .. " compares)"
"""


def main() -> int:
    for name, checks in (("conflict", CONFLICT), ("drift", DRIFT)):
        lua = lupa.LuaRuntime()
        sources = lua.table()
        for module, text in SOURCES.items():
            sources[module] = text
        lua.globals().SOURCES = sources
        try:
            print(lua.execute(HARNESS + checks))
        except lupa.LuaError as error:
            print(f"FAIL ({name}):", error)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
