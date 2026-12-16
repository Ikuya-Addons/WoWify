-- tests/widgets_spec.lua -- spec for addon/WoWify/UI/Widgets.lua, run by
-- tests/run.lua under tools/test.ps1. It covers only
-- the pure helpers, since frame assembly needs a client -- every
-- CreateXxx constructor is frame assembly and is checked in the UIForever
-- simulator instead. Only ns.Widgets.Truncate is pure
-- enough to test headlessly, so that is all this file exercises --
-- with one deliberate, narrow exception (see "AttachThemeAutoRestyle
-- subscribes only when effectively visible" below), added to
-- pin down a real bug: that one test does call a real
-- CreateXxx constructor, but only to observe how many times it calls
-- ns.Themes.Subscribe (via a spy), never anything about actual rendering.
--
-- Long text ("a track title or artist far longer than the frame...
-- including CJK text"): the three tests below marked for it are the
-- pinned coverage for that case.

-- Loads a brand-new copy of Widgets.lua into a brand-new namespace table,
-- same FreshThemes/FreshState pattern as tests/themes_spec.lua and
-- tests/state_spec.lua. Widgets.lua's module body only ever defines
-- functions (it touches no WoW API at load time -- every CreateXxx body
-- runs only when called, and this spec never calls one), so dofile'ing it
-- under the headless stub is safe even though the stub does not model
-- GameTooltip, NineSliceUtil, or any other frame-assembly API Widgets.lua's
-- constructors use internally.
local function FreshWidgets()
    local ns = {}
    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Widgets.lua"))
    chunk("WoWify", ns)
    return ns.Widgets
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

-- A duck-typed stand-in for a real FontString: Truncate's contract only ever
-- calls :SetText(text) then :GetStringWidth() on the object it's handed, per
-- the design (use the client's own text-measuring, GetStringWidth). This
-- fake measures by byte length, not a real font's metrics -- Truncate must
-- not care, since it never looks at the string itself to decide whether
-- something fits, only at what this object reports back.
local function FakeFontString(widthPerByte)
    local fs = { text = "", calls = 0 }
    function fs:SetText(text)
        self.text = text or ""
        self.calls = self.calls + 1
    end
    function fs:GetStringWidth()
        return #self.text * widthPerByte
    end
    return fs
end

-- A fontString stand-in that errors if touched at all -- used to prove the
-- zero/nil-width short-circuit never measures anything (see that test).
local function PoisonFontString()
    return setmetatable({}, {
        __index = function()
            error("Truncate must not touch fontString when maxWidth is nil or <= 0")
        end,
    })
end

-- Returns true if `s` is complete, valid UTF-8 with no truncated multi-byte
-- sequence at the end. Written independently of Widgets.lua's own UTF-8
-- handling (same black-box philosophy as tests/themes_spec.lua's retyped
-- TOKENS table) so a bug shared between implementation and spec can't hide
-- a real failure from this test.
local function IsCompleteUtf8(s)
    local i = 1
    local len = #s

    while i <= len do
        local b = s:byte(i)
        local extra

        if b < 0x80 then
            extra = 0
        elseif b >= 0xF0 then
            extra = 3
        elseif b >= 0xE0 then
            extra = 2
        elseif b >= 0xC0 then
            extra = 1
        else
            return false -- a stray continuation byte with no lead byte
        end

        if i + extra > len then
            return false -- a lead byte whose continuation bytes were cut off
        end

        for k = 1, extra do
            local continuation = s:byte(i + k)
            if continuation < 0x80 or continuation >= 0xC0 then
                return false -- not a valid continuation byte
            end
        end

        i = i + extra + 1
    end

    return true
end

test("Truncate leaves a short string untouched", function()
    local Widgets = FreshWidgets()
    local fontString = FakeFontString(1) -- "Invincible" = 10 bytes wide at this scale

    local result, wasTruncated = Widgets.Truncate("Invincible", 200, fontString)

    assertEqual(result, "Invincible", "a string that already fits should come back unchanged")
    assertEqual(wasTruncated, false, "a string that fits should not report truncation")
end)

test("Truncate returns the input unchanged when it exactly fits the width", function()
    local Widgets = FreshWidgets()
    local fontString = FakeFontString(1)

    -- "Hello" is 5 bytes; at 1 unit/byte its width is exactly the budget -- the boundary
    -- case for a "<=" vs "<" fit test.
    local result, wasTruncated = Widgets.Truncate("Hello", 5, fontString)

    assertEqual(result, "Hello", "a string exactly at the width budget must not be cut")
    assertEqual(wasTruncated, false, "an exact fit is not a truncation")
end)

test("Truncate ellipsises a long string and reports wasTruncated", function()
    local Widgets = FreshWidgets()
    local fontString = FakeFontString(1)
    local longTitle = "Wrath of the Lich King Soundtrack: Invincible (Extended Mix)"

    local result, wasTruncated = Widgets.Truncate(longTitle, 20, fontString)

    assertEqual(wasTruncated, true, "a string wider than the budget must report truncation")
    assert(#result <= 20, "the truncated result must fit the measured width budget")
    assertEqual(result:sub(-3), "...", "a truncated result must end with the ellipsis")
    assert(#result < #longTitle, "the truncated result must be shorter than the original")
end)

-- CJK text is wider per character and must never be cut mid-character.
test("Truncate handles multi-byte UTF-8 without splitting a character", function()
    local Widgets = FreshWidgets()
    local fontString = FakeFontString(1)
    -- Ten repetitions of two 3-byte CJK characters ("you" "hao") = 60 bytes total.
    local text = string.rep("\228\189\160\229\165\189", 10)

    local result, wasTruncated = Widgets.Truncate(text, 20, fontString)

    assertEqual(wasTruncated, true, "a CJK string far wider than the budget must be truncated")
    assertEqual(result:sub(-3), "...", "a truncated result must end with the ellipsis")

    local withoutEllipsis = result:sub(1, -4)
    assert(IsCompleteUtf8(withoutEllipsis),
        "must never cut a multi-byte UTF-8 character in half: " .. result)
end)

test("Truncate on a zero or nil width returns the input unchanged", function()
    local Widgets = FreshWidgets()
    local longTitle = "Wrath of the Lich King Soundtrack: Invincible (Extended Mix)"

    local resultNilWidth, wasTruncatedNilWidth = Widgets.Truncate(longTitle, nil, PoisonFontString())
    assertEqual(resultNilWidth, longTitle, "a nil width must return the input unchanged")
    assertEqual(wasTruncatedNilWidth, false, "a nil width is never a truncation")

    local resultZeroWidth, wasTruncatedZeroWidth = Widgets.Truncate(longTitle, 0, PoisonFontString())
    assertEqual(resultZeroWidth, longTitle, "a zero width must return the input unchanged")
    assertEqual(wasTruncatedZeroWidth, false, "a zero width is never a truncation")

    local resultNegativeWidth = Widgets.Truncate(longTitle, -5, PoisonFontString())
    assertEqual(resultNegativeWidth, longTitle, "a negative width must also return the input unchanged")
end)

test("Truncate never measures when maxWidth short-circuits (fontString untouched)", function()
    local Widgets = FreshWidgets()

    -- PoisonFontString errors if Truncate so much as reads a field off it. The three
    -- calls above already prove this implicitly; this test makes the guarantee explicit
    -- and named on its own, in case a future edit reorders the guard checks.
    local ok = pcall(Widgets.Truncate, "anything", 0, PoisonFontString())
    assertEqual(ok, true, "Truncate must short-circuit before ever touching fontString")
end)

-- ============================================================================
-- AttachThemeAutoRestyle subscribes only when effectively visible
--
-- AttachThemeAutoRestyle's bootstrap
-- used to check frame:IsShown() (the frame's own flag, true by default
-- regardless of any hidden ancestor). UI/Player.lua builds the player window's
-- children while the window itself is still hidden -- every one of those
-- children is IsShown() == true from the moment CreateFrame returns it, no
-- OnShow ever fires to correct that (the child itself is never Hidden), and
-- the widget would hold a live theme subscription against a window nobody
-- can see -- directly against this file's own "a hidden widget must not
-- hold a live subscription" rule. The fix reads frame:IsVisible() instead
-- (effective, ancestor-aware) -- these two tests pin that down.
--
-- This is the one place in this spec that calls a real CreateXxx
-- constructor rather than only ns.Widgets.Truncate (see this file's header
-- comment for why that's still in bounds here): Themes.lua must be loaded
-- for real, into the same namespace as Widgets.lua, so there is a real
-- ns.Themes.Subscribe to spy on -- loadfile'ing both, like
-- tests/themes_spec.lua's own FreshThemes(), is the established pattern for
-- that. tests/wowstub.lua's CreateFrame stub models effective,
-- ancestor-aware visibility (EffectiveVisible/CollectSubtree) and cascades
-- OnShow/OnHide to descendants on Show()/Hide(), the same way the real
-- client fires OnShow on an already-"shown" child the moment an ancestor
-- becomes visible, not only on the frame Show() was called on directly.
-- ============================================================================

-- Loads a real Themes.lua and Widgets.lua into the same fresh namespace --
-- Widgets.lua's constructors call ns.Themes.Current()/ns.Themes.Subscribe,
-- so a namespace with only Widgets.lua in it (FreshWidgets() above) can't
-- exercise this path at all.
local function FreshThemesAndWidgets()
    local ns = {}

    local themesChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))
    themesChunk("WoWify", ns)

    local widgetsChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Widgets.lua"))
    widgetsChunk("WoWify", ns)

    return ns.Widgets, ns.Themes
end

-- Wraps Themes.Subscribe with a counting spy and returns a function
-- reporting how many real subscriptions have been established so far.
-- Spying on the one public entry point every constructor must go through to
-- hold a live subscription keeps this test about the actual thing under
-- review -- whether AttachThemeAutoRestyle's bootstrap subscribes -- without
-- coupling it to any one constructor's internal rendering details (e.g.
-- counting SetFont calls, which CreateLabel also makes unconditionally for
-- an unrelated reason -- its placeholder-font step).
local function SpyOnSubscribe(Themes)
    local realSubscribe = Themes.Subscribe
    local count = 0
    Themes.Subscribe = function(fn)
        count = count + 1
        return realSubscribe(fn)
    end
    return function()
        return count
    end
end

test("a widget created under a hidden parent does not subscribe until the parent is shown", function()
    local Widgets, Themes = FreshThemesAndWidgets()
    local GetSubscribeCount = SpyOnSubscribe(Themes)

    local panel = CreateFrame("Frame")
    panel:Hide()

    -- CreateLabel is the simplest constructor that still goes through
    -- AttachThemeAutoRestyle exactly like every other one; which constructor
    -- is used here is incidental to what this test is pinning down.
    Widgets.CreateLabel(panel, "body")

    assertEqual(GetSubscribeCount(), 0,
        "a widget built under a hidden parent must not subscribe at construction time, " ..
        "even though the widget's own IsShown() defaults to true")

    panel:Show()

    assertEqual(GetSubscribeCount(), 1,
        "showing the parent should make the widget subscribe exactly once, even though " ..
        "the widget's own Show()/Hide() was never called directly")
end)

-- ============================================================================
-- NewSeekPress: the status bar's press state machine (pure part of the seek bar)
-- ============================================================================

test("SeekPress: a press ends once, with a release", function()
    local press = FreshWidgets().NewSeekPress()
    assertEqual(press.IsActive(), false)
    assertEqual(press.End(), false, "nothing to end before a press")
    press.Begin()
    assertEqual(press.IsActive(), true)
    assertEqual(press.End(), true, "the first end releases")
    assertEqual(press.End(), false, "the second end (mouse up after drag stop) does not")
end)

test("SeekPress: hiding mid-drag aborts without a release and ignores later moves", function()
    local press = FreshWidgets().NewSeekPress()
    press.Begin()
    press.Abort() -- OnHide
    assertEqual(press.IsActive(), false, "flag cleared")
    assertEqual(press.End(), false, "no release fires for an aborted press")
    assertEqual(press.Move(), false, "a leftover OnUpdate does not count as a move")
    press.Begin() -- a new press
    assertEqual(press.Move(), true, "moves count again after a new press")
    assertEqual(press.End(), true)
end)

test("SeekPress: disabling seek mid-drag aborts without a release", function()
    local press = FreshWidgets().NewSeekPress()
    press.Begin()
    press.Abort() -- SetCanSeek(false)
    assertEqual(press.End(), false)
end)

-- Hairlines (in-game 2026-12-12: 1-unit outlines were cut off at the user's
-- UI scale and player scale).
test("HairlineSize is exactly one screen pixel when a unit is smaller than one", function()
    local W = FreshWidgets()
    -- 1440p, effective scale 0.6: one unit is 1.125 px, one pixel is 0.888.. units.
    local size = W.HairlineSize(1, 0.6, 1440)
    assertEqual(math.abs(size * 0.6 * 1440 / 768 - 1) < 1e-9, true, "one whole pixel")
    -- 1080p, effective scale 0.5: one unit is 0.70 px and would be dropped.
    size = W.HairlineSize(1, 0.5, 1080)
    assertEqual(math.abs(size * 0.5 * 1080 / 768 - 1) < 1e-9, true, "never below one pixel")
end)

test("HairlineSize rounds to whole pixels when a unit is larger than one", function()
    local W = FreshWidgets()
    -- 2160p, effective scale 1: one unit is 2.8125 px -> 3 px.
    local size = W.HairlineSize(1, 1, 2160)
    assertEqual(math.abs(size * 2160 / 768 - 3) < 1e-9, true, "three whole pixels")
end)

test("HairlineSize returns the units unchanged without a usable scale or screen", function()
    local W = FreshWidgets()
    assertEqual(W.HairlineSize(1, nil, 1080), 1)
    assertEqual(W.HairlineSize(1, 0, 1080), 1)
    assertEqual(W.HairlineSize(1, 1, nil), 1)
    assertEqual(W.HairlineSize(2, 1, 0), 2)
end)

test("SetHairline sizes a line from its own scale and RefreshHairlines follows a scale change", function()
    local W = FreshWidgets()
    local scale, set = 0.5, {}
    local line = {
        GetEffectiveScale = function() return scale end,
        SetHeight = function(_, v) set.h = v end,
        SetWidth = function(_, v) set.w = v end,
    }
    local real = _G.GetPhysicalScreenSize
    _G.GetPhysicalScreenSize = function() return 1920, 1080 end
    local ok, err = pcall(function()
        W.SetHairline(line, "h", 1)
        assertEqual(math.abs(set.h * 0.5 * 1080 / 768 - 1) < 1e-9, true, "one pixel at scale 0.5")
        assertEqual(set.w, nil, "a horizontal line's width is left alone")
        scale = 0.25
        W.RefreshHairlines()
        assertEqual(math.abs(set.h * 0.25 * 1080 / 768 - 1) < 1e-9, true, "one pixel at scale 0.25")
    end)
    _G.GetPhysicalScreenSize = real
    assert(ok, tostring(err))
end)

-- ============================================================================
-- Scrolling labels
-- ============================================================================

test("MarqueeOffset rests, slides to the end, rests, and slides back", function()
    local Widgets = FreshWidgets()
    -- 50 units of overflow at 25 units a second: 2 s rest, 2 s slide, 2 s rest.
    assertEqual(Widgets.MarqueeOffset(0, 50), 0)
    assertEqual(Widgets.MarqueeOffset(2, 50), 0)
    assertEqual(Widgets.MarqueeOffset(3, 50), 25)
    assertEqual(Widgets.MarqueeOffset(4, 50), 50)
    assertEqual(Widgets.MarqueeOffset(5.9, 50), 50, "it rests at the end")
    assertEqual(Widgets.MarqueeOffset(7, 50), 25, "then slides back, not jumps")
    assertEqual(Widgets.MarqueeOffset(8, 50), 0)
    assertEqual(Widgets.MarqueeOffset(9.5, 50), 0, "a new cycle starts at rest")
    assertEqual(Widgets.MarqueeOffset(11, 50), 25)
    assertEqual(Widgets.MarqueeOffset(3, 0), 0, "text that fits never moves")
    assertEqual(Widgets.MarqueeOffset(3, -10), 0)
    assertEqual(Widgets.MarqueeOffset(nil, nil), 0)
end)

test("a label scrolls only text that does not fit, and stops when told to cut it", function()
    local Widgets = FreshThemesAndWidgets()
    local label = Widgets.CreateLabel(CreateFrame("Frame"), "title")
    label.GetWidth = function() return 100 end -- the stub measures 10 units a byte
    label.IsMouseOver = function() return false end

    label:SetTextScrolling("short")
    assertEqual(label.scrollMode, false, "text that fits is not scrolled")
    assertEqual(label.scripts.OnUpdate, nil)

    label:SetTextScrolling("a title far too long for it")
    assertEqual(label.scrollMode, true)
    assertEqual(label.wasTruncated, true)
    assertEqual(label.scrollOverflow, 170)
    assert(label.scripts.OnUpdate, "scrolling runs from OnUpdate")

    label.scripts.OnUpdate(label, 3)
    assertEqual(label.scrollOffset, 25)
    label:SetTextScrolling("a title far too long for it")
    assertEqual(label.scrollOffset, 25, "the same text again does not restart the scroll")

    label:SetTextTruncated("a title far too long for it")
    assertEqual(label.scrollMode, false)
    assertEqual(label.scripts.OnUpdate, nil)
end)

test("a label cut short scrolls while the pointer is over it and is cut again when it leaves", function()
    local Widgets = FreshThemesAndWidgets()
    local label = Widgets.CreateLabel(CreateFrame("Frame"), "title")
    label.GetWidth = function() return 100 end -- the stub measures 10 units a byte
    label.IsMouseOver = function() return false end

    label:SetTextTruncated("fits")
    assertEqual(label.scripts.OnEnter, nil, "text that fits takes no pointer")

    label:SetTextTruncated("a title far too long for it")
    local cut = label.Text.text
    assert(label.scripts.OnEnter, "a cut text listens for the pointer")
    assertEqual(label.scripts.OnUpdate, nil, "nothing moves until the pointer is over it")

    label.scripts.OnEnter(label)
    assertEqual(label.hoverScroll, true)
    assertEqual(label.Text.text, "a title far too long for it", "the whole text is shown to scroll")
    assertEqual(label.scrollOverflow, 170)
    label.scripts.OnUpdate(label, 1.4) -- the short wait, then one second of travel
    assertEqual(label.scrollOffset, 25)

    label:SetTextTruncated("a title far too long for it")
    assertEqual(label.hoverScroll, true, "the same text again does not stop the scroll")

    label.scripts.OnLeave(label)
    assertEqual(label.hoverScroll, false)
    assertEqual(label.scripts.OnUpdate, nil)
    assertEqual(label.Text.text, cut, "cut short again")

    -- A new text arriving under the pointer scrolls on.
    label.IsMouseOver = function() return true end
    label:SetTextTruncated("another title far too long for it")
    assertEqual(label.hoverScroll, true)
    label:SetTextTruncated("fits")
    assertEqual(label.hoverScroll, false)
    assertEqual(label.scripts.OnUpdate, nil)
end)

test("a compact panel's inset leaves its content room under a wide-border theme", function()
    local Widgets = FreshWidgets()
    assertEqual(Widgets.PanelInset({ panelInset = 24 }, false), 24)
    assertEqual(Widgets.PanelInset({ panelInset = 24 }, true), 10, "the gold dialog theme while compact")
    assertEqual(Widgets.PanelInset({ panelInset = 9 }, true), 9, "a thinner theme keeps its own")
end)
