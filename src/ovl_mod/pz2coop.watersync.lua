-- Water (lakes) sync: detects added and removed lakes and replays them with vanilla's lake APIs.
--   detect:  MsgType_LakeUpdateMessage marks a dirty flag; after a quiet window (with undo free), we diff
--            gameterrain:GetAllLakes() against our snapshot.
--   capture: gameterrain:FindLakeRefillPoint(nLakeID) + gameterrain:GetLakeRespawnProperties(nLakeID)
--            (the exact pair TerrainEditMode.AsyncRespawnLakes uses, editors.terrain.terraineditmode.lua:3583).
--   apply:   add = TerrainEditMode.AsyncCreateLake recipe (PreviewLakeAddition -> IsPreviewLakeAdditionDone ->
--            CreateLakeAddOperationFromLakePreview -> undo preview/commit -> ResetPreviewLakeAddition);
--            remove = gameterrain:FindLakesWithSphereCheck(vPos, r) -> CreateLakeRemoveOperation -> commit.
-- Packet 0x22 (ACTION_PATH_STAMP, JSON): {k = "water", op = "add"|"remove"|"look", x, y, z (cm), ...}.
--   look:    a standing lake's colour, clarity, particles or surface changed in its info panel ("tropical", ...); applied
--            with the panel's own CreateLakeModifyOperation (components.ui.lakeinfopopup.lua, _RequestModify).
-- Plumbing (water treatment pipes and junctions, BLD-04) travels as k = "plumb"; see the plumbing section.
-- ox (cm, solo loopback only): receiver shifts x by ox.
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local tonumber = global.tonumber
local rawget = global.rawget
local rawset = global.rawset
local type = global.type
local next = global.next
local coroutine = global.coroutine
local setmetatable = global.setmetatable
local require = global.require
local Vector3 = require("Vector3")
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")

local WaterSync = module(...)

local c_nRegionPacket = 0x22
local c_nStartupIgnore = 5.0
local c_nQuiet = 0.5
local c_nIgnoreAfterApply = 1.5
local c_nEchoRadiusCm = 200 -- 2 m: lakes arriving near a just-applied point are echoes
local c_nEchoWindow = 10.0
local c_nLookInterval = 1.0
local c_nRemoveSearchRadiusM = 3.0
local c_nPreviewTimeout = 10.0 -- seconds to wait for IsPreviewLakeAdditionDone
local c_nLogLimit = 300
local c_sDefaultPrefab = "Lake"
local c_sDefaultSurface = "CalmWaterSurface"
local c_sDefaultUnderside = "CalmWaterUnderside"

local s = {
  bInstalled = false,
  bSeeded = false,
  bDirty = false,
  bSending = false,
  nClock = 0,
  nStartedAt = 0,
  nLastChange = -1,
  nIgnoreUntil = -1,
  nLogs = 0,
  fnReceiver = nil,
  tKnown = {}, -- nLakeID -> {x, y, z (cm), tProps = packed properties}
  tLooks = {}, -- nLakeID -> {sSent, sLast} text forms of its look
  nLookAt = 0,
  tRecentRemote = {}, -- {x, y, z (cm), nTime}
  tPlumb = {}, -- queued remote plumbing ops {d = packet, nAt}
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("water sync: " .. _s)
  end
end

local Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

local IsFinite = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

local IsSafeIdent = function(_v)
  return type(_v) == "string" and #_v > 0 and #_v <= 64 and string.match(_v, "^[%w_]+$") ~= nil
end

local Vec3 = function(_v)
  local bOk, x, y, z = pcall(function()
    return _v:GetX(), _v:GetY(), _v:GetZ()
  end)
  if bOk and IsFinite(x) and IsFinite(y) and IsFinite(z) then
    return x, y, z
  end
  return nil
end

local Arr = function(_a, _b, _c)
  local t = setmetatable({}, api.json.GetArrayMetatable())
  t[1], t[2], t[3] = _a, _b, _c
  return t
end

local PackTable = function(_t)
  if type(_t) ~= "table" then
    return nil
  end
  local tOut = {}
  for k, v in pairs(_t) do
    if IsSafeIdent(k) then
      local x, y, z = Vec3(v)
      if x ~= nil then
        tOut[k] = Arr(x, y, z)
      elseif IsFinite(v) or type(v) == "boolean" or IsSafeIdent(v) then
        tOut[k] = v
      end
    end
  end
  return next(tOut) ~= nil and tOut or nil
end

local UnpackTable = function(_t)
  if type(_t) ~= "table" then
    return nil
  end
  local tOut, nKeys = {}, 0
  for k, v in pairs(_t) do
    nKeys = nKeys + 1
    if nKeys > 16 then
      break
    end
    if IsSafeIdent(k) then
      if type(v) == "table" and IsFinite(v[1]) and IsFinite(v[2]) and IsFinite(v[3]) then
        tOut[k] = Vector3:new(v[1], v[2], v[3])
      elseif IsFinite(v) or type(v) == "boolean" or IsSafeIdent(v) then
        tOut[k] = v
      end
    end
  end
  return next(tOut) ~= nil and tOut or nil
end

-- The look of a lake: only the fields the info panel changes, each of its own type.
local c_tLookFields = {"vAbsorptionColour", "nAbsorption", "vFogColour", "nFogging", "bUseNaturalColour", "vMistColour",
  "nMist", "nBubbles", "nMotes"}
local c_nLookMax = 10.0
local PackLook = function(_tSnap)
  local t = {}
  for _, sKey in ipairs(c_tLookFields) do
    local v = nil
    if _tSnap.col ~= nil then
      v = _tSnap.col[sKey]
    end
    if v == nil and _tSnap.part ~= nil then
      v = _tSnap.part[sKey]
    end
    t[sKey] = v
  end
  return t
end

-- A received look as the engine takes it; anything of the wrong type or size is left out.
local UnpackLook = function(_t)
  local tOut = {}
  for _, sKey in ipairs(type(_t) == "table" and c_tLookFields or {}) do
    local v, sType = _t[sKey], string.sub(sKey, 1, 1)
    if sType == "b" and type(v) == "boolean" then
      tOut[sKey] = v
    elseif sType == "n" and IsFinite(v) then
      tOut[sKey] = math.max(0, math.min(v, c_nLookMax))
    elseif sType == "v" and type(v) == "table" and IsFinite(v[1]) and IsFinite(v[2]) and IsFinite(v[3]) then
      tOut[sKey] = Vector3:new(math.max(0, math.min(v[1], c_nLookMax)), math.max(0, math.min(v[2], c_nLookMax)),
        math.max(0, math.min(v[3], c_nLookMax)))
    end
  end
  return tOut
end

-- Text form of a look, to 0.001, to see whether it changed.
local LookSig = function(_tSnap)
  local tLook, tOut = PackLook(_tSnap), {tostring(_tSnap.surf), tostring(_tSnap.under)}
  for _, sKey in ipairs(c_tLookFields) do
    local v = tLook[sKey]
    if type(v) == "table" then
      v = string.format("%.3f,%.3f,%.3f", v[1], v[2], v[3])
    elseif type(v) == "number" then
      v = string.format("%.3f", v)
    end
    table.insert(tOut, tostring(v))
  end
  return table.concat(tOut, "|")
end

-- ---- lake inspection -------------------------------------------------------------------------------------
local IsAquariumLake = function(_nLakeID)
  local bOk, bAq = pcall(function()
    local tWorld = api.world.GetWorldAPIs()
    if tWorld.facilities == nil or tWorld.habitat == nil or tWorld.habitat.GetAquariumLake == nil then
      return false
    end
    local tHabs = tWorld.facilities:GetAllHabitatsEntityIDs()
    if type(tHabs) ~= "table" then
      return false
    end
    for _, nHabEnt in pairs(tHabs) do
      if tWorld.habitat:IsAquarium(nHabEnt) and tWorld.habitat:GetAquariumLake(nHabEnt) == _nLakeID then
        return true
      end
    end
    return false
  end)
  return bOk and bAq == true
end

local FindAquariumAt = function(_vPos)
  local bOk, nHabEnt = pcall(function()
    local tWorld = api.world.GetWorldAPIs()
    local habitat = tWorld.habitat
    if habitat == nil then
      return nil
    end
    if habitat.GetHabitatContainingPoint ~= nil then
      local nFound = habitat:GetHabitatContainingPoint(_vPos, true, 0.5)
      if nFound ~= nil and habitat:IsAquarium(nFound) then
        return nFound
      end
    end
    if tWorld.facilities ~= nil and tWorld.habitatboundary ~= nil then
      local tHabs = tWorld.facilities:GetAllHabitatsEntityIDs()
      local nBest, nBestD2 = nil, 25.0 * 25.0
      local px, pz = _vPos:GetX(), _vPos:GetZ()
      for _, nEnt in pairs(tHabs or {}) do
        if habitat:IsAquarium(nEnt) then
          local nHabID = habitat:GetHabitatIDFromEntityID(nEnt)
          local tObjs = nHabID ~= nil and tWorld.habitatboundary:GetBoundaryObjectsForHabitat(nHabID) or nil
          local sx, sz, nPts = 0, 0, 0
          for oPost in pairs((tObjs and tObjs.tControlPosts) or {}) do
            local d = oPost:GetAllData()
            local x, _, z = Vec3(d and d.vPos)
            if x ~= nil then
              sx, sz, nPts = sx + x, sz + z, nPts + 1
            end
          end
          if nPts > 0 then
            local dx, dz = (sx / nPts) - px, (sz / nPts) - pz
            local d2 = dx * dx + dz * dz
            if d2 < nBestD2 then
              nBestD2 = d2
              nBest = nEnt
            end
          end
        end
      end
      return nBest
    end
    return nil
  end)
  return bOk and nHabEnt or nil
end

local SnapshotLake = function(_gameterrain, _nLakeID)
  local bPt, vFill = pcall(function()
    return _gameterrain:FindLakeRefillPoint(_nLakeID)
  end)
  local x, y, z = nil, nil, nil
  if bPt and vFill ~= nil then
    x, y, z = Vec3(vFill)
  end
  if x == nil then
    return nil
  end
  local bProp, tRespawn = pcall(function()
    return _gameterrain:GetLakeRespawnProperties(_nLakeID)
  end)
  tRespawn = (bProp and type(tRespawn) == "table") and tRespawn or {}
  local tCol = tRespawn.tColourData
  if tCol == nil then
    local bCol, tGot = pcall(function() return _gameterrain:GetLakeColourData(_nLakeID) end)
    if bCol and type(tGot) == "table" then
      tCol = tGot
    end
  end
  local tPart = tRespawn.tParticleData
  if tPart == nil then
    local bPart, tGot = pcall(function() return _gameterrain:GetLakeParticleData(_nLakeID) end)
    if bPart and type(tGot) == "table" then
      tPart = tGot
    end
  end
  return {
    x = Cm(x),
    y = Cm(y),
    z = Cm(z),
    aq = IsAquariumLake(_nLakeID) or nil,
    prefab = IsSafeIdent(tRespawn.sPrefabName) and tRespawn.sPrefabName or c_sDefaultPrefab,
    surf = IsSafeIdent(tRespawn.sSurfaceMaterialName) and tRespawn.sSurfaceMaterialName or c_sDefaultSurface,
    under = IsSafeIdent(tRespawn.sUndersideMaterialName) and tRespawn.sUndersideMaterialName or c_sDefaultUnderside,
    clean = IsFinite(tRespawn.nCleanliness) and tRespawn.nCleanliness or 1.0,
    temp = IsFinite(tRespawn.nTemperature) and tRespawn.nTemperature or nil,
    col = PackTable(tCol),
    part = PackTable(tPart),
  }
end

local ListLakes = function()
  local gameterrain = api.world.GetWorldAPIs().gameterrain
  local bOk, tLakes = pcall(function()
    return gameterrain:GetAllLakes()
  end)
  if not bOk or type(tLakes) ~= "table" then
    return nil, gameterrain
  end
  return tLakes, gameterrain
end

local RefreshSnapshot = function()
  local tLakes, gameterrain = ListLakes()
  if tLakes == nil then
    return false
  end
  local tNew = {}
  for _, nLakeID in ipairs(tLakes) do
    local tSnap = SnapshotLake(gameterrain, nLakeID)
    if tSnap ~= nil then
      tNew[nLakeID] = tSnap
    end
  end
  s.tKnown = tNew
  s.bSeeded = true
  return true
end

-- After a remote lake job: only the lakes that job made or removed are learned. _tBefore: the lakes that stood when it
-- started. A lake the player made or removed around it stays unknown, so the next diff sends it.
local LearnRemote = function(_tBefore)
  local tLakes, gameterrain = ListLakes()
  if tLakes == nil then
    return
  end
  local tNow = {}
  for _, nLakeID in ipairs(tLakes) do
    tNow[nLakeID] = true
    if not _tBefore[nLakeID] and s.tKnown[nLakeID] == nil then
      s.tKnown[nLakeID] = SnapshotLake(gameterrain, nLakeID)
    end
  end
  for nLakeID in pairs(_tBefore) do
    if not tNow[nLakeID] then
      s.tKnown[nLakeID] = nil
    end
  end
  s.bDirty = true
  s.nLastChange = s.nClock
end

local LakeSet = function()
  local t = {}
  for _, nLakeID in ipairs(ListLakes() or {}) do
    t[nLakeID] = true
  end
  return t
end

-- ---- echo suppression ------------------------------------------------------------------------------------
local NoteRemote = function(_sOp, _x, _y, _z)
  table.insert(s.tRecentRemote, {sOp = _sOp, x = _x, y = _y, z = _z, nTime = s.nClock})
end

-- Only the same action: emptying a lake a partner made a moment ago is an own edit.
local IsRemoteEcho = function(_sOp, _x, _y, _z)
  local nR2 = c_nEchoRadiusCm * c_nEchoRadiusCm
  for _, tEntry in ipairs(s.tRecentRemote) do
    local dx, dy, dz = tEntry.x - _x, tEntry.y - _y, tEntry.z - _z
    if tEntry.sOp == _sOp and dx * dx + dy * dy + dz * dz <= nR2 then
      return true
    end
  end
  return false
end

-- ---- apply (runs on BuildSync's job queue inside Bridge.BeginApply/EndApply) -----------------------------
local Yielding_CommitChangeList = function(_oChangeList, _fnExtraCheck)
  local undo = api.undo
  if not BuildSync.IsUndoFree() then
    BuildSync.RequestRetry()
    return nil
  end
  local busyToken, previewToken = undo.PreviewChangeList(_oChangeList)
  while not undo.IsOperationComplete(busyToken) do
    coroutine.yield()
  end
  local bCanCommit = undo.CanCommitPreview(previewToken)
  while bCanCommit == nil do
    coroutine.yield()
    bCanCommit = undo.CanCommitPreview(previewToken)
  end
  if bCanCommit and _fnExtraCheck ~= nil then
    bCanCommit = _fnExtraCheck() == true
  end
  local waitToken = bCanCommit and undo.CommitPreview(previewToken) or undo.CancelPreview(previewToken)
  while not undo.IsOperationComplete(waitToken) do
    coroutine.yield()
  end
  undo.Checkpoint({sMode = "PZ2Coop"})
  BuildSync.ClearUndoHistory() -- deferred while the player's terrain stroke runs
  return bCanCommit
end

-- Vanilla recipe: TerrainEditMode.AsyncCreateLake (editors.terrain.terraineditmode.lua:3730-3756),
-- plus HabitatGateInfoPopUp FillAquarium (components.ui.habitatgateinfopopup.lua:3531) for aquarium water.
local Job_ApplyAddLake = function(_tData)
  local tWorld = api.world.GetWorldAPIs()
  local gameterrain = tWorld.gameterrain
  local xCm = _tData.x + (_tData.ox or 0)
  local yCm, zCm = _tData.y, _tData.z
  local vFill = Vector3:new(xCm / 100, yCm / 100, zCm / 100)
  local sPrefab = IsSafeIdent(_tData.prefab) and _tData.prefab or c_sDefaultPrefab
  local sSurf = IsSafeIdent(_tData.surf) and _tData.surf or c_sDefaultSurface
  local sUnder = IsSafeIdent(_tData.under) and _tData.under or c_sDefaultUnderside
  local nClean = IsFinite(_tData.clean) and _tData.clean or 1.0
  local nTemp = IsFinite(_tData.temp) and _tData.temp or nil
  local tCol = UnpackTable(_tData.col)
  local tPart = UnpackTable(_tData.part)

  if not BuildSync.IsUndoFree() then
    BuildSync.RequestRetry()
    return
  end
  -- A retry: only a lake that was not here before the first attempt is this one.
  local tBefore = LakeSet()
  if _tData.tBefore == nil then
    _tData.tBefore = tBefore
  elseif BuildSync.IsRetry() then
    local bFound, tLakes = pcall(gameterrain.FindLakesWithSphereCheck, gameterrain, vFill, c_nRemoveSearchRadiusM)
    for _, nLakeID in ipairs(bFound and type(tLakes) == "table" and tLakes or {}) do
      if not _tData.tBefore[nLakeID] then
        BuildSync.Count("already there")
        return
      end
    end
  end
  NoteRemote("add", xCm, yCm, zCm)
  BuildSync.Breadcrumb(string.format("apply water add at %.1f,%.1f,%.1f (aq=%s)", xCm / 100, yCm / 100, zCm / 100,
    tostring(_tData.aq == true)))

  if _tData.aq == true and tWorld.habitat ~= nil and tWorld.habitat.FillAquarium ~= nil then
    local nAqEnt = FindAquariumAt(vFill)
    if nAqEnt ~= nil then
      local bFilled = false
      local bAqOk, sAqErr = pcall(function()
        if tWorld.habitat:GetAquariumLake(nAqEnt) ~= nil then
          bFilled = true
          return
        end
        tWorld.habitat:FillAquarium(nAqEnt)
        local nStart = s.nClock
        while s.nClock - nStart < c_nPreviewTimeout do
          local bRes = tWorld.habitat:GetAquariumFillResult(nAqEnt)
          if bRes ~= nil then
            bFilled = bRes == true
            return
          end
          coroutine.yield()
        end
        bFilled = tWorld.habitat:GetAquariumLake(nAqEnt) ~= nil
      end)
      if not bAqOk then
        Log("aquarium fill error: " .. tostring(sAqErr))
      end
      s.nIgnoreUntil = s.nClock + c_nIgnoreAfterApply
      LearnRemote(tBefore)
      if bFilled then
        BuildSync.Count("applied water add")
      else
        BuildSync.Fail("water")
      end
      Log(string.format("remote aquarium fill entity=%s at (%.1f,%.1f,%.1f) %s", tostring(nAqEnt),
        xCm / 100, yCm / 100, zCm / 100, bFilled and "applied" or "rejected"))
      return
    end
  end

  local bCommitted, bTaken = false, false
  local bOk, sError = pcall(function()
    gameterrain:PreviewLakeAddition(vFill, sPrefab, sSurf, sUnder, nClean, nTemp, tCol, tPart)
    local nStart = s.nClock
    while not gameterrain:IsPreviewLakeAdditionDone() do
      if s.nClock - nStart > c_nPreviewTimeout then
        Log("lake preview timed out")
        return
      end
      coroutine.yield()
    end
    if not gameterrain:IsPreviewLakeAdditionCommitableInTheory() then
      Log(string.format("lake add at (%.1f,%.1f,%.1f) not commitable in theory", xCm / 100, yCm / 100, zCm / 100))
      return
    end
    local oChangeList = gameterrain:CreateLakeAddOperationFromLakePreview(false)
    if oChangeList == nil then
      Log("CreateLakeAddOperationFromLakePreview returned nil")
      return
    end
    local bRes = Yielding_CommitChangeList(oChangeList, function()
      return gameterrain:IsPreviewLakeAdditionCommitableInPractice()
    end)
    bCommitted, bTaken = bRes == true, bRes == nil
  end)
  pcall(function()
    gameterrain:ResetPreviewLakeAddition()
  end)
  if not bOk then
    Log("lake add error: " .. tostring(sError))
  end
  s.nIgnoreUntil = s.nClock + c_nIgnoreAfterApply
  LearnRemote(tBefore)
  if bTaken then
    return -- Yielding_CommitChangeList asked for a retry
  end
  if bCommitted then
    BuildSync.Count("applied water add")
  else
    BuildSync.Fail("water")
  end
  Log(string.format("remote water add at (%.1f,%.1f,%.1f) %s", xCm / 100, yCm / 100, zCm / 100,
    bCommitted and "applied" or "rejected"))
end

-- Vanilla recipe: LakeInfoPopUp / TerrainEditMode lake removal (components.ui.lakeinfopopup.lua:626).
local Job_ApplyRemoveLake = function(_tData)
  local gameterrain = api.world.GetWorldAPIs().gameterrain
  local xCm = _tData.x + (_tData.ox or 0)
  local yCm, zCm = _tData.y, _tData.z
  local vPos = Vector3:new(xCm / 100, yCm / 100, zCm / 100)
  if not BuildSync.IsUndoFree() then
    BuildSync.RequestRetry()
    return
  end
  NoteRemote("remove", xCm, yCm, zCm)
  BuildSync.Breadcrumb(string.format("apply water remove at %.1f,%.1f,%.1f", xCm / 100, yCm / 100, zCm / 100))

  local bFound, tLakes = pcall(function()
    return gameterrain:FindLakesWithSphereCheck(vPos, c_nRemoveSearchRadiusM)
  end)
  local nLakeID = (bFound and type(tLakes) == "table") and tLakes[1] or nil
  if nLakeID == nil then
    -- Fallback: nearest known lake within search radius
    local nBestDist = (c_nRemoveSearchRadiusM * 100) ^ 2
    for id, tSnap in pairs(s.tKnown) do
      local dx, dy, dz = tSnap.x - xCm, tSnap.y - yCm, tSnap.z - zCm
      local d2 = dx * dx + dy * dy + dz * dz
      if d2 <= nBestDist then
        nBestDist = d2
        nLakeID = id
      end
    end
  end
  if nLakeID == nil then
    Log(string.format("remote water remove: found no lake near (%.1f,%.1f,%.1f)", xCm / 100, yCm / 100, zCm / 100))
    return
  end
  local tBefore = LakeSet()
  local bOp, oChangeList = pcall(function()
    return gameterrain:CreateLakeRemoveOperation(nLakeID)
  end)
  if not bOp or oChangeList == nil then
    Log("CreateLakeRemoveOperation failed: " .. tostring(oChangeList))
    BuildSync.Fail("water removal")
    return
  end
  local bCommitted = Yielding_CommitChangeList(oChangeList)
  if bCommitted == nil then
    return
  end
  s.nIgnoreUntil = s.nClock + c_nIgnoreAfterApply
  LearnRemote(tBefore)
  if bCommitted then
    BuildSync.Count("applied water remove")
  else
    BuildSync.Fail("water removal")
  end
  Log(string.format("remote water remove lake %s at (%.1f,%.1f,%.1f) %s", tostring(nLakeID),
    xCm / 100, yCm / 100, zCm / 100, bCommitted and "applied" or "rejected"))
end

-- A friend changed the look of a lake that stands here too.
local Job_ApplyLakeLook = function(_tData)
  if not BuildSync.IsUndoFree() then
    BuildSync.RequestRetry()
    return
  end
  local gameterrain = api.world.GetWorldAPIs().gameterrain
  local xCm = _tData.x + (_tData.ox or 0)
  local bFound, tLakes = pcall(gameterrain.FindLakesWithSphereCheck, gameterrain,
    Vector3:new(xCm / 100, _tData.y / 100, _tData.z / 100), c_nRemoveSearchRadiusM)
  local nLakeID = bFound and type(tLakes) == "table" and tLakes[1] or nil
  if nLakeID == nil then
    Log(string.format("remote water look: no lake near (%.1f,%.1f,%.1f)", xCm / 100, _tData.y / 100, _tData.z / 100))
    BuildSync.Fail("water")
    return
  end
  local tEntries = UnpackLook(_tData.look)
  if IsSafeIdent(_tData.surf) and IsSafeIdent(_tData.under) then
    tEntries.sSurfaceMaterialName, tEntries.sUndersideMaterialName = _tData.surf, _tData.under
  end
  if next(tEntries) == nil then
    Log("water look packet without a look dropped")
    return
  end
  BuildSync.Breadcrumb(string.format("apply water look at %.1f,%.1f,%.1f", xCm / 100, _tData.y / 100, _tData.z / 100))
  local tBefore = LakeSet()
  local bOp, oChangeList = pcall(gameterrain.CreateLakeModifyOperation, gameterrain, nLakeID, tEntries)
  if not bOp or oChangeList == nil then
    Log("CreateLakeModifyOperation failed: " .. tostring(oChangeList))
    BuildSync.Fail("water")
    return
  end
  local bCommitted = Yielding_CommitChangeList(oChangeList)
  if bCommitted == nil then
    return
  end
  LearnRemote(tBefore)
  if LakeSet()[nLakeID] then
    s.tKnown[nLakeID] = SnapshotLake(gameterrain, nLakeID)
    s.tLooks[nLakeID] = nil -- learned again, not sent back
  end
  if bCommitted then
    BuildSync.Count("applied water look")
  else
    BuildSync.Fail("water")
  end
  Log(string.format("remote water look lake %s %s", tostring(nLakeID), bCommitted and "applied" or "rejected"))
end

-- ---- detection & diff ------------------------------------------------------------------------------------
local WaterArea = function(_t)
  if _t == nil or not (IsFinite(_t.x) and IsFinite(_t.z)) then
    return nil
  end
  return BuildSync.AreaAround ~= nil and BuildSync.AreaAround(_t.x, _t.z, 300) or
    {x0 = _t.x - 300, x1 = _t.x + 300, z0 = _t.z - 300, z1 = _t.z + 300}
end

local BuildAddPacket = function(_tSnap)
  return {
    k = "water",
    op = "add",
    x = _tSnap.x,
    y = _tSnap.y,
    z = _tSnap.z,
    aq = _tSnap.aq,
    prefab = _tSnap.prefab,
    surf = _tSnap.surf,
    under = _tSnap.under,
    clean = _tSnap.clean,
    temp = _tSnap.temp,
    col = _tSnap.col,
    part = _tSnap.part,
  }
end

-- Own undo/redo replay for water: runs both locally and over the network so Ctrl+Z survives partner builds.
local ReplayWater = function(_tSnap, _bAdd)
  local tArea = WaterArea(_tSnap)
  if _bAdd then
    local tPkt = BuildAddPacket(_tSnap)
    Bridge.SendPacket(c_nRegionPacket, nil, tPkt)
    BuildSync.QueueRemote(function() Job_ApplyAddLake(tPkt) end, false, false, tArea)
  else
    local tPkt = {k = "water", op = "remove", x = _tSnap.x, y = _tSnap.y, z = _tSnap.z}
    Bridge.SendPacket(c_nRegionPacket, nil, tPkt)
    BuildSync.QueueRemote(function() Job_ApplyRemoveLake(tPkt) end, false, false, tArea)
  end
end

-- The game announces no look change (live: lake_look), so the looks are read once a second. A new one goes out once it
-- stands still for a round (sliders). The first look seen of a lake is only learned.
local ReadLook = function(_gameterrain, _nLakeID)
  local tMat = _gameterrain:GetLakeMaterialData(_nLakeID)
  return {col = PackTable(_gameterrain:GetLakeColourData(_nLakeID)), part = PackTable(_gameterrain:GetLakeParticleData(_nLakeID)),
    surf = tMat ~= nil and tMat.sSurfaceMaterialName or nil, under = tMat ~= nil and tMat.sUndersideMaterialName or nil}
end

local StepLooks = function()
  local tLakes, gameterrain = ListLakes()
  local tNow = {}
  for _, nLakeID in ipairs(tLakes or {}) do
    local bOk, tRead = pcall(ReadLook, gameterrain, nLakeID)
    if bOk then
      local sSig, tOld = LookSig(tRead), s.tLooks[nLakeID]
      tNow[nLakeID] = {sSent = tOld ~= nil and tOld.sSent or sSig, sLast = sSig}
      local tSnap = s.tKnown[nLakeID]
      if tOld ~= nil and tSnap ~= nil and sSig ~= tOld.sSent and sSig == tOld.sLast then
        tNow[nLakeID].sSent = sSig
        tSnap.col, tSnap.part, tSnap.surf, tSnap.under = tRead.col, tRead.part, tRead.surf or tSnap.surf,
          tRead.under or tSnap.under
        BuildSync.Count("sent water look")
        Log(string.format("local water look lake %s at (%.1f,%.1f,%.1f)", tostring(nLakeID), tSnap.x / 100, tSnap.y / 100,
          tSnap.z / 100))
        Bridge.SendPacket(c_nRegionPacket, nil, {k = "water", op = "look", x = tSnap.x, y = tSnap.y, z = tSnap.z,
          look = PackLook(tRead), surf = tRead.surf, under = tRead.under})
      end
    end
  end
  s.tLooks = tNow
end

local ProcessDiff = function()
  local tLakes, gameterrain = ListLakes()
  if tLakes == nil then
    return
  end
  local tCurrent = {}
  for _, nLakeID in ipairs(tLakes) do
    tCurrent[nLakeID] = true
  end

  -- Removed lakes
  for nLakeID, tOld in pairs(s.tKnown) do
    if not tCurrent[nLakeID] then
      s.tKnown[nLakeID] = nil
      if not IsRemoteEcho("remove", tOld.x, tOld.y, tOld.z) then
        BuildSync.Count("sent water remove")
        Log(string.format("local water remove lake %s at (%.1f,%.1f,%.1f)", tostring(nLakeID),
          tOld.x / 100, tOld.y / 100, tOld.z / 100))
        Bridge.SendPacket(c_nRegionPacket, nil, {
          k = "water", op = "remove", x = tOld.x, y = tOld.y, z = tOld.z,
        })
        if BuildSync.JournalRegion ~= nil then
          local tSnapCopy = tOld
          BuildSync.JournalRegion("water", {
            tArea = WaterArea(tSnapCopy),
            fnReplay = function(_bUndo) ReplayWater(tSnapCopy, _bUndo) end,
          })
        end
      end
    end
  end

  -- Added lakes
  for nLakeID in pairs(tCurrent) do
    if s.tKnown[nLakeID] == nil then
      local tSnap = SnapshotLake(gameterrain, nLakeID)
      if tSnap ~= nil then
        s.tKnown[nLakeID] = tSnap
        if BuildSync.InPremadeLake(tSnap.x, tSnap.z) then
          -- Lakes of a premade blueprint (aquarium water) travel inside it (BuildSync k = "bp").
          Log("lakes of a premade blueprint learned, not sent")
          -- An own premade's water joins the premade's undo step, so Ctrl+Z removes it on both PCs (BLD-19).
          if not BuildSync.IsPremadeRemote() and BuildSync.JournalRegion ~= nil then
            local tSnapCopy = tSnap
            local fnReplay = function(_bUndo) ReplayWater(tSnapCopy, not _bUndo) end
            if not BuildSync.JournalFollowUp(nil, WaterArea(tSnapCopy), fnReplay) then
              BuildSync.JournalRegion("water", {tArea = WaterArea(tSnapCopy), fnReplay = fnReplay})
            end
          end
        elseif not IsRemoteEcho("add", tSnap.x, tSnap.y, tSnap.z) then
          BuildSync.Count("sent water add")
          Log(string.format("local water add lake %s (%s) at (%.1f,%.1f,%.1f)", tostring(nLakeID),
            tSnap.surf, tSnap.x / 100, tSnap.y / 100, tSnap.z / 100))
          Bridge.SendPacket(c_nRegionPacket, nil, BuildAddPacket(tSnap))
          if BuildSync.JournalRegion ~= nil then
            local tSnapCopy = tSnap
            local fnReplay = function(_bUndo) ReplayWater(tSnapCopy, not _bUndo) end
            -- An aquarium's own fill belongs to the wall edit that closed it.
            if not (tSnap.aq and BuildSync.JournalFollowUp("fence", WaterArea(tSnapCopy), fnReplay)) then
              BuildSync.JournalRegion("water", {tArea = WaterArea(tSnapCopy), fnReplay = fnReplay})
            end
          end
        end
      end
    end
  end
end

local OnLakeUpdate = function()
  if not s.bSending or s.nClock < s.nStartedAt + c_nStartupIgnore then
    return
  end
  s.bDirty = true
  s.nLastChange = s.nClock
end

-- ---- plumbing (water treatment pipes) --------------------------------------------------------------------
-- The plumbing tool works outside the undo system (editors.plumbing.plumbingeditmode.lua): a junction is
-- api.entity.InstantiatePrefab("PlumbingJunction"), a pipe is park:PlumbingAddPipe(left, right) between two
-- nodes, deleting is api.entity.DestroyEntity (junction) or park:PlumbingRemovePipe. Pumps and filters are
-- placement parts (BuildSync). Nodes have no shared ID, so each end is addressed by its world position (rule 3).
-- Packet 0x22 {k = "plumb", op = "junction" (px,py,pz) | "pipe" / "unpipe" (ax..az, bx..bz) | "unjunction"
-- (px,py,pz)}, positions in cm.
local c_nNodeMatchM = 0.5
local c_nPlumbTimeout = 30.0 -- a pipe whose end node (e.g. a pump still being placed) never appears is dropped
local c_sPlumbHook = "__PZ2CoopPlumbHook"

local NodePos = function(_nEntity)
  local bOk, x, y, z = pcall(function()
    local v = api.world.GetWorldAPIs().transform:CalculateWorldPosition(_nEntity)
    return v:GetX(), v:GetY(), v:GetZ()
  end)
  if bOk and IsFinite(x) and IsFinite(y) and IsFinite(z) then
    return Cm(x), Cm(y), Cm(z)
  end
  return nil
end

-- The plumbing node nearest to (x, y, z) in cm within c_nNodeMatchM, found the way the tool hovers one
-- (spatial Flag_Plumbing hit, resolved with park:GetPlumbingNodeFromSpatial).
local FindNode = function(_x, _y, _z)
  local tWorld = api.world.GetWorldAPIs()
  local park, spatial = tWorld.park, tWorld.spatial
  local bOk, tHits = pcall(spatial.SphereQuery, spatial, Vector3:new(_x / 100, _y / 100, _z / 100), c_nNodeMatchM + 2,
    spatial.Flag_Plumbing, 0, 64)
  if not bOk or type(tHits) ~= "table" then
    return nil
  end
  local nBest, nBestD2 = nil, (c_nNodeMatchM * 100) ^ 2
  for _, e in ipairs(tHits) do
    local nNode = nil
    pcall(function()
      if park:IsPlumbingNode(e) then
        nNode = e
      else
        nNode = park:GetPlumbingNodeFromSpatial(e)
      end
    end)
    if type(nNode) == "number" then
      local x, y, z = NodePos(nNode)
      if x ~= nil then
        local nD2 = (x - _x) ^ 2 + (y - _y) ^ 2 + (z - _z) ^ 2
        if nD2 <= nBestD2 then
          nBest, nBestD2 = nNode, nD2
        end
      end
    end
  end
  return nBest
end

local SendPlumb = function(_tData)
  if not s.bInstalled or not s.bSending then
    return -- the tool's own methods: a remote op never runs them
  end
  _tData.k = "plumb"
  BuildSync.Count("sent plumb " .. _tData.op)
  Log("local plumbing " .. _tData.op)
  Bridge.SendOwnEdit(c_nRegionPacket, nil, _tData)
end

-- Wraps the vanilla tool's own methods on its module table (instances look them up through the class), re-checked
-- every frame because the game re-runs module files.
local HookPlumbing = function()
  local bOk, Mode = pcall(require, "Editors.Plumbing.PlumbingEditMode")
  if not bOk or type(Mode) ~= "table" or rawget(Mode, c_sPlumbHook) ~= nil then
    return
  end
  local fnJunction, fnConnect, fnDelete = rawget(Mode, "_InstantiateJunction"), rawget(Mode, "_ConnectNodes"),
    rawget(Mode, "_OnDelete")
  if type(fnJunction) ~= "function" or type(fnConnect) ~= "function" or type(fnDelete) ~= "function" then
    return
  end
  rawset(Mode, c_sPlumbHook, true)
  rawset(Mode, "_InstantiateJunction", function(_self, _vPos, ...)
    local nJunction = fnJunction(_self, _vPos, ...)
    if nJunction ~= nil then
      pcall(function()
        SendPlumb({op = "junction", px = Cm(_vPos:GetX()), py = Cm(_vPos:GetY()), pz = Cm(_vPos:GetZ())})
      end)
    end
    return nJunction
  end)
  rawset(Mode, "_ConnectNodes", function(_self, _nLeft, _nRight, ...)
    local bAdded, v2 = fnConnect(_self, _nLeft, _nRight, ...)
    if bAdded then
      pcall(function()
        local ax, ay, az = NodePos(_nLeft)
        local bx, by, bz = NodePos(_nRight)
        if ax ~= nil and bx ~= nil then
          SendPlumb({op = "pipe", ax = ax, ay = ay, az = az, bx = bx, by = by, bz = bz})
        end
      end)
    end
    return bAdded, v2
  end)
  rawset(Mode, "_OnDelete", function(_self, _nEntity, ...)
    -- Read before the delete: afterwards the junction or pipe is gone.
    local tSend = nil
    pcall(function()
      local tWorld = api.world.GetWorldAPIs()
      local park = tWorld.park
      if _nEntity == nil or tWorld.editors:GetIsTutorialActive() then
        return
      end
      if park:IsPlumbingNode(_nEntity) then
        if park:GetPlumbingNodeType(_nEntity) == park.PlumbingNodeType_Junction then
          local px, py, pz = NodePos(_nEntity)
          tSend = px ~= nil and {op = "unjunction", px = px, py = py, pz = pz} or nil
        end
        return
      end
      local nLeft, nRight = park:PlumbingGetPipeFromSpatial(_nEntity)
      if nLeft ~= nil and nRight ~= nil then
        local ax, ay, az = NodePos(nLeft)
        local bx, by, bz = NodePos(nRight)
        tSend = (ax ~= nil and bx ~= nil) and {op = "unpipe", ax = ax, ay = ay, az = az, bx = bx, by = by, bz = bz} or nil
      end
    end)
    -- Sent first: the vanilla delete may raise after removing a junction (it then looks up a pipe on it).
    if tSend ~= nil then
      pcall(SendPlumb, tSend)
    end
    return fnDelete(_self, _nEntity, ...)
  end)
  Log("plumbing tool hooks installed")
end

-- Applies the oldest queued plumbing op once its nodes exist; returns true when it is done (or dropped).
local TryApplyPlumb = function(_d)
  local tWorld = api.world.GetWorldAPIs()
  local park = tWorld.park
  local ox = tonumber(_d.ox) or 0
  if _d.op == "junction" then
    if FindNode(_d.px + ox, _d.py, _d.pz) ~= nil then
      Log("remote junction already there")
      return true
    end
    local TransformQ, Quaternion = require("TransformQ"), require("Quaternion")
    local vPos = Vector3:new((_d.px + ox) / 100, _d.py / 100, _d.pz / 100)
    -- The tool's own recipe (PlumbingEditMode._InstantiateJunction), without its tutorial-area tooltip.
    local nJunction = api.entity.InstantiatePrefab("PlumbingJunction", nil, api.entity.CreateRequestCompletionToken(),
      TransformQ.FromOrPos(Quaternion.Identity, vPos))
    if nJunction ~= nil then
      BuildSync.Count("applied plumb junction")
    else
      BuildSync.NeedRepair("water pipe", nil)
    end
    Log("remote junction " .. (nJunction ~= nil and "placed" or "not placed"))
    return true
  end
  if _d.op == "unjunction" then
    local nNode = FindNode(_d.px + ox, _d.py, _d.pz)
    if nNode == nil or park:GetPlumbingNodeType(nNode) ~= park.PlumbingNodeType_Junction then
      return false
    end
    api.entity.DestroyEntity(nNode)
    BuildSync.Count("applied plumb unjunction")
    Log("remote junction removed")
    return true
  end
  local nA = FindNode(_d.ax + ox, _d.ay, _d.az)
  local nB = FindNode(_d.bx + ox, _d.by, _d.bz)
  if nA == nil or nB == nil then
    return false -- an end (a junction or pump still on its way) is not there yet
  end
  if _d.op == "pipe" then
    if park:ArePlumbingNodesNeighbours(nA, nB) then
      return true
    end
    local bAdded = park:PlumbingAddPipe(nA, nB)
    if bAdded then
      BuildSync.Count("applied plumb pipe")
    else
      BuildSync.NeedRepair("water pipe", nil)
    end
    Log("remote pipe " .. (bAdded and "added" or "refused"))
  else
    park:PlumbingRemovePipe(nA, nB)
    BuildSync.Count("applied plumb unpipe")
    Log("remote pipe removed")
  end
  return true
end

-- One op per frame, strictly in order (a pipe needs the junction queued before it).
local UpdatePlumbing = function()
  local tHead = s.tPlumb[1]
  if tHead == nil or Bridge.IsApplying() then
    return
  end
  Bridge.BeginApply()
  local bOk, bDone = pcall(TryApplyPlumb, tHead.d)
  Bridge.EndApply()
  if not bOk then
    Log("plumbing apply error: " .. tostring(bDone))
    bDone = true
  end
  if not bDone and s.nClock - tHead.nAt > c_nPlumbTimeout then
    BuildSync.NeedRepair("water pipe", nil)
    Log("remote plumbing " .. tostring(tHead.d.op) .. " dropped: its nodes never appeared")
    bDone = true
  end
  if bDone then
    table.remove(s.tPlumb, 1)
  end
end

-- ---- module API ------------------------------------------------------------------------------------------
WaterSync.Install = function()
  if s.bInstalled then
    return
  end
  s.bSeeded = false
  s.bDirty = false
  s.nStartedAt = s.nClock
  s.nIgnoreUntil = -1
  s.tKnown, s.tLooks = {}, {}
  s.tRecentRemote = {}
  s.tPlumb = {}
  local nMsg = api.messaging.MsgType_LakeUpdateMessage
  if nMsg ~= nil then
    s.fnReceiver = function()
      pcall(OnLakeUpdate)
    end
    api.messaging.RegisterReceiver(nMsg, s.fnReceiver)
  end
  s.bInstalled = true
  Log("installed")
end

WaterSync.Uninstall = function()
  if s.fnReceiver ~= nil then
    api.messaging.UnregisterReceiver(api.messaging.MsgType_LakeUpdateMessage, s.fnReceiver)
    s.fnReceiver = nil
  end
  s.bInstalled = false
  s.bSeeded = false
  s.tKnown, s.tLooks = {}, {}
end

WaterSync.ResetSnapshot = function()
  s.bSeeded = false
  s.bDirty = false
  s.tKnown, s.tLooks = {}, {}
  s.tRecentRemote = {}
  s.tPlumb = {}
  s.nStartedAt = s.nClock
end

WaterSync.IsIdle = function()
  return not s.bDirty and #s.tPlumb == 0
end

WaterSync.Update = function(_nDt, _bSending)
  if not s.bInstalled then
    return
  end
  s.nClock = s.nClock + _nDt
  s.bSending = _bSending
  for i = #s.tRecentRemote, 1, -1 do
    if s.nClock - s.tRecentRemote[i].nTime > c_nEchoWindow then
      table.remove(s.tRecentRemote, i)
    end
  end
  HookPlumbing()
  UpdatePlumbing()
  if not s.bSeeded and s.nClock >= s.nStartedAt + c_nStartupIgnore then
    RefreshSnapshot()
    return
  end
  if s.bSeeded and _bSending and s.nClock >= s.nLookAt and s.nClock >= s.nIgnoreUntil and not Bridge.IsApplying() and
    BuildSync.IsUndoFree() then
    s.nLookAt = s.nClock + c_nLookInterval
    local bLook, sLookError = pcall(StepLooks)
    if not bLook then
      Log("look error: " .. tostring(sLookError))
    end
  end
  if not s.bDirty or not _bSending or Bridge.IsApplying() or s.nClock < s.nIgnoreUntil then
    return
  end
  if s.nClock - s.nLastChange < c_nQuiet or not BuildSync.IsUndoFree() then
    return
  end
  s.bDirty = false
  local bOk, sError = pcall(ProcessDiff)
  if not bOk then
    Log("diff error: " .. tostring(sError))
  end
end

-- Autotest: the plumbing node at (x, y, z) in cm, as a remote pipe end is resolved.
WaterSync.FindPlumbingNode = function(_x, _y, _z)
  return FindNode(_x, _y, _z)
end

WaterSync.OnPacket = function(_tMsg)
  if _tMsg.nType == c_nRegionPacket and type(_tMsg.tData) == "table" and _tMsg.tData.k == "plumb" then
    local d = _tMsg.tData
    local tNeed = (d.op == "junction" or d.op == "unjunction") and {"px", "py", "pz"} or
      ((d.op == "pipe" or d.op == "unpipe") and {"ax", "ay", "az", "bx", "by", "bz"} or nil)
    local bValid = tNeed ~= nil and (d.ox == nil or IsFinite(d.ox))
    for _, sField in ipairs(tNeed or {}) do
      bValid = bValid and IsFinite(d[sField])
    end
    if bValid then
      table.insert(s.tPlumb, {d = d, nAt = s.nClock})
    else
      Log("malformed plumbing packet dropped (op " .. tostring(d.op) .. ")")
    end
    return true
  end
  if _tMsg.nType ~= c_nRegionPacket or type(_tMsg.tData) ~= "table" or _tMsg.tData.k ~= "water" then
    return false
  end
  local d = _tMsg.tData
  d.tBefore = nil -- ours, not the sender's
  if not (IsFinite(d.x) and IsFinite(d.y) and IsFinite(d.z)) then
    Log("water packet without position dropped")
    return true
  end
  local tArea = WaterArea(d)
  if BuildSync.NoteRemoteEdit ~= nil then
    BuildSync.NoteRemoteEdit(tArea, d.x, d.y, d.z, nil, _tMsg.nSender ~= nil)
  end
  if d.op == "add" then
    BuildSync.QueueRemote(function() Job_ApplyAddLake(d) end, false, false, tArea)
  elseif d.op == "remove" then
    BuildSync.QueueRemote(function() Job_ApplyRemoveLake(d) end, false, false, tArea)
  elseif d.op == "look" then
    BuildSync.QueueRemote(function() Job_ApplyLakeLook(d) end, false, false, tArea)
  else
    Log("unknown water op " .. tostring(d.op))
  end
  return true
end
