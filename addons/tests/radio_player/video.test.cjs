// A YouTube song that is playing: pauses, stalls, errors, its cut and the report that borrows it.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const {
  flush, media, receiver, speech, voice, song, stage, track, declaredVideo, spotify, apple, videoReceiver,
  viewReceiver, onScreenSong, timedVideoView, original, withOriginal, checkingSong, announcedSong,
  timedReceiver, ordinary, withPromos,
} = require("./fixture.cjs");

test("restoring sound retries only the blocked stage video at the current live position", async () => {
  for (const action of ["mute", "volume", "music", "hear"]) {
    const { radio, video, mixer, elements, advance } = receiver();
    const state = { state: "live", playing: null, stage: stage(5) };
    video.paused = true;
    video.play = async () => { throw Object.assign(new Error(), { name: "NotAllowedError" }); };
    radio.sync(state);
    await flush();
    assert.equal(elements.hear.hidden, false);
    if (action === "mute") radio.toggleMute();
    if (action === "volume") radio.setVolume(0);
    if (action === "music") mixer.toggleMute("music");
    assert.equal(elements.hear.hidden, action !== "hear");
    advance(3);
    radio.sync(state, 3);
    assert.equal(elements.hear.hidden, action !== "hear");
    video.play = media().play;
    if (action === "mute") radio.toggleMute();
    if (action === "volume") radio.setVolume(55);
    if (action === "music") mixer.toggleMute("music");
    if (action === "hear") radio.unmuteNow();
    await flush();
    radio.sync(state, 3);
    assert.deepEqual(video.plays, [8]);
    assert.equal(elements.hear.hidden, true);
    radio.stop();
  }
});

test("a video blocked while Music is silent waits for both faders before retrying", async () => {
  const { radio, mixer, video, elements, advance } = receiver();
  const live = { state: "live", playing: null, stage: stage(5) };
  video.play = async () => { throw new Error("blocked"); };
  radio.sync(live);
  mixer.setLevel("music", 0);
  await flush();
  assert.equal(elements.hear.hidden, true);
  radio.sync(live);
  assert.equal(elements.hear.hidden, true);
  video.play = media().play;
  radio.toggleMute();
  radio.toggleMute();
  assert.deepEqual(video.plays, []);
  advance(4);
  mixer.setLevel("music", 50);
  mixer.setLevel("music", 80);
  await flush();
  assert.deepEqual(video.plays, [9]);
  assert.equal(video.muted, false);
  assert.equal(elements.hear.hidden, true);
  radio.stop();
});

test("a late rejection from an earlier load of the same video cannot request a tap", async () => {
  const { radio, video, elements } = receiver();
  const state = { state: "live", playing: null, stage: stage(5) };
  let reject;
  video.play = () => new Promise((_, fail) => { reject = fail; });
  radio.sync(state);
  video.play = media().play;
  radio.sync(state, 2, { force: true });
  reject(new Error("interrupted"));
  await flush();
  assert.equal(elements.hear.hidden, true);
  radio.toggleMute();
  radio.toggleMute();
  assert.deepEqual(video.plays, [7]);
  radio.stop();
});

test("the last fraction of a local track and stage video never replays the beginning", () => {
  for (const elapsed of [179.8, 180, 180.1]) {
    const { radio, audio, video } = receiver();
    radio.sync({ state: "live", playing: song(elapsed), stage: stage(elapsed) });
    const expected = elapsed < 180 ? [elapsed] : [];
    assert.deepEqual(audio.plays, expected);
    assert.deepEqual(video.plays, expected);
  }
});

async function initialVideoLoad() {
  const timers = new Map();
  const r = videoReceiver({ timers: {
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  } });
  const song = track("live", { video: "A".repeat(11) });
  r.radio.sync(song);
  await flush();
  async function expire() {
    for (const [fn, ms] of [...timers]) {
      timers.delete(fn);
      r.advance(ms / 1000);
      fn();
    }
    await flush();
  }
  return { r, song, expire };
}

test("a YouTube HTML5 error while the first load buffers retries on a fresh frame only once", async () => {
  for (const expired of [false, true]) {
    const { r, song, expire } = await initialVideoLoad();
    const first = r.events;
    r.unstarted();
    r.buffer();
    r.unstarted();
    if (expired) {
      await expire();
      assert.equal(r.radio.youtubePlayback(), "retry");
    }
    r.failed(5);
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 32 } });
    await flush();
    assert.deepEqual(r.destroyed, [first]);
    assert.deepEqual(r.loads, [2, 32]);
    first.onError({ data: 5 });
    first.onAutoplayBlocked();
    assert.equal(r.radio.youtubePlayback(), "waiting");
    r.buffer();
    r.failed(5);
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 45 } });
    await flush();
    assert.deepEqual(r.loads, [2, 32]);
    assert.equal(r.radio.youtubePlayback(), "retry");
    r.radio.stop();
  }
});

test("a pause during the first YouTube load survives a later HTML5 error", async () => {
  for (const phase of ["loading", "expired", "blocked"]) {
    const { r, song, expire } = await initialVideoLoad();
    r.buffer();
    if (phase === "blocked") r.blocked();
    if (phase === "expired") await expire();
    r.pause();
    r.failed(5);
    r.radio.sync(song, 16);
    await flush();
    r.radio.onVisible();
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 25 } });
    await flush();
    assert.deepEqual(r.loads, [2], phase);
    assert.deepEqual(r.destroyed, [], phase);
    assert.equal(r.radio.youtubePlayback(), "retry", phase);
    r.radio.unmuteNow();
    await flush();
    assert.deepEqual(r.loads, [2, 25], phase);
    r.radio.stop();
  }
});

test("a failed YouTube replacement still counts before the first poll on tab return", async () => {
  const r = videoReceiver({ delayReady: true });
  const song = track("live", { video: "A".repeat(11) });
  r.radio.sync(song);
  await flush();
  r.ready();
  await flush();
  r.buffer();
  r.failed(5);
  r.radio.sync(song, 10);
  await flush();
  const replacement = r.events;
  r.radio.onVisible();
  r.failed(5);
  await flush();
  r.radio.sync({ ...song }, 20);
  await flush();
  assert.equal(r.events, replacement);
  assert.equal(r.radio.youtubePlayback(), "retry");
  r.radio.unmuteNow();
  await flush();
  r.ready();
  await flush();
  assert.deepEqual(r.loads, [2, 22]);
  r.radio.stop();
});

test("a paused standalone stage honors Hear on return unless paused again", async () => {
  for (const pausedAgain of [false, true]) {
    const r = videoReceiver();
    const stage = { id: "intro", show_video: true, video: "A".repeat(11), elapsed: 2, duration: 120 };
    const air = { state: "live", stage, playing: null };
    r.radio.sync(air);
    await flush();
    r.buffer();
    r.pause();
    r.failed(5);
    r.radio.onVisible();
    r.radio.unmuteNow();
    await flush();
    assert.deepEqual(r.loads, [2]);
    if (pausedAgain) r.pause();
    r.radio.sync({ ...air }, 20);
    await flush();
    assert.deepEqual(r.loads, pausedAgain ? [2] : [2, 22]);
    assert.equal(r.radio.youtubePlayback(), pausedAgain ? "retry" : "waiting");
    r.radio.stop();
  }
});

test("a stage replacement that fails to initialize waits for the listener", async () => {
  for (const withLine of [false, true]) {
    const r = videoReceiver({ delayReady: true });
    const stage = { id: "intro", show_video: true, video: "A".repeat(11), elapsed: 2, duration: 120 };
    const air = { state: "live", stage, playing: withLine
      ? { id: "silent", kind: "spot", elapsed: 2, duration: 120 } : null };
    r.radio.sync(air);
    await flush();
    r.ready();
    await flush();
    r.buffer();
    r.failed(5);
    r.radio.sync(air, 4);
    await flush();
    const replacement = r.events;
    r.failed(5);
    await flush();
    r.radio.sync(air, 7);
    await flush();
    assert.equal(r.events, replacement);
    assert.equal(r.radio.youtubePlayback(), "retry");
    r.radio.sync({ state: "live", playing: voice(12, 1) });
    await flush();
    assert.equal(r.decodes.length, 1);
    r.radio.stop();
  }
});

test("a mid-song YouTube HTML5 error gets one fresh player at the station position", async () => {
  const r = videoReceiver();
  const song = track("live", { video: "A".repeat(11) });
  r.radio.sync(song);
  await flush();
  const first = r.events;
  r.playing(2);
  r.advance(56);
  r.position(58);
  r.buffer();
  r.failed(5);
  r.radio.onVisible();
  r.radio.sync(song);
  await flush();
  assert.deepEqual(r.loads, [2]);
  r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 63 } });
  await flush();
  assert.notEqual(r.events, first);
  assert.deepEqual(r.destroyed, [first]);
  assert.deepEqual(r.loads, [2, 63]);
  const second = r.events;
  first.onError({ data: 5 });
  first.onAutoplayBlocked();
  r.playing(63);
  assert.equal(r.radio.youtubePlayback(), "playing");
  r.failed(5);
  r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 68 } });
  await flush();
  assert.deepEqual(r.loads, [2, 63]);
  assert.equal(r.events, second);
  assert.equal(r.radio.youtubePlayback(), "retry");
  r.radio.sync({ state: "live", playing: voice(12, 1) });
  await flush();
  assert.equal(r.decodes.length, 1);
  r.radio.stop();
});

test("tab returns never renew a pending or exhausted YouTube retry", async () => {
  for (const readyBeforePoll of [false, true]) {
    const r = videoReceiver({ delayReady: true });
    const song = track("live", { video: "A".repeat(11) });
    const at = elapsed => ({ ...song, playing: { ...song.playing, elapsed } });
    r.radio.sync(at(2));
    await flush();
    r.ready();
    await flush();
    r.playing(2);
    r.failed(5);
    r.radio.sync(at(20));
    await flush();
    r.radio.onVisible();
    if (readyBeforePoll) r.ready();
    await flush();
    assert.deepEqual(r.loads, [2]);
    r.radio.sync(at(22));
    if (!readyBeforePoll) r.ready();
    await flush();
    assert.deepEqual(r.loads, [2, 22]);
    r.radio.onVisible();
    r.radio.sync(at(23));
    await flush();
    assert.deepEqual(r.loads, [2, 22]);
    r.playing(23);
    r.failed(5);
    r.radio.sync(at(25));
    await flush();
    assert.equal(r.radio.youtubePlayback(), "retry");
    for (const elapsed of [26, 30]) {
      r.radio.onVisible();
      r.radio.sync(at(elapsed));
      await flush();
      assert.equal(r.radio.youtubePlayback(), "retry");
      assert.equal(r.destroyed.length, 1);
      assert.deepEqual(r.loads, [2, 22]);
    }
    r.radio.unmuteNow();
    await flush();
    r.ready();
    await flush();
    assert.deepEqual(r.loads, [2, 22, 30]);
    r.radio.stop();
  }
});

test("tab return still recovers a YouTube replacement that had played and then stopped", async () => {
  for (const [data, late] of [[-1, false], [-1, true], [5, false], [5, true]]) {
    const r = videoReceiver();
    const song = track("live", { video: "A".repeat(11) });
    const at = elapsed => ({ ...song, playing: { ...song.playing, elapsed } });
    r.radio.sync(song);
    await flush();
    r.playing(2);
    r.failed();
    r.radio.sync(at(20));
    await flush();
    r.playing(20);
    if (!late) r.events.onStateChange({ data });
    r.radio.onVisible();
    if (late) r.events.onStateChange({ data });
    r.radio.sync(at(40));
    await flush();
    assert.deepEqual(r.loads, [2, 20, 40]);
    r.playing(40);
    r.failed();
    r.radio.onVisible();
    r.radio.sync(at(45));
    await flush();
    assert.equal(r.radio.youtubePlayback(), "retry");
    assert.deepEqual(r.loads, [2, 20, 40]);
    r.radio.stop();
  }
});

test("a failed YouTube replacement waits through mute for a new choice or a live retry", async () => {
  for (const click of ["hear", "choose"]) {
    const r = videoReceiver();
    const song = track("slot", { video: "A".repeat(11) });
    r.radio.sync(song);
    await flush();
    r.playing(2);
    r.failed();
    r.radio.sync(song, 15);
    await flush();
    r.playing(17);
    r.failed();
    r.mixer.toggleMute("music");
    r.mixer.toggleMute("music");
    r.radio.toggleMute();
    r.radio.toggleMute();
    await flush();
    assert.deepEqual(r.loads, [2, 17]);
    assert.equal(r.radio.youtubePlayback(), "retry");
    assert.equal(r.elements.hear.hidden, false);
    r.radio.onVisible();
    if (click === "choose") r.listening.select("youtube");
    else r.radio.unmuteNow();
    await flush();
    assert.deepEqual(r.loads, [2, 17]);
    r.radio.sync({ ...song }, 40);
    await flush();
    assert.deepEqual(r.loads, [2, 17, 42]);
    r.radio.stop();
  }
});

test("retrying a paused replacement on tab return honors a newer player decision", async () => {
  for (const click of ["hear", "choose"]) {
    for (const outcome of ["retry", "pause", "playing"]) {
      const r = videoReceiver();
      const song = track("live", { video: "A".repeat(11) });
      r.radio.sync(song);
      await flush();
      r.playing(2);
      r.failed();
      r.radio.sync({ ...song }, 15);
      await flush();
      r.unstarted();
      r.pause();
      r.blocked();
      r.radio.onVisible();
      if (click === "choose") r.listening.select("youtube");
      else r.radio.unmuteNow();
      await flush();
      assert.deepEqual(r.loads, [2, 17]);
      if (outcome === "pause") r.pause();
      if (outcome === "playing") r.playing(42);
      r.radio.sync({ ...song }, 40);
      await flush();
      assert.deepEqual(r.loads, outcome === "retry" ? [2, 17, 42] : [2, 17], click + " " + outcome);
      if (outcome === "pause") assert.equal(r.radio.youtubePlayback(), "retry");
      r.radio.stop();
    }
  }
});

test("YouTube recovery does not replace a blocked frame or start a song beyond its cut", async () => {
  for (const action of ["embed", "initial", "stop", "expired", "mute"]) {
    const r = videoReceiver();
    const song = track("slot", { video: "A".repeat(11) });
    r.radio.sync(song);
    await flush();
    const first = r.events;
    if (action !== "initial") r.playing(2);
    if (action === "mute") r.mixer.setLevel("music", 0);
    r.failed(action === "embed" ? 150 : 5);
    if (action === "stop") r.radio.toggleTune();
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: action === "expired" ? 123 : 40 } });
    await flush();
    assert.equal(r.events, first, action);
    if (["stop", "expired", "mute"].includes(action)) assert.deepEqual(r.loads, [2], action);
    r.radio.stop();
  }
});

test("the music mute on YouTube is not reported as an autoplay error", async () => {
  const r = videoReceiver();
  r.mixer.toggleMute("music");
  r.radio.sync(track("jazz", { video: "A".repeat(11) }));
  await flush();
  r.playing(2);
  assert.equal(r.elements.hear.hidden, true);
  assert.equal(r.radio.youtubePlayback(), null);
  r.mixer.toggleMute("music");
  assert.equal(r.elements.hear.hidden, true);
  assert.equal(r.radio.youtubePlayback(), "playing");
  assert.equal(r.loads.length, 1);
  r.radio.stop();
});

test("a Music mute keeps the matched YouTube route through autoplay and startup timeouts", async () => {
  for (const signal of ["blocked", "timeout"]) {
    const timers = new Set();
    const r = videoReceiver({ timers: {
      setTimeout(fn) { timers.add(fn); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    } });
    const matched = id => withOriginal(track(id, { apple_song: "111", alternatives: declaredVideo("A".repeat(11)) }));
    r.mixer.toggleMute("music");
    r.radio.sync(matched("first"));
    await flush();
    const first = r.events;
    if (signal === "blocked") first.onAutoplayBlocked();
    else for (const fire of [...timers]) fire();
    assert.deepEqual(r.audio.plays, []);
    assert.equal(r.elements.hear.hidden, true);
    r.radio.toggleMute();
    r.radio.toggleMute();
    await flush();
    assert.deepEqual(r.loads, [2]);
    r.advance(4);
    r.mixer.toggleMute("music");
    await flush();
    assert.deepEqual(r.loads, [2, 6]);
    first.onAutoplayBlocked();
    first.onError({ data: 150 });
    assert.deepEqual(r.audio.plays, []);
    r.playing(6);
    assert.equal(r.radio.youtubePlayback(), "playing");
    r.radio.sync(matched("next"));
    await flush();
    assert.deepEqual(r.loads, [2, 6, 2]);
    assert.deepEqual(r.audio.plays, []);
    r.radio.stop();
  }
});

test("Music mute defers an unbacked YouTube retry but still honors an embedding error", async () => {
  const r = videoReceiver();
  const song = track("first", { video: "A".repeat(11) });
  r.mixer.setLevel("music", 0);
  r.radio.sync(song);
  await flush();
  r.failed();
  r.radio.sync(song, 3);
  await flush();
  assert.deepEqual(r.loads, [2]);
  assert.equal(r.elements.hear.hidden, true);
  r.mixer.reset();
  await flush();
  assert.deepEqual(r.loads, [2, 5]);
  r.mixer.toggleMute("music");
  r.radio.sync(withOriginal(track("next", { apple_song: "111", alternatives: declaredVideo("B".repeat(11)) })));
  await flush();
  r.failed(150);
  assert.deepEqual(r.audio.plays, [2]);
  assert.equal(r.audio.src, original.audio_url);
  r.radio.stop();
});

test("a song that resumed just before focus catches up once on the fresh station clock", async () => {
  const r = videoReceiver();
  const first = track("jazz", { video: "A".repeat(11) });
  r.radio.sync(first);
  await flush();
  r.playing(2);
  r.advance(96);
  r.position(12);
  r.radio.onVisible();
  r.radio.sync(first);
  assert.deepEqual(r.seeks, []);
  const now = { ...first, playing: { ...first.playing, elapsed: 98, remaining: 22 } };
  r.radio.sync(now, 0.5);
  assert.deepEqual(r.seeks, [[98.5, true]]);
  r.playing(12);
  r.radio.sync({ ...now });
  assert.deepEqual(r.seeks, [[98.5, true]]);
  assert.deepEqual(r.loads, [2]);
  r.radio.stop();
});

test("a late YouTube start joins live once, never rewinding a healthy listener", async () => {
  for (const [at, expected] of [[0, [[17, true]]], [16.6, []], [18, []]]) {
    const r = videoReceiver();
    r.radio.sync(track("jazz", { video: "A".repeat(11) }));
    await flush();
    r.advance(15);
    r.playing(at);
    r.playing(0);
    assert.deepEqual(r.seeks, expected);
    assert.deepEqual(r.loads, [2]);
    r.radio.stop();
  }
});

test("fresh same-song clocks govern both pending iframe load and first playback", async () => {
  for (const delayReady of [false, true]) {
    for (const [first, current, remaining] of [[118, 4, 1], [118, 48, 72], [2, 6, 114]]) {
      const r = videoReceiver({ delayReady });
      const at = (elapsed, left) => ({
        state: "live", playing: { ...track("cut", { video: "B".repeat(11) }).playing, elapsed, remaining: left },
      });
      r.radio.sync(at(2, first));
      await flush();
      r.advance(1);
      r.radio.sync(at(current, remaining), 0.5);
      r.advance(2);
      if (delayReady) {
        r.ready();
        await flush();
      } else r.playing(0);
      if (remaining === 1) {
        assert.equal(r.stops.length, 1);
        assert.deepEqual(r.seeks, []);
        assert.deepEqual(r.loads, delayReady ? [] : [2]);
      } else {
        assert.deepEqual(r.loads, delayReady ? [current + 2] : [2]);
        assert.deepEqual(r.seeks, delayReady ? [] : [[current + 2.5, true]]);
      }
      r.radio.stop();
    }
  }
});

test("a pending seek just before focus is not sent twice, but a new live position wins", async () => {
  for (const target of [48, 48.5, 58]) {
    const r = videoReceiver();
    const clip = track("live", { video: "B".repeat(11) });
    r.radio.sync(clip);
    await flush();
    r.advance(46);
    r.playing(10);
    r.radio.onVisible();
    r.advance(0.5);
    r.radio.sync({ ...clip, playing: { ...clip.playing, elapsed: target } });
    assert.deepEqual(r.seeks, target === 58 ? [[48, true], [58, true]] : [[48, true]]);
    r.radio.stop();
  }
});

test("a live seek can buffer across refocus without reloading or losing a changed clock", async () => {
  for (const target of [48.5, 58]) {
    const r = videoReceiver({ seekEvents: [3] });
    const clip = track("live", { video: "B".repeat(11) });
    r.radio.sync(clip);
    await flush();
    r.advance(46);
    r.playing(10);
    r.radio.onVisible();
    r.advance(0.5);
    r.radio.sync({ ...clip, playing: { ...clip.playing, elapsed: target, remaining: 120 - target } });
    await flush();
    r.playing(48);
    assert.deepEqual(r.loads, [2]);
    assert.deepEqual(r.stops, []);
    assert.deepEqual(r.seeks, target === 58 ? [[48, true], [58, true]] : [[48, true]]);
    r.radio.stop();
  }
});

test("a seek finishing past the latest cutoff hands the deck back once", async () => {
  for (const [remaining, seekEvents] of [[4, [3]], [118, [2, 3]], [118, [3, 2, 3]]]) {
    const r = videoReceiver({ seekEvents });
    const clip = track("cut", { video: "B".repeat(11) });
    let ended = 0;
    r.radio.setOnTrackEnded(() => { ended++; });
    r.radio.sync({ ...clip, playing: { ...clip.playing, remaining } });
    await flush();
    r.advance(3);
    r.playing(0);
    assert.deepEqual(r.seeks, [[5, true]]);
    if (remaining === 118) r.radio.sync({ ...clip, playing: { ...clip.playing, elapsed: 5, remaining: 1 } });
    r.advance(2);
    r.playing(5);
    assert.equal(ended, 1);
    assert.equal(r.stops.length, 1);
    assert.equal(r.radio.youtubePlayback(), null);
    r.radio.stop();
  }
});

test("a buffered seek offers retry without playing a backup over a manual pause", async () => {
  const video = "B".repeat(11);
  for (const [source, seekEvents] of [
    [{ video }, [3, 2]], [{ video }, [2, 3]],
    [{ apple_song: "111", alternatives: declaredVideo(video) }, [3, 2]],
    [{ apple_song: "111", alternatives: declaredVideo(video) }, [2, 3]],
  ]) {
    const timers = new Set();
    const r = videoReceiver({ seekEvents, timers: {
      setTimeout(fn) { timers.add(fn); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    } });
    const clip = track("buffer", source);
    clip.playing.station_music = { title: "Station", audio_url: "/interval/" + "a".repeat(64) + ".mp3", seconds: 180 };
    r.radio.sync(clip);
    await flush();
    r.playing(0);
    for (const expire of [...timers]) expire();
    await flush();
    assert.deepEqual(r.audio.plays, []);
    assert.equal(r.radio.youtubePlayback() === "retry", seekEvents.at(-1) === 3);
    assert.equal(r.elements.hear.hidden, seekEvents.at(-1) === 2);
    r.radio.stop();
  }
});

test("an automatic reload measures progress from the new request on the same iframe", async () => {
  const timers = new Set();
  const r = videoReceiver({ timers: {
    setTimeout(fn) { timers.add(fn); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  } });
  const song = track("live", { video: "A".repeat(11) });
  r.radio.sync(song);
  await flush();
  r.playing(2);
  r.loaded(1);
  r.failed();
  r.radio.sync(song);
  await flush();
  assert.deepEqual(r.loads, [2, 2]);
  r.buffer();
  r.loaded(0.25);
  for (const fire of [...timers]) fire();
  assert.equal(r.radio.youtubePlayback(), "waiting");
  assert.equal(r.elements.hear.hidden, true);
  r.radio.stop();
});

async function bufferingVideo({ starting = false, seek = false, extra = {}, beforePause = null } = {}) {
  const pending = new Map();
  const r = videoReceiver({ seekEvents: seek ? [3] : [], timers: {
    setTimeout(fn, ms) { pending.set(fn, ms); return fn; },
    clearTimeout(fn) { pending.delete(fn); },
  } });
  const clip = announcedSong(60, { track: { video: "B".repeat(11) }, ...extra });
  r.radio.sync(clip);
  await flush();
  if (beforePause) {
    if (beforePause === "unstarted") r.unstarted();
    r.pause();
  } else if (starting) {
    // The iframe can report BUFFERING then UNSTARTED before the first PLAYING.
    r.buffer();
    r.unstarted();
  } else if (seek) {
    r.playing(12);
    assert.deepEqual(r.seeks, [[60, true]]);
  } else {
    r.playing(60);
    r.advance(3);
    r.position(63);
    r.buffer();
  }
  // Keep the original callback to exercise cancellation races too.
  const first = [...pending];
  async function expire(timers = [...pending]) {
    for (const [callback, ms] of timers) {
      pending.delete(callback);
      r.advance(ms / 1000);
      callback();
    }
    await flush();
  }
  return { ...r, clip, expire: () => expire(first), expireNext: () => expire() };
}

test("buffer progress keeps the selected recording through startup, a seek and mid-song", async () => {
  for (const phase of [{ starting: true }, { seek: true }, {}]) {
    const r = await bufferingVideo(phase);
    r.loaded(0.25);
    await r.expire();
    assert.deepEqual(r.audio.plays, []);
    assert.equal(r.radio.youtubePlayback(), "waiting");
    assert.equal(r.elements.hear.hidden, true);
    r.buffer();
    r.loaded(0.5);
    await r.expireNext();
    assert.deepEqual(r.audio.plays, []);
    r.playing(80);
    await r.expireNext();
    assert.deepEqual(r.loads, [60]);
    assert.equal(r.radio.youtubePlayback(), "playing");
    assert.deepEqual(r.audio.plays, []);
    r.radio.stop();
  }
});

test("a genuine block acts immediately and an unchanged buffer still expires once", async () => {
  for (const outcome of ["blocked", "stuck", "cut"]) {
    const r = await bufferingVideo({ starting: true });
    r.loaded(0.25);
    if (outcome === "blocked") {
      r.blocked();
      await flush();
      assert.deepEqual(r.audio.plays, [0]);
    } else {
      await r.expire();
      assert.deepEqual(r.audio.plays, []);
      if (outcome === "cut") r.radio.sync(announcedSong(1, { track: r.clip.playing.track }));
    }
    await r.expireNext();
    assert.deepEqual(r.audio.plays, outcome === "cut" ? [] : [0], outcome);
    assert.equal(r.radio.youtubePlayback(), null);
    r.radio.stop();
  }
});

test("YouTube state changes alone cannot reset a pending stall check", async () => {
  for (const seek of [false, true]) {
    for (const resumeBuffer of [false, true]) {
      const r = await bufferingVideo({ seek });
      r.loaded(0.25);
      await r.expire();
      r.unstarted();
      if (resumeBuffer) r.buffer();
      await r.expireNext();
      assert.deepEqual(r.audio.plays, [0]);
      assert.equal(r.stops.length, 1);
      r.radio.stop();
    }
  }
});

test("a frame that goes idle after playback still has a deadline without a tab change", async () => {
  for (const progress of ["none", "buffer", "data"]) {
    const r = await bufferingVideo({ starting: true });
    r.playing(60);
    r.unstarted();
    if (progress !== "none") {
      if (progress === "buffer") r.buffer();
      else r.loaded(0.5);
      r.radio.onVisible();
      r.radio.sync({ ...r.clip });
      await flush();
      assert.deepEqual(r.loads, [60], progress);
    }
    await r.expireNext();
    if (progress === "data") {
      assert.deepEqual(r.audio.plays, []);
      await r.expireNext();
    }
    assert.deepEqual(r.audio.plays, [0], progress);
    r.radio.stop();
  }
});

test("a pause before first playback survives timeout, autoplay rejection and a tab return", async () => {
  for (const blocked of [false, true]) {
    const r = await bufferingVideo({ starting: true });
    r.pause();
    if (blocked) r.blocked();
    await r.expire();
    r.radio.onVisible();
    r.radio.sync(announcedSong(50, { track: r.clip.playing.track }));
    await flush();
    assert.deepEqual(r.audio.plays, []);
    assert.deepEqual(r.loads, [60]);
    assert.equal(r.elements.hear.hidden, !blocked);
    r.playing(70);
    assert.equal(r.radio.youtubePlayback(), "playing");
    r.radio.stop();
  }
});

test("an early pause followed by buffering or a block can offer retry without changing songs", async () => {
  for (const beforePause of ["initial", "unstarted"]) {
    for (const result of ["blocked", "error", "buffering"]) {
      const r = await bufferingVideo({ beforePause });
      if (result === "blocked") r.blocked();
      else if (result === "error") r.failed(150);
      else r.buffer();
      await r.expireNext();
      assert.deepEqual(r.audio.plays, []);
      assert.equal(r.radio.youtubePlayback(), "retry");
      assert.equal(r.elements.hear.hidden, false);
      r.radio.stop();
    }
  }
});

test("an explicit retry during focus waits for the same live slot and honors a newer pause", async () => {
  for (const action of ["return", "pause", "next", "resumed"]) {
    const r = await bufferingVideo({ beforePause: "unstarted" });
    r.blocked();
    r.radio.onVisible();
    r.radio.unmuteNow();
    r.radio.sync(r.clip);
    await flush();
    assert.deepEqual(r.loads, [60]);
    if (action === "pause") r.pause();
    if (action === "resumed") r.playing(68);
    const fresh = action === "next" ? { id: "next", track: { video: "C".repeat(11) } }
      : { track: r.clip.playing.track };
    r.radio.sync(announcedSong(51, fresh));
    await flush();
    const expected = action === "return" || action === "next" ? [60, 69] : [60];
    assert.deepEqual(r.loads, expected, action);
    assert.deepEqual(r.audio.plays, []);
    r.radio.stop();
  }
});

test("a blocked, paused start needs an explicit retry and retires the previous iframe", async () => {
  for (const muted of [false, true]) {
    const r = await bufferingVideo({ starting: true });
    const old = r.events;
    if (muted) r.radio.toggleMute();
    r.pause();
    r.blocked();
    await r.expire();
    if (muted) {
      assert.equal(r.elements.hear.hidden, true);
      r.radio.toggleMute();
      await flush();
    }
    assert.equal(r.elements.hear.hidden, false);
    assert.deepEqual(r.loads, [60]);
    r.radio.unmuteNow();
    await flush();
    assert.equal(r.loads.length, 2);
    old.onAutoplayBlocked();
    old.onError({ data: 150 });
    await flush();
    assert.deepEqual(r.audio.plays, []);
    r.playing(70);
    assert.equal(r.radio.youtubePlayback(), "playing");
    r.radio.stop();
  }
});

test("a late YouTube result respects the new cut while first playback is still loading", async () => {
  for (const result of ["blocked", "error", "resumed"]) {
    const r = await bufferingVideo({ starting: true });
    let ended = 0;
    r.radio.setOnTrackEnded(() => { ended++; });
    r.loaded(0.25);
    await r.expire();
    r.radio.onVisible();
    r.radio.sync(announcedSong(1, { track: r.clip.playing.track }));
    await flush();
    assert.deepEqual(r.loads, [60]);
    r.advance(2);
    if (result === "blocked") r.blocked();
    if (result === "error") r.failed(150);
    if (result === "resumed") r.playing(60);
    await r.expireNext();
    assert.equal(ended, 1);
    assert.equal(r.radio.youtubePlayback(), null);
    assert.equal(r.elements.hear.hidden, true);
    assert.deepEqual(r.audio.plays, []);
    r.radio.stop();
  }
});

test("a YouTube song stuck mid-play switches once, starting at the station announcement", async () => {
  const r = await bufferingVideo();
  r.buffer();
  assert.deepEqual(r.audio.plays, []);
  await r.expire();
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.radio.youtubePlayback(), null);
  assert.equal(r.stops.length, 1);
  r.radio.sync(r.clip);
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  r.radio.stop();
});

test("late buffering timeouts respect the listener, playback progress and station cutoff", async () => {
  for (const action of ["pause", "resume", "progress", "mute", "stop", "next", "cut"]) {
    const r = await bufferingVideo();
    if (action === "pause") { r.pause(); r.buffer(); }
    if (action === "resume") r.playing(64);
    if (action === "progress") r.position(64);
    if (action === "mute") r.radio.toggleMute();
    if (action === "stop") r.radio.toggleTune();
    if (action === "next") r.radio.sync(announcedSong(70, { id: "next", track: { video: "C".repeat(11) } }));
    if (action === "cut") r.radio.sync(announcedSong(9, { track: r.clip.playing.track }));
    await flush();
    await r.expire();
    assert.deepEqual(r.audio.plays, [], action);
    r.radio.stop();
  }
});

test("a stalled video waits for audible output and a fresh return before switching", async () => {
  for (const action of ["mute", "volume", "music-mute", "music-zero", "return", "return-cut"]) {
    const r = await bufferingVideo({ seek: action.startsWith("return") });
    if (action === "mute") r.radio.toggleMute();
    else if (action === "volume") r.radio.setVolume(0);
    else if (action === "music-mute") r.mixer.toggleMute("music");
    else if (action === "music-zero") r.mixer.setLevel("music", 0);
    else r.radio.onVisible();
    await r.expire();
    assert.deepEqual(r.audio.plays, [], action);
    if (action === "mute") r.radio.toggleMute();
    else if (action === "volume") r.radio.setVolume(75);
    else if (action === "music-mute") r.mixer.toggleMute("music");
    else if (action === "music-zero") r.mixer.setLevel("music", 45);
    else r.radio.sync(announcedSong(action === "return-cut" ? 4 : 52, { track: r.clip.playing.track }));
    await flush();
    assert.deepEqual(r.audio.plays, action === "return-cut" ? [] : [0], action);
    r.radio.stop();
  }
});

test("an ordinary rebuffer keeps its eight-second watch through a tab return", async () => {
  for (const action of ["expired", "pending", "resumed"]) {
    const r = await bufferingVideo();
    r.radio.onVisible();
    if (action === "expired") await r.expire();
    assert.deepEqual(r.audio.plays, []);
    const remaining = action === "expired" ? 49 : 57;
    r.radio.sync(announcedSong(remaining, { track: r.clip.playing.track }));
    await flush();
    assert.deepEqual(r.loads, [60], action);
    if (action !== "expired") {
      assert.deepEqual(r.audio.plays, []);
      if (action === "resumed") r.playing(63);
      await r.expire();
    }
    assert.deepEqual(r.audio.plays, action === "resumed" ? [] : [0], action);
    r.radio.stop();
  }
});

test("pausing a rebuffer across refocus never reloads the video or starts a substitute", async () => {
  for (const timing of ["before", "during", "expired"]) {
    const r = await bufferingVideo();
    if (timing === "before") r.pause();
    r.radio.onVisible();
    if (timing === "expired") await r.expire();
    if (timing !== "before") r.pause();
    const remaining = timing === "expired" ? 49 : 57;
    r.radio.sync(announcedSong(remaining, { track: r.clip.playing.track }));
    await flush();
    await r.expireNext();
    assert.deepEqual(r.audio.plays, [], timing);
    assert.deepEqual(r.loads, [60], timing);
    r.playing(120 - remaining);
    r.buffer();
    await r.expireNext();
    assert.deepEqual(r.audio.plays, [0], timing);
    r.radio.stop();
  }
});

test("late provider events and unmute respect a paused seek until the listener retries", async () => {
  const r = await bufferingVideo({ seek: true });
  r.pause();
  r.blocked();
  r.failed();
  r.buffer();
  r.radio.toggleMute();
  await r.expireNext();
  r.radio.toggleMute();
  await flush();
  assert.deepEqual(r.audio.plays, []);
  assert.deepEqual(r.loads, [60]);
  r.radio.unmuteNow();
  await flush();
  assert.equal(r.loads.length, 2);
  r.failed();
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  r.radio.stop();
});

test("a song expiring mid-buffer hands back once without offering a dead retry", async () => {
  const r = await bufferingVideo();
  let ended = 0;
  r.radio.setOnTrackEnded(() => { ended++; });
  r.radio.sync(announcedSong(5, { track: r.clip.playing.track }));
  await r.expire();
  assert.equal(ended, 1);
  assert.equal(r.radio.youtubePlayback(), null);
  assert.deepEqual(r.audio.plays, []);
  r.radio.stop();
});

test("progress restarts the observation and a pause can cancel deferred recovery", async () => {
  for (const paused of [false, true]) {
    const r = await bufferingVideo();
    r.position(65);
    await r.expire();
    assert.deepEqual(r.audio.plays, []);
    r.radio.toggleMute();
    await r.expireNext();
    if (paused) r.pause();
    r.radio.toggleMute();
    await flush();
    assert.deepEqual(r.audio.plays, paused ? [] : [0]);
    r.radio.stop();
  }
});

test("a delayed hidden frame never starts a seek", async () => {
  const r = videoReceiver();
  r.radio.sync(track("jazz", { video: "A".repeat(11) }));
  await flush();
  r.advance(15);
  r.browser.document.visibilityState = "hidden";
  r.playing(0);
  assert.deepEqual(r.seeks, []);
  r.radio.stop();
});

test("after a provider error the live retry replaces a false playback notice and clears on success", async () => {
  const display = { "listening-status": {}, "np-title": {}, "np-kind": {}, "np-text": {}, hear: {} };
  const r = videoReceiver({ display });
  r.listening.configure("ko-KR");
  const entry = track("jazz", { video: "A".repeat(11) });
  r.radio.sync(entry);
  await flush();
  const start = display["listening-status"].textContent;
  assert.equal(r.radio.youtubePlayback(), "waiting");
  assert.ok(start);
  r.failed();
  r.advance(5);
  r.radio.sync(entry, 5);
  await flush();
  r.failed();
  const blocked = display["listening-status"].textContent;
  assert.notEqual(blocked, start);
  assert.equal(display.hear.hidden, false);
  assert.equal(r.radio.youtubePlayback(), "retry");
  r.advance(11);
  r.radio.unmuteNow();
  await flush();
  assert.equal(display["listening-status"].textContent, start);
  r.playing(18);
  assert.deepEqual(r.loads, [2, 7, 18]);
  assert.equal(r.radio.youtubePlayback(), "playing");
  assert.equal(display.hear.hidden, true);
  assert.notEqual(blocked, display["listening-status"].textContent);
  assert.notEqual(start, display["listening-status"].textContent);
  r.radio.stop();
});

test("a YouTube start after the live cut leaves the next voice in charge", async () => {
  const r = videoReceiver();
  r.radio.sync(track("jazz", { video: "A".repeat(11) }));
  await flush();
  r.advance(119);
  r.playing(0);
  assert.equal(r.stops.length, 1);
  assert.deepEqual(r.seeks, []);
  r.radio.sync({ state: "live", playing: voice(8, 0) });
  await flush();
  r.decodes[0](speech(8));
  await flush();
  assert.equal(r.starts.length, 1);
  r.radio.stop();
});

test("late YouTube readiness skips the expired track and permits the next one", async () => {
  let ready;
  const loaded = [];
  const { radio, advance } = receiver({
    location: { origin: "http://localhost" },
    YT: {
      Player: class {
        constructor(el, options) { ready = options.events.onReady; }
        loadVideoById({ videoId }) { loaded.push(videoId); }
        stopVideo() {}
      },
    },
  });
  const first = track("first", { video: "a".repeat(11) });
  first.playing.remaining = 1;
  radio.sync(first);
  await flush();
  advance(2);
  ready();
  await flush();
  assert.deepEqual(loaded, []);
  radio.sync(track("next", { video: "b".repeat(11) }));
  await flush();
  assert.deepEqual(loaded, ["b".repeat(11)]);
  radio.stop();
});

test("the fallback meter reports only a playing, audible standalone video", async t => {
  for (const state of ["pending", "blocked", "playing", "paused", "ended", "waiting", "zero", "muted"]) {
    const { radio, video, elements, advance } = receiver({}, { visibility: "visible" });
    t.after(() => radio.stop());
    video.readyState = 4;
    if (state === "pending") video.play = () => new Promise(() => {});
    if (state === "blocked") video.play = () => Promise.reject({ name: "NotAllowedError" });
    radio.sync({ state: "live", playing: null, stage: stage(3) });
    await flush();
    if (state === "paused") video.paused = true;
    if (state === "ended") video.ended = true;
    if (state === "waiting") video.readyState = 1;
    if (state === "zero") radio.setVolume(0);
    if (state === "muted") radio.toggleMute();
    advance(1.1);
    radio.refreshStalledMeter();
    assert.equal(elements["vu-mode"].textContent, state === "playing" ? "Video" : "VU IDLE", state);
    assert.equal(elements["vu-db"].textContent, state === "playing" ? "EXTERNAL" : "—", state);
  }
});

test("a late YouTube unlock cannot undo Mute or play an expired selection", async () => {
  const calls = [];
  let events, context, unlock;
  const r = receiver({
    location: { origin: "http://localhost" },
    AudioContext: class {
      constructor() { context = this; this.state = "running"; }
      createGain() { return { gain: { setValueAtTime() {} }, connect() {} }; }
      createAnalyser() { return { connect() {} }; }
      resume() { return new Promise(resolve => { unlock = resolve; }); }
    },
    YT: {
      PlayerState: { PLAYING: 1, PAUSED: 2, ENDED: 0 },
      Player: class {
        constructor(el, opts) {
          events = opts.events;
          // Each new iframe signals readiness, including a return after a pause.
          queueMicrotask(events.onReady);
        }
        loadVideoById({ startSeconds }) { calls.push(startSeconds); }
        stopVideo() {}
        unMute() { calls.push("unmute"); }
        mute() { calls.push("mute"); }
        playVideo() { calls.push("play"); }
      },
    },
  });
  const video = track("yt", { video: "b".repeat(11) });
  r.radio.sync(video);
  await flush();
  events.onStateChange({ data: 1 });
  events.onStateChange({ data: 2 });
  r.radio.onVisible();
  r.radio.sync({ ...video, playing: { ...video.playing, elapsed: 31 } });
  await flush();
  assert.deepEqual(calls.filter(x => Number.isFinite(x) || x === "play"), [2, "play", 31, "play"]);
  const plays = calls.filter(x => x === "play").length;
  context.state = "suspended";
  r.radio.unmuteNow();
  r.radio.toggleMute();
  context.state = "running";
  unlock();
  await flush();
  assert.equal(calls.at(-1), "mute");
  r.advance(110);
  r.radio.unmuteNow();
  await flush();
  assert.deepEqual(calls.filter(Number.isFinite), [2, 31]);
  assert.equal(calls.filter(x => x === "play").length, plays);
  r.radio.stop();
});

test("late YouTube playback and end events stay with the previous video", async () => {
  const loads = [];
  let events;
  const r = receiver({
    location: { origin: "http://localhost" },
    YT: {
      PlayerState: { PLAYING: 1, PAUSED: 2, ENDED: 0 },
      Player: class {
        constructor(el, opts) {
          events = opts.events;
          // Each new iframe signals readiness, including a return after a pause.
          queueMicrotask(events.onReady);
        }
        loadVideoById({ startSeconds }) { loads.push(startSeconds); }
        stopVideo() {} unMute() {} playVideo() {}
      },
    },
  });
  let ended = 0;
  r.radio.setOnTrackEnded(() => { ended += 1; });
  const clip = id => track(id, { video: id.repeat(11) });
  const event = (id, data) => ({ target: { getVideoData: () => ({ video_id: id.repeat(11) }) }, data });
  r.radio.sync(clip("A"));
  await flush();
  const latest = clip("B");
  r.radio.sync(latest);
  await flush();
  events.onStateChange(event("B", 2));
  events.onStateChange(event("A", 0));
  events.onStateChange(event("A", 1));
  r.radio.onVisible();
  r.radio.sync({ ...latest, playing: { ...latest.playing, elapsed: 33 } });
  await flush();
  assert.equal(ended, 0);
  assert.deepEqual(loads, [2, 2, 33]);
  r.radio.stop();
});

test("a newly declared video follows the selected player and a failed one stays retired", async () => {
  let events;
  const loads = [];
  const { audio, radio, listening, embed, advance } = receiver({
    location: { origin: "http://localhost" },
    YT: {
      Player: class {
        constructor(el, options) { events = options.events; }
        loadVideoById({ videoId }) { loads.push(videoId); }
        stopVideo() {}
      },
    },
  });
  const state = withOriginal(apple("123"));
  radio.sync(state);
  assert.equal(audio.src, original.audio_url);
  listening.select("apple_music");
  const video = "y".repeat(11);
  const matched = withOriginal(track("123", { apple_song: "123", alternatives: declaredVideo(video) }));
  radio.sync(matched);
  await flush();
  assert.match(embed.children[0].src, /apple/);
  assert.equal(events, undefined);
  listening.select("auto");
  await flush();
  events.onReady();
  await flush();
  assert.deepEqual(loads, [video]);
  advance(3);
  events.onError({ data: 150 });
  await flush();
  assert.equal(audio.src, original.audio_url);
  assert.deepEqual(audio.plays, [2, 5]);
  radio.sync(matched, 3);
  assert.deepEqual(loads, [video]);
  assert.deepEqual(audio.plays, [2, 5]);
  radio.stop();
});

test("a cached guess cannot select a video before a declaration or after its withdrawal", () => {
  for (const song of [apple("123"), spotify("A")]) {
    const { radio, listening } = receiver();
    const { playing } = withOriginal(song);
    const ready = { soloist: false, apple: false };
    playing.track.fallback_video = "x".repeat(11);
    assert.equal(listening.choose(playing, ready).provider, "station");
    playing.track.alternatives = declaredVideo("y".repeat(11));
    assert.equal(listening.choose(playing, ready).track.video, "y".repeat(11));
    delete playing.track.alternatives;
    assert.equal(listening.choose(playing, ready).provider, "station");
    radio.stop();
  }
});

test("a declared video participates in selection without overriding an explicit choice", () => {
  for (const [provider, song] of [["apple_music", apple("123")], ["spotify", spotify("A")]]) {
    const { radio, listening } = receiver();
    const { playing } = withOriginal(song);
    playing.track.alternatives = declaredVideo("z".repeat(11));
    const ready = { soloist: false, apple: false };
    assert.equal(listening.choose(playing, ready).provider, "youtube");
    assert.equal(listening.failed(), true);
    assert.equal(listening.choose(playing, ready).provider, "station");
    listening.select(provider);
    assert.equal(listening.choose(playing, ready).provider, provider);
    listening.select("station");
    assert.equal(listening.choose(playing, ready).provider, "station");
    listening.select("auto");
    assert.equal(listening.choose(playing, { soloist: true, apple: true }).provider, provider);
    radio.stop();
  }
});

test("a short station signal never interrupts an already playing fallback on a fresh poll", async t => {
  for (const initial of ["failed", "missing"]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    r.listening.select("station");
    const track = { video: "B".repeat(11) };
    const first = announcedSong(10, { track });
    if (initial === "missing") delete first.playing.announced_interval;
    r.radio.sync(first);
    await flush();
    if (initial === "failed") {
      assert.equal(r.audio.src, original.audio_url);
      r.audio.onerror();
      await flush();
    }
    assert.deepEqual(r.loads, [110], initial);
    r.playing(110);
    r.advance(5);
    r.position(115);
    r.radio.sync(announcedSong(5, { track }));
    await flush();
    assert.equal(r.radio.youtubePlayback(), "playing", initial);
    assert.deepEqual(r.stops, []);
    assert.equal(r.signals.length, 0);
  }
});

test("a listener who paused the playing fallback does not hear the short station signal", async t => {
  for (const refresh of ["poll", "return", "recovery", "pending"]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    r.listening.select("station");
    const track = { video: "B".repeat(11) };
    const first = announcedSong(10, { track });
    delete first.playing.announced_interval;
    r.radio.sync(first);
    await flush();
    r.playing(110);
    r.pause();
    if (refresh === "return") r.radio.onVisible();
    if (refresh === "pending") r.radio.sync(checkingSong(6, { track }));
    r.advance(5);
    r.radio.sync(announcedSong(5, { track }), 0, { force: refresh === "recovery" });
    await flush();
    assert.equal(r.signals.length, 0);
    assert.deepEqual(r.loads, [110], refresh);
    assert.deepEqual(r.stops, []);
    r.listening.select("station");
    await flush();
    assert.ok(r.signals.some(s => !s.disconnected));
  }
});

test("an explicit station choice still replaces an already playing provider near the cut", async t => {
  const r = videoReceiver();
  t.after(() => r.radio.stop());
  r.radio.sync(announcedSong(5, { track: { video: "B".repeat(11) } }));
  await flush();
  r.playing(115);
  assert.equal(r.radio.youtubePlayback(), "playing");
  r.listening.select("station");
  await flush();
  assert.equal(r.radio.youtubePlayback(), null);
  assert.deepEqual(r.stops, [115]);
  assert.ok(r.signals.some(s => !s.disconnected && s.until === 5));
});

test("a blocked YouTube embed changes the route once and later events cannot restart it", async () => {
  let events;
  const { audio, radio } = receiver({
    location: { origin: "http://localhost" },
    YT: {
      Player: class {
        constructor(el, options) { events = options.events; }
        loadVideoById() {}
        stopVideo() {}
      },
    },
  });
  const state = withOriginal(track("first", { video: "b".repeat(11) }));
  radio.sync(state);
  await flush();
  events.onReady();
  await flush();
  events.onAutoplayBlocked();
  events.onError();
  radio.sync(state);
  assert.deepEqual(audio.plays, [2]);
  assert.equal(audio.src, original.audio_url);
  radio.stop();
});

test("silent YouTube errors fall through once while muted autoplay signals do not reject the song", async () => {
  for (const fault of ["init", "error", "blocked", "no-backup"]) {
    const handlers = [];
    const loads = [];
    const { radio, audio, elements, timers } = timedReceiver({
      location: { origin: "http://localhost" },
      YT: { PlayerState: { PLAYING: 1 }, Player: class {
        constructor(el, options) { handlers.push(options.events); }
        loadVideoById(song) { loads.push(song.startSeconds); }
        stopVideo() {}
        destroy() {}
      } },
    });
    if (fault === "init") radio.toggleMute();
    else radio.setVolume(0);
    const song = track("first", { video: "a".repeat(11) });
    const state = fault === "no-backup" ? song : withOriginal(song);
    radio.sync(state);
    await flush();
    const events = handlers[0];
    if (fault !== "init" && fault !== "no-backup") { events.onReady(); await flush(); }
    if (fault === "blocked") {
      const startup = [...timers.keys()];
      events.onAutoplayBlocked();
      for (const expire of startup) expire();
      assert.equal(elements.hear.hidden, true);
      assert.deepEqual(audio.plays, []);
      radio.setVolume(60);
      await flush();
      handlers[1].onReady();
      await flush();
      assert.deepEqual(audio.plays, []);
      assert.deepEqual(loads, [2, 2]);
    } else {
      events.onError();
      await flush();
      radio.sync(state, 3);
      await flush();
      assert.equal(handlers.length, 1);
      if (fault === "no-backup") {
        radio.setVolume(60);
        await flush();
        assert.equal(handlers.length, 2);
      } else assert.deepEqual(audio.plays, [2]);
    }
    assert.equal(elements.hear.hidden, true);
    radio.stop();
  }
});

test("late YouTube errors from another song cannot fail a subsequent YouTube load", async () => {
  const controllers = [];
  const { radio, audio } = receiver({
    location: { origin: "http://localhost" },
    YT: { PlayerState: { PLAYING: 1, ENDED: 0 }, Player: class {
      constructor(el, options) { controllers.push(options.events); }
      loadVideoById() {}
      stopVideo() {}
      destroy() {}
    } },
  });
  for (const id of ["a", "b"]) {
    radio.sync(withOriginal(track(id, { video: id.repeat(11) })));
    await flush();
    controllers.at(-1).onReady();
    await flush();
  }
  controllers[0].onError();
  controllers[0].onAutoplayBlocked();
  controllers[0].onStateChange({ data: 1 });
  assert.deepEqual(audio.plays, []);
  controllers[1].onError();
  assert.equal(audio.src, original.audio_url);
  radio.stop();
});

test("automatic playback moves past a YouTube startup error without reopening a silent frame", async t => {
  const r = videoReceiver();
  t.after(() => r.radio.stop());
  const state = ordinary(118, { track: { source: "youtube", video: "X".repeat(11) } });
  r.radio.sync(state);
  await flush();
  const first = r.events;
  r.buffer();
  r.loaded(0.25);
  r.unstarted();
  r.advance(7);
  r.failed(5);
  await flush();
  assert.equal(r.audio.src, original.audio_url);
  assert.deepEqual(r.audio.plays, [0]);
  first.onError({ data: 5 });
  r.radio.sync(state, 9);
  await flush();
  assert.deepEqual(r.loads, [2]);
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.elements.hear.hidden, true);
});

test("a YouTube startup error still tries an available copy of the scheduled recording first", async t => {
  const r = videoReceiver();
  t.after(() => r.radio.stop());
  const copy = { audio_url: "/track/local:alternate" };
  const track = { source: "youtube", video: "X".repeat(11), alternatives: [copy] };
  r.radio.sync(ordinary(100, { track }));
  await flush();
  r.advance(2);
  r.failed(5);
  await flush();
  assert.equal(r.audio.src, copy.audio_url);
  assert.deepEqual(r.audio.plays, [22]);
  r.audio.onerror();
  await flush();
  assert.equal(r.audio.src, original.audio_url);
  assert.deepEqual(r.audio.plays, [22, 0]);
});

test("a YouTube startup error keeps its retry for a chosen service or an unusable substitute", async t => {
  for (const mode of ["chosen", "pending", "absent", "late", "manual", "hidden", "returning"]) {
    const r = videoReceiver({ visibility: "visible" });
    t.after(() => r.radio.stop());
    if (mode === "chosen") r.listening.select("youtube");
    const state = ordinary(12, { track: { source: "youtube", video: "X".repeat(11) } });
    if (mode === "pending") {
      delete state.playing.station_fallback;
      state.playing.station_fallback_pending = true;
    }
    if (mode === "absent") state.playing.station_fallback = null;
    if (mode === "manual") state.playing.station_fallback.manual_only = true;
    r.radio.sync(state);
    await flush();
    r.buffer();
    const drift = mode === "late" ? 6 : 1;
    r.advance(drift);
    if (mode === "hidden") r.browser.document.visibilityState = "hidden";
    if (mode === "returning") r.radio.onVisible();
    r.failed(5);
    assert.deepEqual(r.audio.plays, [], mode);
    if (mode === "hidden") {
      r.browser.document.visibilityState = "visible";
      r.radio.onVisible();
    }
    r.radio.sync({ ...state }, drift);
    await flush();
    assert.deepEqual(r.loads, [108, 108 + drift], mode);
    assert.deepEqual(r.audio.plays, [], mode);
  }
});

test("a paused or ended YouTube startup cannot spend an approved station recording", async t => {
  for (const mode of ["pause", "cut", "stop"]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const state = ordinary(12, { track: { source: "youtube", video: "X".repeat(11) } });
    r.radio.sync(state);
    await flush();
    r.buffer();
    if (mode === "pause") r.pause();
    if (mode === "cut") r.advance(12);
    if (mode === "stop") r.radio.toggleTune();
    r.failed(5);
    await flush();
    assert.deepEqual(r.loads, [108], mode);
    assert.deepEqual(r.audio.plays, [], mode);
  }
});

test("a substitute lost before playback leaves exactly one live retry of the same video", async t => {
  for (const failure of ["error", "withdrawn", "rejected"]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const video = { source: "youtube", video: "X".repeat(11) };
    const state = ordinary(118, { track: video });
    r.radio.sync(state);
    await flush();
    r.audio.readyState = 0;
    r.buffer();
    r.failed(5);
    await flush();
    assert.equal(r.audio.src, original.audio_url);
    const stale = r.audio.onerror;
    r.advance(4);
    const later = ordinary(114, { track: video });
    if (failure === "withdrawn") {
      later.playing.station_fallback = null;
      r.radio.sync(later);
    } else if (failure === "error") r.audio.onerror();
    else {
      r.audio.play = () => Promise.reject(new Error("unavailable"));
      r.audio.loadedmetadata();
    }
    await flush();
    assert.deepEqual(r.loads, [2, 6], failure);
    stale();
    r.buffer();
    r.failed(5);
    r.radio.sync(later, 2);
    await flush();
    assert.deepEqual(r.loads, [2, 6], failure);
    assert.deepEqual(r.audio.plays, [], failure);
  }
});

test("hearing the substitute or losing the video cancels the unused YouTube retry", async t => {
  for (const change of ["heard", "finished", "removed", "next"]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const video = { source: "youtube", video: "X".repeat(11) };
    const state = ordinary(118, { track: video });
    r.radio.sync(state);
    await flush();
    if (change === "removed" || change === "next") r.audio.readyState = 0;
    r.failed(5);
    await flush();
    const stale = r.audio.onerror;
    if (change === "heard") r.audio.onerror();
    if (change === "finished") r.audio.onended();
    const next = ordinary(110, { track: change === "removed" ? { source: "youtube" } : video });
    next.playing.station_fallback = null;
    r.radio.sync(change === "next" ? { state: "live", playing: voice(12, 1) } : next);
    stale();
    await flush();
    assert.deepEqual(r.loads, [2], change);
  }
});

test("the last copy failing or stalling before playback can still return to the original video once", async t => {
  for (const fault of ["error", "stalled copy", "stalled notice", "verification", "pending"]) {
    const timers = new Map();
    const r = videoReceiver({ timers: {
      setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    } });
    t.after(() => r.radio.stop());
    const copy = { audio_url: "/track/local:alternate" };
    const track = { source: "youtube", video: "X".repeat(11) };
    const state = ordinary(118, { track });
    if (fault !== "stalled notice") {
      track.alternatives = [copy];
      state.playing.station_fallback = null;
    }
    if (fault === "verification" || fault === "pending") {
      delete state.playing.station_fallback;
      state.playing.station_fallback_pending = true;
    }
    r.radio.sync(state);
    await flush();
    r.audio.readyState = 0;
    r.failed(5);
    await flush();
    assert.equal(r.audio.src, fault === "stalled notice" ? original.audio_url : copy.audio_url);
    if (fault === "verification") {
      r.radio.sync({ ...state, playing: { ...state.playing, station_fallback_pending: false, station_fallback: null } });
      await flush();
    }
    const delay = fault === "error" ? 2 : 8;
    r.advance(delay);
    if (fault === "error") r.audio.onerror();
    else {
      const watchdog = [...timers.keys()].find(fn => timers.get(fn) === 8000);
      assert.ok(watchdog, fault);
      timers.delete(watchdog);
      watchdog();
    }
    await flush();
    assert.deepEqual(r.loads, [2, 2 + delay], fault);
    r.failed(5);
    r.radio.sync({ ...state }, delay + 1);
    await flush();
    assert.deepEqual(r.loads, [2, 2 + delay], fault);
    assert.deepEqual(r.audio.plays, []);
  }
});

test("a delayed poll cannot buy more announcement time after a YouTube startup error", async t => {
  for (const [change, cut, available] of [["late", 120, false], ["extended", 125, true], ["shortened", 119, false]]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const video = { source: "youtube", video: "X".repeat(11) };
    r.radio.sync(ordinary(12, { track: video, ends_at: 120 }));
    await flush();
    r.buffer();
    r.advance(7);
    r.radio.sync(ordinary(8 + cut - 120, { track: video, ends_at: cut }));
    r.failed(5);
    await flush();
    assert.deepEqual(r.audio.plays, available ? [0] : [], change);
  }
});

test("withdrawing a video while its copy loads leaves retry on that copy", async t => {
  const r = videoReceiver();
  t.after(() => r.radio.stop());
  const copy = { audio_url: "/track/local:alternate" };
  const track = { source: "youtube", video: "X".repeat(11), alternatives: [copy] };
  r.radio.sync(ordinary(118, { track }));
  await flush();
  r.audio.readyState = 0;
  r.failed(5);
  await flush();
  const latest = ordinary(114, { track: { source: "youtube", alternatives: [copy] } });
  latest.playing.station_fallback = null;
  r.radio.sync(latest);
  await flush();
  r.audio.onerror();
  await flush();
  assert.deepEqual(r.loads, [2]);
  assert.equal(r.elements.hear.hidden, false);
});

test("a copy that started keeps manual retry when no other recording still fits", async t => {
  for (const remaining of [5, 40]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const copy = { audio_url: "/track/local:alternate" };
    const track = { source: "youtube", video: "X".repeat(11), alternatives: [copy] };
    const state = ordinary(42, { track });
    if (remaining === 40) state.playing.station_fallback = null;
    r.radio.sync(state);
    await flush();
    r.failed(5);
    await flush();
    assert.deepEqual(r.audio.plays, [78]);
    r.advance(42 - remaining);
    r.audio.onerror();
    await flush();
    assert.equal(r.elements.hear.hidden, false);
    assert.deepEqual(r.loads, [78]);
    assert.deepEqual(r.audio.plays, [78]);
  }
});

test("a slow poll cannot extend the station announcement window while a copy loads", async t => {
  for (const cut of [220, 225]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const copy = { audio_url: "/track/local:alternate" };
    const track = { source: "youtube", video: "X".repeat(11), alternatives: [copy] };
    r.radio.sync(ordinary(12, { track, started_at: 100, ends_at: 220 }));
    await flush();
    r.advance(7);
    r.audio.readyState = 0;
    r.failed(5);
    await flush();
    assert.equal(r.audio.src, copy.audio_url);
    // The poll saw eight seconds left, but only five remain at delivery.
    r.radio.sync(ordinary(cut - 212, { track, started_at: 100, elapsed: 112, ends_at: cut, duration: cut - 100 }));
    r.audio.readyState = 1;
    r.audio.onerror();
    await flush();
    assert.deepEqual(r.audio.plays, cut === 220 ? [] : [0]);
    assert.deepEqual(r.loads, cut === 220 ? [108, 115] : [108]);
  }
});

test("the immediate YouTube retry cannot replay a slot whose cut passed in transit", async t => {
  for (const cut of [220, 225]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const track = { source: "youtube", video: "X".repeat(11) };
    r.radio.sync(ordinary(12, { track, started_at: 100, ends_at: 220 }));
    await flush();
    r.playing(108);
    r.advance(10);
    r.failed(5);
    r.advance(2.25);
    r.radio.sync(ordinary(cut - 219, { track, started_at: 100, elapsed: 119, ends_at: cut, duration: cut - 100 }));
    await flush();
    assert.deepEqual(r.loads, cut === 220 ? [108] : [108, 120]);
    assert.deepEqual(r.audio.plays, []);
  }
});

test("a retired YouTube slot keeps its cut through Tune In and a second late poll", async t => {
  const r = videoReceiver();
  t.after(() => r.radio.stop());
  const track = { source: "youtube", video: "X".repeat(11) };
  const card = (remaining, ends_at = 220) => ordinary(remaining, {
    track, started_at: 100, elapsed: ends_at - 100 - remaining, ends_at, duration: ends_at - 100,
  });
  r.radio.sync(card(12));
  await flush();
  r.playing(108);
  r.advance(10);
  r.failed(5);
  r.advance(2.25);
  const late = card(1);
  r.radio.sync(late);
  await flush();
  assert.deepEqual(r.loads, [108]);
  r.radio.toggleTune();
  r.advance(.15);
  r.radio.toggleTune();
  r.radio.sync(late, .15);
  await flush();
  assert.deepEqual(r.loads, [108]);
  r.radio.sync(card(.8));
  await flush();
  assert.deepEqual(r.loads, [108]);
  // Only an actual extension permits playback from the current position.
  r.radio.sync(card(5.7, 225));
  await flush();
  assert.deepEqual(r.loads, [108, 120]);
  assert.deepEqual(r.audio.plays, []);
});

test("the first Tune In after focus cannot use an expired card in place of a fresh response", async t => {
  for (const expiry of ["poll", "error", "ready"]) {
    const r = videoReceiver({ delayReady: expiry === "ready" });
    t.after(() => r.radio.stop());
    const track = { source: "youtube", video: "X".repeat(11) };
    const slot = remaining => ordinary(remaining, { track, started_at: 100, ends_at: 220 });
    r.radio.sync(slot(12));
    await flush();
    const initial = expiry === "ready" ? [] : [108];
    if (expiry === "error") r.playing(108);
    r.advance(expiry === "poll" ? 12.25 : 11.5);
    const late = slot(3);
    r.radio.sync(late);
    await flush();
    if (expiry !== "poll") {
      r.advance(.75);
      if (expiry === "error") r.failed(5);
      else r.ready();
      await flush();
    }
    r.radio.onVisible();
    r.radio.toggleTune();
    r.advance(.1);
    r.radio.toggleTune();
    r.radio.sync(late, expiry === "poll" ? .1 : .85);
    await flush();
    assert.deepEqual(r.loads, initial, expiry);
    r.radio.sync(slot(30));
    await flush();
    if (expiry === "ready") r.ready();
    await flush();
    assert.deepEqual(r.loads, [...initial, 90], expiry);
  }
});

test("alternate YouTube recordings respect the cut even if the station reorders them", async t => {
  const primary = "A".repeat(11);
  const first = "B".repeat(11);
  const other = "C".repeat(11);
  const card = (remaining, ends_at, videos) => ({
    state: "live", channel: { id: "main" },
    playing: {
      id: "song", kind: "track", started_at: 100, ends_at, remaining, station_fallback: null,
      elapsed: ends_at - 100 - remaining, duration: ends_at - 100,
      track: { source: "youtube", id: primary, video: null, alternatives: videos.flatMap(declaredVideo) },
    },
  });
  for (const [name, before, next, loads] of [
    ["expired", [first], card(1, 220, [first]), [108]],
    ["reordered", [first, other], card(1, 220, [other, first]), [108]],
    ["second retained", [first, other], card(1, 220, [other]), [108]],
    ["extended", [first], card(6, 225, [first]), [108, 120]],
    ["new recording", [first], card(100, 220, [other]), [108, 20]],
  ]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    r.radio.sync(card(12, 220, before));
    await flush();
    r.playing(108);
    r.advance(10);
    r.failed(5);
    r.advance(2.25);
    r.radio.sync(next);
    await flush();
    assert.deepEqual(r.loads, loads, name);
  }
});

test("a closing signal and the first available video share the same song deadline", async t => {
  const card = (remaining, video, end = 220, id = "A".repeat(11)) => withPromos(remaining, {
    started_at: 100, ends_at: end, duration: end - 100, elapsed: end - 100 - remaining,
    station_fallback: null, track: { source: "youtube", id, video: null,
      alternatives: video ? declaredVideo("B".repeat(11)) : [] },
  });
  for (const [name, next, expected] of [
    ["late video", card(1, true), []],
    ["extended", card(6, true, 225), [120]],
    ["other song", card(90, true, 220, "C".repeat(11)), [30]],
  ]) {
    const timers = new Map();
    const r = videoReceiver({ timers: {
      setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    } });
    t.after(() => r.radio.stop());
    r.radio.sync(card(8, false));
    await flush();
    assert.equal(r.signals.length, 3);
    r.advance(8.25);
    const elapsed = [...timers].find(([, ms]) => ms === 8000);
    assert.ok(elapsed);
    timers.delete(elapsed[0]);
    elapsed[0]();
    r.radio.sync(next);
    await flush();
    assert.deepEqual(r.loads, expected, name);
  }
});

function alternateOnlySong(remaining, ends_at = 220) {
  return ordinary(remaining, {
    started_at: 100, ends_at, elapsed: ends_at - 100 - remaining, duration: ends_at - 100,
    track: { source: "youtube", id: "A".repeat(11), video: null, alternatives: declaredVideo("B".repeat(11)) },
  });
}

test("a return poll cannot reopen an alternate video after the cut it crossed", async t => {
  const r = viewReceiver(t);
  r.radio.sync(alternateOnlySong(12));
  await flush();
  r.playing(108);
  r.advance(10);
  r.failed(5);
  r.hide();
  r.advance(1);
  r.show();
  // A second remained when the poll began. It arrived after the cut.
  r.advance(1.25);
  r.radio.sync(alternateOnlySong(1));
  await flush();
  assert.deepEqual(r.loads, [108]);
  r.radio.sync(alternateOnlySong(6, 225));
  await flush();
  assert.deepEqual(r.loads, [108, 120]);
});

test("rejoining after expiry ignores the cached alternate until the station answers", async t => {
  const r = viewReceiver(t);
  r.radio.sync(alternateOnlySong(12));
  await flush();
  r.playing(108);
  r.advance(10);
  r.failed(5);
  r.hide();
  r.advance(2.25);
  const late = alternateOnlySong(1);
  r.radio.sync(late);
  await flush();
  r.show();
  r.radio.toggleTune();
  r.advance(.1);
  r.radio.toggleTune();
  r.radio.sync(late, .1);
  await flush();
  assert.deepEqual(r.loads, [108]);
  r.radio.sync(alternateOnlySong(30));
  await flush();
  assert.deepEqual(r.loads, [108, 90]);
});

test("a late return poll keeps the pause on the same video until the next slot", async t => {
  for (const state of ["playing", "buffering", "late error", "late block"]) {
    const r = viewReceiver(t);
    r.radio.sync(alternateOnlySong(12));
    await flush();
    if (state === "buffering") r.buffer();
    else r.playing(108);
    r.advance(10);
    r.pause();
    r.hide();
    r.advance(1);
    r.show();
    r.advance(1.25);
    r.radio.sync(alternateOnlySong(1));
    await flush();
    if (state === "late error") r.failed(5);
    if (state === "late block") r.blocked();
    r.hide();
    r.advance(.25);
    r.show();
    r.radio.sync(alternateOnlySong(.5));
    await flush();
    assert.deepEqual(r.loads, [108], state);
    const next = alternateOnlySong(12);
    next.playing.id = "next";
    r.radio.sync(next);
    await flush();
    assert.deepEqual(r.loads, [108, 108], state);
  }
});

test("network recovery preserves the song cut and permits a real extension", async t => {
  const r = videoReceiver();
  t.after(() => r.radio.stop());
  r.radio.sync(alternateOnlySong(12));
  await flush();
  r.playing(108);
  r.advance(8);
  r.radio.stop({ interrupted: true });
  r.advance(4.25);
  r.radio.sync(alternateOnlySong(1), 0, { force: true });
  await flush();
  assert.deepEqual(r.loads, [108]);
  r.radio.sync(alternateOnlySong(6, 225));
  await flush();
  assert.deepEqual(r.loads, [108, 120]);
});

test("a changed recording can recover in the same YouTube slot after an old error", async t => {
  const r = videoReceiver();
  t.after(() => r.radio.stop());
  const slot = (remaining, id) => ordinary(remaining, {
    track: { source: "youtube", video: id.repeat(11) }, started_at: 100, ends_at: 220,
  });
  r.radio.sync(slot(2, "A"));
  await flush();
  const old = r.events;
  r.playing(118);
  r.failed(5);
  r.advance(2.5);
  r.radio.sync(slot(100, "B"));
  await flush();
  old.onError({ data: 5 });
  await flush();
  assert.deepEqual(r.loads, [118, 20]);
  assert.deepEqual(r.audio.plays, []);
});

test("YouTube recovery asks for the current position immediately and follows a new cut", async t => {
  for (const outcome of ["retry", "cut", "stop", "hidden", "switch"]) {
    const r = videoReceiver({ visibility: "visible" });
    t.after(() => r.radio.stop());
    const track = { source: "youtube", video: "X".repeat(11) };
    const state = ordinary(118, { track });
    let requests = 0;
    r.radio.setOnProviderRetry(() => { requests += 1; });
    r.radio.sync(state);
    await flush();
    if (outcome !== "switch") r.playing(2);
    r.advance(3);
    if (outcome === "hidden") r.browser.document.visibilityState = "hidden";
    r.buffer();
    r.failed(5);
    r.failed(5);
    await flush();
    assert.equal(requests, ["hidden", "switch"].includes(outcome) ? 0 : 1, outcome);
    if (outcome === "stop") r.radio.toggleTune();
    if (outcome === "cut") r.radio.sync({ state: "live", playing: voice(12, 1) });
    else if (outcome !== "hidden") r.radio.sync(ordinary(114, { track }));
    await flush();
    assert.deepEqual(r.loads, outcome === "retry" ? [2, 6] : [2], outcome);
    if (outcome === "retry") {
      r.failed(5);
      await flush();
      assert.equal(requests, 1);
      assert.deepEqual(r.audio.plays, [0]);
    }
  }
});

test("ordinary fallback retries a mid-song YouTube error once, then starts with the station credit", async t => {
  const r = videoReceiver();
  t.after(() => r.radio.stop());
  const video = { source: "youtube", video: "X".repeat(11) };
  r.radio.sync(ordinary(118, { track: video }));
  await flush();
  r.playing(2);
  r.advance(42);
  r.position(44);
  r.buffer();
  r.failed(5);
  r.radio.sync(ordinary(75, { track: video }));
  await flush();
  assert.deepEqual(r.loads, [2, 45]);
  assert.deepEqual(r.audio.plays, []);
  r.playing(45);
  r.failed(5);
  r.radio.sync(ordinary(70, { track: video }));
  await flush();
  assert.deepEqual(r.loads, [2, 45]);
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.elements.hear.hidden, true);
});

test("ordinary fallback keeps a recoverable YouTube player when there is no usable station route", async t => {
  for (const outcome of ["blocked", "short", "second-error", "refused"]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const state = ordinary(outcome === "short" ? 4 : 90, { track: { source: "youtube", video: "X".repeat(11) } });
    if (outcome !== "short") state.playing.station_fallback = null;
    r.radio.sync(state);
    await flush();
    if (outcome === "second-error") {
      r.playing(30);
      r.failed(5);
      r.radio.sync({ ...state, playing: { ...state.playing, elapsed: 31, remaining: 89 } });
      await flush();
      r.playing(31);
      r.failed(5);
    } else if (outcome === "refused") {
      r.failed(150);
    } else {
      r.blocked();
    }
    await flush();
    assert.deepEqual(r.audio.plays, []);
    assert.equal(r.elements.hear.hidden, outcome === "refused", outcome);
    if (outcome === "refused") assert.ok(r.listening.choose(state.playing, { announced: null }).waiting);
  }
});

test("ordinary fallback waits for real music before replacing a blocked player", async t => {
  for (const usable of [false, true]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const video = { source: "youtube", video: "X".repeat(11) };
    const pending = ordinary(98, { track: video });
    delete pending.playing.station_fallback;
    pending.playing.station_fallback_pending = true;
    r.radio.sync(pending);
    await flush();
    r.blocked();
    await flush();
    assert.equal(r.elements.hear.hidden, false);
    const result = ordinary(95, { track: video });
    if (!usable) result.playing.station_fallback = null;
    r.radio.sync(result);
    await flush();
    assert.equal(r.elements.hear.hidden, usable);
    assert.deepEqual(r.audio.plays, usable ? [0] : []);
  }
});

test("watching a report retires a paused YouTube iframe and ignores late playback", async t => {
  const r = viewReceiver(t);
  const card = track("before", onScreenSong());
  r.radio.sync(card);
  await flush();
  r.playing(2);
  r.pause();
  r.radio.suspendForReport();
  r.playing(3);
  assert.ok(r.stops.length);
  assert.notEqual(r.radio.youtubePlayback(), "playing");
  r.radio.onVisible();
  const same = { ...card, playing: { ...card.playing, elapsed: 14 } };
  r.radio.sync(same, 0, { force: true });
  await flush();
  assert.deepEqual(r.loads, [2]);
  assert.equal(r.elements.hear.hidden, false);
  r.radio.unmuteNow();
  await flush();
  assert.deepEqual(r.loads, [2, 14]);
});

test("a report player belongs to the first live song even if another sync arrives before the next microtask", async t => {
  for (const stop of [false, true]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const first = track("a", onScreenSong());
    first.playing.elapsed = 14;
    const next = track("b", { ...onScreenSong(), video: "Y".repeat(11) });
    const loads = [];
    let destroyed = 0;
    const returned = { player: {
      loadVideoById(args) { loads.push({ ...args }); },
      destroy() { destroyed++; }, stopVideo() {}, getCurrentTime() { return 14; },
    } };
    let offered = true;
    r.browser.RadioReport = { session: {
      active: () => false,
      takePlayer(id, snapshot) {
        if (!offered) return null;
        assert.equal(snapshot, first);
        assert.equal(id, first.playing.track.video);
        offered = false;
        return returned;
      },
    } };
    r.radio.sync(first);
    if (stop) {
      r.radio.toggleTune();
      await flush();
      r.radio.toggleTune();
    }
    r.radio.sync(next);
    await flush();
    assert.deepEqual(loads, [{ videoId: first.playing.track.video, startSeconds: 14 }]);
    assert.equal(destroyed, 1);
    assert.deepEqual(r.loads, [2]);
    returned.notify({ target: returned.player, data: 1 });
    assert.notEqual(r.radio.youtubePlayback(), "playing");
    r.playing(2);
    assert.equal(r.radio.youtubePlayback(), "playing");
  }
});

test("a confirmed stall after the report can reopen the recording once at the live position", async t => {
  const retries = ["stall", "late end", "playing", "ended", "error then end", "buffer after progress", "lagging status"];
  for (const outcome of [...retries, "resume", "pause", "stop", "progress", "other", "blocked", "natural end"]) {
    const r = timedVideoView(t);
    const card = track("song", onScreenSong());
    let at = 2, state = 1, reads = 0, taken = false;
    const loads = [];
    const live = { player: {
      loadVideoById({ startSeconds }) { loads.push(startSeconds); }, stopVideo() {},
      getCurrentTime: () => at, getPlayerState: () => state, getDuration: () => 120,
      getVideoData: () => ({ video_id: card.playing.track.video }),
    } };
    r.browser.RadioReport = { session: {
      active: () => false,
      takePlayer() { if (!taken) { taken = true; return live; } },
    } };
    r.radio.setOnProviderRetry(() => { reads++; });
    const change = data => { state = data; live.notify({ data, target: live.player }); };
    r.radio.sync(card);
    if (outcome === "blocked") {
      change(3);
      change(2);
      assert.equal(r.elements.hear.hidden, true);
      live.check(false, state);
      assert.equal(r.elements.hear.hidden, false);
      assert.deepEqual(loads, [2]);
      assert.equal(reads, 0);
      continue;
    }
    change(1);
    at = 52;
    r.advance(50);
    if (outcome === "other") {
      live.check(true);
      assert.equal(reads, 1, "the borrowed player actually switched off the selected video");
      continue;
    }
    if (["playing", "ended", "progress", "error then end", "natural end", "buffer after progress", "lagging status"].includes(outcome)) {
      if (outcome === "natural end") at = 120;
      if (["ended", "error then end", "natural end"].includes(outcome)) state = 0;
      live.check(false, state);
      if (outcome === "error then end" || outcome === "natural end") change(0);
      if (outcome === "progress" || outcome === "buffer after progress") at++;
      if (outcome === "buffer after progress") change(3);
      if (outcome === "lagging status") {
        at += 0.02;
        change(-1);
      }
    } else change(-1);
    const expire = r.until(r.browser.RadioProviders.readyMs);
    if (outcome === "resume") change(1);
    if (outcome === "pause") change(2);
    if (outcome === "stop") r.radio.toggleTune();
    assert.equal(reads, 0);
    await expire();
    assert.equal(reads, retries.includes(outcome) ? 1 : 0, outcome);
    if (outcome !== "stall" && outcome !== "late end") continue;
    r.radio.sync({ ...card, playing: { ...card.playing, elapsed: 61 } });
    await flush();
    assert.deepEqual(loads, [2, 61]);
    assert.deepEqual(r.loads, []);
    at = 61;
    if (outcome === "late end") change(0);
    else change(1);
    change(-1);
    await r.until(r.browser.RadioProviders.readyMs)();
    assert.equal(reads, 1);
    assert.equal(r.elements.hear.hidden, false);
  }
});

test("a transferred player pairs a warning with its own pause or early end in either order", async t => {
  for (const order of [
    "blocked during buffer", "blocked before pause callback", "pause only", "pause after playback",
    "last tick", "buffer then error", "error then buffer", "finished", "recovered", "stop",
  ]) {
    const r = timedVideoView(t);
    const card = track("song", onScreenSong());
    let at = 2, state = -1, reads = 0;
    const live = { player: {
      loadVideoById() {}, stopVideo() {}, getCurrentTime: () => at,
      getPlayerState: () => state, getDuration: () => 126,
      getVideoData: () => ({ video_id: card.playing.track.video }),
    } };
    r.browser.RadioReport = { session: { active: () => false, takePlayer: () => live } };
    r.radio.setOnProviderRetry(() => { reads++; });
    function change(data) { state = data; live.notify({ data, target: live.player }); }
    r.radio.sync(card);
    change(3);
    const blocked = order === "blocked during buffer" || order === "blocked before pause callback";
    if (blocked || order === "pause only") {
      if (order === "blocked before pause callback") state = 2;
      if (blocked) live.check(false, state);
      change(2);
    } else {
      change(1);
      at = 52;
      r.advance(50);
      if (order === "buffer then error") change(3);
      live.check(false, state);
      if (order === "error then buffer") change(3);
      at = order === "finished" ? 126 : 52.02;
      if (order === "pause after playback") change(2);
      else if (order === "stop") r.radio.toggleTune();
      else if (order === "recovered") change(1);
      else change(0);
    }
    await r.until(r.browser.RadioProviders.readyMs)();
    assert.equal(reads, ["last tick", "buffer then error", "error then buffer"].includes(order) ? 1 : 0, order);
    assert.equal(r.elements.hear.hidden, !blocked, order);
  }
});

test("opening a report retires a pre-click song initialization including its late callbacks", async t => {
  for (const phase of ["api", "creating", "already ready"]) {
    const r = videoReceiver({ delayReady: true });
    t.after(() => r.radio.stop());
    const card = track("song", onScreenSong());
    const loads = [];
    const live = { player: {
      loadVideoById({ startSeconds }) { loads.push(startSeconds); },
      getCurrentTime: () => 14, stopVideo() {},
    } };
    r.radio.sync(card);
    if (phase !== "api") await flush();
    const old = r.events;
    if (phase === "already ready") old.onReady();
    r.radio.suspendForReport();
    r.browser.RadioReport = { session: { active: () => false, takePlayer: () => live } };
    r.radio.onVisible();
    r.radio.sync({ ...card, playing: { ...card.playing, elapsed: 14 } });
    old?.onReady();
    old?.onError({ data: 5 });
    await flush();
    assert.deepEqual(r.loads, [], phase);
    assert.deepEqual(loads, [14], phase);
    live.notify({ data: 1, target: live.player });
    assert.equal(r.radio.youtubePlayback(), "playing", phase);
  }
});

test("visibility recovery immediately breaks out of station_fallback when YouTube becomes visible", async t => {
  const r = viewReceiver(t);
  const state = ordinary(118, { track: onScreenSong() });
  r.hide();
  r.radio.sync(state);
  await flush();
  assert.deepEqual(r.audio.plays, []);
  assert.equal(r.radio.youtubePlayback(), "offscreen");
  // Simulate visibility returning after occlusion — live original loads immediately.
  r.advance(5);
  r.show();
  r.radio.sync(ordinary(113, { track: onScreenSong() }));
  await flush();
  assert.deepEqual(r.loads, [7]);
});

test("popup fallback opens /?mini=1&ch= and stops opener playback", async t => {
  const opened = [];
  const r = viewReceiver(t, { timers: {
    open(url, name, features) { opened.push({ url, name, features }); return { closed: false }; },
  } });
  r.radio.sync(track("popup-song", onScreenSong()));
  await flush();
  assert.equal(r.radio.isTuned(), true);
  const res = await r.radio.openMiniPlayer("lounge");
  assert.equal(res.mode, "popup");
  assert.equal(res.stoppedOpener, true);
  assert.equal(opened.length, 1);
  assert.equal(opened[0].url, "/?mini=1&ch=lounge");
  assert.equal(r.radio.isTuned(), false);
});
