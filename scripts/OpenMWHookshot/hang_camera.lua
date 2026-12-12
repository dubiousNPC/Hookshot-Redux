---@omw-context local
-- The view while hanging. The rappel moves the player by native traversal
-- (climb_core.lua): the actor is pitched almost straight up or down and walks
-- along that facing, and the native camera would follow that pitch. So, as
-- Rope Arrow does while climbing, the camera goes Static and orbits the
-- player: the mouse (or the right stick) turns the view, not the actor, and
-- the view backs off walls. On the way out the actor is turned to face where
-- the view looked, then the camera mode the player had comes back (Rope
-- Arrow's camera handback, design 6.6).
--
--   begin()            take the camera (once)
--   update(dt)         one frame while held
--   release()          start the handback: returns the controls to write this
--                      frame (yawChange, pitchChange); the mode comes back on
--                      the next update() or finish()
--   finish()           give the camera back now
--   isActive(), savedMode()

local camera = require('openmw.camera')
local input = require('openmw.input')
local nearby = require('openmw.nearby')
local util = require('openmw.util')
local self = require('openmw.self')

local Cam = {}

local FOCUS_HEIGHT = 100        -- above the feet: about the chest
local DISTANCE = 220            -- orbit distance
local MIN_DISTANCE = 30
local COLLISION_SKIN = 12
local MIN_PITCH, MAX_PITCH = -1.2, 1.2
local MOUSE_SENSITIVITY = 0.0035   -- radians per mouse unit
local STICK_SPEED = 2.5            -- radians per second at full deflection
local RECOVERY_RATE = 6            -- 1/s: how fast the view comes back out from a wall
local CAMERA_COLLISION = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.Door
    + nearby.COLLISION_TYPE.HeightMap

local state = {
    active = false,
    mode = nil,          -- the mode to give back
    viewYaw = 0,
    viewPitch = 0,
    distance = DISTANCE,
    handback = false,
}

local function wrap(a)
    while a > math.pi do a = a - 2 * math.pi end
    while a < -math.pi do a = a + 2 * math.pi end
    return a
end

-- Where the view looks; OpenMW's pitch is positive looking down.
local function lookDirection()
    local cp = math.cos(state.viewPitch)
    return util.vector3(math.sin(state.viewYaw) * cp, math.cos(state.viewYaw) * cp, -math.sin(state.viewPitch))
end

local function stick(axisName)
    local axes = input.CONTROLLER_AXIS
    if not (axes and axes[axisName] and input.getAxisValue) then return 0 end
    local v = input.getAxisValue(axes[axisName])
    if type(v) ~= 'number' or math.abs(v) < 0.15 then return 0 end
    return v
end

local function place(dt)
    local focus = self.position + util.vector3(0, 0, FOCUS_HEIGHT)
    local back = lookDirection() * -1
    local want = focus + back * DISTANCE
    local hit = nearby.castRay(focus, want, { collisionType = CAMERA_COLLISION, ignore = self })
    local desired = DISTANCE
    if hit.hit and hit.hitPos then
        desired = math.max(MIN_DISTANCE, (hit.hitPos - focus):length() - COLLISION_SKIN)
    end
    if desired <= state.distance or dt <= 0 then
        state.distance = desired
    else
        state.distance = state.distance + (desired - state.distance) * (1 - math.exp(-RECOVERY_RATE * dt))
    end
    camera.setStaticPosition(focus + back * state.distance)
    camera.setYaw(state.viewYaw)
    camera.setPitch(state.viewPitch)
end

function Cam.isActive() return state.active end
function Cam.savedMode() return state.active and state.mode or nil end

function Cam.begin()
    if state.active then return end
    state.mode = camera.getMode()
    state.viewYaw = camera.getYaw() + camera.getExtraYaw()
    state.viewPitch = math.max(MIN_PITCH, math.min(MAX_PITCH, camera.getPitch() + camera.getExtraPitch()))
    state.distance = DISTANCE
    state.handback = false
    camera.setMode(camera.MODE.Static, true)
    state.active = true
    place(0)
end

function Cam.update(dt)
    if not state.active then return end
    if state.handback then
        -- The frame of the release (its update runs after the release in the
        -- same onUpdate) keeps the Static view; the engine applies the turn
        -- with that frame, and the mode switches on the next.
        if state.handbackSeen then Cam.finish() else state.handbackSeen = true end
        return
    end
    local mx = input.getMouseMoveX and input.getMouseMoveX() or 0
    local my = input.getMouseMoveY and input.getMouseMoveY() or 0
    state.viewYaw = wrap(state.viewYaw + mx * MOUSE_SENSITIVITY + stick('RightX') * STICK_SPEED * dt)
    state.viewPitch = math.max(MIN_PITCH, math.min(MAX_PITCH,
        state.viewPitch + my * MOUSE_SENSITIVITY + stick('RightY') * STICK_SPEED * dt))
    place(dt)
end

-- The actor turns to the view this frame; the native camera takes over on
-- the next, when the actor's angles already agree with it, so nothing snaps.
function Cam.release(actorYaw, actorPitch)
    if not state.active or state.handback then return nil end
    state.handback = true
    state.handbackSeen = false
    return {
        yawChange = wrap(state.viewYaw - actorYaw),
        pitchChange = state.viewPitch - actorPitch,
    }
end

function Cam.finish()
    if not state.active then return end
    state.active = false
    state.handback = false
    camera.setMode(state.mode or camera.MODE.ThirdPerson, true)
    state.mode = nil
end

return Cam
