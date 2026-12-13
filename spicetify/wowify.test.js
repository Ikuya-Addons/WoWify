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
