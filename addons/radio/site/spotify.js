/* Spotify: the desktop app on the station's own machine, or a player that
 * stands in this page. */
(function () {
  "use strict";

  const TRACK_RE = /^[A-Za-z0-9]{22}$/;
  const TRACK_URI = "spotify:track:";
  const FRAME_HEIGHT = 152;
  const replyLost = Symbol("Soloist response lost");

  function trackId(raw) {
    if (typeof raw !== "string") return null;
    const text = raw.trim();
    const id = text.startsWith(TRACK_URI) ? text.slice(TRACK_URI.length) : text;
    return TRACK_RE.test(id) ? id : null;
  }

  function discard(ctrl) {
    try { ctrl?.pause(); } catch (_) {}
    try { ctrl?.destroy?.(); } catch (_) {}
  }

  // `now()` answers the listener's channel, the segment on air, and whether
  // music is silent. `desktopAllowed()` says whether this page may ask the
  // station's machine to play. `changed()` draws the song's card again.
  function player({ hold, providers, desktopAllowed, now, changed }) {
    const stage = document.getElementById("spotify-stage");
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
      cleared?.cancel?.();
      discard(cleared?.ctrl);
      const mount = document.getElementById("spotify-player");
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

    // Spotify's own page, which plays only when the listener presses play.
    function mountPage(id) {
      if (!stage) return;
      let mount = document.getElementById("spotify-player");
      if (!mount) {
        mount = document.createElement("div");
        mount.id = "spotify-player";
        stage.appendChild(mount);
      }
      mount.textContent = "";
      const iframe = document.createElement("iframe");
      iframe.className = "embed-iframe";
      iframe.height = String(FRAME_HEIGHT);
      iframe.title = "Spotify";
      iframe.allow = "autoplay; clipboard-write; encrypted-media; fullscreen; picture-in-picture";
      iframe.src = `https://open.spotify.com/embed/track/${id}?utm_source=generator`;
      mount.appendChild(iframe);
      setManual(!desktop);
    }

    function observeFrame(own, uri, data, started) {
      if (!own.current()) {
        if (own === request) playing = false;
        if (started || data?.isPaused === false) {
          try { own.ctrl.pause(); } catch (_) {}
        }
        return;
      }
      if (data?.playingURI !== uri) return;
      const finished = Number.isFinite(data.duration) && data.duration > 0
        && Number.isFinite(data.position) && data.position >= data.duration;
      const sounding = started || (!finished && data.isPaused === false && !data.isBuffering);
      if (sounding || finished) hold.release();
      else if (playing && (data.isPaused || data.isBuffering)) hold.take(own, Boolean(data.isBuffering));
      else hold.observe(own, data);
      playing = sounding;
    }

    // READY has no track identifier. Give each selection its own controller,
    // including when a different song takes over during initialization.
    function controller(api, own, uri) {
      const mount = document.getElementById("spotify-player");
      const target = document.createElement("div");
      mount.appendChild(target);
      return providers.ready(new Promise((resolve, reject) => {
        own.cancel = () => resolve(null);
        api.createController(target, { uri, width: "100%", height: FRAME_HEIGHT }, ctrl => {
          if (own !== request) {
            discard(ctrl);
            return;
          }
          own.ctrl = ctrl;
          try {
            ctrl.addListener("playback_started", ev => observeFrame(own, uri, ev?.data, true));
            ctrl.addListener("playback_update", ev => observeFrame(own, uri, ev?.data, false));
            ctrl.addListener("ready", () => resolve(ctrl));
          } catch (err) { reject(err); }
        });
      }));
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

    async function playInPage(id, uri, { clock, current, retry }) {
      if (desktop) stop();
      else clearFrame();
      show();
      // A delayed script, READY or policy event can outlive the cut seen
      // on a newer poll. Updating the clock never replays an active player.
      const own = {
        current: () => request === own && current(),
        observe: clock.observe,
      };
      request = own;
      try {
        playing = false;
        const api = await providers.spotify();
        if (own !== request) return;
        if (!current()) return stop();
        const ctrl = await controller(api, own, uri);
        if (own !== request) return;
        if (!current()) return stop();
        const offset = Math.floor(clock.position());
        if (offset > 0) ctrl.seek?.(offset);
        ctrl.play();
      } catch (err) {
        if (own !== request) return;
        if (!current()) return stop();
        clearFrame();
        // A policy failure concerns the controller. The chosen recording
        // is still available through Spotify's independent player.
        if (err !== providers.spotifyPolicyError && retry()) return;
        mountPage(id);
      }
    }

    // Plays one track until its `clock` ends. `current` says whether it is
    // still the one to play, `key` names it for the station's machine,
    // `restart` plays a recording again that the machine's app has ended, and
    // `retry` tries the song's next player and answers whether there was one.
    function play(id, options) {
      if (!options.current()) return stop();
      const uri = TRACK_URI + id;
      return options.onDesktop
        ? playOnDesktop(id, uri, { ...options, key: options.key || uri })
        : playInPage(id, uri, options);
    }

    return {
      play, stop, observeExit,
      isPlaying: () => playing,
      isManual: () => manual,
      onDesktop: () => desktop !== null,
      isUncertain: () => Boolean(desktop?.uncertain),
      // A machine that may be playing keeps its recording while it is on air.
      keepsDesktop: () => Boolean(desktop?.uncertain) && now().channel === desktop.channel && desktop.current(),
      isStalled: () => Boolean(request || desktop) && !playing && !desktop?.pending && !desktop?.uncertain,
      hasEnded: segment => endedSegment !== null && endedSegment === segment,
      hasExited: (key, id) => hasExited(key, TRACK_URI + id),
      forgetExit() { lastExit = null; },
      observe(part) { request?.observe(part); },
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
