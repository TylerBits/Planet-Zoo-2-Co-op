-- Autotest plan module (loaded lazily by pz2coop.autotest.lua). Plan "lake_look" (WTR-01: the game crashed on turning
-- water into tropical water). Career Zoo 2 has 6 lakes. The game's own info panel route changes them to "tropical" and
-- others, one lake and all at once; each change must reach the friend, and a friend's change must show here.
local global = _G
local api = global.api
local string = global.string
local math = global.math
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local Vector3 = require("Vector3")
local Bridge = require("PZ2Coop.Bridge")

local Plan = module(...)

-- components.ui.lakeinfopopup.lua, tLakeColourPresets
local c_tPresets = {
  tropical = {id = "tropical", vAbsorptionColour = {0.302, 0.922, 0.988}, nAbsorption = 0.45, vFogColour = {0.173, 0.471, 0.596},
    nFogging = 0.25, nMotes = 0.5},
  swamp = {id = "swamp", vAbsorptionColour = {0.29, 0.459, 0}, nAbsorption = 1, vFogColour = {0.22, 0.333, 0.114},
    nFogging = 0.6, nMotes = 1},
}
local c_tOwn = {{"swamp", false}, {"tropical", false}, {"swamp", true}, {"tropical", true}}
local c_nStepTime = 4.0
local c_nEps = 0.01

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  s.ll = nil

  local Lakes = function()
    return api.world.GetWorldAPIs().gameterrain:GetAllLakes() or {}
  end

  local Has = function(_nLakeID, _sPreset)
    local bOk, tCol = pcall(function() return api.world.GetWorldAPIs().gameterrain:GetLakeColourData(_nLakeID) end)
    if not bOk or type(tCol) ~= "table" or tCol.vFogColour == nil then
      return false
    end
    local v, w = tCol.vFogColour, c_tPresets[_sPreset].vFogColour
    return math.abs(v:GetX() - w[1]) < c_nEps and math.abs(v:GetY() - w[2]) < c_nEps and math.abs(v:GetZ() - w[3]) < c_nEps
  end

  local CountWith = function(_sPreset)
    local n = 0
    for _, nLakeID in ipairs(Lakes()) do
      n = n + (Has(nLakeID, _sPreset) and 1 or 0)
    end
    return n
  end

  -- The panel's own request (LakeInfoPopUp._RequestModify).
  local OwnChange = function(_sPreset, _bAll)
    local tWorld = api.world.GetWorldAPIs()
    local p = c_tPresets[_sPreset]
    local tEntries = {id = p.id, bUseNaturalColour = true, vAbsorptionColour = Vector3:new(p.vAbsorptionColour[1],
      p.vAbsorptionColour[2], p.vAbsorptionColour[3]), nAbsorption = p.nAbsorption, vFogColour = Vector3:new(p.vFogColour[1],
      p.vFogColour[2], p.vFogColour[3]), nFogging = p.nFogging, vMistColour = Vector3:new(1, 1, 1), nMist = 0, nBubbles = 0,
      nMotes = p.nMotes}
    local mode = tWorld.ModeHelperComponent:GetCurrentMode(require("Editors.Shared.BaseEditMode").GetModeHelperEntity())
    return mode:RequestChange(function()
      local oList = nil
      for i, nLakeID in ipairs(Lakes()) do
        if (_bAll or i == 1) and tWorld.gameterrain:GetAquariumFromLake(nLakeID) == nil then
          oList = tWorld.gameterrain:CreateLakeModifyOperation(nLakeID, tEntries, oList)
        end
      end
      return oList
    end)
  end

  local StepRun = function()
    local ll = s.ll
    if ll == nil then
      ll = {nStep = 0, nAt = s.nStageTime, tSent = {}, fnSend = Bridge.SendPacket, nLakes = #Lakes(), nOpen = 0}
      for _, nLakeID in ipairs(Lakes()) do -- "apply to all" leaves aquariums out, like the panel
        ll.nOpen = ll.nOpen + (api.world.GetWorldAPIs().gameterrain:GetAquariumFromLake(nLakeID) == nil and 1 or 0)
      end
      s.ll = ll
      Bridge.SendPacket = function(_nType, _sFile, _tData)
        if _nType == 0x22 and type(_tData) == "table" and _tData.k == "water" then
          ll.tSent[#ll.tSent + 1] = _tData
        end
        return ll.fnSend(_nType, _sFile, _tData)
      end
      require("Editors.Shared.BaseUIMode").SetNewMode("Select")
      return
    end
    local nT = s.nStageTime - ll.nAt
    if nT < (ll.nStep == 0 and 7.0 or c_nStepTime) then -- water sync ignores the first 5 s
      return
    end
    local tDone = c_tOwn[ll.nStep]
    if tDone ~= nil then
      local n, nLook, sOps = CountWith(tDone[1]), 0, ""
      for _, d in ipairs(ll.tSent) do
        nLook = nLook + (d.op == "look" and 1 or 0)
        sOps = sOps .. " " .. tostring(d.op)
      end
      local nWant = tDone[2] and ll.nOpen or 1
      Record("ll_own_" .. tDone[1] .. (tDone[2] and "_all" or "_one"), n == nWant and nLook == nWant and nLook == #ll.tSent and
        #Lakes() == ll.nLakes, string.format("lakes=%d with it=%d sent:%s", #Lakes(), n, sOps))
      ll.tLast = ll.tSent[1] or ll.tLast
    end
    ll.nStep, ll.nAt, ll.tSent = ll.nStep + 1, s.nStageTime, {}
    local tNext = c_tOwn[ll.nStep]
    if tNext ~= nil then
      Log("lake_look: asked=" .. tostring(OwnChange(tNext[1], tNext[2])))
    elseif ll.nStep == #c_tOwn + 1 then
      if ll.tLast == nil or ll.tLast.op ~= "look" then
        Record("ll_friend_swamp", false, "no look packet to give back")
        ll.nStep = #c_tOwn + 2
        return
      end
      local p = c_tPresets.swamp
      Bridge.InjectMsgForTest({sKind = "packet", nType = 0x22, nSender = 0, tData = {k = "water", op = "look", x = ll.tLast.x,
        y = ll.tLast.y, z = ll.tLast.z, look = {vAbsorptionColour = p.vAbsorptionColour, nAbsorption = p.nAbsorption,
        vFogColour = p.vFogColour, nFogging = p.nFogging, nMotes = "x", vMistColour = 7}}})
    else
      Record("ll_friend_swamp", CountWith("swamp") == 1 and #ll.tSent == 0, string.format(
        "with it=%d (want 1) sent back=%d", CountWith("swamp"), #ll.tSent))
      Bridge.SendPacket = ll.fnSend
      SetStage("cleanup")
    end
  end

  return {ll_run = StepRun}
end
