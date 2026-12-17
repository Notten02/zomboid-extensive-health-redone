---@diagnostic disable: undefined-global
-- E2E test (dev only): Lifestyle: Hobbies beside us on a dedicated server (Server/Lifestyle, Runtime.restoreSaved).
-- Lifestyle's client uploads the whole player modData ("LS" / "SavePlayerData") and its server handler writes every
-- key back as a copy. Steps:
--   1. after the join: our state is attached and sits in the player's modData;
--   2. Lifestyle's own saves are counted as they arrive, with whether the client's copy held our key;
--   3. the worst case: the client puts a stale table under our key and saves the way Lifestyle does. Lifestyle's
--      handler writes it over our state, and we must put the live table back;
--   4. the marker written into the live state in step 1 is still there, so a reconnect or restart keeps the state
--      (the bench operator can restart the server and look for "marker kept" on the next run).
-- Needs one client (admin). Results are [PZE2E] log lines; the server log must also hold our warning
-- "Lifestyle: Hobbies replaced the saved health state with a copy".
if not isServer() then return end
require "PZE2E/PZE2E"
local Runtime = require "ExtensiveHealthRedone/Server/Runtime"
local Schema = require "ExtensiveHealthRedone/Core/Schema"

local saves = 0            -- LS / SavePlayerData commands seen
local withOurKey = 0       -- of those, how many carried a table under our key

Events.OnClientCommand.Add(function(module, command, _, args)
    if module == "LS" and command == "SavePlayerData" then
        saves = saves + 1
        local data = type(args) == "table" and args[1] or nil
        if type(data) == "table" and data[Schema.ROOT_KEY] ~= nil then
            withOurKey = withOurKey + 1
        end
    end
end)

-- The state the server simulates. Read from the store by key: Runtime.attach would put it back in the modData itself
-- and hide what is being checked.
local function live(ctx)
    return Runtime.store:get(ctx.state.key)
end

local function saved(player)
    return player:getModData()[Schema.ROOT_KEY]
end

PZE2E.test("Lifestyle's modData save leaves our health state in place", {
    function(ctx)
        local mods = getActivatedMods()
        PZE2E.check(mods:contains("LifestyleHobbies") or mods:contains("\\LifestyleHobbies"),
            "Lifestyle: Hobbies is enabled on the server")
        ctx.state.key = ctx.state.key or Runtime.attach(ctx.player)
        local state = ctx.state.key and live(ctx)
        if not state then return "wait" end
        PZE2E.check(saved(ctx.player) == state, "the attached state sits in the player's modData")
        -- Survives a restart when the state is saved: an earlier run's marker is reported, then counted up.
        local runs = tonumber(state.meta.e2eLifestyleRuns) or 0
        PZE2E.log("marker kept from earlier runs: %d", runs)
        state.meta.e2eLifestyleRuns = runs + 1
        ctx.state.runs = runs + 1
    end,
    function(ctx)
        -- Lifestyle saves by itself in the first game minutes of a fresh character (LSEveryMinute) and on its timer.
        if saves == 0 then return "wait" end
        PZE2E.log("Lifestyle saves seen: %d, with our key in the client's copy: %d", saves, withOurKey)
        PZE2E.check(saved(ctx.player) == live(ctx), "our state is the live table after Lifestyle's own save")
        ctx.state.before = saves
        PZE2E.ask(ctx.player, "ehrLifestyleStaleSave", {}, "sent")
    end,
    function(ctx)
        if not ctx.answers.sent or saves <= ctx.state.before then return "wait" end
        PZE2E.check(ctx.answers.sent.sent == true, "the client saved a stale copy of our key the way Lifestyle does")
        local state = live(ctx)
        PZE2E.check(saved(ctx.player) == state, "the live table is back in the modData after the stale save")
        PZE2E.check(saved(ctx.player).e2eStale == nil, "the stale copy is gone")
        PZE2E.check(state.meta.e2eLifestyleRuns == ctx.state.runs, "the live state kept this run's marker")
        PZE2E.log("Lifestyle saves seen: %d, with our key in the client's copy: %d", saves, withOurKey)
    end,
}, { startAfter = 3, every = 2, maxWaits = 60 })
