-- Locales/enUS.lua -- the enUS string catalog and the fallback behaviour
-- every later locale file relies on: ns.L[key] always returns a string,
-- never nil, so a translation that hasn't been added yet degrades to the
-- key itself (readable English-ish text) instead of crashing a caller
-- that assumes L[key] is always present.
--
-- enUS is the base: it must define every key the addon ever displays.
-- Later locale files (Locales/<locale>.lua) load after this one and only
-- override the keys they have translations for, leaving everything else
-- on the enUS fallback via this same metatable.
--
-- State.lua and Fixture.lua are pure logic with no UI, so they need no
-- keys. UI files add theirs below -- CLAUDE.md: "All user-visible text goes
-- through ns.L[...] with a complete enUS fallback," which applies even to
-- the handful of short strings a themed widget primitive owns outright
-- (a close button's tooltip, a placeholder label), not just to future
-- player/settings copy.

local _, ns = ...

local L = setmetatable({}, {
    __index = function(_, key)
        return key
    end,
})

-- UI/Widgets.lua
L.WOWIFY_UI_CLOSE_GLYPH = "X" -- ASCII, not "\xc3\x97" (U+00D7) -- guaranteed glyph
L.WOWIFY_UI_BACK_GLYPH = "<" -- ASCII, a back arrow every font has
-- coverage on every locale's fallback font (see UI/Themes.lua's own
-- ResolveFontFace comment on why this addon never assumes a Latin-only font).
L.WOWIFY_UI_CLOSE = "Close"
L.WOWIFY_UI_NO_ART = "No album art"
L.WOWIFY_UI_UNKNOWN_DURATION = "Unknown length"

-- UI/Player.lua
L.WOWIFY_UI_NOW_PLAYING = "Now playing" -- static header title, every layout/connection state.
L.WOWIFY_UI_NOT_CONNECTED = "Not connected" -- title-row text while ns.State.Get().connected is false.
L.WOWIFY_UI_NOT_CONNECTED_HINT = "Type /wowify demo to try it." -- artist-row text in the same state.
L.WOWIFY_UI_UNKNOWN_TRACK = "Unknown track" -- connected, but the source reported no title.
L.WOWIFY_UI_TIME_PLACEHOLDER = "--:--" -- elapsed/total labels when there is no position/duration yet.
L.WOWIFY_UI_VOLUME_LABEL = "Vol" -- the volume row's own static leading label.
L.WOWIFY_UI_VOLUME_PLACEHOLDER = "--" -- volume percent label while the volume control is disabled.

-- Disabled-control tooltip reasons (ns.Player.ComputeControlState).
L.WOWIFY_UI_REASON_NOT_CONNECTED = "Not connected to a source yet."
-- Title-row text, and every control's reason, while a just-opened player waits for its first answer.
L.WOWIFY_UI_LOADING = "Loading..."
L.WOWIFY_UI_REASON_NO_NEXT = "This source doesn't support skipping forward."
L.WOWIFY_UI_REASON_NO_PREV = "This source doesn't support skipping back."
L.WOWIFY_UI_REASON_NO_SEEK = "This source doesn't support seeking."
L.WOWIFY_UI_REASON_NO_SHUFFLE = "This source doesn't support shuffle."
L.WOWIFY_UI_REASON_NO_REPEAT = "This source doesn't support repeat."
L.WOWIFY_UI_REASON_NO_LIKE = "Connect Spotify in the companion app to like tracks"
L.WOWIFY_UI_REASON_TOGETHER_LOCKED = "Listening with %s"
L.WOWIFY_UI_REASON_NO_VOLUME = "Volume needs a Spotify connection"
L.WOWIFY_UI_REASON_NO_QUEUE_EDIT = "Queue editing needs the Spotify extension"

-- The volume label is a button: mute and restore.
L.WOWIFY_UI_MUTE = "Mute"
L.WOWIFY_UI_UNMUTE = "Unmute"

-- The Queue tab's right-click menu on a song.
L.WOWIFY_QUEUE_PLAY_NOW = "Play now"
L.WOWIFY_QUEUE_PLAY_NEXT = "Play next"
L.WOWIFY_QUEUE_MOVE_UP = "Move up"
L.WOWIFY_QUEUE_MOVE_DOWN = "Move down"
L.WOWIFY_QUEUE_REMOVE = "Remove"
L.WOWIFY_QUEUE_CLEAR = "Clear queue"
L.WOWIFY_QUEUE_CHANGED = "The queue changed, try again"
L.WOWIFY_QUEUE_UNCHANGED = "Spotify did not change the queue"

-- Key bindings (the game's Key Bindings window).
L.WOWIFY_BINDING_HEADER = "WoWify"
L.WOWIFY_BINDING_VOLUME_UP = "Volume up"
L.WOWIFY_BINDING_VOLUME_DOWN = "Volume down"
L.WOWIFY_BINDING_FULLPLAYER_TOGGLE = "Open or close the Full Player"

-- UI/Tabs.lua / UI/Player.lua's expanded-layout tab specs. Order matches the
-- tab strip (Lyrics, Playlists, Search, Queue, Together).
L.WOWIFY_TAB_LYRICS = "Lyrics"
L.WOWIFY_TAB_PLAYLISTS = "Playlists"
L.WOWIFY_TAB_SEARCH = "Search"
L.WOWIFY_TAB_QUEUE = "Queue"
L.WOWIFY_TAB_TOGETHER = "Together"

-- UI/Panes/List.lua -- generic emptyText default; Player.lua's Playlists/Queue tabs pass
-- their own more specific strings below instead.
L.WOWIFY_PANE_LIST_EMPTY_DEFAULT = "Nothing here yet."

-- UI/Player.lua's concrete tab panes.
L.WOWIFY_PANE_PLAYLISTS_EMPTY = "No playlists yet. Connect a source to see yours here."
L.WOWIFY_PANE_PLAYLISTS_NO_SOURCE = "Connect Spotify in the companion app to see your playlists"
L.WOWIFY_PANE_PLAYLISTS_LIST_EMPTY = "No songs in this list."
L.WOWIFY_PANE_PLAYLISTS_RECENT = "Recently played"
L.WOWIFY_PANE_PLAYLISTS_PLAYLISTS = "Playlists"
L.WOWIFY_PANE_PLAYLISTS_ALBUMS = "Albums"
L.WOWIFY_PANE_PLAYLISTS_LOADING = "Loading..."
L.WOWIFY_PANE_PLAYLISTS_FAILED = "Could not load this list."
-- What an opened list is, at the start of the line under its name.
L.WOWIFY_PANE_PLAYLISTS_KIND_PLAYLIST = "Playlist"
L.WOWIFY_PANE_PLAYLISTS_KIND_ALBUM = "Album"
L.WOWIFY_PANE_PLAYLISTS_KIND_COMPILATION = "Compilation"
L.WOWIFY_PANE_PLAYLISTS_BACK_TIP = "Back to your library"
L.WOWIFY_PANE_PLAYLISTS_PLAY_TIP = "Play this list from the top"
L.WOWIFY_PANE_QUEUE_EMPTY = "Nothing queued"
L.WOWIFY_PANE_QUEUE_LOADING = "Loading the queue..."
L.WOWIFY_PANE_QUEUE_NO_SOURCE = "Connect Spotify in the companion app to see the queue"
L.WOWIFY_PANE_LIST_TRACK_COUNT = "%d songs" -- playlist row's right-hand column, %d = trackCount
-- other than exactly 1 (a bare "%d songs" read as "1 songs" for a single-track list).
L.WOWIFY_PANE_LIST_TRACK_COUNT_ONE = "%d song"

-- UI/Panes/Lyrics.lua
L.WOWIFY_PANE_LYRICS_EMPTY = "No lyrics available for this track."
-- Shown instead of the above whenever Settings.lua's "Enable
-- lyrics" checkbox is off, even for a track that otherwise has real lines.
L.WOWIFY_PANE_LYRICS_DISABLED = "Lyrics are turned off. Enable them in Settings -> Lyrics."
-- Shown while the lines of the playing song are being fetched.
L.WOWIFY_PANE_LYRICS_LOADING = "Loading lyrics..."
-- Shown in the slot of the current line when that line is a pause.
L.WOWIFY_PANE_LYRICS_PAUSE = "..."
-- The button that returns scrolled lyrics to the line being sung.
L.WOWIFY_PANE_LYRICS_FOLLOW_GLYPH = "^" -- ASCII, an up arrow every font has
L.WOWIFY_PANE_LYRICS_FOLLOW_TIP = "Back to the current line"

-- Core.lua slash-command feedback.
L.WOWIFY_CMD_USAGE = "WoWify commands: /wowify (toggle), /wowify demo, "
    .. "/wowify layout <compact|standard|expanded>, /wowify lock, /wowify companion"
L.WOWIFY_CMD_DEMO_STARTED = "WoWify demo started. Type \"/wowify demo\" again to stop it."
L.WOWIFY_CMD_DEMO_STOPPED = "WoWify demo stopped."
L.WOWIFY_CMD_LAYOUT_USAGE = "Usage: /wowify layout compact|standard|expanded"
L.WOWIFY_CMD_LOCKED = "WoWify player locked."
L.WOWIFY_CMD_UNLOCKED = "WoWify player unlocked."

-- Link/Timing.lua: the measuring build's readout (/wowify timing).
L.WOWIFY_TIMING_ON = "WoWify timing is on. Use the player as usual, then type /wowify timing."
L.WOWIFY_TIMING_OFF = "WoWify timing is off."
L.WOWIFY_TIMING_CLEARED = "WoWify timing runs cleared."
L.WOWIFY_TIMING_USAGE = "Usage: /wowify timing [on|off|clear]"
L.WOWIFY_TIMING_STATUS_ON = "WoWify timing is on: %d runs stored."
L.WOWIFY_TIMING_STATUS_OFF = "WoWify timing is off: %d runs stored."
L.WOWIFY_TIMING_KIND = "%s: %d runs, %d finished, median total %d ms"

-- FullPlayerBridge.lua: the optional Full Player addon.
L.WOWIFY_FULLPLAYER_OPEN = "Open the Full Player"
L.WOWIFY_FULLPLAYER_LOAD_FAILED = "WoWify: the Full Player could not be loaded (%s)." -- %s = the reason
L.WOWIFY_FULLPLAYER_LOAD_FAILED_NOREASON = "WoWify: the Full Player could not be loaded."

-- Settings.lua / UI/QuickMenu.lua / Minimap.lua (chrome -- quick
-- menu, minimap/compartment entry, Blizzard settings panel).

-- Settings.lua: the panel shell.
L.WOWIFY_SETTINGS_UNAVAILABLE = "WoWify: the options panel isn't available on this client. Use /wowify instead."
L.WOWIFY_SETTINGS_CATEGORY = "WoWify"
L.WOWIFY_SETTINGS_THEME_SUBCATEGORY = "Theme"
L.WOWIFY_SETTINGS_IMPORT_EXPORT_SUBCATEGORY = "Import / Export"
L.WOWIFY_SETTINGS_LYRICS_SUBCATEGORY = "Lyrics"
L.WOWIFY_SETTINGS_ADVANCED_SUBCATEGORY = "Advanced"

-- Settings.lua: General section.
L.WOWIFY_SETTINGS_GENERAL_LAYOUT = "Layout"
L.WOWIFY_SETTINGS_GENERAL_LAYOUT_TOOLTIP = "Which player layout to use."
L.WOWIFY_SETTINGS_LAYOUT_COMPACT = "Compact"
L.WOWIFY_SETTINGS_LAYOUT_STANDARD = "Standard"
L.WOWIFY_SETTINGS_LAYOUT_EXPANDED = "Expanded"
L.WOWIFY_SETTINGS_GENERAL_LOCK = "Lock position"
L.WOWIFY_SETTINGS_GENERAL_LOCK_TOOLTIP = "Prevents the player from being dragged."
L.WOWIFY_SETTINGS_GENERAL_SCALE = "Scale"
L.WOWIFY_SETTINGS_GENERAL_SCALE_TOOLTIP = "Resizes the player window."
L.WOWIFY_SETTINGS_GENERAL_SHOW_DISCONNECTED = "Hide automatically when disconnected"
L.WOWIFY_SETTINGS_GENERAL_SHOW_DISCONNECTED_TOOLTIP = "When off, WoWify hides itself if it is "
    .. "open and the connection drops."
L.WOWIFY_SETTINGS_GENERAL_ALERT_NO_COMPANION = "Tell me at login when the companion is not running"
L.WOWIFY_SETTINGS_GENERAL_ALERT_NO_COMPANION_TOOLTIP = "Prints one chat line after logging in or "
    .. "reloading if the companion app has not connected."
L.WOWIFY_SETTINGS_GENERAL_COMPACT_SCROLL_TITLE = "Scroll long titles"
L.WOWIFY_SETTINGS_GENERAL_COMPACT_SCROLL_TITLE_TOOLTIP = "When on, a song title too long for the "
    .. "player scrolls so you can read all of it, in every layout. When off, it is cut short."
L.WOWIFY_SETTINGS_GENERAL_PRELOAD_PLAYLISTS = "Load playlists and the queue ahead of time"
L.WOWIFY_SETTINGS_GENERAL_PRELOAD_PLAYLISTS_TOOLTIP = "Fetches your playlist list and covers as soon as "
    .. "the player connects, so the Playlists window opens already filled, keeps the queue ready for the "
    .. "Queue tab, and fetches a list's songs when you rest the pointer on it. Turn off to load things only "
    .. "when you open them."
L.WOWIFY_SETTINGS_GENERAL_SEARCH_AS_TYPE = "Search as I type"
L.WOWIFY_SETTINGS_GENERAL_SEARCH_AS_TYPE_TOOLTIP = "When on (the default), the Search window and the Full Player "
    .. "search half a second after you stop typing, from two characters on, and show the results in the "
    .. "suggestions under the box. Enter always searches at once. Turn off to search only when you press Enter."
L.WOWIFY_SETTINGS_GENERAL_TOGETHER_INVITES = "Accept invites to listen along"
L.WOWIFY_SETTINGS_GENERAL_TOGETHER_INVITES_TOOLTIP = "When on, another WoWify player can invite you to "
    .. "listen to their music together, and you are asked first. Turn off to never see an invite."

-- Link/TogetherWire.lua: Listen Along, chat lines and /wowify commands.
L.WOWIFY_TOGETHER_LINE = "[WoWify] %s"
L.WOWIFY_TOGETHER_HOSTING = "You are hosting a listen along. Invite people with /wowify invite group, "
    .. "guild or a name."
L.WOWIFY_TOGETHER_LISTENING = "You are listening along with %s."
L.WOWIFY_TOGETHER_ENDED_HOST = "You ended the listen along."
L.WOWIFY_TOGETHER_END_LEFT = "You left the listen along."
L.WOWIFY_TOGETHER_END_ENDED = "%s ended the listen along."
L.WOWIFY_TOGETHER_END_REMOVED = "You were removed from the listen along."
L.WOWIFY_TOGETHER_END_FULL = "The listen along is full."
L.WOWIFY_TOGETHER_END_TIMEOUT = "Lost contact with %s. The listen along has ended for you."
L.WOWIFY_TOGETHER_CHAT = "%s: %s"
L.WOWIFY_TOGETHER_JOINED = "%s joined the listen along."
L.WOWIFY_TOGETHER_LEFT = "%s left the listen along."
L.WOWIFY_TOGETHER_WAITING = "Waiting to hear from %s..."
L.WOWIFY_TOGETHER_BACK = "Hearing from %s again."
L.WOWIFY_TOGETHER_UNAVAILABLE = "This song is not available for you. You join in again on the next song."
L.WOWIFY_TOGETHER_HOLDING = "Waiting for your Spotify to finish what it is playing."
L.WOWIFY_TOGETHER_PROMPT_TITLE = "Listen along"
L.WOWIFY_TOGETHER_PROMPT_TEXT = "%s invites you to listen along"
L.WOWIFY_TOGETHER_ACCEPT = "Accept"
L.WOWIFY_TOGETHER_ACCEPT_TIP = "Listen along with this player. Your music will follow theirs."
L.WOWIFY_TOGETHER_DECLINE = "Decline"
L.WOWIFY_TOGETHER_DECLINE_TIP = "Do not listen along."
L.WOWIFY_TOGETHER_USAGE = "Listen along: /wowify host, invite group|guild|<name>, end, leave, say <text>, "
    .. "control on|off, together, accept, decline"
L.WOWIFY_TOGETHER_NOT_RUNNING = "Listen along is not running."
L.WOWIFY_TOGETHER_INVITE_USAGE = "Usage: /wowify invite group|guild|<name>"
L.WOWIFY_TOGETHER_SAY_USAGE = "Usage: /wowify say <text>"
L.WOWIFY_TOGETHER_CONTROL_USAGE = "Usage: /wowify control on|off"
L.WOWIFY_TOGETHER_NOT_IN_GROUP = "You are not in a group."
L.WOWIFY_TOGETHER_NOT_IN_GUILD = "You are not in a guild."
L.WOWIFY_TOGETHER_INVITED_GROUP = "Invited your group."
L.WOWIFY_TOGETHER_INVITED_GUILD = "Invited your guild."
L.WOWIFY_TOGETHER_INVITED_PLAYER = "Invited %s."
L.WOWIFY_TOGETHER_INVITE_REFUSED = "The game did not send the invite (%s)."
-- The line an invited player's own chat frame gets (who, then the link).
L.WOWIFY_TOGETHER_INVITE_LINE = "%s invited you to listen together on WoWify! %s to join."
L.WOWIFY_TOGETHER_INVITE_LINK = "[Click here]"
L.WOWIFY_TOGETHER_CONTROL_ON = "Listeners can now control the music."
L.WOWIFY_TOGETHER_CONTROL_OFF = "Listeners can no longer control the music."
L.WOWIFY_TOGETHER_STATUS_IDLE = "You are not in a listen along."
L.WOWIFY_TOGETHER_STATUS_HOST = "You are hosting a listen along."
L.WOWIFY_TOGETHER_STATUS_CONTROL_ON = "Listeners can control the music."
L.WOWIFY_TOGETHER_STATUS_CONTROL_OFF = "Only the host controls the music."
L.WOWIFY_TOGETHER_STATUS_SONG = "Playing: %s - %s"
L.WOWIFY_TOGETHER_STATUS_PEOPLE = "People (%d): %s"
L.WOWIFY_TOGETHER_ROLE_HOST = "host"
L.WOWIFY_TOGETHER_ROLE_HELPER = "helper"
L.WOWIFY_TOGETHER_NO_SOUND = "sees only"
L.WOWIFY_TOGETHER_WHY_BUSY = "You are already in a listen along."
L.WOWIFY_TOGETHER_WHY_NOT_HOST = "Only the host can do that."
L.WOWIFY_TOGETHER_WHY_INVALID = "That is not valid."
L.WOWIFY_TOGETHER_WHY_UNKNOWN = "There is no such person in the listen along."
L.WOWIFY_TOGETHER_WHY_NO_INVITE = "There is no invite to answer."
L.WOWIFY_TOGETHER_WHY_NOT_LISTENING = "You are not listening along."
L.WOWIFY_TOGETHER_WHY_NOT_IN_SESSION = "You are not in a listen along."
L.WOWIFY_TOGETHER_WHY_EMPTY = "There is nothing to send."
L.WOWIFY_TOGETHER_WHY_NOT_ALLOWED = "You are not allowed to do that."
L.WOWIFY_TOGETHER_WHY_LOCKED = "The host has not let listeners control the music."
L.WOWIFY_TOGETHER_WHY_CANNOT_PLAY = "Your player cannot start a chosen song."
L.WOWIFY_TOGETHER_WHY_IGNORED = "That player is on your ignore list."
L.WOWIFY_TOGETHER_WHY_RATE = "You are sending too fast."
L.WOWIFY_TOGETHER_WHY_NOT_CONNECTED = "Your player is not connected."
L.WOWIFY_TOGETHER_END_UNREACHABLE = "Could not reach %s."
L.WOWIFY_TOGETHER_NOTE_ADDED = "%s added %s"
L.WOWIFY_TOGETHER_NOTE_PLAYED = "%s played %s"
L.WOWIFY_TOGETHER_YOU = "You"

-- UI/Together.lua: the Listen Along window.
L.WOWIFY_TOGETHER_WINDOW_TITLE = "Listen Along"
L.WOWIFY_TOGETHER_INTRO = "Play your music for your party, guild or a friend. They hear what you hear."
L.WOWIFY_TOGETHER_START = "Start a session"
L.WOWIFY_TOGETHER_START_TIP = "Become the host of a listen along. Then invite people."
L.WOWIFY_TOGETHER_INVITES_CHECK = "Let others invite me"
L.WOWIFY_TOGETHER_INVITES_TIP = "Show a prompt when someone invites you to listen along. Also in the settings."
L.WOWIFY_TOGETHER_GROUP = "Group"
L.WOWIFY_TOGETHER_GROUP_TIP = "Invite everyone in your group."
L.WOWIFY_TOGETHER_GUILD = "Guild"
L.WOWIFY_TOGETHER_GUILD_TIP = "Invite your guild."
L.WOWIFY_TOGETHER_NAME_HINT = "Player name"
L.WOWIFY_TOGETHER_INVITE = "Invite"
L.WOWIFY_TOGETHER_INVITE_TIP = "Invite the player whose name is in the box."
L.WOWIFY_TOGETHER_CONTROL_CHECK = "Listeners can control"
L.WOWIFY_TOGETHER_CONTROL_TIP = "Let the people listening pause, skip and add songs."
L.WOWIFY_TOGETHER_END = "End"
L.WOWIFY_TOGETHER_END_TIP = "End the session for everyone."
L.WOWIFY_TOGETHER_LEAVE = "Leave"
L.WOWIFY_TOGETHER_LEAVE_TIP = "Stop listening along."
L.WOWIFY_TOGETHER_LISTENING_WITH = "Listening with %s"
L.WOWIFY_TOGETHER_CONTROL_LINE_ON = "%s lets listeners control the music."
L.WOWIFY_TOGETHER_CONTROL_LINE_OFF = "Only %s controls the music."
L.WOWIFY_TOGETHER_PEOPLE = "People %d"
L.WOWIFY_TOGETHER_PEOPLE_EMPTY = "Nobody here yet."
L.WOWIFY_TOGETHER_UP_NEXT = "Up next"
L.WOWIFY_TOGETHER_UP_NEXT_EMPTY = "Nothing queued."
L.WOWIFY_TOGETHER_ADD = "+ Add"
L.WOWIFY_TOGETHER_ADD_TIP = "Pick a song for the session."
L.WOWIFY_TOGETHER_CHAT_TITLE = "Chat"
L.WOWIFY_TOGETHER_CHAT_HINT = "Say something"
L.WOWIFY_TOGETHER_SEND = "Send"
L.WOWIFY_TOGETHER_TAG_HOST = "Host"
L.WOWIFY_TOGETHER_TAG_HELPER = "Helper"
L.WOWIFY_TOGETHER_NO_SOUND_MARK = "no sound"
L.WOWIFY_TOGETHER_NO_SOUND_TIP = "Sees the song and the chat, but cannot hear the music."
L.WOWIFY_TOGETHER_ADDED_BY = "added by %s"
L.WOWIFY_TOGETHER_BY_YOU = "you"
L.WOWIFY_TOGETHER_MENU_MAKE_HELPER = "Make helper"
L.WOWIFY_TOGETHER_MENU_REMOVE_HELPER = "Remove helper"
L.WOWIFY_TOGETHER_MENU_REMOVE = "Remove"
L.WOWIFY_TOGETHER_MENU_MUTE = "Mute"
L.WOWIFY_TOGETHER_MENU_UNMUTE = "Unmute"
L.WOWIFY_TOGETHER_MENU_UNAVAILABLE = "The menu is not available."
L.WOWIFY_TOGETHER_NOW_NOTHING = "Nothing playing yet."
L.WOWIFY_TOGETHER_NOW_WAITING = "Waiting for %s..."
L.WOWIFY_TOGETHER_NOW_UNAVAILABLE = "Spotify can't play this song"
L.WOWIFY_TOGETHER_NOW_NO_SOUND = "You see the session but hear nothing: connect Spotify in the WoWify app to listen"

-- UI/Browser.lua: picking a song for a session.
L.WOWIFY_PICK_BANNER = "Pick a song for the session"
L.WOWIFY_PICK_CANCEL = "Cancel"
L.WOWIFY_PICK_PLAY_NOW = "Play now"
L.WOWIFY_PICK_ADD_QUEUE = "Add to queue"
L.WOWIFY_PICK_CANT_SHARE = "This song can't be shared"
L.WOWIFY_PICK_ADDED = "Added"
L.WOWIFY_PICK_PLAYING = "Playing"

-- UI/Search.lua: the Search window.
L.WOWIFY_SEARCH_PLACEHOLDER = "Search Spotify"
L.WOWIFY_SEARCH_CLEAR_TIP = "Clear the search"
-- UI/Suggest.lua: the suggestion dropdown under a search box.
L.WOWIFY_SUGGEST_SEARCHING = "Searching..."
L.WOWIFY_SUGGEST_CLEAR = "Clear recent searches"
L.WOWIFY_SUGGEST_REMOVE_TIP = "Remove from recent searches"
L.WOWIFY_SEARCH_GO_TIP = "Search"
L.WOWIFY_SEARCH_IDLE = "Type something and press Enter"
L.WOWIFY_SEARCH_LOADING = "Searching..."
L.WOWIFY_SEARCH_NONE = "Nothing found for %s"
L.WOWIFY_SEARCH_FAILED = "Search did not answer, try again"
L.WOWIFY_SEARCH_NO_EXTENSION = "Search needs a Spotify connection"
L.WOWIFY_SEARCH_SEND_FAILED = "Could not send that, try again"
L.WOWIFY_SEARCH_TOP_RESULTS = "Top results" -- the one heading over a set in Spotify's best-match order
L.WOWIFY_SEARCH_SONG = "Song" -- the kind word of a dropdown line
L.WOWIFY_SEARCH_SONGS = "Songs"
L.WOWIFY_SEARCH_TOP_SONGS = "Top songs"
L.WOWIFY_SEARCH_ARTISTS = "Artists"
L.WOWIFY_SEARCH_ALBUMS = "Albums"
L.WOWIFY_SEARCH_SINGLES = "Singles and EPs"
L.WOWIFY_SEARCH_COMPILATIONS = "Compilations"
L.WOWIFY_SEARCH_APPEARS_ON = "Appears on"
L.WOWIFY_SEARCH_RELATED_ARTISTS = "Fans also like"
L.WOWIFY_SEARCH_PLAYLISTS = "Playlists"
L.WOWIFY_SEARCH_ARTIST = "Artist" -- the second line of an artist row
L.WOWIFY_SEARCH_BACK_TIP = "Back"
L.WOWIFY_SEARCH_PLAY_TIP = "Play this list from the top"
L.WOWIFY_SEARCH_MENU_PLAY = "Play now"
L.WOWIFY_SEARCH_MENU_QUEUE = "Add to queue"
L.WOWIFY_SEARCH_ADDED = "Added to queue"
L.WOWIFY_SEARCH_NOT_ADDED = "Spotify did not add the song"
L.WOWIFY_SEARCH_NOT_STARTED = "Spotify did not start the song"

-- Link/Presence.lua: the one-time chat line and the status shown in settings.
L.WOWIFY_PRESENCE_ALERT_WAITING = "WoWify: the companion app is not running. Start it, or type "
    .. "/wowify companion to see where to get it. You can turn this message off in the WoWify options."
L.WOWIFY_PRESENCE_ALERT_RELOAD = "WoWify: type /reload once to finish connecting to the companion app. "
    .. "You can turn this message off in the WoWify options."
-- UI/Companion.lua: the download button on the player and the window it opens.
L.WOWIFY_COMPANION_BUTTON = "Get the companion"
L.WOWIFY_COMPANION_BUTTON_TIP = "WoWify needs a small program that runs next to the game."
L.WOWIFY_COMPANION_TITLE = "Get the companion"
L.WOWIFY_COMPANION_TEXT = "WoWify needs a small free program that runs next to the game. "
    .. "Copy this address and open it in your browser:"
L.WOWIFY_COMPANION_COPY_HINT = "Press Ctrl+C to copy."
L.WOWIFY_COMPANION_COPIED = "Copied. Paste it into your browser."
L.WOWIFY_PRESENCE_STATUS_CONNECTED = "Companion: connected"
L.WOWIFY_PRESENCE_STATUS_WAITING = "Companion: waiting for the companion app"
L.WOWIFY_PRESENCE_STATUS_RELOAD = "Companion: type /reload to finish connecting"

-- Settings.lua: Theme section (preset dropdown + the per-token editor).
L.WOWIFY_SETTINGS_THEME_PRESET = "Preset"
L.WOWIFY_SETTINGS_THEME_PRESET_TOOLTIP = "Switches the whole look. Clears any individual colour or size changes below."
L.WOWIFY_SETTINGS_PRESET_AZEROTH = "Azeroth"
L.WOWIFY_SETTINGS_PRESET_PARCHMENT = "Parchment"
L.WOWIFY_SETTINGS_PRESET_MINIMAL = "Minimal"
-- The sentinel option Settings.lua's preset
-- dropdown shows once a one-off token edit means Settings_.DetectPresetName
-- honestly reports "none of these" (nil) -- see that function's own comment.
-- A Settings dropdown has no option whose data is nil, so without this the
-- control was asked to render a value outside its own option set.
L.WOWIFY_SETTINGS_PRESET_CUSTOM = "Custom"

-- Settings.lua: per-token labels (ns.Settings.BuildThemeControlSpecs()'s
-- own labelKey for every colour/size/enum control). "(Top)"/"(Bottom)"
-- matches UI/Themes.lua's own Gradient() convention (top colour -> bottom
-- colour).
L.WOWIFY_SETTINGS_TOKEN_PANELBORDER = "Panel Border"
L.WOWIFY_SETTINGS_TOKEN_HEADERBORDER = "Header Border"
L.WOWIFY_SETTINGS_TOKEN_TEXTTITLE = "Title Text"
L.WOWIFY_SETTINGS_TOKEN_TEXTBODY = "Body Text"
L.WOWIFY_SETTINGS_TOKEN_TEXTMUTED = "Muted Text"
L.WOWIFY_SETTINGS_TOKEN_TEXTACCENT = "Accent Text"
L.WOWIFY_SETTINGS_TOKEN_BUTTONICON = "Button Icon"
L.WOWIFY_SETTINGS_TOKEN_BUTTONICONDIM = "Button Icon (Dim)"
L.WOWIFY_SETTINGS_TOKEN_BUTTONICONON = "Button Icon (Active)"
L.WOWIFY_SETTINGS_TOKEN_BUTTONBORDER = "Button Border"
L.WOWIFY_SETTINGS_TOKEN_BARBG = "Progress Bar Background"
L.WOWIFY_SETTINGS_TOKEN_BARBORDER = "Progress Bar Border"
L.WOWIFY_SETTINGS_TOKEN_ARTBORDER = "Album Art Border"
L.WOWIFY_SETTINGS_TOKEN_ROWHOVER = "List Row Hover"
L.WOWIFY_SETTINGS_TOKEN_ROWDIVIDER = "List Row Divider"
L.WOWIFY_SETTINGS_TOKEN_BASEBG = "Window Backdrop"
L.WOWIFY_SETTINGS_TOKEN_SURFACERAISED = "Raised Surface"
L.WOWIFY_SETTINGS_TOKEN_PANELBG_FROM = "Panel Background (Top)"
L.WOWIFY_SETTINGS_TOKEN_PANELBG_TO = "Panel Background (Bottom)"
L.WOWIFY_SETTINGS_TOKEN_HEADERBG_FROM = "Header Background (Top)"
L.WOWIFY_SETTINGS_TOKEN_HEADERBG_TO = "Header Background (Bottom)"
L.WOWIFY_SETTINGS_TOKEN_BUTTONBG_FROM = "Button Background (Top)"
L.WOWIFY_SETTINGS_TOKEN_BUTTONBG_TO = "Button Background (Bottom)"
L.WOWIFY_SETTINGS_TOKEN_BARFILL_FROM = "Progress Bar Fill (Top)"
L.WOWIFY_SETTINGS_TOKEN_BARFILL_TO = "Progress Bar Fill (Bottom)"
L.WOWIFY_SETTINGS_TOKEN_PANELSTYLE = "Panel Style"
L.WOWIFY_SETTINGS_TOKEN_HEADERSTYLE = "Header Style"
L.WOWIFY_SETTINGS_TOKEN_BUTTONSTYLE = "Button Style"
L.WOWIFY_SETTINGS_TOKEN_DIVIDERSTYLE = "Divider Style"
L.WOWIFY_SETTINGS_TOKEN_PANELINSET = "Panel Inset"
L.WOWIFY_SETTINGS_TOKEN_FONTSIZETITLE = "Title Font Size"
L.WOWIFY_SETTINGS_TOKEN_FONTSIZEBODY = "Body Font Size"
L.WOWIFY_SETTINGS_TOKEN_FONTSIZESMALL = "Small Font Size"
L.WOWIFY_SETTINGS_TOKEN_SPACING = "Spacing"
L.WOWIFY_SETTINGS_TOKEN_PADDING = "Padding"

-- Settings.lua: enum dropdown value labels (shared across every enum
-- token whose schema happens to reuse the same raw value, e.g. "flat"
-- and "none" each appear on two different tokens).
L.WOWIFY_SETTINGS_VALUE_NINESLICE_DIALOG = "Dialog Border"
L.WOWIFY_SETTINGS_VALUE_NINESLICE_TOOLTIP = "Tooltip Border"
L.WOWIFY_SETTINGS_VALUE_BACKDROP = "Backdrop"
L.WOWIFY_SETTINGS_VALUE_FLAT = "Flat"
L.WOWIFY_SETTINGS_VALUE_PLATE = "Plate"
L.WOWIFY_SETTINGS_VALUE_BAR = "Bar"
L.WOWIFY_SETTINGS_VALUE_NONE = "None"
L.WOWIFY_SETTINGS_VALUE_NATIVE = "Native"
L.WOWIFY_SETTINGS_VALUE_LINE = "Line"

-- Settings.lua: import/export canvas subcategory.
L.WOWIFY_SETTINGS_IMPORT_EXPORT_HINT =
    "This box always shows the current theme as a code. Copy it to share your look, "
    .. "or paste a code here and click Import."
L.WOWIFY_SETTINGS_IMPORT_BUTTON = "Import"
L.WOWIFY_SETTINGS_IMPORT_SUCCESS = "Theme imported."

-- Settings.lua: Lyrics section.
L.WOWIFY_SETTINGS_LYRICS_ENABLED = "Enable lyrics"
L.WOWIFY_SETTINGS_LYRICS_ENABLED_TOOLTIP = "Turns the Lyrics tab's scrolling line off if you'd rather not see it."

-- Settings.lua: Advanced section.
L.WOWIFY_SETTINGS_ADVANCED_DEBUG = "Print debug info on login"
L.WOWIFY_SETTINGS_ADVANCED_DEBUG_TOOLTIP = "Prints the same version/build line as /wowify version, once, on login."
L.WOWIFY_SETTINGS_RESET_NAME = "Reset WoWify to defaults"
L.WOWIFY_SETTINGS_RESET_BUTTON = "Reset"
L.WOWIFY_SETTINGS_RESET_TOOLTIP = "Resets the theme to Azeroth, the layout to Standard, and clears "
    .. "lock/scale/show-when-disconnected/lyrics overrides and the Playlists window's position."

-- UI/QuickMenu.lua
L.WOWIFY_QUICKMENU_LAYOUT_COMPACT = "Compact Layout"
L.WOWIFY_QUICKMENU_LAYOUT_STANDARD = "Standard Layout"
L.WOWIFY_QUICKMENU_LAYOUT_EXPANDED = "Expanded Layout"
L.WOWIFY_QUICKMENU_THEME_AZEROTH = "Azeroth Theme"
L.WOWIFY_QUICKMENU_THEME_PARCHMENT = "Parchment Theme"
L.WOWIFY_QUICKMENU_THEME_MINIMAL = "Minimal Theme"
L.WOWIFY_QUICKMENU_LOCK = "Lock Position"
L.WOWIFY_QUICKMENU_HIDE = "Hide Player"
L.WOWIFY_QUICKMENU_OPEN_SETTINGS = "Open Settings"
L.WOWIFY_QUICKMENU_OPEN_FULLPLAYER = "Open Full Player"
L.WOWIFY_QUICKMENU_UNAVAILABLE = "WoWify: the quick menu isn't available on this client."

-- Link/Session.lua and /wowify debug. The nonce is 8 hex digits (a %s).
L.WOWIFY_LINK_NONCE = "WoWify link: session nonce %s. To test without the companion, type /wowify linkcheck"
L.WOWIFY_TOGETHER_DEBUG = "WoWify listen along: me=%s running=%s sent=%d refused=%d (last: %s) heard=%d (last: %s) "
    .. "invite not shown: %s"
L.WOWIFY_LINK_DEBUG = "WoWify link: nonce=%s connected=%s cadence=%s gen=%d lastPayload=%s requests=%d commands=%d "
    .. "repeats=%d stale=%d probes=%d generations=%d (decoded=%d nochange=%d abandoned=%d discarded=%d) "
    .. "refused=%d earlyRead=%s early=%d earlyLost=%d earlyOff=%ds"

-- %s is the nonce, %d the first slot the harness must write.
L.WOWIFY_LINK_CADENCE_ARMED = "WoWify link: harness test armed, requests paused. Run: linkcheck -nonce %s -slot %d "
    .. "-- then type /wowify linkcheck again and press Enter in the linkcheck console at the same moment."
L.WOWIFY_LINK_CADENCE = "WoWify link: harness cadence on (one request every %d s). "
    .. "Press Enter in the linkcheck console now."
L.WOWIFY_LINK_POOL_MISSING = "WoWify link: the link files are not installed yet. Start the WoWify companion, "
    .. "then type /reload."
L.WOWIFY_LINK_EXHAUSTED = "WoWify link: this game session has used up its link files. Restart the game client "
    .. "to carry on syncing."

-- Minimap.lua
L.WOWIFY_MINIMAP_TOOLTIP_TITLE = "WoWify"
L.WOWIFY_MINIMAP_TOOLTIP_HINT = "Left-click to open the player. Right-click for the quick menu."

ns.L = L
