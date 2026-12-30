// Two mutually exclusive pictures. Neither one starts, records or changes audio.
(() => {
  "use strict";

  const $ = id => document.getElementById(id);
  const tools = $("studio-tools");
  const screen = $("studio-screen");
  const toggle = $("studio-watch");
  const automatic = $("air-screen");
  const expand = $("picture-fullscreen");
  const link = $("studio-link");
  const broadcast = $("broadcast-stage");
  const video = $("vault-video");
  const image = $("stage-image");
  const jump = $("stage-jump");
  const message = $("studio-message");
  const t = (en, ko) => window.RadioListening?.isKorean ? ko : en;
  const promptTimeout = 8000;
  const params = new URLSearchParams(location.search);
  const requested = params.get("video");
  let first = true;
  let channel = null;
  let station;
  let local = false;
  let packet = null;
  let view = null;
  let nativeStage = false;

  // Fetch the public picture modules together. The normal import in follow()
  // still owns activation, failure and browsers without modulepreload.
  let prepared = false;
  function preparePicture() {
    if (prepared) return;
    prepared = true;
    if (!document.createElement("link").relList.supports?.("modulepreload")) return;
    for (const name of ["air_screen.mjs", "frame.mjs", "layers.mjs", "director.mjs", "art.js", "booth.mjs"]) {
      const hint = document.createElement("link");
      hint.rel = "modulepreload";
      hint.href = "/" + name;
      document.head.append(hint);
    }
  }
  if (requested === "auto" && params.get("mini") !== "1") preparePicture();

  // On two-column receivers keep the controls and player in place when
  // switching pictures. Only move the silent canvas, never a media element.
  const wide = matchMedia("(min-width: 950px)");
  const stage = $("wide-screen");
  function dock() {
    // Reparenting the fullscreen element would end fullscreen mode.
    if (document.fullscreenElement === screen && !screen.hidden) return;
    // A first picture may arrive while the user presses Stop feed.
    // Keep the picture and its fullscreen action after the controls.
    if (wide.matches && screen.parentElement !== stage) stage.prepend(screen);
    if (!wide.matches && screen.parentElement !== tools) tools.insertBefore(screen, message);
    stage.hidden = !wide.matches || screen.hidden;
  }
  wide.addEventListener("change", dock);
  document.addEventListener("fullscreenchange", dock);
  dock();

  // An on-air response can arrive between pointer down and release.
  // Leave the pressed text node in place if the action hasn't changed.
  function caption(control, value) {
    if (control.textContent !== value) control.textContent = value;
  }

  function label() {
    const feed = view?.kind === "feed";
    const auto = view?.kind === "auto";
    caption(link, t("Station studio ↗", "방송국 콘솔 ↗"));
    caption(toggle, feed ? t("Stop feed", "수신 중지") : t("Studio feed", "스튜디오 수신"));
    toggle.setAttribute("aria-pressed", String(feed));
    caption(automatic, auto ? t("Audio only", "소리만 듣기") : t("Visual radio", "보이는 라디오"));
    automatic.setAttribute("aria-pressed", String(auto));
    caption(jump, t("View stage", "무대 보기"));
    const focus = document.activeElement;
    automatic.hidden = nativeStage;
    jump.hidden = !nativeStage;
    if (focus === automatic && nativeStage) jump.focus({ preventScroll: true });
    if (focus === jump && !nativeStage) automatic.focus({ preventScroll: true });
    caption(expand, t("Full screen", "전체 화면"));
  }

  function tell(text) {
    message.hidden = !text;
    message.textContent = text;
  }

  function fullscreenTarget() {
    if (!screen.hidden) return screen;
    return nativeStage ? broadcast : null;
  }

  function fullscreenControl() {
    const target = fullscreenTarget();
    expand.hidden = !document.fullscreenEnabled || !target?.requestFullscreen;
    if (target) expand.setAttribute("aria-controls", target.id);
    else expand.removeAttribute("aria-controls");
  }

  function visible(show) {
    if (show === !screen.hidden) {
      fullscreenControl();
      return;
    }
    if (!show) {
      if (document.fullscreenElement === screen) document.exitFullscreen().catch(() => {});
      screen.getContext("2d")?.clearRect(0, 0, screen.width, screen.height);
      screen.removeAttribute("aria-label");
    }
    screen.hidden = !show;
    dock();
    fullscreenControl();
  }

  function disconnect(text = "") {
    const previous = view;
    view = null;
    clearTimeout(previous?.deadline);
    clearTimeout(previous?.retry);
    previous?.socket?.close();
    previous?.renderer?.close();
    visible(false);
    tell(text);
    label();
  }

  function showProgramme() {
    if (!view?.renderer) return;
    const replay = window.RadioReplay?.session?.active;
    const current = packet?.data.channel === channel ? packet : null;
    tell(replay ? t("Return to live to see this channel.", "생방송으로 돌아가면 다시 보여요.")
      : current ? "" : t("Waiting for the station…", "방송국 연결을 기다리고 있어요."));
    // The player's existing stage stays in the DOM throughout. Never
    // open a second media source or cover a broadcast with a title card.
    view.renderer.update(replay || nativeStage ? null : current);
  }

  function stageChanged() {
    // A new src and a seek can both empty the decoder. Keep the same
    // fullscreen surface during a cut. Wait for the first playable frame
    // before taking over from a listener's automatic picture.
    const live = channel && !broadcast.hidden && !window.RadioReplay?.session?.active;
    // An early media end leaves the last frame on an active stage. The
    // playout cue, not the clip duration, determines when to leave it.
    const hasVideo = !video.hidden && video.hasAttribute("src") && !video.error;
    const hasImage = !image.hidden && image.hasAttribute("src") && (!image.complete || image.naturalWidth > 0);
    const ready = (hasVideo && !video.ended && video.readyState >= 2) || (hasImage && image.complete);
    nativeStage = Boolean(live && (ready || (nativeStage && (hasVideo || hasImage))));
    if (!nativeStage && document.fullscreenElement === broadcast) document.exitFullscreen().catch(() => {});
    label();
    showProgramme();
    fullscreenControl();
  }

  async function follow() {
    disconnect();
    if (!channel) return;
    const active = { kind: "auto" };
    view = active;
    label();
    tell(t("Loading the picture…", "화면을 불러오고 있어요."));
    function failed() {
      if (active === view) disconnect(t("Picture unavailable. Radio is independent.",
        "화면을 표시할 수 없어요. 라디오는 그대로 들을 수 있습니다."));
    }
    try {
      preparePicture();
      const { airScreen } = await import("./air_screen.mjs");
      if (active !== view) return;
      active.renderer = airScreen(screen, channel, t, visible, failed);
      showProgramme();
    } catch {
      failed();
    }
  }

  function connect() {
    disconnect();
    if (!channel || !local) return;
    screen.width = 960;
    screen.height = 540;
    const active = { kind: "feed", received: false, transmission: null, delay: 250 };
    view = active;
    tell(t("Waiting for a picture…", "첫 화면을 기다리고 있어요."));
    label();

    function retry() {
      clearTimeout(active.deadline);
      const socket = active.socket;
      active.socket = null;
      socket?.close();
      if (!active.transmission) {
        disconnect(t("Cannot reach the studio.", "스튜디오에 연결할 수 없어요."));
        return;
      }
      // Once the studio has identified its sender, rejoin only that
      // transmission. A new owner must get a new explicit viewer gesture.
      active.received = false;
      visible(false);
      tell(t("Reconnecting to the same feed…", "같은 영상에 다시 연결하고 있어요."));
      label();
      active.retry = setTimeout(open, active.delay);
      active.delay = Math.min(active.delay * 2, promptTimeout);
    }

    function open() {
      if (active !== view) return;
      const url = new URL("/studio/watch", location.origin);
      url.protocol = location.protocol === "https:" ? "wss:" : "ws:";
      url.searchParams.set("ch", channel);
      url.searchParams.set("follow", active.transmission || "current");
      try {
        active.socket = new WebSocket(url);
      } catch {
        retry();
        return;
      }
      const stream = active.socket;
      const current = () => view === active && stream === active.socket;
      function arm() {
        clearTimeout(active.deadline);
        active.deadline = setTimeout(() => { if (current()) retry(); }, promptTimeout);
      }
      arm();
      let introduced = false;
      stream.onmessage = async event => {
        if (!current()) return;
        try {
          if (!introduced) {
            const { transmission } = JSON.parse(event.data);
            if (!transmission || typeof transmission !== "string"
                || (active.transmission && active.transmission !== transmission)) throw new Error("Wrong feed");
            active.transmission = transmission;
            introduced = true;
            return;
          }
          const picture = await createImageBitmap(event.data);
          try {
            if (!current() || stream.readyState !== WebSocket.OPEN) return;
            if (screen.width !== picture.width && picture.width * 9 === picture.height * 16
                && picture.width <= 1920) {
              screen.width = picture.width;
              screen.height = picture.height;
            }
            screen.getContext("2d").drawImage(picture, 0, 0, screen.width, screen.height);
            if (!active.received) {
              visible(true);
              screen.setAttribute("aria-label", t("Local studio feed", "이 기기의 방송국 영상"));
              active.received = true;
              active.delay = 250;
              tell("");
              label();
            }
            arm();
            stream.send("shown");
          } finally {
            picture.close();
          }
        } catch {
          if (current()) disconnect(t("Cannot decode this picture.", "화면을 해독할 수 없어요."));
        }
      };
      stream.onclose = event => {
        if (!current()) return;
        if (event.code === 1006 || event.code === 1011) retry();
        else if (event.code === 4102) disconnect(t("No video on this channel.", "이 채널에서 송출 중인 영상이 없어요."));
        else if (event.code === 1000) disconnect(t("Video ended.", "영상 송출이 끝났어요."));
        else disconnect(t("Video disconnected.", "영상 연결이 종료됐어요."));
      };
    }
    open();
  }

  expand.onclick = () => {
    const active = view;
    fullscreenTarget()?.requestFullscreen().catch(() => {
      if (active === view) tell(t("Full screen unavailable.", "전체 화면으로 전환할 수 없어요."));
    });
  };
  automatic.onclick = () => view?.kind === "auto" ? disconnect() : follow();
  toggle.onclick = () => view?.kind === "feed" ? disconnect() : connect();
  const replay = $("replay");
  if (replay) new MutationObserver(stageChanged).observe(replay, { attributes: true, attributeFilter: ["hidden"] });
  new MutationObserver(stageChanged).observe(broadcast, { attributes: true, subtree: true, attributeFilter: ["hidden", "src"] });
  for (const name of ["loadeddata", "emptied", "playing", "ended", "error"]) video.addEventListener(name, stageChanged);
  for (const name of ["load", "error"]) image.addEventListener(name, stageChanged);
  window.addEventListener("pagehide", () => disconnect());
  window.RadioStudioWatch = {
    observe(data, requestedAt) {
      packet = data && Number.isFinite(requestedAt) ? { data: { ...data, station }, requestedAt } : null;
      showProgramme();
    },
    configure(id, name, studio) {
      if (id !== channel || (!studio && view?.kind === "feed")) disconnect();
      channel = id;
      station = name;
      local = studio === true;
      tools.hidden = !channel;
      link.hidden = !local;
      toggle.hidden = !local || !window.WebSocket || !window.createImageBitmap;
      if (local && id) link.href = "/studio?ch=" + encodeURIComponent(id);
      else link.removeAttribute("href");
      if (!channel) {
        packet = null;
        stageChanged();
        return;
      }
      if (packet) packet.data.station = station;
      stageChanged();
      if (first) {
        first = false;
        if (requested === "auto") void follow();
        else if (local && requested === "1") {
          if (!toggle.hidden) connect();
          else tell(t("This browser cannot view video.", "이 브라우저에서 영상 보기를 지원하지 않아요."));
        }
      }
    },
  };
})();
