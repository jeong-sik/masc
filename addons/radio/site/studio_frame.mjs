// The console, local publisher and independent screen sample the same station
// clock. The renderer never receives the queue, an audio URL or a script.
const pollMs = 1200;
export const connectionMs = 8000;

// Each subscriber owns a single outstanding read. A cancelled response must
// not repaint a hidden window, a different channel or a new live sender.
export function follow(url, receive, unavailable) {
  let timer;
  let stopped = false;
  let request;
  async function read() {
    request = new AbortController();
    const requestedAt = performance.now();
    const timeout = setTimeout(() => request.abort(), connectionMs);
    let delay = pollMs;
    try {
      const response = await fetch(url, { signal: request.signal, cache: "no-store" });
      if (!response.ok) {
        if (!stopped) unavailable(response.status);
        return;
      }
      const data = await response.json();
      if (stopped) return;
      const p = receive(data, requestedAt);
      if (p.until !== null && p.until > p.now) {
        const left = (p.until - p.now) * 1000 - (performance.now() - requestedAt);
        delay = Math.min(delay, Math.max(0, Math.ceil(left)));
      }
    } catch {
      if (!stopped) unavailable(null);
    } finally {
      clearTimeout(timeout);
      if (!stopped) timer = setTimeout(read, delay);
    }
  }
  void read();
  return () => {
    stopped = true;
    clearTimeout(timer);
    request.abort();
  };
}

export function airLabel(state, t) {
  switch (state) {
    case "live": return t("On air", "방송 중");
    case "waiting": return t("Between segments", "다음 순서 준비 중");
    case "off_schedule": return t("Off schedule", "쉬는 시간");
    case "off": return t("Off air", "방송 종료");
    default: return t("Unavailable", "확인 불가");
  }
}

export function programmeClock(p, channel, requestedAt, t) {
  if (p.channel !== channel || !Number.isFinite(p.now)
      || ![p.start, p.end, p.until].every(value => value === null || Number.isFinite(value))) {
    throw new RangeError("Invalid station clock");
  }
  const live = p.state === "live";
  if (live && (!Number.isFinite(p.start) || (p.end !== null && p.end <= p.start))) {
    throw new RangeError("Invalid broadcast interval");
  }

  // The server sampled the station sometime after the request started.
  // Charging the whole round trip against the remaining time can end a
  // caption slightly early, but a delayed response cannot extend its life.
  const end = Math.min(p.until ?? Infinity, p.end ?? Infinity);
  const cut = requestedAt + (end - p.now) * 1000;
  // The listener supplies the programme end in until. The studio uses
  // until for the next read, which can be the end of the current item.
  // Keep only the scheduled title while waiting for the next observation.
  const slotEnd = p.programme_end ?? p.until;
  const between = live && !p.continuity && p.programme && p.end === end
    && Number.isFinite(slotEnd) && end < slotEnd && p.now < end;
  const titleCut = between
    ? Math.min(cut + connectionMs, requestedAt + (slotEnd - p.now) * 1000)
    : cut;
  function crossed(previous, now) {
    return (previous < cut && now >= cut) || (previous < titleCut && now >= titleCut);
  }
  function at(now) {
    const moment = p.now + Math.max(0, now - requestedAt) / 1000;
    const expired = now >= cut;
    const state = live && (expired || moment < p.start) ? "waiting" : p.state;
    const playing = state === "live";
    const show = now >= titleCut ? "" : p.programme;
    return {
      state,
      kind: playing ? p.kind : null,
      seconds: playing ? moment - p.start : moment,
      labels: {
        station: p.station, channel: p.name, programme: show,
        title: playing ? p.title || show || p.name : airLabel(state, t),
        byline: playing ? p.byline || p.host : "",
        tag: playing ? (p.continuity ? t("BACKUP", "예비 방송") : t("ON AIR", "방송 중")) : "",
        progress: playing && p.end !== null ? (moment - p.start) / (p.end - p.start) : null,
      },
    };
  }
  return { at, cut, crossed };
}

export function clearPicture(context) {
  context.clearRect(0, 0, context.canvas.width, context.canvas.height);
  context.canvas.removeAttribute("aria-label");
}
