-- Stitch quality: a finished stitch of a deep wound rolls a quality band from the doctor's First Aid, and the server
-- (Server/Health) applies what a stitch of that band does. A rough or poor stitch rolls cellulitis, a poor one can
-- infect the wound, and immunity modifies the cellulitis chance. A great stitch doesn't clear infections.

local Data = require("ExtensiveHealthRedone/Data/Wounds").stitch
local Engine = require "ExtensiveHealthRedone/Conditions/Engine"
local Chance = require "ExtensiveHealthRedone/Core/Chance"
local Risk = require "ExtensiveHealthRedone/Conditions/Risk"

local Stitch = {}

-- The chance of each band at a First Aid level (0-10): Data/Wounds BANDS, linear between level 0 and level 10.
-- "stable" takes what the others leave.
function Stitch.bandChances(firstAid)
    local t = math.max(0, math.min(1, (firstAid or 0) / 10))
    local chances = {}
    local rest = 1
    for _, band in ipairs({ "excellent", "rough", "poor" }) do
        local range = Data.BANDS[band]
        chances[band] = range[1] + (range[2] - range[1]) * t
        rest = rest - chances[band]
    end
    chances.stable = rest
    return chances
end

-- "excellent", "stable", "rough" or "poor". A low roll is a bad stitch.
function Stitch.rollBand(rng, firstAid)
    local chances = Stitch.bandChances(firstAid)
    local r = rng.float()
    for _, band in ipairs({ "poor", "rough", "stable" }) do
        if r < chances[band] then
            return band
        end
        r = r - chances[band]
    end
    return "excellent"
end

-- Immunity modifies the chance (Conditions/Risk).
function Stitch.cellulitisChance(p)
    return Risk.chance(p, "cellulitis", Data.CELLULITIS_CHANCE)
end

local function rollCellulitis(p, defs, part)
    if Chance.roll(p.rng, Stitch.cellulitisChance(p)) then
        return Engine.contract(p, defs, "cellulitis", { source = part }) ~= nil
    end
    return false
end

-- A finished stitch of a quality band on the patient p. wasInfected: the part's vanilla infection before vanilla's
-- own roll. Returns { band, cellulitis = bool, infected = bool }.
function Stitch.applyBand(p, defs, part, band, wasInfected)
    local result = { band = band, cellulitis = false, infected = false }
    if band == "excellent" then
        p.body:addPain(part, "stitch", Data.PAIN.great)
    elseif band == "rough" then
        p.body:addPain(part, "stitch", Data.PAIN.rough)
        result.cellulitis = rollCellulitis(p, defs, part)
    elseif band == "poor" then
        p.body:addPain(part, "stitch", Data.PAIN.poor)
        if not wasInfected and Chance.roll(p.rng, Data.VERY_POOR_INFECTION) then
            p.body:infect(part, "stitch")
            result.infected = true
        end
        result.cellulitis = rollCellulitis(p, defs, part)
    end
    return result
end

return Stitch
