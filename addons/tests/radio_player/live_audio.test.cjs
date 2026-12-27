const assert = require("node:assert/strict");
const test = require("node:test");
const vm = require("node:vm");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const settle = () => new Promise(resolve => setImmediate(resolve));

function fixture({ permission, rejected, deferred, rendering } = {}) {
  const peers = [], posts = [], routes = [], updates = [], lines = [], ends = [], statuses = [];
  const timers = new Set();
  const window = {};
  let micCalls = 0, closed = false;
  const track = label => ({ label, kind: "audio", enabled: true, stop() { this.stopped = true; } });
  class MediaStream {
    constructor(tracks) { this.tracks = tracks; }
    getTracks() { return this.tracks; }
    getAudioTracks() { return this.tracks; }
  }
  const mic = new MediaStream([track("mic")]);
  class AudioContext {
    destination = "monitor";
    state = "suspended";
    async resume() {
      if (rendering) await rendering;
      this.state = "running";
      closed = false;
    }
    async suspend() {
      if (rendering) await rendering;
      this.state = "suspended";
    }
    async close() { this.state = "closed"; closed = true; }
    createMediaStreamDestination() { return { stream: new MediaStream([track("out")]) }; }
    createMediaStreamSource(stream) {
      return {
        connect(target) {
          routes.push([stream.tracks[0].label, target.stream?.tracks[0].label ?? target]);
        },
        disconnect() { this.gone = true; },
      };
    }
  }
  class RTCPeerConnection {
    iceGatheringState = "complete";
    sent = [];
    constructor() { peers.push(this); }
    createDataChannel() {
      this.dc = {
        readyState: "open", send: msg => this.sent.push(JSON.parse(msg)),
        close() { this.readyState = "closed"; },
      };
      return this.dc;
    }
    emit(type, props = {}) { this.dc.onmessage({ data: JSON.stringify({ type, ...props }) }); }
    addTrack(input) { this.input = input; }
    async createOffer() { return { type: "offer", sdp: "sdp-" + peers.indexOf(this) }; }
    async setLocalDescription(offer) { this.localDescription = offer; }
    async setRemoteDescription(answer) {
      this.answer = answer.sdp;
      this.ontrack({ track: track("from-" + this.answer) });
    }
    close() { this.closed = true; }
  }
  const env = vm.createContext({
    window, MediaStream, AudioContext, RTCPeerConnection, AbortController,
    crypto: { randomUUID: () => "event" },
    setTimeout(fn) { timers.add(fn); return fn; }, clearTimeout(fn) { timers.delete(fn); },
    navigator: { mediaDevices: { getUserMedia() { micCalls++; return permission ? permission() : mic; } } },
    async fetch(url, init) {
      const body = JSON.parse(init.body);
      posts.push([url, body.role, body.channel]);
      if (body.role === rejected) return { ok: false, status: 502 };
      if (body.role === deferred) await new Promise(resolve => { init.signal.addEventListener("abort", resolve); });
      const peer = peers.find(p => p.localDescription.sdp === body.sdp);
      return { ok: true, async json() {
        if (body.role !== "listener") peer.input.label = "to-" + body.role;
        return { session: { id: "live_" + body.role }, transport: { type: "webrtc", sdp: body.role } };
      } };
    },
  });
  for (const module of ["live_tools", "live_peer", "live_audio"]) {
    vm.runInContext(readFileSync(join(__dirname, "../../radio/site", module + ".js"), "utf8"), env);
  }
  function start(mode) {
    return window.RadioLiveAudio.open({
      mode, channel: "main", opening: "오늘 어땠어요?",
      onStatus: state => statuses.push(state), onLine: (who, text) => lines.push([who, text]),
      onUsage: u => updates.push(structuredClone(u)), onEnd: s => ends.push(structuredClone(s)),
      onContext() {}, onDraft() {},
    });
  }
  return { peers, posts, mic, routes, updates, lines, statuses, ends, start, timers,
    get micCalls() { return micCalls; }, get audioClosed() { return closed; } };
}

test("closing the call during audio startup releases the late render without opening the mic", async () => {
  let begin;
  const rendering = new Promise(resolve => { begin = resolve; });
  const f = fixture({ rendering });
  f.start("listener").stop();
  begin();
  await settle();
  assert.equal(f.audioClosed, true);
  assert.equal(f.micCalls, 0);
  assert.equal(f.ends.length, 1);
  assert.equal(f.posts.length, 0);
});

test("a listener mutes their own track, stops capture immediately and drains final usage", async () => {
  const f = fixture();
  const call = f.start("listener");
  await settle();
  const [peer] = f.peers;
  assert.deepEqual(f.posts, [["/live/session", "listener", "main"]]);
  assert.equal(peer.input, f.mic.tracks[0]);
  assert.deepEqual(f.routes, [["from-listener", "monitor"]]);
  peer.emit("session.started");
  assert.equal(f.statuses.at(-1), "connected");
  call.mute(true);
  assert.equal(peer.input.enabled, false);
  call.mute(false);
  assert.equal(peer.input.enabled, true);
  peer.emit("session.input_transcript.delta", { delta: "곡" });
  peer.emit("session.output_transcript.delta", { delta: "한 " });
  peer.emit("session.output_transcript.delta", { delta: "곡" });
  peer.emit("session.usage.updated", { usage: { seconds: 4 } });
  call.stop();
  assert.equal(peer.input.stopped, true);
  assert.equal(f.audioClosed, true);
  assert.equal(f.ends.length, 0);
  assert.deepEqual(peer.sent, [{ type: "session.close" }]);
  peer.emit("session.output_transcript.delta", { delta: "stale" });
  peer.emit("session.closed", { usage: { seconds: 8 } });
  assert.deepEqual(f.lines, [["you", "곡"], ["listener", "한 "], ["listener", "곡"]]);
  assert.deepEqual(f.updates.at(-1), { seconds: 8, tokens: 0 });
  assert.deepEqual(f.ends, [{ problem: null, incomplete: false }]);
  assert.equal(f.timers.size, 0);
  assert.ok(peer.closed);
});

test("the rehearsal connects each speaker only to the other and the monitor, with no microphone", async () => {
  const f = fixture();
  f.start("studio");
  await settle();
  const [host, panel] = f.peers;
  assert.equal(f.micCalls, 0);
  assert.deepEqual(f.posts, [["/live/session", "host", "main"], ["/live/session", "panel", "main"]]);
  assert.deepEqual(f.routes, [
    ["from-host", "monitor"], ["from-host", "to-panel"],
    ["from-panel", "monitor"], ["from-panel", "to-host"],
  ]);
  host.emit("session.started");
  assert.deepEqual(host.sent, []);
  panel.emit("session.started");
  assert.equal(host.sent[0].content, "오늘 어땠어요?");
  assert.equal(host.sent[0].type, "session.commentary.append");
  assert.equal(panel.sent.length, 0);
  host.emit("session.output_transcript.delta", { delta: "첫 말" });
  panel.emit("session.input_transcript.delta", { delta: "첫 말" });
  panel.emit("session.output_transcript.delta", { delta: "반응" });
  assert.deepEqual(f.lines, [["host", "첫 말"], ["panel", "반응"]]);
  panel.emit("session.closed", { usage: { seconds: 7 } });
  assert.equal(host.sent.at(-1).type, "session.close");
  assert.ok(host.input.stopped && panel.input.stopped);
  host.emit("session.closed", { usage: { seconds: 8 } });
  assert.equal(f.updates.at(-1).seconds, 15);
  assert.ok(host.closed && panel.closed);
  assert.equal(f.ends.length, 1);
});

test("leave during device permission, reject a microphone, or lose half a rehearsal", async () => {
  let grant;
  const f = fixture({ permission: () => new Promise(resolve => { grant = resolve; }) });
  const call = f.start("listener");
  await settle();
  call.stop();
  grant(f.mic);
  await settle();
  assert.ok(f.mic.tracks[0].stopped);
  assert.deepEqual(f.posts, []);
  const denied = fixture({ permission: () => Promise.reject(new Error("denied")) });
  denied.start("listener");
  await settle();
  assert.deepEqual(denied.posts, []);
  assert.equal(denied.ends[0].problem, "microphone");
  const broken = fixture({ rejected: "host", deferred: "panel" });
  broken.start("studio");
  await settle();
  assert.ok(broken.peers.every(p => p.closed && p.input.stopped));
  assert.deepEqual(broken.ends, [{ problem: "offer", incomplete: true }]);
  assert.equal(broken.timers.size, 0);
});

test("an absent close receipt releases both resources and reports incomplete usage", async () => {
  const f = fixture();
  const call = f.start("listener");
  await settle();
  f.peers[0].emit("session.started");
  call.stop();
  for (const timeout of [...f.timers]) timeout();
  assert.deepEqual(f.ends, [{ problem: null, incomplete: true }]);
  assert.ok(f.peers[0].closed && f.audioClosed);
});

test("a closed connection without final seconds retains its last reading as provisional", async () => {
  const f = fixture();
  const call = f.start("listener");
  await settle();
  const [peer] = f.peers;
  peer.emit("session.started");
  peer.emit("session.usage.updated", { usage: { seconds: 3 } });
  call.stop();
  peer.emit("session.closed", {});
  assert.equal(f.updates.at(-1).seconds, 3);
  assert.deepEqual(f.ends, [{ problem: null, incomplete: true }]);
  assert.ok(peer.closed);
});
