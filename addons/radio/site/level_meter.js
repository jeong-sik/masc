/* The level meter: a row of lamps, the name of what sounds, and its level. */
(function () {
  "use strict";

  const LED_COUNT = 24;
  const AMBER_LED = 16;
  const RED_LED = 21;
  const FLOOR_DB = -48;
  const STILL = 0.001;
  const STALLED_MS = 1000;

  // `reading()` answers what sounds now:
  //   on       whether the listener has the radio on
  //   samples  the waveform, or null when the page cannot hear the source
  //   source   the name of a player whose sound the page cannot hear, or null
  //   playing  whether the page itself plays something
  // `onFrame` runs before each frame.
  window.RadioLevelMeter = function levelMeter({ reading, onFrame }) {
    const canvas = document.getElementById("vu-meter");
    const modeEl = document.getElementById("vu-mode");
    const dbEl = document.getElementById("vu-db");
    let raf = null;
    let lastFrame = -Infinity;
    let peak = 0;
    let smoothed = 0;
    let listening = false;

    function show(el, text) {
      if (el && el.textContent !== text) el.textContent = text;
    }

    function rmsOf(samples) {
      let sumSq = 0;
      for (const sample of samples) sumSq += sample * sample;
      return Math.sqrt(sumSq / samples.length);
    }

    function draw() {
      if (!canvas) return false;
      const ctx2d = canvas.getContext("2d");
      if (!ctx2d) return false;

      const { on, samples, source, playing } = reading();
      const measured = samples !== null;
      listening = on;
      const db = measured ? 20 * Math.log10(rmsOf(samples)) : -Infinity;
      const level = Math.max(0, Math.min(1, (db - FLOOR_DB) / -FLOOR_DB));
      smoothed = measured ? smoothed * 0.65 + level * 0.35 : 0;
      peak = measured ? Math.max(smoothed, peak - 0.014) : 0;
      if (peak < STILL) peak = 0;
      if (smoothed < STILL) smoothed = 0;

      show(modeEl, !on ? "VU OFF" : measured ? "VU LIVE" : source || (playing ? "Audio" : "VU IDLE"));
      show(dbEl, !measured ? (on && source ? "EXTERNAL" : "—")
        : Number.isFinite(db) ? Math.round(db) + " dBFS" : "−∞ dBFS");

      const w = canvas.width;
      const h = canvas.height;
      ctx2d.clearRect(0, 0, w, h);
      const gap = 2;
      const ledW = (w - gap * (LED_COUNT + 1)) / LED_COUNT;
      const lit = Math.round(smoothed * LED_COUNT);
      const peakIdx = Math.min(LED_COUNT - 1, Math.floor(peak * LED_COUNT));

      for (let i = 0; i < LED_COUNT; i += 1) {
        const x = gap + i * (ledW + gap);
        const onColor = i >= RED_LED ? "#e04f4f" : i >= AMBER_LED ? "#e2a84b" : "#4ec07a";
        const isLit = i < lit || (peak > 0.02 && i === peakIdx);
        ctx2d.fillStyle = isLit ? onColor : "#1c212c";
        ctx2d.fillRect(x, 3, Math.max(2, ledW), h - 6);
      }
      return true;
    }

    // A restored window may get a single frame while the deck is still
    // paused. Media events can repaint without starting another frame loop.
    function refresh() {
      if (document.visibilityState === "visible") draw();
    }

    function frame() {
      onFrame();
      if (!draw()) return;
      lastFrame = performance.now();
      raf = listening || peak > STILL || smoothed > STILL ? window.requestAnimationFrame(frame) : null;
    }

    return {
      level: () => smoothed,
      refresh,
      // For a slower timer of the page, which goes on when frames stop.
      refreshStalled() {
        if (performance.now() - lastFrame >= STALLED_MS) refresh();
      },
      start() {
        if (!raf) raf = window.requestAnimationFrame(frame);
      },
      showOnce: frame,
    };
  };
})();
