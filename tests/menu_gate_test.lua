-- No hookshot input while a game menu is open (Esc menu, inventory, journal,
-- dialogue): draw, sheathe, fire, reel-in, swing release and the rappel keys
-- are all ignored, and the reticle is hidden. Hookshot's own item menu
-- (Interface mode while ITEM_MENU) is not a game menu.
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
local mod = assert(loadfile(arg[2]))()
local H = mod.engineHandlers
local function set(sec, k, v) S.section(sec):set(k, v) end
local DT = 1 / 60
local function frames(n) for _ = 1, n do S.time = S.time + DT; H.onUpdate(DT) end end
set("Settings_OpenMW_Hookshot_Basic", "MAX_HOOKSHOT_RANGE", 3000)
set("Settings_OpenMW_Hookshot_Tether", "DELAYED_FIRING", true)
S.equipment = { { recordId = "dbs_hookshot_ar" } }
H.onActive()
S.rayFn = function() return { hit = false } end
local function aim() for _ = 1, 4 do S.sharedRay({ hit = true, hitPos = v3(300, 0, 800), hitObject = nil, distance = 854 }) end end
local function last() return S.messages[#S.messages] end
local function drawnPose() return S.pose == "hookaim" end

for _, mode in ipairs({ "MainMenu", "Interface", "Journal", "Dialogue" }) do
    S.uiMode = mode
    S.messages, S.globalEvents = {}, {}
    S.pose = nil
    S.triggers['HookshotActivate'](); frames(2)
    check(mode .. ": the draw key does nothing", not drawnPose() and #S.messages == 0, S.pose)
    S.uiMode = nil
end

-- drawn, then a menu opens: fire and sheathe are ignored until it closes
S.messages = {}
S.triggers['HookshotActivate'](); aim(); frames(2)
check("no menu: drawn", drawnPose(), S.pose)
S.uiMode = "MainMenu"
S.actions['Use'](true); frames(30)
check("Esc menu: Use does not fire", drawnPose() and last() ~= "Rope attached - fire again to reel in", last())
S.triggers['HookshotSheath'](); frames(10)
check("Esc menu: sheathe key does nothing", drawnPose(), S.pose)
S.uiMode = nil
aim(); frames(2)
S.actions['Use'](true); frames(30)
check("menu closed: Use fires again", last() == "Rope attached - fire again to reel in", last())

-- tethered: reel-in ignored in a menu
S.uiMode = "Interface"
local n0 = #S.messages
S.actions['Use'](true); frames(30)
check("inventory open while tethered: no reel-in", #S.messages == n0, last())
S.uiMode = nil
S.triggers['HookshotSheath'](); frames(60)
check("menu closed: sheathe works", not drawnPose(), S.pose)

realPrint(("%d passed, %d failed"):format(pass, fail))
