#!/usr/bin/env python3
"""Four-peer wire simulator (run: python tools/test_four_peer_e2e.py [-v] [case ...]).

One host VM and three guest VMs with the real mod Lua, including the real bridge (only its ring to the DLL is replaced).
The Wire class stands in for the DLL and Steam and relays as src/proxy_dll/peer_hub.hpp does: it stamps the sender, checks
type and role, skips the sender and never relays 0x01. Each guest has its own delay; order is kept within one connection,
packets of different guests may overtake each other. All randomness is seeded.

CASES must pass. KNOWN_FAILURES hold the flaws of docs/FOUR_PLAYER_PLAN.md: each must raise Flaw (any other error is a
real failure). When one no longer raises Flaw this test fails: move that case to CASES in the same commit as the repair.
"""
import json
import pathlib
import random
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from test_two_peer_e2e import HOST_ONLY, make_peer, py_to_lua  # noqa: E402

TICK = 0.1
VIEWER_MAY_SEND = {0x01, 0x10, 0x12}  # mayGuestSend (peer_hub.hpp)
PREFIX = "/run/PZ2Coop/"
NAMES = ["Host", "Ann", "Bob", "Cid"]
LINE = re.compile(r"^(\d+) (\S+) (.*)$", re.S)

# Runs inside PEER_HARNESS (its locals are visible): a zoo with loose parts, path chunks and ground heights, an editor
# that can be busy or refuse, blueprint files, and park save / load that take time.
WORLD = r"""
state.parts, state.chunks, state.heights, state.files = {}, {}, {}, {}
state.editorBusy, state.editorRefuse, state.stealUndo, state.previewFrames = false, false, false, 0
state.loadDelay, state.saveTicks, state.loadTicks, state.reloads, state.saveFails = 0, 3, 5, 0, false
inbox = {}
local c_nPartEntity = 1000000
local loadedBlueprint, pendingLoad = nil, nil

local function newId() state.nextId = state.nextId + 1 return state.nextId end
local function fire(sType, tMessages)
  for _, fn in ipairs(receivers[sType] or {}) do fn(tMessages) end
end
local function firePath(t)
  fire("MsgType_SpatialVolumeChangedMessage", {{sType = "SpatialDatabase", nFlags = 1,
    vAABBMin = vec(t.x0, 0, t.z0), vAABBMax = vec(t.x1, 0.2, t.z1)}})
end

-- undo hierarchy: collects operations, the commit runs them
local hierarchyMT = {}
hierarchyMT.__index = hierarchyMT
for _, name in ipairs({"EditExistingPart", "EditExistingParts", "DestroyExistingPart", "DestroyExistingParts",
    "SetPerformTerrainModificationsModifyVolumes", "BeginVolumeModificationsBlock", "EndVolumeModificationsBlock"}) do
  hierarchyMT[name] = function() end
end
hierarchyMT.GetTerrainEditOperation = function(self) return self end
hierarchyMT.GetFullUndoChangeList = function(self) return self end
hierarchyMT.IsLoadedBlueprintReadyForEditing = function()
  if state.loadDelay > 0 then
    state.loadDelay = state.loadDelay - 1
    return false
  end
  return true
end
hierarchyMT.CreateCompositeObject = function()
  return {Destroy = function() end, SetCompositeOriginToOBBCentre = function() end,
    GetPosition = function() return vec(0, 0, 0) end, SetTransform = function() end}
end
hierarchyMT.AddBlueprintToCompositeObject = function(self)
  local bp = loadedBlueprint
  table.insert(self.ops, function()
    for _, c in pairs(bp.chunks) do
      state.chunks[newId()] = {x0 = c.x0, x1 = c.x1, z0 = c.z0, z1 = c.z1, tag = c.tag}
      firePath(c)
    end
  end)
end
local function newHierarchy() return setmetatable({ops = {}}, hierarchyMT) end
local function runOps(h)
  local ops = h.ops
  h.ops = {}
  for _, fn in ipairs(ops) do fn() end
end
tWorldAPIs.editors.CreateUndoOperationsHierarchy = newHierarchy
tWorldAPIs.editors.CreateTerrainUndoOperationsHierarchy = newHierarchy
local fnCommit = api.undo.CommitPreview
api.undo.CommitPreview = function(t)
  if type(activePreview) == "table" and activePreview.ops then runOps(activePreview) end
  return fnCommit(t)
end
api.undo.IsPreviewingChangeList = function() return state.previewFrames > 0 end
api.undo.GetCommitFailReasons = function() return {} end
api.undo.CanUndo = function() return false end
api.undo.CanRedo = function() return false end
api.messaging.UnregisterReceiver = function(n, fn)
  for i, f in ipairs(receivers[n] or {}) do
    if f == fn then
      table.remove(receivers[n], i)
      return
    end
  end
end

-- loose parts
local function commitPart(id) fire("MsgType_PlacementPartCommittedMessage", {{nPlacementPartID = id}}) end
tWorldAPIs.placement.GetPartResourceName = function(_, id) return state.parts[id] and state.parts[id].name end
tWorldAPIs.scenery_group.CalculateBuildingGroupAABB = function() error("not a group") end
tWorldAPIs.scenery_puppets = {
  PlacementIDToEntityID = function(_, id) return state.parts[id] and id + c_nPartEntity end,
  EntityIDToPlacementID = function(_, e) return state.parts[e - c_nPartEntity] and e - c_nPartEntity or nil end,
}
local fnWorldTransform = tWorldAPIs.transform.CalculateWorldTransform
tWorldAPIs.transform.CalculateWorldTransform = function(self, e)
  local p = type(e) == "number" and state.parts[e - c_nPartEntity] or nil
  if p == nil then return fnWorldTransform(self, e) end
  return {GetPos = function() return p.pos end,
    GetOr = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end}
end
tWorldAPIs.spatial.Flag_Scenery = 4
local fnSphere = tWorldAPIs.spatial.SphereQuery
tWorldAPIs.spatial.SphereQuery = function(self, v, r, nFlags, ...)
  local hits = (nFlags & 2) ~= 0 and fnSphere(self, v, r, 2, ...) or {}
  if (nFlags & 4) ~= 0 then
    for id, p in pairs(state.parts) do
      local dx, dy, dz = p.pos:GetX() - v:GetX(), p.pos:GetY() - v:GetY(), p.pos:GetZ() - v:GetZ()
      if dx * dx + dy * dy + dz * dz <= r * r then table.insert(hits, id + c_nPartEntity) end
    end
  end
  return hits
end
local editHelper = stubs["Editors.Scenery.SceneryEditHelper"]
editHelper.Yielding_CreateNewPart_Scenery = function(clh, name)
  local pos = vec(0, 0, 0)
  table.insert(clh.ops, function()
    local id = newId()
    state.parts[id] = {name = name, pos = pos}
    commitPart(id)
  end)
  return {SetTransform = function(_, t) pos = t.pos end, SetScale = function() end}
end
editHelper.NonYielding_AddPartToDestroyIntoCompositeObject = function(clh, _, id)
  table.insert(clh.ops, function()
    state.parts[id] = nil
    commitPart(id)
  end)
end
editHelper.Yielding_DestroyCompositeContents = function() end

-- the open editor (editors.shared.baseeditmode.lua: runs a requested change, commits, then calls postWait)
editMode = {
  HasRequestedChange = function() return state.editorBusy end,
  RequestUndoOperation = function(_, fn, _, post)
    local h = newHierarchy()
    editMode.co = coroutine.create(function()
      fn(h)
      if state.editorRefuse then return end
      runOps(h)
      if post then post() end
    end)
    assert(coroutine.resume(editMode.co))
    return true
  end,
}
tWorldAPIs.ModeHelperComponent.GetCurrentMode = function() return editMode end

-- path chunks; a chunk entity is its own volume and its own selectable ancestor
tWorldAPIs.spatial.GetShapeAABB = function(_, id)
  local c = state.chunks[id]
  if c then return vec(c.x0, 0, c.z0), vec(c.x1, 0.2, c.z1) end
end
tWorldAPIs.spatial.CylinderQuery = function(_, a, _, r, nFlag)
  local hits = {}
  if nFlag == 1 then
    for id, c in pairs(state.chunks) do
      if c.x0 <= a:GetX() + r and c.x1 >= a:GetX() - r and c.z0 <= a:GetZ() + r and c.z1 >= a:GetZ() - r then
        table.insert(hits, id)
      end
    end
    table.sort(hits)
  end
  return hits
end
tWorldAPIs.PlayerInteractionHandler = {HasParentEntityID = function() return false end,
  HasPlayerInteractionHandlerComponent = function() return true end}
tWorldAPIs.volumes = {GetVolumeIDFromEntityID = function(_, id) return state.chunks[id] and 1 or nil end,
  IsPool = function() return false end}
tWorldAPIs.editors.CreateMultiSelection = function()
  return {list = {}, SelectionCategory_PathVolumeChunks = 7, SetCanSelectPathVolumeChunks = function() end,
    GetSelectableAncestor = function(_, id) return state.chunks[id] and id or nil end,
    AddEntity = function(self, id) table.insert(self.list, id) end,
    CountCategory = function(self) return #self.list end,
    GetPathVolumeChunkEntity = function(self, i) return self.list[i] end}
end
tWorldAPIs.gameterrain.SetTerrainEditOpCollisionFlags = function() end
tWorldAPIs.gameterrain.SetTerrainEditOpGridRenderingEnabled = function() end
tWorldAPIs.gameterrain.CheckLakesMode_Off = 0
tWorldAPIs.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled = 2
stubs["Editors.Scenery.Utils.SceneryUtils"] = {StartDeletePathVolumeChunks = function(h, _, ms)
  local list = ms.list
  table.insert(h.ops, 1, function()
    for _, id in ipairs(list) do
      local c = state.chunks[id]
      state.chunks[id] = nil
      if c then firePath(c) end
    end
  end)
end}
tWorldAPIs.worldserialisation = {CreateSaveSelection = function()
  return {ids = {}, AddEntityID = function(self, id) table.insert(self.ids, id) end}
end}
local function baseName(sPath) return (string.gsub(sPath, "^.*/", "")) end
parkLoadSaveManager.SaveBlueprintToFile = function(_, sPath, selection)
  local tChunks = {}
  for _, id in ipairs(selection.ids) do table.insert(tChunks, state.chunks[id]) end
  state.files[baseName(sPath)] = PY_JSON_DUMPS({chunks = tChunks})
  return true
end
parkLoadSaveManager.LoadBlueprintFromFile = function(_, sPath)
  local sJson = state.files[baseName(sPath)]
  if sJson == nil then return false, "no file " .. sPath end
  loadedBlueprint = PY_JSON_LOADS(sJson)
  -- The player starts a preview just before the commit (which follows one frame after the load).
  if state.stealUndo then state.previewFrames = 2 end
  return true
end

-- ground heights: only the cell under the brush centre
tWorldAPIs.voxelterrain = tWorldAPIs.voxelterrain or {}
tWorldAPIs.voxelterrain.RayCast = function(_, _, v)
  return 400 - (state.heights[math.floor(v:GetX() + 0.5) .. "," .. math.floor(v:GetZ() + 0.5)] or 0)
end
local function cell(v) return math.floor(v:GetX() + 0.5) .. "," .. math.floor(v:GetZ() + 0.5) end
local gt = tWorldAPIs.gameterrain
gt.AddPushPullWithLakeSupportToChangeList = function(_, clh, _, _, vPos, _, nIntensity)
  table.insert(clh.ops, function() state.heights[cell(vPos)] = (state.heights[cell(vPos)] or 0) + nIntensity end)
end
gt.AddPlaneFlattenWithLakeSupportToChangeList = function(_, clh, _, vPos, _, nIntensity, _, vOrigin)
  table.insert(clh.ops, function()
    local h = state.heights[cell(vPos)] or 0
    state.heights[cell(vPos)] = h + (vOrigin:GetY() - h) * nIntensity
  end)
end
stubs["Editors.Terrain.TerrainEditMode"] = {TransitionIn = function(self) self.GameTerrainAPI = gt end,
  TransitionOut = function() end, Advance = function() end}

-- park save and load
local function worldJson()
  local t = {parts = {}, chunks = {}, heights = {}}
  for _, p in pairs(state.parts) do
    table.insert(t.parts, {name = p.name, x = p.pos:GetX(), y = p.pos:GetY(), z = p.pos:GetZ()})
  end
  for _, c in pairs(state.chunks) do table.insert(t.chunks, c) end
  for k, h in pairs(state.heights) do t.heights[k] = h end
  return PY_JSON_DUMPS(t)
end
parkLoadSaveManager.SaveParkToFile = function(_, sPath)
  call("SaveParkToFile", sPath)
  local sJson = worldJson()
  for _ = 1, state.saveTicks do coroutine.yield() end -- vanilla yields until the file is written (LUA_API_MAP.md)
  if state.saveFails then return false, "disk full" end
  state.files[baseName(sPath) .. ".bin"] = sJson
  return true, "ok"
end
parkLoadSaveManager.RequestLoadParkFromFile = function(_, sPath)
  pendingLoad = {sJson = state.files[baseName(sPath)], nTicks = state.loadTicks}
  return true, "ok"
end

-- test side
function inboxAdd(sKind, nType, nSender, sFile, sJson)
  table.insert(inbox, {sKind = sKind, nType = nType, nSender = nSender, sFile = sFile, tData = PY_JSON_LOADS(sJson)})
end
function putFile(sName, sContent) state.files[sName] = sContent end
function getFile(sName) return state.files[sName] end
function worldState() return worldJson() end
function drainLines()
  local s = __PZ2CoopBridgeState
  local out = s.tOutLines
  s.tOutLines = {}
  return out
end

-- one frame: the bridge pump (background task), then the park's manager while a park is up
function frame()
  state.previewFrames = math.max(0, state.previewFrames - 1)
  Bridge.Pump(0.1)
  if pendingLoad ~= nil then
    if mgr ~= nil then
      mgr:Shutdown()
      mgr = nil
    end
    pendingLoad.nTicks = pendingLoad.nTicks - 1
    if pendingLoad.nTicks > 0 then return end
    local t = PY_JSON_LOADS(pendingLoad.sJson)
    pendingLoad = nil
    state.parts, state.chunks, state.heights = {}, {}, {}
    for _, p in pairs(t.parts) do state.parts[newId()] = {name = p.name, pos = vec(p.x, p.y, p.z)} end
    for _, c in pairs(t.chunks) do state.chunks[newId()] = c end
    for k, h in pairs(t.heights) do state.heights[k] = h end
    state.reloads = state.reloads + 1
    mgr = setmetatable({}, {__index = ManagerMod})
    mgr:Init({}, tEnv)
  end
  mgr:Advance(0.1)
  local co = editMode.co
  if co ~= nil and coroutine.status(co) == "suspended" then assert(coroutine.resume(co)) end
end

-- the player's own edits
function placePart(name, x, y, z)
  local id = newId()
  state.parts[id] = {name = name, pos = vec(x, y, z)}
  commitPart(id)
end
function movePart(name, x, y, z)
  for id, p in pairs(state.parts) do
    if p.name == name then
      newHierarchy():EditExistingPart(id)
      p.pos = vec(x, y, z)
      commitPart(id)
      return
    end
  end
  error("no part " .. name)
end
function deletePart(name)
  for id, p in pairs(state.parts) do
    if p.name == name then
      newHierarchy():DestroyExistingPart(id)
      state.parts[id] = nil
      commitPart(id)
      return
    end
  end
  error("no part " .. name)
end
function driftPart(name, dx, nCopies)
  for id, p in pairs(state.parts) do
    if p.name == name then
      p.pos = vec(p.pos:GetX() + dx, p.pos:GetY(), p.pos:GetZ())
      if nCopies == 2 then state.parts[newId()] = {name = name, pos = vec(p.pos:GetX(), p.pos:GetY(), p.pos:GetZ() + 0.1)} end
      return
    end
  end
end
function addPart(name, x, y, z) state.parts[newId()] = {name = name, pos = vec(x, y, z)} end
function openPremade(n) -- BlueprintPlacementMode.OnTryCommitCheck, half size n
  require("PZ2Coop.BuildSync").NotePremadeCommit({blueprintID = 42}, {GetTransform = function() return {
    GetPosition = function() return vec(0, 0, 0) end,
    GetOrientation = function() return {ToYawPitchRoll = function() return vec(0, 0, 0) end} end} end,
    GetControlPoint = function(_, v) return vec(n * v:GetX(), 0, n * v:GetZ()) end})
end
function watchTerrain()
  order = {}
  local fnPush, fnH = gt.AddPushPullWithLakeSupportToChangeList, newHierarchy
  gt.AddPushPullWithLakeSupportToChangeList = function(...)
    table.insert(order, "dab")
    return fnPush(...)
  end
  tWorldAPIs.editors.CreateUndoOperationsHierarchy = function()
    local h = fnH()
    h.CreateTerrainShapeStamp = function()
      table.insert(order, "stamp")
      return {SetTransform = function() end}
    end
    return h
  end
end
function footprint(x0, x1, z0, z1) firePath({x0 = x0, x1 = x1, z0 = z0, z1 = z1}) end
function drawPath(x0, x1, z0, z1, tag)
  for id, c in pairs(state.chunks) do
    if c.x0 >= x0 and c.x1 <= x1 and c.z0 >= z0 and c.z1 <= z1 then state.chunks[id] = nil end
  end
  local c = {x0 = x0, x1 = x1, z0 = z0, z1 = z1, tag = tag}
  state.chunks[newId()] = c
  require("PZ2Coop.BuildSync").GetTool = function() return "VolumePathEditMode" end
  api.undo.PreviewChangeList({})
  api.undo.CommitPreview()
  firePath(c)
end
local brush = nil
function releaseBrush() brush.bMouseHeld = false end
function dab(sOp, x, z, n, bHold)
  brush = {}
  require("Editors.Terrain.TerrainEditMode").TransitionIn(brush)
  brush.bMouseHeld = true
  local h = newHierarchy()
  if sOp == "push" then
    brush.GameTerrainAPI:AddPushPullWithLakeSupportToChangeList(h, nil, nil, vec(x, 0, z), 4, n, 0)
  else
    brush.GameTerrainAPI:AddPlaneFlattenWithLakeSupportToChangeList(h, nil, vec(x, 0, z), 4, 1, vec(0, 1, 0), vec(x, n, z), 0)
  end
  runOps(h)
  brush.bMouseHeld = bHold == true
end
"""


class Flaw(Exception):
    """The flaw a KNOWN_FAILURES case exists for was seen."""


def flaw_unless(ok, what):
    if not ok:
        raise Flaw(what)


ALL_SLOTS = 0xFFFF


class Peer:
    def __init__(self, slot):
        self.slot = slot
        self.rt = make_peer("host" if slot == 0 else "client", "TM", extra=WORLD, real_bridge=True)
        self.g = self.rt.globals()
        self.logs = []
        self.g.Bridge.Update = self.rt.eval("function() local t = inbox inbox = {} return t end")
        # Animals, staff and visitors have their own tests and no world here.
        self.rt.execute('for _, m in ipairs({"MobSync", "VisitorSync", "PhysicsSync"}) do require("PZ2Coop." .. m).Update = function() end end')

    def event(self, /, **data):
        self.g.inboxAdd("event", None, None, None, json.dumps(data))

    def packet(self, sender, ptype, body, blob, rx):
        sfile = None
        if blob is not None:
            self.g.putFile(rx, blob)
            sfile = PREFIX + rx
        self.g.inboxAdd("packet", ptype, sender, sfile, body)

    def world(self):
        """Comparable zoo content: lists sorted, numbers rounded."""
        raw = json.loads(self.g.worldState())

        def rows(v):
            plain = [{k: n if isinstance(n, str) else round(float(n), 3) for k, n in r.items()}
                     for r in (v if isinstance(v, list) else [])]
            return sorted(json.dumps(r, sort_keys=True) for r in plain)
        heights = {k: round(float(v), 3) for k, v in sorted(raw["heights"].items())} if isinstance(raw["heights"], dict) else {}
        return {"parts": rows(raw["parts"]), "chunks": rows(raw["chunks"]), "heights": {k: v for k, v in heights.items() if abs(v) >= 0.02}}

    def may_build(self):
        """A park is up, and no remote apply (or its grace time) would swallow the edit: that is flaw A9."""
        return self.rt.execute('''
          local s = __PZ2CoopBridgeState
          if mgr == nil or s.bLoading then return false end
          local B = require("PZ2Coop.BuildSync")
          local _, b = debug.getupvalue(B.IsIdle, 1)
          return B.IsIdle() and not Bridge.IsApplying() and b.nClock > b.nRemoteGraceUntil''')

    def part_spots(self, name):
        return sorted((p["x"], p["z"]) for p in map(json.loads, self.world()["parts"]) if p["name"] == name)

    def path_tags(self):
        return sorted(c["tag"] for c in map(json.loads, self.world()["chunks"]))

    def logged(self, text):
        return any(text in line for line in self.logs)


class Wire:
    """The host's DLL, the guests' DLLs and Steam between them."""

    def __init__(self, delays=(0.1, 0.1, 0.1), seed=1, jitter=0.0):
        self.rng = random.Random(seed)
        self.delays = {i + 1: d for i, d in enumerate(delays)}
        self.jitter = jitter
        self.now = 0.0
        self.peers = [Peer(i) for i in range(4)]
        self.roles = {}  # connected guests: slot -> "builder" / "viewer"
        self.saving = set()  # PeerHub::Peer::saving
        self.echo = {}  # PeerHub::Peer::echo
        self.links = {}  # (from, to) -> [(due, sender, type, body, blob)], in order
        self.sent = []  # (slot, type, data) as each game sent it
        self.got = []  # (slot, sender, type, data) as each game received it
        self.rx = 0
        self.lose_saves = False
        self.held = []
        for p in self.peers:
            for _ in range(60):  # past the startup windows
                p.g.frame()
            self.drain(p, send=False)

    @property
    def host(self):
        return self.peers[0]

    def put(self, frm, to, sender, ptype, body, blob=None):
        link = self.links.setdefault((frm, to), [])
        due = self.now + self.delays[frm or to] + self.rng.uniform(0, self.jitter)
        if link:
            due = max(due, link[-1][0])
        link.append((due, sender, ptype, body, blob))

    def player_list(self):
        rows = [{"slot": 0, "role": "host", "id": "1000", "name": NAMES[0]}]
        rows += [{"slot": s, "role": r, "id": str(1000 + s), "name": NAMES[s]} for s, r in sorted(self.roles.items())]
        for s in self.roles:
            self.put(0, s, 0, 0x04, json.dumps({"self": s, "list": rows}))
        self.host.event(event="players", self=0, list=rows)

    def connect(self, slot, role="builder"):  # steam_p2p.cpp onConnected, both ends
        if not self.roles:
            self.host.event(event="room_code", code="TEST00")
        self.roles[slot] = role
        guest = self.peers[slot]
        guest.event(event="lobby_joined")
        guest.event(event="peer_connected", slot=0, id="1000", name=NAMES[0])
        self.put(0, slot, 0, 0x01, "{}")
        self.player_list()
        self.host.event(event="peer_connected", slot=slot, id=str(1000 + slot), name=NAMES[slot])

    def disconnect(self, slot):  # steam_p2p.cpp onClosed, both ends
        del self.roles[slot]
        self.saving.discard(slot)
        self.echo.pop(slot, None)
        self.links.pop((0, slot), None)
        self.links.pop((slot, 0), None)
        self.host.event(event="peer_disconnected", slot=slot, id=str(1000 + slot), name=NAMES[slot], connected=bool(self.roles))
        self.player_list()
        self.peers[slot].event(event="peer_disconnected", slot=0, id="1000", name=NAMES[0], connected=False)
        self.peers[slot].event(event="left")

    def save_count(self):
        return sum(1 for c in self.host.g.calls.values() if c["name"] == "SaveParkToFile")

    def deliver(self, to, sender, ptype, body, blob):
        if ptype == 0x02 and self.lose_saves:
            return
        self.got.append((to, sender, ptype, json.loads(body)))
        if ptype == 0x02:
            if blob is not None:  # the DLL assembles the chunks and hands over the load commit
                self.peers[to].packet(sender, 0x03, "{}", blob, "rx_save.bin")
            return
        self.rx += 1
        self.peers[to].packet(sender, ptype, body, blob, f"rx_{self.rx}.bin")

    def host_receive(self, slot, ptype, body, blob):  # PeerHub::receive on the host
        if slot not in self.roles or ptype in HOST_ONLY or (self.roles[slot] == "viewer" and ptype not in VIEWER_MAY_SEND):
            return
        if ptype == 0x06:
            self.echo[slot] = max(0, self.echo.get(slot, 0) - 1)
            return
        if ptype != 0x01:
            for other in self.roles:
                if other != slot or (self.echo.get(slot) and ptype in (0x20, 0x21, 0x22, 0x23, 0x30)):
                    self.put(0, other, slot, ptype, body, blob)
        self.deliver(0, slot, ptype, body, blob)

    def command(self, p, cmd):  # steam_p2p.cpp handleCommand
        if p.slot and cmd["cmd"] == "leave" and p.slot in self.roles:
            self.disconnect(p.slot)
        if p.slot == 0 and cmd["cmd"] in ("save_begin", "save_fail"):
            to = int(cmd["to"])
            assert to & 1 == 0 and 0 < to < 1 << 10, cmd
            for s in self.roles:
                if not to >> s & 1:
                    continue
                if cmd["cmd"] == "save_begin":
                    self.saving.add(s)
                    self.echo[s] = self.echo.get(s, 0) + 1
                    self.put(0, s, 0, 0x05, "{}")
                elif s in self.saving:
                    self.saving.discard(s)
                    self.echo[s] = max(0, self.echo[s] - 1)
                    self.put(0, s, 0, 0x05, '{"op":"fail"}')
            if cmd["cmd"] == "save_begin":
                self.host.event(event="save_fence", n=cmd["n"])

    def drain(self, p, send=True):
        for line in list(p.g.drainLines().values()):
            if line.startswith("{"):
                cmd = json.loads(line)
                if cmd.get("cmd") == "diag":
                    p.logs.append(cmd["msg"])
                elif send:
                    self.command(p, cmd)
                continue
            m = LINE.match(line)
            assert m, f"bad bridge line {line!r}"
            if not send:
                continue
            ptype, sfile, body = int(m[1]), m[2], m[3]
            blob = None if sfile == "-" else p.g.getFile(sfile)
            assert sfile == "-" or blob is not None, f"attachment {sfile} missing"
            self.sent.append((p.slot, ptype, json.loads(body)))
            if p.slot == 0:
                to = json.loads(body)["to"] if ptype == 0x02 else ALL_SLOTS
                assert ptype != 0x02 or (to & 1 == 0 and 0 < to < 1 << 10), f"save recipients {to}"
                for s in self.roles:
                    if to >> s & 1 and (ptype != 0x02 or s in self.saving):
                        if ptype == 0x02:
                            self.saving.discard(s)
                        self.put(0, s, 0, ptype, body, blob)  # sendLocal: everyone connected, or a save's recipients
            elif p.slot in self.roles and ptype not in HOST_ONLY:  # a guest's own DLL refuses host-only types too
                self.put(p.slot, 0, p.slot, ptype, body, blob)

    def step(self, seconds):
        for _ in range(round(seconds / TICK)):
            self.now += TICK
            due = []
            for key, link in self.links.items():
                n = 0
                while n < len(link) and link[n][0] <= self.now + 1e-9:
                    n += 1
                due += [(item[0], key, i, item) for i, item in enumerate(link[:n])]
                del link[:n]
            for _, (frm, to), _, (_, sender, ptype, body, blob) in sorted(due, key=lambda d: d[:3]):
                if to == 0:
                    self.host_receive(frm, ptype, body, blob)
                else:
                    self.deliver(to, sender, ptype, body, blob)
            for p in self.peers:
                p.g.frame()
                self.drain(p)

    def online(self):
        return [self.host] + [self.peers[s] for s in sorted(self.roles)]

    def assert_same(self, what):
        want = self.host.world()
        for p in self.online()[1:]:
            assert p.world() == want, f"{what}: {NAMES[p.slot]} has {p.world()}, host has {want}"

    def edits_sent(self, slot, ptype):
        return [d for s, t, d in self.sent if s == slot and t == ptype]

    def assert_no_errors(self):
        for p in self.peers:
            bad = [line for line in p.logs if "job failed" in line or line.startswith("error in") or "detector error" in line]
            assert not bad, f"{NAMES[p.slot]}: {bad[:3]}"


def session(slots=(1, 2, 3), **kw):
    """Everyone in, every join's save loaded, nothing in flight."""
    w = Wire(**kw)
    for s in slots:
        w.connect(s)
        w.step(9)  # a reloaded park ignores path changes for 5 s
    w.assert_same("after the joins")
    w.assert_no_errors()
    for s in slots:
        assert w.peers[s].g.state["reloads"] >= 1, f"{NAMES[s]} never loaded the host's zoo"
    w.sent.clear()
    w.got.clear()
    return w


# ---- cases that must pass -------------------------------------------------------------------------------------------
def case_relay():
    """Every player's part, path and dab reach the three others once; nobody echoes."""
    w = session()
    for i, p in enumerate(w.peers):
        p.g.placePart(f"rock_{i}", 10 + 20 * i, 0, 0)
        p.g.drawPath(10 + 20 * i, 14 + 20 * i, 50, 52, f"path_{i}")
        p.g.dab("push", 10 + 20 * i, 90, 1)
    w.step(12)
    w.assert_same("relay")
    w.assert_no_errors()
    assert len(w.host.world()["parts"]) == 4 and len(w.host.world()["chunks"]) == 4, w.host.world()
    assert len(w.host.world()["heights"]) == 4, w.host.world()
    for slot in range(4):
        for ptype in (0x20, 0x22, 0x23):
            assert len(w.edits_sent(slot, ptype)) == 1, f"{NAMES[slot]} sent {w.edits_sent(slot, ptype)}"
        senders = [(s, t) for to, s, t, _ in w.got if to == slot and t in (0x20, 0x22, 0x23)]
        want = [(s, t) for s in range(4) if s != slot for t in (0x20, 0x22, 0x23)]
        assert sorted(senders) == want, f"{NAMES[slot]} got {senders}"


def case_hub_rules():
    """Host-only types from a guest and a viewer's edits go nowhere; 0x01 is not relayed."""
    w = session()
    for ptype in sorted(HOST_ONLY):
        w.put(1, 0, 1, ptype, "{}")
    w.put(1, 0, 1, 0x01, "{}")
    w.step(1)
    from_1 = [(to, t) for to, s, t, _ in w.got if s == 1 and (t in HOST_ONLY or t == 0x01)]
    assert from_1 == [(0, 0x01)], from_1
    w.roles[2] = "viewer"
    w.player_list()
    w.step(1)
    w.peers[2].g.placePart("viewer_rock", 5, 0, 5)
    w.step(4)
    assert w.edits_sent(2, 0x20), "the viewer's game sent nothing to refuse"
    assert not any(s == 2 and t == 0x20 for _, s, t, _ in w.got), "a viewer's edit was delivered"
    assert all(p.part_spots("viewer_rock") == [] for p in (w.host, w.peers[1], w.peers[3]))


def case_orders():
    """Order holds within a connection, guests overtake each other, and separate edits still converge (several seeds)."""
    overtook = False
    for seed in range(3):
        w = session(delays=(0.1, 0.5, 1.2), seed=seed, jitter=0.6)
        for n in range(4):
            for s in (3, 2, 1):
                w.peers[s].g.placePart(f"p{s}_{n}", 100 * s + 5 * n, 0, 0)
            w.step(0.4)
        w.step(25)
        w.assert_same(f"seed {seed}")
        w.assert_no_errors()
        order = [d["n"] for to, _, t, d in w.got if to == 0 and t == 0x20]
        assert len(order) == 12, order
        for s in (1, 2, 3):
            assert [n for n in order if n.startswith(f"p{s}_")] == [f"p{s}_{n}" for n in range(4)], order
        overtook = overtook or order.index("p1_1") < order.index("p3_0")
    assert overtook, "no packet of one guest ever overtook another guest's earlier one"


def case_controls():
    """The steps the known failures use converge when the trigger is missing."""
    w = session()
    a, b = w.peers[1], w.peers[2]
    a.g.drawPath(0, 4, 0, 2, "A")
    w.step(8)
    b.g.drawPath(0, 4, 0, 2, "B")
    w.step(8)
    w.assert_same("path edits one after the other")
    assert w.host.path_tags() == ["B"], w.host.path_tags()
    a.g.dab("push", 0, 90, 2)
    w.step(4)
    b.g.dab("flatten", 0, 90, 1)
    w.step(4)
    w.assert_same("dabs one after the other")
    assert w.host.world()["heights"] == {"0,90": 1.0}, w.host.world()
    a.g.placePart("bench", 30, 0, 30)
    w.step(14)
    a.g.movePart("bench", 33, 0, 30)
    w.step(14)
    b.g.movePart("bench", 36, 0, 30)
    w.step(8)
    w.assert_same("moves one after the other")
    assert w.host.part_spots("bench") == [(36, 30)], w.host.part_spots("bench")
    w.peers[3].g.state["editorBusy"] = True
    a.g.placePart("short_wait", 60, 0, 30)
    w.step(20)
    w.peers[3].g.state["editorBusy"] = False
    w.step(5)
    w.assert_same("an editor busy for 20 s")
    w.assert_no_errors()


def case_b4():
    """One of two guests leaves."""
    w = session(slots=(1, 2))
    s = w.host.g["__PZ2CoopBridgeState"]
    w.host.event(event="status", role="host", connected=True, partner_name=NAMES[1])  # emitStatus names one guest only
    w.step(TICK)
    assert s["bPeerConnected"] and s["tPeerAvatars"][1] and s["tPeerAvatars"][2], "both guests' looks are not known"
    w.disconnect(2)
    w.step(TICK)  # one frame: the remaining guest's look is sent again soon after
    assert s["bPeerConnected"], "bPeerConnected is false with Ann still there"
    assert s["tPeerAvatars"] and s["tPeerAvatars"][1], "Ann's look is cleared"
    assert s["tPeerAvatars"][2] is None, "Bob's look is kept"

    def left():
        texts = [p["tEntry"]["sNotificationString"] for p in w.host.g.popouts.values()]
        return [t for t in texts if "left" in t]
    assert len(left()) == 1 and "Bob" in left()[0], f"the notice does not name Bob: {left()}"
    w.disconnect(1)
    w.step(TICK)
    assert not s["bPeerConnected"] and s["tPeerAvatars"] is None, "the last guest left, but the session goes on"
    assert len(left()) == 2 and "Ann" in left()[1], left()
    assert not w.peers[1].g["__PZ2CoopBridgeState"]["bPeerConnected"], "a guest without the host still counts as connected"


def case_b1():
    """A third guest joins; the host resyncs everyone; a guest leaves while its save is written."""
    w = session(slots=(1, 2))

    def reloads():
        return [w.peers[s].g.state["reloads"] for s in (1, 2, 3)]
    before = reloads()
    assert before[:2] == [1, 1], f"a later join reloaded an earlier guest: {before}"
    w.connect(3)
    w.step(9)
    assert reloads() == [1, 1, 1], f"a join must reload the joiner only: {reloads()}"
    w.assert_same("after the third join")
    w.host.g.Bridge.RequestResync()
    w.step(9)
    assert reloads() == [2, 2, 2], f"resync of everyone: {reloads()}"
    w.disconnect(3)
    w.step(1)
    w.host.g.state["saveTicks"] = 40
    w.connect(3)
    w.step(1)
    w.disconnect(3)
    w.sent.clear()
    w.step(9)
    assert not w.edits_sent(0, 0x02) and reloads() == [2, 2, 2], f"a save for a guest who left was sent: {reloads()}"
    w.host.g.placePart("rock", 10, 0, 10)
    w.step(3)
    assert w.peers[1].part_spots("rock") and w.peers[2].part_spots("rock"), "edits stay held after an unsent save"
    w.assert_no_errors()


def case_b3():
    """A second guest joins while the save for the first one is being written."""
    w = session(slots=(1,))
    w.host.g.state["saveTicks"] = 40
    w.connect(2)
    w.step(1.5)  # the save for guest 2 has its content, its file is not ready
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(1.5)
    assert not w.host.part_spots("rock"), "the edit did not wait behind the fence"
    w.connect(3)
    w.step(20)
    w.assert_same("after both joins")
    w.assert_no_errors()
    saves = sum(1 for c in w.host.g.calls.values() if c["name"] == "SaveParkToFile") - 1  # minus guest 1's own join
    assert w.peers[3].g.state["reloads"] >= 1, "the second joiner got no save at all"
    assert w.peers[3].part_spots("rock"), "the second joiner only got the save taken before it connected"
    assert saves == 2, f"{saves} save(s) for 2 joins"
    assert w.peers[2].g.state["reloads"] == 1, "the first joiner was reloaded for the second"


def case_b2():
    """A builder's edit still waits on the host when the host saves for a joiner."""
    w = session(slots=(1, 2))
    w.host.g.state["editorBusy"] = True
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(3)
    assert w.host.part_spots("rock") == [] and w.peers[2].part_spots("rock"), "the edit is not waiting on the host only"
    w.connect(3)
    w.step(8)
    w.host.g.state["editorBusy"] = False
    w.step(10)
    w.assert_no_errors()
    assert w.peers[3].g.state["reloads"] == 1, "the joiner did not load the zoo once"
    assert w.host.part_spots("rock"), "the host never applied the edit"
    assert w.peers[3].part_spots("rock"), "an edit of another builder is neither in the joiner's save nor replayed"
    w.assert_same("after the join")


def case_b2_during_save():
    """A builder places a part after the save for a joiner took its content, before the joiner starts holding edits."""
    w = session(slots=(1,))
    w.host.g.state["saveTicks"] = 40
    w.connect(2)
    w.step(1.5)
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(12)
    w.assert_no_errors()
    assert w.peers[2].g.state["reloads"] == 1 and w.host.part_spots("rock"), "no join, or the host lacks the edit"
    assert w.peers[2].part_spots("rock"), "the joiner lost an edit made while its save was written"
    w.assert_same("after the join")


def case_b5():
    """The host's brush is down when the save for a joiner is taken: the dab is in the save and is also sent afterwards."""
    w = session(slots=(1,))
    w.connect(3)
    w.host.g.dab("push", 0, 90, 1, True)
    w.step(1)
    w.host.g.releaseBrush()
    w.step(15)
    w.assert_no_errors()
    assert w.peers[3].g.state["reloads"] == 1 and w.edits_sent(0, 0x23), "no join, or the dab was not sent"
    heights = [p.world()["heights"].get("0,90") for p in (w.host, w.peers[3])]
    assert heights[0] == 1, heights
    assert heights[1] == 1, f"a dab already in the save was applied again: host and joiner have {heights}"


def case_resync_both_sides():
    """Everyone builds while two guests are resynced: nothing is lost, nothing is doubled, the third does not reload."""
    for seed in range(4):
        w = session(delays=(0.1, 0.4, 0.8), seed=seed, jitter=0.2)
        before = [w.peers[s].g.state["reloads"] for s in (1, 2, 3)]
        w.host.g.state["saveTicks"] = 15
        w.host.g.mgr._SendBaseline(w.host.g.mgr, 1)
        w.host.g.mgr._SendBaseline(w.host.g.mgr, 2)
        n = 0
        for _ in range(80):
            for p in w.peers:
                if w.rng.random() < 0.3 and p.may_build():
                    n += 1
                    p.g.placePart(f"rock{n}", 5 * n, 0, 5 * p.slot)
            w.step(0.1)
            w.held += [sum(1 for _ in p.g["__PZ2CoopBridgeState"]["tHeldIn"] or ()) for p in w.peers[1:3]]
        w.step(30)
        w.assert_no_errors()
        assert n >= 20 and any(b for b in w.held), f"seed {seed}: {n} edits, held at the guests: {w.held}"
        assert [w.peers[s].g.state["reloads"] - b for s, b in zip((1, 2, 3), before)] == [1, 1, 0], "reloads"
        w.assert_same(f"after the resync (seed {seed})")
        lost = [k for k in range(1, n + 1) if len(w.host.part_spots(f"rock{k}")) != 1]
        assert not lost, f"seed {seed}: lost or doubled on the host: {lost}"


def case_resync_one():
    """Resync for chosen players (task 1.4): only they reload, two clicks before the next tick both count."""
    w = session()
    bridge = w.host.g.Bridge

    def reloads():
        return [w.peers[s].g.state["reloads"] for s in (1, 2, 3)]

    def steam_id(slot):
        return w.host.g["__PZ2CoopBridgeState"]["tPlayers"][slot]["sId"]
    assert reloads() == [1, 1, 1], reloads()
    bridge.RequestResync(steam_id(2))
    w.step(9)
    assert reloads() == [1, 2, 1], f"resync of Bob only: {reloads()}"
    bridge.RequestResync(steam_id(1))
    bridge.RequestResync(steam_id(3))
    w.step(9)
    assert reloads() == [2, 2, 2], f"resync of two players: {reloads()}"
    bridge.RequestResync("76561197960265729")
    bridge.RequestResync(steam_id(0))
    w.peers[1].g.Bridge.RequestResync(w.host.g["__PZ2CoopBridgeState"]["tPlayers"][2]["sId"])
    w.sent.clear()
    w.step(9)
    assert reloads() == [2, 2, 2] and not w.edits_sent(0, 0x02), f"a stranger, the host or a guest started a resync: {reloads()}"
    bridge.RequestResync(steam_id(3))
    w.disconnect(3)
    w.step(9)
    assert reloads() == [2, 2, 2] and not w.edits_sent(0, 0x02), f"the chosen player left: {reloads()}"
    w.host.g.placePart("rock", 10, 0, 10)
    w.step(3)
    w.assert_no_errors()
    assert w.peers[1].part_spots("rock") and w.peers[2].part_spots("rock"), "edits stay held after the resyncs"


def case_edit_before_load():
    """A resynced guest draws a path just before its save arrives: it is sent before the zoo is replaced."""
    w = session(slots=(1, 2))
    w.host.g.mgr._SendBaseline(w.host.g.mgr, 1)
    while not w.edits_sent(0, 0x02):
        w.step(TICK)
    w.peers[1].g.drawPath(0, 10, 0, 10, "A")
    w.step(15)
    w.assert_no_errors()
    assert [w.peers[s].g.state["reloads"] for s in (1, 2)] == [2, 1], "reloads"
    assert w.host.path_tags() == ["A"], f"the guest's last path is lost: {w.host.path_tags()}"
    w.assert_same("after the resync")


def case_two_joins_at_once():
    """Two guests connect in the same moment: one save, shared."""
    w = session(slots=(1,))
    saves = w.save_count()
    w.connect(2)
    w.connect(3)
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(15)
    w.assert_no_errors()
    assert w.save_count() - saves == 1, "two joins at once need one save"
    assert [w.peers[s].g.state["reloads"] for s in (1, 2, 3)] == [1, 1, 1], "reloads"
    w.assert_same("after the joins")


def case_failed_save():
    """Saving fails: everything that waited goes on; a resynced guest keeps its zoo, a joiner's join ends with an error."""
    w = session(slots=(1, 2))
    w.host.g.state["saveFails"] = True
    w.host.g.state["saveTicks"] = 30
    w.host.g.mgr._SendBaseline(w.host.g.mgr, 1)
    w.connect(3)
    w.step(1)
    w.host.g.placePart("hostrock", 10, 0, 10)
    w.peers[1].g.placePart("ownrock", 20, 0, 10)
    w.peers[2].g.placePart("rock", 30, 0, 10)
    w.peers[1].g.dab("push", 0, 90, 1, False)
    w.step(10)
    w.assert_no_errors()
    assert w.host.world()["heights"] == {"0,90": 1.0}, f"the dab is lost or doubled: {w.host.world()['heights']}"
    assert sorted(w.roles) == [1, 2], f"still here: {sorted(w.roles)}"
    assert w.peers[3].g["__PZ2CoopBridgeState"]["tSession"]["sError"] == "zoo_transfer_failed", "the joiner got no error"
    assert [w.peers[s].g.state["reloads"] for s in (1, 2)] == [1, 1], "reloads"
    for name in ("hostrock", "ownrock", "rock"):
        assert len(w.host.part_spots(name)) == 1, f"{name} lost or doubled"
    w.assert_same("after the failed save")


def case_join_time_limit():
    """The host never finishes its preview: told who waits, the join ends after 120 s, the edits are applied afterwards."""
    w = session(slots=(1, 2))
    w.host.g.dab("push", 50, 90, 1, True)  # the host holds its brush: remote dabs wait
    w.peers[1].g.dab("push", 0, 90, 1, False)
    w.step(4)
    assert "0,90" in w.peers[2].world()["heights"] and "0,90" not in w.host.world()["heights"], "the dab is not waiting on the host only"
    saves = w.save_count()
    w.connect(3)
    w.step(8)
    texts = [p["tEntry"]["sNotificationString"] for p in w.host.g.popouts.values()]
    assert any("Cid is waiting for your zoo" in x for x in texts), texts
    w.peers[2].g.placePart("rock2", 20, 0, 10)
    w.step(118)
    w.host.g.releaseBrush()
    w.step(8)
    assert w.save_count() == saves and 3 not in w.roles, "the join did not end"
    texts = [p["tEntry"]["sNotificationString"] for p in w.host.g.popouts.values()]
    assert any("Could not send your zoo to Cid" in x for x in texts), texts
    assert w.host.part_spots("rock2"), "an edit that waited behind the fence is lost"


def case_lost_save():
    """The save never arrives: the guest's join ends with an error after the hold time."""
    w = session(slots=(1,))
    w.connect(2)
    w.lose_saves = True
    w.step(310)
    assert 2 not in w.roles and 1 in w.roles, f"still here: {sorted(w.roles)}"
    assert w.peers[2].g["__PZ2CoopBridgeState"]["tSession"]["sError"] == "zoo_transfer_failed", "no error"


def case_version_mismatch():
    """One guest's mod version differs: the other guest's hello and leave do not hide it; its own leave does."""
    w = session(slots=(1, 2))
    mismatch = w.host.g.Bridge.GetVersionMismatch
    w.host.packet(2, 0x01, json.dumps({"ver": "0.0.1"}), None, "")
    w.host.packet(1, 0x01, "{}", None, "")
    w.step(TICK)
    assert "0.0.1" in (mismatch() or ""), "Ann's hello hides Bob's version mismatch"
    w.disconnect(1)
    w.step(TICK)
    assert "0.0.1" in (mismatch() or ""), "Ann's leave hides Bob's version mismatch"
    w.connect(1)
    w.step(TICK)
    w.disconnect(2)
    w.step(TICK)
    assert mismatch() is None, "Bob's mismatch stays after he left"


def case_b6():
    """One of two riders leaves the session."""
    w = session(slots=(1, 2))
    w.peers[1].g.Bridge.SendPacket(0x12, None, py_to_lua(w.peers[1].rt, {"k": "vehicle", "op": "seat", "seat": 2}))
    w.peers[2].g.Bridge.SendPacket(0x12, None, py_to_lua(w.peers[2].rt, {"k": "vehicle", "op": "seat", "seat": 1}))
    w.step(1)
    seats = w.host.g["__PZ2CoopVehiclesState"]["tSeats"]
    assert seats[2] and seats[2]["peer"] == 1 and seats[1] and seats[1]["peer"] == 2, "riders not seated on the host"
    w.disconnect(1)
    w.step(0.5)
    seats = w.host.g["__PZ2CoopVehiclesState"]["tSeats"]
    assert seats[2] is None, "the leaver keeps its seat"
    assert (seats[1] and seats[1]["peer"] == 2), "the remaining rider (the driver) lost its seat"
    w.disconnect(2)
    w.step(0.5)
    assert w.host.g["__PZ2CoopVehiclesState"]["tSeats"][1] is None, "the driver who left keeps its seat"


def case_b7():
    """A guest rides; another guest joins later; the rider is resynced (it gets out) and the joiner must see that too."""
    w = session(slots=(1,))

    def seat(peer, n):
        s = w.peers[peer].g["__PZ2CoopVehiclesState"]["tSeats"][n]
        return s and s["peer"]
    rider = w.peers[1]
    rider.g["__PZ2CoopVehiclesState"]["nLocalSeat"] = 2
    rider.g.Bridge.SendPacket(0x12, None, py_to_lua(rider.rt, {"k": "vehicle", "op": "seat", "seat": 2}))
    w.step(1)
    assert seat(0, 2) == 1, "the rider is not seated on the host"
    w.connect(2)
    w.step(9)
    assert seat(2, 2) == 1, "the later guest does not see the rider in its seat"
    assert seat(0, 2) == 1, "the join took the rider's seat on the host"
    w.host.g.Bridge.RequestResync("1001")
    w.step(9)
    w.assert_no_errors()
    assert seat(0, 2) is None and seat(2, 2) is None, "the rider's old seat stays taken after its zoo was reloaded"


# ---- the flaws (docs/FOUR_PLAYER_PLAN.md) ------------------------------------------------------------------------------
def case_a2():
    """Two guests redraw the same path at the same time."""
    w = session(delays=(0.2, 0.2, 0.2))
    w.peers[1].g.drawPath(0, 4, 0, 2, "A")
    w.peers[2].g.drawPath(0, 4, 0, 2, "B")
    w.step(15)
    w.assert_no_errors()
    tags = [p.path_tags() for p in w.peers]
    assert all(t in (["A"], ["B"]) for t in tags), f"not the swap this case is about: {tags}"
    flaw_unless(len({t[0] for t in tags}) == 1, f"paths ended swapped: {tags}")


def case_a3():
    """Two guests push and flatten the same ground at the same time."""
    w = session(delays=(0.2, 0.2, 0.2))
    w.peers[1].g.dab("push", 0, 90, 2)
    w.peers[2].g.dab("flatten", 0, 90, 1)
    w.step(10)
    w.assert_no_errors()
    for to in range(4):
        assert sum(1 for t, _, p, _ in w.got if t == to and p == 0x23) == (1 if to in (1, 2) else 2), "a dab did not arrive"
    heights = [p.world()["heights"].get("0,90") for p in w.peers]
    flaw_unless(len(set(heights)) == 1, f"ground heights differ: {heights}")


def case_a4():
    """Two guests move the same object at the same time."""
    w = session(delays=(0.2, 0.2, 0.2))
    w.host.g.placePart("bench", 30, 0, 30)
    w.step(14)
    w.assert_same("before the moves")
    w.peers[1].g.movePart("bench", 33, 0, 30)
    w.peers[2].g.movePart("bench", 30, 0, 33)
    w.step(15)
    w.assert_no_errors()
    spots = [p.part_spots("bench") for p in w.peers]
    assert all(spots), f"the bench vanished: {spots}"
    flaw_unless(all(len(s) == 1 for s in spots), f"copies of one moved object: {spots}")


def case_a5_editor_busy():
    """A guest's editor is busy for 40 s while parts and a path arrive: all applied in order, other areas do not wait."""
    w = session()
    slow = w.peers[3]
    slow.g.state["editorBusy"] = True
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(1)
    w.peers[1].g.movePart("rock", 10, 0, 12)
    w.peers[1].g.drawPath(40, 44, 40, 42, "A")
    w.step(20)
    assert slow.path_tags() == ["A"], "a path elsewhere waited for the editor"
    w.step(20)
    slow.g.state["editorBusy"] = False
    w.step(12)
    w.assert_no_errors()
    w.assert_same("after the wait")
    assert slow.part_spots("rock") == [(10, 12)], slow.part_spots("rock")


def case_a5_refused():
    """A guest's editor refuses a part once and would accept it a moment later."""
    w = session()
    slow = w.peers[3]
    slow.g.state["editorRefuse"] = True
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(4)
    slow.g.state["editorRefuse"] = False
    w.step(10)
    w.assert_no_errors()
    assert [len(p.part_spots("rock")) for p in w.peers] == [1] * 4, "lost or doubled"
    assert not w.host.g.Bridge.NeedsRepair(3), "an edit that was applied asks for a repair"


def case_a5_repair():
    """A guest's editor refuses a part for good: the host learns who needs a resync, and the resync ends it."""
    w = session()
    slow = w.peers[3]
    slow.g.state["editorRefuse"] = True
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.peers[2].g.placePart("bench", 60, 0, 60)
    w.step(30)
    w.assert_no_errors()
    needs = w.host.g.Bridge.NeedsRepair
    assert [bool(needs(s)) for s in (1, 2, 3)] == [False, False, True], "the host does not know who lacks an edit"
    texts = [p["tEntry"]["sNotificationString"] for p in w.host.g.popouts.values()]
    assert sum("Cid misses a change" in x for x in texts) == 1, texts
    slow.g.state["editorRefuse"] = False
    w.host.g.Bridge.RequestResync("1003")
    w.step(10)
    assert not needs(3), "still marked after the resync"
    w.assert_same("after the resync")


def case_a5_already_there():
    """The editor places a part but never reports it: the retry finds it instead of placing it twice."""
    w = session(slots=(1, 2))
    other = w.peers[2]
    other.rt.execute("""local fn = editMode.RequestUndoOperation
      editMode.RequestUndoOperation = function(self, f, b, post) return fn(self, f, b, nil) end""")
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(40)
    w.assert_no_errors()
    assert [len(p.part_spots("rock")) for p in w.peers[:3]] == [1] * 3, "placed twice"
    assert not w.host.g.Bridge.NeedsRepair(2), "a part that is there asks for a repair"


def case_a5_undo_retries():
    """The undo system is taken at each commit of a path for a minute, then free."""
    w = session()
    slow = w.peers[3]
    slow.g.state["stealUndo"] = True
    w.peers[1].g.drawPath(0, 4, 0, 2, "A")
    w.step(60)
    assert not slow.path_tags(), "the undo system was not taken"
    slow.g.state["stealUndo"] = False
    w.step(10)
    w.assert_no_errors()
    w.assert_same("after the retries")
    assert slow.path_tags() == ["A"]


def case_a5_file_reused():
    """A path waited until its received file was replaced by a newer one: never applied with the wrong content."""
    w = session(slots=(1, 2))
    slow = w.peers[2]
    slow.g.state["stealUndo"] = True
    w.peers[1].g.drawPath(0, 4, 0, 2, "A")
    w.step(6)
    for k in range(1, w.rx + 1):
        slow.packet(1, 0x22, '{"k": "path", "x0": 90000, "x1": 90100, "z0": 0, "z1": 100, "n": 0}', "{}", f"rx_{k}.bin")
    w.step(1)
    slow.g.state["stealUndo"] = False
    w.step(10)
    assert slow.path_tags() == [], f"applied from a foreign file: {slow.path_tags()}"
    assert w.host.g.Bridge.NeedsRepair(2), "no repair asked for"


def _build_state(peer, lua):
    """Runs Lua with `b` = BuildSync's state table."""
    return peer.rt.execute('local B = require("PZ2Coop.BuildSync") local _, b = debug.getupvalue(B.IsIdle, 1) ' + lua)


def case_r1_premade():
    """After a whole blueprint the player keeps building: what is outside its box is sent, its pieces are not."""
    for remote in ("true", "false"):
        w = session(slots=(1, 2))
        g = w.peers[1]
        g.g.openPremade(5)
        _build_state(g, f"b.bPremadeRemote = {remote}")
        g.g.placePart("piece", 9, 0, 9)
        g.g.drawPath(-3, 3, -3, 3, "piece")
        g.g.placePart("own", 20, 0, 0)
        g.g.drawPath(60, 64, 0, 2, "own")
        for k in range(8):
            w.step(2)
            g.g.placePart(f"rock{k}", 3 + k, 0, 3)  # inside the box, long after
        w.step(8)
        w.assert_no_errors()
        assert not w.host.part_spots("piece"), "a piece of the blueprint was sent on its own"
        assert w.host.part_spots("own"), "a part outside the blueprint was not sent"
        assert w.host.path_tags() == ["own"], f"paths on the host: {w.host.path_tags()}"
        got = [k for k in range(8) if w.host.part_spots(f"rock{k}")]
        assert got[-6:] == [2, 3, 4, 5, 6, 7], f"parts placed later were withheld: {got}"


def case_r2_host_lacks():
    """The host cannot apply a guest's part: no guest is marked for Resync, host and author are told, others are not."""
    w = session()
    w.host.g.state["editorRefuse"] = True
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(30)
    w.assert_no_errors()

    def notices(p):
        return [x["tEntry"]["sNotificationString"] for x in p.g.popouts.values()]
    assert [len(p.part_spots("rock")) for p in w.peers] == [0, 1, 1, 1], "not the case this is about"
    assert not any(w.host.g.Bridge.NeedsRepair(s) for s in (1, 2, 3)), "a Resync is advised that removes the edit"
    assert len(list(w.host.g.Bridge.GetHostMissing().values())) == 1
    assert sum("Ann's change could not be made here" in x for x in notices(w.host)) == 1, notices(w.host)
    assert sum("The host could not make your change" in x for x in notices(w.peers[1])) == 1, notices(w.peers[1])
    assert not any("could not make" in x for p in w.peers[2:] for x in notices(p)), "others were told too"
    w.host.g.state["editorRefuse"] = False
    w.host.g.Bridge.RequestResync("1001")
    w.step(10)
    assert list(w.host.g.Bridge.GetHostMissing().values()), "forgotten while Bob and Cid still have the edit"
    w.host.g.Bridge.RequestResync()
    w.step(10)
    assert not list(w.host.g.Bridge.GetHostMissing().values()), "still listed after everyone was resynced"
    w.assert_same("after the Resync of everyone")


def case_r2_forged():
    """A guest cannot send the host-only notice, and a notice's text cannot carry markup."""
    w = session(slots=(1, 2))
    g = w.peers[1]
    g.g.Bridge.SendPacket(0x12, None, py_to_lua(g.rt, {"k": "session", "op": "host_missing", "slot": 2, "w": "path"}))
    g.g.Bridge.SendPacket(0x12, None, py_to_lua(g.rt, {"k": "session", "op": "unsent", "w": "<b>[x]|" * 20}))
    w.step(1)
    assert not any("could not make" in x["tEntry"]["sNotificationString"] for x in w.peers[2].g.popouts.values())
    texts = [x["tEntry"]["sNotificationString"] for x in w.host.g.popouts.values()]
    assert any("missing here (edit)" in x for x in texts) and not any("<b>" in x for x in texts), texts


def case_r3_missed_delete():
    """A guest's copy of a deleted part is 40 cm off: it is deleted. Two copies to choose from: a repair is asked for.
    Both players delete one part at once: no repair."""
    for copies in (1, 2):
        w = session(slots=(1, 2))
        w.host.g.placePart("rock", 10, 0, 10)
        w.step(14)
        w.peers[2].g.driftPart("rock", 0.4, copies)
        w.host.g.deletePart("rock")
        w.step(12)
        w.assert_no_errors()
        if copies == 1:
            assert not w.peers[2].part_spots("rock"), "the drifted copy stays"
        assert bool(w.host.g.Bridge.NeedsRepair(2)) == (copies == 2)
    w = session(slots=(1, 2))
    w.host.g.placePart("rock", 10, 0, 10)
    w.step(14)
    w.peers[1].g.deletePart("rock")
    w.peers[2].g.deletePart("rock")
    w.step(12)
    w.assert_same("after both deletes")
    assert not any(w.host.g.Bridge.NeedsRepair(s) for s in (1, 2)) and not list(w.host.g.Bridge.GetHostMissing().values())


def case_r4_areas():
    """Own parts placed far away while a remote terrain stroke or path is committed are sent."""
    for what in ("dab", "path"):
        w = session(slots=(1, 2))
        g = w.peers[2]
        # A commit takes 1 s there, and the player places a part in the middle of it.
        g.rt.execute("""local n, fn = 0, api.undo.IsOperationComplete
          api.undo.IsOperationComplete = function(...)
            if not Bridge.IsApplying() or n >= 10 then return fn(...) end
            n = n + 1
            if n == 5 then placePart("far_rock", 400, 0, 400) end
            return false
          end""")
        if what == "dab":
            w.peers[1].g.dab("push", 0, 90, 2)
        else:
            w.peers[1].g.drawPath(0, 4, 0, 2, "A")
        w.step(14)
        w.assert_no_errors()
        assert g.part_spots("far_rock"), "no commit to build in"
        assert all(len(p.part_spots("far_rock")) == 1 for p in w.peers[:3]), f"{what}: the far part was not sent"
        w.assert_same("after the edits")


def case_r6_order():
    """A player's stroke, stamp and stroke arrive in one go: applied in that order."""
    w = session(slots=(1,))
    g = w.peers[1]
    g.g.watchTerrain()
    g.g.state["previewFrames"] = 5
    dab = {"k": "terrain", "dabs": [{"op": "pushpull", "x": 0, "y": 0, "z": 0, "sz": 400, "int": 1000}]}
    stamp = {"k": "terrain", "op": "shapestamp", "shape": "cube", "sx": 400, "sy": 400, "sz": 400, "x": 0, "y": 0, "z": 0}
    for d in (dab, stamp, dab):
        g.packet(0, 0x23, json.dumps(d), None, None)
    w.step(6)
    order = list(g.g.order.values())
    assert order == ["dab", "stamp", "dab"], order


def _path_beside_remote_part(x0):
    w = session()
    w.peers[1].g.placePart("rock", 10, 0, 10)
    for _ in range(50):
        w.step(TICK)
        if w.peers[2].part_spots("rock"):
            break
    assert w.peers[2].part_spots("rock"), "the part did not reach the guest"
    w.step(1)  # past the 0.5 s in which commits still count as the replay's own
    w.peers[2].g.drawPath(x0, x0 + 4, 9, 11, "own")
    w.step(8)
    w.assert_no_errors()
    assert w.peers[2].path_tags() == ["own"]
    return all(p.path_tags() == ["own"] for p in w.peers)


def case_a8():
    """A guest draws a path beside a part it received a second ago."""
    assert _path_beside_remote_part(30), "control: a path 18 m away did not reach the others"
    assert _path_beside_remote_part(9), "the player's own path within 2 m and 3 s of a remote part was never sent"


def case_a8_footprint():
    """A remote object's footprint changes the path volume after its apply: not the player's edit, also not while the
    player places objects there."""
    w = session()
    w.peers[1].g.placePart("shop", 10, 0, 10)
    for _ in range(50):
        w.step(TICK)
        if w.peers[2].part_spots("shop"):
            break
    w.sent.clear()
    w.peers[2].g.footprint(9, 11, 9, 11)
    w.step(0.7)
    w.peers[2].g.placePart("bench", 14, 0, 10)
    w.step(8)
    w.assert_no_errors()
    assert not w.edits_sent(2, 0x22), "the footprint was sent back as an own path edit"
    assert len(w.host.part_spots("bench")) == 1


def case_a8_delete():
    """A guest deletes, moves and re-places parts it received a second ago."""
    w = session()
    for name, x in (("rock", 10), ("bench", 20)):
        w.peers[1].g.placePart(name, x, 0, 10)
    for _ in range(50):
        w.step(TICK)
        if w.peers[2].part_spots("rock") and w.peers[2].part_spots("bench"):
            break
    w.step(1.5)
    g = w.peers[2].g
    g.movePart("bench", 22, 0, 10)
    g.deletePart("rock")
    w.step(1.5)
    assert [len(p.part_spots("bench")) for p in w.peers] == [1] * 4, "the moved bench is doubled"
    assert not any(p.part_spots("rock") for p in w.peers), "the delete was not sent"
    g.placePart("rock", 10, 0, 10)
    w.step(8)
    w.assert_no_errors()
    assert [len(p.part_spots("rock")) for p in w.peers] == [1] * 4, "the re-placed rock was not sent"
    w.assert_same("after the edits")


def case_a9():
    """Edits a guest makes while a remote path's blueprint loads there, also inside its area: all sent, none echoed."""
    w = session()
    slow = w.peers[2]
    slow.g.state["loadDelay"] = 30
    w.peers[1].g.drawPath(0, 4, 0, 2, "A")
    for _ in range(50):
        w.step(TICK)
        if slow.g.state["loadDelay"] < 28:
            break
    assert 5 < slow.g.state["loadDelay"] < 28, "no long remote apply to build in"
    w.sent.clear()
    slow.g.placePart("far_rock", 80, 0, 80)
    slow.g.placePart("near_rock", 2, 0, 3)
    slow.g.drawPath(100, 104, 100, 102, "own")
    slow.g.dab("push", 120, 120, 2)
    w.step(14)
    w.assert_no_errors()
    assert slow.path_tags() == ["A", "own"], f"paths: {slow.path_tags()}"
    for part in ("far_rock", "near_rock"):
        assert all(len(p.part_spots(part)) == 1 for p in w.peers), f"{part} was not sent, or came back"
    w.assert_same("after the edits")
    n = {t: len(w.edits_sent(2, t)) for t in (0x20, 0x21, 0x22, 0x23)}
    assert n == {0x20: 2, 0x21: 0, 0x22: 1, 0x23: 1}, f"the guest sent {n}"


def case_a9_commit():
    """A part placed in the frames in which a remote part is committed, away from it."""
    w = session()
    other = w.peers[2]
    other.rt.execute("""local fn = editMode.RequestUndoOperation
      editMode.RequestUndoOperation = function(self, f, b, post)
        return fn(self, function(h) f(h) placePart("own_rock", 80, 0, 80) end, b, post)
      end""")
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(6)
    w.assert_no_errors()
    assert all(len(p.part_spots(n)) == 1 for p in w.peers for n in ("rock", "own_rock")), "lost or doubled"
    assert len(w.edits_sent(2, 0x20)) == 1, w.edits_sent(2, 0x20)


def case_r5_margin():
    """Parts a guest places 6-40 m from a part in the frames in which that part is applied there are sent."""
    w = session()
    other = w.peers[2]
    other.rt.execute("""local fn = editMode.RequestUndoOperation
      editMode.RequestUndoOperation = function(self, f, b, post)
        return fn(self, function(h)
          f(h)
          for _, n in ipairs({6, 10, 24, 40}) do placePart("own_" .. n, 10 + n, 0, 10) end
        end, b, post)
      end""")
    w.peers[1].g.placePart("rock", 10, 0, 10)
    w.step(8)
    w.assert_no_errors()
    for n in (6, 10, 24, 40):
        assert [len(p.part_spots(f"own_{n}")) for p in w.peers] == [1] * 4, f"the part {n} m away was not sent"
    assert len(w.edits_sent(2, 0x20)) == 4, w.edits_sent(2, 0x20)


def case_r10_footprint():
    """An own object's footprint is no path edit and the undo history is not touched; a path tool's edit is sent."""
    w = session(slots=(1, 2))
    g = w.peers[1]
    g.rt.execute("""undone = 0
      api.undo.CanUndo = function() return true end
      api.undo.Undo = function() undone = undone + 1 return 1 end""")
    g.g.placePart("shop", 10, 0, 10)
    g.g.footprint(9, 11, 9, 11)
    w.step(6)
    assert not w.edits_sent(1, 0x22) and g.g["undone"] == 0, (w.edits_sent(1, 0x22), g.g["undone"])
    g.g.drawPath(60, 64, 0, 2, "own")
    w.step(8)
    assert w.host.path_tags() == ["own"]
    w.assert_no_errors()


def repairs_sent(w):
    return int(_build_state(w.host, 'return b.tStats["sent repair"] or 0'))


def case_a2_host():
    """The host and a guest redraw one path at the same time, at several delays."""
    for d in (0.1, 0.3, 0.6):
        w = session(delays=(d, d, d))
        w.host.g.drawPath(0, 4, 0, 2, "H")
        w.step(0.2)
        w.peers[1].g.drawPath(0, 4, 0, 2, "A")
        w.step(20)
        w.assert_no_errors()
        w.assert_same(f"delay {d}")
        assert len(w.host.path_tags()) == 1, w.host.path_tags()
        n = repairs_sent(w)
        w.step(20)
        assert repairs_sent(w) == n <= 2, "repairs do not stop"


def case_a4_groups():
    """Two guests move one object at once and the first one moves it again at once: no copy is left, nothing is lost."""
    w = session(delays=(0.2, 0.2, 0.2))
    w.host.g.placePart("bench", 30, 0, 30)
    w.step(14)
    w.peers[1].g.movePart("bench", 33, 0, 30)
    w.peers[2].g.movePart("bench", 30, 0, 33)
    w.step(1)
    w.peers[1].g.movePart("bench", 36, 0, 30)
    w.step(20)
    w.assert_no_errors()
    w.assert_same("after the moves")
    assert w.host.part_spots("bench") == [(36, 30)], w.host.part_spots("bench")


def case_no_false_repairs():
    """Edits one after the other, and at once in different places, send no repair."""
    w = session()
    for i, p in enumerate(w.peers):
        p.g.drawPath(40 * i, 40 * i + 4, 0, 2, f"p{i}")
        p.g.dab("push", 40 * i, 90, 2)
        p.g.placePart(f"rock{i}", 40 * i, 0, 150)
    w.step(15)
    for i, p in enumerate(w.peers):
        p.g.drawPath(0, 4, 300, 302, f"same{i}")
        w.step(8)
        p.g.dab("push", 0, 390, 1)
        w.step(8)
        p.g.movePart("rock0", 5 + i, 0, 150)
        w.step(14)
    w.assert_same("after the edits")
    w.assert_no_errors()
    assert repairs_sent(w) == 0, f"{repairs_sent(w)} repairs without a conflict"


def case_g1_lag_paths():
    """G1 (0.5.1 playtest, 350+ ms): the host and a guest draw paths side by side at once and the guest keeps drawing;
    every stroke of both must end on every zoo (none vanishes), and the repairs stop."""
    for d in (0.35, 0.7):
        w = session(delays=(d, d, d))
        w.host.g.drawPath(0, 4, 0, 2, "H")
        w.step(0.1)
        for k in range(5):
            w.peers[1].g.drawPath(6 + 6 * k, 10 + 6 * k, 0, 2, f"A{k}")
            w.step(1.0)
        w.step(20)
        w.assert_no_errors()
        want = ["A0", "A1", "A2", "A3", "A4", "H"]
        tags = {NAMES[p.slot]: p.path_tags() for p in w.online()}
        assert all(t == want for t in tags.values()), f"delay {d}: strokes lost: {tags}"
        w.assert_same(f"delay {d}")
        n = repairs_sent(w)
        w.step(20)
        assert repairs_sent(w) == n, f"delay {d}: repairs do not stop"


def case_g1_repair_storm():
    """G1: the host and a guest draw one spot at once (one conflict, one repair), then the guest keeps drawing beside it
    every 1.6 s. Before the fix every later stroke "had not seen" the host's repair and sent the next repair: 11 area
    re-places on every zoo for 10 strokes. Now: one repair, no own stroke ever lost on the guest, all zoos the same."""
    for d in (0.35, 0.7):
        w = session(delays=(d, d, d))
        w.host.g.drawPath(0, 4, 0, 2, "H")
        w.step(0.1)
        w.peers[1].g.drawPath(0, 4, 0, 2, "A")
        drawn, lost = set(), set()
        for k in range(1, 11):
            for _ in range(16):
                w.step(TICK)
                lost |= drawn - set(w.peers[1].path_tags())
            w.peers[1].g.drawPath(0, 4, 3 * k, 3 * k + 2, f"A{k}")
            drawn.add(f"A{k}")
        for _ in range(250):
            w.step(TICK)
            lost |= drawn - set(w.peers[1].path_tags())
        w.assert_no_errors()
        assert not lost, f"delay {d}: the guest's own strokes vanished for a while: {sorted(lost)}"
        w.assert_same(f"delay {d}")
        assert repairs_sent(w) <= 2, f"delay {d}: {repairs_sent(w)} repairs for one conflict (repair storm)"


def case_conflict_after_join():
    """A guest that joined late, or was resynced, has seen what its save holds: its edits are no conflict."""
    w = session(slots=(1, 2))
    for k in range(3):
        w.peers[1].g.drawPath(0, 4, 0, 2, f"A{k}")
        w.step(6)
        w.host.g.dab("push", 2, 1, 1)
        w.step(4)
    w.connect(3)
    w.step(10)
    w.peers[3].g.drawPath(0, 4, 0, 2, "C")
    w.step(10)
    w.assert_same("after the joiner's edit")
    assert repairs_sent(w) == 0, "the joiner's first edit counts as a conflict"
    w.host.g.Bridge.RequestResync("1002")
    w.step(12)
    w.peers[2].g.drawPath(0, 4, 0, 2, "B")
    w.step(10)
    w.assert_same("after the resynced guest's edit")
    assert repairs_sent(w) == 0, "a resynced guest's edit counts as a conflict"


def case_slot_reused():
    """A player leaves, another gets the slot: its first edits count from one again and are no conflict, real ones are."""
    w = session(slots=(1, 2))
    for k in range(5):
        w.peers[2].g.drawPath(0, 4, 0, 2, f"B{k}")
        w.step(6)
    w.disconnect(2)
    w.step(3)
    w.connect(2)
    w.step(10)
    w.peers[2].g.drawPath(0, 4, 0, 2, "new")
    w.step(10)
    w.assert_same("after the new player's edit")
    assert repairs_sent(w) == 0
    w.peers[1].g.drawPath(0, 4, 0, 2, "X")
    w.peers[2].g.drawPath(0, 4, 0, 2, "Y")
    w.step(20)
    w.assert_same("after a conflict with it")


def case_conflict_pairs():
    """Every pair of place, move, delete, path and terrain on one spot by two players, several delays: all zoos match, repairs stop."""
    acts = {
        "place": lambda g, who: g.placePart(f"rock{who}", 2, 0, 1),
        "move": lambda g, who: g.movePart("bench", 2 + who, 0, 8),
        "delete": lambda g, who: g.deletePart("bench"),
        "path": lambda g, who: g.drawPath(0, 4, 0, 2, f"p{who}"),
        "push": lambda g, who: g.dab("push", 2, 1, 2),
        "flatten": lambda g, who: g.dab("flatten", 2, 1, 1 + who),
    }
    names = sorted(acts)
    for seed, (a, b) in enumerate((x, y) for x in names for y in names):
        w = session(slots=(1, 2), delays=(0.1 + 0.1 * (seed % 4), 0.3, 0.1), seed=seed, jitter=0.2)
        w.host.g.placePart("bench", 2, 0, 5)
        w.step(14)
        first = w.host if seed % 3 == 0 else w.peers[1]
        acts[a](first.g, 1)
        acts[b](w.peers[2].g, 2)
        w.step(20)
        w.assert_no_errors()
        w.assert_same(f"{a} / {b}")
        n = repairs_sent(w)
        w.step(8)
        assert repairs_sent(w) == n <= 3, f"{a} / {b}: {n} repairs"


def case_repair_forged():
    """A guest cannot send a ground repair, and rubbish counts do nothing."""
    w = session(slots=(1, 2))
    g = w.peers[1]
    body = {"k": "ground", "x0": 0, "y0": 0, "z0": 0, "x1": 200, "y1": 0, "z1": 200, "tg": {"x0": 0, "z0": 0, "nx": 1, "nz": 1, "c": [1, 900]}}
    g.g.Bridge.SendPacket(0x22, None, py_to_lua(g.rt, body))
    for q, b in ((-1, [9]), (1.5, "x"), ("a", [None]), (2 ** 60, [2 ** 60]), (3, [10 ** 9, 10 ** 9])):
        w.put(1, 0, 1, 0x22, json.dumps({"k": "path", "x0": 9000, "x1": 9100, "y0": 0, "y1": 10, "z0": 0, "z1": 100, "n": 0, "q": q, "b": b}))
    w.step(8)
    w.assert_no_errors()
    assert all(not p.world()["heights"] for p in w.peers[:3]), "a guest changed the ground with a repair"


def digests(w):
    """(sent by the host, compared by all guests)"""
    n = [w.peers[s].rt.execute('local a, b = require("PZ2Coop.DriftSync").Counts() return a * 100000 + b') for s in range(4)]
    return int(n[0]) // 100000, sum(int(x) % 100000 for x in n[1:])


def marked(w):
    return [bool(w.host.g.Bridge.NeedsRepair(s)) for s in (1, 2, 3)]


def case_a6_no_alarm():
    """Random edits by everyone: cells are compared, and no zoo is called different."""
    for seed in range(2):
        w = session(delays=(0.1, 0.4, 0.8), seed=seed, jitter=0.3)
        n = 0
        for _ in range(60):
            for p in w.peers:
                if w.rng.random() < 0.2 and p.may_build():
                    n += 1
                    x, z = w.rng.randrange(0, 130), w.rng.randrange(0, 130)
                    if w.rng.random() < 0.6:
                        p.g.placePart(f"rock{n}", x + 0.005, 0, z + 0.005)
                    else:
                        p.g.drawPath(x, x + 4, z, z + 2, f"p{n}")
            w.step(0.4)
        w.step(90)
        w.assert_no_errors()
        sent, compared = digests(w)
        assert sent >= 8 and compared >= 12, f"seed {seed}: {sent} sent, {compared} compared"
        assert marked(w) == [False] * 3, f"seed {seed}: false alarm, {[l for p in w.peers for l in p.logs if 'drift:' in l][:4]}"
        assert not any("differs" in l for p in w.peers for l in p.logs), [l for p in w.peers for l in p.logs if "differs" in l][:4]


def case_a6_found():
    """One missing, extra, moved and slightly moved object: found only where it should be, and only that guest is named."""
    for what in ("missing", "extra", "moved", "rounded"):
        w = session()
        for k in range(3):
            w.host.g.placePart(f"rock{k}", 5 + 4 * k, 0, 5)
        w.step(4)
        g = w.peers[2]
        if what == "missing":
            g.rt.execute('for id, p in pairs(state.parts) do if p.name == "rock1" then state.parts[id] = nil end end')
        elif what == "extra":
            g.g.addPart("rock9", 8, 0, 8)
        else:
            g.g.driftPart("rock1", 3.0 if what == "moved" else 0.3, 1)
        w.step(60)
        w.assert_no_errors()
        assert marked(w) == [False, what != "rounded", False], f"{what}: {marked(w)}"
        if what != "rounded":
            w.host.g.Bridge.RequestResync("1002")
            w.step(12)
            assert marked(w) == [False] * 3
            w.assert_same("after the resync")


def case_a6_path():
    """A path one guest lacks is repaired without a Resync; the others do not reload."""
    w = session()
    w.host.g.drawPath(4, 14, 4, 12, "A")
    w.step(5)
    g = w.peers[3]
    g.rt.execute("state.chunks = {}")
    before = [p.g.state["reloads"] for p in w.peers]
    w.step(80)
    w.assert_no_errors()
    w.assert_same("after the repair")
    assert marked(w) == [False] * 3 and [p.g.state["reloads"] for p in w.peers] == before


def case_a6_pending():
    """A guest that still waits with an edit is not compared."""
    w = session()
    w.peers[3].g.state["editorBusy"] = True
    w.host.g.placePart("rock", 10, 0, 10)
    w.step(60)
    assert marked(w) == [False] * 3, "a waiting edit counts as a difference"
    w.peers[3].g.state["editorBusy"] = False
    w.step(40)
    assert marked(w) == [False] * 3
    w.assert_same("after the wait")


def case_a7_viewer():
    """A viewer builds: it is told, nobody gets it, and on promotion the host is offered a Resync of that player only."""
    w = session()
    w.roles[2] = "viewer"
    w.player_list()
    w.step(1)
    v = w.peers[2]
    v.g.placePart("viewer_rock", 5, 0, 5)
    v.g.placePart("viewer_rock2", 9, 0, 5)
    w.step(5)
    texts = [x["tEntry"]["sNotificationString"] for x in v.g.popouts.values()]
    assert sum("not shared" in x and "You are a guest" in x for x in texts) == 1, texts
    assert marked(w) == [False] * 3, "offered before the promotion"
    w.roles[2] = "builder"
    w.player_list()
    w.step(2)
    assert marked(w) == [False, True, False], marked(w)
    w.host.g.Bridge.RequestResync("1002")
    w.step(12)
    w.assert_same("after the resync")
    v.g.placePart("rock", 20, 0, 5)
    w.step(6)
    w.assert_same("a builder again")
    w.roles[2] = "viewer"
    w.player_list()
    w.step(8)
    assert all(p.part_spots("rock") for p in w.peers), "a demotion lost an edit already sent"


CASES = [case_g1_lag_paths, case_g1_repair_storm, case_a6_no_alarm, case_a6_found, case_a6_path, case_a6_pending, case_a7_viewer, case_a2, case_a2_host, case_a3, case_a4, case_a4_groups, case_no_false_repairs, case_conflict_after_join, case_slot_reused,
         case_conflict_pairs, case_repair_forged, case_r5_margin, case_r10_footprint, case_relay, case_hub_rules, case_orders, case_controls, case_b4, case_version_mismatch, case_b6, case_b1, case_b3, case_b2,
         case_b2_during_save, case_b5, case_resync_both_sides, case_resync_one, case_edit_before_load, case_two_joins_at_once, case_failed_save, case_join_time_limit,
         case_lost_save, case_b7, case_a8, case_a8_footprint, case_a8_delete, case_a9, case_a9_commit,
         case_a5_editor_busy, case_a5_refused, case_a5_repair, case_a5_already_there, case_a5_undo_retries, case_a5_file_reused,
         case_r1_premade, case_r2_host_lacks, case_r2_forged, case_r3_missed_delete, case_r4_areas, case_r6_order]
KNOWN_FAILURES = []


def verdict(fn, known):
    """(problem or None, note) of one case."""
    try:
        fn()
    except Flaw as e:
        return (None, f"known failure: {e}") if known else (str(e), "")
    except Exception as e:  # noqa: BLE001 - any other error is a real failure, also in a known-failure case
        return f"{type(e).__name__}: {e}", ""
    return ("no longer fails: move it from KNOWN_FAILURES to CASES", "") if known else (None, "ok")


def shard_cases(k: int, n: int) -> list:
    """Shard k of n (0-based) for parallel runs: shard 0 is the 36-pair case_conflict_pairs alone (~65 s, about a
    third of the suite), the other shards split the rest round-robin. Together they run every case exactly once."""
    heavy = [case_conflict_pairs]
    if n < 2:
        return CASES + KNOWN_FAILURES
    if k == 0:
        return heavy
    rest = [fn for fn in CASES + KNOWN_FAILURES if fn not in heavy]
    return rest[k - 1::n - 1]


def main() -> int:
    only = [a for a in sys.argv[1:] if not a.startswith("-")]
    shard = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--shard=")), None)
    if shard:
        k, n = (int(x) for x in shard.split("/"))
        only = [fn.__name__ for fn in shard_cases(k, n)]
    failed = 0
    for fn in CASES + KNOWN_FAILURES:
        if only and fn.__name__ not in only:
            continue
        problem, note = verdict(fn, fn in KNOWN_FAILURES)
        if problem:
            failed += 1
            print(f"FAIL {fn.__name__}: {problem}")
        elif "-v" in sys.argv:
            print(f"{fn.__name__}: {note}")
    if failed:
        return 1
    if shard:
        print(f"ok: four-peer E2E shard {shard} ({len(only)} cases)")
        return 0
    if only:
        print("ok: " + " ".join(only))
        return 0
    print(f"ok: four-peer E2E ({len(CASES)} cases pass, {len(KNOWN_FAILURES)} known failures still fail as recorded)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
