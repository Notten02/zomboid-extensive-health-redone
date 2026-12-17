---@diagnostic disable: undefined-global
-- E2E test (dev only), client side: saves the player's modData the way Lifestyle: Hobbies does
-- (client/ZLSUpdate.lua), with a stale table under our key in it.
require "PZE2E/PZE2E"

PZE2E.answer("ehrLifestyleStaleSave", function()
    local player = getPlayer()
    local data = player:getModData()
    local had = data.ExtensiveHealthRedone
    data.ExtensiveHealthRedone = { e2eStale = true, version = 1 }
    sendClientCommand(player, "LS", "SavePlayerData", { data })
    data.ExtensiveHealthRedone = had
    return { sent = true, clientHadKey = had ~= nil }
end)
