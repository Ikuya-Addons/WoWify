local _, ns = ...

-- Row builders for the full player's lists and grids: they turn the main addon's
-- model rows into the rows a virtual list draws. Pure logic. Row kinds and the
-- strings are passed in (`protocol` is the main addon's Link.Protocol, `strings`
-- its string table), so nothing here reads a global.

local Rows = {}
ns.Rows = Rows

-- Which sidebar filter each index kind belongs to. Recent rows and kinds not named
-- here show only without a filter.
local function FilterOf(kind, protocol)
    if kind == protocol.ROW_PLAYLIST or kind == protocol.ROW_LIKED then return "playlists" end
    if kind == protocol.ROW_ALBUM then return "albums" end
    return nil
end

-- Rows.Chips(indexView, protocol, strings) -> { { filter, label }, ... }
-- Only for the kinds the held rows contain, playlists first. The labels are the main
-- addon's section headings (`strings` is its string table).
function Rows.Chips(indexView, protocol, strings)
    local has = {}
    local rows = indexView.rows or {}
    for i = 1, #rows do
        local f = FilterOf(rows[i].kind, protocol)
        if f then has[f] = true end
    end
    local chips = {}
    if has.playlists then chips[#chips + 1] = { filter = "playlists", label = strings.WOWIFY_SEARCH_PLAYLISTS } end
    if has.albums then chips[#chips + 1] = { filter = "albums", label = strings.WOWIFY_SEARCH_ALBUMS } end
    return chips
end

-- Rows.Sidebar(indexView, filter, protocol) -> rows
--   { type = "item", item, kind, name, sub, art }   `item` is the 0-based index row
--   { type = "loading" } / { type = "failed" }       last
-- `filter` is nil, "playlists" or "albums"; one that matches no row is ignored.
function Rows.Sidebar(indexView, filter, protocol)
    local src = indexView.rows or {}
    if filter then
        local any = false
        for i = 1, #src do
            if FilterOf(src[i].kind, protocol) == filter then any = true break end
        end
        if not any then filter = nil end
    end
    local out = {}
    for i = 1, #src do
        local r = src[i]
        if not filter or FilterOf(r.kind, protocol) == filter then
            out[#out + 1] = { type = "item", item = i - 1, kind = r.kind, name = r.name, sub = r.sub, art = r.art,
                cell = r.cell }
        end
    end
    if indexView.failed then
        out[#out + 1] = { type = "failed" }
    elseif indexView.loading then
        out[#out + 1] = { type = "loading" }
    end
    return out
end

-- Rows.Tiles(tiles, columns) -> strips of up to `columns` tiles { item, kind, name, sub, art }.
-- An entry without `item` is numbered by its place (0-based).
function Rows.Tiles(tiles, columns)
    columns = math.max(1, math.floor(tonumber(columns) or 1))
    local strips, strip = {}, nil
    for i = 1, #tiles do
        local t = tiles[i]
        if not strip or #strip >= columns then
            strip = {}
            strips[#strips + 1] = strip
        end
        strip[#strip + 1] = { item = t.item or (i - 1), kind = t.kind, name = t.name, sub = t.sub, art = t.art,
            cell = t.cell }
    end
    return strips
end

-- Rows.Songs(view, playing) -> rows of an opened list
--   { type = "track", track, title, artist, duration, isPlaying, art, cell, room }
--   `track` is 0-based; `art` (nil: not answered, 0: none, else the art file) and `cell`
--   are the song's picture; `room` is whether the list has pictures, so the row keeps its square
--   then { type = "loading" } / { type = "failed" }
-- `playing` is { title, artist } of the current song, or nil.
function Rows.Songs(view, playing)
    local out = {}
    local src = view.rows or {}
    local room = view.songArt == true
    local pt, pa = playing and playing.title, playing and playing.artist
    for i = 1, #src do
        local r = src[i]
        out[#out + 1] = { type = "track", track = i - 1, title = r.title, artist = r.artist,
            duration = r.duration, isPlaying = pt ~= nil and r.title == pt and r.artist == pa,
            art = r.art, cell = r.cell, room = room }
    end
    if view.failed then
        out[#out + 1] = { type = "failed" }
    elseif view.loading then
        out[#out + 1] = { type = "loading" }
    end
    return out
end

-- Rows.Heading(kind, isArtistPage, protocol, strings) -> the heading over a run of `kind`,
-- worded as the small search window words it.
function Rows.Heading(kind, isArtistPage, protocol, strings)
    if kind == protocol.ROW_SONG then
        return isArtistPage and strings.WOWIFY_SEARCH_TOP_SONGS or strings.WOWIFY_SEARCH_SONGS
    end
    if kind == protocol.ROW_ARTIST then
        return isArtistPage and strings.WOWIFY_SEARCH_RELATED_ARTISTS or strings.WOWIFY_SEARCH_ARTISTS
    end
    if kind == protocol.ROW_ALBUM then return strings.WOWIFY_SEARCH_ALBUMS end
    if kind == protocol.ROW_SINGLE then return strings.WOWIFY_SEARCH_SINGLES end
    if kind == protocol.ROW_COMPILATION then return strings.WOWIFY_SEARCH_COMPILATIONS end
    if kind == protocol.ROW_APPEARS_ON then return strings.WOWIFY_SEARCH_APPEARS_ON end
    return strings.WOWIFY_SEARCH_PLAYLISTS
end

-- Rows.Results(view, columns, isArtistPage, protocol, strings) -> rows of a result set
--   { type = "header", text }
--   { type = "song", item, title, artist, duration }   a song row; `item` is the result row (0-based)
--   { type = "tiles", tiles = { { item, kind, name, sub, art }, ... } }   one strip
--   then { type = "loading" } / { type = "failed" }
function Rows.Results(view, columns, isArtistPage, protocol, strings)
    local src = view.rows or {}
    local out = {}
    -- The order the rows are drawn in, as positions in `src`. A mixed set (Spotify's
    -- best-match order, kinds interleaved) is grouped by kind, the kinds in the order
    -- they first appear; every other set is drawn as it comes. Positions sent to the
    -- companion are always the positions in `src`.
    local order = {}
    if view.mixed == true and not isArtistPage then
        local byKind, kinds = {}, {}
        for n = 1, #src do
            local kind = src[n].kind
            if not byKind[kind] then
                byKind[kind] = {}
                kinds[#kinds + 1] = kind
            end
            local list = byKind[kind]
            list[#list + 1] = n
        end
        for k = 1, #kinds do
            local list = byKind[kinds[k]]
            for n = 1, #list do order[#order + 1] = list[n] end
        end
    else
        for n = 1, #src do order[n] = n end
    end
    local o = 1
    while o <= #order do
        local kind = src[order[o]].kind
        out[#out + 1] = { type = "header", text = Rows.Heading(kind, isArtistPage, protocol, strings) }
        local run = {}
        while o <= #order and src[order[o]].kind == kind do
            local i = order[o]
            local r = src[i]
            if kind == protocol.ROW_SONG then
                out[#out + 1] = { type = "song", item = i - 1, title = r.name, artist = r.sub, duration = r.count }
            else
                run[#run + 1] = { item = i - 1, kind = kind, name = r.name, sub = r.sub, art = r.art,
                    cell = r.cell }
            end
            o = o + 1
        end
        if #run > 0 then
            local strips = Rows.Tiles(run, columns)
            for s = 1, #strips do
                out[#out + 1] = { type = "tiles", tiles = strips[s] }
            end
        end
    end
    if view.failed then
        out[#out + 1] = { type = "failed" }
    elseif view.loading then
        out[#out + 1] = { type = "loading" }
    end
    return out
end
