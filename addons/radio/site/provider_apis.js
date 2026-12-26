/* The player scripts of YouTube, Spotify, Apple Music and SoundCloud. Each one
 * loads when something first asks for it, and later callers share that load. */
(function () {
  "use strict";

  const READY_MS = 8000;
  const SCRIPT_MS = 10000;

  async function within(ms, promise, late) {
    let timer;
    const timeout = new Promise((_, reject) => {
      timer = window.setTimeout(() => reject(new Error(late)), ms);
    });
    try {
      return await Promise.race([promise, timeout]);
    } finally {
      window.clearTimeout(timer);
    }
  }

  const ready = promise => within(READY_MS, promise, "Player startup timed out");

  // `start(resolve, reject)` adds the script and waits for that provider's own
  // signal. The next caller tries a load again that failed or took too long.
  function once(present, ms, start) {
    let loading = null;
    return () => {
      const api = present();
      if (api) return Promise.resolve(api);
      if (!loading) {
        loading = within(ms, new Promise(start), "Player script timed out").catch(err => {
          loading = null;
          throw err;
        });
      }
      return loading;
    };
  }

  function addScript(src, loaded, failed) {
    const tag = document.createElement("script");
    tag.src = src;
    tag.async = true;
    tag.onload = loaded;
    tag.onerror = failed;
    document.head.appendChild(tag);
  }

  const youTube = once(
    () => typeof window.YT?.Player === "function" ? window.YT : null,
    SCRIPT_MS,
    (resolve, reject) => {
      const previous = window.onYouTubeIframeAPIReady;
      window.onYouTubeIframeAPIReady = () => {
        if (typeof previous === "function") {
          try { previous(); } catch (_) {}
        }
        resolve(window.YT);
      };
      addScript("https://www.youtube.com/iframe_api", null,
        () => reject(new Error("YouTube IFrame API script failed")));
    },
  );

  const musicKit = once(
    () => window.MusicKit,
    SCRIPT_MS,
    (resolve, reject) => {
      const loaded = () => { if (window.MusicKit) resolve(window.MusicKit); };
      document.addEventListener?.("musickitloaded", loaded, { once: true });
      addScript("https://js-cdn.music.apple.com/musickit/v3/musickit.js", loaded,
        () => reject(new Error("MusicKit script failed")));
    },
  );

  const soundCloud = once(
    () => window.SC?.Widget,
    READY_MS,
    (resolve, reject) => {
      addScript("https://w.soundcloud.com/player/api.js",
        () => window.SC?.Widget ? resolve(window.SC.Widget) : reject(new Error("No Widget API")),
        () => reject(new Error("SoundCloud script failed")));
    },
  );

  const spotifyPolicyError = new Error("Spotify controller blocked by policy");
  const SPOTIFY_ORIGINS = [
    "https://embed-cdn.spotifycdn.com", "https://open.spotifycdn.com", "https://open.spotify.com",
  ];
  let spotifyLoading = null;
  let spotifyFailure = null;

  function spotify() {
    if (window.SpotifyIframeApi) return Promise.resolve(window.SpotifyIframeApi);
    if (spotifyFailure) return Promise.reject(spotifyFailure);
    if (spotifyLoading) return spotifyLoading;
    spotifyLoading = new Promise((resolve, reject) => {
      let settled = false;
      const previous = window.onSpotifyIframeApiReady;
      function cleanup() {
        settled = true;
        if (window.onSpotifyIframeApiReady === loaded) window.onSpotifyIframeApiReady = previous;
        window.clearTimeout(timer);
        document.removeEventListener?.("securitypolicyviolation", blocked);
      }
      function loaded(api) {
        if (settled) return;
        cleanup();
        window.SpotifyIframeApi = api;
        resolve(api);
        if (typeof previous === "function") {
          try { previous(api); } catch (_) {}
        }
      }
      function failed(reason) {
        if (settled) return;
        cleanup();
        spotifyFailure = reason === spotifyPolicyError ? reason : new Error("Spotify IFrame API unavailable");
        reject(spotifyFailure);
      }
      function blocked(event) {
        // The loader can succeed while its controller fails during script
        // evaluation. Keep the station policy and offer the official card.
        if (!event.isTrusted || event.disposition !== "enforce" ||
            event.effectiveDirective !== "script-src" || event.blockedURI !== "eval") return;
        let origin;
        try { origin = new URL(event.sourceFile).origin; } catch (_) { return; }
        if (SPOTIFY_ORIGINS.includes(origin)) failed(spotifyPolicyError);
      }
      const timer = window.setTimeout(failed, READY_MS);
      document.addEventListener?.("securitypolicyviolation", blocked);
      window.onSpotifyIframeApiReady = loaded;
      try {
        addScript("https://open.spotify.com/embed/iframe-api/v1", null, failed);
      } catch (_) { failed(); }
    });
    return spotifyLoading;
  }

  // A failure lasts until the listener tunes in again.
  function retrySpotify() {
    if (!spotifyFailure) return;
    spotifyFailure = null;
    spotifyLoading = null;
  }

  window.RadioProviders = {
    readyMs: READY_MS, ready, youTube, musicKit, soundCloud, spotify, retrySpotify, spotifyPolicyError,
  };
})();
