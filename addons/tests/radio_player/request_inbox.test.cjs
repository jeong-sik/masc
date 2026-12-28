// Exercise pending reads and failures that are hard to time in the browser.
// radio_request_browser.py covers the real storage, station and player.
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const source = readFileSync(path.join(__dirname, "../../radio/site/request_inbox.js"), "utf8");
const settle = () => new Promise(resolve => setImmediate(resolve));
const received = {
  state: "received", query: "After the rain", created_at: 100, started_at: null, ended_at: null, kind: null, replay: null,
};
const spoken = {
  ...received, state: "finished", kind: "voice", started_at: 200, ended_at: 220,
  replay: { programme_id: "a".repeat(64), segment_id: "b".repeat(64) },
};

function inbox() {
  const nodes = new Map(), events = {}, timers = new Set(), calls = [], plays = [];
  const state = {
    channel: "movie",
    page: async () => ({ total: 1, entries: [{ id: "1".repeat(32), at: 1000 }] }),
    answer: async channel => ({ channel, items: [received] }),
    clear: async () => {},
  };
  function element() {
    const handlers = {};
    return {
      hidden: false, disabled: false, children: [], dataset: {}, textContent: "",
      append(...items) { this.children.push(...items); },
      replaceChildren(...items) { this.children = items; },
      addEventListener(name, handle) { handlers[name] = handle; },
      click() { if (!this.disabled) return handlers.click(); },
      toggle(open) { this.open = open; handlers.toggle(); },
      setAttribute(name, value) { this[name] = value; },
      focus() { document.activeElement = this; },
      scrollIntoView() {},
    };
  }
  const get = key => {
    if (!nodes.has(key)) nodes.set(key, element());
    return nodes.get(key);
  };
  const document = {
    hidden: false, getElementById: get, createElement: element,
    addEventListener(name, handle) { events[name] = handle; },
  };
  const window = { RadioRequestReceipts: state };
  vm.runInNewContext(source, {
    window, document, AbortController,
    setTimeout(fn) { timers.add(fn); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
    async fetch(url, options) {
      const data = JSON.parse(options.body);
      calls.push({ url, options, data });
      const body = await state.answer(data.channel);
      return { ok: true, json: async () => body };
    },
  });
  const view = window.RadioRequestInbox.bind({
    channel: () => state.channel, t: en => en, date: time => String(time),
    replay: { reply: (target, signal) => { plays.push({ target, signal }); return true; } },
  });
  const rows = () => get("inbox-items").children;
  return {
    state, view, calls, timers, plays, rows, get, events, document,
    async open() { get("request-inbox").toggle(true); await settle(); },
    async refresh() { await get("inbox-refresh").click(); await settle(); },
  };
}

test("late storage and server responses cannot cross a channel switch", async () => {
  const { state, calls, view, open, rows, refresh } = inbox();
  const normal = state.page;
  let finishRead;
  state.page = () => new Promise(resolve => { finishRead = resolve; });
  await open();
  state.page = normal;
  state.channel = "music";
  view.configure();
  finishRead({ total: 1, entries: [{ id: "2".repeat(32), at: 1000 }] });
  await settle();
  assert.deepEqual(calls.map(call => call.data), [{ channel: "music", submission_ids: ["1".repeat(32)] }]);
  const first = calls[0];
  assert.equal(first.url, "/request/status");
  assert.equal(first.options.method, "POST");
  assert.equal(first.options.redirect, "error");
  assert.equal(first.options.cache, "no-store");

  const confirmed = state.answer;
  let late;
  state.answer = from => new Promise(resolve => { late = () => resolve({ channel: from, items: [spoken] }); });
  const reading = refresh();
  await settle();
  state.answer = confirmed;
  state.channel = "movie";
  view.configure();
  assert.equal(calls[1].options.signal.aborted, true);
  late();
  await reading;
  assert.equal(rows()[0].dataset.state, "received");
});

test("a malformed or failed read clears the old reply and waits for an explicit retry", async () => {
  const { open, state, rows, timers, refresh } = inbox();
  await open();
  for (const invalid of [
    { channel: "another", items: [spoken] },
    { channel: "movie", items: [] },
    { channel: "movie", items: [{ ...spoken, state: "queued" }] },
    { channel: "movie", items: [{ ...spoken, kind: "track" }] },
    { channel: "movie", items: [{ ...spoken, replay: { ...spoken.replay, programme_id: "../private" } }] },
    { channel: "movie", items: [{ ...spoken, ended_at: null }] },
    null,
  ]) {
    state.answer = async channel => ({ channel, items: [spoken] });
    await refresh();
    assert.equal(rows()[0].dataset.state, "finished");
    state.answer = async () => {
      if (!invalid) throw new Error("station disconnected");
      return invalid;
    };
    await refresh();
    assert.equal(rows().length, 0);
    assert.equal(timers.size, 0);
  }
});

test("only the visible inbox follows a request and stale entries disappear when the tab hides", async () => {
  const { open, state, timers, calls, rows, document, events, plays } = inbox();
  assert.equal(calls.length, 0);
  await open();
  for (const entry of [
    null,
    { ...received, kind: "track", state: "queued" },
    { ...received, kind: "voice", state: "playing", started_at: 160 },
    { ...spoken, state: "interrupted", replay: null },
    spoken,
  ]) {
    state.answer = async channel => ({ channel, items: [entry] });
    const [tick] = timers;
    timers.delete(tick);
    await tick();
    assert.equal(rows()[0].dataset.state, entry?.state ?? "unconfirmed");
    const actions = rows()[0].children.filter(node => node.type === "button");
    assert.equal(actions.length, entry?.replay ? 1 : 0);
    if (actions.length) await actions[0].click();
  }
  assert.deepEqual(plays.map(play => play.target), [spoken.replay]);
  document.hidden = true;
  events.visibilitychange();
  assert.equal(rows().length, 0);
  assert.equal(timers.size, 0);
});

test("a failed clear preserves the entries and a late read cannot restore a cleared history", async () => {
  const { open, state, get, rows, refresh } = inbox();
  await open();
  state.clear = async () => { throw new Error("Storage not writable"); };
  get("inbox-clear").click();
  await get("inbox-confirm").click();
  assert.equal(rows().length, 1);
  assert.equal(get("inbox-confirm").disabled, false);
  get("inbox-cancel").click();
  await settle();
  let respond;
  state.answer = channel => new Promise(resolve => { respond = () => resolve({ channel, items: [spoken] }); });
  const reading = refresh();
  await settle();
  state.clear = async channel => {
    assert.equal(channel, "movie");
    state.page = async () => ({ total: 0, entries: [] });
  };
  get("inbox-clear").click();
  await get("inbox-confirm").click();
  respond();
  await reading;
  assert.equal(rows().length, 0);
  assert.equal(get("inbox-footer").hidden, true);
});
