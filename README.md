<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="logos/png/wordmark.png">
    <img src="logos/png/wordmark-day.png" alt="WoWify" width="420">
  </picture>
</h1>

A music player inside World of Warcraft: Forever. It shows what is playing on your PC and lets
you control it without leaving the game.

It works with Spotify and with any other Windows app that shows up in the Windows media controls,
such as a browser tab or another music player.


**Not affiliated with Spotify or Blizzard Entertainment.**

## What you get

- A player window in game with the track title, artist, album, cover art, and a progress bar
  that follows the music.
- Play, pause, next, previous, seek, shuffle and repeat, from inside the game.
- Three layouts (compact, standard, expanded), a size slider, and a choice of themes. The default
  look is built to sit beside the game's own windows.
- A minimap button and an entry in the game's addon menu.

## What you need

- World of Warcraft: Forever, on Windows 10 or 11.
- Something playing music on the same PC.
- Both parts of WoWify: the **addon**, which draws the player in game, and the **companion**, a
  small program that runs in the Windows tray.

## Why there is a companion

A World of Warcraft addon cannot reach outside the game. It has no internet access, cannot see
other programs, and cannot read or write files while you play. On its own it has no way to know
what Spotify is playing.

The companion sits in the tray and passes that information across. When the game is closed it
does nothing and uses almost no memory or processor time.

## Is it safe for my account?

WoWify is built to stay in the same category as streaming software, voice-chat overlays and
other companion apps. The companion:

- never reads or changes the game's memory, and never injects anything into the game;
- never sends keystrokes, mouse clicks or chat messages to the game;
- installs no driver and no virtual controller;
- only looks at a small strip of pixels in the corner of the game window that the addon draws
  for it, and only writes files inside WoWify's own addon folder.

## Using it

Start the companion, then the game. The first time, the companion opens a setup window: it finds
your game folder and offers an `Install addon` button. Once the game is open, the link to it
happens by itself. After that it lives in the tray; open the window again from the tray icon.
Open the player in game with `/wowify`.

The window is drawn by the Microsoft Edge WebView2 Runtime, which Windows 10 and 11 normally already have.
The link to the game works without it.

| Command | What it does |
|---|---|
| `/wowify` | Show or hide the player |
| `/wowify layout compact` | Switch layout: `compact`, `standard` or `expanded` |
| `/wowify scale 1.2` | Set the player's size, from 0.5 to 1.5 |
| `/wowify lock` | Lock or unlock dragging |
| `/wowify version` | Print the addon version |

More options, including themes, are in the game's Options under AddOns, WoWify.

## Spotify extras (optional)

WoWify works without this: play, pause, skip and the song's title come from Windows for any
music app. For Spotify the companion can do more: the like button, the list of upcoming tracks
in the Queue tab, and the Playlists tab, where you can open your playlists, Liked Songs and
saved albums and click a song to start it. It also makes shuffle and repeat reliable.

The companion window's Spotify page has one dropdown, "How WoWify connects", with three
choices. Only the one you pick is used; picking another turns the first off and removes
nothing.

- **Native** (the default). Nothing to install and no sign-in. Press Connect once; the
  companion then starts Spotify itself, and restarts a Spotify that is already open. Spotify
  opened this way closes when the companion closes. No Spotify file is changed, but this
  controls the Spotify app in a way Spotify's terms do not allow.
- **Spicetify.** For people who use [Spicetify](https://spicetify.app), or want it. The page
  can install Spicetify and the WoWify extension, and remove them again. Spicetify modifies
  the Spotify app, which Spotify's terms do not allow.
- **Spotify Dev App.** For Spotify Premium. You register a small app of your own with
  Spotify (the page walks you through it, about five minutes) and sign in. The Spotify app is
  left alone. Fewer features: no queue editing, and lyrics only when online lyrics are on.

Whether to use any of them is your decision; WoWify never requires it.

The Playlists tab opens a window of its own that you can drag anywhere by its title bar. Lists
in it fill in a page at a time, about ten rows every few seconds, because the link between the
companion and the game is slow by design. Playlist and album covers appear a moment after their
rows.

### Setting up Spicetify mode

Pick Spicetify in the dropdown. If you do not have Spicetify yet, press Install Spicetify; the
companion installs it together with the extension. If you already have it, press the button
that adds the WoWify extension. Spotify restarts either way. Then, in Spotify, open your
profile menu, choose WoWify, and type the code the companion window shows. This is needed
once.

The extension talks only to the companion on your own PC and sends nothing anywhere else. It
reads what is playing, your queue, and the names of your playlists, albums and their songs, so
the game can show them; none of it is saved or logged. To show playlist covers it downloads
those pictures from Spotify's own image servers, as Spotify itself does. Other
Spicetify extensions run inside the same Spotify app and could do whatever this one can.

To remove it, press Remove extension in the companion window and run the commands it shows, or
turn the switch off to stop using it.

## Updates

The companion checks for an update when it starts and then once a day. Each check is one
anonymous request to GitHub. You can also check on demand from the Updates page. It never installs
anything by itself unless automatic updating is turned on, which is off by default. With it on,
the companion only updates while the game is not running. The addon is updated together with the
app, and afterwards a notification tells you whether to `/reload` or restart the game.

## If the player says "not connected"

- Check that the companion is running: look for the WoWify icon in the Windows tray, including
  the hidden-icons area. Hover it to see what it is waiting for.
- If the tray says it is waiting for the addon, type `/reload` in game.
- If cover art does not show after a first install or an update, type `/reload` once.
- If the tray says the addon was not found, the companion could not locate your game folder.
- The companion reads the bottom-left corner of the game window. It keeps reading while another
  window covers the game, but the link pauses while the game is minimised.

## Privacy

WoWify has no accounts and collects nothing. The companion itself only contacts GitHub, to look
for and download updates. The optional Spicetify link is a connection between two programs on
your own PC and is off unless you turn it on. Its window is drawn by the Microsoft Edge WebView2 Runtime that ships
with Windows. The companion keeps a small settings file and a log
on your own PC, under `%APPDATA%\WoWify`, and, if you use the Spicetify link, a small folder
(`covers`, never more than 8 MB) of playlist pictures so they show sooner next time.

## Third-party notices

The background effect in the companion window is adapted from the NoiseField component by
BAGHERIFarzad (fb-components), used under the MIT licence.

## Licence

MIT. See [LICENSE](LICENSE).
