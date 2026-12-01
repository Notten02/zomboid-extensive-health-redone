-- Schema 6 -> 7: cure courses become treatments (Medication/Treatment). Released migration: never edit it.
--
-- Version 6 tracked a cure per drug: state.meds.courses[medId] = { count, elapsed = minutes since the first dose,
-- cured = { [conditionId] = true } }, curing once every dose was in and the drug's cure time had passed. Version 7
-- tracks it per illness in state.meds.treating. Each running cure course is converted for every condition it was still
-- curing that is active now (each infected part for wound infection):
--   earned = min(count / doses, elapsed / cure time)   the treatment already worked off -> progress
--   owed   = count / doses - earned                    doses taken but not yet worked off -> one pending dose, worked
--                                                      off over the cure time still left (at least an hour)
-- so a fully dosed course cures exactly when it would have, and a half course keeps its half. Potency (new in 7) is
-- not applied: a course started under the old rules keeps the value it had. The need is left at 0: the first
-- treatment update sets it from the stage. Doses stay as they are (the dose clock keeps its timing).
--
-- The drug numbers are a frozen copy of version 6's, so later rebalancing can't change what this migration does; an
-- add-on drug that isn't in the copy is looked up through `lookup`. Supplement courses (course = true, no cures) and
-- unknown drugs are left alone. Every read is checked, so odd data is skipped instead of failing the load, and
-- nothing is written until the whole conversion is built.

local V7 = {}

-- Version 6's curative drugs: doses per course, interval (hours), cures = { [conditionId] = hours }.
V7.SNAPSHOT = {
    ActivatedCharcoal = { doses = 1, interval = 0, cures = { food_poisoning = 6, toxin_poisoning = 12 } },
    AlbendazoleInjection = { doses = 1, interval = 0, cures = { trichinosis = 72 } },
    AntibioticOintment = { doses = 6, interval = 8, cures = { cellulitis = 72, woundInfection = 72 } },
    Antidepressants = { doses = 14, interval = 12, cures = { insomnia = 168 } },
    AntifungalTablets = { doses = 10, interval = 12, cures = { cadaveric_aspergillosis = 120 } },
    AntiparasiticPills = { doses = 14, interval = 12, cures = { hyperkeratotic_scabies = 168, trichinosis = 168 } },
    Antipsychotics = { doses = 8, interval = 12, cures = { delirium = 96 } },
    AntiviralCapsules = { doses = 6, interval = 8, cures = { common_cold = 48, gastroenteritis = 48 } },
    BlisterPatches = { doses = 1, interval = 0, cures = { foot_blisters = 24 } },
    BroadSpectrumAntibiotics = { doses = 6, interval = 8, cures = { cellulitis = 72, dysentery = 72, gangrene = 72,
        pneumonia = 72, sepsis = 72, woundInfection = 72 } },
    Buprenorphine = { doses = 10, interval = 12, cures = { painkiller_addiction = 120 } },
    ChelationKit = { doses = 1, interval = 0, cures = { toxin_poisoning = 24 } },
    ColdFluTablets = { doses = 8, interval = 4, cures = { common_cold = 28 } },
    CommonColdTea = { doses = 8, interval = 4, cures = { common_cold = 28 } },
    CorticosteroidInjection = { doses = 1, interval = 0, cures = { corpse_sickness = 12 } },
    DualOrexinReceptor = { doses = 8, interval = 12, cures = { insomnia = 96 } },
    EmergencySepsisKit = { doses = 1, interval = 0, cures = { sepsis = 24 } },
    Furosemide = { doses = 6, interval = 8, cures = { ahtr = 48 } },
    HomemadeActivatedCharcoal = { doses = 1, interval = 0, cures = { food_poisoning = 6, toxin_poisoning = 12 } },
    HomemadeAntibioticOintment = { doses = 6, interval = 8, cures = { cellulitis = 72, woundInfection = 72 } },
    HomemadeTopicalPermethrin = { doses = 6, interval = 12, cures = { hyperkeratotic_scabies = 72 } },
    IVAmphotericin = { doses = 1, interval = 0, cures = { cadaveric_aspergillosis = 24 } },
    IVAntibiotics = { doses = 1, interval = 0, cures = { cellulitis = 36, dysentery = 36, gangrene = 36, sepsis = 36,
        woundInfection = 36 } },
    IVCiprofloxacin = { doses = 1, interval = 0, cures = { dysentery = 12, gastroenteritis = 12, pneumonia = 12 } },
    IVFluids = { doses = 1, interval = 0, cures = { ahtr = 24 } },
    IVMetronidazole = { doses = 1, interval = 0, cures = { dysentery = 24, sepsis = 24 } },
    IVVancomycin = { doses = 1, interval = 0, cures = { cellulitis = 48, gangrene = 48, sepsis = 48 } },
    InstantIcePack = { doses = 4, interval = 1, cures = { heat_stroke = 4 } },
    OralRehydrationKit = { doses = 8, interval = 6, cures = { dysentery = 48 } },
    PlantBasedAntibiotics = { doses = 6, interval = 8, cures = { cellulitis = 72, dysentery = 72, gangrene = 72,
        pneumonia = 72, sepsis = 72, woundInfection = 72 } },
    PrescriptionAntibiotics = { doses = 9, interval = 8, cures = { cellulitis = 72, gangrene = 72, pneumonia = 72,
        woundInfection = 72 } },
    RespiratorySupportKit = { doses = 3, interval = 3, cures = { corpse_sickness = 6 } },
    TetanusAntitoxin = { doses = 1, interval = 0, cures = { tetanus = 120 } },
    TetanusImmunoglobulin = { doses = 1, interval = 0, cures = { tetanus = 48 } },
    TopicalPermethrin = { doses = 6, interval = 12, cures = { hyperkeratotic_scabies = 72 } },
}

-- Version 6's body parts, in its order.
local PARTS = { "Hand_L", "Hand_R", "ForeArm_L", "ForeArm_R", "UpperArm_L", "UpperArm_R", "Torso_Upper",
    "Torso_Lower", "Head", "Neck", "Groin", "UpperLeg_L", "UpperLeg_R", "LowerLeg_L", "LowerLeg_R", "Foot_L", "Foot_R" }

local EPS = 1e-9

-- A finite number, or nil.
local function num(v)
    v = tonumber(v)
    if v == nil or v ~= v or v == math.huge or v == -math.huge then
        return nil
    end
    return v
end

local function sortedStringKeys(t)
    local keys = {}
    for k in pairs(t) do
        if type(k) == "string" then
            keys[#keys + 1] = k
        end
    end
    table.sort(keys)
    return keys
end

-- Version 6's abandon time: max(24, min(72, 3 x interval)) hours.
local function abandonMinutes(interval)
    return math.max(24, math.min(72, 3 * interval)) * 60
end

-- Treatment keys of the active cases of a condition in a version 6 state.
local function keysFor(state, cond)
    local keys = {}
    if cond == "woundInfection" then
        local parts = type(state.wounds) == "table" and state.wounds.parts
        if type(parts) == "table" then
            local seen = {}
            for _, name in ipairs(PARTS) do
                local e = parts[name]
                if type(e) == "table" and e.phase == "infected" then
                    keys[#keys + 1] = "woundInfection:" .. name
                    seen[name] = true
                end
            end
            -- Parts an add-on or a later body-part list may have used.
            for _, name in ipairs(sortedStringKeys(parts)) do
                local e = parts[name]
                if not seen[name] and type(e) == "table" and e.phase == "infected" then
                    keys[#keys + 1] = "woundInfection:" .. name
                end
            end
        end
        return keys
    end
    local conditions = type(state.conditions) == "table" and state.conditions.active
    if type(conditions) == "table" and type(conditions[cond]) == "table" then
        keys[1] = cond
    end
    return keys
end

-- The drug numbers for a course id: the frozen copy, else lookup(id). nil when unknown or not a cure.
local function drug(id, lookup)
    local med = V7.SNAPSHOT[id]
    if not med and lookup then
        local ok, found = pcall(lookup, id)
        med = ok and found or nil
    end
    if type(med) ~= "table" or med.course == true or type(med.cures) ~= "table" then
        return nil
    end
    for _ in pairs(med.cures) do
        return med
    end
    return nil
end

-- Upgrades a state in place from version 6 to 7. lookup(id) -> a medication entry, for add-on drugs.
function V7.migrate(state, lookup)
    if type(state) ~= "table" or type(state.meds) ~= "table" then
        return      -- no medication yet: fillDefaults adds the section
    end
    local meds = state.meds
    local out = {}
    if type(meds.treating) == "table" then
        for k, v in pairs(meds.treating) do
            out[k] = v
        end
    end
    local converted = {}
    local courses = meds.courses
    if type(courses) == "table" then
        for _, id in ipairs(sortedStringKeys(courses)) do
            local c = courses[id]
            local med = drug(id, lookup)
            if type(c) == "table" and med then
                converted[#converted + 1] = id
                local doses = math.max(1, num(med.doses) or 1)
                local interval = math.max(0, num(med.interval) or 0)
                local count = math.max(0, math.min(doses, num(c.count) or 0))
                local elapsed = math.max(0, num(c.elapsed) or 0)
                local cured = type(c.cured) == "table" and c.cured or {}
                for _, cond in ipairs(sortedStringKeys(med.cures)) do
                    local hours = num(med.cures[cond])
                    if hours and hours > 0 and not cured[cond] then
                        local cureMinutes = hours * 60
                        local dosed = count / doses
                        local earned = math.min(dosed, elapsed / cureMinutes)
                        local owed = dosed - earned
                        for _, key in ipairs(keysFor(state, cond)) do
                            local rec = out[key]
                            if type(rec) ~= "table" then
                                rec = {}
                                out[key] = rec
                            end
                            rec.progress = math.max(num(rec.progress) or 0, earned)
                            rec.need = math.max(0, num(rec.need) or 0)
                            if type(rec.pending) ~= "table" then
                                rec.pending = {}
                            end
                            if owed > EPS then
                                local window = math.max(60, cureMinutes - elapsed)
                                rec.pending[#rec.pending + 1] = { med = id, left = owed, perMin = owed / window }
                            end
                            rec.idle = 0
                            rec.grace = math.max(num(rec.grace) or 0, abandonMinutes(interval))
                            rec.last = id
                        end
                    end
                end
            end
        end
    end
    meds.treating = out
    for _, id in ipairs(converted) do
        courses[id] = nil
    end
end

return V7
