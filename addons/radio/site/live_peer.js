/* The station call and the in-tab check use the same audio sender and SDP offer. */
(function () {
  "use strict";
  const ICE_WAIT_MS = 10_000;
  const CHECK_WAIT_MS = 25_000;
  const STATS_INTERVAL_MS = 200;

  function gathered(pc, signal) {
    if (pc.iceGatheringState === "complete") return Promise.resolve();
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(cancel, ICE_WAIT_MS);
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

  // Both endpoints and both silent tracks live in this tab. This path has
  // neither a microphone acquisition callback nor a remote signalling URL.
  async function check(signal) {
    if (signal.aborted) return "cancelled";
    const lifetime = new AbortController();
    const streams = [];
    let audio, silence, local, other, timer, statsTimer, settle;
    const result = new Promise(resolve => { settle = resolve; });
    const finish = outcome => {
      if (lifetime.signal.aborted) return;
      lifetime.abort();
      settle(outcome);
    };
    const cancel = () => finish("cancelled");
    const failed = () => finish("failed");
    async function receivedAudio(pc) {
      const stats = await pc.getStats();
      for (const report of stats.values()) {
        if (report.type === "inbound-rtp" && report.kind === "audio" && report.packetsReceived > 0) return true;
      }
      return false;
    }
    // A negotiated track alone doesn't tell us if media crossed the link.
    async function verifyAudio() {
      if (lifetime.signal.aborted) return;
      try {
        const received = await Promise.all([receivedAudio(local.pc), receivedAudio(other)]);
        if (lifetime.signal.aborted) return;
        if (received.every(Boolean)) finish("passed");
        else statsTimer = setTimeout(verifyAudio, STATS_INTERVAL_MS);
      } catch { failed(); }
    }
    function monitor(pc) {
      pc.onconnectionstatechange = () => {
        if (["failed", "closed", "disconnected"].includes(pc.connectionState)) failed();
      };
      pc.ontrack = ({ track }) => {
        track.onended = failed;
      };
    }
    function silentTrack() {
      const output = audio.createMediaStreamDestination();
      streams.push(output);
      silence.connect(output);
      return output.stream;
    }
    async function connect() {
      const stop = lifetime.signal;
      audio = new AudioContext();
      await audio.resume();
      if (stop.aborted) return;
      silence = audio.createConstantSource();
      silence.offset.value = 0;
      silence.start();
      local = sender(silentTrack());
      other = new RTCPeerConnection({ iceServers: [] });
      monitor(local.pc);
      monitor(other);
      local.events.onerror = failed;
      local.events.onopen = () => {
        if (!stop.aborted) {
          try { local.events.send("check"); } catch { failed(); }
        }
      };
      local.events.onmessage = ({ data }) => {
        if (data === "received") void verifyAudio();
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
      const returning = silentTrack();
      other.addTrack(returning.getAudioTracks()[0], returning);
      const answer = await description(other, await other.createAnswer(), stop);
      await local.pc.setRemoteDescription(answer);
    }

    try {
      signal.addEventListener("abort", cancel, { once: true });
      timer = setTimeout(() => finish("timeout"), CHECK_WAIT_MS);
      void connect().catch(failed);
      return await result;
    } finally {
      clearTimeout(timer);
      clearTimeout(statsTimer);
      signal.removeEventListener("abort", cancel);
      local?.events.close();
      local?.pc.close();
      other?.close();
      silence?.disconnect();
      for (const output of streams) for (const track of output.stream.getTracks()) track.stop();
      if (audio && audio.state !== "closed") await audio.close();
    }
  }

  window.RadioLivePeer = { sender, offer, check };
})();
