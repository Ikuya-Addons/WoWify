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

function P.ClipSearchText(s)
    if type(s) ~= "string" then return "" end
    s = s:gsub("[%z\1-\31\127]", ""):match("^%s*(.-)%s*$")
    if #s <= 58 then return s end
    local cut = 58
    while cut > 0 do
        local c = s:byte(cut + 1)
        if c < 0x80 or c >= 0xC0 then break end
        cut = cut - 1
    end
    return (s:sub(1, cut):gsub("%s+$", ""))
end

local CLEAR = {}

local function CopyWith(t, changes)
    local n = {}
    for k, v in pairs(t) do n[k] = v end
    for k, v in pairs(changes) do
        if v == CLEAR then n[k] = nil else n[k] = v end
    end
    return n
end

local function SameList(row, open)
    return row.kind == open.kind and row.name == open.name and row.sub == open.sub
end

-- A fake main addon. Its models change the state and then notify synchronously, as State.Set
-- does: the notify calls Advance then Remember on the pages under test, from inside the model call.
local function Env()
    local ns = {}
    local root = WOWIFY_REPO_ROOT .. "/addon/WoWify_FullPlayer/"
    for _, f in ipairs({ "Locales/enUS.lua", "Logic/Nav.lua", "Logic/PageCache.lua", "Logic/Pages.lua" }) do
        assert(loadfile(root .. f))("WoWify_FullPlayer", ns)
    end
    local state = { libraryRev = 5, searchRev = 7, searchNotice = 0, library = { rev = 5, total = 3, rows = {
        { kind = P.ROW_PLAYLIST, name = "Mix A", sub = "by me", count = 10, art = "art1" },
        { kind = P.ROW_ALBUM, name = "Album B", sub = "Band", count = 12 },
        { kind = P.ROW_PLAYLIST, name = "Mix C", sub = "x", count = 3 },
    } } }
    local env = { ns = ns, state = state, notify = {} }
    local function Changed()
        if env.pages then
            env.pages:Advance()
            env.pages:Remember()
        end
        for _, fn in ipairs(env.notify) do fn() end
    end
    local function SetState(patch)
        for k, v in pairs(patch) do
            if v == CLEAR then state[k] = nil else state[k] = v end
        end
        Changed()
    end
    local function Rec(name, fn)
        return function(...)
            env[name] = (env[name] or 0) + 1
            env.lastArgs = { ... }
            env.lastCall = name
            if fn then return fn(...) end
            return true
        end
    end
    local Library = {
        Open = Rec("Library.Open", function(item)
            local row = state.library and state.library.rows[(tonumber(item) or -1) + 1]
            if not row then return false, "no such row" end
            local open = state.openList
            if open and open.item == item then return true end
            SetState({ openList = { item = item, name = row.name, kind = row.kind, sub = row.sub,
                total = row.count or 0, rows = {}, status = "loading" } })
            return true
        end),
        Back = Rec("Library.Back", function()
            if state.openList then SetState({ openList = CLEAR }) end
        end),
        Restore = Rec("Library.Restore", function(open, rev)
            local lib = state.library
            if rev ~= state.libraryRev or not lib or lib.rev ~= rev then return false end
            local row = lib.rows[open.item + 1]
            if not row or not SameList(row, open) then return false end
            SetState({ openList = open })
            return true
        end),
        WantIndexThrough = function(index)
            env.wanted = index
            env.wantCalls = (env.wantCalls or 0) + 1
        end,
        IndexView = function(st)
            if st.libraryRev == 0 then return { rows = {}, total = 0, loading = false, failed = false } end
            local lib = st.library
            local rows = lib and lib.rows or {}
            return { rows = rows, total = lib and lib.total or 0, failed = env.indexFailed == true,
                loading = env.indexFailed ~= true and (lib == nil or #rows < lib.total) }
        end,
    }
    local Search = {
        Submit = Rec("Search.Submit", function(text, escaped, typed)
            env.typed = typed
            if env.refuseSubmit then return false, "link busy" end
            SetState({ search = { query = P.ClipSearchText(text), rev = 0, status = "loading", total = 0,
                rows = {}, depth = 0 } })
            return true
        end),
        OpenArtist = Rec("Search.OpenArtist", function(item)
            local s = state.search
            local row = s and s.rows[(tonumber(item) or -1) + 1]
            if not row or row.kind ~= P.ROW_ARTIST then return false, "no such artist" end
            if env.refuseArtist then return false, "link busy" end
            SetState({ search = { query = s.query, title = row.name, rev = 0, status = "loading", total = 0,
                rows = {}, depth = 1 } })
            return true
        end),
        Open = Rec("Search.Open", function(item)
            local s = state.search
            local row = s and s.rows[(tonumber(item) or -1) + 1]
            if not row or not (P.IsAlbumRow(row.kind) or row.kind == P.ROW_PLAYLIST) then
                return false, "no such list"
            end
            if env.refuseOpen then return false, "refused" end
            if s.open and s.open.item == item then return true end
            SetState({ search = CopyWith(s, { open = { item = item, name = row.name, sub = row.sub,
                kind = row.kind, total = row.count or 0, rows = {}, status = "loading" } }) })
            return true
        end),
        Back = Rec("Search.Back", function()
            local s = state.search
            if not s then return false, "nothing to go back from" end
            if s.open then
                SetState({ search = CopyWith(s, { open = CLEAR }) })
                return true
            end
            if (s.depth or 0) > 0 then
                if env.refuseBack then return false, "link busy" end
                SetState({ search = { query = s.query, rev = 0, status = "loading", total = 0, rows = {},
                    depth = s.depth - 1 } })
                return true
            end
            return false, "nothing to go back from"
        end),
        RestoreOpen = Rec("Search.RestoreOpen", function(open, rev)
            local s = state.search
            if type(open) ~= "table" or not s or rev ~= s.rev then return false end
            local row = s.rows[(tonumber(open.item) or -1) + 1]
            if not row or not SameList(row, open) then return false end
            SetState({ search = CopyWith(s, { open = open }) })
            return true
        end),
    }
    env.api = {
        State = { Get = function() return state end },
        Link = { Library = Library, Search = Search, Protocol = P },
    }
    env.set = SetState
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
    local row = env.state.library.rows[item + 1]
    env.state.openList = { item = item, name = row.name, kind = row.kind, sub = row.sub,
        rows = rows or { { title = "T", artist = "A" } }, total = rows and #rows or 1, status = "ok" }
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
    env.state.library = { rev = 6, total = 3, rows = env.state.library.rows }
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

test("a query page opened while a typed search is live ignores the picture and sends one non-typed search", function()
    local env = Env()
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.state.suggest = { query = "band", rev = 11, status = "ok", total = 0, rows = {}, depth = 0 }
    env.pages:Open({ kind = "search", query = "band" })
    assertEqual(Count(env, "Search.Submit"), 1, "one command (the model promotes the typed set)")
    assertEqual(env.typed, false, "not typed")
end)

test("Reenter takes an artist's page again through the query's results, leaving the history alone", function()
    local env = Env()
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    SetLoaded(env, "band", 1, "Band", ArtistRows(), 10)
    env.pages:Advance()
    -- A typing session ended: the model holds the query's results again, loading.
    env.state.search = { query = "band", rev = 0, status = "loading", total = 0, rows = {}, depth = 0 }
    local before = env.pages:Current()
    assertEqual(env.pages:Reenter(), true, "re-entered")
    assertEqual(env.pages:Current(), before, "the history is untouched")
    assertEqual(Count(env, "Search.OpenArtist"), 1, "the artist is not opened before the rows are there")
    SetLoaded(env, "band", 0, nil, ArtistRows(), 12)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 2, "opened once the rows are there")
    assertEqual(env.state.search.depth, 1, "the artist's page")
end)

test("Reenter does nothing for a page that is not a search", function()
    local env = Env()
    env.pages:Open({ kind = "library" })
    assertEqual(env.pages:Reenter(), false)
end)

test("a search page held with an opened list closes that list without a query", function()
    local env = Env()
    local s = SetLoaded(env, "band", 0, nil, ArtistRows())
    env.state.search = CopyWith(s, { open = { item = 2, rows = {}, total = 1 } })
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

-- A page reached from a mixed set holds that set's row position. Entered again, the set is
-- the grouped plain one and the row is somewhere else: it is found again by name and kind.
local function MovedRows()
    return {
        { kind = P.ROW_SONG, name = "Hit", sub = "Other", count = 100 },
        { kind = P.ROW_SONG, name = "Another", sub = "Other", count = 90 },
        { kind = P.ROW_ARTIST, name = "Other Band", sub = "", count = 0 },
        { kind = P.ROW_ARTIST, name = "Band", sub = "", count = 0 },
        { kind = P.ROW_ALBUM, name = "Record", sub = "Band", count = 8 },
        { kind = P.ROW_PLAYLIST, name = "Road Mix", sub = "me", count = 8 },
    }
end

test("an artist page whose row moved is found again by name and kind, and the history follows", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 0, name = "Band" })
    SetLoaded(env, "band", 0, nil, MovedRows(), 9)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1, "opened")
    assertEqual(env.lastArgs[1], 3, "at its new row")
    assertEqual(env.pages:Current().item, 3, "the address follows it")
    assertEqual(env.pages:Problem(), nil)
end)

test("an album whose row moved is found again by name and kind", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", item = 1, name = "Record", sub = "Band",
        kindRow = P.ROW_ALBUM })
    SetLoaded(env, "band", 0, nil, MovedRows(), 9)
    env.pages:Advance()
    assertEqual(Count(env, "Search.Open"), 1, "opened")
    assertEqual(env.lastArgs[1], 4, "at its new row")
    assertEqual(env.pages:Current().item, 4)
    assertEqual(env.pages:Problem(), nil)
end)

test("a playlist whose row moved is found again by name and kind", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", item = 0, name = "Road Mix", sub = "me",
        kindRow = P.ROW_PLAYLIST })
    SetLoaded(env, "band", 0, nil, MovedRows(), 9)
    env.pages:Advance()
    assertEqual(Count(env, "Search.Open"), 1, "opened")
    assertEqual(env.lastArgs[1], 5, "at its new row")
    assertEqual(env.pages:Problem(), nil)
end)

test("an album of an artist's page whose artist row moved reaches the artist at its new row", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", artist = "Band", artistItem = 0, item = 2,
        name = "Record", kindRow = P.ROW_ALBUM })
    SetLoaded(env, "band", 0, nil, MovedRows(), 9)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1)
    assertEqual(env.lastArgs[1], 3, "the artist's new row")
    SetLoaded(env, "band", 1, "Band", ArtistRows(), 11)
    env.pages:Advance()
    assertEqual(Count(env, "Search.Open"), 1)
    assertEqual(env.pages:Problem(), nil)
end)

test("a related artist whose parent's row moved reaches the parent at its new row", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Related", fromArtist = "Band",
        fromArtistItem = 0 })
    SetLoaded(env, "band", 0, nil, MovedRows(), 9)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1)
    assertEqual(env.lastArgs[1], 3, "the parent's new row")
end)

test("a row that is truly not there, or is there twice, is gone and nothing is opened", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 0, name = "Nobody" })
    SetLoaded(env, "band", 0, nil, MovedRows(), 9)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 0, "no such artist")
    assertEqual(type(env.pages:Problem()), "string")
    local twins = Env()
    twins.pages:Open({ kind = "searchList", query = "band", item = 0, name = "Record", kindRow = P.ROW_ALBUM })
    local rows = MovedRows()
    rows[#rows + 1] = { kind = P.ROW_ALBUM, name = "Record", sub = "Other", count = 3 }
    SetLoaded(twins, "band", 0, nil, rows, 9)
    twins.pages:Advance()
    assertEqual(Count(twins, "Search.Open"), 0, "two albums of that name are not guessed between")
    assertEqual(type(twins.pages:Problem()), "string")
    local wrongKind = Env()
    wrongKind.pages:Open({ kind = "searchList", query = "band", item = 0, name = "Band", kindRow = P.ROW_ALBUM })
    SetLoaded(wrongKind, "band", 0, nil, MovedRows(), 9)
    wrongKind.pages:Advance()
    assertEqual(Count(wrongKind, "Search.Open"), 0, "an artist of that name is not an album")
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

-- An artist reached from another artist's page: the artist's own set holds a related artist.
local function BandPageRows()
    return {
        { kind = P.ROW_SONG, name = "Song", sub = "Band", count = 100 },
        { kind = P.ROW_ARTIST, name = "Related", sub = "", count = 0, art = "re" },
        { kind = P.ROW_ALBUM, name = "Record", sub = "Band", count = 8, art = "ra" },
    }
end

local RELATED = { kind = "artist", query = "band", item = 1, name = "Related", fromArtist = "Band",
    fromArtistItem = 1 }

test("a related artist opens from the artist's page with one OpenArtist and no Back", function()
    local env = Env()
    SetLoaded(env, "band", 1, "Band", BandPageRows(), 10)
    assertEqual(env.pages:Open(RELATED), true)
    assertEqual(Count(env, "Search.OpenArtist"), 1)
    assertEqual(env.lastArgs[1], 1)
    assertEqual(Count(env, "Search.Back"), 0)
    assertEqual(Count(env, "Search.Submit"), 0)
    assertEqual(env.state.search.title, "Related")
    SetLoaded(env, "band", 1, "Related", ArtistRows(), 11)
    env.pages:Advance()
    assertEqual(env.pages:Problem(), nil)
    assertEqual(Count(env, "Search.OpenArtist"), 1, "once only")
end)

test("a related artist reaches its parent through the results first", function()
    local env = Env()
    SetLoaded(env, "band", 0, nil, ArtistRows(), 9)
    env.pages:Open(RELATED)
    assertEqual(Count(env, "Search.OpenArtist"), 1)
    assertEqual(env.state.search.title, "Band", "the parent first")
    SetLoaded(env, "band", 1, "Band", BandPageRows(), 10)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 2)
    assertEqual(env.state.search.title, "Related")
    SetLoaded(env, "band", 1, "Related", ArtistRows(), 11)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 2, "once per level")
    assertEqual(env.pages:Problem(), nil)
end)

test("back from a related artist returns to the parent artist and forward to the related one", function()
    local env = Env()
    SetLoaded(env, "band", 0, nil, ArtistRows(), 9)
    env.pages:Open({ kind = "search", query = "band" })
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    SetLoaded(env, "band", 1, "Band", BandPageRows(), 10)
    env.pages:Advance()
    env.pages:Open(RELATED)
    SetLoaded(env, "band", 1, "Related", ArtistRows(), 11)
    env.pages:Advance()
    local artists = Count(env, "Search.OpenArtist")
    assertEqual(env.pages:Back(), true)
    assertEqual(env.pages:Current().name, "Band")
    assertEqual(Count(env, "Search.Back"), 1)
    SetLoaded(env, "band", 0, nil, ArtistRows(), 12)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), artists + 1)
    assertEqual(env.state.search.title, "Band")
    SetLoaded(env, "band", 1, "Band", BandPageRows(), 13)
    env.pages:Advance()
    assertEqual(env.pages:Forward(), true)
    assertEqual(env.pages:Current().name, "Related")
    assertEqual(env.state.search.title, "Related", "one OpenArtist from the parent's page")
    assertEqual(env.pages:Problem(), nil)
end)

test("a related artist restores after the model moved: query, parent, then the artist", function()
    local env = Env()
    env.pages:Open(RELATED)
    assertEqual(Count(env, "Search.Submit"), 1)
    SetLoaded(env, "band", 0, nil, ArtistRows(), 9)
    env.pages:Advance()
    SetLoaded(env, "band", 1, "Band", BandPageRows(), 10)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 2)
    assertEqual(env.state.search.title, "Related")
    assertEqual(env.pages:Problem(), nil)
end)

test("a related artist the link refuses leaves the page and history as they were", function()
    local env = Env()
    SetLoaded(env, "band", 1, "Band", BandPageRows(), 10)
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    local before = env.pages:Current()
    env.refuseArtist = true
    local ok, reason = env.pages:Open(RELATED)
    assertEqual(ok, false)
    assertEqual(reason, "link busy")
    assertEqual(env.pages:Current(), before)
    assertEqual(env.pages:Problem(), nil)
end)

test("a related artist whose row is another artist now is gone", function()
    local env = Env()
    local rows = BandPageRows()
    rows[2] = { kind = P.ROW_ARTIST, name = "Someone Else" }
    SetLoaded(env, "band", 1, "Band", rows, 10)
    env.pages:Open(RELATED)
    assertEqual(Count(env, "Search.OpenArtist"), 0)
    assertEqual(type(env.pages:Problem()), "string")
end)

test("a related artist and the same artist from the results are different pages", function()
    local env = Env()
    local nav = env.ns.Nav
    assertEqual(nav.Key(RELATED) ~= nav.Key({ kind = "artist", query = "band", item = 1 }), true)
end)

test("an album of a related artist's page goes query, parent, artist, then the album", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", artist = "Related", artistItem = 1, fromArtist = "Band",
        fromArtistItem = 1, item = 2, name = "Record", kindRow = P.ROW_ALBUM })
    SetLoaded(env, "band", 0, nil, ArtistRows(), 9)
    env.pages:Advance()
    SetLoaded(env, "band", 1, "Band", BandPageRows(), 10)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 2)
    local rows = ArtistRows()
    SetLoaded(env, "band", 1, "Related", rows, 11)
    env.pages:Advance()
    assertEqual(Count(env, "Search.Open"), 1)
    assertEqual(env.lastArgs[1], 2)
    assertEqual(env.pages:Problem(), nil)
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

test("pages: header tables carry artCell", function()
    local env = Env()
    -- an index row with a cell: the header and the saved address carry it
    env.state.library.rows[1].cell = 11
    env.pages:Open({ kind = "list", item = 0 })
    assertEqual(env.pages:Header().artCell, 11, "from the index row")
    assertEqual(env.pages:Current().cell, 11, "the address keeps it")
    -- an index row that moved away: what the address saved is drawn
    env.state.library.rows[1].name = "Other"
    assertEqual(env.pages:Header().artCell, 11, "from the saved address")
    env.state.library.rows[1].cell = nil
    env.state.library.rows[1].name = "Mix A"
    assertEqual(env.pages:Header().artCell, nil, "a row without one")
    -- a result row's own cell
    local env2 = Env()
    env2.pages:Open({ kind = "searchList", query = "band", item = 2, name = "Record", sub = "Saved sub",
        kindRow = P.ROW_SINGLE, art = "sa", cell = 4 })
    assertEqual(env2.pages:Header().artCell, 4, "saved cell of a result")
    SetLoaded(env2, "band", 0, nil, ArtistRows())
    assertEqual(env2.pages:Header().artCell, nil, "the answered row has none")
    env2.state.search.rows[3].cell = 13
    assertEqual(env2.pages:Header().artCell, 13, "the answered row's cell")
    env2.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band", art = "ba", cell = 2 })
    assertEqual(env2.pages:Header().artCell, 2, "an artist page")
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

test("Remember does not store the previous page's table while the address already changed", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local first = Loaded(env, 0)
    env.pages:Remember()
    env.pages:Open({ kind = "list", item = 2 })
    local second = Loaded(env, 2)
    env.pages:Remember()
    -- The index is dropped (a new library revision): going back has to wait for it,
    -- and the model still holds list 2 while the address is already list 0.
    local library = env.state.library
    env.state.library = nil
    assertEqual(env.pages:Back(), true)
    assertEqual(env.pages:Current().item, 0)
    assertEqual(env.state.openList, second, "the model still holds the other page")
    env.pages:Remember()
    local key0 = env.ns.Nav.Key({ kind = "list", item = 0 })
    local key2 = env.ns.Nav.Key({ kind = "list", item = 2 })
    assertEqual(env.pages.cache:Peek(key0), first, "list 2's table did not replace list 0's")
    assertEqual(env.pages.cache:Peek(key2), second)
    env.state.library = library
end)

test("Remember keeps search chain snapshots apart", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    local set = SetLoaded(env, "band", 0, nil, ArtistRows(), 9)
    env.pages:Remember()
    local keySearch = env.ns.Nav.Key({ kind = "search", query = "band" })
    assertEqual(env.pages.cache:Get(keySearch, 9), set)
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    env.pages:Remember() -- the model holds the artist's page, still loading and without rows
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

-- ---- re-entrancy --------------------------------------------------------------------

test("an artist opened with the set loaded survives the model notifying from inside the call", function()
    local env = Env()
    SetLoaded(env, "band", 0, nil, ArtistRows())
    assertEqual(env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" }), true)
    assertEqual(Count(env, "Search.OpenArtist"), 1)
    assertEqual(Count(env, "Search.Submit"), 0)
    assertEqual(env.pages:Problem(), nil)
    SetLoaded(env, "band", 1, "Band", ArtistRows(), 10)
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1)
end)

test("a page opened from inside a model call's notification keeps its own step", function()
    local env = Env()
    SetLoaded(env, "band", 0, nil, ArtistRows())
    local fired = false
    env.notify[1] = function()
        if fired then return end
        fired = true
        env.pages:Open({ kind = "search", query = "other" })
    end
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    assertEqual(env.pages:Current().kind, "search")
    assertEqual(Count(env, "Search.Submit"), 1)
    assertEqual(Count(env, "Search.OpenArtist"), 1)
    SetLoaded(env, "other", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(env.pages:Problem(), nil)
    assertEqual(Count(env, "Search.Submit"), 1)
    assertEqual(Count(env, "Search.OpenArtist"), 1)
end)

-- ---- a list page keeps its identity -------------------------------------------------

local function TwoLists(env)
    env.pages:Open({ kind = "list", item = 0 })
    Loaded(env, 0)
    env.pages:Remember()
    env.pages:Open({ kind = "list", item = 1 })
    Loaded(env, 1)
    env.pages:Remember()
    env.pages.cache:Clear()
end

test("a list page stores the index row's identity on its address", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local a = env.pages:Current()
    assertEqual(a.name, "Mix A")
    assertEqual(a.sub, "by me")
    assertEqual(a.kindRow, P.ROW_PLAYLIST)
    assertEqual(env.ns.Nav.Key(a), env.ns.Nav.Key({ kind = "list", item = 0 }), "identity is not part of the key")
end)

test("opening a list while the index is not loaded waits instead of refusing", function()
    local env = Env()
    local library = env.state.library
    env.state.library = nil
    assertEqual(env.pages:Open({ kind = "list", item = 0 }), true)
    assertEqual(Count(env, "Library.Open"), 0)
    env.state.library = library
    env.pages:Advance()
    assertEqual(Count(env, "Library.Open"), 1)
    env.pages:Advance()
    assertEqual(Count(env, "Library.Open"), 1, "once only")
end)

test("going back to a list while the index is not loaded waits and opens it when the index arrives", function()
    local env = Env()
    TwoLists(env)
    local library = env.state.library
    env.state.library = nil
    local opens = Count(env, "Library.Open")
    assertEqual(env.pages:Back(), true)
    assertEqual(Count(env, "Library.Open"), opens, "nothing sent yet")
    assertEqual(env.pages:Problem(), nil)
    env.state.library = library
    env.pages:Advance()
    assertEqual(Count(env, "Library.Open"), opens + 1)
    assertEqual(env.lastArgs[1], 0)
    env.pages:Advance()
    assertEqual(Count(env, "Library.Open"), opens + 1)
end)

test("a list that moved in the index is opened at its new row and the history follows", function()
    local env = Env()
    TwoLists(env)
    local lib = env.state.library
    env.state.library = { rev = 5, total = 3, rows = { lib.rows[2], lib.rows[3], lib.rows[1] } }
    assertEqual(env.pages:Back(), true)
    assertEqual(Count(env, "Library.Open"), 3)
    assertEqual(env.lastArgs[1], 2, "Mix A is now row 2")
    assertEqual(env.pages:Current().item, 2)
    assertEqual(env.pages.nav.keys[env.pages.nav.pos], env.ns.Nav.Key({ kind = "list", item = 2 }))
    assertEqual(env.pages:Problem(), nil)
    assertEqual(env.pages:Header().title, "Mix A")
end)

test("a list that is no longer in a complete index is a problem and nothing is opened", function()
    local env = Env()
    TwoLists(env)
    local lib = env.state.library
    env.state.library = { rev = 5, total = 2, rows = { lib.rows[2], lib.rows[3] } }
    local opens = Count(env, "Library.Open")
    assertEqual(env.pages:Back(), true)
    assertEqual(Count(env, "Library.Open"), opens)
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_LIST_GONE)
    assertEqual(env.ns.L.FULLPLAYER_LIST_GONE ~= "FULLPLAYER_LIST_GONE", true)
    env.pages:Advance()
    assertEqual(Count(env, "Library.Open"), opens)
    local h = env.pages:Header()
    assertEqual(h.title, "Mix A", "the saved name")
    assertEqual(h.sub, "by me")
    assertEqual(h.kind, P.ROW_PLAYLIST)
end)

test("a list not found in a partly loaded index is waited for", function()
    local env = Env()
    TwoLists(env)
    local lib = env.state.library
    env.state.library = { rev = 5, total = 4, rows = { lib.rows[2], lib.rows[3] } }
    local opens = Count(env, "Library.Open")
    env.pages:Back()
    assertEqual(Count(env, "Library.Open"), opens)
    assertEqual(env.pages:Problem(), nil)
    env.state.library = { rev = 5, total = 4, rows = { lib.rows[2], lib.rows[3], lib.rows[2], lib.rows[1] } }
    env.pages:Advance()
    assertEqual(Count(env, "Library.Open"), opens + 1)
    assertEqual(env.lastArgs[1], 3)
end)

test("Try again on a failed index asks the library for it again, and only then", function()
    local env = Env()
    env.pages:Open({ kind = "library" })
    env.indexFailed = true
    env.pages:Open({ kind = "library" })
    assertEqual(Count(env, "Library.Back"), 0, "plain navigation does not retry")
    env.pages:Open({ kind = "library" }, { retry = true })
    assertEqual(Count(env, "Library.Back"), 1, "the retry does")
    env.indexFailed = false
    env.pages:Open({ kind = "library" }, { retry = true })
    assertEqual(Count(env, "Library.Back"), 1, "nothing to retry on a sound index")
end)

test("a failed index is a problem, not a wait", function()
    local env = Env()
    TwoLists(env)
    env.state.library = nil
    env.indexFailed = true
    env.pages:Back()
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_FAILED)
end)

-- ---- what is remembered -------------------------------------------------------------

test("Remember skips a stale or failed list and keeps a known empty one", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local open = Loaded(env, 0)
    open.stale = true
    env.pages:Remember()
    assertEqual(env.pages.cache:Count(), 0, "stale")
    open = Loaded(env, 0)
    open.status = "failed"
    env.pages:Remember()
    assertEqual(env.pages.cache:Count(), 0, "failed")
    open = Loaded(env, 0, {})
    open.total = 0
    env.pages:Remember()
    assertEqual(env.pages.cache:Count(), 1, "empty and known")
    assertEqual(env.pages:Held(), nil, "a list known to be empty holds nothing back")
end)

test("Remember skips a failed search set and a failed search-opened list", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    local s = SetLoaded(env, "band", 0, nil, ArtistRows(), 9)
    s.status = "failed"
    env.pages:Remember()
    assertEqual(env.pages.cache:Count(), 0)
    s.status = "ok"
    env.pages:Open({ kind = "searchList", query = "band", item = 2, name = "Record", sub = "Band",
        kindRow = P.ROW_ALBUM })
    local open = env.state.search.open
    local key = env.ns.Nav.Key(env.pages:Current())
    open.rows = { { title = "T", artist = "A" } }
    open.status = "failed"
    env.pages:Remember()
    assertEqual(env.pages.cache:Peek(key), nil)
    open.status = "ok"
    env.pages:Remember()
    assertEqual(env.pages.cache:Peek(key), open)
end)

-- ---- partly loaded sets -------------------------------------------------------------

test("an artist row that is not loaded yet is waited for, not gone", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    local s = SetLoaded(env, "band", 0, nil, { ArtistRows()[1] })
    s.total = 3
    env.pages:Advance()
    assertEqual(env.pages:Problem(), nil)
    assertEqual(Count(env, "Search.OpenArtist"), 0)
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1)
end)

test("an artist row missing from a complete set is gone", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 7, name = "Nobody" })
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_GONE)
    assertEqual(Count(env, "Search.OpenArtist"), 0)
end)

test("an album row that is not loaded yet is waited for, a missing one in a complete set is gone", function()
    local env = Env()
    env.pages:Open({ kind = "searchList", query = "band", item = 2, name = "Record" })
    local s = SetLoaded(env, "band", 0, nil, { ArtistRows()[1] })
    s.total = 3
    env.pages:Advance()
    assertEqual(env.pages:Problem(), nil)
    assertEqual(Count(env, "Search.Open"), 0)
    local gone = Env()
    gone.pages:Open({ kind = "searchList", query = "band", item = 9, name = "Nothing Of That Name" })
    SetLoaded(gone, "band", 0, nil, ArtistRows())
    gone.pages:Advance()
    assertEqual(gone.pages:Problem(), gone.ns.L.FULLPLAYER_GONE)
    assertEqual(Count(gone, "Search.Open"), 0)
end)

-- ---- lost commands ------------------------------------------------------------------

test("a search command the link lost ends the wait with a problem", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    env.state.searchNotice = 1
    env.state.search = { query = "old", rev = 7, status = "loading", total = 0, rows = {}, depth = 0 }
    env.pages:Advance()
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_SEARCH_LOST)
    assertEqual(env.ns.L.FULLPLAYER_SEARCH_LOST ~= "FULLPLAYER_SEARCH_LOST", true)
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(Count(env, "Search.Submit"), 1, "no second command")
end)

test("a set that went idle while the asked set was awaited is a problem and is not asked again", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    env.state.search = { query = "band", rev = 0, status = "idle", total = 0, rows = {}, depth = 0 }
    env.pages:Advance()
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_SEARCH_LOST)
    env.pages:Advance()
    assertEqual(Count(env, "Search.Submit"), 1)
end)

test("a notice that was already counted before the command does not end the wait", function()
    local env = Env()
    env.state.searchNotice = 3
    env.pages:Open({ kind = "search", query = "band" })
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(env.pages:Problem(), nil)
end)

-- ---- refusals leave things as they were ---------------------------------------------

test("a refused Back from an album on an artist page leaves the history and the open list as they were", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    env.pages:Open({ kind = "searchList", query = "band", artist = "Band", artistItem = 1, item = 2,
        name = "Record", sub = "Band", kindRow = P.ROW_ALBUM })
    SetLoaded(env, "band", 1, "Band", ArtistRows(), 11)
    env.pages:Advance()
    local open = env.state.search.open
    assertEqual(open ~= nil and open.item, 2)
    local current = env.pages:Current()
    env.refuseBack = true
    local ok, reason = env.pages:Back()
    assertEqual(ok, false)
    assertEqual(reason, "link busy")
    assertEqual(env.pages:Current(), current)
    assertEqual(env.state.search.open, open, "the open list is back")
    assertEqual(env.state.search.depth, 1)
    assertEqual(env.pages:Problem(), nil)
    assertEqual(env.pages.nav:CanForward(), false)
    env.refuseBack = false
    assertEqual(env.pages:Back(), true)
    assertEqual(env.pages:Current().kind, "search")
    assertEqual(env.state.search.depth, 0)
end)

test("a refused Forward leaves the history and the models as they were", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    SetLoaded(env, "band", 1, "Band", ArtistRows(), 10)
    env.pages:Advance()
    env.pages:Back()
    SetLoaded(env, "band", 0, nil, ArtistRows(), 12)
    env.pages:Advance()
    env.refuseArtist = true
    local current = env.pages:Current()
    local ok, reason = env.pages:Forward()
    assertEqual(ok, false)
    assertEqual(reason, "link busy")
    assertEqual(env.pages:Current(), current)
    assertEqual(env.pages.nav:CanForward(), true)
    assertEqual(env.state.search.depth, 0)
    env.refuseArtist = false
    assertEqual(env.pages:Forward(), true)
    assertEqual(env.pages:Current().kind, "artist")
end)

test("a refused page keeps the problem of the page that stays", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 7, name = "Nobody" })
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    local problem = env.pages:Problem()
    assertEqual(type(problem), "string")
    env.refuseSubmit = true
    assertEqual(env.pages:Open({ kind = "search", query = "other" }), false)
    assertEqual(env.pages:Problem(), problem)
end)

test("a step that has sent nothing yet looks again and sends its own query once after someone else searched", function()
    local env = Env()
    -- A set of the page's query is held, loading; the step waits without sending.
    env.state.search = { query = "band", rev = 0, status = "loading", total = 0, rows = {}, depth = 0 }
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    assertEqual(Count(env, "Search.Submit"), 0)
    -- Someone else searches for another query before the step moved on.
    -- (the models notify synchronously, so the step runs from inside that call)
    env.api.Link.Search.Submit("elsewhere")
    assertEqual(Count(env, "Search.Submit"), 2, "the other caller's and the page's own query, once")
    assertEqual(env.lastArgs[1], "band")
    env.pages:Advance()
    assertEqual(Count(env, "Search.Submit"), 2)
end)

test("a step whose command went out is not repeated when someone else changes the query", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    assertEqual(Count(env, "Search.Submit"), 1)
    env.api.Link.Search.Submit("elsewhere")
    env.pages:Advance()
    assertEqual(Count(env, "Search.Submit"), 2, "only the other caller's")
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_GONE)
end)

test("a refusal found while a step advances shows as a localized problem", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    env.refuseArtist = true
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_SEARCH_LOST)
end)

-- ---- a search page whose set is gone ------------------------------------------------

test("a search page whose held set is idle or failed asks for its query once", function()
    for _, status in ipairs({ "idle", "failed" }) do
        local env = Env()
        env.pages:Open({ kind = "search", query = "band" })
        SetLoaded(env, "band", 0, nil, ArtistRows())
        env.pages:Advance()
        env.pages:Open({ kind = "list", item = 0 })
        env.state.search = { query = "band", rev = 0, status = status, total = 0, rows = {}, depth = 0 }
        assertEqual(env.pages:Back(), true)
        assertEqual(Count(env, "Search.Submit"), 2, status)
        env.pages:Advance()
        assertEqual(Count(env, "Search.Submit"), 2, status .. " once only")
    end
end)

test("a held set that is still on its way is not asked for again", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Back()
    assertEqual(Count(env, "Search.Submit"), 1)
end)

-- ---- queries ------------------------------------------------------------------------

test("a long query is clipped like the model clips it and then matches the held set", function()
    local env = Env()
    local long = ("abcdefghij"):rep(7)
    env.pages:Open({ kind = "search", query = long })
    assertEqual(#env.lastArgs[1], 58)
    assertEqual(env.pages:Current().query, env.lastArgs[1])
    SetLoaded(env, env.lastArgs[1], 0, nil, ArtistRows())
    env.pages:Advance()
    env.pages:Open({ kind = "search", query = "   " .. long })
    assertEqual(Count(env, "Search.Submit"), 1, "the same page")
    assertEqual(env.pages.nav:CanBack(), false)
end)

test("an empty query is refused without a command", function()
    local env = Env()
    local ok = env.pages:Open({ kind = "search", query = "  " })
    assertEqual(ok, false)
    assertEqual(Count(env, "Search.Submit"), 0)
end)

test("typed is forwarded to the submit", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "ban" }, { typed = true })
    assertEqual(env.typed, true)
    assertEqual(env.lastArgs[2], false)
    assertEqual(env.lastArgs[3], true)
    local other = Env()
    other.pages:Open({ kind = "search", query = "ban" })
    assertEqual(other.typed, false)
end)

test("replace keeps Back pointing at the page before the first search", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Open({ kind = "search", query = "b" })
    env.pages:Open({ kind = "search", query = "ba" }, { replace = true })
    env.pages:Open({ kind = "search", query = "ban" }, { replace = true })
    assertEqual(env.pages:Current().query, "ban")
    assertEqual(env.pages:Back(), true)
    assertEqual(env.pages:Current().kind, "list")
    assertEqual(env.pages.nav:CanBack(), false)
    local plain = Env()
    plain.pages:Open({ kind = "list", item = 0 })
    plain.pages:Open({ kind = "search", query = "b" })
    plain.pages:Open({ kind = "search", query = "ba" })
    plain.pages:Back()
    assertEqual(plain.pages:Current().query, "b")
end)

test("replace only replaces a search page", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Open({ kind = "search", query = "b" }, { replace = true })
    assertEqual(env.pages.nav:CanBack(), true)
end)

test("the library page closes a list only when one is open", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "a" })
    env.pages:Open({ kind = "library" })
    assertEqual(Count(env, "Library.Back"), 0)
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Open({ kind = "library" })
    assertEqual(Count(env, "Library.Back"), 1)
end)

test("a refused Open puts the pending step of the page that stays back", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    local pending = env.pages.pending
    assertEqual(pending ~= nil, true, "a step is waiting for the set")
    env.refuseSubmit = true
    assertEqual(env.pages:Open({ kind = "search", query = "other" }), false)
    assertEqual(env.pages.pending, pending, "the very same step")
    env.refuseSubmit = false
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(Count(env, "Search.OpenArtist"), 1, "and it still finishes")
end)

-- ---- waiting for the index, not giving up early -------------------------------------

test("a list step waiting for a row asks the library for the rows up to it, and stops asking when it ends", function()
    local env = Env()
    env.state.library = { rev = 5, total = 300, rows = env.state.library.rows }
    assertEqual(env.pages:Open({ kind = "list", item = 100, name = "Far", sub = "s", kindRow = P.ROW_PLAYLIST }), true)
    assertEqual(env.wanted, 101)
    assertEqual(Count(env, "Library.Open"), 0)
    local rows = {}
    for i = 1, 150 do rows[i] = { kind = P.ROW_PLAYLIST, name = "L" .. i, sub = "s", count = 1 } end
    rows[101] = { kind = P.ROW_PLAYLIST, name = "Far", sub = "s", count = 2 }
    env.state.library = { rev = 5, total = 300, rows = rows }
    env.pages:Advance()
    assertEqual(Count(env, "Library.Open"), 1)
    assertEqual(env.wanted, nil, "cleared when the step is done")
end)

test("the wanted index row is cleared when the step is gone, replaced or refused", function()
    local env = Env()
    env.state.library = { rev = 5, total = 300, rows = env.state.library.rows }
    env.pages:Open({ kind = "list", item = 100, name = "Far", sub = "s", kindRow = P.ROW_PLAYLIST })
    assertEqual(env.wanted, 101)
    env.pages:Open({ kind = "library" })
    assertEqual(env.wanted, nil, "replaced by a navigation")
    env.pages:Open({ kind = "list", item = 100, name = "Far", sub = "s", kindRow = P.ROW_PLAYLIST })
    assertEqual(env.wanted, 101)
    env.state.library = { rev = 5, total = 2, rows = env.state.library.rows }
    env.pages:Advance()
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_LIST_GONE)
    assertEqual(env.wanted, nil, "gone")
end)

test("a list step does nothing about the wanted row when the main addon has no such function", function()
    local env = Env()
    env.api.Link.Library.WantIndexThrough = nil
    env.state.library = { rev = 5, total = 300, rows = env.state.library.rows }
    assertEqual(env.pages:Open({ kind = "list", item = 100, name = "Far", sub = "s", kindRow = P.ROW_PLAYLIST }), true)
    assertEqual(env.pages:Problem(), nil)
end)

test("a list is not gone while the library has no revision yet", function()
    local env = Env()
    TwoLists(env)
    env.state.libraryRev = 0
    env.state.library = nil
    assertEqual(env.pages:Back(), true)
    assertEqual(env.pages:Problem(), nil)
    assertEqual(Count(env, "Library.Open"), 2, "nothing sent")
    env.pages:Advance()
    assertEqual(env.pages:Problem(), nil)
end)

test("a list is not gone while the held index is of another revision", function()
    local env = Env()
    TwoLists(env)
    local lib = env.state.library
    env.state.libraryRev = 6
    env.state.library = { rev = 5, total = 2, rows = { lib.rows[2], lib.rows[3] } }
    local opens = Count(env, "Library.Open")
    assertEqual(env.pages:Back(), true)
    assertEqual(env.pages:Problem(), nil)
    assertEqual(Count(env, "Library.Open"), opens)
    env.state.library = { rev = 6, total = 3, rows = lib.rows }
    env.pages:Advance()
    assertEqual(Count(env, "Library.Open"), opens + 1)
    assertEqual(env.pages:Problem(), nil)
end)

test("twin lists that cannot be told apart are gone, not guessed", function()
    local env = Env()
    env.state.library = { rev = 5, total = 3, rows = {
        { kind = P.ROW_PLAYLIST, name = "Same", sub = "me", count = 4 },
        { kind = P.ROW_ALBUM, name = "Other", sub = "x", count = 1 },
        { kind = P.ROW_PLAYLIST, name = "Same", sub = "me", count = 4 },
    } }
    env.pages:Open({ kind = "list", item = 0 })
    env.pages:Open({ kind = "list", item = 1 })
    env.state.library = { rev = 5, total = 3, rows = {
        { kind = P.ROW_ALBUM, name = "Other", sub = "x", count = 1 },
        { kind = P.ROW_PLAYLIST, name = "Same", sub = "me", count = 4 },
        { kind = P.ROW_PLAYLIST, name = "Same", sub = "me", count = 4 },
    } }
    local opens = Count(env, "Library.Open")
    env.pages:Back()
    assertEqual(Count(env, "Library.Open"), opens)
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_LIST_GONE)
end)

-- ---- Held never shows another page's rows -------------------------------------------

test("Held is nil when the snapshot under the key is another list's", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    Loaded(env, 0)
    env.pages:Remember()
    -- The index changed: item 0 is another list now, and the address follows Mix C to row 2.
    env.state.libraryRev = 6
    env.state.library = { rev = 6, total = 3, rows = { env.state.library.rows[3], env.state.library.rows[2],
        env.state.library.rows[1] } }
    env.state.openList = nil
    env.pages.nav:Replace({ kind = "list", item = 0, name = "Mix C", sub = "x", kindRow = P.ROW_PLAYLIST })
    assertEqual(env.pages:Held(), nil, "the snapshot is Mix A's")
    env.pages.nav:Replace({ kind = "list", item = 0, name = "Mix A", sub = "by me", kindRow = P.ROW_PLAYLIST })
    assertEqual(env.pages:Held() ~= nil, true, "the same list is still shown")
end)

test("Held checks the query and depth of a search page and the title of an artist page", function()
    local env = Env()
    local snap = SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Open({ kind = "search", query = "band" })
    env.pages:Remember()
    local key = env.ns.Nav.Key({ kind = "search", query = "band" })
    env.pages.cache:Put(key, 9, { query = "other", depth = 0, rev = 9, rows = ArtistRows(), status = "ok",
        total = 3 }, 3)
    env.state.search = nil
    assertEqual(env.pages:Held(), nil, "another query")
    env.pages.cache:Put(key, 9, snap, 3)
    assertEqual(env.pages:Held(), snap)
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    local akey = env.ns.Nav.Key({ kind = "artist", query = "band", item = 1 })
    env.pages.cache:Put(akey, 9, { query = "band", depth = 1, title = "Someone", rows = ArtistRows(), rev = 9 }, 3)
    assertEqual(env.pages:Held(), nil, "another artist")
end)

test("Held for a search-opened list checks the list's name", function()
    local env = Env()
    SetLoaded(env, "band", 0, nil, ArtistRows())
    env.pages:Open({ kind = "searchList", query = "band", item = 2, name = "Record" })
    local key = env.ns.Nav.Key({ kind = "searchList", query = "band", item = 2 })
    env.state.search.open = nil
    env.pages.cache:Put(key, 9, { item = 2, name = "Not it", rows = { {} }, total = 1, status = "ok" }, 1)
    assertEqual(env.pages:Held(), nil)
    env.pages.cache:Put(key, 9, { item = 2, name = "Record", rows = { {} }, total = 1, status = "ok" }, 1)
    assertEqual(env.pages:Held() ~= nil, true)
end)

-- ---- a list that moved while shown --------------------------------------------------

test("a list shown that moved in the index is re-bound, and Remember stores it under the new key", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    local open = Loaded(env, 0)
    env.pages:Remember()
    local old = env.pages:Current()
    -- The model found the list again at row 2 of a new index.
    open.item = 2
    env.pages:Advance()
    local a = env.pages:Current()
    assertEqual(a.item, 2)
    assertEqual(a.name, "Mix A")
    assertEqual(env.pages.nav.keys[env.pages.nav.pos], env.ns.Nav.Key({ kind = "list", item = 2 }))
    env.pages:Remember()
    assertEqual(env.pages.cache:Peek(env.ns.Nav.Key({ kind = "list", item = 2 })), open)
    assertEqual(old.item, 0, "the old address table is untouched")
end)

test("Advance with nothing moved neither re-binds nor allocates an address", function()
    local env = Env()
    env.pages:Open({ kind = "list", item = 0 })
    Loaded(env, 0)
    local a = env.pages:Current()
    env.pages:Advance()
    assertEqual(env.pages:Current(), a, "the same table")
    env.state.openList = nil
    env.pages:Advance()
    assertEqual(env.pages:Current(), a)
end)

-- ---- a lost search is told whatever the fallback set is -----------------------------

test("a lost search is SEARCH_LOST even when the fallback set has another query", function()
    local env = Env()
    env.pages:Open({ kind = "search", query = "band" })
    env.state.searchNotice = 1
    SetLoaded(env, "older", 0, nil, ArtistRows())
    env.pages:Advance()
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_SEARCH_LOST)
end)

test("a lost artist query is SEARCH_LOST even when the fallback set is deeper", function()
    local env = Env()
    env.pages:Open({ kind = "artist", query = "band", item = 1, name = "Band" })
    env.state.searchNotice = 1
    SetLoaded(env, "older", 1, "X", ArtistRows())
    env.pages:Advance()
    assertEqual(env.pages:Problem(), env.ns.L.FULLPLAYER_SEARCH_LOST)
end)
