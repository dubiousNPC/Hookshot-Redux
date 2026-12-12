-- climb_core.lua's Climb on a simulated levitating actor: OpenMW moves a
-- flying actor along its pitched facing (movementsolver.cpp), so a climb up a
-- vertical path pitches up and moves forward. Checks speed, ends, the path
-- line, blocking and holding still.
-- arg[1] = climb_core.lua path
local Core = dofile(arg[1])
local pass, fail = 0, 0
local function check(l, ok, g)
    if ok then pass = pass + 1 else fail = fail + 1 end
    print(("  %s  %-62s %s"):format(ok and "PASS" or "FAIL", l, tostring(g)))
end
local TOP, BOTTOM = 500, -500
local function path(s) return { x = 0, y = 0, z = TOP - s }, { x = 0, y = 0, z = -1 } end
local function actor() return { position = { x = 5, y = -30, z = 0 }, yaw = 0, pitch = 0, nativeSpeed = 120, facing = { x = 0, y = 1, z = 0 } } end
-- One engine frame: rotation applied, then movement along the pitched facing.
local function apply(a, c, dt)
    a.yaw = a.yaw + c.yawChange
    a.pitch = math.max(-math.pi / 2, math.min(math.pi / 2, a.pitch + c.pitchChange))
    local f, sd = c.movement * a.nativeSpeed, c.sideMovement * a.nativeSpeed
    local cp, sp = math.cos(a.pitch), math.sin(a.pitch)
    local p = a.position
    p.x = p.x + (math.sin(a.yaw) * cp * f + math.cos(a.yaw) * sd) * dt
    p.y = p.y + (math.cos(a.yaw) * cp * f - math.sin(a.yaw) * sd) * dt
    p.z = p.z + (-sp * f) * dt
end
local DT = 1 / 60
local climb = Core.Climb.new{ path = path, length = TOP - BOTTOM, speeds = { up = 100, down = 150 } }
local a = actor()
local r
for _ = 1, 10 do r = climb:step(DT, { vertical = 1 }, a); apply(a, r.controls, DT) end
local z0 = a.position.z
for _ = 1, 60 do r = climb:step(DT, { vertical = 1 }, a); apply(a, r.controls, DT) end
check("climbs at the up speed (100/s)", math.abs((a.position.z - z0) - 100) < 5, ("%.1f in 1 s"):format(a.position.z - z0))
check("pitched up (negative pitch; leaning while it steers onto the line)", a.pitch < -1.2, a.pitch)
check("stays near the path line", math.abs(a.position.x) < 6, ("x %.1f"):format(a.position.x))
check("arclength tracks the height (located before this frame's move)", math.abs(r.arclength - (TOP - a.position.z)) < 2, r.arclength)
check("steers onto the path line from 30 units off", math.abs(a.position.y) < 10, ("y %.1f"):format(a.position.y))
z0 = a.position.z
for _ = 1, 60 do r = climb:step(DT, { vertical = -1 }, a); apply(a, r.controls, DT) end
check("descends, at most the down speed (150/s)", (z0 - a.position.z) > 100 and (z0 - a.position.z) <= 151, ("%.1f in 1 s"):format(z0 - a.position.z))
z0 = a.position.z
for _ = 1, 30 do r = climb:step(DT, { vertical = 0 }, a); apply(a, r.controls, DT) end
check("no input: holds still", math.abs(a.position.z - z0) < 0.01 and r.controls.movement == 0, a.position.z - z0)
for _ = 1, 60 * 12 do r = climb:step(DT, { vertical = 1 }, a); apply(a, r.controls, DT) end
check("stops at the top (s = 0)", a.position.z <= TOP + 2 and r.blocked == "top", ("z %.1f, %s"):format(a.position.z, tostring(r.blocked)))
-- blocked callback
local blockAt = 300
local climb2 = Core.Climb.new{ path = path, length = TOP - BOTTOM, speeds = { up = 100 },
    blocked = function(p, dir, s) if dir.z > 0 and p.z >= blockAt then return "headroom" end end }
a = actor()
for _ = 1, 60 * 6 do r = climb2:step(DT, { vertical = 1 }, a); apply(a, r.controls, DT) end
check("a blocked stretch stops the climb", a.position.z < blockAt + 3 and r.blocked == "headroom", ("z %.1f %s"):format(a.position.z, tostring(r.blocked)))
for _ = 1, 30 do r = climb2:step(DT, { vertical = -1 }, a); apply(a, r.controls, DT) end
check("...and the other way is free", r.blocked == nil and a.position.z < blockAt - 20, a.position.z)
-- the bottom
local climb3 = Core.Climb.new{ path = path, length = 520, speeds = { down = 200 } }
a = actor()
for _ = 1, 60 * 5 do r = climb3:step(DT, { vertical = -1 }, a); apply(a, r.controls, DT) end
check("stops at the bottom (s = length)", a.position.z >= TOP - 522 and r.blocked == "bottom", ("z %.1f %s"):format(a.position.z, tostring(r.blocked)))
-- speed from the actor: a slow actor climbs slower than the limit
a = actor(); a.nativeSpeed = 50
local climb4 = Core.Climb.new{ path = path, length = 1000, speeds = { up = 100 } }
for _ = 1, 10 do r = climb4:step(DT, { vertical = 1 }, a); apply(a, r.controls, DT) end
z0 = a.position.z
for _ = 1, 60 do r = climb4:step(DT, { vertical = 1 }, a); apply(a, r.controls, DT) end
check("speed capped by the actor's native speed (50/s, some spent steering)", (a.position.z - z0) > 40 and (a.position.z - z0) <= 50.5, a.position.z - z0)
-- a facing behind: turns in place first
a = actor(); a.yaw = math.pi
r = climb:step(DT, { vertical = 1 }, a)
check("facing behind: turns, no movement this frame", r.controls.movement == 0 and math.abs(r.controls.yawChange) > 3, r.controls.yawChange)
-- forwardOnly: forward both ways, facing up to climb and down to descend
local climb5 = Core.Climb.new{ path = path, length = 1000, speeds = { up = 100, down = 100 }, forwardOnly = true }
a = actor(); a.position = { x = 0, y = 0, z = 0 }
for _ = 1, 20 do r = climb5:step(DT, { vertical = -1 }, a); apply(a, r.controls, DT) end
z0 = a.position.z
local fwd = true
for _ = 1, 60 do r = climb5:step(DT, { vertical = -1 }, a); if r.controls.movement < 0 then fwd = false end; apply(a, r.controls, DT) end
check("forwardOnly descends facing down, moving forward", a.position.z < z0 - 80 and fwd and a.pitch > 1.2, ("%.0f, pitch %.2f"):format(a.position.z - z0, a.pitch))
for _ = 1, 20 do r = climb5:step(DT, { vertical = 1 }, a); apply(a, r.controls, DT) end
z0 = a.position.z; fwd = true
for _ = 1, 60 do r = climb5:step(DT, { vertical = 1 }, a); if r.controls.movement < 0 then fwd = false end; apply(a, r.controls, DT) end
check("...and climbs facing up, moving forward", a.position.z > z0 + 80 and fwd and a.pitch < -1.2, ("%.0f, pitch %.2f"):format(a.position.z - z0, a.pitch))
print(("%d passed, %d failed"):format(pass, fail))
