const assert = require("node:assert/strict");
const test = require("node:test");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const vm = require("node:vm");

const script = readFileSync(join(__dirname, "../../radio/site/live_tools.js"), "utf8");
const settle = () => new Promise(resolve => setImmediate(resolve));

function session(answers) {
  const sent = [], reads = [], drafts = [], facts = [], usage = [];
  const controller = new AbortController();
  const window = {};
  vm.runInNewContext(script, {
    window, async fetch(path, options) {
      reads.push({ path, method: options.method || "GET" });
      return { ok: true, json: () => answers.shift() };
    },
  });
  const receive = window.RadioLiveTools.listener({
    channel: "main", signal: controller.signal,
    send: value => sent.push(structuredClone(value)),
    onContext: data => facts.push(data), onDraft: data => drafts.push(structuredClone(data)),
    onUsage: u => usage.push(u), onError: () => assert.fail("unexpected tool failure"),
  });
  function turn(id) {
    const response = { id, output: [], usage: { total_tokens: 9 } };
    const emit = (type, props = {}) => receive({ delegation_id: "ask-" + id, event: { type, ...props } });
    emit("response.created", { response });
    return {
      tool: (call_id, name, args) => emit("response.output_item.done", {
        item: { type: "function_call", call_id, name, arguments: JSON.stringify(args) },
      }),
      finish: (type = "response.completed") => emit(type, { response }),
    };
  }
  return { turn, sent, reads, drafts, facts, usage, controller };
}

test("return the channel facts, prepare the draft once and continue only after both results", async () => {
  const current = { channel: "main", song: { title: "Six" }, requests_open: true };
  const s = session([current, current]);
  const t = s.turn("r");
  t.tool("now", "radio_air", {});
  t.tool("song", "radio_request_draft", { query: "Six", note: "  오늘도 고생했어요  " });
  t.tool("song", "radio_request_draft", { query: "Six", note: "오늘도 고생했어요" });
  assert.equal(s.reads.length, 0);
  t.finish();
  t.finish();
  await settle();
  assert.deepEqual(s.drafts, [{ channel: "main", query: "Six", note: "오늘도 고생했어요" }]);
  assert.deepEqual(s.sent.map(x => x.type), ["response.item.create", "response.item.create", "response.create"]);
  assert.deepEqual(s.sent.slice(0, 2).map(x => x.item.call_id), ["now", "song"]);
  assert.deepEqual(JSON.parse(s.sent[0].item.output), current);
  assert.equal(JSON.parse(s.sent[1].item.output).submitted, false);
  assert.ok(s.reads.every(x => x.method === "GET" && x.path === "/live/context?ch=main"));
  assert.deepEqual(s.usage, [{ total_tokens: 9 }]);
});

test("cancelled, foreign-channel, reading and overlong requests cannot create an actionable draft", async () => {
  const s = session([{ channel: "cinema", requests_open: true }, { channel: "main", requests_open: false }]);
  const ask = id => {
    const t = s.turn(id);
    t.tool(id, "radio_request_draft", { query: id, note: "" });
    return t;
  };
  ask("cancelled").finish("response.cancelled");
  ask("foreign").finish();
  ask("book").finish();
  const bad = s.turn("bad");
  bad.tool("publish", "radio_speak", { text: "no" });
  bad.tool("long", "radio_request_draft", { query: "x", note: "a".repeat(241) });
  bad.tool("extra", "radio_request_draft", { query: "x", note: "", channel: "other" });
  bad.finish();
  await settle();
  assert.equal(s.reads.length, 2);
  assert.deepEqual(s.drafts, []);
  const results = Object.fromEntries(s.sent.filter(x => x.item)
    .map(x => [x.item.call_id, JSON.parse(x.item.output).status]));
  assert.deepEqual(results, {
    foreign: "channel_changed", book: "requests_closed", publish: "unknown_tool",
    long: "invalid_arguments", extra: "invalid_arguments",
  });
});

test("late channel reads cannot overwrite a newer request or revive a stopped conversation", async () => {
  let resolve;
  const air = { channel: "main", requests_open: true };
  const s = session([new Promise(done => { resolve = done; }), air, air]);
  for (const name of ["first", "new"]) {
    const t = s.turn(name);
    t.tool(name, "radio_request_draft", { query: "", note: name });
    t.finish();
  }
  await settle();
  resolve(air);
  await settle();
  assert.deepEqual(s.drafts, [{ channel: "main", query: "", note: "new" }]);
  const last = s.turn("lost");
  last.tool("late", "radio_request_draft", { query: "late", note: "" });
  last.finish();
  s.controller.abort();
  await settle();
  assert.equal(s.drafts.length, 1);
  assert.equal(s.sent.length, 4);
});
