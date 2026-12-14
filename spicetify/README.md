# WoWify for Spicetify

An optional extension for the Spotify desktop app. WoWify works with Spotify without it, by
reading what Windows knows about the playing track. This extension adds what Windows does
not offer: liking the current track from the game, a list of the upcoming queue and editing it,
Spotify's volume, and browsing and starting your playlists and albums.

Spicetify modifies the Spotify app, which Spotify's terms do not allow.

## What it sends, and where

It sends only to `ws://127.0.0.1` (ports 47611 to 47615), that is, to the WoWify companion on
the same PC. Its only other network request is the cover picture read described below. It sends:

- the current track's title, artist and album, whether it is playing, its length and position,
  shuffle, repeat, and whether it is liked;
- the next 20 queued tracks (title, artist, length, and the song's Spotify address, so the game
  can name a song it wants to edit);
- Spotify's volume, 0 to 100;
- your library: the names of your playlists and saved albums (with the first artist of each
  album), how many songs each playlist holds, your five most recently played playlists and
  albums, and Liked Songs. At most 300 entries. It is read again every minute and sent again
  when a playlist or album is added, removed or renamed;
- the address of the playing track, and of each song in a page of songs (local files, episodes
  and adverts have none);
- on request, one page (up to 50) of songs, with title, artist and length, of a playlist, album
  or Liked Songs that it listed;
- on request, a small 128 by 128 picture of a playlist's cover, so the game can show it.

To make that picture it reads the playlist's cover from Spotify's own image servers (addresses
ending in `.scdn.co` or `.spotifycdn.com`), the same pictures Spotify itself shows. It reads
nothing from anywhere else, and only for playlists it has listed. The library list only says
whether a playlist has a cover; the picture's address is never sent to the companion.

The companion can ask it for exactly fifteen things: play, pause, next, previous, seek, shuffle,
repeat and like (eight); read a page of songs of a listed playlist or album; start a listed
playlist or album (from the top or from a chosen song); `cover` (the small picture of a listed
playlist); `playTrack` and `queueTrack` (start one track and move into it, or add it to the
queue); `setVolume` (set Spotify's volume); and `queueEdit` (remove a queued song, play it now,
move it up or down, or clear the songs you queued yourself). `playTrack` is answered at once and
finished in the background; a newer one replaces an older one still running. The companion asks
for `playTrack` and `queueTrack` only in a Listen Along session you joined or are hosting. Volume
and queue edits happen only when you ask from the game, and a queue edit is refused unless the
song at that position is still the one the game showed. Anything not in your library is refused.
Nothing else is run. The file is one short script you can read in full: `wowify.js`.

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
