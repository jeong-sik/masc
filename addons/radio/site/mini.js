/* The receiver made small. Its video docks to a corner when the page scrolls
 * it away. The stage can also move to a picture-in-picture window, where
 * Spotify's card goes too and plays while other windows cover the page, become a
 * drawn card where the browser floats only a video, or open in a popup. This
 * file shows what the player says is on. It chooses and starts no song. */
(function () {
  "use strict";

  const REFRESH_MS = 250;
  const SOURCES = {
    youtube: "YouTube", spotify: "Spotify", apple_music: "Apple Music", soundcloud: "SoundCloud",
    voice: "Voice", station: "Station", local: "Local", vault: "Vault",
  };
  const COLORS = {
    back: "#0b0f17", rule: "#263042", quiet: "#1f2937", dim: "#98a2b3", text: "#eceff4", time: "#cbd5e1",
    green: "#4ec07a", amber: "#e2a84b", red: "#e04f4f",
  };
  const MONO = "ui-monospace, SFMono-Regular, Menlo, monospace";
  const SANS = "-apple-system, BlinkMacSystemFont, sans-serif";

  function minutes(seconds) {
    const whole = Math.max(0, Math.floor(seconds));
    return `${Math.floor(whole / 60)}:${String(whole % 60).padStart(2, "0")}`;
  }

  const timeText = song => `${minutes(song.position)} / ${song.length > 0 ? minutes(song.length) : "--:--"}`;
  const played = song => song.length > 0 ? Math.max(0, Math.min(1, song.position / song.length)) : 0;

  function wrapLines(pen, text, maxWidth, maxLines) {
    const raw = String(text || "").trim();
    if (!raw) return [""];
    const measure = s => pen.measureText(s).width;
    const lines = [];
    let current = "";
    const splitWord = word => {
      for (const ch of word) {
        const next = current + ch;
        if (current && measure(next) > maxWidth) {
          lines.push(current);
          current = ch;
          if (lines.length >= maxLines) return;
        } else {
          current = next;
        }
      }
    };
    for (const word of raw.split(/\s+/)) {
      if (lines.length >= maxLines) break;
      const candidate = current ? `${current} ${word}` : word;
      if (measure(candidate) <= maxWidth) {
        current = candidate;
        continue;
      }
      if (current) {
        lines.push(current);
        current = "";
        if (lines.length >= maxLines) break;
      }
      if (measure(word) > maxWidth) splitWord(word);
      else current = word;
    }
    if (lines.length < maxLines && current) lines.push(current);
    return lines.slice(0, maxLines);
  }

  /* `now()` tells what is on: tuned, muted, silent, level, source, segmentId,
   * channelId and onAir. `position(part)` is how far that part has played.
   * `songCard` is Spotify's stage. `moved(win)` hears that the stages are in
   * another window, and `leave()` that a popup takes over from this page. */
  window.RadioMini = function ({
    booth, slot, dockBar, stage, stageDoc, songCard, now, position, toggleTune, toggleMute, viewChanged, moved, leave,
  }) {
    const listening = window.RadioListening;
    const say = (english, korean) => listening?.isKorean ? korean : english;

    // The picture-in-picture window and the parts in it that change.
    let floating = null;
    // Where Spotify's stage stands in the page while that window has it.
    let cardHome = null;
    // The drawn card: a video that plays a canvas.
    let canvas = null;
    let video = null;
    let stream = null;
    let cardTimer = null;
    let cardShown = false;

    let isPopup = false;
    let dismissedFor = null;
    let slotVisible = 1;

    const isFloating = () => Boolean(floating && !floating.window.closed);
    const isCardOpen = () => cardShown || Boolean(video
      && (document.pictureInPictureElement === video || video.webkitPresentationMode === "picture-in-picture"));
    const isOpen = () => isFloating() || isCardOpen();

    function trackLabel() {
      const part = now().onAir?.playing;
      if (part?.title) return part.title;
      return [part?.track?.artist, part?.track?.title].filter(Boolean).join(" – ") || document.title || "Live Radio";
    }

    function currentSong() {
      const { tuned, source, channelId, onAir } = now();
      const part = onAir?.playing || onAir?.stage || null;
      const channel = onAir?.channel;
      const track = part?.track;
      return {
        channel: channel?.name || channel?.id || channelId || "MASC Radio",
        title: track?.title || part?.title || trackLabel(),
        by: track?.artist || part?.speaker || channel?.show || "",
        position: part ? Math.max(0, position(part)) : 0,
        length: [part?.duration, track?.seconds].find(s => Number.isFinite(s) && s > 0) ?? 0,
        badge: !tuned ? "STANDBY" : SOURCES[source] ? `LIVE · ${SOURCES[source]}` : "LIVE",
      };
    }

    // Lock-screen and headphone controls.
    function updateMediaSession(song) {
      // A replay owns the lock screen and headset keys until it ends.
      if (window.RadioReplay?.session?.active) return;
      const session = window.navigator?.mediaSession;
      if (!session) return;
      const press = whenTuned => () => { if (now().tuned === whenTuned) toggleTune(); };
      try {
        if (typeof window.MediaMetadata === "function") {
          session.metadata = new window.MediaMetadata({
            title: song.title, artist: song.by || song.channel, album: song.channel,
          });
        }
        session.playbackState = now().tuned ? "playing" : "paused";
        session.setActionHandler?.("play", press(false));
        session.setActionHandler?.("pause", press(true));
      } catch (_) {}
    }

    function drawBars(pen, x, y, width, height, count, gap) {
      const { tuned, silent, level } = now();
      const active = tuned && !silent;
      const measured = level > 0.01;
      const barWidth = (width - gap * (count + 1)) / count;
      const seconds = performance.now() / 1000;
      for (let i = 0; i < count; i += 1) {
        // An embedded player gives no level. Its bars only move.
        const swing = measured ? level : 0.44 * (0.42 + 0.58 * Math.abs(Math.sin(seconds * 3.8 + i * 0.55)));
        const barHeight = Math.round(Math.max(0.08, Math.min(1, active ? swing : 0)) * height);
        pen.fillStyle = !active ? COLORS.quiet : i >= count - 4 ? COLORS.red : i >= count - 9 ? COLORS.amber : COLORS.green;
        pen.fillRect(x + gap + i * (barWidth + gap), y + height - barHeight, Math.max(2, barWidth), barHeight);
      }
    }

    function drawProgress(pen, song, x, y, width, height) {
      pen.fillStyle = COLORS.rule;
      pen.fillRect(x, y, width, height);
      pen.fillStyle = COLORS.amber;
      pen.fillRect(x, y, Math.round(width * played(song)), height);
    }

    function clear(pen, width, height) {
      pen.clearRect(0, 0, width, height);
      pen.fillStyle = COLORS.back;
      pen.fillRect(0, 0, width, height);
    }

    function write(pen, text, x, y, color, font) {
      pen.fillStyle = color;
      pen.font = font;
      pen.fillText(text, x, y);
    }

    function drawFloatingMeter(meter) {
      // The video itself fills the window while it shows.
      meter.hidden = now().source === "youtube" && Boolean(stage && !stage.hidden);
      const pen = meter.hidden ? null : meter.getContext?.("2d");
      if (!pen) return;
      const { width, height } = meter;
      const song = currentSong();
      clear(pen, width, height);
      drawBars(pen, 0, 6, width, height - 30, 24, 3);
      drawProgress(pen, song, 8, height - 18, width - 16, 4);
      write(pen, timeText(song), 8, height - 3, COLORS.dim, `10px ${MONO}`);
    }

    function drawCard() {
      const pen = canvas?.getContext("2d");
      if (!pen) return;
      const { width, height } = canvas;
      const { tuned } = now();
      const song = currentSong();
      clear(pen, width, height);
      pen.fillStyle = tuned ? COLORS.red : "#2a303d";
      pen.fillRect(0, 0, width, 6);
      pen.fillStyle = tuned ? "rgba(224, 79, 79, 0.25)" : "rgba(152, 162, 179, 0.16)";
      pen.fillRect(28, 28, 210, 30);
      write(pen, song.badge, 40, 48, tuned ? "#ff9a9a" : COLORS.dim, `bold 14px ${MONO}`);
      write(pen, song.channel, 28, 92, COLORS.amber, `600 18px ${SANS}`);
      // The width of a line depends on the font that draws it.
      pen.font = `700 30px ${SANS}`;
      const lines = wrapLines(pen, song.title, width - 56, 2);
      lines.forEach((line, i) => write(pen, line, 28, 134 + i * 38, COLORS.text, `700 30px ${SANS}`));
      write(pen, song.by, 28, 138 + lines.length * 38, COLORS.dim, `500 20px ${SANS}`);
      drawBars(pen, 28, 238, width - 56, 56, 28, 4);
      drawProgress(pen, song, 28, 310, width - 56, 8);
      write(pen, timeText(song), 28, 342, COLORS.time, `16px ${MONO}`);
      updateMediaSession(song);
    }

    function syncButton() {
      document.getElementById("mini-player-btn")?.setAttribute?.("aria-pressed", String(isOpen()));
    }

    function setCardShown(shown) {
      if (cardTimer !== null) window.clearInterval(cardTimer);
      cardTimer = shown ? window.setInterval(drawCard, REFRESH_MS) : null;
      cardShown = shown;
      syncButton();
    }

    function canShowCard() {
      if (typeof document.createElement !== "function") return false;
      const surface = canvas || document.createElement("canvas");
      const player = video || document.createElement("video");
      return typeof surface?.getContext === "function" && typeof surface.captureStream === "function"
        && (typeof player?.requestPictureInPicture === "function"
          || Boolean(player?.webkitSupportsPresentationMode?.("picture-in-picture")));
    }

    function prepareCard() {
      if (!canvas) {
        canvas = document.createElement("canvas");
        canvas.width = 640;
        canvas.height = 360;
      }
      if (!video) {
        video = document.createElement("video");
        video.className = "pip-proxy-video";
        video.muted = true;
        video.playsInline = true;
        video.setAttribute("playsinline", "");
        video.width = 320;
        video.height = 180;
        document.body?.appendChild?.(video);
        video.addEventListener("leavepictureinpicture", () => setCardShown(false));
        video.addEventListener("webkitpresentationmodechanged",
          () => setCardShown(video.webkitPresentationMode === "picture-in-picture"));
      }
      drawCard();
      if (!stream) {
        stream = canvas.captureStream(15);
        video.srcObject = stream;
      }
    }

    // Safari opens the card only from a video that already plays.
    function prime() {
      if (window.documentPictureInPicture?.requestWindow || !canShowCard()) return false;
      prepareCard();
      try { video.play()?.catch?.(() => {}); } catch (_) {}
      return true;
    }

    function closeCard() {
      try {
        if (video && document.pictureInPictureElement === video) document.exitPictureInPicture()?.catch?.(() => {});
        else if (video?.webkitPresentationMode === "picture-in-picture") video.webkitSetPresentationMode("inline");
      } catch (_) {}
      setCardShown(false);
    }

    function sync() {
      if (isFloating()) {
        const { tuned, muted } = now();
        floating.badge.textContent = currentSong().badge;
        floating.badge.className = tuned ? "pip-badge" : "pip-badge is-standby";
        floating.title.textContent = trackLabel();
        floating.status.textContent = document.getElementById("listening-status")?.textContent || (tuned ? "LIVE" : "");
        floating.tune.textContent = tuned ? say("Stop", "정지") : say("Tune In", "듣기");
        floating.mute.textContent = muted ? say("Unmute", "음소거 해제") : say("Mute", "음소거");
        drawFloatingMeter(floating.meter);
      }
      if (isCardOpen()) drawCard();
    }

    function setDocked(docked) {
      booth?.classList?.toggle("is-docked", docked);
      slot?.classList?.toggle("has-docked", docked);
      if (dockBar) dockBar.hidden = !docked;
    }

    function syncDock() {
      if (!booth) return;
      const { tuned, source, segmentId } = now();
      const docked = Boolean(tuned && source === "youtube" && !floating && !isPopup
        && dismissedFor !== segmentId && slotVisible < 0.5);
      setDocked(docked);
      const title = docked && stageDoc().getElementById?.("dock-title");
      if (title) title.textContent = trackLabel();
      sync();
    }

    function returnToPage() {
      if (!floating) return;
      window.clearInterval(floating.timer);
      floating = null;
      if (booth && slot && booth.parentElement !== slot) slot.appendChild(booth);
      cardHome?.parent.insertBefore(songCard, cardHome.next);
      cardHome = null;
      syncDock();
      syncButton();
      moved(window);
    }

    function showIn(win) {
      const doc = win.document;
      const css = doc.createElement("link");
      css.rel = "stylesheet";
      css.href = new URL("/dial.css", window.location?.origin || "http://127.0.0.1").href;
      doc.head.appendChild(css);
      doc.body.className = "pip-body";
      setDocked(false);

      const add = (parent, tag, className) => {
        const el = doc.createElement(tag);
        el.className = className;
        parent?.appendChild(el);
        return el;
      };
      const shell = add(null, "div", "pip-shell");
      const head = add(shell, "div", "pip-head");
      const badge = add(head, "span", "pip-badge");
      const title = add(head, "p", "pip-title");
      const status = add(head, "p", "pip-status");
      shell.appendChild(booth);
      if (songCard) {
        cardHome = { parent: songCard.parentElement, next: songCard.nextElementSibling };
        shell.appendChild(songCard);
      }
      const meter = add(shell, "canvas", "pip-vu");
      meter.width = 320;
      meter.height = 72;
      const actions = add(shell, "div", "pip-actions");
      const button = pressed => {
        const el = add(actions, "button", "btn-secondary");
        el.type = "button";
        el.addEventListener("click", pressed);
        return el;
      };
      const tune = button(() => { toggleTune(); sync(); });
      const mute = button(() => { toggleMute(); sync(); });
      button(() => {
        returnToPage();
        try { win.close(); } catch (_) {}
      }).textContent = say("Return to tab", "탭으로 돌아가기");
      doc.body.appendChild(shell);

      floating = { window: win, badge, title, status, meter, tune, mute, timer: null };
      sync();
      floating.timer = window.setInterval(sync, REFRESH_MS);
      doc.addEventListener("visibilitychange", viewChanged);
      win.addEventListener("resize", viewChanged);
      win.addEventListener("scroll", viewChanged, { passive: true });
      win.addEventListener("pagehide", returnToPage, { once: true });
      syncButton();
      moved(win);
    }

    async function openCard() {
      try {
        prepareCard();
        if (video.paused !== false) {
          try { await video.play(); } catch (_) {}
        }
        if (typeof video.requestPictureInPicture === "function") await video.requestPictureInPicture();
        else video.webkitSetPresentationMode("picture-in-picture");
        setCardShown(true);
        return true;
      } catch (_) {
        setCardShown(false);
        return false;
      }
    }

    // Opens the smallest view that this browser has. A second press closes the card.
    async function open(channel) {
      if (isFloating()) {
        try { floating.window.focus(); } catch (_) {}
        return { mode: "pip", active: true, stoppedOpener: false };
      }
      if (booth && typeof window.documentPictureInPicture?.requestWindow === "function") {
        const win = await window.documentPictureInPicture.requestWindow({ width: 360, height: 380 }).catch(() => null);
        if (win) {
          showIn(win);
          return { mode: "pip", active: true, stoppedOpener: false };
        }
      }
      if (canShowCard()) {
        if (isCardOpen()) {
          closeCard();
          return { mode: "video-pip", active: false, stoppedOpener: false };
        }
        if (await openCard()) return { mode: "video-pip", active: true, stoppedOpener: false };
      }
      const ch = encodeURIComponent(channel || now().channelId || "main");
      if (window.open?.(`/?mini=1&ch=${ch}`, "masc-radio-mini", "popup=yes,width=380,height=420")) {
        leave();
        return { mode: "popup", stoppedOpener: true };
      }
      return { mode: "blocked", stoppedOpener: false };
    }

    return {
      open, prime, isOpen, sync, syncDock,
      isDocked: () => Boolean(booth?.classList?.contains("is-docked")),
      undock() {
        dismissedFor = now().segmentId;
        syncDock();
      },
      setPopup(on) {
        isPopup = Boolean(on);
        syncDock();
      },
      setSlotVisible(ratio) {
        slotVisible = ratio;
        syncDock();
      },
    };
  };
})();
