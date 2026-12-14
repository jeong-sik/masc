/* Receiver gain staging. A fader never changes the station clock or its queue. */
(function () {
  "use strict";
  const key = "masc.radio.mix.v1";
  const names = {
    host: ["Host", "진행자"], panel: ["Guests", "패널"],
    music: ["Music", "음악"], station: ["Station", "뉴스·안내"],
  };
  const buses = Object.keys(names);
  const channels = new Map();
  const nodes = new Map();
  const element = id => document.getElementById(id);
  let language = 0;
  let changed = null;
  let context = null;
  let saved;
  try { saved = JSON.parse(window.localStorage?.getItem(key) || "{}"); } catch (_) {}
  for (const bus of buses) {
    const level = saved?.[bus]?.level;
    channels.set(bus, {
      level: Number.isInteger(level) && level >= 0 && level <= 100 ? level : 100,
      mute: saved?.[bus]?.mute === true,
    });
  }

  function gain(bus) {
    const ch = channels.get(bus);
    return ch.mute ? 0 : ch.level / 100;
  }

  function paint(bus) {
    const ch = channels.get(bus);
    const slider = element("mix-" + bus);
    if (!slider) return;
    const name = names[bus][language];
    const mute = element("mix-" + bus + "-mute");
    const value = ch.level + "%";
    slider.value = ch.level;
    slider.setAttribute("aria-valuetext", value);
    element("mix-" + bus + "-label").textContent = name;
    element("mix-" + bus + "-value").textContent = value;
    mute.textContent = language ? "음소거" : "Mute";
    mute.setAttribute("aria-label", language ? name + " 음소거" : "Mute " + name);
    mute.setAttribute("aria-pressed", String(ch.mute));
    const count = buses.filter(id => gain(id) !== 1).length;
    element("mix-count").textContent = count ? (language ? count + "개 조절 중" : count + " adjusted") : "";
  }

  function configure(locale) {
    const box = element("listener-mix");
    if (!box) return;
    language = /^ko([_-]|$)/i.test(locale || window.navigator?.language || "") ? 1 : 0;
    box.lang = language ? "ko" : "en";
    element("mix-label").textContent = language ? "내 믹서" : "My mixer";
    element("mix-reset").textContent = language ? "초기화" : "Reset";
    element("mix-note").textContent = language
      ? "이 브라우저에서만 바뀝니다. Spotify 등 외부 앱은 해당 앱에서 음량을 조절하세요."
      : "Only this browser changes. Use the app’s own volume for external players such as Spotify.";
    buses.forEach(paint);
  }

  function save() {
    try { window.localStorage?.setItem(key, JSON.stringify(Object.fromEntries(channels))); } catch (_) {}
  }

  function update(bus, changes) {
    const ch = channels.get(bus);
    if (!ch) return;
    const previous = gain(bus);
    Object.assign(ch, changes);
    const value = gain(bus);
    const node = nodes.get(bus);
    if (node && value !== previous) {
      const param = node.gain;
      const now = context.currentTime;
      param.cancelScheduledValues?.(now);
      if (value && param.setTargetAtTime) param.setTargetAtTime(value, now, 0.008);
      else param.setValueAtTime(value, now);
    }
    paint(bus);
    if (previous !== value) changed?.(bus, value, previous);
  }

  function setLevel(bus, value) {
    if (Number.isFinite(value)) update(bus, { level: Math.round(Math.max(0, Math.min(100, value))) });
  }
  function toggleMute(bus) {
    if (channels.has(bus)) update(bus, { mute: !channels.get(bus).mute });
  }
  function reset() {
    buses.forEach(bus => update(bus, { level: 100, mute: false }));
    save();
  }

  for (const bus of buses) {
    const slider = element("mix-" + bus);
    if (!slider) continue;
    slider.addEventListener("input", () => setLevel(bus, Number(slider.value)));
    slider.addEventListener("change", save);
    element("mix-" + bus + "-mute").addEventListener("click", () => { toggleMute(bus); save(); });
  }
  element("mix-reset")?.addEventListener("click", reset);
  configure();

  window.RadioMixer = {
    configure, gain, setLevel, toggleMute, reset, save,
    onChange(callback) { changed = callback; },
    attach(ctx, master) {
      if (context === ctx) return;
      context = ctx;
      for (const bus of buses) {
        const node = ctx.createGain();
        node.gain.value = gain(bus);
        node.connect(master);
        nodes.set(bus, node);
      }
    },
    input(bus) { return nodes.get(bus); },
  };
})();
