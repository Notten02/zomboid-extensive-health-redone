-- LuaLS's bundled luassert definitions omit the optional failure-message argument.
---@diagnostic disable: redundant-parameter
-- state.meds.overdose is false or a record; the tests read it after an overdose.
---@diagnostic disable: undefined-field
-- Treatment (Medication/Treatment): the illness keeps the score, so different drugs add up, a milder stage needs less,
-- the stage steps down quietly as the treatment comes in, and it lapses and drains when the doses stop. Also the shared
-- dose clock of one drug category (Medication/Doses).
local Data = require("ExtensiveHealthRedone/Medication/Data")
local Doses = require("ExtensiveHealthRedone/Medication/Doses")
local Provider = require("ExtensiveHealthRedone/Medication/Provider")
local System = require("ExtensiveHealthRedone/Medication/System")
local Treatment = require("ExtensiveHealthRedone/Medication/Treatment")
local Engine = require("ExtensiveHealthRedone/Conditions/Engine")
local Infection = require("ExtensiveHealthRedone/Wounds/Infection")
local defs = require("ExtensiveHealthRedone/Conditions/Registry")
local Sim = require("support/sim")

local PRESCRIPTION = "ExtensiveHealth.PrescriptionAntibiotics"     -- 9 doses, 8 h, overdose list
local BROAD = "ExtensiveHealth.BroadSpectrumAntibiotics"            -- 6 doses, 12 h, overdose list
local PLANT = "ExtensiveHealth.PlantBasedAntibiotics"               -- 6 doses, 12 h, potency 0.6, overdose list
local IV = "ExtensiveHealth.IVAntibiotics"                          -- one dose over 36 h
local OINTMENT = "ExtensiveHealth.AntibioticOintment"               -- a cream: not on the dose clock
local VANILLA = "Base.Antibiotics"

local function med(fullType)
    return assert(Data.byType[fullType], fullType)
end

local function context()
    local p = Sim.context()
    p.treatment = Provider.new(p.state)
    p.facts.norm = { THIRST = 0.2 }
    return p
end

-- Medication, then the conditions and wound infections, one minute at a time.
local function step(p, minutes)
    for _ = 1, minutes or 1 do
        Sim.step(p)
        p.treatment = Provider.new(p.state)
        System.update(p, 1, defs)
        Engine.step(p, defs, 1)
        Infection.update(p, 1, defs)
    end
end

local function infect(p, id, stage)
    p.state.conditions.active[id] = { stage = stage, left = 1e6, len = {}, duration = 0, extra = 0, severity = 1,
        data = {} }
end

local function take(p, fullType, opts)
    return Doses.take(p, defs, med(fullType), opts)
end

-- Takes `count` doses of a drug, one every `hours`.
local function course(p, fullType, count, hours)
    for i = 1, count do
        assert.equal("taken", take(p, fullType).result, fullType .. " dose " .. i)
        step(p, hours * 60)
    end
end

describe("treatment", function()
    it("carries one drug's work over to another: a Plant-Based start finished with Prescription pills", function()
        local p = context()
        infect(p, "cellulitis", 4)
        course(p, PLANT, 3, 12)                        -- 3 x 1/6 at potency 0.6 = 0.3 of a cure, over 36 h
        local rec = p.state.meds.treating.cellulitis
        assert.near(0.3, rec.progress, 1e-6)
        course(p, PRESCRIPTION, 6, 8)                  -- 6/9 more: 0.97, not yet
        assert.truthy(p.state.conditions.active.cellulitis)
        assert.equal("taken", take(p, PRESCRIPTION).result)
        -- 0.3 + 7/9 is past a whole cure: an eighth pill would do nothing.
        assert.equal("UI_EHR_Med_AlreadyWorking", Doses.refusal(p.state, med(PRESCRIPTION)))
        step(p, 3 * 60)
        assert.is_nil(p.state.conditions.active.cellulitis)
        assert.is_true(Sim.said(p, "UI_EHR_Med_CourseCured"))
    end)

    it("needs less for a milder stage: a stage-1 wound with 3 Prescription pills, a stage-3 one with 9", function()
        local p = context()
        Infection.start(p, "Hand_L", 1)
        Infection.start(p, "Foot_R", 3)
        course(p, PRESCRIPTION, 3, 8)
        step(p, 1)
        assert.is_nil(p.state.wounds.parts.Hand_L)
        assert.truthy(p.state.wounds.parts.Foot_R)
        assert.near(1 / 3, p.state.meds.treating["woundInfection:Foot_R"].progress, 1e-9)
        assert.same({ "cure", "woundInfection" }, p.xps[#p.xps])
    end)

    it("holds the stage for the first quarter, then steps it down quietly: no stage lines, no complications", function()
        local p = context()
        infect(p, "common_cold", 4)                    -- stage 4 of an untreated cold can turn into pneumonia
        local tablets = "ExtensiveHealth.ColdFluTablets"
        local stages = {}
        for _ = 1, 8 do
            take(p, tablets)
            step(p, 4 * 60 - 1)
            local c = p.state.conditions.active.common_cold
            stages[#stages + 1] = c and c.stage or 0
            step(p, 1)
        end
        -- Stage 4 for the first quarter of the course, then down one stage at a time, to 1 before the cure.
        assert.same({ 4, 4, 4, 3, 3, 2, 1, 1 }, stages)
        assert.is_nil(p.state.conditions.active.common_cold)
        assert.is_nil(p.state.conditions.active.pneumonia)
        assert.is_true(Sim.said(p, "UI_EHR_Med_Improving"))
        for _, key in ipairs(p.said) do
            assert.is_nil(key:find("^UI_EHR_Weather_CommonColdStage"), key)
        end
    end)

    it("never cures faster for two drugs at once: the extra dose only queues", function()
        local p = context()
        infect(p, "common_cold", 4)
        take(p, "ExtensiveHealth.ColdFluTablets")      -- 1/8 over 4 h
        take(p, "ExtensiveHealth.CommonColdTea")       -- 0.6/8 over 4 h, a different category: no dose clock
        step(p, 4 * 60)
        local rec = p.state.meds.treating.common_cold
        assert.near(1 / 8, rec.progress, 1e-6)
        step(p, 4 * 60)
        assert.near(1 / 8 + 0.6 / 8, rec.progress, 1e-6)
    end)

    it("lapses after its grace, letting the illness worsen again and raising what it needs", function()
        local p = context()
        Infection.start(p, "Hand_L", 2)
        p.state.wounds.parts.Hand_L.left = 8 * 60
        course(p, PRESCRIPTION, 3, 8)                  -- 1/3 of a cure; stage 2 needs 2/3. Then 24 h of grace
        step(p, 24 * 60 - 2)
        assert.is_true(p.treatment:curing("woundInfection", "Hand_L"))
        assert.equal(2, p.state.wounds.parts.Hand_L.stage)
        step(p, 3)
        assert.is_false(p.treatment:curing("woundInfection", "Hand_L"))
        -- Held, its timer stood still: the stage's last 8 h run once the treatment lapsed.
        step(p, 8 * 60 + 1)
        assert.equal(3, p.state.wounds.parts.Hand_L.stage)
        local rec = p.state.meds.treating["woundInfection:Hand_L"]
        assert.equal(1, rec.need)
        assert.near(1 / 3 - 8 / 48, rec.progress, 0.01)    -- a whole cure drains in 48 h
    end)

    it("treats each wound part on its own, and medicine already in the body works on an infection that starts", function()
        local p = context()
        take(p, IV, { ctx = { supplies = { ivKit = true } } })
        step(p, 60)
        Infection.start(p, "Hand_L", 1)               -- 1/3 of a cure: 12 h of the IV's 36
        Infection.start(p, "Foot_L", 3)
        step(p, 1)
        assert.is_true(p.treatment:curing("woundInfection", "Hand_L"))
        step(p, 12 * 60)
        assert.is_nil(p.state.wounds.parts.Hand_L)
        assert.truthy(p.state.wounds.parts.Foot_L)
    end)

    it("works off half as fast while activated charcoal is active", function()
        local p = context()
        infect(p, "pneumonia", 4)
        take(p, PRESCRIPTION)
        take(p, "ExtensiveHealth.ActivatedCharcoal")   -- active 4 h
        step(p, 4 * 60)
        local rec = p.state.meds.treating.pneumonia
        assert.near(1 / 9 / 2 / 2, rec.progress, 1e-3)   -- half of 4 of its 8 h, at half speed
    end)

    it("makes a weak drug take more: a whole Plant-Based bottle is 0.6 of a cure", function()
        local p = context()
        infect(p, "sepsis", 4)
        course(p, PLANT, 6, 12)
        local rec = p.state.meds.treating.sepsis
        assert.near(0.6, rec.progress, 1e-6)
        assert.truthy(p.state.conditions.active.sepsis)
        assert.equal(3, p.state.conditions.active.sepsis.stage)   -- eased a stage, far from cured
    end)

    it("shows how much of the needed treatment is in", function()
        local p = context()
        Infection.start(p, "Hand_L", 3)
        Infection.start(p, "Hand_R", 1)
        p.state.meds.treating["woundInfection:Hand_L"] = { progress = 0.5, need = 1, pending = {}, idle = 0, grace = 60 }
        p.state.meds.treating["woundInfection:Hand_R"] = { progress = 0.1, need = 1 / 3, pending = {}, idle = 0,
            grace = 60 }
        assert.near(0.3, Treatment.share(p.state, "woundInfection"), 1e-9)       -- the least advanced part
        assert.near(0.5, Treatment.share(p.state, "woundInfection", "Hand_L"), 1e-9)
        assert.is_nil(Treatment.share(p.state, "sepsis"))
    end)

    it("repairs or drops broken treatment records instead of failing", function()
        local p = context()
        infect(p, "pneumonia", 3)
        p.state.meds.treating = {
            pneumonia = { progress = "x", pending = { { left = 0.1, perMin = 0.001 }, "junk", { left = -1 } } },
            sepsis = 5,
            ["woundInfection:Hand_L"] = { pending = 3 },
            [7] = {},
        }
        assert.has_no.errors(function() step(p, 2) end)
        local rec = p.state.meds.treating.pneumonia
        assert.equal(1, #rec.pending)
        assert.is_nil(p.state.meds.treating.sepsis)
        assert.is_nil(p.state.meds.treating["woundInfection:Hand_L"])
        assert.is_nil(p.state.meds.treating[7])
    end)

    it("finishes a drug's treatments for the debug command", function()
        local p = context()
        infect(p, "pneumonia", 3)
        assert.is_true(Treatment.finish(p, defs, med(PRESCRIPTION)))
        step(p, 1)
        assert.is_nil(p.state.conditions.active.pneumonia)
    end)
end)

describe("the shared dose clock", function()
    it("overdoses on a Prescription pill taken 2 h after a Plant-Based one, and the dose does nothing", function()
        local p = context()
        infect(p, "pneumonia", 4)
        take(p, PLANT)
        step(p, 2 * 60)
        assert.equal(10 * 60, Doses.nextDoseIn(p.state, med(PRESCRIPTION)))   -- runs to the Plant-Based's 12 h
        local outcome = take(p, PRESCRIPTION)
        assert.equal("wasted", outcome.result)
        assert.truthy(p.state.meds.overdose)
        assert.is_true(Sim.said(p, "UI_EHR_Med_Overdosed"))
        assert.equal(1, #p.state.meds.treating.pneumonia.pending)
    end)

    it("overdoses on a listed drug after vanilla antibiotics, and on oral pills while an IV dose works", function()
        local p = context()
        infect(p, "cellulitis", 4)
        take(p, VANILLA, { consumed = true })
        step(p, 60)
        assert.equal("wasted", take(p, BROAD).result)
        assert.truthy(p.state.meds.overdose)

        local q = context()
        infect(q, "pneumonia", 4)                      -- the IV drug doesn't cure it; Broad-Spectrum does
        take(q, IV, { ctx = { supplies = { ivKit = true } } })
        step(q, 60)
        assert.equal("wasted", take(q, BROAD).result)
        assert.truthy(q.state.meds.overdose)
    end)

    it("lets the next drug count once the last one is due, and leaves creams and unlisted pairs out", function()
        local p = context()
        infect(p, "cellulitis", 4)
        take(p, PLANT)
        step(p, 11 * 60)                               -- past 90 % of 12 h
        assert.equal("taken", take(p, PRESCRIPTION).result)
        assert.is_false(p.state.meds.overdose)
        assert.equal("taken", take(p, OINTMENT).result)   -- a cream: never on the clock
        assert.is_false(p.state.meds.overdose)

        local q = context()
        infect(q, "common_cold", 4)
        take(q, "ExtensiveHealth.ColdFluTablets")
        assert.equal("taken", take(q, "ExtensiveHealth.AntiviralCapsules").result)   -- other categories
        assert.is_false(q.state.meds.overdose)
    end)
end)
