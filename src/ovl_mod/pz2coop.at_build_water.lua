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
--   bw_bench_lag / bw_shop_lag (+ _persist)  G1: placed at 350 ms one-way lag, the friend's copy must still be the
--                            same single object c_nPersistS later (guest builds flickered, then vanished)
--   bw_terrain / bw_water (+ _persist)  G1: a dug pit, then a lake filled into it, at 350 ms lag; both must still
--                            stand on the friend's side c_nPersistS later and the lake must not be re-created
--   bw_habitat (+ _persist)  G1: a closed 4-wall barrier loop (fence pieces packet) at 350 ms lag must stand on the
--                            friend's side as a habitat, with the same pieces c_nPersistS later
local global = _G
local api = global.api
local string = global.string
local math = global.math
local ipairs = global.ipairs
local pairs = global.pairs
local next = global.next
local pcall = global.pcall
local tostring = global.tostring
local tonumber = global.tonumber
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
  -- G1 persistence at 350 ms one-way lag: the friend's copy must still be the same object c_nPersistS later.
  {sName = "bw_bench_lag", sPart = "SO_Bench_01", nLagMs = 350, sPersistName = "bw_bench_lag_persist"},
  {sName = "bw_shop_lag", sPart = "FAC_Guest_BerniesBakes", nLagMs = 350, sPersistName = "bw_shop_lag_persist"},
  {sName = "bw_terrain_water", bTerrainWater = true, nLagMs = 350},
  {sName = "bw_habitat_lag", bHabitat = true, nLagMs = 350},
  -- Item 2 (own undo): the player's own lake in a pit both zoos have, then Ctrl+Z and Ctrl+Y on both sides.
  {sName = "bw_water_undo", bWaterUndo = true},
  -- Item 1 (speed & fidelity): the player recolours a placed part (flexicolour channel, fc), and commits five
  -- neighbouring parts in one operation (one k = "pb" batch packet, no single-part packets). Last: the batch's
  -- clean-up deletes can sit 30 s in BuildSync's remote delete batch ("not committed by the editor within 30 s").
  {sName = "bw_flexi", sPart = "SO_Bench_01", sEdit = "flexi", sEditName = "bw_flexi_edit"},
  {sName = "bw_part_batch", sPart = "SO_Bench_01", bBatch = true},
  -- The partner deletes 4 parts, then 6 parts standing as stacked pairs, back to back (remote part delete batches).
  {sName = "bw_delete_batch", sPart = "SO_Bench_01", bDelBatch = true},
  -- Reports #10/#11: the friend's open fence of report size (368 posts + 367 panels, a 44 x 45 m wall) applied here.
  -- Retail froze the host on a 374-post packet. Last: the ring spans the spots after it.
  {sName = "bw_big_open_fence", bBigFence = true},
}
local c_nPersistS = 10.0
local c_nPitM = 3 -- depth of the dug pit below the ground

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
        pcall(cust.RefreshCustomTextureFolders, cust)
        local nCat = cust:GetProvidedCustomTextureCategory(nEntity)
        local tNames = cust:GetProvidedCustomTextures(nCat) or {}
        if next(tNames) == nil then
          for nTry = 0, 12 do
            local bOk, tTry = pcall(cust.GetProvidedCustomTextures, cust, nTry)
            if bOk and type(tTry) == "table" and next(tTry) ~= nil then
              tNames = tTry
              break
            end
          end
        end
        for _, sName in pairs(tNames) do
          if type(sName) == "string" then
            if string.find(sName, ".webm", -6, true) == nil then
              c.sWant = sName
              break
            elseif c.sWant == nil then
              c.sWant = sName
            end
          end
        end
        if c.sWant == nil then
          c.sWant = "[CustomTexture:TEX=|Example_Medium_Wide.png|:DIR=|/run/ProvidedCustomTextures/ExampleMedia/BaseWide/|]"
        end
        Log("bw: screen texture prepare nEntity=" .. tostring(nEntity) .. " nCat=" .. tostring(nCat) ..
          " want=" .. tostring(c.sWant))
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
    -- The first flexicolour channel the part has (as BuildSync reads it: tag, r, g, b in 0..1000) set to a colour
    -- far from its default, the way the colour picker does (modularsceneryinfo_flexicolor.lua:80).
    flexi = {
      fnPrepare = function(c, nPid)
        local tKey = require("PZ2Coop.BuildSync").KeyOf("p" .. nPid)
        local fc = tKey ~= nil and tKey.fc or nil
        c.sTags = fc ~= nil and table.concat(fc, ",") or "none"
        if fc ~= nil and fc[1] ~= nil then
          c.sTag = fc[1]
          c.tWant = fc[2] > 500 and {100, 850, 200} or {900, 150, 250}
        end
        c.nFlexiPid = nPid -- an edit keeps the part's placement ID (diag.log: delete + place of the same ID)
      end,
      fnEdit = function(mo, c)
        if c.sTag ~= nil then
          local Vector3 = require("Vector3")
          mo:SetColour(c.sTag, Vector3:new(c.tWant[1] / 1000, c.tWant[2] / 1000, c.tWant[3] / 1000))
        end
      end,
      -- The own part took the colour (within one 8-bit step: the engine stores 898,149,247 for 900,150,250) and the
      -- friend's copy carries exactly the own part's channels.
      fnReached = function(c, nNew, nOld, nMirrorPid)
        local BuildSync = require("PZ2Coop.BuildSync")
        local Fc = function(nPid)
          local tKey = nPid ~= nil and BuildSync.KeyOf("p" .. nPid) or nil
          return tKey ~= nil and tKey.fc or nil
        end
        local fcL, fcM = Fc(c.nFlexiPid), Fc(nMirrorPid)
        if c.sTag == nil or fcL == nil or fcM == nil or table.concat(fcL, ",") ~= table.concat(fcM, ",") then
          return false
        end
        for i = 1, #fcL - 3, 4 do
          if fcL[i] == c.sTag then
            return math.abs(fcL[i + 1] - c.tWant[1]) <= 4 and math.abs(fcL[i + 2] - c.tWant[2]) <= 4 and
              math.abs(fcL[i + 3] - c.tWant[3]) <= 4
          end
        end
        return false
      end,
      fnDetail = function(c, nLocalPid, nMirrorPid)
        local Fc = function(nPid)
          local tKey = nPid ~= nil and require("PZ2Coop.BuildSync").KeyOf("p" .. nPid) or nil
          return tKey ~= nil and tKey.fc ~= nil and table.concat(tKey.fc, ",") or "nil"
        end
        return string.format(" tagsBefore=%s want=%s=%s localFc=%s mirrorFc=%s", c.sTags or "nil", tostring(c.sTag),
          c.tWant and table.concat(c.tWant, ",") or "nil", Fc(nLocalPid), Fc(nMirrorPid))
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

  -- Sum of a BuildSync counter family ("applied part <name>=n", ...) from its summary line.
  local StatSum = function(_sPattern)
    local n = 0
    for sN in string.gmatch(require("PZ2Coop.BuildSync").Summary(), _sPattern) do
      n = n + (tonumber(sN) or 0)
    end
    return n
  end

  -- Lakes around the friend's pit, and a key that changes when a lake is re-created.
  local MirrorLakes = function(c)
    local Vector3 = require("Vector3")
    local gt = api.world.GetWorldAPIs().gameterrain
    local bOk, tLakes = pcall(gt.FindLakesWithSphereCheck, gt, Vector3:new(c.x + c_nMirrorDxM, c.y - c_nPitM / 2, c.z), 6)
    local t = {}
    for _, n in ipairs(bOk and type(tLakes) == "table" and tLakes or {}) do
      table.insert(t, tostring(n))
    end
    table.sort(t)
    return #t, table.concat(t, ",")
  end

  -- How far (cm) the friend's ground at the pit centre sits below where it started.
  local MirrorDepth = function(c)
    return Cm(c.nGround0 - H.RaycastGroundY(c.x + c_nMirrorDxM, c.z, c.nGround0))
  end

  -- G1 terrain + water: a pit dug with the lower-to-plane brush, then a lake filled into it, both sent the way
  -- TerrainSync / WaterSync send them (loopback mirrors both 50 m east, 350 ms late), then held c_nPersistS.
  local StepTerrainWater = function(c, nT)
    local nWantCm = c_nPitM * 100 / 2
    if c.sPhase == "place" then
      c.nGround0 = H.RaycastGroundY(c.x + c_nMirrorDxM, c.z, c.y)
      c.nWater0 = StatSum("applied water add=(%d+)")
      local nBottom = Cm(c.y - c_nPitM)
      local tDabs = {}
      for _ = 1, 4 do
        table.insert(tDabs, {op = "chisel", x = Cm(c.x), y = nBottom, z = Cm(c.z), sz = 500, int = 1000, dx = 0,
          dy = 1000, dz = 0, ox0 = Cm(c.x), oy0 = nBottom, oz0 = Cm(c.z)})
      end
      if api.json ~= nil and api.json.GetArrayMetatable ~= nil then
        global.setmetatable(tDabs, api.json.GetArrayMetatable())
      end
      Bridge.SendPacket(0x23, nil, {k = "terrain", dabs = tDabs})
      c.sPhase, c.nAt = "dig", s.nStageTime
      return
    end
    if c.sPhase == "dig" then
      local nDepth = MirrorDepth(c)
      if nDepth >= nWantCm or nT >= c_nWait then
        c.nDug = nDepth >= nWantCm and nDepth or nil
        Record("bw_terrain", c.nDug ~= nil, string.format("mirrorDepth=%dcm want>=%dcm t=%.1fs", nDepth, nWantCm, nT))
        Bridge.SendPacket(0x22, nil, {k = "water", op = "add", x = Cm(c.x), y = Cm(c.y - c_nPitM + 0.5), z = Cm(c.z)})
        c.sPhase, c.nAt = "water", s.nStageTime
      end
      return
    end
    if c.sPhase == "water" then
      local nLakes, sKey = MirrorLakes(c)
      if nLakes >= 1 or nT >= c_nWait then
        Record("bw_water", nLakes == 1, string.format("mirrorLakes=%d t=%.1fs", nLakes, nT))
        c.sLake0, c.nMinLakes, c.nMinDepth, c.bRecreated = nLakes == 1 and sKey or nil, nLakes, MirrorDepth(c), false
        c.sPhase, c.nAt, c.nNextPoll = "persist", s.nStageTime, 0
      end
      return
    end
    if c.sPhase == "persist" then
      if nT < c.nNextPoll then
        return
      end
      c.nNextPoll = nT + 0.5
      local nLakes, sKey = MirrorLakes(c)
      local nDepth = MirrorDepth(c)
      c.nMinLakes, c.nMinDepth = math.min(c.nMinLakes, nLakes), math.min(c.nMinDepth, nDepth)
      c.bRecreated = c.bRecreated or (nLakes >= 1 and sKey ~= c.sLake0)
      if nT < c_nPersistS then
        return
      end
      Record("bw_terrain_persist", c.nDug ~= nil and c.nMinDepth >= nWantCm and nDepth >= nWantCm,
        string.format("dug=%s minDepth=%dcm endDepth=%dcm want>=%dcm lagMs=%d persist=%.0fs", tostring(c.nDug),
          c.nMinDepth, nDepth, nWantCm, Bridge.GetLoopLagMs(), c_nPersistS))
      local nAdds = StatSum("applied water add=(%d+)") - c.nWater0
      Record("bw_water_persist", c.sLake0 ~= nil and c.nMinLakes == 1 and nLakes == 1 and not c.bRecreated and nAdds == 1,
        string.format("lake0=%s minLakes=%d endLakes=%d recreated=%s waterAdds=%d lagMs=%d persist=%.0fs",
          tostring(c.sLake0), c.nMinLakes, nLakes, tostring(c.bRecreated), nAdds, Bridge.GetLoopLagMs(), c_nPersistS))
      -- Empty the friend's lake through the remote route (sent nowhere); the pit stays (the flat zoo is reloaded).
      Bridge.SetLoopback(false)
      require("PZ2Coop.WaterSync").OnPacket({nType = 0x22, tData = {k = "water", op = "remove",
        x = Cm(c.x + c_nMirrorDxM), y = Cm(c.y - c_nPitM + 0.5), z = Cm(c.z)}})
      c.sPhase, c.nAt = "settle", s.nStageTime
    end
  end

  -- bw_water_undo: pits dug on both sides through the remote route (not journaled), the player's lake filled into
  -- the own pit the way TerrainEditMode.AsyncCreateLake does (editors.terrain.terraineditmode.lua:3730), then
  -- Ctrl+Z (both lakes gone) and Ctrl+Y (both back) through the hooked MainHUD.RequestUndoRedo. Each step ends as soon
  -- as both sides show it and the sync went idle, capped at c_nWait.
  local OwnLakes = function(c)
    local Vector3 = require("Vector3")
    local gt = api.world.GetWorldAPIs().gameterrain
    local bOk, tLakes = pcall(gt.FindLakesWithSphereCheck, gt, Vector3:new(c.x, c.y - c_nPitM / 2, c.z), 6)
    local n = 0
    for _ in ipairs(bOk and type(tLakes) == "table" and tLakes or {}) do
      n = n + 1
    end
    return n
  end

  local UndoRedo = function(_bUndo)
    local bReq, MainHUD = pcall(require, "Windows.MainHUD")
    if not bReq or type(MainHUD) ~= "table" or global.rawget(MainHUD, "__PZ2CoopUndoHook") == nil then
      return false, "Ctrl+Z hook not installed"
    end
    return pcall(MainHUD.RequestUndoRedo, {ModeHelperComponentAPI = api.world.GetWorldAPIs().ModeHelperComponent}, _bUndo)
  end

  local FillOwnLake = function(c)
    require("PZ2Coop.BuildSync").QueueJob(function()
      local Vector3 = require("Vector3")
      local gt, undo = api.world.GetWorldAPIs().gameterrain, api.undo
      local bOk, sErr = pcall(function()
        gt:PreviewLakeAddition(Vector3:new(c.x, c.y - c_nPitM + 0.5, c.z), "Lake", "CalmWaterSurface",
          "CalmWaterUnderside", 1.0, nil, nil, nil)
        while not gt:IsPreviewLakeAdditionDone() do
          coroutine.yield()
        end
        local cl = gt:IsPreviewLakeAdditionCommitableInTheory() and gt:CreateLakeAddOperationFromLakePreview(false) or nil
        if cl == nil then
          c.sFilled = "not commitable"
          return
        end
        local busy, preview = undo.PreviewChangeList(cl)
        while not undo.IsOperationComplete(busy) do
          coroutine.yield()
        end
        local bCan = undo.CanCommitPreview(preview)
        while bCan == nil do
          coroutine.yield()
          bCan = undo.CanCommitPreview(preview)
        end
        bCan = bCan and gt:IsPreviewLakeAdditionCommitableInPractice() == true
        local wait = bCan and undo.CommitPreview(preview) or undo.CancelPreview(preview)
        while not undo.IsOperationComplete(wait) do
          coroutine.yield()
        end
        undo.Checkpoint({sMode = "PZ2CoopTest"})
        c.sFilled = tostring(bCan)
      end)
      pcall(function() gt:ResetPreviewLakeAddition() end)
      if not bOk then
        c.sFilled = "error " .. tostring(sErr)
      end
    end)
  end

  local StepWaterUndo = function(c, nT)
    local nWantCm = c_nPitM * 100 / 2
    local Idle = function()
      return require("PZ2Coop.BuildSync").IsIdle() and require("PZ2Coop.WaterSync").IsIdle() and not Bridge.IsApplying()
    end
    if c.sPhase == "place" then
      Bridge.SetLoopback(false)
      c.nGround0 = H.RaycastGroundY(c.x, c.z, c.y)
      local nBottom = Cm(c.y - c_nPitM)
      for _, nDxM in ipairs({0, c_nMirrorDxM}) do
        local tDabs = {}
        for _ = 1, 4 do
          table.insert(tDabs, {op = "chisel", x = Cm(c.x + nDxM), y = nBottom, z = Cm(c.z), sz = 500, int = 1000, dx = 0,
            dy = 1000, dz = 0, ox0 = Cm(c.x + nDxM), oy0 = nBottom, oz0 = Cm(c.z)})
        end
        if api.json ~= nil and api.json.GetArrayMetatable ~= nil then
          global.setmetatable(tDabs, api.json.GetArrayMetatable())
        end
        require("PZ2Coop.TerrainSync").OnPacket({nType = 0x23, tData = {k = "terrain", dabs = tDabs}})
      end
      c.sPhase, c.nAt = "wu_dig", s.nStageTime
      return
    end
    if c.sPhase == "wu_dig" then
      local nOwn = Cm(c.nGround0 - H.RaycastGroundY(c.x, c.z, c.nGround0))
      if not ((nOwn >= nWantCm and MirrorDepth(c) >= nWantCm and Idle()) or nT >= c_nWait) then
        return
      end
      c.sDug = nOwn .. "/" .. MirrorDepth(c)
      c.nSent0 = StatSum("sent water add=(%d+)") + StatSum("sent water remove=(%d+)")
      Bridge.SetLoopback(true)
      FillOwnLake(c)
      c.sPhase, c.nAt = "wu_fill", s.nStageTime
      return
    end
    local nOwn, nMirror = OwnLakes(c), (MirrorLakes(c))
    local tWant = {wu_fill = 1, wu_undo = 0, wu_redo = 1}
    local nWant = tWant[c.sPhase]
    if nWant == nil then
      return
    end
    local bThere = nOwn == nWant and nMirror == nWant and Idle()
    if not bThere and nT < c_nWait then
      return
    end
    c.tSeen = c.tSeen or {}
    table.insert(c.tSeen, string.format("%s own=%d mirror=%d t=%.1fs", c.sPhase, nOwn, nMirror, nT))
    c.bAll = (c.bAll ~= false) and bThere
    if c.sPhase ~= "wu_redo" and c.bAll then
      local bOk, sErr = UndoRedo(c.sPhase == "wu_fill")
      if not bOk then
        c.sErr = tostring(sErr)
      end
      c.sPhase, c.nAt = c.sPhase == "wu_fill" and "wu_undo" or "wu_redo", s.nStageTime
      return
    end
    local nSent = StatSum("sent water add=(%d+)") + StatSum("sent water remove=(%d+)") - c.nSent0
    -- Undo/redo replays send without counting; a counted send after the add would be an echo or a re-detection.
    Record("bw_water_undo", c.bAll and c.sFilled == "true" and c.sErr == nil and nSent == 1,
      string.format("dug own/mirror=%scm filled=%s %s detectedWaterSends=%d (want 1) err=%s", tostring(c.sDug),
        tostring(c.sFilled), table.concat(c.tSeen, " | "), nSent, tostring(c.sErr)))
    Bridge.SetLoopback(false)
    for _, nDxM in ipairs({0, c_nMirrorDxM}) do
      require("PZ2Coop.WaterSync").OnPacket({nType = 0x22, tData = {k = "water", op = "remove",
        x = Cm(c.x + nDxM), y = Cm(c.y - c_nPitM + 0.5), z = Cm(c.z)}})
    end
    c.sPhase, c.nAt = "settle", s.nStageTime
  end

  -- Barrier pieces and habitats inside the friend's 8 m loop, and a key that changes when a piece is re-created.
  local MirrorLoop = function(c)
    local nPosts, nPanels, nHabs, tPosts, tPanels = H.CountFenceInBox(c.x + c_nMirrorDxM + 4, c.y, c.z + 4, 8)
    local tKeys = {}
    for k in pairs(tPosts or {}) do
      table.insert(tKeys, k)
    end
    for k in pairs(tPanels or {}) do
      table.insert(tKeys, k)
    end
    table.sort(tKeys)
    return {nPosts = nPosts, nPanels = nPanels, nHabs = nHabs, sKey = table.concat(tKeys, ",")}
  end

  -- The player's habitat gate on the loop's south wall: vanilla PlaceAttachableProp in an own change list (the
  -- fw_habitat_gate_blueprint recipe, pz2coop.at_fences_water.lua). Closing the loop with it forms the habitat,
  -- which RegionSync detects and sends as a habitat blueprint (the real sender route).
  local QueueHabitatGate = function(c)
    require("PZ2Coop.BuildSync").QueueJob(function()
      local Vector3 = require("Vector3")
      local tWorld = api.world.GetWorldAPIs()
      local h = tWorld.editors:CreateUndoOperationsHierarchy()
      pcall(function() h:SetBoundaryEditPreviewModeModifyVolumes(true) end)
      h:SetPerformTerrainModificationsModifyVolumes(false)
      local op = h:GetTerrainEditOperation()
      tWorld.gameterrain:SetTerrainEditOpCollisionFlags(op, true, false, false, true, true,
        tWorld.gameterrain.CheckLakesMode_WhenTerrainCollisionEnabled, false)
      tWorld.gameterrain:SetTerrainEditOpGridRenderingEnabled(op, false)
      local cl = h:GetHabitatBoundaryChangeList()
      h:BeginVolumeModificationsBlock()
      local vGate = Vector3:new(c.x + 4, H.RaycastGroundY(c.x + 4, c.z, c.y), c.z)
      local bOk, sRes = pcall(function()
        return tWorld.habitatboundary:PlaceAttachableProp("habitatgate", {oHabitatBoundaryChangeList = cl,
          vPlacePoint = vGate, vFacingDirection = Vector3:new(0, 0, -1), vRayStart = Vector3:new(c.x + 4, c.y + 20, c.z),
          vRayDir = Vector3:new(0, -1, 0), nSmoothness = 0, nPanelMode = 0, nHeightAngleStart = 0, nHeightAngleEnd = 0,
          nWindowCutDistFromBase = 0, nWindowCutDistFromTop = 0, nBoundaryExtraFlags = 0, nTopRelativeHeight = 2.5,
          nTopWorldHeight = vGate:GetY() + 2.5, bTopHeightWorldRelative = false, bBottomHeightWorldRelative = false,
          bUseHeightDeadZones = false, nDeadZoneRange = 0.25, bAlignMultiSelectHeights = false,
          sBoundaryType = "Brick_Red", sHabitatType = "Standard"})
      end)
      cl:RefreshAdjacentPosts()
      h:EndVolumeModificationsBlock()
      tWorld.habitatboundary:AddCashDeltaOperation(cl, false)
      local undo = api.undo
      local busyToken, previewToken = undo.PreviewChangeList(h:GetFullUndoChangeList())
      while not undo.IsOperationComplete(busyToken) do coroutine.yield() end
      h:BeginVolumeModificationsBlock()
      h:SetPerformTerrainModificationsModifyVolumes(true)
      h:EndVolumeModificationsBlock()
      local bCan = undo.CanCommitPreview(previewToken)
      while bCan == nil do
        coroutine.yield()
        bCan = undo.CanCommitPreview(previewToken)
      end
      local wt = bCan and undo.CommitPreview(previewToken) or undo.CancelPreview(previewToken)
      while not undo.IsOperationComplete(wt) do coroutine.yield() end
      undo.Checkpoint({sMode = "PZ2CoopTest"})
      Log("bw: habitat gate placed=" .. tostring(bOk) .. " res=" .. tostring(sRes) .. " commit=" .. tostring(bCan))
    end)
  end

  -- G1 barrier + habitat: a closed loop of 4 posts and 4 walls built here (through the remote route, so it is not
  -- sent), then the player's gate closes it into a habitat that travels to the friend 350 ms late.
  local StepHabitat = function(c, nT)
    if c.sPhase == "place" then
      Bridge.SetLoopback(false)
      local tY = {}
      for i, t in ipairs({{0, 0}, {8, 0}, {8, 8}, {0, 8}}) do
        tY[i] = H.RaycastGroundY(c.x + t[1], c.z + t[2], c.y)
      end
      local p1 = H.MakePost(c.x, tY[1], c.z, 1, 0, "Brick_Red", 2.5)
      local p2 = H.MakePost(c.x + 8, tY[2], c.z, 0, 1, "Brick_Red", 2.5)
      local p3 = H.MakePost(c.x + 8, tY[3], c.z + 8, -1, 0, "Brick_Red", 2.5)
      local p4 = H.MakePost(c.x, tY[4], c.z + 8, 0, -1, "Brick_Red", 2.5)
      require("PZ2Coop.RegionSync").OnPacket({nType = 0x22, tData = {k = "fence", mode = "pieces", n = 8,
        x0 = Cm(c.x - 3), y0 = Cm(tY[1] - 5), z0 = Cm(c.z - 3), x1 = Cm(c.x + 11), y1 = Cm(tY[1] + 8), z1 = Cm(c.z + 11),
        posts = H.Arr(p1, p2, p3, p4), panels = H.Arr(H.MakePanel(1, 2, p1, p2, "Brick_Red"),
          H.MakePanel(2, 3, p2, p3, "Brick_Red"), H.MakePanel(3, 4, p3, p4, "Brick_Red"), H.MakePanel(4, 1, p4, p1, "Brick_Red"))}})
      c.sPhase, c.nAt = "loop", s.nStageTime
      return
    end
    local nLP, nLPa, nLH = H.CountFenceInBox(c.x + 4, c.y, c.z + 4, 8)
    if c.sPhase == "loop" then
      if c.nLoopAt == nil and nLP >= 4 and nLPa >= 4 then
        c.nLoopAt = nT
      end
      -- 4 s: RegionSync's post-apply ignore window around the loop is over, so the gate is the player's own edit.
      if c.nLoopAt ~= nil and nT - c.nLoopAt >= 4.0 then
        Bridge.SetLoopback(true)
        QueueHabitatGate(c)
        c.sPhase, c.nAt = "wait", s.nStageTime
      elseif nT >= c_nWait then
        Record("bw_habitat", false, string.format("own loop not built: posts=%d panels=%d", nLP, nLPa))
        Record("bw_habitat_persist", false, "no habitat to hold")
        c.sPhase, c.nAt = "settle", s.nStageTime
      end
      return
    end
    local t = MirrorLoop(c)
    if c.sPhase == "wait" then
      -- The friend's copy is the whole habitat: the same posts and walls as the original.
      local bUp = nLH >= 1 and t.nHabs >= 1 and t.nPosts == nLP and t.nPanels == nLPa and t.nPosts >= 4
      if c.nReachedAt == nil and bUp then
        c.nReachedAt = nT
      end
      if (c.nReachedAt ~= nil and nT - c.nReachedAt >= 3.0) or nT >= c_nWait then
        Record("bw_habitat", bUp, string.format("own(posts=%d panels=%d habitats=%d) mirror(posts=%d panels=%d habitats=%d) reachedAt=%s t=%.1fs",
          nLP, nLPa, nLH, t.nPosts, t.nPanels, t.nHabs, tostring(c.nReachedAt), nT))
        Bridge.SetLoopback(false)
        c.t0, c.tMin, c.bRecreated = t, {nPosts = t.nPosts, nPanels = t.nPanels, nHabs = t.nHabs, nOwnHabs = nLH}, false
        c.sPhase, c.nAt, c.nNextPoll = "persist", s.nStageTime, 0
      end
      return
    end
    if nT < c.nNextPoll then
      return
    end
    c.nNextPoll = nT + 0.5
    for k, v in pairs(c.tMin) do
      c.tMin[k] = math.min(v, k == "nOwnHabs" and nLH or t[k])
    end
    c.bRecreated = c.bRecreated or t.sKey ~= c.t0.sKey
    if nT < c_nPersistS then
      return
    end
    Record("bw_habitat_persist", c.t0.nPosts >= 4 and c.t0.nPanels >= 4 and c.t0.nHabs >= 1 and
      c.tMin.nPosts == c.t0.nPosts and c.tMin.nPanels == c.t0.nPanels and c.tMin.nHabs == c.t0.nHabs and
      t.nPosts == c.t0.nPosts and t.nPanels == c.t0.nPanels and t.nHabs == c.t0.nHabs and not c.bRecreated and
      c.tMin.nOwnHabs >= 1,
      string.format("posts=%d->min%d->%d panels=%d->min%d->%d habitats=%d->min%d->%d recreated=%s ownHabitatsMin=%d lagMs=%d persist=%.0fs",
        c.t0.nPosts, c.tMin.nPosts, t.nPosts, c.t0.nPanels, c.tMin.nPanels, t.nPanels, c.t0.nHabs, c.tMin.nHabs, t.nHabs,
        tostring(c.bRecreated), c.tMin.nOwnHabs, Bridge.GetLoopLagMs(), c_nPersistS))
    c.sPhase, c.nAt = "settle", s.nStageTime
  end

  -- bw_big_open_fence: one serpentine wall of 2 m panels (16 rows x 23 posts = 368 posts, 44 x 45 m; shorter panels
  -- are refused with bBoundaryTooShort) as the friend's open-fence pieces packet. Passes when the wall stands and
  -- no frame took longer than c_nBigFenceMaxGapS (wall clock: GetTotalTimeUnscaled).
  local c_nBigFenceRows, c_nBigFenceCols, c_nBigFenceStep, c_nBigFenceRowGap = 16, 23, 2, 3
  local c_nBigFenceSide = 46
  local c_nBigFenceMaxGapS = 2.0
  local StepBigFence = function(c, nT)
    local nNow = api.time.GetTotalTimeUnscaled()
    if c.nLastFrame ~= nil then
      c.nMaxGap = math.max(c.nMaxGap or 0, nNow - c.nLastFrame)
    end
    c.nLastFrame = nNow
    local nCx, nCz = c.x + c_nBigFenceSide / 2, c.z + c_nBigFenceSide / 2
    if c.sPhase == "place" then
      Bridge.SetLoopback(false)
      local tXZ = {}
      for r = 0, c_nBigFenceRows - 1 do
        for i = 0, c_nBigFenceCols - 1 do
          local k = r % 2 == 0 and i or c_nBigFenceCols - 1 - i
          table.insert(tXZ, {c.x + k * c_nBigFenceStep, c.z + r * c_nBigFenceRowGap})
        end
      end
      local tPosts, tPanels = {}, {}
      for i, p in ipairs(tXZ) do
        local q = tXZ[i + 1] or tXZ[i - 1]
        local dx, dz = q[1] - p[1], q[2] - p[2]
        local n = math.sqrt(dx * dx + dz * dz)
        table.insert(tPosts, H.MakePost(p[1], H.RaycastGroundY(p[1], p[2], c.y), p[2], dx / n, dz / n, "Brick_Red", 2.5))
      end
      for i = 1, #tPosts - 1 do
        table.insert(tPanels, H.MakePanel(i, i + 1, tPosts[i], tPosts[i + 1], "Brick_Red"))
      end
      c.nSent = #tPosts
      c.nMaxGap, c.nLastFrame = 0, nil -- this frame's raycasts are the test's own cost
      c.tPacket = {nType = 0x22, tData = {k = "fence", mode = "pieces", n = 2 * #tPosts,
        x0 = Cm(c.x - 3), y0 = Cm(c.y - 8), z0 = Cm(c.z - 3), x1 = Cm(c.x + c_nBigFenceSide + 3), y1 = Cm(c.y + 10),
        z1 = Cm(c.z + c_nBigFenceSide + 3), posts = H.Arr(table.unpack(tPosts)), panels = H.Arr(table.unpack(tPanels))}}
      require("PZ2Coop.RegionSync").OnPacket(c.tPacket)
      c.sPhase, c.nAt = "wait", s.nStageTime
      return
    end
    if nT < (c.nNextPoll or 0) then
      return
    end
    c.nNextPoll = nT + 0.5
    local nP, nPa = H.CountFenceInBox(nCx, c.y, nCz, c_nBigFenceSide * 0.75)
    local bUp = nP >= c.nSent * 0.95 and nPa >= (c.nSent - 1) * 0.95
    local bIdle = not Bridge.IsApplying() and require("PZ2Coop.BuildSync").IsIdle()
    if (bUp and bIdle and (c.sPhase == "wait" or nT >= 2.0)) or nT >= 60 then
      -- First the wall on empty ground; then the same packet over the standing wall (retail: the host already had
      -- every wall the friend's packet named, so all of them were demolished and rebuilt).
      local sName = c.sPhase == "wait" and "bw_big_open_fence" or "bw_big_open_fence_replace"
      Record(sName, bUp and c.nMaxGap < c_nBigFenceMaxGapS,
        string.format("sent posts=%d, standing posts=%d panels=%d, longest frame %.2f s (max %.1f), t=%.1fs",
          c.nSent, nP, nPa, c.nMaxGap, c_nBigFenceMaxGapS, nT))
      if c.sPhase == "wait" and bUp then
        c.nMaxGap, c.nLastFrame, c.nNextPoll = 0, nil, 0
        require("PZ2Coop.RegionSync").OnPacket(c.tPacket)
        c.sPhase, c.nAt = "replace", s.nStageTime
      else
        if c.sPhase == "wait" then
          Record("bw_big_open_fence_replace", false, "no wall to replace")
        end
        c.sPhase, c.nAt = "settle", s.nStageTime
      end
    end
  end

  -- bw_part_batch: c_nBatchN parts c_nBatchGapM apart in one commit (BuildSync batches >= 4 neighbouring loose parts
  -- of one settle). Done once all copies stand and the sync went idle, capped at c_nWait.
  local c_nBatchN, c_nBatchGapM = 5, 3
  local BatchCount = function(c, nDxM)
    local n = 0
    for k = 0, c_nBatchN - 1 do
      n = n + PartsNear(c.tCase.sPart, c.x + nDxM, c.y, c.z + k * c_nBatchGapM)
    end
    return n
  end

  local StepBatch = function(c, nT)
    local BuildSync = require("PZ2Coop.BuildSync")
    if c.sPhase == "commit" then
      c.n0, c.nM0 = BatchCount(c, 0), BatchCount(c, c_nMirrorDxM)
      c.nBatch0, c.nSingle0 = StatSum("sent part batch=(%d+)"), StatSum("sent part=(%d+)")
      c.bQueued, c.sMode = Commit(function(clh)
        local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
        for k = 0, c_nBatchN - 1 do
          local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, c.tCase.sPart)
          mo:SetTransform(Transform(c.x, c.y, c.z + k * c_nBatchGapM), {})
        end
      end)
      c.sPhase, c.nAt = "batch", s.nStageTime
      return
    end
    local nLocal, nMirror = BatchCount(c, 0) - c.n0, BatchCount(c, c_nMirrorDxM) - c.nM0
    local nBatch, nSingle = StatSum("sent part batch=(%d+)") - c.nBatch0, StatSum("sent part=(%d+)") - c.nSingle0
    if c.nReachedAt == nil and nMirror >= c_nBatchN then
      c.nReachedAt = nT
    end
    local bIdle = c.nReachedAt ~= nil and nT - c.nReachedAt >= 1.0 and BuildSync.IsIdle() and not Bridge.IsApplying()
    if not bIdle and nT < c_nWait then
      return
    end
    Record("bw_part_batch", c.bQueued == true and nLocal == c_nBatchN and nMirror == c_nBatchN and nBatch == 1 and
      nSingle == 0, string.format("part=%s local=%d mirror=%d batchPackets=%d singlePackets=%d reachedAt=%s editor=%s t=%.1fs",
      c.tCase.sPart, nLocal, nMirror, nBatch, nSingle, tostring(c.nReachedAt), tostring(c.sMode), nT))
    Bridge.SetLoopback(false)
    for k = 1, c_nBatchN - 1 do
      for _, nDxM in ipairs({0, c_nMirrorDxM}) do
        for _ = 1, PartsNear(c.tCase.sPart, c.x + nDxM, c.y, c.z + k * c_nBatchGapM) do
          BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = (s.tBwRes or {})[c.tCase.sPart] or c.tCase.sPart,
            h = 0, r = 250, x = Cm(c.x + nDxM), y = Cm(c.y), z = Cm(c.z + k * c_nBatchGapM)}})
        end
      end
    end
    c.sPhase = "clear" -- Clear() takes the two parts at the case spot itself
  end

  -- bw_delete_batch: the partner deletes 4 single parts, then 6 parts that stand as 3 close pairs (1.4 m apart; an
  -- exact stack is refused by the game), all in one tick on the case's own spot. Each pair's two deletes carry the
  -- same place, as the clean-up after bw_part_batch sent them. PASS: all 10 gone within c_nDelBatchMaxS and no editor timeout (a stacked pair was
  -- picked twice for one destroy composite, whose preview never finished: a 30 s stall, live 2026-12-06).
  local c_nDelBatchMaxS, c_nPairGapM = 10, 1.4
  local DelSpots = function(c)
    local t = {}
    for k = 0, 3 do
      table.insert(t, {x = c.x, z = c.z + k * c_nBatchGapM, n = 1})
    end
    for k = 0, 2 do
      table.insert(t, {x = c.x + 2 * c_nBatchGapM, z = c.z + k * c_nBatchGapM, n = 2})
    end
    return t
  end
  local DelLeft = function(c)
    local n = 0
    for _, p in ipairs(DelSpots(c)) do
      n = n + PartsNear(c.tCase.sPart, p.x, c.y, p.z)
    end
    return n
  end

  local StepDelBatch = function(c, nT)
    local BuildSync = require("PZ2Coop.BuildSync")
    local bIdle = BuildSync.IsIdle() and not Bridge.IsApplying()
    if c.sPhase == "commit" then
      Bridge.SetLoopback(false)
      c.bQueued = Commit(function(clh)
        local SceneryEditHelper = require("Editors.Scenery.SceneryEditHelper")
        for _, p in ipairs(DelSpots(c)) do
          for k = 1, p.n do
            local mo = SceneryEditHelper.Yielding_CreateNewPart_Scenery(clh, c.tCase.sPart)
            mo:SetTransform(Transform(p.x, c.y, p.z + (k - 1) * c_nPairGapM), {})
          end
        end
      end)
      c.sPhase, c.nAt = "db_place", s.nStageTime
      return
    end
    if c.sPhase == "db_place" then
      c.nPlaced = DelLeft(c)
      if not ((c.nPlaced == 10 and bIdle) or nT >= c_nWait) then
        return
      end
      c.nTimeout0, c.nApplied0 = StatSum("editor timeout=(%d+)"), StatSum("applied part delete batch %(%d+%)=(%d+)")
      for _, p in ipairs(DelSpots(c)) do
        for _ = 1, p.n do
          BuildSync.OnPacket({nType = 0x21, tData = {k = "p", n = (s.tBwRes or {})[c.tCase.sPart] or c.tCase.sPart,
            h = 0, r = 2500, x = Cm(p.x), y = Cm(c.y), z = Cm(p.z)}}) -- r in mm, as Clear() sends it
        end
      end
      c.sPhase, c.nAt = "db_wait", s.nStageTime
      return
    end
    local nLeft = DelLeft(c)
    if not ((nLeft == 0 and bIdle) or nT >= c_nDelBatchMaxS + 2) then
      return
    end
    local nTimeouts = StatSum("editor timeout=(%d+)") - c.nTimeout0
    local nBatches = StatSum("applied part delete batch %(%d+%)=(%d+)") - c.nApplied0
    Record("bw_delete_batch", c.nPlaced == 10 and nLeft == 0 and nT <= c_nDelBatchMaxS and nTimeouts == 0,
      string.format("placed=%d left=%d batchesApplied=%d editorTimeouts=%d t=%.1fs (max %ds) committed=%s", c.nPlaced,
        nLeft, nBatches, nTimeouts, nT, c_nDelBatchMaxS, tostring(c.bQueued)))
    c.sPhase, c.nAt = "settle", s.nStageTime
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
      Bridge.SetLoopLagMs(tCase.nLagMs or s.nLagMs or 0)
      bw.tLastPart = nil
      if tCase.bPipe or tCase.bTerrainWater or tCase.bHabitat or tCase.bWaterUndo or tCase.bBigFence then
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
    if tCase.bTerrainWater and c.sPhase ~= "settle" then
      StepTerrainWater(c, nT)
      return
    end
    if tCase.bHabitat and c.sPhase ~= "settle" then
      StepHabitat(c, nT)
      return
    end
    if tCase.bWaterUndo and c.sPhase ~= "settle" then
      StepWaterUndo(c, nT)
      return
    end
    if tCase.bBigFence and c.sPhase ~= "settle" then
      StepBigFence(c, nT)
      return
    end
    if tCase.bBatch and c.sPhase ~= "settle" and c.sPhase ~= "clear" then
      StepBatch(c, nT)
      return
    end
    if tCase.bDelBatch and c.sPhase ~= "settle" then
      StepDelBatch(c, nT)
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
        if tCase.sPersistName ~= nil then
          c.nMirrorPid0, c.nLocalPid0 = nMirror == 1 and next(tMirror) or nil, nLocal == 1 and next(tLocal) or nil
          c.nMinM, c.nMaxM, c.nMinL, c.nMaxL, c.bRecreated = nMirror, nMirror, nLocal, nLocal, false
          c.nParts0 = StatSum("applied part[^=]*=(%d+)")
          c.sPhase, c.nAt, c.nNextPoll = "persist", s.nStageTime, 0
          return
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
    if c.sPhase == "persist" then
      if nT < c.nNextPoll then
        return
      end
      c.nNextPoll = nT + 0.5
      local nMirror, tMirror = PartsNear(tCase.sPart, c.x + c_nMirrorDxM, c.y, c.z)
      local nLocal, tLocal = PartsNear(tCase.sPart, c.x, c.y, c.z)
      nMirror, nLocal = nMirror - c.nM0, nLocal - c.n0
      c.nMinM, c.nMaxM = math.min(c.nMinM, nMirror), math.max(c.nMaxM, nMirror)
      c.nMinL, c.nMaxL = math.min(c.nMinL, nLocal), math.max(c.nMaxL, nLocal)
      -- A different placement ID at the spot: the copy was removed and placed again (the flicker).
      c.bRecreated = c.bRecreated or (nMirror >= 1 and tMirror[c.nMirrorPid0] == nil) or
        (nLocal >= 1 and tLocal[c.nLocalPid0] == nil)
      if nT < c_nPersistS then
        return
      end
      local nApplies = StatSum("applied part[^=]*=(%d+)") - c.nParts0
      Record(tCase.sPersistName, c.nMirrorPid0 ~= nil and c.nLocalPid0 ~= nil and c.nMinM == 1 and c.nMaxM == 1 and
        c.nMinL == 1 and c.nMaxL == 1 and not c.bRecreated and nApplies / c_nPersistS < 1,
        string.format("part=%s mirror=%d..%d local=%d..%d recreated=%s windowApplies=%d lagMs=%d persist=%.0fs",
          tCase.sPart, c.nMinM, c.nMaxM, c.nMinL, c.nMaxL, tostring(c.bRecreated), nApplies, Bridge.GetLoopLagMs(),
          c_nPersistS))
      c.sPhase = "clear"
      return
    end
    if c.sPhase == "clear" then
      Clear(c)
      c.sPhase, c.nAt = "settle", s.nStageTime
      return
    end
    -- Next case once the clean-up has applied and no sync module still works (3 s cap). The 1 s floor covers the
    -- SetNewMode("Select") some cases end with; every case has its own spot c_nSpacingM further on.
    local bIdle = nT >= 1.0 and bw.co == nil and not Bridge.IsApplying() and require("PZ2Coop.BuildSync").IsIdle() and
      require("PZ2Coop.TerrainSync").IsIdle() and require("PZ2Coop.WaterSync").IsIdle()
    if bIdle or nT >= 3.0 then
      local nLeft = tCase.sPart ~= nil and (PartsNear(tCase.sPart, c.x, c.y, c.z) - (c.n0 or 0) +
        PartsNear(tCase.sPart, c.x + c_nMirrorDxM, c.y, c.z) - (c.nM0 or 0)) or 0
      Log(string.format("bw: %s settled in %.1fs idle=%s leftOver=%d", tCase.sName, nT, tostring(bIdle), nLeft))
      bw.c = nil
    end
  end

  return {
    bw_case = StepCase,
  }
end
