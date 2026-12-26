-- Build sync via blueprint files + quantized spatial keys (CLAUDE.md rule 3).
--
-- Synced object kinds (an "object" is a table key in this module):
--   building group   number  (group ID)      key = AABB centre + extents (scenery_group:CalculateBuildingGroupAABB)
--   loose part       "p"..ID (placement ID)  key = resource name + world position + yaw/pitch/roll; sent as
--                    parameters (no file). Part edits run inside the active editor via
--                    editMode:RequestUndoOperation (as every vanilla info popup does): committing a single part
--                    from our own change list crashed the engine at PlanetZoo2.exe+0x71675e4 three times
--                    (blueprint and by-name alike, crash dumps 2026-11-12 08:53 / 09:02 / 09:14).
-- Habitats and path volumes are only *recorded* this round: their commits are logged and a test blueprint
-- is saved ("save-proof") to show whether the blueprint pipeline can carry them (docs/MEGA_TEST.md).
--
-- Retail strips every group enumerator (scenery:GetAllBuildingIDs, placement:GetAllPlacementPartHolderIDs),
-- so changes are tracked per commit instead of by snapshot diff (facts: LUA_API_MAP.md §10a, diag.log):
--   pre-image: the undo hierarchy's EditExistingPart(s) / DestroyExistingPart(s) are wrapped on its class
--              metatable; vanilla moves pass the touched part IDs there while they still exist.
--   post-image: MsgType_PlacementPartCommittedMessage lists committed part IDs (nPlacementPartID).
--   settle:    a local CommitPreview token completes, or an undo/redo completes. Every object seen this
--              session is re-keyed on each settle (the retail delete tool bypasses the hierarchy hooks).
-- Changed key -> ACTION_DELETE_SPATIAL (old) + ACTION_PLACE_OBJECT (new, blueprint file attached).
-- Apply:  placement follows managers.assetsshowroomdebugmanager.lua:806-850 and the preview/adjust/commit
--         order of managers.blueprintdebugsavemanager.lua:_UpdateBlueprint; part removal follows
--         components.ui.exhibitinfopopup.lua:1818 (NonYielding_AddPartToDestroyIntoCompositeObject).
local global = _G
local api = global.api
local string = global.string
local table = global.table
local error = global.error
local select = global.select
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local coroutine = global.coroutine
local setmetatable = global.setmetatable
local getmetatable = global.getmetatable
local rawget = global.rawget
local rawset = global.rawset
local require = global.require
local next = global.next
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Quaternion = require("Quaternion")
local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
local Bridge = require("PZ2Coop.Bridge")

local BuildSync = module(...)

local c_nPlaceObject = 0x20
local c_nDeleteSpatial = 0x21
-- ponytail: AABB centres of a re-placed blueprint are not bit-identical across machines; 25 cm search
-- radius instead of the spec's 5 cm until real drift is measured in-game.
local c_nSearchRadiusMm = 250
local c_nDriftSearchMm = 600 -- for a delete that found nothing at its place
local c_nGoneWindow = 60.0
local c_nUndoRedoSettle = 0.5
local c_nAfterLocalCommit = 1.0 -- seconds a remote editor change waits after the player's own commit
-- Blueprint files are kept for undo (a deleted building is rebuilt from its last saved state), so slots are
-- recycled late. ponytail: undo of a building whose slot was reused restores the wrong blueprint.
local c_nClipSlots = 512
local c_nJournalLimit = 100
local c_nPartBatchMin = 4 -- >= this many neighbouring loose parts in one settle travel as one k = "pb" batch packet
local c_nPartBatchMax = 64 -- max loose parts per wire k = "pb" packet (bounded by 64 KB mem_bridge ring, PERF-02)
local c_nPartWireBytesMax = 20000 -- approximate JSON byte budget per wire k = "pb" packet (PERF-02)
local c_nPartApplyBatchMax = 256 -- max loose parts coalesced into one receiver ModeOperation commit (PERF-02)
local c_nPartFallbackChunk = 16 -- intermediate fallback chunk size if Cobra refuses a large batch (PERF-02)
local c_nPartBatchMaxSpanCm = 2500 -- 25 m: keep sparse unrelated parts separate so distant edits never block each other
local c_nPartStampMaxSpanCm = 12000 -- 120 m: nature stamps (>= 8 parts or brush tool) and incoming pb batches span wider (PERF-02)
local c_nPartOutDebounce = 0.22 -- s: coalesce rapid loose-part brush commits before sending (PERF-02)
local c_nPartOutMaxHold = 0.60 -- s: max hold before flushing an active brush stroke (PERF-02)
local c_nMaxRemoteEdits = 256 -- recent remote edit footprints kept to block clobbering a partner's edit on Ctrl+Z
local c_nMaxFlexiChannels = 16
local c_bYieldBreadcrumbs = rawget(global, "PZ2COOP_DEV_BREADCRUMBS") == true
-- A replayed remote action commits and messages asynchronously; local detections within this window and
-- radius of a replayed key are the replay's own echo (CLAUDE.md rule 2).
-- ponytail: a genuine local edit at the same spot within 5 s of a replay is absorbed too.
local c_nEchoWindow = 10.0
-- Commit messages of a replayed action can arrive just after it finishes; this long after a replay they are
-- still counted as the replay's own. ponytail: a genuine local edit inside this window is not sent.
local c_nRemoteGrace = 0.5
-- What happens further than this from every remote job of the last c_nRemoteAreaKeep seconds is the player's own.
local c_nRemoteMarginCm = 500
local c_nRemoteAreaKeep = 2.0
-- A previewed remote placement further than this from its target is shifted before commit.
local c_nDriftToleranceCm = 2
local c_nSettleLogLimit = 300
local c_nToolLogLimit = 300
local c_nProofLimit = 3
local c_nModeOpTimeout = 30 -- seconds to wait for an idle editor / for its commit of a remote part edit
-- Guard helpers grouped in one table to stay well below Lua's 200-local limit.
-- nAfterMove / nAfterStroke: seconds remote build jobs wait after the player's last move preview / terrain stroke
-- (MultiFeatureMove drops its preview between frames; a remote delete then crashed at +0x7042DFE). nGateMaxWait: deadlock
-- fallback for the settle/save and stroke gates in NextRunnableJob.
local Guard = {nBlueprintReadyTimeout = 15.0, nAfterMove = 1.0, nAfterStroke = 0.5, nGateMaxWait = 20.0}
local c_nDefaultExtentCm = 5000 -- footprint of a remote building whose sender gave none
local c_nMaxExtentCm = 100000
local c_nEditorGoneFrames = 10
local c_nSameSpotMm = 20 -- a replayed place this close to an equal object is already in the loaded zoo
local c_nGroupFitCm = 10 -- a remote group delete takes only a group this close to the sender's box size
local c_nEditorWait = 5 -- seconds a remote part waits for an idle editor before other jobs get a turn
local c_nRetryDelay = 2.0
local c_nMaxFails = 3 -- retries of a refused remote edit; then the host is asked to repair it
-- Seconds after a premade blueprint commit (extended while its pieces keep settling) during which its groups,
-- fences, paths and lakes are not sent on their own: the whole blueprint went as one k = "bp" packet.
-- Only inside the blueprint's box. Live 2026-12-01 (tools/eval_probes/premade_box.lua, 9 blueprints): all pieces commit
-- within 0.1 s, at most 4.1 m outside the box of the move object's control points (65 % of its half size).
-- ponytail: a genuine edit inside that box in this time is not sent either.
local c_nPremadeQuiet = 3.0
local c_nMovedWindow = 5.0 -- s in which an own object explains a path change under it
local c_nPremadePiece = 1.0 -- a piece keeps the window open this long
local c_nPremadeCap = 10.0 -- at most this long after the commit
local c_nPremadeMarginCm = 500
local c_nPremadeDefaultCm = 3000 -- half size when the move object gives no box
local c_nPremadeLakes = 15.0 -- lakes fill later than the pieces
-- Undo hierarchy methods that receive the IDs of existing parts before they are moved or destroyed.
local c_tPreImageMethods = {"EditExistingPart", "EditExistingParts", "DestroyExistingPart", "DestroyExistingParts"}

local s = {
  rawUndo = nil,
  tProxy = nil,
  tHooked = {}, -- {t = table, sName = name, fn = original}
  tReceivers = {}, -- message type -> receiver registered by Install
  tKnown = {}, -- object -> last key this client saw (sent or applied)
  tSwap = {}, -- sender -> mv -> group delete held until its place arrives (Guard.HoldForSwap)
  tPlainKey = {}, -- group -> its key and named parts from before a path joint (GroupKey)
  tSeen = {}, -- every object seen this session (for summary and native undo resurrection)
  tLive = {}, -- currently-alive objects only (pruned on delete so ProcessSettled stays fast)
  tPre = {}, -- object -> key before the pending local edit (false: had no key)
  tRemoteEdits = {}, -- recent remote edits {tArea, x, y, z, sName, nSeq} for undo conflict detection
  nEditSeq = 0, -- increments on each remote edit applied
  fnOnUndoBlocked = nil, -- optional (sReason) callback when Ctrl+Z refuses to clobber a partner's edit
  tHeldUndo = {}, -- Ctrl+Z / Ctrl+Y presses waiting for the change being applied to end
  tTouched = {}, -- part IDs from commit messages since the last settle
  tTouchedIn = {}, -- part ID -> number of the commit message list it came in (one list = one change)
  tRemoteTouched = {}, -- part IDs committed by a replayed remote action (never sent back)
  -- Object -> position the remote player knows it by. A replayed blueprint can land off its target, so
  -- deletes are matched and sent by this shared position, not the local key.
  tNetKey = {},
  tPendingNetKey = nil, -- target of the remote placement being applied
  nRemoteGraceUntil = -1,
  tRemoteAreas = {}, -- {tArea = footprint (nil = anywhere), nEnd = when its job ended}
  bUndoSettle = false,
  nSettleHoldUntil = -1, -- see BuildSync.HoldSettle
  tRecentRemote = {}, -- {x, y, z, nTime}
  nClock = 0,
  nSettleLogs = 0,
  nCommitMessages = 0,
  tCommitTokens = {},
  nUndoRedoTimer = nil,
  nClip = 0,
  tJobs = {}, -- {fn = job, bSlot = needs the loaded-blueprint slot, bPreview = previews a change list}
  bRetry = false, -- set by Yielding_Commit when the undo system was taken; the job is queued again
  tFail = nil, -- {sWhy, bFinal}: the running remote job failed (see FinishRemote)
  tLastFailReasons = nil, -- commit fail reasons table from the most recent refused preview (BLD-11)
  tWorkerJob = nil,
  tGone = {}, -- what was deleted here moments ago: {x, y, z, sName, nTime}
  nRxSender = nil, -- slot of the player whose packet is being queued
  tFileOwner = {}, -- received file name -> its newest packet (the DLL re-uses the names)
  fnOnRepair = nil, -- (what, sender slot, own): a remote edit that could not be applied, or an own one that could not be sent
  tWaitLogged = {}, -- wait reason -> already logged
  tBlueprintModes = {}, -- open BlueprintPlacementMode instances
  tPremade = nil, -- game blueprint about to be committed: {id, x, y, z (cm), yaw, pitch, roll (rad)}
  nPremadeUntil = -1, -- premade absorb window (see c_nPremadeQuiet)
  nPremadeID = nil,
  tPremadeBox = nil, -- footprint (cm) of that blueprint; nothing outside it is absorbed
  nPremadeFrom = -1e9,
  tPerf = {nJobs = 0, nWait = 0, nMax = 0, nRun = 0, nQueue = 0, nSince = 0}, -- see LogPerf
  tMoved = {}, -- where own objects were placed or moved to / from moments ago: {x, z (cm), nTime}
  tOtherPremades = {}, -- {x0..z1, nUntil} each: remote premades whose window a later premade took over
  bPremadeRemote = false, -- the window belongs to a premade applied from the partner
  bSending = false,
  worker = nil,
  fnOnLocalChange = nil,
  fnSettleListener = nil, -- RegionSync: told on every settle (a local commit or undo/redo finished)
  fnLocalPending = nil, -- RegionSync: true while an own path/fence change waits to be captured and sent
  nLastMove = -1e9, -- s.nClock of the player's last move preview (Guard.nAfterMove)
  nLastStroke = -1e9, -- s.nClock of the player's last terrain stroke frame (Guard.nAfterStroke)
  bClearPending = false, -- an undo history clear deferred until the terrain stroke ends
  tPremadeListeners = {}, -- RegionSync / TerrainSync (by key): told before/after a local premade commits (BLD-12, BLD-19)
  tUndoFlushListeners = {}, -- RegionSync / TerrainSync (by key): flush pending premade/path captures before Ctrl+Z (BLD-12, BLD-19)
  tOutPartPlaces = {}, -- buffered outgoing loose-part placements during rapid brush/nature strokes (PERF-02)
  nOutPartFlushAt = nil,
  nOutPartFirstAt = nil,
  -- Own-undo per player (co-op only): every local action is journaled as reversible ops; Ctrl+Z/Ctrl+Y replay
  -- their inverse as normal synced edits, so the partner's actions are never undone.
  tUndo = {}, -- journal entries, newest last: {ops = {...}} or {sRegion = "path"|"fence"}
  tRedo = {},
  tPendingOps = {}, -- ops emitted by the settle being processed
  tGroupFile = {}, -- group -> blueprint file (relative) holding its latest known state
  nJournalMuteUntil = -1, -- region changes caused by a vanilla undo/redo are not journaled again
  bUndoHooked = false,
  sTool = "none", -- last editor/UI mode requested (tool tracker)
  nToolLogs = 0,
  tProofs = {}, -- proof kind -> count
  tProofedHabitats = {},
  tLoggedMissingDLC = {}, -- asset key -> true (one-shot DLC skip log)
  tStats = {}, -- counter name -> n (heartbeat)
}

local Count = function(_sName)
  s.tStats[_sName] = (s.tStats[_sName] or 0) + 1
end

local Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

local IsFinite = function(_n)
  return _n == _n and _n < 1e7 and _n > -1e7
end

-- Natives this module calls. Missing ones are logged at install so a retail-stripped function shows up
-- before it is needed.
local c_tNeededMethods = {
  {"scenery", "AddGroupToBlueprintSelection"},
  {"scenery_group", "TryGetBuildingGroupForPart"},
  {"scenery_group", "CalculateBuildingGroupAABB"},
  {"scenery_puppets", "PlacementIDToEntityID"},
  {"transform", "CalculateWorldTransform"},
  {"placement", "GetPartResourceName"},
  {"worldserialisation", "CreateSaveSelection"},
  {"editors", "CreateUndoOperationsHierarchy"},
  {"facilities", "GetAllHabitatsEntityIDs"},
  {"habitat", "GetHabitatIDFromEntityID"},
  {"habitatboundary", "GetBoundaryObjectsForHabitat"},
  {"money", "GetCash"},
  {"money", "ModifyCash"},
}

local ProbeMethods = function()
  local tWorldAPIs = api.world.GetWorldAPIs()
  local tMissing = {}
  for _, tEntry in ipairs(c_tNeededMethods) do
    local bOk, fn = pcall(function()
      return tWorldAPIs[tEntry[1]][tEntry[2]]
    end)
    if not bOk or fn == nil then
      table.insert(tMissing, tEntry[1] .. ":" .. tEntry[2])
    end
  end
  Bridge.Log("build sync natives missing: " .. (#tMissing > 0 and table.concat(tMissing, ", ") or "none"))
end

-- ---- objects and keys ----------------------------------------------------------------------------
local IsPart = function(_obj)
  return type(_obj) == "string"
end

local PartIDOf = function(_obj)
  return tonumber(string.sub(_obj, 2))
end

local Arr = function(_t)
  local t = _t or {}
  local mt = api ~= nil and api.json ~= nil and api.json.GetArrayMetatable ~= nil and api.json.GetArrayMetatable() or nil
  return mt ~= nil and setmetatable(t, mt) or t
end

local IsSafeFlexiTag = function(_s)
  return type(_s) == "string" and #_s > 0 and #_s <= 64 and string.match(_s, "^[%w_%-%.: ]+$") ~= nil
end

Guard.EngineGroupKey = function(_nGroupID)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local bOk, vMin, vMax = pcall(function()
    return tWorldAPIs.scenery_group:CalculateBuildingGroupAABB(_nGroupID)
  end)
  if not bOk or vMin == nil or vMax == nil then
    return nil
  end
  -- Some parts (e.g. spawner helpers) report an infinite or NaN box; they have no usable key.
  for _, n in ipairs({vMin:GetX(), vMin:GetY(), vMin:GetZ(), vMax:GetX(), vMax:GetY(), vMax:GetZ()}) do
    if not IsFinite(n) then
      return nil
    end
  end
  local tKey = {
    x = Cm((vMin:GetX() + vMax:GetX()) / 2),
    y = Cm((vMin:GetY() + vMax:GetY()) / 2),
    z = Cm((vMin:GetZ() + vMax:GetZ()) / 2),
    ex = Cm(vMax:GetX() - vMin:GetX()),
    ey = Cm(vMax:GetY() - vMin:GetY()),
    ez = Cm(vMax:GetZ() - vMin:GetZ()),
  }
  -- Optional member count + first member orientation: lets pure-translation moves travel as tiny k = "gmove"
  -- packets instead of deleting and re-uploading the whole blueprint.
  pcall(function()
    local sg = tWorldAPIs.scenery_group
    if sg ~= nil and sg.GetGroupMembers ~= nil then
      local tMembers = sg:GetGroupMembers(_nGroupID)
      if type(tMembers) == "table" and #tMembers > 0 then
        tKey.nMembers = #tMembers
        local nEnt = tWorldAPIs.scenery_puppets:PlacementIDToEntityID(tMembers[1])
        local tr = nEnt ~= nil and tWorldAPIs.transform:CalculateWorldTransform(nEnt) or nil
        local vYpr = tr ~= nil and tr:GetOr():ToYawPitchRoll() or nil
        if vYpr ~= nil then
          tKey.gyaw = math.floor(vYpr:GetX() * 1000 + 0.5)
          tKey.gpitch = math.floor(vYpr:GetY() * 1000 + 0.5)
          tKey.groll = math.floor(vYpr:GetZ() * 1000 + 0.5)
        end
        local sc = tWorldAPIs.scenery
        if sc ~= nil and sc.GetPartScaleData ~= nil then
          local nCount = #tMembers
          local nStep = nCount > 64 and math.floor(nCount / 64) or 1
          local nSum = 0
          for i = 1, nCount, nStep do
            local bScOk, tSc = pcall(sc.GetPartScaleData, sc, tMembers[i])
            if bScOk and type(tSc) == "table" and type(tSc.nScale) == "number" and IsFinite(tSc.nScale) then
              local nScM = math.floor(tSc.nScale * 1000 + 0.5)
              if i == 1 then
                tKey.gsc = nScM
              end
              nSum = nSum + nScM
            end
          end
          if nSum > 0 then
            tKey.gscSum = nSum
          end
        end
      end
    end
  end)
  tKey.sSig = string.format("%d,%d,%d,%d,%d,%d|%s|%s,%s,%s|%s,%s", tKey.x, tKey.y, tKey.z, tKey.ex, tKey.ey, tKey.ez,
    tostring(tKey.nMembers), tostring(tKey.gyaw), tostring(tKey.gpitch), tostring(tKey.groll),
    tostring(tKey.gsc), tostring(tKey.gscSum))
  return tKey
end

-- A group's parts without the nameless joint part a touching path adds: how many, one that stands for the group's place
-- (cm and mrad, "of" = its ID), and how many such joints.
Guard.NamedParts = function(_nGroupID)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local n, nFirst, nJoints = 0, nil, 0
  for _, nPartID in ipairs(tWorldAPIs.scenery_group:GetGroupMembers(_nGroupID)) do
    if tWorldAPIs.placement:GetPartResourceName(nPartID) == "" then
      nJoints = nJoints + 1
    else
      n = n + 1
      nFirst = (nFirst == nil or nPartID < nFirst) and nPartID or nFirst
    end
  end
  local tr = tWorldAPIs.transform:CalculateWorldTransform(tWorldAPIs.scenery_puppets:PlacementIDToEntityID(nFirst))
  local vPos, vYpr = tr:GetPos(), tr:GetOr():ToYawPitchRoll()
  return {n = n, of = nFirst, x = Cm(vPos:GetX()), y = Cm(vPos:GetY()), z = Cm(vPos:GetZ()),
    a = math.floor(vYpr:GetX() * 1000 + 0.5), b = math.floor(vYpr:GetY() * 1000 + 0.5),
    c = math.floor(vYpr:GetZ() * 1000 + 0.5)}, nJoints
end

-- VEH-13: a path that touches a group adds a nameless joint part, which stretches the engine's box (4 m for an outpost).
-- No blueprint carries that part, so the friend's copy was placed by the wrong centre. The key from before the joint is
-- kept and follows the group while its own parts stay as they were.
-- shortcut: a group first seen with a joint, or turned or edited with one, uses the engine's box; measure the parts if
-- those are reported off too (spatial:GetShapeAABB is up to 2.8 m different, probe group_box_probe.lua).
local GroupKey = function(_nGroupID)
  local tKey = Guard.EngineGroupKey(_nGroupID)
  if tKey == nil then
    return nil
  end
  local bOk, tNow, nJoints = pcall(Guard.NamedParts, _nGroupID)
  if not bOk then
    return tKey
  end
  if nJoints == 0 then
    s.tPlainKey[_nGroupID] = {tKey = tKey, tParts = tNow}
    return tKey
  end
  local tOld = s.tPlainKey[_nGroupID]
  local tP = tOld ~= nil and tOld.tParts or nil
  if tP == nil or tP.n ~= tNow.n or tP.of ~= tNow.of or tP.a ~= tNow.a or tP.b ~= tNow.b or tP.c ~= tNow.c then
    return tKey
  end
  -- The same joints but another size or scale: the group itself was edited.
  local sSize = string.format("%d,%d,%d,%s", tKey.ex, tKey.ey, tKey.ez, tostring(tKey.gscSum))
  if tOld.nJoints ~= nJoints then
    tOld.nJoints, tOld.sSize = nJoints, sSize
  elseif tOld.sSize ~= sSize then
    return tKey
  end
  local t = {}
  for k, v in pairs(tOld.tKey) do
    t[k] = v
  end
  t.x, t.y, t.z = t.x + tNow.x - tP.x, t.y + tNow.y - tP.y, t.z + tNow.z - tP.z
  t.sSig = string.format("%d,%d,%d,", t.x, t.y, t.z) .. string.match(t.sSig, "^[^,]*,[^,]*,[^,]*,(.*)$")
  return t
end

-- Reads flexicolour channels for a single placement part as a deterministic flat array {tag, r, g, b, ...}
-- (0..1000 milliscale), matching components.ui.modularscenery.modularsceneryinfo_flexicolor.lua:40.
local ReadPartFlexiColours = function(_tWorldAPIs, _nPartID)
  local tOut = nil
  pcall(function()
    local sc, fc = _tWorldAPIs.scenery, _tWorldAPIs.scenery_flexicolour
    if sc == nil or sc.CreateBuildingPartSet == nil or fc == nil or fc.GetFlexiColourForPartSet == nil then
      return
    end
    local partSet = sc:CreateBuildingPartSet()
    if partSet == nil then
      return
    end
    partSet:Add(_nPartID)
    local tData = fc:GetFlexiColourForPartSet(partSet)
    if type(tData) ~= "table" then
      return
    end
    local tTags = {}
    for sTag in pairs(tData) do
      if IsSafeFlexiTag(sTag) then
        table.insert(tTags, sTag)
      end
    end
    if #tTags == 0 then
      return
    end
    table.sort(tTags)
    local tFlat = Arr()
    local nAdded = 0
    for _, sTag in ipairs(tTags) do
      if nAdded >= c_nMaxFlexiChannels then
        break
      end
      local tUses = tData[sTag]
      local tFirst = type(tUses) == "table" and (tUses[1] or select(2, next(tUses))) or nil
      local vCol = type(tFirst) == "table" and tFirst.vColour or nil
      if vCol ~= nil then
        local r, g, b = vCol:GetX(), vCol:GetY(), vCol:GetZ()
        if IsFinite(r) and IsFinite(g) and IsFinite(b) then
          table.insert(tFlat, sTag)
          table.insert(tFlat, math.max(0, math.min(1000, math.floor(r * 1000 + 0.5))))
          table.insert(tFlat, math.max(0, math.min(1000, math.floor(g * 1000 + 0.5))))
          table.insert(tFlat, math.max(0, math.min(1000, math.floor(b * 1000 + 0.5))))
          nAdded = nAdded + 1
        end
      end
    end
    if nAdded > 0 then
      tOut = tFlat
    end
  end)
  return tOut
end

local FlexiSig = function(_fc)
  if type(_fc) ~= "table" or #_fc == 0 then
    return ""
  end
  local t = {}
  for i = 1, #_fc do
    t[i] = tostring(_fc[i])
  end
  return table.concat(t, ",")
end

-- A loose part: resource name, world position and orientation of its entity (orientation as yaw/pitch/
-- roll in milliradians, read the way cameramodemanager.lua:735 does). nil once the part is gone.
local PartKey = function(_nPartID)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local bOk, sName, transform = pcall(function()
    local sResource = tWorldAPIs.placement:GetPartResourceName(_nPartID)
    if sResource == nil then
      return nil
    end
    local nEntity = tWorldAPIs.scenery_puppets:PlacementIDToEntityID(_nPartID)
    if nEntity == nil then
      return nil
    end
    return sResource, tWorldAPIs.transform:CalculateWorldTransform(nEntity)
  end)
  if not bOk or sName == nil or transform == nil then
    return nil
  end
  local vPos = transform:GetPos()
  local x, y, z = vPos:GetX(), vPos:GetY(), vPos:GetZ()
  if not (IsFinite(x) and IsFinite(y) and IsFinite(z)) then
    return nil
  end
  local bYpr, vYpr = pcall(function()
    return transform:GetOr():ToYawPitchRoll()
  end)
  local nYaw, nPitch, nRoll = 0, 0, 0
  if bYpr and vYpr ~= nil then
    nYaw, nPitch, nRoll = math.floor(vYpr:GetX() * 1000 + 0.5), math.floor(vYpr:GetY() * 1000 + 0.5),
      math.floor(vYpr:GetZ() * 1000 + 0.5)
  end
  -- Scale in thousandths (scenery:GetPartScaleData, editors.audio.audioplacementutils.lua:68). It is part of the
  -- key, so re-scaling a placed part re-sends it like a move (BLD-01).
  local bScale, tScale = pcall(function()
    return tWorldAPIs.scenery:GetPartScaleData(_nPartID)
  end)
  local nScale = 1000
  if bScale and type(tScale) == "table" and type(tScale.nScale) == "number" and IsFinite(tScale.nScale) then
    nScale = math.floor(tScale.nScale * 1000 + 0.5)
  end
  local tKey = {x = Cm(x), y = Cm(y), z = Cm(z), ex = 0, ey = 0, ez = 0, sName = tostring(sName),
    yaw = nYaw, pitch = nPitch, roll = nRoll, sc = nScale}
  -- Customisation the info popup edits (BLD-06), also part of the key so an edit re-sends the part: the custom
  -- texture of screens/boards (CustomMediaHelper.GetSelectedTexture), the text/font of signs
  -- (ModularSceneryInfo_SignText), and flexicolours (scenery_flexicolour:GetFlexiColourForPartSet).
  pcall(function()
    local cust = tWorldAPIs.scenery_customisables
    if cust:CustomTextureActive(_nPartID) then
      local nSource, sTexture = cust:GetCustomTexture(_nPartID)
      if type(nSource) == "number" and type(sTexture) == "string" and sTexture ~= "" then
        tKey.ts, tKey.tn = nSource, sTexture
      end
    end
  end)
  pcall(function()
    if tWorldAPIs.scenery:IsSignPart(_nPartID) then
      local sText, sFont = tWorldAPIs.scenery_signage:GetTextOnSign(_nPartID), tWorldAPIs.scenery_signage:GetFontOnSign(_nPartID)
      tKey.st = type(sText) == "string" and sText or nil
      tKey.sf = type(sFont) == "string" and sFont or nil
    end
  end)
  tKey.fc = ReadPartFlexiColours(tWorldAPIs, _nPartID)
  pcall(function()
    if tWorldAPIs.placement ~= nil and tWorldAPIs.placement.GetRequiredDLC ~= nil then
      local nDlc = tWorldAPIs.placement:GetRequiredDLC(_nPartID)
      if type(nDlc) == "number" and nDlc ~= 0 then
        tKey.dlc = nDlc
      end
    end
  end)
  tKey.sSig = string.format("%s,%d,%d,%d,%d,%d,%d,%d|%s|%s|%s|%s|%s", tKey.sName, tKey.x, tKey.y, tKey.z, nYaw, nPitch, nRoll,
    nScale, tostring(tKey.ts), tostring(tKey.tn), tostring(tKey.st), tostring(tKey.sf), FlexiSig(tKey.fc))
  return tKey
end

local KeyOf = function(_obj)
  if IsPart(_obj) then
    return PartKey(PartIDOf(_obj))
  end
  return GroupKey(_obj)
end

local Label = function(_obj, _tKey)
  if IsPart(_obj) then
    return "part " .. tostring(PartIDOf(_obj)) .. " (" .. tostring(_tKey and _tKey.sName) .. ")"
  end
  return "group " .. tostring(_obj)
end

local SameKey = function(_tA, _tB)
  if _tA == nil or _tB == nil then
    return _tA == _tB
  end
  return _tA.sSig == _tB.sSig
end

-- Distance in cm between a key and a packet position.
local DistCm = function(_tKey, _x, _y, _z)
  local dx, dy, dz = _tKey.x - _x, _tKey.y - _y, _tKey.z - _z
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- The building group a part belongs to; a group's own ID resolves to itself.
local GroupOf = function(_nPartID)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local bOk, nGroupID = pcall(function()
    return tWorldAPIs.scenery_group:TryGetBuildingGroupForPart(_nPartID)
  end)
  if bOk and nGroupID ~= nil then
    return nGroupID
  end
  if GroupKey(_nPartID) ~= nil then
    return _nPartID
  end
  return nil
end

-- The synced object a committed part belongs to: its building group, else the part itself if it still
-- exists (a deleted group's members report no resource name and resolve to nothing).
local ObjOfPart = function(_nPartID)
  local nGroupID = GroupOf(_nPartID)
  if nGroupID ~= nil then
    return nGroupID
  end
  if PartKey(_nPartID) ~= nil then
    return "p" .. _nPartID
  end
  return nil
end

-- ---- pre-image capture (undo hierarchy hooks) ----------------------------------------------------
local NotePrePart = function(_nPartID)
  local obj = ObjOfPart(_nPartID)
  if obj ~= nil and s.tPre[obj] == nil then
    local tKey = KeyOf(obj)
    s.tPre[obj] = tKey or false
    -- Lazy pre-edit/pre-delete snapshot: captures pre-existing save buildings and received partner buildings
    -- before destruction so Ctrl+Z can restore them, without wasting disk I/O on every received building.
    if tKey ~= nil and not IsPart(obj) and s.tGroupFile[obj] == nil and s.bSending and BuildSync.SnapshotGroup ~= nil then
      pcall(BuildSync.SnapshotGroup, obj)
    end
  end
end

-- Vanilla passes a part ID, a table of part IDs, or a BuildingPartSet (table or userdata, Demolish / Multi-Select).
-- Read every part ID via GetPartIDCollection() so batch demolishes capture all parts, not just 1 of N.
local NotePre = function(_arg)
  if Bridge.IsApplying() or s.rawUndo == nil or _arg == nil then
    return
  end
  if type(_arg) == "number" then
    NotePrePart(_arg)
    return
  end
  local bGotCollection = false
  local bOkCol, tCol = pcall(function()
    return _arg.GetPartIDCollection and _arg:GetPartIDCollection()
  end)
  if bOkCol and type(tCol) == "table" then
    for _, v in pairs(tCol) do
      if type(v) == "number" then
        NotePrePart(v)
        bGotCollection = true
      end
    end
  end
  if not bGotCollection then
    local bOkP, tP = pcall(function()
      return _arg.GetPartIDCollectionWithPuppetIndices and _arg:GetPartIDCollectionWithPuppetIndices()
    end)
    if bOkP and type(tP) == "table" then
      for _, v in pairs(tP) do
        if type(v) == "table" and type(v.nID) == "number" then
          NotePrePart(v.nID)
          bGotCollection = true
        end
      end
    end
  end
  if not bGotCollection and type(_arg) == "table" then
    for _, v in pairs(_arg) do
      if type(v) == "number" then
        NotePrePart(v)
        bGotCollection = true
      elseif type(v) == "table" and type(v.nID) == "number" then
        NotePrePart(v.nID)
        bGotCollection = true
      end
    end
  end
  if not bGotCollection then
    local bOk, nPartID = pcall(function()
      return _arg:GetOnePartID()
    end)
    if bOk and type(nPartID) == "number" then
      NotePrePart(nPartID)
    end
  end
end

local HookHierarchy = function()
  local tWorldAPIs = api.world.GetWorldAPIs()
  local bOk, hierarchy = pcall(function()
    return tWorldAPIs.editors:CreateUndoOperationsHierarchy()
  end)
  local mt = bOk and getmetatable(hierarchy) or nil
  if type(mt) ~= "table" then
    Bridge.Log("build sync: undo hierarchy metatable unavailable (" .. tostring(hierarchy) .. ")")
    return
  end
  local tWhere = {mt}
  if type(rawget(mt, "__index")) == "table" and rawget(mt, "__index") ~= mt then
    table.insert(tWhere, rawget(mt, "__index"))
  end
  local tResult = {}
  for _, sName in ipairs(c_tPreImageMethods) do
    local sState = "missing"
    for _, t in ipairs(tWhere) do
      local fn = rawget(t, sName)
      if type(fn) == "function" then
        local bSet = pcall(rawset, t, sName, function(_self, _arg, ...)
          pcall(NotePre, _arg)
          return fn(_self, _arg, ...)
        end)
        if bSet then
          table.insert(s.tHooked, {t = t, sName = sName, fn = fn})
          sState = "hooked"
        else
          sState = "readonly"
        end
        break
      end
    end
    table.insert(tResult, sName .. "=" .. sState)
  end
  Bridge.Log("build sync hierarchy hooks: " .. table.concat(tResult, " "))
end

local UnhookHierarchy = function()
  for _, tHook in ipairs(s.tHooked) do
    pcall(rawset, tHook.t, tHook.sName, tHook.fn)
  end
  s.tHooked = {}
end

-- ---- tool tracker --------------------------------------------------------------------------------
-- Every editor/UI mode change goes through BaseEditMode.SetNewMode or BaseUIMode.SetNewMode, which vanilla
-- looks up on each call ((BaseEditMode.SetNewMode)(...)), so wrapping the module field sees all of them.
-- Re-checked every frame because the game re-runs module files (LUA_API_MAP.md §10a).
local c_tModeModules = {"Editors.Shared.BaseEditMode", "Editors.Shared.BaseUIMode"}

local HookToolTracker = function()
  for _, sModule in ipairs(c_tModeModules) do
    local bOk, Mode = pcall(require, sModule)
    if bOk and type(Mode) == "table" and rawget(Mode, "__PZ2CoopToolHook") == nil then
      local fnSetNewMode = rawget(Mode, "SetNewMode")
      if type(fnSetNewMode) == "function" then
        rawset(Mode, "__PZ2CoopToolHook", true)
        rawset(Mode, "SetNewMode", function(_sMode, ...)
          local sTool = tostring(_sMode)
          if sTool ~= s.sTool then
            s.sTool = sTool
            if s.nToolLogs < c_nToolLogLimit then
              s.nToolLogs = s.nToolLogs + 1
              Bridge.Log("tool: " .. sTool)
            end
          end
          return fnSetNewMode(_sMode, ...)
        end)
        Bridge.Log("build sync: tool tracker installed on " .. sModule)
      end
    end
  end
end

-- ---- undo plumbing -------------------------------------------------------------------------------
-- The engine runs ONE change-list preview at a time: vanilla editors assert "Mode entered while undo is
-- previewing another change" and wait on api.undo.IsBusy (editors.scenery.submodebase.lua:94-98). A remote
-- commit started while the player held a scenery ghost (a live preview) crashed the game (diag.log
-- 2026-11-12 09:02), and a remote commit started while the active editor has a pending RequestUndoOperation
-- (HasRequestedChange() == true, before PreviewChangeList is reached) also crashes the engine (2026-12-03
-- build_queue bq_own). So remote jobs only start, and only preview, while both undo and the editor are free.
local GetEditMode -- defined below (part edits through the active editor)
local IsBlueprintToolOpen -- defined below (blueprint tool hook)
local IsBrushTool = function(_sTool)
  local sLow = string.lower(tostring(_sTool or ""))
  return string.find(sLow, "brush", 1, true) ~= nil or string.find(sLow, "scatter", 1, true) ~= nil
end

Guard.HasActiveCommitToken = function()
  if s.rawUndo == nil or #s.tCommitTokens == 0 then
    return false
  end
  for i = 1, #s.tCommitTokens do
    local bOk, bDone = pcall(s.rawUndo.IsOperationComplete, s.tCommitTokens[i])
    if not bOk or not bDone then
      return true
    end
  end
  return false
end

local IsEditorChangeActive = function()
  local mode = GetEditMode ~= nil and GetEditMode() or nil
  if mode ~= nil and type(mode.HasRequestedChange) == "function" then
    local bReqOk, bReq = pcall(mode.HasRequestedChange, mode)
    if bReqOk and bReq == true then
      return true
    end
  end
  return false
end

local IsUndoFree = function()
  local undo = s.rawUndo
  local bOk, bPreviewing = pcall(undo.IsPreviewingChangeList)
  local bOk2, bBusy = pcall(undo.IsBusy)
  if (bOk and bPreviewing) or (bOk2 and bBusy) then
    return false
  end
  if s.fnExternalBusy ~= nil then
    local bExtOk, bExtBusy = pcall(s.fnExternalBusy)
    if bExtOk and bExtBusy == true then
      return false
    end
  end
  return true
end

Guard.IsLocalBrushActive = function()
  return IsBrushTool(s.sTool) and not IsUndoFree()
end

-- True while the local player holds an active move/edit preview (MultiFeatureMoveMode, SceneryEdit Move,
-- or any mode with recorded local pre-images). Calling RequestUndoOperation while moving cancels vanilla's
-- move preview and rubberbands the moved objects back to their old spot (BLD-05).
local IsLocalMoveActive = function()
  if IsUndoFree() then
    return false
  end
  if next(s.tPre) ~= nil then
    return true
  end
  local mode = GetEditMode ~= nil and GetEditMode() or nil
  if mode ~= nil then
    if mode.sSubMode == "Move" then
      return true
    end
    local bCtxOk, bIsMoveCtx = pcall(function()
      return mode.editorContext ~= nil and type(mode.editorContext.IsCreate) == "function" and
        mode.editorContext:IsCreate() == false
    end)
    if bCtxOk and bIsMoveCtx == true then
      return true
    end
  end
  local sLow = string.lower(s.sTool or "")
  return string.find(sLow, "move", 1, true) ~= nil
end

-- True while the player's terrain stroke runs (TerrainSync's busy check: mouse held or its preview/commit in flight).
Guard.IsStrokeActive = function()
  if s.fnExternalBusy == nil then
    return false
  end
  local bOk, bBusy = pcall(s.fnExternalBusy)
  return bOk and bBusy == true
end

-- Runs every frame: when the player last moved objects / painted terrain (cooldowns in NextRunnableJob), and the undo
-- history clear deferred by Guard.ClearUndoHistory once the stroke is over.
Guard.StampActivity = function()
  if IsLocalMoveActive() then
    s.nLastMove = s.nClock
  end
  if Guard.IsStrokeActive() then
    s.nLastStroke = s.nClock
  elseif s.bClearPending and IsUndoFree() then
    s.bClearPending = false
    s.rawUndo.ClearHistory({})
    Bridge.Log("build sync: deferred undo history clear ran (terrain stroke ended)")
  end
end

-- Remote applies clear the local undo history; mid terrain stroke that crashed the Host (remote undo during Terrain
-- paint), so the clear waits for the stroke to end.
Guard.ClearUndoHistory = function()
  if Guard.IsStrokeActive() then
    if not s.bClearPending then
      Bridge.Log("build sync: undo history clear deferred (terrain stroke active)")
    end
    s.bClearPending = true
    return
  end
  s.rawUndo.ClearHistory({})
end

-- An own commit not yet settled or sent: its commit messages / undo-redo timer, a queued own blueprint save (bSave),
-- or RegionSync's pending path/fence capture. A remote job started then raced the settle (Client AV +0x1B1A5C3).
Guard.IsLocalSettlePending = function()
  if #s.tTouched > 0 or #s.tCommitTokens > 0 or s.nUndoRedoTimer ~= nil then
    return true
  end
  for _, tJob in ipairs(s.tJobs) do
    if tJob.bSave then
      return true
    end
  end
  if s.fnLocalPending ~= nil then
    local bOk, bPending = pcall(s.fnLocalPending)
    return bOk and bPending == true
  end
  return false
end

-- Deadlock fallback: a gate that holds the same job longer than Guard.nGateMaxWait lets it through (logged once).
-- shortcut: a stuck busy flag lets the job run into the state it guards against; upgrade if the timeout ever logs live.
Guard.GateWait = function(_tJob, _sKey, _bBlocked, _sWhat)
  if not _bBlocked then
    _tJob[_sKey] = nil
    return false
  end
  _tJob[_sKey] = _tJob[_sKey] or s.nClock
  if s.nClock - _tJob[_sKey] < Guard.nGateMaxWait then
    return true
  end
  if not _tJob[_sKey .. "Logged"] then
    _tJob[_sKey .. "Logged"] = true
    Bridge.Log("build sync: wait timed out after " .. Guard.nGateMaxWait .. " s (" .. _sWhat .. "), remote action proceeds")
  end
  return false
end

-- True while the local player has an active build placement, preview, move, blueprint tool, or in-flight commit
-- (TER-02, BLD-14). Remote terrain commits pause until local building pauses cleanly so preview slots never collide.
Guard.IsLocalBuildBusy = function()
  if not IsUndoFree() or IsEditorChangeActive() or IsLocalMoveActive() or
      (IsBlueprintToolOpen ~= nil and IsBlueprintToolOpen()) or Guard.HasActiveCommitToken() then
    return true
  end
  if s.nClock - (s.nLastLocalCommit or -1e9) < c_nAfterLocalCommit then
    return true
  end
  local mode = GetEditMode ~= nil and GetEditMode() or nil
  if mode ~= nil then
    local sSub = mode.sSubMode
    if sSub == "Placement" or sSub == "OnTerrainPlacement" or sSub == "PathSnapPlacement" or
        sSub == "BrushPlacement" or sSub == "Move" then
      return true
    end
    if mode.previewToken ~= nil or mode.cMoveObject ~= nil or mode.moveObject ~= nil then
      return true
    end
  end
  return false
end

-- Waits on undo-system tokens with the raw API so replays never look like local commits. Remote jobs only.
-- _fnAdjust runs once the preview exists (vanilla adjusts transforms at that point too) and may move the
-- previewed objects; the commit check then re-polls until the preview has caught up.
local Yielding_Commit = function(_hierarchy, _fnAdjust)
  local undo = s.rawUndo
  if not IsUndoFree() or IsEditorChangeActive() or Guard.HasActiveCommitToken() then
    -- The player started a preview or editor RequestUndoOperation while this job was preparing: retry later.
    s.bRetry = true
    return nil
  end
  local busyToken, previewToken = undo.PreviewChangeList(_hierarchy:GetFullUndoChangeList())
  while not undo.IsOperationComplete(busyToken) do
    coroutine.yield()
  end
  if _fnAdjust ~= nil then
    local bOk, sError = pcall(_fnAdjust)
    if not bOk then
      Bridge.Log("build sync: adjust before commit failed: " .. tostring(sError))
    end
  end
  -- The commit check goes through api.undo, as the editors' does: the engine table is read-only ("Scripts may NOT
  -- modify the API"), so rule overrides such as unlimited Research Outposts (vehicles.lua) live on our proxy. Asked
  -- of the engine table, a friend's outpost was refused for bMultipleOutposts: previewed, cancelled, retried 3 times
  -- (flicker), then a repair/resync request (2-PC playtest 2026-12-05).
  local check = api.undo
  s.tLastFailReasons = nil
  local bCanCommit = check.CanCommitPreview(previewToken)
  while bCanCommit == nil do
    coroutine.yield()
    bCanCommit = check.CanCommitPreview(previewToken)
  end
  local waitToken
  if bCanCommit then
    waitToken = undo.CommitPreview(previewToken)
  else
    local bReasons, tReasons = pcall(check.GetCommitFailReasons, previewToken)
    local tNames = {}
    if bReasons and type(tReasons) == "table" then
      s.tLastFailReasons = tReasons
      for k, v in pairs(tReasons) do
        if v then
          table.insert(tNames, tostring(k))
        end
      end
    end
    Bridge.Log("build sync: commit refused, reasons: " .. (#tNames > 0 and table.concat(tNames, ",") or "unknown"))
    waitToken = undo.CancelPreview(previewToken)
  end
  while not undo.IsOperationComplete(waitToken) do
    coroutine.yield()
  end
  if bCanCommit and _hierarchy.CreateAdditionalPostOpChangelists ~= nil then
    local bExtraOk, tExtraOps = pcall(_hierarchy.CreateAdditionalPostOpChangelists, _hierarchy)
    if bExtraOk and type(tExtraOps) == "table" then
      for _, cOperation in pairs(tExtraOps) do
        local exBusy, exPreview = undo.PreviewChangeList(cOperation)
        while not undo.IsOperationComplete(exBusy) do
          coroutine.yield()
        end
        local bExCan = check.CanCommitPreview(exPreview)
        while bExCan == nil do
          coroutine.yield()
          bExCan = check.CanCommitPreview(exPreview)
        end
        local exWait = bExCan and undo.CommitPreview(exPreview) or undo.CancelPreview(exPreview)
        while not undo.IsOperationComplete(exWait) do
          coroutine.yield()
        end
      end
    end
  end
  undo.Checkpoint({sMode = "PZ2Coop"})
  -- The engine has no undo-free commit, so a replayed remote action would land in this player's undo
  -- history and Ctrl+Z could undo the friend's work (diag.log 2026-11-12 08:18). Chosen behaviour: a remote
  -- action clears the local undo history, as the game itself does at checkpoints (worlds.darwinworld.lua).
  Guard.ClearUndoHistory()
  Bridge.Log("build sync: undo history cleared (remote action applied)")
  return bCanCommit
end

-- A wait inside a remote job during which nothing of it changes the zoo: the apply guard is off, so what the player
-- builds meanwhile is sent. Only in the worker: the editor may drop its own coroutine and never close it again.
local YieldOpen = function()
  local bOpen = Bridge.IsApplying() and s.worker ~= nil and coroutine.running() == s.worker
  if bOpen then
    Bridge.EndApply()
  end
  coroutine.yield()
  if bOpen then
    Bridge.BeginApply()
  end
end

local ParkLoadSaveManager = function()
  return api.game.GetEnvironment():RequireInterface("Interfaces.IParkLoadSaveManager")
end

-- _sWhat "place" / "delete" / "other" (a region, a habitat gate). _sName: a loose part's resource name.
local NoteRemote = function(_x, _y, _z, _sWhat, _sName)
  table.insert(s.tRecentRemote, {x = _x, y = _y, z = _z, nTime = s.nClock, sWhat = _sWhat, sName = _sName})
end

-- Only the same action on the same kind of object: deleting or moving what a partner placed a moment ago is an own edit.
local IsRemoteEcho = function(_sWhat, _tKey)
  for _, tRemote in ipairs(s.tRecentRemote) do
    if tRemote.sWhat == _sWhat and (tRemote.sName == nil or _tKey.sName == nil or tRemote.sName == _tKey.sName) and
        DistCm(_tKey, tRemote.x, tRemote.y, tRemote.z) <= c_nSearchRadiusMm / 10 then
      return tRemote
    end
  end
  return nil
end

-- An own edit there ends the echo window of the opposite action (placing it again is not an echo any more).
local ForgetRemote = function(_sWhat, _tKey)
  local tRemote = IsRemoteEcho(_sWhat, _tKey)
  while tRemote ~= nil do
    tRemote.sWhat = "other"
    tRemote = IsRemoteEcho(_sWhat, _tKey)
  end
end

-- ---- outgoing ------------------------------------------------------------------------------------
local IsFilePinned = function(_sFile)
  if _sFile == nil then
    return false
  end
  for _, tStack in ipairs({s.tUndo, s.tRedo}) do
    for _, tEntry in ipairs(tStack) do
      if tEntry.tBefore ~= nil and tEntry.tBefore.sFile == _sFile then
        return true
      end
      if tEntry.tAfter ~= nil and tEntry.tAfter.sFile == _sFile then
        return true
      end
      if type(tEntry.tPinnedFiles) == "table" then
        for _, sPin in pairs(tEntry.tPinnedFiles) do -- may start with a hole: no "before" file
          if sPin == _sFile then
            return true
          end
        end
      end
      if type(tEntry.ops) == "table" then
        for _, op in ipairs(tEntry.ops) do
          if op.sFile == _sFile then
            return true
          end
        end
      end
    end
  end
  for _, op in ipairs(s.tPendingOps) do
    if op.sFile == _sFile then
      return true
    end
  end
  for _, sKnownFile in pairs(s.tGroupFile) do
    if sKnownFile == _sFile then
      return true
    end
  end
  return false
end

local NextClipFile = function(_sPrefix)
  local sPrefix = _sPrefix or "clip_"
  for _ = 1, c_nClipSlots do
    s.nClip = s.nClip % c_nClipSlots + 1
    local sCand = sPrefix .. s.nClip .. ".bin"
    if not IsFilePinned(sCand) then
      return sCand
    end
  end
  s.nClip = s.nClip % c_nClipSlots + 1
  return sPrefix .. s.nClip .. ".bin"
end

-- Single source of truth for loose-part placement payloads (live sync, batches, and own-undo).
local PackPartPacket = function(_tKey, _nMv)
  return {
    x = _tKey.x, y = _tKey.y, z = _tKey.z, k = "p", n = _tKey.sName,
    yaw = _tKey.yaw, pitch = _tKey.pitch, roll = _tKey.roll,
    sc = _tKey.sc ~= nil and _tKey.sc ~= 1000 and _tKey.sc or nil,
    mv = _nMv, dlc = _tKey.dlc,
    ts = _tKey.ts, tn = _tKey.tn, st = _tKey.st, sf = _tKey.sf, fc = _tKey.fc,
  }
end

local SendPlacePart = function(_obj, _tKey, _nMv)
  Count("sent part")
  Bridge.SendPacket(c_nPlaceObject, nil, PackPartPacket(_tKey, _nMv))
end

local PackDeletePartItem = function(_obj, _tKey, _nMv)
  local tNet = s.tNetKey[_obj]
  local tPos = tNet or _tKey
  return {h = PartIDOf(_obj) or 0, x = tPos.x, y = tPos.y, z = tPos.z,
    r = c_nSearchRadiusMm, mv = _nMv, p = tNet and 1 or nil, k = "p", n = _tKey.sName}
end

local EstimatePartBytes = function(_tItem)
  local nBytes = 140 + (type(_tItem.n) == "string" and #_tItem.n or 0)
  if type(_tItem.fc) == "table" then
    nBytes = nBytes + #_tItem.fc * 16
  end
  if type(_tItem.tn) == "string" then
    nBytes = nBytes + #_tItem.tn + 24
  end
  return nBytes
end

local SendPartBatch = function(_nPacketType, _tItems)
  local nTotal = #_tItems
  if nTotal == 0 then
    return
  end
  local nStart = 1
  local nChunks = 0
  while nStart <= nTotal do
    local tChunk = Arr()
    local x0, x1, y0, y1, z0, z1
    local nBytes = 96
    local i = nStart
    while i <= nTotal and #tChunk < c_nPartBatchMax do
      local tItem = _tItems[i]
      local nItemBytes = EstimatePartBytes(tItem)
      if #tChunk > 0 and nBytes + nItemBytes > c_nPartWireBytesMax then
        break
      end
      table.insert(tChunk, tItem)
      nBytes = nBytes + nItemBytes
      x0, x1 = math.min(x0 or tItem.x, tItem.x), math.max(x1 or tItem.x, tItem.x)
      y0, y1 = math.min(y0 or tItem.y, tItem.y), math.max(y1 or tItem.y, tItem.y)
      z0, z1 = math.min(z0 or tItem.z, tItem.z), math.max(z1 or tItem.z, tItem.z)
      i = i + 1
    end
    nStart = i
    nChunks = nChunks + 1
    Count(_nPacketType == c_nPlaceObject and "sent part batch" or "sent part delete batch")
    Bridge.SendPacket(_nPacketType, nil, {
      k = "pb", parts = tChunk,
      x = math.floor((x0 + x1) / 2 + 0.5), y = math.floor((y0 + y1) / 2 + 0.5), z = math.floor((z0 + z1) / 2 + 0.5),
      ex = math.max(50, x1 - x0), ez = math.max(50, z1 - z0), r = c_nSearchRadiusMm,
    })
  end
  Bridge.Log("build sync: local " .. (_nPacketType == c_nPlaceObject and "place" or "delete") .. " part batch (" ..
    nTotal .. " parts in " .. nChunks .. " pkt) [tool " .. s.sTool .. "]")
end

local FlushOutPartPlaces = function()
  local tPending = s.tOutPartPlaces
  if #tPending == 0 then
    s.nOutPartFlushAt = nil
    s.nOutPartFirstAt = nil
    return
  end
  s.tOutPartPlaces = {}
  s.nOutPartFlushAt = nil
  s.nOutPartFirstAt = nil
  if #tPending >= c_nPartBatchMin then
    local tItems = {}
    for _, tRec in ipairs(tPending) do
      table.insert(tItems, tRec.tItem)
    end
    SendPartBatch(c_nPlaceObject, tItems)
  else
    local bOkPS, PhysicsSync = pcall(require, "PZ2Coop.PhysicsSync")
    if bOkPS and PhysicsSync ~= nil and PhysicsSync.NoteLocalBuild ~= nil then PhysicsSync.NoteLocalBuild() end
    for _, tRec in ipairs(tPending) do
      Bridge.Log("build sync: local place " .. Label(tRec.obj, tRec.tKey) .. " at " .. tRec.tKey.sSig ..
        " [tool " .. s.sTool .. "]")
      SendPlacePart(tRec.obj, tRec.tKey, nil)
    end
  end
end

local SendGroupMove = function(_obj, _tBefore, _tNow, _nMv)
  local tNet = s.tNetKey[_obj]
  local tFrom = tNet or _tBefore
  Count("sent group move")
  Bridge.SendPacket(c_nPlaceObject, nil, {
    k = "gmove", h = _obj,
    x = tFrom.x, y = tFrom.y, z = tFrom.z,
    nx = _tNow.x, ny = _tNow.y, nz = _tNow.z,
    ex = _tNow.ex, ez = _tNow.ez, m = _tNow.nMembers, r = c_nSearchRadiusMm, mv = _nMv,
  })
end

local IsPureGroupMove = function(_tBefore, _tNow)
  if _tBefore == nil or _tNow == nil then
    return false
  end
  if _tBefore.nMembers == nil or _tNow.nMembers == nil or _tBefore.nMembers <= 0 or _tBefore.nMembers ~= _tNow.nMembers then
    return false
  end
  if _tBefore.gyaw ~= _tNow.gyaw or _tBefore.gpitch ~= _tNow.gpitch or _tBefore.groll ~= _tNow.groll then
    return false
  end
  if _tBefore.gsc ~= _tNow.gsc or _tBefore.gscSum ~= _tNow.gscSum then
    return false
  end
  if math.abs(_tBefore.ex - _tNow.ex) > c_nDriftToleranceCm or
      math.abs(_tBefore.ey - _tNow.ey) > c_nDriftToleranceCm or
      math.abs(_tBefore.ez - _tNow.ez) > c_nDriftToleranceCm then
    return false
  end
  return _tBefore.x ~= _tNow.x or _tBefore.y ~= _tNow.y or _tBefore.z ~= _tNow.z
end

-- _bNoSend: only save the file (own undo), e.g. a group that came with a premade blueprint sent whole.
local RetrySend -- defined below
local Job_SendPlace
Job_SendPlace = function(_obj, _tKey, _op, _bNoSend, _nTry)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local selection = tWorldAPIs.worldserialisation:CreateSaveSelection()
  tWorldAPIs.scenery:AddGroupToBlueprintSelection(_obj, selection)
  local sFile = NextClipFile()
  local bOk, sError = ParkLoadSaveManager():SaveBlueprintToFile(Bridge.GetPrefix() .. sFile, selection, true)
  if not bOk then
    Count("send failed")
    Bridge.Log("build sync: blueprint save failed for " .. Label(_obj, _tKey) .. ": " .. tostring(sError))
    if not _bNoSend then
      RetrySend("building", _nTry, function(_nNext)
        if SameKey(KeyOf(_obj), _tKey) then -- else a newer edit of it is sent instead
          Job_SendPlace(_obj, _tKey, _op, nil, _nNext)
        end
      end)
    end
    return
  end
  s.tGroupFile[_obj] = sFile
  if _op ~= nil then
    _op.sFile = sFile
  end
  Bridge.Log("build sync: blueprint saved " .. sFile .. " for " .. Label(_obj, _tKey))
  if _bNoSend then
    return
  end
  Count("sent group")
  local nRequiredDLC = nil
  pcall(function()
    if tWorldAPIs.scenery ~= nil and tWorldAPIs.scenery.CreateBuildingPartSet ~= nil then
      local partSet = tWorldAPIs.scenery:CreateBuildingPartSet()
      partSet:Add(_obj)
      if partSet.GetRequiredDLC ~= nil then
        local nMask = partSet:GetRequiredDLC()
        if type(nMask) == "number" and nMask ~= 0 then
          nRequiredDLC = nMask
        end
      end
    end
  end)
  Bridge.SendPacket(c_nPlaceObject, sFile, {x = _tKey.x, y = _tKey.y, z = _tKey.z, ex = _tKey.ex, ez = _tKey.ez,
    mv = _op and _op.mv, b = _op and _op.b, dlc = nRequiredDLC})
end

-- h carries the sender's group/part ID as a lookup hint; the receiver only trusts it if its own object with
-- that ID sits at the sent position (NETWORK_PROTOCOL.md, ACTION_DELETE_SPATIAL). Parts carry their
-- resource name instead (k = "p", n = name).
local SendDelete = function(_tKey, _obj, _nMv)
  local tNet = s.tNetKey[_obj]
  local tPos = tNet or _tKey
  local bPart = IsPart(_obj)
  local nHint = bPart and (PartIDOf(_obj) or 0) or _obj
  Count(bPart and "sent part delete" or "sent group delete")
  Bridge.SendPacket(c_nDeleteSpatial, nil, {h = nHint, x = tPos.x, y = tPos.y, z = tPos.z,
    r = c_nSearchRadiusMm, mv = _nMv, p = tNet and 1 or nil, k = bPart and "p" or nil, n = bPart and _tKey.sName or nil,
    ex = not bPart and _tKey.ex or nil, ey = not bPart and _tKey.ey or nil, ez = not bPart and _tKey.ez or nil,
    m = not bPart and _tKey.nMembers or nil})
end

local InPremade = function(_x0, _z0, _x1, _z1, _nLonger)
  local a = s.tPremadeBox
  return a ~= nil and s.nClock < s.nPremadeUntil + (_nLonger or 0) and _x0 <= a.x1 and _x1 >= a.x0 and _z0 <= a.z1 and _z1 >= a.z0
end

-- Before the next premade (own or the friend's) takes over the window of one the friend placed moments ago: its walls can
-- still come. Without this, the first of three quick habitats had its walls sent back to the friend, who then could not
-- undo it ("another player edited this area"; two PCs, 2026-12-27).
BuildSync.KeepOtherPremade = function()
  local a = s.tPremadeBox
  if s.bPremadeRemote and a ~= nil and s.nClock < s.nPremadeUntil then
    table.insert(s.tOtherPremades, {x0 = a.x0, x1 = a.x1, z0 = a.z0, z1 = a.z1,
      nUntil = math.max(s.nPremadeUntil, s.nClock + c_nPremadeQuiet)})
  end
end

-- A change of a premade the friend placed moments before another premade took over the window.
local InOtherPremade = function(_x0, _z0, _x1, _z1)
  for i = #s.tOtherPremades, 1, -1 do
    local a = s.tOtherPremades[i]
    if s.nClock >= a.nUntil then
      table.remove(s.tOtherPremades, i)
    elseif _x0 >= a.x0 and _x1 <= a.x1 and _z0 >= a.z0 and _z1 <= a.z1 then
      return true
    end
  end
  return false
end

-- Opens the absorb window over the box the move object's control points give, doubled.
-- Large habitat/aviary premades (ContainsHabitatBoundary) can span 55+ m with loose rocks/perches past the core
-- control box, so enforce a 35 m minimum half-extent on habitats to prevent loose pieces leaking out (BLD-11).
local c_nPremadeHabitatMinCm = 3500
local OpenPremade = function(_moveObject, _x, _z)
  local Vector3 = require("Vector3")
  local nHx, nHz = nil, nil
  for _, cx in ipairs({-1, 1}) do
    for _, cy in ipairs({-1, 0, 1}) do
      for _, cz in ipairs({-1, 1}) do
        local bOk, x, z = pcall(function()
          local v = _moveObject:GetControlPoint(Vector3:new(cx, cy, cz))
          return Cm(v:GetX()), Cm(v:GetZ())
        end)
        if bOk and IsFinite(x) and IsFinite(z) then
          nHx, nHz = math.max(nHx or 0, math.abs(x - _x)), math.max(nHz or 0, math.abs(z - _z))
        end
      end
    end
  end
  local bHab = false
  pcall(function()
    bHab = _moveObject.ContainsHabitatBoundary ~= nil and _moveObject:ContainsHabitatBoundary() == true
  end)
  nHx = nHx ~= nil and 2 * nHx + c_nPremadeMarginCm or c_nPremadeDefaultCm
  nHz = nHz ~= nil and 2 * nHz + c_nPremadeMarginCm or c_nPremadeDefaultCm
  if bHab then
    nHx = math.max(nHx, c_nPremadeHabitatMinCm)
    nHz = math.max(nHz, c_nPremadeHabitatMinCm)
  end
  s.tPremadeBox = {x0 = _x - nHx, x1 = _x + nHx, z0 = _z - nHz, z1 = _z + nHz, cx = _x, cz = _z}
  s.nPremadeFrom = s.nClock
  s.nPremadeUntil = s.nClock + c_nPremadeQuiet
end

-- The walls a premade habitat really got (cm), known once its habitat exists: the move object's box can be far too
-- small (a 118 m wide habitat got 70 m), and walls outside it were sent as the player's own edit (BLD-21). Only the
-- habitat around the blueprint's centre counts, never a neighbour. True when the box belongs to the premade.
local GrowPremade = function(_x0, _z0, _x1, _z1)
  local a = s.tPremadeBox
  if a == nil or s.nClock >= s.nPremadeUntil or a.cx < _x0 or a.cx > _x1 or a.cz < _z0 or a.cz > _z1 then
    return false
  end
  a.x0, a.x1 = math.min(a.x0, _x0 - c_nPremadeMarginCm), math.max(a.x1, _x1 + c_nPremadeMarginCm)
  a.z0, a.z1 = math.min(a.z0, _z0 - c_nPremadeMarginCm), math.max(a.z1, _z1 + c_nPremadeMarginCm)
  return true
end

local NoteGone = function(_tPos, _sName)
  table.insert(s.tGone, {x = _tPos.x, y = _tPos.y, z = _tPos.z, sName = _sName, nTime = s.nClock})
end

-- _nMv: the delete and the place of one move share it.
-- _tBatch (optional): {places = {...}, deletes = {...}} for batching >= c_nPartBatchMin loose parts.
local Emit = function(_sWhat, _obj, _tKey, _bSending, _nMv, _tBatch)
  local tRemote = IsRemoteEcho(_sWhat, _tKey)
  -- A piece of the player's own premade is no echo of what the friend placed there before that premade.
  if tRemote ~= nil and _sWhat == "place" and not s.bPremadeRemote and tRemote.nTime < (s.nPremadeFrom or 0) - 1 and
      InPremade(_tKey.x, _tKey.z, _tKey.x, _tKey.z) then
    tRemote = nil
  end
  if tRemote ~= nil then
    -- A replayed remote action: never sent back; a placed object keeps the position the peer knows it by.
    s.tNetKey[_obj] = _sWhat == "place" and {x = tRemote.x, y = tRemote.y, z = tRemote.z} or nil
    Bridge.Log("build sync: " .. _sWhat .. " " .. Label(_obj, _tKey) .. " came from the remote player, not sent back")
    return false
  end
  if _sWhat == "place" and not InPremade(_tKey.x, _tKey.z, _tKey.x, _tKey.z) and
      InOtherPremade(_tKey.x, _tKey.z, _tKey.x, _tKey.z) then
    s.tNetKey[_obj] = {x = _tKey.x, y = _tKey.y, z = _tKey.z}
    Bridge.Log("build sync: place " .. Label(_obj, _tKey) .. " came with the remote premade blueprint, not sent back")
    return false
  end
  -- A premade blueprint travels whole (k = "bp"): its groups/parts are never sent one by one, which mirrored
  -- an aviary several times, half of the copies without decoration and none with its terrain edits.
  if InPremade(_tKey.x, _tKey.z, _tKey.x, _tKey.z) and (_sWhat == "place" or s.bPremadeRemote) then
    s.nPremadeUntil = math.max(s.nPremadeUntil, math.min(s.nClock + c_nPremadePiece, s.nPremadeFrom + c_nPremadeCap))
    if s.bPremadeRemote then
      -- Placed exactly where the sender's copy is, so the own position is the shared one.
      s.tNetKey[_obj] = _sWhat == "place" and {x = _tKey.x, y = _tKey.y, z = _tKey.z} or nil
      Bridge.Log("build sync: " .. _sWhat .. " " .. Label(_obj, _tKey) .. " came with the remote premade blueprint, not sent back")
      return false
    end
    if _bSending then
      Bridge.Log("build sync: local place " .. Label(_obj, _tKey) .. " is part of premade blueprint " ..
        tostring(s.nPremadeID) .. ", not sent separately")
      local op = {sKind = IsPart(_obj) and "part" or "group", sWhat = _sWhat, tKey = _tKey, bPremade = true}
      table.insert(s.tPendingOps, op)
      s.tNetKey[_obj] = nil
      if not IsPart(_obj) then
        table.insert(s.tJobs, {fn = function() Job_SendPlace(_obj, _tKey, op, true) end, bSave = true})
      end
      return true
    end
  end
  local bPart = IsPart(_obj)
  local bQuietBatch = _bSending and bPart and _tBatch ~= nil and _nMv == nil
  if not bQuietBatch then
    Bridge.Log("build sync: local " .. _sWhat .. " " .. Label(_obj, _tKey) .. " at " .. _tKey.sSig ..
      " [tool " .. s.sTool .. "]" .. (_bSending and "" or " (not in session, not sent)"))
  end
  ForgetRemote(_sWhat == "place" and "delete" or "place", _tKey)
  if not _bSending then
    return false
  end
  local op = {sKind = bPart and "part" or "group", sWhat = _sWhat, tKey = _tKey,
    sFile = (not bPart) and s.tGroupFile[_obj] or nil, mv = _nMv, b = Bridge.GetBase()}
  table.insert(s.tPendingOps, op)
  if _sWhat == "delete" then
    NoteGone(s.tNetKey[_obj] or _tKey, _tKey.sName)
    if bPart and _tBatch ~= nil and _nMv == nil then
      table.insert(_tBatch.deletes, {obj = _obj, tKey = _tKey, tItem = PackDeletePartItem(_obj, _tKey, nil)})
    else
      SendDelete(_tKey, _obj, _nMv)
    end
    s.tNetKey[_obj] = nil
  else
    -- Placed or moved here: this client's own position is now the shared one.
    s.tNetKey[_obj] = nil
    if bPart then
      if _tBatch ~= nil and _nMv == nil then
        table.insert(_tBatch.places, {obj = _obj, tKey = _tKey, tItem = PackPartPacket(_tKey, nil)})
      else
        SendPlacePart(_obj, _tKey, _nMv)
      end
    else
      table.insert(s.tJobs, {fn = function() Job_SendPlace(_obj, _tKey, op) end, bSave = true})
    end
  end
  return true
end

local Job_ApplyPlace, Job_ApplyDelete, QueueRemote -- defined below; used by the landing-offset correction
local FindNear -- defined below (remote deletes); also finds the part just placed for its texture edit
local IsRetry -- the running remote job failed before
local IsAlreadyThere

-- Ground footprints (cm) of remote jobs: a job may overtake a waiting one only where they do not touch.
-- The inputs are packet fields, so any type can arrive.
local IsNum = function(_v)
  return type(_v) == "number" and IsFinite(_v)
end

local AreaAround = function(_x, _z, _nHalf)
  if not IsNum(_x) or not IsNum(_z) then
    return nil
  end
  return {x0 = _x - _nHalf, x1 = _x + _nHalf, z0 = _z - _nHalf, z1 = _z + _nHalf}
end

-- Widened to the larger side: the sender's extents are axis-aligned on its own copy.
local PlaceArea = function(_tData)
  local nExtent = c_nDefaultExtentCm
  if IsNum(_tData.ex) and IsNum(_tData.ez) then
    nExtent = math.max(0, math.min(math.max(_tData.ex, _tData.ez), c_nMaxExtentCm))
  end
  return AreaAround(_tData.x, _tData.z, nExtent / 2)
end

local DeleteArea = function(_tData)
  return AreaAround(_tData.x, _tData.z, (IsNum(_tData.r) and _tData.r or c_nSearchRadiusMm) / 10)
end

local AreasTouch = function(_a, _b)
  return _a.x0 <= _b.x1 and _a.x1 >= _b.x0 and _a.z0 <= _b.z1 and _a.z1 >= _b.z0
end

-- A box (cm) that a remote job running now, or ended moments ago, may have changed.
local InRemoteArea = function(_x0, _z0, _x1, _z1)
  for _, t in ipairs(s.tRemoteAreas) do
    local a = t.tArea
    if a == nil or AreasTouch({x0 = _x0 - c_nRemoteMarginCm, x1 = _x1 + c_nRemoteMarginCm, z0 = _z0 - c_nRemoteMarginCm,
      z1 = _z1 + c_nRemoteMarginCm}, a) then
      return true
    end
  end
  return #s.tRemoteAreas == 0
end

-- Committed while a remote job ran, but away from it (or carrying a local pre-image): the player's own.
local TakeOwnTouched = function()
  local bOwn = false
  for i = #s.tRemoteTouched, 1, -1 do
    local obj = ObjOfPart(s.tRemoteTouched[i])
    local tKey = obj ~= nil and KeyOf(obj) or nil
    if (obj ~= nil and s.tPre[obj] ~= nil) or (tKey ~= nil and not InRemoteArea(tKey.x, tKey.z, tKey.x, tKey.z)) then
      table.insert(s.tTouched, table.remove(s.tRemoteTouched, i))
      bOwn = true
    end
  end
  return bOwn
end

local IsPurePlaceTool = function(_sTool)
  if type(_sTool) ~= "string" then
    return false
  end
  local sLow = string.lower(_sTool)
  if string.find(sLow, "delete", 1, true) or string.find(sLow, "demolish", 1, true) or
      string.find(sLow, "select", 1, true) or string.find(sLow, "move", 1, true) then
    return false
  end
  return string.find(sLow, "placement", 1, true) ~= nil or string.find(sLow, "brush", 1, true) ~= nil
end

local UnionArea = function(_a, _b)
  if _a == nil then
    return _b
  end
  if _b == nil then
    return _a
  end
  return {
    x0 = math.min(_a.x0, _b.x0), x1 = math.max(_a.x1, _b.x1),
    z0 = math.min(_a.z0, _b.z0), z1 = math.max(_a.z1, _b.z1),
  }
end

local AreaOfOp = function(_op)
  if _op.sKind == "gmove" then
    local nHalf = math.max(50, math.max(_op.tTo.ex or 0, _op.tTo.ez or 0) / 2)
    return UnionArea(AreaAround(_op.tFrom.x, _op.tFrom.z, nHalf), AreaAround(_op.tTo.x, _op.tTo.z, nHalf))
  end
  local k = _op.tKey
  if k == nil then
    return nil
  end
  local nHalf = _op.sKind == "group" and math.max(50, math.max(k.ex or 0, k.ez or 0) / 2) or 50
  return AreaAround(k.x, k.z, nHalf)
end

local EntryAreaFromOps = function(_tOps)
  local tArea = nil
  for _, op in ipairs(_tOps) do
    tArea = UnionArea(tArea, AreaOfOp(op))
  end
  return tArea
end

-- Records a remote edit footprint so local Ctrl+Z refuses to overwrite/delete what a partner edited since.
-- Only records edits that came from another player (nSender / s.nRxSender present, or _bForce).
local NoteRemoteEdit = function(_tArea, _x, _y, _z, _sName, _bForce)
  if not _bForce and s.nRxSender == nil then
    return
  end
  s.nEditSeq = s.nEditSeq + 1
  local tArea = _tArea
  if tArea == nil and IsNum(_x) and IsNum(_z) then
    tArea = AreaAround(_x, _z, 50)
  end
  if tArea == nil then
    return
  end
  table.insert(s.tRemoteEdits, {tArea = tArea, x = _x, y = _y, z = _z, sName = _sName, nSeq = s.nEditSeq})
  if #s.tRemoteEdits > c_nMaxRemoteEdits then
    table.remove(s.tRemoteEdits, 1)
  end
end

-- _bLocal: a local commit or undo/redo settled (false: only a replayed remote action did).
local ProcessSettled = function(_bSending, _bLocal)
  if s.fnSettleListener ~= nil then
    s.fnSettleListener(_bLocal)
  end
  -- Objects built by a replayed remote action: remember their key, never emit them.
  -- Never swallow an object that has a local pre-image (s.tPre[obj]), which belongs to a concurrent local move (BLD-05).
  local tRemoteObjs = {}
  local nRemoteLoose = 0
  for _, nPartID in ipairs(s.tRemoteTouched) do
    local obj = ObjOfPart(nPartID)
    if obj ~= nil and s.tPre[obj] ~= nil then
      table.insert(s.tTouched, nPartID)
    elseif obj ~= nil and not tRemoteObjs[obj] then
      tRemoteObjs[obj] = true
      local tKey = KeyOf(obj)
      s.tKnown[obj] = tKey
      s.tSeen[obj] = true
      s.tLive[obj] = tKey ~= nil or nil
      s.tNetKey[obj] = s.tPendingNetKey
      if s.tPendingNetKey ~= nil and s.tPendingNetKey.bPremade then
        -- A premade lands on the sender's exact transform: each group sits where the sender's does.
        s.tNetKey[obj] = tKey and {x = tKey.x, y = tKey.y, z = tKey.z} or nil
      end
      local sOff = ""
      if tKey ~= nil and s.tPendingNetKey ~= nil then
        s.nLastLandedCm = Cm(DistCm(tKey, s.tPendingNetKey.x, s.tPendingNetKey.y, s.tPendingNetKey.z) / 100)
        sOff = string.format(", landed %d cm from target", s.nLastLandedCm)
      end
      if IsPart(obj) then
        nRemoteLoose = nRemoteLoose + 1
        if nRemoteLoose <= 4 then
          Bridge.Log("build sync: " .. Label(obj, tKey) .. " came from the remote player, not sent back" .. sOff)
        end
      else
        Bridge.Log("build sync: " .. Label(obj, tKey) .. " came from the remote player, not sent back" .. sOff)
      end
      -- Fallback if a remote group on the editor route still landed off its target (> c_nDriftToleranceCm).
      local tPend = s.tPendingNetKey
      if not IsPart(obj) and tKey ~= nil and tPend ~= nil and tPend.sFile ~= nil and not tPend.bCorrected and
          DistCm(tKey, tPend.x, tPend.y, tPend.z) > c_nDriftToleranceCm then
        local tFix = {x = 2 * tPend.x - tKey.x, y = 2 * tPend.y - tKey.y, z = 2 * tPend.z - tKey.z,
          tNet = {x = tPend.x, y = tPend.y, z = tPend.z, bCorrected = true}}
        Bridge.Log("build sync: re-placing " .. Label(obj, tKey) .. " once with its landing offset corrected")
        local tDel = {h = obj, x = tKey.x, y = tKey.y, z = tKey.z, r = c_nSearchRadiusMm, ex = tKey.ex, ey = tKey.ey,
          ez = tKey.ez, m = tKey.nMembers}
        -- To the front (pushed in reverse): a later delete of this building must find it at its final position.
        local sFile = tPend.sFile
        QueueRemote(function()
          if not IsAlreadyThere(tFix, tFix.tNet) then
            Job_ApplyPlace(sFile, tFix)
          end
        end, true, true,
          AreaAround(tFix.x, tFix.z, math.max(tKey.ex, tKey.ez) / 2), true)
        QueueRemote(function() Job_ApplyDelete(tDel, true) end, false, true, AreaAround(tDel.x, tDel.z, tDel.r / 10), true)
      end
    end
  end
  if nRemoteLoose > 4 then
    Bridge.Log("build sync: " .. nRemoteLoose .. " loose parts came from the remote player, not sent back")
  end
  s.tRemoteTouched = {}
  if next(tRemoteObjs) ~= nil then
    s.tPendingNetKey = nil
  end
  -- Only the partner's change settled: the player's own pending edit (a part picked up in the move tool has its
  -- pre-image noted at pickup) is not finished, so it is neither re-keyed nor sent. Sweeping it here sent the
  -- half-moved part as a delete, and the friend's copy vanished while the player was still moving it (BLD-05).
  if not _bLocal then
    return
  end
  -- The batch is taken first, so an error in it drops this batch instead of repeating every frame.
  local tPre, tTouched, bUndoSettle = s.tPre, s.tTouched, s.bUndoSettle
  local tTouchedIn, tListOf = s.tTouchedIn, {}
  s.tTouchedIn = {}
  s.tPre = {}
  s.tTouched = {}
  s.bUndoSettle = false
  local tObjs = {}
  local nPre, nParts = 0, 0
  for obj in pairs(tPre) do
    tObjs[obj] = true
    nPre = nPre + 1
  end
  for _, nPartID in ipairs(tTouched) do
    local obj = ObjOfPart(nPartID)
    if obj ~= nil then
      if IsPart(obj) and not tObjs[obj] then
        nParts = nParts + 1
      end
      tObjs[obj] = true
      tListOf[obj] = tTouchedIn[nPartID]
    end
  end
  -- Pure placement commits already list every touched part; skip scanning unrelated live objects (O(1) per click).
  -- Deletes and native undo/redo may bypass hierarchy hooks, so scan s.tLive (or s.tSeen on native undo).
  if bUndoSettle then
    for obj in pairs(s.tSeen) do
      tObjs[obj] = true
    end
  elseif not (#tTouched > 0 and nPre == 0 and IsPurePlaceTool(s.sTool)) then
    for obj in pairs(s.tLive) do
      tObjs[obj] = true
    end
  end
  -- One line per settled edit, so "nothing detected" and "nothing happened" look different in diag.log.
  if s.nSettleLogs < c_nSettleLogLimit then
    s.nSettleLogs = s.nSettleLogs + 1
    local nObjs = 0
    for _ in pairs(tObjs) do
      nObjs = nObjs + 1
    end
    Bridge.Log("build sync settle: committed parts=" .. #tTouched .. " loose parts=" .. nParts ..
      " pre-image=" .. nPre .. " undo=" .. tostring(bUndoSettle) .. " objects to check=" .. nObjs ..
      " tool=" .. s.sTool)
  end
  local bChanged = false
  local tBatch = {places = {}, deletes = {}}
  for i = #s.tMoved, 1, -1 do
    if s.nClock - s.tMoved[i].nTime > c_nMovedWindow then
      table.remove(s.tMoved, i)
    end
  end
  -- The pieces of the player's own premade arrive in one commit message list, so they show its real size. The move
  -- object's box can be far too small: pieces outside it were sent alone too, and the friend got them twice (BLD-21).
  local tBox = s.tPremadeBox
  if tBox ~= nil and not s.bPremadeRemote and not bUndoSettle and not tBox.bPiecesSeen and s.nClock < s.nPremadeUntil then
    local tNew, tInside = {}, {}
    for obj in pairs(tObjs) do
      local tNow = s.tKnown[obj] == nil and not tPre[obj] and KeyOf(obj) or nil
      if tNow ~= nil and tListOf[obj] ~= nil and IsRemoteEcho("place", tNow) == nil then
        tNew[tNow] = tListOf[obj]
        tInside[tListOf[obj]] = tInside[tListOf[obj]] or InPremade(tNow.x, tNow.z, tNow.x, tNow.z)
      end
    end
    for tNow, nList in pairs(tNew) do
      if tInside[nList] then
        tBox.bPiecesSeen = true
        tBox.x0, tBox.x1 = math.min(tBox.x0, tNow.x), math.max(tBox.x1, tNow.x)
        tBox.z0, tBox.z1 = math.min(tBox.z0, tNow.z), math.max(tBox.z1, tNow.z)
      end
    end
  end
  for obj in pairs(tObjs) do
    local tBefore = tPre[obj]
    if tBefore == nil then
      tBefore = s.tKnown[obj]
    elseif tBefore == false then
      tBefore = nil
    end
    local tNow = KeyOf(obj)
    if not SameKey(tBefore, tNow) then
      for _, tAt in ipairs(tNow ~= nil and {tNow, tBefore or tNow} or {}) do
        table.insert(s.tMoved, {x = tAt.x, z = tAt.z, nTime = s.nClock})
      end
      local nMv = nil
      if tBefore ~= nil and tNow ~= nil then
        s.nMove = (s.nMove or 0) + 1
        nMv = s.nMove
      end
      -- Pure translation of an already-synced building group: send tiny transform delta instead of delete + blueprint.
      if _bSending and not IsPart(obj) and tBefore ~= nil and tNow ~= nil and s.tGroupFile[obj] ~= nil and
          IsPureGroupMove(tBefore, tNow) and IsRemoteEcho("place", tNow) == nil and
          not InPremade(tNow.x, tNow.z, tNow.x, tNow.z) then
        Bridge.Log("build sync: local group move " .. Label(obj, tNow) .. " from " .. tBefore.x .. "," .. tBefore.y ..
          "," .. tBefore.z .. " to " .. tNow.x .. "," .. tNow.y .. "," .. tNow.z .. " [tool " .. s.sTool .. "]")
        ForgetRemote("delete", tNow)
        ForgetRemote("place", tBefore)
        local tFrom = s.tNetKey[obj] or tBefore
        table.insert(s.tPendingOps, {sKind = "gmove", sWhat = "move",
          tFrom = {x = tFrom.x, y = tFrom.y, z = tFrom.z, ex = tBefore.ex, ey = tBefore.ey, ez = tBefore.ez},
          tTo = {x = tNow.x, y = tNow.y, z = tNow.z, ex = tNow.ex, ey = tNow.ey, ez = tNow.ez}, mv = nMv})
        SendGroupMove(obj, tBefore, tNow, nMv)
        s.tNetKey[obj] = nil
        bChanged = true
      else
        if tBefore ~= nil then
          bChanged = Emit("delete", obj, tBefore, _bSending, nMv, tBatch) or bChanged
        end
        if tNow ~= nil then
          bChanged = Emit("place", obj, tNow, _bSending, nMv, tBatch) or bChanged
        end
      end
    end
    s.tKnown[obj] = tNow
    s.tSeen[obj] = true
    s.tLive[obj] = tNow ~= nil or nil
  end
local BatchFitsSpan = function(_tRecs)
  if #_tRecs < c_nPartBatchMin then
    return false
  end
  local x0, x1, z0, z1
  for _, tRec in ipairs(_tRecs) do
    local p = tRec.tItem
    x0, x1 = math.min(x0 or p.x, p.x), math.max(x1 or p.x, p.x)
    z0, z1 = math.min(z0 or p.z, p.z), math.max(z1 or p.z, p.z)
  end
  local nMaxSpan = (#_tRecs >= 8 or bUndoSettle or IsBrushTool(s.sTool)) and c_nPartStampMaxSpanCm or c_nPartBatchMaxSpanCm
  return (x1 - x0) <= nMaxSpan and (z1 - z0) <= nMaxSpan
end

  if BatchFitsSpan(tBatch.deletes) then
    local tItems = {}
    for _, tRec in ipairs(tBatch.deletes) do
      table.insert(tItems, tRec.tItem)
    end
    SendPartBatch(c_nDeleteSpatial, tItems)
  else
    for _, tRec in ipairs(tBatch.deletes) do
      Bridge.Log("build sync: local delete " .. Label(tRec.obj, tRec.tKey) .. " at " .. tRec.tKey.sSig ..
        " [tool " .. s.sTool .. "]")
      Count("sent part delete")
      Bridge.SendPacket(c_nDeleteSpatial, nil, tRec.tItem)
    end
  end
  if #tBatch.places > 0 and (IsBrushTool(s.sTool) or #s.tOutPartPlaces > 0) then
    for _, tRec in ipairs(tBatch.places) do
      table.insert(s.tOutPartPlaces, tRec)
    end
    s.nOutPartFirstAt = s.nOutPartFirstAt or s.nClock
    s.nOutPartFlushAt = s.nClock + c_nPartOutDebounce
    if #s.tOutPartPlaces >= c_nPartApplyBatchMax then
      FlushOutPartPlaces()
    end
  elseif BatchFitsSpan(tBatch.places) then
    local tItems = {}
    for _, tRec in ipairs(tBatch.places) do
      table.insert(tItems, tRec.tItem)
    end
    SendPartBatch(c_nPlaceObject, tItems)
  else
    for _, tRec in ipairs(tBatch.places) do
      Bridge.Log("build sync: local place " .. Label(tRec.obj, tRec.tKey) .. " at " .. tRec.tKey.sSig ..
        " [tool " .. s.sTool .. "]")
      SendPlacePart(tRec.obj, tRec.tKey, nil)
    end
  end
  if #s.tPendingOps > 0 then
    local tEntry = {ops = s.tPendingOps, nRemoteSeq = s.nEditSeq, tArea = EntryAreaFromOps(s.tPendingOps)}
    -- A step that is one whole premade is redone by placing the blueprint again. Not when its pieces came in two steps.
    local bPremade, tLast = s.tPremadeOwn ~= nil, s.tUndo[#s.tUndo]
    for _, op in ipairs(tEntry.ops) do
      bPremade = bPremade and op.bPremade == true
    end
    if bPremade and tLast ~= nil and tLast.tPremade == s.tPremadeOwn then
      tLast.tPremade = nil
    elseif bPremade then
      tEntry.tPremade, tEntry.nPremadeAt = s.tPremadeOwn, s.nClock
    end
    table.insert(s.tUndo, tEntry)
    if #s.tUndo > c_nJournalLimit then
      table.remove(s.tUndo, 1)
    end
    s.tRedo = {}
  end
  s.tPendingOps = {}
  if bChanged and s.fnOnLocalChange then
    s.fnOnLocalChange()
  end
end

-- ---- incoming ------------------------------------------------------------------------------------
-- A native crash or a freeze stops the game before queued log lines are flushed, so every step goes into the DLL's
-- ring at once (cheap: a few per apply job); the DLL's freeze watchdog then shows the last step reached (reports
-- #10/#11). Crash-bisection builds can also set PZ2COOP_DEV_BREADCRUMBS = true for a frame yield before each step.
local Breadcrumb = function(_sStep)
  Bridge.Log("build sync apply: " .. _sStep)
  if Bridge.SetBusy ~= nil then
    Bridge.SetBusy("build sync apply: " .. _sStep)
  end
  Bridge.Flush(true)
  if c_bYieldBreadcrumbs then
    YieldOpen()
  end
end

-- Drift fix: the sender's key is the AABB centre of its groups, but SetCompositeOriginToOBBCentre places
-- the OBB centre there, which landed copies ~1.3 m off (diag.log 2026-11-12 08:04). Once previewed, the new
-- groups exist, so their AABB is measured and the composite shifted by the difference.
local MakeDriftAdjust = function(_moveObject, _tData)
  return function()
    local nCount, tGroupIDs = _moveObject:GetGroups()
    if type(nCount) ~= "number" or nCount < 1 or type(tGroupIDs) ~= "table" then
      Bridge.Log("build sync: drift check skipped (preview has no groups, kind=" .. tostring(_tData.k or "group") .. ")")
      return
    end
    local nMinX, nMinY, nMinZ, nMaxX, nMaxY, nMaxZ
    for _, nGroupID in pairs(tGroupIDs) do
      local tKey = GroupKey(nGroupID)
      if tKey ~= nil then
        local x0, y0, z0 = tKey.x - tKey.ex / 2, tKey.y - tKey.ey / 2, tKey.z - tKey.ez / 2
        local x1, y1, z1 = tKey.x + tKey.ex / 2, tKey.y + tKey.ey / 2, tKey.z + tKey.ez / 2
        nMinX, nMinY, nMinZ = math.min(nMinX or x0, x0), math.min(nMinY or y0, y0), math.min(nMinZ or z0, z0)
        nMaxX, nMaxY, nMaxZ = math.max(nMaxX or x1, x1), math.max(nMaxY or y1, y1), math.max(nMaxZ or z1, z1)
      end
    end
    if nMinX == nil then
      Bridge.Log("build sync: drift check skipped (previewed groups have no AABB yet)")
      return
    end
    s.tLastGroupBox = {y0 = nMinY, y1 = nMaxY} -- cm, autotest only (BuildSync.TakeLastGroupBox)
    local dx = _tData.x - (nMinX + nMaxX) / 2
    local dy = _tData.y - (nMinY + nMaxY) / 2
    local dz = _tData.z - (nMinZ + nMaxZ) / 2
    local nOff = math.sqrt(dx * dx + dy * dy + dz * dz)
    if nOff <= c_nDriftToleranceCm then
      Bridge.Log(string.format("build sync: drift %d cm before commit, no correction needed", Cm(nOff / 100)))
      return
    end
    local vPos
    local bGotPos, vCur = pcall(function() return _moveObject:GetPosition() end)
    if bGotPos and vCur ~= nil then
      vPos = Vector3:new(vCur:GetX() + dx / 100, vCur:GetY() + dy / 100, vCur:GetZ() + dz / 100)
    else
      vPos = Vector3:new((_tData.x + dx) / 100, (_tData.y + dy) / 100, (_tData.z + dz) / 100)
    end
    _moveObject:SetTransform(TransformQ.Identity:WithPos(vPos), {})
    Bridge.Log(string.format("build sync: drift %d cm before commit, corrected", Cm(nOff / 100)))
  end
end

local PrepareBuildHierarchy = function(_hierarchy, _bRelaxTerrainCollision)
  pcall(function()
    if _hierarchy.SetPerformTerrainModificationsModifyVolumes ~= nil then
      _hierarchy:SetPerformTerrainModificationsModifyVolumes(false)
    end
    local gt = api.world.GetWorldAPIs().gameterrain
    local op = _hierarchy.GetTerrainEditOperation and _hierarchy:GetTerrainEditOperation() or nil
    if gt ~= nil and op ~= nil and gt.SetTerrainEditOpCollisionFlags ~= nil then
      if _bRelaxTerrainCollision then
        gt:SetTerrainEditOpCollisionFlags(op, false, false, false, false, false, gt.CheckLakesMode_Off or 0, false)
      else
        gt:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true, gt.CheckLakesMode_Off or 0, false)
      end
    end
    -- Vanilla placement turns the terrain grid preview off (SingleFeatureUndoablePlacementModeBase.PreviewAddNew,
    -- PlacementRenderTerrainPreview() = false); left on, a mirrored premade kept a grid over its repainted ground.
    if gt ~= nil and op ~= nil then
      gt:SetTerrainEditOpGridRenderingEnabled(op, false)
    end
  end)
end

-- Vanilla clears the terrain preview geometry when a placement tool exits (singlefeatureundoableplacementmodebase
-- .lua:909); our remote commits have no tool exit, so the grid stayed until the player's next preview.
local ClearTerrainPreview = function()
  pcall(function()
    local tWorldAPIs = api.world.GetWorldAPIs()
    tWorldAPIs.gameterrain:ClearPreviewRenderGeometry(tWorldAPIs.voxelterrain:GetPrimaryVoxelTerrainEntityID())
  end)
end

-- Vanilla blueprint commit check, exactly (SingleFeatureUndoablePlacementModeBase._OnTryCommitCheck +
-- BlueprintPlacementMode.OnTryCommitCheck): terrain edits on, and the move object flattens/joins the ground
-- unless its toggle is locked to never flatten. Without it a friend's aquarium or floor ignores the terrain.
-- _nPathTerrainAction (paths only): the path tool's volumes TerrainActionType (FlattenOnGround / FillGround /
-- Tunnel), applied like the volume modes do; join-part flatten alone left the path floating (BLD-07).
local VanillaPlacementCommitStep = function(_hierarchy, _moveObject, _nPathTerrainAction, _bFlattenOverride)
  local tResult = {}
  local Step = function(_sName, _fn)
    local bOk, sErr = pcall(_fn)
    table.insert(tResult, _sName .. "=" .. (bOk and "ok" or ("ERR " .. tostring(sErr))))
  end
  local bTerrainMod = _nPathTerrainAction ~= nil or _bFlattenOverride ~= false
  Step("begin", function() _hierarchy:BeginVolumeModificationsBlock() end)
  Step("terrain", function() _hierarchy:SetPerformTerrainModificationsModifyVolumes(bTerrainMod) end)
  if _moveObject ~= nil and _nPathTerrainAction ~= nil then
    Step("pathterrain=" .. tostring(_nPathTerrainAction), function()
      api.world.GetWorldAPIs().editors:SetTerrainActionOnMoveObject(_moveObject, _nPathTerrainAction, true)
    end)
  elseif _moveObject ~= nil then
    Step("flatten", function()
      local editors = api.world.GetWorldAPIs().editors
      local nToggle = _moveObject:GetFlattenTerrainToggleState()
      local bFlatten = nToggle ~= editors.FlattenTerrain_LockedNeverFlatten
      if _bFlattenOverride ~= nil then
        bFlatten = bFlatten and _bFlattenOverride == true
      end
      editors:SetTerrainActionOnMoveObject(_moveObject,
        bFlatten and editors.TerrainActionType_PathJoinPartFlatten or editors.TerrainActionType_None, true)
      table.insert(tResult, "toggle=" .. tostring(nToggle) .. " flatten=" .. tostring(bFlatten))
      if not s.bLoggedTerrainConsts then
        s.bLoggedTerrainConsts = true
        local tConsts = {}
        pcall(function()
          for k, v in pairs(editors) do
            if type(k) == "string" and (k:find("TerrainAction", 1, true) or k:find("FlattenTerrain", 1, true)) then
              table.insert(tConsts, k .. "=" .. tostring(v))
            end
          end
        end)
        table.sort(tConsts)
        Bridge.Log("build sync: terrain consts " .. table.concat(tConsts, " "))
      end
    end)
  else
    table.insert(tResult, "flatten=skipped(no move object)")
  end
  Step("end", function() _hierarchy:EndVolumeModificationsBlock() end)
  if (s.nCommitStepLogs or 0) < 20 then
    s.nCommitStepLogs = (s.nCommitStepLogs or 0) + 1
    Bridge.Log("build sync: commit-check step " .. table.concat(tResult, " "))
  end
end

local Yielding_ApplyChange -- defined after Yielding_ModeOperation

local ControlBoxCentre = function(_moveObject)
  if _moveObject == nil or _moveObject.GetControlPoint == nil then
    return nil
  end
  local nMinX, nMinY, nMinZ, nMaxX, nMaxY, nMaxZ
  for _, cx in ipairs({-1, 1}) do
    for _, cy in ipairs({-1, 1}) do
      for _, cz in ipairs({-1, 1}) do
        local bOk, v = pcall(function()
          return _moveObject:GetControlPoint(Vector3:new(cx, cy, cz))
        end)
        if bOk and v ~= nil then
          local vx, vy, vz = v:GetX(), v:GetY(), v:GetZ()
          if IsFinite(vx) and IsFinite(vy) and IsFinite(vz) then
            local x, y, z = Cm(vx), Cm(vy), Cm(vz)
            nMinX, nMinY, nMinZ = math.min(nMinX or x, x), math.min(nMinY or y, y), math.min(nMinZ or z, z)
            nMaxX, nMaxY, nMaxZ = math.max(nMaxX or x, x), math.max(nMaxY or y, y), math.max(nMaxZ or z, z)
          end
        end
      end
    end
  end
  if nMinX == nil then
    return nil
  end
  return (nMinX + nMaxX) / 2, (nMinY + nMaxY) / 2, (nMinZ + nMaxZ) / 2
end

-- Pre-commit OBB-to-AABB shift: measures the moveObject's 8 control-point corners right after SetTransform so
-- even the editor route (which has no post-preview MakeDriftAdjust) lands on target without a double-place flash.
local PreShiftControlBox = function(_moveObject, _tData)
  local rcx, rcy, rcz = ControlBoxCentre(_moveObject)
  if rcx == nil then
    return
  end
  local dx = _tData.x - rcx
  local dy = _tData.y - rcy
  local dz = _tData.z - rcz
  local nOff = math.sqrt(dx * dx + dy * dy + dz * dz)
  if nOff > c_nDriftToleranceCm and nOff < c_nMaxExtentCm then
    local vPos = Vector3:new((_tData.x + dx) / 100, (_tData.y + dy) / 100, (_tData.z + dz) / 100)
    _moveObject:SetTransform(TransformQ.Identity:WithPos(vPos), {})
    Bridge.Log(string.format("build sync: pre-shifted composite %d cm before commit", Cm(nOff / 100)))
  end
end

-- ---- DLC entitlement & live entity guards (BLD-13, BLD-14) ----------------------------------------
Guard.IsDLCMaskOwned = function(_nMask)
  if type(_nMask) ~= "number" or _nMask == 0 then
    return true
  end
  local content = api ~= nil and api.content or nil
  if content == nil then
    return true
  end
  if type(content.GetUnownedMask) == "function" then
    local bOk, nUnowned = pcall(content.GetUnownedMask, _nMask)
    if bOk and type(nUnowned) == "number" then
      return nUnowned == 0
    end
  end
  if type(content.IsDLCOwned) == "function" then
    local bOk, bOwned = pcall(content.IsDLCOwned, _nMask)
    if bOk and type(bOwned) == "boolean" then
      return bOwned
    end
  end
  return true
end

Guard.LogSkippedDLC = function(_sAssetId)
  Count("skipped dlc")
  local sKey = tostring(_sAssetId or "unknown")
  if not s.tLoggedMissingDLC[sKey] then
    s.tLoggedMissingDLC[sKey] = true
    Bridge.Log("[BuildSync] skipped unowned/missing DLC asset " .. sKey)
  end
end

Guard.GetBlueprintRequiredDLC = function(_nBlueprintID)
  local bOk, nPack = pcall(function()
    local db = api.database
    if db == nil or db.GetPreparedStatementInstance == nil then
      return 0
    end
    local ps = db.GetPreparedStatementInstance("Blueprints", "GetBlueprintContentPack")
    if ps == nil then
      return 0
    end
    db.BindParameter(ps, 1, _nBlueprintID)
    db.BindComplete(ps)
    db.Step(ps)
    if db.IsReadyForResult(ps) then
      return db.GetResultColumn(ps, 1) or 0
    end
    return 0
  end)
  return (bOk and type(nPack) == "number") and nPack or 0
end

Guard.CheckMoveObjectDLC = function(_moveObject, _sAssetId)
  if _moveObject == nil then
    return false
  end
  if type(_moveObject.GetRequiredDLC) ~= "function" then
    return true
  end
  local bOk, nMask = pcall(_moveObject.GetRequiredDLC, _moveObject)
  if bOk and type(nMask) == "number" and nMask ~= 0 and not Guard.IsDLCMaskOwned(nMask) then
    Guard.LogSkippedDLC(_sAssetId)
    return false
  end
  return true
end

Guard.GetPartContentPack = function(_sName)
  if Guard.tPartContentPack == nil then
    local db = api ~= nil and api.database or nil
    if db == nil or db.GetPreparedStatementInstance == nil or db.GetAllResults == nil then
      return 0
    end
    local tMap = {}
    local bQueried = false
    pcall(function()
      local ps = db.GetPreparedStatementInstance("ModularScenery", "GetSceneryPartDataForTestWithContentPack")
      if ps == nil then
        return
      end
      db.BindComplete(ps)
      db.Step(ps)
      local tAll = db.GetAllResults(ps, false)
      bQueried = true
      if type(tAll) == "table" then
        for _, part in pairs(tAll) do
          if type(part) == "table" and type(part[3]) == "number" and part[3] ~= 0 then
            if type(part[1]) == "string" and part[1] ~= "" then
              tMap[part[1]] = part[3]
            end
            if type(part[2]) == "string" and part[2] ~= "" then
              tMap[part[2]] = part[3]
            end
          end
        end
      end
    end)
    if bQueried then
      Guard.tPartContentPack = tMap
    end
    return tMap[_sName] or 0
  end
  return Guard.tPartContentPack[_sName] or 0
end

Guard.IsPartStillAlive = function(_tWorldAPIs, _nPartID)
  if _nPartID == nil then
    return false
  end
  local pl = _tWorldAPIs ~= nil and _tWorldAPIs.placement or nil
  if pl ~= nil and type(pl.PlacementPartExists) == "function" then
    local bOk, bExists = pcall(pl.PlacementPartExists, pl, _nPartID)
    if bOk and type(bExists) == "boolean" then
      return bExists
    end
  end
  return true
end

Guard.WaitBlueprintReady = function(_hierarchy, _sLabel)
  local nStart = s.nClock
  while not _hierarchy:IsLoadedBlueprintReadyForEditing() do
    if s.nClock - nStart >= Guard.nBlueprintReadyTimeout then
      Bridge.Log("build sync: blueprint ready timeout (" .. tostring(_sLabel) .. "), skipping")
      return false
    end
    YieldOpen()
  end
  return true
end

-- Sets a building group into a destroy composite of this change list. Vanilla building delete
-- (components.ui.selectandeditcomponent.lua:268-282, DeleteModularScenery): Yielding_DestroyCompositeContents sets the
-- refund position (SetCashPos from the OBB) and destroys the emptied group itself. The hand-made teardown it replaces
-- (copied from a blueprint-swap debug path) set no cash position: the refund message carried a garbage vPos.
-- Before outposts among _tObjs (groups or parts) are removed: nobody may sit in their cars (Vehicles.EmptyCarsNear). Yields.
Guard.sOutpost, Guard.nEmptyCarsCap = "fac_wild_researchoutpost", 4.0
Guard.EmptyCars = function(_tObjs)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local tAt = {}
  for _, obj in ipairs(_tObjs) do
    pcall(function()
      for _, nPartID in ipairs(IsPart(obj) and {PartIDOf(obj)} or tWorldAPIs.scenery_group:GetGroupMembers(obj)) do
        if string.lower(tostring(tWorldAPIs.placement:GetPartResourceName(nPartID))) == Guard.sOutpost then
          local nEntity = tWorldAPIs.scenery_puppets:PlacementIDToEntityID(nPartID)
          table.insert(tAt, tWorldAPIs.transform:CalculateWorldTransform(nEntity):GetPos())
        end
      end
    end)
  end
  if #tAt == 0 then
    return
  end
  local Vehicles = require("PZ2Coop.Vehicles")
  local nFrom = s.nClock
  local bWait = true
  while bWait and s.nClock - nFrom < Guard.nEmptyCarsCap do
    bWait = false
    for _, v in ipairs(tAt) do
      bWait = Vehicles.EmptyCarsNear(v:GetX(), v:GetY(), v:GetZ()) or bWait
    end
    if bWait then
      coroutine.yield()
    end
  end
end

Guard.DestroyGroupIn = function(_hierarchy, _nGroupID)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local sc = tWorldAPIs.scenery
  if sc == nil or sc.CreateBuildingPartSet == nil then
    return false
  end
  local partSet = sc:CreateBuildingPartSet()
  local bAddOk = pcall(partSet.Add, partSet, _nGroupID)
  if not bAddOk or partSet:Count() == 0 then
    return false
  end
  local composite = _hierarchy:CreateCompositeObject({})
  SceneryEditHelper.NonYielding_AddSelectionToDestroyIntoCompositeObject(_hierarchy, composite, partSet)
  SceneryEditHelper.Yielding_DestroyCompositeContents(tWorldAPIs, _hierarchy, composite)
  return true
end

Guard.ForgetGroup = function(_nGroupID, _tData)
  NoteGone(_tData)
  s.tKnown[_nGroupID] = nil
  s.tSeen[_nGroupID] = nil
  s.tLive[_nGroupID] = nil
  s.tNetKey[_nGroupID] = nil
end

-- BLD-24: a changed building (each wall added to a group) comes as a delete and a place with the same mv. Applied one
-- after the other the building vanished and was loaded again (flicker). _tOld: that delete; the old group goes in the
-- same commit as the new one comes.
Job_ApplyPlace = function(_sFile, _tData, _tOld)
  local nOld = _tOld ~= nil and FindNear(_tOld) or nil
  if nOld ~= nil then
    Guard.EmptyCars({nOld})
    NoteRemote(_tOld.x, _tOld.y, _tOld.z, "delete")
  end
  if IsNum(_tData.dlc) and _tData.dlc ~= 0 and not Guard.IsDLCMaskOwned(_tData.dlc) then
    Guard.LogSkippedDLC("group:dlc:" .. tostring(_tData.dlc))
    return
  end
  NoteRemote(_tData.x, _tData.y, _tData.z, "place")
  local bSkippedDLC = false
  local bCommitted, bViaEditor = Yielding_ApplyChange("group", _tData, function(hierarchy)
    PrepareBuildHierarchy(hierarchy)
    Breadcrumb("load " .. tostring(_sFile))
    local bOk, sError = ParkLoadSaveManager():LoadBlueprintFromFile(_sFile)
    if not bOk then
      Bridge.Log("build sync: remote blueprint load failed: " .. tostring(sError))
      return false
    end
    Breadcrumb("wait until blueprint ready")
    if not Guard.WaitBlueprintReady(hierarchy, _sFile) then
      return false
    end
    Breadcrumb("add blueprint to composite")
    local moveObject = hierarchy:CreateCompositeObject({})
    if moveObject == nil then
      return false
    end
    hierarchy:AddBlueprintToCompositeObject(moveObject)
    if not Guard.CheckMoveObjectDLC(moveObject, "group:" .. tostring(_sFile)) then
      bSkippedDLC = true
      return false
    end
    Breadcrumb("position")
    moveObject:SetCompositeOriginToOBBCentre()
    -- ponytail: position only; rotation rides inside the blueprint. Verify orientation in-game.
    local vPos = Vector3:new(_tData.x / 100, _tData.y / 100, _tData.z / 100)
    moveObject:SetTransform(TransformQ.Identity:WithPos(vPos), {})
    if IsNum(_tData.sc) and _tData.sc ~= 1000 and moveObject.SetScale ~= nil then
      local nScale = math.max(10, math.min(_tData.sc, 100000)) / 1000
      pcall(function()
        if moveObject.CanScale == nil or moveObject:CanScale() ~= false then
          moveObject:SetScale(nScale, {})
        end
      end)
    end
    if nOld ~= nil and not Guard.DestroyGroupIn(hierarchy, nOld) then
      return false
    end
    -- tNet: a corrected re-place keeps the original target as the position the partner knows it by.
    s.tPendingNetKey = _tData.tNet or {x = _tData.x, y = _tData.y, z = _tData.z, sFile = _sFile}
    Breadcrumb("preview, drift check, commit")
    local fnDrift = MakeDriftAdjust(moveObject, _tData)
    return true, function()
      fnDrift()
      VanillaPlacementCommitStep(hierarchy, moveObject)
    end, moveObject
  end)
  if bCommitted ~= nil and not bViaEditor then
    ClearTerrainPreview()
  end
  if bSkippedDLC then
    if nOld ~= nil then
      Job_ApplyDelete(_tOld, true) -- the new version cannot be shown here; the old one is gone all the same
    end
    return
  end
  if bCommitted and nOld ~= nil then
    Guard.ForgetGroup(nOld, _tOld)
    Count("applied group delete")
    Bridge.Log("build sync: group " .. tostring(nOld) .. " replaced in one change")
  end
  if bCommitted == nil or (bCommitted and bViaEditor) then
    return -- retry later, or the editor route already counted and logged it
  elseif bCommitted then
    Count("applied group")
    Bridge.Log("build sync: remote place applied from " .. tostring(_sFile) .. " at " .. _tData.x .. "," ..
      _tData.y .. "," .. _tData.z)
  else
    s.tFail = {sWhy = "building"}
    Bridge.Log("build sync: remote placement not applied (load failed or rejected by the undo system)")
  end
end

-- A premade (game database) blueprint, sent as its ID + final transform. Loaded from the same database file
-- vanilla loads (BlueprintPlacementMode.CreateNew), so the copy carries everything the original does: habitat,
-- roof net, decoration, water and the terrain sink/paint/deform. The file path comes from the local database,
-- never from the packet (CLAUDE.md rule 8).
-- ponytail: a partner without the blueprint's DLC gets nothing for it (logged); fall back to per-group sends if needed.
local Job_ApplyPremade = function(_tData)
  local nID = type(_tData.id) == "number" and math.tointeger(_tData.id) or nil
  for _, k in ipairs({"x", "y", "z", "yaw", "pitch", "roll"}) do
    if type(_tData[k]) ~= "number" or not IsFinite(_tData[k]) then
      nID = nil
    end
  end
  local bOk, Mode = pcall(require, "Editors.Blueprint.BlueprintPlacementMode")
  local sPath = nil
  if nID ~= nil and nID > 0 and bOk and type(Mode) == "table" then
    local bFound, sFound = pcall(Mode._GetBlueprintFileFromDatabase, nil, nID)
    sPath = bFound and type(sFound) == "string" and sFound ~= "" and sFound or nil
  end
  if sPath == nil then
    if nID ~= nil and nID > 0 then
      Guard.LogSkippedDLC("premade:" .. tostring(nID))
    end
    Bridge.Log("build sync: premade blueprint " .. tostring(_tData.id) .. " not in the local database (DLC?), not placed")
    return
  end
  local nPack = Guard.GetBlueprintRequiredDLC(nID)
  if nPack ~= 0 and not Guard.IsDLCMaskOwned(nPack) then
    Guard.LogSkippedDLC("premade:" .. nID)
    return
  end
  -- The player's own premade window must not be taken over: its walls, ground and water would be sent as edits of
  -- their own and the premade's Ctrl+Z would split (BLD-19). Wait at most c_nPremadeCap for it to close.
  if not s.bPremadeRemote and s.nClock < s.nPremadeUntil then
    Bridge.Log("build sync: remote premade " .. nID .. " waits for the own premade window to close")
    while not s.bPremadeRemote and s.nClock < s.nPremadeUntil do
      coroutine.yield()
    end
  end
  BuildSync.KeepOtherPremade()
  s.bPremadeRemote = true
  s.nPremadeID = nID
  NoteRemote(_tData.x, _tData.y, _tData.z, "place")
  local bSkippedDLC = false
  local ApplyOnce = function(_bFlatten, _bRelaxTerrain)
    return Yielding_ApplyChange("premade", _tData, function(hierarchy)
      PrepareBuildHierarchy(hierarchy, _bRelaxTerrain)
      Breadcrumb("load premade " .. nID .. " " .. sPath)
      if not ParkLoadSaveManager():LoadBlueprintFromFile(sPath) then
        Bridge.Log("build sync: premade blueprint load failed: " .. sPath)
        return false
      end
      if not Guard.WaitBlueprintReady(hierarchy, "premade:" .. nID) then
        return false
      end
      Breadcrumb("add premade to composite")
      local moveObject = hierarchy:CreateCompositeObject({})
      if moveObject == nil then
        return false
      end
      hierarchy:AddBlueprintToCompositeObject(moveObject)
      if not Guard.CheckMoveObjectDLC(moveObject, "premade:" .. nID) then
        bSkippedDLC = true
        return false
      end
      -- Origin & alignment set up exactly as BlueprintPlacementMode.CreateNew does (HabitatGate for habitats,
      -- ItemAligned for scenery), so rotated habitat premades share the sender's pivot/orientation frame (BLD-10).
      local SceneryUtils = require("Editors.Scenery.Utils.SceneryUtils")
      local bUseHabitatGate = false
      pcall(function()
        bUseHabitatGate = moveObject.ContainsHabitatBoundary ~= nil and moveObject:ContainsHabitatBoundary() == true
      end)
      pcall(function()
        local nAlign = (bUseHabitatGate and moveObject.CompositeAlignmentType_HabitatGate) or
          moveObject.CompositeAlignmentType_ItemAligned
        if nAlign ~= nil then
          moveObject:DecayCompositeAlignmentType(nAlign)
        end
      end)
      pcall(SceneryUtils.SetInitialBoundingBoxPlacement, moveObject)
      moveObject:SetCompositeOriginToOBBCentre()
      pcall(function() moveObject:AlignCompositeRotation() end)
      local vPos = Vector3:new(_tData.x / 100, _tData.y / 100, _tData.z / 100)
      local qOr = Quaternion.FromYawPitchRoll(Vector3:new(_tData.yaw, _tData.pitch, _tData.roll))
      moveObject:SetTransform(TransformQ.FromOrPos(qOr, vPos), {})
      -- Uniform blueprint scale in thousandths (BLD-09). Skip SetScale if the loaded blueprint already matches.
      if IsNum(_tData.sc) and _tData.sc ~= 1000 and moveObject.SetScale ~= nil then
        local nScale = math.max(10, math.min(_tData.sc, 100000)) / 1000
        pcall(function()
          local bCurOk, nCur = false, nil
          if moveObject.GetScale ~= nil then
            bCurOk, nCur = pcall(moveObject.GetScale, moveObject)
          end
          if (not bCurOk or type(nCur) ~= "number" or math.abs(nCur - nScale) > 0.001) and
              (moveObject.CanScale == nil or moveObject:CanScale() ~= false) then
            moveObject:SetScale(nScale, {})
          end
        end)
      end
      -- Verify rotated control-box world centre against sender's relative offset (BLD-10).
      if IsNum(_tData.dcx) and IsNum(_tData.dcy) and IsNum(_tData.dcz) then
        local rcx, rcy, rcz = ControlBoxCentre(moveObject)
        if rcx ~= nil then
          local dx = (_tData.x + _tData.dcx) - rcx
          local dy = (_tData.y + _tData.dcy) - rcy
          local dz = (_tData.z + _tData.dcz) - rcz
          local nOff = math.sqrt(dx * dx + dy * dy + dz * dz)
          if nOff > c_nDriftToleranceCm and nOff < c_nMaxExtentCm then
            vPos = Vector3:new((_tData.x + dx) / 100, (_tData.y + dy) / 100, (_tData.z + dz) / 100)
            moveObject:SetTransform(TransformQ.FromOrPos(qOr, vPos), {})
            Bridge.Log(string.format("build sync: premade %d control-box adjusted %d cm before commit", nID, Cm(nOff / 100)))
          end
        end
      end
      s.tPendingNetKey = {x = _tData.x, y = _tData.y, z = _tData.z, bPremade = true}
      OpenPremade(moveObject, _tData.x, _tData.z)
      Breadcrumb("preview, commit premade")
      return true, function()
        pcall(function()
          if hierarchy.SetCanCommitResultModifyVolumes ~= nil then
            hierarchy:SetCanCommitResultModifyVolumes(true)
          end
        end)
        -- Re-apply transform AFTER PreviewChangeList (matches SingleFeatureUndoablePlacementModeBase._Preview):
        -- terrain-modifying aviary premades (HAB_Afri_Avian_L, ID 11104) fail with bTerrainEditFailed unless
        -- SetTransform updates the live preview before commit validation (BLD-11).
        moveObject:SetTransform(TransformQ.FromOrPos(qOr, vPos), {})
        VanillaPlacementCommitStep(hierarchy, moveObject, nil, _bFlatten)
      end, moveObject
    end, _bFlatten)
  end
  local bWantFlatten = _tData.fl ~= 0
  local bCommitted, bViaEditor = ApplyOnce(bWantFlatten, true)
  if bSkippedDLC then
    if bCommitted ~= nil and not bViaEditor then
      ClearTerrainPreview()
    end
    return
  end
  -- Aviary/large habitat premades can fail commit with bTerrainEditFailed on the receiver; immediately fall back
  -- once without terrain flatten so it commits cleanly without flickering 4x (BLD-11).
  if bCommitted == false and s.tLastFailReasons ~= nil and s.tLastFailReasons.bTerrainEditFailed then
    Bridge.Log("build sync: premade blueprint " .. nID .. " hit bTerrainEditFailed, retrying without terrain flatten")
    bCommitted, bViaEditor = ApplyOnce(false, true)
  end
  if bCommitted and s.tPremadeBox ~= nil then
    s.nPremadeFrom = s.nClock
    s.nPremadeUntil = s.nClock + c_nPremadeQuiet
  end
  -- Not while the player's own tool is open (editor route): its preview is theirs.
  if bCommitted ~= nil and not bViaEditor then
    ClearTerrainPreview()
  end
  if bCommitted == nil or (bCommitted and bViaEditor) then
    return
  elseif bCommitted then
    Count("applied premade")
    Bridge.Log("build sync: remote premade blueprint " .. nID .. " applied at " .. _tData.x .. "," .. _tData.y .. "," .. _tData.z)
  else
    s.tFail = {sWhy = "blueprint"}
    Bridge.Log("build sync: remote premade blueprint " .. nID .. " not applied (load failed or rejected)")
  end
end

-- ---- part edits through the active editor --------------------------------------------------------
-- editMode:RequestUndoOperation(fn, bCheckpoint, fnPostWait) (editors.shared.baseeditmode.lua:155) runs fn(clh)
-- inside the current editor's own coroutine, creating, previewing and committing the change list there.
GetEditMode = function()
  local bOk, mode = pcall(function()
    local BaseEditMode = require("Editors.Shared.BaseEditMode")
    return api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
  end)
  if bOk and type(mode) == "table" and type(mode.RequestUndoOperation) == "function" then
    return mode
  end
  return nil
end

-- Temporarily suspends Career Mode tutorial placement restrictions (editors:GetIsTutorialActive /
-- SetIsTutorialActive) while applying a remote peer's action so valid builds/deletes/fences from a friend
-- are never rejected with bTutorialPlacementInvalid when peers are on slightly different tutorial steps.
local SuspendTutorialRestriction = function()
  local bWas = false
  pcall(function()
    local ed = api.world.GetWorldAPIs().editors
    if ed ~= nil and ed.GetIsTutorialActive ~= nil and ed.SetIsTutorialActive ~= nil then
      if ed:GetIsTutorialActive() == true then
        ed:SetIsTutorialActive(false)
        bWas = true
      end
    end
  end)
  if bWas then
    s.nTutorialSuspended = (s.nTutorialSuspended or 0) + 1
  end
  return bWas
end

local RestoreTutorialRestriction = function(_bWas)
  if not _bWas then
    return
  end
  s.nTutorialSuspended = math.max(0, (s.nTutorialSuspended or 1) - 1)
  if s.nTutorialSuspended == 0 then
    pcall(function()
      local ed = api.world.GetWorldAPIs().editors
      if ed ~= nil and ed.SetIsTutorialActive ~= nil then
        ed:SetIsTutorialActive(true)
      end
    end)
  end
end

-- Not while the engine is still finishing a commit: a remote part handed over right after a 697-part
-- aquarium commit (water still filling) crashed at PlanetZoo2.exe+0x6e75372 (2026-11-27 12:45).
local IdleEditMode = function()
  if IsLocalMoveActive() or Guard.IsLocalBrushActive() then
    return nil
  end
  local mode = GetEditMode()
  local bBusy = select(2, pcall(s.rawUndo.IsBusy)) == true or
    Guard.HasActiveCommitToken() or
    s.nClock - (s.nLastLocalCommit or -1e9) < c_nAfterLocalCommit
  -- PZ2COOP_TEST_EDITOR_BUSY (autotest only): the editor itself must not be faked, its own loops poll it.
  if mode ~= nil and not bBusy and not rawget(global, "PZ2COOP_TEST_EDITOR_BUSY") and not mode:HasRequestedChange() then
    return mode
  end
  return nil
end

local c_tNoteKinds = {part = "place", group = "place", premade = "place", ["part delete"] = "delete", ["group delete"] = "delete"}

-- Hands _fnChange to the active editor, waiting until one exists and is idle; then waits for the commit
-- (or exits promptly if the editor finishes without calling postWait because the commit was refused).
local Yielding_ModeOperation = function(_sWhat, _tData, _fnChange)
  local nStart = s.nClock
  local bLoggedWait = false
  local bGuarded = Bridge.IsApplying()
  local sNote = c_tNoteKinds[_sWhat] or (string.sub(tostring(_sWhat), 1, 5) == "part " and "place" or "other")
  while true do
    local mode = IdleEditMode()
    if mode ~= nil then
      local tState = {bDone = false, bRan = false, bAppliedGuard = false, bTutSuspended = false}
      local bQueued = mode:RequestUndoOperation(function(clh)
        if tState.bGone then
          return -- already handed to the editor that replaced this one
        end
        tState.bRan = true
        tState.bTutSuspended = SuspendTutorialRestriction()
        if not Bridge.IsApplying() then
          Bridge.BeginApply()
          tState.bAppliedGuard = true
        end
        -- Recorded when the change actually runs, so the echo window covers the commit that follows.
        NoteRemote(_tData.x, _tData.y, _tData.z, sNote, _tData.n)
        _fnChange(clh)
      end, true, function()
        NoteRemote(_tData.x, _tData.y, _tData.z, sNote, _tData.n)
        -- PZ2COOP_TEST_KEEP_UNDO: autotest stand-in for the player's own edit (see Yielding_CommitRegion).
        if not rawget(global, "PZ2COOP_TEST_KEEP_UNDO") then
          Guard.ClearUndoHistory()
        end
        tState.bDone = true
        if tState.bAppliedGuard then
          tState.bAppliedGuard = false
          Bridge.EndApply()
        end
        if tState.bTutSuspended then
          tState.bTutSuspended = false
          RestoreTutorialRestriction(true)
        end
        s.nRemoteGraceUntil = s.nClock + c_nRemoteGrace
      end)
      if bQueued then
        Bridge.Log("build sync: " .. _sWhat .. " handed to the active editor")
        local nQueued = s.nClock
        -- On foot, driving or taking photos the active editor is EmptyEditMode, whose Run never performs
        -- requested changes, so the friend's part waited 30 s and was dropped (ANI-04, live 2026-11-29). Drive
        -- that same vanilla request here instead (BaseEditMode.PerformRequestedChange, as TransitionOut does).
        local bEmptyOk, EmptyEditMode = pcall(require, "Editors.Shared.EmptyEditMode")
        if bEmptyOk and type(EmptyEditMode) == "table" and mode.Run == EmptyEditMode.Run then
          Bridge.Log("build sync: " .. _sWhat .. " runs in the idle EmptyEditMode (player is not in an editor)")
          local bPerfOk, sPerfErr = pcall(mode.PerformRequestedChange, mode)
          if not bPerfOk then
            Bridge.Log("build sync: EmptyEditMode PerformRequestedChange skipped during transition: " .. tostring(sPerfErr))
            if tState.bAppliedGuard then
              tState.bAppliedGuard = false
              Bridge.EndApply()
            end
            if tState.bTutSuspended then
              tState.bTutSuspended = false
              RestoreTutorialRestriction(true)
            end
            if bGuarded and not Bridge.IsApplying() then
              Bridge.BeginApply()
            end
            return nil -- retry on next tick once the new editor mode has settled
          end
        end
        local nIdleAfterRun, nGoneFrames = 0, 0
        while not tState.bDone and s.nClock - nQueued < c_nModeOpTimeout do
          if tState.bRan and not mode:HasRequestedChange() then
            nIdleAfterRun = nIdleAfterRun + 1
            if nIdleAfterRun >= 2 then
              break -- editor completed the coroutine without calling postWait (commit refused)
            end
          end
          -- An editor that was replaced never runs its request (first frames of a loaded zoo, plan join_hold).
          if not tState.bRan and GetEditMode() ~= mode then
            nGoneFrames = nGoneFrames + 1
            if nGoneFrames >= c_nEditorGoneFrames then
              tState.bGone = true
              break
            end
          else
            nGoneFrames = 0
          end
          if tState.bRan then
            coroutine.yield()
          else
            YieldOpen()
          end
        end
        if tState.bAppliedGuard then
          tState.bAppliedGuard = false
          Bridge.EndApply()
        end
        if tState.bTutSuspended then
          tState.bTutSuspended = false
          RestoreTutorialRestriction(true)
        end
        if bGuarded and not Bridge.IsApplying() then
          Bridge.BeginApply() -- the change ended the guard; the rest of the job runs under it
        end
        s.nRemoteGraceUntil = s.nClock + c_nRemoteGrace
        if tState.bGone then
          Bridge.Log("build sync: the editor was replaced before it ran " .. _sWhat .. ", handing it over again")
        elseif tState.bDone then
          Count("applied " .. _sWhat)
          Bridge.Log("build sync: remote " .. _sWhat .. " applied, undo history cleared")
        elseif tState.bRan and nIdleAfterRun >= 2 then
          Count("editor refused")
          Bridge.Log("build sync: remote " .. _sWhat .. " refused by the active editor")
        else
          Count("editor timeout")
          Bridge.Log("build sync: remote " .. _sWhat .. " not committed by the editor within " .. c_nModeOpTimeout .. " s")
        end
        if not tState.bGone then
          return tState.bDone
        end
      end
    end
    if not bLoggedWait then
      bLoggedWait = true
      Bridge.Log("build sync: remote " .. _sWhat .. " waits for an idle editor")
    end
    if s.nClock - nStart > c_nEditorWait then
      Bridge.Log("build sync: remote " .. _sWhat .. " not handed over yet, no idle editor for " .. c_nEditorWait .. " s")
      return nil -- never queued, so a caller may safely try again
    end
    YieldOpen()
  end
end

-- Commits a remote change that _fnBuild(hierarchy) fills in; _fnBuild returns false if it could not, else
-- true plus an optional adjust to run once the preview exists. Undo system free: our own change list (drift
-- check). While the player holds a preview (an item in hand), the change goes to their active editor
-- instead: it parks its ghost, runs the change and carries on, the vanilla Ctrl+Z route
-- (editors.scenery.submodeplacement.lua:1119 _DoBeginRequestedChange). Before this, a friend's buildings
-- waited until you put the item down (88 s in the 2026-11-25 test).
-- Returns committed (true/false) and whether the editor ran it; nil = try again later (s.bRetry set).
Yielding_ApplyChange = function(_sWhat, _tData, _fnBuild, _bFlattenOverride)
  -- PZ2COOP_FORCE_EDITOR (autotest only): take the editor route without a live player preview.
  if IsUndoFree() and not IsEditorChangeActive() and not Guard.HasActiveCommitToken() and
      global.rawget(global, "PZ2COOP_FORCE_EDITOR") ~= true then
    local hierarchy = api.world.GetWorldAPIs().editors:CreateUndoOperationsHierarchy()
    local bBuilt, fnAdjust = _fnBuild(hierarchy)
    if not bBuilt then
      return false, false
    end
    return Yielding_Commit(hierarchy, fnAdjust), false
  end
  if IsLocalMoveActive() or Guard.IsLocalBrushActive() then
    s.bRetry = true
    return nil, true
  end
  local bBuilt = false
  local bDone = Yielding_ModeOperation(_sWhat, _tData, function(clh)
    local bOk, fnAdjust, moveObject = _fnBuild(clh)
    bBuilt = bOk == true
    if bBuilt and fnAdjust ~= nil then
      -- No preview step here (the editor previews and commits itself): do the commit-check step now.
      VanillaPlacementCommitStep(clh, moveObject, nil, _bFlattenOverride)
    end
  end)
  if bDone == nil then
    s.bRetry = true
    return nil, true
  end
  return bDone and bBuilt, true
end

-- The setters the info popup uses on the part's edit object (CustomMediaHelper.OnSelect, ModularSceneryInfo_SignText).
-- Only the game's own images are accepted: the engine names one "[CustomTexture:TEX=|<file>|:DIR=|/run/
-- ProvidedCustomTextures/<set>/|]" (retail 2026-11-29). Anything else would let the friend pick a local path (rule 8).
local IsProvidedTextureName = function(_s)
  if type(_s) ~= "string" or #_s > 256 or string.find(_s, "..", 1, true) ~= nil then
    return false
  end
  local sFile, sSet = string.match(_s, "^%[CustomTexture:TEX=|([^|/\\]+)|:DIR=|/run/ProvidedCustomTextures/([^|\\]+)/|%]$")
  return sFile ~= nil and sSet ~= nil and string.match(sSet, "^[%w_%-%./]+$") ~= nil and string.sub(sSet, 1, 1) ~= "/"
end

-- True when the packet carries a texture this client will put on (see IsProvidedTextureName).
local WantsTexture = function(_tData)
  if _tData.tn == nil then
    return false
  end
  if not IsProvidedTextureName(_tData.tn) or type(_tData.ts) ~= "number" or math.tointeger(_tData.ts) == nil then
    Bridge.Log("build sync: custom texture skipped (not one of the game's own images): " .. string.sub(tostring(_tData.tn), 1, 80))
    return false
  end
  return true
end

-- The texture goes on with a second edit of the placed part (the info popup's route): set on a part still being
-- created, it was ignored (live 2026-11-29: "set", yet the copy showed none).
local ApplyPartTexture = function(_moveObject, _tData)
  local cust = api.world.GetWorldAPIs().scenery_customisables
  local bOk, sError = pcall(function()
    cust:SetCustomTextureActive(_moveObject, true)
    cust:SetCustomTexture(_moveObject, math.tointeger(_tData.ts), _tData.tn)
  end)
  Bridge.Log("build sync: custom texture " .. _tData.tn .. (bOk and " set" or (" not set: " .. tostring(sError))))
end

local ApplyPartCustom = function(_moveObject, _tData)
  local tWorldAPIs = api.world.GetWorldAPIs()
  if type(_tData.st) == "string" and #_tData.st <= 256 then
    local bOk, sError = pcall(function()
      tWorldAPIs.scenery_signage:SetTextOnSign(_moveObject, _tData.st)
    end)
    if not bOk then
      Bridge.Log("build sync: sign text not set: " .. tostring(sError))
    end
  end
  if type(_tData.sf) == "string" and #_tData.sf <= 64 and string.match(_tData.sf, "^[%w_%-%. ]+$") ~= nil then
    local bOk, sError = pcall(function()
      tWorldAPIs.scenery_signage:SetFontOnSign(_moveObject, _tData.sf)
    end)
    if not bOk then
      Bridge.Log("build sync: sign font not set: " .. tostring(sError))
    end
  end
  -- Flexicolours (editors.shared.materialflexicolourutils.lua:92: SetColour(tag, bIsPattern, Vector3)).
  if type(_tData.fc) == "table" and _moveObject.SetColour ~= nil then
    local nApplied = 0
    for i = 1, #_tData.fc - 3, 4 do
      if nApplied >= c_nMaxFlexiChannels then
        break
      end
      local sTag = _tData.fc[i]
      local r, g, b = _tData.fc[i + 1], _tData.fc[i + 2], _tData.fc[i + 3]
      if IsSafeFlexiTag(sTag) and IsNum(r) and IsNum(g) and IsNum(b) then
        local vCol = Vector3:new(math.max(0, math.min(1000, r)) / 1000,
          math.max(0, math.min(1000, g)) / 1000, math.max(0, math.min(1000, b)) / 1000)
        local bOk, sError = pcall(function() _moveObject:SetColour(sTag, false, vCol) end)
        if not bOk then
          Bridge.Log("build sync: flexicolour " .. sTag .. " not set: " .. tostring(sError))
        end
        nApplied = nApplied + 1
      end
    end
  end
end

local BuildOnePartInClh = function(_clh, _tData)
  local moveObject = SceneryEditHelper.Yielding_CreateNewPart_Scenery(_clh, _tData.n)
  if moveObject == nil then
    Bridge.Log("[BuildSync] skipped unowned/missing DLC asset part:" .. tostring(_tData.n))
    return false
  end
  if not Guard.CheckMoveObjectDLC(moveObject, "part:" .. tostring(_tData.n)) then
    return false
  end
  local vYpr = Vector3:new((_tData.yaw or 0) / 1000, (_tData.pitch or 0) / 1000, (_tData.roll or 0) / 1000)
  local vPos = Vector3:new(_tData.x / 100, _tData.y / 100, _tData.z / 100)
  moveObject:SetTransform(TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(vYpr), vPos), {})
  -- Scale in thousandths (BLD-01); SetScale(n, {}) as editors.scenery.brushplacement.lua:1023 does.
  if type(_tData.sc) == "number" and IsFinite(_tData.sc) and _tData.sc ~= 1000 then
    moveObject:SetScale(math.max(10, math.min(_tData.sc, 100000)) / 1000, {})
  end
  ApplyPartCustom(moveObject, _tData)
  return true
end

-- Many parts in one change. The vanilla helper waits about a frame for each new part, so 500 took 17 s; these waits run
-- side by side, as the scenery brush requests all its parts at once (editors.scenery.brushplacement.lua:1001).
Guard.Yielding_BuildPartsInClh = function(_clh, _tParts)
  local nTogether = 32
  for nFirst = 1, #_tParts, nTogether do
    local tRunning = {}
    for i = nFirst, math.min(#_tParts, nFirst + nTogether - 1) do
      table.insert(tRunning, coroutine.create(function() BuildOnePartInClh(_clh, _tParts[i]) end))
    end
    while #tRunning > 0 do
      local tWaiting = {}
      for _, co in ipairs(tRunning) do
        local bOk, sError = coroutine.resume(co)
        if not bOk then
          error(sError, 0)
        elseif coroutine.status(co) ~= "dead" then
          table.insert(tWaiting, co)
        end
      end
      tRunning = tWaiting
      if #tRunning > 0 then
        coroutine.yield()
      end
    end
  end
end

-- Only parts the scenery database knows AND whose DLC pack is owned locally can be created by name:
-- CreateNewPart on anything else (Guest_Spawner or unowned DLC assets, BLD-13) crashed the game.
local tPlaceable = {}
local IsPlaceablePart = function(_sName, _nPacketDlc)
  if IsNum(_nPacketDlc) and _nPacketDlc ~= 0 and not Guard.IsDLCMaskOwned(_nPacketDlc) then
    Guard.LogSkippedDLC("part:" .. tostring(_sName))
    return false
  end
  if tPlaceable[_sName] == nil then
    local bOk, bKnown = pcall(function()
      local db = api.database
      local ps = db.GetPreparedStatementInstance("ModularScenery", "GetPartDataPrefab")
      db.BindParameter(ps, 1, _sName)
      db.BindComplete(ps)
      db.Step(ps)
      return db.IsReadyForResult(ps) == true
    end)
    -- A failing query (no database here) leaves the part to the editor as before; only a clear "unknown" skips.
    tPlaceable[_sName] = not bOk or bKnown
  end
  if not tPlaceable[_sName] then
    Count("rejected part")
    Bridge.Log("build sync: WARNING remote part " .. tostring(_sName) .. " is not a placeable scenery part, skipped")
    return false
  end
  local nPack = Guard.GetPartContentPack(_sName)
  if nPack ~= 0 and not Guard.IsDLCMaskOwned(nPack) then
    Guard.LogSkippedDLC("part:" .. tostring(_sName))
    return false
  end
  return true
end

-- A part is re-created by name, as the asset showroom spawns scenery
-- (managers.assetsshowroomdebugmanager.lua: Yielding_CreateNewPart_Scenery + SetTransform).
local Job_ApplyPlacePart = function(_tData)
  if not IsPlaceablePart(_tData.n, _tData.dlc) then
    return
  end
  local bDone = Yielding_ModeOperation("part " .. tostring(_tData.n), _tData, function(clh)
    BuildOnePartInClh(clh, _tData)
  end)
  if bDone == nil then
    s.bRetry = true
  elseif not bDone then
    s.tFail = {sWhy = "object"}
  end
  if not bDone or not WantsTexture(_tData) then
    return
  end
  local obj = FindNear({k = "p", n = _tData.n, x = _tData.x, y = _tData.y, z = _tData.z, r = c_nSearchRadiusMm})
  if obj == nil then
    Bridge.Log("build sync: placed part " .. tostring(_tData.n) .. " not found for its texture")
    return
  end
  Yielding_ModeOperation("part texture", _tData, function(clh)
    ApplyPartTexture(SceneryEditHelper.Yielding_EditExistingPart_Scenery(clh, PartIDOf(obj)), _tData)
  end)
end

-- Places a batch of loose parts in one editor RequestUndoOperation; falls back 1-by-1 if refused (Task 5.2).
local Job_ApplyPlacePartBatch
Job_ApplyPlacePartBatch = function(_tParts, _bReplay)
  local tTodo = {}
  local tIndex = _bReplay and Guard.IndexParts() or nil
  for _, tP in ipairs(_tParts) do
    if type(tP) == "table" and type(tP.n) == "string" and IsNum(tP.x) and IsNum(tP.y) and IsNum(tP.z) and
        IsPlaceablePart(tP.n, tP.dlc) then
      if not (_bReplay and IsAlreadyThere({bReplay = true}, tP, tIndex)) then
        table.insert(tTodo, tP)
      end
    end
  end
  if #tTodo == 0 then
    return
  end
  if #tTodo == 1 then
    Job_ApplyPlacePart(tTodo[1])
    return
  end
  local tFirst = tTodo[1]
  local bDone = Yielding_ModeOperation("part batch (" .. #tTodo .. ")", tFirst, function(clh)
    for _, tP in ipairs(tTodo) do
      NoteRemote(tP.x, tP.y, tP.z, "place", tP.n)
    end
    Guard.Yielding_BuildPartsInClh(clh, tTodo)
  end)
  if bDone == nil then
    s.bRetry = true
    return
  end
  if not bDone then
    if #tTodo > c_nPartFallbackChunk then
      Bridge.Log("build sync: part batch (" .. #tTodo .. ") refused, splitting into " .. c_nPartFallbackChunk .. "-part chunks")
      for nEnd = #tTodo, 1, -c_nPartFallbackChunk do
        local nStart = math.max(1, nEnd - c_nPartFallbackChunk + 1)
        local tSub = {}
        local tSubArea = nil
        for i = nStart, nEnd do
          table.insert(tSub, tTodo[i])
          tSubArea = UnionArea(tSubArea, DeleteArea(tTodo[i]))
        end
        QueueRemote(function() Job_ApplyPlacePartBatch(tSub, _bReplay) end, false, true, tSubArea, true, true)
      end
      return
    end
    Bridge.Log("build sync: part batch (" .. #tTodo .. ") refused, falling back 1-by-1")
    for i = #tTodo, 1, -1 do
      local tP = tTodo[i]
      QueueRemote(function()
        if not IsAlreadyThere({bReplay = true}, tP) then
          Job_ApplyPlacePart(tP)
        end
      end, false, true, DeleteArea(tP), true, true)
    end
    return
  end
  for _, tP in ipairs(tTodo) do
    NoteRemote(tP.x, tP.y, tP.z, "place", tP.n)
    if WantsTexture(tP) then
      local obj = FindNear({k = "p", n = tP.n, x = tP.x, y = tP.y, z = tP.z, r = c_nSearchRadiusMm})
      if obj ~= nil then
        Yielding_ModeOperation("part texture", tP, function(clh)
          ApplyPartTexture(SceneryEditHelper.Yielding_EditExistingPart_Scenery(clh, PartIDOf(obj)), tP)
        end)
      end
    end
  end
end

-- Discovers pre-existing scenery parts or building groups near (_xCm, _yCm, _zCm) via spatial:SphereQuery
-- (same flag set + parent walk as editors.demolish.demolisheditmode.lua:888-960) so deleting objects that
-- were loaded from the baseline save (and thus absent from s.tSeen) works reliably across peers.
local SceneryFlags = function(_spatial)
  local nFlags = 0
  for _, sFlag in ipairs({
    "Flag_Scenery", "Flag_NonStaticScenery", "Flag_BulldozeNature", "Flag_Facility", "Flag_Exhibit",
    "Flag_PathExtra", "Flag_Enrichment", "Flag_StaticEnrichment", "Flag_Bedding", "Flag_BulldozeHabitatObjects",
  }) do
    local nBit = _spatial[sFlag]
    if type(nBit) == "number" then
      nFlags = nFlags | nBit
    end
  end
  return nFlags
end

-- The transform parent of an entity, nil for one that is gone. The game's GetParent has no check for that and crashes
-- (CRS-01, PlanetZoo2.exe+0x21F0F6), past any pcall; a query result can hold such entities while a delete runs.
BuildSync.ParentOf = function(_nEntity)
  local tr = api.world.GetWorldAPIs().transform
  if _nEntity == nil or tr == nil or tr.GetParent == nil or (tr.HasTransform ~= nil and tr:HasTransform(_nEntity) ~= true) then
    return nil
  end
  return tr:GetParent(_nEntity)
end

local AddSpatialCandidates = function(_tCandidates, _bPart, _xCm, _yCm, _zCm, _nRadiusCm)
  local tWorld = api.world.GetWorldAPIs()
  local spatial = tWorld.spatial
  local puppets = tWorld.scenery_puppets
  if spatial == nil or spatial.SphereQuery == nil or puppets == nil or puppets.EntityIDToPlacementID == nil then
    return
  end
  local nFlags = SceneryFlags(spatial)
  if nFlags == 0 then
    return
  end
  local nRadiusM = math.max((_nRadiusCm or 25) / 100 + 1.5, 2.5)
  local vPos = Vector3:new(_xCm / 100, _yCm / 100, _zCm / 100)
  local bOk, tHits = pcall(spatial.SphereQuery, spatial, vPos, nRadiusM, nFlags, 0, 128)
  if not bOk or type(tHits) ~= "table" then
    return
  end
  local pih = tWorld.PlayerInteractionHandler
  local tr = tWorld.transform
  local tChecked = {}
  local TryEntity = function(_nEntityID)
    if _nEntityID == nil or tChecked[_nEntityID] then
      return
    end
    tChecked[_nEntityID] = true
    local bP, nPartID = pcall(puppets.EntityIDToPlacementID, puppets, _nEntityID)
    if bP and type(nPartID) == "number" then
      if _bPart then
        _tCandidates["p" .. nPartID] = true
      else
        local nGroupID = GroupOf(nPartID)
        if nGroupID ~= nil then
          _tCandidates[nGroupID] = true
        end
      end
    end
  end
  for _, nHit in ipairs(tHits) do
    TryEntity(nHit)
    local nCur = nHit
    for _ = 1, 4 do
      if nCur == nil then
        break
      end
      local nNext = nil
      pcall(function()
        if pih ~= nil and pih.HasParentEntityID ~= nil and pih:HasParentEntityID(nCur) then
          nNext = pih:GetParentID(nCur)
        else
          nNext = BuildSync.ParentOf(nCur)
        end
      end)
      if nNext == nil or nNext == nCur then
        break
      end
      TryEntity(nNext)
      nCur = nNext
    end
  end
end

-- Buildings and loose parts around a point (DriftSync): {sName ("" = building), x, y, z (cm)}, bTruncated. Yields.
local c_nListMaxHits, c_nListPerFrame = 4096, 12 -- 60 cost about 24 ms a frame (live 2026-12-01)
local Yielding_ListNear = function(_xCm, _yCm, _zCm, _nRadiusCm)
  local tOut, tSeen = {}, {}
  local tWorld = api.world.GetWorldAPIs()
  local spatial, puppets = tWorld.spatial, tWorld.scenery_puppets
  if spatial == nil or puppets == nil or puppets.EntityIDToPlacementID == nil then
    return tOut, false
  end
  local bOk, tHits = pcall(spatial.SphereQuery, spatial, Vector3:new(_xCm / 100, _yCm / 100, _zCm / 100), _nRadiusCm / 100,
    SceneryFlags(spatial), 0, c_nListMaxHits)
  local tList = bOk and type(tHits) == "table" and tHits or {}
  -- Truncated spatial queries return arbitrary subsets on Host vs Guest (441-515 false-positive diffs/cell, PERF-01).
  if #tList >= c_nListMaxHits then
    return tOut, true
  end
  for i, nHit in ipairs(tList) do
    local bP, nPartID = pcall(puppets.EntityIDToPlacementID, puppets, nHit)
    if not (bP and type(nPartID) == "number") then
      local bParent, nParent = pcall(BuildSync.ParentOf, nHit)
      bP, nPartID = pcall(puppets.EntityIDToPlacementID, puppets, bParent and nParent or nHit)
    end
    if bP and type(nPartID) == "number" then
      local obj = GroupOf(nPartID) or ("p" .. nPartID)
      if not tSeen[obj] then
        tSeen[obj] = true
        local tKey = KeyOf(obj)
        if tKey ~= nil then
          table.insert(tOut, {sName = tKey.sName or "", x = tKey.x, y = tKey.y, z = tKey.z})
        end
      end
    end
    if i % c_nListPerFrame == 0 then
      coroutine.yield()
    end
  end
  return tOut, false
end

-- A group delete names the sender's box size and member count (SendDelete). Only a group of that size and count is
-- the one meant: the nearest group by centre alone was another building's (play test 2026-12-04: the friend's
-- edited house was re-placed beside the original, a duplicate). Packets without them (older senders) match any group.
local GroupFits = function(_tKey, _tData)
  for _, sAxis in ipairs({"ex", "ey", "ez"}) do
    if IsNum(_tData[sAxis]) and IsNum(_tKey[sAxis]) and math.abs(_tKey[sAxis] - _tData[sAxis]) > c_nGroupFitCm then
      return false
    end
  end
  return not (IsNum(_tData.m) and _tKey.nMembers ~= nil and _tKey.nMembers ~= _tData.m)
end

-- Candidates: objects seen this session + sender's ID hint + spatial query for pre-existing save objects;
-- the spatial key (and, for parts, the resource name) always decides (CLAUDE.md rule 3).
-- Second result: how many matched. _bAll: also look for objects of the save when a known one matched.
-- _tExclude (optional): objects already taken by other edits of the same batch.
-- Every known part by 1 m square, for a change of many parts: looking at all of them for each part froze the game
-- (500 undone parts: 7 s for the friend). Only valid until the next yield.
Guard.IndexParts = function()
  local tIndex = {}
  for obj in pairs(s.tSeen) do
    local tKey = IsPart(obj) and KeyOf(obj) or nil
    if tKey ~= nil then
      local tAt = s.tNetKey[obj] or tKey
      local sCell = math.floor(tAt.x / 100) .. ":" .. math.floor(tAt.z / 100)
      tIndex[sCell] = tIndex[sCell] or {}
      table.insert(tIndex[sCell], obj)
    end
  end
  return tIndex
end

FindNear = function(_tData, _bAll, _tExclude, _tIndex)
  local bPart = _tData.k == "p"
  local nRadiusCm = (_tData.r or c_nSearchRadiusMm) / 10
  local tCandidates = {}
  if _tIndex ~= nil and bPart and nRadiusCm <= 1000 then
    for cx = math.floor((_tData.x - nRadiusCm) / 100), math.floor((_tData.x + nRadiusCm) / 100) do
      for cz = math.floor((_tData.z - nRadiusCm) / 100), math.floor((_tData.z + nRadiusCm) / 100) do
        for _, obj in ipairs(_tIndex[cx .. ":" .. cz] or {}) do
          tCandidates[obj] = true
        end
      end
    end
  else
    for obj in pairs(s.tSeen) do
      if IsPart(obj) == bPart then
        tCandidates[obj] = true
      end
    end
  end
  if type(_tData.h) == "number" and _tData.h > 0 then
    tCandidates[bPart and ("p" .. _tData.h) or _tData.h] = true
  end
  local SearchCandidates = function()
    local bestObj, nBestDist, nFound = nil, nil, 0
    for obj in pairs(tCandidates) do
      local tKey = KeyOf(obj)
      if tKey ~= nil and not (_tExclude ~= nil and _tExclude[obj]) and
          (bPart and tKey.sName == _tData.n or not bPart and GroupFits(tKey, _tData)) then
        local tMatch = s.tNetKey[obj] or tKey
        local nDist = DistCm(tMatch, _tData.x, _tData.y, _tData.z)
        if nDist <= nRadiusCm then
          nFound = nFound + 1
          if nBestDist == nil or nDist < nBestDist then
            bestObj, nBestDist = obj, nDist
          end
        end
      end
    end
    return bestObj, nFound
  end
  local bestObj, nFound = SearchCandidates()
  if bestObj == nil or _bAll then
    AddSpatialCandidates(tCandidates, bPart, _tData.x, _tData.y, _tData.z, nRadiusCm)
    bestObj, nFound = SearchCandidates()
  end
  return bestObj, nFound
end

-- A delete found nothing at its place. "gone": it was deleted here moments ago. Else the one object of that kind a
-- little further off (a copy that landed beside its target), or nil: this zoo does not match the sender's.
local FindDrifted = function(_tData, _tIndex)
  for _, t in ipairs(s.tGone) do
    if DistCm(t, _tData.x, _tData.y, _tData.z) <= c_nDriftSearchMm / 10 and
        (t.sName == nil or _tData.n == nil or t.sName == _tData.n) then
      return "gone"
    end
  end
  local obj, nFound = FindNear({k = _tData.k, n = _tData.n, x = _tData.x, y = _tData.y, z = _tData.z, r = c_nDriftSearchMm,
    ex = _tData.ex, ey = _tData.ey, ez = _tData.ez, m = _tData.m}, true, nil, _tIndex)
  return nFound == 1 and obj or nil
end

-- Edits received while the host's zoo was loading (Bridge bReplay): the save may already hold the object. Also a retry:
-- the editor may have placed it after all.
IsAlreadyThere = function(_tMsg, _tData, _tIndex)
  if (_tMsg.bReplay ~= true and not IsRetry()) or not IsNum(_tData.x) or not IsNum(_tData.y) or not IsNum(_tData.z) then
    return false
  end
  local obj = FindNear({k = _tData.k, n = _tData.n, x = _tData.x, y = _tData.y, z = _tData.z, r = c_nSameSpotMm},
    nil, nil, _tIndex)
  if obj == nil then
    return false
  end
  local tFound = KeyOf(obj)
  if _tData.k == "p" and IsNum(_tData.sc) and tFound ~= nil and tFound.sc ~= _tData.sc then
    return false
  end
  Count("already there")
  Bridge.Log("build sync: " .. Label(obj, tFound) .. " is already in the loaded zoo, not placed again")
  return true
end

-- _bMayMiss: the object may rightly be absent (a replayed edit, an own undo).
Job_ApplyDelete = function(_tData, _bMayMiss)
  NoteRemote(_tData.x, _tData.y, _tData.z, "delete", _tData.k == "p" and _tData.n or nil)
  local obj = FindNear(_tData)
  if obj == nil then
    Bridge.Log("build sync: remote delete found no " .. (_tData.k == "p" and ("part " .. tostring(_tData.n)) or "group") ..
      " near " .. _tData.x .. "," .. _tData.y .. "," .. _tData.z)
    obj = FindDrifted(_tData)
    if obj == "gone" or (obj == nil and (_bMayMiss or IsRetry())) then
      Count("already gone")
      return
    elseif obj == nil then
      s.tFail = {sWhy = "removal", bFinal = true}
      return
    end
    Bridge.Log("build sync: deleting " .. Label(obj, KeyOf(obj)) .. " beside that place instead")
  end
  Guard.EmptyCars({obj})
  local tWorldAPIs = api.world.GetWorldAPIs()
  if IsPart(obj) then
    -- components.ui.exhibitinfopopup.lua:1818, through the active editor like a popup.
    -- Re-verify PlacementPartExists inside the editor callback (BLD-14): concurrent local deletes can remove the
    -- part between FindNear and the frame the editor actually executes RequestUndoOperation.
    local bAlreadyGone = false
    local bDone = Yielding_ModeOperation("part delete", _tData, function(clh)
      local nPartID = PartIDOf(obj)
      if not Guard.IsPartStillAlive(tWorldAPIs, nPartID) then
        bAlreadyGone = true
        return
      end
      local composite = clh:CreateCompositeObject({})
      SceneryEditHelper.NonYielding_AddPartToDestroyIntoCompositeObject(clh, composite, nPartID)
      SceneryEditHelper.Yielding_DestroyCompositeContents(tWorldAPIs, clh, composite)
    end)
    -- Forgotten here: a remote-only settle no longer re-keys seen objects, and a stale key would send this
    -- delete back at the player's next own commit.
    if bDone or bAlreadyGone then
      if bAlreadyGone and not bDone then
        Count("already gone")
      end
      NoteGone(_tData, _tData.n)
      s.tKnown[obj] = nil
      s.tSeen[obj] = nil
      s.tLive[obj] = nil
      s.tNetKey[obj] = nil
    elseif bDone == nil then
      s.bRetry = true
    else
      s.tFail = {sWhy = "removal"}
    end
    return
  end
  Breadcrumb("delete " .. Label(obj, KeyOf(obj)))
  local bDeleted, bViaEditor = Yielding_ApplyChange("group delete", _tData, function(hierarchy)
    return Guard.DestroyGroupIn(hierarchy, obj)
  end)
  if bDeleted == nil then
    return
  elseif not bDeleted then
    s.tFail = {sWhy = "removal"}
    return
  end
  Guard.ForgetGroup(obj, _tData)
  if bViaEditor then
    return -- the editor route already counted and logged it
  end
  Count("applied group delete")
  Bridge.Log("build sync: remote delete applied to " .. Label(obj))
end

-- Deletes a batch of loose parts in one editor RequestUndoOperation; falls back 1-by-1 if refused (Task 5.2).
local Job_ApplyDeletePartBatch
Job_ApplyDeletePartBatch = function(_tParts, _bReplay)
  local tTargets = {}
  local tMisses = {}
  -- Each part once: deletes of stacked parts at one spot all found the same nearest part, and a destroy composite
  -- holding a part twice never finishes its preview (the editor stays "previewing a change" until the 30 s
  -- timeout; probe build_water 2026-12-06: ids=655,652,651,653,654,655 unique=5).
  local tTaken = {}
  local tIndex = Guard.IndexParts()
  for _, tP in ipairs(_tParts) do
    if type(tP) == "table" and IsNum(tP.x) and IsNum(tP.y) and IsNum(tP.z) then
      NoteRemote(tP.x, tP.y, tP.z, "delete", tP.n)
      local obj = FindNear(tP, nil, tTaken, tIndex)
      if obj == nil then
        local alt = FindDrifted(tP, tIndex)
        if alt ~= "gone" and alt ~= nil and not tTaken[alt] then
          obj = alt
        elseif alt == nil and not (_bReplay or IsRetry()) then
          table.insert(tMisses, tP)
        end
      end
      if obj ~= nil and IsPart(obj) then
        tTaken[obj] = true
        table.insert(tTargets, {obj = obj, tData = tP})
      end
    end
  end
  if #tTargets == 0 then
    if #tMisses > 0 then
      s.tFail = {sWhy = "removal", bFinal = true}
    else
      Count("already gone")
    end
    return
  end
  if #tTargets == 1 then
    Job_ApplyDelete(tTargets[1].tData, _bReplay)
    return
  end
  local tObjs = {}
  for _, tT in ipairs(tTargets) do
    table.insert(tObjs, tT.obj)
  end
  Guard.EmptyCars(tObjs)
  local tWorldAPIs = api.world.GetWorldAPIs()
  local nAddedLive = 0
  local bDone = Yielding_ModeOperation("part delete batch (" .. #tTargets .. ")", tTargets[1].tData, function(clh)
    local composite = clh:CreateCompositeObject({})
    nAddedLive = 0
    for _, tT in ipairs(tTargets) do
      local nPartID = PartIDOf(tT.obj)
      if Guard.IsPartStillAlive(tWorldAPIs, nPartID) then
        SceneryEditHelper.NonYielding_AddPartToDestroyIntoCompositeObject(clh, composite, nPartID)
        nAddedLive = nAddedLive + 1
      end
    end
    if nAddedLive > 0 then
      SceneryEditHelper.Yielding_DestroyCompositeContents(tWorldAPIs, clh, composite)
    end
  end)
  if bDone == nil then
    s.bRetry = true
    return
  end
  if bDone or nAddedLive == 0 then
    if nAddedLive == 0 and not bDone then
      Count("already gone")
    end
    for _, tT in ipairs(tTargets) do
      NoteGone(tT.tData, tT.tData.n)
      s.tKnown[tT.obj] = nil
      s.tSeen[tT.obj] = nil
      s.tLive[tT.obj] = nil
      s.tNetKey[tT.obj] = nil
    end
    if #tMisses > 0 then
      s.tFail = {sWhy = "removal", bFinal = true}
    end
  else
    if #tTargets > c_nPartFallbackChunk then
      Bridge.Log("build sync: part delete batch (" .. #tTargets .. ") refused, splitting into " .. c_nPartFallbackChunk .. "-part chunks")
      for nEnd = #tTargets, 1, -c_nPartFallbackChunk do
        local nStart = math.max(1, nEnd - c_nPartFallbackChunk + 1)
        local tSub = {}
        local tSubArea = nil
        for i = nStart, nEnd do
          table.insert(tSub, tTargets[i].tData)
          tSubArea = UnionArea(tSubArea, DeleteArea(tTargets[i].tData))
        end
        QueueRemote(function() Job_ApplyDeletePartBatch(tSub, _bReplay) end, false, true, tSubArea, true, true)
      end
      return
    end
    Bridge.Log("build sync: part delete batch (" .. #tTargets .. ") refused, falling back 1-by-1")
    for i = #tTargets, 1, -1 do
      local tP = tTargets[i].tData
      QueueRemote(function() Job_ApplyDelete(tP, _bReplay) end, false, true, DeleteArea(tP), true, true)
    end
  end
end

-- Transform-only translation move for an existing building group (vanilla MultiFeatureMoveMode recipe:
-- CreateBuildingPartSet + Yielding_AddSelectionToCompositeObject + SetTransform). Avoids deleting and
-- re-uploading a multi-hundred-piece blueprint when a group is simply moved.
local Job_ApplyGroupMove = function(_tData)
  if not (IsNum(_tData.x) and IsNum(_tData.y) and IsNum(_tData.z) and
      IsNum(_tData.nx) and IsNum(_tData.ny) and IsNum(_tData.nz)) then
    return
  end
  NoteRemote(_tData.x, _tData.y, _tData.z, "delete")
  NoteRemote(_tData.nx, _tData.ny, _tData.nz, "place")
  local obj = FindNear({h = _tData.h, x = _tData.x, y = _tData.y, z = _tData.z, r = _tData.r or c_nSearchRadiusMm})
  if obj == nil or IsPart(obj) then
    -- Already at destination (e.g., replay after join)?
    local atDest = FindNear({h = _tData.h, x = _tData.nx, y = _tData.ny, z = _tData.nz, r = c_nSameSpotMm})
    if atDest ~= nil and not IsPart(atDest) then
      Count("already there")
      return
    end
    Bridge.Log("build sync: remote group move found no group near " .. _tData.x .. "," .. _tData.y .. "," .. _tData.z)
    s.tFail = {sWhy = "moved building"}
    return
  end
  local tWorldAPIs = api.world.GetWorldAPIs()
  local tCurKey = KeyOf(obj)
  if tCurKey == nil then
    s.tFail = {sWhy = "moved building"}
    return
  end
  local dx, dy, dz = (_tData.nx - tCurKey.x) / 100, (_tData.ny - tCurKey.y) / 100, (_tData.nz - tCurKey.z) / 100
  local tTarget = {x = _tData.nx, y = _tData.ny, z = _tData.nz, ex = _tData.ex, ez = _tData.ez}
  Guard.EmptyCars({obj})
  Breadcrumb("move group " .. Label(obj, tCurKey))
  local bCommitted, bViaEditor = Yielding_ApplyChange("group move", tTarget, function(hierarchy)
    PrepareBuildHierarchy(hierarchy)
    local sc = tWorldAPIs.scenery
    if sc == nil or sc.CreateBuildingPartSet == nil or SceneryEditHelper.Yielding_AddSelectionToCompositeObject == nil then
      return false
    end
    local partSet = sc:CreateBuildingPartSet()
    local bAddOk = pcall(partSet.Add, partSet, obj)
    if not bAddOk or (partSet.Count ~= nil and partSet:Count() == 0) then
      return false
    end
    local composite = hierarchy:CreateCompositeObject({})
    SceneryEditHelper.Yielding_AddSelectionToCompositeObject(hierarchy, composite, partSet)
    composite:SetCompositeOriginToOBBCentre()
    local bGotPos, vCur = pcall(function() return composite:GetPosition() end)
    local vNext = (bGotPos and vCur ~= nil)
      and Vector3:new(vCur:GetX() + dx, vCur:GetY() + dy, vCur:GetZ() + dz)
      or Vector3:new(_tData.nx / 100, _tData.ny / 100, _tData.nz / 100)
    composite:SetTransform(TransformQ.Identity:WithPos(vNext), {})
    if IsNum(_tData.sc) and _tData.sc ~= 1000 and composite.SetScale ~= nil then
      local nScale = math.max(10, math.min(_tData.sc, 100000)) / 1000
      pcall(function()
        if composite.CanScale == nil or composite:CanScale() ~= false then
          composite:SetScale(nScale, {})
        end
      end)
    end
    s.tPendingNetKey = {x = _tData.nx, y = _tData.ny, z = _tData.nz}
    local fnDrift = MakeDriftAdjust(composite, tTarget)
    return true, function()
      fnDrift()
      VanillaPlacementCommitStep(hierarchy, composite)
    end, composite
  end)
  if bCommitted ~= nil and not bViaEditor then
    ClearTerrainPreview()
  end
  if bCommitted == nil then
    return
  elseif bCommitted then
    local tAfter = KeyOf(obj)
    s.tKnown[obj] = tAfter
    s.tSeen[obj] = true
    s.tLive[obj] = tAfter ~= nil or nil
    s.tNetKey[obj] = {x = _tData.nx, y = _tData.ny, z = _tData.nz}
    if not bViaEditor then
      Count("applied group move")
      Bridge.Log("build sync: remote group move applied to " .. Label(obj, tAfter))
    end
  else
    s.tFail = {sWhy = "moved building"}
    Bridge.Log("build sync: remote group move refused for " .. Label(obj, tCurKey))
  end
end

-- The engine has ONE loaded-blueprint slot (IsLoadedBlueprintReadyForEditing takes no argument) and the
-- blueprint tool reloads it for every ghost in hand (editors.blueprint.blueprintplacementmode.lua CreateNew).
-- Loading a remote blueprint while that tool is open crashed the game (diag.log 2026-11-12 07:57), so remote
-- placements wait until every blueprint tool instance has shut down.
-- ponytail: a friend's builds appear only once you leave the blueprint tool; needs a slot-free load path to fix.
local HookBlueprintMode = function()
  local bOk, Mode = pcall(require, "Editors.Blueprint.BlueprintPlacementMode")
  if not bOk or type(Mode) ~= "table" or rawget(Mode, "__PZ2CoopHooked") ~= nil then
    return
  end
  local fnInit, fnShutdown = rawget(Mode, "Init"), rawget(Mode, "Shutdown")
  if type(fnInit) ~= "function" or type(fnShutdown) ~= "function" then
    return
  end
  rawset(Mode, "__PZ2CoopHooked", true)
  rawset(Mode, "Init", function(self, ...)
    s.tBlueprintModes[self] = true
    return fnInit(self, ...)
  end)
  rawset(Mode, "Shutdown", function(self, ...)
    s.tBlueprintModes[self] = nil
    return fnShutdown(self, ...)
  end)
  -- Premade (game database) blueprints are sent whole: ID + the transform vanilla commits with.
  local fnTry, fnFailed, fnPlaced = rawget(Mode, "OnTryCommitCheck"), rawget(Mode, "OnFailedCommit"),
    rawget(Mode, "FeaturePlaced")
  if type(fnTry) == "function" and type(fnFailed) == "function" and type(fnPlaced) == "function" then
    rawset(Mode, "OnTryCommitCheck", function(self, cMoveObject, ...)
      local bOk, sErr = pcall(BuildSync.NotePremadeCommit, self.tGameBlueprint, cMoveObject)
      if not bOk then
        Bridge.Log("build sync: premade capture error: " .. tostring(sErr))
      end
      return fnTry(self, cMoveObject, ...)
    end)
    rawset(Mode, "OnFailedCommit", function(self, ...)
      s.tPremade = nil
      s.nPremadeUntil = -1
      return fnFailed(self, ...)
    end)
    rawset(Mode, "FeaturePlaced", function(self, ...)
      pcall(BuildSync.SendPremade)
      return fnPlaced(self, ...)
    end)
  end
  Bridge.Log("build sync: blueprint tool hook installed")
end

IsBlueprintToolOpen = function()
  return next(s.tBlueprintModes) ~= nil
end

local LogWait = function(_sReason, _bWaiting)
  if _bWaiting and not s.tWaitLogged[_sReason] then
    s.tWaitLogged[_sReason] = true
    Bridge.Log("build sync: remote action waits: " .. _sReason)
  elseif not _bWaiting and s.tWaitLogged[_sReason] then
    s.tWaitLogged[_sReason] = nil
    Bridge.Log("build sync: no longer waiting: " .. _sReason)
  end
end

-- Jobs that can go through the player's editor (bEditorOk: building place/delete) run while the player
-- previews; the rest (paths, fences, terrain, premades) wait until local building/previewing is idle. A job never
-- overtakes a waiting one whose footprint it touches: a delete that ran before its place left the building standing (plan build_queue).
local NextRunnableJob = function()
  local bToolOpen = IsBlueprintToolOpen()
  local bUndoFree = IsUndoFree()
  local bLocalMove = IsLocalMoveActive()
  local bEditorIdle = IdleEditMode() ~= nil
  local bEditor = not bUndoFree and bEditorIdle
  local bCommitPending = Guard.HasActiveCommitToken()
  local bSettlePending = Guard.IsLocalSettlePending()
  local bMoveCooling = s.nClock - s.nLastMove < Guard.nAfterMove
  local bStrokeCooling = s.nClock - s.nLastStroke < Guard.nAfterStroke
  local tWaiting = {}
  for i, tJob in ipairs(s.tJobs) do
    local bDelayed = tJob.nNotBefore ~= nil and s.nClock < tJob.nNotBefore
    local bMoveWait = tJob.bRemote == true and bLocalMove
    if tJob.bRemote then
      LogWait("player is moving objects", bMoveWait)
    end
    -- Build/region edits (not animal/staff events) also wait for the player's own settle/save, a terrain stroke, and
    -- the cooldown after a move preview (the move tool still holds its objects between preview frames).
    if tJob.bRemote and not tJob.bEvent then
      local bSettleWait = Guard.GateWait(tJob, "nSettleSince", bSettlePending, "local commit settle or blueprint save")
      LogWait("local commit settle or blueprint save", bSettleWait)
      local bStrokeWait = Guard.GateWait(tJob, "nStrokeSince", bStrokeCooling, "terrain stroke")
      LogWait("player is painting terrain", bStrokeWait)
      LogWait("move tool settling", bMoveCooling and not bMoveWait)
      bMoveWait = bMoveWait or bMoveCooling or bSettleWait or bStrokeWait
    end
    local bSlotWait = tJob.bSlot and bToolOpen
    local bEditorWait = tJob.bEditorOnly and not bEditorIdle
    if tJob.bEditorOnly then
      LogWait("a part waits for an idle editor", bEditorWait)
    end
    local bPreviewWait = tJob.bPreview and ((not bUndoFree and not (tJob.bEditorOk and bEditor)) or bCommitPending)
    if tJob.bSlot then
      LogWait("blueprint tool is open", bSlotWait)
    end
    if tJob.bPreview then
      LogWait("player is previewing a change", bPreviewWait)
    end
    local bOrderWait = false
    if tJob.tArea ~= nil then
      for _, tArea in ipairs(tWaiting) do
        bOrderWait = bOrderWait or AreasTouch(tJob.tArea, tArea)
      end
    end
    if not bDelayed and not bMoveWait and not bEditorWait and not bSlotWait and not bPreviewWait and not bOrderWait then
      return i
    end
    if tJob.tArea ~= nil then
      table.insert(tWaiting, tJob.tArea)
    end
  end
  return nil
end

-- _nSender: the player whose edit it is (nil: the running job's). _bOwn: an own edit that could not be sent.
local NeedRepair = function(_sWhat, _tArea, _nSender, _bOwn)
  Count("apply failed")
  Bridge.Log("build sync: repair needed: " .. _sWhat .. (_tArea ~= nil and string.format(" in x %.0f..%.0f z %.0f..%.0f m",
    _tArea.x0 / 100, _tArea.x1 / 100, _tArea.z0 / 100, _tArea.z1 / 100) or ""))
  if s.fnOnRepair ~= nil then
    s.fnOnRepair(_sWhat, _nSender or (s.tWorkerJob ~= nil and s.tWorkerJob.nSender or nil), _bOwn, _tArea)
  end
end

-- An own edit whose file could not be saved. _fnAgain(nTry) runs later.
RetrySend = function(_sWhat, _nTry, _fnAgain)
  local nTry = (_nTry or 0) + 1
  if nTry > c_nMaxFails then
    NeedRepair(_sWhat, nil, nil, true)
    return
  end
  table.insert(s.tJobs, {fn = function() _fnAgain(nTry) end, nNotBefore = s.nClock + c_nRetryDelay})
end

IsRetry = function()
  return s.tWorkerJob ~= nil and (s.tWorkerJob.nFails or 0) > 0
end

-- Ends an attempt of a remote job. It goes back to the front (nothing touching its area overtakes it) after a delay in
-- which the others run: without limit while the undo system or the editor is taken, c_nMaxFails times when refused.
local FinishRemote = function(_tJob)
  if not s.bRetry and s.tFail == nil and _tJob.nAt ~= nil then
    local p = s.tPerf
    p.nJobs = p.nJobs + 1
    p.nWait = p.nWait + s.nClock - _tJob.nAt
    p.nMax = math.max(p.nMax, s.nClock - _tJob.nAt)
    p.nRun = p.nRun + s.nClock - (s.nJobStart or s.nClock)
  end
  if s.bRetry then
    _tJob.nRetries = (_tJob.nRetries or 0) + 1
    if _tJob.nRetries == 1 then
      Bridge.Log("build sync: undo system or editor taken, remote action will retry")
    end
    _tJob.nNotBefore = s.nClock + (_tJob.nRetries > 1 and c_nRetryDelay or 0.25)
    table.insert(s.tJobs, 1, _tJob)
  elseif s.tFail ~= nil then
    _tJob.nFails = (_tJob.nFails or 0) + 1
    if s.tFail.bFinal or _tJob.nFails > c_nMaxFails then
      NeedRepair(s.tFail.sWhy, _tJob.tArea, _tJob.nSender)
    else
      Count("apply retry")
      _tJob.nNotBefore = s.nClock + c_nRetryDelay
      table.insert(s.tJobs, 1, _tJob)
    end
  end
  s.bRetry = false
  s.tFail = nil
end

-- A remote edit that waited so long that the DLL gave its file name to a newer one.
local ClaimFile = function(_sFile)
  local tClaim = {}
  if _sFile ~= nil then
    s.tFileOwner[_sFile] = tClaim
  end
  return function()
    if _sFile == nil or s.tFileOwner[_sFile] == tClaim then
      return true
    end
    s.tFail = {sWhy = "edit that waited too long", bFinal = true}
    return false
  end
end

-- Wraps a remote job in the apply guard (CLAUDE.md rule 2) + temporary Career tutorial restriction suspend; see
-- FinishRemote for what happens when it cannot run or fails. _tArea (cm): see NextRunnableJob; nil
-- keeps the job outside the order check. _bFront: runs before everything already queued. _bOpen: no guard around the
-- job and no waiting for the player's preview (loose parts: the editor's own change is guarded).
QueueRemote = function(_fnJob, _bSlot, _bEditorOk, _tArea, _bFront, _bOpen)
  local tJob = {bRemote = true, nAt = s.nClock, bSlot = _bSlot, bPreview = not _bOpen, bEditorOnly = _bOpen, bEditorOk = _bEditorOk == true, tArea = _tArea,
    nSender = s.nRxSender or (s.tWorkerJob ~= nil and s.tWorkerJob.nSender or nil),
    nQ = s.nRxSender ~= nil and s.nRxQ or (s.nRxSender == nil and s.tWorkerJob ~= nil and s.tWorkerJob.nQ or nil)}
  tJob.fn = function()
    s.bRetry = false
    s.tFail = nil
    if _bOpen then
      _fnJob()
    else
      local bTutSuspended = SuspendTutorialRestriction()
      Bridge.BeginApply()
      _fnJob()
      Bridge.EndApply()
      RestoreTutorialRestriction(bTutSuspended)
      s.nRemoteGraceUntil = s.nClock + c_nRemoteGrace
    end
    FinishRemote(tJob)
  end
  table.insert(s.tJobs, _bFront and 1 or #s.tJobs + 1, tJob)
end

-- ---- own undo per player -----------------------------------------------------------------------------
BuildSync.SnapshotGroup = function(_obj)
  if KeyOf(_obj) == nil then
    return
  end
  local tWorldAPIs = api.world.GetWorldAPIs()
  local selection = tWorldAPIs.worldserialisation:CreateSaveSelection()
  tWorldAPIs.scenery:AddGroupToBlueprintSelection(_obj, selection)
  local sFile = NextClipFile()
  local bOk = ParkLoadSaveManager():SaveBlueprintToFile(Bridge.GetPrefix() .. sFile, selection, true)
  if bOk then
    s.tGroupFile[_obj] = sFile
  end
end

-- Performs one op ("place", "delete", or "move" of a part or group) here AND on the partner's side: the
-- packet is what a live edit would send, the local job is the same apply a received packet runs (so the
-- result is never sent back and never journaled).
local PerformOp = function(_op, _sWhat)
  if _op.sKind == "gmove" then
    local bReverse = _sWhat == "unmove"
    local tA = bReverse and _op.tTo or _op.tFrom
    local tB = bReverse and _op.tFrom or _op.tTo
    local tData = {
      k = "gmove", h = 0,
      x = tA.x, y = tA.y, z = tA.z,
      nx = tB.x, ny = tB.y, nz = tB.z,
      ex = tB.ex, ez = tB.ez, r = c_nSearchRadiusMm, mv = _op.mv,
    }
    Bridge.SendPacket(c_nPlaceObject, nil, tData)
    QueueRemote(function() Job_ApplyGroupMove(tData) end, false, true,
      UnionArea(PlaceArea(tA), PlaceArea(tB)))
    return true
  end
  local k = _op.tKey
  if _op.sKind == "part" then
    local tData = PackPartPacket(k, _op.mv)
    if _sWhat == "place" then
      Bridge.SendPacket(c_nPlaceObject, nil, tData)
      QueueRemote(function()
        if not IsAlreadyThere(tData, tData) then
          Job_ApplyPlacePart(tData)
        end
      end, false, true, DeleteArea(tData), false, true)
    else
      tData.r = c_nSearchRadiusMm
      Bridge.SendPacket(c_nDeleteSpatial, nil, tData)
      QueueRemote(function() Job_ApplyDelete(tData, true) end, false, true, DeleteArea(tData), false, true)
    end
    -- Neighbouring parts merge into one change, as received ones do (CRS-01, BLD-22).
    local tQueued = s.tJobs[#s.tJobs]
    tQueued.sPartBatchOp = _sWhat == "place" and "place" or "delete"
    tQueued.tPartData = tData
    tQueued.bPartReplay = true
    return true
  end
  if _sWhat == "place" then
    if _op.sFile == nil then
      return false
    end
    local tData = {x = k.x, y = k.y, z = k.z, ex = k.ex, ez = k.ez, mv = _op.mv}
    Bridge.SendPacket(c_nPlaceObject, _op.sFile, tData)
    local sPath = Bridge.GetPrefix() .. _op.sFile
    QueueRemote(function()
      if not IsAlreadyThere(tData, tData) then
        Job_ApplyPlace(sPath, tData)
      end
    end, true, true, PlaceArea(tData))
  else
    local tData = {h = 0, x = k.x, y = k.y, z = k.z, r = c_nSearchRadiusMm, mv = _op.mv, ex = k.ex, ey = k.ey, ez = k.ez,
      m = k.nMembers}
    Bridge.SendPacket(c_nDeleteSpatial, nil, tData)
    QueueRemote(function() Job_ApplyDelete(tData, true) end, false, true, DeleteArea(tData))
  end
  return true
end

local Opposite = {place = "delete", delete = "place", move = "unmove", unmove = "move"}

-- Returns true if another player edited an overlapping object/area since _tEntry was recorded.
local WasEditedRemotely = function(_tEntry)
  if _tEntry == nil or _tEntry.nRemoteSeq == nil or _tEntry.tArea == nil then
    return false
  end
  for _, tEd in ipairs(s.tRemoteEdits) do
    if tEd.nSeq > _tEntry.nRemoteSeq and tEd.tArea ~= nil and AreasTouch(_tEntry.tArea, tEd.tArea) then
      return true
    end
  end
  return false
end

-- Undo replays the inverse ops newest-first; redo replays the ops in order.
local ReplayEntry = function(_tEntry, _bUndo)
  local nDone, nSkipped = 0, 0
  local nFrom, nTo, nStep = 1, #_tEntry.ops, 1
  if _bUndo then
    nFrom, nTo, nStep = #_tEntry.ops, 1, -1
  end
  for i = nFrom, nTo, nStep do
    local op = _tEntry.ops[i]
    if PerformOp(op, _bUndo and Opposite[op.sWhat] or op.sWhat) then
      nDone = nDone + 1
    else
      nSkipped = nSkipped + 1
    end
  end
  return nDone, nSkipped
end

-- Called instead of the game's undo/redo while co-op is on. Returns true when handled here; false lets the
-- game's own undo run (path/fence edits, whose previous state only the game's undo history holds).
BuildSync.HandleUndoRedo = function(_bUndo)
  FlushOutPartPlaces()
  -- If a path or scenery-set path edit just settled and is still waiting in RegionSync's accumulator,
  -- flush it immediately and chain this Ctrl+Z right behind its capture job so it undoes the path (BLD-12).
  local bFlushed = false
  for _, fn in pairs(_bUndo and s.tUndoFlushListeners or {}) do
    bFlushed = fn() == true or bFlushed
  end
  if bFlushed then
    BuildSync.QueueJob(function() BuildSync.HandleUndoRedo(true) end)
    return true
  end
  local tFrom, tTo = s.tUndo, s.tRedo
  if not _bUndo then
    tFrom, tTo = s.tRedo, s.tUndo
  end
  local sWhat = _bUndo and "undo" or "redo"
  local tEntry = table.remove(tFrom)
  if tEntry == nil then
    Bridge.Log("undo: nothing to " .. sWhat)
    return true
  end
  if WasEditedRemotely(tEntry) then
    Count("undo blocked")
    local sMsg = "Cannot " .. sWhat .. ": another player edited this area since"
    Bridge.Log("undo: " .. sMsg)
    if s.fnOnUndoBlocked ~= nil then
      pcall(s.fnOnUndoBlocked, sMsg)
    end
    return true
  end
  -- Region edits journaled with a replay function (paths, fences, water, terrain) replay past any partner build.
  if tEntry.fnReplay ~= nil then
    tEntry.nRemoteSeq = s.nEditSeq
    table.insert(tTo, tEntry)
    Count(sWhat)
    Bridge.Log("undo: " .. sWhat .. " " .. tEntry.sRegion .. " edit from its saved state")
    tEntry.fnReplay(_bUndo)
    return true
  end
  if tEntry.sRegion ~= nil then
    local fnCan = _bUndo and s.rawUndo.CanUndo or s.rawUndo.CanRedo
    local bOk, bCan = pcall(fnCan)
    -- A friend's stamp is left in the game's history for their undo (TerrainSync); it is never this player's to undo.
    local bData, tData = pcall(_bUndo and s.rawUndo.GetCheckpointData or s.rawUndo.GetUndoneCheckpointData)
    if bData and type(tData) == "table" and tData.sStamp ~= nil then
      bCan = false
    end
    if bOk and bCan then
      if tEntry.fnNative ~= nil then
        tEntry.fnNative(_bUndo)
      end
      tEntry.nRemoteSeq = s.nEditSeq
      table.insert(tTo, tEntry)
      s.nJournalMuteUntil = s.nClock + 3
      Bridge.Log("undo: " .. sWhat .. " " .. tEntry.sRegion .. " edit with the game's undo")
      return false
    end
    Bridge.Log("undo: cannot " .. sWhat .. " that " .. tEntry.sRegion .. " edit (the partner built since)")
    return true
  end
  if not _bUndo and tEntry.tPremade ~= nil then
    -- Exact and much faster than redoing every piece, wall and the ground on their own.
    local tData = tEntry.tPremade
    Bridge.SendPacket(c_nPlaceObject, nil, tData)
    QueueRemote(function() Job_ApplyPremade(tData) end, true, false, PlaceArea(tData))
    tEntry.nRemoteSeq = s.nEditSeq
    table.insert(tTo, tEntry)
    Count(sWhat)
    Bridge.Log("undo: redo of premade blueprint " .. tData.id .. ", placed again whole")
    return true
  end
  if _bUndo and tEntry.fnFollowUp ~= nil then
    tEntry.fnFollowUp(true)
  end
  if not _bUndo and tEntry.fnAfterPieces ~= nil then
    tEntry.fnAfterPieces(false)
  end
  local nDone, nSkipped = ReplayEntry(tEntry, _bUndo)
  if _bUndo and tEntry.fnAfterPieces ~= nil then
    tEntry.fnAfterPieces(true)
  end
  if not _bUndo and tEntry.fnFollowUp ~= nil then
    tEntry.fnFollowUp(false)
  end
  tEntry.nRemoteSeq = s.nEditSeq
  table.insert(tTo, tEntry)
  Count(sWhat)
  Bridge.Log("undo: " .. sWhat .. " of " .. #tEntry.ops .. " change(s): " .. nDone .. " done" ..
    (nSkipped > 0 and (", " .. nSkipped .. " skipped (no saved blueprint)") or ""))
  return true
end

-- Journals non-object edits (path/fence/water/terrain) so Ctrl+Z order stays right. _tEntry (optional) carries
-- fnReplay(bUndo), tArea (cm AABB for partner-conflict check), and tPinnedFiles (optional blueprint filenames).
BuildSync.JournalRegion = function(_sKind, _tEntry)
  if s.nClock < s.nJournalMuteUntil then
    return
  end
  local tEntry = _tEntry or {}
  tEntry.sRegion = _sKind
  tEntry.nRemoteSeq = s.nEditSeq
  table.insert(s.tUndo, tEntry)
  if #s.tUndo > c_nJournalLimit then
    table.remove(s.tUndo, 1)
  end
  s.tRedo = {}
end

-- An edit's automatic follow-up joins that edit's own undo step: an aquarium fills itself once its walls close,
-- or a scenery set / premade stamps embedded path chunks (BLD-12). When _sKind is nil, matches an overlapping
-- scenery ops entry (or any region entry with fnReplay). Undo removes the follow-up before the edit, redo redoes
-- it after. _tPinnedFiles (optional) pins blueprint files on that journal entry so the clip ring never reuses them.
-- _bAfterPieces: undone after the edit's own pieces are gone, not before (ground under them).
BuildSync.JournalFollowUp = function(_sKind, _tArea, _fnReplay, _tPinnedFiles, _bAfterPieces)
  local tLast = s.tUndo[#s.tUndo]
  -- The late walls, ground or water of an own premade that is not the newest step any more.
  for i = #s.tUndo, math.max(1, #s.tUndo - 5), _sKind == nil and -1 or -1000 do
    local t = s.tUndo[i]
    if t.tPremade ~= nil and _tArea ~= nil and t.tArea ~= nil and AreasTouch(t.tArea, _tArea) and
        s.nClock <= t.nPremadeAt + c_nPremadeCap + c_nPremadeLakes then
      tLast = t
      break
    end
  end
  if tLast == nil or _tArea == nil or tLast.tArea == nil then
    return false
  end
  local bRegionMatch = _sKind ~= nil and tLast.sRegion == _sKind and tLast.fnReplay ~= nil
  local bOpsMatch = _sKind == nil and type(tLast.ops) == "table" and #tLast.ops > 0
  local bAnyRegion = _sKind == nil and tLast.fnReplay ~= nil
  if not (bRegionMatch or bOpsMatch or bAnyRegion) then
    return false
  end
  local tExpanded = _sKind == nil and
    {x0 = tLast.tArea.x0 - 400, x1 = tLast.tArea.x1 + 400, z0 = tLast.tArea.z0 - 400, z1 = tLast.tArea.z1 + 400} or
    tLast.tArea
  if not AreasTouch(tExpanded, _tArea) then
    return false
  end
  tLast.tArea = UnionArea(tLast.tArea, _tArea)
  -- The premade's own walls, paths, ground and lakes have joined by then.
  if tLast.tPremade ~= nil and s.nClock > tLast.nPremadeAt + c_nPremadeCap + c_nPremadeLakes then
    tLast.tPremade = nil -- a later edit, not part of the blueprint
  end
  if type(_tPinnedFiles) == "table" then
    tLast.tPinnedFiles = tLast.tPinnedFiles or {}
    for _, sPin in pairs(_tPinnedFiles) do
      table.insert(tLast.tPinnedFiles, sPin)
    end
  end
  if bOpsMatch and _bAfterPieces then
    local fnPrev = tLast.fnAfterPieces
    tLast.fnAfterPieces = function(_bUndo)
      if fnPrev ~= nil then fnPrev(_bUndo) end
      _fnReplay(_bUndo)
    end
  elseif bOpsMatch then
    local fnPrev = tLast.fnFollowUp
    tLast.fnFollowUp = function(_bUndo)
      if _bUndo then
        _fnReplay(true)
        if fnPrev ~= nil then fnPrev(true) end
      else
        if fnPrev ~= nil then fnPrev(false) end
        _fnReplay(false)
      end
    end
  else
    local fnEdit = tLast.fnReplay
    tLast.fnReplay = function(_bUndo)
      if _bUndo then
        _fnReplay(true)
        fnEdit(true)
      else
        fnEdit(false)
        _fnReplay(false)
      end
    end
  end
  return true
end

-- Ctrl+Z / Ctrl+Y reach MainHUD.RequestUndoRedo (windows.mainhud.lua: OnUndo/OnRedo), looked up through the
-- class on each call, so the module field is wrapped. Re-checked every frame (module files are re-run).
local HookUndoKeys = function()
  local bOk, MainHUD = pcall(require, "Windows.MainHUD")
  if not bOk or type(MainHUD) ~= "table" or rawget(MainHUD, "__PZ2CoopUndoHook") ~= nil then
    return
  end
  local fnOriginal = rawget(MainHUD, "RequestUndoRedo")
  if type(fnOriginal) ~= "function" then
    return
  end
  rawset(MainHUD, "__PZ2CoopUndoHook", true)
  local fnUpdateDisplay = rawget(MainHUD, "UpdateDisplay")
  if type(fnUpdateDisplay) == "function" then
    rawset(MainHUD, "UpdateDisplay", function(...)
      s.bHudQuery = Bridge.GetRole() ~= "none"
      local tResults = table.pack(pcall(fnUpdateDisplay, ...))
      s.bHudQuery = false
      if not tResults[1] then
        error(tResults[2], 0)
      end
      return table.unpack(tResults, 2, tResults.n)
    end)
  end
  local RequestUndoRedo
  RequestUndoRedo = function(self, _bUndo, ...)
    -- While a change is being applied the bridge sends no edits, so an undo now would never reach the friend: the second
    -- and third of three quick Ctrl+Z were done here only (two PCs, 2026-12-27). It waits for that change to end.
    if Bridge.GetRole() ~= "none" and s.rawUndo ~= nil and Bridge.IsApplying() then
      local tArgs = table.pack(...)
      if #s.tHeldUndo < c_nJournalLimit then
        table.insert(s.tHeldUndo, function() RequestUndoRedo(self, _bUndo, table.unpack(tArgs, 1, tArgs.n)) end)
      end
      return
    end
    if Bridge.GetRole() ~= "none" and s.rawUndo ~= nil then
      local bOkHandle, bHandled = pcall(BuildSync.HandleUndoRedo, _bUndo == true)
      if not bOkHandle then
        Bridge.Log("undo: error " .. tostring(bHandled))
      elseif bHandled then
        return
      end
    end
    return fnOriginal(self, _bUndo, ...)
  end
  rawset(MainHUD, "RequestUndoRedo", RequestUndoRedo)
  Bridge.Log("undo: Ctrl+Z/Ctrl+Y hook installed (own undo per player while co-op is on)")
end

BuildSync.OnPacket = function(_tMsg)
  local bFromPeer = _tMsg.nSender ~= nil or s.nRxSender ~= nil
  if _tMsg.nType == c_nPlaceObject and _tMsg.tData and _tMsg.tData.k == "bp" then
    local tData = _tMsg.tData
    local tArea = PlaceArea(tData)
    NoteRemoteEdit(tArea, tData.x, tData.y, tData.z, nil, bFromPeer)
    -- bEditorOk = false: premades run on Yielding_Commit so post-preview SetTransform + terrain commit-check run (BLD-11).
    QueueRemote(function() Job_ApplyPremade(tData) end, true, false, tArea)
    return true
  end
  if _tMsg.nType == c_nPlaceObject and _tMsg.tData and _tMsg.tData.k == "gmove" then
    local tData = _tMsg.tData
    local tArea = UnionArea(PlaceArea(tData), PlaceArea({x = tData.nx, z = tData.nz, ex = tData.ex, ez = tData.ez}))
    NoteRemoteEdit(tArea, tData.x, tData.y, tData.z, nil, bFromPeer)
    NoteRemoteEdit(tArea, tData.nx, tData.ny, tData.nz, nil, bFromPeer)
    QueueRemote(function() Job_ApplyGroupMove(tData) end, false, true, tArea)
    return true
  end
  if _tMsg.nType == c_nPlaceObject and _tMsg.tData and _tMsg.tData.k == "pb" and type(_tMsg.tData.parts) == "table" then
    local tData = _tMsg.tData
    local bReplay = _tMsg.bReplay == true
    local tArea = PlaceArea(tData)
    NoteRemoteEdit(tArea, tData.x, tData.y, tData.z, nil, bFromPeer)
    QueueRemote(function() Job_ApplyPlacePartBatch(tData.parts, bReplay) end, false, true, tArea, false, true)
    local tQueued = s.tJobs[#s.tJobs]
    if tQueued ~= nil then
      tQueued.sPartBatchOp = "place"
      tQueued.tPartList = tData.parts
      tQueued.bPartReplay = bReplay
    end
    return true
  end
  if _tMsg.nType == c_nPlaceObject and _tMsg.tData and _tMsg.tData.k == "p" and type(_tMsg.tData.n) == "string" then
    local tData = _tMsg.tData
    local tArea = DeleteArea(tData)
    NoteRemoteEdit(tArea, tData.x, tData.y, tData.z, tData.n, bFromPeer)
    QueueRemote(function()
      if not IsAlreadyThere(_tMsg, tData) then
        Job_ApplyPlacePart(tData)
      end
    end, false, true, tArea, false, true)
    local tQueued = s.tJobs[#s.tJobs]
    if tQueued ~= nil then
      tQueued.sPartBatchOp = "place"
      tQueued.tPartData = tData
      tQueued.bPartReplay = _tMsg.bReplay == true
    end
    return true
  end
  if _tMsg.nType == c_nPlaceObject and _tMsg.sFile ~= nil then
    local sFile, tData = _tMsg.sFile, _tMsg.tData
    local fnMine = ClaimFile(sFile)
    local tArea = PlaceArea(tData)
    NoteRemoteEdit(tArea, tData.x, tData.y, tData.z, nil, bFromPeer)
    local tHeld = s.tSwap[_tMsg.nSender or 0]
    local tOld = tHeld ~= nil and tData.mv ~= nil and tHeld[tData.mv] or nil
    if tOld ~= nil then
      tHeld[tData.mv] = nil
      tArea = UnionArea(tArea, tOld.tArea)
    end
    QueueRemote(function()
      -- With the old group still here, a group "already there" is that one.
      if fnMine() and (tOld ~= nil and FindNear(tOld.tData) ~= nil or not IsAlreadyThere(_tMsg, tData)) then
        Job_ApplyPlace(sFile, tData, tOld ~= nil and tOld.tData or nil)
      end
    end, true, true, tArea)
    return true
  end
  if _tMsg.nType == c_nDeleteSpatial and _tMsg.tData and _tMsg.tData.k == "pb" and type(_tMsg.tData.parts) == "table" then
    local tData = _tMsg.tData
    local bReplay = _tMsg.bReplay == true
    local tArea = PlaceArea(tData)
    NoteRemoteEdit(tArea, tData.x, tData.y, tData.z, nil, bFromPeer)
    QueueRemote(function() Job_ApplyDeletePartBatch(tData.parts, bReplay) end, false, true, tArea, false, true)
    local tQueued = s.tJobs[#s.tJobs]
    if tQueued ~= nil then
      tQueued.sPartBatchOp = "delete"
      tQueued.tPartList = tData.parts
      tQueued.bPartReplay = bReplay
    end
    return true
  end
  if _tMsg.nType == c_nDeleteSpatial then
    local tData = _tMsg.tData
    local bReplay = _tMsg.bReplay == true
    local tArea = DeleteArea(tData)
    NoteRemoteEdit(tArea, tData.x, tData.y, tData.z, tData.k == "p" and tData.n or nil, bFromPeer)
    if tData.k ~= "p" and IsNum(tData.mv) then
      -- BLD-24: its new version follows with the same mv; Guard.StepSwaps deletes it if that never comes.
      local nFrom = _tMsg.nSender or 0
      s.tSwap[nFrom] = s.tSwap[nFrom] or {}
      s.tSwap[nFrom][tData.mv] = {tData = tData, tArea = tArea, bReplay = bReplay, nAt = s.nClock}
      return true
    end
    QueueRemote(function() Job_ApplyDelete(tData, bReplay) end, false, true, tArea, false, tData.k == "p")
    local tQueued = s.tJobs[#s.tJobs]
    if tQueued ~= nil and tData.k == "p" then
      tQueued.sPartBatchOp = "delete"
      tQueued.tPartData = tData
      tQueued.bPartReplay = bReplay
    end
    return true
  end
  return false
end

-- ---- recorders: habitats and volumes (save-proof only) -------------------------------------------
-- Tests whether a habitat / volume can be written into a blueprint file, the precondition for syncing it
-- like groups. Nothing is sent. Result lines: "save-proof <label>: ok|failed ...".
local QueueSaveProof = function(_sKind, _sLabel, _fnFill)
  if Bridge.IsApplying() or (s.tProofs[_sKind] or 0) >= c_nProofLimit then
    return
  end
  s.tProofs[_sKind] = (s.tProofs[_sKind] or 0) + 1
  table.insert(s.tJobs, {fn = function()
    Breadcrumb("save-proof " .. _sLabel)
    local tWorldAPIs = api.world.GetWorldAPIs()
    local selection = tWorldAPIs.worldserialisation:CreateSaveSelection()
    local bFilled, sFillError = pcall(_fnFill, selection, tWorldAPIs)
    if not bFilled then
      Bridge.Log("save-proof " .. _sLabel .. ": failed to build selection: " .. tostring(sFillError))
      return
    end
    local sFile = "proof_" .. _sKind .. "_" .. s.tProofs[_sKind] .. ".bin"
    local bOk, sError = ParkLoadSaveManager():SaveBlueprintToFile(Bridge.GetPrefix() .. sFile, selection, true)
    Bridge.Log("save-proof " .. _sLabel .. ": " .. (bOk and ("ok -> " .. sFile) or ("failed: " .. tostring(sError))))
  end})
end

local OnHabitatBoundaryUpdated = function(_tMessages)
  if type(_tMessages) ~= "table" then
    return
  end
  for _, tMessage in pairs(_tMessages) do
    local nHabitat = type(tMessage) == "table" and tMessage.nHabitatEntityID or nil
    if type(nHabitat) == "number" and not s.tProofedHabitats[nHabitat] then
      s.tProofedHabitats[nHabitat] = true
      Count("habitats changed")
      Bridge.Log("build sync: habitat " .. nHabitat .. " changed [tool " .. s.sTool .. "] (habitat sync not implemented yet)")
      QueueSaveProof("habitat", "habitat " .. nHabitat, function(_selection)
        local BlueprintSaveHelper = require("Helpers.BlueprintSaveHelper")
        BlueprintSaveHelper.AddHabitatToSaveSelection(_selection, nHabitat)
      end)
    end
  end
end

-- ---- lifecycle -----------------------------------------------------------------------------------
-- A different park was loaded into the same environment: object IDs and keys no longer apply.
BuildSync.ResetSnapshot = function()
  s.tHeldUndo = {}
  s.tKnown = {}
  s.tSeen, s.tPlainKey, s.tSwap = {}, {}, {}
  s.tLive = {}
  s.tPre = {}
  s.tTouched = {}
  s.tRemoteTouched = {}
  s.tRemoteAreas = {}
  s.tRemoteEdits = {}
  s.nEditSeq = 0
  s.tMoved = {}
  s.tGone = {}
  s.tPremadeBox = nil
  s.tOtherPremades = {}
  s.tNetKey = {}
  s.tPendingNetKey = nil
  s.bUndoSettle = false
  s.tRecentRemote = {}
  s.tCommitTokens = {}
  s.nUndoRedoTimer = nil
  s.tProofedHabitats = {}
  s.tUndo = {}
  s.tRedo = {}
  s.tPendingOps = {}
  s.tGroupFile = {}
  s.tOutPartPlaces = {}
  s.nOutPartFlushAt = nil
  s.nOutPartFirstAt = nil
  s.tLoggedMissingDLC = {}
end

-- Autotest (--warm / --case): drop what an earlier test case left behind (queued jobs, echo keys, the co-op
-- undo journal), so it cannot leak into the next case. The job already running (s.worker) finishes normally.
-- Returns how many queued jobs were dropped.
BuildSync.ResetTransient = function()
  local nDropped = #s.tJobs
  s.tJobs = {}
  s.tSwap = {}
  s.tRecentRemote = {}
  s.tUndo = {}
  s.tRedo = {}
  s.nUndoRedoTimer = nil
  s.tOutPartPlaces = {}
  s.nOutPartFlushAt = nil
  s.nOutPartFirstAt = nil
  return nDropped
end

local Register = function(_sMsgType, _fn)
  local nType = api.messaging[_sMsgType]
  if nType ~= nil then
    s.tReceivers[nType] = _fn
    api.messaging.RegisterReceiver(nType, _fn)
  else
    Bridge.Log("build sync: message type " .. _sMsgType .. " does not exist")
  end
end

BuildSync.Install = function(_fnOnLocalChange)
  if s.rawUndo ~= nil then
    return
  end
  ProbeMethods()
  local raw = api.undo
  s.rawUndo = raw
  s.fnOnLocalChange = _fnOnLocalChange
  s.tJobs = {}
  s.worker = nil
  BuildSync.ResetSnapshot()
  s.tProxy = setmetatable({
    CommitPreview = function(...)
      local token = raw.CommitPreview(...)
      if not Bridge.IsApplying() then
        table.insert(s.tCommitTokens, token)
      end
      return token
    end,
    -- A friend's change refused inside the editor (RequestUndoOperation) says why only on the HUD; log it.
    CanCommitPreview = function(_token, ...)
      local bCan = raw.CanCommitPreview(_token, ...)
      if bCan == true and Bridge.IsApplying() then
        s.tLastFailReasons = nil
      elseif bCan == false and Bridge.IsApplying() then
        local bReasons, tReasons = pcall(raw.GetCommitFailReasons, _token)
        s.tLastFailReasons = bReasons and type(tReasons) == "table" and tReasons or nil
        local tNames = {}
        for k, v in pairs(s.tLastFailReasons or {}) do
          if v then
            table.insert(tNames, tostring(k))
          end
        end
        Bridge.Log("build sync: remote change refused by the editor, reasons: " ..
          (#tNames > 0 and table.concat(tNames, ",") or "unknown"))
      end
      return bCan
    end,
    Undo = function(...)
      s.nUndoRedoTimer = c_nUndoRedoSettle
      return raw.Undo(...)
    end,
    Redo = function(...)
      s.nUndoRedoTimer = c_nUndoRedoSettle
      return raw.Redo(...)
    end,
    -- Only while the HUD draws (s.bHudQuery): remote applies clear the game's history, and a disabled HUD
    -- undo button also blocks Ctrl+Z, so our own per-player journal would never be reached.
    CanUndo = function(...)
      if s.bHudQuery and #s.tUndo > 0 then
        return true
      end
      return raw.CanUndo(...)
    end,
    CanRedo = function(...)
      if s.bHudQuery and #s.tRedo > 0 then
        return true
      end
      return raw.CanRedo(...)
    end,
  }, {__index = raw})
  api.undo = s.tProxy
  HookHierarchy()
  Register("MsgType_PlacementPartCommittedMessage", function(_tMessages)
    if type(_tMessages) ~= "table" then
      return
    end
    s.nCommitMessages = s.nCommitMessages + 1
    for _, tMessage in ipairs(_tMessages) do
      if type(tMessage) == "table" and type(tMessage.nPlacementPartID) == "number" then
        -- Echo suppression by origin, not position: a replay can land off its target (diag.log
        -- 2026-11-12 08:04), which defeated the 25 cm position check and looped the solo mirror.
        -- An object carrying a local pre-image (s.tPre[obj]) is always a local edit/move (BLD-05), never remote.
        local obj = not Bridge.IsApplying() and ObjOfPart(tMessage.nPlacementPartID) or nil
        local bLocalPre = obj ~= nil and s.tPre[obj] ~= nil
        if Bridge.IsApplying() or (s.nClock < s.nRemoteGraceUntil and not bLocalPre) then
          table.insert(s.tRemoteTouched, tMessage.nPlacementPartID)
        else
          table.insert(s.tTouched, tMessage.nPlacementPartID)
          s.tTouchedIn[tMessage.nPlacementPartID] = s.nCommitMessages
          s.nLastLocalCommit = s.nClock
        end
      end
    end
  end)
  -- Undo/redo from any UI path ends here, wrapped api.undo.Undo or not.
  Register("MsgType_UndoRedoCompletedMessage", function()
    if not Bridge.IsApplying() then
      s.nUndoRedoTimer = c_nUndoRedoSettle
    end
  end)
  Register("MsgType_HabitatBoundaryUpdatedMessage", function(_tMessages)
    local bOk, sError = pcall(OnHabitatBoundaryUpdated, _tMessages)
    if not bOk then
      Bridge.Log("build sync: habitat recorder error: " .. tostring(sError))
    end
  end)
  -- PERF-01: MsgType_SpatialVolumeChangedMessage fires ~1,400/s from moving entities; RegionSync handles path/fence
  -- flags with an O(1) bitmask early-out, so BuildSync no longer attaches the legacy save-proof probe listener here.
end

BuildSync.Uninstall = function()
  if s.rawUndo ~= nil and api.undo == s.tProxy then
    api.undo = getmetatable(s.tProxy).__index
  end
  for nType, fn in pairs(s.tReceivers) do
    api.messaging.UnregisterReceiver(nType, fn)
  end
  s.tReceivers = {}
  UnhookHierarchy()
  if Bridge.IsApplying() then
    Bridge.EndApply()
  end
  if (s.nTutorialSuspended or 0) > 0 then
    s.nTutorialSuspended = 1
    RestoreTutorialRestriction(true)
  end
  s.rawUndo = nil
  s.tProxy = nil
  s.worker = nil
  s.tJobs = {}
end

-- ---- shared with RegionSync (paths and fences): one job queue, so blueprint loads never overlap ----
-- _bSave: an own blueprint save / send; remote build jobs wait until it ran (Guard.IsLocalSettlePending).
-- Preview + commit of an undo hierarchy; only from inside a queued job.
BuildSync.Commit = function(_hierarchy)
  return Yielding_Commit(_hierarchy)
end

BuildSync.QueueJob = function(_fn, _bSave)
  table.insert(s.tJobs, {fn = _fn, bSave = _bSave == true})
end
-- A remote animal, staff or research event. Waits for jobs touching _tArea (cm), e.g. the habitat it needs; retried and
-- reported like an edit. Guards its own engine calls, needs neither the editor nor the undo system.
BuildSync.QueueEvent = function(_fnJob, _tArea)
  local tJob = {bRemote = true, bEvent = true, tArea = _tArea, nSender = s.nRxSender}
  tJob.fn = function()
    s.bRetry = false
    s.tFail = nil
    _fnJob()
    FinishRemote(tJob)
  end
  table.insert(s.tJobs, tJob)
end
BuildSync.AreaAround = AreaAround
BuildSync.Yielding_ListNear = Yielding_ListNear
BuildSync.HasObjects = function(_xCm, _yCm, _zCm, _nRadiusCm)
  local spatial = api.world.GetWorldAPIs().spatial
  local bOk, tHits = pcall(spatial.SphereQuery, spatial, Vector3:new(_xCm / 100, _yCm / 100, _zCm / 100), _nRadiusCm / 100,
    SceneryFlags(spatial), 0, 1)
  return bOk and type(tHits) == "table" and tHits[1] ~= nil
end
BuildSync.QueueRemote = QueueRemote
BuildSync.FindNear = FindNear -- autotest: the group a remote delete would take
BuildSync.KeyOf = KeyOf
BuildSync.ClaimFile = ClaimFile
BuildSync.RetrySend = RetrySend
BuildSync.NeedRepair = NeedRepair
BuildSync.IsRetry = IsRetry
-- Local commits are compared with what was sent only after this long: the caller changes the zoo and changes it back.
BuildSync.HoldSettle = function(_nFor)
  s.nSettleHoldUntil = s.nClock + _nFor
end
-- The running remote job could not apply its edit (_bFinal: no retry helps).
BuildSync.Fail = function(_sWhy, _bFinal)
  s.tFail = {sWhy = _sWhy, bFinal = _bFinal}
end
-- The player whose packet is being handled; jobs queued meanwhile are theirs.
BuildSync.SetSender = function(_nSlot, _nQ)
  s.nRxSender = _nSlot
  s.nRxQ = type(_nQ) == "number" and _nQ or nil
end
-- The lowest edit count of that player's edits that wait or run here (Bridge.GetBase).
BuildSync.LowestWaiting = function(_nSlot)
  local n = s.tWorkerJob ~= nil and s.tWorkerJob.nSender == _nSlot and s.tWorkerJob.nQ or nil
  for _, tJob in ipairs(s.tJobs) do
    if tJob.nSender == _nSlot and tJob.nQ ~= nil then
      n = math.min(n or tJob.nQ, tJob.nQ)
    end
  end
  return n
end
-- Host: removes the copy a losing move left behind, here and for everyone. _d: that move's place packet. _fnMissing: it
-- is not there any more (moved again).
BuildSync.RemoveMoved = function(_d, _fnMissing)
  local bPart = _d.k == "p"
  if not IsNum(_d.x) or not IsNum(_d.y) or not IsNum(_d.z) then
    return
  end
  local tDel = {x = _d.x, y = _d.y, z = _d.z, r = c_nSearchRadiusMm, k = bPart and "p" or nil, n = bPart and _d.n or nil,
    ex = not bPart and _d.ex or nil, ey = not bPart and _d.ey or nil, ez = not bPart and _d.ez or nil,
    m = not bPart and _d.m or nil}
  local bSent = false
  QueueRemote(function()
    if not bSent and FindNear(tDel) == nil then
      _fnMissing()
      return
    end
    if not bSent then
      bSent = true
      Bridge.SendOwnEdit(c_nDeleteSpatial, nil, {h = 0, x = tDel.x, y = tDel.y, z = tDel.z, r = tDel.r,
        k = tDel.k, n = tDel.n, ex = tDel.ex, ey = tDel.ey, ez = tDel.ez, m = tDel.m, rp = 1})
    end
    Job_ApplyDelete(tDel, true)
  end, false, true, DeleteArea(tDel), false, bPart)
end
BuildSync.SetRepairListener = function(_fn)
  s.fnOnRepair = _fn
end
-- One step of the game's own undo/redo for a job: through the open editor while it holds a preview (as Ctrl+Z
-- does there, editors.shared.baseeditmode.lua RequestUndoRedo), else api.undo.Undo/Redo + IsOperationComplete.
-- false when there was nothing to step or it did not finish within c_nModeOpTimeout.
BuildSync.CanNativeStep = function(_bUndo)
  local undo = s.rawUndo
  if undo == nil then
    return false
  end
  local bOk, bCan = pcall(_bUndo and undo.CanUndo or undo.CanRedo)
  return bOk and bCan == true
end

-- _fnEachFrame: called every frame while waiting (the caller keeps its echo window open).
BuildSync.Yielding_NativeStep = function(_bUndo, _fnEachFrame)
  local undo = s.rawUndo
  if not BuildSync.CanNativeStep(_bUndo) then
    return false
  end
  local Yield = function()
    coroutine.yield()
    if _fnEachFrame ~= nil then
      _fnEachFrame()
    end
  end
  local nStart = s.nClock
  local mode = not IsUndoFree() and GetEditMode() or nil
  if mode ~= nil and type(mode.RequestUndoRedo) == "function" and type(mode.HasRequestedChange) == "function" then
    if mode:HasRequestedChange() then
      return false
    end
    mode:RequestUndoRedo(_bUndo)
    Yield()
    while mode:HasRequestedChange() or select(2, pcall(undo.IsBusy)) == true do
      if s.nClock - nStart > c_nModeOpTimeout then
        return false
      end
      Yield()
    end
    return true
  end
  while select(2, pcall(undo.IsBusy)) == true do
    if s.nClock - nStart > c_nModeOpTimeout then
      return false
    end
    Yield()
  end
  local token = (_bUndo and undo.Undo or undo.Redo)()
  while not undo.IsOperationComplete(token) do
    if s.nClock - nStart > c_nModeOpTimeout then
      return false
    end
    Yield()
  end
  return true
end
BuildSync.Yielding_ModeOperation = Yielding_ModeOperation
BuildSync.Yielding_Commit = Yielding_Commit -- autotest: the undo-free remote commit
BuildSync.TakeLastLandedCm = function() -- autotest: distance of the last remote group from its target
  local n = s.nLastLandedCm
  s.nLastLandedCm = nil
  return n
end
BuildSync.TakeLastGroupBox = function()
  local t = s.tLastGroupBox
  s.tLastGroupBox = nil
  return t
end
BuildSync.VanillaPlacementCommitStep = function(...)
  return VanillaPlacementCommitStep(...)
end
BuildSync.Yielding_ApplyChange = function(...)
  return Yielding_ApplyChange(...)
end
BuildSync.Breadcrumb = Breadcrumb
BuildSync.YieldOpen = YieldOpen
BuildSync.InRemoteArea = InRemoteArea
BuildSync.NextClipFile = NextClipFile
BuildSync.IsUndoFree = IsUndoFree
BuildSync.IsLocalBuildBusy = Guard.IsLocalBuildBusy
BuildSync.IsEditorChangeActive = IsEditorChangeActive
BuildSync.Count = Count
-- No remote job waits or runs, and no own commit is still to be processed.
BuildSync.IsIdle = function()
  return s.worker == nil and #s.tJobs == 0 and #s.tHeldUndo == 0 and #s.tTouched == 0 and #s.tRemoteTouched == 0 and #s.tCommitTokens == 0 and
    #s.tOutPartPlaces == 0 and s.nUndoRedoTimer == nil
end
BuildSync.RequestRetry = function()
  s.bRetry = true
end
BuildSync.GetTool = function()
  return s.sTool
end
BuildSync.SetSettleListener = function(_fn)
  s.fnSettleListener = _fn
end
-- RegionSync: _fn() true while an own path/fence change is still being captured (remote build jobs wait).
BuildSync.SetLocalPendingCheck = function(_fn)
  s.fnLocalPending = _fn
end
BuildSync.ClearUndoHistory = Guard.ClearUndoHistory
BuildSync.SetPremadeListener = function(_fn, _sKey)
  s.tPremadeListeners[_sKey or "region"] = _fn
end
BuildSync.SetUndoFlushListener = function(_fn, _sKey)
  s.tUndoFlushListeners[_sKey or "region"] = _fn
end
BuildSync.IsPremadeRemote = function()
  return s.bPremadeRemote == true
end
BuildSync.SetExternalBusyCheck = function(_fn)
  s.fnExternalBusy = _fn
end
BuildSync.NoteRemoteEdit = NoteRemoteEdit
BuildSync.IsFilePinned = IsFilePinned
BuildSync.SetUndoBlockedListener = function(_fn)
  s.fnOnUndoBlocked = _fn
end
BuildSync.PackPartPacket = PackPartPacket

-- RegionSync / WaterSync: changes now belong to a premade blueprint that travels (or arrived) whole.
-- RegionSync: a changed box (Vector3 min/max) holding a spot where a remote part or group was applied in the
-- last few seconds. A facility's footprint changes the path volume a moment after its apply finished, which
-- was sent back as the player's own path edit (live 2026-11-29, rule 2).
local c_nRemoteSpotWindow = 3.0
local c_nRemoteSpotMarginM = 2
BuildSync.IsNearRecentRemote = function(_vMin, _vMax)
  if _vMin == nil or _vMax == nil then
    return false
  end
  for _, t in ipairs(s.tRecentRemote) do
    local x, y, z = (tonumber(t.x) or 1e9) / 100, (tonumber(t.y) or 1e9) / 100, (tonumber(t.z) or 1e9) / 100
    if s.nClock - t.nTime <= c_nRemoteSpotWindow and
        x >= _vMin:GetX() - c_nRemoteSpotMarginM and x <= _vMax:GetX() + c_nRemoteSpotMarginM and
        y >= _vMin:GetY() - c_nRemoteSpotMarginM and y <= _vMax:GetY() + c_nRemoteSpotMarginM and
        z >= _vMin:GetZ() - c_nRemoteSpotMarginM and z <= _vMax:GetZ() + c_nRemoteSpotMarginM then
      return true
    end
  end
  return false
end

-- RegionSync: an own object was placed or moved in this box (cm) moments ago.
BuildSync.MovedIn = function(_x0, _z0, _x1, _z1)
  for _, t in ipairs(s.tMoved) do
    if s.nClock - t.nTime <= c_nMovedWindow and t.x >= _x0 and t.x <= _x1 and t.z >= _z0 and t.z <= _z1 then
      return true
    end
  end
  return false
end

-- A vanilla undo / redo of an own path edit is running (see HandleUndoRedo).
BuildSync.IsNativeUndo = function()
  return s.nClock < s.nJournalMuteUntil
end

BuildSync.IsPremadeQuiet = function()
  return s.nClock < s.nPremadeUntil
end
-- A box (cm) that may belong to the blueprint of the absorb window.
BuildSync.InPremade = InPremade
BuildSync.GrowPremade = GrowPremade
BuildSync.InOtherPremade = InOtherPremade
BuildSync.InPremadeLake = function(_x, _z)
  if InPremade(_x, _z, _x, _z, c_nPremadeLakes) then
    return true
  end
  local a = s.tPrevPremade -- the one before, whose water may still be filling
  return a ~= nil and s.nClock < a.nUntil and _x >= a.x0 and _x <= a.x1 and _z >= a.z0 and _z <= a.z1
end

-- BlueprintPlacementMode.OnTryCommitCheck: remember a game blueprint's ID and final transform, and open the
-- absorb window so the commit's pieces are not sent on their own.
BuildSync.NotePremadeCommit = function(_tGameBlueprint, _cMoveObject)
  s.tPremade = nil
  if Bridge.IsApplying() or type(_tGameBlueprint) ~= "table" or _cMoveObject == nil then
    return
  end
  local nID = type(_tGameBlueprint.blueprintID) == "number" and math.tointeger(_tGameBlueprint.blueprintID) or nil
  if nID == nil then
    return
  end
  local transform = _cMoveObject:GetTransform()
  -- GetPosition/GetOrientation: BlueprintPlacementMode.SetMoveObjectTransform; GetOr/ToYawPitchRoll: PartKey.
  local bOr, qOr = pcall(function() return transform:GetOrientation() end)
  local vPos, vYpr = transform:GetPosition(), (bOr and qOr or transform:GetOr()):ToYawPitchRoll()
  local Round = function(_n) return math.floor(_n * 1e6 + 0.5) / 1e6 end
  local t = {k = "bp", id = nID, x = Cm(vPos:GetX()), y = Cm(vPos:GetY()), z = Cm(vPos:GetZ()),
    yaw = Round(vYpr:GetX()), pitch = Round(vYpr:GetY()), roll = Round(vYpr:GetZ())}
  for _, k in ipairs({"x", "y", "z", "yaw", "pitch", "roll"}) do
    if not IsFinite(t[k]) then
      return
    end
  end
  -- Capture uniform scale in thousandths (BLD-09).
  local bScOk, nSc = pcall(function() return _cMoveObject:GetScale() end)
  if bScOk and type(nSc) == "number" and IsFinite(nSc) then
    local nScM = math.floor(nSc * 1000 + 0.5)
    if nScM ~= 1000 then
      t.sc = nScM
    end
  end
  -- Capture sender's terrain flatten state (BLD-11), matching BlueprintPlacementMode.OnTryCommitCheck.
  local bFlatten = true
  pcall(function()
    local editors = api.world.GetWorldAPIs().editors
    local nToggle = _cMoveObject.GetFlattenTerrainToggleState and _cMoveObject:GetFlattenTerrainToggleState() or nil
    if editors ~= nil and nToggle ~= nil then
      if nToggle == editors.FlattenTerrain_LockedNeverFlatten then
        bFlatten = false
      elseif nToggle == editors.FlattenTerrain_Unlocked and api.gamevolatileconfig ~= nil and
          api.gamevolatileconfig.GetShouldFlattenTerrain ~= nil then
        bFlatten = api.gamevolatileconfig.GetShouldFlattenTerrain() == true
      end
    end
  end)
  t.fl = bFlatten and 1 or 0
  -- Capture relative control-box centre offset (cm) so rotated habitat premades land cleanly (BLD-10).
  local cx, cy, cz = ControlBoxCentre(_cMoveObject)
  if cx ~= nil then
    t.dcx, t.dcy, t.dcz = Cm((cx - t.x) / 100), Cm((cy - t.y) / 100), Cm((cz - t.z) / 100)
  end
  s.tPremade = t
  s.tPremadeOwn = t
  s.nPremadeID = nID
  BuildSync.KeepOtherPremade()
  if s.tPremadeBox ~= nil and s.nClock < (s.nPremadeUntil or 0) + c_nPremadeLakes then
    local a = s.tPremadeBox
    s.tPrevPremade = {x0 = a.x0, x1 = a.x1, z0 = a.z0, z1 = a.z1, nUntil = s.nPremadeUntil + c_nPremadeLakes}
  end
  s.bPremadeRemote = false
  OpenPremade(_cMoveObject, t.x, t.z)
  t.ex, t.ez = s.tPremadeBox.x1 - s.tPremadeBox.x0, s.tPremadeBox.z1 - s.tPremadeBox.z0
  for _, fn in pairs(s.tPremadeListeners) do
    pcall(fn, "before", s.tPremadeBox, t)
  end
end

-- BlueprintPlacementMode.FeaturePlaced: the commit went through, send the whole blueprint once.
BuildSync.SendPremade = function()
  local t = s.tPremade
  s.tPremade = nil
  if t == nil then
    return
  end
  s.nPremadeFrom = s.nClock
  s.nPremadeUntil = math.max(s.nPremadeUntil, s.nClock + c_nPremadeQuiet)
  for _, fn in pairs(s.tPremadeListeners) do
    pcall(fn, "committed", s.tPremadeBox, t)
  end
  if not s.bSending then
    Bridge.Log("build sync: local premade blueprint " .. t.id .. " placed (not in session, not sent)")
    return
  end
  Count("sent premade")
  Bridge.Log("build sync: local premade blueprint " .. t.id .. " placed at " .. t.x .. "," .. t.y .. "," .. t.z ..
    " yaw " .. t.yaw .. (t.sc ~= nil and (" sc " .. t.sc) or "") .. ", sent whole")
  Bridge.SendPacket(c_nPlaceObject, nil, t)
end

-- One heartbeat line: what was seen, sent, applied and failed, plus the habitat count (proves the
-- habitat enumerator exists in retail).
BuildSync.Summary = function()
  local nGroups, nParts = 0, 0
  for obj in pairs(s.tSeen) do
    if IsPart(obj) then
      nParts = nParts + 1
    else
      nGroups = nGroups + 1
    end
  end
  local bOk, tHabitats = pcall(function()
    return api.world.GetWorldAPIs().facilities:GetAllHabitatsEntityIDs()
  end)
  local nHabitats = 0
  if bOk and type(tHabitats) == "table" then
    for _ in pairs(tHabitats) do
      nHabitats = nHabitats + 1
    end
  end
  local tStats = {}
  for k, v in pairs(s.tStats) do
    table.insert(tStats, k .. "=" .. v)
  end
  table.sort(tStats)
  return "commit messages=" .. s.nCommitMessages .. " settles=" .. s.nSettleLogs .. " groups seen=" .. nGroups ..
    " parts seen=" .. nParts .. " habitats=" .. (bOk and tostring(nHabitats) or "n/a") .. " tool=" .. s.sTool ..
    " installed=" .. tostring(s.rawUndo ~= nil) .. (#tStats > 0 and (" | " .. table.concat(tStats, " ")) or "")
end

-- Remote jobs of the last 30 s: queue, delay from receipt to applied, time in the worker (step_5_speed.md).
local c_nPerfInterval = 30.0
local LogPerf = function(_nDt)
  local p = s.tPerf
  p.nSince = p.nSince + _nDt
  p.nQueue = math.max(p.nQueue, #s.tJobs)
  if p.nSince < c_nPerfInterval then
    return
  end
  if p.nJobs > 0 or p.nQueue > 1 then
    Bridge.Log(string.format("perf: %d remote jobs, delay avg %.2f s max %.2f s, run avg %.2f s, longest queue %d, waiting now %d",
      p.nJobs, p.nWait / math.max(1, p.nJobs), p.nMax, p.nRun / math.max(1, p.nJobs), p.nQueue, #s.tJobs))
  end
  s.tPerf = {nJobs = 0, nWait = 0, nMax = 0, nRun = 0, nQueue = 0, nSince = 0}
end

-- _bSending: this client is in a session (hosting or joined); detections are logged either way.
Guard.StepSwaps = function()
  for _, tHeld in pairs(s.tSwap) do
    for nMv, t in pairs(tHeld) do
      if s.nClock - t.nAt > 10.0 then
        tHeld[nMv] = nil
        QueueRemote(function() Job_ApplyDelete(t.tData, t.bReplay) end, false, true, t.tArea)
      end
    end
  end
end

BuildSync.Update = function(_nDeltaTime, _bSending)
  if s.rawUndo == nil then
    return
  end
  s.nClock = s.nClock + _nDeltaTime
  s.bSending = _bSending == true
  LogPerf(_nDeltaTime)
  Guard.StepSwaps()
  for i = #s.tRecentRemote, 1, -1 do
    if s.nClock - s.tRecentRemote[i].nTime > c_nEchoWindow then
      table.remove(s.tRecentRemote, i)
    end
  end
  while s.tGone[1] ~= nil and s.nClock - s.tGone[1].nTime > c_nGoneWindow do
    table.remove(s.tGone, 1)
  end
  HookBlueprintMode()
  HookToolTracker()
  HookUndoKeys()
  Guard.StampActivity()
  -- Flush debounced brush loose-part bursts on idle gap, max-hold cap, or tool switch (PERF-02).
  if #s.tOutPartPlaces > 0 and (
      (s.nOutPartFlushAt ~= nil and s.nClock >= s.nOutPartFlushAt) or
      (s.nOutPartFirstAt ~= nil and s.nClock - s.nOutPartFirstAt >= c_nPartOutMaxHold) or
      not IsBrushTool(s.sTool)) then
    FlushOutPartPlaces()
  end
  -- Ctrl+Z / Ctrl+Y pressed while a change was being applied, in the order pressed.
  while #s.tHeldUndo > 0 and s.worker == nil and not Bridge.IsApplying() do
    local bOk, sError = pcall(table.remove(s.tHeldUndo, 1))
    if not bOk then
      Bridge.Log("undo: error " .. tostring(sError))
    end
  end
  -- Run queued jobs one at a time in a coroutine (blueprint save/load and commits yield).
  if s.worker == nil then
    local nNext = NextRunnableJob()
    if nNext ~= nil then
      local tJob = table.remove(s.tJobs, nNext)
      -- Coalesce consecutive non-conflicting loose-part place/delete jobs (both single k="p" and batched k="pb")
      -- into one editor operation up to c_nPartApplyBatchMax parts (PERF-02).
      if tJob.sPartBatchOp ~= nil and (tJob.tPartData ~= nil or tJob.tPartList ~= nil) then
        local sOp = tJob.sPartBatchOp
        local tParts = {}
        local bMerged = false
        if tJob.tPartList ~= nil then
          for _, tP in ipairs(tJob.tPartList) do
            table.insert(tParts, tP)
          end
        else
          table.insert(tParts, tJob.tPartData)
        end
        local bAnyReplay = tJob.bPartReplay == true
        local tBatchArea = tJob.tArea
        local tSkippedAreas = {}
        local k = nNext
        while k <= #s.tJobs and #tParts < c_nPartApplyBatchMax do
          local tCand = s.tJobs[k]
          local bDelayed = tCand.nNotBefore ~= nil and s.nClock < tCand.nNotBefore
          local bBlocked = false
          if tCand.tArea ~= nil then
            for _, tSkip in ipairs(tSkippedAreas) do
              if AreasTouch(tCand.tArea, tSkip) then
                bBlocked = true
                break
              end
            end
          end
          local nCandCount = tCand.tPartList ~= nil and #tCand.tPartList or (tCand.tPartData ~= nil and 1 or 0)
          local tCandArea = UnionArea(tBatchArea, tCand.tArea)
          local nMaxSpan = (tJob.tPartList ~= nil or tCand.tPartList ~= nil) and c_nPartStampMaxSpanCm or c_nPartBatchMaxSpanCm
          local bNearby = tCandArea == nil or
            ((tCandArea.x1 - tCandArea.x0) <= nMaxSpan and (tCandArea.z1 - tCandArea.z0) <= nMaxSpan)
          if not bDelayed and not bBlocked and bNearby and nCandCount > 0 and
              (#tParts + nCandCount <= c_nPartApplyBatchMax) and
              tCand.sPartBatchOp == sOp and tCand.bPartReplay == bAnyReplay then
            table.remove(s.tJobs, k)
            if tCand.tPartList ~= nil then
              for _, tP in ipairs(tCand.tPartList) do
                table.insert(tParts, tP)
              end
            else
              table.insert(tParts, tCand.tPartData)
            end
            tBatchArea = tCandArea
            bMerged = true
          else
            if tCand.tArea == nil then
              break
            end
            table.insert(tSkippedAreas, tCand.tArea)
            k = k + 1
          end
        end
        if bMerged and #tParts >= 2 then
          tJob.tArea = tBatchArea
          tJob.fn = function()
            s.bRetry = false
            s.tFail = nil
            if sOp == "place" then
              Job_ApplyPlacePartBatch(tParts, bAnyReplay)
            else
              Job_ApplyDeletePartBatch(tParts, bAnyReplay)
            end
            FinishRemote(tJob)
          end
        end
      end
      s.worker = coroutine.create(tJob.fn)
      s.nJobStart = s.nClock
      s.tWorkerJob = tJob
      if tJob.bRemote and not tJob.bEvent then
        s.tWorkerArea = {tArea = tJob.tArea}
        table.insert(s.tRemoteAreas, s.tWorkerArea)
      end
    end
  end
  if s.worker ~= nil then
    local bOk, sError = coroutine.resume(s.worker)
    if not bOk then
      Bridge.Log("build sync: job failed: " .. tostring(sError))
      if Bridge.IsApplying() then
        Bridge.EndApply()
      end
      if (s.nTutorialSuspended or 0) > 0 then
        s.nTutorialSuspended = 1
        RestoreTutorialRestriction(true)
      end
      s.worker = nil
      if s.tWorkerJob.bRemote then
        s.bRetry = false
        s.tFail = {sWhy = "edit (error)"}
        FinishRemote(s.tWorkerJob)
      end
    elseif coroutine.status(s.worker) == "dead" then
      s.worker = nil
    end
    if s.worker == nil then
      s.tWorkerJob = nil
    end
    if s.worker == nil and s.tWorkerArea ~= nil then
      s.tWorkerArea.nEnd = s.nClock
      s.tWorkerArea = nil
    end
  end
  for i = #s.tRemoteAreas, 1, -1 do
    local nEnd = s.tRemoteAreas[i].nEnd
    if nEnd ~= nil and s.nClock - nEnd > c_nRemoteAreaKeep then
      table.remove(s.tRemoteAreas, i)
    end
  end
  -- No settle while a remote build/region job is in flight: its guard can drop mid-job (editor route), and a local
  -- settle fired mid "apply path region" crashed the Client (AV +0x1B1A5C3). It settles once the job ends.
  if Bridge.IsApplying() or s.nClock < s.nSettleHoldUntil or s.tWorkerArea ~= nil then
    return
  end

  -- Commit messages can land after the commit token completes; they settle on their own.
  local bLocal = TakeOwnTouched() or #s.tTouched > 0
  for i = #s.tCommitTokens, 1, -1 do
    if s.rawUndo.IsOperationComplete(s.tCommitTokens[i]) then
      table.remove(s.tCommitTokens, i)
      bLocal = true
    end
  end
  if s.nUndoRedoTimer ~= nil then
    s.nUndoRedoTimer = s.nUndoRedoTimer - _nDeltaTime
    if s.nUndoRedoTimer <= 0 then
      s.nUndoRedoTimer = nil
      s.bUndoSettle = true
      bLocal = true
    end
  end
  if bLocal or #s.tRemoteTouched > 0 then
    ProcessSettled(_bSending, bLocal)
  end
end
