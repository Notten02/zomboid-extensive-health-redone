-- LuaLS's bundled luassert definitions omit the optional failure-message argument.
---@diagnostic disable: redundant-parameter
-- The fake vanilla actions passed to complete() are deliberately partial.
---@diagnostic disable: missing-fields
-- Blood and wounds end to end in single-player mode against tests/support/fake_game.lua: body facts in, the stat
-- and body writers out, the transfusion and blood draw commands with real (fake) items (run the way our shared
-- actions' complete() runs them, Actions/Authority; a client can't send them), per-bag consent between two
-- split-screen players, and the vanilla treatment hooks with the stitch quality roll.

insulate("single-player wiring: blood and wounds", function()
    local FakeGame = require("support/fake_game")
    local game = FakeGame.install()

    local Client = require("ExtensiveHealthRedone/Client/Client")
    local Authority = require("ExtensiveHealthRedone/Actions/Authority")
    local doctor = game.addPlayer({})
    local patient = game.addPlayer({ x = 101, y = 100 })
    game.events.OnCreatePlayer.trigger(0, doctor)
    game.events.OnCreatePlayer.trigger(1, patient)
    require("ExtensiveHealthRedone/Server/Main")
    game.events.OnGameStart.trigger()
    game.advance(2)

    local received = {}
    for _, command in ipairs({ "notice", "say", "rejected", "consentAsk", "consentResult" }) do
        received[command] = {}
        Client.on(command, function(args)
            table.insert(received[command], args)
        end)
    end

    local function state(player)
        return player.modData.ExtensiveHealthRedone
    end

    it("bleeds from the body facts, syncs the blood section, and stops under a bandage", function()
        local neck = doctor.body:part("Neck")
        neck.flags.bleeding, neck.flags.deep, neck.health = true, true, 60
        game.advance(5)
        local volume = state(doctor).blood.volume
        assert.is_true(volume < 5000)
        assert.equal(volume, Client.section(doctor, "blood").volume)
        neck.flags.bandaged = true
        game.advance(3)
        assert.equal(volume, state(doctor).blood.volume)
        neck.flags = {}
        neck.health = 100
    end)

    it("transfuses a compatible bag with an IV kit, both used up", function()
        state(doctor).blood.volume = 3000
        local bag = doctor.inventory:add("ExtensiveHealth.BloodBagOPos", { food = true })
        doctor.inventory:add("ExtensiveHealth.IVKit", { uses = 1 })
        Client.send(doctor, "blood.transfuse", { bag = bag.id })
        assert.equal("action_only", received.rejected[#received.rejected].code)
        assert.equal(3000, state(doctor).blood.volume)
        assert.is_true(Authority.run(doctor, "blood.transfuse", { bag = bag.id }))
        assert.near(3500, state(doctor).blood.volume, 1)
        assert.equal(0, doctor.inventory:count("ExtensiveHealth.BloodBagOPos"))
        assert.equal(0, doctor.inventory:count("ExtensiveHealth.IVKit"))
    end)

    it("refuses without an IV kit and keeps the bag", function()
        local bag = doctor.inventory:add("ExtensiveHealth.SalineBag")
        Authority.run(doctor, "blood.transfuse", { bag = bag.id })
        assert.equal("UI_EHR_MedAction_RequiresIVKit", received.notice[#received.notice].key)
        assert.equal(1, doctor.inventory:count("ExtensiveHealth.SalineBag"))
    end)

    it("draws blood into a fresh bag of the donor's own type", function()
        state(doctor).blood.volume = 5000
        local empty = doctor.inventory:add("ExtensiveHealth.EmptyBloodBag")
        Client.send(doctor, "blood.draw", { bag = empty.id })
        assert.equal("action_only", received.rejected[#received.rejected].code)
        assert.equal(1, doctor.inventory:count("ExtensiveHealth.EmptyBloodBag"))
        Authority.run(doctor, "blood.draw", { bag = empty.id })
        assert.near(4500, state(doctor).blood.volume, 1)
        assert.equal(0, doctor.inventory:count("ExtensiveHealth.EmptyBloodBag"))
        local filled = doctor.inventory:getFirstEvalRecurse(function(item)
            return item:getFullType() == "ExtensiveHealth.BloodBagAPos"
        end)
        assert.truthy(filled)
        assert.equal("A+", filled.modData.EHR_DonorBloodType)
        assert.is_false(filled.modData.EHR_BloodSpoilage.stale)
    end)

    it("doesn't spoil a bag in a freezer, also before it is fully frozen, until it has thawed", function()
        local BloodBag = require("ExtensiveHealthRedone/Game/BloodBag")
        local bag = doctor.inventory:add("ExtensiveHealth.BloodBagOPos", { food = true })
        local function spoilage() return bag.modData.EHR_BloodSpoilage end
        game.advance(20)
        local warm = spoilage().warmElapsed
        assert.is_true(warm < 0.5)
        -- Three hours in the freezer: 75 %, not frozen by vanilla's own flag.
        bag.freezing, bag.freezingTime = true, 0
        assert.is_true(BloodBag.isPreserved(bag))
        game.advance(180)
        assert.equal(warm, spoilage().warmElapsed)
        -- Taken out half frozen: still paused while it thaws, then the timer runs on.
        bag.freezing, bag.freezingTime = false, 75
        game.advance(60)
        assert.equal(warm, spoilage().warmElapsed)
        assert.is_false(spoilage().stale)
        bag.freezingTime = 0
        assert.is_false(BloodBag.isPreserved(bag))
        game.advance(130)
        assert.is_true(spoilage().rotten)
        doctor.inventory:Remove(bag)
    end)

    it("sends clients every check of a paused bag and the first one after it", function()
        local Items = require("ExtensiveHealthRedone/Server/Items")
        local bag = doctor.inventory:add("ExtensiveHealth.BloodBagOPos", { food = true })
        local isServer, syncItemModData = _G.isServer, _G.syncItemModData
        local sent = 0
        _G.isServer = function() return true end
        _G.syncItemModData = function() sent = sent + 1 end
        local counts = {}
        for i, freezingTime in ipairs({ 0, 0, 75, 40, 0, 0 }) do
            bag.freezingTime = freezingTime
            Items.spoilage(doctor, bag)
            counts[i] = sent
        end
        _G.isServer, _G.syncItemModData = isServer, syncItemModData
        doctor.inventory:Remove(bag)
        assert.same({ 1, 1, 2, 3, 4, 4 }, counts)
    end)

    it("needs the patient's consent for that one bag to transfuse another player", function()
        state(patient).blood.volume = 3000
        local bag = doctor.inventory:add("ExtensiveHealth.BloodBagONeg", { food = true })
        local other = doctor.inventory:add("ExtensiveHealth.BloodBagONeg", { food = true })
        doctor.inventory:add("ExtensiveHealth.HomemadeIVKit", { uses = 1 })
        Authority.run(doctor, "blood.transfuse", { bag = bag.id, target = "sp:1" })
        assert.equal("no_consent", received.rejected[#received.rejected].code)

        -- A transfusion ask names the bag; without one it goes nowhere.
        local asks = #received.consentAsk
        Client.send(doctor, "consent.ask", { target = "sp:1", purpose = "transfuse" })
        assert.equal(asks, #received.consentAsk)
        Client.send(doctor, "consent.ask", { target = "sp:1", purpose = "transfuse", item = bag.id })
        local ask = received.consentAsk[#received.consentAsk]
        assert.equal("sp:1", ask.owner)
        assert.equal("sp:0", ask.from)
        assert.equal(bag.id, ask.item)
        assert.equal("ExtensiveHealth.BloodBagONeg", ask.itemType)
        Client.send(patient, "consent.answer", { from = ask.from, purpose = "transfuse", item = ask.item,
            accepted = true })
        assert.is_true(received.consentResult[#received.consentResult].accepted)

        -- The yes covers that bag, not another of the same type.
        Authority.run(doctor, "blood.transfuse", { bag = other.id, target = "sp:1" })
        assert.equal("no_consent", received.rejected[#received.rejected].code)
        assert.is_true(Authority.run(doctor, "blood.transfuse", { bag = bag.id, target = "sp:1" }))
        assert.near(3500, state(patient).blood.volume, 1)
        assert.equal(0, doctor.inventory:count("ExtensiveHealth.HomemadeIVKit"))
        -- A yes is good for one attempt, a failed one included (here: no IV kit left).
        game.realMs = game.realMs + 10000    -- past the ask rate limit (3 per 10 s)
        Client.send(doctor, "consent.ask", { target = "sp:1", purpose = "transfuse", item = other.id })
        ask = received.consentAsk[#received.consentAsk]
        Client.send(patient, "consent.answer", { from = ask.from, purpose = "transfuse", item = ask.item,
            accepted = true })
        assert.is_true(Authority.run(doctor, "blood.transfuse", { bag = other.id, target = "sp:1" }))
        assert.equal("UI_EHR_MedAction_RequiresIVKit", received.notice[#received.notice].key)
        doctor.inventory:add("ExtensiveHealth.HomemadeIVKit", { uses = 1 })
        assert.is_false(Authority.run(doctor, "blood.transfuse", { bag = other.id, target = "sp:1" }))
        assert.equal("no_consent", received.rejected[#received.rejected].code)
        doctor.inventory:Remove(other)
    end)

    it("starts an incubation from a vanilla infected wound, and the vanilla disinfect action stops it", function()
        local hand = doctor.body:part("Hand_L")
        hand.flags.cut, hand.infected = true, true
        game.advance(2)
        assert.equal("incubating", state(doctor).wounds.parts.Hand_L.phase)
        assert.equal(true, ISDisinfect.complete({ otherPlayer = doctor, bodyPart = hand }))
        assert.is_nil(state(doctor).wounds.parts.Hand_L)
        assert.is_false(hand.infected)
        hand.flags = {}
    end)

    it("treats another mod's alcoholic bandage on the vanilla Health tab like our own, and a plain one not at all", function()
        local hand = doctor.body:part("Hand_L")
        hand.flags.cut, hand.infected = true, true
        game.advance(2)
        assert.equal("incubating", state(doctor).wounds.parts.Hand_L.phase)
        local plain = doctor.inventory:add("OtherMod.PlainBandage", { alcoholic = false })
        assert.equal(true, ISApplyBandage.complete({ otherPlayer = doctor, bodyPart = hand, item = plain, doIt = true }))
        assert.equal("incubating", state(doctor).wounds.parts.Hand_L.phase)
        local strong = doctor.inventory:add("OtherMod.StrongBandage", { alcoholic = true })
        assert.equal(true, ISApplyBandage.complete({ otherPlayer = doctor, bodyPart = hand, item = strong, doIt = true }))
        assert.is_nil(state(doctor).wounds.parts.Hand_L)
        hand.flags, hand.infected = {}, false
    end)

    it("starts treating infected wounds when vanilla antibiotics are eaten", function()
        state(doctor).wounds.parts.Hand_R = { phase = "infected", stage = 2, left = 1000 }
        local pill = doctor.inventory:add("Base.Antibiotics")
        ISEatFoodAction.complete({ character = doctor, item = pill })
        local rec = state(doctor).meds.treating["woundInfection:Hand_R"]
        assert.near(1 / 12, rec.pending[1].left, 1e-9)
        state(doctor).wounds.parts.Hand_R = nil
        state(doctor).meds.treating["woundInfection:Hand_R"] = nil
        state(doctor).meds.doses.Antibiotics = nil
    end)

    it("refuses food on the server while tetanus locks the jaw, but not drinks", function()
        state(doctor).conditions.active.tetanus = {
            stage = 2, left = 1e6, duration = 1e6, extra = 0, severity = 1, data = { lockjaw = true },
        }
        local food = { character = doctor, item = doctor.inventory:add("Base.Apple", { hunger = -0.1 }) }
        local drink = { character = doctor, item = doctor.inventory:add("Base.WaterBottle", { hunger = 0 }) }
        assert.is_false(ISEatFoodAction.complete(food))
        assert.is_nil(food.eaten)
        assert.is_true(ISEatFoodAction.complete(drink))
        state(doctor).conditions.active.tetanus = nil
    end)

    describe("stitching", function()
        -- A deep wound on the part, nothing else.
        local function setup(player, partName)
            local part = player.body:part(partName)
            part.flags, part.additionalPain, part.infected = { deep = true }, 0, false
            return part
        end

        local function cleanUp(player, part)
            state(player).conditions.active.cellulitis = nil
            state(player).wounds.parts[part.name] = nil
            part.flags, part.additionalPain, part.infected = {}, 0, false
        end

        it("rolls the stitch quality from the doctor's First Aid when the vanilla stitch completes", function()
            local arm = setup(doctor, "ForeArm_L")
            doctor.firstAid = 0
            game.float = 0.1                             -- poor at First Aid 0, and every roll after it succeeds
            ISStitch.complete({ character = doctor, otherPlayer = doctor, bodyPart = arm, doIt = true })
            game.float = nil
            assert.equal("ForeArm_L", state(doctor).conditions.active.cellulitis.source)
            assert.equal(12, arm.additionalPain)
            assert.is_true(arm.infected)
            cleanUp(doctor, arm)

            arm = setup(doctor, "ForeArm_L")
            doctor.firstAid = 10
            game.float = 0.1                             -- stable at First Aid 10: nothing happens
            ISStitch.complete({ character = doctor, otherPlayer = doctor, bodyPart = arm, doIt = true })
            game.float = nil
            doctor.firstAid = 0
            assert.equal(0, arm.additionalPain)
            assert.is_nil(state(doctor).conditions.active.cellulitis)
            cleanUp(doctor, arm)
        end)

        it("rolls for a stitch on another player with the doctor's First Aid", function()
            local arm = setup(patient, "ForeArm_R")
            doctor.firstAid, patient.firstAid = 10, 0
            arm.additionalPain = 10
            game.float = 0.99                            -- excellent: -5 pain
            ISStitch.complete({ character = doctor, otherPlayer = patient, bodyPart = arm, doIt = true })
            game.float = nil
            doctor.firstAid, patient.firstAid = 0, 0
            assert.equal(5, arm.additionalPain)
            cleanUp(patient, arm)
        end)

        it("rolls nothing for glass in the wound, a removed stitch or a wound already stitched", function()
            game.float = 0.0
            local arm = setup(doctor, "ForeArm_L")
            arm.flags.glass = true
            ISStitch.complete({ character = doctor, otherPlayer = doctor, bodyPart = arm, doIt = true })
            arm.flags = { deep = true, stitched = true }
            ISStitch.complete({ character = doctor, otherPlayer = doctor, bodyPart = arm, doIt = true })
            ISStitch.complete({ character = doctor, otherPlayer = doctor, bodyPart = arm, doIt = false })
            game.float = nil
            assert.equal(0, arm.additionalPain)
            assert.is_nil(state(doctor).conditions.active.cellulitis)
            cleanUp(doctor, arm)
        end)

        it("shows one consent prompt per doctor at a time, and none for a while after a no", function()
            game.realMs = game.realMs + 11000
            local asks = #received.consentAsk
            Client.send(doctor, "consent.ask", { target = "sp:1", purpose = "exam" })
            Client.send(doctor, "consent.ask", { target = "sp:1", purpose = "exam" })
            assert.equal(asks + 1, #received.consentAsk)
            Client.send(patient, "consent.answer", { from = "sp:0", purpose = "exam", accepted = false })
            game.realMs = game.realMs + 11000
            Client.send(doctor, "consent.ask", { target = "sp:1", purpose = "exam" })
            assert.equal(asks + 1, #received.consentAsk)
            game.realMs = game.realMs + 20000            -- past the 30 s cooldown
            Client.send(doctor, "consent.ask", { target = "sp:1", purpose = "exam" })
            assert.equal(asks + 2, #received.consentAsk)
            Client.send(patient, "consent.answer", { from = "sp:0", purpose = "exam", accepted = false })
            game.realMs = game.realMs + 31000
        end)
    end)

    it("caps body part healing while the character is hungry", function()
        local leg = doctor.body:part("UpperLeg_R")
        leg.health = 50
        doctor.stats.HUNGER = 80
        game.advance(2)
        leg.health = 60                      -- vanilla heals
        game.advance(1)
        assert.equal(50, leg.health)
        assert.is_true(Client.section(doctor, "body").healing.blocked)
        doctor.stats.HUNGER = 0
        game.advance(1)
        leg.health = 60
        game.advance(1)
        assert.equal(60, leg.health)
        assert.is_false(Client.section(doctor, "body").healing.blocked)
    end)

    it("dies when the blood runs out", function()
        state(doctor).blood.volume = 100
        game.advance(2)
        assert.is_true(doctor.dead)
    end)
end)
