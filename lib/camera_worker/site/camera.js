(() => {
  "use strict";
  const byId = id => document.getElementById(id);
  const [view, list, start, stop, decline, status, hint, empty, prompt] =
    ["view", "devices", "start", "stop", "decline", "status", "hint", "empty", "prompt"].map(byId);
  const copy = {
    idle: ["꺼짐", "이 기기에서 카메라를 켜세요."],
    requested: ["요청 도착", "Patchbay에서 미리보기를 요청했습니다."],
    opening: ["연결 중", "브라우저에서 카메라를 허용하세요."],
    live: ["미리보기 중", "다른 창에서 카메라를 사용하고 있습니다."],
    stopping: ["해제 중", "카메라 해제를 확인하고 있습니다."],
    stopped: ["꺼짐", "카메라를 껐습니다."],
    unavailable: ["연결 실패", "카메라 연결과 다른 앱의 사용 여부를 확인하세요."],
    denied: ["권한 없음", "브라우저와 시스템 설정에서 카메라 사용을 허용하세요."],
    lost: ["연결 끊김", "기기 연결을 확인하고 다시 켜세요."],
    expired: ["요청 만료", "2분 동안 응답이 없어 요청이 만료됐습니다."],
    declined: ["요청 거절", "미리보기 요청을 거절했습니다."],
    cancelled: ["요청 취소", "미리보기 요청이 취소됐습니다."],
    unconfirmed: ["확인 필요", "사용 중인 창의 응답이 없습니다. 카메라 표시등을 확인하세요."],
    offline: ["연결 안 됨", "카메라 Lane과 연결을 확인하고 있습니다."],
  };
  let state, session, polling = false, closed = false;
  const active = run => !closed && run === session;
  const dispose = stream => stream?.getTracks().forEach(track => track.stop());

  async function request(event) {
    const response = await fetch(event ? "/event" : "/state", {
      method: event ? "POST" : "GET", cache: "no-store", keepalive: Boolean(event),
      headers: event ? { "Content-Type": "application/json" } : {},
      body: event ? JSON.stringify(event) : undefined, signal: AbortSignal.timeout(4500),
    });
    if (!response.ok) throw new Error("Connection changed");
    return response.json();
  }

  function render(next = state) {
    state = next;
    const name = session && !session.lease ? "opening" : state?.state || "offline";
    const busy = ["opening", "stopping", "live"].includes(name);
    status.textContent = copy[name][0];
    status.dataset.state = name;
    prompt.textContent = copy[name][1];
    if (busy && !session && name === "opening") prompt.textContent = "다른 창에서 카메라를 연결 중입니다.";
    empty.hidden = Boolean(session?.stream);
    start.hidden = Boolean(session);
    start.disabled = busy || !state || !navigator.mediaDevices?.getUserMedia;
    stop.hidden = !session;
    stop.textContent = session?.stream ? "카메라 끄기" : "연결 취소";
    decline.hidden = Boolean(session) || name !== "requested";
    list.disabled = !session?.stream || session.switching || list.options.length < 2;
    if (session?.stream && session.switching) hint.textContent = "새 카메라의 영상을 기다리는 동안 기존 카메라를 표시합니다.";
    if (!navigator.mediaDevices?.getUserMedia) hint.textContent = "카메라를 지원하는 브라우저에서 열어 주세요.";
  }

  function release(run, event) {
    if (!run.lease) return;
    const lease = run.lease;
    run.lease = null;
    return request({ event, lease }).catch(() => null);
  }

  async function finish(run, reason) {
    if (session !== run) return;
    session = null;
    if (run.probe) run.probe.srcObject = null;
    dispose(run.pending);
    dispose(run.stream);
    view.srcObject = null;
    list.replaceChildren(new Option("기본 카메라", ""));
    hint.textContent = "";
    render(null);
    const next = await release(run, reason);
    // A poll may already have seen another request or a restarted worker.
    if (!session && !closed && next &&
        (!state || (next.epoch === state.epoch && next.revision >= state.revision))) render(next);
  }

  async function report(run, event) {
    const value = await request({ event, lease: run.lease });
    if (!active(run)) return;
    if (value.state === "stopping") return finish(run, "stopped");
    if (!state || value.revision >= state.revision) render(value);
  }

  async function poll() {
    if (polling || closed) return;
    polling = true;
    const run = session;
    try {
      if (run) {
        if (run.lease) await report(run, "keep");
      } else {
        const last = state;
        const next = await request();
        if (!closed && !session && last === state) render(next);
      }
    } catch {
      if (run) await finish(run, "stopped");
      else if (!session) render(null);
    } finally {
      polling = false;
    }
  }

  async function inputs(run) {
    if (!run?.stream || !active(run)) return;
    const stream = run.stream;
    const generation = ++run.listing;
    const devices = await navigator.mediaDevices.enumerateDevices().catch(() => []);
    if (!active(run) || run.stream !== stream || generation !== run.listing) return;
    const current = stream.getVideoTracks()[0]?.getSettings().deviceId;
    const cameras = devices.filter(device => device.kind === "videoinput" && device.deviceId);
    list.replaceChildren(...cameras.map((device, i) =>
      new Option(device.label || "카메라 " + (i + 1), device.deviceId, false, device.deviceId === current)));
    if (!cameras.some(device => device.deviceId === current)) {
      list.add(new Option("현재 카메라", current || "", false, true));
    }
    hint.textContent = cameras.length > 1 ? "영상 입력에서 다른 카메라로 전환할 수 있습니다."
      : "외부 카메라를 연결하면 영상 입력에 표시됩니다.";
    render();
  }

  async function connect(run, id) {
    run.switching = true;
    render();
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({
        video: id ? { deviceId: { exact: id } } : true, audio: false,
      });
      if (!active(run)) return dispose(stream);
      run.pending = stream;
      const track = stream.getVideoTracks()[0];
      if (!track || track.readyState !== "live") throw new Error("No video");
      const removed = new Promise((_, reject) => {
        track.addEventListener("ended", () => {
          if (run.stream === stream) finish(run, "lost");
          else if (run.pending === stream) reject(new Error("Camera disconnected during startup"));
        }, { once: true });
      });
      // A live track can still have no frames. Keep showing the current
      // camera until the replacement can actually play.
      if (run.stream) {
        const probe = run.probe = document.createElement("video");
        probe.muted = true;
        probe.playsInline = true;
        probe.srcObject = stream;
        try {
          await Promise.race([probe.play(), removed]);
        } finally {
          probe.srcObject = null;
          run.probe = null;
        }
        if (!active(run)) return dispose(stream);
        if (track.readyState !== "live") throw new Error("Video ended during switch");
      }
      view.srcObject = stream;
      await Promise.race([view.play(), removed]);
      if (!active(run)) return dispose(stream);
      if (track.readyState !== "live") throw new Error("Video ended during startup");
      const old = run.stream;
      run.stream = stream;
      run.pending = null;
      dispose(old);
    } catch (error) {
      dispose(stream);
      if (!active(run)) return;
      run.pending = null;
      if (!run.stream) return finish(run, error.name === "NotAllowedError" ? "denied" : "unavailable");
      try {
        if (view.srcObject !== run.stream) view.srcObject = run.stream;
        await view.play();
      } catch {
        return finish(run, "lost");
      }
      if (!active(run)) return;
      run.switching = false;
      await inputs(run);
      if (active(run)) hint.textContent = "전환하지 못했습니다. 기존 카메라를 계속 사용합니다.";
      return;
    }
    run.switching = false;
    try {
      await report(run, "playing");
      await inputs(run);
    } catch {
      await finish(run, "stopped");
    }
  }

  function consent(event) {
    return request({ event, revision: state.revision, epoch: state.epoch });
  }

  start.addEventListener("click", async () => {
    if (session || start.disabled || !state || closed) return;
    const run = { listing: 0 };
    session = run;
    render();
    try {
      const claim = await consent("start");
      run.lease = claim.lease;
      if (!active(run)) return release(run, "stopped");
      render(claim);
      await connect(run, "");
    } catch {
      await finish(run, "stopped");
    }
  });
  list.addEventListener("change", () => {
    if (session?.stream && !session.switching && list.value) connect(session, list.value);
  });
  decline.addEventListener("click", async () => {
    if (session || state?.state !== "requested") return;
    const old = state;
    const next = await consent("decline").catch(() => null);
    if (!session && old === state) render(next);
  });
  stop.addEventListener("click", () => { if (session) finish(session, "stopped"); });
  navigator.mediaDevices?.addEventListener("devicechange", () => inputs(session));
  window.addEventListener("pagehide", () => {
    closed = true;
    if (session) finish(session, "stopped");
  });
  window.addEventListener("pageshow", () => { closed = false; poll(); });
  render(null);
  poll();
  setInterval(poll, 2000);
})();
