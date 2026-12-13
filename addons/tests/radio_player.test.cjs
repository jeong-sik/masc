// Drive the public receiver against deferred browser events, without real playback.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

const player = new vm.Script(fs.readFileSync(require.resolve("../radio/site/player.js"), "utf8"));
const flush = () => new Promise(resolve => setImmediate(resolve));

function media() {
  return {
    readyState: 1, duration: 180, currentTime: 0, plays: [],
    play() { this.plays.push(this.currentTime); return Promise.resolve(); },
    pause() {}, load() { this.currentTime = 0; }, removeAttribute() {},
    addEventListener(event, fn) { this[event] = fn; },
    removeEventListener(event) { delete this[event]; },
  };
}

function mount() {
  return {
    children: [], hidden: true,
    set textContent(value) { if (!value) this.children = []; },
    appendChild(child) { this.children.push(child); },
  };
}

function receiver(overrides = {}) {
  let now = 0;
  const audio = media();
  const video = media();
  const embed = mount();
  const elements = {
    "direct-audio": audio, "vault-video": video, "embed-stage": embed,
    "spotify-stage": mount(), "spotify-player": mount(),
  };
  const decodes = [];
  const starts = [];
  const browser = {
    document: { getElementById: id => elements[id] || null, createElement: mount },
    performance: { now: () => now * 1000 },
    AbortController, URL, setTimeout, clearTimeout,
    requestAnimationFrame() {}, addEventListener() {},
    fetch: async () => ({ ok: true, arrayBuffer: async () => new ArrayBuffer(1) }),
    AudioContext: class {
      get state() { return "running"; }
      get currentTime() { return now; }
      createGain() { return { gain: { setValueAtTime() {} }, connect() {} }; }
      createAnalyser() { return { connect() {} }; }
      decodeAudioData(buf, resolve) { decodes.push(resolve); }
      createBufferSource() {
        const rates = [];
        return {
          playbackRate: { setValueAtTime(rate, at) { rates.push([rate, at]); } },
          start(at, offset) { starts.push({ offset, rates }); },
          stop() {}, connect() {}, disconnect() {},
        };
      }
    },
  };
  Object.assign(browser, overrides);
  browser.window = browser;
  player.runInNewContext(browser);
  const radio = browser.RadioPlayer;
  radio.toggleTune();
  return { radio, audio, video, embed, decodes, starts, advance(seconds) { now += seconds; } };
}

function speech(duration) {
  const samples = new Float32Array(duration * 1000).fill(0.2, 1000, duration * 1000 - 900);
  return { duration, sampleRate: 1000, getChannelData: () => samples };
}

const voice = (duration, elapsed) => ({
  id: "intro", kind: "voice", duration, elapsed, audio_url: "/voice/voice_sample01.mp3",
});
const song = elapsed => ({
  id: "song", kind: "track", elapsed, track: { audio_url: "/track/local:sample01" },
});
const stage = elapsed => ({
  id: "screen", elapsed, visual_kind: "video", visual_url: "/media/" + "a".repeat(64),
});

test("a visual-only stage retires a pending voice decode but keeps the video", async () => {
  const { radio, decodes, starts, video } = receiver();
  radio.sync({ state: "live", playing: voice(16, 0) });
  await flush();
  radio.sync({ state: "live", playing: null, stage: stage(5) });
  decodes.shift()(speech(16));
  await flush();
  assert.deepEqual(starts, []);
  assert.deepEqual(video.plays, [5]);
  assert.equal(video.muted, false);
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

test("catch up from the first syllable only when the spoken tail still fits", async () => {
  for (const duration of [8, 16]) {
    const { radio, starts, decodes, advance } = receiver();
    radio.sync({ state: "live", playing: song(20) });
    radio.sync({ state: "live", playing: voice(duration, 2) });
    await flush();
    advance(0.6);
    decodes.shift()(speech(duration));
    await flush();
    const [{ offset, rates }] = starts;
    const rate = rates[0]?.[0] || 1;
    assert.ok(offset + (duration - 2.6) * rate >= duration - 0.9);
    if (duration === 16) assert.ok(offset <= 1, "preserve a recoverable intro");
    else assert.equal(offset, 2.6, "stay live when a rewind would lose speech");
  }
});

const track = (id, details) => ({
  state: "live", playing: { id, kind: "track", elapsed: 2, duration: 120, track: details },
});
const spotify = id => track(id, { spotify_id: id.repeat(22) });
const apple = id => track(id, { apple_song: id });

function spotifySetup() {
  const events = [];
  let ready;
  const start = receiver({
    SpotifyIframeApi: {
      createController(el, { uri }, done) {
        ready = () => done({
          loadUri(next) { uri = next; },
          seek(position) { events.push(["seek", position]); },
          play() { events.push(["play", uri]); },
          pause() { events.push(["pause"]); },
        });
      },
    },
  });
  return { ...start, events, connect() { ready(); } };
}

test("Spotify initialization belongs to the latest song, including time spent loading", async () => {
  const { radio, advance, events, connect } = spotifySetup();
  radio.sync(spotify("A"));
  await flush();
  radio.sync(spotify("B"));
  await flush();
  advance(3);
  connect();
  await flush();
  radio.sync(spotify("B"));
  assert.deepEqual(events.slice(-2), [["seek", 5], ["play", "spotify:track:" + "B".repeat(22)]]);
  assert.equal(events.filter(([action]) => action === "play").length, 1);
});

test("Spotify cannot start while silent and resumes the live song once", async () => {
  const { radio, events, connect } = spotifySetup();
  radio.sync(spotify("A"));
  await flush();
  radio.setVolume(0);
  connect();
  await flush();
  assert.equal(events.some(([action]) => action === "play"), false);
  radio.sync(spotify("B"));
  await flush();
  radio.setVolume(30);
  radio.setVolume(40);
  await flush();
  assert.deepEqual(events.filter(([action]) => action === "play"),
    [["play", "spotify:track:" + "B".repeat(22)]]);
  radio.setVolume(0);
  assert.deepEqual(events.at(-1), ["pause"]);
});

test("zero volume removes autoplay embeds and keeps them off across a change", () => {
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
  assert.equal(embed.children.length, 1);
  assert.match(embed.children[0].src, /soundcloud/);
});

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
