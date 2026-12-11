-- PZ2-Coop Seat Discovery, NPC-Matched Sitting Geometry & Occupancy (Player + NPC).
-- Discovers live vanilla Bench_Seat* child markers directly from placed scenery entities (3-6 seats on benches,
-- 4-8 seats on rectangular/square/hexagonal picnic tables, 6 seats on restaurant tables, 30 tiered seats on
-- FAC_Guest_AnimalTalkSeating), calibrates the 6 decorative SimpleScenery chairs/stools, applies the exact
-- vanilla NPC bench forward offset so legs clear the chair edge without clipping, and blocks seats occupied by
-- either remote co-op players or live park NPCs (guests & staff).
local global = _G
local api = global.api
local math = global.math
local string = global.string
local table = global.table
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local type = global.type
local require = global.require

local Vector3 = require("Vector3")

local Seats = module(...)

-- Measured from live seated NPCs in retail PZ2 (SEATCAL2/3/4):
-- On benches (FrontFacingOnly / AnimalTalkSeating / chairs), seated NPCs offset forward from Bench_Seat*
-- by +0.22 m (Male) / +0.20 m (Female) at exact dYaw = 0 deg so calves/feet clear the front edge of the seat.
-- On picnic/restaurant tables, seated NPCs sit at exact (0.000, 0.000, 0.000) and dYaw = 0 deg of Bench_Seat*.
local c_nBenchFwdMaleM   = 0.22
local c_nBenchFwdFemaleM = 0.20
local c_nBenchFwdDefault = 0.21
local c_nBenchEntryDistM = 0.42 -- outward walk-up / stand-up clearance in front of seated root
local c_nTableEntryDistM = 0.58 -- outward walk-up / stand-up clearance BEHIND inward-facing table seat

-- Fallback geometry (used only when no Bench_Seat* children exist and asset is not a calibrated decorative chair).
local c_nFallbackBenchHalfSpan = 0.45
local c_nFallbackPicnicDepth   = 0.72

-- Occupancy thresholds (3D cylinder so tiered bleacher rows at 0.35 m vertical steps don't cross-block).
local c_nPlayerOccRadiusSq = 0.42 * 0.42
local c_nNpcOccRadiusSq    = 0.38 * 0.38
local c_nOccMaxDyM         = 0.65
local c_nSeatDedupDistSq   = 0.20 * 0.20
local c_nMaxSeatDyFromPlayer = 1.45

-- NPC list & position snapshot cache intervals (only queried when a seat is near the player).
local c_nNpcRosterInterval = 2.0
local c_nNpcPosInterval    = 0.15
local c_nMaxSeatProbeIndex = 32

-- Obstruction probe band above the seat point (another object's collider here blocks sitting).
local c_nObstructMinDyM   = 0.25
local c_nObstructMaxDyM   = 1.5
local c_nObstructCacheSec = 1.0

-- Calibrated single-seat local anchors for the 6 decorative SimpleScenery chairs/stools (0 Bench_Seat* children).
-- Each entry defines the equivalent Bench_Seat anchor in part-local space before applying NPC bench forward offset:
--   lx, ly, lz: anchor position in part-local coordinates
--   lyaw: facing yaw in part-local coordinates (math.pi = facing -Z; measured via live physics raycast profiles!)
--   bOmniDir: true for symmetric round stools (adapts facing toward approaching player)
--   nFwdOverride: optional custom forward offset along facing direction
local c_tDecorativeChairs = {
  ["leg_cc_decorative_deckchair"] = {lx = 0.0, ly = 0.00, lz = -0.35, lyaw = math.pi, nEntryDist = 0.46},
  ["pl_officechair_01"]           = {lx = 0.0, ly = 0.06, lz = -0.15, lyaw = math.pi, nEntryDist = 0.44},
  ["pl_officechair_02"]           = {lx = 0.0, ly = 0.05, lz = -0.15, lyaw = math.pi, nEntryDist = 0.44},
  ["pl_officechair_03"]           = {lx = 0.0, ly = 0.00, lz = -0.05, lyaw = math.pi, nEntryDist = 0.44},
  ["pl_officechair_04"]           = {lx = 0.0, ly = 0.04, lz = -0.10, lyaw = math.pi, nEntryDist = 0.44},
  ["pl_facilityprop_stool"]       = {lx = 0.0, ly = 0.25, lz =  0.00, lyaw = 0.0,     bOmniDir = true, nFwdOverride = 0.16, nEntryDist = 0.44},
}

local s = {
  tSeatCache = {},       -- [nRootEnt] = {sPoseKey, tAnchors}
  tGuestIds = {},
  nRosterClock = -999,
  tNpcSnapshot = {},     -- {{x, y, z, yaw}, ...}
  nNpcSnapClock = -999,
  nNpcSnapX = nil,
  nNpcSnapY = nil,
  nNpcSnapZ = nil,
  nNpcSnapR = 0,
  tObstructCache = {},   -- [PoseKey(seat)] = {nAt, bBlocked}
  nObstructCacheN = 0,
}

local WrapAngle = function(_n)
  return math.atan(math.sin(_n), math.cos(_n))
end

local NowSeconds = function()
  if api ~= nil and api.time ~= nil and api.time.GetTotalTimeUnscaled ~= nil then
    local bOk, nT = pcall(api.time.GetTotalTimeUnscaled)
    if bOk and type(nT) == "number" then
      return nT
    end
  end
  return 0
end

local ExtractPose = function(_tWorld, _nEnt)
  if _tWorld == nil or _tWorld.transform == nil or _nEnt == nil then
    return nil
  end
  local trApi = _tWorld.transform
  if trApi.HasTransform ~= nil then
    local bHasOk, bHas = pcall(trApi.HasTransform, trApi, _nEnt)
    if not bHasOk or not bHas then
      return nil
    end
  end
  local bOk, tr = pcall(trApi.CalculateWorldTransform, trApi, _nEnt)
  if not bOk or tr == nil then
    return nil
  end
  local vPos = tr.GetPos and tr:GetPos() or (tr.Pos and tr:Pos())
  if vPos == nil then
    return nil
  end
  local x = vPos.GetX and vPos:GetX() or vPos:X()
  local y = vPos.GetY and vPos:GetY() or vPos:Y()
  local z = vPos.GetZ and vPos:GetZ() or vPos:Z()
  if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
    return nil
  end
  local nYaw = 0
  local bGotYaw = false
  if tr.GetF ~= nil then
    local bFOk, vF = pcall(tr.GetF, tr)
    if bFOk and vF ~= nil then
      local fx = vF.GetX and vF:GetX() or vF:X()
      local fz = vF.GetZ and vF:GetZ() or vF:Z()
      if type(fx) == "number" and type(fz) == "number" and (fx * fx + fz * fz) > 1e-6 then
        nYaw = math.atan(fx, fz)
        bGotYaw = true
      end
    end
  end
  if not bGotYaw and tr.GetOr ~= nil then
    pcall(function()
      local vYpr = tr:GetOr():ToYawPitchRoll()
      nYaw = vYpr.GetX and vYpr:GetX() or vYpr:X()
    end)
  end
  return x, y, z, WrapAngle(nYaw), tr
end

Seats.BenchForwardOffset = function(_sKind, _sAvatarGroup)
  if _sKind == "picnic" or _sKind == "restaurant" or _sKind == "ride" then
    return 0.0
  end
  if _sAvatarGroup == "AM" or _sAvatarGroup == "TM" then
    return c_nBenchFwdMaleM
  end
  if _sAvatarGroup == "AF" or _sAvatarGroup == "TF" then
    return c_nBenchFwdFemaleM
  end
  return c_nBenchFwdDefault
end

-- Refines seat kind using native retail APIs (IsTalkSeating / IsRestaurantBench / IsPicnicBench) when available.
Seats.ResolveSeatKind = function(_tWorld, _sKind, _sResName, _nPartID)
  local sKind = _sKind
  if _tWorld ~= nil and _nPartID ~= nil then
    local sg = _tWorld.scenery_guests
    if sg ~= nil and sg.IsTalkSeating ~= nil then
      local bOk, bTalk = pcall(sg.IsTalkSeating, sg, _nPartID)
      if bOk and bTalk == true then
        return "talkseating"
      end
    end
    local sc = _tWorld.scenery
    if sc ~= nil then
      if sc.IsRestaurantBench ~= nil then
        local bOk, bRest = pcall(sc.IsRestaurantBench, sc, _nPartID)
        if bOk and bRest == true then
          return "restaurant"
        end
      end
      if sc.IsPicnicBench ~= nil then
        local bOk, bPic = pcall(sc.IsPicnicBench, sc, _nPartID)
        if bOk and bPic == true then
          return "picnic"
        end
      end
    end
  end
  if type(_sResName) == "string" and _sResName ~= "" then
    local sLow = string.lower(_sResName)
    if string.find(sLow, "animaltalkseating", 1, true) ~= nil then
      return "talkseating"
    end
    if string.find(sLow, "restauranttable", 1, true) ~= nil then
      return "restaurant"
    end
    if string.find(sLow, "picnic", 1, true) ~= nil then
      return "picnic"
    end
    if c_tDecorativeChairs[sLow] ~= nil then
      return "chair"
    end
  end
  return sKind
end

local PoseKey = function(_x, _y, _z, _yaw)
  return string.format("%d,%d,%d,%d",
    math.floor((_x or 0) * 100 + 0.5),
    math.floor((_y or 0) * 100 + 0.5),
    math.floor((_z or 0) * 100 + 0.5),
    math.floor((_yaw or 0) * 1000 + 0.5))
end

local IsNearAnyAnchor = function(_tList, _x, _y, _z)
  for _, a in ipairs(_tList) do
    local dx, dy, dz = a.x - _x, a.y - _y, a.z - _z
    if dx * dx + dy * dy + dz * dz < c_nSeatDedupDistSq then
      return true
    end
  end
  return false
end

-- Queries live vanilla Bench_Seat* child markers on a placed scenery root entity.
-- Probes Bench_Seat01..32 first; only falls back to Bench_Seat_01..32 if none found (prevents SO_Bench_01 ghosts).
local DiscoverVanillaAnchors = function(_tWorld, _nRootEnt)
  if _tWorld == nil or _nRootEnt == nil or api == nil or api.entity == nil or api.entity.FindEntityByName == nil then
    return nil
  end
  local ProbeFormat = function(_sFmt)
    local tFound = {}
    local nMiss = 0
    for i = 1, c_nMaxSeatProbeIndex do
      local sName = string.format(_sFmt, i)
      local bOk, nChild = pcall(api.entity.FindEntityByName, sName, _nRootEnt)
      if bOk and nChild ~= nil and nChild ~= 0 then
        local x, y, z, yaw = ExtractPose(_tWorld, nChild)
        if x ~= nil and not IsNearAnyAnchor(tFound, x, y, z) then
          table.insert(tFound, {x = x, y = y, z = z, yaw = yaw, id = nChild, name = sName})
        end
        nMiss = 0
      else
        nMiss = nMiss + 1
        if #tFound > 0 and nMiss >= 2 then
          break
        end
        if #tFound == 0 and i >= 2 then
          break
        end
      end
    end
    return tFound
  end

  local tAnchors = ProbeFormat("Bench_Seat%02d")
  if #tAnchors == 0 then
    tAnchors = ProbeFormat("Bench_Seat_%02d")
  end
  if #tAnchors == 0 then
    return nil
  end
  return tAnchors
end

local BuildSlotFromAnchor = function(_nSlotIdx, _sKind, _sAvatarGroup, _ax, _ay, _az, _aYaw, _nSeatEnt, _sSeatName, _nFwdOverride, _nEntryOverride)
  local bInward = (_sKind == "picnic" or _sKind == "restaurant")
  local nYaw = WrapAngle(_aYaw or 0)
  local fx, fz = math.sin(nYaw), math.cos(nYaw)
  local nFwd = _nFwdOverride ~= nil and _nFwdOverride or Seats.BenchForwardOffset(_sKind, _sAvatarGroup)
  local sx = _ax + fx * nFwd
  local sy = _ay
  local sz = _az + fz * nFwd
  local nEntryDist = _nEntryOverride or (bInward and c_nTableEntryDistM or c_nBenchEntryDistM)
  local nEntrySign = bInward and -1 or 1
  local ex = sx + nEntrySign * fx * nEntryDist
  local ey = sy
  local ez = sz + nEntrySign * fz * nEntryDist
  return {
    slot = _nSlotIdx,
    nSeatEnt = _nSeatEnt,
    sSeatName = _sSeatName,
    anchorX = _ax, anchorY = _ay, anchorZ = _az,
    seatX = sx, seatY = sy, seatZ = sz,
    seatYaw = nYaw,
    entryX = ex, entryY = ey, entryZ = ez,
    bInward = bInward,
  }
end

local LocalToWorld = function(_ex, _ey, _ez, _nYaw, _trRoot, _lx, _ly, _lz)
  if _trRoot ~= nil and _trRoot.ToWorldPos ~= nil then
    local bOk, vW = pcall(_trRoot.ToWorldPos, _trRoot, Vector3:new(_lx, _ly, _lz))
    if bOk and vW ~= nil then
      local wx = vW.GetX and vW:GetX() or vW:X()
      local wy = vW.GetY and vW:GetY() or vW:Y()
      local wz = vW.GetZ and vW:GetZ() or vW:Z()
      if type(wx) == "number" and type(wy) == "number" and type(wz) == "number" then
        return wx, wy, wz
      end
    end
  end
  local nYaw = _nYaw or 0
  local fx, fz = math.sin(nYaw), math.cos(nYaw)
  local rx, rz = math.cos(nYaw), -math.sin(nYaw)
  return _ex + rx * _lx + fx * _lz, _ey + _ly, _ez + rz * _lx + fz * _lz
end

-- Discovers all seats on an entity and returns (tSlots, sResolvedKind).
Seats.DiscoverSeats = function(_tWorld, _nRootEnt, _sKind, _sResName, _nPartID, _ex, _ey, _ez, _nYaw, _sAvatarGroup, _px, _pz)
  local sKind = Seats.ResolveSeatKind(_tWorld, _sKind, _sResName, _nPartID)
  local ex, ey, ez, nYaw = _ex or 0, _ey or 0, _ez or 0, _nYaw or 0
  local trRoot = nil
  if _tWorld ~= nil and _nRootEnt ~= nil then
    local rx, ry, rz, ryaw, tr = ExtractPose(_tWorld, _nRootEnt)
    if rx ~= nil then
      ex, ey, ez, nYaw, trRoot = rx, ry, rz, ryaw, tr
    end
  end

  -- 1) Live vanilla Bench_Seat* child markers (cached per root entity & pose).
  local tAnchors = nil
  if _nRootEnt ~= nil and _tWorld ~= nil then
    local sKey = PoseKey(ex, ey, ez, nYaw)
    local tCached = s.tSeatCache[_nRootEnt]
    if tCached ~= nil and tCached.sKey == sKey then
      tAnchors = tCached.tAnchors
    else
      tAnchors = DiscoverVanillaAnchors(_tWorld, _nRootEnt)
      s.tSeatCache[_nRootEnt] = {sKey = sKey, tAnchors = tAnchors or false}
    end
    if tAnchors == false then
      tAnchors = nil
    end
  end

  local tSlots = {}
  if tAnchors ~= nil and #tAnchors > 0 then
    for i, a in ipairs(tAnchors) do
      table.insert(tSlots, BuildSlotFromAnchor(i, sKind, _sAvatarGroup, a.x, a.y, a.z, a.yaw, a.id, a.name))
    end
    return tSlots, sKind
  end

  -- 2) Calibrated decorative SimpleScenery chairs & stools (zero Bench_Seat* children).
  local sLowRes = type(_sResName) == "string" and string.lower(_sResName) or nil
  local tDec = sLowRes ~= nil and c_tDecorativeChairs[sLowRes] or nil
  if tDec ~= nil then
    local ax, ay, az = LocalToWorld(ex, ey, ez, nYaw, trRoot, tDec.lx, tDec.ly, tDec.lz)
    local aYaw = WrapAngle(nYaw + (tDec.lyaw or 0))
    if tDec.bOmniDir and _px ~= nil and _pz ~= nil then
      local dx, dz = _px - ax, _pz - az
      if dx * dx + dz * dz > 1e-4 then
        aYaw = math.atan(dx, dz)
      end
    end
    table.insert(tSlots, BuildSlotFromAnchor(1, "chair", _sAvatarGroup, ax, ay, az, aYaw, nil, sLowRes,
      tDec.nFwdOverride, tDec.nEntryDist))
    tSlots[#tSlots].bOmniDir = tDec.bOmniDir == true
    return tSlots, "chair"
  end

  -- 3) Fallback geometry for offline tests / unknown custom assets without Bench_Seat* children.
  local fx, fz = math.sin(nYaw), math.cos(nYaw)
  local rx, rz = math.cos(nYaw), -math.sin(nYaw)
  if sKind == "bench" or sKind == "talkseating" then
    local x0, z0 = ex - rx * c_nFallbackBenchHalfSpan, ez - rz * c_nFallbackBenchHalfSpan
    local x1, z1 = ex + rx * c_nFallbackBenchHalfSpan, ez + rz * c_nFallbackBenchHalfSpan
    table.insert(tSlots, BuildSlotFromAnchor(1, sKind, _sAvatarGroup, x0, ey, z0, nYaw, nil, "Fallback01"))
    table.insert(tSlots, BuildSlotFromAnchor(2, sKind, _sAvatarGroup, x1, ey, z1, nYaw, nil, "Fallback02"))
  elseif sKind == "picnic" or sKind == "restaurant" then
    local nIdx = 0
    for _, nSide in ipairs({1, -1}) do
      local cx, cz = ex + nSide * fx * c_nFallbackPicnicDepth, ez + nSide * fz * c_nFallbackPicnicDepth
      local sYaw = (nSide > 0) and WrapAngle(nYaw + math.pi) or nYaw
      for _, nSign in ipairs({-1, 1}) do
        nIdx = nIdx + 1
        local sx = cx + nSign * rx * c_nFallbackBenchHalfSpan
        local sz = cz + nSign * rz * c_nFallbackBenchHalfSpan
        table.insert(tSlots, BuildSlotFromAnchor(nIdx, sKind, _sAvatarGroup, sx, ey, sz, sYaw, nil,
          string.format("Fallback%02d", nIdx)))
      end
    end
  else
    table.insert(tSlots, BuildSlotFromAnchor(1, sKind or "chair", _sAvatarGroup, ex, ey, ez, nYaw, nil, "Fallback01"))
  end
  return tSlots, sKind
end

-- ---- NPC enumeration & occupancy -----------------------------------------------------------------
local OptionalMod = function(_sName)
  local bOk, tMod = pcall(require, _sName)
  return (bOk and type(tMod) == "table") and tMod or nil
end

local RefreshGuestRoster = function(_tWorld, _nNow, _bForce)
  if not _bForce and _nNow - s.nRosterClock < c_nNpcRosterInterval then
    return s.tGuestIds
  end
  s.nRosterClock = _nNow
  local tOut = {}
  pcall(function()
    if _tWorld == nil or _tWorld.SelectAndEditComponent == nil then
      return
    end
    local Comp = require("Components.UI.SelectAndEditComponent")
    local fnFind = Comp.FindParentWithComponent
    local tSelf = nil
    Comp.FindParentWithComponent = function(self)
      tSelf = self
    end
    pcall(function()
      _tWorld.SelectAndEditComponent:GetTypeOfEntity(-1)
    end)
    Comp.FindParentWithComponent = fnFind
    if tSelf ~= nil and type(tSelf.tEntities) == "table" then
      for nEnt, sType in pairs(tSelf.tEntities) do
        if sType == "Guest" then
          table.insert(tOut, nEnt)
        end
      end
    end
  end)
  s.tGuestIds = tOut
  return tOut
end

-- Snapshots world positions of all live NPCs (park guests + staff) within _nRadius of (_cx, _cy, _cz).
-- On clients mirroring host NPCs, skips hidden local guests and reads mirrored/visual entity poses
-- instead of local root entities so occupancy matches what players visually see on benches/tables.
-- Cached for 0.15 s during proximity scans; pass _bForce = true right before BeginSeatEnter.
Seats.CollectNearbyNpcs = function(_tWorld, _cx, _cy, _cz, _nRadius, _bForce)
  if _tWorld == nil or _tWorld.transform == nil or _cx == nil or _cz == nil then
    return {}
  end
  local nNow = NowSeconds()
  local nR = _nRadius or 12.0
  if not _bForce and s.nNpcSnapX ~= nil and (nNow - s.nNpcSnapClock) < c_nNpcPosInterval and nR <= s.nNpcSnapR then
    local dx, dz = _cx - s.nNpcSnapX, _cz - s.nNpcSnapZ
    if dx * dx + dz * dz <= 4.0 then
      return s.tNpcSnapshot
    end
  end
  local tSnap = {}
  local nR2 = nR * nR
  local cy = _cy or 0
  local VisitorSync = OptionalMod("PZ2Coop.VisitorSync")
  local MobSync = OptionalMod("PZ2Coop.MobSync")
  local StaffSync = OptionalMod("PZ2Coop.StaffSync")
  local bVisMirror = VisitorSync ~= nil and VisitorSync.IsActive ~= nil and VisitorSync.IsActive()
  local bMobMirror = MobSync ~= nil and MobSync.IsActive ~= nil and MobSync.IsActive()
  local guestsApi = _tWorld.guests

  local PushPose = function(_nEnt, _x, _y, _z, _yaw)
    if _x == nil then
      return
    end
    local dx, dy, dz = _x - _cx, _y - cy, _z - _cz
    if dx * dx + dz * dz <= nR2 and math.abs(dy) <= 6.0 then
      table.insert(tSnap, {id = _nEnt, x = _x, y = _y, z = _z, yaw = _yaw})
    end
  end

  local tGuests = RefreshGuestRoster(_tWorld, nNow, _bForce)
  if type(tGuests) == "table" then
    for _, nEnt in ipairs(tGuests) do
      if bVisMirror then
        if not (VisitorSync.IsHidden ~= nil and VisitorSync.IsHidden(nEnt)) then
          local x, y, z, yaw = nil, nil, nil, nil
          if VisitorSync.GetMirroredPose ~= nil then
            x, y, z, yaw = VisitorSync.GetMirroredPose(nEnt)
          end
          if x == nil and guestsApi ~= nil and guestsApi.GetGuestVisualEntityID ~= nil then
            local bVisOk, nVis = pcall(guestsApi.GetGuestVisualEntityID, guestsApi, nEnt)
            if bVisOk and nVis ~= nil then
              x, y, z, yaw = ExtractPose(_tWorld, nVis)
            end
          end
          if x == nil then
            x, y, z, yaw = ExtractPose(_tWorld, nEnt)
          end
          PushPose(nEnt, x, y, z, yaw)
        end
      else
        local x, y, z, yaw = ExtractPose(_tWorld, nEnt)
        PushPose(nEnt, x, y, z, yaw)
      end
    end
  end

  if _tWorld.staff ~= nil and _tWorld.staff.GetAllStaffEntities ~= nil then
    local bOk, tStaff = pcall(_tWorld.staff.GetAllStaffEntities, _tWorld.staff)
    if bOk and type(tStaff) == "table" then
      local fnIsSpawning = StaffSync ~= nil and StaffSync.IsSpawning or nil
      for _, nEnt in ipairs(tStaff) do
        if fnIsSpawning == nil or not fnIsSpawning(nEnt) then
          local x, y, z, yaw = nil, nil, nil, nil
          if bMobMirror then
            if MobSync.GetMirroredStaffPose ~= nil then
              x, y, z, yaw = MobSync.GetMirroredStaffPose(nEnt)
            end
            if x == nil and MobSync.GetHandle ~= nil and MobSync.GetShown ~= nil then
              local h = MobSync.GetHandle(nEnt)
              local nVis = h ~= nil and MobSync.GetShown(h) or nil
              if nVis ~= nil then
                x, y, z, yaw = ExtractPose(_tWorld, nVis)
              end
            end
          end
          if x == nil then
            x, y, z, yaw = ExtractPose(_tWorld, nEnt)
          end
          PushPose(nEnt, x, y, z, yaw)
        end
      end
    end
  end
  s.tNpcSnapshot = tSnap
  s.nNpcSnapClock = nNow
  s.nNpcSnapX, s.nNpcSnapY, s.nNpcSnapZ, s.nNpcSnapR = _cx, cy, _cz, nR
  return tSnap
end

local PointOccupiesSlot = function(_tSlot, _ox, _oy, _oz, _nRadiusSq)
  if _tSlot == nil or _ox == nil or _oz == nil then
    return false
  end
  if _oy ~= nil and _tSlot.seatY ~= nil and math.abs(_oy - _tSlot.seatY) > c_nOccMaxDyM then
    return false
  end
  local dx1, dz1 = _ox - _tSlot.seatX, _oz - _tSlot.seatZ
  if dx1 * dx1 + dz1 * dz1 < _nRadiusSq then
    return true
  end
  if _tSlot.anchorX ~= nil and _tSlot.anchorZ ~= nil then
    local dx2, dz2 = _ox - _tSlot.anchorX, _oz - _tSlot.anchorZ
    if dx2 * dx2 + dz2 * dz2 < _nRadiusSq then
      return true
    end
  end
  return false
end

-- True when _nEnt is _nRootEnt or one of its child colliders (a table's own top must not block its own seats).
local IsOwnEntity = function(_trApi, _nEnt, _nRootEnt)
  local nCur = _nEnt
  for _ = 1, 8 do
    if nCur == nil then
      return false
    end
    if nCur == _nRootEnt then
      return true
    end
    local bPar, nPar = pcall(_trApi.GetParent, _trApi, nCur)
    if not bPar or nPar == nil or nPar == nCur then
      return false
    end
    nCur = nPar
  end
  return false
end

-- True when another object's collider (e.g. a table placed over a chair) fills the space a seated body needs:
-- a vertical ray from seat +1.5 m down to seat +0.25 m at the seat point and the anchor hits anything that is not
-- part of the seat's own root entity. Uses the WalkingCamera collision flags so "blocked" matches what the
-- walking player collides with. Results cached for c_nObstructCacheSec per seat point.
Seats.IsSlotObstructed = function(_tWorld, _tSlot, _nRootEnt)
  if _tWorld == nil or _tWorld.transform == nil or _tSlot == nil or _nRootEnt == nil or
    api == nil or api.physics == nil or api.physics.RayCast == nil then
    return false
  end
  local sKey = PoseKey(_tSlot.seatX, _tSlot.seatY, _tSlot.seatZ, 0)
  local nNow = NowSeconds()
  local tC = s.tObstructCache[sKey]
  if tC ~= nil and nNow - tC.nAt < c_nObstructCacheSec then
    return tC.bBlocked
  end
  local bOk, bBlocked = pcall(function()
    local p = api.physics
    local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
    if nPhys == nil then
      return false
    end
    local nFlags = require("Components.Cameras.WalkingCamera").GetCollisionFlags(true)
    local nTop, nBottom = _tSlot.seatY + c_nObstructMaxDyM, _tSlot.seatY + c_nObstructMinDyM
    for _, tP in ipairs({{_tSlot.seatX, _tSlot.seatZ}, {_tSlot.anchorX or _tSlot.seatX, _tSlot.anchorZ or _tSlot.seatZ}}) do
      local tHits = p.RayCast(nPhys, Vector3:new(tP[1], nTop, tP[2]), Vector3:new(tP[1], nBottom, tP[2]), nFlags, 8)
      for _, h in ipairs(type(tHits) == "table" and tHits or {}) do
        if type(h) == "table" and not IsOwnEntity(_tWorld.transform, h.nEntityID, _nRootEnt) then
          return true
        end
      end
    end
    return false
  end)
  bBlocked = bOk and bBlocked == true
  if s.nObstructCacheN >= 512 then
    s.tObstructCache, s.nObstructCacheN = {}, 0
  end
  if s.tObstructCache[sKey] == nil then
    s.nObstructCacheN = s.nObstructCacheN + 1
  end
  s.tObstructCache[sKey] = {nAt = nNow, bBlocked = bBlocked}
  return bBlocked
end

-- Returns (bOccupied, sReason) if any remote player or NPC currently occupies _tSlot.
Seats.IsSlotOccupied = function(_tSlot, _tFriends, _tNpcs, _nIgnorePeerSlot)
  if _tSlot == nil then
    return true, "invalid"
  end
  if type(_tFriends) == "table" then
    for nPeerSlot, tF in pairs(_tFriends) do
      if nPeerSlot ~= _nIgnorePeerSlot and type(tF) == "table" and tF.tSeat ~= nil and tF.tSeat.phase ~= "exiting" then
        local fx = tF.tSeat.seatX or tF.tSeat.x
        local fy = tF.tSeat.seatY or tF.tSeat.y
        local fz = tF.tSeat.seatZ or tF.tSeat.z
        if PointOccupiesSlot(_tSlot, fx, fy, fz, c_nPlayerOccRadiusSq) then
          return true, "player"
        end
      end
    end
  end
  if type(_tNpcs) == "table" then
    for _, tNpc in ipairs(_tNpcs) do
      if PointOccupiesSlot(_tSlot, tNpc.x, tNpc.y, tNpc.z, c_nNpcOccRadiusSq) then
        return true, "npc"
      end
    end
  end
  return false, nil
end

-- Discovers all seats on an entity, filters out player- and NPC-occupied slots, and returns:
--   tBestFreeSlot (with .d2, .nTotalSeats, .nFreeSeats, .sKind), sResolvedKind, nTotalSeats, nFreeSeats.
-- Returns nil as the first value when EVERY seat on the chair/bench/table is occupied!
Seats.PickBestFreeSeat = function(_tWorld, _nRootEnt, _sKind, _sResName, _nPartID, _ex, _ey, _ez, _nYaw, _px, _py, _pz, _sAvatarGroup, _tFriends, _tNpcs, _bIgnorePlayerDy)
  local tSlots, sKind = Seats.DiscoverSeats(_tWorld, _nRootEnt, _sKind, _sResName, _nPartID, _ex, _ey, _ez, _nYaw, _sAvatarGroup, _px, _pz)
  if #tSlots == 0 then
    return nil, sKind, 0, 0
  end
  local tNpcs = _tNpcs
  if tNpcs == nil and _tWorld ~= nil then
    tNpcs = Seats.CollectNearbyNpcs(_tWorld, _px or _ex or 0, _py or _ey or 0, _pz or _ez or 0, 14.0, false)
  end
  local tBest = nil
  local nBestD2 = math.huge
  local nFree = 0
  for _, tSlot in ipairs(tSlots) do
    local bDyOk = _bIgnorePlayerDy == true or _py == nil or math.abs(tSlot.seatY - _py) <= c_nMaxSeatDyFromPlayer
    if bDyOk and not Seats.IsSlotOccupied(tSlot, _tFriends, tNpcs) and not Seats.IsSlotObstructed(_tWorld, tSlot, _nRootEnt) then
      nFree = nFree + 1
      local d2 = 0
      if _px ~= nil and _pz ~= nil then
        local dx, dz = tSlot.seatX - _px, tSlot.seatZ - _pz
        local dy = _py ~= nil and (tSlot.seatY - _py) or 0
        d2 = dx * dx + dz * dz + dy * dy * 0.25
      end
      if d2 < nBestD2 then
        nBestD2 = d2
        tBest = tSlot
      end
    end
  end
  if tBest ~= nil then
    tBest.d2 = nBestD2
    tBest.nTotalSeats = #tSlots
    tBest.nFreeSeats = nFree
    tBest.sKind = sKind
  end
  return tBest, sKind, #tSlots, nFree
end

Seats.ClearCache = function()
  s.tSeatCache = {}
  s.tGuestIds = {}
  s.nRosterClock = -999
  s.tNpcSnapshot = {}
  s.nNpcSnapClock = -999
  s.nNpcSnapX, s.nNpcSnapY, s.nNpcSnapZ, s.nNpcSnapR = nil, nil, nil, 0
  s.tObstructCache, s.nObstructCacheN = {}, 0
end

Seats.GetDecorativeChairTable = function()
  return c_tDecorativeChairs
end
