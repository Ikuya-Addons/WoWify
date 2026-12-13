# WoWify

A music player inside World of Warcraft: Forever. It shows what is playing on your PC and lets
you control it without leaving the game.

It works with Spotify and with any other Windows app that shows up in the Windows media controls,
such as a browser tab or another music player.


**Not affiliated with Spotify or Blizzard Entertainment.**

## What you get

- A player window in game with the track title, artist, album, and a progress bar that follows
  the music.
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
your game folder, installs the addon and links to the game by itself. After that it lives in the
tray; open the window again from the tray icon. Open the player in game with `/wowify`.

The window needs the Microsoft Edge WebView2 Runtime, which Windows 10 and 11 normally already
have. The link to the game works without it.

| Command | What it does |
|---|---|
| `/wowify` | Show or hide the player |
| `/wowify layout compact` | Switch layout: `compact`, `standard` or `expanded` |
| `/wowify scale 1.2` | Set the player's size, from 0.5 to 1.5 |
| `/wowify lock` | Lock or unlock dragging |
| `/wowify version` | Print the addon version |

More options, including themes, are in the game's Options under AddOns, WoWify.

## Updates

The companion checks for updates from its window. Automatic updating is off by default. The check
is one anonymous request to GitHub. The addon is updated together with the companion.

## If the player says "not connected"

- Check that the companion is running: look for the WoWify icon in the Windows tray, including
  the hidden-icons area. Hover it to see what it is waiting for.
- If the tray says it is waiting for the addon, type `/reload` in game.
- If the tray says the addon was not found, the companion could not locate your game folder.
- The companion reads the bottom-left corner of the game window. If another window covers that
  corner, the link pauses until it is uncovered.

## Privacy

WoWify has no accounts and collects nothing. The companion keeps a small settings file and a log
on your own PC, under `%APPDATA%\WoWify`.

## Third-party notices

The background effect in the companion window is adapted from the NoiseField component by
BAGHERIFarzad (fb-components), used under the MIT licence.

## Licence

MIT. See [LICENSE](LICENSE).
