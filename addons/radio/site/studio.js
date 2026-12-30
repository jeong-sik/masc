import { airLabel, clearPicture, connectionMs, follow, programmeClock } from "./frame.mjs";
import { paintChoice } from "./layers.mjs";
import { scenePicker } from "./sources.mjs";
import { pictureEncoder } from "./encoder.mjs";
import { outputMonitor } from "./monitor.mjs";

(() => {
  const $ = id => document.getElementById(id);
  const channel = $("channel");
  const preview = $("preview").getContext("2d", { alpha: false });
  // Only the sender exports every picture to a JPEG. Let the browser
  // optimize those reads independently of the operator's preview.
  const output = $("output").getContext("2d", { alpha: false, willReadFrequently: true });
  const previewPeriod = 1000 / 24;
  const jpegQuality = 0.83;
  const requested = new URLSearchParams(location.search).get("ch");
  const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
  let korean = true;
  const t = (en, ko) => korean ? ko : en;

  // Selection and transmission have different lifetimes. Opening another
  // channel never moves a live sender or a partially recorded clip to it.
  let picker;
  const monitor = outputMonitor(t);
  let signal = null;
  let stoppedPublisher = null;
  let clock = null;
  let busy = false;
  let clip;
  let reading = null;
  let disposed = false;

  const seconds = ms => {
    const s = Math.floor(ms / 1000);
    return [Math.floor(s / 60), s % 60].map(n => String(n).padStart(2, "0")).join(":");
  };

  // A missing or broken preview must never end a different live source.
  // Retry a failed renderer only after the operator changes the selection.
  let previewReady = false;
  let failedPreview = false;
  let lastPreview = -Infinity;

  // The operator sees the same raster the sender just made, unless
  // previewing a different selection or recording a 24 fps preview clip.
  function samePicture() {
    return signal?.live && signal.scene === picker.current && !clip.recording;
  }

  function updatePreview(now, data = null, liveLabel = null) {
    const crossedCut = clock && lastPreview < clock.cut && now >= clock.cut;
    lastPreview = now;
    const frame = clock?.at(now);
    if (frame && (data || crossedCut)) showLineup(frame, now < clock.cut ? data : null);
    let label = null;
    const { mix } = picker.current;
    if (frame && !failedPreview) {
      try {
        if (liveLabel) {
          preview.drawImage(output.canvas, 0, 0, preview.canvas.width, preview.canvas.height);
          const description = output.canvas.getAttribute("aria-label");
          if (preview.canvas.getAttribute("aria-label") !== description) preview.canvas.setAttribute("aria-label", description);
          label = liveLabel;
        } else {
          label = paintChoice(preview, frame, picker.current, motion.matches, t);
        }
      } catch {
        failedPreview = true;
      }
    }
    if (!label) clearPicture(preview);
    picker.describe(label);
    $("empty-layers").hidden = mix.layers.length > 0;
    $("preview-error").hidden = !frame || !!label || !mix.layers.length;
    if (previewReady !== !!label) {
      previewReady = !!label;
      clip.ready(previewReady);
      controls();
    }
  }

  function sendPicture(choice, now) {
    const frame = clock.at(now);
    let sceneLabel;
    try {
      sceneLabel = paintChoice(output, frame, choice, motion.matches, t);
      if (!sceneLabel) return false;
    } catch {
      return false;
    }
    if (samePicture()) updatePreview(now, null, sceneLabel);
    const mode = picker.isAutomatic(choice) ? t("Auto", "자동") : t("Manual", "수동");
    const label = mode + " · " + sceneLabel;
    if ($("sending-scene").textContent !== label) $("sending-scene").textContent = label;
    const layers = choice.mix.layers.map(layer => layer.label(t)).join(" · ");
    if ($("sending-layers").textContent !== layers) $("sending-layers").textContent = layers;
    return true;
  }

  function animate(now) {
    if (clock && ((lastPreview < clock.cut && now >= clock.cut)
        || (!samePicture() && now - lastPreview >= (motion.matches ? 1000 : previewPeriod)))) updatePreview(now);
    requestAnimationFrame(animate);
  }

  function inform(message) {
    $("problem").textContent = message;
    $("problem").hidden = !message;
  }

  function showLineup(frame, data) {
    if (!data) monitor.clearSample();
    $("air-state").textContent = airLabel(frame.state, t);
    $("air-state").toggleAttribute("data-live", frame.state === "live");
    $("programme").textContent = frame.labels.programme || frame.labels.channel;
    $("host").textContent = data?.host || "";
    $("now").textContent = frame.state === "live" ? [frame.labels.title, frame.labels.byline].filter(Boolean).join(" · ") : "";
    $("up-next").textContent = data?.next[0]?.title || data?.next_show || t("Not announced", "미정");
  }

  function receive(data, requestedAt) {
    clock = programmeClock(data, channel.value, requestedAt, t);
    const now = performance.now();
    if (samePicture()) showLineup(clock.at(now), now < clock.cut ? data : null);
    else updatePreview(now, data);
  }

  // Replacing the label under a pressed pointer makes WebKit drop the click
  // on release. A station refresh is not necessarily a change of action.
  function action(button, label, disabled) {
    if (button.textContent !== label) button.textContent = label;
    if (button.disabled !== disabled) button.disabled = disabled;
  }

  function controls() {
    const live = signal?.live === true;
    monitor.lock(!!signal || busy);
    document.body.toggleAttribute("data-sending", live);
    document.body.toggleAttribute("data-engaged", !!signal);
    $("state").textContent = live ? t("Sending", "송출 중")
      : signal ? t("Connecting", "연결 중")
      : busy && stoppedPublisher ? t("Stopping", "송출 종료 중")
      : busy ? t("Another console is live", "다른 콘솔에서 송출 중")
      : t("Standby", "대기");
    action($("toggle"), live ? t("Stop video", "영상 송출 종료")
      : signal ? t("Cancel connection", "연결 취소") : t("Start local video", "이 기기에 송출 시작"),
      !signal && (busy || !previewReady || !window.WebSocket));
    $("idle").hidden = live;
    const sameSource = live && signal.scene.source === picker.current.source;
    $("take").hidden = !live || (sameSource && signal.scene.mix.key === picker.current.mix.key);
    action($("take"), sameSource ? t("Apply layers →", "레이어 적용 →") : picker.isAutomatic(picker.current)
      ? t("Take auto scenes →", "자동 연출로 전환 →") : t("Switch to preview →", "선택한 장면으로 전환 →"),
      !previewReady);
    $("sending-scene").hidden = !live;
    $("sending-layers").hidden = !live;
    $("open-screen").hidden = !live;
  }

  function cancelRead() {
    reading?.();
    reading = null;
  }

  function read() {
    if (signal || disposed) return;
    cancelRead();
    reading = follow("/studio/status?ch=" + encodeURIComponent(channel.value), (data, requestedAt) => {
      const recovered = !clock;
      receive(data.programme, requestedAt);
      void picker.offer(data.auto_scenes === true);
      // A status reply can still describe our own socket while the
      // publisher's close is in flight. Leave its controls cleared.
      busy = data.occupied;
      if (!busy || data.publisher !== stoppedPublisher) stoppedPublisher = null;
      monitor.offer(data.simulcast, data.profile, data.programme, data.input_revision, clock.cut);
      monitor.show(stoppedPublisher ? null : data.transmission);
      $("viewers").textContent = busy && !stoppedPublisher ? String(data.viewers) : "–";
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
    busy = false;
    monitor.reset();
    $("air-state").removeAttribute("data-live");
    $("air-state").textContent = airLabel(null, t);
    for (const id of ["programme", "host", "now", "up-next", "viewers"]) $(id).textContent = "";
    updatePreview(performance.now());
  }

  function stop(message = "") {
    const prior = signal;
    signal = null;
    if (prior) {
      stoppedPublisher = prior.publisher || null;
      clearTimeout(prior.deadline);
      prior.encoder?.close();
      prior.socket.close();
      clearPicture(output);
    }
    monitor.reset();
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
    if (!previewReady) return;
    cancelRead();
    inform("");
    const url = new URL("/studio/publish", location.origin);
    url.protocol = location.protocol === "https:" ? "wss:" : "ws:";
    url.searchParams.set("ch", channel.value);
    if (monitor.selected()) url.searchParams.set("output", "hls");
    let requestedAt = performance.now();
    let socket;
    try {
      socket = new WebSocket(url);
    } catch {
      stop(failure());
      return;
    }
    const separate = monitor.selected() && monitor.separate();
    const session = { socket, scene: picker.current, live: false, started: null };
    signal = session;
    controls();
    function deadline() {
      clearTimeout(session.deadline);
      session.deadline = setTimeout(() => { if (signal === session) stop(failure()); }, connectionMs);
    }
    deadline();
    socket.onclose = event => { if (signal === session) stop(failure(event.code)); };
    socket.onmessage = async event => {
      if (signal !== session) return;
      try {
        const frame = JSON.parse(event.data);
        if (!session.encoder) {
          session.publisher = frame.publisher;
          // Paint at the encoder's native size. The independent preview
          // and ordinary JPEG feed keep their own dimensions.
          output.canvas.width = frame.output?.width ?? preview.canvas.width;
          output.canvas.height = frame.output?.height ?? preview.canvas.height;
          session.encoder = pictureEncoder(output.canvas, jpegQuality,
            separate && frame.output?.height === 1080, monitor.encoding);
        }
        if (frame.programme) receive(frame.programme, requestedAt);
        const now = performance.now();
        if (frame.accepted && !session.live) {
          session.started = now;
          session.live = true;
          controls();
        }
        // Leave the full frame budget to the picture. Stream changes
        // still reach the operator immediately between counter updates.
        if (session.live && (!session.nextStats || now >= session.nextStats
            || frame.output?.silence_history || frame.output?.state !== session.state || frame.output?.sound !== session.sound)) {
          session.nextStats = now + 250;
          session.state = frame.output?.state;
          session.sound = frame.output?.sound;
          monitor.show(frame);
          $("viewers").textContent = String(frame.viewers);
          $("elapsed").textContent = seconds(now - session.started);
        }
        deadline();
        // A take can happen while the browser encodes a JPEG. Repaint for
        // the same request so the next send never carries the old selection.
        while (signal === session) {
          const choice = session.scene;
          if (!sendPicture(choice, performance.now())) {
            stop(t("Cannot draw this scene. Video stopped.", "장면을 그릴 수 없어 영상 송출을 멈췄어요."));
            return;
          }
          const blob = await session.encoder.encode();
          if (signal !== session || socket.readyState !== WebSocket.OPEN) return;
          if (choice !== session.scene) continue;
          if (blob?.type !== "image/jpeg") {
            stop(t("Could not export the frame.", "화면을 영상으로 바꾸지 못했어요."));
            return;
          }
          requestedAt = performance.now();
          socket.send(blob);
          return;
        }
      } catch {
        if (signal === session) stop(failure());
      }
    };
  }

  function tune() {
    const search = "?ch=" + encodeURIComponent(channel.value);
    history.replaceState(null, "", "/studio" + search);
    $("listen").href = "/" + search;
    $("open-screen").href = "/" + search + "&video=1";
    failedPreview = false;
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
        failedPreview = false;
        updatePreview(performance.now());
        controls();
      });
      $("take").onclick = () => {
        if (signal?.live && previewReady) signal.scene = picker.current;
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
