-- tests/browser_spec.lua -- spec for the pure parts of addon/WoWify/UI/Browser.lua
-- (the Playlists window): which side of the player it opens on, and what each
-- display row says. The window itself is frame assembly and is checked in the
-- UIForever simulator and in game.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local function FreshBrowser()
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Player.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Browser.lua"))("WoWify", ns)
    return ns.Browser, ns
end

test("DetailMeta says what an opened list is, whose it is and how many songs it holds", function()
    local Browser, ns = FreshBrowser()
    local P = ns.Link.Protocol
    assertEqual(Browser.DetailMeta({ kind = P.ROW_ALBUM, sub = "Deep Anvil", total = 12 }),
        "Album - Deep Anvil - 12 songs")
    assertEqual(Browser.DetailMeta({ kind = P.ROW_PLAYLIST, sub = "", total = 1 }), "Playlist - 1 song")
    assertEqual(Browser.DetailMeta({ kind = P.ROW_COMPILATION, sub = "Deep Anvil", total = 0 }),
        "Compilation - Deep Anvil")
    assertEqual(Browser.DetailMeta({ kind = P.ROW_PLAYLIST, sub = "Someone", total = 0 }), "Playlist - Someone")
    assertEqual(Browser.DetailMeta({ kind = P.ROW_LIKED, sub = "x", total = 300 }), "300 songs", "Liked Songs")
    assertEqual(Browser.DetailMeta(nil), "")
end)

test("DetailMeta labels every release of an artist's page as an album, except a compilation", function()
    local Browser, ns = FreshBrowser()
    local P = ns.Link.Protocol
    assertEqual(Browser.DetailMeta({ kind = P.ROW_SINGLE, sub = "Band", total = 3 }), "Album - Band - 3 songs")
    assertEqual(Browser.DetailMeta({ kind = P.ROW_APPEARS_ON, sub = "Band", total = 3 }), "Album - Band - 3 songs")
    assertEqual(Browser.DetailMeta({ kind = P.ROW_COMPILATION, sub = "Band", total = 3 }),
        "Compilation - Band - 3 songs")
end)

test("the opened list's header height is shared by the windows that draw it", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.Metrics().detailHeaderHeight, 76)
end)

-- ============================================================================
-- Browser.Side
-- ============================================================================

test("the window goes on the right when it fits there", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.Side(100, 420, 1920, 380, 8), "RIGHT")
    assertEqual(Browser.Side(100, 420, 808, 380, 8), "RIGHT", "exactly fitting counts as fitting")
end)

test("the window hangs from the player's top unless that runs off the bottom of the screen", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.Edge(900, 460), "TOP")
    assertEqual(Browser.Edge(460, 460), "TOP", "exactly fitting counts as fitting")
    assertEqual(Browser.Edge(300, 460), "BOTTOM", "a player low on screen: grow upward")
    assertEqual(Browser.Edge(nil, 460), "TOP", "unknown keeps the default")
end)

test("the window goes on the left when the right side would run off screen", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.Side(1500, 1820, 1920, 380, 8), "LEFT")
    assertEqual(Browser.Side(388, 708, 1000, 380, 8), "LEFT", "exactly fitting on the left")
end)

test("the window stays on the right when neither side has room", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.Side(300, 620, 900, 380, 8), "RIGHT")
end)

test("an unknown position keeps the right-hand default", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.Side(nil, nil, 1920, 380, 8), "RIGHT")
    assertEqual(Browser.Side(1500, 1800, nil, 380, 8), "RIGHT")
    assertEqual(Browser.Side(1500, 1900, 1920, 380, nil), "LEFT", "no gap counts as zero")
end)

-- ============================================================================
-- Saved position: default vs saved placement, rect <-> saved, clamping
-- ============================================================================

test("a saved position needs two finite numbers, anything else means no saved position", function()
    local Browser = FreshBrowser()
    local x, y = Browser.SavedPosition({ x = 12, y = -30 })
    assertEqual(x, 12, "x")
    assertEqual(y, -30, "y")
    assertEqual(Browser.SavedPosition(nil), nil, "nil")
    assertEqual(Browser.SavedPosition("x"), nil, "not a table")
    assertEqual(Browser.SavedPosition({ x = 1 }), nil, "missing y")
    assertEqual(Browser.SavedPosition({ x = "1", y = 2 }), nil, "string x")
    assertEqual(Browser.SavedPosition({ x = 0 / 0, y = 2 }), nil, "NaN")
    assertEqual(Browser.SavedPosition({ x = 1, y = math.huge }), nil, "infinite")
end)

test("with no saved position the window takes the default placement beside the player", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.PlacementMode(nil), "default")
    assertEqual(Browser.PlacementMode({}), "default", "a malformed record is no position")
    assertEqual(Browser.PlacementMode({ x = 5, y = 5 }), "saved")
    assertEqual(Browser.PlacementMode({ x = 0, y = 0 }), "saved", "the exact centre is a real position")
end)

test("a window rect becomes an offset from the screen centre, and keeps it at any scale", function()
    local Browser = FreshBrowser()
    -- 380 x 460 window whose rect is 100..480 x 200..660 on a 1920 x 1080 screen.
    local saved = Browser.RectToSaved(100, 200, 480, 660, 1, 1920, 1080)
    assertEqual(saved.x, 290 - 960, "x")
    assertEqual(saved.y, 430 - 540, "y")
    -- At scale 0.5 the same rect numbers are half as far from the origin on screen.
    local scaled = Browser.RectToSaved(100, 200, 480, 660, 0.5, 1920, 1080)
    assertEqual(scaled.x, 145 - 960, "scaled x")
    assertEqual(scaled.y, 215 - 540, "scaled y")
end)

test("a frame that has never been laid out gives nothing to save", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.RectToSaved(nil, 200, 480, 660, 1, 1920, 1080), nil)
    assertEqual(Browser.RectToSaved(100, 200, 480, nil, 1, 1920, 1080), nil)
end)

test("a saved position comes back as the same place, in the window's own scale", function()
    local Browser = FreshBrowser()
    local saved = Browser.RectToSaved(600, 300, 980, 760, 1, 1920, 1080)
    local x, y = Browser.SavedToOffset(saved, 380, 460, 1, 1920, 1080)
    assertEqual(x, saved.x, "x at scale 1")
    assertEqual(y, saved.y, "y at scale 1")
    local x2, y2 = Browser.SavedToOffset(saved, 380, 460, 2, 1920, 1080)
    assertEqual(x2, saved.x / 2, "x at scale 2")
    assertEqual(y2, saved.y / 2, "y at scale 2")
end)

test("a saved position off the screen is pulled back so the whole window shows", function()
    local Browser = FreshBrowser()
    -- Far to the right and top of a 1000 x 800 screen: the window's right and top
    -- edges end up on the screen's edges.
    local x, y = Browser.SavedToOffset({ x = 5000, y = 5000 }, 380, 460, 1, 1000, 800)
    assertEqual(x, 500 - 190, "right edge on the screen edge")
    assertEqual(y, 400 - 230, "top edge on the screen edge")
    local lx, ly = Browser.SavedToOffset({ x = -5000, y = -5000 }, 380, 460, 1, 1000, 800)
    assertEqual(lx, -500 + 190, "left edge on the screen edge")
    assertEqual(ly, -400 + 230, "bottom edge on the screen edge")
end)

test("no saved position gives no offset", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.SavedToOffset(nil, 380, 460, 1, 1920, 1080), nil)
    assertEqual(Browser.SavedToOffset({ x = "a" }, 380, 460, 1, 1920, 1080), nil)
end)

-- ============================================================================
-- Browser.RowTexts
-- ============================================================================

test("a song row is its name, its artist and its length", function()
    local Browser = FreshBrowser()
    local t = Browser.RowTexts({ type = "track", track = 0, title = "Song", artist = "Band", duration = 211 })
    assertEqual(t.layout, "two")
    assertEqual(t.top, "Song")
    assertEqual(t.bottom, "Band")
    assertEqual(t.right, "3:31")
end)

test("a song with no known length has nothing on the right", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.RowTexts({ type = "track", title = "S", artist = "A" }).right, "")
    assertEqual(Browser.RowTexts({ type = "track", title = "S", artist = "A", duration = 0 }).right, "")
end)

test("a playlist row shows its name and its song count, singular handled", function()
    local Browser, ns = FreshBrowser()
    local P = ns.Link.Protocol
    local many = Browser.RowTexts({ type = "index", kind = P.ROW_PLAYLIST, name = "Mix", count = 12 })
    assertEqual(many.top, "Mix")
    assertEqual(many.bottom, "12 songs")
    assertEqual(many.right, "")
    local one = Browser.RowTexts({ type = "index", kind = P.ROW_PLAYLIST, name = "Solo", count = 1 })
    assertEqual(one.bottom, "1 song")
end)

test("an album row shows its artist", function()
    local Browser, ns = FreshBrowser()
    local P = ns.Link.Protocol
    local t = Browser.RowTexts({ type = "index", kind = P.ROW_ALBUM, name = "Record", sub = "Band", count = 9 })
    assertEqual(t.top, "Record")
    assertEqual(t.bottom, "Band")
    assertEqual(t.right, "")
end)

test("a playlist of unknown size falls back to its sub text, or nothing", function()
    local Browser, ns = FreshBrowser()
    local P = ns.Link.Protocol
    local named = Browser.RowTexts({ type = "index", kind = P.ROW_PLAYLIST, name = "X", sub = "by Me", count = 0 })
    assertEqual(named.bottom, "by Me")
    assertEqual(Browser.RowTexts({ type = "index", kind = P.ROW_PLAYLIST, name = "X", count = 0 }).bottom, "")
end)

test("the demo's playlists, which have no row type, read like playlist rows", function()
    local Browser = FreshBrowser()
    local t = Browser.RowTexts({ name = "Demo", trackCount = 3 })
    assertEqual(t.layout, "two")
    assertEqual(t.top, "Demo")
    assertEqual(t.bottom, "3 songs")
    assertEqual(t.right, "")
end)

test("section headings and status rows are one line", function()
    local Browser, ns = FreshBrowser()
    local P = ns.Link.Protocol
    local recent = Browser.RowTexts({ type = "header", kind = P.ROW_RECENT })
    assertEqual(recent.layout, "single")
    assertEqual(recent.role, "heading")
    assertEqual(recent.top, "Recently played")
    assertEqual(Browser.RowTexts({ type = "header", kind = P.ROW_PLAYLIST }).top, "Playlists")
    assertEqual(Browser.RowTexts({ type = "header", kind = P.ROW_ALBUM }).top, "Albums")
    local loading = Browser.RowTexts({ type = "loading" })
    assertEqual(loading.layout, "single")
    assertEqual(loading.role, "status")
    assertEqual(loading.top, "Loading...")
    assertEqual(Browser.RowTexts({ type = "failed" }).top, "Could not load this list.")
    assertEqual(Browser.RowTexts({ type = "failed" }).bottom, "")
end)

-- ============================================================================
-- Play button width and the cut-text tooltip
-- ============================================================================

test("the Play button grows with its text and never drops below the minimum", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.PlayButtonWidth(0), 52)
    assertEqual(Browser.PlayButtonWidth(20), 52, "a short word keeps the minimum")
    assertEqual(Browser.PlayButtonWidth(50), 74, "50 of text plus 12 either side")
    assertEqual(Browser.PlayButtonWidth(50.2), 75, "rounded up so the text is never squeezed")
    assertEqual(Browser.PlayButtonWidth(nil), 52, "an unknown width keeps the minimum")
end)

test("a row whose text fits has no tooltip", function()
    local Browser = FreshBrowser()
    local texts = { layout = "two", role = "name", top = "Song", bottom = "Artist", right = "" }
    assertEqual(Browser.CutTooltip(texts, 100, 80, 200), nil)
    assertEqual(Browser.CutTooltip(texts, 200, 200, 200), nil, "exactly fitting counts as fitting")
end)

test("a cut top or bottom line gives the whole row as the tooltip", function()
    local Browser = FreshBrowser()
    local texts = { layout = "two", role = "name", top = "A very long song title", bottom = "Artist", right = "" }
    assertEqual(Browser.CutTooltip(texts, 300, 40, 200), "A very long song title / Artist")
    assertEqual(Browser.CutTooltip(texts, 100, 260, 200), "A very long song title / Artist")
end)

test("a cut line without a second line gives just the first, and an unknown box gives nothing", function()
    local Browser = FreshBrowser()
    local lone = { layout = "two", role = "name", top = "Long name", bottom = "", right = "" }
    assertEqual(Browser.CutTooltip(lone, 300, 0, 200), "Long name")
    local single = { layout = "single", role = "status", top = "Loading...", bottom = "", right = "" }
    assertEqual(Browser.CutTooltip(single, 300, 999, 200), "Loading...", "a single-line row ignores the bottom width")
    assertEqual(Browser.CutTooltip(single, 100, 999, 200), nil)
    assertEqual(Browser.CutTooltip(lone, 300, 0, nil), nil)
    assertEqual(Browser.CutTooltip(lone, 300, 0, 0), nil)
end)

-- ============================================================================
-- Index row covers
-- ============================================================================

test("an index row shows its cover file; no number, 0 and other rows show none", function()
    local Browser, ns = FreshBrowser()
    local P = ns.Link.Protocol
    assertEqual(Browser.CoverPath({ type = "index", kind = P.ROW_PLAYLIST, art = 9 }),
        "Interface\\AddOns\\WoWify\\art\\a009", "a cover")
    assertEqual(Browser.CoverPath({ type = "index", kind = P.ROW_PLAYLIST }), nil, "no answer yet")
    assertEqual(Browser.CoverPath({ type = "index", kind = P.ROW_PLAYLIST, art = 0 }), nil, "final none")
    assertEqual(Browser.CoverPath({ type = "track", art = 9 }), nil, "a song row")
    assertEqual(Browser.CoverPath({ name = "Demo" }), nil, "a demo row")
    assertEqual(Browser.CoverPath(nil), nil, "nothing")
    local path, isIcon = Browser.CoverPath({ type = "index", kind = P.ROW_LIKED })
    assertEqual(path, "Interface\\AddOns\\WoWify\\media\\heart", "Liked Songs shows the heart")
    assertEqual(isIcon, true, "and says it is an icon")
    local _, coverIsIcon = Browser.CoverPath({ type = "index", kind = P.ROW_ALBUM, art = 9 })
    assertEqual(coverIsIcon, nil, "a cover is not an icon")
end)

test("a row's cover is its cell of the sheet", function()
    local Browser = FreshBrowser()
    local function cell(item) return { Browser.CoverRect(item, nil) } end
    assertEqual(table.concat(cell(0), " "), "0 0.25 0 0.25", "the first cell is the top left")
    assertEqual(table.concat(cell(3), " "), "0.75 1 0 0.25", "the end of the first row")
    assertEqual(table.concat(cell(4), " "), "0 0.25 0.25 0.5", "the second row")
    assertEqual(table.concat(cell(15), " "), "0.75 1 0.75 1", "the last cell")
    assertEqual(table.concat(cell(21), " "), "0.25 0.5 0.25 0.5", "row 21 is cell 5 of the next sheet")
    assertEqual(table.concat({ Browser.CoverRect(nil, nil) }, " "), "0 1 0 1", "no item: the whole picture")
end)

test("CoverRect with no cell is the old position by row", function()
    local Browser = FreshBrowser()
    local function rect(item) return table.concat({ Browser.CoverRect(item, nil) }, " ") end
    assertEqual(rect(0), "0 0.25 0 0.25", "item 0 is cell 0")
    assertEqual(rect(5), "0.25 0.5 0.25 0.5", "item 5 is cell 5")
    assertEqual(rect(16), "0 0.25 0 0.25", "item 16 is cell 0 of the next sheet")
    assertEqual(rect(17), "0.25 0.5 0 0.25", "item 17 is cell 1")
end)

test("CoverRect with a cell uses the cell", function()
    local Browser = FreshBrowser()
    local function rect(item, cell) return table.concat({ Browser.CoverRect(item, cell) }, " ") end
    assertEqual(rect(5, 3), "0.75 1 0 0.25", "the cell, not the row's place")
    assertEqual(rect(5, 255), "0 1 0 1", "255 is the whole picture")
    assertEqual(rect(5, 16), "0 1 0 1", "a number past the sheet is the whole picture")
end)

test("CoverRect without a number item is the whole picture", function()
    local Browser = FreshBrowser()
    assertEqual(table.concat({ Browser.CoverRect(nil, nil) }, " "), "0 1 0 1", "no item")
    assertEqual(table.concat({ Browser.CoverRect("x", nil) }, " "), "0 1 0 1", "not a number")
end)

test("the art files to load ahead are the new ones the rows name, each once", function()
    local Browser = FreshBrowser()
    local rows = { { art = 3 }, { art = 3 }, { art = 0 }, {}, { art = 7 }, { art = 300 }, { art = 4 } }
    local fresh = Browser.NewArtFiles(rows, { [4] = true })
    assertEqual(table.concat(fresh, ","), "3,7", "known, repeated, zero, none and out of range files are left out")
    assertEqual(#Browser.NewArtFiles(nil, {}), 0, "no rows")
end)

test("the cover square is the row height less the inset on both sides", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.CoverSize(40, 4), 32)
    assertEqual(Browser.CoverSize(40, 0), 40)
    assertEqual(Browser.CoverSize(6, 4), 0, "never negative")
    assertEqual(Browser.CoverSize(nil, nil), 0)
end)

test("every index row's text starts after the cover square, other rows keep the padding", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.TextLeft({ type = "index" }, 6, 32, 8), 46, "an index row, cover or not")
    assertEqual(Browser.TextLeft({ type = "index", art = 4 }, 6, 32, 8), 46, "same with a cover")
    assertEqual(Browser.TextLeft({ type = "track" }, 6, 32, 8), 6, "a song row")
    assertEqual(Browser.TextLeft({ type = "header" }, 6, 32, 8), 6, "a heading")
    assertEqual(Browser.TextLeft({ name = "Demo" }, 6, 32, 8), 6, "a demo row")
end)

test("ArtFilesUsed is the highest cover file number seen, from the playing cover and from rows", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.ArtFilesUsed(), 0, "none yet")
    Browser.NoteArt(5)
    assertEqual(Browser.ArtFilesUsed(), 5, "the playing cover")
    Browser.NoteArt(3)
    assertEqual(Browser.ArtFilesUsed(), 5, "a lower number does not lower it")
    Browser.NoteArt(0)
    Browser.NoteArt(300)
    Browser.NoteArt(nil)
    Browser.NoteArt("9")
    assertEqual(Browser.ArtFilesUsed(), 5, "numbers that name no file are ignored")
    Browser.PreloadArtFiles({ { art = 7 }, { art = 12 }, {}, { art = 9 } })
    assertEqual(Browser.ArtFilesUsed(), 12, "row covers feed it too")
    Browser.PreloadArtFiles(nil)
    assertEqual(Browser.ArtFilesUsed(), 12, "no rows change nothing")
end)

test("the playing cover's file number reaches ArtFilesUsed through State", function()
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Player.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Browser.lua"))("WoWify", ns)
    ns.State.Set({ artSlot = 41 })
    assertEqual(ns.Browser.ArtFilesUsed(), 41, "state")
    ns.State.Set({ artSlot = 8 })
    assertEqual(ns.Browser.ArtFilesUsed(), 41, "a lower file does not lower it")
end)

-- ============================================================================
-- Song row covers
-- ============================================================================

test("CellRect is the cell of a sheet counted from the top left, the whole picture otherwise", function()
    local Browser, ns = FreshBrowser()
    local function rect(cell, side) return table.concat({ Browser.CellRect(cell, side) }, " ") end
    assertEqual(rect(0, 4), "0 0.25 0 0.25", "the first cell")
    assertEqual(rect(5, 4), "0.25 0.5 0.25 0.5", "cell 5 is column 1 of row 1")
    assertEqual(rect(15, 4), "0.75 1 0.75 1", "the last cell")
    assertEqual(rect(ns.Link.Protocol.CELL_WHOLE, 4), "0 1 0 1", "the whole file")
    assertEqual(rect(nil, 4), "0 1 0 1", "no cell")
    assertEqual(rect(16, 4), "0 1 0 1", "a cell past the sheet")
    assertEqual(rect(-1, 4), "0 1 0 1", "a negative cell")
    assertEqual(rect(2, nil), "0 1 0 1", "no side")
end)

test("CoverSpec is one cached table per file and cell, nil for a file that names none", function()
    local Browser, ns = FreshBrowser()
    local whole = ns.Link.Protocol.CELL_WHOLE
    local a = Browser.CoverSpec(9, 5)
    assertEqual(a.path, "Interface\\AddOns\\WoWify\\art\\a009")
    assertEqual(table.concat({ a.left, a.right, a.top, a.bottom }, " "), "0.25 0.5 0.25 0.5")
    assertEqual(rawequal(a, Browser.CoverSpec(9, 5)), true, "the same table the second time")
    assertEqual(rawequal(a, Browser.CoverSpec(9, 6)), false, "another cell is another spec")
    assertEqual(rawequal(a, Browser.CoverSpec(10, 5)), false, "another file is another spec")
    local w = Browser.CoverSpec(9, whole)
    assertEqual(table.concat({ w.left, w.right, w.top, w.bottom }, " "), "0 1 0 1", "a whole-file cover")
    assertEqual(rawequal(w, Browser.CoverSpec(9, whole)), true, "cached too")
    assertEqual(Browser.CoverSpec(0, 0), nil, "file 0 is no picture")
    assertEqual(Browser.CoverSpec(nil, 0), nil, "no file")
    assertEqual(Browser.CoverSpec(256, 0), nil, "past the pool")
end)

test("a song row's cover spec comes from its file and cell, nothing for any other row", function()
    local Browser = FreshBrowser()
    local spec = Browser.TrackCoverSpec({ type = "track", art = 4, cell = 2 })
    assertEqual(rawequal(spec, Browser.CoverSpec(4, 2)), true)
    assertEqual(Browser.TrackCoverSpec({ type = "track" }), nil, "not answered yet")
    assertEqual(Browser.TrackCoverSpec({ type = "track", art = 0, cell = 0 }), nil, "no picture")
    assertEqual(Browser.TrackCoverSpec({ type = "index", art = 4, cell = 2 }), nil, "an index row")
    assertEqual(Browser.TrackCoverSpec(nil), nil)
end)

test("a song row keeps room for the picture only when its list has pictures", function()
    local Browser = FreshBrowser()
    assertEqual(Browser.TextLeft({ type = "track", room = true }, 6, 32, 8), 46, "with room")
    assertEqual(Browser.TextLeft({ type = "track", room = true, art = 0 }, 6, 32, 8), 46, "room without a picture")
    assertEqual(Browser.TextLeft({ type = "track", room = false }, 6, 32, 8), 6, "room false")
    assertEqual(Browser.TextLeft({ type = "track" }, 6, 32, 8), 6, "no room")
    assertEqual(Browser.TextLeft({ type = "header", room = true }, 6, 32, 8), 6, "only song rows")
end)

local function FakeCoverButton()
    local log = {}
    local function Note(name) return function(_, ...) log[#log + 1] = name .. ":" .. table.concat({ ... }, ",") end end
    local cover = {}
    local methods = { "SetTexture", "SetTexCoord", "SetVertexColor", "SetSize", "ClearAllPoints", "Show", "Hide" }
    for _, name in ipairs(methods) do
        cover[name] = Note(name)
    end
    cover.SetPoint = function(_, point, _, rel, x, y)
        log[#log + 1] = "SetPoint:" .. table.concat({ point, rel, x, y }, ",")
    end
    return { BrowserCover = cover }, log
end

local function Count(log, name)
    local n = 0
    for _, entry in ipairs(log) do
        if entry:sub(1, #name + 1) == name .. ":" then n = n + 1 end
    end
    return n
end

test("binding the same song cover again sets nothing again", function()
    local Browser = FreshBrowser()
    local button, log = FakeCoverButton()
    local row = { type = "track", art = 9, cell = 5, room = true }
    Browser.BindTrackCover(button, row, 32)
    assertEqual(Count(log, "SetTexture"), 1, "set once")
    assertEqual(Count(log, "SetTexCoord"), 1)
    assertEqual(Count(log, "Show"), 1)
    Browser.BindTrackCover(button, { type = "track", art = 9, cell = 5, room = true }, 32)
    Browser.BindTrackCover(button, row, 32)
    assertEqual(Count(log, "SetTexture"), 1, "no new SetTexture for an unchanged cover")
    assertEqual(Count(log, "SetTexCoord"), 1, "no new SetTexCoord")
    assertEqual(Count(log, "SetSize"), 1, "no new size")
    assertEqual(Count(log, "SetPoint"), 1, "no new anchor")
    assertEqual(Count(log, "SetVertexColor"), 1)
end)

test("another cell of the same file moves the texture coordinates only", function()
    local Browser = FreshBrowser()
    local button, log = FakeCoverButton()
    Browser.BindTrackCover(button, { type = "track", art = 9, cell = 5, room = true }, 32)
    Browser.BindTrackCover(button, { type = "track", art = 9, cell = 6, room = true }, 32)
    assertEqual(Count(log, "SetTexture"), 1, "the file is the same")
    assertEqual(Count(log, "SetTexCoord"), 2)
    Browser.BindTrackCover(button, { type = "track", art = 10, cell = 6, room = true }, 32)
    assertEqual(Count(log, "SetTexture"), 2, "another file")
end)

test("a song row without a picture shows its square empty, once, and a picture replaces it", function()
    local Browser = FreshBrowser()
    local button, log = FakeCoverButton()
    Browser.BindTrackCover(button, { type = "track", art = 9, cell = 1, room = true }, 32)
    Browser.BindTrackCover(button, { type = "track", room = true }, 32)
    assertEqual(log[#log], "Hide:", "hidden when the next song has no picture yet")
    assertEqual(Count(log, "SetTexture"), 2, "the old texture is let go")
    local before = #log
    Browser.BindTrackCover(button, { type = "track", art = 0, cell = 0, room = true }, 32)
    Browser.BindTrackCover(button, { type = "track", room = true }, 32)
    assertEqual(#log, before, "empty after empty touches nothing")
    Browser.BindTrackCover(button, { type = "track", art = 9, cell = 1, room = true }, 32)
    assertEqual(log[#log], "Show:", "and the picture shows when it arrives")
end)

test("a row first drawn as another kind does not leave its cover showing under a song without one", function()
    local Browser = FreshBrowser()
    local button, log = FakeCoverButton()
    button.BrowserCoverSpec = nil -- what drawing an index row leaves
    Browser.BindTrackCover(button, { type = "track", room = true }, 32)
    assertEqual(log[#log], "Hide:", "hidden even though nothing was tracked before")
end)

test("the song holder loads the files the open list names and counts them as used", function()
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Player.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Browser.lua"))("WoWify", ns)
    local Browser = ns.Browser
    local rows = { { art = 3, cell = 0 }, { art = 3, cell = 1 }, { art = 0, cell = 0 }, {}, { art = 7, cell = 2 } }
    assertEqual(table.concat(Browser.NewArtFiles(rows, {}), ","), "3,7", "each file once, in row order")
    assertEqual(table.concat(Browser.NewArtFiles(rows, {}, nil, { 2, 5 }), ","), "3,7", "only the rows named")
    assertEqual(table.concat(Browser.NewArtFiles(rows, {}, nil, { 3, 4 }), ","), "", "rows not named are not read")
    ns.State.Set({ openList = { item = 0, rows = rows, total = 5, songArt = true } })
    assertEqual(Browser.ArtFilesUsed(), 7, "the open list's files are counted")
    local open = { item = 0, rows = { { art = 12, cell = 0 } }, songArt = true }
    ns.State.Set({ search = { rev = 1, rows = {}, open = open } })
    assertEqual(Browser.ArtFilesUsed(), 12, "so are the search's")
    Browser.ForgetSongArt()
    Browser.ForgetSongArt()
    Browser.PreloadSongArt(nil)
    Browser.PreloadSongArt(rows)
    assertEqual(Browser.ArtFilesUsed(), 12, "a second call changes nothing")
end)

test("the Playlists window reports the last visible row under its own name", function()
    local Browser, ns = FreshBrowser()
    local calls = {}
    ns.State = { Get = function() return { libraryRev = 3 } end }
    ns.Panes = { List = { LoadedRowsUpTo = function(_, index) return index - 1 end } }
    ns.Link.Library = {
        SetLastVisible = function(index, reporter) calls[#calls + 1] = { index, reporter } end,
        SetViewRows = function(count) calls[#calls + 1] = { "rows", count } end,
    }
    Browser.ReportLastVisible(10, {}, 0)
    assertEqual(#calls, 1, "no view rows while the list has no height")
    assertEqual(calls[1][1], 9)
    assertEqual(calls[1][2], "browser")
    calls = {}
    Browser.ReportLastVisible(10, {}, 100)
    assertEqual(calls[1][1], "rows")
    assertEqual(calls[1][2], math.ceil(100 / Browser.Metrics().rowHeight))
    assertEqual(calls[2][2], "browser")
    ns.State = { Get = function() return { libraryRev = 0 } end }
    calls = {}
    Browser.ReportLastVisible(10, {}, 100)
    assertEqual(#calls, 0, "nothing before a library exists")
end)

-- ============================================================================
-- Row drawing through RenderRow, display rows and the holder
-- ============================================================================

local function FakeTexture()
    local t = { sets = 0, shown = false, hides = 0 }
    function t:SetTexture(path) self.path, self.sets = path, self.sets + 1 end
    function t:SetTexCoord(l, r, tp, b) self.coord = table.concat({ l, r, tp, b }, " ") end
    function t:SetVertexColor() end
    function t:SetSize() end
    function t:ClearAllPoints() end
    function t:SetPoint() end
    function t:Show() self.shown = true end
    function t:Hide() self.shown = false end
    return t
end

local function FakeRowButton(ns)
    local frame = CreateFrame("Frame")
    local button = { texture = FakeTexture() }
    function button:CreateFontString() return frame:CreateFontString() end
    function button:CreateTexture() return self.texture end
    function button:GetWidth() return 300 end
    function button:SetPoint() end
    function button:ClearAllPoints() end
    return button
end

local function RowRig()
    local Browser, ns = FreshBrowser()
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Themes.lua"))("WoWify", ns)
    ns.Widgets = { NaturalTextWidth = function() return 20 end }
    local button = FakeRowButton(ns)
    return Browser, ns, button
end

local function IndexRow(P, art)
    return { type = "index", item = 0, kind = P.ROW_PLAYLIST, name = "L", sub = "", count = 3, art = art }
end

local function SongRow(file, cell)
    return { type = "track", track = 0, title = "T", artist = "A", duration = 60, art = file, cell = cell,
        room = true }
end

test("RenderRow draws a song picture, an index cover, the same picture again, none, and another picture", function()
    local Browser, ns, button = RowRig()
    local P = ns.Link.Protocol
    local cover = button.texture
    local pathOf = ns.Player.ArtFilePath

    Browser.RenderRow(button, SongRow(9, 5))
    assertEqual(cover.path, pathOf(9), "song picture P")
    assertEqual(cover.coord, "0.25 0.5 0.25 0.5", "its cell")
    assertEqual(cover.shown, true, "shown")
    assertEqual(cover.sets, 1)

    Browser.RenderRow(button, SongRow(9, 5))
    assertEqual(cover.sets, 1, "the same picture is not set again")

    Browser.RenderRow(button, IndexRow(P, 7))
    assertEqual(cover.path, pathOf(7), "an index row shows its own cover")
    assertEqual(cover.coord, "0 0.25 0 0.25", "its cell of the sheet")
    assertEqual(cover.shown, true)

    Browser.RenderRow(button, SongRow(9, 5))
    assertEqual(cover.path, pathOf(9), "the song picture is set again after another row used the square")
    assertEqual(cover.coord, "0.25 0.5 0.25 0.5", "with its own cell")
    assertEqual(cover.shown, true)

    Browser.RenderRow(button, SongRow(nil, nil))
    assertEqual(cover.shown, false, "a song still waiting leaves its square empty")
    assertEqual(cover.path, nil, "and the old picture is let go")

    Browser.RenderRow(button, SongRow(11, 15))
    assertEqual(cover.path, pathOf(11), "picture Q")
    assertEqual(cover.coord, "0.75 1 0.75 1", "its cell")
    assertEqual(cover.shown, true)
    local sets = cover.sets
    Browser.RenderRow(button, SongRow(11, 15))
    assertEqual(cover.sets, sets, "nothing set for an unchanged cover")
end)

test("an index row bound with a cell draws that cell", function()
    local Browser, ns, button = RowRig()
    local P = ns.Link.Protocol
    local row = IndexRow(P, 7)
    row.item, row.cell = 5, 3
    Browser.RenderRow(button, row)
    assertEqual(button.texture.coord, "0.75 1 0 0.25", "the given cell")
    row = IndexRow(P, 7)
    row.item = 5
    Browser.RenderRow(button, row)
    assertEqual(button.texture.coord, "0.25 0.5 0.25 0.5", "no cell: the row's place")
end)

test("the detail header draws the opened row's cell", function()
    local Browser, ns = RowRig()
    local P = ns.Link.Protocol
    local cover = FakeTexture()
    local function Label()
        return { SetTextTruncated = function() end, SetText = function() end, GetWidth = function() return 0 end }
    end
    local strip = { Cover = cover, Meta = Label(), Name = Label(), Play = { SetShown = function() end } }
    strip.Cover.SetSize = function() end
    local model = { open = { name = "L", kind = P.ROW_PLAYLIST, sub = "", total = 3 }, artFile = 4, cellItem = 5,
        artCell = 3, playShown = false, liked = false }
    Browser.UpdateDetailHeader(strip, model)
    assertEqual(cover.coord, "0.75 1 0 0.25", "the row's cell")
    model.artCell = nil
    Browser.UpdateDetailHeader(strip, model)
    assertEqual(cover.coord, "0.25 0.5 0.25 0.5", "no cell: the row's place")
end)

test("RenderRow keeps a song row without room plain, and hides an index cover under it", function()
    local Browser, ns, button = RowRig()
    local P = ns.Link.Protocol
    Browser.RenderRow(button, IndexRow(P, 7))
    assertEqual(button.texture.shown, true)
    local plain = SongRow(9, 5)
    plain.room = false
    Browser.RenderRow(button, plain)
    assertEqual(button.texture.shown, false, "no picture for a list without pictures")
    Browser.RenderRow(button, SongRow(nil, nil))
    assertEqual(button.texture.shown, false, "empty square")
    Browser.RenderRow(button, SongRow(9, 5))
    assertEqual(button.texture.shown, true)
end)

local function DisplayRig()
    local Browser, ns = FreshBrowser()
    assert(loadfile(WOWIFY_REPO_ROOT .. "/addon/WoWify/UI/Panes/List.lua"))("WoWify", ns)
    local rig = { view = nil, Browser = Browser, ns = ns }
    ns.State = { Get = function() return { libraryRev = 3 } end }
    ns.Link.Library = { View = function() return rig.view end }
    return rig
end

local function SongSource(count)
    local rows = {}
    for i = 1, count do rows[i] = { title = "T" .. i, artist = "A", duration = 60 } end
    return rows
end

local function Folded(rows, from, to, file)
    local out = {}
    for i = 1, #rows do out[i] = rows[i] end
    for i = from, to do
        local copy = {}
        for k, v in pairs(rows[i]) do copy[k] = v end
        copy.art, copy.cell = file, i % 16
        out[i] = copy
    end
    return out
end

local function DetailView(rows, songArt)
    return { mode = "detail", rows = rows, total = #rows, loading = false, failed = false, songArt = songArt }
end

test("the Playlists window's rows gain room when the list gets its first picture, whatever the rows table", function()
    local rig = DisplayRig()
    local rows = SongSource(10)
    rig.view = DetailView(rows, false)
    local before = rig.Browser.DisplayRows()
    assertEqual(before[1].room, false)
    rig.view = DetailView(rows, true)
    local after = rig.Browser.DisplayRows()
    assertEqual(after[1].room, true, "rebuilt with room")
    assertEqual(rawequal(before, after), false, "a new table, so the pane repaints")
end)

test("a fold of pictures into a long list changes its display rows in place and names the changed ones", function()
    local rig = DisplayRig()
    local rows = SongSource(5000)
    rows = Folded(rows, 1, 10, 2)
    rig.view = DetailView(rows, true)
    local first = rig.Browser.DisplayRows()
    local row100, row101 = first[100], first[101]
    rig.view = DetailView(Folded(rows, 100, 129, 3), true)
    local second, changed = rig.Browser.DisplayRows()
    assertEqual(rawequal(first, second), true, "the same display table, so the provider stays")
    assertEqual(rawequal(second[100], row100), true, "no display row is created")
    assertEqual(second[100].art, 3)
    assertEqual(second[100].cell, 100 % 16)
    assertEqual(second[99].art, nil, "an untouched row")
    assertEqual(second[1].art, 2, "an earlier picture stays")
    local n = 0
    for index in pairs(changed) do
        n = n + 1
        assertEqual(index >= 100 and index <= 129, true, "only the folded rows")
    end
    assertEqual(n, 30)
    assertEqual(rawequal(second[101], row101), true)
    local _, again = rig.Browser.DisplayRows()
    assertEqual(again, nil, "asked again with nothing new: nothing changed")
end)

test("a list of the same length with other songs is rebuilt, not patched", function()
    local rig = DisplayRig()
    rig.view = DetailView(SongSource(20), true)
    local first = rig.Browser.DisplayRows()
    local other = SongSource(20)
    other[5] = { title = "Another", artist = "A", duration = 60 }
    rig.view = DetailView(other, true)
    local second, changed = rig.Browser.DisplayRows()
    assertEqual(rawequal(first, second), false, "rebuilt")
    assertEqual(changed, nil)
    assertEqual(second[5].title, "Another")
end)

test("CoverSpec builds no path string for a picture it holds", function()
    local Browser, ns = FreshBrowser()
    local real, calls = ns.Player.ArtFilePath, 0
    ns.Player.ArtFilePath = function(file) calls = calls + 1 return real(file) end
    Browser.CoverSpec(21, 3)
    assertEqual(calls, 1, "once for a new picture")
    Browser.CoverSpec(21, 3)
    Browser.CoverSpec(21, 3)
    assertEqual(calls, 1, "never again")
    assertEqual(Browser.CoverSpec(0, 0), nil)
    assertEqual(Browser.CoverSpec(300, 0), nil)
    assertEqual(Browser.CoverSpec(2.5, 0), nil)
end)

local function StateRig()
    local ns = { Link = {} }
    local base = WOWIFY_REPO_ROOT .. "/addon/WoWify/"
    assert(loadfile(base .. "State.lua"))("WoWify", ns)
    assert(loadfile(base .. "Locales/enUS.lua"))("WoWify", ns)
    assert(loadfile(base .. "Link/Protocol.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Player.lua"))("WoWify", ns)
    assert(loadfile(base .. "UI/Browser.lua"))("WoWify", ns)
    return ns
end

test("a fold into a long list asks for one path per new file and scans only what changed", function()
    local ns = StateRig()
    local real, calls = ns.Player.ArtFilePath, 0
    ns.Player.ArtFilePath = function(file) calls = calls + 1 return real(file) end
    local rows = SongSource(5000)
    for i = 1, 5000 do rows[i].art, rows[i].cell = 3 + i % 3, i % 16 end
    ns.State.Set({ openList = { item = 0, rows = rows, total = 5000, songArt = true } })
    assertEqual(calls, 3, "one per file of the first scan")
    ns.State.Set({ openList = { item = 0, rows = rows, total = 5000, songArt = true } })
    assertEqual(calls, 3, "the same rows again cost nothing")
    local folded = Folded(rows, 100, 129, 9)
    ns.State.Set({ openList = { item = 0, rows = folded, total = 5000, songArt = true } })
    assertEqual(calls, 4, "one more for the one new file")
    assertEqual(ns.Browser.ArtFilesUsed(), 9)
    local again = Folded(folded, 200, 229, 9)
    ns.State.Set({ openList = { item = 0, rows = again, total = 5000, songArt = true } })
    assertEqual(calls, 4, "a file already held costs nothing")
end)

test("song files are held only for a list with pictures and let go when both lists close", function()
    local ns = StateRig()
    local B = ns.Browser
    local rows = { { art = 3, cell = 0 }, { art = 7, cell = 1 }, { art = 0, cell = 0 }, {} }
    ns.State.Set({ openList = { item = 0, rows = rows, total = 4, songArt = false } })
    assertEqual(table.concat(B.SongArtFiles(), ","), "", "a plain list holds nothing")
    ns.State.Set({ openList = { item = 0, rows = rows, total = 4, songArt = true } })
    assertEqual(table.concat(B.SongArtFiles(), ","), "3,7", "files named by the open list")
    ns.State.Set({ search = { rev = 1, rows = {}, open = { item = 0, rows = { { art = 12, cell = 0 } },
        songArt = true } } })
    assertEqual(table.concat(B.SongArtFiles(), ","), "3,7,12", "and by the search's open list")
    ns.State.Set({ openList = ns.State.CLEAR })
    assertEqual(table.concat(B.SongArtFiles(), ","), "3,7,12", "one list still open")
    ns.State.Set({ search = { rev = 1, rows = {} } })
    assertEqual(table.concat(B.SongArtFiles(), ","), "", "both closed: released")
    ns.State.Set({ openList = { item = 0, rows = rows, total = 4, songArt = true } })
    assertEqual(table.concat(B.SongArtFiles(), ","), "3,7", "held again when a list opens again")
end)

test("RenderRow shows a song's picture again after a heading or a status row used the button", function()
    local Browser, ns, button = RowRig()
    local cover = button.texture
    Browser.RenderRow(button, SongRow(9, 5))
    Browser.RenderRow(button, { type = "header", text = "Songs" })
    assertEqual(cover.shown, false, "a heading has no picture")
    Browser.RenderRow(button, SongRow(9, 5))
    assertEqual(cover.shown, true, "the song picture comes back")
    assertEqual(cover.path, ns.Player.ArtFilePath(9))
    assertEqual(cover.coord, "0.25 0.5 0.25 0.5")
    Browser.RenderRow(button, { type = "loading" })
    Browser.RenderRow(button, SongRow(9, 5))
    assertEqual(cover.shown, true)
end)

test("RenderRow shows a song's picture again when the pane hid the square for a new owner", function()
    local Browser, ns, button = RowRig()
    local cover = button.texture
    Browser.RenderRow(button, SongRow(9, 5), false, true)
    assertEqual(cover.shown, true, "drawn")
    -- Another pane took the button: the list pane hides every region it does not manage.
    cover:Hide()
    Browser.RenderRow(button, SongRow(9, 5), false, true)
    assertEqual(cover.shown, true, "drawn again on the first bind for this owner")
    assertEqual(cover.path, ns.Player.ArtFilePath(9))
    assertEqual(cover.coord, "0.25 0.5 0.25 0.5")
    local sets = cover.sets
    Browser.RenderRow(button, SongRow(9, 5), false, false)
    assertEqual(cover.sets, sets, "a later bind of the same picture still sets nothing")
end)
