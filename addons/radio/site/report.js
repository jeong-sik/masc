/* A listener opens exactly one reviewed cut in the visible YouTube player.
   The station clock and the listener's choice to tune in keep running. */
(function () {
  "use strict";

  function valid(cue) {
    return cue && typeof cue.credit === "string" && typeof cue.segment_id === "string"
      && typeof cue.video_id === "string" && /^[a-zA-Z0-9_-]{11}$/.test(cue.video_id)
      && [cue.start_ms, cue.end_ms, cue.duration_ms].every(Number.isSafeInteger)
      && cue.start_ms >= 0 && cue.start_ms < cue.end_ms && cue.end_ms <= cue.duration_ms
      && cue.end_ms - cue.start_ms < cue.duration_ms;
  }

  function same(a, b) {
    return valid(b) && ["segment_id", "video_id", "credit", "published_on", "start_ms", "end_ms", "duration_ms"]
      .every(key => a[key] === b[key]);
  }

  function time(ms) {
    const sec = Math.floor(ms / 1000);
    const fraction = String(ms % 1000).padStart(3, "0").replace(/0+$/, "");
    return Math.floor(sec / 60) + ":" + String(sec % 60).padStart(2, "0") + (fraction ? "." + fraction : "");
  }

  function create({ dialog, frame, heading, back, replay, message, load, readyMs, level, frameVisible, loaded, suspend, resume }) {
    let current = null;
    let lastPrepared = null;
    let channel;
    let ended = null;

    function discardReturn() {
      if (!ended) return;
      const run = ended;
      ended = null;
      try { run.player.destroy(); } catch (_) {}
      frame.replaceChildren();
    }

    // An iframe loses the listener's playback permission on reparenting.
    // Hand the stopped player to the live deck by changing only its slot.
    function takePlayer(videoId, snapshot) {
      if (!ended || !snapshot || ended.snapshot !== snapshot || document.hidden
          || ended.cue.video_id === videoId) return null;
      const mount = document.getElementById("yt-mount");
      if (!mount || mount.parentElement !== frame.parentElement) return null;
      const run = ended;
      ended = null;
      const next = frame.cloneNode(false);
      frame.before(next);
      mount.remove();
      frame.id = "yt-mount";
      frame.removeAttribute("slot");
      frame = next;
      run.snapshot = null;
      run.live = { player: run.player, videoId, played: false };
      return run.live;
    }

    function close({ rejoin = true, failed = false, finished = false } = {}) {
      discardReturn();
      const run = current;
      if (!run) return;
      current = null;
      clearTimeout(run.wait);
      cancelAnimationFrame(run.check);
      run.listeners?.abort();
      run.visibility?.disconnect();
      run.resize?.disconnect();
      if (finished && rejoin && !failed && run.started && !run.paused && !document.hidden
          && window.RadioPlayer?.isTuned?.()) {
        try { run.player.stopVideo(); ended = run; } catch (_) {}
      }
      if (!ended) {
        try { run.player?.destroy(); } catch (_) {}
        frame.replaceChildren();
      }
      if (dialog.open) dialog.close();
      if (failed) message.textContent = "영상 구간을 재생할 수 없습니다.";
      if (!run.opened || !rejoin) return;
      if (!ended) return resume();
      // Only the fresh return poll may spend the handoff. A missed read,
      // speech, or another playback service must release the stopped iframe.
      const release = () => { if (ended === run) discardReturn(); };
      try { Promise.resolve(resume()).then(release, release); }
      catch (_) { release(); }
    }

    function unavailable(run) {
      if (current === run) close({ failed: run.opened });
    }

    function waiting(run) {
      clearTimeout(run.wait);
      const fraction = loaded(run.player);
      run.wait = setTimeout(() => {
        if (current !== run) return;
        if (run.opened && run.ready && loaded(run.player) > fraction) waiting(run);
        else unavailable(run);
      }, readyMs);
    }

    function inView() {
      return !document.hidden && frameVisible(frame.getBoundingClientRect());
    }

    function observe(run) {
      const check = () => { if (current === run && !inView()) close(); };
      run.listeners = new AbortController();
      const options = { passive: true, signal: run.listeners.signal };
      for (const target of [window, window.visualViewport]) {
        target?.addEventListener("resize", check, options);
        target?.addEventListener("scroll", check, options);
      }
      run.visibility = new IntersectionObserver(check, { threshold: [0, 0.5, 1] });
      run.visibility.observe(frame);
      if (window.ResizeObserver) {
        run.resize = new ResizeObserver(check);
        run.resize.observe(frame);
      }
    }

    // Seeking in the native controls can clear YouTube's endSeconds.
    // Never follow a suggested video or carry playback beyond the selection.
    function watch(run) {
      if (current !== run) return;
      const p = run.player;
      const cut = run.cue;
      try {
        const id = p.getVideoData()?.video_id;
        // Keep the same seconds passed to loadVideoById. Multiplying
        // 32.001 by 1000 again can put it strictly before its own cue.
        const at = p.getCurrentTime();
        const duration = p.getDuration() * 1000;
        if (id && id !== cut.video_id) return close();
        // A publisher can trim a video without changing its ID. Verify the
        // player clock in the same milliseconds as the reviewed recording.
        if (Math.round(duration) !== cut.duration_ms) return unavailable(run);
        if (at >= cut.end_ms / 1000) return close({ finished: true });
        if (!Number.isFinite(at) || at < cut.start_ms / 1000) return unavailable(run);
        // PLAYING, BUFFERING and UNSTARTED can alternate without advancing.
        // Only actual progress or a listener pause extends the stall window.
        const fraction = loaded(p);
        if (at > run.position || run.paused || fraction > run.loaded) run.advancedAt = performance.now();
        run.position = at;
        run.loaded = fraction;
        if (performance.now() - run.advancedAt >= readyMs) return unavailable(run);
        run.check = requestAnimationFrame(() => watch(run));
      } catch (_) { unavailable(run); }
    }

    function play(run) {
      if (current !== run || !run.opened || !run.ready) return;
      if (!inView()) return unavailable(run);
      const { cue, player } = run;
      try {
        replay.hidden = true;
        const volume = level();
        if (!volume) player.mute();
        else player.setVolume(Math.round(volume * 100));
        waiting(run);
        player.loadVideoById({
          videoId: cue.video_id, startSeconds: cue.start_ms / 1000, endSeconds: cue.end_ms / 1000,
        });
      } catch (_) { unavailable(run); }
    }

    // YouTube's error and autoplay notifications carry no load identity.
    // After reuse, trust only state confirmed by this song. A genuine stall
    // still reaches the live player's existing startup or buffering timer.
    function observeSong(live, states, event) {
      const p = live.player;
      let id, state;
      try {
        id = p.getVideoData()?.video_id;
        state = p.getPlayerState();
      } catch (_) { return; }
      if (id !== live.videoId) {
        if (state === states.PLAYING) {
          try { p.stopVideo(); } catch (_) {}
          if (live.played) live.check?.(true);
        }
        return;
      }
      if (event && event.data !== state) return;
      if (!event) {
        // Preserve the warning even during a buffer. Its matching pause or
        // end can arrive later, and only the deck knows the current load.
        live.check?.(false, state);
        if (state !== states.UNSTARTED && state !== states.BUFFERING) return;
      }
      if (state === states.ENDED) {
        if (!live.played) return;
        live.played = false;
      }
      if (state === states.PLAYING) live.played = true;
      live.notify?.({ target: p, data: state });
    }

    // The frame is empty until the listener opens the verified selection.
    // A ready frame lets browsers associate playback with the button press.
    async function prepare(cue) {
      discardReturn();
      const run = { cue, opened: false, ready: false };
      current = run;
      lastPrepared = cue.segment_id;
      try {
        frame.replaceChildren(document.createElement("div"));
        const api = await load();
        if (current !== run) return;
        waiting(run);
        run.player = new api.Player(frame.firstChild, {
          width: "100%", height: "100%",
          playerVars: { playsinline: 1, controls: 1, origin: location.origin, rel: 0 },
          events: {
            onReady({ target }) {
              if (current !== run) return;
              clearTimeout(run.wait);
              run.ready = true;
              run.player = target;
              play(run);
            },
            onStateChange(event) {
              if (run.live) return observeSong(run.live, api.PlayerState, event);
              const { data } = event;
              if (ended === run && data === api.PlayerState.PLAYING) return discardReturn();
              if (current !== run || !run.opened) return;
              const state = api.PlayerState;
              if (data === state.ENDED) return close({ finished: true });
              run.paused = data === state.PAUSED;
              if (run.paused && !run.started) {
                clearTimeout(run.wait);
                run.wait = null;
              }
              if ((data === state.BUFFERING || data === state.UNSTARTED) && !run.started && run.wait === null) {
                waiting(run);
              }
              if (data === state.PLAYING) {
                if (!inView()) return close();
                clearTimeout(run.wait);
                replay.hidden = true;
                if (!run.started) {
                  run.started = true;
                  run.advancedAt = performance.now();
                  run.position = cue.start_ms / 1000;
                  run.loaded = loaded(run.player);
                  watch(run);
                }
              }
            },
            onError: () => run.live ? observeSong(run.live, api.PlayerState) : unavailable(run),
            onAutoplayBlocked() {
              if (run.live) return observeSong(run.live, api.PlayerState);
              if (current !== run || !run.opened) return;
              clearTimeout(run.wait);
              replay.hidden = false;
              replay.focus();
            },
          },
        });
      } catch (_) { unavailable(run); }
    }

    function open(cue) {
      if (current?.opened || !valid(cue) || document.hidden) return;
      if (!current || !same(current.cue, cue)) {
        close();
        prepare(cue);
      }
      const run = current;
      if (!run) return;
      run.opened = true;
      replay.hidden = true;
      message.textContent = "";
      heading.textContent = cue.credit + " · " + cue.published_on + " · " + time(cue.start_ms) + "–" + time(cue.end_ms);
      try {
        suspend();
        dialog.showModal();
        if (!inView()) return unavailable(run);
        observe(run);
        play(run);
      } catch (_) { unavailable(run); }
    }

    replay.addEventListener("click", () => { if (current) play(current); });
    back.addEventListener("click", () => close());
    dialog.addEventListener("cancel", event => { event.preventDefault(); close(); });
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) {
        close();
        lastPrepared = null;
      }
    });
    window.addEventListener("pagehide", () => close({ rejoin: false }));
    return {
      open, close, takePlayer, discardReturn, active: () => Boolean(current?.opened),
      label: cue => valid(cue) ? cue.credit + " · " + time(cue.start_ms) + "–" + time(cue.end_ms) + " 보기" : "",
      update(cue, snapshot) {
        const previous = channel;
        channel = snapshot?.channel?.id;
        if (previous !== channel) {
          close({ rejoin: false });
          lastPrepared = null;
        }
        if (ended) {
          if (snapshot?.state === "live" && snapshot.playing?.kind === "track" && same(ended.cue, cue)) {
            ended.snapshot = snapshot;
          } else discardReturn();
        }
        if (current && !same(current.cue, cue)) close();
        if (valid(cue) && cue.current && !document.hidden && !window.RadioListening?.prefersStation
            && !current && lastPrepared !== cue.segment_id) prepare(cue);
      },
    };
  }

  window.RadioReport = { create };
})();
