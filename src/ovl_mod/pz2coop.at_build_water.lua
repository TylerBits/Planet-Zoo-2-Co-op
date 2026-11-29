-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): batch 4 building & water (BLD-01..06).
-- Solo host with loopback, so every sent build packet comes back as the friend's packet 50 m east. Each part case
-- commits one part the way the placement tool does (CreateNewPart in the active editor's change list) and counts
-- the copies at the sender's spot and at the mirror spot:
--   bw_bench / bw_table      path-extra decorations (benches, picnic tables) must reach the friend (BLD-02)
--   bw_shop                  a shop facility must reach the friend (BLD-03)
--   bw_shop_walking          the same while the player is on foot (EmptyEditMode receives the friend's shop)
--   bw_shop_replay           on foot, the shop's own sent packet replayed at the sender's spot after the original is
--                            removed: the 2-PC case on identical ground (the +50 m mirror can land in a Career habitat)
--   bw_scale_place / _edit   a part placed at scale 1.6, then re-scaled to 0.8, must match on the friend's copy (BLD-01)
--   bw_pump_place / _edit    moving a water filter must leave exactly one copy at the new spot, still there 6 s
--                            later (BLD-05: it appeared, then vanished)
--   bw_screen / _texture     a custom screen, then a provided image put on it, must show the same image (BLD-06)
--   bw_sign / _text          a text sign, then its text edited, must show the same text (BLD-06)
--   bw_pipe                  two plumbing junctions joined by a pipe must exist joined on the friend's side, and
--                            deleting one junction must delete the friend's (BLD-04, water treatment network)
--   bw_no_echo               nothing the friend's copies caused was sent back (rule 2): no packet of the plan
--                            addresses the mirror side
local global = _G
local api = global.api
local string = global.string
local math = global.math
local ipairs = global.ipairs
local pairs = global.pairs
local next = global.next
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local select = global.select
local table = global.table
local coroutine = global.coroutine
local Bridge = require("PZ2Coop.Bridge")
local H = require("PZ2Coop.AT_Helpers")

local Plan = module(...)

local c_nMirrorDxM = 50 -- Bridge c_nLoopOffsetCm
local c_nSpacingM = 24
local c_nWait = 20.0
local c_nStable = 6.0
local c_nMoveM = 4
local c_sSignText = "PZ2Coop sign 42"

-- sEdit: what the second commit changes on the placed part (scale / move / texture / text).
local c_tCases = {
  {sName = "bw_bench", sPart = "SO_Bench_01"},
  {sName = "bw_table", sPart = "SO_PicnicTable"},
  {sName = "bw_shop", sPart = "FAC_Guest_BerniesBakes"},
  {sName = "bw_shop_walking", sPart = "FAC_Guest_BerniesBakes", bWalk = true},
  {sName = "bw_shop_replay", sPart = "FAC_Guest_BerniesBakes", bWalk = true, bReplay = true},
  {sName = "bw_scale_place", sPart = "PL_WaterButt", nScale = 1.6, sEdit = "scale", nEditScale = 0.8,
    sEditName = "bw_scale_edit"},
  {sName = "bw_pump_place", sPart = "FAC_Utility_WaterFilter", sEdit = "move", sEditName = "bw_pump_edit"},
  {sName = "bw_screen", sPart = "FAC_Guest_CustomScreen_Panel_2m", sEdit = "texture", sEditName = "bw_screen_texture"},
  {sName = "bw_sign", sPart = "LEG_AO_TextEdit_Sign_01", sEdit = "text", sEditName = "bw_sign_text"},
  {sName = "bw_pipe", bPipe = true},
}

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.bw = nil -- per-run state (Register runs once per Autotest.Start)

  local Flags = function()
    local sp = api.world.GetWorldAPIs().spatial
    local n = 0
    for _, f in ipairs({"Flag_Scenery", "Flag_NonStaticScenery", "Flag_Facility", "Flag_PathExtra", "Flag_Plumbing"}) do
      if type(sp[f]) == "number" then
        n = n | sp[f]
      end
    end
    return n
  end

  -- Placement part IDs named _sName whose origin lies within 1.5 m (xz) of the point -> {pid = scale}. The query
  -- sphere is wide because it hits by bounds (a facility's footprint reaches metres past its origin).
  local PartsNear = function(_sName, _x, _y, _z)
    local Vector3 = require("Vector3")
    local tWorld = api.world.GetWorldAPIs()
    local sp, pup = tWorld.spatial, tWorld.scenery_puppets
    local t, n = {}, 0
    for _, e in ipairs(sp:SphereQuery(Vector3:new(_x, _y, _z), 10, Flags(), 0, 512) or {}) do
      local bOk, nPid = pcall(pup.EntityIDToPlacementID, pup, e)
      local sRes = bOk and nPid ~= nil and tostring((tWorld.placement:GetPartResourceName(nPid))) or ""
      local bNear = false
      if sRes ~= "" then
        pcall(function()
          local v = tWorld.transform:CalculateWorldTransform(pup:PlacementIDToEntityID(nPid)):GetPos()
          bNear = (v:GetX() - _x) ^ 2 + (v:GetZ() - _z) ^ 2 <= 1.5 * 1.5
        end)
      end
      if bNear and t[nPid] == nil and string.lower(sRes) == string.lower(_sName) then
        s.tBwRes = s.tBwRes or {}
        s.tBwRes[_sName] = sRes -- the engine's own spelling (often lower case), which deletes must match
        local bS, tScale = pcall(tWorld.scenery.GetPartScaleData, tWorld.scenery, nPid)
        t[nPid] = (bS and type(tScale) == "table" and tScale.nScale) or 1
        n = n + 1
      end
    end
    return n, t
  end

  local ScaleOf = function(_t)
    for _, n in pairs(_t) do
      return n
    end
    return nil
  end

  local TextureOf = function(_nPid)
    local bOk, sTexture = pcall(function()
      local cust = api.world.GetWorldAPIs().scenery_customisables
      if not cust:CustomTextureActive(_nPid) then
        return ""
      end
      return select(2, cust:GetCustomTexture(_nPid))
    end)
    return bOk and tostring(sTexture) or "ERR"
  end

  local TextOf = function(_nPid)
    local bOk, sText = pcall(function()
      return api.world.GetWorldAPIs().scenery_signage:GetTextOnSign(_nPid)
    end)
    return bOk and tostring(sText) or "ERR"
  end

  local CurrentMode = function()
    local BaseEditMode = require("Editors.Shared.BaseEditMode")
    return api.world.GetWorldAPIs().ModeHelperComponent:GetCurrentMode(BaseEditMode.GetModeHelperEntity())
  end

  -- The player's own commit through the active editor (the route SubmodePlacement commits through).
  local Commit = function(_fnChange)
    local mode = CurrentMode()
    local ed = api.world.GetWorldAPIs().editors
    local bTut = ed:GetIsTutorialActive() == true
    local bQueued = mode:RequestUndoOperation(function(clh)
      ed:SetIsTutorialActive(false)
      _fnChange(clh)
    end, true, function()
      if bTut then
        ed:SetIsTutorialActive(true)
      end
    end)
    local bEmptyOk, EmptyEditMode = pcall(require, "Editors.Shared.EmptyEditMode")
    if bQueued and bEmptyOk and type(EmptyEditMode) == "table" and mode.Run == EmptyEditMode.Run then
      -- On foot nothing runs the request; it yields, so it is driven from StepCase each frame.
      s.bw.co = coroutine.create(function() mode:PerformRequestedChange() end)
    end
    return bQueued, type(mode) == "table" and tostring(mode._NAME) or tostring(mode)
  end

  local Transform = function(_x, _y, _z)
    local Vector3, TransformQ, Quaternion = require("Vector3"), require("TransformQ"), require("Quaternion")
    return TransformQ.FromOrPos(Quaternion.Identity, Vector3:new(_x, _y, _z))
  end

  local Cm = function(_n)
    return math.floor(_n * 100 + 0.5)
  end

  -- Every packet the plan sends: one addressing the mirror side (x past the gap between the two copies) is an
  -- echo of the friend's copy.
  local WatchSends = function(bw)
    local fnSend = Bridge.SendPacket
    bw.fnSend = fnSend
    bw.tEchoes = {}
    Bridge.SendPacket = function(_nType, _sFile, _tData, ...)
      local t = type(_tData) == "table" and _tData or {}
      local x = t.x or t.x0 or t.px or t.ax
      if _nType == 0x20 and t.k == "p" then
        bw.tLastPart = {}
        for k, v in pairs(t) do
          bw.tLastPart[k] = v
        end
      end
      if type(x) == "number" and x >= Cm(bw.cx + c_nMirrorDxM / 2) and #bw.tEchoes < 8 then
        table.insert(bw.tEchoes, string.format("0x%x k=%s op=%s x=%d", _nType, tostring(t.k), tostring(t.op), x))
      end
      return fnSend(_nType, _sFile, _tData, ...)
    end
  end

  local UnwatchSends = function(bw)
    if bw.fnSend ~= nil then
      Bridge.SendPacket = bw.fnSend
      bw.fnSend = nil
    end
  end

  -- Removes every copy of the case's part around both spots through the remote delete route (sent nowhere).
  local Clear = function(_c)
    Bridge.SetLoopback(false)
    local BuildSync = require("PZ2Coop.BuildSync")
    for _, tSpot in ipairs({{_c.x, _c.z}, {_c.x + c_nMirrorDxM, _c.z}, {_c.x, _c.z + c_nMoveM},
        {_c.x + c_nMirrorDxM, _c.z + c_nMoveM}}) do
      local n = PartsNear(_c.tCase.sPart, tSpot[1], _c.y, tSpot[2])
      for _ = 1, n do
        BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = (s.tBwRes or {})[_c.tCase.sPart] or _c.tCase.sPart,
          h = 0, r = 2500, x = Cm(tSpot[1]), y = Cm(_c.y), z = Cm(tSpot[2])}})
      end
    end
  end

  -- The edit a case's second commit makes, and whether the friend's copy shows it.
  local c_tEdits = {
    scale = {
      fnEdit = function(mo, c)
        mo:SetScale(c.tCase.nEditScale, {})
      end,
      fnReached = function(c, nNew, nOld, nMirrorPid, tNew)
        return ScaleOf(tNew) ~= nil and math.abs(ScaleOf(tNew) - c.tCase.nEditScale) < 0.01
      end,
    },
    move = {
      dz = c_nMoveM,
      fnEdit = function(mo, c)
        mo:SetTransform(Transform(c.x, c.y, c.z + c_nMoveM), {})
      end,
      fnReached = function(c, nNew, nOld)
        return nNew >= 1 and nOld == 0
      end,
    },
    texture = {
      fnPrepare = function(c, nPid)
        local cust = api.world.GetWorldAPIs().scenery_customisables
        local nEntity = api.world.GetWorldAPIs().scenery_puppets:PlacementIDToEntityID(nPid)
        local tNames = cust:GetProvidedCustomTextures(cust:GetProvidedCustomTextureCategory(nEntity)) or {}
        for _, sName in pairs(tNames) do
          if type(sName) == "string" and string.find(sName, ".webm", -6, true) == nil then
            c.sWant = sName
            break
          end
        end
        c.nSource = cust.TextureSource_Provided
      end,
      fnEdit = function(mo, c)
        local cust = api.world.GetWorldAPIs().scenery_customisables
        cust:SetCustomTextureActive(mo, true)
        cust:SetCustomTexture(mo, c.nSource, c.sWant)
      end,
      fnReached = function(c, nNew, nOld, nMirrorPid)
        return c.sWant ~= nil and nMirrorPid ~= nil and TextureOf(nMirrorPid) == c.sWant
      end,
      fnDetail = function(c, nLocalPid, nMirrorPid)
        return string.format(" want=%s localTex=%s mirrorTex=%s", tostring(c.sWant),
          nLocalPid and TextureOf(nLocalPid) or "nil", nMirrorPid and TextureOf(nMirrorPid) or "nil")
      end,
    },
    text = {
      fnPrepare = function(c)
        c.sWant = c_sSignText
      end,
      fnEdit = function(mo, c)
        api.world.GetWorldAPIs().scenery_signage:SetTextOnSign(mo, c.sWant)
      end,
      fnReached = function(c, nNew, nOld, nMirrorPid)
        return nMirrorPid ~= nil and TextOf(nMirrorPid) == c.sWant
      end,
      fnDetail = function(c, nLocalPid, nMirrorPid)
        return string.format(" localText=%s mirrorText=%s", nLocalPid and TextOf(nLocalPid) or "nil",
          nMirrorPid and TextOf(nMirrorPid) or "nil")
      end,
    },
  }

  -- BLD-04: the plumbing tool's own methods (hooked by WaterSync) on its live edit mode instance.
  local StepPipe = function(c, nT)
    local WaterSync = require("PZ2Coop.WaterSync")
    local BaseUIMode = require("Editors.Shared.BaseUIMode")
    local Vector3 = require("Vector3")
    local park = api.world.GetWorldAPIs().park
    local Node = function(_x, _z)
      return WaterSync.FindPlumbingNode(Cm(_x), Cm(c.y), Cm(_z))
    end
    if c.sPhase == "place" then
      c.sPhase, c.nAt = "open", s.nStageTime
      require("Editors.Shared.BaseEditMode").SetNewMode("Plumbing") -- as the pond filter popup opens it
      return
    end
    if c.sPhase == "open" then
      local mode = CurrentMode()
      if type(mode) == "table" and type(mode._ConnectNodes) == "function" then
        c.mode = mode
        c.nA = mode:_InstantiateJunction(Vector3:new(c.x, c.y, c.z))
        c.nB = mode:_InstantiateJunction(Vector3:new(c.x, c.y, c.z + 6))
        Log(string.format("bw: bw_pipe junctions %s %s", tostring(c.nA), tostring(c.nB)))
        c.sPhase, c.nAt = "connect", s.nStageTime
      elseif s.nStageTime - c.nAt >= 5.0 then
        Record("bw_pipe", false, "plumbing edit mode never opened (mode " .. tostring(type(mode) == "table" and mode._NAME) .. ")")
        c.sPhase = "pipe_done"
      end
      return
    end
    if c.sPhase == "connect" then
      if nT >= 1.5 then
        local bOk, bAdded = pcall(c.mode._ConnectNodes, c.mode, c.nA, c.nB)
        Log("bw: bw_pipe local pipe added=" .. tostring(bOk and bAdded) .. (bOk and "" or (" " .. tostring(bAdded))))
        c.sPhase, c.nAt = "pipe_wait", s.nStageTime
      end
      return
    end
    if c.sPhase == "pipe_wait" then
      local nMA, nMB = Node(c.x + c_nMirrorDxM, c.z), Node(c.x + c_nMirrorDxM, c.z + 6)
      local bJoined = nMA ~= nil and nMB ~= nil and park:ArePlumbingNodesNeighbours(nMA, nMB) == true
      if bJoined or nT >= c_nWait then
        local bLocal = c.nA ~= nil and c.nB ~= nil and park:ArePlumbingNodesNeighbours(c.nA, c.nB) == true
        Record("bw_pipe", bJoined and bLocal, string.format("localJoined=%s mirrorA=%s mirrorB=%s mirrorJoined=%s t=%.1fs",
          tostring(bLocal), tostring(nMA), tostring(nMB), tostring(bJoined), nT))
        -- Deleting junction B with the tool must delete the friend's B (and so its pipe).
        pcall(c.mode._OnDelete, c.mode, c.nB)
        c.sPhase, c.nAt = "unjunction_wait", s.nStageTime
      end
      return
    end
    if c.sPhase == "unjunction_wait" then
      local nMB = Node(c.x + c_nMirrorDxM, c.z + 6)
      if nMB == nil or nT >= c_nWait then
        Record("bw_pipe_delete", nMB == nil and Node(c.x, c.z + 6) == nil,
          string.format("mirrorB=%s localB=%s t=%.1fs", tostring(nMB), tostring(Node(c.x, c.z + 6)), nT))
        pcall(c.mode._OnDelete, c.mode, c.nA)
        c.sPhase, c.nAt = "pipe_done", s.nStageTime
      end
      return
    end
    -- pipe_done: let the mirror junction A go too, then leave the tool.
    if nT >= 2.0 then
      Bridge.SetLoopback(false)
      local nMA = Node(c.x + c_nMirrorDxM, c.z)
      if nMA ~= nil then
        pcall(api.entity.DestroyEntity, nMA)
      end
      BaseUIMode.SetNewMode("Select")
      c.sPhase, c.nAt = "settle", s.nStageTime
    end
  end

  local StepCase = function()
    local bw = s.bw
    if bw == nil then
      local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
      bw = {cx = vCam:GetX() - 60, cz = vCam:GetZ() - 60, i = 0}
      s.bw = bw
      WatchSends(bw)
    end
    if bw.co ~= nil then
      local bOk, sError = coroutine.resume(bw.co)
      if not bOk then
        Log("bw: on-foot commit failed: " .. tostring(sError))
      end
      if not bOk or coroutine.status(bw.co) == "dead" then
        bw.co = nil
      end
    end
    local c = bw.c
    if c == nil then
      bw.i = bw.i + 1
      local tCase = c_tCases[bw.i]
      while tCase ~= nil and s.sCase ~= nil and tCase.sName ~= s.sCase and tCase.sEditName ~= s.sCase do
        bw.i = bw.i + 1
        tCase = c_tCases[bw.i]
      end
      if tCase == nil then
        UnwatchSends(bw)
        Record("bw_no_echo", #bw.tEchoes == 0, #bw.tEchoes == 0 and "no packet addressed the mirror side" or
          ("sent: " .. table.concat(bw.tEchoes, "; ")))
        SetStage("cleanup")
        return
      end
      local x, z = bw.cx, bw.cz + c_nSpacingM * bw.i
      c = {tCase = tCase, x = x, z = z, y = H.RaycastGroundY(x, z, 0), sPhase = "place", nAt = s.nStageTime}
      bw.c = c
      Bridge.SetLoopback(not tCase.bReplay)
      bw.tLastPart = nil
      if tCase.bPipe then
        return
      end
      if tCase.bWalk then
        c.sPhase = "walk"
        require("Editors.Shared.BaseUIMode").SetNewMode("WalkingCameraInit")
        return
      end
      c.sPhase = "commit"
      return
    end
    local tCase = c.tCase
    local nT = s.nStageTime - c.nAt
    if tCase.bPipe and c.sPhase ~= "settle" then
      StepPipe(c, nT)
      return
    end
    if c.sPhase == "walk" then
      if nT >= 2.0 then
        c.sPhase = "commit"
      end
      return
    end
    if c.sPhase == "commit" then
      c.n0 = PartsNear(tCase.sPart, c.x, c.y, c.z)
      c.nM0 = PartsNear(tCase.sPart, c.x + c_nMirrorDxM, c.y, c.z)
      local bQueued, sMode = Commit(function(clh)
        local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
        local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, tCase.sPart)
        mo:SetTransform(Transform(c.x, c.y, c.z), {})
        if tCase.nScale ~= nil then
          mo:SetScale(tCase.nScale, {})
        end
      end)
      c.sMode = sMode
      Log(string.format("bw: %s local %s at %.1f,%.1f,%.1f queued=%s editor=%s", tCase.sName, tCase.sPart, c.x, c.y,
        c.z, tostring(bQueued), sMode))
      c.sPhase, c.nAt = "place", s.nStageTime
      return
    end
    if tCase.bReplay and c.sPhase ~= "settle" and c.sPhase ~= "clear" then
      local nLocal = PartsNear(tCase.sPart, c.x, c.y, c.z) - c.n0
      if c.sPhase == "place" then
        if (nLocal == 1 and bw.tLastPart ~= nil and nT >= 3.0) or nT >= c_nWait then
          c.tPacket = bw.tLastPart
          if c.tPacket == nil or nLocal ~= 1 then
            Record(tCase.sName, false, string.format("own shop not placed/sent: local=%d sent=%s", nLocal, tostring(c.tPacket ~= nil)))
            c.sPhase = "clear"
            return
          end
          require("PZ2Coop.BuildSync").OnPacket({nType = 0x21, tData = {k = "p", n = c.tPacket.n, h = 0, r = 250,
            x = c.tPacket.x, y = c.tPacket.y, z = c.tPacket.z}})
          c.sPhase, c.nAt = "removed", s.nStageTime
        end
      elseif c.sPhase == "removed" then
        if nLocal == 0 and nT >= 1.0 then
          require("PZ2Coop.BuildSync").OnPacket({nType = 0x20, tData = c.tPacket})
          c.sPhase, c.nAt, c.nReachedAt = "replay", s.nStageTime, nil
        elseif nT >= c_nWait then
          Record(tCase.sName, false, "own shop was not removed before the replay")
          c.sPhase = "clear"
        end
      elseif c.sPhase == "replay" then
        if c.nReachedAt == nil and nLocal == 1 then
          c.nReachedAt = nT
        end
        if (c.nReachedAt ~= nil and nT - c.nReachedAt >= 3.0) or nT >= c_nWait then
          Record(tCase.sName, c.nReachedAt ~= nil and nLocal == 1, string.format("part=%s replayed=%d reachedAt=%s editor=%s t=%.1fs",
            tCase.sPart, nLocal, tostring(c.nReachedAt), tostring(c.sMode), nT))
          require("Editors.Shared.BaseUIMode").SetNewMode("Select")
          c.sPhase = "clear"
        end
      end
      return
    end
    if c.sPhase == "place" then
      local nLocal, tLocal = PartsNear(tCase.sPart, c.x, c.y, c.z)
      local nMirror, tMirror = PartsNear(tCase.sPart, c.x + c_nMirrorDxM, c.y, c.z)
      nLocal, nMirror = nLocal - c.n0, nMirror - c.nM0
      if c.nReachedAt == nil and nMirror >= 1 then
        c.nReachedAt = nT
      end
      if (c.nReachedAt ~= nil and nT - c.nReachedAt >= 3.0) or nT >= c_nWait then
        local nScale, nMScale = ScaleOf(tLocal), ScaleOf(tMirror)
        local bScale = tCase.nScale == nil or (nMScale ~= nil and math.abs(nMScale - tCase.nScale) < 0.01)
        Record(tCase.sName, c.nReachedAt ~= nil and nLocal == 1 and nMirror == 1 and bScale,
          string.format("part=%s local=%d mirror=%d reachedAt=%s scale=%s mirrorScale=%s editor=%s t=%.1fs", tCase.sPart,
            nLocal, nMirror, tostring(c.nReachedAt), tostring(nScale), tostring(nMScale), tostring(c.sMode), nT))
        if tCase.bWalk then
          require("Editors.Shared.BaseUIMode").SetNewMode("Select")
        end
        local tEdit = c_tEdits[tCase.sEdit or ""]
        if tEdit == nil or nLocal ~= 1 then
          c.sPhase = "clear"
        else
          local nPid = next(tLocal)
          c.sPhase, c.nAt, c.nReachedAt = "edit", s.nStageTime, nil
          if tEdit.fnPrepare ~= nil then
            local bOk, sError = pcall(tEdit.fnPrepare, c, nPid)
            if not bOk then
              Log("bw: " .. tCase.sEditName .. " prepare failed: " .. tostring(sError))
            end
          end
          local bQueued = Commit(function(clh)
            local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
            tEdit.fnEdit(SceneryEditHelper.Yielding_EditExistingPart_Scenery(clh, nPid, nil), c)
          end)
          Log(string.format("bw: %s edit (%s) of part %s queued=%s", tCase.sEditName, tCase.sEdit, tostring(nPid),
            tostring(bQueued)))
        end
      end
      return
    end
    if c.sPhase == "edit" then
      local tEdit = c_tEdits[tCase.sEdit]
      local dz = tEdit.dz or 0
      local nOld = PartsNear(tCase.sPart, c.x + c_nMirrorDxM, c.y, c.z) - c.nM0
      local nNew, tNew = PartsNear(tCase.sPart, c.x + c_nMirrorDxM, c.y, c.z + dz)
      local nLocal, tLocal = PartsNear(tCase.sPart, c.x, c.y, c.z + dz)
      local nMirrorPid, nLocalPid = next(tNew), next(tLocal)
      local bReached = tEdit.fnReached(c, nNew, nOld, nMirrorPid, tNew) == true
      c.nMinNew = math.min(c.nMinNew or 99, c.nReachedAt ~= nil and nNew or 99)
      if c.nReachedAt == nil and bReached then
        c.nReachedAt = nT
      end
      if (c.nReachedAt ~= nil and nT - c.nReachedAt >= c_nStable) or nT >= c_nWait + c_nStable then
        Record(tCase.sEditName, c.nReachedAt ~= nil and bReached and nNew == 1 and nLocal == 1 and c.nMinNew >= 1,
          string.format("part=%s local=%d mirrorNew=%d mirrorOld=%d minNewAfterReach=%s localScale=%s mirrorScale=%s reachedAt=%s t=%.1fs%s",
            tCase.sPart, nLocal, nNew, nOld, tostring(c.nMinNew), tostring(ScaleOf(tLocal)), tostring(ScaleOf(tNew)),
            tostring(c.nReachedAt), nT, tEdit.fnDetail and tEdit.fnDetail(c, nLocalPid, nMirrorPid) or ""))
        c.sPhase = "clear"
      end
      return
    end
    if c.sPhase == "clear" then
      Clear(c)
      c.sPhase, c.nAt = "settle", s.nStageTime
      return
    end
    if nT >= 3.0 then
      bw.c = nil
    end
  end

  return {
    bw_case = StepCase,
  }
end
