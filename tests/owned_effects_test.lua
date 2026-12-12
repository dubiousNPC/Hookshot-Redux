-- owned_effects.lua: acquire/release/owned by owner and effect, the actor sees
-- only differences, save/load books without touching the actor.
-- arg[1] = stub path, arg[2] = owned_effects.lua path
local S = assert(loadfile(arg[1]))()
local pass, fail = 0, 0
local function check(label, ok, got)
    if ok then pass = pass + 1 else fail = fail + 1 end
    print(("  %s  %-56s %s"):format(ok and "PASS" or "FAIL", label, tostring(got)))
end
local O = assert(loadfile(arg[2]))()
local calls = 0
local T = package.loaded['openmw.types']
local orig = T.Actor.activeEffects
T.Actor.activeEffects = function(a) calls = calls + 1; return orig(a) end
S.effects = {}
O.acquire('hang', 'levitate', 1)
O.acquire('swing', 'levitate', 1)
check("two owners stack", S.effects.levitate == 2, S.effects.levitate)
O.acquire('hang', 'levitate', 1)
check("re-acquiring the same amount does nothing", S.effects.levitate == 2 and calls == 2, calls)
O.acquire('descent', 'slowfall', 5); O.acquire('descent', 'slowfall', 3)
check("a new amount changes by the difference", S.effects.slowfall == 3, S.effects.slowfall)
O.release('hang', 'levitate')
check("release gives back only that owner's", S.effects.levitate == 1 and O.owned('hang', 'levitate') == 0, S.effects.levitate)
O.release('hang', 'levitate')
check("a second release is a no-op", S.effects.levitate == 1, S.effects.levitate)
local saved = O.onSave()
check("save is a copy", saved.swing.levitate == 1 and saved.descent.slowfall == 3, saved.swing.levitate)
saved.swing.levitate = 99
check("...not a reference", O.owned('swing', 'levitate') == 1, O.owned('swing', 'levitate'))
saved.swing.levitate = 1
local before = S.effects.levitate
O.onLoad(saved)
check("load books without modifying the actor", S.effects.levitate == before, S.effects.levitate)
check("...and owns what was saved", O.owned('descent', 'slowfall') == 3, O.owned('descent', 'slowfall'))
O.release('descent')
check("release(owner) gives back every effect", S.effects.slowfall == 0 and O.owned('descent', 'slowfall') == 0, S.effects.slowfall)
O.onLoad({ bad = 'x', ok = { levitate = 'y', slowfall = 0 } })
check("bad save data is ignored", O.owned('ok', 'levitate') == 0 and O.onSave().ok == nil, O.onSave().ok)
O.onLoad(nil)
check("nil save: nothing owned", next(O.onSave()) == nil, next(O.onSave()))
print(("%d passed, %d failed"):format(pass, fail))
