-- Education board species/topic sync (src/ovl_mod/pz2coop.educationsync.lua), SYNC-02. Same shape as OpenSync.
--   read:  education:GetEducationSourceUIData() (entityID -> {nType, bStaff, ...}), GetEducationSourceData(id)
--          (.sSpecies, .bContentTypeUnset, .nContentTypeIndex; helpers.educationuiutils.lua:30,56,89,126)
--   write: SetEducationSourceSpecies(id, sSpecies|nil), SetEducationSourceContentTypeIndex(id, n),
--          UnsetEducationSourceContentType(id) (helpers.educationuiutils.lua:100,163,167,175,185)
-- No message carries a board edit to us, so a 1 s poll compares with the last state and sends packet 0x30
-- {k = "edu", x, y, z (cm), sp = species|"", un = bool, ci = topic index}. A board is found by its position, never by
-- entity ID (AGENTS.md rule 3). Applies update the known state, so they are never sent back. A strict guest's own edit
-- is undone, as OpenSync does. The zoo save keeps the settings, so a join needs nothing here.
local global = _G
local api = global.api
local math = global.math
local string = global.string
local pairs = global.pairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local require = global.require
local Bridge = require("PZ2Coop.Bridge")
local BuildSync = require("PZ2Coop.BuildSync")

local EducationSync = module(...)

local c_nPacket = 0x30
local c_nPollInterval = 1.0
local c_nMatchCm = 100 -- ponytail: nearest board within 1 m horizontally; boards stand metres apart
local c_nMaxCm = 10000000
local c_nAreaHalfCm = 2000 -- the board's own placement job, if still queued, runs first
local c_nLogLimit = 200

local s = {
  bInstalled = false,
  nPollTimer = 0,
  nLogs = 0,
  tKnown = nil, -- id -> {sp, un, ci, x, y, z (cm)}; nil until the first poll of this zoo
}

local Log = function(_s)
  if s.nLogs < c_nLogLimit then
    s.nLogs = s.nLogs + 1
    Bridge.Log("education sync: " .. _s)
  end
end

local Cm = function(_n)
  return math.floor(_n * 100 + 0.5)
end

local Education = function()
  local tWorld = api.world.GetWorldAPIs()
  return tWorld ~= nil and tWorld.education or nil, tWorld
end

-- Only boards with a species/topic choice; staff and audio guides have no such setting.
local ReadBoards = function(_edu, _tWorld)
  local tOut = {}
  for id, tSrc in pairs(_edu:GetEducationSourceUIData() or {}) do
    if tSrc.bStaff ~= true and tSrc.nType ~= _edu.EducationSourceType_AudioGuide
        and tSrc.nType ~= _edu.EducationSourceType_AnimalTalk and tSrc.nType ~= _edu.EducationSourceType_RoamingTalk then
      local bOk, v = pcall(function() return _tWorld.transform:CalculateWorldTransform(id):GetPos() end)
      local tData = _edu:GetEducationSourceData(id)
      if bOk and v ~= nil and tData ~= nil then
        tOut[id] = {sp = tData.sSpecies or "", un = tData.bContentTypeUnset == true, ci = tData.nContentTypeIndex or 0,
          x = Cm(v:GetX()), y = Cm(v:GetY()), z = Cm(v:GetZ())}
      end
    end
  end
  return tOut
end

local Same = function(_a, _b)
  return _a.sp == _b.sp and _a.un == _b.un and (_a.un or _a.ci == _b.ci)
end

local WriteBoard = function(_edu, _id, _t)
  _edu:SetEducationSourceSpecies(_id, _t.sp ~= "" and _t.sp or nil)
  if _t.un then
    _edu:UnsetEducationSourceContentType(_id)
  else
    _edu:SetEducationSourceContentTypeIndex(_id, _t.ci)
  end
end

local Apply = function(_fnSet)
  Bridge.BeginApply()
  local bOk, sErr = pcall(_fnSet)
  Bridge.EndApply()
  return bOk, sErr
end

local Poll = function(_bSending)
  local edu, tWorld = Education()
  if edu == nil then
    return
  end
  local bGuest = Bridge.IsStrictGuest()
  local tNow = ReadBoards(edu, tWorld)
  for id, t in pairs(tNow) do
    local tOld = s.tKnown ~= nil and s.tKnown[id] or nil
    if tOld ~= nil and not Same(t, tOld) then
      if bGuest then
        Apply(function() WriteBoard(edu, id, tOld) end)
        tNow[id] = tOld
        BuildSync.Count("undone education edit")
        Log("guest edit of an education board undone")
      elseif _bSending then
        BuildSync.Count("sent education")
        Log(string.format("local board at %d,%d,%d species=%s topic=%s", t.x, t.y, t.z, t.sp, t.un and "none" or tostring(t.ci)))
        Bridge.SendPacket(c_nPacket, nil, {k = "edu", x = t.x, y = t.y, z = t.z, sp = t.sp, un = t.un, ci = t.ci})
      end
    end
  end
  s.tKnown = tNow
end

local IsCm = function(_n)
  return type(_n) == "number" and _n == math.floor(_n) and math.abs(_n) <= c_nMaxCm
end

local Job_Apply = function(_d)
  local edu, tWorld = Education()
  if edu == nil then
    BuildSync.Fail("education API unavailable")
    return
  end
  local tNow = ReadBoards(edu, tWorld)
  local nBest, nBestD = nil, c_nMatchCm + 1
  for id, t in pairs(tNow) do
    local nD = math.max(math.abs(t.x - _d.x), math.abs(t.z - _d.z))
    if nD < nBestD then
      nBest, nBestD = id, nD
    end
  end
  if nBest == nil then
    BuildSync.Count("education unmatched")
    BuildSync.Fail(string.format("no education board near %d,%d", _d.x, _d.z)) -- retried: its placement may still come
    return
  end
  local tWant = {sp = _d.sp, un = _d.un, ci = _d.ci}
  local bOk, sErr = Apply(function() WriteBoard(edu, nBest, tWant) end)
  if not bOk then
    BuildSync.Fail("education: " .. tostring(sErr), true)
    return
  end
  if s.tKnown ~= nil then
    local tAfter = ReadBoards(edu, tWorld)[nBest]
    if tAfter ~= nil then
      s.tKnown[nBest] = tAfter
    end
  end
  BuildSync.Count("applied education")
  Log(string.format("remote board at %d,%d species=%s topic=%s (matched %d cm)", _d.x, _d.z, _d.sp,
    _d.un and "none" or tostring(_d.ci), nBestD))
end

-- ---- module API ------------------------------------------------------------------------------------------
EducationSync.Install = function()
  s.bInstalled = true
  s.nPollTimer = 0
  s.tKnown = nil
end

EducationSync.Uninstall = function()
  s.bInstalled = false
end

-- A newly loaded zoo: its boards are learned again, nothing is sent for them.
EducationSync.ResetSnapshot = function()
  s.tKnown = nil
  s.nPollTimer = 0
end

EducationSync.Update = function(_nDt, _bSending)
  if not s.bInstalled then
    return
  end
  s.nPollTimer = s.nPollTimer + _nDt
  if s.nPollTimer < c_nPollInterval or Bridge.IsApplying() then
    return
  end
  s.nPollTimer = 0
  local bOk, sErr = pcall(Poll, _bSending)
  if not bOk then
    Log("poll error: " .. tostring(sErr))
  end
end

EducationSync.OnPacket = function(_tMsg)
  local d = _tMsg.tData
  if _tMsg.nType ~= c_nPacket or type(d) ~= "table" or d.k ~= "edu" then
    return false
  end
  if not (IsCm(d.x) and IsCm(d.y) and IsCm(d.z) and type(d.sp) == "string" and #d.sp < 128
      and type(d.un) == "boolean" and IsCm(d.ci) and d.ci >= 0) then
    Log("dropped invalid edu packet")
    return true
  end
  BuildSync.QueueEvent(function() Job_Apply(d) end, BuildSync.AreaAround(d.x, d.z, c_nAreaHalfCm))
  return true
end
