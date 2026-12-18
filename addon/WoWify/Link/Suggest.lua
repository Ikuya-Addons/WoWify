local _, ns = ...

-- Suggest: the lines of the suggestion list under a search box, and how a
-- match is ranked. Pure logic: no frames, no timers. A line is one of
--   { type = "recent", text }
--   { type = "library", item, kind, name, sub, art, cell, count }   item: 0-based row of the library index
--   { type = "spotify", item, kind, name, sub, art, cell, count }   item: 0-based row of the search result
-- (`art` is the picture's file and `cell` its cell, nil for the place item % 16)
-- (both with `label`: what the line is, then its sub, see Suggest.Label)
--   { type = "searching" }                                     always last, cannot be picked
--   { type = "clear" }                                         last when present
local Suggest = {}
ns.Link = ns.Link or {}
ns.Link.Suggest = Suggest

Suggest.MAX_VISIBLE = 8  -- lines the dropdown shows at once; the rest scroll
Suggest.MAX_LINES = 24   -- lines Build returns at most
Suggest.MAX_RECENT_MATCHES = 3
Suggest.MAX_LIBRARY_MATCHES = 5
Suggest.MAX_RECENTS_SHOWN = 10

local LABEL_SEPARATOR = " - " -- the detail header's (Browser.DetailMeta)

-- Suggest.Label(kind, sub) -> what a line is, then its sub when it has one:
-- "Artist", "Song - <artist>", "Album - <artist>", "Playlist - <owner>". An artist
-- and Liked Songs get their kind word alone. Plain concatenation: the texts have
-- been escaped for display and are never read as patterns.
function Suggest.Label(kind, sub)
    local L, P = ns.L, ns.Link.Protocol
    local word, alone
    if kind == P.ROW_ARTIST then
        word, alone = L.WOWIFY_SEARCH_ARTIST, true
    elseif kind == P.ROW_SONG then
        word = L.WOWIFY_SEARCH_SONG
    elseif kind == P.ROW_COMPILATION then
        word = L.WOWIFY_PANE_PLAYLISTS_KIND_COMPILATION
    elseif P.IsAlbumRow(kind) then
        word = L.WOWIFY_PANE_PLAYLISTS_KIND_ALBUM
    elseif kind == P.ROW_LIKED then
        word, alone = L.WOWIFY_PANE_PLAYLISTS_KIND_PLAYLIST, true
    elseif kind == P.ROW_PLAYLIST then
        word = L.WOWIFY_PANE_PLAYLISTS_KIND_PLAYLIST
    else
        return ""
    end
    if alone or type(sub) ~= "string" or sub == "" then return word end
    return word .. LABEL_SEPARATOR .. sub
end
Suggest.LIBRARY_SCAN_LIMIT = 1000
Suggest.GIVE_UP_SECONDS = 8

local lower, find, byte = string.lower, string.find, string.byte

-- A word starts after a byte that is neither a letter, a digit nor part of a
-- UTF-8 sequence.
local function IsWordByte(b)
    return (b >= 48 and b <= 57) or (b >= 65 and b <= 90)
        or (b >= 97 and b <= 122) or b >= 128
end

-- Rank: 1 when query is at the start of name, 2 at the start of a word, 3
-- elsewhere, nil when absent. Plain, case-insensitive (ASCII) text; query is
-- already trimmed by the caller.
local function RankLowered(name, query)
    if type(name) ~= "string" then return nil end
    name = lower(name)
    local pos = find(name, query, 1, true)
    if not pos then return nil end
    if pos == 1 then return 1 end
    local found = pos
    while found do
        if not IsWordByte(byte(name, found - 1)) then return 2 end
        found = find(name, query, found + 1, true)
    end
    return 3
end

function Suggest.Rank(name, query)
    if type(query) ~= "string" or query == "" then return nil end
    return RankLowered(name, lower(query))
end

-- Sorted candidates: rank, then shorter text, then position.
local function Ordered(candidates)
    table.sort(candidates, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.length ~= b.length then return a.length < b.length end
        return a.index < b.index
    end)
    return candidates
end

local function Trim(text)
    if type(text) ~= "string" then return "" end
    return (text:match("^%s*(.-)%s*$"))
end

local function ResultLine(kind, item, row)
    return { type = kind, item = item, kind = row.kind, name = row.name,
        sub = row.sub, art = row.art, cell = row.cell, count = row.count, label = Suggest.Label(row.kind, row.sub) }
end

-- The kind family a playlist or album line is compared within; nil for any other.
local function Family(kind)
    local P = ns.Link.Protocol
    if kind == P.ROW_PLAYLIST then return "playlist" end
    if P.IsAlbumRow(kind) then return "album" end
    return nil
end

-- The key a library line is known by to the duplicate rule: family, name and sub as shown.
local function DuplicateKey(family, name, sub)
    return family .. "\1" .. tostring(name) .. "\1" .. tostring(sub or "")
end

function Suggest.Build(input)
    local typed = Trim(input.typed)
    local recents = input.recents or {}
    local lines = {}
    local MAX = Suggest.MAX_LINES

    if typed == "" then
        local n = math.min(#recents, Suggest.MAX_RECENTS_SHOWN)
        if n == 0 then return lines end
        for i = 1, n do lines[i] = { type = "recent", text = recents[i] } end
        lines[#lines + 1] = { type = "clear" }
        return lines
    end

    local rawQuery = lower(typed)

    -- Recent searches are saved raw; typed text is raw as well.
    local found = {}
    for i = 1, #recents do
        local text = recents[i]
        local rank = RankLowered(text, rawQuery)
        if rank then found[#found + 1] = { rank = rank, length = #text, index = i } end
    end
    Ordered(found)
    for i = 1, math.min(#found, Suggest.MAX_RECENT_MATCHES) do
        lines[#lines + 1] = { type = "recent", text = recents[found[i].index] }
    end

    -- Names that came over the link are escaped for display (each | doubled).
    local escaped = typed:gsub("|", "||")
    local escapedQuery = lower(escaped)
    local listed -- library playlists and albums already in the list, for the duplicate rule
    local rows = input.libraryRows
    if rows then
        local P = ns.Link.Protocol
        found = {}
        for i = 1, math.min(#rows, Suggest.LIBRARY_SCAN_LIMIT) do
            local row = rows[i]
            local kind = row.kind
            if kind == P.ROW_LIKED or kind == P.ROW_PLAYLIST or kind == P.ROW_ALBUM then
                local rank = RankLowered(row.name, escapedQuery)
                if rank then found[#found + 1] = { rank = rank, length = #row.name, index = i } end
            end
        end
        Ordered(found)
        for i = 1, math.min(#found, Suggest.MAX_LIBRARY_MATCHES) do
            local index = found[i].index
            local row = rows[index]
            lines[#lines + 1] = ResultLine("library", index - 1, row)
            local family = Family(row.kind)
            if family then
                listed = listed or {}
                listed[DuplicateKey(family, row.name, row.sub)] = true
            end
        end
    end

    local spotify = input.spotify
    if spotify then
        if spotify.arrived == true then
            local skip = spotify.skip
            local list = spotify.rows or {}
            for i = 1, #list do
                if #lines >= MAX then break end
                local row = list[i]
                local family = listed and Family(row.kind)
                local repeated = family and listed[DuplicateKey(family, row.name, row.sub)]
                if not (repeated or (skip and skip[row.kind])) then
                    lines[#lines + 1] = ResultLine("spotify", i - 1, row)
                end
            end
        elseif spotify.wanted == true and spotify.gaveUp ~= true and #lines < MAX then
            lines[#lines + 1] = { type = "searching" }
        end
    end
    return lines
end

-- Wanted(search, typed, asYouTypeOn, canSearch) -> are Spotify's lines worth waiting
-- for under the box, i.e. is a search for `typed` still on its way (or yet to be
-- sent). The setting is on, the player can search, enough characters are typed, and
-- either the shown set is for other text, or it is this text's own search still
-- loading at depth 0. A finished, failed or opened set of the same text is not
-- followed by any search. Both windows use this rule.
function Suggest.Wanted(search, typed, asYouTypeOn, canSearch)
    if canSearch ~= true or asYouTypeOn ~= true then return false end
    if not ns.Link.Search.ShouldAutoSubmit(true, typed, nil) then return false end
    if type(search) ~= "table" then return true end
    if search.query ~= ns.Link.Protocol.ClipSearchText(typed) then return true end
    return (search.depth or 0) == 0 and search.status == "loading"
end

-- SpotifyInput: the part of the builder input that comes from the search
-- state. The rows count only when they are the finished result set of the text
-- now typed, not of an older text or of an opened page.
function Suggest.SpotifyInput(search, typed, wanted, gaveUp, skip)
    local arrived = type(search) == "table"
        and search.rev ~= 0
        and (search.depth or 0) == 0
        and search.status == "ok"
        and search.query == ns.Link.Protocol.ClipSearchText(typed)
    return {
        wanted = wanted == true,
        gaveUp = gaveUp == true,
        skip = skip,
        arrived = arrived,
        rows = arrived and search.rows or nil,
    }
end

-- The number of lines that can be highlighted and picked.
function Suggest.SelectableCount(lines)
    local n = 0
    for i = 1, #lines do
        if lines[i].type ~= "searching" then n = n + 1 end
    end
    return n
end
