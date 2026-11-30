-- Screenshot helper: hosts a room, shows two made-up guests and the HUD room code. The eval run's own "leave" is
-- swallowed once so the room stays open.
local Bridge = require("PZ2Coop.Bridge")
local st = rawget(_G, "__PZ2CoopBridgeState")
local fnSend = Bridge.SendCommand
Bridge.SendCommand = function(sCmd, t)
  if sCmd == "leave" then
    Bridge.SendCommand = fnSend
    return
  end
  return fnSend(sCmd, t)
end
if Bridge.GetRole() == "none" then
  Bridge.SendCommand = fnSend -- the runner only leaves while hosting; run this probe again for the guests
  fnSend("host")
  fnSend("prefs", {streamer = "1", hud_code = "1"})
  return "hosting; run again"
end
st.tLoopIn = {{sKind = "event", tData = {event = "players", self = 0, list = {
  {slot = 0, role = "host", id = "1", name = "Host"}, {slot = 1, role = "builder", id = "2", name = "Alex"},
  {slot = 2, role = "viewer", id = "3", name = "Sam"}}}}}
return "guests added"
