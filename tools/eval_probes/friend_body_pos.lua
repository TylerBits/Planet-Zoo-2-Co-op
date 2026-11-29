-- Where the friend's avatar body and the camera are (PHY-01 / fw_habitat_gate_blueprint: is the loopback
-- friend standing on the mirror habitat spot, +50 m x?).
local api = _G.api
local Presence = require("PZ2Coop.Presence")
local out = {}
local tWorld = api.world.GetWorldAPIs()
local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
table.insert(out, string.format("cam=(%.1f,%.1f,%.1f)", vCam:GetX(), vCam:GetY(), vCam:GetZ()))
local nBody = Presence.GetFriendBody()
table.insert(out, "friendBody=" .. tostring(nBody))
if nBody ~= nil then
  local bOk, v = pcall(function() return api.transform.GetPosition(nBody) end)
  table.insert(out, "friendPos=" .. (bOk and v and string.format("(%.1f,%.1f,%.1f)", v:GetX(), v:GetY(), v:GetZ()) or tostring(v)))
end
local tPose = Presence.GetFriendPose()
if type(tPose) == "table" then
  for k, v in pairs(tPose) do
    table.insert(out, "pose." .. tostring(k) .. "=" .. tostring(v))
  end
end
return table.concat(out, " ")
