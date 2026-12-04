-- Eval probe: path volume outline (edge points + railing style) for the path chunks around the player. Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/path_outline_probe.lua --warm --keep-open
-- Resolves chunk entity -> volume ID (self, then transform parents) and dumps volumes:GetVolumeOutline(id):
-- outline type / style, then per edge vPos, sEdgeType, tEdgeStyle keys (sRailingOverrideType) and other fields.
-- Logs "PZ2PO ..." lines.
local api = _G.api
local Vector3 = require("Vector3")
local Bridge = require("PZ2Coop.Bridge")
local w = api.world.GetWorldAPIs()
local sp, vol, tr = w.spatial, w.volumes, w.transform
local vC = w.CameraModeManager:GetPosYPRZoom()
local cx, cy, cz = vC:GetX(), vC:GetY(), vC:GetZ()
local V = function(_v)
  if type(_v) == "userdata" or type(_v) == "table" then
    local bOk, s = pcall(function() return string.format("(%.2f,%.2f,%.2f)", _v:GetX(), _v:GetY(), _v:GetZ()) end)
    if bOk then return s end
  end
  return tostring(_v)
end
local Dump = function(_t, _nDepth)
  if type(_t) ~= "table" then return V(_t) end
  local tK = {}
  for k, v in pairs(_t) do
    local sV = (type(v) == "table" and (_nDepth or 0) < 2) and ("{" .. "" .. "}") or V(v)
    if type(v) == "table" and (_nDepth or 0) < 2 then
      local tI = {}
      for k2, v2 in pairs(v) do tI[#tI + 1] = tostring(k2) .. "=" .. V(v2) end
      table.sort(tI)
      sV = "{" .. table.concat(tI, ",") .. "}"
    end
    tK[#tK + 1] = tostring(k) .. "=" .. sV
  end
  table.sort(tK)
  return table.concat(tK, " ")
end
local tVols, nChunks = {}, 0
for _, e in ipairs(sp:CylinderQuery(Vector3:new(cx, cy - 6, cz), Vector3:new(cx, cy + 4, cz), 10, sp.Flag_Path, 0, 64) or {}) do
  nChunks = nChunks + 1
  local tTry, n = {}, e
  for _ = 1, 4 do
    if n == nil then break end
    for _, tArgs in ipairs({{}, {false}, {false, false}, {true, false}}) do
      local bOk, id = pcall(vol.GetVolumeIDFromEntityID, vol, n, table.unpack(tArgs))
      tTry[#tTry + 1] = tostring(n) .. "/" .. #tArgs .. "=" .. (bOk and tostring(id) or "err")
      if bOk and id ~= nil and tVols[id] == nil then tVols[id] = e end
    end
    local bP, nPar = pcall(tr.GetParent, tr, n)
    n = bP and nPar or nil
  end
  Bridge.Log("PZ2PO chunk " .. tostring(e) .. " " .. table.concat(tTry, " "))
end
local nVols = 0
for id, e in pairs(tVols) do
  nVols = nVols + 1
  local bOk, t = pcall(vol.GetVolumeOutline, vol, id)
  if not bOk or type(t) ~= "table" then
    Bridge.Log("PZ2PO vol " .. tostring(id) .. " outline err " .. tostring(t))
  else
    local tHead = {}
    for k, v in pairs(t) do
      if type(k) ~= "number" then tHead[#tHead + 1] = tostring(k) .. "=" .. (type(v) == "table" and ("{" .. Dump(v, 2) .. "}") or V(v)) end
    end
    Bridge.Log(string.format("PZ2PO vol %s (chunk %s) edges=%d %s", tostring(id), tostring(e), #t, table.concat(tHead, " ")))
    for i = 1, math.min(#t, 24) do
      Bridge.Log("PZ2PO   edge " .. i .. " " .. Dump(t[i], 0))
    end
  end
end
local sOut = string.format("PZ2PO at=(%.2f,%.2f,%.2f) chunks=%d vols=%d", cx, cy, cz, nChunks, nVols)
Bridge.Log(sOut)
Bridge.Flush(true)
return sOut
