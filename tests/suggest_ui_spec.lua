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
        Render = function(lines, highlight, first, rederive)
            h.renders[#h.renders + 1] = { lines = lines, highlight = highlight, first = first, rederive = rederive }
        end,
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
    if over.parent then
        h.opts.anchor = over.anchor
        h.d = Suggest.Create(over.parent, h.opts)
    else
        h.d = Suggest.NewController(h.opts, h.view)
    end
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

-- ---- Scrolling: the pure helpers and the controller's first-shown index ----

local function NLines(n)
    local out = {}
    for i = 1, n do out[i] = { type = "recent", text = "term " .. i } end
    return out
end

test("the mouse wheel moves the list two lines a notch and stops at both ends", function()
    local S = Fresh()
    assertEqual(S.WHEEL_LINES, 2, "two lines a notch")
    assertEqual(S.WheelFirst(5, 1, 24), 3, "up (delta +1) shows earlier lines")
    assertEqual(S.WheelFirst(1, 1, 24), 1, "stops at the top")
    assertEqual(S.WheelFirst(2, 1, 24), 1, "a notch from the second line stops at the top")
    assertEqual(S.WheelFirst(1, -1, 24), 3, "down shows later lines")
    assertEqual(S.WheelFirst(16, -1, 24), 17, "stops at the last full page: 24 lines, 8 shown, first is 17")
    assertEqual(S.WheelFirst(17, -1, 24), 17, "and stays there")
    assertEqual(S.WheelFirst(3, -3, 24), 9, "a faster wheel moves further")
end)

test("fewer lines than fit never scroll", function()
    local S = Fresh()
    assertEqual(S.WheelFirst(1, -1, 8), 1, "exactly a page")
    assertEqual(S.WheelFirst(1, -1, 3), 1, "three lines")
    assertEqual(S.WheelFirst(1, -1, 0), 1, "none")
    assertEqual(S.ClampFirst(4, 6), 1, "a stale offset is clamped")
    assertEqual(S.KeepInView(1, 5, 6), 1, "the highlight is already in view")
    assertEqual(S.Mark(8, 1), nil, "no position mark")
    assertEqual(S.Mark(3, 1), nil, "no position mark for three lines")
end)

test("a lit line is kept in view by scrolling the least that is needed", function()
    local S = Fresh()
    assertEqual(S.KeepInView(1, 8, 24), 1, "the last visible line")
    assertEqual(S.KeepInView(1, 9, 24), 2, "one past the bottom scrolls one line")
    assertEqual(S.KeepInView(5, 4, 24), 4, "one above the top scrolls one line")
    assertEqual(S.KeepInView(5, 8, 24), 5, "inside the page nothing moves")
    assertEqual(S.KeepInView(5, 0, 24), 5, "no highlight, nothing moves")
    assertEqual(S.KeepInView(17, 24, 24), 17, "the last line")
    assertEqual(S.KeepInView(1, 24, 24), 17, "Up from the top wraps to the last line, shown at the bottom")
end)

test("a click on visible row r with first line o is line o + r - 1", function()
    local S = Fresh()
    assertEqual(S.ClickIndex(1, 3), 3, "unscrolled")
    assertEqual(S.ClickIndex(9, 1), 9, "the first row of a scrolled list")
    assertEqual(S.ClickIndex(9, 8), 16, "the last row")
end)

test("the position mark shows the visible part: its size and place for 9, 16 and 24 lines", function()
    local S = Fresh()
    local track = ns.Link.Suggest.MAX_VISIBLE * S.LINE_HEIGHT
    local top, height = S.Mark(9, 1)
    assertEqual(height, 199, "9 lines: 8/9 of the track")
    assertEqual(top, 0, "at the top")
    top, height = S.Mark(9, 2)
    assertEqual(top + height, track, "the last page reaches the bottom")
    top, height = S.Mark(16, 1)
    assertEqual(height, 112, "16 lines: half the track")
    assertEqual(top, 0)
    top = S.Mark(16, 5)
    assertEqual(top, 56, "halfway down for the middle page")
    top, height = S.Mark(16, 9)
    assertEqual(top + height, track, "16 lines, last page")
    top, height = S.Mark(24, 1)
    assertEqual(height, 75, "24 lines: a third of the track")
    assertEqual(top, 0)
    top, height = S.Mark(24, 17)
    assertEqual(top + height, track, "24 lines, last page")
    top = S.Mark(24, 9)
    assertEqual(top, 75, "the middle page")
    assertEqual(S.MARK_WIDTH, 2, "two pixels wide")
end)

test("the first shown line follows the highlight and goes back to the top on new text", function()
    Fresh()
    local clock = Clock()
    local h = Host({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    assertEqual(h.last().first, 1, "starts at the top")
    for _ = 1, 9 do h.d:OnKey("DOWN"); clock.now = clock.now + 1 end
    assertEqual(h.last().highlight, 9)
    assertEqual(h.last().first, 2, "the ninth line scrolls one")
    for _ = 1, 15 do h.d:OnKey("DOWN"); clock.now = clock.now + 1 end
    assertEqual(h.last().highlight, 24)
    assertEqual(h.last().first, 17, "the last line shows at the bottom")
    h.d:OnKey("DOWN"); clock.now = clock.now + 1
    assertEqual(h.last().highlight, 0, "past the last line, none")
    assertEqual(h.last().first, 17, "the list stays where it is")
    h.d:OnKey("DOWN"); clock.now = clock.now + 1
    assertEqual(h.last().highlight, 1, "and then the first line")
    assertEqual(h.last().first, 1, "which is brought into view")
    h.d:OnKey("UP"); clock.now = clock.now + 1
    h.d:OnKey("UP"); clock.now = clock.now + 1
    assertEqual(h.last().highlight, 24, "Up from none wraps to the last line")
    assertEqual(h.last().first, 17, "shown at the bottom")
    h.box.text = "tt"
    h.d:OnTextChanged(true)
    assertEqual(h.last().first, 1, "new text goes back to the top")
    clock.done()
end)

test("the wheel scrolls the list and asks the view to find the line under the pointer", function()
    Fresh()
    local h = Host({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    h.d:OnWheel(-1)
    assertEqual(h.last().first, 3, "one notch down")
    assertEqual(h.last().rederive, true, "the hover is looked up again")
    h.d:OnWheel(-1); h.d:OnWheel(-1); h.d:OnWheel(-1); h.d:OnWheel(-1); h.d:OnWheel(-1); h.d:OnWheel(-1)
    h.d:OnWheel(-1)
    assertEqual(h.last().first, 17, "the end")
    local renders = #h.renders
    h.d:OnWheel(-1)
    assertEqual(#h.renders, renders, "nothing is drawn when the list cannot move")
    h.d:OnWheel(1)
    assertEqual(h.last().first, 15, "back up")
end)

test("the wheel does nothing on a closed list or one that fits", function()
    Fresh()
    local h = Host({ lines = NLines(5) })
    h.d:OnFocusGained()
    local renders = #h.renders
    h.d:OnWheel(-1)
    assertEqual(#h.renders, renders, "five lines fit")
    local closed = Host({ lines = NLines(20) })
    closed.d:OnWheel(-1)
    assertEqual(#closed.renders, 0, "closed")
end)

test("lines that shrink under the offset clamp it, and a valid offset is kept when lines change", function()
    Fresh()
    local h = Host({ lines = NLines(24) })
    h.d:OnFocusGained()
    h.d:OnWheel(-1); h.d:OnWheel(-1); h.d:OnWheel(-1); h.d:OnWheel(-1)
    assertEqual(h.last().first, 9)
    h.lines = NLines(20)
    h.d:Refresh()
    assertEqual(h.last().first, 9, "still valid: kept")
    h.lines = NLines(10)
    h.d:Refresh()
    assertEqual(h.last().first, 3, "10 lines, 8 shown: the last full page starts at 3")
    h.lines = NLines(5)
    h.d:Refresh()
    assertEqual(h.last().first, 1, "everything fits")
end)

test("a state change does not pull a wheel-scrolled list back to the lit line", function()
    Fresh()
    local clock = Clock()
    local h = Host({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    h.d:OnKey("DOWN"); clock.now = clock.now + 1
    h.d:OnWheel(-1); h.d:OnWheel(-1); h.d:OnWheel(-1); h.d:OnWheel(-1)
    assertEqual(h.last().first, 9, "scrolled away from the lit first line")
    h.d:Refresh("lines")
    assertEqual(h.last().first, 9, "a refresh leaves it there")
    h.d:OnKey("DOWN"); clock.now = clock.now + 1
    assertEqual(h.last().highlight, 2)
    assertEqual(h.last().first, 2, "a key brings the lit line into view again")
    clock.done()
end)

test("a click on a scrolled list picks the line at its real index", function()
    Fresh()
    local h = Host({ lines = NLines(24) })
    h.d:OnFocusGained()
    h.d:OnWheel(-1); h.d:OnWheel(-1)
    local first = h.last().first
    h.d:ClickLine(ns.Suggest.ClickIndex(first, 3))
    assertEqual(h.picks[1].text, "term " .. (first + 2), "row 3 of the scrolled list")
end)

test("the x on a scrolled recent line removes that line", function()
    Fresh()
    local h = Host({ lines = NLines(24) })
    h.d:OnFocusGained()
    h.d:OnWheel(-1); h.d:OnWheel(-1)
    h.d:RemoveLine(ns.Suggest.ClickIndex(h.last().first, 2))
    assertEqual(h.removes[1].text, "term " .. (h.last().first + 1), "row 2 of the scrolled list")
end)

test("closing the list puts it back at the top", function()
    Fresh()
    local h = Host({ lines = NLines(24) })
    h.d:OnFocusGained()
    h.d:OnWheel(-1)
    h.d:Close()
    h.d:OnFocusGained()
    assertEqual(h.last().first, 1)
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

test("a library or Spotify line is captioned by its label, and without one by its row's second line", function()
    local S = Fresh()
    local P = ns.Link.Protocol
    local _, caption = S.LineTexts({ type = "spotify", item = 0, kind = P.ROW_SONG, name = "Dancing Queen",
        sub = "ABBA", count = 230, label = "Song - ABBA" })
    assertEqual(caption, "Song - ABBA", "the label, not the artist alone")
    _, caption = S.LineTexts({ type = "library", item = 0, kind = P.ROW_PLAYLIST, name = "Mix", sub = "me",
        count = 3, label = "Playlist - me" })
    assertEqual(caption, "Playlist - me", "a library line too")
    _, caption = S.LineTexts({ type = "spotify", item = 0, kind = P.ROW_SONG, name = "Dancing Queen", sub = "ABBA",
        count = 230 })
    assertEqual(caption, "ABBA", "a line made without a label keeps the row's caption")
end)

test("suggest ui: PictureFor returns the line's cell", function()
    local S = Fresh()
    local P = ns.Link.Protocol
    local _, kind, left, right, top, bottom = S.PictureFor({ type = "spotify", item = 5, kind = P.ROW_ALBUM,
        name = "A", sub = "", art = 3, cell = 3, count = 1 })
    assertEqual(kind, "cover")
    assertEqual(table.concat({ left, right, top, bottom }, " "), "0.75 1 0 0.25", "the line's cell, not item % 16")
    _, _, left, right, top, bottom = S.PictureFor({ type = "spotify", item = 5, kind = P.ROW_ALBUM,
        name = "A", sub = "", art = 3, cell = 255, count = 1 })
    assertEqual(table.concat({ left, right, top, bottom }, " "), "0 1 0 1", "the whole file")
end)

test("a line's picture is its stored cover cell, the heart for Liked Songs, the glass for a recent search", function()
    local S = Fresh()
    local P = ns.Link.Protocol
    local path, kind, left, right, top, bottom = S.PictureFor({ type = "library", item = 5, kind = P.ROW_ALBUM,
        name = "A", sub = "", art = 3, count = 1 })
    assertEqual(path, ns.Player.ArtFilePath(3))
    assertEqual(path ~= nil, true)
    assertEqual(kind, "cover")
    local l, r, t, b = ns.Browser.CoverRect(5, nil)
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

-- ============================================================================
-- The real frame view, against a strict frame stub
-- ============================================================================
-- The harness stub accepts any call. This one knows the widget methods the
-- dropdown uses, checks the types of their arguments (a real boolean for
-- SetShown, numbers for sizes and colours, strings for text) and raises on a
-- method it does not know, so a misspelt or mistyped call fails here and not
-- on the first open in game.

local ANCHORS = { TOPLEFT = true, TOPRIGHT = true, BOTTOMLEFT = true, BOTTOMRIGHT = true, TOP = true,
    BOTTOM = true, LEFT = true, RIGHT = true, CENTER = true }
local STRATA = { BACKGROUND = true, LOW = true, MEDIUM = true, HIGH = true, DIALOG = true, FULLSCREEN = true,
    FULLSCREEN_DIALOG = true, TOOLTIP = true }
local LAYERS = { BACKGROUND = true, BORDER = true, ARTWORK = true, OVERLAY = true, HIGHLIGHT = true }

local function Check(ok, what)
    if not ok then error("bad call: " .. what, 3) end
end

local function Numbers(what, ...)
    for i = 1, select("#", ...) do
        Check(type((select(i, ...))) == "number", what .. " argument " .. i)
    end
end

local function Visible(o)
    while o do
        if not o.shown then return false end
        o = o.parent
    end
    return true
end

local function Subtree(o, out)
    out[#out + 1] = o
    for _, child in ipairs(o.children) do Subtree(child, out) end
    return out
end

local function SetShownFlag(self, value)
    if self.shown == value then return end
    local tree = Subtree(self, {})
    local before = {}
    for _, f in ipairs(tree) do before[f] = Visible(f) end
    self.shown = value
    for _, f in ipairs(tree) do
        local after = Visible(f)
        if after ~= before[f] then
            local name = after and "OnShow" or "OnHide"
            if f.scripts[name] then f.scripts[name](f) end
            for _, hook in ipairs(f.hooks[name] or {}) do hook(f) end
        end
    end
end

local Methods = { Frame = {}, Texture = {}, FontString = {} }

local function Common(kind)
    local m = Methods[kind]
    function m.SetPoint(self, point, rel, relPoint, x, y)
        Check(ANCHORS[point], "SetPoint point " .. tostring(point))
        Check(type(rel) == "table", "SetPoint relativeTo")
        if relPoint ~= nil then Check(ANCHORS[relPoint], "SetPoint relativePoint") end
        if x ~= nil then Numbers("SetPoint", x, y) end
        self.pointX, self.pointY = x, y
    end
    function m.ClearAllPoints() end
    function m.SetSize(_, w, h) Numbers("SetSize", w, h) end
    function m.SetWidth(self, w) Numbers("SetWidth", w); self.width = w end
    function m.SetHeight(self, h) Numbers("SetHeight", h); self.height = h end
    function m.Show(self) SetShownFlag(self, true) end
    function m.Hide(self) SetShownFlag(self, false) end
    function m.IsShown(self) return self.shown end
    function m.SetShown(self, value)
        Check(type(value) == "boolean", "SetShown wants a boolean, got " .. type(value))
        SetShownFlag(self, value)
    end
    function m.GetEffectiveScale() return 1 end
end
Common("Frame"); Common("Texture"); Common("FontString")

do
    local f, t, s = Methods.Frame, Methods.Texture, Methods.FontString
    function f.SetAllPoints(_, rel) Check(type(rel) == "table", "SetAllPoints") end
    function t.SetAllPoints(_, rel) Check(type(rel) == "table", "SetAllPoints") end
    function f.SetScript(self, name, fn)
        Check(type(name) == "string" and (fn == nil or type(fn) == "function"), "SetScript")
        self.scripts[name] = fn
    end
    function f.HookScript(self, name, fn)
        Check(type(name) == "string" and type(fn) == "function", "HookScript")
        self.hooks[name] = self.hooks[name] or {}
        table.insert(self.hooks[name], fn)
    end
    function f.SetFrameStrata(self, strata)
        Check(STRATA[strata], "SetFrameStrata " .. tostring(strata))
        self.strata = strata
    end
    function f.SetFixedFrameStrata(self, fixed)
        Check(type(fixed) == "boolean", "SetFixedFrameStrata")
        self.fixedStrata = fixed
    end
    function f.SetFrameLevel(self, level) Numbers("SetFrameLevel", level); self.level = level end
    function f.SetFixedFrameLevel(self, fixed)
        Check(type(fixed) == "boolean", "SetFixedFrameLevel")
        self.fixedLevel = fixed
    end
    function f.EnableMouse(self, enabled)
        Check(type(enabled) == "boolean", "EnableMouse")
        self.mouseEnabled = enabled
    end
    function f.EnableMouseWheel(self, enabled)
        Check(type(enabled) == "boolean", "EnableMouseWheel")
        self.wheelEnabled = enabled
    end
    function f.IsVisible(self) return Visible(self) end
    function f.IsMouseOver(self) return self.mouseOver == true end
    function f.CreateTexture(self, name, layer)
        Check(name == nil and LAYERS[layer], "CreateTexture " .. tostring(layer))
        return Methods.New("Texture", self)
    end
    function f.CreateFontString(self, name, layer)
        Check(name == nil and LAYERS[layer], "CreateFontString " .. tostring(layer))
        return Methods.New("FontString", self)
    end

    function t.SetColorTexture(self, r, g, b, a)
        Numbers("SetColorTexture", r, g, b)
        self.color = { r = r, g = g, b = b, a = a }
    end
    function t.SetTexture(self, path)
        Check(path == nil or type(path) == "string", "SetTexture")
        self.texture = path
    end
    function t.SetTexCoord(self, l, r, tp, b)
        Numbers("SetTexCoord", l, r, tp, b)
        self.coords = { l, r, tp, b }
    end
    function t.SetVertexColor(_, r, g, b) Numbers("SetVertexColor", r, g, b) end

    function s.SetFont(self, file, size, flags)
        Check(type(file) == "string" and type(size) == "number" and type(flags) == "string", "SetFont")
        self.font = file
    end
    function s.SetText(self, text)
        Check(type(text) == "string", "SetText wants a string, got " .. type(text))
        self.text = text
    end
    function s.SetTextColor(_, r, g, b) Numbers("SetTextColor", r, g, b) end
    function s.GetTextColor() return 1, 1, 1, 1 end
    function s.SetJustifyH(_, where) Check(where == "LEFT" or where == "CENTER" or where == "RIGHT", "SetJustifyH") end
    function s.SetWordWrap(_, wrap) Check(type(wrap) == "boolean", "SetWordWrap") end
    function s.GetStringWidth(self) return 6 * #(self.text or "") end
    s.GetUnboundedStringWidth = s.GetStringWidth
end

function Methods.New(kind, parent)
    local obj = { kind = kind, parent = parent, shown = true, children = {}, scripts = {}, hooks = {}, text = "" }
    local methods = Methods[kind]
    setmetatable(obj, { __index = function(_, key)
        local m = methods[key]
        if m then return m end
        if type(key) == "string" and key:match("^[A-Z]") then
            return function() error(kind .. ":" .. key .. " is not a method the strict stub knows", 2) end
        end
        return nil
    end })
    if kind == "Frame" and parent then table.insert(parent.children, obj) end
    return obj
end

local function StrictFrames()
    local old = rawget(_G, "CreateFrame")
    rawset(_G, "CreateFrame", function(frameType, name, parent)
        Check(frameType == "Frame" or frameType == "Button", "CreateFrame type " .. tostring(frameType))
        Check(name == nil and (parent == nil or type(parent) == "table"), "CreateFrame name/parent")
        return Methods.New("Frame", parent)
    end)
    return function() rawset(_G, "CreateFrame", old) end
end

local function MixedLines()
    local P = ns.Link.Protocol
    return {
        { type = "recent", text = "a|b" },
        { type = "library", item = 0, kind = P.ROW_PLAYLIST, name = "Deep Anvil Mix", sub = "", art = 3, count = 12 },
        { type = "library", item = 1, kind = P.ROW_ALBUM, name = "No Cover", sub = "Band", art = 0, count = 5 },
        { type = "library", item = 2, kind = P.ROW_LIKED, name = "Liked Songs", sub = "", art = 0, count = 40 },
        { type = "spotify", item = 0, kind = P.ROW_ARTIST, name = "Band", sub = "", art = 2, count = 0 },
        { type = "clear" },
    }
end

local function Recents(n)
    local out = {}
    for i = 1, n do out[i] = { type = "recent", text = "term " .. i } end
    return out
end

-- A host with the real view: returns the host, the parent and a function to put things back.
local function ViewRig(over)
    Fresh()
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "UI/Themes.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Widgets.lua"))("WoWify", ns)
    local clock = Clock()
    local restoreFrames = StrictFrames()
    local parent = CreateFrame("Frame")
    over = over or {}
    over.parent, over.anchor = parent, CreateFrame("Frame")
    over.lines = over.lines or MixedLines()
    local h = Host(over)
    h.parent, h.clock = parent, clock
    function h.dropdown() return parent.children[1] end
    function h.done()
        restoreFrames()
        clock.done()
    end
    return h
end

test("the dropdown builds no frame until there is something to show", function()
    local h = ViewRig()
    assertEqual(#h.parent.children, 0)
    h.d:OnFocusGained()
    assertEqual(#h.parent.children, 1)
    h.done()
end)

test("every kind of line is drawn: texts, covers, the x on recent lines only", function()
    local h = ViewRig()
    h.d:OnFocusGained()
    local dd = h.dropdown()
    assertEqual(dd.shown, true)
    assertEqual(dd.strata, "FULLSCREEN_DIALOG")
    assertEqual(dd.fixedStrata, true)
    assertEqual(dd.fixedLevel, true)
    assertEqual(dd.level, 10)
    assertEqual(dd.mouseEnabled, true)
    assertEqual(#dd.children, 6)
    local rows = dd.children
    assertEqual(rows[1].Name.text, "a||b", "a recent search shows escaped")
    assertEqual(rows[1].Remove.shown, true, "the x on a recent line")
    assertEqual(rows[1].Cover.texture, "Interface/Common/UI-Searchbox-Icon")
    assertEqual(rows[2].Remove.shown, false)
    assertEqual(rows[2].Name.text, "Deep Anvil Mix")
    assertEqual(rows[2].Cover.shown and rows[2].Cover.texture ~= nil, true, "a stored cover")
    assertEqual(rows[3].Cover.shown, false, "no stored cover leaves the square empty")
    assertEqual(rows[4].Cover.shown and rows[4].Cover.texture ~= nil, true, "the heart")
    assertEqual(rows[5].Name.text, "Band")
    assertEqual(rows[6].Name.text, "Clear recent searches")
    assertEqual(rows[6].Remove.shown, false)
    h.done()
end)

test("a list that holds only the Searching line draws it once there is a pickable line beside it", function()
    local lines = { { type = "searching" } }
    local h = ViewRig({ lines = lines, text = "abba", wants = true })
    h.d:OnTextChanged(true)
    assertEqual(#h.parent.children, 0, "nothing built for a list that stays closed")
    h.lines = { { type = "recent", text = "abba live" }, { type = "searching" } }
    h.d:Refresh()
    local dd = h.dropdown()
    assertEqual(#dd.children, 2)
    assertEqual(dd.children[2].Name.text, "Searching...")
    h.done()
end)

test("pointing at a line lights it and leaving puts the light out", function()
    local h = ViewRig()
    h.d:OnFocusGained()
    local row = h.dropdown().children[2]
    assertEqual(row.Hover.shown, false)
    row.scripts.OnEnter(row)
    assertEqual(row.Hover.shown, true)
    row.scripts.OnLeave(row)
    assertEqual(row.Hover.shown, false)
    row.mouseOver = true -- leaving for the x on the line is still inside it
    row.scripts.OnEnter(row)
    row.scripts.OnLeave(row)
    assertEqual(row.Hover.shown, true)
    h.done()
end)

test("the arrow keys move the light from line to line", function()
    local h = ViewRig()
    h.d:OnFocusGained()
    local rows = h.dropdown().children
    h.d:OnKey("DOWN")
    assertEqual(rows[1].Hover.shown, true)
    h.clock.now = h.clock.now + 1
    h.d:OnKey("DOWN")
    assertEqual(rows[1].Hover.shown, false)
    assertEqual(rows[2].Hover.shown, true)
    h.done()
end)

test("lines replaced by fewer and by more lines reuse the same rows", function()
    local h = ViewRig({ lines = Recents(8) })
    h.d:OnFocusGained()
    local dd = h.dropdown()
    assertEqual(#dd.children, 8)
    assertEqual(Visible(dd.children[8]), true)
    h.lines = Recents(2)
    h.d:Refresh()
    assertEqual(Visible(dd.children[2]), true)
    assertEqual(dd.children[3].shown, false)
    assertEqual(dd.children[8].shown, false)
    h.lines = MixedLines()
    h.d:Refresh()
    assertEqual(Visible(dd.children[6]), true)
    assertEqual(dd.children[7].shown, false)
    h.lines = Recents(8)
    h.d:Refresh()
    assertEqual(#dd.children, 8, "no row is made twice")
    assertEqual(Visible(dd.children[8]), true)
    assertEqual(dd.children[8].Name.text, "term 8")
    h.done()
end)

test("a list longer than the limit shows no more than the limit", function()
    local h = ViewRig({ lines = Recents(10) })
    h.d:OnFocusGained()
    assertEqual(#h.dropdown().children, ns.Link.Suggest.MAX_VISIBLE)
    h.done()
end)

test("the dropdown is as tall as its lines up to eight, with the position mark only beyond that", function()
    local h = ViewRig({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    local dd = h.dropdown()
    assertEqual(#dd.children, 8, "eight row frames, made once")
    assertEqual(dd.height, ns.Suggest.Height(8), "the height of eight lines")
    assertEqual(dd.Mark.shown, true, "more lines than fit: a mark")
    assertEqual(dd.Mark.height, 75, "a third of the track")
    h.lines = NLines(5)
    h.d:Refresh()
    assertEqual(dd.height, ns.Suggest.Height(5), "the height of five lines")
    assertEqual(dd.Mark.shown, false, "no mark when everything fits")
    h.lines = NLines(8)
    h.d:Refresh()
    assertEqual(dd.Mark.shown, false, "no mark for exactly eight")
    h.done()
end)

test("the wheel over the dropdown is taken by it and scrolls the rows it shows", function()
    local h = ViewRig({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    local dd = h.dropdown()
    assertEqual(dd.wheelEnabled, true, "the dropdown takes the wheel, so it does not reach the page under it")
    assertEqual(type(dd.scripts.OnMouseWheel), "function")
    dd.scripts.OnMouseWheel(dd, -1)
    for i = 1, 8 do assertEqual(dd.children[i].Name.text, "term " .. (i + 2), "row " .. i) end
    dd.scripts.OnMouseWheel(dd, -1); dd.scripts.OnMouseWheel(dd, -1); dd.scripts.OnMouseWheel(dd, -1)
    dd.scripts.OnMouseWheel(dd, -1); dd.scripts.OnMouseWheel(dd, -1); dd.scripts.OnMouseWheel(dd, -1)
    dd.scripts.OnMouseWheel(dd, -1)
    assertEqual(dd.children[1].Name.text, "term 17", "the last page")
    assertEqual(dd.children[8].Name.text, "term 24")
    assertEqual(-dd.Mark.pointY - ns.Suggest.PAD, 149, "the mark is at the bottom")
    dd.scripts.OnMouseWheel(dd, 1)
    assertEqual(dd.children[1].Name.text, "term 15", "and back up")
    h.done()
end)

test("a scrolled list with fewer lines hides the rows it no longer needs", function()
    local h = ViewRig({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    local dd = h.dropdown()
    dd.scripts.OnMouseWheel(dd, -1)
    h.lines = NLines(3)
    h.d:Refresh()
    assertEqual(dd.children[1].Name.text, "term 1", "back at the top")
    assertEqual(Visible(dd.children[3]), true)
    for i = 4, 8 do assertEqual(dd.children[i].shown, false, "row " .. i .. " hidden") end
    h.done()
end)

test("the lit line is drawn on the row it is on after a scroll", function()
    local h = ViewRig({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    local dd = h.dropdown()
    for _ = 1, 10 do h.d:OnKey("DOWN"); h.clock.now = h.clock.now + 1 end
    assertEqual(h.d.keys.highlight, 10)
    -- 10 lit: first is 3, so it is the eighth row.
    assertEqual(dd.children[8].Name.text, "term 10")
    assertEqual(dd.children[8].Hover.shown, true, "lit")
    assertEqual(dd.children[1].Hover.shown, false, "the old first row is not")
    dd.scripts.OnMouseWheel(dd, 1)
    assertEqual(dd.children[8].Name.text, "term 8", "scrolled up one notch: first is 1")
    assertEqual(dd.children[8].Hover.shown, false, "term 8 is not the lit line")
    assertEqual(dd.children[2].Hover.shown, false, "and the lit line is below the page: no row is lit")
    h.done()
end)

test("a press on a scrolled row picks the line at first + row, and so does its x", function()
    local h = ViewRig({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    local dd = h.dropdown()
    dd.scripts.OnMouseWheel(dd, -1)
    dd.scripts.OnMouseWheel(dd, -1)
    local row = dd.children[3]
    row.scripts.OnMouseDown(row, "LeftButton")
    assertEqual(h.picks[1].text, "term 7", "first is 5, row 3 is line 7")
    h.lines = NLines(24)
    h.d:OnFocusGained()
    dd.scripts.OnMouseWheel(dd, -1)
    local x = dd.children[2].Remove
    x.scripts.OnMouseDown(x, "LeftButton")
    assertEqual(h.removes[1].text, "term 4", "first is 3, row 2 is line 4")
    h.done()
end)

test("a wheel notch looks the pointer up again, and the line under it is the lit one", function()
    local h = ViewRig({ lines = NLines(24), text = "t" })
    h.d:OnFocusGained()
    local dd = h.dropdown()
    dd.children[1].over = true
    dd.children[3].mouseOver = true
    dd.scripts.OnMouseWheel(dd, -1)
    assertEqual(dd.children[1].Hover.shown, false, "no longer under the pointer")
    assertEqual(dd.children[3].Hover.shown, true, "the row the pointer is on")
    assertEqual(dd.children[3].Name.text, "term 5")
    h.done()
end)

test("closing hides the frame and opening again shows it without building another", function()
    local h = ViewRig()
    h.d:OnFocusGained()
    local dd = h.dropdown()
    h.d:Close()
    assertEqual(dd.shown, false)
    assertEqual(h.d:IsOpen(), false)
    h.d:OnFocusGained()
    assertEqual(dd.shown, true)
    assertEqual(#h.parent.children, 1)
    h.done()
end)

test("hiding the host's window closes the list and stops it watching", function()
    local h = ViewRig()
    h.d:OnFocusGained()
    h.parent:Hide()
    assertEqual(h.d:IsOpen(), false)
    h.clock.afters = {}
    ns.State.Set({ search = { rev = 1 } })
    assertEqual(#h.clock.afters, 0, "nothing is watched any more")
    h.done()
end)

test("hiding the window while only Searching is showing stops the wait too", function()
    local h = ViewRig({ lines = { { type = "searching" } }, text = "abba", wants = true })
    h.d:OnTextChanged(true)
    h.parent:Hide()
    assertEqual(h.clock.timers[1].cancelled, true)
    h.clock.afters = {}
    ns.State.Set({ search = { rev = 1 } })
    assertEqual(#h.clock.afters, 0)
    h.done()
end)

test("a press on a line or on its x reaches the host, and only the left button counts", function()
    local h = ViewRig()
    h.d:OnFocusGained()
    local rows = h.dropdown().children
    rows[2].scripts.OnMouseDown(rows[2], "RightButton")
    assertEqual(#h.picks, 0)
    rows[2].scripts.OnMouseDown(rows[2], "LeftButton")
    assertEqual(#h.picks, 1)
    assertEqual(h.picks[1].name, "Deep Anvil Mix")
    h.d:OnFocusGained()
    rows = h.dropdown().children
    local x = rows[1].Remove
    x.scripts.OnMouseDown(x, "LeftButton")
    assertEqual(#h.removes, 1)
    assertEqual(h.removes[1].text, "a|b")
    x.scripts.OnEnter(x)
    x.scripts.OnLeave(x)
    h.done()
end)

test("a theme change repaints an open list", function()
    local h = ViewRig()
    h.d:OnFocusGained()
    local dd = h.dropdown()
    ns.Themes.Apply("minimal")
    local bg = ns.Themes.Current().barBg
    assertEqual(dd.Bg.color.r, bg.r)
    assertEqual(dd.Bg.color.g, bg.g)
    ns.Themes.Apply("parchment")
    assertEqual(dd.Bg.color.r, ns.Themes.Current().barBg.r)
    h.done()
end)

test("the pointer is reported over the dropdown only while it shows", function()
    local h = ViewRig()
    assertEqual(h.d:IsMouseOver(), false, "not built yet")
    h.d:OnFocusGained()
    local dd = h.dropdown()
    assertEqual(h.d:IsMouseOver(), false)
    dd.mouseOver = true
    assertEqual(h.d:IsMouseOver(), true)
    h.d:Close()
    assertEqual(h.d:IsMouseOver(), false)
    h.done()
end)
