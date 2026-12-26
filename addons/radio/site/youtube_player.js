/* A song on YouTube. The video follows the station's clock, and a listener's
 * pause, a stalled buffer and a refused video are told apart here. */
(function () {
  "use strict";

  const UNSTARTED_VIDEO_MS = 3000;

  function loadedFraction(player) {
    try {
      const fraction = player.getVideoLoadedFraction?.();
      if (Number.isFinite(fraction) && fraction >= 0 && fraction <= 1) return fraction;
    } catch (_) {}
    return 0;
  }

  function isWaiting(state) {
    const states = window.YT.PlayerState;
    return state === states.BUFFERING || state === states.UNSTARTED;
  }

  function hasAdvanced({ player, loaded, at }) {
    if (loadedFraction(player) > loaded) return true;
    if (at === null) return false;
    try {
      const position = player.getCurrentTime();
      return Number.isFinite(position) && position !== at;
    } catch (_) { return false; }
  }

  // `page` is the receiver around this player and `view` the stage that shows
  // the video. YouTube requires that the listener can see it.
  function player({ page, view, providers, listening, mixer }) {
    let loadSeq = null;
    let loadKey = null;
    let videoId = null;
    let clock = null;
    let playing = false;
    let loading = false;
    let waitingForView = false;
    // The next PLAYING may move the listener to where the station is.
    let joining = false;
    let lastSeek = null;
    // The deadline by which the video has to make progress.
    let watch = null;
    // The pause that belongs to one selection, and how far it had loaded.
    let pause = null;
    let playedSeq = null;
    let returnSeq = null;
    let bufferedSeq = null;
    // One retry for each song on each channel.
    let retry = null;

    const frame = window.RadioYouTubeFrame.frame({
      view, providers,
      on: {
        ready() {
          // The replacement is itself the song's one playback retry.
          if (!retry?.replace) retry = null;
          applyVolume();
        },
        state: stateChanged,
        blocked,
        failed(event, loaded) {
          if ((loaded && loadSeq !== page.now().seq) || isOtherVideo(event?.target)) return false;
          clearWatch();
          playing = false;
          if (loaded) failed(loadSeq, event?.data);
          return true;
        },
      },
    });

    const isSelected = () => page.now().source === "youtube";
    const isPaused = () => pause?.seq === page.now().seq;

    function isOtherVideo(target) {
      if (!videoId) return false;
      try {
        const video = target?.getVideoData?.()?.video_id;
        return Boolean(video && video !== videoId);
      } catch (_) { return false; }
    }

    function ownRetry() {
      const { channel, segment } = page.now();
      return retry && retry.channel === channel && retry.id === segment ? retry : null;
    }

    function setRetry(fields) {
      const { channel, segment } = page.now();
      retry = { channel, id: segment, ...fields };
      return retry;
    }

    function applyVolume() {
      const target = frame.player();
      if (!target) return;
      try {
        target.setVolume?.(Math.round(page.fader() * 100));
        if (page.isSilent()) target.mute?.();
        else target.unMute?.();
      } catch (_) {}
    }

    function stop() {
      clearWatch();
      waitingForView = false;
      clock = null;
      joining = false;
      lastSeek = null;
      videoId = null;
      loadKey = null;
      playing = false;
      try { frame.player()?.stopVideo?.(); } catch (_) {}
      if (view.stage) view.stage.hidden = true;
      view.dock();
    }

    function discard() {
      playing = false;
      loadSeq = null;
      frame.discard();
    }

    function waitForView() {
      stop();
      waitingForView = true;
      if (view.stage) view.stage.hidden = false;
      page.draw();
    }

    function observe(part, restoring) {
      if (!isSelected() || waitingForView) return;
      observeStartup(frame.player());
      // A delayed poll of this song cannot extend its scheduled cut.
      const previous = !restoring && Number.isFinite(part.ends_at) ? clock : null;
      clock = page.clock(part, previous);
      if (restoring) {
        joining = true;
        catchUp();
        checkBuffer();
      }
    }

    // Every PLAYING, including the end of a buffered seek, must still have
    // airtime. Only startup and a fresh return may move the listener.
    function catchUp() {
      const { seq, returning } = page.now();
      const target = frame.player();
      if (!clock || !playing || !target || loadSeq !== seq || !isSelected()) return;
      if (clock.position() >= clock.end) {
        // A song that is allowed its ending can still buffer on the way there.
        if (!page.isHandingOver()) page.endSlot();
        return;
      }
      if (!joining) return;
      joining = false;
      try {
        const position = target.getCurrentTime?.();
        if (Number.isFinite(position) && page.openedAt(position, clock)) return;
        if (returning || document.visibilityState === "hidden") return;
        const at = page.songPosition(clock);
        if (!Number.isFinite(position) || at - position <= 1) return;
        // The provider can still report the old position for a seek just
        // issued by PLAYING. Use the same one-second tolerance as the deck.
        const now = performance.now();
        if (lastSeek && Math.abs(lastSeek.at - at) <= 1 && now - lastSeek.when <= 1000) return;
        lastSeek = { at, when: now, pending: true };
        target.seekTo(at, true);
      } catch (_) {
        lastSeek = null;
        playing = false;
        page.askForPress();
      }
    }

    // Whether this press starts the video over in a new deck.
    function acceptPress() {
      // Keep the old deck until the returning tab confirms this pause.
      // A newer PAUSED or PLAYING supersedes the click on either control.
      if (page.now().returning && isPaused() && page.isAsking()) {
        if (!page.isSilent()) pause.retryOnReturn = true;
        return false;
      }
      if (!isAwaitingPress()) return false;
      retry = null;
      loadKey = null;
      return true;
    }

    const isAwaitingPress = () => Boolean(isSelected() && page.isAsking() && ownRetry()?.replace);

    function canRecover(mySeq) {
      const { seq, tuned } = page.now();
      if (mySeq !== seq || !tuned || !isSelected() || !clock) return false;
      if (clock.position() < clock.end) return true;
      // A late player error cannot cancel a pause on this video.
      if (isPaused() && page.isExpired()) return false;
      page.endSlot();
      return false;
    }

    function retryAtLiveTime({ replace, refresh }) {
      setRetry({ replace });
      if (replace) loadKey = null;
      page.dropSong();
      // The next observation may be a different song or a presenter.
      // Ask now instead of leaving a dead frame until the periodic poll.
      if (refresh && !page.now().returning && document.visibilityState !== "hidden") page.askStation();
    }

    function failed(mySeq, errorCode) {
      // A provider error can invalidate a recording even when the listener muted it.
      if (!canRecover(mySeq) || !page.now().segment || keepPause()) return;
      const { segment, onAir, returning, route } = page.now();
      const retried = ownRetry();
      const slot = listening?.slot(onAir);
      // If playback never began, Automatic can take the next usable route
      // immediately. Keep the live-position retry for a song already heard.
      const retryOriginal = errorCode === 5 && !retried && !page.isSilent() && slot?.id === segment
        && (Object.hasOwn(slot, "station_fallback") || slot.station_fallback_pending);
      const defer = retryOriginal && playedSeq !== mySeq && !returning
        && document.visibilityState !== "hidden" && listening.canSwitchAutomatically?.(clock.end - clock.position());
      if (defer) setRetry({ replace: true, deferred: route });
      const refused = errorCode === 100 || errorCode === 101 || errorCode === 150;
      if ((!retryOriginal || defer) && page.retry(mySeq, null, refused)) return;
      if (!listening && page.isFallback() && (errorCode === 101 || errorCode === 150 || retried)) {
        page.useOriginal(mySeq);
        return;
      }
      if (!page.isSilent() && !retried) {
        // An HTML5 failure can leave the iframe unusable even before the
        // first PLAYING. BUFFERING may have reverted to UNSTARTED and its
        // timer may have expired. Keep the same one-retry budget per song.
        const replace = errorCode === 5 && (playedSeq === mySeq || bufferedSeq === mySeq);
        retryAtLiveTime({ replace, refresh: errorCode === 5 });
      } else {
        page.askForPress();
      }
    }

    const pausedBeforePlayback = () => isPaused() && (pause.phase === "starting" || pause.phase === "loading");

    function keepPause(interruptedSeek = false) {
      if (!isPaused()) return false;
      if (pausedBeforePlayback() || interruptedSeek) page.askForPress();
      return true;
    }

    // Another player takes the song, or the listener is asked to press play.
    function giveUp(mySeq) {
      if (page.isSilent() || !page.retry(mySeq)) page.askForPress();
    }

    function blocked() {
      if (playing || !canRecover(loadSeq) || keepPause()) return;
      clearWatch();
      giveUp(loadSeq);
    }

    function clearWatch() {
      if (watch) window.clearTimeout(watch.timer);
      if (watch?.idle) window.clearTimeout(watch.idle.timer);
      watch = null;
    }

    // Count only uninterrupted UNSTARTED time. A zero-byte buffer can
    // return to UNSTARTED without moving the original eight-second deadline.
    function observeStartup(target, state) {
      const mine = watch;
      if (!mine?.idlePossible || mine.player !== target || mine.timer === null) return;
      if (loadedFraction(target) > 0 || (state !== undefined && !isWaiting(state))) {
        mine.idlePossible = false;
        return;
      }
      if (state === window.YT.PlayerState.BUFFERING) {
        if (mine.idle) window.clearTimeout(mine.idle.timer);
        mine.idle = null;
        return;
      }
      if (state === undefined || mine.idle || ownRetry()) return;
      const idle = {};
      mine.idle = idle;
      idle.timer = window.setTimeout(() => {
        if (mine === watch && mine.idle === idle && mine.idlePossible && mine.timer !== null) useIdleBackup(mine);
      }, UNSTARTED_VIDEO_MS);
    }

    // Nothing arrived for a video that should have started. A short station
    // feature may take its place while it loads.
    function useIdleBackup(mine) {
      const target = mine.player;
      // Keep any evidence of media progress, even when the backup is
      // muted. Otherwise only another empty buffer can renew this timer.
      let loaded;
      try { loaded = target.getVideoLoadedFraction(); } catch (_) { return; }
      if (loaded !== 0) {
        mine.idlePossible = false;
        return;
      }
      const { seq, tuned, returning, route } = page.now();
      if (mine.mySeq !== seq || target !== frame.player()
          || !tuned || !isSelected() || !clock || returning || isPaused()
          || playedSeq === seq || page.isAsking() || page.isSilent() || !view.isVisible()
          || ownRetry() || isOtherVideo(target)) return;
      const backup = listening?.idleVideoBackup?.(route, clock.end - clock.position());
      if (!backup || mixer?.gain(backup.bus) === 0) return;
      try {
        if (target.getPlayerState() !== window.YT.PlayerState.UNSTARTED
            || target.isMuted() || target.getVolume?.() === 0) return;
      } catch (_) { return; }
      const asked = setRetry({ replace: true, deferred: route, idleBackup: backup.key });
      if (!page.retry(mine.mySeq) && retry === asked) retry = null;
    }

    // The initial offset can appear before any media arrives. Only use the
    // playhead as a second progress signal after the first PLAYING.
    function watchBuffer(target, mySeq, phase = "rebuffering", warned = phase === "checking") {
      let at = null;
      if (phase === "rebuffering" || phase === "interrupted" || phase === "checking") {
        try { at = target.getCurrentTime(); } catch (_) { return; }
        if (!Number.isFinite(at)) return;
      }
      // Before loadVideoById the same iframe can still report the previous attempt.
      const loaded = phase === "starting" ? 0 : loadedFraction(target);
      const mine = { player: target, mySeq, phase, at, loaded, warned, idlePossible: phase === "starting" };
      watch = mine;
      mine.timer = window.setTimeout(() => {
        if (watch !== mine) return;
        mine.timer = null;
        checkBuffer();
      }, providers.readyMs);
    }

    function checkBuffer() {
      // Keep an expired observation until unmute or the first fresh snapshot.
      // A pause, stop or new song cancels it, even while deferred.
      if (!watch || watch.timer !== null || page.now().returning) return;
      const due = watch;
      const { player: target, mySeq, at } = due;
      if (at !== null && page.isSilent()) return;
      watch = null;
      if (target !== frame.player() || !canRecover(mySeq)) return;
      if (due.phase === "checking") {
        // The shared player can send an old error while a new song is fine.
        // Neither PLAYING nor ENDED on an error proves that audio advanced.
        try {
          const state = target.getPlayerState();
          if (state === window.YT.PlayerState.PAUSED || !view.isVisible()) return;
          const position = target.getCurrentTime();
          if (!Number.isFinite(position)) return;
          if (state === window.YT.PlayerState.ENDED) {
            // The last tick can land after the error. Compare it to the
            // recording's end, not the observation made before that tick.
            const duration = target.getDuration?.();
            if (duration > 0 && position >= duration) return;
          } else if (position !== at) {
            if (!isWaiting(state)) return;
            playing = false;
            return watchBuffer(target, mySeq, "rebuffering", due.warned);
          }
        } catch (_) { return; }
        playing = false;
      } else {
        if (playing) return;
        if (at !== null) {
          try {
            if (!isWaiting(target.getPlayerState())) return;
          } catch (_) { return; }
        }
        if (hasAdvanced(due)) {
          return watchBuffer(target, mySeq, at === null ? "loading" : "rebuffering", due.warned);
        }
      }
      // PAUSED then BUFFERING can be a seek. Offer a retry without switching players.
      if (keepPause(lastSeek?.pending)) return;
      // A transferred iframe cannot attribute a bare provider error. Once
      // playback stalls, retry at live time in the listener-approved frame.
      if (returnSeq === mySeq && playedSeq === mySeq && at !== null && !ownRetry()
          && !page.isSilent() && view.isVisible() && !isOtherVideo(target)) {
        return retryAtLiveTime({ replace: false, refresh: true });
      }
      giveUp(mySeq);
    }

    function pausedByListener() {
      const prior = isPaused() ? pause : null;
      const unheard = bufferedSeq === loadSeq && playedSeq !== loadSeq;
      pause = { seq: loadSeq, phase: watch?.phase ?? prior?.phase ?? (unheard ? "loading" : undefined) };
      if (prior?.retryOnReturn || (watch?.warned && pausedBeforePlayback())) page.askForPress();
      // Supersede a choice waiting for the first poll after focus.
      // The saved preference still applies to the next song.
      listening?.cancelPendingSelection?.();
    }

    // UNSTARTED and BUFFERING may alternate. State changes alone
    // neither cancel the watch nor buy the player a fresh interval.
    function watchState(target, state) {
      const states = window.YT.PlayerState;
      if (isWaiting(state)) {
        // An error can precede the actual stall by one clock update. Start
        // the buffering observation at the transition, once per interruption.
        const checking = watch?.phase === "checking";
        if (checking) clearWatch();
        if (!watch && (checking || playing || lastSeek)) {
          const idle = state === states.UNSTARTED && !lastSeek?.pending;
          watchBuffer(target, loadSeq, idle ? "interrupted" : "rebuffering", checking);
        }
        if (watch?.phase === "interrupted" && state === states.BUFFERING) watch.phase = "rebuffering";
        if (!watch && pausedBeforePlayback()) watchBuffer(target, loadSeq, "loading");
        if (watch?.phase === "starting") watch.phase = "loading";
      } else if (state === states.ENDED && watch?.warned && watch.at !== null) {
        // Keep the same deadline through BUFFERING → error → ENDED.
        watch.phase = "checking";
      } else if (state === states.PLAYING || state === states.PAUSED || state === states.ENDED) {
        clearWatch();
      }
    }

    function stateChanged(target, event) {
      const states = window.YT.PlayerState;
      const state = event.data;
      const isPlaying = state === states.PLAYING;
      const { seq, tuned } = page.now();
      if (target !== frame.player() || loadSeq !== seq || waitingForView) {
        if (isPlaying) {
          try { target.stopVideo(); } catch (_) {}
        }
        return;
      }
      if (isOtherVideo(event?.target)) return;
      observeStartup(target, state);
      const wanted = tuned && isSelected();
      // A confirmed resume supersedes the previous pause or prompt even
      // when the tab hid between pressing Play and this callback.
      if (isPlaying && wanted) {
        pause = null;
        page.pressed();
      }
      if (isPlaying && (!wanted || !view.isVisible())) {
        playing = false;
        try { target.stopVideo?.(); } catch (_) {}
        view.refresh();
        return;
      }
      // A block or timeout can retire the watch before a user pauses.
      const unheard = bufferedSeq === seq && playedSeq !== seq;
      // A pause during a source handoff wins over a later authorization.
      if (state === states.PAUSED && (unheard || isPaused() || lastSeek?.pending || watch
          || (playing && (document.visibilityState === "visible" || page.isChangingPlayer())))) pausedByListener();
      if (state === states.BUFFERING) bufferedSeq = loadSeq;
      const waiting = isWaiting(state);
      watchState(target, state);
      playing = isPlaying;
      if (loading !== waiting) {
        loading = waiting;
        page.draw();
      }
      if (lastSeek) {
        if (waiting) {
          // Some players acknowledge a seek before buffering it.
          if (performance.now() - lastSeek.when <= 1000) lastSeek.pending = true;
          return;
        }
        lastSeek.pending = false;
      }
      if (playing) {
        playedSeq = loadSeq;
        if (target.isMuted?.() && !page.isSilent()) page.offerSound();
        catchUp();
        if (target === frame.player() && loadSeq === page.now().seq) page.draw();
      } else if (state === states.ENDED && wanted) {
        page.trackEnded();
      }
    }

    // The report's player kept this song going and hands its frame back.
    function takeReturned(returned, mySeq, key) {
      const target = frame.takeOver(returned.player);
      returnSeq = mySeq;
      loadKey = key;
      loadSeq = mySeq;
      returned.notify = event => {
        // A retry can reuse this frame again. A delayed end from its
        // previous attempt must not clear the current startup watchdog.
        if (event.data === window.YT.PlayerState.ENDED && playedSeq !== loadSeq) return;
        stateChanged(target, event);
      };
      returned.check = (lost, state) => {
        const { seq } = page.now();
        if (target !== frame.player() || loadSeq !== seq || !canRecover(seq) || keepPause()) return;
        if (!lost && watch) watch.warned = true;
        if (playedSeq !== seq) return;
        if (lost) {
          clearWatch();
          playing = false;
          if (!ownRetry() && !page.isSilent() && view.isVisible()) {
            return retryAtLiveTime({ replace: true, refresh: true });
          }
          giveUp(seq);
        } else if (!watch || (state === window.YT.PlayerState.ENDED && watch.phase !== "checking")) {
          clearWatch();
          watchBuffer(target, seq, "checking");
        }
      };
      return target;
    }

    async function play(video, start, mySeq, win = view.window()) {
      const again = ownRetry();
      retry = again;
      clearWatch();
      if (!view.isVisible()) return waitForView();
      waitingForView = false;
      if (view.stage) view.stage.hidden = false;
      view.dock();
      const { channel, segment, onAir } = page.now();
      const key = JSON.stringify([channel, segment, video]);
      if (loadKey !== key) retireFrame();
      playing = false;
      loading = true;
      clock = start;
      joining = true;
      lastSeek = null;
      page.draw();
      // A returned frame is already ready. Claim it synchronously for this
      // exact song so a second sync cannot inherit an initialization promise.
      const returned = !frame.player() && !frame.isPending() && !again?.initializing
        && window.RadioReport?.session?.takePlayer?.(video, onAir);
      let target;
      if (returned) {
        target = takeReturned(returned, mySeq, key);
      } else {
        // A tab return can retire this caller while its replacement frame
        // initializes. The next poll must inherit the failure as well as success.
        const ready = again?.initializing || frame.open(win);
        if (again?.replace) again.initializing = ready;
        target = await ready;
        if (again?.replace) again.initializing = null;
      }
      const isCurrent = () => mySeq === page.now().seq && page.now().tuned;
      if (!isCurrent() || !isSelected() || !clock) return;
      if (!view.isVisible()) return view.refresh();
      if (clock.position() >= clock.end) return page.retireSlot();
      page.openSongAt(0, clock);
      applyVolume();
      videoId = video;
      playing = false;
      loadSeq = mySeq;
      loadKey = key;
      watchBuffer(target, mySeq, "starting");
      target.loadVideoById({ videoId: video, startSeconds: Math.floor(page.songPosition(clock)) });
      if (!isCurrent()) return;
      if (!page.isSilent()) target.unMute?.();
      try { target.playVideo?.(); } catch (_) {}
    }

    function retireFrame() {
      if (frame.player() && loadSeq !== null) discard();
    }

    // Moving the frame reloads it, at the place that this listener heard.
    function moveTo(win) {
      if (!videoId || !clock) return;
      const from = clock;
      const heard = Math.max(0, Math.floor(from.position()));
      const { seq } = page.now();
      if (frame.player()) {
        loadKey = null;
        discard();
      }
      play(videoId, { ...from, position: () => Math.max(heard, from.position()) }, seq, win)
        .catch(() => failed(seq));
    }

    return {
      play, stop, observe, failed, discard, moveTo, waitForView, applyVolume,
      acceptPress, isAwaitingPress, checkBuffer, ownRetry, isPaused,
      isPlaying: () => playing,
      isLoading: () => loading,
      isWaitingForView: () => waitingForView,
      video: () => videoId,
      clock: () => clock,
      position: () => playing ? frame.player().getCurrentTime() : NaN,
      // Set up the next song's frame while someone is speaking, so the song
      // waits only for its own media. A failure here leaves the usual start.
      prepare() {
        retireFrame();
        frame.open().catch(() => {});
      },
      // An unfinished frame must not win a race with the returning player.
      dropUnfinished() {
        if (loadSeq === null || !frame.player()) discard();
      },
      // The next start of this video needs a deck of its own.
      forgetLoad() { loadKey = null; },
      startOver() {
        pause = null;
        loadKey = null;
        retry = null;
        clearWatch();
      },
      // The pause itself, to tell whether it is still the same one later.
      currentPause: () => pause,
      forgetPause() { pause = null; },
      // Whether the listener pressed play while the tab was away.
      takePressOnReturn() {
        if (!isPaused() || !pause.retryOnReturn) return false;
        pause.retryOnReturn = false;
        return true;
      },
      keepRetry(kept) { retry = kept; },
      // Another recording took this song's place. Only the short feature that
      // stood in for a slow video leaves it a retry.
      replacedBy(feature) {
        if (retry?.deferred && !(feature && retry.idleBackup === feature)) retry = null;
      },
      // A route that was put off is the one that starts now, or it is over.
      settleDeferred(route) {
        if (!retry?.deferred) return;
        if (retry.deferred === route) delete retry.deferred;
        else retry = null;
      },
      isWatchDue: () => watch?.timer === null,
      isStalled() {
        const { seq } = page.now();
        const asking = page.isAsking();
        // Keep the replacement's first start and any explicit retry prompt.
        // Once it plays, ordinary tab recovery applies again.
        const starting = loadSeq === seq && playedSeq !== seq;
        if (ownRetry()?.replace && (starting || asking)) return false;
        // UNSTARTED after playback can be a stopped iframe. Recover at the
        // live position on return unless data arrived or buffering resumed.
        const idle = watch?.phase === "interrupted" && !hasAdvanced(watch);
        // A bare initial PAUSED can be an idle iframe. Once loading begins
        // keep its observation and any pause across a return.
        return !playing && (!watch || watch.phase === "starting" || idle)
          && (!isPaused() || (pause.phase === "starting" && !asking))
          && (!lastSeek?.pending || asking);
      },
    };
  }

  window.RadioYouTube = { loadedFraction, player };
})();
