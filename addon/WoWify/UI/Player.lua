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
-- applies the optimistic State change. Like dispatches the same way. A seek is
-- one command per drag, sent on release (see Player.NewSeekDrag); the volume bar
-- works the same way (a second NewSeekDrag), and the wheel over the player, the
-- two key bindings and the label's mute step it too, through Controls.SetVolume.
-- The Queue tab's right-click menu edits the upcoming songs (Controls.QueueEdit);
-- it is mouse only for now, with no gamepad path (a recorded limit).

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
-- that have no such flag (play) pass `true`, so those are enabled whenever
-- merely connected, never individually gated beyond that.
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

-- ns.Player.ArtFilePath(slot) -> string | nil
--
-- Pure: the texture path (no file extension) of art pool file `slot`, a whole
-- number from 1 to 255, else nil. The playing cover and the Playlists window's
-- row covers both name their file through this.
function Player.ArtFilePath(slot)
    if type(slot) ~= "number" or slot < 1 or slot > 255 or slot % 1 ~= 0 then
        return nil
    end
    return "Interface\\AddOns\\WoWify\\art\\a" .. string.format("%03d", slot)
end

-- ns.Player.ArtTexture(snapshot) -> string | nil
--
-- Pure: the cover texture path (no file extension) for a connected snapshot
-- whose artSlot is a number from 1 to 255, else nil.
function Player.ArtTexture(snapshot)
    if type(snapshot) ~= "table" or snapshot.connected ~= true or snapshot.syncing == true then
        return nil
    end
    return Player.ArtFilePath(snapshot.artSlot)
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

-- The text of the artist row. The other artists have a row of their own, so
-- they are added here only when `withOthers` says that row is not there
-- (the compact layout). Pure.
function Player.ArtistLine(artist, coArtists, withOthers)
    artist = type(artist) == "string" and artist or ""
    if not withOthers or type(coArtists) ~= "string" or coArtists == "" then
        return artist
    end
    if artist == "" then
        return coArtists
    end
    return artist .. ", " .. coArtists
end

-- Whether the title scrolls instead of being cut: in every layout, and only
-- when the user turned it on. The saved key keeps the name it had when only
-- the compact layout scrolled.
function Player.ShouldScrollTitle(layoutName, db)
    local known = layoutName == "compact" or layoutName == "standard" or layoutName == "expanded"
    return known and db ~= nil and db.compactScrollTitle == true
end

-- Listen Along. `together` is nil or { listening, locked, canControl, host } (what
-- TogetherWire.PlayerState() reports). While listening, shuffle and repeat are
-- off (they would change only this player, which follows the host); play, skip
-- and seek are off too while `locked`, and like and volume never are. A listener
-- the host let in (`canControl`) keeps play, skip and seek: Player.TogetherRoute
-- sends those to the session.
local function ApplyTogether(controls, together)
    if type(together) ~= "table" or together.listening ~= true then return end
    local reason = ns.L.WOWIFY_UI_REASON_TOGETHER_LOCKED:format(tostring(together.host or ""))
    local names = { "shuffle", "repeatMode" }
    if together.locked == true then
        for _, name in ipairs({ "play", "next", "prev", "seek" }) do names[#names + 1] = name end
    end
    for _, name in ipairs(names) do
        controls[name].enabled = false
        controls[name].disabledReason = reason
    end
end

-- Where a control goes while listening: "local" (act as always), "session"
-- (ask the host: returns the session's action name) or "blocked". Pure.
local TOGETHER_ACTION = { Play = "resume", Pause = "pause", Next = "next", Prev = "previous", Seek = "seek" }

function Player.TogetherRoute(together, name)
    if type(together) ~= "table" or together.listening ~= true or name == "SetLike" then return "local" end
    if together.canControl == true and TOGETHER_ACTION[name] then return "session", TOGETHER_ACTION[name] end
    return "blocked"
end

-- Whether the player was just opened and has not heard from the companion
-- since: what the snapshot holds may be old, so none of it is shown. Pure.
function Player.IsLoading(snapshot)
    return type(snapshot) == "table" and snapshot.syncing == true
end

function Player.ComputeControlState(snapshot, together)
    snapshot = snapshot or {}
    local connected = snapshot.connected == true
    local repeatMode = snapshot.repeatMode or "off"

    local repeatEntry = ControlEntry(connected, snapshot.canRepeat == true, repeatMode ~= "off",
        "WOWIFY_UI_REASON_NO_REPEAT")
    repeatEntry.mode = repeatMode
    -- "all" and "one" both light the button; the badge tells them apart.
    repeatEntry.badge = repeatMode == "one" and REPEAT_ONE_BADGE or nil

    -- Volume is the listener's own loudness: Listen Along never locks it.
    local volumeEntry = ControlEntry(connected, snapshot.canVolume == true, nil, "WOWIFY_UI_REASON_NO_VOLUME")
    volumeEntry.value = snapshot.volume or 0

    -- Editing the upcoming songs: a listener in a session cannot (the host's
    -- queue is the session's), and the source must be able to.
    local queueEdit
    if connected and type(together) == "table" and together.listening == true then
        queueEdit = { enabled = false, disabledReason = ns.L.WOWIFY_UI_REASON_TOGETHER_LOCKED:format(
            tostring(together.host or "")) }
    else
        queueEdit = ControlEntry(connected, snapshot.canQueueEdit == true, nil, "WOWIFY_UI_REASON_NO_QUEUE_EDIT")
    end

    local controls = {
        play = ControlEntry(connected, true, snapshot.playing == true, nil),
        next = ControlEntry(connected, snapshot.canNext == true, nil, "WOWIFY_UI_REASON_NO_NEXT"),
        prev = ControlEntry(connected, snapshot.canPrev == true, nil, "WOWIFY_UI_REASON_NO_PREV"),
        seek = ControlEntry(connected, snapshot.canSeek == true, nil, "WOWIFY_UI_REASON_NO_SEEK"),
        like = ControlEntry(connected, snapshot.canLike == true, snapshot.liked == true, "WOWIFY_UI_REASON_NO_LIKE"),
        shuffle = ControlEntry(connected, snapshot.canShuffle == true, snapshot.shuffle == true,
            "WOWIFY_UI_REASON_NO_SHUFFLE"),
        repeatMode = repeatEntry,
        volume = volumeEntry,
        queueEdit = queueEdit,
    }
    -- A disconnected player keeps its own reason: the connection comes first.
    if connected then ApplyTogether(controls, together) end
    -- Loading comes before everything: nothing is usable, or lit, from what the
    -- player knew before it was closed.
    if Player.IsLoading(snapshot) then
        for _, entry in pairs(controls) do
            entry.enabled, entry.disabledReason = false, ns.L.WOWIFY_UI_LOADING
            if entry.active ~= nil then entry.active = false end
        end
    end
    return controls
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

local VOLUME_STEP = 5 -- percent per wheel notch or key press

-- The level (percent, 0..100) one step up (delta > 0) or down from `volume`, the
-- state's 0..1 fraction (nil counts as 0). Pure.
function Player.StepVolume(volume, delta)
    local percent = math.floor((type(volume) == "number" and volume or 0) * 100 + 0.5)
    percent = percent + (delta > 0 and VOLUME_STEP or -VOLUME_STEP)
    return math.max(0, math.min(percent, 100))
end

-- The label's click. `percent` is the level now (0..100), `remembered` the level
-- kept by an earlier mute (nil when none). Returns the level to set and the
-- level to remember: sound on mutes and keeps its level; silence restores the
-- kept level, or 50 when none was kept (or it was 0). Pure.
function Player.NextMute(percent, remembered)
    if percent > 0 then return 0, percent end
    if remembered and remembered > 0 then return remembered, nil end
    return 50, nil
end

-- What the Queue tab's row menu offers for the row at `index` (1-based) of `count` shown rows, given the "queueEdit"
-- entry of ComputeControlState. Pure: a list of { id, label } in menu order
-- (id "divider" is a separator); a disabled menu is one { id = "note", label =
-- reason }. Ids: jump, next, up, down, remove, clear.
function Player.QueueMenuModel(index, count, queueEdit)
    if type(queueEdit) ~= "table" or queueEdit.enabled ~= true then
        return { { id = "note", label = type(queueEdit) == "table" and queueEdit.disabledReason
            or ns.L.WOWIFY_UI_REASON_NO_QUEUE_EDIT } }
    end
    local model = { { id = "jump", label = ns.L.WOWIFY_QUEUE_PLAY_NOW } }
    if index > 1 then
        model[#model + 1] = { id = "next", label = ns.L.WOWIFY_QUEUE_PLAY_NEXT }
        model[#model + 1] = { id = "up", label = ns.L.WOWIFY_QUEUE_MOVE_UP }
    end
    if index < count then
        model[#model + 1] = { id = "down", label = ns.L.WOWIFY_QUEUE_MOVE_DOWN }
    end
    model[#model + 1] = { id = "remove", label = ns.L.WOWIFY_QUEUE_REMOVE }
    model[#model + 1] = { id = "divider" }
    model[#model + 1] = { id = "clear", label = ns.L.WOWIFY_QUEUE_CLEAR }
    return model
end

-- What the queue menu remembers of the row it opened on: the revision of the
-- rows held and the song's title and artist. Pure.
function Player.QueueMenuHold(state, index)
    local row = type(state.queue) == "table" and state.queue[index] or nil
    return { rev = state.queueHeldRev, title = row and row.title, artist = row and row.artist }
end

-- True when the rows held no longer are the ones the menu opened on, so a
-- row number would hit another song. A hold without a title (the clear entry,
-- which names no row) only needs the revision. Pure.
function Player.QueueMenuStale(state, index, held)
    if state.queueHeldRev ~= held.rev then return true end
    if held.title == nil then return false end
    local row = type(state.queue) == "table" and state.queue[index] or nil
    return row == nil or row.title ~= held.title or row.artist ~= held.artist
end

-- True when a queue revision newer than `sentRev` has arrived: Spotify acted on
-- an edit made against that revision. Pure.
function Player.QueueEditAnswered(sentRev, state)
    return state.queueRev ~= sentRev or state.queueHeldRev ~= sentRev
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

-- Exposed for UI/Browser.lua, which shows track lengths in the same format.
Player.FormatTime = FormatTime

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
-- The window's scale: what "Defaults" restores, and the range the Settings
-- slider and the slash command keep to.
Player.DEFAULT_SCALE = DEFAULT_SCALE
Player.MIN_SCALE = 0.5
Player.MAX_SCALE = 1.5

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
local CO_ARTIST_LABEL_HEIGHT = 12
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
local titleLabel, artistLabel, coArtistLabel, albumLabel
local bar, elapsedLabel, totalLabel
local transportRow, prevButton, playButton, pauseButton, nextButton
local shuffleButton, repeatButton, likeButton
local volumeRow, volumeLabel, volumeBar, volumePercentLabel, muteButton
local expandedRegion, tabStrip

local currentLayout = DEFAULT_LAYOUT
local compactDragEnabled = true

local profile
local stateUnsubscribe, themeUnsubscribe
local progressTicker
local companionButton -- "Get the companion", shown while the companion program is absent
local companionTicker -- re-checks the button while it is on screen
local seekDrag = Player.NewSeekDrag()
local volumeDrag = Player.NewSeekDrag() -- the volume bar's drag: the same machinery as the seek bar's
local muteMemory -- the level a mute kept, for this UI session only
local wheelOn = false -- whether the panel currently takes the mouse wheel

-- Calls ns.Link.Controls[name](...) when the link layer is loaded; a refusal is
-- already visible as a disabled button, so the result is dropped.
-- The Listen Along lock and routing, when that module is loaded: see
-- Link/TogetherWire.lua. nil when there is no session to listen to.
local function TogetherState()
    local wire = ns.Link and ns.Link.TogetherWire
    return wire and wire.PlayerState and wire.PlayerState() or nil
end

-- Listening: a transport control is either blocked, or (a listener the host let
-- in) asked of the host instead of done here. See Player.TogetherRoute.
local function Control(name, ...)
    local mode, action = Player.TogetherRoute(TogetherState(), name)
    if mode == "blocked" then return end
    if mode == "session" then
        local session = ns.Link.TogetherWire.Session()
        session:Control(action, ...)
        return
    end
    local controls = ns.Link and ns.Link.Controls
    if controls then controls[name](...) end
end

-- The same dispatcher for the Full Player's buttons: same Listen Along routing, same refusals.
Player.Control = Control

-- Sets the volume (percent). Any way in but the mute click drops what a mute
-- kept: the level was changed by other means.
local function SetVolumePercent(percent, keepMute)
    if not keepMute then muteMemory = nil end
    local controls = ns.Link and ns.Link.Controls
    if controls then controls.SetVolume(percent) end
end

local function CurrentVolumePercent()
    return math.floor((ns.State.Get().volume or 0) * 100 + 0.5)
end

local function VolumeAvailable()
    return Player.ComputeControlState(ns.State.Get(), TogetherState()).volume.enabled
end

-- One step up (delta > 0) or down: the wheel over the player and the two key
-- bindings. Returns whether it did anything.
function Player.NudgeVolume(delta)
    if not VolumeAvailable() then return false end
    local controls = ns.Link and ns.Link.Controls
    local held = controls and controls.HeldVolume and controls.HeldVolume() or nil
    SetVolumePercent(Player.StepVolume(held or ns.State.Get().volume, delta))
    return true
end

-- The level a mute kept, shared with any other view that has a mute button, so a
-- mute made in one is undone to the same level in the other.
function Player.GetMuteMemory()
    return muteMemory
end

function Player.SetMuteMemory(percent)
    muteMemory = percent
end

-- The volume label's click: mute, or bring the kept level back.
local function ToggleMute()
    if not VolumeAvailable() then return end
    local target, keep = Player.NextMute(CurrentVolumePercent(), muteMemory)
    muteMemory = keep
    SetVolumePercent(target, true)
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

    -- Key Bindings window text: the one place besides the SavedVariables where
    -- this addon writes globals (BINDING_* is how the client reads them).
    BINDING_HEADER_WOWIFY = ns.L.WOWIFY_BINDING_HEADER
    BINDING_NAME_WOWIFY_VOLUME_UP = ns.L.WOWIFY_BINDING_VOLUME_UP
    BINDING_NAME_WOWIFY_VOLUME_DOWN = ns.L.WOWIFY_BINDING_VOLUME_DOWN
    -- The binding itself lives in the Full Player addon's own Bindings.xml.
    BINDING_NAME_WOWIFY_FULLPLAYER_TOGGLE = ns.L.WOWIFY_BINDING_FULLPLAYER_TOGGLE

    -- Bindings.xml cannot reach `ns` (its scripts run in the global environment),
    -- so each binding triggers a named callback on the game's EventRegistry and
    -- this registers for it: no global of ours is needed. The binding has no key
    -- by default, and no PAD key is ever touched.
    -- UNVERIFIED: EventRegistry accepting an addon-made event name (documented in
    -- the plugin's FrameXML notes with "MyAddon.PreferenceChanged"; not run in game).
    if EventRegistry and EventRegistry.RegisterCallback then
        pcall(EventRegistry.RegisterCallback, EventRegistry, "WoWify.VolumeUp",
            function() Player.NudgeVolume(1) end, Player)
        pcall(EventRegistry.RegisterCallback, EventRegistry, "WoWify.VolumeDown",
            function() Player.NudgeVolume(-1) end, Player)
        pcall(EventRegistry.RegisterCallback, EventRegistry, "WoWify.FullPlayerToggle",
            function() if ns.FullPlayer then ns.FullPlayer.Toggle() end end, Player)
    end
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
-- The Playlists window sits on whichever side of the player has room; ask it
-- to choose again after the player moved.
local function RepositionBrowser()
    if ns.Browser then
        ns.Browser.Reposition()
    end
    if ns.Together then
        ns.Together.Reposition()
    end
    if ns.Search then
        ns.Search.Reposition()
    end
end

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
    RepositionBrowser()
end

local function ApplyLock()
    local locked = EnsureProfile().locked == true
    if header then
        header:SetDragEnabled(not locked)
    end
    compactDragEnabled = not locked
    if ns.Browser and ns.Browser.SetLocked then
        ns.Browser.SetLocked(locked)
    end
    if ns.Together and ns.Together.SetLocked then
        ns.Together.SetLocked(locked)
    end
    if ns.Search and ns.Search.SetLocked then
        ns.Search.SetLocked(locked)
    end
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

        local contentWidth = COMPACT_WIDTH - 2 * ns.Widgets.PanelInset(theme, true)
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
        coArtistLabel:Hide()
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

        -- The other artists' own row, shown only for a track that has any
        -- (Refresh); the album sits under it then, else under the artist.
        coArtistLabel:ClearAllPoints()
        coArtistLabel:SetPoint("TOPLEFT", artistLabel, "BOTTOMLEFT", 0, -TEXT_LINE_GAP)
        coArtistLabel:SetWidth(metaWidth)
        coArtistLabel:SetHeight(CO_ARTIST_LABEL_HEIGHT)

        albumLabel:ClearAllPoints()
        albumLabel:SetPoint("TOPLEFT", coArtistLabel:IsShown() and coArtistLabel or artistLabel, "BOTTOMLEFT",
            0, -TEXT_LINE_GAP)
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
            + TEXT_LINE_GAP + CO_ARTIST_LABEL_HEIGHT + TEXT_LINE_GAP + ALBUM_LABEL_HEIGHT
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
        -- With the panes collapsed only the tab row is left below the volume row.
        local extraHeight = 0
        if isExpanded then
            extraHeight = tabStrip:IsCollapsed() and (theme.spacing + ns.Tabs.ROW_HEIGHT) or EXPANDED_EXTRA_HEIGHT
        end
        local panelHeight = theme.panelInset + headerHeight + theme.spacing + contentHeight + theme.panelInset
            + extraHeight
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

local COMPANION_BUTTON_HEIGHT = 18
local COMPANION_BUTTON_PADDING = 16 -- room around the label inside the button
local COMPANION_CHECK_SECONDS = 2 -- how often a shown button looks again at the link

local RenderSnapshot

-- Whether the link is worth asking about at all: not while a music source is
-- connected (so the companion is there), the demo runs or the player is
-- loading. Asking builds the session's stats, which a render should not do
-- on every state change of a working link. Pure.
function Player.WantsCompanionCheck(snapshot, demoRunning)
    if demoRunning then return false end
    if type(snapshot) == "table" and (snapshot.connected == true or Player.IsLoading(snapshot)) then
        return false
    end
    return true
end

-- The re-check ticker runs only for a visible button on a shown player. Pure.
function Player.ShouldRunCompanionTicker(offered, playerShown)
    return offered == true and playerShown == true
end

-- Whether the "Get the companion" button belongs on the player now.
local function CompanionOffered(snapshot)
    local presence = ns.Link and ns.Link.Presence
    local demo = ns.Fixture and ns.Fixture.IsRunning() or false
    if not presence or not Player.WantsCompanionCheck(snapshot, demo) then
        return false
    end
    return presence.ShouldOfferDownload(presence.CurrentStatus(), presence.SecondsSinceLoad(), demo)
end

-- Shows or hides the button, placed where the not-connected text is: under the
-- artist line, or, in the compact bar that has no room there, over the whole
-- title and artist line (its tooltip then carries the hint that line held).
local function UpdateCompanionButton(offered)
    if not companionButton then
        return
    end
    if not offered then
        companionButton:Hide()
        if companionTicker then
            companionTicker:Cancel()
            companionTicker = nil
        end
        return
    end

    local compact = currentLayout == "compact"
    companionButton:ClearAllPoints()
    local available
    if compact then
        companionButton:SetPoint("TOPLEFT", titleLabel, "TOPLEFT", 0, 0)
        companionButton:SetHeight(TITLE_LABEL_HEIGHT)
        available = COMPACT_TITLE_WIDTH + TITLE_ARTIST_GAP + artistLabel:GetWidth()
        companionButton:SetTooltip(ns.L.WOWIFY_COMPANION_BUTTON_TIP .. "\n" .. ns.L.WOWIFY_UI_NOT_CONNECTED_HINT)
    else
        companionButton:SetPoint("TOPLEFT", artistLabel, "BOTTOMLEFT", 0, -TEXT_LINE_GAP)
        companionButton:SetHeight(COMPANION_BUTTON_HEIGHT)
        available = artistLabel:GetWidth()
        companionButton:SetTooltip(ns.L.WOWIFY_COMPANION_BUTTON_TIP)
    end
    companionButton:Show() -- the label's font is set when it is first shown, so measure after
    local natural = ns.Widgets.NaturalTextWidth(companionButton.Glyph) + COMPANION_BUTTON_PADDING
    -- Never wider than its label, so the rest of the compact bar still drags the player.
    if available > 0 then natural = math.min(natural, available) end
    companionButton:SetWidth(natural)

    -- The link can come up without the state changing; look again now and
    -- then, while the player is on screen.
    if not companionTicker and Player.ShouldRunCompanionTicker(true, panel:IsShown()) then
        companionTicker = C_Timer.NewTicker(COMPANION_CHECK_SECONDS, function()
            if panel:IsShown() then
                RenderSnapshot(ns.State.Get())
            elseif companionTicker then
                companionTicker:Cancel()
                companionTicker = nil
            end
        end)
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
function RenderSnapshot(snapshot)
    if not panel then
        return
    end
    snapshot = snapshot or ns.State.Get()

    local controlState = Player.ComputeControlState(snapshot, TogetherState())
    local loading = Player.IsLoading(snapshot)
    -- A loading player draws like a disconnected one, with its own words.
    local connected = snapshot.connected == true and not loading
    local offered = false -- the companion button; decided only while not connected

    if connected then
        if Player.ShouldScrollTitle(currentLayout, ns.db) then
            titleLabel:SetTextScrolling(snapshot.title or ns.L.WOWIFY_UI_UNKNOWN_TRACK)
        else
            titleLabel:SetTextTruncated(snapshot.title or ns.L.WOWIFY_UI_UNKNOWN_TRACK)
        end
        local stacked = currentLayout ~= "compact"
        local coArtists = snapshot.coArtists
        local hasCoArtists = type(coArtists) == "string" and coArtists ~= ""
        -- Compact has one line for the artists, so they share it there.
        artistLabel:SetTextTruncated(Player.ArtistLine(snapshot.artist, coArtists, not stacked))
        if stacked and hasCoArtists then
            coArtistLabel:SetTextTruncated(coArtists)
            coArtistLabel:Show()
        else
            coArtistLabel:Hide()
        end
        if stacked then
            albumLabel:ClearAllPoints()
            albumLabel:SetPoint("TOPLEFT", hasCoArtists and coArtistLabel or artistLabel, "BOTTOMLEFT",
                0, -TEXT_LINE_GAP)
        end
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
        -- The compact bar's button covers both lines, so they say nothing then.
        offered = CompanionOffered(snapshot)
        local covered = currentLayout == "compact" and offered
        titleLabel:SetTextTruncated((loading and ns.L.WOWIFY_UI_LOADING)
            or (covered and "") or ns.L.WOWIFY_UI_NOT_CONNECTED)
        artistLabel:SetTextTruncated((loading or covered) and "" or ns.L.WOWIFY_UI_NOT_CONNECTED_HINT)
        coArtistLabel:Hide()
        albumLabel:Hide()
    end
    UpdateCompanionButton(offered)

    -- The cover is a pre-existing file the companion rewrites; no texture
    -- path means the themed placeholder.
    local artTexture = Player.ArtTexture(snapshot)
    art:SetArt(artTexture and { texture = artTexture } or nil)
    if artTexture and ns.TimingOn then ns.Timing.NowTex() end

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
        -- Loading moves (something is being waited for); disconnected is parked.
        bar:SetIndeterminate(true, not loading)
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

    -- The volume bar is draggable while the source can set it; a drag in
    -- progress keeps the cursor's level, not the state's.
    local volume = controlState.volume
    volumeBar:SetCanSeek(volume.enabled, volume.disabledReason)
    muteButton.disabledReason = volume.disabledReason
    muteButton.isMuted = volume.enabled and volume.value <= 0
    if volume.enabled then
        if not volumeDrag.IsActive() then
            volumeBar:SetProgress(volume.value)
            volumePercentLabel:SetText(("%d%%"):format(math.floor(volume.value * 100 + 0.5)))
        end
    else
        volumeDrag.Cancel()
        volumeBar:SetProgress(0)
        volumePercentLabel:SetText(ns.L.WOWIFY_UI_VOLUME_PLACEHOLDER)
    end
    -- The volume row takes the wheel only while it can do something, so the
    -- camera zoom still works there when the volume is out of reach (the
    -- compact bar shows no volume row at all).
    local wantWheel = volume.enabled and currentLayout ~= "compact"
    if wantWheel ~= wheelOn then
        wheelOn = wantWheel
        volumeRow:EnableMouseWheel(wantWheel)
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
    if not (state.connected and state.playing) or state.syncing or not bar then return end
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
-- The expanded layout's tab strip (Lyrics, Playlists, Search, Queue,
-- Together). Queue uses ns.Panes.List.Create (Playlists, Search and Together
-- are windows of their own, UI/Browser.lua, UI/Search.lua and UI/Together.lua).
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
    ns.Themes.SetFont(fontString, theme, theme.fontSizeSmall, "")
end

-- A list row is a main text on the left and a detail on the right. Laid out
-- after both texts are set: the detail takes its own width, up to
-- LIST_ROW_DETAIL_SHARE of the row, and the main text gets the rest, so
-- neither can run into the other; whatever does not fit is cut with an
-- ellipsis by the client (a one-line font string with a fixed width).
local LIST_ROW_DETAIL_SHARE = 0.4
local LIST_ROW_TEXT_GAP = 10
local LIST_ROW_FALLBACK_WIDTH = 300 -- a row asked for its width before it has one

local function LayoutRowTexts(button, main, detail)
    local rowWidth = button:GetWidth()
    if type(rowWidth) ~= "number" or rowWidth <= 0 then
        rowWidth = LIST_ROW_FALLBACK_WIDTH
    end
    local inner = rowWidth - 2 * LIST_ROW_PADDING
    local detailWidth = math.min(ns.Widgets.NaturalTextWidth(detail), math.floor(inner * LIST_ROW_DETAIL_SHARE))
    detail:SetWordWrap(false)
    detail:SetJustifyH("RIGHT")
    detail:SetWidth(math.max(detailWidth, 1))
    main:SetWordWrap(false)
    main:SetJustifyH("LEFT")
    main:SetWidth(math.max(inner - detailWidth - (detailWidth > 0 and LIST_ROW_TEXT_GAP or 0), 1))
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
-- tracks carry more, and the link's decoded rows are exactly these three).
-- List.BindButtonToList hides every foreign region the moment this pane takes a
-- button over, so isFirstBind only has to re-show the two font strings.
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
    ns.Themes.SetFont(button.TitleText, theme, theme.fontSizeBody, "")
    button.TitleText:SetTextColor(theme.textBody.r, theme.textBody.g, theme.textBody.b, theme.textBody.a)
    ns.Themes.SetFont(button.ArtistText, theme, theme.fontSizeSmall, "")
    button.ArtistText:SetTextColor(theme.textMuted.r, theme.textMuted.g, theme.textMuted.b, theme.textMuted.a)

    button.TitleText:SetText((data and data.title) or "")
    button.ArtistText:SetText(Player.QueueRowDetail(data))
    LayoutRowTexts(button, button.TitleText, button.ArtistText)
end

-- The Queue tab's short notice: a line over the foot of the list, for a few
-- seconds, saying why an edit did nothing. Built with the tab's pane.
local QUEUE_NOTICE_HEIGHT = 24
local QUEUE_NOTICE_SECONDS = 4 -- how long the notice stays
local QUEUE_ANSWER_SECONDS = 3 -- how long Spotify has to change the queue after an edit
local queueNotice -- { layer, bg, text }
local queueNoticeSeq, queueWaitSeq = 0, 0

local function HideQueueNotice()
    queueNoticeSeq, queueWaitSeq = queueNoticeSeq + 1, queueWaitSeq + 1
    if queueNotice then queueNotice.layer:Hide() end
end

local function ShowQueueNotice(text)
    if not queueNotice then return end
    local theme = ns.Themes.Current()
    queueNotice.bg:SetColorTexture(theme.barBg.r, theme.barBg.g, theme.barBg.b, theme.barBg.a)
    queueNotice.text:SetText(text)
    queueNotice.layer:Show()
    queueNoticeSeq = queueNoticeSeq + 1
    local mine = queueNoticeSeq
    C_Timer.After(QUEUE_NOTICE_SECONDS, function()
        if queueNoticeSeq == mine then queueNotice.layer:Hide() end
    end)
end

-- After an edit was sent against queue revision `sentRev`: if no newer revision
-- has arrived when the wait is over, say so. A tab hidden or a newer edit
-- cancels the wait; an arriving revision makes it say nothing. `notify` says a
-- sentence (the Queue tab's own notice by default).
local function WatchQueueEdit(sentRev, notify)
    queueWaitSeq = queueWaitSeq + 1
    local mine = queueWaitSeq
    C_Timer.After(QUEUE_ANSWER_SECONDS, function()
        if queueWaitSeq == mine and not Player.QueueEditAnswered(sentRev, ns.State.Get()) then
            (notify or ShowQueueNotice)(ns.L.WOWIFY_QUEUE_UNCHANGED)
        end
    end)
end

-- Runs one entry of the queue row menu on the row at 1-based `index`. `held`
-- is what the menu saw when it opened (Player.QueueMenuHold). Positions on the
-- wire are 0-based among the rows held; if the rows moved since the menu
-- opened, nothing is sent. `notify` says a sentence (the Queue tab's own notice
-- by default).
local function RunQueueMenuAction(id, index, held, notify)
    local P, controls = ns.Link and ns.Link.Protocol, ns.Link and ns.Link.Controls
    if not (P and controls) then return end
    notify = notify or ShowQueueNotice
    local isClear = id == "clear"
    if Player.QueueMenuStale(ns.State.Get(), index, isClear and { rev = held.rev } or held) then
        notify(ns.L.WOWIFY_QUEUE_CHANGED)
        return
    end
    local at, rev, ok = index - 1, held.rev
    if id == "jump" then
        ok = controls.QueueEdit(P.QUEUE_OP_JUMP, at, nil, rev)
    elseif id == "next" then
        ok = controls.QueueEdit(P.QUEUE_OP_MOVE, at, 0, rev)
    elseif id == "up" then
        ok = controls.QueueEdit(P.QUEUE_OP_MOVE, at, at - 1, rev)
    elseif id == "down" then
        ok = controls.QueueEdit(P.QUEUE_OP_MOVE, at, at + 1, rev)
    elseif id == "remove" then
        ok = controls.QueueEdit(P.QUEUE_OP_REMOVE, at, nil, rev)
    elseif isClear then
        ok = controls.QueueEdit(P.QUEUE_OP_CLEAR, nil, nil, rev)
    else
        return
    end
    if ok then WatchQueueEdit(rev, notify) else notify(ns.L.WOWIFY_QUEUE_UNCHANGED) end
end

-- The Queue tab's right-click menu, in the game's context menu (the API
-- UI/QuickMenu.lua uses). Mouse only for now: a gamepad has no way to open it
-- (recorded limit). When editing is unavailable it is one greyed line saying why.
-- UNVERIFIED: MenuUtil.CreateTitle / CreateDivider inserted with rootDescription:Insert
-- (named on warcraft.wiki.gg's 11.0.0 API changes page; not read in source).
-- `notify` says the sentences the actions end in (the Queue tab's own notice by
-- default); the Listen Along window passes its own through Player.OpenQueueMenu.
local function OpenQueueMenu(index, row, notify)
    if not (MenuUtil and MenuUtil.CreateContextMenu and MenuUtil.CreateButton) then return end
    local state = ns.State.Get()
    local queueEdit = Player.ComputeControlState(state, TogetherState()).queueEdit
    local model = Player.QueueMenuModel(index, #(state.queue or {}), queueEdit)
    local held = Player.QueueMenuHold(state, index)
    MenuUtil.CreateContextMenu(row, function(_, root)
        for _, entry in ipairs(model) do
            if entry.id == "divider" then
                root:Insert(MenuUtil.CreateDivider())
            elseif entry.id == "note" then
                root:Insert(MenuUtil.CreateTitle(entry.label))
            else
                root:Insert(MenuUtil.CreateButton(entry.label, function()
                    RunQueueMenuAction(entry.id, index, held, notify)
                end))
            end
        end
    end)
end

-- Player.OpenQueueMenu(index, anchorRow, notify): the Queue tab's row menu for
-- the player's own queue row `index` (1-based), anchored on `anchorRow`, for
-- another window that lists the same rows. `notify(text)` receives the sentence
-- the Queue tab would show in its own notice. Mouse only, like the tab's.
Player.OpenQueueMenu = OpenQueueMenu

-- Player.CanEditQueue() -> whether the queue can be edited from here now: what
-- the Queue tab's menu checks before it offers its entries.
function Player.CanEditQueue()
    local queueEdit = Player.ComputeControlState(ns.State.Get(), TogetherState()).queueEdit
    return type(queueEdit) == "table" and queueEdit.enabled == true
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
            -- Not a pane: the tab opens and closes the Playlists window
            -- beside the player (UI/Browser.lua) and leaves the selected pane alone.
            id = "playlists",
            label = ns.L.WOWIFY_TAB_PLAYLISTS,
            onClick = function()
                if ns.Browser then
                    ns.Browser.Toggle()
                end
            end,
            isLit = function()
                return ns.Browser ~= nil and ns.Browser.IsShown()
            end,
        },
        {
            -- Not a pane either: opens and closes the Search window
            -- (UI/Search.lua), and is lit while it is open.
            id = "search",
            label = ns.L.WOWIFY_TAB_SEARCH,
            onClick = function()
                if ns.Search then
                    ns.Search.Toggle()
                end
            end,
            isLit = function()
                return ns.Search ~= nil and ns.Search.IsShown()
            end,
        },
        {
            id = "queue",
            label = ns.L.WOWIFY_TAB_QUEUE,
            build = function(parent)
                local pane = ns.Panes.List.Create(parent, {
                    getData = function() return ns.State.Get().queue end,
                    renderRow = RenderQueueRow,
                    onRightClick = function(_, index, row) OpenQueueMenu(index, row) end,
                    getEmptyText = function()
                        local fixtureRunning = ns.Fixture and ns.Fixture.IsRunning() or false
                        local kind = ns.Panes.List.QueuePaneState(ns.State.Get(), fixtureRunning)
                        if kind == "noSource" then return ns.L.WOWIFY_PANE_QUEUE_NO_SOURCE end
                        if kind == "loading" then return ns.L.WOWIFY_PANE_QUEUE_LOADING end
                        return ns.L.WOWIFY_PANE_QUEUE_EMPTY
                    end,
                    emptyText = ns.L.WOWIFY_PANE_QUEUE_EMPTY,
                })
                local layer = CreateFrame("Frame", nil, pane)
                layer:SetFrameLevel(pane:GetFrameLevel() + 20)
                layer:SetHeight(QUEUE_NOTICE_HEIGHT)
                layer:SetPoint("BOTTOMLEFT", pane, "BOTTOMLEFT", 0, 0)
                layer:SetPoint("BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0)
                local bg = layer:CreateTexture(nil, "BACKGROUND")
                bg:SetAllPoints(layer)
                local text = ns.Widgets.CreateLabel(layer, "body")
                text:SetPoint("TOPLEFT", layer, "TOPLEFT", 0, 0)
                text:SetPoint("BOTTOMRIGHT", layer, "BOTTOMRIGHT", 0, 0)
                text:SetJustifyH("CENTER")
                layer:Hide()
                queueNotice = { layer = layer, bg = bg, text = text }
                pane:HookScript("OnHide", HideQueueNotice)
                return pane
            end,
        },
        {
            -- Not a pane either: opens and closes the Listen Along window
            -- (UI/Together.lua), and is lit while a session is on.
            id = "together",
            label = ns.L.WOWIFY_TAB_TOGETHER,
            onClick = function()
                if ns.Together then
                    ns.Together.Toggle()
                end
            end,
            isLit = function()
                return ns.Together ~= nil and ns.Together.TabIsLit() == true
            end,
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
    -- Drawn only when the optional Full Player addon is installed and loadable.
    if ns.FullPlayer and ns.FullPlayer.IsAvailable() then
        header:SetRightButton(ns.Widgets.CreateIconButton(header, {
            size = 24,
            -- The texture file arrives with the Full Player's art; until then the
            -- button works and its tooltip names it.
            icon = { texture = "Interface\\AddOns\\WoWify\\media\\expand" },
            tooltip = ns.L.WOWIFY_FULLPLAYER_OPEN,
            tooltipAnchor = "ANCHOR_LEFT",
            onClick = function() ns.FullPlayer.Open() end,
        }))
    end
    -- The header drags the panel in the standard and expanded layouts; the
    -- compact bar drags via panel's own OnDragStop further down. Both have to
    -- persist the result, or the next RestorePosition -- scale change, login,
    -- resolution change -- silently throws the drag away.
    header.OnDragStopped = function()
        SavePosition()
        RepositionBrowser()
    end

    art = ns.Widgets.CreateArtFrame(panel, STANDARD_ART_SIZE)

    titleLabel = ns.Widgets.CreateLabel(panel, "title")
    artistLabel = ns.Widgets.CreateLabel(panel, "body")
    coArtistLabel = ns.Widgets.CreateLabel(panel, "small")
    coArtistLabel:Hide()
    albumLabel = ns.Widgets.CreateLabel(panel, "muted")

    companionButton = ns.Widgets.CreateIconButton(panel, {
        icon = { glyph = ns.L.WOWIFY_COMPANION_BUTTON },
        tooltip = ns.L.WOWIFY_COMPANION_BUTTON_TIP,
        tooltipAnchor = "ANCHOR_BOTTOM",
        flat = true,
        onClick = function()
            if ns.Companion then ns.Companion.Show() end
        end,
    })
    companionButton:SetHeight(COMPANION_BUTTON_HEIGHT)
    companionButton:Hide()
    -- A drag that starts on the button moves the compact bar like one that
    -- starts anywhere else on it (the panel's own handlers decide whether it may).
    companionButton:RegisterForDrag("LeftButton")
    companionButton:SetScript("OnDragStart", function()
        local onStart = panel:GetScript("OnDragStart")
        if onStart then onStart(panel) end
    end)
    companionButton:SetScript("OnDragStop", function()
        local onStop = panel:GetScript("OnDragStop")
        if onStop then onStop(panel) end
    end)

    bar = ns.Widgets.CreateStatusBar(panel, {
        height = STANDARD_BAR_HEIGHT,
        -- The time a click at the pointer would seek to.
        hoverText = function(ratio)
            local duration = ns.State.Get().duration
            if duration and duration > 0 then
                return FormatTime(ratio * duration)
            end
            return nil
        end,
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
            if ratio and duration and duration > 0
                and Player.ComputeControlState(state, TogetherState()).seek.enabled then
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
    volumePercentLabel = ns.Widgets.CreateLabel(volumeRow, "small")
    volumeBar = ns.Widgets.CreateStatusBar(volumeRow, {
        height = VOLUME_BAR_HEIGHT,
        canSeek = false,
        -- Like the seek bar: it follows the cursor while the mouse is down and
        -- one command goes out on release.
        onSeek = function(ratio)
            volumeDrag.Update(ratio)
            volumeBar:SetProgress(ratio)
            volumePercentLabel:SetText(("%d%%"):format(math.floor(ratio * 100 + 0.5)))
        end,
        onSeekRelease = function()
            local ratio = volumeDrag.Release()
            if ratio and VolumeAvailable() then SetVolumePercent(ratio * 100) end
            RenderSnapshot(ns.State.Get()) -- snap back to the state if nothing changed it
        end,
    })

    -- The "Vol" label is also the mute button: a transparent button over it, so
    -- the look is unchanged.
    muteButton = CreateFrame("Button", nil, volumeRow)
    muteButton:SetAllPoints(volumeLabel)
    muteButton:SetScript("OnClick", ToggleMute)
    muteButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(self.disabledReason or (self.isMuted and ns.L.WOWIFY_UI_UNMUTE or ns.L.WOWIFY_UI_MUTE),
            1, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    muteButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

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
    -- tab) is built synchronously by this call; Search and Queue
    -- build lazily the first time each is actually clicked (ns.Tabs'
    -- own design decision -- see UI/Tabs.lua's header comment).
    expandedRegion = CreateFrame("Frame", nil, panel)
    tabStrip = ns.Tabs.Create(expandedRegion, BuildTabSpecs())
    tabStrip:SetPoint("TOPLEFT", expandedRegion, "TOPLEFT", 0, 0)
    tabStrip:SetPoint("BOTTOMRIGHT", expandedRegion, "BOTTOMRIGHT", 0, 0)
    -- Collapsed until the user opens a pane; the choice is then remembered.
    tabStrip:SetCollapsed(EnsureProfile().tabsCollapsed ~= false, true)
    -- Collapsing or showing the panes resizes the window. Its top edge stays
    -- where it is, so the tab that was clicked does not move from under the
    -- pointer: the window is anchored by its centre, which moves by half of
    -- the change.
    tabStrip.OnCollapsedChanged = function(collapsed)
        EnsureProfile().tabsCollapsed = collapsed
        local before = panel:GetHeight()
        SavePosition()
        ApplyLayout(currentLayout)
        local position = EnsureProfile().position
        if position then
            position.y = position.y - (panel:GetHeight() - before) * (panel:GetScale() or 1) / 2
        end
        RestorePosition()
    end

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
        RepositionBrowser()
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
    -- The wheel over the volume row steps the volume; anywhere else on the
    -- window it is left to the game (camera zoom) or to a list's own
    -- scrolling. The row's children have no wheel handler, so the wheel over
    -- the label, the bar or the percentage reaches the row. Taken only while
    -- the volume can be set: see RenderSnapshot.
    volumeRow:SetScript("OnMouseWheel", function(_, delta)
        Player.NudgeVolume(delta)
    end)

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
        -- The link learns the player is open on its next pass; running that
        -- pass now puts the loading state up with the window, not half a
        -- second after what the player last knew.
        local session = ns.Link and ns.Link.Session
        -- Guarded: a fault in the pass must not leave the window undrawn.
        if session and session.Tick then pcall(session.Tick) end
        FullRefresh()
        -- Nothing fires when the login grace period ends: look once more then.
        local presence = ns.Link and ns.Link.Presence
        local wait = presence and presence.GRACE_SECONDS - presence.SecondsSinceLoad() or 0
        if wait > 0 then
            C_Timer.After(wait + 0.1, function()
                if panel:IsShown() then RenderSnapshot(ns.State.Get()) end
            end)
        end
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
        if companionTicker then
            companionTicker:Cancel()
            companionTicker = nil
        end
        seekDrag.Cancel()
        volumeDrag.Cancel()
    end)
end

-- ============================================================================
-- Stepping aside (a larger window is open): the panel fades out and hides,
-- and comes back afterwards. Nothing about it is reset: the panel keeps its
-- position, layout and children, and the windows that are its children
-- (Playlists, Search, Listen Along) go with it and return with it.
-- ============================================================================

local suppressed = false
local wantedShown = false -- what Show/Hide last asked for while suppressed
local fadeGroup, fadeAlpha
local fadeDone -- what to do when the running fade ends; nil when none runs

-- The pure record-keeping: what is wanted after `call` ("Show" or "Hide")
-- arrives while suppressed. Any other call leaves it as it was.
function Player.WantedAfter(wanted, call)
    if call == "Show" then
        return true
    elseif call == "Hide" then
        return false
    end
    return wanted == true
end

-- Stops a running fade and puts the panel back to full opacity, so no state
-- is ever applied on top of a half-faded panel.
local function StopFade()
    fadeDone = nil
    if fadeGroup then
        fadeGroup:Stop()
    end
    if panel then
        panel:SetAlpha(1)
    end
end

-- Fades the panel from `from` to `to` over `seconds`, then runs `done`. With
-- no duration, or no animation API, `done` runs at once.
local function FadePanel(from, to, seconds, done)
    StopFade()
    if type(seconds) ~= "number" or seconds <= 0 or not panel.CreateAnimationGroup then
        done()
        return
    end
    if not fadeGroup then
        -- UNVERIFIED: the animation calls follow the conventions of the fade in
        -- UI/Widgets.lua; none has run in the client.
        fadeGroup = panel:CreateAnimationGroup()
        fadeAlpha = fadeGroup:CreateAnimation("Alpha")
        fadeGroup:SetToFinalAlpha(true)
        -- A Stop() also fires OnFinished (requested = true): only a fade that
        -- ran to its end does what was waiting for it.
        fadeGroup:SetScript("OnFinished", function(_, requested)
            local waiting = fadeDone
            fadeDone = nil
            if not requested and waiting then
                waiting()
            end
        end)
        -- However the panel comes to be hidden mid-fade (its close button, the
        -- quick menu), it is never left transparent for the next Show.
        panel:HookScript("OnHide", function()
            fadeDone = nil
            fadeGroup:Stop()
            panel:SetAlpha(1)
        end)
    end
    fadeAlpha:SetFromAlpha(from)
    fadeAlpha:SetToAlpha(to)
    fadeAlpha:SetDuration(seconds)
    fadeDone = done
    panel:SetAlpha(from)
    fadeGroup:Play()
end

local function FadeOutAndHide(seconds)
    FadePanel(1, 0, seconds, function()
        panel:Hide()
        panel:SetAlpha(1) -- never leave a hidden panel at 0: the next Show is drawn
    end)
end

-- Steps the panel aside (on) or brings it back (off), fading over
-- `fadeSeconds` (0 or nil: at once). On the way back the panel is shown only
-- if a Show, rather than a Hide, was the last thing asked.
function Player.SetSuppressed(on, fadeSeconds)
    on = on == true
    if on == suppressed then
        return
    end
    suppressed = on
    if on then
        wantedShown = panel ~= nil and panel:IsShown()
        if panel then
            StopFade()
            if wantedShown then
                FadeOutAndHide(fadeSeconds)
            end
        end
    elseif wantedShown then
        EnsureBuilt()
        StopFade()
        panel:SetAlpha(0)
        panel:Show()
        FadePanel(0, 1, fadeSeconds, function() panel:SetAlpha(1) end)
    elseif panel then
        StopFade()
        panel:Hide()
    end
end

function Player.IsSuppressed()
    return suppressed
end

-- What the player will be, once it is no longer suppressed: shown or not.
function Player.WantedShown()
    return wantedShown
end

-- The panel's rectangle in UIParent units: left, bottom, width, height. Nil
-- when the panel was never built or has no layout yet; builds nothing.
function Player.GetRect()
    if not panel then
        return nil
    end
    local left, bottom = panel:GetLeft(), panel:GetBottom()
    local width, height = panel:GetWidth(), panel:GetHeight()
    if not (left and bottom and width and height) then
        return nil
    end
    -- The panel has its own scale: GetLeft and friends are in the panel's own
    -- units, so convert them to UIParent's by the ratio of effective scales.
    local ratio = (panel:GetEffectiveScale() or 1) / (UIParent:GetEffectiveScale() or 1)
    return left * ratio, bottom * ratio, width * ratio, height * ratio
end

-- ============================================================================
-- Public API
-- ============================================================================

function Player.Show()
    if suppressed then
        wantedShown = Player.WantedAfter(wantedShown, "Show")
        return
    end
    EnsureBuilt()
    panel:Show()
end

function Player.Hide()
    if suppressed then
        wantedShown = Player.WantedAfter(wantedShown, "Hide")
        return
    end
    if panel then
        panel:Hide()
    end
end

-- True while the panel is on screen. The link asks this to stay quiet while
-- the player is hidden (nothing is transferred for a hidden player).
function Player.IsShown()
    return not suppressed and panel ~= nil and panel:IsShown()
end

-- True while the player is really drawn: shown, and so is everything it is in
-- (the whole interface can be hidden with the player still "shown").
function Player.IsVisible()
    return not suppressed and panel ~= nil and panel:IsVisible()
end

-- True while the Queue tab is on screen: the player shown, in the expanded
-- layout, with that tab selected. The link asks this on its own tick to decide
-- whether the queue is worth a slot; it reads three flags and builds nothing.
function Player.IsQueueTabVisible()
    return panel ~= nil and panel:IsShown() and currentLayout == "expanded"
        and tabStrip ~= nil and tabStrip:GetActiveTab() == "queue" and not tabStrip:IsCollapsed()
end

-- True while the Lyrics pane is on screen: the same conditions as the Queue
-- tab's, with the Lyrics tab selected.
function Player.IsLyricsTabVisible()
    return panel ~= nil and panel:IsShown() and currentLayout == "expanded"
        and tabStrip ~= nil and tabStrip:GetActiveTab() == "lyrics" and not tabStrip:IsCollapsed()
end

-- Opens or closes the window's right-click menu, for a child that takes the
-- mouse itself.
function Player.ToggleQuickMenu()
    if panel and ns.QuickMenu then
        ns.QuickMenu.Toggle(panel)
    end
end

-- Seeks the song to `seconds` by the path the seek bar uses (Listen Along
-- locks and the source's canSeek included). Returns false when seeking is not
-- possible now.
function Player.SeekTo(seconds)
    if type(seconds) ~= "number" then return false end
    if not Player.ComputeControlState(ns.State.Get(), TogetherState()).seek.enabled then return false end
    Control("Seek", seconds)
    return true
end

-- True while the Playlists window is on screen: the player shown, with the
-- window open and visible. The layout does not matter, because the window
-- stays open in every layout and must keep loading while it does.
function Player.IsPlaylistsTabVisible()
    return panel ~= nil and panel:IsShown()
        and ns.Browser ~= nil and ns.Browser.IsVisible() == true
end

-- True while the Search window is on screen: the player shown, with the window
-- open and visible. The link asks it to decide whether a search is worth a slot.
function Player.IsSearchVisible()
    return panel ~= nil and panel:IsShown()
        and ns.Search ~= nil and ns.Search.IsVisible() == true
end

-- The per-character profile table in WoWifyDB, for UI/Browser.lua to keep its
-- window's position beside the player's own; nil before the database exists.
function Player.GetProfile()
    if not ns.db then
        return nil
    end
    return EnsureProfile()
end

-- The player's frame, for UI/Browser.lua to attach its window to; nil until built.
function Player.GetFrame()
    return panel
end

-- Redraws the tab strip, for a tab whose lit state changed outside it.
function Player.RefreshTabs()
    if tabStrip then
        tabStrip:Refresh()
    end
end

function Player.Toggle()
    if suppressed then
        -- A larger window has the screen: a toggle closes it instead.
        if ns.FullPlayer and ns.FullPlayer.Close then
            ns.FullPlayer.Close()
        end
        return
    end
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
-- Player.ClampScale(value) -> a scale the window can take: a number held
-- between the least and the most the Settings slider offers, the default for
-- anything else. Pure.
function Player.ClampScale(value)
    value = tonumber(value)
    if not value or value ~= value then
        return DEFAULT_SCALE
    end
    return math.max(Player.MIN_SCALE, math.min(Player.MAX_SCALE, value))
end

function Player.SetScale(value)
    value = Player.ClampScale(value)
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
    return Player.ClampScale(ns.db and ns.db.scale)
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
