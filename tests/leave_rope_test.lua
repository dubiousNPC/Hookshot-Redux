-- Leave a rope (Rope Arrow's anchor contract, design 6.6): Activate while
-- hanging asks Rope Arrow (RopeArrow_LeaveRope_v1) for a rope at the dart,
-- with the anchor's shape; once per hang; the answer is shown.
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

local function asks()
    local n, last = 0, nil
    for _, e in ipairs(S.globalEvents) do if e.name == 'RopeArrow_LeaveRope_v1' then n = n + 1; last = e.data end end
    return n, last
end
local function hangInAir()
    set(TETHER, "DELAYED_FIRING", false)
    fire(v3(600, 0, 0))
    S.onGround = false
    return until_(240, function() return override end)
end

realPrint("A. without Rope Arrow")
hangInAir()
S.globalEvents, S.messages = {}, {}
S.triggers['Activate'](); frames(1)
check("no request, says it needs Rope Arrow", asks() == 0 and S.messages[#S.messages] == "Leaving a rope needs Rope Arrow", S.messages[#S.messages])
S.onGround = true; S.triggers['Jump'](); frames(30)

realPrint("\nB. with Rope Arrow")
I.RopeArrowPlayer_v1 = { holdsPlayer = function() return false end }
hangInAir()
check("the hang names the key", S.messages[#S.messages]:find("Activate to leave a rope") ~= nil, S.messages[#S.messages])
S.globalEvents = {}
S.triggers['Activate'](); frames(1)
local n, d = asks()
check("Activate asks once", n == 1, n)
check("...from the player", d and d.source == package.loaded['openmw.self'].object, d and d.source)
check("...at the anchor, with the dart's direction and the surface", d and d.position and d.direction and d.normal
    and d.hitCategory == "terrain" and d.firingPosition ~= nil, d and d.hitCategory)
S.triggers['Activate'](); frames(1)
check("one rope per hang", asks() == 1, asks())
mod.eventHandlers.RopeArrow_LeaveRopeResult_v1({ ok = true, ropeId = 'left.1.1' })
check("the answer is shown", S.messages[#S.messages] == "Rope left on the anchor", S.messages[#S.messages])
check("still hanging", override == true, tostring(override))
S.onGround = true; S.triggers['Jump'](); frames(30)

realPrint("\nC. no rope arrows: may ask again")
hangInAir()
S.globalEvents = {}
S.triggers['Activate'](); frames(1)
mod.eventHandlers.RopeArrow_LeaveRopeResult_v1({ ok = false, reason = 'no_rope_arrow' })
check("says so", S.messages[#S.messages] == "You have no rope arrows", S.messages[#S.messages])
S.triggers['Activate'](); frames(1)
check("and may ask again", asks() == 2, asks() .. " " .. tostring(S.messages[#S.messages]) .. " " .. tostring(override))
S.onGround = true; S.triggers['Jump'](); frames(30)

I.RopeArrowPlayer_v1 = nil

realPrint(("\n%d passed, %d failed"):format(pass, fail))
