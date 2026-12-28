// Deterministic cuts that are hard to time in the real browser. The browser
// suite exercises a live sender and a separate screen against SQLite.
const { test } = require("node:test");
const assert = require("node:assert/strict");

const studio = import("../../radio/site/studio_frame.mjs");
const scenes = import("../../radio/site/auto_scenes/director.mjs");
const t = en => en;
const track = {
  channel: "main", station: "Station", name: "A", programme: "Early", host: "Guest",
  state: "live", kind: "track", title: "Spoken words", byline: "Band",
  start: 20, now: 25, end: 40, until: 30,
};

test("an earlier programme cut removes the song, the host and the previous show's title", async () => {
  const { programmeClock } = await studio;
  const { direct } = await scenes;
  const read = programmeClock(track, "main", 500, t);
  const onAir = read(1500);
  assert.equal(direct(onAir, t).plate, "vinyl");
  assert.equal(onAir.labels.progress, 6 / 20);
  const joined = programmeClock({ ...track, now: 26 }, "main", 9000, t);
  assert.deepEqual(joined(9000), onAir);
  const cut = read(5500);
  assert.equal(cut.state, "waiting");
  assert.equal(cut.labels.tag, "");
  assert.equal(cut.labels.byline, "");
  assert.equal(cut.labels.programme, "");
  assert.equal(cut.labels.progress, null);
  assert.notEqual(cut.labels.title, track.title);
  assert.notEqual(direct(cut, t).plate, direct(onAir, t).plate);
});

test("station kind wins over title and a future or unknown cue cannot impersonate a song", async () => {
  const { programmeClock } = await studio;
  const { direct } = await scenes;
  const frame = fields => programmeClock({ ...track, ...fields }, "main", 0, t)(0);
  assert.equal(direct(frame({ kind: "stage" }), t).plate, "rain");
  assert.equal(direct(frame({ kind: "spot" }), t).plate, "tide");
  assert.equal(direct(frame({ kind: "future" }), t), null);
  assert.equal(direct(frame({ state: "future" }), t), null);
  assert.notEqual(frame({ now: 19 }).labels.title, track.title);
  assert.notEqual(frame({ state: "off" }).labels.title, track.title);
  assert.throws(() => frame({ channel: "cinema" }), RangeError);
  assert.throws(() => frame({ now: Infinity }), RangeError);
  assert.throws(() => frame({ end: track.start }), RangeError);
});

test("disconnect drops even an old response that already started parsing", async context => {
  const { follow } = await studio;
  const reading = Promise.withResolvers();
  const packet = Promise.withResolvers();
  let signal;
  context.mock.method(globalThis, "fetch", async (_url, options) => {
    signal = options.signal;
    return { ok: true, json: () => { reading.resolve(); return packet.promise; } };
  });
  const paints = [];
  const detach = follow("/studio/program/now?ch=main", data => paints.push(data), error => paints.push(error));
  await reading.promise;
  detach();
  packet.resolve(track);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(signal.aborted, true);
  assert.deepEqual(paints, []);
});
