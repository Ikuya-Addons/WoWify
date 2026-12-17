-- tests/suggest_ui_spec.lua -- spec for the decisions of addon/WoWify/UI/Suggest.lua
-- (the suggestion dropdown under a search box): the pure helpers, and the
-- controller that decides what is shown, which line is lit, what a key or a click
-- does, and when the list closes. The controller is driven here with a fake view
-- and a fake box; the frames themselves are checked in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local ns, Suggest

local function Fresh()
    ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/SongCovers.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Search.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Suggest.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/SuggestKeys.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Player.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Browser.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Suggest.lua"))("WoWify", ns)
    Suggest = ns.Suggest
    return Suggest
end

-- A fake clock and fake timers in place of the client's, restored by done().
local function Clock()
    local clock = { now = 10, afters = {}, timers = {} }
    local oldTimer, oldTime = rawget(_G, "C_Timer"), rawget(_G, "GetTime")
    rawset(_G, "C_Timer", {
        After = function(seconds, fn)
            clock.afters[#clock.afters + 1] = { seconds = seconds, fn = fn }
        end,
        NewTimer = function(seconds, fn)
            local timer = { seconds = seconds, fn = fn, cancelled = false }
            timer.Cancel = function() timer.cancelled = true end
            clock.timers[#clock.timers + 1] = timer
            return timer
        end,
    })
    rawset(_G, "GetTime", function() return clock.now end)
    -- Runs the oldest waiting After callback.
    function clock.runNext()
        local entry = table.remove(clock.afters, 1)
        entry.fn()
        return entry
    end
    function clock.done()
        rawset(_G, "C_Timer", oldTimer)
        rawset(_G, "GetTime", oldTime)
    end
    return clock
end

-- A host: a box, a view that records what it was told, and the options.
local function Host(over)
    over = over or {}
    local h = { picks = {}, removes = {}, clears = 0, renders = {}, hides = 0, getCalls = {} }
    h.box = {
        text = over.text or "", focus = false,
        GetText = function(self) return self.text end,
        HasFocus = function(self) return self.focus end,
        ClearFocus = function(self) self.focus = false; self.cleared = (self.cleared or 0) + 1 end,
        SetFocus = function(self) self.focus = true; self.focused = (self.focused or 0) + 1 end,
    }
    h.lines = over.lines or { { type = "recent", text = "alpha" }, { type = "recent", text = "beta" },
        { type = "clear" } }
    h.enabled = over.enabled ~= false
    h.wants = over.wants == true
    h.over = false
    h.view = {
        Render = function(lines, highlight) h.renders[#h.renders + 1] = { lines = lines, highlight = highlight } end,
        Hide = function() h.hides = h.hides + 1 end,
        MouseOver = function() return h.over end,
    }
    h.opts = {
        box = h.box,
        getLines = function(typed, gaveUp)
            h.getCalls[#h.getCalls + 1] = { typed = typed, gaveUp = gaveUp }
            return h.lines
        end,
        isEnabled = function() return h.enabled end,
        wantsSpotify = function() return h.wants end,
        onPick = function(line) h.picks[#h.picks + 1] = line end,
        onRemove = function(line) h.removes[#h.removes + 1] = line end,
        onClear = function() h.clears = h.clears + 1 end,
    }
    h.d = Suggest.NewController(h.opts, h.view)
    function h.last() return h.renders[#h.renders] end
    return h
end

test("the dropdown is no taller than its lines and padding", function()
    local S = Fresh()
    assertEqual(S.Height(0), 0)
    assertEqual(S.Height(3), 88)
    assertEqual(S.Height(8), 228)
end)

test("a lost focus closes the list only when the box is not focused and the mouse is not on the list", function()
    local S = Fresh()
    assertEqual(S.CloseCheck(true, false, 0), "keep")
    assertEqual(S.CloseCheck(false, false, 0), "close")
    assertEqual(S.CloseCheck(false, true, 0), "recheck")
    assertEqual(S.CloseCheck(false, true, 3), "recheck")
    assertEqual(S.CloseCheck(false, true, 4), "close")
end)

test("only the words up and down are arrows, in any case", function()
    local S = Fresh()
    assertEqual(S.ArrowKey("UP"), "up")
    assertEqual(S.ArrowKey("Down"), "down")
    assertEqual(S.ArrowKey("down"), "down")
    assertEqual(S.ArrowKey("LEFT"), nil)
    assertEqual(S.ArrowKey("ENTER"), nil)
    assertEqual(S.ArrowKey(nil), nil)
end)

test("the same arrow at the same instant is one press", function()
    local S = Fresh()
    assertEqual(S.SameArrow(10, "up", 10, "up"), true)
    assertEqual(S.SameArrow(10, "up", 10, "down"), false)
    assertEqual(S.SameArrow(10, "up", 10.02, "up"), false)
    assertEqual(S.SameArrow(nil, nil, 10, "up"), false)
end)

test("a pipe in a saved search is doubled for display", function()
    local S = Fresh()
    assertEqual(S.Escaped("a|b"), "a||b")
    assertEqual(S.Escaped("plain"), "plain")
end)

test("the three suggestion strings exist", function()
    Fresh()
    assertEqual(ns.L.WOWIFY_SUGGEST_SEARCHING, "Searching...")
    assertEqual(ns.L.WOWIFY_SUGGEST_CLEAR, "Clear recent searches")
    assertEqual(ns.L.WOWIFY_SUGGEST_REMOVE_TIP, "Remove from recent searches")
end)

test("the give-up time is read from the builder, not copied", function()
    local S = Fresh()
    assertEqual(S.GiveUpSeconds(), ns.Link.Suggest.GIVE_UP_SECONDS)
    ns.Link.Suggest.GIVE_UP_SECONDS = 3
    assertEqual(S.GiveUpSeconds(), 3)
end)

test("focusing the box asks for the lines of the empty text and shows them", function()
    local S = Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    assertEqual(#h.getCalls, 1)
    assertEqual(h.getCalls[1].typed, "")
    assertEqual(h.getCalls[1].gaveUp, false)
    assertEqual(h.d:IsOpen(), true)
    assertEqual(h.last().lines, h.lines)
    assertEqual(h.last().highlight, 0)
    clock.done()
    assertEqual(S ~= nil, true)
end)

test("typed text is given to the builder with the pipe escape undone", function()
    Fresh()
    local clock = Clock()
    local h = Host({ text = "a||b" })
    h.d:OnTextChanged(true)
    assertEqual(h.getCalls[1].typed, "a|b")
    clock.done()
end)

test("text set by code does not touch the list", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnTextChanged(false)
    assertEqual(#h.getCalls, 0)
    assertEqual(h.d:IsOpen(), false)
    clock.done()
end)

test("typing reopens a list the player closed", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    assertEqual(h.d:OnEscape(), true)
    assertEqual(h.d:IsOpen(), false)
    h.d:OnTextChanged(true)
    assertEqual(h.d:IsOpen(), true)
    clock.done()
end)

test("Down lights the first line and wraps past the last, Up goes back", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:OnKey("DOWN"); clock.now = clock.now + 1
    assertEqual(h.last().highlight, 1)
    h.d:OnKey("down"); clock.now = clock.now + 1
    h.d:OnKey("Down"); clock.now = clock.now + 1
    assertEqual(h.last().highlight, 3)
    h.d:OnKey("DOWN"); clock.now = clock.now + 1
    assertEqual(h.last().highlight, 0, "past the last line, none")
    h.d:OnKey("UP"); clock.now = clock.now + 1
    assertEqual(h.last().highlight, 3, "Up from none goes to the last line")
    clock.done()
end)

test("a second delivery of the same arrow at the same instant moves nothing", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:OnKey("DOWN")
    h.d:OnKey("DOWN")
    assertEqual(h.last().highlight, 1)
    clock.now = clock.now + 0.05
    h.d:OnKey("DOWN")
    assertEqual(h.last().highlight, 2)
    clock.done()
end)

test("keys that are not arrows are left alone", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    local count = #h.renders
    assertEqual(h.d:OnKey("A"), false)
    assertEqual(h.d:OnKey("ENTER"), false)
    assertEqual(#h.renders, count)
    clock.done()
end)

test("Down on a closed list with lines opens it", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:OnEscape()
    h.d:OnKey("DOWN")
    assertEqual(h.d:IsOpen(), true)
    clock.done()
end)

test("Escape closes an open list and keeps the focus, the second one is left to the window", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.box.focus = true
    h.d:OnFocusGained()
    assertEqual(h.d:OnEscape(), true)
    assertEqual(h.box.focus, true, "focus kept")
    assertEqual(h.d:IsOpen(), false)
    assertEqual(h.d:OnEscape(), false, "second Escape is not consumed")
    clock.done()
end)

test("Enter on a lit line picks it and says the key was handled", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:OnKey("DOWN")
    assertEqual(h.d:OnEnter(), true)
    assertEqual(#h.picks, 1)
    assertEqual(h.picks[1].text, "alpha", "the raw text of the recent line")
    assertEqual(h.d:IsOpen(), false)
    clock.done()
end)

test("Enter with no lit line closes the list and leaves the search to the window", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    assertEqual(h.d:OnEnter(), false)
    assertEqual(#h.picks, 0)
    assertEqual(h.d:IsOpen(), false)
    clock.done()
end)

test("Enter on the Clear line clears the recents and does not pick", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:OnKey("UP")
    assertEqual(h.last().highlight, 3)
    assertEqual(h.d:OnEnter(), true)
    assertEqual(h.clears, 1)
    assertEqual(#h.picks, 0)
    clock.done()
end)

test("a click on a line picks it, closes the list and takes the focus off the box", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.box.focus = true
    h.d:OnFocusGained()
    h.d:ClickLine(2)
    assertEqual(#h.picks, 1)
    assertEqual(h.picks[1].text, "beta")
    assertEqual(h.d:IsOpen(), false)
    assertEqual(h.box.focus, false)
    clock.done()
end)

test("a click on a line that is not there does nothing", function()
    Fresh()
    local clock = Clock()
    local h = Host({ lines = { { type = "recent", text = "alpha" }, { type = "searching" } } })
    h.d:OnFocusGained()
    h.d:ClickLine(2)
    h.d:ClickLine(0)
    h.d:ClickLine(9)
    assertEqual(#h.picks, 0)
    assertEqual(h.d:IsOpen(), true)
    clock.done()
end)

test("the x on a recent line removes it, refreshes and gives the box its focus back", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    local calls = #h.getCalls
    h.d:RemoveLine(1)
    assertEqual(#h.removes, 1)
    assertEqual(h.removes[1].text, "alpha")
    assertEqual(#h.getCalls, calls + 1, "the lines are asked for again")
    assertEqual(h.box.focus, true)
    clock.done()
end)

test("the x acts only on a recent line", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:RemoveLine(3)
    assertEqual(#h.removes, 0)
    clock.done()
end)

test("a click on the Clear line clears the recents and gives the box its focus back", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:ClickLine(3)
    assertEqual(h.clears, 1)
    assertEqual(#h.picks, 0)
    assertEqual(h.box.focus, true)
    clock.done()
end)

test("nothing is shown while the player cannot search", function()
    Fresh()
    local clock = Clock()
    local h = Host({ enabled = false })
    h.d:OnFocusGained()
    h.d:OnTextChanged(true)
    assertEqual(h.d:IsOpen(), false)
    assertEqual(#h.renders, 0)
    assertEqual(#h.getCalls, 0)
    clock.done()
end)

test("an open list that stops being allowed closes", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.enabled = false
    h.d:Refresh()
    assertEqual(h.d:IsOpen(), false)
    assertEqual(h.hides > 0, true)
    clock.done()
end)

test("a closed list watches nothing and an open one watches search and library until it closes", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    local function Watching()
        local before = #h.getCalls
        ns.State.Set({ search = { rev = (h.rev or 0) + 1 } })
        h.rev = (h.rev or 0) + 1
        return #clock.afters > 0, before
    end
    assertEqual((Watching()), false, "never opened")
    h.d:OnFocusGained()
    clock.afters = {}
    assertEqual((Watching()), true, "open: a search change is noticed")
    clock.runNext()
    ns.State.Set({ library = { rev = 5 } })
    assertEqual(#clock.afters, 1, "the library too")
    h.d:Close()
    clock.afters = {}
    assertEqual((Watching()), false, "closed again")
    clock.done()
end)

test("several state changes in one go give one refresh on the next frame", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    clock.afters = {}
    local calls = #h.getCalls
    ns.State.Set({ search = { rev = 1 } })
    ns.State.Set({ library = { rev = 1 } })
    ns.State.Set({ search = { rev = 2 } })
    assertEqual(#clock.afters, 1)
    assertEqual(clock.afters[1].seconds, 0)
    clock.runNext()
    assertEqual(#h.getCalls, calls + 1)
    clock.done()
end)

test("a refresh queued before the list closed does nothing", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    clock.afters = {}
    ns.State.Set({ search = { rev = 1 } })
    h.d:Close()
    local calls = #h.getCalls
    clock.runNext()
    assertEqual(#h.getCalls, calls)
    assertEqual(h.d:IsOpen(), false)
    clock.done()
end)

test("the highlight stays on its line when the lines are refreshed", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:OnKey("DOWN")
    clock.afters = {}
    ns.State.Set({ search = { rev = 1 } })
    clock.runNext()
    assertEqual(h.last().highlight, 1)
    clock.done()
end)

test("a list holding only the Searching line stays closed and opens when pickable lines arrive", function()
    Fresh()
    local clock = Clock()
    local h = Host({ text = "abba", wants = true, lines = { { type = "searching" } } })
    h.d:OnTextChanged(true)
    assertEqual(h.d:IsOpen(), false)
    h.lines = { { type = "spotify", name = "Abba", item = 0 }, { type = "spotify", name = "Abba 2", item = 1 } }
    clock.afters = {}
    ns.State.Set({ search = { rev = 1 } })
    clock.runNext()
    assertEqual(h.d:IsOpen(), true)
    assertEqual(h.last().lines, h.lines)
    clock.done()
end)

test("a list the player closed does not reopen when lines arrive", function()
    Fresh()
    local clock = Clock()
    local h = Host({ text = "abba", wants = true })
    h.d:OnTextChanged(true)
    h.d:OnEscape()
    h.lines = { { type = "spotify", name = "Abba", item = 0 } }
    h.d:Refresh()
    assertEqual(h.d:IsOpen(), false)
    clock.done()
end)

test("a lost focus is looked at once, shortly after, and a regained focus keeps the list", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.box.focus = true
    h.d:OnFocusGained()
    clock.afters = {}
    h.box.focus = false
    h.d:OnFocusLost()
    assertEqual(#clock.afters, 1)
    assertEqual(clock.afters[1].seconds, Suggest.CLOSE_DELAY_SECONDS)
    h.box.focus = true
    clock.runNext()
    assertEqual(h.d:IsOpen(), true)
    assertEqual(#clock.afters, 0, "nothing more is scheduled")
    clock.done()
end)

test("a lost focus with nothing on the list closes it", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:OnFocusLost()
    clock.runNext()
    assertEqual(h.d:IsOpen(), false)
    clock.done()
end)

test("a lost focus with the mouse on the list is rechecked up to the limit and then closes", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.over = true
    h.d:OnFocusLost()
    clock.runNext()
    for _ = 1, Suggest.MAX_RECHECKS do
        assertEqual(h.d:IsOpen(), true)
        assertEqual(#clock.afters, 1)
        assertEqual(clock.afters[1].seconds, Suggest.RECHECK_SECONDS)
        clock.runNext()
    end
    assertEqual(h.d:IsOpen(), false)
    assertEqual(#clock.afters, 0)
    clock.done()
end)

test("a newer focus loss drops the older check", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusGained()
    h.d:OnFocusLost()
    h.d:OnFocusGained()
    h.d:OnFocusLost()
    local first = table.remove(clock.afters, 1)
    first.fn()
    assertEqual(h.d:IsOpen(), true, "the older check is dropped")
    clock.runNext()
    assertEqual(h.d:IsOpen(), false)
    clock.done()
end)

test("a lost focus on a closed list schedules nothing", function()
    Fresh()
    local clock = Clock()
    local h = Host()
    h.d:OnFocusLost()
    assertEqual(#clock.afters, 0)
    clock.done()
end)

test("typing a Spotify search starts one give-up timer and the next keystroke replaces it", function()
    Fresh()
    local clock = Clock()
    local h = Host({ text = "ab", wants = true })
    h.d:OnTextChanged(true)
    assertEqual(#clock.timers, 1)
    assertEqual(clock.timers[1].seconds, ns.Link.Suggest.GIVE_UP_SECONDS)
    h.d:OnTextChanged(true)
    assertEqual(#clock.timers, 2)
    assertEqual(clock.timers[1].cancelled, true)
    assertEqual(clock.timers[2].cancelled, false)
    clock.done()
end)

test("no give-up timer runs when Spotify is not being asked", function()
    Fresh()
    local clock = Clock()
    local h = Host({ text = "ab", wants = false })
    h.d:OnTextChanged(true)
    assertEqual(#clock.timers, 0)
    clock.done()
end)

test("when the give-up timer fires the lines are asked for again with gaveUp", function()
    Fresh()
    local clock = Clock()
    local h = Host({ text = "ab", wants = true })
    h.d:OnTextChanged(true)
    assertEqual(h.getCalls[1].gaveUp, false)
    clock.timers[1].fn()
    assertEqual(h.getCalls[#h.getCalls].gaveUp, true)
    h.d:OnTextChanged(true)
    assertEqual(h.getCalls[#h.getCalls].gaveUp, false, "a new keystroke starts over")
    clock.done()
end)

test("closing the list cancels the give-up timer", function()
    Fresh()
    local clock = Clock()
    local h = Host({ text = "ab", wants = true })
    h.d:OnTextChanged(true)
    h.d:Close()
    assertEqual(clock.timers[1].cancelled, true)
    clock.done()
end)

test("a theme token is the only colour source: the file holds no colour literal", function()
    Fresh()
    local path = WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Suggest.lua"
    local f = assert(io.open(path, "rb"))
    local source = f:read("*a")
    f:close()
    assertEqual(source:find("SetColorTexture%(%s*[%d%.]+%s*,") == nil, true, "SetColorTexture with numbers")
    assertEqual(source:find("SetPropagateKeyboardInput", 1, true) == nil, true, "no key propagation")
    assertEqual(source:find("OnUpdate", 1, true) == nil, true, "no OnUpdate")
end)

test("a line is named and captioned the way its row is in the lists", function()
    local S = Fresh()
    local P = ns.Link.Protocol
    local name, caption = S.LineTexts({ type = "recent", text = "a|b" })
    assertEqual(name, "a||b", "a recent search is shown escaped")
    assertEqual(caption, "")
    assertEqual((S.LineTexts({ type = "searching" })), "Searching...")
    assertEqual((S.LineTexts({ type = "clear" })), "Clear recent searches")
    name, caption = S.LineTexts({ type = "library", item = 2, kind = P.ROW_PLAYLIST, name = "Deep Anvil Mix",
        sub = "", art = 0, count = 12 })
    assertEqual(name, "Deep Anvil Mix")
    assertEqual(caption, ns.Browser.RowTexts({ type = "index", kind = P.ROW_PLAYLIST, name = "Deep Anvil Mix",
        sub = "", count = 12 }).bottom)
    name, caption = S.LineTexts({ type = "spotify", item = 0, kind = P.ROW_ARTIST, name = "Band", sub = "",
        art = 0, count = 0 })
    assertEqual(name, "Band")
    assertEqual(caption, ns.Browser.RowTexts({ type = "index", search = true, kind = P.ROW_ARTIST,
        name = "Band", sub = "", count = 0 }).bottom)
end)

test("a line's picture is its stored cover cell, the heart for Liked Songs, the glass for a recent search", function()
    local S = Fresh()
    local P = ns.Link.Protocol
    local path, kind, left, right, top, bottom = S.PictureFor({ type = "library", item = 5, kind = P.ROW_ALBUM,
        name = "A", sub = "", art = 3, count = 1 })
    assertEqual(path, ns.Player.ArtFilePath(3))
    assertEqual(path ~= nil, true)
    assertEqual(kind, "cover")
    local l, r, t, b = ns.Browser.CoverCell(5, P.COVER_SHEET_SIDE)
    assertEqual(left == l and right == r and top == t and bottom == b, true, "the cell of item 5")
    path, kind = S.PictureFor({ type = "library", item = 0, kind = P.ROW_LIKED, name = "Liked Songs", sub = "",
        art = 0, count = 3 })
    assertEqual(kind, "icon")
    assertEqual(path ~= nil, true)
    assertEqual(S.PictureFor({ type = "spotify", item = 1, kind = P.ROW_ALBUM, name = "A", sub = "", art = 0,
        count = 1 }), nil, "no stored cover leaves the square empty")
    path, kind = S.PictureFor({ type = "recent", text = "x" })
    assertEqual(path, "Interface/Common/UI-Searchbox-Icon")
    assertEqual(kind, "glass")
    assertEqual(S.PictureFor({ type = "clear" }), nil)
    assertEqual(S.PictureFor({ type = "searching" }), nil)
end)
