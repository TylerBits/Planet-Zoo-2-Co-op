-- Step 3.4 / 4.1 probe: restores sculpted open ground from a height grid (0x22 k="ground") and times a digest pass.
-- Results: lua: PROBE lines in diag.log.
local global = _G
local api = global.api
local B, R, T = require("PZ2Coop.BuildSync"), require("PZ2Coop.RegionSync"), require("PZ2Coop.TerrainSync")
local Bridge = require("PZ2Coop.Bridge")
local Now = api.time.GetTotalTimeUnscaled
local vCam = api.world.GetWorldAPIs().CameraModeManager:GetPosYPRZoom()
local x0, z0 = math.floor(vCam:GetX()) - 80, math.floor(vCam:GetZ()) + 20
local n = 30
local Log = function(s) Bridge.Log("PROBE " .. s) end
local Heights = function()
  local t = {}
  for i = 0, n - 1 do
    for j = 0, n - 1 do
      t[i * n + j + 1] = R.GroundY(x0 + i, z0 + j)
    end
  end
  return t
end
local Off = function(a, b)
  local nMax, nSum = 0, 0
  for k, v in pairs(a) do
    local d = math.abs(v - (b[k] or v)) * 100
    nMax, nSum = math.max(nMax, d), nSum + d
  end
  return string.format("worst %.1f cm avg %.2f cm", nMax, nSum / (n * n))
end
B.QueueJob(function()
  Log("camera " .. vCam:GetX() .. "," .. vCam:GetZ() .. " undo free " .. tostring(B.IsUndoFree()) .. " y " .. tostring(R.GroundY(x0, z0)))
  Bridge.BeginApply()
  local t0 = Now()
  local tBefore = Heights()
  Log(string.format("sample %d cells %.3f s", n * n, Now() - t0))
  local cx, cz = x0 + n / 2, z0 + n / 2
  local y = R.GroundY(cx, cz)
  local ok = T.Yielding_ApplyDabs({
    {op = "flatten", x = cx * 100, y = math.floor(y * 100), z = cz * 100, sz = 800, int = 1000, dx = 0, dy = 1000, dz = 0,
      ox0 = cx * 100, oy0 = math.floor(y * 100) + 250, oz0 = cz * 100},
    {op = "flatten", x = (cx - 4) * 100, y = math.floor(y * 100), z = (cz + 3) * 100, sz = 500, int = 1000, dx = 0, dy = 1000,
      dz = 0, ox0 = cx * 100, oy0 = math.floor(y * 100) - 150, oz0 = cz * 100}})
  for _ = 1, 30 do coroutine.yield() end
  Log("sculpt ok=" .. tostring(ok) .. " " .. Off(tBefore, Heights()))
  Bridge.EndApply()
  local c = {}
  for k = 1, n * n do
    c[#c + 1] = k
    c[#c + 1] = math.floor(tBefore[k] * 100 + 0.5)
  end
  local t1 = Now()
  R.OnPacket({nType = 0x22, nSender = 0, tData = {k = "ground", x0 = x0 * 100, x1 = (x0 + n) * 100, z0 = z0 * 100,
    z1 = (z0 + n) * 100, y0 = -10000, y1 = 30000, tg = {x0 = x0 * 100, z0 = z0 * 100, nx = n, nz = n, c = c}}})
  B.QueueEvent(function()
    Log(string.format("repair %.2f s ", Now() - t1) .. Off(tBefore, Heights()))
    local t3 = Now()
    for _ = 1, 200 do coroutine.yield() end
    Log(string.format("baseline 200 frames %.2f s", Now() - t3))
    local t2, nFrames, nObjs = Now(), 0, 0
    for i = -2, 2 do
      for j = -2, 2 do
        local xc, zc = vCam:GetX() + i * 32, vCam:GetZ() + j * 32
        local yc = R.GroundY(xc, zc)
        if yc ~= nil then
          local co = coroutine.create(function() return B.Yielding_ListNear(xc * 100, yc * 100, zc * 100, 3600) end)
          local ok2, tList = true, nil
          while coroutine.status(co) ~= "dead" do
            ok2, tList = coroutine.resume(co)
            nFrames = nFrames + 1
            coroutine.yield()
          end
          nObjs = nObjs + (ok2 and type(tList) == "table" and #tList or 0)
          if not ok2 then Log("list error " .. tostring(tList)) end
        end
      end
    end
    Log(string.format("digest 25 cells: %d objects, %d frames, %.2f s", nObjs, nFrames, Now() - t2))
  end, B.AreaAround((x0 + n / 2) * 100, (z0 + n / 2) * 100, 1500))
end)
return "queued"
