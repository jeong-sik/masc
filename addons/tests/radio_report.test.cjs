const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

const report = new vm.Script(fs.readFileSync(require.resolve("../radio/site/report.js"), "utf8"));
const cut = {
  segment_id: "intro", video_id: "ABCDEFGHIJK", credit: "지역 방송", current: true,
  published_on: "2026-12-11", start_ms: 31500, end_ms: 48200, duration_ms: 126000,
};
const states = { UNSTARTED: -1, ENDED: 0, PLAYING: 1, PAUSED: 2, BUFFERING: 3 };

function setup() {
  let now = 0, timer, frame, player;
  const target = () => ({ addEventListener(name, handler) { this[name] = handler; } });
  const browser = {
    ...target(), location: { origin: "https://radio.example" },
    document: { ...target(), createElement: target },
    AbortController,
    performance: { now: () => now },
    setTimeout(fn) { timer = fn; return 1; }, clearTimeout() { timer = null; },
    requestAnimationFrame(fn) { frame = fn; return 1; }, cancelAnimationFrame() { frame = null; },
    IntersectionObserver: class { observe() {} disconnect() {} },
  };
  browser.window = browser;
  report.runInNewContext(browser);
  const calls = [];
  const dialog = { ...target(), showModal() { this.open = true; }, close() { this.open = false; } };
  const replay = { ...target(), focus() {} }, back = target(), heading = {}, message = {};
  const session = browser.RadioReport.create({
    dialog, replay, back, heading, message,
    frame: { replaceChildren(child) { this.firstChild = child; }, getBoundingClientRect: () => ({}) },
    frameVisible: () => !browser.offScreen,
    suspend: () => calls.push("suspend"), resume: () => calls.push("resume"),
    level: () => 0.4, loaded: p => p?.loaded || 0, readyMs: 8000,
    load: async () => ({
      PlayerState: states,
      Player: class {
        constructor(_, opts) { player = this; this.events = opts.events; }
        state(data) { this.events.onStateChange({ data }); }
        destroy() { calls.push("destroy"); }
        setVolume(v) { assert.equal(v, 40); }
        loadVideoById(item) { calls.push({ ...item }); this.time = item.startSeconds; this.id = item.videoId; }
        getVideoData() { return { video_id: this.id }; }
        getCurrentTime() { return this.time; }
        getDuration() { return this.duration ?? 126; }
      },
    }),
  });
  return {
    session, browser, calls, dialog, replay, back, message, heading,
    async ready(cue = cut) {
      session.update(cue);
      await new Promise(resolve => setImmediate(resolve));
      player?.events.onReady({ target: player });
      return player;
    },
    tick(ms) { now += ms; frame?.(); },
    expire() { timer?.(); },
  };
}

test("no video on a poll, an exact range on click, and a single rejoin after the broadcast moves on", async () => {
  const r = setup();
  const p = await r.ready();
  assert.deepEqual(r.calls, []);
  r.session.open(cut);
  assert.deepEqual(r.calls, ["suspend", { videoId: cut.video_id, startSeconds: 31.5, endSeconds: 48.2 }]);
  assert.match(r.heading.textContent, /0:31\.5–0:48\.2/);
  p.state(states.PLAYING);
  r.session.update({ ...cut, current: false });
  assert.equal(r.session.active(), true);
  p.time = 48.2;
  r.tick(17);
  p.state(states.ENDED);
  p.events.onError();
  assert.deepEqual(r.calls.slice(2), ["destroy", "resume"]);
  assert.equal(r.dialog.open, false);
});

test("no whole report, invalid cut, autoplay on a blocked frame, or stale revocation callback", async () => {
  const r = setup();
  for (const bad of [{ start_ms: 0, end_ms: 126000 }, { end_ms: 126001 }, { start_ms: 31000.5 }]) {
    r.session.open({ ...cut, ...bad });
  }
  assert.deepEqual(r.calls, []);
  const p = await r.ready();
  r.session.open(cut);
  p.events.onAutoplayBlocked();
  assert.equal(r.replay.hidden, false);
  r.expire();
  assert.equal(r.calls.length, 2);
  r.replay.click();
  assert.deepEqual(r.calls[1], r.calls[2]);
  r.session.update(null);
  const next = { ...cut, segment_id: "new" };
  await r.ready(next);
  r.session.open(next);
  p.state(states.ENDED);
  p.events.onError();
  assert.equal(r.session.active(), true);
  r.session.update({ ...next, start_ms: next.start_ms + 1000 });
  assert.equal(r.session.active(), false);
});

test("wait for a growing buffer and a listener pause, retire a stalled player after resuming", async () => {
  const r = setup();
  const p = await r.ready();
  r.session.open(cut);
  p.loaded = 0.2;
  r.expire();
  p.state(states.PLAYING);
  p.state(states.PAUSED);
  r.tick(12000);
  assert.equal(r.session.active(), true);
  p.state(states.BUFFERING);
  p.loaded = 0.4;
  r.tick(7000);
  p.state(states.PLAYING);
  r.tick(2000);
  assert.equal(r.session.active(), true);
  p.state(states.UNSTARTED);
  r.tick(6001);
  assert.equal(r.session.active(), false);
  assert.match(r.message.textContent, /재생할 수 없습니다/);
});

test("return on a seek outside the cut, a different recording, a hidden page or manual exit", async () => {
  for (const leave of [
    (r, p) => { p.time = 2; r.tick(17); },
    (r, p) => { p.id = "ZZZZZZZZZZZ"; r.tick(17); },
    (r, p) => { p.duration = 40; r.tick(17); },
    (r, p) => { p.duration = 60; r.tick(17); },
    r => { r.browser.document.hidden = true; r.browser.document.visibilitychange(); },
    r => { r.browser.offScreen = true; r.browser.resize(); },
    r => r.back.click(),
    r => r.dialog.cancel({ preventDefault() {} }),
  ]) {
    const r = setup();
    const p = await r.ready();
    r.session.open(cut);
    p.state(states.PLAYING);
    leave(r, p);
    assert.deepEqual(r.calls.slice(2), ["destroy", "resume"]);
  }
});

test("a cut can start at the exact reviewed millisecond but not just before it", async () => {
  const r = setup();
  const cue = { ...cut, start_ms: 32001, end_ms: 48200 };
  const p = await r.ready(cue);
  r.session.open(cue);
  p.state(states.PLAYING);
  assert.equal(r.session.active(), true, "the exact start is playable");
  p.time = cue.start_ms / 1000 - 0.00001;
  r.tick(16);
  assert.equal(r.session.active(), false, "an actual seek below the start is rejected");
});

test("the player closes at the exact end even when converting back to milliseconds loses precision", async () => {
  const r = setup();
  const cue = { ...cut, end_ms: 32001 };
  const p = await r.ready(cue);
  r.session.open(cue);
  p.state(states.PLAYING);
  assert.equal(r.session.active(), true);
  p.time = cue.end_ms / 1000;
  r.tick(16);
  assert.equal(r.session.active(), false, "the exact end must close");
});

test("a valid passage can end at the exact source duration", async () => {
  const r = setup();
  const cue = { ...cut, start_ms: 31000, end_ms: 32001, duration_ms: 32001 };
  const p = await r.ready(cue);
  p.duration = cue.duration_ms / 1000;
  r.session.open(cue);
  p.state(states.PLAYING);
  assert.equal(r.session.active(), true, "the exact source duration is sufficient");
});
