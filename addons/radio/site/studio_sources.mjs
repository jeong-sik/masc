import { defaults, paintFrame, plain, toggleLayer, withWave } from "./layers.mjs";

export async function automaticSource() {
  const { direct } = await import("./auto/director.mjs");
  if (typeof direct !== "function") throw new TypeError("Missing scene director");
  return Object.freeze({ select: direct });
}

function layerButton(layer, t) {
  const button = document.createElement("button");
  button.type = "button";
  button.dataset.layer = layer.id;
  const ns = "http://www.w3.org/2000/svg";
  const icon = document.createElementNS(ns, "svg");
  icon.setAttribute("viewBox", "0 0 24 24");
  icon.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(ns, "path");
  path.setAttribute("d", layer.icon);
  icon.appendChild(path);
  button.append(icon, layer.label(t));
  return button;
}

// Preview edits replace the source and mix together. The sender keeps a
// reference to the last choice taken, including its automatic selector.
export function scenePicker(t, changed) {
  const buttons = Array.from(document.querySelectorAll("[data-scene]"));
  const slot = document.getElementById("auto-scenes");
  const toggle = document.getElementById("auto-toggle");
  const summary = document.getElementById("auto-current");
  const screen = document.getElementById("program-screen");
  const manual = buttons.map(button => {
    const plate = button.dataset.scene;
    const scene = { plate, label: button.textContent.trim() };
    paintFrame(button.querySelector("canvas").getContext("2d"), scene, { seconds: 0 }, plain, true, t);
    return { button, select: () => scene };
  });
  let fixed = manual.find(item => item.button.getAttribute("aria-pressed") === "true");
  let current = Object.freeze({ source: fixed, mix: defaults });
  let automatic = null;
  let available = false;
  let channel;
  let catalog = defaults.layers;
  const rack = document.getElementById("layer-buttons");
  const reset = document.getElementById("restore-layers");
  const switches = new Map();

  function updateLink() {
    screen.hidden = !available || (current.mix.background && !automatic);
    if (screen.hidden || !channel || !current.mix.layers.length) {
      screen.removeAttribute("href");
      screen.setAttribute("aria-disabled", "true");
      return;
    }
    const query = new URLSearchParams({ ch: channel, lang: document.documentElement.lang, layers: current.mix.key });
    screen.href = "/studio/program?" + query;
    screen.removeAttribute("aria-disabled");
  }

  function choose(source, mix = current.mix) {
    if (source !== automatic) fixed = source;
    current = Object.freeze({ source, mix });
    for (const item of manual) item.button.setAttribute("aria-pressed", String(item === source));
    toggle.setAttribute("aria-pressed", String(source === automatic));
    for (const [layer, button] of switches) button.setAttribute("aria-pressed", String(mix.layers.includes(layer)));
    reset.disabled = mix.key === defaults.key;
    updateLink();
    changed();
  }

  function install(layer) {
    const button = layerButton(layer, t);
    button.setAttribute("aria-pressed", String(current.mix.layers.includes(layer)));
    button.onclick = () => choose(current.source, toggleLayer(catalog, current.mix, layer));
    switches.set(layer, button);
    rack.append(button);
  }
  defaults.layers.forEach(install);
  reset.onclick = () => choose(current.source, defaults);
  // The optional painter loads independently. Leave the core controls and
  // the user's pending selection in place even when its file is unavailable.
  withWave().then(all => {
    catalog = all;
    for (const layer of catalog) if (!switches.has(layer)) install(layer);
  }, () => {
    document.getElementById("layer-tip").textContent = t(
      "Light wave did not load. Reload to retry.", "빛 물결을 불러오지 못했어요. 새로고침해 주세요.");
  });

  for (const item of manual) item.button.onclick = () => choose(item);
  toggle.onclick = () => {
    if (automatic) choose(current.source === automatic ? fixed : automatic);
  };

  async function offer(enabled) {
    if (enabled === available) return;
    available = enabled;
    if (!enabled) {
      slot.hidden = true;
      if (current.source === automatic) choose(fixed);
      automatic = null;
      updateLink();
      return;
    }
    try {
      const source = await automaticSource();
      if (!available) return;
      automatic = source;
      toggle.disabled = false;
      updateLink();
      slot.hidden = false;
      changed();
    } catch {
      // The plug-in can fail to load without disabling manual video.
      if (!available) return;
      summary.textContent = t("Could not load auto scenes. Reload to retry.", "자동 연출을 불러오지 못했어요. 새로고침해 주세요.");
      toggle.disabled = true;
      updateLink();
      slot.hidden = false;
    }
  }

  function describe(sceneLabel) {
    if (!automatic) return;
    const label = !current.mix.layers.length ? t("All layers off", "모든 레이어 끔")
      : !sceneLabel ? t("No scene", "장면 없음")
      : current.mix.background && current.source !== automatic ? t("Manual preview", "수동 미리보기") : sceneLabel;
    if (summary.textContent !== label) summary.textContent = label;
  }

  return {
    get current() { return current; },
    isAutomatic(choice) { return choice.source === automatic; },
    offer, describe,
    tune(value) {
      channel = value;
      updateLink();
    },
  };
}
