"""Offline test for the Lua -> DLL ring writer in src/ovl_mod/pz2coop.bridge.lua (run: python tools/test_bridge.py).

A fake DLL reads the shared table. Checks that a batch larger than the 64 KB ring still arrives complete and in order.
Needs: pip install lupa.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.bridge.lua").read_text(encoding="utf-8")

HARNESS = r"""
local function esc(v) return '"' .. tostring(v) .. '"' end
api = {
  time = {GetTotalTimeUnscaled = function() return 1 end},
  json = {Stringify = function(t)
    local out = {}
    for k, v in pairs(t) do table.insert(out, esc(k) .. ":" .. esc(v)) end
    return true, "{" .. table.concat(out, ",") .. "}"
  end, Parse = function() return true, {} end},
}
local Bridge = {}
module = function() return Bridge end
assert(load(SOURCE, "bridge"))("PZ2Coop.Bridge")
assert(Bridge.Open())
local t = rawget(_G, "__PZ2CoopBridgeState").t
t[5] = 1 -- claimed by the DLL
local read = {}
local function dll()
  while t[10] < t[9] do
    local v = t[16 + 1 + t[10] % 8192]
    for _ = 1, 8 do
      local n = v % 256
      table.insert(read, string.char(n))
      v = (v - n) // 256
    end
    t[10] = t[10] + 1
  end
end
local N = 110
for i = 1, N do Bridge.SendCommand("diag", {msg = "L" .. i .. "." .. string.rep("x", 900)}) end
for _ = 1, 200 do Bridge.Update(0.03) dll() end
local text = table.concat(read)
local last = 0
for n in string.gmatch(text, "L(%d+)%.x") do
  assert(tonumber(n) == last + 1, "line " .. n .. " after " .. last)
  last = last + 1
end
assert(last == N, "only " .. last .. " of " .. N .. " lines reached the DLL")
assert(string.find(string.match(text, "^([^\n]*)\n"), "hello", 1, true), "hello is not the first line")
assert(string.sub(text, -1) == "\n", "stream does not end on a line")
Bridge.SendCommand("after")
for _ = 1, 5 do Bridge.Update(0.03) dll() end
assert(string.find(table.concat(read), '"after"', 1, true), "nothing sent after the big batch")
-- A guest keeps the host's edits while the host's zoo loads and hands them to the new park's handler, in order.
local state = rawget(_G, "__PZ2CoopBridgeState")
local function pump(...)
  local tIn = {...}
  Bridge.Update = function() return tIn end
  Bridge.Pump(0.03)
end
local function packet(nType, tData) return {sKind = "packet", nType = nType, tData = tData or {}, sFile = nType == 3 and "save" or nil} end
local tOld, tNew = {}, {}
state.sRole = "client"
Bridge.SetHandler(function(m) table.insert(tOld, m) end)
pump(packet(0x20, {id = "before"}))
assert(#tOld == 1 and tOld[1].bReplay == nil, "live edit not delivered")
pump(packet(3), packet(0x20, {id = "a"}), packet(0x30, {k = "roster"}))
assert(#tOld == 3 and tOld[2].nType == 3 and tOld[3].nType == 0x30, "edit reached the zoo that is being replaced")
Bridge.SetHandler(nil)
pump(packet(0x21, {id = "b"}))
pump()
assert(#tNew == 0)
Bridge.SetHandler(function(m) table.insert(tNew, m) end)
pump(packet(0x20, {id = "c"}))
assert(#tNew == 3 and tNew[1].tData.id == "a" and tNew[2].tData.id == "b" and tNew[3].tData.id == "c", "edits lost or reordered")
assert(tNew[1].bReplay and tNew[2].bReplay and not tNew[3].bReplay, "replay mark wrong")
-- leaving drops what waits; the next session starts clean
pump(packet(3), packet(0x20, {id = "d"}))
pump({sKind = "event", tData = {event = "left"}})
Bridge.SetHandler(function(m) table.insert(tNew, m) end)
local nNew = #tNew
pump()
assert(#tNew == nNew, "edit of a left session replayed")
-- The host's own edits wait until its save has been sent.
state.sRole = "host"
state.tOutLines = {}
Bridge.HoldEdits()
Bridge.SendPacket(0x20, nil, {id = "h"})
Bridge.SendPacket(0x31, nil, {id = "pose"})
Bridge.SendPacket(2, "save.bin", {})
Bridge.ReleaseEdits()
local sOut = table.concat(state.tOutLines, "|")
local nPose, nSave, nEdit = string.find(sOut, "pose"), string.find(sOut, "save.bin"), string.find(sOut, '"h"')
assert(nPose and nSave and nEdit and nPose < nSave and nSave < nEdit, "edit did not follow the save: " .. sOut)
-- Player list and roles: forged host messages and a viewer's edits never reach the game.
local tGot = {}
state.tHeldIn = nil
Bridge.SetHandler(function(m) table.insert(tGot, m) end)
pump(packet(4, {self = 2, list = {{slot = 0, role = "host", id = "9", name = "H"}, {slot = 1, role = "builder", id = "8", name = "B"},
  {slot = 3, role = "viewer", id = "7", name = "V"}}}))
local tPlayers, nSelf = Bridge.GetPlayers()
assert(nSelf == 2 and tPlayers[3].sRole == "viewer" and tPlayers[1].sName == "B" and #tGot == 0, "player list not taken")
local function from(nSender, nType, tData)
  local n = #tGot
  local m = packet(nType, tData)
  m.nSender = nSender
  pump(m)
  return #tGot > n
end
assert(from(0, 0x30, {k = "roster"}) and from(0, 0x12, {k = "session", op = "host_left_world"}), "host message refused")
assert(not from(1, 0x30, {k = "roster"}) and not from(1, 0x30, {k = "crowd"}) and not from(1, 0x31, {k = "mobs"}) and
  not from(1, 0x12, {k = "session", op = "host_left_world"}) and not from(1, 0x12, {k = "session", op = "rep"}),
  "forged host message accepted")
assert(from(1, 0x20, {}) and from(1, 0x12, {k = "session", op = "speed"}) and from(1, 0x30, {k = "staff"}), "builder refused")
assert(not from(3, 0x20, {}) and not from(3, 0x30, {k = "staff"}) and not from(3, 0x12, {k = "session", op = "speed"}) and
  not from(3, 0x13, {k = "vpose"}), "viewer allowed to change the zoo")
assert(from(3, 0x10, {}) and from(3, 0x12, {k = "action"}) and from(3, 0x12, {group = "TM"}), "viewer not seen")
-- The host's own list arrives as an event; a changed own role is announced once.
state.sRole = "host"
pump({sKind = "event", tData = {event = "players", self = 0, list = {{slot = 0, role = "host", id = "9", name = "H"},
  {slot = 1, role = "viewer", id = "8", name = "B"}}}})
local tHostList, nHostSelf = Bridge.GetPlayers()
assert(nHostSelf == 0 and tHostList[1] ~= nil and tHostList[1].sRole == "viewer", "host does not know its own players")
assert(not from(1, 0x20, {}), "host accepts edits of a viewer")
-- A joined friend's invite is used up (Invite returns after they leave); an unanswered one stays.
pump({sKind = "event", tData = {event = "invited", id = "8"}}, {sKind = "event", tData = {event = "invited", id = "6"}})
pump({sKind = "event", tData = {event = "players", self = 0, list = {{slot = 0, role = "host", id = "9", name = "H"},
  {slot = 1, role = "viewer", id = "8", name = "B"}}}})
assert(Bridge.GetSession().tInvited["8"] == nil and Bridge.GetSession().tInvited["6"] == true, "used invite not cleared")
-- UI-04: a kick (or ban) does not bring the used invite back, so the Invite button is there again.
for _, sReason in ipairs({"kicked", "banned"}) do
  pump({sKind = "event", tData = {event = "peer_disconnected", slot = 1, id = "8", connected = false, reason = sReason}},
    {sKind = "event", tData = {event = "players", self = 0, list = {{slot = 0, role = "host", id = "9", name = "H"}}}})
  assert(Bridge.GetSession().tInvited["8"] == nil, "UI-04: still shown as invited after being " .. sReason)
  pump({sKind = "event", tData = {event = "peer_connected", slot = 1, id = "8"}},
    {sKind = "event", tData = {event = "players", self = 0, list = {{slot = 0, role = "host", id = "9", name = "H"},
      {slot = 1, role = "viewer", id = "8", name = "B"}}}})
end
local function list(sRole)
  return packet(4, {self = 1, list = {{slot = 0, role = "host", id = "9", name = "H"}, {slot = 1, role = sRole, id = "8", name = "B"}}})
end
tGot = {}
pump(list("builder"), list("builder"), list("viewer"))
assert(#tGot == 1 and tGot[1].tData.event == "role_changed" and tGot[1].tData.role == "viewer", "role change not announced once")
pump({sKind = "event", tData = {event = "prefs", streamer = true, hud_code = false, bans = {{id = "7", name = "V"}}}})
assert(Bridge.GetSession().bStreamer and not Bridge.GetSession().bHudCode and #Bridge.GetSession().tBans == 1, "prefs not taken")
-- the DLL's "<type>@<slot>" line through the real receive path
local sIn = "33@3 - {}\n33 - {}\n"
sIn = sIn .. string.rep("\n", (8 - #sIn % 8) % 8)
for k = 0, #sIn // 8 - 1 do
  local v = 0
  for n = 8, 1, -1 do v = v * 256 + string.byte(sIn, k * 8 + n) end
  t[16 + 8192 + 1 + t[11] % 8192] = v
  t[11] = t[11] + 1
end
local tRx = Bridge.Receive()
assert(#tRx == 2 and tRx[1].nType == 33 and tRx[1].nSender == 3 and tRx[2].nSender == 0, "sender not parsed")
-- ANI-02: guest-initiated RequestHostResync drops local pre-resync edits, echoed own fence edits, and pre-base edits.
state.sRole = "client"
state.bPeerConnected = true
state.bLoopback = false
state.tHeldIn = nil
state.tOutLines = {}
pump(packet(4, {self = 1, list = {{slot = 0, role = "host", id = "9", name = "H"}, {slot = 1, role = "builder", id = "8", name = "G"},
  {slot = 2, role = "builder", id = "7", name = "P2"}}}))
local nResyncCallbacks = 0
Bridge.SetResyncRequestListener(function() nResyncCallbacks = nResyncCallbacks + 1 end)
local tResyncOld, tResyncNew = {}, {}
Bridge.SetHandler(function(m) table.insert(tResyncOld, m) end)
Bridge.RequestHostResync()
assert(nResyncCallbacks == 1 and Bridge.IsGuestResyncPending(), "guest resync listener or pending flag missed")
assert(Bridge.SendPacket(0x22, nil, {k = "fence", x0 = 0, z0 = 0, x1 = 10, z1 = 10}) == false,
  "local pre-resync fence edit was not suppressed while resync pending")
local function fromPkt(nSender, nType, tData, sFile)
  return {sKind = "packet", nSender = nSender, nType = nType, tData = tData or {}, sFile = sFile}
end
pump(
  fromPkt(0, 5, {}), -- SAVE_BEGIN
  fromPkt(1, 0x22, {k = "fence", q = 4, tag = "own_pre_resync"}), -- echoed own fence edit before commit
  fromPkt(2, 0x22, {k = "fence", q = 2, tag = "p2_pre_base"}), -- peer 2 edit already in snapshot
  fromPkt(2, 0x22, {k = "fence", q = 3, tag = "p2_post_base"}), -- peer 2 edit after snapshot
  fromPkt(0, 3, {}, "rx_save.bin"), -- SAVE_LOAD_COMMIT
  fromPkt(0, 0x12, {k = "session", op = "base", slot = 1, b = {0, 4, 2}}), -- base covers p1<=4, p2<=2
  fromPkt(1, 0x22, {k = "fence", q = 5, tag = "own_late_echo"}) -- late echoed own edit arriving before reload
)
Bridge.SetHandler(nil)
Bridge.SetHandler(function(m) table.insert(tResyncNew, m) end)
pump()
assert(#tResyncNew == 1 and tResyncNew[1].tData.tag == "p2_post_base",
  "ANI-02: expected only p2_post_base after resync reload, got " .. #tResyncNew)
assert(not Bridge.IsGuestResyncPending(), "guest resync pending flag did not clear after reload")
assert(Bridge.SendPacket(0x22, nil, {k = "fence", x0 = 0, z0 = 0, x1 = 5, z1 = 5}) == true,
  "guest could not send edits after resync completed")
Bridge.SetResyncRequestListener(nil)

-- AVA-04 / AVA-05 / FEAT-01: host room flags (wspd, htags, sth) sync cleanly on join (even before nSelfSlot),
-- via HandshakeHello, base, and unified hostflags (htags), clamp finite bounds, survive reload, and clear on leave.
state.sRole = "client"
state.bPeerConnected = true
state.bLoopback = false
state.nSelfSlot = nil
state.nHostWalkSpeed, state.bHostHideTags, state.nHostStepHeight = nil, nil, nil
-- 1) base arrives BEFORE players/nSelfSlot is populated (AVA-04): must still apply wspd/htags/sth!
pump(fromPkt(0, 0x12, {k = "session", op = "base", slot = 1, wspd = 175, htags = true, sth = 64}))
assert(Bridge.GetHostWalkSpeed() == 175, "AVA-04: base wspd dropped before nSelfSlot")
assert(Bridge.GetHostHideTags() == true, "AVA-05: base htags dropped before nSelfSlot")
assert(Bridge.GetHostStepHeightCm() == 64, "FEAT-01: base sth dropped before nSelfSlot")
-- 2) unified hostflags (htags, wspd, sth) updates immediately and clamps sth bounds
pump(fromPkt(0, 0x12, {k = "session", op = "hostflags", htags = false, wspd = 150, sth = 250}))
assert(Bridge.GetHostHideTags() == false and Bridge.GetHostWalkSpeed() == 150 and Bridge.GetHostStepHeightCm() == 100,
  "AVA-05/FEAT-01: hostflags failed to update or clamp high sth")
pump(fromPkt(0, 0x12, {k = "session", op = "hostflags", htags = true, wspd = 200, sth = 5}))
assert(Bridge.GetHostHideTags() == true and Bridge.GetHostWalkSpeed() == 200 and Bridge.GetHostStepHeightCm() == 20,
  "AVA-05/FEAT-01: hostflags failed to clamp low sth")
-- FEAT-03: jump gravity rides on hostflags, clamped, junk ignored
pump(fromPkt(0, 0x12, {k = "session", op = "hostflags", htags = true, wspd = 200, sth = 5, jgrv = 1}))
assert(Bridge.GetHostJumpGravity() == 25, "FEAT-03: jgrv failed to clamp low")
pump(fromPkt(0, 0x12, {k = "session", op = "hostflags", htags = true, wspd = 200, sth = 5, jgrv = 900}))
assert(Bridge.GetHostJumpGravity() == 200, "FEAT-03: jgrv failed to clamp high")
pump(fromPkt(0, 0x12, {k = "session", op = "hostflags", htags = true, wspd = 200, sth = 5, jgrv = "x"}))
assert(Bridge.GetHostJumpGravity() == 200, "FEAT-03: junk jgrv must be ignored")
-- VEH-14: "Guests can drive" rides on hostflags; off by default, off again when the host turns it off.
state.nSelfSlot, state.tPlayers = 3, {[0] = {nSlot = 0, sRole = "host"}, [2] = {nSlot = 2, sRole = "viewer"}, [3] = {nSlot = 3, sRole = "viewer"}}
assert(Bridge.IsStrictGuest() and Bridge.MustRide() and not Bridge.IsMessageAllowedFromSender({nType = 0x13, nSender = 2, tData = {k = "vpose"}}),
  "VEH-14: a guest may drive by default")
pump(fromPkt(0, 0x12, {k = "session", op = "hostflags", htags = true, wspd = 200, sth = 5, gdrv = true}))
assert(Bridge.IsStrictGuest() and not Bridge.MustRide(), "VEH-14: the host's switch did not reach the guest")
assert(Bridge.IsMessageAllowedFromSender({nType = 0x13, nSender = 2, tData = {k = "vpose"}}) and
  not Bridge.IsMessageAllowedFromSender({nType = 0x13, nSender = 2, tData = {k = "bintent"}}) and
  not Bridge.IsMessageAllowedFromSender({nType = 0x20, nSender = 2, tData = {}}), "VEH-14: a driving guest may send its car pose only")
pump(fromPkt(0, 0x12, {k = "session", op = "hostflags", htags = true, wspd = 200, sth = 5}))
assert(Bridge.MustRide(), "VEH-14: the guest may still drive after the host turned it off")
state.nSelfSlot, state.tPlayers = nil, nil
-- 3) survives world reload (SetHandler nil -> fn)
Bridge.SetHandler(nil)
Bridge.SetHandler(function() end)
assert(Bridge.GetHostWalkSpeed() == 200 and Bridge.GetHostHideTags() == true and Bridge.GetHostStepHeightCm() == 20,
  "host room flags must survive DarwinEnvironment reload")
-- 4) HandshakeHello sets initial room flags directly from host
state.nHostWalkSpeed, state.bHostHideTags, state.nHostStepHeight = nil, nil, nil
pump(fromPkt(0, 1, {mode = "Sandbox", ver = "0.6.3", wspd = 180, htags = true, sth = 72}))
assert(Bridge.GetHostWalkSpeed() == 180 and Bridge.GetHostHideTags() == true and Bridge.GetHostStepHeightCm() == 72,
  "HandshakeHello must apply initial host room flags")
-- 5) clears cleanly on left event
pump({sKind = "event", tData = {event = "left"}})
assert(Bridge.GetHostWalkSpeed() == nil and Bridge.GetHostHideTags() == false and Bridge.GetHostStepHeightCm() == nil,
  "host room flags must clear on disconnect/left")
assert(Bridge.GetHostJumpGravity() == nil, "jump gravity must clear on left")

-- AVA-03 / AVA-08: real host (non-loopback) reads local host_hide_tags pref cleanly without throwing on Session().
state.sRole = "host"
state.bLoopback = false
Bridge.GetPrefs().host_hide_tags = false
assert(Bridge.GetHostHideTags() == false, "AVA-08: non-loopback host GetHostHideTags(false) must return false")
Bridge.GetPrefs().host_hide_tags = true
assert(Bridge.GetHostHideTags() == true, "AVA-08: non-loopback host GetHostHideTags(true) must return true")
Bridge.GetPrefs().host_hide_tags = false
-- Multi-player GetPlayerName: never fall back to another slot's sPartner name when a different slot has an empty name.
state.tPlayers = {[0] = {nSlot = 0, sRole = "host", sId = "h", sName = "Host"},
  [1] = {nSlot = 1, sRole = "builder", sId = "a", sName = "Alice"},
  [2] = {nSlot = 2, sRole = "viewer", sId = "b", sName = ""}}
Bridge.GetSession().sPartner = "Alice"
assert(Bridge.GetPlayerName(1) == "Alice", "slot 1 name must resolve")
assert(Bridge.GetPlayerName(2) == nil, "slot 2 with empty name must not borrow slot 1's sPartner name")
state.tPlayers = {}
Bridge.GetSession().sPartner = nil
state.sRole = "none"

-- NET-06: Opening an in-zoo hub (Trade Center / Animal Market / Research / Conservation Map) activates
-- StartScreenEnvironment while DarwinEnvironment stays alive (Deactivate without Shutdown). Must NOT send
-- host_left_world and must NOT clear bGuestWorld; genuine return to Main Menu MUST send host_left_world.
local origSendPacket = Bridge.SendPacket
local sentOps = {}
Bridge.SendPacket = function(nType, sPayload, tData)
  if type(tData) == "table" and tData.k == "session" then
    table.insert(sentOps, tData.op)
  end
  return origSendPacket(nType, sPayload, tData)
end
local tStartEnv, tParkEnv = {}, {}
state.tLiveEnvironments = {}
state.sRole = "host"
state.bPeerConnected = true
state.bLoopback = false
state.bGuestWorld = true
-- 1) Initial boot -> park loaded -> open Trade Center (Darwin Deactivate -> StartScreen Activate)
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Init")
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Activate")
sentOps = {}
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Deactivate")
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Init")
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Activate")
state.bGuestWorld = true
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Deactivate")
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Activate")
assert(#sentOps == 0, "NET-06: opening in-zoo hub (Trade Center) must NOT send host_left_world")
assert(Bridge.IsInZooHub() == true, "NET-06: opening in-zoo hub sets IsInZooHub()=true")
assert(state.bGuestWorld == true, "NET-06: opening in-zoo hub must NOT clear bGuestWorld")
-- 2) Closing Trade Center returns to same park (StartScreen Deactivate -> Darwin Activate)
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Deactivate")
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Activate")
assert(Bridge.IsInZooHub() == false and Bridge.WasLastResumeFromHub() == true,
  "NET-06: closing hub marks WasLastResumeFromHub()=true so host skips baseline resend")
-- 3) Returning to Main Menu from inside the Hub DOES send host_left_world and clears bGuestWorld
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Deactivate")
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Activate")
assert(#sentOps == 0 and Bridge.IsInZooHub() == true, "NET-06: re-opening hub does not kick")
Bridge.NoteReturningToMainMenu()
assert(#sentOps == 1 and sentOps[1] == "host_left_world" and Bridge.IsInZooHub() == false and state.bGuestWorld == false,
  "NET-06: returning to main menu from inside hub must send host_left_world and clear bGuestWorld")
-- 4) Returning to Main Menu directly from park (SetupHUDForReturnToStartScreen -> Deactivate -> Activate)
sentOps = {}
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Deactivate")
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Activate")
state.bGuestWorld = true
Bridge.NoteReturningToMainMenu()
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Deactivate")
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Activate")
assert(#sentOps == 1 and sentOps[1] == "host_left_world" and state.bGuestWorld == false,
  "NET-06: Pause -> Return to Main Menu must send host_left_world and clear bGuestWorld")
-- 5) Unloading park (Darwin Shutdown -> StartScreen Activate) also sends host_left_world
sentOps = {}
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Deactivate")
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Init")
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Activate")
state.bGuestWorld = true
Bridge.NoteEnvironment(tParkEnv, "Environments.DarwinEnvironment", "Shutdown")
Bridge.NoteEnvironment(tStartEnv, "Environments.StartScreenEnvironment", "Activate")
assert(#sentOps == 1 and sentOps[1] == "host_left_world" and state.bGuestWorld == false,
  "NET-06: DarwinEnvironment Shutdown -> StartScreen Activate must send host_left_world")
Bridge.SendPacket = origSendPacket

-- Mod history: packets by kind only (no text a player wrote), routine broadcasts left out.
local origTrace, tTrace = Bridge.Trace, {}
Bridge.Trace = function(t) table.insert(tTrace, t) end
for _, t in ipairs({{0x20, {k = "part", op = "add", q = 7, name = "My Secret Zoo"}}, {0x21, {k = "sign", op = "My Secret Zoo"}},
    {0x12, {k = "session", op = "hostflags"}}, {0x12, {k = "vehicle", op = "seat"}}, {0x10, {x = 1}}}) do
  pcall(Bridge.Dispatch, {sKind = "packet", nType = t[1], nSender = 2, tData = t[2]})
end
Bridge.Trace = origTrace
assert(table.concat(tTrace, "|") == "~rx 0x20 from=2 k=part op=add q=7|~rx 0x21 from=2 k=sign op=- q=-|" ..
  "~rx 0x12 from=2 k=vehicle op=seat q=-", "history packet lines: " .. table.concat(tTrace, "|"))

return "ok: " .. N .. " lines (" .. #text .. " bytes) through a 65536 byte ring"
"""


def main() -> int:
    lua = lupa.LuaRuntime()
    lua.globals().SOURCE = SOURCE
    try:
        print(lua.execute(HARNESS))
    except lupa.LuaError as error:
        print("FAIL:", error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
