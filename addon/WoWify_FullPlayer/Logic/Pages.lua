local _, ns = ...

-- The full player's page controller: it walks a history of page addresses and, for
-- each page it enters, drives the main addon's library and search models (through
-- the `api` it is given), keeps the pages' rows in a cache and says what the page
-- header shows. Pure logic: no frames, no timers, no WoW API.
--
-- An address names a page, and is copied on entry (immutable afterwards):
--   { kind = "library" }
--   { kind = "list", item }                         library index row, 0-based
--   { kind = "search", query }
--   { kind = "artist", query, item, name }          `item`: the artist's row in the query's results
--   { kind = "searchList", query, item, name, sub, kindRow, art, artist, artistItem }
--       `item`: the album or playlist's row in the owning set. The owning set is the
--       query's results, or, with `artist` (the artist's name), that artist's page, which
--       is reached through the query's results at `artistItem`. `name`, `sub`, `kindRow`
--       and `art` are display only and not part of the cache key; `name` also checks
--       that the row is still the same one.
--
-- Entering a search page may need several model calls in a row (the query's set
-- must be loaded before its artist can be opened, and so on). `Open` sends the
-- first and remembers what remains; the window calls `Advance` on every model
-- change and the next call goes out once the set it needs is loaded. A set that
-- failed, or a row that is no longer the one the address names, makes the page
-- "gone": `Problem()` says why and nothing more is sent.

local Pages = {}
ns.Pages = Pages

local Methods = {}
local Meta = { __index = Methods }

local SEARCH_KINDS = { search = true, artist = true, searchList = true }

function Pages.New(api, nav, cache)
    return setmetatable({ api = api, nav = nav, cache = cache }, Meta)
end

local function Copy(address)
    local copy = {}
    for k, v in pairs(address) do copy[k] = v end
    return copy
end

local function L(key)
    return ns.L and ns.L[key] or key
end

-- The key of an address, kept for the address last asked about so a hot caller
-- does not build a string each time.
local function KeyOf(self, address)
    if self.keyAddress ~= address then
        self.keyAddress, self.key = address, ns.Nav.Key(address)
    end
    return self.key
end

-- The result set an address's rows belong to: the deepest of its needed levels
-- the current search state already is. 0 nothing, 1 the query's results, 2 the
-- artist's page.
local function Needed(a)
    if a.kind == "artist" then return 2, a.name end
    if a.kind == "searchList" and a.artist then return 2, a.artist end
    return 1, nil
end

local function LevelOf(s, a, needed, artist)
    if not s or s.query ~= a.query then return 0 end
    local depth = s.depth or 0
    if depth == 0 then return 1 end
    if depth == 1 and needed == 2 and (artist == nil or s.title == artist) then return 2 end
    return 0
end

-- What the live models hold for the address: the table, its revision and row count,
-- or nil when they hold something else (a transition is on its way).
local function Model(self, a)
    local state = self.api.State.Get()
    local kind = a.kind
    if kind == "list" then
        local o = state.openList
        if o and o.item == a.item then return o, state.libraryRev, #o.rows end
        return nil
    end
    local s = state.search
    if not s then return nil end
    if kind == "search" then
        if s.query == a.query and (s.depth or 0) == 0 then return s, s.rev, #s.rows end
    elseif kind == "artist" then
        if s.query == a.query and s.depth == 1 and s.title == a.name then return s, s.rev, #s.rows end
    elseif kind == "searchList" then
        local needed, artist = Needed(a)
        local open = s.open
        if open and open.item == a.item and LevelOf(s, a, needed, artist) == needed then
            return open, s.rev, #open.rows
        end
    end
    return nil
end

-- Runs the pending search steps as far as the models allow. Returns "done",
-- "wait", "refused" (with the model's reason) or "gone" (with a text).
local function Run(self)
    local pending = self.pending
    local a = pending.address
    local api = self.api
    local Search = api.Link.Search
    local needed, artist = Needed(a)
    local s = api.State.Get().search
    local level = LevelOf(s, a, needed, artist)

    if level < needed then
        if level == 1 then
            if s.status == "failed" then return "gone", L("FULLPLAYER_FAILED") end
            if s.status ~= "ok" then return "wait" end
            local index = a.kind == "artist" and a.item or a.artistItem
            local row = s.rows[(tonumber(index) or -1) + 1]
            if not row or row.kind ~= api.Link.Protocol.ROW_ARTIST or (artist and row.name ~= artist) then
                return "gone", L("FULLPLAYER_GONE")
            end
            if pending.askedArtist then return "wait" end
            pending.askedArtist = true
            local ok, reason = Search.OpenArtist(index)
            if not ok then return "refused", reason end
        else
            if pending.askedSet then return "wait" end
            pending.askedSet = true
            if s and s.query == a.query and (s.depth or 0) > 0 then
                -- The query's results are one step back from an artist's page.
                local ok, reason = true, nil
                if s.open then ok, reason = Search.Back() end
                local now = api.State.Get().search
                if ok and now and (now.depth or 0) > 0 then ok, reason = Search.Back() end
                if not ok then return "refused", reason end
            else
                local ok, reason = Search.Submit(a.query)
                if not ok then return "refused", reason end
            end
        end
        return Run(self)
    end

    -- The set the page needs is the current one.
    if a.kind ~= "searchList" then
        if s.open then
            local ok, reason = Search.Back()
            if not ok then return "refused", reason end
        end
        return "done"
    end
    if s.status == "failed" then return "gone", L("FULLPLAYER_FAILED") end
    if s.status ~= "ok" then return "wait" end
    local P = api.Link.Protocol
    local row = s.rows[(tonumber(a.item) or -1) + 1]
    if not row or (a.name and row.name ~= a.name) or not (P.IsAlbumRow(row.kind) or row.kind == P.ROW_PLAYLIST) then
        return "gone", L("FULLPLAYER_GONE")
    end
    if s.open and s.open.item == a.item then return "done" end
    if pending.askedOpen then return "wait" end
    pending.askedOpen = true
    local held = self.cache:Get(KeyOf(self, a), s.rev)
    if held and Search.RestoreOpen(held, s.rev) then return "done" end
    local ok, reason = Search.Open(a.item)
    if not ok then return "refused", reason end
    return "done"
end

local function Settle(self)
    local status, reason = Run(self)
    if status == "wait" then return true end
    self.pending = nil
    if status == "gone" then
        self.problem = reason
    elseif status == "refused" then
        return false, reason
    end
    return true
end

-- Brings the models to the page: returns true, or false and the model's reason.
local function Enter(self, address, from)
    self.problem, self.pending = nil, nil
    local Library = self.api.Link.Library
    local kind = address.kind
    if kind == "library" then
        Library.Back()
    elseif kind == "list" then
        local state = self.api.State.Get()
        local open = state.openList
        if not (open and open.item == address.item) then
            local held = self.cache:Get(KeyOf(self, address), state.libraryRev)
            if held and Library.Restore(held, state.libraryRev) then return true end
        end
        return Library.Open(address.item)
    elseif SEARCH_KINDS[kind] then
        self.pending = { address = address }
        local ok, reason = Settle(self)
        if not ok then return false, reason end
        if from and from.kind == "list" then Library.Back() end
    end
    return true
end

function Methods:Open(address)
    local copy = Copy(address)
    local ok, reason = Enter(self, copy, self.nav:Current())
    if not ok then return false, reason end
    self.nav:Go(copy)
    return true
end

function Methods:Back()
    if not self.nav:CanBack() then return false, "nothing to go back to" end
    local from = self.nav:Current()
    local ok, reason = Enter(self, self.nav:Back(), from)
    if not ok then
        self.nav:Forward()
        return false, reason
    end
    return true
end

function Methods:Forward()
    if not self.nav:CanForward() then return false, "nothing to go forward to" end
    local from = self.nav:Current()
    local ok, reason = Enter(self, self.nav:Forward(), from)
    if not ok then
        self.nav:Back()
        return false, reason
    end
    return true
end

function Methods:Current()
    return self.nav:Current()
end

-- A reason string when the page cannot be shown (its set failed or the row it
-- names is gone), else nil.
function Methods:Problem()
    return self.problem
end

-- Called on every model change, before Remember: sends the next pending step.
function Methods:Advance()
    if not self.pending then return end
    local ok, reason = Settle(self)
    if not ok then self.problem = reason end
end

function Methods:ShowsSearch()
    local a = self.nav:Current()
    return a ~= nil and SEARCH_KINDS[a.kind] == true
end

-- Stores the current page's model table under its key and revision, when the
-- model holds this page (not the previous one) and has rows.
function Methods:Remember()
    local a = self.nav:Current()
    if not a then return end
    local model, rev, count = Model(self, a)
    if not model or count == 0 or not rev or rev == 0 then return end
    if model == self.lastModel and a == self.lastAddress and rev == self.lastRev then return end
    self.lastModel, self.lastAddress, self.lastRev = model, a, rev
    self.cache:Put(KeyOf(self, a), rev, model, count)
end

-- The cached rows of the current page while the live model has none for it yet.
function Methods:Held()
    local a = self.nav:Current()
    if not a or a.kind == "library" then return nil end
    local model, _, count = Model(self, a)
    if model and count > 0 then return nil end
    return self.cache:Peek(KeyOf(self, a))
end

-- What the header shows at once: { title, sub, meta, art, artItem, kind }.
function Methods:Header()
    local a = self.nav:Current()
    local api = self.api
    local state = api.State.Get()
    local kind = a and a.kind
    if kind == "list" then
        local row = state.library and state.library.rows[a.item + 1]
        if row then
            return { title = row.name, sub = row.sub, kind = row.kind, art = row.art, artItem = a.item,
                meta = row.count }
        end
        local o = state.openList
        if o and o.item == a.item then
            return { title = o.name, sub = o.sub, kind = o.kind, artItem = a.item, meta = o.total }
        end
        return { artItem = a.item }
    elseif kind == "searchList" then
        local needed, artist = Needed(a)
        local s = state.search
        local row = s and LevelOf(s, a, needed, artist) == needed and s.rows[a.item + 1] or nil
        if row and (a.name == nil or row.name == a.name) then
            return { title = row.name, sub = row.sub, kind = row.kind, art = row.art, artItem = a.item,
                meta = row.count }
        end
        return { title = a.name, sub = a.sub, kind = a.kindRow, art = a.art, artItem = a.item }
    elseif kind == "artist" then
        return { title = a.name, kind = api.Link.Protocol.ROW_ARTIST, art = a.art, artItem = a.item }
    elseif kind == "search" then
        return { title = a.query }
    end
    return { title = L("FULLPLAYER_YOUR_LIBRARY") }
end
