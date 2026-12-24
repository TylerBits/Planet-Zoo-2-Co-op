-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): several remote players at once (player table).
-- Solo: three made-up players (slots 1..3) are fed through Presence.OnPacket / Actions.OnPacket exactly as the network
-- path delivers them, with our own look; the loopback friend is slot 0. No network, so relay and roles are not covered.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local pcall = global.pcall
local pairs = global.pairs
local ipairs = global.ipairs
local table = global.table
local tostring = global.tostring
local coroutine = global.coroutine
local require = global.require
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  s.pl = nil -- per-run state (Register runs once per Autotest.Start)

  local c_tSlots = {1, 2, 3}

  local Presence = function()
    return require("PZ2Coop.Presence")
  end
  local Actions = function()
    return require("PZ2Coop.Actions")
  end

  local BodyPos = function(_nSlot)
    local tB = Presence().GetFriendBody(_nSlot)
    if tB == nil or tB.tParent == nil or tB.tParent.nId == nil then
      return nil
    end
    local bOk, x, z = pcall(function()
      local v = api.world.GetWorldAPIs().transform:CalculateWorldTransform(tB.tParent.nId):GetPos()
      return v:GetX(), v:GetZ()
    end)
    return bOk and x or nil, z
  end

  local BodyReady = function(_nSlot)
    local tB = Presence().GetFriendBody(_nSlot)
    return tB ~= nil and tB.nAvatar ~= nil and tB.tAnim ~= nil and tB.co ~= nil and coroutine.status(tB.co) == "dead"
  end

  -- Called every step: each player stands 3 m from the next, unless it has stopped sending.
  local Feed = function()
    for _, n in ipairs(c_tSlots) do
      if s.pl.tSilent[n] == nil then
        local x, z = s.pl.x + n * 3.0, s.pl.z + 6.0
        Presence().OnPacket({nType = 0x10, nSender = n, tData = {cx = x, cy = s.pl.y + 1.55, cz = z, px = x, py = s.pl.y,
          pz = z, yaw = 0, pitch = 0, m = 1}})
      end
    end
  end

  local StepStart = function()
    if s.pl == nil then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local x, z = vCam:GetX(), vCam:GetZ()
      s.pl = {x = x, z = z, y = H.RaycastGroundY(x, z, vCam:GetY()), tSilent = {}}
      require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {vStartingPos = vCam})
      return
    end
    local tLook = Presence().GetFriendAvatarData(0)
    if tLook ~= nil and not s.pl.bLooksSent then
      s.pl.bLooksSent = true
      for _, n in ipairs(c_tSlots) do
        Presence().OnPacket({nType = 0x12, nSender = n, tData = tLook})
      end
    end
    Feed()
    local bReady = s.pl.bLooksSent and BodyReady(0)
    for _, n in ipairs(c_tSlots) do
      bReady = bReady and BodyReady(n)
    end
    if not bReady and s.nStageTime < 30.0 then
      return
    end
    local tInfo, bOk, tSeen = {}, bReady == true, {}
    for _, n in ipairs(c_tSlots) do
      local tB = Presence().GetFriendBody(n)
      local x, z = BodyPos(n)
      local nOff = x and math.sqrt((x - s.pl.x - n * 3.0) ^ 2 + (z - s.pl.z - 6.0) ^ 2) or -1
      bOk = bOk and x ~= nil and nOff < 0.3 and not tSeen[tB.nAvatar]
      tSeen[tB and tB.nAvatar or 0] = true
      tInfo[#tInfo + 1] = string.format("slot%d avatar=%s off=%.2fm", n, tostring(tB and tB.nAvatar), nOff)
    end
    Record("pl_body_per_player", bOk, table.concat(tInfo, " | ") .. string.format(" t=%.1fs", s.nStageTime))
    local tPos, bLabels = {}, true
    for _, n in ipairs(c_tSlots) do
      local t = Presence().GetLabelPos(n)
      bLabels = bLabels and t ~= nil and math.abs(t.x - s.pl.x - n * 3.0) < 0.3
      tPos[#tPos + 1] = t and string.format("%.1f", t.x - s.pl.x) or "nil"
    end
    Record("pl_label_per_player", bLabels, "label x offsets " .. table.concat(tPos, ",") .. " (want 3,6,9)")
    SetStage("pl_seat")
  end

  local StepSeat = function()
    Feed()
    local pl = s.pl
    local nX, nZ = pl.x + 2 * 3.0 + 1.5, pl.z + 7.5
    if not pl.bSat then
      pl.bSat = true
      Actions().OnPacket({nType = 0x12, nSender = 2, tData = {k = "action", op = "sit", id = "bench", immediate = true,
        x = math.floor(nX * 100 + 0.5), y = math.floor(pl.y * 100 + 0.5), z = math.floor(nZ * 100 + 0.5), yaw = 0}})
      return
    end
    if s.nStageTime < 2.0 then
      return
    end
    local x2, z2 = BodyPos(2)
    local x1, z1 = BodyPos(1)
    local x3, z3 = BodyPos(3)
    local Off = function(_x, _z, _wx, _wz)
      return _x and math.sqrt((_x - _wx) ^ 2 + (_z - _wz) ^ 2) or -1
    end
    local o1, o2, o3 = Off(x1, z1, pl.x + 3.0, pl.z + 6.0), Off(x2, z2, nX, nZ), Off(x3, z3, pl.x + 9.0, pl.z + 6.0)
    local tA2, tA3 = Presence().GetFriendBody(2).tAnim, Presence().GetFriendBody(3).tAnim
    Record("pl_seat_one_player", o1 >= 0 and o1 < 0.3 and o2 >= 0 and o2 < 0.3 and o3 >= 0 and o3 < 0.3 and
      tA2.sOverrideSuffix ~= nil and tA3.sOverrideSuffix == nil, string.format(
      "seated slot2 off=%.2fm clip=%s | slot1 off=%.2fm | slot3 off=%.2fm clip=%s", o2, tostring(tA2.sOverrideSuffix), o1, o3,
      tostring(tA3.sOverrideSuffix)))
    Actions().OnPacket({nType = 0x12, nSender = 2, tData = {k = "action", op = "clear"}})
    pl.tSilent[3] = true
    pl.nGone = Presence().GetFriendBody(3).tParent.nId
    SetStage("pl_leave")
  end

  local StepLeave = function()
    Feed()
    local pl = s.pl
    local bStill = api.world.GetWorldAPIs().transform:HasTransform(pl.nGone) == true
    if s.nStageTime < 5.5 or (bStill and s.nStageTime < 9.0) then
      return
    end
    Record("pl_leave_one_player", not bStill and Presence().GetFriendBody(3) == nil and Presence().GetLabelPos(3) == nil and
      BodyReady(1) and BodyReady(2) and BodyReady(0), string.format("slot3 entity alive=%s label=%s | slot0 %s slot1 %s slot2 %s",
      tostring(bStill), tostring(Presence().GetLabelPos(3) ~= nil), tostring(BodyReady(0)), tostring(BodyReady(1)),
      tostring(BodyReady(2))))
    pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "Select")
    SetStage("pl_gate_build")
  end

  -- One habitat gate, several players: the game counts open requests, so each player may hold exactly one.
  -- Builds the gate with gate_probe's setup stage (it uses an existing gate when the zoo has one).
  local tGateSetup = require("PZ2Coop.AT_Gate_Probe").Register({s = s, Log = ctx.Log, Record = Record, Finish = ctx.Finish,
    SetStage = function(_sStage)
      SetStage(_sStage == "gp_open" and "pl_gate" or _sStage)
    end})

  local GateOpen = function()
    local bOk, n = pcall(function()
      return api.world.GetWorldAPIs().motiongraph:GetDataStreamValue(api.entity.FindEntityByName("GateModel", s.gp.nGateID),
        "GateOpen", "Gate")
    end)
    if not bOk or n == nil then
      return nil
    end
    return n >= 0.5
  end

  local SendGate = function(_nSlot, _bOpen)
    local v = s.gp.vPos
    Actions().OnPacket({nType = 0x12, nSender = _nSlot, tData = {k = "action", op = "gate", open = _bOpen,
      x = math.floor(v:GetX() * 100 + 0.5), y = math.floor(v:GetY() * 100 + 0.5), z = math.floor(v:GetZ() * 100 + 0.5)}})
  end

  local WalkThrough = function() -- metres walked of 3.2 straight through the gate
    local Vector3 = require("Vector3")
    local WalkingCamera = require("Components.Cameras.WalkingCamera")
    local v, f = s.gp.vPos, s.gp.vF
    local n = math.sqrt(f:GetX() ^ 2 + f:GetZ() ^ 2)
    local fx, fz = f:GetX() / n, f:GetZ() / n
    local vA = Vector3:new(v:GetX() - fx * 1.6, v:GetY() + 1.55, v:GetZ() - fz * 1.6)
    local vB = Vector3:new(v:GetX() + fx * 1.6, v:GetY() + 1.55, v:GetZ() + fz * 1.6)
    local r = WalkingCamera.SweepAndSlide(api.entity.FindEntityByName("MainPhysicsWorld"), vA, vB,
      WalkingCamera.GetCollisionFlags(true), 0.15, 4)
    return (r:GetX() - vA:GetX()) * fx + (r:GetZ() - vA:GetZ()) * fz
  end

  -- Each step runs, waits 3.5 s, then its result goes into pl.g[name].
  local tGateSteps = {
    {"start", function() end},
    {"open12", function() SendGate(1, true) SendGate(2, true) end},
    {"close1", function() SendGate(1, false) end},
    {"close2", function() SendGate(2, false) end},
    {"reopen", function() -- our own request; a player who never opened it must not take it away
      s.pl.Drain()
      api.world.GetWorldAPIs().attractions:RequestHabitatGateOpen(s.gp.nGateID)
    end},
    {"foreign", function() SendGate(1, false) end},
    {"ownclose", function() api.world.GetWorldAPIs().attractions:ReleaseHabitatGateOpenRequest(s.gp.nGateID) end},
    {"open3", function() s.pl.Drain() SendGate(3, true) end},
    {"leave3", function()
      local Bridge = require("PZ2Coop.Bridge")
      s.pl.fnHere = Bridge.IsPlayerHere
      Bridge.IsPlayerHere = function(_n, ...)
        return _n ~= 3 and s.pl.fnHere(_n, ...)
      end
    end},
  }

  local StepGate = function()
    local pl = s.pl
    if pl.g == nil then
      pl.g, pl.i, pl.nAt = {}, 0, -10
      pl.Drain = function() -- a leaked request from one case must not fail the next
        if GateOpen() then
          api.world.GetWorldAPIs().attractions:ReleaseHabitatGateOpenRequest(s.gp.nGateID)
        end
      end
    end
    if s.nStageTime - pl.nAt < 3.5 then
      return
    end
    local tStep = tGateSteps[pl.i]
    if tStep ~= nil then
      local bOk, nWalk = pcall(WalkThrough)
      pl.g[tStep[1]] = {open = GateOpen(), walk = bOk and nWalk or -1}
    end
    pl.i, pl.nAt = pl.i + 1, s.nStageTime
    if tGateSteps[pl.i] ~= nil then
      tGateSteps[pl.i][2]()
      return
    end
    require("PZ2Coop.Bridge").IsPlayerHere = pl.fnHere
    local g = pl.g
    Record("pl_gate_shared", g.start.open == false and g.open12.open == true and g.close1.open == true and g.close2.open == false,
      string.format("start=%s open12=%s close1=%s close2=%s", tostring(g.start.open), tostring(g.open12.open),
      tostring(g.close1.open), tostring(g.close2.open)))
    Record("pl_gate_foreign_close", g.reopen.open == true and g.foreign.open == true and g.ownclose.open == false,
      string.format("ours=%s afterForeignClose=%s afterOurClose=%s", tostring(g.reopen.open), tostring(g.foreign.open),
      tostring(g.ownclose.open)))
    Record("pl_gate_leave", g.open3.open == true and g.leave3.open == false and g.open3.walk >= 3.1 and g.leave3.walk < 2.0,
      string.format("open=%s walk=%.2f/3.20 | afterLeave open=%s walk=%.2f/3.20", tostring(g.open3.open), g.open3.walk,
      tostring(g.leave3.open), g.leave3.walk))
    SetStage("pl_guest_strict")
  end

  local CurrentUI = function()
    local bOk, sM = pcall(function()
      local BaseUIMode = require("Editors.Shared.BaseUIMode")
      return api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentModeName(BaseUIMode.GetModeHelperEntity())
    end)
    return bOk and sM or nil
  end

  local StepGuestStrict = function()
    local pl = s.pl
    local Bridge = require("PZ2Coop.Bridge")
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    if pl.gsStep == nil then
      pl.gsStep = 1
      pl.gsAt = s.nStageTime
      pcall(BaseUIMode.SetNewMode, "Select")
      return
    end
    if pl.gsStep == 1 and s.nStageTime - pl.gsAt >= 0.4 then
      pl.gsStep = 2
      pl.gsAt = s.nStageTime
      Bridge.SetStrictGuestOverride(true)
      Presence().EnforceStrictGuestMode(false)
      return
    end
    if pl.gsStep == 2 and s.nStageTime - pl.gsAt >= 0.6 then
      pl.gsModeAfterLock = CurrentUI()
      -- Attempt blocked transitions: Select, Terrain, and Standard free-cam.
      pcall(BaseUIMode.SetNewMode, "Select")
      pcall(BaseUIMode.SetNewMode, "Terrain")
      pcall(function() api.world.GetWorldAPIs().CameraModeManager:RequestMode("Standard", {}) end)
      pl.gsStep = 3
      pl.gsAt = s.nStageTime
      return
    end
    if pl.gsStep == 3 and s.nStageTime - pl.gsAt >= 0.6 then
      local sAfterBlocked = CurrentUI()
      Record("pl_guest_strict_lock", pl.gsModeAfterLock == "WalkingCamera" and sAfterBlocked == "WalkingCamera",
        string.format("afterLock=%s afterBlocked=%s", tostring(pl.gsModeAfterLock), tostring(sAfterBlocked)))
      SetStage("pl_guest_entrance")
    end
  end

  local StepGuestEntrance = function()
    local pl = s.pl
    local Bridge = require("PZ2Coop.Bridge")
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    if pl.geStep == nil then
      pl.geStep = 1
      pl.geAt = s.nStageTime
      local bOk, vEnt = Presence().TeleportToEntrance()
      pl.geEntOk = bOk == true
      pl.geEntPos = vEnt
      return
    end
    if pl.geStep == 1 and s.nStageTime - pl.geAt >= 0.7 then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local nDist = -1
      if vCam ~= nil and pl.geEntPos ~= nil then
        local dx = vCam:GetX() - pl.geEntPos:GetX()
        local dz = vCam:GetZ() - pl.geEntPos:GetZ()
        nDist = math.sqrt(dx * dx + dz * dz)
      end
      local sMode = CurrentUI()
      Record("pl_guest_entrance_spawn", pl.geEntOk and sMode == "WalkingCamera" and nDist >= 0 and nDist < 1.5,
        string.format("ok=%s mode=%s dist=%.2fm", tostring(pl.geEntOk), tostring(sMode), nDist))
      -- Unlock back to builder and verify Select mode works again.
      Bridge.SetStrictGuestOverride(false)
      pcall(BaseUIMode.SetNewMode, "Select")
      pl.geStep = 2
      pl.geAt = s.nStageTime
      return
    end
    if pl.geStep == 2 and s.nStageTime - pl.geAt >= 0.6 then
      local sUnlocked = CurrentUI()
      Bridge.SetStrictGuestOverride(nil)
      Record("pl_guest_unlock_builder", sUnlocked == "Select", "mode=" .. tostring(sUnlocked))
      SetStage("pl_guest_relocate")
    end
  end

  local StepGuestRelocate = function()
    local pl = s.pl
    local Bridge = require("PZ2Coop.Bridge")
    Feed()
    if pl.grStep == nil then
      pl.grStep = 1
      pl.grAt = s.nStageTime
      -- 1. Verify host-only trust boundary on relocate op.
      pl.grSpoofBlocked = Bridge.IsMessageAllowedFromSender({
        nType = 0x12, nSender = 1, tData = {k = "session", op = "relocate", slot = 1, x = 0, y = 0, z = 0}
      }) == false
      pl.grHostAllowed = Bridge.IsMessageAllowedFromSender({
        nType = 0x12, nSender = 0, tData = {k = "session", op = "relocate", slot = 1, x = 0, y = 0, z = 0}
      }) == true
      -- 2. Verify Host drag start & cancel on walking peer (slot 1).
      local bStarted = Presence().StartDragGuest(1)
      local bHasState = Presence().GetDragState() ~= nil
      Presence().CancelDragGuest("autotest")
      local bCleared = Presence().GetDragState() == nil
      pl.grDragOk = bStarted == true and bHasState == true and bCleared == true
      -- 3. Enter WalkingCamera and send a loopback host relocate packet.
      local Vector3 = require("Vector3")
      local vStart = Vector3:new(pl.x, pl.y + 1.55, pl.z)
      pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "WalkingCamera", {vStartingPos = vStart})
      return
    end
    if pl.grStep == 1 and s.nStageTime - pl.grAt >= 0.6 then
      pl.grStep = 2
      pl.grAt = s.nStageTime
      pl.grTx = pl.x + 4.0
      pl.grTz = pl.z + 4.0
      pl.grTy = H.RaycastGroundY(pl.grTx, pl.grTz, pl.y + 5.0)
      Bridge.SendPacket(0x12, nil, {
        k = "session", op = "relocate", slot = 0,
        x = math.floor(pl.grTx * 100 + 0.5),
        y = math.floor(pl.grTy * 100 + 0.5),
        z = math.floor(pl.grTz * 100 + 0.5),
        yaw = 500,
      })
      return
    end
    if pl.grStep == 2 and s.nStageTime - pl.grAt >= 0.7 then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      local nOff = -1
      if vCam ~= nil then
        local dx, dz = vCam:GetX() - pl.grTx, vCam:GetZ() - pl.grTz
        nOff = math.sqrt(dx * dx + dz * dz)
      end
      Record("pl_guest_relocate", pl.grSpoofBlocked and pl.grHostAllowed and pl.grDragOk and nOff >= 0 and nOff < 1.0,
        string.format("spoofBlocked=%s hostAllowed=%s dragOk=%s off=%.2fm",
          tostring(pl.grSpoofBlocked), tostring(pl.grHostAllowed), tostring(pl.grDragOk), nOff))
      SetStage("pl_hub_trip")
    end
  end

  -- 12-player session stress: host + 3 builders (slots 1..3) + 8 guests (slots 4..11) = 11 remote avatars at once.
  local c_tCrowdSlots = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}
  local CrowdXY = function(pl, n)
    local nCol = (n - 1) % 4
    local nRow = math.floor((n - 1) / 4)
    return pl.x + (nCol + 1) * 3.0, pl.z + 6.0 + nRow * 3.0
  end
  -- UI-06: real zoo -> hub -> zoo trip (what Tab does) as a builder, then as a strict guest. The park does not update
  -- while the hub is open, so the hub's own HUD goes back after 3 s, through the same cover the Return button uses.
  local StepHubTrip = function()
    local pl = s.pl
    local Bridge = require("PZ2Coop.Bridge")
    local cmm = api.world.GetWorldAPIs().CameraModeManager
    if pl.htStep == nil then
      pl.htStep, pl.htAt, pl.htRun, pl.htVisits = 1, s.nStageTime, 1, 0
      local StartScreenHUD = require("StartScreen.Shared.StartScreenHUD")
      pl.htHud, pl.htOrig, pl.htOrigShow = StartScreenHUD, StartScreenHUD.Activate, StartScreenHUD.UpdateDisplay
      StartScreenHUD.Activate = function(self, ...)
        pl.htLeaveIn = 3.0
        return pl.htOrig(self, ...)
      end
      StartScreenHUD.UpdateDisplay = function(self, ...)
        if pl.htLeaveIn ~= nil and not api.game.IsInWorldSwitch() then
          pl.htLeaveIn = pl.htLeaveIn - api.time.GetDeltaTimeUnscaled()
          if pl.htLeaveIn <= 0 then
            pl.htLeaveIn = nil
            pl.htVisits = pl.htVisits + 1
            self.oWorldTransitionScreen:ShowWorldTransition(true)
          end
        end
        return pl.htOrigShow(self, ...)
      end
      return
    end
    local bGuest = pl.htRun == 2
    local sName = bGuest and "pl_hub_trip_guest" or "pl_hub_trip_builder"
    local nWait = s.nStageTime - pl.htAt
    if pl.htStep == 1 and nWait >= 0.5 then
      Bridge.SetStrictGuestOverride(bGuest)
      require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCamera", {vStartingPos = cmm:GetPosYPRZoom()})
      pl.htStep, pl.htAt = 2, s.nStageTime
    elseif pl.htStep == 2 and nWait >= 1.5 then
      local v = cmm:GetPosYPRZoom()
      pl.htX, pl.htZ, pl.htSeen = v:GetX(), v:GetZ(), pl.htVisits
      pl.htModeBefore = CurrentUI()
      local tBody = Presence().GetOwnBody()
      pl.htBody = tBody ~= nil and tBody.nAvatar or nil
      pl.htGone = 0
      api.world.GetScript(api.world.GetActive()):GetHUD():OnWorldTransition_OpenHUB()
      pl.htStep, pl.htAt = 3, s.nStageTime
    elseif pl.htStep == 3 and (pl.htVisits > pl.htSeen or nWait >= 20.0) then
      pl.htStep, pl.htAt = 4, s.nStageTime
    elseif pl.htStep == 4 and nWait < 2.0 then
      -- UI-07: the own body stays through Tab and back, instead of being missing while it is built again.
      local tBody = Presence().GetOwnBody()
      if pl.htBody ~= nil and (tBody == nil or tBody.nAvatar ~= pl.htBody) then
        pl.htGone = pl.htGone + 1
      end
    elseif pl.htStep == 4 and nWait >= 2.0 then
      Record(bGuest and "pl_hub_body_kept_guest" or "pl_hub_body_kept_builder", pl.htBody ~= nil and pl.htGone == 0,
        string.format("body=%s frames without it after the return=%d", tostring(pl.htBody), pl.htGone))
      local v = cmm:GetPosYPRZoom()
      local nOff = math.sqrt((v:GetX() - pl.htX) ^ 2 + (v:GetZ() - pl.htZ) ^ 2)
      local sMode, bVisited = CurrentUI(), pl.htVisits > pl.htSeen
      Record(sName, bVisited and pl.htModeBefore == "WalkingCamera" and sMode == "WalkingCamera" and nOff < 1.0,
        string.format("hub=%s before=%s after=%s off=%.2fm", tostring(bVisited), tostring(pl.htModeBefore),
          tostring(sMode), nOff))
      if not bGuest and bVisited then
        pl.htRun, pl.htStep, pl.htAt = 2, 1, s.nStageTime
        return
      end
      pl.htHud.Activate, pl.htHud.UpdateDisplay = pl.htOrig, pl.htOrigShow
      Bridge.SetStrictGuestOverride(nil)
      SetStage("pl_crowd_12p")
    end
  end

  local StepCrowd12p = function()
    local pl = s.pl
    if not pl.bCrowdInit then
      pl.bCrowdInit = true
      require("PZ2Coop.Bridge").SetStrictGuestOverride(nil)
      local tLook = Presence().GetFriendAvatarData(0)
      if tLook ~= nil then
        for _, n in ipairs(c_tCrowdSlots) do
          Presence().OnPacket({nType = 0x12, nSender = n, tData = tLook})
        end
      end
    end
    for _, n in ipairs(c_tCrowdSlots) do
      local x, z = CrowdXY(pl, n)
      Presence().OnPacket({nType = 0x10, nSender = n, tData = {
        cx = x, cy = pl.y + 1.55, cz = z, px = x, py = pl.y, pz = z, yaw = 0, pitch = 0, m = 1,
      }})
    end
    local nReady = 0
    for _, n in ipairs(c_tCrowdSlots) do
      if BodyReady(n) then
        nReady = nReady + 1
      end
    end
    if nReady < #c_tCrowdSlots and s.nStageTime < 25.0 then
      return
    end
    local bOk, nDistinct, nLabels = nReady == #c_tCrowdSlots, 0, 0
    local tSeen = {}
    for _, n in ipairs(c_tCrowdSlots) do
      local tB = Presence().GetFriendBody(n)
      local x, z = BodyPos(n)
      local wx, wz = CrowdXY(pl, n)
      local nOff = x and math.sqrt((x - wx) ^ 2 + (z - wz) ^ 2) or -1
      if tB ~= nil and tB.nAvatar ~= nil and not tSeen[tB.nAvatar] then
        tSeen[tB.nAvatar] = true
        nDistinct = nDistinct + 1
      end
      local tL = Presence().GetLabelPos(n)
      if tL ~= nil and math.abs(tL.x - wx) < 0.6 then
        nLabels = nLabels + 1
      end
      bOk = bOk and x ~= nil and nOff >= 0 and nOff < 0.6
    end
    bOk = bOk and nDistinct == #c_tCrowdSlots and nLabels == #c_tCrowdSlots
    Record("pl_crowd_12p", bOk, string.format("ready=%d/%d distinct=%d labels=%d t=%.1fs",
      nReady, #c_tCrowdSlots, nDistinct, nLabels, s.nStageTime))
    SetStage("pl_cleanup")
  end

  local StepCleanup = function()
    if not s.pl.bCleaned then
      s.pl.bCleaned = true
      require("PZ2Coop.Bridge").SetStrictGuestOverride(nil)
      pcall(require("Editors.Shared.BaseUIMode").SetNewMode, "Select")
    elseif s.nStageTime >= 6.0 then -- the made-up players time out
      local Bridge = require("PZ2Coop.Bridge")
      Bridge.SetLoopback(false) -- the branch a real session takes
      local bOk, bHere = pcall(Bridge.IsPlayerHere, 2)
      Record("pl_here_without_loopback", bOk and bHere == true, tostring(bHere))
      -- AVA-03/AVA-08: real non-loopback host path for GetHostHideTags() (previously crashed on nil global Session).
      local tPrefs = Bridge.GetPrefs()
      local bPrevHide = tPrefs.host_hide_tags
      tPrefs.host_hide_tags = false
      local bOkOff, bValOff = pcall(Bridge.GetHostHideTags)
      tPrefs.host_hide_tags = true
      local bOkOn, bValOn = pcall(Bridge.GetHostHideTags)
      tPrefs.host_hide_tags = bPrevHide
      Record("pl_host_hide_tags_non_loopback", bOkOff and bValOff == false and bOkOn and bValOn == true,
        string.format("off=(%s,%s) on=(%s,%s)", tostring(bOkOff), tostring(bValOff), tostring(bOkOn), tostring(bValOn)))
      SetStage("cleanup")
    end
  end

  return {
    pl_start = StepStart,
    pl_seat = StepSeat,
    pl_leave = StepLeave,
    pl_gate_build = tGateSetup.gp_setup,
    pl_gate = StepGate,
    pl_guest_strict = StepGuestStrict,
    pl_guest_entrance = StepGuestEntrance,
    pl_guest_relocate = StepGuestRelocate,
    pl_hub_trip = StepHubTrip,
    pl_crowd_12p = StepCrowd12p,
    pl_cleanup = StepCleanup,
  }
end
