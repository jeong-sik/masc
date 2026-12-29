import { playbackStats, receive, returnPath } from "./fragments.mjs";

// Each start owns a new player and abort signal. Late events and play()
// rejections from a previous selection must never stop its replacement.
export function returnFeed(t) {
  const $ = id => document.getElementById(id);
  const panel = $("return-feed");
  const playback = $("return-playback");
  const state = $("return-state");
  const volume = $("return-volume");
  const stop = $("return-stop");
  const buttons = { tv: $("return-tv"), radio: $("return-radio") };
  let base = null;
  let session = null;

  function reset(message = "") {
    const prior = session;
    session = null;
    if (prior) {
      clearTimeout(prior.deadline);
      prior.controller.abort();
      prior.media.pause();
      prior.media.removeAttribute("src");
      prior.media.load();
      prior.media.remove();
      buttons[prior.name].setAttribute("aria-pressed", "false");
    }
    playback.hidden = true;
    stop.disabled = true;
    state.textContent = message;
    state.toggleAttribute("data-error", Boolean(message));
    $("return-buffer").textContent = "";
    $("return-quality").hidden = true;
    $("return-count").textContent = "";
  }

  function start(name) {
    if (!base) return;
    if (session?.name === name) return reset();
    reset();
    const media = document.createElement(name === "tv" ? "video" : "audio");
    const controller = new AbortController();
    const current = { media, name, controller };
    session = current;
    const { signal } = controller;
    const fail = () => {
      if (session === current) reset(t("Playback stopped. Retry or open the playlist in an HLS player.",
        "수신을 멈췄어요. 다시 시도하거나 아래 링크를 HLS 플레이어로 여세요."));
    };
    function deadline() {
      clearTimeout(current.deadline);
      current.deadline = setTimeout(fail, 12000);
    }
    media.playsInline = true;
    media.disableRemotePlayback = true;
    media.disablePictureInPicture = true;
    media.volume = Number(volume.value) / 100;
    media.setAttribute("aria-label", buttons[name].textContent);
    playback.prepend(media);
    playback.hidden = false;
    stop.disabled = false;
    buttons[name].setAttribute("aria-pressed", "true");
    function display() {
      const { seconds, frames } = playbackStats(media);
      $("return-buffer").textContent = seconds.toFixed(1) + t(" s", "초");
      $("return-quality").hidden = !frames;
      if (frames) $("return-count").textContent = frames.dropped.toLocaleString() + " / " + frames.total.toLocaleString();
    }
    function waiting() {
      state.textContent = t("Buffering…", "수신 중…");
      display();
    }
    waiting();
    deadline();
    let previous;
    media.addEventListener("error", fail, { signal });
    media.addEventListener("ended", fail, { signal });
    media.addEventListener("waiting", waiting, { signal });
    media.addEventListener("timeupdate", () => {
      const now = media.currentTime;
      if (!media.paused && !media.seeking && now > previous) {
        deadline();
        display();
        const status = name === "tv" ? t("Playing TV", "영상 수신본 재생 중") : t("Playing radio", "라디오 수신본 재생 중");
        if (state.textContent !== status) state.textContent = status;
      }
      previous = now;
    }, { signal });
    // Call play in the operator's click, before any asynchronous reads.
    receive(media, base, name, signal).catch(fail);
    media.play().catch(fail);
  }

  for (const [name, button] of Object.entries(buttons)) button.onclick = () => start(name);
  volume.oninput = () => {
    if (session) session.media.volume = Number(volume.value) / 100;
  };
  stop.onclick = () => {
    const name = session?.name;
    reset();
    if (name) buttons[name].focus();
  };
  return links => {
    const path = returnPath(links);
    if (path === base) return;
    const focused = panel.contains(document.activeElement);
    reset();
    base = path;
    panel.hidden = !base;
    if (focused) (base ? buttons.tv : $("toggle").disabled ? $("channel") : $("toggle")).focus();
  };
}
