/* The station call and the in-tab check use the same audio sender and SDP offer. */
(function () {
  "use strict";
  const ICE_WAIT_MS = 10_000;
  const CHECK_WAIT_MS = 25_000;
  const AUDIO_WAIT_MS = 5_000;
  const STATS_INTERVAL_MS = 200;
  const TEST_LEVEL = 0.25;
  class GatheringTimeout extends Error {}

  function gathered(pc, signal) {
    if (pc.iceGatheringState === "complete") return Promise.resolve();
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(() => {
        finish();
        reject(new GatheringTimeout());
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

  async function description(pc, initial, signal) {
    if (signal.aborted) throw new Error("closed");
    await pc.setLocalDescription(initial);
    await gathered(pc, signal);
    if (signal.aborted) throw new Error("closed");
    return pc.localDescription;
  }

  async function offer(pc, signal) {
    return description(pc, await pc.createOffer(), signal);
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
    const failed = error => finish(error instanceof GatheringTimeout ? "gathering" : "failed");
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

  async function receivedAudio(pc) {
    const stats = await pc.getStats();
    for (const report of stats.values()) {
      if (report.type === "inbound-rtp" && report.kind === "audio" && report.packetsReceived > 0) return true;
    }
    return false;
  }

  async function check(signal) {
    let echoed = false;
    const outcome = await measure(signal, CHECK_WAIT_MS, connect);
    return outcome === "timeout" && echoed ? "media" : outcome;

    async function connect(audio, stop, finish) {
      const failed = () => finish("failed");
      const local = sender(generatedTrack(audio, stop, 0));
      let other, statsTimer;
      stop.addEventListener("abort", () => {
        clearTimeout(statsTimer);
        local.events.close();
        local.pc.close();
        other?.close();
      }, { once: true });
      other = new RTCPeerConnection({ iceServers: [] });
      for (const pc of [local.pc, other]) {
        pc.onconnectionstatechange = () => {
          if (["failed", "closed", "disconnected"].includes(pc.connectionState)) finish("disconnected");
        };
        pc.ontrack = ({ track }) => { track.onended = failed; };
      }
      // A negotiated track alone doesn't tell us if media crossed the link.
      async function verifyAudio() {
        if (stop.aborted) return;
        try {
          const received = await Promise.all([receivedAudio(local.pc), receivedAudio(other)]);
          if (stop.aborted) return;
          if (received.every(Boolean)) finish("passed");
          else statsTimer = setTimeout(verifyAudio, STATS_INTERVAL_MS);
        } catch { failed(); }
      }
      local.events.onerror = failed;
      local.events.onopen = () => {
        if (!stop.aborted) {
          try { local.events.send("check"); } catch { failed(); }
        }
      };
      local.events.onmessage = ({ data }) => {
        if (data !== "received" || echoed) return;
        echoed = true;
        void verifyAudio();
      };
      other.ondatachannel = ({ channel }) => {
        channel.onerror = failed;
        channel.onmessage = ({ data }) => {
          if (!stop.aborted && data === "check") {
            try { channel.send("received"); } catch { failed(); }
          }
        };
      };
      await other.setRemoteDescription(await offer(local.pc, stop));
      if (stop.aborted) return;
      const returning = generatedTrack(audio, stop, 0);
      other.addTrack(returning.getAudioTracks()[0], returning);
      const answer = await description(other, await other.createAnswer(), stop);
      await local.pc.setRemoteDescription(answer);
    }
  }

  window.RadioLivePeer = { sender, offer, closeAudio, check, checkAudio };
})();
