/* The recordings of what the presenters say: getting one, getting the next one
 * early, and finding where its speech begins and ends. */
(function () {
  "use strict";

  const PATH_RE = /^\/voice\/[A-Za-z0-9_-]{8,80}\.mp3$/;
  const DIGEST_RE = /^[a-f0-9]{64}$/;
  const FETCH_TIMEOUT_MS = 12000;
  const RETRY_MS = 250;
  const DECODED_MAX = 4;
  const SPEECH_SCAN_SECONDS = 4.5;
  // A sealed recording is a 12-byte nonce, the bytes, and a 16-byte tag.
  const NONCE_BYTES = 12;
  const SEAL_BYTES = 28;

  function decode(ctx, bytes) {
    return new Promise((resolve, reject) => {
      try {
        const res = ctx.decodeAudioData(bytes, resolve, reject);
        if (res && typeof res.then === "function") {
          res.then(resolve, reject);
        }
      } catch (err) {
        reject(err);
      }
    });
  }

  function speechBounds(decoded, preserveQuiet) {
    const sr = decoded.sampleRate;
    const duration = decoded.duration;
    const audible = preserveQuiet ? sample => sample !== 0 : sample => Math.abs(sample) >= 0.003;
    let first = Infinity;
    let last = -1;
    if (Number.isFinite(sr) && sr > 0 && typeof decoded.getChannelData === "function") {
      for (let channel = 0; channel < (decoded.numberOfChannels || 1); channel++) {
        const samples = decoded.getChannelData(channel);
        if (!samples) continue;
        const limit = Math.min(samples.length, Math.floor(sr * SPEECH_SCAN_SECONDS), first);
        for (let i = 0; i < limit; i++) {
          if (audible(samples[i])) {
            first = i;
            break;
          }
        }
        for (let i = samples.length - 1; i > last; i--) {
          if (audible(samples[i])) {
            last = i;
            break;
          }
        }
      }
    }
    return {
      onset: Number.isFinite(first) ? Math.max(0, first / sr - 0.08) : null,
      end: last < 0 ? duration : Math.min(duration, preserveQuiet ? (last + 1) / sr + 0.08 : last / sr + 0.15),
      firstSample: first,
      lastSample: last,
    };
  }

  // The last few decoded recordings, so a restarted line needs no download.
  function decodedLines() {
    const lines = new Map();
    return {
      get: key => lines.get(key) ?? null,
      keep(key, line) {
        lines.set(key, line);
        if (lines.size > DECODED_MAX) lines.delete(lines.keys().next().value);
      },
    };
  }

  async function open(entry) {
    const keyBytes = Uint8Array.from(entry.key.match(/../g), hex => parseInt(hex, 16));
    const key = await window.crypto.subtle.importKey("raw", keyBytes, "AES-GCM", false, ["decrypt"]);
    const additionalData = new TextEncoder().encode(`${entry.channel}/${entry.id}`);
    return window.crypto.subtle.decrypt({
      name: "AES-GCM", iv: new Uint8Array(entry.data, 0, NONCE_BYTES), additionalData,
    }, key, new Uint8Array(entry.data, NONCE_BYTES));
  }

  // The bytes of one recording. `sealed` is the copy that `nextLine` already
  // has. A download that failed is tried once more while `wanted` holds.
  function download(url, sealed, wanted) {
    const controller = new AbortController();
    const { signal } = controller;
    async function read() {
      const timer = window.setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
      try {
        const response = await fetch(url, { credentials: "same-origin", signal });
        if (response.ok) return await response.arrayBuffer();
        if (response.status >= 400 && response.status < 500) controller.abort(response.status);
      } catch (_) {
        // A short network interruption can recover before the next live event.
      } finally {
        window.clearTimeout(timer);
      }
      return null;
    }
    const active = () => !signal.aborted && wanted();
    const first = sealed
      ? open(sealed).catch(() => signal.aborted ? null : read())
      : read();
    const bytes = first.then(async result => {
      if (result || !active()) return result;
      // Include a prefetched reply in this one retry, using its own airtime.
      await new Promise(resolve => {
        const timer = window.setTimeout(done, RETRY_MS);
        function done() {
          signal.removeEventListener("abort", done);
          window.clearTimeout(timer);
          resolve();
        }
        signal.addEventListener("abort", done, { once: true });
      });
      return active() ? read() : null;
    });
    return { controller, bytes };
  }

  // The recording that follows the one on air. The station gives it out sealed
  // and gives its key when it goes on air.
  function nextLine(silent) {
    let next = null;

    function discard() {
      if (!next) return;
      next.controller.abort();
      next = null;
    }

    async function load(entry) {
      const timer = window.setTimeout(() => entry.controller.abort(), FETCH_TIMEOUT_MS);
      try {
        const resp = await fetch(`/voice-buffer/${entry.id}?ch=${encodeURIComponent(entry.channel)}`, {
          credentials: "same-origin", cache: "no-store", signal: entry.controller.signal,
        });
        if (!resp.ok || next !== entry) return;
        const data = await resp.arrayBuffer();
        if (next === entry && !entry.controller.signal.aborted && data.byteLength > SEAL_BYTES) {
          entry.data = data;
        }
      } catch (_) {
        // The live voice path remains available. A subsequent poll of the same
        // candidate must not keep retrying this speculative download.
      } finally {
        window.clearTimeout(timer);
      }
    }

    // A poll from onended can reach the server between the last sample and
    // the clock committing its successor. Retain only the sealed bytes of the
    // same candidate, never the expired playing state or an old decryption key.
    function isDue(onAir, expired = false) {
      if (!onAir || !next || !next.data || silent() || !onAir.channel
          || onAir.channel.id !== next.channel || performance.now() > next.until) return false;
      if (onAir.state !== "waiting" && !(onAir.state === "live" && onAir.playing
          && onAir.playing.id === next.after && (expired || onAir.playing.remaining === 0))) return false;
      const first = onAir.up_next && onAir.up_next[0];
      return first ? first.id === next.id : next.station;
    }

    // Starts on the recording after `seg`, and answers the sealed copy of
    // `seg` itself when it was the one waited for and its key has come.
    function follow(onAir, seg, drift) {
      const channel = onAir.channel && onAir.channel.id;
      const eligible = channel && seg && !silent() && window.crypto && window.crypto.subtle
        && !(window.navigator && window.navigator.connection && window.navigator.connection.saveData);
      const sealed = eligible && next && next.data && next.channel === channel
        && next.id === seg.id && PATH_RE.test(seg.audio_url)
        && typeof seg.buffer_key === "string" && DIGEST_RE.test(seg.buffer_key)
        ? { ...next, key: seg.buffer_key } : null;
      const id = eligible && onAir.next_voice_id;
      if (next && (id !== next.id || channel !== next.channel) && !isDue(onAir)) discard();
      if (!next && typeof id === "string" && DIGEST_RE.test(id) && id !== seg.id) {
        const remaining = Math.max(0, (Number(seg.remaining) || 0) - drift);
        next = {
          id, channel, after: seg.id, station: Array.isArray(onAir.up_next) && !onAir.up_next.length,
          until: performance.now() + (remaining + 2) * 1000,
          controller: new AbortController(), data: null,
        };
        load(next);
      }
      return sealed;
    }

    return { discard, isDue, follow };
  }

  window.RadioVoice = {
    fetchTimeoutMs: FETCH_TIMEOUT_MS, scanSeconds: SPEECH_SCAN_SECONDS,
    isPath: url => PATH_RE.test(url),
    decode, speechBounds, decodedLines, download, nextLine,
  };
})();
