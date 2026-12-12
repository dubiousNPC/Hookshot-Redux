-- The held pose across a model rebuild (view switch, rest, travel...).
-- A small model of the engine: a rebuild clears every state, then replays the
-- engine's own groups through the playBlended handlers, as
-- NpcAnimation::rebuild -> refreshCurrentAnims does.
-- arg[1] = playerAnim.lua path
local realPrint = print
local printed = {}
print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end

local pass, fail = 0, 0
local function check(label, ok, got)
    if ok then pass = pass + 1 else fail = fail + 1 end
    realPrint(("  %s  %-62s %s"):format(ok and "PASS" or "FAIL", label, tostring(got)))
end

local function load(withHandlerApi, missingGroups)
    local E = { playing = {}, handlers = {}, plays = {}, missing = missingGroups or {} }
    local anim = {
        BONE_GROUP = { LowerBody = 1, Torso = 2, LeftArm = 3, RightArm = 4 },
        BLEND_MASK = { LowerBody = 1, Torso = 2, LeftArm = 4, RightArm = 8, All = 15 },
        PRIORITY = { Default = 0, WeaponLowerBody = 1, SneakIdleLowerBody = 2, SwimIdle = 3,
            Jump = 4, Movement = 5, Hit = 6, Weapon = 7, Block = 8, Knockdown = 9, Torch = 10, Death = 11, Scripted = 12 },
        isPlaying = function(_, g) return E.playing[g] == true end,
        -- E.playing[g]: true playing, false held at its last frame, nil no state
        cancel = function(_, g) E.playing[g] = nil end,
        playBlended = function(_, g) if not E.missing[g] then E.playing[g] = true end end,
        hasGroup = function(_, g) return not E.missing[g] end,
        getCurrentTime = function(_, g) if E.playing[g] ~= nil then return 0.5 end end,
    }
    local AC = {
        playBlendedAnimation = function(g, o)
            E.plays[#E.plays + 1] = g
            for i = #E.handlers, 1, -1 do if E.handlers[i](g, o) == false then break end end
            anim.playBlended(nil, g, o)
        end,
    }
    if withHandlerApi then
        AC.addPlayBlendedAnimationHandler = function(h) E.handlers[#E.handlers + 1] = h end
    end
    package.loaded['openmw.animation'] = anim
    package.loaded['openmw.self'] = {}
    package.loaded['openmw.interfaces'] = { AnimationController = AC }
    local Anim = assert(loadfile(arg[1]))()
    -- the engine: an ordinary play (walk, idle) and a rebuild
    function E.enginePlay(g) AC.playBlendedAnimation(g, {}) end
    function E.rebuild()
        E.playing = {}
        E.enginePlay('idle')
        E.enginePlay('idle1h')
    end
    function E.count(g) local n = 0 for _, p in ipairs(E.plays) do if p == g then n = n + 1 end end return n end
    return Anim, E
end

-- 1. a held pose survives a rebuild, restored inside it
local Anim, E = load(true)
Anim.onStateChange("DRAWN", "IDLE", {})
Anim.tick()
E.rebuild()
check("DRAWN: hookaim back after a rebuild", E.playing.hookaim == true, E.playing.hookaim)
check("restored inside the rebuild (before the next tick)", Anim.getRebuildRestores() == 1, Anim.getRebuildRestores())
Anim.tick()

-- 2. ordinary engine plays leave it alone
local before = #E.plays
for _ = 1, 20 do E.enginePlay('walkforward'); Anim.tick() end
check("engine plays with the pose still on: no replay", E.count('hookaim') == 2 and Anim.getRebuildRestores() == 1, E.count('hookaim'))

-- 3. the race: an engine play between the camera switch and the rebuild
E.enginePlay('runforward')
E.rebuild()
check("race: engine play then rebuild in one frame: kept", E.playing.hookaim == true, Anim.getRebuildRestores())

-- 4. two rebuilds in a row, no tick between
E.rebuild(); E.rebuild()
check("two rebuilds in a row: kept", E.playing.hookaim == true, Anim.getRebuildRestores())
Anim.tick()

-- 5. our own pose change is not answered by the handler
local n0 = #E.plays
Anim.onStateChange("FIRING", "DRAWN", { targeting = { lastTargetType = "wall" }, rope = { phase = "OUTBOUND" } })
local plays = {}
for i = n0 + 1, #E.plays do plays[#plays + 1] = E.plays[i] end
check("state change plays the new pose once, nothing else", #plays == 1 and plays[1] == 'hookgo', table.concat(plays, ","))
check("...and releases the old one", E.playing.hookaim == nil and E.playing.hookgo == true, tostring(E.playing.hookaim))
Anim.tick()

-- 6. a state change and a rebuild in the same frame (no tick between)
Anim.onStateChange("HANDOFF", "FIRING", {})
E.rebuild()
check("pose set this frame, rebuild this frame: kept", E.playing.hookoff == true, Anim.getRebuildRestores())
Anim.tick()

-- 7. back to IDLE: a rebuild plays nothing of ours
Anim.onStateChange("IDLE", "HANDOFF", {})
Anim.tick()
local r0 = Anim.getRebuildRestores()
E.rebuild()
check("IDLE: rebuild restores nothing", Anim.getRebuildRestores() == r0 and not E.playing.hookoff, Anim.getRebuildRestores())

-- 8. the per-frame hang pose does not double-play after a restore
Anim.onStateChange("HANGING", "FIRING", { hanging = { isMoving = false } })
Anim.tick()
E.rebuild()
local h0 = E.count('hookhang')
for _ = 1, 10 do Anim.updateHanging({ isMoving = false }); Anim.tick() end
check("HANGING: restored once, the per-frame call adds no plays", E.count('hookhang') == h0 and E.playing.hookhang == true, E.count('hookhang'))
Anim.onStateChange("IDLE", "HANGING", {})
Anim.tick()

-- 9. a group the skeleton lacks: one attempt per tick, no recursion
Anim, E = load(true, { hookaim = true })
Anim.onStateChange("DRAWN", "IDLE", {})
Anim.tick()
for _ = 1, 5 do E.rebuild(); Anim.tick() end
check("missing group: no replay storm", E.count('hookaim') <= 2, E.count('hookaim'))

-- 9b. a held pose (finished, still a state) is restored too
Anim, E = load(true)
Anim.onStateChange("DRAWN", "IDLE", {})
Anim.tick()
E.playing.hookaim = false     -- the clip ran to its end and holds
Anim.tick()
E.enginePlay('walkforward')
check("held (finished) pose: an engine play does not replay it", E.count('hookaim') == 1, E.count('hookaim'))
E.rebuild()
check("held (finished) pose: restored after a rebuild", E.playing.hookaim == true and Anim.getRebuildRestores() == 1, Anim.getRebuildRestores())

-- 10. no handler API: loads, warns once
printed = {}
Anim, E = load(false)
Anim.onStateChange("DRAWN", "IDLE", {})
check("no handler API: loads and plays", E.playing.hookaim == true, "")
check("no handler API: one warning", #printed == 1 and printed[1]:find("0.50") ~= nil, printed[1])

realPrint(("%d passed, %d failed"):format(pass, fail))
