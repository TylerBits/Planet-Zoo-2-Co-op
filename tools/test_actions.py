"""Offline smoke test for AAA locomotion polish (pz2coop.avatar.lua) and player NPC activities (pz2coop.actions.lua).

Verifies:
  1) Asymmetric crossfade blends (Start 0.14s, Gait 0.24s, Stop 0.34s, Swim 0.35s).
  2) Idle variants, fidgets and weather pose (Rain -> StandWet) only after 30 s without walking (camera turns allowed),
     180-deg pivot one-shot, and procedural banking/pitch lean.
  3) Radial Emote Wheel state, whitelisted emotes (Cheer, Groove loop), move-cancel, and prop attachment + balloon pop.
  4) World object sitting (2-seat co-op bench auto-picks slot 1 when friend sits in slot 0!), picnic prop-aware clip,
     and auto-umbrella in rain.
  5) Multiplayer 0x12 action sync (trust boundary rejects unwhitelisted emote/prop/interaction IDs).
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCES = {
    "PZ2Coop.Bridge": (ROOT / "src" / "ovl_mod" / "pz2coop.bridge.lua").read_text(encoding="utf-8"),
    "PZ2Coop.Avatar": (ROOT / "src" / "ovl_mod" / "pz2coop.avatar.lua").read_text(encoding="utf-8"),
    "PZ2Coop.Presence": (ROOT / "src" / "ovl_mod" / "pz2coop.presence.lua").read_text(encoding="utf-8"),
    "PZ2Coop.Seats": (ROOT / "src" / "ovl_mod" / "pz2coop.seats.lua").read_text(encoding="utf-8"),
    "PZ2Coop.Actions": (ROOT / "src" / "ovl_mod" / "pz2coop.actions.lua").read_text(encoding="utf-8"),
}

HARNESS = r"""
log, calls, packets = {}, {}, {}
local function call(name, ...) table.insert(calls, {name = name, args = {...}}) end
local function vec(x, y, z)
  return {GetX = function() return x end, GetY = function() return y end, GetZ = function() return z end,
          X = function() return x end, Y = function() return y end, Z = function() return z end}
end
local nextId = 500
local uiMode = "WalkingCamera"
local currentWeather = 1
local bPressedB = false
local bMoveKeyDown = false
local nearbySpatialHits = {}
local partResourceNames = {}
local entityPosMap = {}
local childEntityMap = {} -- [rootId] = { [childName] = childId }
local mockSelectEntities = {} -- [entityId] = "Guest" | "ModularScenery"
local mockStaffIds = {}
local mockTime = 1.0
local playerPos = {10, 0, 10}
local playerYaw = 0
local tWorldAPIs = {
  ModeHelperComponent = {GetCurrentModeName = function() return uiMode end},
  InputManager = {
    GetKeyPressed = function(_, s) return bPressedB and s == "ToggleAlignToSuggestions" end,
    GetKeyDown = function(_, s) return bMoveKeyDown and s == "GameCamera_Forward" end,
    GetGamepadButtonDown = function() return false end,
    GetMouseInput = function() return {RawZAxis = 0} end,
  },
  weather = {
    WeatherType_TemperateSun = 1,
    WeatherType_Rain = 2,
    WeatherType_Snow = 3,
    WeatherType_HotSun = 4,
    GetCurrentWeatherTypeForUI = function() return currentWeather end,
  },
  bakedanimation = {RequestAllBonesForCalculate = function(_, id) call("RequestAllBones", id) end},
  gameterrain = {FindLakesWithSphereCheck = function() return {} end, GetLakeSurfaceLevel = function() return nil end},
  model = {SetHidden = function() end, SetHighlighted = function(_, id, ch, b) call("Highlight", id, b) end},
  spatial = {Flag_Scenery = 1, Flag_Exhibit = 2, Flag_HabitatBoundary = 4, SphereQuery = function() return nearbySpatialHits end},
  placement = {GetPartResourceName = function(_, id) return partResourceNames[id] end},
  transform = {HasTransform = function() return true end, SetTransform = function() end, SetPosition = function() end,
    CalculateWorldTransform = function(_, id)
      local p = entityPosMap[id] or {10, 0, 11, 0}
      local yaw = p[4] or 0
      local fx, fz = math.sin(yaw), math.cos(yaw)
      local rx, rz = math.cos(yaw), -math.sin(yaw)
      return {
        GetPos = function() return vec(p[1], p[2], p[3]) end,
        GetF = function() return vec(fx, 0, fz) end,
        GetOr = function() return {ToYawPitchRoll = function() return vec(yaw, 0, 0) end} end,
        ToWorldPos = function(_, v)
          local lx, ly, lz = v:GetX(), v:GetY(), v:GetZ()
          return vec(p[1] + rx * lx + fx * lz, p[2] + ly, p[3] + rz * lx + fz * lz)
        end,
      }
    end},
  staff = {GetAllStaffEntities = function() return mockStaffIds end},
  SelectAndEditComponent = {GetTypeOfEntity = function(self, id)
    local Comp = require("Components.UI.SelectAndEditComponent")
    Comp.FindParentWithComponent({tEntities = mockSelectEntities})
    return mockSelectEntities[id]
  end},
  CameraModeManager = {
    GetCurrentModeName = function() return "Walking" end,
    GetPosYPRZoom = function() return vec(playerPos[1], playerPos[2] + 1.55, playerPos[3]), vec(playerYaw, 0, 0), 1 end,
    GetVoxelTerrainID = function() return 1 end,
    RequestMode = function(_, m, t) call("RequestMode", m, t) end,
  },
  billboardwidgets = {WidgetType_WidgetLabel = 7},
}
api = {
  world = {GetWorldAPIs = function() return tWorldAPIs end, GetActive = function() return 1 end,
    GetScript = function() return {tEnvironment = {RequireInterface = function() return {
      SetBillboardWidgetUIInfo = function() end, SetBillboardWidgetData = function() end, ClearBillboardWidgetData = function() end,
    } end}, GetHUD = function() return {ShowHelperTooltip = function() end, HideHelperTooltip = function() end} end} end},
  entity = {
    CreateRequestCompletionToken = function() return {} end,
    HaveRequestsCompleted = function() return true end,
    InstantiatePrefab = function(p, name, tok, tr, parent, b, props)
      nextId = nextId + 1
      call("Spawn", p, name, parent, props)
      return nextId
    end,
    DestroyEntity = function(id) call("Destroy", id) end,
    FindEntityByName = function(name, parent)
      local t = parent and childEntityMap[parent]
      return t and t[name] or nil
    end,
  },
  animationcontrol = {
    SetBaseAnimation = function(id, clip, rate, wait, blend, skip)
      call("SetBaseAnimation", id, clip, rate, blend)
    end,
    SetPlaybackRate = function(id, rate) call("SetPlaybackRate", id, rate) end,
    QueueOneShotAnimation = function(id, clip) call("QueueOneShot", id, clip) end,
    ClearOneShotQueueAndForceStopOneShot = function(id) call("CancelOneShot", id) end,
    IsOneShotPlayingNow = function() return bOneShotPlaying end,
  },
  json = {Stringify = function() return true, "{}" end, Parse = function() return true, {} end},
  time = {GetTotalTimeUnscaled = function() return mockTime end},
}
local Bridge = {
  Log = function(s) table.insert(log, s) end,
  GetRole = function() return "host" end,
  IsPeerConnected = function() return true end,
  IsLoopback = function() return false end,
  GetSession = function() return {sPartner = "Friend", sPartnerId = "99"} end,
  SendPacket = function(n, f, d) table.insert(packets, {n = n, f = f, d = d}) end,
}
local promptData = {Empty = {WalkingCamera = {tMouse = {}, tGamepad = {}}}}
local stubs = {
  Vector3 = {new = function(_, x, y, z) return vec(x, y, z) end},
  TransformQ = {Identity = {WithPos = function(_, v) return {pos = v} end}, FromOrPos = function(q, v) return {q = q, v = v} end},
  Quaternion = {Identity = {}, FromYawPitchRoll = function(v) return v end},
  ["PZ2Coop.Bridge"] = Bridge,
  ["Editors.Shared.BaseUIMode"] = {GetModeHelperEntity = function() return 1 end, SetNewMode = function() end},
  ["Editors.Shared.EditorConfig"] = {HighlightChannel_Custom = 1, Highlight_Hover = 2, SetChannelHighlightSettings = function() end},
  ["Database.GameDatabase"] = {GetButtonPromptData = function(k) return promptData[k] end},
  ["Components.UI.SelectAndEditComponent"] = {FindParentWithComponent = function() end},
}
local loaded = {}
require = function(name)
  if stubs[name] then return stubs[name] end
  if loaded[name] then return loaded[name] end
  if SOURCES[name] then
    local mod
    local prev = module
    module = function() mod = {} return mod end
    load(SOURCES[name], name)()
    module = prev
    loaded[name] = mod
    return mod
  end
  error("module not stubbed: " .. name)
end
local Avatar = require("PZ2Coop.Avatar")
local Presence = require("PZ2Coop.Presence")
local Actions = require("PZ2Coop.Actions")
"""

CHECKS = r"""
local function count(name) local n = 0 for _, c in ipairs(calls) do if c.name == name then n = n + 1 end end return n end
local function lastCall(name) local r = nil for _, c in ipairs(calls) do if c.name == name then r = c end end return r end

-- 1) Asymmetric crossfade blends
assert(math.abs(Avatar.PickBlendTime("idle", "walk") - 0.14) < 0.001, "start blend should be 0.14s")
assert(math.abs(Avatar.PickBlendTime("walk", "run") - 0.24) < 0.001, "gait blend should be 0.24s")
assert(math.abs(Avatar.PickBlendTime("run", "idle") - 0.20) < 0.001, "stop blend should be 0.20s")
assert(math.abs(Avatar.PickBlendTime("walk", "swim") - 0.35) < 0.001, "swim blend should be 0.35s")

-- 2) 30 s idle delay, weather pose, 180-deg pivot, procedural lean
local anim = Avatar.CreateAnimState("TMA", true)
-- Sprint for 11 seconds -> stop -> plain idle at once
for _ = 1, 110 do Avatar.UpdateAnimation(anim, 77, 5.5, 0.1, false, "clear") end
assert(anim.sState == "run")
for _ = 1, 15 do Avatar.UpdateAnimation(anim, 77, 0.0, 0.1, false, "clear") end
assert(anim.sState == "idle" and anim.sClip == "TM$StandBaseIdle01", "expected plain idle after sprint, got " .. anim.sClip)

-- Rain pose waits for 30 s without walking; camera turning (turn-step) neither restarts the wait nor stops the pose
for _ = 1, 100 do Avatar.UpdateAnimation(anim, 77, 0.0, 0.1, false, "rain", false, false, 2.5) end
for _ = 1, 170 do Avatar.UpdateAnimation(anim, 77, 0.0, 0.1, false, "rain") end
assert(anim.sClip == "TM$StandBaseIdle01", "rain pose must not play before 30 s, got " .. anim.sClip)
for _ = 1, 20 do Avatar.UpdateAnimation(anim, 77, 0.0, 0.1, false, "rain") end
assert(anim.sClip == "TM$StandWet", "expected rain pose TM$StandWet after 30 s, got " .. anim.sClip)
for _ = 1, 10 do Avatar.UpdateAnimation(anim, 77, 0.0, 0.1, false, "rain", false, false, 2.5) end
assert(anim.sClip == "TM$StandWet", "camera turn must not stop the rain pose, got " .. anim.sClip)
for _ = 1, 10 do Avatar.UpdateAnimation(anim, 77, 2.0, 0.1, false, "rain") end
assert(anim.sClip == "TM$WalkBase", "walking in rain must use normal walk, got " .. anim.sClip)
for _ = 1, 20 do Avatar.UpdateAnimation(anim, 77, 0.0, 0.1, false, "rain") end
assert(anim.sClip == "TM$StandBaseIdle01", "stopping again must restart the 30 s wait, got " .. anim.sClip)

-- Clear weather: first fidget and idle variant only at 30 s, walking stops them
calls = {}
for _ = 1, 270 do Avatar.UpdateAnimation(anim, 77, 0.0, 0.1, false, "clear") end
assert(count("QueueOneShot") == 0 and anim.sClip == "TM$StandBaseIdle01", "no fidget or idle variant before 30 s")
for _ = 1, 20 do Avatar.UpdateAnimation(anim, 77, 0.0, 0.1, false, "clear") end
assert(count("QueueOneShot") == 1 and anim.sClip == "TM$StandBaseIdle02", "fidget and idle variant must start at 30 s")
Avatar.UpdateAnimation(anim, 77, 2.0, 0.1, false, "clear")
assert(count("CancelOneShot") == 1 and anim.sClip == "TM$WalkBase", "walking must stop the fidget at once")

-- 180-deg pivot one-shot
calls = {}
assert(Avatar.TriggerPivot180(anim, 77, true) == true)
assert(lastCall("QueueOneShot").args[2] == "TM$WalkReactTurn180_L", "expected left 180 turn clip")
-- Cooldown prevents immediate double trigger
assert(Avatar.TriggerPivot180(anim, 77, false) == false)

-- Procedural corner banking, hill slope lean & swim forward pitch
local pitch, roll = Avatar.StepBodyLean(anim, 2.0, 5.0, 0.05, false, 0.25)
assert(roll < 0, "turning left/positive yaw rate should bank right/negative roll")
assert(pitch > 0, "uphill slope should pitch character forward")
local spitch, _ = Avatar.StepBodyLean(anim, 0, 2.0, 0.1, true, 0)
assert(spitch > 0, "swimming forward should pitch torso forward")

-- 3) Actions: wire fake own + friend bodies into Presence state
local pState = rawget(_G, "__PZ2CoopPresenceState")
local ownAnim = Avatar.CreateAnimState("TM", true)
local friendAnim = Avatar.CreateAnimState("AF", true)
pState.tOwnBody = {nAvatar = 101, tAnim = ownAnim}
pState.tPlayers[0] = {nSlot = 0, tFriendBody = {nAvatar = 202, tAnim = friendAnim}}
Actions.Install()

-- Emote wheel via B key (ToggleAlignToSuggestions) + PlayEmote (Cheer) + packet sent
bPressedB = true
Actions.Update(0.05, true)
bPressedB = false
assert(Actions.GetWheelState().open == true and Actions.IsWheelOpen() == true and Actions.IsWheelBlockingInput() == true,
  "B (ToggleAlignToSuggestions) must open emote wheel and block walking input")
Actions.SetWheelPage(2)
local ws = Actions.GetWheelState()
assert(ws.open == true and ws.page == 2, "wheel state mismatch")
Actions.SetWheelOpen(false)
assert(Actions.IsWheelOpen() == false and Actions.IsWheelBlockingInput() == true,
  "closing wheel must hold short input-blocking grace period so clicks do not exit Explore on Foot")
Actions.Update(0.25, true)
assert(Actions.IsWheelBlockingInput() == false, "grace period must expire cleanly after 0.20 s")
calls, packets = {}, {}
assert(Actions.PlayEmote("cheer") == true)
assert(lastCall("QueueOneShot").args[2] == "TM$StandReactCheer")
assert(#packets == 1 and packets[1].n == 0x12 and packets[1].d.k == "action" and packets[1].d.op == "emote" and packets[1].d.id == "cheer")

-- Moving cancels an emote for as long as its clip plays (not just 2.5 s), own and friend body; turning does not.
bOneShotPlaying = true
Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "emote", id = "cheer"}})
for _, t in ipairs({{ownAnim, 101}, {friendAnim, 202}}) do
  calls = {}
  for _ = 1, 40 do Avatar.UpdateAnimation(t[1], t[2], 0.0, 0.1, false, "clear") end
  for _ = 1, 10 do Avatar.UpdateAnimation(t[1], t[2], 0.0, 0.1, false, "clear", false, false, 2.5) end
  assert(count("CancelOneShot") == 0, "standing/turning must not cancel the emote")
  Avatar.UpdateAnimation(t[1], t[2], 2.0, 0.1, false, "clear")
  assert(count("CancelOneShot") == 1, "moving 4 s into an emote must cancel it")
  for _ = 1, 15 do Avatar.UpdateAnimation(t[1], t[2], 0.0, 0.1, false, "clear") end
end
bOneShotPlaying = nil

-- Loop emote also cancels on movement without WASD (gamepad stick).
assert(Actions.PlayEmote("dance") == true and ownAnim.sOverrideSuffix ~= nil)
packets = {}
ownAnim.nRealSpeed = 2.0
Actions.Update(0.05, true)
assert(ownAnim.sOverrideSuffix == nil, "stick movement must cancel the loop emote")
assert(#packets >= 1 and packets[#packets].d.op == "clear", "friend must be told the loop emote ended")
ownAnim.nRealSpeed = 0

-- Default build has props disabled: verify PlayEmote/ClassifyResourceName/TriggerInteraction all block props & items
assert(Actions.IsPropsEnabled() == false, "props must default to disabled in the build")
assert(Actions.PlayEmote("prop_balloon") == false and ownAnim.tProp == nil, "props must be disabled by default")
assert(Actions.ClassifyResourceName("fac_guest_gulpeesoda_machine") == nil, "vending pickup must be disabled by default")
assert(Actions.ClassifyResourceName("fac_guest_perkypanda") == nil, "shop pickup must be disabled by default")
assert(Actions.ClassifyResourceName("EA_Bin_01") == nil, "trash bin toss must be disabled by default")
assert(Actions.ClassifyResourceName("FO_Tree_UmbrellaThorn_01") == nil, "umbrella trees must never grant umbrellas")
-- AVA-10: the Restaurant Station is not a seat; restaurant tables still are
assert(Actions.ClassifyResourceName("FAC_Guest_Restaurant_Kitchen") == nil, "Restaurant Station must not offer a seat")
for _, sTable in ipairs({"NO_RestaurantTable_01", "PL_RestaurantTable_01", "PL_RestaurantTable_02"}) do
  assert(Actions.ClassifyResourceName(sTable) == "restaurant", sTable .. " must stay a restaurant seat")
end
assert(Actions.TriggerInteraction({kind = "vending", grantProp = "prop_soda", x = 10, y = 0, z = 11}) == false)
assert(Actions.TriggerInteraction({kind = "bin", x = 11, y = 0, z = 10}) == false)
Actions.SetWheelPage(3)
assert(Actions.GetWheelState().page ~= 3, "wheel page 3 (Props) must be disabled by default")

-- Prop attachment (atomic identity wrapper, NO AttachPoint double-transform) + balloon pop gag (tested with flag on)
Actions.SetPropsEnabled(true)
calls, packets = {}, {}
assert(Actions.PlayEmote("prop_balloon") == true)
assert(ownAnim.tProp ~= nil and ownAnim.tProp.sPrefab == "mch_novelty_balloon_giraffe" and ownAnim.tProp.nWrapperId ~= nil)
local lastSpawn = lastCall("Spawn")
assert(type(lastSpawn.args[1]) == "table" and lastSpawn.args[1].Children.Prop.Prefab == "mch_novelty_balloon_giraffe",
  "prop must spawn via identity wrapper matching vanilla ../.. BoneTransform hierarchy")
assert(packets[1].d.op == "prop" and packets[1].d.id == "prop_balloon")
calls = {}
assert(Actions.PlayEmote("prop_clear") == true)
assert(ownAnim.tProp == nil, "prop not cleared")
local bPopped = false
for _, c in ipairs(calls) do if c.name == "Spawn" and c.args[1] == "mch_balloonpopfx_red" then bPopped = true end end
assert(bPopped, "balloon pop VFX not spawned")
Actions.SetPropsEnabled(false)

-- AVA-07: a friend glides from where they stand into the seat over the sit clip, as on their own screen. They used to be
-- put on the seat at once, with the clip (which starts standing) played there: seen as rubberbanding.
do
  local savedPose = Presence.GetFriendPose
  Presence.GetFriendPose = function() return {x = 9.55, y = 0, z = 10.8, yaw = math.pi} end
  Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "sit", id = "bench", x = 955, y = 0, z = 1000, yaw = 0}})
  local tSeat = rawget(_G, "__PZ2CoopActionsState").tFriends[0].tSeat
  assert(math.abs(tSeat.z - 10.8) < 1e-6 and tSeat.seatZ == 10, "AVA-07: friend jumped to the seat at once, z=" .. tSeat.z)
  local nLast = tSeat.z
  for _ = 1, 24 do
    Actions.Update(0.1, true)
    assert(tSeat.z <= nLast + 1e-9 and nLast - tSeat.z < 0.25, "AVA-07: friend's sit is not one smooth glide")
    nLast = tSeat.z
  end
  assert(tSeat.phase == "seated" and math.abs(tSeat.z - 10) < 1e-6 and math.abs(tSeat.yaw) < 1e-6, "AVA-07: friend not on the seat")
  -- A late joiner is told of a seat already taken: no glide.
  Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "sit", id = "bench", x = 955, y = 0, z = 1000, yaw = 0, immediate = true}})
  assert(rawget(_G, "__PZ2CoopActionsState").tFriends[0].tSeat.z == 10, "AVA-07: an immediate sit must start on the seat")
  Presence.GetFriendPose = savedPose
end

-- 4) 2-seat bench + full 4-phase NPC sitting (walk-up -> $SitBenchIn -> $SitBenchIdle -> $SitBenchOut -> stand):
--    Friend takes slot 0 -> plays $SitBenchIn first, then settles into $SitBenchIdle.
Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "sit", id = "bench", x = 955, y = 0, z = 1000, yaw = 0}})
-- AVA-07: the sit clip plays once (one-shot) over the seated idle base, so it can never loop back to standing.
local fSitQ = lastCall("QueueOneShot")
assert(fSitQ ~= nil and fSitQ.args[2]:sub(-11) == "$SitBenchIn" and friendAnim.sOverrideSuffix == "$SitBenchIdle",
  "friend must play $SitBenchIn once over $SitBenchIdle, got " .. tostring(fSitQ and fSitQ.args[2]) .. " / " .. tostring(friendAnim.sOverrideSuffix))
for _ = 1, 24 do Actions.Update(0.1, true) end
assert(friendAnim.sOverrideSuffix == "$SitBenchIdle", "friend seated idle mismatch: " .. tostring(friendAnim.sOverrideSuffix))

-- Local player standing 1.2 m in front of bench (10.45, 0, 11.2): StartSeat picks slot 2 beside friend,
-- walks up smoothly (NEVER teleports!), plays $SitBenchIn, transitions into $SitBenchIdle01, then on WASD
-- plays the full $SitBenchOut get-up animation before releasing!
playerPos = {10.45, 0, 11.2}
playerYaw = math.pi
assert(Actions.StartSeat("bench", 10.0, 0.0, 10.0, 0) == true)
local aState = rawget(_G, "__PZ2CoopActionsState")
assert(aState.tActiveSeat.slot == 2, "local player should take bench slot 2 beside friend, got " .. tostring(aState.tActiveSeat.slot))
assert(aState.tActiveSeat.phase == "approaching", "sitting must start by walking up, not teleporting: " .. tostring(aState.tActiveSeat.phase))
assert(math.abs(aState.tActiveSeat.z - 11.2) < 0.01, "start of approach must NOT teleport player to seat")
-- Step approach frames: avatar walks smoothly toward entry spot (z=10.64) with non-zero walk speed
local bSawWalkSpeed = false
for _ = 1, 25 do
  Actions.Update(0.05, true)
  if aState.tActiveSeat and aState.tActiveSeat.phase == "approaching" and (aState.tActiveSeat.nWalkSpeed or 0) > 0.5 then
    bSawWalkSpeed = true
  end
  if aState.tActiveSeat and aState.tActiveSeat.phase == "entering" then break end
end
assert(bSawWalkSpeed, "approaching chair must drive walk locomotion speed")
assert(aState.tActiveSeat and aState.tActiveSeat.phase == "entering",
  "after walking up & aligning, must enter sit-down animation, got " .. tostring(aState.tActiveSeat and aState.tActiveSeat.phase))
assert(lastCall("QueueOneShot").args[2]:sub(-11) == "$SitBenchIn" and ownAnim.sOverrideSuffix == "$SitBenchIdle01",
  "entering phase must play $SitBenchIn once over $SitBenchIdle01, got " .. tostring(lastCall("QueueOneShot").args[2]) .. " / " .. tostring(ownAnim.sOverrideSuffix))
-- Advance through full TM $SitBenchIn (1.60 s) -> transitions smoothly into teen seated idle $SitBenchIdle01
for _ = 1, 20 do Actions.Update(0.1, true) end
assert(aState.tActiveSeat and aState.tActiveSeat.phase == "seated",
  "must reach seated phase after $SitBenchIn, got " .. tostring(aState.tActiveSeat and aState.tActiveSeat.phase))
assert(ownAnim.sOverrideSuffix == "$SitBenchIdle01", "teen bench idle should use $SitBenchIdle01, got " .. tostring(ownAnim.sOverrideSuffix))
-- TM bench sits +0.22 m forward of anchor (z=10.22) matching live vanilla NPCs so legs clear the chair front edge!
assert(math.abs(aState.tActiveSeat.x - 10.45) < 0.02 and math.abs(aState.tActiveSeat.z - 10.22) < 0.02,
  "seated avatar must settle onto slot 2 seat coordinates with NPC forward leg clearance, got z=" .. tostring(aState.tActiveSeat.z))
-- Hold W (WASD) to stand up -> must play FULL $SitBenchOut get-up animation instead of cancelling/teleporting!
Actions.Update(0.2, true) -- past 0.15 s seated debounce
bMoveKeyDown = true
Actions.Update(0.05, true)
assert(aState.tActiveSeat ~= nil and aState.tActiveSeat.phase == "exiting",
  "pressing WASD while seated must enter exiting phase, got " .. tostring(aState.tActiveSeat and aState.tActiveSeat.phase))
assert(lastCall("QueueOneShot").args[2]:sub(-12) == "$SitBenchOut" and ownAnim.sOverrideSuffix == "$StandBaseIdle01",
  "exiting must play $SitBenchOut once over $StandBaseIdle01, got " .. tostring(lastCall("QueueOneShot").args[2]) .. " / " .. tostring(ownAnim.sOverrideSuffix))
-- Mid-way through get-up while STILL holding W: $SitBenchOut must keep playing (not cancelled!)
Actions.Update(0.4, true)
assert(aState.tActiveSeat ~= nil and aState.tActiveSeat.phase == "exiting" and ownAnim.bOneShotActive == true,
  "holding W mid get-up must NOT cancel $SitBenchOut")
-- Finish full TM $SitBenchOut (1.27 s) -> cleanly released onto standing spot in front of bench!
-- The stub never steps the own avatar clock, so the one-shot ends by the 0.3 s safety cap here.
for _ = 1, 16 do Actions.Update(0.1, true) end
bMoveKeyDown = false
assert(aState.tActiveSeat == nil and pState.tSeatOverride == nil, "after $SitBenchOut finishes, seat override must clear")
assert(ownAnim.sOverrideSuffix == nil, "base override must clear back to locomotion after standing up")
-- Friend receives clear -> plays $SitBenchOut, then clears cleanly
Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "clear"}})
assert(lastCall("QueueOneShot").args[2]:sub(-12) == "$SitBenchOut" and friendAnim.sOverrideSuffix == "$StandBaseIdle01",
  "friend stand-up must play $SitBenchOut once, got " .. tostring(lastCall("QueueOneShot").args[2]) .. " / " .. tostring(friendAnim.sOverrideSuffix))
for _ = 1, 18 do Actions.Update(0.1, true) end
assert(aState.tFriends[0].tSeat == nil and friendAnim.sOverrideSuffix == nil, "friend seat must clear after $SitBenchOut")
playerPos = {10, 0, 10}
playerYaw = 0

-- 5) Automatic umbrella in rain/snow is REMOVED; manual umbrella via prop wheel still works
Actions.Reset()
Actions.Install()
pState.sWeather = "rain"
Actions.Update(0.5, true)
assert(aState.sActiveProp == nil and ownAnim.tProp == nil, "rain must NOT auto-equip umbrella in player hand")
pState.sWeather = "snow"
Actions.Update(0.5, true)
assert(aState.sActiveProp == nil and ownAnim.tProp == nil, "snow must NOT auto-equip umbrella in player hand")
pState.sWeather = "clear"

-- 5b) Exhibit animations: walking up to an exhibit does NOT highlight/prompt or animate immediately,
--     but going idle beside an exhibit (>= 30 s) smoothly blends (0.45 s) into Watch Exhibit and exits on move!
Actions.Reset()
Actions.Install()
ownAnim.sState = "idle"
ownAnim.nSmoothSpeed = 0
ownAnim.sOverrideSuffix = nil
nearbySpatialHits = {777}
partResourceNames[777] = "Exhibit_Snake_01"
calls, packets = {}, {}
-- Walking up (W held) near exhibit: no hover prompt, no exhibit idle animation
bMoveKeyDown = true
for _ = 1, 10 do Actions.Update(0.2, true) end
assert(aState.tHovered == nil, "walking up to exhibit must NOT show hover prompt/highlight")
assert(aState.sExhibitIdleKind == nil and ownAnim.sOverrideSuffix == nil, "walking near exhibit must NOT play exhibit idle")
-- Stop and stand idle for 29 s: still not triggered yet
bMoveKeyDown = false
for _ = 1, 145 do Actions.Update(0.2, true) end
assert(aState.sExhibitIdleKind == nil and ownAnim.sOverrideSuffix == nil, "brief pause beside exhibit must wait for idle delay")
-- Cross 30 s stationary idle threshold -> smoothly blends into $StandWatchExhibit (0.45 s) & syncs to friend
for _ = 1, 7 do Actions.Update(0.2, true) end
assert(aState.sExhibitIdleKind == "exhibit" and ownAnim.sOverrideSuffix == "$StandWatchExhibit",
  "standing idle beside exhibit must smoothly play $StandWatchExhibit, got " .. tostring(ownAnim.sOverrideSuffix))
local exAnimCall = lastCall("SetBaseAnimation")
assert(exAnimCall and math.abs(exAnimCall.args[4] - 0.45) < 0.001, "exhibit idle must use smooth 0.45 s crossfade")
assert(#packets >= 1 and packets[#packets].d.op == "exhibit_idle" and packets[#packets].d.id == "exhibit",
  "exhibit_idle action packet not sent")
-- Friend receives exhibit_idle packet cleanly
Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "exhibit_idle", id = "aquarium"}})
assert(friendAnim.sOverrideSuffix == "$StandReactAquarium01", "friend exhibit_idle sync failed")
-- Moving cancels exhibit idle smoothly right away
bMoveKeyDown = true
Actions.Update(0.05, true)
bMoveKeyDown = false
assert(aState.sExhibitIdleKind == nil and ownAnim.sOverrideSuffix == nil, "moving must exit exhibit idle immediately")
nearbySpatialHits = {}
partResourceNames = {}

-- 5c) Chair/bench PathExtra detection via EntityIDToPlacementID + tooltip rendering + E to sit
tWorldAPIs.spatial.Flag_PathExtra = 8
tWorldAPIs.spatial.Flag_Facility = 16
tWorldAPIs.spatial.Flag_NonStaticScenery = 32
tWorldAPIs.scenery_puppets = {
  EntityIDToPlacementID = function(_, ent) return ent == 880 and 9901 or nil end,
}
tWorldAPIs.transform.GetParent = function(_, ent) return ent == 881 and 880 or nil end
tWorldAPIs.camera = {
  GetMainCameraID = function() return 1 end,
  GetTopDownScreenUVFromWorldPosition = function() return vec(0.5, 0.5, 0) end,
}
local lastTooltip = nil
local origGetScript = api.world.GetScript
api.world.GetScript = function()
  return {
    tEnvironment = {RequireInterface = function() return {
      SetBillboardWidgetUIInfo = function() end, SetBillboardWidgetData = function() end, ClearBillboardWidgetData = function() end,
    } end},
    GetHUD = function() return {
      ShowHelperTooltip = function(_, t) lastTooltip = t end,
      HideHelperTooltip = function() lastTooltip = nil end,
    } end,
  }
end
nearbySpatialHits = {881} -- child entity whose parent 880 maps to part 9901 ("Wooden_Chair_01")
partResourceNames = {[9901] = "Wooden_Chair_01"}
-- Close-range popup gating: chair 2.6 m away must NOT show Sit popup; chair behind player at 1.2 m must NOT show popup!
entityPosMap[881] = {10, 0, 12.6, 0}
entityPosMap[880] = entityPosMap[881]
Actions.Reset()
Actions.Install()
Actions.Update(0.2, true)
assert(aState.tHovered == nil and lastTooltip == nil, "chair 2.6 m away must NOT show Sit popup")
entityPosMap[881] = {10, 0, 8.8, 0} -- 1.2 m directly behind camera facing +Z
entityPosMap[880] = entityPosMap[881]
Actions.Update(0.2, true)
assert(aState.tHovered == nil and lastTooltip == nil, "chair behind player at 1.2 m must NOT show Sit popup")
-- Non-seat false positive ("EA_PicnicCanopy") right in front at 1.0 m must NOT show Sit popup
entityPosMap[881] = {10, 0, 11.0, 0}
entityPosMap[880] = entityPosMap[881]
partResourceNames = {[9901] = "EA_PicnicCanopy"}
Actions.Update(0.2, true)
assert(aState.tHovered == nil and lastTooltip == nil, "EA_PicnicCanopy must NOT trigger Sit popup")
-- Chair close in front at 1.0 m -> shows [E] Sit tooltip!
partResourceNames = {[9901] = "Wooden_Chair_01"}
Actions.Update(0.2, true)
assert(aState.tHovered ~= nil and aState.tHovered.kind == "chair" and aState.tHovered.label == "Sit",
  "chair via EntityIDToPlacementID parent lookup not detected: " .. tostring(aState.tHovered and aState.tHovered.kind))
assert(lastTooltip ~= nil and lastTooltip.value == "[STRING_LITERAL:Value=|Sit|]",
  "chair Sit tooltip not shown: " .. tostring(lastTooltip and lastTooltip.value))
-- Press E (GameCamera_EnterVehicle) -> begins smooth walk-up (approaching) and hides Sit tooltip while walking!
local origKeyPressed = tWorldAPIs.InputManager.GetKeyPressed
tWorldAPIs.InputManager.GetKeyPressed = function(_, s) return s == "GameCamera_EnterVehicle" end
Actions.Update(0.05, true)
tWorldAPIs.InputManager.GetKeyPressed = origKeyPressed
assert(aState.tActiveSeat ~= nil and aState.tActiveSeat.kind == "chair" and aState.tActiveSeat.phase == "approaching",
  "pressing E must start walking up to hovered chair, got " .. tostring(aState.tActiveSeat and aState.tActiveSeat.phase))
assert(lastTooltip == nil, "tooltip must hide while walking up to chair")
api.world.GetScript = origGetScript
nearbySpatialHits = {}
partResourceNames = {}
entityPosMap = {}

-- 6) Trust boundary: untrusted peer emote/prop IDs rejected cleanly, and removed holdhands is ignored
calls = {}
assert(Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "emote", id = "../evil_clip"}}) == true)
assert(Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "prop", id = "evil_prefab"}}) == true)
assert(Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "holdhands", on = true}}) == true)
assert(count("QueueOneShot") == 0 and count("Spawn") == 0, "untrusted action IDs must be dropped")
local _, _, tCatInt = Actions.GetCatalog()
assert(tCatInt.holdhands == nil, "holdhands interaction must be removed")
pState.tPlayers[0].tFriend = {x = 10.2, y = 0, z = 10.2, yaw = 0, m = 2}
Actions.Update(0.2, true)
assert(aState.tHovered == nil, "standing next to friend must NOT show Hold Hands prompt")
pState.tPlayers[0].tFriend = nil

-- 7) Universal doors, paired double doors, shutters, wide transport gates, GlassTunnelGate & AquariumEntrance exclusion
do
  local setTransforms = {}
  local mgVars = {}
  local gateRequests = {}
  local origSetTr = tWorldAPIs.transform.SetTransform
  tWorldAPIs.transform.SetTransform = function(_, id, tr) setTransforms[id] = tr end
  tWorldAPIs.motiongraph = {SetVariable = function(_, id, k, v) mgVars[id] = {k = k, v = v} end}
  tWorldAPIs.attractions = {
    RequestHabitatGateOpen = function(_, id) gateRequests[id] = true end,
    ReleaseHabitatGateOpenRequest = function(_, id) gateRequests[id] = false end,
  }
  local boundaryProps = {
    [9101] = {GetAllData = function() return {nEntityID = 9101, sPropType = "TrackAirlock"} end},
    [9102] = {GetAllData = function() return {nEntityID = 9102, sPropType = "AquariumEntrance"} end},
    [9103] = {GetAllData = function() return {nEntityID = 9103, sPropType = "GlassTunnelGate"} end},
  }
  tWorldAPIs.habitatboundary = {
    GetBoundaryObjectFromEntity = function(_, e)
      return boundaryProps[e] ~= nil, nil, nil, boundaryProps[e]
    end,
  }

  -- 7-) FEAT-02 default: placeable scenery doors have no prompt, no closed-door guard, and ignore remote door packets
  assert(Actions.IsSceneryDoorsEnabled() == false, "placeable scenery doors must be switched off by default")
  Actions.Reset()
  Actions.Install()
  playerPos = {10, 0, 10}
  playerYaw = 0
  nearbySpatialHits = {9001}
  partResourceNames = {[9001] = "PL_Door_01"}
  entityPosMap = {[9001] = {10, 0, 11.2, 0}}
  packets = {}
  Actions.Update(0.2, true)
  assert(aState.tHovered == nil, "switched-off PL_Door_01 must not prompt Open Door")
  assert(pState.fnHasClosedDoorAt(10, 0, 11.2) == false, "switched-off PL_Door_01 must leave its doorway walkable")
  Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "door", open = true, kind = "scenery_door", x = 1000, y = 0, z = 1120}})
  assert(pState.tOpenPortals["door_9001"] == nil and next(setTransforms) == nil,
    "switched-off scenery doors must ignore remote op=door")
  Actions.SetSceneryDoorsEnabled(true)

  -- 7a) Single scenery door (PL_Door_01): hovered with "Open Door", toggles open via SetTransform + portal + 0x12 sync
  Actions.Reset()
  Actions.Install()
  playerPos = {10, 0, 10}
  playerYaw = 0
  nearbySpatialHits = {9001}
  partResourceNames = {[9001] = "PL_Door_01"}
  entityPosMap = {[9001] = {10, 0, 11.2, 0}}
  packets = {}
  Actions.Update(0.2, true)
  assert(aState.tHovered ~= nil and aState.tHovered.kind == "door" and aState.tHovered.label == "Open Door",
    "PL_Door_01 must hover with Open Door, got " .. tostring(aState.tHovered and aState.tHovered.label))
  -- Closed door blocks cutout check!
  assert(pState.fnHasClosedDoorAt(10, 0, 11.2) == true, "closed PL_Door_01 must report closed door at cutout")
  assert(Actions.TriggerInteraction(aState.tHovered) == true)
  assert(pState.tOpenPortals["door_9001"] ~= nil, "opening PL_Door_01 must register pass-through portal")
  assert(pState.fnHasClosedDoorAt(10, 0, 11.2) == false, "opened PL_Door_01 must clear closed-door cutout guard")
  assert(#packets >= 1 and packets[#packets].d.op == "door" and packets[#packets].d.open == true and packets[#packets].d.kind == "scenery_door",
    "opening PL_Door_01 must broadcast 0x12 op=door packet")
  for _ = 1, 10 do Actions.Update(0.05, true) end
  assert(setTransforms[9001] ~= nil, "opening PL_Door_01 must animate transform")
  -- Close door again: restores transform and clears portal
  Actions.Update(0.2, true)
  assert(aState.tHovered ~= nil and aState.tHovered.label == "Close Door", "opened door must show Close Door")
  assert(Actions.TriggerInteraction(aState.tHovered) == true)
  for _ = 1, 12 do Actions.Update(0.05, true) end
  assert(pState.tOpenPortals["door_9001"] == nil, "closing PL_Door_01 must clear pass-through portal")

  -- 7b) Paired double scenery doors (EA_Door_01 + EA_Door_01 side-by-side 1.1 m apart): opens BOTH together!
  setTransforms = {}
  nearbySpatialHits = {9010, 9011}
  partResourceNames = {[9010] = "EA_Door_01", [9011] = "EA_Door_01"}
  entityPosMap = {[9010] = {9.45, 0, 11.2, 0}, [9011] = {10.55, 0, 11.2, 0}}
  Actions.Update(0.2, true)
  assert(aState.tHovered ~= nil and aState.tHovered.kind == "door")
  assert(Actions.TriggerInteraction(aState.tHovered) == true)
  for _ = 1, 10 do Actions.Update(0.05, true) end
  assert(setTransforms[9010] ~= nil and setTransforms[9011] ~= nil, "paired double door must swing BOTH leaves")
  local dblPortal = pState.tOpenPortals["door_9010"] or pState.tOpenPortals["door_9011"]
  assert(dblPortal ~= nil and dblPortal.nHalfW >= 1.2, "paired double door must register wide combined portal")
  Actions.Reset()
  Actions.Install()

  -- 7c) Rolling shutter (PL_Door_Shutter_01_Closed) slides upward; non-leaf frame (PL_Door_01_Frame_Single) never prompts
  setTransforms = {}
  nearbySpatialHits = {9020}
  partResourceNames = {[9020] = "PL_Door_01_Frame_Single"}
  entityPosMap = {[9020] = {10, 0, 11.0, 0}}
  Actions.Update(0.2, true)
  assert(aState.tHovered == nil, "door frame must NOT prompt Open Door")
  nearbySpatialHits = {9021}
  partResourceNames = {[9021] = "PL_Door_Shutter_01_Closed"}
  entityPosMap = {[9021] = {10, 0, 11.2, 0}}
  Actions.Update(0.2, true)
  assert(aState.tHovered ~= nil and aState.tHovered.sStyle == "shutter", "shutter must be detected as shutter")
  assert(Actions.TriggerInteraction(aState.tHovered) == true)
  for _ = 1, 10 do Actions.Update(0.05, true) end
  assert(setTransforms[9021] ~= nil, "shutter must slide upward via SetTransform")
  Actions.Reset()
  Actions.Install()

  -- 7d) Wide TrackAirlock (9101), GlassTunnelGate (9103), and excluded AquariumEntrance (9102)
  nearbySpatialHits = {9102}
  partResourceNames = {}
  entityPosMap = {[9102] = {10, 0, 11.2, 0}}
  Actions.Update(0.2, true)
  assert(aState.tHovered == nil, "AquariumEntrance staff door must NEVER prompt")
  -- Remote packet targeting AquariumEntrance must be rejected at trust boundary
  gateRequests = {}
  Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "door", open = true, kind = "gate", x = 1000, y = 0, z = 1120}})
  assert(gateRequests[9102] == nil, "remote op=door must NEVER open AquariumEntrance")

  -- Wide TrackAirlock (9101): opens with GateOpen=true and wide halfW=2.50
  nearbySpatialHits = {9101}
  entityPosMap = {[9101] = {10, 0, 12.4, 0}}
  Actions.Update(0.2, true)
  assert(aState.tHovered ~= nil and aState.tHovered.kind == "wide_gate" and aState.tHovered.label == "Open Gate",
    "TrackAirlock must hover as wide_gate, got " .. tostring(aState.tHovered and aState.tHovered.kind))
  assert(Actions.TriggerInteraction(aState.tHovered) == true)
  assert(gateRequests[9101] == true and mgVars[9101] ~= nil and mgVars[9101].k == "GateOpen" and mgVars[9101].v == true,
    "TrackAirlock must request gate open and set MotionGraph GateOpen=true")
  assert(pState.tOpenPortals["door_9101"] ~= nil and pState.tOpenPortals["door_9101"].nHalfW >= 2.4,
    "TrackAirlock must register wide pass-through portal")

  -- GlassTunnelGate (9103): allowed & sets bAllowAcrylic=true
  nearbySpatialHits = {9103}
  entityPosMap = {[9103] = {10, 0, 11.5, 0}}
  Actions.Update(0.2, true)
  assert(aState.tHovered ~= nil and aState.tHovered.kind == "gate" and aState.tHovered.bAllowAcrylic == true,
    "GlassTunnelGate must be interactive with bAllowAcrylic=true")
  assert(Actions.TriggerInteraction(aState.tHovered) == true)
  assert(pState.tOpenPortals["door_9103"] ~= nil and pState.tOpenPortals["door_9103"].bAllowAcrylic == true,
    "GlassTunnelGate portal must allow passing Acrylic wall")

  -- 7e) Remote friend op=door sync opens a local scenery door and registers portal
  Actions.Reset()
  Actions.Install()
  nearbySpatialHits = {9050}
  partResourceNames = {[9050] = "NO_Door_01"}
  entityPosMap = {[9050] = {15, 0, 15, 0}}
  Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "door", open = true, kind = "scenery_door", x = 1500, y = 0, z = 1500}})
  assert(pState.tOpenPortals["door_9050"] ~= nil, "remote op=door must open local scenery door and register portal")
  Actions.SetSceneryDoorsEnabled(false)

  tWorldAPIs.transform.SetTransform = origSetTr
  tWorldAPIs.motiongraph = nil
  tWorldAPIs.attractions = nil
  tWorldAPIs.habitatboundary = nil
  nearbySpatialHits = {}
  partResourceNames = {}
  entityPosMap = {}
end

-- Two remote players: seats, props and gates are kept per player
do
  Actions.Reset()
  local tSits = {{2, 1000}, {3, 1090}}
  for _, t in ipairs(tSits) do
    Actions.OnPacket({nType = 0x12, nSender = t[1], tData = {k = "action", op = "sit", id = "bench", x = t[2], y = 0, z = 0, yaw = 0,
      immediate = true}})
  end
  local tF = aState.tFriends
  assert(tF[2].tSeat.seatX == 10 and tF[3].tSeat.seatX == 10.9, "each player keeps its own seat")
  Actions.SetPropsEnabled(true)
  Actions.OnPacket({nType = 0x12, nSender = 2, tData = {k = "action", op = "prop", id = "prop_balloon"}})
  assert(tF[2].sProp == "prop_balloon" and tF[3].sProp == nil, "a prop belongs to its sender")
  Actions.SetPropsEnabled(false)
  Actions.OnPacket({nType = 0x12, nSender = 2, tData = {k = "action", op = "clear"}})
  assert(tF[3].tSeat ~= nil, "one player standing up must not stand the other up")
  -- Gate open requests are counted by the game: one per player, given back by that player only.
  local tW, nHeld = tWorldAPIs, 0
  local savedA, savedFpi, savedTr = tW.attractions, tW.FirstPersonInteraction, tW.transform.CalculateWorldTransform
  tW.attractions = {RequestHabitatGateOpen = function(_, id) assert(id == 700) nHeld = nHeld + 1 end,
    ReleaseHabitatGateOpenRequest = function(_, id) assert(id == 700) nHeld = nHeld - 1 end}
  tW.FirstPersonInteraction = {tEntities = {[701] = {sType = "HabitatGate", nParentEntityID = 700}}}
  tW.transform.CalculateWorldTransform = function() return {GetPos = function() return vec(0, 0, 0) end} end
  local Gate = function(n, b) Actions.OnPacket({nType = 0x12, nSender = n, tData = {k = "action", op = "gate", open = b, x = 0, y = 0, z = 0}}) end
  Gate(2, false)
  assert(nHeld == 0, "closing a gate one never opened must release nothing")
  Gate(2, true) Gate(2, true) Gate(3, true)
  assert(nHeld == 2, "one request per player, got " .. nHeld)
  Gate(2, false)
  assert(nHeld == 1, "the other player still holds the gate, got " .. nHeld)
  Bridge.IsPlayerHere = function(n) return n ~= 3 end
  Actions.Update(0.016, true)
  assert(nHeld == 0, "a player who leaves gives the gate back, got " .. nHeld)
  Bridge.IsPlayerHere = nil
  Gate(2, true)
  Bridge.IsPeerConnected = function() return false end
  Actions.Update(0.016, true)
  Bridge.IsPeerConnected = function() return true end
  assert(nHeld == 0, "the end of the session gives gates back, got " .. nHeld)
  tW.attractions, tW.FirstPersonInteraction, tW.transform.CalculateWorldTransform = savedA, savedFpi, savedTr
  Actions.Reset()
end

-- Facility door index: entity IDs climb with every park loaded in one game session (live 2026-11-30: the park's first
-- entity was 172324 and its doors 224542..226610), so the scan must find the park's ID range wherever it starts.
do
  local tr, savedHas, savedPar, savedMG = tWorldAPIs.transform, tWorldAPIs.transform.HasTransform,
    tWorldAPIs.transform.GetParent, tWorldAPIs.motiongraph
  local savedCM, savedIs = api.componentmanager, api.entity.IsFeatureProvidedByEntity
  local nShift = 0
  tr.HasTransform = function(_, id)
    return id == 172324 + nShift or id == 215000 + nShift or id == 224000 + nShift or id == 226610 + nShift
  end
  tr.GetParent = function(_, id) return id == 226610 + nShift and 224000 + nShift or nil end
  api.componentmanager = {LookupFeatureID = function(sName) return sName end}
  api.entity.IsFeatureProvidedByEntity = function(id, sFeat)
    return (sFeat == "motiongraph" and id == 226610 + nShift) or (sFeat == "facility" and id == 224000 + nShift)
  end
  tWorldAPIs.motiongraph = {GetDataStreamValue = function() return 1.0 end}
  for _, n in ipairs({0, 900000, -172000}) do
    nShift = n
    partResourceNames[224000 + n] = "FAC_Staff_StaffCentre_Small"
    entityPosMap[226610 + n], entityPosMap[224000 + n] = {50, 0, 50, 0}, {50, 0, 55, 0}
    Actions.Reset()
    local tNear = Actions.FacilityDoorsNear(50, 0, 50, 3.0)
    assert(#tNear == 1 and tNear[1].nEntityID == 226610 + n, "facility door at ID " .. (226610 + n) .. " must be indexed")
    assert(#Actions.FacilityDoorsNear(50, 0, 50, 3.0) == 1, "rescan of the same park must keep the door")
    -- A default shell's wall is solid behind its door: opening must register a portal along the doorway.
    local tDoor = {kind = "door", sStyle = "facility", nEntityID = 226610 + n, x = 50, y = 0, z = 50}
    local sKey = "door_" .. (226610 + n)
    assert(Actions.TriggerInteraction(tDoor), "facility door must toggle")
    local tP = pState.tOpenPortals[sKey]
    assert(tP ~= nil and math.abs(tP.rx) == 1 and tP.rz == 0 and tP.fx == 0 and math.abs(tP.fz) == 1 and tP.nHalfW == 0.55,
      "open facility door must register a portal along its doorway")
    Actions.TriggerInteraction(tDoor)
    assert(pState.tOpenPortals[sKey] == nil, "closed facility door must drop its portal")
    Actions.TriggerInteraction(tDoor)
    local fnHas = tr.HasTransform
    tr.HasTransform = function() return false end
    Actions.Update(0.016, true)
    tr.HasTransform = fnHas
    assert(pState.tOpenPortals[sKey] == nil and Actions.GetDoorRecord(226610 + n) == nil,
      "demolished facility must drop its open door's portal")
  end
  -- AVA-11: food stall / Restaurant Station staff doors keep their collision but never prompt; staff buildings still do.
  for sFac, bWantLocked in pairs({FAC_Guest_PerkyPanda = true, FAC_Guest_Restaurant_Kitchen = true,
    FAC_Guest_HatsFantastic = true, FAC_Staff_StaffCentre_Small = false}) do
    partResourceNames[224000 + nShift] = sFac
    Actions.Reset()
    local tNear = Actions.FacilityDoorsNear(50, 0, 50, 3.0)
    assert(#tNear == 1 and tNear[1].bLocked == bWantLocked, sFac .. " door locked must be " .. tostring(bWantLocked))
  end
  Actions.Reset()
  tr.HasTransform, tr.GetParent, tWorldAPIs.motiongraph = savedHas, savedPar, savedMG
  api.componentmanager, api.entity.IsFeatureProvidedByEntity = savedCM, savedIs
end

-- 10) Multi-seat Bench_Seat* discovery, ghost deduplication, opposite/hexagonal rotations,
--     calibrated decorative chairs, NPC + player occupancy blocking, tiered Y separation, and mid-approach race!
do
  local Seats = require("PZ2Coop.Seats")
  Actions.Reset()
  Actions.Install()
  mockTime = 100.0
  nearbySpatialHits, partResourceNames, entityPosMap, childEntityMap = {}, {}, {}, {}
  mockSelectEntities, mockStaffIds = {}, {}

  -- 10a) 4-seat EA_Bench_01 (Z=+0.25 anchor + 0.22 TM clearance = Z=+0.47) + SO_Bench_01 ghost duplicate suppression
  local nEaBench = 30001
  partResourceNames[nEaBench] = "EA_Bench_01"
  entityPosMap[nEaBench] = {20.0, 0.0, 20.0, 0.0}
  childEntityMap[nEaBench] = {Bench_Seat01 = 30011, Bench_Seat02 = 30012, Bench_Seat03 = 30013, Bench_Seat04 = 30014}
  entityPosMap[30011] = {21.10, 0.0, 20.25, 0.0}
  entityPosMap[30012] = {20.35, 0.0, 20.25, 0.0}
  entityPosMap[30013] = {19.63, 0.0, 20.25, 0.0}
  entityPosMap[30014] = {18.89, 0.0, 20.25, 0.0}
  local tEaSlots, sEaKind = Actions.DiscoverSeatsForEntity(tWorldAPIs, nEaBench, "EA_Bench_01", nEaBench, 20, 0, 20, 0)
  assert(#tEaSlots == 4 and sEaKind == "bench", "EA_Bench_01 must discover 4 bench seats, got " .. #tEaSlots)
  assert(math.abs(tEaSlots[1].seatZ - 20.47) < 0.01, "EA_Bench_01 slot 1 must apply +0.22 TM clearance: " .. tEaSlots[1].seatZ)
  assert(tEaSlots[1].entryZ > tEaSlots[1].seatZ + 0.35, "bench entry must be in front of seat")

  -- SO_Bench_01 has Bench_Seat01..04 plus ghost Bench_Seat_01/02 -> must return ONLY 4 seats!
  local nSoBench = 30020
  partResourceNames[nSoBench] = "SO_Bench_01"
  entityPosMap[nSoBench] = {30.0, 0.0, 20.0, 0.0}
  childEntityMap[nSoBench] = {
    Bench_Seat01 = 30021, Bench_Seat02 = 30022, Bench_Seat03 = 30023, Bench_Seat04 = 30024,
    Bench_Seat_01 = 30025, Bench_Seat_02 = 30026,
  }
  entityPosMap[30021] = {31.01, 0, 20, 0}
  entityPosMap[30022] = {30.35, 0, 20, 0}
  entityPosMap[30023] = {29.65, 0, 20, 0}
  entityPosMap[30024] = {28.99, 0, 20, 0}
  entityPosMap[30025] = {30.36, 0, 20, 0}
  entityPosMap[30026] = {29.63, 0, 20, 0}
  local tSoSlots = Actions.DiscoverSeatsForEntity(tWorldAPIs, nSoBench, "SO_Bench_01", nSoBench, 30, 0, 20, 0)
  assert(#tSoSlots == 4, "SO_Bench_01 must suppress ghost Bench_Seat_01/02 duplicates, got " .. #tSoSlots)

  -- 10b) Hexagonal 6-seat EA_PicnicTable: inward facing, 0.00 fwd offset, entry OUTSIDE table
  local nHexPic = 30030
  partResourceNames[nHexPic] = "EA_PicnicTable"
  entityPosMap[nHexPic] = {40.0, 0.0, 20.0, 0.0}
  childEntityMap[nHexPic] = {
    Bench_Seat01 = 30031, Bench_Seat02 = 30032, Bench_Seat03 = 30033,
    Bench_Seat04 = 30034, Bench_Seat05 = 30035, Bench_Seat06 = 30036,
  }
  entityPosMap[30031] = {38.6, 0, 20.0, math.pi / 2}
  entityPosMap[30032] = {39.3, 0, 21.212, 2.618}
  entityPosMap[30033] = {40.7, 0, 21.212, -2.618}
  entityPosMap[30034] = {41.4, 0, 20.0, -math.pi / 2}
  entityPosMap[30035] = {39.3, 0, 18.788, 0.524}
  entityPosMap[30036] = {40.7, 0, 18.788, -0.524}
  local tHexSlots, sHexKind = Actions.DiscoverSeatsForEntity(tWorldAPIs, nHexPic, "EA_PicnicTable", nHexPic, 40, 0, 20, 0)
  assert(#tHexSlots == 6 and sHexKind == "picnic", "EA_PicnicTable must discover 6 picnic seats")
  assert(math.abs(tHexSlots[1].seatX - 38.6) < 0.01 and tHexSlots[1].entryX < 38.1,
    "hexagonal picnic slot 1 must stay at exact anchor (38.6) and enter from outside (<38.1), got " .. tHexSlots[1].entryX)

  -- 10c) Decorative chairs (DeckChair & OfficeChair face -Z, Stool elevated +0.25) + Railing non-seat filter
  local nOffice = 30040
  partResourceNames[nOffice] = "PL_OfficeChair_01"
  entityPosMap[nOffice] = {50.0, 0.0, 20.0, 0.0}
  local tOffSlots, sOffKind = Actions.DiscoverSeatsForEntity(tWorldAPIs, nOffice, "PL_OfficeChair_01", nOffice, 50, 0, 20, 0)
  assert(#tOffSlots == 1 and sOffKind == "chair", "PL_OfficeChair_01 must have 1 chair seat")
  assert(math.abs(math.abs(tOffSlots[1].seatYaw) - math.pi) < 0.05 and tOffSlots[1].seatZ < 19.70,
    "PL_OfficeChair_01 must face -Z with forward clearance")
  local nStool = 30041
  partResourceNames[nStool] = "PL_FacilityProp_Stool"
  entityPosMap[nStool] = {52.0, 0.0, 20.0, 0.0}
  local tStlSlots = Actions.DiscoverSeatsForEntity(tWorldAPIs, nStool, "PL_FacilityProp_Stool", nStool, 52, 0, 20, 0)
  assert(#tStlSlots == 1 and math.abs(tStlSlots[1].seatY - 0.25) < 0.02, "PL_FacilityProp_Stool must sit elevated at +0.25 m")
  assert(tStlSlots[1].bOmniDir == true, "PL_FacilityProp_Stool slot must report bOmniDir (seats plan stool check)")
  -- AnimalTalkSeatingRailing must NEVER show a Sit hover prompt
  local nRail = 30042
  partResourceNames[nRail] = "FAC_Guest_AnimalTalkSeatingRailing_Stairs"
  entityPosMap[nRail] = {55.0, 0.0, 20.0, 0.0}
  nearbySpatialHits = {nRail}
  playerPos = {55.0, 0.0, 20.8}
  Actions.Update(0.2, true)
  assert(aState.tHovered == nil, "FAC_Guest_AnimalTalkSeatingRailing_Stairs must NOT prompt Sit")

  -- 10d) Occupancy blocking: single chair blocked by friend OR NPC; 4-seat bench blocked when 3 NPCs + 1 friend fill all 4!
  -- Friend occupies PL_OfficeChair_01 -> hover hidden AND StartSeat returns false
  nearbySpatialHits = {nOffice}
  playerPos = {50.0, 0.0, 19.0}
  playerYaw = 0
  Actions.OnPacket({nType = 0x12, nSender = 1, tData = {k = "action", op = "sit", id = "chair",
    x = math.floor(tOffSlots[1].seatX * 100 + 0.5), y = math.floor(tOffSlots[1].seatY * 100 + 0.5),
    z = math.floor(tOffSlots[1].seatZ * 100 + 0.5), yaw = math.floor(tOffSlots[1].seatYaw * 1000 + 0.5), immediate = true}})
  mockTime = mockTime + 1.0
  Actions.Update(0.2, true)
  assert(aState.tHovered == nil, "chair occupied by remote player must NOT show Sit hover prompt")
  assert(Actions.StartSeat("chair", 50, 0, 20, 0, nOffice, "PL_OfficeChair_01", nOffice) == false,
    "StartSeat must refuse chair occupied by remote player")
  Actions.Reset()
  Actions.Install()

  -- Live NPC guest occupies PL_OfficeChair_01 -> hover hidden AND StartSeat returns false
  local nNpc1 = 40001
  mockSelectEntities = {[nNpc1] = "Guest"}
  entityPosMap[nNpc1] = {tOffSlots[1].seatX, tOffSlots[1].seatY, tOffSlots[1].seatZ, tOffSlots[1].seatYaw}
  mockTime = mockTime + 5.0
  Actions.Update(0.2, true)
  assert(aState.tHovered == nil, "chair occupied by NPC must NOT show Sit hover prompt")
  assert(Actions.StartSeat("chair", 50, 0, 20, 0, nOffice, "PL_OfficeChair_01", nOffice) == false,
    "StartSeat must refuse chair occupied by NPC")

  -- 4-seat EA_Bench_01: 3 NPCs (2 guests + 1 staff) on seats 1..3 + 1 friend on seat 4 -> ALL 4 FULL!
  local nNpc2, nStaff1 = 40002, 40003
  mockSelectEntities = {[nNpc1] = "Guest", [nNpc2] = "Guest"}
  mockStaffIds = {nStaff1}
  entityPosMap[nNpc1] = {tEaSlots[1].seatX, 0, tEaSlots[1].seatZ, 0}
  entityPosMap[nNpc2] = {tEaSlots[2].anchorX, 0, tEaSlots[2].anchorZ, 0} -- even at raw anchor (child/picnic)!
  entityPosMap[nStaff1] = {tEaSlots[3].seatX, 0, tEaSlots[3].seatZ, 0}
  Actions.OnPacket({nType = 0x12, nSender = 2, tData = {k = "action", op = "sit", id = "bench",
    x = math.floor(tEaSlots[4].seatX * 100 + 0.5), y = 0, z = math.floor(tEaSlots[4].seatZ * 100 + 0.5), yaw = 0, immediate = true}})
  nearbySpatialHits = {nEaBench}
  playerPos = {20.0, 0.0, 21.3}
  mockTime = mockTime + 5.0
  Actions.Update(0.2, true)
  assert(aState.tHovered == nil, "fully occupied 4-seat bench (3 NPCs + 1 friend) must NOT show Sit prompt")
  assert(Actions.StartSeat("bench", 20, 0, 20, 0, nEaBench, "EA_Bench_01", nEaBench) == false,
    "fully occupied 4-seat bench must refuse StartSeat")
  -- Move staff NPC away from slot 3 -> slot 3 opens up and StartSeat picks slot 3!
  entityPosMap[nStaff1] = {0, 0, 0, 0}
  mockTime = mockTime + 5.0
  Actions.Update(0.2, true)
  assert(aState.tHovered ~= nil and aState.tHovered.tSeat ~= nil and aState.tHovered.tSeat.slot == 3,
    "freeing slot 3 must immediately hover slot 3")

  -- 10e) Mid-approach race: player starts walking up to slot 3, then NPC claims slot 3 before player arrives!
  --      With slot 2 also freed, player must seamlessly redirect to slot 2; if all full, player cancels cleanly!
  playerPos = {19.63, 0.0, 21.8}
  assert(Actions.StartSeat("bench", 20, 0, 20, 0, nEaBench, "EA_Bench_01", nEaBench) == true)
  assert(aState.tActiveSeat ~= nil and aState.tActiveSeat.phase == "approaching" and aState.tActiveSeat.slot == 3)
  -- NPC sits on slot 3 AND slot 2 opens up while player is mid-walk!
  entityPosMap[nStaff1] = {tEaSlots[3].seatX, 0, tEaSlots[3].seatZ, 0}
  entityPosMap[nNpc2] = {0, 0, 0, 0}
  for _ = 1, 35 do
    mockTime = mockTime + 0.05
    Actions.Update(0.05, true)
    if aState.tActiveSeat and aState.tActiveSeat.slot == 2 then break end
  end
  assert(aState.tActiveSeat ~= nil and aState.tActiveSeat.slot == 2,
    "mid-approach occupation of slot 3 must redirect player to open slot 2, got " .. tostring(aState.tActiveSeat and aState.tActiveSeat.slot))
  -- Now occupy slot 2 too before arrival -> must cancel cleanly instead of clipping into NPC!
  entityPosMap[nNpc2] = {tEaSlots[2].seatX, 0, tEaSlots[2].seatZ, 0}
  for _ = 1, 40 do
    mockTime = mockTime + 0.05
    Actions.Update(0.05, true)
    if aState.tActiveSeat == nil then break end
  end
  assert(aState.tActiveSeat == nil, "mid-approach full occupation must cancel sit cleanly without clipping")

  -- 10f) Tiered bleacher vertical occupancy: NPC on row 1 (Y=0.0) must NOT block row 3 (Y=1.05) directly above/behind!
  local tLow = {anchorX = 60, anchorY = 0.0, anchorZ = 20, seatX = 60, seatY = 0.0, seatZ = 20.2}
  local tHigh = {anchorX = 60, anchorY = 1.05, anchorZ = 20, seatX = 60, seatY = 1.05, seatZ = 20.2}
  local tTierNpc = {{x = 60, y = 0.0, z = 20.2}}
  assert(Seats.IsSlotOccupied(tLow, nil, tTierNpc) == true, "row 1 must be occupied by NPC at Y=0")
  assert(Seats.IsSlotOccupied(tHigh, nil, tTierNpc) == false, "row 4 at Y=1.05 must NOT be blocked by NPC at Y=0")

  mockSelectEntities, mockStaffIds, childEntityMap, nearbySpatialHits, partResourceNames, entityPosMap = {}, {}, {}, {}, {}, {}
  Actions.Reset()
end

-- 11) Prop holding animations, PZ2 shop/vending grabbing, and smooth trash-bin tossing (tested with flag toggled on)
do
  Actions.SetPropsEnabled(true)
  local _, tProps, tInts = Actions.GetCatalog()
  -- 11a) Every prop must have matching hand bone + mode=2 partial hold clip (including icecream on LEFT hand!)
  assert(tProps.prop_icecream.bone == "def_l_attach_joint", "icecream prefab attaches to def_l_attach_joint")
  assert(tProps.prop_icecream.clip == "$Partial_WalkHoldCup_ArmL", "icecream hold clip must be left-handed")
  assert(tProps.prop_icecream.useClip == "$Partial_WalkEatIceL", "icecream use clip must be left-handed")
  assert(tInts.vending.enter == "$StandInteractiVMInteractIn", "vending enter clip must use real Guests.ovl spelling")
  for sId, tP in pairs(tProps) do
    assert(type(tP.clip) == "string" and string.sub(tP.clip, 1, 9) == "$Partial_", sId .. " must have a $Partial_ hold clip")
    if tP.bone == "def_l_attach_joint" then
      assert(string.sub(tP.clip, -1) == "L", sId .. " left-hand prop must use L hold clip, got " .. tP.clip)
    else
      assert(tP.bone == "def_r_attach_joint", sId .. " must use L or R attach joint")
      assert(string.sub(tP.clip, -1) == "R", sId .. " right-hand prop must use R hold clip, got " .. tP.clip)
    end
  end

  -- 11b) Facility / shop / vending / bin resource classification (exact PZ2 resource names)
  local tCases = {
    {"fac_guest_perkypanda",                 "shop",     "prop_coffee"},
    {"fac_guest_perkypanda_counter",         "shop",     "prop_coffee"},
    {"fac_guest_perkypanda_machine",         "vending",  "prop_coffeecan"},
    {"fac_guest_chiefbeef",                  "shop",     "prop_burger"},
    {"fac_guest_chiefbeef_machine",          "vending",  "prop_burger"},
    {"fac_guest_chiefleaf_machine",          "vending",  "prop_burger"},
    {"fac_guest_hotdogsquad_machine",        "vending",  "prop_hotdog"},
    {"fac_guest_berniesbakes",               "shop",     "prop_cupcake"},
    {"fac_guest_moonjellydoughnuts_machine", "vending",  "prop_donut"},
    {"fac_guest_toucaneat_machine",          "vending",  "prop_chicken"},
    {"fac_guest_vivalavegan_machine",        "vending",  "prop_taco"},
    {"fac_guest_gelatobros",                 "shop",     "prop_icecream"},
    {"fac_guest_cosmiccowmilkshake_machine", "vending",  "prop_smoothie"},
    {"fac_guest_slushhour",                  "shop",     "prop_slushie"},
    {"fac_guest_pipshotsmoothie_machine",    "vending",  "prop_smoothie"},
    {"fac_guest_gulpeesoda_machine",         "vending",  "prop_soda"},
    {"fac_guest_sodalightful_machine",       "vending",  "prop_soda"},
    {"fac_guest_loonyblooons",               "shop",     "prop_balloon"},
    {"fac_guest_souvenir_balloonstand",      "shop",     "prop_balloon"},
    {"fac_guest_informationcentre",          "shop",     "prop_umbrella"},
    {"fac_guest_souvenir_umbrelladisplay",   "shop",     "prop_umbrella"},
    {"fac_guest_hatsfantastic",              "shop",     "prop_bag"},
    {"fac_guest_souvenir_counter",           "shop",     "prop_bag"},
    {"FAC_Guest_DonationBin_Aquatic_01",     "donation", nil},
    {"EA_Bin_01",                            "bin",      nil},
    {"SO_Bin_01",                            "bin",      nil},
    {"PL_FacilityBin",                       "bin",      nil},
    {"fac_guest_chiefbeef_sign_large",       nil,        nil},
    {"fac_guest_perkypanda_awning",          nil,        nil},
    {"FO_Tree_UmbrellaThorn_01",             nil,        nil},
    {"UmbrellaAcacia_01",                    nil,        nil},
    {"EN_Bobbin",                            nil,        nil},
  }
  for _, c in ipairs(tCases) do
    local k, g = Actions.ClassifyResourceName(c[1])
    assert(k == c[2] and g == c[3],
      string.format("ClassifyResourceName(%s) expected (%s,%s), got (%s,%s)",
        c[1], tostring(c[2]), tostring(c[3]), tostring(k), tostring(g)))
  end

  -- 11b2) AVA-12: donation bins and info boards classify but never show a popup; doors/shops/ATMs still do
  local _, _, tInts = Actions.GetCatalog()
  assert(tInts.donation.noPrompt and tInts.education.noPrompt, "AVA-12 donation/education must be noPrompt")
  assert(not tInts.door.noPrompt and not tInts.atm.noPrompt and not tInts.shop.noPrompt, "AVA-12 over-blocks prompts")

  -- 11c) Equipping umbrella queues enter + hold partial clips; walking does NOT cancel hold; detaching clears hold
  local ownAnim = Avatar.CreateAnimState("AM", true)
  local nOwnAv = 9001
  local origGetOwn = Presence.GetOwnBody
  Presence.GetOwnBody = function() return {nAvatar = nOwnAv, tAnim = ownAnim} end
  calls, packets = {}, {}
  assert(Actions.PlayEmote("prop_umbrella") == true)
  local bSawEnter, bSawHold = false, false
  for _, c in ipairs(calls) do
    if c.name == "QueueOneShot" and c.args[2] == "AM$Partial_WalkHoldUmbrellaRIn" then bSawEnter = true end
    if c.name == "QueueOneShot" and c.args[2] == "AM$Partial_WalkHoldUmbrellaR" then bSawHold = true end
  end
  assert(bSawEnter and bSawHold, "equipping umbrella must queue enter + hold partial clips")
  assert(ownAnim.bPropHoldActive == true and ownAnim.bOneShotActive == false,
    "prop hold must stay active without setting move-cancellable bOneShotActive")
  -- Walking must not cancel prop hold
  Avatar.UpdateAnimation(ownAnim, nOwnAv, 2.0, 0.05, false, "clear", false, false, 0)
  assert(ownAnim.bPropHoldActive == true, "walking must NOT cancel active prop hold animation")

  -- 11d) Vending machine interaction plays $StandInteractiVMInteractIn and grants prop smoothly at t>=0.60s
  calls, packets = {}, {}
  assert(Actions.TriggerInteraction({kind = "vending", grantProp = "prop_soda", x = 10, y = 0, z = 11}) == true)
  local bSawVmClip = false
  for _, c in ipairs(calls) do
    if c.name == "QueueOneShot" and c.args[2] == "AM$StandInteractiVMInteractIn" then bSawVmClip = true end
  end
  assert(bSawVmClip, "vending interaction must play AM$StandInteractiVMInteractIn")
  assert(Actions.GetWheelState().activeProp == "prop_umbrella", "prop should not swap on frame 0 before hand reaches slot")
  for _ = 1, 14 do Actions.Update(0.05, true) end
  assert(Actions.GetWheelState().activeProp == "prop_soda", "vending grab must equip prop_soda after 0.60s")

  -- 11e) Smooth trash-bin toss: left-hand prop (prop_soda) plays $Partial_WalkBin*L, stays in hand during swing,
  --      detaches cleanly at t>=0.52s without popping balloon or cancelling toss animation!
  playerPos = {10, 0, 10}
  playerYaw = 0
  calls, packets = {}, {}
  -- Bin to the right of player (+X at yaw=0) with left-hand prop -> $Partial_WalkBinRightL
  assert(Actions.TriggerInteraction({kind = "bin", x = 11, y = 0, z = 10}) == true)
  local bSawTossL = false
  for _, c in ipairs(calls) do
    if c.name == "QueueOneShot" and c.args[2] == "AM$Partial_WalkBinRightL" then bSawTossL = true end
  end
  assert(bSawTossL, "tossing left-hand prop to right-side bin must play AM$Partial_WalkBinRightL")
  assert(ownAnim.bOneShotAllowMove == true, "bin toss must allow moving without cancelling toss animation")
  assert(Actions.GetWheelState().activeProp == "prop_soda", "prop must remain in hand during initial toss swing")
  for _ = 1, 12 do Actions.Update(0.05, true) end
  assert(Actions.GetWheelState().activeProp == nil, "prop must detach cleanly mid-toss at t>=0.52s")
  assert(ownAnim.tProp == nil, "avatar prop wrapper must be destroyed after toss release")

  -- 11f) Tossing a balloon in trash must NOT spawn popFx!
  assert(Actions.PlayEmote("prop_balloon") == true)
  calls, packets = {}, {}
  assert(Actions.TriggerInteraction({kind = "bin", x = 9, y = 0, z = 10}) == true)
  for _ = 1, 12 do Actions.Update(0.05, true) end
  assert(Actions.GetWheelState().activeProp == nil, "balloon must be tossed cleanly in trash")
  for _, c in ipairs(calls) do
    assert(not (c.name == "Spawn" and c.args[2] == "PZ2CoopBalloonPop"), "tossing balloon in trash must NOT trigger popFx")
  end

  Presence.GetOwnBody = origGetOwn
  Actions.SetPropsEnabled(false)
  Actions.Reset()
end

-- 12) AVA-07: Chair stand-up calls CompleteSeatExit with exact entry pose and sends exit coordinates so friend
--     smoothly blends from seat to entry without snapping back.
do
  Actions.Reset()
  Actions.Install()
  local handoff = nil
  local origComplete = Presence.CompleteSeatExit
  Presence.CompleteSeatExit = function(x, y, z, yaw)
    handoff = {x = x, y = y, z = z, yaw = yaw}
    Presence.SetSeatOverride(nil)
  end
  packets = {}
  -- Put local player directly into seated state on a bench
  aState.tActiveSeat = {
    kind = "bench", phase = "seated", nPhaseTime = 1.0,
    x = 10, y = 0, z = 12, yaw = 0, eyeHeight = 1.15, sitEyeHeight = 1.15,
    seatX = 10, seatY = 0, seatZ = 12, seatYaw = 0,
    entryX = 10, entryY = 0, entryZ = 12.6,
  }
  Presence.SetSeatOverride(aState.tActiveSeat)
  Actions.StandUp(false)
  assert(aState.tActiveSeat ~= nil and aState.tActiveSeat.phase == "exiting", "StandUp must enter exiting phase")
  local clearPkt = packets[#packets]
  assert(clearPkt ~= nil and clearPkt.d.op == "clear" and clearPkt.d.x == 1000 and clearPkt.d.z == 1260,
    "AVA-07: StandUp clear packet must include entry coordinates in cm")
  for _ = 1, 20 do Actions.Update(0.1, true) end
  assert(aState.tActiveSeat == nil and handoff ~= nil and
    math.abs(handoff.x - 10) < 0.01 and math.abs(handoff.z - 12.6) < 0.01,
    "AVA-07: finishing stand-up must invoke CompleteSeatExit at exact entry pose")

  -- Remote peer sit -> clear with exit coords smoothly blends friend override position during exiting
  Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "sit", id = "bench", x = 1000, y = 0, z = 1200, yaw = 0}})
  for _ = 1, 20 do Actions.Update(0.1, true) end
  Actions.OnPacket({nType = 0x12, tData = {k = "action", op = "clear", x = 1000, y = 0, z = 1260}})
  Actions.Update(0.5, true)
  local fSeat = aState.tFriends[0] and aState.tFriends[0].tSeat
  assert(fSeat ~= nil and fSeat.phase == "exiting" and fSeat.z > 12.01 and fSeat.z < 12.60,
    "AVA-07: remote friend must smoothly interpolate toward exit spot during stand-up, got z=" .. tostring(fSeat and fSeat.z))
  for _ = 1, 20 do Actions.Update(0.1, true) end -- stub avatar clock is not stepped: 0.3 s safety cap ends the clip
  assert(aState.tFriends[0].tSeat == nil, "remote friend seat must clear cleanly at end of stand-up")
  Presence.CompleteSeatExit = origComplete
  Actions.Reset()
end

return "ok: AAA locomotion & player actions"
"""


def main() -> int:
    lua = lupa.LuaRuntime()
    sources = lua.table()
    for name, text in SOURCES.items():
        sources[name] = text
    lua.globals().SOURCES = sources
    try:
        print(lua.execute(HARNESS + CHECKS))
    except lupa.LuaError as error:
        print("FAIL:", error)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
