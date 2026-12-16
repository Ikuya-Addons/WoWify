-- Locales/enUS.lua -- the full player's string catalog. ns.L[key] always returns a
-- string: a key without a translation reads as the key itself. Section headings
-- of search and artist pages are the main addon's (WOWIFY_SEARCH_*), not repeated here.

local _, ns = ...

local L = setmetatable({}, {
    __index = function(_, key)
        return key
    end,
})

-- Logic/Pages.lua. Words the main addon already has (Playlists, Albums, the empty
-- search text) are read from its string table, not repeated here.
L.FULLPLAYER_YOUR_LIBRARY = "Your Library"
L.FULLPLAYER_FAILED = "Spotify did not answer, try again"
L.FULLPLAYER_GONE = "This page is no longer there"
L.FULLPLAYER_LIST_GONE = "This list is no longer in your library"
L.FULLPLAYER_SEARCH_LOST = "Search did not answer"

-- Core.lua.
L.FULLPLAYER_VERSION_MISMATCH = "WoWify and WoWify - Full Player are different versions. Update both."

-- UI/Window.lua.
L.FULLPLAYER_REFUSED = "WoWify: that page cannot be opened right now."

-- UI/TopBar.lua.
L.FULLPLAYER_BACK = "Back"
L.FULLPLAYER_FORWARD = "Forward"
L.FULLPLAYER_HOME = "Home"
L.FULLPLAYER_NO_BACK = "There is no earlier page"
L.FULLPLAYER_NO_FORWARD = "There is no later page"
L.FULLPLAYER_CLOSE = "Close"
L.FULLPLAYER_SEARCH_PLACEHOLDER = "Search"
L.FULLPLAYER_SEARCH_CLEAR = "Clear"

-- UI/Sidebar.lua.
L.FULLPLAYER_SIDEBAR_LOADING = "Loading..."
L.FULLPLAYER_SIDEBAR_EMPTY = "Your library is empty"

-- UI/BottomBar.lua. The volume's Mute and Unmute and the reasons are the main addon's.
L.FULLPLAYER_BAR_SHUFFLE = "Shuffle"
L.FULLPLAYER_BAR_PREVIOUS = "Previous"
L.FULLPLAYER_BAR_PLAY = "Play"
L.FULLPLAYER_BAR_PAUSE = "Pause"
L.FULLPLAYER_BAR_NEXT = "Next"
L.FULLPLAYER_BAR_REPEAT = "Repeat"
L.FULLPLAYER_BAR_REPEAT_ONE = "Repeat one"
L.FULLPLAYER_BAR_LIKE = "Like"
L.FULLPLAYER_BAR_UNLIKE = "Remove like"
L.FULLPLAYER_PANEL_NOW = "Now playing"
L.FULLPLAYER_PANEL_QUEUE = "Queue"
L.FULLPLAYER_PANEL_LYRICS = "Lyrics"
L.FULLPLAYER_PANEL_NO_ROOM = "Make the window wider to show this"

-- UI/Panel/Now.lua.
L.FULLPLAYER_NOTHING_PLAYING = "Nothing playing"
L.FULLPLAYER_PANEL_NEXT = "Next in queue"

-- UI/Panel/Queue.lua.
L.FULLPLAYER_PANEL_NOW_HEADING = "Now playing"
L.FULLPLAYER_PANEL_NEXT_UP = "Next up"

-- UI/Page.lua.
L.FULLPLAYER_PAGE_LOADING = "Loading..."
L.FULLPLAYER_PAGE_EMPTY_LIBRARY = "Your library is empty"
L.FULLPLAYER_PAGE_EMPTY_LIST = "Nothing here"
L.FULLPLAYER_TRY_AGAIN = "Try again"

-- UI/Pages/List.lua.
L.FULLPLAYER_COL_NUMBER = "#"
L.FULLPLAYER_COL_TITLE = "Title"
L.FULLPLAYER_COL_LENGTH = "Length"


-- UI/Notice.lua.
L.FULLPLAYER_NOTICE_SLOTS = "WoWify's link is running low for this game session. Restarting the game frees it."
L.FULLPLAYER_NOTICE_COVERS = "Cover pictures are running low. Type /reload to free them."
L.FULLPLAYER_NOTICE_DISMISS = "Dismiss"

-- Logic/Timing.lua and the /wowifyfull timing command.
L.FULLPLAYER_TIMING_MS = "%.0f ms"
L.FULLPLAYER_TIMING_ROWS = "(%d rows)"
L.FULLPLAYER_TIMING_CACHED = "(cached)"
L.FULLPLAYER_TIMING_BIND = "bind %s: %d rows, mean %.2f ms, max %.1f ms"
L.FULLPLAYER_TIMING_NONE = "No timing records yet. Open or move around the window first."
L.FULLPLAYER_TIMING_SYSTEM = "frame rate %.0f, memory %.0f KB"
L.FULLPLAYER_TIMING_FPS = "frame rate %.0f"
L.FULLPLAYER_TIMING_MEMORY = "memory %.0f KB"
L.FULLPLAYER_TIMING_ON = "Timing is on. Open or move around the window, then type /wowifyfull timing."
L.FULLPLAYER_TIMING_OFF = "Timing is off."
L.FULLPLAYER_TIMING_RESET = "Timing records cleared."
L.FULLPLAYER_TIMING_USAGE = "Usage: /wowifyfull timing [on|off|reset]"

ns.L = L
