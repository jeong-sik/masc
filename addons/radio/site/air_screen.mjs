// The listener's picture follows the snapshot already handed to the player.
// No subscriptions, media elements, analyser taps or studio controls here.
import { programmeClock } from "./frame.mjs";
import { defaults, paintChoice } from "./layers.mjs";
import { direct } from "./director.mjs";

const selection = Object.freeze({ source: { select: direct }, mix: defaults });
const period = 1000 / 30;

export function airScreen(canvas, channel, t, visible, failed) {
  const context = canvas.getContext("2d");
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  let clock;
  let pending;
  let last = -Infinity;
  let due = -Infinity;

  function clear() {
    cancelAnimationFrame(pending);
    clock = null;
    visible(false);
  }

  function draw(now) {
    if (!clock || document.hidden) return;
    try {
      const cut = last < clock.cut && now >= clock.cut;
      if (cut || now >= due) {
        const frame = clock.at(now);
        if (!paintChoice(context, frame, selection, reduced.matches, t)) throw new RangeError("Unknown cue");
        visible(true);
        // Carry sub-frame timing forward. Browser refresh times jitter
        // around 16.67 ms. Starting over at each paint can skip a full
        // refresh even on a normally paced 60 Hz display.
        const interval = reduced.matches ? 1000 : period;
        due = (cut || now - due >= interval ? now : due) + interval;
        last = now;
      }
      pending = requestAnimationFrame(draw);
    } catch {
      failed();
    }
  }

  function resume() {
    cancelAnimationFrame(pending);
    last = due = -Infinity;
    if (document.hidden || !clock) visible(false);
    else draw(performance.now());
  }
  document.addEventListener("visibilitychange", resume);
  return {
    update(packet) {
      if (!packet) return clear();
      try {
        clock = programmeClock(packet.data, channel, packet.requestedAt, t);
        resume();
      } catch {
        failed();
      }
    },
    close() {
      document.removeEventListener("visibilitychange", resume);
      clear();
    },
  };
}
