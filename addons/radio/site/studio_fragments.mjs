// Read only the two live, single-rendition playlists written by studio_hls.
// The host, channel and sender are fixed by the studio, never by an entry.
export function returnPath(links) {
  const base = links?.tv?.match(/^(\/studio\/output\/[a-z0-9]+(?:-[a-z0-9]+)*\/[a-f0-9]{32}\/)tv\.m3u8$/)?.[1];
  return base && links.radio === base + "radio.m3u8" ? base : null;
}

export function fragments(text, name, next) {
  const lines = text.split(/\r?\n/);
  const invalid = () => { throw new Error("Unexpected studio playlist"); };
  if (lines[0] !== "#EXTM3U" || !["tv", "radio"].includes(name)) invalid();

  // Only the studio's rolling fMP4 format is supported. Every EXTINF
  // binds to one complete file, under one initialization and sequence.
  let first, seconds, mapped = false, pending = false;
  const items = [];
  for (const row of lines.slice(1)) {
    if (!row || (row.startsWith("#") && !row.startsWith("#EXT"))) continue;
    if (row === "#EXT-X-INDEPENDENT-SEGMENTS" ||
        /^#EXT-X-(?:VERSION|PROGRAM-DATE-TIME):/.test(row)) continue;
    const sequence = row.match(/^#EXT-X-MEDIA-SEQUENCE:([0-9]+)$/);
    const target = row.match(/^#EXT-X-TARGETDURATION:([0-9]+)$/);
    const duration = row.match(/^#EXTINF:([0-9]+(?:\.[0-9]{1,6})?),$/);
    if (sequence && first === undefined) first = Number(sequence[1]);
    else if (target && seconds === undefined) seconds = Number(target[1]);
    else if (!mapped && row === '#EXT-X-MAP:URI="init_' + name + '.mp4"') mapped = true;
    else if (duration && !pending && mapped && Number.isSafeInteger(first) &&
             seconds >= 1 && seconds <= 6 && Number(duration[1]) > 0 &&
             Math.round(Number(duration[1])) <= seconds) pending = true;
    else {
      const part = row.match(/^(tv|radio)-([0-9]+)\.m4s$/);
      if (!pending || part?.[1] !== name || Number(part[2]) !== first + items.length) invalid();
      items.push(row);
      pending = false;
    }
  }
  if (pending || !items.length || !Number.isSafeInteger(first + items.length)) invalid();

  // Join three complete segments from the edge. Never skip a gap or
  // follow another presentation when the window rolls past a slow tab.
  const end = first + items.length;
  const start = next ?? Math.max(first, end - 3);
  if (!Number.isSafeInteger(start) || start < first || start > end) throw new Error("Lost the live window");
  return { files: items.slice(start - first), next: end, seconds };
}

function until(target, event, signal, action) {
  return new Promise((resolve, reject) => {
    function finish(e) {
      target.removeEventListener(event, finish);
      target.removeEventListener("error", finish);
      signal.removeEventListener("abort", finish);
      if (e?.type === event) resolve();
      else reject(new Error("Playback interrupted"));
    }
    if (signal.aborted) return finish();
    target.addEventListener(event, finish);
    target.addEventListener("error", finish);
    signal.addEventListener("abort", finish);
    try { action(); } catch { finish(); }
  });
}

const mime = {
  tv: 'video/mp4; codecs="avc1.640028,mp4a.40.2"',
  radio: 'audio/mp4; codecs="mp4a.40.2"',
};

// A native player that has played this long, more than one two-second
// segment, reads the stream. Until then an error can still be its parser's.
const settled = 3;

function played(media) {
  let seconds = 0;
  for (let i = 0; i < media.played.length; i++) seconds += media.played.end(i) - media.played.start(i);
  return seconds;
}

// Keep play() inside the original click. Native HLS works on WebKit where
// the first multiplexed append can stall. Some players instead advertise
// HLS and reject the live window, at once or a few frames in. Try MSE once
// in that case, on the same element and within the startup deadline.
export function receive(media, base, name, signal, fail) {
  let native = Boolean(media.canPlayType("application/vnd.apple.mpegurl"));
  function retry() {
    if (!native || played(media) >= settled || media.error?.code === 1) return fail();
    native = false;
    start();
  }
  function start() {
    const attempt = native;
    if (native) {
      media.src = base + name + ".m3u8";
    } else {
      if (!window.MediaSource?.isTypeSupported(mime[name])) return fail();
      stream(media, base, name, signal).catch(fail);
    }
    media.play().catch(error => {
      if (signal.aborted || attempt !== native) return;
      if (error.name === "NotSupportedError") retry();
      else fail();
    });
  }
  media.addEventListener("error", () => {
    if (media.error) retry();
  }, { signal });
  start();
}

async function stream(media, base, name, signal) {
  const playlist = name + ".m3u8";
  const source = new window.MediaSource();
  const url = URL.createObjectURL(source);
  try {
    await until(source, "sourceopen", signal, () => { media.src = url; });
  } finally {
    URL.revokeObjectURL(url);
  }
  const buffer = source.addSourceBuffer(mime[name]);
  async function load(file) {
    const result = await fetch(base + file, { signal, mode: "same-origin", redirect: "error", cache: "no-store" });
    if (!result.ok) throw new Error("Return unavailable");
    return result;
  }
  async function append(file) {
    const bytes = await (await load(file)).arrayBuffer();
    await until(buffer, "updateend", signal, () => buffer.appendBuffer(bytes));
  }
  await append("init_" + name + ".mp4");
  let next;
  while (!signal.aborted) {
    const started = performance.now();
    const batch = fragments(await (await load(playlist)).text(), name, next);
    for (const file of batch.files) await append(file);
    if (next === undefined) media.currentTime = buffer.buffered.start(0);
    if (buffer.buffered.length && media.currentTime - buffer.buffered.start(0) > 16) {
      await until(buffer, "updateend", signal, () => buffer.remove(0, media.currentTime - 8));
    }
    // RFC 8216 §6.3.4. Wait half a target duration for an unchanged list.
    const reload = batch.seconds * (next === batch.next ? 500 : 1000);
    next = batch.next;
    await new Promise(resolve => setTimeout(resolve, Math.max(0, started + reload - performance.now())));
  }
}

// Only bytes ahead of the playhead in its own continuous range are ready.
// Another range beyond a gap cannot help the current playback.
export function playbackStats(media) {
  const time = media.currentTime;
  const ranges = media.buffered;
  let seconds = 0;
  for (let i = 0; i < ranges.length; i++) {
    if (ranges.start(i) <= time && time < ranges.end(i)) {
      seconds = ranges.end(i) - time;
      break;
    }
  }
  const q = media.getVideoPlaybackQuality?.();
  const frames = q?.totalVideoFrames > 0
    ? { total: q.totalVideoFrames, dropped: q.droppedVideoFrames }
    : null;
  return { seconds, frames };
}
