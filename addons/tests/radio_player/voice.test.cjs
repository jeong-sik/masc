// Spoken lines: hosts, guests, handovers and the preparation of the next line.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const { webcrypto } = require("node:crypto");
const {
  flush, media, mount, receiver, speech, voice, song, stage, conversation, station, programme, bridge, track,
  declaredVideo, spotify, apple, tabSession, timedReceiver,
} = require("./fixture.cjs");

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

const nextId = "a".repeat(64);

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

const beforeVoice = (id = nextId, channel = "main") => ({
  state: "live", channel: { id: channel }, playing: { ...song(150), remaining: 15 }, next_voice_id: id,
});

const liveVoice = buffer_key => ({
  state: "live", channel: { id: "main" }, playing: { ...voice(10, 0), id: nextId, buffer_key },
});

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
