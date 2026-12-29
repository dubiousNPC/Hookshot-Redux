---@omw-context player

-- ==============================================
-- IMPORTS
-- ==============================================
-- ALL SCRIPTS
local async = require('openmw.async')
local core = require('openmw.core')
local types = require('openmw.types')
local util = require('openmw.util')
-- PLAYER SCRIPTS ONLY
local ambient = require('openmw.ambient')
local camera = require('openmw.camera')
local input = require('openmw.input')
local ui = require('openmw.ui')
-- LOCAL SCRIPTS ONLY
local nearby = require('openmw.nearby')
local self = require('openmw.self')

-- LOCAL MODULES
local orient = require('scripts.OpenMWHookshot.hookshot_orient')
local hookshotMenu = require('scripts.OpenMWHookshot.hookshot_menu')
local settings = require('scripts.OpenMWHookshot.hookshot_settings')
local U = require('scripts.OpenMWHookshot.hookshot_util')
local Reticle = require('scripts.OpenMWHookshot.hookshot_reticle')
local Targeting = require('scripts.OpenMWHookshot.hookshot_targeting')
local Physics = require('scripts.OpenMWHookshot.hookshot_physics')
local Anim = require('scripts.OpenMWHookshot.playerAnim')
local Owned = require('scripts.OpenMWHookshot.owned_effects')
local ClimbCore = require('scripts.OpenMWHookshot.climb_core')
local HangCamera = require('scripts.OpenMWHookshot.hang_camera')
local ViewSplit = require('scripts.OpenMWHookshot.view_split')

local isCarriableItem = U.isCarriableItem
local isActor = U.isActor
local isGrabbable = U.isGrabbable

local debugPrint = settings.debugPrint

---@class DubiousHookshotVisualsInterface
---@field updateRope fun(from: any, to: any, opts: table|nil): boolean
---@field endRope fun()
---@field handOrigin fun(): any

---@class HookshotSharedRayInterface
---@field requestDistance fun(distance: number)
---@field subscribe fun(key: string, callback: fun(result: any))

---@class HookshotInterfaces: openmw.interfaces
---@field DubiousHookshotVisuals DubiousHookshotVisualsInterface|nil
---@field SharedRay HookshotSharedRayInterface|nil

local I = require('openmw.interfaces')
---@cast I HookshotInterfaces

local Controls = I.Controls

local Player = types.Player

-- ==============================================
-- CONSTANTS
-- ==============================================
-- Hookshot collision mask: exclude water so hookshot works while swimming
local HOOKSHOT_PHY = Targeting.HOOKSHOT_PHY

local RAYCAST_THROTTLE = 3          -- Only raycast every N frames for targeting
-- Falling pose played on a hooked actor while it is dragged in. Duration is a
-- failsafe: the actor script cancels on its own, so a dead player script cannot
-- leave an NPC stuck in the pose.
-- Tether and swing tuning that is not worth a setting.
local TETHER_MIN_LENGTH = 120        -- Never ratchet below this, or the rope locks you in place
local SWING_DAMPING = 0.35           -- Per-second angular damping
local SWING_MIN_OMEGA = 0.25         -- Below this at the bottom the swing just hangs
local SWING_RELEASE_PAST = 0.20      -- Radians past the low point before release
local SWING_MAX_TIME = 6.0           -- Failsafe
-- How far below the last ground the player must be before a swing starts.
-- isOnGround alone is also false for an ordinary jump, and a jump under the
-- anchor became a 6 s pendulum hang ending in a launch. A jump comes back down
-- to the height it left; a ledge does not. 40 is reached ~0.14 s into a fall.
local SWING_START_DROP = 40
local LAUNCH_TIMEOUT = 2.5
local DART_MIN_MOVE = 2.0

local HOOKED_ACTOR_EVENT = "Dubious_HookShot_ActorHooked"
local RELEASED_ACTOR_EVENT = "Dubious_HookShot_ActorReleased"
local ACTOR_FALL_DURATION = 1.5

local LANDING_DURATION = 0.4        -- How long the landing state lasts (physics settle time)
local RAPPEL_LEVITATION_MAGNITUDE = 1    -- the swing's, and the hang's floor: any Levitate stops gravity
-- Safe descent (design 6.3): SlowFall from an unplanned release until the
-- player lands. Any SlowFall > 0 resets the fall height every physics step, so
-- there is no fall damage. Rope Arrow's values (constants.lua,
-- SAFE_DESCENT_SLOW_FALL and SAFE_DESCENT_GROUNDED_TIME), so the two drops
-- feel the same: at 10 the engine scales inertia by 0.95 per physics step and
-- the fall tops out near 200 units/s.
local SAFE_DESCENT_SLOW_FALL = 10
local SAFE_DESCENT_GROUNDED_TIME = 0.25  -- s on the ground or swimming before it ends
local SAFE_DESCENT_TIMEOUT = 60          -- s; a backstop, not a landing
-- Owners in owned_effects: one per reason, so each add has one matching remove.
local OWN_HANG, OWN_SWING, OWN_DESCENT = 'hang', 'swing', 'descent'
local LEVITATE = core.magic.EFFECT_TYPE.Levitate
local SLOW_FALL = core.magic.EFFECT_TYPE.SlowFall
local PULL_OFFSET = 50              -- Hardcoded offset for pull target position
local ITEM_MENU_REACH = 250         -- An item pull that stops farther than this drops instead

-- Handoff: engine movement covers the last stretch after the drag releases.
local HANDOFF_DURATION = 0.8        -- Max length of the handoff window (seconds)
local HANDOFF_ARRIVAL = 10          -- Horizontal distance to target that ends the window early
local HANDOFF_GROUND_PROBE = 24     -- Downward probe length used to decide whether a jump would take

-- Rappel climb stops with the head this far below the anchor.
local RAPPEL_HEAD_CLEARANCE = 24
-- A pull that stops short of the hang point (it may arrive up to 100 off,
-- along its diagonal approach) settles the rest of the way, horizontally,
-- like a rope swinging to rest under its anchor.
local HANG_SETTLE_SPEED = 400       -- units/s
local HANG_SETTLE_DONE = 2          -- horizontal distance that ends the settle
local HANG_SETTLE_TIMEOUT = 1.5     -- s: a settle against a wall ends where it stops
local RAPPEL_GROUND_CLEARANCE = 50  -- the rappel stops this far above the ground
-- The rappel is native traversal (climb_core.lua, design 6.4): the speed is
-- the engine's flying speed, which grows with the Levitate magnitude
-- (Npc::getMaxSpeed). The hang's Levitate is raised just enough for the
-- Rappel Climb Speed setting, within these bounds.
local RAPPEL_LEVITATION_MAX = 300
local PLAYER_HEIGHT = U.PLAYER_HEIGHT

local ROPE_PHASE_OUTBOUND = "OUTBOUND"
local ROPE_PHASE_SELF_PULL = "SELF_PULL"
local PULL_DRIVE = "levitate"   -- native self-pull prototype: "levitate" | "root" | "teleport"
local startNativePull, stopNativePull, updateNativePull
local ROPE_PHASE_TARGET_PULL = "TARGET_PULL"
local ROPE_PHASE_HANGING = "HANGING"
local ROPE_PHASE_TETHER = "TETHER"

-- ==============================================
-- STATE MANAGEMENT
-- ==============================================
local HookshotState = {
    IDLE = "IDLE",
    DRAWN = "DRAWN",
    FIRING = "FIRING",
    HANDOFF = "HANDOFF",      -- Drag released; engine movement covers the last stretch
    TETHERED = "TETHERED",    -- Delayed firing: dart planted, rope held, player free
    SWINGING = "SWINGING",    -- Powered pendulum on a tethered rappel anchor
    LAUNCH = "LAUNCH",        -- Ballistic arc out of a swing release
    LANDING = "LANDING",
    HANGING = "HANGING",
    ITEM_MENU = "ITEM_MENU",  -- New state for item interaction menu
}

local state = {
    mode = HookshotState.IDLE,

    targeting = {
        impact = nil,
        range = nil,
        cameraPos = nil,
        cameraV = nil,
        cameraYaw = nil,
        cameraPitch = nil,
        surfaceType = nil,
        hitNormal = nil,
        lastRaycastFrame = 0,
        lastTargetType = "none", -- cached reticle color between throttled updates
    },

    landing = {
        timeRemaining = 0,
        targetYaw = nil,
    },

    handoff = {
        timeRemaining = 0,
        direction = nil,      -- Unit vector, horizontal, toward the aim point
        targetPos = nil,      -- Where we were headed, for the early-arrival test
        jumpPending = false,  -- One-shot: issue a jump on the first handoff frame
    },

    -- Resolved on draw and fire, not per frame.
    caps = {
        glove = false,
        grapple = false,
        item = false,
        npc = false,
        special = false,
    },

    hanging = {
        position = nil,
        yaw = nil,
        anchorPosition = nil,
        currentRopeLength = 0,
        pitchOverride = 0,
        isMoving = false,
        settling = false,   -- moving under the anchor after a short-stopped pull
    },

    itemMenu = {
        item = nil,           -- The item being interacted with
        ragdoll = nil,        -- Reference to the ragdoll data for this item
    },

    -- Delayed firing. length ratchets down to the closest approach, so moving
    -- in shortens the rope and brings the break point with it.
    tether = {
        anchor = nil,
        length = 0,
        rappelAnchor = false,
        groundZ = nil,      -- height of the last ground stood on while tethered
    },

    -- Pendulum in the vertical plane through the anchor. theta is measured from
    -- straight down, right is the in-plane horizontal unit vector.
    swing = {
        anchor = nil,
        radius = 0,
        theta = 0,
        omega = 0,
        right = nil,
        pastBottom = 0,
    },

    -- Safe descent: armed while Owned holds OWN_DESCENT's SlowFall.
    descent = {
        elapsed = 0,
        groundedFor = 0,
    },

    -- Runtime only; save/load cancels an in-flight hook.
    rope = {
        active = false,
        phase = nil,
        launchPosition = nil,
        tipPosition = nil,
        anchorPosition = nil,
        target = nil,
        targetOffset = nil,
        pullsTarget = false,
        delayed = false,
        hitNormal = nil,
        approachDir = nil,
        surfaceObject = nil,   -- what the dart hit (nil: terrain)
        playerYaw = nil,
        cameraPos = nil,
        cameraPitch = nil,
        travelElapsed = 0,
        travelDuration = 0,
    },

    -- Overrides this script owns, saved so onLoad can undo them.
    ownedOverrides = {
        combatControlsSuppressed = false,
        movementControlsOverridden = false,
    },
}

local frameCounter = 0
local pendingAnimReset = false

-- Forward declarations.
local abortActiveHook
local attachTravelingHook

-- ==============================================
-- HOOK TRAVEL AND ROPE VISUALS
-- ==============================================

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value > -math.huge
        and value < math.huge
end

-- Real vector3 or nil; a malformed visual interface cannot break gameplay.
local function copyVector3(value)
    if value == nil then return nil end

    local x, y, z = value.x, value.y, value.z
    if not finiteNumber(x) or not finiteNumber(y) or not finiteNumber(z) then
        return nil
    end
    return util.vector3(x, y, z)
end

-- Acquired lazily: registered by a later manifest entry.
local function ropeInterfaceMethod(name)
    local visuals = I.DubiousHookshotVisuals
    if visuals == nil then return nil end

    local method = visuals[name]
    if type(method) ~= "function" then return nil end
    return method
end

-- Rope launch point. Hook timing uses it, so it never comes from the visual mod.
local function ropeShoulderOrigin()
    return copyVector3(U.actorShoulderOrigin(self))
        or (self.position + util.vector3(0, 0, U.PLAYER_HEIGHT * 0.81))
end

local dartLastPos = nil

-- The dart is an ordinary object the global script moves, because no Lua call
-- launches a projectile. It rides the same point the rope's far end is at.
local function publishDart(tipPosition, fromPosition)
    if not settings.dartVisible() then return end

    local to = copyVector3(tipPosition)
    if not to then return end

    if dartLastPos then
        local dx, dy, dz = to.x - dartLastPos.x, to.y - dartLastPos.y, to.z - dartLastPos.z
        if (dx * dx + dy * dy + dz * dz) <= (DART_MIN_MOVE * DART_MIN_MOVE) then return end
    end
    dartLastPos = to

    -- Point it along the rope. Sign of the pitch term is unverified in game.
    local rotation = nil
    local from = fromPosition and copyVector3(fromPosition)
    if from then
        local dir = to - from
        local flat = util.vector3(dir.x, dir.y, 0):length()
        if flat > 0.01 or math.abs(dir.z) > 0.01 then
            local yaw = math.atan2(dir.x, dir.y)
            local pitch = -math.atan2(dir.z, flat)
            rotation = util.transform.rotateZ(yaw) * util.transform.rotateX(pitch)
        end
    end

    core.sendGlobalEvent('HookshotDartUpdate', {
        owner = self.object,
        pos = to,
        rotation = rotation,
    })
end

local function endDart()
    if dartLastPos == nil then return end
    dartLastPos = nil
    core.sendGlobalEvent('HookshotDartEnd', { owner = self.object })
end

local function clearRopeState()
    local rope = state.rope
    rope.active = false
    rope.phase = nil
    rope.launchPosition = nil
    rope.tipPosition = nil
    rope.anchorPosition = nil
    rope.target = nil
    rope.targetOffset = nil
    rope.pullsTarget = false
    rope.delayed = false
    rope.hitNormal = nil
    rope.approachDir = nil
    rope.surfaceObject = nil
    rope.playerYaw = nil
    rope.cameraPos = nil
    rope.cameraPitch = nil
    rope.travelElapsed = 0
    rope.travelDuration = 0
end

local function endActiveRope()
    -- An actor pull ends here, arrived or aborted: end its dragged-in pose now
    -- rather than on actorAnim's timer (measured: the pull takes ~0.6 s).
    local hooked = state.rope.target
    if state.rope.phase == ROPE_PHASE_TARGET_PULL and isActor(hooked) and hooked:isValid() then
        hooked:sendEvent(RELEASED_ACTOR_EVENT)
    end
    if state.rope.active then
        local endRope = ropeInterfaceMethod("endRope")
        if endRope then
            endRope()
        end
    end
    endDart()
    clearRopeState()
end

-- The dart is published before the beam interface is consulted: it is a real
-- object, so it must not depend on the optional rope visual being installed.
local function publishRope(endPosition)
    if not state.rope.active then return end

    local from = ropeShoulderOrigin()
    local to = copyVector3(endPosition)
    if not from or not to then return end

    publishDart(to, from)

    local updateRope = ropeInterfaceMethod("updateRope")
    if not updateRope then return end
    -- The rope only hangs where it is genuinely slack: delayed firing with the
    -- dart planted and the player walking around. FIRING, the self-pull, the
    -- swing and the hang are all under tension and stay straight.
    local slack = state.rope.delayed == true
        and state.mode == HookshotState.TETHERED
    updateRope(from, to, { slack = slack })
end

local function validObjectPosition(object)
    if object == nil then return nil end

    if not object:isValid() then return nil end

    return copyVector3(object.position)
end

local function currentRopeAnchor()
    local rope = state.rope
    if rope.pullsTarget then
        local targetPosition = validObjectPosition(rope.target)
        if not targetPosition then return nil end
        return targetPosition + (rope.targetOffset or util.vector3(0, 0, 0))
    end
    return copyVector3(rope.anchorPosition)
end

local function beginHookTravel(spec)
    local hitPosition = copyVector3(spec.hitPosition)
    local approachDir = copyVector3(spec.approachDir)
    if not hitPosition or not approachDir then return false end

    -- A new shot owns the single rope slot.
    endActiveRope()

    local launchPosition = ropeShoulderOrigin()
    local targetOffset = nil
    if spec.pullsTarget then
        local targetPosition = validObjectPosition(spec.target)
        if not targetPosition then return false end
        targetOffset = hitPosition - targetPosition
    end

    local distance = (hitPosition - launchPosition):length()
    local travelSpeed = math.max(1, tonumber(settings.hookTravelSpeed()) or 4000)
    local rope = state.rope
    rope.active = true
    rope.phase = ROPE_PHASE_OUTBOUND
    rope.launchPosition = launchPosition
    rope.tipPosition = launchPosition
    rope.anchorPosition = hitPosition
    rope.target = spec.target
    rope.targetOffset = targetOffset
    rope.pullsTarget = spec.pullsTarget or false
    rope.delayed = spec.delayed or false
    rope.hitNormal = spec.hitNormal
    rope.approachDir = approachDir
    rope.surfaceObject = spec.surfaceObject
    rope.playerYaw = spec.playerYaw
    rope.cameraPos = spec.cameraPos
    rope.cameraPitch = spec.cameraPitch
    rope.travelElapsed = 0
    rope.travelDuration = distance / travelSpeed

    debugPrint("Hook outbound - distance =", distance,
               "speed =", travelSpeed,
               "duration =", rope.travelDuration)
    return true
end

local function updateActiveRope(deltaSeconds)
    local rope = state.rope
    if not rope.active then return end

    -- Fail-safe: only these states keep a rope.
    if state.mode ~= HookshotState.FIRING
        and state.mode ~= HookshotState.HANGING
        and state.mode ~= HookshotState.TETHERED
        and state.mode ~= HookshotState.SWINGING
    then
        endActiveRope()
        return
    end

    local anchor = currentRopeAnchor()
    if not anchor then
        if state.mode == HookshotState.HANGING then
            -- Visual only; hanging continues.
            endActiveRope()
        else
            abortActiveHook("target_unavailable")
        end
        return
    end

    if rope.phase == ROPE_PHASE_OUTBOUND then
        rope.travelElapsed = rope.travelElapsed + math.max(deltaSeconds, 0)
        local progress = 1
        if rope.travelDuration > 0 then
            progress = math.min(1, rope.travelElapsed / rope.travelDuration)
        end

        -- Follows a moving target's live position.
        rope.tipPosition = rope.launchPosition
            + (anchor - rope.launchPosition) * progress

        if progress > 0 then
            publishRope(rope.tipPosition)
        end

        if progress >= 1 then
            attachTravelingHook(anchor)
        end
        return
    end

    rope.anchorPosition = anchor
    publishRope(anchor)
end

-- ==============================================
-- EQUIPMENT GATES
-- ==============================================
-- Called on draw and fire; the inventory can change while drawn.
local function refreshCapabilities()
    state.caps = settings.capabilities(self)
    Targeting.setCapabilities(state.caps)
    return state.caps
end

-- ==============================================
-- STATE MODE SETTER
-- ==============================================
local function setCombatControlsSuppressed(suppressed)
    Player.setControlSwitch(self, Player.CONTROL_SWITCH.Fighting, not suppressed)
    Player.setControlSwitch(self, Player.CONTROL_SWITCH.Magic, not suppressed)
    state.ownedOverrides.combatControlsSuppressed = suppressed
end

-- ==============================================
-- PARKOURWIND FLOW
-- ==============================================
-- FLOW reads any not-grounded player as mid-jump, and while the hookshot
-- carries, swings or hangs the player that is all FLOW sees. Unasked it ran
-- its airborne ladder on them: the Jump that drops a hang chained into a FLOW
-- ledge grab, a long pull played Skydive and landed as a knockdown over the
-- LANDING pose. I.Flow.yield stands FLOW down while the hookshot holds the
-- player; absent FLOW, nothing happens.
--
-- Not TETHERED: the dart is planted but the player walks, jumps and vaults
-- freely, so FLOW is welcome there.
local FLOW_OWNER = 'Hookshot'
local FLOW_HOLDING = {
    [HookshotState.HANDOFF] = true, [HookshotState.SWINGING] = true,
    [HookshotState.LAUNCH] = true,  [HookshotState.LANDING] = true,
    [HookshotState.HANGING] = true,
}
local flowYielded = false

local function holdsPlayer()
    if FLOW_HOLDING[state.mode] then return true end
    -- FIRING covers a pull of an item toward a standing player too; only a
    -- self-pull moves the player.
    if state.mode == HookshotState.FIRING and state.rope.phase == ROPE_PHASE_SELF_PULL then
        return true
    end
    -- Still falling from a release: FLOW stays down until the player lands,
    -- or its airborne ladder turns the drop into a knockdown.
    if Owned.owned(OWN_DESCENT, SLOW_FALL) > 0 then return true end
    -- Falling after letting go of a hang on purpose: FLOW stays down until
    -- the player has landed, so the drop does not end in its Stumble.
    if state.releaseFall then return true end
    return state.ownedOverrides.movementControlsOverridden == true
end

local RELEASE_FALL_GROUNDED_TIME = 0.25   -- s on the ground or swimming before FLOW resumes
local RELEASE_FALL_TIMEOUT = 10           -- s; a backstop

local function updateReleaseFall(deltaSeconds)
    local f = state.releaseFall
    if not f then return end
    f.elapsed = f.elapsed + deltaSeconds
    if types.Actor.isOnGround(self) or types.Actor.isSwimming(self) then
        f.groundedFor = f.groundedFor + deltaSeconds
    else
        f.groundedFor = 0
    end
    if f.groundedFor >= RELEASE_FALL_GROUNDED_TIME or f.elapsed >= RELEASE_FALL_TIMEOUT then
        state.releaseFall = nil
    end
end

-- A hookshot action (drawing, a shot) while FLOW plays a Stumble ends the
-- Stumble at once (I.Flow.standDownFor, FLOW interface 7+).
local function standFlowDownForAction()
    local F = I.Flow
    if F and F.standDownFor then F.standDownFor(FLOW_OWNER) end
end

-- Safe descent (design 6.3), for the releases the player did not choose: a
-- blocked hang, a pull that stops short, a load of a save made mid-hold.
-- Letting go of a hang on purpose is an ordinary fall (Rope Arrow's D5).
-- Armed only when airborne and not swimming; ended by updateDescent, or by a
-- new hold that moves the player itself.
local function armDescent()
    if types.Actor.isSwimming(self) or types.Actor.isOnGround(self) then return end
    Owned.acquire(OWN_DESCENT, SLOW_FALL, SAFE_DESCENT_SLOW_FALL)
    state.descent.elapsed, state.descent.groundedFor = 0, 0
end

local function endDescent()
    Owned.release(OWN_DESCENT, SLOW_FALL)
    state.descent.elapsed, state.descent.groundedFor = 0, 0
end

-- Rope Arrow's landing test (advanceDrift with settle): on the ground or
-- swimming for SAFE_DESCENT_GROUNDED_TIME without a break. A single grounded
-- frame does not count: isOnGround can read true for a frame after a release
-- or a load.
local function updateDescent(deltaSeconds)
    if Owned.owned(OWN_DESCENT, SLOW_FALL) == 0 then return end
    local d = state.descent
    d.elapsed = d.elapsed + deltaSeconds
    if types.Actor.isOnGround(self) or types.Actor.isSwimming(self) then
        d.groundedFor = d.groundedFor + deltaSeconds
    else
        d.groundedFor = 0
    end
    if d.groundedFor >= SAFE_DESCENT_GROUNDED_TIME or d.elapsed >= SAFE_DESCENT_TIMEOUT then
        endDescent()
    end
end

-- A new hold that moves the player ends the descent; FIRING does not (a
-- self-pull that aborts arms it again, one that lands ends it on the ground).
local ENDS_DESCENT = {
    [HookshotState.HANDOFF] = true, [HookshotState.SWINGING] = true,
    [HookshotState.LAUNCH] = true,  [HookshotState.HANGING] = true,
}

-- `taking` forces a yield ahead of a hold that holdsPlayer cannot see yet:
-- the override write below. Idempotent, so it is called freely.
local function syncFlowYield(taking)
    local want = taking == true or holdsPlayer()
    if want == flowYielded then return end
    flowYielded = want
    local F = I.Flow
    if not (F and F.yield and F.resume) then return end
    if want then F.yield(FLOW_OWNER) else F.resume(FLOW_OWNER) end
end

local function setMovementControlsOverridden(overridden)
    -- BEFORE the write: the flag is shared, FLOW releases its own hold on it
    -- as it stands down, and that release must not land after ours.
    if overridden then syncFlowYield(true) end
    Controls.overrideMovementControls(overridden)
    state.ownedOverrides.movementControlsOverridden = overridden
end

-- ==============================================
-- STANCE (Rope Arrow's stance restore, design 6.6)
-- ==============================================
-- Drawing the hookshot lowers a readied weapon or spell; while the hookshot
-- is out a quick key would ready one again past the control switches (in
-- C++, actionmanager.cpp), so it is put away again each frame. Once the
-- hookshot is away, the stance is readied again after the camera has handed
-- back and one whole frame has passed: a view switch rebuilds the model and
-- skips the draw animation's "equip attach" key, which would leave the weapon
-- drawn but invisible (Rope Arrow's readyPendingStance).
local stance = { toRestore = nil, pending = nil, settled = false }

-- Leave a rope (below): Activate pressed while hanging; one request per hang.
local leaveRopePressed = false
local leaveRopeAsked = false

local function lowerStance()
    local A = types.Actor
    local current = A.getStance(self)
    if current ~= A.STANCE.Nothing then
        stance.toRestore = current == A.STANCE.Weapon and "Weapon" or current == A.STANCE.Spell and "Spell" or nil
        A.setStance(self, A.STANCE.Nothing)
    end
    stance.pending = nil
end

local function holdStance()
    local A = types.Actor
    if A.getStance(self) ~= A.STANCE.Nothing then
        A.setStance(self, A.STANCE.Nothing)
    end
end

local function releaseStance()
    stance.pending = settings.restoreStance() and stance.toRestore or nil
    stance.toRestore = nil
    stance.settled = false
end

local function readyPendingStance()
    if stance.pending == nil then return end
    local settling = state.mode ~= HookshotState.IDLE or HangCamera.isActive()
    if settling or not stance.settled then
        stance.settled = not settling
        return
    end
    local A = types.Actor
    if A.stats.dynamic.health(self).current > 0 then
        A.setStance(self, A.STANCE[stance.pending])
    end
    stance.pending = nil
end

-- The body turned to where the view looks as a split ends, so the view does
-- not jump when the camera follows the body again.
local function endViewSplit()
    local look, yawOff = ViewSplit.finish()
    if look == nil then return end
    self.controls.yawChange = yawOff
    self.controls.pitchChange = look - self.rotation:getPitch()
end

-- ==============================================
-- RAPPEL (native traversal, design 6.4)
-- ==============================================
-- The Levitate magnitude that makes the engine's flying speed reach the
-- Rappel Climb Speed setting (Npc::getMaxSpeed solved for Levitate), at least
-- the suite's 1. Read once per hang.
local function rappelLevitation(target, cap)
    local A = types.Actor
    local speed = A.stats.attributes.speed(self).modified
    local capacity = A.getCapacity(self)
    local encumbrance = capacity > 0 and math.max(0, A.getEncumbrance(self)) / capacity or 1
    local minimum, maximum = core.getGMST("fMinFlySpeed"), core.getGMST("fMaxFlySpeed")
    local burden = 1 - core.getGMST("fEncumberedMoveEffect") * math.min(encumbrance, 1)
    local scale = self.scale or 1
    if burden <= 0 or maximum <= minimum or scale <= 0 then return RAPPEL_LEVITATION_MAGNITUDE end
    local needed = (target / scale / burden - minimum) / (0.01 * (maximum - minimum)) - speed
    return math.max(RAPPEL_LEVITATION_MAGNITUDE, math.min(cap or RAPPEL_LEVITATION_MAX, math.ceil(needed)))
end

-- A hang is a two-point path: a vertical line through the hang point, from
-- the head just under the anchor down to the rope's reach. The engine moves
-- the player along it (collision included); Climb stops it at either end, at
-- an overhang and short of the ground.
local function beginRappel()
    local anchor = state.hanging.anchorPosition
    local hang = state.hanging.position or self.position
    local topZ = anchor.z - RAPPEL_HEAD_CLEARANCE - PLAYER_HEIGHT
    local reach = math.max(0, settings.maxRange() - (anchor.z - topZ))
    local speed = settings.rappelClimbSpeed()
    state.hanging.climb = ClimbCore.Climb.new{
        path = function(arclength)
            return { x = hang.x, y = hang.y, z = topZ - arclength }, { x = 0, y = 0, z = -1 }
        end,
        length = reach,
        minS = math.min(0, topZ - self.position.z),   -- a hang that starts above the top may still climb down
        speeds = { up = speed, down = speed },
        -- Wider than Rope Arrow's 0.1: a straight vertical line has no kinks
        -- to reverse on, and the small pitch corrections as the lean toward
        -- the line fades should not stop the rappel for a frame each.
        tolerance = 0.3,
        -- The climb loops' root motion is forward: travel forward both ways.
        forwardOnly = true,
        blocked = function(position, direction)
            local p = util.vector3(position.x, position.y, position.z)
            if direction.z > 0 then
                local headroom = nearby.castRay(p + util.vector3(0, 0, PLAYER_HEIGHT * 0.5),
                    p + util.vector3(0, 0, PLAYER_HEIGHT + RAPPEL_HEAD_CLEARANCE),
                    { collisionType = HOOKSHOT_PHY, ignore = self })
                if headroom.hit then return "headroom" end
            elseif direction.z < 0 then
                local ground = nearby.castRay(p, p - util.vector3(0, 0, RAPPEL_GROUND_CLEARANCE),
                    { collisionType = HOOKSHOT_PHY, ignore = self })
                if ground.hit then return "ground" end
            end
            return nil
        end,
    }
    state.hanging.settleTime = 0
    state.hanging.nativeSpeed, state.hanging.speedAge = nil, nil
    -- The climb loops (every set, beast included) carry root motion and move
    -- the player at their own speed, played at rappel speed / root speed;
    -- Levitate only has to make the player fly, so it stays at the suite's 1.
    -- rootMotion false is the walk-driven rappel (legs below Movement, the
    -- Levitate raised for the speed), kept for clips without root motion.
    -- 2026-12-28: Levitate is raised for the Rappel Climb Speed too, so with
    -- "player movement ignores animation" on (FLOW's recommended setting,
    -- where the root motion moves nothing) the flying speed is the setting's;
    -- with it off the loops' root motion gives the same speed. Either way the
    -- climb's controls are scaled to that native speed (ClimbCore).
    state.hanging.rootMotion = true
    state.hanging.loopSpeed = speed / Anim.HANG_LOOP_ROOT_SPEED
    Owned.acquire(OWN_HANG, LEVITATE, rappelLevitation(speed))
    leaveRopeAsked, leaveRopePressed = false, false
    -- The camera stays the player's (first or third person, mouse look free):
    -- the body's ±90 degree climb pitch and its turn under the anchor are
    -- taken back out of the view (view_split). The Static orbit is gone.
    if not ViewSplit.active() then ViewSplit.begin(camera.getPitch(), 0) end
end

-- Every way out of HANGING passes here (setMode): the climb goes, and the
-- actor turns to where the view looked before the camera mode comes back.
local function endRappel()
    state.hanging.climb = nil
    if ViewSplit.active() then
        endViewSplit()
        self.controls.movement = 0
        self.controls.sideMovement = 0
    end
    if HangCamera.isActive() then
        local turn = HangCamera.release(self.rotation:getYaw(), self.rotation:getPitch())
        if turn then
            self.controls.yawChange = turn.yawChange
            self.controls.pitchChange = turn.pitchChange
        end
        self.controls.movement = 0
        self.controls.sideMovement = 0
    end
end

-- Single choke point for state.mode, so playerAnim sees every transition.
local function setMode(newMode)
    if state.mode == newMode then return end

    -- The rope survives only while firing, hanging or tethered.
    if state.rope.active
        and newMode ~= HookshotState.FIRING
        and newMode ~= HookshotState.HANGING
        and newMode ~= HookshotState.TETHERED
        and newMode ~= HookshotState.SWINGING
    then
        endActiveRope()
    end

    local oldMode = state.mode
    state.mode = newMode
    if oldMode == HookshotState.HANGING then endRappel() end
    if ENDS_DESCENT[newMode] then endDescent(); state.releaseFall = nil end
    syncFlowYield()
    Anim.onStateChange(newMode, oldMode, state)

    -- Fire shares the Attack key, so combat is suppressed from DRAWN until IDLE.
    if newMode == HookshotState.DRAWN then
        if oldMode == HookshotState.IDLE then lowerStance() end
        setCombatControlsSuppressed(true)
    elseif newMode == HookshotState.IDLE then
        setCombatControlsSuppressed(false)
        releaseStance()
    end
end

abortActiveHook = function(reason)
    debugPrint("Cancelling active hook:", reason or "unknown")

    local rope = state.rope
    if rope.phase == ROPE_PHASE_TARGET_PULL and rope.target then
        Physics.removeByTarget(rope.target)
    elseif rope.phase == ROPE_PHASE_SELF_PULL then
        Physics.removeByTarget(self)
        stopNativePull()
    end

    ambient.stopSoundFile(settings.sounds.fire)
    setMode(HookshotState.IDLE)
end

-- ==============================================
-- RETICLE TARGETING LOGIC
-- ==============================================
-- Reticle visibility and lock-on animation; no raycasting.
-- A game menu (Esc menu, inventory, journal, dialogue...) is open. Hookshot's
-- own item menu is the exception: it runs in Interface mode on purpose.
local function gameMenuOpen()
    return I.UI.getMode() ~= nil and state.mode ~= HookshotState.ITEM_MENU
end

local function updateReticleVisibility(deltaSeconds)
    if state.mode ~= HookshotState.DRAWN or gameMenuOpen() then
        Reticle:hide()
        return
    end

    Reticle:show()
    Reticle:updateAnimation(deltaSeconds)
end

-- Runs at most once per RAYCAST_THROTTLE deliveries.
local function applyFreshHit(hitObject, hitPos, range)
    state.targeting.impact = {
        hit = true,
        hitPos = hitPos,
        hitObject = hitObject,
    }
    state.targeting.range = range

    -- Dedicated physics ray: SharedRay's hitNormal is unreliable.
    local hitNormal = nil
    if not hitObject or not isGrabbable(hitObject) then
        hitNormal = Targeting.probeSurfaceNormal(hitPos, state.targeting.cameraV)
        state.targeting.surfaceType = orient.classifySurface(hitNormal)
        state.targeting.hitNormal = hitNormal
    else
        state.targeting.surfaceType = nil
        state.targeting.hitNormal = nil
    end

    local targetType = Targeting.getTargetType(
        hitObject,
        state.targeting.surfaceType,
        hitPos,
        hitNormal,
        state.targeting.cameraPos,
        state.targeting.cameraPitch
    )
    state.targeting.lastTargetType = targetType
    Reticle:update(true, targetType, range)

    debugPrint("Target:", targetType, "Distance:", range)
end

local function clearHit()
    state.targeting.impact = nil
    state.targeting.range = nil
    state.targeting.surfaceType = nil
    state.targeting.hitNormal = nil
    state.targeting.lastTargetType = "none"
    Reticle:update(false, "none", nil)
end

-- SharedRay delivery. `result` is a live view; copy fields, never keep it.
local function onSharedRayResult(result)
    if state.mode ~= HookshotState.DRAWN then return end

    frameCounter = frameCounter + 1

    -- Full reclassification only every RAYCAST_THROTTLE deliveries.
    if frameCounter - state.targeting.lastRaycastFrame < RAYCAST_THROTTLE then
        if state.targeting.impact then
            Reticle:update(true, state.targeting.lastTargetType, state.targeting.range)
        else
            Reticle:update(false, "none", nil)
        end
        return
    end
    state.targeting.lastRaycastFrame = frameCounter

    state.targeting.cameraPos, state.targeting.cameraV, state.targeting.cameraYaw, state.targeting.cameraPitch = Targeting.getCameraDirData()

    local hit = result.hit
    local hitPos = result.hitPos
    local hitObject = result.hitObject
    local distance = result.distance

    if hit and hitPos and distance and distance <= settings.maxRange() then
        local range = distance

        -- A rendering ray can miss thin items and actors; check the aim cone.
        if not isGrabbable(hitObject) then
            local fallbackTarget, fallbackDist = Targeting.findGrabbableNearAim(
                state.targeting.cameraPos,
                state.targeting.cameraV,
                range + 100  -- Check slightly beyond the hit point
            )

            if fallbackTarget and fallbackDist < range then
                hitObject = fallbackTarget
                hitPos = fallbackTarget.position
                range = fallbackDist
                debugPrint("Using fallback target:", fallbackTarget.recordId)
            end
        end

        applyFreshHit(hitObject, hitPos, range)
    else
        -- No hit within range - still check for grabbables in range
        local fallbackTarget, fallbackDist = Targeting.findGrabbableNearAim(
            state.targeting.cameraPos,
            state.targeting.cameraV,
            settings.maxRange()
        )

        if fallbackTarget then
            state.targeting.impact = {
                hit = true,
                hitPos = fallbackTarget.position,
                hitObject = fallbackTarget,
            }
            state.targeting.range = fallbackDist
            state.targeting.surfaceType = nil
            state.targeting.hitNormal = nil

            local targetType = isActor(fallbackTarget) and "enemy" or "item"
            state.targeting.lastTargetType = targetType
            Reticle:update(true, targetType, fallbackDist)
            debugPrint("Fallback target (no raycast hit):", targetType, "Distance:", fallbackDist)
        else
            clearHit()
        end
    end
end

-- ==============================================
-- SHARED RAY ACTIVATION
-- ==============================================
-- In onActive, once the winning SharedRay copy is registered.
local function onActive()
    if settings.debugMode() then Anim.verifyGroups() end

    if not I.SharedRay then
        print("[HOOKSHOT] I.SharedRay interface not found - reticle targeting will not work. Make sure SharedRay_v2.lua is installed alongside this mod.")
        return
    end

    I.SharedRay.requestDistance(settings.maxRange())
    I.SharedRay.subscribe("OpenMWHookshot", onSharedRayResult)
end


-- ==============================================
-- RAGDOLL SEQUENCE MANAGEMENT
-- ==============================================
local function terminateHook(ragdoll)
    if not ragdoll then return end

    if not ragdoll.isFalling then
        ambient.stopSoundFile(settings.sounds.fire)
    end
end

-- Forward declaration for menu callback handler
local handleItemMenuAction

-- Forward declaration.
local beginHandoff

-- ==============================================
-- SEQUENCE COMPLETION HANDLER
-- ==============================================
-- Turns Physics.update() completion events into state transitions.
local function handleSequenceCompletion(event)
    local ragdoll = event.ragdoll

    if event.type == "ITEM_PULL_COMPLETE" then
        ambient.stopSoundFile(settings.sounds.fire)
        -- Stopped short (stuck on something): no menu at a distance, let it fall.
        local item = ragdoll.target
        if item and item:isValid() and (item.position - self.position):length() > ITEM_MENU_REACH then
            debugPrint("Item pull stopped short - dropping it")
            if not Physics.addSequence(ragdoll, Physics.createDropSequence()) then
                setMode(HookshotState.IDLE)
            end
            return
        end
        debugPrint("Item pull complete - opening item menu")

        state.itemMenu.item = ragdoll.target
        state.itemMenu.ragdoll = ragdoll
        setMode(HookshotState.ITEM_MENU)

        hookshotMenu.open(ragdoll.target, function(action)
            handleItemMenuAction(action, ragdoll)
        end)

    elseif event.type == "ITEM_DROP_COMPLETE" then
        debugPrint("Item drop complete - returning to IDLE state")
        if state.mode == HookshotState.FIRING or state.mode == HookshotState.ITEM_MENU then
            setMode(HookshotState.IDLE)
        end

    elseif event.type == "SELF_PULL_COMPLETE" then
        local landingData = event.landingData
        debugPrint("Self-pull complete, surface type:", landingData.surfaceType)

        if landingData.isHang then
            local distanceToTarget = (self.position - landingData.position):length()
            -- The pull may stop off the hang point along its diagonal approach;
            -- the hang then walks there natively (settle, collision-aware) and
            -- the rappel line takes any height left. 160, not 100: pulls that
            -- stopped 100-110 short were turned into a "blocked" drop in the
            -- engine (hs_check L, hs_leaverope), though the walk covers them.
            local arrivalThreshold = 160

            if distanceToTarget > arrivalThreshold then
                debugPrint("Blocked before reaching rappel point - distance:", distanceToTarget)
                ui.showMessage("Hookshot blocked!")
                setMode(HookshotState.LANDING)
                state.landing.timeRemaining = LANDING_DURATION
                state.landing.targetYaw = landingData.yaw
                armDescent()
            else
                debugPrint("Entering HANGING state (distance to target:", distanceToTarget, ")")
                state.hanging.position = landingData.position
                state.hanging.yaw = landingData.yaw
                state.hanging.anchorPosition = landingData.anchorPosition or landingData.position
                state.hanging.currentRopeLength = 0
                state.hanging.pitchOverride = 0
                state.hanging.isMoving = false
                state.hanging.settling = true
                debugPrint(string.format("Hang: anchor (%.0f, %.0f, %.0f), hang point %.0f out and %.0f below it, player %.0f from it",
                    state.hanging.anchorPosition.x, state.hanging.anchorPosition.y, state.hanging.anchorPosition.z,
                    util.vector3(landingData.position.x - state.hanging.anchorPosition.x,
                                 landingData.position.y - state.hanging.anchorPosition.y, 0):length(),
                    state.hanging.anchorPosition.z - landingData.position.z, distanceToTarget))
                if state.rope.active then
                    state.rope.phase = ROPE_PHASE_HANGING
                    state.rope.anchorPosition = state.hanging.anchorPosition
                    state.rope.target = nil
                    state.rope.targetOffset = nil
                    state.rope.pullsTarget = false
                end
                -- Set before setMode so the first hang pose is idle.
                setMode(HookshotState.HANGING)

                beginRappel()

                setMovementControlsOverridden(true)
                self.controls.yawChange = 0
                self.controls.pitchChange = 0

                setCombatControlsSuppressed(true)

                ui.showMessage(I.RopeArrowPlayer_v1 and "W to ascend, S to descend, Space to drop, Activate to leave a rope"
                    or "W to ascend, S to descend, Space to drop")
            end
        elseif event.handoff then
            -- Released short of the aim point: finish with engine movement.
            beginHandoff(event.handoff, landingData)
        else
            debugPrint("Entering LANDING state")
            setMode(HookshotState.LANDING)
            state.landing.timeRemaining = LANDING_DURATION
            state.landing.targetYaw = landingData.yaw
        end

        terminateHook(ragdoll)

    elseif event.type == "SEQUENCE_COMPLETE" then
        terminateHook(ragdoll)
        -- Actor pulls: drop the rope before ALL_COMPLETE.
        endActiveRope()

    elseif event.type == "LAUNCH_COMPLETE" then
        debugPrint("Launch arc complete - entering LANDING")
        setMode(HookshotState.LANDING)
        state.landing.timeRemaining = LANDING_DURATION
        state.landing.targetYaw = nil

    elseif event.type == "ALL_COMPLETE" then
        if state.mode == HookshotState.FIRING then
            debugPrint("All ragdoll sequences completed - entering LANDING state")
            setMode(HookshotState.LANDING)
            state.landing.timeRemaining = LANDING_DURATION
            state.landing.targetYaw = nil
            -- A pull that stopped short leaves the player in the air.
            armDescent()
        end
    end
end

-- ==============================================
-- ITEM MENU ACTION HANDLER
-- ==============================================
handleItemMenuAction = function(action, ragdoll)
    debugPrint("Item menu action:", action)

    local item = state.itemMenu.item

    if action == 'take' then
        if item and item:isValid() then
            core.sendGlobalEvent('HookshotInventoryAction', {
                action = 'take',
                object = item,
                actor = self
            })
        end
        Physics.removeByTarget(item)
        setMode(HookshotState.IDLE)

    else
        -- Anything but take: let it fall. FIRING only if a drop was really queued,
        -- since only its completion event leaves FIRING.
        local dropping = ragdoll and Physics.addSequence(ragdoll, Physics.createDropSequence())
        if dropping then
            setMode(HookshotState.FIRING)  -- monitor the drop
        else
            debugPrint("Item drop could not be queued; returning to IDLE directly")
            setMode(HookshotState.IDLE)
        end
    end

    state.itemMenu.item = nil
    state.itemMenu.ragdoll = nil
end

-- ==============================================
-- LANDING AND HANGING STATE UPDATES
-- ==============================================
-- Forward declaration.
local releaseFromHang

local function updateLandingState(deltaSeconds)
    if state.mode ~= HookshotState.LANDING then return end

    -- Suppress input while teleport physics settles.
    self.controls.movement = 0
    self.controls.sideMovement = 0
    self.controls.jump = false

    state.landing.timeRemaining = state.landing.timeRemaining - deltaSeconds

    if state.landing.timeRemaining <= 0 then
        debugPrint("Landing state complete, returning to IDLE")
        setMode(HookshotState.IDLE)
        state.landing.timeRemaining = 0
        state.landing.targetYaw = nil
    end
end

-- ==============================================
-- GRAPPLE HANDOFF
-- ==============================================
-- The drag releases short of the aim point and engine movement finishes it.
-- See README. handoffVector: world-space target minus position.
beginHandoff = function(handoffVector, landingData)
    local aimPos = (landingData and landingData.groundPosition) or (self.position + handoffVector)

    -- Horizontal only; vertical is gravity's.
    local flat = util.vector3(handoffVector.x, handoffVector.y, 0)
    local flatLen = flat:length()
    if flatLen > 0.01 then
        state.handoff.direction = flat:normalize()
    else
        state.handoff.direction = nil
    end

    state.handoff.targetPos = aimPos
    state.handoff.timeRemaining = HANDOFF_DURATION

    -- Jump only if grounded.
    local groundProbe = nearby.castRay(
        self.position + util.vector3(0, 0, 8),
        self.position - util.vector3(0, 0, HANDOFF_GROUND_PROBE),
        { collisionType = HOOKSHOT_PHY, ignore = self }
    )
    state.handoff.jumpPending = groundProbe.hit or false

    setMode(HookshotState.HANDOFF)
    debugPrint("Handoff begun - remaining =", handoffVector:length(),
               "grounded =", tostring(state.handoff.jumpPending))
end

local function endHandoff()
    state.handoff.timeRemaining = 0
    state.handoff.direction = nil
    state.handoff.targetPos = nil
    state.handoff.jumpPending = false
    -- Straight to IDLE: LANDING would zero the momentum.
    setMode(HookshotState.IDLE)
end

local function updateHandoffState(deltaSeconds)
    if state.mode ~= HookshotState.HANDOFF then return end

    if state.handoff.jumpPending then
        self.controls.jump = true
        state.handoff.jumpPending = false
    end

    local dir = state.handoff.direction
    if dir then
        -- World direction into the actor's frame; the camera stays free.
        local yaw = self.rotation:getYaw()
        local sinYaw, cosYaw = math.sin(yaw), math.cos(yaw)
        self.controls.movement = dir.x * sinYaw + dir.y * cosYaw
        self.controls.sideMovement = dir.x * cosYaw - dir.y * sinYaw
        self.controls.run = true
    end

    -- Ends early once over the target.
    if state.handoff.targetPos then
        local toTarget = state.handoff.targetPos - self.position
        local flatDist = util.vector3(toTarget.x, toTarget.y, 0):length()
        if flatDist < HANDOFF_ARRIVAL then
            debugPrint("Handoff complete - arrived, flatDist =", flatDist)
            endHandoff()
            return
        end
    end

    state.handoff.timeRemaining = state.handoff.timeRemaining - deltaSeconds
    if state.handoff.timeRemaining <= 0 then
        debugPrint("Handoff complete - window expired")
        endHandoff()
    end
end

-- Track Jump trigger for rappel release (Jump is a built-in trigger)
local jumpPressedForRappel = false

-- ==============================================
-- LEAVE A ROPE (Rope Arrow's anchor contract, design 6.6)
-- ==============================================
-- Activate while hanging asks Rope Arrow to hang one of its ropes from the
-- dart's point: one rope arrow from the inventory becomes the anchor, placed
-- as a shot would be, and the rope stays after the hookshot lets go. The
-- request carries the anchor's shape (where, the surface's normal, the
-- direction the dart came from, the surface kind, where it was fired from);
-- Rope Arrow answers with RopeArrow_LeaveRopeResult_v1.
local LEAVE_ROPE_EVENT = "RopeArrow_LeaveRope_v1"

local function surfaceCategory(object)
    if object == nil then return "terrain" end
    if types.Static.objectIsInstance(object) then return "static" end
    return nil
end

local function leaveRope()
    if leaveRopeAsked then return end
    if I.RopeArrowPlayer_v1 == nil then
        ui.showMessage("Leaving a rope needs Rope Arrow")
        return
    end
    local rope = state.rope
    local anchor = state.hanging.anchorPosition
    local category = surfaceCategory(rope.surfaceObject)
    local direction = rope.approachDir
    if anchor == nil or direction == nil or category == nil then
        ui.showMessage("A rope can't be left here")
        return
    end
    leaveRopeAsked = true
    core.sendGlobalEvent(LEAVE_ROPE_EVENT, {
        source = self.object,
        position = anchor,
        normal = rope.hitNormal or util.vector3(0, 0, -1),
        direction = direction,
        hitCategory = category,
        firingPosition = rope.launchPosition,
    })
end

local function onLeaveRopeResult(data)
    if type(data) ~= "table" then return end
    if data.ok then
        ui.showMessage("Rope left on the anchor")
    elseif data.reason == "no_rope_arrow" then
        ui.showMessage("You have no rope arrows")
        leaveRopeAsked = false
    else
        ui.showMessage("Rope Arrow refused the rope (" .. tostring(data.reason) .. ")")
        leaveRopeAsked = false
    end
end

local function updateHangingState(deltaSeconds)
    if state.mode ~= HookshotState.HANGING then return end

    -- W/S range actions, or the custom boolean actions; none while a menu is open.
    local keys = not gameMenuOpen()
    local moveUpBuiltin = keys and input.getRangeActionValue('MoveForward') > 0
    local moveDownBuiltin = keys and input.getRangeActionValue('MoveBackward') > 0
    local moveUpCustom = keys and input.getBooleanActionValue('HookshotRappelUp')
    local moveDownCustom = keys and input.getBooleanActionValue('HookshotRappelDown')
    local releaseCustom = keys and input.getBooleanActionValue('HookshotRappelRelease')

    local moveUp = moveUpBuiltin or moveUpCustom
    local moveDown = moveDownBuiltin or moveDownCustom

    local releasePressed = jumpPressedForRappel or releaseCustom

    -- Guarded: the arguments are built even when debug is off.
    if settings.debugMode() then
        debugPrint(string.format("RAPPEL Up=%s Down=%s Release=%s (builtinUp=%.1f builtinDown=%.1f customUp=%s customDown=%s)",
            tostring(moveUp), tostring(moveDown), tostring(releasePressed),
            input.getRangeActionValue('MoveForward'), input.getRangeActionValue('MoveBackward'),
            tostring(moveUpCustom), tostring(moveDownCustom)))
    end

    if leaveRopePressed then
        leaveRopePressed = false
        leaveRope()
    end

    if releasePressed then
        jumpPressedForRappel = false  -- Reset the Jump trigger flag
        debugPrint("Release detected in updateHangingState - releasing from hang")
        releaseFromHang()
        return
    end

    self.controls.sideMovement = 0
    self.controls.movement = 0

    local currentPos = self.position
    local anchorPos = state.hanging.anchorPosition
    if not anchorPos then
        debugPrint("ERROR: No anchor position in hanging state")
        return
    end

    local climb = state.hanging.climb
    if not climb then
        debugPrint("ERROR: hanging without a climb")
        return
    end
    -- Speed, Levitate, encumbrance and three GMSTs: read twice a second, not
    -- every frame (they change with an equip or a spell, not mid-climb).
    local h = state.hanging
    h.speedAge = (h.speedAge or math.huge) + deltaSeconds
    if h.speedAge >= 0.5 or h.nativeSpeed == nil then
        h.nativeSpeed = ClimbCore.readNativeSpeed(types, core, self, 1)
        h.speedAge = 0
    end
    local nativeSpeed = h.nativeSpeed
    local facing = util.vector3(math.sin(state.hanging.yaw or 0), math.cos(state.hanging.yaw or 0), 0)
    local actor = { position = currentPos, yaw = self.rotation:getYaw(), pitch = self.rotation:getPitch(),
        nativeSpeed = nativeSpeed, facing = facing }

    -- Settle under the anchor first, by walking in the air to the hang point:
    -- a pull may stop up to 100 off it. Climbing follows from wherever it stops.
    if state.hanging.settling then
        local target = state.hanging.position
        local toTarget = target and util.vector3(target.x - currentPos.x, target.y - currentPos.y, 0)
        local dist = toTarget and toTarget:length() or 0
        state.hanging.settleTime = (state.hanging.settleTime or 0) + deltaSeconds
        if dist <= HANG_SETTLE_DONE or state.hanging.settleTime >= HANG_SETTLE_TIMEOUT then
            state.hanging.settling = false
            if dist > HANG_SETTLE_DONE then debugPrint("Hang settle stopped", dist, "short of the hang point") end
        else
            local magnitude = nativeSpeed and ClimbCore.nativeControlMagnitude(1, nativeSpeed,
                math.min(HANG_SETTLE_SPEED, dist / math.max(deltaSeconds, 1e-3)), 1)
            local frame = magnitude and magnitude > 0 and ClimbCore.traversalFrame(actor.yaw, actor.pitch,
                toTarget, facing, magnitude, 1, nil)
            if frame then
                self.controls.yawChange = frame.yawChange
                self.controls.pitchChange = frame.pitchChange
                self.controls.movement = frame.movement
                self.controls.sideMovement = frame.sideMovement
                ViewSplit.yawFollow(frame.yawChange)
            end
            Anim.updateHanging(state.hanging)
            return
        end
    end

    local currentRopeLength = (anchorPos - currentPos):length()
    state.hanging.currentRopeLength = currentRopeLength

    local vertical = moveUp and 1 or (moveDown and -1 or 0)
    state.hanging.pitchOverride = -vertical
    local step = climb:step(deltaSeconds, { vertical = vertical }, actor)
    -- The climb loop plays only while the rappel moves: with root motion it
    -- is what moves the player, so blocked (top, ground, overhang) or turning
    -- it is the idle hang, which has none.
    state.hanging.isMoving = step.moving == true
    local c = step.controls
    self.controls.yawChange = c.yawChange
    self.controls.pitchChange = c.pitchChange
    ViewSplit.yawFollow(c.yawChange)
    self.controls.movement = c.movement
    self.controls.sideMovement = c.sideMovement
    self.controls.jump = false
    if step.blocked and vertical ~= 0 then
        debugPrint("Rappel blocked:", step.blocked)
    end

    -- Per frame: the hang pose follows the keys, not a mode change.
    Anim.updateHanging(state.hanging)
end

local function clearHangingLevitation()
    Owned.release(OWN_HANG, LEVITATE)
end

releaseFromHang = function()
    if state.mode ~= HookshotState.HANGING then return end

    debugPrint("Releasing from hang")

    clearHangingLevitation()
    setMovementControlsOverridden(false)

    setCombatControlsSuppressed(false)

    -- Letting go on purpose is an ordinary fall with the player in control,
    -- as in Rope Arrow (its D5): straight to IDLE, no LANDING lock, no safe
    -- descent. FLOW stays yielded until the player lands (2026-12-28: its
    -- Stumble stands down for hookshot actions, and the drop is one).
    if not (types.Actor.isOnGround(self) or types.Actor.isSwimming(self)) then
        state.releaseFall = { elapsed = 0, groundedFor = 0 }
    end
    setMode(HookshotState.IDLE)

    state.hanging.position = nil
    state.hanging.yaw = nil
    state.hanging.anchorPosition = nil
    state.hanging.currentRopeLength = 0
    state.hanging.pitchOverride = 0
    state.hanging.isMoving = false
    state.hanging.settling = false

    ambient.playSoundFile(settings.sounds.toggle)
end


-- ==============================================
-- ON_UPDATE LOGIC
-- ==============================================

-- ==============================================
-- TETHER AND SWING
-- ==============================================
local SWING_GRAVITY = Physics.GRAVITY

local function applySwingLevitation()
    Owned.acquire(OWN_SWING, LEVITATE, RAPPEL_LEVITATION_MAGNITUDE)
end

local function clearSwingLevitation()
    Owned.release(OWN_SWING, LEVITATE)
end

local function clearTetherState()
    state.tether.anchor = nil
    state.tether.length = 0
    state.tether.rappelAnchor = false
    state.tether.prevPos = nil
    state.tether.groundZ = nil
    state.swing.anchor = nil
    state.swing.right = nil
    state.swing.radius = 0
    state.swing.theta = 0
    state.swing.omega = 0
    state.swing.elapsed = 0
    state.swing.armed = false
end

local function breakTether(reason)
    debugPrint("Tether broken:", reason or "unknown")
    clearSwingLevitation()
    clearTetherState()
    ambient.stopSoundFile(settings.sounds.fire)
    ambient.playSoundFile(settings.sounds.toggle)
    -- IDLE is not in setMode's keep-list, so this retracts the rope and dart.
    setMode(HookshotState.IDLE)
end

local function beginTether(anchorPos, rappelEligible)
    local anchor = copyVector3(anchorPos)
    if not anchor then return false end

    local dist = (self.position - anchor):length()
    state.tether.anchor = anchor
    state.tether.length = math.max(dist, TETHER_MIN_LENGTH)
    state.tether.rappelAnchor = rappelEligible and true or false
    state.tether.prevPos = self.position
    state.tether.groundZ = self.position.z

    state.rope.phase = ROPE_PHASE_TETHER
    setMode(HookshotState.TETHERED)
    ui.showMessage("Rope attached - fire again to reel in")
    debugPrint("Tethered at length", state.tether.length,
               "rappelAnchor =", tostring(state.tether.rappelAnchor))
    return true
end

local function beginLaunch(velocity)
    clearSwingLevitation()
    clearTetherState()
    endActiveRope()
    Physics.removeByTarget(self)
    Physics.addRagdoll(Physics.createRagdollData(
        self,
        Physics.getBoundingData(self),
        { Physics.createLaunchSequence(velocity, LAUNCH_TIMEOUT) }
    ))
    setMode(HookshotState.LAUNCH)
    debugPrint("Launched at", velocity:length())
end

-- Offset from the anchor for a pendulum angle measured from straight down.
local function swingOffset(right, radius, theta)
    return right * (radius * math.sin(theta))
         + util.vector3(0, 0, -radius * math.cos(theta))
end

local function releaseSwing()
    local sw = state.swing
    if not sw.right then
        breakTether("swing_without_plane")
        return
    end

    -- Tangent is the derivative of the offset in theta, signed by travel.
    local tangent = sw.right * math.cos(sw.theta)
                  + util.vector3(0, 0, math.sin(sw.theta))
    if sw.omega < 0 then tangent = tangent * -1 end

    local flat = util.vector3(tangent.x, tangent.y, 0)
    if flat:length() < 0.01 then flat = sw.right end
    flat = flat:normalize()

    beginLaunch(flat * settings.swingSpeed()
                + util.vector3(0, 0, settings.swingBoost()))
end

local function beginSwing(deltaSeconds)
    local anchor = state.tether.anchor
    if not anchor then return end

    local toPlayer = self.position - anchor
    local radius = toPlayer:length()
    if radius < TETHER_MIN_LENGTH then return end

    -- The swing plane is the vertical plane through the anchor and the player.
    local flat = util.vector3(toPlayer.x, toPlayer.y, 0)
    if flat:length() < 1 then
        local yaw = camera.getYaw()
        flat = util.vector3(math.sin(yaw), math.cos(yaw), 0)
    end
    local right = flat:normalize()

    local below = math.max(-toPlayer.z, 0.001)
    local side = toPlayer:dot(right)

    local sw = state.swing
    sw.anchor = anchor
    sw.radius = radius
    sw.right = right
    sw.theta = math.atan2(side, below)
    sw.elapsed = 0
    sw.armed = false

    -- Seed from the motion the player already had, so running off a ledge
    -- carries into the arc instead of starting from rest. No velocity getter,
    -- so this is differenced from the previous tethered position -- which is
    -- one FRAME of travel, so it is divided by the frame time to make a
    -- velocity. Without that the carried speed was 1/60th of the run's at 60fps.
    sw.omega = 0
    local prev = state.tether.prevPos
    if prev and deltaSeconds and deltaSeconds > 0 then
        local moved = self.position - prev
        local tangent = right * math.cos(sw.theta)
                      + util.vector3(0, 0, math.sin(sw.theta))
        sw.omega = moved:dot(tangent) / (radius * deltaSeconds)
    end

    applySwingLevitation()
    setMode(HookshotState.SWINGING)
    debugPrint("Swing begun radius", radius, "theta", sw.theta, "omega", sw.omega)
end

local function updateSwingState(deltaSeconds)
    if state.mode ~= HookshotState.SWINGING then return end

    local sw = state.swing
    if not sw.anchor or not sw.right then
        breakTether("swing_state_lost")
        return
    end

    -- Position-driven, so player input must not fight it.
    self.controls.movement = 0
    self.controls.sideMovement = 0
    self.controls.jump = false

    sw.elapsed = sw.elapsed + deltaSeconds
    if sw.elapsed > SWING_MAX_TIME then
        releaseSwing()
        return
    end

    local alpha = -(SWING_GRAVITY / sw.radius) * math.sin(sw.theta)
                  - SWING_DAMPING * sw.omega
    sw.omega = sw.omega + alpha * deltaSeconds

    local prevTheta = sw.theta
    sw.theta = sw.theta + sw.omega * deltaSeconds

    -- Arm the release on the pass through the low point, but only with enough
    -- speed to be worth launching; otherwise let it keep swinging.
    if prevTheta * sw.theta <= 0 and math.abs(sw.omega) >= SWING_MIN_OMEGA then
        sw.armed = true
    end

    if sw.armed and math.abs(sw.theta) >= SWING_RELEASE_PAST then
        releaseSwing()
        return
    end

    local newPos = sw.anchor + swingOffset(sw.right, sw.radius, sw.theta)

    local blocked = nearby.castRay(self.position, newPos, {
        collisionType = HOOKSHOT_PHY,
        ignore = self,
    })
    if blocked.hit then
        debugPrint("Swing hit geometry - releasing")
        releaseSwing()
        return
    end

    core.sendGlobalEvent('ragdollTeleport', { object = self.object, newPos = newPos })
end

local function updateTetherState(deltaSeconds)
    if state.mode ~= HookshotState.TETHERED then return end

    local anchor = state.tether.anchor
    if not anchor then
        breakTether("no_anchor")
        return
    end

    local dist = (self.position - anchor):length()

    -- Ratchet: the closest approach becomes the new length, so moving in
    -- shortens the rope and brings the break point with it.
    if dist < state.tether.length then
        state.tether.length = math.max(dist, TETHER_MIN_LENGTH)
        debugPrint("Tether shortened to", state.tether.length)
    end

    if dist > state.tether.length + settings.tetherGrace() then
        ui.showMessage("The rope snaps!")
        breakTether("overextended")
        return
    end

    local grounded = types.Actor.isOnGround(self)
    if grounded then
        state.tether.groundZ = self.position.z
    end

    -- Airborne AND fallen below the last ground: off a ledge, not a jump.
    local groundZ = state.tether.groundZ or self.position.z
    if settings.swingEnabled()
        and state.tether.rappelAnchor
        and not grounded
        and self.position.z < groundZ - SWING_START_DROP
    then
        beginSwing(deltaSeconds)
        return
    end

    state.tether.prevPos = self.position
end

local function onUpdate(deltaSeconds)
    if pendingAnimReset then
        pendingAnimReset = false
        if state.mode == HookshotState.IDLE then Anim.forceReset() end
    end

    local isPaused = state.mode == HookshotState.ITEM_MENU
    local events = Physics.update(deltaSeconds, isPaused)
    for _, event in ipairs(events) do
        handleSequenceCompletion(event)
    end

    updateHandoffState(deltaSeconds)
    updateTetherState(deltaSeconds)
    updateSwingState(deltaSeconds)
    updateLandingState(deltaSeconds)
    updateDescent(deltaSeconds)
    updateReleaseFall(deltaSeconds)
    HangCamera.update(deltaSeconds)
    if state.mode ~= HookshotState.IDLE then holdStance() end
    readyPendingStance()
    updateActiveRope(deltaSeconds)
    updateReticleVisibility(deltaSeconds)
    -- Catches every way out of a hold, including the ones that do not pass
    -- through setMode (a rope phase ending, an override released).
    syncFlowYield()
    Anim.tick()
end

-- The pull and the rappel steer in onFrame, as FLOW's climbing states do: the
-- engine's frame is input, onFrame, mechanics and physics, the camera, then
-- onUpdate, so controls written here move the player this frame and the view
-- split's camera extras are the last word for this frame's view. The mouse is
-- read into the look first (ViewSplit.read), the view shown last.
local function onFrame(deltaSeconds)
    if deltaSeconds <= 0 or state.mode == HookshotState.ITEM_MENU then return end
    ViewSplit.read()
    updateNativePull(deltaSeconds)
    updateHangingState(deltaSeconds)
    ViewSplit.show(self.rotation:getPitch() + (self.controls.pitchChange or 0))
end

local function onSave()
    -- The hook is not persisted; only what onLoad needs to undo overrides.
    return {
        version = 2,
        combatControlsSuppressed = state.ownedOverrides.combatControlsSuppressed,
        movementControlsOverridden = state.ownedOverrides.movementControlsOverridden,
        -- { [owner] = { [effect] = amount } }: what the save carries on the actor.
        effects = Owned.onSave(),
        -- The camera mode to give back if the save was made hanging (Static).
        cameraMode = HangCamera.savedMode(),
        -- The weapon or spell the hookshot put away, to ready again.
        stance = stance.toRestore or stance.pending,
        animationActive = Anim.isActive(),
        crosshairHidden = Reticle:isVisible(),
    }
end

local function onLoad(savedData)
    local saved = type(savedData) == "table" and savedData or {}

    -- Live flags too, in case onLoad runs on an existing instance.
    local restoreCombatControls = saved.combatControlsSuppressed == true
        or state.ownedOverrides.combatControlsSuppressed
    local restoreMovementControls = saved.movementControlsOverridden == true
        or state.ownedOverrides.movementControlsOverridden
    local resetAnimation = saved.animationActive == true or Anim.isActive()
    local restoreCrosshair = saved.crosshairHidden == true or Reticle:isVisible()

    ambient.stopSoundFile(settings.sounds.fire)

    -- The save carried these on the actor: book them, then give back the
    -- holds that do not resume. A player saved hanging or swinging (or still
    -- falling) loads in the air, so the descent carries on until they land.
    Owned.onLoad(saved.effects)
    local wasHeld = Owned.owned(OWN_HANG, LEVITATE) > 0
        or Owned.owned(OWN_SWING, LEVITATE) > 0
        or Owned.owned(OWN_DESCENT, SLOW_FALL) > 0
    if saved.effects == nil and saved.levitationApplied == true then
        -- version 1: one Levitate at the rappel magnitude, by flag.
        types.Actor.activeEffects(self):modify(-RAPPEL_LEVITATION_MAGNITUDE, LEVITATE)
        wasHeld = true
    end
    Owned.release(OWN_HANG)
    Owned.release(OWN_SWING)
    if wasHeld then
        -- Not armDescent: ground and swimming are not settled during a load.
        -- updateDescent ends it once the player is settled on the ground.
        Owned.acquire(OWN_DESCENT, SLOW_FALL, SAFE_DESCENT_SLOW_FALL)
    end
    state.descent.elapsed, state.descent.groundedFor = 0, 0
    state.releaseFall = nil
    clearTetherState()
    -- A save made hanging: the camera was the hang's Static orbit.
    if HangCamera.isActive() then
        HangCamera.finish()
    elseif saved.cameraMode ~= nil and camera.getMode() == camera.MODE.Static then
        camera.setMode(saved.cameraMode, true)
    end
    state.hanging.climb = nil
    -- A save made with the hookshot out: the load is IDLE, so ready it again
    -- (Rope Arrow readies a loaded stance the same way).
    stance.toRestore = nil
    stance.pending = (saved.stance == "Weapon" or saved.stance == "Spell") and settings.restoreStance()
        and saved.stance or nil
    stance.settled = false

    if restoreMovementControls then
        setMovementControlsOverridden(false)
    end
    if restoreCombatControls then
        setCombatControlsSuppressed(false)
    end

    -- Deferred: the animation object may not exist while loading.
    pendingAnimReset = pendingAnimReset or resetAnimation
    state.mode = HookshotState.IDLE
    syncFlowYield()
    state.ownedOverrides.combatControlsSuppressed = false
    state.ownedOverrides.movementControlsOverridden = false
    state.hanging.position = nil
    state.hanging.yaw = nil
    state.hanging.anchorPosition = nil
    state.hanging.currentRopeLength = 0
    state.hanging.pitchOverride = 0
    state.hanging.isMoving = false
    state.hanging.settling = false
    Reticle:hide()
    if restoreCrosshair then
        -- A recreated Reticle cannot unhide the old crosshair itself.
        camera.showCrosshair(true)
    end
    clearRopeState()
end

-- ==============================================
-- HOOKSHOT ACTIONS
-- ==============================================
local function pullHookedObject(target, dirVector)
    if not target or not dirVector or not validObjectPosition(target) then
        return false
    end

    Physics.removeByTarget(target)

    local camZ = camera.getPosition().z
    local targetZ = isActor(target) and (camZ + self.position.z) / 2 or camZ

    local targetPos = util.vector3(
        self.position.x,
        self.position.y,
        targetZ
    ) + dirVector * PULL_OFFSET

    local isItem = isCarriableItem(target)
    debugPrint("Pulling object:", target.recordId, "isItem:", tostring(isItem))

    Physics.addRagdoll(Physics.createRagdollData(
        target,
        Physics.getBoundingData(target),
        { Physics.createPullSequence(targetPos, nil, nil, isItem) }
    ))
    return true
end

-- ==============================================
-- NATIVE SELF-PULL (prototype, 2026-12-27)
-- ==============================================
-- The pull flies the player to the landing point with its own controls
-- (Levitate on, facing and pitched at the target, forward movement), so the
-- engine moves it, collision and interpolation included, instead of a
-- teleport each frame. PULL_DRIVE picks where the speed comes from:
--   "levitate": the engine's flying speed, Levitate raised for Pull Speed,
--               and hookgo FULL BODY (2026-12-28). With "player movement
--               ignores animation" on (FLOW's recommended setting) the clip
--               is only the pose and plays at 1. With it off, a full-body
--               clip's root motion moves the player instead, so the first
--               0.15 s are watched (pullLatch, once a session): moving at
--               about hookgo's root speed -> the clip is played at Pull
--               Speed / its root speed ("root"); not moving (a clip with no
--               Bip01 travel, e.g. kna) -> hookgo goes back to the upper
--               body, the legs below Movement ("upper").
--   "root":     hookgo's root motion alone, full body, Levitate 1.
--   "teleport": the old ragdoll sequence.
local OWN_PULL = 'pull'
local NATIVE_PULL_ARRIVAL = 50
local NATIVE_PULL_DECEL = 250
local NATIVE_PULL_TIMEOUT = 2
local NATIVE_PULL_STUCK_WINDOW = 0.15   -- s
local NATIVE_PULL_STUCK_DIST = 8        -- less progress than this over a window: blocked
local NATIVE_PULL_START_GRACE = 0.2     -- s before stuck counts (the pitch turn)
-- hookgo's Bip01 travel, measured from the KFs (2026-12-28): 229.6 units per
-- 0.666 s loop in xbase_anim and _female, linear (345 u/s at speed 1). The kna
-- clip carries it on the Pelvis, which the engine does not read.
local HOOKGO_ROOT_SPEED = 345
local PULL_WATCH_FROM, PULL_WATCH_AT = 0.05, 0.15   -- s: the window pullLatch reads
-- nil until a pull has shown how the engine takes a full-body clip; then
-- "levitate" (the clip is the pose), "root" (its root motion moves the player)
-- or "upper" (it stops the player: hookgo on the upper body). Per session.
local pullLatch = nil

local function playPull(speed)
    if pullLatch == "upper" then
        Anim.playPullUpper()
    else
        Anim.playPullRoot(pullLatch == "root" and speed / HOOKGO_ROOT_SPEED or 1)
    end
end

startNativePull = function(landingData, handoffDistance)
    local speed = settings.pullSpeed()
    state.nativePull = {
        target = landingData.position,
        landingData = landingData,
        handoff = handoffDistance or 0,
        speed = speed,
        t = 0, windowT = 0, windowPos = self.position,
    }
    if PULL_DRIVE == "root" then
        Owned.acquire(OWN_PULL, LEVITATE, RAPPEL_LEVITATION_MAGNITUDE)
        Anim.playPullRoot(speed / HOOKGO_ROOT_SPEED)
    else
        Owned.acquire(OWN_PULL, LEVITATE, rappelLevitation(speed, 2000))
        playPull(speed)
    end
    setMovementControlsOverridden(true)
    -- The body turns and pitches to the target; the view stays the player's.
    if not ViewSplit.active() then ViewSplit.begin(camera.getPitch(), 0) end
end

local finishNativePull = function(handoffVector)
    local np = state.nativePull
    state.nativePull = nil
    endViewSplit()
    Owned.release(OWN_PULL, LEVITATE)
    self.controls.movement, self.controls.sideMovement = 0, 0
    setMovementControlsOverridden(false)
    handleSequenceCompletion({ type = "SELF_PULL_COMPLETE", landingData = np.landingData, handoff = handoffVector })
    if state.mode == HookshotState.FIRING then
        handleSequenceCompletion({ type = "ALL_COMPLETE" })
    end
end

stopNativePull = function()
    if not state.nativePull then return end
    state.nativePull = nil
    endViewSplit()
    Owned.release(OWN_PULL, LEVITATE)
    self.controls.movement, self.controls.sideMovement = 0, 0
    setMovementControlsOverridden(false)
end

updateNativePull = function(dt)
    local np = state.nativePull
    if not np then return end
    np.t = np.t + dt
    local pos = self.position
    if PULL_DRIVE == "levitate" and pullLatch == nil then
        if np.t >= PULL_WATCH_FROM and not np.watchPos then
            np.watchPos, np.watchT = pos, np.t
        elseif np.watchPos and np.t >= PULL_WATCH_AT then
            local v = (pos - np.watchPos):length() / math.max(np.t - np.watchT, 1e-3)
            if v >= 0.6 * np.speed then
                pullLatch = "levitate"
            elseif v >= 0.5 * HOOKGO_ROOT_SPEED then
                pullLatch = "root"
            else
                pullLatch = "upper"
            end
            debugPrint(string.format("Pull: %.0f u/s of %.0f, full-body hookgo -> %s", v, np.speed, pullLatch))
            if pullLatch ~= "levitate" then
                playPull(np.speed)
                np.windowT, np.windowPos = 0, pos   -- the stuck window starts over
            end
        end
    end
    local toTarget = np.target - pos
    local dist = toTarget:length()
    local speed = np.speed
    if dist < NATIVE_PULL_DECEL then
        speed = math.max(speed * math.max(0.25, dist / NATIVE_PULL_DECEL), math.min(300, np.speed))
    end
    local exitRadius = math.max(NATIVE_PULL_ARRIVAL, np.handoff)
    -- (this frame's step at most 1/30 s: a hitch's long frame ended pulls up to
    -- 200 short, then refused as a blocked hang, 2026-12-28)
    if dist < math.max(exitRadius, speed * math.min(dt, 1 / 30) * 1.1) then
        debugPrint(string.format("Native pull arrived: %.0f from the target (dt %.3f)", dist, dt))
        finishNativePull(np.handoff > 0 and toTarget or nil)
        return
    end
    np.windowT = np.windowT + dt
    if np.windowT >= NATIVE_PULL_STUCK_WINDOW then
        local moved = (pos - np.windowPos):length()
        np.windowT, np.windowPos = 0, pos
        if np.t > NATIVE_PULL_START_GRACE and moved < NATIVE_PULL_STUCK_DIST then
            debugPrint("Native pull blocked", dist, "short")
            finishNativePull(nil)
            return
        end
    end
    if np.t >= NATIVE_PULL_TIMEOUT then
        debugPrint("Native pull timed out", dist, "short")
        finishNativePull(nil)
        return
    end
    local dir = toTarget / dist
    local flat = util.vector3(toTarget.x, toTarget.y, 0)
    local yaw, pitch = self.rotation:getYaw(), self.rotation:getPitch()
    local facing = flat:length() > 1 and flat or util.vector3(math.sin(yaw), math.cos(yaw), 0)
    local magnitude = 1
    if PULL_DRIVE == "levitate" then
        np.speedAge = (np.speedAge or math.huge) + dt
        if np.speedAge >= 0.25 or not np.native then
            np.native = ClimbCore.readNativeSpeed(types, core, self, 1)
            np.speedAge = 0
        end
        magnitude = (np.native and ClimbCore.nativeControlMagnitude(1, np.native, speed, 1)) or 1
    end
    local frame = ClimbCore.traversalFrame(yaw, pitch, dir, facing, magnitude, 1, nil, 0.3)
    if frame then
        self.controls.yawChange = frame.yawChange
        self.controls.pitchChange = frame.pitchChange
        self.controls.movement = frame.movement
        self.controls.sideMovement = frame.sideMovement
        ViewSplit.yawFollow(frame.yawChange)
    end
end

local function hookToWorldObject(hitPos, hitNormal, approachDir, playerYaw, cameraPos, cameraPitch)
    if not hitPos or not hitNormal or not approachDir then return false end

    local surfaceType = orient.classifySurface(hitNormal)

    -- Rappel needs clearance AND a ledge edge.
    local rappelEligible = Targeting.checkRappelClearance(hitPos, hitNormal)
                           and Targeting.checkLedgeEdge(hitPos, hitNormal, cameraPos, cameraPitch, surfaceType)

    local landingData = orient.calculateLanding(hitPos, hitNormal, approachDir, playerYaw, rappelEligible)
    landingData.anchorPosition = hitPos

    -- A hang goes under the rope, not out along the surface normal.
    if landingData.isHang then
        local hangPos = Targeting.resolveHangPosition(hitPos, hitNormal, landingData.surfaceType,
                                                       self.position - hitPos)
        if hangPos then landingData.position = hangPos end
    end

    -- Non-rappel grapples aim above the landing and release short; a hang must arrive.
    local handoffDistance = 0
    if not landingData.isHang then
        local rise = settings.handoffRise()
        if rise > 0 then
            landingData.position = landingData.position + util.vector3(0, 0, rise)
        end
        handoffDistance = settings.handoffDistance()
        landingData.groundPosition = landingData.position - util.vector3(0, 0, rise)
    end

    debugPrint("Hook to world:",
        "surface =", landingData.surfaceType,
        "isHang =", tostring(landingData.isHang),
        "isRappelPoint =", tostring(landingData.isRappelPoint),
        "rappelEligible =", tostring(rappelEligible),
        "handoff =", handoffDistance,
        "offset from hit =", (landingData.position - hitPos):length()
    )

    if PULL_DRIVE ~= "teleport" then
        startNativePull(landingData, handoffDistance)
        return true
    end
    Physics.addRagdoll(Physics.createRagdollData(
        self,
        Physics.getBoundingData(self),
        { Physics.createSelfPullSequence(landingData.position, nil, nil, landingData, handoffDistance) }
    ))
    return true
end

-- Called once when the outbound tip arrives; pull physics starts here.
attachTravelingHook = function(anchor)
    local rope = state.rope
    if not rope.active or rope.phase ~= ROPE_PHASE_OUTBOUND then return end

    local attachedPosition = copyVector3(anchor)
    if not attachedPosition then
        abortActiveHook("invalid_anchor")
        return
    end

    rope.tipPosition = attachedPosition
    rope.anchorPosition = attachedPosition

    if rope.pullsTarget then
        if not validObjectPosition(rope.target) then
            abortActiveHook("target_lost_before_attachment")
            return
        end

        rope.phase = ROPE_PHASE_TARGET_PULL
        debugPrint("Hook attached - pulling target to player")
        if isActor(rope.target) then
            rope.target:sendEvent(HOOKED_ACTOR_EVENT, { duration = ACTOR_FALL_DURATION })
        end
        if not pullHookedObject(rope.target, rope.approachDir) then
            abortActiveHook("target_pull_failed")
        end
        return
    end

    if rope.delayed then
        local surfaceType = orient.classifySurface(rope.hitNormal)
        local rappelEligible = rope.hitNormal
            and Targeting.checkRappelClearance(attachedPosition, rope.hitNormal)
            and Targeting.checkLedgeEdge(attachedPosition, rope.hitNormal,
                                         rope.cameraPos, rope.cameraPitch, surfaceType)
        if beginTether(attachedPosition, rappelEligible) then return end
        abortActiveHook("tether_failed")
        return
    end

    rope.phase = ROPE_PHASE_SELF_PULL
    syncFlowYield()
    -- The shot's upper-body pose becomes full body as the pull starts.
    Anim.onPullStarted(state)
    debugPrint("Hook attached - pulling player to world")
    if not hookToWorldObject(
        attachedPosition,
        rope.hitNormal,
        rope.approachDir,
        rope.playerYaw,
        rope.cameraPos,
        rope.cameraPitch
    ) then
        abortActiveHook("self_pull_failed")
    end
end

-- Second fire press: stop holding and reel in from wherever the rope now is.
local function retractTether()
    local anchor = state.tether.anchor
    if not anchor then return end

    local rope = state.rope
    clearSwingLevitation()
    clearTetherState()

    rope.phase = ROPE_PHASE_SELF_PULL
    setMode(HookshotState.FIRING)
    syncFlowYield()
    ambient.playSoundFile(settings.sounds.fire)
    debugPrint("Tether retracting")

    if not hookToWorldObject(
        anchor,
        rope.hitNormal,
        rope.approachDir,
        rope.playerYaw,
        rope.cameraPos,
        rope.cameraPitch
    ) then
        abortActiveHook("tether_retract_failed")
    end
end

-- ==============================================
-- HOOKSHOT STATE MANAGEMENT
-- ==============================================
local function drawHookshot()
    debugPrint("=== drawHookshot called ===")
    standFlowDownForAction()
    ambient.playSoundFile(settings.sounds.toggle)
    ambient.playSoundFile(settings.sounds.set)

    -- Max Range can be raised in game; SharedRay only ever lengthens its ray.
    if I.SharedRay then I.SharedRay.requestDistance(settings.maxRange()) end
    setMode(HookshotState.DRAWN)
    debugPrint("State changed to DRAWN")
end

local function deactivateHookshotDrawnState()
    debugPrint("=== deactivateHookshotDrawnState called ===")
    Reticle:hide()

    setMode(HookshotState.IDLE)
    debugPrint("State changed to IDLE")
end

-- Another mod holds the player, so drawing or firing would pull or launch a
-- body out of someone else's hold. Asked of each holder directly, then of
-- FLOW's holder registry when it has one (I.Flow.getHolders), which covers any
-- mod that yields FLOW. No pcall: a broken interface raises, and nothing draws
-- or fires, which is the safe direction.
--   Take a Seat (v0.44+): seated, lying, or still getting up; drawn or fired,
--     a seated body leaves its pose with collision off (TaS tickets/0010).
--   Rope Arrow: on a rope. A fire teleports the player off it; even a draw
--     plays hookaim on the torso, and Rope Arrow stops its climb animation
--     for the rest of that climb. holdsPlayer() where it exists, else
--     status().mounted (builds before 2026-12-10).
local function heldByAnother()
    local T = I.TakeASeat
    if T and T.isBusy and T.isBusy() == true then
        return "Get up first"
    end
    local R = I.RopeArrowPlayer_v1
    if R then
        local onRope
        if R.holdsPlayer then
            onRope = R.holdsPlayer() == true
        elseif R.status then
            local s = R.status()
            onRope = type(s) == "table" and s.mounted == true
        end
        if onRope then return "Let go of the rope first" end
    end
    local F = I.Flow
    if F and F.getHolders then
        for name in pairs(F.getHolders()) do
            if name ~= FLOW_OWNER then
                return "You can't use the hookshot now"
            end
        end
    end
    return nil
end

local function fireHookshot()
    debugPrint("=== fireHookshot called ===")
    standFlowDownForAction()

    local heldBy = heldByAnother()
    if heldBy then
        ui.showMessage(heldBy)
        return
    end

    -- Every refusal returns before any sound.
    if not state.targeting.impact then
        ui.showMessage("No target in hookshot range")
        debugPrint("No target - aborting fire")
        return
    end

    local target = state.targeting.impact.hitObject
    local hitPos = state.targeting.impact.hitPos
    local approachDir = state.targeting.cameraV
    local playerYaw = state.targeting.cameraYaw or camera.getYaw()

    -- Re-resolved: the inventory can change while drawn.
    local caps = refreshCapabilities()

    if not caps.glove then
        ui.showMessage("You need to equip a hookshot")
        deactivateHookshotDrawnState()
        return
    end

    if isCarriableItem(target) and not caps.item then
        ui.showMessage("Your hookshot can't draw items to you")
        debugPrint("Item gate locked - aborting fire")
        return
    end

    if isActor(target) and not caps.npc then
        ui.showMessage("Your hookshot can't pull creatures")
        debugPrint("Npc gate locked - aborting fire")
        return
    end

    if not isGrabbable(target) and not caps.grapple then
        ui.showMessage("Your hookshot can't pull you to that")
        debugPrint("Grapple gate locked - aborting fire")
        return
    end

    local pullsTarget = isGrabbable(target)
    local hitNormal = nil
    debugPrint("Target found, isGrabbable =", pullsTarget)

    if not pullsTarget then
        hitNormal = Targeting.probeSurfaceNormal(hitPos, approachDir)
        local surfaceType = orient.classifySurface(hitNormal)
        debugPrint("Surface type:", surfaceType, "Normal:", orient.normalToString(hitNormal))
    end

    -- Delayed firing is for world geometry: a dart planted in a moving actor
    -- is a different feature.
    local delayed = settings.delayedFiring() and not pullsTarget

    local travelStarted = beginHookTravel({
        target = target,
        delayed = delayed,
        hitPosition = hitPos,
        hitNormal = hitNormal,
        approachDir = approachDir,
        surfaceObject = state.targeting.impact and state.targeting.impact.hitObject or nil,
        playerYaw = playerYaw,
        cameraPos = state.targeting.cameraPos,
        cameraPitch = state.targeting.cameraPitch,
        pullsTarget = pullsTarget,
    })
    if not travelStarted then
        ui.showMessage("Hookshot target is no longer available")
        debugPrint("Unable to begin outbound hook travel")
        return
    end

    ambient.playSoundFile(settings.sounds.fire)
    ambient.playSoundFile(settings.sounds.target)

    Reticle:hide()
    setMode(HookshotState.FIRING)
    debugPrint("State changed to FIRING (outbound)")
end

local function trySheathHookshot()
    if state.mode == HookshotState.TETHERED or state.mode == HookshotState.SWINGING then
        breakTether("sheathed")
        return
    end
    if state.mode ~= HookshotState.DRAWN then return end

    ambient.playSoundFile(settings.sounds.toggle)
    deactivateHookshotDrawnState()
end

local function tryActivateHookshot()
    debugPrint("=== tryActivateHookshot called, current mode =", state.mode)

    if state.mode == HookshotState.IDLE then
        local heldBy = heldByAnother()
        if heldBy then
            ui.showMessage(heldBy)
            return
        end
    end

    if state.mode == HookshotState.DRAWN then
        debugPrint("Mode is DRAWN - sheathing hookshot")
        trySheathHookshot()
    elseif state.mode == HookshotState.IDLE then
        local caps = refreshCapabilities()
        if not caps.glove then
            debugPrint("Mode is IDLE - hookshot not equipped, ignoring activation")
            ui.showMessage("You need to equip a hookshot")
            return
        end
        debugPrint("Mode is IDLE - drawing hookshot (grapple =", tostring(caps.grapple),
                   "item =", tostring(caps.item), "npc =", tostring(caps.npc), ")")
        drawHookshot()
    elseif state.mode == HookshotState.TETHERED or state.mode == HookshotState.SWINGING then
        debugPrint("Mode is", state.mode, "- cutting the tether")
        trySheathHookshot()
    elseif state.mode == HookshotState.HANGING then
        debugPrint("Mode is HANGING - cannot use hookshot while hanging")
        ui.showMessage("Release from hang first (Space)")
    elseif state.mode == HookshotState.ITEM_MENU then
        debugPrint("Mode is ITEM_MENU - ignoring activation (menu is open)")
    else
        debugPrint("Mode is", state.mode, "- ignoring activation")
    end
end

-- ==============================================
-- INPUT HANDLERS (Trigger System)
-- ==============================================

input.registerTriggerHandler('HookshotActivate', async:callback(function()
    if gameMenuOpen() then return end
    debugPrint("HookshotActivate trigger FIRED!")
    tryActivateHookshot()
end))

input.registerTriggerHandler('HookshotSheath', async:callback(function()
    if gameMenuOpen() then return end
    debugPrint("HookshotSheath trigger FIRED!")
    trySheathHookshot()
end))

-- Fire on the Attack/Use action; called on change, so once per press.
input.registerActionHandler('Use', async:callback(function(value)
    if not value or gameMenuOpen() then return end

    if state.mode == HookshotState.DRAWN then
        debugPrint("Use (Attack) pressed while DRAWN - firing hookshot")
        fireHookshot()
    elseif state.mode == HookshotState.TETHERED then
        debugPrint("Use (Attack) pressed while TETHERED - reeling in")
        retractTether()
    elseif state.mode == HookshotState.SWINGING then
        debugPrint("Use (Attack) pressed while SWINGING - releasing early")
        releaseSwing()
    end
end))


-- Jump trigger handler for hang release (Space to drop - built-in fallback)
input.registerTriggerHandler('Jump', async:callback(function()
    if state.mode == HookshotState.HANGING and not gameMenuOpen() then
        debugPrint("Jump trigger detected while hanging - setting release flag")
        jumpPressedForRappel = true
    end
end))

-- Activate while hanging: leave a Rope Arrow rope on the anchor.
input.registerTriggerHandler('Activate', async:callback(function()
    if state.mode == HookshotState.HANGING and not gameMenuOpen() then
        leaveRopePressed = true
    end
end))

-- Esc or another menu leaves the item menu's Interface mode without a click.
local function onUiModeChanged(data)
    if state.mode ~= HookshotState.ITEM_MENU then return end
    if data.newMode ~= 'Interface' and hookshotMenu.isOpen() then
        hookshotMenu.cancel()
    end
end

return {
    engineHandlers = {
        onActive = onActive,
        onUpdate = onUpdate,
        onFrame = onFrame,
        onLoad = onLoad,
        onSave = onSave,
    },
    eventHandlers = {
        UiModeChanged = onUiModeChanged,
        RopeArrow_LeaveRopeResult_v1 = onLeaveRopeResult,
    },
}
