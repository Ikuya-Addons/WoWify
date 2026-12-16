-- Locales/enUS.lua -- the full player's string catalog. ns.L[key] always returns a
-- string: a key without a translation reads as the key itself. Section headings
-- of search and artist pages are the main addon's (WOWIFY_SEARCH_*), not repeated here.

local _, ns = ...

local L = setmetatable({}, {
    __index = function(_, key)
        return key
    end,
})

-- Logic/Rows.lua and Logic/Pages.lua
L.FULLPLAYER_YOUR_LIBRARY = "Your Library"
L.FULLPLAYER_FILTER_PLAYLISTS = "Playlists"
L.FULLPLAYER_FILTER_ALBUMS = "Albums"
L.FULLPLAYER_LOADING = "Loading..."
L.FULLPLAYER_FAILED = "Spotify did not answer, try again"
L.FULLPLAYER_EMPTY_LIST = "Nothing in this list"
L.FULLPLAYER_EMPTY_LIBRARY = "Your library is empty"
L.FULLPLAYER_EMPTY_SEARCH = "Nothing found for %s"
L.FULLPLAYER_GONE = "This page is no longer there"

ns.L = L
