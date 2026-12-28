const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const vm = require("node:vm");
const settle = () => new Promise(resolve => setImmediate(resolve));

function fixture() {
  const elements = new Map(), events = {}, reads = [], checks = [], lines = [], handoffs = [];
  let id = "main", accept = true, inCall = false, volume = 0.6;
  const counters = { paused: 0, resumed: 0, cancelled: 0, focused: 0 };
  function element(name) {
    if (!elements.has(name)) elements.set(name, {
      name, dataset: {}, disabled: false, hidden: false, open: false, value: "",
      showModal() { this.open = true; }, close() { this.open = false; },
      setAttribute(attr, value) { this[attr] = value; },
      scrollIntoView() { this.revealed = (this.revealed ?? 0) + 1; },
      click() { if (!this.disabled && !this.hidden) return this.onclick(); },
      type(value) { this.value = value; this.oninput(); }, focus() {},
    });
    return elements.get(name);
  }
  function on(name, fn) { events[name] = fn; }
  const voices = [{ lang: "ko-KR", localService: false }, { lang: "en-US", localService: true }];
  const context = vm.createContext({
    navigator: { mediaDevices: { getUserMedia() { assert.fail("microphone opened"); } } },
    document: {
      getElementById: key => key.startsWith("preview-") ? element(key.slice(8)) : null,
      addEventListener: on,
    },
    addEventListener: on, AbortController,
    RTCPeerConnection: class {}, AudioContext: class {}, isSecureContext: true,
    RadioPlayer: { outputLevel: () => volume },
    RadioLivePeer: {
      check(signal, progress) { return new Promise(resolve => checks.push({ signal, progress, resolve })); },
      checkAudio(signal) { return new Promise(resolve => checks.push({ signal, resolve, audio: true })); },
    },
    SpeechSynthesisUtterance: class { constructor(text) { this.text = text; } },
    speechSynthesis: {
      addEventListener: on, getVoices: () => voices, speak: utterance => lines.push(utterance),
      cancel() { counters.cancelled++; },
    },
    fetch(url, options) {
      return new Promise(resolve => reads.push({
        url, options, reply(facts) { resolve({ ok: Boolean(facts), json: async () => facts }); },
      }));
    },
  });
  context.window = context;
  for (const name of ["listening", "live_tools", "live_preview"]) {
    const file = name + ".js";
    vm.runInContext(readFileSync(join(__dirname, "../../radio/site", file), "utf8"), context, { filename: file });
  }
  context.RadioListening.configure("ko");
  const preview = context.RadioLivePreview.bind({
    language: (_, ko) => ko, channel: () => id, inCall: () => inCall,
    interrupt() { counters.paused++; return () => { counters.resumed++; }; },
    useDraft(draft) {
      if (!accept) return;
      handoffs.push({ ...draft });
      return () => { counters.focused++; };
    },
  });
  function configure(state, channel = "main") {
    id = channel;
    preview.configure(state, { id, name: channel });
  }
  configure("preview");
  return {
    get: element, context, preview, events, reads, checks, voices, lines, handoffs, counters, configure,
    accept(value) { accept = value; }, inCall(value) { inCall = value; }, volume(value) { volume = value; },
  };
}

const playing = {
  channel: "main", requests_open: true, song: { artist: "Duo", title: "Two" },
  previous_song: { title: "One" },
};

test("only the direct receiver opens tools, and only the selected tool does work", () => {
  const f = fixture();
  const buttons = ["open", "open-script", "open-check"].map(f.get);
  f.inCall(true);
  for (const button of buttons) button.click();
  assert.equal(f.preview.active(), false);
  f.inCall(false);
  for (const state of ["ready", "configuration", "preview"]) {
    f.configure(state);
    f.get("open-check").click();
    assert.equal(f.get("check").hidden, false);
    assert.equal(f.get("songs").hidden, true);
    f.get("run").click();
    assert.ok(!f.checks.at(-1).signal.aborted);
    f.get("dismiss").click();
    assert.ok(f.checks.at(-1).signal.aborted);
    f.get("open-script").click();
    assert.equal(f.get("script").hidden, false);
    f.get("host").type("A line I wrote");
    f.get("next").click();
    assert.ok(f.get("line").textContent.includes("A line I wrote"));
    f.get("dismiss").click();
    f.get("open").click();
    assert.ok(f.preview.active());
    f.get("dismiss").click();
    assert.ok(f.reads.at(-1).options.signal.aborted);
  }
  for (const state of [undefined, null, "unknown"]) {
    f.configure(state);
    for (const button of buttons) {
      assert.ok(button.hidden);
      button.click();
    }
    assert.equal(f.preview.active(), false);
  }
  assert.equal(f.reads.length, 3);
  assert.equal(f.checks.length, 3);
  assert.equal(f.lines.length, 0);
  assert.equal(f.counters.paused, 0);
  assert.deepEqual(f.handoffs, []);
});

test("choose either aired song, edit, decline replacement, then move the draft without sending", async () => {
  const f = fixture(), get = f.get;
  get("open").click();
  get("note").type("  저녁 산책  ");
  assert.ok(get("apply").disabled);
  f.reads[0].reply(playing);
  await settle();
  get("now").click();
  assert.equal(get("query").value, "Duo · Two");
  get("last").click();
  assert.equal(get("query").value, "One");
  f.configure("ready");
  assert.ok(f.preview.active());
  assert.equal(get("query").value, "One");
  assert.equal(get("note").value.trim(), "저녁 산책");
  f.accept(false);
  get("apply").click();
  assert.ok(f.preview.active());
  assert.equal(f.handoffs.length, 0);
  get("query").type("  One again ");
  f.accept(true);
  get("apply").click();
  assert.equal(f.preview.active(), false);
  assert.deepEqual(f.handoffs, [{ channel: "main", query: "One again", note: "저녁 산책" }]);
  assert.equal(f.counters.focused, 1);
  assert.equal(get("note").value, "");
  assert.deepEqual(f.reads.map(({ url, options }) => [url, options.method || "GET"]),
    [["/live/context?ch=main", "GET"]]);
});

test("failed lookups, closed requests and replies from an old tab or channel cannot move a draft", async () => {
  const f = fixture(), get = f.get;
  get("open").click();
  get("query").type("Edited title");
  get("refresh").click();
  assert.ok(f.reads[0].options.signal.aborted);
  f.reads[1].reply({ ...playing, requests_open: false });
  f.reads[0].reply(playing);
  await settle();
  assert.ok(get("apply").disabled);
  for (const unavailable of [null, { ...playing, channel: "cinema" }]) {
    get("refresh").click();
    f.reads.at(-1).reply(unavailable);
    await settle();
    assert.ok(get("now").disabled);
    assert.ok(get("apply").disabled);
  }
  f.preview.reading(true);
  f.reads.at(-1).reply(playing);
  await settle();
  assert.ok(get("apply").disabled);
  f.preview.reading(false);
  const pending = f.reads.at(-1);
  get("studio").click();
  assert.ok(pending.options.signal.aborted);
  get("listener").click();
  f.reads.at(-1).reply(playing);
  await settle();
  assert.equal(get("query").value, "Edited title");
  assert.equal(get("apply").disabled, false);
  f.configure("preview", "cinema");
  get("open").click();
  f.reads.at(-1).reply({ channel: "cinema", requests_open: true });
  pending.reply(playing);
  await settle();
  assert.ok(get("now").disabled);
  assert.equal(get("query").value, "");
  assert.equal(f.handoffs.length, 0);
});

test("text rehearsal works without a local voice and never selects a remote or foreign voice", () => {
  const f = fixture(), get = f.get;
  get("open").click();
  get("studio").click();
  get("host").type("계세요?");
  get("panel").type("네.");
  get("next").click();
  assert.match(get("line").textContent, /계세요/);
  get("next").click();
  assert.match(get("line").textContent, /네\./);
  assert.ok(get("read").disabled);
  f.volume(0);
  f.voices.push({ lang: "ko_KR", localService: true }, { lang: "ko-KR", localService: true });
  f.events.voiceschanged();
  assert.ok(get("read").disabled);
  f.volume(0.6);
  f.events.voiceschanged();
  get("read").click();
  assert.equal(f.lines[0].voice, f.voices[2]);
  assert.equal(f.lines[0].text, "계세요?");
  assert.equal(f.lines[0].volume, 0.6);
  assert.ok(f.preview.busy());
  f.lines[0].onend();
  assert.equal(f.lines[1].voice, f.voices[3]);
  assert.equal(f.lines[1].text, "네.");
  f.lines[1].onend();
  assert.equal(f.preview.busy(), false);
  assert.equal(f.counters.paused, 1);
  assert.equal(f.counters.resumed, 1);
  assert.equal(f.counters.cancelled, 0);
});

test("an interrupted line cannot resume a hidden or changed channel or interrupt the next run", () => {
  const f = fixture(), get = f.get;
  f.voices.push({ lang: "ko", localService: true });
  get("open").click();
  get("studio").click();
  get("read").click();
  f.context.document.hidden = true;
  f.events.visibilitychange();
  assert.equal(f.counters.cancelled, 1);
  assert.equal(f.counters.resumed, 0);
  f.context.document.hidden = false;
  get("read").click();
  f.lines[0].onerror();
  f.lines[0].onend();
  assert.ok(f.preview.busy());
  f.configure("ready", "cinema");
  f.lines[1].onend();
  assert.equal(f.lines.length, 2);
  assert.equal(f.counters.cancelled, 2);
  assert.equal(f.counters.resumed, 0);
  assert.equal(f.preview.active(), false);
});

test("only the current run can report success, and changing views cancels a pending device check", async () => {
  const f = fixture(), get = f.get;
  const state = () => get("result").dataset.state;
  get("open").click();
  get("device").click();
  const first = get("run").click();
  assert.equal(state(), "busy");
  get("run").click();
  assert.ok(f.checks[0].signal.aborted);
  const second = get("run").click();
  f.checks[0].resolve("passed");
  await first;
  assert.equal(state(), "busy");
  get("listener").click();
  assert.ok(f.checks[1].signal.aborted);
  f.checks[1].resolve("passed");
  await second;
  get("device").click();
  assert.equal(state(), "cancelled");
  const third = get("run").click();
  f.checks[2].resolve("passed");
  await third;
  assert.equal(state(), "passed");
  get("dismiss").click();
  f.context.RTCPeerConnection = undefined;
  get("open").click();
  get("device").click();
  assert.ok(get("run").disabled);
  assert.equal(state(), "unsupported");
  const sound = get("audio").click();
  assert.equal(f.checks[3].audio, true);
  f.checks[3].resolve("passed");
  await sound;
  assert.equal(get("audio-result").dataset.state, "passed");
  assert.equal(state(), "unsupported");
});

test("a network failure leaves the separate local audio result intact", async () => {
  const f = fixture(), get = f.get;
  get("open").click();
  get("device").click();
  const audio = get("audio").click();
  assert.ok(get("run").disabled);
  f.checks[0].resolve("passed");
  await audio;
  const network = get("run").click();
  assert.ok(get("audio").disabled);
  f.checks[1].resolve("gathering");
  await network;
  assert.equal(get("audio-result").dataset.state, "passed");
  assert.equal(get("result").dataset.state, "gathering");
  assert.equal(get("audio").disabled, false);
});

test("only the current network check can update progress or end a retry", async () => {
  const f = fixture(), get = f.get;
  get("open").click();
  get("device").click();
  const result = get("result");
  const first = get("run").click();
  f.checks[0].progress("finding");
  const searching = result.textContent;
  f.checks[0].progress("connecting");
  assert.notEqual(result.textContent, searching);
  assert.equal(result.dataset.state, "busy");
  f.checks[0].resolve("unreachable");
  await first;
  assert.equal(result.dataset.state, "unreachable");
  assert.ok(result.revealed > 0);
  const second = get("run").click();
  f.checks[1].progress("reconnecting");
  const waiting = result.textContent;
  const reveals = result.revealed;
  f.checks[0].progress("connecting");
  assert.equal(result.textContent, waiting);
  assert.equal(result.revealed, reveals);
  assert.equal(get("audio").disabled, true);
  f.checks[1].resolve("disconnected");
  await second;
  assert.equal(result.dataset.state, "disconnected");
  assert.equal(get("audio").disabled, false);
});
