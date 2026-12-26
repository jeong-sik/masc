// What the station plays itself: files, notices, signals and stand-ins for a song.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const {
  flush, media, mount, receiver, speech, voice, song, station, bridge, track, declaredVideo, apple,
  tabSession, original, withOriginal, checkingSong, announcedSong, timedReceiver, ordinary, withPromos,
  relaySong,
} = require("./fixture.cjs");

test("an expired relay recording requests a fresh programme once without a click", async () => {
  let reads = 0;
  const r = receiver({ fetch: async () => ({ ok: false, status: 404 }) });
  r.radio.setOnProviderRetry(() => { reads++; });
  for (const now of [100, 101, 102]) {
    r.radio.sync(bridge(now));
    await flush();
    assert.equal(reads, 1);
  }
  r.radio.sync(bridge(110, "next"));
  await flush();
  assert.equal(reads, 2);
  r.radio.sync(station(111, song(1)));
  assert.deepEqual(r.audio.plays, [1]);
  r.radio.stop();
});

test("reconnecting after Apple playback failed retries Apple Music in automatic mode", async t => {
  let plays = 0;
  const { radio, audio, advance } = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true, authorize() {}, stop() {}, setQueue() {}, seekToTime() {},
      async play() { if (++plays === 1) throw Error("unavailable"); },
    }) },
  });
  t.after(() => radio.stop());
  radio.setCapabilities({ apple_music: true });
  await radio.connectAppleMusic();
  radio.sync(announcedSong(118));
  await flush();
  await flush();
  assert.equal(plays, 1);
  assert.deepEqual(audio.plays, [0]);
  advance(4);
  audio.currentTime = 4;
  assert.equal(await radio.connectAppleMusic(), true);
  await flush();
  assert.equal(plays, 2);
});

test("a visible deck recovers its meter even when the browser delivers only one return frame", async t => {
  const pending = [];
  const { radio, audio, elements, advance } = receiver({
    requestAnimationFrame(fn) { pending.push(fn); return 1; },
  }, { visibility: "visible" });
  t.after(() => radio.stop());
  audio.readyState = 4;
  radio.sync(announcedSong(118));
  await flush();
  audio.currentTime = 24;
  advance(24);
  radio.onVisible();
  audio.paused = true;
  pending.shift()(); // the single frame runs while the old deck is paused
  assert.equal(elements["vu-mode"].textContent, "VU IDLE");
  audio.play = async function () {
    this.paused = false;
    return media().play.call(this);
  };
  radio.sync(announcedSong(94));
  await flush();
  assert.equal(elements["vu-mode"].textContent, "VU LIVE");
  assert.deepEqual(audio.plays, [0, 24]);
  assert.equal(pending.length, 1);
  radio.toggleTune();
  assert.equal(elements["vu-mode"].textContent, "VU OFF");
});

test("a visible time update reads real levels and a paused or hidden deck stays quiet", async t => {
  const { radio, audio, elements, readMeter } = receiver({}, { visibility: "visible" });
  t.after(() => radio.stop());
  audio.readyState = 4;
  radio.sync(announcedSong(118));
  await flush();
  audio.paused = true;
  assert.equal(readMeter(0.5).mode, "VU IDLE");
  audio.paused = false;
  audio.timeupdate();
  assert.equal(elements["vu-db"].textContent, "-6 dBFS");
  audio.paused = true;
  audio.timeupdate();
  assert.equal(elements["vu-mode"].textContent, "VU IDLE");
  assert.deepEqual(audio.plays, [0]);
  const hidden = receiver({}, { visibility: "hidden" });
  t.after(() => hidden.radio.stop());
  hidden.audio.readyState = 4;
  hidden.radio.sync(announcedSong(118));
  await flush();
  const initial = hidden.elements["vu-mode"].textContent;
  assert.notEqual(initial, "VU LIVE");
  hidden.audio.timeupdate();
  assert.equal(hidden.elements["vu-mode"].textContent, initial);
});

test("a stalled frame cannot leave stale levels at the interval cut or across a voice", async t => {
  const timers = new Map();
  const { radio, audio, elements, decodes, starts, advance, readMeter } = receiver({
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  }, { visibility: "visible" });
  t.after(() => radio.stop());
  audio.readyState = 4;
  radio.sync(announcedSong(15));
  await flush();
  assert.equal(readMeter(0.25).mode, "VU LIVE");
  advance(15);
  [...timers].find(([, ms]) => ms === 15000)[0]();
  assert.equal(elements["vu-mode"].textContent, "VU IDLE");
  radio.sync({ state: "live", playing: voice(32, 0) });
  await flush();
  decodes.shift()(speech(32));
  await flush();
  assert.equal(elements["vu-db"].textContent, "-12 dBFS");
  readMeter(0.5);
  elements["vu-db"].textContent = "previous";
  radio.refreshStalledMeter();
  assert.equal(elements["vu-db"].textContent, "previous");
  advance(1);
  radio.refreshStalledMeter();
  assert.equal(elements["vu-db"].textContent, "-6 dBFS");
  starts[0].source.onended();
  assert.equal(elements["vu-mode"].textContent, "VU IDLE");
  assert.equal(elements["vu-db"].textContent, "—");
});

test("a pending station check never opens an Apple card before an announced recording", async t => {
  for (const choice of ["station", "auto"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    r.listening.select(choice);
    const next = announcedSong(110);
    r.radio.sync(checkingSong(111));
    await flush();
    assert.equal(r.embed.children.length, 0, choice);
    assert.deepEqual(r.audio.plays, []);
    r.radio.sync(next);
    await flush();
    assert.equal(r.audio.src, original.audio_url);
    assert.deepEqual(r.audio.plays, [0]);
    assert.equal(r.embed.children.length, 0);
  }
});

test("a confirmed miss or explicit service choice releases the pending station check", async t => {
  for (const action of ["miss", "switch"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    r.listening.select("station");
    const next = apple("123");
    r.radio.sync({ ...next, playing: { ...next.playing, station_music_pending: true } });
    await flush();
    assert.equal(r.embed.children.length, 0);
    if (action === "switch") r.listening.select("apple_music");
    else r.radio.sync(next);
    await flush();
    assert.match(r.embed.children[0].src, /apple/);
  }
});

test("a pending scan keeps local masters, connected automatic choices and a short cut", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  const next = announcedSong(4);
  const checking = checkingSong(5).playing;
  assert.equal(r.listening.choose(checking, { apple: true }).provider, "apple_music");
  r.listening.select("station");
  const track = { ...checking.track, alternatives: [{ audio_url: "/track/local:abcdefgh" }] };
  assert.equal(r.listening.choose({ ...checking, track }, {}).track.audio_url, "/track/local:abcdefgh");
  r.radio.sync({ ...next, playing: checking });
  await flush();
  assert.equal(r.embed.children.length, 0);
  r.radio.sync(next);
  assert.ok(r.signals.length);
  assert.equal(r.embed.children.length, 0);
});

test("a recheck preserves a station notice across focus and only resumes a confirmed file", async t => {
  for (const action of ["pause", "refresh", "change"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    r.listening.select("station");
    r.radio.sync(announcedSong(40));
    await flush();
    r.advance(12);
    r.audio.currentTime = 12;
    if (action !== "refresh") {
      r.audio.paused = true;
      r.radio.onVisible();
      r.audio.paused = false;
    }
    r.radio.sync(checkingSong(28), 0, { force: true });
    r.radio.sync(checkingSong(27));
    await flush();
    assert.deepEqual(r.audio.plays, [0]);
    const resolved = announcedSong(26);
    if (action === "change") resolved.playing.announced_interval.audio_url = "/interval/" + "b".repeat(64) + ".mp3";
    r.radio.sync(resolved);
    await flush();
    assert.deepEqual(r.audio.plays, action === "refresh" ? [0] : [0, action === "pause" ? 12 : 0], action);
  }
});

test("a pending check drops a withdrawn local alternative and handles local failure", async t => {
  for (const action of ["withdraw", "error"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    r.listening.select("station");
    const local = { audio_url: "/track/local:abcdefgh" };
    const extra = { track: { apple_song: "111", alternatives: [local] } };
    r.radio.sync(checkingSong(80, extra));
    await flush();
    r.radio.sync(checkingSong(75, action === "withdraw" ? undefined : extra));
    if (action === "withdraw") assert.equal(r.audio.onended, null);
    else r.audio.onerror();
    await flush();
    r.radio.sync(announcedSong(74, action === "withdraw" ? {} : extra));
    await flush();
    assert.deepEqual(r.audio.plays, [40, 0], action);
    assert.equal(r.elements.hear.hidden, true);
  }
});

test("an in-progress station signal keeps its cut through a slow check", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  r.listening.select("station");
  r.radio.sync(announcedSong(5));
  const tones = [...r.signals];
  r.advance(1);
  r.radio.sync(checkingSong(4));
  assert.ok(tones.length && tones.every(tone => !tone.disconnected));
  r.radio.sync(announcedSong(3));
  assert.equal(r.signals.length, tones.length);
});

test("a failed alternate advances only to another declared source for the same recording", () => {
  const { radio, listening } = receiver();
  const { playing } = withOriginal(apple("123"));
  const first = "a".repeat(11);
  const second = "b".repeat(11);
  playing.track.alternatives = [...declaredVideo(first), ...declaredVideo(second)];
  const ready = { apple: false };
  assert.equal(listening.choose(playing, ready).track.video, first);
  assert.equal(listening.failed(), true);
  assert.equal(listening.choose(playing, ready).track.video, second);
  assert.equal(listening.failed(), true);
  assert.equal(listening.choose(playing, ready).provider, "station");
  radio.stop();
});

test("a manual station break waits for the listener and starts at its announcement", async () => {
  const { radio, audio, listening, advance, embed } = receiver();
  const state = apple("111");
  state.playing.announced_interval = { ...original, manual_only: true, music_after: 6 };
  radio.sync(state);
  assert.deepEqual(audio.plays, []);
  assert.ok(embed.children.length);
  advance(35);
  listening.select("station");
  await flush();
  assert.equal(audio.src, original.audio_url);
  assert.deepEqual(audio.plays, [0]);
  assert.equal(audio.currentTime, 0);
  audio.readyState = 4;
  advance(12);
  audio.currentTime = 12;
  radio.onVisible();
  radio.sync({ ...state, playing: { ...state.playing, elapsed: 49, remaining: 71 } });
  assert.equal(audio.currentTime, 12);
  assert.deepEqual(audio.plays, [0]);
  radio.sync({ state: "live", playing: voice(10, 0) });
  assert.equal(audio.loop, false);
  radio.stop();
});

test("an approved outage recording announces itself only after the equivalent song fails", async () => {
  const { audio, radio, advance } = receiver();
  const state = apple("111");
  state.playing.announced_interval = { ...original, manual_only: false, music_after: 6 };
  state.playing.track.alternatives = [{ audio_url: "/track/local:" + "f".repeat(64) }];
  radio.sync(state);
  await flush();
  assert.notEqual(audio.src, original.audio_url);
  advance(12);
  audio.onerror();
  await flush();
  assert.equal(audio.src, original.audio_url);
  assert.deepEqual(audio.plays, [2, 0]);
  assert.equal(audio.currentTime, 0);
  radio.stop();
});

test("a short station join stays local and hands off at the scheduled cut", async t => {
  const scripts = [];
  const r = timedReceiver({
    location: { origin: "https://radio.test", protocol: "https:" },
    localStorage: { getItem: k => k === "masc.radio.player.v1" ? "station" : null },
    document: {
      getElementById: id => id === "yt-stage" ? mount() : null,
      createElement: mount, head: { appendChild(node) { scripts.push(node.src); } },
    },
  });
  t.after(() => r.radio.stop());
  const item = announcedSong(7, { track: { video: "B".repeat(11) } });
  let ended = 0;
  r.radio.setOnTrackEnded(() => { ended++; });
  // The original poll had time for the notice. Opening the receiver used the difference.
  r.radio.sync(item, 1);
  await flush();
  assert.equal(r.radio.youtubePlayback(), null);
  assert.deepEqual(scripts, []);
  assert.deepEqual(r.audio.plays, []);
  assert.ok(r.signals.length > 0);
  assert.ok(r.signals.every(s => s.to.to === r.mixer.input("station")));
  const before = r.signals.length;
  r.advance(2);
  r.radio.sync(announcedSong(4, { track: item.playing.track }));
  assert.equal(r.signals.length, before);
  assert.equal(r.elements.hear.hidden, true);
  r.advance(4);
  r.fire(4000);
  assert.equal(ended, 1);
  assert.ok(r.signals.every(s => s.disconnected));
  r.radio.sync({ state: "live", playing: voice(12, 0) });
  await flush();
  r.decodes[0](speech(12));
  await flush();
  assert.equal(r.starts[0].offset, 0);
});

test("a revised short cut extends the audible signal even after the old tones ended", t => {
  for (const delay of [0.5, 1.5]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    r.listening.select("station");
    r.radio.sync(announcedSong(1));
    const old = new Set(r.signals);
    r.advance(delay);
    r.radio.sync(announcedSong(5));
    const count = r.signals.length;
    r.advance(1);
    r.radio.sync(announcedSong(4));
    assert.equal(r.signals.length, count);
    const end = delay + 5;
    assert.ok(r.signals.some(s => !s.disconnected && s.at <= r.context.currentTime
      && (delay < 1 || !old.has(s)) && s.until === end
      && s.to.gain.events.some(([value, at]) => value === 0 && at === end)
      && !s.to.gain.events.some(([value, at]) => value === 0 && at > s.at && at < end)),
      "signal should reach the new cut after " + delay + " seconds");
    r.advance(4);
    r.fire(4000);
    assert.ok(r.signals.every(s => s.disconnected));
  }
});

test("a late local error uses the short station signal when its backup notice no longer fits", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  r.listening.select("station");
  const track = { audio_url: "/track/local:" + "c".repeat(64) };
  r.audio.readyState = 0;
  r.radio.sync(announcedSong(8, { track }));
  r.advance(3);
  r.audio.onerror();
  await flush();
  assert.ok(r.signals.some(s => !s.disconnected && s.until === 8));
  const count = r.signals.length;
  r.radio.sync(announcedSong(5, { track }));
  assert.equal(r.signals.length, count);
  assert.equal(r.elements.hear.hidden, true);
  assert.deepEqual(r.audio.plays, []);
  r.advance(5);
  r.fire(5000);
  assert.ok(r.signals.every(s => s.disconnected));
});

test("a blocked station signal offers a gesture until unlock or cut and never replays expired audio", async t => {
  for (const action of ["unlock", "resume", "expire"]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    r.listening.select("station");
    let ended = 0;
    r.radio.setOnTrackEnded(() => { ended++; });
    r.context.state = "suspended";
    let release;
    const pending = new Promise(resolve => { release = resolve; });
    r.context.resume = () => action === "unlock" ? Promise.reject({ name: "NotAllowedError" }) : pending;
    r.radio.sync(announcedSong(5));
    await flush();
    assert.equal(r.elements.hear.hidden, false, action);
    if (action !== "resume") {
      r.radio.unmuteNow();
      await flush();
      assert.equal(r.elements.hear.hidden, false, "the browser still blocks this gesture");
    }
    if (action !== "expire") {
      r.advance(2);
      if (action === "unlock") {
        r.context.resume = async () => { r.context.state = "running"; };
        r.radio.unmuteNow();
      } else {
        r.context.state = "running";
        release();
      }
      await flush();
      assert.equal(r.elements.hear.hidden, true);
      assert.ok(r.signals.some(s => !s.disconnected && s.until === r.context.currentTime + 3));
      r.advance(3);
      r.fire(action === "unlock" ? 3000 : 5000);
    } else {
      r.advance(5);
      r.fire(5000);
      assert.equal(r.elements.hear.hidden, true);
      r.context.state = "running";
      release();
      await flush();
    }
    assert.equal(ended, 1);
    assert.ok(r.signals.every(s => s.disconnected));
    assert.equal(r.elements.hear.hidden, true);
  }
});

test("a delayed station introduction can yield to the local signal without launching the original", async t => {
  for (const wait of ["metadata", "play"]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    let release;
    r.listening.select("station");
    if (wait === "metadata") r.audio.readyState = 0;
    else r.audio.play = () => new Promise(resolve => { release = resolve; });
    r.radio.sync(announcedSong(8));
    await flush();
    r.advance(3);
    if (release) release();
    else r.audio.loadedmetadata();
    await flush();
    assert.equal(r.embed.children.length, 0);
    assert.ok(r.signals.length, wait);
    assert.equal(r.elements.hear.hidden, true);
    r.listening.select("apple_music");
    await flush();
    assert.ok(r.embed.children.length);
    assert.ok(r.signals.every(s => s.disconnected));
  }
});

test("a station signal yields to an extended slot and cannot outlive Stop or a new channel", async t => {
  for (const action of ["extend", "stop", "channel"]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    let ended = 0;
    r.radio.setOnTrackEnded(() => { ended++; });
    r.listening.select("station");
    r.radio.sync({ ...announcedSong(3), channel: { id: "main" } });
    assert.ok(r.signals.length);
    const old = [...r.timers].find(([, ms]) => ms === 3000)[0];
    if (action === "stop") r.radio.toggleTune();
    else r.radio.sync({ ...announcedSong(20), channel: { id: action === "channel" ? "other" : "main" } });
    await flush();
    assert.ok(r.signals.every(s => s.disconnected));
    assert.deepEqual(r.audio.plays, action === "stop" ? [] : [0]);
    old();
    assert.equal(ended, 0);
  }
});

test("a matching station master still plays near the cut", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  r.listening.select("station");
  const local = "/track/local:" + "c".repeat(64);
  r.radio.sync(announcedSong(5, { track: { apple_song: "111", alternatives: [{ audio_url: local }] } }));
  await flush();
  assert.equal(r.audio.src, local);
  assert.deepEqual(r.audio.plays, [115]);
  assert.equal(r.signals.length, 0);
});

test("a disconnected receiver can finish only the announced interval already playing", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  let ends = 0;
  r.radio.setOnTrackEnded(() => { ends++; });
  const first = announcedSong(58);
  r.radio.sync(first);
  await flush();
  r.audio.currentTime = 15;
  r.advance(15);
  assert.equal(r.radio.keepStationAudio(), true);
  assert.equal(r.radio.keepStationAudio(), true);
  assert.deepEqual(r.audio.plays, [0]);
  r.listening.select("apple_music");
  assert.equal(r.embed.children.length, 0);
  r.advance(43);
  r.fire(58000);
  assert.equal(ends, 1);
  assert.equal(r.audio.onended, null);
  assert.equal(r.radio.keepStationAudio(), false);
  r.radio.sync(apple("222"));
  await flush();
  assert.match(r.embed.children[0].src, /song\/222/);
});

test("recovery refreshes the cut without replaying the station announcement", async t => {
  const r = timedReceiver();
  r.audio.readyState = 4;
  t.after(() => r.radio.stop());
  r.radio.sync(announcedSong(90));
  await flush();
  r.advance(20);
  r.audio.currentTime = 20;
  assert.ok(r.radio.keepStationAudio());
  r.radio.sync(announcedSong(70), 0, { force: true });
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  r.radio.sync({ state: "off_air" });
  assert.equal(r.audio.onended, null);
  assert.equal(r.radio.keepStationAudio(), false);
});

test("a delayed offline cut runs before returning to the tab or raising the volume", async t => {
  for (const resume of [r => r.unmuteNow(), r => r.onVisible(), r => r.setVolume(70), r => r.toggleMute()]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    let ends = 0;
    r.radio.setOnTrackEnded(() => { ends++; });
    r.radio.sync(announcedSong(20));
    await flush();
    r.advance(2);
    r.radio.toggleMute();
    assert.ok(r.radio.keepStationAudio());
    r.advance(19);
    resume(r.radio);
    assert.equal(ends, 1);
    assert.equal(r.audio.onended, null);
    assert.equal(r.radio.keepStationAudio(), false);
  }
});

test("a stalled station file rejoins at its own position after an outage", async t => {
  for (const checking of [false, true]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    r.audio.readyState = 4;
    r.radio.sync(announcedSong(90));
    await flush();
    r.advance(15);
    r.audio.currentTime = 15;
    assert.ok(r.radio.keepStationAudio());
    r.audio.readyState = 1;
    r.advance(5);
    r.radio.sync(checking ? checkingSong(70) : announcedSong(70), 0, { force: true });
    if (checking) {
      await flush();
      assert.deepEqual(r.audio.plays, [0]);
      r.advance(3);
      r.radio.sync(announcedSong(67));
    }
    await flush();
    assert.deepEqual(r.audio.plays, [0, 15]);
  }
});

test("a missing station snapshot never grants a new start or preserves other decks", async t => {
  for (const item of [announcedSong(68), withOriginal(apple("111")),
    track("local", { audio_url: "/track/local:" + "e".repeat(64) }), apple("111")]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    r.radio.sync(item);
    assert.equal(r.radio.keepStationAudio(), false);
    await flush();
    if (item.playing.announced_interval) r.audio.paused = true;
    assert.equal(r.radio.keepStationAudio(), false);
  }
});

test("a revised cut controls the pending disclosure and retires the previous timer", async () => {
  for (const pending of ["metadata", "play", "none"]) {
    const timers = new Map();
    const { radio, audio, advance } = receiver({
      setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    });
    let release;
    audio.readyState = pending === "metadata" ? 0 : 4;
    if (pending === "play") audio.play = () => new Promise(resolve => { release = resolve; });
    const waiting = pending !== "none";
    const first = waiting ? 118 : 10;
    radio.sync(announcedSong(first));
    await flush();
    const old = [...timers].find(([, ms]) => ms === first * 1000)[0];
    advance(1);
    if (!waiting) radio.onVisible();
    radio.sync(announcedSong(waiting ? 8 : 50));
    advance(3);
    if (pending === "metadata") audio.loadedmetadata();
    if (release) release();
    await flush();
    if (waiting) {
      assert.deepEqual(audio.plays, []);
      assert.equal(audio.onended, null);
    } else {
      assert.deepEqual(audio.plays, [0]);
      old();
      assert.equal(typeof audio.onended, "function");
      const latest = [...timers].find(([, ms]) => ms === 50000);
      assert.ok(latest);
      advance(47);
      latest[0]();
      assert.equal(audio.onended, null);
    }
    radio.stop();
  }
});

test("keep unlocks immediately when a playable original arrives in automatic mode", async t => {
  const { radio, audio, advance } = receiver();
  t.after(() => radio.stop());
  radio.sync(announcedSong(118));
  await flush();
  advance(1);
  audio.currentTime = 1;
  radio.sync(announcedSong(117), 0, { force: true });
  const incoming = announcedSong(117);
  incoming.playing.track.alternatives = [{ audio_url: "/track/local:" + "f".repeat(64) }];
  radio.sync(incoming);
  assert.deepEqual(audio.plays, [0, 3]);
});

test("a paused listener resumes a disclosed interval only on the same slot and approval", async t => {
  for (const change of ["same", "new", "withdrawn", "early"]) {
    const { radio, audio, advance, listening } = receiver();
    t.after(() => radio.stop());
    listening.select("station");
    radio.sync(announcedSong(40));
    await flush();
    const at = change === "early" ? 3 : 35;
    advance(at);
    audio.currentTime = at;
    audio.readyState = 4;
    audio.paused = true;
    radio.onVisible();
    audio.paused = false;
    const current = announcedSong(40 - at);
    if (change === "new") current.playing.id = "222";
    if (change === "withdrawn") delete current.playing.announced_interval;
    radio.sync(current);
    await flush();
    assert.deepEqual(audio.plays, ["same", "early"].includes(change) ? [0, at] : [0], change);
  }
});

test("a pause or player selection between return and the live response survives the next poll", async t => {
  for (const event of ["pause", "choose", "both"]) {
    const { radio, audio, listening, advance } = receiver();
    t.after(() => radio.stop());
    radio.sync(announcedSong(118));
    await flush();
    advance(35);
    audio.currentTime = 35;
    audio.readyState = 4;
    if (event === "both") audio.paused = true;
    radio.onVisible();
    if (event === "pause") audio.paused = true;
    else listening.select("apple_music");
    radio.sync(announcedSong(83));
    await flush();
    radio.sync(announcedSong(82));
    assert.deepEqual(audio.plays, event === "pause" ? [0, 35] : [0], event);
    if (event !== "pause") assert.equal(audio.onended, null);
  }
});

test("a local recording paused after visibilitychange rejoins at the fresh position", async t => {
  const { radio, audio, advance } = receiver();
  t.after(() => radio.stop());
  const state = track("main", { audio_url: "/track/local:" + "e".repeat(64) });
  radio.sync(state);
  await flush();
  advance(35);
  audio.readyState = 4;
  radio.onVisible();
  audio.paused = true;
  radio.sync({ ...state, playing: { ...state.playing, elapsed: 37 } });
  await flush();
  assert.deepEqual(audio.plays, [2, 37]);
});

test("the same song in another channel requires a new announcement", async t => {
  const { radio, audio, advance } = receiver();
  t.after(() => radio.stop());
  radio.sync({ ...announcedSong(118), channel: { id: "main" } });
  await flush();
  advance(10);
  audio.currentTime = 10;
  radio.sync({ ...announcedSong(108), channel: { id: "cinema" } });
  await flush();
  assert.deepEqual(audio.plays, [0, 0]);
});

test("polls during a paused deck reload retain just the heard part of the introduction", async t => {
  const { radio, advance, audio } = receiver();
  t.after(() => radio.stop());
  radio.sync(announcedSong(40));
  await flush();
  advance(34);
  audio.currentTime = 34;
  audio.paused = true;
  radio.onVisible();
  audio.paused = false;
  audio.readyState = 0;
  radio.sync(announcedSong(6));
  advance(1);
  radio.sync(announcedSong(5));
  audio.readyState = 4;
  audio.loadedmetadata();
  await flush();
  assert.deepEqual(audio.plays, [0, 34]);
});

test("a failed original is not retried when the announcement no longer fits", async t => {
  const { radio, audio, advance } = receiver();
  t.after(() => radio.stop());
  const state = announcedSong(10, { track: { audio_url: "/track/local:" + "b".repeat(64) } });
  radio.sync(state);
  await flush();
  advance(5);
  audio.onerror();
  await flush();
  assert.deepEqual(audio.plays, [110]);
});

test("returning from the original needs time for a new station announcement", async t => {
  for (const remaining of [2, 6, 7]) {
    const { radio, audio, listening, advance } = timedReceiver();
    t.after(() => radio.stop());
    const state = announcedSong(remaining + 8, { track: { audio_url: "/track/local:" + "b".repeat(64) } });
    radio.sync(state);
    await flush();
    audio.onerror();
    await flush();
    assert.equal(audio.src, original.audio_url);
    advance(8);
    audio.currentTime = 8;
    listening.select("auto");
    await flush();
    assert.equal(audio.src, state.playing.track.audio_url);
    audio.onerror();
    await flush();
    const starts = [state.playing.elapsed, 0, state.playing.elapsed + 8];
    if (remaining > 6) starts.push(0);
    assert.deepEqual(audio.plays, starts);
  }
});

test("a delayed interval completion hands off once and permits a revised cut", async t => {
  for (const first of ["play", "ended", "timer"]) {
    const { radio, audio, timers, advance } = timedReceiver();
    t.after(() => radio.stop());
    let release;
    let ended = 0;
    radio.setOnTrackEnded(() => { ended++; });
    if (first !== "ended") audio.play = () => new Promise(resolve => { release = resolve; });
    audio.duration = 10;
    const announced_interval = { ...original, manual_only: false, music_after: 6, seconds: 10 };
    radio.sync(announcedSong(10, { announced_interval }));
    await flush();
    const alarm = [...timers].find(([, ms]) => ms === 10000)[0];
    advance(11);
    if (first === "timer") alarm();
    if (release) release();
    else {
      audio.currentTime = audio.duration;
      audio.onended();
    }
    await flush();
    if (first !== "timer") alarm();
    assert.equal(ended, 1, first);
    audio.play = media().play;
    radio.sync(announcedSong(14, { elapsed: 121, duration: 135, announced_interval }));
    await flush();
    assert.equal(audio.plays.length, first === "ended" ? 2 : 1, first);
    assert.ok([...timers.values()].includes(14000), first);
  }
});

test("the scheduled cut retires an early EOF or a blocked station player exactly once", async t => {
  for (const fault of ["early end", "blocked", "late error"]) {
    const { radio, audio, advance, elements, timers } = timedReceiver();
    t.after(() => radio.stop());
    let ended = 0;
    radio.setOnTrackEnded(() => { ended++; });
    if (fault === "blocked") audio.play = () => Promise.reject({ name: "NotAllowedError" });
    audio.duration = 10;
    radio.sync(announcedSong(10));
    await flush();
    const alarm = [...timers].find(([, ms]) => ms === 10000)[0];
    advance(9.8);
    if (fault === "early end") {
      audio.currentTime = 9.8;
      audio.onended();
    }
    assert.equal(ended, 0, fault);
    assert.equal(elements.hear.hidden, fault !== "blocked", fault);
    advance(0.3);
    if (fault === "late error") audio.onerror();
    alarm();
    assert.equal(ended, 1, fault);
    assert.equal(elements.hear.hidden, true, fault);
  }
});

test("a delayed notice waits for a longer cut without replaying a failed original", async t => {
  for (const wait of ["metadata", "play"]) {
    const { radio, audio, advance, timers, elements } = timedReceiver();
    t.after(() => radio.stop());
    const track = { audio_url: "/track/local:" + "b".repeat(64) };
    radio.sync(announcedSong(11, { track }));
    await flush();
    let release;
    if (wait === "metadata") audio.readyState = 0;
    else audio.play = () => new Promise(resolve => { release = resolve; });
    audio.onerror();
    await flush();
    assert.equal(audio.src, original.audio_url);
    advance(6);
    audio.readyState = 4;
    if (release) release();
    else audio.loadedmetadata();
    await flush();
    audio.play = media().play;
    assert.equal(elements.hear.hidden, true, wait);
    radio.sync(announcedSong(5, { track }));
    await flush();
    assert.deepEqual(audio.plays, [109], wait);
    radio.sync(announcedSong(20, { track, elapsed: 115, duration: 135 }));
    await flush();
    assert.deepEqual(audio.plays, [109, 0], wait);
    assert.ok([...timers.values()].includes(20000), wait);
  }
});

test("resuming a blocked station player after the cut refreshes the timeline once", async t => {
  const { radio, audio, advance, timers } = timedReceiver();
  t.after(() => radio.stop());
  let ended = 0;
  radio.setOnTrackEnded(() => { ended++; });
  audio.play = () => Promise.reject({ name: "NotAllowedError" });
  radio.sync(announcedSong(10));
  await flush();
  const old = [...timers].find(([, ms]) => ms === 10000)[0];
  advance(11);
  radio.unmuteNow();
  await flush();
  old();
  assert.equal(ended, 1);
});

test("one failed rendition falls through to station music without retrying every poll", () => {
  const { audio, radio, advance } = receiver();
  const state = withOriginal(apple("111"));
  state.playing.track.alternatives = [{ audio_url: "/track/local:" + "f".repeat(64) }];
  radio.sync(state);
  const staleError = audio.onerror;
  advance(5);
  staleError();
  assert.equal(audio.src, original.audio_url);
  assert.deepEqual(audio.plays, [2, 7]);
  staleError();
  radio.sync(state, 5);
  assert.deepEqual(audio.plays, [2, 7]);
  radio.stop();
});

test("autoplay permission preserves the station route until the listener retries", async () => {
  for (const preference of ["auto", "station"]) {
    const { radio, audio, elements, embed, advance, timers, listening } = timedReceiver();
    listening.select(preference);
    const state = withOriginal(apple("111"));
    audio.play = async () => { throw Object.assign(new Error(), { name: "NotAllowedError" }); };
    radio.sync(state);
    await flush();
    assert.equal(elements.hear.hidden, false);
    assert.equal([...timers.values()].includes(8000), false);
    assert.equal(embed.children.length, 0);
    advance(9);
    radio.sync(state, 9);
    audio.play = media().play;
    radio.unmuteNow();
    await flush();
    assert.equal(audio.src, original.audio_url);
    assert.deepEqual(audio.plays, [11]);
    assert.equal(elements.hear.hidden, true);
    radio.stop();
  }
});

test("unavailable browser storage and invalid interval URLs never block the original embed", () => {
  const { radio, listening, embed, audio } = receiver({
    localStorage: { getItem() { throw Error("private"); }, setItem() { throw Error("private"); } },
  });
  const snap = withOriginal(apple("111"));
  snap.playing.station_music = { ...original, audio_url: "https://other.invalid/audio.mp3" };
  listening.select("station");
  radio.sync(snap);
  assert.match(embed.children[0].src, /apple/);
  assert.deepEqual(audio.plays, []);
  radio.stop();
});

test("a looping station recording stays live beyond its first cycle after focus", async () => {
  const { radio, listening, audio } = receiver();
  listening.select("station");
  audio.readyState = 3;
  audio.paused = false;
  const at = elapsed => {
    const data = withOriginal(apple("222"));
    Object.assign(data.playing, { elapsed, remaining: 300 - elapsed, duration: 300 });
    return data;
  };
  radio.sync(at(182));
  await flush();
  assert.equal(audio.loop, true);
  assert.equal(audio.currentTime, 2);
  radio.onVisible();
  radio.sync(at(197));
  assert.equal(audio.loop, true);
  assert.equal(audio.currentTime, 17);
  assert.deepEqual(audio.plays, [2]);
  radio.stop();
});

function listenerPanel() {
  function element() {
    return {
      hidden: false, children: [], dataset: {}, attrs: {}, listeners: {},
      set textContent(value) { this.text = value; this.children.length = 0; },
      get textContent() { return this.text; },
      getAttribute(key) { return this.attrs[key]; },
      setAttribute(key, value) { this.attrs[key] = value; },
      addEventListener(key, fn) { this.listeners[key] = fn; },
      appendChild(child) { this.children.push(child); },
      click() { this.listeners.click(); }, focus() {},
    };
  }
  const el = Object.fromEntries([
    "tune", "listen-controls", "listen-help", "listen-guide", "listen-steps", "read-guide", "player-caption",
    "player-current", "preferred-player", "player-panel", "player-hint", "player-options", "mute", "volume",
  ].map(id => [id, element()]));
  el["direct-audio"] = media();
  el["listen-help"].setAttribute("aria-controls", "listen-guide");
  el["preferred-player"].setAttribute("aria-controls", "player-panel");
  el["listen-guide"].hidden = el["player-panel"].hidden = true;
  const voices = [{lang: "en-US", localService: true}, {lang: "ko-KR", localService: false}];
  const spoken = [], events = {};
  const { radio, listening: panel } = receiver({
    navigator: { language: "en-US" },
    document: { getElementById: id => el[id], createElement: element },
    SpeechSynthesisUtterance: class { constructor(text) { this.text = text; } },
    speechSynthesis: {
      getVoices: () => voices, speak(line) { spoken.push(line); },
      cancel() { spoken.push("stop"); }, addEventListener(key, fn) { events[key] = fn; },
    },
    addEventListener(key, fn) { events[key] = fn; },
  });
  radio.toggleTune(); // Start on a receiver that has never tuned to a segment.
  const begin = () => {
    panel.closePanel();
    radio.toggleTune();
    radio.sync(withOriginal(apple("222")));
  };
  el.tune.addEventListener("click", begin);
  panel.bindControls(begin);
  return { panel, radio, el, voices, spoken, events };
}

test("picking a player starts on the selection gesture and an open guide leaves playback alone", () => {
  const { el, panel, radio, spoken } = listenerPanel();
  el["preferred-player"].click();
  const initial = el["player-hint"].textContent;
  panel.configure("ko-KR");
  assert.notEqual(el["player-hint"].textContent, initial);
  assert.equal(radio.isTuned(), false);
  const station = el["player-options"].children.find(b => b.dataset.player === "station");
  station.click();
  assert.equal(radio.isTuned(), true);
  assert.equal(el["player-panel"].hidden, true);
  assert.equal(station.getAttribute("aria-pressed"), "true");
  assert.equal(el["direct-audio"].src, original.audio_url);
  el["listen-help"].click();
  assert.equal(el["read-guide"].hidden, true);
  el["preferred-player"].click();
  station.click();
  assert.equal(radio.isTuned(), true);
  assert.equal(el["direct-audio"].plays.length, 1);
  assert.deepEqual(spoken, []);
  radio.stop();
});

test("the spoken and visible guides name the one-tap control and the automatic player in both languages", () => {
  for (const locale of ["ko-KR", "en-US"]) {
    const { el, panel, voices, spoken, radio } = listenerPanel();
    voices.push({ lang: locale, localService: true });
    panel.configure(locale);
    el["listen-help"].click();
    const lines = el["listen-steps"].children.map(item => item.textContent);
    const automatic = el["player-options"].children.find(button => button.dataset.player === "auto");
    assert.ok(lines[0].includes(el.tune.textContent));
    assert.ok(lines[1].includes(el["player-caption"].textContent));
    assert.ok(lines[1].includes(automatic.textContent));
    el["read-guide"].click();
    for (const [i, text] of lines.entries()) {
      assert.equal(spoken[i].text, text);
      spoken[i].onend();
    }
    assert.equal(spoken.length, lines.length);
    assert.equal(radio.isTuned(), false);
    el["preferred-player"].click();
    automatic.click();
    assert.equal(radio.isTuned(), true);
    assert.equal(automatic.getAttribute("aria-pressed"), "true");
    radio.stop();
  }
});

test("the guide uses the station's local voice, honors volume and yields to tuning", () => {
  const { el, panel, radio, voices, events, spoken } = listenerPanel();
  el["listen-help"].click();
  const read = el["read-guide"];
  assert.equal(read.hidden, true, "the initial browser locale is provisional");
  panel.configure(undefined);
  assert.equal(read.hidden, true);
  panel.configure("ko");
  assert.equal(read.hidden, true, "neither English nor a remote voice should read Korean");
  voices.push({ lang: "ko_KR", localService: true });
  events.voiceschanged();
  assert.equal(read.hidden, false);
  assert.deepEqual(spoken, []);
  read.click();
  const first = spoken[0];
  assert.equal(first.voice, voices.at(-1));
  assert.equal(first.text, el["listen-steps"].children[0].textContent);
  radio.setVolume(42);
  el.volume.listeners.input();
  assert.equal(spoken.length, 1);
  first.onend();
  assert.equal(spoken[1].volume, 0.42);
  radio.setVolume(0);
  el.volume.listeners.input();
  assert.equal(spoken.at(-1), "stop");
  radio.setVolume(85);
  el.volume.listeners.input();
  read.click();
  spoken[1].onend();
  assert.equal(spoken.length, 4, "a late completion cannot advance a new guide");
  el.tune.click();
  assert.equal(spoken.at(-1), "stop");
  assert.equal(radio.isTuned(), true);
  assert.equal(el["listen-guide"].hidden, true);
  radio.stop();
});

test("a reload skips only the station pieces already heard in this tab and song", async t => {
  const values = new Map();
  const storage = map => ({
    getItem: k => map.get(k) ?? null, setItem: (k, v) => map.set(k, v), removeItem: k => map.delete(k),
  });
  const sessionStorage = storage(values);
  const first = tabSession(null, { sessionStorage });
  first.radio.toggleTune();
  const card = withPromos(100);
  const [heard, next] = card.playing.station_promos;
  first.audio.duration = card.playing.station_fallback.seconds = 20;
  first.radio.sync(card);
  await flush();
  assert.equal(first.audio.src, card.playing.station_fallback.audio_url);
  for (const duration of [20, heard.seconds]) {
    first.audio.duration = duration;
    first.advance(duration);
    first.audio.currentTime = duration;
    first.audio.onended();
    await flush();
  }
  assert.equal(first.audio.src, next.audio_url);
  first.listeners.pagehide({ persisted: false });

  const reload = tabSession(first.history.state, { type: "reload", sessionStorage });
  t.after(() => reload.radio.stop());
  assert.deepEqual(reload.audio.plays, []);
  reload.radio.sync(withPromos(55));
  await flush();
  assert.equal(reload.audio.src, next.audio_url);
  reload.listening.select("apple_music");
  await flush();
  assert.ok(reload.embed.children.length, "the scheduled service is still selectable");
  const local = { audio_url: "/track/local:alternate" };
  const available = withPromos(54);
  available.playing.track.alternatives = [local];
  reload.radio.sync(available);
  reload.listening.select("auto");
  await flush();
  assert.equal(reload.audio.src, local.audio_url);

  for (const scenario of ["another tab", "another channel", "another song"]) {
    const tab = receiver(scenario === "another tab" ? {
      sessionStorage: storage(new Map(values)), opener: {},
      performance: { now: () => 0, getEntriesByType: () => [{ type: "navigate" }] },
    } : { sessionStorage });
    t.after(() => tab.radio.stop());
    const other = withPromos(55);
    if (scenario === "another channel") other.channel.id = "cinema";
    if (scenario === "another song") other.playing.id = "new";
    tab.radio.sync(other);
    await flush();
    assert.equal(tab.audio.src, card.playing.station_fallback.audio_url, scenario);
  }
});

test("unavailable or malformed tab storage keeps in-page fallback completion working", async t => {
  for (const read of [() => { throw Error("blocked"); }, () => "{", () => '{"id":"111","completed":true,"promos":null}']) {
    const r = receiver({ sessionStorage: { getItem: read, setItem() { throw Error("full"); } } });
    t.after(() => r.radio.stop());
    const card = withPromos(90);
    r.audio.duration = card.playing.station_fallback.seconds = 20;
    r.radio.sync(card);
    await flush();
    assert.equal(r.audio.src, card.playing.station_fallback.audio_url);
    r.advance(20);
    r.audio.currentTime = 20;
    r.audio.onended();
    await flush();
    r.radio.sync(withPromos(69));
    await flush();
    assert.equal(r.audio.src, card.playing.station_promos[0].audio_url);
  }
});

test("ordinary fallback exhausts connected original routes before the announced master", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const alt = { audio_url: "/track/local:alternate" };
  const state = ordinary(90, { track: { spotify_id: "A".repeat(22), alternatives: [alt] } });
  r.radio.sync(state);
  await flush();
  assert.equal(r.audio.src, alt.audio_url);
  r.audio.onerror();
  await flush();
  assert.equal(r.audio.src, original.audio_url);
  assert.deepEqual(r.audio.plays, [30, 0]);
  assert.equal(r.elements.hear.hidden, true);
  assert.equal(r.embed.children.length, 0);
});

test("ordinary fallback starts at the notice and never loops the music before the next cut", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const state = ordinary();
  r.audio.duration = state.playing.station_fallback.seconds = 40;
  r.radio.sync(state);
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.audio.loop, false);
  r.advance(40);
  r.audio.currentTime = 40;
  r.audio.onended();
  await flush();
  r.radio.sync(ordinary(48));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.embed.children.length, 0);
  r.radio.sync(ordinary(100, { id: "another" }));
  await flush();
  assert.deepEqual(r.audio.plays, [0, 0]);
});

test("ordinary fallback preserves an existing Apple Music grant without asking for another click", async t => {
  const plays = [];
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true, setQueue({ song }) { plays.push(song); },
      async play() {}, async seekToTime() {}, stop() {},
    }) },
  });
  t.after(() => r.radio.stop());
  r.radio.setCapabilities({ apple_music: true });
  r.radio.sync(ordinary(90));
  await flush();
  await flush();
  assert.deepEqual(plays, ["111"]);
  assert.deepEqual(r.audio.plays, []);
  assert.equal(r.embed.children.length, 0);
});

test("ordinary fallback never opens an unconnected card or a notice that cannot fit", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  r.radio.sync(ordinary(4));
  await flush();
  assert.equal(r.embed.children.length, 0);
  assert.deepEqual(r.audio.plays, []);
  const next = ordinary(65, { id: "unused" });
  next.playing.station_fallback = null;
  r.radio.sync(next);
  await flush();
  assert.equal(r.embed.children.length, 0);
  assert.deepEqual(r.audio.plays, []);
  assert.equal(r.elements.hear.hidden, true);
});

test("ordinary fallback keeps the same audio through verification but stops on withdrawal", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  r.radio.sync(ordinary(80));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  r.advance(3);
  r.audio.currentTime = 3;
  const checking = ordinary(77);
  delete checking.playing.station_fallback;
  checking.playing.station_fallback_pending = true;
  r.radio.sync(checking);
  r.radio.sync(ordinary(76));
  await flush();
  assert.equal(r.audio.currentTime, 3);
  assert.deepEqual(r.audio.plays, [0]);
  const withdrawn = ordinary(70);
  withdrawn.playing.station_fallback = null;
  r.radio.sync(withdrawn);
  assert.equal(r.audio.onended, null);
  assert.equal(r.embed.children.length, 0);
});

test("ordinary fallback tries each playable original in order without an extra gesture", () => {
  const r = receiver();
  const seg = ordinary(118, { track: {
    source: "youtube", video: "ABCDEFGHIJK",
    alternatives: [{ audio_url: "/track/local:other123" }, { apple_song: "111" }],
  } }).playing;
  const ready = { announced: null, apple: false, soloist: false };
  assert.equal(r.listening.choose(seg, ready).provider, "youtube");
  assert.ok(r.listening.failed(110));
  assert.equal(r.listening.choose(seg, ready).track.audio_url, "/track/local:other123");
  assert.ok(r.listening.failed(105));
  assert.equal(r.listening.choose(seg, ready).track.audio_url, original.audio_url);
  assert.ok(r.listening.failed(95));
  assert.ok(r.listening.choose(seg, ready).waiting);
  r.radio.stop();
});

test("ordinary fallback ignores a late Apple setup and keeps the new song", async t => {
  let finish;
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: () => new Promise(resolve => { finish = resolve; }) },
  });
  t.after(() => r.radio.stop());
  r.radio.setCapabilities({ apple_music: true });
  r.radio.sync(ordinary());
  await flush();
  assert.deepEqual(r.audio.plays, []);
  r.radio.sync(ordinary(100, { id: "new", track: { audio_url: "/track/local:goodname" } }));
  await flush();
  finish({ isAuthorized: false });
  await flush();
  assert.deepEqual(r.audio.plays, [20]);
  assert.equal(r.audio.src, "/track/local:goodname");
});

test("ordinary fallback releases an unavailable Apple grant once, without a sign-in card", async t => {
  for (const reason of ["denied", "network"]) {
    let attempts = 0;
    const r = receiver({
      fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
      MusicKit: { configure: async () => {
        attempts++;
        if (reason === "network") throw Error("offline");
        return { isAuthorized: false };
      } },
    });
    t.after(() => r.radio.stop());
    r.radio.setCapabilities({ apple_music: true });
    r.radio.sync(ordinary(90));
    await flush();
    await flush();
    r.radio.sync(ordinary(89));
    await flush();
    assert.equal(attempts, 1);
    assert.deepEqual(r.audio.plays, [0]);
    assert.equal(r.embed.children.length, 0);
  }
});

test("ordinary fallback cannot replay when the same song returns after an offline ending", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const state = ordinary(90);
  r.audio.readyState = 4;
  r.audio.duration = state.playing.station_fallback.seconds = 40;
  r.radio.sync(state);
  await flush();
  r.advance(12);
  r.audio.currentTime = 12;
  assert.equal(r.radio.keepStationAudio(), true);
  r.advance(28);
  r.audio.currentTime = 40;
  r.audio.onended();
  await flush();
  r.radio.sync(ordinary(48));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
});

test("ordinary fallback remembers separate channel endings", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const programme = (name, remaining) => {
    const next = ordinary(remaining, { id: "song-" + name });
    next.channel = { id: name };
    return next;
  };
  for (const channel of ["main", "cinema"]) {
    const state = programme(channel, 90);
    r.audio.duration = state.playing.station_fallback.seconds = 20;
    r.radio.sync(state);
    await flush();
    r.advance(20);
    r.audio.currentTime = 20;
    r.audio.onended();
    await flush();
  }
  r.radio.sync(programme("main", 45));
  await flush();
  assert.deepEqual(r.audio.plays, [0, 0]);
});

test("ordinary fallback can start authorized Apple Music during a cold catalog check", async t => {
  const plays = [];
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true, setQueue({ song }) { plays.push(song); },
      async play() {}, async seekToTime() {}, stop() {},
    }) },
  });
  t.after(() => r.radio.stop());
  r.radio.setCapabilities({ apple_music: true });
  const pending = ordinary(90);
  delete pending.playing.station_fallback;
  pending.playing.station_fallback_pending = true;
  r.radio.sync(pending);
  await flush();
  await flush();
  assert.deepEqual(plays, ["111"]);
  assert.deepEqual(r.audio.plays, []);
  r.radio.sync(ordinary(87));
  await flush();
  assert.deepEqual(plays, ["111"]);
  assert.deepEqual(r.audio.plays, []);
});

test("ordinary fallback survives a missed poll or channel change before the ended event", async t => {
  for (const reason of ["missed poll", "new channel", "paused"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    const song = (channel, remaining) => {
      const state = ordinary(remaining, { id: "slot-" + channel });
      state.channel = { id: channel };
      state.playing.station_fallback.seconds = 38;
      return state;
    };
    r.audio.duration = 38;
    r.radio.sync(song("main", 100));
    await flush();
    // The HTML media element reaches EOF before the browser dispatches ended.
    const ended = r.audio.onended;
    r.audio.ended = reason !== "paused";
    r.audio.currentTime = r.audio.ended ? 38 : 2;
    r.advance(r.audio.currentTime);
    r.audio.paused = true;
    if (reason === "new channel") {
      r.radio.sync(song("cinema", 100));
      await flush();
    } else {
      assert.equal(r.radio.keepStationAudio(), false);
      r.radio.stop();
    }
    r.audio.ended = false;
    r.audio.paused = false;
    ended();
    r.radio.sync(song("main", reason === "paused" ? 96 : 60));
    await flush();
    assert.deepEqual(r.audio.plays, reason === "missed poll" ? [0] : [0, 0], reason);
    r.radio.sync(song("next", 90));
    await flush();
    assert.equal(r.audio.plays.length, reason === "missed poll" ? 2 : 3, reason);
  }
});

test("ordinary fallback keeps its playhead while the receiver relays the same song", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  r.radio.sync(ordinary(90));
  await flush();
  r.advance(9);
  r.audio.currentTime = 9;
  r.radio.sync(relaySong(81));
  await flush();
  assert.equal(r.audio.currentTime, 9);
  assert.equal(r.embed.children.length, 0);
  r.advance(2);
  r.audio.currentTime = 11;
  r.radio.sync(ordinary(79));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.audio.currentTime, 11);
});

test("ordinary fallback ends only once when a relay outlasts the file", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const state = ordinary(90);
  r.audio.readyState = 4;
  r.audio.duration = state.playing.station_fallback.seconds = 20;
  r.radio.sync(state);
  await flush();
  r.advance(3);
  r.audio.currentTime = 3;
  assert.equal(r.radio.keepStationAudio(), true);
  r.radio.sync(relaySong(87));
  await flush();
  assert.equal(r.audio.currentTime, 3);
  r.advance(17);
  r.audio.currentTime = 20;
  r.audio.onended();
  await flush();
  r.radio.sync(relaySong(69));
  r.radio.sync(ordinary(68));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.embed.children.length, 0);
});

test("ordinary fallback stops on withdrawal, a different relay slot or another channel", async t => {
  for (const change of ["withdrawn", "absent", "relayed null", "song", "channel", "off"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    r.radio.sync(ordinary(90));
    await flush();
    r.advance(5);
    r.audio.currentTime = 5;
    r.radio.sync(relaySong(85));
    await flush();
    assert.equal(r.audio.currentTime, 5, change);
    const update = relaySong(84);
    if (change === "withdrawn" || change === "absent") delete update.continuity;
    if (change === "withdrawn" || change === "relayed null") update.playing.station_fallback = null;
    if (change === "song") update.playing.id = "new";
    if (change === "channel") update.channel = { id: "other" };
    if (change === "off") update.state = "off_schedule";
    r.radio.sync(update);
    await flush();
    assert.equal(r.audio.onended, null, change);
    assert.deepEqual(r.audio.plays, [0], change);
  }
});

test("ordinary fallback waits for the origin to confirm a stalled deck before resuming", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  r.radio.sync(ordinary(90));
  await flush();
  r.advance(9);
  r.audio.currentTime = 9;
  assert.equal(r.radio.keepStationAudio(), true);
  r.audio.readyState = 1;
  r.radio.sync(relaySong(81));
  r.radio.sync(relaySong(79));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.embed.children.length, 0);
  r.radio.sync(ordinary(77));
  await flush();
  assert.deepEqual(r.audio.plays, [0, 9]);
});

test("ordinary fallback rechecks a failed relay read before resuming the same file", async t => {
  for (const outcome of ["same", "offline", "different", "withdrawn"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    r.radio.sync(ordinary(90));
    await flush();
    r.advance(9);
    r.audio.currentTime = 9;
    if (outcome === "offline") assert.equal(r.radio.keepStationAudio(), true);
    else r.radio.sync(relaySong(81));
    r.audio.onerror();
    await flush();
    r.radio.sync(relaySong(80));
    await flush();
    assert.deepEqual(r.audio.plays, [0], outcome);
    const recovered = ordinary(79);
    if (outcome === "different") recovered.playing.station_fallback.audio_url = "/interval/" + "b".repeat(64) + ".mp3";
    if (outcome === "withdrawn") recovered.playing.station_fallback = null;
    r.radio.sync(recovered);
    await flush();
    const expected = { same: [0, 9], offline: [0, 9], different: [0, 0], withdrawn: [0] };
    assert.deepEqual(r.audio.plays, expected[outcome], outcome);
    assert.equal(r.embed.children.length, 0);
  }
});

test("ordinary fallback keeps a failed file position across successive missed polls only", async t => {
  for (const condition of ["single", "repeat", "refused", "switched"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    r.radio.sync(ordinary(90));
    await flush();
    r.advance(9);
    r.audio.currentTime = 9;
    assert.equal(r.radio.keepStationAudio({ grace: true }), true);
    r.audio.onerror();
    await flush();
    if (condition !== "single") {
      for (let i = 0; i < 2; i++) {
        assert.equal(r.radio.keepStationAudio(), false);
        r.radio.stop({ interrupted: true });
      }
    }
    if (condition === "refused") r.radio.stop({ interrupted: false });
    if (condition === "switched") r.radio.stop();
    r.radio.sync(ordinary(79), 0, condition === "single" ? { retryNetwork: true } : { force: true });
    await flush();
    const resumes = condition === "single" || condition === "repeat";
    assert.deepEqual(r.audio.plays, resumes ? [0, 9] : [0, 0], condition);
  }
});

test("a single missed poll leaves other station audio alone", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  r.radio.sync(announcedSong(90));
  await flush();
  assert.equal(r.radio.keepStationAudio({ grace: true }), false);
  assert.equal(r.radio.keepStationAudio(), true);
});

test("ordinary fallback keeps its cut through a delayed relay and a restored origin", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  let ends = 0;
  r.radio.setOnTrackEnded(() => { ends++; });
  r.audio.readyState = 4;
  r.radio.sync(ordinary(15, { ends_at: 120 }));
  await flush();
  r.advance(12);
  r.audio.currentTime = 12;
  // The relay sampled five seconds ago. Its copy has the same scheduled end.
  r.radio.sync(relaySong(8, { ends_at: 120 }));
  await flush();
  assert.deepEqual([...r.timers.values()], [3000]);
  const stale = [...r.timers.keys()][0];
  r.advance(1);
  r.radio.sync(ordinary(6, { ends_at: 120 }));
  stale();
  assert.deepEqual([...r.timers.values()], [2000]);
  assert.equal(ends, 0);
  r.advance(2);
  r.fire(2000);
  assert.equal(ends, 1);
  assert.equal(r.audio.onended, null);
});

test("ordinary fallback resumes after a browser pause during a healthy relay", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  r.audio.readyState = 4;
  r.radio.sync(ordinary(15, { ends_at: 120 }));
  await flush();
  r.advance(9);
  r.audio.currentTime = 9;
  r.radio.sync(relaySong(6, { ends_at: 120 }));
  const ended = r.audio.onended;
  r.audio.paused = true;
  r.advance(2);
  r.radio.sync(relaySong(4, { ends_at: 120 }));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  r.advance(1);
  r.radio.sync(ordinary(4, { ends_at: 120 }));
  r.audio.paused = false;
  await flush();
  ended();
  assert.deepEqual(r.audio.plays, [0, 9]);
  assert.deepEqual([...r.timers.values()], [3000]);
  assert.equal(r.radio.keepStationAudio(), true);
});

test("a browser pause between failed polls does not lose a one-play cursor", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  r.audio.readyState = 4;
  r.radio.sync(ordinary(90));
  await flush();
  r.advance(9);
  r.audio.currentTime = 9;
  assert.equal(r.radio.keepStationAudio({ grace: true }), true);
  r.advance(3);
  r.audio.currentTime = 11;
  r.audio.paused = true;
  assert.equal(r.radio.keepStationAudio({ grace: false }), false);
  r.radio.stop({ interrupted: true });
  r.advance(3);
  r.radio.sync(ordinary(75), 0, { force: true });
  r.audio.paused = false;
  await flush();
  assert.deepEqual(r.audio.plays, [0, 11]);
  assert.deepEqual([...r.timers.values()], [75000]);
});

test("the first origin poll can catch a relay file between its last samples and a stall", async t => {
  for (const stalled of [true, false]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    r.audio.readyState = 4;
    r.radio.sync(ordinary(35, { ends_at: 120 }));
    await flush();
    r.advance(8);
    r.audio.currentTime = 8;
    r.radio.sync(relaySong(27, { ends_at: 120 }));
    await flush();
    r.advance(3);
    r.audio.currentTime = 9.5;
    r.audio.readyState = 1;
    r.radio.sync(ordinary(24, { ends_at: 120 }));
    await flush();
    assert.deepEqual(r.audio.plays, [0]);
    r.advance(3);
    if (!stalled) {
      r.audio.currentTime = 12.5;
      r.audio.readyState = 4;
    }
    r.radio.sync(ordinary(21, { ends_at: 120 }));
    await flush();
    assert.deepEqual(r.audio.plays, stalled ? [0, 9.5] : [0]);
    assert.deepEqual([...r.timers.values()], [21000]);
  }
});

test("a pause or pending media error before the first missed poll preserves the cursor", async t => {
  for (const event of ["pause", "error"]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    r.audio.readyState = 4;
    r.radio.sync(ordinary(90));
    await flush();
    r.advance(9);
    r.audio.currentTime = 9;
    if (event === "pause") r.audio.paused = true;
    else r.audio.error = { code: 2 };
    assert.equal(r.radio.keepStationAudio({ grace: true }), false);
    if (event === "error") r.audio.onerror();
    await flush();
    r.advance(3);
    r.audio.error = null;
    r.radio.sync(ordinary(78), 0, { retryNetwork: true });
    r.audio.paused = false;
    await flush();
    assert.deepEqual(r.audio.plays, [0, 9], event);
  }
});

test("an interval advancing during a missed poll does not reopen at its buffer boundary", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  r.audio.readyState = 4;
  r.radio.sync(ordinary(35, { ends_at: 120 }));
  await flush();
  r.advance(8);
  r.audio.currentTime = 8;
  r.audio.readyState = 1;
  assert.equal(r.radio.keepStationAudio({ grace: true }), true);
  r.advance(3);
  r.audio.currentTime = 11;
  r.radio.sync(ordinary(24, { ends_at: 120 }));
  await flush();
  r.advance(2);
  r.audio.currentTime = 13;
  r.audio.readyState = 4;
  r.radio.sync(ordinary(22, { ends_at: 120 }));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  assert.deepEqual([...r.timers.values()], [22000]);
});

test("a second outage while loading metadata keeps the previous fallback position", async t => {
  for (const outcome of ["stop", "range", "refused"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    r.radio.sync(ordinary(90));
    await flush();
    r.advance(9);
    r.audio.currentTime = 9;
    assert.ok(r.radio.keepStationAudio({ grace: true }));
    r.audio.onerror();
    await flush();
    r.audio.readyState = 0;
    r.radio.sync(ordinary(79));
    await flush();
    assert.deepEqual(r.audio.plays, [0]);
    assert.equal(r.radio.keepStationAudio({ grace: true }), false);
    if (outcome === "range") r.audio.onerror();
    else r.radio.stop({ interrupted: outcome !== "refused" });
    r.audio.readyState = 4;
    r.radio.sync(ordinary(77), 0, { force: true });
    await flush();
    assert.deepEqual(r.audio.plays, outcome === "refused" ? [0, 0] : [0, 9], outcome);
  }
});
