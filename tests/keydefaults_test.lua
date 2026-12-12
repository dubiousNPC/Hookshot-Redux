-- Default keys: the draw and sheathe triggers get Z and X on a first run,
-- under namespaced binding ids; a key recorded under the old ids ('z', 'x',
-- 'j', 'k', 'l') moves over; a binding the player cleared is not put back.
-- arg[1] = stub path, arg[2] = hookshot_settings.lua path
local realPrint = print
local pass, fail = 0, 0
local function check(label, ok, got)
    if ok then pass = pass + 1 else fail = fail + 1 end
    realPrint(("  %s  %-60s %s"):format(ok and "PASS" or "FAIL", label, tostring(got)))
end
local function fresh(pre)
    local S = assert(loadfile(arg[1]))()
    print = function() end
    if pre then pre(S) end
    assert(loadfile(arg[2]))()
    print = realPrint
    return S, S.section('OMWInputBindings')
end
local function desc(b) return b and (b.device .. ':' .. tostring(b.button) .. '->' .. b.key) or 'nil' end

local S, B = fresh()
check("first run: draw bound to Z", desc(B:get('Hookshot_Draw')) == 'keyboard:29->HookshotActivate', desc(B:get('Hookshot_Draw')))
check("first run: sheathe bound to X", desc(B:get('Hookshot_Sheath')) == 'keyboard:27->HookshotSheath', desc(B:get('Hookshot_Sheath')))
check("first run: the optional rappel keys stay unbound", B:get('Hookshot_RappelUp') == nil, desc(B:get('Hookshot_RappelUp')))
check("nothing written under the shared ids", B:get('z') == nil and B:get('x') == nil, desc(B:get('z')))

-- the player cleared the draw key: a reload leaves it cleared
B:set('Hookshot_Draw', nil)
print = function() end
assert(loadfile(arg[2]))()
print = realPrint
check("cleared by the player: not re-bound on the next load", B:get('Hookshot_Draw') == nil, desc(B:get('Hookshot_Draw')))

-- an existing player with keys recorded under the old ids
S, B = fresh(function(S0)
    local b = S0.section('OMWInputBindings')
    b:set('z', { device = 'keyboard', button = 44, type = 'trigger', key = 'HookshotActivate' })
    b:set('j', { device = 'keyboard', button = 13, type = 'action', key = 'HookshotRappelUp' })
    b:set('x', { device = 'keyboard', button = 7, type = 'trigger', key = 'SomeOtherModAction' })
end)
check("old 'z' binding carried over to the new id", desc(B:get('Hookshot_Draw')) == 'keyboard:44->HookshotActivate', desc(B:get('Hookshot_Draw')))
check("...and removed from the shared id", B:get('z') == nil, desc(B:get('z')))
check("old 'j' rappel binding carried over", desc(B:get('Hookshot_RappelUp')) == 'keyboard:13->HookshotRappelUp', desc(B:get('Hookshot_RappelUp')))
check("another mod's binding under 'x' is left alone", desc(B:get('x')) == 'keyboard:7->SomeOtherModAction', desc(B:get('x')))
check("...and Hookshot's sheathe gets its own X", desc(B:get('Hookshot_Sheath')) == 'keyboard:27->HookshotSheath', desc(B:get('Hookshot_Sheath')))

realPrint(("%d passed, %d failed"):format(pass, fail))
