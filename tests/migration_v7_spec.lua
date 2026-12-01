-- LuaLS's bundled luassert definitions omit the optional failure-message argument.
---@diagnostic disable: redundant-parameter
-- Schema 6 -> 7 (Core/Migrations/V7): version 6 saves with cure courses per drug load as treatments per illness,
-- keeping what the course had done, and odd data never breaks the load.
local Schema = require("ExtensiveHealthRedone/Core/Schema")
local V7 = require("ExtensiveHealthRedone/Core/Migrations/V7")
local Provider = require("ExtensiveHealthRedone/Medication/Provider")
local System = require("ExtensiveHealthRedone/Medication/System")
local Engine = require("ExtensiveHealthRedone/Conditions/Engine")
local Infection = require("ExtensiveHealthRedone/Wounds/Infection")
local defs = require("ExtensiveHealthRedone/Conditions/Registry")
local Sim = require("support/sim")

local function deepCopy(value)
    if type(value) ~= "table" then
        return value
    end
    local copy = {}
    for k, v in pairs(value) do
        copy[k] = deepCopy(v)
    end
    return copy
end

-- A version 6 state: no treating table, the given courses and doses, conditions and wound parts.
local function v6(opts)
    local s = Schema.new({ int = function(lo) return lo end })
    s.version = 6
    s.meds.treating = nil
    s.meds.courses = opts.courses or {}
    s.meds.doses = opts.doses or {}
    for id, stage in pairs(opts.conditions or {}) do
        s.conditions.active[id] = { stage = stage, left = 1e6, len = {}, duration = 0, extra = 0, severity = 1,
            data = {} }
    end
    for part, e in pairs(opts.parts or {}) do
        s.wounds.parts[part] = e
    end
    return s
end

local function load(s)
    local ok, err = Schema.upgrade(s)
    assert.is_true(ok, err)
    Schema.fillDefaults(s)
    assert.equal(7, s.version)
    return s
end

local function minutes(h)
    return h * 60
end

-- Runs the medication, conditions and wound infections on a loaded state, a minute at a time.
local function simulate(s, mins)
    local p = Sim.context({ state = s })
    p.facts.norm = { THIRST = 0.2 }
    for _ = 1, mins do
        Sim.step(p)
        p.treatment = Provider.new(p.state)
        System.update(p, 1, defs)
        Engine.step(p, defs, 1)
        Infection.update(p, 1, defs)
    end
    return p
end

describe("schema 6 -> 7: cure courses become treatments", function()
    it("keeps a mid-course Prescription course's work and the doses taken but not yet worked off", function()
        local s = load(v6({
            conditions = { pneumonia = 3 },
            courses = { PrescriptionAntibiotics = { count = 3, elapsed = minutes(20), cured = {} } },
            doses = { PrescriptionAntibiotics = { since = minutes(4) } },
        }))
        local rec = s.meds.treating.pneumonia
        assert.near(20 / 72, rec.progress, 1e-9)                    -- worked off: 20 of 72 h
        assert.equal(1, #rec.pending)
        assert.near(3 / 9 - 20 / 72, rec.pending[1].left, 1e-9)    -- taken, still to work off
        assert.equal("PrescriptionAntibiotics", rec.last)
        assert.is_nil(s.meds.courses.PrescriptionAntibiotics)
        assert.equal(minutes(4), s.meds.doses.PrescriptionAntibiotics.since)   -- the dose clock goes on
    end)

    it("cures a fully dosed course exactly when version 6 would have", function()
        local s = load(v6({
            conditions = { sepsis = 4 },
            courses = { BroadSpectrumAntibiotics = { count = 6, elapsed = minutes(41), cured = {} } },
            doses = { BroadSpectrumAntibiotics = { since = minutes(1) } },
        }))
        local p = simulate(s, minutes(31) - 1)                      -- 72 h cure, 41 h in
        assert.truthy(s.conditions.active.sepsis)
        assert.is_true(p.treatment:curing("sepsis"))
        simulate(s, 3)
        assert.is_nil(s.conditions.active.sepsis)
    end)

    it("still takes a dose that speeds up the converted course's slow remainder, then cures within its window", function()
        -- From a real save: 3 of 6 ointment doses, the rest of a stage-1 wound's need pending over the old cure time.
        local s = load(v6({
            parts = { UpperArm_R = { phase = "infected", stage = 1, left = 636 } },
            courses = { AntibioticOintment = { count = 3, elapsed = minutes(14), cured = {} } },
            doses = { AntibioticOintment = { since = minutes(13) } },
        }))
        local Doses = require("ExtensiveHealthRedone/Medication/Doses")
        local Data = require("ExtensiveHealthRedone/Medication/Data")
        local p = simulate(s, 1)
        local ointment = Data.byId.AntibioticOintment
        local rec = s.meds.treating["woundInfection:UpperArm_R"]
        assert.is_true(rec.progress + require("ExtensiveHealthRedone/Medication/Treatment").pendingSum(rec) >= rec.need)
        assert.is_nil(Doses.refusal(s, ointment))           -- a 12 h dose works faster than the 58 h remainder
        assert.equal("taken", Doses.take(p, defs, ointment).result)
        assert.equal("UI_EHR_Med_AlreadyWorking", Doses.refusal(s, ointment))   -- now nothing more would help
        simulate(s, minutes(12))
        assert.is_nil(s.wounds.parts.UpperArm_R)
    end)

    it("treats every infected wound part, not the incubating ones", function()
        local s = load(v6({
            parts = {
                Hand_L = { phase = "infected", stage = 2, left = 600 },
                Foot_R = { phase = "infected", stage = 3, left = 600 },
                Neck = { phase = "incubating", left = 300, immune = 50, rolled = false },
            },
            courses = { IVAntibiotics = { count = 1, elapsed = 600, cured = {} } },
        }))
        assert.near(600 / 2160, s.meds.treating["woundInfection:Hand_L"].progress, 1e-9)
        assert.near(600 / 2160, s.meds.treating["woundInfection:Foot_R"].progress, 1e-9)
        assert.is_nil(s.meds.treating["woundInfection:Neck"])
    end)

    it("merges two courses on one illness without counting twice, and skips what a course already cured", function()
        local s = load(v6({
            conditions = { common_cold = 3, sepsis = 4 },
            courses = {
                ColdFluTablets = { count = 2, elapsed = 300, cured = {} },
                AntiviralCapsules = { count = 1, elapsed = 60, cured = {} },
                PlantBasedAntibiotics = { count = 6, elapsed = minutes(50), cured = { sepsis = true } },
            },
        }))
        local rec = s.meds.treating.common_cold
        assert.near(300 / minutes(28), rec.progress, 1e-9)           -- the better of the two
        assert.equal(2, #rec.pending)
        assert.is_nil(s.meds.treating.sepsis)
        assert.same({}, s.meds.courses)
    end)

    it("drops a course whose illness has ended, and leaves supplements and unknown drugs alone", function()
        local state = v6({
            courses = {
                Antidepressants = { count = 5, elapsed = minutes(50), cured = {} },
                AddonIron = { count = 1, elapsed = 10 },
                SomeRemovedAddonDrug = { count = 2, elapsed = 100, cured = {} },
            },
        })
        V7.migrate(state, function(id)
            if id == "AddonIron" then
                return { id = id, doses = 3, interval = 24, course = true }
            end
            return nil
        end)
        assert.same({}, state.meds.treating)
        assert.is_nil(state.meds.courses.Antidepressants)
        assert.same({ count = 1, elapsed = 10 }, state.meds.courses.AddonIron)
        assert.same({ count = 2, elapsed = 100, cured = {} }, state.meds.courses.SomeRemovedAddonDrug)
    end)

    it("never fails on odd data", function()
        local odd = {
            v6({ courses = 5 }),
            v6({ conditions = { pneumonia = 2 },
                courses = { PrescriptionAntibiotics = { count = "x", elapsed = "y" } } }),     -- no cured table
            v6({ conditions = { pneumonia = 2 }, courses = { PrescriptionAntibiotics = 7 } }),
            v6({ conditions = { pneumonia = 2 },
                courses = { PrescriptionAntibiotics = { count = 1 / 0, elapsed = 0 / 0, cured = 3 } } }),
            v6({ courses = { [1] = { count = 1 } } }),
        }
        for i, s in ipairs(odd) do
            assert.has_no.errors(function() load(s) end, "state " .. i)
            assert.equal("table", type(s.meds.treating), "state " .. i)
        end
        local noConditions = v6({ courses = { IVAntibiotics = { count = 1, elapsed = 0, cured = {} } } })
        noConditions.conditions = nil
        noConditions.wounds = 3
        assert.has_no.errors(function() V7.migrate(noConditions) end)
        local noMeds = v6({})
        noMeds.meds = nil
        assert.has_no.errors(function() load(noMeds) end)
        assert.same({}, noMeds.meds.treating)
        assert.has_no.errors(function() V7.migrate(nil) end)
    end)

    it("changes nothing when run a second time", function()
        local s = v6({
            conditions = { pneumonia = 3, common_cold = 2 },
            parts = { Hand_L = { phase = "infected", stage = 1, left = 600 } },
            courses = {
                PrescriptionAntibiotics = { count = 3, elapsed = minutes(20), cured = {} },
                ColdFluTablets = { count = 2, elapsed = 300, cured = {} },
            },
        })
        V7.migrate(s)
        local once = deepCopy(s)
        V7.migrate(s)
        assert.same(once, s)
    end)

    it("keeps its own copy of version 6's numbers, so rebalancing can't change it", function()
        assert.same({ doses = 6, interval = 8, cures = { cellulitis = 72, dysentery = 72, gangrene = 72, pneumonia = 72,
            sepsis = 72, woundInfection = 72 } }, V7.SNAPSHOT.BroadSpectrumAntibiotics)
        assert.equal(28, V7.SNAPSHOT.ColdFluTablets.cures.common_cold)
    end)

    it("loads and runs a busy version 6 save without errors", function()
        local s = load(v6({
            conditions = { pneumonia = 3, common_cold = 2, insomnia = 2 },
            parts = { Hand_L = { phase = "infected", stage = 1, left = 600 } },
            courses = {
                PrescriptionAntibiotics = { count = 3, elapsed = minutes(20), cured = {} },
                ColdFluTablets = { count = 8, elapsed = minutes(27), cured = {} },
                DualOrexinReceptor = { count = 2, elapsed = minutes(13), cured = {} },
            },
            doses = { PrescriptionAntibiotics = { since = 30 }, ColdFluTablets = { since = 240 },
                DualOrexinReceptor = { since = 60 } },
        }))
        assert.has_no.errors(function() simulate(s, minutes(2)) end)
        assert.is_nil(s.conditions.active.common_cold)               -- its fully dosed course was 1 h from the cure
    end)
end)
