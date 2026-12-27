const test = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const vm = require("node:vm");

const source = readFileSync(join(__dirname, "../../radio/site/live_peer.js"), "utf8");
const settle = () => new Promise(resolve => setImmediate(resolve));
function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

function fixture({ resume, rendering, gathering, reject, remote, rejectAddress, audioOnly = false } = {}) {
  const peers = [], tracks = [], timers = new Map();
  const stages = [];
  const stop = new AbortController();
  let closed = false, disconnected = false;
  const outputs = new Set();
  let level = 0;
  const analyser = {
    fftSize: 128,
    getFloatTimeDomainData(samples) { samples.fill(level); },
  };
  const input = {
    connect(target) { this.target = target; },
    disconnect() { this.closed = true; },
  };
  const silence = {
    offset: { value: 1 }, start() { this.started = true; },
    connect(output) { outputs.add(output.stream); },
    disconnect() { disconnected = true; },
  };
  class AudioContext {
    state = "suspended";
    async resume() {
      if (resume) await resume;
      if (this.state === "closed") return;
      if (rendering) await rendering;
      this.state = "running";
      closed = false;
    }
    async suspend() {
      if (rendering) await rendering;
      this.state = "suspended";
    }
    async close() { closed = true; this.state = "closed"; }
    createConstantSource() { return silence; }
    createMediaStreamSource(stream) {
      input.stream = stream;
      return input;
    }
    createAnalyser() { return analyser; }
    createMediaStreamDestination() {
      const track = { kind: "audio", stop() { this.ended = true; } };
      tracks.push(track);
      return { stream: { getTracks: () => [track], getAudioTracks: () => [track] } };
    }
  }
  class Peer extends EventTarget {
    iceGatheringState = gathering ? "gathering" : "complete";
    iceConnectionState = "new";
    connectionState = "new";
    addresses = [];
    packets = 0;
    constructor(config) {
      super();
      this.config = config;
      peers.push(this);
    }
    createDataChannel() {
      this.data = { readyState: "connecting", send(payload) { this.payload = payload; }, close() { this.closed = true; } };
      return this.data;
    }
    addTrack(track, stream) {
      if (reject) throw new Error("sender failed");
      this.track = track;
      this.input = stream;
    }
    async createOffer() { return { type: "offer", sdp: "offer" }; }
    async createAnswer() { return { type: "answer", sdp: "answer" }; }
    async setLocalDescription(value) {
      this.localDescription = value;
      if (!gathering) {
        this.onicecandidate({ candidate: { candidate: value.type } });
        this.onicecandidate({ candidate: { candidate: "" } });
        this.onicecandidate({ candidate: null });
      }
    }
    async setRemoteDescription(value) {
      if (remote) await remote;
      this.remoteDescription = value;
    }
    async addIceCandidate(address) {
      if (!this.remoteDescription || rejectAddress) throw new Error("unusable address");
      this.addresses.push(address.candidate);
    }
    move(state) {
      this.connectionState = state;
      this.onconnectionstatechange();
    }
    async getStats() {
      return new Map([
        ["audio-in", { type: "inbound-rtp", kind: "audio", packetsReceived: this.packets }],
        ["video-in", { type: "inbound-rtp", kind: "video", packetsReceived: 12 }],
        ["remote", { type: "remote-inbound-rtp", kind: "audio", packetsReceived: 9 }],
      ]);
    }
    close() { this.closed = true; }
  }
  const window = {};
  vm.runInNewContext(source, {
    window, AudioContext, RTCPeerConnection: Peer, AbortController,
    setTimeout(fn, duration) { timers.set(fn, duration); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  });
  function fire(longest = false) {
    const [fn] = [...timers].sort((a, b) => longest ? b[1] - a[1] : a[1] - b[1])[0];
    timers.delete(fn);
    fn();
  }
  function open() {
    const [left, right] = peers;
    const incoming = { send(payload) { left.data.onmessage({ data: payload }); } };
    right.ondatachannel({ channel: incoming });
    left.move("connected");
    right.move("connected");
    left.data.readyState = "open";
    left.data.onopen();
    return () => incoming.onmessage({ data: left.data.payload });
  }
  function echo() { open()(); }
  function cleaned() {
    assert.ok(closed);
    if (silence.started) assert.ok(disconnected);
    for (const p of peers) assert.ok(p.closed);
    for (const track of tracks) assert.ok(track.ended);
    assert.equal(timers.size, 0);
  }
  const inspect = audioOnly ? window.RadioLivePeer.checkAudio : window.RadioLivePeer.check;
  const result = inspect(stop.signal, stage => stages.push(stage));
  return { peers, tracks, outputs, silence, timers, result, stop, echo, open, fire, cleaned, stages,
    input, analyser, receive() { level = silence.offset.value; } };
}

test("the browser-only check receives its generated stream through an analyser with no peer or speaker", async () => {
  const f = fixture({ audioOnly: true });
  await settle();
  assert.equal(f.input.target, f.analyser);
  assert.ok(f.outputs.has(f.input.stream));
  assert.equal(f.peers.length, 0);
  assert.notEqual(f.silence.offset.value, 0);
  f.receive();
  f.fire();
  assert.equal(await f.result, "passed");
  assert.ok(f.input.closed);
  f.cleaned();
});

test("an empty or cancelled audio stream never passes", async () => {
  for (const cancel of [true, false]) {
    const f = fixture({ audioOnly: true });
    await settle();
    if (cancel) f.stop.abort();
    else f.fire(true);
    assert.equal(await f.result, cancel ? "cancelled" : "timeout");
    assert.ok(f.input.closed);
    f.cleaned();
  }
});

test("the check requires two inbound audio reports and a data round trip", async () => {
  const f = fixture();
  await settle();
  const [left, right] = f.peers;
  assert.equal(right.remoteDescription, left.localDescription);
  assert.equal(left.remoteDescription, right.localDescription);
  assert.deepEqual(left.addresses, ["answer", ""]);
  assert.deepEqual(right.addresses, ["offer", ""]);
  assert.equal(f.silence.offset.value, 0);
  assert.equal(f.outputs.size, 2);
  for (const p of f.peers) {
    assert.equal(p.config.iceServers.length, 0);
    assert.ok(f.outputs.has(p.input));
    assert.ok(f.tracks.includes(p.track));
  }
  left.packets = 1;
  f.echo();
  await settle();
  assert.equal(f.timers.size, 2);
  assert.equal(left.closed, undefined);
  right.packets = 1;
  f.fire();
  assert.equal(await f.result, "passed");
  assert.ok(left.data.closed);
  f.cleaned();
});

test("audio in both directions without a reply cannot pass the check", async () => {
  const f = fixture();
  await settle();
  f.open();
  for (const p of f.peers) p.packets = 1;
  f.peers[0].data.onmessage({ data: "unexpected" });
  f.fire(true);
  assert.equal(await f.result, "timeout");
  f.cleaned();
});

test("distinguish an unfinished address search from echoed data with missing audio", async () => {
  const ice = fixture({ gathering: true });
  await settle();
  ice.fire();
  assert.equal(await ice.result, "gathering");
  ice.cleaned();
  const silent = fixture();
  await settle();
  silent.peers[0].packets = 2;
  silent.echo();
  await settle();
  silent.fire(true);
  assert.equal(await silent.result, "media");
  silent.cleaned();
});

test("an abort while resuming audio cannot open a connection later", async () => {
  const resume = deferred();
  const f = fixture({ resume: resume.promise });
  f.stop.abort();
  assert.equal(await f.result, "cancelled");
  resume.resolve();
  await settle();
  assert.equal(f.peers.length, 0);
  f.cleaned();
});

test("a queued render start cannot revive the audio context after cancellation", async () => {
  const rendering = deferred();
  const f = fixture({ rendering: rendering.promise });
  f.stop.abort();
  await settle();
  rendering.resolve();
  assert.equal(await f.result, "cancelled");
  await settle();
  assert.equal(f.peers.length, 0);
  f.cleaned();
});

test("cancelling ICE or failing to establish a path releases all tracks", async () => {
  const ice = fixture({ gathering: true });
  await settle();
  ice.stop.abort();
  assert.equal(await ice.result, "cancelled");
  ice.cleaned();
  const f = fixture();
  await settle();
  f.peers[1].iceConnectionState = "failed";
  f.peers[1].oniceconnectionstatechange();
  assert.equal(await f.result, "unreachable");
  f.cleaned();
});

test("a late stats report after cancellation cannot restart the timer", async () => {
  const f = fixture();
  await settle();
  const stats = deferred();
  f.peers[1].getStats = () => stats.promise;
  f.echo();
  f.stop.abort();
  assert.equal(await f.result, "cancelled");
  stats.resolve(new Map());
  await settle();
  f.cleaned();
});

test("a working pair can exchange packets before gathering ends", async () => {
  const f = fixture({ gathering: true });
  await settle();
  const [left, right] = f.peers;
  left.onicecandidate({ candidate: { candidate: "first" } });
  right.onicecandidate({ candidate: { candidate: "second" } });
  assert.deepEqual(right.addresses, ["first"]);
  assert.deepEqual(left.addresses, ["second"]);
  left.packets = right.packets = 1;
  f.echo();
  assert.equal(await f.result, "passed");
  assert.equal(left.iceGatheringState, "gathering");
  f.cleaned();
});

test("no route, rejected addresses and a lost established link give separate results", async () => {
  const pending = fixture();
  await settle();
  pending.fire(true);
  assert.equal(await pending.result, "unreachable");
  pending.cleaned();
  const bad = fixture({ rejectAddress: true });
  assert.equal(await bad.result, "signalling");
  bad.cleaned();
  for (const terminal of ["failed", "closed", "disconnected"]) {
    const f = fixture();
    await settle();
    f.open();
    f.peers[1].move(terminal);
    if (terminal === "disconnected") f.fire(true);
    assert.equal(await f.result, "disconnected");
    f.cleaned();
  }
});

test("recovery needs a fresh echo and new audio in both directions", async () => {
  const f = fixture();
  await settle();
  const [left, right] = f.peers;
  const reply = f.open();
  const old = left.data.payload;
  left.packets = 6;
  right.packets = 3;
  right.move("disconnected");
  assert.equal(f.stages.at(-1), "reconnecting");
  assert.equal(right.closed, undefined);
  right.move("connected");
  await settle();
  assert.notEqual(left.data.payload, old);
  left.data.onmessage({ data: old });
  assert.equal(f.stages.at(-1), "echo");
  reply();
  await settle();
  assert.equal(f.stages.at(-1), "receiving");
  assert.equal(right.closed, undefined);
  left.packets++;
  f.fire();
  await settle();
  assert.equal(right.closed, undefined);
  right.packets++;
  f.fire();
  assert.equal(await f.result, "passed");
  f.cleaned();
});

test("audio before the first data channel opens cannot satisfy a recovered link", async () => {
  const f = fixture();
  await settle();
  const [left, right] = f.peers;
  left.move("connected");
  right.move("connected");
  left.packets = right.packets = 2;
  right.move("disconnected");
  const reply = f.open();
  await settle();
  reply();
  await settle();
  f.fire(true);
  assert.equal(await f.result, "media");
  f.cleaned();
});

test("a stale stats result cannot pass a link while it is disconnected", async () => {
  const f = fixture();
  await settle();
  const [left, right] = f.peers;
  const stats = deferred();
  right.getStats = () => stats.promise;
  left.packets = 1;
  f.echo();
  right.iceConnectionState = "disconnected";
  right.oniceconnectionstatechange();
  stats.resolve(new Map([["in", { type: "inbound-rtp", kind: "audio", packetsReceived: 4 }]]));
  await settle();
  assert.equal(left.closed, undefined);
  f.fire(true);
  assert.equal(await f.result, "disconnected");
  f.cleaned();
});

test("cancelling during remote setup prevents gathering and the return track", async () => {
  const remote = deferred();
  const f = fixture({ remote: remote.promise });
  await settle();
  f.stop.abort();
  remote.resolve();
  assert.equal(await f.result, "cancelled");
  await settle();
  assert.equal(f.peers[0].localDescription, undefined);
  assert.equal(f.tracks.length, 1);
  f.cleaned();
});

test("an error creating the sender closes even a partially initialized connection", async () => {
  const f = fixture({ reject: true });
  assert.equal(await f.result, "failed");
  assert.equal(f.peers.length, 1);
  f.cleaned();
});
