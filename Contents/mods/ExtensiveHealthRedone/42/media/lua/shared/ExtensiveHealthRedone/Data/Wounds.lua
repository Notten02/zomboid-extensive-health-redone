-- Wound infection, tetanus triggers and stitching. Hours are game hours, divided by the speed option.

return {
    infection = {
        INCUBATION_HOURS = 12,
        STAGE_HOURS = { 12, 24, 48 },       -- stage 1, 2, 3; the end of stage 3 hands off to sepsis
        PAIN = { 0, 10, 30 },               -- extra pain on the infected part per stage
        FEVER_STAGE = 3,
        FEVER_C = 38.0,
        FEVER_STEP = 0.0125,                -- deg C per game minute
        HEAL_FACTOR = { 0.75, 0.5, 0 },     -- stage 1/2/3 heal 25/50/100% slower
        VANILLA_EPSILON = 0.05,             -- vanilla infection level above this counts as infected
        -- Immune containment, rolled once per incubation: chance = (score - 20) / 80 * 0.45, at most 0.65.
        CONTAIN_FROM = 20, CONTAIN_SPAN = 80, CONTAIN_SCALE = 0.45, CONTAIN_MAX = 0.65,
        LINES = {
            "UI_EHR_Text_ThisWoundLooksInfected",
            "UI_EHR_Text_WincesTheInfectionIsGettingWorse",
            "UI_EHR_Text_GaspsThisInfectionIsCriticalINeedAntibioticsNow",
        },
        SEPSIS_LINE = "UI_EHR_Text_TheInfectionIsInMyBloodImBurningUp",
        PREVENTED_LINE = "UI_EHR_Text_GoodThingIDisinfectedThatEarly",
        STILL_INFECTED_LINE = "UI_EHR_Text_ICleanedItButTheInfectionIsStillThere",
    },

    tetanus = {
        -- Deep wound with lodged glass: roll at once, then every 12 h while it stays, 40 % rising by 15 % per
        -- 12 h up to 70 %. All chances x TetanusChanceMultiplier.
        GLASS_FIRST = 0.40, GLASS_STEP = 0.15, GLASS_MAX = 0.70, GLASS_EVERY_HOURS = 12,
        -- Other triggers:
        CRASH = 0.40,               -- a deep wound that appears while in a vehicle (a crash)
        WALK_GLASS = 0.20,          -- glass that appears in a foot while not in a vehicle (walking on glass)
        DIRTY = 0.15, DIRTY_EVERY_HOURS = 12,   -- a deep wound left unbandaged or under a dirty bandage
        LINE = "UI_EHR_Text_ThatWasANastyWoundHopeItDoesntGetInfected",
    },

    -- The Only Cure's fresh stumps (Wounds/Amputation): while a stump is neither healed nor cauterized, a roll every
    -- 12 h may start a wound infection incubation on the part above it; chance = CHANCE x the mod's wound dirtiness
    -- (0-1) x StumpInfectionChanceMultiplier. A dirtiness drop of CLEANED or more is the mod's wound cleaning.
    stump = {
        EVERY_HOURS = 12,
        CHANCE = 0.25,
        CLEANED = 0.05,
        CURED_LINE = "UI_EHR_Text_AtLeastTheInfectionWentWithIt",
    },

    stitch = {
        -- Band chances at First Aid 0 and 10, linear between; "stable" is the rest (45 % at every level).
        BANDS = { excellent = { 0.05, 0.50 }, rough = { 0.30, 0.03 }, poor = { 0.20, 0.02 } },
        CELLULITIS_CHANCE = 0.40,   -- rough or poor stitch
        VERY_POOR_INFECTION = 0.30, -- poor stitch: chance of a vanilla wound infection if the wound wasn't infected
        PAIN = { great = -5, rough = 5, poor = 12 },
        RANGE = 3,                  -- tiles to the patient for treatments on another player (Actions/Common)
    },
}
