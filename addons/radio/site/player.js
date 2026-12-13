/* Multi-channel audio engine with Web Audio AnalyserNode VU meter + YouTube iframe sync. */
(function () {
  "use strict";

  const VIDEO_RE = /^[A-Za-z0-9_-]{11}$/;
  const VOICE_PATH_RE = /^\/voice\/[A-Za-z0-9_-]{8,80}\.mp3$/;
  const MEDIA_PATH_RE = /^\/media\/[0-9a-f]{64}$/;
  const LED_COUNT = 24;
  const VOICE_FETCH_TIMEOUT_MS = 12000;

  let tuned = false;
  let muted = false;
  let volume = 0.85;
  let activeSegId = null;
  let activeKind = null;
  let activeStageVideoId = null;
  let activeStageYtId = null;
  let vaultVideoMuteOverride = false;
  let vaultLoadedHandler = null;
  let seq = 0;

  let audioCtx = null;
  let gainNode = null;
  let analyser = null;
  let voiceSource = null;
  let voiceData = null;
  let voiceAbort = null;

  let lastSyncOnAir = null;
  let lastSyncAt = 0;
  let lastSyncExtraDrift = 0;

  let ytApiPromise = null;
  let ytInitPromise = null;
  let ytPlayer = null;
  let ytPlaying = false;
  let ytBlockTimer = null;
  let ytRetrySegId = null;
  let ytRetryCount = 0;

  let meterRaf = null;
  let peakLevel = 0;
  let smoothedLevel = 0;

  const canvas = document.getElementById("vu-meter");
  const vuModeEl = document.getElementById("vu-mode");
  const vuDbEl = document.getElementById("vu-db");
  const ytStage = document.getElementById("yt-stage");
  const vaultVideo = document.getElementById("vault-video");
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
    if (voiceAbort) {
      try { voiceAbort.abort(); } catch (_) {}
      voiceAbort = null;
    }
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

  function stopVaultVideo() {
    activeStageVideoId = null;
    vaultVideoMuteOverride = false;
    if (vaultVideo) {
      if (vaultLoadedHandler) {
        try { vaultVideo.removeEventListener("loadedmetadata", vaultLoadedHandler); } catch (_) {}
        vaultLoadedHandler = null;
      }
      try {
        vaultVideo.pause();
        vaultVideo.removeAttribute("src");
        if (typeof vaultVideo.load === "function") vaultVideo.load();
      } catch (_) {}
      vaultVideo.hidden = true;
    }
  }

  function stopAll() {
    seq += 1;
    activeSegId = null;
    activeKind = null;
    activeStageYtId = null;
    lastSyncOnAir = null;
    ytRetrySegId = null;
    ytRetryCount = 0;
    stopVoice();
    stopYouTube();
    stopVaultVideo();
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

  function resetYouTubeMount(p) {
    if (p && typeof p.destroy === "function") {
      try { p.destroy(); } catch (_) {}
    }
    if (ytPlayer === p) {
      ytPlayer = null;
    }
    if (ytStage && !document.getElementById("yt-player")) {
      const mount = document.createElement("div");
      mount.id = "yt-player";
      ytStage.textContent = "";
      ytStage.appendChild(mount);
    }
  }

  function ensureYouTubePlayer() {
    if (ytPlayer) return Promise.resolve(ytPlayer);
    if (ytInitPromise) return ytInitPromise;
    ytInitPromise = loadYouTubeAPI().then((YT) => new Promise((resolve, reject) => {
      let target = document.getElementById("yt-player");
      if (!target && ytStage) {
        target = document.createElement("div");
        target.id = "yt-player";
        ytStage.textContent = "";
        ytStage.appendChild(target);
      }
      if (!target) {
        ytInitPromise = null;
        reject(new Error("Missing yt-player mount"));
        return;
      }
      let settled = false;
      let p = null;
      const initTimer = window.setTimeout(() => {
        if (!settled) {
          settled = true;
          ytInitPromise = null;
          resetYouTubeMount(p);
          reject(new Error("YouTube player ready timed out"));
        }
      }, 10000);

      p = new YT.Player(target, {
        width: "100%",
        height: "100%",
        playerVars: {
          autoplay: 1,
          controls: 1,
          rel: 0,
          modestbranding: 1,
          playsinline: 1,
          origin: window.location.origin,
        },
        events: {
          onReady: () => {
            if (settled) {
              resetYouTubeMount(p);
              return;
            }
            settled = true;
            window.clearTimeout(initTimer);
            ytPlayer = p;
            applyVolume();
            resolve(p);
          },
          onStateChange: (ev) => {
            const isPlaying = ev.data === YT.PlayerState.PLAYING;
            if (isPlaying && (!tuned || activeKind !== "track")) {
              ytPlaying = false;
              try {
                if (typeof p.stopVideo === "function") p.stopVideo();
              } catch (_) {}
              return;
            }
            ytPlaying = isPlaying;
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
            if (ytBlockTimer) {
              window.clearTimeout(ytBlockTimer);
              ytBlockTimer = null;
            }
            if (!settled) {
              settled = true;
              window.clearTimeout(initTimer);
              ytInitPromise = null;
              resetYouTubeMount(p);
              reject(new Error("YouTube player init error"));
              return;
            }
            if (tuned && activeKind === "track" && activeSegId) {
              const failedSegId = activeSegId;
              if (ytRetrySegId !== failedSegId) {
                ytRetrySegId = failedSegId;
                ytRetryCount = 0;
              }
              if (ytRetryCount < 1) {
                ytRetryCount += 1;
                activeSegId = null;
                activeKind = null;
              } else if (hearBtn) {
                hearBtn.hidden = false;
              }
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
    if (vaultVideo) {
      try {
        vaultVideo.volume = volume;
        vaultVideo.muted = muted || vaultVideoMuteOverride;
      } catch (_) {}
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
    if (!VOICE_PATH_RE.test(url) && !MEDIA_PATH_RE.test(url)) return;
    stopYouTube();
    stopVoice();
    const ctx = ensureAudioContext();
    if (!ctx) return;
    const controller = new AbortController();
    voiceAbort = controller;
    const timeoutId = window.setTimeout(() => {
      try { controller.abort(); } catch (_) {}
    }, VOICE_FETCH_TIMEOUT_MS);
    const t0 = performance.now();
    let buf;
    try {
      const resp = await fetch(url, { credentials: "same-origin", signal: controller.signal });
      if (mySeq !== seq || !tuned) return;
      if (!resp.ok) {
        throw new Error(`Voice fetch HTTP ${resp.status}`);
      }
      buf = await resp.arrayBuffer();
    } finally {
      window.clearTimeout(timeoutId);
      if (voiceAbort === controller) {
        voiceAbort = null;
      }
    }
    if (mySeq !== seq || !tuned) return;
    const decoded = await decodeAudioCompat(ctx, buf);
    if (mySeq !== seq || !tuned) return;

    if (ctx.state !== "running") {
      ctx.resume().catch(() => {});
    }
    if (ctx.state !== "running") {
      if (hearBtn) hearBtn.hidden = false;
      if (mySeq === seq) {
        activeSegId = null;
        activeKind = null;
      }
      return;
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
    const t0 = performance.now();
    const p = await ensureYouTubePlayer();
    if (mySeq !== seq || !tuned || activeKind !== "track") return;
    applyVolume();
    const initDrift = (performance.now() - t0) / 1000;
    p.loadVideoById({ videoId, startSeconds: Math.max(0, Math.floor((offsetSec || 0) + initDrift)) });
    if (!muted && typeof p.unMute === "function") {
      p.unMute();
    }
    if (ytBlockTimer) window.clearTimeout(ytBlockTimer);
    ytBlockTimer = window.setTimeout(() => {
      if (mySeq === seq && tuned && activeKind === "track" && !ytPlaying && hearBtn) {
        hearBtn.hidden = false;
      }
    }, 1800);
  }

  function playVaultVideo(stageId, url, offsetSec, muteForSegmentAudio, keepYouTube, force) {
    if (!vaultVideo || !MEDIA_PATH_RE.test(url)) return;
    vaultVideoMuteOverride = Boolean(muteForSegmentAudio);
    if (!force && activeStageVideoId === stageId) {
      try {
        vaultVideo.volume = volume;
        vaultVideo.muted = muted || vaultVideoMuteOverride;
      } catch (_) {}
      return;
    }
    if (!keepYouTube) {
      stopYouTube();
    }
    if (vaultLoadedHandler) {
      try { vaultVideo.removeEventListener("loadedmetadata", vaultLoadedHandler); } catch (_) {}
      vaultLoadedHandler = null;
    }
    activeStageVideoId = stageId;
    vaultVideo.hidden = false;
    vaultVideo.src = url;
    vaultVideo.volume = volume;
    vaultVideo.muted = muted || vaultVideoMuteOverride;
    const seek = Math.max(0, Number(offsetSec) || 0);
    const startPlay = () => {
      if (vaultLoadedHandler === startPlay) {
        vaultLoadedHandler = null;
      }
      if (!tuned || activeStageVideoId !== stageId) return;
      try {
        if (seek > 0 && Number.isFinite(vaultVideo.duration) && seek < vaultVideo.duration - 0.5) {
          vaultVideo.currentTime = seek;
        }
      } catch (_) {}
      const pr = vaultVideo.play();
      if (pr && typeof pr.catch === "function") {
        pr.catch(() => {
          if (tuned && activeStageVideoId === stageId && hearBtn) hearBtn.hidden = false;
        });
      }
    };
    if (vaultVideo.readyState >= 1) {
      startPlay();
    } else {
      vaultLoadedHandler = startPlay;
      vaultVideo.addEventListener("loadedmetadata", startPlay, { once: true });
    }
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
      level = (muted || volume <= 0) ? 0 : Math.max(0.08, volume * 0.72);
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
      const ctx = ensureAudioContext();
      applyVolume();
      if (hearBtn) hearBtn.hidden = true;
      const resync = () => {
        if (!tuned || !lastSyncOnAir || lastSyncOnAir.state !== "live") return;
        if (!lastSyncOnAir.playing && !lastSyncOnAir.stage) return;
        const drift = ((performance.now() - lastSyncAt) / 1000) + lastSyncExtraDrift;
        if (activeStageVideoId && vaultVideo && vaultVideo.paused) {
          activeStageVideoId = null;
        }
        if (activeKind === "track" && ytPlayer && ytPlaying) {
          if (lastSyncOnAir.stage && lastSyncOnAir.stage.visual_kind === "video") {
            window.RadioPlayer.sync(lastSyncOnAir, drift);
          }
          return;
        }
        ytRetrySegId = null;
        ytRetryCount = 0;
        if (activeKind === "track" && activeSegId && ytPlayer && typeof ytPlayer.playVideo === "function") {
          try {
            if (typeof ytPlayer.unMute === "function") ytPlayer.unMute();
            ytPlayer.playVideo();
            return;
          } catch (_) {}
        }
        activeSegId = null;
        activeKind = null;
        activeStageYtId = null;
        window.RadioPlayer.sync(lastSyncOnAir, drift);
      };
      if (ctx && ctx.state !== "running" && typeof ctx.resume === "function") {
        ctx.resume().then(resync, () => {});
      } else {
        resync();
      }
      return muted;
    },
    sync(onAir, extraDriftSec, opts) {
      lastSyncOnAir = onAir || null;
      lastSyncAt = performance.now();
      lastSyncExtraDrift = Math.max(0, Number(extraDriftSec) || 0);
      if (!tuned) return;
      if (!onAir || onAir.state !== "live") {
        stopAll();
        return;
      }
      const seg = onAir.playing || null;
      const stage = onAir.stage || null;
      const force = Boolean(opts && opts.force);
      const segHasVoice = Boolean(
        seg && (seg.kind === "voice" || seg.kind === "spot") && seg.audio_url
        && (VOICE_PATH_RE.test(seg.audio_url) || MEDIA_PATH_RE.test(seg.audio_url))
      );
      const segHasYouTube = Boolean(
        seg && seg.kind === "track" && seg.track && seg.track.video && VIDEO_RE.test(seg.track.video)
      );
      const segHasAudio = segHasVoice || segHasYouTube;
      const stageHasAudio = Boolean(!seg && stage && stage.audio_url && MEDIA_PATH_RE.test(stage.audio_url));
      const stageHasYouTube = Boolean(
        !segHasAudio && !stageHasAudio
        && stage && stage.show_video && stage.video && VIDEO_RE.test(stage.video)
      );
      const muteVaultForExternalAudio = segHasAudio || stageHasAudio || stageHasYouTube;
      const keepYouTube = segHasYouTube || stageHasYouTube;

      if (stage && stage.visual_kind === "video" && stage.visual_url) {
        playVaultVideo(
          stage.id,
          stage.visual_url,
          (Number(stage.elapsed) || 0) + lastSyncExtraDrift,
          muteVaultForExternalAudio,
          keepYouTube,
          force,
        );
      } else {
        stopVaultVideo();
      }

      if (!seg) {
        activeStageYtId = null;
        if (stage && stage.audio_url && MEDIA_PATH_RE.test(stage.audio_url)) {
          const stKey = `stage-audio:${stage.id}`;
          if (!force && stKey === activeSegId) return;
          seq += 1;
          const mySeq = seq;
          activeSegId = stKey;
          activeKind = "stage_audio";
          startMeterLoop();
          playVoice(stage.audio_url, (Number(stage.elapsed) || 0) + lastSyncExtraDrift, mySeq).catch(() => {
            if (mySeq === seq) {
              activeSegId = null;
              activeKind = null;
            }
          });
          return;
        }
        if (stage && stage.show_video && stage.video && VIDEO_RE.test(stage.video)) {
          const ytKey = `stage-yt:${stage.id}`;
          if (!force && ytKey === activeSegId) return;
          seq += 1;
          const mySeq = seq;
          activeSegId = ytKey;
          activeKind = "track";
          startMeterLoop();
          playYouTube(stage.video, (Number(stage.elapsed) || 0) + lastSyncExtraDrift, mySeq).catch(() => {
            if (mySeq === seq) {
              activeSegId = null;
              activeKind = null;
            }
          });
          return;
        }
        stopVoice();
        stopYouTube();
        activeSegId = null;
        activeKind = null;
        return;
      }

      const stageYtKey = (!segHasAudio && stage && stage.show_video && stage.video && VIDEO_RE.test(stage.video))
        ? `${stage.id}:${stage.video}`
        : null;
      if (!force && seg.id === activeSegId && stageYtKey === activeStageYtId) return;
      seq += 1;
      const mySeq = seq;
      activeSegId = seg.id;
      activeKind = seg.kind;
      activeStageYtId = stageYtKey;
      const offset = (Number(seg.elapsed) || 0) + lastSyncExtraDrift;
      startMeterLoop();

      const clearOnError = () => {
        if (mySeq === seq) {
          activeSegId = null;
          activeKind = null;
          activeStageYtId = null;
        }
      };

      if (segHasVoice) {
        playVoice(seg.audio_url, offset, mySeq).catch(clearOnError);
      } else if (segHasYouTube) {
        playYouTube(seg.track.video, offset, mySeq).catch(clearOnError);
      } else if (stageYtKey && stage && stage.video) {
        activeKind = "track";
        playYouTube(stage.video, (Number(stage.elapsed) || 0) + lastSyncExtraDrift, mySeq).catch(clearOnError);
      } else {
        stopVoice();
        stopYouTube();
      }
    },
  };
})();
