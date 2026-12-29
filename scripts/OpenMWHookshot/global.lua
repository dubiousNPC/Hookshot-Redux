---@omw-context global

local types = require('openmw.types')
local world = require('openmw.world')
local I = require('openmw.interfaces')

-- ==============================================
-- HOOK DART
-- ==============================================
-- There is no Lua call to launch a projectile, so the dart is an ordinary
-- object this script moves. One per player, created on the first update and
-- removed on the last.
--
-- KEPT OUT OF SAVES BY HAND. Nothing in the Lua API stops an object being
-- saved (0.52 has no `saveState` property; writing one raises every update),
-- so the live darts go into this script's own save data and are removed on
-- load. Otherwise a save taken while tethered leaves the dart in the world.
--
-- KEYED BY THE OWNER'S id, NOT THE OBJECT. Each event hands this script its
-- own userdata for the player, so an object key misses on the end event and
-- the dart is never removed: it stays as a pickup that the aim cone then
-- prefers over the surface being aimed at.
local DART_RECORD = "dbs_hookshot_dart"
local darts = {}   -- owner.id -> dart

local function dartFor(owner, cell, pos, rotation)
    local key = owner.id
    local dart = darts[key]
    if dart and not dart:isValid() then
        darts[key] = nil
        dart = nil
    end

    if not dart then
        dart = world.createObject(DART_RECORD)
        if not dart then return nil end
        darts[key] = dart
    end

    if rotation then
        dart:teleport(cell, pos, rotation)
    else
        dart:teleport(cell, pos)
    end
    return dart
end

local function dartUpdateHandler(data)
    if not data or not data.owner or not data.pos then return end
    if not data.owner:isValid() then return end

    local cell = data.owner.cell
    if not cell then return end

    dartFor(data.owner, cell.name, data.pos, data.rotation)
end

local function dartEndHandler(data)
    if not data or not data.owner then return end
    local dart = darts[data.owner.id]
    darts[data.owner.id] = nil
    if dart and dart:isValid() then
        dart:remove()
    end
end

local function teleportHandler(data)
    if not data.object or not data.newPos then
        print("[HOOKSHOT GLOBAL] ERROR: Missing object or newPos")
        return
    end

    if not data.object:isValid() then
        print("[HOOKSHOT GLOBAL] ERROR: Object is not valid")
        return
    end

    if not data.object.cell then
        print("[HOOKSHOT GLOBAL] ERROR: Object has no cell")
        return
    end

    data.object:teleport(data.object.cell, data.newPos,
        data.rotation and { rotation = data.rotation } or nil)
end

local function inventoryActionHandler(data)
    local item = data.object
    local actor = data.actor
    local action = data.action

    if not item or not item:isValid() then
        print("[HOOKSHOT GLOBAL] ERROR: Invalid item in inventoryActionHandler")
        return
    end

    if not actor or not actor:isValid() then
        print("[HOOKSHOT GLOBAL] ERROR: Invalid actor in inventoryActionHandler")
        return
    end

    if action == 'take' then
        local isStolen = false
        local factionId = nil

        if item.owner then
            if item.owner.recordId then
                isStolen = true
            end
            if item.owner.factionId then
                factionId = item.owner.factionId
                isStolen = true
            end
        end

        local itemValue = 0
        if item.type and item.type.record then
            local record = item.type.record(item)
            if record then
                itemValue = record.value or 0
            end
        end

        item:moveInto(types.Actor.inventory(actor))

        -- Owned items: report theft; I.Crimes checks witnesses.
        if isStolen and I.Crimes then
            -- No victim: world items have no NPC to pass.
            I.Crimes.commitCrime(actor, {
                type = types.Player.OFFENSE_TYPE.Theft,
                arg = itemValue,
                faction = factionId,
            })
        end
    end
end

-- The dragged-in pose runs in a local script on the hooked actor, since only a
-- local script can animate its actor. It is CUSTOM, attached here to the one
-- actor being pulled and removed when the pose ends, rather than registered on
-- every NPC and creature in the game.
local ACTOR_ANIM_SCRIPT = 'scripts/OpenMWHookshot/actorAnim.lua'

local function isActor(o)
    return o and o:isValid() and (types.NPC.objectIsInstance(o) or types.Creature.objectIsInstance(o))
end

local function actorHookedHandler(data)
    local actor = data and data.actor
    if not isActor(actor) then return end
    local payload = { duration = data.duration }
    if actor:hasScript(ACTOR_ANIM_SCRIPT) then
        actor:sendEvent('Dubious_HookShot_ActorHooked', payload)
    else
        -- First use is answered by the script's onInit, which gets the payload.
        actor:addScript(ACTOR_ANIM_SCRIPT, payload)
    end
end

local function actorReleasedHandler(data)
    local actor = data and data.actor
    if isActor(actor) and actor:hasScript(ACTOR_ANIM_SCRIPT) then
        actor:sendEvent('Dubious_HookShot_ActorReleased')
    end
end

-- Sent by actorAnim.lua once its pose is off (released, timed out, unloaded,
-- or loaded from a save).
local function actorAnimDoneHandler(data)
    local actor = data and data.actor
    if actor and actor:isValid() and actor:hasScript(ACTOR_ANIM_SCRIPT) then
        actor:removeScript(ACTOR_ANIM_SCRIPT)
    end
end

-- A dart in flight or planted at save time is stored with the save like any
-- object; remove it on load, since the tether that owned it is not restored.
local function onSave()
    local live = {}
    for _, dart in pairs(darts) do
        if dart:isValid() then live[#live + 1] = dart end
    end
    return { darts = live }
end

local function onLoad(data)
    for _, dart in ipairs(data and data.darts or {}) do
        if dart:isValid() then dart:remove() end
    end
end

return {
    engineHandlers = {
        onSave = onSave,
        onLoad = onLoad,
    },
    eventHandlers = {
        ragdollTeleport = teleportHandler,
        HookshotInventoryAction = inventoryActionHandler,
        HookshotDartUpdate = dartUpdateHandler,
        HookshotDartEnd = dartEndHandler,
        Dubious_HookShot_ActorHooked = actorHookedHandler,
        Dubious_HookShot_ActorReleased = actorReleasedHandler,
        HookshotActorAnimDone = actorAnimDoneHandler,
    }
}
