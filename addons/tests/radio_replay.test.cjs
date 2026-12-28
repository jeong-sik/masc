const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");
const code = fs.readFileSync(path.join(__dirname, "../radio/site/replay.js"), "utf8");

const HOUR = 3600;
const talk = (id, at) => ({ id, kind: "voice", speaker: "Host", text: `line ${id}`, started_at: at, audio_url: `/replays/voice/${id}.mp3` });
const song = (id, at) => ({ id, kind: "track", title: `song ${id}`, started_at: at, track: {} });
const programmes = [
  { id: "today", title: "Morning", started_at: 30 * HOUR, seconds: 600 },
  { id: "yesterday", title: "Morning", started_at: 6 * HOUR, seconds: 1200 },
  { id: "evening", title: "Evening", started_at: 5 * HOUR, seconds: 60 },
];

function page({ items = [song("s0", 1), talk("a", 2), song("s1", 3), talk("b", 4), talk("c", 5)], live = true } = {}) {
  class Node {
    constructor(tag) {
      Object.assign(this, { tag, children: [], listeners: {}, attributes: {}, dataset: {}, textContent: "", className: "", hidden: false, disabled: false, offsetTop: 0, clientHeight: 0 });
      this.classes = new Set();
      this.classList = { toggle: (name, on) => { if (on) this.classes.add(name); else this.classes.delete(name); } };
    }
    append(...nodes) { for (const node of nodes) { node.parent = this; this.children.push(node); } }
    replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
    remove() { this.parent.children = this.parent.children.filter((node) => node !== this); }
    setAttribute(name, value) { this.attributes[name] = value; }
    removeAttribute(name) { delete this.attributes[name]; if (name === "src") this.src = ""; }
    querySelector() { return this.children.find((node) => node.attributes.role === "status") ?? null; }
    addEventListener(name, fn) { this.listeners[name] = fn; }
    fire(name) { return this.listeners[name]?.(); }
    focus() { this.focused = true; }
    scrollIntoView() { this.scrolled = true; }
    get text() { return this.textContent + this.children.map((node) => node.text).join(" "); }
  }
  const audio = new Node("audio");
  Object.assign(audio, {
    src: "", paused: true, error: null, refuse: null, played: [],
    play() {
      if (this.refuse) return Promise.reject(Object.assign(new Error("refused"), { name: this.refuse }));
      this.paused = false;
      this.played.push(this.src);
      return Promise.resolve();
    },
    pause() { this.paused = true; }, load() {},
  });
  const parts = Object.fromEntries(["deck", "title", "status", "lines", "pause", "back", "next", "close", "card", "list", "picks"].map((id) => [id, new Node(id)]));
  const state = { live, volume: 0.5, channel: "main", asked: [], down: false };
  const window = { navigator: {} };
  vm.runInNewContext(code, { window, document: { createElement: (tag) => new Node(tag) }, Map, Date, Promise, encodeURIComponent });
  const replay = window.RadioReplay.create({
    parts: { audio, ...parts },
    words: {
      replay: "Past", reply: "Reply", play: "Play", pause: "Pause", tap: "Tap", none: "None", failed: "Failed",
      day: (at) => `day ${Math.floor(at / 86400)}`, clock: (at) => `${at / HOUR}h`, length: (s) => `${s / 60}m`,
      programme: (one) => one.title,
    },
    fetchJson: async (url) => {
      state.asked.push(url);
      if (state.down) throw new Error("down");
      return url.startsWith("/replays?") ? { programmes } : { channel: state.replyChannel ?? state.channel, items };
    },
    channel: () => state.channel, level: () => state.volume,
    fillRow: (row, { title, sub }) => { row.append(title); row.sub = sub; return row; },
    songRow: (row, item) => { row.textContent = item.title; return row; },
    face: () => null,
    onStart: () => { state.wasLive = state.live; state.live = false; },
    onEnd: (rejoin, tune) => { state.live = rejoin && (tune || state.wasLive); },
  });
  const settle = () => new Promise((done) => setImmediate(done));
  const openCard = async () => { parts.card.open = true; parts.card.fire("toggle"); await settle(); };
  const tabs = () => parts.list.children[0].children;
  const rows = () => parts.list.children[1].children.map((li) => li.children[0]);
  const play = async (index = 0) => { await openCard(); rows()[index].fire("click"); await settle(); };
  return { replay, audio, parts, state, settle, openCard, tabs, rows, play };
}

test("lists airings by day and plays the talk in order, passing over songs", async () => {
  const { audio, parts, state, tabs, rows, play, replay } = page();
  await play();
  assert.deepEqual(tabs().map((tab) => [tab.textContent, tab.attributes["aria-pressed"]]), [["day 1", "true"], ["day 0", "false"]]);
  assert.deepEqual(rows().map((row) => [row.children[0].textContent, row.sub]), [["Morning", "30h · 10m"]]);
  tabs()[1].fire("click");
  assert.deepEqual(rows().map((row) => row.children[0].textContent), ["Morning", "Evening"]);
  assert.equal(tabs()[1].attributes["aria-pressed"], "true");
  assert.deepEqual(state.asked, ["/replays?ch=main", "/replays/today?ch=main"]);
  assert.equal(state.live, false);
  assert.equal(replay.active, true);
  assert.equal(parts.lines.children.length, 5);
  audio.fire("ended");
  audio.fire("ended");
  assert.deepEqual(audio.played, ["/replays/voice/a.mp3", "/replays/voice/b.mp3", "/replays/voice/c.mp3"]);
  assert.equal(audio.volume, 0.5);
  audio.fire("ended");
  assert.equal(replay.active, false);
  assert.equal(parts.deck.hidden, true);
  assert.equal(state.live, true);
});

test("a listener steps through the lines and returns to live", async () => {
  const { audio, parts, state, play } = page();
  await play();
  assert.equal(parts.back.disabled, true);
  parts.next.fire("click");
  assert.equal(parts.back.disabled, false);
  assert.equal(parts.lines.children[3].classes.has("is-current"), true);
  parts.back.fire("click");
  parts.lines.children[4].children[0].fire("click");
  assert.equal(parts.next.disabled, true);
  assert.deepEqual(audio.played.map((url) => url.at(-5)), ["a", "b", "a", "c"]);
  parts.pause.fire("click");
  assert.equal(audio.paused, true);
  parts.close.fire("click");
  assert.equal(audio.src, "");
  assert.equal(state.live, true);
});

test("turning live on ends the replay without turning live on twice", async () => {
  const { state, play, replay } = page({ live: false });
  await play();
  replay.stop({ rejoin: false });
  assert.equal(state.live, false);
  assert.equal(replay.active, false);
});

test("one missing recording is skipped, and two in a row stop with a message", async () => {
  const { audio, parts, play } = page();
  await play();
  audio.fire("error");
  assert.equal(audio.src, "/replays/voice/b.mp3");
  audio.fire("playing");
  audio.fire("error");
  assert.equal(audio.src, "/replays/voice/c.mp3");
  audio.fire("error");
  assert.equal(audio.src, "/replays/voice/c.mp3");
  assert.equal(parts.status.textContent, "Failed");
  // A recording that failed to load may still say it is playing.
  Object.assign(audio, { error: {}, paused: false });
  const before = audio.played.length;
  parts.pause.fire("click");
  assert.deepEqual(audio.played.slice(before), ["/replays/voice/c.mp3"]);
});

test("a browser that refuses to start asks for one more press", async () => {
  const { audio, parts, play, settle } = page();
  audio.refuse = "NotAllowedError";
  await play();
  await settle();
  assert.equal(parts.status.textContent, "Tap");
  assert.equal(parts.pause.textContent, "Play");
  audio.refuse = null;
  parts.pause.fire("click");
  assert.equal(audio.paused, false);
});

test("mute silences a phone that ignores the volume", async () => {
  const { audio, state, play, replay } = page();
  await play();
  state.volume = 0;
  replay.relevel();
  assert.equal(audio.muted, true);
});

test("an open drawer shows the airings of its own programme", async () => {
  const { parts, replay, settle, state } = page();
  replay.pick({ title: "Morning" });
  await settle();
  assert.equal(parts.picks.hidden, false);
  assert.deepEqual(parts.picks.children.filter((n) => n.tag === "button").map((n) => n.textContent), ["day 1 · 10m", "day 0 · 20m"]);
  replay.pick({ title: "Never aired" });
  await settle();
  assert.equal(parts.picks.hidden, true);
  assert.equal(state.asked.length, 1);
});

test("a station that does not answer says so, and the next press asks again", async () => {
  const { parts, state, openCard, rows } = page();
  state.down = true;
  await openCard();
  await openCard();
  assert.equal(parts.list.children.filter((n) => n.textContent === "Failed").length, 1);
  state.down = false;
  await openCard();
  assert.equal(rows().length, 1);
  assert.equal(parts.list.text.includes("Failed"), false);
});

test("another channel starts from its own list and ends the replay", async () => {
  const { parts, state, play, openCard, replay } = page();
  await play();
  state.channel = "second";
  replay.forget();
  assert.equal(replay.active, false);
  assert.equal(parts.card.open, false);
  await openCard();
  assert.equal(state.asked.at(-1), "/replays?ch=second");
});

const answer = { programme_id: "today", segment_id: "b" };

test("the inbox plays just the linked answer and returns to the listening channel", async () => {
  const { audio, state, replay, parts, play } = page();
  assert.equal(await replay.reply(answer, new AbortController().signal), true);
  assert.deepEqual(state.asked, ["/replays/today?ch=main"]);
  assert.deepEqual(audio.played, ["/replays/voice/b.mp3"]);
  assert.equal(parts.pause.focused, true);
  assert.equal(parts.deck.scrolled, true);
  assert.equal(parts.lines.children[0].attributes["aria-current"], "true");
  assert.equal(parts.lines.children[0].text.includes("line b"), true);
  assert.equal(parts.next.hidden, true);
  assert.equal(state.live, false);
  audio.fire("ended");
  assert.equal(replay.active, false);
  assert.equal(state.live, true);
  assert.deepEqual(audio.played, ["/replays/voice/b.mp3"]);
  await play();
  assert.equal(parts.next.hidden, false);
  assert.equal(audio.src, "/replays/voice/a.mp3");
});

test("a missing or mismatched answer never interrupts live or starts a different recording", async () => {
  const selected = talk("b", 2);
  const items = [talk("a", 1), selected, talk("c", 3)];
  const { replay, audio, state } = page({ items });
  const check = () => replay.reply(answer, new AbortController().signal);
  state.replyChannel = "cinema";
  assert.equal(await check(), false);
  state.replyChannel = "main";
  selected.audio_url = "/replays/voice/c.mp3";
  assert.equal(await check(), false);
  items.splice(1, 1);
  assert.equal(await check(), false);
  assert.equal(replay.active, false);
  assert.equal(state.live, true);
  assert.deepEqual(audio.played, []);
});

test("a channel switch, inbox dismissal or new playback supersedes a pending answer", async () => {
  const { replay, state, audio } = page();
  const scope = new AbortController();
  const cancelled = replay.reply(answer, scope.signal);
  scope.abort();
  await cancelled;
  const switched = replay.reply(answer, new AbortController().signal);
  state.channel = "cinema";
  replay.forget();
  await switched;
  const stopped = replay.reply(answer, new AbortController().signal);
  replay.stop({ rejoin: false });
  await stopped;
  assert.equal(replay.active, false);
  assert.deepEqual(audio.played, []);
});

test("withdrawing the file after opening the programme never advances to another speaker", async () => {
  const { audio, parts, state, replay } = page({ live: false });
  await replay.reply(answer, new AbortController().signal);
  audio.fire("error");
  assert.deepEqual(audio.played, ["/replays/voice/b.mp3"]);
  assert.equal(parts.lines.children.length, 0);
  assert.equal(parts.status.textContent, "Failed");
  parts.close.fire("click");
  assert.equal(state.live, true);
  assert.equal(audio.src, "");
});
