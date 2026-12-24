-- PZ2-Coop 4-seat Research Vehicle system:
--   1. All-zoo support: works with FAC_Wild_ResearchOutpost unlocked in Sandbox, Challenge, & Career zoos
--      (Franchise stays disabled per CLAUDE.md rule 6).
--   2. 4-seat cabin (1 Driver + 1 Front Passenger + 2 Back Passengers) calibrated dynamically from vanilla
--      SeatDriver with native baked ride-sit animations ($OnRideSitIdle across AF/AM/TF/TM) and head-look.
--   3. Closest-seat proximity popup prompts anchored at each door ([E] Drive / Sit - Front Passenger / Back L / R).
--   4. Debounced seat swapping via Q (GameCamera_Down — Q only, never Ctrl) / DPad Up (Vehicle_SwitchAmmo_Prev),
--      teleporting to the next unoccupied seat with a smooth 0.25 s cabin camera glide & seamless driver handoff.
--   5. Passenger 1P/3P cameras, Photo Mode (F) seat preservation, seated Emotes/Props (B), native buggy headlight
--      toggle (L), side-aware door exits with obstruction fallback, auto-open safari/habitat gates, vehicle recall,
--      & 20 Hz co-op sync.
local global = _G
local api = global.api
local math = global.math
local string = global.string
local table = global.table
local tostring = global.tostring
local tonumber = global.tonumber
local type = global.type
local pairs = global.pairs
local ipairs = global.ipairs
local next = global.next
local pcall = global.pcall
local coroutine = global.coroutine
local rawget = global.rawget
local rawset = global.rawset
local setmetatable = global.setmetatable
local require = global.require
local Vector3 = require("Vector3")
local TransformQ = require("TransformQ")
local Quaternion = require("Quaternion")
local Bridge = require("PZ2Coop.Bridge")
local Avatar = require("PZ2Coop.Avatar")
local Presence = require("PZ2Coop.Presence")

local Vehicles = module(...)

local c_nVehicleEventPacket = 0x12 -- reliable JSON (k = "vehicle")
local c_nVehiclePosePacket = 0x13  -- unreliable 20 Hz JSON (k = "vpose")
local c_nPoseSendInterval = 0.05   -- 20 Hz driver vehicle pose broadcast
local c_nPoseSmoothRate = 14.0     -- smooth tracking for remote-driven vehicle
local c_nPoseSnapDist = 25.0       -- metres: larger jumps snap immediately
local c_nPoseTimeout = 2.0         -- seconds before remote driving authority ages out
local c_nSeatPromptRange = 3.2     -- horizontal metres from door anchor to show seat prompt
local c_nSeatPromptMaxDY = 1.8     -- max vertical delta from vehicle to player feet
local c_nCamGlideDur = 0.25        -- seconds smooth cabin glide on seat swap
local c_nEyeAboveNeck = 0.16       -- anatomical eye height above def_c_neck1_joint
local c_nFrontNeckFwdFromEye = 0.09 -- aligns front passenger upright spine cleanly on def_seatAttach01/02 (-0.130)
local c_nPassengerEyeFwdOfNeck = 0.08 -- 1P eyes sit 8 cm forward of neck collar (clean body view, zero collar clip)
local c_nDefaultSitNeckY = 0.51    -- measured live TM $OnRideSitIdle def_c_neck1_joint Y before live bone sample
local c_nDefaultSitNeckZ = 0.03
local c_nPassengerYawClamp = math.rad(115) -- wide look-around arc for sightseeing & photography
local c_nAutoGateOpenDist = 6.0    -- metres perpendicular: auto-open guest/safari/habitat gates when approaching entrance
local c_nAutoGateCloseDist = 7.5   -- metres perpendicular: release auto-opened gate once cleared
local c_nMinPassableHalfW = 1.10   -- minimum doorway/cutout half-width (2.2 m wide) for vehicle pass-through
local c_nPortalPassPerp = 4.0      -- metres perpendicular from doorway plane (clears ~2 m front bumper + gate frame)
local c_nPortalPassLatPad = 0.85   -- lateral margin around doorway half-width before restoring wall collision
local c_nRecallForwardDist = 4.5   -- metres in front of player when recalling vehicle
local c_nSwapCooldown = 0.30       -- seconds debounce so holding/bouncing Q never cycles multiple seats
local c_nLightsCooldown = 0.25     -- seconds debounce on L headlight toggle
local c_nDriverAvatarTimeout = 15.0
local c_nVidTightDist = 2.0        -- metres: tight spawn-point match for slight outpost landing/rotation drift
local c_nVidFallbackMaxDist = 15.0 -- metres: bounded nearest-unclaimed spatial fallback (zero raw Entity ID)
local c_nMissRefreshCooldown = 0.5 -- seconds throttle on 0x13 miss-triggered RefreshVehicles scans
local c_nPendingSeatTTL = 10.0     -- seconds to hold unmatched 0x12 seat events while a new outpost spawns
local c_nTpCamMaxLatVel = 6.0      -- m/s local X clamp before vanilla -2x multiplier (keeps drift lookahead <= 1.2 m)
local c_nTpCamMaxVertVel = 6.0     -- m/s local Y clamp for 3P camera lookahead
local c_nTpCamMaxFwdVel = 22.0     -- m/s local +Z clamp (matches vanilla top speed so 2.5x never detaches orbit)
local c_nTpCamMaxRevVel = 12.0     -- m/s local -Z clamp
local c_nTpCamExtraRate = 3.0      -- extra yaw/vertical follow rate per +1.0x speed above 100%
local c_nTpCamMaxVertLag = 1.25    -- metres: max vertical follow lag allowed during high-speed driving
local c_sSitClip = "$OnRideSitIdle" -- verified in Guests.ovl across AF, AM, TF, and TM
local c_tDriverHeadParts = {"Head", "Hair", "Beard", "Accessory"}

-- Seat metadata (1 = Driver, 2 = Front Passenger, 3 = Back Left, 4 = Back Right).
local c_tSeatDefs = {
  {id = 1, key = "driver",     label = "Driver",          short = "Driver", prompt = "Drive",                 side = -1},
  {id = 2, key = "front_pass", label = "Front Passenger", short = "Front",  prompt = "Sit - Front Passenger", side = 1},
  {id = 3, key = "rear_left",  label = "Back Left",       short = "Back L", prompt = "Sit - Back Left",       side = -1},
  {id = 4, key = "rear_right", label = "Back Right",      short = "Back R", prompt = "Sit - Back Right",      side = 1},
}

-- Default local seat/eye positions verified from VEH_Staff_Buggy.ovl skeleton (models.ms2 bone_info[0]):
--   def_seatAttach01/02_joint = (+-0.295, 1.073, -0.130), def_seatAttach03/04_joint = (+-0.295, 1.073, -0.884)
--   doors Y in [0.466, 1.165], Z in [-1.135, 0.541]; roof Y in [1.846, 2.042]; rear bulkhead Z <= -1.163.
local c_tDefaultDriverLocal = {x = -0.40, y = 0.56, z = 0.10}
local c_tDefaultEyeLocal = {x = -0.40, y = 1.58, z = -0.14}
local c_nRearRowZDelta = -0.754
local c_nRearRowYDelta = 0.00
local c_nDoorPromptOutX = 0.92
local c_nDoorPromptUpY = 0.65
local c_nExitSideDist = 1.45
local c_nExitRearDist = 2.70

-- Native ButtonPromptBar/ButtonPromptList wrap sLocString in '['..label..']' automatically, so omit outer brackets.
-- GameCamera_Down is bound ONLY to KB_Key_Q (key 17) in GameMain/Main.ovl -> gamecamera.logicalcontrols (NO Ctrl!),
-- leaving Ctrl exclusively for Car_Horn without swapping seats.
local c_tSwapPromptMouse = {
  sLocString = "STRING_LITERAL:Value=|Swap Seat|",
  sLogicalControl = "GameCamera_Down",
  sLocation = "HUD_CenterPrompts",
}
local c_tSwapPromptPad = {
  sLocString = "STRING_LITERAL:Value=|Swap Seat|",
  sLogicalControl = "Vehicle_SwitchAmmo_Prev",
  sLocation = "HUD_CenterPrompts",
}
local c_tLightsPrompt = {
  sLocString = "STRING_LITERAL:Value=|Headlights|",
  sLogicalControl = "GameCamera_Torch",
  sLocation = "HUD_CenterPrompts",
}

local s = rawget(global, "__PZ2CoopVehiclesState")
if s == nil then
  s = {
    bInstalled = false,
    nClock = 0,
    nVehicle = nil,           -- active/known vehicle entity ID (alias to active tV.nVehicle)
    sLocalVid = nil,          -- deterministic spatial key of the vehicle the local player is currently inside
    sLastLocalVid = nil,      -- most recently driven/ridden vehicle vid for smart Recall
    tVehicles = {},           -- [sVid] = per-vehicle state record (nVehicle, tSeats, tRemotePose, tFriendDriver, headlights)
    tEntToVid = {},           -- [nVehicle] = sVid reverse map
    nLocalSeat = nil,         -- nil = on foot / build cam, 1..4 = seated inside vehicle
    nPendingEnterSeat = nil,  -- seat chosen via closest-seat prompt before TransitionIn
    nPhotoReturnSeat = nil,   -- preserved seat index while in PhotoUIMode
    bInPhotoFromVehicle = false,
    bThirdPerson = true,
    tSeats = {},              -- [1..4] = {peer = "local" | remote player slot, name = string}
    tHoveredPrompt = nil,     -- latest closest-seat prompt while walking near a vehicle
    tDriveModeSelf = nil,     -- live DriveVehicleUIMode instance while active
    tSeatCache = {},          -- nVehicle -> {driverLocal, eyeLocal}
    tLiveSitNeck = nil,       -- {y, z, group} live def_c_neck1_joint offset measured in $OnRideSitIdle
    bCalibLogged = false,
    bNeckCalibLogged = false,
    tDriverAvatarBuild = nil, -- resumable coroutine builder for vanilla SeatDriver StartScreenAvatar
    tFriendDriver = nil,      -- {nVehicle, nHolder, nAvatar, co, nAge, nSteer} remote driver motion-graph rig on SeatDriver
    tDriverHiddenState = {},  -- [nEntityID] = bool; guards Cobra's ref-counted model:SetHidden against double-hides
    tCamGlide = nil,          -- {fromX, fromY, fromZ, toX, toY, toZ, elapsed, dur}
    bHeadlightsOn = false,
    bHeadlightsManual = false,-- true once user/peer toggled L; reinforces native Light state vs NightLighting
    tDisabledLights = {},     -- nLightEntityID -> true while holding ClaimDisableLight
    tAutoOpenGate = nil,      -- {id, sMgVar, gx, gy, gz, fx, fz, rx, rz, nHalfW} auto-opened while driving
    bVehPortalGhost = false,  -- true while chassis collision is temporarily disabled crossing an open portal
    nVehPhysEnt = nil,        -- cached Flag_Car_OffTrack physics entity ID for active vehicle
    nVehPhysFor = nil,        -- vehicle root entity ID matching nVehPhysEnt
    nPoseSendTimer = 0,
    tRemotePose = nil,        -- {x, y, z, yaw, pitch, roll, spd, steer, rxAt}
    tSmoothPose = nil,        -- {x, y, z, yaw, pitch, roll}
    bPromptsAdded = false,
    bSwapKeyWasDown = false,
    bLightsKeyWasDown = false,
    bExitInFlight = false,
    nLastSwapAt = -10.0,
    nLastLightsAt = -10.0,
    tPendingCmd = nil,        -- deferred UI commands ({cmd, arg}) executed safely on Update
    nVehicleScanTimer = 0,
    bHasVehicle = false,
    tPendingRemoteSeats = {}, -- [nSlot] = {seat, vid, rxAt} buffered while newly placed/moved outpost spawns
    tVidFallbackLogged = {},  -- [sRemoteVid] = sMatchedVid (log fallback resolution once)
    tVidMissLogged = {},      -- [sRemoteVid] = clock (log unmatched vid once per cooldown)
    nLastMissRefreshAt = -10.0,
    bAppliedFreeRoam = nil,   -- last veh_free_roam state pushed to vehicle_patch.cpp
    nAppliedSpeedPct = nil,   -- last veh_speed percentage pushed to vehicle_patch.cpp
  }
  rawset(global, "__PZ2CoopVehiclesState", s)
end

local Pref = function(_sKey, _vDefault)
  local tPrefs = Bridge.GetPrefs and Bridge.GetPrefs()
  if tPrefs ~= nil and tPrefs[_sKey] ~= nil then
    return tPrefs[_sKey]
  end
  return _vDefault
end

-- A guest drives at the host's multiplier from its snapshot; otherwise this player's own setting.
local SpeedPct = function()
  return (Bridge.GetHostVehSpeed and Bridge.GetHostVehSpeed()) or tonumber(Pref("veh_speed", 100)) or 100
end

local Log = function(_sMsg)
  Bridge.Log("vehicles: " .. tostring(_sMsg))
end

local WorldAPIs = function()
  return api.world and api.world.GetWorldAPIs and api.world.GetWorldAPIs() or nil
end

-- Mod history for crash logs and bug reports (Bridge.Trace).
local Trace = function(...)
  if Bridge ~= nil and Bridge.Trace ~= nil then
    Bridge.Trace(string.format(...))
  end
end

local IsFinite = function(_n)
  return type(_n) == "number" and _n == _n and _n > -1e7 and _n < 1e7
end

local Clamp = function(_n, _lo, _hi)
  if _n < _lo then return _lo end
  if _n > _hi then return _hi end
  return _n
end

local WrapAngle = function(_n)
  return (_n + math.pi) % (2 * math.pi) - math.pi
end

local ReadVec3 = function(_v)
  if _v == nil then
    return nil
  end
  local bOk, x, y, z = pcall(function()
    if _v.GetX ~= nil then
      return _v:GetX(), _v:GetY(), _v:GetZ()
    end
    return _v:X(), _v:Y(), _v:Z()
  end)
  if bOk and IsFinite(x) and IsFinite(y) and IsFinite(z) then
    return x, y, z
  end
  return nil
end

local PoseTransform = function(_x, _y, _z, _yaw, _pitch, _roll)
  return TransformQ.FromOrPos(
    Quaternion.FromYawPitchRoll(Vector3:new(_yaw or 0, _pitch or 0, _roll or 0)),
    Vector3:new(_x, _y, _z))
end

local CurrentUIMode = function()
  local bOk, sMode = pcall(function()
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    return WorldAPIs().ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity())
  end)
  return bOk and sMode or nil
end

local WalkingHeight = function()
  local bOk, WalkingCamera = pcall(require, "Components.Cameras.WalkingCamera")
  return bOk and WalkingCamera.GetDefaultWalkingHeight and WalkingCamera.GetDefaultWalkingHeight() or 1.55
end

local SendVehicleEvent = function(_tPayload)
  if Bridge.GetRole() == "none" or not (Bridge.IsPeerConnected() or Bridge.IsLoopback()) then
    return
  end
  local tOut = {k = "vehicle"}
  for k, v in pairs(_tPayload) do
    tOut[k] = v
  end
  Bridge.SendPacket(c_nVehicleEventPacket, nil, tOut)
end

local PlayUiSound = function(_sEvent)
  if api.audio ~= nil and api.audio.SendGUIEvent ~= nil then
    pcall(api.audio.SendGUIEvent, _sEvent)
  end
end

local ShowToast = function(_sText, _sColour)
  local sSafe = string.gsub(tostring(_sText or ""), "[|%[%]]", "")
  if sSafe == "" then
    return
  end
  pcall(function()
    local worldScript = api.world.GetScript(api.world.GetActive())
    local nm = worldScript and worldScript.tEnvironment and
      worldScript.tEnvironment:RequestInterface("Interfaces.INotificationManager")
    if nm ~= nil and type(nm.tTimelinePopOutQueue) == "table" then
      table.insert(nm.tTimelinePopOutQueue, {
        nTimeShown = 0,
        bActionable = false,
        sColour = _sColour,
        tEntry = {
          sTimelineEntryName = "VIPEntered",
          sNotificationString = "[STRING_LITERAL:Value=|" .. sSafe .. "|]",
        },
      })
    end
  end)
end

Vehicles.ShowToast = ShowToast

-- ---- seat geometry & calibration (pure math helpers exported for offline tests) ------------------

-- Computes calibrated 4-seat local offsets (driver SeatDriver, passenger $OnRideSitIdle root, door prompt, 1P eye,
-- exit side) given optional measured SeatDriver, FirstPersonCamera, and live $OnRideSitIdle def_c_neck1_joint coords.
Vehicles.ComputeSeatOffsets = function(_tDriverLocal, _tEyeLocal, _tSitNeck)
  local dx = (_tDriverLocal and IsFinite(_tDriverLocal.x) and math.abs(_tDriverLocal.x) >= 0.15 and
    math.abs(_tDriverLocal.x) <= 0.75) and _tDriverLocal.x or c_tDefaultDriverLocal.x
  local dy = (_tDriverLocal and IsFinite(_tDriverLocal.y) and _tDriverLocal.y >= 0.10 and
    _tDriverLocal.y <= 1.50) and _tDriverLocal.y or c_tDefaultDriverLocal.y
  local dz = (_tDriverLocal and IsFinite(_tDriverLocal.z) and _tDriverLocal.z >= -0.80 and
    _tDriverLocal.z <= 0.80) and _tDriverLocal.z or c_tDefaultDriverLocal.z
  local nDriverSign = dx >= 0 and 1 or -1

  -- Calibrate 1P eye position directly from vanilla FirstPersonCamera when available so passenger eye height & depth
  -- match the driver's exact artist-authored cabin view.
  local fpx = (_tEyeLocal and IsFinite(_tEyeLocal.x) and math.abs(_tEyeLocal.x) >= 0.15 and
    math.abs(_tEyeLocal.x) <= 0.75) and _tEyeLocal.x or dx
  local fpy = (_tEyeLocal and IsFinite(_tEyeLocal.y) and _tEyeLocal.y >= 1.00 and
    _tEyeLocal.y <= 2.00) and _tEyeLocal.y or math.max(dy + 0.98, c_tDefaultEyeLocal.y)
  local fpz = (_tEyeLocal and IsFinite(_tEyeLocal.z) and _tEyeLocal.z >= -0.60 and
    _tEyeLocal.z <= 0.90) and _tEyeLocal.z or (dz + 0.08)

  -- Align $OnRideSitIdle passenger avatar root so:
  --   Y: neck (def_c_neck1_joint) sits at fpy - 0.16 (exact match to FirstPersonCamera eye height, zero roof/floor clip).
  --   Z: front passenger root sits near def_seatAttach02_joint (-0.085..-0.100, +19 cm forward of chair backrest),
  --      and rear row sits exact def_seatAttach row spacing (-0.754 m behind front, ~24 cm clear of rear bulkhead -1.163).
  --   1P Passenger eye Z sits 8 cm forward of live neck collar so looking down shows full torso/lap with zero collar clip.
  local nNeckY = (_tSitNeck and IsFinite(_tSitNeck.y) and _tSitNeck.y >= 0.15 and _tSitNeck.y <= 1.25)
    and _tSitNeck.y or c_nDefaultSitNeckY
  local nNeckZ = (_tSitNeck and IsFinite(_tSitNeck.z) and math.abs(_tSitNeck.z) <= 0.60)
    and _tSitNeck.z or c_nDefaultSitNeckZ
  local nPassY = Clamp((fpy - c_nEyeAboveNeck) - nNeckY, 0.25, fpy - 0.45)
  local nPassZ = Clamp((fpz + c_nFrontNeckFwdFromEye) - nNeckZ, fpz - 0.20, fpz + 0.25)
  local nPassX = (_tEyeLocal and IsFinite(_tEyeLocal.x) and math.abs(_tEyeLocal.x) >= 0.15 and
    math.abs(_tEyeLocal.x) <= 0.75) and _tEyeLocal.x or dx
  local nDoorBaseY = math.max(dy, c_tDefaultDriverLocal.y)
  local nFrontPassEyeZ = nPassZ + nNeckZ + c_nPassengerEyeFwdOfNeck

  local nRearPassY = nPassY + c_nRearRowYDelta
  local nRearPassZ = nPassZ + c_nRearRowZDelta
  local nRearEyeY = fpy + c_nRearRowYDelta
  local nRearEyeZ = nFrontPassEyeZ + c_nRearRowZDelta
  local nRearDoorY = nDoorBaseY + c_nRearRowYDelta + c_nDoorPromptUpY
  local nRearDoorZ = nPassZ + c_nRearRowZDelta
  return {
    [1] = {
      id = 1, key = "driver", label = "Driver", short = "Driver", prompt = "Drive",
      seat = {x = dx, y = dy, z = dz},
      passSeat = {x = nPassX, y = nPassY, z = nPassZ},
      door = {x = nDriverSign * c_nDoorPromptOutX, y = nDoorBaseY + c_nDoorPromptUpY, z = nPassZ},
      eye  = {x = fpx, y = fpy, z = fpz},
      sideSign = nDriverSign,
    },
    [2] = {
      id = 2, key = "front_pass", label = "Front Passenger", short = "Front", prompt = "Sit - Front Passenger",
      seat = {x = -nPassX, y = nPassY, z = nPassZ},
      passSeat = {x = -nPassX, y = nPassY, z = nPassZ},
      door = {x = -nDriverSign * c_nDoorPromptOutX, y = nDoorBaseY + c_nDoorPromptUpY, z = nPassZ},
      eye  = {x = -fpx, y = fpy, z = nFrontPassEyeZ},
      sideSign = -nDriverSign,
    },
    [3] = {
      id = 3, key = "rear_left", label = "Back Left", short = "Back L", prompt = "Sit - Back Left",
      seat = {x = nPassX, y = nRearPassY, z = nRearPassZ},
      passSeat = {x = nPassX, y = nRearPassY, z = nRearPassZ},
      door = {x = nDriverSign * c_nDoorPromptOutX, y = nRearDoorY, z = nRearDoorZ},
      eye  = {x = fpx, y = nRearEyeY, z = nRearEyeZ},
      sideSign = nDriverSign,
    },
    [4] = {
      id = 4, key = "rear_right", label = "Back Right", short = "Back R", prompt = "Sit - Back Right",
      seat = {x = -nPassX, y = nRearPassY, z = nRearPassZ},
      passSeat = {x = -nPassX, y = nRearPassY, z = nRearPassZ},
      door = {x = -nDriverSign * c_nDoorPromptOutX, y = nRearDoorY, z = nRearDoorZ},
      eye  = {x = -fpx, y = nRearEyeY, z = nRearEyeZ},
      sideSign = -nDriverSign,
    },
  }
end

local MeasureVehicleChildLocal = function(_nVehicle, _sChildName)
  local tResult = nil
  pcall(function()
    local tWorld = WorldAPIs()
    local trApi = tWorld and tWorld.transform
    if trApi == nil or api.entity == nil or api.entity.FindEntityByName == nil then
      return
    end
    local nChild = api.entity.FindEntityByName(_sChildName, _nVehicle)
    if nChild == nil then
      return
    end
    local trVeh = trApi:CalculateWorldTransform(_nVehicle)
    local trChild = trApi:CalculateWorldTransform(nChild)
    if trVeh ~= nil and trChild ~= nil and trVeh.ToLocalPos ~= nil then
      local vPos = trChild.GetPos and trChild:GetPos() or trChild:Pos()
      local vLoc = vPos ~= nil and trVeh:ToLocalPos(vPos) or nil
      local lx, ly, lz = ReadVec3(vLoc)
      if lx ~= nil then
        tResult = {x = lx, y = ly, z = lz}
      end
    end
  end)
  return tResult
end

local GetSeatOffsetsForVehicle = function(_nVehicle)
  local tCached = _nVehicle ~= nil and s.tSeatCache[_nVehicle] or nil
  if tCached == nil and _nVehicle ~= nil then
    local tDriverLocal = MeasureVehicleChildLocal(_nVehicle, "SeatDriver")
    local tEyeLocal = MeasureVehicleChildLocal(_nVehicle, "FirstPersonCamera")
    if tDriverLocal ~= nil or tEyeLocal ~= nil then
      tCached = {driverLocal = tDriverLocal, eyeLocal = tEyeLocal}
      s.tSeatCache[_nVehicle] = tCached
      if not s.bCalibLogged then
        s.bCalibLogged = true
        Log(string.format("calibrated SeatDriver=(%s) FirstPersonCamera=(%s)",
          tDriverLocal and string.format("%.3f,%.3f,%.3f", tDriverLocal.x, tDriverLocal.y, tDriverLocal.z) or "default",
          tEyeLocal and string.format("%.3f,%.3f,%.3f", tEyeLocal.x, tEyeLocal.y, tEyeLocal.z) or "default"))
      end
    end
  end
  return Vehicles.ComputeSeatOffsets(
    tCached and tCached.driverLocal or nil,
    tCached and tCached.eyeLocal or nil,
    s.tLiveSitNeck)
end

-- Transforms a local point (lx, ly, lz) on a vehicle transform into world coordinates.
local LocalToWorldPoint = function(_trVehicle, _lx, _ly, _lz)
  if _trVehicle == nil then
    return nil
  end
  if _trVehicle.ToWorldPos ~= nil then
    local bOk, vW = pcall(_trVehicle.ToWorldPos, _trVehicle, Vector3:new(_lx, _ly, _lz))
    if bOk and vW ~= nil then
      local wx, wy, wz = ReadVec3(vW)
      if wx ~= nil then
        return wx, wy, wz, vW
      end
    end
  end
  -- Fallback via GetPos + GetR/GetU/GetF
  local vx, vy, vz = ReadVec3(_trVehicle.GetPos and _trVehicle:GetPos() or (_trVehicle.Pos and _trVehicle:Pos()))
  if vx == nil then
    return nil
  end
  local rx, ry, rz = ReadVec3(_trVehicle.GetR and _trVehicle:GetR())
  local ux, uy, uz = ReadVec3(_trVehicle.GetU and _trVehicle:GetU())
  local fx, fy, fz = ReadVec3(_trVehicle.GetF and _trVehicle:GetF())
  if rx == nil or ux == nil or fx == nil then
    rx, ry, rz = 1, 0, 0
    ux, uy, uz = 0, 1, 0
    fx, fy, fz = 0, 0, 1
  end
  local wx = vx + rx * _lx + ux * _ly + fx * _lz
  local wy = vy + ry * _lx + uy * _ly + fy * _lz
  local wz = vz + rz * _lx + uz * _ly + fz * _lz
  return wx, wy, wz, Vector3:new(wx, wy, wz)
end

local ExtractTransformYPR = function(_tr)
  if _tr == nil or _tr.GetOr == nil then
    return 0, 0, 0
  end
  local bOk, yaw, pitch, roll = pcall(function()
    local vYpr = _tr:GetOr():ToYawPitchRoll()
    return ReadVec3(vYpr)
  end)
  if bOk and yaw ~= nil then
    return yaw, pitch or 0, roll or 0
  end
  return 0, 0, 0
end

-- ---- multi-vehicle registry & seat occupancy (supports 1..4 players per vehicle) ----------------

local EnsureMultiTables = function()
  if type(s.tVehicles) ~= "table" then s.tVehicles = {} end
  if type(s.tEntToVid) ~= "table" then s.tEntToVid = {} end
  if type(s.tSeats) ~= "table" then s.tSeats = {} end
end

local GetActiveVehicleRecord = function()
  EnsureMultiTables()
  if s.sLocalVid ~= nil and s.tVehicles[s.sLocalVid] ~= nil then
    return s.tVehicles[s.sLocalVid]
  end
  if s.nVehicle ~= nil then
    local sVid = s.tEntToVid[s.nVehicle]
    if sVid ~= nil and s.tVehicles[sVid] ~= nil then
      return s.tVehicles[sVid]
    end
  end
  local sOnly = nil
  for sVid in pairs(s.tVehicles) do
    if sOnly ~= nil then
      return nil
    end
    sOnly = sVid
  end
  return sOnly ~= nil and s.tVehicles[sOnly] or nil
end

-- Keeps legacy single-vehicle state fields synced to the active/sole vehicle so existing callers & tests stay valid.
local SyncActiveVehicleAliases = function(_bSyncPose)
  EnsureMultiTables()
  local tV = GetActiveVehicleRecord()
  if tV ~= nil then
    s.nVehicle = tV.nVehicle
    s.tSeats = tV.tSeats
    if _bSyncPose or tV.tRemotePose ~= nil then
      s.tRemotePose = tV.tRemotePose
      s.tSmoothPose = tV.tSmoothPose
    end
    s.tFriendDriver = tV.tFriendDriver
    s.bHeadlightsOn = tV.bHeadlightsOn == true
    s.bHeadlightsManual = tV.bHeadlightsManual == true
  elseif next(s.tVehicles) == nil then
    s.tSeats = s.tSeats or {}
  end
end

local IsSeatOccupiedByOther = function(_nSeat, _sSelfPeer, _tV)
  local sSelf = _sSelfPeer or "local"
  local tV = _tV or GetActiveVehicleRecord()
  local tSeats = tV ~= nil and tV.tSeats or s.tSeats
  local tOcc = tSeats[_nSeat]
  return tOcc ~= nil and tOcc.peer ~= sSelf
end

-- Clears _sPeer from ALL vehicles (a player can only occupy one seat across all vehicles at a time).
local ClearPeerFromSeats = function(_sPeer)
  EnsureMultiTables()
  local bChanged = false
  for _, tV in pairs(s.tVehicles) do
    for i = 1, 4 do
      if tV.tSeats[i] ~= nil and tV.tSeats[i].peer == _sPeer then
        tV.tSeats[i] = nil
        if i == 1 and _sPeer ~= "local" then
          tV.tRemotePose = nil
          tV.tSmoothPose = nil
        end
        bChanged = true
      end
    end
  end
  for i = 1, 4 do
    if s.tSeats[i] ~= nil and s.tSeats[i].peer == _sPeer then
      s.tSeats[i] = nil
      bChanged = true
    end
  end
  SyncActiveVehicleAliases()
  return bChanged
end

local AssignPeerToSeat = function(_sPeer, _nSeat, _sName, _tV)
  ClearPeerFromSeats(_sPeer)
  if type(_nSeat) == "number" and _nSeat >= 1 and _nSeat <= 4 and math.floor(_nSeat) == _nSeat then
    local tV = _tV or GetActiveVehicleRecord()
    local tSeats = tV ~= nil and tV.tSeats or s.tSeats
    tSeats[_nSeat] = {peer = _sPeer, name = _sName or (_sPeer == "local" and "You" or "Friend")}
    if tV ~= nil then
      tV.nLastUsedClock = s.nClock or 0
    end
    SyncActiveVehicleAliases()
    return true
  end
  return false
end

-- Pure helper: returns next unoccupied seat index cycling clockwise/sequentially (1->2->3->4->1), or nil if none.
Vehicles.NextAvailableSeat = function(_nCurrentSeat, _tSeats, _sSelfPeer)
  local tOcc = _tSeats or s.tSeats
  local sSelf = _sSelfPeer or "local"
  local nCur = (type(_nCurrentSeat) == "number" and _nCurrentSeat >= 1 and _nCurrentSeat <= 4) and
    math.floor(_nCurrentSeat) or 0
  for step = 1, 4 do
    local nCand = ((nCur - 1 + step) % 4) + 1
    if nCand ~= nCur then
      local tEntry = tOcc[nCand]
      if tEntry == nil or tEntry.peer == sSelf then
        return nCand
      end
    end
  end
  return nil
end

-- Pure helper: picks closest seat from 4 world-space door anchors, falling back to nearest unoccupied seat if occupied.
Vehicles.PickClosestSeat = function(_tDoorWorldPositions, _px, _py, _pz, _tSeats, _sSelfPeer)
  if type(_tDoorWorldPositions) ~= "table" then
    return nil
  end
  local tOcc = _tSeats or s.tSeats
  local sSelf = _sSelfPeer or "local"
  local nBestAllD2, nBestAllSeat = math.huge, nil
  local nBestFreeD2, nBestFreeSeat = math.huge, nil
  local nMaxR2 = c_nSeatPromptRange * c_nSeatPromptRange

  for i = 1, 4 do
    local tDoor = _tDoorWorldPositions[i]
    if tDoor ~= nil and IsFinite(tDoor.x) and IsFinite(tDoor.y) and IsFinite(tDoor.z) then
      local dy = math.abs(tDoor.y - (_py + 1.0))
      local dx, dz = tDoor.x - _px, tDoor.z - _pz
      local d2 = dx * dx + dz * dz
      if d2 <= nMaxR2 and dy <= c_nSeatPromptMaxDY then
        if d2 < nBestAllD2 then
          nBestAllD2 = d2
          nBestAllSeat = i
        end
        local tEntry = tOcc[i]
        if (tEntry == nil or tEntry.peer == sSelf) and d2 < nBestFreeD2 then
          nBestFreeD2 = d2
          nBestFreeSeat = i
        end
      end
    end
  end

  if nBestAllSeat == nil then
    return nil
  end
  local tClosestDef = c_tSeatDefs[nBestAllSeat]
  local tClosestDoor = _tDoorWorldPositions[nBestAllSeat]
  if nBestFreeSeat == nil then
    return {
      nSeat = nil,
      nClosestSeat = nBestAllSeat,
      bFull = true,
      sLabel = "Vehicle Full",
      x = tClosestDoor.x, y = tClosestDoor.y, z = tClosestDoor.z,
      nDistSq = nBestAllD2,
    }
  end
  local tFreeDef = c_tSeatDefs[nBestFreeSeat]
  local tFreeDoor = _tDoorWorldPositions[nBestFreeSeat]
  local sLabel = tFreeDef.prompt
  if nBestFreeSeat ~= nBestAllSeat then
    sLabel = tFreeDef.prompt .. " (" .. tClosestDef.short .. " Occupied)"
  end
  return {
    nSeat = nBestFreeSeat,
    nClosestSeat = nBestAllSeat,
    bFull = false,
    sLabel = sLabel,
    x = tFreeDoor.x, y = tFreeDoor.y, z = tFreeDoor.z,
    nDistSq = nBestFreeD2,
  }
end

-- Pure helper: ordered side-aware exit positions (own door side -> opposite side -> behind tailgate).
Vehicles.ComputeExitCandidates = function(_nSeat, _tOffsets, _trVehicle)
  local tOff = _tOffsets and _tOffsets[_nSeat or 1] or Vehicles.ComputeSeatOffsets(nil)[_nSeat or 1]
  local nSide = tOff.sideSign or -1
  local nZ = tOff.seat and tOff.seat.z or 0.0
  local tLocalSpecs = {
    {name = "own_door",      lx = nSide * c_nExitSideDist,  ly = 0.0, lz = nZ},
    {name = "opposite_door", lx = -nSide * c_nExitSideDist, ly = 0.0, lz = nZ},
    {name = "rear_tailgate", lx = 0.0,                      ly = 0.0, lz = -c_nExitRearDist},
  }
  local tOut = {}
  for _, spec in ipairs(tLocalSpecs) do
    local wx, wy, wz, vPos = LocalToWorldPoint(_trVehicle, spec.lx, spec.ly, spec.lz)
    if wx ~= nil then
      table.insert(tOut, {name = spec.name, x = wx, y = wy, z = wz, vPos = vPos, lx = spec.lx, lz = spec.lz})
    end
  end
  return tOut
end

-- ---- vehicle discovery ---------------------------------------------------------------------------

local IsValidVehicleEntity = function(_nEnt)
  if _nEnt == nil then
    return false
  end
  local bOk, bValid = pcall(function()
    local tWorld = WorldAPIs()
    return tWorld ~= nil and tWorld.transform ~= nil and tWorld.transform:HasTransform(_nEnt) == true
  end)
  return bOk and bValid == true
end

local QuantizeVid = function(_x, _y, _z)
  return string.format("%d,%d,%d",
    math.floor(_x * 100 + 0.5),
    math.floor(_y * 100 + 0.5),
    math.floor(_z * 100 + 0.5))
end

local ParseVidCoords = function(_sVid)
  if type(_sVid) ~= "string" then
    return nil
  end
  local sx, sy, sz = string.match(_sVid, "^(-?%d+),(-?%d+),(-?%d+)$")
  if sx == nil then
    return nil
  end
  return tonumber(sx) / 100, tonumber(sy) / 100, tonumber(sz) / 100
end

-- Deterministic zero-ID spatial key (cm) anchored to the vehicle's owning VehicleSpawnPoint.
-- Returns (sVid, sx, sy, sz, bFromSpawnPoint).
local VehicleKey = function(_tWorld, _nVeh)
  if _nVeh == nil then
    return nil
  end
  EnsureMultiTables()
  local bOk, sVid, vx, vy, vz, bFromSpawn = pcall(function()
    local tWorld = _tWorld or WorldAPIs()
    if tWorld == nil or tWorld.transform == nil then
      return nil
    end
    local nAnchor = nil
    if tWorld.vehicles ~= nil and tWorld.vehicles.GetSpawnPoint ~= nil then
      local bSp, nSp = pcall(tWorld.vehicles.GetSpawnPoint, tWorld.vehicles, _nVeh)
      if bSp and nSp ~= nil and tWorld.transform:HasTransform(nSp) == true then
        nAnchor = nSp
      end
    end
    if nAnchor ~= nil then
      local tr = tWorld.transform:CalculateWorldTransform(nAnchor)
      local x, y, z = ReadVec3(tr and (tr.GetPos and tr:GetPos() or tr:Pos()))
      if x ~= nil then
        return QuantizeVid(x, y, z), x, y, z, true
      end
    end
    -- Fallback when GetSpawnPoint is unavailable: reuse cached key or quantize initial vehicle transform.
    if s.tEntToVid[_nVeh] ~= nil then
      local sCached = s.tEntToVid[_nVeh]
      local tV = s.tVehicles[sCached]
      return sCached, tV and tV.sx or nil, tV and tV.sy or nil, tV and tV.sz or nil, tV and tV.bFromSpawn == true
    end
    if tWorld.transform:HasTransform(_nVeh) == true then
      local tr = tWorld.transform:CalculateWorldTransform(_nVeh)
      local x, y, z = ReadVec3(tr and (tr.GetPos and tr:GetPos() or tr:Pos()))
      if x ~= nil then
        return QuantizeVid(x, y, z), x, y, z, false
      end
    end
    return nil
  end)
  if bOk and sVid ~= nil then
    return sVid, vx, vy, vz, bFromSpawn == true
  end
  local sCached = s.tEntToVid[_nVeh]
  local tV = sCached ~= nil and s.tVehicles[sCached] or nil
  return sCached, tV and tV.sx or nil, tV and tV.sy or nil, tV and tV.sz or nil, tV and tV.bFromSpawn == true
end

local RekeyVehicleRecord = function(_tV, _sNewVid, _sx, _sy, _sz, _bFromSpawn)
  if _tV == nil or type(_sNewVid) ~= "string" or _sNewVid == "" then
    return _tV
  end
  local sOldVid = _tV.sVid
  if sOldVid == _sNewVid then
    if _sx ~= nil then
      _tV.sx, _tV.sy, _tV.sz = _sx, _sy, _sz
    end
    if _bFromSpawn then
      _tV.bFromSpawn = true
    end
    return _tV
  end
  local tExisting = s.tVehicles[_sNewVid]
  if tExisting ~= nil and tExisting ~= _tV and IsValidVehicleEntity(tExisting.nVehicle) then
    -- Another live vehicle already owns _sNewVid; keep existing key intact.
    return _tV
  end
  if sOldVid ~= nil and s.tVehicles[sOldVid] == _tV then
    s.tVehicles[sOldVid] = nil
  end
  _tV.sVid = _sNewVid
  if _sx ~= nil then
    _tV.sx, _tV.sy, _tV.sz = _sx, _sy, _sz
  end
  if _bFromSpawn ~= nil then
    _tV.bFromSpawn = _bFromSpawn == true
  end
  s.tVehicles[_sNewVid] = _tV
  if _tV.nVehicle ~= nil then
    s.tEntToVid[_tV.nVehicle] = _sNewVid
  end
  if s.sLocalVid == sOldVid then
    s.sLocalVid = _sNewVid
  end
  if s.sLastLocalVid == sOldVid then
    s.sLastLocalVid = _sNewVid
  end
  Log("vehicle re-keyed " .. tostring(sOldVid) .. " -> " .. tostring(_sNewVid))
  return _tV
end

local EnsureVehicleRecord = function(_nVeh, _tWorld)
  if _nVeh == nil then
    return nil
  end
  EnsureMultiTables()
  local sExisting = s.tEntToVid[_nVeh]
  if sExisting ~= nil and s.tVehicles[sExisting] ~= nil then
    local tV = s.tVehicles[sExisting]
    tV.nVehicle = _nVeh
    -- Re-check authoritative VehicleSpawnPoint transform so moved outposts or fallback keys re-key cleanly (VEH-05).
    local sVid, sx, sy, sz, bFromSpawn = VehicleKey(_tWorld, _nVeh)
    if bFromSpawn and sVid ~= nil then
      if sVid ~= sExisting then
        RekeyVehicleRecord(tV, sVid, sx, sy, sz, true)
      elseif sx ~= nil then
        tV.sx, tV.sy, tV.sz = sx, sy, sz
        tV.bFromSpawn = true
      end
    end
    return tV
  end
  local sVid, sx, sy, sz, bFromSpawn = VehicleKey(_tWorld, _nVeh)
  if sVid == nil then
    return nil
  end
  local tV = s.tVehicles[sVid]
  if tV == nil then
    tV = {
      sVid = sVid,
      nVehicle = _nVeh,
      sx = sx,
      sy = sy,
      sz = sz,
      bFromSpawn = bFromSpawn == true,
      tSeats = {},
      tRemotePose = nil,
      tSmoothPose = nil,
      tFriendDriver = nil,
      nFriendDriverRetryAt = nil,
      bHeadlightsOn = false,
      bHeadlightsManual = false,
      nLastUsedClock = 0,
    }
    s.tVehicles[sVid] = tV
  else
    if tV.nVehicle ~= nil and tV.nVehicle ~= _nVeh then
      s.tEntToVid[tV.nVehicle] = nil
    end
    tV.nVehicle = _nVeh
    if sx ~= nil then
      tV.sx, tV.sy, tV.sz = sx, sy, sz
    end
    if bFromSpawn then
      tV.bFromSpawn = true
    end
  end
  s.tEntToVid[_nVeh] = sVid
  s.bHasVehicle = true
  return tV
end

local IsVehicleClaimedByOther = function(_tV, _nSenderSlot)
  if _tV == nil then
    return false
  end
  if s.nLocalSeat == 1 and s.sLocalVid == _tV.sVid then
    return true
  end
  local tDriver = _tV.tSeats[1]
  if tDriver ~= nil and tDriver.peer ~= "local" and _nSenderSlot ~= nil and tDriver.peer ~= _nSenderSlot then
    return true
  end
  return false
end

local ReadVehicleLivePos = function(_tV)
  if _tV == nil then
    return nil
  end
  if _tV.nVehicle ~= nil then
    local bOk, x, y, z = pcall(function()
      local tWorld = WorldAPIs()
      if tWorld == nil or tWorld.transform == nil or tWorld.transform:HasTransform(_tV.nVehicle) ~= true then
        return nil
      end
      local tr = tWorld.transform:CalculateWorldTransform(_tV.nVehicle)
      return ReadVec3(tr and (tr.GetPos and tr:GetPos() or tr:Pos()))
    end)
    if bOk and x ~= nil then
      return x, y, z
    end
  end
  return _tV.sx, _tV.sy, _tV.sz
end

local LogVidFallbackOnce = function(_sVid, _tV, _nDist)
  if type(s.tVidFallbackLogged) ~= "table" then
    s.tVidFallbackLogged = {}
  end
  if _tV ~= nil and s.tVidFallbackLogged[_sVid] ~= _tV.sVid then
    s.tVidFallbackLogged[_sVid] = _tV.sVid
    Log(string.format("vehicle_key_fallback: vid=%s -> matched %s (dist=%.2fm)",
      tostring(_sVid), tostring(_tV.sVid), _nDist or -1))
  end
end

local LogVidMissOnce = function(_sVid, _sKind)
  if type(_sVid) ~= "string" or _sVid == "" then
    return
  end
  if type(s.tVidMissLogged) ~= "table" then
    s.tVidMissLogged = {}
  end
  local nNow = s.nClock or 0
  local nPrev = s.tVidMissLogged[_sVid]
  if nPrev ~= nil and nNow - nPrev < 5.0 then
    return
  end
  s.tVidMissLogged[_sVid] = nNow
  local tKnown = {}
  for sK in pairs(s.tVehicles or {}) do
    tKnown[#tKnown + 1] = sK
  end
  Log(string.format("vehicle_key_miss (%s): vid=%s known=[%s]",
    tostring(_sKind), tostring(_sVid), table.concat(tKnown, "; ")))
end

local ResolveVehicleByVid = function(_sVid, _nSenderSlot, _nPoseX, _nPoseY, _nPoseZ)
  EnsureMultiTables()
  if type(_sVid) == "string" and _sVid ~= "" then
    -- 1. Exact quantized VehicleSpawnPoint key match.
    if s.tVehicles[_sVid] ~= nil then
      return s.tVehicles[_sVid]
    end
    local tx, ty, tz = ParseVidCoords(_sVid)
    local bHasPose = IsFinite(_nPoseX) and IsFinite(_nPoseY) and IsFinite(_nPoseZ)
    -- 2. Tight spawn-point tolerance (<= 2.0 m) for float / rotation / terrain landing drift.
    if tx ~= nil then
      local tBestUnclaimed, nBestUnclaimedD2 = nil, c_nVidTightDist * c_nVidTightDist
      local tBestAny, nBestAnyD2 = nil, c_nVidTightDist * c_nVidTightDist
      for _, tV in pairs(s.tVehicles) do
        if tV.sx ~= nil then
          local dx, dy, dz = tV.sx - tx, tV.sy - ty, tV.sz - tz
          local d2 = dx * dx + dy * dy + dz * dz
          if d2 <= nBestAnyD2 then
            nBestAnyD2 = d2
            tBestAny = tV
          end
          if not IsVehicleClaimedByOther(tV, _nSenderSlot) and d2 <= nBestUnclaimedD2 then
            nBestUnclaimedD2 = d2
            tBestUnclaimed = tV
          end
        end
      end
      local tHit = tBestUnclaimed or tBestAny
      if tHit ~= nil then
        local nHitD2 = (tHit == tBestUnclaimed) and nBestUnclaimedD2 or nBestAnyD2
        if nHitD2 > 0.25 * 0.25 then
          LogVidFallbackOnce(_sVid, tHit, math.sqrt(nHitD2))
        end
        return tHit
      end
    end
    -- 3. If sender is already driving a vehicle within fallback range of the incoming vid or pose, keep tracking it.
    if _nSenderSlot ~= nil then
      local nMaxD2 = c_nVidFallbackMaxDist * c_nVidFallbackMaxDist
      for _, tV in pairs(s.tVehicles) do
        if tV.tSeats[1] ~= nil and tV.tSeats[1].peer == _nSenderSlot and
          not (s.nLocalSeat == 1 and s.sLocalVid == tV.sVid) then
          local nBestD2 = math.huge
          if tx ~= nil and tV.sx ~= nil then
            local dx, dy, dz = tV.sx - tx, tV.sy - ty, tV.sz - tz
            nBestD2 = math.min(nBestD2, dx * dx + dy * dy + dz * dz)
          end
          if bHasPose then
            local vx, vy, vz = ReadVehicleLivePos(tV)
            if vx ~= nil then
              local dx, dy, dz = vx - _nPoseX, vy - _nPoseY, vz - _nPoseZ
              nBestD2 = math.min(nBestD2, dx * dx + dy * dy + dz * dz)
            end
          end
          if nBestD2 <= nMaxD2 then
            LogVidFallbackOnce(_sVid, tV, math.sqrt(nBestD2))
            return tV
          end
        end
      end
    end
    -- 4. Bounded nearest-unclaimed spatial fallback (<= 15.0 m, never by raw Entity ID, multi-outpost safe).
    if tx ~= nil or bHasPose then
      local tBest, nBestD2 = nil, c_nVidFallbackMaxDist * c_nVidFallbackMaxDist
      for _, tV in pairs(s.tVehicles) do
        if not IsVehicleClaimedByOther(tV, _nSenderSlot) then
          local nCandD2 = math.huge
          if tx ~= nil and tV.sx ~= nil then
            local dx, dy, dz = tV.sx - tx, tV.sy - ty, tV.sz - tz
            nCandD2 = math.min(nCandD2, dx * dx + dy * dy + dz * dz)
          end
          if bHasPose then
            local vx, vy, vz = ReadVehicleLivePos(tV)
            if vx ~= nil then
              local dx, dy, dz = vx - _nPoseX, vy - _nPoseY, vz - _nPoseZ
              nCandD2 = math.min(nCandD2, dx * dx + dy * dy + dz * dz)
            end
          end
          if nCandD2 <= nBestD2 then
            nBestD2 = nCandD2
            tBest = tV
          end
        end
      end
      if tBest ~= nil then
        LogVidFallbackOnce(_sVid, tBest, math.sqrt(nBestD2))
        return tBest
      end
    end
    return nil
  end
  -- Backwards-safe fallback when an incoming packet omits vid (legacy fixture): match sole vehicle.
  local tOnly = nil
  for _, tV in pairs(s.tVehicles) do
    if tOnly ~= nil then
      return nil
    end
    tOnly = tV
  end
  return tOnly
end

local DestroyFriendDriver = nil -- forward declaration for pruning destroyed outposts/vehicles
local ApplyRemoteSeatClaim = nil -- forward declaration for draining pending remote seats after RefreshVehicles

local DrainPendingRemoteSeats = function()
  if type(s.tPendingRemoteSeats) ~= "table" or next(s.tPendingRemoteSeats) == nil or ApplyRemoteSeatClaim == nil then
    return
  end
  local nNow = s.nClock or 0
  for nSlot, tPend in pairs(s.tPendingRemoteSeats) do
    if nNow - (tPend.rxAt or 0) > c_nPendingSeatTTL then
      s.tPendingRemoteSeats[nSlot] = nil
    else
      local tV = ResolveVehicleByVid(tPend.vid, nSlot)
      if tV ~= nil then
        s.tPendingRemoteSeats[nSlot] = nil
        ApplyRemoteSeatClaim(nSlot, tPend.seat, tV, false)
      end
    end
  end
end

local RefreshVehicles = function(_tWorld)
  EnsureMultiTables()
  local tFound = {}
  pcall(function()
    local tWorld = _tWorld or WorldAPIs()
    if tWorld == nil then
      return
    end
    -- 1. Enumerate ALL active FirstPersonInteraction vehicle entries (multi-outpost ready)
    local fpi = tWorld.FirstPersonInteraction
    if fpi ~= nil and type(fpi.tEntities) == "table" then
      for nEnt, tInfo in pairs(fpi.tEntities) do
        if type(tInfo) == "table" and tInfo.sType == "Vehicle" then
          local nVeh = tInfo.nParentEntityID or nEnt
          if IsValidVehicleEntity(nVeh) then
            tFound[nVeh] = true
          end
        end
      end
    end
    -- 2. Fallback: Research Outpost -> VehicleSpawnPoint -> GetVehicleFromSpawnPoint
    if tWorld.research ~= nil and tWorld.research.GetResearchOutpost ~= nil and
      tWorld.vehicles ~= nil and tWorld.vehicles.GetVehicleFromSpawnPoint ~= nil and
      api.entity ~= nil and api.entity.FindEntityByName ~= nil then
      local nOutpost = tWorld.research:GetResearchOutpost()
      if nOutpost ~= nil then
        local nSpawn = api.entity.FindEntityByName("VehicleSpawnPoint", nOutpost)
        if nSpawn ~= nil then
          local nVeh = tWorld.vehicles:GetVehicleFromSpawnPoint(nSpawn)
          if IsValidVehicleEntity(nVeh) then
            tFound[nVeh] = true
          end
        end
      end
    end
    if s.nVehicle ~= nil and IsValidVehicleEntity(s.nVehicle) then
      tFound[s.nVehicle] = true
    end
    -- An outpost ghost (the player's held item or a friend's previewed placement) carries a short-lived buggy at
    -- each spot it passes; new vehicles are only taken once no change list is previewed (the next 1 s scan).
    local bPreviewing = false
    if api.undo ~= nil and api.undo.IsPreviewingChangeList ~= nil then
      local bOkPrev, bPrev = pcall(api.undo.IsPreviewingChangeList)
      bPreviewing = bOkPrev and bPrev == true
    end
    for nVeh in pairs(tFound) do
      if not bPreviewing or s.tEntToVid[nVeh] ~= nil then
        EnsureVehicleRecord(nVeh, tWorld)
      end
    end
  end)

  -- Prune destroyed vehicles cleanly (e.g. an outpost was deleted while a peer or local player was inside).
  local tPrune = {}
  for sVid, tV in pairs(s.tVehicles) do
    if not IsValidVehicleEntity(tV.nVehicle) then
      table.insert(tPrune, sVid)
    end
  end
  for _, sVid in ipairs(tPrune) do
    local tV = s.tVehicles[sVid]
    if tV ~= nil then
      if DestroyFriendDriver ~= nil then
        DestroyFriendDriver(tV, "vehicle destroyed")
      end
      for i = 1, 4 do
        local tOcc = tV.tSeats[i]
        if tOcc ~= nil and tOcc.peer ~= "local" and Presence.SetVehicleFriendOverride ~= nil then
          Presence.SetVehicleFriendOverride(nil, tOcc.peer)
        end
      end
      if tV.nVehicle ~= nil then
        s.tEntToVid[tV.nVehicle] = nil
      end
      if s.nVehicle == tV.nVehicle then
        s.nVehicle = nil
      end
      if s.sLastLocalVid == sVid then
        s.sLastLocalVid = nil
      end
      if s.sLocalVid == sVid then
        s.sLocalVid = nil
        if s.nLocalSeat ~= nil then
          s.nLocalSeat = nil
          pcall(function()
            require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {})
          end)
        end
      end
      s.tVehicles[sVid] = nil
    end
  end

  local nFirst = nil
  if s.sLocalVid ~= nil and s.tVehicles[s.sLocalVid] ~= nil then
    nFirst = s.tVehicles[s.sLocalVid].nVehicle
  elseif s.nVehicle ~= nil and IsValidVehicleEntity(s.nVehicle) then
    nFirst = s.nVehicle
  else
    for _, tV in pairs(s.tVehicles) do
      nFirst = tV.nVehicle
      break
    end
  end
  s.nVehicle = nFirst
  s.bHasVehicle = next(s.tVehicles) ~= nil
  SyncActiveVehicleAliases()
  DrainPendingRemoteSeats()
  return nFirst
end

local DiscoverVehicleEntity = function()
  return RefreshVehicles()
end

-- ---- native vehicle headlights (L) ---------------------------------------------------------------
-- Controls the buggy's built-in HeadLights/Headlight_Left & Headlight_Right Light components via api.lighting
-- (SetEnable + ClaimDisableLight / ReleaseDisableLight so manual toggle works cleanly both day and night).

local FindVehicleHeadlightEntities = function(_nVehicle)
  local tLights = {}
  if _nVehicle == nil or api.entity == nil or api.entity.FindEntityByName == nil then
    return tLights
  end
  local tSeen = {}
  local AddUnique = function(_nId)
    if _nId ~= nil and not tSeen[_nId] then
      tSeen[_nId] = true
      table.insert(tLights, _nId)
    end
  end
  pcall(function()
    local nGroup = api.entity.FindEntityByName("HeadLights", _nVehicle) or
      api.entity.FindEntityByName("Headlights", _nVehicle)
    if nGroup ~= nil then
      AddUnique(api.entity.FindEntityByName("Headlight_Left", nGroup))
      AddUnique(api.entity.FindEntityByName("Headlight_Right", nGroup))
    end
    if #tLights == 0 then
      AddUnique(api.entity.FindEntityByName("Headlight_Left", _nVehicle))
      AddUnique(api.entity.FindEntityByName("Headlight_Right", _nVehicle))
    end
    if #tLights == 0 and nGroup ~= nil then
      AddUnique(nGroup)
    end
  end)
  return tLights
end

local ReleaseHeadlightDisableClaims = function()
  if type(s.tDisabledLights) ~= "table" then
    s.tDisabledLights = {}
    return
  end
  local lighting = api.lighting
  for nLightId in pairs(s.tDisabledLights) do
    if lighting ~= nil and lighting.ReleaseDisableLight ~= nil then
      pcall(lighting.ReleaseDisableLight, nLightId)
    end
  end
  s.tDisabledLights = {}
end

local SetNativeLightState = function(_nLightId, _bOn)
  local lighting = api.lighting
  if lighting == nil or _nLightId == nil then
    return
  end
  if _bOn then
    if s.tDisabledLights[_nLightId] then
      s.tDisabledLights[_nLightId] = nil
      if lighting.ReleaseDisableLight ~= nil then
        pcall(lighting.ReleaseDisableLight, _nLightId)
      end
    end
    if lighting.SetEnable ~= nil then
      pcall(lighting.SetEnable, _nLightId, true)
    end
  else
    if not s.tDisabledLights[_nLightId] then
      s.tDisabledLights[_nLightId] = true
      if lighting.ClaimDisableLight ~= nil then
        pcall(lighting.ClaimDisableLight, _nLightId)
      end
    end
    if lighting.SetEnable ~= nil then
      pcall(lighting.SetEnable, _nLightId, false)
    end
  end
end

local ApplyHeadlights = function(_bOn, _nVehicle, _tV)
  local bNext = _bOn == true
  local nVeh = _nVehicle or (_tV and _tV.nVehicle) or DiscoverVehicleEntity()
  local tV = _tV or (nVeh ~= nil and EnsureVehicleRecord(nVeh)) or GetActiveVehicleRecord()
  if tV ~= nil then
    tV.bHeadlightsOn = bNext
    tV.bHeadlightsManual = true
  end
  if tV == nil or tV == GetActiveVehicleRecord() then
    s.bHeadlightsOn = bNext
    s.bHeadlightsManual = true
  end
  if nVeh == nil then
    return
  end
  local tLights = FindVehicleHeadlightEntities(nVeh)
  for _, nLightId in ipairs(tLights) do
    SetNativeLightState(nLightId, bNext)
  end
  Log("native headlights " .. (bNext and "ON" or "OFF") .. " (toggled " .. tostring(#tLights) .. " lights)")
end

local StepNativeHeadlights = function(_nVehicle, _tV)
  local tV = _tV or (_nVehicle ~= nil and s.tEntToVid[_nVehicle] and s.tVehicles[s.tEntToVid[_nVehicle]]) or nil
  local bManual = tV ~= nil and tV.bHeadlightsManual or s.bHeadlightsManual
  local bOn = tV ~= nil and tV.bHeadlightsOn or s.bHeadlightsOn
  if not bManual or not bOn or _nVehicle == nil then
    return
  end
  local lighting = api.lighting
  if lighting == nil or lighting.SetEnable == nil then
    return
  end
  -- Reinforce SetEnable(true) when user explicitly switched headlights ON so NightLighting doesn't turn them off in daytime.
  local tLights = FindVehicleHeadlightEntities(_nVehicle)
  for _, nLightId in ipairs(tLights) do
    pcall(lighting.SetEnable, nLightId, true)
  end
end

Vehicles.ToggleHeadlights = function(_bForceState, _bNoSend)
  local tV = GetActiveVehicleRecord()
  local bCurOn = tV ~= nil and (tV.bHeadlightsOn == true) or (s.bHeadlightsOn == true)
  -- Only the Seat 1 occupant controls the headlights; passengers keep the current state.
  if s.nLocalSeat ~= 1 then
    PlayUiSound("Staff_Invalid_Placement")
    ShowToast("Only the driver can switch the headlights", "Red")
    return bCurOn
  end
  local bNext = (_bForceState ~= nil) and (_bForceState == true) or (not bCurOn)
  local nVeh = tV ~= nil and tV.nVehicle or s.nVehicle
  ApplyHeadlights(bNext, nVeh, tV)
  local bAudio = false
  pcall(function()
    local ga = WorldAPIs() and WorldAPIs().gameaudio
    if ga ~= nil and ga.CameraTorchToggle ~= nil then
      ga:CameraTorchToggle(bNext)
      bAudio = true
    end
  end)
  if not bAudio then
    PlayUiSound("gui_click")
  end
  if not _bNoSend then
    SendVehicleEvent({op = "lights", on = bNext, vid = tV and tV.sVid or s.sLocalVid})
  end
  return bNext
end

-- ---- auto-open guest/safari/habitat gates & wide doorway/cutout pass-through ---------------------

local ExtractPortalBasis = function(_tr)
  if _tr == nil then
    return nil
  end
  local vPos = _tr.GetPos and _tr:GetPos() or (_tr.Pos and _tr:Pos())
  local gx, gy, gz = ReadVec3(vPos)
  if gx == nil then
    return nil
  end
  local fx, fz = 0, 1
  if _tr.GetF ~= nil then
    local vF = _tr:GetF()
    local vx, _, vz = ReadVec3(vF)
    if vx ~= nil then
      local nLen = math.sqrt(vx * vx + vz * vz)
      if nLen > 1e-4 then
        fx, fz = vx / nLen, vz / nLen
      end
    end
  else
    local nYaw = ExtractTransformYPR(_tr)
    fx, fz = math.sin(nYaw), math.cos(nYaw)
  end
  return gx, gy, gz, fx, fz, fz, -fx
end

local ResolveEntityResourceName = function(_tWorld, _nEnt)
  if _tWorld == nil or _nEnt == nil then
    return nil
  end
  local placement = _tWorld.placement
  local trApi = _tWorld.transform
  local nCur = _nEnt
  for _ = 1, 4 do
    if nCur == nil then
      break
    end
    if placement ~= nil and placement.GetPartResourceName ~= nil then
      local bOk, sRes = pcall(placement.GetPartResourceName, placement, nCur)
      if bOk and type(sRes) == "string" and sRes ~= "" then
        return sRes
      end
    end
    if api.entity ~= nil and api.entity.GetName ~= nil then
      local bNOk, sName = pcall(api.entity.GetName, nCur)
      if bNOk and type(sName) == "string" and sName ~= "" and sName ~= "GateModel" and sName ~= "DoorModel" then
        return sName
      end
    end
    if trApi == nil or trApi.GetParent == nil then
      break
    end
    local bP, nPar = pcall(trApi.GetParent, trApi, nCur)
    if not bP or nPar == nil or nPar == nCur then
      break
    end
    nCur = nPar
  end
  return nil
end

local ClassifyVehicleAutoGate = function(_tWorld, _nEnt)
  if _tWorld == nil or _nEnt == nil then
    return nil
  end
  if Presence.IsAquariumStaffDoorEntity ~= nil and Presence.IsAquariumStaffDoorEntity(_nEnt) then
    return nil
  end
  local nGateId = _nEnt
  local sPropName = nil
  local hb = _tWorld.habitatboundary
  if hb ~= nil and hb.GetBoundaryObjectFromEntity ~= nil then
    local bOk, bHit, oPanel, _, oProp = pcall(hb.GetBoundaryObjectFromEntity, hb, _nEnt)
    if bOk and bHit then
      if oProp == nil and oPanel ~= nil and oPanel.GetAllData ~= nil then
        local bP, dP = pcall(oPanel.GetAllData, oPanel)
        if bP and type(dP) == "table" then
          oProp = dP.oAttachedProp
        end
      end
      if oProp == nil then
        return nil
      end
      if oProp.GetAllData ~= nil then
        local bD, dProp = pcall(oProp.GetAllData, oProp)
        if bD and type(dProp) == "table" then
          nGateId = dProp.nEntityID or nGateId
          sPropName = dProp.sPropType or dProp.sAttachablePropType or dProp.sType or dProp.sPrefabName or dProp.sName
        end
      end
    end
  end
  if Presence.IsAquariumStaffDoorEntity ~= nil and Presence.IsAquariumStaffDoorEntity(nGateId) then
    return nil
  end
  if type(sPropName) ~= "string" or sPropName == "" then
    sPropName = ResolveEntityResourceName(_tWorld, nGateId) or ""
  end
  local sLow = string.lower(sPropName)
  if string.find(sLow, "aquariumentrance", 1, true) ~= nil or string.find(sLow, "small", 1, true) ~= nil then
    return nil
  end
  if string.find(sLow, "trackairlock", 1, true) ~= nil or string.find(sLow, "transportgate", 1, true) ~= nil then
    return {id = nGateId, sMgVar = "GateOpen", nHalfW = 2.50, bIsGuest = false}
  elseif string.find(sLow, "glasstunnel", 1, true) ~= nil then
    return {id = nGateId, sMgVar = "GateState", nHalfW = 1.85, bIsGuest = true}
  elseif string.find(sLow, "guestgate", 1, true) ~= nil then
    return {id = nGateId, sMgVar = "GateState", nHalfW = 1.85, bIsGuest = true}
  end
  return {id = nGateId, sMgVar = "GateState", nHalfW = 1.75, bIsGuest = false}
end

local DriveAutoGateVisual = function(_tWorld, _nGateId, _sMgVar, _bOpen)
  local attractions = _tWorld and _tWorld.attractions
  local bUsedAttractions = false
  if attractions ~= nil then
    if _bOpen and attractions.RequestHabitatGateOpen ~= nil then
      bUsedAttractions = pcall(attractions.RequestHabitatGateOpen, attractions, _nGateId)
    elseif not _bOpen and attractions.ReleaseHabitatGateOpenRequest ~= nil then
      bUsedAttractions = pcall(attractions.ReleaseHabitatGateOpenRequest, attractions, _nGateId)
    end
  end
  -- Only drive motiongraph directly for track airlocks ("GateOpen") or if attractions API is absent;
  -- forcing "GateState"="FullOpen" on standard habitat/guest gates desyncs visuals from gate physics.
  local mg = _tWorld and _tWorld.motiongraph
  if mg ~= nil and mg.SetVariable ~= nil and (_sMgVar == "GateOpen" or not bUsedAttractions) then
    local val = (_sMgVar == "GateOpen") and (_bOpen == true) or (_bOpen and "FullOpen" or "Closed")
    pcall(mg.SetVariable, mg, _nGateId, _sMgVar or "GateState", val)
    if api.entity ~= nil and api.entity.FindEntityByName ~= nil then
      for _, sChild in ipairs({"GateModel", "DoorModel", "Model"}) do
        local bC, nChild = pcall(api.entity.FindEntityByName, sChild, _nGateId)
        if bC and nChild ~= nil then
          pcall(mg.SetVariable, mg, nChild, _sMgVar or "GateState", val)
        end
      end
    end
  end
end

-- Pure helper (exported for offline tests): returns true only when the vehicle is approaching / facing
-- the door entrance (perpendicular to the wall & aimed toward the doorway), NOT when driving past parallel.
Vehicles.ShouldAutoOpenDoor = function(_tVeh, _tDoor, _bCurrentlyOpen)
  if type(_tVeh) ~= "table" or type(_tDoor) ~= "table" then
    return false
  end
  local vx, vy, vz = _tVeh.x, _tVeh.y, _tVeh.z
  local gx, gy, gz = _tDoor.gx, _tDoor.gy, _tDoor.gz
  if not (IsFinite(vx) and IsFinite(vy) and IsFinite(vz) and IsFinite(gx) and IsFinite(gy) and IsFinite(gz)) then
    return false
  end
  local nHalfW = _tDoor.nHalfW or 1.50
  local gfx, gfz = _tDoor.fx or 0, _tDoor.fz or 1
  local grx, grz = _tDoor.rx or gfz, _tDoor.rz or (-gfx)
  local dx, dz = vx - gx, vz - gz
  local nPerp = math.abs(dx * gfx + dz * gfz)
  local nLat = math.abs(dx * grx + dz * grz)

  if _bCurrentlyOpen then
    -- Hysteresis: keep open while passing through until well clear.
    return math.abs(vy - gy) <= 3.0 and nPerp <= c_nAutoGateCloseDist and nLat <= (nHalfW + 3.0)
  end

  if math.abs(vy - gy) > 2.5 or nPerp > c_nAutoGateOpenDist or nLat > (nHalfW + 1.0) then
    return false
  end
  local vfx, vfz = _tVeh.fx or 0, _tVeh.fz or 1
  -- Anti-parallel check: vehicle heading must align with the doorway's through-axis, not parallel to the wall.
  local nAxisDot = math.abs(vfx * gfx + vfz * gfz)
  if nAxisDot < 0.55 then
    return false
  end
  -- Already right in the doorway threshold.
  if nPerp <= 1.6 then
    return true
  end
  -- Facing toward the entrance (or reversing toward it).
  local nDist = math.sqrt(dx * dx + dz * dz)
  if nDist < 1e-4 then
    return true
  end
  local nToDot = (vfx * (-dx) + vfz * (-dz)) / nDist
  if nToDot >= 0.50 then
    return true
  end
  if (_tVeh.spd or 0) < -0.3 and (-nToDot) >= 0.50 then
    return true
  end
  return false
end

-- Pure helper (exported for offline tests): true when vehicle is centered in an open wide doorway or cutout corridor.
Vehicles.IsVehicleInPortalCorridor = function(_tVeh, _tPortal)
  if type(_tVeh) ~= "table" or type(_tPortal) ~= "table" then
    return false
  end
  local nHalfW = _tPortal.nHalfW or 0
  if nHalfW < c_nMinPassableHalfW then
    return false
  end
  local vx, vy, vz = _tVeh.x, _tVeh.y, _tVeh.z
  local gx, gy, gz = _tPortal.gx, _tPortal.gy, _tPortal.gz
  if not (IsFinite(vx) and IsFinite(vy) and IsFinite(vz) and IsFinite(gx) and IsFinite(gy) and IsFinite(gz)) then
    return false
  end
  if math.abs(vy - gy) > 2.5 then
    return false
  end
  local dx, dz = vx - gx, vz - gz
  if _tPortal.bRadial then
    local nR = nHalfW + c_nPortalPassLatPad
    return (dx * dx + dz * dz) <= (nR * nR)
  end
  local fx, fz = _tPortal.fx or 0, _tPortal.fz or 1
  local rx, rz = _tPortal.rx or fz, _tPortal.rz or (-fx)
  local nPerp = math.abs(dx * fx + dz * fz)
  local nLat = math.abs(dx * rx + dz * rz)
  return nPerp <= c_nPortalPassPerp and nLat <= (nHalfW + c_nPortalPassLatPad)
end

local RestoreVehicleIgnoredCollisions = function(_nVehicle)
  if s.bVehPortalGhost and s.nVehPhysEnt ~= nil then
    local p = api.physics
    if p ~= nil and p.SetCollisionEnabled ~= nil then
      pcall(p.SetCollisionEnabled, s.nVehPhysEnt, true)
    end
  end
  s.bVehPortalGhost = false
  if _nVehicle == nil or _nVehicle == s.nVehPhysFor then
    s.nVehPhysEnt = nil
    s.nVehPhysFor = nil
  end
end

local ReleaseAutoGate = function(_sReason)
  if s.tAutoOpenGate == nil then
    return
  end
  local tG = s.tAutoOpenGate
  s.tAutoOpenGate = nil
  pcall(function()
    local tWorld = WorldAPIs()
    DriveAutoGateVisual(tWorld, tG.id, tG.sMgVar, false)
    if (Bridge.IsPeerConnected() or Bridge.IsLoopback()) and IsFinite(tG.gx) then
      Bridge.SendPacket(c_nVehicleEventPacket, nil, {
        k = "action", op = "gate", open = false,
        x = math.floor(tG.gx * 100 + 0.5), y = math.floor(tG.gy * 100 + 0.5), z = math.floor(tG.gz * 100 + 0.5),
      })
    end
    if _sReason ~= nil then
      Log("released gate id=" .. tostring(tG.id) .. " (" .. tostring(_sReason) .. ")")
    end
  end)
end

local StepAutoGates = function(_nVehicle)
  if s.nLocalSeat ~= 1 or _nVehicle == nil then
    ReleaseAutoGate()
    return
  end
  pcall(function()
    local tWorld = WorldAPIs()
    local trApi = tWorld and tWorld.transform
    if trApi == nil then
      return
    end
    local trVeh = trApi:CalculateWorldTransform(_nVehicle)
    local vx, vy, vz, vfx, vfz = ExtractPortalBasis(trVeh)
    if vx == nil then
      return
    end
    local nSpd = (tWorld.vehicles and tWorld.vehicles.GetVehicleSpeed and tWorld.vehicles:GetVehicleSpeed(_nVehicle)) or 0
    local tVeh = {x = vx, y = vy, z = vz, fx = vfx, fz = vfz, spd = nSpd}

    -- Keep currently auto-opened gate open until vehicle clears its corridor.
    -- Periodically renew the attractions gate-open request (release + re-request to keep refcount balanced)
    -- so creeping slowly or waiting in front of the door never lets the gate's physics blocker re-engage.
    if s.tAutoOpenGate ~= nil then
      if Vehicles.ShouldAutoOpenDoor(tVeh, s.tAutoOpenGate, true) then
        local nNow = s.nClock or 0
        if (nNow - (s.tAutoOpenGate.nRenewAt or 0)) >= 3.0 then
          s.tAutoOpenGate.nRenewAt = nNow
          local attractions = tWorld and tWorld.attractions
          if attractions ~= nil and attractions.RequestHabitatGateOpen ~= nil then
            if attractions.ReleaseHabitatGateOpenRequest ~= nil then
              pcall(attractions.ReleaseHabitatGateOpenRequest, attractions, s.tAutoOpenGate.id)
            end
            pcall(attractions.RequestHabitatGateOpen, attractions, s.tAutoOpenGate.id)
          end
        end
        return
      end
      local g = s.tAutoOpenGate
      local dx, dz = vx - (g.gx or 0), vz - (g.gz or 0)
      local nPerp = math.abs(dx * (g.fx or 0) + dz * (g.fz or 1))
      local nLat = math.abs(dx * (g.rx or 1) + dz * (g.rz or 0))
      ReleaseAutoGate(string.format("cleared perp=%.2f lat=%.2f dy=%.2f", nPerp, nLat, math.abs(vy - (g.gy or 0))))
    end

    local tCandidates = {}
    local tSeen = {}
    local AddCandidate = function(_nEnt)
      if _nEnt == nil or tSeen[_nEnt] then
        return
      end
      local tInfo = ClassifyVehicleAutoGate(tWorld, _nEnt)
      if tInfo == nil or tSeen[tInfo.id] then
        return
      end
      tSeen[_nEnt] = true
      tSeen[tInfo.id] = true
      local trG = trApi:CalculateWorldTransform(tInfo.id)
      local gx, gy, gz, gfx, gfz, grx, grz = ExtractPortalBasis(trG)
      if gx ~= nil then
        tInfo.gx, tInfo.gy, tInfo.gz = gx, gy, gz
        tInfo.fx, tInfo.fz, tInfo.rx, tInfo.rz = gfx, gfz, grx, grz
        table.insert(tCandidates, tInfo)
      end
    end

    -- 1. Spatial Flag_HabitatBoundary query catches GuestGate, GlassTunnelGate, TrackAirlock, TransportGate, etc.
    local sp = tWorld.spatial
    if sp ~= nil and sp.SphereQuery ~= nil and sp.Flag_HabitatBoundary ~= nil then
      local bQ, tHits = pcall(sp.SphereQuery, sp, Vector3:new(vx, vy + 1.0, vz), c_nAutoGateOpenDist + 2.0,
        sp.Flag_HabitatBoundary, 0, 32)
      if bQ and type(tHits) == "table" then
        for _, nEnt in ipairs(tHits) do
          AddCandidate(nEnt)
        end
      end
    end

    -- 2. Vanilla FirstPersonInteraction HabitatGate entries.
    local fpi = tWorld.FirstPersonInteraction
    if fpi ~= nil and type(fpi.tEntities) == "table" then
      for nEnt, tInfo in pairs(fpi.tEntities) do
        if type(tInfo) == "table" and tInfo.sType == "HabitatGate" then
          AddCandidate(tInfo.nParentEntityID or nEnt)
        end
      end
    end

    local tBest, nBestD2 = nil, math.huge
    for _, tDoor in ipairs(tCandidates) do
      if Vehicles.ShouldAutoOpenDoor(tVeh, tDoor, false) then
        local d2 = (tDoor.gx - vx) ^ 2 + (tDoor.gz - vz) ^ 2
        if d2 < nBestD2 then
          nBestD2 = d2
          tBest = tDoor
        end
      end
    end

    if tBest ~= nil then
      tBest.nRenewAt = s.nClock or 0
      s.tAutoOpenGate = tBest
      DriveAutoGateVisual(tWorld, tBest.id, tBest.sMgVar, true)
      if Bridge.IsPeerConnected() or Bridge.IsLoopback() then
        Bridge.SendPacket(c_nVehicleEventPacket, nil, {
          k = "action", op = "gate", open = true,
          x = math.floor(tBest.gx * 100 + 0.5),
          y = math.floor(tBest.gy * 100 + 0.5),
          z = math.floor(tBest.gz * 100 + 0.5),
        })
      end
      Log(string.format("auto-opened %s (id=%s pos=(%.1f,%.1f) f=(%.2f,%.2f) halfW=%.2f)",
        tBest.bIsGuest and "guest door" or "habitat gate", tostring(tBest.id),
        tBest.gx or 0, tBest.gz or 0, tBest.fx or 0, tBest.fz or 1, tBest.nHalfW or 0))
    end
  end)
end

-- Guests and staff carry a "Character" physics body (no api.physics.Flag_*; GetFlagValueFromName("Character") = 8) that
-- stops the car dead and throws it back; vanilla's look-ahead braked before reaching them, which vehicle_patch.cpp
-- skips. SetCollisionEnabled on such a body crashes the game (PlanetZoo2.exe+0x12ee03fe, 2026-12-04), so the car's own
-- chassis ghosts instead, only while one is near and the swept path holds nothing solid (walls, scenery, rails, the
-- park border, other cars), so it never drives through those.
local c_nNpcGhostRadius = 4.5 -- metres around the car centre (bumpers ~2 m out)
local c_nNpcSweepRadius = 1.2 -- car half-width ~0.9 m + margin
local c_nNpcSweepBack = 3.0   -- metres behind the centre
local c_nNpcSweepAhead = 3.0  -- metres ahead of the centre, plus c_nNpcSweepPerSpd seconds of travel
local c_nNpcSweepPerSpd = 0.15
local c_tNpcSolidFlags = {"Flag_Building", "Flag_Scenery", "Flag_NonStaticScenery", "Flag_Prop", "Flag_HabitatBoundary",
  "Flag_Tree_trunk", "Flag_Facility", "Flag_Ride", "Flag_Car_OffTrack", "Flag_Exhibit", "Flag_StaticEnrichment",
  "Flag_Enrichment"}

local c_nNpcRailSolidDist = 2.5 -- never ghost chassis when a path railing is within 2.5 m of the car centre

local IsNpcPassThrough = function(_p, _nPhys, _vx, _vy, _vz, _fx, _fz, _nSpd)
  s.nCharacterFlag = s.nCharacterFlag or _p.GetFlagValueFromName("Character")
  local tNpc = _p.IntersectSphere(_nPhys, Vector3:new(_vx, _vy + 0.9, _vz), c_nNpcGhostRadius, s.nCharacterFlag)
  if type(tNpc) ~= "table" or next(tNpc) == nil then
    return false
  end
  -- Keep chassis solid whenever a path railing is alongside/near the car so steering or drifting near guests on a
  -- fenced path never lets the vehicle clip through the railing.
  if type(s.tRailPos) == "table" then
    local nR2 = c_nNpcRailSolidDist * c_nNpcRailSolidDist
    for _, rp in pairs(s.tRailPos) do
      local rdx, rdz = rp.x - _vx, rp.z - _vz
      if rdx * rdx + rdz * rdz <= nR2 and math.abs(rp.y - _vy) <= 2.0 then
        return false
      end
    end
  end
  if s.nNpcSolidFlags == nil then
    local n = 0
    for _, k in ipairs(c_tNpcSolidFlags) do
      n = n | (_p[k] or 0)
    end
    s.nNpcSolidFlags = n
  end
  local nAhead = c_nNpcSweepAhead + math.max(_nSpd or 0, 0) * c_nNpcSweepPerSpd
  local tHits = _p.SphereSweep(_nPhys, Vector3:new(_vx - _fx * c_nNpcSweepBack, _vy + 0.8, _vz - _fz * c_nNpcSweepBack),
    Vector3:new(_vx + _fx * nAhead, _vy + 0.8, _vz + _fz * nAhead), c_nNpcSweepRadius, s.nNpcSolidFlags, 8)
  for _, h in ipairs(type(tHits) == "table" and tHits or {}) do
    local nEnt = type(h) == "table" and (h.nEntityID or h.entityID) or h
    if nEnt ~= s.nVehPhysEnt then
      return false
    end
  end
  return true
end
Vehicles.IsNpcPassThrough = IsNpcPassThrough

-- Allows the driving vehicle to pass cleanly through opened large doors / guest doors and wide entrance
-- cutouts on habitat walls by temporarily disabling collision on the vehicle's own chassis physics body
-- (wheels still support the buggy on terrain via Flag_Landscape raycasts!) strictly while aligned inside
-- the opening corridor, and restoring it immediately once cleared. Closed doors, solid side walls, and
-- animal habitat containment remain 100% solid.
local StepVehiclePortalPassThrough = function(_nVehicle)
  if s.nLocalSeat ~= 1 or _nVehicle == nil then
    RestoreVehicleIgnoredCollisions(_nVehicle)
    return
  end
  local p = api.physics
  if p == nil or p.SetCollisionEnabled == nil then
    return
  end
  pcall(function()
    local tWorld = WorldAPIs()
    local trApi = tWorld and tWorld.transform
    if trApi == nil then
      return
    end
    local trVeh = trApi:CalculateWorldTransform(_nVehicle)
    local vx, vy, vz, vfx, vfz = ExtractPortalBasis(trVeh)
    if vx == nil then
      return
    end
    -- Resolve and cache the vehicle's own Flag_Car_OffTrack physics body while collision is enabled.
    if s.nVehPhysFor ~= _nVehicle then
      RestoreVehicleIgnoredCollisions(s.nVehPhysFor)
      s.nVehPhysFor = _nVehicle
      s.nVehPhysEnt = nil
    end
    if s.nVehPhysEnt == nil and not s.bVehPortalGhost and p.SphereSweep ~= nil then
      local nPhys = api.entity ~= nil and api.entity.FindEntityByName ~= nil and
        api.entity.FindEntityByName("MainPhysicsWorld") or nil
      local nCarFlag = p.Flag_Car_OffTrack or 0
      if nPhys ~= nil and nCarFlag ~= 0 then
        local bV, tVHits = pcall(p.SphereSweep, nPhys,
          Vector3:new(vx, vy + 4.5, vz), Vector3:new(vx, vy + 0.1, vz), 0.35, nCarFlag, 4)
        if bV and type(tVHits) == "table" and #tVHits > 0 and type(tVHits[1]) == "table" then
          s.nVehPhysEnt = tVHits[1].nEntityID or tVHits[1].entityID
        end
      end
    end

    local tVeh = {x = vx, y = vy, z = vz, fx = vfx, fz = vfz}
    local bInPortal = false

    -- 1. Auto-opened gate/guest door.
    if s.tAutoOpenGate ~= nil and Vehicles.IsVehicleInPortalCorridor(tVeh, s.tAutoOpenGate) then
      bInPortal = true
    end

    -- 2. Manually opened large doors / guest gates registered in Presence.
    if not bInPortal then
      local tOpenPortals = Presence.GetOpenPortals and Presence.GetOpenPortals() or nil
      if type(tOpenPortals) == "table" then
        for _, tP in pairs(tOpenPortals) do
          if Vehicles.IsVehicleInPortalCorridor(tVeh, tP) then
            bInPortal = true
            break
          end
        end
      end
    end

    -- 3. Wide entrance cutouts / archways / door frames on or near habitat walls (not blocked by a closed door).
    if not bInPortal then
      local sp = tWorld.spatial
      if sp ~= nil and sp.SphereQuery ~= nil and Presence.ClassifyCutoutResource ~= nil then
        local nFlags = (sp.Flag_Scenery or 0) | (sp.Flag_NonStaticScenery or 0) | (sp.Flag_Facility or 0)
        if nFlags ~= 0 then
          local bQ, tHits = pcall(sp.SphereQuery, sp, Vector3:new(vx, vy + 1.0, vz), 6.5, nFlags, 0, 24)
          if bQ and type(tHits) == "table" then
            for _, nEnt in ipairs(tHits) do
              local sName = ResolveEntityResourceName(tWorld, nEnt)
              local tDim = Presence.ClassifyCutoutResource(sName)
              if tDim ~= nil and (tDim.nHalfW or 0) >= c_nMinPassableHalfW then
                local trC = trApi:CalculateWorldTransform(nEnt)
                local gx, gy, gz, fx, fz, rx, rz = ExtractPortalBasis(trC)
                if gx ~= nil and not (Presence.HasClosedDoorAt ~= nil and Presence.HasClosedDoorAt(gx, gy, gz)) then
                  local tCut = {
                    gx = gx, gy = gy, gz = gz,
                    fx = fx, fz = fz, rx = rx, rz = rz,
                    nHalfW = tDim.nHalfW, nHalfDepth = tDim.nHalfDepth,
                  }
                  if Vehicles.IsVehicleInPortalCorridor(tVeh, tCut) then
                    bInPortal = true
                    break
                  end
                end
              end
            end
          end
        end
      end
    end

    -- 4. A guest or staff member near the car, with nothing solid in its path.
    if not bInPortal and s.nVehPhysEnt ~= nil then
      local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
      local nSpd = tWorld.vehicles ~= nil and tWorld.vehicles.GetVehicleSpeed ~= nil and
        tWorld.vehicles:GetVehicleSpeed(_nVehicle) or 0
      bInPortal = nPhys ~= nil and IsNpcPassThrough(p, nPhys, vx, vy, vz, vfx, vfz, nSpd)
    end

    if s.nVehPhysEnt ~= nil then
      if bInPortal then
        -- Re-assert every frame while inside an open portal corridor so engine physics/vehicle ticks
        -- cannot silently restore collision when creeping slowly or waiting in front of an open door.
        pcall(p.SetCollisionEnabled, s.nVehPhysEnt, false)
      end
      if bInPortal ~= s.bVehPortalGhost then
        s.bVehPortalGhost = bInPortal
        if not bInPortal then
          pcall(p.SetCollisionEnabled, s.nVehPhysEnt, true)
        end
        Log("portal pass-through chassis collision " .. (bInPortal and "DISABLED" or "RESTORED") ..
          " (vehPhys=" .. tostring(s.nVehPhysEnt) .. ")")
      end
    end
  end)
end

-- Path railings have no physics collider, and the car's physics body ignores transform writes (SetPosition made it
-- jump back and forth, 2026-11-30). While we drive, short invisible kinematic capsules (components copied from vanilla
-- firstpersoncollider.lua, class "Building" like walls) stand along the closed railing edges around the car, so the
-- engine stops it natively. They exist only for the local driver and are destroyed when driving ends.
local c_sRailPrefab = "PZ2CoopRailCollider"
local c_nRailRange = 16.0     -- metres around the car (13.4 m/s top speed, refreshed every c_nRailRefresh)
local c_nRailRefresh = 0.25
local c_tRailHeights = {0.45, 0.90} -- capsule centres above the deck

local c_nRailOpenTTL = 2.0    -- clear cached open joins so live path edits while driving get colliders

local DestroyRailColliders = function()
  for _, t in pairs(s.tRailBodies or {}) do
    for _, nId in ipairs(t) do
      pcall(api.entity.DestroyEntity, nId)
    end
  end
  s.tRailBodies = nil
  s.tRailPos = nil
  s.tRailOpen = nil
  s.nRailOpenAge = nil
  s.nRailTimer = nil
end

local SpawnRailCollider = function(_p)
  if s.oRailPrefab == nil then
    s.oRailPrefab = api.entity.CompilePrefab({Components = {
      Transform = {},
      PhysicsCapsuleShape = {Length = 0.9, Radius = 0.15}, -- long axis = local Z, round caps add 0.15 per end
      PhysicsRigidBody = {
        ClassificationName = "Building", CollisionCallbackEnabled = false, CollisionEnabled = true,
        DesiredSolverSubStepHz = 58, EstimateKinematicVelocity = true, Mass = 15, MaxAngularSpeed = -1,
        MaxLinearSpeed = -1, MinKinematicMoveDistance = 0, PhysicsShapeEntity = ".", PhysicsShapeType = "Capsule",
        PhysicsWorldEntity = "/MainPhysicsWorld", ShapeOffset = Vector3:new(0, 0, 0),
        ShapeRotationOffset = Vector3:new(0, 0, 0), SpatialEnabled = true, StartEnabled = true,
        StartKinematicallyDriven = true, SurfaceName = "Default",
      },
    }}, c_sRailPrefab)
  end
  local tIds = {}
  for _, nH in ipairs(c_tRailHeights) do
    local nId = api.entity.InstantiatePrefab(c_sRailPrefab, c_sRailPrefab, api.entity.CreateRequestCompletionToken(),
      TransformQ.FromOrPos(Quaternion.FromYawPitchRoll(Vector3:new(_p.yaw, 0, 0)), Vector3:new(_p.x, _p.y + nH, _p.z)))
    if nId ~= nil then
      tIds[#tIds + 1] = nId
    end
  end
  return tIds
end

-- The park border has no collider once vehicle_patch.cpp skips the CarPhysics keep-out check (free roam), and the
-- terrain ends ~11 m past it, so the car drove off the map. The same capsules line the border near the car.
local c_nBorderStep = 1.0 -- metres between border capsules (each 1.2 m long)
local AddParkBorderPieces = function(_vx, _vz, _tPieces)
  local tWorld = WorldAPIs()
  local vC, vH = tWorld.park:GetParkBoundary()
  local cx, cz, hx, hz = vC:GetX(), vC:GetZ(), vH:GetX(), vH:GetZ()
  local nTerrain = tWorld.CameraModeManager:GetVoxelTerrainID()
  -- {key, fixed coordinate, edge runs along z (constant x)?, along-edge min, along-edge max}
  for _, e in ipairs({
    {"x+", cx + hx, true, cz - hz, cz + hz}, {"x-", cx - hx, true, cz - hz, cz + hz},
    {"z+", cz + hz, false, cx - hx, cx + hx}, {"z-", cz - hz, false, cx - hx, cx + hx},
  }) do
    local bAlongZ = e[3]
    if math.abs((bAlongZ and _vx or _vz) - e[2]) <= c_nRailRange then
      local nAlong = bAlongZ and _vz or _vx
      for i = math.ceil((nAlong - c_nRailRange) / c_nBorderStep), math.floor((nAlong + c_nRailRange) / c_nBorderStep) do
        local t = i * c_nBorderStep
        if t >= e[4] and t <= e[5] then
          local x, z = bAlongZ and e[2] or t, bAlongZ and t or e[2]
          local nDist = tWorld.voxelterrain:RayCast(nTerrain, Vector3:new(x, 500, z), Vector3:new(0, -1, 0), 1000)
          if type(nDist) == "number" then
            _tPieces["border|" .. e[1] .. "|" .. i] = {x = x, y = 500 - nDist, z = z, yaw = bAlongZ and 0 or math.pi * 0.5}
          end
        end
      end
    end
  end
end

local StepRailColliders = function(_nDt)
  local nVeh = (s.tDriveModeSelf ~= nil and s.tDriveModeSelf.nVehicle) or s.nVehicle
  if s.nLocalSeat ~= 1 or nVeh == nil or Presence.GetClosedRailingPieces == nil then
    if s.tRailBodies ~= nil then
      DestroyRailColliders()
    end
    return
  end
  s.nRailTimer = (s.nRailTimer or 0) - _nDt
  if s.nRailTimer > 0 then
    return
  end
  s.nRailTimer = c_nRailRefresh
  s.nRailOpenAge = (s.nRailOpenAge or 0) + c_nRailRefresh
  if s.nRailOpenAge >= c_nRailOpenTTL then
    s.nRailOpenAge = 0
    s.tRailOpen = {}
  end
  local bOk, sErr = pcall(function()
    local vx, vy, vz, fx, fz = ExtractPortalBasis(WorldAPIs().transform:CalculateWorldTransform(nVeh))
    if vx == nil then
      return
    end
    s.tRailBodies = s.tRailBodies or {}
    s.tRailPos = s.tRailPos or {}
    s.tRailOpen = s.tRailOpen or {}
    local tPieces = Presence.GetClosedRailingPieces(vx, vy, vz, c_nRailRange, s.tRailOpen)
    -- Keep border colliders isolated so a park-boundary query error can never prevent path railing colliders.
    pcall(AddParkBorderPieces, vx, vz, tPieces)
    for sKey, t in pairs(s.tRailBodies) do
      if tPieces[sKey] == nil then
        for _, nId in ipairs(t) do
          pcall(api.entity.DestroyEntity, nId)
        end
        s.tRailBodies[sKey] = nil
        s.tRailPos[sKey] = nil
      end
    end
    for sKey, p in pairs(tPieces) do
      if s.tRailBodies[sKey] == nil then
        -- Never spawn inside the chassis (the engine would throw the car out); retried once it has moved off.
        local dx, dz = p.x - vx, p.z - vz
        local nFwd, nLat = dx * fx + dz * fz, dx * fz - dz * fx
        if math.abs(nFwd) > 2.2 or math.abs(nLat) > 1.15 then
          s.tRailBodies[sKey] = SpawnRailCollider(p)
          if string.sub(sKey, 1, 7) ~= "border|" then
            s.tRailPos[sKey] = {x = p.x, y = p.y, z = p.z}
          end
        end
      end
    end
  end)
  if not bOk and not s.bRailErrLogged then
    s.bRailErrLogged = true
    Log("railing colliders failed: " .. tostring(sErr))
  end
end

-- ---- closest-seat proximity prompt provider (called from Presence FPI wrap) ----------------------

Vehicles.FindClosestSeatPrompt = function(_nVehicle, _px, _py, _pz)
  if _nVehicle == nil or _px == nil then
    return nil
  end
  local bOk, tPrompt = pcall(function()
    local tWorld = WorldAPIs()
    local trApi = tWorld and tWorld.transform
    if trApi == nil then
      return nil
    end
    local trVeh = trApi:CalculateWorldTransform(_nVehicle)
    if trVeh == nil then
      return nil
    end
    local tOffsets = GetSeatOffsetsForVehicle(_nVehicle)
    local tDoors = {}
    for i = 1, 4 do
      local d = tOffsets[i].door
      local wx, wy, wz, vPos = LocalToWorldPoint(trVeh, d.x, d.y, d.z)
      if wx ~= nil then
        tDoors[i] = {x = wx, y = wy, z = wz, vPos = vPos}
      end
    end
    local tV = EnsureVehicleRecord(_nVehicle, tWorld)
    local tSeats = tV ~= nil and tV.tSeats or s.tSeats
    local tRes = Vehicles.PickClosestSeat(tDoors, _px, _py, _pz, tSeats, "local")
    if tRes ~= nil then
      tRes.nVehicle = _nVehicle
      tRes.sVid = tV and tV.sVid or nil
      tRes.vPos = Vector3:new(tRes.x, tRes.y, tRes.z)
    end
    return tRes
  end)
  if bOk and tPrompt ~= nil then
    if s.nLocalSeat == nil then
      s.nVehicle = _nVehicle
    end
    s.bHasVehicle = true
    s.tHoveredPrompt = tPrompt
    return tPrompt
  end
  s.tHoveredPrompt = nil
  return nil
end

-- ---- seat override pose updates (own passenger & remote friend occupant) -------------------------

-- Samples live def_c_neck1_joint local height once own passenger avatar is playing $OnRideSitIdle so seat Y/Z
-- self-calibrates for any avatar group (AF/AM/TF/TM) directly against the buggy's FirstPersonCamera height.
local SampleOwnSitNeckOffset = function()
  if Avatar.GetLocalNeckPivot == nil or Presence.GetOwnBody == nil then
    return
  end
  local tBody = Presence.GetOwnBody()
  if tBody == nil or tBody.nAvatar == nil or tBody.tAnim == nil or not tBody.tAnim.bAnimated then
    return
  end
  if tBody.tAnim.sOverrideSuffix ~= c_sSitClip or (tBody.tAnim.nClock or 0) < 0.25 then
    return
  end
  if type(tBody.tAnim.sClip) ~= "string" or string.sub(tBody.tAnim.sClip, -#c_sSitClip) ~= c_sSitClip then
    return
  end
  local _, ny, nz, bLive = Avatar.GetLocalNeckPivot(tBody.tAnim, tBody.nAvatar)
  if not bLive or not IsFinite(ny) or ny < 0.15 or ny > 1.25 then
    return
  end
  local sGrp = tBody.tAnim.sGroup or "AM"
  local bUpdate = s.tLiveSitNeck == nil or s.tLiveSitNeck.group ~= sGrp or
    math.abs(s.tLiveSitNeck.y - ny) > 0.015 or math.abs(s.tLiveSitNeck.z - (nz or 0)) > 0.015
  if bUpdate then
    s.tLiveSitNeck = {y = ny, z = nz or 0, group = sGrp}
    if not s.bNeckCalibLogged then
      s.bNeckCalibLogged = true
      Log(string.format("live %s sit neck=(y=%.3f, z=%.3f) calibrated against FirstPersonCamera",
        tostring(sGrp), ny, nz or 0))
    end
  end
end

local SyncOwnPassengerAvatar = function(_nVehicle)
  if Presence.SetVehicleOwnOverride == nil then
    return
  end
  if s.nLocalSeat == nil or s.nLocalSeat == 1 or _nVehicle == nil then
    Presence.SetVehicleOwnOverride(nil)
    return
  end
  SampleOwnSitNeckOffset()
  pcall(function()
    local tWorld = WorldAPIs()
    local trVeh = tWorld and tWorld.transform and tWorld.transform:CalculateWorldTransform(_nVehicle)
    if trVeh == nil then
      return
    end
    local tOffsets = GetSeatOffsetsForVehicle(_nVehicle)
    local tOff = tOffsets[s.nLocalSeat]
    if tOff == nil then
      return
    end
    local tLoc = tOff.passSeat or tOff.seat
    local sx, sy, sz = LocalToWorldPoint(trVeh, tLoc.x, tLoc.y, tLoc.z)
    if sx == nil then
      return
    end
    local nVehYaw, nVehPitch, nVehRoll = ExtractTransformYPR(trVeh)
    local nCamYaw, nCamPitch = nVehYaw, 0
    if tWorld.CameraModeManager ~= nil and tWorld.CameraModeManager.GetPosYPRZoom ~= nil then
      local _, vYpr = tWorld.CameraModeManager:GetPosYPRZoom()
      local cy, cp = ReadVec3(vYpr)
      if cy ~= nil then
        nCamYaw, nCamPitch = cy, cp or 0
      end
    end
    Presence.SetVehicleOwnOverride({
      nVehicle = _nVehicle,
      lx = tLoc.x, ly = tLoc.y, lz = tLoc.z,
      x = sx, y = sy, z = sz,
      yaw = nVehYaw, pitch = nVehPitch, roll = nVehRoll,
      camYaw = nCamYaw, camPitch = nCamPitch,
      seat = s.nLocalSeat,
      clip = c_sSitClip,
      bHidden = false,
      bHeadHidden = not s.bThirdPerson,
    })
  end)
end

local SyncOneFriendVehicleAvatar = function(_tV, _nVehicle, _nSlot, nFriendSeat)
  pcall(function()
    local tWorld = WorldAPIs()
    local trVeh = tWorld and tWorld.transform and tWorld.transform:CalculateWorldTransform(_nVehicle)
    if trVeh == nil then
      return
    end
    local tOffsets = GetSeatOffsetsForVehicle(_nVehicle)
    local tOff = tOffsets[nFriendSeat]
    if tOff == nil then
      return
    end
    local tLoc = tOff.passSeat or tOff.seat
    local sx, sy, sz = LocalToWorldPoint(trVeh, tLoc.x, tLoc.y, tLoc.z)
    if sx == nil then
      return
    end
    local nVehYaw, nVehPitch, nVehRoll = ExtractTransformYPR(trVeh)
    -- VEH-06: look up THIS vehicle's per-vehicle driver rig (never rely solely on legacy single-vehicle s.tFriendDriver)
    -- and suppress Presence's tFriendBody whenever SeatDriver's rig owns this seat (both while building and once ready).
    local tFD = (_tV ~= nil and _tV.tFriendDriver) or s.tFriendDriver
    local bRigOwned = nFriendSeat == 1 and tFD ~= nil and tFD.nVehicle == _nVehicle and
      (tFD.nAvatar ~= nil or tFD.co ~= nil)
    Presence.SetVehicleFriendOverride({
      nVehicle = _nVehicle,
      lx = tLoc.x, ly = tLoc.y, lz = tLoc.z,
      x = sx, y = sy, z = sz,
      yaw = nVehYaw, pitch = nVehPitch, roll = nVehRoll,
      seat = nFriendSeat,
      clip = c_sSitClip,
      bHidden = bRigOwned,
    }, _nSlot)
  end)
end

local SyncFriendVehicleAvatar = function(_nVehicle)
  if Presence.SetVehicleFriendOverride == nil then
    return
  end
  EnsureMultiTables()
  local tSeated = {}
  local bHadAnyVehicle = false
  for _, tV in pairs(s.tVehicles) do
    bHadAnyVehicle = true
    if tV.nVehicle ~= nil then
      for i = 1, 4 do
        local tOcc = tV.tSeats[i]
        if tOcc ~= nil and tOcc.peer ~= "local" then
          tSeated[tOcc.peer] = true
          SyncOneFriendVehicleAvatar(tV, tV.nVehicle, tOcc.peer, i)
        end
      end
    end
  end
  if not bHadAnyVehicle and _nVehicle ~= nil then
    for i = 1, 4 do
      local tOcc = s.tSeats[i]
      if tOcc ~= nil and tOcc.peer ~= "local" then
        tSeated[tOcc.peer] = true
        SyncOneFriendVehicleAvatar(nil, _nVehicle, tOcc.peer, i)
      end
    end
  end
  for nSlot in pairs(s.tSeatedShown or {}) do
    if not tSeated[nSlot] then
      Presence.SetVehicleFriendOverride(nil, nSlot)
    end
  end
  s.tSeatedShown = tSeated
  if next(tSeated) ~= nil and Presence.PlaceFriendLabelInVehicle ~= nil then
    Presence.PlaceFriendLabelInVehicle()
  end
end

-- ---- seat swapping & camera transitions ----------------------------------------------------------

local StartCabinGlide = function(_nFromSeat, _nToSeat, _nVehicle)
  local tOffsets = GetSeatOffsetsForVehicle(_nVehicle)
  local tFrom = tOffsets[_nFromSeat or 1]
  local tTo = tOffsets[_nToSeat or 1]
  if tFrom == nil or tTo == nil then
    s.tCamGlide = nil
    return
  end
  s.tCamGlide = {
    fromX = tFrom.eye.x, fromY = tFrom.eye.y, fromZ = tFrom.eye.z,
    toX = tTo.eye.x,     toY = tTo.eye.y,     toZ = tTo.eye.z,
    elapsed = 0,
    dur = c_nCamGlideDur,
  }
end

local ReadOwnerAvatarForDriver = function()
  local GameDatabase = require("Database.GameDatabase")
  local StartScreenAvatar = require("StartScreen.Shared.StartScreenAvatar")
  local nPlayerKey = GameDatabase.GetPlayerKey(api.player.GetGameOwner())
  local tPlayerTable = GameDatabase.GetPlayer(nPlayerKey)
  local tSavedData = tPlayerTable and tPlayerTable:GetMainAvatarData()
  if not tSavedData then
    return nil, StartScreenAvatar
  end
  return StartScreenAvatar.AvatarVersionCheck(tSavedData.tData), StartScreenAvatar
end

local ShouldDriverKeepHairHidden = function()
  local bOk, bHide = pcall(function()
    local tAvatar = ReadOwnerAvatarForDriver()
    if tAvatar == nil or not (tAvatar.items and tAvatar.items.Hats) then
      return false
    end
    if api.multipart2 == nil or api.multipart2.GetProperties == nil or
      api.playeravatar == nil or api.playeravatar.GetHatHairForAvatarHairModel == nil then
      return false
    end
    local _, tProps = api.multipart2.GetProperties(tAvatar)
    local sHairModel = type(tProps) == "table" and tProps["Hair/ModelName"] or nil
    if type(sHairModel) == "string" and sHairModel ~= "" then
      local sHatHair = api.playeravatar.GetHatHairForAvatarHairModel(sHairModel)
      return sHatHair == ""
    end
    return false
  end)
  return bOk and bHide == true
end

-- Cobra's modelAPI:SetHidden is reference-counted (matching StartScreenEntity._SetHiddenOnModel & tHiddenEntities).
-- Never call SetHidden(id, true) or SetHidden(id, false) twice in a row for the same entity.
local SetModelHiddenTracked = function(_mApi, _nEntityId, _bHide)
  if _mApi == nil or _mApi.SetHidden == nil or _nEntityId == nil then
    return
  end
  if type(s.tDriverHiddenState) ~= "table" then
    s.tDriverHiddenState = {}
  end
  local bWant = _bHide == true
  if (s.tDriverHiddenState[_nEntityId] == true) == bWant then
    return
  end
  s.tDriverHiddenState[_nEntityId] = bWant
  pcall(_mApi.SetHidden, _mApi, _nEntityId, bWant)
end

-- Controls vanilla SeatDriver avatar visibility with full 1P body support:
--   - _bVisible = false: hides entire driver avatar (when local player is a passenger or exited vehicle).
--   - _bVisible = true, _bHeadOnlyHidden = false (3P Driver): unhides body AND head parts (respecting hat hair).
--   - _bVisible = true, _bHeadOnlyHidden = true  (1P Driver): keeps Torso & Legs visible, hides ONLY Head/Hat/Hair/Beard/Accessory!
local SetDriverAvatarState = function(_oDriveSelf, _bVisible, _bHeadOnlyHidden)
  if _oDriveSelf == nil then
    return false
  end
  local tWorld = WorldAPIs()
  local mApi = _oDriveSelf.modelAPI or (tWorld and tWorld.model)
  if mApi == nil or mApi.SetHidden == nil then
    return false
  end
  local nAvatar = _oDriveSelf.nAvatar
  if nAvatar == nil and _oDriveSelf.nVehicle ~= nil and api.entity ~= nil and api.entity.FindEntityByName ~= nil then
    pcall(function()
      local nSeatEnt = api.entity.FindEntityByName("SeatDriver", _oDriveSelf.nVehicle)
      if nSeatEnt ~= nil then
        nAvatar = api.entity.FindEntityByName("Avatar", nSeatEnt)
        if nAvatar ~= nil then
          _oDriveSelf.nAvatar = nAvatar
        end
      end
    end)
  end
  if nAvatar == nil then
    return false
  end
  local bVis = _bVisible == true
  local bHideHead = _bHeadOnlyHidden == true
  if bVis then
    -- Ensure local transform is zeroed on SeatDriver (protects against any interrupted StartScreenAvatar spawn at y=-1000).
    local trApi = _oDriveSelf.transformAPI or (tWorld and tWorld.transform)
    if trApi ~= nil and trApi.SetPosition ~= nil then
      pcall(trApi.SetPosition, trApi, nAvatar, Vector3:new(0, 0, 0))
    end
    local mgApi = _oDriveSelf.motiongraphAPI or (tWorld and tWorld.motiongraph)
    if mgApi ~= nil and mgApi.SetVariable ~= nil then
      pcall(mgApi.SetVariable, mgApi, nAvatar, "isBuggyDriver", true)
      pcall(mgApi.SetVariable, mgApi, nAvatar, "Ready", true)
    end
  end
  SetModelHiddenTracked(mApi, nAvatar, not bVis)
  if bVis and api.entity ~= nil and api.entity.FindEntityByName ~= nil then
    local bKeepHairHidden = (not bHideHead) and ShouldDriverKeepHairHidden()
    for _, sPart in ipairs(c_tDriverHeadParts) do
      local bOkP, nPartId = pcall(api.entity.FindEntityByName, sPart, nAvatar)
      if bOkP and nPartId ~= nil then
        local bPartHide = bHideHead or (sPart == "Hair" and bKeepHairHidden)
        SetModelHiddenTracked(mApi, nPartId, bPartHide)
        if sPart == "Head" then
          local bOkHat, nHatId = pcall(api.entity.FindEntityByName, "Hat", nPartId)
          if bOkHat and nHatId ~= nil then
            SetModelHiddenTracked(mApi, nHatId, bHideHead)
          end
        end
      end
    end
  end
  return true
end

-- Finds existing SeatDriver/Avatar or launches a safe resumable coroutine builder (NEVER yielding inside pcall!).
local EnsureDriverAvatar = function(_oDriveSelf)
  if _oDriveSelf == nil or _oDriveSelf.nVehicle == nil then
    return
  end
  local bHeadHide = not (_oDriveSelf.bThirdPersonCamera == true)
  if SetDriverAvatarState(_oDriveSelf, true, bHeadHide) then
    return
  end
  if s.tDriverAvatarBuild ~= nil and s.tDriverAvatarBuild.nVehicle == _oDriveSelf.nVehicle then
    return
  end
  if api.entity == nil or api.entity.FindEntityByName == nil then
    return
  end
  local bOkSeat, nSeatEnt = pcall(api.entity.FindEntityByName, "SeatDriver", _oDriveSelf.nVehicle)
  if not bOkSeat or nSeatEnt == nil then
    return
  end
  local bOkAv, tAvatar, StartScreenAvatar = pcall(ReadOwnerAvatarForDriver)
  if not bOkAv or tAvatar == nil or type(StartScreenAvatar) ~= "table" then
    return
  end
  local nVeh = _oDriveSelf.nVehicle
  local oBuild = {
    nVehicle = nVeh,
    nAge = 0,
    nAvatar = nil,
  }
  oBuild.co = coroutine.create(function()
    local oSSA = StartScreenAvatar:new()
    oSSA:Create(tAvatar, nSeatEnt, "driver", "Static")
    oBuild.nAvatar = oSSA.nAnimatedEntityID
  end)
  s.tDriverAvatarBuild = oBuild
  Log("building driver avatar asynchronously on SeatDriver")
end

local StepDriverAvatarBuild = function(_oDriveSelf, _nDt)
  local oBuild = s.tDriverAvatarBuild
  if oBuild == nil then
    return
  end
  local nDt = (type(_nDt) == "number" and _nDt > 0) and _nDt or (1 / 60)
  oBuild.nAge = (oBuild.nAge or 0) + nDt
  if oBuild.nAge >= c_nDriverAvatarTimeout then
    Log("driver avatar build timed out after " .. tostring(c_nDriverAvatarTimeout) .. " s")
    s.tDriverAvatarBuild = nil
    return
  end
  local bOk, sErr = coroutine.resume(oBuild.co)
  if not bOk then
    Log("driver avatar build error: " .. tostring(sErr))
    s.tDriverAvatarBuild = nil
    return
  end
  if coroutine.status(oBuild.co) == "dead" then
    local nCreated = oBuild.nAvatar
    s.tDriverAvatarBuild = nil
    local oSelf = _oDriveSelf or s.tDriveModeSelf
    if oSelf ~= nil and oSelf.nVehicle == oBuild.nVehicle then
      if nCreated ~= nil then
        oSelf.nAvatar = nCreated
        -- StartScreenAvatar:Create finishes with nAvatar visible (hide count 0) and Hair hidden only if hat needs it.
        s.tDriverHiddenState = s.tDriverHiddenState or {}
        s.tDriverHiddenState[nCreated] = false
        if api.entity ~= nil and api.entity.FindEntityByName ~= nil then
          local bKeepHair = ShouldDriverKeepHairHidden()
          for _, sPart in ipairs(c_tDriverHeadParts) do
            local bOkP, nPartId = pcall(api.entity.FindEntityByName, sPart, nCreated)
            if bOkP and nPartId ~= nil then
              s.tDriverHiddenState[nPartId] = (sPart == "Hair" and bKeepHair)
              if sPart == "Head" then
                local bOkHat, nHatId = pcall(api.entity.FindEntityByName, "Hat", nPartId)
                if bOkHat and nHatId ~= nil then
                  s.tDriverHiddenState[nHatId] = false
                end
              end
            end
          end
        end
      end
      local bIsDriver = s.nLocalSeat == 1
      SetDriverAvatarState(oSelf, bIsDriver, not (oSelf.bThirdPersonCamera == true))
      Log("driver avatar ready (entity " .. tostring(oSelf.nAvatar) .. ", driver=" .. tostring(bIsDriver) .. ")")
    end
  end
end

-- ---- remote driver rig: vanilla motion-graph driver avatar (isBuggyDriver + steering) for the friend in Seat 1 ----
-- The presence friend body only knows baked clips ($OnRideSitIdle), so a friend driving would sit idle with hands off the
-- wheel. The driving pose lives in the avatar motion graph, so the friend gets the same StartScreenAvatar "driver" recipe
-- vanilla uses for the local driver, built from their sanitized look under our own holder entity on SeatDriver
-- (StartScreenAvatar replaces any "Avatar" child of its parent, so the local SeatDriver avatar stays untouched).

DestroyFriendDriver = function(_tV, _sReason)
  -- Support legacy call DestroyFriendDriver("reason") or DestroyFriendDriver() -> destroys ALL friend driver rigs.
  if type(_tV) == "string" or _tV == nil then
    local sReason = type(_tV) == "string" and _tV or _sReason
    EnsureMultiTables()
    for _, tRec in pairs(s.tVehicles) do
      if tRec.tFriendDriver ~= nil then
        DestroyFriendDriver(tRec, sReason)
      end
    end
    local tFD = s.tFriendDriver
    if tFD ~= nil then
      s.tFriendDriver = nil
      if tFD.nHolder ~= nil then
        Trace("friend driver rig destroy ent=%s", tostring(tFD.nHolder))
        pcall(api.entity.DestroyEntity, tFD.nHolder)
      end
      if sReason ~= nil then
        Log("friend driver rig removed (" .. tostring(sReason) .. ")")
      end
    end
    return
  end
  local tFD = _tV.tFriendDriver
  if tFD == nil then
    return
  end
  _tV.tFriendDriver = nil
  if s.tFriendDriver == tFD then
    s.tFriendDriver = nil
  end
  if tFD.nHolder ~= nil then
    Trace("friend driver rig destroy ent=%s car=%s", tostring(tFD.nHolder), tostring(_tV.nVehicle))
    pcall(api.entity.DestroyEntity, tFD.nHolder)
  end
  if _sReason ~= nil then
    Log("friend driver rig removed (" .. tostring(_sReason) .. ")")
  end
end

local StepFriendDriver = function(_nDt, _tV)
  if type(_tV) ~= "table" then
    return
  end
  local nVehicle = _tV.nVehicle
  local bFriendDrives = nVehicle ~= nil and _tV.tSeats[1] ~= nil and _tV.tSeats[1].peer ~= "local"
  local nDriverPeer = bFriendDrives and _tV.tSeats[1].peer or nil
  local tLook = bFriendDrives and Presence.GetFriendAvatarData ~= nil and
    Presence.GetFriendAvatarData(nDriverPeer) or nil
  if not bFriendDrives or tLook == nil then
    DestroyFriendDriver(_tV, _tV.tFriendDriver ~= nil and "friend left driver seat" or nil)
    return
  end
  local tFD = _tV.tFriendDriver
  if tFD ~= nil and (tFD.nVehicle ~= nVehicle or tFD.tLook ~= tLook or tFD.nPeer ~= nDriverPeer) then
    DestroyFriendDriver(_tV, "vehicle or friend look changed")
    tFD = nil
  end
  if tFD == nil then
    if _tV.nFriendDriverRetryAt ~= nil and (s.nClock or 0) < _tV.nFriendDriverRetryAt then
      return
    end
    local bOkSeat, nSeatEnt = pcall(api.entity.FindEntityByName, "SeatDriver", nVehicle)
    if not bOkSeat or nSeatEnt == nil then
      return
    end
    local bSSOk, StartScreenAvatar = pcall(require, "StartScreen.Shared.StartScreenAvatar")
    if not bSSOk or type(StartScreenAvatar) ~= "table" then
      return
    end
    local tAvatar = StartScreenAvatar.AvatarVersionCheck(tLook)
    if tAvatar == nil then
      return
    end
    local token = api.entity.CreateRequestCompletionToken()
    local bOkH, nHolder = pcall(api.entity.InstantiatePrefab, {Components = {Transform = {}}}, "PZ2CoopFriendDriver",
      token, TransformQ.Identity, nSeatEnt, true, nil)
    if not bOkH or nHolder == nil then
      Log("friend driver holder spawn failed: " .. tostring(nHolder))
      _tV.nFriendDriverRetryAt = (s.nClock or 0) + 5.0
      return
    end
    tFD = {nVehicle = nVehicle, nPeer = nDriverPeer, nHolder = nHolder, nAvatar = nil, nAge = 0, nSteer = 0, tLook = tLook}
    tFD.co = coroutine.create(function()
      while not api.entity.HaveRequestsCompleted(token) do
        coroutine.yield()
      end
      local oSSA = StartScreenAvatar:new()
      oSSA:Create(tAvatar, nHolder, "driver", "Static")
      tFD.nAvatar = oSSA.nAnimatedEntityID
    end)
    _tV.tFriendDriver = tFD
    SyncActiveVehicleAliases()
    Log("building friend driver rig on SeatDriver (holder " .. tostring(nHolder) .. ")")
  end
  local nDt = (type(_nDt) == "number" and _nDt > 0) and _nDt or (1 / 60)
  if tFD.co ~= nil then
    tFD.nAge = tFD.nAge + nDt
    local bOk, sErr = coroutine.resume(tFD.co)
    if not bOk or tFD.nAge >= c_nDriverAvatarTimeout then
      Log("friend driver rig build " .. (bOk and "timed out" or ("error: " .. tostring(sErr))))
      DestroyFriendDriver(_tV)
      _tV.nFriendDriverRetryAt = (s.nClock or 0) + 5.0
      return
    end
    if coroutine.status(tFD.co) ~= "dead" then
      return
    end
    tFD.co = nil
    if tFD.nAvatar == nil then
      Log("friend driver rig build returned no avatar")
      DestroyFriendDriver(_tV)
      _tV.nFriendDriverRetryAt = (s.nClock or 0) + 5.0
      return
    end
    local tWorld = WorldAPIs()
    if tWorld ~= nil and tWorld.transform ~= nil and tWorld.transform.SetPosition ~= nil then
      pcall(tWorld.transform.SetPosition, tWorld.transform, tFD.nAvatar, Vector3:new(0, 0, 0))
    end
    Log("friend driver rig ready (entity " .. tostring(tFD.nAvatar) .. ")")
  end
  -- Drive the wheel animation from the remote driver's steering (same variables vanilla Advance writes).
  local nSteer = (_tV.tRemotePose ~= nil and IsFinite(_tV.tRemotePose.steer)) and Clamp(_tV.tRemotePose.steer, -1, 1) or 0
  tFD.nSteer = nSteer
  local tWorld = WorldAPIs()
  local mg = tWorld and tWorld.motiongraph
  if mg ~= nil and mg.SetVariable ~= nil then
    pcall(mg.SetVariable, mg, tFD.nAvatar, "isBuggyDriver", true)
    pcall(mg.SetVariable, mg, tFD.nAvatar, "steerLeft", nSteer < 0 and -nSteer or 0)
    pcall(mg.SetVariable, mg, tFD.nAvatar, "steerRight", nSteer > 0 and nSteer or 0)
  end
end

local ApplyLocalSeatMode = function(_oDriveSelf, _nPrevSeat, _nNewSeat, _bForceCamRequest)
  if _oDriveSelf == nil or _oDriveSelf.nVehicle == nil then
    return
  end
  local nVeh = _oDriveSelf.nVehicle
  local vApi = _oDriveSelf.vehiclesAPI or (WorldAPIs() and WorldAPIs().vehicles)
  local bIsDriver = _nNewSeat == 1

  -- Toggle vehicle control cleanly for driver vs passenger.
  if vApi ~= nil then
    pcall(vApi.SetPlayerControlled, vApi, nVeh, bIsDriver)
    if bIsDriver then
      pcall(vApi.SetVehicleOccupiedByPlayer, vApi, nVeh, true)
    else
      -- Keep occupied flag false for passengers so remote driver or coast-to-stop works cleanly.
      pcall(vApi.SetVehicleOccupiedByPlayer, vApi, nVeh, false)
    end
  end

  local bThird = _oDriveSelf.bThirdPersonCamera == true
  s.bThirdPerson = bThird

  -- Only request a camera mode switch when entering the vehicle, toggling 1P <-> 3P, or when the active mode
  -- differs from desired. Skipping redundant RequestMode on seat swaps preserves the player's current camera angle!
  -- ALWAYS use bFreeYaw = false in ThirdPersonVehicle (bFreeYaw=true causes inverted endless spin).
  pcall(function()
    local cmm = _oDriveSelf.cameraModeManager or (WorldAPIs() and WorldAPIs().CameraModeManager)
    local audio = WorldAPIs() and WorldAPIs().gameaudio
    if cmm ~= nil then
      local sDesiredCam = bThird and "ThirdPersonVehicle" or "Vehicle"
      local sCurCam = cmm.GetCurrentModeName ~= nil and cmm:GetCurrentModeName() or nil
      if _bForceCamRequest == true or _nPrevSeat == nil or sCurCam ~= sDesiredCam then
        if bThird then
          cmm:RequestMode("ThirdPersonVehicle", {
            nVehicle = nVeh, bFreeYaw = false, bFreeOrbit = false,
            bSmoothTransition = false, bIgnoreAnimalCollisions = false,
          })
          if audio ~= nil and audio.UpdateCameraPerspective ~= nil then
            audio:UpdateCameraPerspective("ThirdPersonVehicle", nVeh)
          end
        else
          if bIsDriver then
            cmm:RequestMode("Vehicle", {nVehicle = nVeh})
          else
            cmm:RequestMode("Vehicle", {nVehicle = nVeh, nSeat = _nNewSeat})
          end
          if audio ~= nil and audio.UpdateCameraPerspective ~= nil then
            audio:UpdateCameraPerspective("FirstPersonVehicle", nVeh)
          end
        end
      end
    end
  end)

  if bIsDriver then
    if Presence.SetVehicleOwnOverride ~= nil then
      Presence.SetVehicleOwnOverride(nil)
    end
    EnsureDriverAvatar(_oDriveSelf)
  else
    SetDriverAvatarState(_oDriveSelf, false, false)
    SyncOwnPassengerAvatar(nVeh)
  end

  if _nPrevSeat ~= nil and _nPrevSeat ~= _nNewSeat then
    StartCabinGlide(_nPrevSeat, _nNewSeat, nVeh)
  end
end

Vehicles.SwapToSeat = function(_nTargetSeat)
  local nTarget = tonumber(_nTargetSeat)
  if nTarget == nil or nTarget < 1 or nTarget > 4 or math.floor(nTarget) ~= nTarget then
    return false
  end
  if Bridge.MustRide ~= nil and Bridge.MustRide() and nTarget == 1 then
    PlayUiSound("Staff_Invalid_Placement")
    ShowToast("Guests can ride as passengers", "Red")
    return false
  end
  if s.nLocalSeat == nil or s.nVehicle == nil then
    return false
  end
  if nTarget == s.nLocalSeat then
    return true
  end
  if s.bExitInFlight then
    s.bExitInFlight = false
    if Presence.CancelVehicleExit ~= nil then
      Presence.CancelVehicleExit()
    end
  end
  local tV = GetActiveVehicleRecord()
  if IsSeatOccupiedByOther(nTarget, "local", tV) then
    PlayUiSound("Staff_Invalid_Placement")
    local tSeats = tV ~= nil and tV.tSeats or s.tSeats
    local tOcc = tSeats[nTarget]
    ShowToast((c_tSeatDefs[nTarget].label) .. " is occupied by " .. tostring(tOcc and tOcc.name or "your friend"), "Red")
    return false
  end
  local nPrev = s.nLocalSeat
  s.nLocalSeat = nTarget
  local tSession = Bridge.GetSession()
  AssignPeerToSeat("local", nTarget, tSession and tSession.sSelf or "You", tV)
  if nPrev == 1 then
    ReleaseAutoGate()
    RestoreVehicleIgnoredCollisions(s.nVehicle)
  end
  ApplyLocalSeatMode(s.tDriveModeSelf, nPrev, nTarget)
  PlayUiSound("gui_click")
  SendVehicleEvent({op = "seat", seat = nTarget, vid = tV and tV.sVid or s.sLocalVid})
  Log("swapped seat " .. tostring(nPrev) .. " -> " .. tostring(nTarget) .. " (" .. c_tSeatDefs[nTarget].label .. ")")
  return true
end

Vehicles.SwapToNextSeat = function()
  if s.nLocalSeat == nil or s.nVehicle == nil then
    return false
  end
  local tV = GetActiveVehicleRecord()
  local tSeats = tV ~= nil and tV.tSeats or s.tSeats
  if Bridge.MustRide ~= nil and Bridge.MustRide() then
    local nCur = s.nLocalSeat
    for step = 1, 3 do
      local nCand = ((nCur - 2 + step) % 3) + 2
      if nCand ~= nCur and not IsSeatOccupiedByOther(nCand, "local", tV) then
        return Vehicles.SwapToSeat(nCand)
      end
    end
    PlayUiSound("Staff_Invalid_Placement")
    ShowToast("All other passenger seats are occupied", "Red")
    return false
  end
  local nNext = Vehicles.NextAvailableSeat(s.nLocalSeat, tSeats, "local")
  if nNext == nil then
    PlayUiSound("Staff_Invalid_Placement")
    ShowToast("All other vehicle seats are occupied", "Red")
    return false
  end
  return Vehicles.SwapToSeat(nNext)
end

-- ---- vehicle recall (on foot or Co-op menu) ------------------------------------------------------

local PickRecallTarget = function(_tWorld, _px, _py, _pz)
  EnsureMultiTables()
  if s.sLocalVid ~= nil and s.tVehicles[s.sLocalVid] ~= nil then
    return s.tVehicles[s.sLocalVid]
  end
  if s.sLastLocalVid ~= nil then
    local tLast = s.tVehicles[s.sLastLocalVid]
    if tLast ~= nil and IsValidVehicleEntity(tLast.nVehicle) and not IsSeatOccupiedByOther(1, "local", tLast) then
      return tLast
    end
  end
  local tBest, nBestD2 = nil, math.huge
  local tAnyBusy = nil
  for _, tV in pairs(s.tVehicles) do
    if IsValidVehicleEntity(tV.nVehicle) then
      if IsSeatOccupiedByOther(1, "local", tV) then
        tAnyBusy = tAnyBusy or tV
      else
        local d2 = 0
        if _px ~= nil and _tWorld ~= nil and _tWorld.transform ~= nil then
          local bOk, tr = pcall(_tWorld.transform.CalculateWorldTransform, _tWorld.transform, tV.nVehicle)
          local vx, vy, vz = ReadVec3(bOk and tr and (tr.GetPos and tr:GetPos() or tr:Pos()))
          if vx ~= nil then
            d2 = (vx - _px) ^ 2 + (vy - _py) ^ 2 + (vz - _pz) ^ 2
          end
        end
        if tBest == nil or d2 < nBestD2 then
          tBest = tV
          nBestD2 = d2
        end
      end
    end
  end
  return tBest or tAnyBusy
end

Vehicles.RecallVehicle = function(_bToOutpost)
  RefreshVehicles()
  local tWorld = WorldAPIs()
  if tWorld == nil then
    return false
  end
  local px, py, pz, nYaw = nil, nil, nil, 0
  pcall(function()
    local tPose = Presence.GetOwnPose and Presence.GetOwnPose() or nil
    if tPose ~= nil then
      px, py, pz, nYaw = tPose.x, tPose.y, tPose.z, tPose.camYaw or tPose.yaw or 0
    elseif tWorld.CameraModeManager ~= nil then
      local vPos, vYpr = tWorld.CameraModeManager:GetPosYPRZoom()
      local cx, cy, cz = ReadVec3(vPos)
      local cyaw = ReadVec3(vYpr)
      if cx ~= nil then
        px, py, pz, nYaw = cx, cy - WalkingHeight(), cz, cyaw or 0
      end
    end
  end)

  local tV = PickRecallTarget(tWorld, px, py, pz)
  local nVeh = tV ~= nil and tV.nVehicle or nil
  if nVeh == nil then
    ShowToast("Place a Research Outpost (Facilities -> Transport) first", "Red")
    return false
  end
  if IsSeatOccupiedByOther(1, "local", tV) then
    PlayUiSound("Staff_Invalid_Placement")
    ShowToast("Your friend is currently driving the vehicle", "Red")
    return false
  end
  tV.tParkedPose = nil

  local bMovedNearPlayer = false
  local nNewX, nNewY, nNewZ, nNewYaw = nil, nil, nil, 0
  if not _bToOutpost and s.nLocalSeat == nil and px ~= nil then
    pcall(function()
      local fx, fz = math.sin(nYaw), math.cos(nYaw)
      local tx = px + fx * c_nRecallForwardDist
      local tz = pz + fz * c_nRecallForwardDist
      local ty = py
      -- Snap to terrain/path surface via CameraUtils.FocusRaycast
      local bCu, CameraUtils = pcall(require, "Components.Cameras.CameraUtils")
      if bCu and type(CameraUtils) == "table" and CameraUtils.FocusRaycast ~= nil and
        tWorld.CameraModeManager ~= nil and tWorld.CameraModeManager.GetVoxelTerrainID ~= nil then
        local nTerr = tWorld.CameraModeManager:GetVoxelTerrainID()
        if nTerr ~= nil then
          local vHit = CameraUtils.FocusRaycast(tWorld, nTerr, Vector3:new(tx, py + 4.0, tz),
            Vector3:new(0, -1, 0), true, true, true)
          local _, hy = ReadVec3(vHit)
          if hy ~= nil and math.abs(hy - py) <= 4.0 then
            ty = hy
          end
        end
      end
      -- Park perpendicular to the player facing right so the driver door faces them
      nNewX, nNewY, nNewZ = tx, ty + 0.15, tz
      nNewYaw = WrapAngle(nYaw + math.pi * 0.5)
      if tWorld.transform ~= nil and tWorld.transform.SetTransform ~= nil then
        tWorld.transform:SetTransform(nVeh, PoseTransform(nNewX, nNewY, nNewZ, nNewYaw, 0, 0))
        bMovedNearPlayer = true
      end
    end)
  end

  if not bMovedNearPlayer then
    if tWorld.vehicles ~= nil and tWorld.vehicles.TeleportVehicleToSpawnPoint ~= nil then
      pcall(tWorld.vehicles.TeleportVehicleToSpawnPoint, tWorld.vehicles, nVeh)
      local tr = tWorld.transform and tWorld.transform:CalculateWorldTransform(nVeh)
      nNewX, nNewY, nNewZ = ReadVec3(tr and (tr.GetPos and tr:GetPos() or tr:Pos()))
      nNewYaw = ExtractTransformYPR(tr)
    end
  end

  s.sLastLocalVid = tV.sVid
  PlayUiSound("gui_click")
  ShowToast(bMovedNearPlayer and "Research Vehicle recalled nearby" or "Research Vehicle returned to Outpost", "Green")
  if nNewX ~= nil then
    SendVehicleEvent({
      op = "recall",
      vid = tV.sVid,
      outpost = not bMovedNearPlayer,
      x = math.floor(nNewX * 100 + 0.5),
      y = math.floor(nNewY * 100 + 0.5),
      z = math.floor(nNewZ * 100 + 0.5),
      yaw = math.floor(nNewYaw * 1000 + 0.5),
    })
  end
  Log("recalled vehicle " .. tostring(tV.sVid) .. " (" .. (bMovedNearPlayer and "near player" or "to outpost") .. ")")
  return true
end

-- ---- side-aware exit clearance check -------------------------------------------------------------

local CheckExitClear = function(_oDriveSelf, _vEyePos)
  if _oDriveSelf == nil or _vEyePos == nil then
    return false
  end
  local bOk, bClear = pcall(function()
    local CameraUtils = require("Components.Cameras.CameraUtils")
    local WalkingCamera = require("Components.Cameras.WalkingCamera")
    local trVeh = _oDriveSelf.transformAPI:CalculateWorldTransform(_oDriveSelf.nVehicle)
    local vVehCenter = trVeh:GetPos() + trVeh:GetU() * WalkingHeight()
    local vDelta = _vEyePos - vVehCenter
    local dx, dy, dz = ReadVec3(vDelta)
    if dx == nil then
      return false
    end
    local nLen = math.sqrt(dx * dx + dy * dy + dz * dz)
    if nLen < 0.05 then
      return true
    end
    local vDir = Vector3:new(dx / nLen, dy / nLen, dz / nLen)
    local nRadius = (CameraUtils.tweakableRadius and CameraUtils.tweakableRadius:GetValue()) or 0.2
    local nPhys = api.entity.FindEntityByName("MainPhysicsWorld")
    if nPhys ~= nil and api.physics ~= nil and api.physics.SphereSweep ~= nil then
      local nFlags = WalkingCamera.GetCollisionFlags(false)
      local tRes = api.physics.SphereSweep(nPhys, vVehCenter, _vEyePos, nRadius, nFlags, 32)
      for _, tHit in ipairs(type(tRes) == "table" and tRes or {}) do
        if not (Presence.IsVineEntity ~= nil and Presence.IsVineEntity(tHit.nEntityID)) then
          return false
        end
      end
    end
    if _oDriveSelf.voxelterrainAPI ~= nil and _oDriveSelf.cameraModeManager ~= nil then
      local nTerr = _oDriveSelf.cameraModeManager:GetVoxelTerrainID()
      local nHit = _oDriveSelf.voxelterrainAPI:SphereSweep(nTerr, vVehCenter, vDir, nLen, nRadius)
      if nHit ~= nil then
        return false
      end
    end
    return true
  end)
  return bOk and bClear == true
end

local ResolveSeatExitPose = function(_oDriveSelf, _nSeat)
  if _oDriveSelf == nil or _oDriveSelf.nVehicle == nil then
    return nil, nil
  end
  local trVeh = _oDriveSelf.transformAPI and _oDriveSelf.transformAPI:CalculateWorldTransform(_oDriveSelf.nVehicle)
  if trVeh == nil then
    return nil, nil
  end
  local tOffsets = GetSeatOffsetsForVehicle(_oDriveSelf.nVehicle)
  local tCands = Vehicles.ComputeExitCandidates(_nSeat or 1, tOffsets, trVeh)
  local nWalkH = WalkingHeight()
  local nVehYaw = ExtractTransformYPR(trVeh)
  local vYPR = Vector3:new(nVehYaw, 0, 0)
  for _, c in ipairs(tCands) do
    local vEye = Vector3:new(c.x, c.y + nWalkH, c.z)
    if CheckExitClear(_oDriveSelf, vEye) then
      return vEye, vYPR
    end
  end
  return nil, nil
end

-- #4: the research vehicle's compass (outpost radar) is a Career tool. Outside Career (and Career wild areas) it is
-- switched off while driving: the drive mode gets a do-nothing compass, the real one goes back before vanilla's exit.
local c_tNoCompass = setmetatable({}, {__index = function() return function() end end})

Vehicles.HidesCompass = function(_sMode)
  local sMode = _sMode
  if sMode == nil then
    pcall(function()
      local sm = api.world.GetScript(api.world.GetActive()).tEnvironment:RequestInterface("Interfaces.IScenarioManager")
      sMode = sm ~= nil and tostring(sm:GetGameMode()) or nil
    end)
  end
  return sMode ~= nil and sMode ~= "ScenarioCareer" and sMode ~= "WildArea"
end

-- ---- vanilla wraps: DriveVehicleUIMode, VehicleCamera, PhotoUIMode, WalkingCameraUIMode ----------

local AddVehiclePrompts = function()
  local GameDatabase = require("Database.GameDatabase")
  local tEmpty = GameDatabase.GetButtonPromptData("Empty")
  local tDrive = type(tEmpty) == "table" and tEmpty.DriveVehicle
  if type(tDrive) ~= "table" then
    return false
  end
  local EnsurePrompt = function(_tList, _tPrompt)
    if type(_tList) ~= "table" then
      return
    end
    for _, tE in ipairs(_tList) do
      if tE.sLogicalControl == _tPrompt.sLogicalControl then
        return
      end
    end
    local tCopy = {}
    for k, v in pairs(_tPrompt) do
      tCopy[k] = v
    end
    table.insert(_tList, math.max(1, #_tList), tCopy)
  end
  EnsurePrompt(tDrive.tMouse, c_tSwapPromptMouse)
  EnsurePrompt(tDrive.tMouse, c_tLightsPrompt)
  EnsurePrompt(tDrive.tGamepad, c_tSwapPromptPad)
  EnsurePrompt(tDrive.tGamepad, c_tLightsPrompt)
  Log("added Swap Seat (Q / DPad Up) and Headlights (L) prompts to DriveVehicle")
  return true
end

-- VEH-15: keys only the driver can use, shown only in seat 1. The condition is polled by vanilla's prompt manager
-- (managers.buttonpromptsmanager.lua Advance). The mark goes off again with the drive mode (_oManager nil): a prompt that
-- names a condition the manager does not know is a script error there.
local c_tDriverControls = {Car_Forward = true, Car_Forward_Button = true, Car_Steer = true, Car_TurnLeft_Button = true,
  Car_Handbrake = true, Vehicle_Respawn = true, GameCamera_Torch = true}
Vehicles.MarkDriverPrompts = function(_oManager)
  local bOk, sErr = pcall(function()
    local tDrive = require("Database.GameDatabase").GetButtonPromptData("Empty").DriveVehicle
    local tCond = nil
    if _oManager ~= nil and type(_oManager.tConditions) == "table" then
      _oManager.tConditions.PZ2CoopDriver = {fnUpdate = function() return s.nLocalSeat == nil or s.nLocalSeat == 1 end}
      tCond = {PZ2CoopDriver = true}
    end
    for _, tList in ipairs({tDrive.tMouse, tDrive.tGamepad}) do
      for _, tE in ipairs(tList) do
        if c_tDriverControls[tE.sLogicalControl] then
          tE.tConditions = tCond
        end
      end
    end
  end)
  if not bOk then
    Log("driver prompts: " .. tostring(sErr))
  end
end

local InstallDriveModeWrap = function()
  local bOk, DriveVehicleUIMode = pcall(require, "Editors.Vehicle.DriveVehicleUIMode")
  if not bOk or type(DriveVehicleUIMode) ~= "table" or
    rawget(DriveVehicleUIMode, "__PZ2CoopVehOrigIn") ~= nil then
    return
  end
  local fnOrigIn = DriveVehicleUIMode.TransitionIn
  local fnOrigOut = DriveVehicleUIMode.TransitionOut
  local fnOrigAdv = DriveVehicleUIMode.Advance
  local fnOrigRun = DriveVehicleUIMode.Run
  local fnOrigSwitch = DriveVehicleUIMode.SwitchCamera
  rawset(DriveVehicleUIMode, "__PZ2CoopVehOrigIn", fnOrigIn)
  rawset(DriveVehicleUIMode, "__PZ2CoopVehOrigOut", fnOrigOut)
  rawset(DriveVehicleUIMode, "__PZ2CoopVehOrigAdv", fnOrigAdv)
  rawset(DriveVehicleUIMode, "__PZ2CoopVehOrigRun", fnOrigRun)
  rawset(DriveVehicleUIMode, "__PZ2CoopVehOrigSwitch", fnOrigSwitch)

  DriveVehicleUIMode.TransitionIn = function(self, _tParams, ...)
    local tParams = type(_tParams) == "table" and _tParams or {}
    local nSeat = tonumber(tParams.nSeat) or s.nPendingEnterSeat or 1
    s.nPendingEnterSeat = nil
    if nSeat < 1 or nSeat > 4 or math.floor(nSeat) ~= nSeat then
      nSeat = 1
    end
    local tV = tParams.nVehicle ~= nil and EnsureVehicleRecord(tParams.nVehicle) or GetActiveVehicleRecord()
    local tSeats = tV ~= nil and tV.tSeats or s.tSeats
    if Bridge.MustRide ~= nil and Bridge.MustRide() and nSeat == 1 then
      local nPass = nil
      for i = 2, 4 do
        if not IsSeatOccupiedByOther(i, "local", tV) then
          nPass = i
          break
        end
      end
      if nPass == nil then
        ShowToast("Guests can ride as passengers", "Red")
        pcall(function() require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {}) end)
        return
      end
      nSeat = nPass
    end
    if IsSeatOccupiedByOther(nSeat, "local", tV) then
      local nAlt = Vehicles.NextAvailableSeat(nSeat, tSeats, "local")
      if nAlt == nil then
        ShowToast("Vehicle is full", "Red")
        pcall(function() require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {}) end)
        return
      end
      nSeat = nAlt
    end
    if tParams.bThirdPersonCamera == nil and Presence.IsThirdPerson ~= nil then
      tParams.bThirdPersonCamera = Presence.IsThirdPerson()
    end

    -- Temporarily mark desired seat BEFORE fnOrigIn calls SwitchCamera.
    s.nLocalSeat = nSeat
    s.nVehicle = tParams.nVehicle
    s.sLocalVid = tV ~= nil and tV.sVid or nil
    if s.sLocalVid ~= nil then
      s.sLastLocalVid = s.sLocalVid
    end
    s.bHasVehicle = tParams.nVehicle ~= nil
    s.tDriveModeSelf = self
    s.bInPhotoFromVehicle = false
    s.bSwapKeyWasDown = false
    s.bLightsKeyWasDown = false
    if nSeat == 1 and tV ~= nil then
      tV.tParkedPose = nil
    end
    local tSession = Bridge.GetSession()
    AssignPeerToSeat("local", nSeat, tSession and tSession.sSelf or "You", tV)

    local r = fnOrigIn(self, tParams, ...)
    Vehicles.MarkDriverPrompts(self.buttonPromptsManager)

    if self.nVehicle ~= nil and s.nVehicle == nil then
      s.nVehicle = self.nVehicle
      s.bHasVehicle = true
      local tBackfill = EnsureVehicleRecord(self.nVehicle)
      if tBackfill ~= nil and s.sLocalVid == nil then
        s.sLocalVid = tBackfill.sVid
        s.sLastLocalVid = tBackfill.sVid
      end
    end

    if self.compassAPI ~= nil and self.compassAPI ~= c_tNoCompass and Vehicles.HidesCompass() then
      pcall(self.compassAPI.HideZooMarkers, self.compassAPI, {"Icon_ResearchOutpost"})
      pcall(self.compassAPI.SetIsDriving, self.compassAPI, false)
      pcall(self.compassAPI.SetEnabled, self.compassAPI, false)
      s.compassReal, self.compassAPI, s.bCompassHidden = self.compassAPI, c_tNoCompass, true
    end

    -- Register gamepad DPad Up context for Swap Seat.
    if self.inputManager ~= nil and self.inputManager.CreateGamepadTemporaryContext ~= nil then
      pcall(self.inputManager.CreateGamepadTemporaryContext, self.inputManager, "PZ2CoopVehiclePad", {
        tButtons = {Vehicle_SwitchAmmo_Prev = "Vehicle_SwitchAmmo_Prev"},
      }, 41)
    end

    -- Apply exact seat mode, camera, & 1P/3P body visibility (keeps driver body visible in 1P with head-only hidden).
    if nSeat ~= 1 then
      ApplyLocalSeatMode(self, nil, nSeat)
    else
      s.bThirdPerson = self.bThirdPersonCamera == true
      EnsureDriverAvatar(self)
    end

    SendVehicleEvent({op = "seat", seat = nSeat, vid = tV and tV.sVid or s.sLocalVid})
    Log("entered vehicle " .. tostring(self.nVehicle) .. " (" .. tostring(s.sLocalVid) .. ") in seat " .. tostring(nSeat) ..
      " (" .. c_tSeatDefs[nSeat].label .. ")")
    return r
  end

  DriveVehicleUIMode.TransitionOut = function(self, ...)
    Vehicles.MarkDriverPrompts(nil)
    if self.inputManager ~= nil and self.inputManager.RemoveGamepadTemporaryContext ~= nil then
      pcall(self.inputManager.RemoveGamepadTemporaryContext, self.inputManager, "PZ2CoopVehiclePad")
    end
    s.tDriverAvatarBuild = nil
    -- Hide driver avatar ONCE via ref-count tracker; clear self.nAvatar across fnOrigOut so vanilla doesn't double-hide!
    SetDriverAvatarState(self, false, false)
    local nSavedAvatar = self.nAvatar
    self.nAvatar = nil
    local bToPhoto = s.bInPhotoFromVehicle == true
    if not bToPhoto then
      local bWasLocalDriver = s.nLocalSeat == 1
      local nExitVeh = self.nVehicle or s.nVehicle
      local sExitVid = s.sLocalVid or (self.nVehicle ~= nil and s.tEntToVid[self.nVehicle] or nil)
      local tExitEv = {op = "seat", seat = 0, vid = sExitVid}
      if bWasLocalDriver and nExitVeh ~= nil then
        pcall(function()
          local tWorld = WorldAPIs()
          local tr = tWorld ~= nil and tWorld.transform ~= nil and tWorld.transform:HasTransform(nExitVeh) == true and
            tWorld.transform:CalculateWorldTransform(nExitVeh) or nil
          local x, y, z = ReadVec3(tr and (tr.GetPos and tr:GetPos() or tr:Pos()))
          if x ~= nil then
            local yaw, pitch, roll = ExtractTransformYPR(tr)
            tExitEv.px = math.floor(x * 100 + 0.5)
            tExitEv.py = math.floor(y * 100 + 0.5)
            tExitEv.pz = math.floor(z * 100 + 0.5)
            tExitEv.pyaw = math.floor((yaw or 0) * 1000 + 0.5)
            tExitEv.ppitch = math.floor((pitch or 0) * 1000 + 0.5)
            tExitEv.proll = math.floor((roll or 0) * 1000 + 0.5)
          end
        end)
      end
      ReleaseAutoGate()
      RestoreVehicleIgnoredCollisions(self.nVehicle)
      if Presence.SetVehicleOwnOverride ~= nil then
        Presence.SetVehicleOwnOverride(nil)
      end
      ClearPeerFromSeats("local")
      s.nLocalSeat = nil
      s.sLocalVid = nil
      s.tCamGlide = nil
      SendVehicleEvent(tExitEv)
    end
    s.bSwapKeyWasDown = false
    s.bLightsKeyWasDown = false
    s.bExitInFlight = false
    s.tDriveModeSelf = nil
    if s.bCompassHidden and self.compassAPI == c_tNoCompass then
      self.compassAPI = s.compassReal -- vanilla's exit hides markers and disables it (already off: no-op)
    end
    s.compassReal, s.bCompassHidden = nil, false
    local r = fnOrigOut(self, ...)
    self.nAvatar = nSavedAvatar
    return r
  end

  DriveVehicleUIMode.SwitchCamera = function(self, _bThirdPersonCamera, ...)
    local bThird = _bThirdPersonCamera == true
    s.bThirdPerson = bThird
    self.bThirdPersonCamera = bThird
    if Presence.SetThirdPerson ~= nil and (Presence.IsThirdPerson == nil or Presence.IsThirdPerson() ~= bThird) then
      Presence.SetThirdPerson(bThird)
    end
    local nSeat = s.nLocalSeat or 1
    ApplyLocalSeatMode(self, nSeat, nSeat, true)
  end

  DriveVehicleUIMode.Advance = function(self, _nDeltaTime, _nUnscaledDeltaTime, ...)
    local r = fnOrigAdv(self, _nDeltaTime, _nUnscaledDeltaTime, ...)
    pcall(function()
      -- Step asynchronous SeatDriver StartScreenAvatar builder if running.
      StepDriverAvatarBuild(self, _nUnscaledDeltaTime)
      -- Vanilla Advance only drives steering arm animations in 3P; also drive them in 1P since driver body is visible!
      if s.nLocalSeat == 1 and self.nAvatar ~= nil and not self.bThirdPersonCamera and
        self.vehiclesAPI ~= nil and self.motiongraphAPI ~= nil then
        local nSteering = self.vehiclesAPI:GetSteeringWheel(self.nVehicle) or 0
        if nSteering < 0 then
          self.motiongraphAPI:SetVariable(self.nAvatar, "steerLeft", -nSteering)
          self.motiongraphAPI:SetVariable(self.nAvatar, "steerRight", 0)
        elseif nSteering > 0 then
          self.motiongraphAPI:SetVariable(self.nAvatar, "steerLeft", 0)
          self.motiongraphAPI:SetVariable(self.nAvatar, "steerRight", nSteering)
        else
          self.motiongraphAPI:SetVariable(self.nAvatar, "steerLeft", 0)
          self.motiongraphAPI:SetVariable(self.nAvatar, "steerRight", 0)
        end
      end
      -- Advance cabin camera glide timer.
      if s.tCamGlide ~= nil then
        local nDt = (type(_nUnscaledDeltaTime) == "number" and _nUnscaledDeltaTime > 0) and _nUnscaledDeltaTime or (1 / 60)
        s.tCamGlide.elapsed = s.tCamGlide.elapsed + nDt
        if s.tCamGlide.elapsed >= s.tCamGlide.dur then
          s.tCamGlide = nil
        end
      end
      -- Keep passenger avatar seated smoothly at vehicle's local seat transform & live-calibrate neck height.
      if s.nLocalSeat ~= nil and s.nLocalSeat ~= 1 then
        SyncOwnPassengerAvatar(self.nVehicle)
      end
      -- Auto-open guest/safari/habitat gates when facing the entrance & enable portal pass-through.
      if Pref("veh_auto_gates", true) then
        StepAutoGates(self.nVehicle)
        StepVehiclePortalPassThrough(self.nVehicle)
      else
        ReleaseAutoGate()
        RestoreVehicleIgnoredCollisions(self.nVehicle)
      end
      -- Reinforce manual ON headlight state vs daytime NightLighting.
      StepNativeHeadlights(self.nVehicle)
    end)
    return r
  end

  -- Replace Run coroutine to add rising-edge debounced Q (GameCamera_Down ONLY, never Ctrl!) / DPad Up seat swap,
  -- L native headlights toggle, passenger Photo Mode seat handoff, side-aware door exits, and emote-wheel click-blocking.
  DriveVehicleUIMode.Run = function(self)
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    while true do
      local bPaused = self.mainHUD ~= nil and self.mainHUD:GetFullScreenUIPause()
      local bWheelBlocked = false
      pcall(function()
        local Actions = require("PZ2Coop.Actions")
        if Actions ~= nil and Actions.IsWheelBlockingInput ~= nil then
          bWheelBlocked = Actions.IsWheelBlockingInput()
        end
      end)
      if not bPaused and not bWheelBlocked and self.inputManager ~= nil then
        local inp = self.inputManager
        local bSwapDown = false
        local bLightsDown = false
        pcall(function()
          local bHornDown = (inp.GetKeyDown ~= nil and inp:GetKeyDown("Car_Horn") == true) or
            (inp.GetKeyPressed ~= nil and inp:GetKeyPressed("Car_Horn") == true)
          local bQDown = (inp:GetKeyPressed("GameCamera_Down") == true) or
            (inp.GetKeyDown ~= nil and inp:GetKeyDown("GameCamera_Down") == true)
          local bPadSwap = inp.GetGamepadButtonDown ~= nil and inp:GetGamepadButtonDown("Vehicle_SwitchAmmo_Prev") == true
          bSwapDown = (bQDown and not bHornDown) or bPadSwap
          bLightsDown = (inp:GetKeyPressed("GameCamera_Torch") == true) or
            (inp.GetKeyDown ~= nil and inp:GetKeyDown("GameCamera_Torch") == true)
        end)
        local nNow = s.nClock or 0
        local bSwapTrigger = bSwapDown and not s.bSwapKeyWasDown and (nNow - (s.nLastSwapAt or -10)) >= c_nSwapCooldown
        local bLightsTrigger = bLightsDown and not s.bLightsKeyWasDown and (nNow - (s.nLastLightsAt or -10)) >= c_nLightsCooldown
        s.bSwapKeyWasDown = bSwapDown
        s.bLightsKeyWasDown = bLightsDown

        if bSwapTrigger then
          s.nLastSwapAt = nNow
          Vehicles.SwapToNextSeat()
        elseif bLightsTrigger then
          s.nLastLightsAt = nNow
          Vehicles.ToggleHeadlights()
        elseif inp:GetKeyPressed("GameCamera_PhotoMode") then
          s.nPhotoReturnSeat = s.nLocalSeat or 1
          s.bInPhotoFromVehicle = true
          BaseUIMode.SetNewMode("Photo", {
            nVehicle = self.nVehicle,
            nSeat = s.nLocalSeat or 1,
            bThirdPersonCamera = self.bThirdPersonCamera,
          })
        elseif inp:GetKeyPressed("Vehicle_Respawn") then
          local tV = GetActiveVehicleRecord()
          if s.nLocalSeat == 1 or not IsSeatOccupiedByOther(1, "local", tV) then
            self.vehiclesAPI:TeleportVehicleToSpawnPoint(self.nVehicle)
            self:SwitchCamera(self.bThirdPersonCamera)
            SendVehicleEvent({op = "respawn", vid = tV and tV.sVid or s.sLocalVid})
          else
            PlayUiSound("Staff_Invalid_Placement")
            ShowToast("Only the driver can respawn the vehicle", "Red")
          end
        elseif inp:GetKeyPressed("Vehicle_ExitVehicle") then
          if not s.bExitInFlight then
            local vStartPos, vStartYPR = ResolveSeatExitPose(self, s.nLocalSeat or 1)
            if vStartPos == nil then
              -- Fallback to vanilla ExitPoint check
              local nExitEntity = api.entity.FindEntityByName("ExitPoint", self.nVehicle)
              if nExitEntity ~= nil then
                local exitTr = self.transformAPI:CalculateWorldTransform(nExitEntity)
                local vPos = exitTr:GetPos() + exitTr:GetU() * WalkingHeight()
                if self:ExitVehicle(vPos) then
                  vStartPos = vPos
                  vStartYPR = exitTr:GetOr():ToYawPitchRoll():WithY(0):WithZ(0)
                end
              end
            end
            if vStartPos ~= nil then
              s.bExitInFlight = true
              local fnSwitchToWalk = function()
                s.bExitInFlight = false
                if s.nLocalSeat ~= nil then
                  BaseUIMode.SetNewMode("WalkingCamera", {vStartingPos = vStartPos, vStartingYPR = vStartYPR})
                end
              end
              if Presence.BeginVehicleExit ~= nil then
                Presence.BeginVehicleExit(vStartPos, vStartYPR, fnSwitchToWalk)
              else
                if Presence.PrepareVehicleExit ~= nil then
                  Presence.PrepareVehicleExit(vStartPos, vStartYPR)
                end
                fnSwitchToWalk()
              end
            elseif self.cashSpentPopupManager ~= nil then
              self.cashSpentPopupManager:CreateFailurePopup({bObstructed = true})
            end
          end
        elseif inp:GetKeyPressed("GameCamera_ToggleThirdPerson") then
          self:SwitchCamera(not self.bThirdPersonCamera)
        else
          self:HandleBackButton()
        end
      end
      coroutine.yield()
    end
  end

  Log("DriveVehicleUIMode wrapped (4-seat passenger mode, Q swap, L headlights, side-aware exits)")
end

-- Wraps VehicleCamera.Advance to anchor 1P passenger camera at the seat's cabin eye position with smooth seat-swap glide.
-- Puts the 1P cabin camera at the local seat's eye on the vehicle's current transform (per-seat offsets, seat glide).
local PlaceCabinCamera = function(VehicleCamera, _tData, _tWorldAPIs)
  if _tData == nil or _tData.tVehicleData == nil or _tData.tFinal == nil then
    return
  end
  local nVeh = _tData.tVehicleData.nVehicle
  local nSeat = s.nLocalSeat
  if nVeh == nil or nSeat == nil then
    return
  end
  if nSeat == 1 and s.tCamGlide == nil then
    return -- vanilla Driver 1P camera with no active glide
  end
  pcall(function()
    local trApi = _tWorldAPIs and _tWorldAPIs.transform
    if trApi == nil or not trApi:HasTransform(nVeh) then
      return
    end
    local trVeh = trApi:CalculateWorldTransform(nVeh)
    local tOffsets = GetSeatOffsetsForVehicle(nVeh)
    local tOff = tOffsets[nSeat]
    if trVeh == nil or tOff == nil then
      return
    end
    local lx, ly, lz = tOff.eye.x, tOff.eye.y, tOff.eye.z
    if s.tCamGlide ~= nil then
      local u = Clamp(s.tCamGlide.elapsed / math.max(0.01, s.tCamGlide.dur), 0, 1)
      local w = 1 - (1 - u) * (1 - u) * (1 - u) -- cubic ease-out
      lx = s.tCamGlide.fromX + (s.tCamGlide.toX - s.tCamGlide.fromX) * w
      ly = s.tCamGlide.fromY + (s.tCamGlide.toY - s.tCamGlide.fromY) * w
      lz = s.tCamGlide.fromZ + (s.tCamGlide.toZ - s.tCamGlide.fromZ) * w
    end
    local wx, wy, wz = LocalToWorldPoint(trVeh, lx, ly, lz)
    if wx == nil then
      return
    end
    local tFinal = _tData.tFinal
    tFinal.baseTransQ = TransformQ.FromOrPos(trVeh:GetOr(), Vector3:new(wx, wy, wz))
    if VehicleCamera.StabilizeBaseTransform ~= nil then
      VehicleCamera.StabilizeBaseTransform(_tData)
    end
    -- Allow wide passenger sightseeing look-around (+/-115 deg) in 1P cabin view.
    if nSeat ~= 1 and not _tData.tVehicleData.bPhoto and tFinal.vCameraYPR ~= nil then
      local cy, cp, cr = ReadVec3(tFinal.vCameraYPR)
      if cy ~= nil then
        tFinal.vCameraYPR = Vector3:new(Clamp(cy, -c_nPassengerYawClamp, c_nPassengerYawClamp), cp or 0, cr or 0)
      end
    end
    local CameraLogic = require("Components.Cameras.CameraLogic")
    if CameraLogic ~= nil and CameraLogic.ApplyFinal ~= nil then
      CameraLogic.ApplyFinal(_tData, _tWorldAPIs)
    end
  end)
end

-- VEH-08 pure helpers: bound 3P camera velocity lookahead & scale follow stiffness during high-speed drifting.
Vehicles.ClampThirdPersonCamVelocity = function(_vx, _vy, _vz)
  local vx = IsFinite(_vx) and Clamp(_vx, -c_nTpCamMaxLatVel, c_nTpCamMaxLatVel) or 0
  local vy = IsFinite(_vy) and Clamp(_vy, -c_nTpCamMaxVertVel, c_nTpCamMaxVertVel) or 0
  local vz = IsFinite(_vz) and Clamp(_vz, -c_nTpCamMaxRevVel, c_nTpCamMaxFwdVel) or 0
  return vx, vy, vz
end

Vehicles.ComputeThirdPersonCamStabilize = function(_nCurYaw, _nVehYaw, _nCurSmoothY, _nTargetY, _nSpeedMult, _nDt)
  local nMult = IsFinite(_nSpeedMult) and _nSpeedMult or 1.0
  local nDt = (IsFinite(_nDt) and _nDt > 0) and math.min(_nDt, 0.1) or (1 / 60)
  local nExtra = math.max(0, nMult - 1.0) * c_nTpCamExtraRate
  local nOutYaw = _nCurYaw
  if IsFinite(_nCurYaw) and IsFinite(_nVehYaw) and nExtra > 0 then
    local nDiff = WrapAngle(_nVehYaw - _nCurYaw)
    local k = 1 - math.exp(-nExtra * nDt)
    nOutYaw = WrapAngle(_nCurYaw + nDiff * k)
  end
  local nOutY = _nCurSmoothY
  if IsFinite(_nCurSmoothY) and IsFinite(_nTargetY) and nExtra > 0 then
    local k = 1 - math.exp(-nExtra * nDt)
    nOutY = _nCurSmoothY + (_nTargetY - _nCurSmoothY) * k
    nOutY = _nTargetY + Clamp(nOutY - _nTargetY, -c_nTpCamMaxVertLag, c_nTpCamMaxVertLag)
  end
  return nOutYaw, nOutY
end

local ClampTpCamSmoothedVel = function(_tData)
  if _tData == nil or _tData.vVehicleVelocity == nil then
    return
  end
  local vx, vy, vz = ReadVec3(_tData.vVehicleVelocity)
  if vx == nil then
    return
  end
  local cx = Clamp(vx, -c_nTpCamMaxLatVel * 2, c_nTpCamMaxLatVel * 2)
  local cy = Clamp(vy, -c_nTpCamMaxVertVel, c_nTpCamMaxVertVel)
  local cz = Clamp(vz, -c_nTpCamMaxRevVel, c_nTpCamMaxFwdVel)
  if cx ~= vx or cy ~= vy or cz ~= vz then
    _tData.vVehicleVelocity = Vector3:new(cx, cy, cz)
  end
end

local InstallThirdPersonVehicleCameraWrap = function()
  local bOk, ThirdPersonVehicleCamera = pcall(require, "Components.Cameras.ThirdPersonVehicleCamera")
  if not bOk or type(ThirdPersonVehicleCamera) ~= "table" or
    rawget(ThirdPersonVehicleCamera, "__PZ2CoopVehOrigTPAdvance") ~= nil then
    return
  end
  local fnOrigAdv = ThirdPersonVehicleCamera.Advance
  if type(fnOrigAdv) ~= "function" then
    return
  end
  rawset(ThirdPersonVehicleCamera, "__PZ2CoopVehOrigTPAdvance", fnOrigAdv)
  local tRealVeh = nil
  local tVehProxy = setmetatable({
    GetCarCurrentLocalVelocity = function(_, _nVeh)
      local vRaw = tRealVeh:GetCarCurrentLocalVelocity(_nVeh)
      local vx, vy, vz = ReadVec3(vRaw)
      if vx == nil then
        return vRaw
      end
      local cx, cy, cz = Vehicles.ClampThirdPersonCamVelocity(vx, vy, vz)
      if cx == vx and cy == vy and cz == vz then
        return vRaw
      end
      return Vector3:new(cx, cy, cz)
    end,
    GetVehicleSpeed = function(_, _nVeh)
      return tRealVeh:GetVehicleSpeed(_nVeh)
    end,
  }, {
    __index = function(_, _k)
      local v = tRealVeh[_k]
      if type(v) == "function" then
        return function(_, ...)
          return v(tRealVeh, ...)
        end
      end
      return v
    end,
  })
  local tRealWorld = nil
  local tWorldProxy = setmetatable({vehicles = tVehProxy}, {
    __index = function(_, _k)
      return tRealWorld[_k]
    end,
  })
  ThirdPersonVehicleCamera.Advance = function(_tData, _tWorldAPIs, _nUnscaledDt, _nDt)
    if not s.bInstalled or _tData == nil or _tData.nVehicle == nil or _tWorldAPIs == nil or
      _tWorldAPIs.vehicles == nil or _tData.tTransition ~= nil or _tData.tBlendFromMapAnimation ~= nil then
      return fnOrigAdv(_tData, _tWorldAPIs, _nUnscaledDt, _nDt)
    end
    local nSpeedMult = SpeedPct() / 100.0
    local nDt = (type(_nUnscaledDt) == "number" and _nUnscaledDt > 0) and math.min(_nUnscaledDt, 0.1) or (1 / 60)
    pcall(function()
      ClampTpCamSmoothedVel(_tData)
      if nSpeedMult > 1.001 and not _tData.bFreeYaw and not _tData.bFreeOrbit and
        _tWorldAPIs.transform ~= nil and _tWorldAPIs.transform:HasTransform(_tData.nVehicle) == true then
        local tr = _tWorldAPIs.transform:CalculateWorldTransform(_tData.nVehicle)
        local vF = tr and tr.GetF and tr:GetF() or nil
        local fx, _, fz = ReadVec3(vF)
        local nVehYaw = (fx ~= nil and fz ~= nil) and (-math.atan(fx, fz)) or nil
        local vPos = tr and (tr.ToWorldPos and tr:ToWorldPos(Vector3:new(0, 1.75, 0)) or (tr.GetPos and tr:GetPos())) or nil
        local _, nTargetY = ReadVec3(vPos)
        local nNextYaw, nNextY = Vehicles.ComputeThirdPersonCamStabilize(
          _tData.nVehicleYaw, nVehYaw, _tData.nSmoothedCentreY, nTargetY, nSpeedMult, nDt)
        if nNextYaw ~= nil then
          _tData.nVehicleYaw = nNextYaw
        end
        if nNextY ~= nil then
          _tData.nSmoothedCentreY = nNextY
        end
      end
    end)
    tRealWorld = _tWorldAPIs
    tRealVeh = _tWorldAPIs.vehicles
    local bCallOk = pcall(fnOrigAdv, _tData, tWorldProxy, _nUnscaledDt, _nDt)
    tRealWorld, tRealVeh = nil, nil
    if not bCallOk then
      return fnOrigAdv(_tData, _tWorldAPIs, _nUnscaledDt, _nDt)
    end
    pcall(ClampTpCamSmoothedVel, _tData)
  end
  Log("ThirdPersonVehicleCamera wrapped (VEH-08 high-speed drift velocity clamp + yaw/vertical stiffness)")
end

local InstallVehicleCameraWrap = function()
  local bOk, VehicleCamera = pcall(require, "Components.Cameras.VehicleCamera")
  if bOk and type(VehicleCamera) == "table" and rawget(VehicleCamera, "__PZ2CoopVehOrigAdvance") == nil then
    local fnOrigAdv = VehicleCamera.Advance
    rawset(VehicleCamera, "__PZ2CoopVehOrigAdvance", fnOrigAdv)
    VehicleCamera.Advance = function(_tData, _tWorldAPIs, _nUnscaledDt, _nDt)
      fnOrigAdv(_tData, _tWorldAPIs, _nUnscaledDt, _nDt)
      local tCam = s.tCabinCam or {}
      tCam.VehicleCamera, tCam.tData, tCam.tWorldAPIs, tCam.nAt = VehicleCamera, _tData, _tWorldAPIs, s.nClock or 0
      s.tCabinCam = tCam
      PlaceCabinCamera(VehicleCamera, _tData, _tWorldAPIs)
    end
    Log("VehicleCamera wrapped (per-seat 1P cabin camera + 0.25s glide)")
  end
  InstallThirdPersonVehicleCameraWrap()
end

-- Wraps PhotoUIMode so entering Photo Mode (F) from a passenger seat returns cleanly to that same seat.
local InstallPhotoModeWrap = function()
  local bOk, PhotoUIMode = pcall(require, "Editors.Cameras.PhotoUIMode")
  if not bOk or type(PhotoUIMode) ~= "table" or rawget(PhotoUIMode, "__PZ2CoopVehOrigInit") ~= nil then
    return
  end
  local fnOrigInit = PhotoUIMode.Init
  local fnOrigExit = PhotoUIMode.ExitMode
  rawset(PhotoUIMode, "__PZ2CoopVehOrigInit", fnOrigInit)
  rawset(PhotoUIMode, "__PZ2CoopVehOrigExit", fnOrigExit)

  PhotoUIMode.Init = function(self, _entityID, _tParams, ...)
    local r = fnOrigInit(self, _entityID, _tParams, ...)
    if type(_tParams) == "table" and _tParams.nSeat ~= nil then
      self.nSeat = _tParams.nSeat
    elseif s.nPhotoReturnSeat ~= nil then
      self.nSeat = s.nPhotoReturnSeat
    end
    return r
  end

  PhotoUIMode.ExitMode = function(self, ...)
    if self.bSummaryOpen then
      return
    end
    if self.nVehicle ~= nil and self.nSeat ~= nil then
      s.nPendingEnterSeat = self.nSeat
      s.nPhotoReturnSeat = nil
      s.bInPhotoFromVehicle = false
      require("Editors.Shared.BaseUIMode").SetNewMode("DriveVehicle", {
        nVehicle = self.nVehicle,
        nSeat = self.nSeat,
        bThirdPersonCamera = self.bThirdPersonCamera,
      })
      return
    end
    return fnOrigExit(self, ...)
  end
  Log("PhotoUIMode wrapped (preserves passenger seat on exit)")
end

-- Wraps WalkingCameraUIMode._DriveVehicle so pressing E near a specific seat enters THAT exact seat.
local InstallWalkEntryWrap = function()
  local bOk, WalkingCameraUIMode = pcall(require, "Editors.Cameras.WalkingCameraUIMode")
  if not bOk or type(WalkingCameraUIMode) ~= "table" or
    rawget(WalkingCameraUIMode, "__PZ2CoopVehOrigDrive") ~= nil then
    return
  end
  local fnOrigDrive = WalkingCameraUIMode._DriveVehicle
  rawset(WalkingCameraUIMode, "__PZ2CoopVehOrigDrive", fnOrigDrive)
  WalkingCameraUIMode._DriveVehicle = function(self, _nEntityID, ...)
    local tHover = s.tHoveredPrompt
    if tHover ~= nil and tHover.nVehicle == _nEntityID then
      if tHover.bFull then
        PlayUiSound("Staff_Invalid_Placement")
        ShowToast("Vehicle is full", "Red")
        return
      end
      local nDesiredSeat = tHover.nSeat or 1
      local tV = EnsureVehicleRecord(_nEntityID)
      if Bridge.MustRide ~= nil and Bridge.MustRide() and nDesiredSeat == 1 then
        local nPass = nil
        for i = 2, 4 do
          if not IsSeatOccupiedByOther(i, "local", tV) then
            nPass = i
            break
          end
        end
        if nPass == nil then
          PlayUiSound("Staff_Invalid_Placement")
          ShowToast("Guests can ride as passengers", "Red")
          return
        end
        nDesiredSeat = nPass
      end
      s.nPendingEnterSeat = nDesiredSeat
      require("Editors.Shared.BaseUIMode").SetNewMode("DriveVehicle", {
        nVehicle = _nEntityID,
        nSeat = nDesiredSeat,
        bThirdPersonCamera = Presence.IsThirdPerson and Presence.IsThirdPerson() or nil,
      })
      return
    end
    return fnOrigDrive(self, _nEntityID, ...)
  end
  Log("WalkingCameraUIMode._DriveVehicle wrapped (enters closest hovered seat)")
end

-- Allows placing unlimited Research Outposts / Vehicle Stations by treating `bMultipleOutposts` as non-blocking
-- in Sandbox/Challenge parks while preserving every other placement validation check (water, obstruction, bounds, etc.).
local InstallOutpostUndoWrap = function()
  local undo = api.undo
  if type(undo) ~= "table" or rawget(undo, "__PZ2CoopOutpostWrapped") ~= nil then
    return
  end
  local fnOrigCan = undo.CanCommitPreview
  local fnOrigReasons = undo.GetCommitFailReasons
  if type(fnOrigCan) ~= "function" or type(fnOrigReasons) ~= "function" then
    return
  end
  rawset(undo, "__PZ2CoopOutpostWrapped", true)
  rawset(undo, "__PZ2CoopOrigCanCommit", fnOrigCan)
  rawset(undo, "__PZ2CoopOrigFailReasons", fnOrigReasons)
  undo.CanCommitPreview = function(_token, ...)
    local bCan = fnOrigCan(_token, ...)
    if bCan == false then
      local bOk, tReasons = pcall(fnOrigReasons, _token)
      if bOk and type(tReasons) == "table" and tReasons.bMultipleOutposts == true then
        local bHasOther = false
        for k, v in pairs(tReasons) do
          if k ~= "bMultipleOutposts" and k ~= "bUnknown" and v == true then
            bHasOther = true
            break
          end
        end
        if not bHasOther then
          return true
        end
      end
    end
    return bCan
  end
  undo.GetCommitFailReasons = function(_token, ...)
    local tReasons = fnOrigReasons(_token, ...)
    if type(tReasons) == "table" and tReasons.bMultipleOutposts then
      tReasons.bMultipleOutposts = false
      tReasons.bUnknown = false
    end
    return tReasons
  end
  Log("api.undo wrapped for unlimited Research Outposts (bMultipleOutposts cleared)")
end

local UninstallOutpostUndoWrap = function()
  local undo = api.undo
  if type(undo) ~= "table" or rawget(undo, "__PZ2CoopOutpostWrapped") == nil then
    return
  end
  local fnOrigCan = rawget(undo, "__PZ2CoopOrigCanCommit")
  local fnOrigReasons = rawget(undo, "__PZ2CoopOrigFailReasons")
  if fnOrigCan ~= nil then
    undo.CanCommitPreview = fnOrigCan
  end
  if fnOrigReasons ~= nil then
    undo.GetCommitFailReasons = fnOrigReasons
  end
  rawset(undo, "__PZ2CoopOutpostWrapped", nil)
  rawset(undo, "__PZ2CoopOrigCanCommit", nil)
  rawset(undo, "__PZ2CoopOrigFailReasons", nil)
end

-- ---- 20 Hz co-op vehicle sync & trust-boundary packet validation ---------------------------------

local SanitizeVid = function(_v)
  if type(_v) == "string" and #_v > 0 and #_v <= 64 then
    return _v
  end
  return nil
end

Vehicles.ValidatePosePacket = function(_d)
  if type(_d) ~= "table" or _d.k ~= "vpose" then
    return nil
  end
  if not (IsFinite(_d.x) and IsFinite(_d.y) and IsFinite(_d.z) and
    IsFinite(_d.yaw) and IsFinite(_d.pitch) and IsFinite(_d.roll)) then
    return nil
  end
  local nSpd = IsFinite(_d.spd) and Clamp(_d.spd, -40, 60) or 0
  local nSteer = IsFinite(_d.steer) and Clamp(_d.steer, -1, 1) or 0
  return {
    vid = SanitizeVid(_d.vid),
    x = _d.x, y = _d.y, z = _d.z,
    yaw = WrapAngle(_d.yaw),
    pitch = Clamp(_d.pitch, -1.5, 1.5),
    roll = Clamp(_d.roll, -1.5, 1.5),
    spd = nSpd,
    steer = nSteer,
  }
end

Vehicles.ValidateEventPacket = function(_d)
  if type(_d) ~= "table" or _d.k ~= "vehicle" or type(_d.op) ~= "string" then
    return nil
  end
  local sOp = _d.op
  local sVid = SanitizeVid(_d.vid)
  if sOp == "seat" then
    local nSeat = tonumber(_d.seat)
    if nSeat == nil or math.floor(nSeat) ~= nSeat or nSeat < 0 or nSeat > 4 then
      return nil
    end
    local tRes = {op = "seat", seat = nSeat, vid = sVid}
    local px, py, pz = tonumber(_d.px), tonumber(_d.py), tonumber(_d.pz)
    if IsFinite(px) and IsFinite(py) and IsFinite(pz) then
      local pyaw = tonumber(_d.pyaw)
      local ppitch = tonumber(_d.ppitch)
      local proll = tonumber(_d.proll)
      tRes.px, tRes.py, tRes.pz = px, py, pz
      tRes.pyaw = IsFinite(pyaw) and pyaw or 0
      tRes.ppitch = IsFinite(ppitch) and ppitch or 0
      tRes.proll = IsFinite(proll) and proll or 0
    end
    return tRes
  elseif sOp == "lights" then
    return {op = "lights", on = _d.on == true, vid = sVid}
  elseif sOp == "respawn" or sOp == "seats" then
    return {op = sOp, vid = sVid}
  elseif sOp == "vspd" then
    local nPct = tonumber(_d.pct)
    if not IsFinite(nPct) or nPct < 50 or nPct > 250 then
      return nil
    end
    return {op = "vspd", pct = math.floor(nPct + 0.5)}
  elseif sOp == "recall" then
    if not (IsFinite(_d.x) and IsFinite(_d.y) and IsFinite(_d.z)) then
      return nil
    end
    local nYaw = IsFinite(_d.yaw) and WrapAngle(_d.yaw / 1000) or 0
    return {op = "recall", vid = sVid, outpost = _d.outpost == true, x = _d.x / 100, y = _d.y / 100, z = _d.z / 100, yaw = nYaw}
  end
  return nil
end

local SendDriverPose = function()
  if s.nLocalSeat ~= 1 or s.nVehicle == nil then
    return
  end
  if Bridge.GetRole() == "none" or not (Bridge.IsPeerConnected() or Bridge.IsLoopback()) then
    return
  end
  pcall(function()
    local tWorld = WorldAPIs()
    local trVeh = tWorld and tWorld.transform and tWorld.transform:CalculateWorldTransform(s.nVehicle)
    if trVeh == nil then
      return
    end
    local x, y, z = ReadVec3(trVeh.GetPos and trVeh:GetPos() or trVeh:Pos())
    if x == nil then
      return
    end
    local yaw, pitch, roll = ExtractTransformYPR(trVeh)
    local nSpd = tWorld.vehicles and tWorld.vehicles.GetVehicleSpeed and tWorld.vehicles:GetVehicleSpeed(s.nVehicle) or 0
    local nSteer = tWorld.vehicles and tWorld.vehicles.GetSteeringWheel and tWorld.vehicles:GetSteeringWheel(s.nVehicle) or 0
    local tV = EnsureVehicleRecord(s.nVehicle, tWorld)
    local sVid = (tV and tV.sVid) or s.sLocalVid
    Bridge.SendPacket(c_nVehiclePosePacket, nil, {
      k = "vpose",
      vid = sVid,
      x = x, y = y, z = z,
      yaw = yaw, pitch = pitch, roll = roll,
      spd = nSpd, steer = nSteer,
    })
  end)
end

-- VEH-11: a friend's car was drawn where it had been: 1 / c_nPoseSmoothRate s of smoothing (1.4 m at 20 m/s), plus the
-- age of the last pose, plus the way here. Racing side by side, the friend always looked slower. The car is now aimed
-- that much further along its own track. nMaxAge / nMaxLink / nMaxDist keep a lost link from sending it far ahead.
Vehicles.tLead = {nMaxAge = 0.15, nMaxLink = 0.15, nMaxDist = 8.0, nMinSpd = 0.5}

-- Unit direction of travel between two poses of one car, or nil (standing, first pose, teleport, old pose).
Vehicles.TravelDir = function(_tOld, _tNew)
  if type(_tOld) ~= "table" or (_tNew.rxAt or 0) - (_tOld.rxAt or 0) > 0.5 then
    return nil
  end
  local dx, dy, dz = _tNew.x - _tOld.x, _tNew.y - _tOld.y, _tNew.z - _tOld.z
  local nLen = math.sqrt(dx * dx + dy * dy + dz * dz)
  if nLen < 0.01 then
    return _tOld.tDir -- two packets in one frame can hold the same place
  elseif nLen > 10.0 then
    return nil
  end
  return {dx / nLen, dy / nLen, dz / nLen}
end

-- Where the car of pose _tP is by now, seen through the smoothing. _nAge: s since it arrived, _nPing: round trip in ms.
Vehicles.LeadPosition = function(_tP, _nAge, _nPing)
  local L, d, nSpd = Vehicles.tLead, _tP.tDir, math.abs(_tP.spd or 0)
  if d == nil or nSpd < L.nMinSpd then
    return _tP.x, _tP.y, _tP.z
  end
  local nLink = IsFinite(_nPing) and Clamp(_nPing / 2000, 0, L.nMaxLink) or 0
  local nAhead = math.min(nSpd * (1 / c_nPoseSmoothRate + Clamp(_nAge, 0, L.nMaxAge) + nLink), L.nMaxDist)
  return _tP.x + d[1] * nAhead, _tP.y + d[2] * nAhead, _tP.z + d[3] * nAhead
end

local StepRemoteVehiclePose = function(_nDt, _tV)
  if type(_tV) ~= "table" or _tV.nVehicle == nil then
    return
  end
  if s.nLocalSeat == 1 and s.sLocalVid == _tV.sVid then
    return
  end
  if _tV.tRemotePose == nil then
    local pp = _tV.tParkedPose
    if pp ~= nil then
      pcall(function()
        local trApi = WorldAPIs() and WorldAPIs().transform
        if trApi ~= nil and trApi.SetTransform ~= nil then
          trApi:SetTransform(_tV.nVehicle, PoseTransform(pp.x, pp.y, pp.z, pp.yaw, pp.pitch, pp.roll))
        end
      end)
    end
    return
  end
  local nAge = (s.nClock or 0) - (_tV.tRemotePose.rxAt or 0)
  if nAge > c_nPoseTimeout then
    _tV.tRemotePose = nil
    _tV.tSmoothPose = nil
    SyncActiveVehicleAliases()
    return
  end
  local rp = _tV.tRemotePose
  local sp = _tV.tSmoothPose
  if sp == nil or ((rp.x - sp.x) ^ 2 + (rp.y - sp.y) ^ 2 + (rp.z - sp.z) ^ 2) > (c_nPoseSnapDist * c_nPoseSnapDist) then
    _tV.tSmoothPose = {x = rp.x, y = rp.y, z = rp.z, yaw = rp.yaw, pitch = rp.pitch, roll = rp.roll}
  else
    local nDt = (type(_nDt) == "number" and _nDt > 0) and math.min(_nDt, 0.1) or (1 / 60)
    local k = 1 - math.exp(-c_nPoseSmoothRate * nDt)
    local tSess = Bridge.GetSession ~= nil and Bridge.GetSession() or nil
    local nX, nY, nZ = Vehicles.LeadPosition(rp, nAge, type(tSess) == "table" and tSess.nPing or nil)
    sp.x = sp.x + (nX - sp.x) * k
    sp.y = sp.y + (nY - sp.y) * k
    sp.z = sp.z + (nZ - sp.z) * k
    sp.yaw = WrapAngle(sp.yaw + WrapAngle(rp.yaw - sp.yaw) * k)
    sp.pitch = sp.pitch + (rp.pitch - sp.pitch) * k
    sp.roll = sp.roll + (rp.roll - sp.roll) * k
  end
  sp = _tV.tSmoothPose
  SyncActiveVehicleAliases()
  pcall(function()
    local trApi = WorldAPIs() and WorldAPIs().transform
    if trApi ~= nil and trApi.SetTransform ~= nil then
      trApi:SetTransform(_tV.nVehicle, PoseTransform(sp.x, sp.y, sp.z, sp.yaw, sp.pitch, sp.roll))
    end
  end)
end

-- ---- UI recall commands --------------------------------------------------------------------------

Vehicles.QueueUICommand = function(_sCmd, _sArg)
  s.tPendingCmd = {cmd = _sCmd, arg = _sArg}
end

-- ---- lifecycle & packet dispatch -----------------------------------------------------------------

Vehicles.SyncFreeRoamSetting = function()
  local bFreeRoam = Pref("veh_free_roam", true)
  s.bAppliedFreeRoam = bFreeRoam
  if Bridge.SendCommand ~= nil then
    Bridge.SendCommand("veh_bounds", {remove = bFreeRoam and "1" or "0"})
  end
end

Vehicles.SyncSpeedSetting = function()
  local nPct = SpeedPct()
  nPct = math.max(50, math.min(250, math.floor(nPct + 0.5)))
  s.nAppliedSpeedPct = nPct
  if Bridge.SendCommand ~= nil then
    Bridge.SendCommand("veh_speed", {pct = tostring(nPct)})
  end
end

Vehicles.Install = function()
  if s.bInstalled then
    return
  end
  s.bInstalled = true
  s.bSeatsAsked = false
  InstallDriveModeWrap()
  InstallVehicleCameraWrap()
  InstallPhotoModeWrap()
  InstallWalkEntryWrap()
  InstallOutpostUndoWrap()
  if Presence.SetVehiclePromptProvider ~= nil then
    Presence.SetVehiclePromptProvider(Vehicles.FindClosestSeatPrompt)
  end
  -- Apply car forced-boundary setting (4..25 m lookahead auto-brake & habitat keep-out)
  -- and native CarPhysics speed multiplier in Sandbox/Challenge/Career parks while leaving
  -- real physical wall collisions intact.
  Vehicles.SyncFreeRoamSetting()
  Vehicles.SyncSpeedSetting()
  Log("installed")
end

Vehicles.Uninstall = function()
  UninstallOutpostUndoWrap()
  DestroyRailColliders()
  s.bAppliedFreeRoam = nil
  s.nAppliedSpeedPct = nil
  if Bridge.SendCommand ~= nil then
    Bridge.SendCommand("veh_bounds", {remove = "0"})
    Bridge.SendCommand("veh_speed", {pct = "100"})
  end
  ReleaseAutoGate()
  RestoreVehicleIgnoredCollisions(s.nVehicle)
  ReleaseHeadlightDisableClaims()
  DestroyFriendDriver()
  if Presence.SetVehiclePromptProvider ~= nil then
    Presence.SetVehiclePromptProvider(nil)
  end
  if Presence.SetVehicleOwnOverride ~= nil then
    Presence.SetVehicleOwnOverride(nil)
  end
  if Presence.SetVehicleFriendOverride ~= nil then
    Presence.SetVehicleFriendOverride(nil)
  end
  s.bInstalled = false
  s.nLocalSeat = nil
  s.sLocalVid = nil
  s.sLastLocalVid = nil
  s.tVehicles = {}
  s.tEntToVid = {}
  s.tSeats = {}
  s.tPendingRemoteSeats = {}
  s.tVidFallbackLogged = {}
  s.tVidMissLogged = {}
  s.nLastMissRefreshAt = -10.0
  s.tDriveModeSelf = nil
  s.tCabinCam = nil
  s.tDriverAvatarBuild = nil
  s.tDriverHiddenState = {}
  s.tLiveSitNeck = nil
  s.tHoveredPrompt = nil
  s.tRemotePose = nil
  s.tSmoothPose = nil
  s.bHeadlightsOn = false
  s.bHeadlightsManual = false
  s.bSwapKeyWasDown = false
  s.bLightsKeyWasDown = false
  s.bExitInFlight = false
end

Vehicles.Reset = function()
  DestroyRailColliders()
  s.oRailPrefab = nil
  ReleaseAutoGate()
  RestoreVehicleIgnoredCollisions(s.nVehicle)
  ReleaseHeadlightDisableClaims()
  DestroyFriendDriver()
  s.nFriendDriverRetryAt = nil
  s.nVehicle = nil
  s.sLocalVid = nil
  s.sLastLocalVid = nil
  s.tVehicles = {}
  s.tEntToVid = {}
  s.tPendingRemoteSeats = {}
  s.tVidFallbackLogged = {}
  s.tVidMissLogged = {}
  s.nLastMissRefreshAt = -10.0
  s.nVehicleScanTimer = 0
  s.bHasVehicle = false
  s.nLocalSeat = nil
  s.nPendingEnterSeat = nil
  s.nPhotoReturnSeat = nil
  s.bInPhotoFromVehicle = false
  s.tSeats = {}
  s.bSeatsAsked = false
  s.tSeatCache = {}
  s.tLiveSitNeck = nil
  s.bCalibLogged = false
  s.bNeckCalibLogged = false
  s.tDriverAvatarBuild = nil
  s.tDriverHiddenState = {}
  s.tHoveredPrompt = nil
  s.tDriveModeSelf = nil
  s.tCamGlide = nil
  s.bHeadlightsOn = false
  s.bHeadlightsManual = false
  s.tRemotePose = nil
  s.tSmoothPose = nil
  s.bPromptsAdded = false
  Vehicles.MarkDriverPrompts(nil)
  s.bSwapKeyWasDown = false
  s.bLightsKeyWasDown = false
  s.nLastSwapAt = -10.0
  s.nLastLightsAt = -10.0
  s.tPendingCmd = nil
  if Presence.SetVehicleOwnOverride ~= nil then
    Presence.SetVehicleOwnOverride(nil)
  end
  if Presence.SetVehicleFriendOverride ~= nil then
    Presence.SetVehicleFriendOverride(nil)
  end
end

Vehicles.OnPeerConnected = function()
  local tV = GetActiveVehicleRecord()
  local sVid = (tV and tV.sVid) or s.sLocalVid
  if s.nLocalSeat ~= nil then
    SendVehicleEvent({op = "seat", seat = s.nLocalSeat, vid = sVid})
  end
  if s.nLocalSeat == 1 then
    local bManual = tV ~= nil and tV.bHeadlightsManual or s.bHeadlightsManual
    local bOn = tV ~= nil and tV.bHeadlightsOn or s.bHeadlightsOn
    if bManual then
      SendVehicleEvent({op = "lights", on = bOn, vid = sVid})
    end
    SendDriverPose()
  end
end

-- _nSlot: the player who left; nil = the session ended.
Vehicles.OnPeerDisconnected = function(_nSlot)
  EnsureMultiTables()
  if type(s.tPendingRemoteSeats) == "table" then
    if _nSlot == nil then
      s.tPendingRemoteSeats = {}
    else
      s.tPendingRemoteSeats[_nSlot] = nil
    end
  end
  local bAnyDriverLeft = _nSlot == nil
  for _, tV in pairs(s.tVehicles) do
    local bDriverLeft = _nSlot == nil
    for i = 1, 4 do
      local tOcc = tV.tSeats[i]
      if tOcc ~= nil and tOcc.peer ~= "local" and (_nSlot == nil or tOcc.peer == _nSlot) then
        tV.tSeats[i] = nil
        bDriverLeft = bDriverLeft or i == 1
      end
    end
    if bDriverLeft then
      bAnyDriverLeft = true
      DestroyFriendDriver(tV, "peer disconnected")
      tV.tRemotePose = nil
      tV.tSmoothPose = nil
      if _nSlot == nil then
        tV.tParkedPose = nil
      end
    end
  end
  if next(s.tVehicles) == nil or _nSlot == nil then
    for i = 1, 4 do
      local tOcc = s.tSeats[i]
      if tOcc ~= nil and tOcc.peer ~= "local" and (_nSlot == nil or tOcc.peer == _nSlot) then
        s.tSeats[i] = nil
        if i == 1 then
          bAnyDriverLeft = true
        end
      end
    end
  end
  if bAnyDriverLeft then
    if _nSlot == nil then
      DestroyFriendDriver("peer disconnected")
    end
    s.tRemotePose = nil
    s.tSmoothPose = nil
  end
  SyncActiveVehicleAliases(bAnyDriverLeft)
  if Presence.SetVehicleFriendOverride ~= nil then
    Presence.SetVehicleFriendOverride(nil, _nSlot)
  end
end

Vehicles.Update = function(_nDt, _bActive)
  if not s.bInstalled then
    return
  end
  local nDt = type(_nDt) == "number" and _nDt > 0 and _nDt or (1 / 60)
  s.nClock = (s.nClock or 0) + nDt

  -- Keep vehicle free-roam and native speed patches synchronized once prefs arrive from DLL or change at runtime.
  if s.bAppliedFreeRoam ~= Pref("veh_free_roam", true) then
    Vehicles.SyncFreeRoamSetting()
  end
  -- C5: the host re-sends its multiplier every second and on change, so guests follow a mid-session slider move.
  if Bridge.GetRole() == "host" then
    local nHostPct = math.max(50, math.min(250, math.floor((tonumber(Pref("veh_speed", 100)) or 100) + 0.5)))
    s.nVspdTimer = (s.nVspdTimer or 0) - nDt
    if s.nVspdTimer <= 0 or s.nVspdSent ~= nHostPct then
      s.nVspdTimer = 1.0
      s.nVspdSent = nHostPct
      SendVehicleEvent({op = "vspd", pct = nHostPct})
    end
  end
  local nWantSpeedPct = SpeedPct()
  if s.nAppliedSpeedPct ~= nWantSpeedPct then
    Vehicles.SyncSpeedSetting()
  end

  -- A guest whose park just started knows no riders, and whoever saw it ride before the load still has it seated.
  if not s.bSeatsAsked and _bActive and Bridge.GetRole() == "client" and Bridge.IsPeerConnected() then
    s.bSeatsAsked = true
    SendVehicleEvent({op = "seats"})
    Vehicles.OnPeerConnected()
  end

  if not s.bPromptsAdded then
    local bOk, bAdded = pcall(AddVehiclePrompts)
    s.bPromptsAdded = bOk and bAdded == true
  end

  -- Periodically discover all Research Outpost / Vehicle entities so multi-vehicle sync & Recall stay accurate.
  s.nVehicleScanTimer = (s.nVehicleScanTimer or 0) - nDt
  if s.nVehicleScanTimer <= 0 then
    s.nVehicleScanTimer = 1.0
    RefreshVehicles()
  end

  -- Execute deferred Co-op menu commands (vehicle recall).
  if s.tPendingCmd ~= nil then
    local tCmd = s.tPendingCmd
    s.tPendingCmd = nil
    if tCmd.cmd == "vrecall" then
      Vehicles.RecallVehicle(tCmd.arg == "outpost")
    end
  end

  local nVeh = s.nVehicle or (s.bHasVehicle and RefreshVehicles() or nil)

  -- Broadcast 20 Hz vehicle pose while we are driving.
  if _bActive and s.nLocalSeat == 1 and nVeh ~= nil then
    s.nPoseSendTimer = (s.nPoseSendTimer or 0) - nDt
    if s.nPoseSendTimer <= 0 then
      s.nPoseSendTimer = c_nPoseSendInterval
      SendDriverPose()
    end
  end

  StepRailColliders(nDt)

  -- Apply remote drivers' interpolated poses, driver rigs, occupant avatars, & manual native headlights per vehicle.
  StepDriverAvatarBuild(s.tDriveModeSelf, nDt)
  EnsureMultiTables()
  local bSyncPose = false
  for _, tV in pairs(s.tVehicles) do
    for i = 1, 4 do
      local tOcc = tV.tSeats[i]
      if tOcc ~= nil and tOcc.peer ~= "local" and Bridge.IsPlayerHere ~= nil and not Bridge.IsPlayerHere(tOcc.peer) then
        tV.tSeats[i] = nil -- that player left the lobby
        if i == 1 then
          tV.tRemotePose, tV.tSmoothPose = nil, nil
          bSyncPose = true
        end
      end
    end
    StepFriendDriver(nDt, tV)
    if tV.nVehicle ~= nil then
      StepRemoteVehiclePose(nDt, tV)
      StepNativeHeadlights(tV.nVehicle, tV)
    end
  end
  -- C5: the vehicle camera ran before this tick's pose smoothing (one frame behind, ~0.2 m at 12 m/s), so a seated
  -- passenger's cabin view is placed again on the pose just applied.
  local tCam = s.tCabinCam
  if tCam ~= nil and s.nLocalSeat ~= nil and s.nLocalSeat ~= 1 and s.nClock - tCam.nAt < 0.25 then
    PlaceCabinCamera(tCam.VehicleCamera, tCam.tData, tCam.tWorldAPIs)
  end
  SyncFriendVehicleAvatar(nVeh)
  SyncActiveVehicleAliases(bSyncPose)
end

-- CRS-03 (reports #29, #32, #33, #34): the engine aborts when an outpost, and with it its car, is removed while an avatar
-- is attached to that car. Empties every car whose outpost stands at _x, _y, _z (m); true while somebody still is in one.
local c_nOutpostSpawnR = 15.0 -- m, outpost to its car's spawn point (about 10)
local c_nEmptySettle = 0.5 -- s for the destroyed avatars to be gone
local c_nRemovingFor = 10.0 -- s without new seat claims
Vehicles.EmptyCarsNear = function(_x, _y, _z)
  EnsureMultiTables()
  local nNow, bWait = s.nClock or 0, false
  for sVid, tV in pairs(s.tVehicles) do
    if tV.sx ~= nil and (tV.sx - _x) ^ 2 + (tV.sy - _y) ^ 2 + (tV.sz - _z) ^ 2 <= c_nOutpostSpawnR ^ 2 then
      if tV.nRemovingUntil == nil or tV.nRemovingUntil < nNow then
        tV.nRemovingUntil = nNow + c_nRemovingFor
        tV.nEmptyAt = nil -- nobody had to get out yet
      end
      if tV.tFriendDriver ~= nil then
        DestroyFriendDriver(tV, "outpost is being removed")
        tV.nEmptyAt = nNow
      end
      for i = 1, 4 do
        local tOcc = tV.tSeats[i]
        if tOcc ~= nil and tOcc.peer ~= "local" then
          tV.tSeats[i] = nil
          tV.nEmptyAt = nNow
          Presence.SetVehicleFriendOverride(nil, tOcc.peer)
        end
      end
      if s.nLocalSeat ~= nil and s.sLocalVid == sVid then
        if tV.nEjectAt == nil or nNow - tV.nEjectAt >= 1.0 then
          tV.nEjectAt = nNow
          Log("getting out: the outpost of this car is being removed")
          local vPos, vYPR = nil, nil
          pcall(function() vPos, vYPR = ResolveSeatExitPose(s.tDriveModeSelf, s.nLocalSeat) end)
          pcall(function()
            require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {vStartingPos = vPos, vStartingYPR = vYPR})
          end)
          ShowToast("The outpost of this vehicle was moved or removed", "Red")
        end
        tV.nEmptyAt = nNow
      end
      if tV.nEmptyAt ~= nil and nNow - tV.nEmptyAt < c_nEmptySettle then
        bWait = true
      end
    end
  end
  return bWait
end

ApplyRemoteSeatClaim = function(_nSlot, _nSeat, _tV, _bLegacyFallback)
  if _tV ~= nil and _tV.nRemovingUntil ~= nil and (s.nClock or 0) < _tV.nRemovingUntil then
    return -- its outpost is being removed
  end
  local sName = Bridge.GetPlayerName ~= nil and Bridge.GetPlayerName(_nSlot) or "Friend"
  -- If a player claimed the seat we're in on THIS SAME vehicle (simultaneous race), the higher slot yields.
  local nSelf = nil
  if Bridge.GetPlayers ~= nil then
    local _, nListed = Bridge.GetPlayers()
    nSelf = nListed
  end
  local bSameVeh = _bLegacyFallback or (_tV ~= nil and s.sLocalVid == _tV.sVid)
  local tSeats = _tV ~= nil and _tV.tSeats or s.tSeats
  local bYield = Bridge.GetRole() == "client" and (nSelf == nil or nSelf > _nSlot)
  local bKeep = bSameVeh and s.nLocalSeat == _nSeat and not bYield
  if bSameVeh and s.nLocalSeat == _nSeat and bYield then
    local nNext = Vehicles.NextAvailableSeat(s.nLocalSeat, tSeats, "local")
    if nNext ~= nil then
      Vehicles.SwapToSeat(nNext)
    end
  end
  if not bKeep then -- the other side yields and announces its next seat
    AssignPeerToSeat(_nSlot, _nSeat, sName, _tV)
  end
  Log("friend entered vehicle " .. tostring(_tV and _tV.sVid or "legacy") .. " seat " .. tostring(_nSeat) ..
    " (" .. c_tSeatDefs[_nSeat].label .. ")")
end

Vehicles.OnPacket = function(_tMsg)
  if type(_tMsg) ~= "table" or type(_tMsg.tData) ~= "table" then
    return false
  end
  -- Unreliable 20 Hz vehicle pose (0x13); leave k = "bintent" for Presence.
  if _tMsg.nType == c_nVehiclePosePacket then
    if _tMsg.tData.k == "bintent" then
      return false
    end
    local tPose = Vehicles.ValidatePosePacket(_tMsg.tData)
    if tPose == nil then
      return true
    end
    local nSender = _tMsg.nSender or 0
    local tV = ResolveVehicleByVid(tPose.vid, nSender, tPose.x, tPose.y, tPose.z)
    if tV == nil then
      local nNow = s.nClock or 0
      if nNow - (s.nLastMissRefreshAt or -10) >= c_nMissRefreshCooldown then
        s.nLastMissRefreshAt = nNow
        RefreshVehicles()
        tV = ResolveVehicleByVid(tPose.vid, nSender, tPose.x, tPose.y, tPose.z)
      end
    end
    if tV == nil then
      if next(s.tVehicles) ~= nil or tPose.vid ~= nil then
        LogVidMissOnce(tPose.vid, "vpose")
        return true
      end
      if s.nLocalSeat == 1 then
        return true
      end
      local tDriver = s.tSeats[1]
      if tDriver ~= nil and tDriver.peer ~= "local" and tDriver.peer ~= nSender then
        return true
      end
      tPose.rxAt = s.nClock or 0
      s.tRemotePose = tPose
      return true
    end
    -- Never override our own vehicle while we are driving it (incl. solo loopback).
    if s.nLocalSeat == 1 and s.sLocalVid == tV.sVid then
      return true
    end
    local tDriver = tV.tSeats[1]
    if tDriver ~= nil and tDriver.peer ~= "local" and tDriver.peer ~= nSender then
      return true -- only the driver moves the vehicle
    end
    -- If a pending seat=1 from this driver arrived before the outpost spawned, bind it now.
    if tDriver == nil and not Bridge.IsLoopback() and type(s.tPendingRemoteSeats) == "table" then
      local tPend = s.tPendingRemoteSeats[nSender]
      if tPend ~= nil and tPend.seat == 1 and (s.nClock or 0) - (tPend.rxAt or 0) <= c_nPendingSeatTTL then
        s.tPendingRemoteSeats[nSender] = nil
        ApplyRemoteSeatClaim(nSender, 1, tV, false)
      end
    end
    tV.tParkedPose = nil
    tPose.rxAt = s.nClock or 0
    tPose.tDir = Vehicles.TravelDir(tV.tRemotePose, tPose)
    tV.tRemotePose = tPose
    SyncActiveVehicleAliases(true)
    return true
  end
  -- Reliable vehicle events on 0x12 (k = "vehicle")
  if _tMsg.nType == c_nVehicleEventPacket and _tMsg.tData.k == "vehicle" then
    local tEv = Vehicles.ValidateEventPacket(_tMsg.tData)
    if tEv == nil then
      return true
    end
    -- C5: the host's live vehicle speed multiplier (only the host, slot 0, sets it; the snapshot carries it at join).
    if tEv.op == "vspd" then
      if (_tMsg.nSender or 0) == 0 and (Bridge.GetRole() == "client" or Bridge.IsLoopback()) and
        Bridge.SetHostVehSpeed ~= nil then
        Bridge.SetHostVehSpeed(tEv.pct)
      end
      return true
    end
    -- In solo loopback, never treat our own echoed seat packet as a separate friend locking our seat.
    if Bridge.IsLoopback() and (tEv.op == "seat" or tEv.op == "seats") then
      return true
    end
    local nSlot = _tMsg.nSender or 0
    local tV = ResolveVehicleByVid(tEv.vid, nSlot, tEv.x, tEv.y, tEv.z)
    if tV == nil and tEv.op ~= "seats" and not (tEv.op == "seat" and tEv.seat == 0) then
      RefreshVehicles()
      tV = ResolveVehicleByVid(tEv.vid, nSlot, tEv.x, tEv.y, tEv.z)
    end
    local bLegacyFallback = tV == nil and next(s.tVehicles) == nil and tEv.vid == nil
    local nVeh = tV ~= nil and tV.nVehicle or nil
    if tEv.op == "seat" or tEv.op == "seats" then
      if tEv.op == "seats" or tEv.seat == 0 then
        if type(s.tPendingRemoteSeats) == "table" then
          s.tPendingRemoteSeats[nSlot] = nil
        end
        local tDriverV = nil
        if tV ~= nil and tV.tSeats[1] ~= nil and tV.tSeats[1].peer == nSlot then
          tDriverV = tV
        else
          for _, tCand in pairs(s.tVehicles) do
            if tCand.tSeats[1] ~= nil and tCand.tSeats[1].peer == nSlot then
              tDriverV = tCand
              break
            end
          end
        end
        local bWasDriver = (tDriverV ~= nil) or (s.tSeats[1] ~= nil and s.tSeats[1].peer == nSlot)
        ClearPeerFromSeats(nSlot)
        if bWasDriver then
          s.tRemotePose = nil
          s.tSmoothPose = nil
        end
        if tEv.op == "seat" and tEv.seat == 0 and tEv.px ~= nil and tEv.py ~= nil and tEv.pz ~= nil then
          local tParkV = tDriverV or tV
          if tParkV ~= nil and not (s.nLocalSeat == 1 and s.sLocalVid == tParkV.sVid) then
            local tPark = {
              x = tEv.px / 100.0, y = tEv.py / 100.0, z = tEv.pz / 100.0,
              yaw = (tEv.pyaw or 0) / 1000.0, pitch = (tEv.ppitch or 0) / 1000.0, roll = (tEv.proll or 0) / 1000.0,
            }
            tParkV.tParkedPose = tPark
            if tParkV.nVehicle ~= nil then
              pcall(function()
                local trApi = WorldAPIs() and WorldAPIs().transform
                if trApi ~= nil and trApi.SetTransform ~= nil then
                  trApi:SetTransform(tParkV.nVehicle, PoseTransform(tPark.x, tPark.y, tPark.z, tPark.yaw, tPark.pitch, tPark.roll))
                end
              end)
            end
          end
        end
        if Presence.SetVehicleFriendOverride ~= nil then
          Presence.SetVehicleFriendOverride(nil, nSlot)
        end
        Log("friend exited vehicle")
        if tEv.op == "seats" then
          Vehicles.OnPeerConnected()
        end
      elseif tV ~= nil or bLegacyFallback then
        if type(s.tPendingRemoteSeats) == "table" then
          s.tPendingRemoteSeats[nSlot] = nil
        end
        ApplyRemoteSeatClaim(nSlot, tEv.seat, tV, bLegacyFallback)
      else
        -- Outpost may still be committing on receiver: buffer seat claim so RefreshVehicles binds it once spawned.
        if type(s.tPendingRemoteSeats) ~= "table" then
          s.tPendingRemoteSeats = {}
        end
        s.tPendingRemoteSeats[nSlot] = {seat = tEv.seat, vid = tEv.vid, rxAt = s.nClock or 0}
        LogVidMissOnce(tEv.vid, "seat")
      end
    elseif tEv.op == "lights" then
      local tSeats = tV ~= nil and tV.tSeats or (bLegacyFallback and s.tSeats or nil)
      -- Only honour a toggle from the peer who occupies Seat 1 (Driver) of THIS vehicle.
      if tSeats ~= nil and tSeats[1] ~= nil and tSeats[1].peer == nSlot then
        ApplyHeadlights(tEv.on, nVeh, tV)
      else
        Log("ignored headlight toggle from non-driver friend")
      end
    elseif tEv.op == "respawn" then
      if tV ~= nil and nVeh ~= nil then
        pcall(function()
          local tWorld = WorldAPIs()
          if tWorld ~= nil and tWorld.vehicles ~= nil and tWorld.vehicles.TeleportVehicleToSpawnPoint ~= nil then
            tWorld.vehicles:TeleportVehicleToSpawnPoint(nVeh)
          end
        end)
        tV.tRemotePose = nil
        tV.tSmoothPose = nil
        tV.tParkedPose = nil
        SyncActiveVehicleAliases()
      end
    elseif tEv.op == "recall" then
      if tV ~= nil and nVeh ~= nil and not (s.nLocalSeat == 1 and s.sLocalVid == tV.sVid) then
        pcall(function()
          local tWorld = WorldAPIs()
          if tEv.outpost and tWorld ~= nil and tWorld.vehicles ~= nil and
            tWorld.vehicles.TeleportVehicleToSpawnPoint ~= nil then
            tWorld.vehicles:TeleportVehicleToSpawnPoint(nVeh)
          elseif tWorld ~= nil and tWorld.transform ~= nil and tWorld.transform.SetTransform ~= nil then
            tWorld.transform:SetTransform(nVeh, PoseTransform(tEv.x, tEv.y, tEv.z, tEv.yaw, 0, 0))
          end
        end)
        tV.tRemotePose = nil
        tV.tSmoothPose = nil
        if tEv.outpost then
          tV.tParkedPose = nil
        elseif IsFinite(tEv.x) and IsFinite(tEv.y) and IsFinite(tEv.z) then
          tV.tParkedPose = {x = tEv.x, y = tEv.y, z = tEv.z, yaw = IsFinite(tEv.yaw) and tEv.yaw or 0, pitch = 0, roll = 0}
        end
        SyncActiveVehicleAliases()
      end
    end
    return true
  end
  return false
end

-- ---- public queries ------------------------------------------------------------------------------

Vehicles.HasVehicle = function()
  return s.bHasVehicle == true
end

Vehicles.IsLocalInVehicle = function()
  return s.nLocalSeat ~= nil
end

Vehicles.IsLocalPassenger = function()
  return s.nLocalSeat ~= nil and s.nLocalSeat >= 2 and s.nLocalSeat <= 4
end

Vehicles.GetLocalSeat = function()
  return s.nLocalSeat
end

Vehicles.GetVehicleKey = function(_nVeh)
  return VehicleKey(nil, _nVeh)
end

Vehicles.GetVehicles = function()
  RefreshVehicles()
  return s.tVehicles
end

Vehicles.IsSlotInAnyVehicle = function(_nSlot)
  if _nSlot == nil then
    return false
  end
  EnsureMultiTables()
  for _, tV in pairs(s.tVehicles) do
    for i = 1, 4 do
      if tV.tSeats[i] ~= nil and tV.tSeats[i].peer == _nSlot then
        return true
      end
    end
  end
  return false
end

Vehicles.GetFriendDriverForVehicle = function(_nVehicle)
  EnsureMultiTables()
  if _nVehicle ~= nil then
    local sVid = s.tEntToVid[_nVehicle]
    local tV = sVid ~= nil and s.tVehicles[sVid] or nil
    if tV ~= nil then
      return tV.tFriendDriver
    end
  end
  return s.tFriendDriver
end

-- Returns how many visible remote driver visuals currently exist for (_nVehicle, _nSlot):
-- SeatDriver motion-graph rig (0 or 1) + visible Presence tFriendBody (0 or 1). Must be 1 while driving solo (VEH-06).
Vehicles.CountVisibleDriverVisuals = function(_nVehicle, _nSlot)
  local nCount = 0
  local tFD = Vehicles.GetFriendDriverForVehicle(_nVehicle)
  if tFD ~= nil and tFD.nVehicle == _nVehicle and tFD.nAvatar ~= nil and tFD.co == nil then
    nCount = nCount + 1
  end
  local tFB = Presence.GetFriendBody ~= nil and Presence.GetFriendBody(_nSlot) or nil
  if tFB ~= nil and tFB.nAvatar ~= nil and tFB.bHidden ~= true then
    nCount = nCount + 1
  end
  return nCount
end

Vehicles.GetState = function()
  SyncActiveVehicleAliases()
  return s
end

Vehicles.GetSeatDefs = function()
  return c_tSeatDefs
end
