// Exercise the receiver, dialog and submit handler with storage, network
// and audio adapters. The browser suite uses real IndexedDB and HTTP.
const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const vm = require("node:vm");

const settle = () => new Promise(resolve => setImmediate(resolve));
const source = file => readFileSync(join(__dirname, "../../radio/site", file), "utf8");

function receiver(availability = "ready", receipt) {
  const elements = new Map();
  const requests = [], calls = [], events = {}, pageEvents = {};
  let tuned = true;
  function element(id) {
    const handlers = {};
    const attributes = new Map();
    return {
      id, dataset: {}, children: [], open: false, hidden: false, disabled: false, value: "", style: {},
      classList: { add() {}, remove() {}, toggle() {} },
      set textContent(text) { this.children = []; this.text = text; },
      get textContent() { return this.text || ""; },
      appendChild(child) { this.children.push(child); }, append(...children) { this.children.push(...children); },
      setAttribute(name, value) { attributes.set(name, String(value)); },
      getAttribute(name) { return attributes.get(name) ?? null; },
      removeAttribute(name) { attributes.delete(name); },
      addEventListener(name, listener) { handlers[name] = listener; },
      emit(name, event = { preventDefault() {} }) { return handlers[name](event); },
      click() { if (!this.disabled && !this.hidden) return this.emit("click"); },
      showModal() { this.open = true; }, close() { this.open = false; },
      focus() { env.document.activeElement = this; }, scrollIntoView() {},
    };
  }
  const get = id => {
    if (!elements.has(id)) elements.set(id, element(id));
    return elements.get(id);
  };
  const env = vm.createContext({
    document: {
      hidden: false, getElementById: get, createElement: element, querySelectorAll: () => [],
      addEventListener(name, listener) { (events[name] ||= []).push(listener); },
    },
    addEventListener(name, listener) { (pageEvents[name] ||= []).push(listener); },
    isSecureContext: true, AudioContext: class {}, RTCPeerConnection: class {},
    navigator: { language: "ko", mediaDevices: { getUserMedia() { assert.fail("physical microphone"); } } },
    crypto: {}, RadioLiveTools: {}, RadioLivePeer: {},
    RadioRequestReceipts: {
      async reserve() { return { id: require("node:crypto").randomBytes(16).toString("hex"), release() {} }; },
    },
    RadioLiveAudio: {
      open(options) {
        calls.push(options);
        options.onStatus("connected");
        return {
          stop() {
            options.onStatus("closing");
            options.onEnd({ problem: null, incomplete: false });
          },
          mute(value) { options.muted = value; },
        };
      },
    },
    RadioPlayer: {
      isTuned() { return tuned; }, toggleTune() { tuned = !tuned; return tuned; },
      sync() {}, stop() {},
    },
    location: { search: "?ch=main", href: "http://127.0.0.1/?ch=main" },
    history: { replaceState() {} }, URL, URLSearchParams, AbortController,
    setTimeout, clearTimeout, setInterval() {}, confirm: () => true,
    async fetch(path, request) {
      const url = new URL(path, "http://127.0.0.1");
      const ch = url.searchParams.get("ch");
      let result = {};
      if (url.pathname === "/station") result = {
        station: { name: "Test", language: "ko" }, selected_channel: ch, schedule: [],
        channels: [{ id: "main", name: "Main" }, { id: "cinema", name: "Cinema" }],
        capabilities: { live_voice: availability },
      };
      if (url.pathname === "/on-air") result = {
        channel: { id: ch, name: ch }, state: "live", show: { title: "One" },
        playing: { id: "sound", kind: "voice", duration: 30, elapsed: 1 }, up_next: [],
      };
      if (url.pathname === "/request") {
        const body = JSON.parse(request.body);
        requests.push(body);
        if (typeof receipt === "function") return receipt(body);
        result = receipt ?? { accepted: true, request_id: "id", channel: body.channel, repeated: false };
        return { ok: true, status: 201, json: async () => result };
      }
      return { ok: true, status: 200, json: async () => result };
    },
  });
  env.window = env;
  for (const script of ["live_room.js", "app.js"]) vm.runInContext(source(script), env, { filename: script });
  return { get, calls, requests, env, events, isTuned: () => tuned };
}

test("only the human submit sends the reviewed draft, without the former track identifiers", async () => {
  const { get, calls, requests, isTuned, env } = receiver();
  await settle();
  get("req-query").value = "Old";
  get("req-video").value = "video";
  get("req-track-id").value = "catalog";
  get("live-open").click();
  assert.equal(calls.length, 0);
  get("live-start").click();
  assert.equal(isTuned(), false);
  assert.equal(calls[0].mode, "listener");
  get("live-mute").click();
  assert.equal(calls[0].muted, true);
  calls[0].onDraft({ channel: "main", query: "First choice", note: "Story" });
  env.confirm = () => false;
  get("live-apply").click();
  assert.equal(get("req-query").value, "Old");
  env.confirm = () => true;
  get("live-apply").click();
  assert.equal(isTuned(), true);
  assert.equal(get("req-query").value, "First choice");
  assert.equal(env.document.activeElement, get("req-query"));
  assert.deepEqual(requests, []);
  get("req-query").value = "Second choice";
  await get("request-form").emit("submit");
  assert.equal(requests.length, 1);
  const { submission_id, ...payload } = requests[0];
  assert.match(submission_id, /^[a-f0-9]{32}$/);
  assert.equal(get("req-listener").placeholder, "청취자");
  assert.deepEqual(payload, { channel: "main", listener: "", query: "Second choice", note: "Story" });
  assert.equal(get("req-query").value, "");
  assert.equal(get("req-note").value, "");
});

test("missing or unrelated receipts keep the request in the form and never repeat it", async () => {
  for (const receipt of [{ accepted: true, channel: "main", repeated: false },
    { accepted: true, channel: "cinema", request_id: "other", repeated: false },
    { accepted: true, channel: "main", request_id: "missing-replay-flag" },
    { accepted: true, channel: "main", request_id: "wrong-type", repeated: "false" },
    { accepted: false, channel: "main", request_id: "refused", repeated: true }]) {
    const { get, calls, requests } = receiver("ready", receipt);
    await settle();
    get("live-open").click();
    get("live-start").click();
    calls[0].onDraft({ channel: "main", query: "One song", note: "Good luck" });
    get("live-apply").click();
    await get("request-form").emit("submit");
    await settle();
    assert.equal(get("req-query").value, "One song");
    assert.equal(get("req-note").value, "Good luck");
    assert.equal(get("request-submit").disabled, true);
    await get("request-form").emit("submit");
    assert.equal(requests.length, 1);
  }
});

test("a lost receipt after storage blocks another submit, even after edits or another draft", async () => {
  const stored = [];
  const { get, calls, requests } = receiver("ready", body => {
    stored.push(body);
    if (stored.length === 1) throw new TypeError("connection closed after commit");
    return { status: 201, json: async () => ({ accepted: true, request_id: "next", channel: body.channel, repeated: false }) };
  });
  await settle();
  const submit = () => get("request-form").emit("submit");
  const edit = (id, value) => {
    get(id).value = value;
    get(id).emit("input");
  };
  const apply = () => {
    get("live-open").click();
    get("live-start").click();
    calls.at(-1).onDraft({ channel: "main", query: "Late show", note: "For you" });
    get("live-apply").click();
  };
  apply();
  await submit();
  assert.equal(stored.length, 1);
  assert.equal(get("request-submit").disabled, true);
  assert.equal(get("req-note").value, "For you");
  assert.ok(get("req-feedback").textContent);
  await submit();
  edit("req-listener", "Somebody");
  assert.equal(get("request-submit").disabled, false);
  edit("req-listener", "");
  edit("req-note", " For\nyou ");
  assert.equal(get("request-submit").disabled, true);
  // A second submit event must be guarded independently of the button.
  get("request-submit").disabled = false;
  await submit();
  assert.equal(requests.length, 1);
  edit("req-query", "Another song");
  assert.equal(get("request-submit").disabled, false);
  await submit();
  assert.equal(get("req-query").value, "");
  apply();
  assert.equal(get("request-submit").disabled, true);
  await submit();
  assert.deepEqual(stored.map(body => body.query), ["Late show", "Another song"]);
});

test("a late server failure locks the original channel and draft, not the next edit", async () => {
  let respond, started;
  const posted = new Promise(resolve => { started = resolve; });
  const { get, requests } = receiver("ready", () => new Promise(resolve => { respond = resolve; started(); }));
  await settle();
  const query = get("req-query");
  query.value = "First";
  const pending = get("request-form").emit("submit");
  await posted;
  query.value = "Next";
  query.emit("input");
  assert.equal(get("request-submit").disabled, true);
  respond({ status: 500, json: async () => ({ error: "internal" }) });
  await pending;
  assert.equal(query.value, "Next");
  assert.equal(get("request-submit").disabled, false);
  query.value = "First";
  query.emit("input");
  assert.equal(get("request-submit").disabled, true);
  get("channels").children[1].click();
  await settle();
  assert.equal(get("request-submit").disabled, false);
  get("channels").children[0].click();
  await settle();
  assert.equal(get("request-submit").disabled, true);
  await get("request-form").emit("submit");
  assert.equal(requests.length, 1);
});

test("an explicit refusal lets the listener retry and receive a valid receipt", async () => {
  let refused = true;
  const { get, requests } = receiver("ready", body => refused
    ? { status: 429, json: async () => ({ error: "too many" }) }
    : { status: 201, json: async () => ({ accepted: true, request_id: "id", channel: body.channel, repeated: false }) });
  await settle();
  get("req-query").value = "Try again";
  await get("request-form").emit("submit");
  assert.equal(get("request-submit").disabled, false);
  assert.equal(get("req-query").value, "Try again");
  refused = false;
  await get("request-form").emit("submit");
  assert.equal(requests.length, 2);
  assert.equal(get("req-query").value, "");
});

test("a retry after a lost receipt uses the submitted ID through a refusal and an edit", async () => {
  let opened = 0, confirmed = 0, refuse;
  const { get, requests, env } = receiver("ready", body => {
    if (requests.length === 1) throw new Error("no reply");
    if (requests.length === 2) return new Promise(resolve => { refuse = resolve; });
    return { status: 201, json: async () => ({ accepted: true, request_id: "original", channel: body.channel, repeated: true }) };
  });
  env.RadioRequestReceipts.reserve = async () => {
    opened++;
    return { id: "a".repeat(32), release() { confirmed++; } };
  };
  await settle();
  const retry = get("request-retry");
  const form = get("request-form");
  get("req-query").value = "A request";
  get("req-note").value = "one\ntwo";
  await form.emit("submit");
  assert.equal(retry.hidden, false);
  get("req-note").value = "another note";
  get("req-note").emit("input");
  assert.equal(retry.hidden, true);
  await retry.emit("click");
  assert.equal(requests.length, 1);
  get("req-note").value = " one  two ";
  get("req-note").emit("input");
  retry.focus();
  const sending = retry.click();
  assert.equal(retry.getAttribute("aria-disabled"), "true");
  assert.equal(retry.hidden, false);
  await retry.emit("click");
  assert.equal(requests.length, 2);
  refuse({ status: 429, json: async () => ({ error: "later" }) });
  await sending;
  assert.equal(env.document.activeElement, retry);
  assert.equal(confirmed, 0);
  assert.equal(retry.hidden, false);
  assert.equal(retry.getAttribute("aria-disabled"), "false");
  assert.equal(get("request-submit").disabled, true);
  await retry.click();
  assert.deepEqual(requests.map(r => r.submission_id), Array(3).fill("a".repeat(32)));
  assert.equal(opened, 1);
  assert.equal(confirmed, 1);
  assert.equal(retry.hidden, true);
  assert.equal(get("req-query").value, "A request");
  assert.equal(get("req-note").value, " one  two ");
  assert.equal(get("request-submit").disabled, false);
  assert.equal(env.document.activeElement, get("req-feedback"));
});

test("a mismatched receipt releases that ID but needs a separate action to send again", async () => {
  let released = 0;
  const { get, requests, env } = receiver("ready", body => {
    if (requests.length === 1) return { status: 409, json: async () => ({ reason: "submission_mismatch" }) };
    return { status: 201, json: async () => ({ accepted: true, request_id: "new", channel: body.channel, repeated: false }) };
  });
  env.RadioRequestReceipts.reserve = async () => ({
    id: String(released).repeat(32), release() { released++; },
  });
  await settle();
  const submit = () => get("request-form").emit("submit");
  get("req-query").value = "From the catalogue";
  await submit();
  assert.equal(released, 1);
  assert.equal(requests.length, 1);
  assert.equal(get("req-query").value, "From the catalogue");
  assert.equal(get("request-submit").disabled, false);
  assert.equal(get("request-retry").hidden, true);
  await submit();
  assert.notEqual(requests[1].submission_id, requests[0].submission_id);
  assert.equal(get("req-query").value, "");
});

test("storage failure preserves the draft and a channel switch during reservation prevents the POST", async () => {
  const { get, env, requests } = receiver();
  await settle();
  get("req-query").value = "Local draft";
  env.RadioRequestReceipts.reserve = async () => { throw new Error("storage refused"); };
  await get("request-form").emit("submit");
  assert.deepEqual(requests, []);
  assert.equal(get("req-query").value, "Local draft");
  assert.equal(get("request-submit").disabled, false);
  assert.equal(get("request-retry").hidden, true);
  assert.ok(get("req-feedback").textContent);
  let release;
  env.RadioRequestReceipts.reserve = () => new Promise(resolve => { release = resolve; });
  const pending = get("request-form").emit("submit");
  assert.equal(get("request-submit").disabled, true);
  get("channels").children[1].click();
  await settle();
  release({ id: "b".repeat(32), release() { assert.fail("nothing sent"); } });
  await pending;
  assert.deepEqual(requests, []);
  assert.equal(get("request-submit").disabled, false);
});

test("receipt cleanup failure cannot reclassify an acknowledged request or wipe the next draft", async () => {
  const { get, env, requests } = receiver();
  await settle();
  let entered, fail;
  const confirming = new Promise(resolve => { entered = resolve; });
  env.RadioRequestReceipts.reserve = async () => ({
    id: "c".repeat(32),
    release: () => new Promise((_, reject) => { fail = reject; entered(); }),
  });
  const query = get("req-query");
  query.value = "First";
  const pending = get("request-form").emit("submit");
  await confirming;
  query.value = "Next";
  query.emit("input");
  fail(new Error("lost storage"));
  await pending;
  assert.equal(requests.length, 1);
  assert.equal(query.value, "Next");
  query.value = "First";
  query.emit("input");
  assert.equal(get("request-retry").hidden, true);
  assert.equal(get("request-submit").disabled, false);
});

test("a channel change drops a voice draft even when already in the request form", async () => {
  const { get, calls, requests } = receiver();
  await settle();
  get("live-open").click();
  get("live-start").click();
  calls[0].onDraft({ channel: "main", query: "Main song", note: "Private" });
  get("live-apply").click();
  get("channels").children[1].click();
  await settle();
  await get("request-form").emit("submit");
  assert.deepEqual(requests, []);
  assert.equal(get("req-note").value, "");
  get("live-open").click();
  get("live-start").click();
  assert.equal(calls[1].channel, "cinema");
  get("live-stop").click();
});

test("a private rehearsal needs an opening and ends when hidden, with no request", async () => {
  const { get, events, env, calls, requests, isTuned } = receiver();
  await settle();
  get("live-open").click();
  get("live-studio").click();
  const opening = get("live-opening");
  get("live-start").click();
  assert.equal(env.document.activeElement, opening);
  assert.equal(opening.getAttribute("aria-invalid"), "true");
  opening.value = "   ";
  opening.emit("input");
  assert.equal(opening.getAttribute("aria-invalid"), "true");
  opening.value = "  How did that feel?  ";
  opening.emit("input");
  assert.equal(opening.getAttribute("aria-invalid"), "false");
  assert.equal(get("live-room").dataset.call, "idle");
  assert.equal(env.document.activeElement, opening);
  assert.equal(calls.length, 0);
  get("live-start").focus();
  get("live-start").click();
  assert.equal(calls[0].mode, "studio");
  assert.equal(calls[0].opening, "How did that feel?");
  calls[0].onDraft({ channel: "main", query: "x", note: "" });
  assert.equal(get("live-draft").hidden, true);
  env.document.hidden = true;
  events.visibilitychange.forEach(f => f());
  assert.equal(get("live-stop").hidden, true);
  env.document.hidden = false;
  events.visibilitychange.forEach(f => f());
  assert.equal(env.document.activeElement, get("live-start"));
  assert.equal(isTuned(), false);
  assert.deepEqual(requests, []);
});

test("only a disappearing call control moves focus and editing cannot erase a remote failure", async () => {
  const { get, env, calls } = receiver();
  await settle();
  get("live-open").click();
  get("live-studio").click();
  const opening = get("live-opening");
  const start = get("live-start");
  opening.value = "Start the rehearsal.";
  start.focus();
  start.click();
  assert.equal(env.document.activeElement, get("live-stop"));
  calls[0].onStatus("closing");
  assert.equal(env.document.activeElement, get("live-call-state"));
  calls[0].onEnd({ problem: "remote", incomplete: false });
  assert.equal(env.document.activeElement, start);
  opening.value = "Another rehearsal.";
  opening.emit("input");
  assert.equal(get("live-room").dataset.call, "problem");
  assert.equal(calls.length, 1);
  start.click();
  get("live-dismiss").focus();
  calls[1].onStatus("closing");
  calls[1].onEnd({ problem: null, incomplete: false });
  assert.equal(env.document.activeElement, get("live-dismiss"));
});

test("holding Enter across the focus change cannot end or reopen a paid call", async () => {
  const { get, env, calls } = receiver();
  await settle();
  get("live-open").click();
  get("live-start").focus();
  function enter(repeat) {
    const target = env.document.activeElement;
    let prevented = false;
    get("live-room").emit("keydown", {
      key: "Enter", repeat, target, preventDefault() { prevented = true; },
    });
    if (!prevented) target.click();
  }
  enter(false);
  enter(true);
  assert.equal(env.document.activeElement, get("live-stop"));
  assert.equal(calls.length, 1);
  enter(false);
  enter(true);
  assert.equal(env.document.activeElement, get("live-start"));
  assert.equal(calls.length, 1);
  enter(false);
  assert.equal(calls.length, 2);
  calls[1].onEnd({ problem: "remote", incomplete: false });
  enter(true);
  assert.equal(calls.length, 2);
});

test("choosing a voice mode or closing it cannot start a call or pause the station", async () => {
  for (const state of [null, "preview", "configuration", "unknown", "ready"]) {
    const { get, calls, isTuned } = receiver(state);
    await settle();
    const configured = state === "ready";
    assert.equal(get("live-open").hidden, !configured);
    get("live-open").click();
    assert.equal(get("live-room").open, configured);
    if (configured) {
      get("live-body").scrollTop = 120;
      get("live-studio").click();
      assert.equal(get("live-body").scrollTop, 0);
      get("live-opening").value = "Not yet";
      get("live-listener").click();
      get("live-dismiss").click();
    }
    get("live-start").click();
    assert.equal(calls.length, 0);
    assert.equal(isTuned(), true);
  }
});
