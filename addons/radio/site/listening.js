/* Per-receiver playback choices share the station clock and preserve the scheduled recording. */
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
  // Remember the last offered slot and its completed keys, never the playlist.
  const fallbackSlots = new Map();
  const MAX_JOIN_SECONDS = 10;
  let awaitingBackup = null;
  let selected = null;
  // The route that took this song from a player that nobody could see.
  let carrier = null;
  let unavailable = new Set();
  // The service that had only a preview of this song for the listener.
  let preview = null;

  function forgetFailures() {
    unavailable.clear();
    preview = null;
  }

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
      "Tap Tune In once. You can listen without Apple Music. Song links are optional.",
      "Open Player and choose Automatic or a service to start. This browser remembers your choice.",
      "If a song needs a sign-in, try Station audio when available. Speech resumes automatically.",
    ],
    [
      "‘방송 듣기’를 한 번 누르세요. 애플 뮤직 없이도 들을 수 있습니다.",
      "‘재생기’에서 ‘자동 선택’이나 원하는 서비스를 고르면 바로 시작합니다. 다음에도 선택을 기억합니다.",
      "로그인이 필요하면 ‘방송국 음원’을 눌러 보세요. 대체곡이 없어도 다음 멘트는 이어집니다.",
    ],
  ];
  const element = id => document.getElementById(id);
  const help = element("listen-help");
  const guide = element("listen-guide");
  const readButton = element("read-guide");
  const choices = new Map();
  let openButton = null;
  let narration = null;

  function localVoices() {
    const lang = language ? "ko" : "en";
    try {
      if (!stationReady || !window.SpeechSynthesisUtterance) return [];
      return window.speechSynthesis?.getVoices().filter(v =>
        v.localService === true && v.lang.toLowerCase().split(/[-_]/)[0] === lang) ?? [];
    } catch (_) { return []; }
  }

  function refreshReadButton() {
    if (!readButton || guide.hidden) return;
    readButton.hidden = window.RadioPlayer.isTuned()
      || !window.RadioPlayer.outputLevel() || (!narration && !localVoices().length);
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
    const [voice] = localVoices();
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
      ? (language ? "재생기를 바꿔도 지금 듣는 멘트는 이어집니다." : "Changing players keeps the current speech playing.")
      : (language ? "원하는 항목을 누르면 바로 듣기를 시작합니다." : "Choose a player to start listening.");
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
    const miniBtn = element("mini-player-btn");
    if (miniBtn) miniBtn.textContent = language ? "미니 플레이어" : "Mini player";
    const dockMiniBtn = element("dock-mini-btn");
    if (dockMiniBtn) dockMiniBtn.textContent = language ? "팝업" : "Pop out";
    const dockCloseBtn = element("dock-close-btn");
    if (dockCloseBtn) dockCloseBtn.textContent = language ? "닫기" : "Undock";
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
    awaitingBackup = null;
    carrier = null;
    forgetFailures();
    updateChoice();
    try { window.localStorage.setItem(key, preferred); } catch (_) {}
    window.RadioPlayer?.reselect?.(true);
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

  function fallbackSlot(seg, channel) {
    const slot = fallbackSlots.get(channel);
    if (slot && slot.id === seg.id) return slot;
    if (!Object.hasOwn(seg, "station_fallback") && seg.station_fallback_pending !== true) return null;
    const fresh = { id: seg.id, completed: false, promos: new Set() };
    // Restore completions only against a live offer. A new tab opened by
    // this page can inherit a copy of its opener's session storage.
    if (channel && typeof seg.id === "string" && seg.id) {
      fresh.storageKey = "masc.radio.fallback.v1:" + channel;
      try {
        if (window.opener && performance.getEntriesByType?.("navigation")?.[0]?.type === "navigate") {
          window.sessionStorage.removeItem(fresh.storageKey);
        } else {
          const saved = JSON.parse(window.sessionStorage.getItem(fresh.storageKey));
          if (saved?.id === seg.id && typeof saved.completed === "boolean"
              && Array.isArray(saved.promos) && saved.promos.every(key => typeof key === "string")) {
            fresh.completed = saved.completed;
            fresh.promos = new Set(saved.promos);
          }
        }
      } catch (_) {}
    }
    fallbackSlots.set(channel, fresh);
    return fresh;
  }

  function listenerPromos(seg, ready, slot, left) {
    if (ready.continuity || !Object.hasOwn(seg, "station_fallback") || !Array.isArray(seg.station_promos)
        || ready.announced === undefined) return [];
    const choices = [];
    const short = [];
    let offered = false;
    for (const track of seg.station_promos) {
      if (typeof track?.audio_url !== "string" || !/^\/interval\/[a-f0-9]{64}\.mp3$/.test(track.audio_url)
          || !Number.isFinite(track.seconds) || track.seconds <= 0 || typeof track.title !== "string") continue;
      offered = true;
      const key = "promo:" + track.audio_url;
      if (slot.promos.has(key)) continue;
      const resume = ready.announced?.key === key ? ready.announced : null;
      if (left > noticeRemaining(track.seconds, resume)) {
        const pool = track.seconds <= MAX_JOIN_SECONDS ? short : choices;
        pool.push({ key, track, resume, provider: "station", substitute: true, promo: true, once: true });
      }
    }
    // Save shorter features for the tail. A final ident needs no additional recording.
    if (offered && left > 0 && left <= MAX_JOIN_SECONDS) {
      short.push({ key: "station:join", provider: "station", signal: true, once: true, track: {} });
    }
    return choices.concat(short);
  }

  // Only a listener who chose YouTube waits for the frame. For any other
  // choice the video is a stand-in for a recording that service lacks.
  function skipVideo(ready) {
    return preferred !== "youtube" && !ready.pausedRoute && ready.videoVisible?.() === false;
  }

  // In a window that nobody can see, the service that the listener chose can
  // be silent. YouTube stops there, and a browser loads no sound for another
  // service's card that opens there. A card that already sounded plays on.
  function isHeldBack(item, ready) {
    if (!item || item.key === ready.pausedRoute || ready.cardVisible?.(item.provider) !== false) return false;
    if (item.provider === "youtube") return preferred === "youtube";
    return item.connected === false && ![ready.playingRoute, ready.heardRoute].includes(item.key);
  }

  function autoRank(item) {
    if (!item.connected) return 4;
    if (item.provider === "apple_music") return 0;
    if (item.provider === "spotify") return 1;
    if (item.primary) return 2;
    if (item.provider === "station") return 3;
    return 4;
  }

  function options(seg, ready) {
    const primary = candidate(seg.track, true, ready);
    const originals = primary ? [primary] : [];
    // Only the station or the host who picked this song can name another source for it.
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
    // A null offer can mean a speech-only slot or an exhausted music pool.
    // A pending check can still supply a recording.
    const slot = fallbackSlot(seg, ready.channel);
    const completed = slot?.completed;
    const remaining = Number.isFinite(seg.remaining) ? seg.remaining : seg.duration - seg.elapsed;
    const left = remaining - (ready.drift || 0);
    // The relay carries the song clock without a new offer. Like an ongoing
    // check it can keep the playing deck, never issue another file.
    // The master may have finished before the current feature started.
    const promoKey = ready.announced?.promoKey;
    const deckFinished = promoKey ? slot?.promos.has(promoKey) : completed;
    const pending = seg.station_fallback_pending === true || (ready.relayFallback && !deckFinished)
      || (ready.relaySignal && left > 0 && left <= MAX_JOIN_SECONDS);
    const once = pending || Object.hasOwn(seg, "station_fallback") || (ready.continuity && slot !== null);
    const introduced = once ? !ready.continuity && seg.station_fallback : seg.announced_interval;
    const station = once ? introduced : introduced ?? seg.station_music;
    const pool = originals.filter(item => item.connected);
    if (preferred === "auto") pool.sort((a, b) => autoRank(a) - autoRank(b));
    // A finished station master cannot be replayed. A later idle video
    // can still have a different, unheard feature or original copy to try.
    const retry = ready.deferredVideo && preferred === "auto" && !pendingSelection
      && (ready.idleBackup || (once && !completed)) && !ready.continuity && unavailable.has(ready.deferredVideo)
      && pool.find(item => item.key === ready.deferredVideo);
    // A provider-specific preference also allows its own official embed.
    // Automatic selection avoids sending an unconnected listener to a sign-in screen.
    const favorites = originals.filter(item => item.provider === preferred);
    const canCheckApple = ready.checkApple && originals.some(item => item.provider === "apple_music");
    // Probe an existing MusicKit grant whenever available (visible or hidden)
    // before falling back to YouTube or offering a substitute.
    const checkApple = available => canCheckApple && preferred !== "youtube" && (available.length
      ? available.every(item => item.provider === "youtube")
      : once);
    const probe = { key: "station:apple", provider: "station", checking: true, checkApple: true, track: {} };
    const fallback = [];
    const appleHandoff = preferred === "apple_music" && ready.apple && Boolean(ready.announced);
    if (pending || (!station && seg.station_music_pending === true &&
        (preferred === "station" || preferred === "auto" || appleHandoff))) {
      // A cold check can span several polls. Keep an active deck in place
      // while waiting, and never start an embed just to replace it.
      const current = !pendingSelection && (ready.pausedRoute || ready.playingRoute);
      const active = current && (originals.find(item => item.key === current) ||
        (selected?.key === current && (selected.substitute || selected.signal) && selected));
      const usable = !once && preferred === "station" ? favorites
        : [...favorites, ...pool.filter(item => item.provider !== preferred)];
      const choices = active ? [active, ...usable.filter(item => item !== active)] : usable;
      const available = choices.filter(item => !unavailable.has(item.key));
      if (!ready.announced && checkApple(available)) return [probe];
      const checking = { key: "station:checking", provider: "station", checking: true,
        pendingFallback: pending, track: {} };
      return retry ? [...available, retry, checking] : [...available, checking];
    }
    if (/^\/interval\/[a-f0-9]{64}\.mp3$/.test(station?.audio_url) &&
        (!once || (station.manual_only === false && !completed))) {
      const after = station.music_after;
      const legacy = !introduced && after === undefined && station.manual_only === undefined;
      const key = legacy ? station.audio_url : station.audio_url + ":" + after;
      const resume = ready.announced?.key === key ? ready.announced : null;
      const announced = introduced && ready.announced !== undefined && Number.isFinite(station.seconds)
        && Number.isFinite(after) && after > 0 && after < station.seconds
        && typeof station.manual_only === "boolean" && (!station.manual_only || preferred === "station");
      const stationFirst = !once && preferred === "station";
      if (legacy || (announced && left > noticeRemaining(after, resume))) {
        fallback.push({ key, provider: "station", track: station, substitute: true, resume, once });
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
    const originalNow = [...favorites, ...pool.filter(item => item.provider !== preferred)]
      .filter(item => !unavailable.has(item.key));
    const hasPlayableOriginal = originalNow.some(item =>
      item.provider !== "youtube" || ready.videoVisible?.() !== false
    );
    const keep = fallback[0]?.resume && !pendingSelection && !starting
      && (preferred === "station" || !hasPlayableOriginal);
    if (once) {
      // Honour an explicit service choice and try every connected rendition
      // before the substitution. Never fall through to a login card in Auto.
      const available = originalNow;
      // A new fallback offer does not mean the original failed. Keep a
      // confirmed embed while the station still lists that exact recording.
      const current = ready.pausedRoute || ready.playingRoute;
      if (preferred === "auto" && !pendingSelection && current) {
        const widget = originals.find(item => !item.connected && item.key === current);
        if (widget && !unavailable.has(widget.key)) available.unshift(widget);
      }
      const permitted = fallback.filter(item => !unavailable.has(item.key));
      const features = listenerPromos(seg, ready, slot, left).filter(item => !unavailable.has(item.key));
      const airing = !pendingSelection && features.find(item => item.promo && item.resume);
      const wait = { key: "station:waiting", provider: "station", waiting: true, track: {} };
      const tail = [...features, wait];
      // Let the chosen feature play through. Once heard or failed, retry
      // the original before spending a newly available station recording.
      if (retry && ready.idleBackup && (slot.promos.has(ready.idleBackup) || unavailable.has(ready.idleBackup))) {
        available.push(retry);
      } else if (retry) tail.splice(tail[0].key === ready.idleBackup ? 1 : 0, 0, retry);
      if (airing) return [airing, ...available, ...permitted, ...tail.filter(item => item !== airing)];
      if (keep) return [...permitted, ...available, ...tail];
      if (checkApple(available)) return [probe];
      return [...available, ...permitted, ...tail];
    }
    // An original-only request may declare the same recording on Apple.
    // Restore that grant without converting the request into a station slot.
    const available = pool.filter(item => !unavailable.has(item.key));
    if (canCheckApple && !ready.announced && checkApple(available)) {
      return [probe];
    }
    // The origin can withdraw the entire station offer while the replacement
    // loads. Only recordings still declared on this fresh slot are eligible.
    if (retry) return [...available, retry];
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
      awaitingBackup = null;
      carrier = null;
      forgetFailures();
      // A resumed feature still owns its failed video until the next origin poll.
      if (ready.deferredVideo && !pendingSelection) unavailable.add(ready.deferredVideo);
    }
    // A stalled tab can lose the selector before the station confirms this
    // interval. Check a grant only after binding the live song again.
    if (!pendingSelection && ready.apple && ready.announced?.retryOnReturn) {
      pendingSelection = { retry: ready.announced.retryOnReturn };
    }
    const retry = pendingSelection?.retry;
    if (retry) {
      const current = retry === appleKey(seg);
      if (current) {
        unavailable.delete(retry);
        if (preview === "apple_music") preview = null;
      }
      // Automatic playback still honors a station announcement in progress.
      if (!current || preferred === "auto") pendingSelection = null;
    }
    let choices = options(seg, ready);
    // Occlusion and scrolling are not playback failures. Switch away from YouTube
    // or a silent card only for a real connected same-song provider or an Apple grant probe;
    // never hijack to a station substitute or promo while waiting for view.
    const heldBack = isHeldBack(choices[0], ready);
    let handedOver = false;
    if ((choices[0]?.provider === "youtube" && skipVideo(ready)) || heldBack) {
      const audio = choices.filter(c => c.provider !== "youtube"
        && !c.substitute && !c.promo && !c.signal
        && (c.connected || c.checkApple));
      if (audio.length) {
        choices = audio;
        handedOver = heldBack;
      }
    }
    // The player that took the song behind other windows finishes it, also
    // after a mute. The listener's own service returns with the next song.
    const carrying = choices.find(c => c.connected && c.key === carrier);
    if (carrying) choices = [carrying, ...choices.filter(c => c !== carrying)];
    else if (handedOver && choices[0].connected) carrier = choices[0].key;
    if (awaitingBackup && ready.playingRoute === awaitingBackup) awaitingBackup = null;
    if (awaitingBackup && choices.some(c => c.key !== awaitingBackup && !c.checking && !c.waiting)) {
      unavailable.add(awaitingBackup);
      choices = choices.filter(c => c.key !== awaitingBackup);
      awaitingBackup = null;
    }
    // A delayed provider grant can reorder the same song. Keep the paused
    // player while still available, unless the listener chose another one.
    const paused = !pendingSelection && ready.pausedRoute && choices.find(c => c.key === ready.pausedRoute);
    selected = paused || choices[0] || null;
    if (pendingSelection?.retrySoloist && selected?.provider === "spotify" && selected.connected) {
      selected.retrySoloist = true;
    }
    pendingSelection = null;
    if (selected) {
      if (selected.key === ready.deferredVideo) unavailable.delete(selected.key);
      const others = choices.filter(c => c.key !== selected.key);
      // A successful local start consumes the deferred retry before the
      // next poll. It cannot make a later, too-long notice fit.
      const backups = others.filter(c => !c.waiting && !c.pendingFallback && c.key !== ready.deferredVideo);
      // A waiting card, a short joining signal or a substitution must never
      // shorten the original's startup window. The next feature must fit whole.
      const next = others[0];
      if (selected.provider === "youtube" && Object.hasOwn(seg, "station_fallback")
          && !seg.station_fallback_pending && !ready.continuity) {
        if (next?.promo) {
          // The first feature may no longer fit when the startup timer
          // fires. Keep the station order and the key for the actual retry.
          selected.idleBackups = others.filter(c => c.promo)
            .map(c => ({ key: c.key, seconds: c.track.seconds, bus: "station" }));
        } else if (next?.connected && next.provider !== "youtube") {
          selected.idleBackups = [{ key: next.key, seconds: 0, bus: "music" }];
        }
      }
      selected.startupVideo = others.find(c => c.key === ready.deferredVideo)?.key;
      selected.hasNext = backups.length > 0;
      selected.canWait = others.some(c => c.waiting || c.pendingFallback);
      selected.pendingBackup = others.some(c => c.pendingFallback);
      // A MusicKit attempt has not yet replaced the last audible file.
      // Only the part of that file's notice still unheard must fit.
      const attemptingApple = selected.provider === "apple_music" && selected.connected;
      selected.required = preferred === "station" ? 0 : backups.reduce((seconds, c) => {
        if (!c.substitute) return 0;
        const required = c.promo ? c.track.seconds : c.track.music_after;
        return Math.min(seconds, noticeRemaining(required, attemptingApple ? c.resume : null));
      }, Infinity);
    }
    return selected;
  }

  function hasBackup(remaining) {
    return Boolean(selected?.hasNext && remaining > selected.required);
  }

  function failed(remaining = Infinity, appleSong = null, terminal = false, deferredVideo = null) {
    if (!selected) return false;
    // A later poll can withdraw the video while the same file is loading.
    const retry = deferredVideo && selected.startupVideo === deferredVideo;
    // A waiting message cannot play a song. Retain an actionable retry
    // until there is a real backup, a firm refusal or the end of the file.
    if (!hasBackup(remaining) && !retry && !(selected.canWait && (terminal || selected.once))) {
      if (selected.pendingBackup) awaitingBackup = selected.key;
      return false;
    }
    // Authorization may have completed after choose() selected an embed.
    // Retire the MusicKit route that actually failed.
    unavailable.add(appleSong ? providerKey("apple_music", appleSong, true) : selected.key);
    return true;
  }

  function appleKey(seg) {
    if (!seg?.track || segmentId !== seg.id) return null;
    const tracks = (preferred === "apple_music" || preferred === "auto")
      ? [seg.track, ...alternatives(seg.track)] : [];
    for (const track of tracks) {
      const route = candidate(track, track === seg.track, { apple: true });
      if (route?.provider === "apple_music") return route.key;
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
    carrier = null;
    pendingSelection = null;
    forgetFailures();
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
    const apple = route?.provider === "apple_music" ? window.RadioPlayer?.appleStopped?.() : null;
    const loading = (youtube === "waiting" || route?.provider === "apple_music")
      && window.RadioPlayer?.songLoading?.() === true;
    updateHear(youtube === "retry");
    status.hidden = !route;
    if (!route) return;
    const title = document.getElementById("np-title");
    const badge = document.getElementById("np-kind");
    const cue = document.getElementById("np-text");
    const planned = seg.title || [seg.track.artist, seg.track.title].filter(Boolean).join(" – ");
    const name = labels[route.provider][language];
    let note;
    if (route.waiting) {
      badge.textContent = language ? "방송국 안내" : "STATION";
      title.textContent = language ? "방송 준비 중" : "Waiting for the next segment";
      cue.hidden = true;
      note = language ? `지금 선곡은 ‘${planned}’입니다. 다음 순서가 자동으로 이어집니다.`
        : `Scheduled song: ${planned}. The next segment will start automatically.`;
    } else if (route.checking) {
      badge.textContent = language ? "방송국 음원" : "STATION AUDIO";
      note = language ? "방송국 음원을 확인하고 있습니다." : "Checking station audio.";
    } else if (route.signal) {
      badge.textContent = language ? "방송국 신호" : "STATION SIGNAL";
      title.textContent = language ? "잠시 후 다음 순서가 이어집니다" : "Joining the next segment";
      cue.hidden = true;
      note = language ? `지금 선곡은 ‘${planned}’입니다.` : `Scheduled song: ${planned}`;
    } else if (route.promo) {
      badge.textContent = language ? "방송국 코너" : "STATION FEATURE";
      title.textContent = route.track.title;
      cue.hidden = true;
      note = language ? `‘${planned}’ 시간에 듣는 짧은 코너입니다. 다음 순서로 자동 연결됩니다.`
        : `A short feature during “${planned}”. The next segment starts automatically.`;
    } else if (route.substitute) {
      badge.textContent = language ? "방송국 연주곡" : "STATION ORIGINAL";
      title.textContent = route.track.title;
      cue.hidden = true;
      note = language ? `‘${planned}’ 대신 방송국 연주곡을 들려드립니다.` : `Station music in place of “${planned}”.`;
    } else {
      badge.textContent = (language ? "음악 · " : "MUSIC · ") + name;
      title.textContent = planned;
      cue.hidden = !seg.text;
      note = route.connected
        ? (language ? "다음 멘트와 음악도 자동으로 이어집니다." : "Speech and music continue automatically.")
        : (language ? "이 재생기는 로그인이나 재생 허용이 필요할 수 있습니다." : "This player may require sign-in or permission to play.");
    }
    if (route.provider === "spotify" && window.RadioPlayer?.manualSpotify?.(seg.id)) {
      note = language ? "Spotify에서 재생 버튼을 눌러 주세요. 로그인이 필요할 수 있습니다. 다음 멘트는 자동으로 이어집니다."
        : "Press Play in Spotify. You may need to sign in. Speech will resume automatically.";
    } else if (youtube === "offscreen") {
      note = language ? "YouTube 영상이 화면에 보이면 현재 방송 시점부터 재생합니다."
        : "Bring the YouTube player into view to join the song at its live position.";
    } else if (apple === "elsewhere") {
      note = language ? "다른 탭에서 Apple Music을 쓰고 있습니다. ‘소리 켜기’를 누르면 이 탭에서 듣습니다."
        : "Another tab has Apple Music. Press Unmute Audio to listen in this one.";
    } else if (apple === "paused") {
      note = language ? "재생이 멈췄습니다. ‘소리 켜기’를 누르면 지금 방송 시점부터 이어집니다."
        : "Playback stopped. Press Unmute Audio to rejoin the song live.";
    } else if (loading) {
      note = language ? "곡을 불러오고 있습니다." : "Loading the song.";
    } else if (youtube === "waiting") {
      note = language ? "YouTube에서 재생을 준비하고 있습니다." : "Waiting for YouTube playback.";
    } else if (youtube === "retry") {
      note = language ? "YouTube 재생이 멈췄습니다. 다시 시도하거나 재생기를 바꿔 보세요. 다음 멘트는 자동으로 이어집니다."
        : "YouTube playback stopped. Retry or choose a different player. Speech will resume automatically.";
    } else if (preview && !route.waiting && !route.checking) {
      const service = labels[preview][language];
      const rest = route.provider !== preview ? note
        : language ? "다음 멘트는 자동으로 이어집니다." : "Speech will resume automatically.";
      note = (language ? `${service}에서는 30초 미리듣기만 됩니다. 로그인과 구독을 확인해 주세요. `
        : `${service} has only a 30-second preview for you. Check your sign-in and subscription. `) + rest;
    } else if (route.provider === "apple_music" && !route.connected
        && element("apple-connect-btn")?.hidden === false) {
      note = language ? "‘Apple Music 연결’을 누르고 구독 중인 계정으로 로그인하면 곡 전체를 들을 수 있습니다. 다음 멘트는 자동으로 이어집니다."
        : "Press Connect Apple Music and sign in with your subscription to hear the whole song. Speech will resume automatically.";
    }
    if (route.provider === "spotify" && window.RadioPlayer?.soloistUncertain?.(seg.id)) {
      note = language ? "이 Mac에서 재생이 시작됐는지 확인할 수 없습니다. 소리가 없으면 Sync Spotify를 눌러 주세요."
        : "Playback on this Mac is unconfirmed. If you hear nothing, press Sync Spotify.";
    } else if (route.provider === "spotify" && window.RadioPlayer?.soloistEnded?.(seg.id)) {
      note = language ? "이 Mac의 Soloist 재생이 끝났습니다. Spotify에서 재생 버튼을 눌러 주세요. 다음 멘트는 자동으로 이어집니다."
        : "Soloist stopped on this Mac. Press Play in Spotify. Speech will resume automatically.";
    }
    status.classList?.toggle("is-loading", loading);
    if (status.textContent !== note) status.textContent = note;
  }

  configure(window.navigator?.language || document.documentElement?.lang, false);
  window.RadioListening = {
    slot, choose, failed, reset, render, configure, select, tuneLabel, bindControls, closePanel, localVoices,
    canSwitchAutomatically(remaining) {
      return preferred === "auto" && !pendingSelection && hasBackup(remaining);
    },
    idleVideoBackup(key, remaining) {
      if (preferred !== "auto" || pendingSelection || selected?.provider !== "youtube"
          || selected.key !== key || !hasBackup(remaining)) return null;
      return selected.idleBackups?.find(backup => remaining > backup.seconds) ?? null;
    },
    completeFallback(channel, id, promoKey) {
      // Losing the live feed clears the selector, not a completed recording.
      // A new scheduled segment has a distinct ID.
      const slot = fallbackSlots.get(channel);
      if (!slot || slot.id !== id) return;
      if (promoKey) slot.promos.add(promoKey);
      else slot.completed = true;
      if (slot.storageKey) {
        try {
          window.sessionStorage.setItem(slot.storageKey, JSON.stringify({
            id, completed: slot.completed, promos: [...slot.promos],
          }));
        } catch (_) {} // Storage can be unavailable. The current page still remembers.
      }
    },
    cancelPendingSelection() { pendingSelection = null; },
    holdOnPause(data) {
      return Boolean(pendingSelection || preferred === "station" || appleKey(slot(data)));
    },
    previewed(provider) { preview = provider; },
    appleUnavailable(song) { return unavailable.has(providerKey("apple_music", song, true)); },
    appleRetryTarget(data) { return appleKey(slot(data)); },
    retryApple(data, target) {
      if (!target || target !== appleKey(slot(data))) return false;
      pendingSelection = { retry: target };
      return true;
    },
    get prefersStation() { return preferred === "station"; },
    get preferred() { return preferred; },
    get connected() { return Boolean(selected?.connected); },
    get isKorean() { return language === 1; },
    get exhausted() { return !selected && unavailable.size > 0; },
  };
})();
