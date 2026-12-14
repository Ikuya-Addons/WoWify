-- UI/Player.lua -- the player frame: one frame tree, built once, lazily on
-- the first Show(). ns.Player.SetLayout shows/hides/resizes regions inside
-- that one tree; it never rebuilds.
--
-- The player starts hidden (Core.lua creates/initialises it on ADDON_LOADED
-- but never calls Show()) and is opened with /wowify. That is deliberate: it
-- is exactly the "build children inside a hidden window" case
-- UI/Widgets.lua's AttachThemeAutoRestyle now handles correctly (its
-- bootstrap check reads frame:IsVisible(), not frame:IsShown() -- see that
-- file's own comment on the fix). EnsureBuilt() below creates the panel,
-- immediately :Hide()s it, builds every child while it is hidden (so no
-- child's own theme subscription fires early against a window nobody can
-- see), then the *first* real Show() cascades OnShow across every child in
-- one pass, subscribing all of them to ns.Themes at exactly the right
-- moment. This file never edits UI/Widgets.lua and never reaches past its
-- documented constructors/setters.
--
-- Design decisions:
--   - One frame tree, built once; SetLayout never rebuilds.
--   - The disconnected state (ns.State.Get().connected == false) is the
--     NORMAL state today -- there is no data source at all yet. Every
--     transport control is visibly disabled with a reason in
--     its tooltip; the title/artist area carries an explicit message
--     instead of blank or half-populated fields; the art frame and the
--     progress bar already know how to render "nothing yet" on their own
--     (CreateArtFrame's placeholder, CreateStatusBar's indeterminate mode
--     driven by ns.State.Progress() returning nil) and need no special
--     casing here beyond simply always calling them the same way.
--   - ns.Player.ComputeControlState(snapshot) is pure: every render
--     decision about a control's enabled/active state and disabled reason
--     lives there and nowhere else, so it is testable without a client.
--   - ns.Player.ClampToScreen(...) is pure: a saved position is pulled
--     fully back on screen at load (resolution/scale/monitor changes),
--     never restored to coordinates the user cannot reach.
--   - Position and layout persist per character profile in WoWifyDB,
--     written on drag-stop AND on PLAYER_LOGOUT (Core.lua wires the
--     latter), so a crash loses at most the current drag.
--
-- Controls: play, pause, next, previous, shuffle, repeat and the seek bar
-- send commands through ns.Link.Controls (Link/Controls.lua), which also
-- applies the optimistic State change. Like dispatches the same way; volume
-- does not dispatch anywhere yet: the protocol has no command for it. A seek is one command
-- per drag, sent on release (see Player.NewSeekDrag).

local _, ns = ...

local Player = {}
ns.Player = Player

-- ============================================================================
-- Pure helpers (headlessly tested -- tests/player_spec.lua)
-- ============================================================================

-- WoW anchor point name -> {fx, fy}, the point's fractional position within
-- its own frame's box (0,0 = bottom-left, 1,1 = top-right; WoW's own screen
-- space has y increasing upward, matching the fact that
-- SetPoint's y offset is "not flipped").
local ANCHOR_FRACTIONS = {
    TOPLEFT = { 0, 1 }, TOP = { 0.5, 1 }, TOPRIGHT = { 1, 1 },
    LEFT = { 0, 0.5 }, CENTER = { 0.5, 0.5 }, RIGHT = { 1, 0.5 },
    BOTTOMLEFT = { 0, 0 }, BOTTOM = { 0.5, 0 }, BOTTOMRIGHT = { 1, 0 },
}

-- Falls back to CENTER for an unrecognised anchor name rather than
-- erroring: a pure helper must never throw on a bad/missing saved value
-- (the same defensive stance Widgets.Truncate takes on a malformed input).
local function AnchorFraction(name)
    local fraction = ANCHOR_FRACTIONS[name] or ANCHOR_FRACTIONS.CENTER
    return fraction[1], fraction[2]
end

-- Clamps `value` into the range a frame of `frameSize` can occupy on a
-- screen of `screenSize` without ever producing an inverted (lo > hi)
-- range -- "a frame larger than the screen" must not
-- invert. When frameSize <= screenSize this is exactly [0, screenSize -
-- frameSize], the ordinary clamp; when frameSize > screenSize, lo and hi
-- simply swap roles (lo becomes the negative "right edge pinned to the
-- screen's right edge" position, hi becomes 0), so the range is always
-- well-formed and the frame always ends up as fully on-screen as a frame
-- that big can be.
local function ClampAxis(value, screenSize, frameSize)
    local delta = screenSize - frameSize
    local lo = math.min(0, delta)
    local hi = math.max(0, delta)
    if value < lo then
        return lo
    elseif value > hi then
        return hi
    end
    return value
end

-- ns.Player.ClampToScreen(point, relPoint, x, y, frameW, frameH, screenW,
-- screenH) -> x, y
--
-- Models WoW's own anchor maths (SetPoint(point, relativeTo, relPoint, x,
-- y): the `point` corner of this frame sits at the `relPoint` corner of
-- `relativeTo`, offset by (x, y)) in a pure, screen-only form: `relativeTo`
-- is always the screen itself here, sized screenW x screenH, with its own
-- BOTTOMLEFT at (0,0) and TOPRIGHT at (screenW, screenH) -- the same space
-- UIParent's own anchors live in.
--
-- "Survives a nil or zero saved position by centring":
-- nil (never saved) and the exact pair (0, 0) both mean "no real saved
-- position" here and both centre the frame on screen -- computed through
-- the same point/relPoint maths as everything else, so centring is correct
-- for whatever anchor pair the caller passes, not a hardcoded special case.
function Player.ClampToScreen(point, relPoint, x, y, frameW, frameH, screenW, screenH)
    frameW = frameW or 0
    frameH = frameH or 0
    screenW = screenW or 0
    screenH = screenH or 0

    local pointFX, pointFY = AnchorFraction(point)
    local relFX, relFY = AnchorFraction(relPoint)
    local relAbsX = relFX * screenW
    local relAbsY = relFY * screenH

    local wantsCenter = (x == nil or y == nil) or (x == 0 and y == 0)

    local absLeft, absBottom
    if wantsCenter then
        absLeft = (screenW - frameW) / 2
        absBottom = (screenH - frameH) / 2
    else
        absLeft = relAbsX + x - pointFX * frameW
        absBottom = relAbsY + y - pointFY * frameH
    end

    absLeft = ClampAxis(absLeft, screenW, frameW)
    absBottom = ClampAxis(absBottom, screenH, frameH)

    local newX = absLeft + pointFX * frameW - relAbsX
    local newY = absBottom + pointFY * frameH - relAbsY
    return newX, newY
end

-- ns.Player.RectToCenterOffset(left, bottom, right, top, scale, screenW,
-- screenH) -> x, y
--
-- The frame's offset from the centre of the screen, in screen units, derived
-- from where the frame actually IS rather than from how it happens to be
-- anchored.
--
-- That distinction is the whole fix for "scaling the player makes it
-- disappear" (user, 2026-11-23). SavePosition used to read panel:GetPoint(1)
-- and keep only the x/y, discarding the POINT those offsets were measured
-- from. WoW re-anchors a frame when you drag it -- /wowify debug reported
-- point=LEFT/LEFT in the live client after a drag -- and RestorePosition then
-- re-applied those numbers as a CENTER/CENTER offset, which means a different
-- place entirely. In the reported case the panel's true offset from centre was
-- -749 while the saved value was 43: a ~790 unit jump sideways, triggered the
-- moment anything re-applied the position. The scale slider does that on every
-- notch, so the frame shot off to the side and read as "gone".
--
-- A rect cannot be misinterpreted the way an anchor can: wherever the frame
-- is, this is the same number regardless of which corner WoW chose. GetLeft()
-- and friends report in the frame's OWN scaled space, so multiplying by the
-- frame's scale converts to the parent's units -- the same units screenW and
-- screenH are in, and the same ones SavePosition has always stored.
function Player.RectToCenterOffset(left, bottom, right, top, scale, screenW, screenH)
    scale = (type(scale) == "number" and scale > 0) and scale or 1
    local centerX = (((left or 0) + (right or 0)) / 2) * scale
    local centerY = (((bottom or 0) + (top or 0)) / 2) * scale
    return centerX - (screenW or 0) / 2, centerY - (screenH or 0) / 2
end

-- ns.Player.ClampToScreenAtScale(point, relPoint, screenX, screenY, frameW,
-- frameH, scale, screenW, screenH) -> rawX, rawY
--
-- ClampToScreen alone is only correct at
-- scale 1. Blizzard's own documented SetPoint behaviour ("increasing the
-- Region's scale will increase the offset" -- warcraft.wiki.gg, Region:SetPoint)
-- means the xOfs/yOfs a frame passes to its OWN SetPoint call are interpreted
-- in that frame's OWN scaled coordinate space: at scale `s`, a raw offset of
-- `r` lands `r * s` actual screen pixels away from the anchor, and the
-- frame's actual on-screen footprint is `frameW * s` x `frameH * s` even
-- though GetWidth()/GetHeight() keep reporting the unscaled frameW/frameH
-- (SetScale never touches what SetSize stored). So the panel does not just
-- grow in place at its anchor -- both its size AND its effective distance
-- from that anchor scale together, exactly like a zoom centred on the
-- anchor's own reference point.
--
-- This function takes the SAME saved position in screen-pixel terms
-- (`screenX`/`screenY` -- what SavePosition below now stores, scale-
-- independent so a position saved at one scale still means the same real
-- screen location after the scale changes), scales the frame's logical
-- size up to its real on-screen footprint, reuses ClampToScreen (unchanged,
-- still exactly correct at scale 1) to clamp in that same screen-pixel
-- space, then divides the clamped screen-pixel result back down by `scale`
-- -- because SetPoint will multiply by `scale` again the moment it renders.
-- The return value is the raw (x, y) to pass straight to SetPoint at that
-- same scale.
function Player.ClampToScreenAtScale(point, relPoint, screenX, screenY, frameW, frameH, scale, screenW, screenH)
    scale = (type(scale) == "number" and scale > 0) and scale or 1

    local clampedScreenX, clampedScreenY = Player.ClampToScreen(
        point, relPoint, screenX, screenY, (frameW or 0) * scale, (frameH or 0) * scale, screenW, screenH)

    return clampedScreenX / scale, clampedScreenY / scale
end

-- Builds one control's {enabled, active, disabledReason} entry.
-- `connected` gates everything uniformly (a disconnected
-- store disables every control, with one shared reason); `capable` is the
-- control's own finer-grained capability flag (canNext/canPrev/canSeek/
-- canLike) for controls the snapshot actually tracks one for -- callers
-- that have no such flag (play, shuffle, repeatMode, volume: the schema
-- carries no canShuffle/canRepeat/canVolume) pass `true`, so those are
-- enabled whenever merely connected, never individually gated beyond that.
-- `active` is forced false in the disconnected
-- branch rather than passed through. Inert today (ns.Fixture.Stop() always runs
-- ns.State.Reset(), which clears shuffle/liked/repeatMode/playing back to their falsy
-- defaults before `connected` ever goes false), but a real source that reports
-- `connected = false` without first clearing those fields must still never show play/
-- shuffle/repeat/like as lit while every one of them is also disabled -- "visibly disabled"
-- must mean exactly that, not "disabled but still glowing from stale data."
local function ControlEntry(connected, capable, active, reasonKey)
    if not connected then
        return { enabled = false, active = false, disabledReason = ns.L.WOWIFY_UI_REASON_NOT_CONNECTED }
    end
    if not capable then
        return { enabled = false, active = active, disabledReason = ns.L[reasonKey] }
    end
    return { enabled = true, active = active, disabledReason = nil }
end

-- ns.Player.ArtTexture(snapshot) -> string | nil
--
-- Pure: the cover texture path (no file extension) for a connected snapshot
-- whose artSlot is a number from 1 to 255, else nil.
function Player.ArtTexture(snapshot)
    if type(snapshot) ~= "table" or snapshot.connected ~= true then
        return nil
    end
    local slot = snapshot.artSlot
    if type(slot) ~= "number" or slot < 1 or slot > 255 or slot % 1 ~= 0 then
        return nil
    end
    return "Interface\\AddOns\\WoWify\\art\\a" .. string.format("%03d", slot)
end

-- ns.Player.ComputeControlState(snapshot) -> table
--
-- Pure: decides every control's enabled/active state (and, for a disabled
-- control, why) from the snapshot alone -- no frame touched, nothing read
-- from ns.Themes/ns.Widgets. The pinned test ("a 200-character
-- title does not change the computed control row position") is really
-- asserting this function is what it claims to be: it never reads
-- snapshot.title/artist/album at all, so no title length can possibly
-- change what it returns -- the actual "the control row never moves" is a
-- rendering fact (fixed-size, ellipsised labels; see UI/Widgets.lua's own
-- CreateLabel truncation), checked in the simulator/in-game, not here.
local REPEAT_ONE_BADGE = "1"

-- Whether the title scrolls instead of being cut: only in the compact layout,
-- and only when the user turned it on.
function Player.ShouldScrollTitle(layoutName, db)
    return layoutName == "compact" and db ~= nil and db.compactScrollTitle == true
end

function Player.ComputeControlState(snapshot)
    snapshot = snapshot or {}
    local connected = snapshot.connected == true
    local repeatMode = snapshot.repeatMode or "off"

    local repeatEntry = ControlEntry(connected, snapshot.canRepeat == true, repeatMode ~= "off",
        "WOWIFY_UI_REASON_NO_REPEAT")
    repeatEntry.mode = repeatMode
    -- "all" and "one" both light the button; the badge tells them apart.
    repeatEntry.badge = repeatMode == "one" and REPEAT_ONE_BADGE or nil

    local volumeEntry = ControlEntry(connected, true, nil, nil)
    volumeEntry.value = snapshot.volume or 0

    return {
        play = ControlEntry(connected, true, snapshot.playing == true, nil),
        next = ControlEntry(connected, snapshot.canNext == true, nil, "WOWIFY_UI_REASON_NO_NEXT"),
        prev = ControlEntry(connected, snapshot.canPrev == true, nil, "WOWIFY_UI_REASON_NO_PREV"),
        seek = ControlEntry(connected, snapshot.canSeek == true, nil, "WOWIFY_UI_REASON_NO_SEEK"),
        like = ControlEntry(connected, snapshot.canLike == true, snapshot.liked == true, "WOWIFY_UI_REASON_NO_LIKE"),
        shuffle = ControlEntry(connected, snapshot.canShuffle == true, snapshot.shuffle == true,
            "WOWIFY_UI_REASON_NO_SHUFFLE"),
        repeatMode = repeatEntry,
        volume = volumeEntry,
    }
end

-- The repeat button's cycle: off -> all -> one -> off. Anything else starts it.
local NEXT_REPEAT = { off = "all", all = "one", one = "off" }

function Player.NextRepeatMode(mode)
    return NEXT_REPEAT[mode] or "all"
end

-- One seek-bar drag, as pure state. The bar reports the ratio under the cursor
-- while the mouse is down (Update) and the release once (Release), so a drag
-- sends exactly one command, and the 0.5 s progress ticker leaves the bar alone
-- while IsActive() is true.
function Player.NewSeekDrag()
    local active, ratio = false, nil
    local drag = {}
    function drag.Update(value) active, ratio = true, value end
    function drag.IsActive() return active end
    function drag.Cancel() active, ratio = false, nil end
    -- The last ratio of the drag, or nil when there was none to release.
    function drag.Release()
        local last = active and ratio or nil
        active, ratio = false, nil
        return last
    end
    return drag
end

-- Formats a position in seconds as "m:ss"; nil (no position, or the
-- disconnected default) becomes the localized placeholder rather than
-- "0:00" -- matching the intent of the status bar (unknown
-- duration shows indeterminate, not a wrong number) extended to the time
-- labels sitting next to it.
local function FormatTime(seconds)
    if seconds == nil then
        return ns.L.WOWIFY_UI_TIME_PLACEHOLDER
    end
    -- Truncated, never rounded: a clock shows 0:41 until 0:42 has been
    -- reached, as the media app's own does. Rounding ran half a second ahead.
    seconds = math.floor(math.max(seconds, 0))
    local minutes = math.floor(seconds / 60)
    local secs = seconds % 60
    return ("%d:%02d"):format(minutes, secs)
end

-- ============================================================================
-- Structural constants -- plain pixel sizes outside the theme schema (a
-- button's own size, an art frame's own size, a layout's own width/height)
-- are ordinary named constants, same precedent as Widgets.lua's own
-- HEADER_HEIGHT_PLATE/ICON_BUTTON_DEFAULT_SIZE -- never theme tokens
-- themselves. Gaps *between* regions use theme.spacing; the inset from the
-- panel's own border (left/right/top-below-header/bottom) uses
-- theme.panelInset, via panel.Content (Widgets.CreatePanel) -- both read
-- fresh from ns.Themes.Current() inside ApplyLayout below, per CLAUDE.md:
-- "a colour, font, texture path or inset literal anywhere in UI/ outside
-- Themes.lua is a defect."
-- ============================================================================

local DEFAULT_LAYOUT = "standard"
local LAYOUT_NAMES = { compact = true, standard = true, expanded = true }

-- Settings.lua's Scale slider's own default,
-- matching the slider's 0.5..1.5 range.
-- Account-wide (ns.db.scale), not per-character profile like
-- layout/lock.
local DEFAULT_SCALE = 1

local COMPACT_WIDTH, COMPACT_HEIGHT = 380, 42
local COMPACT_ART_SIZE = 30
local COMPACT_SIDE_BUTTON_SIZE = 20
local COMPACT_MAIN_BUTTON_SIZE = 24
local COMPACT_BAR_HEIGHT = 4
local COMPACT_TITLE_WIDTH = 120

local STANDARD_WIDTH = 320
-- There used to be a flat STANDARD_HEIGHT = 215 guess here,
-- which left a large dead gap below the volume row (the actual stacked
-- content needs noticeably less). ApplyLayout now computes the panel's
-- total height from the real sum of every stacked region's own height plus
-- the gaps between them (theme.spacing) and the top/bottom insets
-- (theme.panelInset, via ns.Widgets.HeaderHeight for the header's own
-- contribution) -- "the panel hugs its content" instead of
-- a constant nobody re-derived when a region's height changed.
local STANDARD_ART_SIZE = 80
local STANDARD_SIDE_BUTTON_SIZE = 26
local STANDARD_MAIN_BUTTON_SIZE = 32
local STANDARD_BAR_HEIGHT = 7
local VOLUME_BAR_HEIGHT = 5
local VOLUME_LABEL_WIDTH = 28
local VOLUME_PERCENT_WIDTH = 32

local EXPANDED_EXTRA_HEIGHT = 110

local TITLE_LABEL_HEIGHT = 16
local ARTIST_LABEL_HEIGHT = 14
local ALBUM_LABEL_HEIGHT = 12
local TIME_LABEL_HEIGHT = 12
local VOLUME_ROW_HEIGHT = 14
local TEXT_LINE_GAP = 3
local TITLE_ARTIST_GAP = 4

-- The player always anchors via CENTER/CENTER to UIParent: position is
-- stored as a plain (x, y) pixel offset from screen centre, which makes
-- "no saved position yet" and "centred" the same value (0, 0) -- see
-- ClampToScreen's own "survives a nil or zero saved position" comment.
local ANCHOR_POINT, ANCHOR_REL_POINT = "CENTER", "CENTER"

-- ============================================================================
-- Module state -- the one frame tree (nil until EnsureBuilt's first run)
-- and the per-character profile (nil until EnsureProfile's first run).
-- Both lazy: nothing here touches a WoW API or ns.db at file-load time.
-- ============================================================================

local panel
local header
local art
local titleLabel, artistLabel, albumLabel
local bar, elapsedLabel, totalLabel
local transportRow, prevButton, playButton, pauseButton, nextButton
local shuffleButton, repeatButton, likeButton
local volumeRow, volumeLabel, volumeBar, volumePercentLabel
local expandedRegion, tabStrip

local currentLayout = DEFAULT_LAYOUT
local compactDragEnabled = true

local profile
local stateUnsubscribe, themeUnsubscribe
local progressTicker
local seekDrag = Player.NewSeekDrag()

-- Calls ns.Link.Controls[name](...) when the link layer is loaded; a refusal is
-- already visible as a disabled button, so the result is dropped.
local function Control(name, ...)
    local controls = ns.Link and ns.Link.Controls
    if controls then controls[name](...) end
end

-- ============================================================================
-- Per-character profile (WoWifyDB.profiles[name - realm])
-- ============================================================================

local function ProfileKey()
    local name = (UnitName and UnitName("player")) or "Unknown"
    local realm = (GetRealmName and GetRealmName()) or ""
    return name .. " - " .. realm
end

-- Idempotent: safe to call from any public function before touching
-- `profile`. Only ever reads/writes ns.db (set by Core.lua's ADDON_LOADED
-- handler before this is ever called -- see Player.Init below), never a
-- frame, so it is safe long before EnsureBuilt() ever runs.
local function EnsureProfile()
    if profile then
        return profile
    end

    ns.db.profiles = ns.db.profiles or {}
    local key = ProfileKey()
    ns.db.profiles[key] = ns.db.profiles[key] or {}
    profile = ns.db.profiles[key]

    if profile.layout == nil or not LAYOUT_NAMES[profile.layout] then
        profile.layout = DEFAULT_LAYOUT
    end
    if profile.locked == nil then
        profile.locked = false
    end

    return profile
end

-- Called from Core.lua's ADDON_LOADED handler: "create the player on
-- load." This only wires up the persisted-settings plumbing (so
-- GetLayout()/IsLocked() answer correctly the instant anything asks, even
-- before the player is ever shown); the frame tree itself still only
-- builds lazily on the first Show().
function Player.Init()
    EnsureProfile()
end

-- ============================================================================
-- Frame tree -- built once, lazily, on the first Show() (or the first
-- SetLayout()/Lock() call, if one happens to come first; EnsureBuilt()
-- itself is what's idempotent, not any particular caller).
-- ============================================================================

-- Stores the panel's position in actual SCREEN pixels, not the raw (x, y)
-- SetPoint/GetPoint themselves use -- see ClampToScreenAtScale's own
-- comment: a raw offset means a different real screen location depending
-- on the frame's scale at the time, so a screen-pixel value is the only
-- one that still means the same place after the scale later changes (via
-- the Settings slider, with no intervening drag to re-save it).
local function SavePosition()
    if not panel then
        return
    end
    -- Derived from the frame's rect, never from GetPoint: see
    -- Player.RectToCenterOffset for why the anchor cannot be trusted here.
    -- A frame that has never been laid out reports nil edges; leaving the
    -- saved position untouched in that case is right, since there is nothing
    -- real to record and overwriting it with zeros would silently re-centre
    -- the player on the user's next login.
    local left, bottom = panel:GetLeft(), panel:GetBottom()
    local right, top = panel:GetRight(), panel:GetTop()
    if not (left and bottom and right and top) then
        return
    end

    local x, y = Player.RectToCenterOffset(
        left, bottom, right, top, panel:GetScale() or 1,
        UIParent:GetWidth(), UIParent:GetHeight())
    EnsureProfile().position = { x = x, y = y }
end

-- Re-clamps and re-applies the panel's position for whatever scale is
-- CURRENTLY active (read fresh via panel:GetScale(), never cached) --
-- called both at build time and, from Player.SetScale below, every time
-- the scale changes live, so a position that was fully on screen at one
-- scale can never be left hanging off the edge at another.
local function RestorePosition()
    local screenW, screenH = UIParent:GetWidth(), UIParent:GetHeight()
    local frameW, frameH = panel:GetWidth(), panel:GetHeight()
    local saved = EnsureProfile().position
    local screenX = saved and saved.x or nil
    local screenY = saved and saved.y or nil
    local scale = panel:GetScale() or 1

    local rawX, rawY = Player.ClampToScreenAtScale(
        ANCHOR_POINT, ANCHOR_REL_POINT, screenX, screenY, frameW, frameH, scale, screenW, screenH)

    -- SetClampedToScreen hands the CLIENT its own keep-on-screen logic, and
    -- when it clamps it RE-ANCHORS the frame -- /wowify debug reported
    -- point=LEFT/LEFT moments after this function had explicitly set CENTER,
    -- with the panel shoved against the left edge despite a saved offset of
    -- ~0 (user, 2026-11-23). Two clamping systems were fighting, and the
    -- client's runs last.
    --
    -- It also explains why "/wowify scale 1.4" looked fine while the settings
    -- slider made the player vanish: the command fires one scale change, so
    -- the client clamps once and merely nudges the frame, whereas dragging the
    -- slider fires one per notch and it walks off the screen.
    --
    -- Clamping stays ON for dragging, which is the only place it earns its
    -- keep (it stops the user pulling the panel off the edge). It is simply
    -- not allowed to interfere while WE are the ones doing the positioning:
    -- ClampToScreenAtScale above has already put the frame on screen, and
    -- unlike the client's version it preserves the CENTER anchor that
    -- SavePosition and RestorePosition both depend on.
    panel:SetClampedToScreen(false)
    panel:ClearAllPoints()
    panel:SetPoint(ANCHOR_POINT, UIParent, ANCHOR_REL_POINT, rawX, rawY)
    panel:SetClampedToScreen(true)
end

local function ApplyLock()
    local locked = EnsureProfile().locked == true
    if header then
        header:SetDragEnabled(not locked)
    end
    compactDragEnabled = not locked
end

-- Repositions/resizes/shows/hides every region for `layoutName`. Never
-- creates or destroys a widget (SetLayout shows,
-- hides and resizes regions; it never rebuilds). Reads theme.spacing/
-- theme.panelInset fresh every call (rather than caching them) so a live
-- theme edit to either token is reflected the next time this runs, which
-- FullRefresh below ensures happens on every theme change too, not just
-- an explicit layout switch.
--
-- Every anchor below resolves against `panel.Content`
-- (the border-inset child frame Widgets.CreatePanel builds) instead of
-- `panel` itself, and every element that needs a specific pixel width gets
-- it via an explicit, computed :SetWidth() number rather than a second
-- SetPoint call sourced from a DIFFERENT relativeTo frame than its first
-- point. The old code mixed, e.g., `bar:SetPoint("TOPLEFT", art, ...)` with
-- `bar:SetPoint("TOPRIGHT", panel, ..., 0)` -- two points that both claim
-- to set "the top edge," from two frames whose actual Y values are nowhere
-- near each other, with an explicit SetHeight also fighting over the same
-- dimension. That is not a supported WoW anchoring pattern once a frame
-- also has an explicit size, and is what let the bar (and the elapsed/
-- total labels anchored off its corners) end up in an undefined rectangle,
-- rendering outside the panel. Every width below is instead a plain number
-- computed from constants already known at this point (panel width, art
-- size, panelInset, spacing) -- there is nothing left to resolve
-- ambiguously.
local function ApplyLayout(layoutName)
    currentLayout = layoutName
    local theme = ns.Themes.Current()
    local isCompact = layoutName == "compact"

    -- Forces the thinner nineslice-tooltip look under the
    -- ornate nineslice-dialog style while compact, regardless of which
    -- theme preset is active -- see Widgets.CreatePanel's own comment.
    panel:SetCompact(isCompact)

    if isCompact then
        panel:SetSize(COMPACT_WIDTH, COMPACT_HEIGHT)
        header:Hide()

        local contentWidth = COMPACT_WIDTH - 2 * theme.panelInset
        local transportWidth = COMPACT_MAIN_BUTTON_SIZE + 2 * (COMPACT_SIDE_BUTTON_SIZE + theme.spacing)
        -- The column that holds the stacked title/artist line and the bar
        -- beneath it -- everything between the art and the transport
        -- controls (it takes whatever width is left over).
        local metaWidth = contentWidth - COMPACT_ART_SIZE - theme.spacing - transportWidth - theme.spacing
        local artistWidth = metaWidth - COMPACT_TITLE_WIDTH - TITLE_ARTIST_GAP

        art:SetSize(COMPACT_ART_SIZE, COMPACT_ART_SIZE)
        art:ClearAllPoints()
        art:SetPoint("LEFT", panel.Content, "LEFT", 0, 0)

        transportRow:ClearAllPoints()
        transportRow:SetPoint("RIGHT", panel.Content, "RIGHT", 0, 0)
        transportRow:SetSize(transportWidth, COMPACT_MAIN_BUTTON_SIZE)

        prevButton:SetSize(COMPACT_SIDE_BUTTON_SIZE, COMPACT_SIDE_BUTTON_SIZE)
        nextButton:SetSize(COMPACT_SIDE_BUTTON_SIZE, COMPACT_SIDE_BUTTON_SIZE)
        playButton:SetSize(COMPACT_MAIN_BUTTON_SIZE, COMPACT_MAIN_BUTTON_SIZE)
        pauseButton:SetSize(COMPACT_MAIN_BUTTON_SIZE, COMPACT_MAIN_BUTTON_SIZE)

        shuffleButton:Hide()
        repeatButton:Hide()
        likeButton:Hide()
        albumLabel:Hide()
        elapsedLabel:Hide()
        totalLabel:Hide()
        volumeRow:Hide()
        expandedRegion:Hide()

        titleLabel:ClearAllPoints()
        titleLabel:SetPoint("TOPLEFT", art, "TOPRIGHT", theme.spacing, 0)
        titleLabel:SetSize(COMPACT_TITLE_WIDTH, TITLE_LABEL_HEIGHT)

        -- Single anchor (LEFT, from titleLabel) + a computed width, not a
        -- second RIGHT point sourced from transportRow -- titleLabel and
        -- transportRow are vertically centred on DIFFERENT things (art's
        -- top vs. the whole content height), so a LEFT+RIGHT pair drawn
        -- from both together was the exact same "two sources disagree on
        -- the shared axis, plus an explicit size" conflict described above,
        -- just on the horizontal-centring axis instead of the vertical one.
        artistLabel:ClearAllPoints()
        artistLabel:SetPoint("LEFT", titleLabel, "RIGHT", TITLE_ARTIST_GAP, 0)
        artistLabel:SetWidth(math.max(artistWidth, 0))
        artistLabel:SetHeight(ARTIST_LABEL_HEIGHT)

        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", titleLabel, "BOTTOMLEFT", 0, -TEXT_LINE_GAP)
        bar:SetWidth(metaWidth)
        bar:SetHeight(COMPACT_BAR_HEIGHT)
    else -- "standard" or "expanded"
        local isExpanded = layoutName == "expanded"
        header:Show()

        local contentWidth = STANDARD_WIDTH - 2 * theme.panelInset
        local metaWidth = contentWidth - STANDARD_ART_SIZE - theme.spacing

        -- X used to be a
        -- SECOND theme.panelInset offset from header's own left edge -- that
        -- was only correct while the header itself sat flush with panel's
        -- raw edge. Now that Widgets.CreateHeader insets the
        -- header band by panelInset itself (see its own ApplyStyle
        -- comment), header's left edge already IS panel.Content's left edge
        -- -- a second panelInset here would double-count the border
        -- clearance. X offset is 0. Y still comes from header's bottom
        -- (the only reliable way to flow below a header whose real height
        -- varies by theme without reading header:GetHeight() -- see
        -- Widgets.HeaderHeight's own comment) with a plain theme.spacing
        -- gap, not another panelInset -- the accepted design's header-to-content
        -- gap (head bottom y=99, next row top y=111, i.e. a 12px gap on a
        -- 22px header) is a small cosmetic gap, not a second border-
        -- clearance inset; the previous panelInset-sized gap here (24 for
        -- Azeroth) was most of the "too much dead space".
        art:SetSize(STANDARD_ART_SIZE, STANDARD_ART_SIZE)
        art:ClearAllPoints()
        art:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -theme.spacing)

        titleLabel:ClearAllPoints()
        titleLabel:SetPoint("TOPLEFT", art, "TOPRIGHT", theme.spacing, 0)
        titleLabel:SetWidth(metaWidth)
        titleLabel:SetHeight(TITLE_LABEL_HEIGHT)

        artistLabel:ClearAllPoints()
        artistLabel:SetPoint("TOPLEFT", titleLabel, "BOTTOMLEFT", 0, -TEXT_LINE_GAP)
        artistLabel:SetWidth(metaWidth)
        artistLabel:SetHeight(ARTIST_LABEL_HEIGHT)
        artistLabel:Show()

        albumLabel:ClearAllPoints()
        albumLabel:SetPoint("TOPLEFT", artistLabel, "BOTTOMLEFT", 0, -TEXT_LINE_GAP)
        albumLabel:SetWidth(metaWidth)
        albumLabel:SetHeight(ALBUM_LABEL_HEIGHT)

        -- art is taller than the stacked title/artist/album column in every
        -- theme's current font sizes, so the bar/transport/volume stack
        -- starts below ART's bottom, not the (shorter) text column's --
        -- matching the design, where the bar's own top sits level with the
        -- art's bottom regardless of how little text space is used above it.
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", art, "BOTTOMLEFT", 0, -theme.spacing)
        bar:SetWidth(contentWidth)
        bar:SetHeight(STANDARD_BAR_HEIGHT)

        elapsedLabel:Show()
        totalLabel:Show()
        -- elapsedLabel/totalLabel share the SAME anchor and width (the
        -- label wrapper's own justify, set once in EnsureBuilt, is what
        -- actually separates them: elapsed hugs the left edge, total hugs
        -- the right) -- this is what keeps the original "0:30 and 0:42
        -- render completely outside the frame" bug from recurring: there is
        -- only ever ONE source of truth for this row's rectangle, never a
        -- second, independently-sourced point that could disagree with it.
        elapsedLabel:ClearAllPoints()
        elapsedLabel:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -TEXT_LINE_GAP)
        elapsedLabel:SetWidth(contentWidth)
        elapsedLabel:SetHeight(TIME_LABEL_HEIGHT)
        totalLabel:ClearAllPoints()
        totalLabel:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -TEXT_LINE_GAP)
        totalLabel:SetWidth(contentWidth)
        totalLabel:SetHeight(TIME_LABEL_HEIGHT)

        -- transportRow/volumeRow's own TOPLEFT+TOPRIGHT pairs are safe as-is
        -- (unlike the ones removed above): both points of each pair are
        -- sourced from the SAME single frame (elapsedLabel/totalLabel share
        -- one rectangle now; transportRow is one frame), so there is only
        -- ever one Y value in play, never two disagreeing ones.
        transportRow:ClearAllPoints()
        transportRow:SetPoint("TOPLEFT", elapsedLabel, "BOTTOMLEFT", 0, -theme.spacing)
        transportRow:SetPoint("TOPRIGHT", totalLabel, "BOTTOMRIGHT", 0, -theme.spacing)
        transportRow:SetHeight(STANDARD_MAIN_BUTTON_SIZE)

        prevButton:SetSize(STANDARD_SIDE_BUTTON_SIZE, STANDARD_SIDE_BUTTON_SIZE)
        nextButton:SetSize(STANDARD_SIDE_BUTTON_SIZE, STANDARD_SIDE_BUTTON_SIZE)
        playButton:SetSize(STANDARD_MAIN_BUTTON_SIZE, STANDARD_MAIN_BUTTON_SIZE)
        pauseButton:SetSize(STANDARD_MAIN_BUTTON_SIZE, STANDARD_MAIN_BUTTON_SIZE)

        shuffleButton:Show()
        repeatButton:Show()
        likeButton:Show()

        volumeRow:Show()
        volumeRow:ClearAllPoints()
        volumeRow:SetPoint("TOPLEFT", transportRow, "BOTTOMLEFT", 0, -theme.spacing)
        volumeRow:SetPoint("TOPRIGHT", transportRow, "BOTTOMRIGHT", 0, -theme.spacing)
        volumeRow:SetHeight(VOLUME_ROW_HEIGHT)

        expandedRegion:SetShown(isExpanded)
        if isExpanded then
            expandedRegion:ClearAllPoints()
            expandedRegion:SetPoint("TOPLEFT", volumeRow, "BOTTOMLEFT", 0, -theme.spacing)
            expandedRegion:SetPoint("TOPRIGHT", volumeRow, "BOTTOMRIGHT", 0, -theme.spacing)
            -- TOP from volumeRow, BOTTOM from panel.Content: a legitimate
            -- WoW "stretch between two independent anchors" pairing (unlike
            -- the removed cases above) because the two points name
            -- DIFFERENT edges (top vs. bottom) and nothing here also calls
            -- an explicit SetHeight to fight over the same dimension.
            expandedRegion:SetPoint("BOTTOM", panel.Content, "BOTTOM", 0, 0)
        end

        -- The panel used to be a flat STANDARD_HEIGHT = 215
        -- guess, taller than the stack of regions it actually holds, with a
        -- dead gap below the volume row. This is the real sum: header +
        -- the gap below it, the taller of (art) or (the stacked text
        -- column), every gap and row down to the volume row, then the
        -- bottom inset -- "the panel hugs its content."
        local headerHeight = ns.Widgets.HeaderHeight(theme)
        local metaBlockHeight = TITLE_LABEL_HEIGHT + TEXT_LINE_GAP + ARTIST_LABEL_HEIGHT
            + TEXT_LINE_GAP + ALBUM_LABEL_HEIGHT
        local topRowHeight = math.max(STANDARD_ART_SIZE, metaBlockHeight)
        local contentHeight = topRowHeight
            + theme.spacing + STANDARD_BAR_HEIGHT
            + TEXT_LINE_GAP + TIME_LABEL_HEIGHT
            + theme.spacing + STANDARD_MAIN_BUTTON_SIZE
            + theme.spacing + VOLUME_ROW_HEIGHT
        -- This used to sum to
        -- headerHeight + spacing + contentHeight + panelInset -- ONE
        -- panelInset term. But the real anchor chain now spends a
        -- panelInset BEFORE the header even starts too (header:SetPoint
        -- insets it from panel's top by panelInset -- Widgets.CreateHeader,
        -- the fix for the plate-clipped-by-the-border bug). The
        -- single panelInset term here was silently absorbed by that leading
        -- inset instead of ever reaching the bottom: volumeRow's real
        -- bottom edge (panelInset + headerHeight + spacing + contentHeight,
        -- walking the actual TOPLEFT/BOTTOMLEFT chain from header down)
        -- came out EXACTLY equal to this old panelHeight, i.e. panel:SetSize
        -- made the frame exactly as tall as the content's own bottom edge --
        -- zero clearance, so the volume row rendered flush with (reported:
        -- past) the bottom border. Two panelInset terms now: one for the
        -- top inset before the header, one for the bottom inset after the
        -- volume row -- symmetric with panel.Content's own top+bottom inset
        -- in Widgets.CreatePanel.
        local panelHeight = theme.panelInset + headerHeight + theme.spacing + contentHeight + theme.panelInset
            + (isExpanded and EXPANDED_EXTRA_HEIGHT or 0)
        panel:SetSize(STANDARD_WIDTH, panelHeight)
    end

    -- Shared transport-row internals: identical anchoring regardless of
    -- compact vs. standard/expanded, just different button sizes (set
    -- above) and gaps (theme.spacing, read fresh above either way).
    playButton:ClearAllPoints()
    playButton:SetPoint("CENTER", transportRow, "CENTER", 0, 0)
    pauseButton:ClearAllPoints()
    pauseButton:SetPoint("CENTER", transportRow, "CENTER", 0, 0)
    prevButton:ClearAllPoints()
    prevButton:SetPoint("RIGHT", playButton, "LEFT", -theme.spacing, 0)
    nextButton:ClearAllPoints()
    nextButton:SetPoint("LEFT", playButton, "RIGHT", theme.spacing, 0)

    if layoutName ~= "compact" then
        -- Shuffle/repeat/like sit flush against transportRow's own edges,
        -- matching the accepted design exactly: the design's side controls
        -- are genuinely flush against the control row's edges, not a
        -- rendering illusion. (An earlier version chained them off the
        -- prev/play/next trio because a screenshot read as "flung to the
        -- edges"; that look was the screenshot's own 2.6x magnification,
        -- not the layout.)
        shuffleButton:ClearAllPoints()
        shuffleButton:SetPoint("LEFT", transportRow, "LEFT", 0, 0)
        repeatButton:ClearAllPoints()
        repeatButton:SetPoint("LEFT", shuffleButton, "RIGHT", theme.spacing, 0)
        likeButton:ClearAllPoints()
        likeButton:SetPoint("RIGHT", transportRow, "RIGHT", 0, 0)

        volumeLabel:ClearAllPoints()
        volumeLabel:SetPoint("LEFT", volumeRow, "LEFT", 0, 0)
        volumeLabel:SetSize(VOLUME_LABEL_WIDTH, VOLUME_ROW_HEIGHT)

        volumePercentLabel:ClearAllPoints()
        volumePercentLabel:SetPoint("RIGHT", volumeRow, "RIGHT", 0, 0)
        volumePercentLabel:SetSize(VOLUME_PERCENT_WIDTH, VOLUME_ROW_HEIGHT)

        volumeBar:ClearAllPoints()
        volumeBar:SetPoint("LEFT", volumeLabel, "RIGHT", theme.spacing, 0)
        volumeBar:SetPoint("RIGHT", volumePercentLabel, "LEFT", -theme.spacing, 0)
        volumeBar:SetHeight(VOLUME_BAR_HEIGHT)
    end
end

-- Pushes the current ns.State snapshot into every widget: text, art,
-- progress, and every control's enabled/active/disabledReason via
-- ComputeControlState. The disconnected state renders
-- through the exact same code path as connected -- no branch skips a
-- widget entirely -- so it can never come out half-populated: the art
-- frame and the progress bar already default to their own "nothing yet"
-- look (CreateArtFrame's placeholder; CreateStatusBar's indeterminate mode
-- for ns.State.Progress() == nil) and every control always gets an
-- explicit enabled/disabled call with a reason, never silently skipped.
local function RenderSnapshot(snapshot)
    if not panel then
        return
    end
    snapshot = snapshot or ns.State.Get()

    local controlState = Player.ComputeControlState(snapshot)
    local connected = snapshot.connected == true

    if connected then
        if Player.ShouldScrollTitle(currentLayout, ns.db) then
            titleLabel:SetTextScrolling(snapshot.title or ns.L.WOWIFY_UI_UNKNOWN_TRACK)
        else
            titleLabel:SetTextTruncated(snapshot.title or ns.L.WOWIFY_UI_UNKNOWN_TRACK)
        end
        artistLabel:SetTextTruncated(snapshot.artist or "")
        -- Compact has no album row at all (ApplyLayout never anchors
        -- albumLabel for it) -- gate on currentLayout too, or a connected
        -- snapshot with a real album would re-Show() it here with a stale
        -- position left over from the last standard/expanded layout.
        if currentLayout ~= "compact" and snapshot.album and snapshot.album ~= "" then
            albumLabel:SetTextTruncated(snapshot.album)
            albumLabel:Show()
        else
            albumLabel:Hide()
        end
    else
        titleLabel:SetTextTruncated(ns.L.WOWIFY_UI_NOT_CONNECTED)
        artistLabel:SetTextTruncated(ns.L.WOWIFY_UI_NOT_CONNECTED_HINT)
        albumLabel:Hide()
    end

    -- The cover is a pre-existing file the companion rewrites; no texture
    -- path means the themed placeholder.
    local artTexture = Player.ArtTexture(snapshot)
    art:SetArt(artTexture and { texture = artTexture } or nil)

    -- The bar is draggable when the source can seek; otherwise it carries the
    -- disabledReason ComputeControlState computed for "seek", so hovering it
    -- explains itself exactly like every button already does.
    bar:SetCanSeek(controlState.seek.enabled, controlState.seek.disabledReason)
    -- The bar drops a drag in progress when seeking turns off (no release will
    -- come), so the player must stop following the cursor too.
    if not controlState.seek.enabled then seekDrag.Cancel() end

    -- Disconnected -- the NORMAL
    -- state today, not a transient loading moment -- now gets the static,
    -- dimmed indeterminate look (bar:SetIndeterminate(true, true)) instead
    -- of the animated bounce ns.State.Progress()'s own nil result would
    -- otherwise drive it into via SetProgress. A CONNECTED source with a
    -- still-unknown duration (a live stream) keeps the
    -- genuinely-animated look via the unchanged bar:SetProgress call.
    -- While the user drags the bar it shows the cursor, not the state.
    local dragging = seekDrag.IsActive()
    if not connected then
        bar:SetIndeterminate(true, true)
    elseif not dragging then
        bar:SetProgress(ns.State.Progress())
    end

    local position = connected and ns.State.EffectivePosition() or nil
    local duration = connected and snapshot.duration or nil
    if not dragging then
        elapsedLabel:SetText(FormatTime(position))
    end
    totalLabel:SetText(FormatTime(duration))

    playButton:SetShown(controlState.play.active ~= true)
    pauseButton:SetShown(controlState.play.active == true)
    playButton:SetButtonEnabled(controlState.play.enabled, controlState.play.disabledReason)
    pauseButton:SetButtonEnabled(controlState.play.enabled, controlState.play.disabledReason)

    prevButton:SetButtonEnabled(controlState.prev.enabled, controlState.prev.disabledReason)
    nextButton:SetButtonEnabled(controlState.next.enabled, controlState.next.disabledReason)

    shuffleButton:SetButtonEnabled(controlState.shuffle.enabled, controlState.shuffle.disabledReason)
    shuffleButton:SetActive(controlState.shuffle.active)

    repeatButton:SetButtonEnabled(controlState.repeatMode.enabled, controlState.repeatMode.disabledReason)
    repeatButton:SetActive(controlState.repeatMode.active)
    repeatButton:SetBadge(controlState.repeatMode.badge)

    likeButton:SetButtonEnabled(controlState.like.enabled, controlState.like.disabledReason)
    likeButton:SetActive(controlState.like.active)

    volumeBar:SetCanSeek(false, controlState.volume.disabledReason)
    if controlState.volume.enabled then
        volumeBar:SetProgress(controlState.volume.value)
        volumePercentLabel:SetText(("%d%%"):format(math.floor(controlState.volume.value * 100 + 0.5)))
    else
        volumeBar:SetProgress(0)
        volumePercentLabel:SetText(ns.L.WOWIFY_UI_VOLUME_PLACEHOLDER)
    end
end

-- Re-reads theme.spacing/padding into the layout AND re-renders the
-- current snapshot. Called on every ns.State change and every ns.Themes
-- change while the panel is shown (see EnsureBuilt's OnShow/OnHide hooks
-- below) -- this is what makes a live theme-preset switch move
-- spacing-dependent positions immediately, the same way every widget's own
-- AttachThemeAutoRestyle already makes colours/fonts update live.
-- The bar and the elapsed time between state changes. State only changes when
-- the companion says something, and a live link says "nothing changed" for
-- most of a track (or sends a state every few seconds), so without this the
-- bar would stand still or move in jumps. The demo fixture hid that by
-- re-stamping the position every second. Runs only while the panel is shown,
-- and does nothing unless something is playing.
local PROGRESS_TICK_SECONDS = 0.5 -- two looks a second, so the seconds never skip one

local function TickProgress()
    local state = ns.State.Get()
    if not (state.connected and state.playing) or not bar then return end
    if seekDrag.IsActive() then return end -- the bar follows the cursor until release
    bar:SetProgress(ns.State.Progress())
    elapsedLabel:SetText(FormatTime(ns.State.EffectivePosition()))
end

local function FullRefresh()
    if not panel then
        return
    end
    ApplyLayout(currentLayout)
    ns.Widgets.RefreshHairlines() -- cheap, and covers a scale change made while hidden
    RenderSnapshot(ns.State.Get())
end

-- ============================================================================
-- The expanded layout's tab strip (Lyrics, Playlists, Search,
-- Queue, Zones -- order matches the accepted design's tab row exactly).
-- Playlists/Queue share ns.Panes.List.Create; Search/Zones each get a
-- plain centred "coming with the companion" message rather than being
-- hidden tabs: they need a companion
-- that does not exist yet, so the pane says so rather than pretending
-- they are coming imminently.
-- ============================================================================

local LIST_ROW_PADDING = 6

-- Sets a row FontString's placeholder font immediately on creation (the
-- same "never let a freshly created FontString go without a font" rule
-- UI/Widgets.lua's SetPlaceholderFont and UI/Tabs.lua/UI/Panes/Lyrics.lua's
-- own copies of it already follow) -- the real font/colour is re-applied
-- unconditionally on every bind below regardless, since ns.Panes.List
-- reuses row buttons across unrelated data as the list scrolls.
local function SetRowPlaceholderFont(fontString)
    local theme = ns.Themes.Current()
    fontString:SetFont(theme.fontFace, theme.fontSizeSmall, "")
end

-- A list row is a main text on the left and a detail on the right. Laid out
-- after both texts are set: the detail takes its own width, up to
-- LIST_ROW_DETAIL_SHARE of the row, and the main text gets the rest, so
-- neither can run into the other; whatever does not fit is cut with an
-- ellipsis by the client (a one-line font string with a fixed width).
local LIST_ROW_DETAIL_SHARE = 0.4
local LIST_ROW_TEXT_GAP = 10
local LIST_ROW_FALLBACK_WIDTH = 300 -- a row asked for its width before it has one

local function NaturalWidth(fontString)
    fontString:SetWidth(0) -- unconstrained, so the measure is of the whole text
    local measure = fontString.GetUnboundedStringWidth or fontString.GetStringWidth
    local width = measure(fontString)
    return type(width) == "number" and width or 0
end

local function LayoutRowTexts(button, main, detail)
    local rowWidth = button:GetWidth()
    if type(rowWidth) ~= "number" or rowWidth <= 0 then
        rowWidth = LIST_ROW_FALLBACK_WIDTH
    end
    local inner = rowWidth - 2 * LIST_ROW_PADDING
    local detailWidth = math.min(NaturalWidth(detail), math.floor(inner * LIST_ROW_DETAIL_SHARE))
    detail:SetWordWrap(false)
    detail:SetJustifyH("RIGHT")
    detail:SetWidth(math.max(detailWidth, 1))
    main:SetWordWrap(false)
    main:SetJustifyH("LEFT")
    main:SetWidth(math.max(inner - detailWidth - (detailWidth > 0 and LIST_ROW_TEXT_GAP or 0), 1))
end

-- "%d songs"/"%d song" picked by count: a bare
-- "%d songs" read as "1 songs" for a single-track playlist.
local function FormatTrackCount(count)
    count = count or 0
    if count == 1 then
        return ns.L.WOWIFY_PANE_LIST_TRACK_COUNT_ONE:format(count)
    end
    return ns.L.WOWIFY_PANE_LIST_TRACK_COUNT:format(count)
end

-- opts.renderRow for the Playlists tab's ns.Panes.List pane. `data` is one
-- entry of ns.State.Get().playlists (ns.Fixture's own shape: { name,
-- trackCount }). `isFirstBind` is ns.Panes.List's own signal (see
-- List.BindButtonToList's comment): true exactly when THIS row button's
-- ownership just changed to the Playlists pane, including a hand-off from
-- a DIFFERENT renderer (Queue's) that left ITS OWN fields on the same
-- physical button. ns.Panes.List itself already hides every foreign
-- field the instant that happens (the real fix -- the earlier
-- per-renderer `playlistRowBuilt` flag only stopped the
-- CRASH, not a silent overlay: Queue's TitleText/ArtistText stayed
-- SHOWN underneath Playlists' own NameText/CountText, same layer, no Lua
-- error). This function's own job is now just: reuse NameText/CountText
-- if this exact button already has them (never recreate -- they are
-- never destroyed, only hidden, so recreating would leak a new FontString
-- every hand-off), and re-:Show() them on every isFirstBind, since
-- ns.Panes.List's wipe just hid them (even if THIS renderer owned them
-- the previous time around).
local function RenderPlaylistRow(button, data, index, isFirstBind)
    if not button.NameText then
        button.NameText = button:CreateFontString(nil, "OVERLAY")
        button.NameText:SetPoint("LEFT", button, "LEFT", LIST_ROW_PADDING, 0)
        button.CountText = button:CreateFontString(nil, "OVERLAY")
        button.CountText:SetPoint("RIGHT", button, "RIGHT", -LIST_ROW_PADDING, 0)
        SetRowPlaceholderFont(button.NameText)
        SetRowPlaceholderFont(button.CountText)
    end
    if isFirstBind then
        button.NameText:Show()
        button.CountText:Show()
    end

    local theme = ns.Themes.Current()
    button.NameText:SetFont(theme.fontFace, theme.fontSizeBody, "")
    button.NameText:SetTextColor(theme.textBody.r, theme.textBody.g, theme.textBody.b, theme.textBody.a)
    button.CountText:SetFont(theme.fontFace, theme.fontSizeSmall, "")
    button.CountText:SetTextColor(theme.textMuted.r, theme.textMuted.g, theme.textMuted.b, theme.textMuted.a)

    button.NameText:SetText((data and data.name) or "")
    button.CountText:SetText(FormatTrackCount(data and data.trackCount))
    LayoutRowTexts(button, button.NameText, button.CountText)
end

-- The right-hand text of a queue row: the artist, then the track's length
-- when it is known. `data.duration` is in seconds.
function Player.QueueRowDetail(data)
    local artist = (data and data.artist) or ""
    local duration = data and data.duration
    if type(duration) ~= "number" or duration <= 0 then
        return artist
    end
    if artist == "" then
        return FormatTime(duration)
    end
    return artist .. "  " .. FormatTime(duration)
end

-- opts.renderRow for the Queue tab's ns.Panes.List pane. `data` is one
-- entry of ns.State.Get().queue ({ title, artist, duration }; the fixture's own
-- tracks carry more, and the link's decoded rows are exactly these three). See RenderPlaylistRow's own comment
-- above for the full reasoning -- this is the same pattern, mirrored.
local function RenderQueueRow(button, data, index, isFirstBind)
    if not button.TitleText then
        button.TitleText = button:CreateFontString(nil, "OVERLAY")
        button.TitleText:SetPoint("LEFT", button, "LEFT", LIST_ROW_PADDING, 0)
        button.ArtistText = button:CreateFontString(nil, "OVERLAY")
        button.ArtistText:SetPoint("RIGHT", button, "RIGHT", -LIST_ROW_PADDING, 0)
        SetRowPlaceholderFont(button.TitleText)
        SetRowPlaceholderFont(button.ArtistText)
    end
    if isFirstBind then
        button.TitleText:Show()
        button.ArtistText:Show()
    end

    local theme = ns.Themes.Current()
    button.TitleText:SetFont(theme.fontFace, theme.fontSizeBody, "")
    button.TitleText:SetTextColor(theme.textBody.r, theme.textBody.g, theme.textBody.b, theme.textBody.a)
    button.ArtistText:SetFont(theme.fontFace, theme.fontSizeSmall, "")
    button.ArtistText:SetTextColor(theme.textMuted.r, theme.textMuted.g, theme.textMuted.b, theme.textMuted.a)

    button.TitleText:SetText((data and data.title) or "")
    button.ArtistText:SetText(Player.QueueRowDetail(data))
    LayoutRowTexts(button, button.TitleText, button.ArtistText)
end

-- The right-hand text of an index row: an album's artist, otherwise the song
-- count when the library knows it.
local function IndexRowDetail(data)
    local P = ns.Link and ns.Link.Protocol
    local isAlbum = P ~= nil and data.kind == P.ROW_ALBUM
    if not isAlbum and (data.count or 0) > 0 then
        return FormatTrackCount(data.count)
    end
    if (isAlbum or (data.count or 0) == 0) and data.sub and data.sub ~= "" then
        return data.sub
    end
    return ""
end

local function HeaderText(kind)
    local P = ns.Link.Protocol
    if kind == P.ROW_RECENT then return ns.L.WOWIFY_PANE_PLAYLISTS_RECENT end
    if kind == P.ROW_ALBUM then return ns.L.WOWIFY_PANE_PLAYLISTS_ALBUMS end
    return ns.L.WOWIFY_PANE_PLAYLISTS_PLAYLISTS
end

-- Shows or hides the two font strings a renderer owns, if it has made them.
local function SetPairShown(first, second, shown)
    if first then first:SetShown(shown) end
    if second then second:SetShown(shown) end
end

-- One row of the Playlists tab. `data` is a display row from
-- ns.Panes.List.BuildLibraryRows, or (demo, no library) one of the fixture's
-- { name, trackCount } playlists. Row buttons are shared between row kinds and
-- between panes, so every bind shows the font strings it uses and hides the
-- other renderers' ones.
local function RenderPlaylistsRow(button, data, index, isFirstBind)
    if not data or not data.type then
        SetPairShown(button.TitleText, button.ArtistText, false)
        RenderPlaylistRow(button, data, index, true)
        return
    end
    if not button.NameText then
        RenderPlaylistRow(button, nil, index, true)
    end
    local theme = ns.Themes.Current()
    if data.type == "track" then
        if not button.TitleText then
            RenderQueueRow(button, nil, index, true)
        end
        SetPairShown(button.NameText, button.CountText, false)
        RenderQueueRow(button, data, index, true)
        return
    end
    SetPairShown(button.TitleText, button.ArtistText, false)
    SetPairShown(button.NameText, button.CountText, true)
    local name, detail, color
    local nameSize = theme.fontSizeBody
    if data.type == "index" then
        name, detail, color = data.name or "", IndexRowDetail(data), theme.textBody
    elseif data.type == "header" then
        -- A section heading: smaller and in the accent colour, so it reads as
        -- a divider between groups and not as one more playlist.
        name, detail, color, nameSize = HeaderText(data.kind), "", theme.textAccent, theme.fontSizeSmall
    elseif data.type == "loading" then
        name, detail, color = ns.L.WOWIFY_PANE_PLAYLISTS_LOADING, "", theme.textMuted
    else
        name, detail, color = ns.L.WOWIFY_PANE_PLAYLISTS_FAILED, "", theme.textMuted
    end
    button.NameText:SetFont(theme.fontFace, nameSize, "")
    button.NameText:SetTextColor(color.r, color.g, color.b, color.a)
    button.CountText:SetFont(theme.fontFace, theme.fontSizeSmall, "")
    button.CountText:SetTextColor(theme.textMuted.r, theme.textMuted.g, theme.textMuted.b, theme.textMuted.a)
    button.NameText:SetText(name)
    button.CountText:SetText(detail)
    LayoutRowTexts(button, button.NameText, button.CountText)
end

local function IsLibraryRowClickable(data)
    return data ~= nil and (data.type == "index" or data.type == "track")
end

-- Display rows for the current library view. The pane repaints on a new table,
-- so the same one is handed back until the view really changes.
local libraryCache = {}
local EMPTY_ROWS = {}

local function PlaylistsData()
    local state = ns.State.Get()
    local fixtureRunning = ns.Fixture and ns.Fixture.IsRunning() or false
    local kind = ns.Panes.List.PlaylistsPaneState(state, fixtureRunning)
    if kind == "noSource" then
        return EMPTY_ROWS
    end
    if kind == "demo" then
        return state.playlists
    end
    local view = ns.Link.Library.View(state)
    local c = libraryCache
    if c.rows == nil or c.mode ~= view.mode or c.source ~= view.rows
        or c.loading ~= view.loading or c.failed ~= view.failed or c.total ~= view.total then
        c.mode, c.source, c.loading, c.failed, c.total = view.mode, view.rows, view.loading, view.failed, view.total
        c.rows = ns.Panes.List.BuildLibraryRows(view, ns.Link.Protocol)
    end
    return c.rows
end

-- True while the library's list is open on screen.
local function PlaylistsDetailShown()
    local state = ns.State.Get()
    return (state.libraryRev or 0) > 0 and state.openList ~= nil
end

local function PlaylistsEmptyText()
    local state = ns.State.Get()
    local fixtureRunning = ns.Fixture and ns.Fixture.IsRunning() or false
    local kind = ns.Panes.List.PlaylistsPaneState(state, fixtureRunning)
    if kind == "noSource" then
        return ns.L.WOWIFY_PANE_PLAYLISTS_NO_SOURCE
    end
    if kind == "library" and state.openList ~= nil then
        return ns.L.WOWIFY_PANE_PLAYLISTS_LIST_EMPTY
    end
    return ns.L.WOWIFY_PANE_PLAYLISTS_EMPTY
end

local function OnPlaylistsRowClick(data)
    if not IsLibraryRowClickable(data) then
        return
    end
    if data.type == "index" then
        ns.Link.Library.Open(data.item)
    else
        local open = ns.State.Get().openList
        if open then
            ns.Link.Controls.PlayList(open.item, data.track)
        end
    end
end

-- The list's header strip: back button, the list's name, Play button.
local PLAYLISTS_HEADER_HEIGHT = 28
local PLAYLISTS_PLAY_WIDTH = 52
local PLAYLISTS_SCROLLBAR_GUTTER = 18 -- matches the list pane, so Play clears the scroll bar
local PLAYLISTS_HEADER_GAP = 6

local function BuildPlaylistsHeader(strip)
    strip.Back = ns.Widgets.CreateIconButton(strip, {
        icon = { glyph = "<" },
        onClick = function() ns.Link.Library.Back() end,
    })
    strip.Back:SetPoint("LEFT", strip, "LEFT", 0, 0)
    strip.Play = ns.Widgets.CreateIconButton(strip, {
        icon = { glyph = ns.L.WOWIFY_PANE_PLAYLISTS_PLAY },
        onClick = function()
            local open = ns.State.Get().openList
            if open then
                ns.Link.Controls.PlayList(open.item, nil)
            end
        end,
    })
    strip.Play:SetWidth(PLAYLISTS_PLAY_WIDTH)
    strip.Play:SetPoint("RIGHT", strip, "RIGHT", -PLAYLISTS_SCROLLBAR_GUTTER, 0)
    strip.Name = ns.Widgets.CreateLabel(strip, "body")
    strip.Name:SetPoint("LEFT", strip.Back, "RIGHT", PLAYLISTS_HEADER_GAP, 0)
    strip.Name:SetPoint("RIGHT", strip.Play, "LEFT", -PLAYLISTS_HEADER_GAP, 0)
    strip.Name:SetHeight(PLAYLISTS_HEADER_HEIGHT)
end

local function UpdatePlaylistsHeader(strip)
    local open = ns.State.Get().openList
    local name = open and open.name or ""
    if strip.shownName ~= name then
        strip.shownName = name
        strip.Name:SetText(name)
    end
end

-- Passes the last library row on screen to the library, which decides whether
-- another page is wanted.
local function OnPlaylistsLastVisible(index, data)
    if (ns.State.Get().libraryRev or 0) == 0 then
        return
    end
    ns.Link.Library.SetLastVisible(ns.Panes.List.LoadedRowsUpTo(data, index))
end

local function PlaylistsViewKey()
    local open = ns.State.Get().openList
    return open and open.item or "index"
end

-- A tab whose feature does not exist yet (Search, Zones -- both need a
-- companion feature that does not exist yet): one centred,
-- wrapped, explanatory label, built through ns.Widgets' own documented
-- constructors/setters (CreateLabel + the SetJustifyH/
-- SetWordWrap wrappers) -- never a blank pane, which would read as broken
-- rather than "not built yet."
local function BuildComingWithCompanionPane(emptyText)
    return function(parent)
        local pane = CreateFrame("Frame", nil, parent)
        local label = ns.Widgets.CreateLabel(pane, "muted")
        label:SetPoint("TOPLEFT", pane, "TOPLEFT", 0, 0)
        label:SetPoint("BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0)
        label:SetJustifyH("CENTER")
        label:SetWordWrap(true)
        label:SetText(emptyText)
        return pane
    end
end

-- ns.Tabs.Create's own spec shape: { id, label, build(parent) -> frame }.
-- `build` closures capture nothing from EnsureBuilt's own locals -- each
-- pane is fully self-contained, reading ns.State/ns.Themes fresh itself.
local function BuildTabSpecs()
    return {
        {
            id = "lyrics",
            label = ns.L.WOWIFY_TAB_LYRICS,
            build = function(parent)
                return ns.Panes.Lyrics.Create(parent)
            end,
        },
        {
            id = "playlists",
            label = ns.L.WOWIFY_TAB_PLAYLISTS,
            build = function(parent)
                return ns.Panes.List.Create(parent, {
                    getData = PlaylistsData,
                    renderRow = RenderPlaylistsRow,
                    onClick = OnPlaylistsRowClick,
                    isClickable = IsLibraryRowClickable,
                    getViewKey = PlaylistsViewKey,
                    onLastVisible = OnPlaylistsLastVisible,
                    getEmptyText = PlaylistsEmptyText,
                    emptyText = ns.L.WOWIFY_PANE_PLAYLISTS_EMPTY,
                    header = {
                        height = PLAYLISTS_HEADER_HEIGHT,
                        build = BuildPlaylistsHeader,
                        update = UpdatePlaylistsHeader,
                        isShown = PlaylistsDetailShown,
                    },
                })
            end,
        },
        {
            id = "search",
            label = ns.L.WOWIFY_TAB_SEARCH,
            build = BuildComingWithCompanionPane(ns.L.WOWIFY_PANE_SEARCH_EMPTY),
        },
        {
            id = "queue",
            label = ns.L.WOWIFY_TAB_QUEUE,
            build = function(parent)
                return ns.Panes.List.Create(parent, {
                    getData = function() return ns.State.Get().queue end,
                    renderRow = RenderQueueRow,
                    getEmptyText = function()
                        local fixtureRunning = ns.Fixture and ns.Fixture.IsRunning() or false
                        local kind = ns.Panes.List.QueuePaneState(ns.State.Get(), fixtureRunning)
                        return kind == "noSource" and ns.L.WOWIFY_PANE_QUEUE_NO_SOURCE or ns.L.WOWIFY_PANE_QUEUE_EMPTY
                    end,
                    emptyText = ns.L.WOWIFY_PANE_QUEUE_EMPTY,
                })
            end,
        },
        {
            id = "zones",
            label = ns.L.WOWIFY_TAB_ZONES,
            build = BuildComingWithCompanionPane(ns.L.WOWIFY_PANE_ZONES_EMPTY),
        },
    }
end

-- Builds every widget once, while `panel` is still hidden (see this file's
-- header comment for why). Idempotent: a second call is a no-op.
local function EnsureBuilt()
    if panel then
        return
    end

    EnsureProfile()

    -- No initial height: ApplyLayout (below) always runs before the panel is
    -- ever shown and sets both dimensions for real (the height is
    -- computed from actual content, not a fixed guess) -- an initial height
    -- here would just be a dead value overwritten a few lines down.
    panel = ns.Widgets.CreatePanel(UIParent, { width = STANDARD_WIDTH })
    panel:Hide() -- build every child while effectively invisible; see header comment.
    panel:SetMovable(true)
    panel:SetClampedToScreen(true)

    header = ns.Widgets.CreateHeader(panel, ns.L.WOWIFY_UI_NOW_PLAYING)
    -- The header drags the panel in the standard and expanded layouts; the
    -- compact bar drags via panel's own OnDragStop further down. Both have to
    -- persist the result, or the next RestorePosition -- scale change, login,
    -- resolution change -- silently throws the drag away.
    header.OnDragStopped = SavePosition

    art = ns.Widgets.CreateArtFrame(panel, STANDARD_ART_SIZE)

    titleLabel = ns.Widgets.CreateLabel(panel, "title")
    artistLabel = ns.Widgets.CreateLabel(panel, "body")
    albumLabel = ns.Widgets.CreateLabel(panel, "muted")

    bar = ns.Widgets.CreateStatusBar(panel, {
        height = STANDARD_BAR_HEIGHT,
        -- The bar follows the cursor while the mouse is down; the one seek
        -- command goes out on release.
        onSeek = function(ratio)
            seekDrag.Update(ratio)
            bar:SetProgress(ratio)
            local duration = ns.State.Get().duration
            if duration and duration > 0 then
                elapsedLabel:SetText(FormatTime(ratio * duration))
            end
        end,
        onSeekRelease = function()
            local ratio = seekDrag.Release()
            local state = ns.State.Get()
            local duration = state.duration
            if ratio and duration and duration > 0 and Player.ComputeControlState(state).seek.enabled then
                Control("Seek", ratio * duration)
            end
            RenderSnapshot(ns.State.Get()) -- snap back to the state if nothing changed it
        end,
    })
    elapsedLabel = ns.Widgets.CreateLabel(panel, "muted")
    totalLabel = ns.Widgets.CreateLabel(panel, "muted")
    -- elapsedLabel and totalLabel share one full-width
    -- anchor (see ApplyLayout) -- right-justify is what pins totalLabel's
    -- text to the row's right edge instead of a second, independently
    -- anchored point. Set once here (layout-invariant) rather than every
    -- ApplyLayout call.
    totalLabel:SetJustifyH("RIGHT")

    transportRow = CreateFrame("Frame", nil, panel) -- structural only, no visual content of its own.

    local disabledReason = ns.L.WOWIFY_UI_REASON_NOT_CONNECTED

    -- Letter glyphs ("<<", ">", "||", "S", "R", "L") read as
    -- unstyled placeholder text, not transport controls. No verified Forever
    -- atlas for play/pause/shuffle/repeat/prev/next was found (checked the
    -- Blizzard UI reference material;
    -- also tried a live GitHub code search across Gethe/wow-ui-source for
    -- "forwardarrow"/"backwardarrow"/"icon-shuffle"/"icon-repeat"/etc --
    -- none of those strings exist in that tree, and WoW's own UI simply has
    -- no shipped "media player" icon set) -- so these are this addon's
    -- own small TGA glyphs under
    -- addon/WoWify/media/ (play/pause/prev/next/shuffle/repeat/heart.tga),
    -- shipped the same way icon.tga already is: 32x32, 32-bit, uncompressed,
    -- solid WHITE shapes with an anti-aliased alpha mask so CreateIconButton's
    -- existing SetVertexColor tinting (buttonIcon/Dim/On) colours them
    -- exactly like a real atlas icon would be. Traced from the accepted
    -- design's own inline SVG paths -- shuffle/repeat are a deliberate
    -- simplification of the design's own multi-segment paths, not a
    -- literal trace.
    local ICON_PATH = "Interface\\AddOns\\WoWify\\media\\"

    prevButton = ns.Widgets.CreateIconButton(transportRow, {
        icon = { texture = ICON_PATH .. "prev" }, enabled = false, disabledReason = disabledReason,
        onClick = function() Control("Prev") end,
    })
    playButton = ns.Widgets.CreateIconButton(transportRow, {
        icon = { texture = ICON_PATH .. "play" }, enabled = false, disabledReason = disabledReason,
        onClick = function() Control("Play") end,
    })
    pauseButton = ns.Widgets.CreateIconButton(transportRow, {
        icon = { texture = ICON_PATH .. "pause" }, enabled = false, disabledReason = disabledReason,
        onClick = function() Control("Pause") end,
    })
    nextButton = ns.Widgets.CreateIconButton(transportRow, {
        icon = { texture = ICON_PATH .. "next" }, enabled = false, disabledReason = disabledReason,
        onClick = function() Control("Next") end,
    })

    shuffleButton = ns.Widgets.CreateIconButton(transportRow, {
        size = STANDARD_SIDE_BUTTON_SIZE, icon = { texture = ICON_PATH .. "shuffle" }, active = false,
        onClick = function() Control("SetShuffle", ns.State.Get().shuffle ~= true) end,
        enabled = false, disabledReason = disabledReason,
    })
    repeatButton = ns.Widgets.CreateIconButton(transportRow, {
        size = STANDARD_SIDE_BUTTON_SIZE, icon = { texture = ICON_PATH .. "repeat" }, active = false,
        onClick = function() Control("SetRepeat", Player.NextRepeatMode(ns.State.Get().repeatMode)) end,
        enabled = false, disabledReason = disabledReason,
    })
    likeButton = ns.Widgets.CreateIconButton(transportRow, {
        size = STANDARD_SIDE_BUTTON_SIZE, icon = { texture = ICON_PATH .. "heart" }, active = false,
        onClick = function() Control("SetLike", ns.State.Get().liked ~= true) end,
        enabled = false, disabledReason = disabledReason,
    })

    -- These three used to be parented to
    -- `panel` directly, unlike transportRow's own prev/play/pause/next/
    -- shuffle/repeat/like, which are all children of transportRow itself.
    -- ApplyLayout's compact branch hides volumeRow wholesale (see above);
    -- Hide() only cascades to ACTUAL children, so parenting these three to
    -- `volumeRow` (matching transportRow's own buttons being transportRow's
    -- children) is what makes volumeRow:Hide() actually take them off the
    -- compact bar, instead of leaving them anchored in open air ~13px below
    -- the compact panel's bottom edge with no hidden ancestor covering them.
    -- Anchoring (ApplyLayout, below) already targets volumeRow as the
    -- positioning reference either way -- only the real frame-tree parent
    -- (and therefore Show/Hide inheritance) was wrong.
    volumeRow = CreateFrame("Frame", nil, panel) -- structural only.
    volumeLabel = ns.Widgets.CreateLabel(volumeRow, "small")
    volumeLabel:SetText(ns.L.WOWIFY_UI_VOLUME_LABEL)
    volumeBar = ns.Widgets.CreateStatusBar(volumeRow, { height = VOLUME_BAR_HEIGHT, canSeek = false })
    volumePercentLabel = ns.Widgets.CreateLabel(volumeRow, "small")

    -- Defensive, runs every real build (in-game/simulator; the headless
    -- harness never calls EnsureBuilt -- see this file's own header
    -- comment): if a future edit ever reparents one of these back to
    -- `panel`, this throws immediately instead of silently reintroducing
    -- stray widgets outside the compact bar the next time someone switches
    -- to compact.
    assert(volumeLabel:GetParent() == volumeRow, "volumeLabel must be a child of volumeRow")
    assert(volumeBar:GetParent() == volumeRow, "volumeBar must be a child of volumeRow")
    assert(volumePercentLabel:GetParent() == volumeRow, "volumePercentLabel must be a child of volumeRow")

    -- The tab strip fills the whole reserved expanded region.
    -- Mounted once, here, like every other child in this function --
    -- ApplyLayout only ever shows/hides expandedRegion itself (see above),
    -- never rebuilds or repositions anything inside it, per "one frame
    -- tree, built once." Only the Lyrics pane (tabStrip's first/default
    -- tab) is built synchronously by this call; Playlists/Search/Queue/
    -- Zones build lazily the first time each is actually clicked (ns.Tabs'
    -- own design decision -- see UI/Tabs.lua's header comment).
    expandedRegion = CreateFrame("Frame", nil, panel)
    tabStrip = ns.Tabs.Create(expandedRegion, BuildTabSpecs())
    tabStrip:SetPoint("TOPLEFT", expandedRegion, "TOPLEFT", 0, 0)
    tabStrip:SetPoint("BOTTOMRIGHT", expandedRegion, "BOTTOMRIGHT", 0, 0)

    -- Compact-only drag: the header is hidden in compact (see ApplyLayout),
    -- so the whole bar itself becomes the drag handle, matching design
    -- 4.2 ("draggable... anywhere [when compact]... when unlocked"). The
    -- header's own drag (standard/expanded) is already wired by
    -- CreateHeader; this is deliberately the panel's OWN scripts, which
    -- CreatePanel never touches (only OnShow/OnHide, for its theme
    -- subscription), so plain SetScript here is safe.
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", function()
        if compactDragEnabled and currentLayout == "compact" then
            panel:StartMoving()
        end
    end)
    panel:SetScript("OnDragStop", function()
        panel:StopMovingOrSizing()
        SavePosition()
    end)

    -- The quick menu's own header comment says "UI/Player.lua calls
    -- ns.QuickMenu and ns.QuickMenu.Toggle(frame) from its right-click
    -- handler" -- this is that hook. Without it the quick menu (layout/theme/lock/hide/settings)
    -- was unreachable from the player itself, only from the minimap button.
    -- `panel` is a plain Frame, not a Button, so OnMouseUp fires on any
    -- mouse release while EnableMouse(true) (already set above) regardless
    -- of RegisterForClicks, which is Button-only. Guarded exactly like
    -- Minimap.lua's own right-click handling: ns.QuickMenu may not exist at
    -- all (a client where MenuUtil/Blizzard_Menu never loaded).
    --
    -- This also closes a compounding gap: in
    -- Parchment/Minimal (headerStyle == "none", header hidden entirely in
    -- compact too) there was no on-frame way to close the player at all,
    -- only /wowify and the minimap button. Decided NOT to add a separate
    -- close affordance for headerless themes: the quick menu's own "Hide"
    -- button (UI/QuickMenu.lua) is reachable by right-clicking the panel in
    -- EVERY layout/theme as of this fix, which is a real on-frame close path
    -- without adding a second visible control that would only exist for two
    -- of three themes.
    panel:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" and ns.QuickMenu then
            ns.QuickMenu.Toggle(panel)
        end
    end)

    -- Today only the initial build
    -- (RestorePosition above/below) and an explicit Settings-slider
    -- Player.SetScale call ever re-clamp the saved position -- a
    -- mid-session resolution change (alt-tabbing out and changing display
    -- settings, moving the window to a different monitor on an ultrawide/
    -- multi-monitor setup) left a panel that was fully on screen at the
    -- OLD resolution hanging off the edge at the new one until the next
    -- /reload. DISPLAY_SIZE_CHANGED and UI_SCALE_CHANGED (both verified
    -- real Forever events -- VideoDocumentation.lua /
    -- UIManagerDocumentation.lua) fire exactly when that can happen.
    -- pcall per CLAUDE.md's hard rule: RegisterEvent throws on an event a
    -- client doesn't know, and this file must not let a future flavor's
    -- trimmed event set take the rest of EnsureBuilt down with it.
    pcall(panel.RegisterEvent, panel, "DISPLAY_SIZE_CHANGED")
    pcall(panel.RegisterEvent, panel, "UI_SCALE_CHANGED")
    panel:SetScript("OnEvent", function(_, event)
        if event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
            RestorePosition()
            ns.Widgets.RefreshHairlines() -- a screen pixel is a different number of units now
        end
    end)

    ApplyLayout(EnsureProfile().layout)
    -- Scale MUST be applied before RestorePosition, not
    -- after -- RestorePosition clamps using panel:GetScale() read fresh
    -- (see its own comment), so if scale were still the default 1 here, a
    -- persisted non-1 scale would then be applied afterward with no
    -- re-clamp at all, potentially leaving the panel hanging off screen.
    panel:SetScale(Player.GetScale())
    ns.Widgets.RefreshHairlines() -- built at scale 1; the real scale is known only now
    RestorePosition()
    ApplyLock()

    -- CreatePanel already claims OnShow/OnHide for its own theme
    -- subscription (AttachThemeAutoRestyle) -- HookScript chains onto that
    -- instead of clobbering it. Subscriptions only run while the panel is
    -- actually shown, matching CLAUDE.md's performance rule (zero cost
    -- while hidden) and the same discipline every Widgets constructor
    -- already applies to itself.
    panel:HookScript("OnShow", function()
        -- This used to subscribe FullRefresh
        -- (ApplyLayout + RenderSnapshot) to EVERY state change, including
        -- the fixture's own once-a-second `position`/`positionAt` tick,
        -- which the layout depends on NOT AT ALL (ApplyLayout only ever
        -- reads currentLayout and theme.spacing/theme.panelInset) -- so every
        -- single tick re-ran ~40 ClearAllPoints/SetPoint/SetSize calls that
        -- could not possibly have changed, on top of the real work
        -- (RenderSnapshot). FullRefresh stays exactly what it was for an
        -- actual theme change (ns.Themes.Subscribe below, unchanged) --
        -- ApplyLayout DOES depend on theme.spacing/padding, so that one
        -- still needs the full pass.
        if not stateUnsubscribe then
            stateUnsubscribe = ns.State.Subscribe("*", function() RenderSnapshot(ns.State.Get()) end)
        end
        if not themeUnsubscribe then
            themeUnsubscribe = ns.Themes.Subscribe(function() FullRefresh() end)
        end
        if not progressTicker then
            progressTicker = C_Timer.NewTicker(PROGRESS_TICK_SECONDS, TickProgress)
        end
        FullRefresh()
    end)
    panel:HookScript("OnHide", function()
        if stateUnsubscribe then
            stateUnsubscribe()
            stateUnsubscribe = nil
        end
        if themeUnsubscribe then
            themeUnsubscribe()
            themeUnsubscribe = nil
        end
        if progressTicker then
            progressTicker:Cancel()
            progressTicker = nil
        end
        seekDrag.Cancel()
    end)
end

-- ============================================================================
-- Public API
-- ============================================================================

function Player.Show()
    EnsureBuilt()
    panel:Show()
end

function Player.Hide()
    if panel then
        panel:Hide()
    end
end

-- True while the panel is on screen. The link asks this to stay quiet while
-- the player is hidden (nothing is transferred for a hidden player).
function Player.IsShown()
    return panel ~= nil and panel:IsShown()
end

-- True while the Queue tab is on screen: the player shown, in the expanded
-- layout, with that tab selected. The link asks this on its own tick to decide
-- whether the queue is worth a slot; it reads three flags and builds nothing.
function Player.IsQueueTabVisible()
    return panel ~= nil and panel:IsShown() and currentLayout == "expanded"
        and tabStrip ~= nil and tabStrip:GetActiveTab() == "queue"
end

-- True while the Playlists tab is on screen (same rule as the Queue tab).
function Player.IsPlaylistsTabVisible()
    return panel ~= nil and panel:IsShown() and currentLayout == "expanded"
        and tabStrip ~= nil and tabStrip:GetActiveTab() == "playlists"
end

function Player.Toggle()
    if panel and panel:IsShown() then
        Player.Hide()
    else
        Player.Show()
    end
end

function Player.SetLayout(layoutName)
    if not LAYOUT_NAMES[layoutName] then
        return false
    end

    EnsureProfile().layout = layoutName
    currentLayout = layoutName

    if panel then
        ApplyLayout(layoutName)
        RenderSnapshot(ns.State.Get())
    end

    return true
end

-- Redraws the player from the current state, for a setting that changes how
-- the same state is shown.
function Player.Refresh()
    if panel then
        RenderSnapshot(ns.State.Get())
    end
end

function Player.GetLayout()
    return EnsureProfile().layout
end

function Player.Lock(locked)
    EnsureProfile().locked = locked and true or false
    if panel then
        ApplyLock()
    end
end

function Player.IsLocked()
    return EnsureProfile().locked == true
end

-- Player.SetScale(value) / Player.GetScale() -- the Scale slider
-- (Settings.lua's General section) persists to
-- ns.db.scale; this is its consumer.
-- Same "persist unconditionally, apply live only if the frame tree
-- already exists" shape as Lock/ApplyLock above.
--
-- Scaling the panel is NOT a pure resize
-- in place -- it DOES need to touch position/clamping every time it
-- changes. Frame:SetScale changes the panel's actual on-screen footprint
-- (frameW/frameH * scale) while GetWidth()/GetHeight() keep reporting the
-- unscaled size, and -- per Blizzard's own documented SetPoint behaviour
-- -- also scales the panel's existing anchor offset, since that offset is
-- interpreted in the panel's OWN scaled coordinate space (see
-- ClampToScreenAtScale's own comment for the exact mechanism and the
-- wiki citation). A panel positioned near a screen edge at scale 1 can
-- end up partly off-screen purely from raising the Scale slider, with no
-- drag involved at all. RestorePosition() -- which already reads
-- panel:GetScale() fresh and re-clamps via ClampToScreenAtScale -- is
-- therefore called again here, every time the scale actually changes
-- live, not just once at build time.
--
-- Guarded against a missing ns.db exactly like Settings.lua's original
-- placeholder getScale/setScale did, so a call before Core.lua's
-- ADDON_LOADED sets ns.db is a harmless no-op/default rather than an
-- error -- defensive symmetry only; in practice Settings.lua never
-- reaches either function before ns.db exists.
function Player.SetScale(value)
    value = tonumber(value) or DEFAULT_SCALE
    if ns.db then
        ns.db.scale = value
    end
    if panel then
        panel:SetScale(value)
        ns.Widgets.RefreshHairlines()
        RestorePosition()
    end
end

-- Diagnostic for "the player vanished": prints everything that could put a
-- frame out of sight, so a report comes back as numbers rather than a
-- description. The clamp maths is pure and separately proven correct across
-- scales by tests/player_spec.lua, so when the frame disappears the cause is
-- in the live state this dumps, not in the arithmetic.
-- Raises the player above Blizzard's options window while that window is
-- open, and puts it back afterwards.
--
-- Without this the player is simply invisible for the entire time its own
-- settings are on screen: both frames sit on MEDIUM and the options window
-- opens later, so it draws on top. Measured in the live client
-- (user, 2026-11-23): player 832-1088 x 608-786, options window
-- 601-1521 x 244-968 -- the player entirely inside it. That reads as "the
-- scale slider makes the player disappear", because dragging that slider is
-- exactly when you go looking for it.
--
-- Tuning a scale or a theme against something you cannot see is not a
-- workable settings panel, so the player floats above the options window
-- rather than merely being moved out from under it. The original strata is
-- captured rather than assumed, so this restores whatever the frame actually
-- had instead of hardcoding MEDIUM back onto it.
local elevatedFromStrata

function Player.SetElevated(elevated)
    if not panel then
        return
    end
    if elevated then
        if not elevatedFromStrata then
            elevatedFromStrata = panel:GetFrameStrata()
            panel:SetFrameStrata("DIALOG")
        end
    elseif elevatedFromStrata then
        panel:SetFrameStrata(elevatedFromStrata)
        elevatedFromStrata = nil
    end
end

function Player.DebugState()
    if not panel then
        return nil
    end
    local point, _, relPoint, x, y = panel:GetPoint(1)
    local saved = EnsureProfile().position
    return {
        shown = panel:IsShown(), visible = panel:IsVisible(),
        alpha = panel:GetAlpha(), strata = panel:GetFrameStrata(),
        scale = panel:GetScale(), effScale = panel:GetEffectiveScale(),
        point = point, relPoint = relPoint, x = x, y = y,
        w = panel:GetWidth(), h = panel:GetHeight(),
        left = panel:GetLeft(), bottom = panel:GetBottom(),
        right = panel:GetRight(), top = panel:GetTop(),
        uiW = UIParent:GetWidth(), uiH = UIParent:GetHeight(),
        uiEffScale = UIParent:GetEffectiveScale(),
        savedX = saved and saved.x, savedY = saved and saved.y,
        dbScale = ns.db and ns.db.scale,
        layout = currentLayout,
        -- A frame reported as shown, visible and on screen that the user
        -- cannot see is a frame with something in front of it. The player
        -- sits centred on MEDIUM; Blizzard's settings window is centred,
        -- larger, and on a higher strata, so it covers the player whenever
        -- it is open -- which is exactly when the scale slider is used.
        settingsShown = SettingsPanel and SettingsPanel:IsShown() or false,
        settingsStrata = SettingsPanel and SettingsPanel:GetFrameStrata() or nil,
        -- Normalised into UIParent units. GetLeft() and friends report in
        -- each frame's OWN scaled space, so comparing two frames' raw rects
        -- compares different coordinate systems and can agree by luck.
        settingsScale = SettingsPanel and SettingsPanel:GetScale() or 1,
        settingsL = SettingsPanel and SettingsPanel:GetLeft() or nil,
        settingsB = SettingsPanel and SettingsPanel:GetBottom() or nil,
        settingsR = SettingsPanel and SettingsPanel:GetRight() or nil,
        settingsT = SettingsPanel and SettingsPanel:GetTop() or nil,
    }
end

function Player.GetScale()
    return (ns.db and ns.db.scale) or DEFAULT_SCALE
end

-- Persists whatever is currently known (position, if the frame was ever
-- built this session; layout/lock are already written immediately on
-- every SetLayout/Lock call) -- called from Core.lua on PLAYER_LOGOUT as a
-- safety net alongside drag-stop's own immediate save, so
-- a crash loses at most the current drag. A no-op if the player was never
-- shown this session (nothing new to capture).
function Player.Flush()
    if panel then
        SavePosition()
    end
end

-- Not part of the documented ns.Player interface -- exposed solely so
-- UI/PanesHarness.lua's simulator check can select an expanded-
-- layout tab without a mouse click on the game canvas, which UIForever
-- cannot target by coordinate
-- (the canvas is WebGL and unreadable). Mirrors UI/Themes.lua's own
-- Themes._internal precedent for exactly this "test-only, not a public
-- API" exposure. A no-op (returns false) before the player has ever been
-- built or outside the expanded layout, same as ns.Tabs' own SelectTab.
Player._debug = {
    SelectExpandedTab = function(id)
        if not tabStrip then
            return false
        end
        return tabStrip:SelectTab(id)
    end,
}
