-- LuaLS's bundled luassert definitions omit the optional failure-message argument.
---@diagnostic disable: redundant-parameter, need-check-nil, inject-field, missing-fields

-- The health state has to sit in the player's modData to be saved (Server/Runtime: restoreSaved, guardSaved, attach).
-- Lifestyle: Hobbies replaces it with a copy on each of its saves (Server/Lifestyle); vanilla 42.23.0-RC4 drops it on
-- a dedicated server. What the real game and the real Lifestyle do needs the game.

local function deepCopy(value)
    if type(value) ~= "table" then
        return value
    end
    local out = {}
    for k, v in pairs(value) do
        out[k] = deepCopy(v)
    end
    return out
end

local function boot(opts)
    opts = opts or {}
    local FakeGame = require("support/fake_game")
    local game = FakeGame.install({ root = "./" })
    if opts.dedicated then
        _G.isServer = function() return true end
        _G.sendPlayerStat = function() end
        _G.sendServerCommand = function() end
        _G.getOnlinePlayers = function()
            return {
                size = function() return #game.players end,
                get = function(_, i) return game.players[i + 1] end,
            }
        end
    end
    game.mods.LifestyleHobbies = opts.lifestyle == true
    local player = game.addPlayer({})
    if not opts.dedicated then
        require("ExtensiveHealthRedone/Client/Client")
        game.events.OnCreatePlayer.trigger(0, player)
    end
    require("ExtensiveHealthRedone/Server/Main")
    local Runtime = require("ExtensiveHealthRedone/Server/Runtime")
    -- Lifestyle's handler (server/LSservercommands.lua, v0.4.1.0.b), added after ours: the worst order for us.
    game.events.OnClientCommand.Add(function(module, command, target, args)
        if module == "LS" and command == "SavePlayerData" then
            local playerData = target:getModData()
            for k, v in pairs(args[1]) do
                playerData[k] = v
            end
        end
    end)
    game.events.OnGameStart.trigger()
    game.advance(2)
    return game, player, Runtime
end

-- What Lifestyle's client sends: the whole modData, which arrives as a copy.
local function lifestyleSave(game, player, data)
    game.events.OnClientCommand.trigger("LS", "SavePlayerData", player, { deepCopy(data or player:getModData()) })
end

local function tick(game)
    game.events.OnTick.trigger()
end

insulate("saved state beside Lifestyle: Hobbies, single player", function()
    local game, player, Runtime = boot({ lifestyle = true })

    it("says at the start that Lifestyle rewrites the mod data", function()
        assert.is_true(game.logged("Lifestyle: Hobbies is enabled"))
    end)

    it("puts the live state back on the tick after a Lifestyle save", function()
        local live = player.modData.ExtensiveHealthRedone
        assert.is_table(live)
        lifestyleSave(game, player)
        assert.are_not.equal(live, player.modData.ExtensiveHealthRedone)
        tick(game)
        assert.are.equal(live, player.modData.ExtensiveHealthRedone)
        assert.are.equal(live, Runtime.store:get(Runtime.attach(player)))
        assert.is_true(game.logged("Lifestyle: Hobbies replaced the saved health state with a copy"))
    end)

    it("keeps the live state over a stale copy, save after save, and warns only once", function()
        local live = player.modData.ExtensiveHealthRedone
        local stale = deepCopy(player:getModData())
        stale.ExtensiveHealthRedone.probe = "stale"
        for _ = 1, 4 do
            game.advance(60)
            lifestyleSave(game, player, stale)
            assert.equal("stale", player.modData.ExtensiveHealthRedone.probe)
            tick(game)
            assert.are.equal(live, player.modData.ExtensiveHealthRedone)
        end
        local warnings = 0
        for _, line in ipairs(game.printed) do
            if line:find("replaced the saved health state with a copy", 1, true) then
                warnings = warnings + 1
            end
        end
        assert.equal(1, warnings)
    end)

    it("leaves Lifestyle's own keys as its save wrote them", function()
        player.modData.hygieneNeed = 40
        local sent = deepCopy(player:getModData())
        sent.hygieneNeed = 55
        lifestyleSave(game, player, sent)
        tick(game)
        assert.equal(55, player.modData.hygieneNeed)
    end)
end)

insulate("saved state without a known culprit, single player", function()
    local game, player = boot()

    it("says nothing about Lifestyle when it is not enabled", function()
        assert.is_false(game.logged("Lifestyle: Hobbies is enabled"))
    end)

    it("does not poll every tick, and restores a replaced state at the next simulation step", function()
        local live = player.modData.ExtensiveHealthRedone
        player.modData.ExtensiveHealthRedone = deepCopy(live)
        tick(game)
        assert.are_not.equal(live, player.modData.ExtensiveHealthRedone)
        game.advance(1)
        assert.are.equal(live, player.modData.ExtensiveHealthRedone)
        assert.is_true(game.logged("another mod rewrote the player's modData"))
    end)

    it("restores a missing state at the next simulation step", function()
        local live = player.modData.ExtensiveHealthRedone
        player.modData.ExtensiveHealthRedone = nil
        game.advance(1)
        assert.are.equal(live, player.modData.ExtensiveHealthRedone)
        assert.is_true(game.logged("state was missing from the player's modData"))
    end)
end)

insulate("saved state on a multiplayer server", function()
    local game, player = boot({ dedicated = true })

    it("restores a state the game dropped on the very next tick", function()
        local live = player.modData.ExtensiveHealthRedone
        assert.is_table(live)
        player.modData.ExtensiveHealthRedone = nil
        tick(game)
        assert.are.equal(live, player.modData.ExtensiveHealthRedone)
    end)
end)
