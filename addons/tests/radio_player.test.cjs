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

function receiver() {
  let now = 0;
  const audio = media();
  const video = media();
  const elements = { "direct-audio": audio, "vault-video": video };
  const decodes = [];
  const starts = [];
  const browser = {
    document: { getElementById: id => elements[id] || null },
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
  browser.window = browser;
  player.runInNewContext(browser);
  const radio = browser.RadioPlayer;
  radio.toggleTune();
  return { radio, audio, video, decodes, starts, advance(seconds) { now += seconds; } };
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
