local _, ns = ...

-- Logic/Budget.lua -- when a budget that only ever runs down (the link's slots for the
-- game session, the cover picture files for the UI load) is three quarters spent.
-- Pure: the notice line asks, and keeps the flag between asks.

local Budget = {}
ns.Budget = Budget

-- The share of a budget that is spent when the player is told.
Budget.THRESHOLD = 0.75

-- Budget.Check(used, size, warned) -> warnNow, warned
--
-- `warnNow` is true once: the first call with used / size at or above the threshold.
-- Pass the second result back in as `warned`; once set it stays set, so the same
-- budget never warns twice. A size that is not a positive number, or a used that is
-- not a number, never warns and leaves `warned` as it was.
function Budget.Check(used, size, warned)
    local already = warned == true
    if type(used) ~= "number" or type(size) ~= "number" or size ~= size or used ~= used or size <= 0 then
        return false, already
    end
    if already then return false, true end
    if used / size >= Budget.THRESHOLD then return true, true end
    return false, false
end
