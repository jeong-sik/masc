import { clearPicture, follow, programmeClock } from "../frame.mjs";
import { paintChoice, screenLayers } from "../layers.mjs";
import { automaticSource } from "../sources.mjs";

// This output has its own read lifetime. It never joins a publisher room,
// starts audio, or accepts commands from the console that opened it.
const query = new URLSearchParams(location.search);
const channel = query.get("ch");
const lang = query.get("lang") || navigator.language;
const korean = /^ko([_-]|$)/i.test(lang);
const t = (en, ko) => korean ? ko : en;
document.documentElement.lang = korean ? "ko" : "en";
document.title = t("Program screen", "방송 화면") + " · " + channel;
const canvas = document.getElementById("picture");
const context = canvas.getContext("2d", { alpha: false });
const notice = document.getElementById("notice");
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const frameMs = 1000 / 30;
let choice;
let clock;
let stop;
let animation;
let last;
let removed = false;

function blank(text) {
  clearPicture(context);
  notice.textContent = text;
  notice.hidden = !text;
}

function draw(now) {
  try {
    const frame = clock.at(now);
    if (paintChoice(context, frame, choice, reduced.matches, t)) {
      notice.hidden = true;
    } else {
      blank(t("No scene for this broadcast", "이 방송에 맞는 장면이 없습니다"));
    }
    last = now;
  } catch {
    end(t("Cannot draw this screen. Reload to retry.", "화면을 그리지 못했습니다. 새로고침해 주세요."));
  }
}

function animate(now) {
  if ((last < clock.cut && now >= clock.cut) || now - last >= (reduced.matches ? 1000 : frameMs)) draw(now);
  if (clock) animation = requestAnimationFrame(animate);
}

function reset(text) {
  cancelAnimationFrame(animation);
  clock = null;
  blank(text);
}

function open() {
  if (removed || stop || document.hidden) return;
  blank(t("Connecting", "연결 중"));
  stop = follow("/studio/program/now?ch=" + encodeURIComponent(channel), (p, requestedAt) => {
    const now = performance.now();
    const starting = !clock;
    clock = programmeClock(p, channel, requestedAt, t);
    draw(now);
    if (starting && clock) animation = requestAnimationFrame(animate);
    return p;
  }, status => {
    // A closed channel or an unmounted module must not keep asking a new
    // installation for pictures. Only transient failures should reconnect.
    if (status === 400 || status === 404) {
      end(t("Screen disconnected", "방송 화면 연결이 종료됐습니다"));
    } else {
      reset(t("Waiting for the station", "방송국 연결을 기다리고 있습니다"));
    }
  });
}

function end(text) {
  detach();
  removed = true;
  blank(text);
}

function detach() {
  if (removed) return;
  stop?.();
  stop = null;
  reset("");
}

async function start() {
  let mix;
  try {
    mix = await screenLayers(query);
  } catch {
    // Keep the reload link. Never substitute default layers on a screen
    // whose operator deliberately omitted a caption or a station credit.
    document.getElementById("load-error").textContent = t(
      "Could not load Light wave.", "빛 물결을 불러오지 못했어요.");
    return;
  }
  if (!mix) {
    blank(t("Invalid layer selection. Reopen this screen from the console.",
      "레이어를 확인할 수 없어요. 콘솔에서 화면을 다시 열어 주세요."));
    return;
  }
  try {
    const source = mix.background ? await automaticSource() : null;
    choice = { source, mix };
  } catch {
    document.getElementById("load-error").textContent = t(
      "Could not load auto scenes.", "자동 연출을 불러오지 못했어요.");
    return;
  }
  window.addEventListener("pagehide", detach);
  window.addEventListener("pageshow", open);
  document.addEventListener("visibilitychange", () => document.hidden ? detach() : open());
  open();
}
void start();
