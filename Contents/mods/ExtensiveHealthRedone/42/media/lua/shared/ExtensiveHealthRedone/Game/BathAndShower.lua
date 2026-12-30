-- Take a Bath and Shower (Workshop 3592172476, mod id TakeABathAndShowerNew): whether a player is in warm water right
-- now. A bath or shower soaks the character completely, which the cold meter and trench foot would otherwise read as
-- cold and wet. Never errors; without the mod every answer is false.
--
-- The mod marks a bathing player with modData.tabas_IsBathing, and its public API (TABAS_API.Benefits.add) reports the
-- water temperature once per game minute on the authority. That report starts about two game minutes into the bath, and
-- never comes for a tub of cold water. So a bath without a report counts as warm for UNKNOWN_HOURS, then as cold.

local Env = require "ExtensiveHealthRedone/Game/Env"

local log = Env.logger("BathAndShower")

local BathAndShower = {}

BathAndShower.MOD_ID = "TakeABathAndShowerNew"
BathAndShower.WARM_C = 35               -- the mod's own limit for offering a hot shower
BathAndShower.UNKNOWN_HOURS = 5 / 60
BathAndShower.STALE_HOURS = 5 / 60      -- a report older than this is from before (the tub drained, the driver ended)

local baths = setmetatable({}, { __mode = "k" })    -- [player] = { since, waterC, at } in world age hours

local function now()
    return getGameTime():getWorldAgeHours()
end

local function bathOf(player)
    local bath = baths[player]
    if not bath then
        bath = { since = now() }
        baths[player] = bath
    end
    return bath
end

-- The mod's report (its API's callback arguments).
function BathAndShower.report(player, _, _, waterC)
    if player and type(waterC) == "number" then
        local bath = bathOf(player)
        bath.waterC, bath.at = waterC, now()
    end
end

-- Registers with the mod's API. Authority side, once.
function BathAndShower.install()
    local mods = getActivatedMods()
    if not (mods:contains(BathAndShower.MOD_ID) or mods:contains("\\" .. BathAndShower.MOD_ID)) then
        return false
    end
    local ok, api = pcall(require, "TABAS_API")
    local benefits = ok and type(api) == "table" and api.Benefits or nil
    if type(benefits) ~= "table" or type(benefits.add) ~= "function" then
        log:warn("Take a Bath and Shower has no benefits API: hot water counts as cold and wet after a few minutes")
        return false
    end
    benefits.add("ExtensiveHealthRedone", BathAndShower.report)
    log:info("Take a Bath and Shower found: warm water doesn't count as cold and wet")
    return true
end

function BathAndShower.inWarmWater(player)
    if not player:getModData().tabas_IsBathing then
        baths[player] = nil
        return false
    end
    local bath = bathOf(player)
    if bath.waterC and now() - bath.at <= BathAndShower.STALE_HOURS then
        return bath.waterC >= BathAndShower.WARM_C
    end
    return not bath.waterC and now() - bath.since <= BathAndShower.UNKNOWN_HOURS
end

return BathAndShower
