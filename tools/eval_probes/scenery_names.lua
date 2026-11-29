-- Eval probe: scenery resource names matching batch-4 object kinds (BLD-01..06). Read-only.
--   python tools/test_live_game.py --eval-file tools/eval_probes/scenery_names.lua --warm --keep-open
-- Lists, per pattern, up to 12 part names from the ModularScenery database plus whether each is a path extra.
local db = api.database
local ps = db.GetPreparedStatementInstance("ModularScenery", "GetSceneryPartDataForTestWithContentPack")
db.BindComplete(ps)
db.Step(ps)
local tAll = db.GetAllResults(ps, false) or {}
local SceneryUtils = require("Editors.Scenery.Utils.SceneryUtils")
local tPatterns = PATTERNS or {"bench", "picnic", "table", "seat", "pump", "filter", "sign", "billboard", "screen",
  "shop", "kiosk", "stall", "drink", "food"}
local tOut, nTotal = {}, 0
for _, sPat in ipairs(tPatterns) do
  local tHits = {}
  for _, part in pairs(tAll) do
    local sName = part[2] or part[1]
    if type(sName) == "string" and string.find(string.lower(sName), sPat, 1, true) and #tHits < 12 then
      local bOk, bExtra = pcall(SceneryUtils.IsPathExtra, sName)
      tHits[#tHits + 1] = sName .. ((bOk and bExtra) and "*" or "")
    end
  end
  tOut[#tOut + 1] = sPat .. ": " .. table.concat(tHits, ",")
end
for _ in pairs(tAll) do
  nTotal = nTotal + 1
end
return "parts=" .. nTotal .. " (*=path extra) | " .. table.concat(tOut, " | ")
