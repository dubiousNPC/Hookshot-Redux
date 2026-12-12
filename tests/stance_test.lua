-- Stance restore (Rope Arrow's, design 6.6): drawing the hookshot puts a
-- readied weapon or spell away, a quick key cannot ready one while the
-- hookshot is out, and putting it away readies the stance again one settled
-- frame later (after a hang, once the camera has handed back). Off by setting.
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

local W, SP, N = 1, 2, 0
local function sheathe() S.triggers['HookshotSheath'](); frames(60) end

realPrint("A. weapon readied, hookshot drawn and put away")
S.rayFn = wallRays
frames(5)
S.stance = W
S.triggers['HookshotActivate'](); frames(1)
check("drawing puts the weapon away", S.stance == N, S.stance)
S.stance = W                       -- a quick key, past the control switches
frames(1)
check("a quick key while drawn: put away again", S.stance == N, S.stance)
S.triggers['HookshotSheath']()
local readied
for i = 1, 90 do frames(1); if S.stance == W then readied = i; break end end
check("put away: the weapon is readied again", readied ~= nil, readied)
check("...after a settled frame, not at once", readied ~= nil and readied >= 2, readied)

realPrint("\nB. nothing readied: nothing readied after")
S.stance = N
S.triggers['HookshotActivate'](); frames(2)
sheathe()
check("no stance before, none after", S.stance == N, S.stance)

realPrint("\nC. a spell, through a hang and its camera handback")
S.stance = SP
S.cameraMode = 1
set(TETHER, "DELAYED_FIRING", false)
fire(v3(600, 0, 0))
check("drawing put the spell away", S.stance == N, S.stance)
S.onGround = false
until_(240, function() return override end)
frames(10)
check("hanging, camera Static, still no stance", S.cameraMode == 4 and S.stance == N, S.cameraMode .. "/" .. S.stance)
S.triggers['Jump']()
frames(1)
check("the drop frame: not readied yet, camera still Static", S.stance == N and S.cameraMode == 4, S.stance .. " cam " .. S.cameraMode)
local at
for i = 1, 10 do frames(1); if S.stance == SP then at = i; break end end
check("readied once the camera is back and a frame has passed", at ~= nil and at >= 2 and S.cameraMode == 1, tostring(at) .. " cam " .. S.cameraMode)
S.onGround = true
frames(30)

realPrint("\nD. setting off")
set(BASIC, "RESTORE_STANCE", false)
S.stance = W
S.triggers['HookshotActivate'](); frames(2)
sheathe()
check("Ready Weapon After off: stays put away", S.stance == N, S.stance)
set(BASIC, "RESTORE_STANCE", true)

realPrint("\nE. a save with the hookshot out")
S.stance = W
S.triggers['HookshotActivate'](); frames(2)
local saved = H.onSave()
check("the save names the stance", saved.stance == "Weapon", saved.stance)
H.onLoad(saved)
frames(3)
check("after the load: readied again", S.stance == W, S.stance)

realPrint(("\n%d passed, %d failed"):format(pass, fail))
