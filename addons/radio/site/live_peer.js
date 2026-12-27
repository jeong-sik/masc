/* The station call and the in-tab check share an audio sender. */
(function () {
  "use strict";
  const ICE_WAIT_MS = 10_000;
  const CHECK_WAIT_MS = 25_000;
  const AUDIO_WAIT_MS = 5_000;
  const STATS_INTERVAL_MS = 200;
  const TEST_LEVEL = 0.25;

  function gathered(pc, signal) {
    if (pc.iceGatheringState === "complete") return Promise.resolve();
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(() => {
        finish();
        reject(new Error("ice gathering timeout"));
      }, ICE_WAIT_MS);
      function finish() {
        clearTimeout(timeout);
        pc.removeEventListener("icegatheringstatechange", ready);
        signal.removeEventListener("abort", cancel);
      }
      function cancel() { finish(); reject(new Error("ice")); }
      function ready() {
        if (pc.iceGatheringState === "complete") { finish(); resolve(); }
      }
      pc.addEventListener("icegatheringstatechange", ready);
      signal.addEventListener("abort", cancel, { once: true });
      if (signal.aborted) cancel();
      else ready();
    });
  }

  function sender(stream) {
    let pc;
    try {
      pc = new RTCPeerConnection({ iceServers: [] });
      const events = pc.createDataChannel("oai-events");
      pc.addTrack(stream.getAudioTracks()[0], stream);
      return { pc, events };
    } catch (error) {
      pc?.close();
      for (const track of stream.getTracks()) track.stop();
      throw error;
    }
  }

  async function offer(pc, signal) {
    const initial = await pc.createOffer();
    if (signal.aborted) throw new Error("closed");
    await pc.setLocalDescription(initial);
    await gathered(pc, signal);
    if (signal.aborted) throw new Error("closed");
    return pc.localDescription;
  }

  // WebKit can finish a pending resume after close and return to "running".
  // Suspend joins the rendering queue without waiting for autoplay permission.
  async function closeAudio(audio) {
    if (audio.state === "closed") return;
    try {
      if (audio.state === "suspended") await audio.suspend();
    } finally {
      if (audio.state !== "closed") await audio.close();
    }
  }

  // Settle once, including when the user leaves during audio.resume() or ICE.
  async function measure(signal, duration, inspect) {
    if (signal.aborted) return "cancelled";
    const lifetime = new AbortController();
    const stop = lifetime.signal;
    let settle;
    const result = new Promise(resolve => { settle = resolve; });
    function finish(outcome) {
      if (stop.aborted) return;
      lifetime.abort();
      settle(outcome);
    }
    const cancel = () => finish("cancelled");
    const failed = () => finish("failed");
    const audio = new AudioContext();
    const timer = setTimeout(() => finish("timeout"), duration);
    signal.addEventListener("abort", cancel, { once: true });
    try {
      void audio.resume().then(() => {
        if (!stop.aborted) return inspect(audio, stop, finish);
      }).catch(failed);
      return await result;
    } finally {
      clearTimeout(timer);
      signal.removeEventListener("abort", cancel);
      lifetime.abort();
      await closeAudio(audio);
    }
  }

  function generatedTrack(audio, stop, level) {
    const source = audio.createConstantSource();
    const output = audio.createMediaStreamDestination();
    stop.addEventListener("abort", () => {
      source.disconnect();
      for (const track of output.stream.getTracks()) track.stop();
    }, { once: true });
    source.offset.value = level;
    source.connect(output);
    source.start();
    return output.stream;
  }

  // Feed a known signal through the same stream bridge used by the two roles.
  // The analyser has no output connection. This check never opens a peer.
  function checkAudio(signal) {
    return measure(signal, AUDIO_WAIT_MS, (audio, stop, finish) => {
      const stream = generatedTrack(audio, stop, TEST_LEVEL);
      const input = audio.createMediaStreamSource(stream);
      const analyser = audio.createAnalyser();
      const samples = new Float32Array(analyser.fftSize);
      let timer;
      stop.addEventListener("abort", () => {
        clearTimeout(timer);
        input.disconnect();
      }, { once: true });
      input.connect(analyser);
      function sample() {
        if (stop.aborted) return;
        try {
          analyser.getFloatTimeDomainData(samples);
          if (samples.some(value => Number.isFinite(value) && value > 0)) finish("passed");
          else timer = setTimeout(sample, STATS_INTERVAL_MS);
        } catch { finish("failed"); }
      }
      sample();
    });
  }

  async function audioPackets(pc) {
    let count = 0;
    for (const report of (await pc.getStats()).values()) {
      if (report.type === "inbound-rtp" && report.kind === "audio" && report.packetsReceived > 0) {
        count += report.packetsReceived;
      }
    }
    return count;
  }

  // A call sends one complete offer over HTTP. In one tab we can install
  // the description on the other end before gathering starts, then send
  // candidates immediately, including the empty end-of-generation marker.
  async function exchange(from, to, initial, stop, progress, finish) {
    if (stop.aborted) return;
    await to.setRemoteDescription(initial);
    if (stop.aborted) return;
    from.onicecandidate = ({ candidate }) => {
      if (stop.aborted || candidate === null) return;
      if (candidate.candidate) progress();
      void to.addIceCandidate(candidate).catch(() => finish("signalling"));
    };
    await from.setLocalDescription(initial);
  }

  function verifyLink(local, other, stop, finish, stage) {
    const peers = [local.pc, other];
    const packets = () => Promise.all(peers.map(audioPackets));
    let linked = false, generation = 0, active, timer;
    const lost = () => finish(linked ? "disconnected" : "unreachable");
    function invalidate() {
      clearTimeout(timer);
      active = null;
    }
    stop.addEventListener("abort", invalidate, { once: true });

    async function begin(probe) {
      // Counters include packets from before a temporary interruption.
      if (generation > 0) probe.before = await packets();
      if (active !== probe) return;
      local.events.send(probe.id);
    }
    async function verify(probe) {
      try {
        const counts = await packets();
        if (active !== probe) return;
        if (counts.every((count, i) => count > probe.before[i])) finish("passed");
        else timer = setTimeout(() => verify(probe), STATS_INTERVAL_MS);
      } catch {
        if (active === probe) finish("failed");
      }
    }
    function changed() {
      if (stop.aborted) return;
      const states = peers.flatMap(pc => [pc.connectionState, pc.iceConnectionState]);
      if (states.includes("failed") || states.includes("closed")) return lost();
      if (states.includes("disconnected")) {
        // Media can arrive before the data channel opens for the first time.
        generation++;
        invalidate();
        if (linked) stage("reconnecting", "disconnected");
        return;
      }
      if (!peers.every(pc => pc.connectionState === "connected") || active) return;
      linked = true;
      stage("echo", "timeout");
      if (local.events.readyState !== "open") return;
      const probe = { id: String(generation), replied: false, before: [0, 0] };
      active = probe;
      void begin(probe).catch(() => { if (active === probe) finish("failed"); });
    }
    for (const pc of peers) {
      pc.onconnectionstatechange = pc.oniceconnectionstatechange = changed;
      pc.ontrack = ({ track }) => { track.onended = lost; };
    }
    local.events.onopen = changed;
    local.events.onclose = local.events.onerror = lost;
    local.events.onmessage = ({ data }) => {
      if (!active || active.replied || data !== active.id) return;
      active.replied = true;
      stage("receiving", "media");
      void verify(active);
    };
    other.ondatachannel = ({ channel }) => {
      channel.onerror = channel.onclose = lost;
      channel.onmessage = ({ data }) => {
        if (!stop.aborted) {
          try { channel.send(data); } catch { lost(); }
        }
      };
    };
  }

  async function check(signal, report = () => {}) {
    let timeoutResult = "failed";
    const outcome = await measure(signal, CHECK_WAIT_MS, connect);
    return outcome === "timeout" ? timeoutResult : outcome;

    async function connect(audio, stop, finish) {
      const local = sender(generatedTrack(audio, stop, 0));
      let other;
      stop.addEventListener("abort", () => {
        local.events.close();
        local.pc.close();
        other?.close();
      }, { once: true });
      other = new RTCPeerConnection({ iceServers: [] });
      function stage(label, failure) {
        if (stop.aborted) return;
        timeoutResult = failure;
        report(label);
      }
      stage("finding", "gathering");
      const found = () => {
        if (timeoutResult === "gathering") stage("connecting", "unreachable");
      };
      verifyLink(local, other, stop, finish, stage);
      await exchange(local.pc, other, await local.pc.createOffer(), stop, found, finish);
      if (stop.aborted) return;
      const returning = generatedTrack(audio, stop, 0);
      other.addTrack(returning.getAudioTracks()[0], returning);
      await exchange(other, local.pc, await other.createAnswer(), stop, found, finish);
    }
  }

  window.RadioLivePeer = { sender, offer, closeAudio, check, checkAudio };
})();
