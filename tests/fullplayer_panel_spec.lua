-- tests/fullplayer_panel_spec.lua -- spec for the full player's right-hand panel model.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function Load()
    local ns = {}
    local root = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/Logic/"
    assert(loadfile(root .. "Layout.lua"))("WoWify_FullPlayer", ns)
    assert(loadfile(root .. "Panel.lua"))("WoWify_FullPlayer", ns)
    return ns.Panel, ns.Layout
end

test("a new model is open on Now playing; saved choices are read; nonsense falls back", function()
    local P = Load()
    local m = P.New({})
    assertEqual(m:IsOpen(), true); assertEqual(m:View(), "now")
    m = P.New({ panelOpen = false, panelView = "lyrics" })
    assertEqual(m:IsOpen(), false); assertEqual(m:View(), "lyrics")
    assertEqual(P.New({ panelView = "nope" }):View(), "now")
end)

test("a press opens, switches, and closes on the view already shown; the choice is saved", function()
    local P = Load()
    local db = { panelOpen = false }
    local m = P.New(db)
    assertEqual(m:Press("queue"), true)
    assertEqual(db.panelOpen, true); assertEqual(db.panelView, "queue")
    assertEqual(m:Press("lyrics"), true); assertEqual(m:View(), "lyrics"); assertEqual(m:IsOpen(), true)
    assertEqual(m:Press("lyrics"), true); assertEqual(m:IsOpen(), false)
    assertEqual(db.panelView, "lyrics", "the view is remembered while closed")
    assertEqual(m:Press("nope"), false)
    assertEqual(m:Close(), false, "already closed")
end)

test("what is shown and what the link is told follow the open view and the room", function()
    local P, Layout = Load()
    local m = P.New({ panelView = "queue" })
    local wide, narrow = Layout.Compute(1180, 720, true), Layout.Compute(900, 720, true)
    assertEqual(P.Shown(m, wide), true); assertEqual(P.Shown(m, narrow), false)
    assertEqual(P.ShowsQueue(m, wide), true); assertEqual(P.ShowsLyrics(m, wide), false)
    assertEqual(P.ShowsQueue(m, narrow), false)
    m:Press("now"); assertEqual(P.ShowsQueue(m, wide), true, "Now playing names the next song")
    m:Press("lyrics"); assertEqual(P.ShowsLyrics(m, wide), true); assertEqual(P.ShowsQueue(m, wide), false)
    m:Press("lyrics"); assertEqual(P.ShowsLyrics(m, wide), false, "closed")
end)

test("a bar button is lit for the view on screen and greyed with a reason when there is no room", function()
    local P, Layout = Load()
    local m = P.New({ panelView = "queue" })
    local wide, narrow = Layout.Compute(1180, 720, true), Layout.Compute(900, 720, true)
    local b = P.ButtonState(m, wide, "queue")
    assertEqual(b.active, true); assertEqual(b.enabled, true); assertEqual(b.reasonKey, nil)
    assertEqual(P.ButtonState(m, wide, "now").active, false)
    b = P.ButtonState(m, narrow, "queue")
    assertEqual(b.active, false); assertEqual(b.enabled, false); assertEqual(b.reasonKey, "FULLPLAYER_PANEL_NO_ROOM")
end)
