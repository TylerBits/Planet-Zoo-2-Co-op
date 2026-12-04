-- Eval probe: staff building built-in doors (door swings the frame, closed door has no collision). Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/staff_building_door.lua --warm --keep-open
-- CENTER = {x, y, z} (global) searches there; default: the player / camera position. Lists every entity within
-- RADIUS (default 12 m) whose resolved resource name (or debug name of it or a parent) mentions door/staff, with
-- its parent chain and child tree, plus how pz2coop.actions classifies the hit for the explore-mode prompt.
local api = _G.api
local tWorld = api.world.GetWorldAPIs()
local trApi, sp, puppets, placement = tWorld.transform, tWorld.spatial, tWorld.scenery_puppets, tWorld.placement
local V = require("Vector3")
local F = function(v)
  return v and string.format("(%.2f,%.2f,%.2f)", v:GetX(), v:GetY(), v:GetZ()) or "nil"
end
local ResName = function(_n)
  local bOk, s = pcall(function()
    return placement:GetPartResourceName(puppets:EntityIDToPlacementID(_n))
  end)
  return bOk and type(s) == "string" and s or nil
end
local DebugName = function(_n)
  local bOk, s = pcall(api.entity.GetEntityDebugName, _n)
  return bOk and s ~= nil and tostring(s) or ""
end
local Pos = function(_n)
  local bOk, tr = pcall(trApi.CalculateWorldTransform, trApi, _n)
  return bOk and tr and tr:GetPos() or nil
end
local Interesting = function(_s)
  local sLow = string.lower(_s or "")
  return string.find(sLow, "door", 1, true) ~= nil or string.find(sLow, "staff", 1, true) ~= nil
end

local vC
if type(CENTER) == "table" then
  vC = V:new(CENTER[1], CENTER[2], CENTER[3])
else
  local Presence = require("PZ2Coop.Presence")
  local tPose = Presence.GetOwnPose and Presence.GetOwnPose() or nil
  if type(tPose) == "table" and tPose.x ~= nil then
    vC = V:new(tPose.x, tPose.y, tPose.z)
  else
    vC = tWorld.CameraModeManager:GetPosYPRZoom()
  end
end
local nRadius = RADIUS or 8
local nFlags = 0
for _, sFlag in ipairs({"Flag_Scenery", "Flag_NonStaticScenery", "Flag_Facility", "Flag_Building",
  "Flag_FirstPersonObstruction", "Flag_Exhibit", "Flag_Prop"}) do
  if type(sp[sFlag]) == "number" then
    nFlags = nFlags | sp[sFlag]
  end
end
local tHits = sp:SphereQuery(vC, nRadius, nFlags, 0, 1024) or {}
local out = {"center=" .. F(vC) .. " hits=" .. #tHits}
local tSeen, nShown = {}, 0
for _, nHit in ipairs(tHits) do
  local tChain, nCur, bHit = {}, nHit, false
  for _ = 1, 6 do
    if nCur == nil then
      break
    end
    local sRes, sDbg = ResName(nCur), DebugName(nCur)
    tChain[#tChain + 1] = string.format("%s[%s|%s]%s", tostring(nCur), tostring(sRes), sDbg, F(Pos(nCur)))
    if Interesting(sRes) or Interesting(sDbg) then
      bHit = true
    end
    local bP, nPar = pcall(trApi.GetParent, trApi, nCur)
    if not bP or nPar == nil or nPar == nCur then
      break
    end
    nCur = nPar
  end
  if bHit and not tSeen[nHit] and nShown < 25 then
    tSeen[nHit] = true
    nShown = nShown + 1
    local tKids = {}
    local bC, tK = pcall(trApi.DebugGetChildren, trApi, nHit)
    if bC and type(tK) == "table" then
      for _, nK in ipairs(tK) do
        if nK ~= nHit and #tKids < 8 then
          tKids[#tKids + 1] = tostring(nK) .. "'" .. DebugName(nK) .. "'"
        end
      end
    end
    out[#out + 1] = "HIT " .. table.concat(tChain, " < ") .. " kids=" .. table.concat(tKids, ",")
  end
end
out[#out + 1] = "shown=" .. nShown
return table.concat(out, " || ")
