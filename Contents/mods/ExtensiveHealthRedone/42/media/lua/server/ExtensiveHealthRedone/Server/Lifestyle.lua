-- Lifestyle: Hobbies (an optional mod, id LifestyleHobbies) beside us, on the authority. Checked against v0.4.1.0.b.
--
-- Lifestyle keeps its state in the client's copy of the player's modData and uploads the whole table to the server
-- to have it saved: client/ZLSUpdate.lua and others call sendClientCommand(character, "LS", "SavePlayerData",
-- {character:getModData()}), on a game-time timer (sandbox LS.ModdataUpdate, no "off") and after some of its own
-- changes, in single player too. Its handler (server/LSservercommands.lua) writes every key back:
-- `for k, v in pairs(data) do playerData[k] = v end`. Command arguments arrive as a copy, so every table in the
-- player's modData is replaced by a snapshot, ours included: the game would save a copy nothing simulates.
--
-- So each of its saves asks the runtime to put our state back (Runtime.restoreSaved). Nothing of Lifestyle's is
-- changed, and other mods' modData is not protected. Without Lifestyle the command never arrives.
-- An MP client loads this file too and stops at the first line.

if isClient() then
    return
end

local Env = require "ExtensiveHealthRedone/Game/Env"
local Runtime = require "ExtensiveHealthRedone/Server/Runtime"

-- The runtime's tag, so this line and the restore warning read alike in a log.
local log = Env.logger("Server")

local Lifestyle = {}

Lifestyle.MOD_ID = "LifestyleHobbies"
Lifestyle.NAME = "Lifestyle: Hobbies"
-- Its network module and the command that writes the client's modData over the server's.
Lifestyle.MODULE = "LS"
Lifestyle.SAVE_COMMAND = "SavePlayerData"

-- Lifestyle is enabled in this game. A save has its own mod list, so this is asked at play time.
function Lifestyle.active()
    local mods = getActivatedMods()
    return mods:contains(Lifestyle.MOD_ID) or mods:contains("\\" .. Lifestyle.MOD_ID)
end

-- One line in the log at the start of a game with Lifestyle, so a bug report shows it. Returns whether it is enabled.
function Lifestyle.announce()
    if not Lifestyle.active() then
        return false
    end
    log:info(Lifestyle.NAME, "is enabled: each of its saves rewrites the player's mod data.",
        "The health state is put back after every one; other mods' data is not protected.")
    return true
end

-- Our listener may run before or after Lifestyle's for the same command, so the runtime checks on the next tick.
Events.OnClientCommand.Add(function(module, command)
    if module == Lifestyle.MODULE and command == Lifestyle.SAVE_COMMAND then
        Runtime.restoreSaved(Lifestyle.NAME)
    end
end)

return Lifestyle
