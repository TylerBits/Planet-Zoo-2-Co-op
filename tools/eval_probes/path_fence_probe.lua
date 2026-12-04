-- Eval probe: what path fences (path barrier scenery parts and path-edge railings) expose for collision. Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/path_fence_probe.lua --warm --keep-open
-- Search origin: camera, or _G.PZ2COOP_PF_AT = {x, y, z}. Radius: _G.PZ2COOP_PF_R (default 40 m).
-- Logs "PZ2PF ..." lines:
--   barrier: crowd-discomfort scenery parts (scenery:IsCrowdDiscomfortPart) with spatial flags, AABB, and which
--            api.physics Flag_* a horizontal ray through the AABB centre hits (knee / waist height).
--   path:    path chunks with, per physics flag, the nearest horizontal hit from the chunk centre outward (8 dirs)
--            at 0.5 m / 0.9 m above the chunk top surface (railings show up as hits inside the chunk AABB).
local api = _G.api
local Vector3 = require("Vector3")
local Bridge = require("PZ2Coop.Bridge")
local w = api.world.GetWorldAPIs()
local sp, ph = w.spatial, api.physics
local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
local F2 = function(_n) return string.format("%.2f", _n) end

local vC = w.CameraModeManager:GetPosYPRZoom()
local tAt = rawget(_G, "PZ2COOP_PF_AT") -- own global: walk_gate_sim's PZ2COOP_SIM_AT lingers between evals
if type(tAt) == "table" then
  vC = Vector3:new(tAt[1], tAt[2], tAt[3])
end
local cx, cy, cz = vC:GetX(), vC:GetY(), vC:GetZ()
local nR = rawget(_G, "PZ2COOP_PF_R") or 40

-- Every physics flag the build exposes, tested one at a time.
local tPF = {}
for k, v in pairs(ph) do
  if type(k) == "string" and string.sub(k, 1, 5) == "Flag_" and type(v) == "number" and v ~= 0 then
    tPF[#tPF + 1] = {k, v}
  end
end
table.sort(tPF, function(a, b) return a[1] < b[1] end)

local RayFlags = function(_vA, _vB)
  local tOut = {}
  for _, t in ipairs(tPF) do
    local bOk, tHits = pcall(ph.RayCast, nPhys, _vA, _vB, t[2], 1)
    local h = bOk and type(tHits) == "table" and tHits[1] or nil
    if h ~= nil then
      local sE = ""
      for hk, hv in pairs(h) do
        if type(hv) == "number" and string.find(hk, "Ent", 1, true) then
          sE = sE .. " " .. hk .. "=" .. tostring(hv)
        end
      end
      tOut[#tOut + 1] = string.sub(t[1], 6) .. "@" .. (type(h.nDistance) == "number" and F2(h.nDistance) or "?") .. sE
    end
  end
  return table.concat(tOut, ",")
end

local tSpNames = {}
for k, v in pairs(sp) do
  if type(k) == "string" and string.sub(k, 1, 5) == "Flag_" and type(v) == "number" then
    tSpNames[#tSpNames + 1] = {k, v}
  end
end
local SpFlags = function(_e)
  local bOk, n = pcall(sp.GetFlagsFromEntityID, sp, _e)
  if not bOk or type(n) ~= "number" then return "?" end
  local t = {}
  for _, f in ipairs(tSpNames) do
    if n & f[2] ~= 0 then t[#t + 1] = string.sub(f[1], 6) end
  end
  return table.concat(t, "|")
end

local AABB = function(_e)
  local bOk, vMin, vMax = pcall(sp.GetShapeAABB, sp, _e)
  if bOk and vMin ~= nil and vMax ~= nil then
    return vMin:GetX(), vMin:GetY(), vMin:GetZ(), vMax:GetX(), vMax:GetY(), vMax:GetZ()
  end
end

-- One query per flag family.
local tHits, tSeenHit = {}, {}
for _, nQ in ipairs({sp.Flag_Path, sp.Flag_Scenery, sp.Flag_PathExtra, sp.Flag_NonStaticScenery}) do
  if type(nQ) == "number" then
    for _, e in ipairs(sp:CylinderQuery(Vector3:new(cx, cy - 60, cz), Vector3:new(cx, cy + 60, cz), nR, nQ, 0, 2000) or {}) do
      if not tSeenHit[e] then
        tSeenHit[e] = true
        tHits[#tHits + 1] = e
      end
    end
  end
end
local nBar, nPath, nShownPath = 0, 0, 0
local tFlagCount = {}
for _, nEnt in ipairs(tHits) do
  local sFl = SpFlags(nEnt)
  tFlagCount[sFl] = (tFlagCount[sFl] or 0) + 1
  local bP, nPart = pcall(w.scenery_puppets.EntityIDToPlacementID, w.scenery_puppets, nEnt)
  local bCD = false
  if bP and nPart ~= nil then
    local bC, b = pcall(w.scenery.IsCrowdDiscomfortPart, w.scenery, nPart)
    bCD = bC and b == true
  end
  local x0, y0, z0, x1, y1, z1 = AABB(nEnt)
  if bCD and x0 ~= nil and nBar < 25 then
    nBar = nBar + 1
    local mx, mz = (x0 + x1) / 2, (z0 + z1) / 2
    local sName = ""
    pcall(function()
      local Presence = require("PZ2Coop.Presence")
      sName = tostring(Presence.ResolveEntityName and Presence.ResolveEntityName(w, nEnt) or "")
    end)
    local tRows = {}
    for _, nH in ipairs({0.4, 0.9}) do
      local y = y0 + nH
      -- across the thin axis
      local bX = (x1 - x0) < (z1 - z0)
      local vA = bX and Vector3:new(x0 - 1.5, y, mz) or Vector3:new(mx, y, z0 - 1.5)
      local vB = bX and Vector3:new(x1 + 1.5, y, mz) or Vector3:new(mx, y, z1 + 1.5)
      tRows[#tRows + 1] = "h" .. nH .. "{" .. RayFlags(vA, vB) .. "}"
    end
    Bridge.Log(string.format("PZ2PF barrier ent=%s part=%s name=%s sp=%s aabb=(%s,%s,%s)-(%s,%s,%s) %s", tostring(nEnt),
      tostring(nPart), sName, sFl, F2(x0), F2(y0), F2(z0), F2(x1), F2(y1), F2(z1), table.concat(tRows, " ")))
  elseif sp.Flag_Path ~= nil and x0 ~= nil and sFl:find("Path", 1, true) == 1 then
    nPath = nPath + 1
    if nShownPath < 12 then
      nShownPath = nShownPath + 1
      local mx, mz = (x0 + x1) / 2, (z0 + z1) / 2
      local nReach = math.max(x1 - x0, z1 - z0) / 2 + 0.5
      local tRows = {}
      -- Walk surface: GetNavPartFromRay down through the chunk centre (path AABBs reach ~4 m above the deck).
      local nSurf = y0
      pcall(function()
        local _, vHit = w.volumes:GetNavPartFromRay(Vector3:new(mx, y1 + 1.0, mz), Vector3:new(0, -1, 0))
        if vHit ~= nil then nSurf = vHit.GetY and vHit:GetY() or vHit:Y() end
      end)
      tRows[1] = "surf=" .. F2(nSurf)
      for _, nH in ipairs({0.5, 0.9}) do
        local y = nSurf + nH
        for i = 0, 7 do
          local a = i * math.pi / 4
          local s = RayFlags(Vector3:new(mx, y, mz), Vector3:new(mx + math.sin(a) * nReach, y, mz + math.cos(a) * nReach))
          if s ~= "" then tRows[#tRows + 1] = "h" .. nH .. "d" .. i .. "{" .. s .. "}" end
        end
      end
      local sVol = ""
      pcall(function()
        local nVol = w.volumes:GetVolumeIDFromEntityID(nEnt, false, false)
        sVol = " vol=" .. tostring(nVol)
      end)
      Bridge.Log(string.format("PZ2PF path ent=%s sp=%s%s aabb=(%s,%s,%s)-(%s,%s,%s) %s", tostring(nEnt), sFl, sVol,
        F2(x0), F2(y0), F2(z0), F2(x1), F2(y1), F2(z1), table.concat(tRows, " ")))
    end
  end
end
-- Ring around the search origin (stand next to a railing / barrier in explore mode): 16 horizontal 3 m rays per
-- physics flag at knee / waist height above the feet, plus the spatial entities within 3 m of the feet.
local nFeetY = cy - require("Components.Cameras.WalkingCamera").GetDefaultWalkingHeight()
for _, nH in ipairs({0.4, 0.9}) do
  local tRows = {}
  for i = 0, 15 do
    local a = i * math.pi / 8
    local s = RayFlags(Vector3:new(cx, nFeetY + nH, cz), Vector3:new(cx + math.sin(a) * 3, nFeetY + nH, cz + math.cos(a) * 3))
    tRows[#tRows + 1] = "d" .. i .. "{" .. s .. "}"
  end
  Bridge.Log("PZ2PF ring feet=" .. F2(nFeetY) .. " h" .. nH .. " " .. table.concat(tRows, " "))
end
local tNear = {}
for _, nQ in ipairs({sp.Flag_Path, sp.Flag_Scenery, sp.Flag_PathExtra, sp.Flag_NonStaticScenery, sp.Flag_HabitatBoundary}) do
  if type(nQ) == "number" then
    for _, e in ipairs(sp:CylinderQuery(Vector3:new(cx, nFeetY - 1, cz), Vector3:new(cx, nFeetY + 2.5, cz), 3, nQ, 0, 64) or {}) do
      local x0, y0, z0, x1, y1, z1 = AABB(e)
      local bP, nPart = pcall(w.scenery_puppets.EntityIDToPlacementID, w.scenery_puppets, e)
      local bC, bCD = false, nil
      if bP and nPart ~= nil then bC, bCD = pcall(w.scenery.IsCrowdDiscomfortPart, w.scenery, nPart) end
      tNear[#tNear + 1] = string.format("%s[%s part=%s cd=%s aabb=(%s,%s,%s)-(%s,%s,%s)]", tostring(e), SpFlags(e),
        tostring(nPart), tostring(bC and bCD), F2(x0 or 0), F2(y0 or 0), F2(z0 or 0), F2(x1 or 0), F2(y1 or 0), F2(z1 or 0))
    end
  end
end
Bridge.Log("PZ2PF near " .. table.concat(tNear, " "))
local tFC = {}
for k, v in pairs(tFlagCount) do tFC[#tFC + 1] = k .. ":" .. v end
table.sort(tFC)
local sOut = string.format("PZ2PF at=(%s,%s,%s) r=%s hits=%d barriers=%d paths=%d physflags=%d | %s", F2(cx), F2(cy), F2(cz),
  tostring(nR), #tHits, nBar, nPath, #tPF, table.concat(tFC, " "))
Bridge.Log(sOut)
Bridge.Flush(true)
return sOut
