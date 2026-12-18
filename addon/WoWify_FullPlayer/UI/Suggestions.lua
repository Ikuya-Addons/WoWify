local _, ns = ...

-- UI/Suggestions.lua -- what the top bar's suggestion list shows and what a line does.
-- The list itself is the main addon's dropdown (WoWify.Suggest); this file is the
-- Full Player's side of it: the lines (the main addon's own builder, fed from the
-- published state, never a second request: the Spotify lines are the results of the
-- search the bar already runs) and the plan for a picked line, which goes through the
-- window exactly as the sidebar and the search page do. Everything is pure given its
-- arguments except Run, which calls the window and the published search.
--
-- `api` is the published table (ns.api): State, Link, GetDB, Browser, L.

local Suggestions = {}
ns.Suggestions = Suggestions

-- Suggestions.Wants(api, typed) -> whether the bar's own search for `typed` is yet to
-- come or still loading (the main addon's Link.Suggest.Wanted, as the small window).
function Suggestions.Wants(api, typed)
    local state = api.State.Get()
    local Link = api.Link
    return Link.Suggest.Wanted(Link.Search.Live(state), typed, Link.Search.AsYouTypeOn(api.GetDB()), state.canSearch)
end

-- Suggestions.Lines(api, typed, gaveUp) -> lines. None without a Spotify connection
-- that can search.
function Suggestions.Lines(api, typed, gaveUp)
    local state = api.State.Get()
    if state.canSearch ~= true then return {} end
    local Link = api.Link
    local wanted = Suggestions.Wants(api, typed)
    local library = state.library
    return Link.Suggest.Build({
        typed = typed,
        recents = Link.Recents.Get(),
        libraryRows = library and library.rows or nil,
        spotify = Link.Suggest.SpotifyInput(Link.Search.Live(state), typed, wanted, gaveUp, nil),
    })
end

-- Suggestions.Plan(line, search, protocol) -> plan | nil. `search` is the state's search
-- model (its query names the page a tile opens from).
function Suggestions.Plan(line, search, protocol)
    if type(line) ~= "table" then return nil end
    if line.type == "recent" then
        return { run = "search", text = line.text }
    elseif line.type == "library" then
        return { run = "go", address = { kind = "list", item = line.item } }
    elseif line.type == "spotify" then
        if line.kind == protocol.ROW_SONG then
            return { run = "play", item = line.item }
        end
        local query = type(search) == "table" and search.query or nil
        local tile = { kind = line.kind, item = line.item, name = line.name, sub = line.sub, art = line.art,
            cell = line.cell }
        return { run = "go", poke = true,
            address = ns.PageSearch.TileAddress(tile, { kind = "search", query = query }, protocol) }
    end
    return nil
end

local function Say(text)
    if ns.Notice and ns.Notice.Say then ns.Notice.Say(text) end
end

-- Suggestions.Run(plan, api): does what the plan says.
function Suggestions.Run(plan, api)
    if type(plan) ~= "table" then return end
    local Link = api.Link
    if plan.run == "search" then
        local ok = ns.Window.Go({ kind = "search", query = plan.text }, { typed = false })
        if Link.Recents.ShouldRecord(api.State.Get().canSearch, ok, false) then
            Link.Recents.Record(plan.text)
        end
    elseif plan.run == "go" then
        ns.Window.Go(plan.address)
        if plan.poke and Link.Session and Link.Session.Poke then
            Link.Session.Poke() -- ask for the songs now, not on the link's next tick
        end
    elseif plan.run == "play" then
        local blocked = api.Browser.PlayBlocked()
        if blocked then
            Say(api.Browser.BlockedNotice(blocked))
            return
        end
        local ok, why = Link.Search.Play(plan.item, nil, Link.Protocol.SEARCH_ACT_PLAY)
        if not ok and not (why ~= nil and why == Link.Search.STALE) and api.L then
            Say(api.L.WOWIFY_SEARCH_SEND_FAILED)
        end
    end
end
