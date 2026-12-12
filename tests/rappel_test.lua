-- The rappel on the climbing core (design 6.4): the hang moves the player
-- with its own controls (native traversal), never by teleport; the camera is
-- a Static orbit while hanging and comes back to the player's mode, with the
-- actor turned to the view; a deliberate drop gives control back at once.
-- A stand-in for the engine's flight moves the player from the controls.
-- arg[1] = stub path, arg[2] = player.lua path
local S = assert(loadfile(arg[1]))()
local v3 = S.v3

local realPrint = print
print = function() end

local pass, fail = 0, 0
local function check(label, ok, got)
    if ok then pass = pass + 1 else fail = fail + 1 end
    realPrint(("  %s  %-60s %s"):format(ok and "PASS" or "FAIL", label, tostring(got)))
end

-- FLOW, as far as the hookshot can see it, plus the shared override flag:
-- one ordered log of both, so the order of a yield and a write is checkable.
local I = package.loaded['openmw.interfaces']
local log, owners = {}, {}
I.Flow = {
    yield = function(o) owners[o] = true; log[#log + 1] = "yield" end,
    resume = function(o) owners[o] = nil; log[#log + 1] = "resume" end,
}
local override = false
I.Controls.overrideMovementControls = function(b) override = b; log[#log + 1] = "override " .. tostring(b) end
local function yielded() return owners.Hookshot == true end

local mod = assert(loadfile(arg[2]))()
local H = mod.engineHandlers
local TETHER = "Settings_OpenMW_Hookshot_Tether"
local BASIC = "Settings_OpenMW_Hookshot_Basic"
local GATES = "Settings_OpenMW_Hookshot_Gates"
local function set(sec, k, v) S.section(sec):set(k, v) end
local DT = 1 / 60
local function frames(n) for _ = 1, n do S.time = S.time + DT; H.onUpdate(DT) end end

local function wallRays(from, to)
    local len = (to - from):length()
    if len > 150 and len < 260 then
        return { hit = true, hitPos = from, hitNormal = v3(-1, 0, 0) }
    end
    return { hit = false }
end

local function settle()
    for _ = 1, 6 do
        frames(40)
        if S.pose == nil then break end
        S.triggers['Jump']()
        S.triggers['HookshotSheath']()
    end
    frames(40)
end

local function fire(anchor)
    S.rayFn = wallRays
    settle()
    S.pos, S.onGround = v3(0, 0, 0), true
    S.messages, S.globalEvents, log = {}, {}, {}
    S.triggers['HookshotActivate']()
    for _ = 1, 4 do
        S.sharedRay({ hit = true, hitPos = anchor, hitObject = nil, distance = anchor:length() })
    end
    S.actions['Use'](true)
end

-- Frames until `pred`, at most n; the frame count, or nil.
local function until_(n, pred)
    for i = 1, n do frames(1); if pred() then return i end end
end

set(BASIC, "HOOK_TRAVEL_SPEED", 4000)
set(BASIC, "MAX_HOOKSHOT_RANGE", 3000)
set(BASIC, "PULL_SPD", 2000)
set(BASIC, "MIN_RAPPEL_CLEARANCE", 380)
set(BASIC, "RAPPEL_FUN_MODE", true)
set(GATES, "GATE_GRAPPLE", nil)
set(TETHER, "SWING_ENABLED", true)
S.equipment = { { recordId = "dbs_hookshot_ar" } }
H.onActive()

local self = package.loaded['openmw.self']
-- Engine flight: rotation, then movement along the pitched facing, at the
-- native flying speed (Npc::getMaxSpeed with the Levitate on the actor).
local function nativeSpeed()
    local lev = S.effects.levitate or 0
    if lev <= 0 then return 0 end
    return 5 + 0.01 * ((S.speedAttr or 50) + lev) * (275 - 5)
end
local function fly(n, floorZ)
    for _ = 1, n do
        S.time = S.time + DT; H.onUpdate(DT)
        local c = self.controls
        S.yaw = (S.yaw or 0) + (c.yawChange or 0)
        S.pitch = math.max(-math.pi / 2, math.min(math.pi / 2, (S.pitch or 0) + (c.pitchChange or 0)))
        -- Where the speed comes from (character.cpp): a pose above Movement on
        -- the legs owns the root, and the player moves at its root motion
        -- (Bip01 +202.3 per loop at speed 1 in the climb loops, none in the
        -- idle hang), whatever the controls ask; below it, the walk drives at
        -- the native flying speed.
        local v
        if (S.poseLegs or 0) > 5 then
            local rooted = (S.pose == "hookhangup" or S.pose == "hookhangdwn")
            v = rooted and 202.3 * (S.poseSpeed or 1) or 0
            local m = math.abs(c.movement or 0) + math.abs(c.sideMovement or 0)
            if m > 0 then v = v / m end      -- direction from the controls, speed from the clip
        else
            v = nativeSpeed()
        end
        local f, sd = (c.movement or 0) * v, (c.sideMovement or 0) * v
        local cp, sp = math.cos(S.pitch), math.sin(S.pitch)
        local x = S.pos.x + (math.sin(S.yaw) * cp * f + math.cos(S.yaw) * sd) * DT
        local y = S.pos.y + (math.cos(S.yaw) * cp * f - math.sin(S.yaw) * sd) * DT
        local z = S.pos.z + (-sp * f) * DT
        if floorZ and z < floorZ then z = floorZ end
        S.pos = v3(x, y, z)
    end
end
local function teleports()
    local n = 0
    for _, e in ipairs(S.globalEvents) do if e.name == 'ragdollTeleport' and e.data.object == self.object then n = n + 1 end end
    return n
end

-- ---------------------------------------------------------------------------
realPrint("A. into a hang, in the air")
set(TETHER, "DELAYED_FIRING", false)
S.cameraMode = 0     -- first person
fire(v3(600, 0, 0))
S.onGround = false
local hung = until_(240, function() return override end)
check("hanging", hung ~= nil, tostring(override))
fly(100)
check("the camera is a Static orbit while hanging", S.cameraMode == 4, S.cameraMode)
check("...placed off the player", S.cameraPos ~= nil and (S.cameraPos - S.pos):length() > 25, S.cameraPos and (S.cameraPos - S.pos):length())
local anchorZ = 0  -- the wall rays put the anchor near z 0; read the hang point instead
local z0 = S.pos.z
S.globalEvents = {}

realPrint("\nB. climb and descend by native traversal")
S.range = { MoveBackward = 1 }
fly(60)
local down = z0 - S.pos.z
check("S descends (no teleports)", down > 150 and teleports() == 0, ("%.0f down, %d teleports"):format(down, teleports()))
check("...at about the rappel speed (400/s)", down > 300 and down < 410, ("%.0f in 1 s"):format(down))
check("...pitched to travel (|pitch| > 1.3)", math.abs(S.pitch or 0) > 1.3, S.pitch)
check("...the descend loop owns the legs, played at 400/202.3", S.pose == "hookhangdwn" and S.poseLegs > 5
    and math.abs(S.poseSpeed - 400 / 202.3) < 0.01, ("%s legs %s speed %.2f"):format(S.pose, tostring(S.poseLegs), S.poseSpeed or 0))
check("...and the Levitate stays at 1 (the clip sets the speed)", S.effects.levitate == 1, S.effects.levitate)
local z1 = S.pos.z
S.range = { MoveForward = 1 }
fly(30)
check("W climbs", S.pos.z > z1 + 100 and teleports() == 0, ("%.0f up"):format(S.pos.z - z1))
S.range = {}
local z2 = S.pos.z
fly(30)
check("no key: holds still", math.abs(S.pos.z - z2) < 1, S.pos.z - z2)
check("...the hang pose stays idle", S.pose ~= "hookhangdwn" and S.pose ~= "hookhangup", S.pose)

realPrint("\nC. the ground stops the descent")
local floor = S.pos.z - 300
S.rayFn = function(from, to)
    if to.z <= floor and from.z > floor and math.abs(from.x - to.x) < 1 and math.abs(from.y - to.y) < 1 then
        return { hit = true, hitPos = v3(from.x, from.y, floor), hitNormal = v3(0, 0, 1) }
    end
    return wallRays(from, to)
end
S.range = { MoveBackward = 1 }
fly(120, floor)
check("stops about 50 above the ground", S.pos.z - floor > 40 and S.pos.z - floor < 60, ("%.0f above"):format(S.pos.z - floor))
S.range = {}

realPrint("\nD. Space drops: control back at once, the view handed back")
S.mouseX = 200; fly(1); S.mouseX = 0     -- turn the view
local viewYaw = S.cameraYaw
S.triggers['Jump']()
fly(1)
check("dropped straight to IDLE: no LANDING lock", S.pose == nil or S.pose == "idle" or S.pose:find("hook") == nil, S.pose)
check("movement controls handed back", override == false, tostring(override))
check("FLOW free at once", not yielded(), table.concat(log, ", "))
check("the actor turned to the view", math.abs(((S.yaw - viewYaw) + math.pi) % (2 * math.pi) - math.pi) < 0.01, ("%.3f vs %.3f"):format(S.yaw, viewYaw))
check("the drop frame keeps the Static view while the actor turns", S.cameraMode == 4, S.cameraMode)
fly(1)
check("next frame: the camera mode the player had (first person)", S.cameraMode == 0, S.cameraMode)
check("no Levitate, no SlowFall", (S.effects.levitate or 0) == 0 and (S.effects.slowfall or 0) == 0,
    tostring(S.effects.levitate) .. "/" .. tostring(S.effects.slowfall))

realPrint("\nE. a load mid-hang gives the camera back")
S.rayFn = wallRays
S.cameraMode = 1
fire(v3(600, 0, 0))
S.onGround = false
until_(240, function() return override end)
fly(20)
check("Static while hanging", S.cameraMode == 4, S.cameraMode)
local saved = H.onSave()
check("the save carries the mode to give back", saved.cameraMode == 1, saved.cameraMode)
H.onLoad(saved)
check("onLoad: third person again", S.cameraMode == 1, S.cameraMode)
S.onGround = true
frames(30)

realPrint("\nF. a beast race: the same root-motion rappel")
S.race = 'argonian'
fire(v3(600, 0, 0))
S.onGround = false
until_(240, function() return override end)
fly(60)
S.range = { MoveBackward = 1 }
local zb = S.pos.z
fly(30)
check("Argonian: the descend loop owns the legs too", S.pose == "hookhangdwn" and S.poseLegs > 5, tostring(S.pose) .. " " .. tostring(S.poseLegs))
check("...Levitate 1", S.effects.levitate == 1, S.effects.levitate)
check("...and descends", S.pos.z < zb - 100, ("%.0f down"):format(zb - S.pos.z))
S.range = {}
S.race = nil
S.onGround = true; S.triggers['Jump'](); fly(30)

realPrint(("\n%d passed, %d failed"):format(pass, fail))
