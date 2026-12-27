/* The player scripts of YouTube, Apple Music and SoundCloud. Each one loads
 * when something first asks for it, and later callers share that load. */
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

  window.RadioProviders = { readyMs: READY_MS, ready, youTube, musicKit, soundCloud };
})();
