# WoWify for Spicetify

An optional extension for the Spotify desktop app. WoWify works with Spotify without it, by
reading what Windows knows about the playing track. This extension adds two things Windows does
not offer: liking the current track from the game, and a list of the upcoming queue.

Spicetify modifies the Spotify app, which Spotify's terms do not allow.

## What it sends, and where

Only to `ws://127.0.0.1` (ports 47611 to 47615), that is, to the WoWify companion on the same
PC. It makes no other network request. It sends:

- the current track's title, artist and album, whether it is playing, its length and position,
  shuffle, repeat, and whether it is liked;
- the next 20 queued tracks (title, artist, length).

The companion can ask it for exactly eight things: play, pause, next, previous, seek, shuffle,
repeat and like. Nothing else is run. The file is one short script you can read in full:
`wowify.js`.

The pairing token is kept in Spotify's local storage, which other Spicetify extensions can read.
They can already read and control your playback directly, so it gives them nothing new.

## Install by hand

1. Copy `wowify.js` into Spicetify's `Extensions` folder (`%APPDATA%\spicetify\Extensions`).
2. Run `spicetify config extensions wowify.js`
3. Run `spicetify apply`

## Pair

1. In the WoWify companion window, switch on the Spotify section. It shows a six-character code.
2. In Spotify, open your profile menu and choose WoWify.
3. Type the code and press Pair. The status line says Connected.

You pair once. The extension reconnects by itself whenever Spotify or the companion restarts.
"Forget pairing" in the dialog (or in the companion window) removes the pairing.

## Remove

1. Run `spicetify config extensions wowify.js-`
2. Run `spicetify apply`
3. Delete `wowify.js` from the `Extensions` folder.
