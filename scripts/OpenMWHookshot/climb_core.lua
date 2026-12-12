---@omw-context none
-- climb_core.lua: one rope-climbing core for the suite (design 6.4 of
-- ropearrow-fixes-perf-shared-design-2026-12-10). Native traversal: the actor
-- levitates and is steered with its own controls along a path, so the engine's
-- collision moves it; nothing is teleported. The pure functions are Rope
-- Arrow's (shared/climbing.lua), lifted unchanged.
--
-- Each mod keeps its own copy at its own path (Rope Arrow:
-- scripts/RopeArrow/shared/climb_core.lua, Hookshot:
-- scripts/OpenMWHookshot/climb_core.lua). It requires nothing: no shared file,
-- no version race. Keep the copies identical.
--
-- Pure functions:
--   levitationSpeed, nativeControlMagnitude, traversalFacingTurn,
--   nativeTraversalControls
-- One traversal frame without side effects (Rope Arrow's driveNativeTraversal
-- minus its writes):
--   traversalFrame(yaw, pitch, direction, facing, magnitude, travelSign, steering, tolerance)
-- A climber for simple paths:
--   Climb.new{ path = fn(s) -> point, tangent; length; speeds = { up, down };
--              tolerance; blocked = fn(position, travel, s) -> reason|nil (optional);
--              forwardOnly (optional) }
--   forwardOnly: always travel forward, facing up to climb and down to
--   descend. For a climb whose speed comes from a forward root-motion clip:
--   the engine turns root motion toward the movement animation's direction,
--   so walking backward would carry a forward clip up, not down.
--   climb:step(dt, input, actor) -> { controls, arclength, blocked, aligned, moving }
--     input  { vertical = -1..1 }   (+1 climbs toward s = 0)
--     actor  { position, yaw, pitch, nativeSpeed, facing (horizontal, optional) }
--   The caller writes the controls, and owns the camera and the hold.
-- Engine read, given the modules (so the core stays engine-free):
--   Core.readNativeSpeed(types, core, actor, raceWeight)

local Core = {}

-- Rope Arrow's constants.lua values (2026-12-11).
local C = {
    CLIMB_ENGINE_LOOKAHEAD = 24,
    CLIMB_ENGINE_ALIGNMENT_TOLERANCE = 0.1,
    CLIMB_VERTICAL_LEAN = 0.25,
    CLIMB_VERTICAL_SPAN = 96,
    CLIMB_VERTICAL_SUSTAINED_LEAN = 0.04,
    CLIMB_VERTICAL_SIDE_ERROR = 6,
    CLIMB_TRAVERSAL_PITCH_MARGIN = 0.002,
    MAX_ABS_COORDINATE = 1000000000000,
}
Core.constants = C

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

local function copyPoint(value)
    if (type(value) ~= "table" and type(value) ~= "userdata")
        or not finiteNumber(value.x) or not finiteNumber(value.y) or not finiteNumber(value.z)
        or math.abs(value.x) > C.MAX_ABS_COORDINATE
        or math.abs(value.y) > C.MAX_ABS_COORDINATE
        or math.abs(value.z) > C.MAX_ABS_COORDINATE
    then
        return nil
    end
    return { x = value.x, y = value.y, z = value.z }
end
Core.copyPoint = copyPoint

-- OpenMW 0.51 Npc::getMaxSpeed, before input/turn/strafe factors. Reading
-- getCurrentSpeed alone cannot supply this value: it includes last frame's
-- input and is zero at rest. Keep the formula independent of the engine for
-- coverage of Speed, existing Levitate effects, encumbrance and changed GMSTs.
function Core.levitationSpeed(speed, levitate, encumbrance, capacity,
                                  minimum, maximum, encumbered_effect)
    if not finiteNumber(speed) or not finiteNumber(levitate)
        or levitate <= 0 or not finiteNumber(encumbrance)
        or not finiteNumber(capacity) or capacity <= 0
        or not finiteNumber(minimum) or not finiteNumber(maximum)
        or not finiteNumber(encumbered_effect)
    then
        return nil, "invalid_native_speed"
    end
    local normalized_encumbrance = math.max(0, encumbrance) / capacity
    if normalized_encumbrance > 1 then
        return 0
    end
    local result = (minimum + 0.01 * (speed + levitate) * (maximum - minimum))
        * (1 - encumbered_effect * normalized_encumbrance)
    if not finiteNumber(result) then
        return nil, "invalid_native_speed"
    end
    return math.max(0, result)
end

function Core.nativeControlMagnitude(value, native_speed, speed_limit,
                                         maximum_input)
    if not finiteNumber(value) or not finiteNumber(native_speed)
        or native_speed < 0 or not finiteNumber(speed_limit) or speed_limit <= 0
        or not finiteNumber(maximum_input) or maximum_input <= 0
        or maximum_input > 1
    then
        return nil, "invalid_native_control"
    end
    if native_speed == 0 then
        return 0
    end
    return clamp(value, -1, 1) * math.min(maximum_input, speed_limit / native_speed)
end

-- One traversal frame's facing correction. facing_error is the wrapped angle
-- from the actor's yaw to the rope, in radians. Inside the tolerance nothing
-- turns. Beyond it the facing is clamped to the tolerance edge and the actor
-- keeps moving. A rope in the actor's rear half-plane (an error of pi/2 or
-- more) turns fully, and the second result asks the caller to hold.
function Core.traversalFacingTurn(facing_error, tolerance)
    if not finiteNumber(facing_error) or math.abs(facing_error) > math.pi
        or not finiteNumber(tolerance) or tolerance < 0
    then
        return nil, "invalid_facing"
    end
    if math.abs(facing_error) >= math.pi / 2 then return facing_error, true end
    if facing_error > tolerance then return facing_error - tolerance, false end
    if facing_error < -tolerance then return facing_error + tolerance, false end
    return 0, false
end

-- Resolve a world-space travel vector into native flight controls while yaw
-- faces the rope. Forward/backward is pitched; strafe remains horizontal.
-- travel_sign is +1 for ascent and -1 for descent. It selects the same upward
-- pitch on reversal when the forward projection is numerically zero.
--
-- Optional steering holds the pitch side near a vertical route. There the
-- forward projection is small and its sign follows rope kinks. With yaw facing
-- the rope, each sign change swaps forward-and-look-up for backward-and-look-
-- down: a half-turn of pitch, and OpenMW 0.51 picks WalkForward or WalkBack from
-- that sign (character.cpp, vec.y() >= 0). The owner's straight-span retest
-- showed the restarts. Near vertical the held side therefore keeps its pitch,
-- and the forward projection steers toward the body target instead:
-- steering.correction is the horizontal vector from the actor to it. A
-- component the held side cannot produce is dropped. The side changes when the
-- route leans beyond CLIMB_VERTICAL_LEAN, when steering.route (the rope ahead
-- over CLIMB_VERTICAL_SPAN) leans against it beyond
-- CLIMB_VERTICAL_SUSTAINED_LEAN, or when the drift it cannot correct reaches
-- CLIMB_VERTICAL_SIDE_ERROR. steering.pitchSide is +1 to look up and -1 to look
-- down; the result returns the side used. Callers start at +1: a kink's lean is
-- noise, and looking up keeps climbing forward and descending backward.
function Core.nativeTraversalControls(direction, facing, magnitude, travel_sign, steering)
    direction, facing = copyPoint(direction), copyPoint(facing)
    if direction == nil or facing == nil or not finiteNumber(magnitude)
        or magnitude <= 0 or magnitude > 1
        or (travel_sign ~= 1 and travel_sign ~= -1)
    then
        return nil, "invalid_native_traversal"
    end
    local length = math.sqrt(direction.x^2 + direction.y^2 + direction.z^2)
    local facing_length = math.sqrt(facing.x^2 + facing.y^2)
    if not finiteNumber(length) or length <= 1e-6
        or not finiteNumber(facing_length) or facing_length <= 1e-6
    then
        return nil, "invalid_native_traversal"
    end
    local fx, fy = facing.x / facing_length, facing.y / facing_length
    local x, y, z = direction.x / length, direction.y / length, direction.z / length
    local forward = x * fx + y * fy
    local side = x * fy - y * fx
    -- Roundoff near a vertical/sideways route must not alternate pitch between
    -- its two poles. The omitted component is at most one millionth of travel.
    if math.abs(forward) <= 1e-6 and math.abs(z) > 1e-6 then forward = 0 end
    local pitch_side
    if steering ~= nil then
        pitch_side = steering.pitchSide
        local correction = copyPoint(steering.correction)
        local route = steering.route and copyPoint(steering.route)
        if (pitch_side ~= 1 and pitch_side ~= -1) or correction == nil
            or (steering.route ~= nil and route == nil)
        then
            return nil, "invalid_native_traversal"
        end
        if math.abs(forward) > C.CLIMB_VERTICAL_LEAN * math.sqrt(forward^2 + z^2) then
            pitch_side = (forward > 0 and 1 or -1) * travel_sign
        else
            local held = pitch_side * travel_sign
            if route ~= nil then
                local route_length = math.sqrt(route.x^2 + route.y^2 + route.z^2)
                if route_length > 1e-6
                    and (route.x * fx + route.y * fy) / route_length * held
                        < -C.CLIMB_VERTICAL_SUSTAINED_LEAN
                then
                    pitch_side, held = -pitch_side, -held
                end
            end
            local drift = correction.x * fx + correction.y * fy
            local steered = forward + drift / C.CLIMB_ENGINE_LOOKAHEAD
            if steered * held >= 0 then
                forward = steered
            elseif drift * held < -C.CLIMB_VERTICAL_SIDE_ERROR then
                pitch_side, forward = -pitch_side, steered
            else
                forward = 0
            end
            -- Steering never commands more than the requested speed.
            local steered_length = math.sqrt(forward^2 + side^2 + z^2)
            if steered_length > 1 then
                forward, side, z = forward / steered_length, side / steered_length, z / steered_length
            end
        end
    end
    local sign = forward < 0 and -1 or forward > 0 and 1
        or (pitch_side or 1) * travel_sign
    local pitched = math.sqrt(forward^2 + z^2)
    local pitch_limit = math.pi / 2 - C.CLIMB_TRAVERSAL_PITCH_MARGIN
    return {
        yaw = math.atan2(fx, fy),
        pitch = pitched > 1e-12
            and clamp(-math.atan2(z * sign, math.abs(forward)), -pitch_limit, pitch_limit) or 0,
        movement = magnitude * sign * pitched,
        sideMovement = magnitude * side,
        pitchSide = pitch_side,
    }
end

local function shortestAngle(value)
    while value > math.pi do value = value - 2 * math.pi end
    while value < -math.pi do value = value + 2 * math.pi end
    return value
end
Core.shortestAngle = shortestAngle

-- One frame of native traversal: Rope Arrow's driveNativeTraversal, without
-- its writes or counters. yaw and pitch are the actor's; direction is the
-- world-space travel; facing the horizontal direction the actor should face.
-- The walk animation's root motion sways the actor a few units either side of
-- its path, which alone swings the facing error past the tolerance; while
-- moving, the facing is clamped to the tolerance edge and travel resolved in
-- that basis (OpenMW applies the rotation before it queues the movement).
-- Only a facing behind the actor turns fully, in place. A large pitch change
-- settles before signed movement is applied: an engine frame using the old
-- pitch can reverse vertical travel.
-- Returns nil on bad input, else { yawChange, pitchChange, movement,
-- sideMovement, aligned, inverted, pitchSide, facingError }.
function Core.traversalFrame(yaw, pitch, direction, facing, magnitude, travel_sign, steering, tolerance)
    facing = copyPoint(facing)
    local facing_length = facing and math.sqrt(facing.x * facing.x + facing.y * facing.y)
    if facing == nil or not finiteNumber(facing_length) or facing_length <= 1e-6
        or not finiteNumber(yaw) or not finiteNumber(pitch)
    then
        return nil
    end
    tolerance = tolerance or C.CLIMB_ENGINE_ALIGNMENT_TOLERANCE
    local facing_error = shortestAngle(math.atan2(facing.x, facing.y) - yaw)
    local yaw_change, inverted = Core.traversalFacingTurn(facing_error, tolerance)
    if yaw_change == nil then return nil end
    local basis = yaw + yaw_change
    local controls = Core.nativeTraversalControls(direction,
        { x = math.sin(basis), y = math.cos(basis), z = 0 }, magnitude, travel_sign, steering)
    if controls == nil then return nil end
    local pitch_change = controls.pitch - pitch
    local aligned = not inverted and math.abs(pitch_change) <= tolerance
    return {
        yawChange = yaw_change,
        pitchChange = pitch_change,
        movement = aligned and controls.movement or 0,
        sideMovement = aligned and controls.sideMovement or 0,
        aligned = aligned,
        inverted = inverted,
        pitchSide = controls.pitchSide,
        facingError = facing_error,
    }
end

-- The actor's native flight speed this frame (Npc::getMaxSpeed with Levitate,
-- before input factors), as Rope Arrow reads it, times scale and race weight
-- (raceWeight 1 when race speed is normalised). nil when a read fails.
function Core.readNativeSpeed(types, core, actor, raceWeight)
    local A = types.Actor
    local lev = A.activeEffects(actor):getEffect(core.magic.EFFECT_TYPE.Levitate)
    local result = Core.levitationSpeed(
        A.stats.attributes.speed(actor).modified,
        lev and lev.magnitude or 0,
        A.getEncumbrance(actor),
        A.getCapacity(actor),
        core.getGMST("fMinFlySpeed"),
        core.getGMST("fMaxFlySpeed"),
        core.getGMST("fEncumberedMoveEffect"))
    if result == nil then return nil end
    if types.NPC and types.NPC.objectIsInstance(actor) and types.NPC.isWerewolf(actor) then
        local multiplier = core.getGMST("fWereWolfRunMult")
        if not finiteNumber(multiplier) then return nil end
        result = result * math.max(1, multiplier)
    end
    local scale = actor.scale
    if not finiteNumber(scale) or scale < 0 then return nil end
    return result * scale * (raceWeight or 1)
end

-- ==============================================
-- Climb: a climber for paths the caller can sample
-- ==============================================
local Climb = {}
Climb.__index = Climb
Core.Climb = Climb

-- path(s) gives the body target at arclength s (0 = top) and the unit tangent
-- toward larger s (down the rope). length bounds s.
function Climb.new(options)
    assert(type(options) == "table" and type(options.path) == "function", "Climb.new needs a path")
    assert(finiteNumber(options.length) and options.length >= 0, "Climb.new needs a length")
    local speeds = options.speeds or {}
    return setmetatable({
        path = options.path,
        length = options.length,
        up = speeds.up or 150,
        down = speeds.down or speeds.up or 150,
        minS = options.minS or 0,
        tolerance = options.tolerance or C.CLIMB_ENGINE_ALIGNMENT_TOLERANCE,
        blocked = options.blocked,
        forwardOnly = options.forwardOnly == true,
        pitchSide = 1,
        arclength = nil,
    }, Climb)
end

function Climb:setLength(length)
    if finiteNumber(length) and length >= 0 then self.length = length end
end

-- The arclength nearest the position: for a straight path, the projection.
-- Searches around the last value so a kinked path cannot jump branches.
function Climb:locate(position)
    local p = copyPoint(position)
    if p == nil then return self.arclength end
    local s = self.arclength or 0
    for _ = 1, 3 do
        local point, tangent = self.path(s)
        point, tangent = copyPoint(point), copyPoint(tangent)
        if point == nil or tangent == nil then break end
        local ds = (p.x - point.x) * tangent.x + (p.y - point.y) * tangent.y + (p.z - point.z) * tangent.z
        s = clamp(s + ds, self.minS, self.length)
        if math.abs(ds) < 0.01 then break end
    end
    self.arclength = s
    return s
end

local HOLD = { yawChange = 0, pitchChange = 0, movement = 0, sideMovement = 0, jump = false }

-- One frame. Never moves past either end, nor into a blocked stretch. The
-- controls hold the actor still (zero movement) when it is not moving; the
-- facing is still turned so a later move starts aligned.
function Climb:step(dt, input, actor)
    local s = self:locate(actor.position)
    local vertical = input and input.vertical or 0
    if not finiteNumber(vertical) then vertical = 0 end
    vertical = clamp(vertical, -1, 1)
    local point, tangent = self.path(s)
    point, tangent = copyPoint(point), copyPoint(tangent)
    local position = copyPoint(actor.position)
    if s == nil or point == nil or tangent == nil or position == nil then
        return { controls = HOLD, arclength = s, blocked = "invalid", aligned = false, moving = false }
    end
    -- Travel along the path: up is toward s = 0, against the tangent.
    local travel_sign = vertical > 0 and 1 or -1
    if self.forwardOnly and vertical ~= 0 then
        -- movement = pitchSide * travel_sign * ...: positive, i.e. forward.
        self.pitchSide = travel_sign
    end
    local blocked
    if vertical > 0 and s <= self.minS + 0.5 then blocked = "top"
    elseif vertical < 0 and s >= self.length - 0.5 then blocked = "bottom" end
    local direction = { x = -tangent.x * travel_sign, y = -tangent.y * travel_sign, z = -tangent.z * travel_sign }
    if vertical ~= 0 and blocked == nil and self.blocked then
        blocked = self.blocked(position, direction, s)
    end
    local moving = vertical ~= 0 and blocked == nil
    -- Steering toward the path's point (horizontal), and the facing: the
    -- caller's, else toward the path point, else the current yaw.
    local correction = { x = point.x - position.x, y = point.y - position.y, z = 0 }
    -- Capped just under CLIMB_VERTICAL_SIDE_ERROR: the correction still
    -- steers onto the path, but an offset can never flip the pitch side,
    -- which costs a half-turn of pitch (frames standing still) mid-climb.
    local offset = math.sqrt(correction.x * correction.x + correction.y * correction.y)
    local limit = C.CLIMB_VERTICAL_SIDE_ERROR * 0.9
    if offset > limit then
        correction.x, correction.y = correction.x * limit / offset, correction.y * limit / offset
    end
    local facing = actor.facing and copyPoint(actor.facing)
        or { x = math.sin(actor.yaw), y = math.cos(actor.yaw), z = 0 }
    local magnitude = 1
    if moving then
        local limit = vertical > 0 and self.up or self.down
        magnitude = Core.nativeControlMagnitude(math.abs(vertical), actor.nativeSpeed or 0, limit, 1)
        if magnitude == nil or magnitude <= 0 then moving = false; magnitude = 1 end
    end
    local frame = Core.traversalFrame(actor.yaw, actor.pitch, direction, facing,
        magnitude, travel_sign, { pitchSide = self.pitchSide, correction = correction }, self.tolerance)
    if frame == nil then
        return { controls = HOLD, arclength = s, blocked = blocked or "invalid", aligned = false, moving = false }
    end
    self.pitchSide = frame.pitchSide or self.pitchSide
    local controls = {
        yawChange = frame.yawChange,
        pitchChange = frame.pitchChange,
        movement = moving and frame.movement or 0,
        sideMovement = moving and frame.sideMovement or 0,
        jump = false,
    }
    return { controls = controls, arclength = s, blocked = blocked, aligned = frame.aligned,
        moving = moving and frame.aligned }
end

return Core
