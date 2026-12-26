"""Offline smoke test for src/ovl_mod/pz2coop.terrainsync.lua (run: python tools/test_terrainsync.py).

Verifies:
  1) TerrainEditMode.TransitionIn wraps self.GameTerrainAPI.
  2) Hover previews (bMouseHeld == false) are NOT sent.
  3) Held brush dabs (pushpull, flatten, paint) batch into packet 0x23 {k="terrain", dabs={...}}.
  4) Remote 0x23 replays all validated dabs via CreateTerrainUndoOperationsHierarchy + undo preview/commit,
     applying loopback ox shift cleanly.
  5) Echo guard prevents re-sending during apply, and unknown/malformed ops are safely dropped.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCES = {
    "PZ2Coop.BuildSync": (ROOT / "src" / "ovl_mod" / "pz2coop.buildsync.lua").read_text(encoding="utf-8"),
    "PZ2Coop.TerrainSync": (ROOT / "src" / "ovl_mod" / "pz2coop.terrainsync.lua").read_text(encoding="utf-8"),
}

HARNESS = r"""
log, packets, calls = {}, {}, {}
local function call(name, ...) table.insert(calls, {name = name, args = {...}}) end
local function vec(x, y, z)
  return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end}
end
local rawGameTerrain = {
  CheckLakesMode_Off = 0,
  PaintVoxelColoursMode_Lerp = 1,
  SetTerrainEditOpCollisionFlags = function(_, ...) call("SetCollisionFlags", ...) end,
  AddPushPullWithLakeSupportToChangeList = function(_, clh, pinch, lake, vPos, sz, inten, q)
    call("AddPushPull", vPos:GetX(), vPos:GetY(), vPos:GetZ(), sz, inten)
  end,
  AddPlaneFlattenWithLakeSupportToChangeList = function(_, clh, lake, vPos, sz, inten, vDir, vOrig, q)
    call("AddFlatten", vPos:GetX(), vPos:GetY(), vPos:GetZ(), sz, inten, vOrig:GetX())
  end,
  AddPaintVoxelColoursToChangeList = function(_, op, vPos, sz, inten, a, layer, b, mode, keep)
    call("AddPaint", vPos:GetX(), vPos:GetZ(), layer, keep)
  end,
}
local tWorldAPIs = {
  gameterrain = rawGameTerrain,
  editors = {
    CreateUndoOperationsHierarchy = function() return {} end,
    CreateTerrainUndoOperationsHierarchy = function()
      call("CreateTerrainHierarchy")
      return {
        GetFullUndoChangeList = function() return {kind = "terrain_cl"} end,
        GetTerrainEditOperation = function() return {kind = "terrain_op"} end,
      }
    end,
  },
  scenery_group = {TryGetBuildingGroupForPart = function() end, CalculateBuildingGroupAABB = function() end},
  placement = {GetPartResourceName = function() end},
  facilities = {GetAllHabitatsEntityIDs = function() return {} end},
}
api = {
  world = {GetWorldAPIs = function() return tWorldAPIs end},
  json = {GetArrayMetatable = function() return {} end},
  undo = {
    PreviewChangeList = function(cl) call("PreviewChangeList", cl) return {}, {} end,
    IsOperationComplete = function() return true end,
    CanCommitPreview = function() return true end,
    CommitPreview = function() call("CommitPreview") return {} end,
    CancelPreview = function() return {} end,
    Checkpoint = function() end,
    ClearHistory = function() end,
    IsPreviewingChangeList = function() return false end,
    IsBusy = function() return false end,
  },
  messaging = setmetatable({
    RegisterReceiver = function() end,
    UnregisterReceiver = function() end,
  }, {__index = function(_, k) return k end}),
}
applying = false
local Bridge = {
  Log = function(s) table.insert(log, s) end,
  Flush = function() end,
  IsApplying = function() return applying end,
  GetBase = function() return nil end,
  BeginApply = function() applying = true end,
  EndApply = function() applying = false end,
  GetPrefix = function() return "/run/PZ2Coop/" end,
  SendPacket = function(n, f, d) table.insert(packets, {n = n, f = f, d = d}) end,
  SendOwnEdit = function(n, f, d) table.insert(packets, {n = n, f = f, d = d}) end,
}
local function vec2(x, y)
  return {GetX = function() return x end, GetY = function() return y end}
end
local TerrainEditMode = {
  TransitionIn = function(self) self.GameTerrainAPI = rawGameTerrain end,
  TransitionOut = function(self) end,
  Advance = function(self, dt) call("VanillaTerrainAdvance", dt) end,
}
local TerrainShapeStampMode = {
  TransitionIn = function(self) end,
  TransitionOut = function(self) end,
  FeaturePlaced = function(self, ...) call("VanillaShapePlaced", ...) end,
}
local stubs = {
  Vector2 = {new = function(_, x, y) return vec2(x, y) end},
  Vector3 = {new = function(_, x, y, z) return vec(x, y, z) end},
  TransformQ = {FromOrPos = function(q, v) return {q = q, pos = v, GetPos = function() return v end, GetOrientation = function() return q end} end},
  Quaternion = {new = function(_, x, y, z, w) return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end, GetW = function() return w end} end,
    FromYawPitchRoll = function(v) return {ypr = v} end,
    Identity = {GetX = function() return 0 end, GetY = function() return 0 end, GetZ = function() return 0 end, GetW = function() return 1 end}},
  ["PZ2Coop.Bridge"] = Bridge,
  ["Editors.Scenery.SceneryEditHelper"] = {},
  ["Editors.Terrain.TerrainEditMode"] = TerrainEditMode,
  ["Editors.Terrain.TerrainShapeStampMode"] = TerrainShapeStampMode,
}
local loaded = {}
require = function(name)
  if stubs[name] then return stubs[name] end
  if loaded[name] then return loaded[name] end
  if SOURCES[name] then
    local mod
    local prev = module
    module = function() mod = {} return mod end
    load(SOURCES[name], name)()
    module = prev
    loaded[name] = mod
    return mod
  end
  error("module not stubbed: " .. name)
end
local BuildSync = require("PZ2Coop.BuildSync")
local TerrainSync = require("PZ2Coop.TerrainSync")
"""

CHECKS = r"""
local function count(name) local n = 0 for _, c in ipairs(calls) do if c.name == name then n = n + 1 end end return n end
local function lastCall(name) local r = nil for _, c in ipairs(calls) do if c.name == name then r = c end end return r end
local function dump() return table.concat(log, "\n") end
local function tick(n) for _ = 1, n or 1 do BuildSync.Update(0.05, true) TerrainSync.Update(0.05, true) end end

BuildSync.Install(function() end)
TerrainSync.Install()

local mode = {bMouseHeld = false}
TerrainEditMode.TransitionIn(mode)
assert(mode.GameTerrainAPI ~= rawGameTerrain, "TerrainEditMode.GameTerrainAPI not wrapped")

-- 1) Hover preview (bMouseHeld == false) must NOT send
mode.GameTerrainAPI:AddPushPullWithLakeSupportToChangeList({}, nil, nil, vec(10, 2, 20), 4.0, 0.5, 0)
tick(5)
assert(#packets == 0, "hover preview sent a terrain packet")

-- 2) Held brush dabs batch into 0x23
mode.bMouseHeld = true
mode.GameTerrainAPI:AddPushPullWithLakeSupportToChangeList({}, nil, nil, vec(10, 2, 20), 4.0, 0.5, 0)
mode.GameTerrainAPI:AddPlaneFlattenWithLakeSupportToChangeList({}, nil, vec(12, 2, 20), 5.0, 0.8, vec(0, 1, 0), vec(12, 2, 20), 0)
mode.GameTerrainAPI:AddPaintVoxelColoursToChangeList({}, vec(14, 2, 20), 3.0, 0.6, 1, 3, 1, 1, true)
mode.bMouseHeld = false
tick(2)
assert(#packets == 1, "expected 1 batched terrain packet, got " .. #packets)
local p = packets[1]
assert(p.n == 0x23 and p.d.k == "terrain" and #p.d.dabs == 3, "bad terrain packet payload")
assert(p.d.dabs[1].op == "pushpull" and p.d.dabs[1].x == 1000 and p.d.dabs[1].sz == 400, "bad pushpull dab")
assert(p.d.dabs[2].op == "flatten" and p.d.dabs[2].ox0 == 1200, "bad flatten dab")
assert(p.d.dabs[3].op == "paint" and p.d.dabs[3].layer == 3 and p.d.dabs[3].keep == 1, "bad paint dab")

-- 3) Remote 0x23 applies with loopback ox (+50 m = 5000 cm)
calls = {}
p.d.ox = 5000
assert(TerrainSync.OnPacket({nType = 0x23, tData = p.d}) == true)
tick(6)
assert(count("CreateTerrainHierarchy") == 1 and count("CommitPreview") == 1, "terrain stroke not committed:\n" .. dump())
assert(count("AddPushPull") == 1 and count("AddFlatten") == 1 and count("AddPaint") == 1, "not all dabs replayed")
assert(math.abs(lastCall("AddPushPull").args[1] - 60.0) < 0.01, "ox shift not applied to pushpull")
assert(math.abs(lastCall("AddFlatten").args[6] - 62.0) < 0.01, "ox shift not applied to flatten origin")

-- 4) Unknown / malicious op dropped safely
calls = {}
TerrainSync.OnPacket({nType = 0x23, tData = {k = "terrain", dabs = {{op = "evil_op", x = 0, y = 0, z = 0, sz = 100, int = 100}}}})
tick(6)
assert(count("CommitPreview") == 0, "invalid terrain op should not commit")

-- 5) Concurrent terrain safety: while local player holds terrain brush (bMouseHeld == true),
--    remote strokes MUST wait in queue (zero concurrent PreviewChangeList) and drain once released
calls = {}
mode.bMouseHeld = true
assert(TerrainSync.OnPacket({nType = 0x23, tData = {k = "terrain", dabs = {{op = "pushpull", x = 1000, y = 200, z = 2000, sz = 12000, int = 100}}}}) == true)
tick(10)
assert(count("PreviewChangeList") == 0 and count("CommitPreview") == 0,
  "regression: remote terrain preview ran while local player was sculpting! previews=" .. count("PreviewChangeList"))
mode.bMouseHeld = false
tick(10)
assert(count("CommitPreview") == 1 and count("AddPushPull") == 1,
  "deferred terrain stroke failed to drain after local brush release:\n" .. dump())
assert(math.abs(lastCall("AddPushPull").args[4] - 120.0) < 0.01,
  "large brush size (120 m) was clamped! got " .. tostring(lastCall("AddPushPull").args[4]))

-- 6) Shape stamp send & replay
packets, calls = {}, {}
tWorldAPIs.editors.CreateUndoOperationsHierarchy = function()
  call("CreateShapeHierarchy")
  return {
    GetFullUndoChangeList = function() return {kind = "shape_cl"} end,
    GetTerrainEditOperation = function() return {kind = "shape_op"} end,
    CreateTerrainShapeStamp = function(_, shape, vSize, bFill, nAng)
      call("CreateTerrainShapeStamp", shape, vSize:GetX(), vSize:GetY(), vSize:GetZ(), bFill, nAng)
      return {SetTransform = function(_, tr) call("StampSetTransform", tr.pos:GetX(), tr.pos:GetZ()) end}
    end,
  }
end
local stampMode = {
  sShapeType = "cube",
  bFill = true,
  vSize = vec(30, 15, 30),
  nWedgeAngle = 0,
  lastCommittedTransform = {
    GetPos = function() return vec(40, 2, 50) end,
    GetOr = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end,
  },
}
TerrainShapeStampMode.TransitionIn(stampMode)
TerrainShapeStampMode.FeaturePlaced(stampMode)
assert(#packets == 1 and packets[1].d.k == "terrain" and packets[1].d.op == "shapestamp" and packets[1].d.shape == "cube",
  "shape stamp packet missing:\n" .. dump())
TerrainShapeStampMode.TransitionOut(stampMode)
local sp = packets[1]
sp.d.ox = 5000
assert(TerrainSync.OnPacket({nType = 0x23, tData = sp.d}) == true)
tick(10)
assert(count("CreateTerrainShapeStamp") == 1 and count("CommitPreview") == 1,
  "remote shape stamp did not apply:\n" .. dump())
assert(math.abs(lastCall("StampSetTransform").args[1] - 90.0) < 0.01, "shape stamp ox shift wrong")

-- TER-01 author: Ctrl+Z / Ctrl+Y on an own stamp runs the game's undo here and tells the friend which stamp.
assert(math.type(sp.d.id) == "integer", "stamp packet carries no id")
local tHist, tUndone, nUndos, nRedos, nClears = {}, {}, 0, 0, 0
api.undo.Checkpoint = function(t) table.insert(tHist, t) tUndone = {} end
api.undo.Undo = function() nUndos = nUndos + 1 table.insert(tUndone, table.remove(tHist)) return {} end
api.undo.Redo = function() nRedos = nRedos + 1 table.insert(tHist, table.remove(tUndone)) return {} end
api.undo.GetCheckpointData = function() return tHist[#tHist] end
api.undo.GetUndoneCheckpointData = function() return tUndone[#tUndone] end
api.undo.ClearHistory = function() nClears = nClears + 1 tHist, tUndone = {}, {} end
api.undo.CanUndo = function() return #tHist > 0 end
api.undo.CanRedo = function() return #tUndone > 0 end

-- TER-01 friend: the mirrored stamp stays in the history, tagged, and only that exact stamp is undone / redone.
tick(25)
local tStamp = {k = "terrain", op = "shapestamp", shape = "cube", id = 7,
  x = 3000, y = 200, z = 3000, yaw = 0, pitch = 0, roll = 0, sx = 400, sy = 400, sz = 400, fill = 1, ang = 0}
assert(TerrainSync.OnPacket({nType = 0x23, nSender = 1, tData = tStamp}) == true)
tick(15)
assert(#tHist == 1 and tHist[1].sStamp == "1:7" and nClears == 0,
  "TER-01: remote stamp not left tagged in the undo history:\n" .. dump())
local Feed = function(op, id)
  TerrainSync.OnPacket({nType = 0x23, nSender = 1, tData = {k = "terrain", op = op, id = id, x = 3000, y = 200, z = 3000}})
  tick(15)
end
Feed("stampundo", 7)
assert(nUndos == 1 and #tHist == 0, "TER-01: friend's stamp undo not applied:\n" .. dump())
Feed("stampredo", 7)
assert(nRedos == 1 and #tHist == 1, "TER-01: friend's stamp redo not applied:\n" .. dump())
Feed("stampundo", 8)
assert(nUndos == 1, "TER-01: undid something other than the named stamp")

-- The ground packet of an undo: every height as wanted, and the friend's PC makes the very same dabs in the same order.
local Flattens = function()
  local t = {}
  for _, c in ipairs(calls) do
    if c.name == "AddFlatten" then
      table.insert(t, table.concat({c.args[1], c.args[2], c.args[3], c.args[4]}, ","))
    end
  end
  return t
end
local CheckGround = function(_nFrom, _nWantCm, _sWhat)
  tick(40)
  local tNew, nWant = {}, 0
  for i = _nFrom + 1, #packets do
    local d = packets[i].d
    assert(d.k == "terrain" and (d.op == "ground" and #d.cells >= 3 and #d.cells % 3 == 0 or d.dabs ~= nil),
      _sWhat .. ": not a ground packet:\n" .. dump())
    table.insert(tNew, d)
    nWant = nWant + (d.op == "ground" and #d.cells / 3 * d.n or 0)
  end
  local bAll = false
  for _, d in ipairs(tNew) do
    local bThis = d.op == "ground"
    for i = 3, bThis and #d.cells or 0, 3 do
      bThis = bThis and d.cells[i] == _nWantCm
    end
    bAll = bAll or bThis
  end
  assert(bAll, _sWhat .. ": no ground packet with the wanted heights:\n" .. dump())
  local tOwn, nCommits = Flattens(), count("CommitPreview")
  calls = {}
  for _, d in ipairs(tNew) do
    assert(TerrainSync.OnPacket({nType = 0x23, tData = d}) == true)
  end
  tick(60)
  local tFriend = Flattens()
  assert(#tOwn == nWant and table.concat(tOwn, ";") == table.concat(tFriend, ";") and count("CommitPreview") == nCommits,
    _sWhat .. ": the friend's ground is made differently: " .. #tOwn .. " / " .. #tFriend .. " dabs, want " .. nWant)
  calls = {}
end

-- 6) Terrain brush stroke undo: pre-stroke RayCast heights are captured and replayed as flatten dabs on Ctrl+Z
local nGroundHeight = 2.0
tWorldAPIs.CameraModeManager = {GetVoxelTerrainID = function() return 1 end}
tWorldAPIs.voxelterrain = {
  RayCast = function(_, _, _, _, _) return 400.0 - nGroundHeight end,
}
-- like the game: a flatten levels the ground. nLeftOver: how far off the first tries leave it.
local nLeftOver, nTries = 0, 0
local fnFlatten = rawGameTerrain.AddPlaneFlattenWithLakeSupportToChangeList
rawGameTerrain.AddPlaneFlattenWithLakeSupportToChangeList = function(self, clh, x, vPos, ...)
  nGroundHeight = vPos:GetY() + (count("CommitPreview") < nTries and nLeftOver or 0)
  return fnFlatten(self, clh, x, vPos, ...)
end
packets = {}
local tBrushMode = {bMouseHeld = true, GameTerrainAPI = tWorldAPIs.gameterrain}
TerrainEditMode.TransitionIn(tBrushMode)
tBrushMode.GameTerrainAPI:AddPushPullWithLakeSupportToChangeList({}, false, 0, vec(10, 2, 10), 2.0, 0.5, 0)
nGroundHeight = 6.0 -- simulate terrain raised by +4 m during stroke
tBrushMode.bMouseHeld = false
tick(5)
local nPktsAfterStroke = #packets
calls = {}
assert(BuildSync.HandleUndoRedo(true) == true, "terrain undo not handled")
CheckGround(nPktsAfterStroke, 200, "terrain undo")
-- TER-03: Ctrl+Y replays the stroke's own pushpull dab (1:1), not a flatten to the sampled after-grid
local nPktsAfterUndo = #packets
assert(BuildSync.HandleUndoRedo(false) == true, "terrain redo not handled")
tick(5)
assert(#packets > nPktsAfterUndo and packets[#packets].d.k == "terrain" and
  #packets[#packets].d.dabs == 1 and packets[#packets].d.dabs[1].op == "pushpull",
  "terrain redo did not replay the original stroke dabs:\n" .. dump())

-- 6b) BLD-19: ground flattened by an own premade blueprint joins its undo step: Ctrl+Z flattens back to the ground
--     sampled before the commit, Ctrl+Y to the ground after it
nGroundHeight = 2.0
BuildSync.NotePremadeCommit({blueprintID = 109}, {GetTransform = function() return {GetPosition = function() return vec(40, 2, 40) end,
  GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end})
nGroundHeight = 3.0
BuildSync.SendPremade()
tick(100)
local bJournaled = false
for _, l in ipairs(log) do bJournaled = bJournaled or string.find(l, "journaled premade ground", 1, true) ~= nil end
assert(bJournaled, "BLD-19: premade ground not journaled for undo:\n" .. dump())
local nPkPremade = #packets
calls = {}
assert(BuildSync.HandleUndoRedo(true) == true, "BLD-19: undo not handled")
CheckGround(nPkPremade, 200, "BLD-19 Ctrl+Z")
nPkPremade = #packets
assert(BuildSync.HandleUndoRedo(false) == true, "BLD-19: redo not handled")
CheckGround(nPkPremade, 300, "BLD-19 Ctrl+Y")
-- squares still off after both changes are done once more, alone; ground that never gets there does not loop
for _, t in ipairs({{nLeft = 0.06, nTries = 2, nCommits = 3}, {nLeft = 0.06, nTries = 99, nCommits = 4}, {nLeft = 0.02, nTries = 99, nCommits = 2}}) do
  calls = {}
  nLeftOver, nTries = t.nLeft, t.nTries
  TerrainSync.OnPacket({nType = 0x23, tData = {k = "terrain", op = "ground", cells = {5, 5, 200, 6, 5, 200}, n = 4}})
  tick(60)
  assert(count("CommitPreview") == t.nCommits and TerrainSync.IsIdle(),
    "ground " .. t.nLeft .. " m off: " .. count("CommitPreview") .. " changes, want " .. t.nCommits)
end
nLeftOver, nTries = 0, 0
calls = {}
-- the solo loopback shift moves the ground too (live mirror_place, 2026-12-27: the mirror's pit stayed after Ctrl+Z)
TerrainSync.OnPacket({nType = 0x23, tData = {k = "terrain", op = "ground", cells = {5, 5, 200, 6, 5, 200}, n = 4, ox = 5000}})
tick(60)
for _, c in ipairs(calls) do
  assert(c.name ~= "AddFlatten" or (c.args[1] == 60 or c.args[1] == 62) and c.args[6] == c.args[1], "ground not shifted: " .. tostring(c.args[1]))
end
assert(count("AddFlatten") == 8, "shifted ground: " .. count("AddFlatten") .. " dabs")
calls = {}
-- a bad ground packet changes nothing
for _, tBad in ipairs({{}, {1, 2}, {1, 2, "x"}, {1, 0 / 0, 3}}) do
  TerrainSync.OnPacket({nType = 0x23, tData = {k = "terrain", op = "ground", cells = tBad, n = 2}})
end
tick(25)
assert(count("AddFlatten") == 0 and TerrainSync.IsIdle(), "a bad ground packet was applied")

-- 7) TER-02: remote terrain push & stamp pause cleanly while local player is actively placing a building, then resume
local tBuildMode = {sSubMode = "Placement", HasRequestedChange = function() return false end, RequestUndoOperation = function() return true end}
tWorldAPIs.ModeHelperComponent = {GetCurrentMode = function() return tBuildMode end}
stubs["Editors.Shared.BaseEditMode"] = {GetModeHelperEntity = function() return 1 end}
tick(25) -- clear post-commit cooldown
local nPrev0 = count("PreviewChangeList")
TerrainSync.OnPacket({nType = 0x23, nSender = 1, tData = {
  k = "terrain",
  dabs = {{op = "pushpull", x = 2000, y = 200, z = 2000, sz = 400, int = 500, p = 0, l = 0}},
}})
TerrainSync.OnPacket({nType = 0x23, nSender = 1, tData = {
  k = "terrain", op = "shapestamp", shape = "cube",
  x = 3000, y = 200, z = 3000, yaw = 0, pitch = 0, roll = 0, sx = 400, sy = 400, sz = 400, fill = 1, ang = 0,
}})
tick(15)
assert(count("PreviewChangeList") == nPrev0, "TER-02: remote terrain committed while local Placement mode was active!")
assert(not TerrainSync.IsIdle(), "TER-02: remote terrain was dropped instead of pausing while local Placement mode was active!")
tBuildMode.sSubMode = nil
tick(25)
assert(count("PreviewChangeList") >= nPrev0 + 2, "TER-02: paused terrain batch + stamp did not resume after local Placement ended")
assert(TerrainSync.IsIdle(), "TER-02: TerrainSync queue not idle after resuming paused edits")

-- 8) PERF-03a: 100 rapid incoming terrain dabs across 25 packets (4 dabs/pkt every 0.05 s)
--    coalesce into a bounded commit count (<= 5 vs 25 unbatched) without losing final sculpt coverage.
calls, log = {}, {}
local nStartX, nStepM = 100, 1.0 -- 100 distinct positions along X (100 m .. 199 m)
for pktIdx = 0, 24 do
  local tDabs = {}
  for j = 1, 4 do
    local nIdx = pktIdx * 4 + j
    local nXCm = (nStartX + (nIdx - 1) * nStepM) * 100
    table.insert(tDabs, {op = "pushpull", x = nXCm, y = 200, z = 4000, sz = 400, int = 1000})
  end
  assert(TerrainSync.OnPacket({nType = 0x23, nSender = 2, tData = {k = "terrain", dabs = tDabs}}) == true)
  tick(1) -- 0.05 s per packet (1.25 s total burst)
end
tick(40) -- let final batch drain cleanly
assert(TerrainSync.IsIdle(), "PERF-03a: queue did not drain after 100-dab burst")
local nBurstCommits = count("CommitPreview")
local nBurstApplied = count("AddPushPull")
assert(nBurstCommits >= 1 and nBurstCommits <= 5,
  "PERF-03a: expected <= 5 commits for 100 rapid dabs, got " .. nBurstCommits)
assert(nBurstApplied == 100,
  "PERF-03a: sculpt coverage lost! expected 100 distinct dabs applied, got " .. nBurstApplied)
local nMinX, nMaxX = 1e9, -1e9
for _, c in ipairs(calls) do
  if c.name == "AddPushPull" then
    nMinX = math.min(nMinX, c.args[1])
    nMaxX = math.max(nMaxX, c.args[1])
  end
end
assert(math.abs(nMinX - 100.0) < 0.05 and math.abs(nMaxX - 199.0) < 0.05,
  string.format("PERF-03a: sculpt span truncated [%.2f, %.2f]", nMinX, nMaxX))

-- 8b) The friend's Ctrl+Z of a ready-made habitat: about 2700 small flatten dabs. At 128 per 0.45 s the friend waited 15 s
--     for what the player's own PC does in one change; real brush strokes keep the small batches.
do
  local Burst = function(_op, _sz)
    for _ = 1, 25 do tick(1) end
    calls, log = {}, {}
    for p = 0, 41 do
      local tD = {}
      for i = 1, 48 do
        tD[i] = {op = _op, x = p * 200, y = 200, z = i * 200, sz = _sz, int = 1000, dx = 0, dy = 1000, dz = 0,
          ox0 = p * 200, oy0 = 200, oz0 = i * 200}
      end
      TerrainSync.OnPacket({nType = 0x23, tData = {k = "terrain", dabs = tD}})
    end
    local n = 0
    while not TerrainSync.IsIdle() and n < 400 do tick(1); n = n + 1 end
    return count("CommitPreview"), count("AddFlatten")
  end
  local nCommits, nDabs = Burst("flatten", 500)
  assert(nDabs == 2016, "restore dabs lost: " .. nDabs)
  assert(nCommits <= 3, "a ground restore of 2016 small dabs took " .. nCommits .. " commits")
  nCommits, nDabs = Burst("flatten", 3000)
  assert(nDabs == 2016 and nCommits >= 15, "large brush dabs must keep the small batches: " .. nCommits .. " commits, " .. nDabs)
end

-- 9) PERF-03b: Sender-side coalescing merges near-identical consecutive half-intensity dabs
--    (preserving cumulative intensity), thins redundant paint dabs, and skips RayCast on paint strokes.
local nRayCasts = 0
tWorldAPIs.voxelterrain = {
  RayCast = function(_, _, _, _, _)
    nRayCasts = nRayCasts + 1
    return 400.0 - 2.0
  end,
}
packets = {}
local tCoalMode = {bMouseHeld = true}
TerrainEditMode.TransitionIn(tCoalMode)
for _ = 1, 6 do
  -- 6 rapid dabs at almost the exact same spot with intensity 0.25 -> merges into 2 dabs (1.0 + 0.5)
  tCoalMode.GameTerrainAPI:AddPushPullWithLakeSupportToChangeList({}, nil, nil, vec(50.0, 2.0, 50.0), 4.0, 0.25, 0)
end
local nRaysAfterSculpt = nRayCasts
-- Painting at a fresh spot should do ZERO height raycasts and coalesce repeated identical dabs
for _ = 1, 10 do
  tCoalMode.GameTerrainAPI:AddPaintVoxelColoursToChangeList({}, vec(80.0, 2.0, 80.0), 4.0, 0.5, 1, 2, 1, 1, false)
end
local nRaysAfterPaint = nRayCasts
tCoalMode.bMouseHeld = false
tick(2)
assert(nRaysAfterPaint == nRaysAfterSculpt,
  string.format("PERF-03b: paint stroke did unnecessary height raycasts (%d -> %d)", nRaysAfterSculpt, nRaysAfterPaint))
assert(#packets == 1, "PERF-03b: expected 1 batched sender packet, got " .. #packets)
local nSumPushInt, nPushCount, nPaintCount = 0, 0, 0
for _, d in ipairs(packets[1].d.dabs) do
  if d.op == "pushpull" then
    nPushCount = nPushCount + 1
    nSumPushInt = nSumPushInt + d.int
  elseif d.op == "paint" then
    nPaintCount = nPaintCount + 1
  end
end
assert(nPushCount == 2 and nSumPushInt == 1500,
  string.format("PERF-03b: expected 2 merged pushpull dabs totaling 1500 milli, got count=%d sum=%d", nPushCount, nSumPushInt))
assert(nPaintCount == 1, "PERF-03b: expected 10 identical paint dabs to coalesce to 1, got " .. nPaintCount)

-- 10) PERF-03c: Concurrent sculpting (IsLocalTerrainBusy) queues 64 incoming dabs without committing,
--     then drains smoothly in 1 bounded commit once local brush releases.
calls = {}
tCoalMode.bMouseHeld = true
for pktIdx = 0, 15 do
  local tDabs = {}
  for j = 1, 4 do
    local nIdx = pktIdx * 4 + j
    table.insert(tDabs, {op = "pushpull", x = (200 + nIdx) * 100, y = 200, z = 5000, sz = 400, int = 1000})
  end
  TerrainSync.OnPacket({nType = 0x23, nSender = 2, tData = {k = "terrain", dabs = tDabs}})
  tick(1)
end
assert(count("CommitPreview") == 0, "PERF-03c: committed while local terrain brush held!")
tCoalMode.bMouseHeld = false
tick(30)
assert(TerrainSync.IsIdle(), "PERF-03c: deferred burst did not drain")
assert(count("CommitPreview") == 1 and count("AddPushPull") == 64,
  string.format("PERF-03c: expected 1 commit for 64 deferred dabs, got commits=%d dabs=%d",
    count("CommitPreview"), count("AddPushPull")))

return "ok: terrain sync"
"""


def main() -> int:
    lua = lupa.LuaRuntime()
    sources = lua.table()
    for name, text in SOURCES.items():
        sources[name] = text
    lua.globals().SOURCES = sources
    try:
        print(lua.execute(HARNESS + CHECKS))
    except lupa.LuaError as error:
        print("FAIL:", error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
