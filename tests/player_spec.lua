-- tests/player_spec.lua -- spec for addon/WoWify/UI/Player.lua, run by
-- tests/run.lua under tools/test.ps1. Pins down the two
-- pure, headlessly-testable functions: ns.Player.ClampToScreen and
-- ns.Player.ComputeControlState. Frame assembly (EnsureBuilt/ApplyLayout/
-- RenderSnapshot and everything Show/Hide/SetLayout/Lock touch) needs a
-- real client and is checked in the UIForever simulator instead, same
-- split tests/widgets_spec.lua already uses.
--
-- Coverage pinned here: no data source at all disables
-- every control; a single false capability flag disables only its own
-- control; an off-screen or nil/zero saved position is clamped or
-- centred. (That a 200-character title must not move the control row is a
-- rendering fact checked in the simulator, not here -- see the note below.)

-- Loads a brand-new copy of Player.lua into a brand-new namespace table,
-- same FreshThemes/FreshState/FreshWidgets pattern as the other UI specs
-- -- except Player.lua's ComputeControlState reads ns.L directly (for
-- disabled-reason strings), so Locales/enUS.lua is loaded into the SAME
-- fresh `ns` table first, mirroring the real TOC's own load order
-- (Locales/enUS.lua loads before UI/Player.lua in both committed TOCs).
-- Player.lua's module body itself touches no other WoW API or ns.*
-- member at load time (every CreateFrame/ns.State/ns.Themes/ns.Widgets
-- call lives inside a function body this spec never invokes), so loading
-- it alone (plus the locale file) under the headless stub is safe.
local function FreshPlayer()
    local ns = {}

    local localeChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Locales/enUS.lua"))
    localeChunk("WoWify", ns)

    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Player.lua"))
    chunk("WoWify", ns)

    return ns.Player
end

-- Same load as FreshPlayer, except `ns.db` is a plain table before
-- Player.lua's chunk ever runs -- standing in for Core.lua's own
-- `ns.db = WoWifyDB` assignment (ADDON_LOADED), which always happens
-- before Settings.lua can ever reach ns.Player.GetScale/SetScale in the
-- real client. `panel` stays nil (EnsureBuilt is never called here --
-- frame assembly needs a real client, see this file's own header
-- comment), so these specs exercise ONLY the ns.db persistence half of
-- SetScale/GetScale, not the panel:SetScale(...) live-apply half (that
-- half is checked in the UIForever simulator).
local function FreshPlayerWithDB()
    local ns = {}

    local localeChunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Locales/enUS.lua"))
    localeChunk("WoWify", ns)

    ns.db = {}

    local chunk = assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Player.lua"))
    chunk("WoWify", ns)

    return ns.Player, ns
end

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function assertClose(actual, expected, message)
    if type(actual) ~= "number" or math.abs(actual - expected) > 1e-6 then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

-- Base snapshot shape (ns.State's own DefaultSnapshot, retyped here --
-- black-box, same philosophy as tests/themes_spec.lua's own retyped
-- TOKENS table -- so a shared bug between State.lua and Player.lua can't
-- hide a real failure from this spec).
local function DisconnectedSnapshot()
    return {
        connected = false, source = nil, playing = false, title = nil, artist = nil,
        album = nil, duration = nil, position = nil, positionAt = nil, artSlot = nil,
        shuffle = false, repeatMode = "off", liked = false, volume = nil,
        canSeek = false, canNext = false, canPrev = false, canLike = false,
    }
end

local function ConnectedSnapshot(overrides)
    local snapshot = DisconnectedSnapshot()
    snapshot.connected = true
    snapshot.playing = true
    snapshot.title = "Invincible"
    snapshot.artist = "Russell Brower, Jason Hayes"
    snapshot.album = "Wrath of the Lich King Soundtrack"
    snapshot.duration = 236
    snapshot.position = 102
    snapshot.volume = 0.7
    snapshot.canSeek = true
    snapshot.canNext = true
    snapshot.canPrev = true
    snapshot.canLike = true
    snapshot.canShuffle = true
    snapshot.canRepeat = true
    snapshot.canVolume = true
    snapshot.canQueueEdit = true
    for key, value in pairs(overrides or {}) do
        snapshot[key] = value
    end
    return snapshot
end

-- ============================================================================
-- ClampToScreen
-- ============================================================================

test("ClampToScreen leaves an on-screen position untouched", function()
    local Player = FreshPlayer()

    local x, y = Player.ClampToScreen("TOPLEFT", "TOPLEFT", 100, -50, 300, 100, 1920, 1080)

    assertClose(x, 100, "an on-screen x should be returned unchanged")
    assertClose(y, -50, "an on-screen y should be returned unchanged")
end)

test("ClampToScreen pulls a frame back when saved coords are off the right edge", function()
    local Player = FreshPlayer()

    local x, y = Player.ClampToScreen("TOPLEFT", "TOPLEFT", 5000, -50, 300, 100, 1920, 1080)

    -- The frame's right edge must land exactly on the screen's right edge
    -- (x + frameW == screenW), never still hanging off it.
    assertClose(x, 1920 - 300, "x should be pulled back so the frame's right edge meets the screen edge")
    assertClose(y, -50, "the untouched axis should be left alone")
end)

-- The same off-screen pull-back, but on the vertical axis
-- and from BELOW the bottom edge, to prove both axes clamp independently.
test("ClampToScreen pulls a frame back when saved coords are off the bottom edge", function()
    local Player = FreshPlayer()

    -- BOTTOMLEFT/BOTTOMLEFT with a very negative y means "pushed far below
    -- the screen's bottom edge."
    local x, y = Player.ClampToScreen("BOTTOMLEFT", "BOTTOMLEFT", 50, -9000, 300, 100, 1920, 1080)

    assertClose(x, 50, "the untouched axis should be left alone")
    assertClose(y, 0, "y should be pulled back to the screen's bottom edge (BOTTOMLEFT's own y=0)")
end)

test("ClampToScreen handles a frame larger than the screen without inverting", function()
    local Player = FreshPlayer()

    -- A 2000px-wide frame on a 1920px-wide screen: no valid "fully on
    -- screen" position exists on this axis at all.
    local x, y = Player.ClampToScreen("TOPLEFT", "TOPLEFT", 9999, 0, 2000, 100, 1920, 1080)

    -- The result must still describe a frame whose right edge is not left
    -- of its left edge (trivially true since width is unchanged), and the
    -- clamp must have picked one of the two well-defined extremes rather
    -- than some nonsensical value outside [screenW - frameW, 0].
    assert(x <= 0 and x >= 1920 - 2000, "x must land within the well-formed (if partially off-screen) range")
    assertClose(y, 0, "the untouched axis should be left alone")
end)

test("ClampToScreen survives a nil saved position by centring", function()
    local Player = FreshPlayer()

    local x, y = Player.ClampToScreen("CENTER", "CENTER", nil, nil, 300, 100, 1920, 1080)

    assertClose(x, 0, "a never-saved position should centre the frame (CENTER/CENTER offset 0,0)")
    assertClose(y, 0, "a never-saved position should centre the frame (CENTER/CENTER offset 0,0)")
end)

-- A LITERAL (0, 0) saved pair, under an anchor pair where
-- (0, 0) does NOT already mean "centred" (TOPLEFT/TOPLEFT's origin is the
-- screen's top-left corner), must still centre -- proving this is real
-- nil-or-zero handling, not just nil defaulting to an anchor-specific zero.
test("ClampToScreen survives a zero saved position by centring, even off-centre anchors", function()
    local Player = FreshPlayer()

    local x, y = Player.ClampToScreen("TOPLEFT", "TOPLEFT", 0, 0, 300, 100, 1920, 1080)

    -- Centred means the frame's own left/top edge sits at
    -- ((screenW - frameW) / 2, screenH - (screenH - frameH) / 2) measured
    -- from TOPLEFT/TOPLEFT -- i.e. x should NOT be 0 (the screen's left
    -- edge) here, it should be the horizontal centring offset.
    assertClose(x, (1920 - 300) / 2, "a (0,0) saved pair should centre, not pin to the TOPLEFT corner")
    assertClose(y, -((1080 - 100) / 2), "a (0,0) saved pair should centre vertically too")
end)

test("ClampToScreen never errors on a zero-sized screen or frame", function()
    local Player = FreshPlayer()
    local ok = pcall(Player.ClampToScreen, "CENTER", "CENTER", 10, 10, 0, 0, 0, 0)
    assertEqual(ok, true, "degenerate sizes must not raise an error")
end)

-- ============================================================================
-- ClampToScreenAtScale
--
-- ClampToScreen alone is only correct at
-- scale 1 -- a non-1 Frame:SetScale both grows the panel's real on-screen
-- footprint beyond what GetWidth()/GetHeight() report AND (per Blizzard's
-- own documented SetPoint behaviour) scales the anchor offset itself, since
-- that offset is interpreted in the panel's own scaled coordinate space.
-- These pin ClampToScreenAtScale -- the wrapper that does both corrections
-- -- directly, with concrete numbers, rather than trusting the shape of the
-- fix alone.
-- ============================================================================

-- A saved screen-pixel position whose footprint fits on a 1920-wide screen
-- at scale 1 (right edge at 1900) but overflows it at scale 1.5 (a 300px-
-- wide frame becomes 450px -- right edge would land at 2050).
local SCALE_TEST_SCREEN_X, SCALE_TEST_SCREEN_Y = 1600, -50
local SCALE_TEST_FRAME_W, SCALE_TEST_FRAME_H = 300, 100
local SCALE_TEST_SCREEN_W, SCALE_TEST_SCREEN_H = 1920, 1080

test("ClampToScreenAtScale at scale 1 matches plain ClampToScreen exactly", function()
    local Player = FreshPlayer()

    local plainX, plainY = Player.ClampToScreen(
        "TOPLEFT", "TOPLEFT", SCALE_TEST_SCREEN_X, SCALE_TEST_SCREEN_Y,
        SCALE_TEST_FRAME_W, SCALE_TEST_FRAME_H, SCALE_TEST_SCREEN_W, SCALE_TEST_SCREEN_H)
    local scaledX, scaledY = Player.ClampToScreenAtScale(
        "TOPLEFT", "TOPLEFT", SCALE_TEST_SCREEN_X, SCALE_TEST_SCREEN_Y,
        SCALE_TEST_FRAME_W, SCALE_TEST_FRAME_H, 1, SCALE_TEST_SCREEN_W, SCALE_TEST_SCREEN_H)

    assertClose(scaledX, plainX, "scale 1 must not change the clamped x from the unscaled result")
    assertClose(scaledY, plainY, "scale 1 must not change the clamped y from the unscaled result")
end)

test("ClampToScreenAtScale treats a nil, zero or negative scale as 1", function()
    local Player = FreshPlayer()

    local expectedX, expectedY = Player.ClampToScreen(
        "TOPLEFT", "TOPLEFT", SCALE_TEST_SCREEN_X, SCALE_TEST_SCREEN_Y,
        SCALE_TEST_FRAME_W, SCALE_TEST_FRAME_H, SCALE_TEST_SCREEN_W, SCALE_TEST_SCREEN_H)

    for _, badScale in ipairs({ nil, 0, -5 }) do
        local x, y = Player.ClampToScreenAtScale(
            "TOPLEFT", "TOPLEFT", SCALE_TEST_SCREEN_X, SCALE_TEST_SCREEN_Y,
            SCALE_TEST_FRAME_W, SCALE_TEST_FRAME_H, badScale, SCALE_TEST_SCREEN_W, SCALE_TEST_SCREEN_H)
        assertClose(x, expectedX, "a scale of " .. tostring(badScale) .. " should fall back to 1 (x)")
        assertClose(y, expectedY, "a scale of " .. tostring(badScale) .. " should fall back to 1 (y)")
    end
end)

-- The pinned case: a position valid at scale 1.0 must be
-- pulled back at scale 1.5, because the frame's real on-screen footprint
-- grew even though frameW/frameH (what GetWidth/GetHeight report) did not.
test("a position valid at scale 1.0 is pulled back at scale 1.5 so the scaled footprint stays on screen", function()
    local Player = FreshPlayer()
    local scale = 1.5

    local rawX, rawY = Player.ClampToScreenAtScale(
        "TOPLEFT", "TOPLEFT", SCALE_TEST_SCREEN_X, SCALE_TEST_SCREEN_Y,
        SCALE_TEST_FRAME_W, SCALE_TEST_FRAME_H, scale, SCALE_TEST_SCREEN_W, SCALE_TEST_SCREEN_H)

    -- The raw (x, y) is in the panel's own scaled coordinate space -- what
    -- SetPoint will multiply by `scale` again when it renders. Converting
    -- back to actual screen pixels must land fully within the screen.
    local onScreenLeft = rawX * scale
    local onScreenRight = onScreenLeft + SCALE_TEST_FRAME_W * scale

    assert(onScreenRight <= SCALE_TEST_SCREEN_W + 1e-6,
        "the scaled footprint's right edge must not overflow the screen width")
    assert(onScreenLeft >= -1e-6, "the scaled footprint's left edge must not go negative")

    -- The same claim on the other axis. ClampToScreenAtScale is symmetric --
    -- it clamps both axes through ClampToScreen and divides both by scale --
    -- but rawY was captured and never asserted, so only the horizontal half
    -- was ever covered.
    -- A TOPLEFT/TOPLEFT y offset is NEGATIVE downward from the screen top
    -- (SCALE_TEST_SCREEN_Y is -50: fifty pixels down), so the top edge's
    -- distance below the screen top is -rawY, and the footprint grows
    -- downward from there.
    local topBelowScreenTop = -rawY * scale
    local bottomBelowScreenTop = topBelowScreenTop + SCALE_TEST_FRAME_H * scale

    assert(topBelowScreenTop >= -1e-6,
        "the scaled footprint's top edge must not rise above the screen top")
    assert(bottomBelowScreenTop <= SCALE_TEST_SCREEN_H + 1e-6,
        "the scaled footprint's bottom edge must not overflow the screen height")

    -- Concrete pinned values: the 450px-wide scaled footprint is pulled back so
    -- its right edge sits exactly at the screen's right edge.
    assertClose(onScreenRight, SCALE_TEST_SCREEN_W, "the pulled-back right edge should sit exactly on screen")
    assertClose(rawX, 980, "the raw x SetPoint receives should be the clamped screen position divided by scale")
end)

-- Ordering regression: this is exactly the bug the scale-aware clamp addresses --
-- clamping as if scale were still 1 (the OLD order: clamp, THEN apply scale
-- with no re-clamp) leaves the frame hanging off screen the moment a non-1
-- scale renders; clamping with the scale already known (ClampToScreenAtScale,
-- what RestorePosition and Player.SetScale now both call) does not.
test("clamping before the scale is known (the old order) overflows the screen; "
    .. "clamping with scale known up front does not", function()
    local Player = FreshPlayer()
    local scale = 1.5

    -- The old, buggy order: EnsureBuilt called RestorePosition (which
    -- clamped using the frame's UNSCALED size, since scale was still the
    -- default 1 at that point) and only applied the real scale afterward,
    -- with no re-clamp -- so the raw (x, y) RestorePosition computed is
    -- exactly plain ClampToScreen's own result.
    local oldRawX, oldRawY = Player.ClampToScreen(
        "TOPLEFT", "TOPLEFT", SCALE_TEST_SCREEN_X, SCALE_TEST_SCREEN_Y,
        SCALE_TEST_FRAME_W, SCALE_TEST_FRAME_H, SCALE_TEST_SCREEN_W, SCALE_TEST_SCREEN_H)
    local oldOnScreenRight = (oldRawX * scale) + (SCALE_TEST_FRAME_W * scale)

    assert(oldOnScreenRight > SCALE_TEST_SCREEN_W,
        "sanity check: the old order's own result must actually overflow the screen once scale renders")

    -- The fixed order: scale is already known before clamping ever happens.
    local newRawX, newRawY = Player.ClampToScreenAtScale(
        "TOPLEFT", "TOPLEFT", SCALE_TEST_SCREEN_X, SCALE_TEST_SCREEN_Y,
        SCALE_TEST_FRAME_W, SCALE_TEST_FRAME_H, scale, SCALE_TEST_SCREEN_W, SCALE_TEST_SCREEN_H)
    local newOnScreenRight = (newRawX * scale) + (SCALE_TEST_FRAME_W * scale)

    assert(newOnScreenRight <= SCALE_TEST_SCREEN_W + 1e-6,
        "the fixed order must keep the scaled footprint fully on screen")

    -- Even on the y axis, which neither order's clamp actually needed to pull
    -- back (it stayed in range at both the unscaled and scaled footprint),
    -- the old order still ends up WRONG once it renders: SetPoint multiplies
    -- whatever raw value it's given by the frame's current scale regardless
    -- of whether that value was ever clamped, so the old order's un-rescaled
    -- -50 becomes an actual on-screen -75 the moment scale 1.5 is live,
    -- drifting the panel even on an axis that was never "off-range." The
    -- fixed order's own raw value (-50 / 1.5) renders back to the intended
    -- -50 actual screen pixels.
    assertClose(oldRawY * scale, -75, "the old order's y drifts once scale actually renders")
    assertClose(newRawY * scale, SCALE_TEST_SCREEN_Y,
        "the fixed order's y renders back to the real saved screen position")
end)

-- ============================================================================
-- ComputeControlState
-- ============================================================================

test("render state for a disconnected store disables every transport control", function()
    local Player = FreshPlayer()
    local state = Player.ComputeControlState(DisconnectedSnapshot())

    for _, name in ipairs({ "play", "next", "prev", "seek", "like", "shuffle", "repeatMode", "volume" }) do
        assertEqual(state[name].enabled, false, name .. " should be disabled while disconnected")
        assert(type(state[name].disabledReason) == "string" and #state[name].disabledReason > 0,
            name .. " should carry a non-empty disabled reason while disconnected")
    end
end)

test("a loading player disables every control and says it is loading", function()
    local Player = FreshPlayer()
    local snapshot = ConnectedSnapshot({ syncing = true, playing = true, liked = true, shuffle = true,
        canShuffle = true, canLike = true, canNext = true })
    local state = Player.ComputeControlState(snapshot)
    for _, name in ipairs({ "play", "next", "prev", "seek", "like", "shuffle", "repeatMode", "volume", "queueEdit" }) do
        assertEqual(state[name].enabled, false, name .. " is off while loading")
        assertEqual(state[name].disabledReason, "Loading...", name .. " says why")
    end
    assertEqual(state.play.active, false, "nothing looks lit from what the player knew before")
    assertEqual(state.like.active, false, "like is not lit either")
    assertEqual(Player.IsLoading(snapshot), true, "the snapshot reads as loading")
    assertEqual(Player.IsLoading(ConnectedSnapshot()), false, "a plain connected one does not")
    assertEqual(Player.ArtTexture(ConnectedSnapshot({ syncing = true, artSlot = 3 })), nil,
        "no cover from before is shown while loading")
end)

test("render state for a connected store with canNext=false disables only next", function()
    local Player = FreshPlayer()
    local snapshot = ConnectedSnapshot({ canNext = false })

    local state = Player.ComputeControlState(snapshot)

    assertEqual(state.next.enabled, false, "next should be disabled")
    assert(type(state.next.disabledReason) == "string" and #state.next.disabledReason > 0,
        "next should carry a disabled reason")

    for _, name in ipairs({ "play", "prev", "seek", "like", "shuffle", "repeatMode", "volume" }) do
        assertEqual(state[name].enabled, true, name .. " should stay enabled when only canNext is false")
        assertEqual(state[name].disabledReason, nil, name .. " should carry no disabled reason while enabled")
    end
end)

test("ComputeControlState gates shuffle on canShuffle and repeat on canRepeat", function()
    local Player = FreshPlayer()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Locales/enUS.lua"))("WoWify", ns)

    local off = Player.ComputeControlState(ConnectedSnapshot({ canShuffle = false, canRepeat = false }))
    assertEqual(off.shuffle.enabled, false, "shuffle disabled without canShuffle")
    assertEqual(off.shuffle.disabledReason, ns.L.WOWIFY_UI_REASON_NO_SHUFFLE, "shuffle reason key")
    assertEqual(off.repeatMode.enabled, false, "repeat disabled without canRepeat")
    assertEqual(off.repeatMode.disabledReason, ns.L.WOWIFY_UI_REASON_NO_REPEAT, "repeat reason key")
    assert(ns.L.WOWIFY_UI_REASON_NO_SHUFFLE ~= ns.L.WOWIFY_UI_REASON_NO_REPEAT)

    local on = Player.ComputeControlState(ConnectedSnapshot({ canShuffle = true, canRepeat = true }))
    assertEqual(on.shuffle.enabled, true)
    assertEqual(on.repeatMode.enabled, true)

    local unsetSnapshot = ConnectedSnapshot()
    unsetSnapshot.canShuffle, unsetSnapshot.canRepeat = nil, nil
    local unset = Player.ComputeControlState(unsetSnapshot)
    assertEqual(unset.shuffle.enabled, false, "only canShuffle == true enables shuffle")
    assertEqual(unset.repeatMode.enabled, false, "only canRepeat == true enables repeat")
end)

test("ComputeControlState marks repeat one with a badge, and only repeat one", function()
    local Player = FreshPlayer()
    local function Repeat(mode)
        return Player.ComputeControlState(ConnectedSnapshot({ canRepeat = true, repeatMode = mode })).repeatMode
    end
    assertEqual(Repeat("off").active, false)
    assertEqual(Repeat("off").badge, nil)
    assertEqual(Repeat("all").active, true)
    assertEqual(Repeat("all").badge, nil)
    assertEqual(Repeat("one").active, true)
    assertEqual(Repeat("one").badge, "1")
end)

test("ClampScale keeps a scale inside the slider's range and replaces what is not a number", function()
    local Player = FreshPlayer()
    assertEqual(Player.ClampScale(1.2), 1.2)
    assertEqual(Player.ClampScale(0), Player.MIN_SCALE, "zero would be refused by the frame")
    assertEqual(Player.ClampScale(-1), Player.MIN_SCALE)
    assertEqual(Player.ClampScale(50), Player.MAX_SCALE)
    assertEqual(Player.ClampScale(nil), Player.DEFAULT_SCALE)
    assertEqual(Player.ClampScale("x"), Player.DEFAULT_SCALE)
    assertEqual(Player.ClampScale(0 / 0), Player.DEFAULT_SCALE, "not a number")
end)

test("ArtistLine adds the other artists only where they have no row of their own", function()
    local Player = FreshPlayer()
    assertEqual(Player.ArtistLine("Band", "Guest, Third", false), "Band")
    assertEqual(Player.ArtistLine("Band", "Guest, Third", true), "Band, Guest, Third")
    assertEqual(Player.ArtistLine("Band", nil, true), "Band")
    assertEqual(Player.ArtistLine("Band", "", true), "Band")
    assertEqual(Player.ArtistLine(nil, "Guest", true), "Guest")
    assertEqual(Player.ArtistLine(nil, nil, false), "")
end)

test("ShouldScrollTitle is on in every layout with the setting turned on", function()
    local Player = FreshPlayer()
    assertEqual(Player.ShouldScrollTitle("compact", { compactScrollTitle = true }), true)
    assertEqual(Player.ShouldScrollTitle("compact", {}), false, "cut short is the default")
    assertEqual(Player.ShouldScrollTitle("compact", { compactScrollTitle = false }), false)
    assertEqual(Player.ShouldScrollTitle("compact", nil), false)
    assertEqual(Player.ShouldScrollTitle("standard", { compactScrollTitle = true }), true)
    assertEqual(Player.ShouldScrollTitle("expanded", { compactScrollTitle = true }), true)
    assertEqual(Player.ShouldScrollTitle("standard", {}), false, "cut short is the default there too")
    assertEqual(Player.ShouldScrollTitle("expanded", { compactScrollTitle = false }), false)
    assertEqual(Player.ShouldScrollTitle("nonsense", { compactScrollTitle = true }), false)
end)

test("ComputeControlState keeps like disabled with its reason when canLike is false", function()
    local Player = FreshPlayer()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Locales/enUS.lua"))("WoWify", ns)
    local state = Player.ComputeControlState(ConnectedSnapshot({ canLike = false }))
    assertEqual(state.like.enabled, false)
    assertEqual(state.like.disabledReason, ns.L.WOWIFY_UI_REASON_NO_LIKE)
end)

test("the like and queue reasons tell the user to connect Spotify in the companion app", function()
    local ns = {}
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/Locales/enUS.lua"))("WoWify", ns)
    assertEqual(ns.L.WOWIFY_UI_REASON_NO_LIKE, "Connect Spotify in the companion app to like tracks")
    assertEqual(ns.L.WOWIFY_PANE_QUEUE_EMPTY, "Nothing queued")
    assertEqual(ns.L.WOWIFY_PANE_QUEUE_NO_SOURCE, "Connect Spotify in the companion app to see the queue")
end)

test("IsQueueTabVisible is false before the player has been built", function()
    local Player = FreshPlayer()
    assertEqual(Player.IsQueueTabVisible(), false)
end)

test("IsPlaylistsTabVisible is false before the player has been built", function()
    local Player = FreshPlayer()
    assertEqual(Player.IsPlaylistsTabVisible(), false)
end)

test("NextRepeatMode cycles off -> all -> one -> off", function()
    local Player = FreshPlayer()
    assertEqual(Player.NextRepeatMode("off"), "all")
    assertEqual(Player.NextRepeatMode("all"), "one")
    assertEqual(Player.NextRepeatMode("one"), "off")
    assertEqual(Player.NextRepeatMode(nil), "all", "unknown starts the cycle")
end)

test("SeekDrag: updates while dragging, release returns the last ratio once", function()
    local Player = FreshPlayer()
    local drag = Player.NewSeekDrag()
    assertEqual(drag.IsActive(), false)
    assertEqual(drag.Release(), nil, "release with no drag is nothing")
    drag.Update(0.25)
    assertEqual(drag.IsActive(), true, "a drag is in progress")
    drag.Update(0.6)
    assertEqual(drag.Release(), 0.6, "release reports the last ratio")
    assertEqual(drag.IsActive(), false)
    assertEqual(drag.Release(), nil, "a second release sends nothing")
end)

test("SeekDrag.Cancel drops a drag without a seek", function()
    local Player = FreshPlayer()
    local drag = Player.NewSeekDrag()
    drag.Update(0.5)
    drag.Cancel()
    assertEqual(drag.IsActive(), false)
    assertEqual(drag.Release(), nil)
end)

test("ComputeControlState disables only like when canLike=false", function()
    local Player = FreshPlayer()
    local snapshot = ConnectedSnapshot({ canLike = false })

    local state = Player.ComputeControlState(snapshot)

    assertEqual(state.like.enabled, false, "like should be disabled")
    for _, name in ipairs({ "play", "next", "prev", "seek", "shuffle", "repeatMode", "volume" }) do
        assertEqual(state[name].enabled, true, name .. " should stay enabled when only canLike is false")
    end
end)

test("ComputeControlState reflects playing, shuffle, liked and repeatMode as active", function()
    local Player = FreshPlayer()

    local playing = Player.ComputeControlState(ConnectedSnapshot({ playing = true }))
    assertEqual(playing.play.active, true, "play should be active while playing")

    local paused = Player.ComputeControlState(ConnectedSnapshot({ playing = false }))
    assertEqual(paused.play.active, false, "play should be inactive while paused")

    local shuffled = Player.ComputeControlState(ConnectedSnapshot({ shuffle = true }))
    assertEqual(shuffled.shuffle.active, true, "shuffle should be active when snapshot.shuffle is true")

    local liked = Player.ComputeControlState(ConnectedSnapshot({ liked = true }))
    assertEqual(liked.like.active, true, "like should be active when snapshot.liked is true")

    local repeatAll = Player.ComputeControlState(ConnectedSnapshot({ repeatMode = "all" }))
    assertEqual(repeatAll.repeatMode.active, true, "repeatMode should be active for any mode but 'off'")
    assertEqual(repeatAll.repeatMode.mode, "all", "repeatMode should carry the raw mode through")

    local repeatOff = Player.ComputeControlState(ConnectedSnapshot({ repeatMode = "off" }))
    assertEqual(repeatOff.repeatMode.active, false, "repeatMode should be inactive when off")
end)

test("ComputeControlState carries the snapshot's volume value through, defaulting to 0", function()
    local Player = FreshPlayer()

    local withVolume = Player.ComputeControlState(ConnectedSnapshot({ volume = 0.42 }))
    assertClose(withVolume.volume.value, 0.42, "volume.value should mirror snapshot.volume")

    local snapshotWithNilVolume = ConnectedSnapshot()
    snapshotWithNilVolume.volume = nil
    local withoutVolume = Player.ComputeControlState(snapshotWithNilVolume)
    assertClose(withoutVolume.volume.value, 0, "a nil snapshot.volume should default to 0, not nil or an error")
end)

test("ComputeControlState never errors on a nil snapshot", function()
    local Player = FreshPlayer()
    local ok, state = pcall(Player.ComputeControlState, nil)

    assertEqual(ok, true, "a nil snapshot must not raise an error")
    assertEqual(state.play.enabled, false, "a nil snapshot should behave like a disconnected one")
end)

-- A disconnected
-- snapshot must force play/shuffle/like/repeatMode's `active` to false even if those
-- flags are still true in the snapshot. Inert with today's ns.Fixture (Fixture.Stop()
-- always runs ns.State.Reset() first, which clears these before connected ever goes
-- false), but wrong if a real source ever reports disconnected without clearing them --
-- "every control visibly disabled" must mean exactly that, not "disabled but still lit."
test("ComputeControlState forces play, shuffle, like and repeatMode inactive while "
    .. "disconnected, even if their flags are still true", function()
    local Player = FreshPlayer()
    local snapshot = DisconnectedSnapshot()
    snapshot.playing = true
    snapshot.shuffle = true
    snapshot.liked = true
    snapshot.repeatMode = "all"

    local state = Player.ComputeControlState(snapshot)

    assertEqual(state.play.active, false, "play must not read active while disconnected")
    assertEqual(state.shuffle.active, false, "shuffle must not read active while disconnected")
    assertEqual(state.like.active, false, "like must not read active while disconnected")
    assertEqual(state.repeatMode.active, false, "repeatMode must not read active while disconnected")
end)

-- This file deliberately has no test comparing
-- ComputeControlState's output for a short vs. a 200-character title.
-- That assertion would be true but vacuous -- ComputeControlState (above) never
-- reads snapshot.title/artist/album at all (see its own doc comment), so
-- NO title, let alone a 200-character one, could ever change what it
-- returns. Such a test could not fail short of deleting code, so it would imply
-- coverage of "a 200-character title does not move the
-- control row" that it never actually provided.
--
-- The REAL risk lives entirely in
-- UI/Widgets.lua's rendering path: CreateLabel:SetTextTruncated calls
-- self:GetWidth() on a label that UI/Player.lua's ApplyLayout anchored
-- microseconds earlier in the SAME pass -- if GetWidth() returns 0 or a
-- stale value at that point, Truncate short-circuits (maxWidth <= 0) and
-- the title overflows uncut. That depends on the real client's frame
-- layout timing and cannot be exercised by a headless stub (tests/wowstub.lua
-- does not model GetWidth at all -- see UI/Widgets.lua's own "frame
-- assembly... checked in the UIForever simulator instead" split). The
-- actual check is a manual simulator step: a
-- 200-character CJK title in all three layouts.

-- ============================================================================
-- SetScale / GetScale: Settings.lua's
-- Scale slider persists to ns.db.scale.
-- These pin the ns.db persistence half (see FreshPlayerWithDB's own
-- comment for why panel:SetScale's live-apply half is NOT covered here).
-- ============================================================================

test("GetScale defaults to 1 when ns.db.scale was never set", function()
    local Player = FreshPlayerWithDB()

    assertEqual(Player.GetScale(), 1, "an untouched ns.db.scale should default to 1")
end)

test("GetScale defaults to 1 even when ns.db itself does not exist yet", function()
    local Player = FreshPlayer() -- no ns.db at all -- before Core.lua's ADDON_LOADED

    local ok, scale = pcall(Player.GetScale)

    assertEqual(ok, true, "GetScale must not error when ns.db is nil")
    assertEqual(scale, 1, "a missing ns.db should default to 1, same as a missing ns.db.scale")
end)

test("SetScale persists the value to ns.db.scale and GetScale reflects it back", function()
    local Player, ns = FreshPlayerWithDB()

    Player.SetScale(1.25)

    assertEqual(ns.db.scale, 1.25, "SetScale should write straight through to ns.db.scale")
    assertEqual(Player.GetScale(), 1.25, "GetScale should read back exactly what SetScale wrote")
end)

test("SetScale coerces a non-numeric value to the default rather than storing garbage", function()
    local Player, ns = FreshPlayerWithDB()

    Player.SetScale("not a number")

    assertEqual(ns.db.scale, 1, "a non-numeric value should fall back to the default (1), never be stored as-is")
end)

test("SetScale(nil) resets to the default -- the Reset button's own use", function()
    local Player, ns = FreshPlayerWithDB()

    Player.SetScale(1.4)
    Player.SetScale(nil)

    assertEqual(ns.db.scale, 1, "SetScale(nil) should resolve to the default, matching Settings.lua's Reset button")
end)

test("SetScale never errors when ns.db does not exist yet", function()
    local Player = FreshPlayer() -- no ns.db at all

    local ok = pcall(Player.SetScale, 1.1)

    assertEqual(ok, true, "SetScale must not error when ns.db is nil (no profile/frame yet)")
end)

-- ============================================================================
-- Player.RectToCenterOffset
--
-- Regression for "scaling the player makes it disappear" (user, 2026-11-23).
--
-- SavePosition read panel:GetPoint(1) and kept only the x/y, discarding the
-- anchor POINT those offsets were measured from. Dragging re-anchors a frame
-- -- /wowify debug reported point=LEFT/LEFT in the live client after a drag
-- -- so the saved numbers were then re-applied by RestorePosition as a
-- CENTER/CENTER offset and meant a completely different place. The panel
-- jumped sideways the instant anything re-applied the position, which the
-- scale slider does on every notch.
--
-- Deriving the saved position from the frame's RECT instead is anchor-
-- agnostic: wherever the frame actually is, its offset from screen centre is
-- the same number however WoW chose to anchor it. The numbers below are the
-- real ones from the bug report's two /wowify debug dumps.
-- ============================================================================

local function assertNearly(actual, expected, tolerance, message)
    if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
        error(("%s (expected ~%s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

test("RectToCenterOffset converts a LEFT-anchored frame's rect correctly", function()
    local Player = FreshPlayer()
    -- Dump 1: scale 1.05, rect L=40.95 B=549.95 R=360.95 T=771.95 on 1920x1080.
    -- The old code saved x = 40.95 * 1.05 = 43. The frame's real offset from
    -- screen centre is about -749: a ~790 unit error, which is the teleport.
    local x, y = Player.RectToCenterOffset(40.95, 549.95, 360.95, 771.95, 1.05, 1920, 1080)
    assertNearly(x, -749, 1, "x: a LEFT-anchored frame sits far left of centre")
    assertNearly(y, 154, 1, "y: LEFT and CENTER share a vertical fraction, so y was never wrong")
end)

test("RectToCenterOffset reads a horizontally centred frame as zero", function()
    local Player = FreshPlayer()
    -- Dump 2: scale 1.1, already CENTER-anchored with x = 0.
    local x = Player.RectToCenterOffset(712.73, 522.64, 1032.73, 744.64, 1.1, 1920, 1080)
    assertNearly(x, 0, 1, "x: dead centre must read as zero offset")
end)

test("RectToCenterOffset is unaffected by which corner WoW anchored from", function()
    local Player = FreshPlayer()
    -- The rect is the whole input: two frames in the same place give the same
    -- answer no matter what GetPoint would have reported for either.
    local ax, ay = Player.RectToCenterOffset(100, 200, 420, 422, 1, 1920, 1080)
    local bx, by = Player.RectToCenterOffset(100, 200, 420, 422, 1, 1920, 1080)
    assertClose(ax, bx, "x is a function of the rect alone")
    assertClose(ay, by, "y is a function of the rect alone")
end)

test("RectToCenterOffset scales the frame's own coordinates into screen units", function()
    local Player = FreshPlayer()
    -- A frame whose own coords span the whole screen is centred at scale 1.
    local x, y = Player.RectToCenterOffset(0, 0, 1920, 1080, 1, 1920, 1080)
    assertClose(x, 0, "x")
    assertClose(y, 0, "y")
    -- At scale 2 the same coords describe a frame twice as big, still centred
    -- on its own midpoint -- which is now off the screen's centre.
    local x2 = Player.RectToCenterOffset(0, 0, 1920, 1080, 2, 1920, 1080)
    assertClose(x2, 960, "x at scale 2: the midpoint doubles to 1920, 960 past centre")
end)

test("QueueRowDetail shows the artist and the length when it is known", function()
    local Player = FreshPlayer()
    assertEqual(Player.QueueRowDetail({ artist = "Band", duration = 211 }), "Band  3:31", "artist and length")
    assertEqual(Player.QueueRowDetail({ artist = "Band", duration = 0 }), "Band", "no length")
    assertEqual(Player.QueueRowDetail({ artist = "Band" }), "Band", "length missing")
    assertEqual(Player.QueueRowDetail({ artist = "", duration = 59 }), "0:59", "length alone")
    assertEqual(Player.QueueRowDetail(nil), "", "no row")
end)

test("ArtTexture builds the zero-padded cover path for a connected slot", function()
    local Player = FreshPlayer()
    assertEqual(Player.ArtTexture({ connected = true, artSlot = 7 }),
        "Interface\\AddOns\\WoWify\\art\\a007", "slot 7")
    assertEqual(Player.ArtTexture({ connected = true, artSlot = 255 }),
        "Interface\\AddOns\\WoWify\\art\\a255", "slot 255")
end)

test("ArtTexture is nil for anything but a connected slot from 1 to 255", function()
    local Player = FreshPlayer()
    assertEqual(Player.ArtTexture({ connected = true, artSlot = 0 }), nil, "slot 0")
    assertEqual(Player.ArtTexture({ connected = true }), nil, "no slot")
    assertEqual(Player.ArtTexture({ connected = true, artSlot = 256 }), nil, "slot 256")
    assertEqual(Player.ArtTexture({ connected = true, artSlot = -1 }), nil, "slot -1")
    assertEqual(Player.ArtTexture({ connected = true, artSlot = 1.5 }), nil, "slot 1.5")
    assertEqual(Player.ArtTexture({ connected = true, artSlot = "3" }), nil, "string slot")
    assertEqual(Player.ArtTexture({ connected = false, artSlot = 3 }), nil, "disconnected")
    assertEqual(Player.ArtTexture(nil), nil, "no snapshot")
end)

test("ArtFilePath names pool files 1 to 255 and nothing else", function()
    local Player = FreshPlayer()
    assertEqual(Player.ArtFilePath(3), "Interface\\AddOns\\WoWify\\art\\a003", "file 3")
    assertEqual(Player.ArtFilePath(255), "Interface\\AddOns\\WoWify\\art\\a255", "file 255")
    assertEqual(Player.ArtFilePath(0), nil, "0 is no file")
    assertEqual(Player.ArtFilePath(256), nil, "past the pool")
    assertEqual(Player.ArtFilePath(1.5), nil, "not whole")
    assertEqual(Player.ArtFilePath(nil), nil, "nil")
    assertEqual(Player.ArtFilePath("7"), nil, "not a number")
end)

-- ============================================================================
-- Listen Along: the lock on a listener's transport
-- ============================================================================

local LOCKED = { listening = true, locked = true, canControl = false, host = "Host-Realm" }
local LET_IN = { listening = true, locked = false, canControl = true, host = "Host-Realm" }

test("a locked listener's transport is disabled with the reason, like and volume are not", function()
    local Player = FreshPlayer()
    local state = Player.ComputeControlState(ConnectedSnapshot({ playing = true, shuffle = true }), LOCKED)
    for _, name in ipairs({ "play", "next", "prev", "seek", "shuffle", "repeatMode" }) do
        assertEqual(state[name].enabled, false, name .. " is locked")
        assertEqual(state[name].disabledReason, "Listening with Host-Realm", name .. " says why")
    end
    assertEqual(state.like.enabled, true, "like always works")
    assertEqual(state.like.disabledReason, nil, "and has no reason")
    assertEqual(state.volume.enabled, true, "volume is not transport")
    assertEqual(state.play.active, true, "a lit button stays lit")
    assertEqual(state.shuffle.active, true, "a lit button stays lit")
end)

test("a listener the host let in keeps play, skip and seek, but not shuffle and repeat", function()
    local Player = FreshPlayer()
    local state = Player.ComputeControlState(ConnectedSnapshot(), LET_IN)
    for _, name in ipairs({ "play", "next", "prev", "seek" }) do
        assertEqual(state[name].enabled, true, name .. " is for a listener who may control")
    end
    for _, name in ipairs({ "shuffle", "repeatMode" }) do
        assertEqual(state[name].enabled, false, name .. " would change only this player")
        assertEqual(state[name].disabledReason, "Listening with Host-Realm")
    end
    assertEqual(state.like.enabled, true)
end)

test("volume needs canVolume, with a reason; Listen Along never locks it", function()
    local Player = FreshPlayer()
    local off = Player.ComputeControlState(ConnectedSnapshot({ canVolume = false }))
    assertEqual(off.volume.enabled, false)
    assertEqual(off.volume.disabledReason, "Volume needs a Spotify connection")
    local gone = Player.ComputeControlState(DisconnectedSnapshot())
    assertEqual(gone.volume.disabledReason, "Not connected to a source yet.")
    local listening = Player.ComputeControlState(ConnectedSnapshot(), LOCKED)
    assertEqual(listening.volume.enabled, true)
end)

test("queueEdit needs canQueueEdit and not a listening session", function()
    local Player = FreshPlayer()
    local ok = Player.ComputeControlState(ConnectedSnapshot())
    assertEqual(ok.queueEdit.enabled, true)
    assertEqual(ok.queueEdit.disabledReason, nil)
    local off = Player.ComputeControlState(ConnectedSnapshot({ canQueueEdit = false }))
    assertEqual(off.queueEdit.enabled, false)
    assertEqual(off.queueEdit.disabledReason, "Queue editing needs the Spotify extension")
    for _, together in ipairs({ LOCKED, LET_IN }) do
        local state = Player.ComputeControlState(ConnectedSnapshot(), together)
        assertEqual(state.queueEdit.enabled, false, "a listener cannot edit")
        assertEqual(state.queueEdit.disabledReason, "Listening with Host-Realm")
    end
    local gone = Player.ComputeControlState(DisconnectedSnapshot())
    assertEqual(gone.queueEdit.enabled, false)
    assertEqual(gone.queueEdit.disabledReason, "Not connected to a source yet.")
end)

test("StepVolume moves 5 percent and stays within 0..100", function()
    local Player = FreshPlayer()
    assertEqual(Player.StepVolume(0.7, 1), 75)
    assertEqual(Player.StepVolume(0.7, -1), 65)
    assertEqual(Player.StepVolume(0.98, 1), 100)
    assertEqual(Player.StepVolume(0.02, -1), 0)
    assertEqual(Player.StepVolume(nil, 1), 5, "unknown counts as 0")
end)

test("NextMute mutes with sound, restores from silence, and falls back to 50", function()
    local Player = FreshPlayer()
    local level, kept = Player.NextMute(70, nil)
    assertEqual(level, 0)
    assertEqual(kept, 70)
    level, kept = Player.NextMute(0, 70)
    assertEqual(level, 70, "restores")
    assertEqual(kept, nil)
    level = Player.NextMute(0, nil)
    assertEqual(level, 50, "nothing kept")
    level = Player.NextMute(0, 0)
    assertEqual(level, 50, "a kept 0 is no level")
end)

test("QueueMenuModel offers what applies to the row, and one greyed line when disabled", function()
    local Player = FreshPlayer()
    local on = { enabled = true }
    local function Ids(index, count, entry)
        local ids = {}
        for _, e in ipairs(Player.QueueMenuModel(index, count, entry)) do ids[#ids + 1] = e.id end
        return table.concat(ids, ",")
    end
    assertEqual(Ids(1, 3, on), "jump,down,remove,divider,clear", "first row: no next, no up")
    assertEqual(Ids(2, 3, on), "jump,next,up,down,remove,divider,clear")
    assertEqual(Ids(3, 3, on), "jump,next,up,remove,divider,clear", "last row: no down")
    assertEqual(Ids(1, 1, on), "jump,remove,divider,clear")
    local off = Player.QueueMenuModel(2, 3, { enabled = false, disabledReason = "why" })
    assertEqual(#off, 1)
    assertEqual(off[1].id, "note")
    assertEqual(off[1].label, "why")
    assertEqual(Player.QueueMenuModel(1, 3, on)[1].label, "Play now")
end)

test("not listening, or a missing or partial together table, changes nothing", function()
    local Player = FreshPlayer()
    local plain = Player.ComputeControlState(ConnectedSnapshot())
    for _, together in ipairs({ { listening = false, locked = true, host = "X" }, {}, false }) do
        local state = Player.ComputeControlState(ConnectedSnapshot(), together)
        for _, name in ipairs({ "play", "next", "prev", "seek", "like", "shuffle", "repeatMode", "volume" }) do
            assertEqual(state[name].enabled, plain[name].enabled, name)
            assertEqual(state[name].disabledReason, plain[name].disabledReason, name)
        end
    end
end)

test("a disconnected player keeps its own reason while listening", function()
    local Player = FreshPlayer()
    local state = Player.ComputeControlState(DisconnectedSnapshot(), LOCKED)
    assertEqual(state.play.enabled, false)
    assertEqual(state.play.disabledReason, "Not connected to a source yet.")
end)

test("TogetherRoute sends a let-in listener's transport to the session and blocks the rest", function()
    local Player = FreshPlayer()
    local route = Player.TogetherRoute
    assertEqual(select(1, route(nil, "Play")), "local", "no session")
    assertEqual(select(1, route({ listening = false }, "Play")), "local", "not listening")
    assertEqual(select(1, route(LOCKED, "Play")), "blocked")
    assertEqual(select(1, route(LOCKED, "Seek")), "blocked")
    assertEqual(select(1, route(LOCKED, "SetShuffle")), "blocked")
    assertEqual(select(1, route(LOCKED, "SetLike")), "local", "like is the listener's own")
    local mode, action = route(LET_IN, "Play")
    assertEqual(mode, "session")
    assertEqual(action, "resume")
    assertEqual(select(2, route(LET_IN, "Pause")), "pause")
    assertEqual(select(2, route(LET_IN, "Next")), "next")
    assertEqual(select(2, route(LET_IN, "Prev")), "previous")
    assertEqual(select(2, route(LET_IN, "Seek")), "seek")
    assertEqual(select(1, route(LET_IN, "SetShuffle")), "blocked")
    assertEqual(select(1, route(LET_IN, "SetRepeat")), "blocked")
    assertEqual(select(1, route(LET_IN, "SetLike")), "local")
    assertEqual(select(1, route(LET_IN, "PlayList")), "blocked", "a list would change this player only")
end)

test("QueueMenuStale: the held rows must be the revision and the song the menu opened on", function()
    local Player = FreshPlayer()
    local rows = { { title = "a", artist = "x" }, { title = "b", artist = "y" } }
    local held = Player.QueueMenuHold({ queueHeldRev = 7, queue = rows }, 2)
    assertEqual(held.rev, 7)
    assertEqual(held.title, "b")
    local same = { queueHeldRev = 7, queue = { { title = "a", artist = "x" }, { title = "b", artist = "y" } } }
    assertEqual(Player.QueueMenuStale(same, 2, held), false, "nothing moved")
    local moved = { queueHeldRev = 8, queue = { { title = "b", artist = "y" } } }
    assertEqual(Player.QueueMenuStale(moved, 2, held), true, "a new revision")
    local swapped = { queueHeldRev = 7, queue = { { title = "a", artist = "x" }, { title = "c", artist = "y" } } }
    assertEqual(Player.QueueMenuStale(swapped, 2, held), true, "another song at that row")
    local artist = { queueHeldRev = 7, queue = { { title = "a", artist = "x" }, { title = "b", artist = "z" } } }
    assertEqual(Player.QueueMenuStale(artist, 2, held), true, "another artist")
    local short = { queueHeldRev = 7, queue = { { title = "a", artist = "x" } } }
    assertEqual(Player.QueueMenuStale(short, 2, held), true, "the row is gone")
    assertEqual(Player.QueueMenuStale(short, 1, { rev = 7 }), false, "clear names no row")
end)

test("QueueEditAnswered: a new queue revision means Spotify changed the queue", function()
    local Player = FreshPlayer()
    assertEqual(Player.QueueEditAnswered(7, { queueRev = 7, queueHeldRev = 7 }), false)
    assertEqual(Player.QueueEditAnswered(7, { queueRev = 8, queueHeldRev = 7 }), true, "announced")
    assertEqual(Player.QueueEditAnswered(7, { queueRev = 7, queueHeldRev = 9 }), true, "rows arrived")
end)

test("WantedAfter: while suppressed a Show or Hide only changes what is wanted", function()
    local Player = FreshPlayer()
    assertEqual(Player.WantedAfter(false, "Show"), true, "Show wants it shown")
    assertEqual(Player.WantedAfter(true, "Hide"), false, "Hide wants it hidden")
    assertEqual(Player.WantedAfter(true, "Show"), true)
    assertEqual(Player.WantedAfter(false, "Hide"), false)
    assertEqual(Player.WantedAfter(true, "Other"), true, "any other call leaves it")
    assertEqual(Player.WantedAfter(nil, "Other"), false, "nothing recorded is not wanted")
end)

test("suppressed player: Show then unsuppress ends shown, Hide then unsuppress ends hidden", function()
    local Player = FreshPlayer()
    assertEqual(Player.IsSuppressed(), false, "starts not suppressed")
    Player.SetSuppressed(true, 0)
    assertEqual(Player.IsSuppressed(), true)
    assertEqual(Player.IsShown(), false)
    assertEqual(Player.IsVisible(), false)
    Player.Show() -- recorded only: the panel is not built while suppressed
    assertEqual(Player.GetFrame(), nil, "Show while suppressed builds nothing")
    assertEqual(Player.IsShown(), false, "still not shown while suppressed")
    assertEqual(Player.WantedShown(), true, "the Show was recorded")
    Player.Hide()
    assertEqual(Player.WantedShown(), false, "the Hide was recorded, not applied")
    Player.SetSuppressed(false, 0)
    assertEqual(Player.IsSuppressed(), false)
    assertEqual(Player.GetFrame(), nil, "wanted hidden: nothing is built on the way back")
end)

test("suppressed player: Toggle asks the full player to close, and only when it can", function()
    local Player, ns = FreshPlayerWithDB()
    Player.SetSuppressed(true)
    Player.Toggle() -- no ns.FullPlayer: nothing happens, no error
    local closed = 0
    ns.FullPlayer = { Close = function() closed = closed + 1 end }
    Player.Toggle()
    assertEqual(closed, 1, "Close called once")
    assertEqual(Player.WantedShown(), false, "Toggle records nothing")
    ns.FullPlayer = {}
    Player.Toggle() -- no Close function: nothing happens
    assertEqual(closed, 1)
end)

test("GetRect is nil and builds nothing while the panel was never built", function()
    local Player = FreshPlayer()
    assertEqual(Player.GetRect(), nil)
    assertEqual(Player.GetFrame(), nil)
end)

test("SetSuppressed with the same value twice changes nothing", function()
    local Player = FreshPlayer()
    Player.SetSuppressed(true, 0)
    Player.Show()
    Player.SetSuppressed(true, 0)
    assertEqual(Player.WantedShown(), true, "a repeated suppress keeps the record")
end)

-- ============================================================================
-- Player.Control: the public alias of the dispatcher the buttons use
-- ============================================================================

local function ControlRig(together, strict)
    local Player, ns = FreshPlayerWithDB()
    local calls, asked = {}, {}
    ns.Link = {
        Controls = setmetatable({}, { __index = function(_, name)
            if strict then return nil end
            return function(...) calls[#calls + 1] = { name = name, args = { ... } } end
        end }),
        TogetherWire = {
            PlayerState = function() return together end,
            Session = function()
                return { Control = function(_, action, ...)
                    asked[#asked + 1] = { action = action, args = { ... } }
                end }
            end,
        },
    }
    return Player, calls, asked
end

test("Control reaches the link's control of that name with the same arguments", function()
    local Player, calls = ControlRig(nil)
    Player.Control("SetShuffle", true)
    Player.Control("Seek", 42)
    assertEqual(#calls, 2, "two commands")
    assertEqual(calls[1].name, "SetShuffle")
    assertEqual(calls[1].args[1], true)
    assertEqual(calls[2].name, "Seek")
    assertEqual(calls[2].args[1], 42)
end)

test("Control routes like the small player while listening: blocked, or asked of the host", function()
    local Player, calls, asked = ControlRig(LOCKED)
    Player.Control("Next")
    Player.Control("SetShuffle", true)
    assertEqual(#calls, 0, "nothing runs locally")
    assertEqual(#asked, 0, "and nothing goes to the host")
    local Let, letCalls, letAsked = ControlRig(LET_IN)
    Let.Control("Seek", 10)
    Let.Control("SetShuffle", true)
    assertEqual(#letCalls, 0, "nothing runs locally")
    assertEqual(#letAsked, 1, "only what the host allows is asked")
    assertEqual(letAsked[1].action, "seek")
    assertEqual(letAsked[1].args[1], 10)
    local Like, likeCalls = ControlRig(LOCKED)
    Like.Control("SetLike", true)
    assertEqual(#likeCalls, 1, "like is the listener's own")
end)

test("Control refuses a name the link does not know the way the dispatcher does", function()
    local Player = ControlRig(nil, true)
    assertEqual(pcall(Player.Control, "Bogus"), false, "an unknown control is an error, as in the dispatcher")
    local Locked = ControlRig(LOCKED, true)
    assertEqual(pcall(Locked.Control, "Bogus"), true, "while listening it is simply blocked")
end)

test("the level a mute kept is one value that another view can read and set", function()
    local Player = ControlRig(nil, true)
    assertEqual(Player.GetMuteMemory(), nil, "nothing kept at first")
    Player.SetMuteMemory(70)
    assertEqual(Player.GetMuteMemory(), 70, "kept")
    Player.SetMuteMemory(nil)
    assertEqual(Player.GetMuteMemory(), nil, "dropped")
end)

test("WantsCompanionCheck: not asked while connected, in the demo or while loading", function()
    local Player = FreshPlayer()
    assertEqual(Player.WantsCompanionCheck({ connected = false }, false), true, "disconnected")
    assertEqual(Player.WantsCompanionCheck(nil, false), true, "no snapshot")
    assertEqual(Player.WantsCompanionCheck({ connected = true }, false), false, "connected")
    assertEqual(Player.WantsCompanionCheck({ connected = false }, true), false, "demo")
    assertEqual(Player.WantsCompanionCheck({ connected = false, syncing = true }, false), false, "loading")
end)

test("ShouldRunCompanionTicker: only for a visible button on a shown player", function()
    local Player = FreshPlayer()
    assertEqual(Player.ShouldRunCompanionTicker(true, true), true, "shown and offered")
    assertEqual(Player.ShouldRunCompanionTicker(true, false), false, "player hidden")
    assertEqual(Player.ShouldRunCompanionTicker(false, true), false, "not offered")
end)
