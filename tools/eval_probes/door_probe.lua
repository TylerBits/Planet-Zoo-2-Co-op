-- Eval probe: why scenery doors vanish instead of swinging (actions.lua ApplySceneryDoorPose).
--   python tools/test_live_game.py --eval-file tools/eval_probes/door_probe.lua --warm --keep-open
-- Run 1 (no door within 8 m of a fixed ground anchor): lists door part names and places one there via the
-- remote place-part job (sent nowhere). Run 2: for each door-named scenery entity near the anchor, prints the
-- spatial hit, its parent chain, local (GetTransform) vs world (CalculateWorldTransform) positions, and the
-- placement id of each level, so we see which entity ApplySceneryDoorPose moves and in which space.
local api = _G.api
local tWorld = api.world.GetWorldAPIs()
local sp, trApi, puppets, placement = tWorld.spatial, tWorld.transform, tWorld.scenery_puppets, tWorld.placement
local out = {}
local Fmt = function(_v)
  if _v == nil then
    return "nil"
  end
  return string.format("(%.2f,%.2f,%.2f)", _v:GetX(), _v:GetY(), _v:GetZ())
end
local NameOf = function(_nEnt)
  local bP, nPid = pcall(puppets.EntityIDToPlacementID, puppets, _nEnt)
  if not bP or nPid == nil then
    return nil, nil
  end
  local bR, sRes = pcall(placement.GetPartResourceName, placement, nPid)
  return (bR and sRes) or nil, nPid
end
local IsDoorName = function(_s)
  if type(_s) ~= "string" then
    return false
  end
  local sLow = string.lower(_s)
  return (string.find(sLow, "door", 1, true) ~= nil or string.find(sLow, "hatch", 1, true) ~= nil) and
    string.find(sLow, "_frame_", 1, true) == nil and string.find(sLow, "aquarium", 1, true) == nil and
    string.find(sLow, "_wall_", 1, true) == nil and string.find(sLow, "canopy", 1, true) == nil
end

local vCam, vYpr = tWorld.CameraModeManager:GetPosYPRZoom()
local nYaw = vYpr and vYpr:GetX() or 0
table.insert(out, "cam=" .. Fmt(vCam) .. string.format(" yaw=%.2f", nYaw))
local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0)
-- Fixed ground anchor (the autotest camera drifts between runs).
local nAx, nAz = 280, -140
local nAy = require("PZ2Coop.AT_Helpers").RaycastGroundY(nAx, nAz, vCam:GetY())
local vAnchor = require("Vector3"):new(nAx, nAy, nAz)
table.insert(out, "anchor=" .. Fmt(vAnchor))
local tHits = sp:SphereQuery(vAnchor, 8, nFlags, 0, 256) or {}
local tSeen, nDoors = {}, 0
for _, nHit in ipairs(tHits) do
  -- walk up like ResolveEntityResourceName, recording each level
  local tChain, nCur, sDoor = {}, nHit, nil
  for _ = 1, 4 do
    if nCur == nil then
      break
    end
    local sName, nPid = NameOf(nCur)
    local bL, trL = pcall(trApi.GetTransform, trApi, nCur)
    local bW, trW = pcall(trApi.CalculateWorldTransform, trApi, nCur)
    table.insert(tChain, string.format("[%s pid=%s name=%s local=%s world=%s]", tostring(nCur), tostring(nPid),
      tostring(sName), bL and trL and Fmt(trL:GetPos()) or "err", bW and trW and Fmt(trW:GetPos()) or "err"))
    if sName ~= nil then
      sDoor = IsDoorName(sName) and sName or nil
      break
    end
    local bPar, nPar = pcall(trApi.GetParent, trApi, nCur)
    if not bPar or nPar == nil or nPar == nCur then
      break
    end
    nCur = nPar
  end
  if sDoor ~= nil and not tSeen[nHit] and nDoors < 6 then
    tSeen[nHit] = true
    nDoors = nDoors + 1
    local bPar, nPar = pcall(trApi.GetParent, trApi, nHit)
    table.insert(out, "hit=" .. tostring(nHit) .. " parent=" .. tostring(bPar and nPar) .. " chain=" .. table.concat(tChain, ">"))
  end
end
table.insert(out, "doors=" .. nDoors)

if nDoors == 0 then
  local db = api.database
  local ps = db.GetPreparedStatementInstance("ModularScenery", "GetSceneryPartDataForTestWithContentPack")
  db.BindComplete(ps)
  db.Step(ps)
  local tAll = db.GetAllResults(ps, false) or {}
  local tNames = {}
  for _, part in pairs(tAll) do
    local sName = part[2] or part[1]
    if IsDoorName(sName) and string.find(string.lower(sName), "_door", 1, true) ~= nil and #tNames < 40 then
      tNames[#tNames + 1] = sName
    end
  end
  table.sort(tNames)
  table.insert(out, "doorParts=" .. table.concat(tNames, ","))
  local sPick = PICK or "PL_Door_01"
  if sPick ~= nil then
    local x, y, z = nAx, nAy, nAz
    require("PZ2Coop.BuildSync").OnPacket({nType = 0x20, tData = {k = "p", n = sPick,
      x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5), z = math.floor(z * 100 + 0.5), yaw = 0}})
    table.insert(out, "placed=" .. sPick .. " at " .. string.format("(%.1f,%.1f,%.1f) - rerun", x, y, z))
  end
end
return table.concat(out, " ")
