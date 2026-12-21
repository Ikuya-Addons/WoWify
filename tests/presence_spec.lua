-- tests/presence_spec.lua -- spec for addon/WoWify/Link/Presence.lua: the one
-- "companion not detected" chat line per UI load, and the status wording the
-- settings panel shows.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local STRINGS = {
    WOWIFY_PRESENCE_ALERT_WAITING = "alert waiting",
    WOWIFY_PRESENCE_ALERT_RELOAD = "alert reload",
    WOWIFY_PRESENCE_STATUS_CONNECTED = "status connected",
    WOWIFY_PRESENCE_STATUS_WAITING = "status waiting",
    WOWIFY_PRESENCE_STATUS_RELOAD = "status reload",
}

-- A fresh load of the file, as a new UI load would be. `stats` is a table the
-- test mutates to change what the fake session reports.
local function Load(db, stats)
    local ns = { Link = {}, L = STRINGS, db = db }
    ns.Link.Session = { Stats = function() return stats end }
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Link/Presence.lua"))("WoWify", ns)
    return ns
end

-- Runs fn with print captured; returns the lines printed.
local function Capture(fn)
    local lines, real = {}, print
    _G.print = function(...) lines[#lines + 1] = table.concat({ ... }, " ") end
    local ok, err = pcall(fn)
    _G.print = real
    if not ok then error(err, 0) end
    return lines
end

test("Status: connected, reload, waiting, nil", function()
    local P = Load({}, {}).Link.Presence
    assertEqual(P.Status({ connected = true, poolMissing = true }), "connected", "connected wins")
    assertEqual(P.Status({ connected = false, poolMissing = true }), "reload", "pool missing")
    assertEqual(P.Status({ connected = false }), "waiting", "plain waiting")
    assertEqual(P.Status(nil), "waiting", "nil stats")
end)

test("ShouldAlert", function()
    local P = Load({}, {}).Link.Presence
    assertEqual(P.ShouldAlert(true, "waiting", false), true, "the true case")
    assertEqual(P.ShouldAlert(nil, "reload", false), true, "nil option is on")
    assertEqual(P.ShouldAlert(false, "waiting", false), false, "disabled")
    assertEqual(P.ShouldAlert(true, "connected", false), false, "connected")
    assertEqual(P.ShouldAlert(true, "waiting", true), false, "already alerted")
end)

test("keys map a status to its strings", function()
    local P = Load({}, {}).Link.Presence
    assertEqual(P.AlertKey("waiting"), "WOWIFY_PRESENCE_ALERT_WAITING", "alert waiting")
    assertEqual(P.AlertKey("reload"), "WOWIFY_PRESENCE_ALERT_RELOAD", "alert reload")
    assertEqual(P.StatusKey("connected"), "WOWIFY_PRESENCE_STATUS_CONNECTED", "status connected")
    assertEqual(P.StatusKey("waiting"), "WOWIFY_PRESENCE_STATUS_WAITING", "status waiting")
    assertEqual(P.StatusKey("reload"), "WOWIFY_PRESENCE_STATUS_RELOAD", "status reload")
end)

test("CurrentStatus reads the session", function()
    local stats = { connected = false }
    local P = Load({}, stats).Link.Presence
    assertEqual(P.CurrentStatus(), "waiting", "waiting")
    stats.connected = true
    assertEqual(P.CurrentStatus(), "connected", "connected")
end)

test("zoning arms nothing", function()
    WowStub.Reset()
    local P = Load({}, { connected = false }).Link.Presence
    local lines = Capture(function()
        P.OnEnteringWorld(false, false)
        WowStub.AdvanceTime(60)
    end)
    assertEqual(#lines, 0, "no line after a zone change")
end)

test("login: one line after the grace period, not before", function()
    WowStub.Reset()
    local P = Load({}, { connected = false }).Link.Presence
    local lines = Capture(function()
        P.OnEnteringWorld(true, false)
        WowStub.AdvanceTime(P.GRACE_SECONDS - 1)
    end)
    assertEqual(#lines, 0, "nothing before 20 s")
    lines = Capture(function() WowStub.AdvanceTime(2) end)
    assertEqual(#lines, 1, "one line at 20 s")
    assertEqual(lines[1], "alert waiting", "waiting wording")
end)

test("not printed when connected by the time the timer fires", function()
    WowStub.Reset()
    local stats = { connected = false }
    local P = Load({}, stats).Link.Presence
    local lines = Capture(function()
        P.OnEnteringWorld(false, true)
        stats.connected = true
        WowStub.AdvanceTime(30)
    end)
    assertEqual(#lines, 0, "connected: silent")
end)

test("not printed when the option is off", function()
    WowStub.Reset()
    local P = Load({ alertNoCompanion = false }, { connected = false }).Link.Presence
    local lines = Capture(function()
        P.OnEnteringWorld(true, false)
        WowStub.AdvanceTime(30)
    end)
    assertEqual(#lines, 0, "option off: silent")
end)

test("reload wording when the slot pool is missing", function()
    WowStub.Reset()
    local P = Load({}, { connected = false, poolMissing = true }).Link.Presence
    local lines = Capture(function()
        P.OnEnteringWorld(false, true)
        WowStub.AdvanceTime(30)
    end)
    assertEqual(#lines, 1, "one line")
    assertEqual(lines[1], "alert reload", "reload wording")
end)

test("a second login-type call in the same load does not print again", function()
    WowStub.Reset()
    local P = Load({}, { connected = false }).Link.Presence
    local lines = Capture(function()
        P.OnEnteringWorld(true, false)
        WowStub.AdvanceTime(5)
        P.OnEnteringWorld(false, true)
        WowStub.AdvanceTime(60)
        P.OnEnteringWorld(true, true)
        WowStub.AdvanceTime(60)
    end)
    assertEqual(#lines, 1, "exactly one line per UI load")
end)

test("a link that drops later in the session gives no alert", function()
    WowStub.Reset()
    local stats = { connected = true }
    local P = Load({}, stats).Link.Presence
    local lines = Capture(function()
        P.OnEnteringWorld(true, false)
        WowStub.AdvanceTime(30)
        stats.connected = false
        P.OnEnteringWorld(false, false)
        WowStub.AdvanceTime(60)
    end)
    assertEqual(#lines, 0, "no late alert")
end)

test("ShouldOfferDownload: only a waiting companion after the grace period", function()
    local P = Load({}, {}).Link.Presence
    local g = P.GRACE_SECONDS
    assertEqual(P.ShouldOfferDownload("waiting", g, false), true, "waiting after grace")
    assertEqual(P.ShouldOfferDownload("waiting", g + 100, false), true, "waiting long after")
    assertEqual(P.ShouldOfferDownload("waiting", g - 1, false), false, "before grace")
    assertEqual(P.ShouldOfferDownload("waiting", 0, false), false, "at load")
    assertEqual(P.ShouldOfferDownload("reload", g + 5, false), false, "reload status")
    assertEqual(P.ShouldOfferDownload("connected", g + 5, false), false, "connected")
    assertEqual(P.ShouldOfferDownload("waiting", g + 5, true), false, "demo fixture")
    assertEqual(P.ShouldOfferDownload("waiting", nil, false), false, "unknown load time")
end)

test("DOWNLOAD_URL is the releases page", function()
    local P = Load({}, {}).Link.Presence
    assertEqual(P.DOWNLOAD_URL,
        "https://github.com/Ikuya-Addons/ikuya-addons-companion/releases/latest", "address")
end)
