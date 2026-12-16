-- tests/fullplayer_pages_spec.lua -- spec for the full player's page controller, against fake models.

local function assertEqual(actual, expected, message)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(
            message or "values differ", tostring(expected), tostring(actual)))
    end
end

local P = {
    ROW_RECENT = 1, ROW_LIKED = 2, ROW_PLAYLIST = 3, ROW_ALBUM = 4, ROW_SONG = 5,
    ROW_ARTIST = 6, ROW_SINGLE = 7, ROW_COMPILATION = 8, ROW_APPEARS_ON = 9,
}
function P.IsAlbumRow(kind) return kind == 4 or kind == 7 or kind == 8 or kind == 9 end

-- A fake main addon: the state is a plain table the fakes change the way the real models do.
local function Env()
    local ns = {}
    local root = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"
    for _, f in ipairs({ "Locales/enUS.lua", "Logic/Nav.lua", "Logic/PageCache.lua", "Logic/Pages.lua" }) do
        assert(loadfile(root .. f))("WoWify_FullPlayer", ns)
    end
    local state = { libraryRev = 5, searchRev = 7, library = { rev = 5, total = 3, rows = {
        { kind = P.ROW_PLAYLIST, name = "Mix A", sub = "by me", count = 10, art = "art1" },
        { kind = P.ROW_ALBUM, name = "Album B", sub = "Band", count = 12 },
        { kind = P.ROW_PLAYLIST, name = "Mix C", sub = "x", count = 3 },
    } } }
    local calls = {}
    local env = { ns = ns, state = state, calls = calls }
    local function Rec(name, fn)
        return function(...)
            calls[#calls + 1] = name
            local args = { ... }
            env[name] = (env[name] or 0) + 1
            env.lastArgs = args
            if fn then return fn(...) end
            return true
        end
    end
    local Library = {
        Open = Rec("Library.Open", function(item)
            state.openList = { item = item, rows = {}, total = 1, status = "loading" }
            return true
        end),
        Back = Rec("Library.Back", function() state.openList = nil end),
        Restore = Rec("Library.Restore", function(open, rev)
            if rev ~= state.libraryRev then return false end
            state.openList = open
            return true
        end),
    }
    local Search = {
        Submit = Rec("Search.Submit", function(text)
            if env.refuseSubmit then return false, "link busy" end
            state.search = { query = text, rev = 0, status = "loading", total = 0, rows = {}, depth = 0 }
            return true
        end),
        OpenArtist = Rec("Search.OpenArtist", function(item)
            local s = state.search
            local row = s and s.rows[item + 1]
            if not row then return false, "no such artist" end
            state.search = { query = s.query, title = row.name, rev = 0, status = "loading", total = 0, rows = {},
                depth = 1 }
            return true
        end),
        Open = Rec("Search.Open", function(item)
            local row = state.search.rows[item + 1]
            state.search = setmetatable({ open = { item = item, name = row.name, rows = {}, total = 2,
                status = "loading" } }, { __index = state.search })
            return true
        end),
        Back = Rec("Search.Back", function()
            local s = state.search
            if s.open then
                state.search = { query = s.query, title = s.title, rev = s.rev, status = s.status, total = s.total,
                    rows = s.rows, depth = s.depth }
            elseif s.depth > 0 then
                state.search = { query = s.query, rev = 0, status = "loading", total = 0, rows = {}, depth = 0 }
            end
            return true
        end),
        RestoreOpen = Rec("Search.RestoreOpen", function(open, rev)
            if rev ~= state.search.rev then return false end
            state.search = setmetatable({ open = open }, { __index = state.search })
            return true
        end),
    }
    env.api = {
        State = { Get = function() return state end },
        Link = { Library = Library, Search = Search, Protocol = P },
        L = {},
    }
    env.pages = ns.Pages.New(env.api, ns.Nav.New(50), ns.PageCache.New(12, 4000))
    return env
end

local function Count(env, name) return env[name] or 0 end

-- Gives the fake search state a loaded set (what the companion's answer does).
local function SetLoaded(env, query, depth, title, rows, rev)
    env.state.search = { query = query, title = title, rev = rev or 9, status = "ok", total = #rows, rows = rows,
        depth = depth }
    return env.state.search
end

local function ArtistRows()
    return {
        { kind = P.ROW_SONG, name = "Song", sub = "Band", count = 100 },
        { kind = P.ROW_ARTIST, name = "Band", sub = "", count = 0, art = "ba" },
        { kind = P.ROW_ALBUM, name = "Record", sub = "Band", count = 8, art = "ra" },
    }
end

local function Loaded(env, item, rows)
    env.state.openList = { item = item, name = "n", rows = rows or { { title = "T", artist = "A" } },
        total = 1, status = "ok" }
    return env.state.openList
end

test("back to a list page puts its very table back without opening it", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local a = Loaded(env, 0)
    env.pages:Remember()
    env.pages:Open({ kind = "list", item = 2 })
    Loaded(env, 2)
    env.pages:Remember()
    local opens = Count(env, "Library.Open")
    assertEqual(env.pages:Back(), true)
    assertEqual(Count(env, "Library.Restore"), 1)
    assertEqual(env.lastArgs[1], a, "A's very table")
    assertEqual(env.lastArgs[2], 5)
    assertEqual(Count(env, "Library.Open"), opens, "no Open")
    assertEqual(env.state.openList, a)
end)

test("a moved library revision opens the list again instead of restoring", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    Loaded(env, 0)
    env.pages:Remember()
    env.pages:Open({ kind = "list", item = 2 })
    Loaded(env, 2)
    env.pages:Remember()
    env.state.libraryRev = 6
    local opens = Count(env, "Library.Open")
    env.pages:Back()
    assertEqual(Count(env, "Library.Restore"), 0, "stale entry is not offered")
    assertEqual(Count(env, "Library.Open"), opens + 1)
    assertEqual(env.lastArgs[1], 0)
end)

test("back to a list that was never remembered opens it", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 1 })
    Loaded(env, 1)
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Back()
    assertEqual(Count(env, "Library.Open"), 3, "a failed or loading list is retried by Open itself")
    assertEqual(Count(env, "Library.Restore"), 0)
end)

test("the library page asks the library to go back to its index", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Open({ kind = "library" })
    assertEqual(Count(env, "Library.Back"), 1)
    assertEqual(env.pages:Current().kind, "library")
end)

test("search then artist then back is one Search.Back and no new query", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    assertEqual(Count(env, "Search.Submit"), 1)
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    assertEqual(Count(env, "Search.OpenArtist"), 1)
    SetLoaded(env, "band", 1, "Band", ArtistRows(), 10)
    env.pages:Advance()
    assertEqual(env.pages:Back(), true)
    assertEqual(Count(env, "Search.Back"), 1)
    assertEqual(Count(env, "Search.Submit"), 1, "no new query")
    assertEqual(env.pages:Current().kind, "search")
end)

test("a search page whose set is already held sends nothing", function()
    local env = Env()
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Open({ kind = "search", query = "band" })
    assertEqual(Count(env, "Search.Submit"), 0)
    assertEqual(Count(env, "Search.Back"), 0)
end)

test("a search page held with an opened list closes that list without a query", function()
    local env = Env()
    local s = SetLoaded(env, "band", 0, nil, ArtistRows())
    env.state.search = setmetatable({ open = { item = 2, rows = {}, total = 1 } }, { __index = s })
    env.pages:Open({ kind = "search", query = "band" })
    assertEqual(Count(env, "Search.Back"), 1)
    assertEqual(Count(env, "Search.Submit"), 0)
    assertEqual(env.state.search.open, nil)
end)

test("search, a list page, then a library page makes no search call", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    SetLoaded(env, "band", 0, nil, ArtistRows())
    local submits, backs = Count(env, "Search.Submit"), Count(env, "Search.Back")
    env.pages:Open({ kind = "list", item = 0 })
    assertEqual(env.state.openList.item, 0)
    env.pages:Open({ kind = "library" })
    assertEqual(Count(env, "Search.Submit"), submits)
    assertEqual(Count(env, "Search.Back"), backs)
    assertEqual(Count(env, "Search.OpenArtist"), 0)
    assertEqual(env.state.search.query, "band", "the set is left alone")
end)

test("leaving a list page for a search page closes the open list", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Open({ kind = "search", query = "x" })
    assertEqual(Count(env, "Library.Back"), 1)
    assertEqual(Count(env, "Search.Submit"), 1)
end)

test("forward to an artist page whose set is gone queries first and opens the artist after it loads", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    SetLoaded(env, "band", 1, "Band", ArtistRows(), 10)
    env.pages:Open({ kind = "list", item = 0 })
    env.state.search = nil
    env.pages:Back()
    assertEqual(env.pages:Current().kind, "artist")
    local submits = Count(env, "Search.Submit")
    local artists = Count(env, "Search.OpenArtist")
    -- Back from the list landed on the artist page: its set is gone.
    assertEqual(submits, 2, "Submit now")
    assertEqual(artists, 1, "OpenArtist not yet")
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1, "still waiting for the set")
    SetLoaded(env, "band", 0, nil, ArtistRows(), 12)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 2)
    assertEqual(env.lastArgs[1], 1)
    assertEqual(env.pages:Problem(), nil)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 2, "once only")
end)

test("a row that no longer matches the artist's name is gone and nothing is sent", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    assertEqual(Count(env, "Search.Submit"), 1)
    local rows = ArtistRows()
    rows[2] = { kind = P.ROW_ARTIST, name = "Someone Else" }
    SetLoaded(env, "band", 0, nil, rows)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 0)
    assertEqual(type(env.pages:Problem()), "string")
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 0)
end)

test("a failed owning set is a problem", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    local s = SetLoaded(env, "band", 0, nil, {})
    s.status = "failed"
    env.pages:Advance()
    assertEqual(type(env.pages:Problem()), "string")
end)

test("an artist page already shown sends nothing", function()
    local env = Env()
    SetLoaded(env, "band", 1, "Band", ArtistRows())
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    assertEqual(Count(env, "Search.OpenArtist"), 0)
    assertEqual(Count(env, "Search.Submit"), 0)
    assertEqual(Count(env, "Search.Back"), 0)
end)

test("an artist page from another artist's page returns to the results first", function()
    local env = Env()
    SetLoaded(env, "band", 1, "Other", ArtistRows())
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    assertEqual(Count(env, "Search.Back"), 1)
    assertEqual(Count(env, "Search.Submit"), 0)
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1)
end)

test("an album of a result set opens after its set is there, from the cache when held", function()
    local env = Env()
    local s = SetLoaded(env, "band", 0, nil, ArtistRows(), 9)
    local address = { kind = "searchList", query = "band", item = 2, name = "Record", sub = "Band",
        kindRow = P.ROW_ALBUM, art = "ra" }
    env.pages:Open(address)
    assertEqual(Count(env, "Search.Open"), 1)
    assertEqual(env.lastArgs[1], 2)
    local open = env.state.search.open
    open.rows = { { title = "T", artist = "A" }, { title = "U", artist = "A" } }
    env.pages:Remember()
    env.pages:Open({ kind = "search", query = "band" })
    assertEqual(Count(env, "Search.Back"), 1, "closes the list")
    env.pages:Back()
    assertEqual(Count(env, "Search.RestoreOpen"), 1)
    assertEqual(env.lastArgs[1], open, "the held table")
    assertEqual(env.lastArgs[2], 9)
    assertEqual(Count(env, "Search.Open"), 1, "not opened again")
    assertEqual(env.state.search.open, open)
    assertEqual(s.rev, 9)
end)

test("an album of a set that is gone queries it first and opens when the row is there", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", item = 2, name = "Record", sub = "Band",
        kindRow = P.ROW_ALBUM })
    assertEqual(Count(env, "Search.Submit"), 1)
    assertEqual(Count(env, "Search.Open"), 0)
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(Count(env, "Search.Open"), 1)
    env.pages:Advance()
    assertEqual(Count(env, "Search.Open"), 1, "once only")
end)

test("an album of an artist page reaches the artist through the query first", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", artist = "Band", artistItem = 1, item = 2,
        name = "Record", kindRow = P.ROW_ALBUM })
    assertEqual(Count(env, "Search.Submit"), 1)
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1)
    assertEqual(Count(env, "Search.Open"), 0)
    SetLoaded(env, "band", 1, "Band", ArtistRows(), 11)
    env.pages:Advance()
    assertEqual(Count(env, "Search.Open"), 1)
end)

test("an album whose row changed is gone", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", item = 2, name = "Record" })
    local rows = ArtistRows()
    rows[3] = { kind = P.ROW_ALBUM, name = "Different" }
    SetLoaded(env, "band", 0, nil, rows)
    env.pages:Advance()
    assertEqual(Count(env, "Search.Open"), 0)
    assertEqual(type(env.pages:Problem()), "string")
end)

test("a refused query keeps the current page and returns the reason", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local current = env.pages:Current()
    env.refuseSubmit = true
    local ok, reason = env.pages:Open({ kind = "search", query = "band" })
    assertEqual(ok, false)
    assertEqual(reason, "link busy")
    assertEqual(env.pages:Current(), current)
    assertEqual(Count(env, "Library.Back"), 0, "the list is still open")
    assertEqual(env.pages.nav:CanForward(), false)
end)

test("a refused step on Back leaves the history where it was", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Open({ kind = "search", query = "a" })
    env.pages:Open({ kind = "list", item = 1 })
    env.refuseSubmit = true
    env.state.search = nil
    local current = env.pages:Current()
    local ok, reason = env.pages:Back()
    assertEqual(ok, false)
    assertEqual(reason, "link busy")
    assertEqual(env.pages:Current(), current)
    env.refuseSubmit = false
    assertEqual(env.pages:Back(), true)
    assertEqual(env.pages:Current().kind, "search")
end)

test("addresses are copied on entry", function()
    local env = Env()
    local address = { kind = "list", item = 0 }
    env.pages:Open(address)
    address.item = 2
    assertEqual(env.pages:Current().item, 0)
end)

test("the header of a list page comes from the index row before any rows exist", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local h = env.pages:Header()
    assertEqual(h.title, "Mix A")
    assertEqual(h.sub, "by me")
    assertEqual(h.art, "art1")
    assertEqual(h.kind, P.ROW_PLAYLIST)
    assertEqual(h.artItem, 0)
    assertEqual(h.meta, 10)
end)

test("the header of other pages", function()
    local env = Env()
    env.pages:Open({ kind = "library" })
    assertEqual(env.pages:Header().title, env.ns.L.FULLPLAYER_YOUR_LIBRARY)
    env.pages:Open({ kind = "search", query = "band" })
    assertEqual(env.pages:Header().title, "band")
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    assertEqual(env.pages:Header().title, "Band")
end)

test("the header of an album comes from its result row, else from what was saved", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", item = 2, name = "Record", sub = "Saved sub",
        kindRow = P.ROW_SINGLE, art = "sa" })
    local h = env.pages:Header()
    assertEqual(h.title, "Record")
    assertEqual(h.sub, "Saved sub")
    assertEqual(h.kind, P.ROW_SINGLE)
    assertEqual(h.art, "sa")
    assertEqual(h.artItem, 2)
    SetLoaded(env, "band", 0, nil, ArtistRows())
    h = env.pages:Header()
    assertEqual(h.sub, "Band")
    assertEqual(h.art, "ra")
    assertEqual(h.meta, 8)
end)

test("ShowsSearch is true for the search chain only", function()
    local env = Env()
    env.pages:Open({ kind = "library" })
    assertEqual(env.pages:ShowsSearch(), false)
    env.pages:Open({ kind = "list", item = 0 })
    assertEqual(env.pages:ShowsSearch(), false)
    env.pages:Open({ kind = "search", query = "q" })
    assertEqual(env.pages:ShowsSearch(), true)
end)

test("Remember stores under the current key and revision and skips an unchanged table", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local open = Loaded(env, 0)
    env.pages:Remember()
    local key = env.ns.Nav.Key({ kind = "list", item = 0 })
    assertEqual(env.pages.cache:Get(key, 5), open)
    env.pages.cache:Drop(key)
    env.pages:Remember()
    assertEqual(env.pages.cache:Peek(key), nil, "the same table is not stored twice")
end)

test("Remember does not store the previous page's table under the new key", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    Loaded(env, 0)
    env.pages:Remember()
    env.pages:Open({ kind = "list", item = 2 })
    -- During the transition the model may still hold the old list.
    env.state.openList = { item = 0, rows = { { title = "Old" } }, total = 1, status = "ok" }
    env.pages:Remember()
    local key2 = env.ns.Nav.Key({ kind = "list", item = 2 })
    assertEqual(env.pages.cache:Peek(key2), nil)
end)

test("Remember keeps search chain snapshots apart", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    local set = SetLoaded(env, "band", 0, nil, ArtistRows(), 9)
    env.pages:Remember()
    local keySearch = env.ns.Nav.Key({ kind = "search", query = "band" })
    assertEqual(env.pages.cache:Get(keySearch, 9), set)
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    env.pages:Remember() -- the model still holds the depth 0 set
    local keyArtist = env.ns.Nav.Key({ kind = "artist", query = "band", item = 1 })
    assertEqual(env.pages.cache:Peek(keyArtist), nil)
    local artistSet = SetLoaded(env, "band", 1, "Band", ArtistRows(), 10)
    env.pages:Remember()
    assertEqual(env.pages.cache:Get(keyArtist, 10), artistSet)
end)

test("Remember does not store empty rows", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Remember() -- openList is loading with no rows
    assertEqual(env.pages.cache:Count(), 0)
end)

test("Held returns the cached rows while the live model has none", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local open = Loaded(env, 0)
    env.pages:Remember()
    assertEqual(env.pages:Held(), nil, "live rows exist")
    env.state.libraryRev = 6
    env.state.openList = { item = 0, rows = {}, total = 1, status = "loading" }
    assertEqual(env.pages:Held(), open)
    env.pages:Open({ kind = "library" })
    assertEqual(env.pages:Held(), nil)
end)
