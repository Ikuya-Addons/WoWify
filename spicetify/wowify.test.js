"use strict";
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const h = require("./wowify.js");

const playerData = {
  isPaused: false,
  shuffle: true,
  repeat: 2,
  duration: 1,
  positionAsOfTimestamp: 42000,
  item: {
    uri: "spotify:track:abc",
    metadata: { title: "Song", artist_name: "Band", album_title: "Album", duration: "215000" },
  },
};
const allCaps = { seek: true, like: true, shuffle: true, repeat: true, queue: true };

test("buildState from a full Player.data", () => {
  const s = h.buildState(playerData, true, allCaps);
  assert.deepStrictEqual(s, {
    type: "state",
    playing: true,
    title: "Song",
    artist: "Band",
    album: "Album",
    durationMs: 215000,
    positionMs: 42000,
    shuffle: true,
    repeat: 2,
    liked: true,
    can: { seek: true, like: true, shuffle: true, repeat: true, queue: true },
  });
});

test("buildState prefers the live positionMs and clamps it to the duration", () => {
  assert.strictEqual(h.buildState({ ...playerData, positionMs: 1234 }, false, allCaps).positionMs, 1234);
  assert.strictEqual(h.buildState({ ...playerData, positionMs: 999999 }, false, allCaps).positionMs, 215000);
});

test("buildState with missing metadata gives empty strings", () => {
  for (const d of [undefined, null, {}, { item: {} }, { item: { metadata: {} } }]) {
    const s = h.buildState(d, undefined, undefined);
    assert.strictEqual(s.title, "");
    assert.strictEqual(s.artist, "");
    assert.strictEqual(s.album, "");
    assert.strictEqual(s.durationMs, 0);
    assert.strictEqual(s.positionMs, 0);
    assert.strictEqual(s.playing, false);
    assert.strictEqual(s.liked, false);
    assert.deepStrictEqual(s.can, { seek: false, like: false, shuffle: false, repeat: false, queue: false });
  }
});

test("buildState: a heart without the like capability is not liked; a paused track is not playing", () => {
  assert.strictEqual(h.buildState(playerData, true, { ...allCaps, like: false }).liked, false);
  assert.strictEqual(h.buildState({ ...playerData, isPaused: true }, false, allCaps).playing, false);
});

const entry = (title, artist, duration) => ({
  contextTrack: { uri: "spotify:track:" + title, uid: "u", metadata: { title, artist_name: artist, duration } },
  provider: "context",
  removed: [],
  blocked: [],
});

test("trimQueue reads title, artist and numeric duration", () => {
  assert.deepStrictEqual(h.trimQueue([entry("A", "X", "180000"), entry("B", "Y", "90000")]), [
    { title: "A", artist: "X", durationMs: 180000 },
    { title: "B", artist: "Y", durationMs: 90000 },
  ]);
});

test("trimQueue skips entries without a title and bad shapes", () => {
  const out = h.trimQueue([entry("", "X", "1"), null, {}, { contextTrack: {} }, entry("Ok", "Z", "x")]);
  assert.deepStrictEqual(out, [{ title: "Ok", artist: "Z", durationMs: 0 }]);
  assert.deepStrictEqual(h.trimQueue(undefined), []);
});

test("trimQueue keeps at most 20", () => {
  const many = Array.from({ length: 80 }, (_, i) => entry("T" + i, "A", "1000"));
  const out = h.trimQueue(many);
  assert.strictEqual(out.length, 20);
  assert.strictEqual(out[19].title, "T19");
});

test("queueKey is stable for equal lists and changes on reorder", () => {
  const a = h.trimQueue([entry("A", "X", "1"), entry("B", "Y", "2")]);
  const same = h.trimQueue([entry("A", "X", "1"), entry("B", "Y", "2")]);
  const swapped = h.trimQueue([entry("B", "Y", "2"), entry("A", "X", "1")]);
  assert.strictEqual(h.queueKey(a), h.queueKey(same));
  assert.notStrictEqual(h.queueKey(a), h.queueKey(swapped));
  assert.notStrictEqual(h.queueKey(a), h.queueKey([]));
});

test("nextBackoff starts at 2000, doubles and caps at 30000", () => {
  let d = 0;
  const seen = [];
  for (let i = 0; i < 7; i++) { d = h.nextBackoff(d); seen.push(d); }
  assert.deepStrictEqual(seen, [2000, 4000, 8000, 16000, 30000, 30000, 30000]);
});

test("cleanCode uppercases, strips spaces and limits to six", () => {
  assert.strictEqual(h.cleanCode(" ab c d-2 3x9 "), "ABCD-2");
});

const pl = (name, uri, n, extra) => ({ type: "playlist", name, uri, totalLength: n, ...extra });
const al = (name, uri, artist, extra) => ({ type: "album", name, uri, artists: [{ name: artist }], ...extra });

test("flattenRootlist walks folders depth first and keeps only playlists", () => {
  const out = h.flattenRootlist([
    pl("A", "spotify:playlist:a", 3),
    { type: "folder", name: "F", items: [pl("B", "spotify:playlist:b", 4), { type: "folder", items: [pl("C", "spotify:playlist:c", 5)] }] },
    pl("D", "spotify:playlist:d", 6),
    null,
    { type: "other", uri: "x" },
  ]);
  assert.deepStrictEqual(out.map((p) => p.name), ["A", "B", "C", "D"]);
  assert.strictEqual(out[2].count, 5);
  assert.deepStrictEqual(h.flattenRootlist(undefined), []);
});

test("recentItems picks the five newest played, playlists and albums only", () => {
  const contents = [];
  for (let i = 0; i < 7; i++) contents.push(pl("P" + i, "spotify:playlist:" + i, 10 + i, { lastPlayedAt: new Date(1000 + i * 1000).toISOString() }));
  contents.push(al("Alb", "spotify:album:z", "Band", { lastPlayedAt: 9e12 }));
  contents.push(pl("Never", "spotify:playlist:n", 1));
  contents.push({ type: "artist", uri: "spotify:artist:q", name: "Q", lastPlayedAt: 9e12 });
  const out = h.recentItems(contents);
  assert.strictEqual(out.length, 5);
  assert.deepStrictEqual(out[0], { kind: "recent", name: "Alb", sub: "Band", count: 0, uri: "spotify:album:z" });
  assert.deepStrictEqual(out.slice(1).map((r) => r.name), ["P6", "P5", "P4", "P3"]);
  assert.strictEqual(out[1].count, 16);
  assert.strictEqual(out[1].sub, "");
});

test("albumItems keeps albums with the first artist, count 0", () => {
  assert.deepStrictEqual(h.albumItems([pl("P", "spotify:playlist:p", 1), al("Alb", "spotify:album:a", "Band")]), [
    { kind: "album", name: "Alb", sub: "Band", count: 0, uri: "spotify:album:a" },
  ]);
});

test("likedItem needs a user name", () => {
  assert.deepStrictEqual(h.likedItem(596, "me"), { kind: "liked", name: "Liked Songs", sub: "", count: 596, uri: "spotify:user:me:collection" });
  assert.strictEqual(h.likedItem(5, undefined), null);
  assert.strictEqual(h.likedItem(5, ""), null);
});

test("clipBytes cuts on a character boundary", () => {
  assert.strictEqual(h.clipBytes("abcdef", 4), "abcd");
  assert.strictEqual(h.clipBytes("h\u00e9llo", 2), "h"); // the accented letter is 2 bytes
  assert.strictEqual(h.clipBytes("h\u00e9llo", 3), "h\u00e9");
  assert.strictEqual(h.clipBytes("\u{1F3B5}\u{1F3B5}", 7), "\u{1F3B5}");
  assert.strictEqual(h.clipBytes("\u65e5\u672c", 5), "\u65e5");
  assert.strictEqual(h.byteLen("\u65e5a"), 4);
});

test("assembleLibrary orders sections, clips text and omits missing ones", () => {
  const long = "x".repeat(100);
  const items = h.assembleLibrary(
    [{ kind: "recent", name: "R", sub: "", count: 1, uri: "u:r" }],
    { kind: "liked", name: "Liked Songs", sub: "", count: 9, uri: "u:l" },
    [{ kind: "playlist", name: long, sub: "", count: 2, uri: "u:p" }],
    [{ kind: "album", name: "A", sub: long, count: 0, uri: "u:a" }]
  );
  assert.deepStrictEqual(items.map((i) => i.kind), ["recent", "liked", "playlist", "album"]);
  assert.strictEqual(items[2].name.length, 64);
  assert.strictEqual(items[3].sub.length, 40);
  assert.deepStrictEqual(h.assembleLibrary(null, null, null, null), []);
});

test("assembleLibrary caps at 300 items and under 60000 bytes", () => {
  const many = Array.from({ length: 500 }, (_, i) => ({ kind: "playlist", name: "P" + i, sub: "", count: i, uri: "spotify:playlist:" + i }));
  const capped = h.assembleLibrary([], null, many, []);
  assert.strictEqual(capped.length, 300);
  assert.strictEqual(capped[299].name, "P299");

  const fat = Array.from({ length: 300 }, (_, i) => ({ kind: "playlist", name: "\u65e5".repeat(40) + i, sub: "", count: 0, uri: "spotify:playlist:" + "u".repeat(200) + i }));
  const out = h.assembleLibrary([], null, fat, []);
  assert.ok(out.length < 300 && out.length > 100);
  assert.ok(Buffer.byteLength(JSON.stringify({ type: "library", items: out })) < 60000);
  assert.strictEqual(out[out.length - 1].uri, fat[out.length - 1].uri);
});

test("libraryKey ignores recents and counts, sees renames and reorders", () => {
  const base = [
    { kind: "recent", name: "R", sub: "", count: 1, uri: "u:r" },
    { kind: "liked", name: "Liked Songs", sub: "", count: 5, uri: "u:l" },
    { kind: "playlist", name: "P", sub: "", count: 3, uri: "u:p" },
  ];
  const k = h.libraryKey(base);
  const moved = [{ kind: "recent", name: "Other", sub: "", count: 9, uri: "u:o" }, { ...base[1], count: 6 }, { ...base[2], count: 4 }];
  assert.strictEqual(h.libraryKey(moved), k);
  assert.notStrictEqual(h.libraryKey([base[0], base[1], { ...base[2], name: "P2" }]), k);
  assert.notStrictEqual(h.libraryKey([base[2], base[1]]), k);
});

test("mapTrack reads the playlist shape and the album query shape", () => {
  assert.deepStrictEqual(h.mapTrack({ name: "S", artists: [{ name: "A" }, { name: "B" }], duration: { milliseconds: 1234 } }), { title: "S", artist: "A", durationMs: 1234 });
  assert.deepStrictEqual(
    h.mapTrack({ track: { name: "T", artists: { items: [{ profile: { name: "Z" } }] }, duration: { totalMilliseconds: 99 } } }),
    { title: "T", artist: "Z", durationMs: 99 }
  );
  assert.strictEqual(h.mapTrack({}), null);
  assert.strictEqual(h.mapTrack(null), null);
  assert.deepStrictEqual(h.mapTrack({ name: "N" }), { title: "N", artist: "", durationMs: 0 });
});

test("parsePage reads a playlist page", () => {
  assert.deepStrictEqual(h.parsePage({ items: [{ name: "S", artists: [{ name: "A" }], duration: { milliseconds: 5 } }], totalLength: 40 }), {
    total: 40,
    tracks: [{ title: "S", artist: "A", durationMs: 5 }],
  });
  assert.strictEqual(h.parsePage({}), null);
});

test("parseAlbumTracks reads both plausible shapes and refuses others", () => {
  const t = { track: { name: "T", artists: { items: [{ profile: { name: "Z" } }] }, duration: { totalMilliseconds: 7 } } };
  const want = { total: 12, tracks: [{ title: "T", artist: "Z", durationMs: 7 }] };
  assert.deepStrictEqual(h.parseAlbumTracks({ data: { albumUnion: { tracksV2: { totalCount: 12, items: [t] } } } }), want);
  assert.deepStrictEqual(h.parseAlbumTracks({ data: { albumUnion: { tracks: { totalCount: 12, items: [t] } } } }), want);
  assert.deepStrictEqual(h.parseAlbumTracks({ tracks: { totalCount: 12, items: [t] } }), want);
  assert.strictEqual(h.parseAlbumTracks({ data: { albumUnion: {} } }), null);
  assert.strictEqual(h.parseAlbumTracks(null), null);
});

test("listSource tells liked, album and playlist addresses apart", () => {
  assert.strictEqual(h.listSource("spotify:user:me:collection", "me"), "liked");
  assert.strictEqual(h.listSource("spotify:user:me:collection", ""), "playlist");
  assert.strictEqual(h.listSource("spotify:album:a", "me"), "album");
  assert.strictEqual(h.listSource("spotify:playlist:p", "me"), "playlist");
});

test("validateListArg checks the address against the last library and clamps", () => {
  const lib = [{ uri: "spotify:playlist:p" }, { uri: "spotify:album:a" }];
  assert.deepStrictEqual(h.validateListArg("tracks", { uri: "spotify:playlist:p", offset: 20, limit: 10 }, lib), { ok: true, uri: "spotify:playlist:p", offset: 20, limit: 10 });
  assert.strictEqual(h.validateListArg("tracks", { uri: "spotify:playlist:p", limit: 500 }, lib).limit, 50);
  assert.strictEqual(h.validateListArg("tracks", { uri: "spotify:playlist:p", limit: 0 }, lib).limit, 1);
  assert.strictEqual(h.validateListArg("tracks", { uri: "spotify:playlist:p" }, lib).offset, 0);
  assert.deepStrictEqual(h.validateListArg("tracks", { uri: "spotify:playlist:zzz" }, lib), { ok: false, error: "unknown list" });
  assert.deepStrictEqual(h.validateListArg("tracks", { uri: "spotify:playlist:p" }, null), { ok: false, error: "unknown list" });
  assert.strictEqual(h.validateListArg("tracks", { uri: "spotify:playlist:p", offset: -1 }, lib).ok, false);
  assert.strictEqual(h.validateListArg("tracks", { uri: "spotify:playlist:p", limit: "5" }, lib).ok, false);
  assert.strictEqual(h.validateListArg("tracks", "spotify:playlist:p", lib).error, "bad argument");
  assert.strictEqual(h.validateListArg("playList", { uri: "spotify:album:a", index: 3 }, lib).index, 3);
  assert.strictEqual(h.validateListArg("playList", { uri: "spotify:album:a" }, lib).index, -1);
  assert.strictEqual(h.validateListArg("playList", { uri: "spotify:album:a", index: -4 }, lib).index, -1);
  assert.strictEqual(h.validateListArg("playList", { uri: "spotify:album:a", index: 1.5 }, lib).ok, false);
});

test("withTimeout passes results and errors through and rejects when it hangs", async () => {
  assert.strictEqual(await h.withTimeout(Promise.resolve(5), 50), 5);
  await assert.rejects(h.withTimeout(Promise.reject(new Error("boom")), 50), /boom/);
  await assert.rejects(h.withTimeout(new Promise(() => {}), 20), /timeout/);
});

test("constants", () => {
  assert.deepStrictEqual(h.PORTS, [47611, 47612, 47613, 47614, 47615]);
  assert.strictEqual(h.PROTO, 1);
});

test("the file has no dynamic code and no URL but ws://127.0.0.1", () => {
  const src = fs.readFileSync(path.join(__dirname, "wowify.js"), "utf8");
  for (const bad of ["eval(", "new Function", "innerHTML", "http://", "https://", "import("]) {
    assert.ok(!src.includes(bad), "wowify.js must not contain " + bad);
  }
  for (const m of src.matchAll(/\b[a-z]+:\/\/[^"'\s]*/g)) {
    assert.ok(m[0].startsWith("ws://127.0.0.1"), "unexpected URL " + m[0]);
  }
});
