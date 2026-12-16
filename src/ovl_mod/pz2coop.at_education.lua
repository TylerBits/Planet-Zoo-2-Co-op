-- Autotest plan module (loaded lazily by pz2coop.autotest.lua): education board species/topic sync (EducationSync, SYNC-02).
-- Career zoo; uses a board the zoo already has (no placement). Host edits its species/topic -> one 0x30 {k="edu"} goes out;
-- a builder's packet (fake slot 2) restores the old values without bouncing back; a strict guest's own edit is undone.
local global = _G
local api = global.api
local pairs = global.pairs
local ipairs = global.ipairs
local table = global.table
local type = global.type
local tostring = global.tostring
local require = global.require
local Bridge = require("PZ2Coop.Bridge")

local Plan = module(...)

Plan.Register = function(ctx)
  local s, Record, SetStage = ctx.s, ctx.Record, ctx.SetStage
  s.ed = nil -- per-run state (Register runs once per Autotest.Start)

  local c_nPoll = 1.5 -- past EducationSync's 1 s poll

  local Edu = function()
    return api.world.GetWorldAPIs().education
  end

  local FindBoard = function(_edu)
    local nBest
    for id, t in pairs(_edu:GetEducationSourceUIData() or {}) do
      if t.bStaff ~= true and t.nType ~= _edu.EducationSourceType_AudioGuide and t.nType ~= _edu.EducationSourceType_AnimalTalk
          and t.nType ~= _edu.EducationSourceType_RoamingTalk and (nBest == nil or id < nBest) then
        local tSp = _edu:GetSpeciesForEducationSourceUI(id) or {}
        if #tSp > 0 then
          nBest = id
        end
      end
    end
    return nBest
  end

  local Read = function(_edu, _id)
    local d = _edu:GetEducationSourceData(_id)
    return {sp = d.sSpecies or "", un = d.bContentTypeUnset == true, ci = d.nContentTypeIndex or 0}
  end

  local Same = function(_a, _b)
    return _a.sp == _b.sp and _a.un == _b.un and (_a.un or _a.ci == _b.ci)
  end

  local Show = function(_t)
    return _t.sp .. "/" .. (_t.un and "unset" or tostring(_t.ci))
  end

  local StepStart = function()
    local edu = Edu()
    local nCount = 0
    for _ in pairs(edu:GetEducationSourceUIData() or {}) do
      nCount = nCount + 1
    end
    local id = FindBoard(edu)
    Record("ed_board_found", id ~= nil, "sources=" .. nCount .. " board with species options=" .. tostring(id))
    if id == nil then
      SetStage("cleanup")
      return
    end
    local tOld = Read(edu, id)
    local tSp = edu:GetSpeciesForEducationSourceUI(id)
    local sNew
    for _, t in ipairs(tSp) do
      if t.sSpecies ~= tOld.sp then
        sNew = t.sSpecies
        break
      end
    end
    local p = {id = id, tOld = tOld, tSent = {}, fnSend = Bridge.SendPacket, sPhase = "cache", nAt = s.nStageTime,
      sNew = sNew or tOld.sp}
    s.ed = p
    Bridge.SendPacket = function(_nType, _sFile, _tData)
      if type(_tData) == "table" and _tData.k == "edu" then
        table.insert(p.tSent, _tData)
      end
      return p.fnSend(_nType, _sFile, _tData)
    end
    Bridge.InjectMsgForTest({sKind = "event", tData = {event = "players", self = 0, list = {
      {slot = 0, role = "host", id = "1", name = "Host"},
      {slot = 2, role = "builder", id = "76561197960265730", name = "Ghost 2"}}}})
    Record("ed_species_options", sNew ~= nil, "board " .. id .. " now " .. Show(tOld) .. " options=" .. #tSp)
    SetStage("ed_run")
  end

  local Finish = function()
    local p = s.ed
    Bridge.SetStrictGuestOverride(nil)
    Bridge.SendPacket = p.fnSend
    SetStage("cleanup")
  end

  local StepRun = function()
    local p = s.ed
    local edu = Edu()
    local nT = s.nStageTime - p.nAt
    local tNow = Read(edu, p.id)
    if p.sPhase == "cache" then
      if nT >= c_nPoll then
        edu:SetEducationSourceSpecies(p.id, p.sNew ~= "" and p.sNew or nil)
        p.sPhase, p.nAt = "own", s.nStageTime
      end
    elseif p.sPhase == "own" then
      if #p.tSent == 0 and nT < c_nPoll + 1.5 then
        return
      end
      local d = p.tSent[1]
      Record("ed_sent", #p.tSent == 1 and d.sp == p.sNew and d.x ~= nil, "species " .. p.tOld.sp .. " -> " .. p.sNew ..
        " sent=" .. #p.tSent .. (d ~= nil and (" at " .. d.x .. "," .. d.z) or ""))
      if d == nil then
        Finish()
        return
      end
      p.tPkt, p.nSent = d, #p.tSent
      Bridge.InjectMsgForTest({sKind = "packet", nType = 0x30, nSender = 2, tData = {k = "edu", x = d.x, y = d.y, z = d.z,
        sp = p.tOld.sp, un = p.tOld.un, ci = p.tOld.ci}})
      p.sPhase, p.nAt = "builder", s.nStageTime
    elseif p.sPhase == "builder" then
      if nT < c_nPoll + 1.5 then
        return
      end
      Record("ed_applied", Same(tNow, p.tOld) and #p.tSent == p.nSent, "builder restored " .. Show(p.tOld) .. " now " ..
        Show(tNow) .. " sent back=" .. (#p.tSent - p.nSent))
      Bridge.SetStrictGuestOverride(true)
      edu:SetEducationSourceSpecies(p.id, p.sNew ~= "" and p.sNew or nil)
      p.sPhase, p.nAt = "guest", s.nStageTime
    elseif p.sPhase == "guest" then
      if nT < c_nPoll + 1.5 then
        return
      end
      Record("ed_guest_readonly", Same(tNow, p.tOld) and #p.tSent == p.nSent, "guest edit, now " .. Show(tNow) ..
        " sent=" .. (#p.tSent - p.nSent))
      Finish()
    end
  end

  return {
    ed_start = StepStart,
    ed_run = StepRun,
  }
end
