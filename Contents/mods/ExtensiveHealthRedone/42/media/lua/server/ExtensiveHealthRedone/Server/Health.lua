-- Wires blood and wounds to the authority: the simulation systems, the client commands for transfusion
-- and blood draw, the vanilla treatment hooks (stitch quality among them), the blood bag spoilage scan, and debug commands.
-- An MP client loads this file too and stops at the first line.

if isClient() then
    return
end

local Env = require "ExtensiveHealthRedone/Game/Env"
local Transport = require "ExtensiveHealthRedone/Game/Transport"
local Patches = require "ExtensiveHealthRedone/Game/Patches"
local PlayerKey = require "ExtensiveHealthRedone/Game/PlayerKey"
local Runtime = require "ExtensiveHealthRedone/Server/Runtime"
local Items = require "ExtensiveHealthRedone/Server/Items"
local Xp = require "ExtensiveHealthRedone/Server/Xp"
local Facts = require "ExtensiveHealthRedone/Server/Facts"
local systems = require "ExtensiveHealthRedone/Systems"
local defs = require "ExtensiveHealthRedone/Conditions/Registry"
local Engine = require "ExtensiveHealthRedone/Conditions/Engine"
local Supplies = require "ExtensiveHealthRedone/Data/MedicalSupplies"
local BodyParts = require "ExtensiveHealthRedone/Data/BodyParts"
local StitchData = require("ExtensiveHealthRedone/Data/Wounds").stitch
local Blood = require "ExtensiveHealthRedone/Blood/Blood"
local Transfusion = require "ExtensiveHealthRedone/Blood/Transfusion"
local Infection = require "ExtensiveHealthRedone/Wounds/Infection"
local Stitch = require "ExtensiveHealthRedone/Wounds/Stitch"

local log = Env.logger("Health")

for _, system in ipairs(systems) do
    Runtime.sim:add(system)
end

local function notice(player, key)
    Transport.toClient(player, "notice", { key = key, owner = PlayerKey.of(player) })
end

-- A patient named in a command, attached so their state is loaded.
local function patientOf(ctx, target)
    if not target then
        return ctx.actor
    end
    Runtime.attach(target.player)
    return target
end

-- Blood ----------------------------------------------------------------------------------------------------------

Runtime.registry:register("blood.transfuse", {
    args = {
        bag = { type = "item", types = Supplies.transfusable },
        target = { type = "player", optional = true },
    },
    proximity = { arg = "target", tiles = StitchData.RANGE },
    -- Per bag: the patient said yes to this one bag (Server/Consent), used up by this attempt.
    consent = { arg = "target", purpose = "transfuse", detail = "bag", once = true },
    -- Only Actions/Blood's EHRTransfusionAction runs it, when its time is up.
    action = true,
    rate = { count = 2, seconds = 5 },
    handler = function(ctx, args)
        local doctor = ctx.actor.player
        local patient = patientOf(ctx, args.target)
        local bag = args.bag.item
        local fullType = args.bag.fullType
        local kit = Items.findFirst(doctor, Supplies.ivKit)
        if not kit then
            return notice(doctor, "UI_EHR_MedAction_RequiresIVKit")
        end
        local patientState = Runtime.store:get(patient.key)
        if not patientState then
            return
        end
        local spoilage = fullType == Supplies.saline and "fresh" or Items.spoilage(doctor, bag)
        local refusal = Transfusion.refusal(patientState, fullType, spoilage)
        if refusal then
            return notice(doctor, refusal)
        end
        Items.useOne(kit)
        Items.remove(bag)
        local outcome = Runtime.applyNow(patient.key, function(p)
            return Transfusion.apply(p, defs, fullType, spoilage)
        end)
        Xp.award(doctor, fullType == Supplies.saline and "saline" or "transfusion")
        log:debug(ctx.actor.key, "gave", fullType, "(" .. spoilage .. ") to", patient.key, "->", outcome)
    end,
})

Runtime.registry:register("blood.draw", {
    args = { bag = { type = "item", types = Supplies.emptyBag } },
    action = true,     -- Actions/Blood's EHRDrawBloodAction
    rate = { count = 2, seconds = 5 },
    handler = function(ctx, args)
        local player = ctx.actor.player
        local state = Runtime.store:get(ctx.actor.key)
        local refusal = Transfusion.drawRefusal(state)
        if refusal then
            return notice(player, refusal)
        end
        local filled = Runtime.applyNow(ctx.actor.key, Transfusion.draw)
        Items.remove(args.bag.item)
        local item = Items.add(player, filled)
        if item then
            Items.markDrawn(player, item, state.identity.bloodType)
        end
        log:debug(ctx.actor.key, "drew blood into", filled)
    end,
})

-- Carried blood bags spoil on time: look at them every 10 game minutes.
Runtime.scheduler:every("bloodBags", 10, function()
    for _, key in ipairs(Runtime.store:keys()) do
        local player = Runtime.playerFor(key)
        if player then
            for _, bag in ipairs(Items.findAll(player, Supplies.bloodTypeOf)) do
                Items.spoilage(player, bag)
            end
        end
    end
end, { coalesce = true })

-- Wounds: vanilla treatment hooks -----------------------------------------------------------------------------------

local function disinfected(patient, bodyPart, how)
    local key = Runtime.attach(patient)
    if key then
        local name = Facts.partName(bodyPart)
        local outcome = Runtime.applyNow(key, function(p)
            return Infection.disinfected(p, name)
        end)
        log:debug(key, name, how, "->", outcome)
    end
end

Patches.on("disinfectComplete", {
    name = "woundInfection",
    after = function(results, action)
        if results[1] ~= false then
            disinfected(action.otherPlayer, action.bodyPart, "disinfected")
        end
    end,
})

-- An alcoholic bandage (ours, vanilla's or another mod's) disinfects as it is applied.
Patches.on("bandageComplete", {
    name = "woundInfection",
    after = function(results, action)
        if results[1] ~= false and action.doIt and action.item and action.item:isAlcoholic() then
            disinfected(action.otherPlayer, action.bodyPart, "alcoholic bandage")
        end
    end,
})

-- Tetanus lockjaw: the server refuses food too, so a modified client can't eat through it. Drinks (no hunger
-- change) are allowed. This is one of the two intercepts allowed by Core/PatchPoints.
Patches.on("eatComplete", {
    name = "tetanusLockjaw",
    intercept = function(action)
        local state = Runtime.store:get(PlayerKey.of(action.character))
        local tetanus = state and state.conditions.active.tetanus
        if tetanus and tetanus.data.lockjaw and action.item and action.item:getHungChange() ~= 0 then
            return true, false
        end
        return false
    end,
})

-- Stitching -------------------------------------------------------------------------------------------------------
-- A finished vanilla stitch of a deep wound without glass rolls a quality band from the doctor's First Aid
-- (Wounds/Stitch): an excellent stitch eases pain, a rough or poor one hurts and can bring cellulitis, and a poor one
-- can infect the wound.

Patches.on("stitchComplete", {
    name = "stitchQuality",
    before = function(action)
        local part = action.bodyPart
        action.ehrWasInfected = part:isInfectedWound()
        action.ehrRoll = action.doIt and part:deepWounded() and not part:haveGlass() and not part:stitched()
    end,
    after = function(results, action)
        if results[1] == false or not action.ehrRoll then
            return
        end
        local patientKey = Runtime.attach(action.otherPlayer)
        if not patientKey then
            return
        end
        local doctorKey = PlayerKey.of(action.character)
        local name = Facts.partName(action.bodyPart)
        local firstAid = action.character:getPerkLevel(Perks.Doctor)
        local outcome = Runtime.applyNow(patientKey, function(p)
            return Stitch.applyBand(p, defs, name, Stitch.rollBand(p.rng, firstAid), action.ehrWasInfected)
        end)
        if outcome then
            log:debug(doctorKey, "stitched", patientKey, name, "at First Aid", firstAid, ":", outcome.band,
                "cellulitis:", outcome.cellulitis, "infected:", outcome.infected)
        end
    end,
})

-- Debug ----------------------------------------------------------------------------------------------------------------

-- Looked up when a command arrives, so conditions add-ons register later count too.
local CONDITION_IDS = setmetatable({}, { __index = function(_, id) return defs[id] ~= nil end })


Runtime.registry:register("debug.setBlood", {
    args = { percent = { type = "number", min = 0, max = 100 }, saline = { type = "number", min = 0, max = 5000,
        optional = true } },
    access = "medicalAdmin",
    debugOnly = true,
    handler = function(ctx, args)
        Runtime.applyNow(ctx.actor.key, function(p)
            local b = p.state.blood
            b.volume = b.max * args.percent / 100
            if args.saline then
                b.saline = args.saline
            end
            p.dirty("blood")
        end)
        log:info(ctx.actor.key, "debug: blood set to", args.percent, "%")
    end,
})

Runtime.registry:register("debug.condition", {
    args = {
        id = { type = "string", oneOf = CONDITION_IDS },
        action = { type = "string", oneOf = { start = true, next = true, stage = true, cure = true } },
        stage = { type = "number", integer = true, min = 1, max = 4, optional = true },
    },
    access = "medicalAdmin",
    debugOnly = true,
    handler = function(ctx, args)
        Runtime.applyNow(ctx.actor.key, function(p)
            local c = p.state.conditions.active[args.id]
            if args.action == "start" then
                p.state.conditions.timers[args.id .. "Block"] = nil
                local source = defs[args.id].debugSource or (args.id == "cellulitis" and "ForeArm_L") or "debug"
                Engine.contract(p, defs, args.id, { source = source })
            elseif args.action == "next" and c then
                c.left = 0.001
            elseif args.action == "stage" and c and args.stage then
                Engine.setStage(p, defs, args.id, args.stage)
            elseif args.action == "cure" then
                Engine.finish(p, defs, args.id, "debug")
            end
        end)
        log:info(ctx.actor.key, "debug: condition", args.id, args.action)
    end,
})

Runtime.registry:register("debug.woundInfection", {
    args = {
        part = { type = "number", integer = true, min = 0, max = #BodyParts.names - 1 },
        stage = { type = "number", integer = true, min = 0, max = 3 },
    },
    access = "medicalAdmin",
    debugOnly = true,
    handler = function(ctx, args)
        Runtime.applyNow(ctx.actor.key, function(p)
            Infection.start(p, BodyParts.names[args.part + 1], args.stage)
        end)
    end,
})

-- debug.healAll (the debug menu's Full heal) is in Server/Admin: the same routine as an admin's /ehrfullheal.

log:info("blood and wounds loaded")
