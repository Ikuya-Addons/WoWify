local _, ns = ...

-- Search: decides what to ask the companion for next and folds the answers into
-- ns.State, the way Link/Library.lua does for the library. No frames and no
-- timers of its own: Session calls NextRequest and MarkAsked, Ingest calls
-- Apply, the Search window calls Submit, OpenArtist, Open, Back, Play and View.
--
-- State holds, under the one key `search` (replaced, never changed in place):
--   { query, title, rev, status, total, rows, open, depth }
--     query  what the user typed (clipped)
--     title  the name of the artist whose page is shown (depth 1), else nil
--     rev    the result set the rows belong to (0 until the first answer)
--     status "idle" | "loading" | "ok" | "failed" (the result rows)
--     rows   result rows { kind, name, sub, count, art } from offset 0
--     open   nil, or an opened album or playlist
--            { item, name, sub, kind, total, rows, status } with song rows
--            { title, artist, duration }
--     depth  0 for a result set of a query, 1 for an artist's page
--     mixed  true for a set of the suggest operation: Spotify's best-match order,
--            kinds mixed (also the set Back returns to from an artist's page it
--            was opened from); backMixed: the set one step back is mixed
-- It is nil while nothing was searched. `searchRev` and `canSearch` in State are
-- the companion's: the revision of its current result set (0 = none) and
-- whether it can search at all.
--
-- WHAT IS ASKED, in order, while the window is visible and the set is known:
-- the result rows of the revision the companion announces (paged, like the
-- library's index); the songs of the opened album or playlist, while the window
-- shows near their end; then the covers of the result rows, but only once the
-- set has been on screen a moment: COVER_SETTLE_SECONDS for a search sent while
-- typing (typing must not burn art files, of which there are 120 for the whole
-- UI load, shared with the library), COVER_SETTLE_FAST_SECONDS for one the user
-- asked for outright. While a list is open only its own row's cover is asked for,
-- when it has none, under the same pace and limit. Nothing is asked while the
-- window is hidden.
--
-- A NEW SET. Submit, OpenArtist and Back send a command and drop what is held
-- (rows are shown as loading, not dimmed). The old revision is still what State
-- announces until the companion has acted, so nothing is asked until the
-- announced revision differs from the one at the time of the command. The
-- companion bumps the revision at once for every command it acts on, so a
-- revision that has not moved after WAIT_SECONDS means the command never
-- arrived (or was refused): the search then falls back to the set the companion
-- still holds, with the query and depth that belonged to it, and says so in a
-- brief notice (State `searchNotice` counts them); with no set it goes idle.
-- Several commands sent close together expect as many revisions, and only the
-- one after the last command is fetched and shown (see Step). A revision that
-- changes by itself, or a stale answer naming a newer one, drops the rows in the
-- same way and they are fetched again. Answers for any other revision are
-- ignored.

ns.Link = ns.Link or {}
local Search = {}
ns.Link.Search = Search

-- The wait after a "loading" answer, the library's.
local RETRY_SECONDS = 0.15
-- The next page of an opened list is wanted while fewer than this many rows are
-- loaded beyond the last one on screen.
local LOOK_AHEAD = 40
local COVER_SETTLE_SECONDS = 0.7
local COVER_SETTLE_FAST_SECONDS = 0.1
-- The dropdown's pictures are asked 0.3 s after the link first looks at its lines (the session
-- is woken then, so it does not wait for its next tick), and only when a line has none.
local DROPDOWN_COVER_SETTLE_SECONDS = 0.3
local SETTLE_EPSILON = 0.000001 -- a wait that ends on its due time is over despite float dust
local COVER_ASK_SECONDS = 1     -- between covers requests, the library's pace
local COVER_ASK_FAST_SECONDS = 0.25 -- the same while a row near the top still has no answer
local COVER_FAST_ROWS = 10
local COVER_MAX_ASKS = 12       -- per result set, so a companion that never answers finally is left alone
local WAIT_SECONDS = 4
-- After a batch that held a suggest command has moved the revision once but fewer times
-- than it had commands, how long the revision must rest before it is taken as settled
-- (an older companion never answers the suggest command; a current one answers the
-- next command within this time).
local SUGGEST_SETTLE_SECONDS = 1.5
local NONE_GRACE_SECONDS = 8
local NONE_RETRY_SECONDS = 1
local TRACK_ID_SECONDS = 20 -- a song id not answered by then is given up, as the library's

-- Search as I type: from this many characters, this long after the last change.
Search.AUTO_MIN_CHARS = 2
Search.AUTO_DELAY_SECONDS = 0.5

local NIL = {} -- a patch value that clears the field

local asked          -- the request last shown: { kind, rev, item, offset }
local retryAt        -- do not ask before this time (after a "loading" answer)
local noneSince      -- when the first of the current run of "none" answers came
local coverAskedAt, coverAsks, lastWasCover = nil, 0, false
local lastWasSong = false -- was the request last shown a song pictures request?
local shownAt       -- when the current set was first seen with the window visible
local coverSettle = COVER_SETTLE_FAST_SECONDS -- how long the current set waits before its covers are asked
local lastVisible = 0
local pending        -- commands waiting for their revisions: see Search.NewPending
local heldSet        -- { query, title, depth } of the settled set before the commands, to fall back to
local noticeCount = 0
local trackReq       -- the song id wanted: { rev, item, offset, callback, at }
-- Set once a suggest command (Protocol.SEARCH_OP_SUGGEST) went unanswered: an older
-- companion does not know it, so typed searches are plain queries for the rest of the
-- session. No existing capability in State says what the companion understands, so
-- the unmoved revision is the only sign. Search.Reset forgets it.
local suggestUnsupported = false

local function Protocol() return ns.Link.Protocol end

local function Poke()
    local session = ns.Link.Session
    if session and session.Poke then session.Poke() end
end

-- SONG PICTURES. The songs of an opened playlist get the album picture the
-- companion holds for them, as the library's do (see Link/Library.lua): which
-- songs, when, and what is remembered is the tracker's (Link/SongCovers.lua);
-- this file asks, folds the answer into the open list's rows and hands pages
-- the pictures already known. The tracker is told the list's declared total
-- (open.total), not the rows loaded, so a list loading page by page keeps its memo.
local DEFAULT_VIEW_ROWS = 12 -- rows the window shows at once, until the window says
local songCovers          -- the tracker, made on first use
local viewRows = DEFAULT_VIEW_ROWS
local poker               -- pokes the session when the view being watched has rested

local function Tracker()
    if not songCovers and ns.Link.SongCovers then songCovers = ns.Link.SongCovers.New() end
    return songCovers
end

local function SongIdentity(rev, item)
    return ns.Link.SongCovers.Identity("search", rev, item)
end

local function WithRemembered(identity, rows, total)
    return ns.Link.SongCovers.Remembered(Tracker(), identity, rows, total)
end

local function SchedulePoke(dueAt)
    if not dueAt then return end
    poker = poker or ns.Link.SongCovers.NewPoker(Poke)
    poker(dueAt)
end

-- Ends the wanted song id: forgets it and tells the one waiting, once.
local function FinishTrackID(id)
    local req = trackReq
    trackReq = nil
    if req then req.callback(id) end
end

-- Forgets what has been asked and fetched, keeping nothing of the old set.
local function ForgetRequests()
    FinishTrackID(nil)
    asked, retryAt, noneSince = nil, nil, nil
    coverAskedAt, coverAsks, lastWasCover = nil, 0, false
    lastWasSong = false
    shownAt, lastVisible = nil, 0
    if songCovers then songCovers:Reset() end
end

-- THE LIVE SET. The companion holds one result set. Normally it is the one the
-- window shows (`search`); while the player types it is the one fetched for the
-- dropdown (`suggest`), and `search` stays exactly as it was, a picture only.
-- Everything that reads or writes "the set" below goes to the live key.
local function LiveKey(state)
    return (state or ns.State.Get()).suggest and "suggest" or "search"
end

-- Search.Live(state) -> the set the companion holds: suggest while typing, else search.
function Search.Live(state)
    return state.suggest or state.search
end

local function SetLive(set)
    ns.State.Set({ [LiveKey()] = set })
end

-- Replaces the live set with a copy that has `changes` applied (NIL clears).
local function Patch(changes)
    local key = LiveKey()
    local old = ns.State.Get()[key]
    if not old then return end
    local new = {}
    for k, v in pairs(old) do new[k] = v end
    for k, v in pairs(changes) do
        if v == NIL then new[k] = nil else new[k] = v end
    end
    ns.State.Set({ [key] = new })
end

local function PatchOpen(changes)
    local s = Search.Live(ns.State.Get())
    if not (s and s.open) then return end
    local open = {}
    for k, v in pairs(s.open) do open[k] = v end
    for k, v in pairs(changes) do open[k] = v end
    Patch({ open = open })
end

-- A copy of `rows` with `page` added at the end.
local function Appended(rows, page)
    local out = {}
    for i = 1, #rows do out[i] = rows[i] end
    for i = 1, #page do out[#out + 1] = page[i] end
    return out
end

function Search.Reset()
    ForgetRequests()
    pending, heldSet = nil, nil
    suggestUnsupported = false
    local state = ns.State.Get()
    if state.search ~= nil then ns.State.Set({ search = ns.State.CLEAR }) end
    if state.suggest ~= nil then ns.State.Set({ suggest = ns.State.CLEAR }) end
end

-- ---- Commands waiting for their revisions (pure) -------------------------------

-- Search.NewPending(rev, now) -> the wait for the revision after one command sent
-- while the companion announced `rev`.
function Search.NewPending(rev, now)
    return { from = rev, at = now, expected = 1, last = rev, changes = 0, changedAt = nil, suggest = false }
end

-- Search.AddCommand(p, now, withdrawn) -> the wait after one more command was
-- handed to the session. `withdrawn` of the commands before it never reached the
-- strip (the newer one replaced them), so the companion never saw them.
function Search.AddCommand(p, now, withdrawn)
    local expected = math.max(p.expected - (tonumber(withdrawn) or 0), 0) + 1
    return { from = p.from, at = now, expected = expected, last = p.last, changes = p.changes,
        changedAt = p.changedAt, suggest = p.suggest }
end

-- Search.Step(p, now, rev) -> verdict, p'
--   "wait"    more revisions are expected, or none has come yet
--   "settled" the revision after the last command is `rev`: fetch and show it
--   "lost"    nothing moved for WAIT_SECONDS: the command never arrived
-- Every change of the announced revision counts as one, though two bumps seen in
-- one state count once; the companion then has said all it will once the
-- revision has been still for WAIT_SECONDS.
function Search.Step(p, now, rev)
    local changes, last, changedAt = p.changes, p.last, p.changedAt
    if rev ~= last then changes, last, changedAt = changes + 1, rev, now end
    local verdict = "wait"
    if changes >= p.expected then
        verdict = "settled"
    elseif changes > 0 and now - changedAt >= WAIT_SECONDS then
        verdict = "settled"
    elseif p.suggest and changes > 0 and Search.Missing(p, rev) and now - changedAt >= SUGGEST_SETTLE_SECONDS then
        -- A batch with a suggest command whose answers are fewer than the commands: an
        -- older companion, which ignored the suggest command, has said all it will.
        verdict = "settled"
    elseif changes == 0 and now - p.at >= WAIT_SECONDS then
        verdict = "lost"
    end
    return verdict, { from = p.from, at = p.at, expected = p.expected, last = last, changes = changes,
        changedAt = changedAt, suggest = p.suggest }
end

-- Search.Missing(p, rev) -> true when the revision moved by fewer steps than the commands
-- of the batch (two bumps seen in one state still count as two).
function Search.Missing(p, rev)
    return (rev - p.from) % 256 < p.expected
end

-- Search.Unescape(text, escaped) -> the text as the user typed it. A box that
-- reports escaped text (a typed "|" read back as "||") is collapsed.
function Search.Unescape(text, escaped)
    text = tostring(text or "")
    if escaped then text = text:gsub("||", "|") end
    return text
end

-- A new result set was asked for by a command that went out: the rows go and the
-- search shows as loading until the companion announces the new revision.
-- `withdrawn` is how many earlier commands the new one replaced unsent. `key` is
-- where the set begins: "search" (the window shows it) or "suggest" (the dropdown's).
-- `mixed`: its rows are in best-match order, kinds mixed (the suggest operation's, or
-- the set Back returns to); `backMixed`: the set one step back was mixed.
local function BeginSet(query, depth, title, withdrawn, key, mixed, backMixed)
    local now = GetTime()
    key = key or "search"
    if pending then
        pending = Search.AddCommand(pending, now, withdrawn)
    else
        local old = Search.Live(ns.State.Get())
        if old and old.rev ~= 0 and old.status ~= "idle" then
            heldSet = { query = old.query, title = old.title, depth = old.depth or 0 }
        else
            heldSet = nil
        end
        pending = Search.NewPending(ns.State.Get().searchRev or 0, now)
    end
    if key == "suggest" and mixed then pending.suggest = true end
    ForgetRequests()
    ns.State.Set({ [key] = { query = query, title = title, rev = 0, status = "loading", total = 0,
        rows = {}, depth = depth, mixed = mixed == true or nil, backMixed = backMixed == true or nil } })
    Poke()
end

-- Search.Promote() -> true when a typed search's set became what the window shows
-- (nothing is sent: the companion already holds it); false when there is none.
function Search.Promote()
    local state = ns.State.Get()
    if not state.suggest then return false end
    coverSettle = COVER_SETTLE_FAST_SECONDS
    ns.State.Set({ search = state.suggest, suggest = ns.State.CLEAR })
    Poke()
    return true
end

-- Search.Restore() -> true when it ended a typing session that led nowhere: the
-- companion's set was replaced for the dropdown, so what the window shows is asked
-- for again (or the companion's set is dropped when nothing was shown). False,
-- changing nothing, when no typed search is live.
function Search.Restore()
    local state = ns.State.Get()
    if not state.suggest then return false end
    local P = Protocol()
    local shown = state.search
    ns.State.Set({ suggest = ns.State.CLEAR })
    if not shown or shown.status == "idle" then
        ForgetRequests()
        pending, heldSet = nil, nil
        -- Whether the companion hears this does not matter to what is shown.
        ns.Link.Controls.Search(P.SEARCH_OP_QUERY, 0, "")
        return true
    end
    local ok, withdrawn = ns.Link.Controls.Search(P.SEARCH_OP_QUERY, 0, shown.query)
    if not ok then
        -- Rows that cannot be acted on are never left on screen.
        ForgetRequests()
        pending, heldSet = nil, nil
        ns.State.Set({ search = { query = shown.query, rev = 0, status = "idle", total = 0, rows = {},
            depth = 0 } })
        return true
    end
    BeginSet(shown.query, 0, nil, withdrawn)
    coverSettle = COVER_SETTLE_FAST_SECONDS
    return true
end

-- The stale guard: while a typed search is live the rows of `search` are a picture
-- of rows the companion no longer holds. True (after restoring) when a view's call
-- must do nothing. Its refusals carry this one reason, which callers treat as
-- "nothing to report": the list simply reloads.
Search.STALE = "results changed"

local function Stale()
    if ns.State.Get().suggest then
        Search.Restore()
        return true
    end
    return false
end

-- Sends a query. Text is clipped to what the link carries; empty text clears the
-- results (and tells the companion to drop its set when it holds one). Returns
-- true, or false and a reason. `escaped`: the text came from a box that reports
-- a typed "|" as "||". `typed`: sent while typing, not asked for outright.
function Search.Submit(text, escaped, typed)
    local P = Protocol()
    text = P.ClipSearchText(Search.Unescape(text, escaped))
    local state = ns.State.Get()
    if text == "" then
        if typed then
            -- Typing changes only the dropdown: nothing typed clears what the window shows.
            if state.suggest then Search.Restore() end
            return true
        end
        local had = (state.searchRev or 0) ~= 0
        ForgetRequests()
        pending, heldSet = nil, nil
        if state.search ~= nil then ns.State.Set({ search = ns.State.CLEAR }) end
        if state.suggest ~= nil then ns.State.Set({ suggest = ns.State.CLEAR }) end
        if had then
            -- Whether the companion hears this does not matter to what is shown.
            ns.Link.Controls.Search(P.SEARCH_OP_QUERY, 0, "")
        end
        return true
    end
    if typed then
        -- Typing changes only the dropdown: the set begins in `suggest`.
        local op = suggestUnsupported and P.SEARCH_OP_QUERY or P.SEARCH_OP_SUGGEST
        if ns.TimingOn then ns.Timing.SearchBegin(true) end
        local ok, withdrawn = ns.Link.Controls.Search(op, 0, text)
        if not ok then
            if ns.TimingOn then ns.Timing.Cancel("search") end
            return false, withdrawn
        end
        BeginSet(text, 0, nil, withdrawn, "suggest", op == P.SEARCH_OP_SUGGEST)
        coverSettle = COVER_SETTLE_SECONDS
        return true
    end
    local g = state.suggest
    if g then
        -- A mixed set is in the dropdown's order: the results view wants the grouped,
        -- full set, so Enter asks for it outright.
        if not g.mixed and g.query == text and (g.status == "ok" or g.status == "loading") then
            Search.Promote()
            return true
        end
    end
    if ns.TimingOn then ns.Timing.SearchBegin(false) end
    local ok, withdrawn = ns.Link.Controls.Search(P.SEARCH_OP_QUERY, 0, text)
    if not ok then
        if ns.TimingOn then ns.Timing.Cancel("search") end
        return false, withdrawn
    end
    if g then ns.State.Set({ suggest = ns.State.CLEAR }) end
    BeginSet(text, 0, nil, withdrawn)
    coverSettle = COVER_SETTLE_FAST_SECONDS
    return true
end

-- Opens the artist page of result row `item` (0-based) as a new result set.
function Search.OpenArtist(item)
    local P = Protocol()
    if Stale() then return false, Search.STALE end
    local s = ns.State.Get().search
    local row = s and s.rows[(tonumber(item) or -1) + 1]
    if not row or row.kind ~= P.ROW_ARTIST then return false, "no such artist" end
    local ok, withdrawn = ns.Link.Controls.Search(P.SEARCH_OP_ARTIST, item, "")
    if not ok then return false, withdrawn end
    BeginSet(s.query, 1, row.name, withdrawn, nil, false, s.mixed)
    coverSettle = COVER_SETTLE_FAST_SECONDS
    return true
end

-- Opens the songs of result row `item` (0-based): a playlist, or an album or
-- another release of an artist's page.
function Search.Open(item)
    local P = Protocol()
    if Stale() then return false, Search.STALE end
    local s = ns.State.Get().search
    local row = s and s.rows[(tonumber(item) or -1) + 1]
    if not row or not (P.IsAlbumRow(row.kind) or row.kind == P.ROW_PLAYLIST) then return false, "no such list" end
    if s.open and s.open.item == item then return true end
    retryAt, lastVisible = nil, 0
    if songCovers then songCovers:ResetView() end
    if ns.TimingOn then ns.Timing.ListOpened("search", item, row.kind, false) end
    Patch({ open = { item = item, name = row.name, sub = row.sub, kind = row.kind,
        total = row.count or 0, rows = {}, status = "loading" } })
    Poke()
    return true
end

-- One step back: an opened list closes (nothing is sent), an artist's page
-- returns to the results before it (the companion is told). False when there is
-- nowhere to go back to.
function Search.Back()
    if Stale() then return false, Search.STALE end
    local s = ns.State.Get().search
    if not s then return false, "nothing to go back from" end
    if s.open then
        retryAt, lastVisible = nil, 0
        if songCovers then songCovers:ResetView() end
        Patch({ open = NIL })
        return true
    end
    if (s.depth or 0) > 0 then
        local ok, withdrawn = ns.Link.Controls.Search(Protocol().SEARCH_OP_BACK, 0, "")
        if not ok then return false, withdrawn end
        BeginSet(s.query, s.depth - 1, nil, withdrawn, nil, s.backMixed)
        coverSettle = COVER_SETTLE_FAST_SECONDS
        return true
    end
    return false, "nothing to go back from"
end

-- Asks for the Spotify id of the song of result row `item` (0-based; `track` is
-- the song's 0-based index in the row when it is an album or playlist, nil when
-- the row is itself the song) and calls `callback(id or nil)` once: at once with
-- nil when the row is not loaded, later with the id, or with nil when the
-- companion has none, the result set changed meanwhile or nothing came within
-- TRACK_ID_SECONDS. A second ask replaces the first, whose callback gets nil.
function Search.TrackID(item, track, callback)
    if type(callback) ~= "function" then return end
    if Stale() then
        callback(nil, Search.STALE)
        return
    end
    local state = ns.State.Get()
    local s = state.search
    track = track or 0
    if type(item) ~= "number" or item < 0 or item % 1 ~= 0 or type(track) ~= "number"
        or track < 0 or track % 1 ~= 0 or not s or (s.rev or 0) == 0 or s.rev ~= state.searchRev
        or not s.rows[item + 1] then
        callback(nil)
        return
    end
    FinishTrackID(nil)
    trackReq = { rev = s.rev, item = item, offset = track, callback = callback, at = GetTime() }
    retryAt = nil
    Poke()
end

-- The song id request that is due, or nil. It goes ahead of every other search
-- request; one made for a set that is gone is ended here.
local function TrackIDRequest(now, state)
    local req = trackReq
    if now - req.at >= TRACK_ID_SECONDS or pending ~= nil or (state.searchRev or 0) ~= req.rev then
        FinishTrackID(nil)
        return nil
    end
    return { kind = Protocol().LIST_SEARCH_TRACK_ID, rev = req.rev, item = req.item, offset = req.offset }
end

-- Plays or queues (Protocol.SEARCH_ACT_*) result row `item`, or song `track` of
-- the row's opened list, from the result set the rows on screen came from.
function Search.Play(item, track, action)
    if Stale() then return false, Search.STALE end
    local s = ns.State.Get().search
    if not s or (s.rev or 0) == 0 then return false, "no results" end
    return ns.Link.Controls.SearchPlay(s.rev, item, track, action)
end

-- Puts an opened list held earlier back inside the current result set, sending
-- nothing: only for the same set (`rev`) and a row that is the same list. The
-- very table, unless pictures are remembered for rows it holds without one:
-- then a copy that has them (the held table is never changed). True, or false
-- with nothing changed.
function Search.RestoreOpen(open, rev)
    if Stale() then return false end
    local s = ns.State.Get().search
    if type(open) ~= "table" or not s or rev ~= s.rev then return false end
    local row = s.rows[(tonumber(open.item) or -1) + 1]
    if not row or row.kind ~= open.kind or row.name ~= open.name or row.sub ~= open.sub then return false end
    retryAt, lastVisible = nil, 0
    if songCovers then songCovers:ResetView() end
    if type(open.rows) == "table" then
        local shown, picture = WithRemembered(SongIdentity(rev, open.item), open.rows, open.total)
        if shown ~= open.rows then
            local copy = {}
            for k, v in pairs(open) do copy[k] = v end
            copy.rows, copy.songArt = shown, (picture or open.songArt) and true or nil
            open = copy
        end
    end
    Patch({ open = open })
    Poke()
    return true
end

-- Rows, from the loaded end, still wanted by an opened list?
local function WantsMore(loaded, total)
    return loaded < total and lastVisible >= loaded - LOOK_AHEAD
end

-- The 1-based index of the last row of an opened list that is on screen. The
-- songs' pictures are asked for once the view has rested (see SongCovers).
-- `reporter` (optional, any value) names the window that reports: two windows
-- showing one list each report under their own name, and a report equal to
-- that window's previous one asks nothing new of the song pictures.
function Search.SetLastVisible(index, reporter)
    if Stale() then return false end
    -- A view that comes within the look-ahead of the loaded end asks for the next
    -- page now, not at the next tick (once, on the way in).
    local s = ns.State.Get().search
    local open = s and s.status == "ok" and s.open
    local live = open and open.status == "ok"
    local wantedBefore = live and WantsMore(#open.rows, open.total)
    lastVisible = tonumber(index) or 0
    if live and not wantedBefore and WantsMore(#open.rows, open.total) then Poke() end
    local tracker = lastVisible >= 1 and s and s.open and Tracker()
    if tracker then SchedulePoke(tracker:SetView(lastVisible, viewRows, GetTime(), reporter)) end
end

-- How many rows of an opened list the window shows at once; the pictures asked
-- for ahead of time are those of this many rows each side of the last one.
function Search.SetViewRows(count)
    if Stale() then return false end
    count = tonumber(count)
    viewRows = (count and count >= 1) and math.floor(count) or DEFAULT_VIEW_ROWS
end

-- Characters (not bytes) in the clipped text.
local function CountChars(text)
    local chars = 0
    for i = 1, #text do
        local c = text:byte(i)
        if c < 0x80 or c >= 0xC0 then chars = chars + 1 end
    end
    return chars
end

-- Pure. Is "search as I type" on? It is on unless the saved variables say false;
-- off while they have not loaded, so nothing is searched before the settings exist.
function Search.AsYouTypeOn(db)
    return type(db) == "table" and db.searchAsYouType ~= false
end

-- Pure. Should text typed into the box start a search by itself? Only with the
-- setting on, from AUTO_MIN_CHARS characters, and not for what is already shown.
function Search.ShouldAutoSubmit(enabled, text, current)
    if enabled ~= true or type(text) ~= "string" then return false end
    text = Protocol().ClipSearchText(text)
    return CountChars(text) >= Search.AUTO_MIN_CHARS and text ~= current
end

-- Pure. What typing does after the pause: "submit" (see ShouldAutoSubmit),
-- "clear" (below AUTO_MIN_CHARS while a search is shown: the results go, as an
-- empty Enter does) or nil. `current` is the shown search's query, nil for none.
function Search.AutoAction(enabled, text, current)
    if Search.ShouldAutoSubmit(enabled, text, current) then return "submit" end
    if enabled == true and type(text) == "string" and current ~= nil
        and CountChars(Protocol().ClipSearchText(text)) < Search.AUTO_MIN_CHARS then
        return "clear"
    end
    return nil
end

-- The covers request that is due now, or nil: from the first result row
-- without an answer, or for the one row `only` (1-based) when it has none.
-- `settle` is how long the set waits on screen first (the current set's own when nil).
local function CoverRequest(now, rev, s, only, settle)
    if coverAsks >= COVER_MAX_ASKS then return nil end
    if not shownAt then shownAt = now end
    local missing
    if only then
        if s.rows[only] and s.rows[only].art == nil then missing = only end
    else
        for i = 1, #s.rows do
            if s.rows[i].art == nil then missing = i break end
        end
    end
    if not missing then return nil end
    local due = shownAt + (settle or coverSettle)
    if now < due - SETTLE_EPSILON then
        -- The dropdown's lines wait for their pictures: wake the session when the wait
        -- is over instead of leaving it to the link's next tick. One timer serves the
        -- wake of every set; a set shown since moves the time on (see NewPoker).
        if settle then SchedulePoke(due) end
        return nil
    end
    local wait = missing <= COVER_FAST_ROWS and COVER_ASK_FAST_SECONDS or COVER_ASK_SECONDS
    if coverAskedAt and now - coverAskedAt < wait then return nil end
    return { kind = Protocol().LIST_SEARCH_COVERS, rev = rev, item = Protocol().ROW_PLACES, offset = missing - 1 }
end

-- Measuring only (Link/Timing.lua): more songs of the opened list are wanted.
local function TimingProbe(s)
    local open = s.open
    if open and s.status == "ok" and open.status ~= "failed" and #open.rows > 0
        and WantsMore(#open.rows, open.total) then
        ns.Timing.PageWanted("search", open.item, #open.rows)
    end
end

-- What to ask for next, or nil. `windowVisible` is whether the Search window is
-- on screen; `busy` is true while another request is queued or being read.
function Search.NextRequest(now, state, windowVisible, busy)
    if trackReq then
        local want = TrackIDRequest(now, state)
        if want then
            if busy or (retryAt and now < retryAt) then return nil end
            return want
        end
    end
    -- A typed search is fetched for the dropdown that wants it whatever is on show (the
    -- Full Player's Home and library pages show no search): its first rows page, never
    -- covers, songs or pictures (see `previewing` below). The hosts end it with Restore
    -- or Promote when the dropdown closes, which is when it stops being asked for.
    if not windowVisible and not state.suggest then
        shownAt = nil
        return nil
    end
    local s = Search.Live(state)
    if not s then return nil end
    local rev = state.searchRev or 0
    if pending ~= nil then
        local verdict, after = Search.Step(pending, now, rev)
        if verdict == "wait" then
            pending = after
            return nil
        end
        pending = nil
        if verdict == "settled" and after.suggest and Search.Missing(after, rev) then
            -- The batch held a suggest command and the revision moved fewer times than it
            -- had commands: this companion does not know the operation.
            suggestUnsupported = true
        end
        if verdict == "lost" then
            -- The companion never heard the command: what it holds is what is shown.
            ForgetRequests()
            local was = heldSet
            heldSet = nil
            if state.suggest then
                -- A typed search never arrived: the dropdown has nothing, the window
                -- still shows what it showed (and the companion still holds it). The
                -- player did not ask for this search outright, so no notice.
                local lost = state.suggest
                ns.State.Set({ suggest = ns.State.CLEAR })
                if lost.mixed then
                    -- An older companion does not know the suggest operation: ask once
                    -- more as a plain query and use plain queries from now on.
                    suggestUnsupported = true
                    Search.Submit(lost.query, false, true)
                    return nil
                end
                s = ns.State.Get().search
                if not s then return nil end
            else
                noticeCount = noticeCount + 1
                if rev == 0 then
                    ns.State.Set({ search = { query = was and was.query or "", rev = 0, status = "idle",
                        total = 0, rows = {}, depth = 0 } })
                else
                    ns.State.Set({ search = { query = was and was.query or "", title = was and was.title,
                        rev = rev, status = "loading", total = 0, rows = {}, depth = was and was.depth or 0 } })
                end
                ns.State.Set({ searchNotice = noticeCount })
                s = ns.State.Get().search
            end
        end
    end
    local key = LiveKey()
    local previewing = key == "suggest"
    if rev == 0 then
        -- The companion holds no set (any more): nothing to show or to ask.
        if s.status ~= "idle" then
            ForgetRequests()
            SetLive({ query = s.query, rev = 0, status = "idle", total = 0, rows = {}, depth = 0 })
        end
        return nil
    end
    -- An idle set is nothing to fetch for, whatever the companion announces (it
    -- may still hold a set the window never asked for).
    if s.status == "idle" then return nil end
    if s.rev ~= rev then
        -- Another set than the one held: the rows go and are fetched again.
        ForgetRequests()
        SetLive({ query = s.query, title = s.title, rev = rev, status = "loading",
            total = 0, rows = {}, depth = s.depth or 0, mixed = s.mixed, backMixed = s.backMixed })
        s = Search.Live(ns.State.Get())
    end
    if ns.TimingOn then TimingProbe(s) end
    if busy or (retryAt and now < retryAt) then return nil end
    local P = Protocol()
    if s.status == "failed" then return nil end
    if previewing and s.status ~= "loading" then
        -- The first page is all the dropdown is given: only the pictures of its lines
        -- are asked for, and only of a companion that places rows (never songs or tracks).
        local ingest = ns.Link.Ingest
        if not (ingest and ingest.RowPlacesKnown()) then return nil end
        return CoverRequest(now, rev, s, nil, DROPDOWN_COVER_SETTLE_SECONDS)
    end
    if s.status == "loading" or #s.rows < s.total then
        -- The rows carry no picture number: the game draws them from places.
        return { kind = P.LIST_SEARCH, rev = rev, item = P.NO_ROW_ART, offset = #s.rows }
    end
    local open = s.open
    if open then
        if open.status == "failed" then return nil end
        local loaded = #open.rows
        -- An answered empty list (status "ok", no rows) is not asked again.
        local wantsMore = loaded > 0 and WantsMore(loaded, open.total)
        if (loaded == 0 and open.status ~= "ok") or wantsMore then
            -- A page more of songs is not urgent while a screen of rows is loaded below
            -- the view: the pictures of rows in view go first, once (see
            -- SongCovers.BeforePage), and the page after them.
            local tracker = wantsMore and Tracker()
            if tracker then
                local offset = ns.Link.SongCovers.Want(tracker, "search", open, rev, now, P)
                if offset and ns.Link.SongCovers.BeforePage(offset, lastVisible, loaded, viewRows, lastWasSong) then
                    return { kind = P.LIST_SEARCH_SONG_COVERS, rev = rev, item = open.item, offset = offset }
                end
            end
            return { kind = P.LIST_SEARCH_TRACKS, rev = rev, item = open.item, offset = loaded }
        end
        -- The opened list's own row may still have no cover: the header shows it.
        local row = s.rows[open.item + 1]
        if row and row.art == nil then
            local cover = CoverRequest(now, rev, s, open.item + 1)
            if cover then return cover end
        end
        -- The songs' pictures go after the opened row's cover and after any page that is
        -- due (a page that is not urgent is the exception, above).
        local tracker = Tracker()
        if tracker then
            local offset = ns.Link.SongCovers.Want(tracker, "search", open, rev, now, P)
            if offset then
                return { kind = P.LIST_SEARCH_SONG_COVERS, rev = rev, item = open.item, offset = offset }
            end
        end
        return nil
    end
    return CoverRequest(now, rev, s)
end

-- The request is on the strip: remember exactly what was asked, so an answer is
-- matched against it.
function Search.MarkAsked(now, request)
    asked = { kind = request.kind, rev = request.rev, item = request.item, offset = request.offset }
    retryAt = nil
    lastWasCover = request.kind == Protocol().LIST_SEARCH_COVERS
    lastWasSong = request.kind == Protocol().LIST_SEARCH_SONG_COVERS
    if lastWasCover then
        coverAskedAt = now
        coverAsks = coverAsks + 1
    elseif request.kind == Protocol().LIST_SEARCH_SONG_COVERS and songCovers then
        songCovers:MarkAsked(now)
    end
end

-- Folds a covers answer into the result rows: a non-zero number is final, a 0
-- only when nothing in the asked range is still being fetched (`total` is the
-- count still in progress).
-- A row of the answer is a file number (the old form: the cell is implied and
-- stays nil) or, when the answer places rows (list.places), a { file = , cell = } row.
local function ApplyCovers(list, s)
    local rows, out = s.rows, nil
    for j = 1, #list.rows do
        local art, cell = list.rows[j], nil
        if list.places then art, cell = art.file, art.cell end
        local i = list.offset + j
        local row = rows[i]
        if row and row.art == nil and (art > 0 or list.total == 0) then
            if not out then
                out = {}
                for k = 1, #rows do out[k] = rows[k] end
            end
            local copy = {}
            for k, v in pairs(row) do copy[k] = v end
            copy.art = art
            copy.cell = art > 0 and cell or nil
            out[i] = copy
        end
    end
    if out then Patch({ rows = out }) end
end

-- A result row's cover number above 0 is final; 0 or none leaves it unknown, so
-- a covers request asks about it.
local function WithoutUnknownArt(held, rows)
    for i = #held + 1, #rows do
        local row = rows[i]
        if row.art ~= nil and not (type(row.art) == "number" and row.art > 0) then
            local copy = {}
            for k, v in pairs(row) do copy[k] = v end
            copy.art = nil
            rows[i] = copy
        end
    end
end

-- A song id answer: given to the one waiting for it, or ignored when nobody
-- waits for that song any more.
local function ApplyTrackID(list)
    local P = Protocol()
    local req = trackReq
    if not req or req.item ~= list.item or req.offset ~= list.offset then
        return false, "no song id wanted"
    end
    local state = ns.State.Get()
    if list.status == P.LIST_LOADING then
        retryAt = GetTime() + RETRY_SECONDS
        return true
    end
    if list.status == P.LIST_STALE and list.rev ~= 0 and list.rev ~= state.searchRev then
        -- The answer names the revision to ask with next.
        ns.State.Set({ searchRev = list.rev })
    end
    if list.status == P.LIST_OK and list.rev == req.rev and list.rev == state.searchRev then
        FinishTrackID(list.rows[1])
    else
        FinishTrackID(nil)
    end
    return true
end

-- Folds a song pictures answer (status ok, set already checked) into the open
-- list. The pictures are remembered under the list the answer names; the rows
-- change only when that list is the one open now and the answer starts inside
-- the rows loaded. When the pictures were only remembered (the tracker was not
-- on this list at the moment, as after the list was put back with an ask in
-- flight), the open list is given what is remembered for it.
local function ApplySongCovers(list, s, askedRev)
    local tracker = Tracker()
    if not tracker or list.rev ~= askedRev then return end
    local open = s.open
    local live = open ~= nil and open.item == list.item and list.offset < #open.rows
    ns.Link.SongCovers.Apply(tracker, "search", list, open, live, PatchOpen)
end

-- Folds a decoded, display-safe MSG_LIST of a search kind into State. Returns
-- true when the answer was used, false and a reason when it was ignored.
function Search.Apply(list)
    local P = Protocol()
    local a = asked
    local songKind = list.kind == P.LIST_SEARCH_SONG_COVERS
    -- A covers answer is also taken in the old form, which echoes item 0.
    local sameItem = a and (list.item == a.item or (list.kind == P.LIST_SEARCH_COVERS and list.item == 0))
    if not a or list.kind ~= a.kind or not sameItem or list.offset ~= a.offset then
        -- A companion that answers is not a silent one, whatever it answers.
        if songKind and songCovers then songCovers:Answered() end
        return false, "not the list asked for"
    end
    asked = nil
    if songKind then
        -- Nothing but an ok answer carries pictures; the rest changes nothing
        -- but the pace of the asking (stale, below, names the revision to ask with next).
        if not ns.Link.SongCovers.Received(songCovers, list, P) then return true end
    end
    if list.kind == P.LIST_SEARCH_TRACK_ID then return ApplyTrackID(list) end
    local isCovers = list.kind == P.LIST_SEARCH_COVERS
    -- A covers answer that carries no covers changes nothing: the same rows are
    -- asked about again at the covers pace.
    if isCovers and list.status ~= P.LIST_OK and list.status ~= P.LIST_STALE then return true end
    if list.status == P.LIST_NONE then
        -- No set for the moment: asked again shortly, and given up after a while.
        local now = GetTime()
        noneSince = noneSince or now
        if now - noneSince < NONE_GRACE_SECONDS then
            retryAt = now + NONE_RETRY_SECONDS
        else
            noneSince = nil
            Patch({ status = "failed" })
        end
        return true
    end
    noneSince = nil
    local state = ns.State.Get()
    if list.status == P.LIST_STALE then
        -- The answer names the revision to ask with next; waiting for a state to
        -- bring it would spend requests on the old one.
        if list.rev ~= 0 and list.rev ~= state.searchRev then
            ns.State.Set({ searchRev = list.rev })
        end
        return true
    end
    local s = Search.Live(state)
    if not s then return false, "no search" end
    if list.rev ~= state.searchRev or s.rev ~= list.rev then return false, "another search" end
    if songKind then
        ApplySongCovers(list, s, a.rev)
        return true
    end
    local open = s.open
    if list.kind == P.LIST_SEARCH_TRACKS and not (open and open.item == list.item) then
        return false, "list no longer open"
    end
    local isTracks = list.kind == P.LIST_SEARCH_TRACKS
    if list.status == P.LIST_FAILED then
        if isTracks then PatchOpen({ status = "failed" }) else Patch({ status = "failed" }) end
        return true
    end
    if list.status == P.LIST_LOADING then
        retryAt = GetTime() + RETRY_SECONDS
        return true
    end
    -- LIST_OK
    if isCovers then
        ApplyCovers(list, s)
        return true
    end
    local held = isTracks and open.rows or s.rows
    if list.offset ~= #held then return false, "rows do not follow the loaded ones" end
    retryAt = nil
    -- No rows although more were promised: asking again would get the same
    -- answer, so this is a failure, not a page.
    if #list.rows == 0 and list.offset < list.total then
        if isTracks then PatchOpen({ status = "failed" }) else Patch({ status = "failed" }) end
        return true
    end
    local rows = Appended(held, list.rows)
    if isTracks then
        local shown, picture = WithRemembered(SongIdentity(list.rev, open.item), rows, list.total)
        PatchOpen({ rows = shown, total = list.total, status = "ok",
            songArt = (picture or open.songArt) and true or nil })
    else
        WithoutUnknownArt(held, rows)
        Patch({ rows = rows, total = list.total, status = "ok" })
    end
    return true
end

-- What the window shows: { mode = "none"|"idle"|"results"|"detail", rows, total,
-- loading, failed, empty, name, query, depth, canGoBack }. `none` is a player that
-- cannot search; `empty` a finished search with no results.
function Search.View(state)
    if state.canSearch ~= true then
        return { mode = "none", rows = {}, total = 0, loading = false, failed = false, empty = false,
            depth = 0, canGoBack = false }
    end
    local s = state.search
    if not s or s.status == "idle" then
        return { mode = "idle", rows = {}, total = 0, loading = false, failed = false, empty = false,
            depth = 0, canGoBack = false, query = s and s.query or "" }
    end
    local depth = s.depth or 0
    local open = s.open
    if open then
        return { mode = "detail", rows = open.rows, total = open.total, name = open.name, query = s.query,
            depth = depth, canGoBack = true, failed = open.status == "failed", empty = false,
            songArt = open.songArt == true,
            loading = open.status ~= "failed" and (#open.rows < open.total or open.status == "loading") }
    end
    local failed = s.status == "failed"
    return { mode = "results", rows = s.rows, total = s.total or 0, name = s.title, query = s.query,
        depth = depth, canGoBack = depth > 0, failed = failed, mixed = depth == 0 and s.mixed == true,
        loading = not failed and (s.status == "loading" or #s.rows < (s.total or 0)),
        empty = s.status == "ok" and (s.total or 0) == 0 }
end

-- The set announced by the companion changed while a command was waiting for it:
-- look again now rather than on the link's next tick.
if ns.State and ns.State.Subscribe then
    ns.State.Subscribe("searchRev", function(_, state)
        if pending ~= nil and (state.searchRev or 0) ~= pending.last then
            C_Timer.After(0, Poke)
        end
    end)
end
