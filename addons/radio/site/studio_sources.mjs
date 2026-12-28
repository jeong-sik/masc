// A preview or a live output holds one selector, not its last resolved plate.
// Taking a different selector is explicit, even when both pictures look alike.
export function scenePicker(t, changed) {
  const buttons = Array.from(document.querySelectorAll("[data-scene]"));
  const slot = document.getElementById("auto-scenes");
  const toggle = document.getElementById("auto-toggle");
  const summary = document.getElementById("auto-current");
  const screen = document.getElementById("program-screen");
  const manual = buttons.map(button => {
    const plate = button.dataset.scene;
    window.RadioStudioArt.draw(button.querySelector("canvas").getContext("2d"), plate, 0);
    const scene = { plate, label: button.textContent.trim() };
    return { button, select: () => scene };
  });
  let fixed = manual.find(item => item.button.getAttribute("aria-pressed") === "true");
  let current = fixed;
  let automatic = null;
  let available = false;

  function choose(source) {
    if (source !== automatic) fixed = source;
    current = source;
    for (const item of manual) item.button.setAttribute("aria-pressed", String(item === current));
    toggle.setAttribute("aria-pressed", String(current === automatic));
    changed();
  }

  for (const item of manual) item.button.onclick = () => choose(item);
  toggle.onclick = () => {
    if (automatic) choose(current === automatic ? fixed : automatic);
  };

  async function offer(enabled) {
    if (enabled === available) return;
    available = enabled;
    if (!enabled) {
      slot.hidden = true;
      if (current === automatic) choose(fixed);
      automatic = null;
      return;
    }
    try {
      const { direct } = await import("./auto/director.mjs");
      if (!available) return;
      automatic = { select: frame => direct(frame, t) };
      toggle.disabled = false;
      screen.hidden = false;
      slot.hidden = false;
      changed();
    } catch {
      // The plug-in can fail to load without disabling manual video.
      if (!available) return;
      summary.textContent = t("Could not load auto scenes. Reload to retry.", "자동 연출을 불러오지 못했어요. 새로고침해 주세요.");
      toggle.disabled = true;
      screen.hidden = true;
      slot.hidden = false;
    }
  }

  function describe(scene) {
    if (!automatic) return;
    const label = scene ? (current === automatic ? scene.label : t("Follow the program", "방송에 맞춰 전환"))
      : t("No scene", "장면 없음");
    if (summary.textContent !== label) summary.textContent = label;
  }

  return {
    get current() { return current; },
    isAutomatic(source) { return source === automatic; },
    offer, describe,
    tune(channel) {
      screen.href = "/studio/program?" + new URLSearchParams({ ch: channel, lang: document.documentElement.lang });
    },
  };
}
