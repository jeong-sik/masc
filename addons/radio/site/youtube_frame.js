/* The YouTube iframe of this page: one at a time, in the video stage. */
(function () {
  "use strict";

  const TARGET = "yt-player";
  const READY_MS = 10000;

  // `view` is the stage: its element, where the iframe goes, and the document
  // and window that hold it now, which are not this page's in the mini player.
  // `on` hears of the frame that stands there: `ready`, `state(player, event)`,
  // `blocked`, and `failed(event, loaded)`, which answers whether that failure
  // is about the video that is playing.
  function frame({ view, providers, on }) {
    let player = null;
    let pending = null;
    let cancel = null;
    let renew = null;

    function mountPoint(doc) {
      const present = doc.getElementById?.(TARGET);
      if (present) return present;
      const container = view.mount();
      if (!container) return null;
      const target = doc.createElement("div");
      target.id = TARGET;
      container.textContent = "";
      container.appendChild(target);
      return target;
    }

    function clear(old) {
      try { old?.destroy?.(); } catch (_) {}
      if (player === old) player = null;
      if (view.stage) mountPoint(view.document());
    }

    // YouTube error and blocked events carry no load ID. Give consecutive
    // songs distinct iframe owners so late events cannot fail the next song.
    function discard() {
      cancel?.();
      const old = player;
      player = null;
      pending = null;
      if (old) clear(old);
    }

    function build(YT, win) {
      return new Promise((resolve, reject) => {
        const target = mountPoint(win.document || view.document());
        if (!target) throw new Error("Missing yt-player mount");
        let settled = false;
        let made = null;
        let timer;
        function settle() {
          settled = true;
          window.clearTimeout(timer);
          cancel = renew = null;
        }
        function fail(message) {
          if (settled) return;
          settle();
          clear(made);
          reject(new Error(message));
        }
        renew = () => {
          window.clearTimeout(timer);
          timer = window.setTimeout(() => fail("YouTube player ready timed out"), READY_MS);
        };
        renew();
        cancel = () => fail("YouTube initialization retired");
        const Player = win.YT?.Player || YT.Player;
        made = new Player(target, {
          width: "100%",
          height: "100%",
          playerVars: {
            autoplay: 0,
            controls: 1,
            rel: 0,
            modestbranding: 1,
            playsinline: 1,
            origin: window.location.origin,
          },
          events: {
            onReady() {
              if (settled) return;
              settle();
              player = made;
              on.ready();
              resolve(made);
            },
            onStateChange: event => on.state(made, event),
            onAutoplayBlocked() {
              if (made === player) on.blocked();
            },
            onError(event) {
              if (settled && made !== player) return;
              if (on.failed(event, settled) && !settled) fail("YouTube player init error");
            },
          },
        });
      });
    }

    // The frame, made if there is none yet.
    function open(win = view.window()) {
      if (player) return Promise.resolve(player);
      if (pending) {
        // The song gets its own time for a frame prepared before it.
        renew?.();
        return pending;
      }
      const mine = providers.youTube().then(YT => {
        if (mine !== pending) throw new Error("YouTube initialization retired");
        return build(YT, win);
      }).catch(error => {
        if (pending === mine) {
          pending = null;
          cancel = renew = null;
        }
        throw error;
      });
      pending = mine;
      return mine;
    }

    return {
      open, discard,
      player: () => player,
      isPending: () => pending !== null,
      takeOver(ready) {
        player = ready;
        return ready;
      },
    };
  }

  window.RadioYouTubeFrame = { frame };
})();
