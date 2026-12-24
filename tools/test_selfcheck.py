"""Offline test for src/ovl_mod/pz2coop.selfcheck.lua (run: python tools/test_selfcheck.py).

Each self-check must log a broken state once, stay silent in a healthy one, and never repeat itself every second; the
bug report snapshot must survive a part that fails and never contain a player's name.
"""
import pathlib
import sys

import lupa

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "src" / "ovl_mod" / "pz2coop.selfcheck.lua").read_text(encoding="utf-8")

HARNESS = r"""
log = {}
pos, spawnOf, bodies, cars, missing = {}, {}, {}, {}, {}
local function vec(p) return {GetX = function() return p[1] end, GetY = function() return p[2] end, GetZ = function() return p[3] end} end
local world = {
  transform = {
    HasTransform = function(_, e) return pos[e] ~= nil end,
    CalculateWorldTransform = function(_, e) return {GetPos = function() return vec(pos[e]) end} end,
  },
  vehicles = {GetSpawnPoint = function(_, e) return spawnOf[e] end},
  CameraModeManager = {GetPosYPRZoom = function() return vec({1, 2, 3}) end},
  spatial = {Flag_Scenery = 4, SphereQuery = function() return {77} end},
}
api = {world = {GetWorldAPIs = function() return world end}, time = {GetDeltaTimeUnscaled = function() return 0.016 end},
  entity = {GetEntityName = function() return "Rock" end}}
local mods = {
  ["PZ2Coop.Bridge"] = {Log = function(t) table.insert(log, t) end, SendCommand = function(c) sent = c end, GetRole = function() return "host" end,
    IsPeerConnected = function() return true end,
    GetSession = function() return {nPing = 42, sPeerName = "SecretName"} end},
  ["PZ2Coop.Presence"] = {GetOwnBody = function() return bodies[-1] end, GetFriendBody = function(n) return bodies[n] end},
  ["PZ2Coop.Vehicles"] = {GetState = function() return {tVehicles = cars} end, GetVehicles = function() return cars end,
    GetLocalSeat = function() return nil end},
  ["PZ2Coop.MobSync"] = {GetMissing = function() return missing end,
    GetStats = function() return {nBound = 3, nAnimals = 2, nStaff = 1} end,
    CountSpecies = function() if breakSpecies then error("boom") end return {Lion = 2}, {Lion = 2, Clownfish = 5} end},
  ["PZ2Coop.BuildSync"] = {GetTool = function() return "WalkingCamera" end},
}
require = function(n) return assert(mods[n], n) end
module = function() return {} end
SelfCheck = (function(...) """ + SOURCE + r"""
return SelfCheck end)("PZ2Coop.SelfCheck")
function body(slot, ent, state, over)
  bodies[slot] = {nAvatar = ent + 1, tParent = {nId = ent}, tAnim = {sState = state, sClip = "clip_" .. state,
    nSmoothSpeed = 1.5, sOverrideSuffix = over}}
end
function run(sec, fn)
  for i = 1, sec * 10 do
    if fn then fn(0.1) end
    SelfCheck.Update(0.1)
  end
end
function found(id)
  local n = 0
  for _, t in ipairs(log) do if string.find(t, "check: FAIL " .. id, 1, true) then n = n + 1 end end
  return n
end
function reset() SelfCheck.Reset() log, pos, spawnOf, bodies, missing = {}, {}, {}, {}, {} for k in pairs(cars) do cars[k] = nil end end
"""

CASES = {
    "a healthy zoo logs nothing": ("""
        pos[10] = {0, 0, 0} body(1, 10, "walk") pos[20] = {5, 0, 5} body(2, 20, "idle")
        pos[30], pos[31], pos[40], pos[41] = {0,0,0}, {9,0,9}, {0,0,0}, {9,0,9}
        spawnOf[30], spawnOf[31] = 40, 41
        cars.V1 = {nVehicle = 30, tRemotePose = {}, tSmoothPose = {x = 0.4, y = 0, z = 0}} cars.V2 = {nVehicle = 31}
        missing = {{sSpecies = "Lion", nSeconds = 20, nCreates = 1}}
        run(300, function(dt) pos[10][1] = pos[10][1] + 1.4 * dt end)
        return #log""", 0),
    "running on the spot is logged once, not every second": ("""
        pos[10] = {0, 0, 0} body(1, 10, "run") run(60) return found("run_in_place") * 100 + #log""", 101),
    "it is logged again after two minutes": ("""
        pos[10] = {0, 0, 0} body(1, 10, "run") run(200) return found("run_in_place")""", 2),
    "own body counts too": ("""
        pos[10] = {0, 0, 0} body(-1, 10, "jog") run(5)
        return string.find(log[1], "own state=jog", 1, true) and 1 or 0""", 1),
    "an emote or a seated body is not judged": ("""
        pos[10] = {0, 0, 0} body(1, 10, "walk", "wave") pos[20] = {0, 0, 0} body(2, 20, "walk") bodies[2].nVehicleParent = 5
        run(20) return #log""", 0),
    "gliding while idle": ("""
        pos[10] = {0, 0, 0} body(1, 10, "idle") run(10, function(dt) pos[10][1] = pos[10][1] + 3 * dt end)
        return found("glide")""", 1),
    "one teleport is no glide": ("""
        pos[10] = {0, 0, 0} body(1, 10, "idle") run(3) pos[10] = {500, 0, 0} run(5) return #log""", 0),
    "two cars at one outpost": ("""
        pos[30], pos[31], pos[40] = {0,0,0}, {9,0,9}, {0,0,0} spawnOf[30], spawnOf[31] = 40, 40
        cars.V1, cars.V2 = {nVehicle = 30}, {nVehicle = 31} run(10) local early = #log run(20)
        return early * 10 + found("two_cars")""", 1),
    "a friend's car away from its pose": ("""
        pos[30] = {0, 0, 0} cars.V1 = {nVehicle = 30, tRemotePose = {}, tSmoothPose = {x = 8, y = 0, z = 0}} run(10)
        return found("car_off")""", 1),
    "animals the host has and this zoo lacks, one line per species": ("""
        missing = {{sSpecies = "Clownfish", nSeconds = 70, nCreates = 3}, {sSpecies = "Clownfish", nSeconds = 90, nCreates = 2}}
        run(10) return (string.find(log[1], "2 x Clownfish on the host, not here for 90 s (tried to create 3 times)", 1, true)
          and 10 or 0) + #log""", 11),
    "never more than 40 lines per zoo": ("""
        for i = 1, 90 do missing[i] = {sSpecies = "S" .. i, nSeconds = 99, nCreates = 1} end run(30) return #log""", 40),
    "snapshot: complete, no names, survives a failing part": ("""
        pos[10] = {1, 2, 3} body(-1, 10, "idle") body(1, 99, "walk") breakSpecies = true
        SelfCheck.Snapshot("bug report") breakSpecies = false
        local t = table.concat(log, "\\n")
        assert(not string.find(t, "SecretName", 1, true), t)
        for _, w in ipairs({"snap: start why=bug report role=host", "ping=42", "mode=WalkingCamera", "snap: own body=11 at (1.00,2.00,3.00)",
          "snap: friend 1 body=100 at ?", "bound=3", "Rock#77"}) do assert(string.find(t, w, 1, true), w .. " missing in " .. t) end
        return sent == "trace_dump" and 1 or 0""", 1),
    "snapshot: species counts show what the sync cannot see": ("""
        SelfCheck.Snapshot("x") local t = table.concat(log, "\\n")
        return (string.find(t, "animals synced Lion=2\\n", 1, true) and string.find(t, "animals all Clownfish=5 Lion=2", 1, true)) and 1 or 0""", 1),
}


def main() -> int:
    bad = 0
    for name, (code, want) in CASES.items():
        lua = lupa.LuaRuntime(unpack_returned_tuples=True)
        try:
            lua.execute(HARNESS)
            got = lua.execute(code)
        except lupa.LuaError as e:
            got = str(e)
        if got != want:
            bad += 1
            print(f"FAIL {name}: got {got}, want {want}")
    print(f"{'FAIL' if bad else 'PASS'}: self-checks {len(CASES) - bad}/{len(CASES)}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
