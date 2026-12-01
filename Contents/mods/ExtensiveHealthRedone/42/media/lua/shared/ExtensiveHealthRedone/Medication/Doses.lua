-- Taking a dose: the one set of rules for every medication, whichever way it is taken (our inventory action, a vanilla
-- pill or eat action, or given by another player). Pure: the server adapter (Server/Medication) looks up items and
-- supplies, then consumes what the outcome says. What a dose does against an illness is Medication/Treatment's.
--
-- State, state.meds (Core/Schema):
--   doses[medId]   = { since = minutes since the last dose }
--   treating       the illnesses being treated (Medication/Treatment)
--   courses[medId] = { count = doses that counted, elapsed = minutes since the first dose } for add-on supplements
--                    registered with course = true (no cures)
--   effects, side, overdose, pairs   (Medication/Effects, SideEffects, Overdose, Interactions)
--   xpCooldown[medId] = minutes until taking it gives First Aid XP again
--
-- Rules:
--   * The dose clock. A course drug (doses > 1) can be taken again from 90 % of its interval after its last dose
--     (Data.DUE_SHARE). Systemic drugs (not creams) of one category share the clock when either drug is on the
--     overdose list: a dose while another one is inside 90 % of its window (Data.window) is early too. An early dose
--     is wasted (consumed, no effect); when either drug is on the overdose list it also overdoses, and the character
--     says they overdosed instead of that the dose was wasted. Some drugs refuse their own early dose instead
--     (med.early = "refuse"); a dose a vanilla action already consumed can't be refused, so it is wasted.
--     The countdown the player sees (Doses.nextDoseIn) runs to the full interval, so the last 10 % is a hidden
--     allowance for a dose taken a little ahead of the shown time.
--   * A dose of a drug that cures something goes to work on the illness (Treatment.deposit). When every case it cures
--     already has enough treatment in or on the way, more is refused ("already working").
--   * A drug registered with course = true (add-on supplements) runs as a course: the course ends once every dose is
--     in, or when its next dose is more than max(24, min(72, 3 x interval)) hours overdue. Doses.onDose listeners hear
--     every dose that counted.

local Data = require "ExtensiveHealthRedone/Medication/Data"
local Effects = require "ExtensiveHealthRedone/Medication/Effects"
local SideEffects = require "ExtensiveHealthRedone/Medication/SideEffects"
local Overdose = require "ExtensiveHealthRedone/Medication/Overdose"
local Treatment = require "ExtensiveHealthRedone/Medication/Treatment"
local Addiction = require "ExtensiveHealthRedone/Diseases/Mind/Addiction"
local Tables = require "ExtensiveHealthRedone/Core/Tables"

local Doses = {}

local doseListeners = {}

-- fn(p, med, outcome) after a dose was taken (outcome.result == "taken"), inside the same step: an add-on reacts to
-- its own medications here (a supplement refilling a reserve). Listeners run in registration order.
function Doses.onDose(fn)
    doseListeners[#doseListeners + 1] = fn
end

local function taken(p, med, outcome)
    for _, fn in ipairs(doseListeners) do
        fn(p, med, outcome)
    end
    return outcome
end

Doses.XP_COOLDOWN = 30          -- minutes; at least the medication's interval

local function minutes(hours)
    return (hours or 0) * 60
end

-- Is this condition active? woundInfection is per body part (state.wounds).
function Doses.conditionActive(state, id)
    if id == "woundInfection" then
        for _, e in pairs(state.wounds.parts) do
            if e.phase == "infected" then
                return true
            end
        end
        return false
    end
    return state.conditions.active[id] ~= nil
end

function Doses.dose(state, med)
    return state.meds.doses[med.id]
end

-- An add-on supplement's course, or nil.
function Doses.course(state, med)
    return state.meds.courses[med.id]
end

-- The last dose is still working.
function Doses.isActive(state, med)
    local d = state.meds.doses[med.id]
    return d ~= nil and d.since < minutes(med.active)
end

-- Does a dose of `other` still in the system hold back a dose of med (the dose clock)?
local function holdsBack(other, med)
    if other.id == med.id then
        return Data.isCourse(med)
    end
    return other.category ~= nil and other.category == med.category and Data.systemic(other) and Data.systemic(med)
        and (other.overdose == true or med.overdose == true)
end

-- The dose that holds med back longest: the drug, its dose, and the minutes until `share` of its window has passed
-- (0 = already there). nil when nothing holds it back. Another drug only counts while inside its window.
local function holder(state, med, share)
    local doses = state.meds.doses
    local found, foundDose, wait
    for _, id in ipairs(Tables.sortedKeys(doses)) do
        local other = Data.byId[id]
        local d = doses[id]
        if other and holdsBack(other, med) then
            local window = minutes(Data.window(other))
            if other.id == med.id or d.since < window then
                local w = window * share - d.since
                if not wait or w > wait then
                    found, foundDose, wait = other, d, w
                end
            end
        end
    end
    if not found then
        return nil
    end
    return found, foundDose, math.max(0, wait)
end

-- Minutes until the next dose is due as the label says, the full interval (0 = due now); nil when no dose holds it
-- back. This is the countdown the player sees. A dose already counts a little earlier (countsIn), so one taken
-- slightly ahead of the shown time is fine.
function Doses.nextDoseIn(state, med)
    local _, _, wait = holder(state, med, 1)
    return wait
end

-- Minutes until the next dose counts, 90 % of the interval (0 = it counts now); nil when no dose holds it back. Not
-- shown to the player.
function Doses.countsIn(state, med)
    local _, _, wait = holder(state, med, Data.DUE_SHARE)
    return wait
end

-- A dose now would be early: the drug (med itself or another of its category) and its dose that hold it back, or nil.
local function earlyDose(state, med)
    local other, d, wait = holder(state, med, Data.DUE_SHARE)
    if other and wait > 0 then
        return other, d
    end
    return nil
end

-- Why a dose would be refused now, or nil. ctx: { supplies = { syringe = bool, ivKit = bool }, wound = bool,
-- sandbox = function(name, default) }. A missing ctx field counts as present (the server checks supplies itself).
function Doses.refusal(state, med, ctx)
    ctx = ctx or {}
    if med.option and ctx.sandbox and ctx.sandbox(med.option, true) == false then
        return "UI_EHR_MedReason_TemperatureDisabled"
    end
    if med.needs and not Doses.conditionActive(state, med.needs) then
        return "UI_EHR_Med_NothingToTreat"
    end
    if med.needsWound and ctx.wound == false then
        return "UI_EHR_MedReason_RequiresActiveWound"
    end
    if Data.curesAnything(med) and Treatment.satisfied(state, med) then
        return "UI_EHR_Med_AlreadyWorking"
    end
    if med.early == "refuse" and Doses.isActive(state, med) then
        local other = earlyDose(state, med)
        if not Data.isCourse(med) or (other and other.id == med.id) then
            return med.earlyLine or "UI_EHR_MedReason_DoseActive"
        end
    end
    local supplies = ctx.supplies or {}
    if med.supply == "ivKit" and supplies.ivKit == false then
        return "UI_EHR_MedReason_RequiresIVKit"
    elseif med.supply == "syringe" and supplies.syringe == false then
        return "UI_EHR_MedReason_RequiresSyringe"
    end
    return nil
end

-- A dose taken now would be wasted (consumed for nothing), or nil.
function Doses.wasteReason(state, med)
    local other = earlyDose(state, med)
    if other then
        return (other.id == med.id and med.earlyLine) or "UI_EHR_Med_DoseWasted"
    end
    -- Course drugs follow the dose clock above only; this is for teas taken again while the last one works.
    if med.early == "waste" and not Data.isCourse(med) and Doses.isActive(state, med) then
        return med.earlyLine or "UI_EHR_Med_DoseWasted"
    end
    return nil
end

-- A wasted dose. The character says why (line), unless the dose overdoses: then they say that instead
-- (Overdose.apply).
local function wasted(p, med, line)
    local other, d = earlyDose(p.state, med)
    if other and d and (med.overdose or other.overdose) then
        -- How early, as a share of the window of the dose still in the system.
        local window = math.max(1, minutes(Data.window(other)))
        local share = math.max(0, window - d.since) / window
        Overdose.apply(p, share)
    else
        p.say(line)
    end
    return { result = "wasted", consume = true, supply = false, reason = line, xp = {} }
end

local function anyTargetActive(state, med)
    for _, id in ipairs(med.targets) do
        if Doses.conditionActive(state, id) then
            return true
        end
    end
    return false
end

-- Takes one dose of med. opts: { consumed = true (a vanilla action already used the item), ctx = refusal ctx }.
-- Returns { result = "refused" | "wasted" | "taken", reason = key, consume = bool (use one of the item),
-- supply = bool (use one syringe or IV kit), xp = { kinds } (First Aid XP for whoever gave it) }.
function Doses.take(p, defs, med, opts)
    opts = opts or {}
    local state = p.state
    local meds = state.meds
    local refusal = Doses.refusal(state, med, opts.ctx)
    if refusal then
        if not opts.consumed then
            return { result = "refused", consume = false, supply = false, reason = refusal, xp = {} }
        end
        return wasted(p, med, refusal)
    end
    local waste = Doses.wasteReason(state, med)
    if waste then
        return wasted(p, med, waste)
    end

    if med.line and not med.silent then
        p.say(med.line)
    end
    local treated = anyTargetActive(state, med)
    meds.doses[med.id] = { since = 0 }
    if Data.tracksCourse(med) then
        local c = meds.courses[med.id]
        if c then
            c.count = c.count + 1
        else
            meds.courses[med.id] = { count = 1, elapsed = 0 }
        end
    end
    if Data.curesAnything(med) and Treatment.deposit(p, defs, med) then
        treated = true
    end
    for stat, amount in pairs(med.now or {}) do
        p.stats:addF(stat, "med:" .. med.id, amount)
    end
    for _, spec in ipairs(med.effects or {}) do
        Effects.start(p, defs, spec)
    end
    for _, id in ipairs(med.side or {}) do
        SideEffects.start(p, id)
    end
    if med.addiction then
        Addiction.recordDose(p, defs, med.fullType)
    end
    p.dirty("meds")

    local xp = {}
    if med.silent then
        return taken(p, med, { result = "taken", consume = true, supply = false, xp = xp })
    end
    if (meds.xpCooldown[med.id] or 0) <= 0 then
        xp[#xp + 1] = "take"
        meds.xpCooldown[med.id] = math.max(Doses.XP_COOLDOWN, minutes(med.interval))
    end
    if treated then
        xp[#xp + 1] = "treat"
    end
    return taken(p, med, { result = "taken", consume = true, supply = med.supply ~= nil, xp = xp })
end

-- How long a dose is remembered: while it is active or its interval runs, and for a curative drug as long as the
-- treatment it last fed is still holding (so the monitor can say a dose is overdue).
local function remembered(state, med, d)
    if d.since <= math.max(minutes(med.active), minutes(med.interval)) then
        return true
    end
    return Data.curesAnything(med) and Treatment.lastFedBy(state, med.id)
end

-- Advances doses and supplement courses by dt minutes: ends courses that are complete or went too long without a
-- dose, forgets old doses.
function Doses.update(p, _, dt)
    local meds = p.state.meds
    for _, id in ipairs(Tables.sortedKeys(meds.xpCooldown)) do
        local left = meds.xpCooldown[id] - dt
        meds.xpCooldown[id] = left > 0 and left or nil
    end
    for _, id in ipairs(Tables.sortedKeys(meds.doses)) do
        meds.doses[id].since = meds.doses[id].since + dt
    end
    for _, id in ipairs(Tables.sortedKeys(meds.courses)) do
        local c = meds.courses[id]
        local med = Data.byId[id]
        local d = meds.doses[id]
        if not med then
            meds.courses[id] = nil
        else
            c.elapsed = c.elapsed + dt
            local finished = c.count >= med.doses
                or (d ~= nil and d.since > minutes(med.interval + Data.abandonHours(med.interval)))
            if finished then
                meds.courses[id] = nil
                p.dirty("meds")
            end
        end
    end
    for _, id in ipairs(Tables.sortedKeys(meds.doses)) do
        local med = Data.byId[id]
        local d = meds.doses[id]
        if not med or (not meds.courses[id] and not remembered(p.state, med, d)) then
            meds.doses[id] = nil
            p.dirty("meds")
        end
    end
end

-- Conditions being treated: { [conditionId] = true }.
function Doses.curing(state)
    return Treatment.curingSet(state)
end

return Doses
