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
  let preferred = "auto";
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

  function configure(locale) {
    language = /^ko([_-]|$)/i.test(locale || "") ? 1 : 0;
    const tune = document.getElementById("tune");
    if (tune) tune.textContent = tuneLabel(window.RadioPlayer?.isTuned?.());
    if (!picker) return;
    const caption = document.getElementById("player-caption");
    if (caption) caption.textContent = language ? "재생기" : "Player";
    for (const option of picker.options) {
      if (valid(option.value)) option.textContent = labels[option.value][language];
    }
    picker.value = preferred;
  }

  function select(value) {
    if (!valid(value)) return;
    preferred = value;
    unavailable.clear();
    if (picker) picker.value = preferred;
    try { window.localStorage.setItem(key, preferred); } catch (_) {}
    window.RadioPlayer?.reselect?.();
  }

  function candidate(track, primary, ready) {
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
    return { key: [provider, code, connected].join(":"), provider, track, primary, connected };
  }

  function options(seg, ready) {
    const originals = [seg.track, ...(seg.track.alternatives || [])]
      .map((track, i) => candidate(track, i === 0, ready)).filter(Boolean);
    // A resolved video is another recording choice, so it cannot override
    // an explicit Apple, Spotify or station selection.
    const video = seg.track.fallback_video;
    if (["apple_music", "spotify"].includes(originals[0]?.provider)
        && typeof video === "string" && /^[A-Za-z0-9_-]{11}$/.test(video)
        && !ready.failedFallbackVideos?.[video]
        && !originals.some(item => item.track.video === video)) {
      originals.push({
        ...candidate({ source: "youtube", video }, false, ready), fallbackVideo: true,
        appleSong: preferred === "auto" && originals[0]?.provider === "apple_music" ? seg.track.apple_song : null,
      });
    }
    const station = seg.station_music;
    const pool = originals.filter(item => item.connected);
    // A provider-specific preference also allows its own official embed.
    // Automatic selection avoids sending an unconnected listener to a sign-in screen.
    const favorites = originals.filter(item => item.provider === preferred);
    const fallback = /^\/interval\/[a-f0-9]{64}\.mp3$/.test(station?.audio_url)
      ? [{ key: station.audio_url, provider: "station", track: station, substitute: true }] : [];
    const ordered = preferred === "station"
      ? [...favorites, ...fallback, ...pool, ...originals]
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
      segmentId = seg.id;
      unavailable.clear();
    }
    const choices = options(seg, ready);
    selected = choices[0] || null;
    if (selected) selected.hasNext = choices.some(c => c.key !== selected.key);
    return selected;
  }

  function failed() {
    if (!selected?.hasNext) return false;
    unavailable.add(selected.key);
    return true;
  }

  function reset() {
    segmentId = null;
    selected = null;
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
    status.hidden = !route;
    if (!route) return;
    const title = document.getElementById("np-title");
    const badge = document.getElementById("np-kind");
    const cue = document.getElementById("np-text");
    const planned = seg.title || [seg.track.artist, seg.track.title].filter(Boolean).join(" – ");
    const name = labels[route.provider][language];
    let note;
    if (route.substitute) {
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
    if (status.textContent !== note) status.textContent = note;
  }

  configure(document.documentElement?.lang);
  if (picker) picker.addEventListener("change", () => select(picker.value));
  window.RadioListening = { slot, choose, failed, reset, render, configure, select, tuneLabel };
})();
