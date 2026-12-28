import { clearPicture, follow, paintFrame, programmeClock } from "../frame.mjs";
import { direct } from "./director.mjs";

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
  const frame = clock(now);
  const scene = direct(frame, t);
  if (scene) {
    paintFrame(context, scene.plate, frame, reduced.matches);
    notice.hidden = true;
  } else {
    blank(t("No scene for this broadcast", "이 방송에 맞는 장면이 없습니다"));
  }
  last = now;
}

function animate(now) {
  if (now - last >= (reduced.matches ? 1000 : frameMs)) draw(now);
  animation = requestAnimationFrame(animate);
}

function reset(text) {
  cancelAnimationFrame(animation);
  clock = null;
  blank(text);
}

function open() {
  if (removed || stop || document.hidden) return;
  blank(t("Connecting", "연결 중"));
  stop = follow("/studio/program/now?ch=" + encodeURIComponent(channel), p => {
    const now = performance.now();
    const starting = !clock;
    clock = programmeClock(p, channel, now, t);
    draw(now);
    if (starting) animation = requestAnimationFrame(animate);
    return p;
  }, status => {
    // A closed channel or an unmounted module must not keep asking a new
    // installation for pictures. Only transient failures should reconnect.
    if (status === 400 || status === 404) {
      detach();
      removed = true;
      blank(t("Screen disconnected", "방송 화면 연결이 종료됐습니다"));
    } else {
      reset(t("Waiting for the station", "방송국 연결을 기다리고 있습니다"));
    }
  });
}

function detach() {
  if (removed) return;
  stop?.();
  stop = null;
  reset("");
}

window.addEventListener("pagehide", detach);
window.addEventListener("pageshow", open);
document.addEventListener("visibilitychange", () => document.hidden ? detach() : open());
open();
