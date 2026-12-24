-- Autotest plan module (loaded lazily by pz2coop.autotest.lua). Plan "outpost_move" (CRS-03, reports #29 #32 #33 #34): a
-- friend moves or deletes a Research Outpost while a player sits in its car. All four games aborted inside the commit.
-- The own outpost is placed through the editor; its sent packet is replayed as the friend's (a move is a delete and a
-- place with the same mv, applied in one change). Then the own player moves and deletes it with the friend in the car.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local pcall = global.pcall
local pairs = global.pairs
local tostring = global.tostring
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_nFriend = 1
local c_nPlaceCap = 40.0
local c_nSeatCap = 12.0
local c_nMoveWait = 8.0
local c_nMoveCm = 2500 -- 25 m

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.om = nil

  local Vehicles = function()
    return require("PZ2Coop.Vehicles")
  end

  local HasCar = function(_nVeh)
    return _nVeh ~= nil and api.world.GetWorldAPIs().transform:HasTransform(_nVeh) == true
  end

  -- The one live car, how many there are, and its record.
  local Car = function()
    local tCar, n = nil, 0
    for _, t in pairs(Vehicles().GetVehicles()) do
      if HasCar(t.nVehicle) then
        tCar, n = t, n + 1
      end
    end
    return tCar, n
  end

  local Friend = function(_nType, _tData, _sFile)
    Bridge.InjectMsgForTest({sKind = "packet", nType = _nType, nSender = c_nFriend, tData = _tData, sFile = _sFile})
  end

  local CopyPlace = function()
    local t = {}
    for k, v in pairs(s.om.tPlace) do
      t[k] = v
    end
    return t
  end

  -- The friend moves the outpost by _nDx cm.
  local MoveOutpost = function(_nDx)
    local om = s.om
    om.nMv = (om.nMv or 7000) + 1
    local tNew = CopyPlace()
    tNew.x, tNew.mv, tNew.b, tNew.q = tNew.x + _nDx, om.nMv, nil, nil
    Friend(0x21, {h = 0, x = om.tPlace.x, y = om.tPlace.y, z = om.tPlace.z, ex = om.tPlace.ex, ez = om.tPlace.ez, r = 600,
      mv = om.nMv})
    Friend(0x20, tNew, om.sFile)
    om.tPlace = tNew
  end

  local Begin = function()
    local om = {sPhase = "place", nAt = s.nStageTime, fnSend = Bridge.SendPacket}
    s.om = om
    Bridge.SendPacket = function(_nType, _sFile, _tData)
      if _nType == 0x20 and type(_tData) == "table" then
        Log("outpost_move: sent k=" .. tostring(_tData.k) .. " n=" .. tostring(_tData.n) .. " file=" .. tostring(_sFile))
        if _sFile ~= nil and om.sPhase == "place" then
          om.tPlace, om.sFile = _tData, Bridge.GetPrefix() .. _sFile
        end
      end
      return om.fnSend(_nType, _sFile, _tData)
    end
    Bridge.InjectMsgForTest({sKind = "event", tData = {event = "players", self = 0, list = {
      {slot = 0, role = "host", id = "1", name = "Host"},
      {slot = c_nFriend, role = "builder", id = "76561197960265730", name = "Scripted Friend"}}}})
    local tWorld = api.world.GetWorldAPIs()
    local vCam = tWorld.CameraModeManager:GetPosYPRZoom()
    local x, z = vCam:GetX() + 40, vCam:GetZ() + 40
    local y = H.RaycastGroundY(x, z, 0)
    local BaseEditMode = require("Editors.Shared.BaseEditMode")
    local mode = tWorld.ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
    om.bAsked = mode:RequestUndoOperation(function(clh)
      local Vector3, TransformQ = require("Vector3"), require("TransformQ")
      local Edit = require("Editors.Scenery.SceneryEditHelper")
      -- A group (outpost and a prop), as in the reports: it is sent as a blueprint file.
      local group = Edit.Yielding_CreateNewPart_Group(clh, api.world.GetWorldAPIs().scenery_group.GroupType_Scenery)
      local mo = Edit.Yielding_CreateNewPart_Scenery(clh, "FAC_Wild_ResearchOutpost")
      mo:SetTransform(TransformQ.Identity:WithPos(Vector3:new(x, y, z)), {})
      group:AddMember(mo)
      local prop = Edit.Yielding_CreateNewPart_Scenery(clh, "en_melon")
      prop:SetTransform(TransformQ.Identity:WithPos(Vector3:new(x - 9, H.RaycastGroundY(x - 9, z, 0), z)), {})
      group:AddMember(prop)
    end, true, function() end) == true
  end

  local End = function()
    Bridge.SendPacket = s.om.fnSend
    pcall(function() require("Editors.Shared.BaseUIMode").SetNewMode("Select") end)
    SetStage("cleanup")
  end

  local Sit = function()
    local tCar = Car()
    s.om.nOld = tCar.nVehicle
    require("Editors.Shared.BaseUIMode").SetNewMode("DriveVehicle", {nVehicle = tCar.nVehicle, nSeat = 1,
      bThirdPersonCamera = true})
  end

  -- Our own saved avatar, given back as the friend's (Presence.ReadOwnAvatar).
  local OwnLook = function()
    local GameDatabase = require("Database.GameDatabase")
    local tSaved = GameDatabase.GetPlayer(GameDatabase.GetPlayerKey(api.player.GetGameOwner())):GetMainAvatarData()
    return tSaved and require("StartScreen.Shared.StartScreenAvatar").AvatarVersionCheck(tSaved.tData)
  end

  local FriendSits = function(_tCar)
    Friend(0x12, {k = "vehicle", op = "seat", seat = 1, vid = _tCar.sVid})
  end

  local HasRig = function(_tCar)
    return _tCar ~= nil and _tCar.tFriendDriver ~= nil and _tCar.tFriendDriver.nAvatar ~= nil
  end

  -- The own player's edit of the outpost, by the game's own helpers: moved by _nDx m, or deleted (nil).
  local OwnEdit = function(_nDx)
    local tWorld = api.world.GetWorldAPIs()
    local t = s.om.tPlace
    local obj = require("PZ2Coop.BuildSync").FindNear({x = t.x, y = t.y, z = t.z, r = 6000}, true)
    local mode = tWorld.ModeHelperComponent:GetCurrentMode(require("Editors.Shared.BaseEditMode").GetModeHelperEntity())
    local bAsked = obj ~= nil and mode:RequestUndoOperation(function(clh)
      local Edit = require("Editors.Scenery.SceneryEditHelper")
      local partSet = tWorld.scenery:CreateBuildingPartSet()
      partSet:Add(obj)
      local composite = clh:CreateCompositeObject({})
      if _nDx == nil then
        Edit.NonYielding_AddSelectionToDestroyIntoCompositeObject(clh, composite, partSet)
        Edit.Yielding_DestroyCompositeContents(tWorld, clh, composite)
        return
      end
      Edit.Yielding_AddSelectionToCompositeObject(clh, composite, partSet)
      composite:SetCompositeOriginToOBBCentre()
      local v = composite:GetPosition()
      composite:SetTransform(require("TransformQ").Identity:WithPos(
        require("Vector3"):new(v:GetX() + _nDx, v:GetY(), v:GetZ())), {})
    end, true, function() end) == true
    Log(string.format("outpost_move: own edit dx=%s obj=%s asked=%s", tostring(_nDx), tostring(obj), tostring(bAsked)))
    if _nDx ~= nil then
      t.x = t.x + _nDx * 100
    end
  end

  local Go = function(_sPhase)
    s.om.sPhase, s.om.nAt = _sPhase, s.nStageTime
  end

  -- After a move: the old car is gone, one new car stands, nobody sits in a car that does not exist.
  local MoveResult = function(_sCheck)
    local tCar, n = Car()
    local bOldGone = not HasCar(s.om.nOld)
    Record(_sCheck, bOldGone and n == 1 and not Vehicles().IsLocalInVehicle(), string.format(
      "old car gone=%s cars=%d new=%s localInVehicle=%s", tostring(bOldGone), n, tostring(tCar and tCar.nVehicle),
      tostring(Vehicles().IsLocalInVehicle())))
  end

  local StepRun = function()
    local om = s.om
    if om == nil then
      return Begin()
    end
    local nT = s.nStageTime - om.nAt
    local tCar, n = Car()
    if om.sPhase == "place" then
      if om.sFile ~= nil and n == 1 then
        om.nLiveAt = om.nLiveAt or s.nStageTime
      else
        om.nLiveAt = nil
      end
      if om.nLiveAt ~= nil and s.nStageTime - om.nLiveAt >= 3.0 then
        Record("om_outpost_placed", true, "file=" .. tostring(om.sFile) .. " car=" .. tostring(tCar.nVehicle))
        Sit()
        Go("seated")
      elseif nT >= c_nPlaceCap then
        Record("om_outpost_placed", false, string.format("asked=%s file=%s cars=%d", tostring(om.bAsked), tostring(om.sFile), n))
        End()
      end
    elseif om.sPhase == "seated" then
      if (Vehicles().IsLocalInVehicle() and nT >= 4.0) or nT >= c_nSeatCap then
        om.bSat = Vehicles().IsLocalInVehicle()
        Record("om_local_seated", om.bSat == true, "seat=" .. tostring(Vehicles().GetLocalSeat()))
        MoveOutpost(c_nMoveCm)
        Go("moved_local")
      end
    elseif om.sPhase == "moved_local" then
      if nT >= c_nMoveWait then
        MoveResult("om_move_while_local_drives")
        if tCar == nil then
          return End()
        end
        om.nOld = tCar.nVehicle
        local bOk, tLook = pcall(OwnLook)
        Log("outpost_move: look " .. tostring(bOk) .. " " .. tostring(tLook))
        om.bLook = bOk and tLook ~= nil
        if om.bLook then
          Friend(0x12, tLook)
        end
        FriendSits(tCar)
        Go("friend_seated")
      end
    elseif om.sPhase == "friend_seated" then
      if (HasRig(tCar) and nT >= 4.0) or nT >= c_nSeatCap then
        Record("om_friend_seated", HasRig(tCar), "look=" .. tostring(om.bLook))
        MoveOutpost(-c_nMoveCm)
        Go("moved_friend")
      end
    elseif om.sPhase == "moved_friend" then
      if nT >= c_nMoveWait then
        MoveResult("om_move_while_friend_drives")
        if tCar == nil then
          return End()
        end
        require("Editors.Shared.BaseUIMode").SetNewMode("Select") -- walking has no edits
        FriendSits(tCar)
        Go("own_move")
      end
    elseif om.sPhase == "own_move" then
      if (HasRig(tCar) and nT >= 4.0) or nT >= c_nSeatCap then
        Record("om_friend_seated_own_move", HasRig(tCar), "cars=" .. n)
        OwnEdit(6)
        Go("own_moved")
      end
    elseif om.sPhase == "own_moved" then
      if nT >= c_nMoveWait then
        Record("om_own_move_while_friend_drives", n == 1, "cars=" .. n)
        if tCar == nil then
          return End()
        end
        FriendSits(tCar)
        Go("own_delete")
      end
    elseif om.sPhase == "own_delete" then
      if (HasRig(tCar) and nT >= 4.0) or nT >= c_nSeatCap then
        Record("om_friend_seated_own_delete", HasRig(tCar), "cars=" .. n)
        OwnEdit(nil)
        Go("own_deleted")
      end
    elseif om.sPhase == "own_deleted" then
      if nT >= c_nMoveWait then
        Record("om_own_delete_while_friend_drives", n == 0, "cars=" .. n)
        local tNew = CopyPlace()
        tNew.mv, tNew.b, tNew.q = nil, nil, nil
        Friend(0x20, tNew, om.sFile)
        Go("placed_again")
      end
    elseif om.sPhase == "placed_again" then
      if (n == 1 and nT >= 5.0) or nT >= c_nPlaceCap then
        Record("om_friend_places_again", n == 1, "cars=" .. n)
        if tCar == nil then
          return End()
        end
        Sit()
        Go("seated_again")
      end
    elseif om.sPhase == "seated_again" then
      if (Vehicles().IsLocalInVehicle() and nT >= 4.0) or nT >= c_nSeatCap then
        local t = om.tPlace
        Friend(0x21, {h = 0, x = t.x, y = t.y, z = t.z, ex = t.ex, ez = t.ez, r = 600})
        Go("deleted")
      end
    elseif om.sPhase == "deleted" then
      if nT >= c_nMoveWait then
        Record("om_delete_while_local_drives", n == 0 and not Vehicles().IsLocalInVehicle(), string.format(
          "cars=%d localInVehicle=%s", n, tostring(Vehicles().IsLocalInVehicle())))
        End()
      end
    end
  end

  return {om_run = StepRun}
end
