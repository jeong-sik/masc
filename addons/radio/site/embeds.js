/* The players of other services that stand in this page as frames: a
 * SoundCloud widget, Spotify's card, and Apple's own page when MusicKit
 * cannot play. */
(function () {
  "use strict";

  const SOUNDCLOUD_HOSTS = ["soundcloud.com", "www.soundcloud.com"];
  const SPOTIFY = "https://open.spotify.com";

  // The address of one track's page, or null.
  function soundCloudPage(raw) {
    if (typeof raw !== "string") return null;
    try {
      const url = new URL(raw);
      if (url.protocol !== "https:" || !SOUNDCLOUD_HOSTS.includes(url.hostname.toLowerCase())) return null;
      const parts = url.pathname.split("/").filter(Boolean);
      return parts.length === 2 ? `https://soundcloud.com/${parts[0]}/${parts[1]}` : null;
    } catch (_) {
      return null;
    }
  }

  // The listener's own pause on a frame. Only a frame that actually played
  // this selection can hold it. Neither a cold widget nor a pending desktop
  // sync owns a pause.
  function widgetHold() {
    let held = null;
    let awaitingPause = false;

    function take(owner, buffering = false) {
      // A hidden tab can deliver its first pause after it becomes visible.
      // A later play or buffer followed by a pause is a new listener choice.
      held = { owner, buffering, awaitingOffer: awaitingPause };
      awaitingPause = false;
    }

    return {
      take,
      release() { held = null; },
      releaseFrom(owner) {
        if (held?.owner === owner) held = null;
      },
      isHeld: () => held !== null,
      isPaused: () => held !== null && !held.buffering,
      // What the frame that is held reports next.
      observe(owner, { isPaused, isBuffering }) {
        if (held?.owner !== owner) return;
        if (isBuffering) held.buffering = true;
        // A pause after the initial buffering event supersedes a
        // queued rejoin. Repeated buffering alone leaves it intact.
        else if (held.buffering && isPaused) take(owner);
      },
      tabReturned() {
        awaitingPause = !held;
        if (held) held.awaitingOffer = true;
      },
      forgetReturn() { awaitingPause = false; },
      // A relay or a pending check cannot establish whether a speech
      // alternative exists. Only a fresh origin poll can settle a return.
      // Answers whether the held frame is let go to join the station again.
      settleReturn(onAir, seg) {
        awaitingPause = false;
        if (!held?.awaitingOffer) return false;
        held.awaitingOffer = Boolean(onAir.continuity || seg?.station_fallback_pending || seg?.station_music_pending);
        if (held.awaitingOffer || Object.hasOwn(seg || {}, "station_fallback")) return false;
        held = null;
        return true;
      },
    };
  }

  function frame(height, allow, src) {
    const iframe = document.createElement("iframe");
    iframe.className = "embed-iframe";
    iframe.height = height;
    iframe.allow = allow;
    iframe.src = src;
    return iframe;
  }

  function spotifyPage(id, source) {
    const iframe = frame("152", "autoplay; clipboard-write; encrypted-media; fullscreen; picture-in-picture",
      `${SPOTIFY}/embed/track/${id}?utm_source=${source}`);
    iframe.title = "Spotify";
    return iframe;
  }

  // Spotify's card takes commands as messages and reports what it plays the
  // same way. Spotify's own script for this evaluates strings as code, which
  // the station's page refuses, so the page speaks to the card itself.
  // `heard(type, state)` gets each report. The first one is "ready".
  function spotifyCard(mount, id, heard) {
    const iframe = spotifyPage(id, "iframe-api");
    const tell = message => iframe.contentWindow?.postMessage(message, SPOTIFY);
    // The card answers the window that it stands in, which can be the mini player.
    const home = mount.ownerDocument?.defaultView || window;
    function listen(event) {
      if (event.source !== iframe.contentWindow || event.origin !== SPOTIFY) return;
      const type = event.data?.type;
      if (type === "ready") tell({ command: "load_complete_ack" });
      heard(type, event.data?.payload);
    }
    home.addEventListener("message", listen);
    mount.appendChild(iframe);
    return {
      seek(seconds) { tell({ command: "seek", timestamp: seconds }); },
      play() { tell({ command: "play" }); },
      pause() { tell({ command: "pause" }); },
      remove() {
        home.removeEventListener("message", listen);
        iframe.remove();
      },
    };
  }

  function embeds({ stage, hold, providers }) {
    let widget = null;
    let timeline = null;
    let playing = false;

    function show(iframe) {
      stage.appendChild(iframe);
      stage.hidden = false;
    }

    function stop() {
      playing = false;
      timeline = null;
      if (widget) {
        const stopped = widget;
        hold.releaseFrom(stopped);
        widget = null;
        try { stopped.pause(); } catch (_) {}
        const events = window.SC.Widget.Events;
        for (const name of [events.READY, events.PLAY_PROGRESS, events.PAUSE, events.FINISH, events.ERROR]) {
          try { stopped.unbind(name); } catch (_) {}
        }
      }
      if (stage) {
        stage.textContent = "";
        stage.hidden = true;
      }
    }

    // `current` says whether this track is still the one to play. `level` is
    // the fader of the music, 0 while it is silent.
    async function playSoundCloud(page, { clock, current, level }) {
      timeline = clock;
      if (!current()) return;
      // Install the message listener before a cached iframe can emit READY.
      const Widget = await providers.soundCloud().catch(() => null);
      if (!current() || (!Widget && level() === 0)) return;
      const iframe = frame("166", "autoplay",
        `https://w.soundcloud.com/player/?url=${encodeURIComponent(page)}&auto_play=false&visual=false`);
      show(iframe);
      // Keep the native controls usable even if the Widget API is unavailable.
      if (!Widget) return;
      try {
        const own = Widget(iframe);
        widget = own;
        const { READY, PLAY_PROGRESS, PAUSE, FINISH, ERROR } = Widget.Events;
        const owns = () => own === widget && current();
        let started = false;
        own.bind(PLAY_PROGRESS, () => {
          if (own !== widget) return;
          if (!current()) {
            stop();
            return;
          }
          hold.release();
          playing = true;
        });
        for (const event of [PAUSE, FINISH, ERROR]) {
          own.bind(event, () => {
            if (own !== widget) return;
            if (event !== PAUSE) hold.release();
            else if (playing && owns()) hold.take(own);
            playing = false;
          });
        }
        own.bind(READY, () => {
          if (started || !owns()) return;
          started = true;
          try {
            own.setVolume(Math.round(level() * 100));
            own.seekTo(Math.floor(clock.position() * 1000));
            own.play();
          } catch (_) {}
        });
      } catch (_) {
        if (level() === 0) stop();
      }
    }

    // `note` stands above the frame.
    function showApple(src, note = "") {
      if (!stage) return;
      stage.textContent = note;
      const iframe = frame("175", "autoplay *; encrypted-media *; fullscreen *; clipboard-write", src);
      iframe.sandbox = "allow-forms allow-popups allow-same-origin allow-scripts allow-top-navigation-by-user-activation";
      show(iframe);
    }

    return {
      playSoundCloud, showApple, stop,
      isPlaying: () => playing,
      hasWidget: () => widget !== null,
      isShown: () => Boolean(stage && !stage.hidden),
      isStalled: () => !playing && Boolean(widget || stage?.hidden),
      observe(part) { timeline?.observe(part); },
      setVolume(level) {
        try { widget?.setVolume(Math.round(level * 100)); } catch (_) {}
      },
    };
  }

  window.RadioEmbeds = { soundCloudPage, widgetHold, spotifyPage, spotifyCard, embeds };
})();
