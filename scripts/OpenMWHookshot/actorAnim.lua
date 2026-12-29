---@omw-context local
-- Plays the dragged-in pose on an actor the player has hooked.
--
-- CUSTOM: global.lua attaches this to the hooked actor only (addScript, with
-- the hook's payload as init data) and removes it once the pose is off, so no
-- other actor carries it. Event handlers only; no per-frame work.

local anim = require('openmw.animation')
local async = require('openmw.async')
local core = require('openmw.core')
local self = require('openmw.self')

local GROUP = "hsfalling"
local MAX_DURATION = 3.0

-- Non-uniform: a tuple equal on all four bone groups is deleted by any
-- animation sharing it rather than outranked.
local PRIORITY = {
    [anim.BONE_GROUP.LowerBody] = anim.PRIORITY.Weapon,
    [anim.BONE_GROUP.Torso] = anim.PRIORITY.Block,
    [anim.BONE_GROUP.LeftArm] = anim.PRIORITY.Weapon,
    [anim.BONE_GROUP.RightArm] = anim.PRIORITY.Torch,
}
local BLEND_MASK = anim.BLEND_MASK.LowerBody + anim.BLEND_MASK.Torso
                 + anim.BLEND_MASK.LeftArm + anim.BLEND_MASK.RightArm

local playing = false
local generation = 0
local doneSent = false

-- Ask the global script to detach this script. Once per attachment.
local function detach()
    if doneSent then return end
    doneSent = true
    core.sendGlobalEvent('HookshotActorAnimDone', { actor = self.object })
end

local function stop()
    if playing then
        playing = false
        anim.cancel(self, GROUP)
    end
    detach()
end

local function onActorHooked(data)
    -- Missing group is a silent no-pose, so skip rather than suppress the
    -- actor's own animation. Creatures and any skeleton without the .kf land here.
    if not anim.hasGroup or not anim.hasGroup(self, GROUP) then return stop() end

    local duration = tonumber(data and data.duration) or MAX_DURATION
    if duration ~= duration or duration <= 0 then return stop() end
    if duration > MAX_DURATION then duration = MAX_DURATION end

    doneSent = false
    generation = generation + 1
    local mine = generation

    if not playing then
        playing = true
        anim.playBlended(self, GROUP, {
            startKey = "start",
            stopKey = "stop",
            priority = PRIORITY,
            blendMask = BLEND_MASK,
            loops = 0,
            forceLoop = true,
            autoDisable = false,
        })
    end

    async:newUnsavableSimulationTimer(duration, function()
        if generation == mine then stop() end
    end)
end

return {
    eventHandlers = {
        Dubious_HookShot_ActorHooked = onActorHooked,
        Dubious_HookShot_ActorReleased = stop,
    },
    engineHandlers = {
        onInit = onActorHooked,
        -- Left behind by a cell change or a save: the timer survives neither,
        -- so end the pose and detach. A save made mid-pose keeps the pose in
        -- the running game; the loaded copy cleans itself up.
        onInactive = stop,
        onLoad = function() playing = true; stop() end,
    },
}
