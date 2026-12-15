/* Per-receiver playback choices. The station schedule and song history do not change. */
(function () {
  "use strict";

  const key = "masc.radio.player.v1";
  const picker = document.getElementById("preferred-player");
  const status = document.getElementById("listening-status");
  const labels = {
    auto: ["Automatic", "자동 선택"], station: ["Station audio", "방송국 음원"],
    youtube: ["YouTube", "YouTube"], apple_music: ["Apple Music", "Apple Music"],
    spotify: ["Spotify", "Spotify"], soundcloud: ["SoundCloud", "SoundCloud"],
  };
  const valid = value => Object.prototype.hasOwnProperty.call(labels, value);
  let language = 0;
  let stationReady = false;
  let preferred = "auto";
  let pendingSelection = null;
  let segmentId = null;
  let selected = null;
  let unavailable = new Set();

  try {
    const saved = window.localStorage.getItem(key);
    if (valid(saved)) preferred = saved;
  } catch (_) {}

  function tuneLabel(tuned) {
    if (tuned) return language ? "듣기 중지" : "Stop";
    return language ? "방송 듣기" : "Tune In";
  }

  const steps = [
    [
      "Tap Tune In once. Speech and music follow the live channel until you press Stop.",
      "To start with a different player, open Player and choose one. This browser remembers your choice.",
      "Without a subscription, try Station audio. A different instrumental is labeled on screen. Song links are optional.",
    ],
    [
      "‘방송 듣기’를 한 번 누르면 멘트와 음악이 이어져요. ‘원곡 보기’는 누르지 않아도 돼요.",
      "‘재생기’에서 원하는 서비스를 고르면 바로 시작해요. 이 브라우저가 선택을 기억해요.",
      "애플 뮤직이 없으면 ‘방송국 음원’을 골라 보세요. 다른 연주곡이 나올 때는 화면에 제목이 표시돼요.",
    ],
  ];
  const element = id => document.getElementById(id);
  const help = element("listen-help");
  const guide = element("listen-guide");
  const readButton = element("read-guide");
  const choices = new Map();
  let openButton = null;
  let narration = null;

  function localVoice() {
    const lang = language ? "ko" : "en";
    try {
      if (!stationReady || !window.SpeechSynthesisUtterance) return null;
      return window.speechSynthesis?.getVoices().find(v =>
        v.localService && v.lang.toLowerCase().split(/[-_]/)[0] === lang);
    } catch (_) { return null; }
  }

  function refreshReadButton() {
    if (!readButton || guide.hidden) return;
    readButton.hidden = window.RadioPlayer.isTuned()
      || !window.RadioPlayer.outputLevel() || (!narration && !localVoice());
    readButton.textContent = narration
      ? (language ? "안내 중지" : "Stop reading")
      : (language ? "안내 듣기" : "Read aloud");
  }

  function stopReading() {
    if (!narration) return;
    narration = null;
    try { window.speechSynthesis.cancel(); } catch (_) {}
    refreshReadButton();
  }

  function readGuide() {
    if (narration) return stopReading();
    const voice = localVoice();
    if (guide.hidden || !voice || window.RadioPlayer.isTuned()) return;
    const synth = window.speechSynthesis;
    if (synth.speaking || synth.pending) return;

    // Read the visible steps. Each new step picks up volume changes without
    // repeating earlier words. A late event from a cancelled line owns nothing.
    function speak(index) {
      const level = window.RadioPlayer.outputLevel();
      if (!level || index === steps[language].length) return refreshReadButton();
      const line = new window.SpeechSynthesisUtterance(steps[language][index]);
      line.voice = voice;
      line.lang = voice.lang;
      line.volume = level;
      line.onend = () => {
        if (narration !== line) return;
        narration = null;
        speak(index + 1);
      };
      line.onerror = () => {
        if (narration !== line) return;
        narration = null;
        refreshReadButton();
      };
      narration = line;
      refreshReadButton();
      try { synth.speak(line); } catch (_) { line.onerror(); }
    }
    speak(0);
  }

  function closePanel() {
    if (!openButton) return;
    element(openButton.getAttribute("aria-controls")).hidden = true;
    openButton.setAttribute("aria-expanded", "false");
    openButton = null;
    stopReading();
  }

  function updateChoice() {
    if (!picker) return;
    element("player-current").textContent = labels[preferred][language];
    for (const [value, button] of choices) {
      button.textContent = labels[value][language];
      button.setAttribute("aria-pressed", String(value === preferred));
    }
  }

  function updatePlayerHint() {
    element("player-hint").textContent = window.RadioPlayer.isTuned()
      ? (language ? "재생기를 바꿔도 지금 듣는 멘트는 이어져요." : "Changing players keeps the current speech playing.")
      : (language ? "원하는 항목을 누르면 바로 듣기를 시작해요." : "Choose a player to start listening.");
  }

  function configure(locale, ready = true) {
    const tag = typeof locale === "string" ? locale.trim() : "";
    stationReady = ready && Boolean(tag);
    const next = /^ko([_-]|$)/i.test(tag || window.navigator?.language || "") ? 1 : 0;
    if (!stationReady || next !== language) stopReading();
    language = next;
    const tune = element("tune");
    if (tune) tune.textContent = tuneLabel(window.RadioPlayer?.isTuned?.());
    if (!picker) return;
    const controls = element("listen-controls");
    const lang = language ? "ko" : "en";
    // Station polling must not replace the instructions under a reader's cursor.
    if (controls.lang === lang) return refreshReadButton();
    controls.lang = lang;
    element("player-caption").textContent = language ? "재생기" : "Player";
    help.textContent = language ? "듣는 법" : "How to listen";
    updateHear(false);
    const list = element("listen-steps");
    list.textContent = "";
    for (const text of steps[language]) {
      const item = document.createElement("li");
      item.textContent = text;
      list.appendChild(item);
    }
    updateChoice();
    if (openButton === picker) updatePlayerHint();
    refreshReadButton();
  }

  function bindControls(start) {
    if (!picker) return;
    for (const value of Object.keys(labels)) {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "btn-secondary";
      button.dataset.player = value;
      button.addEventListener("click", () => {
        closePanel();
        select(value);
        // Keep the user's activation in this click, even on a first visit.
        if (!window.RadioPlayer.isTuned()) start();
        picker.focus();
      });
      choices.set(value, button);
      element("player-options").appendChild(button);
    }
    updateChoice();
    for (const trigger of [picker, help]) {
      trigger.addEventListener("click", () => {
        const closing = trigger === openButton;
        closePanel();
        if (closing) return;
        openButton = trigger;
        trigger.setAttribute("aria-expanded", "true");
        element(trigger.getAttribute("aria-controls")).hidden = false;
        if (trigger === picker) {
          updatePlayerHint();
          choices.get(preferred).focus();
        } else {
          refreshReadButton();
        }
      });
    }
    element("listen-controls").addEventListener("keydown", event => {
      if (event.key === "Escape" && openButton) {
        openButton.focus();
        closePanel();
      }
    });
    readButton.addEventListener("click", readGuide);
    try { window.speechSynthesis?.addEventListener?.("voiceschanged", refreshReadButton); } catch (_) {}
    window.addEventListener("pagehide", closePanel);
    const onVolume = () => {
      if (!window.RadioPlayer.outputLevel()) stopReading();
      refreshReadButton();
    };
    element("volume").addEventListener("input", onVolume);
    element("mute").addEventListener("click", onVolume);
  }

  function select(value) {
    if (!valid(value)) return;
    preferred = value;
    // A player choice can precede the first fresh poll after tab return.
    pendingSelection = { retry: null, retrySoloist: value === "spotify" };
    unavailable.clear();
    updateChoice();
    try { window.localStorage.setItem(key, preferred); } catch (_) {}
    window.RadioPlayer?.reselect?.();
  }

  function providerKey(provider, code, connected) {
    return [provider, code, connected].join(":");
  }

  function candidate(track, primary, ready) {
    if (!track || typeof track !== "object") return null;
    let provider;
    let code;
    if (/^\/(track\/local:[A-Za-z0-9_-]{8,80}|media\/[0-9a-f]{64})$/.test(track.audio_url)) {
      provider = "station";
      code = track.audio_url;
    } else if (/^[A-Za-z0-9_-]{11}$/.test(track.video || "")) {
      provider = "youtube";
      code = track.video;
    } else if (/^[1-9][0-9]{0,19}$/.test(track.apple_song || "")) {
      provider = "apple_music";
      code = track.apple_song;
    } else if (/^(spotify:track:)?[a-zA-Z0-9]{22}$/.test(track.spotify_id || track.spotify_uri || "")) {
      provider = "spotify";
      code = track.spotify_id || track.spotify_uri;
    } else if (track.soundcloud_url || track.source === "soundcloud") {
      provider = "soundcloud";
      code = track.soundcloud_url || track.url;
    } else {
      return null;
    }
    const connected = provider === "apple_music" ? ready.apple
      : provider === "spotify" ? primary && ready.soloist
      : provider !== "soundcloud";
    return { key: providerKey(provider, code, connected), provider, track, primary, connected };
  }

  function alternatives(track) {
    return Array.isArray(track.alternatives) ? track.alternatives : [];
  }

  function noticeRemaining(musicAfter, resume) {
    return Math.max(0, (musicAfter ?? 0) - (resume?.at ?? 0));
  }

  function options(seg, ready) {
    const primary = candidate(seg.track, true, ready);
    const originals = primary ? [primary] : [];
    // Only the station can declare a second source for this recording.
    for (const track of alternatives(seg.track)) {
      const other = candidate(track, false, ready);
      if (!other || (other.provider === "youtube" && track.source !== "youtube")) continue;
      if (other.provider === "youtube" && ["apple_music", "spotify"].includes(primary?.provider)) {
        other.fallbackVideo = true;
        if (primary.provider === "apple_music" && (preferred === "auto" || preferred === "apple_music")) {
          other.appleSong = seg.track.apple_song;
        }
      }
      originals.push(other);
    }
    const introduced = seg.announced_interval;
    const station = introduced ?? seg.station_music;
    const pool = originals.filter(item => item.connected);
    // A provider-specific preference also allows its own official embed.
    // Automatic selection avoids sending an unconnected listener to a sign-in screen.
    const favorites = originals.filter(item => item.provider === preferred);
    const fallback = [];
    const appleHandoff = preferred === "apple_music" && ready.apple && Boolean(ready.announced);
    if (!station && seg.station_music_pending === true && (preferred === "station" || preferred === "auto" || appleHandoff)) {
      // A cold check can span several polls. Keep an active deck in place
      // while waiting, and never start an embed just to replace it.
      const current = !pendingSelection && (ready.pausedRoute || ready.playingRoute);
      const active = current && (originals.find(item => item.key === current) ||
        (selected?.key === current && (selected.substitute || selected.signal) && selected));
      const usable = preferred === "station" ? favorites
        : [...favorites, ...pool.filter(item => item.provider !== preferred)];
      const choices = active ? [active, ...usable.filter(item => item !== active)] : usable;
      return [...choices.filter(item => !unavailable.has(item.key)),
        { key: "station:checking", provider: "station", checking: true, track: {} }];
    }
    if (/^\/interval\/[a-f0-9]{64}\.mp3$/.test(station?.audio_url)) {
      const after = station.music_after;
      const legacy = !introduced && after === undefined && station.manual_only === undefined;
      const key = legacy ? station.audio_url : station.audio_url + ":" + after;
      const remaining = Number.isFinite(seg.remaining) ? seg.remaining : seg.duration - seg.elapsed;
      const resume = ready.announced?.key === key ? ready.announced : null;
      const announced = introduced && ready.announced !== undefined && Number.isFinite(station.seconds)
        && Number.isFinite(after) && after > 0 && after < station.seconds
        && typeof station.manual_only === "boolean" && (!station.manual_only || preferred === "station");
      const left = remaining - (ready.drift || 0);
      const stationFirst = preferred === "station";
      if (legacy || (announced && left > noticeRemaining(after, resume))) {
        fallback.push({ key, provider: "station", track: station, substitute: true, resume });
      } else if (announced && stationFirst && left > 0) {
        // Keep an equivalent local master ahead of the signal. Never start
        // a provider or skip the spoken credit to fill these last seconds.
        const signal = { key: key + ":signal", provider: "station", signal: true, track: {} };
        // Joining late is different from listening through the end of a
        // working fallback. A deliberate player change still takes effect.
        const playing = !pendingSelection && originals.find(c =>
          c.key === ready.playingRoute || c.key === ready.pausedRoute);
        const local = playing ? [playing, ...favorites.filter(c => c !== playing)] : favorites;
        return [...local, signal].filter(item => !unavailable.has(item.key));
      }
    }
    // An equivalent track can turn up on a later poll. Never interrupt
    // an approved announcement unless the listener changes player.
    const starting = appleHandoff && favorites.some(item =>
      item.key === ready.announced.startingApple && !unavailable.has(item.key));
    const keep = fallback[0]?.resume && !pendingSelection && !starting;
    const ordered = keep ? [...fallback, ...favorites, ...pool, ...originals]
      : preferred === "station" ? [...favorites, ...fallback, ...pool, ...originals]
      : [...favorites, ...pool, ...fallback, ...originals];
    return ordered.filter(item => !unavailable.has(item.key));
  }

  function slot(data) {
    if (data?.playing) return data.playing;
    const stage = data?.stage;
    if (!stage?.track || stage.audio_url) return null;
    return { ...stage, kind: "track", text: stage.subtitle, started_at: stage.started };
  }

  function choose(seg, ready) {
    if (!seg?.track || seg.kind !== "track") {
      reset();
      return null;
    }
    if (segmentId !== seg.id) {
      if (pendingSelection?.retry) pendingSelection = null;
      segmentId = seg.id;
      unavailable.clear();
    }
    // A stalled tab can lose the selector before the station confirms this
    // interval. Check a grant only after binding the live song again.
    if (!pendingSelection && ready.apple && ready.announced?.retryOnReturn) {
      pendingSelection = { retry: ready.announced.retryOnReturn };
    }
    const retry = pendingSelection?.retry;
    if (retry) {
      const current = retry === appleKey(seg);
      if (current) unavailable.delete(retry);
      // Automatic playback still honors a station announcement in progress.
      if (!current || preferred === "auto") pendingSelection = null;
    }
    const choices = options(seg, ready);
    // A delayed provider grant can reorder the same song. Keep the paused
    // player while still available, unless the listener chose another one.
    const paused = !pendingSelection && ready.pausedRoute && choices.find(c => c.key === ready.pausedRoute);
    selected = paused || choices[0] || null;
    if (pendingSelection?.retrySoloist && selected?.provider === "spotify" && selected.connected) {
      selected.retrySoloist = true;
    }
    pendingSelection = null;
    if (selected) {
      const backups = choices.filter(c => c.key !== selected.key);
      selected.hasNext = backups.length > 0;
      // A MusicKit attempt has not yet replaced the last audible file.
      // Only the part of that file's notice still unheard must fit.
      const attemptingApple = selected.provider === "apple_music" && selected.connected;
      selected.required = preferred === "station" ? 0 : backups.reduce((seconds, c) => {
        if (!c.substitute) return 0;
        return Math.min(seconds, noticeRemaining(c.track.music_after, attemptingApple ? c.resume : null));
      }, Infinity);
    }
    return selected;
  }

  function failed(remaining = Infinity, appleSong = null) {
    if (!selected?.hasNext || remaining <= selected.required) return false;
    // Authorization may have completed after choose() selected an embed.
    // Retire the MusicKit route that actually failed.
    unavailable.add(appleSong ? providerKey("apple_music", appleSong, true) : selected.key);
    return true;
  }

  function appleKey(seg) {
    if (!seg?.track || segmentId !== seg.id) return null;
    const tracks = preferred === "apple_music" ? [seg.track, ...alternatives(seg.track)]
      : preferred === "auto" ? [seg.track] : [];
    for (const track of tracks) {
      const route = candidate(track, track === seg.track, { apple: true });
      // In automatic mode only retry a route that actually failed.
      if (route?.provider === "apple_music" &&
          (preferred === "apple_music" || unavailable.has(route.key))) return route.key;
    }
    return null;
  }

  function updateHear(retry) {
    const hear = element("hear");
    if (!hear) return;
    const text = retry ? (language ? "현재 시점에서 다시 재생" : "Retry at live position")
      : (language ? "소리 켜기" : "Unmute Audio");
    if (hear.textContent !== text) hear.textContent = text;
  }

  function reset() {
    updateHear(false);
    segmentId = null;
    selected = null;
    pendingSelection = null;
    unavailable.clear();
    if (status) status.hidden = true;
  }

  function render(seg) {
    if (!status) return;
    const link = document.getElementById("ext-link");
    if (link && !link.hidden && seg?.track) {
      const original = labels[seg.track.source]?.[language];
      if (original) link.textContent = (language ? "원곡 보기 · " : "Song link · ") + original;
    }
    const route = seg?.id === segmentId ? selected : null;
    const youtube = route?.provider === "youtube" ? window.RadioPlayer?.youtubePlayback?.() : null;
    updateHear(youtube === "retry");
    status.hidden = !route;
    if (!route) return;
    const title = document.getElementById("np-title");
    const badge = document.getElementById("np-kind");
    const cue = document.getElementById("np-text");
    const planned = seg.title || [seg.track.artist, seg.track.title].filter(Boolean).join(" – ");
    const name = labels[route.provider][language];
    let note;
    if (route.checking) {
      badge.textContent = language ? "방송국 음원" : "STATION AUDIO";
      note = language ? "방송국 음원을 확인하고 있어요." : "Checking station audio.";
    } else if (route.signal) {
      badge.textContent = language ? "방송국 신호" : "STATION SIGNAL";
      title.textContent = language ? "잠시 후 다음 순서가 이어집니다" : "Joining the next segment";
      cue.hidden = true;
      note = language ? `지금 선곡은 ‘${planned}’입니다.` : `Scheduled song: ${planned}`;
    } else if (route.substitute) {
      badge.textContent = language ? "방송국 연주곡" : "STATION ORIGINAL";
      title.textContent = route.track.title;
      cue.hidden = true;
      note = language ? `‘${planned}’ 대신 방송국 연주곡을 들려드려요.` : `Station music in place of “${planned}”.`;
    } else {
      badge.textContent = (language ? "음악 · " : "MUSIC · ") + name;
      title.textContent = planned;
      cue.hidden = !seg.text;
      note = route.connected
        ? (language ? "다음 멘트와 음악도 자동으로 이어집니다." : "Speech and music continue automatically.")
        : (language ? "이 재생기는 로그인이나 재생 허용이 필요할 수 있어요." : "This player may require sign-in or permission to play.");
    }
    if (route.provider === "spotify" && window.RadioPlayer?.manualSpotify?.(seg.id)) {
      note = language ? "Spotify에서 재생 버튼을 눌러 주세요. 로그인이 필요할 수 있어요. 다음 멘트는 자동으로 이어집니다."
        : "Press Play in Spotify. You may need to sign in. Speech will resume automatically.";
    } else if (youtube === "waiting") {
      note = language ? "YouTube에서 재생을 준비하고 있어요." : "Waiting for YouTube playback.";
    } else if (youtube === "retry") {
      note = language ? "YouTube 재생이 멈췄어요. 다시 시도하거나 재생기를 바꿔 보세요. 다음 멘트는 자동으로 이어집니다."
        : "YouTube playback stopped. Retry or choose a different player. Speech will resume automatically.";
    }
    if (route.provider === "spotify" && window.RadioPlayer?.soloistUncertain?.(seg.id)) {
      note = language ? "이 Mac에서 재생이 시작됐는지 확인할 수 없어요. 소리가 없으면 Sync Spotify를 눌러 주세요."
        : "Playback on this Mac is unconfirmed. If you hear nothing, press Sync Spotify.";
    } else if (route.provider === "spotify" && window.RadioPlayer?.soloistEnded?.(seg.id)) {
      note = language ? "이 Mac의 Soloist 재생이 끝났어요. Spotify에서 재생 버튼을 눌러 주세요. 다음 멘트는 자동으로 이어집니다."
        : "Soloist stopped on this Mac. Press Play in Spotify. Speech will resume automatically.";
    }
    if (status.textContent !== note) status.textContent = note;
  }

  configure(window.navigator?.language || document.documentElement?.lang, false);
  window.RadioListening = {
    slot, choose, failed, reset, render, configure, select, tuneLabel, bindControls, closePanel,
    cancelPendingSelection() { pendingSelection = null; },
    holdOnPause(data) {
      return Boolean(pendingSelection || preferred === "station" || appleKey(slot(data)));
    },
    appleUnavailable(song) { return unavailable.has(providerKey("apple_music", song, true)); },
    appleRetryTarget(data) { return appleKey(slot(data)); },
    retryApple(data, target) {
      if (!target || target !== appleKey(slot(data))) return false;
      pendingSelection = { retry: target };
      return true;
    },
    get prefersStation() { return preferred === "station"; },
    get exhausted() { return !selected && unavailable.size > 0; },
  };
})();
