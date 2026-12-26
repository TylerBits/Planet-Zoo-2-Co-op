#!/usr/bin/env python3
"""Living-park cases of tools/pair_test.py: staff and the outpost's car. Importing this adds them to pair_cases.CASES."""
from __future__ import annotations

from pair_cases import CASES, PLACE, PRELUDE, SPOT, UNDO

# Staff at work (dismissed ones that still walk out do not count), and the keeper uniform's colours.
GET_STAFF = PRELUDE + """
local staff = W.staff
local n, t = 0, {}
for _, e in ipairs(staff:GetAllStaffEntities() or {}) do
  local bOk, bFired = pcall(staff.WasStaffMemberFired, staff, e)
  if not (bOk and bFired == true) then
    n = n + 1
  end
end
for sTag, c in pairs(staff:GetFlexiColourForStaffType(staff.FlexiColourStaffType_Keeper) or {}) do
  local v = c[1] and c[1].vColour
  if v ~= nil then
    t[sTag] = string.format("%%.2f,%%.2f,%%.2f", v:GetX(), v:GetY(), v:GetZ())
  end
end
return {n = n, colours = t}
""".replace("%%", "%")

# The player's own hire, as StaffPlacementMode does it (at_animal_staff.lua, StepStaff), on a path by the entrance.
HIRE = PRELUDE + """
local Vector3, TransformQ = require("Vector3"), require("TransformQ")
local H = require("PZ2Coop.AT_Helpers")
local vF = W.park:GetParkEntranceFocus()
local vSpot
for r = 0, 60, 2 do
  for a = 0, 15 do
    local x, z = vF:GetX() + r * math.cos(a * math.pi / 8), vF:GetZ() + r * math.sin(a * math.pi / 8)
    for _, y in ipairs({vF:GetY(), H.RaycastGroundY(x, z, vF:GetY())}) do
      local v = Vector3:new(x, y, z)
      if vSpot == nil and api.crowdsimulation.IsPointOnPath(v) then
        vSpot = v
      end
    end
  end
end
if vSpot == nil then
  global.error("no path by the entrance")
end
local token = api.entity.CreateRequestCompletionToken()
local nEnt = api.entity.InstantiatePrefab("Keeper", nil, token, TransformQ.Identity:WithPos(vSpot), nil, nil,
  {CompletionToken = token, IsPreview = true, Suspended = true})
return function(nT)
  if api.entity.HaveRequestsCompleted(token) then
    W.transform:SetPosition(nEnt, vSpot)
    W.staff:SetStaffMemberSuspended(nEnt, false)
    global.rawset(global, "__pair_keeper", nEnt)
    return true
  elseif nT > 20 then
    global.error("the keeper never loaded")
  end
end
"""
FIRE = PRELUDE + 'W.staff:FireStaffMember(global.rawget(global, "__pair_keeper"))\nreturn true\n'
REHIRE = PRELUDE + 'W.staff:RehireStaffMember(global.rawget(global, "__pair_keeper"))\nreturn true\n'
SET_UNIFORM = PRELUDE + """
local Vector3 = require("Vector3")
W.staff:SetFlexiColourForStaffType(W.staff.FlexiColourStaffType_Keeper, "%(tag)s", Vector3:new(%(rgb)s))
return true
"""


def staff(t) -> None:
    """Hire, dismiss and rehire a keeper, and a job's uniform colour, by either player (NPC-04, NPC-05)."""
    def both(n: int, colours: dict):
        def look():
            h, g = t.host.step("staff", GET_STAFF), t.guest.step("staff", GET_STAFF)
            return h["n"] == g["n"] == n and h["colours"] == g["colours"] == colours, f"host={h} guest={g} wanted={n} {colours}"
        return look

    start = t.host.step("staff", GET_STAFF)
    n, colours = start["n"], dict(start["colours"])
    t.check("staff_same_before", *t.wait(both(n, colours), 20))
    for who, pc in (("host", t.host), ("guest", t.guest)):
        for what, code, plus in (("hire", HIRE, 1), ("fire", FIRE, 0), ("rehire", REHIRE, 1), ("fire_again", FIRE, 0)):
            pc.step(what, code)
            t.check(f"staff_{who}_{what}", *t.wait(both(n + plus, colours), 30))
            t.settle(2)
    tag = sorted(colours)[0]
    for who, pc, rgb in (("host", t.host, "0.25, 0.50, 0.75"), ("guest", t.guest, "0.75, 0.25, 0.50")):
        pc.step("uniform", SET_UNIFORM % {"tag": tag, "rgb": rgb})
        want = {**colours, tag: rgb.replace(" ", "")}
        t.check(f"staff_uniform_{who}", *t.wait(both(n, want), 20))
    t.host.step("uniform", SET_UNIFORM % {"tag": tag, "rgb": colours[tag].replace(",", ", ")})
    t.check("staff_uniform_restored", *t.wait(both(n, colours), 20))


# The cars by the key both PCs share, where they stand (dm), and who sits where.
GET_CARS = PRELUDE + """
local V = require("PZ2Coop.Vehicles")
local tCars, tTaken, n = {}, List({}), 0
for _, t in pairs(V.GetVehicles()) do
  if t.nVehicle ~= nil and W.transform:HasTransform(t.nVehicle) == true then
    local v = W.transform:CalculateWorldTransform(t.nVehicle):GetPos()
    n = n + 1
    tCars[tostring(V.GetVehicleKey(t.nVehicle))] = List({math.floor(v:GetX() * 10 + 0.5), math.floor(v:GetY() * 10 + 0.5),
      math.floor(v:GetZ() * 10 + 0.5)})
  end
end
for i = 1, 4 do
  if V.GetState().tSeats[i] ~= nil then
    tTaken[#tTaken + 1] = i
  end
end
return {n = n, cars = tCars, seat = V.GetLocalSeat() or 0, taken = tTaken}
"""
SIT = PRELUDE + """
local _, tCar = global.next(require("PZ2Coop.Vehicles").GetVehicles())
require("Editors.Shared.BaseUIMode").SetNewMode("DriveVehicle", {nVehicle = tCar.nVehicle, nSeat = %(seat)d,
  bThirdPersonCamera = true})
return true
"""
GET_OUT = PRELUDE + 'require("Editors.Shared.BaseUIMode").SetNewMode("Select")\nreturn true\n'


def car(t) -> None:
    """A research outpost brings one car, in the same place on both PCs; both players see who sits in it (VEH-10)."""
    def look():
        return t.host.step("cars", GET_CARS), t.guest.step("cars", GET_CARS)

    def cars(n: int):
        def same():
            h, g = look()
            near = h["cars"].keys() == g["cars"].keys() and all(
                abs(a - b) <= 5 for k in h["cars"] for a, b in zip(h["cars"][k], g["cars"][k]))
            return h["n"] == g["n"] == n and near, f"host={h} guest={g} wanted={n}"
        return same

    def seats(host: int, guest: int):
        want = sorted(s for s in (host, guest) if s)

        def same():
            h, g = look()
            ok = (h["seat"], g["seat"]) == (host, guest) and all(set(s["taken"]) | ({s["seat"]} - {0}) == set(want) for s in (h, g))
            return ok, f"host={h} guest={g} wanted host in {host}, guest in {guest}"
        return same

    t.check("car_none_before", *t.wait(cars(0), 5))
    spot = t.host.step("spot", SPOT % {"dx": 40, "dz": 40})
    t.host.step("place", PLACE % {**spot, "part": "FAC_Wild_ResearchOutpost"})
    t.check("car_outpost", *t.wait(cars(1), 40))
    t.settle(3)
    for name, me, seat, host, guest in (("host_drives", t.host, 1, 1, 0), ("guest_rides", t.guest, 2, 1, 2)):
        me.step("sit", SIT % {"seat": seat})
        t.check(f"car_{name}", *t.wait(seats(host, guest), 20))
    t.settle(5)
    t.check("car_stays", *cars(1)())
    for name, me, host, guest in (("host_out", t.host, 0, 2), ("guest_out", t.guest, 0, 0)):
        me.step("get_out", GET_OUT)
        t.check(f"car_{name}", *t.wait(seats(host, guest), 20))
    t.check("car_stays_empty", *t.wait(cars(1), 10))
    t.host.step("undo", UNDO % {"undo": "true"})
    t.check("car_gone_with_outpost", *t.wait(cars(0), 30))


CASES.update({"staff": staff, "car": car})
