-- UI/Panes/Lyrics.lua -- the Lyrics tab pane for the expanded layout's tab
-- strip. It renders ns.State.Get().lyrics, an array of { time = seconds,
-- text = string }, five lines at a time.
--
-- SYNCED lyrics (lyricsSynced ~= false) follow the song: the current line is
-- highlighted in textAccent and centred, and the view moves on exactly when the
-- next line starts. That is done with one C_Timer timer aimed at the next
-- line's start (Lyrics.NextWake), re-aimed after every render and on every
-- State change (play, pause, seek, track), never more often than MIN_WAKE and
-- never later than MAX_WAKE (so drift and seeks are caught). The timer exists
-- ONLY while this pane is visible, lyrics are enabled, the link is connected
-- and the track is playing; there is no OnUpdate. Clicking a line seeks the
-- song to that line by the seek bar's own path (ns.Player.SeekTo).
--
-- UNSYNCED lyrics (lyricsSynced == false: every time is 0) are a plain list in
-- the muted style, scrolled with the mouse wheel over the pane, one line per
-- notch, starting at the top for each song. No highlight, no timer.
--
-- The decisions are kept in pure functions (LineAt, NextWake, WakeDelay,
-- FirstVisible, ClampScroll, SlotText, EmptyMessageKey, ShouldTick), tested
-- headlessly in tests/panes_spec.lua; the frames are checked in the simulator.
--
-- A non-empty string in State.lyrics is accepted and normalized to one line at
-- time 0 (see NormalizeLines); a table is assumed to be in the real
-- { time, text } shape. nil is no lyrics. Fixture.lua fills the lines of its
-- fake tracks itself; the real ones come from Link/Lyrics.lua.
--
-- Settings.lua's "Enable lyrics" checkbox (ns.db.lyricsEnabled, on when unset)
-- gates what Render() shows and whether the timer may exist. There is no change
-- notification for a plain ns.db field, so a toggle flipped while the pane is
-- shown takes effect on its next re-render (the next State change or show).

local _, ns = ...

ns.Panes = ns.Panes or {}
local Panes = ns.Panes
Panes.Lyrics = Panes.Lyrics or {}
local Lyrics = Panes.Lyrics

-- ============================================================================
-- Pure helpers (headlessly tested -- tests/panes_spec.lua)
-- ============================================================================

-- The timer is never aimed closer than this, nor farther than MAX_WAKE.
local MIN_WAKE = 0.05
local MAX_WAKE = 5

-- ns.Panes.Lyrics.LineAt(lines, position) -> index | nil
--
-- `lines` is an array of { time = seconds, text = string }, ascending by
-- time (this function does not sort). Returns the 1-based index of the LAST
-- line whose time is <= position -- the lyrics-sync convention ("the line that
-- started most recently").
--
-- Returns nil, without erroring, for every "nothing to select" case: no
-- lines at all, no position to compare against (nil), or a position before the
-- first line's time (selects nothing, not line 1: that line has not started).
function Lyrics.LineAt(lines, position)
    if type(lines) ~= "table" or #lines == 0 or position == nil then
        return nil
    end

    local selected = nil
    for i = 1, #lines do
        local line = lines[i]
        if type(line) == "table" and type(line.time) == "number" and line.time <= position then
            selected = i
        end
    end

    return selected
end

-- ns.Panes.Lyrics.NextWake(lines, position) -> seconds | nil
--
-- Pure: how long until the next line starts, i.e. the first line whose time is
-- after `position`. nil when there is none (the last line is current, the
-- lyrics are unsynced, there are no lines) or when there is no position.
function Lyrics.NextWake(lines, position)
    if type(lines) ~= "table" or type(position) ~= "number" then
        return nil
    end
    for i = 1, #lines do
        local line = lines[i]
        if type(line) == "table" and type(line.time) == "number" and line.time > position then
            return line.time - position
        end
    end
    return nil
end

-- ns.Panes.Lyrics.WakeDelay(wake) -> seconds | nil
--
-- Pure: the delay a timer is aimed with for a NextWake result, held between
-- MIN_WAKE and MAX_WAKE. nil in, nil out.
function Lyrics.WakeDelay(wake)
    if type(wake) ~= "number" then
        return nil
    end
    return math.max(MIN_WAKE, math.min(MAX_WAKE, wake))
end

-- ns.Panes.Lyrics.FirstVisible(count, currentIndex, slots, scroll, synced) -> index
--
-- Pure: the index of the line shown in the first slot. Synced lyrics keep the
-- current line in the middle slot, but never start above line 1; before the
-- first line starts (currentIndex nil) the lines are shown from the top.
-- Unsynced lyrics start `scroll` lines down, clamped so the last slots stay full.
function Lyrics.FirstVisible(count, currentIndex, slots, scroll, synced)
    if synced == false then
        local top = Lyrics.ClampScroll(scroll, count, slots)
        return top + 1
    end
    if currentIndex == nil then
        return 1
    end
    return math.max(1, currentIndex - math.floor(slots / 2))
end

-- ns.Panes.Lyrics.ClampScroll(scroll, count, slots) -> whole number
--
-- Pure: the number of lines scrolled past, held between 0 and what leaves the
-- last line in the last slot.
function Lyrics.ClampScroll(scroll, count, slots)
    local most = math.max(0, (count or 0) - (slots or 0))
    scroll = math.floor(tonumber(scroll) or 0)
    return math.max(0, math.min(most, scroll))
end

-- ns.Panes.Lyrics.SlotText(text, isCurrent, pauseText) -> string
--
-- Pure: what a slot shows. An empty line is a pause between verses: blank,
-- except as the current line, which shows `pauseText`.
function Lyrics.SlotText(text, isCurrent, pauseText)
    if text == nil or text == "" then
        return isCurrent and pauseText or ""
    end
    return text
end

-- ns.Panes.Lyrics.EmptyMessageKey(lyricsEnabled, hasLines, status) -> ns.L key name | nil
--
-- Pure: which "nothing to show" message (if any) the empty-state label carries.
-- Lyrics being disabled wins over everything. With no lines, a fetch in
-- progress (status "loading") says so, anything else is "no lyrics". Returns nil
-- (render the real lines) only when enabled AND there is something to show.
function Lyrics.EmptyMessageKey(lyricsEnabled, hasLines, status)
    if not lyricsEnabled then
        return "WOWIFY_PANE_LYRICS_DISABLED"
    elseif not hasLines then
        if status == "loading" then
            return "WOWIFY_PANE_LYRICS_LOADING"
        end
        return "WOWIFY_PANE_LYRICS_EMPTY"
    end
    return nil
end

-- ns.Panes.Lyrics.ShouldTick(lyricsEnabled, isVisible, connected, playing, synced) -> boolean
--
-- Pure: every condition under which the follow timer may exist; any single
-- false means no timer (and an existing one must go). `synced` is the State
-- field lyricsSynced: only an explicit false (unsynced lyrics) forbids it.
function Lyrics.ShouldTick(lyricsEnabled, isVisible, connected, playing, synced)
    return lyricsEnabled == true and isVisible == true and connected == true and playing == true
        and synced ~= false
end

-- See this file's header comment for why this adapter exists.
local function NormalizeLines(rawLyrics)
    if type(rawLyrics) == "table" then
        return rawLyrics
    elseif type(rawLyrics) == "string" and rawLyrics ~= "" then
        return { { time = 0, text = rawLyrics } }
    end
    return {}
end

-- ============================================================================
-- Frame assembly (never exercised by the headless harness; verified in the
-- UIForever simulator)
-- ============================================================================

local VISIBLE_SLOTS = 5 -- odd, so the current line has an equal number above/below it.
local LINE_HEIGHT = 18

-- Settings.lua's "Enable lyrics" checkbox, read fresh on every call (there
-- is no change notification for a plain ns.db field). Missing ns.db or a
-- never-set field both mean "on".
local function LyricsEnabled()
    return (ns.db == nil) or (ns.db.lyricsEnabled ~= false)
end

function Lyrics.Create(parent)
    local frame = CreateFrame("Frame", nil, parent)

    local shownLines = {} -- the lines of the last render, for the click targets
    local scroll = 0 -- unsynced lyrics: lines scrolled past
    local scrollKey -- the song the scroll belongs to
    local onWheel -- forward-declared: the slots' click targets pass the wheel on to it

    frame.Slots = {}
    frame.Buttons = {}
    for i = 1, VISIBLE_SLOTS do
        local fs = frame:CreateFontString(nil, "OVERLAY")
        -- Placeholder font immediately on creation, before anything else
        -- touches it (UI/Widgets.lua's SetPlaceholderFont comment): a freshly
        -- created FontString throws on :SetText() if no font was ever set, and
        -- the real font below only gets applied in Render.
        local placeholderTheme = ns.Themes.Current()
        ns.Themes.SetFont(fs, placeholderTheme, placeholderTheme.fontSizeSmall, "")
        fs:SetJustifyH("CENTER")
        -- One line per slot: a longer line is cut by the FontString, as titles are.
        fs:SetWordWrap(false)
        fs:SetHeight(LINE_HEIGHT)
        fs:SetPoint("TOP", frame, "TOP", 0, -(i - 1) * LINE_HEIGHT)
        fs:SetPoint("LEFT", frame, "LEFT", 0, 0)
        fs:SetPoint("RIGHT", frame, "RIGHT", 0, 0)
        fs:Hide()
        frame.Slots[i] = fs

        -- The slot's click target, created once.
        local button = CreateFrame("Button", nil, frame)
        button:SetHeight(LINE_HEIGHT)
        button:SetPoint("TOP", frame, "TOP", 0, -(i - 1) * LINE_HEIGHT)
        button:SetPoint("LEFT", frame, "LEFT", 0, 0)
        button:SetPoint("RIGHT", frame, "RIGHT", 0, 0)
        button:RegisterForClicks("LeftButtonUp")
        button:SetScript("OnMouseWheel", function(_, delta)
            if onWheel then onWheel(delta) end
        end)
        -- A line takes the mouse, so the player window's right-click menu is
        -- opened from here.
        button:SetScript("OnMouseUp", function(_, mouseButton)
            if mouseButton == "RightButton" and ns.Player and ns.Player.ToggleQuickMenu then
                ns.Player.ToggleQuickMenu()
            end
        end)
        button:SetScript("OnClick", function()
            local state = ns.State.Get()
            local line = shownLines[button.lineIndex or 0]
            if line and state.lyricsSynced ~= false and ns.Player and ns.Player.SeekTo then
                ns.Player.SeekTo(line.time)
            end
        end)
        button:Hide()
        frame.Buttons[i] = button
    end

    frame.Empty = ns.Widgets.CreateLabel(frame, "muted")
    frame.Empty:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    frame.Empty:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    frame.Empty:SetJustifyH("CENTER")
    frame.Empty:SetWordWrap(true)
    -- Real text is set on every Render() below; this placeholder only has to
    -- be non-empty before the first real font assignment.
    frame.Empty:SetText(ns.L.WOWIFY_PANE_LYRICS_EMPTY)

    local timer = nil

    local function CancelTimer()
        if timer then
            timer:Cancel()
            timer = nil
        end
    end

    -- Renders the VISIBLE_SLOTS-line window (see Lyrics.FirstVisible).
    local function Render()
        local theme = ns.Themes.Current()
        local state = ns.State.Get()
        local lines = NormalizeLines(state.lyrics)
        shownLines = lines

        local emptyKey = Lyrics.EmptyMessageKey(LyricsEnabled(), #lines > 0, state.lyricsStatus)
        if emptyKey then
            for i = 1, VISIBLE_SLOTS do
                frame.Slots[i]:Hide()
                frame.Buttons[i]:Hide()
            end
            frame.Empty:SetText(ns.L[emptyKey])
            frame.Empty:Show()
            frame:EnableMouseWheel(false)
            return
        end
        frame.Empty:Hide()

        local synced = state.lyricsSynced ~= false
        -- The wheel is taken only where it scrolls (unsynced lyrics); elsewhere
        -- it passes on to the player window, which uses it for the volume.
        frame:EnableMouseWheel(not synced)

        -- A new song starts at the top.
        local key = tostring(state.lyricsHeldRev) .. "\n" .. tostring(state.title)
        if key ~= scrollKey then
            scrollKey, scroll = key, 0
        end
        scroll = Lyrics.ClampScroll(scroll, #lines, VISIBLE_SLOTS)

        local currentIndex = nil
        if synced then
            local position = state.connected and ns.State.EffectivePosition() or nil
            currentIndex = Lyrics.LineAt(lines, position)
        end
        local first = Lyrics.FirstVisible(#lines, currentIndex, VISIBLE_SLOTS, scroll, synced)

        for slot = 1, VISIBLE_SLOTS do
            local lineIndex = first - 1 + slot
            local fs = frame.Slots[slot]
            local button = frame.Buttons[slot]
            local line = lines[lineIndex]

            if not line then
                fs:Hide()
                button:Hide()
            else
                local isCurrent = currentIndex ~= nil and lineIndex == currentIndex
                fs:SetText(Lyrics.SlotText(line.text, isCurrent, ns.L.WOWIFY_PANE_LYRICS_PAUSE))
                fs:Show()
                button.lineIndex = lineIndex
                button:EnableMouse(synced)
                button:EnableMouseWheel(not synced)
                button:Show()

                if isCurrent then
                    ns.Themes.SetFont(fs, theme, theme.fontSizeBody, "")
                    fs:SetTextColor(theme.textAccent.r, theme.textAccent.g, theme.textAccent.b, theme.textAccent.a)
                else
                    ns.Themes.SetFont(fs, theme, theme.fontSizeSmall, "")
                    fs:SetTextColor(theme.textMuted.r, theme.textMuted.g, theme.textMuted.b, theme.textMuted.a)
                end
            end
        end
    end

    -- Unsynced lyrics: one line per wheel notch. Synced lyrics follow the song,
    -- so the wheel does nothing there.
    function onWheel(delta)
        local state = ns.State.Get()
        if state.lyricsSynced ~= false or type(delta) ~= "number" or delta == 0 then return end
        local count = #NormalizeLines(state.lyrics)
        scroll = Lyrics.ClampScroll(scroll + (delta > 0 and -1 or 1), count, VISIBLE_SLOTS)
        Render()
    end
    frame:SetScript("OnMouseWheel", function(_, delta) onWheel(delta) end)

    local Aim

    local function OnWake()
        timer = nil
        Render()
        Aim()
    end

    -- Aims the one timer at the next line's start. Re-evaluated after every
    -- render and on every State change, so it always matches what is playing.
    function Aim()
        CancelTimer()
        local state = ns.State.Get()
        if not Lyrics.ShouldTick(LyricsEnabled(), frame:IsVisible(), state.connected, state.playing,
            state.lyricsSynced) then
            return
        end
        local position = ns.State.EffectivePosition()
        local delay = Lyrics.WakeDelay(Lyrics.NextWake(NormalizeLines(state.lyrics), position))
        if delay then
            timer = C_Timer.NewTimer(delay, OnWake)
        end
    end

    local stateUnsubscribe

    -- Theme half via the exported helper (handles the "already visible at
    -- attach time" bootstrap correctly); State half + timer lifecycle layered
    -- on top via HookScript, same pattern as UI/Panes/List.lua.
    ns.Widgets.AttachThemeAutoRestyle(frame, function()
        Render()
    end)

    -- Factored out of the OnShow hook so it can also run once, directly, when
    -- the pane is already effectively visible at construction (OnShow never
    -- fires then).
    local function OnShow()
        if not stateUnsubscribe then
            stateUnsubscribe = ns.State.Subscribe("*", function()
                Render()
                Aim()
            end)
        end
        Render()
        Aim()
        -- Opening the tab mid-song starts the fetch now, not at the link's next tick.
        local session = ns.Link and ns.Link.Session
        if session and session.Poke then
            C_Timer.After(0, session.Poke)
        end
    end

    local function OnHide()
        if stateUnsubscribe then
            stateUnsubscribe()
            stateUnsubscribe = nil
        end
        -- Unconditional: hidden must always mean "no timer".
        CancelTimer()
    end

    frame:HookScript("OnShow", OnShow)
    frame:HookScript("OnHide", OnHide)

    if frame:IsVisible() then
        OnShow()
    end

    return frame
end
