---@omw-context local
-- Magic effects this mod added to the player, kept by owner and effect, so
-- every add has exactly one matching remove and a load can undo what a save
-- carried (design 6.2 of the 2026-12-10 Rope Arrow doc). Each mod keeps its
-- own copy at its own path; nothing here is shared at run time.
--
--   acquire(owner, effect, amount)  own exactly `amount` (changes by the difference)
--   release(owner, effect)          give back what owner holds (every effect if nil)
--   owned(owner, effect)            the amount held, 0 if none
--   onSave() / onLoad(saved)        { [owner] = { [effect] = amount } }
--
-- A save carries the modified magnitudes with the actor, so onLoad takes them
-- back onto the books; the caller then releases whatever it does not resume.

local types = require('openmw.types')
local self = require('openmw.self')

local Owned = {}

local held = {}

local function modify(effect, amount)
    types.Actor.activeEffects(self):modify(amount, effect)
end

function Owned.acquire(owner, effect, amount)
    local byOwner = held[owner]
    local current = byOwner and byOwner[effect] or 0
    if amount == current then return end
    modify(effect, amount - current)
    if amount == 0 then
        byOwner[effect] = nil
        if next(byOwner) == nil then held[owner] = nil end
    else
        if not byOwner then byOwner = {}; held[owner] = byOwner end
        byOwner[effect] = amount
    end
end

function Owned.release(owner, effect)
    local byOwner = held[owner]
    if not byOwner then return end
    if effect ~= nil then
        Owned.acquire(owner, effect, 0)
        return
    end
    local effects = {}
    for e in pairs(byOwner) do effects[#effects + 1] = e end
    for _, e in ipairs(effects) do Owned.acquire(owner, e, 0) end
end

function Owned.owned(owner, effect)
    local byOwner = held[owner]
    return byOwner and byOwner[effect] or 0
end

function Owned.onSave()
    local copy = {}
    for owner, byOwner in pairs(held) do
        copy[owner] = {}
        for effect, amount in pairs(byOwner) do copy[owner][effect] = amount end
    end
    return copy
end

-- The amounts are already on the actor (the save carried them): book them
-- without modifying again.
function Owned.onLoad(saved)
    held = {}
    if type(saved) ~= 'table' then return end
    for owner, byOwner in pairs(saved) do
        if type(byOwner) == 'table' then
            for effect, amount in pairs(byOwner) do
                if type(amount) == 'number' and amount ~= 0 then
                    held[owner] = held[owner] or {}
                    held[owner][effect] = amount
                end
            end
        end
    end
end

return Owned
