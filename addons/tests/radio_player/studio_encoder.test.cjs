// The station has only one outstanding frame request per publisher.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const api = import("../../radio/site/studio_encoder.mjs");

async function publisher(t, options = {}) {
  const { pictureEncoder } = await api;
  const workers = [], reports = [], sent = [], frames = [];
  const quality = 0.83;
  const file = data => new Blob([data], { type: "image/jpeg" });
  const normal = file("normal");
  const canvas = {
    toBlob(done, type, q) {
      assert.equal(type, "image/jpeg");
      assert.equal(q, quality);
      sent.push(this);
      done(normal);
    },
  };
  const frame = () => {
    const result = { closed: 0, close() { this.closed++; } };
    frames.push(result);
    return result;
  };
  const prior = { Worker: global.Worker, createImageBitmap: global.createImageBitmap };
  t.after(() => {
    for (const [key, value] of Object.entries(prior)) {
      if (value === undefined) delete global[key];
      else global[key] = value;
    }
  });
  global.createImageBitmap = async source => {
    assert.equal(source, canvas);
    if (options.wait) await options.wait;
    return frame();
  };
  global.Worker = class {
    constructor() {
      if (options.unavailable) throw new Error("blocked");
      workers.push(this);
      this.closed = 0;
    }
    terminate() { this.closed++; }
    postMessage(message, transfer) {
      if (options.detached) throw new Error("lost bitmap");
      this.request = { ...message, transfer };
      if (options.answer) this.onmessage({ data: options.answer });
    }
  };
  const encoder = pictureEncoder(canvas, quality, !options.off, mode => reports.push(mode));
  t.after(() => encoder.close());
  return { encoder, normal, frames, workers, reports, sent, quality };
}

test("ordinary output exports only on the console", async t => {
  const p = await publisher(t, { off: true });
  assert.equal(await p.encoder.encode(), p.normal);
  assert.equal(p.workers.length + p.frames.length + p.reports.length, 0);
});

test("a worker takes ownership of one picture at a time and is reused until stop", async t => {
  const answer = new Blob(["worker"], { type: "image/jpeg" });
  const p = await publisher(t, { answer });
  const first = p.encoder.encode();
  await assert.rejects(p.encoder.encode(), /still encoding/);
  assert.equal(await first, answer);
  assert.equal(await p.encoder.encode(), answer);
  assert.equal(p.workers.length, 1);
  const worker = p.workers[0];
  assert.deepEqual(worker.request, { frame: p.frames[1], quality: p.quality, transfer: [p.frames[1]] });
  assert.equal(p.sent.length, 0);
  assert.deepEqual(p.reports, ["separate"]);
  p.encoder.close();
  assert.equal(await p.encoder.encode(), null);
  assert.equal(worker.closed, 1);
});

test("a failed launch, transfer or JPEG retries on the canvas and retires the worker", async t => {
  for (const options of [{ unavailable: true }, { detached: true }, { answer: new Blob(["bad"]) },
    { answer: new Blob([], { type: "image/jpeg" }) }]) {
    await t.test(Object.keys(options)[0], async t => {
      const p = await publisher(t, options);
      assert.equal(await p.encoder.encode(), p.normal);
      assert.equal(await p.encoder.encode(), p.normal);
      assert.equal(p.sent.length, 2);
      assert.equal(p.workers.length, options.unavailable ? 0 : 1);
      if (p.workers.length) assert.equal(p.workers[0].closed, 1);
      if (options.detached) assert.equal(p.frames[0].closed, 1);
      assert.deepEqual(p.reports, ["fallback"]);
    });
  }
});

test("an unresponsive worker cannot deliver a late picture after fallback", async t => {
  const p = await publisher(t);
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const result = p.encoder.encode();
  await Promise.resolve();
  assert(p.workers[0].request);
  t.mock.timers.tick(500);
  assert.equal(await result, p.normal);
  p.workers[0].onmessage({ data: new Blob(["late"], { type: "image/jpeg" }) });
  assert.equal(await p.encoder.encode(), p.normal);
  assert.equal(p.workers[0].closed, 1);
  assert.deepEqual(p.reports, ["fallback"]);
});

test("stop during snapshot releases the bitmap without exporting a replacement", async t => {
  let release;
  const wait = new Promise(resolve => { release = resolve; });
  const p = await publisher(t, { wait });
  const result = p.encoder.encode();
  p.encoder.close();
  release();
  assert.equal(await result, null);
  await Promise.resolve();
  assert.equal(p.frames[0].closed, 1);
  assert.equal(p.workers[0].closed, 1);
  assert(!p.workers[0].request);
  assert.equal(p.sent.length + p.reports.length, 0);
});
