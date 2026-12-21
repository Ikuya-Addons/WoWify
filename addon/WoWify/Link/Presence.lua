local _, ns = ...

-- Presence.lua -- is the companion app there? One chat line per UI load when it
-- is not, and the status wording the settings panel shows. The decisions are
-- plain functions so the headless harness can test them.

ns.Link = ns.Link or {}
local Presence = {}
ns.Link.Presence = Presence

-- Long enough for the companion to find the game window and answer the first
-- hello after a login; short enough that the line still reads as "now".
Presence.GRACE_SECONDS = 20

local ALERT_KEYS = {
    waiting = "WOWIFY_PRESENCE_ALERT_WAITING",
    reload = "WOWIFY_PRESENCE_ALERT_RELOAD",
}
local STATUS_KEYS = {
    connected = "WOWIFY_PRESENCE_STATUS_CONNECTED",
    waiting = "WOWIFY_PRESENCE_STATUS_WAITING",
    reload = "WOWIFY_PRESENCE_STATUS_RELOAD",
}

-- `stats` is what ns.Link.Session.Stats() returns.
function Presence.Status(stats)
    if stats and stats.connected then return "connected" end
    if stats and stats.poolMissing then return "reload" end
    return "waiting"
end

-- `enabled` is ns.db.alertNoCompanion: nil counts as on.
function Presence.ShouldAlert(enabled, status, alreadyAlerted)
    return enabled ~= false and status ~= "connected" and not alreadyAlerted
end

function Presence.AlertKey(status) return ALERT_KEYS[status] or ALERT_KEYS.waiting end
function Presence.StatusKey(status) return STATUS_KEYS[status] or STATUS_KEYS.waiting end

function Presence.CurrentStatus()
    return Presence.Status(ns.Link.Session and ns.Link.Session.Stats())
end

-- Where the companion is downloaded. An addon cannot open a web page, so the
-- player is shown this address to copy.
Presence.DOWNLOAD_URL = "https://github.com/Ikuya-Addons/ikuya-addons-companion/releases/latest"

local loadedAt = GetTime() -- the clock of "seconds since the UI load"

function Presence.SecondsSinceLoad()
    return GetTime() - loadedAt
end

-- Whether the player offers the download: the companion is absent (not merely
-- needing a /reload), the login grace period is over, and the demo fixture is
-- not standing in for a companion. `secondsSinceLoad` may be nil (unknown).
function Presence.ShouldOfferDownload(status, secondsSinceLoad, demoActive)
    return status == "waiting"
        and not demoActive
        and type(secondsSinceLoad) == "number"
        and secondsSinceLoad >= Presence.GRACE_SECONDS
end

local armed = false   -- the one timer of this UI load has been set
local alerted = false

-- PLAYER_ENTERING_WORLD also fires on every zone change; only a login or a
-- reload starts the clock, and only the first of them in a UI load.
function Presence.OnEnteringWorld(isInitialLogin, isReloadingUi)
    if armed or not (isInitialLogin or isReloadingUi) then return end
    armed = true
    C_Timer.After(Presence.GRACE_SECONDS, function()
        local status = Presence.CurrentStatus()
        local enabled = ns.db and ns.db.alertNoCompanion
        if Presence.ShouldAlert(enabled, status, alerted) then
            alerted = true
            print(ns.L[Presence.AlertKey(status)])
        end
    end)
end
