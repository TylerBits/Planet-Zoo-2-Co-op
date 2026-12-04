-- Eval probe: entity tree of scenery door parts (is the leaf a separate child? which nodes carry collision or
-- animation?). Read-only after the first run.
--   python tools/test_live_game.py --eval-file tools/eval_probes/door_tree.lua --warm --keep-open
-- Run 1 places one of each door part in a row at a fixed ground anchor (remote place-part job, sent nowhere).
-- Run 2 prints, per part, every descendant: debug name, local position/yaw and provided features.
local api = _G.api
local tWorld = api.world.GetWorldAPIs()
local trApi, sp, puppets, placement = tWorld.transform, tWorld.spatial, tWorld.scenery_puppets, tWorld.placement
local V = require("Vector3")
local tParts = PARTS or {"PL_Door_01", "PL_Door_02", "LEG_CC_Door_01", "SO_Door_01", "PL_Fence_05_Door_1m"}
local nAx, nAz, nStep = 280, -140, 4
local tFeatures = {"model", "physics", "physicsbody", "collision", "motiongraph", "bakedanimation", "animation",
  "animationcontrol", "modelskeleton", "rendergroup", "attachpoint"}
local F = function(v)
  return v and string.format("(%.2f,%.2f,%.2f)", v:GetX(), v:GetY(), v:GetZ()) or "nil"
end
local Features = function(_n)
  local t = {}
  for _, sF in ipairs(tFeatures) do
    local bOk, bHas = pcall(function()
      return api.entity.IsFeatureProvidedByEntity(_n, api.componentmanager.LookupFeatureID(sF))
    end)
    if bOk and bHas then
      t[#t + 1] = sF
    end
  end
  return table.concat(t, "+")
end
local Node = function(_n)
  local bN, sName = pcall(api.entity.GetEntityDebugName, _n)
  local bT, tr = pcall(trApi.GetTransform, trApi, _n)
  local sYaw = "?"
  if bT and tr ~= nil then
    pcall(function()
      sYaw = string.format("%.0f", math.deg(tr:GetOr():ToYawPitchRoll():GetX()))
    end)
  end
  return string.format("%s'%s'%s y%s{%s}", tostring(_n), bN and tostring(sName) or "?",
    bT and tr and F(tr:GetPos()) or "?", sYaw, Features(_n))
end
local Dump
Dump = function(_n, _nDepth, _out)
  if _nDepth > 5 or #_out > 40 then
    return
  end
  _out[#_out + 1] = string.rep(">", _nDepth) .. Node(_n)
  local bC, tKids = pcall(trApi.DebugGetChildren, trApi, _n)
  if bC and type(tKids) == "table" then
    for _, nKid in ipairs(tKids) do
      if nKid ~= _n then
        Dump(nKid, _nDepth + 1, _out)
      end
    end
  end
end

local out, nMissing = {}, 0
for i, sPart in ipairs(tParts) do
  local x, z = nAx + (i - 1) * nStep, nAz
  local y = require("PZ2Coop.AT_Helpers").RaycastGroundY(x, z, 0)
  local tHits = sp:SphereQuery(V:new(x, y, z), 1.5, (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0), 0, 512) or {}
  local nFound
  for _, e in ipairs(tHits) do
    local bOk, sName = pcall(function()
      return placement:GetPartResourceName(puppets:EntityIDToPlacementID(e))
    end)
    if bOk and type(sName) == "string" and string.lower(sName) == string.lower(sPart) then
      nFound = e
      break
    end
  end
  if nFound == nil then
    nMissing = nMissing + 1
    require("PZ2Coop.BuildSync").OnPacket({nType = 0x20, tData = {k = "p", n = sPart,
      x = math.floor(x * 100 + 0.5), y = math.floor(y * 100 + 0.5), z = math.floor(z * 100 + 0.5), yaw = 0}})
    out[#out + 1] = sPart .. ": placed"
  else
    local tTree = {}
    local bP, nPar = pcall(trApi.GetParent, trApi, nFound)
    Dump(nFound, 0, tTree)
    out[#out + 1] = sPart .. " parent=" .. tostring(bP and nPar) .. ": " .. table.concat(tTree, " ")
  end
end
if nMissing > 0 then
  out[#out + 1] = "rerun"
end
return table.concat(out, " || ")
