// Songs on Apple Music and its embedded card.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const {
  flush, mount, receiver, song, track, declaredVideo, spotify, apple, viewReceiver, onScreenSong,
  introducedAt, songAt, original, withOriginal, checkingSong, announcedSong, timedReceiver, ordinary, withPromos,
  spotifyCards,
} = require("./fixture.cjs");

async function appleReceiver(kit) {
  const { radio } = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({ isAuthorized: true, authorize() {}, ...kit }) },
  });
  radio.setCapabilities({ apple_music: true });
  await radio.connectAppleMusic();
  return radio;
}

test("a late Apple Music play completion cannot stop its successor", async () => {
  let finish, current;
  const radio = await appleReceiver({
    setQueue({ song }) { current = song; },
    play() { if (current === "111") return new Promise(resolve => { finish = resolve; }); },
    stop() { current = null; },
  });
  radio.sync(apple("111"));
  await flush();
  radio.sync(apple("222"));
  await flush();
  assert.equal(current, "222");
  finish();
  await flush();
  assert.equal(current, "222");
  radio.stop();
  assert.equal(current, null);
});

test("a delayed MusicKit queue change cannot overwrite the latest selection", async () => {
  let current, finish;
  const played = [];
  const radio = await appleReceiver({
    async setQueue({ song }) {
      if (song === "111") await new Promise(resolve => { finish = resolve; });
      current = song;
    },
    play() { played.push(current); },
    stop() { current = null; },
  });
  radio.sync(apple("111"));
  await flush();
  radio.sync(apple("222"));
  radio.sync(apple("333"));
  await flush();
  finish();
  await flush();
  assert.deepEqual(played, ["333"]);
  assert.equal(current, "333");
});

test("an abandoned MusicKit queue uses the current embed until the old call settles", async () => {
  let finish;
  const queued = [];
  const { radio, embed } = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: {
      configure: async () => ({
        isAuthorized: true, authorize() {}, stop() {}, play() {},
        setQueue({ song }) {
          queued.push(song);
          if (song === "111") return new Promise(resolve => { finish = resolve; });
        },
      }),
    },
  });
  radio.setCapabilities({ apple_music: true });
  await radio.connectAppleMusic();
  radio.sync(apple("111"));
  await flush();
  radio.stop();
  radio.sync(apple("222"));
  await flush();
  assert.match(embed.children[0].src, /song\/222\?/);
  finish();
  await flush();
  radio.sync(apple("333"));
  await flush();
  assert.equal(embed.children.length, 0);
  assert.deepEqual(queued, ["111", "333"]);
});

test("Apple Music opens a witnessed song at its first note and joins a song in progress live", async () => {
  for (const [before, now, expected] of [
    [introducedAt(105), 116, ["111", "play"]],
    [null, 150, ["111", "play", 40]],
    [introducedAt(105), 130, ["111", "play", 20]],
  ]) {
    const calls = [], shown = [];
    let begin;
    const r = receiver({
      fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }), arrayBuffer: async () => new ArrayBuffer(1) }),
      MusicKit: { configure: async () => ({
        isAuthorized: true, authorize() {}, stop() {}, currentPlaybackTime: 0,
        setQueue({ song }) { calls.push(song); },
        play() { calls.push("play"); return new Promise(resolve => { begin = resolve; }); },
        seekToTime(at) { calls.push(at); },
      }) },
    }, { display: { "np-title": {}, "np-kind": {}, "np-text": {}, "listening-status": { classList: {
      toggle(name, on) { if (name === "is-loading" && shown.at(-1) !== on) shown.push(on); },
    } } } });
    r.radio.setCapabilities({ apple_music: true });
    await r.radio.connectAppleMusic();
    if (before) r.radio.sync(before);
    await flush();
    r.radio.sync({ ...songAt(now), playing: { ...songAt(now).playing, track: apple("111").playing.track } });
    await flush();
    r.advance(2);
    begin();
    await flush();
    assert.deepEqual(calls, expected);
    assert.deepEqual(shown.slice(-2), [true, false]);
    r.radio.stop();
  }
});

test("a song that Apple Music only previews goes to its next player, or to Apple's card, and says why", async () => {
  const PREVIEW = 1;
  const FULL = 3;
  for (const [playbackType, backup] of [[PREVIEW, true], [PREVIEW, false], [FULL, true]]) {
    const calls = [];
    const status = {};
    const r = receiver({
      fetch: async path => {
        calls.push(path);
        return { ok: true, json: async () => ({ token: "fixture" }) };
      },
      MusicKit: { configure: async () => ({
        isAuthorized: true,
        setQueue({ song }) { calls.push(song); },
        async play() { this.nowPlayingItem = { playbackType }; },
        authorize() {}, stop() {},
        async seekToTime(at) { calls.push(at); },
      }) },
    }, { display: { "listening-status": status, "np-title": {}, "np-kind": {}, "np-text": {} } });
    r.radio.setCapabilities({ apple_music: true });
    await r.radio.connectAppleMusic();
    const entry = apple("111");
    r.radio.sync(backup ? withOriginal(entry) : entry);
    for (let turn = 0; turn < 4; turn += 1) await flush();
    const songs = calls.filter(call => call === "111" || String(call).includes("apple-song"));
    assert.deepEqual(songs, ["111"], "a preview is no reason to look for another number of the song");
    const full = playbackType === FULL;
    assert.equal(calls.includes(2), full);
    assert.equal(r.audio.plays.length, !full && backup ? 1 : 0);
    assert.equal(Boolean(r.embed.children[0]?.src.includes("/song/111")), !full && !backup);
    assert.equal(/30/.test(status.textContent), !full);
    r.radio.stop();
  }
});

test("an Apple Music song that fails stops showing that it is loading", async () => {
  const classes = new Set();
  let refuse;
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true, authorize() {}, stop() {}, setQueue() {},
      play() { return new Promise((_, reject) => { refuse = reject; }); },
    }) },
  }, { display: { "np-title": {}, "np-kind": {}, "np-text": {}, "embed-stage": mount(), "listening-status": { classList: {
    toggle(name, on) { classes[on ? "add" : "delete"](name); },
  } } } });
  r.radio.setCapabilities({ apple_music: true });
  await r.radio.connectAppleMusic();
  r.radio.sync(apple("111"));
  await flush();
  assert.ok(classes.has("is-loading"));
  refuse(Error("unavailable"));
  await flush();
  await flush();
  assert.ok(!classes.has("is-loading"));
  r.radio.stop();
});

test("muting an Apple Music song that is loading stops showing that it is loading", async () => {
  const classes = new Set();
  const queued = [];
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true, authorize() {}, stop() {}, setQueue: () => new Promise(resolve => { queued.push(resolve); }), async play() {},
    }) },
  }, { display: { "np-title": {}, "np-kind": {}, "np-text": {}, "embed-stage": mount(), "listening-status": { classList: {
    toggle(name, on) { classes[on ? "add" : "delete"](name); },
  } } } });
  r.radio.setCapabilities({ apple_music: true });
  await r.radio.connectAppleMusic();
  r.radio.sync(apple("111"));
  await flush();
  assert.ok(classes.has("is-loading"));
  r.radio.toggleMute();
  queued[0]();
  await flush();
  await flush();
  assert.ok(!classes.has("is-loading"));
  r.radio.toggleMute();
  await flush();
  assert.equal(queued.length, 2, "the song is asked for again");
  assert.ok(classes.has("is-loading"));
  r.radio.stop();
});

test("an already authorized Apple Music listener can tune in without connecting again", async () => {
  const calls = [];
  const { radio, embed } = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true,
      authorize() { calls.push("unexpected auth"); },
      setQueue({ song }) { calls.push(song); },
      play() { calls.push("play"); },
      seekToTime(time) { calls.push(time); },
    }) },
  });
  radio.setCapabilities({ apple_music: true });
  radio.sync(apple("111"));
  await flush();
  radio.sync(apple("222"));
  await flush();
  assert.deepEqual(calls, ["111", "play", 2, "222", "play", 2]);
  assert.equal(embed.children.length, 0);
});

test("automatic Apple Music setup does not ask a new listener to authorize", async () => {
  let authorizations = 0;
  const { radio, embed } = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: false, authorize() { authorizations += 1; },
    }) },
  });
  radio.setCapabilities({ apple_music: true });
  radio.sync(apple("111"));
  await flush();
  assert.equal(authorizations, 0);
  assert.match(embed.children[0].src, /song\/111/);
  radio.setVolume(0);
  assert.equal(embed.children.length, 0);
});

test("a slow authorized Apple Music session cannot start a past show", async () => {
  const played = [];
  let complete;
  const { radio, embed } = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: () => new Promise(resolve => { complete = resolve; }) },
  });
  radio.setCapabilities({ apple_music: true });
  radio.sync(apple("111"));
  await flush();
  assert.ok(complete);
  radio.sync({ state: "live", playing: song(12) });
  complete({ isAuthorized: true, setQueue({ song }) { played.push(song); }, play() {} });
  await flush();
  assert.deepEqual(played, []);
  assert.equal(embed.children.length, 0);
});

test("failed MusicKit setup can be retried and a stale result never replaces it", async () => {
  let timeout, late, attempts = 0;
  const played = [];
  const { radio, embed } = receiver({
    setTimeout(fn) { timeout = fn; }, clearTimeout() {},
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure() {
      if (++attempts === 1) return new Promise(resolve => { late = resolve; });
      return { isAuthorized: true, setQueue({ song }) { played.push(song); }, play() {} };
    } },
  });
  radio.setCapabilities({ apple_music: true });
  radio.sync(apple("111"));
  await flush();
  timeout();
  await flush();
  assert.match(embed.children[0].src, /song\/111/);
  radio.sync(apple("222"));
  await flush();
  late({ isAuthorized: false });
  await flush();
  radio.sync(apple("333"));
  await flush();
  assert.deepEqual(played, ["222", "333"]);
});

test("a late Apple authorization leaves the live Spotify controller alone", async () => {
  let approve;
  const events = [];
  const { radio } = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: false,
      async authorize() { await new Promise(resolve => { approve = resolve; }); this.isAuthorized = true; },
    }) },
    SpotifyCard: { createController(el, { uri }, ready) {
      ready({
        addListener(event, fn) { if (event === "ready") fn(); },
        play() { events.push(["play", uri]); }, pause() { events.push(["stop"]); },
      });
    } },
  });
  radio.setCapabilities({ apple_music: true });
  radio.sync(apple("111"));
  await flush();
  const connecting = radio.connectAppleMusic();
  await flush();
  radio.sync(spotify("A"));
  await flush();
  approve();
  assert.ok(await connecting);
  await flush();
  assert.deepEqual(events, [["play", "spotify:track:" + "A".repeat(22)]]);
});

async function appleWithVideo(overrides = {}, browser = {}) {
  let grant, video;
  const authListeners = [];
  const events = [];
  const state = receiver({
    ...browser,
    location: { origin: "http://localhost" },
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: () => new Promise(resolve => { grant = authorized => {
      const inst = {
        isAuthorized: authorized,
        addEventListener(name, fn) { if (name === "authorizationStatusDidChange") authListeners.push(fn); },
        authorize() { events.push("connect"); this.isAuthorized = true; },
        setQueue({ song }) { events.push(song); },
        play() { events.push("play"); },
        seekToTime(time) { events.push(time); },
        ...overrides,
      };
      state._mkInst = inst;
      resolve(inst);
      return inst;
    }; }) },
    YT: { PlayerState: { PLAYING: 1, PAUSED: 2, BUFFERING: 3, ENDED: 0 }, Player: class {
      constructor(el, options) { video = options.events; setImmediate(() => video.onReady()); }
      loadVideoById({ videoId }) { events.push(videoId); }
      getCurrentTime() { return 2; }
      playVideo() {}
      stopVideo() { events.push("stop video"); }
    } },
  });
  state.radio.setCapabilities({ apple_music: true });
  state.radio.sync(track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) }));
  await flush();
  await flush();
  assert.ok(grant);
  return {
    ...state,
    events,
    grant,
    authorizeAndNotify() {
      if (state._mkInst) state._mkInst.isAuthorized = true;
      for (const fn of authListeners) fn();
    },
    fireAuthChange() { for (const fn of authListeners) fn(); },
    get video() { return video; },
  };
}

test("an existing Apple grant resolves eagerly and plays Apple Music without flashing YouTube", async () => {
  const { radio, advance, grant, events } = await appleWithVideo();
  assert.deepEqual(events, []);
  advance(3);
  grant(true);
  await flush();
  assert.deepEqual(events, ["111", "play", 5]);
  radio.stop();
});

test("restoring Apple access cannot start a paused fallback until the listener chooses to play", async () => {
  for (const action of ["connect", "hear", "select", "next"]) {
    const r = await appleWithVideo();
    const { radio, grant, events, listening } = r;
    grant(false);
    await flush();
    await flush();
    await flush();
    for (const data of [1, 3, 2]) r.video.onStateChange({ data });
    r.authorizeAndNotify();
    await flush();
    assert.deepEqual(events, ["a".repeat(11)], action);
    radio.onVisible();
    radio.sync(track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) }));
    await flush();
    assert.deepEqual(events, ["a".repeat(11)], action);
    if (action === "connect") await radio.connectAppleMusic();
    if (action === "hear") radio.unmuteNow();
    if (action === "select") listening.select("apple_music");
    if (action === "next") radio.sync(track("next", { apple_song: "222" }));
    await flush();
    assert.deepEqual(events.slice(-3), [action === "next" ? "222" : "111", "play", 2], action);
    radio.stop();
  }
});

test("the last player choice or pause before a fresh station response wins", async () => {
  for (const pauseLast of [true, false]) {
    const r = await appleWithVideo();
    const { radio, grant, events, listening } = r;
    grant(false);
    await flush();
    await flush();
    await flush();
    for (const data of [1, 3]) r.video.onStateChange({ data });
    radio.onVisible();
    if (pauseLast) listening.select("apple_music");
    r.video.onStateChange({ data: 2 });
    if (!pauseLast) listening.select("apple_music");
    r.authorizeAndNotify();
    await flush();
    radio.sync(track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) }));
    await flush();
    assert.deepEqual(events.slice(1), pauseLast ? [] : ["stop video", "111", "play", 2]);
    radio.stop();
  }
});

test("a newer pause wins when Apple Connect finishes after a second stall", async () => {
  let accept;
  const r = await appleWithVideo({
    authorize() { return new Promise(resolve => { accept = () => { this.isAuthorized = true; resolve(); }; }); },
  });
  const { radio, grant, events } = r;
  grant(false);
  await flush();
  await flush();
  await flush();
  const pause = () => { for (const data of [1, 3, 2]) r.video.onStateChange({ data }); };
  pause();
  const pending = radio.connectAppleMusic();
  await flush();
  pause();
  accept();
  assert.equal(await pending, true);
  await flush();
  assert.deepEqual(events, ["a".repeat(11)]);
  radio.stop();
});

test("a pending Apple grant cannot replace the listener's explicit video choice", async () => {
  const { radio, grant, events, listening } = await appleWithVideo();
  listening.select("youtube");
  grant(true);
  await flush();
  radio.sync(track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) }));
  await flush();
  assert.equal(events.includes("111"), false);
  assert.equal(events.at(-1), "a".repeat(11));
  radio.stop();
});

test("only explicit Apple Connect can authorize and replace the current fallback", async () => {
  const { radio, grant, events } = await appleWithVideo();
  grant(false);
  await flush();
  await flush();
  await flush();
  assert.deepEqual(events, ["a".repeat(11)]);
  assert.equal(await radio.connectAppleMusic(), true);
  await flush();
  assert.deepEqual(events, ["a".repeat(11), "connect", "stop video", "111", "play", 2]);
  radio.stop();
});

test("a delayed Apple grant leaves another song, silence, and an expired segment alone", async () => {
  for (const interrupt of [
    ({ radio }) => radio.sync({ state: "live", playing: song(1) }),
    ({ radio }) => radio.toggleTune(),
    ({ radio }) => radio.toggleMute(),
    ({ radio }) => radio.setVolume(0),
    ({ advance }) => advance(119),
  ]) {
    const state = await appleWithVideo();
    interrupt(state);
    state.grant(true);
    await flush();
    assert.ok(!state.events.includes("111"));
    state.radio.stop();
  }
});

test("unmuting restores an Apple grant with the newest broadcast position", async () => {
  for (const restore of [r => r.toggleMute(), r => r.unmuteNow()]) {
    const { radio, grant, events, advance } = await appleWithVideo();
    radio.toggleMute();
    const latest = track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) });
    latest.playing.elapsed = 39;
    radio.sync(latest);
    grant(true);
    await flush();
    assert.deepEqual(events, []);
    advance(2);
    restore(radio);
    await flush();
    assert.deepEqual(events, ["111", "play", 41]);
    radio.stop();
  }
});

test("Connect completing after video failure only restores the same Apple handoff", async () => {
  for (const retune of [false, true]) {
    let approve;
    const r = await appleWithVideo({
      async authorize() { await new Promise(resolve => { approve = resolve; }); this.isAuthorized = true; },
    });
    const { radio, grant, events, embed, advance } = r;
    grant(false);
    await flush();
    await flush();
    await flush();
    const connecting = radio.connectAppleMusic();
    await flush();
    r.video.onError({ data: 150 });
    await flush();
    assert.match(embed.children[0].src, /song\/111/);
    if (retune) {
      radio.toggleTune();
      radio.toggleTune();
      radio.sync(track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) }));
    }
    advance(3);
    approve();
    await connecting;
    await flush();
    assert.equal(events.includes("111"), !retune);
    if (!retune) {
      assert.equal(embed.children.length, 0);
      assert.deepEqual(events.slice(-3), ["111", "play", 5]);
    }
    radio.stop();
  }
});

test("an Apple playback timeout restores video and never stops a newer Apple song", async () => {
  for (const newer of [false, true]) {
    let finish, current, timeout;
    const { radio, grant, events, advance } = await appleWithVideo({
      setQueue({ song }) { current = song; },
      play() { if (current === "111") return new Promise(resolve => { finish = resolve; }); },
      stop() { current = null; },
    }, {
      setTimeout(fn) { timeout = fn; return fn; },
      clearTimeout(fn) { if (timeout === fn) timeout = null; },
    });
    grant(true);
    await flush();
    assert.equal(current, "111");
    assert.ok(timeout);
    advance(8);
    timeout();
    await flush();
    await flush(); // The fallback creates a fresh YouTube controller after the Apple handoff.
    assert.equal(current, null);
    assert.equal(events.at(-1), "a".repeat(11));
    if (newer) {
      radio.sync(apple("222"));
      await flush();
    } else {
      current = "111";
    }
    finish();
    await flush();
    assert.equal(current, newer ? "222" : null);
    radio.stop();
  }
});

test("explicit Apple playback can retry after authorization arrives during a failed first play", async () => {
  let calls = 0;
  const { radio, events, grant, listening } = await appleWithVideo({
    async play() { if (++calls === 1) throw Error("unavailable"); },
  });
  listening.select("apple_music");
  grant(true);
  await flush();
  await flush();
  const current = track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) });
  radio.sync(current);
  await flush();
  assert.equal(calls, 1);
  assert.equal(events.at(-1), "a".repeat(11));
  assert.equal(await radio.connectAppleMusic(), true);
  await flush();
  assert.equal(calls, 2);
  assert.equal(events.at(-1), 2);
  radio.stop();
});

test("connecting an account in automatic mode switches off a station substitute to Apple Music", async t => {
  const { radio, audio, grant, events } = await appleWithVideo();
  t.after(() => radio.stop());
  radio.sync(announcedSong(118));
  grant(false);
  await flush();
  assert.equal(audio.src, original.audio_url);
  let paused = false;
  audio.pause = () => { paused = true; };
  assert.equal(await radio.connectAppleMusic(), true);
  await flush();
  assert.equal(events.includes("111"), true);
  assert.equal(paused, true);
});

test("Connect retries a failed declared Apple alternative only while it is still selected", async t => {
  const original = { source: "youtube", video: "b".repeat(11) };
  const pause = r => r.video.onStateChange({ data: 2 });
  const returning = r => r.radio.onVisible();
  const withdraw = r => r.radio.sync(track("reverse", original));
  const cases = [
    { name: "still selected", resumes: true },
    { name: "withdrawn", before: withdraw },
    { name: "new choice", before: r => r.listening.select("youtube") },
    { name: "next song", before: r => r.radio.sync(track("next", original)) },
    { name: "paused", before: pause, paused: true },
    { name: "paused during stall", before(r) { r.video.onStateChange({ data: 3 }); pause(r); }, paused: true },
    { name: "waiting for fresh poll", before: returning, poll: true, resumes: true },
    { name: "withdrawn on return", before: returning, after: withdraw },
    { name: "paused on return", before: returning, after: pause, paused: true },
    { name: "paused after selection", before: returning, paused: true,
      after(r) { r.listening.select("apple_music"); pause(r); } },
    { name: "paused while muted", before: r => r.radio.toggleMute(), paused: true,
      after(r) { pause(r); r.radio.toggleMute(); } },
  ];
  for (const scenario of cases) await t.test(scenario.name, async t => {
    let authorize, plays = 0;
    const receiver = await appleWithVideo({
      async play() { if (++plays === 1) throw Error("unavailable"); },
      authorize() { return new Promise(resolve => { authorize = resolve; }); },
    });
    const { radio, events, grant, listening } = receiver;
    t.after(() => radio.stop());
    const selected = track("reverse", {
      ...original, alternatives: [{ source: "apple_music", apple_song: "222" }],
    });
    radio.sync(selected);
    listening.select("apple_music");
    grant(true);
    await flush();
    await flush();
    assert.equal(plays, 1);
    assert.equal(events.at(-1), original.video);
    receiver.video.onStateChange({ data: 1 });
    const pending = radio.connectAppleMusic();
    await flush();
    scenario.before?.(receiver);
    receiver.advance(3);
    authorize();
    assert.equal(await pending, true);
    await flush();
    if (scenario.after || scenario.poll) assert.equal(plays, 1);
    scenario.after?.(receiver);
    if (scenario.poll || scenario.paused) radio.sync({ ...selected }, 3);
    await flush();
    assert.equal(plays, scenario.resumes ? 2 : 1);
    if (scenario.resumes) assert.deepEqual(events.slice(-2), ["222", 5]);
    if (scenario.paused) {
      radio.sync({ ...selected }, 3);
      await flush();
      assert.equal(plays, 1);
      const retry = radio.connectAppleMusic();
      await flush();
      authorize();
      await retry;
      await flush();
      assert.equal(plays, 2);
    }
  });
});

test("an unavailable authorized Apple recording resumes its video once, then allows Connect to retry", async () => {
  for (const method of ["setQueue", "play", "seekToTime"]) {
    let calls = 0;
    const { radio, events, grant } = await appleWithVideo({
      async [method](arg) {
        if (++calls === 1) throw Error("unavailable");
        if (method === "seekToTime") events.push(arg);
      },
    });
    grant(true);
    await flush();
    const current = track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) });
    radio.sync(current);
    radio.sync(current);
    await flush();
    assert.equal(calls, 1);
    assert.equal(events.filter(x => x === "a".repeat(11)).length, 1);
    assert.equal(await radio.connectAppleMusic(), true);
    await flush();
    assert.equal(calls, 2);
    assert.equal(events.at(-1), 2);
    radio.stop();
  }
});

test("MusicKit preparation counts towards the join position if the embed takes over", async () => {
  let fail;
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true, authorize() {}, stop() {},
      setQueue() { return new Promise((_, reject) => { fail = reject; }); },
    }) },
  });
  r.radio.setCapabilities({ apple_music: true });
  await r.radio.connectAppleMusic();
  r.radio.onVisible();
  const item = apple("111");
  r.radio.sync({ ...item, playing: { ...item.playing, elapsed: 0 } });
  await flush();
  r.advance(6);
  fail(new Error("no subscription"));
  await flush();
  assert.doesNotMatch(r.embed.children[0].src, /autoplay=1/);
  r.radio.stop();
});

test("a discarded MusicKit queue cannot start a song before the return poll", async () => {
  let finish;
  const calls = [];
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true, authorize() {}, stop() {},
      setQueue({ song }) {
        if (song === "111") return new Promise(resolve => { finish = resolve; });
      },
      play() { calls.push("play"); },
      seekToTime(offset) { calls.push(offset); },
    }) },
  });
  r.radio.setCapabilities({ apple_music: true });
  await r.radio.connectAppleMusic();
  r.radio.sync(apple("999"));
  await flush();
  assert.deepEqual(calls.splice(0), ["play", 2]);
  r.radio.sync(apple("111"));
  await flush();
  r.advance(5);
  r.radio.onVisible();
  finish();
  await flush();
  assert.deepEqual(calls, []);
  assert.equal(r.embed.children.length, 0);
  r.radio.sync(apple("222"));
  await flush();
  assert.deepEqual(calls, ["play", 2]);
  r.radio.stop();
});

test("only the latest Apple song can rejoin once an abandoned queue change settles", async () => {
  for (const action of ["continue", "next", "another return", "mute", "stop", "expire"]) {
    let finish;
    const calls = [];
    const r = receiver({
      fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
      MusicKit: { configure: async () => ({
        isAuthorized: true, authorize() {}, stop() {},
        setQueue({ song }) {
          calls.push(["queue", song]);
          if (!finish) return new Promise(resolve => { finish = resolve; });
        },
        play() { calls.push("play"); },
        seekToTime(offset) { calls.push(offset); },
      }) },
    });
    r.radio.setCapabilities({ apple_music: true });
    await r.radio.connectAppleMusic();
    const item = apple("222");
    const update = elapsed => r.radio.sync({ ...item, playing: { ...item.playing, elapsed } });
    const initial = action === "continue" ? "222" : "111";
    r.radio.sync(apple(initial));
    await flush();
    r.advance(4);
    r.radio.onVisible();
    update(19);
    await flush();
    if (action === "mute") r.radio.toggleMute();
    if (action === "stop") r.radio.toggleTune();
    if (action === "expire") r.advance(120);
    if (action === "continue" || action === "next") update(23);
    if (action === "another return") {
      r.radio.onVisible();
      r.radio.sync(apple("333"));
      await flush();
    }
    finish();
    await flush();
    const expected = [["queue", initial]];
    if (action === "continue" || action === "next") expected.push(["queue", "222"], "play", 23);
    if (action === "another return") expected.push(["queue", "333"], "play", 2);
    assert.deepEqual(calls, expected, action);
    r.radio.stop();
  }
});

test("automatic Apple configuration cannot start the old recording during a return poll", async () => {
  let done;
  const calls = [];
  const kit = {
    isAuthorized: true, stop() {}, setQueue({ song }) { calls.push(song); },
    play() { calls.push("play"); }, seekToTime(offset) { calls.push(offset); },
  };
  const r = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: () => new Promise(resolve => { done = resolve; }) },
  });
  r.radio.setCapabilities({ apple_music: true });
  r.radio.sync(apple("111"));
  await flush();
  r.radio.onVisible();
  done(kit);
  await flush();
  assert.deepEqual(calls, []);
  const next = apple("222");
  r.radio.sync({ ...next, playing: { ...next.playing, elapsed: 32 } });
  await flush();
  assert.deepEqual(calls, ["222", "play", 32]);
  r.radio.stop();
});

test("Apple Connect completing during a return poll follows the next fresh response once", async () => {
  for (const action of ["same", "changed", "mute", "stop"]) {
    let approve;
    const calls = [];
    const r = receiver({
      fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
      MusicKit: { configure: async () => ({
        isAuthorized: false, stop() {},
        async authorize() { await new Promise(resolve => { approve = resolve; }); this.isAuthorized = true; },
        setQueue({ song }) { calls.push(song); },
        play() { calls.push("play"); },
        seekToTime(at) { calls.push(at); },
      }) },
    });
    r.radio.setCapabilities({ apple_music: true });
    const previous = apple("111");
    r.radio.sync(previous);
    await flush();
    const connecting = r.radio.connectAppleMusic();
    await flush();
    r.radio.onVisible();
    approve();
    assert.ok(await connecting);
    r.radio.sync(previous);
    await flush();
    assert.deepEqual(calls, [], action);
    if (action === "stop") r.radio.toggleTune();
    if (action === "mute") r.radio.toggleMute();
    const id = action === "changed" ? "222" : "111";
    const live = apple(id);
    for (const elapsed of [32, 33]) {
      r.radio.sync({ ...live, playing: { ...live.playing, elapsed } });
      await flush();
    }
    assert.deepEqual(calls, ["stop", "mute"].includes(action) ? [] : [id, "play", 32], action);
    r.radio.stop();
  }
});

test("a failed declared video can play after explicit selection, retuning, or a new segment", async t => {
  for (const action of ["select", "retune", "next"]) await t.test(action, async () => {
    const r = await appleWithVideo();
    const { radio, events, grant, listening } = r;
    grant(false);
    await flush();
    await flush();
    await flush();
    r.video.onError({ data: 150 });
    await flush();
    const current = track("intro", { apple_song: "111", alternatives: declaredVideo("a".repeat(11)) });
    radio.sync(current);
    await flush();
    const plays = () => events.filter(event => event === "a".repeat(11)).length;
    assert.equal(plays(), 1);
    if (action === "select") listening.select("youtube");
    if (action === "retune") { radio.toggleTune(); radio.toggleTune(); }
    if (action === "next") current.playing.id = "another";
    radio.sync(current);
    await flush();
    await flush();
    assert.equal(plays(), 2);
    radio.stop();
  });
});

async function offlineApple(t, { choice = "apple_music", retry, grant, seek } = {}) {
  const plays = [];
  let song;
  const r = timedReceiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true, stop() {}, seekToTime: seek ?? (() => {}),
      authorize() { if (plays.length) return grant?.(); },
      setQueue(item) { song = item.song; },
      async play() {
        plays.push(song);
        if (plays.length === 1) throw Error("unavailable");
        return retry?.();
      },
    }) },
  });
  t.after(() => r.radio.stop());
  r.audio.readyState = 4;
  r.radio.setCapabilities({ apple_music: true });
  await r.radio.connectAppleMusic();
  r.listening.select(choice);
  r.radio.sync(announcedSong(118));
  await flush();
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  r.advance(9);
  r.audio.currentTime = 9;
  assert.ok(r.radio.keepStationAudio());
  assert.ok(r.radio.keepStationAudio());
  return { ...r, plays };
}

test("an offline Apple reconnect waits for the selected song on the fresh station poll", async t => {
  for (const choice of ["apple_music", "auto", "station", "different song"]) {
    const { radio, audio, listening, plays } = await offlineApple(t,
      { choice: choice === "auto" ? "auto" : "apple_music" });
    assert.equal(await radio.connectAppleMusic(), true);
    assert.deepEqual(plays, ["111"]);
    if (choice === "station") listening.select("station");
    const fresh = choice === "different song" ? apple("222") : announcedSong(109);
    radio.sync(fresh, 0, { force: true });
    await flush();
    await flush();
    assert.deepEqual(plays, (choice === "apple_music" || choice === "auto") ? ["111", "111"]
      : choice === "different song" ? ["111", "222"] : ["111"], choice);
    assert.deepEqual(audio.plays, [0]);
  }
});

test("an offline Apple grant survives a stalled tab return only for the same listening session", async t => {
  for (const when of ["before", "during", "after", "stop"]) {
    let finish;
    const r = await offlineApple(t, { grant: () => new Promise(resolve => { finish = resolve; }) });
    const pending = r.radio.connectAppleMusic();
    await flush();
    if (when === "before") { finish(); await pending; }
    r.audio.readyState = 1;
    r.radio.onVisible();
    r.audio.readyState = 4;
    if (when === "stop") r.radio.toggleTune();
    if (when === "after") {
      r.radio.sync(announcedSong(109));
      await flush();
    }
    if (when !== "before") { finish(); await pending; }
    assert.deepEqual(r.plays, when === "after" ? ["111", "111"] : ["111"]);
    if (when !== "after") r.radio.sync(announcedSong(109), 0, { force: true });
    await flush();
    assert.deepEqual(r.plays, when === "stop" ? ["111"] : ["111", "111"], when);
    assert.deepEqual(r.audio.plays, when === "after" ? [0] : [0], when);
  }
});

test("a muted Apple retry keeps the explicit choice until sound returns or the listener switches", async t => {
  for (const change of ["mute", "volume", "station"]) {
    const r = await offlineApple(t);
    await r.radio.connectAppleMusic();
    if (change === "volume") r.radio.setVolume(0);
    else r.radio.toggleMute();
    r.radio.sync(announcedSong(109), 0, { force: true });
    r.radio.sync(announcedSong(108));
    await flush();
    assert.deepEqual(r.plays, ["111"]);
    if (change === "station") r.listening.select("station");
    if (change === "volume") r.radio.setVolume(55);
    else r.radio.toggleMute();
    await flush();
    assert.deepEqual(r.plays, change === "station" ? ["111"] : ["111", "111"], change);
  }
});

test("refocusing during an Apple attempt starts the current song and ignores the retired play", async t => {
  let finish;
  const r = await offlineApple(t, {
    retry() { if (!finish) return new Promise(resolve => { finish = resolve; }); },
  });
  await r.radio.connectAppleMusic();
  r.radio.sync(announcedSong(109));
  await flush();
  r.radio.onVisible();
  r.radio.sync(announcedSong(108));
  await flush();
  finish();
  await flush();
  r.radio.sync(announcedSong(107));
  assert.deepEqual(r.plays, ["111", "111", "111"]);
  assert.deepEqual(r.audio.plays, [0]);
});

test("a fresh clock controls a late Apple failure even if the recording did not change", async t => {
  for (const extend of [false, true]) {
    let fail;
    const r = await offlineApple(t, { retry: () => new Promise((_, reject) => { fail = reject; }) });
    await r.radio.connectAppleMusic();
    r.radio.sync(announcedSong(extend ? 4 : 109));
    await flush();
    r.radio.sync(announcedSong(extend ? 100 : 2));
    r.advance(5);
    fail(Error("unavailable"));
    await flush();
    assert.equal(r.embed.children.length, 0);
    assert.deepEqual(r.audio.plays, extend ? [0, 9] : [0]);
  }
});

test("a failed Apple retry can use a confirmed local master during an interval check", async t => {
  const r = await offlineApple(t, { retry: async () => { throw Error("unavailable"); } });
  await r.radio.connectAppleMusic();
  const song = checkingSong(109);
  const local = "/track/local:" + "c".repeat(64);
  song.playing.track.alternatives = [{ source: "local", audio_url: local }];
  r.radio.sync(song, 0, { force: true });
  await flush();
  await flush();
  assert.deepEqual(r.plays, ["111", "111"]);
  assert.deepEqual(r.audio.plays, [0, 11]);
  assert.equal(r.audio.src, local);
});

test("a failed Apple retry returns to the confirmed interval without repeating its notice", async t => {
  for (const stage of ["confirmed", "checking", "short", "seek", "replaced", "withdrawn"]) {
    await t.test(stage, async t => {
      let fail;
      const blocked = () => new Promise((_, reject) => { fail = reject; });
      const r = await offlineApple(t, stage === "seek" ? { seek: blocked } : { retry: blocked });
      await r.radio.connectAppleMusic();
      const left = stage === "short" || stage === "seek" ? 4 : 109;
      const snapshot = () => stage === "checking" ? checkingSong(left) : announcedSong(left);
      r.radio.sync(snapshot(), 0, { force: true });
      await flush();
      assert.deepEqual(r.plays, ["111", "111"]);
      const next = snapshot();
      if (stage === "replaced") next.playing.announced_interval.audio_url = "/interval/" + "f".repeat(64) + ".mp3";
      if (stage === "withdrawn") delete next.playing.announced_interval;
      r.radio.sync(next);
      await flush();
      assert.deepEqual(r.audio.plays, [0]);
      fail(Error("unavailable"));
      await flush();
      if (stage === "withdrawn") {
        assert.deepEqual(r.audio.plays, [0]);
        return;
      }
      if (stage === "checking") {
        assert.deepEqual(r.audio.plays, [0]);
        r.radio.sync(announcedSong(left));
        await flush();
      }
      assert.deepEqual(r.audio.plays, [0, stage === "replaced" ? 0 : 9]);
      assert.equal(r.embed.children.length, 0);
      r.advance(left);
      r.fire(left * 1000);
      assert.equal(r.audio.onended, null);
    });
  }
});

test("a MusicKit grant revoked while queueing cannot start playback", async () => {
  let release;
  let plays = 0;
  const kit = { isAuthorized: true, authorize() {}, stop() {},
    setQueue: () => new Promise(resolve => { release = resolve; }),
    play() { plays++; } };
  const { radio, audio } = receiver({
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => kit },
  });
  radio.setCapabilities({ apple_music: true });
  await radio.connectAppleMusic();
  radio.sync(withOriginal(apple("123")));
  await flush();
  kit.isAuthorized = false;
  release();
  await flush();
  assert.equal(plays, 0);
  assert.equal(audio.src, original.audio_url);
  radio.stop();
});

test("automatic mode prefers authorized Apple Music over YouTube even when visible", async t => {
  const calls = [];
  const r = viewReceiver(t, { timers: {
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true,
      authorize() { calls.push("unexpected prompt"); },
      setQueue({ song }) { calls.push(["setQueue", song]); },
      play() { calls.push("play"); },
      seekToTime(at) { calls.push(["seek", at]); },
      stop() { calls.push("stop"); },
    }) },
  } });
  r.radio.setCapabilities({ apple_music: true });
  await flush();
  const state = track("yt-with-apple", {
    source: "youtube",
    video: "Y".repeat(11),
    alternatives: [{ source: "apple_music", apple_song: "555" }],
  });
  state.playing.elapsed = 12;
  r.radio.sync(state);
  await flush();
  await flush();
  assert.deepEqual(calls, [["setQueue", "555"], "play", ["seek", 12]]);
  assert.deepEqual(r.loads, []);
});

test("page load eagerly restores pre-authorized MusicKit and syncs apple-connect-btn", async t => {
  const calls = [];
  const r = viewReceiver(t, { timers: {
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true,
      addEventListener() {},
      authorize() { calls.push("unexpected prompt"); },
      setQueue({ song }) { calls.push(["setQueue", song]); },
      play() { calls.push("play"); },
      seekToTime(at) { calls.push(["seek", at]); },
      stop() {},
    }) },
  } });
  r.elements["apple-connect-btn"] = {
    hidden: true,
    textContent: "",
    setAttribute(k, v) { this[k] = v; },
  };
  const btn = r.elements["apple-connect-btn"];
  r.radio.setCapabilities({ apple_music: true });
  await flush();
  await flush();
  assert.equal(btn.hidden, false);
  assert.equal(btn["aria-pressed"], "true");
  assert.match(btn.textContent, /Apple Music (Connected|연결됨)/);
  const state = track("eager", {
    source: "youtube",
    video: "Y".repeat(11),
    alternatives: [{ source: "apple_music", apple_song: "777" }],
  });
  r.radio.sync(state);
  await flush();
  await flush();
  assert.deepEqual(calls, [["setQueue", "777"], "play", ["seek", 2]]);
  assert.deepEqual(r.loads, []);
});

test("connectAppleMusic mid-song hands off from primary YouTube to Apple Music at live offset", async t => {
  const calls = [];
  const r = viewReceiver(t, { timers: {
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: false,
      addEventListener() {},
      async authorize() { this.isAuthorized = true; calls.push("auth"); },
      setQueue({ song }) { calls.push(["setQueue", song]); },
      play() { calls.push("play"); },
      seekToTime(at) { calls.push(["seek", at]); },
      stop() {},
    }) },
  } });
  r.radio.setCapabilities({ apple_music: true });
  await flush();
  const state = track("mid-song", {
    source: "youtube",
    video: "Y".repeat(11),
    alternatives: [{ source: "apple_music", apple_song: "888" }],
  });
  r.radio.sync(state);
  await flush();
  await flush();
  assert.deepEqual(r.loads, [2]);
  r.advance(9);
  assert.equal(await r.radio.connectAppleMusic(), true);
  await flush();
  await flush();
  assert.ok(r.stops.length > 0);
  assert.deepEqual(calls, ["auth", ["setQueue", "888"], "play", ["seek", 11]]);
});

test("browser Apple resolution delegates to /on-air/apple-song with storefront cache key and exclude retry", async t => {
  const requests = [];
  const played = [];
  let activeResponse = true;
  let storefrontId = "kr";
  const r = viewReceiver(t, { timers: {
    fetch: async url => {
      requests.push(url);
      if (url === "/apple-token") {
        return { ok: true, json: async () => ({ token: "fixture" }) };
      }
      if (url.startsWith("/on-air/apple-song?")) {
        if (!activeResponse) {
          return { ok: true, json: async () => ({ apple_song: null, seconds: null, storefront: storefrontId, active: false }) };
        }
        if (url.includes("exclude=12345")) {
          return { ok: true, json: async () => ({ apple_song: "9001", seconds: 201, storefront: "kr", active: true }) };
        }
        if (url.includes("segment=sf-seg") && url.includes("storefront=kr")) {
          return { ok: true, json: async () => ({ apple_song: null, seconds: null, storefront: "kr", active: true }) };
        }
        if (url.includes("segment=sf-seg") && url.includes("storefront=us")) {
          return { ok: true, json: async () => ({ apple_song: "9002", seconds: 202, storefront: "us", active: true }) };
        }
        if (url.includes("segment=miss-seg")) {
          return { ok: true, json: async () => ({ apple_song: null, seconds: null, storefront: "kr", active: true }) };
        }
        return { ok: true, json: async () => ({ apple_song: "9004", seconds: 203, storefront: "kr", active: true }) };
      }
      return { ok: false, json: async () => ({}) };
    },
    MusicKit: { configure: async () => ({
      isAuthorized: true,
      get storefrontId() { return storefrontId; },
      addEventListener() {},
      authorize() {},
      async setQueue({ song }) {
        if (song === "12345") throw new Error("foreign storefront");
        played.push(song);
      },
      play() {},
      seekToTime() {},
      stop() {},
    }) },
  } });
  r.radio.setCapabilities({ apple_music: true, country: "kr" });
  await flush();
  await flush();

  // (a) Active resolution delegates to /on-air/apple-song with segment + storefront
  r.radio.sync(track("meta-seg", { source: "youtube", video: "Z".repeat(11), artist: "IU", title: "Palette", seconds: 200 }));
  await flush(); await flush(); await flush(); await flush();
  assert.deepEqual(played, ["9004"]);
  const firstResolve = requests.filter(u => u.startsWith("/on-air/apple-song?"));
  assert.equal(firstResolve.length, 1);
  assert.ok(firstResolve[0].includes("segment=meta-seg"));
  assert.ok(firstResolve[0].includes("storefront=kr"));

  // (a2) Same segment under a different storefront uses a distinct cache key
  r.radio.sync(track("sf-seg", { source: "youtube", video: "S".repeat(11), artist: "IU", title: "RegionOnly", seconds: 200 }));
  await flush(); await flush(); await flush(); await flush();
  assert.equal(requests.filter(u => u.includes("segment=sf-seg") && u.includes("storefront=kr")).length, 1);
  storefrontId = "us";
  r.radio.sync(track("sf-seg", { source: "youtube", video: "S".repeat(11), artist: "IU", title: "RegionOnly", seconds: 200 }));
  await flush(); await flush(); await flush(); await flush();
  assert.ok(requests.some(u => u.includes("segment=sf-seg") && u.includes("storefront=us")));
  assert.ok(played.includes("9002"));
  storefrontId = "kr";

  // (b) Server miss returns null and caches cleanly
  r.radio.sync(track("miss-seg", { source: "youtube", video: "W".repeat(11), artist: "IU", title: "LiveBad", seconds: 200 }));
  await flush(); await flush(); await flush(); await flush();
  assert.equal(requests.filter(u => u.includes("segment=miss-seg")).length, 1);

  // (c) Inactive response ({ active: false }) is NOT cached; retry hits server again
  activeResponse = false;
  r.radio.sync(track("inactive-seg", { source: "youtube", video: "V".repeat(11), artist: "IU", title: "Pending", seconds: 200 }));
  await flush(); await flush(); await flush(); await flush();
  assert.equal(requests.filter(u => u.includes("segment=inactive-seg")).length, 1);
  activeResponse = true;
  r.radio.sync(track("inactive-seg", { source: "youtube", video: "V".repeat(11), artist: "IU", title: "Pending", seconds: 200 }));
  await flush(); await flush(); await flush(); await flush();
  assert.equal(requests.filter(u => u.includes("segment=inactive-seg")).length, 2);

  // (d) Foreign storefront songId fails setQueue -> retries /on-air/apple-song with exclude=12345
  r.radio.sync(track("foreign-seg", { source: "apple_music", apple_song: "12345", isrc: "KRA382400001", seconds: 200 }));
  await flush(); await flush(); await flush(); await flush();
  assert.ok(played.includes("9001"));
  assert.ok(requests.some(u => u.startsWith("/on-air/apple-song?") && u.includes("exclude=12345") && u.includes("storefront=kr")));
});

test("browser Apple embed URL uses station country capability and propagates resolved seconds on exclude retry", async t => {
  const calls = [];
  const urls = [];
  const r = viewReceiver(t, { timers: {
    fetch: async url => {
      urls.push(url);
      if (url === "/apple-token") return { ok: true, json: async () => ({ token: "fixture" }) };
      if (url.startsWith("/on-air/apple-song?") && url.includes("exclude=7000")) {
        return { ok: true, json: async () => ({ apple_song: "7010", seconds: 178, storefront: "kr", active: true }) };
      }
      if (url.startsWith("/on-air/apple-song?") && url.includes("segment=real-end-seg")) {
        return { ok: true, json: async () => ({ apple_song: "7010", seconds: 178, storefront: "kr", active: true }) };
      }
      return { ok: true, json: async () => ({ apple_song: null, seconds: null, storefront: "kr", active: true }) };
    },
    MusicKit: { configure: async () => ({
      isAuthorized: true,
      storefrontId: "kr",
      addEventListener() {},
      authorize() {},
      async setQueue({ song }) {
        if (song === "7000") throw new Error("foreign storefront");
        calls.push(["setQueue", song]);
      },
      async play() { calls.push("play"); },
      async seekToTime() {},
      stop() {},
    }) },
  } });
  r.radio.setCapabilities({ apple_music: true, country: "jp" });
  await flush(); await flush();

  // YouTube MV is 188s, elapsed is 177.8s (within 0.5s of resolved Apple 178s real EOF).
  r.radio.sync(ordinary(10.2, {
    id: "real-end-seg", duration: 188, elapsed: 177.8,
    track: { source: "youtube", video: "E".repeat(11), artist: "ArtistE", title: "RealEnd", seconds: 188 },
  }));
  await flush(); await flush(); await flush(); await flush();
  assert.deepEqual(calls, []);

  // Foreign Apple song near resolved duration stops at natural end after exclude retry returns seconds: 178.
  r.radio.sync(ordinary(10.2, {
    id: "foreign-end-seg", duration: 188, elapsed: 177.8,
    track: { source: "apple_music", apple_song: "7000", seconds: 188 },
  }));
  await flush(); await flush(); await flush(); await flush();
  assert.deepEqual(calls, []);
  assert.ok(urls.some(u => u.includes("exclude=7000")));

  // Dynamic embed storefront URL follows caps.country when MusicKit is not initialized.
  const embedBox = { hidden: true, textContent: "", children: [], appendChild(el) { this.children.push(el); } };
  const embedWin = viewReceiver(t, { display: { "embed-stage": embedBox, "listening-status": {}, "np-title": {}, "np-kind": {}, "np-text": {} } });
  embedWin.radio.setCapabilities({ apple_music: false, country: "JP" });
  embedWin.radio.sync(track("embed-jp-seg", { source: "apple_music", apple_song: "1440857781" }));
  await flush();
  assert.equal(embedBox.children.length, 1);
  assert.equal(embedBox.children[0].src, "https://embed.music.apple.com/jp/song/1440857781?autoplay=1");
});

test("browser Apple resolution skips cleanly when fetch is unavailable", async t => {
  const r = viewReceiver(t, { timers: {
    fetch: undefined,
    MusicKit: { configure: async () => ({
      isAuthorized: true,
      storefrontId: "kr",
      addEventListener() {},
      authorize() {},
      async setQueue() {},
      play() {},
      seekToTime() {},
      stop() {},
    }) },
  } });
  r.radio.setCapabilities({ apple_music: true, country: "kr" });
  await flush(); await flush();
  r.radio.sync(track("no-fetch-seg", { source: "youtube", video: "Q".repeat(11), artist: "A", title: "B", seconds: 180 }));
  await flush(); await flush();
  assert.equal(r.radio.isTuned(), true);
});

test("an Apple Music song that reached its end is not started again", async t => {
  const calls = [];
  const listeners = {};
  const kit = {
    isAuthorized: true,
    isPlaying: true,
    playbackState: 2,
    currentPlaybackDuration: 200,
    addEventListener(name, fn) { listeners[name] = fn; },
    authorize() {},
    async setQueue({ song }) { calls.push(["setQueue", song]); },
    async play() { calls.push("play"); },
    async seekToTime(s) { calls.push(["seek", s]); },
    stop() { calls.push("stop"); },
  };
  const r = viewReceiver(t, { timers: {
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => kit },
  } });
  r.radio.setCapabilities({ apple_music: true });
  await flush(); await flush();

  // (a) Entering near end (199.6s / 200s) marks mkNaturalEndSeq and does not start or restart on visible.
  const nearEnd = ordinary(0.4, { id: "am-end-1", duration: 200, elapsed: 199.6, track: { source: "apple_music", apple_song: "601", seconds: 200 } });
  r.radio.sync(nearEnd);
  await flush(); await flush();
  assert.deepEqual(calls.filter(c => c === "play"), []);
  r.radio.onVisible();
  r.radio.sync(ordinary(0.3, { id: "am-end-1", duration: 200, elapsed: 199.7, track: { source: "apple_music", apple_song: "601", seconds: 200 } }));
  await flush(); await flush();
  assert.deepEqual(calls.filter(c => c === "play"), []);

  // (b) Natural end via playbackStateDidChange (state 10) keeps onVisible() from restarting.
  r.radio.sync(ordinary(100, { id: "am-end-2", duration: 200, elapsed: 100, track: { source: "apple_music", apple_song: "602", seconds: 200 } }));
  await flush(); await flush(); await flush();
  assert.equal(calls.filter(c => c === "play").length, 1);
  kit.playbackState = 10;
  kit.isPlaying = false;
  listeners.playbackStateDidChange();
  r.radio.onVisible();
  r.radio.sync(ordinary(99, { id: "am-end-2", duration: 200, elapsed: 101, track: { source: "apple_music", apple_song: "602", seconds: 200 } }));
  await flush(); await flush();
  assert.equal(calls.filter(c => c === "play").length, 1);
});

// One browser with several tabs. Apple's own player, as its script does it,
// pauses every other tab when one of them starts playing or only loads it.
function appleBrowser(t) {
  const tabs = [], queue = [], asks = [];
  let holder = null;
  function grant() {
    if (holder || !queue.length) return;
    const next = holder = queue.shift();
    Promise.resolve(next.run({})).then(() => {
      if (holder !== next) return;
      holder = null;
      next.done();
      grant();
    });
  }
  const shared = {
    request(name, options, run) {
      return new Promise((done, fail) => {
        const ask = { run, done, fail };
        asks.push(options);
        if (options.steal && holder) {
          const robbed = holder;
          holder = null;
          robbed.fail(new Error("AbortError"));
        }
        if (options.ifAvailable && (holder || queue.length)) return Promise.resolve(run(null)).then(done);
        if (options.steal) queue.unshift(ask);
        else queue.push(ask);
        queueMicrotask(grant);
      });
    },
  };
  function displace(own) {
    for (const tab of tabs) {
      if (tab === own || !tab.primary) continue;
      tab.primary = false;
      tab.tell("primaryPlayerDidChange");
      if (tab.kit.playbackState !== 2) continue;
      tab.kit.playbackState = 3;
      tab.kit.isPlaying = false;
      tab.tell("playbackStateDidChange");
    }
  }
  return {
    asks,
    async open({ preferred, tune = true, locks = shared, card, lookup = {} } = {}) {
      const heard = {}, calls = [], urls = [];
      const tab = { calls, urls, primary: true, tell: name => heard[name]?.(), kit: {
        isAuthorized: true, isPlaying: false, playbackState: 0,
        addEventListener(name, fn) { heard[name] = fn; },
        authorize() {},
        async setQueue({ song }) { calls.push(song); },
        async play() {
          tab.primary = true;
          this.playbackState = 2;
          this.isPlaying = true;
          displace(tab);
        },
        async seekToTime(at) { calls.push(at); },
        stop() { this.playbackState = 4; this.isPlaying = false; },
      } };
      const r = viewReceiver(t, { tune, timers: {
        navigator: { locks }, SpotifyCard: card,
        ...(preferred && { localStorage: { getItem: key => key === "masc.radio.player.v1" ? preferred : null, setItem() {} } }),
        fetch: async url => {
          urls.push(String(url));
          const answer = String(url).startsWith("/on-air/apple-song?") ? lookup : {};
          return { ok: true, json: async () => ({ token: "fixture", ...answer }) };
        },
        MusicKit: { configure: async () => tab.kit },
      } });
      Object.assign(tab, r, { playing: () => tab.kit.isPlaying, watch: r.playing });
      tabs.push(tab);
      displace(tab);
      r.radio.setCapabilities({ apple_music: true });
      await flush(); await flush();
      return tab;
    },
  };
}

const appleSongAt = (elapsed, details = {
  source: "youtube", video: "X".repeat(11), alternatives: [{ source: "apple_music", apple_song: "111" }],
}) => {
  const data = track("one-tab", details);
  Object.assign(data.playing, { elapsed, duration: 180, remaining: 180 - elapsed });
  data.channel = { id: "main" };
  return data;
};

const settle = async () => { for (let i = 0; i < 6; i++) await flush(); };

test("only opening the radio in another tab does not silence the song in this one", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open();
  first.radio.sync(appleSongAt(40));
  await settle();
  assert.equal(first.playing(), true);
  first.advance(10);
  const second = await browser.open({ tune: false });
  await settle();
  assert.equal(first.playing(), true);
  assert.deepEqual(first.calls, ["111", 40, "111", 50]);
  assert.deepEqual(second.calls, []);
});

test("the tab the listener tuned last has Apple Music and closing it gives the song back", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open();
  first.radio.sync(appleSongAt(40));
  await settle();
  const second = await browser.open();
  second.radio.sync(appleSongAt(45));
  await settle();
  assert.equal(second.playing(), true);
  assert.equal(first.playing(), false);
  // The matching video is on screen here, so this tab is not silent either.
  assert.equal(first.radio.listeningState().source, "youtube");
  const calls = first.calls.length;
  first.radio.sync(appleSongAt(46));
  await settle();
  assert.equal(first.calls.length, calls, "it must not take the player back");
  assert.equal(second.playing(), true);
  first.advance(20);
  second.radio.toggleTune();
  await settle();
  assert.equal(first.playing(), true);
  assert.equal(first.radio.listeningState().source, "apple_music");
});

test("a tab that chose Apple Music says that another tab has it and can take it back", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open({ preferred: "apple_music" });
  first.radio.sync(appleSongAt(40));
  await settle();
  const second = await browser.open({ preferred: "apple_music" });
  second.radio.sync(appleSongAt(45));
  await settle();
  assert.equal(first.playing(), false);
  assert.equal(first.radio.appleStopped(), "elsewhere");
  assert.equal(first.elements.hear.hidden, false);
  browser.asks.length = 0;
  first.radio.unmuteNow();
  await settle();
  assert.equal(first.playing(), true);
  // One press asks once. The tab that lost the player only waits.
  assert.deepEqual(browser.asks.map(o => Object.keys(o).join()), ["steal", ""]);
  assert.equal(first.radio.appleStopped(), null);
  assert.equal(first.elements.hear.hidden, true);
  assert.equal(second.radio.appleStopped(), "elsewhere");
});

const onlyApple = at => appleSongAt(at, { source: "apple_music", apple_song: "111" });

test("a song that only Apple Music has waits for its tab without starting over and over", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open();
  first.radio.sync(onlyApple(40));
  await settle();
  const second = await browser.open();
  second.radio.sync(onlyApple(45));
  await settle();
  const calls = first.calls.length;
  await settle();
  assert.equal(first.calls.length, calls);
  assert.equal(second.playing(), true);
  assert.equal(first.radio.appleStopped(), "elsewhere");
  second.radio.toggleTune();
  await settle();
  assert.equal(first.playing(), true);
});

test("without locks two tabs do not take Apple Music from each other forever", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open({ locks: null });
  first.radio.sync(appleSongAt(40));
  await settle();
  const second = await browser.open({ locks: null });
  second.radio.sync(appleSongAt(45));
  await settle();
  assert.equal(second.playing(), true);
  assert.equal(first.radio.appleStopped(), "paused");
  assert.equal(first.elements.hear.hidden, false);
});

test("a listener who prefers YouTube keeps a song that only Apple Music has", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open({ preferred: "youtube" });
  first.radio.sync(onlyApple(40));
  await settle();
  assert.equal(first.playing(), true);
  await browser.open({ tune: false });
  await settle();
  assert.equal(first.playing(), true);
});

test("a listener who chose YouTube hears the song on Apple Music while nobody can see the video", async t => {
  const tab = await appleBrowser(t).open({ preferred: "youtube" });
  tab.radio.sync(appleSongAt(40));
  await settle();
  tab.watch(40);
  assert.deepEqual(tab.loads, [40]);
  assert.deepEqual(tab.calls, []);
  tab.advance(5);
  tab.hide();
  await settle();
  assert.ok(tab.stops.length);
  assert.deepEqual(tab.calls, ["111", 45]);
  assert.equal(tab.playing(), true);
  // Apple Music finishes the song, and the next one is a video again.
  tab.show();
  tab.advance(5);
  tab.radio.sync(appleSongAt(50));
  await settle();
  assert.deepEqual(tab.loads, [40]);
  assert.equal(tab.playing(), true);
  const next = appleSongAt(2);
  next.playing.id = "next";
  tab.radio.sync(next);
  await settle();
  assert.deepEqual(tab.loads, [40, 2]);
  assert.equal(tab.playing(), false);
});

test("a covered YouTube listener hears a song whose Apple number only the station can find", async t => {
  const tab = await appleBrowser(t).open({ preferred: "youtube", lookup: { apple_song: "777", seconds: 180 } });
  const looked = () => tab.urls.filter(url => url.startsWith("/on-air/apple-song?")).length;
  tab.radio.sync(appleSongAt(40, onScreenSong()));
  await settle();
  assert.equal(looked(), 0);
  tab.hide();
  await settle();
  assert.equal(looked(), 1);
  assert.deepEqual(tab.calls, ["777", 40]);
  assert.equal(tab.playing(), true);
});

test("a tab that never pressed for Apple Music waits for the one that did", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open();
  first.radio.sync(onlyApple(40));
  await settle();
  const second = await browser.open({ preferred: "youtube" });
  second.radio.sync(onlyApple(45));
  await settle();
  assert.equal(first.playing(), true);
  assert.equal(second.radio.appleStopped(), "elsewhere");
  first.radio.toggleTune();
  await settle();
  assert.equal(second.playing(), true);
  assert.equal(second.radio.appleStopped(), null);
});

test("a tab that changes to YouTube hands Apple Music to the tab that waits", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open();
  first.radio.sync(appleSongAt(40));
  await settle();
  const second = await browser.open({ preferred: "youtube" });
  second.radio.sync(onlyApple(45));
  await settle();
  assert.equal(second.radio.appleStopped(), "elsewhere");
  first.listening.select("youtube");
  await settle();
  assert.equal(first.radio.listeningState().source, "youtube");
  assert.equal(second.playing(), true);
});

test("a tab without Apple Music's turn does not look a song up there", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open();
  const second = await browser.open();
  const looked = tab => tab.urls.filter(url => url.startsWith("/on-air/apple-song")).length;
  for (const tab of [first, second]) tab.radio.sync(appleSongAt(40, onScreenSong()));
  await settle();
  assert.equal(looked(first), 0);
  assert.equal(looked(second), 1);
});

test("a tab tuned earlier does not take the next song from the tab tuned last", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open();
  const second = await browser.open();
  second.radio.sync(appleSongAt(40));
  await settle();
  first.radio.sync(appleSongAt(41));
  await settle();
  assert.equal(second.playing(), true);
  assert.equal(first.radio.listeningState().source, "youtube");
});

test("another tab that opens while a song is still starting does not leave it silent", async t => {
  const browser = appleBrowser(t);
  const first = await browser.open();
  const seek = first.kit.seekToTime;
  let arrive;
  first.kit.seekToTime = at => new Promise(resolve => {
    first.kit.seekToTime = seek;
    first.calls.push(at);
    arrive = resolve;
  });
  first.radio.sync(appleSongAt(40));
  await settle();
  await browser.open({ tune: false });
  assert.equal(first.playing(), false);
  arrive();
  await settle();
  assert.equal(first.playing(), true);
  assert.deepEqual(first.calls, ["111", 40, "111", 40]);
});

test("a browser that refuses locks still plays Apple Music", async t => {
  const tab = await appleBrowser(t).open({ locks: { request: async () => { throw new Error("SecurityError"); } } });
  tab.radio.sync(appleSongAt(40));
  await settle();
  assert.equal(tab.playing(), true);
});

test("Apple Music that breaks in the middle of a song hands over to the video", async t => {
  const tab = await appleBrowser(t).open();
  tab.radio.sync(appleSongAt(40));
  await settle();
  tab.tell("mediaPlaybackError");
  await settle();
  assert.equal(tab.playing(), false);
  assert.equal(tab.radio.listeningState().source, "youtube");
});

test("a pause from the keyboard shows the button and a resume hides it", async t => {
  const tab = await appleBrowser(t).open();
  tab.radio.sync(appleSongAt(40));
  await settle();
  Object.assign(tab.kit, { playbackState: 3, isPlaying: false });
  tab.tell("playbackStateDidChange");
  assert.equal(tab.radio.appleStopped(), "paused");
  assert.equal(tab.elements.hear.hidden, false);
  tab.tell("primaryPlayerDidChange");
  Object.assign(tab.kit, { playbackState: 2, isPlaying: true });
  tab.tell("playbackStateDidChange");
  assert.equal(tab.radio.appleStopped(), null);
  assert.equal(tab.elements.hear.hidden, true);
  // A second pause is the listener's own, whatever other tabs did before it.
  Object.assign(tab.kit, { playbackState: 3, isPlaying: false });
  tab.tell("playbackStateDidChange");
  assert.equal(tab.radio.appleStopped(), "paused");
});

test("a reopened browser that waits for a press shows the button instead of a silent card", async t => {
  const tab = await appleBrowser(t).open();
  tab.kit.play = async () => { throw Object.assign(new Error("press first"), { errorCode: "USER_INTERACTION_REQUIRED" }); };
  tab.radio.sync(appleSongAt(40));
  await settle();
  assert.equal(tab.radio.appleStopped(), "paused");
  assert.equal(tab.elements.hear.hidden, false);
  assert.equal(tab.embed.children.length, 0);
});

test("coming back to the tab tries a failed Apple Music song again", async t => {
  let attempts = 0;
  const r = viewReceiver(t, { timers: {
    fetch: async () => ({ ok: true, json: async () => ({ token: "fixture" }) }),
    MusicKit: { configure: async () => ({
      isAuthorized: true,
      isPlaying: false,
      addEventListener() {},
      authorize() {},
      async setQueue() {
        attempts += 1;
        if (attempts === 1) throw new Error("transient failure");
      },
      async play() {},
      async seekToTime() {},
      stop() {},
    }) },
  } });
  r.radio.setCapabilities({ apple_music: true });
  await flush(); await flush();

  const seg = ordinary(150, { id: "am-fail-1", duration: 200, elapsed: 50, track: { source: "apple_music", apple_song: "603", seconds: 200 } });
  r.radio.sync(seg);
  await flush(); await flush(); await flush();
  assert.equal(attempts, 1);

  r.radio.onVisible();
  r.radio.sync(ordinary(148, { id: "am-fail-1", duration: 200, elapsed: 52, track: { source: "apple_music", apple_song: "603", seconds: 200 } }));
  await flush(); await flush(); await flush();
  assert.equal(attempts, 2);
});

const onBoth = (id, elapsed, appleSong, seconds = 180) => {
  const data = track(id, {
    source: "spotify", spotify_id: id.repeat(22), seconds: 180,
    alternatives: [{ source: "apple_music", apple_song: appleSong, seconds }],
  });
  Object.assign(data.playing, { elapsed, duration: 180, remaining: 180 - elapsed });
  data.channel = { id: "main" };
  return data;
};

test("a song that starts behind other windows plays on Apple Music, and Spotify is back with the next one", async t => {
  const { card, report } = spotifyCards();
  const tab = await appleBrowser(t).open({ preferred: "spotify", card });
  const cards = () => tab.spotifyFrame.children.map(frame => frame.src.match(/track\/(\w)/)[1]);
  tab.radio.sync(onBoth("A", 10, "111"));
  await settle();
  report({ position: 10000 });
  // A card that already sounds keeps the song when another window covers it.
  tab.hide();
  tab.advance(10);
  tab.radio.sync(onBoth("A", 20, "111"));
  await settle();
  assert.deepEqual(cards(), ["A"]);
  assert.deepEqual(tab.calls, []);
  // The browser would hold back the sound of the next song's card.
  tab.radio.sync(onBoth("B", 5, "222"));
  await settle();
  assert.deepEqual(cards(), []);
  assert.deepEqual(tab.calls, ["222", 5]);
  assert.equal(tab.playing(), true);
  // The song stays where it sounds after the page shows again.
  tab.show();
  tab.advance(10);
  tab.radio.sync(onBoth("B", 15, "222"));
  await settle();
  assert.deepEqual(cards(), []);
  assert.deepEqual(tab.calls, ["222", 5]);
  assert.equal(tab.playing(), true);
  tab.radio.sync(onBoth("C", 2, "333"));
  await settle();
  assert.deepEqual(cards(), ["C"]);
  assert.equal(tab.playing(), false);
});

test("a mute does not take the song back from the player that took it behind other windows", async t => {
  const { card } = spotifyCards();
  const tab = await appleBrowser(t).open({ preferred: "spotify", card });
  tab.radio.sync(onBoth("A", 10, "111"));
  await settle();
  tab.hide();
  tab.radio.sync(onBoth("B", 5, "222"));
  await settle();
  assert.deepEqual(tab.calls, ["222", 5]);
  tab.show();
  tab.advance(5);
  tab.radio.sync(onBoth("B", 10, "222"));
  await settle();
  tab.radio.toggleMute();
  tab.advance(5);
  tab.radio.sync(onBoth("B", 15, "222"));
  await settle();
  tab.radio.toggleMute();
  await settle();
  assert.equal(tab.spotifyFrame.children.length, 0);
  assert.equal(tab.playing(), true);
  // The listener's own choice still moves the song at once.
  tab.listening.select("spotify");
  await settle();
  assert.equal(tab.spotifyFrame.children.length, 1);
  assert.equal(tab.playing(), false);
});

test("a covered Spotify listener hears a song whose Apple number only the station can find", async t => {
  const { card } = spotifyCards();
  const tab = await appleBrowser(t).open({ preferred: "spotify", card, lookup: { apple_song: "777", seconds: 180 } });
  const looked = () => tab.urls.filter(url => url.startsWith("/on-air/apple-song?")).length;
  const onSpotify = (id, elapsed) => {
    const data = onBoth(id, elapsed);
    data.playing.track.alternatives = [];
    return data;
  };
  tab.radio.sync(onSpotify("A", 10));
  await settle();
  assert.equal(looked(), 0);
  tab.hide();
  tab.radio.sync(onSpotify("B", 5));
  await settle();
  assert.equal(looked(), 1);
  assert.deepEqual(tab.calls, ["777", 5]);
  assert.equal(tab.spotifyFrame.children.length, 0);
});

test("a Spotify card covered before its first sound gives the song to Apple Music", async t => {
  const { card } = spotifyCards();
  const tab = await appleBrowser(t).open({ preferred: "spotify", card });
  tab.radio.sync(onBoth("A", 10, "111"));
  await settle();
  assert.equal(tab.spotifyFrame.children.length, 1);
  tab.hide();
  tab.advance(5);
  tab.radio.sync(onBoth("A", 15, "111"));
  await settle();
  assert.equal(tab.spotifyFrame.children.length, 0);
  assert.deepEqual(tab.calls, ["111", 15]);
});

test("a shorter Spotify recording that ended behind other windows does not start a longer one's last seconds", async t => {
  const { card, report } = spotifyCards();
  const tab = await appleBrowser(t).open({ preferred: "spotify", card });
  tab.radio.sync(onBoth("A", 10, "111", 200));
  await settle();
  report({ position: 10000, duration: 165000 });
  tab.hide();
  tab.advance(156);
  report({ position: 165000, duration: 165000, isPaused: true });
  tab.radio.sync(onBoth("A", 166, "111", 200));
  await settle();
  assert.deepEqual(tab.calls, []);
});

test("without Apple Music a covered Spotify song waits for the page instead of becoming a station song", async t => {
  const r = viewReceiver(t);
  r.listening.select("spotify");
  r.hide();
  r.radio.sync(withPromos(78, { track: { spotify_id: "A".repeat(22) } }));
  await flush();
  assert.equal(r.spotifyFrame.children.length, 1);
  assert.deepEqual(r.audio.plays, []);
});
