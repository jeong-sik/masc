/* Spotify: the desktop app on the station's own machine, or a player that
 * stands in this page. */
(function () {
  "use strict";

  const TRACK_RE = /^[A-Za-z0-9]{22}$/;
  const TRACK_URI = "spotify:track:";
  // A listener who is not signed in to Spotify hears this much of a song.
  const PREVIEW_SECONDS = 30;
  const replyLost = Symbol("Soloist response lost");

  function trackId(raw) {
    if (typeof raw !== "string") return null;
    const text = raw.trim();
    const id = text.startsWith(TRACK_URI) ? text.slice(TRACK_URI.length) : text;
    return TRACK_RE.test(id) ? id : null;
  }

  const isPreview = (state, clock) => state.duration > 0 && state.duration <= PREVIEW_SECONDS * 1000
    && clock.end > PREVIEW_SECONDS;

  // `now()` answers the listener's channel, the segment on air, and whether
  // music is silent. `desktopAllowed()` says whether this page may ask the
  // station's machine to play. `changed()` draws the song's card again.
  function player({ hold, providers, desktopAllowed, now, changed }) {
    // The mini player can take the stage to its own window.
    const stage = document.getElementById("spotify-stage");
    const mount = document.getElementById("spotify-player");
    const syncButton = document.getElementById("spotify-sync-btn");
    let playing = false;
    // The song waits in this page for the listener to press play.
    let manual = false;
    let request = null;
    let desktop = null;
    let endedSegment = null;
    // The card can be unmounted on mute or cache entry. Keep the last
    // confirmed exit across those changes for this document's lifetime.
    let lastExit = null;
    let commands = Promise.resolve();

    // Stop and sync mutate the same desktop player. Serialize the requests,
    // including explicit controls, so a delayed stop cannot undo a later tune.
    function send(path, payload, stillWanted = () => true) {
      commands = commands.then(async () => {
        if (!stillWanted()) return;
        const abort = new AbortController();
        try {
          return await providers.ready(fetch(path, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            credentials: "same-origin",
            signal: abort.signal,
            body: JSON.stringify(payload),
          }).then(response => response.ok ? response.json() : false));
        } catch (_) {
          abort.abort();
          // The device may have started before the reply was lost.
          return replyLost;
        }
      });
      return commands;
    }

    function setDesktop(owner) {
      desktop = owner;
      if (syncButton) syncButton.hidden = !owner;
      if (stage) stage.inert = Boolean(owner);
    }

    function hasExited(key, uri) {
      return lastExit?.channel === now().channel && lastExit.key === key && lastExit.uri === uri;
    }

    function releaseDesktopCard() {
      playing = false;
      setDesktop(null);
      const { silent, segment } = now();
      if (silent) stop();
      else endedSegment = segment;
    }

    function syncDesktop(owner, force) {
      const { channel, uri, key, clock, current } = owner;
      owner.pending += 1;
      return send("/spotify/sync", { uri, key, force }, () => {
        // A queued click may outlive both the selected recording and the channel.
        if (owner !== desktop || !current() || !desktopAllowed()
            || now().channel !== channel || clock.position() >= clock.end) return false;
        owner.sent = true;
        return true;
      }).then(result => {
        if (owner === desktop && current()) {
          const synced = result?.synced === true && result.uri === uri;
          if (result === replyLost || synced) {
            const uncertain = result === replyLost;
            if (uncertain !== owner.uncertain) {
              owner.uncertain = uncertain;
              changed();
            }
          }
          // Keep responsibility for stopping this device at the next handoff.
          // A later refusal does not settle a previous ambiguous launch.
          if (owner.uncertain) {
            // An old poll can still report the previous child's exit after a
            // replacement was requested. It says nothing about this launch.
            playing = false;
            owner.attempt = null;
            owner.checkStart = false;
            return false;
          }
          if (hasExited(key, uri)) {
            if (synced) lastExit = null;
            else if (owner.pending === 1) {
              // A rejected user retry must leave the previous controls usable.
              releaseDesktopCard();
              changed();
              return result;
            }
          }
          if (synced || !owner.attempt) {
            playing = synced;
            owner.attempt = synced && result.mode === "native" && typeof result.attempt_id === "string"
              ? result.attempt_id : null;
          }
          owner.checkStart = Boolean(owner.attempt);
        }
        return result === replyLost ? false : result;
      }).finally(() => { owner.pending -= 1; });
    }

    // The station says which launch of its app has ended, and `key` names the
    // recording now on air.
    function observeExit(attempt, key) {
      const owner = desktop;
      if (!owner?.attempt || owner.pending || owner.attempt !== attempt
          || now().channel !== owner.channel || !owner.current()) return;
      if (key !== owner.key) return;
      // The managed child has already exited. Release the existing iframe.
      // Do not send a late stop or start the recording over on refocus.
      lastExit = { channel: owner.channel, key, uri: owner.uri };
      releaseDesktopCard();
    }

    function setManual(value) {
      if (manual === value) return;
      manual = value;
      changed();
    }

    function clearFrame() {
      const cleared = request;
      hold.releaseFrom(cleared);
      request = null;
      playing = false;
      if (cleared) {
        window.clearTimeout(cleared.silence);
        cleared.cancel?.();
        cleared.card?.pause();
        cleared.card?.remove();
      }
      if (mount) mount.textContent = "";
      if (endedSegment !== null || manual) {
        endedSegment = null;
        manual = false;
        changed();
      }
    }

    function stop() {
      const owner = desktop;
      setDesktop(null);
      clearFrame();
      if (stage) stage.hidden = true;
      if (owner?.sent) send("/spotify/stop", owner.channel ? { channel: owner.channel } : {});
    }

    function show() {
      if (stage) stage.hidden = false;
    }

    // A card that this page does not control. It plays only when the listener
    // presses play on it.
    function mountPage(id) {
      if (!mount) return;
      mount.textContent = "";
      mount.appendChild(window.RadioEmbeds.spotifyPage(id, "generator"));
      setManual(!desktop);
    }

    function observeFrame(own, uri, data, started) {
      if (!own.current()) {
        if (own === request) playing = false;
        if (started || data?.isPaused === false) own.card.pause();
        return;
      }
      if (data?.playingURI !== uri) return;
      if (!own.preview && isPreview(data, own.clock)) {
        own.preview = true;
        if (own.previewed()) return;
      }
      const finished = Number.isFinite(data.duration) && data.duration > 0
        && Number.isFinite(data.position) && data.position >= data.duration;
      const sounding = started || (!finished && data.isPaused === false && !data.isBuffering);
      if (sounding || finished) hold.release();
      else if (playing && (data.isPaused || data.isBuffering)) hold.take(own, Boolean(data.isBuffering));
      else hold.observe(own, data);
      playing = sounding;
      if (!sounding) return;
      if (own.rejoins) {
        own.rejoins = false;
        own.card.seek(Math.floor(own.clock.position()));
      }
      own.sounded = true;
      window.clearTimeout(own.silence);
      setManual(false);
    }

    // "ready" has no track identifier. Give each selection its own card,
    // including when a different song takes over while one still loads.
    function connect(own) {
      return providers.ready(new Promise(resolve => {
        own.cancel = resolve;
        own.card = window.RadioEmbeds.spotifyCard(mount, own.id, (type, state) => {
          if (type === "ready") resolve();
          else if (type === "playback_started" || type === "playback_update") {
            observeFrame(own, TRACK_URI + own.id, state, type === "playback_started");
          }
        });
      }));
    }

    // Another window reloads the card that moves there. One that the listener
    // paused opens again without playing, and joins the station on their press.
    async function reopen() {
      const own = request;
      if (!own?.card) return;
      own.cancel();
      own.card.remove();
      own.rejoins = true;
      try {
        await connect(own);
      } catch (_) {
        if (own !== request) return;
        clearFrame();
        mountPage(own.id);
      }
    }

    async function playOnDesktop(id, uri, { clock, current, key, restart, retry }) {
      if (!restart && hasExited(key, uri)) {
        const { silent, segment } = now();
        if (silent) return stop();
        if (endedSegment === segment) return;
        stop();
        show();
        mountPage(id);
        endedSegment = segment;
        changed();
        return;
      }
      clearFrame();
      show();
      const owner = {
        channel: now().channel, uri, key, clock, current, pending: 0, attempt: null, checkStart: false,
        sent: Boolean(desktop?.sent), uncertain: Boolean(desktop?.uncertain),
      };
      setDesktop(owner);
      mountPage(id);
      const result = await syncDesktop(owner, false);
      if (result === false && !owner.uncertain && desktop === owner && current()) retry();
    }

    async function playInPage(id, { clock, current, retry, previewed }) {
      if (desktop) stop();
      else clearFrame();
      show();
      // A delayed card can outlive the cut seen on a newer poll. Updating
      // the clock never replays an active player.
      const own = {
        id,
        current: () => request === own && current(),
        observe: clock.observe,
        clock, previewed,
      };
      request = own;
      playing = false;
      try {
        await connect(own);
      } catch (_) {
        if (own !== request) return;
        if (!current()) return stop();
        clearFrame();
        if (!retry()) mountPage(id);
        return;
      }
      if (own !== request) return;
      if (!current()) return stop();
      const offset = Math.floor(clock.position());
      if (offset > 0) own.card.seek(offset);
      own.card.play();
      // A browser can refuse to start sound that nobody pressed for.
      own.silence = window.setTimeout(() => {
        if (own === request && !own.preview) setManual(true);
      }, providers.readyMs);
    }

    // Plays one track until its `clock` ends. `current` says whether it is
    // still the one to play, `key` names it for the station's machine,
    // `restart` plays a recording again that the machine's app has ended.
    // `retry` tries the song's next player and answers whether there was one,
    // and `previewed` does so because Spotify plays only a preview.
    function play(id, options) {
      if (!options.current()) return stop();
      const uri = TRACK_URI + id;
      return options.onDesktop
        ? playOnDesktop(id, uri, { ...options, key: options.key || uri })
        : playInPage(id, options);
    }

    return {
      play, stop, reopen, observeExit,
      isPlaying: () => playing,
      isManual: () => manual,
      // Stays true when the recording ends before its slot does.
      hasSounded: () => Boolean(request?.sounded),
      onDesktop: () => desktop !== null,
      isVisible: () => (stage?.ownerDocument || document).visibilityState !== "hidden",
      isUncertain: () => Boolean(desktop?.uncertain),
      // A machine that may be playing keeps its recording while it is on air.
      keepsDesktop: () => Boolean(desktop?.uncertain) && now().channel === desktop.channel && desktop.current(),
      isStalled: () => Boolean(request || desktop) && !playing && !desktop?.pending && !desktop?.uncertain,
      hasEnded: segment => endedSegment !== null && endedSegment === segment,
      hasExited: (key, id) => hasExited(key, TRACK_URI + id),
      forgetExit() { lastExit = null; },
      observe(part) {
        request?.observe(part);
        // The song's next player can become ready after the preview began or ended.
        if (request?.preview && request.current() && !hold.isHeld()) request.previewed();
      },
      takeStartCheck() {
        if (!desktop?.checkStart || desktop.pending || !desktop.current()) return false;
        desktop.checkStart = false;
        return true;
      },
      syncAgain(channel) {
        if (!desktop || (channel && channel !== desktop.channel)) return Promise.resolve(false);
        return syncDesktop(desktop, true);
      },
    };
  }

  window.RadioSpotify = { trackId, player };
})();
