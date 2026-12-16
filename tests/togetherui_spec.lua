-- tests/togetherui_spec.lua -- spec for the pure parts of the Listen Along window
-- (addon/WoWify/UI/Together.lua), of the pick-a-song mode of the Playlists window
-- (addon/WoWify/UI/Browser.lua) and of where TogetherWire sends its lines. The
-- frames themselves are assembled in the client and are checked in the simulator
-- and in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)), 2)
    end
end

local function assertTrue(value, message)
    if not value then error(message or "expected a true value", 2) end
end

local function Fresh()
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Together.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/TogetherWire.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Player.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Browser.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Together.lua"))("WoWify", ns)
    return ns.Together, ns
end

local function Person(name, role, hears, muted)
    return { name = name, role = role, hears = hears ~= false, muted = muted == true }
end

local function HostView()
    return {
        role = "host", host = "Thrall-Realm", canControl = true, controlOn = true, locked = false,
        people = {
            Person("Thrall-Realm", "host"), Person("Jaina-Realm", "helper"),
            Person("Anduin-Other", "listener"), Person("Sylvanas-Realm", "listener", false),
        },
        queue = { { title = "Nightsong", artist = "David", by = "Jaina-Realm" },
            { title = "Arthas", artist = "Russell", by = "" } },
        chat = {},
    }
end

-- ============================================================================
-- Names
-- ============================================================================

test("a name loses the realm it shares with the player and keeps another", function()
    local T = Fresh()
    assertEqual(T.DisplayName("Jaina-Realm", "Realm"), "Jaina")
    assertEqual(T.DisplayName("jaina-realm", "REALM"), "jaina", "case does not matter")
    assertEqual(T.DisplayName("Anduin-Other", "Realm"), "Anduin-Other")
    assertEqual(T.DisplayName("Jaina", "Realm"), "Jaina")
    assertEqual(T.DisplayName("Jaina-Realm", nil), "Jaina-Realm", "own realm unknown: nothing is cut")
    assertEqual(T.DisplayName(nil, "Realm"), "")
end)

test("two names are the same player when they agree and do not disagree on a realm", function()
    local T = Fresh()
    assertTrue(T.SameName("Me-Realm", "me-realm"))
    assertTrue(T.SameName("Me", "Me-Realm"))
    assertTrue(not T.SameName("Me-Realm", "Me-Other"))
    assertTrue(not T.SameName("Me", "You"))
    assertTrue(not T.SameName("", ""))
end)

-- ============================================================================
-- People
-- ============================================================================

test("the people rows carry tags, the no-sound mark and which one is the player", function()
    local T, ns = Fresh()
    local rows = T.PersonRows(HostView(), "Thrall-Realm", "Realm")
    assertEqual(#rows, 4)
    assertEqual(rows[1].display, "Thrall")
    assertEqual(rows[1].tag, ns.L.WOWIFY_TOGETHER_TAG_HOST)
    assertTrue(rows[1].isMe)
    assertEqual(rows[2].tag, ns.L.WOWIFY_TOGETHER_TAG_HELPER)
    assertEqual(rows[3].display, "Anduin-Other")
    assertEqual(rows[3].tag, nil)
    assertTrue(not rows[3].noSound)
    assertTrue(rows[4].noSound, "a person who cannot hear is marked")
    assertTrue(not rows[2].isMe)
end)

test("which role the player has in the session", function()
    local T = Fresh()
    local view = HostView()
    assertEqual(T.MyRole(view, "Thrall-Realm"), "host")
    view.role = "listener"
    assertEqual(T.MyRole(view, "Jaina-Realm"), "helper")
    assertEqual(T.MyRole(view, "Anduin-Other"), "listener")
    assertEqual(T.MyRole(view, "Nobody-Realm"), "listener", "a listener not in the list yet is a plain listener")
    assertEqual(T.MyRole({ role = "none", people = {} }, "Me"), "none")
end)

test("the host may make helpers and remove anyone; mute is for everyone", function()
    local T = Fresh()
    local view = HostView()
    local me = "Thrall-Realm"
    local actions = T.MenuActions(view, me, view.people[3])
    assertEqual(table.concat(actions, ","), "makeHelper,remove,mute")
    actions = T.MenuActions(view, me, view.people[2])
    assertEqual(table.concat(actions, ","), "removeHelper,remove,mute")
    local muted = Person("Anduin-Other", "listener", true, true)
    assertEqual(table.concat(T.MenuActions(view, me, muted), ","), "makeHelper,remove,unmute")
end)

test("no menu for the player's own row or the host's", function()
    local T = Fresh()
    local view = HostView()
    assertEqual(#T.MenuActions(view, "Thrall-Realm", view.people[1]), 0, "own row")
    view.role = "listener"
    assertEqual(#T.MenuActions(view, "Anduin-Other", view.people[1]), 0, "the host's row")
    assertEqual(#T.MenuActions(view, "Anduin-Other", view.people[3]), 0, "own row as a listener")
end)

test("a helper may remove listeners but not make helpers or remove another helper", function()
    local T = Fresh()
    local view = HostView()
    view.role = "listener"
    view.people[4] = Person("Sylvanas-Realm", "helper", false)
    -- Jaina (a helper) looks at Anduin (a listener) and at Sylvanas (a helper).
    assertEqual(table.concat(T.MenuActions(view, "Jaina-Realm", view.people[3]), ","), "remove,mute")
    assertEqual(table.concat(T.MenuActions(view, "Jaina-Realm", view.people[4]), ","), "mute")
end)

test("a plain listener may only mute", function()
    local T = Fresh()
    local view = HostView()
    view.role = "listener"
    assertEqual(table.concat(T.MenuActions(view, "Anduin-Other", view.people[2]), ","), "mute")
    assertEqual(table.concat(T.MenuActions(view, "Anduin-Other", view.people[4]), ","), "mute")
end)

-- ============================================================================
-- Up next, who may add, the tab
-- ============================================================================

test("the queue rows show who added a song, with the player's own as 'you'", function()
    local T, ns = Fresh()
    local rows = T.QueueRows(HostView(), "Thrall-Realm", "Realm")
    assertEqual(#rows, 2)
    assertEqual(rows[1].title, "Nightsong")
    assertEqual(rows[1].artist, "David")
    assertEqual(rows[1].by, ns.L.WOWIFY_TOGETHER_ADDED_BY:format("Jaina"))
    assertEqual(rows[2].by, "", "a song nobody added")
    local mine = HostView()
    mine.queue[1].by = "Thrall-Realm"
    assertEqual(T.QueueRows(mine, "Thrall-Realm", "Realm")[1].by,
        ns.L.WOWIFY_TOGETHER_ADDED_BY:format(ns.L.WOWIFY_TOGETHER_BY_YOU))
end)

test("a right click on an Up next row opens the queue menu only for the host, on a row of the own queue", function()
    local T = Fresh()
    local host = HostView()
    assertEqual(T.QueueMenuOpens(host, true, 1, 2), true, "the host, first row")
    assertEqual(T.QueueMenuOpens(host, true, 2, 2), true, "the host, last row")
    assertEqual(T.QueueMenuOpens(host, true, 3, 2), false, "past the player's own queue")
    assertEqual(T.QueueMenuOpens(host, true, 0, 2), false, "no row zero")
    assertEqual(T.QueueMenuOpens(host, true, 1.5, 2), false, "not a whole row")
    assertEqual(T.QueueMenuOpens(host, true, nil, 2), false, "no row")
    assertEqual(T.QueueMenuOpens(host, true, 1, 0), false, "the player's queue is empty")
    assertEqual(T.QueueMenuOpens(host, true, 1, nil), false, "the player's queue is unknown")
    assertEqual(T.QueueMenuOpens(host, false, 1, 2), false, "the queue cannot be edited")
    assertEqual(T.QueueMenuOpens(host, nil, 1, 2), false, "unknown whether it can be edited")
    local listener = HostView()
    listener.role = "listener"
    assertEqual(T.QueueMenuOpens(listener, true, 1, 2), false, "a listener")
    listener.canControl = true
    listener.people[3].role = "helper"
    assertEqual(T.QueueMenuOpens(listener, true, 1, 2), false, "a listener with control or a helper")
    assertEqual(T.QueueMenuOpens({ role = "none" }, true, 1, 2), false, "no session")
    assertEqual(T.QueueMenuOpens(nil, true, 1, 2), false, "no view")
end)

test("the Queue tab's menu is offered to other windows", function()
    local _, ns = Fresh()
    assertEqual(type(ns.Player.OpenQueueMenu), "function", "OpenQueueMenu")
    assertEqual(type(ns.Player.CanEditQueue), "function", "CanEditQueue")
end)

test("only someone who may add sees the add button", function()
    local T = Fresh()
    local view = HostView()
    assertTrue(T.CanAdd(view), "the host")
    view.role, view.canControl = "listener", false
    assertTrue(not T.CanAdd(view), "a listener while control is off")
    view.canControl = true
    assertTrue(T.CanAdd(view), "a listener while control is on, or a helper")
    assertTrue(not T.CanAdd({ role = "none", canControl = false }))
    assertTrue(not T.CanAdd({ role = "none", canControl = true }), "no session, no adding")
end)

test("the tab is lit during a session or while the window is open", function()
    local T = Fresh()
    assertTrue(T.TabLit({ role = "host" }, false))
    assertTrue(T.TabLit({ role = "listener" }, false))
    assertTrue(T.TabLit({ role = "none" }, true))
    assertTrue(not T.TabLit({ role = "none" }, false))
    assertTrue(not T.TabLit(nil, false), "before the session exists")
    assertTrue(T.TabLit(nil, true))
end)

test("the window mode comes from the view's role", function()
    local T = Fresh()
    assertEqual(T.Mode(nil), "none")
    assertEqual(T.Mode({ role = "host" }), "host")
    assertEqual(T.Mode({ role = "listener" }), "listener")
    assertEqual(T.Mode({ role = "x" }), "none")
end)

-- ============================================================================
-- Chat
-- ============================================================================

test("the chat stays pinned to the bottom unless the reader scrolled up", function()
    local T = Fresh()
    assertTrue(T.StaysPinned(0), "at the bottom")
    assertTrue(T.StaysPinned(nil), "unknown counts as the bottom")
    assertTrue(not T.StaysPinned(3), "scrolled up")
end)

test("a chat line shows its sender in the accent colour and a system line dim", function()
    local T = Fresh()
    local chat = T.ChatLine({ kind = "chat", from = "Jaina", body = "hello", text = "Jaina: hello" }, "ffd100")
    assertEqual(chat.text, "|cffffd100Jaina:|r hello")
    assertEqual(chat.dim, false)
    local sys = T.ChatLine({ kind = "join", text = "Anduin joined the listen along." }, "ffd100")
    assertEqual(sys.text, "Anduin joined the listen along.")
    assertEqual(sys.dim, true)
end)

test("the window leaves out the lines the chat frame already had", function()
    local T = Fresh()
    local log = { { seq = 1, printed = true }, { seq = 2, printed = false }, { seq = 3, printed = false } }
    local lines = T.NewLines(log, 0)
    assertEqual(#lines, 2)
    assertEqual(lines[1].seq, 2)
    lines = T.NewLines(log, 2)
    assertEqual(#lines, 1, "only what came after the last one shown")
    assertEqual(#T.NewLines(log, 3), 0)
    assertEqual(#T.NewLines(nil, 0), 0)
end)

test("a refused line says why", function()
    local T, ns = Fresh()
    assertEqual(T.RefusalText("rate"), ns.L.WOWIFY_TOGETHER_WHY_RATE)
    assertEqual(T.RefusalText("empty"), ns.L.WOWIFY_TOGETHER_WHY_EMPTY)
    assertEqual(T.RefusalText("nonsense"), ns.L.WOWIFY_TOGETHER_WHY_INVALID)
end)

-- ============================================================================
-- Placement
-- ============================================================================

test("the window opens on the side of the player the Playlists window does not", function()
    local T = Fresh()
    -- The Playlists window prefers the right when it fits; so this one goes left.
    assertEqual(T.Side(500, 820, 1920, 400, 8, "RIGHT"), "LEFT")
    assertEqual(T.Side(500, 820, 1920, 400, 8, "LEFT"), "RIGHT")
end)

test("it falls back to the Playlists window's side when the other has no room", function()
    local T = Fresh()
    assertEqual(T.Side(100, 420, 1920, 400, 8, "RIGHT"), "RIGHT", "no room on the left")
    assertEqual(T.Side(1500, 1820, 1920, 400, 8, "LEFT"), "LEFT", "no room on the right")
    assertEqual(T.Side(nil, nil, 1920, 400, 8, "RIGHT"), "RIGHT", "unknown position")
end)

-- ============================================================================
-- Where TogetherWire's lines go
-- ============================================================================

test("chat, joins, leaves and the end go to the window while it is on screen", function()
    local _, ns = Fresh()
    local W = ns.Link.TogetherWire
    for _, kind in ipairs({ "chat", "join", "leave", "end" }) do
        assertTrue(not W.ShouldPrint(kind, true), kind .. " is in the window")
        assertTrue(W.ShouldPrint(kind, false), kind .. " is printed while it is closed")
    end
    for _, kind in ipairs({ "start", "status" }) do
        assertTrue(W.ShouldPrint(kind, true), kind .. " is always printed")
    end
end)

test("a line is printed or shown in the window, never both and never neither", function()
    local _, ns = Fresh()
    local W = ns.Link.TogetherWire
    local log = W.NewLog()
    local said = {}
    local function say(text) said[#said + 1] = text end
    log:Deliver({ { kind = "start", text = "start" } }, false, say)
    log:Deliver({ { kind = "chat", text = "A: one", from = "A", body = "one" } }, false, say)
    log:Deliver({ { kind = "chat", text = "A: two", from = "A", body = "two" },
        { kind = "join", text = "B joined", name = "B" } }, true, say)
    log:Deliver({ { kind = "leave", text = "B left", name = "B" } }, false, say)
    assertEqual(table.concat(said, "|"), "start|A: one|B left", "only what the window did not take")
    assertEqual(#log.entries, 4)
    local T = Fresh()
    local shown = T.NewLines(log.entries, 0)
    assertEqual(#shown, 2, "the window shows exactly what was not printed")
    assertEqual(shown[1].body, "two")
    assertEqual(shown[2].text, "B joined")
end)

test("the session's lines start afresh with the next session", function()
    local _, ns = Fresh()
    local log = ns.Link.TogetherWire.NewLog()
    local function say() end
    log:Deliver({ { kind = "chat", text = "old", from = "A", body = "old" } }, true, say)
    log:Deliver({ { kind = "end", text = "You left." } }, true, say)
    assertEqual(log:EndText(), "You left.", "the window shows how it ended")
    assertEqual(#log.entries, 1)
    log:Deliver({ { kind = "start", text = "hosting" } }, true, say)
    assertEqual(#log.entries, 0)
    assertEqual(log:EndText(), nil)
end)

test("an end already printed is not shown again above the start button", function()
    local _, ns = Fresh()
    local log = ns.Link.TogetherWire.NewLog()
    log:Deliver({ { kind = "end", text = "Ended." } }, false, function() end)
    assertEqual(log:EndText(), nil)
end)

test("the log keeps the newest hundred lines", function()
    local _, ns = Fresh()
    local log = ns.Link.TogetherWire.NewLog()
    for i = 1, 130 do
        log:Deliver({ { kind = "chat", text = "x", from = "A", body = tostring(i) } }, true, function() end)
    end
    assertEqual(#log.entries, 100)
    assertEqual(log.entries[1].body, "31")
end)

test("the reporter's events say what happened and its lines are the same text", function()
    local _, ns = Fresh()
    local W = ns.Link.TogetherWire
    local r = W.NewReporter()
    local view = { role = "host", host = "Me-Realm", people = {}, chat = { { id = 1, from = "A", text = "hi" } },
        waiting = false }
    local events = r:Events(view)
    assertEqual(events[1].kind, "start")
    assertEqual(events[2].kind, "chat")
    assertEqual(events[2].from, "A")
    assertEqual(events[2].body, "hi")
    local r2 = W.NewReporter()
    local lines = r2:Update(view)
    assertEqual(lines[1], events[1].text)
    assertEqual(lines[2], events[2].text)
end)

-- ============================================================================
-- Pick a song (the Playlists window)
-- ============================================================================

test("outside pick mode a song row plays and in it shows the two buttons", function()
    local _, ns = Fresh()
    local B = ns.Browser
    assertEqual(B.RowAction({ type = "track" }, false), "play")
    assertEqual(B.RowAction({ type = "track" }, true), "choose")
    assertEqual(B.RowAction({ type = "index" }, true), "open", "lists still open in pick mode")
    assertEqual(B.RowAction({ type = "index" }, false), "open")
    assertEqual(B.RowAction({ type = "header" }, true), nil)
    assertEqual(B.RowAction(nil, true), nil)
end)

test("a list's Play button is hidden while picking", function()
    local _, ns = Fresh()
    assertTrue(ns.Browser.ShowPlayButton(false))
    assertTrue(not ns.Browser.ShowPlayButton(true))
end)

test("a click on a pick row lands on Add to queue, on Play now or on neither", function()
    local _, ns = Fresh()
    local B = ns.Browser
    -- From the right edge: Add to queue is 70 wide, a 6 gap, then Play now 50 wide.
    assertEqual(B.PickZone(3, 50, 70, 6), "queue")
    assertEqual(B.PickZone(70, 50, 70, 6), "queue")
    assertEqual(B.PickZone(80, 50, 70, 6), "play")
    assertEqual(B.PickZone(126, 50, 70, 6), "play")
    assertEqual(B.PickZone(130, 50, 70, 6), nil)
    assertEqual(B.PickZone(-2, 50, 70, 6), nil, "past the right edge")
    assertEqual(B.PickZone(nil, 50, 70, 6), nil)
end)

test("what the banner says after a song was chosen", function()
    local _, ns = Fresh()
    local B = ns.Browser
    assertEqual(B.PickOutcome("queue", true), ns.L.WOWIFY_PICK_ADDED)
    assertEqual(B.PickOutcome("now", true), ns.L.WOWIFY_PICK_PLAYING)
    assertEqual(B.PickOutcome("queue", false, "locked"), ns.L.WOWIFY_TOGETHER_WHY_LOCKED)
    assertEqual(B.PickOutcome("now", false, "cannotPlay"), ns.L.WOWIFY_TOGETHER_WHY_CANNOT_PLAY)
    assertEqual(B.PickOutcome("now", nil, nil, true), ns.L.WOWIFY_PICK_CANT_SHARE)
end)

test("a click that cannot play while listening says why instead of nothing", function()
    local _, ns = Fresh()
    assertEqual(ns.Browser.BlockedNotice({ listening = true, host = "Thrall-Realm" }), "Listening with Thrall-Realm")
    assertEqual(ns.Browser.BlockedNotice(nil), "Listening with ", "no state still gives a sentence")
end)

-- ============================================================================
-- The now-playing strip and the helper's switch
-- ============================================================================

test("the strip shows the song and nothing else when all is well", function()
    local T = Fresh()
    local view = HostView()
    view.song = { title = "Nightsong", artist = "David", unavailable = false, holding = false }
    local strip = T.NowStrip(view, "Realm", true)
    assertEqual(strip.title, "Nightsong")
    assertEqual(strip.artist, "David")
    assertEqual(strip.empty, false)
    assertEqual(#strip.notes, 0)
    view.song = nil
    strip = T.NowStrip(view, "Realm", true)
    assertEqual(strip.empty, true, "no song yet")
    assertEqual(strip.title, "Nothing playing yet.")
end)

test("the strip says what is in the way of a listener", function()
    local T = Fresh()
    local view = { role = "listener", host = "Thrall-Realm", people = {}, queue = {}, chat = {}, waiting = true,
        song = { title = "T", artist = "A", unavailable = true, holding = true } }
    local notes = T.NowStrip(view, "Elsewhere", false).notes
    assertEqual(notes[1], "Waiting for Thrall-Realm...")
    assertEqual(notes[2], "Spotify can't play this song")
    assertEqual(notes[3], "Waiting for your Spotify to finish what it is playing.")
    assertEqual(notes[4], "You see the session but hear nothing: connect Spotify in the WoWify app to listen")
    assertEqual(T.NowStrip(view, "Realm", false).notes[1], "Waiting for Thrall...", "own realm left off")
    local calm = { role = "listener", people = {}, song = { title = "T", artist = "" } }
    assertEqual(#T.NowStrip(calm, "R", true).notes, 0)
    -- A host never hears nothing.
    assertEqual(#T.NowStrip({ role = "host", people = {}, song = { title = "T", artist = "" } }, "R", false).notes, 0)
end)

test("a helper gets the control switch in the listener layout, a plain listener does not", function()
    local T = Fresh()
    local view = HostView()
    view.role = "listener"
    assertEqual(T.HasControlSwitch(view, "Jaina-Realm"), true, "a helper")
    assertEqual(T.HasControlSwitch(view, "Anduin-Other"), false, "a listener")
    view.role = "host"
    assertEqual(T.HasControlSwitch(view, "Thrall-Realm"), true, "the host")
    assertEqual(T.HasControlSwitch({ role = "none", people = {} }, "x"), false)
end)

test("an Up next row offers its menu only while it shows the song the queue has there", function()
    local T = Fresh()
    assertTrue(T.SameSong("Song", "Song"))
    assertTrue(T.SameSong("song", "SONG"), "case does not matter")
    assertTrue(T.SameSong("A very long tit", "A very long title indeed"), "a title cut short")
    assertTrue(T.SameSong("Up || Down", "Up | Down"), "the doubled escape character")
    assertTrue(not T.SameSong("Song", "Other"))
    assertTrue(not T.SameSong("", "Other"))
    assertTrue(T.SameSong("", ""))
    assertTrue(not T.SameSong(nil, "Song"))
end)
