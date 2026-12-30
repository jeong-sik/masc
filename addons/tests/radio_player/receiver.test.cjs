// Tuning, volume, the level meter, the mini player and coming back to the tab.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const {
  flush, media, mount, receiver, speech, voice, song, stage, track, declaredVideo, spotify, apple,
  viewReceiver, onScreenSong, introducedAt, songAt, nextLine, tabSession, original, withOriginal,
  timedReceiver,
} = require("./fixture.cjs");

test("the receiver restores valid mix settings even before the AudioContext exists", () => {
  const values = new Map();
  const localStorage = { getItem: k => values.get(k), setItem: (k, v) => values.set(k, v) };
  const first = receiver({ localStorage }, { tune: false }).mixer;
  first.setLevel("host", 53);
  first.toggleMute("panel");
  first.save();
  const { mixer } = receiver({ localStorage });
  assert.equal(mixer.gain("host"), 0.53);
  assert.equal(mixer.gain("panel"), 0);
  assert.equal(mixer.gain("music"), 1);
  mixer.reset();
  assert.equal(receiver({ localStorage }).mixer.gain("panel"), 1);
  const invalid = receiver({ localStorage: { getItem: () => '{"music":{"level":200},"host":{"mute":"true"}}' } });
  assert.equal(invalid.mixer.gain("music"), 1);
  assert.equal(invalid.mixer.gain("host"), 1);
});

test("a late stage pause can request Hear and retry once at the current live time", async () => {
  for (const [action, event] of [["hear", "paused"], ["mute", "ended"], ["volume", "paused"]]) {
    const { radio, video, elements, advance } = receiver();
    const at = elapsed => ({ state: "live", playing: null, stage: stage(elapsed) });
    video.readyState = 4;
    radio.sync(at(3));
    await flush();
    if (action === "mute") radio.toggleMute();
    if (action === "volume") radio.setVolume(0);
    radio.onVisible();
    // The tab can suspend the video after visibilitychange, before /on-air.
    video[event] = true;
    video.play = async () => { throw new Error("blocked"); };
    radio.sync(at(28));
    await flush();
    assert.equal(elements.hear.hidden, action !== "hear", action);
    advance(3);
    video[event] = false;
    video.play = media().play;
    if (action === "hear") radio.unmuteNow();
    if (action === "mute") radio.toggleMute();
    if (action === "volume") radio.setVolume(55);
    await flush();
    radio.sync(at(31));
    assert.deepEqual(video.plays, [3, 31], action);
    assert.equal(elements.hear.hidden, true);
    radio.stop();
  }
});

test("metadata delay counts against each deck's own remaining airtime", () => {
  const { radio, audio, video, advance } = receiver();
  audio.readyState = video.readyState = 0;
  radio.sync({ state: "live", playing: { ...song(12), remaining: 1 }, stage: stage(3) }, 0.5);
  advance(0.75);
  audio.loadedmetadata();
  video.loadedmetadata();
  assert.deepEqual(audio.plays, []);
  assert.deepEqual(video.plays, [4.25]);
});

test("a muted music bus cannot autoplay a fallback embed or revive an expired stage", async () => {
  for (const state of [apple("123"), { state: "live", stage: { ...stage(2), apple_music: "123", duration: 20 } },
    track("sc", { soundcloud_url: "https://soundcloud.com/artist/song" })]) {
    const { radio, mixer, embed, advance } = receiver();
    mixer.setLevel("music", 0);
    radio.sync(state);
    await flush();
    assert.equal(embed.children.length, 0);
    mixer.setLevel("music", 80);
    await flush();
    assert.equal(embed.children.length, 1);
    mixer.toggleMute("music");
    assert.equal(embed.children.length, 0);
    advance(121);
    mixer.toggleMute("music");
    await flush();
    assert.equal(embed.children.length, 0);
  }
});

test("zero volume removes autoplay embeds and keeps them off across a change", async () => {
  const { radio, embed } = receiver();
  radio.sync(apple("111"));
  assert.equal(embed.children.length, 1);
  radio.setVolume(0);
  assert.equal(embed.children.length, 0);
  radio.sync(track("sc", { soundcloud_url: "https://soundcloud.com/artist/song" }));
  radio.toggleMute();
  radio.toggleMute();
  assert.equal(embed.children.length, 0);
  radio.setVolume(20);
  await flush();
  assert.equal(embed.children.length, 1);
  assert.match(embed.children[0].src, /soundcloud/);
});

test("an expired fallback is retired even if Hear is pressed before the next poll", async () => {
  let events;
  let plays = 0;
  const stageNode = mount();
  const { radio, advance } = receiver({
    location: { origin: "http://localhost" },
    document: {
      getElementById: id => id === "yt-stage" ? stageNode : id === "yt-player" ? mount() : null,
      createElement: mount,
    },
    YT: { Player: class {
      constructor(el, options) { events = options.events; }
      loadVideoById() {}
      playVideo() { plays++; }
      stopVideo() {}
    } },
  });
  const snapshot = track("short", { apple_song: "123", alternatives: declaredVideo("a".repeat(11)) });
  snapshot.playing.remaining = 0.25;
  radio.sync(snapshot);
  await flush();
  events.onReady();
  await flush();
  assert.equal(plays, 1);
  assert.equal(stageNode.hidden, false);
  advance(0.5);
  events.onError({ data: 150 });
  radio.unmuteNow();
  assert.equal(stageNode.hidden, true);
  assert.equal(plays, 1);
  radio.stop();
});

test("an intro and outro carried on the other stereo channel still determine the handover", async () => {
  for (const side of [0, 1]) {
    const { radio, decodes, starts, advance } = receiver();
    const short = new Float32Array(8000).fill(0.2, 2500, 3500);
    const long = new Float32Array(8000).fill(0.2, 1000, 7500);
    radio.sync({ state: "live", playing: voice(8, 2), up_next: [{ kind: "track" }] });
    await flush();
    decodes.shift()({
      duration: 8, sampleRate: 1000, numberOfChannels: 2,
      getChannelData: i => i === side ? long : short,
    });
    await flush();
    assert.equal(starts[0].offset, 0.92);
    advance(4);
    assert.equal(radio.shouldDefer({ state: "live", playing: song(0) }), true);
    radio.stop();
  }
});

test("the meter clears on buffer starvation and recovers without replaying the item", async t => {
  for (const kind of ["audio", "video"]) {
    const { radio, video, audio, elements, advance } = receiver({}, { visibility: "visible" });
    t.after(() => radio.stop());
    const media = kind === "audio" ? audio : video;
    media.readyState = 4;
    radio.sync(kind === "audio" ? { state: "live", playing: song(30) }
      : { state: "live", playing: null, stage: stage(3) });
    await flush();
    const active = kind === "audio" ? "VU LIVE" : "Video";
    for (const [state, expected] of [[4, active], [2, "VU IDLE"], [3, active]]) {
      media.readyState = state;
      advance(1.1);
      radio.refreshStalledMeter();
      assert.equal(elements["vu-mode"].textContent, expected, kind + " " + state);
      if (state === 2) assert.equal(elements["vu-db"].textContent, "—");
    }
    assert.equal(media.plays.length, 1);
  }
});

test("waiting for the local play promise cannot light the meter or claim the next stage", async () => {
  const { radio, audio, video, readMeter } = receiver();
  video.readyState = 4;
  let ready;
  audio.play = () => new Promise(resolve => { ready = resolve; });
  radio.sync({ state: "live", playing: song(30) });
  assert.equal(readMeter(0.75).lit, 0);
  radio.sync({ state: "live", playing: null, stage: stage(3) });
  ready();
  await flush();
  assert.deepEqual(readMeter(0.75), { mode: "Video", value: "EXTERNAL", lit: 0 });
});

test("a paused or waiting local stream has no measured level", async () => {
  const { radio, audio, readMeter } = receiver();
  radio.sync({ state: "live", playing: song(6) });
  await flush();
  assert.equal(readMeter(0.25).value, "—");
  audio.readyState = 3;
  assert.equal(readMeter(0.25).value, "-12 dBFS");
  audio.paused = true;
  assert.equal(readMeter(0.25).lit, 0);
});

test("unavailable navigation storage does not prevent tuning or stopping", () => {
  const { radio } = receiver({ history: { get state() { throw Error("Navigation storage denied"); } } });
  assert.equal(radio.isTuned(), true);
  assert.equal(radio.toggleTune(), false);
});

test("after one missed poll only a deck with a media error rejoins the live clock", async t => {
  const live = at => ({ state: "live", playing: song(at), stage: stage(at) });
  for (const code of [2, 4]) { // MEDIA_ERR_NETWORK and pre-metadata MEDIA_ERR_SRC_NOT_SUPPORTED
    for (const failed of [["audio"], ["video"], ["audio", "video"], []]) {
      const r = receiver();
      t.after(() => r.radio.stop());
      r.radio.sync(live(5));
      await flush();
      if (!failed.length) r.audio.paused = r.video.paused = true;
      for (const kind of failed) {
        const deck = r[kind];
        deck.paused = true;
        deck.error = { code };
        deck.onerror?.();
      }
      r.advance(3);
      r.radio.sync(live(8), 0, { retryNetwork: true });
      await flush();
      r.advance(3);
      r.radio.sync(live(11));
      await flush();
      for (const kind of ["audio", "video"]) {
        assert.deepEqual(r[kind].plays, failed.includes(kind) ? [5, 8] : [5], `${code}:${kind}`);
      }
    }
  }
  for (const kind of ["audio", "video"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    const deck = r[kind];
    deck.readyState = 0;
    r.radio.sync(live(5));
    await flush();
    assert.deepEqual(deck.plays, [], `${kind} waits for metadata`);
    deck.error = { code: 4 };
    deck.onerror?.();
    r.advance(3);
    r.radio.sync(live(8), 0, { retryNetwork: true });
    deck.error = null;
    deck.readyState = 1;
    deck.loadedmetadata?.();
    await flush();
    r.advance(3);
    r.radio.sync(live(11));
    await flush();
    assert.deepEqual(deck.plays, [8], `pre-metadata ${kind}`);
  }
});

test("returning at 29 seconds reopens stalled decks only, even for the same live item", async () => {
  for (const kind of ["audio", "video"]) {
    for (const state of ["playing", "paused", "pending"]) {
      const r = receiver();
      const deck = r[kind];
      let release;
      deck.readyState = 4;
      deck.play = function () {
        this.paused = false;
        this.plays.push(this.currentTime);
        if (state === "pending" && !release) {
          return new Promise(resolve => { release = resolve; });
        }
        return Promise.resolve();
      };
      const live = at => kind === "audio"
        ? { state: "live", playing: song(at) }
        : { state: "live", stage: stage(at) };
      r.radio.sync(live(4));
      await flush();
      if (state === "paused") deck.paused = true;
      r.advance(25);
      if (state === "playing") deck.currentTime = 29;
      r.radio.onVisible();
      r.radio.sync(live(29));
      if (release) release();
      await flush();
      assert.deepEqual(deck.plays, state === "playing" ? [4] : [4, 29]);
      assert.equal(deck.currentTime, 29);
      deck.paused = true;
      r.radio.onVisible();
      r.radio.sync({ state: "off" });
      assert.equal(deck.plays.at(-1), state === "playing" ? 4 : 29);
    }
  }
});

test("returning to a paused provider seeks only when the latest clock still has airtime", async () => {
  let update;
  const seeks = [];
  const sp = receiver({
    SpotifyCard: {
      createController(el, opts, done) {
        done({
          addListener(name, listener) {
            if (name === "ready") listener();
            if (name === "playback_update") update = listener;
          },
          seek(at) { seeks.push(at); }, play() {}, pause() {}, loadUri() {},
        });
      },
    },
  });
  const snap = spotify("A");
  sp.radio.sync(snap);
  await flush();
  update({ data: { isPaused: false, playingURI: "spotify:track:" + "A".repeat(22) } });
  sp.radio.onVisible();
  sp.radio.sync(snap);
  await flush();
  assert.deepEqual(seeks, [2]);
  update({ data: { isPaused: true, playingURI: "spotify:track:" + "A".repeat(22) } });
  sp.radio.onVisible();
  sp.radio.sync({ ...snap, playing: { ...snap.playing, elapsed: 31 } });
  await flush();
  assert.deepEqual(seeks, [2, 31]);
  sp.radio.stop();
});

test("restoring an unseekable embed does not autoplay the song from zero", async () => {
  const saved = { radioListening: { tuned: true, volume: 0.4, muted: false } };
  for (const item of [apple("111"), track("sc", { soundcloud_url: "https://soundcloud.com/artist/song" })]) {
    const tab = tabSession(saved, { type: "reload" });
    tab.radio.sync({ ...item, playing: { ...item.playing, elapsed: 58 } });
    await flush();
    assert.doesNotMatch(tab.embed.children[0].src, /autoplay=1|auto_play=true/);
    tab.radio.sync(apple("222"));
    assert.match(tab.embed.children[0].src, /autoplay=1/);
  }
});

test("a deck that resumed before focus skips the interruption only once without replaying", async () => {
  for (const position of [30, 48.25, 49.5]) {
    const { radio, audio, video } = receiver();
    const live = (trackAt, stageAt) => ({ state: "live", playing: song(trackAt), stage: stage(stageAt) });
    audio.readyState = video.readyState = 4;
    const first = live(4, 2);
    radio.sync(first);
    await flush();
    audio.currentTime = position;
    video.currentTime = position - 2;
    radio.onVisible();
    radio.sync(first, 5); // A local control may still be using the old snapshot.
    radio.sync(live(49, 47));
    assert.equal(audio.currentTime, position === 30 ? 49 : position);
    assert.equal(video.currentTime, position === 30 ? 47 : position - 2);
    assert.deepEqual(audio.plays, [4]);
    assert.deepEqual(video.plays, [2]);
    radio.sync(live(65, 63));
    assert.equal(audio.currentTime, position === 30 ? 49 : position);
    radio.stop();
  }
});

test("a late embed cannot start from zero during or just after a tab switch", async () => {
  for (const item of [apple("111"), track("sc", { soundcloud_url: "https://soundcloud.com/artist/song" })]) {
    for (const hidden of [false, true]) {
      const { radio, embed } = receiver({}, { visibility: hidden ? "hidden" : "visible" });
      const first = track("local", { audio_url: "/track/local:sample01" });
      radio.sync(first);
      if (!hidden) {
        radio.onVisible();
        radio.sync(first, 1);
      }
      radio.sync({ ...item, playing: { ...item.playing, elapsed: 58 } });
      await flush();
      assert.doesNotMatch(embed.children[0].src, /autoplay=1|auto_play=true/);
      radio.sync({ ...apple("222"), playing: { ...apple("222").playing, elapsed: 0 } });
      assert.match(embed.children[0].src, /autoplay=1/);
      radio.stop();
    }
  }
});

test("stopping and retuning during a return poll cannot replay the previous item", async () => {
  const { radio, audio } = receiver();
  const previous = { state: "live", playing: song(5) };
  radio.sync(previous);
  await flush();
  radio.onVisible();
  radio.toggleTune();
  radio.toggleTune();
  radio.sync(previous, 15);
  assert.deepEqual(audio.plays, [5]);
  radio.sync({ state: "live", playing: { ...song(7), id: "next" } });
  assert.deepEqual(audio.plays, [5, 7]);
  radio.stop();
});

test("unmuting a silent embed waits for the new poll and respects a second mute", () => {
  for (const again of [false, true]) {
    const r = receiver();
    r.radio.toggleMute();
    r.radio.sync(apple("123"));
    r.radio.onVisible();
    r.radio.toggleMute();
    if (again) r.radio.toggleMute();
    assert.equal(r.embed.children.length, 0);
    r.radio.sync(apple("123"));
    assert.equal(r.embed.children.length, again ? 0 : 1);
    if (!again) assert.doesNotMatch(r.embed.children[0].src, /autoplay=1/);
    r.radio.stop();
  }
});

test("the first fresh poll handles a pause arriving just after visibility changes", async () => {
  const calls = [];
  const kit = {
    isAuthorized: true, isPlaying: false, stop() { this.isPlaying = false; },
    setQueue() {}, play() { this.isPlaying = true; }, seekToTime(offset) { calls.push(offset); },
  };
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => kit },
  });
  r.radio.setCapabilities({ apple_music: true });
  const song = apple("111");
  const at = elapsed => ({ ...song, playing: { ...song.playing, elapsed } });
  r.radio.sync(at(2));
  await flush();
  r.radio.onVisible();
  r.radio.sync(at(23));
  await flush();
  assert.deepEqual(calls, [2]);
  r.radio.onVisible();
  kit.isPlaying = false;
  r.radio.sync(at(32));
  await flush();
  r.radio.sync(at(33));
  await flush();
  assert.deepEqual(calls, [2, 32]);
  r.radio.stop();
});

test("disconnected listeners follow consecutive music slots without launching another app", () => {
  const { audio, radio, embed } = receiver();
  const song = withOriginal(apple("222"));
  song.playing.elapsed = 182;
  song.playing.duration = 300;
  radio.sync(song);
  radio.sync(song);
  assert.deepEqual(audio.plays, [2]);
  assert.equal(audio.loop, true);
  assert.equal(audio.src, original.audio_url);
  assert.equal(embed.children.length, 0);
  radio.sync(withOriginal(spotify("A")));
  assert.deepEqual(audio.plays, [2, 2]);
  radio.toggleTune();
  assert.equal(audio.loop, false);
});

test("operator-provided renditions and saved preferences reselect at live time without replay", async () => {
  const storage = new Map();
  const localStorage = { getItem: k => storage.get(k), setItem: (k, v) => storage.set(k, v) };
  const { audio, radio, listening, advance, embed } = receiver({ localStorage });
  const state = withOriginal(apple("111"));
  const local = { source: "local", audio_url: "/track/local:" + "f".repeat(64) };
  state.playing.track.alternatives = [local, { source: "soundcloud", soundcloud_url: "https://soundcloud.com/a/b" }];
  radio.sync(state);
  assert.equal(audio.src, local.audio_url);
  assert.deepEqual(audio.plays, [2]);
  advance(3);
  listening.select("soundcloud");
  await flush();
  assert.match(embed.children[0].src, /soundcloud/);
  listening.select("auto");
  assert.deepEqual(audio.plays, [2, 5]);
  assert.equal(embed.children.length, 0);
  listening.select("station");
  assert.deepEqual(audio.plays, [2, 5]);
  radio.stop();
  const second = receiver({ localStorage });
  const yt = withOriginal(track("yt", { video: "A".repeat(11) }));
  second.radio.sync(yt);
  assert.equal(second.audio.src, original.audio_url);
  second.radio.stop();
});

test("a late arrival cannot cut off the disclosure or replace the next programme", async () => {
  const { audio, radio, listening } = receiver();
  const state = apple("111");
  state.playing.announced_interval = { ...original, manual_only: true, music_after: 6 };
  listening.select("station");
  radio.sync({ ...state, playing: { ...state.playing, remaining: 5, elapsed: 115 } });
  await flush();
  assert.deepEqual(audio.plays, []);
  radio.stop();
});

test("incomplete disclosures and players without announcement support leave the original selected", () => {
  const { radio, listening, audio } = receiver();
  const state = apple("111");
  const interval = { ...original, manual_only: false, music_after: 5 };
  state.playing.announced_interval = interval;
  assert.equal(listening.choose(state.playing, {}).provider, "apple_music");
  for (const bad of [{ manual_only: "false" }, { music_after: null }, { seconds: "180" }]) {
    state.playing.announced_interval = { ...interval, ...bad };
    radio.sync(state);
    assert.deepEqual(audio.plays, []);
  }
  radio.stop();
});

test("a slow player cannot cut the announcement at the next handoff", async () => {
  const { radio, advance, audio } = receiver();
  const state = apple("111");
  state.playing.announced_interval = { ...original, manual_only: false, music_after: 6 };
  let release;
  audio.play = () => new Promise(resolve => { release = resolve; });
  radio.sync({ ...state, playing: { ...state.playing, remaining: 8, elapsed: 112 } });
  advance(3);
  release();
  await flush();
  assert.equal(audio.loop, false);
  assert.equal(audio.onended, null);
  radio.stop();
});

test("only the instrumental repeats and no part continues after the song", async t => {
  const { radio, advance, audio } = receiver();
  t.after(() => radio.stop());
  const state = apple("111");
  state.playing.announced_interval = { ...original, seconds: 90, manual_only: false, music_after: 6 };
  audio.duration = 90;
  radio.sync({ ...state, playing: { ...state.playing, remaining: 118 } });
  await flush();
  assert.equal(audio.loop, false);
  assert.deepEqual(audio.plays, [0]);
  const end = audio.onended;
  advance(90);
  audio.currentTime = 90;
  end();
  await flush();
  assert.deepEqual(audio.plays, [0, 6]);
  advance(29);
  audio.currentTime = 90;
  end();
  await flush();
  assert.deepEqual(audio.plays, [0, 6]);
});

function firstSeek(t, file = {}) {
  const requests = [];
  const r = timedReceiver({
    fetch: async (url, options) => {
      requests.push({ url, ...options });
      return { ok: true, status: 200, headers: { get: () => "24" }, arrayBuffer: async () => new ArrayBuffer(24), ...file };
    },
  });
  t.after(() => r.radio.stop());
  let reject;
  r.audio.play = () => new Promise((_, stop) => { reject = stop; });
  const live = (elapsed, remaining = 60 - elapsed) => ({
    state: "live", channel: { id: "main" }, playing: { ...song(elapsed), duration: 60, remaining },
  });
  r.radio.sync(live(.4));
  function decodeError() {
    r.audio.error = { code: 3 };
    const failed = r.audio.onerror;
    failed();
    // Removing the failed element's source rejects its pending play as well.
    reject(Object.assign(new Error(), { name: "AbortError" }));
    return failed;
  }
  return { ...r, requests, live, decodeError };
}

test("a failed local MP3 seek rejoins once at live time, including the time spent decoding", async t => {
  const r = firstSeek(t);
  assert.equal(r.audio.currentTime, .4);
  const lateError = r.decodeError();
  await flush();
  assert.equal(r.requests.length, 1);
  assert.equal(r.requests[0].url, "/track/local:sample01");
  assert.equal(r.requests[0].redirect, "error");
  assert.equal(r.requests[0].cache, "no-store");
  r.advance(1.2);
  r.decodes.shift()(speech(60));
  await flush();
  lateError();
  assert.equal(r.starts.length, 1);
  const [{ offset, source }] = r.starts;
  assert.equal(offset, 1.6);
  assert.equal(source.to, r.mixer.input("music"));
  assert.equal(source.until, 59.6);
  assert.equal(r.elements.hear.hidden, true);
  r.radio.sync(r.live(1.6, 3));
  assert.ok(Math.abs(source.until - 4.2) < .0001);
  r.radio.toggleTune();
  assert.ok(source.stopped && source.disconnected);
  assert.equal(r.timers.size, 0);
});

test("a resumed context rejoins the live offset and retires the old recovered source", async t => {
  const r = firstSeek(t);
  const running = new Set();
  r.context.addEventListener = (kind, fn) => { if (kind === "statechange") running.add(fn); };
  r.context.removeEventListener = (kind, fn) => { if (kind === "statechange") running.delete(fn); };
  r.decodeError();
  await flush();
  r.decodes.shift()(speech(60));
  await flush();
  r.context.state = "suspended";
  r.advance(5);
  r.context.state = "running";
  for (const fn of [...running]) fn();
  assert.equal(r.starts.length, 2);
  assert.ok(r.starts[0].source.disconnected && r.starts[0].source.stopped);
  assert.equal(r.starts[1].offset, 5.4);
  assert.equal(r.starts[1].source.until, 54.6);
  r.radio.stop();
  assert.equal(running.size, 0);
});

test("a cancelled, expired or timed out local decode cannot start sound later", async t => {
  for (const stop of ["tune", "station", "elapsed", "timeout"]) {
    const r = firstSeek(t);
    const late = r.decodeError();
    await flush();
    const finish = r.decodes.shift();
    if (stop === "tune") r.radio.toggleTune();
    if (stop === "station") r.radio.sync({ state: "waiting", channel: { id: "cinema" }, playing: null });
    if (stop === "timeout") r.fire(8000);
    if (stop === "elapsed") r.advance(61);
    finish(speech(60));
    late();
    await flush();
    assert.equal(r.starts.length, 0, stop);
    assert.equal(r.requests.length, 1);
    assert.equal(r.requests[0].signal.aborted, true, stop);
  }
});

test("local seek recovery stays within the file and permission bounds", async t => {
  for (const options of [{ status: 206 }, { ok: false, status: 404 },
    { headers: { get: () => String(8 * 1024 * 1024 + 1) } }, { headers: { get: () => null } }]) {
    let reads = 0;
    const r = firstSeek(t, { ...options, arrayBuffer: async () => { reads++; return new ArrayBuffer(24); } });
    r.decodeError();
    await flush();
    assert.equal(r.requests.length, 1);
    assert.equal(reads, 0);
    assert.equal(r.decodes.length, 0);
    assert.equal(r.starts.length, 0);
    assert.equal(r.elements.hear.hidden, false);
  }
  for (const [code, at, duration] of [[2, .4, 60], [4, .4, 60], [3, 0, 60], [3, .4, 301]]) {
    const r = firstSeek(t);
    Object.assign(r.audio, { error: { code }, currentTime: at, duration });
    r.audio.onerror();
    await flush();
    assert.equal(r.requests.length, 0);
    assert.equal(r.starts.length, 0);
  }
});

test("muted and zero-volume media errors still select a working rendition at live time", async () => {
  for (const fault of ["local", "vault", "startup", "seek"]) {
    const { radio, audio, elements, advance, fire } = timedReceiver();
    if (fault === "vault") radio.setVolume(0);
    else radio.toggleMute();
    if (fault === "startup") audio.readyState = 0;
    if (fault === "seek") audio.duration = 1;
    const url = fault === "vault" ? "/media/" + "a".repeat(64) : "/track/local:sample01";
    const state = withOriginal(track("first", { audio_url: url }));
    radio.sync(state);
    await flush();
    if (fault === "startup") {
      advance(8);
      audio.readyState = 1;
      fire(8000);
    } else if (fault !== "seek") audio.onerror();
    await flush();
    assert.equal(audio.src, original.audio_url);
    assert.equal(audio.plays.at(-1), fault === "startup" ? 10 : fault === "seek" ? 0 : 2);
    assert.equal(elements.hear.hidden, true);
    const plays = audio.plays.length;
    radio.setVolume(50);
    radio.sync(state);
    assert.equal(audio.plays.length, plays);
    radio.stop();
  }
});

test("silent autoplay rejection waits for the volume gesture without abandoning the slot", async () => {
  const { radio, audio, elements, advance } = timedReceiver();
  radio.setVolume(0);
  const state = withOriginal(apple("111"));
  audio.play = async () => { throw Object.assign(new Error(), { name: "NotAllowedError" }); };
  radio.sync(state);
  await flush();
  assert.equal(elements.hear.hidden, true);
  advance(4);
  audio.play = media().play;
  radio.setVolume(70);
  await flush();
  assert.deepEqual(audio.plays, [6]);
  assert.equal(audio.src, original.audio_url);
  radio.stop();
});

test("a standalone music cue follows the same preferences until a real segment takes over", async () => {
  const { radio, audio, embed, listening, advance, decodes } = receiver();
  const stage = { id: "cue", title: "무대", elapsed: 2, remaining: 30, started: 100,
    apple_music: "222", track: { source: "apple_music", apple_song: "222" }, station_music: original };
  const state = { state: "live", channel: { id: "main" }, now: 102, stage, playing: null };
  radio.sync(state);
  assert.equal(audio.src, original.audio_url);
  advance(2);
  listening.select("apple_music");
  assert.match(embed.children[0].src, /apple/);
  listening.select("station");
  assert.deepEqual(audio.plays, [2, 4]);
  radio.sync({ ...state, playing: voice(6, 0) });
  await flush();
  assert.equal(decodes.length, 1);
  assert.equal(audio.loop, false);
  assert.equal(embed.children.length, 0);
  radio.stop();
});

test("a stalled metadata load, stalled play or early EOF falls through using current airtime", async () => {
  for (const fault of ["metadata", "play", "short"]) {
    const timers = new Map();
    const { radio, audio, advance } = receiver({
      setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    });
    const snap = withOriginal(apple("111"));
    snap.playing.track.alternatives = [{ audio_url: "/track/local:" + "e".repeat(64) }];
    if (fault === "metadata") audio.readyState = 0;
    if (fault === "play") audio.play = () => new Promise(() => {});
    radio.sync(snap);
    await flush();
    advance(9);
    audio.readyState = 1;
    audio.play = media().play;
    if (fault === "short") audio.onended();
    else {
      assert.equal(timers.size, 1);
      [...timers.keys()][0]();
    }
    await flush();
    assert.equal(audio.src, original.audio_url);
    assert.equal(audio.plays.at(-1), 11);
    radio.stop();
    assert.equal(timers.size, 0);
  }
});

test("the selected player and mute survive a cached return", async () => {
  const events = {};
  const history = { state: {}, replaceState(s) { this.state = s; } };
  const { radio, listening: choices, audio, embed } = receiver({
    history, addEventListener(name, fn) { events[name] = fn; },
  });
  choices.select("station");
  radio.sync(withOriginal(apple("222")));
  radio.toggleMute();
  await flush();
  events.pagehide({ persisted: true });
  events.pageshow({ persisted: true });
  const snap = withOriginal(apple("222"));
  snap.playing.elapsed = 27;
  radio.sync(snap);
  await flush();
  assert.equal(audio.src, original.audio_url);
  assert.deepEqual(audio.plays, [2, 27]);
  assert.equal(embed.children.length, 0);
  assert.equal(radio.toggleMute(), false);
  assert.deepEqual(audio.plays, [2, 27]);
  radio.stop();
});

test("the restored tune button keeps the guide language", () => {
  const events = {};
  const tune = { classList: { add() {}, remove() {} } };
  const { radio, listening } = receiver({
    document: { getElementById: id => id === "tune" ? tune : null, createElement: mount },
    addEventListener(name, fn) { events[name] = fn; },
  });
  listening.configure("ko-KR");
  events.pagehide({ persisted: true });
  events.pageshow({ persisted: true });
  assert.equal(tune.textContent, listening.tuneLabel(true));
  radio.stop();
});

function makeClassList() {
  const set = new Set();
  return {
    add: c => set.add(c),
    remove: c => set.delete(c),
    contains: c => set.has(c),
    toggle(c, force) {
      if (force === undefined) {
        if (set.has(c)) { set.delete(c); return false; }
        set.add(c); return true;
      }
      if (force) set.add(c); else set.delete(c);
      return Boolean(force);
    },
  };
}

test("scroll dock activates .is-docked below 50% slot visibility, keeps videoVisible true, and undocks per segment", async t => {
  let slotObserver;
  const boothClasses = makeClassList();
  const slotClasses = makeClassList();
  const boothSlot = { classList: slotClasses, appendChild() {} };
  const booth = {
    classList: boothClasses,
    parentElement: boothSlot,
    querySelector: () => null,
    shadowRoot: null,
  };
  const ytStage = {
    hidden: true,
    getBoundingClientRect: () => ({ left: 0, top: 480, right: 320, bottom: 680, width: 320, height: 200 }),
  };
  const r = viewReceiver(t, { timers: {
    IntersectionObserver: class {
      constructor(fn) { slotObserver = fn; }
      observe(el) { if (el === boothSlot) this._isSlot = true; }
    },
    innerWidth: 390,
    innerHeight: 700,
  } });
  const stage = r.elements["yt-stage"];
  // Attach booth/slot via fresh receiver with slot DOM.
  const elements = {
    "video-booth": booth,
    "video-booth-slot": boothSlot,
    "dock-bar": { hidden: true },
    "dock-title": { textContent: "" },
    "yt-stage": ytStage,
    "yt-mount": { textContent: "", appendChild() {} },
    "yt-player": { id: "yt-player" },
    tune: { textContent: "", classList: makeClassList() },
  };
  const observers = [];
  const doc = {
    visibilityState: "visible",
    documentElement: { lang: "en" },
    head: { appendChild() {} },
    body: { classList: makeClassList() },
    getElementById: id => elements[id] || null,
    createElement: tag => ({ tagName: tag, classList: makeClassList(), style: {}, appendChild() {}, addEventListener() {} }),
    addEventListener() {},
  };
  ytStage.ownerDocument = doc;
  const loads = [];
  const win = {
    location: { origin: "http://127.0.0.1:8080", protocol: "http:" },
    innerWidth: 390,
    innerHeight: 700,
    visualViewport: { offsetLeft: 0, offsetTop: 0, width: 390, height: 700, addEventListener() {} },
    IntersectionObserver: class {
      constructor(fn) { this.fn = fn; observers.push(this); }
      observe(el) { this.target = el; }
    },
    addEventListener() {},
    setTimeout,
    clearTimeout,
    YT: { PlayerState: { PLAYING: 1, PAUSED: 2, BUFFERING: 3, ENDED: 0 }, Player: class {
      constructor(_el, opts) { setImmediate(() => opts.events.onReady()); }
      loadVideoById({ startSeconds }) { loads.push(startSeconds); }
      stopVideo() {}
      destroy() {}
    } },
  };
  doc.defaultView = win;
  const docked = receiver({ ...win, document: doc, YT: win.YT });
  t.after(() => docked.radio.stop());
  docked.radio.sync(track("dock-song", onScreenSong()));
  await flush();
  await flush();
  const obs = observers.find(o => o.target === boothSlot);
  assert.ok(obs, "IntersectionObserver watches #video-booth-slot");
  obs.fn([{ intersectionRatio: 0.25 }]);
  assert.equal(docked.radio.isDocked(), true);
  assert.equal(elements["dock-bar"].hidden, false);
  assert.equal(docked.radio.videoVisible(), true);
  docked.radio.undock();
  assert.equal(docked.radio.isDocked(), false);
  assert.equal(elements["dock-bar"].hidden, true);
  // Keep unused references silenced cleanly.
  assert.ok(slotObserver || stage);
  assert.ok(loads.length >= 1);
});

test("Document PiP keeps YouTube playing via ownerDocument.defaultView when opener is hidden and restores on pagehide", async t => {
  const boothClasses = makeClassList();
  const slotClasses = makeClassList();
  const movedTo = [];
  const shadowSlot = { tagName: "SLOT" };
  const ytStageChildren = [shadowSlot];
  const boothSlot = {
    classList: slotClasses,
    appendChild(node) { node.parentElement = boothSlot; ytStage.ownerDocument = mainDoc; movedTo.push("slot"); },
  };
  const ytMountChildren = [];
  const ytMountEl = {
    id: "yt-mount",
    set textContent(v) { if (v === "") ytMountChildren.length = 0; },
    get textContent() { return ""; },
    appendChild(child) { ytMountChildren.push(child); },
  };
  const booth = {
    classList: boothClasses,
    parentElement: boothSlot,
    querySelector: sel => (sel === "#yt-mount" ? ytMountEl : null),
    shadowRoot: null,
  };
  const ytStage = {
    hidden: true,
    children: ytStageChildren,
    set textContent(v) { if (v === "") ytStageChildren.length = 0; },
    get textContent() { return ""; },
    appendChild(child) { ytStageChildren.push(child); },
    getBoundingClientRect: () => ({ left: 0, top: 0, right: 320, bottom: 200, width: 320, height: 200 }),
  };
  const pipLinks = [];
  const pipListeners = {};
  const pipBodyChildren = [];
  const pipDoc = {
    visibilityState: "visible",
    head: { appendChild(el) { pipLinks.push(el); } },
    body: { className: "", appendChild(el) { pipBodyChildren.push(el); } },
    getElementById(id) {
      if (id === "yt-mount") return ytMountEl;
      if (id === "yt-player") return ytMountChildren.find(c => c.id === "yt-player") || null;
      if (id === "dock-title") return elements["dock-title"];
      return null;
    },
    createElement(tag) {
      return {
        tagName: tag, id: "", className: "", textContent: "",
        ownerDocument: pipDoc,
        appendChild(child) { if (child === booth) { booth.parentElement = this; ytStage.ownerDocument = pipDoc; movedTo.push("pip"); } },
        addEventListener() {},
      };
    },
    addEventListener() {},
  };
  const pipLoads = [];
  const pipTargets = [];
  let pipFrame;
  const pipWin = {
    document: pipDoc,
    closed: false,
    innerWidth: 360,
    innerHeight: 360,
    addEventListener(name, fn) { pipListeners[name] = fn; },
    focus() {},
    close() { pipWin.closed = true; },
    YT: { PlayerState: { PLAYING: 1, PAUSED: 2, BUFFERING: 3, ENDED: 0 }, Player: class {
      constructor(el, opts) {
        pipTargets.push(el);
        pipFrame = { events: opts.events, at: 0 };
        setImmediate(() => opts.events.onReady());
      }
      getCurrentTime() { return pipFrame.at; }
      loadVideoById({ startSeconds }) { pipLoads.push(startSeconds); }
      stopVideo() {}
      destroy() { ytMountChildren.length = 0; }
    } },
  };
  pipDoc.defaultView = pipWin;
  const elements = {
    "video-booth": booth,
    "video-booth-slot": boothSlot,
    "dock-bar": { hidden: true },
    "dock-title": { textContent: "" },
    "yt-stage": ytStage,
    "yt-mount": ytMountEl,
  };
  ytMountChildren.push({ id: "yt-player", ownerDocument: null });
  const mainDoc = {
    visibilityState: "visible",
    documentElement: { lang: "en" },
    head: { appendChild() {} },
    body: { classList: makeClassList() },
    getElementById(id) {
      if (id === "yt-player") return ytStage.ownerDocument === mainDoc ? (ytMountChildren.find(c => c.id === "yt-player") || null) : null;
      if (id === "yt-mount") return ytStage.ownerDocument === mainDoc ? ytMountEl : null;
      return elements[id] || null;
    },
    createElement: tag => ({ tagName: tag, id: "", ownerDocument: mainDoc, classList: makeClassList(), style: {}, appendChild() {}, addEventListener() {} }),
    addEventListener() {},
  };
  ytStage.ownerDocument = mainDoc;
  ytMountChildren[0].ownerDocument = mainDoc;
  const mainWin = {
    location: { origin: "http://127.0.0.1:8080", protocol: "http:" },
    innerWidth: 390,
    innerHeight: 700,
    documentPictureInPicture: { requestWindow: async () => pipWin },
    addEventListener() {},
    setTimeout,
    clearTimeout,
    YT: { PlayerState: { PLAYING: 1, PAUSED: 2, BUFFERING: 3, ENDED: 0 }, Player: class {
      constructor(_el, opts) { setImmediate(() => opts.events.onReady()); }
      loadVideoById() {}
      stopVideo() {}
      destroy() { ytMountChildren.length = 0; }
    } },
  };
  mainDoc.defaultView = mainWin;
  const r = receiver({ ...mainWin, document: mainDoc, YT: mainWin.YT });
  t.after(() => r.radio.stop());
  r.radio.sync(track("pip-song", onScreenSong()));
  await flush();
  await flush();
  const res = await r.radio.openMiniPlayer("main");
  assert.equal(res.mode, "pip");
  assert.equal(r.radio.isMiniPlayerOpen(), true);
  assert.equal(pipLinks.length, 1);
  assert.match(pipLinks[0].href, /\/dial\.css$/);
  assert.equal(pipLinks[0].style, undefined);
  assert.ok(movedTo.includes("pip"));
  // Shadow DOM <slot> stays intact and #yt-player is created inside pipDoc's #yt-mount!
  assert.equal(ytStage.children.length, 1);
  assert.equal(ytStage.children[0], shadowSlot);
  assert.equal(ytMountChildren.length, 1);
  assert.equal(ytMountChildren[0].id, "yt-player");
  assert.equal(ytMountChildren[0].ownerDocument, pipDoc);
  // Opener window occluded while PiP window remains visible!
  mainDoc.visibilityState = "hidden";
  assert.equal(r.radio.videoVisible(), true);
  await flush();
  await flush();
  assert.ok(pipLoads.length >= 1);
  assert.equal(pipTargets[0], ytMountChildren[0]);
  // Restore booth back to slot on pagehide; <slot> stays intact and player remounts in mainDoc!
  pipListeners.pagehide();
  await flush();
  await flush();
  assert.equal(r.radio.isMiniPlayerOpen(), false);
  assert.equal(movedTo.at(-1), "slot");
  assert.equal(ytStage.children.length, 1);
  assert.equal(ytStage.children[0], shadowSlot);
  assert.equal(ytMountChildren.length, 1);
  assert.equal(ytMountChildren[0].ownerDocument, mainDoc);
  // The next song's frame is prepared in the tab, then the stage moves to the
  // window during the introduction. The song needs a frame of that window.
  r.radio.sync(introducedAt(105));
  await flush();
  await flush();
  await r.radio.openMiniPlayer("main");
  const loadsBefore = pipLoads.length;
  r.radio.sync(songAt(112));
  await flush();
  await flush();
  assert.deepEqual(pipLoads.slice(loadsBefore), [0]);
  assert.equal(ytMountChildren.at(-1).ownerDocument, pipDoc);
  // The listener returns to the tab during that song's last seconds. The
  // line that waits for its ending starts, at its first syllable.
  mainDoc.visibilityState = "visible";
  r.advance(3);
  pipFrame.events.onStateChange({ data: 1 });
  r.advance(177);
  pipFrame.at = 177;
  assert.equal(r.radio.sync(nextLine(292, 10)), "deferred");
  pipListeners.pagehide();
  await flush();
  r.decodes.at(-1)(speech(10));
  await flush();
  assert.equal(r.radio.listeningState().source, "voice");
  assert.ok(r.starts.at(-1).offset <= 1);
});

function makeSystemPipEnv(mode) {
  const drawCalls = [];
  const videoListeners = {};
  const intervalFns = [];
  let nextIntervalId = 1;
  const clearedIntervals = [];
  const bodyChildren = [];
  const mediaSession = { metadata: null, playbackState: "none", handlers: {}, setActionHandler(k, fn) { this.handlers[k] = fn; } };
  const fakeStream = { kind: "canvas-stream" };
  const ctx2d = {
    fillStyle: "",
    font: "",
    clearRect(...args) { drawCalls.push(["clearRect", ...args]); },
    fillRect(...args) { drawCalls.push(["fillRect", ...args]); },
    fillText(...args) { drawCalls.push(["fillText", args[0]]); },
    measureText: s => ({ width: String(s).length * 10 }),
  };
  const fakeCanvas = {
    width: 0,
    height: 0,
    getContext: type => (type === "2d" ? ctx2d : null),
    captureStream: fps => { fakeCanvas.fps = fps; return fakeStream; },
  };
  const fakeVideo = {
    className: "",
    muted: false,
    playsInline: false,
    paused: true,
    srcObject: null,
    width: 0,
    height: 0,
    style: undefined,
    webkitPresentationMode: "inline",
    attrs: {},
    setAttribute(k, v) { this.attrs[k] = v; },
    addEventListener(name, fn) { videoListeners[name] = fn; },
    playCalls: 0,
    pipCalls: 0,
    async play() { this.playCalls += 1; this.paused = false; },
  };
  if (mode === "standard") {
    fakeVideo.requestPictureInPicture = async () => {
      fakeVideo.pipCalls += 1;
      doc.pictureInPictureElement = fakeVideo;
    };
  } else {
    fakeVideo.webkitSupportsPresentationMode = m => m === "picture-in-picture";
    fakeVideo.webkitSetPresentationMode = m => {
      fakeVideo.pipCalls += 1;
      fakeVideo.webkitPresentationMode = m;
      videoListeners.webkitpresentationmodechanged?.();
    };
  }
  const miniBtn = {
    attrs: {},
    setAttribute(k, v) { this.attrs[k] = v; },
  };
  const doc = {
    visibilityState: "visible",
    pictureInPictureElement: null,
    documentElement: { lang: "en" },
    head: { appendChild() {} },
    body: { classList: makeClassList(), appendChild(el) { bodyChildren.push(el); } },
    getElementById(id) {
      if (id === "mini-player-btn") return miniBtn;
      return null;
    },
    createElement(tag) {
      if (tag === "canvas") return fakeCanvas;
      if (tag === "video") return fakeVideo;
      return { tagName: tag, className: "", classList: makeClassList(), appendChild() {}, addEventListener() {} };
    },
    addEventListener() {},
  };
  const env = {
    document: doc,
    navigator: { mediaSession },
    MediaMetadata: class { constructor(init) { Object.assign(this, init); } },
    setInterval(fn) { const id = nextIntervalId++; intervalFns.push({ id, fn }); return id; },
    clearInterval(id) { clearedIntervals.push(id); },
  };
  return { env, doc, fakeCanvas, fakeVideo, videoListeners, drawCalls, intervalFns, clearedIntervals, bodyChildren, mediaSession, miniBtn };
}

test("system video PiP keeps opener tuned, draws while hidden, and tears down on leavepictureinpicture", async t => {
  const pip = makeSystemPipEnv("standard");
  const r = receiver({
    ...pip.env,
    documentPictureInPicture: { requestWindow: async () => { throw new Error("rejected"); } },
  });
  t.after(() => r.radio.stop());
  r.radio.sync(track("sys-pip-song", { source: "apple_music", apple_song: "555", artist: "IU", title: "Palette", seconds: 217 }));
  await flush();
  assert.equal(r.radio.isTuned(), true);
  assert.equal(r.radio.primeMiniPlayer(), false);
  const res = await r.radio.openMiniPlayer("main");
  assert.equal(res.mode, "video-pip");
  assert.equal(res.active, true);
  assert.equal(res.stoppedOpener, false);
  assert.equal(r.radio.isTuned(), true);
  assert.equal(r.radio.isMiniPlayerOpen(), true);
  assert.equal(pip.fakeVideo.className, "pip-proxy-video");
  assert.equal(pip.fakeVideo.style, undefined);
  assert.equal(pip.fakeVideo.pipCalls, 1);
  assert.equal(pip.bodyChildren.includes(pip.fakeVideo), true);
  assert.equal(pip.miniBtn.attrs["aria-pressed"], "true");
  assert.equal(pip.mediaSession.metadata.title, "Palette");
  assert.equal(pip.mediaSession.playbackState, "playing");

  // Draws live canvas card even while opener tab is hidden.
  const callsBefore = pip.drawCalls.length;
  pip.doc.visibilityState = "hidden";
  assert.ok(pip.intervalFns.length >= 1);
  pip.intervalFns.at(-1).fn();
  assert.ok(pip.drawCalls.length > callsBefore);

  // Clicking openMiniPlayer again while video-pip is active exits PiP cleanly without stopping opener.
  let exitCalls = 0;
  pip.doc.exitPictureInPicture = async () => {
    exitCalls += 1;
    pip.doc.pictureInPictureElement = null;
  };
  const toggleRes = await r.radio.openMiniPlayer("main");
  assert.equal(toggleRes.mode, "video-pip");
  assert.equal(toggleRes.active, false);
  assert.equal(toggleRes.stoppedOpener, false);
  assert.equal(exitCalls, 1);
  assert.equal(r.radio.isMiniPlayerOpen(), false);
  assert.equal(r.radio.isTuned(), true);
  assert.equal(pip.miniBtn.attrs["aria-pressed"], "false");

  // Re-open and verify MediaSession play/pause routes through setOnToggleTune callback.
  let toggleCalls = 0;
  r.radio.setOnToggleTune(() => { toggleCalls += 1; r.radio.toggleTune(); });
  const reopenRes = await r.radio.openMiniPlayer("main");
  assert.equal(reopenRes.active, true);
  pip.mediaSession.handlers.pause();
  assert.equal(toggleCalls, 1);
  assert.equal(r.radio.isTuned(), false);
  pip.mediaSession.handlers.play();
  assert.equal(toggleCalls, 2);
  assert.equal(r.radio.isTuned(), true);

  // Clean teardown on leavepictureinpicture.
  pip.doc.pictureInPictureElement = null;
  pip.videoListeners.leavepictureinpicture();
  assert.equal(r.radio.isMiniPlayerOpen(), false);
  assert.ok(pip.clearedIntervals.includes(pip.intervalFns.at(-1).id));
  assert.equal(pip.miniBtn.attrs["aria-pressed"], "false");
  assert.equal(r.radio.isTuned(), true);
});

test("Safari webkitSetPresentationMode video PiP keeps opener tuned and tears down cleanly", async t => {
  const pip = makeSystemPipEnv("webkit");
  const r = receiver(pip.env);
  t.after(() => r.radio.stop());
  r.radio.sync(track("safari-pip-song", { source: "apple_music", apple_song: "556", artist: "Nirvana", title: "MTV Unplugged", seconds: 218 }));
  await flush();
  assert.equal(r.radio.primeMiniPlayer(), true);
  const res = await r.radio.openMiniPlayer("main");
  assert.equal(res.mode, "video-pip");
  assert.equal(res.active, true);
  assert.equal(res.stoppedOpener, false);
  assert.equal(r.radio.isTuned(), true);
  assert.equal(r.radio.isMiniPlayerOpen(), true);
  assert.equal(pip.fakeVideo.webkitPresentationMode, "picture-in-picture");
  assert.equal(pip.fakeVideo.pipCalls, 1);

  pip.fakeVideo.webkitPresentationMode = "inline";
  pip.videoListeners.webkitpresentationmodechanged();
  assert.equal(r.radio.isMiniPlayerOpen(), false);
  assert.ok(pip.clearedIntervals.length >= 1);
});

test("Document PiP pipTuneBtn invokes setOnToggleTune callback instead of bare toggleTune", async t => {
  const pipListeners = {};
  const btnHandlers = [];
  const pipDoc = {
    visibilityState: "visible",
    head: { appendChild() {} },
    body: { className: "", appendChild() {} },
    getElementById: () => null,
    createElement(tag) {
      const el = {
        tagName: tag, id: "", className: "", textContent: "", ownerDocument: pipDoc,
        appendChild() {},
        addEventListener(name, fn) { if (tag === "button" && name === "click") btnHandlers.push(fn); },
      };
      return el;
    },
    addEventListener() {},
  };
  const pipWin = {
    document: pipDoc, closed: false, innerWidth: 360, innerHeight: 380,
    addEventListener(name, fn) { pipListeners[name] = fn; }, focus() {}, close() { pipWin.closed = true; },
  };
  pipDoc.defaultView = pipWin;
  const booth = { classList: makeClassList(), parentElement: null, querySelector: () => null, shadowRoot: null };
  const boothSlot = { classList: makeClassList(), appendChild(n) { n.parentElement = boothSlot; } };
  booth.parentElement = boothSlot;
  const mainDoc = {
    visibilityState: "visible", documentElement: { lang: "en" },
    head: { appendChild() {} }, body: { classList: makeClassList() },
    getElementById: id => (id === "video-booth" ? booth : id === "video-booth-slot" ? boothSlot : null),
    createElement: tag => ({ tagName: tag, classList: makeClassList(), appendChild() {}, addEventListener() {} }),
    addEventListener() {},
  };
  const r = receiver({ document: mainDoc, documentPictureInPicture: { requestWindow: async () => pipWin } });
  t.after(() => { pipListeners.pagehide?.(); r.radio.stop(); });
  let toggled = 0;
  r.radio.setOnToggleTune(() => { toggled += 1; r.radio.toggleTune(); });
  const res = await r.radio.openMiniPlayer("main");
  assert.equal(res.mode, "pip");
  assert.ok(btnHandlers.length >= 1);
  assert.equal(r.radio.isTuned(), true);
  btnHandlers[0](); // pipTuneBtn
  assert.equal(toggled, 1);
  assert.equal(r.radio.isTuned(), false);
  btnHandlers[0]();
  assert.equal(toggled, 2);
  assert.equal(r.radio.isTuned(), true);
});
