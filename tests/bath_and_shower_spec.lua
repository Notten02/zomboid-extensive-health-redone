-- Take a Bath and Shower (Game/BathAndShower): warm water from its flag and its API's reports.
insulate("bath and shower", function()
    local hours, mods, added = 0, {}, {}
    local player, BathAndShower, saved

    setup(function()
        saved = { _G.getGameTime, _G.getActivatedMods }
        _G.getGameTime = function() return { getWorldAgeHours = function() return hours end } end
        _G.getActivatedMods = function() return { contains = function(_, id) return mods[id] == true end } end
        package.loaded["ExtensiveHealthRedone/Game/BathAndShower"] = nil
        BathAndShower = require("ExtensiveHealthRedone/Game/BathAndShower")
    end)

    teardown(function()
        _G.getGameTime, _G.getActivatedMods = saved[1], saved[2]
        package.loaded.TABAS_API = nil
        package.loaded["ExtensiveHealthRedone/Game/BathAndShower"] = nil
    end)

    before_each(function()
        hours = 100
        local data = { tabas_IsBathing = true }
        player = { getModData = function() return data end }
    end)

    it("registers with the mod's API only when the mod is on", function()
        package.loaded.TABAS_API = { Benefits = { add = function(id, fn) added[id] = fn end } }
        assert.is_false(BathAndShower.install())
        assert.is_nil(next(added))
        mods.TakeABathAndShowerNew = true
        assert.is_true(BathAndShower.install())
        assert.equal(BathAndShower.report, added.ExtensiveHealthRedone)
    end)

    it("goes by the reported water temperature", function()
        BathAndShower.report(player, "SHOWER", nil, 40)
        assert.is_true(BathAndShower.inWarmWater(player))
        BathAndShower.report(player, "SHOWER", nil, 22)
        assert.is_false(BathAndShower.inWarmWater(player))
    end)

    it("counts an unreported bath as warm for a few minutes only", function()
        assert.is_true(BathAndShower.inWarmWater(player))
        hours = hours + 4 / 60
        assert.is_true(BathAndShower.inWarmWater(player))
        hours = hours + 2 / 60
        assert.is_false(BathAndShower.inWarmWater(player))
    end)

    it("drops a stale report, and forgets the bath when it ends", function()
        BathAndShower.report(player, "BATH", nil, 40)
        hours = hours + 6 / 60
        assert.is_false(BathAndShower.inWarmWater(player))
        player:getModData().tabas_IsBathing = nil
        assert.is_false(BathAndShower.inWarmWater(player))
        player:getModData().tabas_IsBathing = true
        assert.is_true(BathAndShower.inWarmWater(player))
    end)
end)
