// Short station features in a hidden tab and between songs.

const { test } = require("node:test");
const assert = require("node:assert/strict");
const {
  flush, receiver, speech, conversation, videoReceiver, original, announcedSong, timedReceiver, ordinary,
  withPromos, relaySong,
} = require("./fixture.cjs");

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
