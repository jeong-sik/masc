// The console, local publisher and independent screen sample the same station
// clock. The renderer never receives the queue, an audio URL or a script.
export function airLabel(state, t) {
  switch (state) {
    case "live": return t("On air", "방송 중");
    case "waiting": return t("Between segments", "다음 순서 준비 중");
    case "off_schedule": return t("Off schedule", "쉬는 시간");
    case "off": return t("Off air", "방송 종료");
    default: return t("Unavailable", "확인 불가");
  }
}

export function programmeClock(p, channel, receivedAt, t) {
  if (p.channel !== channel || !Number.isFinite(p.now)
      || ![p.start, p.end, p.until].every(value => value === null || Number.isFinite(value))) {
    throw new RangeError("Invalid station clock");
  }
  const live = p.state === "live";
  if (live && (!Number.isFinite(p.start) || (p.end !== null && p.end <= p.start))) {
    throw new RangeError("Invalid broadcast interval");
  }

  return now => {
    const moment = p.now + Math.max(0, now - receivedAt) / 1000;
    const expired = (p.until !== null && moment >= p.until)
      || (p.end !== null && moment >= p.end);
    const state = expired || (live && moment < p.start) ? "waiting" : p.state;
    const playing = state === "live";
    const show = expired ? "" : p.programme;
    return {
      state,
      kind: playing ? p.kind : null,
      seconds: playing ? moment - p.start : moment,
      labels: {
        station: p.station, channel: p.name, programme: show,
        title: playing ? p.title || show || p.name : airLabel(state, t),
        byline: playing ? p.byline || p.host : "",
        tag: playing ? t("ON AIR", "방송 중") : "",
        progress: playing && p.end !== null ? (moment - p.start) / (p.end - p.start) : null,
      },
    };
  };
}

export function clearPicture(context) {
  context.clearRect(0, 0, context.canvas.width, context.canvas.height);
  context.canvas.removeAttribute("aria-label");
}

export function paintFrame(context, plate, frame, reducedMotion) {
  if (!plate) {
    clearPicture(context);
    return;
  }
  const seconds = reducedMotion ? 0 : frame.seconds;
  window.RadioStudioArt.draw(context, plate, seconds, frame.labels);
  const { station, channel, title, byline } = frame.labels;
  const label = [station, channel, title, byline].filter(Boolean).join(" · ");
  if (context.canvas.getAttribute("aria-label") !== label) context.canvas.setAttribute("aria-label", label);
}
