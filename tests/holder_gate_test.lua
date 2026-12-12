-- Hookshot <-> other mods that hold the player: Rope Arrow
-- (I.RopeArrowPlayer_v1: holdsPlayer(), or status().mounted on older builds)
-- and FLOW's holder registry (I.Flow.getHolders, when FLOW has it). While held,
-- the hookshot neither draws nor fires; Hookshot's own name in the registry
-- does not count. A broken interface raises, and nothing is drawn or fired.
-- arg[1] = stub path, arg[2] = player.lua path
local S = assert(loadfile(arg[1]))()
local v3 = S.v3
local realPrint = print
print = function() end
local pass, fail = 0, 0
local function check(label, ok, got)
    if ok then pass = pass + 1 else fail = fail + 1 end
    realPrint(("  %s  %-64s %s"):format(ok and "PASS" or "FAIL", label, tostring(got)))
end
local I = package.loaded['openmw.interfaces']
local mod = assert(loadfile(arg[2]))()
local H = mod.engineHandlers
local function set(sec, k, v) S.section(sec):set(k, v) end
local DT = 1 / 60
local function frames(n) for _ = 1, n do S.time = S.time + DT; H.onUpdate(DT) end end
set("Settings_OpenMW_Hookshot_Basic", "MAX_HOOKSHOT_RANGE", 3000)
S.equipment = { { recordId = "dbs_hookshot_ar" } }
H.onActive()
S.rayFn = function() return { hit = false } end
local function aim() for _ = 1, 4 do S.sharedRay({ hit = true, hitPos = v3(300, 0, 800), hitObject = nil, distance = 854 }) end end
local function last() return S.messages[#S.messages] end
local function drawn() return S.pose == "hookaim" end
local function reset() S.messages, S.globalEvents = {}, {}; S.pose = nil end
local function tryDraw() S.triggers['HookshotActivate'](); frames(2) end
local function tryFire() aim(); S.actions['Use'](true); frames(20) end

-- Rope Arrow, current builds: holdsPlayer()
local holds = true
I.RopeArrowPlayer_v1 = { holdsPlayer = function() return holds end, status = function() return { mounted = false } end }
reset(); tryDraw()
check("on a rope (holdsPlayer): no draw", not drawn(), S.pose)
check("...says let go of the rope", last() == "Let go of the rope first", last())
holds = false
reset(); tryDraw()
check("off the rope: draws", drawn(), S.pose)
holds = true
S.messages, S.globalEvents = {}, {}; tryFire()
check("drawn, then on a rope: fire refused", last() == "Let go of the rope first", last())
check("...and still drawn, no teleport", drawn() and #S.globalEvents == 0, #S.globalEvents)
holds = false
S.triggers['HookshotSheath'](); frames(60)

-- Rope Arrow, older builds: status().mounted, no holdsPlayer
I.RopeArrowPlayer_v1 = { status = function() return { mounted = true } end }
reset(); tryDraw()
check("older Rope Arrow, mounted: no draw", not drawn() and last() == "Let go of the rope first", last())
I.RopeArrowPlayer_v1 = { status = function() return { mounted = false } end }
reset(); tryDraw()
check("older Rope Arrow, not mounted: draws", drawn(), S.pose)
S.triggers['HookshotSheath'](); frames(60)

-- a broken interface raises, nothing drawn
I.RopeArrowPlayer_v1 = { holdsPlayer = function() error('boom') end }
reset()
local ok = pcall(S.triggers['HookshotActivate'])
check("a Rope Arrow interface that errors raises", not ok, ok)
check("...and nothing is drawn", not drawn(), S.pose)
I.RopeArrowPlayer_v1 = nil

-- FLOW's holder registry
local holders = {}
I.Flow = { yield = function(n) holders[n] = true end, resume = function(n) holders[n] = nil end,
           getHolders = function() local c = {} for k in pairs(holders) do c[k] = true end return c end }
holders = { WhyWalk = true }
reset(); tryDraw()
check("registry: another holder (WhyWalk): no draw", not drawn() and last() == "You can't use the hookshot now", last())
holders = {}
reset(); tryDraw()
check("registry empty: draws", drawn(), S.pose)
check("Hookshot's own yield is not counted (drawn yields nothing yet)", holders.Hookshot == nil, holders.Hookshot)
holders.Hookshot = true
S.messages, S.globalEvents = {}, {}; tryFire()
check("registry holds only Hookshot: fire goes ahead", last() ~= "You can't use the hookshot now", last())
I.Flow = nil

realPrint(("%d passed, %d failed"):format(pass, fail))
