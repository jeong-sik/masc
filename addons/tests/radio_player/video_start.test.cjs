// How a YouTube song starts: its opening, its place on the screen, a video that never begins.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const {
  flush, mount, receiver, speech, voice, station, track, videoReceiver, viewReceiver, onScreenSong, introducedAt,
  songAt, nextLine, timedVideoView, soundCloud, original, ordinary, withPromos,
} = require("./fixture.cjs");

test("only a current video track prepares the API before tuning in", async () => {
  for (const preferred of ["auto", "youtube", "station", "apple_music", "spotify", "soundcloud"]) {
    const scripts = [];
    const r = receiver({
      location: { origin: "https://example.test", protocol: "https:" },
      localStorage: { getItem: key => key === "masc.radio.player.v1" ? preferred : null },
    }, {
      tune: false, display: { "yt-stage": mount() },
      document: { head: { appendChild: node => scripts.push(node) } },
    });
    const video = songAt(119);
    const local = songAt(120);
    local.playing.track = { ...local.playing.track, audio_url: "/track/local:sample01" };
    r.radio.sync({ ...introducedAt(104), up_next: [video.playing] });
    r.radio.sync({ ...video, state: "waiting" });
    r.radio.sync({ ...video, continuity: true });
    r.radio.sync(songAt(292));
    r.radio.sync(local);
    r.browser.document.visibilityState = "hidden";
    r.radio.sync(video);
    assert.equal(scripts.length, 0);
    r.browser.document.visibilityState = "visible";
    r.radio.sync(songAt(121));
    const expectsVideo = preferred === "auto" || preferred === "youtube";
    assert.equal(scripts.length, expectsVideo ? 1 : 0, preferred);
    if (expectsVideo) {
      assert.equal(scripts[0].src, "https://www.youtube.com/iframe_api");
      scripts[0].onerror();
      await flush();
    }
    r.radio.sync(songAt(122));
    r.radio.sync(songAt(123));
    assert.equal(scripts.length, expectsVideo ? 1 : 0);
    assert.equal(r.radio.isTuned(), false);
    assert.deepEqual(r.starts, []);
    if (expectsVideo) {
      const load = r.browser.RadioProviders.youTube();
      assert.equal(scripts.length, 2);
      scripts[1].onerror();
      await assert.rejects(load);
    }
  }
});

test("a listener who heard the introduction hears the song from its first note", async t => {
  const r = viewReceiver(t);
  let ended = 0;
  r.radio.setOnTrackEnded(() => { ended += 1; });
  r.radio.sync(introducedAt(105));
  await flush();
  r.radio.sync(songAt(116));
  await flush();
  assert.deepEqual(r.loads, [0]);
  r.advance(3);
  r.playing(0);
  assert.deepEqual(r.seeks, [], "loading time must not skip the opening");
  // A later poll and a stall keep this listener's own place.
  r.advance(20);
  r.position(20);
  r.radio.sync(songAt(139));
  r.buffer();
  r.playing(20);
  assert.deepEqual(r.seeks, []);
  assert.deepEqual(r.loads, [0]);
  // The station's cut still ends the song on time.
  r.advance(153);
  r.playing(173);
  assert.deepEqual(r.stops.slice(-1), [173]);
  assert.equal(ended, 1);
});

const pauseAt = now => ({ state: "waiting", channel: { id: "main" }, now, playing: null, up_next: [] });

// A song that began `late` seconds after the station and is `left` seconds
// from its ending when the station's cut arrives.
async function lateSong(t, late, left) {
  const waits = [];
  const r = viewReceiver(t, { timers: {
    setTimeout: (fn, ms) => { waits.push({ fn, ms }); return waits.length; }, clearTimeout() {},
  } });
  r.radio.sync(introducedAt(105));
  await flush();
  r.radio.sync(songAt(113));
  await flush();
  r.advance(late - 1);
  r.playing(0);
  r.advance(180 - left);
  r.position(180 - left);
  waits.length = 0;
  async function heardLine(duration) {
    await flush();
    const before = r.starts.length;
    r.decodes.at(-1)(speech(duration));
    await flush();
    assert.equal(r.radio.listeningState().source, "voice");
    assert.equal(r.starts.length, before + 1);
    assert.ok(r.starts.at(-1).offset <= 1, "the line starts at its first syllable");
  }
  return { ...r, waits, heardLine };
}

for (const [name, next] of [["a pause", pauseAt], ["a presenter", now => nextLine(now, 10, 292)]]) {
  test(`a song that began late reaches its ending before ${name}`, async t => {
    const r = await lateSong(t, 5, 5);
    assert.equal(r.radio.sync(next(292)), "deferred");
    assert.deepEqual(r.waits.map(w => w.ms), [5060]);
    assert.deepEqual(r.stops, []);
    // Another poll neither cuts the song nor gives it more time.
    r.advance(3);
    r.position(178);
    assert.equal(r.radio.sync(next(295)), "deferred");
    assert.equal(r.waits.length, 1);
    r.advance(2.06);
    r.position(180);
    r.waits[0].fn();
    if (name === "a presenter") await r.heardLine(10);
    else assert.equal(r.radio.listeningState().source, "idle");
  });
}

// A song of `seconds` that began at 1000. The next programme begins at 1135.
function beforeTheNextProgramme(seconds) {
  const waits = [];
  const r = videoReceiver({ timers: {
    setTimeout: (fn, ms) => waits.push({ fn, ms }), clearTimeout(id) { if (waits[id - 1]) waits[id - 1].fn = null; },
  } });
  const at = now => ({
    state: "live", channel: { id: "main" }, now, up_next: [],
    playing: {
      id: "last-song", kind: "track", started_at: 1000, ends_at: 1135, duration: 135,
      elapsed: now - 1000, remaining: 1135 - now,
      track: { id: "L".repeat(11), video: "L".repeat(11), source: "youtube", seconds },
    },
  });
  // Runs the page's own timers up to `now`, as a browser would.
  let clock = 1100;
  const until = now => {
    while (clock < now) {
      clock += 0.1;
      r.advance(0.1);
      r.position(clock - 1000);
      for (const wait of waits.filter(w => w.fn)) {
        if ((wait.ms -= 100) > 0) continue;
        const { fn } = wait;
        wait.fn = null;
        fn();
      }
    }
  };
  return { ...r, at, until };
}

test("a song that the next programme cuts short goes quiet first and then gives way on time", async () => {
  const r = beforeTheNextProgramme(146);
  r.radio.setVolume(80);
  r.radio.sync(r.at(1100));
  await flush();
  r.playing(100);
  r.until(1128);
  assert.equal(r.volumes.at(-1), 80, "the song keeps its level until the last seconds");
  r.volumes.length = 0;
  r.until(1132);
  const halfway = r.volumes.at(-1);
  assert.ok(halfway > 30 && halfway < 50, `half of the level is left, not ${halfway}`);
  // The listener's own volume still counts, and a poll does not start the fade over.
  r.radio.setVolume(40);
  assert.ok(r.volumes.at(-1) > 15 && r.volumes.at(-1) < 25);
  r.radio.sync(r.at(1132));
  r.until(1134.9);
  assert.ok(r.volumes.at(-1) <= 2);
  assert.deepEqual(r.volumes, [...r.volumes].sort((a, b) => b - a), "the song never gets louder again");
  // It loaded three seconds late. The next item does not wait for those.
  r.position(132);
  const next = { ...r.at(1135.1), playing: {
    id: "first-song", kind: "track", started_at: 1135, ends_at: 1335, duration: 200, elapsed: 0.1, remaining: 199.9,
    track: { id: "F".repeat(11), video: "F".repeat(11), source: "youtube", seconds: 200 },
  } };
  assert.notEqual(r.radio.sync(next), "deferred");
  await flush();
  assert.equal(r.volumes.at(-1), 40, "the next song plays at the listener's level");
});

test("a song that ends by itself before the next programme keeps its own ending", async () => {
  const r = beforeTheNextProgramme(135);
  r.radio.setVolume(80);
  r.radio.sync(r.at(1100));
  await flush();
  r.playing(100);
  r.until(1134.9);
  assert.ok(r.volumes.every(level => level === 80), String(r.volumes));
});

test("a line shorter than the song's ending is not lost to it", async t => {
  const r = await lateSong(t, 13, 13);
  assert.equal(r.radio.sync(pauseAt(292)), "deferred");
  r.advance(2);
  r.position(169);
  // It is on air for four seconds, and the first poll left six.
  assert.equal(r.radio.sync(nextLine(294, 4)), "deferred");
  assert.deepEqual(r.waits.map(w => w.ms), [8060, 3060]);
  r.advance(3.06);
  r.waits[1].fn();
  await r.heardLine(4);
});

test("a song that buffers on the way to its ending still reaches it", async t => {
  const r = await lateSong(t, 5, 5);
  assert.equal(r.radio.sync(nextLine(292, 10)), "deferred");
  r.advance(1);
  r.buffer();
  r.advance(1);
  r.playing(176);
  assert.equal(r.radio.listeningState().source, "youtube");
  assert.deepEqual(r.stops, []);
  r.advance(3.06);
  r.waits[0].fn();
  await r.heardLine(10);
});

test("a video that breaks near its ending moves on to the line that waits", async t => {
  const r = await lateSong(t, 5, 5);
  assert.equal(r.radio.sync(nextLine(292, 10)), "deferred");
  r.advance(1);
  r.failed(5);
  await r.heardLine(10);
});

test("leaving the tab while a song ends moves on to the line that waits", async t => {
  const r = await lateSong(t, 5, 5);
  assert.equal(r.radio.sync(nextLine(292, 10)), "deferred");
  r.advance(1);
  r.hide();
  await r.heardLine(10);
});

test("a song that a presenter cuts short does not play on", async t => {
  const r = viewReceiver(t);
  r.radio.sync(introducedAt(105));
  await flush();
  r.radio.sync(songAt(113));
  await flush();
  r.advance(4);
  r.playing(0);
  r.advance(60);
  r.position(60);
  assert.notEqual(r.radio.sync({ state: "waiting", channel: { id: "main" }, now: 177, playing: null, up_next: [] }), "deferred");
  assert.notEqual(r.radio.listeningState().source, "youtube");
});

test("a song far behind the station leaves room for the next one to load", async t => {
  const r = viewReceiver(t);
  r.radio.sync(introducedAt(105));
  await flush();
  r.radio.sync(songAt(113));
  await flush();
  r.advance(12);
  r.playing(0);
  r.advance(175);
  r.position(167);
  const gap = now => ({ state: "waiting", channel: { id: "main" }, now, playing: null, up_next: [] });
  assert.equal(r.radio.sync(gap(292)), "deferred");
  r.advance(8);
  r.position(175);
  assert.notEqual(r.radio.sync(gap(300)), "deferred");
});

test("a listener who joins during a song starts at the station's position", async t => {
  const r = viewReceiver(t);
  r.radio.sync(songAt(150));
  await flush();
  assert.deepEqual(r.loads, [38]);
  r.advance(3);
  r.playing(38);
  assert.deepEqual(r.seeks, [[41, true]]);
});

test("a song that loads too late joins the station instead of losing its ending", async t => {
  const r = viewReceiver(t);
  r.radio.sync(introducedAt(105));
  await flush();
  r.radio.sync(songAt(130));
  await flush();
  assert.deepEqual(r.loads, [18]);
  const slow = viewReceiver(t);
  slow.radio.sync(introducedAt(105));
  await flush();
  slow.radio.sync(songAt(113));
  await flush();
  assert.deepEqual(slow.loads, [0]);
  slow.advance(20);
  slow.playing(0);
  assert.deepEqual(slow.seeks, [[21, true]]);
});

test("a reloaded song keeps the listener's place", async t => {
  const r = viewReceiver(t);
  r.radio.sync(introducedAt(105));
  await flush();
  r.radio.sync(songAt(116));
  await flush();
  r.advance(2);
  r.playing(0);
  r.advance(30);
  r.position(30);
  r.failed(5);
  r.radio.sync(songAt(148));
  await flush();
  assert.deepEqual(r.loads, [0, 30]);
});

test("another player continues a witnessed song instead of replaying its opening", async t => {
  const handlers = {};
  const Widget = () => ({
    bind(name, fn) { handlers[name] = fn; }, unbind() {}, setVolume() {}, seekTo() {}, play() {}, pause() {},
  });
  Widget.Events = { READY: "ready", PLAY_PROGRESS: "progress", PAUSE: "pause", FINISH: "finish", ERROR: "error" };
  const r = viewReceiver(t, { timers: { SC: { Widget } } });
  r.radio.sync(introducedAt(105));
  await flush();
  const first = songAt(112);
  first.playing.track = soundCloud("first").playing.track;
  r.radio.sync(first);
  await flush();
  handlers.ready();
  handlers.progress();
  r.advance(12);
  r.radio.sync(songAt(124));
  await flush();
  assert.deepEqual(r.loads, [12]);
});

test("the next song's frame is ready before the introduction ends", async t => {
  const r = viewReceiver(t);
  r.radio.sync(introducedAt(105));
  await flush();
  assert.equal(r.created.length, 0, "a listener who has not used YouTube loads nothing");
  r.radio.sync(songAt(112));
  await flush();
  r.playing(0);
  const next = introducedAt(105);
  next.now = 300;
  next.playing = { ...next.playing, id: "second-intro", started_at: 292, ends_at: 304, elapsed: 8, remaining: 4 };
  r.radio.sync(next);
  await flush();
  assert.equal(r.created.length, 2);
  assert.deepEqual(r.destroyed, [r.created[0]]);
  assert.deepEqual(r.loads, [0], "a prepared frame plays nothing");
  const song = songAt(116);
  song.now = 305;
  song.playing = { ...song.playing, id: "second-song", started_at: 304, ends_at: 484, elapsed: 1, remaining: 179 };
  r.radio.sync(song);
  await flush();
  assert.equal(r.created.length, 2, "the song uses the prepared frame");
  assert.deepEqual(r.loads, [0, 0]);
});

test("the page shows that a song is loading until it plays", async t => {
  const classes = new Set();
  const status = { classList: { toggle(name, on) { classes[on ? "add" : "delete"](name); } } };
  const r = viewReceiver(t, { display: {
    "yt-stage": { ...mount(), getBoundingClientRect: () => ({ width: 360, height: 200, left: 10, right: 370, top: 0, bottom: 200 }) },
    "listening-status": status, "np-title": {}, "np-kind": {}, "np-text": {},
  } });
  r.radio.sync(songAt(150));
  await flush();
  assert.ok(classes.has("is-loading"));
  r.playing(38);
  assert.ok(!classes.has("is-loading"));
  r.buffer();
  assert.ok(classes.has("is-loading"), "a stall in the middle of a song shows too");
  r.playing(39);
  assert.ok(!classes.has("is-loading"));
  // A listener's pause and an early end are silent, but nothing is loading.
  r.pause();
  r.radio.sync(songAt(152));
  assert.ok(!classes.has("is-loading"));
  r.playing(40);
  r.ended();
  r.radio.sync(songAt(153));
  assert.ok(!classes.has("is-loading"));
});

test("a prepared frame that is still loading does not shorten the song's own wait", async () => {
  const timers = new Map();
  const r = videoReceiver({ delayReady: true, timers: {
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  } });
  const frameWait = () => [...timers].filter(([, ms]) => ms === 10000).map(([fn]) => fn);
  r.radio.sync(songAt(112));
  await flush();
  r.ready();
  await flush();
  r.playing(0);
  r.radio.sync({ ...introducedAt(105), playing: { ...introducedAt(105).playing, id: "second-intro" } });
  await flush();
  const prepared = frameWait();
  const song = songAt(113);
  song.playing = { ...song.playing, id: "second-song" };
  r.radio.sync(song);
  await flush();
  const own = frameWait();
  assert.equal(own.length, prepared.length);
  assert.ok(own.some(fn => !prepared.includes(fn)), "the wait starts again with the song");
  r.ready();
  await flush();
  assert.equal(r.loads.length, 2);
  r.radio.stop();
});

test("video visibility holds YouTube offscreen without hijacking to a station feature", async t => {
  const r = viewReceiver(t);
  r.hide();
  const item = { track: onScreenSong(), station_fallback: null };
  r.radio.sync(withPromos(78, item));
  await flush();
  assert.deepEqual(r.loads, []);
  assert.deepEqual(r.audio.plays, []);
  assert.equal(r.radio.youtubePlayback(), "offscreen");
  r.advance(5);
  r.show();
  r.radio.sync(withPromos(73, item));
  await flush();
  assert.deepEqual(r.loads, [47]);
  assert.deepEqual(r.audio.plays, []);
});

test("video visibility holds a stand-in video offscreen instead of hijacking to a station feature", async t => {
  // Without a connected same-song provider, occlusion waits cleanly for visibility.
  for (const chosen of ["apple_music", "spotify"]) {
    const r = viewReceiver(t);
    r.listening.select(chosen);
    r.hide();
    r.radio.sync(withPromos(78, { track: onScreenSong(), station_fallback: null }));
    await flush();
    assert.deepEqual(r.loads, [], chosen);
    assert.deepEqual(r.audio.plays, [], chosen);
    assert.equal(r.radio.youtubePlayback(), "offscreen", chosen);
  }
});

test("video visibility still holds an original-only request for a listener who chose another service", async t => {
  for (const chosen of ["apple_music", "spotify", "station"]) {
    const r = viewReceiver(t);
    r.listening.select(chosen);
    r.hide();
    r.radio.sync(track("request", onScreenSong()));
    await flush();
    assert.deepEqual(r.loads, [], chosen);
    assert.deepEqual(r.audio.plays, [], chosen);
  }
});

test("an unstarted original gets its single live retry after a whole short feature", async t => {
  for (const change of ["same", "cut", "withdrawn", "hidden", "next", "error", "master", "select"]) {
    const r = timedVideoView(t);
    const item = { track: onScreenSong(), station_fallback: null };
    const song = remaining => withPromos(remaining, item);
    let reads = 0;
    r.radio.setOnTrackEnded(event => { reads++; assert.equal(event?.discardSnapshot, true); });
    r.radio.sync(song(118));
    await flush();
    r.buffer();
    r.unstarted();
    await r.until(3000)();
    assert.match(r.audio.src, /b{64}/);
    r.audio.duration = 24;
    r.audio.readyState = 4;
    r.advance(5);
    r.audio.currentTime = 5;
    const cached = song(110);
    r.radio.sync(cached);
    await flush();
    assert.deepEqual(r.audio.plays, [0]);
    assert.deepEqual(r.loads, [2]);
    const late = r.audio.onended;
    r.advance(19);
    r.audio.currentTime = 24;
    if (change === "error") r.audio.onerror();
    else {
      r.audio.ended = true;
      r.audio.onended();
    }
    await flush();
    assert.equal(reads, 1, change);
    if (change === "select") r.listening.select("auto");
    r.radio.sync(cached);
    await flush();
    assert.deepEqual(r.loads, [2], "wait for the new programme");
    assert.deepEqual(r.audio.plays, [0]);
    const next = song(change === "cut" ? 0 : 90);
    if (change === "withdrawn" || change === "select") next.playing.track = { source: "youtube" };
    if (change === "master") next.playing.station_fallback = ordinary(90).playing.station_fallback;
    if (change === "hidden") r.hide();
    r.audio.ended = false;
    r.radio.sync(change === "next" ? station(130, voice(15, 1)) : next);
    await flush();
    late();
    if (["same", "error", "master"].includes(change)) {
      assert.deepEqual(r.loads, [2, 30]);
      r.failed(5);
      await flush();
      if (change === "master") assert.equal(r.audio.src, next.playing.station_fallback.audio_url);
      else assert.match(r.audio.src, /c{64}/, "do not repeat the previous station feature");
      assert.deepEqual(r.loads, [2, 30], "no third attempt");
    } else {
      assert.deepEqual(r.loads, [2], change);
    }
  }
});

test("a feature resumed after a tab or connection loss keeps the original's only retry", async t => {
  for (const loss of ["offline", "tab", "interrupted", "other-channel"]) {
    const r = timedVideoView(t);
    const song = n => withPromos(n, { track: onScreenSong(), station_fallback: null });
    const reads = [];
    r.radio.setOnTrackEnded(event => reads.push(event?.discardSnapshot));
    r.radio.sync(song(118));
    await flush();
    r.unstarted();
    await r.until(3000)();
    assert.match(r.audio.src, /b{64}/);
    r.audio.duration = 24;
    r.audio.readyState = 4;
    r.advance(5);
    r.audio.currentTime = 5;
    if (loss === "tab" || loss === "interrupted") {
      if (loss === "tab") {
        r.hide();
        r.audio.paused = true;
        r.show();
        r.audio.paused = false;
      } else r.radio.stop({ interrupted: true });
      r.radio.sync(song(110));
      await flush();
      assert.deepEqual(r.audio.plays, [0, 5]);
    } else {
      assert.equal(r.radio.keepStationAudio({ grace: true }), true);
    }
    r.advance(19);
    r.audio.currentTime = 24;
    r.audio.ended = true;
    r.audio.onended();
    await flush();
    assert.deepEqual(reads, [true], loss);
    assert.deepEqual(r.loads, [2], loss);
    r.audio.ended = false;
    const next = song(91);
    if (loss === "other-channel") next.channel.id = "cinema";
    else {
      const relay = song(91);
      relay.continuity = true;
      delete relay.playing.station_fallback;
      delete relay.playing.station_promos;
      r.radio.sync(relay);
      await flush();
      assert.deepEqual(r.loads, [2], "wait for the origin");
    }
    r.radio.sync(next);
    await flush();
    assert.deepEqual(r.loads, [2, 29]);
    const plays = r.audio.plays.length;
    r.unstarted();
    await r.until(3000)();
    assert.equal(r.audio.plays.length, plays + Number(loss === "other-channel"), loss);
  }
});

test("unstarted video after a tab return yields to the next complete feature without replaying the last", async t => {
  const r = timedVideoView(t);
  const song = n => withPromos(n, { track: onScreenSong(), station_fallback: null });
  r.hide();
  r.radio.sync(song(89));
  await flush();
  assert.deepEqual(r.audio.plays, []);
  assert.equal(r.radio.youtubePlayback(), "offscreen");
  r.show();
  r.radio.sync(song(65));
  await flush();
  assert.deepEqual(r.loads, [55]);
  r.unstarted();
  r.position(55); // The requested offset alone is not evidence of playback.
  const late = r.until(8000);
  await r.until(3000)();
  assert.match(r.audio.src, /b{64}/);
  assert.deepEqual(r.audio.plays, [0]);
  await late();
  assert.deepEqual(r.audio.plays, [0]);
});

test("unstarted video rechecks the next full feature at handoff without another poll", async t => {
  for (const [remaining, expected] of [[28, "b"], [27, "c"], [26, null], [10, null]]) {
    const r = timedVideoView(t);
    const song = withPromos(remaining, { track: onScreenSong(), station_fallback: null, text: "Listen for the turn." });
    // At the tail a joining signal is available, but cannot justify an early switch.
    if (remaining === 10) song.playing.station_promos[0].seconds = 7;
    r.radio.sync(song);
    await flush();
    assert.equal(r.elements["np-text"].hidden, false);
    r.unstarted();
    await r.until(3000)();
    if (expected) {
      assert.equal(r.audio.src, "/interval/" + expected.repeat(64) + ".mp3");
      assert.equal(r.elements["np-title"].textContent, "Listening " + expected);
      assert.equal(r.elements["np-text"].hidden, true);
    } else {
      assert.deepEqual(r.audio.plays, []);
      assert.deepEqual(r.stops, []);
      assert.equal(r.signals.length, 0);
    }
  }
});

test("unstarted video prefers the same recording at its live position over a feature", async t => {
  const r = timedVideoView(t);
  const audio_url = "/track/local:abcdefgh";
  r.radio.sync(withPromos(78, { track: { ...onScreenSong(), alternatives: [{ audio_url }] } }));
  await flush();
  r.unstarted();
  await r.until(3000)();
  assert.equal(r.audio.src, audio_url);
  assert.deepEqual(r.audio.plays, [45]);
});

test("unstarted video gets a fresh quiet period when an empty initial buffer returns to zero", async t => {
  const r = timedVideoView(t);
  r.radio.sync(withPromos(78, { track: onScreenSong(), station_fallback: null }));
  await flush();
  r.unstarted();
  const stale = r.until(3000);
  r.buffer();
  r.advance(0.125);
  r.position(42);
  r.unstarted();
  await stale();
  assert.deepEqual(r.audio.plays, []);
  const outer = r.until(8000);
  await r.until(3000)();
  assert.deepEqual(r.audio.plays, [0]);
  await outer();
  assert.deepEqual(r.audio.plays, [0]);
});

test("unstarted video can retry the short check after a muted destination and a fresh empty buffer", async t => {
  for (const mode of ["empty", "received", "no-buffer"]) {
    const r = timedVideoView(t);
    r.radio.sync(withPromos(30, { track: onScreenSong(), station_fallback: null }));
    await flush();
    r.unstarted();
    r.mixer.toggleMute("station");
    if (mode === "received") r.loaded(0.02);
    await r.until(3000)();
    assert.deepEqual(r.audio.plays, []);
    r.loaded(0);
    r.mixer.toggleMute("station");
    if (mode !== "no-buffer") r.buffer();
    r.advance(0.125);
    r.unstarted();
    await r.until(3000)();
    assert.deepEqual(r.audio.plays, mode === "empty" ? [0] : [], mode);
    if (mode === "empty") assert.match(r.audio.src, /c{64}/);
  }
});

test("unstarted video cannot cut short a buffer that received data", async t => {
  for (const phase of ["buffer", "poll", "return"]) {
    const r = timedVideoView(t);
    const item = withPromos(78, { track: onScreenSong(), station_fallback: null });
    r.radio.sync(item);
    await flush();
    r.unstarted();
    if (phase === "buffer") r.loaded(0.1);
    r.buffer();
    if (phase === "poll") {
      r.loaded(0.1);
      r.radio.sync({ ...item });
    }
    r.loaded(phase === "return" ? 0.1 : 0);
    r.unstarted();
    r.loaded(0);
    r.unstarted();
    await r.until(3000)();
    assert.deepEqual(r.audio.plays, [], phase);
    assert.deepEqual(r.stops, [], phase);
  }
});

test("unstarted video keeps the ordinary deadline while still buffering", async t => {
  const r = timedVideoView(t);
  r.radio.sync(withPromos(78, { track: onScreenSong(), station_fallback: null }));
  await flush();
  r.unstarted();
  r.buffer();
  await r.until(3000)();
  assert.deepEqual(r.audio.plays, []);
  await r.until(8000)();
  assert.deepEqual(r.audio.plays, [0]);
});

test("unstarted video still allows a connecting or playing original its normal wait", async t => {
  for (const mode of ["no-event", "data", "buffer", "brief-buffer", "playing", "paused", "muted", "return", "choice"]) {
    const r = timedVideoView(t);
    const item = withPromos(78, { track: onScreenSong(), station_fallback: null });
    r.radio.sync(item);
    await flush();
    if (mode !== "no-event") r.unstarted();
    const late = r.until(3000);
    if (mode === "data") r.loaded(0.2);
    if (mode === "buffer" || mode === "brief-buffer") r.buffer();
    if (mode === "brief-buffer") r.unstarted();
    if (mode === "playing") r.playing(42);
    if (mode === "paused") r.pause();
    if (mode === "muted") r.radio.toggleMute();
    if (mode === "return") r.radio.onVisible();
    if (mode === "choice") r.listening.select("youtube");
    await late();
    assert.deepEqual(r.audio.plays, [], mode);
    assert.deepEqual(r.stops, [], mode);
  }
});

test("unstarted video remembers a transient load, a cued frame or a changed video", async t => {
  for (const at of ["first", "repeated", "poll", "cued", "before", "different"]) {
    const r = timedVideoView(t);
    const state = withPromos(78, { track: onScreenSong(), station_fallback: null });
    r.radio.sync(state);
    await flush();
    if (at === "before") r.cued();
    if (at === "first") r.loaded(0.25);
    r.unstarted();
    if (at === "repeated" || at === "poll") r.loaded(0.25);
    if (at === "repeated") r.unstarted();
    if (at === "poll") r.radio.sync({ ...state });
    if (at === "cued") r.cued();
    r.loaded(0);
    r.unstarted();
    if (at === "different") r.reportVideo("Y".repeat(11));
    await r.until(3000)();
    assert.deepEqual(r.audio.plays, [], at);
    assert.deepEqual(r.stops, [], at);
  }
});

test("unstarted video requires an audible destination at handoff", async t => {
  for (const scenario of ["muted", "zero", "copy"]) {
    const r = timedVideoView(t);
    const track = onScreenSong();
    if (scenario === "copy") track.alternatives = [{ audio_url: "/track/local:abcdefgh" }];
    r.radio.sync(withPromos(78, { track, station_fallback: null }));
    await flush();
    r.unstarted();
    if (scenario === "zero") r.mixer.setLevel("station", 0);
    else r.mixer.toggleMute("station");
    await r.until(3000)();
    assert.deepEqual(r.audio.plays, scenario === "copy" ? [45] : [], scenario);
    if (scenario !== "copy") assert.deepEqual(r.stops, []);
  }
});

test("unstarted video can recover once if its unheard alternative stalls or disappears", async t => {
  for (const type of ["feature", "copy"]) {
    for (const fault of ["stall", "failed", "withdrawn", "unoffered"]) {
      const r = timedVideoView(t);
      const live = withPromos(78, { track: onScreenSong(), station_fallback: null });
      live.playing.station_promos.length = type === "feature" ? 1 : 0;
      if (type === "copy") live.playing.track.alternatives = [{ audio_url: "/track/local:abcdefgh" }];
      r.radio.sync(live);
      await flush();
      r.audio.readyState = 0;
      r.unstarted();
      await r.until(3000)();
      assert.match(r.audio.src, type === "copy" ? /abcdefgh/ : /b{64}/);
      const stale = r.audio.onerror;
      if (fault === "withdrawn" || fault === "unoffered") {
        const next = withPromos(75, { track: onScreenSong(), station_promos: [], station_fallback: null });
        if (fault === "unoffered") delete next.playing.station_fallback;
        r.radio.sync(next);
      } else if (fault === "failed") r.audio.onerror();
      else await r.until(8000)();
      await flush();
      assert.deepEqual(r.loads, [42, fault === "stall" ? 53 : 45], type + " " + fault);
      stale();
      r.unstarted();
      await r.until(3000)();
      assert.equal(r.loads.length, 2);
      assert.deepEqual(r.audio.plays, []);
    }
  }
});

test("unstarted video retry needs the matching original on a fresh origin snapshot", async t => {
  for (const mode of ["relay", "revoked", "new-video"]) {
    const r = timedVideoView(t);
    const item = withPromos(78, { track: onScreenSong(), station_fallback: null });
    r.radio.sync(item);
    await flush();
    r.audio.readyState = 0;
    r.unstarted();
    await r.until(3000)();
    const failed = r.audio.onerror;
    const next = withPromos(75, { track: onScreenSong(), station_promos: [] });
    delete next.playing.station_fallback;
    if (mode === "relay") next.continuity = true;
    if (mode === "revoked") delete next.playing.track.video;
    if (mode === "new-video") next.playing.track.video = "Y".repeat(11);
    r.radio.sync(next);
    await flush();
    failed();
    await flush();
    if (mode === "new-video") assert.deepEqual(r.loads, [42, 45]);
    else assert.deepEqual(r.loads, [42], mode);
    assert.deepEqual(r.audio.plays, []);
  }
});

test("unstarted video can retry behind an unheard feature after a real YouTube failure", async t => {
  for (const fault of ["stall", "withdrawn", "error"]) {
    const r = timedVideoView(t);
    function slot(remaining) {
      const state = withPromos(remaining, { track: onScreenSong() });
      state.playing.station_fallback.seconds = 20;
      state.playing.station_promos.length = 1;
      return state;
    }
    r.audio.readyState = 4;
    r.audio.duration = 20;
    r.radio.sync(slot(110));
    await flush();
    assert.deepEqual(r.loads, [10]);
    r.failed(5);
    await flush();
    assert.equal(r.audio.src, original.audio_url);
    assert.deepEqual(r.audio.plays, [0]);
    r.advance(20);
    r.audio.currentTime = 20;
    r.audio.readyState = 0;
    r.audio.onended();
    r.radio.sync(slot(90));
    await flush();
    assert.match(r.audio.src, /b{64}/);
    if (fault === "stall") await r.until(8000)();
    else if (fault === "error") r.audio.onerror();
    else {
      const later = slot(87);
      later.playing.station_promos = [];
      r.radio.sync(later);
    }
    await flush();
    assert.deepEqual(r.loads, [10], fault);
    assert.deepEqual(r.audio.plays, [0], "a completed file must not restart");
  }
});

test("unstarted video preserves the chosen player, original-only request and the broadcast cut", async t => {
  for (const mode of ["chosen", "request", "pending", "withdrawn", "short", "feature", "speech", "next"]) {
    const r = timedVideoView(t);
    const song = n => withPromos(n, { track: onScreenSong(), station_fallback: null });
    if (mode === "chosen") r.listening.select("youtube");
    const live = mode === "request" ? track("request", onScreenSong()) : song(mode === "short" ? 25 : 78);
    if (mode === "pending") live.playing.station_fallback_pending = true;
    if (mode === "feature") live.playing.station_promos = [];
    r.radio.sync(live);
    await flush();
    r.unstarted();
    const late = r.until(3000);
    if (mode === "withdrawn") r.radio.sync(withPromos(78, { track: onScreenSong(), station_fallback: null, station_promos: [] }));
    if (mode === "speech") r.radio.sync({ state: "live", playing: voice(19, 1) });
    if (mode === "next") r.radio.sync(withPromos(78, { id: "next", track: onScreenSong(), station_fallback: null }));
    await flush();
    if (mode === "speech") r.decodes.shift()(speech(19));
    await late();
    assert.deepEqual(r.audio.plays, [], mode);
    assert.equal(r.signals.length, 0, mode);
    if (mode === "speech") assert.equal(r.starts.length, 1);
  }
});

test("video visibility holds a chosen video and original-only request until a fresh visible slot", async t => {
  for (const mode of ["chosen", "request", "withdrawn", "stage"]) {
    const r = viewReceiver(t);
    if (mode === "chosen") r.listening.select("youtube");
    const segment = mode === "chosen" ? withPromos(78, { track: onScreenSong() })
      : mode === "stage" ? { state: "live", stage: { ...onScreenSong(), id: "v1", elapsed: 2, duration: 120, show_video: true } }
      : track("request", onScreenSong());
    r.hide();
    r.radio.sync(segment);
    await flush();
    assert.deepEqual(r.loads, [], mode);
    assert.deepEqual(r.audio.plays, [], mode);
    assert.equal(r.signals.length, 0);
    r.show();
    r.radio.sync(segment);
    await flush();
    assert.deepEqual(r.loads, [], "no cached restart");
    if (mode === "withdrawn") r.radio.sync({ state: "live", playing: voice(19, 1) });
    else r.radio.sync({ ...segment }, 9);
    await flush();
    assert.deepEqual(r.loads, mode === "withdrawn" ? [] : [mode === "chosen" ? 51 : 11], mode);
  }
});

test("video visibility rechecks after frame initialization and holds active video offscreen on hide", async t => {
  for (const mode of ["delayed", "started", "playing"]) {
    const r = viewReceiver(t, { delayReady: mode === "delayed" });
    const state = withPromos(78, { track: onScreenSong(), station_fallback: null });
    r.radio.sync(state);
    await flush();
    if (mode === "playing") r.playing(42);
    r.advance(3);
    r.hide();
    if (mode === "delayed") r.ready();
    await flush();
    assert.deepEqual(r.loads, mode === "delayed" ? [] : [42], mode);
    if (mode !== "delayed") assert.ok(r.stops.length, mode);
    assert.deepEqual(r.audio.plays, [], mode);
    assert.equal(r.radio.youtubePlayback(), "offscreen", mode);
    r.radio.sync({ ...state }, 4);
    await flush();
    assert.deepEqual(r.audio.plays, [], mode);
  }
});

test("pinching and panning use the visible part of the screen, including the exact halfway point", async t => {
  const listeners = {};
  const viewport = {
    offsetLeft: 0, offsetTop: 0, width: 390, height: 350,
    addEventListener(name, fn) { listeners[name] = fn; },
  };
  const r = viewReceiver(t, { timers: { visualViewport: viewport } });
  // The entire frame is inside the layout viewport but only half is on screen.
  r.move(250);
  r.radio.sync(track("request", onScreenSong()));
  await flush();
  assert.deepEqual(r.loads, []);
  r.advance(5);
  viewport.offsetTop = 1;
  listeners.scroll();
  await flush();
  assert.deepEqual(r.loads, [7]);
  r.playing(7);
  viewport.height = 500;
  viewport.width = 180;
  listeners.resize();
  assert.equal(r.radio.youtubePlayback(), "offscreen");
  r.advance(2);
  viewport.width = 220;
  viewport.offsetLeft = 200;
  listeners.scroll();
  await flush();
  assert.deepEqual(r.loads, [7]);
  viewport.offsetLeft = 180;
  listeners.scroll();
  await flush();
  assert.deepEqual(r.loads, [7, 9]);
});

test("video visibility follows page scrolling with a keyboard open at normal zoom", async t => {
  let scroll;
  const r = viewReceiver(t, { timers: {
    visualViewport: { offsetLeft: 0, offsetTop: 0, width: 390, height: 350, scale: 1, addEventListener() {} },
    IntersectionObserver: class { observe() {} },
    addEventListener(name, fn) { if (name === "scroll") scroll = fn; },
  } });
  r.move(200);
  r.radio.sync(track("request", onScreenSong()));
  await flush();
  r.playing(2);
  r.advance(4);
  // Still fully inside the layout viewport. Neither other observer fires.
  r.move(251);
  scroll();
  assert.equal(r.radio.youtubePlayback(), "offscreen");
  r.advance(3);
  r.move(249);
  scroll();
  await flush();
  assert.deepEqual(r.loads, [2, 9]);
});

test("video visibility can rejoin the original while the station still checks an alternative", async t => {
  for (const pending of ["station_fallback_pending", "station_music_pending"]) {
    let check;
    const r = viewReceiver(t, { timers: {
      IntersectionObserver: class {
        constructor(fn) { check = fn; }
        observe() {}
      },
    } });
    const song = track("live", onScreenSong());
    song.playing[pending] = true;
    r.move(630);
    r.radio.sync(song);
    await flush();
    assert.deepEqual(r.loads, []);
    assert.deepEqual(r.audio.plays, []);
    r.advance(4);
    r.move(100);
    check();
    await flush();
    assert.deepEqual(r.loads, [6], pending);
  }
});

test("video visibility follows a play that reaches the current iframe just after hiding", async t => {
  for (const prior of ["pause", "blocked"]) {
    const r = viewReceiver(t);
    const song = track("request", onScreenSong());
    r.radio.sync(song);
    await flush();
    if (prior === "pause") {
      r.playing(2);
      r.pause();
    } else {
      r.blocked();
      assert.equal(r.elements.hear.hidden, false);
    }
    r.advance(5);
    r.hide();
    assert.deepEqual(r.stops, [], "no intent to resume yet");
    r.playing(7);
    await flush();
    assert.ok(r.stops.length);
    assert.equal(r.radio.youtubePlayback(), "offscreen", prior);
    assert.equal(r.elements.hear.hidden, true);
    r.advance(4);
    r.show();
    r.radio.sync(song, 9);
    await flush();
    assert.deepEqual(r.loads, [2], "ignore the pre-return snapshot");
    r.radio.sync({ ...song }, 9);
    await flush();
    assert.deepEqual(r.loads, [2, 11], prior);
  }
});

test("video visibility requires more than half the stage for automatic start, including late ready", async t => {
  for (const late of [false, true]) {
    const r = viewReceiver(t, { delayReady: late });
    const song = track("request", onScreenSong());
    if (!late) r.move(600);
    r.radio.sync(song);
    await flush();
    if (late) {
      r.move(601);
      r.ready();
      await flush();
    }
    assert.deepEqual(r.loads, []);
    assert.match(r.elements["listening-status"].textContent, /view|visible|화면/);
    r.move(599);
    r.radio.sync({ ...song }, 12);
    await flush();
    assert.deepEqual(r.loads, [14]);
  }
});

test("video visibility honors a pause, keeps connected copies and never adopts a manual-only file", async t => {
  const song = onScreenSong();
  const paused = viewReceiver(t);
  const item = withPromos(78, { track: song });
  paused.radio.sync(item);
  await flush();
  paused.playing(42);
  paused.pause();
  paused.hide();
  paused.radio.sync({ ...item }, 4);
  paused.show();
  paused.radio.sync({ ...item }, 7);
  await flush();
  assert.deepEqual(paused.loads, [42]);
  assert.deepEqual(paused.audio.plays, []);
  const other = viewReceiver(t);
  other.hide();
  const audio_url = "/track/local:abcdefgh";
  other.radio.sync(withPromos(78, { track: { ...song, alternatives: [{ audio_url }] } }));
  await flush();
  assert.deepEqual(other.loads, []);
  assert.equal(other.audio.src, audio_url);
  assert.deepEqual(other.audio.plays, [42]);
  const manual = viewReceiver(t);
  manual.hide();
  const restricted = ordinary(78, { track: song });
  restricted.playing.station_fallback.manual_only = true;
  manual.radio.sync(restricted);
  await flush();
  assert.deepEqual(manual.loads, []);
  assert.deepEqual(manual.audio.plays, []);
});

test("video visibility stops even if the page hides again during a foreground refresh", async t => {
  const r = viewReceiver(t);
  const song = track("authorized", onScreenSong());
  r.radio.sync(song);
  await flush();
  r.playing(2);
  r.radio.onVisible();
  r.hide();
  await flush();
  assert.ok(r.stops.length);
  assert.deepEqual(r.audio.plays, []);
  r.radio.sync(song, 8);
  r.show();
  r.radio.sync({ ...song }, 11);
  await flush();
  assert.deepEqual(r.loads, [2, 13]);
});

test("video visibility restores a prior Apple grant before a hidden video masks it", async t => {
  for (const mode of ["hidden", "pending", "offscreen", "denied", "equivalent", "request", "no-grant"]) {
    const calls = [];
    const r = viewReceiver(t, { timers: {
      fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
      MusicKit: { configure: async () => ({
        isAuthorized: !["denied", "no-grant"].includes(mode), authorize() { calls.push("unexpected prompt"); },
        setQueue({ song }) { calls.push(song); }, async play() {},
        async seekToTime(at) { calls.push(at); }, stop() {},
      }) },
    } });
    r.radio.setCapabilities({ apple_music: true });
    if (mode === "offscreen") r.move(640);
    else r.hide();
    const state = ordinary(78);
    if (mode === "pending") {
      delete state.playing.station_fallback;
      state.playing.station_fallback_pending = true;
    }
    const apple = { source: "apple_music", apple_song: "111" };
    const requested = mode === "request" || mode === "no-grant";
    if (requested) delete state.playing.station_fallback;
    state.playing.track = requested || mode === "equivalent" ? { ...onScreenSong(), alternatives: [apple] }
      : { ...apple, alternatives: [onScreenSong()] };
    r.radio.sync(state);
    await flush();
    await flush();
    assert.deepEqual(calls, ["denied", "no-grant"].includes(mode) ? [] : ["111", 42], mode);
    assert.equal(r.embed.children.length, 0, mode);
    assert.deepEqual(r.audio.plays, [], mode);
    assert.deepEqual(r.loads, [], mode);
  }
});

test("video visibility rechecks minimum size even without an intersection change", async t => {
  for (const chosen of [true, false]) {
    const r = viewReceiver(t);
    if (chosen) r.listening.select("youtube");
    const state = track("request", onScreenSong());
    r.radio.sync(state);
    await flush();
    r.playing(2);
    r.resize(199);
    r.radio.sync({ ...state }, 7);
    await flush();
    assert.equal(r.radio.youtubePlayback(), "offscreen");
    assert.ok(r.stops.length);
    r.resize(200);
    r.radio.sync({ ...state }, 10);
    await flush();
    assert.deepEqual(r.loads, [2, 12]);
  }
});
