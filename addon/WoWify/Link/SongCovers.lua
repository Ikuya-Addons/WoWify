local _, ns = ...

-- SongCovers: works out which songs of an opened list are worth asking an album
-- picture for, folds the answers into the rows, and remembers the pictures it
-- was given. Pure logic: no frames, no timers; time comes in as an argument.
-- One tracker per scope (the library, the search). Tables are replaced, never
-- mutated in place.

ns.Link = ns.Link or {}
local SongCovers = {}
ns.Link.SongCovers = SongCovers

SongCovers.REST_SECONDS = 0.4
SongCovers.MAX_UNANSWERED = 6
SongCovers.KEEP_LISTS = 8
SongCovers.ASK_SPACING_SECONDS = 0.25

-- Clock values are floats; a gap of exactly the limit counts as passed.
local EPSILON = 1e-6

local MAX_SPACING_SECONDS = 4
-- The memo holds one number per row: file * 256 + cell, or NO_PICTURE.
local NO_PICTURE = -1

local Tracker = {}
Tracker.__index = Tracker

function SongCovers.New()
    local t = setmetatable({}, Tracker)
    t:Reset()
    return t
end

-- ResetView forgets the view, the rest timer, the counts and the current list,
-- and keeps the memo: used when a list is left or opened again.
function Tracker:ResetView()
    self.last = nil
    self.viewRows = nil
    self.viewAt = nil
    self.askedAt = nil
    self.unanswered = 0
    self.stuck = 0
    self.reports = {}
    self.spacing = SongCovers.ASK_SPACING_SECONDS
    self.identity = nil
end

-- Reset forgets everything, the memo too.
function Tracker:Reset()
    self:ResetView()
    self.memo = {}
    self.order = {}
end

-- SetView(last, viewRows, now, reporter) -> dueAt | nil
-- Two windows can show one list. Each reports under its own `reporter` (any
-- value; nil is one more reporter) and a report equal to that reporter's
-- previous one changes nothing, so two windows refreshing in turn do not keep
-- restarting the rest. A report that is new for its reporter makes it the view
-- that counts: the last reporter decides.
function Tracker:SetView(last, viewRows, now, reporter)
    local key = reporter == nil and true or reporter
    local previous = self.reports[key]
    if previous and previous.last == last and previous.rows == viewRows then return nil end
    self.reports[key] = { last = last, rows = viewRows }
    self.last, self.viewRows, self.viewAt = last, viewRows, now
    self.unanswered = 0
    self.stuck = 0
    self.spacing = SongCovers.ASK_SPACING_SECONDS
    return now + SongCovers.REST_SECONDS
end

-- Answered() clears the unanswered count: for an answer of this kind that the
-- caller dropped because it did not match.
function Tracker:Answered()
    self.unanswered = 0
end

-- Moves a list to the most recently used end of the order.
local function Touch(self, identity)
    local order = self.order
    local n = #order
    if order[n] == identity then return end
    for i = 1, n do
        if order[i] == identity then
            table.remove(order, i)
            break
        end
    end
    order[#order + 1] = identity
end

-- A memo is { total = <declared songs of the list when it was filled, or nil>, cells = { [i] = packed } }.
local function DropMemo(self, identity)
    self.memo[identity] = nil
    for i = 1, #self.order do
        if self.order[i] == identity then
            table.remove(self.order, i)
            break
        end
    end
end

-- The memo of a list, or nil. One that was made for a list of another size is
-- dropped: its positions no longer mean the same rows.
local function Memo(self, identity, total)
    local memo = identity and self.memo[identity]
    if not memo then return nil end
    if memo.total ~= nil and total ~= nil and memo.total ~= total then
        DropMemo(self, identity)
        return nil
    end
    if memo.total == nil then memo.total = total end
    return memo
end

-- Wanted(open, identity, total, rev, now, P) -> offset | nil, count
-- total is the list's declared number of songs, nil when not known: only a known
-- total is compared with the one the memo was made for. The window is worked out
-- from the rows loaded.
function Tracker:Wanted(open, identity, total, _, now, P)
    if identity and self.memo[identity] then Touch(self, identity) end
    local rows = open and open.rows
    if not rows or #rows == 0 then return nil end
    if P.IsAlbumRow(open.kind) or open.status == "failed" then return nil end
    self.identity = identity
    if not self.last or not self.viewRows or not self.viewAt then return nil end
    if now - self.viewAt < SongCovers.REST_SECONDS - EPSILON then return nil end
    if self.unanswered >= SongCovers.MAX_UNANSWERED or self.stuck >= SongCovers.MAX_UNANSWERED then return nil end
    if self.askedAt and now - self.askedAt < self.spacing - EPSILON then return nil end

    local memo = Memo(self, identity, total)
    local cells = memo and memo.cells
    local first = math.max(1, self.last - self.viewRows + 1)
    local lastRow = math.min(#rows, self.last + self.viewRows)
    for i = first, lastRow do
        if rows[i].art == nil and not (cells and cells[i]) then
            return i - 1, math.min(P.MAX_SONG_COVER_ROWS, lastRow - i + 1)
        end
    end
    return nil
end

function Tracker:MarkAsked(now)
    self.unanswered = self.unanswered + 1
    self.askedAt = now
end

-- total is the declared song count of the list, or nil when it is not known.
local function Remember(self, identity, total, i, art, cell)
    local memo = Memo(self, identity, total)
    if not memo then
        while #self.order >= SongCovers.KEEP_LISTS do
            self.memo[table.remove(self.order, 1)] = nil
        end
        memo = { total = total, cells = {} }
        self.memo[identity] = memo
        self.order[#self.order + 1] = identity
    else
        Touch(self, identity)
    end
    memo.cells[i] = (art == 0) and NO_PICTURE or (art * 256 + (cell or 0))
end

-- Fold(open, list, identity, total) -> patch | nil. identity names the list the
-- answer belongs to and is required (without one nothing changes); total is
-- that list's declared song count, nil when not known. The pictures are
-- remembered under it. An answer for a list other than the one the tracker is
-- on is remembered by offset alone: open is not read and nothing is returned.
function Tracker:Fold(open, list, identity, total)
    if identity == nil or not list or not list.rows then return nil end
    if identity ~= self.identity then
        for j, answer in ipairs(list.rows) do
            local i = (list.offset or 0) + j
            if answer.file and answer.file > 0 then
                Remember(self, identity, total, i, answer.file, answer.cell)
            elseif list.total == 0 then
                Remember(self, identity, total, i, 0, 0)
            end
        end
        return nil
    end
    local rows = open and open.rows
    if not rows then return nil end
    local loaded = #rows
    local out, gotPicture = nil, false
    for j, answer in ipairs(list.rows) do
        local i = (list.offset or 0) + j
        local row = rows[i]
        if row and row.art == nil then
            local art, cell
            if answer.file and answer.file > 0 then
                art, cell = answer.file, answer.cell or 0
                gotPicture = true
            elseif list.total == 0 then
                art, cell = 0, 0
            end
            if art then
                if not out then
                    out = {}
                    for k = 1, loaded do out[k] = rows[k] end
                end
                local copy = {}
                for key, value in pairs(row) do copy[key] = value end
                copy.art, copy.cell = art, cell
                out[i] = copy
                Remember(self, identity, total, i, art, cell)
            end
        end
    end
    if out then
        self.unanswered = 0
        self.stuck = 0
        self.spacing = SongCovers.ASK_SPACING_SECONDS
        return { rows = out, songArt = (gotPicture or open.songArt) and true or nil }
    end
    -- An answer that resolved no row, whatever its total, slows the asking down.
    -- One that also says nothing is left to fetch is final: the rows it left open
    -- (it named none of them, or too few) cannot be answered by asking again, so
    -- such answers are counted and the asking stops after MAX_UNANSWERED of them,
    -- until the view changes. "Still being fetched" answers are polled for ever
    -- at the slowest spacing, as a download can take a while.
    self.spacing = math.min(MAX_SPACING_SECONDS, self.spacing * 2)
    if (list.total or 0) == 0 then self.stuck = self.stuck + 1 end
    return nil
end

-- Recall(identity, total, rows) -> rows | nil: copies the known pictures onto
-- rows that have none yet; nil when that adds nothing, or when the memo was made
-- for a list of another declared total (it is dropped). total is nil when not known.
function Tracker:Recall(identity, total, rows)
    if not rows then return nil end
    local memo = Memo(self, identity, total)
    if not memo then return nil end
    Touch(self, identity)
    local out
    for i, packed in pairs(memo.cells) do
        local row = rows[i]
        if row and row.art == nil then
            if not out then
                out = {}
                for k = 1, #rows do out[k] = rows[k] end
            end
            local copy = {}
            for key, value in pairs(row) do copy[key] = value end
            if packed == NO_PICTURE then
                copy.art, copy.cell = 0, 0
            else
                copy.art, copy.cell = math.floor(packed / 256), packed % 256
            end
            out[i] = copy
        end
    end
    return out
end
