#!/usr/bin/env python3
"""Living-park cases of tools/pair_test.py: staff. Importing this adds them to pair_cases.CASES."""
from __future__ import annotations

from pair_cases import CASES, PRELUDE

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


CASES["staff"] = staff
