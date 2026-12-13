-- UI/Panes/Lyrics.lua -- the Lyrics tab pane for the expanded layout's tab
-- strip (Task 5 brief). Centred lines, the current line highlighted in
-- textAccent, advancing in time with ns.State.EffectivePosition() on a
-- C_Timer ticker that runs ONLY while this pane is visible AND the track
-- is playing -- never otherwise, and it stops the instant either stops
-- being true (the brief's own two conditions, both re-checked on every
-- relevant event below, not just checked once).
--
-- The line-selection DECISION is kept in one pure function,
-- ns.Panes.Lyrics.LineAt(lines, position), so it is testable headlessly
-- (tests/panes_spec.lua) without a client -- the same split every earlier
-- UI task already established (see UI/Panes/List.lua's own header comment
-- for the precedent list).
--
-- A real companion-backed timestamped-lyrics source does not exist yet,
-- but Fixture.lua (Task 7: carried-over item 2) now reports genuine
-- per-line timestamps for all three of its fake tracks, spread across
-- each track's own duration -- so the ticker, LineAt, and the visible
-- highlighted line all genuinely advance during a demo, not just
-- mechanically re-evaluate the same single answer every tick. a non-empty
-- string is still accepted and normalized to one line at time 0 (so a
-- future source that only reports a flat string, or a track with no
-- timing data, still renders correctly instead of erroring) -- see
-- NormalizeLines below. A table is assumed to already be in the real
-- {time, text} shape, so a future companion that reports real lines needs
-- no change here at all, matching design 4.0's "a data source swapped
-- behind State.lua, not a UI change." nil (the disconnected default) is no
-- lyrics.
--
-- Task 7 (carried-over item 1): Settings.lua's "Enable lyrics" checkbox
-- (ns.db.lyricsEnabled, default true when ns.db itself or the field is
-- unset -- same "missing means on" convention Settings.lua's own
-- showWhenDisconnected/debug checkboxes already use) now has a real
-- consumer here: LyricsEnabled() below gates both what Render() shows
-- (EmptyMessageKey) and whether the ticker is even allowed to exist
-- (ShouldTick) -- turning it off stops the pane from advancing at all,
-- not just from being looked at. There is no live ns.db change
-- notification (unlike ns.State/ns.Themes, which both have Subscribe()),
-- so a toggle flipped while this pane is already shown takes visible
-- effect on this pane's own next re-render -- the next State change
-- (at most ~1s away during an active demo, matching TICK_SECONDS below)
-- or the next time the pane is shown, whichever comes first -- rather
-- than instantaneously. Flagged rather than silently assumed to be
-- instant: wiring a live push for a plain ns.db field would mean adding
-- pub/sub to ns.db itself, well beyond this item's own scope.

local _, ns = ...

ns.Panes = ns.Panes or {}
local Panes = ns.Panes
Panes.Lyrics = Panes.Lyrics or {}
local Lyrics = Panes.Lyrics

-- ============================================================================
-- Pure helper (headlessly tested -- tests/panes_spec.lua)
-- ============================================================================

-- ns.Panes.Lyrics.LineAt(lines, position) -> index | nil
--
-- `lines` is an array of { time = seconds, text = string }, ascending by
-- time (this function does not sort -- NormalizeLines below only ever
-- produces an already-sorted single-element array from today's fixture,
-- and a real future source is expected to report lines in order, the same
-- assumption every lyrics-sync format in the wild makes). Returns the
-- 1-based index of the LAST line whose time is <= position -- the
-- lyrics-sync convention ("the line that started most recently"), never
-- the nearest line or the next one.
--
-- Returns nil, without erroring, for every "nothing to select" case: no
-- lines at all (nil or an empty table), no position to compare against
-- (nil -- e.g. a disconnected store, which reports no position), or a
-- position before the very first line's time (the task's own pinned
-- distinction: "selects nothing, not line 1" -- a lyric line genuinely has
-- not started yet, so highlighting the first one anyway would be a lie).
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

-- ns.Panes.Lyrics.EmptyMessageKey(lyricsEnabled, hasLines) -> ns.L key name | nil
--
-- Pure: which of the two possible "nothing to show" messages (if any) the
-- empty-state label should carry. Lyrics being disabled takes precedence
-- over "no lyrics for this track" -- a disabled pane says so even for a
-- track that would otherwise have real lines, rather than rendering as if
-- it just happened to have none. Returns nil (no empty-state message --
-- render the real lines) only when enabled AND there is something to show.
function Lyrics.EmptyMessageKey(lyricsEnabled, hasLines)
    if not lyricsEnabled then
        return "WOWIFY_PANE_LYRICS_DISABLED"
    elseif not hasLines then
        return "WOWIFY_PANE_LYRICS_EMPTY"
    end
    return nil
end

-- ns.Panes.Lyrics.ShouldTick(lyricsEnabled, isVisible, connected, playing) -> boolean
--
-- Pure: every gating condition the real ticker lifecycle (RefreshTickerState,
-- below) must satisfy before a C_Timer.NewTicker is allowed to exist, pulled
-- out of that function so each one -- including this task's own new
-- lyricsEnabled gate -- is independently testable without a client. All
-- four must be true; any single false means no ticker (and an existing one
-- must stop).
function Lyrics.ShouldTick(lyricsEnabled, isVisible, connected, playing)
    return lyricsEnabled == true and isVisible == true and connected == true and playing == true
end

-- See this file's header comment for why this adapter exists and why it
-- never needs to change for a real timestamped source.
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
-- UIForever simulator per the task report)
-- ============================================================================

local VISIBLE_SLOTS = 5 -- odd, so the current line has an equal number above/below it.
local LINE_HEIGHT = 18
local TICK_SECONDS = 1 -- matches ns.Fixture's own tick granularity; no need to poll faster.

-- Settings.lua's "Enable lyrics" checkbox, read fresh on every call (there
-- is no change notification for a plain ns.db field -- see this file's
-- header comment). Missing ns.db (never reached ADDON_LOADED yet) or a
-- never-set field both mean "on", the same default-true convention
-- Settings.lua's own showWhenDisconnected/debug checkboxes already use.
local function LyricsEnabled()
    return (ns.db == nil) or (ns.db.lyricsEnabled ~= false)
end

function Lyrics.Create(parent)
    local frame = CreateFrame("Frame", nil, parent)

    frame.Slots = {}
    for i = 1, VISIBLE_SLOTS do
        local fs = frame:CreateFontString(nil, "OVERLAY")
        -- Placeholder font immediately on creation, before anything else
        -- touches it -- Task 3's own hard-won fix (UI/Widgets.lua's
        -- SetPlaceholderFont comment): a freshly created FontString throws
        -- on :SetText() if no font was ever set, and the real font below
        -- only gets applied inside ApplyStyle, which does not run until
        -- this pane becomes effectively visible.
        local placeholderTheme = ns.Themes.Current()
        fs:SetFont(placeholderTheme.fontFace, placeholderTheme.fontSizeSmall, "")
        fs:SetJustifyH("CENTER")
        fs:SetPoint("TOP", frame, "TOP", 0, -(i - 1) * LINE_HEIGHT)
        fs:SetPoint("LEFT", frame, "LEFT", 0, 0)
        fs:SetPoint("RIGHT", frame, "RIGHT", 0, 0)
        fs:Hide()
        frame.Slots[i] = fs
    end

    frame.Empty = ns.Widgets.CreateLabel(frame, "muted")
    frame.Empty:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    frame.Empty:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    frame.Empty:SetJustifyH("CENTER")
    frame.Empty:SetWordWrap(true)
    -- Real text is set on every Render() below (EmptyMessageKey picks one
    -- of two possible messages now) -- this placeholder only has to be
    -- non-empty before the first real font assignment, same precedent as
    -- every FontString in this file.
    frame.Empty:SetText(ns.L.WOWIFY_PANE_LYRICS_EMPTY)

    local ticker = nil

    local function StopTicker()
        if ticker then
            ticker:Cancel()
            ticker = nil
        end
    end

    -- Renders the current VISIBLE_SLOTS-line window centred on
    -- LineAt's current selection (or on line 1 if nothing is selected yet
    -- -- "before the first line" still needs SOME window shown, just with
    -- no slot marked current).
    local function Render()
        local theme = ns.Themes.Current()
        local state = ns.State.Get()
        local lines = NormalizeLines(state.lyrics)

        local emptyKey = Lyrics.EmptyMessageKey(LyricsEnabled(), #lines > 0)
        if emptyKey then
            for _, fs in ipairs(frame.Slots) do
                fs:Hide()
            end
            frame.Empty:SetText(ns.L[emptyKey])
            frame.Empty:Show()
            return
        end
        frame.Empty:Hide()

        local position = state.connected and ns.State.EffectivePosition() or nil
        local currentIndex = Lyrics.LineAt(lines, position)
        local centerIndex = currentIndex or 1
        local half = math.floor(VISIBLE_SLOTS / 2)

        for slot = 1, VISIBLE_SLOTS do
            local lineIndex = centerIndex - half - 1 + slot
            local fs = frame.Slots[slot]
            local line = lines[lineIndex]

            if not line then
                fs:Hide()
            else
                fs:SetText(line.text or "")
                fs:Show()

                if currentIndex ~= nil and lineIndex == currentIndex then
                    fs:SetFont(theme.fontFace, theme.fontSizeBody, "")
                    fs:SetTextColor(theme.textAccent.r, theme.textAccent.g, theme.textAccent.b, theme.textAccent.a)
                else
                    fs:SetFont(theme.fontFace, theme.fontSizeSmall, "")
                    fs:SetTextColor(theme.textMuted.r, theme.textMuted.g, theme.textMuted.b, theme.textMuted.a)
                end
            end
        end
    end

    -- "Runs only while the pane is visible AND the track is playing (AND
    -- lyrics are enabled, Task 7's own added gate)": re-evaluated every
    -- time something that could change any part of that condition happens
    -- (State change, show, hide) -- never just decided once. frame:IsVisible()
    -- is the same effective, ancestor-aware check UI/Widgets.lua's
    -- AttachThemeAutoRestyle relies on (this pane can be built while its
    -- parent tab strip, or the whole player window, is still hidden).
    local function RefreshTickerState()
        local state = ns.State.Get()
        local shouldTick = Lyrics.ShouldTick(LyricsEnabled(), frame:IsVisible(), state.connected, state.playing)

        if shouldTick and not ticker then
            ticker = C_Timer.NewTicker(TICK_SECONDS, Render)
        elseif not shouldTick then
            StopTicker()
        end
    end

    local stateUnsubscribe

    -- Theme half via the exported helper (handles the "already visible at
    -- attach time" bootstrap correctly); State half + ticker lifecycle
    -- layered on top via HookScript, same pattern as UI/Panes/List.lua and
    -- Player.lua's own EnsureBuilt.
    ns.Widgets.AttachThemeAutoRestyle(frame, function()
        Render()
    end)

    -- I2 fix (whole-branch review), the identical latent bug List.lua's own
    -- fix comment describes, immune here only by construction order: the
    -- Lyrics pane is Task 5's tab strip's FIRST/default tab, so it has
    -- always happened to build while the whole player window was still
    -- hidden (UI/Player.lua's EnsureBuilt, "build every child while
    -- hidden"), where this bootstrap was never needed. It was never
    -- immune by design -- a future reordering of BuildTabSpecs (or a
    -- second tab strip built lazily elsewhere) would hit the exact same
    -- "built under an already-visible parent, OnShow never fires, ticker
    -- never starts" failure List.lua had. Same fix: factor the OnShow body
    -- out so it can also run once, directly, if already effectively
    -- visible at construction.
    local function OnShow()
        if not stateUnsubscribe then
            stateUnsubscribe = ns.State.Subscribe("*", function()
                Render()
                RefreshTickerState()
            end)
        end
        Render()
        RefreshTickerState()
    end

    local function OnHide()
        if stateUnsubscribe then
            stateUnsubscribe()
            stateUnsubscribe = nil
        end
        -- Unconditional: hidden must always mean "not ticking", regardless
        -- of what connected/playing were the instant this fired.
        StopTicker()
    end

    frame:HookScript("OnShow", OnShow)
    frame:HookScript("OnHide", OnHide)

    if frame:IsVisible() then
        OnShow()
    end

    return frame
end
