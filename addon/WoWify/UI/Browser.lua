-- UI/Browser.lua -- the Playlists window: the library browser (sections,
-- an opened list and its songs) in a window of its own beside the expanded
-- player, large enough to read, instead of the small list inside the tab strip.
--
-- The window is a child of the player's panel, so it hides with it and takes
-- its scale and strata without any code here, but it is placed on its own: the
-- user drags it by its header, and where it ends up is saved in the player's
-- profile (profile.browserPosition = { x, y }, the centre's offset from the
-- screen's centre) and applied by anchoring to UIParent, so it no longer follows
-- the player. With nothing saved it opens beside the player: on the right, or on
-- the left when the right side would run off the screen (Browser.Side), lined
-- up with the player's top, or its bottom when the top would not fit
-- (Browser.Edge). Both are pure and tested, as are the position helpers. It is
-- built lazily on the first Show and stays open when the player's layout changes.
--
-- The list itself is ns.Panes.List; this file supplies what its rows show and
-- do. Rows are two lines: the name on top, a muted line underneath, and for a
-- song its length on the right. The pure part -- what each display row says --
-- is Browser.RowTexts (tests/browser_spec.lua).

local _, ns = ...

local Browser = {}
ns.Browser = Browser

-- Window and row sizes, in UI units (the player's own scale).
local WINDOW_WIDTH = 380
local WINDOW_HEIGHT = 460
local ROW_HEIGHT = 40
local ROW_PADDING = 6
-- A little longer than the rest the library asks of the pointer before it
-- fetches a list ahead.
local HOVER_POKE_SECONDS = 0.35
-- The player's own heart icon, shown in the Liked Songs row's cover square.
local HEART_ICON = "Interface\\AddOns\\WoWify\\media\\heart"
local ROW_LINE_GAP = 4 -- between a row's two lines, which sit centred as a block
local HEADING_LIFT = 5 -- a heading's text rides this far above the row's divider
local ROW_TEXT_GAP = 10 -- between a row's text and its right-hand text

-- The opened list's header strip: back button, the list's name, Play button.
local HEADER_STRIP_HEIGHT = 28
local PLAY_BUTTON_MIN_WIDTH = 52
local PLAY_BUTTON_PADDING = 12 -- on each side of the Play text
local SCROLLBAR_GUTTER = 18 -- matches the list pane, so Play clears the scroll bar
local HEADER_STRIP_GAP = 6
-- The head of an opened playlist or album: its cover, with its name, what it
-- is and a round of buttons beside it.
local DETAIL_HEADER_HEIGHT = 76
local DETAIL_COVER_SIZE = 64
local DETAIL_TEXT_GAP = 10 -- between the cover and the texts beside it
local DETAIL_NAME_HEIGHT = 18
local DETAIL_META_HEIGHT = 14
local DETAIL_PLAY_SIZE = 28
local DETAIL_PLAY_GAP = 6 -- between the line about the list and the Play button
local DETAIL_BACK_SIZE = 22
local DETAIL_META_SEPARATOR = " - "
local PLAY_ICON = "Interface/AddOns/WoWify/media/play"

-- ============================================================================
-- Pure helpers (headlessly tested -- tests/browser_spec.lua)
-- ============================================================================

-- Browser.Side(playerLeft, playerRight, screenWidth, windowWidth, gap)
--   -> "RIGHT" | "LEFT"
--
-- Which side of the player the window goes on: the right when it fits there,
-- else the left when that fits, else the right. All values share one
-- coordinate space (the player's own scaled one). Anything unknown keeps the
-- right-hand default.
function Browser.Side(playerLeft, playerRight, screenWidth, windowWidth, gap)
    if type(playerLeft) ~= "number" or type(playerRight) ~= "number"
        or type(screenWidth) ~= "number" or type(windowWidth) ~= "number" then
        return "RIGHT"
    end
    gap = type(gap) == "number" and gap or 0
    if playerRight + gap + windowWidth <= screenWidth then
        return "RIGHT"
    end
    if playerLeft - gap - windowWidth >= 0 then
        return "LEFT"
    end
    return "RIGHT"
end

-- Browser.Edge(playerTop, windowHeight) -> "TOP" | "BOTTOM"
--
-- Which edge of the player the window lines up with: its top, hanging down
-- from there, unless that would run off the bottom of the screen; then its
-- bottom, growing upward. `playerTop` is measured from the screen's bottom.
function Browser.Edge(playerTop, windowHeight)
    if type(playerTop) ~= "number" or type(windowHeight) ~= "number" then
        return "TOP"
    end
    return playerTop - windowHeight >= 0 and "TOP" or "BOTTOM"
end

-- Browser.SavedPosition(saved) -> x, y | nil
--
-- The window's saved position (`{ x, y }`, its centre's offset from the screen
-- centre in screen units, the same shape the player stores) when it is usable:
-- two finite numbers. Anything else -- never saved, a hand-edited or damaged
-- record -- is no position.
function Browser.SavedPosition(saved)
    if type(saved) ~= "table" then
        return nil
    end
    local x, y = saved.x, saved.y
    if type(x) ~= "number" or type(y) ~= "number"
        or x ~= x or y ~= y or x == math.huge or x == -math.huge
        or y == math.huge or y == -math.huge then
        return nil
    end
    return x, y
end

-- Browser.PlacementMode(saved) -> "saved" | "default"
--
-- "saved": the user placed the window, so it goes there and ignores the player.
-- "default": it opens beside the player (Browser.Side and Browser.Edge).
function Browser.PlacementMode(saved)
    return Browser.SavedPosition(saved) ~= nil and "saved" or "default"
end

-- Browser.RectToSaved(left, bottom, right, top, scale, screenW, screenH)
--   -> { x, y } | nil
--
-- What to store for a window that sits at this rect: the offset of its centre
-- from the screen's centre, in screen units. `scale` is the window's scale
-- relative to the screen's own (the rect is in the window's scaled units).
-- nil while the frame has no rect yet, so a position is never saved from
-- nothing.
function Browser.RectToSaved(left, bottom, right, top, scale, screenW, screenH)
    if not (left and bottom and right and top) then
        return nil
    end
    local x, y = ns.Player.RectToCenterOffset(left, bottom, right, top, scale, screenW, screenH)
    return { x = x, y = y }
end

-- Browser.SavedToOffset(saved, width, height, scale, screenW, screenH)
--   -> x, y | nil
--
-- The CENTER/CENTER offset (to UIParent) to give SetPoint for a saved position,
-- clamped so the whole window is on the screen and expressed in the window's own
-- scaled units. nil when there is no usable saved position.
function Browser.SavedToOffset(saved, width, height, scale, screenW, screenH)
    local x, y = Browser.SavedPosition(saved)
    if x == nil then
        return nil
    end
    return ns.Player.ClampToScreenAtScale("CENTER", "CENTER", x, y, width, height, scale, screenW, screenH)
end

-- "%d songs"/"%d song" picked by count: a bare "%d songs" read as "1 songs"
-- for a single-song playlist.
function Browser.FormatTrackCount(count)
    count = count or 0
    if count == 1 then
        return ns.L.WOWIFY_PANE_LIST_TRACK_COUNT_ONE:format(count)
    end
    return ns.L.WOWIFY_PANE_LIST_TRACK_COUNT:format(count)
end

-- The second line of a library index row: an album's artist, otherwise the
-- song count when the library knows it, otherwise the row's own sub text.
local function IndexRowDetail(data)
    local P = ns.Link and ns.Link.Protocol
    local isAlbum = P ~= nil and data.kind == P.ROW_ALBUM
    if not isAlbum and (data.count or 0) > 0 then
        return Browser.FormatTrackCount(data.count)
    end
    if (isAlbum or (data.count or 0) == 0) and data.sub and data.sub ~= "" then
        return data.sub
    end
    return ""
end

-- Browser.DetailMeta(open) -> the line under an opened list's name: what it
-- is, whose it is (an album's artist, a playlist's owner) and how many songs
-- it holds, each left out when not known. Liked Songs is named by its title
-- alone. Pure.
function Browser.DetailMeta(open)
    if type(open) ~= "table" then
        return ""
    end
    local P = ns.Link.Protocol
    local parts = {}
    if open.kind == P.ROW_COMPILATION then
        parts[#parts + 1] = ns.L.WOWIFY_PANE_PLAYLISTS_KIND_COMPILATION
    elseif P.IsAlbumRow(open.kind) then
        parts[#parts + 1] = ns.L.WOWIFY_PANE_PLAYLISTS_KIND_ALBUM
    elseif open.kind == P.ROW_PLAYLIST then
        parts[#parts + 1] = ns.L.WOWIFY_PANE_PLAYLISTS_KIND_PLAYLIST
    end
    if open.kind ~= P.ROW_LIKED and type(open.sub) == "string" and open.sub ~= "" then
        parts[#parts + 1] = open.sub
    end
    if (tonumber(open.total) or 0) > 0 then
        parts[#parts + 1] = Browser.FormatTrackCount(open.total)
    end
    return table.concat(parts, DETAIL_META_SEPARATOR)
end

local function HeadingText(kind)
    local P = ns.Link.Protocol
    if kind == P.ROW_RECENT then return ns.L.WOWIFY_PANE_PLAYLISTS_RECENT end
    if kind == P.ROW_ALBUM then return ns.L.WOWIFY_PANE_PLAYLISTS_ALBUMS end
    return ns.L.WOWIFY_PANE_PLAYLISTS_PLAYLISTS
end

-- The texts of a search result row (an index row flagged `search`): the name,
-- the artist (a song or an album), the owner (a playlist) or "Artist", and for a
-- song its length on the right.
local function SearchRowTexts(data)
    local P = ns.Link and ns.Link.Protocol
    local bottom = data.sub or ""
    if P and data.kind == P.ROW_ARTIST then
        bottom = ns.L.WOWIFY_SEARCH_ARTIST
    end
    local right = ""
    if P and data.kind == P.ROW_SONG and type(data.count) == "number" and data.count > 0 then
        right = ns.Player.FormatTime(data.count)
    end
    return { layout = "two", role = "name", top = data.name or "", bottom = bottom, right = right }
end

-- Browser.RowTexts(data) -> { layout, role, top, bottom, right }
--
-- What one display row (ns.Panes.List.BuildLibraryRows, or, in the demo, a
-- fixture { name, trackCount } playlist) shows.
--   layout "two":    `top` (the name), `bottom` (muted) and `right` (muted, may be "")
--   layout "single": one centred line, `top`; `role` is "heading" (small, accent)
--                    or "status" (muted); bottom and right are "".
function Browser.RowTexts(data)
    if type(data) ~= "table" or not data.type then
        data = data or {}
        return { layout = "two", role = "name", top = data.name or "",
            bottom = Browser.FormatTrackCount(data.trackCount), right = "" }
    end
    if data.type == "track" then
        local duration = data.duration
        local right = ""
        if type(duration) == "number" and duration > 0 then
            right = ns.Player.FormatTime(duration)
        end
        return { layout = "two", role = "name", top = data.title or "",
            bottom = data.artist or "", right = right }
    end
    if data.type == "index" then
        if data.search then
            return SearchRowTexts(data)
        end
        return { layout = "two", role = "name", top = data.name or "",
            bottom = IndexRowDetail(data), right = "" }
    end
    if data.type == "header" then
        -- A header names its own text (the Search window's sections) or is
        -- named by the library row kind it heads.
        return { layout = "single", role = "heading", top = data.text or HeadingText(data.kind),
            bottom = "", right = "" }
    end
    if data.type == "loading" then
        return { layout = "single", role = "status", top = ns.L.WOWIFY_PANE_PLAYLISTS_LOADING,
            bottom = "", right = "" }
    end
    return { layout = "single", role = "status", top = ns.L.WOWIFY_PANE_PLAYLISTS_FAILED,
        bottom = "", right = "" }
end

-- Browser.CoverSize(rowHeight, inset) -> the side of an index row's cover
-- square: the row's height less the inset above and below.
function Browser.CoverSize(rowHeight, inset)
    return math.max(0, (rowHeight or 0) - 2 * (inset or 0))
end

-- Browser.CoverPath(data) -> texture path | nil
--
-- The art pool file an index row shows as its cover; nil for every other row
-- and for an index row with no cover (the square then stays empty). The Liked
-- Songs row has no cover of Spotify's: it shows the addon's own heart icon,
-- and the second result says so, because an icon is tinted like the player's
-- buttons while a cover keeps its colours.
function Browser.CoverPath(data)
    if type(data) ~= "table" or data.type ~= "index" then
        return nil
    end
    local protocol = ns.Link and ns.Link.Protocol
    if protocol and data.kind == protocol.ROW_LIKED then
        return HEART_ICON, true
    end
    return ns.Player.ArtFilePath(data.art)
end

-- Browser.CoverRect(item, cell) -> left, right, top, bottom
--
-- The one place every draw site takes a row's cover rectangle from. `cell` is
-- the row's own cell (0 to 15 of the sheet, or 255 for a whole file) when the
-- companion placed it; nil means the older form, where row `item` (0-based)
-- sits in cell item % (side * side) of its sheet. The whole picture when there
-- is neither a cell nor a numeric item. Returns four numbers, builds nothing.
function Browser.CoverRect(item, cell)
    local protocol = ns.Link and ns.Link.Protocol
    local side = protocol and protocol.COVER_SHEET_SIDE or 4
    if cell ~= nil then
        return Browser.CellRect(cell, side)
    end
    if type(item) ~= "number" then
        return 0, 1, 0, 1
    end
    return Browser.CellRect(item % (side * side), side)
end

-- Temporary: the Full Player still calls this; it goes with its move to CoverRect.
function Browser.CoverCell(item)
    return Browser.CoverRect(item, nil)
end

-- Browser.CellRect(cell, side) -> left, right, top, bottom
--
-- Pure: texture coordinates of cell `cell` (0 to side * side - 1, counted along
-- the rows from the top left) of a `side` x `side` sheet. The whole file for
-- CELL_WHOLE and for anything that is not a cell of the sheet.
function Browser.CellRect(cell, side)
    if type(cell) ~= "number" or type(side) ~= "number" or side < 1
        or cell < 0 or cell >= side * side or cell % 1 ~= 0 then
        return 0, 1, 0, 1
    end
    local column, row = cell % side, math.floor(cell / side)
    return column / side, (column + 1) / side, row / side, (row + 1) / side
end

-- Browser.CoverSpec(file, cell) -> { path, left, right, top, bottom } | nil
--
-- What a row shows for its picture: the file's texture path and the cell's
-- coordinates. One table per (file, cell) for the whole session, built the
-- first time it is asked for and never again, so binding rows allocates
-- nothing and two rows with one picture share one table. nil when `file` names
-- no art file.
local coverSpecs = {}

-- A whole number from 1 to 255: the numbers that name an art file.
local function IsArtFile(file)
    return type(file) == "number" and file >= 1 and file <= 255 and file % 1 == 0
end

function Browser.CoverSpec(file, cell)
    if not IsArtFile(file) then return nil end
    local protocol = ns.Link and ns.Link.Protocol
    local whole = protocol and protocol.CELL_WHOLE or 255
    local side = protocol and protocol.COVER_SHEET_SIDE or 4
    if type(cell) ~= "number" or cell % 1 ~= 0 or cell < 0 or (cell >= side * side and cell ~= whole) then
        cell = whole
    end
    local key = file * 256 + cell
    local spec = coverSpecs[key]
    if not spec then
        local path = ns.Player.ArtFilePath(file)
        if not path then return nil end
        local left, right, top, bottom = Browser.CellRect(cell, side)
        spec = { path = path, left = left, right = right, top = top, bottom = bottom }
        coverSpecs[key] = spec
    end
    return spec
end

-- Browser.TrackCoverSpec(data) -> spec | nil: the picture of a song row.
function Browser.TrackCoverSpec(data)
    if type(data) ~= "table" or data.type ~= "track" then return nil end
    return Browser.CoverSpec(data.art, data.cell)
end

-- Browser.NewArtFiles(rows, known) -> array of art pool file numbers
--
-- Pure: the files named by index `rows` (their `art`) that `known` (a set keyed
-- by file number) does not hold yet, each once, in row order. Rows without a
-- usable number (nil, 0, out of range) name nothing. Rows that are the very
-- same table as row i of `before` (the rows scanned last time) are skipped, and
-- a row is looked up in `known` and in the files found before it is checked
-- for being a file number at all, so a scan of rows already seen builds
-- nothing.
--
-- `only` (optional, ascending row indexes) limits the walk to those rows: the
-- ones a fold replaced, when the caller knows them.
function Browser.NewArtFiles(rows, known, before, only)
    local out, seen = {}, {}
    local n = only and #only or (type(rows) == "table" and #rows or 0)
    for k = 1, n do
        local i = only and only[k] or k
        local row = rows[i]
        if type(row) == "table" and not (before and before[i] == row) then
            local art = row.art
            if art ~= nil and not known[art] and not seen[art] and IsArtFile(art) then
                seen[art] = true
                out[#out + 1] = art
            end
        end
    end
    return out
end

-- The art files the client was told to load ahead of any row needing them: one
-- 1x1 texture per file on a frame of ours that is shown but fully transparent,
-- so the picture is on its way from disk (and decoded) by the time a row first
-- draws it. Built on the
-- first file announced; the files are forgotten with the library, so this never
-- holds more than the files of one library (the pool is 120 sheets at most).
-- The highest cover file number seen since the UI loaded, from the playing cover and
-- from every list or search row. The companion hands files out in increasing order
-- within one game load and a /reload starts a new load, so this maximum is how many
-- files the client has had to cache since the last /reload.
local artHighest = 0

local function NoteArt(art)
    if type(art) == "number" and art > artHighest and IsArtFile(art) then artHighest = art end
end

-- Browser.ArtFilesUsed() -> number
function Browser.ArtFilesUsed() return artHighest end

-- Browser.NoteArt(art): a cover file number was learned (the playing cover's).
Browser.NoteArt = NoteArt

local artKnown = {}  -- file number -> its holder texture
local artSpare = {}  -- holder textures not in use
local artFrame

local function ForgetFiles(known)
    for art, texture in pairs(known) do
        texture:SetTexture(nil)
        artSpare[#artSpare + 1] = texture
        known[art] = nil
    end
end

local function ForgetArtFiles() ForgetFiles(artKnown) end

-- Holds the files `rows` newly name in the holder set `known` (artKnown for the
-- list and search covers, songKnown for the song pictures). `before` is the
-- rows scanned last time, whose rows that are still the same tables are not
-- looked at again.
local function PreloadInto(known, rows, before)
    if rows == before then return end
    local songCovers = ns.Link and ns.Link.SongCovers
    local only = songCovers and songCovers.ChangedRows(rows, before) or nil
    local n = only and #only or (type(rows) == "table" and #rows or 0)
    for k = 1, n do
        local i = only and only[k] or k
        local row = rows[i]
        if type(row) == "table" and not (before and before[i] == row) then NoteArt(row.art) end
    end
    local fresh = Browser.NewArtFiles(rows, known, before, only)
    if #fresh == 0 then return end
    if not artFrame then
        artFrame = CreateFrame("Frame", nil, UIParent)
        artFrame:SetSize(1, 1)
        -- The top right corner, well away from the link's strip in the bottom
        -- left. Shown but fully transparent, so the client treats its textures
        -- as in use and nothing is drawn.
        -- UNVERIFIED: that this starts the file load before a row shows the
        -- picture. If it does not, this costs nothing and the row's own
        -- SetTexture loads the file as it did before.
        artFrame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", 0, 0)
        artFrame:SetAlpha(0)
        artFrame:EnableMouse(false)
    end
    for _, art in ipairs(fresh) do
        local texture = table.remove(artSpare) or artFrame:CreateTexture(nil, "BACKGROUND")
        texture:SetSize(1, 1)
        texture:SetPoint("BOTTOMLEFT", artFrame, "BOTTOMLEFT", 0, 0)
        texture:SetTexture(ns.Player.ArtFilePath(art))
        known[art] = texture
    end
end

local function PreloadArtFiles(rows) PreloadInto(artKnown, rows) end

-- Browser.PreloadArtFiles(rows): the same holder for any list of rows with an
-- `art` (the Search window's results).
Browser.PreloadArtFiles = PreloadArtFiles

-- The files the songs of the open list (Playlists or Search) name, in a holder
-- set of their own so they are let go with that list and never touch the files
-- of the list and search covers.
local songKnown = {}

-- The rows of each open list as last scanned, so a list whose rows only gained
-- pictures is scanned for the rows that changed.
local songScanned = {}

-- Browser.PreloadSongArt(rows, before) / Browser.ForgetSongArt()
function Browser.PreloadSongArt(rows, before) PreloadInto(songKnown, rows, before) end

function Browser.ForgetSongArt()
    ForgetFiles(songKnown)
    songScanned.library, songScanned.search = nil, nil
end

-- Browser.SongArtFiles() -> array of file numbers, in order: the files the
-- song holder keeps loaded now.
function Browser.SongArtFiles()
    local files = {}
    for art in pairs(songKnown) do files[#files + 1] = art end
    table.sort(files)
    return files
end

-- Follows the library in State: every file a row newly names is preloaded, and
-- a library that goes away takes the preloaded files with it. Works with the
-- window never built.
local function OnLibraryChanged(_, state)
    local library = state.library
    if library then
        PreloadArtFiles(library.rows)
    else
        ForgetArtFiles()
    end
end

-- Follows the open lists (the library's and the search's): the files their
-- songs name are preloaded once a list holds pictures, and let go when neither
-- list is open any more.
local function OnSongListChanged(_, state)
    local library, search = state.openList, state.search
    local searchOpen = search and search.open or nil
    if not library and not searchOpen then
        Browser.ForgetSongArt()
        return
    end
    if not library then songScanned.library = nil end
    if not searchOpen then songScanned.search = nil end
    if library and library.songArt then
        Browser.PreloadSongArt(library.rows, songScanned.library)
        songScanned.library = library.rows
    end
    if searchOpen and searchOpen.songArt then
        Browser.PreloadSongArt(searchOpen.rows, songScanned.search)
        songScanned.search = searchOpen.rows
    end
end

if ns.State and ns.State.Subscribe then
    ns.State.Subscribe("library", OnLibraryChanged)
    ns.State.Subscribe("openList", OnSongListChanged)
    ns.State.Subscribe("search", OnSongListChanged)
    ns.State.Subscribe("artSlot", function(_, state) NoteArt(state.artSlot) end)
end

-- Browser.TextLeft(data, padding, coverSize, gap) -> the left edge of a row's
-- text. Every index row reserves the cover square (so names line up whether or
-- not a cover is there), and so does a song row of a list that has pictures
-- (`room`); other rows start at the padding.
function Browser.TextLeft(data, padding, coverSize, gap)
    if type(data) == "table" and (data.type == "index" or (data.type == "track" and data.room == true)) then
        return padding + coverSize + gap
    end
    return padding
end

-- Browser.PlayButtonWidth(textWidth) -> width for the Play button: the text
-- plus padding on both sides, never narrower than the minimum, so a longer
-- translation still fits.
function Browser.PlayButtonWidth(textWidth)
    textWidth = type(textWidth) == "number" and textWidth or 0
    return math.max(PLAY_BUTTON_MIN_WIDTH, math.ceil(textWidth) + 2 * PLAY_BUTTON_PADDING)
end

-- Browser.CutTooltip(texts, topWidth, bottomWidth, boxWidth) -> string | nil
--
-- The text a row's tooltip carries when either of its lines is wider than the
-- box it has to fit (so it is shown cut): "top / bottom", or the top line alone
-- when there is no second. nil when everything fits or the box is unknown.
-- `texts` is Browser.RowTexts(data).
function Browser.CutTooltip(texts, topWidth, bottomWidth, boxWidth)
    if type(boxWidth) ~= "number" or boxWidth <= 0 then
        return nil
    end
    local cut = (topWidth or 0) > boxWidth
    if texts.layout == "two" and (bottomWidth or 0) > boxWidth then
        cut = true
    end
    if not cut then
        return nil
    end
    if texts.layout == "two" and texts.bottom ~= "" then
        return texts.top .. " / " .. texts.bottom
    end
    return texts.top
end

local function IsRowClickable(data)
    return data ~= nil and (data.type == "index" or data.type == "track")
end

-- ----------------------------------------------------------------------------
-- Picking a song for a Listen Along session (Browser.Pick). The window then shows
-- a banner with a Cancel button, and a song row does not play: it shows two small
-- buttons, Play now and Add to queue, and asks the session to do that instead.
-- ----------------------------------------------------------------------------

-- Browser.RowAction(data, picking) -> "open" | "play" | "choose" | nil
--
-- What a click on a display row does: a library row opens its list (also while
-- picking), a song plays, or while picking is chosen from through its two buttons.
function Browser.RowAction(data, picking)
    if type(data) ~= "table" then
        return nil
    end
    if data.type == "index" then
        return "open"
    end
    if data.type == "track" then
        return picking and "choose" or "play"
    end
    return nil
end

-- Browser.IsPickSong(data) -> whether a display row is a song that offers the
-- two pick buttons: a song of an opened list, or a song row of the Search
-- window's results.
function Browser.IsPickSong(data)
    if type(data) ~= "table" then
        return false
    end
    if data.type == "track" then
        return true
    end
    local P = ns.Link and ns.Link.Protocol
    return data.type == "index" and data.search == true and P ~= nil and data.kind == P.ROW_SONG
end

-- A list's Play button is not offered while picking: it would play on this
-- player, which follows the host.
function Browser.ShowPlayButton(picking)
    return not picking
end

-- Browser.PickZone(fromRight, playWidth, queueWidth, gap) -> "queue" | "play" | nil
--
-- Which of a pick row's two buttons a click landed on. `fromRight` is the click's
-- distance left of the buttons' right edge; Add to queue is the rightmost, Play
-- now sits `gap` to its left.
function Browser.PickZone(fromRight, playWidth, queueWidth, gap)
    if type(fromRight) ~= "number" or fromRight < 0 then
        return nil
    end
    if fromRight <= queueWidth then
        return "queue"
    end
    if fromRight >= queueWidth + gap and fromRight <= queueWidth + gap + playWidth then
        return "play"
    end
    return nil
end

-- Browser.PickOutcome(mode, ok, why, cantShare) -> the banner's sentence
--
-- After a song was chosen: that it cannot be shared (no id could be had for it),
-- the session's reason for refusing, or a short confirmation.
function Browser.PickOutcome(mode, ok, why, cantShare)
    if cantShare then
        return ns.L.WOWIFY_PICK_CANT_SHARE
    end
    if ok then
        return mode == "now" and ns.L.WOWIFY_PICK_PLAYING or ns.L.WOWIFY_PICK_ADDED
    end
    local wire = ns.Link and ns.Link.TogetherWire
    if wire and wire.ReasonText then
        return wire.ReasonText(why)
    end
    return ns.L.WOWIFY_PICK_CANT_SHARE
end

-- Browser.BlockedNotice(together) -> the sentence for a click that does nothing
-- because this player follows a host (together as TogetherWire.PlayerState()).
function Browser.BlockedNotice(together)
    local host = type(together) == "table" and together.host or ""
    return ns.L.WOWIFY_UI_REASON_TOGETHER_LOCKED:format(tostring(host))
end

-- The window's width, for the Listen Along window to leave room for it.
function Browser.WindowWidth()
    return WINDOW_WIDTH
end

-- ============================================================================
-- Data and actions behind the list
-- ============================================================================

-- Display rows for the current library view. The pane repaints on a new table,
-- so the same one is handed back until the view really changes.
local libraryCache = {}
local EMPTY_ROWS = {}

local function PaneState(state)
    local fixtureRunning = ns.Fixture and ns.Fixture.IsRunning() or false
    return ns.Panes.List.PlaylistsPaneState(state, fixtureRunning)
end

local GetViewKey -- defined with the pane's other callbacks below

local function BuildLibraryRows(view)
    return ns.Panes.List.BuildLibraryRows(view, ns.Link.Protocol)
end

local function GetData()
    local state = ns.State.Get()
    local kind = PaneState(state)
    if kind == "noSource" then
        return EMPTY_ROWS
    end
    if kind == "demo" then
        return state.playlists
    end
    local view = ns.Link.Library.View(state)
    local c = libraryCache
    local same = c.mode == view.mode and c.loading == view.loading and c.failed == view.failed
        and c.total == view.total
    local rows, changed = ns.Panes.List.UpdateDisplay(c, view, same, GetViewKey(), BuildLibraryRows)
    c.mode, c.loading, c.failed, c.total = view.mode, view.loading, view.failed, view.total
    return rows, changed
end

-- Browser.DisplayRows() -> rows, changed: what the pane is given (see
-- ns.Panes.List.UpdateDisplay).
Browser.DisplayRows = GetData

-- True while the library's list is open on screen.
local function DetailShown()
    local state = ns.State.Get()
    return (state.libraryRev or 0) > 0 and state.openList ~= nil
end

local function GetEmptyText()
    local state = ns.State.Get()
    local kind = PaneState(state)
    if kind == "noSource" then
        return ns.L.WOWIFY_PANE_PLAYLISTS_NO_SOURCE
    end
    if kind == "library" and state.openList ~= nil then
        return ns.L.WOWIFY_PANE_PLAYLISTS_LIST_EMPTY
    end
    return ns.L.WOWIFY_PANE_PLAYLISTS_EMPTY
end

-- Starting a list changes only this player, which follows the host while a
-- Listen Along session is on, so it is not offered then.
local ShowNotice -- below, with the banner

-- Whether a click may start something on this player. When it may not, the
-- reason is said on the banner for a few seconds instead of nothing happening.
-- Browser.PlayBlocked() -> nil, or the Listen Along state (as
-- TogetherWire.PlayerState()) when this player follows a host and so may not
-- start something of its own. The Search window asks the same question.
function Browser.PlayBlocked()
    local wire = ns.Link and ns.Link.TogetherWire
    local together = wire and wire.PlayerState and wire.PlayerState()
    local player = ns.Player
    if player and player.TogetherRoute and player.TogetherRoute(together, "PlayList") == "blocked" then
        return together or {}
    end
    return nil
end

local function MayPlayHere()
    local blocked = Browser.PlayBlocked()
    if blocked then
        ShowNotice(Browser.BlockedNotice(blocked))
        return false
    end
    return true
end

-- The pick-a-song mode while it is on: { onPicked, seq }, else nil. `status` is
-- what the banner says instead of its invitation for a few seconds.
local pick, pickStatus, pickStatusSeq
local PICK_STATUS_SECONDS = 4
local PICK_CHIP_GAP = 6
local PICK_CHIP_PADDING = 8 -- on each side of a pick button's text
local PICK_CHIP_HEIGHT = 18
local PICK_BANNER_HEIGHT = 28

local SetPickStatus -- below, with the banner

-- Which of the row's two buttons the pointer is on, from where the row put them.
-- KNOWN LIMIT: the Play now / Add to queue chips are reached by the mouse cursor
-- only (GetCursorPosition); a gamepad cannot choose them yet.
local function PickZoneUnderCursor(button)
    local cursor = _G.GetCursorPosition
    local right = button:GetRight()
    local scale = button:GetEffectiveScale()
    if type(cursor) ~= "function" or type(right) ~= "number" or type(scale) ~= "number" or scale <= 0 then
        return nil
    end
    local x = cursor()
    return Browser.PickZone(right - ROW_PADDING - x / scale, button.pickPlayWidth or 0,
        button.pickQueueWidth or 0, PICK_CHIP_GAP)
end

-- Browser.PickZoneFor(button) -> "play" | "queue" | nil
--
-- Which of a pick row's two buttons the pointer is on, nil outside pick mode.
function Browser.PickZoneFor(button)
    return pick and PickZoneUnderCursor(button) or nil
end

-- Browser.Choose(id, title, artist, mode) -> the banner's sentence, or nil
--
-- A song was chosen (`mode` "now" or "queue") and its id asked for: no id says
-- the song cannot be shared; otherwise the pick's callback is called and the
-- sentence says how that went. Nothing happens outside pick mode.
function Browser.Choose(id, title, artist, mode)
    if not id then
        return Browser.PickOutcome(mode, nil, nil, true)
    end
    if not pick then
        return nil
    end
    local ok, why = pick.onPicked(id, title, artist, mode)
    return Browser.PickOutcome(mode, ok, why)
end

-- Asks the session for the song of a pick row. The song's id is not in the row,
-- so it is asked for first; the session decides whether the request is allowed.
local function ChooseSong(button, data)
    local zone = pick and PickZoneUnderCursor(button)
    local open = ns.State.Get().openList
    if not (zone and open) then
        return
    end
    local mode = zone == "play" and "now" or "queue"
    local current = pick
    current.seq = current.seq + 1
    local mine = current.seq
    -- Titles come with the escape character doubled; the session doubles it again.
    local title = (data.title or ""):gsub("||", "|")
    local artist = (data.artist or ""):gsub("||", "|")
    ns.Link.Library.TrackID(open.item, data.track, function(id)
        if pick ~= current or current.seq ~= mine then
            return
        end
        SetPickStatus(Browser.Choose(id, title, artist, mode))
    end)
end

local function OnRowClick(data, _, button)
    local action = Browser.RowAction(data, pick ~= nil)
    if action == "open" then
        ns.Link.Library.Open(data.item)
        ns.Link.Session.Poke() -- ask for its songs now, not on the link's next tick
    elseif action == "choose" then
        ChooseSong(button, data)
    elseif action == "play" then
        local open = ns.State.Get().openList
        if open and MayPlayHere() then
            ns.Link.Controls.PlayList(open.item, data.track)
        end
    end
end

-- Tells the library which list the pointer rests on, so its songs can be
-- fetched before the click; nil for any other row and when the pointer leaves.
local function OnRowHover(data)
    local item = data and data.type == "index" and IsRowClickable(data) and data.item or nil
    ns.Link.Library.Hover(item)
    if item then
        -- Look again once the pointer has rested, rather than on the next tick.
        C_Timer.After(HOVER_POKE_SECONDS, ns.Link.Session.Poke)
    end
end

-- Passes the last library row on screen to the library, which decides whether
-- another page is wanted.
local list -- the window's list pane, once built

-- Browser.ReportLastVisible(index, data, height): `index` is the last display
-- row on screen, `height` the pane's height (0 when unknown). The report goes
-- under this window's own name, so another window showing the same list does
-- not reset its wait.
function Browser.ReportLastVisible(index, data, height)
    if (ns.State.Get().libraryRev or 0) == 0 then
        return
    end
    local Library = ns.Link.Library
    -- How many rows the window shows at once, once the list has a height (the
    -- covers asked for ahead of time are those of that many rows).
    if type(height) == "number" and height >= ROW_HEIGHT then
        Library.SetViewRows(math.ceil(height / ROW_HEIGHT))
    end
    Library.SetLastVisible(ns.Panes.List.LoadedRowsUpTo(data, index), "browser")
end

local function OnLastVisible(index, data)
    Browser.ReportLastVisible(index, data, list and list.ScrollBox and list.ScrollBox:GetHeight() or 0)
end

function GetViewKey()
    local open = ns.State.Get().openList
    -- A list re-opened at another row after a library change keeps its key, so the
    -- pane keeps its scroll position.
    return open and (open.viewKey or open.item) or "index"
end

-- Browser.BuildDetailHeader(strip, handlers) builds the children of an opened
-- list's header: Back at the top right, the cover, the name, a line about the
-- list and Play. `handlers` = { onBack, onPlay, backTip, playTip }. Shared by
-- the Playlists window and the Search window.
function Browser.BuildDetailHeader(strip, handlers)
    strip.Back = ns.Widgets.CreateIconButton(strip, {
        icon = { glyph = ns.L.WOWIFY_UI_BACK_GLYPH },
        tooltip = handlers.backTip,
        onClick = handlers.onBack,
    })
    strip.Back:SetSize(DETAIL_BACK_SIZE, DETAIL_BACK_SIZE)
    strip.Back:SetPoint("TOPRIGHT", strip, "TOPRIGHT", -SCROLLBAR_GUTTER, 0)

    strip.Cover = strip:CreateTexture(nil, "ARTWORK")
    strip.Cover:SetSize(DETAIL_COVER_SIZE, DETAIL_COVER_SIZE)
    strip.Cover:SetPoint("TOPLEFT", strip, "TOPLEFT", ROW_PADDING, 0)
    strip.Cover:Hide()

    strip.Play = ns.Widgets.CreateIconButton(strip, {
        size = DETAIL_PLAY_SIZE,
        icon = { texture = PLAY_ICON },
        tooltip = handlers.playTip,
        onClick = handlers.onPlay,
    })
    -- Beside the cover, from its top: the name, the line about the list, and
    -- level with the cover's bottom the Play button.
    local textLeft = ROW_PADDING + DETAIL_COVER_SIZE + DETAIL_TEXT_GAP
    strip.Name = ns.Widgets.CreateLabel(strip, "title")
    strip.Name:SetPoint("TOPLEFT", strip, "TOPLEFT", textLeft, 0)
    strip.Name:SetPoint("TOPRIGHT", strip.Back, "TOPLEFT", -HEADER_STRIP_GAP, 0)
    strip.Name:SetHeight(DETAIL_NAME_HEIGHT)
    strip.Meta = ns.Widgets.CreateLabel(strip, "muted")
    strip.Meta:SetPoint("TOPLEFT", strip.Name, "BOTTOMLEFT", 0, -ROW_LINE_GAP)
    strip.Meta:SetPoint("TOPRIGHT", strip, "TOPRIGHT", -SCROLLBAR_GUTTER, -(DETAIL_NAME_HEIGHT + ROW_LINE_GAP))
    strip.Meta:SetHeight(DETAIL_META_HEIGHT)
    strip.Play:SetPoint("TOPLEFT", strip, "TOPLEFT", textLeft,
        -(DETAIL_NAME_HEIGHT + ROW_LINE_GAP + DETAIL_META_HEIGHT + DETAIL_PLAY_GAP))
end

-- The opened list's cover: cell `artCell` of the cover sheet `artFile` (the
-- place of row `cellItem` when the row has no cell), the heart for Liked Songs, or nothing when it has none.
local function UpdateDetailCover(strip, model)
    local cover = strip.Cover
    if model.liked then
        local side = math.floor(DETAIL_COVER_SIZE * 0.6)
        local inset = (DETAIL_COVER_SIZE - side) / 2
        local tint = ns.Themes.Current().buttonIcon
        cover:SetSize(side, side)
        cover:SetPoint("TOPLEFT", strip, "TOPLEFT", ROW_PADDING + inset, -inset)
        cover:SetTexture(HEART_ICON)
        cover:SetTexCoord(0, 1, 0, 1)
        cover:SetVertexColor(tint.r, tint.g, tint.b, tint.a or 1)
        cover:Show()
        return
    end
    local path = model.artFile and ns.Player.ArtFilePath(model.artFile)
    if not path then
        cover:SetTexture(nil)
        cover:Hide()
        return
    end
    cover:SetSize(DETAIL_COVER_SIZE, DETAIL_COVER_SIZE)
    cover:SetPoint("TOPLEFT", strip, "TOPLEFT", ROW_PADDING, 0)
    cover:SetTexture(path)
    cover:SetTexCoord(Browser.CoverRect(model.cellItem or 0, model.artCell))
    cover:SetVertexColor(1, 1, 1, 1)
    cover:Show()
end

-- Sizes the Play button from its text. Measured again only when the text or
-- the font changes, not on every refresh.
-- Browser.FitButton(button, text) sizes a text button (an icon button whose glyph
-- is its label) from `text`. Also used by the Listen Along window.
function Browser.FitButton(button, text)
    local theme = ns.Themes.Current()
    local key = text .. ":" .. theme.fontFace .. ":" .. theme.fontSizeBody
    if button.fitKey == key then
        return
    end
    button.fitKey = key
    local glyph = button.Glyph
    ns.Themes.SetFont(glyph, theme, theme.fontSizeBody, "")
    glyph:SetText(text)
    button:SetWidth(Browser.PlayButtonWidth(ns.Widgets.NaturalTextWidth(glyph)))
end

-- Browser.UpdateDetailHeader(strip, model) draws an opened list's header.
-- model = { open, artFile, artCell, cellItem, playShown, liked }: `open` is the opened
-- list ({ name, kind, sub, total }), `artFile`, `artCell` and `cellItem` name its cover,
-- `liked` shows the heart instead.
function Browser.UpdateDetailHeader(strip, model)
    strip.Play:SetShown(model.playShown == true)
    local open = model.open
    UpdateDetailCover(strip, model)
    local meta = Browser.DetailMeta(open)
    if strip.shownMeta ~= meta then
        strip.shownMeta = meta
        strip.Meta:SetTextTruncated(meta)
    end
    local name = open and open.name or ""
    -- Cut to the label's width, with the full name in its tooltip. The width is
    -- part of the key (a theme change moves it); an unknown width shows the
    -- plain name and is tried again on the next refresh.
    local width = strip.Name:GetWidth()
    if type(width) == "number" and width > 0 then
        local key = name .. ":" .. width
        if strip.shownName ~= key then
            strip.shownName = key
            strip.Name:SetTextTruncated(name)
        end
    elseif strip.shownName ~= name then
        strip.shownName = name
        strip.Name:SetText(name)
    end
end

-- The Playlists window's header strip: the opened list's header with this
-- window's own Back and Play.
local function BuildHeaderStrip(strip)
    Browser.BuildDetailHeader(strip, {
        onBack = function() ns.Link.Library.Back() end,
        onPlay = function()
            local open = ns.State.Get().openList
            if open and MayPlayHere() then
                ns.Link.Controls.PlayList(open.item, nil)
            end
        end,
        backTip = ns.L.WOWIFY_PANE_PLAYLISTS_BACK_TIP,
        playTip = ns.L.WOWIFY_PANE_PLAYLISTS_PLAY_TIP,
    })
end

local function UpdateHeaderStrip(strip)
    local state = ns.State.Get()
    local open = state.openList
    local row = open and state.library and state.library.rows and state.library.rows[open.item + 1]
    Browser.UpdateDetailHeader(strip, {
        open = open,
        artFile = row and row.art or nil,
        artCell = row and row.cell or nil,
        cellItem = open and open.item or nil,
        playShown = Browser.ShowPlayButton(pick ~= nil),
        liked = open ~= nil and open.kind == ns.Link.Protocol.ROW_LIKED,
    })
end

-- ============================================================================
-- Row rendering
-- ============================================================================

-- The three one-line font strings a row uses. Created once per physical row
-- button (they are only ever hidden, never destroyed) and every bind shows the
-- ones it needs and hides the rest, since buttons are shared between row kinds.
local function EnsureRowTexts(button)
    if button.BrowserTop then
        return
    end
    local theme = ns.Themes.Current()
    local function Make(justify)
        local text = button:CreateFontString(nil, "OVERLAY")
        ns.Themes.SetFont(text, theme, theme.fontSizeSmall, "") -- a font before any text
        text:SetWordWrap(false)
        text:SetJustifyH(justify)
        return text
    end
    button.BrowserTop = Make("LEFT")
    button.BrowserBottom = Make("LEFT")
    button.BrowserRight = Make("RIGHT")
    button.BrowserRight:SetPoint("RIGHT", button, "RIGHT", -ROW_PADDING, 0)
    -- An index row's cover: a plain texture, set again on every bind.
    button.BrowserCover = button:CreateTexture(nil, "ARTWORK")
    button.BrowserCover:SetPoint("LEFT", button, "LEFT", ROW_PADDING, 0)
end

local function SetColor(text, color)
    text:SetTextColor(color.r, color.g, color.b, color.a)
end

-- Anchors the left-hand texts for the row's layout, leaving `reserve` units on
-- the right clear for the right-hand text. Two anchors on the same edge give
-- the text the row's width whatever it is, and a one-line font string cuts
-- what does not fit with an ellipsis.
local function AnchorTexts(button, layout, reserve, heading, left)
    local key = layout .. ":" .. reserve .. ":" .. (heading and "h" or "") .. ":" .. left
    if button.browserAnchorKey == key then
        return
    end
    button.browserAnchorKey = key
    local top, bottom = button.BrowserTop, button.BrowserBottom
    top:ClearAllPoints()
    bottom:ClearAllPoints()
    if layout == "single" then
        if heading then
            -- Sits just above the row's divider, which then reads as the
            -- heading's rule.
            top:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", ROW_PADDING, HEADING_LIFT)
            top:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -ROW_PADDING, HEADING_LIFT)
        else
            top:SetPoint("LEFT", button, "LEFT", ROW_PADDING, 0)
            top:SetPoint("RIGHT", button, "RIGHT", -ROW_PADDING, 0)
        end
        return
    end
    -- The two lines hang either side of the row's middle, a gap apart, so the
    -- block of both is centred whatever the font sizes are.
    local rightInset = -(ROW_PADDING + reserve)
    local half = ROW_LINE_GAP / 2
    top:SetPoint("BOTTOMLEFT", button, "LEFT", left, half)
    top:SetPoint("BOTTOMRIGHT", button, "RIGHT", rightInset, half)
    bottom:SetPoint("TOPLEFT", button, "LEFT", left, -half)
    bottom:SetPoint("TOPRIGHT", button, "RIGHT", rightInset, -half)
end

-- The width the row's left-hand texts have: the row, less both paddings and
-- what the right-hand text keeps. The button's own width when it is placed,
-- else the list's, else what the window's size and theme imply.
local function RowBoxWidth(button, reserve, left)
    local width = button:GetWidth()
    if type(width) ~= "number" or width <= 0 then
        local owner = button.ownerList
        width = owner and owner.ScrollBox and owner.ScrollBox:GetWidth()
    end
    if type(width) ~= "number" or width <= 0 then
        width = WINDOW_WIDTH - 2 * ns.Themes.Current().panelInset - SCROLLBAR_GUTTER
    end
    return width - left - ROW_PADDING - reserve
end

local function StringWidth(fontString)
    local measure = fontString.GetUnboundedStringWidth or fontString.GetStringWidth
    local width = measure(fontString)
    return type(width) == "number" and width or 0
end

-- The two buttons of a pick row, drawn on the row itself (a background and a text
-- each) so they are hidden with the row's other regions when another list takes
-- the button; a click is placed by Browser.PickZone.
local function EnsurePickChips(button)
    if button.BrowserChipPlay then
        return
    end
    local theme = ns.Themes.Current()
    local function Make()
        local chip = { Bg = button:CreateTexture(nil, "ARTWORK") }
        chip.Text = button:CreateFontString(nil, "OVERLAY")
        ns.Themes.SetFont(chip.Text, theme, theme.fontSizeSmall, "") -- a font before any text
        return chip
    end
    button.BrowserChipPlay = Make()
    button.BrowserChipQueue = Make()
end

local function HidePickChips(button)
    if button.BrowserChipPlay then
        for _, chip in ipairs({ button.BrowserChipPlay, button.BrowserChipQueue }) do
            chip.Bg:Hide()
            chip.Text:Hide()
        end
    end
end

-- Places and shows the two buttons; returns the width they take from the right.
local function ShowPickChips(button, theme)
    EnsurePickChips(button)
    local function Place(chip, text)
        ns.Themes.SetFont(chip.Text, theme, theme.fontSizeSmall, "")
        SetColor(chip.Text, theme.textAccent)
        chip.Text:SetText(text)
        local width = math.ceil(ns.Widgets.NaturalTextWidth(chip.Text)) + 2 * PICK_CHIP_PADDING
        local fill = theme.buttonBg.from
        chip.Bg:SetColorTexture(fill.r, fill.g, fill.b, fill.a)
        chip.Bg:SetSize(width, PICK_CHIP_HEIGHT)
        chip.Bg:ClearAllPoints()
        chip.Text:ClearAllPoints()
        chip.Text:SetPoint("CENTER", chip.Bg, "CENTER", 0, 0)
        chip.Bg:Show()
        chip.Text:Show()
        return width, chip.Bg
    end
    local queueWidth, queueBg = Place(button.BrowserChipQueue, ns.L.WOWIFY_PICK_ADD_QUEUE)
    queueBg:SetPoint("RIGHT", button, "RIGHT", -ROW_PADDING, 0)
    local playWidth, playBg = Place(button.BrowserChipPlay, ns.L.WOWIFY_PICK_PLAY_NOW)
    playBg:SetPoint("RIGHT", queueBg, "LEFT", -PICK_CHIP_GAP, 0)
    button.pickPlayWidth, button.pickQueueWidth = playWidth, queueWidth
    return queueWidth + PICK_CHIP_GAP + playWidth
end

-- Browser.BindTrackCover(button, data, coverSize): the picture square of a
-- song row of a list that has pictures. `button.BrowserCoverSpec` remembers
-- what the square holds (nil: another kind of row drew it last; false: empty;
-- else the spec), so binding the same picture again, which a scroll does for
-- every row it recycles, sets nothing, and a new cell of the same file moves
-- only the coordinates. A row with no picture (not answered, none) leaves the
-- square empty: its room stays.
function Browser.BindTrackCover(button, data, coverSize)
    local cover = button.BrowserCover
    local spec = Browser.TrackCoverSpec(data) or false
    local held = button.BrowserCoverSpec
    if held == spec and button.BrowserCoverSize == coverSize then return end
    if not spec then
        cover:SetTexture(nil)
        cover:Hide()
        button.BrowserCoverSpec, button.BrowserCoverSize = false, coverSize
        return
    end
    if button.BrowserCoverSize ~= coverSize or not held then
        cover:SetSize(coverSize, coverSize)
        cover:ClearAllPoints()
        cover:SetPoint("CENTER", button, "LEFT", ROW_PADDING + coverSize / 2, 0)
        button.BrowserCoverSize = coverSize
    end
    if not held then
        cover:SetVertexColor(1, 1, 1, 1)
    end
    if not held or held.path ~= spec.path then
        cover:SetTexture(spec.path)
        if ns.TimingOn then ns.Timing.Tex("songcovers", data.track) end
    end
    cover:SetTexCoord(spec.left, spec.right, spec.top, spec.bottom)
    cover:Show()
    button.BrowserCoverSpec = spec
end

-- `picking` is whether a song row offers the Listen Along pick buttons instead
-- of its length.
local function RenderRowFor(button, data, picking, isFirstBind)
    EnsureRowTexts(button)
    -- A button that changed owner has had every region hidden by the pane: the square holds nothing.
    if isFirstBind then button.BrowserCoverSpec = nil end
    local theme = ns.Themes.Current()
    local texts = Browser.RowTexts(data)
    local top, bottom, right = button.BrowserTop, button.BrowserBottom, button.BrowserRight
    HidePickChips(button) -- shown again below for a song row while picking

    ns.Themes.SetFont(top, theme, texts.role == "heading" and theme.fontSizeSmall or theme.fontSizeBody, "")
    if texts.role == "heading" then
        SetColor(top, theme.textAccent)
    elseif texts.role == "status" then
        SetColor(top, theme.textMuted)
    else
        SetColor(top, theme.textBody)
    end
    top:SetText(texts.top)
    top:Show()

    local reserve = 0
    if texts.layout == "two" then
        ns.Themes.SetFont(bottom, theme, theme.fontSizeSmall, "")
        SetColor(bottom, theme.textMuted)
        bottom:SetText(texts.bottom)
        bottom:Show()
        if picking and Browser.IsPickSong(data) then
            -- Picking: the song's length gives way to the two buttons.
            right:Hide()
            reserve = ShowPickChips(button, theme) + ROW_TEXT_GAP
        elseif texts.right ~= "" then
            ns.Themes.SetFont(right, theme, theme.fontSizeSmall, "")
            SetColor(right, theme.textMuted)
            right:SetText(texts.right)
            local width = math.max(ns.Widgets.NaturalTextWidth(right), 1)
            right:SetWidth(width)
            right:Show()
            reserve = width + ROW_TEXT_GAP
        else
            right:Hide()
        end
    else
        bottom:Hide()
        right:Hide()
    end
    -- The cover square of an index row: sized from the row height less a
    -- theme-spacing inset; it is set on every bind because rows are reused.
    local coverSize = Browser.CoverSize(ROW_HEIGHT, math.floor(theme.spacing / 2))
    local left = Browser.TextLeft(data, ROW_PADDING, coverSize, theme.spacing)
    local cover = button.BrowserCover
    local path, isIcon = Browser.CoverPath(data)
    if data.type == "track" and data.room == true then
        Browser.BindTrackCover(button, data, coverSize)
    elseif path then
        button.BrowserCoverSpec = nil
        -- The heart sits a little smaller inside the square than a cover does.
        local side = isIcon and math.floor(coverSize * 0.6) or coverSize
        cover:SetSize(side, side)
        cover:ClearAllPoints()
        cover:SetPoint("CENTER", button, "LEFT", ROW_PADDING + coverSize / 2, 0)
        cover:SetTexture(path)
        if not isIcon and ns.TimingOn then ns.Timing.Tex("covers", data.item) end
        if isIcon then
            cover:SetTexCoord(0, 1, 0, 1)
        else
            cover:SetTexCoord(Browser.CoverRect(data.item, data.cell))
        end
        local tint = isIcon and theme.buttonIcon
        if tint then
            cover:SetVertexColor(tint.r, tint.g, tint.b, tint.a or 1)
        else
            cover:SetVertexColor(1, 1, 1, 1)
        end
        cover:Show()
    else
        button.BrowserCoverSpec = nil
        cover:SetTexture(nil)
        cover:Hide()
    end
    AnchorTexts(button, texts.layout, reserve, texts.role == "heading", left)

    -- Measured here, once per bind, never per frame: a line wider than its box
    -- is shown cut, and the hover tooltip then carries the whole of it.
    button.tooltipText = Browser.CutTooltip(texts, StringWidth(top),
        texts.layout == "two" and StringWidth(bottom) or 0, RowBoxWidth(button, reserve, left))
end

local function RenderRow(button, data, _, isFirstBind)
    RenderRowFor(button, data, pick ~= nil, isFirstBind)
end

-- Browser.RenderRow(button, data, picking): draws one display row (index rows with a
-- cover, tracks, headings, status rows) the way the Playlists window does, for
-- another window built on the list pane. `picking` true draws a song row with
-- the two pick buttons (Browser.PickZoneFor places a click on them). `isFirstBind` is the list
-- pane's fourth argument: true when the button just came from another owner.
function Browser.RenderRow(button, data, picking, isFirstBind)
    RenderRowFor(button, data, picking == true, isFirstBind == true)
end

-- Sizes other windows built like this one share, in UI units.
function Browser.Metrics()
    return { windowWidth = WINDOW_WIDTH, windowHeight = WINDOW_HEIGHT, rowHeight = ROW_HEIGHT,
        headerStripHeight = HEADER_STRIP_HEIGHT, detailHeaderHeight = DETAIL_HEADER_HEIGHT,
        stripGap = HEADER_STRIP_GAP,
        scrollbarGutter = SCROLLBAR_GUTTER, noticeHeight = PICK_BANNER_HEIGHT,
        noticeSeconds = PICK_STATUS_SECONDS }
end

-- ============================================================================
-- The window
-- ============================================================================

local window, body, windowHeader
local banner, bannerText, bannerCancel -- the pick-a-song banner above the list
local side, edge = "RIGHT", "TOP" -- where the window sits now, kept for re-anchoring

local function Host()
    return ns.Player and ns.Player.GetFrame and ns.Player.GetFrame() or nil
end

-- The saved position lives in the player's per-character profile, next to the
-- player's own: WoWifyDB.profiles[<name - realm>].browserPosition = { x, y }.
local function SavedRecord()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    return profile and profile.browserPosition or nil
end

-- The window's scale relative to the screen's. It is a child of the player's
-- panel, so this is the player's scale, whatever the player itself is scaled by.
local function RelativeScale()
    local own, screen = window:GetEffectiveScale(), UIParent:GetEffectiveScale()
    if type(own) == "number" and type(screen) == "number" and screen > 0 and own > 0 then
        return own / screen
    end
    return 1
end

-- Puts the window on `which` side of the player, a theme-spacing gap away,
-- lined up with the player's `whichEdge` (TOP or BOTTOM). Both are remembered,
-- so a re-anchor that only knows the theme changed keeps them.
local function Anchor(which, whichEdge)
    local host = Host()
    if not (window and host) then
        return
    end
    side = which
    edge = whichEdge or edge
    local gap = ns.Themes.Current().spacing
    window:ClearAllPoints()
    if which == "LEFT" then
        window:SetPoint(edge .. "RIGHT", host, edge .. "LEFT", -gap, 0)
    else
        window:SetPoint(edge .. "LEFT", host, edge .. "RIGHT", gap, 0)
    end
end

-- Puts the window where the user left it: centred at the saved offset from the
-- screen's centre, to UIParent, clamped onto the screen. False when nothing is
-- saved. The client's own keep-on-screen logic is off while this places the
-- window (it would re-anchor the frame), and on again for dragging.
local function ApplySaved()
    local x, y = Browser.SavedToOffset(SavedRecord(), WINDOW_WIDTH, WINDOW_HEIGHT,
        RelativeScale(), UIParent:GetWidth(), UIParent:GetHeight())
    if x == nil then
        return false
    end
    window:SetClampedToScreen(false)
    window:ClearAllPoints()
    window:SetPoint("CENTER", UIParent, "CENTER", x, y)
    window:SetClampedToScreen(true)
    return true
end

-- Remembers where the window is now. A frame that has no rect yet records nothing.
local function SavePosition()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    if not (window and profile) then
        return
    end
    local saved = Browser.RectToSaved(window:GetLeft(), window:GetBottom(), window:GetRight(),
        window:GetTop(), RelativeScale(), UIParent:GetWidth(), UIParent:GetHeight())
    if saved then
        profile.browserPosition = saved
    end
end

-- Forgets the saved position: the window opens beside the player again.
function Browser.ResetPosition()
    local profile = ns.Player and ns.Player.GetProfile and ns.Player.GetProfile() or nil
    if profile then
        profile.browserPosition = nil
    end
    if window and window:IsShown() then
        Browser.Reposition()
    end
end

-- Places the window as it is meant to be right now without choosing a side
-- afresh: where the user left it, else where it last sat beside the player.
local function Place()
    if not ApplySaved() then
        Anchor(side, edge)
    end
end

-- Re-applies the window's placement. A saved position is used as it is, so the
-- window no longer follows the player; with none, the side and edge beside the
-- player are chosen again from where the player is now. Called when the window
-- is shown, after the player moved or was rescaled, and after a reset.
function Browser.Reposition()
    local host = Host()
    if not (window and host and window:IsShown()) then
        return
    end
    if ApplySaved() then
        return
    end
    local left, right = host:GetLeft(), host:GetRight()
    local screen = UIParent:GetWidth()
    local uiScale, hostScale = UIParent:GetEffectiveScale(), host:GetEffectiveScale()
    -- The player's rect is in its own scaled units, so the screen's width is
    -- taken in those units too.
    if type(screen) == "number" and type(uiScale) == "number" and type(hostScale) == "number" and hostScale > 0 then
        screen = screen * uiScale / hostScale
    end
    Anchor(Browser.Side(left, right, screen, WINDOW_WIDTH, ns.Themes.Current().spacing),
        Browser.Edge(host:GetTop(), WINDOW_HEIGHT))
end

-- Browser.OccupiedSide() -> side, edge | nil
--
-- Where the window sits beside the player right now ("RIGHT"/"LEFT", "TOP"/
-- "BOTTOM"), for another window that opens beside the player to keep off it;
-- nil while it is closed or the user has placed it somewhere of their own.
function Browser.OccupiedSide()
    if window and window:IsShown() and Browser.PlacementMode(SavedRecord()) == "default" then
        return side, edge
    end
    return nil
end

local function RefreshPlayerTabs()
    if ns.Player and ns.Player.RefreshTabs then
        ns.Player.RefreshTabs()
    end
end

-- The banner's sentence: the status of the last choice, else the invitation.
local notice, noticeSeq -- a sentence the banner shows for a few seconds outside pick mode

local function UpdateBanner()
    if not banner then
        return
    end
    local text = notice or pickStatus or ns.L.WOWIFY_PICK_BANNER
    local width = bannerText:GetWidth()
    if type(width) == "number" and width > 0 then
        bannerText:SetTextTruncated(text)
    else
        bannerText:SetText(text)
    end
end

-- Puts the list under the banner while picking, else at the top.
local function LayoutList()
    list:ClearAllPoints()
    list:SetPoint("TOPLEFT", body, "TOPLEFT", 0,
        (pick or notice) and -(PICK_BANNER_HEIGHT + ns.Themes.Current().spacing) or 0)
    list:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
end

-- Shows or hides the banner (pick mode, or a notice) and puts the list under it.
local function ApplyBanner()
    banner:SetShown(pick ~= nil or notice ~= nil)
    bannerCancel:SetShown(pick ~= nil)
    if pick then
        Browser.FitButton(bannerCancel, ns.L.WOWIFY_PICK_CANCEL)
    end
    LayoutList()
    UpdateBanner()
end

-- Shows or hides everything pick mode adds, and repaints the rows (their
-- buttons and the list's Play button change with it).
local function ApplyPick()
    if not window then
        return
    end
    pickStatus = nil
    ApplyBanner()
    list:Refresh(true)
    -- The Search window draws pick buttons on its song rows too.
    if ns.Search and ns.Search.Refresh then
        ns.Search.Refresh()
    end
end

-- Says `text` on the banner for a few seconds, whether or not a song is being picked.
ShowNotice = function(text)
    if not banner then
        return
    end
    notice = text
    noticeSeq = (noticeSeq or 0) + 1
    local mine = noticeSeq
    ApplyBanner()
    C_Timer.After(PICK_STATUS_SECONDS, function()
        if noticeSeq == mine and notice then
            notice = nil
            ApplyBanner()
        end
    end)
end

-- Says `text` on the banner for a few seconds.
SetPickStatus = function(text)
    if not (pick and banner) then
        return
    end
    pickStatus = text
    pickStatusSeq = (pickStatusSeq or 0) + 1
    local mine = pickStatusSeq
    UpdateBanner()
    C_Timer.After(PICK_STATUS_SECONDS, function()
        if pickStatusSeq == mine and pickStatus then
            pickStatus = nil
            UpdateBanner()
        end
    end)
end

local function BuildBanner()
    banner = CreateFrame("Frame", nil, body)
    banner:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
    banner:SetPoint("TOPRIGHT", body, "TOPRIGHT", 0, 0)
    banner:SetHeight(PICK_BANNER_HEIGHT)
    banner:Hide()
    bannerCancel = ns.Widgets.CreateIconButton(banner, {
        icon = { glyph = ns.L.WOWIFY_PICK_CANCEL },
        onClick = function() Browser.CancelPick() end,
    })
    bannerCancel:SetPoint("RIGHT", banner, "RIGHT", 0, 0)
    bannerText = ns.Widgets.CreateLabel(banner, "body")
    bannerText:SetPoint("LEFT", banner, "LEFT", 0, 0)
    bannerText:SetPoint("RIGHT", bannerCancel, "LEFT", -HEADER_STRIP_GAP, 0)
    bannerText:SetHeight(PICK_BANNER_HEIGHT)
end

local function EnsureBuilt()
    if window then
        return true
    end
    local host = Host()
    if not host then
        return false
    end

    window = ns.Widgets.CreatePanel(host, { width = WINDOW_WIDTH, height = WINDOW_HEIGHT })
    window:Hide() -- build every child while it is not on screen, as the player does
    window:EnableMouse(true) -- clicks on the window must not fall through to the world
    ns.Widgets.StackWindow(window)

    -- The header drags the window (left button). When the drag ends the new place
    -- is saved and applied again, which also re-anchors the window to the screen
    -- instead of to the player it started out beside.
    window:SetClampedToScreen(true)
    local header = ns.Widgets.CreateHeader(window, ns.L.WOWIFY_TAB_PLAYLISTS)
    header.OnDragStopped = function()
        SavePosition()
        ApplySaved()
    end
    windowHeader = header
    -- The player's Lock setting holds this window in place too.
    local player = ns.Player
    header:SetDragEnabled(not (player and player.IsLocked and player.IsLocked()))

    -- Under the header, inside the panel's content area; re-placed on a theme
    -- change since the header height, spacing and insets are theme tokens.
    body = CreateFrame("Frame", nil, window)
    ns.Widgets.AttachThemeAutoRestyle(body, function(theme)
        body:ClearAllPoints()
        body:SetPoint("TOPLEFT", window.Content, "TOPLEFT", 0, -(ns.Widgets.HeaderHeight(theme) + theme.spacing))
        body:SetPoint("BOTTOMRIGHT", window.Content, "BOTTOMRIGHT", 0, 0)
        Place()
    end)

    list = ns.Panes.List.Create(body, {
        rowHeight = ROW_HEIGHT,
        getData = GetData,
        renderRow = RenderRow,
        onClick = OnRowClick,
        isClickable = IsRowClickable,
        getViewKey = GetViewKey,
        onLastVisible = OnLastVisible,
        onHover = OnRowHover,
        getEmptyText = GetEmptyText,
        emptyText = ns.L.WOWIFY_PANE_PLAYLISTS_EMPTY,
        timed = true,
        header = {
            height = DETAIL_HEADER_HEIGHT,
            build = BuildHeaderStrip,
            update = UpdateHeaderStrip,
            isShown = DetailShown,
        },
    })
    BuildBanner()
    LayoutList()

    -- The tab lights while the window is open; the side is chosen afresh each
    -- time the window appears (the player may have moved while it was away).
    window:HookScript("OnShow", function()
        Browser.Reposition()
        RefreshPlayerTabs()
    end)
    -- Closing the window ends pick mode: the invitation is not left waiting.
    window:HookScript("OnHide", function()
        RefreshPlayerTabs()
        Browser.CancelPick()
    end)
    return true
end

-- Browser.Pick(onPicked) opens the window in pick-a-song mode: a banner with a
-- Cancel button, and a song row offers Play now and Add to queue instead of
-- playing. When one is chosen the song's id is looked up and
-- onPicked(trackId, title, artist, "now" | "queue") is called; it returns
-- ok, why (the session's Request), which the banner reports. Pick mode stays on
-- until Browser.CancelPick, the window closing or the session ending. False when
-- the window cannot be opened.
function Browser.Pick(onPicked)
    if type(onPicked) ~= "function" or not Browser.Show() then
        return false
    end
    pick = { onPicked = onPicked, seq = 0 }
    ApplyPick()
    return true
end

function Browser.CancelPick()
    if pick then
        pick = nil
        ApplyPick()
    end
end

function Browser.IsPicking()
    return pick ~= nil
end

-- Called by the player when its Lock setting changes: a locked player also
-- holds this window where it is.
function Browser.SetLocked(locked)
    if windowHeader then
        windowHeader:SetDragEnabled(not locked)
    end
end

-- Opens the window; false when it cannot be opened (the player is not built).
-- It stays open when the player changes layout.
function Browser.Show()
    if not EnsureBuilt() then
        return false
    end
    window:Show()
    return true
end

function Browser.Hide()
    if window then
        window:Hide()
    end
end

function Browser.Toggle()
    if window and window:IsShown() then
        Browser.Hide()
    else
        Browser.Show()
    end
end

-- Open, whether or not the player is on screen right now.
function Browser.IsShown()
    return window ~= nil and window:IsShown()
end

-- Open and actually on screen (the player is shown too).
function Browser.IsVisible()
    return window ~= nil and window:IsVisible()
end
