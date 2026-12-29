import { booth } from "./booth.mjs";

// The only input to a scene decision is the current cue. No title matching,
// preview history, network access or mutable playback state.
export function direct({ state, kind }, t) {
  switch (state) {
    case "waiting": return { plate: "tide", label: t("Standby · First light", "대기 · 새벽 바다") };
    case "off": case "off_schedule":
      return { plate: "rain", label: t("Intermission · City", "휴식 · 비 내리는 도시") };
    case "live":
      switch (kind) {
        case "track": return { plate: "vinyl", label: t("Music · Turntable", "음악 · 턴테이블") };
        case "voice": return { plate: booth, label: t("Speech · Studio", "대화 · 라디오 부스") };
        case "spot": return { plate: "tide", label: t("Spot · First light", "안내 · 새벽 바다") };
        case "stage": return { plate: "rain", label: t("Stage · City", "무대 · 비 내리는 도시") };
      }
  }
  return null;
}
