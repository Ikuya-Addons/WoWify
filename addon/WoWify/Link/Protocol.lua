local _, ns = ...

-- Wire format shared with companion/internal/protocol/frame.go. The two must
-- behave identically; both run companion/internal/protocol/testdata/golden.json.
--
-- A frame is the bits of one generation packed into bytes:
--   magic(2) type(1) seq(1) index(1) count(1) length(1) payload(length) crc8(1)
-- The header is HEADER_BYTES (7, 56 bits), fixed. A reader fetches the header,
-- calls DecodeHeader to learn length, then fetches exactly length*8+8 more
-- bits (payload plus CRC). The CRC covers every byte before it. Indices are
-- 0-based. The addon only decodes frames; it never encodes them. Bytes are
-- plain Lua arrays of integers 0-255.
--
-- length is read before the CRC can be verified, so a corrupt length is only
-- caught by the CRC check one step later and the frame is then discarded.
-- Never trust length for anything but sizing the next read.

ns.Link = ns.Link or {}
local Protocol = {}
ns.Link.Protocol = Protocol

Protocol.HEADER_BYTES = 7
Protocol.HEADER_BITS = Protocol.HEADER_BYTES * 8 -- 56
Protocol.MAX_CHUNK_PAYLOAD = 255
Protocol.FRAME_BYTES = Protocol.HEADER_BYTES + Protocol.MAX_CHUNK_PAYLOAD + 1
-- A MAXIMUM, not a fixed size: most frames are far shorter. Encoders start
-- another generation rather than exceed it.
Protocol.BITS_PER_GENERATION = Protocol.FRAME_BYTES * 8
Protocol.MAGIC0 = 0x57
Protocol.MAGIC1 = 0x46

Protocol.MSG_HELLO = 0x01
Protocol.MSG_COMMAND = 0x02
Protocol.MSG_STATE = 0x03
-- addon to companion: "answer me in slot S", S a uint32 big-endian.
Protocol.MSG_REQUEST = 0x04
-- addon to companion: "answer with the queue in slot S", the payload the same
-- as MSG_REQUEST's. companion to addon: MSG_QUEUE, see DecodeQueue.
Protocol.MSG_QUEUE_REQUEST = 0x05
Protocol.MSG_QUEUE = 0x06
-- addon to companion: "answer with this library list in slot S", see
-- ListRequestTail. companion to addon: MSG_LIST, see DecodeList.
Protocol.MSG_LIST_REQUEST = 0x07
Protocol.MSG_LIST = 0x08

-- MSG_COMMAND payloads (companion/internal/protocol/command.go). play, pause,
-- next, prev = [id]; seek = [id, ms u32 BE]; shuffle = [id, 0|1];
-- like = [id, 0|1]; repeat = [id, 0|1|2 (off, all, one)].
Protocol.CMD_PLAY = 0x01
Protocol.CMD_PAUSE = 0x02
Protocol.CMD_NEXT = 0x03
Protocol.CMD_PREV = 0x04
Protocol.CMD_SEEK = 0x05
Protocol.CMD_SHUFFLE = 0x06
Protocol.CMD_REPEAT = 0x07
Protocol.CMD_LIKE = 0x08
-- play-list = [id, rev u8, item u16 BE, track u16 BE]; track 0xFFFF = from the top.
Protocol.CMD_PLAY_LIST = 0x09
Protocol.PLAY_FROM_TOP = 0xFFFF
-- play-track = [id, trackId str, positionMs u32 BE]; queue-track = [id, trackId
-- str]; str is a u16 BE length and the bytes. A track id is exactly 22 ASCII
-- letters or digits.
Protocol.CMD_PLAY_TRACK = 0x0A
Protocol.CMD_QUEUE_TRACK = 0x0B
Protocol.TRACK_ID_BYTES = 22

-- IsTrackID reports whether s is a well-formed track id.
function Protocol.IsTrackID(s)
    return type(s) == "string" and #s == Protocol.TRACK_ID_BYTES and not s:find("[^%w]")
end

local function trackIdBytes(bytes, trackId)
    bytes[#bytes + 1] = 0
    bytes[#bytes + 1] = Protocol.TRACK_ID_BYTES
    for k = 1, #trackId do bytes[#bytes + 1] = trackId:byte(k) end
    return bytes
end

-- EncodePlayTrack returns the payload bytes of a CMD_PLAY_TRACK command, or
-- nil when trackId is not a track id. positionMs nil means 0.
function Protocol.EncodePlayTrack(trackId, positionMs)
    if not Protocol.IsTrackID(trackId) then return nil end
    local ms = math.max(0, math.min(math.floor(positionMs or 0), 4294967295))
    local bytes = trackIdBytes({ Protocol.CMD_PLAY_TRACK }, trackId)
    bytes[#bytes + 1] = math.floor(ms / 16777216) % 256
    bytes[#bytes + 1] = math.floor(ms / 65536) % 256
    bytes[#bytes + 1] = math.floor(ms / 256) % 256
    bytes[#bytes + 1] = ms % 256
    return bytes
end

-- EncodeQueueTrack returns the payload bytes of a CMD_QUEUE_TRACK command, or
-- nil when trackId is not a track id.
function Protocol.EncodeQueueTrack(trackId)
    if not Protocol.IsTrackID(trackId) then return nil end
    return trackIdBytes({ Protocol.CMD_QUEUE_TRACK }, trackId)
end

-- volume = [id, level u8 0..100]; queue-edit = [id, op u8, queueRev u8, index
-- u8, to u8]. Index and to are 0-based positions below MAX_QUEUE_TRACKS.
-- Remove and jump act on index (to is 0); move takes the song at index to
-- position to (index ~= to); clear takes neither (both 0).
Protocol.CMD_VOLUME = 0x0C
Protocol.CMD_QUEUE_EDIT = 0x0D
Protocol.QUEUE_OP_REMOVE = 1
Protocol.QUEUE_OP_JUMP = 2
Protocol.QUEUE_OP_MOVE = 3
Protocol.QUEUE_OP_CLEAR = 4
Protocol.MAX_VOLUME = 100

-- EncodeVolume returns the payload bytes of a CMD_VOLUME command, level
-- rounded to a whole number and clamped to 0..100, or nil for a non-number.
function Protocol.EncodeVolume(level)
    if type(level) ~= "number" or level ~= level then return nil end
    level = math.max(0, math.min(math.floor(level + 0.5), Protocol.MAX_VOLUME))
    return { Protocol.CMD_VOLUME, level }
end

-- EncodeQueueEdit returns the payload bytes of a CMD_QUEUE_EDIT command, or
-- nil when the arguments break the rules above or are not whole numbers.
function Protocol.EncodeQueueEdit(op, queueRev, index, to)
    for _, v in ipairs({ op or -1, queueRev or -1, index or -1, to or -1 }) do
        if type(v) ~= "number" or v ~= math.floor(v) or v < 0 or v > 255 then return nil end
    end
    local max = Protocol.MAX_QUEUE_TRACKS
    if index >= max or to >= max then return nil end
    if op == Protocol.QUEUE_OP_REMOVE or op == Protocol.QUEUE_OP_JUMP then
        if to ~= 0 then return nil end
    elseif op == Protocol.QUEUE_OP_MOVE then
        if index == to then return nil end
    elseif op == Protocol.QUEUE_OP_CLEAR then
        if index ~= 0 or to ~= 0 then return nil end
    else
        return nil
    end
    return { Protocol.CMD_QUEUE_EDIT, op, queueRev, index, to }
end

-- search = [id, op u8, item u16 BE, text str]; search-play = [id, searchRev u8,
-- item u16 BE, track u16 BE, action u8]. str is a u16 BE length and the bytes.
-- Ops: query (item 0, text = the query, empty text clears), artist (item = a
-- row of the current set, no text), back (item 0, no text). Actions: play now,
-- add to the queue. A search-play track is PLAY_FROM_TOP for the row itself.
-- MAX_SEARCH_BYTES is the most a query may hold: the whole command (6 bytes and
-- the text) has to fit the 64 payload bytes of one strip frame.
Protocol.CMD_SEARCH = 0x0E
Protocol.CMD_SEARCH_PLAY = 0x0F
Protocol.SEARCH_OP_QUERY = 1
Protocol.SEARCH_OP_ARTIST = 2
Protocol.SEARCH_OP_BACK = 3
-- Op 4 asks for the dropdown's set: the query's text (required) answered in Spotify's
-- best-match order, kinds mixed, at most 12 rows. Wire shape as the query's.
Protocol.SEARCH_OP_SUGGEST = 4
Protocol.SEARCH_ACT_PLAY = 1
Protocol.SEARCH_ACT_QUEUE = 2
Protocol.MAX_SEARCH_BYTES = 58

-- ClipSearchText returns s without leading and trailing whitespace and without
-- control characters (bytes below 0x20 and 0x7F), cut to MAX_SEARCH_BYTES on a
-- UTF-8 character boundary. Anything but a string gives "". The result is what
-- EncodeSearch accepts when s was valid UTF-8; invalid UTF-8 is left as it is
-- and refused there.
function Protocol.ClipSearchText(s)
    if type(s) ~= "string" then return "" end
    s = s:gsub("[%z\1-\31\127]", ""):match("^%s*(.-)%s*$")
    if #s <= Protocol.MAX_SEARCH_BYTES then return s end
    local cut = Protocol.MAX_SEARCH_BYTES
    -- Step back over continuation bytes to the start of the character that
    -- straddles the limit, and drop it whole.
    while cut > 0 do
        local c = s:byte(cut + 1)
        if c < 0x80 or c >= 0xC0 then break end
        cut = cut - 1
    end
    return (s:sub(1, cut):gsub("%s+$", ""))
end

local function isWhole(v, max)
    return type(v) == "number" and v == math.floor(v) and v >= 0 and v <= max
end

-- The high and low byte of a whole number 0..65535.
local function split16(v)
    return math.floor(v / 256), v % 256
end

-- EncodeSearch returns the payload bytes of a CMD_SEARCH command, or nil when
-- the arguments break the companion's rules: op one of the four, item a whole
-- number 0..65535 (0 for query and back), text a string of valid UTF-8 of at
-- most MAX_SEARCH_BYTES without control characters (empty for artist and
-- back). text nil means "".
function Protocol.EncodeSearch(op, item, text)
    text = text or ""
    if type(text) ~= "string" or not isWhole(item, 65535) then return nil end
    if #text > Protocol.MAX_SEARCH_BYTES or text:find("[%z\1-\31\127]") then return nil end
    if not Protocol.ValidUtf8(text) then return nil end
    if op == Protocol.SEARCH_OP_QUERY then
        if item ~= 0 then return nil end
    elseif op == Protocol.SEARCH_OP_SUGGEST then
        if item ~= 0 or text == "" then return nil end
    elseif op == Protocol.SEARCH_OP_ARTIST then
        if text ~= "" then return nil end
    elseif op == Protocol.SEARCH_OP_BACK then
        if item ~= 0 or text ~= "" then return nil end
    else
        return nil
    end
    local ih, il = split16(item)
    local bytes = { Protocol.CMD_SEARCH, op, ih, il, 0, #text }
    for k = 1, #text do bytes[#bytes + 1] = text:byte(k) end
    return bytes
end

-- EncodeSearchPlay returns the payload bytes of a CMD_SEARCH_PLAY command, or
-- nil when the arguments break the companion's rules: searchRev 1..255, item
-- and track whole numbers 0..65535 (track nil means PLAY_FROM_TOP), action one
-- of the two.
function Protocol.EncodeSearchPlay(searchRev, item, track, action)
    if track == nil then track = Protocol.PLAY_FROM_TOP end
    if not isWhole(searchRev, 255) or searchRev == 0 then return nil end
    if not isWhole(item, 65535) or not isWhole(track, 65535) then return nil end
    if action ~= Protocol.SEARCH_ACT_PLAY and action ~= Protocol.SEARCH_ACT_QUEUE then return nil end
    local ih, il = split16(item)
    local th, tl = split16(track)
    return { Protocol.CMD_SEARCH_PLAY, searchRev, ih, il, th, tl, action }
end

-- EncodeCommand builds a command payload as a byte array. arg is ignored for
-- commands that carry none.
function Protocol.EncodeCommand(id, arg)
    arg = arg or 0
    if id == Protocol.CMD_SEEK then
        local ms = math.max(0, math.min(4294967295, math.floor(tonumber(arg) or 0)))
        return { id, math.floor(ms / 16777216) % 256, math.floor(ms / 65536) % 256,
            math.floor(ms / 256) % 256, ms % 256 }
    elseif id == Protocol.CMD_SHUFFLE or id == Protocol.CMD_REPEAT or id == Protocol.CMD_LIKE then
        return { id, arg }
    end
    return { id }
end

-- Strict UTF-8 (no overlongs, no surrogates, max U+10FFFF).
function Protocol.ValidUtf8(s)
    local i, n = 1, #s
    while i <= n do
        local c = s:byte(i)
        local len, min
        if c < 0x80 then
            len, min = 1, 0
        elseif c >= 0xC2 and c <= 0xDF then
            len, min = 2, 0x80
        elseif c >= 0xE0 and c <= 0xEF then
            len, min = 3, 0x800
        elseif c >= 0xF0 and c <= 0xF4 then
            len, min = 4, 0x10000
        else
            return false
        end
        if i + len - 1 > n then return false end
        local cp = len == 1 and c or (c % (2 ^ (7 - len)))
        for k = 1, len - 1 do
            local cc = s:byte(i + k)
            if cc < 0x80 or cc > 0xBF then return false end
            cp = cp * 64 + (cc - 0x80)
        end
        if cp < min or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then return false end
        i = i + len
    end
    return true
end

-- A MSG_QUEUE body (companion/internal/protocol/queue.go): rev(1) count(1),
-- then per track title(str) artist(str) durationMs(u32), str being a u16
-- big-endian length and that many bytes of UTF-8; at most MAX_QUEUE_TRACKS
-- tracks. Everything else is rejected: truncation, trailing bytes, invalid
-- UTF-8. Strings are returned raw; the caller escapes them for display (see
-- Ingest.EscapeDisplay).
Protocol.MAX_QUEUE_TRACKS = 10

-- DecodeQueue returns rev, tracks ({ title, artist, durationMs } each), or nil
-- and a reason.
function Protocol.DecodeQueue(payload)
    if type(payload) ~= "table" then return nil, "not a table" end
    local n = #payload
    for k = 1, n do
        local v = payload[k]
        if type(v) ~= "number" or v < 0 or v > 255 or v % 1 ~= 0 then return nil, "bad byte" end
    end
    if n < 2 then return nil, "short queue" end
    local rev, count = payload[1], payload[2]
    if count > Protocol.MAX_QUEUE_TRACKS then return nil, "too many tracks" end
    local i = 3
    local function str()
        if i + 1 > n then return nil end
        local len = payload[i] * 256 + payload[i + 1]
        i = i + 2
        if i + len - 1 > n then return nil end
        local chars = {}
        for k = 0, len - 1 do chars[#chars + 1] = string.char(payload[i + k]) end
        i = i + len
        local s = table.concat(chars)
        if not Protocol.ValidUtf8(s) then return nil end
        return s
    end
    local tracks = {}
    for _ = 1, count do
        local title = str()
        local artist = title and str()
        if not artist or i + 3 > n then return nil, "truncated queue" end
        local ms = ((payload[i] * 256 + payload[i + 1]) * 256 + payload[i + 2]) * 256 + payload[i + 3]
        i = i + 4
        tracks[#tracks + 1] = { title = title, artist = artist, durationMs = ms }
    end
    if i ~= n + 1 then return nil, "trailing bytes" end
    return rev, tracks
end

-- Library lists (companion/internal/protocol/list.go).
Protocol.LIST_INDEX = 0
Protocol.LIST_TRACKS = 1
Protocol.LIST_COVERS = 2
-- LIST_TRACK_ID asks for the id of one song: item is the library row, offset the
-- song's index in it. The answer has count 0 or 1, the row a trackId str.
Protocol.LIST_TRACK_ID = 3
-- The search twins, asked with the search revision as rev: LIST_SEARCH is the
-- result rows (index rows, kinds up to ROW_APPEARS_ON), LIST_SEARCH_TRACKS the songs
-- of one result row (track rows), LIST_SEARCH_COVERS the cover file numbers of
-- result rows (plain numbers).
Protocol.LIST_SEARCH = 4
Protocol.LIST_SEARCH_TRACKS = 5
Protocol.LIST_SEARCH_COVERS = 6
-- As the item of a LIST_SEARCH request: the rows' covers are wanted with them.
Protocol.SEARCH_WITH_COVERS = 1
-- The lyric lines of the playing song, asked with the lyrics revision as rev,
-- item 0 and the index of the first line wanted as offset. A row is timeMs (u32
-- BE, 0 for every line of unsynced lyrics) and the text (u16 BE length + bytes,
-- at most LYRIC_LINE_BYTES, empty for a pause). total is the number of lines of
-- the whole lyric; LIST_OK with total 0 says the song has none.
Protocol.LIST_LYRICS = 7
Protocol.MAX_LYRIC_ROWS = 24
-- LIST_SEARCH_TRACK_ID asks for the id of one song of the search results: rev is
-- the search revision, item the result row, offset the song's index in that row
-- when it is an album or playlist (0 when the row is itself a song). The answer
-- has the body of LIST_TRACK_ID.
Protocol.LIST_SEARCH_TRACK_ID = 8
-- LIST_SONG_COVERS and LIST_SEARCH_SONG_COVERS ask for the album pictures of the
-- songs of an opened list: rev is the library (search) revision, item the list's
-- row, offset the first song row wanted. The answer echoes kind, item and offset;
-- rev is the current revision and total is the count of songs of the asked range
-- still being fetched. A row is two bytes, file then cell: file 0 is "no picture"
-- (cell then 0), cell 0 to 15 is the cell of a 4 x 4 sheet from the top left,
-- CELL_WHOLE is the whole file.
Protocol.LIST_SONG_COVERS = 9
Protocol.LIST_SEARCH_SONG_COVERS = 10
Protocol.MAX_SONG_COVER_ROWS = 30
Protocol.CELL_WHOLE = 255
-- ROW_PLACES is the item of a LIST_COVERS or LIST_SEARCH_COVERS request that asks
-- for the place of each row's picture: the answer echoes item ROW_PLACES and a row
-- is file(1) cell(1), as for the song covers. Any other item gets the old answer,
-- one file byte per row and item 0. NO_ROW_ART is the item of a LIST_INDEX or
-- LIST_SEARCH request that says the game draws pictures from places, so its rows
-- carry art 0.
Protocol.ROW_PLACES = 1
Protocol.NO_ROW_ART = 2
Protocol.LYRIC_LINE_BYTES = 180
Protocol.MAX_LYRIC_LINES = 400
Protocol.LIST_OK = 0
Protocol.LIST_LOADING = 1
Protocol.LIST_STALE = 2
Protocol.LIST_FAILED = 3
Protocol.LIST_NONE = 4
Protocol.ROW_RECENT = 1
Protocol.ROW_LIKED = 2
Protocol.ROW_PLAYLIST = 3
Protocol.ROW_ALBUM = 4
-- Search results only: a song (name = title, sub = first artist, count = length
-- in seconds) and an artist (sub empty, count 0).
Protocol.ROW_SONG = 5
Protocol.ROW_ARTIST = 6
-- An artist's page only: a release that is an album in all but its heading (a
-- single or EP, a compilation, another artist's release this artist appears on).
Protocol.ROW_SINGLE = 7
Protocol.ROW_COMPILATION = 8
Protocol.ROW_APPEARS_ON = 9

-- Protocol.IsAlbumRow(kind) -> whether a row of this kind opens and plays as an album.
function Protocol.IsAlbumRow(kind)
    return kind == Protocol.ROW_ALBUM or kind == Protocol.ROW_SINGLE
        or kind == Protocol.ROW_COMPILATION or kind == Protocol.ROW_APPEARS_ON
end
Protocol.MAX_LIST_ROWS = 40
-- A row's cover file is a sheet of COVER_SHEET_SIDE x COVER_SHEET_SIDE covers:
-- library row n (0-based) is cell n % (side * side), cells counted along the
-- rows from the top left. The companion's art.SheetSide is the same number.
Protocol.COVER_SHEET_SIDE = 4
Protocol.MAX_COVER_ROWS = 30

local function u16(v)
    v = math.max(0, math.min(math.floor(v or 0), 65535))
    return math.floor(v / 256), v % 256
end

-- Bit 0x80 of a list request's kind byte: the game asks for the answer at once,
-- without the companion holding it. The answer names the base kind.
Protocol.LIST_NO_HOLD = 0x80
-- Bit 0 of the optional flags byte that may follow the slot in a MSG_REQUEST
-- payload: the same ask for a state request.
Protocol.REQUEST_NO_HOLD = 0x01

-- A companion that knows the flags draws its session token as
-- random16 << 16 | marker12 << 4 | caps4. A token without the marker means no
-- capabilities. The capabilities are separate bits of caps4.
Protocol.TOKEN_MARKER = 0x5A7
Protocol.CAP_NO_HOLD = 1   -- obeys REQUEST_NO_HOLD and LIST_NO_HOLD
Protocol.CAP_ROW_PLACES = 2 -- answers row pictures by place (ROW_PLACES)

-- Protocol.TokenCaps(token) -> caps (0 to 15), 0 when the token has no marker.
-- Integer arithmetic only: Lua 5.1 has no bit operators.
function Protocol.TokenCaps(token)
    if type(token) ~= "number" or token < 0 or token % 1 ~= 0 then return 0 end
    if math.floor(token / 16) % 4096 ~= Protocol.TOKEN_MARKER then return 0 end
    return token % 16
end

-- Protocol.HasCap(caps, cap) -> whether bit `cap` (1, 2, 4 or 8) is set in `caps`.
function Protocol.HasCap(caps, cap)
    if type(caps) ~= "number" or type(cap) ~= "number" or cap < 1 then return false end
    return math.floor(caps / cap) % 2 == 1
end

-- ListRequestTail returns the 6 bytes of a MSG_LIST_REQUEST payload that
-- follow the 4-byte slot: kind, rev, item (u16 BE), offset (u16 BE). A
-- LIST_COVERS request sends item 0 and the first library row as the offset.
-- A truthy `noHold` adds LIST_NO_HOLD to the kind byte.
function Protocol.ListRequestTail(kind, rev, item, offset, noHold)
    local ih, il = u16(item)
    local oh, ol = u16(offset)
    if noHold then kind = kind + Protocol.LIST_NO_HOLD end
    return { kind, rev, ih, il, oh, ol }
end

-- EncodePlayList returns the 6 payload bytes of a CMD_PLAY_LIST command.
-- track nil means from the top.
function Protocol.EncodePlayList(rev, item, track)
    local ih, il = u16(item)
    local th, tl = u16(track or Protocol.PLAY_FROM_TOP)
    return { Protocol.CMD_PLAY_LIST, rev, ih, il, th, tl }
end

-- DecodeList reads a MSG_LIST body: kind(1) status(1) rev(1) item(u16)
-- offset(u16) total(u16) count(1), then count rows. An index row is
-- rowKind(1) name(str) sub(str) count(u16) art(1), art being the cover file
-- number (0 for none); a track row is title(str)
-- artist(str) durationMs(u32), as in the queue. A status other than LIST_OK
-- carries no rows. A LIST_COVERS body has rows of one byte each, the cover file
-- number (0 for none), and its total is how many rows are still being fetched.
-- A LIST_TRACK_ID or LIST_SEARCH_TRACK_ID body has no rows or one, a track id as a plain string.
-- A LIST_SONG_COVERS or LIST_SEARCH_SONG_COVERS row is file(1) cell(1), returned
-- as { file, cell }; so is a LIST_COVERS or LIST_SEARCH_COVERS row when item is
-- ROW_PLACES, and the list then has places = true.
-- A LIST_LYRICS row is timeMs(u32) text(str).
-- Returns { kind, status, rev, item, offset, total, rows }
-- (index rows { kind, name, sub, count, art }, track rows as DecodeQueue's, cover rows
-- plain numbers, lyric rows { timeMs, text }), or nil
-- and a reason. Strings are returned raw, like DecodeQueue's.
function Protocol.DecodeList(payload)
    if type(payload) ~= "table" then return nil, "not a table" end
    local n = #payload
    for k = 1, n do
        local v = payload[k]
        if type(v) ~= "number" or v < 0 or v > 255 or v % 1 ~= 0 then return nil, "bad byte" end
    end
    if n < 10 then return nil, "short list" end
    local list = {
        kind = payload[1], status = payload[2], rev = payload[3],
        item = payload[4] * 256 + payload[5], offset = payload[6] * 256 + payload[7],
        total = payload[8] * 256 + payload[9], rows = {},
    }
    local count = payload[10]
    if list.kind > Protocol.LIST_SEARCH_SONG_COVERS then return nil, "bad kind" end
    if list.status > Protocol.LIST_NONE then return nil, "bad status" end
    -- Rows of a search kind have the shape of their library twin.
    local covers = list.kind == Protocol.LIST_COVERS or list.kind == Protocol.LIST_SEARCH_COVERS
    local places = covers and list.item == Protocol.ROW_PLACES
    if places then
        -- Rows of file and cell, read as the song covers are.
        covers = false
        list.places = true
    end
    local songCovers = places or list.kind == Protocol.LIST_SONG_COVERS
        or list.kind == Protocol.LIST_SEARCH_SONG_COVERS
    local index = list.kind == Protocol.LIST_INDEX or list.kind == Protocol.LIST_SEARCH
    local lastRowKind = list.kind == Protocol.LIST_SEARCH and Protocol.ROW_APPEARS_ON or Protocol.ROW_ALBUM
    local maxRows = Protocol.MAX_LIST_ROWS
    if covers or places then
        maxRows = Protocol.MAX_COVER_ROWS
    elseif songCovers then
        maxRows = Protocol.MAX_SONG_COVER_ROWS
    elseif list.kind == Protocol.LIST_TRACK_ID or list.kind == Protocol.LIST_SEARCH_TRACK_ID then
        maxRows = 1
    elseif list.kind == Protocol.LIST_LYRICS then
        maxRows = Protocol.MAX_LYRIC_ROWS
    end
    if count > maxRows then return nil, "too many rows" end
    if list.status ~= Protocol.LIST_OK and count ~= 0 then return nil, "rows without ok" end
    local i = 11
    local function str()
        if i + 1 > n then return nil end
        local len = payload[i] * 256 + payload[i + 1]
        i = i + 2
        if i + len - 1 > n then return nil end
        local chars = {}
        for k = 0, len - 1 do chars[#chars + 1] = string.char(payload[i + k]) end
        i = i + len
        local s = table.concat(chars)
        if not Protocol.ValidUtf8(s) then return nil end
        return s
    end
    for _ = 1, count do
        if covers then
            if i > n then return nil, "truncated list" end
            list.rows[#list.rows + 1] = payload[i]
            i = i + 1
        elseif songCovers then
            if i + 1 > n then return nil, "truncated list" end
            local file, cell = payload[i], payload[i + 1]
            if (cell > 15 and cell ~= Protocol.CELL_WHOLE) or (file == 0 and cell ~= 0) then
                return nil, "bad cell"
            end
            i = i + 2
            list.rows[#list.rows + 1] = { file = file, cell = cell }
        elseif list.kind == Protocol.LIST_TRACK_ID or list.kind == Protocol.LIST_SEARCH_TRACK_ID then
            local id = str()
            if not id then return nil, "truncated list" end
            if not Protocol.IsTrackID(id) then return nil, "bad track id" end
            list.rows[#list.rows + 1] = id
        elseif list.kind == Protocol.LIST_LYRICS then
            if i + 3 > n then return nil, "truncated list" end
            local ms = ((payload[i] * 256 + payload[i + 1]) * 256 + payload[i + 2]) * 256 + payload[i + 3]
            i = i + 4
            local text = str()
            if not text then return nil, "truncated list" end
            list.rows[#list.rows + 1] = { timeMs = ms, text = text }
        elseif index then
            local rowKind = payload[i]
            if not rowKind or rowKind < Protocol.ROW_RECENT or rowKind > lastRowKind then
                return nil, "bad row kind"
            end
            i = i + 1
            local name = str()
            local sub = name and str()
            if not sub or i + 2 > n then return nil, "truncated list" end
            list.rows[#list.rows + 1] = { kind = rowKind, name = name, sub = sub,
                count = payload[i] * 256 + payload[i + 1], art = payload[i + 2] }
            i = i + 3
        else
            local title = str()
            local artist = title and str()
            if not artist or i + 3 > n then return nil, "truncated list" end
            local ms = ((payload[i] * 256 + payload[i + 1]) * 256 + payload[i + 2]) * 256 + payload[i + 3]
            i = i + 4
            list.rows[#list.rows + 1] = { title = title, artist = artist, durationMs = ms }
        end
    end
    if i ~= n + 1 then return nil, "trailing bytes" end
    return list
end

-- CRC-8, polynomial 0x07, init 0x00, no reflection, no final XOR. Lua 5.1 has
-- no bitwise operators, so this is arithmetic. CRC8("123456789") == 0xF4.
function Protocol.CRC8(bytes, last)
    local crc = 0
    for i = 1, last or #bytes do
        -- XOR crc with the byte, bit by bit.
        local a, b, x, bitv = crc, bytes[i], 0, 1
        for _ = 1, 8 do
            if (a % 2) ~= (b % 2) then x = x + bitv end
            a, b, bitv = math.floor(a / 2), math.floor(b / 2), bitv * 2
        end
        crc = x
        for _ = 1, 8 do
            if crc >= 0x80 then
                -- (crc << 1) & 0xFF, then XOR 0x07 (low three bits).
                local s = (crc * 2) % 256
                local low = s % 8
                local hi = s - low
                -- 0x07 XOR low: complement of low within three bits.
                crc = hi + (7 - low)
            else
                crc = crc * 2
            end
        end
    end
    return crc
end

-- DecodeHeader parses the first HEADER_BYTES of a frame. Returns
-- msgType, seq, chunkIndex, chunkCount, length, or nil, reason. Checks magic
-- and chunk numbers only; length is unverified until DecodeFrame checks the CRC.
function Protocol.DecodeHeader(bytes)
    if type(bytes) ~= "table" or #bytes < Protocol.HEADER_BYTES then
        return nil, "short header"
    end
    if bytes[1] ~= Protocol.MAGIC0 or bytes[2] ~= Protocol.MAGIC1 then
        return nil, "bad magic"
    end
    local index, count = bytes[5], bytes[6]
    if count == 0 or index >= count then return nil, "bad chunk index" end
    return bytes[3], bytes[4], index, count, bytes[7]
end

-- DecodeFrame validates one whole frame: header, exact length, CRC. Returns a
-- table { msgType, seq, index, count, length, payload = {bytes} } or nil, reason.
function Protocol.DecodeFrame(bytes)
    if type(bytes) ~= "table" then return nil, "not a table" end
    local n = #bytes
    if n < Protocol.HEADER_BYTES + 1 or n > Protocol.FRAME_BYTES then
        return nil, "bad length"
    end
    for i = 1, n do
        local v = bytes[i]
        if type(v) ~= "number" or v < 0 or v > 255 or v % 1 ~= 0 then
            return nil, "bad byte"
        end
    end
    local msgType, seq, index, count, length = Protocol.DecodeHeader(bytes)
    if not msgType then return nil, seq end -- on failure the second return is the reason
    if n ~= Protocol.HEADER_BYTES + length + 1 then return nil, "length mismatch" end
    if Protocol.CRC8(bytes, n - 1) ~= bytes[n] then return nil, "bad crc" end
    local payload = {}
    for i = Protocol.HEADER_BYTES + 1, n - 1 do payload[#payload + 1] = bytes[i] end
    return { msgType = msgType, seq = seq, index = index, count = count,
             length = length, payload = payload }
end

-- The slot channel.
-- A slot's data bytes are a prefix, then (for KIND_FRAME) one frame as above:
--   kind(1) slot(2, big-endian) nonce(4, big-endian) crc8(1)
-- The CRC covers the seven bytes before it. Mirrors protocol.SlotBody; both
-- run golden.json "slots".
Protocol.POOL_SIZE = 16384
-- The number of cover picture files, a001 to a255 in the art folder. Mirrors art.PoolSize in
-- companion/internal/art; no golden vector lists it, so nothing else pins the pair.
Protocol.ART_FILES = 255
Protocol.SLOT_PREFIX_BYTES = 8
Protocol.SLOT_KIND_FRAME = 0x01
Protocol.SLOT_KIND_NO_CHANGE = 0x02
Protocol.SLOT_KIND_SESSION = 0x03

-- DecodeSlotPrefix parses the first SLOT_PREFIX_BYTES of a slot. Returns
-- kind, slot, nonce (a number), or nil, reason. It checks the CRC only; whether
-- the kind is known and the slot and nonce are the expected ones is the
-- reader's business.
function Protocol.DecodeSlotPrefix(bytes)
    if type(bytes) ~= "table" or #bytes < Protocol.SLOT_PREFIX_BYTES then
        return nil, "short prefix"
    end
    if Protocol.CRC8(bytes, Protocol.SLOT_PREFIX_BYTES - 1) ~= bytes[Protocol.SLOT_PREFIX_BYTES] then
        return nil, "bad crc"
    end
    local nonce = ((bytes[4] * 256 + bytes[5]) * 256 + bytes[6]) * 256 + bytes[7]
    return bytes[1], bytes[2] * 256 + bytes[3], nonce
end
