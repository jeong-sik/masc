// Songs on Spotify and SoundCloud.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const {
  flush, mount, receiver, voice, song, track, declaredVideo, spotify, apple, soundCloud, original,
  withOriginal, ordinary, withPromos, spotifyCards,
} = require("./fixture.cjs");

function spotifySetup() {
  const events = [];
  let ready;
  const start = receiver({
    SpotifyCard: {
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
  const { radio, spotifyFrame, heard } = receiver({
    SpotifyCard: {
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
  // The card is gone, and with it everything that it could still say.
  listener({ data: { isPaused: false } });
  assert.equal(spotifyFrame.children.length, 0);
  assert.equal(heard.size, 0);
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
    SpotifyCard: {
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
    SpotifyCard: {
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

test("a Spotify card that times out after its song hides the stage instead of leaving an idle player", async () => {
  const r = silentSpotify();
  const stage = r.elements["spotify-stage"];
  const song = spotify("A");
  song.playing.remaining = 0.1;
  r.radio.sync(song);
  assert.equal(stage.hidden, false);
  r.advance(0.25);
  r.expire();
  await flush();
  assert.equal(stage.hidden, true);
  assert.equal(r.spotifyFrame.children.length, 0);
});

function deferredSpotify() {
  const events = [];
  const handlers = {};
  let loaded;
  let ready = false;
  const r = receiver({
    SpotifyCard: {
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

test("Spotify confirms only the current URI and disposes each superseded controller", async () => {
  const controllers = [];
  const { radio, signal, advance } = receiver({
    SpotifyCard: {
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
  const r = receiver({ SpotifyCard: {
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

// Spotify's card loads and says nothing until `expire` ends the wait for it.
function silentSpotify(card) {
  const READY_MS = 8000;
  const deadlines = new Map();
  const r = receiver({
    SpotifyCard: card,
    setTimeout(fn, ms) {
      const timer = { fn };
      deadlines.set(timer, ms);
      return timer;
    },
    clearTimeout(timer) { deadlines.delete(timer); },
  }, {
    display: { "listening-status": {}, "np-title": {}, "np-kind": {}, "np-text": {} },
  });
  const waits = () => [...deadlines].filter(([, ms]) => ms === READY_MS).map(([timer]) => timer);
  return {
    ...r, waits,
    expire() {
      for (const timer of waits()) {
        deadlines.delete(timer);
        timer.fn();
      }
    },
  };
}

test("a Spotify card that never answers leaves the current song to its own play button", async () => {
  const r = silentSpotify();
  r.radio.sync(spotify("A"));
  await flush();
  assert.ok(!r.radio.manualSpotify("A"));
  r.radio.sync(spotify("B"));
  await flush();
  r.expire();
  await flush();
  const [frame, ...rest] = r.spotifyFrame.children;
  assert.equal(rest.length, 0);
  assert.ok(frame.src.includes("/embed/track/" + "B".repeat(22)));
  assert.ok(r.radio.manualSpotify("B"));
  assert.ok(!r.radio.manualSpotify("A"));
  assert.equal(r.heard.size, 0);
  assert.equal(r.waits().length, 0);
  r.radio.onVisible();
  r.radio.sync(spotify("B"));
  await flush();
  assert.equal(r.spotifyFrame.children[0], frame);
  r.radio.stop();
  assert.equal(r.spotifyFrame.children.length, 0);
});

test("a Spotify card that stays silent asks for a press until it plays", async () => {
  const handlers = {};
  const r = silentSpotify({
    createController(_mount, _card, done) {
      done({ addListener(event, fn) { handlers[event] = fn; }, play() {}, pause() {}, seek() {} });
    },
  });
  const report = isPaused => handlers.playback_update({
    data: { playingURI: "spotify:track:" + "A".repeat(22), isPaused, duration: 200000, position: 2000 },
  });
  r.radio.sync(spotify("A"));
  handlers.ready();
  await flush();
  report(true);
  assert.equal(r.radio.manualSpotify("A"), false);
  r.expire();
  assert.equal(r.radio.manualSpotify("A"), true);
  const prompt = r.elements["listening-status"].textContent;
  report(false);
  assert.equal(r.radio.manualSpotify("A"), false);
  assert.notEqual(r.elements["listening-status"].textContent, prompt);
  r.radio.sync(spotify("B"));
  handlers.ready();
  await flush();
  handlers.playback_started({ data: { playingURI: "spotify:track:" + "B".repeat(22) } });
  assert.equal(r.waits().length, 0);
  r.radio.stop();
});

test("the page hears only Spotify's own card", async () => {
  const played = [];
  const r = receiver({
    SpotifyCard: {
      createController(_mount, { uri }, done) { done({ play() { played.push(uri); }, pause() {}, seek() {} }); },
    },
  });
  r.radio.sync(spotify("A"));
  await flush();
  const source = r.spotifyFrame.children[0].contentWindow;
  const data = { type: "ready" };
  for (const event of [
    { source, data, origin: "https://example.org" }, { source: {}, data, origin: "https://open.spotify.com" },
    { source, data: null, origin: "https://open.spotify.com" },
  ]) r.say(event);
  await flush();
  assert.deepEqual(played, []);
  r.say({ source, data, origin: "https://open.spotify.com" });
  await flush();
  assert.deepEqual(played, ["spotify:track:" + "A".repeat(22)]);
  r.radio.stop();
});

test("a song that Spotify only previews goes to its next player, or stays and says so", async () => {
  for (const [alternatives, kept] of [[[{ source: "apple_music", apple_song: "111222" }], false], [[], true]]) {
    let update;
    const display = { "listening-status": {}, "np-title": {}, "np-kind": {}, "np-text": {} };
    const r = receiver({
      SpotifyCard: {
        createController(_mount, _card, done) {
          done({
            addListener(event, fn) {
              if (event === "ready") fn();
              if (event === "playback_update") update = fn;
            },
            play() {}, pause() {}, seek() {},
          });
        },
      },
    }, { display });
    const entry = spotify("A");
    entry.playing.track.alternatives = alternatives;
    const say = duration => update({
      data: { playingURI: "spotify:track:" + "A".repeat(22), isPaused: false, position: 2000, duration },
    });
    r.listening.select("spotify");
    r.radio.sync(entry);
    await flush();
    say(0);
    const before = display["listening-status"].textContent;
    assert.equal(r.spotifyFrame.children.length, 1);
    say(29713);
    await flush();
    assert.equal(r.spotifyFrame.children.length, kept ? 1 : 0);
    assert.equal(Boolean(r.embed.children[0]?.src.includes("111222")), !kept);
    assert.notEqual(display["listening-status"].textContent, before);
    assert.match(display["listening-status"].textContent, /30/);
    r.radio.stop();
  }
});

// Spotify's card answers, and `report` tells the page what it plays of song A.
function previewedSpotify() {
  let update;
  const r = silentSpotify({
    createController(_mount, _card, done) {
      done({
        addListener(event, fn) {
          if (event === "ready") fn();
          if (event === "playback_update") update = fn;
        },
        play() {}, pause() {}, seek() {},
      });
    },
  });
  const playingURI = "spotify:track:" + "A".repeat(22);
  return { ...r, report: state => update({ data: { playingURI, isPaused: false, duration: 29713, ...state } }) };
}

test("a previewed song moves on when a later poll offers another player, unless the listener paused it", async () => {
  for (const [heard, moves] of [
    [{ position: 5000 }, true], [{ position: 29713 }, true], [{ position: 5000, isPaused: true }, false],
  ]) {
    const r = previewedSpotify();
    const poll = alternatives => {
      const entry = spotify("A");
      entry.playing.track.alternatives = alternatives;
      return entry;
    };
    r.listening.select("spotify");
    r.radio.sync(poll([]));
    await flush();
    r.report({ position: 2000 });
    r.report(heard);
    r.radio.sync(poll([]));
    await flush();
    assert.equal(r.spotifyFrame.children.length, 1);
    r.radio.sync(poll([{ source: "apple_music", apple_song: "111222" }]));
    await flush();
    assert.equal(r.spotifyFrame.children.length, moves ? 0 : 1);
    assert.equal(Boolean(r.embed.children[0]?.src.includes("111222")), moves);
    r.radio.stop();
  }
});

test("a preview that is already over keeps its notice, and a new choice of player clears it", async () => {
  const r = previewedSpotify();
  const notice = () => r.elements["listening-status"].textContent;
  r.listening.select("spotify");
  r.radio.sync(spotify("A"));
  await flush();
  // The listener joined after the preview's last second, so nothing sounds.
  r.report({ position: 29713 });
  const preview = notice();
  assert.match(preview, /30/);
  r.expire();
  await flush();
  assert.equal(notice(), preview);
  assert.ok(!r.radio.manualSpotify("A"));
  r.listening.select("spotify");
  await flush();
  assert.doesNotMatch(notice(), /30/);
  r.radio.stop();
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

test("a pending Spotify card follows a closer cut for the same recording", async () => {
  for (const kind of ["segment", "track", "stage"]) {
    for (const silent of [true, false]) {
      const r = silent ? silentSpotify() : spotifySetup();
      r.radio.sync(spotifyCut(kind, 118, 2));
      await flush();
      r.advance(0.2);
      r.radio.sync(spotifyCut(kind, 119.8, 0.2));
      // A delayed older sample must not move the cut back.
      r.radio.sync(spotifyCut(kind, 119, 1));
      r.advance(0.5);
      if (silent) r.expire();
      else r.connect();
      await flush();
      assert.equal(r.spotifyFrame.children.length, 0, kind);
      assert.equal(r.radio.manualSpotify("slot"), false);
      if (!silent) assert.deepEqual(r.events.filter(([k]) => k !== "pause"), []);
      r.radio.stop();
    }
  }
});

test("a delayed Spotify poll cannot extend the cut beyond the station's actual extension", async () => {
  for (const kind of ["segment", "track", "stage"]) {
    for (const [extend, wait, live] of [[0, 0.5, false], [5, 0.5, true], [5, 5.5, false]]) {
      for (const silent of [true, false]) {
        const r = silent ? silentSpotify() : spotifySetup();
        r.radio.sync(spotifyCut(kind, 118, 2));
        await flush();
        r.advance(1.8);
        r.radio.sync(spotifyCut(kind, 118.2, 1.8 + extend));
        r.advance(wait);
        if (silent) r.expire();
        else r.connect();
        await flush();
        if (silent) assert.equal(r.spotifyFrame.children.length, live ? 1 : 0, kind);
        else assert.deepEqual(r.events.filter(([k]) => k !== "pause"),
          live ? [["seek", 120], ["play", "spotify:track:" + "A".repeat(22)]] : [], kind);
        r.radio.stop();
      }
    }
  }
});

test("a Spotify card that is loading follows a changed channel or cue URI", async () => {
  for (const kind of ["segment", "track", "stage"]) {
    for (const change of ["channel", "recording"]) {
      const r = silentSpotify();
      const song = change === "recording" ? "B" : "A";
      const channel = change === "channel" ? "cinema" : "main";
      r.radio.sync(spotifyCut(kind, 119, 1));
      await flush();
      r.advance(1.1);
      r.radio.sync(spotifyCut(kind, 20, 100, song, channel));
      r.expire();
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

test("a Spotify card that times out after a stop never comes back", async () => {
  const r = silentSpotify();
  r.radio.sync(spotify("A"));
  r.radio.stop();
  r.expire();
  await flush();
  assert.equal(r.spotifyFrame.children.length, 0);
  assert.equal(r.heard.size, 0);
  assert.equal(r.waits().length, 0);
});

test("a manual Spotify prompt retires when its controls become unavailable", async () => {
  for (const action of ["music", "mute", "volume", "desktop"]) {
    const r = silentSpotify();
    r.radio.sync(spotify("A"));
    r.expire();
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
    r.expire();
    await flush();
    assert.equal(r.radio.manualSpotify("A"), true, action);
    assert.equal(status.textContent, prompt);
    assert.ok(!status.hidden && !stage.hidden && !stage.inert);
  }
});

test("a silent Spotify card gives the song to an approved alternative and the next song tries it again", async () => {
  const r = silentSpotify();
  const entry = spotify("A");
  entry.playing.track.alternatives = [{ source: "apple_music", apple_song: "111222" }];
  r.radio.sync(entry);
  r.expire();
  await flush();
  assert.equal(r.spotifyFrame.children.length, 0);
  assert.ok(r.embed.children[0]?.src.includes("111222"));
  r.radio.sync(spotify("B"));
  assert.ok(r.spotifyFrame.children[0]?.src.includes("B".repeat(22)));
  assert.equal(r.embed.children.length, 0);
  r.expire();
  await flush();
  assert.ok(r.radio.manualSpotify("B"));
  r.radio.stop();
});

test("a manual Spotify card survives focus while the same song is playing", async () => {
  const r = receiver({ SpotifyCard: { createController() { throw new Error("offline"); } } });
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

test("a legacy SoundCloud URL still plays when the selector has no matching provider", async t => {
  const { radio, embed } = receiver();
  t.after(() => radio.stop());
  radio.sync(track("url-only", { url: "https://soundcloud.com/artist/song" }));
  await flush();
  assert.match(embed.children[0].src, /soundcloud/);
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

// A page whose Spotify stage can move to the mini player's window. `inMini`
// holds what listens for messages there, and `close` closes that window.
function spotifyInMini(t) {
  const cards = spotifyCards();
  const inMini = new Set();
  let close;
  const stands = extra => ({ ...mount(), appendedTo(parent) { this.parentElement = parent; }, ...extra });
  const pipDoc = {
    visibilityState: "visible", head: mount(), body: mount(), addEventListener() {},
    createElement: () => ({ ...mount(), addEventListener() {}, getContext: () => null }),
  };
  const below = {};
  const column = { insertBefore(element, next) { Object.assign(element, { parentElement: column, next }); } };
  const stage = stands({ parentElement: column, nextElementSibling: below });
  const standsIn = () => stage.parentElement === column ? r.browser.document : pipDoc;
  Object.defineProperty(stage, "ownerDocument", { get: standsIn });
  const r = receiver({
    SpotifyCard: cards.card,
    documentPictureInPicture: { requestWindow: async () => pipWin },
  }, { display: {
    "spotify-stage": stage, "video-booth": stands(), "video-booth-slot": mount(),
    "spotify-player": Object.defineProperty(mount(), "ownerDocument", { get: standsIn }),
  } });
  const pipWin = {
    document: pipDoc, closed: false, focus() {}, close() {},
    addEventListener(name, fn) {
      if (name === "pagehide") close = fn;
      if (name !== "message") return;
      inMini.add(fn);
      r.heard.add(fn);
    },
    removeEventListener(name, fn) {
      if (name === "message" && inMini.delete(fn)) r.heard.delete(fn);
    },
  };
  pipDoc.defaultView = pipWin;
  t.after(() => r.radio.stop());
  r.listening.select("spotify");
  return {
    ...r, ...cards, inMini, isHome: () => stage.parentElement === column && stage.next === below,
    async open() { await r.radio.openMiniPlayer("main"); await flush(); },
    async close() { close(); await flush(); },
    async sync(id) {
      const data = spotify(id);
      data.playing.track.alternatives = [{ source: "local", audio_url: "/track/local:abcdefgh" }];
      r.radio.sync(data);
      await flush();
    },
  };
}

const spotifyUri = id => "spotify:track:" + id.repeat(22);

test("the mini player keeps Spotify playing behind other windows and gives the card back when it closes", async t => {
  const r = spotifyInMini(t);
  await r.sync("A");
  r.report({ position: 2000 });
  assert.equal(r.inMini.size, 0);
  await r.open();
  // Moving the card reloads it, and it answers the window that it stands in.
  assert.deepEqual(r.played, [spotifyUri("A"), spotifyUri("A")]);
  assert.equal(r.inMini.size, 1);
  r.browser.document.visibilityState = "hidden";
  await r.sync("B");
  assert.equal(r.radio.listeningState().source, "spotify");
  assert.equal(r.played.at(-1), spotifyUri("B"));
  // Back in a page that nobody can see, the card would be silent.
  await r.close();
  assert.equal(r.isHome(), true);
  assert.equal(r.spotifyFrame.children.length, 0);
  assert.equal(r.radio.listeningState().source, "local");
});

test("a paused Spotify song waits in the window that it moves to and joins the station when played there", async t => {
  const r = spotifyInMini(t);
  await r.sync("A");
  r.report({ position: 2000 });
  r.report({ position: 3000, isPaused: true });
  await r.open();
  assert.deepEqual(r.opened, [spotifyUri("A"), spotifyUri("A")]);
  assert.equal(r.played.length, 1);
  assert.equal(r.inMini.size, 1);
  // The listener presses play on the card, which starts from the beginning.
  r.advance(20.5);
  r.report({ position: 0 });
  assert.deepEqual(r.seeks, [2, 22]);
  r.report({ position: 22000 });
  assert.deepEqual(r.seeks, [2, 22]);
  r.report({ position: 23000, isPaused: true });
  await r.close();
  assert.equal(r.opened.length, 3);
  assert.equal(r.played.length, 1);
  assert.equal(r.inMini.size, 0);
  r.advance(10);
  r.report({ position: 0 });
  assert.deepEqual(r.seeks, [2, 22, 32]);
});

test("a Spotify song that was buffering plays on in the mini player", async t => {
  const r = spotifyInMini(t);
  await r.sync("A");
  r.report({ position: 2000 });
  r.report({ position: 3000, isBuffering: true });
  await r.open();
  assert.deepEqual(r.played, [spotifyUri("A"), spotifyUri("A")]);
  assert.equal(r.inMini.size, 1);
});
