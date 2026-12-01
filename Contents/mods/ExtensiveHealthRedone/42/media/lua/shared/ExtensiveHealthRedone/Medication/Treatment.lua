-- Treatment: how the medication in the body is fighting each illness. The illness keeps the score, not the drug, so
-- different drugs that cure the same condition add up, and a milder stage needs less of a cure than a severe one.
--
-- A target is an active condition (key = its id) or one infected wound part (key = "woundInfection:<part>"). Its
-- record, state.meds.treating[key]:
--   { progress = share of a full cure worked off, need = share this case needs (rises with the stage, never falls),
--     pending = { { med = id, left = share still to work off, perMin = share per minute } } (oldest first),
--     idle = minutes since the last dose worked off, grace = minutes it keeps holding after that, last = med id }
--
-- Rules:
--   * A dose of a drug that cures X adds doseShare x potency (Medication/Data) to every active case of X, worked off
--     over the dose's window. With nothing to treat yet, it waits under X's own key (the wound key "woundInfection"
--     for wounds) until it has worked off, and a case of X that starts meanwhile takes it over: medicine already in the
--     body works on an illness that starts.
--   * Drugs never add up in speed: a case works off at most the fastest pending dose's rate, oldest dose first. A
--     drug interaction that weakens a category (activated charcoal and antibiotics) slows its doses.
--   * Need: Engine.cureNeed(def, stage), stage / 3 for a wound part. It is fixed at the worst stage seen.
--   * While doses are working off, and for grace minutes after (Data.abandonHours of the last drug's interval), the case
--     is being treated (curing): its stage holds and its untreated complications don't roll.
--   * Once STEP_DELAY of the need is in, the stage steps down as the rest comes in (Engine.improve,
--     Infection.improve). progress >= need cures it.
--   * After the grace the case worsens again and its progress drains (a whole cure's worth in DECAY_HOURS).

local Data = require "ExtensiveHealthRedone/Medication/Data"
local Engine = require "ExtensiveHealthRedone/Conditions/Engine"
local Infection = require "ExtensiveHealthRedone/Wounds/Infection"
local BodyParts = require "ExtensiveHealthRedone/Data/BodyParts"
local Tables = require "ExtensiveHealthRedone/Core/Tables"

local Treatment = {}

Treatment.WOUND = "woundInfection"
local WOUND_PREFIX = "woundInfection:"
local EPS = 1e-9

function Treatment.partKey(part)
    return WOUND_PREFIX .. part
end

-- The wound part of a key, or nil.
local function partOf(key)
    if key:sub(1, #WOUND_PREFIX) == WOUND_PREFIX then
        return key:sub(#WOUND_PREFIX + 1)
    end
    return nil
end

local function treating(state)
    local meds = state.meds
    if type(meds.treating) ~= "table" then
        meds.treating = {}
    end
    return meds.treating
end

-- Active cases of a condition: { { key, stage, part } }, wound parts in body order.
function Treatment.targets(state, id)
    local list = {}
    if id == Treatment.WOUND then
        local parts = state.wounds and state.wounds.parts or {}
        for _, name in ipairs(BodyParts.names) do
            local e = parts[name]
            if e and e.phase == "infected" then
                list[#list + 1] = { key = Treatment.partKey(name), stage = e.stage, part = name }
            end
        end
        return list
    end
    local c = state.conditions and state.conditions.active[id]
    if c then
        list[1] = { key = id, stage = c.stage }
    end
    return list
end

-- Share of a full cure a case needs at a stage.
function Treatment.need(defs, id, stage)
    if id == Treatment.WOUND then
        return math.max(0, math.min(1, stage / Infection.MAX_STAGE))
    end
    local def = defs[id]
    if not def then
        return 1
    end
    return Engine.cureNeed(def, stage)
end

local function pendingSum(rec)
    local sum = 0
    for _, e in ipairs(type(rec.pending) == "table" and rec.pending or {}) do
        sum = sum + (type(e) == "table" and tonumber(e.left) or 0)
    end
    return sum
end
Treatment.pendingSum = pendingSum

-- Doses are working off, or the grace after them hasn't run out.
local function covered(rec)
    if type(rec) ~= "table" then
        return false
    end
    if type(rec.pending) == "table" and #rec.pending > 0 then
        return true
    end
    return (tonumber(rec.idle) or 0) < (tonumber(rec.grace) or 0)
end

local function newRecord()
    return { progress = 0, need = 0, pending = {}, idle = 0, grace = 0 }
end

local function copyPending(pending)
    local copy = {}
    for i, e in ipairs(pending) do
        copy[i] = { med = e.med, left = e.left, perMin = e.perMin }
    end
    return copy
end

local function graceMinutes(med)
    return Data.abandonHours(med.interval or 0) * 60
end

-- A record as the update needs it, or nil when it is beyond repair (dropped). Saves are data: never trust them.
local function sane(rec)
    if type(rec) ~= "table" then
        return nil
    end
    rec.progress = tonumber(rec.progress) or 0
    rec.need = tonumber(rec.need) or 0
    rec.idle = tonumber(rec.idle) or 0
    rec.grace = tonumber(rec.grace) or 0
    local pending = {}
    if type(rec.pending) == "table" then
        for _, e in ipairs(rec.pending) do
            local left, perMin = type(e) == "table" and tonumber(e.left), type(e) == "table" and tonumber(e.perMin)
            if left and perMin and left > 0 and perMin > 0 then
                pending[#pending + 1] = { med = e.med, left = left, perMin = perMin }
            end
        end
    end
    rec.pending = pending
    return rec
end

-- One dose of med goes to work: on every active case of each condition it cures, or waiting under the condition's key
-- when there is none. Returns true when it reached an active case.
function Treatment.deposit(p, defs, med)
    local all = treating(p.state)
    local reached = false
    for _, id in ipairs(Tables.sortedKeys(med.cures or {})) do
        local share = Data.doseShare(med) * Data.potency(med, id)
        local window = math.max(1, Data.doseWindow(med, id) * 60)
        if share > 0 then
            local targets = Treatment.targets(p.state, id)
            local keys = {}
            if #targets == 0 then
                keys[1] = { key = id, need = 0 }     -- set once a case starts
            else
                for _, t in ipairs(targets) do
                    keys[#keys + 1] = { key = t.key, need = Treatment.need(defs, id, t.stage) }
                end
                reached = true
            end
            for _, k in ipairs(keys) do
                local rec = sane(all[k.key])
                if not rec then
                    rec = newRecord()
                end
                all[k.key] = rec
                rec.need = math.max(rec.need, k.need)
                rec.pending[#rec.pending + 1] = { med = med.id, left = share, perMin = share / window }
                rec.idle = 0
                rec.grace = graceMinutes(med)
                rec.last = med.id
            end
        end
    end
    p.dirty("meds")
    return reached
end

-- The record treating a case, or nil. part only for wound infection; without it, any treated part counts.
local function recordFor(state, id, part)
    local all = state.meds and state.meds.treating
    if type(all) ~= "table" then
        return nil
    end
    if id == Treatment.WOUND and not part then
        for _, name in ipairs(BodyParts.names) do
            local rec = all[Treatment.partKey(name)]
            if rec and covered(rec) then
                return rec
            end
        end
        return nil
    end
    return all[part and Treatment.partKey(part) or id]
end

-- The case is being treated: doses are working on it, or have just finished (grace).
function Treatment.curing(state, id, part)
    local rec = recordFor(state, id, part)
    if not rec or not covered(rec) then
        return false
    end
    if id ~= Treatment.WOUND then
        return state.conditions ~= nil and state.conditions.active[id] ~= nil
    end
    return true
end

-- A treatment whose last dose was this drug is still holding its case (doses working off, or the grace after).
function Treatment.lastFedBy(state, medId)
    local all = state.meds and state.meds.treating
    if type(all) ~= "table" then
        return false
    end
    for _, rec in pairs(all) do
        if type(rec) == "table" and rec.last == medId and covered(rec) then
            return true
        end
    end
    return false
end

-- Conditions being treated: { [id] = true } (woundInfection when any part is).
function Treatment.curingSet(state)
    local set = {}
    local all = state.meds and state.meds.treating
    if type(all) ~= "table" then
        return set
    end
    for key, rec in pairs(all) do
        if covered(rec) then
            local part = partOf(key)
            if part then
                set[Treatment.WOUND] = true
            elseif key ~= Treatment.WOUND and state.conditions and state.conditions.active[key] then
                set[key] = true
            end
        end
    end
    return set
end

-- 0-1 of the needed treatment in (progress / need) for a case, or nil when it isn't treated. For wound infection
-- without a part, the least advanced treated part.
function Treatment.share(state, id, part)
    local all = state.meds and state.meds.treating
    if type(all) ~= "table" then
        return nil
    end
    local function of(rec)
        local need = type(rec) == "table" and tonumber(rec.need) or 0
        if need <= 0 then
            return nil
        end
        return math.max(0, math.min(1, (tonumber(rec.progress) or 0) / need))
    end
    if id == Treatment.WOUND and not part then
        local least
        for _, name in ipairs(BodyParts.names) do
            local s = of(all[Treatment.partKey(name)])
            if s and (not least or s < least) then
                least = s
            end
        end
        return least
    end
    return of(all[part and Treatment.partKey(part) or id])
end

-- Share per minute a dose of med works off against a condition.
local function doseRate(med, id)
    return Data.doseShare(med) * Data.potency(med, id) / math.max(1, Data.doseWindow(med, id) * 60)
end

-- The fastest pending dose's rate: how fast the case is working off now.
local function pendingRate(rec)
    local rate = 0
    for _, e in ipairs(type(rec.pending) == "table" and rec.pending or {}) do
        rate = math.max(rate, type(e) == "table" and tonumber(e.perMin) or 0)
    end
    return rate
end

-- Every active case med cures already has enough treatment in or on the way, at least as fast as a dose of med
-- would work (a faster dose speeds up what is pending, so it still helps); with none active, the doses waiting for
-- one already make a full cure. A dose now would do nothing.
function Treatment.satisfied(state, med)
    local all = state.meds and state.meds.treating or {}
    local any = false
    for id in pairs(med.cures or {}) do
        for _, t in ipairs(Treatment.targets(state, id)) do
            any = true
            local rec = all[t.key]
            local need = type(rec) == "table" and tonumber(rec.need) or 0
            if need <= 0 or (tonumber(rec.progress) or 0) + pendingSum(rec) < need - EPS then
                return false
            end
            if pendingSum(rec) > EPS and doseRate(med, id) > pendingRate(rec) * (1 + 1e-6) then
                return false
            end
        end
    end
    if any then
        return true
    end
    if not Data.curesAnything(med) then
        return false
    end
    for id in pairs(med.cures) do
        local rec = all[id]
        if type(rec) ~= "table" or pendingSum(rec) < 1 - EPS then
            return false
        end
    end
    return true
end

-- Works off the pending doses for dt minutes. Returns the share worked off.
local function release(rec, dt, weaken)
    local rate = 0
    for _, e in ipairs(rec.pending) do
        local med = Data.byId[e.med]
        local scale = (med and med.category and weaken[med.category]) or 1
        rate = math.max(rate, e.perMin * scale)
    end
    local budget = rate * dt
    local released = 0
    while budget > EPS and #rec.pending > 0 do
        local e = rec.pending[1]
        local take = math.min(e.left, budget)
        e.left = e.left - take
        budget = budget - take
        released = released + take
        if e.left <= EPS then
            table.remove(rec.pending, 1)
        end
    end
    return released
end

-- The stage a case should show with this much treatment in: nothing changes for the first STEP_DELAY of the need,
-- then it steps down so the stage matches the treatment still to come.
function Treatment.stageFor(rec, maxStage, needOf)
    local need = rec.need
    local delay = Data.STEP_DELAY * need
    local effective = math.max(0, (rec.progress - delay) / (1 - Data.STEP_DELAY))
    local remaining = need - effective
    for s = 1, maxStage do
        if needOf(s) >= remaining - EPS then
            return s
        end
    end
    return maxStage
end

-- Seeds newly infected wound parts with the doses waiting for one.
local function seedParts(state, all)
    local waiting = all[Treatment.WOUND]
    if not waiting or #waiting.pending == 0 then
        return
    end
    for _, t in ipairs(Treatment.targets(state, Treatment.WOUND)) do
        if not all[t.key] then
            local rec = newRecord()
            rec.pending = copyPending(waiting.pending)
            rec.grace = waiting.grace
            rec.last = waiting.last
            all[t.key] = rec
        end
    end
end

-- Steps an active case down to the stage its treatment so far calls for. Returns true when it moved.
local function stepDown(p, defs, id, key, part, rec, stage)
    local def = defs[id]
    local maxStage = part and Infection.MAX_STAGE or (def and Engine.maxStage(def)) or 4
    local target = Treatment.stageFor(rec, maxStage, function(s)
        return Treatment.need(defs, id, s)
    end)
    if target >= stage then
        return false
    end
    if part then
        return Infection.improve(p, part, target)
    end
    return Engine.improve(p, defs, key, target)
end

-- One record for dt minutes. Returns what happened: "cured", "partCured", "improved" or nil.
local function stepRecord(p, defs, dt, weaken, all, key, rec)
    local state = p.state
    local part = partOf(key)
    local id = part and Treatment.WOUND or key
    local wound = part and state.wounds.parts[part]
    local c = not part and key ~= Treatment.WOUND and state.conditions.active[key]
    local active = (wound and wound.phase == "infected") or (c and true) or false
    local released = release(rec, dt, weaken)
    if #rec.pending > 0 then
        rec.idle = 0
    else
        rec.idle = rec.idle + dt
    end
    if not active then
        -- The case ended (or never started): a wound part's record goes; doses waiting for a case keep waiting until
        -- they have worked off.
        if part or #rec.pending == 0 then
            all[key] = nil
        else
            rec.progress = 0
        end
        p.dirty("meds")
        return nil
    end
    local stage = (wound and wound.stage) or (c and c.stage) or 1
    rec.need = math.max(rec.need, Treatment.need(defs, id, stage))
    if released > 0 then
        p.dirty("meds")
    end
    if not covered(rec) then
        rec.progress = math.max(0, rec.progress - dt / (Data.DECAY_HOURS * 60))
        if rec.progress <= 0 then
            all[key] = nil
            p.dirty("meds")
        end
        return nil
    end
    rec.progress = rec.progress + released
    if rec.progress >= rec.need - EPS then
        all[key] = nil
        p.dirty("meds")
        if part then
            return Infection.cure(p, part) and "partCured" or nil
        end
        return Engine.cure(p, defs, key, "cured") and "cured" or nil
    end
    return stepDown(p, defs, id, key, part, rec, stage) and "improved" or nil
end

-- Advances every treatment by dt minutes. weaken: { [category] = factor } from the active drug interactions. Says the
-- improve or cure line, gives the wound cure XP and marks what changed dirty.
function Treatment.update(p, defs, dt, weaken)
    local all = treating(p.state)
    weaken = weaken or {}
    for _, key in ipairs(Tables.sortedKeys(all)) do
        local rec = type(key) == "string" and sane(all[key]) or nil
        all[key] = rec
    end
    seedParts(p.state, all)
    local happened = {}
    for _, key in ipairs(Tables.sortedKeys(all)) do
        local what = stepRecord(p, defs, dt, weaken, all, key, all[key])
        if what then
            happened[what] = true
        end
    end
    if happened.partCured and p.xp then
        p.xp("cure", Treatment.WOUND)
    end
    if happened.cured or happened.partCured then
        p.say("UI_EHR_Med_CourseCured")
    elseif happened.improved then
        p.say("UI_EHR_Med_Improving")
    end
end

-- Debug: finishes the treatment of every active case med cures (progress = need); the next update cures them.
function Treatment.finish(p, defs, med)
    local all = treating(p.state)
    local any = false
    for id in pairs(med.cures or {}) do
        for _, t in ipairs(Treatment.targets(p.state, id)) do
            local rec = sane(all[t.key])
            if not rec then
                rec = newRecord()
                rec.grace = graceMinutes(med)
            end
            all[t.key] = rec
            rec.need = math.max(rec.need, Treatment.need(defs, id, t.stage))
            rec.progress = rec.need
            any = true
        end
    end
    p.dirty("meds")
    return any
end

return Treatment
