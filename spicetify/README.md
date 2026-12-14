# WoWify for Spicetify

An optional extension for the Spotify desktop app. WoWify works with Spotify without it, by
reading what Windows knows about the playing track. This extension adds two things Windows does
not offer: liking the current track from the game, a list of the upcoming queue, and browsing
and starting your playlists and albums.

Spicetify modifies the Spotify app, which Spotify's terms do not allow.

## What it sends, and where

Only to `ws://127.0.0.1` (ports 47611 to 47615), that is, to the WoWify companion on the same
PC. It makes no other network request. It sends:

- the current track's title, artist and album, whether it is playing, its length and position,
  shuffle, repeat, and whether it is liked;
- the next 20 queued tracks (title, artist, length);
- your library: the names of your playlists and saved albums (with the first artist of each
  album), how many songs each playlist holds, your five most recently played playlists and
  albums, and Liked Songs. At most 300 entries. It is read again every minute and sent again
  when a playlist or album is added, removed or renamed;
- on request, one page (up to 50) of songs, with title, artist and length, of a playlist, album
  or Liked Songs that it listed.

The companion can ask it for exactly ten things: play, pause, next, previous, seek, shuffle,
repeat, like, read a page of songs of a listed playlist or album, and start a listed playlist
or album (from the top or from a chosen song). Anything not in your library is refused. Nothing
else is run. The file is one short script you can read in full:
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
