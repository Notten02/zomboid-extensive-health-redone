-- What the game says about a blood bag item, for its spoilage (Blood/Spoilage), the same on the server and clients.

local BloodBag = {}

-- Is the bag's spoil timer paused? From the moment it is in a powered freezer until it has fully thawed. Vanilla's
-- isFrozen() alone is not enough: it turns true only at 100 %, after 4 hours in the freezer, and a bag spoils in 2.
-- A bag taken out half frozen still has freezing time left, which also tells the server (it looks at a bag only once
-- it is carried again) that the time since its last check was spent in a freezer.
function BloodBag.isPreserved(item)
    return instanceof(item, "Food") and (item:isFrozen() or item:isFreezing() or item:getFreezingTime() > 0)
end

return BloodBag
