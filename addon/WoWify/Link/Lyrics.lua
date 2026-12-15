local _, ns = ...

-- Lyrics: decides what to ask the companion for next and folds the answers into
-- ns.State, the way Link/Search.lua does for a search. No frames and no timers
-- of its own: Session calls NextRequest and MarkAsked, Ingest calls Apply.
--
-- State holds:
--   lyrics        the lines held, { time = seconds, text = display-safe string }
--                 (replaced as a whole when a page is added, never changed in place)
--   lyricsStatus  "loading" | "ok" | "none" | nil
--   lyricsSynced  true when at least one held line starts after 0 (unsynced
--                 lyrics have every time at 0)
--   lyricsHeldRev the lyrics revision the held lines belong to
-- `lyricsRev` in State is the companion's: it names the lyrics of the playing
-- track (0 = no lyrics source) and changes with the track and with the
-- companion's online-lyrics setting. Any change drops the lines and starts again.
--
-- WHEN IT ASKS: only while the link is connected, the Lyrics pane is on screen,
-- the "Enable lyrics" setting is not off and the revision is not 0; page after
-- page (offset = lines held) until all `total` lines are held, one request at a
-- time. Lines fetched stay while the tab is closed and need no second fetch.
--
-- ANSWERS: ok with total 0, "none" and "failed" end the fetching for the
-- revision (nothing held: no lyrics); "loading" is asked again after
-- RETRY_SECONDS and given up quietly after MAX_LOADING answers in a row;
-- "stale" adopts the revision the answer names. The fixture's lyrics are never
-- touched while the demo runs.

ns.Link = ns.Link or {}
local Lyrics = {}
ns.Link.Lyrics = Lyrics

local RETRY_SECONDS = 0.15
local MAX_LOADING = 8

local asked        -- the request last shown: { kind, rev, item, offset }
local retryAt      -- do not ask before this time (after a "loading" answer)
local loadingCount = 0
local heldRev      -- the revision the module has seen, nil before the first
local lines = {}   -- the lines held for heldRev
local total        -- the total the companion announced for heldRev, nil until the first page
local finished     -- the fetching for heldRev is over: complete, none, or given up
local synced = false

local function Protocol() return ns.Link.Protocol end

local function Enabled()
    return ns.db == nil or ns.db.lyricsEnabled ~= false
end

local function FixtureRunning()
    return ns.Fixture ~= nil and ns.Fixture.IsRunning() == true
end

local function Poke()
    local session = ns.Link.Session
    if session and session.Poke then session.Poke() end
end

-- What State says about the lines held, from the module's own memory.
local function Publish(status)
    local patch = { lyricsStatus = status or ns.State.CLEAR, lyricsHeldRev = heldRev or ns.State.CLEAR }
    if #lines > 0 then
        patch.lyrics = lines
        patch.lyricsSynced = synced
    else
        patch.lyrics = ns.State.CLEAR
        patch.lyricsSynced = ns.State.CLEAR
    end
    ns.State.Set(patch)
end

local function ForgetRequests()
    asked, retryAt, loadingCount = nil, nil, 0
end

local function Forget()
    ForgetRequests()
    lines, total, finished, synced = {}, nil, false, false
end

-- The fetching for the revision is over, with what is held: lines held stay
-- (a partial lyric is still a lyric), nothing held means no lyrics.
local function Finish()
    finished = true
    ForgetRequests()
    Publish(#lines > 0 and "ok" or "none")
end

-- The revision changed (or was seen for the first time): the lines of the old
-- one go at once.
local function Rebase(rev)
    Forget()
    heldRev = rev
    if rev == 0 then
        finished = true
        Publish("none")
    else
        Publish(Enabled() and "loading" or nil)
    end
end

-- Lyrics.Reset: the link was lost; nothing is held any more. The demo's own
-- lyrics are left alone.
function Lyrics.Reset()
    Forget()
    heldRev = nil
    if FixtureRunning() then return end
    ns.State.Set({ lyrics = ns.State.CLEAR, lyricsStatus = ns.State.CLEAR, lyricsSynced = ns.State.CLEAR,
        lyricsHeldRev = ns.State.CLEAR })
end

-- Brings the module in step with the announced revision and the setting.
local function Sync(state)
    local rev = state.lyricsRev or 0
    if rev ~= heldRev then
        Rebase(rev)
    elseif not finished and rev ~= 0 and #lines == 0 and state.lyricsStatus == nil and Enabled() then
        -- The setting was turned on after the revision was seen.
        Publish("loading")
    end
end

-- What to ask for next, or nil. `tabVisible` is whether the Lyrics pane is on
-- screen; `busy` is true while another request is queued or being read.
function Lyrics.NextRequest(now, state, tabVisible, busy)
    if FixtureRunning() or state.connected ~= true then return nil end
    Sync(state)
    if not tabVisible or not Enabled() or heldRev == 0 or finished then return nil end
    if busy or (retryAt and now < retryAt) then return nil end
    if total ~= nil and #lines >= total then return nil end
    return { kind = Protocol().LIST_LYRICS, rev = heldRev, item = 0, offset = #lines }
end

-- The request is on the strip: remember exactly what was asked, so an answer is
-- matched against it.
function Lyrics.MarkAsked(_, request)
    asked = { kind = request.kind, rev = request.rev, item = request.item, offset = request.offset }
    retryAt = nil
end

-- Folds a decoded, display-safe MSG_LIST of the lyrics kind into State. Returns
-- true when the answer was used, false and a reason when it was ignored.
function Lyrics.Apply(list)
    local P = Protocol()
    local a = asked
    if not a or list.kind ~= a.kind or list.item ~= a.item or list.offset ~= a.offset then
        return false, "not the list asked for"
    end
    asked = nil
    local state = ns.State.Get()
    if list.status == P.LIST_STALE then
        -- The answer names the revision to ask with next; waiting for a state to
        -- bring it would spend requests on the old one.
        if list.rev ~= 0 and list.rev ~= state.lyricsRev then
            ns.State.Set({ lyricsRev = list.rev })
        end
        return true
    end
    if list.status == P.LIST_NONE then
        -- No lyrics source (the answer carries revision 0): no lyrics for this one.
        Finish()
        return true
    end
    if list.rev ~= heldRev or list.rev ~= (state.lyricsRev or 0) then return false, "another revision" end
    if list.status == P.LIST_FAILED then
        Finish()
        return true
    end
    if list.status == P.LIST_LOADING then
        loadingCount = loadingCount + 1
        if loadingCount >= MAX_LOADING then
            Finish()
        else
            retryAt = GetTime() + RETRY_SECONDS
        end
        return true
    end
    -- LIST_OK
    if list.offset ~= #lines then return false, "lines do not follow the held ones" end
    loadingCount, retryAt = 0, nil
    if list.total == 0 then
        total = 0
        Finish()
        return true
    end
    -- No lines although more were promised: asking again would get the same answer.
    if #list.rows == 0 and list.offset < list.total then
        Finish()
        return true
    end
    total = list.total
    local out = {}
    for i = 1, #lines do out[i] = lines[i] end
    for i = 1, #list.rows do
        local row = list.rows[i]
        out[#out + 1] = { time = row.time, text = row.text }
        if row.time > 0 then synced = true end
    end
    lines = out
    if #lines >= total then
        finished = true
        Publish("ok")
    else
        Publish("loading")
    end
    return true
end

-- A new revision announced: the lines go at once, not at the next ask.
if ns.State and ns.State.Subscribe then
    ns.State.Subscribe("lyricsRev", function(_, state)
        if FixtureRunning() or state.connected ~= true then return end
        if (state.lyricsRev or 0) ~= heldRev then
            Rebase(state.lyricsRev or 0)
            C_Timer.After(0, Poke)
        end
    end)
end
