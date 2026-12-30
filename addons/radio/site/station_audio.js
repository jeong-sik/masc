/* What the station itself sounds with Web Audio: a short recording that plays
 * once, and the tones that stand in when there is no recording. */
(function () {
  "use strict";

  const RECORDING_BYTES_MAX = 8 * 1024 * 1024;
  const RECORDING_SECONDS_MAX = 300;
  // A quiet G–C–E radio ident.
  const IDENT_HZ = [392, 523.25, 659.25];
  const IDENT_GAIN = 0.045;
  const IDENT_ATTACK_SECONDS = 0.08;

  const canBuffer = seconds => seconds > 0 && seconds <= RECORDING_SECONDS_MAX;
  const MEDIA_ERR_DECODE = 3;
  const canRecover = media => media.error?.code === MEDIA_ERR_DECODE && media.currentTime > 0 && canBuffer(media.duration);

  // Chromium can defer the first media element load until the tab is
  // visible again. A first seek into a local track can also fail to decode
  // even though the same recording decodes successfully from the start.
  // Use the listener's running context only for bounded station files.
  // It has the parts of a media element that the player reads.
  class Recording {
    // `output` answers the node to play into, read when it starts.
    // `onRunning` tells that the context runs again while this one plays.
    constructor(ctx, { output, onRunning }) {
      this.ctx = ctx;
      this.output = output;
      this.controller = new AbortController();
      this.source = null;
      this.offset = 0;
      this.endNotified = false;
      this.until = Infinity;
      this.onState = () => {
        if (ctx.state === "running") onRunning();
      };
    }

    async load(url) {
      const { signal } = this.controller;
      const response = await fetch(url, { credentials: "same-origin", cache: "no-store", redirect: "error", signal });
      if (!response.ok || response.status === 206) throw new Error("Station recording unavailable");
      const size = Number(response.headers?.get("Content-Length"));
      if (!(size > 0 && size <= RECORDING_BYTES_MAX)) {
        this.controller.abort();
        return false;
      }
      const bytes = await response.arrayBuffer();
      if (signal.aborted) return false;
      if (bytes.byteLength !== size) throw new Error("Incomplete station interval");
      this.buffer = await window.RadioVoice.decode(this.ctx, bytes);
      return !signal.aborted && canBuffer(this.buffer.duration);
    }

    get duration() { return this.buffer.duration; }
    // The render clock and the ended callback can each arrive first.
    // Compare absolute times so a cut exactly at EOF counts as completion.
    get paused() {
      return !this.source || this.endNotified || this.ctx.currentTime >= Math.min(this.until, this.started + this.duration);
    }
    get ended() { return Boolean(this.source && this.paused && this.until >= this.started + this.duration); }
    get cutReached() { return this.source && this.paused && !this.ended; }
    get currentTime() {
      if (!this.source) return this.offset;
      if (this.ended) return this.duration;
      return (this.cutReached ? this.until : this.ctx.currentTime) - this.started;
    }
    set currentTime(offset) {
      this.offset = offset;
      if (!this.source || this.paused) return;
      // A context may resume behind the station. A scheduled buffer
      // cannot seek in place. Keep its existing deadline on the new node.
      this.source.onended = null;
      this.source.stop();
      this.source.disconnect();
      this.play();
      if (Number.isFinite(this.until)) this.source.stop(this.until);
    }

    play() {
      const node = this.ctx.createBufferSource();
      this.source = node;
      node.buffer = this.buffer;
      node.connect(this.output());
      node.onended = () => {
        if (node !== this.source) return;
        this.endNotified = true;
        this.onended?.();
      };
      this.started = this.ctx.currentTime - this.offset;
      node.start(0, this.offset);
      this.ctx.addEventListener?.("statechange", this.onState);
    }

    cutAfter(seconds) {
      // The audio clock can retire the file even if tab timers are late.
      if (this.paused) return;
      this.until = this.ctx.currentTime + Math.max(0, seconds);
      this.source.stop(this.until);
    }

    dispose() {
      this.controller.abort();
      if (!this.source) return;
      this.ctx.removeEventListener?.("statechange", this.onState);
      this.source.onended = null;
      try { this.source.stop(); } catch (_) {}
      this.source.disconnect();
      this.source = null;
    }
  }

  // `output` answers the node the tones play into, read when they start.
  function ident(output) {
    let tones = [];
    let until = 0;

    function stop() {
      for (const { tone } of tones) {
        tone.stop();
        tone.disconnect();
      }
      tones = [];
      until = 0;
    }

    // Sounds for the next `seconds`, or moves the end of what sounds already.
    function play(ctx, seconds) {
      const start = ctx.currentTime;
      const end = start + seconds;
      if (start >= until) stop();
      if (!tones.length) {
        for (const [index, frequency] of IDENT_HZ.entries()) {
          const at = start + index * seconds / (IDENT_HZ.length * 2);
          const tone = ctx.createOscillator();
          const level = ctx.createGain();
          tone.frequency.value = frequency;
          level.gain.value = 0;
          level.gain.setValueAtTime(0, at);
          level.gain.linearRampToValueAtTime(IDENT_GAIN, at + Math.min(IDENT_ATTACK_SECONDS, (end - at) / 2));
          tone.connect(level);
          level.connect(output());
          tone.start(at);
          tones.push({ tone, gain: level.gain });
        }
      } else if (until === end) return;
      // The audio clock can reach an old cut before the JS timer fires.
      // Only expired notes need a new start. Retarget live notes in place.
      for (const { tone, gain } of tones) {
        if (until > start) gain.cancelScheduledValues(Math.min(until, end));
        gain.linearRampToValueAtTime(0, end);
        tone.stop(end);
      }
      until = end;
    }

    return { play, stop, isSounding: () => tones.length > 0 };
  }

  window.RadioStationAudio = { Recording, canBuffer, canRecover, ident };
})();
