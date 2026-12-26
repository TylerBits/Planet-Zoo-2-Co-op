-- Autotest plan module (loaded lazily by pz2coop.autotest.lua).
-- Plans "pair_host" / "pair_guest": two real PCs in one room (tools/pair_test.py). Once the zoo is up on both, each side
-- waits for steps: trigger "pairstep,run.<id>,case.<name>" plus Lua code in autotest_eval.lua. The code returns a value,
-- or a function that is called every frame with the seconds since the step began until it returns something other
-- than nil. The answer is one line: "AUTOTEST_STEP <id> OK <percent-encoded json>" or "AUTOTEST_STEP <id> ERR <why>".
-- Steps with a name of their own: "join" (guest, room code in ",join.<code>"), "loss" (the next lost connection is
-- wanted) and "end".
local global = _G
local api = global.api
local string = global.string
local tostring = global.tostring
local type = global.type
local pcall = global.pcall
local rawget = global.rawget
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local Eval = require("PZ2Coop.AT_Eval")

local Plan = module(...)

local c_nJoinTimeout = 300.0
local c_nJoinedFor = 5.0 -- the guest must stand in the host's zoo this long before it counts as joined
local c_nStepTimeout = 120.0

Plan.Register = function(ctx)
  local s, Log, Record, SetStage = ctx.s, ctx.Log, ctx.Record, ctx.SetStage
  local p = {nGoodFor = 0, nLast = 0}
  s.pair = p

  local Answer = function(_sId, _bOk, _v)
    local sText = tostring(_v)
    if _bOk then
      local bRun, bJson, sJson = pcall(function() return api.json.Stringify({v = _v}) end)
      if not bRun or not bJson or type(sJson) ~= "string" then
        _bOk, sText = false, "answer is not JSON: " .. tostring(_v)
      else
        -- Bridge.Log turns quotes and backslashes into ': percent-encoded they arrive (pair_test.py decodes).
        sText = string.gsub(sJson, '[%%"\\]', {["%"] = "%25", ['"'] = "%22", ["\\"] = "%5C"})
      end
    end
    Bridge.Log("AUTOTEST_STEP " .. _sId .. (_bOk and " OK " or " ERR ") .. string.gsub(sText, "[\r\n]+", " "))
    Bridge.Flush(true)
  end

  -- A connection that drops without a "loss" step before it is reported at once: no case can pass after it.
  local WatchLink = function()
    local bNow = Bridge.IsPeerConnected() == true
    if p.bLinked and not bNow then
      local tSession = Bridge.GetSession()
      Bridge.Log("AUTOTEST_PAIR " .. (p.bLossWanted and "closed" or "lost") .. " reason=" ..
        tostring(tSession.sDisconnectReason or tSession.sError))
      p.bLossWanted = false
    end
    p.bLinked = bNow
  end

  local StepIdle = function()
    WatchLink()
    local t = p.tStep
    if t == nil then
      return
    end
    t.nT = s.nStageTime - t.nAt
    local bOk, v = pcall(t.fn, t.nT)
    if not bOk or v ~= nil then
      p.tStep = nil
      Answer(t.sId, bOk, v)
    elseif t.nT > c_nStepTimeout then
      p.tStep = nil
      Answer(t.sId, false, "step " .. t.sName .. " gave no answer in " .. c_nStepTimeout .. " s")
    end
  end

  local StepJoin = function()
    if not p.bJoinSent then
      if s.sJoin == nil then
        Record("pair_joined", false, "no room code in the trigger")
        SetStage("cleanup")
        return
      end
      p.bJoinSent, p.nGoodFor, p.nLast = true, 0, 0
      Bridge.ClearDisconnectReason()
      Bridge.GetSession().sError = nil
      -- As StartJoin in pz2coop.ui.lua, so the automatic reconnect knows the room.
      local tUi = rawget(global, "__PZ2CoopUIState")
      local tArgs = {code = s.sJoin}
      if tUi ~= nil then
        tUi.tLastJoin = tArgs
      end
      Bridge.SendCommand("join", tArgs)
      Log("sent join command")
      return
    end
    local tSession = Bridge.GetSession()
    local bIn = Bridge.GetRole() == "client" and Bridge.IsPeerConnected() == true and Bridge.IsSyncedPark() and
      not Bridge.IsStartScreenActive() and not Bridge.IsLoading() and not Bridge.IsTransferring()
    p.nGoodFor = bIn and (p.nGoodFor + (s.nStageTime - p.nLast)) or 0
    p.nLast = s.nStageTime
    local sWhy = tSession.sError or tSession.sDisconnectReason
    if p.nGoodFor >= c_nJoinedFor then
      p.bLinked = true
      Record("pair_joined", true, string.format("in the host's zoo after %.1f s", s.nStageTime))
      SetStage("pair_idle")
    elseif sWhy ~= nil or s.nStageTime >= c_nJoinTimeout then
      Record("pair_joined", false, string.format("after %.1f s: %s role=%s connected=%s park=%s loading=%s",
        s.nStageTime, tostring(sWhy or "timed out"), tostring(Bridge.GetRole()), tostring(Bridge.IsPeerConnected()),
        tostring(Bridge.IsSyncedPark()), tostring(Bridge.IsLoading())))
      SetStage("pair_idle") -- stays up: a rejoin case may try again
    end
  end

  p.OnTrigger = function(_sTrigger)
    local sId = string.match(_sTrigger, ",run%.([%w_-]+)") or "none"
    local sName = string.match(_sTrigger, ",case%.([%w_]+)") or "?"
    local sHex = Bridge.TakeAutotestEvalHex()
    if s.sStage ~= "pair_idle" then
      Answer(sId, false, "not ready for steps (stage " .. tostring(s.sStage) .. ")")
    elseif p.tStep ~= nil then
      Answer(sId, false, "step " .. p.tStep.sName .. " is still running")
    elseif sName == "end" then
      p.bLossWanted = true
      Answer(sId, true, true)
      SetStage("cleanup")
    elseif sName == "loss" then
      p.bLossWanted = true
      Answer(sId, true, true)
    elseif sName == "join" then
      s.sJoin = string.match(_sTrigger, ",join%.([%w-]+)")
      p.bJoinSent = false
      Answer(sId, true, true)
      SetStage("pair_join")
    else
      local sCode = Eval.DecodeHex(sHex)
      if sCode == nil then
        Answer(sId, false, "no code came with step " .. sName)
        return
      end
      local fnChunk, sErr = rawget(global, "load")(sCode, "=" .. sName, "t", global)
      if fnChunk == nil then
        Answer(sId, false, "compile error: " .. tostring(sErr))
        return
      end
      local bOk, v = pcall(fnChunk)
      if bOk and type(v) == "function" then
        p.tStep = {sId = sId, sName = sName, fn = v, nAt = s.nStageTime}
      else
        Answer(sId, bOk, v)
      end
    end
  end

  return {
    pair_idle = StepIdle,
    pair_join = StepJoin,
  }
end
