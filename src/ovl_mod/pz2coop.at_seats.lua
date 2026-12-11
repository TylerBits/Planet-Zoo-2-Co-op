-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): flat-Sandbox seating verification for ALL 44
-- placeable chairs/benches/picnic tables/restaurant tables/animal talk seating (excluding Research Vehicles).
-- Runs on the empty flat Sandbox zoo (FLAT_PLANS):
--   1. Places all 44 seating assets in one commit at varied world rotations.
--   2. Verifies exact vanilla seat count, resolved kind, NPC-matched forward leg clearance, inward table
--      facing + outside entry points, ghost-slot deduplication (SO_Bench_01), double-sided benches (PL_Bench_03),
--      tiered 30-seat talk bleacher (FAC_Guest_AnimalTalkSeating), and calibrated decorative chairs/stool.
--   3. Profiles PL_OfficeChair_02 & PL_OfficeChair_04 colliders via live physics raycast to confirm chair geometry.
--   4. Verifies Player occupancy blocking (single-seat chair + 4-seat bench full/partial slot selection) and
--      NPC occupancy blocking (benches, picnic tables, and vertical Y separation on tiered talk seating).
--   5. Enters WalkingCamera and performs live sit -> idle -> stand-up on a bench, hexagonal picnic table,
--      hexagonal restaurant table, and decorative office chair, asserting position, rotation, and vanilla clips.
local global = _G
local api = global.api
local string = global.string
local table = global.table
local math = global.math
local pairs = global.pairs
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local coroutine = global.coroutine
local require = global.require
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

-- All 44 placeable seating assets in retail Planet Zoo 2 (excluding Research Vehicles).
local c_tAllSeats = {
  -- 4 live-sit showcase seats placed in a tight ring around the player start (indices 1..4)
  {part = "EA_Bench_01",                 kind = "bench",       n = 4,  live = "bench"},
  {part = "EA_PicnicTable",              kind = "picnic",      n = 6,  live = "picnic"},
  {part = "NO_RestaurantTable_01",       kind = "restaurant",  n = 6,  live = "restaurant"},
  {part = "PL_OfficeChair_01",           kind = "chair",       n = 1,  live = "chair"},

  -- Remaining 19 Benches (FrontFacingOnly)
  {part = "EA_Bench_02",                 kind = "bench",       n = 4},
  {part = "LEG_AO_Bench_01",             kind = "bench",       n = 3},
  {part = "LEG_AO_Bench_02",             kind = "bench",       n = 3},
  {part = "LEG_CC_Bench_01",             kind = "bench",       n = 3},
  {part = "LEG_CC_Bench_02",             kind = "bench",       n = 4},
  {part = "LEG_EA_Benches_01",           kind = "bench",       n = 5},
  {part = "LEG_EA_Benches_02",           kind = "bench",       n = 4},
  {part = "LEG_IN_Bench_01",             kind = "bench",       n = 3},
  {part = "LEG_IN_Bench_02",             kind = "bench",       n = 4},
  {part = "NO_Bench_01",                 kind = "bench",       n = 4},
  {part = "NO_Bench_02",                 kind = "bench",       n = 5},
  {part = "NO_Bench_03",                 kind = "bench",       n = 4},
  {part = "PL_Bench_01",                 kind = "bench",       n = 4},
  {part = "PL_Bench_02",                 kind = "bench",       n = 4},
  {part = "PL_Bench_03",                 kind = "bench",       n = 6,  bDoubleSided = true},
  {part = "SO_Bench_01",                 kind = "bench",       n = 4,  bGhostCheck = true},
  {part = "SO_Bench_02",                 kind = "bench",       n = 4},
  {part = "WE_Bench_01",                 kind = "bench",       n = 4},
  {part = "WE_Bench_02",                 kind = "bench",       n = 4},

  -- Remaining 13 Picnic Tables (Picnic)
  {part = "LEG_AO_PicnicBench_01",       kind = "picnic",      n = 6},
  {part = "LEG_AO_PicnicBench_02",       kind = "picnic",      n = 4},
  {part = "LEG_CC_PicnicBench_01",       kind = "picnic",      n = 4},
  {part = "LEG_CC_PicnicBench_02",       kind = "picnic",      n = 6},
  {part = "LEG_EA_PicnicBench_01",       kind = "picnic",      n = 6},
  {part = "LEG_EA_PicnicBench_02",       kind = "picnic",      n = 8},
  {part = "LEG_IN_PicnicBench_01",       kind = "picnic",      n = 6},
  {part = "LEG_IN_PicnicBench_02",       kind = "picnic",      n = 4},
  {part = "NO_PicnicTable_01",           kind = "picnic",      n = 6},
  {part = "PL_PicnicTable_01",           kind = "picnic",      n = 6},
  {part = "PL_PicnicTable_02",           kind = "picnic",      n = 6},
  {part = "SO_PicnicTable",              kind = "picnic",      n = 6},
  {part = "WE_PicnicTable_01",           kind = "picnic",      n = 8},

  -- Remaining 2 Restaurant Tables (Restaurant)
  {part = "PL_RestaurantTable_01",       kind = "restaurant",  n = 6},
  {part = "PL_RestaurantTable_02",       kind = "restaurant",  n = 6},

  -- Remaining 5 Decorative SimpleScenery Chairs / Stools
  {part = "LEG_CC_Decorative_DeckChair", kind = "chair",       n = 1},
  {part = "PL_OfficeChair_02",           kind = "chair",       n = 1,  bRaycastProfile = true},
  {part = "PL_OfficeChair_03",           kind = "chair",       n = 1},
  {part = "PL_OfficeChair_04",           kind = "chair",       n = 1,  bRaycastProfile = true},
  {part = "PL_FacilityProp_Stool",       kind = "chair",       n = 1,  bStool = true},

  -- Animal Talk Seating (30 tiered seats across 5 rows)
  {part = "FAC_Guest_AnimalTalkSeating", kind = "talkseating", n = 30, bBig = true},
}

local WrapAngle = function(_n)
  return math.atan(math.sin(_n), math.cos(_n))
end

local AngleDeg = function(_a, _b)
  return math.abs(WrapAngle((_a or 0) - (_b or 0))) * (180 / math.pi)
end

local FindPlacedEntityNear = function(_tWorld, _sPart, _x, _y, _z)
  local sp = _tWorld.spatial
  local puppets = _tWorld.scenery_puppets
  local placement = _tWorld.placement
  local trApi = _tWorld.transform
  if sp == nil or puppets == nil or placement == nil or trApi == nil then
    return nil, nil
  end
  local Vector3 = require("Vector3")
  local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_PathExtra or 0) |
    (sp.Flag_Facility or 0) | (sp.Flag_NonStaticScenery or 0)
  local bOk, tHits = pcall(sp.SphereQuery, sp, Vector3:new(_x, _y + 0.8, _z), 4.5, nFlags, 0, 64)
  if not bOk or type(tHits) ~= "table" then
    return nil, nil
  end
  local nBestEnt, nBestPid, nBestD2 = nil, nil, math.huge
  local tSeen = {}
  for _, nHit in ipairs(tHits) do
    local nCur = nHit
    for _ = 1, 5 do
      if nCur == nil then
        break
      end
      if not tSeen[nCur] then
        tSeen[nCur] = true
        local bPOk, nPid = pcall(puppets.EntityIDToPlacementID, puppets, nCur)
        if bPOk and nPid ~= nil then
          local bROk, sRes = pcall(placement.GetPartResourceName, placement, nPid)
          if bROk and type(sRes) == "string" and string.lower(sRes) == string.lower(_sPart) then
            local bTr, tr = pcall(trApi.CalculateWorldTransform, trApi, nCur)
            if bTr and tr ~= nil then
              local v = tr.GetPos and tr:GetPos() or tr:Pos()
              local dx, dz = v:GetX() - _x, v:GetZ() - _z
              local d2 = dx * dx + dz * dz
              if d2 < nBestD2 then
                nBestD2 = d2
                nBestEnt = nCur
                nBestPid = nPid
              end
            end
          end
        end
      end
      local bPar, nPar = pcall(trApi.GetParent, trApi, nCur)
      if not bPar or nPar == nil or nPar == nCur then
        break
      end
      nCur = nPar
    end
  end
  return nBestEnt, nBestPid
end

local RaycastProfileChair = function(_tWorld, _x, _y, _z, _nYaw)
  local phys = api.physics
  if phys == nil or phys.RayCast == nil then
    return nil
  end
  local Vector3 = require("Vector3")
  local nWorld = api.entity.FindEntityByName("MainPhysicsWorld")
  if nWorld == nil then
    return nil
  end
  local c, sn = math.cos(_nYaw), math.sin(_nYaw)
  local nFlags = (phys.Flag_Scenery or 0) | (phys.Flag_NonStaticScenery or 0) | (phys.Flag_PathExtra or 0)
  if nFlags == 0 then
    nFlags = 0xFFFFFFFF
  end
  local nMaxBackY, nBackZ, nCushionY = -1, 0, -1
  for iz = -6, 6 do
    local lz = iz * 0.08
    local wx = _x + lz * sn
    local wz = _z + lz * c
    local bOk, tHit = pcall(phys.RayCast, nWorld, Vector3:new(wx, _y + 2.0, wz), Vector3:new(wx, _y + 0.02, wz), nFlags, 1)
    if bOk and tHit ~= nil then
      local vHit = (type(tHit) == "table" and tHit[1] and (tHit[1].vPos or tHit[1].pos)) or tHit.vPos or tHit.pos
      local hy = nil
      if vHit ~= nil then
        hy = vHit.GetY and vHit:GetY() or vHit:Y()
      elseif type(tHit) == "number" then
        hy = (_y + 2.0) - tHit
      end
      if type(hy) == "number" then
        local ly = hy - _y
        if ly > nMaxBackY then
          nMaxBackY = ly
          nBackZ = lz
        end
        if math.abs(lz) <= 0.12 and ly > 0.20 and ly < 0.75 and ly > nCushionY then
          nCushionY = ly
        end
      end
    end
  end
  if nMaxBackY < 0 then
    return nil
  end
  return {backY = nMaxBackY, backZ = nBackZ, cushionY = nCushionY}
end

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.st = nil

  local StepPlace = function()
    local tWorld = api.world.GetWorldAPIs()
    if s.st == nil then
      local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
      -- Offset inside the open flat Sandbox park (away from the entrance road/spawner), matching at_build_water.
      local cx, cz = math.floor(vCam:GetX() - 60), math.floor(vCam:GetZ() - 60)
      local cy = H.RaycastGroundY(cx, cz, 0)
      local tItems = {}
      -- Ring positions for the 4 live-sit showcase seats (3.8-4.2 m from player center)
      local tRing = {
        {dx =  0.0, dz = -3.8, yaw = 0.0},              -- EA_Bench_01 (facing +Z toward player)
        {dx =  4.2, dz =  0.0, yaw = math.pi / 6},      -- EA_PicnicTable (rotated 30 deg)
        {dx = -4.2, dz =  0.0, yaw = math.pi / 3},      -- NO_RestaurantTable_01 (rotated 60 deg)
        {dx =  0.0, dz =  3.8, yaw = 0.0},              -- PL_OfficeChair_01 (facing -Z toward player)
      }
      local nGridIdx = 0
      for i, tSpec in ipairs(c_tAllSeats) do
        local px, pz, pyaw
        if i <= 4 then
          px = cx + tRing[i].dx
          pz = cz + tRing[i].dz
          pyaw = tRing[i].yaw
        elseif tSpec.bBig then
          px = cx
          pz = cz + 56.0
          pyaw = math.pi / 4
        else
          local col = nGridIdx % 8
          local row = math.floor(nGridIdx / 8)
          px = cx - 28.0 + col * 8.0
          pz = cz + 12.0 + row * 8.0
          pyaw = (nGridIdx % 4) * (math.pi / 3)
          nGridIdx = nGridIdx + 1
        end
        local py = H.RaycastGroundY(px, pz, cy)
        tItems[i] = {
          part = tSpec.part,
          kind = tSpec.kind,
          n = tSpec.n,
          live = tSpec.live,
          bDoubleSided = tSpec.bDoubleSided == true,
          bGhostCheck = tSpec.bGhostCheck == true,
          bStool = tSpec.bStool == true,
          bRaycastProfile = tSpec.bRaycastProfile == true,
          x = px, y = py, z = pz, yaw = pyaw,
        }
      end
      local BaseEditMode = require("Editors.Shared.BaseEditMode")
      local mode = tWorld.ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
      if mode == nil or mode.RequestUndoOperation == nil then
        return
      end
      s.st = {
        cx = cx, cy = cy, cz = cz,
        tItems = tItems,
        nPlaceIdx = 1,
        bInFlight = false,
        nPlacedDone = 0,
        nDoneAt = nil,
        nCreateErrs = 0,
        tErrParts = {},
        co = nil,
      }
      Log(string.format("seats: placing %d seats sequentially at (%.0f,%.0f) mode=%s",
        #tItems, cx, cz, tostring(mode._NAME)))
      return
    end
    local st = s.st
    if st.co ~= nil then
      local bOk, sErr = coroutine.resume(st.co)
      if not bOk then
        Log("seats: PerformRequestedChange err=" .. tostring(sErr))
      end
      if not bOk or coroutine.status(st.co) == "dead" then
        st.co = nil
      end
    end
    if st.nPlaceIdx > #st.tItems and not st.bInFlight then
      if st.nDoneAt == nil then
        st.nDoneAt = s.nStageTime
      elseif (s.nStageTime - st.nDoneAt) >= 0.8 then
        SetStage("st_discover")
      end
      return
    end
    if not st.bInFlight and st.nPlaceIdx <= #st.tItems then
      local BaseEditMode = require("Editors.Shared.BaseEditMode")
      local mode = tWorld.ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
      if mode ~= nil and mode.RequestUndoOperation ~= nil and not (mode.HasRequestedChange and mode:HasRequestedChange()) then
        local it = st.tItems[st.nPlaceIdx]
        local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
        local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
        local ed = tWorld.editors
        local bTut = ed.GetIsTutorialActive ~= nil and ed:GetIsTutorialActive() == true
        st.bInFlight = true
        st.nFlightAt = s.nStageTime
        local nFlightIdx = st.nPlaceIdx
        local bQueued = mode:RequestUndoOperation(function(clh)
          if bTut and ed.SetIsTutorialActive ~= nil then
            ed:SetIsTutorialActive(false)
          end
          local bOk, sErr = pcall(function()
            local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, it.part)
            local q = Quaternion.FromYawPitchRoll(Vector3:new(it.yaw, 0, 0))
            mo:SetTransform(TransformQ.FromOrPos(q, Vector3:new(it.x, it.y, it.z)), {})
          end)
          if not bOk then
            st.nCreateErrs = st.nCreateErrs + 1
            table.insert(st.tErrParts, it.part .. ":" .. tostring(sErr))
          end
        end, true, function()
          if bTut and ed.SetIsTutorialActive ~= nil then
            ed:SetIsTutorialActive(true)
          end
          -- A late callback from a timed-out request must not skip the item placed after it.
          if st.bInFlight and st.nPlaceIdx == nFlightIdx then
            st.nPlacedDone = st.nPlacedDone + 1
            st.nPlaceIdx = st.nPlaceIdx + 1
            st.bInFlight = false
          end
        end)
        if not bQueued then
          st.bInFlight = false
        else
          local bEmptyOk, EmptyEditMode = pcall(require, "Editors.Shared.EmptyEditMode")
          if bEmptyOk and type(EmptyEditMode) == "table" and mode.Run == EmptyEditMode.Run then
            st.co = coroutine.create(function() mode:PerformRequestedChange() end)
          end
        end
      end
    elseif st.bInFlight and (s.nStageTime - (st.nFlightAt or 0)) >= 4.0 then
      local it = st.tItems[st.nPlaceIdx]
      -- Live 2026-12-12: the first request right after park load can be dropped (EA_Bench_01 never committed); retry once.
      if it ~= nil and not it.bRetried then
        it.bRetried = true
        Log("seats: " .. tostring(it.part) .. " placement timed out, retrying once")
        st.bInFlight = false
        return
      end
      st.nCreateErrs = st.nCreateErrs + 1
      table.insert(st.tErrParts, tostring(it and it.part) .. ":timeout")
      st.nPlaceIdx = st.nPlaceIdx + 1
      st.bInFlight = false
    end
    if s.nStageTime >= 90.0 then
      Record("seat_all_44_placed", false,
        string.format("timed out placing seats (done=%d/%d errs=%d)",
          st.nPlacedDone, #st.tItems, st.nCreateErrs))
      SetStage("cleanup")
    end
  end

  local StepDiscover = function()
    local st = s.st
    local tWorld = api.world.GetWorldAPIs()
    local Actions = require("PZ2Coop.Actions")
    local Seats = require("PZ2Coop.Seats")
    Seats.ClearCache()

    local nPlaced = 0
    local tMissing = {}
    local tCountFails = {}
    local tPoseFails = {}
    local nBenchesOk, nTablesOk, nChairsOk, nTalkOk = 0, 0, 0, 0
    local tProfiles = {}

    for _, it in ipairs(st.tItems) do
      local nRoot, nPid = FindPlacedEntityNear(tWorld, it.part, it.x, it.y, it.z)
      if nRoot == nil then
        table.insert(tMissing, it.part)
      else
        nPlaced = nPlaced + 1
        it.nRoot = nRoot
        it.nPid = nPid
        local tr = tWorld.transform:CalculateWorldTransform(nRoot)
        local v = tr.GetPos and tr:GetPos() or tr:Pos()
        it.wx, it.wy, it.wz = v:GetX(), v:GetY(), v:GetZ()
        local nYaw = it.yaw
        pcall(function()
          local vF = tr:GetF()
          local fx, fz = vF:GetX(), vF:GetZ()
          if fx * fx + fz * fz > 1e-6 then
            nYaw = math.atan(fx, fz)
          end
        end)
        it.wyaw = WrapAngle(nYaw)

        local tSlots, sResolved = Actions.DiscoverSeatsForEntity(tWorld, nRoot, it.part, nPid, it.wx, it.wy, it.wz, it.wyaw)
        it.tSlots = tSlots
        it.sResolved = sResolved
        local nGot = type(tSlots) == "table" and #tSlots or 0
        if nGot ~= it.n or sResolved ~= it.kind then
          table.insert(tCountFails, string.format("%s(got=%d/%s want=%d/%s)",
            it.part, nGot, tostring(sResolved), it.n, it.kind))
        else
          -- Geometry & leg-clearance checks per seat category
          local bGeoOk = true
          local sGeoWhy = nil
          if it.kind == "bench" then
            local nMinCosYaw = 1.0
            for _, sl in ipairs(tSlots) do
              local fx, fz = math.sin(sl.seatYaw), math.cos(sl.seatYaw)
              local fwdDot = (sl.seatX - sl.anchorX) * fx + (sl.seatZ - sl.anchorZ) * fz
              local entDot = (sl.entryX - sl.seatX) * fx + (sl.entryZ - sl.seatZ) * fz
              if fwdDot < 0.18 or fwdDot > 0.26 then
                bGeoOk, sGeoWhy = false, string.format("fwd=%.3f", fwdDot)
                break
              end
              if entDot < 0.30 then
                bGeoOk, sGeoWhy = false, string.format("entryDot=%.3f", entDot)
                break
              end
              local cy = math.cos(sl.seatYaw - it.wyaw)
              if cy < nMinCosYaw then
                nMinCosYaw = cy
              end
            end
            if bGeoOk and it.bDoubleSided and nMinCosYaw > -0.2 then
              bGeoOk, sGeoWhy = false, string.format("noRearSeat minCos=%.2f", nMinCosYaw)
            end
            if bGeoOk then nBenchesOk = nBenchesOk + 1 end
          elseif it.kind == "picnic" or it.kind == "restaurant" then
            for _, sl in ipairs(tSlots) do
              local dAnchor = math.sqrt((sl.seatX - sl.anchorX) ^ 2 + (sl.seatZ - sl.anchorZ) ^ 2)
              if dAnchor > 0.015 then
                bGeoOk, sGeoWhy = false, string.format("anchorOff=%.3f", dAnchor)
                break
              end
              -- Must face INWARD toward table center
              local toCx, toCz = it.wx - sl.seatX, it.wz - sl.seatZ
              local nDist = math.sqrt(toCx * toCx + toCz * toCz)
              local fx, fz = math.sin(sl.seatYaw), math.cos(sl.seatYaw)
              local nInDot = nDist > 0.05 and ((toCx * fx + toCz * fz) / nDist) or 0
              local nEntDist = math.sqrt((sl.entryX - it.wx) ^ 2 + (sl.entryZ - it.wz) ^ 2)
              -- Round/hex tables: face the centre. Long tables (LEG_EA_PicnicBench_01 end seats sit 1.65 m out): face square
              -- to the table side (within 5 deg) and inward.
              local nAxisErr = math.min(AngleDeg(sl.seatYaw, it.wyaw), AngleDeg(sl.seatYaw, it.wyaw + math.pi))
              if nInDot < 0.65 and not (nAxisErr <= 5.0 and nInDot > 0.05) then
                bGeoOk, sGeoWhy = false, string.format("inDot=%.2f seatR=%.2f tableAxisErr=%.1fdeg", nInDot, nDist, nAxisErr)
                break
              end
              if nEntDist < nDist + 0.30 then
                bGeoOk, sGeoWhy = false, string.format("entR=%.2f<=seatR=%.2f", nEntDist, nDist)
                break
              end
            end
            if bGeoOk then nTablesOk = nTablesOk + 1 end
          elseif it.kind == "talkseating" then
            local nMinY, nMaxY = math.huge, -math.huge
            for _, sl in ipairs(tSlots) do
              if sl.seatY < nMinY then nMinY = sl.seatY end
              if sl.seatY > nMaxY then nMaxY = sl.seatY end
              local fx, fz = math.sin(sl.seatYaw), math.cos(sl.seatYaw)
              local fwdDot = (sl.seatX - sl.anchorX) * fx + (sl.seatZ - sl.anchorZ) * fz
              if fwdDot < 0.18 or fwdDot > 0.26 then
                bGeoOk, sGeoWhy = false, string.format("talkFwd=%.3f", fwdDot)
                break
              end
            end
            if bGeoOk and (nMaxY - nMinY) < 1.20 then
              bGeoOk, sGeoWhy = false, string.format("tierSpan=%.2f", nMaxY - nMinY)
            end
            if bGeoOk then nTalkOk = nTalkOk + 1 end
          elseif it.kind == "chair" then
            local sl = tSlots[1]
            local fx, fz = math.sin(sl.seatYaw), math.cos(sl.seatYaw)
            local entDot = (sl.entryX - sl.seatX) * fx + (sl.entryZ - sl.seatZ) * fz
            if it.bStool then
              if (sl.seatY - it.wy) < 0.20 or not sl.bOmniDir or entDot < 0.30 then
                bGeoOk, sGeoWhy = false, string.format("stool dy=%.2f omni=%s ent=%.2f",
                  sl.seatY - it.wy, tostring(sl.bOmniDir), entDot)
              end
            else
              local dErr = AngleDeg(sl.seatYaw, it.wyaw + math.pi)
              local fwdDot = (sl.seatX - sl.anchorX) * fx + (sl.seatZ - sl.anchorZ) * fz
              if dErr > 2.0 or fwdDot < 0.18 or entDot < 0.30 then
                bGeoOk, sGeoWhy = false, string.format("chair yawErr=%.1f fwd=%.2f ent=%.2f", dErr, fwdDot, entDot)
              end
            end
            if it.bRaycastProfile then
              local prof = RaycastProfileChair(tWorld, it.wx, it.wy, it.wz, it.wyaw)
              if prof ~= nil then
                table.insert(tProfiles, string.format("%s(backZ=%.2f,backY=%.2f,cushY=%.2f)",
                  it.part, prof.backZ, prof.backY, prof.cushionY))
              end
            end
            if bGeoOk then nChairsOk = nChairsOk + 1 end
          end
          if not bGeoOk then
            table.insert(tPoseFails, it.part .. "(" .. tostring(sGeoWhy) .. ")")
          end
        end
      end
    end

    Record("seat_all_44_placed", nPlaced == #c_tAllSeats and st.nCreateErrs == 0,
      string.format("placed=%d/%d errs=%d%s", nPlaced, #c_tAllSeats, st.nCreateErrs,
        #tMissing > 0 and (" missing=" .. table.concat(tMissing, ",")) or ""))
    Record("seat_all_44_counts_and_kinds", #tCountFails == 0 and nPlaced == #c_tAllSeats,
      string.format("ok=%d/%d%s", nPlaced - #tCountFails, #c_tAllSeats,
        #tCountFails > 0 and (" fails=" .. table.concat(tCountFails, "; ")) or ""))
    Record("seat_all_44_poses_and_clearance", #tPoseFails == 0 and nPlaced == #c_tAllSeats,
      string.format("benches=%d/20 tables=%d/17 chairs=%d/6 talk=%d/1%s%s",
        nBenchesOk, nTablesOk, nChairsOk, nTalkOk,
        #tProfiles > 0 and (" prof=" .. table.concat(tProfiles, " ")) or "",
        #tPoseFails > 0 and (" fails=" .. table.concat(tPoseFails, "; ")) or ""))

    if nPlaced < 4 then
      SetStage("cleanup")
      return
    end
    SetStage("st_enter_walk")
  end

  local StepEnterWalk = function()
    local st = s.st
    local Presence = require("PZ2Coop.Presence")
    if not st.bWalkReq then
      st.bWalkReq = true
      local Vector3 = require("Vector3")
      require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {
        vStartingPos = Vector3:new(st.cx, st.cy + 1.55, st.cz),
      })
      Log(string.format("seats: entering WalkingCamera at %.1f,%.1f,%.1f", st.cx, st.cy + 1.55, st.cz))
      return
    end
    local tBody = Presence.GetOwnBody()
    local tPose = Presence.GetOwnPose()
    if tBody ~= nil and tBody.nAvatar ~= nil and tBody.tAnim ~= nil and tPose ~= nil then
      Log(string.format("seats: WalkingCamera ready pos=%.2f,%.2f,%.2f grp=%s",
        tPose.x, tPose.y, tPose.z, tostring(tBody.tAnim.sGroup)))
      SetStage("st_occupancy")
      return
    end
    if s.nStageTime >= 20.0 then
      Record("seat_walk_ready", false, "WalkingCamera avatar did not spawn within 20s")
      SetStage("cleanup")
    end
  end

  local StepOccupancy = function()
    local st = s.st
    local tWorld = api.world.GetWorldAPIs()
    local Actions = require("PZ2Coop.Actions")
    local Seats = require("PZ2Coop.Seats")
    local Presence = require("PZ2Coop.Presence")
    local tPose = Presence.GetOwnPose() or {x = st.cx, y = st.cy, z = st.cz}
    local sGrp = (Presence.GetOwnBody() and Presence.GetOwnBody().tAnim and Presence.GetOwnBody().tAnim.sGroup) or "AM"

    local itBench  = (st.tItems[1] and st.tItems[1].tSlots ~= nil) and st.tItems[1] or st.tItems[5] -- 4-seat bench
    local itPicnic = st.tItems[2] -- EA_PicnicTable (6 seats)
    local itChair  = st.tItems[4] -- PL_OfficeChair_01 (1 seat)
    local itTalk   = st.tItems[#st.tItems] -- FAC_Guest_AnimalTalkSeating (30 tiered seats)

    -- 1) Remote player occupancy blocking (live Actions.OnPacket + Actions.StartSeat + PickBestFreeSeat)
    local SendSit = function(_nPeer, _sKind, _sl)
      Actions.OnPacket({nType = 0x12, nSender = _nPeer, tData = {
        k = "action", op = "sit", id = _sKind, immediate = true,
        x = math.floor(_sl.seatX * 100 + 0.5),
        y = math.floor(_sl.seatY * 100 + 0.5),
        z = math.floor(_sl.seatZ * 100 + 0.5),
        yaw = math.floor(_sl.seatYaw * 1000 + 0.5),
      }})
    end
    local ClearPeer = function(_nPeer)
      Actions.OnPacket({nType = 0x12, nSender = _nPeer, tData = {k = "action", op = "clear"}})
    end

    -- Chair (1 seat): occupy with peer 1 -> StartSeat must refuse
    SendSit(1, "chair", itChair.tSlots[1])
    local bChairRefused = not Actions.StartSeat("chair", itChair.wx, itChair.wy, itChair.wz, itChair.wyaw,
      itChair.nRoot, itChair.part, itChair.nPid)
    ClearPeer(1)
    -- Bench (4 seats): occupy all 4 with peers 1..4 -> StartSeat must refuse; vacate peer 3 -> slot 3 picked!
    for i = 1, 4 do
      SendSit(i, "bench", itBench.tSlots[i])
    end
    local bBenchFullRefused = not Actions.StartSeat("bench", itBench.wx, itBench.wy, itBench.wz, itBench.wyaw,
      itBench.nRoot, itBench.part, itBench.nPid)
    -- Move peer 3 far away to simulate vacated slot 3 immediately (clear plays a 1.5s exit clip)
    Actions.OnPacket({nType = 0x12, nSender = 3, tData = {
      k = "action", op = "sit", id = "bench", immediate = true,
      x = math.floor((st.cx + 90) * 100), y = 0, z = math.floor((st.cz + 90) * 100), yaw = 0,
    }})
    local bBenchVacatedSat = Actions.StartSeat("bench", itBench.wx, itBench.wy, itBench.wz, itBench.wyaw,
      itBench.nRoot, itBench.part, itBench.nPid)
    local tPickedSeat = Actions.GetActiveSeat()
    local nPickedSlot = tPickedSeat and tPickedSeat.slot or -1
    Actions.StandUp(true)
    -- Move all 4 fake peers far away so they don't occupy anything during live sit stage
    for i = 1, 4 do
      Actions.OnPacket({nType = 0x12, nSender = i, tData = {
        k = "action", op = "sit", id = "bench", immediate = true,
        x = math.floor((st.cx + 90 + i * 2) * 100), y = 0, z = math.floor((st.cz + 90) * 100), yaw = 0,
      }})
    end
    Record("seat_occ_player_blocks", bChairRefused and bBenchFullRefused and bBenchVacatedSat and nPickedSlot == 3,
      string.format("chairRefused=%s benchFullRefused=%s vacatedSat=%s pickedSlot=%d",
        tostring(bChairRefused), tostring(bBenchFullRefused), tostring(bBenchVacatedSat), nPickedSlot))

    -- 2) NPC occupancy blocking (seated root + raw Bench_Seat anchor + tiered vertical Y isolation)
    local tNpcsBench1 = {{id = 9001, x = itBench.tSlots[1].seatX, y = itBench.tSlots[1].seatY, z = itBench.tSlots[1].seatZ}}
    local tPick1, _, nTot1, nFree1 = Seats.PickBestFreeSeat(tWorld, itBench.nRoot, "bench", itBench.part, itBench.nPid,
      itBench.wx, itBench.wy, itBench.wz, itBench.wyaw,
      itBench.tSlots[1].seatX, tPose.y, itBench.tSlots[1].seatZ, sGrp, {}, tNpcsBench1)
    local tNpcsBenchAll = {}
    for i = 1, 4 do
      -- Mix seated pos (slots 1-2) and raw Bench_Seat anchor pos (slots 3-4)
      local sl = itBench.tSlots[i]
      table.insert(tNpcsBenchAll, {
        id = 9100 + i,
        x = i <= 2 and sl.seatX or sl.anchorX,
        y = sl.seatY,
        z = i <= 2 and sl.seatZ or sl.anchorZ,
      })
    end
    local tPickAll, _, _, nFreeAll = Seats.PickBestFreeSeat(tWorld, itBench.nRoot, "bench", itBench.part, itBench.nPid,
      itBench.wx, itBench.wy, itBench.wz, itBench.wyaw, tPose.x, tPose.y, tPose.z, sGrp, {}, tNpcsBenchAll)

    -- Picnic table: 1 NPC at slot 2 blocks only slot 2 -> 5 free
    local tNpcPic = {{id = 9201, x = itPicnic.tSlots[2].seatX, y = itPicnic.tSlots[2].seatY, z = itPicnic.tSlots[2].seatZ}}
    local bPicSlot2Blocked, sPicWhy = Seats.IsSlotOccupied(itPicnic.tSlots[2], {}, tNpcPic)
    local _, _, _, nPicFree = Seats.PickBestFreeSeat(tWorld, itPicnic.nRoot, "picnic", itPicnic.part, itPicnic.nPid,
      itPicnic.wx, itPicnic.wy, itPicnic.wz, itPicnic.wyaw, tPose.x, tPose.y, tPose.z, sGrp, {}, tNpcPic)

    -- Tiered Animal Talk Seating: NPC at lowest row does NOT block a higher row (> 0.65 m Y apart)
    local tLowSlot, tHighSlot = itTalk.tSlots[1], nil
    for _, sl in ipairs(itTalk.tSlots) do
      if sl.seatY < tLowSlot.seatY then tLowSlot = sl end
    end
    for _, sl in ipairs(itTalk.tSlots) do
      if (sl.seatY - tLowSlot.seatY) >= 0.70 then
        tHighSlot = sl
        break
      end
    end
    local tNpcTier = {{id = 9301, x = tLowSlot.seatX, y = tLowSlot.seatY, z = tLowSlot.seatZ}}
    local bLowBlocked = Seats.IsSlotOccupied(tLowSlot, {}, tNpcTier)
    local tSameXzHigh = {seatX = tLowSlot.seatX, seatY = tHighSlot.seatY, seatZ = tLowSlot.seatZ,
      anchorX = tLowSlot.anchorX, anchorZ = tLowSlot.anchorZ}
    local bHighFree = not Seats.IsSlotOccupied(tSameXzHigh, {}, tNpcTier)

    local bNpcOk = tPick1 ~= nil and tPick1.slot ~= 1 and nTot1 == 4 and nFree1 == 3 and
      tPickAll == nil and nFreeAll == 0 and
      bPicSlot2Blocked and sPicWhy == "npc" and nPicFree == 5 and
      bLowBlocked and bHighFree
    Record("seat_occ_npc_blocks", bNpcOk,
      string.format("benchFree=%d/%d picked=%s allFree=%d picBlocked=%s(%s) picFree=%d tierLow=%s tierHighFree=%s",
        nFree1, nTot1, tostring(tPick1 and tPick1.slot), nFreeAll,
        tostring(bPicSlot2Blocked), tostring(sPicWhy), nPicFree,
        tostring(bLowBlocked), tostring(bHighFree)))

    -- 3) BUG-05 reproduce-first: mirrored guest visual pose & hidden NPC filtering in CollectNearbyNpcs
    local VisitorSync = require("PZ2Coop.VisitorSync")
    local Vector3, TransformQ = require("Vector3"), require("TransformQ")
    local sl1, sl2 = itBench.tSlots[1], itBench.tSlots[2]
    local nEntMirrored, nVisMirrored = 77001, 77011
    local nEntHidden, nVisHidden = 77002, 77012
    local tMockPoses = {
      [nEntMirrored] = TransformQ.Identity:WithPos(Vector3:new(itBench.wx + 50, itBench.wy, itBench.wz + 50)),
      [nVisMirrored] = TransformQ.Identity:WithPos(Vector3:new(sl1.seatX, sl1.seatY, sl1.seatZ)),
      [nEntHidden]   = TransformQ.Identity:WithPos(Vector3:new(sl2.seatX, sl2.seatY, sl2.seatZ)),
      [nVisHidden]   = TransformQ.Identity:WithPos(Vector3:new(sl2.seatX, sl2.seatY, sl2.seatZ)),
    }
    local Comp = require("Components.UI.SelectAndEditComponent")
    local tFakeCompSelf = {tEntities = {[nEntMirrored] = "Guest", [nEntHidden] = "Guest"}}
    local tMockWorld = {
      transform = {
        CalculateWorldTransform = function(_, _nId) return tMockPoses[_nId] end,
      },
      guests = {
        GetGuestVisualEntityID = function(_, _nId)
          if _nId == nEntMirrored then return nVisMirrored end
          if _nId == nEntHidden then return nVisHidden end
          return nil
        end,
      },
      SelectAndEditComponent = {
        GetTypeOfEntity = function()
          Comp.FindParentWithComponent(tFakeCompSelf)
        end,
      },
    }
    local fnOrigIsActive = VisitorSync.IsActive
    local fnOrigIsHidden = VisitorSync.IsHidden
    local fnOrigGetPose = VisitorSync.GetMirroredPose
    VisitorSync.IsActive = function() return true end
    VisitorSync.IsHidden = function(_nId) return _nId == nEntHidden end
    VisitorSync.GetMirroredPose = function(_nId)
      if _nId == nEntMirrored then return sl1.seatX, sl1.seatY, sl1.seatZ, sl1.seatYaw end
      return nil
    end
    Seats.ClearCache()
    local tMirrorNpcs = Seats.CollectNearbyNpcs(tMockWorld, itBench.wx, itBench.wy, itBench.wz, 12.0, true)
    VisitorSync.IsActive = fnOrigIsActive
    VisitorSync.IsHidden = fnOrigIsHidden
    VisitorSync.GetMirroredPose = fnOrigGetPose
    Seats.ClearCache()
    local bMirSlot1Occ, sMirWhy1 = Seats.IsSlotOccupied(sl1, {}, tMirrorNpcs)
    local bMirSlot2Occ, sMirWhy2 = Seats.IsSlotOccupied(sl2, {}, tMirrorNpcs)
    Record("seat_occ_mirrored_visuals", bMirSlot1Occ == true and sMirWhy1 == "npc" and bMirSlot2Occ == false,
      string.format("npcs=%d slot1Occ=%s(%s) slot2Occ=%s(%s)", #tMirrorNpcs,
        tostring(bMirSlot1Occ), tostring(sMirWhy1), tostring(bMirSlot2Occ), tostring(sMirWhy2)))

    -- Prepare live sitting sequence across all 4 seat categories
    st.tLiveQueue = {
      {
        check = "seat_live_bench",
        it = st.tItems[1], -- EA_Bench_01
        wantEnter = "$SitBenchIn",
        wantIdle = {["$SitBenchIdle"] = true, ["$SitBenchIdle01"] = true, ["$SitBenchIdle02"] = true},
        wantExit = "$SitBenchOut",
        bCheckExit = true,
      },
      {
        check = "seat_live_picnic",
        it = st.tItems[2], -- EA_PicnicTable
        wantEnter = "$PicnicSitInNoFood",
        wantIdle = {["$PicnicSitNoFood"] = true},
        wantExit = "$PicnicSitOut",
        bCheckExit = true,
      },
      {
        check = "seat_live_restaurant",
        it = st.tItems[3], -- NO_RestaurantTable_01
        wantEnter = "$PicnicSitInNoFood",
        wantIdle = {["$PicnicSitNoFood"] = true},
        wantExit = "$PicnicSitOut",
        bCheckExit = false,
      },
      {
        check = "seat_live_chair",
        it = st.tItems[4], -- PL_OfficeChair_01
        wantEnter = "$SitBenchIn",
        wantIdle = {["$SitBenchIdle"] = true, ["$SitBenchIdle01"] = true, ["$SitBenchIdle02"] = true},
        wantExit = "$SitBenchOut",
        bCheckExit = false,
      },
    }
    st.nLiveIdx = 1
    st.tCur = nil
    SetStage("st_sit_live")
  end

  local StepSitLive = function()
    local st = s.st
    local Actions = require("PZ2Coop.Actions")
    local Presence = require("PZ2Coop.Presence")
    local tCase = st.tLiveQueue[st.nLiveIdx]
    if tCase == nil then
      SetStage("cleanup")
      return
    end
    local it = tCase.it
    if st.tCur == nil then
      local bStarted = Actions.StartSeat(it.kind, it.wx, it.wy, it.wz, it.wyaw, it.nRoot, it.part, it.nPid)
      st.tCur = {
        bStarted = bStarted,
        nAt = s.nStageTime,
        sSawEnter = nil,
        sSawIdle = nil,
        sSawExit = nil,
        bStandReq = false,
        nDist = 99,
        nYawErr = 999,
        nSlot = -1,
      }
      if not bStarted then
        Record(tCase.check, false, "StartSeat refused for " .. it.part)
        st.nLiveIdx = st.nLiveIdx + 1
        st.tCur = nil
      end
      return
    end

    local cur = st.tCur
    local tAct = Actions.GetActiveSeat()
    local tBody = Presence.GetOwnBody()
    local sClip = tBody and tBody.tAnim and tBody.tAnim.sOverrideSuffix or nil
    if sClip == tCase.wantEnter then
      cur.sSawEnter = sClip
    end
    if sClip ~= nil and tCase.wantIdle[sClip] then
      cur.sSawIdle = sClip
    end
    if sClip == tCase.wantExit then
      cur.sSawExit = sClip
    end

    local nElapsed = s.nStageTime - cur.nAt
    if not cur.bStandReq then
      if tAct ~= nil and tAct.phase == "seated" and (cur.sSawIdle ~= nil or nElapsed >= 4.0) then
        local sl = it.tSlots[tAct.slot] or it.tSlots[1]
        cur.nSlot = tAct.slot or -1
        cur.nDist = math.sqrt((tAct.x - sl.seatX) ^ 2 + (tAct.z - sl.seatZ) ^ 2)
        cur.nYawErr = AngleDeg(tAct.yaw, sl.seatYaw)
        cur.bStandReq = true
        cur.nStandAt = s.nStageTime
        if tCase.bCheckExit then
          Actions.StandUp(false)
        else
          Actions.StandUp(true)
        end
        return
      end
      if nElapsed >= 12.0 then
        Record(tCase.check, false, string.format("timeout waiting for seated (phase=%s clip=%s)",
          tostring(tAct and tAct.phase), tostring(sClip)))
        Actions.StandUp(true)
        st.nLiveIdx = st.nLiveIdx + 1
        st.tCur = nil
        return
      end
    else
      local bDone = tAct == nil or not tCase.bCheckExit or (s.nStageTime - cur.nStandAt) >= 3.5
      if bDone then
        if tAct ~= nil then
          Actions.StandUp(true)
        end
        local bPoseOk = cur.nDist < 0.05 and cur.nYawErr < 3.0
        local bAnimOk = cur.sSawEnter == tCase.wantEnter and cur.sSawIdle ~= nil and
          (not tCase.bCheckExit or cur.sSawExit == tCase.wantExit)
        Record(tCase.check, bPoseOk and bAnimOk,
          string.format("%s slot=%d dist=%.3fm yawErr=%.1fdeg enter=%s idle=%s exit=%s",
            it.part, cur.nSlot, cur.nDist, cur.nYawErr,
            tostring(cur.sSawEnter), tostring(cur.sSawIdle), tostring(cur.sSawExit)))
        st.nLiveIdx = st.nLiveIdx + 1
        st.tCur = nil
      end
    end
  end

  return {
    st_place = StepPlace,
    st_discover = StepDiscover,
    st_enter_walk = StepEnterWalk,
    st_occupancy = StepOccupancy,
    st_sit_live = StepSitLive,
  }
end
