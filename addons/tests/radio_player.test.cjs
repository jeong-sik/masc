// Drive the public receiver against deferred browser events, without real playback.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const { webcrypto } = require("node:crypto");

// In the order of the page.
const scripts = [
  "listening", "mixer", "provider_apis", "voice_files", "station_audio", "level_meter", "embeds", "spotify",
  "apple_music", "apple_player", "youtube_frame", "youtube_player", "mini", "player",
].map(name =>
  new vm.Script(fs.readFileSync(require.resolve(`../radio/site/${name}.js`), "utf8")));
const flush = () => new Promise(resolve => setImmediate(resolve));

function media() {
  return {
    HAVE_FUTURE_DATA: 3, readyState: 1, duration: 180, currentTime: 0, plays: [],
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

function receiver(overrides = {}, options = {}) {
  const { onDecode = () => {} } = options;
  let now = 0;
  let context;
  const audio = media();
  const video = media();
  const embed = mount();
  let sample = 0;
  let frame;
  let lit = 0;
  const led = {
    clearRect() { lit = 0; },
    fillRect() { if (this.fillStyle !== "#1c212c") lit += 1; },
  };
  const elements = {
    "vu-meter": { getContext: () => led, width: 240, height: 20 },
    "vu-db": {}, "vu-mode": {},
    hear: mount(), "direct-audio": audio, "vault-video": video, "embed-stage": embed,
    "spotify-sync-btn": mount(), "spotify-stage": mount(), "spotify-player": mount(), "yt-player": mount(),
    ...options.display,
  };
  const decodes = [];
  const starts = [];
  const signals = [];
  const browser = {
    document: {
      getElementById: id => elements[id] || null, createElement: mount,
      wasDiscarded: options.discarded, visibilityState: options.visibility,
      ...options.document,
    },
    performance: { now: () => now * 1000 },
    AbortController, URL, clearTimeout,
    // A song still loading when its test ends must not hold the run open until
    // the player gives up on it.
    setTimeout: (fn, ms) => setTimeout(fn, ms).unref(),
    setInterval() { return 0; }, clearInterval() {},
    requestAnimationFrame(fn) { frame = fn; return 1; }, addEventListener() {},
    fetch: async () => ({ ok: true, arrayBuffer: async () => new ArrayBuffer(1) }),
    AudioContext: class {
      constructor() { context = this; }
      state = "running";
      currentTime = now;
      createGain() {
        return {
          gain: {
            events: [], cancelScheduledValues() { this.events = []; },
            setValueAtTime(v, t) { this.value = v; this.events.push([v, t]); },
            setTargetAtTime(v) { this.value = v; },
            linearRampToValueAtTime(v, t) { this.events.push([v, t]); },
          },
          connect(node) { this.to = node; },
        };
      }
      createAnalyser() { return { connect() {}, getFloatTimeDomainData(data) { data.fill(sample); } }; }
      createMediaElementSource() { return { connect(node) { audio.to = node; }, disconnect() { audio.to = null; } }; }
      decodeAudioData(buf, resolve) { decodes.push(resolve); onDecode(buf); }
      createOscillator() {
        return {
          frequency: {}, connect(node) { this.to = node; },
          start(at) { this.at = at; signals.push(this); },
          stop(at) { this.until = at; }, disconnect() { this.disconnected = true; },
        };
      }
      createBufferSource() {
        const rates = [];
        return {
          playbackRate: { setValueAtTime(rate, at) { rates.push([rate, at]); } },
          start(at, offset) { starts.push({ offset, rates, source: this }); this.at = at; },
          stop(at) { this.until = at; this.stopped = at == null; }, connect(node) { this.to = node; }, disconnect() { this.disconnected = true; },
        };
      }
    },
  };
  Object.assign(browser, overrides);
  browser.window = browser;
  for (const script of scripts) script.runInNewContext(browser);
  const radio = browser.RadioPlayer;
  if (options.tune !== false) radio.toggleTune();
  function readMeter(value) {
    sample = value;
    frame();
    return { value: elements["vu-db"].textContent, mode: elements["vu-mode"].textContent, lit };
  }
  return { browser, radio, context, signals, mixer: browser.RadioMixer, elements, listening: browser.RadioListening, audio, video, embed, decodes, starts, readMeter, spotifyFrame: elements["spotify-player"],
    signal() { frame(); return elements["vu-mode"].textContent; },
    advance(seconds) {
      now += seconds;
      if (context?.state === "running") context.currentTime += seconds;
    } };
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

test("a fader changes the live speaker without restarting or unmuting the master", async () => {
  for (const [attributes, name] of [[{}, "host"], [{ is_panel: true }, "panel"],
    [{ kind: "spot" }, "station"], [{ is_newsroom: true }, "station"], [{ kind: "spot", music_after: 5 }, "music"]]) {
    const { radio, mixer, audio, starts, decodes } = receiver();
    radio.sync({ state: "live", playing: { ...voice(16, 0), ...attributes } });
    await flush();
    mixer.setLevel(name, 36);
    decodes.shift()(speech(16));
    await flush();
    const input = starts[0].source.to;
    assert.equal(input, mixer.input(name));
    assert.equal(audio.to, mixer.input("music"));
    assert.equal(input.gain.value, 0.36);
    const master = name === "host" ? input.to.to : input.to;
    assert.equal(master.gain.value, 0.85);
    radio.toggleMute();
    mixer.toggleMute(name);
    assert.equal(input.gain.value, 0);
    mixer.setLevel(name, 68);
    assert.equal(input.gain.value, 0);
    mixer.toggleMute(name);
    assert.equal(input.gain.value, 0.68);
    assert.equal(master.gain.value, 0);
    mixer.reset();
    assert.equal(master.gain.value, 0);
    assert.equal(input.gain.value, 1);
    assert.equal(starts.length, 1);
  }
});

function conversation(overlap = true) {
  const playing = voice(16, 0);
  if (overlap) playing.backchannel = {
    speaker: "Guest", text: "아하.", at_ms: 2800, duration: 0.6, audio_url: "/voice/guest_back01.mp3",
  };
  return { state: "live", channel: { id: "main" }, playing };
}

function conversationReceiver(options = {}) {
  let timer, active = true;
  const checks = [];
  const downloads = [];
  const r = receiver({
    atob,
    setTimeout(callback, ms) {
      if (ms <= 2800) { timer = { callback, ms }; return timer; }
      return setTimeout(callback, ms);
    },
    clearTimeout(handle) {
      if (handle === timer) timer = null;
      else clearTimeout(handle);
    },
    fetch: async url => {
      if (url.startsWith("/on-air")) {
        checks.push(url);
        return { ok: true, json: async () => options.check?.(checks.length) || conversation(active) };
      }
      downloads.push(url);
      return { ok: true, arrayBuffer: async () => new ArrayBuffer(1) };
    },
  }, options);
  return { ...r, downloads, checks, pending: () => timer?.ms, async reachCue(valid = true) {
    active = valid;
    const { callback, ms } = timer;
    timer = null;
    r.advance(ms / 1000);
    callback();
    await flush();
  } };
}

test("an early server clock retries at opening, accepts inline audio once and respects withdrawal", async () => {
  for (const action of ["open", "withdraw", "stale", "late"]) {
    const early = conversation();
    early.now = 12.799;
    early.playing.started_at = 10;
    early.playing.backchannel = { at_ms: 2800, duration: 0.6 };
    const live = conversation();
    live.playing.backchannel.audio_base64 = "AQI=";
    const r = conversationReceiver({ check: n => n === 1 || action === "stale" ? early : live });
    r.radio.sync(early);
    await flush();
    r.decodes.shift()(speech(16));
    await flush();
    await r.reachCue();
    assert.ok(r.pending() >= 1 && r.pending() <= 2);
    if (action === "withdraw") r.radio.sync(conversation(false));
    else {
      if (action === "late") r.advance(1);
      await r.reachCue();
    }
    assert.equal(r.pending(), undefined);
    assert.deepEqual(r.downloads, [voice(16, 0).audio_url]);
    assert.equal(r.checks.length, ["withdraw", "late"].includes(action) ? 1 : 2);
    assert.equal(r.decodes.length, action === "open" ? 1 : 0);
    if (action === "open") {
      assert.equal(new URL(r.checks[1], "https://radio.example").searchParams.get("cue"), "intro");
      r.decodes.shift()(speech(0.6));
      await flush();
      assert.equal(r.starts.length, 2);
    }
  }
});

test("a restored tab needs a fresh snapshot to re-arm a guest while the host continues", async () => {
  const r = conversationReceiver();
  const original = station(10, conversation().playing);
  r.radio.sync(original);
  await flush();
  r.decodes.shift()(speech(16));
  await flush();
  r.radio.onVisible();
  r.radio.sync(original);
  assert.equal(r.pending(), undefined);
  r.radio.sync(station(10, conversation().playing));
  await r.reachCue();
  r.decodes.shift()(speech(0.6));
  await flush();
  assert.equal(r.starts.length, 2);
  r.advance(0.2);
  r.radio.onVisible();
  r.radio.sync(station(13, { ...conversation().playing, elapsed: 3 }));
  assert.equal(r.pending(), undefined);
});

test("after fresh standby a returning listener hears the opening and its one authorized guest", async () => {
  const r = conversationReceiver();
  r.radio.sync(station(10, null));
  r.radio.onVisible();
  r.radio.sync(station(11, null));
  r.radio.sync(station(12.2, { ...conversation().playing, duration: 5, elapsed: 1.15 }));
  await flush();
  r.decodes.shift()(speech(5));
  await flush();
  assert.ok(r.starts[0].offset <= 1);
  await r.reachCue();
  r.decodes.shift()(speech(0.6));
  await flush();
  r.advance(0.1);
  assert.equal(r.radio.sync(station(16.05, null, "intro")), "deferred");
  assert.equal(r.starts.length, 2);
  assert.equal(r.starts[1].source.stopped, undefined);
  assert.equal(r.checks.length, 1);
  r.radio.stop();
});

test("an authorized guest can finish with a natural host tail but not after a skip", async () => {
  for (const witnessed of [true, false]) {
    const r = conversationReceiver();
    if (witnessed) r.radio.sync(station(10, song(1)));
    r.radio.sync(station(11, { ...conversation().playing, duration: 5 }));
    await flush();
    r.decodes.shift()(speech(5));
    await flush();
    await r.reachCue();
    r.decodes.shift()(speech(0.6));
    await flush();
    r.advance(0.1);
    const guest = r.starts[1].source;
    assert.equal(r.radio.sync(station(16, song(0), "intro")), "deferred");
    assert.equal(guest.stopped, undefined);
    r.radio.sync(station(16, song(0)));
    assert.equal(guest.stopped, true);
    r.radio.stop();
  }
});

test("a timed guest shares the host's clock, ducks once and withdraws without stopping the host", async () => {
  const caption = mount();
  const r = conversationReceiver({ display: { "mix-caption": caption } });
  r.radio.sync(conversation());
  await flush();
  r.decodes.shift()(speech(16));
  await flush();
  r.radio.sync(conversation());
  assert.equal(r.decodes.length, 0);
  await r.reachCue();
  assert.equal(r.decodes.length, 1);
  r.decodes.shift()(speech(0.6));
  await flush();
  const [host, guest] = r.starts.map(entry => entry.source);
  assert.ok(guest.at >= 2.8 && guest.at < 3.4);
  assert.equal(guest.to, r.mixer.input("panel"));
  const envelope = host.to.to.gain;
  assert.ok(envelope.events.some(([gain, at]) => gain < 1 && at === guest.at));
  r.mixer.toggleMute("panel");
  assert.equal(envelope.events.some(([gain]) => gain < 1), false);
  r.mixer.toggleMute("panel");
  r.advance(0.2);
  r.mixer.showCue();
  assert.equal(caption.hidden, false);
  r.advance(0.41);
  const closed = conversation();
  closed.playing.backchannel = { window_closed: true, at_ms: 2800, duration: 0.6 };
  r.radio.sync(closed);
  assert.equal(guest.stopped, undefined);
  r.radio.sync(conversation(false));
  assert.equal(caption.hidden, true);
  assert.equal(guest.stopped, true);
  assert.equal(guest.disconnected, true);
  assert.equal(host.stopped, undefined);
  assert.equal(envelope.events.some(([gain]) => gain < 1), false);
  assert.equal(r.starts.length, 2);
});

test("a withdrawal missed by the event stream prevents even downloading the reaction", async () => {
  const r = conversationReceiver();
  r.radio.sync(conversation());
  await flush();
  r.decodes.shift()(speech(16));
  await flush();
  await r.reachCue(false);
  assert.deepEqual(r.downloads, [voice(16, 0).audio_url]);
  assert.equal(r.starts.length, 1);
});

test("a late reaction, expired question, channel change or revoked clip never arrives after decode", async () => {
  for (const change of [
    r => r.advance(3), r => r.radio.sync(conversation(false)),
    r => r.radio.sync({ state: "off" }), r => r.radio.stop(),
    r => r.radio.sync({ state: "waiting", channel: { id: "cinema" } }),
  ]) {
    const r = conversationReceiver();
    r.radio.sync(conversation(false));
    await flush();
    r.decodes.shift()(speech(16));
    await flush();
    r.radio.sync(conversation());
    await r.reachCue();
    const decode = r.decodes.shift();
    change(r);
    decode(speech(0.6));
    await flush();
    assert.equal(r.starts.length, 1);
  }
});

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

test("a blocked video yields to speech and its prompt follows the current stage", async () => {
  const { radio, video, mixer, elements, decodes, starts } = receiver();
  const cue = { state: "live", playing: null, stage: stage(5) };
  video.play = async () => { throw new Error("blocked"); };
  radio.sync(cue);
  await flush();
  assert.equal(elements.hear.hidden, false);
  radio.sync({ ...cue, playing: voice(16, 0) });
  await flush();
  decodes.shift()(speech(16));
  await flush();
  assert.equal(elements.hear.hidden, true);
  video.play = media().play;
  radio.toggleMute();
  radio.toggleMute();
  mixer.toggleMute("music");
  mixer.toggleMute("music");
  assert.deepEqual(video.plays, []);
  assert.equal(starts.length, 1);
  radio.sync(cue, 16);
  assert.equal(elements.hear.hidden, false);
  radio.sync({ ...cue, stage: { ...stage(1), id: "replacement" } });
  assert.equal(elements.hear.hidden, true);
  assert.deepEqual(video.plays, [1]);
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

test("a short panel reply survives a delayed decode only on a recoverable live handoff", async () => {
  for (const scenario of ["handoff", "after song", "after spot", "right only", "right first", "late join", "resync",
                          "non-panel", "tail occupied", "expired"]) {
    const { radio, starts, decodes, advance } = receiver();
    const reply = {
      ...voice(1.4, 0.15), id: "reply", audio_url: "/voice/guest_reply01.mp3", is_panel: scenario !== "non-panel",
      remaining: scenario === "expired" ? 0.3 : 1.25,
    };
    if (scenario === "after song") {
      radio.sync({ state: "live", playing: song(20) });
    } else if (scenario === "resync") {
      // Force the same segment while its original audio is still loading.
      // Once decoded, a repeated URL would use the receiver's cached buffer.
      radio.sync({ state: "live", playing: reply });
    } else if (scenario !== "late join") {
      const intro = scenario === "after spot" ? { ...voice(8, 0), kind: "spot" } : voice(8, 0);
      radio.sync({ state: "live", playing: intro });
      await flush();
      decodes.shift()(speech(8));
      await flush();
      starts.length = 0;
    }
    radio.sync({ state: "live", playing: reply }, 0, { force: scenario === "resync" });
    await flush();
    advance(0.4);
    const line = new Float32Array(1400).fill(0.2, 300, 480);
    const first = scenario === "right only" ? new Float32Array(1400)
      : scenario === "right first" ? new Float32Array(1400).fill(0.2, 510, 540) : line;
    const other = scenario === "tail occupied" ? new Float32Array(1400).fill(0.2, 1150) : line;
    decodes.shift()({
      duration: 1.4, sampleRate: 1000, numberOfChannels: 2, getChannelData: ch => ch ? other : first,
    });
    await flush();
    if (scenario === "expired") assert.deepEqual(starts, []);
    else if (["handoff", "after song", "after spot", "right only", "right first"].includes(scenario)) {
      assert.ok(starts[0].offset <= 0.3, "keep the full reply before the silence");
      assert.deepEqual(starts[0].rates, [], "no speed change needed");
    } else assert.equal(starts[0].offset, 0.55, scenario);
  }
});

const station = (now, part, finished = null, ch = "main") => ({
  state: part ? "live" : "waiting", channel: { id: ch }, now,
  playing: part ? { ...part, started_at: now - part.elapsed } : null,
  finished_voice_ids: Array.isArray(finished) ? finished : (finished ? [finished] : []),
});

const programme = (elapsed, end = 52, kind = "signal") => ({
  ...voice(end, elapsed), kind: "spot", id: "music", ends_at: 10 + end,
  remaining: end - elapsed, audio_url: "/voice/theme-123456789.mp3",
  programme_music: kind === "signal" ? { kind, beat_seconds: .75 } : { kind, talk_at: 3.5 },
});

test("a delayed gap song stays on the broadcast clock through the first beat and early fade", async () => {
  const r = receiver();
  const song = { ...programme(.4), programme_music: { kind: "gap", beat_seconds: .5 }, music_after: 3.5 };
  r.radio.sync(station(9.5, null));
  r.radio.sync(station(10.4, song));
  await flush();
  r.advance(.6);
  r.decodes.shift()(speech(52));
  await flush();
  r.radio.musicExit({ channel: "main", music_id: song.id, ends_at: 14 });
  const { source, offset } = r.starts[0];
  assert.ok(Math.abs(source.until - 3.6) < 1e-9);
  assert.ok(Math.abs(offset + source.until - source.at - 4) < 1e-9);
  assert.equal(r.starts.length, 1);
});

test("a programme opening follows the music fader and never stretches to save notes", async () => {
  const { radio, starts, mixer, decodes, advance } = receiver();
  radio.sync(station(9.5, null));
  radio.sync(station(10.4, programme(.4, 16, "opening")));
  await flush();
  advance(.6);
  decodes.shift()(speech(16));
  await flush();
  const { source, offset, rates } = starts[0];
  assert.equal(source.to.to, mixer.input("music"));
  assert.equal(offset, 0);
  assert.deepEqual(rates, []);
  advance(2);
  radio.sync(station(13, programme(3, 3.5, "opening")));
  assert.equal(starts.length, 1);
  const until = source.until;
  assert.ok(Math.abs(until - 3.1) < 1e-9);
  assert.deepEqual(source.to.gain.events, [[1, until - .1], [0, until]]);
  radio.sync(station(13, programme(3, 16, "opening")));
  assert.equal(source.until, until);
  assert.equal(starts.length, 1);
  radio.toggleTune();
  assert.equal(source.stopped, true);
});

test("a station cut can beat the next poll, including while decoding, for its own channel only", async () => {
  const r = receiver();
  r.radio.sync(station(10, programme(0)));
  await flush();
  const event = { channel: "main", music_id: "music", ends_at: 12.25 };
  r.radio.musicExit({ ...event, channel: "cinema", ends_at: 10.25 });
  r.radio.musicExit({ ...event, music_id: "other", ends_at: 10.5 });
  r.radio.musicExit({ ...event, ends_at: null });
  r.advance(.5);
  r.radio.musicExit({ ...event, ends_at: 13 });
  r.decodes.shift()(speech(52));
  await flush();
  const { source } = r.starts[0];
  assert.equal(source.until, 3);
  r.advance(1.71);
  r.radio.musicExit(event);
  assert.equal(source.until, 2.25);
  assert.deepEqual(source.to.gain.events.at(-1), [0, 2.25]);
  r.radio.sync(station(12.21, programme(2.21, 52)));
  assert.equal(source.until, 2.25);
  assert.equal(r.starts.length, 1);
});

test("tuning before the first poll catches the opening even if that response arrives after the hour", async () => {
  const r = receiver();
  r.advance(.6);
  r.radio.sync(station(10.4, programme(.4, 16, "opening")));
  await flush();
  r.decodes.shift()(speech(16));
  await flush();
  assert.equal(r.starts[0].offset, 0);
  assert.ok(Math.abs(r.starts[0].source.until - 16.2) < 1e-9);
});

test("an opening first heard mid-show follows the live clock", async () => {
  const r = receiver();
  r.radio.sync(station(12, programme(2, 16, "opening")));
  await flush();
  r.decodes.shift()(speech(16));
  await flush();
  assert.equal(r.starts[0].offset, 2);
});

test("a signal shortened behind an audible line keeps its cut through the deferred handoff", async () => {
  const r = receiver();
  r.radio.sync(station(6, null));
  r.radio.sync(station(7, voice(3, 0)));
  await flush();
  r.advance(1.5);
  r.decodes.shift()(speech(3));
  await flush();
  r.advance(1.5);
  assert.equal(r.radio.sync(station(10, programme(0), "intro")), "deferred");
  r.radio.musicExit({ channel: "main", music_id: "music", ends_at: 12.25 });
  r.advance(.2);
  r.starts[0].source.onended();
  await flush();
  r.decodes.shift()(speech(52));
  await flush();
  assert.equal(r.starts[1].source.until, 5.25);
});

test("stop and tune from a cached card respect a cut received while stopped", async () => {
  const r = receiver();
  const old = station(10, programme(0));
  r.radio.sync(old);
  await flush();
  r.decodes.shift()(speech(52));
  await flush();
  r.radio.toggleTune();
  r.radio.musicExit({ channel: "main", music_id: "music", ends_at: 12.25 });
  r.radio.musicExit({ channel: "main", music_id: "music", ends_at: 13 });
  r.advance(.5);
  r.radio.toggleTune();
  r.radio.sync(old, .5);
  await flush();
  assert.equal(r.starts.at(-1).source.until, 2.25);
});

test("a later cue does not lengthen a stopped receiver's last confirmed card", async () => {
  const r = receiver();
  const old = station(10, programme(0));
  r.radio.sync(old);
  await flush();
  r.decodes.shift()(speech(52));
  await flush();
  r.radio.toggleTune();
  r.radio.musicExit({ channel: "main", music_id: "music", ends_at: 12.25 });
  r.radio.musicExit({ channel: "main", music_id: "next", ends_at: 14 });
  r.advance(3);
  r.radio.toggleTune();
  r.radio.sync(old, 3);
  await flush();
  assert.equal(r.starts.length, 1);
});

test("a cut received while decoding the signal suppresses the next strike and preserves a reply", async () => {
  const r = receiver();
  r.radio.sync(station(10, programme(0)));
  await flush();
  r.advance(1.8);
  r.radio.sync(station(11.8, programme(1.8, 2.25)));
  r.decodes.shift()(speech(52));
  await flush();
  const { source } = r.starts[0];
  assert.equal(source.until, 2.25);
  assert.deepEqual(source.to.gain.events, [[1, 2.15], [0, 2.25]]);
  r.advance(.45);
  source.onended();
  r.radio.sync(station(12.25, { ...voice(3, 0), id: "guest", is_panel: true }, "music"));
  await flush();
  r.advance(1.18);
  r.decodes.shift()(speech(3));
  await flush();
  assert.equal(r.starts.length, 2);
  assert.equal(r.starts[1].source.to, r.mixer.input("panel"));
  assert.ok(r.starts[1].offset < 1, "the first audible sample of the guest was not skipped");
});

test("a changed slot cancels a pending theme and the outgoing instrumental never holds its successor", async () => {
  for (const decoded of [false, true]) {
    const r = receiver();
    r.radio.sync(station(10, programme(0)));
    await flush();
    const theme = r.decodes.shift();
    if (decoded) theme(speech(52));
    await flush();
    r.advance(.5);
    r.radio.sync(station(10.5, { ...voice(3, 0), id: "host" }, "music"));
    await flush();
    if (!decoded) theme(speech(52));
    r.decodes.shift()(speech(3));
    await flush();
    assert.equal(r.starts.length, decoded ? 2 : 1);
    assert.equal(r.starts.at(-1).source.to, r.mixer.input("host"));
    if (decoded) assert.equal(r.starts[0].source.stopped, true);
  }
});

const bridge = (now, id = "relay", ch = "main") => ({
  ...station(now, { ...voice(10, 0), kind: "spot", id, audio_url: "/voice/station_relay01.mp3" }, null, ch),
  continuity: true,
});

test("a transient relay cannot cut away from an audible station spot and restart it", async () => {
  for (const recovery of ["same", "song", "ended", "withdrawn"]) {
    const r = receiver();
    let refreshes = 0;
    r.radio.setOnTrackEnded(() => { refreshes++; });
    const spot = { ...voice(48, 0), kind: "spot", ends_at: 148 };
    r.radio.sync(station(100, spot));
    await flush();
    r.decodes.shift()(speech(48));
    await flush();
    const src = r.starts[0].source;
    r.advance(14);
    assert.equal(r.radio.sync(bridge(114)), "deferred");
    assert.equal(r.radio.sync({ ...station(115, null), continuity: true }), "deferred");
    assert.ok(src.until <= 48, "do not extend the station spot while a relay is active");
    await flush();
    assert.ok(!src.stopped);
    assert.equal(r.decodes.length, 0);
    if (recovery === "same") {
      r.advance(4);
      r.radio.sync(station(118, { ...spot, elapsed: 18 }));
      await flush();
      assert.ok(!src.stopped);
      assert.equal(r.starts.length, 1);
    } else if (recovery === "ended") {
      r.advance(34);
      src.onended();
      assert.equal(refreshes, 1);
    } else {
      r.radio.sync(station(115, recovery === "song" ? song(1) : null));
      assert.ok(src.stopped);
      assert.deepEqual(r.audio.plays, recovery === "song" ? [1] : []);
    }
    r.radio.stop();
  }
});

test("a late decode cannot push a station spot beyond the live cut on a relay", async () => {
  const r = receiver();
  let reads = 0;
  r.radio.setOnTrackEnded(() => { reads++; });
  r.radio.sync(station(99, null));
  r.radio.sync(station(100, { ...voice(48, 0), kind: "spot", ends_at: 148 }));
  await flush();
  r.advance(5);
  r.decodes.shift()(speech(48));
  await flush();
  r.advance(42);
  const src = r.starts[0].source;
  assert.equal(r.radio.sync(bridge(147)), "deferred");
  assert.equal(src.until, 48);
  r.advance(1);
  src.onended();
  assert.equal(reads, 1);
  r.radio.stop();
});

test("a station spot yields to signoff, another channel, the end of its slot or a relay song", async () => {
  for (const change of ["signoff", "channel", "expired", "song", "music", "return", "silent"]) {
    const r = receiver();
    r.radio.sync(station(100, { ...voice(48, 0), kind: "spot", ends_at: 148 }));
    await flush();
    r.decodes.shift()(speech(48));
    await flush();
    const src = r.starts[0].source;
    r.advance(14);
    const cut = bridge(114);
    if (change === "signoff") Object.assign(cut, { state: "off_schedule", playing: null });
    if (change === "channel") cut.channel.id = "cinema";
    if (change === "expired") cut.now = 148;
    if (change === "song") cut.playing = song(1);
    if (change === "music") cut.playing.music_after = 2;
    if (change === "return") r.radio.onVisible();
    if (change === "silent") r.mixer.toggleMute("station");
    r.radio.sync(cut);
    assert.ok(src.stopped, change);
    r.radio.stop();
  }
});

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

test("a run of station breaks cannot turn a tuned listener into a late join for a new voice", async () => {
  for (const is_panel of [false, true]) {
    const r = receiver();
    r.radio.sync(bridge(98));
    r.radio.sync(bridge(104, "next"));
    r.radio.sync(bridge(107, "next"));
    await flush();
    r.decodes.length = 0;
    r.radio.sync(station(108, { ...voice(22, 8), is_panel }));
    await flush();
    r.decodes.shift()(speech(16));
    await flush();
    assert.equal(r.starts.length, 1);
    assert.ok(r.starts[0].offset < 1, "play the first word missed during the break");
    assert.equal(r.radio.sync(station(122, song(0), "intro")), "deferred");
    r.advance(3);
    r.starts[0].source.onended();
    assert.deepEqual(r.audio.plays, [3]);
    r.radio.stop();
  }
});

test("a station tick can be late while the device finishes a question or its answer", async () => {
  for (const is_panel of [false, true]) {
    const r = receiver();
    r.radio.sync(station(99, null));
    r.radio.sync(station(108, { ...voice(28, 8), ends_at: 128, is_panel }));
    await flush();
    r.decodes.shift()(speech(28));
    await flush();
    r.advance(21);
    const line = r.starts[0].source;
    const gap = { ...station(129, null), ending_voice_id: "intro" };
    assert.equal(r.radio.sync(gap), "deferred");
    assert.equal(r.radio.sync({ ...gap, now: 130 }), "deferred");
    assert.ok(!line.stopped);
    const next = { ...voice(18, 3), id: "answer", audio_url: "/voice/answer001.mp3" };
    assert.equal(r.radio.sync(station(133, next, "intro")), "deferred");
    await flush();
    assert.equal(r.starts.length, 1);
    r.advance(6);
    line.onended();
    await flush();
    r.decodes.shift()(speech(18));
    await flush();
    assert.ok(r.starts[1].offset < 1);
    r.radio.stop();
  }
});

test("a wrong, premature or withdrawn end marker still stops an audible line", async () => {
  for (const reason of ["absent", "wrong", "early", "withdrawn", "off", "other channel"]) {
    const r = receiver();
    r.radio.sync(station(99, null));
    r.radio.sync(station(108, { ...voice(28, 8), ends_at: 128 }));
    await flush();
    r.decodes.shift()(speech(28));
    await flush();
    r.advance(21);
    const gap = { ...station(129, null), ending_voice_id: "intro" };
    if (reason === "absent") delete gap.ending_voice_id;
    if (reason === "wrong") gap.ending_voice_id = "other";
    if (reason === "early") gap.now = 127;
    if (reason === "off") gap.state = "off";
    if (reason === "other channel") gap.channel.id = "second";
    if (reason === "withdrawn") {
      assert.equal(r.radio.sync(gap), "deferred");
      delete gap.ending_voice_id;
    }
    assert.notEqual(r.radio.sync(gap), "deferred", reason);
    assert.ok(r.starts[0].source.stopped, reason);
    r.radio.stop();
  }
});

test("a relay notice at the end of a delayed voice waits for the last words already playing", async () => {
  for (const is_panel of [false, true]) {
    const r = receiver();
    let refreshes = 0;
    r.radio.setOnTrackEnded(() => { ++refreshes; });
    r.radio.sync(bridge(98));
    r.radio.sync(station(108, { ...voice(28, 8), ends_at: 128, is_panel }));
    await flush();
    r.advance(4);
    r.decodes.shift()(speech(28));
    await flush();
    assert.ok(r.starts[0].offset < 1);
    const line = r.starts[0].source;
    r.advance(18);
    assert.equal(r.radio.sync(bridge(130, "late")), "deferred");
    r.advance(5);
    assert.equal(r.radio.sync({ ...station(135, null), continuity: true }), "deferred");
    await flush();
    assert.equal(r.decodes.length, 0);
    assert.ok(!line.stopped);
    r.advance(4);
    line.onended();
    assert.equal(refreshes, 1, "request the current programme instead of starting the stale relay");
    r.radio.sync(station(139, song(11)));
    assert.deepEqual(r.audio.plays, [11]);
    r.radio.stop();
  }
});

test("a late relay retires a previously confirmed successor without interrupting the current line", async () => {
  for (const next of [null, song(1), { ...voice(12, 1), id: "guest", audio_url: "/voice/answer001.mp3" }]) {
    let refreshes = 0;
    const handoffs = [];
    let reply;
    const r = timedReceiver({ fetch: async (url, { signal }) => {
      if (url === "/voice/answer001.mp3") reply = signal;
      return { ok: true, arrayBuffer: async () => new ArrayBuffer(1) };
    } });
    r.radio.setOnTrackEnded(() => { ++refreshes; });
    r.radio.setOnHandoff(data => handoffs.push(data));
    r.radio.sync(station(99, null));
    r.radio.sync(station(108, { ...voice(28, 8), ends_at: 128 }));
    await flush();
    r.decodes.shift()(speech(28));
    await flush();
    r.advance(21);
    assert.equal(r.radio.sync(station(129, next, "intro")), "deferred");
    await flush();
    const armed = [...r.timers.keys()];
    assert.ok(armed.length);
    r.advance(1);
    assert.equal(r.radio.sync(bridge(130)), "deferred");
    assert.ok(armed.every(timer => !r.timers.has(timer)));
    if (next?.kind === "voice") assert.equal(reply?.aborted, true);
    const line = r.starts[0].source;
    assert.ok(!line.stopped);
    r.advance(6);
    line.onended();
    for (const decode of r.decodes) decode(speech(12));
    await flush();
    assert.equal(refreshes, 1);
    assert.equal(r.starts.length, 1);
    assert.deepEqual(handoffs, []);
    assert.deepEqual(r.audio.plays, []);
    r.radio.stop();
  }
});

test("a relay cannot hold a voice across a cut, stop, channel change or new live tune", async t => {
  for (const action of ["withdraw", "switch", "stop", "return", "off", "early", "muted",
    "relay song", "original", "confirmed", "finished reply"]) {
    await t.test(action, async () => {
      const r = receiver();
      r.radio.sync(station(99, null));
      r.radio.sync(station(108, { ...voice(28, 8), ends_at: 128 }));
      await flush();
      r.decodes.shift()(speech(28));
      await flush();
      r.advance(action === "early" ? 12 : 21);
      const src = r.starts[0].source;
      if (action === "return") r.radio.onVisible();
      if (action === "muted") r.mixer.toggleMute("host");
      if (action === "early") r.radio.sync(bridge(120));
      else if (action === "switch") r.radio.sync(bridge(129, "other", "cinema"));
      else if (action === "off") r.radio.sync({ ...station(129, null), state: "off_schedule", continuity: true });
      else if (action === "relay song") r.radio.sync({ ...station(129, song(1)), continuity: true });
      else if (action === "original") {
        const data = bridge(129);
        data.playing.music_after = 4;
        r.radio.sync(data);
      } else {
        r.radio.sync(bridge(129));
        if (action === "stop") r.radio.stop();
        if (action === "withdraw") r.radio.sync(station(130, null));
        if (action === "confirmed" || action === "finished reply") {
          const finished = action === "confirmed" ? ["intro"] : ["guest", "intro"];
          assert.equal(r.radio.sync(station(130, song(2), finished)), "deferred");
          assert.ok(!src.stopped);
          r.advance(5);
          src.onended();
          assert.deepEqual(r.audio.plays, [7]);
          r.radio.stop();
          return;
        }
      }
      assert.ok(src.stopped);
      r.radio.stop();
    });
  }
});

test("a second station break can recover an unheard voice, without replaying a started one", async () => {
  for (const heard of ["pending", "playing", "ended"]) {
    const r = receiver();
    r.radio.sync(station(97, song(20)));
    r.radio.sync(station(101, voice(22, 1)));
    await flush();
    const original = r.decodes.shift();
    if (heard !== "pending") {
      original(speech(16));
      await flush();
      if (heard === "ended") r.starts[0].source.onended();
    }
    r.advance(2);
    r.radio.sync(bridge(103));
    r.radio.sync(bridge(112, "next"));
    await flush();
    if (heard === "pending") original(speech(16));
    await flush();
    r.decodes.length = 0;
    r.radio.sync(station(115, voice(22, 15)));
    await flush();
    if (r.decodes.length) r.decodes.shift()(speech(16));
    await flush();
    assert.equal(r.starts.length, heard === "pending" ? 1 : 2, heard);
    assert.ok(r.starts[0].offset < 1, heard);
    if (heard !== "pending") assert.equal(r.starts[1].offset, 15, heard);
    r.radio.stop();
  }
});

test("a short station break cannot trigger catch-up over an already spoken first word", async t => {
  for (const scenario of ["during", "focus before", "focus during", "focus after", "waiting", "lead-in"]) {
    await t.test(scenario, async () => {
      const r = receiver();
      r.radio.sync(station(95, song(20)));
      r.radio.sync(station(100, voice(20, 0)));
      await flush();
      r.decodes.shift()(speech(20));
      await flush();
      const lag = scenario === "lead-in" ? 0.3 : 1.5;
      r.advance(lag);
      if (scenario === "focus before") r.radio.onVisible();
      r.radio.sync(bridge(100 + lag));
      if (scenario === "focus during") r.radio.onVisible();
      r.radio.sync(scenario === "waiting" ? { ...station(101.8, null), continuity: true } : bridge(101.8));
      r.advance(2 - lag);
      if (scenario === "focus after") r.radio.onVisible();
      r.radio.sync(station(102, voice(20, 2)));
      await flush();
      assert.deepEqual(r.starts.map(s => s.offset), [0, scenario === "lead-in" ? 0.92 : 2]);
      r.radio.stop();
    });
  }
});

test("a tune-in during the silent lead still hears the first word after an emergency break", async () => {
  for (const [join, played, expected] of [[0, 0.2, 0.92], [0.25, 0.2, 0.92], [0.25, 1, 12], [3, 0.02, 12]]) {
    const r = receiver();
    r.radio.sync(station(100 + join, voice(30, join)));
    await flush();
    r.decodes.shift()(speech(30));
    await flush();
    r.advance(played);
    r.radio.sync(bridge(100 + join + played));
    r.radio.sync({ ...station(110, null), continuity: true });
    r.radio.sync(station(112, voice(30, 12)));
    await flush();
    assert.equal(r.starts.at(-1).offset, expected, "joined at " + join + ", played " + played);
    r.radio.stop();
  }
});

test("a station break keeps the original tune-in time even if decoding was slow or unfinished", async () => {
  for (const [join, drift, pending, expected] of [
    [0.25, 0, true, 0.92], [0.25, 0, false, 0.92], [0.25, 1.5, true, 12], [3, 0, true, 12],
  ]) {
    const r = receiver();
    r.radio.sync(station(100 + join, voice(30, join)), drift);
    await flush();
    const first = r.decodes.shift();
    r.advance(1.2);
    r.radio.sync(station(101.2 + join + drift, voice(30, join + drift + 1.2)));
    if (!pending) first(speech(30));
    await flush();
    r.advance(0.02);
    r.radio.sync(bridge(101.22 + join + drift));
    r.radio.sync({ ...station(110, null), continuity: true });
    if (pending) first(speech(30));
    await flush();
    r.decodes.length = 0;
    r.radio.sync(station(112, voice(30, 12)));
    await flush();
    if (r.decodes.length) r.decodes.shift()(speech(30));
    await flush();
    assert.equal(r.starts.at(-1).offset, expected, JSON.stringify({ join, drift, pending }));
    r.radio.stop();
  }
});

test("a returning voice still checks its first sample if decoding crosses the natural cut", async () => {
  for (const songFirst of [false, true]) {
    for (const [join, finished, hear] of [[0.25, "intro", true], [3, "intro", false], [0.25, null, false]]) {
      const r = receiver();
      r.radio.sync(station(100 + join, voice(30, join)));
      await flush();
      const interrupted = r.decodes.shift();
      r.radio.sync(bridge(104));
      interrupted(speech(30));
      await flush();
      r.decodes.length = 0;
      r.radio.sync(station(129.8, voice(30, 29.8)));
      await flush();
      const restored = r.decodes.shift();
      const next = station(130.1, song(0.1), finished);
      r.advance(0.3);
      if (songFirst) r.radio.sync(next);
      restored(speech(30));
      await flush();
      if (!songFirst) r.radio.sync(next);
      await flush();
      assert.equal(r.starts.length, Number(hear), JSON.stringify({ songFirst, join, finished }));
      if (hear) {
        assert.equal(r.starts[0].offset, 0.92);
        assert.equal(r.audio.plays.length, 0);
        r.starts[0].source.onended();
      }
      assert.equal(r.audio.plays.length, 1);
      r.radio.stop();
    }
  }
});

test("a changed recording in the same slot does not inherit the previous silent lead", async () => {
  const r = receiver();
  r.radio.sync(station(100.25, voice(30, 0.25)));
  await flush();
  const interrupted = r.decodes.shift();
  r.radio.sync(bridge(100.45));
  r.radio.sync({ ...station(110, null), continuity: true });
  interrupted(speech(30));
  await flush();
  r.radio.sync(station(112, { ...voice(30, 12), audio_url: "/voice/voice_sample02.mp3" }));
  await flush();
  r.decodes.shift()(speech(30));
  await flush();
  assert.deepEqual(r.starts.map(s => s.offset), [12]);
  r.radio.stop();
});

test("a suspended station break remembers the spoken voice but retires its old clock", async () => {
  const r = receiver();
  r.radio.sync(station(95, song(20)));
  r.radio.sync(station(100, voice(20, 0)));
  await flush();
  r.decodes.shift()(speech(20));
  await flush();
  r.advance(1.3);
  r.radio.sync(bridge(101.3));
  await flush();
  r.decodes.shift()(speech(10));
  await flush();
  r.context.state = "suspended";
  r.context.resume = async () => { r.context.state = "running"; };
  r.radio.onVisible();
  r.radio.sync(bridge(101.8, "next"));
  r.radio.sync(station(102, voice(20, 2)));
  await flush();
  assert.equal(r.starts.at(-1).offset, 2);
  r.radio.stop();
});

test("a station break with no available audio keeps the handoff only on a live channel", async () => {
  for (const state of ["waiting", "off", "off_schedule"]) {
    const r = receiver();
    r.radio.sync(station(97, song(20)));
    for (const at of [101, 106]) r.radio.sync({ ...station(at, null), state, continuity: true });
    r.radio.sync(station(108, voice(20, 8)));
    await flush();
    r.decodes.shift()(speech(20));
    await flush();
    assert.equal(r.starts[0].offset, state === "waiting" ? 0.92 : 8);
    r.radio.stop();
  }
});

test("a station break gives no rewind to a new listener, channel switch, stop or tab return", async () => {
  for (const scenario of ["join", "click", "channel", "stop", "return", "fresh poll", "clock correction"]) {
    const r = receiver();
    if (scenario === "join") r.radio.sync(bridge(102));
    else if (scenario === "click") r.radio.sync(bridge(98), 5);
    else r.radio.sync(bridge(98, "prior", scenario === "channel" ? "cinema" : "main"));
    if (scenario === "stop") {
      r.radio.toggleTune();
      r.radio.toggleTune();
    }
    if (scenario === "return") r.radio.onVisible();
    if (scenario === "clock correction") r.radio.sync(station(103, song(20)));
    r.radio.sync(bridge(106, "next"));
    if (scenario === "fresh poll") r.radio.onVisible();
    await flush();
    r.decodes.length = 0;
    r.radio.sync(station(108, voice(20, 8)));
    await flush();
    r.decodes.shift()(speech(20));
    await flush();
    assert.equal(r.starts[0].offset, 8, scenario);
    r.radio.stop();
  }
});

test("a station break from before tab return does not witness the first fresh voice", async () => {
  for (const elapsed of [2, 8]) {
    const r = receiver();
    r.radio.sync(bridge(98));
    r.radio.onVisible();
    r.radio.sync(station(100 + elapsed, voice(20, elapsed)));
    await flush();
    r.decodes.shift()(speech(20));
    await flush();
    assert.equal(r.starts[0].offset, elapsed);
    r.radio.stop();
  }
});

test("recovery from a station break starts the live song without a speech delay", async () => {
  const { radio, decodes, starts, advance, audio } = receiver();
  // A late join has no preceding observation of the handoff.
  const outage = station(126, {
    ...voice(30, 26), id: "bridge", kind: "spot", music_after: 3, remaining: 4,
    audio_url: "/voice/bridge-" + "1".repeat(64) + ".mp3",
  });
  radio.sync({ ...outage, continuity: true });
  await flush();
  decodes.shift()(speech(30));
  await flush();
  assert.equal(starts[0].offset, 26);
  const staleEnd = starts[0].source.onended;
  advance(1);
  const result = radio.sync(station(127, { ...song(2), duration: 180, remaining: 178 }));
  staleEnd();
  radio.stop();
  assert.notEqual(result, "deferred");
  assert.deepEqual(audio.plays, [2]);
});

test("tuned listeners hear a quiet first word and finish a short intro before joining the song", async () => {
  const { radio, decodes, starts, audio, advance } = receiver();
  radio.sync(station(10, song(5)));
  const intro = station(13, voice(5, 2));
  radio.sync(intro);
  await flush();
  advance(0.6);
  const soft = speech(5);
  const right = new Float32Array(5000);
  right[213] = 0.0002;
  decodes.shift()({ ...soft, numberOfChannels: 2, getChannelData: n => n ? right : soft.getChannelData() });
  await flush();
  assert.equal(starts.length, 1);
  assert.ok(starts[0].offset < 0.213);
  assert.deepEqual(starts[0].rates, []);
  radio.sync(intro, 0.6, { force: true });
  await flush();
  assert.equal(decodes.length, 0);
  const next = station(16.2, { ...song(0.2), id: "next", remaining: 60 }, "intro");
  assert.equal(radio.sync(next), "deferred");
  assert.deepEqual(audio.plays, [5]);
  advance(0.8);
  radio.sync(station(17, { ...song(1), id: "next", remaining: 59 }, "intro"));
  advance(1.1);
  starts[0].source.onended();
  assert.deepEqual(audio.plays, [5, 2.1]);
});

test("natural speech completion names the exact local voice or announcement", async () => {
  for (const kind of ["voice", "spot"]) {
    const { radio, starts, decodes, advance } = receiver();
    const finished = [];
    radio.setOnTrackEnded(event => finished.push(event?.finishedVoiceId));
    radio.sync(station(9, null));
    radio.sync(station(10, { ...voice(4, 0), id: "outgoing", kind }));
    await flush();
    decodes.shift()(speech(4));
    await flush();
    advance(4);
    starts[0].source.onended();
    assert.deepEqual(finished, ["outgoing"]);
  }
});

test("a voice already being decoded hands off to another voice, and then to idle", async () => {
  const { radio, decodes, starts, advance } = receiver();
  radio.sync(station(9, null));
  radio.sync(station(12, voice(4, 2)));
  await flush();
  advance(2.1);
  const next = station(14.1, { ...voice(6, 0.1), id: "reply" }, "intro");
  assert.equal(radio.sync(next), "deferred");
  decodes.shift()(speech(4));
  await flush();
  assert.ok(starts[0].offset < 1);
  advance(3);
  starts[0].source.onended();
  await flush();
  decodes.shift()(speech(6));
  await flush();
  assert.ok(starts[1].offset < 1);
  assert.equal(radio.sync(station(20, null, "reply")), "deferred");
  starts[1].source.onended();
  assert.equal(radio.isTuned(), true);
});

test("a brief standby held behind speech still witnesses the next opening", async () => {
  for (const kind of ["voice", "spot"]) {
    const { radio, decodes, starts, advance } = receiver();
    radio.sync(station(9, null));
    radio.sync(station(12, voice(4, 2)));
    await flush();
    decodes.shift()(speech(4));
    await flush();
    advance(2);
    // The next item starts 40 ms into the first speaker's remaining tail.
    assert.equal(radio.sync(station(14, null, "intro")), "deferred");
    advance(0.2);
    starts[0].source.onended();
    advance(2.24);
    const line = { ...voice(8, 2.4), id: "next", kind };
    if (kind === "spot") line.music_after = 4;
    radio.sync(station(16.44, line, "intro"));
    await flush();
    decodes.shift()(speech(8));
    await flush();
    assert.ok(starts[1].offset <= 1, kind);
    radio.stop();
  }
});

test("a tap during a station original's silent lead protects its first words while the file loads", async t => {
  for (const [card, arrival, delay, recover, wait = 0] of [
    ["first fresh card", 1.4, 0.9, true, 0.8],
    ["other channel", 1.4, 0.9, false, 0.8],
    ["tap after the first word", 2.2, 0.9, false, 0.8],
    ["new", 0.98, 0.9, true],
    ["late", 1.4, 0.9, false],
    ["music", 12, 0.9, false],
    ["expired", 0.98, 34, false],
    ["download crossed the music cue", 0.63, 9.5, true],
    ["too little airtime for the credit", 0.63, 25, false],
    ["joined after speech began", 1.4, 9.5, false],
  ]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    // A missing or expired card makes Tune In wait for the first fresh poll.
    r.advance(wait);
    const channel = card === "other channel" ? "other" : "main";
    if (card === "other channel") r.radio.stop();
    const clip = { ...voice(33, arrival), kind: "spot", music_after: 9, remaining: 33 - arrival };
    r.radio.sync(station(10 + arrival, clip, null, channel));
    await flush();
    r.advance(delay);
    const decoded = speech(33);
    const firstSample = 1130;
    decoded.getChannelData().fill(0, 0, firstSample);
    r.decodes.at(-1)(decoded);
    await flush();
    if (card === "expired") {
      assert.deepEqual(r.starts, []);
      continue;
    }
    if (recover) assert.ok(r.starts[0].offset <= firstSample / decoded.sampleRate, card);
    else assert.ok(Math.abs(r.starts[0].offset - (arrival + delay)) < 1 / decoded.sampleRate, card);
    assert.deepEqual(r.starts[0].rates, []);
    r.advance(33 - arrival - delay);
    const result = r.radio.sync(station(43, song(0), null, channel));
    await flush();
    assert.notEqual(result, "deferred");
    assert.deepEqual(r.audio.plays, [0]);
  }
});

test("a late listener releases a station credit on skip or withdrawal", async t => {
  for (const action of ["skip", "withdraw", "finish"]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    r.radio.sync(station(10.5, { ...voice(25, 0.5), kind: "spot", music_after: 4, remaining: 24.5 }));
    await flush();
    r.advance(0.75);
    r.decodes[0](speech(25));
    await flush();
    r.advance(0.75);
    const next = station(12, song(0), action === "skip" ? null : "intro");
    if (action !== "skip") {
      assert.equal(r.radio.sync(next), "deferred");
      assert.deepEqual(r.audio.plays, []);
      if (action === "finish") continue;
    }
    const stopped = station(12, song(0));
    assert.equal(r.radio.shouldDefer(stopped), false);
    assert.notEqual(r.radio.sync(stopped), "deferred");
    await flush();
    assert.equal(r.starts[0].source.stopped, true);
    assert.deepEqual(r.audio.plays, [0]);
  }
});

test("a witnessed station credit can finish, but its music never delays the next song", async t => {
  for (const [elapsed, hold] of [[5, true], [30.7, false]]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    r.radio.sync(station(9, null));
    r.radio.sync(station(11.4, { ...voice(33, 1.4), kind: "spot", music_after: 9, remaining: 31.6 }));
    await flush();
    r.advance(0.9);
    r.decodes.shift()(speech(33));
    await flush();
    assert.equal(r.starts[0].offset, 0);
    r.advance(elapsed);
    const next = station(12.3 + elapsed, { ...song(0), remaining: 120 }, "intro");
    const result = r.radio.sync(next);
    if (hold) {
      assert.equal(result, "deferred");
      assert.deepEqual(r.audio.plays, []);
      r.advance(4.1);
      r.fire(4100);
    } else {
      assert.notEqual(result, "deferred");
    }
    await flush();
    assert.equal(r.audio.plays.length, 1);
    assert.ok(Math.abs(r.audio.plays[0] - (hold ? 4.1 : 0)) < 1e-6);
  }
});

test("tuning in from an old standby card joins music at the live position", async () => {
  const { radio, decodes, starts } = receiver();
  radio.sync(station(14, null), 2);
  radio.sync(station(16.44, { ...voice(8, 2.4), kind: "spot", music_after: 4 }));
  await flush();
  decodes.shift()(speech(8));
  await flush();
  assert.equal(starts[0].offset, 2.4);
});

test("a fresh idle poll after tab return witnesses a later intro, a cached poll does not", async () => {
  for (const event of ["waiting", "off_schedule", "cached", "first live"]) {
    const { radio, decodes, starts, advance } = receiver();
    const idle = station(9, null);
    radio.sync(idle);
    radio.onVisible();
    if (event === "cached") radio.sync(idle);
    else if (event !== "first live") radio.sync({ ...station(14, null), state: event });
    advance(2.44);
    radio.sync(station(16.44, { ...voice(8, 2.4), kind: "spot", music_after: 4 }));
    await flush();
    decodes.shift()(speech(8));
    await flush();
    if (event === "waiting" || event === "off_schedule") assert.ok(starts[0].offset <= 1, event);
    else assert.equal(starts[0].offset, 2.4, event);
    radio.stop();
  }
});

test("standby observed behind both the host and a buffered reply preserves the next opening", async () => {
  const { radio, decodes, starts, advance } = receiver();
  async function decode(duration) {
    await flush();
    decodes.shift()(speech(duration));
    await flush();
  }
  radio.sync(station(10, null));
  radio.sync(station(14, voice(5, 4)));
  await decode(5);
  advance(1);
  const reply = { ...voice(2, 0), id: "reply", is_panel: true, audio_url: "/voice/voice_reply002.mp3" };
  assert.equal(radio.sync(station(15, reply, "intro")), "deferred");
  advance(2);
  assert.equal(radio.sync(station(17, null, ["reply", "intro"])), "deferred");
  advance(0.2);
  starts[0].source.onended();
  await decode(2);
  advance(0.4);
  starts[1].source.onended();
  advance(1.84);
  radio.sync(station(19.44, { ...voice(8, 2.4), id: "next", kind: "spot", music_after: 4 }, "reply"));
  await decode(8);
  assert.ok(starts[2].offset <= 1);
  radio.stop();
});

test("an interrupted voice cannot resurrect a skipped song or bleed into a different station", async () => {
  for (const interrupt of ["skip", "withdraw", "station", "stop"]) {
    const { radio, decodes, starts, audio } = receiver();
    radio.sync(station(9, null));
    radio.sync(station(12, voice(5, 2)));
    await flush();
    decodes.shift()(speech(5));
    await flush();
    const ended = starts[0].source.onended;
    if (interrupt !== "skip") assert.equal(radio.sync(station(15, song(0), "intro")), "deferred");
    if (interrupt === "stop") radio.toggleTune();
    else if (interrupt === "withdraw") radio.sync(station(15, null, null));
    else radio.sync(station(15, { ...song(4), id: "other" },
                            interrupt === "station" ? "intro" : null, interrupt === "station" ? "fm" : "main"));
    ended();
    assert.deepEqual(audio.plays, ["stop", "withdraw"].includes(interrupt) ? [] : [4]);
  }
});

test("a fresh tune follows live playout, even with an earlier snapshot on screen", async () => {
  const { radio, decodes, starts } = receiver();
  radio.toggleTune();
  radio.sync(station(8, song(1)));
  radio.toggleTune();
  radio.sync(station(18, voice(12, 8)));
  await flush();
  decodes.shift()(speech(12));
  await flush();
  assert.equal(starts[0].offset, 8);
});

test("decode before the transition poll waits for proof, skip and stop never replay it", async () => {
  for (const action of ["natural", "skip", "stop", "switch"]) {
    const { radio, decodes, starts, advance } = receiver();
    let refreshes = 0;
    radio.setOnTrackEnded(() => { refreshes++; });
    radio.sync({ ...station(9, null), state: "off_schedule" });
    radio.sync(station(12, voice(4, 2)));
    await flush();
    advance(2.05);
    decodes.shift()(speech(4));
    await flush();
    assert.equal(refreshes, 1);
    assert.equal(starts.length, 0);
    if (action === "stop") radio.stop();
    else radio.sync(station(14.1, song(0.1), action === "skip" ? null : "intro",
                            action === "switch" ? "elsewhere" : "main"));
    await flush();
    assert.equal(starts.length, action === "natural" ? 1 : 0);
    if (action === "natural") {
      assert.ok(starts[0].offset < 1);
      starts[0].source.onended();
    }
  }
});

test("buffer a short panel reply only while active and require the matching natural end", async () => {
  for (const outcome of ["finished", "withdrawn", "previous-withdrawn"]) {
    const urls = [];
    const { radio, decodes, starts, audio, advance } = receiver({
      fetch: async url => {
        urls.push(url);
        return { ok: true, arrayBuffer: async () => new ArrayBuffer(8) };
      },
    });
    radio.sync(station(10, null));
    radio.sync(station(14, voice(5, 4)));
    await flush();
    decodes.shift()(speech(5));
    await flush();
    advance(1);
    const reply = station(15, { ...voice(2, 0), id: "reply", remaining: 2,
                              is_panel: true, audio_url: "/voice/voice_reply002.mp3" }, "intro");
    assert.equal(radio.sync(reply), "deferred");
    assert.equal(radio.sync(reply), "deferred");
    assert.deepEqual(urls, ["/voice/voice_sample01.mp3", "/voice/voice_reply002.mp3"]);
    advance(2);
    const proof = outcome === "finished" ? ["reply", "intro"] : outcome === "previous-withdrawn" ? ["reply"] : [];
    const next = station(17, { ...song(0), remaining: 30 }, proof);
    radio.sync(next);
    if (outcome === "finished") {
      starts[0].source.onended();
      await flush();
      decodes.shift()(speech(2));
      await flush();
      assert.ok(starts[1].offset < 1);
      advance(0.4);
      starts[1].source.onended();
      assert.deepEqual(audio.plays, [0.4]);
    } else {
      assert.deepEqual(audio.plays, [0]);
      assert.equal(starts.length, 1);
      assert.equal(decodes.length, 0);
    }
    assert.equal(urls.length, 2);
  }
});

test("a short reply that is ending stays buffered until both voices have finished", async () => {
  for (const outcome of ["ready", "local-first", "withdrawn", "timeout", "stop"]) {
    let signal, reads = 0;
    const r = timedReceiver({ fetch: async (url, opts) => {
      if (url.includes("reply")) { signal = opts.signal; ++reads; }
      return { ok: true, arrayBuffer: async () => new ArrayBuffer(8) };
    } });
    r.radio.sync(station(10, null));
    r.radio.sync(station(14, voice(5, 4)));
    await flush();
    r.decodes.shift()(speech(5));
    await flush();
    r.advance(1);
    const reply = station(15, { ...voice(2, 0), id: "reply", remaining: 2, ends_at: 17,
                                is_panel: true, audio_url: "/voice/voice_reply002.mp3" }, "intro");
    assert.equal(r.radio.sync(reply), "deferred");
    await flush();
    r.advance(2);
    const gap = { ...station(17, null, "intro"), ending_voice_id: "reply" };
    assert.equal(r.radio.sync(gap), "deferred");
    assert.ok(!signal.aborted);
    if (outcome !== "ready") {
      r.starts[0].source.onended();
      await flush();
      assert.equal(r.decodes.length, 0, "no playback from an ending marker");
      r.radio.sync(gap);
    }
    if (outcome === "timeout" || outcome === "stop") {
      if (outcome === "timeout") r.fire(12000);
      else r.radio.stop();
      assert.ok(signal.aborted);
    }
    const allowed = outcome === "ready" || outcome === "local-first";
    r.radio.sync(station(18, song(0), outcome === "withdrawn" ? [] : ["reply", "intro"]));
    if (outcome === "ready") r.starts[0].source.onended();
    await flush();
    assert.equal(r.decodes.length, allowed ? 1 : 0, outcome);
    if (allowed) {
      r.decodes.shift()(speech(2));
      await flush();
      assert.ok(r.starts[1].offset < 1);
      assert.equal(reads, 1);
    } else assert.ok(signal.aborted);
    r.radio.stop();
  }
});

test("a late question decode cannot rearm the deadline for an unconfirmed reply", async () => {
  let signal;
  const r = timedReceiver({ fetch: async (url, opts) => {
    if (url.includes("reply")) signal = opts.signal;
    return { ok: true, arrayBuffer: async () => new ArrayBuffer(8) };
  } });
  r.radio.sync(station(10, null));
  r.radio.sync(station(14, voice(5, 4)));
  await flush();
  const decode = r.decodes.shift();
  r.advance(1);
  const reply = station(15, { ...voice(2, 0), id: "reply", remaining: 2, ends_at: 17,
                              is_panel: true, audio_url: "/voice/voice_reply002.mp3" }, "intro");
  assert.equal(r.radio.sync(reply), "deferred");
  await flush();
  r.advance(2);
  assert.equal(r.radio.sync({ ...station(17, null, "intro"), ending_voice_id: "reply" }), "deferred");
  r.advance(10.1);
  r.fire(12100);
  const deadline = [...r.timers.keys()].find(fn => r.timers.get(fn) === 12000);
  assert.ok(deadline);
  decode(speech(5));
  await flush();
  assert.equal(r.starts.length, 0);
  assert.ok(r.timers.has(deadline));
  r.fire(12000);
  assert.ok(signal.aborted);
  r.radio.stop();
});

test("a failed attempt preserves the opening and a resumed decoder renews the tail timer", async () => {
  let requests = 0;
  const timers = new Map();
  const { radio, decodes, starts, advance } = receiver({
    fetch: async () => ({ ok: ++requests > 1, arrayBuffer: async () => new ArrayBuffer(1) }),
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  });
  radio.sync(station(9, null));
  radio.sync(station(10, voice(5, 0)));
  await flush();
  advance(4);
  const [retry] = timers.keys();
  retry();
  await flush();
  assert.equal(requests, 2);
  radio.sync(station(14, voice(5, 4)));
  await flush();
  advance(1);
  radio.sync(station(15, { ...song(0), remaining: 30 }, "intro"));
  const before = Array.from(timers.keys());
  advance(10);
  decodes.shift()(speech(5));
  await flush();
  assert.ok(starts[0].offset < 1);
  assert.equal(before.length, 1);
  assert.ok(!timers.has(before[0]));
  assert.equal(timers.size, 1);
  starts[0].source.onended();
  assert.equal(timers.size, 0);
});

test("an automatic resync in trailing silence leaves completed speech alone", async () => {
  const { radio, starts, decodes, advance } = receiver();
  radio.sync(station(9, null));
  radio.sync(station(10, voice(5, 0)));
  await flush();
  decodes.shift()(speech(5));
  await flush();
  advance(4.3);
  starts[0].source.onended();
  radio.unmuteNow();
  radio.sync(station(14.3, voice(5, 4.3)), 0, { force: true });
  await flush();
  assert.equal(decodes.length, 0);
  assert.equal(starts.length, 1);
});

test("unavailable local weather falls back to its national file only while tuned to that bulletin", async () => {
  for (const outcome of ["recover", "stop", "expire"]) {
    const requests = [];
    const local = "/voice/weather-regional.mp3";
    const fallback = { url: "/voice/weather-national.mp3", restore() { this.restored = true; return true; } };
    let failed;
    const { radio, starts, decodes, advance } = receiver({
      RadioWeather: { nationalFor: seg => seg?.audio_url === local ? fallback : null },
      fetch: async url => {
        requests.push(url);
        if (url === local) return new Promise(resolve => { failed = () => resolve({ ok: false, status: 404 }); });
        return { ok: true, arrayBuffer: async () => new ArrayBuffer(1) };
      },
    });
    radio.sync(station(10, { ...voice(20, 4), kind: "spot", audio_url: local }));
    await flush();
    if (outcome === "stop") radio.toggleTune();
    advance(outcome === "expire" ? 18 : 2);
    failed();
    await flush();
    if (outcome === "recover") {
      assert.deepEqual(requests, [local, fallback.url]);
      assert.ok(fallback.restored);
      decodes.shift()(speech(20));
      await flush();
      assert.equal(starts.length, 1);
      assert.ok(starts[0].offset >= 5.9);
    } else {
      assert.deepEqual(requests, [local]);
      assert.equal(starts.length, 0);
    }
  }
});

test("a poll during a late listener's national weather download preserves the original request", async () => {
  const local = "/voice/weather-regional.mp3";
  const national = "/voice/weather-national.mp3";
  const requests = [];
  let current = local;
  let finish;
  const { radio, starts, decodes, advance } = receiver({
    RadioWeather: { nationalFor: seg => seg?.audio_url === local
      ? { url: national, restore() { current = national; return true; } } : null },
    fetch: async url => {
      requests.push(url);
      if (url === local) return { ok: false, status: 404 };
      return new Promise(resolve => {
        finish = () => resolve({ ok: true, arrayBuffer: async () => new ArrayBuffer(1) });
      });
    },
  });
  const poll = elapsed => radio.sync(station(100 + elapsed,
    { ...voice(20, elapsed), kind: "spot", audio_url: current }));
  poll(13.5);
  await flush();
  advance(3);
  poll(16.5);
  await flush();
  assert.deepEqual(requests, [local, national]);
  advance(1);
  finish();
  await flush();
  decodes.shift()(speech(20));
  await flush();
  assert.equal(starts.length, 1);
  assert.ok(Math.abs(starts[0].offset - 17.5) < 0.04);
});

test("an active voice can recover before the next event, but expiry and stopping retire the retry", async () => {
  for (const outcome of ["retry", "stop", "expire", "failed"]) {
    const timers = new Set();
    let attempts = 0;
    const { radio, starts, decodes, advance } = receiver({
      fetch: async () => ({ ok: ++attempts > 1 && outcome !== "failed", arrayBuffer: async () => new ArrayBuffer(1) }),
      setTimeout(fn) { timers.add(fn); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    });
    radio.sync(station(9, null));
    radio.sync(station(10, voice(5, 0)));
    await flush();
    assert.equal(timers.size, 1);
    if (outcome === "stop") radio.toggleTune();
    advance(outcome === "expire" ? 5.1 : 0.3);
    for (const fn of [...timers]) { timers.delete(fn); fn(); }
    await flush();
    assert.equal(attempts, ["retry", "failed"].includes(outcome) ? 2 : 1);
    assert.equal(timers.size, 0);
    if (outcome === "retry") {
      decodes.shift()(speech(5));
      await flush();
      assert.ok(starts[0].offset < 1);
    } else {
      assert.equal(decodes.length, 0);
    }
  }
});

test("a short adjacent reply retries its own fetch even when the previous voice is past its slot", async () => {
  const timers = new Map();
  let requests = 0;
  const { radio, advance, starts, decodes } = receiver({
    fetch: async () => ({ ok: ++requests !== 2, arrayBuffer: async () => new ArrayBuffer(1) }),
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  });
  radio.sync(station(10, null));
  const intro = station(14, voice(5, 4));
  radio.sync(intro);
  await flush();
  decodes.shift()(speech(5));
  await flush();
  advance(1);
  const reply = station(15, { ...voice(2, 0), id: "reply", remaining: 2,
                            audio_url: "/voice/voice_reply002.mp3" }, "intro");
  radio.sync(reply);
  await flush();
  advance(0.3);
  const retry = [...timers].sort((a, b) => a[1] - b[1])[0][0];
  retry();
  await flush();
  assert.equal(requests, 3);
  radio.sync(intro, 1.3, { force: true });
  advance(1.7);
  radio.sync(station(17, { ...song(0), remaining: 30 }, ["reply", "intro"]));
  starts[0].source.onended();
  await flush();
  decodes.shift()(speech(2));
  await flush();
  assert.equal(starts.length, 2);
  starts[1].source.onended();
  assert.equal(timers.size, 0);
});

const track = (id, details) => ({
  state: "live", playing: { id, kind: "track", elapsed: 2, duration: 120, track: details },
});
const declaredVideo = video => [{ source: "youtube", id: video, video }];
const spotify = id => track(id, { spotify_id: id.repeat(22) });
const apple = id => track(id, { apple_song: id });

function spotifySetup() {
  const events = [];
  let ready;
  const start = receiver({
    SpotifyIframeApi: {
      createController(el, { uri }, done) {
        ready = () => done({
          addListener(event, fn) { if (event === "ready") fn(); },
          seek(position) { events.push(["seek", position]); },
          play() { events.push(["play", uri]); },
          pause() { events.push(["pause"]); },
        });
      },
    },
  });
  return { ...start, events, connect() { ready(); } };
}

test("muting the music cancels an old controller and only the live song can resume", async () => {
  const { radio, mixer, events, connect, advance } = spotifySetup();
  radio.sync(spotify("A"));
  await flush();
  mixer.toggleMute("music");
  connect();
  await flush();
  assert.equal(events.some(([name]) => name === "play"), false);
  radio.sync(spotify("B"));
  advance(6);
  mixer.toggleMute("music");
  await flush();
  connect();
  await flush();
  assert.deepEqual(events.slice(-2), [["seek", 8], ["play", "spotify:track:" + "B".repeat(22)]]);
  mixer.setLevel("music", 0);
  assert.equal(events.at(-1)[0], "pause");
});

function nativeReceiver({ rejectRetry = false, lostRetry = false } = {}) {
  const display = { "listening-status": {}, "np-title": {}, "np-kind": {}, "np-text": {} };
  const calls = [];
  const events = {};
  const r = receiver({ addEventListener(name, fn) { events[name] = fn; }, fetch: async (path, options) => {
    calls.push(path);
    if (path.startsWith("/voice/")) return { ok: true, arrayBuffer: async () => new ArrayBuffer(1) };
    if (rejectRetry && calls.length === 2) return { ok: false };
    if (lostRetry && calls.length === 2) return { ok: true, async json() { throw new TypeError("lost response"); } };
    if (lostRetry && path === "/spotify/sync" && calls.length === 3) return { ok: false };
    const uri = JSON.parse(options.body).uri;
    const attempt_id = "attempt-" + calls.length;
    return { ok: true, json: async () => ({ synced: true, mode: "native", uri, attempt_id }) };
  } }, { display });
  r.radio.setCapabilities({ spotify_soloist: true, local_channel: "main" });
  return { ...r, calls, events };
}

test("a Soloist exit releases the official card without replaying the song on return", async () => {
  const r = nativeReceiver();
  const idle = r.signal();
  const stage = r.elements["spotify-stage"];
  const status = r.elements["listening-status"];
  r.radio.sync(spotify("A"));
  await flush();
  const before = status.textContent;
  const [card] = r.spotifyFrame.children;
  assert.ok(stage.inert && card);
  assert.notEqual(r.signal(), idle);
  assert.equal(r.radio.takeSoloistCheck(), true);
  assert.equal(r.radio.takeSoloistCheck(), false);
  r.radio.sync({ ...spotify("A"), soloist_ended: "other" });
  assert.equal(stage.inert, true);
  r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
  assert.equal(stage.inert, false);
  assert.ok(!stage.hidden && r.elements["spotify-sync-btn"].hidden);
  assert.equal(r.signal(), idle);
  assert.ok(!status.hidden && status.textContent !== before);
  r.radio.onVisible();
  r.radio.sync(spotify("A"));
  await flush();
  assert.equal(r.spotifyFrame.children[0], card);
  assert.equal(r.radio.takeSoloistCheck(), false);
  assert.deepEqual(r.calls, ["/spotify/sync"]);
  r.radio.sync({ state: "live", playing: voice(12, 1) });
  await flush();
  assert.equal(r.spotifyFrame.children.length, 0);
  assert.deepEqual(r.calls, ["/spotify/sync", "/voice/voice_sample01.mp3"]);
  assert.equal(r.decodes.length, 1);
});

test("a confirmed Soloist exit survives automatic recovery until the listener asks to retry", async () => {
  for (const action of ["music", "silent", "mute", "volume", "reconnect", "cache", "refresh"]) {
    const r = nativeReceiver();
    r.radio.sync(spotify("A"));
    await flush();
    if (action === "silent") r.mixer.setLevel("music", 0);
    r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
    const card = r.spotifyFrame.children[0];
    if (action === "music") r.mixer.setLevel("music", 0);
    if (["music", "silent"].includes(action)) r.mixer.setLevel("music", 1);
    if (action === "mute") { r.radio.toggleMute(); r.radio.toggleMute(); }
    if (action === "volume") { r.radio.setVolume(0); r.radio.setVolume(90); }
    if (action === "reconnect") r.radio.stop();
    if (action === "cache") {
      r.events.pagehide({ persisted: true });
      r.events.pageshow({ persisted: true });
    }
    r.radio.sync(spotify("A"), 0, { force: true });
    await flush();
    assert.deepEqual(r.calls, ["/spotify/sync"], action);
    assert.ok(r.radio.soloistEnded("A") && r.spotifyFrame.children.length === 1, action);
    assert.equal(r.elements["spotify-stage"].inert, false, action);
    if (action === "refresh") assert.equal(r.spotifyFrame.children[0], card);
    if (action === "cache") {
      r.radio.toggleTune();
      r.radio.toggleTune();
      r.radio.sync(spotify("A"));
    } else r.listening.select("spotify");
    await flush();
    assert.deepEqual(r.calls, ["/spotify/sync", "/spotify/sync"], action);
    assert.ok(r.elements["spotify-stage"].inert && !r.radio.soloistEnded("A"), action);
  }
});

test("a Soloist exit only suppresses the exact local slot and URI including stage playback", async () => {
  const r = nativeReceiver();
  const stage = { id: "A", spotify_uri: "spotify:track:" + "A".repeat(22), elapsed: 1, duration: 120 };
  const data = { state: "live", stage, channel: { id: "main" } };
  r.radio.sync(data);
  await flush();
  r.radio.sync({ ...data, soloist_ended: "attempt-1" });
  r.radio.sync({ ...data }, 0, { force: true });
  await flush();
  assert.equal(r.elements["spotify-stage"].inert, false);
  assert.deepEqual(r.calls, ["/spotify/sync"]);
  r.radio.sync(spotify("A"));
  await flush();
  r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-2" });
  r.radio.sync(track("B", { spotify_id: "A".repeat(22) }));
  await flush();
  r.radio.sync({ ...track("B", { spotify_id: "A".repeat(22) }), soloist_ended: "attempt-3" });
  r.radio.sync(spotify("B"), 0, { force: true });
  await flush();
  assert.deepEqual(r.calls, Array(4).fill("/spotify/sync"));
  assert.equal(r.elements["spotify-stage"].inert, true);
});

test("a rejected Soloist retry keeps the last confirmed attempt until an exit is observed", async () => {
  const r = nativeReceiver({ rejectRetry: true });
  r.radio.sync(spotify("A"));
  await flush();
  const signal = r.signal();
  const retry = r.radio.syncSoloist();
  r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
  assert.equal(r.elements["spotify-stage"].inert, true);
  assert.equal(await retry, false);
  assert.equal(r.signal(), signal);
  assert.equal(r.radio.takeSoloistCheck(), true);
  r.radio.sync(spotify("A"));
  assert.equal(r.elements["spotify-stage"].inert, true);
  r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
  assert.equal(r.elements["spotify-stage"].inert, false);
  assert.equal(r.radio.soloistEnded("A"), true);
});

test("retrying an ended Soloist waits for a fresh snapshot and only retries that slot once", async () => {
  for (const next of ["A", "B"]) {
    const r = nativeReceiver();
    r.radio.sync(spotify("A"));
    await flush();
    r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
    r.radio.onVisible();
    r.listening.select("spotify");
    await flush();
    assert.deepEqual(r.calls, ["/spotify/sync"]);
    r.radio.sync(spotify(next));
    await flush();
    assert.deepEqual(r.calls, ["/spotify/sync", "/spotify/sync"]);
    assert.ok(r.elements["spotify-stage"].inert);
    assert.ok(r.spotifyFrame.children[0].src.includes(next.repeat(22)));
    r.radio.sync({ ...spotify(next), soloist_ended: "attempt-2" });
    r.radio.sync(spotify(next), 0, { force: true });
    await flush();
    assert.ok(r.radio.soloistEnded(next));
    assert.equal(r.calls.length, 2);
  }
});

test("a denied restart of an ended Soloist leaves the official card usable until an explicit retry", async () => {
  const r = nativeReceiver({ rejectRetry: true });
  r.radio.sync(spotify("A"));
  await flush();
  r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
  const note = r.elements["listening-status"].textContent;
  r.listening.select("spotify");
  await flush();
  assert.equal(r.elements["spotify-stage"].inert, false);
  assert.equal(r.elements["listening-status"].textContent, note);
  r.radio.sync(spotify("A"), 0, { force: true });
  await flush();
  assert.ok(r.radio.soloistEnded("A") && r.spotifyFrame.children.length === 1);
  assert.equal(r.calls.length, 2);
  r.listening.select("spotify");
  await flush();
  assert.deepEqual(r.calls, Array(3).fill("/spotify/sync"));
  assert.equal(r.elements["spotify-stage"].inert, true);
  assert.equal(r.radio.soloistEnded("A"), false);
});

test("a lost Soloist restart response retains stop responsibility through refocus and a refused sync", async () => {
  for (const action of ["stop", "mute", "voice", "choose"]) {
    const r = nativeReceiver({ lostRetry: true });
    const idle = r.signal();
    r.radio.sync(spotify("A"));
    await flush();
    r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
    r.listening.select("spotify");
    await flush();
    r.radio.onVisible();
    r.radio.sync(spotify("A"), 0, { force: true });
    await flush();
    assert.equal(r.signal(), idle);
    assert.deepEqual(r.calls, ["/spotify/sync", "/spotify/sync"]);
    assert.match(r.elements["listening-status"].textContent, /Sync Spotify/);
    if (action === "voice") {
      await r.radio.syncSoloist();
      r.radio.sync({ state: "live", playing: voice(12, 1) });
    } else if (action === "choose") {
      r.listening.select("spotify");
      await flush();
      r.radio.stop();
    } else if (action === "mute") r.radio.toggleMute();
    else r.radio.stop();
    await flush();
    assert.equal(r.calls.filter(x => x === "/spotify/stop").length, 1, action);
    r.radio.stop();
    await flush();
    assert.equal(r.calls.filter(x => x === "/spotify/stop").length, 1, action);
  }
});

test("an earlier Soloist exit cannot settle a manual replacement with a lost response", async () => {
  const r = nativeReceiver({ lostRetry: true });
  const idle = r.signal();
  r.radio.sync({ ...spotify("A"), channel: { id: "main" } });
  await flush();
  assert.notEqual(r.signal(), idle);
  assert.equal(await r.radio.syncSoloist("main"), false);
  assert.deepEqual(r.calls, ["/spotify/sync", "/spotify/sync"]);
  assert.equal(r.signal(), idle);
  assert.equal(r.radio.takeSoloistCheck(), false);
  r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
  assert.equal(r.elements["spotify-stage"].inert, true);
  r.radio.sync({ state: "live", playing: voice(12, 1) });
  await flush();
  assert.equal(r.calls.filter(x => x === "/spotify/stop").length, 1);
});

test("an earlier Soloist exit cannot release a later manual sync or a different recording", async () => {
  const r = nativeReceiver();
  const stage = r.elements["spotify-stage"];
  r.radio.sync(spotify("A"));
  await flush();
  const retry = r.radio.syncSoloist();
  r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
  assert.equal(stage.inert, true);
  await retry;
  r.radio.sync({ ...spotify("A"), soloist_ended: "attempt-1" });
  assert.equal(stage.inert, true);
  r.radio.sync({ ...spotify("B"), soloist_ended: "attempt-2" });
  await flush();
  assert.equal(stage.inert, true);
  assert.ok(r.spotifyFrame.children[0].src.includes("B".repeat(22)));
  r.radio.sync({ ...spotify("B"), soloist_ended: "attempt-2" });
  assert.equal(stage.inert, true);
  r.mixer.setLevel("music", 0);
  r.radio.sync({ ...spotify("B"), soloist_ended: "attempt-3" });
  assert.equal(r.spotifyFrame.children.length, 0);
  assert.equal(stage.hidden, true);
  r.radio.stop();
  assert.deepEqual(r.calls, ["/spotify/sync", "/spotify/sync", "/spotify/sync"]);
});

test("a local fader never sends commands to a paired external Spotify app", async () => {
  const calls = [];
  const { radio, mixer } = receiver({ fetch: async path => { calls.push(path); return { ok: true }; } });
  radio.setCapabilities({ spotify_soloist: true, local_channel: "main" });
  radio.sync(spotify("A"));
  await flush();
  mixer.toggleMute("music");
  mixer.reset();
  await flush();
  assert.deepEqual(calls, ["/spotify/sync"]);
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
  connect();
  await flush();
  assert.deepEqual(events.filter(([action]) => action === "play"),
    [["play", "spotify:track:" + "B".repeat(22)]]);
  radio.setVolume(0);
  assert.deepEqual(events.at(-1), ["pause"]);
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

test("restoring volume does not restart an expired SoundCloud embed", () => {
  const { radio, advance, embed } = receiver();
  radio.setVolume(0);
  const state = track("sc", { soundcloud_url: "https://soundcloud.com/artist/song" });
  state.playing.remaining = 0.1;
  radio.sync(state);
  advance(0.15);
  radio.setVolume(30);
  assert.equal(embed.children.length, 0);
});

test("late Spotify playback events respect zero volume", async () => {
  let listener, playing;
  const { radio } = receiver({
    SpotifyIframeApi: {
      createController(el, opts, ready) {
        ready({
          addListener(event, fn) {
            if (event === "ready") fn();
            if (event === "playback_update") listener = fn;
          },
          pause() { playing = false; },
          play() { playing = true; },
        });
      },
    },
  });
  radio.sync(spotify("A"));
  await flush();
  assert.equal(playing, true);
  radio.setVolume(0);
  assert.equal(playing, false);
  playing = true;
  listener({ data: { isPaused: false } });
  assert.equal(playing, false);
});

test("a delayed Soloist stop completes before the next sync", async () => {
  let release;
  const calls = [];
  const { radio } = receiver({
    fetch: async (path, options) => {
      if (path === "/spotify/stop") await new Promise(resolve => { release = resolve; });
      calls.push([path, JSON.parse(options.body).key]);
      return { ok: true };
    },
  });
  radio.setCapabilities({ spotify_soloist: true, local_channel: "main" });
  radio.sync(spotify("A"));
  await flush();
  radio.setVolume(0);
  radio.setVolume(50);
  await flush();
  release();
  await flush();
  assert.deepEqual(calls, [
    ["/spotify/sync", "seg:A"], ["/spotify/stop", undefined], ["/spotify/sync", "seg:A"],
  ]);
});

test("a pending browser controller cannot take over on a switch to Soloist and back", async () => {
  let connect;
  const played = [];
  const { radio, spotifyFrame } = receiver({
    SpotifyIframeApi: {
      createController(el, { uri }, ready) {
        const frame = mount();
        el.appendChild(frame);
        connect = () => {
          assert.ok(el.children.includes(frame));
          ready({
            addListener(event, fn) { if (event === "ready") fn(); },
            pause() {}, play() { played.push(uri); },
          });
        };
      },
    },
  });
  radio.setCapabilities({ spotify_soloist: true, local_channel: "main" });
  const play = (id, ch) => radio.sync({ ...spotify(id), channel: { id: ch } });
  play("A", "other");
  await flush();
  radio.stop();
  play("B", "main");
  await flush();
  connect();
  await flush();
  assert.equal(spotifyFrame.children.length, 1);
  assert.ok(spotifyFrame.children[0].src.includes("B".repeat(22)));
  assert.deepEqual(played, []);
  radio.stop();
  play("C", "other");
  await flush();
  connect();
  await flush();
  assert.deepEqual(played, ["spotify:track:" + "C".repeat(22)]);
});

test("timed-out Spotify startup can retry without a late controller taking over", async () => {
  const callbacks = [];
  let expire;
  const played = [];
  const { radio } = receiver({
    setTimeout(fn) { expire = fn; },
    clearTimeout() {},
    SpotifyIframeApi: {
      createController(el, { uri }, done) {
        callbacks.push(() => done({
          addListener(event, fn) { if (event === "ready") fn(); },
          play() { played.push(uri); }, pause() {},
        }));
      },
    },
  });
  radio.sync(spotify("A"));
  await flush();
  expire();
  await flush();
  radio.sync(spotify("B"));
  await flush();
  callbacks[1]();
  await flush();
  callbacks[0]();
  await flush();
  assert.deepEqual(played, ["spotify:track:" + "B".repeat(22)]);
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

function videoReceiver(options = {}) {
  const loads = [], seeks = [], stops = [], created = [], destroyed = [];
  let at = 0, loaded = 0, events, reportedVideo, state = -1;
  function signal(data) {
    state = data;
    events.onStateChange({ data });
  }
  const receiverState = receiver({
    ...options.timers,
    location: { origin: "http://localhost" },
    YT: {
      PlayerState: { UNSTARTED: -1, PLAYING: 1, PAUSED: 2, BUFFERING: 3, ENDED: 0 },
      Player: class {
        constructor(el, opts) {
          events = opts.events;
          this.events = events;
          created.push(events);
          if (!options.delayReady) queueMicrotask(events.onReady);
        }
        destroy() { destroyed.push(this.events); }
        isMuted() { return this.muted === true; }
        mute() { this.muted = true; }
        unMute() { this.muted = false; }
        loadVideoById({ startSeconds }) { loads.push(startSeconds); }
        stopVideo() { stops.push(at); }
        getCurrentTime() { return at; }
        getVideoLoadedFraction() { return loaded; }
        getPlayerState() { return state; }
        getVideoData() { return { video_id: reportedVideo }; }
        seekTo(seconds, ahead) {
          seeks.push([seconds, ahead]);
          // Some players post a second state change after accepting a seek.
          for (const data of options.seekEvents || [1]) signal(data);
        }
      },
    },
  }, options);
  return {
    ...receiverState, loads, seeks, stops, created, destroyed,
    ready() { events.onReady(); },
    playing(seconds) { at = seconds; signal(1); },
    buffer() { signal(3); },
    loaded(fraction) { loaded = fraction; },
    unstarted() { signal(-1); },
    cued() { signal(5); },
    reportVideo(id) { reportedVideo = id; },
    pause() { signal(2); },
    ended() { signal(0); },
    blocked() { events.onAutoplayBlocked(); },
    position(seconds) { at = seconds; },
    failed(data = 5) { events.onError({ data }); },
    get events() { return events; },
  };
}

function viewReceiver(t, opts = {}) {
  let top = 0;
  let width = 360;
  const handlers = new Set();
  const stage = { ...mount(), getBoundingClientRect: () => ({
    width, height: 200, left: 10, right: 10 + width, top, bottom: top + 200,
  }) };
  const r = videoReceiver({
    display: { "yt-stage": stage, "listening-status": {}, "np-title": {}, "np-kind": {}, "np-text": {} },
    document: {
      addEventListener(name, fn) { if (name === "visibilitychange") handlers.add(fn); },
      removeEventListener(name, fn) { if (name === "visibilitychange") handlers.delete(fn); },
    },
    visibility: "visible", ...opts,
    timers: { innerWidth: 390, innerHeight: 700, ...opts.timers },
  });
  t.after(() => r.radio.stop());
  return { ...r, move(y) { top = y; }, resize(w) { width = w; }, hide() {
    r.browser.document.visibilityState = "hidden";
    for (const fn of [...handlers]) fn();
  }, show() {
    r.browser.document.visibilityState = "visible";
    for (const fn of [...handlers]) fn();
    r.radio.onVisible();
  } };
}

const onScreenSong = () => ({ source: "youtube", video: "X".repeat(11), title: "Wake Up" });

// The station's own clock: a twelve-second introduction, then a song.
const songSlot = { id: "opening-song", kind: "track", started_at: 112, ends_at: 292, duration: 180 };
const introducedAt = now => ({
  state: "live", channel: { id: "main" }, now, up_next: [{ id: songSlot.id, kind: "track" }],
  playing: { ...voice(12, now - 100), started_at: 100, ends_at: 112, remaining: 112 - now },
});
const songAt = now => ({
  state: "live", channel: { id: "main" }, now, up_next: [],
  playing: { ...songSlot, elapsed: now - 112, remaining: 292 - now, track: onScreenSong() },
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
const nextLine = (now, duration, startedAt = now) => ({
  state: "live", channel: { id: "main" }, now, up_next: [],
  playing: { ...voice(duration, now - startedAt), id: "next-line", started_at: startedAt,
    ends_at: startedAt + duration, remaining: startedAt + duration - now },
});
const pauseAt = now => ({ state: "waiting", channel: { id: "main" }, now, playing: null, up_next: [] });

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

function timedVideoView(t) {
  const timers = new Map();
  const r = viewReceiver(t, { timers: {
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  } });
  // Snapshot callbacks too, so tests can fire a late callback after cancellation.
  function until(ms) {
    const due = [...timers].filter(([, delay]) => delay <= ms);
    return async () => {
      r.advance(ms / 1000);
      for (const [fn] of due) {
        timers.delete(fn);
        fn();
      }
      await flush();
    };
  }
  return { ...r, until };
}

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

test("Spotify expires during startup without leaving the previous song playing", async () => {
  const { radio, events, connect, advance } = spotifySetup();
  radio.sync(spotify("A"));
  await flush();
  connect();
  await flush();
  assert.equal(events.at(-1)[0], "play");
  const next = spotify("B");
  next.playing.remaining = 0.1;
  radio.sync(next);
  advance(0.25);
  await flush();
  assert.deepEqual(events.at(-1), ["pause"]);
});

test("an expired Spotify API failure hides the stage instead of leaving an idle player", async () => {
  const stage = mount();
  let fail;
  const { radio, advance } = receiver({
    document: {
      getElementById: id => id === "spotify-stage" ? stage : null,
      createElement: mount,
      head: { appendChild(tag) { fail = tag.onerror; } },
    },
  });
  const song = spotify("A");
  song.playing.remaining = 0.1;
  radio.sync(song);
  assert.equal(stage.hidden, false);
  advance(0.25);
  fail();
  await flush();
  assert.equal(stage.hidden, true);
});

async function finishingVoice(overrides) {
  const r = receiver(overrides);
  r.radio.sync({ state: "live", playing: voice(8, 0), up_next: [{ kind: "track" }] });
  await flush();
  r.decodes.shift()(speech(8));
  await flush();
  r.advance(5);
  r.next = { state: "live", playing: { ...song(1), remaining: 7 }, stage: stage(2) };
  assert.equal(r.radio.shouldDefer(r.next), true);
  r.displays = [];
  r.radio.setOnPendingFlushed((snapshot, drift) => r.displays.push({ snapshot, drift }));
  r.radio.sync(r.next);
  return r;
}

test("Stop during the voice outro leaves Tune In the latest song, without playing it on Stop", async () => {
  const { radio, next, displays, audio, advance, starts } = await finishingVoice();
  advance(0.5);
  assert.equal(radio.toggleTune(), false);
  assert.deepEqual(audio.plays, []);
  assert.deepEqual(displays, [{ snapshot: next, drift: 0.5 }]);
  assert.equal(radio.toggleTune(), true);
  radio.sync(displays[0].snapshot, displays[0].drift);
  assert.deepEqual(audio.plays, [1.5]);
  assert.equal(starts.length, 1);
  radio.stop();
});

test("unmute during an outro advances the card, stage and song together at live offsets", async () => {
  const { radio, next, displays, audio, video, advance } = await finishingVoice();
  assert.deepEqual(video.plays, []);
  advance(0.75);
  radio.unmuteNow();
  assert.deepEqual(displays, [{ snapshot: next, drift: 0.75 }]);
  assert.deepEqual(video.plays, [2.75]);
  assert.deepEqual(audio.plays, [1.75]);
  radio.stop();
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

test("a deferred song that expired while suspended retires the previous video and requests one poll", async () => {
  const { radio, decodes, video, advance, audio } = receiver();
  radio.sync({ state: "live", playing: voice(8, 0), stage: stage(1) });
  await flush();
  decodes.shift()(speech(8));
  await flush();
  advance(5);
  let ended = 0, displayed = 0;
  radio.setOnPendingFlushed(() => { displayed++; });
  radio.setOnTrackEnded(() => { ended++; });
  const next = { state: "live", playing: { ...song(4), remaining: 0.25 } };
  assert.equal(radio.shouldDefer(next), true);
  radio.sync(next);
  advance(0.5);
  radio.unmuteNow();
  radio.unmuteNow();
  assert.equal(displayed, 0);
  assert.equal(ended, 1);
  assert.equal(video.hidden, true);
  assert.deepEqual(audio.plays, []);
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

const nextId = "a".repeat(64);
const beforeVoice = (id = nextId, channel = "main") => ({
  state: "live", channel: { id: channel }, playing: { ...song(150), remaining: 15 }, next_voice_id: id,
});
const liveVoice = buffer_key => ({
  state: "live", channel: { id: "main" }, playing: { ...voice(10, 0), id: nextId, buffer_key },
});

async function encryptedIntro() {
  const key = await webcrypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, true, ["encrypt"]);
  const iv = webcrypto.getRandomValues(new Uint8Array(12));
  const additionalData = new TextEncoder().encode(`main/${nextId}`);
  const bytes = new TextEncoder().encode("the broadcast intro");
  const cipher = await webcrypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData }, key, bytes);
  const raw = await webcrypto.subtle.exportKey("raw", key);
  const wire = new Uint8Array([...iv, ...new Uint8Array(cipher)]).buffer;
  return { key: Buffer.from(raw).toString("hex"), wire };
}

test("one advance transfer and no decode until live playout releases this segment", async () => {
  const { key, wire } = await encryptedIntro();
  const requests = [];
  let decoded;
  const ready = new Promise(resolve => { decoded = resolve; });
  const { radio, decodes, starts } = receiver({
    crypto: webcrypto, TextEncoder,
    async fetch(url) { requests.push(url); return { ok: true, arrayBuffer: async () => wire }; },
  }, { onDecode: decoded });
  radio.sync(beforeVoice());
  await flush();
  radio.sync(beforeVoice());
  assert.deepEqual(requests, [`/voice-buffer/${nextId}?ch=main`]);
  assert.equal(decodes.length, 0);
  radio.sync(liveVoice(key));
  radio.sync(liveVoice(key));
  assert.equal(Buffer.from(await ready).toString(), "the broadcast intro");
  assert.equal(decodes.length, 1);
  decodes[0](speech(10));
  await flush();
  assert.equal(starts.length, 1);
  assert.equal(requests.length, 1);
});

test("corrupt or unconfirmed buffers fall back to one ordinary live fetch", async () => {
  for (const key of [undefined, "b".repeat(64)]) {
    const { wire } = await encryptedIntro();
    const requests = [];
    let decoded;
    const ready = new Promise(resolve => { decoded = resolve; });
    const { radio } = receiver({
      crypto: webcrypto, TextEncoder,
      async fetch(url) {
        requests.push(url);
        return { ok: true, arrayBuffer: async () => url.startsWith("/voice/") ? new ArrayBuffer(3) : wire };
      },
    }, { onDecode: decoded });
    radio.sync(beforeVoice());
    await flush();
    radio.sync(liveVoice(key));
    assert.equal((await ready).byteLength, 3);
    assert.deepEqual(requests, [`/voice-buffer/${nextId}?ch=main`, voice(10, 0).audio_url]);
  }
});

test("replacement, channel change, mute and tune out retire pending voice downloads", async () => {
  const requests = [];
  const { radio, decodes } = receiver({
    crypto: webcrypto,
    fetch(url, { signal }) {
      return new Promise(resolve => requests.push({ url, signal, resolve }));
    },
  });
  const other = "c".repeat(64);
  radio.sync(beforeVoice());
  radio.sync(beforeVoice(other));
  assert.equal(requests[0].signal.aborted, true);
  radio.sync(beforeVoice(other, "cinema"));
  assert.equal(requests[1].signal.aborted, true);
  assert.equal(requests[2].url, `/voice-buffer/${other}?ch=cinema`);
  radio.toggleMute();
  assert.equal(requests[2].signal.aborted, true);
  radio.sync(beforeVoice());
  assert.equal(requests.length, 3);
  radio.toggleMute();
  radio.sync(beforeVoice());
  radio.toggleTune();
  assert.equal(requests[3].signal.aborted, true);
  for (const request of requests) request.resolve({ ok: true, arrayBuffer: async () => new ArrayBuffer(40) });
  await flush();
  assert.equal(decodes.length, 0);
});

test("buffering respects data saver and never fetches arbitrary or unconfirmed URLs", async () => {
  for (const overrides of [{}, { crypto: webcrypto, navigator: { connection: { saveData: true } } }]) {
    const calls = [];
    const { radio } = receiver({ ...overrides, fetch: async url => { calls.push(url); return { ok: false }; } });
    radio.sync(beforeVoice());
    radio.sync(beforeVoice("https://example.invalid/file"));
    await flush();
    assert.deepEqual(calls, []);
  }
});

test("an end poll before the station clock advances retains only the matching next voice", async () => {
  const { key, wire } = await encryptedIntro();
  const requests = [];
  let decoded;
  const ready = new Promise(resolve => { decoded = resolve; });
  const { radio, advance, decodes } = receiver({
    crypto: webcrypto, TextEncoder,
    async fetch(url) { requests.push(url); return { ok: true, arrayBuffer: async () => wire }; },
  }, { onDecode: decoded });
  const next = [{ id: nextId, kind: "voice" }];
  radio.sync({ ...beforeVoice(), up_next: next });
  await flush();
  advance(15);
  radio.sync({ state: "live", channel: { id: "main" }, playing: { ...song(165), remaining: 0 }, up_next: next });
  radio.sync({ state: "waiting", channel: { id: "main" }, playing: null, up_next: next });
  assert.equal(decodes.length, 0);
  radio.sync(liveVoice(key));
  assert.equal(Buffer.from(await ready).toString(), "the broadcast intro");
  assert.deepEqual(requests, [`/voice-buffer/${nextId}?ch=main`]);
});

function deferredSpotify() {
  const events = [];
  const handlers = {};
  let loaded;
  let ready = false;
  const r = receiver({
    SpotifyIframeApi: {
      createController(_mount, { uri }, done) {
        loaded = uri;
        done({
          addListener(event, callback) { handlers[event] = callback; },
          loadUri(next) { loaded = next; },
          seek(offset) { events.push(["seek", offset]); },
          play() { events.push([ready ? "play" : "too early", loaded]); },
          pause() { events.push(["pause"]); },
        });
      },
    },
  });
  return { ...r, events, handlers, activate() { ready = true; handlers.ready?.(); } };
}

test("Spotify waits for embed readiness and plays only the latest live track", async () => {
  const { radio, events, activate, advance } = deferredSpotify();
  radio.sync(spotify("A"));
  await flush();
  radio.sync(spotify("B"));
  await flush();
  assert.deepEqual(events, [["pause"]]);
  advance(3);
  activate();
  await flush();
  assert.deepEqual(events, [["pause"], ["seek", 5], ["play", "spotify:track:" + "B".repeat(22)]]);
  radio.sync(spotify("B"));
  activate();
  await flush();
  assert.equal(events.filter(([action]) => action === "play").length, 1);
});

test("Spotify ready after mute, tune-out or the track boundary cannot start audio", async () => {
  for (const retire of [
    ({ radio }) => radio.setVolume(0),
    ({ radio }) => radio.toggleTune(),
    ({ advance }) => advance(119),
    ({ radio }) => radio.sync({ state: "live", playing: song(1) }),
  ]) {
    const state = deferredSpotify();
    state.radio.sync(spotify("A"));
    await flush();
    retire(state);
    state.activate();
    await flush();
    assert.deepEqual(state.events.filter(([action]) => action !== "pause"), []);
  }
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

function soundCloudSetup() {
  const instances = [];
  const Widget = element => {
    const events = [];
    const handlers = {};
    instances.push({ element, events, handlers });
    return {
      bind(name, fn) { handlers[name] = fn; },
      unbind(name) { delete handlers[name]; },
      setVolume(value) { events.push(["volume", value]); },
      seekTo(offset) { events.push(["seek", offset]); },
      play() { events.push(["play"]); },
      pause() { events.push(["pause"]); },
    };
  };
  Widget.Events = {
    READY: "ready", PLAY_PROGRESS: "progress", PAUSE: "pause", FINISH: "finish", ERROR: "error",
  };
  const r = receiver({ SC: { Widget } });
  return { ...r, instances };
}

const soundCloud = name => track(name, { soundcloud_url: "https://soundcloud.com/band/" + name });

test("music fader combines with master at provider startup and while playing", async () => {
  const { radio, mixer, instances } = soundCloudSetup();
  radio.setVolume(80);
  radio.sync(soundCloud("first"));
  mixer.setLevel("music", 50);
  await flush();
  const { handlers, events } = instances[0];
  handlers.ready();
  assert.deepEqual(events[0], ["volume", 40]);
  mixer.toggleMute("music");
  assert.deepEqual(events.at(-1), ["volume", 0]);
  radio.setVolume(90);
  assert.deepEqual(events.at(-1), ["volume", 0]);
  mixer.toggleMute("music");
  assert.deepEqual(events.at(-1), ["volume", 45]);
  assert.equal(instances.length, 1);
});

test("SoundCloud starts at the live millisecond offset once the widget is ready", async () => {
  const { radio, advance, instances, embed } = soundCloudSetup();
  radio.setVolume(65);
  radio.sync(soundCloud("first"));
  await flush();
  assert.equal(instances.length, 1);
  const { element, handlers, events } = instances[0];
  assert.equal(element, embed.children[0]);
  assert.deepEqual(events, []);
  advance(1.25);
  handlers.ready();
  handlers.ready?.();
  assert.deepEqual(events, [["volume", 65], ["seek", 3250], ["play"]]);
  radio.setVolume(18);
  assert.deepEqual(events.at(-1), ["volume", 18]);
  radio.toggleMute();
  assert.deepEqual(events.at(-1), ["pause"]);
  assert.equal(embed.children.length, 0);
});

test("late SoundCloud ready cannot start a previous selection or an expired song", async () => {
  for (const cancel of [
    ({ radio }) => radio.sync(soundCloud("second")),
    ({ radio }) => radio.sync(apple("111")),
    ({ radio }) => radio.toggleTune(),
    ({ radio }) => radio.setVolume(0),
    ({ advance }) => advance(120),
  ]) {
    const state = soundCloudSetup();
    state.radio.sync(soundCloud("first"));
    await flush();
    const first = state.instances[0];
    assert.ok(first);
    const ready = first.handlers.ready;
    cancel(state);
    await flush();
    ready();
    assert.ok(!first.events.some(([method]) => method === "play"));
  }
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

test("SoundCloud waits for the script before exposing a live iframe", async () => {
  let api;
  const embed = mount();
  const { radio } = receiver({
    document: {
      getElementById(id) { return id === "embed-stage" ? embed : null; },
      createElement: mount,
      head: { appendChild(script) { api = script; } },
    },
  });
  radio.sync(soundCloud("first"));
  await flush();
  assert.equal(embed.children.length, 0);
  radio.sync(soundCloud("second"));
  api.onerror();
  await flush();
  assert.equal(embed.children.length, 1);
  assert.match(decodeURIComponent(embed.children[0].src), /band\/second/);
});

test("an unavailable Spotify SDK replaces the previous manual card without another timeout", async () => {
  const frame = mount();
  const scripts = [];
  const { radio } = receiver({
    document: {
      getElementById(id) {
        if (id === "spotify-player") return frame;
        if (id === "spotify-stage") return mount();
        return null;
      },
      head: { appendChild(script) { scripts.push(script); } },
      createElement: mount,
    },
  });
  radio.sync(spotify("A"));
  scripts[0].onerror();
  await flush();
  assert.ok(frame.children[0].src.includes("A".repeat(22)));
  radio.sync(spotify("B"));
  assert.equal(frame.children.length, 0);
  await flush();
  assert.ok(frame.children[0].src.includes("B".repeat(22)));
  assert.equal(scripts.length, 1);
  radio.toggleTune();
  assert.equal(frame.children.length, 0);
});

test("Spotify confirms only the current URI and disposes each superseded controller", async () => {
  const controllers = [];
  const { radio, signal, advance } = receiver({
    SpotifyIframeApi: {
      createController(el, { uri }, ready) {
        const handlers = {};
        const record = { uri, handlers, destroyed: false, played: false };
        controllers.push(record);
        ready({
          addListener(event, fn) { handlers[event] = fn; },
          play() { record.played = true; }, pause() { record.played = false; },
          destroy() { record.destroyed = true; },
        });
      },
    },
  });
  const silent = signal();
  radio.sync(spotify("A"));
  await flush();
  const a = controllers[0];
  a.handlers.ready();
  await flush();
  assert.equal(signal(), silent);
  a.handlers.playback_started({ data: { playingURI: a.uri } });
  assert.notEqual(signal(), silent);
  radio.sync(spotify("B"));
  await flush();
  const b = controllers[1];
  assert.ok(a.destroyed && !a.played);
  b.handlers.playback_update({ data: { playingURI: a.uri, isPaused: false } });
  a.handlers.playback_started({ data: { playingURI: a.uri } });
  assert.equal(signal(), silent);
  advance(119);
  b.handlers.ready();
  await flush();
  assert.ok(b.destroyed && !b.played);
});

test("Soloist only signals synchronization after success for the selected URI", async () => {
  const current = "spotify:track:" + "A".repeat(22);
  for (const result of [
    { ok: false, status: 503 },
    { ok: true, json: async () => ({ synced: false, uri: current }) },
    { ok: true, json: async () => ({ synced: true, uri: "other" }) },
    { ok: true, json: async () => ({ synced: true, uri: current }) },
  ]) {
    const { radio, signal } = receiver({ fetch: async () => result });
    radio.setCapabilities({ spotify_soloist: true });
    const silent = signal();
    radio.sync(spotify("A"));
    assert.equal(signal(), silent);
    await flush();
    const info = await result.json?.();
    assert.equal(signal() !== silent, Boolean(info?.synced && info.uri === current));
    radio.stop();
  }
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
    SpotifyIframeApi: { createController(el, { uri }, ready) {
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

test("a fallback error after airtime retains the sealed next intro for its scheduled handoff", async () => {
  const { key, wire } = await encryptedIntro();
  const requests = [];
  let events, decoded;
  const ready = new Promise(resolve => { decoded = resolve; });
  const { radio, advance, decodes } = receiver({
    crypto: webcrypto, TextEncoder, location: { origin: "http://localhost" },
    async fetch(url) { requests.push(url); return { ok: true, arrayBuffer: async () => wire }; },
    YT: { Player: class {
      constructor(el, options) { events = options.events; }
      loadVideoById() {}
      stopVideo() {}
    } },
  }, { onDecode: decoded });
  const snapshot = track("short", { apple_song: "123", alternatives: declaredVideo("a".repeat(11)) });
  snapshot.playing.remaining = 0.25;
  radio.sync({ ...beforeVoice(), ...snapshot, up_next: [{ id: nextId, kind: "voice" }] });
  await flush();
  events.onReady();
  await flush();
  advance(0.5);
  events.onError({ data: 150 });
  assert.equal(decodes.length, 0);
  radio.sync(liveVoice(key));
  assert.equal(Buffer.from(await ready).toString(), "the broadcast intro");
  assert.deepEqual(requests, [`/voice-buffer/${nextId}?ch=main`]);
  radio.stop();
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

test("SoundCloud retires an active widget when progress reaches the broadcast cut", async () => {
  const { radio, signal, instances, advance } = soundCloudSetup();
  const idle = signal();
  radio.sync(soundCloud("first"));
  await flush();
  const { handlers, events } = instances[0];
  handlers.ready();
  handlers.progress();
  assert.notEqual(signal(), idle);
  advance(118);
  handlers.progress();
  assert.deepEqual(events.at(-1), ["pause"]);
  assert.equal(signal(), idle);
});

test("Spotify clears a confirmed signal on a late pause at the broadcast cut", async () => {
  const { radio, signal, handlers, activate, advance } = deferredSpotify();
  const idle = signal();
  const playingURI = "spotify:track:" + "A".repeat(22);
  radio.sync(spotify("A"));
  await flush();
  activate();
  await flush();
  handlers.playback_started({ data: { playingURI } });
  assert.notEqual(signal(), idle);
  advance(118);
  handlers.playback_update({ data: { playingURI, isPaused: true } });
  assert.equal(signal(), idle);
});

test("only analysed samples drive the decibel meter and LEDs", async () => {
  const { radio, decodes, readMeter } = receiver({
    SpotifyIframeApi: {
      createController(el, options, done) { done({ play() {}, pause() {}, seek() {} }); },
    },
  });
  radio.sync({ state: "live", playing: voice(16, 0) });
  await flush();
  decodes.shift()(speech(16));
  await flush();
  assert.equal(readMeter(0.001).value, "-60 dBFS");
  assert.equal(readMeter(0.00001).value, "-100 dBFS");
  assert.equal(readMeter(0.5).value, "-6 dBFS");
  assert.equal(readMeter(0).value, "−∞ dBFS");
  assert.ok(readMeter(0.5).lit > 0);
  radio.sync(spotify("A"));
  await flush();
  for (const volume of [25, 100]) {
    radio.setVolume(volume);
    assert.deepEqual(readMeter(0.9), { mode: "VU IDLE", value: "—", lit: 0 });
  }
  radio.toggleTune();
  assert.deepEqual(readMeter(0.6), { mode: "VU OFF", value: "—", lit: 0 });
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

function tabSession(saved, options = {}) {
  const listeners = {};
  const history = {
    state: saved, replaceState(next) { this.state = next; },
  };
  const args = {
    history,
    sessionStorage: options.sessionStorage,
    performance: { now: () => 0, getEntriesByType: () => [{ type: options.type || "navigate" }] },
    addEventListener(name, fn) { listeners[name] = fn; },
  };
  return { ...receiver(args, { tune: false, discarded: options.discarded }), history, listeners };
}

test("reloads keep the listener's controls and request live audio without replaying a stale item", async () => {
  const first = tabSession({ custom: "same history entry" });
  assert.equal(first.radio.isTuned(), false);
  first.radio.toggleTune();
  first.radio.setVolume(31);
  first.radio.toggleMute();
  first.listeners.pagehide({ persisted: false });
  const saved = first.history.state;
  assert.equal(saved.custom, "same history entry");
  assert.deepEqual({ ...saved.radioListening }, { tuned: true, volume: 0.31, muted: true });
  assert.equal(tabSession(saved).radio.isTuned(), false);
  for (const options of [{ type: "reload" }, { type: "back_forward" }, { discarded: true }]) {
    const tab = tabSession(saved, options);
    assert.equal(tab.radio.isTuned(), true);
    assert.equal(tab.radio.toggleMute(), false);
    assert.deepEqual(tab.starts, []);
    tab.radio.sync({ state: "live", playing: voice(40, 16) });
    await flush();
    tab.decodes.shift()(speech(40));
    await flush();
    assert.equal(tab.starts.length, 1);
    assert.equal(tab.starts[0].offset, 16);
    tab.radio.toggleTune();
    const stopped = tabSession(tab.history.state, options);
    assert.equal(stopped.radio.isTuned(), false);
    stopped.radio.toggleTune();
    assert.deepEqual({ ...stopped.history.state.radioListening }, { tuned: true, volume: 0.31, muted: false });
  }
});

test("returning to a tab with running audio does not restart it", async () => {
  const tab = tabSession(null);
  tab.radio.toggleTune();
  tab.radio.sync({ state: "live", playing: voice(40, 4) });
  await flush();
  tab.decodes.shift()(speech(40));
  await flush();
  tab.radio.onVisible();
  tab.radio.sync({ state: "live", playing: voice(40, 16) });
  await flush();
  assert.equal(tab.decodes.length, 0);
  assert.equal(tab.starts.length, 1);
  tab.listeners.pagehide({ persisted: true });
  assert.equal(tab.radio.isTuned(), false);
  tab.listeners.pageshow({ persisted: true });
  assert.equal(tab.radio.isTuned(), true);
  assert.equal(tab.starts.length, 1);
  tab.radio.sync({ state: "live", playing: voice(40, 23) });
  await flush();
  assert.equal(tab.decodes.length, 0, "the same tab reuses its decoded speech");
  assert.deepEqual(tab.starts.map(s => s.offset), [4, 23]);
  tab.radio.toggleTune();
  tab.listeners.pagehide({ persisted: true });
  tab.listeners.pageshow({ persisted: true });
  assert.equal(tab.radio.isTuned(), false);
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

test("a slow media start advances its playhead and a stalled overlay leaves live speech running", async () => {
  const r = receiver();
  let finish;
  r.audio.play = () => new Promise(resolve => { finish = resolve; });
  r.radio.sync({ state: "live", playing: song(4) });
  r.advance(25);
  finish();
  await flush();
  assert.equal(r.audio.currentTime, 29);
  const live = at => ({ state: "live", playing: voice(40, at), stage: stage(at) });
  r.radio.sync(live(6));
  await flush();
  r.decodes.shift()(speech(40));
  await flush();
  r.video.paused = true;
  r.radio.onVisible();
  r.radio.sync(live(24));
  await flush();
  assert.deepEqual(r.video.plays, [6, 24]);
  assert.equal(r.starts.length, 1);
  assert.equal(r.decodes.length, 0);
});

test("returning to a paused provider seeks only when the latest clock still has airtime", async () => {
  let update;
  const seeks = [];
  const sp = receiver({
    SpotifyIframeApi: {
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

test("a fresh reply received while stopped is usable immediately on Tune In", async () => {
  const { radio, decodes, starts } = receiver();
  radio.sync({ state: "live", playing: song(5) });
  radio.onVisible();
  radio.toggleTune();
  const reply = { state: "live", playing: voice(30, 11) };
  radio.sync(reply);
  assert.equal(starts.length, 0);
  radio.toggleTune();
  radio.sync(reply, 1);
  await flush();
  assert.equal(decodes.length, 1);
  decodes.shift()(speech(30));
  await flush();
  assert.deepEqual(starts.map(start => start.offset), [12]);
  radio.stop();
});

test("a restored voice with music next joins live instead of repeating the first sentence", async () => {
  const now = elapsed => ({ state: "live", playing: voice(40, elapsed), up_next: [{ kind: "track" }] });
  const r = tabSession(null);
  r.radio.toggleTune();
  r.radio.sync(now(0));
  await flush();
  r.decodes.shift()(speech(40));
  await flush();
  r.advance(4);
  r.listeners.pagehide({ persisted: true });
  r.listeners.pageshow({ persisted: true });
  r.radio.sync(now(5));
  await flush();
  assert.deepEqual(r.starts.map(s => s.offset), [0, 5]);
  const reload = tabSession(r.history.state, { type: "reload" });
  reload.radio.sync(now(5));
  await flush();
  reload.decodes.shift()(speech(40));
  await flush();
  assert.deepEqual(reload.starts.map(s => s.offset), [5]);
  // Chrome can require a gesture after the first poll has arrived.
  reload.radio.unmuteNow();
  await flush();
  assert.ok(reload.starts.every(s => s.offset >= 5));
  reload.radio.stop();
});

test("the wall clock can outpace a running AudioContext while out of focus", async () => {
  let wall = 0;
  const r = receiver({ performance: { now: () => wall * 1000 } });
  const snap = elapsed => ({ state: "live", playing: voice(60, elapsed) });
  r.radio.sync(snap(6));
  await flush();
  r.decodes.shift()(speech(60));
  await flush();
  r.advance(1);
  wall += 29;
  r.radio.onVisible();
  r.radio.sync(snap(35));
  await flush();
  assert.deepEqual(r.starts.map(s => s.offset), [6, 35]);
  r.advance(6);
  wall += 6;
  r.radio.onVisible();
  r.radio.sync(snap(41));
  await flush();
  assert.deepEqual(r.starts.map(s => s.offset), [6, 35]);
});

test("a stale outro cannot publish a card or start the old song before the return poll", async () => {
  const { radio, displays, audio, video, advance } = await finishingVoice();
  radio.onVisible();
  radio.unmuteNow();
  assert.deepEqual(displays, []);
  assert.deepEqual(audio.plays, []);
  assert.deepEqual(video.plays, []);
  advance(3); // The healthy outro finishes while the live poll is in flight.
  radio.sync({ state: "live", playing: { ...song(23), id: "new" } });
  await flush();
  assert.deepEqual(audio.plays, [23]);
});

test("the old outro timer cannot consume the return poll or autoplay an unsupported live offset", async () => {
  let delayed;
  const r = await finishingVoice({ setTimeout(fn) { delayed = fn; return 1; }, clearTimeout() {} });
  r.advance(35);
  r.radio.onVisible();
  delayed();
  assert.deepEqual(r.displays, []);
  assert.deepEqual(r.audio.plays, []);
  const item = apple("123");
  r.radio.sync({ ...item, playing: { ...item.playing, elapsed: 0 } }, 35);
  assert.doesNotMatch(r.embed.children[0].src, /autoplay=1/);
  r.radio.stop();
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

test("a pending provider unmute uses the next live offset once even on the same song", async () => {
  for (const initialMute of [false, true]) {
    const r = spotifySetup();
    const snap = spotify("A");
    if (initialMute) r.radio.toggleMute();
    r.radio.sync(snap);
    await flush();
    if (!initialMute) {
      r.connect();
      await flush();
    }
    r.radio.onVisible();
    if (!initialMute) r.radio.toggleMute();
    r.radio.toggleMute();
    const count = r.events.length;
    r.radio.sync(snap);
    await flush();
    assert.equal(r.events.length, count);
    r.radio.sync({ ...snap, playing: { ...snap.playing, elapsed: 21 } });
    await flush();
    // Each selection owns a new controller, including a restarted song.
    r.connect();
    await flush();
    r.radio.sync({ ...snap, playing: { ...snap.playing, elapsed: 22 } });
    await flush();
    assert.deepEqual(r.events.slice(count), [["seek", 21], ["play", "spotify:track:" + "A".repeat(22)]]);
    r.radio.stop();
  }
});

test("a stale playback event from an earlier Spotify URI cannot hide a stalled song", async () => {
  let update;
  const seeks = [];
  const r = receiver({ SpotifyIframeApi: {
    createController(el, opts, done) {
      done({
        addListener(name, listener) {
            if (name === "ready") listener();
            if (name === "playback_update") update = listener;
          },
        seek(at) { seeks.push(at); }, play() {}, pause() {}, loadUri() {},
      });
    },
  } });
  r.radio.sync(spotify("A"));
  await flush();
  const songB = spotify("B");
  r.radio.sync(songB);
  await flush();
  update({ data: { isPaused: true, playingURI: "spotify:track:" + "B".repeat(22) } });
  update({ data: { isPaused: false, playingURI: "spotify:track:" + "A".repeat(22) } });
  r.radio.onVisible();
  r.radio.sync({ ...songB, playing: { ...songB.playing, elapsed: 32 } });
  await flush();
  assert.deepEqual(seeks, [2, 2, 32]);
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

test("a decode spanning focus waits for the latest clock without downloading the voice twice", async () => {
  for (const decodeFirst of [false, true]) {
    const { key, wire } = await encryptedIntro();
    const requests = [];
    let notify;
    const ready = new Promise(resolve => { notify = resolve; });
    const r = receiver({
      crypto: webcrypto, TextEncoder,
      async fetch(url) { requests.push(url); return { ok: true, arrayBuffer: async () => wire }; },
    }, { onDecode: notify });
    r.radio.sync(beforeVoice());
    await flush();
    const audible = elapsed => {
      const snap = liveVoice(key);
      return { ...snap, playing: { ...snap.playing, elapsed, duration: 40 }, up_next: [{ kind: "track" }] };
    };
    r.radio.sync(audible(0));
    await ready;
    r.advance(4);
    r.radio.onVisible();
    if (decodeFirst) {
      r.decodes[0](speech(40));
      await flush();
      assert.equal(r.starts.length, 0);
    }
    r.radio.sync(audible(17));
    if (!decodeFirst) {
      r.advance(0.5);
      r.decodes[0](speech(40));
    }
    await flush();
    assert.deepEqual(r.starts.map(s => s.offset), [decodeFirst ? 17 : 17.5]);
    assert.equal(r.decodes.length, 1);
    assert.deepEqual(requests, ["/voice-buffer/" + nextId + "?ch=main"]);
    r.radio.stop();
  }
});

test("a finished deck preserves the sealed next voice through a focus change", async () => {
  const { key, wire } = await encryptedIntro();
  const requests = [];
  let decoded;
  const ready = new Promise(resolve => { decoded = resolve; });
  const r = receiver({
    crypto: webcrypto, TextEncoder,
    async fetch(url) {
      requests.push(url);
      return { ok: url.startsWith("/voice-buffer/"), arrayBuffer: async () => wire };
    },
  }, { onDecode: decoded });
  r.radio.sync(beforeVoice());
  await flush();
  r.advance(15);
  r.audio.ended = r.audio.paused = true;
  r.audio.onended();
  r.radio.onVisible();
  r.radio.sync(liveVoice(key));
  await flush();
  assert.deepEqual(requests, ["/voice-buffer/" + nextId + "?ch=main"]);
  await ready;
  r.decodes[0](speech(10));
  await flush();
  assert.deepEqual(r.starts.map(s => s.offset), [0]);
  r.radio.stop();
});

test("provider initialization before focus cannot start an old item during the new poll", async () => {
  const r = spotifySetup();
  r.radio.sync(spotify("A"));
  await flush();
  r.advance(5);
  r.radio.onVisible();
  r.radio.toggleMute();
  r.radio.toggleMute();
  r.connect();
  await flush();
  assert.deepEqual(r.events.filter(([ev]) => ev !== "pause"), []);
  r.radio.sync(spotify("B"));
  await flush();
  r.connect();
  await flush();
  assert.deepEqual(r.events.slice(-2), [["seek", 2], ["play", "spotify:track:" + "B".repeat(22)]]);
  r.radio.stop();
  let events;
  const loads = [];
  const yt = receiver({
    location: { origin: "http://localhost" },
    YT: {
      PlayerState: { PLAYING: 1, PAUSED: 2, ENDED: 0 },
      Player: class {
        constructor(el, opts) { events = opts.events; }
        loadVideoById({ startSeconds }) { loads.push(startSeconds); }
        stopVideo() {} unMute() {} playVideo() {}
      },
    },
  });
  const snap = track("A", { video: "a".repeat(11) });
  yt.radio.sync(snap);
  await flush();
  yt.advance(5);
  yt.radio.onVisible();
  events.onReady();
  await flush();
  assert.deepEqual(loads, []);
  yt.radio.sync({ ...snap, playing: { ...snap.playing, elapsed: 18 } });
  await flush();
  assert.deepEqual(loads, [18]);
  yt.radio.stop();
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

test("listening in a hidden tab retains the start of an uninterrupted guest reply", async () => {
  for (const visibility of ["visible", "hidden"]) {
    const r = receiver({}, { visibility });
    r.radio.sync({ state: "live", playing: song(20) });
    r.radio.sync({
      state: "live", up_next: [{ kind: "track" }],
      playing: { ...voice(25, 1.5), id: "guest", is_panel: true },
    });
    await flush();
    r.decodes[0](speech(25));
    await flush();
    assert.ok(r.starts[0].offset <= 1, visibility);
    r.radio.stop();
  }
});

test("a fresh guest handoff is audible when the song ends during the return poll", async () => {
  const r = receiver();
  Object.assign(r.audio, { readyState: 4, paused: false });
  r.radio.sync({ state: "live", playing: { ...song(119.98), duration: 120 } });
  await flush();
  r.radio.onVisible();
  r.advance(0.02);
  r.radio.sync({ state: "live", up_next: [{ kind: "track" }],
    playing: { ...voice(10, 0), id: "guest", is_panel: true } });
  await flush();
  r.advance(1.5);
  r.decodes.shift()(speech(10));
  await flush();
  assert.ok(r.starts[0].offset <= 1);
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

test("a pending SoundCloud widget waits for fresh airtime and a late pause is recoverable", async () => {
  for (const pending of [true, false]) {
    const { radio, instances } = soundCloudSetup();
    const item = soundCloud("first");
    const at = elapsed => ({ ...item, playing: { ...item.playing, elapsed } });
    radio.sync(at(2));
    await flush();
    const first = instances[0];
    const oldReady = first.handlers.ready;
    if (!pending) {
      oldReady();
      first.handlers.progress();
    }
    radio.onVisible();
    if (pending) oldReady();
    else first.handlers.pause();
    assert.equal(first.events.filter(([event]) => event === "play").length, pending ? 0 : 1);
    radio.sync(at(32));
    await flush();
    assert.equal(instances.length, 2);
    const next = instances[1];
    next.handlers.ready();
    next.handlers.progress();
    assert.deepEqual(next.events.slice(-2), [["seek", 32000], ["play"]]);
    radio.onVisible();
    radio.sync(at(38));
    await flush();
    assert.equal(instances.length, 2);
    radio.stop();
  }
});

test("a desktop Spotify sync retries a failed song once on return and keeps confirmed or pending playback", async () => {
  for (const mode of ["error", "paused", "playing", "pending"]) {
    let count = 0, finish;
    const uri = "spotify:track:" + "A".repeat(22);
    const ok = { ok: true, json: async () => ({ synced: true, uri }) };
    const r = receiver({ fetch: async url => {
      if (url !== "/spotify/sync") return ok;
      if (++count > 1 || mode === "playing") return ok;
      if (mode === "pending") return new Promise(resolve => { finish = () => resolve(ok); });
      if (mode === "paused") return { ok: true, json: async () => ({ synced: false, uri }) };
      return { ok: false, status: 503 };
    } });
    r.radio.setCapabilities({ spotify_soloist: true });
    r.radio.sync(spotify("A"));
    await flush();
    r.radio.onVisible();
    await flush();
    assert.equal(count, 1);
    r.radio.sync(spotify("A"));
    await flush();
    if (finish) finish();
    await flush();
    r.radio.sync(spotify("A"));
    await flush();
    assert.equal(count, mode === "error" || mode === "paused" ? 2 : 1, mode);
    r.radio.stop();
  }
});

function spotifyScriptReceiver(previous) {
  const documentEvents = new Map();
  const deadlines = new Set();
  const r = receiver({
    onSpotifyIframeApiReady: previous,
    setTimeout(fn) { deadlines.add(fn); return fn; },
    clearTimeout(fn) { deadlines.delete(fn); },
  }, {
    display: { "listening-status": {}, "np-title": {}, "np-kind": {}, "np-text": {} },
    document: {
      head: mount(),
      addEventListener(k, f) { documentEvents.set(k, f); },
      removeEventListener(k, f) { if (documentEvents.get(k) === f) documentEvents.delete(k); },
    },
  });
  return {
    ...r, documentEvents, deadlines,
    block(extra = {}) {
      documentEvents.get("securitypolicyviolation")?.({
        isTrusted: true, disposition: "enforce", effectiveDirective: "script-src", blockedURI: "eval",
        sourceFile: "https://embed-cdn.spotifycdn.com/_next/static/iframe_api.bundle.js", ...extra,
      });
    },
  };
}

test("a blocked Spotify script offers the current song without waiting through the deadline", async () => {
  const r = spotifyScriptReceiver();
  r.radio.sync(spotify("A"));
  await flush();
  for (const event of [
    { isTrusted: false }, { disposition: "report" }, { effectiveDirective: "style-src" },
    { blockedURI: "inline" }, { sourceFile: "" }, { sourceFile: "not a URL" },
    { sourceFile: "https://example.org/iframe_api.bundle.js" },
  ]) r.block(event);
  await flush();
  assert.equal(r.spotifyFrame.children.length, 0);
  r.radio.sync(spotify("B"));
  r.block();
  await flush();
  const [frame] = r.spotifyFrame.children;
  assert.ok(frame?.src.includes("/embed/track/" + "B".repeat(22)));
  assert.ok(r.radio.manualSpotify("B"));
  assert.ok(!r.radio.manualSpotify("A"));
  assert.equal(r.documentEvents.has("securitypolicyviolation"), false);
  assert.equal(r.deadlines.size, 0);
  r.radio.onVisible();
  r.radio.sync(spotify("B"));
  await flush();
  assert.equal(r.spotifyFrame.children[0], frame);
  r.radio.stop();
  assert.equal(r.spotifyFrame.children.length, 0);
});

function spotifyCut(kind, elapsed, remaining, song = "A", channel = "main") {
  const timing = { id: "slot", elapsed, remaining, duration: elapsed + remaining };
  const poll = { state: "live", channel: { id: channel }, now: 1200 + elapsed };
  if (kind === "segment") {
    return { ...poll, playing: { ...spotify(song).playing, ...timing,
      started_at: 1200, ends_at: poll.now + remaining } };
  }
  const stage = { ...timing, started: 1200, until: poll.now + remaining, spotify_uri: "spotify:track:" + song.repeat(22) };
  if (kind === "track") stage.track = spotify(song).playing.track;
  return { ...poll, stage };
}

test("a pending Spotify card and controller follow a closer cut for the same recording", async () => {
  for (const kind of ["segment", "track", "stage"]) {
    for (const block of [true, false]) {
      const r = block ? spotifyScriptReceiver() : spotifySetup();
      r.radio.sync(spotifyCut(kind, 118, 2));
      await flush();
      r.advance(0.2);
      r.radio.sync(spotifyCut(kind, 119.8, 0.2));
      // A delayed older sample must not move the cut back.
      r.radio.sync(spotifyCut(kind, 119, 1));
      r.advance(0.5);
      if (block) r.block();
      else r.connect();
      await flush();
      assert.equal(r.spotifyFrame.children.length, 0, kind);
      assert.equal(r.radio.manualSpotify("slot"), false);
      if (!block) assert.deepEqual(r.events.filter(([k]) => k !== "pause"), []);
      r.radio.stop();
    }
  }
});

test("a delayed Spotify poll cannot extend the cut beyond the station's actual extension", async () => {
  for (const kind of ["segment", "track", "stage"]) {
    for (const [extend, wait, live] of [[0, 0.5, false], [5, 0.5, true], [5, 5.5, false]]) {
      for (const block of [true, false]) {
        const r = block ? spotifyScriptReceiver() : spotifySetup();
        r.radio.sync(spotifyCut(kind, 118, 2));
        await flush();
        r.advance(1.8);
        r.radio.sync(spotifyCut(kind, 118.2, 1.8 + extend));
        r.advance(wait);
        if (block) r.block();
        else r.connect();
        await flush();
        if (block) assert.equal(r.spotifyFrame.children.length, live ? 1 : 0, kind);
        else assert.deepEqual(r.events.filter(([k]) => k !== "pause"),
          live ? [["seek", 120], ["play", "spotify:track:" + "A".repeat(22)]] : [], kind);
        r.radio.stop();
      }
    }
  }
});

test("a Spotify card awaiting its script follows a changed channel or cue URI", async () => {
  for (const kind of ["segment", "track", "stage"]) {
    for (const change of ["channel", "recording"]) {
      const r = spotifyScriptReceiver();
      const song = change === "recording" ? "B" : "A";
      const channel = change === "channel" ? "cinema" : "main";
      r.radio.sync(spotifyCut(kind, 119, 1));
      await flush();
      r.advance(1.1);
      r.radio.sync(spotifyCut(kind, 20, 100, song, channel));
      r.block();
      await flush();
      const [frame] = r.spotifyFrame.children;
      assert.ok(frame?.src.includes("/embed/track/" + song.repeat(22)), kind + change);
      r.radio.stop();
    }
  }
});

test("a fresh Spotify observation updates the first seek without restarting an active controller", async () => {
  for (const kind of ["segment", "track", "stage"]) {
    const r = spotifySetup();
    r.radio.sync(spotifyCut(kind, 2, 118));
    await flush();
    r.radio.sync(spotifyCut(kind, 47, 73), 0.5);
    r.advance(2);
    r.connect();
    await flush();
    r.radio.sync(spotifyCut(kind, 51, 69));
    await flush();
    assert.deepEqual(r.events, [["seek", 49], ["play", "spotify:track:" + "A".repeat(22)]]);
    r.radio.stop();
  }
});

test("a Spotify policy error following a stop never brings the old record back", async () => {
  const r = spotifyScriptReceiver();
  r.radio.sync(spotify("A"));
  r.radio.stop();
  r.block();
  await flush();
  assert.equal(r.spotifyFrame.children.length, 0);
  assert.equal(r.documentEvents.has("securitypolicyviolation"), false);
  assert.equal(r.deadlines.size, 0);
});

test("a manual Spotify prompt retires when its controls become unavailable", async () => {
  for (const action of ["music", "mute", "volume", "desktop"]) {
    const r = spotifyScriptReceiver();
    r.radio.sync(spotify("A"));
    r.block();
    await flush();
    const status = r.elements["listening-status"];
    const prompt = status.textContent;
    assert.ok(prompt && !status.hidden);
    assert.ok(r.radio.manualSpotify("A"));
    if (action === "music") r.mixer.setLevel("music", 0);
    if (action === "mute") r.radio.toggleMute();
    if (action === "volume") r.radio.setVolume(0);
    if (action === "desktop") {
      r.radio.setCapabilities({ spotify_soloist: true, local_channel: "main" });
      r.listening.select("spotify");
    }
    await flush();
    assert.equal(r.radio.manualSpotify("A"), false, action);
    assert.ok(status.hidden || status.textContent !== prompt, action);
    const stage = r.elements["spotify-stage"];
    assert.ok(stage.hidden || stage.inert, action);
    if (action === "desktop") continue;
    if (action === "music") r.mixer.setLevel("music", 1);
    if (action === "mute") r.radio.toggleMute();
    if (action === "volume") r.radio.setVolume(1);
    await flush();
    assert.equal(r.radio.manualSpotify("A"), true, action);
    assert.equal(status.textContent, prompt);
    assert.ok(!status.hidden && !stage.hidden && !stage.inert);
  }
});

test("when policy blocks automatic control Spotify remains selectable for this and subsequent recordings", async () => {
  const r = spotifyScriptReceiver();
  r.listening.select("spotify");
  for (const id of ["A", "B"]) {
    const entry = spotify(id);
    entry.playing.track.alternatives = [{ source: "apple_music", apple_song: "111222" }];
    r.radio.sync(entry);
    r.block();
    await flush();
    assert.ok(r.radio.manualSpotify(id));
    assert.ok(r.spotifyFrame.children[0]?.src.includes("/embed/track/" + id.repeat(22)));
    assert.equal(r.embed.children.length, 0);
  }
  r.listening.select("apple_music");
  await flush();
  assert.equal(r.radio.manualSpotify("B"), false);
  assert.equal(r.spotifyFrame.children.length, 0);
  assert.ok(r.embed.children[0]?.src.includes("111222"));
});

test("an ordinary Spotify script failure still tries an approved alternative and retries after tuning in again", async () => {
  const r = spotifyScriptReceiver();
  const entry = spotify("A");
  entry.playing.track.alternatives = [{ source: "apple_music", apple_song: "111222" }];
  r.radio.sync(entry);
  r.browser.document.head.children[0].onerror();
  await flush();
  assert.equal(r.spotifyFrame.children.length, 0);
  assert.ok(r.embed.children[0]?.src.includes("111222"));
  r.radio.toggleTune();
  r.radio.toggleTune();
  r.radio.sync(spotify("B"));
  assert.equal(r.browser.document.head.children.length, 2);
  r.block();
  await flush();
  assert.ok(r.radio.manualSpotify("B"));
  assert.equal(r.embed.children.length, 0);
});

test("a successful Spotify script releases the loader and plays only once", async () => {
  const observers = [];
  const previous = api => observers.push(api);
  const r = spotifyScriptReceiver(previous);
  const played = [];
  const api = {
    createController(el, { uri }, done) {
      done({
        addListener(k, fn) { if (k === "ready") fn(); },
        play() { played.push(uri); }, pause() {},
      });
    },
  };
  r.radio.sync(spotify("A"));
  const ready = r.browser.onSpotifyIframeApiReady;
  ready(api);
  r.block();
  await flush();
  assert.deepEqual(played, ["spotify:track:" + "A".repeat(22)]);
  assert.deepEqual(observers, [api]);
  assert.equal(r.browser.onSpotifyIframeApiReady, previous);
  assert.equal(r.documentEvents.size, 0);
  assert.equal(r.deadlines.size, 0);
  assert.equal(r.radio.manualSpotify("A"), false);
});

test("a Spotify loader error releases its callback and a late response cannot replace the card", async () => {
  const r = spotifyScriptReceiver();
  r.radio.sync(spotify("A"));
  const ready = r.browser.onSpotifyIframeApiReady;
  r.browser.document.head.children[0].onerror();
  await flush();
  assert.equal(r.documentEvents.size, 0);
  assert.equal(r.deadlines.size, 0);
  assert.equal(r.browser.onSpotifyIframeApiReady, undefined);
  const [frame] = r.spotifyFrame.children;
  assert.ok(frame);
  ready({});
  await flush();
  assert.equal(r.browser.SpotifyIframeApi, undefined);
  assert.equal(r.spotifyFrame.children[0], frame);
  assert.equal(r.radio.manualSpotify("A"), true);
});

test("a manual Spotify card survives focus while the same song is playing", async () => {
  const r = receiver({ SpotifyIframeApi: { createController() { throw new Error("offline"); } } });
  r.radio.sync(spotify("A"));
  await flush();
  const frame = r.spotifyFrame.children[0];
  assert.ok(frame);
  r.radio.onVisible();
  assert.equal(r.spotifyFrame.children[0], frame);
  r.radio.sync(spotify("A"));
  await flush();
  assert.equal(r.spotifyFrame.children[0], frame);
  r.radio.sync(spotify("B"));
  await flush();
  assert.notEqual(r.spotifyFrame.children[0], frame);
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

test("a restored guest joins the live word when the station actually supplies a clock", async () => {
  const { radio, starts, decodes } = receiver();
  radio.sync(station(10, song(1)));
  radio.onVisible();
  radio.sync(station(46, { ...voice(40, 15), is_panel: true }));
  await flush();
  decodes.shift()(speech(40));
  await flush();
  assert.deepEqual(starts.map(s => s.offset), [15]);
  radio.stop();
});

test("a completed guest cannot send stale voice handoff data before the return poll", async () => {
  const { radio, decodes, starts, audio, advance } = receiver();
  const shown = [];
  radio.setOnHandoff(data => shown.push(data.playing.id));
  radio.sync(station(10, null));
  radio.sync(station(14, { ...voice(5, 4), is_panel: true }));
  await flush();
  decodes.shift()(speech(5));
  await flush();
  advance(1);
  assert.equal(radio.sync(station(15, { ...song(0), remaining: 100 }, "intro")), "deferred");
  radio.onVisible();
  starts[0].source.onended();
  await flush();
  assert.deepEqual(shown, []);
  assert.deepEqual(audio.plays, []);
  radio.sync(station(21, { ...song(6), remaining: 94 }, "intro"));
  assert.deepEqual(audio.plays, [6]);
  radio.stop();
});

test("a restore poll following a voice decode has no phantom voice to drain", async () => {
  const { radio, decodes, advance, audio, starts } = receiver();
  radio.sync(station(10, null));
  radio.sync(station(14, voice(5, 4)));
  await flush();
  radio.onVisible();
  decodes.shift()(speech(5));
  await flush();
  assert.equal(starts.length, 0);
  advance(2);
  const result = radio.sync(station(16, { ...song(1), remaining: 60 }, "intro"));
  radio.stop();
  assert.notEqual(result, "deferred");
  assert.deepEqual(audio.plays, [1]);
});

test("a guest already on air when the listener returns from an idle station starts at live time", async () => {
  const { radio, starts, decodes } = receiver();
  radio.sync(station(10, null));
  radio.onVisible();
  radio.sync(station(46, { ...voice(40, 15), is_panel: true }));
  await flush();
  decodes.shift()(speech(40));
  await flush();
  assert.deepEqual(starts.map(s => s.offset), [15]);
  radio.stop();
});

test("a deferred natural end takes the new poll if the listener returns while speech is playing", async () => {
  const { radio, decodes, starts, audio, advance } = receiver();
  const shown = [];
  radio.setOnHandoff(data => shown.push(data.playing.id));
  radio.sync(station(10, null));
  radio.sync(station(14, { ...voice(5, 4), is_panel: true }));
  await flush();
  decodes.shift()(speech(5));
  await flush();
  advance(1);
  assert.equal(radio.sync(station(15, { ...song(0), remaining: 100 }, "intro")), "deferred");
  radio.onVisible();
  const latest = { ...song(3), id: "next", remaining: 97 };
  assert.equal(radio.sync(station(18, latest, "intro")), "deferred");
  starts[0].source.onended();
  await flush();
  assert.deepEqual(shown, ["next"]);
  assert.deepEqual(audio.plays, [3]);
  radio.stop();
});

const original = {
  title: "바람의 결", audio_url: "/interval/" + "a".repeat(64) + ".mp3", seconds: 180,
};
const withOriginal = snap => ({
  ...snap, playing: { ...snap.playing, station_music: original, remaining: 118 },
});

function checkingSong(remaining, extra) {
  const state = announcedSong(remaining, { ...extra, station_music_pending: true });
  delete state.playing.announced_interval;
  return state;
}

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

test("desktop Spotify controls follow the chosen player, not a scheduled Spotify URI", async () => {
  const calls = [];
  const { radio, listening, elements, audio, advance } = receiver({
    fetch: async (path, options) => {
      const body = JSON.parse(options.body);
      calls.push([path, body]);
      return { ok: true, json: async () => ({ synced: true, uri: body.uri }) };
    },
  });
  const local = { spotify_soloist: true, local_channel: "main" };
  radio.setCapabilities(local);
  const scheduled = { ...withOriginal(spotify("A")), channel: { id: "main" } };
  listening.select("station");
  radio.sync(scheduled);
  const button = elements["spotify-sync-btn"];
  assert.equal(button.hidden, true);
  assert.equal(audio.src, original.audio_url);
  await radio.syncSoloist("main");
  radio.toggleTune();
  await flush();
  assert.deepEqual(calls, []);
  radio.toggleTune();
  radio.sync(scheduled);
  listening.select("spotify");
  await flush();
  assert.equal(button.hidden, false);
  assert.equal(elements["spotify-stage"].inert, true);
  await radio.syncSoloist("other");
  await radio.syncSoloist("main");
  assert.deepEqual(calls.map(([path, body]) => [path, body.key, body.force]), [
    ["/spotify/sync", "seg:A", false], ["/spotify/sync", "seg:A", true],
  ]);
  assert.equal(calls[1][1].uri, "spotify:track:" + "A".repeat(22));
  advance(119);
  await radio.syncSoloist("main");
  radio.setCapabilities({ ...local, local_channel: "other" });
  await flush();
  assert.equal(button.hidden, true);
  assert.deepEqual(calls.slice(2), [["/spotify/stop", { channel: "main" }]]);
  radio.toggleTune();
});

test("a queued desktop resync cannot start over a new station recording", async () => {
  let release;
  const calls = [];
  const { radio, listening, elements, audio } = receiver({
    fetch: async (path, options) => {
      calls.push(path);
      if (path === "/spotify/sync" && !JSON.parse(options.body).force) {
        await new Promise(resolve => { release = resolve; });
      }
      return { ok: true };
    },
  });
  radio.setCapabilities({ spotify_soloist: true, local_channel: "main" });
  radio.sync({ ...withOriginal(spotify("A")), channel: { id: "main" } });
  await flush();
  const click = radio.syncSoloist("main");
  listening.select("station");
  assert.equal(elements["spotify-sync-btn"].hidden, true);
  assert.equal(audio.src, original.audio_url);
  release();
  await click;
  await flush();
  assert.deepEqual(calls, ["/spotify/sync", "/spotify/stop"]);
  radio.toggleTune();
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

function announcedSong(remaining, extra = {}) {
  const song = apple("111");
  return { ...song, playing: { ...song.playing, elapsed: 120 - remaining, remaining,
    announced_interval: { ...original, manual_only: false, music_after: 6 }, ...extra } };
}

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

test("a legacy SoundCloud URL still plays when the selector has no matching provider", async t => {
  const { radio, embed } = receiver();
  t.after(() => radio.stop());
  radio.sync(track("url-only", { url: "https://soundcloud.com/artist/song" }));
  await flush();
  assert.match(embed.children[0].src, /soundcloud/);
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

function timedReceiver(options = {}) {
  const timers = new Map();
  return {
    ...receiver({
      ...options,
      setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    }),
    timers,
    fire(ms) {
      const timer = [...timers.keys()].find(fn => timers.get(fn) === ms);
      assert.ok(timer, "expected timer at " + ms);
      timers.delete(timer);
      timer();
    },
  };
}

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
function ordinary(remaining = 90, extra = {}) {
  const item = announcedSong(remaining, extra);
  item.playing.station_fallback = item.playing.announced_interval;
  delete item.playing.announced_interval;
  return item;
}

function withPromos(remaining = 78, extra = {}) {
  const station_promos = [["b", 24], ["c", 23], ["d", 24], ["e", 23]].map(([tag, seconds]) => ({
    title: "Listening " + tag, seconds, audio_url: "/interval/" + tag.repeat(64) + ".mp3",
  }));
  const data = ordinary(remaining);
  data.channel = { id: "main" };
  Object.assign(data.playing, { station_promos, ...extra });
  return data;
}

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

test("new fallback offers preserve audible Auto playback on the same original", async t => {
  for (const provider of ["spotify", "soundcloud"]) {
    const r = provider === "spotify" ? deferredSpotify() : soundCloudSetup();
    t.after(() => r.radio.stop());
    const song = provider === "spotify" ? spotify("A") : soundCloud("first");
    song.channel = { id: "main" };
    song.playing.track.source = provider;
    r.radio.sync(song);
    await flush();
    const { handlers, events } = provider === "spotify" ? r : r.instances[0];
    if (provider === "spotify") {
      r.activate();
      handlers.playback_update({ data: { playingURI: "spotify:track:" + song.playing.track.spotify_id,
        isPaused: false, isBuffering: false, position: 3000, duration: 120000 } });
    } else {
      handlers.ready();
      handlers.progress();
    }
    await flush();
    const before = events.slice();
    assert.ok(before.some(([event]) => event === "play"));
    const offer = { station_fallback: null, station_promos: withPromos().playing.station_promos };
    let elapsed = 2;
    // A station can enable alternatives with an empty pool, later offer a
    // recording and finally allow only speech. The original still works.
    for (const change of [{ station_fallback: null }, { station_fallback: ordinary().playing.station_fallback }, offer]) {
      r.advance(1);
      elapsed += 1;
      r.radio.sync({ ...song, playing: { ...song.playing, elapsed, ...change } });
      await flush();
      assert.deepEqual(events, before, provider);
      assert.equal(r.audio.plays.length, 0, provider);
    }
    // The relay carries the original and the clock without offering any files.
    r.advance(1);
    r.radio.sync({ ...song, continuity: true, playing: { ...song.playing, elapsed: elapsed + 1 } });
    await flush();
    assert.deepEqual(events, before, provider);
    assert.equal(r.audio.plays.length, 0, provider);
    const other = provider === "spotify" ? spotify("B") : soundCloud("second");
    r.advance(1);
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: elapsed + 2, track: other.playing.track, ...offer } });
    await flush();
    assert.ok(events.some(([event]) => event === "pause"), provider);
    assert.equal(r.audio.plays.length, 1, provider);
  }
});

test("a speech offer keeps a confirmed widget through pause or buffering until its cut", async t => {
  for (const mode of ["spotify", "buffer", "soundcloud"]) {
    for (const stage of ["before", "after", "return", "return-race", "relay-race", "pending-race"]) {
      const spotifyEmbed = mode !== "soundcloud";
      const r = spotifyEmbed ? deferredSpotify() : soundCloudSetup();
      t.after(() => r.radio.stop());
      const song = spotifyEmbed ? spotify("A") : soundCloud("first");
      song.channel = { id: "main" };
      const poll = (n, relay = false, next = false) => {
        const offer = relay ? {} : { station_fallback: null, station_promos: withPromos().playing.station_promos };
        r.radio.sync({ ...song, continuity: relay, playing: { ...song.playing,
          id: next ? "next" : song.playing.id, elapsed: n, ...offer } });
      };
      r.radio.sync(song);
      await flush();
      const { handlers, events } = spotifyEmbed ? r : r.instances[0];
      const playingURI = "spotify:track:" + song.playing.track.spotify_id;
      if (spotifyEmbed) {
        r.activate();
        handlers.playback_started({ data: { playingURI } });
      } else {
        handlers.ready();
        handlers.progress();
      }
      await flush();
      const prior = events.slice();
      if (stage === "after" || stage === "relay-race") poll(3);
      if (stage.endsWith("-race")) r.radio.onVisible();
      if (spotifyEmbed) handlers.playback_update({ data: { playingURI, isPaused: mode === "spotify",
        isBuffering: mode === "buffer", duration: 120000, position: 3600 } });
      else handlers.pause();
      if (stage === "return") r.radio.onVisible();
      if (stage === "pending-race") {
        r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 3, station_fallback_pending: true } });
        await flush();
      }
      poll(4, stage === "relay-race");
      await flush();
      poll(5, true);
      await flush();
      poll(6);
      await flush();
      assert.deepEqual(events, prior, mode + stage);
      assert.deepEqual(r.audio.plays, [], mode + stage);
      poll(2, false, true);
      await flush();
      assert.deepEqual(r.audio.plays, [0], mode + stage);
    }
  }
});

test("a cold, finished or failed widget does not hold a new speech offer", async t => {
  for (const mode of ["cold", "wrong-uri", "ended", "initial-pause", "finish", "error"]) {
    const spotifyEmbed = ["cold", "wrong-uri", "ended"].includes(mode);
    const r = spotifyEmbed ? deferredSpotify() : soundCloudSetup();
    t.after(() => r.radio.stop());
    const song = spotifyEmbed ? spotify("A") : soundCloud("first");
    song.channel = { id: "main" };
    r.radio.sync(song);
    await flush();
    const { handlers } = spotifyEmbed ? r : r.instances[0];
    if (spotifyEmbed) {
      r.activate();
      const playingURI = "spotify:track:" + song.playing.track.spotify_id;
      if (mode === "ended") handlers.playback_started({ data: { playingURI } });
      if (mode === "wrong-uri") handlers.playback_started({ data: { playingURI: "spotify:track:" + "B".repeat(22) } });
      handlers.playback_update({ data: { playingURI, isPaused: true, position: 3000, duration: 120000 } });
      if (mode === "ended") handlers.playback_update({
        data: { playingURI, isPaused: true, position: 120000, duration: 120000 },
      });
    } else {
      handlers.ready();
      if (mode !== "initial-pause") handlers.progress();
      handlers.pause();
      if (mode !== "initial-pause") handlers[mode]();
    }
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 4, station_fallback: null,
      station_promos: withPromos().playing.station_promos } });
    await flush();
    assert.deepEqual(r.audio.plays, [0], mode);
  }
});

test("a retained SoundCloud widget honors a revised cut even without another poll", async t => {
  for (const mode of ["earlier", "relay", "extended", "stale"]) {
    const r = soundCloudSetup();
    t.after(() => r.radio.stop());
    const song = soundCloud("first");
    const poll = (at, end, relay = false) => {
      const offer = relay ? {} : { station_fallback: null, station_promos: withPromos().playing.station_promos };
      r.radio.sync({ ...song, now: 100 + at, continuity: relay, playing: { ...song.playing,
        started_at: 100, ends_at: 100 + end, elapsed: at, remaining: end - at, ...offer } });
    };
    r.radio.sync({ ...song, now: 102, playing: { ...song.playing, started_at: 100, ends_at: 220 } });
    await flush();
    const { handlers, events } = r.instances[0];
    const silent = r.signal();
    handlers.ready();
    handlers.progress();
    handlers.pause();
    r.advance(1);
    poll(3, 30);
    if (mode === "relay") poll(3.5, 30, true);
    if (mode === "extended") poll(3.5, 60);
    if (mode === "stale") poll(2.5, 120);
    await flush();
    assert.deepEqual(r.audio.plays, []);
    r.advance(28);
    handlers.progress();
    if (mode === "extended") {
      assert.notEqual(r.signal(), silent);
      r.advance(30);
      handlers.progress();
    }
    assert.equal(r.signal(), silent, mode);
    assert.equal(events.at(-1)[0], "pause", mode);
  }
});

test("a confirmed widget rejoins an ordinary live slot when the first definitive response has no offer", async t => {
  async function rejoin(mode, interim) {
    const r = mode === "soundcloud" ? soundCloudSetup() : deferredSpotify();
    t.after(() => r.radio.stop());
    const song = mode === "soundcloud" ? soundCloud("first") : spotify("A");
    r.radio.sync(song);
    await flush();
    if (mode === "soundcloud") {
      const { handlers } = r.instances[0];
      handlers.ready();
      handlers.progress();
      handlers.pause();
    } else {
      const playingURI = "spotify:track:" + song.playing.track.spotify_id;
      r.activate();
      await flush();
      r.handlers.playback_started({ data: { playingURI } });
      r.handlers.playback_update({ data: { playingURI, isPaused: mode === "pause", isBuffering: mode === "buffer" } });
    }
    r.radio.onVisible();
    if (interim) {
      const relay = interim === "relay";
      r.radio.sync({ ...song, continuity: relay, playing: {
        ...song.playing, elapsed: 18, station_fallback_pending: !relay,
      } });
      await flush();
      r.radio.sync({ ...song, continuity: !relay, playing: {
        ...song.playing, elapsed: 22, station_fallback_pending: relay,
      } });
      await flush();
      r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 33, station_music_pending: true } });
      await flush();
      assert.deepEqual(r.audio.plays, []);
      if (mode === "soundcloud") assert.equal(r.instances.length, 1);
      else assert.equal(r.events.some(([event]) => event === "pause"), false);
    }
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 42 } });
    await flush();
    if (mode === "soundcloud") {
      r.instances[1].handlers.ready();
      assert.deepEqual(r.instances[1].events.at(-2), ["seek", 42000]);
      r.instances[1].handlers.progress();
    } else {
      r.activate();
      await flush();
      assert.deepEqual(r.events.at(-2), ["seek", 42]);
    }
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 45 } });
    await flush();
    if (mode === "soundcloud") assert.equal(r.instances.length, 2);
    else assert.deepEqual(r.events.filter(([name]) => name === "seek"), [["seek", 2], ["seek", 42]]);
    assert.deepEqual(r.audio.plays, []);
  }
  for (const mode of ["pause", "buffer", "soundcloud"]) {
    for (const interim of [null, "relay", "checking"]) await rejoin(mode, interim);
  }
});

test("a late ordinary poll cannot replay a widget beyond the cut seen by the relay", async t => {
  for (const provider of ["spotify", "soundcloud", "spotify-alt", "soundcloud-alt", "spotify-rotate", "soundcloud-rotate"]) {
    const spotifyWidget = provider.startsWith("spotify");
    for (const end of [30, 40]) {
      const r = spotifyWidget ? deferredSpotify() : soundCloudSetup();
      t.after(() => r.radio.stop());
      const song = spotifyWidget ? spotify("A") : soundCloud("first");
      const widget = song.playing.track;
      if (provider.includes("-")) {
        widget.source = provider.split("-")[0];
        r.listening.select(widget.source);
        song.playing.track = { id: "apple:123", source: "apple_music", apple_song: "123", alternatives: [widget] };
        if (provider.endsWith("-rotate")) song.playing.track.alternatives.push(...declaredVideo("V".repeat(11)));
      }
      const poll = (elapsed, relay, cut) => r.radio.sync({ ...song, now: 100 + elapsed, continuity: relay, playing: {
        ...song.playing, elapsed, remaining: cut - elapsed, started_at: 100, ends_at: 100 + cut,
      } });
      poll(2, false, 120);
      await flush();
      if (spotifyWidget) {
        r.activate();
        await flush();
        const playingURI = "spotify:track:" + widget.spotify_id;
        r.handlers.playback_started({ data: { playingURI } });
        r.handlers.playback_update({ data: { playingURI, isPaused: true } });
      } else {
        const { handlers } = r.instances[0];
        handlers.ready();
        handlers.progress();
        handlers.pause();
      }
      r.radio.onVisible();
      r.advance(18);
      poll(20, true, 30);
      r.advance(10.2);
      if (provider.endsWith("-rotate")) {
        song.playing.track = { ...song.playing.track, alternatives: [widget, ...declaredVideo("Y".repeat(11))] };
      }
      poll(29.5, false, end);
      await flush();
      if (spotifyWidget) {
        r.activate();
        await flush();
        assert.deepEqual(r.events.filter(([name]) => name === "seek").map(e => e[1]), end === 30 ? [2] : [2, 30]);
      } else {
        assert.equal(r.instances.length, end === 30 ? 1 : 2);
        if (end === 40) {
          r.instances[1].handlers.ready();
          assert.deepEqual(r.instances[1].events.at(-2), ["seek", 30200]);
        }
      }
      assert.deepEqual(r.audio.plays, []);
    }
  }
});

test("a second pause before the first return poll supersedes the suspended tab's pause", async t => {
  for (const mode of ["spotify", "buffer", "soundcloud", "delayed", "second-return"]) {
    const cloud = mode === "soundcloud";
    const r = cloud ? soundCloudSetup() : deferredSpotify();
    t.after(() => r.radio.stop());
    const song = cloud ? soundCloud("first") : spotify("A");
    r.radio.sync(song);
    await flush();
    if (!cloud) r.activate();
    await flush();
    const h = cloud ? r.instances[0].handlers : r.handlers;
    const playingURI = "spotify:track:" + song.playing.track.spotify_id;
    const pause = () => cloud ? h.pause() : h.playback_update({ data: { playingURI, isPaused: true } });
    if (cloud) {
      h.ready();
      h.progress();
    } else h.playback_started({ data: { playingURI } });
    if (mode !== "delayed") pause();
    r.radio.onVisible();
    if (mode === "delayed") pause();
    if (cloud) h.progress();
    else h.playback_update({ data: { playingURI, isPaused: false, isBuffering: mode === "buffer" } });
    pause();
    // A second visit has its own return poll and its own interrupted pause.
    if (mode === "second-return") r.radio.onVisible();
    r.radio.sync({ ...song, continuity: true, playing: { ...song.playing, elapsed: 8 } });
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 11 } });
    await flush();
    if (cloud) assert.equal(r.instances.length, 1);
    else {
      r.activate();
      await flush();
      const offsets = r.events.filter(([name]) => name === "seek").map(([, offset]) => offset);
      assert.deepEqual(offsets, mode === "second-return" ? [2, 11] : [2], mode);
    }
  }
});

test("rotating an unused video cannot reopen the playing widget on a late tune gesture", async t => {
  const r = deferredSpotify();
  t.after(() => r.radio.stop());
  r.listening.select("spotify");
  const widget = { ...spotify("A").playing.track, source: "spotify" };
  const card = (elapsed, video) => ({
    state: "live", channel: { id: "main" }, now: 100 + elapsed,
    playing: { id: "slot", kind: "track", elapsed, remaining: 30 - elapsed, started_at: 100, ends_at: 130,
      track: { id: "apple:123", apple_song: "123", source: "apple_music",
        alternatives: [widget, ...declaredVideo(video.repeat(11))] } },
  });
  r.radio.sync(card(20, "V"));
  await flush();
  r.activate();
  await flush();
  r.handlers.playback_started({ data: { playingURI: "spotify:track:" + widget.spotify_id } });
  r.advance(10.25);
  const late = card(29.5, "Y");
  r.radio.sync(late);
  r.radio.toggleTune();
  r.radio.toggleTune();
  r.radio.sync(late);
  await flush();
  r.activate();
  await flush();
  assert.deepEqual(r.events.filter(([name]) => name === "seek"), [["seek", 20]]);
});

test("a new pause during relay recovery cancels the pending Spotify buffer retry", async t => {
  for (const mode of ["new", "repeated-buffer", "resumed-buffer", "repeated-pause"]) {
    const r = deferredSpotify();
    t.after(() => r.radio.stop());
    const song = spotify("A");
    r.radio.sync(song);
    await flush();
    r.activate();
    await flush();
    const playingURI = "spotify:track:" + song.playing.track.spotify_id;
    r.handlers.playback_started({ data: { playingURI } });
    const update = isPaused => r.handlers.playback_update({ data: { playingURI, isPaused, isBuffering: !isPaused } });
    update(mode === "resumed-buffer" || mode === "repeated-pause");
    r.radio.onVisible();
    r.radio.sync({ ...song, continuity: true, playing: { ...song.playing, elapsed: 12 } });
    if (mode === "resumed-buffer") update(false);
    update(mode !== "repeated-buffer");
    r.radio.sync({ ...song, playing: { ...song.playing, elapsed: 18 } });
    await flush();
    r.activate();
    await flush();
    const interrupted = mode === "new" || mode === "resumed-buffer";
    assert.deepEqual(r.events.filter(([name]) => name === "seek").map(e => e[1]), interrupted ? [2] : [2, 18], mode);
  }
});

function hiddenStation(t, fetcher) {
  const requests = [];
  const r = timedReceiver({
    fetch: async (url, options) => {
      requests.push({ url, ...options });
      if (fetcher) return fetcher(url, options);
      return { ok: true, headers: { get: () => "24" }, arrayBuffer: async () => new ArrayBuffer(24) };
    },
  });
  r.browser.document.visibilityState = "hidden";
  r.audio.readyState = 0;
  t.after(() => r.radio.stop());
  return { ...r, requests };
}

test("hidden station starts a credited file before native metadata and keeps its place on return", async t => {
  const r = hiddenStation(t);
  r.radio.sync(withPromos(90));
  await flush();
  assert.equal(r.requests[0].url, original.audio_url);
  assert.equal(r.requests[0].cache, "no-store");
  assert.equal(r.requests[0].redirect, "error");
  assert.equal(r.audio.src, undefined);
  r.advance(2);
  r.decodes.shift()(speech(180));
  await flush();
  const [{ offset, source }] = r.starts;
  assert.equal(offset, 0);
  assert.equal(source.to, r.mixer.input("music"));
  assert.equal(source.until, 90);
  r.advance(11);
  r.browser.document.visibilityState = "visible";
  r.radio.onVisible();
  r.radio.sync(withPromos(77));
  await flush();
  assert.equal(r.starts.length, 1);
  assert.equal(r.requests.length, 1);
  assert.equal(source.until, 90);
  assert.ok(!source.disconnected);
  assert.equal(r.radio.keepStationAudio(), true);
  r.radio.stop();
  assert.ok(source.stopped && source.disconnected);
});

test("hidden station follows the end of each feature and switches to the next approved file once", async t => {
  const r = hiddenStation(t);
  const slot = withPromos(69, { station_fallback: null });
  const [first, second] = slot.playing.station_promos;
  r.radio.sync(slot);
  await flush();
  assert.equal(r.requests[0].url, first.audio_url);
  r.decodes.shift()(speech(first.seconds));
  await flush();
  const node = r.starts[0].source;
  assert.equal(node.to, r.mixer.input("station"));
  r.advance(first.seconds);
  const ended = node.onended;
  ended();
  await flush();
  assert.equal(r.requests[1].url, second.audio_url);
  r.decodes.shift()(speech(second.seconds));
  await flush();
  ended();
  await flush();
  assert.equal(r.starts.length, 2);
  assert.equal(r.requests.length, 2);
  assert.ok(node.disconnected);
  assert.equal(r.starts[1].source.until, 69);
});

test("hidden station cancels outstanding downloads and ignores decoded audio after untuning", async t => {
  const r = hiddenStation(t);
  r.radio.sync(withPromos());
  await flush();
  const decode = r.decodes.shift();
  r.radio.toggleTune();
  assert.equal(r.requests[0].signal.aborted, true);
  decode(speech(180));
  await flush();
  assert.deepEqual(r.starts, []);
  assert.deepEqual(r.audio.plays, []);
});

test("hidden station never starts a feature that no longer fits after decoding", async t => {
  const r = hiddenStation(t);
  const item = withPromos(26, { station_fallback: null });
  r.radio.sync(item);
  await flush();
  r.advance(4);
  r.decodes.shift()(speech(24));
  await flush();
  assert.deepEqual(r.starts, []);
});

test("hidden station keeps long files and unknown response sizes on the streaming path", async t => {
  for (const bytes of [null, String(9 * 1024 * 1024), "NaN"]) {
    const r = hiddenStation(t, async () => ({ ok: true, headers: { get: () => bytes } }));
    r.radio.sync(withPromos(90));
    await flush();
    assert.equal(r.requests[0].signal.aborted, true);
    assert.equal(r.audio.src, original.audio_url);
    assert.deepEqual(r.decodes, []);
  }
  const long = hiddenStation(t);
  const song = withPromos();
  song.playing.station_fallback.seconds = 301;
  long.radio.sync(song);
  await flush();
  assert.equal(long.audio.src, original.audio_url);
  assert.equal(long.requests.length, 0);
});

test("hidden station keeps a connected original and a legacy interval on their regular players", async t => {
  const r = hiddenStation(t);
  const url = "/track/local:sample01";
  const song = withPromos();
  song.playing.track = { audio_url: url };
  r.radio.sync(song);
  await flush();
  assert.equal(r.audio.src, url);
  r.radio.stop();
  r.radio.sync(announcedSong(60));
  await flush();
  assert.equal(r.audio.src, original.audio_url);
  assert.equal(r.requests.length, 0);
});

test("hidden station can take over a deferred load but leaves an already playing element alone", async t => {
  for (const pending of [true, false]) {
    const r = hiddenStation(t);
    const doc = r.browser.document;
    doc.visibilityState = "visible";
    let change;
    doc.addEventListener = (name, fn) => { if (name === "visibilitychange") change = fn; };
    doc.removeEventListener = (name, fn) => { if (fn === change) change = null; };
    r.radio.sync(withPromos());
    const late = r.audio.loadedmetadata;
    if (!pending) {
      r.audio.readyState = 4;
      late();
      await flush();
    }
    doc.visibilityState = "hidden";
    change?.();
    await flush();
    assert.equal(change, null);
    if (pending) {
      late();
      r.decodes.shift()(speech(180));
      await flush();
      assert.equal(r.starts.length, 1);
      assert.deepEqual(r.audio.plays, []);
    } else {
      assert.deepEqual(r.audio.plays, [0]);
      assert.equal(r.requests.length, 0);
    }
  }
});

test("hidden station starts when context resume follows hiding and cancels pending listeners", async t => {
  for (const mode of ["hidden", "hide first", "metadata", "stopped", "expired", "withdrawn"]) {
    const r = hiddenStation(t);
    const doc = r.browser.document;
    const states = new Set();
    const views = new Set();
    doc.visibilityState = mode === "hidden" ? "hidden" : "visible";
    doc.addEventListener = (name, fn) => { if (name === "visibilitychange") views.add(fn); };
    doc.removeEventListener = (name, fn) => views.delete(fn);
    r.context.addEventListener = (name, fn) => { if (name === "statechange") states.add(fn); };
    r.context.removeEventListener = (name, fn) => states.delete(fn);
    r.context.state = "suspended";
    let wake;
    r.context.resume = () => new Promise(resolve => { wake = resolve; });
    r.radio.sync(withPromos(90, { station_promos: [] }));
    await flush();
    const state = [...states][0];
    const change = [...views][0];
    const ready = r.audio.loadedmetadata;
    if (mode === "metadata") {
      r.audio.readyState = 4;
      ready();
    }
    r.advance(.04);
    doc.visibilityState = "hidden";
    if (mode !== "hidden") change();
    assert.equal(r.requests.length, 0);
    if (mode === "stopped") r.radio.stop();
    if (mode === "withdrawn") r.radio.sync(withPromos(89, { station_promos: [], station_fallback: null }));
    r.advance(mode === "expired" ? 91 : .02);
    r.context.state = "running";
    state?.();
    wake?.();
    await flush();
    ready();
    change();
    state?.();
    await flush();
    assert.equal(views.size, 0, mode);
    assert.equal(states.size, 0, mode);
    if (mode === "hidden" || mode === "hide first") {
      assert.equal(r.requests.length, 1, mode);
      r.decodes.shift()(speech(180));
      await flush();
      assert.equal(r.starts.length, 1);
      assert.equal(r.starts[0].offset, 0);
    } else {
      assert.equal(r.requests.length, 0, mode);
      assert.equal(r.audio.plays.length, mode === "metadata" ? 1 : 0, mode);
    }
    r.radio.stop();
    assert.equal(states.size, 0);
  }
});

test("hidden station stops a withdrawn feature and rejects the late response on a new channel", async t => {
  const r = hiddenStation(t);
  const data = withPromos(110, { station_fallback: null });
  r.radio.sync(data);
  await flush();
  r.decodes.shift()(speech(24));
  await flush();
  const node = r.starts[0].source;
  const next = withPromos(106, { station_fallback: null });
  next.playing.station_promos.shift();
  r.advance(4);
  r.radio.sync(next);
  await flush();
  assert.ok(node.disconnected && node.stopped);
  assert.equal(r.requests[1].url, next.playing.station_promos[0].audio_url);
  const delayed = r.decodes.shift();
  const other = withPromos(95);
  other.channel.id = "cinema";
  r.radio.sync(other);
  await flush();
  assert.ok(r.requests[1].signal.aborted);
  delayed(speech(23));
  await flush();
  assert.equal(r.starts.length, 1);
  r.decodes.shift()(speech(180));
  await flush();
  assert.equal(r.starts.length, 2);
  assert.equal(r.starts[1].source.to, r.mixer.input("music"));
});

test("hidden station preserves a paused interval position and follows the new cutoff", async t => {
  const r = hiddenStation(t);
  r.radio.sync(withPromos(80));
  await flush();
  r.decodes.shift()(speech(180));
  await flush();
  r.advance(17);
  r.radio.stop({ interrupted: true });
  assert.ok(r.starts[0].source.stopped);
  r.advance(3);
  r.radio.sync(withPromos(60));
  await flush();
  r.decodes.shift()(speech(180));
  await flush();
  const { offset, source } = r.starts.at(-1);
  assert.equal(offset, 17);
  assert.equal(source.until, 80);
  r.advance(10);
  const shorter = withPromos(40, { elapsed: 70, duration: 110 });
  r.radio.sync(shorter);
  await flush();
  assert.equal(source.until, 70);
  assert.equal(r.starts.length, 2);
});

test("hidden station tries another permitted item on refusal and retires a timed out decode", async t => {
  for (const fault of ["revoked", "decode timeout"]) {
    const r = hiddenStation(t, async url => {
      if (url === original.audio_url && fault === "revoked") return { ok: false, status: 403 };
      return { ok: true, headers: { get: () => "25" }, arrayBuffer: async () => new ArrayBuffer(25) };
    });
    const item = withPromos();
    r.radio.sync(item);
    await flush();
    if (fault === "decode timeout") {
      const stale = r.decodes.shift();
      r.advance(8);
      r.fire(8000);
      stale(speech(180));
      await flush();
    }
    assert.ok(r.requests[0].signal.aborted);
    assert.equal(r.requests[1].url, item.playing.station_promos[0].audio_url);
    r.decodes.shift()(speech(24));
    await flush();
    assert.equal(r.starts.length, 1);
    assert.equal(r.starts[0].source.to, r.mixer.input("station"));
  }
});

test("hidden station abandons a pending decode on return and rechecks the current item", async t => {
  const r = hiddenStation(t);
  r.radio.sync(withPromos());
  await flush();
  const late = r.decodes.shift();
  r.advance(4);
  r.browser.document.visibilityState = "visible";
  r.audio.readyState = 4;
  r.radio.onVisible();
  r.radio.sync(withPromos(74));
  await flush();
  late(speech(180));
  await flush();
  assert.equal(r.requests[0].signal.aborted, true);
  assert.equal(r.audio.src, original.audio_url);
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.starts.length, 0);
});

test("hidden station resumes only the unheard tail when a cut is extended after the audio clock stopped", async t => {
  const slot = (elapsed, duration) => withPromos(duration - elapsed, {
    station_fallback: { ...original, seconds: 38, manual_only: false, music_after: 6 },
    elapsed, duration, started_at: 10, ends_at: 10 + duration,
  });
  for (const elapsed of [29, 30, 31, 39]) {
    const r = hiddenStation(t);
    r.radio.sync(slot(0, 30));
    await flush();
    r.decodes.shift()(speech(38));
    await flush();
    const node = r.starts[0].source;
    const delayed = node.onended;
    assert.equal(node.until, 30);
    r.advance(elapsed);
    r.radio.sync(slot(elapsed, 90));
    await flush();
    if (elapsed < 30) {
      assert.equal(r.requests.length, 1);
      assert.equal(node.until, 90);
      continue;
    }
    assert.ok(node.disconnected, String(elapsed));
    assert.equal(r.requests[1].url, original.audio_url);
    r.decodes.shift()(speech(38));
    await flush();
    delayed();
    await flush();
    assert.equal(r.starts.length, 2);
    assert.equal(r.starts[1].offset, 30);
    assert.equal(r.starts[1].source.until, 90);
    assert.equal(r.requests.length, 2);
  }
});

test("hidden station remembers the cut even if expiry is delivered before an extension", async t => {
  const slot = (elapsed, duration = 90, extra = {}) => withPromos(duration - elapsed, {
    station_fallback: { ...original, seconds: 38, manual_only: false, music_after: 6 },
    elapsed, duration, started_at: 10, ends_at: 10 + duration, ...extra,
  });
  const resume = ["timer", "ended", "return", "context", "same cut", "offline", "offline first", "relay"];
  for (const event of [...resume, "new channel", "new file", "new notice", "new song", "stop"]) {
    const r = hiddenStation(t);
    let onState;
    r.context.addEventListener = (name, fn) => { if (name === "statechange") onState = fn; };
    r.radio.sync(slot(0, 30));
    await flush();
    r.decodes.shift()(speech(38));
    await flush();
    const node = r.starts[0].source;
    r.advance(30);
    if (event === "timer") r.fire(30000);
    else if (event === "context") onState();
    else if (event === "return") {
      r.browser.document.visibilityState = "visible";
      r.audio.readyState = 4;
      r.radio.onVisible();
    } else if (event !== "offline first") node.onended();
    if (event.startsWith("offline")) {
      assert.equal(r.radio.keepStationAudio({ grace: false }), false);
      r.radio.stop({ interrupted: true });
    }
    r.advance(1);
    assert.ok(node.disconnected, event);
    if (event === "stop") { r.radio.toggleTune(); r.radio.toggleTune(); }
    if (event === "same cut") {
      r.radio.sync(slot(29, 30));
      await flush();
      assert.equal(r.requests.length, 1);
    }
    if (event === "relay") {
      const relay = slot(31);
      delete relay.playing.station_fallback;
      delete relay.playing.station_promos;
      relay.continuity = true;
      r.radio.sync(relay);
      await flush();
      assert.equal(r.requests.length, 1);
      r.advance(1);
    }
    const next = slot(event === "relay" ? 32 : 31);
    if (event === "new notice") next.playing.station_fallback.music_after = 9;
    if (event === "new channel") next.channel.id = "cinema";
    if (event === "new file") next.playing.station_fallback.audio_url = "/interval/" + "9".repeat(64) + ".mp3";
    if (event === "new song") next.playing.id = "successor";
    r.radio.sync(next, 0, { force: event.startsWith("offline") });
    await flush();
    if (event === "return") {
      assert.deepEqual(r.audio.plays, [30]);
      continue;
    }
    assert.equal(r.requests.at(-1).url, next.playing.station_fallback.audio_url);
    r.decodes.shift()(speech(38));
    await flush();
    assert.equal(r.starts[1].offset, resume.includes(event) ? 30 : 0, event);
    assert.equal(r.starts[1].source.until, 90);
  }
});

test("hidden station distinguishes a scheduled stop from natural EOF before the station timer", async t => {
  const slot = (elapsed, duration) => withPromos(duration - elapsed, {
    station_fallback: { ...original, seconds: 38, manual_only: false, music_after: 2 },
    elapsed, duration, started_at: 10, ends_at: 10 + duration,
  });
  for (const [length, event, drift] of [
    [38, "ended", 0.0002], [38, "ended", -0.0002], [38, "return", 0.0002],
    [38, "poll", 0.0002], [38, "visible poll", 0.0002],
    [12, "ended", 0.0002], [11.999, "ended", 0.0002],
  ]) {
    const r = hiddenStation(t);
    // A nonzero audio clock exercises a cut exactly at the recording's end.
    r.advance(4.016);
    r.radio.sync(slot(0, 12));
    await flush();
    r.decodes.shift()(speech(length));
    await flush();
    const node = r.starts[0].source;
    const ended = node.onended;
    r.advance(11.9984);
    r.context.currentTime = node.until + drift;
    if (event === "return") r.radio.onVisible();
    else ended();
    await flush();
    const visible = event === "visible poll";
    if (visible) {
      r.browser.document.visibilityState = "visible";
      r.radio.onVisible();
    }
    const poll = event === "poll" || visible;
    if (poll) {
      r.radio.sync(slot(11.9984, 12));
      await flush();
      assert.equal(r.requests.length, 1);
      r.advance(0.005);
      r.fire(2);
    }
    if (visible) r.audio.readyState = 4;
    const next = slot(poll ? 12.0034 : 11.9984, 90);
    r.radio.sync(next);
    await flush();
    if (visible) {
      assert.equal(r.audio.plays.length, 1);
      assert.ok(Math.abs(r.audio.plays[0] - 12) < 1e-9);
    } else if (length <= 12) {
      assert.equal(r.requests.at(-1).url, next.playing.station_promos[0].audio_url);
    } else {
      assert.equal(r.requests.length, 2);
      assert.equal(r.requests[1].url, original.audio_url);
      r.decodes.shift()(speech(length));
      await flush();
      if (event === "return") ended();
      await flush();
      assert.equal(r.starts.length, 2);
      assert.ok(Math.abs(r.starts[1].offset - 12) < 1e-9);
      assert.equal(r.requests.length, 2);
    }
  }
});

test("hidden station counts a finished feature before its queued ended event on a channel switch", async t => {
  for (const mode of ["switch", "retune", "partial"]) {
    const r = hiddenStation(t);
    const slot = left => withPromos(left, { station_fallback: null });
    const data = slot(90);
    const [first, second] = data.playing.station_promos;
    r.radio.sync(data);
    await flush();
    r.decodes.shift()(speech(first.seconds));
    await flush();
    const late = r.starts[0].source.onended;
    const elapsed = mode === "partial" ? 6 : first.seconds + .125;
    r.advance(elapsed);
    if (mode === "switch") {
      const other = slot(60);
      other.channel.id = "cinema";
      r.radio.sync(other);
      await flush();
    } else {
      r.radio.toggleTune();
      r.radio.toggleTune();
    }
    late();
    r.radio.sync(slot(90 - elapsed));
    await flush();
    assert.equal(r.requests.at(-1).url, (mode === "partial" ? first : second).audio_url, mode);
  }
});

test("hidden station rechecks wall time on context recovery before the next poll or timer", async t => {
  for (const wake of ["context", "visible", "both"]) {
    for (const asleep of [12, 25]) {
      const r = hiddenStation(t);
      let onState;
      r.context.addEventListener = (name, fn) => { if (name === "statechange") onState = fn; };
      r.context.removeEventListener = (name, fn) => { if (onState === fn) onState = null; };
      let ended = 0;
      r.radio.setOnTrackEnded(() => ended++);
      const card = withPromos(30);
      r.radio.sync(card);
      await flush();
      r.decodes.shift()(speech(180));
      await flush();
      const source = r.starts[0].source;
      assert.equal(source.until, 30);
      r.advance(9);
      r.context.state = "suspended";
      r.advance(asleep);
      r.context.state = "running";
      if (wake !== "visible") onState?.();
      if (wake !== "context") r.radio.onVisible();
      if (asleep === 12) {
        assert.equal(source.until, 18, wake);
        assert.equal(ended, 0);
        assert.ok(!source.stopped);
      } else {
        assert.ok(source.stopped && source.disconnected, wake);
        assert.equal(ended, 1);
        assert.equal(onState, null);
        r.radio.sync(card);
        await flush();
        assert.equal(r.requests.length, 1);
      }
    }
  }
});

test("hidden station keeps the same master when the context needs a gesture during decode", async t => {
  for (const blocked of ["refused", "pending"]) {
    const r = hiddenStation(t);
    const song = withPromos(90);
    r.radio.sync(song);
    await flush();
    r.advance(7);
    r.context.state = "suspended";
    r.context.resume = () => blocked === "refused"
      ? Promise.reject({ name: "NotAllowedError" }) : new Promise(() => {});
    r.decodes.shift()(speech(180));
    await flush();
    if (blocked === "pending") {
      assert.equal([...r.timers.values()].includes(8000), false);
      r.advance(1.2);
      r.fire(1200);
      await flush();
    }
    assert.equal(r.elements.hear.hidden, false);
    assert.equal([...r.timers.values()].includes(8000), false);
    assert.equal([...r.timers.values()].includes(90000), true);
    r.advance(8);
    r.context.resume = async () => { r.context.state = "running"; };
    r.radio.unmuteNow();
    await flush();
    assert.equal(r.requests.at(-1).url, original.audio_url);
    if (r.decodes.length) r.decodes.shift()(speech(180));
    await flush();
    assert.equal(r.starts.length, 1);
    assert.equal(r.starts[0].offset, 0);
    assert.equal(r.starts[0].source.to, r.mixer.input("music"));
    assert.ok(r.elements.hear.hidden);
  }
});

test("listener promos fill a short master once, preserve the live clock and give the mic back", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const slot = withPromos(218.748, { duration: 231, elapsed: 12.252 });
  const clips = slot.playing.station_promos;
  r.audio.duration = slot.playing.station_fallback.seconds = 140.748;
  r.radio.sync(slot);
  await flush();
  assert.equal(r.audio.src, original.audio_url);
  assert.equal(r.audio.to, r.mixer.input("music"));
  for (const clip of clips.slice(0, 3)) {
    r.advance(r.audio.duration);
    r.audio.currentTime = r.audio.duration;
    const ended = r.audio.onended;
    r.audio.duration = clip.seconds;
    ended();
    await flush();
    assert.equal(r.audio.src, clip.audio_url);
    assert.equal(r.audio.to, r.mixer.input("station"));
    assert.equal(r.audio.loop, false);
  }
  r.advance(24);
  r.audio.currentTime = 24;
  r.audio.onended();
  await flush();
  assert.deepEqual(r.audio.plays, [0, 0, 0, 0]);
  assert.equal(r.signals.length, 3);
  r.radio.sync(withPromos(7));
  await flush();
  assert.equal(r.signals.length, 3);
  r.radio.sync(conversation(false));
  await flush();
  assert.equal(r.decodes.length, 1);
  assert.ok(r.signals.every(osc => osc.disconnected));
});

test("listener promos keep only the playing feature when the relay takes over after a finished master", async t => {
  for (const returnAt of ["during", "after", "withdrawn"]) {
    const r = receiver();
    t.after(() => r.radio.stop());
    const data = left => withPromos(left);
    const slot = data(110);
    const [first, second] = slot.playing.station_promos;
    r.audio.readyState = 4;
    r.audio.duration = slot.playing.station_fallback.seconds = 20;
    r.radio.sync(slot);
    await flush();
    r.advance(20);
    r.audio.currentTime = 20;
    r.audio.duration = first.seconds;
    r.audio.onended();
    await flush();
    r.advance(5);
    r.audio.currentTime = 5;
    r.radio.sync(relaySong(85));
    await flush();
    assert.equal(r.audio.src, first.audio_url);
    assert.equal(r.audio.currentTime, 5);
    assert.ok(r.audio.onended);
    if (returnAt === "after") {
      r.advance(first.seconds - 5);
      r.audio.currentTime = first.seconds;
      r.audio.onended();
      await flush();
      r.radio.sync(relaySong(66));
      await flush();
      assert.deepEqual(r.audio.plays, [0, 0], "the relay cannot start a new feature");
      r.audio.duration = second.seconds;
      r.radio.sync(data(65));
      await flush();
      assert.equal(r.audio.src, second.audio_url);
      assert.deepEqual(r.audio.plays, [0, 0, 0]);
    } else {
      r.advance(2);
      r.audio.currentTime = 7;
      const next = data(83);
      if (returnAt === "withdrawn") delete next.playing.station_promos;
      r.radio.sync(next);
      await flush();
      assert.deepEqual(r.audio.plays, [0, 0]);
      if (returnAt === "withdrawn") assert.equal(r.audio.onended, null);
      else assert.equal(r.audio.currentTime, 7);
    }
  }
});

test("listener promos wait for the origin after a feature ends on a relay without a master", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const data = left => withPromos(left, { station_fallback: null });
  const [first, second] = data(90).playing.station_promos;
  r.audio.readyState = 4;
  r.audio.duration = first.seconds;
  r.radio.sync(data(90));
  await flush();
  r.advance(5);
  r.audio.currentTime = 5;
  r.radio.sync(relaySong(85));
  await flush();
  r.advance(first.seconds - 5);
  r.audio.currentTime = first.seconds;
  r.audio.onended();
  await flush();
  r.radio.sync(relaySong(65));
  await flush();
  assert.deepEqual(r.audio.plays, [0]);
  assert.equal(r.embed.children.length, 0, "do not open an unconnected provider on the relay");
  r.audio.duration = second.seconds;
  r.radio.sync(data(64));
  await flush();
  assert.equal(r.audio.src, second.audio_url);
});

test("listener promos keep the last signal across a delayed relay without extending the cut", async t => {
  for (const prior of ["none", "master", "promo"]) {
    const r = timedReceiver();
    t.after(() => r.radio.stop());
    const data = left => withPromos(left, { ends_at: 120, ...(prior === "master" ? {} : { station_fallback: null }) });
    if (prior !== "none") {
      const first = data(32);
      r.audio.duration = 24;
      if (prior === "master") first.playing.station_fallback.seconds = 24;
      r.radio.sync(first);
      await flush();
      r.advance(24);
      r.audio.currentTime = 24;
      r.audio.onended();
    } else r.radio.sync(data(8));
    await flush();
    assert.equal(r.signals.length, 3);
    r.advance(3);
    r.radio.sync(relaySong(7, { ends_at: 120 }), 0, { force: true });
    await flush();
    assert.equal(r.embed.children.length, 0, prior);
    assert.ok(r.signals.every(tone => !tone.disconnected), prior);
    assert.deepEqual([...r.timers.values()], [5000]);
    r.advance(1);
    r.radio.sync(data(6));
    await flush();
    assert.equal(r.signals.length, 3);
    assert.deepEqual([...r.timers.values()], [4000]);
    const extended = data(15);
    extended.playing.ends_at = 131;
    r.radio.sync(extended);
    await flush();
    assert.ok(r.signals.every(tone => tone.disconnected), "a longer window ends the short signal");
  }
});

test("listener promos cannot restart the closing signal from a delayed poll after its timer fires", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  const data = left => withPromos(left, { station_fallback: null, ends_at: 120 });
  r.radio.sync(data(8));
  await flush();
  r.advance(4);
  r.radio.sync(data(6));
  await flush();
  r.advance(4);
  r.fire(4000);
  assert.ok(r.signals.every(tone => tone.disconnected));
  r.advance(0.25);
  r.listening.select("station");
  await flush();
  assert.equal(r.signals.length, 3);
  assert.ok(r.signals.every(tone => tone.disconnected));
});

test("listener promos respect the closing cut when Tune In offers a cached song again", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  const data = (left, ends_at = 120) => withPromos(left, {
    station_fallback: null, ends_at, duration: ends_at, elapsed: ends_at - left,
  });
  r.radio.sync(data(8));
  r.advance(4);
  const cached = data(6);
  r.radio.sync(cached);
  r.advance(4);
  r.fire(4000);
  r.radio.toggleTune();
  r.advance(0.25);
  r.radio.toggleTune();
  r.radio.sync(cached, 4.25);
  await flush();
  assert.equal(r.signals.length, 3);
  assert.ok(r.signals.every(tone => tone.disconnected));
  r.radio.sync(data(1));
  assert.equal(r.signals.length, 3);
  r.radio.sync(data(4.75, 125));
  assert.equal(r.signals.length, 6, "an actual extension can play to the later cut");
});

test("listener promos honor automatic selection on a relay even after the only feature failed", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const slot = withPromos(65, { station_fallback: null });
  slot.playing.station_promos.length = 1;
  r.audio.duration = 24;
  r.radio.sync(slot);
  await flush();
  r.audio.onerror();
  await flush();
  r.advance(10);
  r.radio.sync(relaySong(55));
  await flush();
  assert.equal(r.embed.children.length, 0);
  assert.equal(r.signals.length, 0);
  assert.deepEqual(r.audio.plays, [0]);
});

test("listener promos never take a new file from a relay and stop on explicit withdrawal", async t => {
  const r = timedReceiver();
  t.after(() => r.radio.stop());
  r.radio.sync({ ...withPromos(90), continuity: true });
  await flush();
  assert.deepEqual(r.audio.plays, []);
  const closing = withPromos(8, { station_fallback: null });
  r.radio.sync(closing);
  await flush();
  assert.equal(r.signals.length, 3);
  r.advance(2);
  r.radio.sync(relaySong(6));
  await flush();
  assert.ok(r.signals.every(tone => !tone.disconnected));
  r.radio.sync(withPromos(5, { station_fallback: null, station_promos: [] }));
  await flush();
  assert.ok(r.signals.every(tone => tone.disconnected));
  assert.equal(r.embed.children.length, 0);
  assert.deepEqual(r.audio.plays, []);
});

test("listener promos wait for connected recordings and continue at their playhead on focus", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const local = { audio_url: "/track/local:alternate" };
  const data = left => withPromos(left, { station_fallback: null, track: { alternatives: [local] } });
  const clip = data(70).playing.station_promos[0];
  r.radio.sync(data(70));
  await flush();
  assert.equal(r.audio.src, local.audio_url);
  r.audio.duration = clip.seconds;
  r.audio.onerror();
  await flush();
  assert.equal(r.audio.src, clip.audio_url);
  r.advance(9);
  r.audio.currentTime = 9;
  r.radio.sync(data(61), 0, { force: true });
  await flush();
  assert.equal(r.audio.currentTime, 9);
  assert.equal(r.audio.src, clip.audio_url);
  assert.equal(r.audio.plays.filter(t => t === 0).length, 1);
});

test("listener promos never outlive a withdrawal or reopen a completed clip after a channel change", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const data = left => withPromos(left, { station_fallback: null });
  const [first, second] = data(90).playing.station_promos;
  r.audio.duration = first.seconds;
  r.radio.sync(data(90));
  await flush();
  assert.equal(r.audio.src, first.audio_url);
  r.advance(first.seconds);
  r.audio.currentTime = first.seconds;
  r.audio.onended();
  await flush();
  assert.equal(r.audio.src, second.audio_url);
  const other = ordinary(90, { id: "other" });
  other.playing.station_fallback = null;
  other.channel = { id: "cinema" };
  r.radio.sync(other);
  await flush();
  r.radio.sync(data(60));
  await flush();
  assert.equal(r.audio.src, second.audio_url);
  const stop = r.audio.onended;
  r.radio.sync(withPromos(58, { station_promos: [], station_fallback: null }));
  await flush();
  assert.equal(r.audio.onended, null);
  const count = r.audio.plays.length;
  stop();
  await flush();
  assert.equal(r.audio.plays.length, count);
});

test("listener promos do not displace a successful original or its one deferred startup retry", async t => {
  const video = { source: "youtube", video: "X".repeat(11) };
  for (const fail of [false, true]) {
    const r = videoReceiver();
    t.after(() => r.radio.stop());
    const state = withPromos(118, { track: video, station_fallback: null });
    r.radio.sync(state);
    await flush();
    if (!fail) {
      r.playing(2);
      r.advance(1);
      r.radio.sync(withPromos(117, { track: video, station_fallback: null }));
      await flush();
      assert.deepEqual(r.audio.plays, []);
      assert.equal(r.loads.length, 1);
      continue;
    }
    r.failed(5);
    await flush();
    assert.deepEqual(r.audio.plays, []);
    assert.equal(r.loads.length, 2);
    r.failed(5);
    await flush();
    assert.equal(r.audio.src, state.playing.station_promos[0].audio_url);
    assert.equal(r.loads.length, 2);
  }
});

test("listener promos require a final offer, a full fit and a station URL", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const pending = withPromos(60);
  delete pending.playing.station_fallback;
  pending.playing.station_fallback_pending = true;
  r.radio.sync(pending);
  await flush();
  assert.deepEqual(r.audio.plays, []);
  const denied = withPromos(48, { station_fallback: null });
  delete denied.playing.station_fallback;
  r.radio.sync(denied);
  await flush();
  assert.deepEqual(r.audio.plays, []);
  const choice = withPromos(23.5, { station_fallback: null });
  choice.playing.station_promos[1].audio_url = "/voice/unapproved.mp3";
  r.radio.sync(choice);
  await flush();
  assert.equal(r.audio.src, choice.playing.station_promos[3].audio_url);
  assert.deepEqual(r.audio.plays, [0]);
});

test("listener promos skip a late download instead of starting half a line", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const state = withPromos(27, { station_fallback: null });
  r.audio.readyState = 0;
  r.radio.sync(state);
  await flush();
  assert.deepEqual(r.audio.plays, []);
  r.advance(8);
  r.audio.readyState = 1;
  r.audio.duration = 24;
  r.audio.loadedmetadata();
  await flush();
  assert.deepEqual(r.audio.plays, []);
  r.radio.sync(conversation(false));
  await flush();
  assert.equal(r.decodes.length, 1);
});

test("listener promos save short pieces for the end and restore the music fader on the next track", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  const data = withPromos(43, { station_fallback: null });
  const short = { title: "Closing", seconds: 9, audio_url: "/interval/" + "f".repeat(64) + ".mp3" };
  data.playing.station_promos.unshift(short);
  r.audio.duration = 24;
  r.radio.sync(data);
  await flush();
  assert.equal(r.audio.src, data.playing.station_promos[1].audio_url);
  r.advance(24);
  r.audio.currentTime = 24;
  r.audio.duration = short.seconds;
  r.audio.onended();
  await flush();
  assert.equal(r.audio.src, short.audio_url);
  assert.equal(r.audio.to, r.mixer.input("station"));
  const local = { audio_url: "/track/local:nextsong" };
  r.audio.duration = 120;
  r.audio.currentTime = 0;
  r.radio.sync(withPromos(90, { id: "next", track: local }));
  await flush();
  assert.equal(r.audio.src, local.audio_url);
  assert.equal(r.audio.to, r.mixer.input("music"));
});

test("listener promos follow the station volume immediately without Web Audio", async t => {
  const r = receiver({ AudioContext: undefined, webkitAudioContext: undefined });
  t.after(() => r.radio.stop());
  r.radio.setVolume(80);
  r.audio.duration = 24;
  r.radio.sync(withPromos(80, { station_fallback: null }));
  await flush();
  assert.equal(r.audio.volume, 0.8);
  r.mixer.setLevel("station", 25);
  assert.equal(r.audio.volume, 0.2);
  r.mixer.toggleMute("station");
  assert.equal(r.audio.muted, true);
  r.mixer.setLevel("music", 50);
  assert.equal(r.audio.muted, true);
  r.mixer.toggleMute("station");
  assert.equal(r.audio.muted, false);
  assert.equal(r.audio.volume, 0.2);
  r.audio.duration = 120;
  r.radio.sync(withPromos(90, { id: "next", track: { audio_url: "/track/local:nextsong" } }));
  await flush();
  assert.equal(r.audio.volume, 0.4);
  r.mixer.toggleMute("station");
  assert.equal(r.audio.muted, false);
  assert.equal(r.audio.volume, 0.4);
});

test("listener promos do not turn an invalid offer into a tone", async t => {
  const r = receiver();
  t.after(() => r.radio.stop());
  r.radio.sync(withPromos(6, { station_fallback: null, station_promos: [null, { title: "Off air" }] }));
  await flush();
  assert.deepEqual(r.audio.plays, []);
  assert.equal(r.signals.length, 0);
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

function relaySong(remaining, extra) {
  const snapshot = ordinary(remaining, extra);
  // The public receiver remembers the song and its clock, never a fallback offer.
  delete snapshot.playing.station_fallback;
  return { ...snapshot, continuity: true };
}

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

test("report return distinguishes a paused Spotify widget from a buffering widget", async t => {
  for (const paused of [true, false]) {
    const r = deferredSpotify();
    t.after(() => r.radio.stop());
    const card = spotify("A");
    r.radio.sync(card);
    await flush();
    r.activate();
    await flush();
    const data = { playingURI: "spotify:track:" + card.playing.track.spotify_id };
    const start = r.handlers.playback_started;
    start({ data });
    r.handlers.playback_update({ data: { ...data, isPaused: paused, isBuffering: !paused } });
    r.radio.suspendForReport();
    start({ data });
    assert.equal(r.events.at(-1)[0], "pause");
    r.radio.onVisible();
    r.radio.sync({ ...card, playing: { ...card.playing, elapsed: 11 } });
    await flush();
    r.activate();
    await flush();
    assert.deepEqual(r.events.filter(([name]) => name === "seek").map(e => e[1]), paused ? [2] : [2, 11]);
    r.radio.sync({ state: "live", playing: song(4) });
    await flush();
    assert.deepEqual(r.audio.plays, [4]);
  }
});

test("closing a short report during the same voice rejoins without replaying the opening", async () => {
  const r = receiver();
  const now = elapsed => ({ state: "live", playing: voice(14, elapsed) });
  r.radio.sync(now(0));
  await flush();
  r.decodes.shift()(speech(14));
  await flush();
  r.advance(3);
  r.radio.suspendForReport();
  r.advance(1);
  r.radio.onVisible();
  r.radio.sync(now(4));
  await flush();
  r.decodes.shift()?.(speech(14));
  await flush();
  assert.deepEqual(r.starts.map(s => s.offset), [0, 4]);
  r.radio.stop();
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

test("MusicKit mkNaturalEndSeq prevents restart near end and on playbackStateDidChange ended", async t => {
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
    async open({ preferred, tune = true, locks = shared } = {}) {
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
        navigator: { locks },
        ...(preferred && { localStorage: { getItem: key => key === "masc.radio.player.v1" ? preferred : null, setItem() {} } }),
        fetch: async url => {
          urls.push(String(url));
          return { ok: true, json: async () => ({ token: "fixture" }) };
        },
        MusicKit: { configure: async () => tab.kit },
      } });
      Object.assign(tab, r, { playing: () => tab.kit.isPlaying });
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
const onlyApple = at => appleSongAt(at, { source: "apple_music", apple_song: "111" });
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

test("MusicKit mkFailedSeq triggers recovery retry on onVisible()", async t => {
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
