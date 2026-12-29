---@omw-context player
-- Full-body animation controller. The only file that names animation groups.
-- player.lua calls Anim.onStateChange on every mode change and
-- Anim.updateHanging once per frame while hanging, and Anim.tick at the end of
-- every update.

local I = require('openmw.interfaces')
local anim = require('openmw.animation')
local self = require('openmw.self')

local Anim = {}

local GROUPS = {
    DRAWN     = "hookaim",
    HANDOFF   = "hookoff",
    HANG_IDLE = "hookhang",
    HANG_UP   = "hookhangup",
    HANG_DOWN = "hookhangdwn",
}

local FIRING_GROUPS = {
    enemy   = "hookshoot",
    item    = "hookitem",
    default = "hookgo", -- wall, floor, ceiling, rappel, none
}

-- The hang loops repeat for as long as the state lasts. Everything else plays
-- once and holds its last frame (loops = 0).
-- hookgo loops too (2026-12-28): the pull plays it full body for as long as
-- the pull lasts, and a long pull outlasts one 0.666 s loop.
local LOOPING = { hookhang = true, hookhangup = true, hookhangdwn = true, hookgo = true }

local SPEED = {
    hookaim     = 0.8,  -- 0.833s held aim loop
    hookshoot   = 1.0,  -- 0.500s
    hookitem    = 1.0,  -- 0.667s
    hookgo      = 1.0,  -- 0.667s
    hookoff     = 1.5,  -- 1.000s clip over the <=0.8s handoff window
    hookhang    = 0.4,  -- 0.167s loop, 6Hz at speed 1
    -- 1.0s loops (2026-12-12). With root motion they play at rappel speed /
    -- Anim.HANG_LOOP_ROOT_SPEED instead (updateHanging); this is the beast set's.
    hookhangup  = 0.5,
    hookhangdwn = 0.5,
}

-- PRIORITIES. The right arm is the firing arm, so it takes the highest value in
-- both tuples and wins its bone group outright.
--
-- Never a uniform tuple: Animation::play erases every other state whose
-- AnimPriority compares equal on all four bone groups (mwrender/animation.cpp
-- :905-911, operator== in animationpriority.hpp:19-25), so a uniform tuple is
-- DELETED by any animation sharing it, not merely outranked -- another mod's
-- uniform Weapon pose and ours would delete each other.
--
-- Values are chosen from the per-group gaps the engine leaves. Only states whose
-- blend mask CONTAINS a group compete for it (animation.cpp:1138), and "shield"
-- and "torch" are LeftArm-masked, so the uncontested values are LowerBody 7/8/10,
-- Torso 8/10, RightArm 8/10 -- and nothing on LeftArm above Hit.
local FULLBODY_PRIORITY = {
    -- Torch(10): the only free value above Knockdown(9), so the firing arm reads
    -- through anything. Nothing competes here -- torch itself is LeftArm-masked.
    [anim.BONE_GROUP.RightArm] = anim.PRIORITY.Torch,
    -- Left stays at Weapon, below shield(8) and torch(10), so a torch or shield
    -- still wins the off hand.
    [anim.BONE_GROUP.LeftArm] = anim.PRIORITY.Weapon,
    -- Block(8), not Weapon(7): Weapon ties the drawn-weapon animation, and
    -- resetActiveGroups breaks a tie with a strict <, i.e. by map order. Free.
    [anim.BONE_GROUP.Torso] = anim.PRIORITY.Block,
    -- Free, above Movement(5) and Hit(6), below Knockdown(9).
    [anim.BONE_GROUP.LowerBody] = anim.PRIORITY.Weapon,
}
local FULLBODY_BLEND_MASK = anim.BLEND_MASK.LeftArm + anim.BLEND_MASK.Torso
                           + anim.BLEND_MASK.RightArm + anim.BLEND_MASK.LowerBody

-- The hang: full body while still, but the legs below Movement(5), at
-- Jump(4), as Rope Arrow's "hybrid" climb profile has them. The rappel moves
-- the player by native traversal, and the engine takes that speed from the
-- movement animation's root (character.cpp: movement from animation, 0 when
-- the root does not move): a pose above Movement on LowerBody pins the player
-- in place (measured: 0 units with the hang pose at Weapon, 370 down and 230
-- up without it). While the rappel moves, the engine's movement animation
-- takes the legs and the root; still, the hang pose has them.
local HANG_PRIORITY = {
    [anim.BONE_GROUP.RightArm] = anim.PRIORITY.Torch,
    [anim.BONE_GROUP.LeftArm] = anim.PRIORITY.Weapon,
    [anim.BONE_GROUP.Torso] = anim.PRIORITY.Block,
    [anim.BONE_GROUP.LowerBody] = anim.PRIORITY.Jump,
}

-- The climb and descend loops carry root motion on Bip01 (+202.3 forward per
-- 1.0 s loop at speed 1, the 2026-12-12 export, base and female sets; the
-- beast set +203.6 up and +201.4 down, moved onto Bip01 from the Pelvis). The
-- engine takes movement only from Bip01's X/Y (setAccumulation(1,1,0)), and
-- the rappel pitches the actor about 90 degrees, so that forward root motion
-- becomes the climb (descending, the engine turns it backward). While such a
-- loop plays the hang pose owns the legs and the root, so it replaces the
-- walk: full body, the legs above Movement, at the FULLBODY values.
-- HANG_PRIORITY (legs below Movement) is the walk-driven rappel's.
-- A scripted clip is not speed-matched (adjustSpeedMult is the engine's
-- movement group only), so its playback speed is the rappel speed over this.
Anim.HANG_LOOP_ROOT_SPEED = 202.3

-- Upper body only: legs stay under locomotion.
local UPPERBODY_PRIORITY = {
    [anim.BONE_GROUP.RightArm] = anim.PRIORITY.Torch,
    [anim.BONE_GROUP.LeftArm] = anim.PRIORITY.Weapon,
    [anim.BONE_GROUP.Torso] = anim.PRIORITY.Block,
    -- Named rather than left out. getPriorityArgument fills unnamed groups with
    -- Priority_Default (mwlua/animationbindings.cpp:60-71), so the tuple was
    -- already {Default, Weapon, Weapon, Weapon} -- one step from the engine's own
    -- drawn-weapon {WeaponLowerBody, Weapon, Weapon, Weapon}. The mask excludes
    -- LowerBody so this value is never read for arbitration, only for the
    -- equality test above; stating it keeps that visible.
    [anim.BONE_GROUP.LowerBody] = anim.PRIORITY.Default,
}
local UPPERBODY_BLEND_MASK = anim.BLEND_MASK.LeftArm + anim.BLEND_MASK.Torso
                           + anim.BLEND_MASK.RightArm

local currentGroup = nil
-- issuing: our own play is under way, so the handler below must not answer it.
-- wasPlaying: the pose had a state at the last Anim.tick.
local issuing = false
local wasPlaying = false
-- Recorded alongside the name so the live pose can be replayed exactly as it was
-- issued, without this file needing to know which hookshot state produced it.
local currentPriority = nil
local currentBlendMask = nil
local currentSpeed = nil

-- A held pose stays as a state after its last frame, so "has a state" is the
-- test, not isPlaying. getCurrentTime is nil once a rebuild has cleared it.
local function hasState(group)
    local t = anim.getCurrentTime(self, group)
    return t ~= nil and t >= 0
end

local function releaseGroup(group)
    if group then anim.cancel(self, group) end
end

-- Order: bookkeeping, play, then release the outgoing pose.
local function playPose(group, priority, blendMask, speed)
    if not group then return end
    -- The cached name is not enough on its own: a model rebuild clears every
    -- animation state (Animation::clearAnimSources -> mStates.clear()), so
    -- currentGroup can name a pose that is no longer playing.
    --
    -- The mask is part of the identity: the same clip moves from upper body to
    -- full body when a shot turns into a pull, and that has to replay it.
    speed = speed or SPEED[group] or 1
    if currentGroup == group and currentBlendMask == blendMask and currentPriority == priority
        and currentSpeed == speed and anim.isPlaying(self, group) then return end

    local outgoing = currentGroup
    -- The same group again with another mask, priority or speed (the shot's
    -- upper-body hookgo becoming the pull's full body; the pull's rate once
    -- pullLatch has seen root motion move the player): replayed over itself,
    -- the engine keeps the old state (the legs stayed on the walk, found
    -- 2026-12-27; the rate stayed 1, 2026-12-28). Cancel it first.
    if outgoing == group and (currentBlendMask ~= blendMask or currentPriority ~= priority
        or currentSpeed ~= speed) then
        releaseGroup(group)
        outgoing = nil
    end
    currentGroup = group
    currentPriority = priority
    currentBlendMask = blendMask
    currentSpeed = speed

    issuing = true
    I.AnimationController.playBlendedAnimation(group, {
        startKey = "start",
        stopKey = "stop",
        priority = priority,
        blendMask = blendMask,
        speed = speed,
        loops = LOOPING[group] and 1000000 or 0,
        forceLoop = true,
        autoDisable = false,
    })
    issuing = false
    wasPlaying = hasState(group)

    -- Only when it is a DIFFERENT pose. Re-asserting the same group after a
    -- rebuild makes outgoing == group, and releasing it here would cancel the
    -- state that was just played.
    if outgoing ~= group then releaseGroup(outgoing) end
end

-- ---------------------------------------------------------------------------
-- MODEL REBUILDS
-- ---------------------------------------------------------------------------
-- A rebuild (view switch, rest, travel, jail, race change) clears every
-- animation state and replays the engine's own groups through the
-- playBlended handlers. The handler puts the pose back inside that rebuild, so
-- the first frame drawn on the new model already has it. It acts only when the
-- pose was there at the last tick and is gone now.
local rebuildRestores = 0

local function onEnginePlay()
    if issuing or not wasPlaying or not currentGroup then return end
    if hasState(currentGroup) then return end
    playPose(currentGroup, currentPriority, currentBlendMask, currentSpeed)
    rebuildRestores = rebuildRestores + 1
end

-- player.lua calls this at the end of every onUpdate.
function Anim.tick()
    wasPlaying = currentGroup ~= nil and hasState(currentGroup)
end

function Anim.getRebuildRestores()
    return rebuildRestores
end

local AC = I.AnimationController
if AC and AC.addPlayBlendedAnimationHandler then
    AC.addPlayBlendedAnimationHandler(onEnginePlay)
else
    print("[HOOKSHOT][anim] no playBlended handler API (OpenMW 0.50+): a view switch drops the held pose until the next state change")
end

-- ---------------------------------------------------------------------------

local function playLoop(group)
    playPose(group, FULLBODY_PRIORITY, FULLBODY_BLEND_MASK)
end

local function playHang(group, drives, speed)
    playPose(group, drives and FULLBODY_PRIORITY or HANG_PRIORITY, FULLBODY_BLEND_MASK, speed)
end

local function playLoopAlt(group)
    playPose(group, UPPERBODY_PRIORITY, UPPERBODY_BLEND_MASK)
end

-- Cleared before the release so a stale name can never block later poses.
local function stopAnim()
    wasPlaying = false
    if not currentGroup then return end
    local group = currentGroup
    currentGroup = nil
    currentPriority = nil
    currentBlendMask = nil
    currentSpeed = nil
    releaseGroup(group)
end

-- hangingData: player.lua's state.hanging. pitchOverride < 0 ascending, > 0
-- descending; isMoving: the rappel is moving the player this frame;
-- rootMotion: the loops carry root motion, so they drive (full body, at
-- loopSpeed); else the walk drives and the legs stay below Movement.
function Anim.updateHanging(hangingData)
    if not hangingData or not hangingData.isMoving then
        -- Still: the idle loop has no root motion, so it may own the legs
        -- either way -- except while settling, when the walk moves the player.
        playHang(GROUPS.HANG_IDLE, hangingData ~= nil and hangingData.rootMotion and not hangingData.settling)
        return
    end
    local drives = hangingData.rootMotion == true
    local speed = drives and hangingData.loopSpeed or nil
    if (hangingData.pitchOverride or 0) < 0 then
        playHang(GROUPS.HANG_UP, drives, speed)
    else
        playHang(GROUPS.HANG_DOWN, drives, speed)
    end
end

-- FULL BODY ONLY WHILE THE HOOKSHOT MOVES THE PLAYER.
--
-- The engine takes walking speed from the leg animation: with a full-body pose
-- on LowerBody the player walks at 0 (measured in OpenMW 0.52: 0 units in
-- 1.5 s against 189 for a plain walk). So a full-body pose is only for states
-- where the hookshot, not the legs, moves the player -- the self-pull, the
-- hand-off, the swing and the hang. Anywhere the player still walks -- aiming,
-- the shot on its way out, pulling an item or an actor in, the planted dart --
-- the pose is upper body and the legs stay under locomotion.

-- The firing pose: full body only once the rope is pulling the player in.
local function playFiring(hookshotState)
    local targeting = hookshotState and hookshotState.targeting
    local targetType = targeting and targeting.lastTargetType
    local group = FIRING_GROUPS[targetType] or FIRING_GROUPS.default
    local rope = hookshotState and hookshotState.rope
    if rope and rope.phase == "SELF_PULL" then
        playLoop(group)
    else
        playLoopAlt(group)
    end
end

-- Native self-pull (prototype): hookgo on the upper body (the walk drives
-- the legs and the root), or full body looping at a speed (its root motion
-- drives).
function Anim.playPullUpper()
    playPose(FIRING_GROUPS.default, UPPERBODY_PRIORITY, UPPERBODY_BLEND_MASK)
end
function Anim.playPullRoot(speed)
    LOOPING.hookgo = true
    playPose(FIRING_GROUPS.default, FULLBODY_PRIORITY, FULLBODY_BLEND_MASK, speed)
end

-- player.lua calls this when an outbound shot lands and starts a self-pull.
function Anim.onPullStarted(hookshotState)
    playFiring(hookshotState)
end

function Anim.onStateChange(newState, oldState, hookshotState)
    if newState == "DRAWN" then
        playLoopAlt(GROUPS.DRAWN)

    elseif newState == "FIRING" then
        playFiring(hookshotState)

    elseif newState == "HANDOFF" then
        -- Full body: hookoff is authored for the whole body (pelvis 43 deg,
        -- thighs 34 deg). Played upper body only, the legs showed the jump
        -- pose and the hand-off read as no animation at all.
        playLoop(GROUPS.HANDOFF)

    elseif newState == "LAUNCH" then
        -- Upper body: thrown clear of the rope, the player is no longer pulled.
        playLoopAlt(GROUPS.HANDOFF)

    elseif newState == "TETHERED" then
        -- Upper body: the dart is planted and the player walks freely.
        playLoopAlt(GROUPS.DRAWN)

    elseif newState == "SWINGING" then
        playLoop(GROUPS.HANG_DOWN)

    elseif newState == "HANGING" then
        local hangingData = hookshotState and hookshotState.hanging
        Anim.updateHanging(hangingData)

    else
        stopAnim()
    end
end

function Anim.isActive()
    return currentGroup ~= nil
end

-- Releases every group this file can play; currentGroup does not survive reloadlua.
function Anim.forceReset()
    wasPlaying = false
    currentGroup = nil
    currentPriority = nil
    currentBlendMask = nil
    for _, group in pairs(GROUPS) do
        releaseGroup(group)
    end
    for _, group in pairs(FIRING_GROUPS) do
        releaseGroup(group)
    end
end

-- Startup probe: a missing group or key is silent in the engine.
local verified = false

function Anim.verifyGroups()
    if verified then return end
    verified = true

    if not anim.hasGroup then
        print("[HOOKSHOT][anim] animation.hasGroup unavailable - skipping probe")
        return
    end

    local names = {}
    for _, group in pairs(GROUPS) do names[#names + 1] = group end
    for _, group in pairs(FIRING_GROUPS) do names[#names + 1] = group end
    table.sort(names)

    for i = 1, #names do
        local group = names[i]
        if not anim.hasGroup(self, group) then
            print(string.format("[HOOKSHOT][anim] %-12s MISSING GROUP (no pose)", group))
        elseif not anim.getTextKeyTime then
            print(string.format("[HOOKSHOT][anim] %-12s group OK (keys unchecked)", group))
        else
            local bad = {}
            for _, key in ipairs({ "start", "stop" }) do
                if not anim.getTextKeyTime(self, group .. ": " .. key) then
                    bad[#bad + 1] = key
                end
            end
            if #bad == 0 then
                print(string.format("[HOOKSHOT][anim] %-12s OK  speed=%.2f",
                    group, SPEED[group] or 1))
            else
                print(string.format("[HOOKSHOT][anim] %-12s MISSING KEY(S): %s",
                    group, table.concat(bad, ", ")))
            end
        end
    end
end

return Anim
