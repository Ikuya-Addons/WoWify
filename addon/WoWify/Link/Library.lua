local _, ns = ...

-- The browsable library: decides what to ask the companion for next, and folds
-- the answers into ns.State. No frames, no timers: Session calls NextRequest
-- and MarkAsked, Ingest calls Apply, the Playlists tab calls Open, Back and
-- SetLastVisible and reads View.
--
-- State holds
--   library  = { rev, total, rows }   the index, rows in order from offset 0
--   openList = { item, name, kind, total, rows, status }   one opened list
-- Both are replaced, never changed in place (a pane repaints on a new table),
-- so every page builds a new rows array: the old rows plus the page. Both are
-- nil while nothing is loaded.
--   libraryFailed = true while the index is failed, nil otherwise. It is kept in
--   step with the index status (SetIndexStatus), so a pane that shows the index
--   hears of a failure, which changes no other key.
--
-- PRELOAD. With the Playlists tab hidden and the preload setting on (Session
-- passes `preload`), index pages are asked for anyway, ignoring where the
-- reader is, until the index is complete, so the window opens already filled.
-- Index pages, and the covers (`art`) of the rows the window shows first (its
-- view rows plus COVER_LOOK_AHEAD), one request per COVER_HIDDEN_SECONDS until
-- they have an answer; never an opened list's tracks. A revision change drops
-- the index and the preload starts over.
--
-- SONG ID. A song picked in an opened list for a Listen Along request needs its
-- Spotify id, which rows do not carry. TrackID asks the companion for it with a
-- list request of its own kind and calls back once with the id, or nil when it
-- cannot be had. It goes ahead of everything else, because a person is waiting.
--
-- A page holds up to 40 rows (Protocol.MAX_LIST_ROWS); nothing here assumes a
-- page size, the next page starts after the rows the answer carried.
--
-- One request is asked at a time and an answer is used only when it is the one
-- asked for (kind, item, offset) and its rows start exactly where the loaded
-- ones end.
--
-- A REVISION THAT MOVES ON (the answer's, or the one State now announces)
-- drops the index and everything fetched ahead, and the index is asked for
-- again from offset 0. A list that is open is not thrown away with it: its
-- identity (kind, name, sub; the addon has no addresses) is remembered and its
-- rows stay on screen while the new index is read. When a row with that
-- identity turns up, the list is re-opened at that row's index, flagged
-- `stale`, and its songs are fetched again from the top into `fresh`. They
-- replace the old rows once there are as many (so the scroll position holds,
-- `viewKey` keeping the pane's view key) or at once when the total changed.
-- Only when the list is gone from the new index does the view return to it.
--
-- NONE means the companion has no library for the moment (the extension has
-- just reconnected). It is asked again shortly, and given up as a reset only
-- after NONE_GRACE_SECONDS of nothing but such answers.

ns.Link = ns.Link or {}
local Library = {}
ns.Link.Library = Library

-- The wait after a "loading" answer: the companion is fetching, and the answer
-- that follows is one slot away, so a short wait costs little.
local RETRY_SECONDS = 0.15
-- Rows: the next page is wanted while fewer than this many are loaded beyond
-- the last one on screen. A page takes a few seconds to arrive, so loading
-- runs well ahead of the reader instead of starting when they reach the end.
local LOOK_AHEAD = 40

-- Covers: a playlist or recent row carries `art`, the number of the art pool
-- file that holds its cover (0 = final "none"), or nil while it has no answer.
-- While the index is shown, the rows up to a little past the last visible one
-- are asked about, at most one covers request per COVER_ASK_SECONDS, taking
-- turns with the index pages. A 0 answered while the companion is still
-- fetching (the answer's total is not 0) is not final and is asked again.
local COVER_ASK_SECONDS = 1
local COVER_ASK_FAST_SECONDS = 0.4 -- the same, while a row in view still has no answer
local COVER_LOOK_AHEAD = 6 -- rows past the last visible one that are worth a cover
-- With the tab hidden (preload on) the covers of the rows the window shows
-- first are asked for too: one request per COVER_HIDDEN_SECONDS, at most
-- COVER_HIDDEN_MAX_ASKS of them per index, so a companion that never gives a
-- final answer is not asked for ever.
local COVER_HIDDEN_SECONDS = 2
local COVER_HIDDEN_MAX_ASKS = 10
local DEFAULT_VIEW_ROWS = 12 -- rows the window shows at once, until the pane says

-- Hovering: the first page of the list the pointer rests on is fetched before
-- any click, so opening it shows its songs at once. Only with the preload
-- setting on, only from the index, after every page and cover that is due,
-- and only once the pointer has rested HOVER_SECONDS. The last WARM_MAX such
-- pages are kept until the library changes.
local HOVER_SECONDS = 0.3
local WARM_MAX = 8

local hoverItem, hoverAt -- the library row under the pointer and since when
local warm = {}          -- item -> { rows, total } fetched ahead, or { failed = true }
local warmOrder = {}     -- items in `warm`, oldest first
local warmRetryAt        -- do not ask for a hovered list before this time

local NONE_GRACE_SECONDS = 8 -- how long "no library yet" answers are waited out
local NONE_RETRY_SECONDS = 1 -- and how often they are asked again
local noneSince -- when the first of the current run of "none" answers came

local rebuild -- { kind, name, sub, item, total }: the open list, while it is looked for in a new index
local fresh   -- songs of a re-opened list fetched again, shown once there are enough

local TRACK_ID_SECONDS = 20 -- a song id not answered by then is given up
local trackReq       -- the song id wanted: { item, offset, callback, at }

local asked          -- the request last shown: { kind, rev, item, offset, at, hover }
local retryAt        -- do not ask before this time (after a "loading" answer)
local indexStatus    -- "ok", "loading" or "failed" for the index; nil = not asked yet
local lastVisible = 0
local split = false      -- a window shows the index and an opened list at once
local indexLastVisible = 0 -- the last index row on screen, while split
local indexWanted = 0    -- index rows a caller waits for: the index pages in until that many are loaded
local coverAskedAt   -- when a covers request was last shown
local lastWasCover = false -- was the request last shown a covers request?
local lastWasSong = false  -- was it a song pictures request?
local viewRows = DEFAULT_VIEW_ROWS -- rows the window shows at once
local hiddenCoverAsks = 0 -- covers requests made with the tab hidden, for this index

local function Protocol() return ns.Link.Protocol end

-- SONG PICTURES. The songs of an opened playlist or Liked Songs get the album
-- picture the companion holds for them. Which songs, when, and what is
-- remembered is the tracker's (Link/SongCovers.lua); this file asks, folds the
-- answer into the open list's rows and hands pages the pictures already known.
-- The tracker is told the list's declared total (open.total), not the rows
-- loaded, so a list loading page by page keeps its memo.
local songCovers          -- the tracker, made on first use
local poker              -- pokes the session when the view being watched has rested

local function Tracker()
    if not songCovers and ns.Link.SongCovers then songCovers = ns.Link.SongCovers.New() end
    return songCovers
end

local function SongIdentity(rev, item)
    return ns.Link.SongCovers.Identity("library", rev, item)
end

local function WithRemembered(identity, rows, total)
    return ns.Link.SongCovers.Remembered(Tracker(), identity, rows, total)
end

local function PokeSession()
    local session = ns.Link.Session
    if session and session.Poke then session.Poke() end
end

local function SchedulePoke(dueAt)
    if not dueAt then return end
    poker = poker or ns.Link.SongCovers.NewPoker(PokeSession)
    poker(dueAt)
end

-- The one place the index status changes. Keeps State's `libraryFailed` in step
-- and tells State only when that value changes. `patch` (optional) holds State
-- changes the caller makes at the same moment: they go out in the same Set, so a
-- listener never sees the failure cleared while the old index is still there.
-- Returns nothing; the patch is sent here when there is one.
local function SetIndexStatus(status, patch)
    indexStatus = status
    local failed = status == "failed"
    if (ns.State.Get().libraryFailed == true) ~= failed then
        patch = patch or {}
        patch.libraryFailed = failed and true or ns.State.CLEAR
    end
    if patch then ns.State.Set(patch) end
end

-- Ends the wanted song id: forgets it and tells the one waiting, once.
local function FinishTrackID(id)
    local req = trackReq
    trackReq = nil
    if req then req.callback(id) end
end

-- Forgets what has been loaded and asked, keeping nothing of the old
-- revision. The next NextRequest starts again from the index.
local function Drop()
    FinishTrackID(nil)
    asked, retryAt, lastVisible, indexLastVisible = nil, nil, 0, 0
    indexWanted = 0
    coverAskedAt, lastWasCover, hiddenCoverAsks = nil, false, 0
    lastWasSong = false
    hoverItem, hoverAt, warm, warmOrder, warmRetryAt = nil, nil, {}, {}, nil
    noneSince, rebuild, fresh = nil, nil, nil
    if songCovers then songCovers:Reset() end
    local state = ns.State.Get()
    local patch
    if state.library ~= nil or state.openList ~= nil then
        patch = { library = ns.State.CLEAR, openList = ns.State.CLEAR }
    end
    SetIndexStatus(nil, patch)
end

-- The library moved on to another revision. Without an open list this is a
-- Drop. With one, the index and everything fetched ahead go, and the open
-- list stays on screen while it is looked for in the new index.
local function Rebase()
    local open = ns.State.Get().openList
    if not open then
        Drop()
        return
    end
    FinishTrackID(nil)
    asked, retryAt = nil, nil
    coverAskedAt, lastWasCover, hiddenCoverAsks = nil, false, 0
    lastWasSong = false
    hoverItem, hoverAt, warm, warmOrder, warmRetryAt = nil, nil, {}, {}, nil
    noneSince, fresh = nil, nil
    if songCovers then songCovers:Reset() end
    rebuild = { kind = open.kind, name = open.name, sub = open.sub, item = open.item, total = open.total }
    SetIndexStatus(nil, ns.State.Get().library ~= nil and { library = ns.State.CLEAR } or nil)
end

-- The search for the open list ended without finding it: back to the index.
local function GiveUpRebuild()
    rebuild, fresh = nil, nil
    if ns.State.Get().openList ~= nil then ns.State.Set({ openList = ns.State.CLEAR }) end
end

function Library.Reset()
    Drop()
end

-- A copy of `rows` with `page` added at the end.
local function Appended(rows, page)
    local out = {}
    for i = 1, #rows do out[i] = rows[i] end
    for i = 1, #page do out[#out + 1] = page[i] end
    return out
end

-- Replaces the open list with a copy that has `changes` applied.
local function PatchOpen(changes)
    local old = ns.State.Get().openList
    local new = {}
    for k, v in pairs(old) do new[k] = v end
    for k, v in pairs(changes) do new[k] = v end
    ns.State.Set({ openList = new })
end

-- Is the last row on screen close enough to the loaded end to want more?
local function WantsMore(loaded, total, last)
    return loaded < total and (last or lastVisible) >= loaded - LOOK_AHEAD
end

-- Does a caller wait for index rows that are not loaded yet?
local function IndexWanted(loaded, total)
    return loaded < total and loaded < indexWanted
end

-- The last index row on screen: its own while split, else the one number.
local function IndexLast()
    return split and indexLastVisible or lastVisible
end

-- Playlists, albums and recents can have a cover from Spotify; Liked Songs
-- never does (the window draws its own heart there).
local function CanHaveCover(row)
    return row.kind ~= Protocol().ROW_LIKED
end

-- The covers request that is due now, or nil: it starts at the first row
-- without an answer among the (at most MAX_COVER_ROWS) rows that end a little
-- past the last visible one. With the tab visible, a row in view without an
-- answer shortens the wait between requests; before the pane has said what is
-- in view, the first viewRows rows are taken to be. With the tab hidden the
-- rows asked about are the ones the window shows first, plus a few.
local function CoverRequest(now, rev, library, tabVisible)
    local P, rows = Protocol(), library.rows
    local first, last, viewFirst, viewLast
    if tabVisible then
        local seen = IndexLast()
        viewLast = seen > 0 and seen or viewRows
        viewFirst = math.max(1, viewLast - viewRows + 1)
        last = math.min(#rows, viewLast + COVER_LOOK_AHEAD)
        first = math.max(1, last - P.MAX_COVER_ROWS + 1)
    else
        if hiddenCoverAsks >= COVER_HIDDEN_MAX_ASKS then return nil end
        first, last = 1, math.min(#rows, viewRows + COVER_LOOK_AHEAD)
    end
    local missing, inView
    for i = first, last do
        local row = rows[i]
        if CanHaveCover(row) and row.art == nil then
            missing = missing or i
            if tabVisible and i >= viewFirst and i <= viewLast then
                inView = true
                break
            end
        end
    end
    if not missing then return nil end
    local wait = COVER_HIDDEN_SECONDS
    if tabVisible then wait = inView and COVER_ASK_FAST_SECONDS or COVER_ASK_SECONDS end
    if coverAskedAt and now - coverAskedAt < wait then return nil end
    return { kind = P.LIST_COVERS, rev = rev, item = P.ROW_PLACES, offset = missing - 1, hidden = not tabVisible }
end

-- What to ask for next, or nil. `tabVisible` is whether the Playlists tab is
-- on screen; `busy` is true while another request is queued or being read;
-- `preload` allows index pages while the tab is hidden.
function Library.NextRequest(now, state, tabVisible, busy, preload)
    local library = state.library
    if library and library.rev ~= state.libraryRev then Rebase() library = nil end
    if ns.TimingOn then
        -- Measuring only: when more songs of the open list are wanted (before the busy test,
        -- so the wait for a request in flight is counted).
        local open = state.openList
        if tabVisible and open and not open.stale and not rebuild and open.status ~= "failed"
            and #open.rows > 0 and WantsMore(#open.rows, open.total) then
            ns.Timing.PageWanted("library", open.item, #open.rows)
        end
    end
    if busy or state.libraryRev == 0 then return nil end
    if retryAt and now < retryAt then return nil end
    if trackReq then
        if now - trackReq.at < TRACK_ID_SECONDS then
            return { kind = Protocol().LIST_TRACK_ID, rev = state.libraryRev, item = trackReq.item,
                offset = trackReq.offset }
        end
        FinishTrackID(nil)
    end
    if not tabVisible and not preload then return nil end
    if not tabVisible then
        if indexStatus == "failed" then return nil end
        local page
        if not (library and #library.rows >= library.total) then
            page = { kind = Protocol().LIST_INDEX, rev = state.libraryRev, item = Protocol().NO_ROW_ART,
                offset = library and #library.rows or 0 }
        end
        local cover = library and CoverRequest(now, state.libraryRev, library, false)
        if page and cover then return lastWasCover and page or cover end
        return page or cover
    end
    hiddenCoverAsks = 0
    local P, rev, open = Protocol(), state.libraryRev, state.openList
    if rebuild then
        -- The open list is being looked for in the new index.
        if indexStatus == "failed" then return nil end
        return { kind = P.LIST_INDEX, rev = rev, item = P.NO_ROW_ART, offset = library and #library.rows or 0 }
    end
    local songReq -- the open list's song pictures, held back for the index in split view
    if open then
        -- The open list's own request is due first; with the index on screen too
        -- (split), everything else goes on when it wants nothing.
        local req
        if open.status == "failed" then
            req = nil
        elseif open.stale then
            req = { kind = P.LIST_TRACKS, rev = rev, item = open.item, offset = fresh and #fresh or 0 }
        else
            local loaded = #open.rows
            -- An answered empty list (status "ok", no rows) is not asked again.
            local wantsMore = WantsMore(loaded, open.total)
            if (loaded == 0 and open.status ~= "ok") or wantsMore then
                req = { kind = P.LIST_TRACKS, rev = rev, item = open.item, offset = loaded }
            end
            -- The songs' pictures go after the pages, so a page never waits for them,
            -- except that a page more of songs is not urgent while a screen of rows is
            -- loaded below the view: then the pictures of rows in view go first, once
            -- (see SongCovers.BeforePage), and the page after them.
            local tracker = (not req or (wantsMore and loaded > 0)) and Tracker()
            if tracker then
                local offset = ns.Link.SongCovers.Want(tracker, "library", open, rev, now, P)
                if offset then
                    songReq = { kind = P.LIST_SONG_COVERS, rev = rev, item = open.item, offset = offset }
                    local SongCovers = ns.Link.SongCovers
                    if req and not SongCovers.BeforePage(offset, lastVisible, loaded, viewRows, lastWasSong) then
                        songReq = nil
                    end
                end
            end
            if req and songReq then return songReq end
        end
        if req then return req end
        if not split then return songReq end
        -- The index shares the window: the request after a song pictures one
        -- goes to the index when it wants something, so neither starves the other.
        if songReq and not lastWasSong then return songReq end
    end
    if indexStatus == "failed" then return songReq end
    if not library then
        return { kind = P.LIST_INDEX, rev = rev, item = P.NO_ROW_ART, offset = 0 }
    end
    local page
    if IndexWanted(#library.rows, library.total) or WantsMore(#library.rows, library.total, IndexLast()) then
        page = { kind = P.LIST_INDEX, rev = rev, item = P.NO_ROW_ART, offset = #library.rows }
    end
    local cover = CoverRequest(now, rev, library, true)
    -- Both due: they take turns, so neither starves the other.
    if page and cover then
        return lastWasCover and page or cover
    end
    if page or cover then return page or cover end
    if songReq then return songReq end
    -- Nothing else is due: the list under the pointer, if it has rested there.
    -- Never the open list itself (the index stays on screen beside it): its
    -- songs are that list's own pages.
    if preload and hoverItem and not warm[hoverItem] and not (open and open.item == hoverItem)
        and now - hoverAt >= HOVER_SECONDS
        and not (warmRetryAt and now < warmRetryAt) and library.rows[hoverItem + 1] then
        return { kind = P.LIST_TRACKS, rev = rev, item = hoverItem, offset = 0, hover = true }
    end
    return nil
end

-- The library row (0-based) the pointer rests on, or nil when it rests on
-- none. The same row again keeps its time.
function Library.Hover(item)
    item = tonumber(item)
    if item ~= hoverItem then
        hoverItem, hoverAt = item, GetTime()
    end
end

-- Keeps a page fetched ahead (or that fetching it failed), dropping the oldest
-- when there are more than WARM_MAX.
local function KeepWarm(item, entry)
    if not warm[item] then
        warmOrder[#warmOrder + 1] = item
        if #warmOrder > WARM_MAX then
            warm[table.remove(warmOrder, 1)] = nil
        end
    end
    warm[item] = entry
end

-- The request is on the strip: remember exactly what was asked, so an answer
-- is matched against it and a repeat carries the same parameters.
function Library.MarkAsked(now, request)
    asked = { kind = request.kind, rev = request.rev, item = request.item,
        offset = request.offset, at = now, hover = request.hover }
    retryAt = nil
    lastWasCover = request.kind == Protocol().LIST_COVERS
    lastWasSong = request.kind == Protocol().LIST_SONG_COVERS
    if lastWasCover then
        coverAskedAt = now
        if request.hidden then hiddenCoverAsks = hiddenCoverAsks + 1 end
    elseif request.kind == Protocol().LIST_SONG_COVERS and songCovers then
        songCovers:MarkAsked(now)
    end
end

-- How many library rows the window shows at once (the pane knows once it is
-- laid out); the covers asked for ahead of time are those of this many rows.
function Library.SetViewRows(count)
    count = tonumber(count)
    viewRows = (count and count >= 1) and math.floor(count) or DEFAULT_VIEW_ROWS
end

-- Folds a covers answer (status ok, revision already checked) into the index:
-- a non-zero number is final, a 0 is final only when nothing in the asked range
-- is still being fetched. The rows table is replaced when any row changes.
-- A row of the answer is a file number (the old form: the cell is implied and
-- stays nil) or, when the answer places rows (list.places), a { file = , cell = } row.
-- With a file of 0 and nothing pending the row has no picture and no cell.
local function ApplyCovers(list, library)
    local rows, out = library.rows, nil
    for j = 1, #list.rows do
        local art, cell = list.rows[j], nil
        if list.places then art, cell = art.file, art.cell end
        local i = list.offset + j
        local row = rows[i]
        if row and row.art == nil and CanHaveCover(row) and (art > 0 or list.total == 0) then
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
    if out then
        ns.State.Set({ library = { rev = library.rev, total = library.total, rows = out } })
    end
end

-- A page that failed: the index is marked failed, a list is shown as failed.
-- A re-opened list drops its old rows: they are for a library that is gone.
local function FailPage(isIndex)
    if isIndex then
        SetIndexStatus("failed")
        if rebuild then GiveUpRebuild() end
    elseif ns.State.Get().openList.stale then
        fresh = nil
        PatchOpen({ rows = {}, stale = false, status = "failed", viewKey = false })
    else
        PatchOpen({ status = "failed" })
    end
end

-- Looks for the open list in the index rows loaded so far. Found: it is
-- re-opened at its new row, to have its songs fetched again while the old rows
-- stay shown. Not found, or not told apart, and the index complete: back to
-- the index. Playlists can share kind, name and sub, so in order: the row at
-- the index it had if it still matches; else the only row that matches (known
-- once the index is complete); else, of several, the one with its song count;
-- else none is guessed.
local function Matches(row, want)
    return row.kind == want.kind and row.name == want.name and row.sub == want.sub
end

local function Reopen(index)
    local old = ns.State.Get().openList
    rebuild, fresh = nil, {}
    PatchOpen({ item = index - 1, stale = true, viewKey = old.viewKey or old.item,
        status = old.status == "failed" and "loading" or old.status })
end

local function FindOpenList(rows, total)
    local want = rebuild
    local same = want.item and rows[want.item + 1]
    if same and Matches(same, want) then
        Reopen(want.item + 1)
        return
    end
    if #rows < total then return end -- a twin may still turn up
    local found, candidates = nil, 0
    for i = 1, #rows do
        if Matches(rows[i], want) then
            candidates = candidates + 1
            found = i
        end
    end
    if candidates > 1 then
        found, candidates = nil, 0
        for i = 1, #rows do
            if Matches(rows[i], want) and rows[i].count == want.total then
                candidates = candidates + 1
                found = i
            end
        end
    end
    if candidates == 1 then
        Reopen(found)
    else
        GiveUpRebuild()
    end
end

-- Folds a song pictures answer (status ok) into the open list. The pictures are
-- remembered under the list the answer names; the rows change only when that
-- list is the one open now, at the revision asked and now current (for the
-- index as well as the library), and the answer starts inside the rows loaded.
-- When the pictures were only remembered (the tracker was not on this list at
-- the moment, as after the list was opened again with an ask in flight), the
-- open list is given what is remembered for it.
local function ApplySongCovers(list, state, askedRev)
    local tracker = Tracker()
    if not tracker or list.rev ~= state.libraryRev or list.rev ~= askedRev then return end
    if state.library and state.library.rev ~= list.rev then return end
    local open = state.openList
    local live = open ~= nil and not open.stale and not rebuild and open.item == list.item
        and list.offset < #open.rows
    ns.Link.SongCovers.Apply(tracker, "library", list, open, live, PatchOpen)
end

-- Folds a decoded, display-safe MSG_LIST into State. Returns true when the
-- answer was used, false and a reason when it was ignored.
function Library.Apply(list)
    local P = Protocol()
    local a = asked
    local songKind = list.kind == P.LIST_SONG_COVERS
    -- A covers answer is also taken in the old form, which echoes item 0.
    local sameItem = a and (list.item == a.item or (list.kind == P.LIST_COVERS and list.item == 0))
    if not a or list.kind ~= a.kind or not sameItem or list.offset ~= a.offset then
        -- A companion that answers is not a silent one, whatever it answers.
        if songKind and songCovers then songCovers:Answered() end
        return false, "not the list asked for"
    end
    asked = nil
    if songKind then
        -- Nothing but an ok answer carries pictures; the rest changes nothing
        -- but the pace of the asking (stale, below, moves the library on).
        if not ns.Link.SongCovers.Received(songCovers, list, P) then return true end
    end
    -- A covers answer that carries no covers never blanks the index: the same
    -- rows are asked about again after COVER_ASK_SECONDS. Only stale (below)
    -- means the library moved on.
    if list.kind == P.LIST_COVERS and list.status ~= P.LIST_OK and list.status ~= P.LIST_STALE then
        return true
    end
    if list.status == P.LIST_NONE then
        -- No library for the moment, as right after the extension reconnected:
        -- ask again shortly, and only after a while take it for gone.
        local now = GetTime()
        noneSince = noneSince or now
        if now - noneSince < NONE_GRACE_SECONDS then
            retryAt = now + NONE_RETRY_SECONDS
            -- Whoever waits for a song id is not kept waiting for it.
            if list.kind == P.LIST_TRACK_ID then FinishTrackID(nil) end
        else
            Drop()
        end
        return true
    end
    noneSince = nil
    if list.status == P.LIST_STALE then
        Rebase()
        -- A stale answer names the revision to ask with next; waiting for the
        -- next state to bring it would spend requests on the old one.
        if list.rev ~= 0 and list.rev ~= ns.State.Get().libraryRev then
            ns.State.Set({ libraryRev = list.rev })
        end
        return true
    end
    local state = ns.State.Get()
    if songKind then
        ApplySongCovers(list, state, a.rev)
        return true
    end
    if list.kind == P.LIST_TRACK_ID then
        local req = trackReq
        if not req or req.item ~= list.item or req.offset ~= list.offset then
            return false, "no song id wanted"
        end
        if list.status == P.LIST_LOADING then
            retryAt = GetTime() + RETRY_SECONDS
        elseif list.status == P.LIST_OK and list.rev ~= state.libraryRev then
            Rebase()
        else
            FinishTrackID(list.status == P.LIST_OK and list.rows[1] or nil)
        end
        return true
    end
    local isIndex = list.kind == P.LIST_INDEX
    local open = state.openList
    if list.kind == P.LIST_COVERS then
        local library = state.library
        if not library then return false, "no index to put covers on" end
        if list.rev ~= state.libraryRev or library.rev ~= list.rev then
            Rebase()
        else
            ApplyCovers(list, library)
        end
        return true
    end
    -- A page fetched for the row under the pointer is kept aside. If that row
    -- was opened in the meantime, it is an ordinary first page instead.
    if a.hover and not (open and open.item == list.item) then
        if list.status == P.LIST_LOADING then
            warmRetryAt = GetTime() + RETRY_SECONDS
        elseif list.status == P.LIST_FAILED or #list.rows == 0 and list.total > 0 then
            KeepWarm(list.item, { failed = true })
        elseif list.rev ~= state.libraryRev then
            Rebase()
        else
            KeepWarm(list.item, { rows = list.rows, total = list.total })
        end
        return true
    end
    if not isIndex and not (open and open.item == list.item) then
        return false, "list no longer open"
    end
    if list.status == P.LIST_FAILED then
        FailPage(isIndex)
        return true
    end
    if list.status == P.LIST_LOADING then
        retryAt = GetTime() + RETRY_SECONDS
        if isIndex then
            SetIndexStatus("loading")
        elseif not open.stale then
            -- A re-opened list keeps showing its old rows meanwhile.
            PatchOpen({ status = "loading" })
        end
        return true
    end
    -- LIST_OK
    if list.rev ~= state.libraryRev or (state.library and state.library.rev ~= list.rev) then
        Rebase()
        return true
    end
    local held = isIndex and (state.library and state.library.rows or {})
        or (open.stale and fresh or open.rows)
    if list.offset ~= #held then return false, "rows do not follow the loaded ones" end
    retryAt = nil
    -- No rows although more were promised: asking again would get the same
    -- answer, so this is a failure, not a page.
    if #list.rows == 0 and list.offset < list.total then
        FailPage(isIndex)
        return true
    end
    local rows = Appended(held, list.rows)
    if isIndex then
        -- A cover number above 0 is final; 0 or none leaves the row unknown, so
        -- a covers request asks about it.
        for i = #held + 1, #rows do
            local row = rows[i]
            if row.art ~= nil and not (type(row.art) == "number" and row.art > 0) then
                local copy = {}
                for k, v in pairs(row) do copy[k] = v end
                copy.art = nil
                rows[i] = copy
            end
        end
        SetIndexStatus("ok", { library = { rev = list.rev, total = list.total, rows = rows } })
        if rebuild then FindOpenList(rows, list.total) end
    elseif open.stale then
        fresh = rows
        if list.total ~= open.total or #rows >= #open.rows or #rows >= list.total then
            -- Enough to stand in for the old rows. The pane keeps its scroll
            -- only when the list is the same length as before.
            -- The pictures of the old rows are gone with the old revision, and
            -- nothing is remembered for the new one yet: the fresh rows have none.
            -- The room kept for pictures stays, so the rows shift once per open list.
            PatchOpen({ rows = rows, total = list.total, status = "ok", stale = false,
                viewKey = list.total == open.total and open.viewKey or false,
                songArt = open.songArt })
            fresh = nil
        end
    else
        local shown, picture = WithRemembered(SongIdentity(list.rev, open.item), rows, list.total)
        PatchOpen({ rows = shown, total = list.total, status = "ok",
            songArt = (picture or open.songArt) and true or nil })
    end
    return true
end

-- Asks for the Spotify id of song `trackIndex` (0-based) of library row `item`
-- (0-based) and calls `callback(id or nil)` once: at once with nil when the row
-- is not loaded, later with the id, or with nil when the companion has none, the
-- library changed meanwhile or nothing came within TRACK_ID_SECONDS. A second
-- ask replaces the first, whose callback gets nil.
function Library.TrackID(item, trackIndex, callback)
    if type(callback) ~= "function" then return end
    local state = ns.State.Get()
    if type(item) ~= "number" or item < 0 or item % 1 ~= 0 or type(trackIndex) ~= "number"
        or trackIndex < 0 or trackIndex % 1 ~= 0 or not (state.library and state.library.rows[item + 1]) then
        callback(nil)
        return
    end
    FinishTrackID(nil)
    trackReq = { item = item, offset = trackIndex, callback = callback, at = GetTime() }
    retryAt = nil
    local session = ns.Link.Session
    if session and session.Poke then session.Poke() end
end

-- Opens library row `item` (0-based). The name and kind come from the loaded
-- index. The list that is already open keeps its rows; a failed one is tried
-- again. Returns true, or false and a reason.
function Library.Open(item)
    local state = ns.State.Get()
    local row = state.library and state.library.rows[(tonumber(item) or -1) + 1]
    if not row then return false, "no such row" end
    retryAt, lastVisible = nil, 0
    local open = state.openList
    if open and open.item == item and not rebuild then
        if open.status == "failed" then PatchOpen({ status = "loading" }) end
        return true
    end
    if songCovers then songCovers:ResetView() end
    local ahead = warm[item]
    if ahead and ahead.rows then
        rebuild, fresh = nil, nil
        local shown, picture = WithRemembered(SongIdentity(state.libraryRev, item), ahead.rows, ahead.total)
        if ns.TimingOn then ns.Timing.ListOpened("library", item, row.kind, true, #shown) end
        ns.State.Set({ openList = { item = item, name = row.name, kind = row.kind, sub = row.sub,
            total = ahead.total, rows = shown, status = "ok", songArt = picture or nil } })
        return true
    end
    rebuild, fresh = nil, nil
    if ns.TimingOn then ns.Timing.ListOpened("library", item, row.kind, false) end
    ns.State.Set({ openList = { item = item, name = row.name, kind = row.kind, sub = row.sub,
        total = row.count or 0, rows = {}, status = "loading" } })
    return true
end

-- Back to the index, which is tried again if it had failed.
function Library.Back()
    retryAt, lastVisible = nil, 0
    if songCovers then songCovers:ResetView() end
    rebuild, fresh = nil, nil
    local patch = ns.State.Get().openList ~= nil and { openList = ns.State.CLEAR } or nil
    if indexStatus == "failed" then
        SetIndexStatus(nil, patch)
    elseif patch then
        ns.State.Set(patch)
    end
end

-- The 1-based index of the last row on screen in the current view (the open
-- list's, while split).
-- `reporter` (optional, any value) names the window that reports: two windows
-- showing one list each report under their own name, and a report equal to
-- that window's previous one asks nothing new of the song pictures.
function Library.SetLastVisible(index, reporter)
    -- A view that comes within the look-ahead of the loaded end asks for the next
    -- page now, not at the next tick (once, on the way in).
    local open = ns.State.Get().openList
    local live = open and open.status == "ok"
    local wantedBefore = live and WantsMore(#open.rows, open.total)
    lastVisible = tonumber(index) or 0
    if live and not wantedBefore and WantsMore(#open.rows, open.total) then PokeSession() end
    local tracker = lastVisible >= 1 and ns.State.Get().openList and Tracker()
    if tracker then SchedulePoke(tracker:SetView(lastVisible, viewRows, GetTime(), reporter)) end
end

-- While split: the 1-based index of the last index row on screen. Open and Back
-- leave it alone.
function Library.SetIndexLastVisible(index)
    indexLastVisible = tonumber(index) or 0
end

-- The 1-based index row a caller waits for (nil or 0: none). While set, index pages
-- are due until that many rows are loaded or the index is complete, whatever the
-- pane shows. Cleared by Drop.
function Library.WantIndexThrough(index)
    indexWanted = tonumber(index) or 0
end

-- While on, an open list does not stop the index (see NextRequest).
function Library.SetSplit(on)
    split = on == true
end

-- Puts a previously held openList table back as the open list: the very table,
-- unless pictures are remembered for rows it holds without one, in which case a
-- copy that has them (the held table is never changed). Only for the same
-- revision and a row of the index that is the same list: kind, name and sub.
-- True, or false with nothing changed.
function Library.Restore(open, rev)
    local state = ns.State.Get()
    local library = state.library
    if type(open) ~= "table" or rev ~= state.libraryRev or not library or library.rev ~= rev then return false end
    local row = library.rows[(tonumber(open.item) or -1) + 1]
    if not row or not Matches(row, open) then return false end
    retryAt, lastVisible = nil, 0
    if songCovers then songCovers:ResetView() end
    rebuild, fresh = nil, nil
    if not open.stale and type(open.rows) == "table" then
        local shown, picture = WithRemembered(SongIdentity(rev, open.item), open.rows, open.total)
        if shown ~= open.rows then
            local copy = {}
            for k, v in pairs(open) do copy[k] = v end
            copy.rows, copy.songArt = shown, (picture or open.songArt) and true or nil
            open = copy
        end
    end
    ns.State.Set({ openList = open })
    return true
end

-- The index whatever is open: { rows, total, loading, failed }.
function Library.IndexView(state)
    if state.libraryRev == 0 then
        return { rows = {}, total = 0, loading = false, failed = false }
    end
    local library = state.library
    local rows = library and library.rows or {}
    return { rows = rows, total = library and library.total or 0,
        failed = indexStatus == "failed",
        loading = indexStatus ~= "failed" and (library == nil or #rows < library.total) }
end

-- What the pane shows: { mode = "none"|"index"|"detail", rows, total, loading,
-- failed, name }. `loading` is true while more rows are expected.
function Library.View(state)
    if state.libraryRev == 0 then
        return { mode = "none", rows = {}, total = 0, loading = false, failed = false }
    end
    local open = state.openList
    if open then
        return { mode = "detail", rows = open.rows, total = open.total, name = open.name,
            songArt = open.songArt == true, failed = open.status == "failed",
            loading = open.status ~= "failed" and #open.rows < open.total or open.status == "loading" }
    end
    local library = state.library
    local rows = library and library.rows or {}
    return { mode = "index", rows = rows, total = library and library.total or 0,
        failed = indexStatus == "failed",
        loading = indexStatus ~= "failed" and (library == nil or #rows < library.total) }
end
