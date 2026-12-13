/* Multi-channel audio engine with Web Audio AnalyserNode VU meter + YouTube iframe sync. */
(function () {
  "use strict";

  const VIDEO_RE = /^[A-Za-z0-9_-]{11}$/;
  const VOICE_PATH_RE = /^\/voice\/[A-Za-z0-9_-]{8,80}\.mp3$/;
  const LED_COUNT = 24;

  let tuned = false;
  let muted = false;
  let volume = 0.85;
  let activeSegId = null;
  let activeKind = null;
  let seq = 0;

  let audioCtx = null;
  let gainNode = null;
  let analyser = null;
  let voiceSource = null;
  let voiceData = null;

  let ytApiPromise = null;
  let ytInitPromise = null;
  let ytPlayer = null;
  let ytPlaying = false;
  let ytBlockTimer = null;

  let meterRaf = null;
  let peakLevel = 0;
  let smoothedLevel = 0;

  const canvas = document.getElementById("vu-meter");
  const vuModeEl = document.getElementById("vu-mode");
  const vuDbEl = document.getElementById("vu-db");
  const ytStage = document.getElementById("yt-stage");
  const hearBtn = document.getElementById("hear");

  function decodeAudioCompat(ctx, buf) {
    return new Promise((resolve, reject) => {
      try {
        const res = ctx.decodeAudioData(buf, resolve, reject);
        if (res && typeof res.then === "function") {
          res.then(resolve, reject);
        }
      } catch (err) {
        reject(err);
      }
    });
  }

  function ensureAudioContext() {
    if (!audioCtx) {
      const Ctx = window.AudioContext || window.webkitAudioContext;
      if (!Ctx) return null;
      audioCtx = new Ctx();
      gainNode = audioCtx.createGain();
      analyser = audioCtx.createAnalyser();
      analyser.fftSize = 256;
      analyser.smoothingTimeConstant = 0.65;
      voiceData = new Uint8Array(analyser.fftSize);
      gainNode.gain.value = muted ? 0 : volume;
      gainNode.connect(analyser);
      analyser.connect(audioCtx.destination);
    }
    // Check !== "running" so iOS Safari "interrupted" AND "suspended" states both resume cleanly
    if (audioCtx.state !== "running") {
      audioCtx.resume().catch(() => {});
    }
    return audioCtx;
  }

  function stopVoice() {
    if (voiceSource) {
      try {
        voiceSource.onended = null;
        voiceSource.stop();
        voiceSource.disconnect();
      } catch (_) {}
      voiceSource = null;
    }
  }

  function stopYouTube() {
    ytPlaying = false;
    if (ytBlockTimer) {
      window.clearTimeout(ytBlockTimer);
      ytBlockTimer = null;
    }
    if (ytPlayer && typeof ytPlayer.stopVideo === "function") {
      try {
        ytPlayer.stopVideo();
      } catch (_) {}
    }
    if (ytStage) ytStage.hidden = true;
  }

  function stopAll() {
    seq += 1;
    activeSegId = null;
    activeKind = null;
    stopVoice();
    stopYouTube();
    if (hearBtn) hearBtn.hidden = true;
  }

  function loadYouTubeAPI() {
    if (window.YT && typeof window.YT.Player === "function") {
      return Promise.resolve(window.YT);
    }
    if (ytApiPromise) return ytApiPromise;
    ytApiPromise = new Promise((resolve, reject) => {
      let settled = false;
      const timer = window.setTimeout(() => {
        if (!settled) {
          settled = true;
          ytApiPromise = null;
          reject(new Error("YouTube IFrame API load timed out"));
        }
      }, 10000);

      const prevReady = window.onYouTubeIframeAPIReady;
      window.onYouTubeIframeAPIReady = () => {
        if (typeof prevReady === "function") {
          try { prevReady(); } catch (_) {}
        }
        if (!settled) {
          settled = true;
          window.clearTimeout(timer);
          resolve(window.YT);
        }
      };

      const tag = document.createElement("script");
      tag.src = "https://www.youtube.com/iframe_api";
      tag.async = true;
      tag.onerror = () => {
        if (!settled) {
          settled = true;
          window.clearTimeout(timer);
          ytApiPromise = null;
          reject(new Error("YouTube IFrame API script failed"));
        }
      };
      document.head.appendChild(tag);
    });
    return ytApiPromise;
  }

  function ensureYouTubePlayer() {
    if (ytPlayer) return Promise.resolve(ytPlayer);
    if (ytInitPromise) return ytInitPromise;
    ytInitPromise = loadYouTubeAPI().then((YT) => new Promise((resolve, reject) => {
      const target = document.getElementById("yt-player");
      if (!target) {
        ytInitPromise = null;
        reject(new Error("Missing yt-player mount"));
        return;
      }
      let settled = false;
      const initTimer = window.setTimeout(() => {
        if (!settled) {
          settled = true;
          ytInitPromise = null;
          reject(new Error("YouTube player ready timed out"));
        }
      }, 10000);

      const p = new YT.Player(target, {
        width: "100%",
        height: "100%",
        playerVars: {
          autoplay: 1,
          controls: 1,
          rel: 0,
          modestbranding: 1,
          playsinline: 1,
        },
        events: {
          onReady: () => {
            if (settled) return;
            settled = true;
            window.clearTimeout(initTimer);
            ytPlayer = p;
            applyVolume();
            resolve(p);
          },
          onStateChange: (ev) => {
            ytPlaying = ev.data === YT.PlayerState.PLAYING;
            if (ytPlaying) {
              if (ytBlockTimer) {
                window.clearTimeout(ytBlockTimer);
                ytBlockTimer = null;
              }
              if (p.isMuted && p.isMuted() && !muted && hearBtn) {
                hearBtn.hidden = false;
              } else if (hearBtn) {
                hearBtn.hidden = true;
              }
            }
          },
          onError: () => {
            ytPlaying = false;
            if (!settled) {
              settled = true;
              window.clearTimeout(initTimer);
              ytInitPromise = null;
              reject(new Error("YouTube player init error"));
            }
          },
        },
      });
    })).catch((err) => {
      ytInitPromise = null;
      throw err;
    });
    return ytInitPromise;
  }

  function applyVolume() {
    const eff = muted ? 0 : volume;
    if (gainNode && audioCtx) {
      gainNode.gain.setValueAtTime(eff, audioCtx.currentTime);
    }
    if (ytPlayer) {
      try {
        if (typeof ytPlayer.setVolume === "function") {
          ytPlayer.setVolume(Math.round(volume * 100));
        }
        if (muted && typeof ytPlayer.mute === "function") {
          ytPlayer.mute();
        } else if (!muted && typeof ytPlayer.unMute === "function") {
          ytPlayer.unMute();
        }
      } catch (_) {}
    }
  }

  async function playVoice(url, offsetSec, mySeq) {
    if (!VOICE_PATH_RE.test(url)) return;
    stopYouTube();
    stopVoice();
    const ctx = ensureAudioContext();
    if (!ctx) return;
    const t0 = performance.now();
    const resp = await fetch(url, { credentials: "same-origin" });
    if (!resp.ok || mySeq !== seq || !tuned) {
      throw new Error(`Voice fetch HTTP ${resp.status}`);
    }
    const buf = await resp.arrayBuffer();
    if (mySeq !== seq || !tuned) return;
    const decoded = await decodeAudioCompat(ctx, buf);
    if (mySeq !== seq || !tuned) return;

    if (ctx.state !== "running") {
      try { await ctx.resume(); } catch (_) {}
    }
    if (ctx.state !== "running" && hearBtn) {
      hearBtn.hidden = false;
    }

    const fetchDrift = (performance.now() - t0) / 1000;
    const startOffset = Math.max(0, (offsetSec || 0) + fetchDrift);
    if (startOffset >= decoded.duration - 0.1) {
      return; // Segment already finished; skip tail glitch
    }
    const src = ctx.createBufferSource();
    src.buffer = decoded;
    src.connect(gainNode);
    src.onended = () => {
      if (voiceSource === src) voiceSource = null;
    };
    voiceSource = src;
    src.start(0, startOffset);
  }

  async function playYouTube(videoId, offsetSec, mySeq) {
    if (!VIDEO_RE.test(videoId)) return;
    stopVoice();
    if (ytStage) ytStage.hidden = false;
    const p = await ensureYouTubePlayer();
    if (mySeq !== seq || !tuned) return;
    applyVolume();
    p.loadVideoById({ videoId, startSeconds: Math.max(0, Math.floor(offsetSec || 0)) });
    if (!muted && typeof p.unMute === "function") {
      p.unMute();
    }
    if (ytBlockTimer) window.clearTimeout(ytBlockTimer);
    ytBlockTimer = window.setTimeout(() => {
      if (mySeq === seq && tuned && !ytPlaying && hearBtn) {
        hearBtn.hidden = false;
      }
    }, 1800);
  }

  function renderMeterFrame() {
    if (!canvas) return;
    const ctx2d = canvas.getContext("2d");
    if (!ctx2d) return;

    let level = 0;
    let modeText = "VU OFF";
    if (tuned && voiceSource && analyser && voiceData) {
      analyser.getByteTimeDomainData(voiceData);
      let sumSq = 0;
      for (let i = 0; i < voiceData.length; i += 1) {
        const norm = (voiceData[i] - 128) / 128;
        sumSq += norm * norm;
      }
      const rms = Math.sqrt(sumSq / voiceData.length);
      level = Math.min(1, rms * 2.8);
      modeText = "VU LIVE";
    } else if (tuned && activeKind === "track" && ytPlaying) {
      modeText = "SIG YT";
      level = muted ? 0 : Math.max(0.08, volume * 0.72);
    } else {
      modeText = tuned ? "VU IDLE" : "VU OFF";
      level = 0;
    }

    smoothedLevel = smoothedLevel * 0.65 + level * 0.35;
    peakLevel = Math.max(smoothedLevel, peakLevel - 0.014);
    if (peakLevel < 0.001) peakLevel = 0;
    if (smoothedLevel < 0.001) smoothedLevel = 0;

    if (vuModeEl && vuModeEl.textContent !== modeText) vuModeEl.textContent = modeText;
    if (vuDbEl) {
      const dbText = smoothedLevel < 0.005
        ? "-inf dB"
        : `${Math.max(-48, Math.round(20 * Math.log10(smoothedLevel)))} dB`;
      if (vuDbEl.textContent !== dbText) vuDbEl.textContent = dbText;
    }

    const w = canvas.width;
    const h = canvas.height;
    ctx2d.clearRect(0, 0, w, h);
    const gap = 2;
    const ledW = (w - gap * (LED_COUNT + 1)) / LED_COUNT;
    const lit = Math.round(smoothedLevel * LED_COUNT);
    const peakIdx = Math.min(LED_COUNT - 1, Math.floor(peakLevel * LED_COUNT));

    for (let i = 0; i < LED_COUNT; i += 1) {
      const x = gap + i * (ledW + gap);
      let onColor = "#4ec07a";
      if (i >= 21) onColor = "#e04f4f";
      else if (i >= 16) onColor = "#e2a84b";

      const isLit = i < lit || (peakLevel > 0.02 && i === peakIdx);
      ctx2d.fillStyle = isLit ? onColor : "#1c212c";
      ctx2d.fillRect(x, 3, Math.max(2, ledW), h - 6);
    }

    if (tuned || peakLevel > 0.001 || smoothedLevel > 0.001) {
      meterRaf = window.requestAnimationFrame(renderMeterFrame);
    } else {
      meterRaf = null;
    }
  }

  function startMeterLoop() {
    if (!meterRaf) {
      meterRaf = window.requestAnimationFrame(renderMeterFrame);
    }
  }

  // Draw initial idle frame once without keeping 60fps loop alive when untuned
  renderMeterFrame();

  window.addEventListener("pagehide", () => {
    tuned = false;
    stopAll();
  });

  window.addEventListener("pageshow", () => {
    const tuneBtn = document.getElementById("tune");
    if (tuneBtn && !tuned) {
      tuneBtn.textContent = "Tune In";
      tuneBtn.classList.remove("is-tuned");
    }
  });

  window.RadioPlayer = {
    isTuned() {
      return tuned;
    },
    toggleTune() {
      tuned = !tuned;
      if (tuned) {
        ensureAudioContext();
        startMeterLoop();
      } else {
        stopAll();
      }
      return tuned;
    },
    stop() {
      stopAll();
    },
    setVolume(pct) {
      const clamped = Math.max(0, Math.min(100, Number(pct) || 0));
      volume = clamped / 100;
      if (clamped > 0 && muted) muted = false;
      applyVolume();
      return { volume: clamped, muted };
    },
    toggleMute() {
      muted = !muted;
      applyVolume();
      return muted;
    },
    unmuteNow() {
      muted = false;
      ensureAudioContext();
      applyVolume();
      if (ytPlayer && activeKind === "track" && typeof ytPlayer.playVideo === "function") {
        try { ytPlayer.playVideo(); } catch (_) {}
      }
      if (hearBtn) hearBtn.hidden = true;
      return muted;
    },
    sync(onAir, extraDriftSec) {
      if (!tuned) return;
      if (!onAir || onAir.state !== "live" || !onAir.playing) {
        stopAll();
        return;
      }
      const seg = onAir.playing;
      if (seg.id === activeSegId) return;
      seq += 1;
      const mySeq = seq;
      activeSegId = seg.id;
      activeKind = seg.kind;
      const offset = (Number(seg.elapsed) || 0) + Math.max(0, Number(extraDriftSec) || 0);
      startMeterLoop();

      const clearOnError = () => {
        if (mySeq === seq) {
          activeSegId = null;
          activeKind = null;
        }
      };

      if ((seg.kind === "voice" || seg.kind === "spot") && seg.audio_url) {
        playVoice(seg.audio_url, offset, mySeq).catch(clearOnError);
      } else if (seg.kind === "track" && seg.track && seg.track.video) {
        playYouTube(seg.track.video, offset, mySeq).catch(clearOnError);
      } else {
        stopVoice();
        stopYouTube();
      }
    },
  };
})();
