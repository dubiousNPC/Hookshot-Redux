---@omw-context player

-- Settings registration, live accessors, equipment gates, debugPrint.

local async = require('openmw.async')
local interfaces = require('openmw.interfaces')
local storage = require('openmw.storage')
local input = require('openmw.input')
local util = require('openmw.util')
local vfs = require('openmw.vfs')
local types = require('openmw.types')
local self = require('openmw.self')

local settings = {}

-- ==============================================
-- MOD METADATA
-- ==============================================
settings.MOD_VERSION = "0.4.3-beta"

-- ==============================================
-- EQUIPMENT GATES (GLOVE + PER-FEATURE UNLOCKS)
-- ==============================================
-- Each gate is a list of recordIds; any one equipped satisfies it. Case-insensitive.
-- GLOVE_RECORD_IDS: the four ARMO hookshots in Hookshot.omwaddon.
settings.GLOVE_RECORD_IDS = {
    "dbs_hookshot_adv",
    "dbs_hookshot_item",
    "dbs_hs_mandalore",
    "dbs_hookshot_ar",
}

-- Per-function whitelists live in the Equipment Gates settings group as
-- textSet values: { ["id"] = true }. Empty set = inherit the glove gate.
-- An id in the Special set grants every function.

-- One pass over the equipment table into a lowercase id set.
local function equippedRecordIdSet(actor)
    local equipped = {}
    local equipment = types.Actor.getEquipment(actor or self)
    for _, item in pairs(equipment) do
        if item and item.recordId then
            equipped[item.recordId:lower()] = true
        end
    end
    return equipped
end

local function anyEquipped(equipped, recordIds)
    for _, id in ipairs(recordIds) do
        if equipped[id:lower()] then
            return true
        end
    end
    return false
end

local function anyEquippedInSet(equipped, idSet)
    if type(idSet) ~= "table" then return false, false end
    local populated = false
    for id, enabled in pairs(idSet) do
        if enabled then
            populated = true
            if equipped[tostring(id):lower()] then
                return true, true
            end
        end
    end
    return false, populated
end

-- Every gate from one equipment scan. Call on input, not per frame.
function settings.capabilities(actor)
    local equipped = equippedRecordIdSet(actor)
    local hasGlove = anyEquipped(equipped, settings.GLOVE_RECORD_IDS)
    local special = anyEquippedInSet(equipped, settings.gateSpecial())

    -- A populated whitelist is the gate on its own, so a custom id works
    -- without being listed in GLOVE_RECORD_IDS. Empty falls back to the glove.
    local function gate(idSet)
        if special then return true end
        local matched, populated = anyEquippedInSet(equipped, idSet)
        if populated then return matched end
        return hasGlove
    end

    local grapple = gate(settings.gateGrapple())
    local item = gate(settings.gateItem())
    local npc = gate(settings.gateNpc())

    return {
        -- Drawing is allowed if any function is, so a whitelist-only id is usable.
        glove = hasGlove or special or grapple or item or npc,
        grapple = grapple,
        item = item,
        npc = npc,
        special = special,
    }
end

-- ==============================================
-- SOUND PATHS
-- ==============================================
settings.sounds = {
    toggle = "Sound/Hookshot_Toggle.mp3",
    set    = "Sound/Hookshot_Set.mp3",
    fire   = "Sound/Hookshot_Fire.mp3",
    target = "Sound/Hookshot_Target.mp3",
}

-- ==============================================
-- DYNAMIC ICON LOADING (like T4rg3t5)
-- ==============================================
settings.iconNames = {}
settings.RETICLE_TEXTURE_PATH = 'textures/s3/crosshair/'
settings.FALLBACK_TEXTURE_PATH = 'Textures/'
settings.useFallbackTextures = false

-- T4rg3t5 icons first, then this mod's own, then a hardcoded default.
for icon in vfs.pathsWithPrefix(settings.RETICLE_TEXTURE_PATH) do
    if icon:find('.dds') then
        settings.iconNames[#settings.iconNames + 1] = icon:match('.*/(.-)%.')
    end
end

if #settings.iconNames == 0 then
    settings.useFallbackTextures = true
    for icon in vfs.pathsWithPrefix(settings.FALLBACK_TEXTURE_PATH) do
        if icon:lower():find('hookshot') and icon:find('.dds') then
            settings.iconNames[#settings.iconNames + 1] = icon:match('.*/(.-)%.')
        end
    end
end

if #settings.iconNames == 0 then
    settings.iconNames = { 'hookshot_circle' }
end

-- ==============================================
-- SETTINGS PAGE REGISTRATION
-- ==============================================
interfaces.Settings.registerPage {
    key = "OpenMWHookshotPg",
    l10n = "OpenMWHookshot",
    name = "OpenMW Hookshot",
    description = "OpenMW Hookshot Lua Mod v" .. settings.MOD_VERSION .. ". Settings changes apply immediately."
}

-- ==============================================
-- REGISTER INPUT TRIGGERS (must be done before settings that reference them)
-- ==============================================

input.registerTrigger {
    key = 'HookshotActivate',
    l10n = 'OpenMWHookshot',
    name = '',
    description = '',
}

input.registerTrigger {
    key = 'HookshotSheath',
    l10n = 'OpenMWHookshot',
    name = '',
    description = '',
}

input.registerAction {
    key = 'HookshotRappelUp',
    l10n = 'OpenMWHookshot',
    name = '',
    description = '',
    type = input.ACTION_TYPE.Boolean,
    defaultValue = false,
}

input.registerAction {
    key = 'HookshotRappelDown',
    l10n = 'OpenMWHookshot',
    name = '',
    description = '',
    type = input.ACTION_TYPE.Boolean,
    defaultValue = false,
}

input.registerAction {
    key = 'HookshotRappelRelease',
    l10n = 'OpenMWHookshot',
    name = '',
    description = '',
    type = input.ACTION_TYPE.Boolean,
    defaultValue = false,
}


-- ==============================================
-- DEFAULT KEYS
-- ==============================================
-- An inputBinding setting's default is a binding id in OMWInputBindings, not a
-- key: nothing is bound until a key is recorded in the settings menu. The ids
-- were 'z', 'x', 'j', 'k', 'l', shared by any mod with the same default. They
-- are now namespaced; a key recorded under an old id is carried over, and Z / X
-- are bound once, on the first run, if the player has no binding yet (clearing
-- one afterwards sticks).
do
    local bindings = storage.playerSection('OMWInputBindings')
    local own = storage.playerSection('Hookshot_KeyDefaults')
    local KEYS = {
        { id = 'Hookshot_Draw', old = 'z', type = 'trigger', key = 'HookshotActivate', default = input.KEY.Z },
        { id = 'Hookshot_Sheath', old = 'x', type = 'trigger', key = 'HookshotSheath', default = input.KEY.X },
        { id = 'Hookshot_RappelUp', old = 'j', type = 'action', key = 'HookshotRappelUp' },
        { id = 'Hookshot_RappelDown', old = 'k', type = 'action', key = 'HookshotRappelDown' },
        { id = 'Hookshot_RappelRelease', old = 'l', type = 'action', key = 'HookshotRappelRelease' },
    }
    for _, k in ipairs(KEYS) do
        if bindings:get(k.id) == nil then
            -- getCopy: get() returns a read-only view, which set() cannot
            -- store ("Value is not serializable"), and the player script then
            -- fails to start, taking the settings page with it.
            local old = bindings:getCopy(k.old)
            if old and old.key == k.key then
                bindings:set(k.id, old)
                bindings:set(k.old, nil)
            elseif k.default and not own:get(k.id) then
                bindings:set(k.id, { device = 'keyboard', button = k.default, type = k.type, key = k.key })
            end
        end
        own:set(k.id, true)
    end
end

-- ==============================================
-- BASIC SETTINGS
-- ==============================================
interfaces.Settings.registerGroup {
    key = "Settings_OpenMW_Hookshot_Basic",
    page = "OpenMWHookshotPg",
    l10n = "OpenMWHookshot",
    name = "Basic Settings",
    description = "Core hookshot configuration",
    permanentStorage = true,
    order = 0,
    settings = {
        { key = "HOOKSHOT_BINDING", renderer = "inputBinding", name = "Draw/Sheathe Key",
          argument = { key = 'HookshotActivate', type = 'trigger' },
          default = 'Hookshot_Draw',
          description = 'Key to draw and sheathe the hookshot. Fire is bound to the base game Attack key while drawn.'},
        { key = "SHEATH_BINDING", renderer = "inputBinding", name = "Sheath Key (secondary)",
          argument = { key = 'HookshotSheath', type = 'trigger' },
          default = 'Hookshot_Sheath',
          description = 'Optional second key to force-sheathe the hookshot, in addition to the Draw/Sheathe key above.'},
        { key = "MAX_HOOKSHOT_RANGE", renderer = "number", name = "Max Range", default = 2000,
          argument = { min = 500, max = 5000, integer = true },
          description = 'Maximum range for hookshot to have effect' },
        { key = "PULL_SPD", renderer = "number", name = "Pull Speed", default = 2000,
          argument = { min = 1000, max = 6000, integer = true },
          description = 'Speed per second to pull targets/player' },
        { key = "HOOK_TRAVEL_SPEED", renderer = "number", name = "Hook Travel Speed", default = 4000,
          argument = { min = 1000, max = 12000, integer = true },
          description = 'Speed (game units/sec) at which the hook tip travels to its target before pulling begins.' },
        { key = "RAPPEL_CLIMB_SPD", renderer = "number", name = "Rappel Climb Speed", default = 400,
          argument = { min = 100, max = 2000, integer = true },
          description = 'Vertical speed (units/sec) while ascending/descending the rope' },
        { key = "RAPPEL_FUN_MODE", renderer = "checkbox", name = "Rappel Fun Mode", default = false,
          description = 'When enabled, allows rappelling from any elevated surface with enough clearance below (walls, high platforms). When disabled, only ceilings allow hanging.' },
        { key = "MIN_RAPPEL_CLEARANCE", renderer = "number", name = "Min Rappel Clearance", default = 380,
          argument = { min = 200, max = 1000, integer = true },
          description = 'Minimum clearance below surface to allow rappelling (Fun Mode only)' },
        { key = "RESTORE_STANCE", renderer = "checkbox", name = "Ready Weapon After", default = true,
          description = 'Drawing the hookshot puts away a readied weapon or spell; ready it again once the hookshot is put away.' },
        { key = "DEBUG_MODE", renderer = "checkbox", name = "Debug Mode", default = false,
          description = 'Enable debug print statements'},
    }
}

-- ==============================================
-- GRAPPLE HANDOFF SETTINGS
-- ==============================================
-- The drag aims above the landing and releases short; engine movement finishes it.
interfaces.Settings.registerGroup {
    key = "Settings_OpenMW_Hookshot_Handoff",
    page = "OpenMWHookshotPg",
    l10n = "OpenMWHookshot",
    name = "Grapple Handoff",
    description = "Controls how the grapple drag ends and hands off to normal movement. Set either value to 0 to restore the old drag-all-the-way behaviour.",
    permanentStorage = true,
    order = 4,
    settings = {
        { key = "HANDOFF_RISE", renderer = "number", name = "Approach Height", default = 55,
          argument = { min = 0, max = 150, integer = true },
          description = 'How far above the landing point the drag aims, in game units. Produces an arc that comes in over the target instead of straight at it. 0 disables.' },
        { key = "HANDOFF_DISTANCE", renderer = "number", name = "Release Distance", default = 90,
          argument = { min = 0, max = 150, integer = true },
          description = 'How far short of the aim point the drag releases, in game units. The remaining distance is covered by a jump and normal air movement. 0 disables.' },
    }
}

-- ==============================================
-- RAPPEL CONTROL SETTINGS
-- ==============================================
interfaces.Settings.registerGroup {
    key = "Settings_OpenMW_Hookshot_Rappel_V4",
    page = "OpenMWHookshotPg",
    l10n = "OpenMWHookshot",
    name = "Rappel Controls",
    description = "Optional additional keybindings for rappelling. W/S/Space always work as defaults.",
    permanentStorage = true,
    order = 1,
    settings = {
        {
            key = "RAPPEL_UP_BINDING_V4",
            renderer = "inputBinding",
            name = "Ascend Key",
            argument = { key = 'HookshotRappelUp', type = 'action' },
            default = 'Hookshot_RappelUp',
            description = 'Additional key to climb up the rope (W always works)'
        },
        {
            key = "RAPPEL_DOWN_BINDING_V4",
            renderer = "inputBinding",
            name = "Descend Key",
            argument = { key = 'HookshotRappelDown', type = 'action' },
            default = 'Hookshot_RappelDown',
            description = 'Additional key to descend the rope (S always works)'
        },
        {
            key = "RAPPEL_RELEASE_BINDING_V4",
            renderer = "inputBinding",
            name = "Release Key",
            argument = { key = 'HookshotRappelRelease', type = 'action' },
            default = 'Hookshot_RappelRelease',
            description = 'Additional key to release and drop (Space always works)'
        },
    }
}

-- ==============================================
-- RETICLE APPEARANCE SETTINGS
-- ==============================================
interfaces.Settings.registerGroup {
    key = "Settings_OpenMW_Hookshot_Reticle",
    page = "OpenMWHookshotPg",
    l10n = "OpenMWHookshot",
    name = "Reticle Appearance",
    description = "Customize the targeting reticle",
    permanentStorage = true,
    order = 2,
    settings = {
        { key = "RETICLE_ICON", renderer = "select", name = "Reticle Icon", default = 'classic',
          argument = { l10n = 'OpenMWHookshot', items = settings.iconNames },
          description = 'Icon style for the targeting reticle' },
        { key = "RETICLE_IDLE_SIZE", renderer = "number", name = "Idle Size", default = 24,
          argument = { min = 8, max = 64, integer = true },
          description = 'Reticle size when no target (smaller = subtle)' },
        { key = "RETICLE_MIN_SIZE", renderer = "number", name = "Min Target Size", default = 32,
          argument = { min = 16, max = 128, integer = true },
          description = 'Minimum reticle size when targeting (at max distance)' },
        { key = "RETICLE_MAX_SIZE", renderer = "number", name = "Max Target Size", default = 96,
          argument = { min = 32, max = 256, integer = true },
          description = 'Maximum reticle size when targeting (at min distance)' },
        { key = "RETICLE_MIN_DISTANCE", renderer = "number", name = "Min Distance", default = 100,
          argument = { min = 50, max = 500, integer = true },
          description = 'Distance at which reticle reaches maximum size' },
        { key = "RETICLE_MAX_DISTANCE", renderer = "number", name = "Max Distance", default = 2000,
          argument = { min = 500, max = 5000, integer = true },
          description = 'Distance at which reticle reaches minimum size' },
        { key = "ENABLE_LOCK_ANIMATION", renderer = "checkbox", name = "Lock-on Animation", default = true,
          description = 'Enable pulse animation when target is acquired' },
    }
}

-- ==============================================
-- RETICLE COLOR SETTINGS
-- ==============================================
interfaces.Settings.registerGroup {
    key = "Settings_OpenMW_Hookshot_Colors",
    page = "OpenMWHookshotPg",
    l10n = "OpenMWHookshot",
    name = "Reticle Colors",
    description = "Color coding by target type",
    permanentStorage = true,
    order = 3,
    settings = {
        { key = "COLOR_NO_TARGET", renderer = "color", name = "No Target",
          default = util.color.hex('666666'),
          description = 'Color when no valid target (idle)' },
        { key = "COLOR_FLOOR", renderer = "color", name = "Floor/Ground",
          default = util.color.hex('00ff80'),
          description = 'Color when targeting floor or walkable surface' },
        { key = "COLOR_WALL", renderer = "color", name = "Wall",
          default = util.color.hex('0080ff'),
          description = 'Color when targeting a wall' },
        { key = "COLOR_CEILING", renderer = "color", name = "Ceiling (Hang Point)",
          default = util.color.hex('b300ff'),
          description = 'Color when targeting ceiling (can hang)' },
        { key = "COLOR_RAPPEL", renderer = "color", name = "Rappel Point (Fun Mode)",
          default = util.color.hex('ff00ff'),
          description = 'Color when targeting a rappel-eligible surface (Fun Mode only)' },
        { key = "COLOR_ENEMY", renderer = "color", name = "Enemy/NPC",
          default = util.color.hex('ff3300'),
          description = 'Color when targeting an enemy or NPC' },
        { key = "COLOR_ITEM", renderer = "color", name = "Grabbable Item",
          default = util.color.hex('ffcc00'),
          description = 'Color when targeting a grabbable item' },
    }
}

-- ==============================================
-- STORAGE SECTIONS (created once, used by accessors)
-- ==============================================
local basicSection = storage.playerSection("Settings_OpenMW_Hookshot_Basic")
local reticleSection = storage.playerSection("Settings_OpenMW_Hookshot_Reticle")
local colorSection = storage.playerSection("Settings_OpenMW_Hookshot_Colors")
local handoffSection = storage.playerSection("Settings_OpenMW_Hookshot_Handoff")

-- ==============================================
-- EQUIPMENT GATE SETTINGS
-- ==============================================
-- textSet_V1 comes from scripts/OpenMWHookshot/dropin/textSet.lua, registered
-- as a MENU script. Each value is { ["recordid"] = true }.
interfaces.Settings.registerGroup {
    key = "Settings_OpenMW_Hookshot_Gates",
    page = "OpenMWHookshotPg",
    l10n = "OpenMWHookshot",
    name = "Equipment Gates",
    description = "Which equipped item unlocks which firing mode. Leave a list empty to allow any hookshot. Anything in Special unlocks every mode.",
    permanentStorage = true,
    order = 5,
    settings = {
        { key = "GATE_GRAPPLE", renderer = "textSet_V1", name = "Grapple",
          default = {}, argument = { lower = true },
          description = 'Record ids that may pull the player to world geometry. Empty allows any hookshot.' },
        { key = "GATE_ITEM", renderer = "textSet_V1", name = "Item",
          default = {}, argument = { lower = true },
          description = 'Record ids that may pull carriable items. Empty allows any hookshot.' },
        { key = "GATE_NPC", renderer = "textSet_V1", name = "Npc",
          default = {}, argument = { lower = true },
          description = 'Record ids that may pull actors. Empty allows any hookshot.' },
        { key = "GATE_SPECIAL", renderer = "textSet_V1", name = "Special",
          default = {}, argument = { lower = true },
          description = 'Record ids that unlock every firing mode, whatever the other lists say.' },
    }
}
local gateSection = storage.playerSection("Settings_OpenMW_Hookshot_Gates")

-- ==============================================
-- TETHER SETTINGS
-- ==============================================
interfaces.Settings.registerGroup {
    key = "Settings_OpenMW_Hookshot_Tether",
    page = "OpenMWHookshotPg",
    l10n = "OpenMWHookshot",
    name = "Tether",
    description = "Delayed firing leaves the dart planted and the rope attached until you press fire again.",
    permanentStorage = true,
    order = 6,
    settings = {
        { key = "DELAYED_FIRING", renderer = "checkbox", name = "Delayed Firing", default = false,
          description = 'Firing at world geometry plants the dart and holds the rope instead of pulling you in. Press fire again to reel in.' },
        { key = "TETHER_GRACE", renderer = "number", name = "Break Distance", default = 120,
          argument = { min = 20, max = 600, integer = true },
          description = 'How far past the current rope length you can get before the rope snaps, in game units.' },
        { key = "SWING_ENABLED", renderer = "checkbox", name = "Swing", default = true,
          description = 'Leaving the ground on a tether anchored to a rappel point starts a powered swing that releases past the low point.' },
        { key = "SWING_SPEED", renderer = "number", name = "Swing Release Speed", default = 700,
          argument = { min = 200, max = 2000, integer = true },
          description = 'Horizontal speed carried out of a swing release, in units per second.' },
        { key = "SWING_BOOST", renderer = "number", name = "Swing Jump Boost", default = 450,
          argument = { min = 0, max = 1500, integer = true },
          description = 'Upward speed added at swing release, in units per second. 0 releases flat.' },
        { key = "DART_VISIBLE", renderer = "checkbox", name = "Show Dart", default = true,
          description = 'Draw the hook dart object at the rope tip. Turn off if another mod conflicts.' },
    }
}
local tetherSection = storage.playerSection("Settings_OpenMW_Hookshot_Tether")

local EMPTY_SET = {}

-- ==============================================
-- SETTINGS CACHE
-- ==============================================
-- dropin/settingsCache.lua mirrors each section into a plain table and keeps it
-- current by subscription, so the per-frame accessors below are table reads
-- rather than storage lookups. Same values, same nil behaviour.
local settingsCache = require('scripts.OpenMWHookshot.dropin.settingsCache')

local basic = settingsCache.new(basicSection, async)
local reticle = settingsCache.new(reticleSection, async)
local colors = settingsCache.new(colorSection, async)
local handoff = settingsCache.new(handoffSection, async)
local tether = settingsCache.new(tetherSection, async)

-- ==============================================
-- REACTIVE ACCESSORS
-- ==============================================

-- Read live, not cached: these are read on draw and fire, a few times per
-- keypress, and are the settings most likely to be edited mid-session.
function settings.gateGrapple() return gateSection:get("GATE_GRAPPLE") or EMPTY_SET end
function settings.gateItem()    return gateSection:get("GATE_ITEM") or EMPTY_SET end
function settings.gateNpc()     return gateSection:get("GATE_NPC") or EMPTY_SET end
function settings.gateSpecial() return gateSection:get("GATE_SPECIAL") or EMPTY_SET end

function settings.maxRange()           return basic.MAX_HOOKSHOT_RANGE end
function settings.pullSpeed()          return basic.PULL_SPD end
function settings.hookTravelSpeed()    return basic.HOOK_TRAVEL_SPEED or 4000 end
function settings.rappelClimbSpeed()   return basic.RAPPEL_CLIMB_SPD end
function settings.rappelFunMode()      return basic.RAPPEL_FUN_MODE end
function settings.minRappelClearance() return basic.MIN_RAPPEL_CLEARANCE end
function settings.debugMode()          return basic.DEBUG_MODE end
function settings.restoreStance()      return basic.RESTORE_STANCE ~= false end

function settings.delayedFiring()      return tether.DELAYED_FIRING == true end
function settings.tetherGrace()        return tether.TETHER_GRACE or 120 end
function settings.swingEnabled()       return tether.SWING_ENABLED ~= false end
function settings.swingSpeed()         return tether.SWING_SPEED or 700 end
function settings.swingBoost()         return tether.SWING_BOOST or 450 end
function settings.dartVisible()        return tether.DART_VISIBLE ~= false end

function settings.handoffRise()        return handoff.HANDOFF_RISE or 0 end
function settings.handoffDistance()    return handoff.HANDOFF_DISTANCE or 0 end

function settings.reticleIcon()        return reticle.RETICLE_ICON end
function settings.reticleIdleSize()    return reticle.RETICLE_IDLE_SIZE end
function settings.reticleMinSize()     return reticle.RETICLE_MIN_SIZE end
function settings.reticleMaxSize()     return reticle.RETICLE_MAX_SIZE end
function settings.reticleMinDistance()  return reticle.RETICLE_MIN_DISTANCE end
function settings.reticleMaxDistance()  return reticle.RETICLE_MAX_DISTANCE end
function settings.lockAnimation()      return reticle.ENABLE_LOCK_ANIMATION end

-- Color for a target type
local COLOR_KEYS = {
    none    = "COLOR_NO_TARGET",
    floor   = "COLOR_FLOOR",
    wall    = "COLOR_WALL",
    ceiling = "COLOR_CEILING",
    rappel  = "COLOR_RAPPEL",
    enemy   = "COLOR_ENEMY",
    item    = "COLOR_ITEM",
}

function settings.color(targetType)
    local key = COLOR_KEYS[targetType or "none"]
    if key then
        return colors[key]
    end
    return colors.COLOR_NO_TARGET
end

-- ==============================================
-- DEBUG PRINT
-- ==============================================
function settings.debugPrint(...)
    if basic.DEBUG_MODE then
        print("[HOOKSHOT DEBUG]", ...)
    end
end

return settings
