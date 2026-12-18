local _, ns = ...

-- The full player's page controller: it walks a history of page addresses and, for
-- each page it enters, drives the main addon's library and search models (through
-- the `api` it is given), keeps the pages' rows in a cache and says what the page
-- header shows. Pure logic: no frames, no timers, no WoW API.
--
-- An address names a page, and is copied on entry:
--   { kind = "library" }
--   { kind = "list", item }                         library index row, 0-based
--       `name`, `sub`, `kindRow`, `art`, `count` are taken from the index row at Open time and
--       are the list's identity: display only, not part of the key. Whenever the page is
--       entered again the row at `item` must still match name, sub and kind; when it does not
--       the list is looked for elsewhere in the index and the address (and its history entry)
--       follows it.
--   { kind = "search", query }                      `query` is clipped like the model clips it
--   { kind = "artist", query, item, name, fromArtist, fromArtistItem }
--       `item`: the artist's row in the query's results; for an artist reached from another
--       artist's page (`fromArtist`, that artist's name), the row in that page's set, and
--       `fromArtistItem` is the parent artist's row in the query's results
--   { kind = "searchList", query, item, name, sub, kindRow, art, artist, artistItem }
--       `item`: the album or playlist's row in the owning set. The owning set is the
--       query's results, or, with `artist` (the artist's name), that artist's page, which
--       is reached through the query's results at `artistItem`; with `fromArtist` and
--       `fromArtistItem` too, through that parent artist's page (one level of parent only).
--       `name`, `sub`, `kindRow` and `art` are display only and not part of the cache key;
--       `name` also checks that the row is still the same one.
--
-- Entering a page may need several model calls in a row (the index or the query's set
-- must be loaded before a list or an artist can be opened, and so on). `Open` sends the
-- first and remembers what remains as a pending step; the window calls `Advance` on every
-- model change and the next call goes out once what it needs is loaded. The models notify
-- synchronously, so `Advance` and `Remember` may run from inside a call a step itself made:
-- a step never runs inside itself, and notices when it was replaced meanwhile.
--
-- A step sends each command at most once. Before it has sent any it looks at the models
-- afresh each time (a set that is idle or failed is asked for again, once); after that it
-- only waits, and ends with a problem when what it asked for is not what the models hold
-- any more (another query, the link lost the command: `searchNotice` moved or the set went
-- idle) or the set failed. A row that is not loaded yet is waited for, not given up on,
-- unless the set it belongs to is complete. `Problem()` says why a page cannot be shown.

local Pages = {}
ns.Pages = Pages

local Methods = {}
local Meta = { __index = Methods }

local SEARCH_KINDS = { search = true, artist = true, searchList = true }

function Pages.New(api, nav, cache)
    return setmetatable({ api = api, nav = nav, cache = cache, serial = 0 }, Meta)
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

-- Is `row` (an index row or an opened list) the list the address names? An address
-- without an identity accepts any.
local function SameRow(row, a)
    if a.name == nil then return true end
    return row.name == a.name and row.sub == a.sub and (a.kindRow == nil or row.kind == a.kindRow)
end

-- The result set an address's rows belong to, as the levels the search state passes
-- through: 1 the query's results, 2 an artist's page, 3 the page of an artist reached from
-- that one. Returns the level the address needs, the title of the page it needs and, for
-- level 3, the title of the page before it.
local function Needed(a)
    if a.kind == "artist" then return a.fromArtist and 3 or 2, a.name, a.fromArtist end
    if a.kind == "searchList" and a.artist then return a.fromArtist and 3 or 2, a.artist, a.fromArtist end
    return 1, nil, nil
end

-- 0 when the state holds none of the levels the address needs, else the level it is.
local function LevelOf(s, a, needed, artist, parent)
    if not s or s.query ~= a.query then return 0 end
    local depth = s.depth or 0
    if depth == 0 then return 1 end
    if depth == 1 and needed >= 2 then
        if parent and s.title == parent then return 2 end
        if artist == nil or s.title == artist then return needed end
    end
    return 0
end

-- Is a held set worth keeping (on its way or answered), as opposed to one that is gone?
local function Usable(s)
    if s.status == "idle" or s.status == "failed" then return false end
    return (s.rev or 0) ~= 0 or s.status == "loading"
end

-- What the live models hold for the address: the table and its revision, or nil
-- when they hold something else (a transition is on its way).
local function Model(self, a)
    local state = self.api.State.Get()
    local kind = a.kind
    if kind == "list" then
        local o = state.openList
        if o and o.item == a.item and SameRow(o, a) then return o, state.libraryRev end
        return nil
    end
    local s = state.search
    if not s then return nil end
    if kind == "search" then
        if s.query == a.query and (s.depth or 0) == 0 then return s, s.rev end
    elseif kind == "artist" then
        if s.query == a.query and s.depth == 1 and s.title == a.name then return s, s.rev end
    elseif kind == "searchList" then
        local needed, artist, parent = Needed(a)
        local open = s.open
        if open and open.item == a.item and LevelOf(s, a, needed, artist, parent) == needed then
            return open, s.rev
        end
    end
    return nil
end

-- A command is about to be sent: from now on the step only waits for its answer. The
-- notice count is noted so a lost command can be told. `fn` returns true, or false and
-- the model's reason, in which case nothing was sent.
local function Send(self, pending, fn, ...)
    local sent, notice = pending.sent, pending.notice
    pending.sent, pending.notice = true, self.api.State.Get().searchNotice or 0
    local ok, reason = fn(...)
    if not ok then pending.sent, pending.notice = sent, notice end
    return ok, reason
end

-- The 0-based item of the one row of `rows` named `name` that `accept` takes (the
-- row's sub tells twins apart when the address holds one); nil when there is none or
-- the choice would be a guess.
local function FindNamedRow(rows, name, accept, sub)
    if name == nil then return nil end
    local found, count = nil, 0
    for i = 1, #rows do
        local r = rows[i]
        if r.name == name and accept(r) then
            found, count = i - 1, count + 1
        end
    end
    if count > 1 and sub ~= nil then
        found, count = nil, 0
        for i = 1, #rows do
            local r = rows[i]
            if r.name == name and r.sub == sub and accept(r) then
                found, count = i - 1, count + 1
            end
        end
    end
    if count == 1 then return found end
    return nil
end

-- The address names a row of the query's results by its position, which a typed (mixed)
-- set and the plain set of the same text do not share. `field` is the address field
-- that holds the position; it and the history entry follow the row to where it is now.
local function Reseat(self, pending, field, item)
    local old = pending.address
    local moved = Copy(old)
    moved[field] = item
    pending.address = moved
    -- The history entry is the one this step is for: the same table, or (a step made
    -- from a copy) the same page.
    local current = self.nav:Current()
    if current and (current == old or ns.Nav.Key(current) == ns.Nav.Key(old)) then self.nav:Replace(moved) end
end

-- One step of a search page. Returns "done", "wait", "refused" (with the model's
-- reason), "gone" (with a text) or "superseded" (the step was replaced meanwhile).
local function SearchStep(self, pending)
    local api = self.api
    local Search, P = api.Link.Search, api.Link.Protocol
    for _ = 1, 8 do
        local a = pending.address
        local state = api.State.Get()
        local s = state.search
        -- A typed search is live: the models' set is the dropdown's and `search` is only
        -- a picture of what the window showed. A query page does not look at the picture;
        -- the search sent for it (promoting the dropdown's set when it is the same query)
        -- puts a real one in its place.
        if state.suggest and not pending.sent and a.kind == "search" then s = nil end
        if pending.sent and ((state.searchNotice or 0) ~= pending.notice or not s or s.status == "idle") then
            return "gone", L("FULLPLAYER_SEARCH_LOST")
        end
        local needed, artist, parent = Needed(a)
        local level = LevelOf(s, a, needed, artist, parent)
        if level > 0 and not pending.sent and not Usable(s) then level = 0 end

        if level == 0 then
            if pending.sent then return "gone", L("FULLPLAYER_GONE") end
            local ok, reason
            if s and s.query == a.query and (s.depth or 0) > 0 and Usable(s) then
                -- The query's results are one step back from an artist's page; an opened
                -- list is closed first (that sends nothing) and put back when the command
                -- is refused.
                local held, rev = s.open, s.rev
                if held then
                    ok, reason = Search.Back()
                    if not ok then return "refused", reason end
                    if self.pending ~= pending then return "superseded" end
                end
                local now = api.State.Get().search
                if now and now.query == a.query and (now.depth or 0) > 0 then
                    ok, reason = Send(self, pending, Search.Back)
                    if not ok then
                        if held then Search.RestoreOpen(held, rev) end
                        return "refused", reason
                    end
                end
            else
                ok, reason = Send(self, pending, Search.Submit, a.query, false, pending.typed == true)
                if not ok then return "refused", reason end
            end
            if self.pending ~= pending then return "superseded" end
        elseif level < needed then
            if s.status == "failed" then return "gone", L("FULLPLAYER_FAILED") end
            if s.status ~= "ok" then return "wait" end
            -- The row that opens the next artist page: the parent's in the results, or the
            -- artist's own in the page before it.
            local own = a.kind == "artist" and a.item or a.artistItem
            local field = a.kind == "artist" and "item" or "artistItem"
            local index, want = own, artist
            if level == 1 and needed == 3 then index, want, field = a.fromArtistItem, parent, "fromArtistItem" end
            local row = s.rows[(tonumber(index) or -1) + 1]
            if want and not (row and row.kind == P.ROW_ARTIST and row.name == want) then
                local found = FindNamedRow(s.rows, want, function(r) return r.kind == P.ROW_ARTIST end)
                if found ~= nil then
                    index, row = found, s.rows[found + 1]
                    Reseat(self, pending, field, found)
                end
            end
            if not row then
                if #s.rows < (s.total or 0) then return "wait" end
                return "gone", L("FULLPLAYER_GONE")
            end
            local asked = pending.askedArtist or {}
            pending.askedArtist = asked
            if row.kind ~= P.ROW_ARTIST or (want and row.name ~= want) or asked[level] then
                return "gone", L("FULLPLAYER_GONE")
            end
            asked[level] = true
            local ok, reason = Send(self, pending, Search.OpenArtist, index)
            if not ok then
                asked[level] = nil
                return "refused", reason
            end
            if self.pending ~= pending then return "superseded" end
        elseif a.kind ~= "searchList" then
            -- The set the page needs is the current one.
            if s.open then
                local ok, reason = Search.Back()
                if not ok then return "refused", reason end
                if self.pending ~= pending then return "superseded" end
            end
            if pending.sent and s.status == "loading" then return "wait" end
            return "done"
        else
            if s.status == "failed" then return "gone", L("FULLPLAYER_FAILED") end
            if s.status ~= "ok" then return "wait" end
            local row = s.rows[(tonumber(a.item) or -1) + 1]
            local function IsList(r)
                return (P.IsAlbumRow(r.kind) or r.kind == P.ROW_PLAYLIST) and (a.kindRow == nil or r.kind == a.kindRow)
            end
            if a.name and not (row and row.name == a.name and IsList(row)) then
                local found = FindNamedRow(s.rows, a.name, IsList, a.sub)
                if found ~= nil then
                    Reseat(self, pending, "item", found)
                    a = pending.address
                    row = s.rows[found + 1]
                end
            end
            if not row then
                if #s.rows < (s.total or 0) then return "wait" end
                return "gone", L("FULLPLAYER_GONE")
            end
            if (a.name and row.name ~= a.name) or not (P.IsAlbumRow(row.kind) or row.kind == P.ROW_PLAYLIST) then
                return "gone", L("FULLPLAYER_GONE")
            end
            if s.open and s.open.item == a.item then return "done" end
            if pending.askedOpen then return "gone", L("FULLPLAYER_GONE") end
            pending.askedOpen = true
            local held = self.cache:Get(KeyOf(self, a), s.rev)
            if held and Search.RestoreOpen(held, s.rev) then return "done" end
            local ok, reason = Search.Open(a.item)
            if not ok then
                pending.askedOpen = nil
                return "refused", reason
            end
            return "done"
        end
    end
    return "wait"
end

-- The index row the list address names, as a 0-based item: only when there is exactly
-- one (twins are told apart by their song count when the address holds it).
local function FindList(rows, a)
    if a.name == nil then return nil end
    local found = {}
    for i = 1, #rows do
        if SameRow(rows[i], a) then found[#found + 1] = i - 1 end
    end
    if #found == 1 then return found[1] end
    if #found > 1 and a.count ~= nil then
        local n, pick = 0, nil
        for _, item in ipairs(found) do
            if rows[item + 1].count == a.count then n, pick = n + 1, item end
        end
        if n == 1 then return pick end
    end
    return nil
end

-- The list is somewhere else in the index now: the address and its history entry follow.
local function Rebind(self, pending, item)
    local old = pending.address
    local moved = Copy(old)
    moved.item = item
    pending.address = moved
    if self.nav:Current() == old then self.nav:Replace(moved) end
end

-- The index is asked to load through row `index` while the step waits for it.
local function WantRow(self, pending, index)
    local Library = self.api.Link.Library
    if Library.WantIndexThrough then
        Library.WantIndexThrough(index)
        pending.wanted = true
    end
end

-- The step no longer waits for an index row.
local function UnwantRow(self, pending)
    if pending and pending.wanted then
        pending.wanted = nil
        self.api.Link.Library.WantIndexThrough(nil)
    end
end

-- One step of a list page. Same results as SearchStep.
local function ListStep(self, pending)
    local api = self.api
    local Library = api.Link.Library
    for _ = 1, 3 do
        local a = pending.address
        local state = api.State.Get()
        local view = Library.IndexView(state)
        local rows = view.rows or {}
        local row = rows[(tonumber(a.item) or -1) + 1]
        local library = state.library
        if (state.libraryRev or 0) == 0 or (library and library.rev ~= state.libraryRev) then
            -- No library yet, or an index of another revision that is about to be dropped.
            return "wait"
        end
        if not (row and SameRow(row, a)) then
            local found = FindList(rows, a)
            if found == nil then
                if view.failed then return "gone", L("FULLPLAYER_FAILED") end
                if not view.loading then return "gone", L("FULLPLAYER_LIST_GONE") end
                -- The row is not loaded yet: the index must page in up to it.
                WantRow(self, pending, (tonumber(a.item) or 0) + 1)
                return "wait"
            end
            Rebind(self, pending, found)
        else
            local open = state.openList
            if open and open.item == a.item and SameRow(open, a) then
                if open.status == "failed" then
                    local ok, reason = Library.Open(a.item)
                    if not ok then return "refused", reason end
                end
                return "done"
            end
            if open and open.item == a.item then
                -- Another list sits at that row: the model would keep it.
                Library.Back()
                if self.pending ~= pending then return "superseded" end
            end
            local held = self.cache:Get(KeyOf(self, a), state.libraryRev)
            if held and Library.Restore(held, state.libraryRev) then return "done" end
            local ok, reason = Library.Open(a.item)
            if not ok then return "refused", reason end
            return "done"
        end
    end
    return "wait"
end

local function Settle(self)
    local pending = self.pending
    if not pending or pending.running then return true end
    pending.running = true
    local ok, status, reason = pcall(pending.address.kind == "list" and ListStep or SearchStep, self, pending)
    pending.running = false
    if not ok then error(status, 0) end
    if self.pending ~= pending then
        UnwantRow(self, pending)
        return true
    end
    if status == "wait" then return true end
    UnwantRow(self, pending)
    self.pending = nil
    if status == "gone" then
        self.problem = reason
    elseif status == "refused" then
        return false, reason
    end
    return true
end

-- Brings the models to the page: returns true and the address as it stands now (a list
-- may have moved in the index), or false and the model's reason, with everything as it was.
local function Enter(self, address, from, opts)
    local oldPending, oldProblem = self.pending, self.problem
    UnwantRow(self, oldPending)
    self.pending, self.problem = nil, nil
    local kind = address.kind
    local Library = self.api.Link.Library
    local pending
    if opts and opts.retry and (kind == "library" or kind == "list")
        and Library.IndexView(self.api.State.Get()).failed then
        Library.Back() -- Try again on a failed library: this is what asks for it again
    end
    if kind == "library" then
        if self.api.State.Get().openList ~= nil then Library.Back() end
    elseif kind == "list" or SEARCH_KINDS[kind] then
        pending = { address = address, typed = opts and opts.typed == true }
        self.pending = pending
        local ok, reason = Settle(self)
        if not ok then
            self.pending, self.problem = oldPending, oldProblem
            if oldPending then oldPending.wanted = nil end
            return false, reason
        end
        if from and from.kind == "list" and SEARCH_KINDS[kind] and self.api.State.Get().openList ~= nil then
            Library.Back()
        end
    end
    return true, pending and pending.address or address
end

function Methods:Open(address, opts)
    local copy = Copy(address)
    local state = self.api.State.Get()
    if SEARCH_KINDS[copy.kind] then
        copy.query = self.api.Link.Protocol.ClipSearchText(copy.query)
        if copy.query == "" then return false, "empty query" end
    elseif copy.kind == "list" then
        local row = state.library and state.library.rows[(tonumber(copy.item) or -1) + 1]
        if row then
            copy.name, copy.sub, copy.kindRow, copy.art, copy.count = row.name, row.sub, row.kind, row.art, row.count
            copy.cell = row.cell
        end
    end
    self.serial = self.serial + 1
    local mine = self.serial
    local current = self.nav:Current()
    local ok, result = Enter(self, copy, current, opts)
    if not ok then return false, result end
    if self.serial ~= mine then return true end -- a navigation made meanwhile took over
    if opts and opts.replace and current and current.kind == "search" and copy.kind == "search" then
        self.nav:Replace(result)
    else
        self.nav:Go(result)
    end
    return true
end

local function Walk(self, step, undo)
    local from = self.nav:Current()
    self.serial = self.serial + 1
    local mine = self.serial
    local target = step(self.nav)
    local ok, reason = Enter(self, target, from)
    if not ok then
        if self.serial == mine then undo(self.nav) end
        return false, reason
    end
    return true
end

-- Enters the page on show again, without touching the history: after a typing session
-- that led nowhere the main addon's search is the query's results again (see
-- Link.Search.Restore), and an artist's page or an opened list is reached from there by
-- the same steps as a first visit. Nothing for a page that is not a search.
function Methods:Reenter()
    local a = self.nav:Current()
    if not (a and SEARCH_KINDS[a.kind]) then return false end
    self.serial = self.serial + 1
    local ok = Enter(self, Copy(a), a)
    return ok == true
end

function Methods:Back()
    if not self.nav:CanBack() then return false, "nothing to go back to" end
    return Walk(self, self.nav.Back, self.nav.Forward)
end

function Methods:Forward()
    if not self.nav:CanForward() then return false, "nothing to go forward to" end
    return Walk(self, self.nav.Forward, self.nav.Back)
end

function Methods:Current()
    return self.nav:Current()
end

-- Localized text saying why the page cannot be shown (its set failed, the command was
-- lost, or the list or row it names is gone), else nil.
function Methods:Problem()
    return self.problem
end

-- Called on every model change, before Remember: sends the next pending step.
function Methods:Advance()
    local pending = self.pending
    if not pending then
        -- A list on screen that moved in the index (the model found it again): the address follows.
        local a = self.nav:Current()
        if a and a.kind == "list" and a.name ~= nil then
            local o = self.api.State.Get().openList
            if o and o.item ~= a.item and SameRow(o, a) then
                local moved = Copy(a)
                moved.item = o.item
                self.nav:Replace(moved)
            end
        end
        return
    end
    local ok = Settle(self)
    if not ok then
        self.problem = L(pending.address.kind == "list" and "FULLPLAYER_LIST_GONE" or "FULLPLAYER_SEARCH_LOST")
    end
end

function Methods:ShowsSearch()
    local a = self.nav:Current()
    return a ~= nil and SEARCH_KINDS[a.kind] == true
end

-- Is this table something a page may be put back from later?
local function Restorable(model)
    if model.stale or model.status == "failed" then return false end
    if #model.rows > 0 then return true end
    return model.status == "ok" and (model.total or 0) == 0
end

-- Stores the current page's model table under its key and revision, when the
-- model holds this page (not the previous one) and the table can be put back later.
function Methods:Remember()
    local a = self.nav:Current()
    if not a then return end
    local model, rev = Model(self, a)
    if not model or not rev or rev == 0 or not Restorable(model) then return end
    if model == self.lastModel and a == self.lastAddress and rev == self.lastRev then return end
    self.lastModel, self.lastAddress, self.lastRev = model, a, rev
    self.cache:Put(KeyOf(self, a), rev, model, #model.rows)
end

-- Is the cached table the page the address names (the key alone may have held another
-- list's rows after the index changed)?
local function Identity(snap, a)
    local kind = a.kind
    if kind == "list" then return SameRow(snap, a) end
    if kind == "search" then return snap.query == a.query and (snap.depth or 0) == 0 end
    if kind == "artist" then return snap.query == a.query and snap.depth == 1 and snap.title == a.name end
    if kind == "searchList" then return a.name == nil or snap.name == a.name end
    return false
end

-- The cached rows of the current page while the live model has none for it yet.
function Methods:Held()
    local a = self.nav:Current()
    if not a or a.kind == "library" then return nil end
    local model = Model(self, a)
    if model and (#model.rows > 0 or model.status == "failed" or Restorable(model)) then return nil end
    local snap = self.cache:Peek(KeyOf(self, a))
    if snap and not Identity(snap, a) then return nil end
    return snap
end

-- What the header shows at once: { title, sub, meta, art, artItem, artCell, kind }.
function Methods:Header()
    local a = self.nav:Current()
    local api = self.api
    local state = api.State.Get()
    local kind = a and a.kind
    if kind == "list" then
        local row = state.library and state.library.rows[a.item + 1]
        if row and SameRow(row, a) then
            return { title = row.name, sub = row.sub, kind = row.kind, art = row.art, artItem = a.item,
                artCell = row.cell, meta = row.count }
        end
        local o = state.openList
        if o and o.item == a.item and SameRow(o, a) then
            return { title = o.name, sub = o.sub, kind = o.kind, art = a.art, artItem = a.item,
                artCell = a.cell, meta = o.total }
        end
        return { title = a.name, sub = a.sub, kind = a.kindRow, art = a.art, artItem = a.item,
            artCell = a.cell, meta = a.count }
    elseif kind == "searchList" then
        local needed, artist, parent = Needed(a)
        local s = state.search
        local row = s and LevelOf(s, a, needed, artist, parent) == needed and s.rows[a.item + 1] or nil
        if row and (a.name == nil or row.name == a.name) then
            return { title = row.name, sub = row.sub, kind = row.kind, art = row.art, artItem = a.item,
                artCell = row.cell, meta = row.count }
        end
        return { title = a.name, sub = a.sub, kind = a.kindRow, art = a.art, artItem = a.item,
            artCell = a.cell }
    elseif kind == "artist" then
        return { title = a.name, kind = api.Link.Protocol.ROW_ARTIST, art = a.art, artItem = a.item,
            artCell = a.cell }
    elseif kind == "search" then
        return { title = a.query }
    end
    return { title = L("FULLPLAYER_YOUR_LIBRARY") }
end
