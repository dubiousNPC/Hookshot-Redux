-- Effect ownership (design 6.2) and safe descent (6.3): every Levitate and
-- SlowFall the hookshot adds is booked by owner, comes off exactly once, and
-- rides a save; a release the player did not choose (here: a load mid-hold;
-- the blocked hang and the short pull share armDescent) arms SlowFall until a
-- settled landing, and FLOW stays yielded for that fall. Letting go of a hang
-- on purpose is an ordinary fall, as in Rope Arrow (D5).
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

local function lev() return S.effects.levitate or 0 end
local function sf() return S.effects.slowfall or 0 end

-- Into a hang, in the air (the stub's player never reaches the ground on its own).
local function hangInAir()
    set(TETHER, "DELAYED_FIRING", false)
    fire(v3(600, 0, 0))
    S.onGround = false
    return until_(240, function() return override end)
end

-- A save made hanging, loaded: the actor carries the save's hang Levitate.
local HANG
local function armByLoad()
    hangInAir()
    local saved = H.onSave()
    S.effects = { levitate = saved.effects.hang.levitate }
    H.onLoad(saved)
    frames(1)
end

-- ---------------------------------------------------------------------------
realPrint("A. let go of a hang on purpose: an ordinary fall")
check("hanging", hangInAir() ~= nil, tostring(override))
HANG = lev()
check("hang Levitate on, once, at the rappel speed's magnitude (97 for 400/s at Speed 50)", lev() == 97, lev())
check("no SlowFall while hanging", sf() == 0, sf())
S.triggers['Jump']()
frames(2)
check("dropped: hang Levitate off", lev() == 0, lev())
check("no SlowFall: the player chose to drop", sf() == 0, sf())
S.onGround = true
frames(60)
check("landed: FLOW resumed", not yielded(), table.concat(log, ", "))

realPrint("\nB. save while hanging, load: drifts down")
hangInAir()
local saved = H.onSave()
check("save books the hang Levitate by owner",
      saved.effects and saved.effects.hang and saved.effects.hang.levitate == HANG, saved.effects and saved.effects.hang)
S.effects = { levitate = HANG }
H.onLoad(saved)
check("load: the hang Levitate comes off", lev() == 0, lev())
check("load: SlowFall 10 armed (the player loads in the air)", sf() == 10, sf())
frames(60)
check("still falling after 1 s: FLOW stays yielded", yielded(), table.concat(log, ", "))
check("...SlowFall still on", sf() == 10, sf())
S.onGround = true
local landed = until_(30, function() return sf() == 0 end)
check("settled landing: SlowFall off", landed ~= nil and landed >= 14, landed)
frames(2)
check("...and FLOW resumed", not yielded(), table.concat(log, ", "))

realPrint("\nC. into water: SlowFall ends")
S.onGround = false
armByLoad()
check("armed", sf() == 10, sf())
S.swimming = true
frames(20)
check("swimming 0.33 s: SlowFall off", sf() == 0, sf())
S.swimming = false

realPrint("\nC2. one grounded frame does not end it")
armByLoad()
S.onGround = true; frames(1); S.onGround = false; frames(30)
check("a grounded blip: still armed", sf() == 10, sf())
S.onGround = true; frames(10)
check("0.17 s on the ground: still armed", sf() == 10, sf())
frames(10)
check("0.33 s on the ground: off", sf() == 0, sf())
S.onGround = false

realPrint("\nD. timeout")
armByLoad()
frames(60 * 59)
check("still armed at 59 s", sf() == 10, sf())
frames(70)
check("off by 60 s", sf() == 0, sf())

realPrint("\nE. loaded on the ground: ends after the settle time")
S.onGround = false
hangInAir()
saved = H.onSave()
S.effects = { levitate = HANG }
S.onGround = true
H.onLoad(saved)
frames(20)
check("loaded standing: SlowFall gone within 0.33 s", sf() == 0 and lev() == 0, sf() .. "/" .. lev())

realPrint("\nF. save while drifting, load")
S.onGround = false
armByLoad()
saved = H.onSave()
check("save books the descent", saved.effects.descent and saved.effects.descent.slowfall == 10, saved.effects.descent)
S.effects = { slowfall = 10 }
H.onLoad(saved)
check("load: one SlowFall, not two", sf() == 10, sf())
S.onGround = true
frames(20)
check("then lands: nothing left", sf() == 0 and lev() == 0, sf() .. "/" .. lev())

realPrint("\nG. version-1 save (Levitate by flag)")
S.effects = { levitate = 1 }
S.onGround = false
H.onLoad({ version = 1, levitationApplied = true, movementControlsOverridden = true })
check("v1: Levitate removed", lev() == 0, lev())
check("v1: SlowFall armed", sf() == 10, sf())
S.onGround = true
frames(20)
check("v1: grounded, SlowFall off", sf() == 0, sf())
S.effects = {}
H.onLoad({ version = 1 })
check("v1 without a hold: nothing touched", next(S.effects) == nil, next(S.effects))

realPrint("\nH. a new hang ends a descent")
S.onGround = false
armByLoad()
check("armed", sf() == 10, sf())
fire(v3(600, 0, 0))
S.onGround = false
until_(240, function() return override end)
check("hanging again: SlowFall off, hang Levitate", sf() == 0 and lev() == HANG, sf() .. "/" .. lev())
S.onGround = true
S.triggers['Jump']()
frames(60)
realPrint("\nI. swing release: no SlowFall (it would brake the launch)")
set(TETHER, "DELAYED_FIRING", true)
fire(v3(300, 0, 800))
frames(60)
S.pos = v3(0, 0, 0)
S.onGround = false
local G = 9.80665 * 400
local vz = 0
local swung = until_(60, function()
    vz = vz - G * DT
    S.pos = S.pos + v3(-300 * DT, 0, vz * DT)
    return S.pose == "hookhangdwn"
end)
check("swinging", swung ~= nil, S.pose)
check("swing Levitate on", lev() == 1, lev())
S.actions['Use'](true)
local maxSf = 0
until_(120, function() maxSf = math.max(maxSf, sf()); return false end)
check("released: swing Levitate off", lev() == 0, lev())
check("no SlowFall through launch and landing", maxSf == 0, maxSf)
S.onGround = true
frames(60)

realPrint(("\n%d passed, %d failed"):format(pass, fail))
