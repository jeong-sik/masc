/* Media belongs to this tab. Never attach the station player to the call. */
(function () {
  "use strict";
  const ICE_WAIT_MS = 10_000;
  const CONNECT_WAIT_MS = 35_000;
  const CLOSE_WAIT_MS = 5_000;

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

  function open({ mode, opening, channel, onStatus, onLine, onUsage, onContext, onDraft, onEnd }) {
    const controller = new AbortController();
    const { signal } = controller;
    const studio = mode === "studio";
    const roles = studio ? ["host", "panel"] : ["listener"];
    const peers = new Map();
    let microphone, audio, connectTimer, closingTimer;
    let live = false;
    let ended = false;
    let problem = null;
    let totalTokens = 0;
    const report = () => onUsage({
      seconds: [...peers.values()].reduce((n, peer) => n + peer.seconds, 0),
      tokens: totalTokens,
    });

    function finish() {
      if (ended) return;
      ended = true;
      clearTimeout(connectTimer);
      clearTimeout(closingTimer);
      for (const peer of peers.values()) {
        peer.events.close();
        peer.pc.close();
      }
      onEnd({ problem, incomplete: [...peers.values()].some(p => p.posted && !p.finalUsage) });
    }

    function stop(reason = null, immediate = false) {
      if (ended) return;
      if (!signal.aborted) {
        problem = reason;
        controller.abort();
        clearTimeout(connectTimer);
        microphone?.getTracks().forEach(track => track.stop());
        for (const peer of peers.values()) {
          peer.source?.disconnect();
          if (peer.bridge) peer.outgoing.getTracks().forEach(track => track.stop());
          if (peer.started && !peer.closed && peer.events.readyState === "open") {
            try {
              peer.events.send(JSON.stringify({ type: "session.close" }));
              peer.waiting = !peer.closed;
            } catch { peer.waiting = false; }
          }
        }
        if (audio) void audio.close().catch(() => { problem ||= "audio"; });
        onStatus("closing");
        closingTimer = setTimeout(finish, CLOSE_WAIT_MS);
      }
      if (immediate || [...peers.values()].every(peer => !peer.waiting)) finish();
    }

    function ready() {
      if (live || signal.aborted || peers.size !== roles.length ||
          [...peers.values()].some(p => !p.started || !p.source)) return;
      live = true;
      clearTimeout(connectTimer);
      onStatus("connected");
      if (studio) {
        peers.get("host").send({
          type: "session.commentary.append", delegation_id: null, content: opening,
        });
      }
    }

    function prepare(role) {
      const pc = new RTCPeerConnection();
      const events = pc.createDataChannel("oai-events");
      const bridge = studio ? audio.createMediaStreamDestination() : null;
      const outgoing = bridge ? bridge.stream : microphone;
      function send(command) {
        if (signal.aborted) return;
        events.send(JSON.stringify({ ...command, event_id: crypto.randomUUID() }));
      }
      const peer = {
        pc, events, bridge, outgoing, send, source: null, seconds: 0,
        posted: false, started: false, closed: false, waiting: false, finalUsage: false,
      };
      peers.set(role, peer);
      pc.addTrack(outgoing.getAudioTracks()[0], outgoing);

      const receive = studio ? null : window.RadioLiveTools.listener({
        channel, signal, send, onContext, onDraft, onError: () => stop("tool"),
        onUsage(usage) {
          if (Number.isSafeInteger(usage?.total_tokens)) totalTokens += usage.total_tokens;
          report();
        },
      });
      pc.ontrack = ({ track }) => {
        if (signal.aborted || track.kind !== "audio" || peer.source) return;
        try {
          track.onended = () => stop("connection");
          peer.source = audio.createMediaStreamSource(new MediaStream([track]));
          peer.source.connect(audio.destination);
          if (studio) {
            const other = peers.get(role === "host" ? "panel" : "host");
            peer.source.connect(other.bridge);
          }
          ready();
        } catch { stop("audio"); }
      };
      pc.onconnectionstatechange = () => {
        if (["disconnected", "failed", "closed"].includes(pc.connectionState)) stop("connection");
      };
      events.onerror = () => stop("connection");
      events.onclose = () => {
        peer.waiting = false;
        stop("connection");
      };
      events.onmessage = ({ data }) => {
        if (ended) return;
        try {
          const event = JSON.parse(data);
          if (event.type === "session.closed" || event.type === "session.usage.updated") {
            if (Number.isFinite(event.usage?.seconds) && event.usage.seconds >= 0) {
              peer.seconds = event.usage.seconds;
              peer.finalUsage = event.type === "session.closed";
              report();
            }
            if (event.type === "session.closed") {
              peer.closed = true;
              peer.waiting = false;
              stop("remote");
            }
            return;
          }
          if (signal.aborted) return;
          switch (event.type) {
            case "session.started":
              peer.started = true;
              ready();
              break;
            case "session.input_transcript.delta":
              if (!studio) onLine("you", event.delta);
              break;
            case "session.output_transcript.delta":
              onLine(role, event.delta);
              break;
            case "response.event":
              receive?.(event);
              break;
            case "session.delegation.created":
              if (studio && event.delegation?.target === "client") {
                send({ type: "session.thinking.append", delegation_id: event.delegation.id,
                       content: "외부 조회가 없는 리허설입니다. 확인할 수 없는 사실은 말하지 마세요." });
              }
              break;
            case "error":
              stop("session");
              break;
          }
        } catch { stop("session"); }
      };
    }

    async function connect([role, peer]) {
      const { pc } = peer;
      await pc.setLocalDescription(await pc.createOffer());
      await gathered(pc, signal);
      if (signal.aborted) return;
      peer.posted = true;
      const response = await fetch("/live/session", {
        method: "POST", signal, credentials: "same-origin",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ channel, role, sdp: pc.localDescription.sdp }),
      });
      if (!response.ok) {
        stop(response.status === 503 ? "configuration" : "offer");
        return;
      }
      const answer = await response.json();
      if (signal.aborted) return;
      if (!answer?.session?.id || answer.transport?.type !== "webrtc" || !answer.transport.sdp) {
        stop("offer");
        return;
      }
      await pc.setRemoteDescription({ type: "answer", sdp: answer.transport.sdp });
    }

    async function start() {
      audio = new AudioContext();
      await audio.resume();
      if (signal.aborted) return;
      if (!studio) {
        onStatus("permission");
        try {
          const stream = await navigator.mediaDevices.getUserMedia({
            audio: { echoCancellation: true, noiseSuppression: true }, video: false,
          });
          if (signal.aborted) {
            stream.getTracks().forEach(track => track.stop());
            return;
          }
          microphone = stream;
          microphone.getAudioTracks()[0].onended = () => stop("microphone");
        } catch { stop("microphone"); return; }
      }
      onStatus("connecting");
      roles.forEach(prepare);
      await Promise.all([...peers].map(connect));
    }

    onStatus("starting");
    connectTimer = setTimeout(() => stop("timeout"), CONNECT_WAIT_MS);
    void start().catch(() => stop("connection"));
    return { stop, mute(value) {
      if (microphone && !signal.aborted) microphone.getAudioTracks()[0].enabled = !value;
    } };
  }

  window.RadioLiveAudio = { open };
})();
