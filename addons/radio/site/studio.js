import { airLabel, clearPicture, connectionMs, follow, paintFrame, programmeClock } from "./frame.mjs";
import { scenePicker } from "./sources.mjs";

(() => {
  const $ = id => document.getElementById(id);
  const channel = $("channel");
  const preview = $("preview").getContext("2d", { alpha: false });
  const output = $("output").getContext("2d", { alpha: false });
  const previewPeriod = 1000 / 24;
  const jpegQuality = 0.83;
  const requested = new URLSearchParams(location.search).get("ch");
  const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
  let korean = true;
  const t = (en, ko) => korean ? ko : en;

  // Selection and transmission have different lifetimes. Opening another
  // channel never moves a live sender or a partially recorded clip to it.
  let picker;
  let signal = null;
  let clock = null;
  let busy = false;
  let clip;
  let reading = null;
  let disposed = false;

  const seconds = ms => {
    const s = Math.floor(ms / 1000);
    return [Math.floor(s / 60), s % 60].map(n => String(n).padStart(2, "0")).join(":");
  };

  function paint(context, choice, now) {
    if (!clock) {
      clearPicture(context);
      if (context === preview) picker.describe(null);
      return;
    }
    const frame = clock(now);
    const scene = choice.select(frame);
    if (context === preview) picker.describe(scene);
    else {
      const mode = picker.isAutomatic(choice) ? t("Auto", "자동") : t("Manual", "수동");
      const label = scene ? mode + " · " + scene.label : t("No scene", "장면 없음");
      if ($("sending-scene").textContent !== label) $("sending-scene").textContent = label;
    }
    paintFrame(context, scene?.plate, frame, motion.matches);
  }

  let lastPreview = -Infinity;
  function animate(now) {
    if (now - lastPreview >= (motion.matches ? 1000 : previewPeriod)) {
      paint(preview, picker.current, now);
      lastPreview = now;
    }
    requestAnimationFrame(animate);
  }

  function inform(message) {
    $("problem").textContent = message;
    $("problem").hidden = !message;
  }

  function receive(data) {
    const now = performance.now();
    clock = programmeClock(data, channel.value, now, t);
    paint(preview, picker.current, now);
    lastPreview = now;
    $("air-state").textContent = airLabel(data.state, t);
    $("air-state").toggleAttribute("data-live", data.state === "live");
    $("programme").textContent = data.programme || data.name;
    $("host").textContent = data.host || "";
    $("now").textContent = [data.title, data.byline].filter(Boolean).join(" · ");
    $("up-next").textContent = data.next[0]?.title || data.next_show || t("Not announced", "미정");
    clip.ready(true);
  }

  function controls() {
    const live = signal?.live === true;
    document.body.toggleAttribute("data-sending", live);
    document.body.toggleAttribute("data-engaged", !!signal);
    $("state").textContent = live ? t("Sending", "송출 중")
      : signal ? t("Connecting", "연결 중") : busy ? t("Another console is live", "다른 콘솔에서 송출 중")
      : t("Standby", "대기");
    $("toggle").textContent = live ? t("Stop video", "영상 송출 종료")
      : signal ? t("Cancel connection", "연결 취소") : t("Start local video", "이 기기에 송출 시작");
    $("toggle").disabled = !signal && (busy || !clock || !window.WebSocket);
    $("idle").hidden = live;
    $("take").hidden = !live || signal.scene === picker.current;
    $("take").textContent = picker.isAutomatic(picker.current)
      ? t("Take auto scenes →", "자동 연출로 전환 →") : t("Switch to preview →", "선택한 장면으로 전환 →");
    $("sending-scene").hidden = !live;
    $("open-screen").hidden = !live;
  }

  function cancelRead() {
    reading?.();
    reading = null;
  }

  function read() {
    if (signal || disposed) return;
    cancelRead();
    reading = follow("/studio/status?ch=" + encodeURIComponent(channel.value), data => {
      const recovered = !clock;
      receive(data.programme);
      void picker.offer(data.auto_scenes === true);
      busy = data.occupied;
      $("viewers").textContent = busy ? String(data.viewers) : "–";
      if (recovered) inform("");
      controls();
      return data.programme;
    }, () => {
      clearProgramme();
      inform(t("No station data. Check the channel.", "방송 정보를 읽지 못했어요. 채널을 확인하세요."));
      controls();
    });
  }

  function clearProgramme() {
    clock = null;
    clip.ready(false);
    busy = false;
    $("air-state").removeAttribute("data-live");
    $("air-state").textContent = airLabel(null, t);
    for (const id of ["programme", "host", "now", "up-next", "viewers"]) $(id).textContent = "";
    paint(preview, picker.current, performance.now());
  }

  function stop(message = "") {
    const prior = signal;
    signal = null;
    if (prior) {
      clearTimeout(prior.deadline);
      prior.socket.close();
      clearPicture(output);
    }
    $("elapsed").textContent = "00:00";
    $("viewers").textContent = "–";
    controls();
    inform(message);
    read();
  }

  function failure(code) {
    if (code === 4101) return t("This channel is in use.", "다른 콘솔이 이 채널에 송출하고 있어요.");
    if (code === 4103) return t("The channel closed.", "채널이 닫혀 송출을 중단했어요.");
    return t("Video disconnected. Start again to reconnect.", "영상 연결이 끊겼어요. 다시 시작해 주세요.");
  }

  function start() {
    cancelRead();
    inform("");
    const url = new URL("/studio/publish", location.origin);
    url.protocol = location.protocol === "https:" ? "wss:" : "ws:";
    url.searchParams.set("ch", channel.value);
    let socket;
    try {
      socket = new WebSocket(url);
    } catch {
      stop(failure());
      return;
    }
    const session = { socket, scene: picker.current, live: false, started: null };
    signal = session;
    controls();
    function deadline() {
      clearTimeout(session.deadline);
      session.deadline = setTimeout(() => { if (signal === session) stop(failure()); }, connectionMs);
    }
    deadline();
    socket.onclose = event => { if (signal === session) stop(failure(event.code)); };
    socket.onmessage = event => {
      if (signal !== session) return;
      try {
        const frame = JSON.parse(event.data);
        if (frame.programme) receive(frame.programme);
        const now = performance.now();
        if (frame.accepted && !session.live) {
          session.started = now;
          session.live = true;
          controls();
        }
        if (session.live) {
          $("viewers").textContent = String(frame.viewers);
          $("elapsed").textContent = seconds(now - session.started);
        }
        deadline();
        paint(output, session.scene, now);
        output.canvas.toBlob(blob => {
          if (signal !== session || socket.readyState !== WebSocket.OPEN) return;
          if (blob?.type !== "image/jpeg") {
            stop(t("Could not export the frame.", "화면을 영상으로 바꾸지 못했어요."));
            return;
          }
          socket.send(blob);
        }, "image/jpeg", jpegQuality);
      } catch {
        stop(failure());
      }
    };
  }

  function tune() {
    const search = "?ch=" + encodeURIComponent(channel.value);
    history.replaceState(null, "", "/studio" + search);
    $("listen").href = "/" + search;
    $("open-screen").href = "/" + search + "&video=1";
    picker.tune(channel.value);
    clip.reset();
    clearProgramme();
    stop();
  }

  async function boot() {
    try {
      const response = await fetch("/station", { cache: "no-store", signal: AbortSignal.timeout(connectionMs) });
      if (!response.ok) throw new Error("No station");
      const station = await response.json();
      if (station.capabilities.studio !== "/studio" || !station.channels.length) throw new Error("No studio");
      korean = /^ko([_-]|$)/i.test(station.station.language || navigator.language);
      if (!korean) {
        document.documentElement.lang = "en";
        document.querySelectorAll("[data-en]").forEach(el => { el.textContent = el.dataset.en; });
      }
      $("station").textContent = station.station.name;
      channel.replaceChildren(...station.channels.map(row => new Option(row.name, row.id)));
      channel.value = requested || station.selected_channel;
      channel.disabled = false;
      clip = window.RadioStudioClip(preview.canvas, t);
      picker = scenePicker(t, () => {
        paint(preview, picker.current, performance.now());
        controls();
      });
      $("take").onclick = () => {
        if (signal?.live) signal.scene = picker.current;
        controls();
      };
      $("toggle").onclick = () => signal ? stop() : start();
      channel.onchange = tune;
      window.addEventListener("pagehide", () => {
        disposed = true;
        cancelRead();
        clip.reset();
        stop();
      });
      window.addEventListener("pageshow", () => {
        if (disposed) {
          disposed = false;
          if (channel.value) tune();
        }
      });
      requestAnimationFrame(animate);
      if (channel.value) tune();
      else inform(t("Choose an available channel.", "채널이 없습니다. 다른 채널을 고르세요."));
    } catch {
      inform(t("Could not open the studio. Reload this page.", "콘솔을 열지 못했어요. 새로고침해 주세요."));
    }
  }
  void boot();
})();
