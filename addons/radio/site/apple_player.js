/* Apple Music in this page: one MusicKit player, which sounds in one tab. */
(function () {
  "use strict";

  const STATE = { playing: 2, paused: 3, ended: 5, completed: 10 };
  // What MusicKit plays to a listener without a subscription, signed in or
  // not: the first 30 seconds.
  const PREVIEW = 1;
  const onlyPreview = new Error("Apple Music plays only a preview");

  // `page` is the receiver around this player. `isOffered()` says whether the
  // station has Apple Music, `isUnavailable(song)` whether it already refused
  // that song. `changed()` hears that this tab won or lost the player.
  // `refused(song, seq)` gives the song to another player when it can.
  function player({
    page, providers, embeds, listening, isOffered, isUnavailable, isRestoring, holdForReturn, changed, refused,
  }) {
    let instance = null;
    let setup = null;
    let checkedFor = null;
    let queueChange = null;
    let playing = false;
    // Another player took Apple's sound since this one last played.
    let displaced = false;
    // Each names the selection that it is true of.
    let owner = null;
    let startingFor = null;
    let endedFor = null;
    let failedFor = null;
    let stoppedFor = null;

    const isReady = () => Boolean(isOffered() && instance && instance.isAuthorized);
    const isPreferred = () => listening?.preferred === "auto" || listening?.preferred === "apple_music";
    const isStopped = () => stoppedFor === page.now().seq;

    const songs = window.RadioAppleMusic.songs({
      canPlay: isReady,
      storefrontId: () => instance?.storefrontId,
      channel() {
        const { channel, onAir } = page.now();
        return channel || onAir?.channel?.id;
      },
    });
    const tab = window.RadioAppleMusic.tab({
      passed() { if (!holdForReturn()) settleTab(); },
      lost: settleTab,
    });

    function showConnection() {
      const button = document.getElementById("apple-connect-btn");
      if (!button) return;
      button.hidden = !isOffered();
      const ready = isReady();
      const isKorean = listening?.isKorean
        || /^ko([_-]|$)/i.test(document.documentElement?.lang || window.navigator?.language || "");
      button.setAttribute("aria-pressed", String(ready));
      button.textContent = ready
        ? (isKorean ? "Apple Music 연결됨" : "Apple Music Connected")
        : (isKorean ? "Apple Music 연결" : "Connect Apple Music");
    }

    // The listener pressed something here. Take the player at the press: a
    // claim kept for the next song could rob a tab that was tuned after it.
    function claim(wanted = !listening || isPreferred() || isStopped()) {
      if (!page.now().tuned || !wanted) return;
      tab.claim();
      if (isReady()) tab.take();
    }

    function settleTab() {
      if (tab.isClaimed() && isReady()) tab.take();
      changed();
    }

    function setVolume(level) {
      if (!instance) return;
      try { instance.volume = level; } catch (_) {}
    }

    function stop() {
      owner = null;
      playing = false;
      if (queueChange) queueChange.abandoned = true;
      try { instance?.stop?.(); } catch (_) {}
    }

    // Say that the song stopped and offer the button that starts it again.
    function showStopped() {
      playing = false;
      stoppedFor = page.now().seq;
      page.askForPress();
      page.draw();
    }

    function settled() {
      if (startingFor === null) return;
      startingFor = null;
      page.draw();
    }

    function pausedByApple() {
      const byAnotherPlayer = displaced;
      displaced = false;
      // Without the lock two tabs would take the player from each other forever.
      if (byAnotherPlayer && tab.isHeld()) settleTab();
      else showStopped();
    }

    function stateChanged() {
      const { seq, source, onAir } = page.now();
      if (source !== "apple_music" || owner !== seq) return;
      const state = instance.playbackState;
      // Playing again makes this tab Apple's player again.
      if (state === STATE.playing) displaced = false;
      if (!playing) {
        // The listener resumed it from the keyboard or their headphones.
        if (state !== STATE.playing || !isStopped()) return;
        claim();
        playing = true;
        stoppedFor = null;
        page.pressed();
        page.draw();
        return;
      }
      const length = instance.currentPlaybackDuration;
      const live = onAir?.playing || onAir?.stage;
      const at = live ? page.songPosition(page.clock(live)) : NaN;
      if (state === STATE.completed || state === STATE.ended
          || (length > 0 && at >= length - 1.5 && instance.isPlaying === false)) {
        endedFor = seq;
        page.songEnded(seq);
        return;
      }
      if (state === STATE.paused) pausedByApple();
    }

    function broke() {
      const { seq, source } = page.now();
      if (source !== "apple_music" || owner !== seq || !playing) return;
      stop();
      if (!page.retry(seq)) showStopped();
    }

    async function setUp(signal) {
      const response = await fetch("/apple-token", { credentials: "same-origin", signal });
      if (!response.ok) throw new Error("Apple Music token unavailable");
      const data = await response.json();
      if (!data || typeof data.token !== "string") throw new Error("Invalid Apple Music token");
      const MusicKit = await providers.musicKit();
      if (signal.aborted) throw new Error("MusicKit setup expired");
      return MusicKit.configure({
        developerToken: data.token,
        app: { name: document.title || "MASC Radio", build: "1.0" },
      });
    }

    async function configure() {
      if (instance) return instance;
      if (setup) return setup;
      const limit = new AbortController();
      // Bound the shared setup itself. A late configure result must never
      // replace a newer instance or hold the Connect button indefinitely.
      setup = providers.ready(setUp(limit.signal)).then(ready => {
        instance = ready;
        try {
          instance.addEventListener("authorizationStatusDidChange", () => {
            showConnection();
            settleTab();
          });
          instance.addEventListener("primaryPlayerDidChange", () => { displaced = true; });
          instance.addEventListener("playbackStateDidChange", stateChanged);
          instance.addEventListener("mediaPlaybackError", broke);
        } catch (_) {}
        setVolume(page.level());
        showConnection();
        return instance;
      }).finally(() => {
        limit.abort();
        setup = null;
      });
      return setup;
    }

    // Apple's own card plays the song when MusicKit cannot. It cannot seek.
    function showCard(song) {
      settled();
      if (page.isSilent()) return;
      const starts = !isRestoring();
      embeds.showApple(
        "https://embed.music.apple.com/" + songs.storefront() + "/song/" + song + (starts ? "?autoplay=1" : ""),
        starts ? "" : "현재 곡의 재생 위치는 Apple Music 연결 후 맞출 수 있습니다.");
    }

    // Whether the listener or the station moved on while Apple was busy.
    function superseded({ seq, isCurrent }) {
      if (isCurrent() && owner === seq) {
        if (isReady()) return false;
        stop();
        window.RadioPlayer.reselect();
        return true;
      }
      // The same MusicKit instance may already be playing a newer song.
      if (owner === null || owner === seq) stop();
      // Muting stops this song and does not start another one.
      if (startingFor === seq) settled();
      return true;
    }

    // Serialize queue mutations, but don't let a pending play or seek hold up
    // the next song. Drop intermediate selections before changing queue.
    async function queue(song, request) {
      if (queueChange) {
        // A stopped, unresponsive SDK must not block the new song. Use its
        // embed until the pending queue mutation has actually settled.
        if (queueChange.abandoned) {
          if (!isRestoring()) throw new Error("MusicKit queue still busy");
          // An unseekable card cannot resume this song. Once the previous
          // queue mutation settles, retry the current selection just once.
          showCard(song);
          await queueChange.settled;
          const { returning, onAir } = page.now();
          if (owner === request.seq && request.isCurrent() && !returning && onAir) page.syncAgain();
          return false;
        }
        await providers.ready(queueChange.settled);
        if (superseded(request)) return false;
      }
      const change = Promise.resolve(instance.setQueue({ song }));
      const release = () => { queueChange = null; };
      queueChange = { settled: change.then(release, release), abandoned: false };
      await providers.ready(change);
      return !superseded(request);
    }

    async function start(song, request) {
      if (!await queue(song, request)) return;
      setVolume(page.level());
      displaced = false;
      const started = Promise.resolve(instance.play());
      try {
        await providers.ready(started);
      } catch (error) {
        // A timed-out SDK can still start after the video has resumed.
        // Leave a later Apple selection alone.
        started.then(() => { if (owner === null) stop(); }, () => {});
        throw error;
      }
      if (superseded(request)) return;
      if (instance.nowPlayingItem?.playbackType === PREVIEW) throw onlyPreview;
      const live = request.clock();
      if (!page.openedAt(Number(instance.currentPlaybackTime) || 0, live)) {
        const at = page.songPosition(live);
        if (at > 1 && typeof instance.seekToTime === "function") {
          await providers.ready(instance.seekToTime(Math.floor(at)));
          if (superseded(request)) return;
        }
      }
      // Another tab can pause this one while the song is still starting.
      if (instance.playbackState === STATE.paused) {
        settled();
        return pausedByApple();
      }
      page.songStarted();
      playing = true;
      failedFor = null;
      settled();
    }

    // Plays `song` for the selection `seq`. `clock()` is where the station is
    // in it now, `seconds` the length of Apple's own recording when known, and
    // `isCurrent()` whether that selection still wants it.
    async function play(song, request) {
      const { seq, clock, isCurrent, seconds } = request;
      if (!isCurrent()) return stop();
      page.openSongAt(0, clock());
      if (seconds > 0 && page.songPosition(clock()) >= seconds - 0.5) {
        endedFor = seq;
        return stop();
      }
      // A new tab may already have a MusicKit grant. Only the explicit
      // Connect action can request one from the listener.
      if (isOffered() && !instance) {
        try { await configure(); } catch (_) {}
        if (!isCurrent()) return;
      }
      playing = false;
      let failed = false;
      let preview = false;
      if (isReady() && !isUnavailable(song)) {
        const turn = tab.take();
        if (turn !== true) {
          const mine = await turn;
          if (!isCurrent()) return;
          if (!mine) {
            // Automatic selection may have another player for this song.
            if (listening?.connected && listening.preferred !== "apple_music") return settleTab();
            stop();
            return showStopped();
          }
        }
        owner = seq;
        startingFor = seq;
        page.draw();
        try {
          return await start(song, request);
        } catch (error) {
          if (superseded(request)) return;
          if (displaced && tab.isHeld()) {
            settled();
            return pausedByApple();
          }
          // A reopened browser plays nothing until the listener presses something.
          if (error?.errorCode === "USER_INTERACTION_REQUIRED") {
            settled();
            return showStopped();
          }
          preview = error === onlyPreview;
          if (preview) listening?.previewed("apple_music");
        }
        failed = isReady();
        stop();
        const { segment, onAir } = page.now();
        const seg = onAir?.playing;
        if (!preview && !request.retried && seg?.id === segment && isReady()) {
          const other = await songs.find(seg, song);
          if (other && other !== song && isCurrent()) {
            return play(other, { ...request, seconds: songs.secondsOf(seg.id) ?? seconds, retried: true });
          }
        }
        // Authorization does not guarantee playback for this recording.
        if (refused(song, seq) || !isCurrent()) return;
      }
      if (failed) failedFor = seq;
      if (owner !== null) stop();
      showCard(song);
    }

    return {
      songs, play, stop, claim, configure, setVolume, showConnection, isReady, isPreferred, isStopped,
      release: tab.release,
      isElsewhere: tab.isElsewhere,
      isPlaying: () => playing,
      isIdle: () => owner === null,
      isStarting: () => startingFor === page.now().seq,
      owns: seq => owner === seq,
      // Apple Music is here, and nobody has yet asked it for the listener's grant.
      isUnasked: () => isOffered() && !instance,
      mayCheck: segment => isOffered() && !instance && Boolean(setup || checkedFor !== segment),
      check(segment) {
        checkedFor = segment;
        return configure();
      },
      offered(country) {
        songs.setCountry(country);
        showConnection();
        if (isOffered() && !instance && !setup) {
          configure().then(() => { if (isReady()) settleTab(); }).catch(() => {});
        }
      },
      position: () => playing && endedFor !== page.now().seq ? instance.currentPlaybackTime : NaN,
      isStalled() {
        const { seq } = page.now();
        if (endedFor === seq) return false;
        if (failedFor === seq) return true;
        return Boolean(setup) || (owner !== null && (!playing || instance?.isPlaying === false));
      },
      forgetEnding() {
        endedFor = null;
        failedFor = null;
      },
    };
  }

  window.RadioApplePlayer = { player };
})();
