<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="logos/png/wordmark.png">
    <img src="logos/png/wordmark-day.png" alt="WoWify" width="420">
  </picture>
</h1>

A music player inside World of Warcraft: Forever. See what is playing, skip songs, read the
lyrics, browse your playlists and search Spotify, all without leaving the game.

It works best with Spotify. The basic controls also work with any other music app on your PC,
such as a browser tab.

**Not affiliated with Spotify or Blizzard Entertainment.**

<p align="center">
  <img src="screenshots/addon-player.png" alt="The player in game, showing the playing song and its controls" width="336">
  <img src="screenshots/addon-lyrics.png" alt="The expanded player with lyrics that follow the song" width="334">
</p>

<p align="center"><em>The look is not final and will change.</em></p>

## Contents

- [What it does](#what-it-does)
- [What you need](#what-you-need)
- [Setting it up](#setting-it-up)
- [Commands](#commands)
- [Connecting Spotify](#connecting-spotify)
- [Full Player](#full-player)
- [Listen along](#listen-along)
- [Themes](#themes)
- [Updates](#updates)
- [If something is not working](#if-something-is-not-working)
- [Why is there a second program?](#why-is-there-a-second-program)
- [Is it safe for my account?](#is-it-safe-for-my-account)
- [Privacy](#privacy)
- [Credits and licence](#credits-and-licence)

## What it does

- **A player in game.** Song title, artists, album, cover art and a progress bar, with play,
  pause, next, previous, seek, volume, shuffle, repeat and like.
- **Lyrics** that follow the song. Click a line to jump to it.
- **The queue.** See what is up next, play a song now, move it or remove it.
- **Playlists.** Open your playlists, Liked Songs and saved albums and play anything in them.
- **Search.** Type a few letters and pick from the suggestions, or search for songs, artists,
  albums and playlists.
- **Listen along.** Invite a friend, your group or your guild to hear what you hear.
- **The Full Player.** A large window with your library, pages for playlists, albums and
  artists, and the queue and lyrics on the side.
- **Your look.** Three sizes of player (compact, standard, expanded), a size slider, three
  themes, and your own colours if you want them.

Play, pause, skip and the song title work with any music app. Everything else needs Spotify
and one of the connections under [Connecting Spotify](#connecting-spotify).

<p align="center">
  <img src="screenshots/addon-playlists.png" alt="The Playlists tab, with recently played and your playlists" width="300">
  <img src="screenshots/addon-search.png" alt="The Search tab, with songs and artists" width="300">
</p>

## What you need

- World of Warcraft: Forever, on Windows 10 or 11.
- Music playing on the same PC.
- The Ikuya Addons Companion, a small program that sits in the Windows tray. It installs the
  addon for you. See [Why is there a second program?](#why-is-there-a-second-program)

## Setting it up

1. Download `IkuyaAddonCompanion.exe` from the
   [latest release](https://github.com/Ikuya-Addons/ikuya-addons-companion/releases/latest) and start it.
2. It finds your game folder. Press `Install addon`.
3. Start the game and type `/wowify`.

That is all. The companion and the addon find each other by themselves. After setup the
companion lives in the tray; click its icon to open its window again.

If you would rather copy the addon into `Interface\AddOns` yourself, choose
`I will install it myself` in step 2.

<p align="center">
  <img src="screenshots/companion-settings.png" alt="The companion window's Settings page" width="380">
  <img src="screenshots/companion-spotify.png" alt="The companion window's Spotify page" width="380">
</p>

## Commands

| Command | What it does |
|---|---|
| `/wowify` | Show or hide the player |
| `/wowify layout compact` | Switch layout: `compact`, `standard` or `expanded` |
| `/wowify scale 1.2` | Set the player's size, from 0.5 to 1.5 |
| `/wowify lock` | Lock or unlock dragging |
| `/wowify full` | Open the Full Player |
| `/wowify host` | Start a listen along |
| `/wowify invite group` | Invite your `group`, your `guild`, or a player by name |
| `/wowify leave` | Leave a listen along (`/wowify end` when you are the host) |
| `/wowify version` | Print the addon version |

Everything else, including themes and lyrics, is in the game's Options under AddOns, WoWify.
There is also a minimap button.

## Connecting Spotify

Lyrics, the queue, playlists, search, the like button, the Full Player's pages and listen along
all need a connection to Spotify. You pick one on the companion window's Spotify page. There
are three, and you can switch at any time.

- **Native** (the default). Nothing to install and no sign-in. Press Connect once. From then on
  the companion starts Spotify for you, and Spotify closes when the companion closes.
- **Spicetify.** For people who use [Spicetify](https://spicetify.app) or want to. The
  companion can install it for you, and remove it again. After it is installed, open your
  profile menu in Spotify, choose WoWify, and type the code the companion shows. You do this
  once.
- **Spotify Dev App.** For Spotify Premium. You register a small app of your own with Spotify
  (the page walks you through it, about five minutes) and sign in. It leaves the Spotify app
  alone, but does less: you cannot edit the queue, and lyrics only show with Online lyrics
  turned on.

A word of honesty: Native controls the Spotify app, and Spicetify modifies it. Spotify's terms
do not allow either. Spotify Dev App is the one that stays inside Spotify's rules. Which you
use is up to you.

## Full Player

A second, larger window: your library on the left, a playlist, album, artist or search page in
the middle, and the playing song, queue or lyrics on the right.

<p align="center">
  <img src="screenshots/addon-full-player.png" alt="The Full Player: library on the left, an album page in the middle, the queue on the right" width="820">
</p>

Open it with the expand button on the player, with `/wowify full`, or with a key you choose in
the game's key bindings. It comes with WoWify, so there is nothing extra to install.

## Listen along

One player hosts and the others follow. Everyone hears the host's song, at the same place in
it, on their own Spotify.

<p align="center">
  <img src="screenshots/addon-listen-along.png" alt="The Listen Along window, with the people listening, the songs up next and a chat" width="380">
</p>

Open the Together tab or type `/wowify host`, then invite your group, your guild or one
player. They get a line in their chat window that only they can see, with a link to click.
Nothing is posted to any chat channel, and players without WoWify see nothing.

- Every listener needs WoWify and a connected Spotify.
- The host can let listeners add songs to the queue.
- A song a listener cannot play is skipped for them until the next one starts.
- You can turn invites off in the options ("Accept invites to listen along").

## Themes

Three themes: Azeroth, Parchment and Minimal. Pick one in the addon's options, or set your own
colours. The last row is the Full Player; click a picture for the full size.

<table>
  <tr><th>Azeroth</th><th>Parchment</th><th>Minimal</th></tr>
  <tr>
    <td align="center" valign="top"><img src="screenshots/themes/compact-azeroth.png" alt="The compact player in the Azeroth theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/compact-parchment.png" alt="The compact player in the Parchment theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/compact-minimal.png" alt="The compact player in the Minimal theme" width="240"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="screenshots/themes/standard-azeroth.png" alt="The standard player in the Azeroth theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/standard-parchment.png" alt="The standard player in the Parchment theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/standard-minimal.png" alt="The standard player in the Minimal theme" width="240"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="screenshots/themes/lyrics-azeroth.png" alt="The expanded player with lyrics in the Azeroth theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/lyrics-parchment.png" alt="The expanded player with lyrics in the Parchment theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/lyrics-minimal.png" alt="The expanded player with lyrics in the Minimal theme" width="240"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="screenshots/themes/queue-azeroth.png" alt="The expanded player with the queue in the Azeroth theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/queue-parchment.png" alt="The expanded player with the queue in the Parchment theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/queue-minimal.png" alt="The expanded player with the queue in the Minimal theme" width="240"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="screenshots/themes/playlists-azeroth.png" alt="The Playlists window in the Azeroth theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/playlists-parchment.png" alt="The Playlists window in the Parchment theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/playlists-minimal.png" alt="The Playlists window in the Minimal theme" width="240"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="screenshots/themes/search-azeroth.png" alt="The Search window in the Azeroth theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/search-parchment.png" alt="The Search window in the Parchment theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/search-minimal.png" alt="The Search window in the Minimal theme" width="240"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><img src="screenshots/themes/together-azeroth.png" alt="The Listen Along window in the Azeroth theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/together-parchment.png" alt="The Listen Along window in the Parchment theme" width="240"></td>
    <td align="center" valign="top"><img src="screenshots/themes/together-minimal.png" alt="The Listen Along window in the Minimal theme" width="240"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><a href="screenshots/themes/full-azeroth.png"><img src="screenshots/themes/full-azeroth.png" alt="The Full Player in the Azeroth theme" width="240"></a></td>
    <td align="center" valign="top"><a href="screenshots/themes/full-parchment.png"><img src="screenshots/themes/full-parchment.png" alt="The Full Player in the Parchment theme" width="240"></a></td>
    <td align="center" valign="top"><a href="screenshots/themes/full-minimal.png"><img src="screenshots/themes/full-minimal.png" alt="The Full Player in the Minimal theme" width="240"></a></td>
  </tr>
</table>

## Updates

The companion looks for updates when it starts and once a day. Its Updates page shows two
rows, one for the companion and one for the addon, each with its own `Update` button.

- Nothing updates by itself unless you turn on the switch on its row. Both are off to begin
  with.
- With the switch on, the addon updates only while the game is closed, and the companion only
  while nothing is playing.
- After an addon update, the companion tells you whether to type `/reload` or restart the game.

## If something is not working

**The player says "not connected".**

- Check that the companion is running. Look for its icon in the Windows tray, including the
  hidden icons, and hover it to see what it is waiting for.
- If it is waiting for the addon, type `/reload` in game.
- If it says the addon was not found, set your game folder on the companion's Settings page.
- The connection pauses while the game is minimised. Other windows on top of the game are
  fine.

**Cover art does not show** after a first install or an update: type `/reload` once.

**Pictures in lists stop appearing** after a very long session: type `/reload`. The game can
only load so many new pictures before it needs a reload.

**The companion's window does not open.** It needs the Microsoft Edge WebView2 Runtime, which
Windows 10 and 11 normally already have. The player in game works without it.

## Why is there a second program?

A World of Warcraft addon cannot reach outside the game. It has no internet access and cannot
see other programs, so on its own it cannot know what Spotify is playing.

The companion sits in the tray and passes that information to the addon. While the game is
closed it does nothing.

The companion has its own page at
[github.com/Ikuya-Addons/ikuya-addons-companion](https://github.com/Ikuya-Addons/ikuya-addons-companion).

## Is it safe for my account?

The companion works from outside the game, the way streaming software and voice-chat overlays
do. It:

- never reads or changes the game's memory, and never injects anything into the game;
- never sends keystrokes, mouse clicks or chat messages to the game;
- installs no driver and no virtual controller;
- only looks at a small strip of pixels in the corner of the game window, which the addon
  draws for it, and only writes files inside WoWify's own addon folders.

## Privacy

WoWify has no accounts and collects nothing. The companion can contact only these:

- **GitHub**, to look for and download updates. No sign-in. If you install Spicetify from the
  companion, its files come from GitHub too.
- **lrclib.net**, only if you turn on **Online lyrics** (off by default). When Spotify has no
  lyrics for a song, the companion looks them up there by the song's title, artist, album and
  length.
- **Spotify**, only with **Spotify Dev App**, after you sign in. The sign-in is kept in the
  Windows Credential Manager and removed when you disconnect.

Native and Spicetify are connections between two programs on your own PC. With Spicetify, the
WoWify extension reads what is playing, your queue and your playlists so the game can show
them, and sends them only to the companion.

Listen along sends the song and your place in it to the players you invited, through the
game's own addon messages.

On your PC the companion keeps its settings, a log, and a folder of cover pictures (at most
24 MB) so they show sooner next time. They are in `%APPDATA%\IkuyaAddonCompanion`. **Keep
pictures on this PC** in the companion's settings turns the picture folder off and deletes it.

## Credits and licence

WoWify is free for your own use. You may not sell it or redistribute it, changed or unchanged.
The full terms are in [LICENSE](LICENSE). Versions up to v0.1.4 were published under the MIT
licence and stay under it.

The background effect in the companion window is adapted from the NoiseField component by
BAGHERIFarzad (fb-components), used under the MIT licence.
