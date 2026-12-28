import { W, H, drawPlate, drawLogo, drawCaptions } from "./art.js";

// Only built-in painters see the current picture. No layer receives the
// socket, an audio source, a queue, or a way to advance the station clock.
const background = Object.freeze({
  id: "background",
  label: t => t("Background", "배경"),
  icon: "M3 5h18v14H3z M3 16l5-5 4 4 3-3 6 6 M16 8h.1",
  paint: (ctx, scene, labels, seconds) => drawPlate(ctx, scene.plate, seconds),
  describe: scene => scene.label,
});
const logo = Object.freeze({
  id: "logo",
  label: t => t("Logo", "로고"),
  icon: "M9 19h6 M6 7a9 9 0 0 1 12 0 M3 4a13 13 0 0 1 18 0 M15 13a3 3 0 1 1-6 0a3 3 0 1 1 6 0",
  paint: (ctx, scene, labels) => drawLogo(ctx, labels),
  describe: (scene, labels) => [labels.station, labels.channel].filter(Boolean).join(" · "),
});
const captions = Object.freeze({
  id: "captions",
  label: t => t("Captions", "자막"),
  icon: "M3 5h18v14H3z M6 11h3m3 0h6 M6 15h7m3 0h2",
  paint: (ctx, scene, labels) => drawCaptions(ctx, labels),
  describe: (scene, labels) => [labels.programme, labels.title, labels.byline].filter(Boolean).join(" · "),
});

function selection(layers) {
  // Edits replace the selection. A publisher retaining the previous value
  // keeps exactly the same layer order until the operator takes the preview.
  return Object.freeze({
    layers: Object.freeze(layers),
    background: layers.includes(background),
    key: layers.map(layer => layer.id).join(","),
  });
}

export const defaults = selection([background, logo, captions]);
export const plain = selection([background]);
const waveId = "wave";
const knownIds = new Set([...defaults.layers.map(layer => layer.id), waveId]);

export async function withWave() {
  const { drawWave } = await import("./wave.mjs");
  if (typeof drawWave !== "function") throw new TypeError("Missing wave painter");
  const wave = Object.freeze({
    id: waveId,
    label: t => t("Light wave", "빛 물결"),
    icon: "M2 12h2l3-6 3 12 4-15 3 14 2-5h3",
    paint: (ctx, scene, labels, seconds) => drawWave(ctx, seconds, W, H),
    describe: (scene, labels, t) => t("Light wave", "빛 물결"),
  });
  return Object.freeze([background, wave, logo, captions]);
}

export function toggleLayer(catalog, active, layer) {
  return selection(catalog.filter(item => active.layers.includes(item) !== (item === layer)));
}

// An absent parameter is the station default. A damaged or empty explicit
// selection must never bring a hidden credit back onto a program screen.
export async function screenLayers(query) {
  const values = query.getAll("layers");
  if (!values.length) return defaults;
  if (values.length !== 1) return null;
  const parts = values[0].split(",");
  const ids = new Set(parts);
  if (ids.size !== parts.length || parts.some(id => !knownIds.has(id))) return null;
  const catalog = ids.has(waveId) ? await withWave() : defaults.layers;
  return selection(catalog.filter(layer => ids.has(layer.id)));
}

// Only the background depends on a scene. Other layers still have the
// station clock and public labels when there is no matching automatic cue.
export function paintChoice(ctx, frame, { source, mix }, reducedMotion, t) {
  if (!mix.layers.length) return null;
  const scene = mix.background ? source.select(frame, t) : null;
  if (mix.background && !scene) return null;
  paintFrame(ctx, scene, frame, mix, reducedMotion, t);
  return scene ? scene.label : t("Background off", "배경 끔");
}

export function paintFrame(ctx, scene, frame, mix, reducedMotion, t) {
  const { canvas } = ctx;
  const seconds = reducedMotion ? 0 : frame.seconds;
  const names = [];
  ctx.save();
  try {
    ctx.setTransform(canvas.width / W, 0, 0, canvas.height / H, 0, 0);
    ctx.globalAlpha = 1;
    ctx.globalCompositeOperation = "source-over";
    // The JPEG output has no alpha. Fill it on every pass, even when the
    // background is detached, so no part of a preceding scene survives.
    ctx.fillStyle = "#0c0b18";
    ctx.fillRect(0, 0, W, H);
    for (const layer of mix.layers) {
      ctx.save();
      try {
        ctx.beginPath();
        layer.paint(ctx, scene, frame.labels, seconds);
        names.push(layer.describe(scene, frame.labels, t));
      } finally {
        ctx.restore();
      }
    }
  } finally {
    ctx.restore();
  }
  const label = names.filter(Boolean).join(" · ");
  if (canvas.getAttribute("aria-label") !== label) canvas.setAttribute("aria-label", label);
}
