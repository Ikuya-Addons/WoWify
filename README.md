<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="logos/png/wordmark.png">
    <img src="logos/png/wordmark-day.png" alt="WoWify" width="420">
  </picture>
</h1>

A music player inside World of Warcraft: Forever. It shows what is playing on your PC and lets
you control it without leaving the game.

It works with Spotify, and with any other Windows app that shows up in the Windows media
controls, such as a browser tab or another music player.

**Not affiliated with Spotify or Blizzard Entertainment.**

<p align="center">
  <img src="screenshots/addon-player.png" alt="The player in game, showing the playing song and its controls" width="336">
  <img src="screenshots/addon-lyrics.png" alt="The expanded player with lyrics that follow the song" width="334">
</p>

<p align="center"><em>The look is not final. These pictures show WoWify as it is today, and the design will change.</em></p>

## Contents

- [What you get](#what-you-get)
- [What you need](#what-you-need)
- [Getting started](#getting-started)
- [Commands](#commands)
- [Spotify extras (optional)](#spotify-extras-optional)
- [Full Player](#full-player)
- [Listen along](#listen-along)
- [Themes](#themes)
- [Updates](#updates)
- [If the player says "not connected"](#if-the-player-says-not-connected)
- [Why there is a companion](#why-there-is-a-companion)
- [Is it safe for my account?](#is-it-safe-for-my-account)
- [Privacy](#privacy)
- [Third-party notices](#third-party-notices)
- [Licence](#licence)

## What you get

- A player in game with the song title, artists, album, cover art and a progress bar.
- Controls for play, pause, next, previous, seek, volume, shuffle, repeat and like.
- Lyrics that follow the song. Click a line to jump to it.
- The queue. See what is up next, play a song now, move it or remove it.
- Playlists and search. Open your playlists, Liked Songs and saved albums, or search Spotify
  for songs, artists, albums and playlists, and start any of them from the game.
- Listen along. Invite a friend, your group or your guild to hear what you hear, each on their
  own Spotify.
- The Full Player. A large window with your library down the side, pages for playlists,
  albums, artists and search, and a panel for the playing song, the queue and the lyrics. It
  comes with the addon and loads only when you open it.
- Three layouts (compact, standard, expanded), a size slider and three themes (Azeroth,
  Parchment, Minimal). You can also set your own colours.
- A minimap button and an entry in the game's addon menu.

Lyrics, the queue, playlists, search, like and listen along need Spotify and one of the
connections under [Spotify extras](#spotify-extras-optional). The rest works with any music
app.

<p align="center">
  <img src="screenshots/addon-playlists.png" alt="The Playlists tab, with recently played and your playlists" width="300">
  <img src="screenshots/addon-search.png" alt="The Search tab, with songs and artists" width="300">
</p>

## What you need

- World of Warcraft: Forever, on Windows 10 or 11.
- Something playing music on the same PC.
- Both parts of WoWify: the addon, which draws the player in game, and the companion, a small
  program that runs in the Windows tray. [Why there is a companion](#why-there-is-a-companion)
  explains the second one.

## Getting started

1. Download `IkuyaAddonCompanion.exe` from the
   [latest release](https://github.com/Ikuya-Addons/ikuya-addons-companion/releases/latest) and start it.
2. The first time, it opens a setup window and finds your game folder. Press `Install addon`.
   If you would rather copy the addon into the game's `Interface\AddOns` folder yourself,
   choose `I will install it myself` and the companion waits for it.
3. Start the game. The companion and the addon find each other; you do not have to do
   anything.
4. Type `/wowify` in game to open the player.

After setup the companion lives in the tray. Click its icon to open the window again.

The companion's window needs the Microsoft Edge WebView2 Runtime, which Windows 10 and 11
normally already have. The link to the game works without it.

If you still have the older `wowify-companion.exe` (v0.1.6 or older), it cannot update itself
to the new program. Download `IkuyaAddonCompanion.exe` once, by hand, and start it. Your
settings, autostart and Spotify sign-in carry over.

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

The other options, including themes and lyrics, are in the game's Options under AddOns,
WoWify.

## Spotify extras (optional)

Without this, WoWify shows the song's title and can play, pause and skip in any music app,
because Windows provides that much. With a connection to Spotify it can also show lyrics, the
like button and the queue, search, open your playlists, Liked Songs and saved albums, fill the
Full Player's pages and run a listen along. Shuffle and repeat become reliable too.

The companion window's Spotify page has one dropdown, "How WoWify connects", with three
choices. Only the one you pick is used. Picking another turns the first off and removes
nothing.

- **Native** (the default). Nothing to install and no sign-in. Press Connect once. The
  companion then starts Spotify itself, and restarts a Spotify that is already open. A Spotify
  opened this way closes when the companion closes. No Spotify file is changed, but this
  controls the Spotify app in a way Spotify's terms do not allow.
- **Spicetify.** For people who use [Spicetify](https://spicetify.app) or want to. The page can
  install Spicetify and the WoWify extension, and remove them again. Spicetify modifies the
  Spotify app, which Spotify's terms do not allow.
- **Spotify Dev App.** For Spotify Premium. You register a small app of your own with Spotify
  (the page walks you through it, about five minutes) and sign in. The Spotify app is left
  alone. It has fewer features: no queue editing, and lyrics only when online lyrics are on.

None of the three is required, and which one you use is up to you.

The Playlists tab opens in its own window, which you can drag by its title bar. Lists fill in
a page at a time, about ten rows every few seconds, because the link between the companion and
the game is slow. Playlist and album covers appear a moment after their rows, and the songs
of a playlist, Liked Songs and Recently played show their album picture a moment after you
stop scrolling.

### Setting up Spicetify mode

Pick Spicetify in the dropdown. If you do not have Spicetify yet, press Install Spicetify and
the companion installs it together with the extension. If you already have it, press the
button that adds the WoWify extension. Spotify restarts either way. Then, in Spotify, open
your profile menu, choose WoWify, and type the code the companion window shows. You do this
once.

The extension talks only to the companion on your own PC and sends nothing anywhere else. It
reads what is playing, your queue, and the names of your playlists, albums and their songs, so
the game can show them. None of it is saved or logged, apart from the pictures (see Privacy). To show playlist, album and song pictures it
downloads those pictures from Spotify's own image servers, as Spotify itself does. Other Spicetify
extensions run inside the same Spotify app and could do whatever this one can.

To remove it, press Remove extension in the companion window and run the commands it shows.
To stop using it without removing it, turn the switch off.

## Full Player

The Full Player is a second, larger window. It has your library on the left, a page in the
middle, and on the right a panel that shows the playing song, the queue or the lyrics. It is
its own addon folder (`WoWify_FullPlayer`) that comes with the WoWify addon, in the same
download and with the same version. The game loads it only when you first open its window.

<p align="center">
  <img src="screenshots/addon-full-player.png" alt="The Full Player: library on the left, an album page in the middle, the queue on the right" width="820">
</p>

Open it with the expand button on the player, with `/wowify full`, or with a key you choose in
the game's key bindings.

## Listen along

One player hosts and the others follow. Every listener hears the host's song, at the same
place in it, on their own Spotify. The host's music always leads.

<p align="center">
  <img src="screenshots/addon-listen-along.png" alt="The Listen Along window, with the people listening, the songs up next and a chat" width="380">
</p>

Open the Together tab or type `/wowify host`, then invite your group, your guild or one
player. They get a line in their chat window, visible only to them, with a link to click.
Nothing is posted to any chat channel, and players without WoWify see nothing.

The host can let listeners add songs to the queue. Every listener needs WoWify and a connected
Spotify. A song that a listener cannot play is skipped for them until the next one starts.

You can turn invites off in the options ("Accept invites to listen along").

## Themes

Every window comes in each theme, the Full Player included (last row; click a picture for the
full size). Pick a theme in the addon settings, or set your own colours.

*The look is not final. These pictures show WoWify as it is today, and the design will change.*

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

The companion checks for an update when it starts and then once a day. Each check is one
anonymous request to GitHub. You can also check from the Updates page.

The Updates page has two rows: the companion and the WoWify addon. The Full Player comes with
the addon, so it has no row of its own. A row shows what is installed and whether a newer
version is out. It has its own button (`Install` or `Update`) and its own switch that lets that
part update by itself. Both switches are off by default. `Update all` runs every part that has
an update, one after another, and stops at the first one that fails.

The companion and the addon have their own version numbers, which have nothing to do with each
other.

The companion changes the addon only when you press its button or when its switch is on. It
writes both addon folders, `WoWify` and `WoWify_FullPlayer`, in the same step. An addon updates
by itself only while the game is closed. The companion's own update also waits until nothing is
playing. After the addon changes, the companion tells you whether to type `/reload` or restart
the game. If you install the addon yourself, its row still shows its version.

## If the player says "not connected"

- Check that the companion is running. Look for the Ikuya Addons Companion icon in the Windows
  tray, including the hidden-icons area, and hover it to see what it is waiting for.
- If the tray says it is waiting for the addon, type `/reload` in game.
- If cover art does not show after a first install or an update, type `/reload` once.
- If the tray says the addon was not found, the companion could not find your game folder. Set
  it on the companion's Settings page.
- The companion reads the bottom-left corner of the game window. It keeps reading while
  another window covers the game, but the link pauses while the game is minimised.

## Why there is a companion

A World of Warcraft addon cannot reach outside the game. It has no internet access, cannot see
other programs, and cannot read or write files while you play. On its own it cannot know what
Spotify is playing.

The companion sits in the tray and passes that information across. While the game is closed it
does nothing and uses almost no memory or processor time.

The companion is its own project, at
[github.com/Ikuya-Addons/ikuya-addons-companion](https://github.com/Ikuya-Addons/ikuya-addons-companion), and is built to
serve more than one addon. WoWify is the first.

## Is it safe for my account?

The companion works the way streaming software and voice-chat overlays do: from outside the
game. It:

- never reads or changes the game's memory, and never injects anything into the game;
- never sends keystrokes, mouse clicks or chat messages to the game;
- installs no driver and no virtual controller;
- only looks at a small strip of pixels in the corner of the game window, which the addon
  draws for it, and only writes files inside WoWify's own addon folders.

## Privacy

WoWify has no accounts and collects nothing. These are all the places the companion can
contact:

- **GitHub**, always: to look for and download updates of the companion and the addon, without
  signing in. If you install or update Spicetify from the companion, its files come from GitHub
  too.
- **lrclib.net**, only while **Online lyrics** is on (off by default): when Spotify has no
  lyrics for a song, the companion looks it up there, sending the song's title, artist, album
  and length.
- **Spotify**, only in **Spotify Dev App** mode, after you connect your account: the companion
  talks to Spotify as you and fetches cover pictures from Spotify. The sign-in is kept in the
  Windows Credential Manager and removed when you disconnect.

Nothing else is contacted. The Native and Spicetify connections are links between two programs
on your own PC and are off unless you turn them on. Listen along sends the song and your place
in it to the players you invited, through the game's own addon messages.

The companion keeps a small settings file and a log on your own PC, under
`%APPDATA%\IkuyaAddonCompanion`. When it shows pictures from Spotify, in any of the three
modes, it also keeps a folder there (`covers`, never more than 24 MB) of playlist, album and
song pictures so they show sooner next time. The pictures used least recently are deleted when
the folder is full, and a picture not used for 30 days is deleted too. **Keep pictures on this
PC** in the companion's settings turns this off and deletes the folder.

## Third-party notices

The background effect in the companion window is adapted from the NoiseField component by
BAGHERIFarzad (fb-components), used under the MIT licence.

## Licence

WoWify is free for your own use. You may not sell it or redistribute it, changed or unchanged.
The full terms are in [LICENSE](LICENSE).

Versions up to v0.1.4 were published under the MIT licence and stay under it.
