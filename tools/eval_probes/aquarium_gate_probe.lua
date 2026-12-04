-- Eval probe: why aquarium guest gates (glass tunnel entrance) still block the explore-mode player.
--   python tools/test_live_game.py --eval-file tools/eval_probes/aquarium_gate_probe.lua --warm --keep-open
-- Stand in explore mode ~1 m in front of the entrance first. Enables Presence walk debug (throttled "walkdbg"
-- lines in diag.log while walking) and dumps every Flag_HabitatBoundary entity within 5 m of the camera:
-- entity/placement names, boundary panel type + endpoints, attached prop data and prop world pose.
-- Set _G.PZ2COOP_WALKDBG_OFF = true in an --eval to turn the walk debug back off.
local api = _G.api
local Vector3 = require("Vector3")
local Presence = require("PZ2Coop.Presence")
local tWorld = api.world.GetWorldAPIs()
local sp, hb, trApi = tWorld.spatial, tWorld.habitatboundary, tWorld.transform
local puppets, placement = tWorld.scenery_puppets, tWorld.placement
local out = {}

Presence.SetWalkDebug(_G.PZ2COOP_WALKDBG_OFF ~= true)
table.insert(out, "walkdbg=" .. tostring(_G.PZ2COOP_WALKDBG_OFF ~= true))

local Fmt = function(_v)
  if _v == nil then
    return "nil"
  end
  return string.format("(%.2f,%.2f,%.2f)", _v:GetX(), _v:GetY(), _v:GetZ())
end
local PlacementName = function(_nEnt)
  if puppets == nil or placement == nil then
    return nil
  end
  local bP, nPid = pcall(puppets.EntityIDToPlacementID, puppets, _nEnt)
  if not bP or nPid == nil then
    return nil
  end
  local bR, sRes = pcall(placement.GetPartResourceName, placement, nPid)
  return bR and sRes or nil
end
local EntName = function(_nEnt)
  local bN, sN = pcall(api.entity.GetName, _nEnt)
  return bN and sN or nil
end
local Pose = function(_nEnt)
  local bT, tr = pcall(trApi.CalculateWorldTransform, trApi, _nEnt)
  if not bT or tr == nil then
    return "pose=nil"
  end
  local vP = tr.GetPos and tr:GetPos() or nil
  local vF = tr.GetF and tr:GetF() or nil
  return "pos=" .. Fmt(vP) .. " f=" .. Fmt(vF)
end
local DataFields = function(_o)
  if _o == nil or _o.GetAllData == nil then
    return "nil"
  end
  local bD, d = pcall(_o.GetAllData, _o)
  if not bD or type(d) ~= "table" then
    return "nodata"
  end
  local t = {}
  for k, v in pairs(d) do
    local tv = type(v)
    if tv == "string" or tv == "boolean" or tv == "number" then
      t[#t + 1] = tostring(k) .. "=" .. tostring(v)
    elseif tv == "userdata" and v.GetX ~= nil then
      t[#t + 1] = tostring(k) .. "=" .. Fmt(v)
    end
  end
  table.sort(t)
  return "{" .. table.concat(t, ",") .. "}", d
end

local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
table.insert(out, "cam=" .. Fmt(vCam))
local bQ, tHits = pcall(sp.SphereQuery, sp, Vector3:new(vCam:GetX(), vCam:GetY() - 1.0, vCam:GetZ()), 5.0,
  sp.Flag_HabitatBoundary, 0, 48)
if not bQ or type(tHits) ~= "table" then
  table.insert(out, "SphereQuery failed: " .. tostring(tHits))
  return table.concat(out, " | ")
end
table.insert(out, "hits=" .. #tHits)
local tSeenProp = {}
for _, nEnt in ipairs(tHits) do
  local sLine = string.format("[ent=%s name=%s place=%s %s", tostring(nEnt), tostring(EntName(nEnt)),
    tostring(PlacementName(nEnt)), Pose(nEnt))
  local bB, bHit, oPanel, oPost, oProp = pcall(hb.GetBoundaryObjectFromEntity, hb, nEnt)
  if bB and bHit then
    local sPanel, dPanel = DataFields(oPanel)
    if type(dPanel) == "table" then
      sLine = sLine .. string.format(" panel{type=%s a=%s b=%s h=%s/%s}", tostring(dPanel.sBoundaryType),
        Fmt(dPanel.vBasePosStart), Fmt(dPanel.vBasePosEnd), tostring(dPanel.nWorldHeightStart),
        tostring(dPanel.nWorldHeightEnd))
      if oProp == nil then
        oProp = dPanel.oAttachedProp
      end
    else
      sLine = sLine .. " panel=" .. tostring(sPanel)
    end
    if oPost ~= nil then
      sLine = sLine .. " post=yes"
    end
    if oProp ~= nil and not tSeenProp[oProp] then
      tSeenProp[oProp] = true
      local sProp, dProp = DataFields(oProp)
      sLine = sLine .. " prop=" .. sProp
      if type(dProp) == "table" and dProp.nEntityID ~= nil then
        sLine = sLine .. string.format(" propEnt{name=%s place=%s %s}", tostring(EntName(dProp.nEntityID)),
          tostring(PlacementName(dProp.nEntityID)), Pose(dProp.nEntityID))
      end
    elseif oProp ~= nil then
      sLine = sLine .. " prop=(seen)"
    end
  else
    sLine = sLine .. " boundary=none"
  end
  table.insert(out, sLine .. "]")
end
return table.concat(out, " | ")
