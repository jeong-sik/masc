/* Multi-channel station controller: channel switcher (?ch=), race-safe polling, discovery, requests. */
(function () {
  "use strict";

  const VIDEO_RE = /^[A-Za-z0-9_-]{11}$/;
  const SLUG_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
  const MEDIA_PATH_RE = /^\/media\/[0-9a-f]{64}$/;
  const PLAYLIST_PAGE_SIZE = 20;
  const SCRIPT_PAGE_SIZE = 20;
  const SCRIPT_WINDOW_SIZE = 200;
  const ON_AIR_FAIL_STOP_THRESHOLD = 2;
  const ON_AIR_TIMEOUT_MS = 12000;

  const params = new URLSearchParams(window.location.search);
  const isMiniPopup = params.get("mini") === "1";
  if (isMiniPopup) {
    document.body?.classList?.add?.("is-mini");
    window.RadioPlayer?.setMiniMode?.(true);
  }
  let activeChannel = (params.get("ch") && SLUG_RE.test(params.get("ch"))) ? params.get("ch") : "";
  let liveRoom = null;
  let voiceDraftChannel = null;
  let stationCapabilities = { stage: false, apple_music: false, spotify_soloist: false, local_channel: null };
  let stationCountry = "us";
  // Operator-only listener counts. A new key per page load: a tab opened from
  // this one may copy its session storage, and two tabs must not share a key.
  // The key is made on the first report, so a station without counts never makes one.
  let listenerKey = null;
  let listenerPeriod = null;
  let listenerTimer = null;
  let listenerReported = false;
  let channelSeq = 0;
  let onAirSeq = 0;
  let stationSeq = 0;
  const recentTracks = { request: null, failure: null };
  const olderTracks = { request: null, failure: null };
  let scriptRequest = null;
  let discoverSeq = 0;
  let activeAbort = null;
  const onAirReads = new Set();
  // The player can defer a handover. Keep the original request time with
  // each snapshot so a late reply or a deferred paint cannot extend a cue.
  const pictureReads = new WeakMap();
  let stationAbort = null;
  let onAirFailures = 0;
  let currentSlotStart = null;
  // The receiver may still be playing the previous voice as the station moves on.
  let latestSnapshot = null;
  let lastOnAir = null;
  let activeDial = null;
  let lastOnAirReceivedAt = 0;
  let lastPlayingSegId = null;
  let lastShowsKey = "";
  let playlistItems = [];
  let playlistNextBefore = null;
  let scriptItems = [];
  let scriptCursor = null;
  let browsingOlderScripts = false;
  let scriptFilter = "all";
  let discoverTimer = null;
  let handoverTimer = null;
  let sseSource = null;
  let sseOpen = false;
  let sseChannel = null;
  let sseReconnectTimer = null;
  let sseReconnectDelay = 1500;
  let sseRefreshTimer = null;
  let ssePlaylistPending = false;
  let sseAirPending = false;
  let pageSuspended = false;
  let reactionPushSeq = 0;

  function renderReactions(r) {
    $("rc-enjoy").textContent = String(r.enjoy || 0);
    $("rc-music").textContent = String(r.music || 0);
    $("rc-talk").textContent = String(r.talk || 0);
  }

  function syncSseUi(mode) {
    const pill = $("sse-pill");
    const label = $("sse-state");
    if (!pill || !label) return;
    pill.hidden = false;
    pill.classList.toggle("is-connected", mode === "connected");
    pill.classList.toggle("is-polling", mode === "polling");
    pill.classList.toggle("is-reconnecting", mode === "reconnecting");
    label.textContent = mode === "connected"
      ? requestText("LIVE PUSH", "바로 반영")
      : (mode === "reconnecting" ? requestText("RECONNECT", "다시 연결 중") : requestText("POLLING", "3초마다 확인"));
  }

  function closeEvents() {
    sseOpen = false;
    sseChannel = null;
    ssePlaylistPending = false;
    if (sseReconnectTimer) {
      window.clearTimeout(sseReconnectTimer);
      sseReconnectTimer = null;
    }
    if (sseRefreshTimer) {
      window.clearTimeout(sseRefreshTimer);
      sseRefreshTimer = null;
    }
    if (sseSource) {
      try { sseSource.close(); } catch (_) {}
      sseSource = null;
    }
  }

  function scheduleSseRefresh(mySeq, reason, programmeMusic = false) {
    if (reason === "segment_start" || reason === "segment_end") ssePlaylistPending = true;
    // Queue and buffer updates leave the current audio valid. An actual
    // handoff or control change still invalidates every earlier snapshot.
    if (!["station_buffer", "interval_ready", "panel_backchannel", "panel_reply", "speak", "play_track"].includes(reason)) {
      cancelAirReads();
    }
    const musicCut = programmeMusic || reason === "music_exit"
      || (lastOnAir?.playing?.programme_music && (reason === "segment_start" || reason === "segment_end"));
    const hiddenTransition = document.visibilityState === "hidden"
      && (reason === "segment_start" || reason === "segment_end");
    const immediate = musicCut || hiddenTransition;
    if (sseRefreshTimer && !immediate) return;
    if (sseRefreshTimer) window.clearTimeout(sseRefreshTimer);
    if (immediate) {
      sseRefreshTimer = null;
      if (mySeq !== channelSeq) return;
      refreshOnAir({ scheduled: true, cue: true, segmentCue: ssePlaylistPending });
      if (ssePlaylistPending) {
        ssePlaylistPending = false;
        refreshPlaylist(null);
      }
      return;
    }
    sseRefreshTimer = window.setTimeout(() => {
      sseRefreshTimer = null;
      if (mySeq !== channelSeq) return;
      refreshOnAir({ scheduled: true, cue: true, segmentCue: ssePlaylistPending });
      if (ssePlaylistPending) {
        ssePlaylistPending = false;
        refreshPlaylist(null);
      }
    }, 150);
  }

  function connectEvents() {
    if (typeof window.EventSource !== "function") {
      syncSseUi("polling");
      return;
    }
    const chKey = activeChannel || "";
    if (sseSource && sseChannel === chKey && sseSource.readyState !== 2) return;
    closeEvents();
    const mySeq = channelSeq;
    const qs = channelQuery();
    try {
      const es = new window.EventSource(`/events${qs ? "?" + qs : ""}`);
      sseSource = es;
      sseChannel = chKey;
      es.addEventListener("hello", () => {
        if (mySeq !== channelSeq || sseSource !== es) return;
        sseOpen = true;
        sseReconnectDelay = 1500;
        syncSseUi("connected");
        // The producer may already have started a new item while we were
        // hearing a station break. It won't send that start event again.
        if (latestSnapshot?.data?.continuity) {
          scheduleSseRefresh(mySeq, "receiver_rejoined");
          refreshStation();
        }
      });
      es.addEventListener("open", () => {
        if (mySeq !== channelSeq || sseSource !== es) return;
        sseOpen = true;
        sseReconnectDelay = 1500;
        syncSseUi("connected");
      });
      es.addEventListener("error", () => {
        if (sseSource !== es) return;
        sseOpen = false;
        syncSseUi("reconnecting");
        if (es.readyState === 2) {
          closeEvents();
          const delay = sseReconnectDelay;
          sseReconnectDelay = Math.min(30000, Math.round(sseReconnectDelay * 1.8));
          sseReconnectTimer = window.setTimeout(() => {
            sseReconnectTimer = null;
            if (mySeq !== channelSeq) return;
            connectEvents();
          }, delay);
        }
      });
      es.addEventListener("cue", (ev) => {
        if (mySeq !== channelSeq || sseSource !== es) return;
        sseOpen = true;
        let parsed = null;
        try {
          parsed = JSON.parse(ev.data || "{}");
        } catch (_) {}
        const category = parsed && typeof parsed.category === "string" ? parsed.category : "playback";
        const reason = parsed && typeof parsed.reason === "string" ? parsed.reason : "";
        if (category === "reaction" && parsed && parsed.reactions && typeof parsed.reactions === "object") {
          reactionPushSeq += 1;
          renderReactions(parsed.reactions);
          return;
        }
        // The next beat can arrive before a round trip to /on-air.
        // Cut only a matching deck. A poll still owns the next speaker.
        if (reason === "music_exit") window.RadioPlayer?.musicExit?.(parsed);
        scheduleSseRefresh(mySeq, reason, parsed?.programme_music === true);
        if (category === "config") {
          refreshStation();
        }
      });
    } catch (_) {
      closeEvents();
    }
  }

  const $ = (id) => document.getElementById(id);

  const reportDialog = $("video-booth")?.shadowRoot?.getElementById("report-dialog") || $("report-dialog");
  const report = window.RadioReport && window.RadioPlayer && reportDialog
    ? window.RadioReport.create({
        dialog: reportDialog, frame: $("report-frame"), heading: $("report-heading"),
        back: $("report-back"), replay: $("report-replay"), message: $("report-message"), load: window.RadioProviders.youTube,
        readyMs: window.RadioProviders.readyMs, level: window.RadioPlayer.reportLevel,
        frameVisible: window.RadioPlayer.frameVisible, loaded: window.RadioYouTube.loadedFraction,
        suspend() {
          window.RadioListening?.closePanel();
          $("report-back").textContent = window.RadioPlayer.isTuned() ? "생방송으로 돌아가기" : "영상 닫기";
          window.RadioPlayer.suspendForReport();
        },
        resume() {
          if (pageSuspended) return;
          window.RadioPlayer.onVisible();
          return refreshOnAir();
        },
      }) : null;
  if (report) window.RadioReport.session = report;

  let reportRequest = 0;
  async function openReport(cue) {
    const request = ++reportRequest;
    const seq = channelSeq;
    const prior = latestSnapshot;
    await refreshOnAir();
    if (!report || request !== reportRequest || seq !== channelSeq || pageSuspended) return;
    const current = latestSnapshot?.data.report_excerpt;
    if (prior !== latestSnapshot && current && current.segment_id === cue?.segment_id) report.open(current);
    else $("report-message").textContent = "현재 방송에서 이 구간을 확인할 수 없습니다.";
  }
  if (report) $("open-report").addEventListener("click", () => openReport(lastOnAir?.report_excerpt));

  function safeHttpsUrl(raw) {
    if (typeof raw !== "string") return null;
    try {
      const u = new URL(raw);
      return u.protocol === "https:" ? u.href : null;
    } catch (_) {
      return null;
    }
  }

  function formatTime(sec) {
    const s = Math.max(0, Math.floor(sec || 0));
    const m = Math.floor(s / 60);
    const r = s % 60;
    return `${m}:${String(r).padStart(2, "0")}`;
  }

  function channelQuery() {
    return activeChannel ? `ch=${encodeURIComponent(activeChannel)}` : "";
  }

  function syncUrlChannel(chId) {
    activeChannel = chId || "";
    inbox?.configure();
    updateRequestState();
    const url = new URL(window.location.href);
    if (activeChannel) {
      url.searchParams.set("ch", activeChannel);
    } else {
      url.searchParams.delete("ch");
    }
    try {
      window.history.replaceState(window.history.state ?? null, "", url.toString());
    } catch (_) {
      // Even in a restricted frame the listener can still switch channels.
    }
  }

  function syncMuteUi(isMuted) {
    const btn = $("mute");
    if (!btn) return;
    btn.classList.toggle("is-muted", Boolean(isMuted));
    replay?.relevel();
    btn.textContent = isMuted ? requestText("MUTE", "소리 꺼짐") : requestText("VOL", "소리");
  }

  async function fetchJson(path, signal) {
    const resp = await fetch(path, { credentials: "same-origin", signal });
    if (!resp.ok) {
      const err = new Error(`HTTP ${resp.status}`);
      err.status = resp.status;
      throw err;
    }
    return resp.json();
  }

  function extLinkLabel(urlStr) {
    if (typeof urlStr !== "string") return requestText("Open link", "원곡 보기");
    try {
      const host = new URL(urlStr).hostname.toLowerCase();
      if (host === "youtube.com" || host.endsWith(".youtube.com") || host === "youtu.be") return requestText("Open on YouTube", "유튜브에서 보기");
      if (host === "music.apple.com") return requestText("Open in Apple Music", "Apple Music에서 보기");
      if (host === "open.spotify.com") return requestText("Open in Spotify", "Spotify에서 보기");
      if (host === "soundcloud.com" || host === "www.soundcloud.com") return requestText("Open on SoundCloud", "SoundCloud에서 보기");
    } catch (_) {}
    return requestText("Open link", "원곡 보기");
  }

  // The listener's chosen music service can change the item badge on
  // its own. The source of the station clock has a separate lifetime.
  function relaySource(active) {
    const source = $("relay-source");
    if (!source) return;
    source.hidden = !active;
    if (active) source.textContent = requestText("BACKUP", "예비 방송");
  }

  function clearNowPlaying(keepStationCredit = false) {
    if (!keepStationCredit) relaySource(false);
    $("np-kind").classList.remove("is-panel", "is-standby", "is-newsroom");
    for (const id of ["np-kind", "np-speaker", "np-title", "np-text", "up-next"]) {
      if (keepStationCredit && (id === "np-kind" || id === "np-title")) continue;
      $(id).textContent = "";
    }
    for (const id of ["up-next-wrap", "np-text", "ext-link"]) $(id).hidden = true;
    delete $("ext-link").dataset.video;
    $("ext-link").removeAttribute?.("href");
    renderStage(null);
    updateProgress();
  }

  function clearChannelDisplay() {
    $("live-pill").classList.remove("is-live", "is-waiting", "is-off-schedule");
    $("live-state").textContent = requestText("CONNECTING", "연결 중");
    $("show-title").textContent = requestText("Tuning...", "주파수를 맞추는 중");
    for (const id of ["channel-freq", "show-meta", "playlist", "shows", "schedule-heading"]) {
      const el = $(id);
      if (el) el.textContent = "";
    }
    renderPlaylistControls();
    schedule = null;
    notes?.show(null);
    cabinet?.show({ shows: [], now: -1, live: false, spoken: new Set() });
    clearNowPlaying();
    renderReactions({});
    syncSseUi("polling");
  }

  function cancelHandover() {
    if (handoverTimer) window.clearTimeout(handoverTimer.handle);
    handoverTimer = null;
  }

  function forgetPlayback() {
    window.RadioStudioWatch?.observe(null);
    reportRequest += 1;
    report?.close({ rejoin: false });
    if (report) {
      $("open-report").hidden = true;
      $("report-message").textContent = "";
    }
    cancelHandover();
    latestSnapshot = null;
    lastOnAir = null;
    lastOnAirReceivedAt = 0;
    lastPlayingSegId = null;
    currentSlotStart = null;
  }

  function switchChannel(chId) {
    if (chId === activeChannel) return;
    window.RadioStudioWatch?.configure(null);
    liveRoom?.configure(null, null);
    if (voiceDraftChannel !== null) {
      clearChoice();
      closeSearch();
      requestQuery.value = "";
      $("req-note").value = "";
      voiceDraftChannel = null;
    }
    window.RadioListening?.closePanel();
    window.RadioWeather?.configure(null);
    channelSeq += 1;
    onAirSeq += 1;
    stationSeq += 1;
    for (const page of [recentTracks, olderTracks]) {
      page.request = null;
      page.failure = null;
    }
    onAirFailures = 0;
    cancelAirReads();
    for (const ctrl of [activeAbort, stationAbort]) {
      if (ctrl) {
        try { ctrl.abort(); } catch (_) {}
      }
    }
    stationAbort = null;
    forgetPlayback();
    activeAbort = new AbortController();
    syncUrlChannel(chId);
    activeDial = null;
    playlistItems = [];
    playlistNextBefore = null;
    resetScripts();
    lastShowsKey = "";
    if (window.RadioPlayer) window.RadioPlayer.stop();
    // The tab stays tuned across the switch. Close the old channel's stretch
    // now; the stopped player reports idle until the new channel plays.
    reportListening();
    closeEvents();
    clearChannelDisplay();
    closeRequestsForReading(false);
    replay?.forget();
    refreshAll();
  }

  // The cabinet draws what these same answers say. A page without it still plays.
  const cabinet = $("cabinet") && window.RadioNacre?.create({
    hero: $("hero"), scene: $("nacre-scene"), tide: $("nacre-tide"), box: $("cabinet"), note: $("cabinet-note"),
    words: {
      get onAir() { return requestText("ON AIR", "방송 중"); },
      get away() { return requestText("Has not spoken yet", "아직 말하지 않았습니다"); },
      get host() { return requestText("Host", "진행"); },
      get guest() { return requestText("Guest", "출연"); },
      get speaking() { return requestText("Speaking", "발언 중"); },
      get waiting() { return requestText("Not yet heard", "발언 전"); },
      get empty() { return requestText("Empty drawer", "빈 서랍"); },
      at: (show) => Number.isInteger(show.start_hour) ? requestText(`${show.start_hour}:00`, `${show.start_hour}시`) : "",
      hours: (show) => formatSlotHours(show),
    },
    opened: (show) => replay?.pick(show),
  });
  // A replay turns live listening off, and turns it back on if it was on.
  let liveBeforeReplay = false;
  const replay = $("replay-audio") && window.RadioPlayer && window.RadioReplay?.create({
    parts: {
      audio: $("replay-audio"), deck: $("replay"), title: $("replay-title"), status: $("replay-status"),
      lines: $("replay-lines"), pause: $("replay-pause"), back: $("replay-back"), next: $("replay-next"),
      close: $("replay-close"), card: $("replay-card"), list: $("replay-list"), picks: $("replay-picks"),
    },
    words: {
      get replay() { return requestText("Past broadcasts", "지난 방송 다시 듣기"); },
      get reply() { return requestText("Reply to my request", "내 사연에 대한 답변"); },
      get play() { return requestText("Play", "이어 듣기"); },
      get pause() { return requestText("Pause", "잠깐 멈춤"); },
      get tap() { return requestText("Press Play to start.", "이어 듣기를 눌러 주세요."); },
      get none() { return requestText("Nothing to replay yet", "아직 다시 들을 방송이 없습니다"); },
      get failed() { return requestText("The recording did not load. Try again shortly.", "녹음을 불러오지 못했습니다. 잠시 뒤 다시 눌러 주세요."); },
      day: (at) => airedAt(at, { month: "long", day: "numeric", weekday: "short" }),
      clock: (at) => airedAt(at, { hour: "2-digit", minute: "2-digit", hourCycle: "h23" }),
      length: (seconds) => {
        const minutes = Math.max(1, Math.round(seconds / 60));
        return requestText(`${minutes} min`, `${minutes}분`);
      },
      programme(one) { return `${one.title} · ${this.day(one.started_at)} ${this.clock(one.started_at)}`; },
    },
    fetchJson, fillRow, songRow,
    face: (name) => window.RadioNacre?.stamp("face", name),
    channel: () => activeChannel,
    level: () => window.RadioPlayer.outputLevel(),
    onStart() {
      liveBeforeReplay = window.RadioPlayer.isTuned();
      if (liveBeforeReplay) toggleListening();
    },
    onEnd(rejoin, tune) {
      if (rejoin && (liveBeforeReplay || tune) && !window.RadioPlayer.isTuned()) toggleListening();
    },
  });
  if (replay) window.RadioReplay.session = replay;
  const notes = $("notes") && window.RadioNotes?.create({
    parts: {
      box: $("notes"), cover: $("notes-cover"), title: $("notes-title"),
      performer: $("notes-performer"), pages: $("notes-pages"),
    },
    words: {
      get story() { return requestText("About this song", "이 노래 이야기"); },
      get source() { return requestText("Wikipedia", "위키백과"); },
      shortened: (licence) => requestText(`shortened, ${licence}`, `줄여 실음, ${licence}`),
      albums: (count) => requestText(`${count} albums`, `앨범 ${count}장`),
      plays: (count) => requestText(`Played here ${count} times before`, `우리 방송에서 ${count}번`),
      day: (at) => airedAt(at, { month: "numeric", day: "numeric" }),
    },
    fetchJson, picture,
    link: (address, text) => songLink({ url: address }, text),
  });

  const STANDBY_SUFFIX = " (Standby)";
  const SPEAKER_PAGE_SIZE = 60;
  let stationName = "";
  // Null until /station answers for this channel. An unread schedule is not an empty one.
  let schedule = null;
  // Who has spoken on the programme on air, kept until the next one starts.
  let voices = { key: null, names: new Set() };

  // A stand-in keeps their own name and face.
  function personOf(line) {
    return line.is_standby && line.speaker.endsWith(STANDBY_SUFFIX)
      ? line.speaker.slice(0, -STANDBY_SUFFIX.length) : line.speaker;
  }

  function hear(line) {
    // A newsroom bulletin interrupts a programme. Its reader is not a guest.
    if (line.kind !== "voice" || line.is_newsroom || typeof line.speaker !== "string") return;
    const name = personOf(line);
    // Between hosts the station speaks in its own name. It is not a guest.
    if (!name || name === stationName) return;
    voices.names.add(name);
    return name;
  }

  // The newest page of scripts can miss a guest who spoke an hour ago, so read
  // back once to the start of the programme.
  async function recallVoices(start) {
    const mine = voices;
    let before = null;
    let last = null;
    try {
      do {
        const q = new URLSearchParams({ kind: "voice", limit: String(SPEAKER_PAGE_SIZE) });
        if (activeChannel) q.set("ch", activeChannel);
        if (before) {
          q.set("before", String(before));
          if (last) q.set("before_id", last);
        }
        const page = await fetchJson(`/scripts?${q}`, activeAbort?.signal);
        if (mine !== voices || !Array.isArray(page.items)) return;
        for (const line of page.items) if (line.started_at >= start) hear(line);
        before = page.items.length && page.items[page.items.length - 1].started_at >= start ? page.next_before : null;
        last = page.next_before_id;
      } while (Number.isFinite(before));
    } catch (_) {
      // The next programme change or page load reads again. Until then a guest
      // appears as soon as they speak.
    }
    if (mine === voices) updateCabinet();
  }

  function updateCabinet() {
    if (!cabinet || !schedule) return;
    // In a station break the receiver answers instead, and while reconnecting nobody
    // does. Neither says which programme is on air.
    const air = lastOnAir && !lastOnAir.continuity ? lastOnAir : null;
    const { show, playing } = air || {};
    let speaker;
    if (air) {
      const key = `${air.channel.id}@${show?.start ?? ""}`;
      if (voices.key !== key) {
        voices = { key, names: new Set() };
        if (Number.isFinite(show?.start)) recallVoices(show.start);
      }
      if (air.state === "live" && playing) speaker = hear(playing);
    }
    // A channel without a schedule is one programme that never closes.
    const channel = lastOnAir?.channel;
    const shows = schedule.length || !channel ? schedule
      : [{ title: channel.name, credit: show?.credit || playing?.speaker || "", concept: channel.description }];
    const now = !air ? -1 : !schedule.length ? 0
      : shows.findIndex((s) => Number.isFinite(show?.start) && s.start === show.start);
    cabinet.show({ shows, now, live: air?.state === "live", spoken: voices.names, speaker });
  }

  function formatSlotHours(show) {
    if (!show || typeof show.start_hour !== "number" || typeof show.end_hour !== "number") return "";
    return `${String(show.start_hour).padStart(2, "0")}:00-${String(show.end_hour).padStart(2, "0")}:00`;
  }

  function channelScheduleLabel(mode, onSchedule) {
    if (mode === "scheduled") return onSchedule === false ? requestText("Scheduled · Off Hours", "정규 편성 · 쉬는 시간") : requestText("Scheduled", "정규 편성");
    if (mode === "on_demand") return requestText("On-Demand", "수시 방송");
    return requestText("Continuous", "종일 방송");
  }

  function renderChannels(channels, selectedId) {
    const bar = $("channels");
    if (!bar) return;
    bar.textContent = "";
    activeDial = null;
    for (const ch of channels || []) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.setAttribute("aria-pressed", ch.id === selectedId ? "true" : "false");

      const dot = document.createElement("span");
      btn.appendChild(dot);

      const freq = document.createElement("span");
      freq.className = "ch-freq";
      freq.textContent = ch.frequency || ch.id.toUpperCase();
      btn.appendChild(freq);

      const info = document.createElement("span");
      info.className = "ch-info";
      const name = document.createElement("span");
      name.className = "ch-name";
      name.textContent = ch.name;
      const sub = document.createElement("span");
      sub.className = "ch-sub";
      info.appendChild(name);
      info.appendChild(sub);
      btn.appendChild(info);

      const badge = document.createElement("span");
      const selected = ch.id === selectedId;
      function showState(state) {
        btn.className = "ch-btn" + (selected ? " is-active" : "")
          + (state === "off_schedule" ? " is-off-schedule" : "");
        dot.className = "ch-live-dot" + (state === "live" ? " live" : "");
        if (ch.show_title) {
          sub.textContent = ch.show_hours ? `${ch.show_hours} · ${ch.show_title}` : ch.show_title;
        } else if (state === "off_schedule" && ch.next_show) {
          const nextHh = formatSlotHours(ch.next_show);
          sub.textContent = `${requestText("Next", "다음")} ${nextHh} · ${ch.next_show.title}`;
        } else if (state === "off_schedule") {
          sub.textContent = requestText("Off schedule", "편성 없음");
        } else if (ch.schedule_mode === "on_demand") {
          sub.textContent = state === "waiting" ? requestText("On-demand · Standby", "수시 방송 · 준비 중") : requestText("On-demand", "수시 방송");
        } else {
          sub.textContent = ch.credit || requestText("Continuous", "종일 방송");
        }
        const badgeClass = state === "live" ? " live" : (state === "waiting" ? " waiting" : "");
        badge.className = "ch-state-pill" + badgeClass;
        badge.textContent = {
          live: requestText("ON AIR", "방송 중"), waiting: requestText("STANDBY", "준비 중"),
          off_schedule: requestText("OFF HRS", "쉬는 시간"), reconnecting: requestText("RECONNECTING", "다시 연결 중"),
        }[state] || requestText("OFF", "꺼짐");
      }
      if (selected) activeDial = { id: ch.id, showState };
      if (selected && onAirFailures >= ON_AIR_FAIL_STOP_THRESHOLD) showState("reconnecting");
      else showState(selected && ch.id === lastOnAir?.channel?.id ? lastOnAir.state : ch.state);
      btn.appendChild(badge);

      btn.addEventListener("click", () => switchChannel(ch.id));
      bar.appendChild(btn);
    }
  }

  // A list row is a picture, what it is, and when. The picture is drawn by the
  // cabinet's code, so a page without it shows the words alone.
  function fillRow(row, { title, sub, end, kind, subject, cover }) {
    row.className = row.className ? `${row.className} row` : "row";
    title.className = `${title.className || ""} row-title`.trim();
    row.appendChild(title);
    for (const [text, className] of [[sub, "row-sub"], [end, "row-end"]]) {
      if (!text) continue;
      const el = document.createElement("span");
      el.className = className;
      el.textContent = text;
      row.appendChild(el);
    }
    const mark = picture(cover, subject, kind);
    if (mark) row.appendChild(mark);
    return row;
  }

  // A picture the station keeps. Without one, or when it does not load, the
  // cabinet's own drawing stands in.
  function picture(address, subject, kind) {
    const drawn = () => (kind && subject && window.RadioNacre?.stamp(kind, subject)) || null;
    if (!address) return drawn();
    const el = document.createElement("img");
    el.className = "mark";
    el.alt = "";
    el.loading = "lazy";
    el.addEventListener("error", () => {
      const instead = drawn();
      if (instead) el.replaceWith(instead);
      else el.remove();
    });
    el.src = address;
    return el;
  }

  const clockText = (at) => (Number.isFinite(at)
    ? new Date(at * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", hourCycle: "h23" }) : "");

  function songLink(track, title) {
    const url = track?.video && VIDEO_RE.test(track.video)
      ? `https://www.youtube.com/watch?v=${track.video}` : safeHttpsUrl(track?.url);
    const el = document.createElement(url ? "a" : "span");
    el.textContent = title || (track ? `${track.artist} - ${track.title}` : requestText("Track", "노래"));
    if (url) {
      el.className = "ext-link";
      el.href = url;
      el.target = "_blank";
      el.rel = "noopener noreferrer";
    }
    return el;
  }

  function songRow(row, { track, title, performer, cover }, end) {
    return fillRow(row, {
      title: songLink(track, track?.title || title), sub: performer ?? track?.artist ?? "", end,
      kind: "song", subject: title || track?.title, cover,
    });
  }

  let stationZone;
  const airedAt = (at, options) => new Intl.DateTimeFormat(koreanRequests ? "ko" : "en", { timeZone: stationZone, ...options })
    .format(new Date(at * 1000));

  function renderSchedule(schedule, scheduleMode) {
    const box = $("shows");
    if (!box) return;
    const key = JSON.stringify([scheduleMode || "", (schedule || []).map((s) => [
      s.start, s.end, s.start_hour, s.end_hour, s.title, s.credit, s.concept, s.topic, s.sound, s.panelist_credits, s.is_current,
    ])]);
    if (key === lastShowsKey) return;
    lastShowsKey = key;
    box.textContent = "";
    if (!schedule || !schedule.length) {
      const empty = document.createElement("p");
      empty.className = "muted";
      empty.textContent = scheduleMode === "on_demand"
        ? requestText("On-demand channel (no fixed schedule)", "정해진 편성 없이 수시로 방송합니다")
        : requestText("Continuous broadcast", "종일 이어지는 방송입니다");
      box.appendChild(empty);
      return;
    }
    const dayOf = (s) => (Number.isFinite(s.start) ? airedAt(s.start, { month: "long", day: "numeric", weekday: "short" }) : "");
    let day = dayOf(schedule[0]);
    for (const s of schedule) {
      if (dayOf(s) !== day) {
        day = dayOf(s);
        const heading = document.createElement("h4");
        heading.className = "show-day";
        heading.textContent = day;
        box.appendChild(heading);
      }
      const det = document.createElement("details");
      if (s.is_current) {
        det.className = "is-current";
        det.open = true;
      }
      const sum = document.createElement("summary");
      const title = document.createElement("span");
      title.textContent = s.title;
      const guests = Array.isArray(s.panelist_credits) && s.panelist_credits.length
        ? `${requestText("Panel", "손님")}: ${s.panelist_credits.join(", ")}` : "";
      fillRow(sum, { title, sub: [s.credit, guests].filter(Boolean).join(" · "), kind: "programme", subject: s });
      const [from, to] = formatSlotHours(s).split("-");
      const hours = document.createElement("span");
      hours.className = "show-hours";
      hours.textContent = from;
      const until = document.createElement("small");
      until.className = s.is_current ? "show-now-tag" : "";
      until.textContent = s.is_current ? requestText("NOW", "지금") : to ? `~ ${to}` : "";
      hours.appendChild(until);
      sum.appendChild(hours);
      det.appendChild(sum);
      if (s.concept || s.topic || s.sound) {
        const desc = document.createElement("p");
        desc.className = "show-desc";
        const topic = document.createElement("span");
        topic.textContent = s.topic || "";
        const manner = document.createElement("small");
        manner.textContent = [s.concept, s.sound].filter(Boolean).join(" · ");
        desc.appendChild(topic);
        desc.appendChild(manner);
        det.appendChild(desc);
      }
      box.appendChild(det);
    }
  }

  function renderPlaylistControls() {
    function status(id, failure, en, ko) {
      const el = $(id);
      if (!el) return;
      let message = "";
      if (failure) {
        const reason = Number.isInteger(failure.status) ? `HTTP ${failure.status}`
          : failure.invalid ? requestText("Invalid playlist response", "선곡 기록 형식 오류")
            : requestText("No response from the station", "방송국 응답 없음");
        message = `${requestText(en, ko)} (${reason})`;
      }
      if (el.textContent !== message) el.textContent = message;
    }
    status("playlist-status", recentTracks.failure, "Could not load recent tracks.", "최근 노래를 불러오지 못했습니다.");
    status("playlist-more-status", olderTracks.failure, "Could not load older tracks.", "지난 노래를 불러오지 못했습니다.");
    const retry = $("playlist-retry");
    if (retry) {
      retry.hidden = !recentTracks.failure;
      retry.disabled = Boolean(recentTracks.request);
    }
    const more = $("more");
    more.hidden = playlistNextBefore === null;
    more.disabled = Boolean(olderTracks.request);
    more.textContent = olderTracks.failure
      ? requestText("Retry Older Tracks", "지난 노래 다시 불러오기")
      : requestText("Load Older Tracks", "지난 노래 더 보기");
  }

  function renderPlaylist(items, append, nextBefore) {
    const ul = $("playlist");
    if (!ul) return;
    const [first, last] = append ? [playlistItems, items] : [items, playlistItems];
    const known = new Set(first.map(item => item.id));
    const combined = [...first, ...last.filter(item => !known.has(item.id))];
    // Prepare the whole page before replacing the visible rows or advancing More.
    const rows = combined.map(item => {
      const li = document.createElement("li");
      songRow(li, item, clockText(item.started_at));
      return li;
    });
    if (!rows.length) {
      const li = document.createElement("li");
      li.className = "muted";
      li.textContent = requestText("No tracks played on this channel yet", "아직 나온 노래가 없습니다");
      rows.push(li);
    }
    ul.textContent = "";
    for (const row of rows) ul.appendChild(row);
    if (append || !playlistItems.length) playlistNextBefore = nextBefore;
    playlistItems = combined;
  }

  function resetScripts() {
    scriptRequest = null;
    scriptItems = [];
    scriptCursor = null;
    browsingOlderScripts = false;
    const latest = $("scripts-latest");
    if (latest) latest.hidden = true;
    const list = $("script-log");
    if (list) {
      list.textContent = "";
      list.scrollTop = 0;
    }
    const more = $("scripts-more");
    if (more) {
      more.hidden = true;
      more.disabled = false;
    }
  }

  function speechLabel(seg, hostLabel, spotLabel) {
    if (seg.programme_music?.kind === "opening") return requestText("OPENING", "여는 음악");
    if (seg.programme_music?.kind === "signal") return requestText("SIGNAL", "시그널");
    if (seg.programme_music?.kind === "gap") return requestText("MUSIC", "음악");
    if (seg.kind === "spot") return seg.is_newsroom ? requestText("NEWSROOM SPOT", "뉴스룸 안내") : spotLabel;
    if (seg.is_standby) return requestText("STANDBY RELIEF", "대신 진행");
    if (seg.is_newsroom) return requestText("NEWSROOM", "뉴스룸");
    return seg.is_panel ? requestText("PANEL", "손님") : hostLabel;
  }

  function renderScripts() {
    const list = $("script-log");
    const moreBtn = $("scripts-more");
    if (!list) return;
    const liveId = (lastOnAir && lastOnAir.state === "live" && lastOnAir.playing)
      ? lastOnAir.playing.id
      : null;

    list.textContent = "";
    if (!scriptItems.length) {
      const li = document.createElement("li");
      li.className = "muted script-empty";
      li.textContent = scriptFilter === "spot"
        ? requestText("No CM or station spots aired on this channel yet", "아직 나온 광고나 안내가 없습니다")
        : (scriptFilter === "voice"
          ? requestText("No DJ or panel scripts on this channel yet", "아직 나눈 이야기가 없습니다")
          : requestText("No broadcast scripts recorded on this channel yet", "아직 남은 이야기가 없습니다"));
      list.appendChild(li);
    } else {
      for (const item of scriptItems) {
        const li = document.createElement("li");
        const isSpot = item.kind === "spot";
        const isPanel = !isSpot && Boolean(item.is_panel);
        const isLive = Boolean(liveId && item.id === liveId);
        li.className = "script-entry"
          + (isSpot ? " is-spot" : (isPanel ? " is-panel" : " is-host"))
          + (isLive ? " is-live" : "");

        const meta = document.createElement("div");
        meta.className = "script-meta";

        const speaker = document.createElement("span");
        speaker.className = "script-speaker";
        speaker.textContent = item.speaker || (isSpot ? requestText("Station", "방송국") : requestText("Host", "진행자"));
        meta.appendChild(speaker);

        // A host's own line needs no label. The name says it.
        const label = item.source ? requestText("NEWS", "뉴스") : speechLabel(item, "", requestText("CM / SPOT", "광고 · 안내"));
        if (label) {
          const badge = document.createElement("span");
          badge.className = "script-badge";
          badge.textContent = label;
          meta.appendChild(badge);
        }

        if (isSpot && item.title && item.title !== item.speaker) {
          const titleEl = document.createElement("span");
          titleEl.className = "script-title";
          titleEl.textContent = item.title;
          meta.appendChild(titleEl);
        }

        if (isLive) {
          const liveTag = document.createElement("span");
          liveTag.className = "script-live-tag";
          liveTag.textContent = requestText("ON AIR", "지금 나오는 말");
          meta.appendChild(liveTag);
        }

        const timeEl = document.createElement("time");
        timeEl.className = "script-time";
        timeEl.textContent = clockText(item.started_at);
        meta.appendChild(timeEl);

        const body = document.createElement("p");
        body.className = "script-body";
        body.textContent = item.text || "";

        li.appendChild(meta);
        li.appendChild(body);
        const cue = latestSnapshot?.data.report_excerpt;
        if (report && cue?.segment_id === item.id && report.label(cue)) {
          const view = document.createElement("button");
          view.className = "btn-secondary";
          view.type = "button";
          view.textContent = report.label(cue);
          view.addEventListener("click", () => openReport(cue));
          li.appendChild(view);
        }
        // The station stores only article links that match the publisher's
        // own pattern. The page checks just the scheme before linking.
        if (item.source && typeof item.source.url === "string" && item.source.url.startsWith("https://")
            && Number.isFinite(item.source.published_at)) {
          const source = document.createElement("a");
          source.className = "script-title";
          source.href = item.source.url;
          source.target = "_blank";
          source.rel = "noopener noreferrer";
          const published = new Date(item.source.published_at * 1000).toLocaleDateString();
          source.textContent = item.source.publisher + " · " + published;
          li.appendChild(source);
        }
        const mark = item.speaker && window.RadioNacre?.stamp("face", personOf(item));
        if (mark) li.appendChild(mark);
        list.appendChild(li);
      }
    }
    if (moreBtn) moreBtn.hidden = scriptCursor === null;
    const latest = $("scripts-latest");
    if (latest) latest.hidden = !browsingOlderScripts;
  }

  function updateProgress() {
    window.RadioPlayer?.refreshStalledMeter?.();
    if (!lastOnAir || lastOnAir.state !== "live" || (!lastOnAir.playing && !lastOnAir.stage)) {
      $("progress-fill").style.width = "0%";
      cabinet?.progress(0);
      $("time-elapsed").textContent = "0:00";
      $("time-total").textContent = "0:00";
      return;
    }
    const drift = (Date.now() - lastOnAirReceivedAt) / 1000;
    let dur;
    let baseElapsed;
    if (lastOnAir.playing) {
      const seg = lastOnAir.playing;
      dur = Math.max(1, Number(seg.duration) || 1);
      baseElapsed = Number(seg.elapsed) || 0;
    } else {
      const stage = lastOnAir.stage;
      const span = (typeof stage.until === "number" && typeof stage.started === "number")
        ? (stage.until - stage.started)
        : ((Number(stage.elapsed) || 0) + (Number(stage.remaining) || 0));
      dur = Math.max(1, Number(span) || 1);
      baseElapsed = Number(stage.elapsed) || 0;
    }
    const elapsed = Math.min(dur, Math.max(0, baseElapsed + drift));
    $("progress-fill").style.width = `${Math.min(100, (elapsed / dur) * 100).toFixed(1)}%`;
    cabinet?.progress(elapsed / dur);
    $("time-elapsed").textContent = formatTime(elapsed);
    $("time-total").textContent = formatTime(dur);
  }

  function renderStage(data) {
    const stageWrap = $("broadcast-stage");
    const stageImg = $("stage-image");
    const chyronEl = $("chyron");
    const badgeEl = $("chyron-badge");
    const headlineEl = $("chyron-headline");
    const tickerEl = $("chyron-ticker");
    const stripEl = $("speaker-strip");
    const stage = (data && data.state === "live") ? data.stage : null;

    if (!stageWrap) return;
    if (!stage) {
      stageWrap.hidden = true;
      if (stageImg) stageImg.hidden = true;
      if (chyronEl) chyronEl.hidden = true;
      if (stripEl) stripEl.hidden = true;
      return;
    }

    let visible = false;
    if (stageImg) {
      if (stage.visual_kind === "image" && typeof stage.visual_url === "string" && MEDIA_PATH_RE.test(stage.visual_url)) {
        if (stageImg.getAttribute("src") !== stage.visual_url) {
          stageImg.src = stage.visual_url;
        }
        stageImg.alt = stage.title || requestText("Broadcast visual", "방송 화면");
        stageImg.hidden = false;
        visible = true;
      } else {
        stageImg.hidden = true;
      }
    }
    if (stage.visual_kind === "video" && stage.visual_url) {
      visible = true;
    }

    const ch = stage.chyron || {};
    if (chyronEl) {
      const hasChyron = Boolean(ch.badge || ch.headline || ch.ticker);
      chyronEl.hidden = !hasChyron;
      if (hasChyron) {
        visible = true;
        if (badgeEl) {
          badgeEl.textContent = ch.badge || stage.mode.toUpperCase();
          badgeEl.hidden = !badgeEl.textContent;
        }
        if (headlineEl) headlineEl.textContent = ch.headline || stage.title || "";
        if (tickerEl) tickerEl.textContent = ch.ticker || stage.subtitle || "";
      }
    }

    if (stripEl) {
      stripEl.textContent = "";
      if (Array.isArray(stage.speakers) && stage.speakers.length) {
        for (const sp of stage.speakers) {
          const chip = document.createElement("span");
          chip.className = "speaker-chip";
          const label = typeof sp === "string"
            ? sp
            : [sp.name, sp.role].filter(Boolean).join(" · ");
          chip.textContent = label;
          stripEl.appendChild(chip);
        }
        stripEl.hidden = false;
        visible = true;
      } else {
        stripEl.hidden = true;
      }
    }

    stageWrap.hidden = !visible;
  }

  function scheduleHandover(data, handoffDrift) {
    // A disconnected receiver chooses its next spot in the request itself.
    // Use its own timestamps: remaining is rounded to hundredths and can
    // already be zero just before a clip expires.
    const relaySpot = data.continuity === true && data.playing?.kind === "spot"
      && Number.isFinite(data.now) && Number.isFinite(data.playing.ends_at)
      && data.playing.ends_at > data.now;
    const remaining = relaySpot ? data.playing.ends_at - data.now : data.playing?.remaining;
    const remSec = (data.state === "live" && Number.isFinite(remaining))
      ? Math.max(0, remaining - (handoffDrift || 0))
      : null;
    const tunedWaiting = data.state === "waiting"
      && window.RadioPlayer
      && typeof window.RadioPlayer.isTuned === "function"
      && window.RadioPlayer.isTuned();
    // A push can go missing while the event stream still appears connected.
    // Arm the actual cut on every live snapshot, even before a voice is queued.
    const waitingForHandover = remSec !== null
      || (data.state === "live" && !data.playing && Array.isArray(data.up_next) && data.up_next.length > 0)
      // The next station spot can begin between polls without a queued item.
      || (data.state === "waiting" && !data.playing && lastPlayingSegId !== null)
      || tunedWaiting;
    if (!waitingForHandover) return cancelHandover();
    const waitMs = (remSec !== null && remSec > 0)
      ? Math.min(0x7fffffff, Math.ceil(remSec * 1000) + (relaySpot ? 0 : 180))
      : (tunedWaiting && lastPlayingSegId === null ? 1000 : 220);
    const plan = {
      channelSeq, channel: data.channel?.id, id: data.playing?.id, end: data.playing?.ends_at,
      due: (window.performance?.now?.() ?? Date.now()) + waitMs,
    };
    // Remaining time was sampled on the server. A late response must not
    // move the same cut back by another network round trip.
    const old = handoverTimer;
    if (old && plan.id && Number.isFinite(plan.end) && plan.channelSeq === old.channelSeq
        && plan.channel === old.channel && plan.id === old.id && plan.end === old.end
        && plan.due >= old.due) return;
    cancelHandover();
    handoverTimer = plan;
    plan.handle = window.setTimeout(async () => {
      // Let the cue read replace this plan. If it failed or returned the
      // same old cut, the boundary check is still due.
      plan.fired = true;
      while (handoverTimer === plan && plan.read) await plan.read;
      if (handoverTimer !== plan) return;
      handoverTimer = null;
      if (!pageSuspended && plan.channelSeq === channelSeq) {
        refreshOnAir({ scheduled: true, cue: true, segmentCue: relaySpot });
      }
    }, waitMs);
  }

  function renderOnAir(data, syncOptions, handoffDrift) {
    const current = data === latestSnapshot?.data;
    const drift = handoffDrift ?? (current ? latestSnapshot.wait : 0);
    if (current) scheduleHandover(data, drift);
    if (handoffDrift === undefined && window.RadioPlayer
        && window.RadioPlayer.sync(data, drift, syncOptions) === "deferred") return;
    const firstObservation = lastOnAir === null;
    if (report) {
      const cue = data.report_excerpt;
      const label = cue?.current ? report.label(cue) : "";
      $("open-report").hidden = !label;
      $("open-report").textContent = label;
      if (lastOnAir?.report_excerpt?.segment_id !== cue?.segment_id) $("report-message").textContent = "";
    }
    lastOnAir = data;
    const playing = data.playing;
    const stage = playing ? null : data.stage;
    // Project only current credits at the boundary. Do not give a painter
    // the script, requests, provider URLs, playlist or a playback handle.
    // The public relay has its own approved breaks and clock. A listener
    // can keep watching those without reconnecting a studio or replaying
    // a stale title from the unavailable origin.
    window.RadioStudioWatch?.observe({
      channel: data.channel.id, name: data.channel.name, now: data.now,
      continuity: data.continuity === true, programme: data.continuity ? "" : data.show?.title,
      host: data.show?.credit, until: data.show?.end ?? null,
      state: stage ? "live" : data.state, kind: stage ? "stage" : playing?.kind,
      start: playing?.started_at ?? stage?.started ?? null,
      end: playing?.ends_at ?? stage?.until ?? null,
      title: playing?.track?.title || playing?.title || stage?.title,
      byline: playing?.track?.artist || playing?.speaker || stage?.subtitle,
    }, pictureReads.get(data));
    // Keep the selected dial on the same snapshot as the audible segment.
    if (activeDial?.id === data.channel.id) activeDial.showState(data.state);
    lastOnAirReceivedAt = Date.now() - drift * 1000;

    const pill = $("live-pill");
    const stateEl = $("live-state");
    pill.classList.toggle("is-live", data.state === "live");
    pill.classList.toggle("is-waiting", data.state === "waiting");
    pill.classList.toggle("is-off-schedule", data.state === "off_schedule");
    stateEl.textContent = data.state === "live"
      ? requestText("ON AIR", "방송 중")
      : (data.state === "off_schedule"
        ? requestText("OFF SCHEDULE", "쉬는 시간")
        : (data.state === "waiting" ? requestText("STANDBY", "준비 중") : requestText("OFF AIR", "방송 멈춤")));

    const modeLabel = channelScheduleLabel(data.channel.schedule_mode, data.channel.on_schedule);
    $("channel-freq").textContent = `${data.channel.frequency} · ${data.channel.name} · ${modeLabel}`;
    if (data.show && data.show.title) {
      $("show-title").textContent = data.show.title;
    } else if (data.stage && data.stage.title) {
      $("show-title").textContent = data.stage.title;
    } else if (data.state === "off_schedule") {
      $("show-title").textContent = `${data.channel.name} (${requestText("Off Schedule", "쉬는 시간")})`;
    } else {
      $("show-title").textContent = data.channel.name;
    }
    const metaParts = [];
    const slotHh = formatSlotHours(data.show);
    if (slotHh) metaParts.push(slotHh);
    if (data.show && data.show.credit) metaParts.push(data.show.credit);
    if (data.show && data.show.concept) metaParts.push(data.show.concept);
    if (!metaParts.length && data.state === "off_schedule" && data.next_show) {
      const nextHh = formatSlotHours(data.next_show);
      metaParts.push(`${requestText("Next broadcast", "다음 방송")}: ${nextHh ? nextHh + " " : ""}${data.next_show.title}`);
    } else if (!metaParts.length && data.channel.description) {
      metaParts.push(data.channel.description);
    }
    $("show-meta").textContent = metaParts.join(" · ");
    currentSlotStart = (data.show && typeof data.show.start === "number") ? data.show.start : null;

    const extLink = $("ext-link");
    const npText = $("np-text");
    relaySource(data.continuity && data.state === "live" && data.playing);
    const npKindEl = $("np-kind");
    if (npKindEl && npKindEl.classList) {
      npKindEl.classList.remove("is-panel", "is-standby", "is-newsroom");
    }
    if (data.state === "live" && data.playing) {
      const seg = data.playing;
      const srcLabelMap = {
        youtube: requestText("MUSIC · YOUTUBE", "노래 · 유튜브"),
        spotify: requestText("MUSIC · SPOTIFY", "노래 · Spotify"),
        apple_music: requestText("MUSIC · APPLE", "노래 · Apple Music"),
        soundcloud: requestText("MUSIC · SOUNDCLOUD", "노래 · SoundCloud"),
        local: requestText("MUSIC · LOCAL", "노래 · 보관함"),
        vault: requestText("MUSIC · VAULT", "노래 · 보관함"),
      };
      const speech = speechLabel(seg, requestText("HOST", "진행자"), requestText("SPOT", "광고 · 안내"));
      const kindMap = {
        voice: speech,
        track: (seg.track && srcLabelMap[seg.track.source]) || requestText("MUSIC", "노래"),
        spot: speech,
      };
      npKindEl.textContent = kindMap[seg.kind] || requestText("LIVE", "방송 중");
      if (npKindEl && npKindEl.classList) {
        npKindEl.classList.toggle("is-panel", Boolean(seg.is_panel));
        npKindEl.classList.toggle("is-standby", Boolean(seg.is_standby));
        npKindEl.classList.toggle("is-newsroom", Boolean(seg.is_newsroom));
      }
      $("np-speaker").textContent = seg.speaker || "";
      $("np-title").textContent = seg.title || (seg.track ? `${seg.track.artist} - ${seg.track.title}` : requestText("On Air", "방송 중"));

      if (seg.text) {
        npText.textContent = seg.text;
        npText.hidden = false;
      } else {
        npText.hidden = true;
      }

      if (seg.track && seg.track.video && VIDEO_RE.test(seg.track.video)) {
        extLink.href = `https://www.youtube.com/watch?v=${seg.track.video}`;
        extLink.textContent = requestText("Open on YouTube", "유튜브에서 보기");
        extLink.dataset.video = seg.track.video;
        extLink.hidden = false;
      } else {
        const safe = seg.track ? safeHttpsUrl(seg.track.url) : null;
        if (safe) {
          extLink.href = safe;
          extLink.textContent = extLinkLabel(safe);
          delete extLink.dataset.video;
          extLink.hidden = false;
        } else {
          delete extLink.dataset.video;
          extLink.hidden = true;
        }
      }
    } else if (data.state === "live" && data.stage) {
      const stage = data.stage;
      $("np-kind").textContent = (stage.mode || requestText("STAGE", "무대")).toUpperCase();
      $("np-speaker").textContent = (stage.chyron && stage.chyron.credit) || "";
      $("np-title").textContent = stage.title || requestText("Live Stage", "지금 무대");
      if (stage.subtitle) {
        npText.textContent = stage.subtitle;
        npText.hidden = false;
      } else {
        npText.hidden = true;
      }
      if (stage.video && VIDEO_RE.test(stage.video)) {
        extLink.href = `https://www.youtube.com/watch?v=${stage.video}`;
        extLink.textContent = requestText("Open on YouTube", "유튜브에서 보기");
        extLink.dataset.video = stage.video;
        extLink.hidden = false;
      } else if (stage.apple_music) {
        extLink.href = `https://music.apple.com/${stationCountry}/song/${stage.apple_music}`;
        extLink.textContent = requestText("Open in Apple Music", "Apple Music에서 보기");
        delete extLink.dataset.video;
        extLink.hidden = false;
      } else if (stage.spotify_uri && stage.spotify_uri.startsWith("spotify:track:")) {
        extLink.href = `https://open.spotify.com/track/${stage.spotify_uri.split(":").pop()}`;
        extLink.textContent = requestText("Open in Spotify", "Spotify에서 보기");
        delete extLink.dataset.video;
        extLink.hidden = false;
      } else {
        delete extLink.dataset.video;
        extLink.hidden = true;
      }
    } else {
      $("np-kind").textContent = data.state === "off"
        ? requestText("OFF AIR", "방송 멈춤")
        : (data.state === "off_schedule" ? requestText("OFF SCHEDULE", "쉬는 시간") : requestText("STANDBY", "준비 중"));
      $("np-speaker").textContent = "";
      if (data.state === "off") {
        $("np-title").textContent = requestText("Broadcast paused", "방송을 잠시 멈췄습니다");
      } else if (data.state === "off_schedule") {
        const nextHh = formatSlotHours(data.next_show);
        $("np-title").textContent = data.next_show
          ? `${requestText("Off schedule — Next", "쉬는 시간 · 다음")}: ${nextHh ? nextHh + " " : ""}${data.next_show.title}`
          : requestText("No broadcast scheduled at this hour", "이 시간에는 방송이 없습니다");
      } else {
        $("np-title").textContent = requestText("Preparing the next segment", "다음 방송을 준비하고 있습니다");
      }
      npText.textContent = "";
      npText.hidden = true;
      delete extLink.dataset.video;
      extLink.hidden = true;
    }

    const upWrap = $("up-next-wrap");
    const upList = $("up-next");
    upList.textContent = "";
    if (data.up_next && data.up_next.length) {
      for (const item of data.up_next) {
        const li = document.createElement("li");
        const title = document.createElement("span");
        const said = item.kind !== "track" && item.speaker;
        title.textContent = said || item.title || item.kind;
        fillRow(li, {
          title, end: formatTime(item.duration), kind: said ? "face" : "song", subject: said || item.title,
        });
        upList.appendChild(li);
      }
      upWrap.hidden = false;
    } else {
      upWrap.hidden = true;
    }

    renderStage(data);
    updateCabinet();
    if (data.state === "live" && !data.continuity && data.playing?.kind === "track") notes?.show(data.playing.id);
    window.RadioListening?.render(window.RadioListening.slot(data));
    updateProgress();
    const nextSegId = (data.state === "live" && data.playing && data.playing.id) ? data.playing.id : null;
    if (nextSegId !== lastPlayingSegId) {
      const hadPrev = lastPlayingSegId !== null;
      lastPlayingSegId = nextSegId;
      if (scriptItems.length && !browsingOlderScripts) renderScripts();
      if (hadPrev && data.playing && data.playing.kind === "track") refreshPlaylist(null);
      if (!firstObservation && nextSegId !== null) refreshScripts(null);
    }
  }

  async function refreshStation() {
    const mySeq = channelSeq;
    stationSeq += 1;
    const myStationSeq = stationSeq;
    if (stationAbort) {
      try { stationAbort.abort(); } catch (_) {}
    }
    const ctrl = new AbortController();
    stationAbort = ctrl;
    try {
      const qs = channelQuery();
      const data = await fetchJson(`/station${qs ? "?" + qs : ""}`, ctrl.signal);
      if (mySeq !== channelSeq || myStationSeq !== stationSeq) return;
      window.RadioWeather?.configure(data.continuity ? null : data.weather);
      if (data.station && data.station.name) {
        configureRequests(data.station.language);
        window.RadioListening?.configure(data.station.language);
        window.RadioMixer?.configure(data.station.language);
        if (lastOnAir) window.RadioListening?.render(window.RadioListening.slot(lastOnAir));
        $("station-name").textContent = data.station.name;
        document.title = data.station.name;
      }
      if (data.station && typeof data.station.country === "string" && /^[a-z]{2}$/i.test(data.station.country)) {
        stationCountry = data.station.country.toLowerCase();
      }
      if (data.capabilities && typeof data.capabilities === "object") {
        stationCapabilities = {
          stage: Boolean(data.capabilities.stage),
          apple_music: Boolean(data.capabilities.apple_music),
          spotify_soloist: Boolean(data.capabilities.spotify_soloist),
          local_channel: typeof data.capabilities.local_channel === "string" ? data.capabilities.local_channel : null,
          country: stationCountry,
        };
        // A station break cannot advertise new connections. An already
        // connected provider can still finish the current song.
        if (!data.continuity && window.RadioPlayer && typeof window.RadioPlayer.setCapabilities === "function") {
          window.RadioPlayer.setCapabilities(stationCapabilities);
        }
        const appleBtn = $("apple-connect-btn");
        if (appleBtn) {
          appleBtn.hidden = !stationCapabilities.apple_music;
          window.RadioPlayer?.syncAppleButton?.();
        }
      }
      $("station-motto").textContent = (data.station && data.station.motto) || "";
      if (!activeChannel && data.selected_channel) {
        syncUrlChannel(data.selected_channel);
      }
      // After the channel is known, so a tab already listening reports at once.
      const period = data.capabilities?.listener_report_seconds;
      setListenerPeriod(Number.isSafeInteger(period) && period > 0 ? period : null);
      renderChannels(data.channels, data.selected_channel);
      const selectedObj = (data.channels || []).find((c) => c.id === data.selected_channel);
      liveRoom?.configure(data.continuity ? null : data.capabilities?.live_voice,
        selectedObj?.id === activeChannel ? selectedObj : null);
      window.RadioStudioWatch?.configure(!isMiniPopup && selectedObj?.id === activeChannel
        ? activeChannel : null, data.station?.name, !data.continuity && data.capabilities?.studio === "/studio");
      const schedHead = $("schedule-heading");
      if (schedHead) {
        schedHead.textContent = selectedObj ? `${requestText("Schedule", "편성표")} · ${selectedObj.name}` : requestText("Channel Schedule", "편성표");
      }
      stationName = data.station?.name || stationName;
      stationZone = data.station?.timezone || stationZone;
      inbox?.configure(selectedObj?.id === activeChannel ? selectedObj.name : undefined);
      renderSchedule(data.schedule, selectedObj ? selectedObj.schedule_mode : "");
      // A receiver that has kept no schedule cannot say the station has none.
      if (!data.continuity || data.schedule?.length) schedule = Array.isArray(data.schedule) ? data.schedule : [];
      updateCabinet();
      if (!data.continuity) return selectedObj;
    } catch (err) {
      if (mySeq !== channelSeq || myStationSeq !== stationSeq) return;
      if (err && err.name === "AbortError") return;
      if (activeChannel && (err.status === 400 || err.status === 404)) {
        // Recover cleanly when a pop-up channel closes or URL has an unknown ?ch=
        switchChannel("");
      }
    } finally {
      if (stationAbort === ctrl) stationAbort = null;
    }
  }

  function refreshOnAir(options = {}) {
    // Once a cue owns this cut, follow any read that replaces it. A queue
    // update or a regular poll can also supersede the in-flight request.
    const plan = handoverTimer;
    const before = onAirSeq;
    const read = readOnAir(options);
    if (plan && before !== onAirSeq && (options.segmentCue || plan.read)) {
      plan.read = read;
      read.finally(() => {
        if (plan.read === read) plan.read = null;
      });
    }
    return read;
  }

  function cancelAirReads(before = Infinity) {
    if (before === Infinity) sseAirPending = false;
    for (const read of onAirReads) {
      if (read.seq >= before) continue;
      onAirReads.delete(read);
      window.clearTimeout(read.timer);
      read.ctrl.abort();
    }
  }

  function readAir(read) {
    const qs = channelQuery();
    const deadline = new Promise((_, reject) => {
      read.timer = window.setTimeout(() => {
        reject(new TypeError("The current programme did not arrive in time"));
        read.ctrl.abort();
      }, ON_AIR_TIMEOUT_MS);
    });
    return Promise.race([fetchJson(`/on-air${qs ? "?" + qs : ""}`, read.ctrl.signal), deadline]);
  }

  function speechId(data) {
    if (!data || (activeChannel && data.channel?.id !== activeChannel)) return null;
    const part = data.playing;
    if (!part && data.state === "waiting" && !data.continuity) return data.ending_voice_id;
    return part && part.music_after == null && !part.programme_music
      && (part.kind === "voice" || part.kind === "spot") ? part.id : null;
  }

  function currentCut(id) {
    return id && [...onAirReads].find(read => read.cut?.from === id)?.cut;
  }

  function matchesOpening(channel, data, age) {
    // A stage and the relay's fallback each own a different clock.
    // Ask for them after configuration, as on a normal channel change.
    if (!channel || channel.id !== activeChannel || data.channel?.id !== activeChannel
        || data.continuity || data.stage || data.state !== channel.state
        || (channel.playing_id ?? null) !== (data.playing?.id ?? null)) return false;
    if (Number.isFinite(data.show?.end) && data.show.end <= data.now + age) return false;
    return !data.playing || (Number.isFinite(data.playing.remaining) && data.playing.remaining > age);
  }

  async function readOnAir({ scheduled = false, cue = false, segmentCue = false, opening } = {}) {
    if (pageSuspended) return;
    // A poll can overtake a stalled read. Starting another timer tick
    // cannot cancel both answers on a link slower than the poll interval.
    // A real handoff, return or channel change needs a fresh observation.
    if (!scheduled) cancelAirReads();
    else if (onAirReads.size >= 2 || [...onAirReads].some(r => r.checkingChannel)) {
      if (cue) sseAirPending = true;
      return;
    }
    const mySeq = channelSeq;
    const pushSeqAtRequest = reactionPushSeq;
    // A second poll can share a station cut. The previous voice may end
    // locally between the two responses, even if its snapshot is refreshed.
    const previous = speechId(latestSnapshot?.data);
    const cut = segmentCue && previous ? { from: previous } : currentCut(previous);
    const read = { seq: ++onAirSeq, ctrl: new AbortController(), snapshot: latestSnapshot, cut };
    const otherRead = () => [...onAirReads].some(r => r !== read && r.cut === cut);
    onAirReads.add(read);
    let fetching = true;
    try {
      const requestedAt = window.performance?.now?.();
      const data = await readAir(read);
      const receivedAt = Date.now();
      const observed = window.performance?.now?.() ?? receivedAt;
      fetching = false;
      if (mySeq !== channelSeq || !onAirReads.has(read)) return;
      let wait = 0;
      if (opening) {
        const selected = await opening;
        if (mySeq !== channelSeq || !onAirReads.has(read)) return;
        // Count the whole request when deciding whether the cue could
        // have expired. Apply only the additional wait to playback.
        const now = window.performance?.now?.() ?? Date.now();
        wait = Math.max(0, now - observed) / 1000;
        const age = Math.max(wait, (now - (requestedAt ?? observed)) / 1000);
        if (!matchesOpening(selected, data, age)) {
          if (read.seq === onAirSeq) return refreshOnAir();
          return;
        }
      }
      // Seeing the outgoing voice again cannot supersede a response that
      // might contain the next one or put the finished voice back on air.
      if (cut && speechId(data) === cut.from
          && (otherRead() || speechId(latestSnapshot?.data) !== cut.from)) return;
      // The server may start the later request first. Compare overlapping
      // observations only, so a subsequent clock correction can still land.
      if (latestSnapshot && read.snapshot !== latestSnapshot
          && data.now < latestSnapshot.data.now) return;
      cancelAirReads(read.seq);
      // A missed snapshot leaves the current deck playing until the stop threshold.
      const recovery = onAirFailures >= ON_AIR_FAIL_STOP_THRESHOLD ? { force: true }
        : onAirFailures > 0 ? { retryNetwork: true } : undefined;
      onAirFailures = 0;
      // A newer reaction cue supersedes only the counters, not the playback snapshot.
      if (pushSeqAtRequest === reactionPushSeq) renderReactions(data.reactions || {});
      if (window.RadioPlayer?.isTuned?.()) window.RadioWeather?.tune(data);
      const previousReport = latestSnapshot?.data.report_excerpt;
      pictureReads.set(data, requestedAt);
      latestSnapshot = { data, receivedAt, wait };
      report?.update(data.report_excerpt, data);
      if (report && previousReport?.segment_id !== data.report_excerpt?.segment_id && scriptItems.length) {
        renderScripts();
      }
      // Admission follows the station even while the player finishes an earlier voice.
      // A poll started before a refusal cannot reopen the form.
      if (read.seq > refusedThrough) closeRequestsForReading(data.show?.format === "reading");
      renderOnAir(data, recovery);
    } catch (err) {
      if (opening && fetching) await opening;
      if (mySeq !== channelSeq || !onAirReads.has(read)) return;
      if (err && err.name === "AbortError") return;
      if (opening && fetching) {
        if (read.seq === onAirSeq) return refreshOnAir();
        return;
      }
      if (activeChannel && (err.status === 400 || err.status === 404)) {
        if (read.seq !== onAirSeq) {
          // Let the newer lookup settle. Otherwise every slow 404 from
          // a closed pop-up channel could be superseded by the next poll.
          for (const next of onAirReads) if (next.seq > read.seq) next.checkingChannel = true;
          return;
        }
        onAirFailures = 0;
        switchChannel("");
        return;
      }
      onAirFailures += 1;
      const interrupted = fetching && (err instanceof TypeError || err?.status >= 500);
      const grace = onAirFailures < ON_AIR_FAIL_STOP_THRESHOLD;
      // During network grace the other read of this cut can still carry
      // the missing line. A hard stop continues to invalidate older reads.
      if (!(interrupted && grace && cut && otherRead())) cancelAirReads(read.seq);
      const finishing = interrupted && window.RadioPlayer?.keepStationAudio?.({ grace });
      if (!grace) {
        // Two overlapping failures stop playback, but a boundary that already
        // fired is still owed one fresh read after these requests settle.
        if (handoverTimer?.fired) sseAirPending = true;
        forgetPlayback();
        updateCabinet();
        activeDial?.showState("reconnecting");
        if (scriptItems.length) renderScripts();
        if (!finishing) window.RadioPlayer?.stop({ interrupted });
        clearNowPlaying(finishing);
        const pill = $("live-pill");
        const stateEl = $("live-state");
        if (pill) {
          pill.classList.remove("is-live", "is-waiting", "is-off-schedule");
        }
        if (stateEl) stateEl.textContent = requestText("RECONNECTING", "다시 연결 중");
      }
    } finally {
      window.clearTimeout(read.timer);
      const stillWaiting = cut?.finished && speechId(latestSnapshot?.data) === cut.from && !otherRead();
      if (onAirReads.delete(read) && (sseAirPending || stillWaiting)) {
        sseAirPending = false;
        refreshOnAir({ scheduled: true, cue: true });
      }
    }
  }

  async function refreshPlaylist(before) {
    if (pageSuspended) return;
    // A live update cannot settle a listener's attempt to read older tracks.
    const older = before !== null;
    const page = older ? olderTracks : recentTracks;
    if (older && page.request) return;
    const request = { channelSeq, signal: activeAbort?.signal };
    page.request = request;
    const current = () => page.request === request && request.channelSeq === channelSeq && !request.signal?.aborted;
    renderPlaylistControls();
    try {
      const q = new URLSearchParams();
      if (activeChannel) q.set("ch", activeChannel);
      q.set("limit", String(PLAYLIST_PAGE_SIZE));
      if (older) q.set("before", String(before));
      const data = await fetchJson(`/playlist?${q.toString()}`, request.signal);
      if (!current()) return;
      if (!Array.isArray(data?.items) || data.items.some(item => item?.id == null)
          || (data.next_before !== null && !Number.isFinite(data.next_before))) {
        throw new SyntaxError("Invalid playlist page");
      }
      renderPlaylist(data.items, older, data.items.length >= PLAYLIST_PAGE_SIZE ? data.next_before : null);
      page.failure = null;
    } catch (err) {
      if (!current() || err?.name === "AbortError") return;
      page.failure = { status: err?.status, invalid: err?.name === "SyntaxError" };
      if (!older && !playlistItems.length) $("playlist").textContent = "";
    } finally {
      if (page.request === request) {
        page.request = null;
        renderPlaylistControls();
      }
    }
  }

  async function refreshScripts(cursor) {
    // Once More moves past the live window, keep the reader's place until they return.
    if (!cursor && browsingOlderScripts) return;
    // Coalesce repeated More clicks. A timer tick during pagination can
    // refresh the head as soon as that page has been appended.
    if (scriptRequest && scriptRequest.cursor) {
      if (!cursor) scriptRequest.refreshAgain = true;
      return;
    }
    // If More displaces a head request, repeat that refresh after pagination.
    const request = { cursor, refreshAgain: Boolean(cursor && scriptRequest) };
    scriptRequest = request;
    const more = $("scripts-more");
    if (more) more.disabled = Boolean(cursor);
    const sig = activeAbort ? activeAbort.signal : undefined;
    try {
      const q = new URLSearchParams();
      if (activeChannel) q.set("ch", activeChannel);
      q.set("limit", String(SCRIPT_PAGE_SIZE));
      if (scriptFilter !== "all") q.set("kind", scriptFilter);
      if (cursor) {
        q.set("before", String(cursor.time));
        if (cursor.id) q.set("before_id", cursor.id);
      }
      const data = await fetchJson(`/scripts?${q.toString()}`, sig);
      if (request !== scriptRequest) return;
      if (!Array.isArray(data.items)) throw new Error("Invalid scripts page");
      const items = data.items;
      const next = Number.isFinite(data.next_before) && items.length >= SCRIPT_PAGE_SIZE
        ? { time: data.next_before, id: data.next_before_id }
        : null;
      if (cursor) {
        const existing = new Set(scriptItems.map((item) => item.id));
        for (const item of items) {
          if (!existing.has(item.id)) scriptItems.push(item);
        }
        scriptCursor = next;
        if (scriptItems.length > SCRIPT_WINDOW_SIZE) {
          scriptItems = scriptItems.slice(-SCRIPT_WINDOW_SIZE);
          browsingOlderScripts = true;
        }
      } else {
        // Keep expanded pages only when the new page meets the old list.
        // Otherwise its own cursor must bridge the gap after a long absence.
        const oldest = items[items.length - 1];
        const overlap = next ? scriptItems.findIndex((item) => item.id === oldest.id) : -1;
        if (overlap >= 0 && overlap + 1 < scriptItems.length) {
          scriptItems = [...items, ...scriptItems.slice(overlap + 1)];
          if (scriptItems.length > SCRIPT_WINDOW_SIZE) {
            scriptItems.length = SCRIPT_WINDOW_SIZE;
            // More must resume just before the retained tail, including timestamp ties.
            const tail = scriptItems[SCRIPT_WINDOW_SIZE - 1];
            scriptCursor = { time: tail.started_at, id: tail.id };
          }
        } else {
          scriptItems = items;
          scriptCursor = next;
        }
      }
      renderScripts();
    } catch (err) {
      if (request !== scriptRequest || (err && err.name === "AbortError")) return;
      const list = $("script-log");
      if (list && !scriptItems.length) list.textContent = requestText("Could not load scripts. Retrying shortly.", "이야기를 불러오지 못했습니다. 곧 다시 시도합니다.");
    } finally {
      if (request === scriptRequest) {
        scriptRequest = null;
        if (more) more.disabled = false;
        if (request.refreshAgain) refreshScripts(null);
      }
    }
  }

  async function refreshAll({ initial = false } = {}) {
    const mySeq = channelSeq;
    const station = refreshStation();
    // A link names its channel up front. Prepare its first programme
    // while loading the station, but configure the receiver before use.
    const opening = initial && activeChannel && !isMiniPopup && !window.RadioPlayer?.isTuned?.()
      ? refreshOnAir({ opening: station }) : null;
    await station;
    if (mySeq !== channelSeq || pageSuspended) return;
    connectEvents();
    await Promise.all([opening || refreshOnAir(), refreshPlaylist(null), refreshScripts(null)]);
  }

  // Live YouTube t= offset computed at click time
  $("ext-link").addEventListener("click", (ev) => {
    const vid = ev.currentTarget.dataset.video;
    if (vid && VIDEO_RE.test(vid) && lastOnAir && lastOnAir.state === "live") {
      const source = lastOnAir.playing || lastOnAir.stage;
      if (source) {
        const drift = (Date.now() - lastOnAirReceivedAt) / 1000;
        const t = Math.max(0, Math.floor((Number(source.elapsed) || 0) + drift));
        ev.currentTarget.href = `https://www.youtube.com/watch?v=${vid}&t=${t}s`;
      }
    }
  });

  // The station adds the time since the last report it received to the state
  // that report carried. A lost report moves that time to the earlier state;
  // a lost final report drops the last stretch.
  function reportListening(leaving = false) {
    const state = window.RadioPlayer?.listeningState?.();
    if (!listenerPeriod || !state || !activeChannel) return;
    const listening = state.listening && !leaving;
    if (!listening && !listenerReported) return;
    listenerReported = listening;
    if (listenerKey === null) {
      const bytes = new Uint8Array(16);
      window.crypto.getRandomValues(bytes);
      listenerKey = window.btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
    }
    fetch("/listening", {
      method: "POST",
      credentials: "same-origin",
      keepalive: true,
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        receiver: listenerKey, channel: activeChannel, listening,
        hidden: document.visibilityState === "hidden", apple: state.apple, source: state.source,
      }),
    }).catch(() => {});
  }

  function setListenerPeriod(seconds) {
    if (seconds === listenerPeriod) return;
    listenerPeriod = seconds;
    if (listenerTimer !== null) window.clearInterval(listenerTimer);
    listenerTimer = seconds === null ? null : window.setInterval(() => reportListening(), seconds * 1000);
    // A tab can already be tuned here: a reload or a return to the tab restores listening.
    reportListening();
  }

  // Tune In / Stop toggle with live drift compensation
  function toggleListening() {
    if (liveRoom?.busy()) return;
    reportRequest += 1;
    if (!window.RadioPlayer) return;
    // Only one of the two is heard. Turning live on ends the replay.
    if (!window.RadioPlayer.isTuned?.()) replay?.stop({ rejoin: false });
    window.RadioListening?.closePanel();
    const isNowTuned = window.RadioPlayer.toggleTune();
    reportListening();
    const btn = $("tune");
    btn.textContent = window.RadioListening?.tuneLabel(isNowTuned) || (isNowTuned ? "Stop" : "Tune In");
    btn.classList.toggle("is-tuned", isNowTuned);
    if (!latestSnapshot) {
      if (isNowTuned) refreshOnAir();
      else clearNowPlaying();
      return;
    }
    const { data, receivedAt } = latestSnapshot;
    const drift = Math.max(0, (Date.now() - receivedAt) / 1000);
    const part = data.playing || data.stage;
    if (Number.isFinite(part?.remaining) && drift >= part.remaining) {
      refreshOnAir();
      return;
    }
    if (isNowTuned) {
      window.RadioWeather?.tune(data);
      window.RadioPlayer.sync(data, drift);
    }
    if (isNowTuned && drift > 2.5) refreshOnAir();
    // Stopping discards any delayed handoff and restores the scheduled title.
    if (!isNowTuned || data !== lastOnAir) renderOnAir(data, undefined, drift);
  }
  $("tune").addEventListener("click", toggleListening);

  $("hear").addEventListener("click", () => {
    if (!window.RadioPlayer) return;
    syncMuteUi(window.RadioPlayer.unmuteNow());
  });

  $("volume").addEventListener("input", (ev) => {
    if (!window.RadioPlayer) return;
    const res = window.RadioPlayer.setVolume(ev.target.value);
    $("volume-pct").textContent = `${res.volume}%`;
    syncMuteUi(res.muted);
  });

  $("volume").addEventListener("change", () => window.RadioPlayer?.rememberListening?.());

  $("mute").addEventListener("click", () => {
    if (!window.RadioPlayer) return;
    syncMuteUi(window.RadioPlayer.toggleMute());
  });

  window.RadioListening?.bindControls(toggleListening);

  // Reactions
  document.querySelectorAll("[data-react]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const kind = btn.getAttribute("data-react");
      const mySeq = channelSeq;
      const mySlot = currentSlotStart;
      const pushSeqAtRequest = reactionPushSeq;
      try {
        const body = { channel: activeChannel || undefined, kind };
        if (typeof currentSlotStart === "number") body.start = currentSlotStart;
        const resp = await fetch("/react", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          credentials: "same-origin",
          body: JSON.stringify(body),
        });
        if (resp.ok) {
          const data = await resp.json();
          if (mySeq !== channelSeq || mySlot !== currentSlotStart || pushSeqAtRequest !== reactionPushSeq) return;
          renderReactions(data.reactions || {});
        }
      } catch (_) {}
    });
  });

  // Discovery does not enqueue a listener request. A separate submit always sends it.
  const requestQuery = $("req-query");
  const results = $("discover-results");
  const status = $("discover-status");
  let koreanRequests = false;
  let discovering = null;
  let composing = false;
  let selection = null;
  const requestText = (en, ko) => koreanRequests ? ko : en;
  const inbox = isMiniPopup ? null : window.RadioRequestInbox?.bind({
    channel: () => activeChannel, t: requestText, replay,
    date: (at, seconds) => airedAt(at, {
      month: "short", day: "numeric", hour: "2-digit", minute: "2-digit", hourCycle: "h23",
      second: seconds ? "2-digit" : undefined,
    }),
  });
  let readingNow = false;
  let readingEpoch = 0;
  let refusedThrough = 0;
  let sendingRequest = null;
  const readingText = () => requestText(
    "Requests are closed while the station reads a book.", "낭독 시간에는 신청을 받지 않습니다.",
  );
  // Here a second ordinary submit stays blocked. An explicit retry can
  // replay this tab's original ID even if another tab has since confirmed it.
  const unconfirmedRequests = new Map();
  const retryRequest = $("request-retry");
  const lookupRequest = $("request-lookup");
  let readingLookup = null;
  let requestOutcome = "";

  function requestDraft() {
    const entered = requestQuery.value.trim();
    const chosen = selection?.value === entered ? selection : null;
    const listener = $("req-listener").value.trim();
    const payload = {
      channel: activeChannel,
      // The station supplies the anonymous name. A late locale response
      // may change the placeholder, never the contents of a pending request.
      listener,
      query: chosen?.query || entered,
      note: $("req-note").value.trim(),
    };
    if (chosen && $("req-track-id").value) payload.track_id = $("req-track-id").value;
    if (chosen && $("req-video").value) payload.video = $("req-video").value;
    // A catalogue choice keeps its identity when the station retitles it.
    // Keep sending the display fields for the server's missing-track path.
    const { channel, track_id, query, video, note } = payload;
    // Both station implementations compare plain text in NFC. Leave the
    // listener's draft and opaque catalogue IDs in their original form.
    const key = JSON.stringify({
      channel,
      listener: listener.normalize("NFC"),
      note: note.replace(/[\r\n\t ]+/g, " ").normalize("NFC"),
      ...(track_id ? { track_id } : { query: query.normalize("NFC"), video }),
    });
    return { entered, chosen, listener, payload, key };
  }

  // A different tab can confirm this draft and reserve it again. Only cache
  // whether to offer the button. Read the shared ID when it is activated.
  function readPendingTicket(refresh = false) {
    if (!readingNow || !activeChannel || composing || !requestQuery.value.trim()) {
      readingLookup = null;
      return;
    }
    const { key } = requestDraft();
    if (unconfirmedRequests.has(key) || !window.RadioRequestReceipts) {
      readingLookup = null;
      return;
    }
    const current = readingLookup?.key === key ? readingLookup : null;
    if (current && !refresh) return;
    const lookup = { key, found: current?.found ?? false, busy: true };
    readingLookup = lookup;
    window.RadioRequestReceipts.lookup(key).then(ticket => {
      if (readingLookup !== lookup) return;
      lookup.busy = false;
      lookup.found = Boolean(ticket);
      renderRequestState();
    }, () => {
      if (readingLookup !== lookup) return;
      lookup.busy = false;
      lookup.found = false;
      renderRequestState(requestText("Could not read site storage.", "저장된 신청 번호를 읽지 못했습니다."));
    });
  }

  function requestAction() {
    if (sendingRequest) return sendingRequest;
    if (!activeChannel) return "channel";
    if (readingNow) {
      const { key } = requestDraft();
      const pending = unconfirmedRequests.has(key) || (readingLookup?.key === key && readingLookup.found);
      return pending ? "lookup" : "reading";
    }
    if (unconfirmedRequests.size && unconfirmedRequests.has(requestDraft().key)) {
      return "retry";
    }
    return "submit";
  }

  function updateRequestState(outcome = "") {
    requestOutcome = outcome;
    readPendingTicket();
    renderRequestState();
  }

  function renderRequestState(storageProblem = "") {
    const action = requestAction();
    const looking = action === "lookup" || action === "checking";
    const recover = looking || action === "retry" || action === "retrying";
    const busy = action === "checking" || action === "retrying";
    const submit = $("request-submit");
    const feedback = $("req-feedback");
    // Space activates the focused button on keyup. A reading can end while
    // it is down, so a receipt check and a resubmission need distinct nodes.
    const active = looking ? lookupRequest : recover ? retryRequest : null;
    const leaving = document.activeElement !== active
      && (document.activeElement === retryRequest || document.activeElement === lookupRequest);
    submit.disabled = action !== "submit";
    submit.hidden = recover;
    for (const button of [retryRequest, lookupRequest]) {
      if (!button) continue;
      button.hidden = button !== active;
      button.disabled = button !== active;
      // Keep the triggering button focused while its reply is outstanding.
      // submitRequest also rejects a repeated activation while busy.
      button.setAttribute("aria-disabled", String(button !== active || busy));
      button.setAttribute("aria-busy", String(button === active && busy));
    }
    const notice = {
      reading: readingText(),
      lookup: readingText(),
      channel: requestText("Waiting for a channel…", "채널을 확인하고 있어요."),
      sending: requestText("Sending…", "보내는 중…"),
      retrying: requestText("Retrying…", "다시 시도하는 중…"),
      checking: requestText("Checking receipt…", "접수증 확인 중…"),
      retry: requestText(
        "No receipt yet. Retry to send only if the station did not receive it.",
        "접수증을 받지 못했어요. 다시 시도하면 미접수일 때만 새로 등록합니다.",
      ),
    }[action];
    feedback.setAttribute("aria-busy", String(Boolean(readingLookup?.busy)));
    const message = [requestOutcome, storageProblem, notice].filter(Boolean).join(" ");
    if (feedback.textContent !== message) feedback.textContent = message;
    // Enter can still be down when a retry finishes. Never transfer that
    // key to the control that would submit a new request.
    if (leaving) feedback.focus();
  }

  window.addEventListener?.("focus", () => {
    if (readingNow && !sendingRequest) {
      readPendingTicket(true);
      renderRequestState();
    }
  });

  // A waiting request would hold back the reading, so the server refuses it too.
  function closeRequestsForReading(reading) {
    if (readingNow === reading) return;
    readingNow = reading;
    liveRoom?.reading(reading);
    readingEpoch += 1;
    updateRequestState();
  }

  function configureRequests(locale) {
    koreanRequests = /^ko([_-]|$)/i.test(locale || window.navigator?.language || "");
    const form = $("request-form");
    const lang = koreanRequests ? "ko" : "en";
    if (form.lang === lang) return;
    form.lang = lang;
    document.documentElement?.setAttribute?.("lang", lang);
    const labels = {
      "req-heading": requestText("Request a song", "신청곡과 사연"),
      "req-name-label": requestText("Your name", "이름"),
      "req-song-label": requestText("Song, artist or music link", "곡명, 가수 또는 음악 링크"),
      "req-search": requestText("Search", "검색"),
      "req-note-label": requestText("Message for the host (optional)", "DJ에게 남길 사연 (선택)"),
      "request-submit": requestText("Send request", "신청하기"),
      "request-lookup": requestText("Check receipt only", "접수증만 확인"),
      "request-retry": requestText("Retry same request", "같은 신청 다시 시도"),
      "react-enjoy": requestText("Nice", "좋아요"),
      "react-music": requestText("Track", "노래 좋다"),
      "react-talk": requestText("Talk", "이야기 좋다"),
      "scripts-heading": requestText("Script History", "방송에서 한 이야기"),
      "filter-all": requestText("All", "모두"),
      "filter-voice": requestText("DJ & Panel", "이야기"),
      "filter-spot": requestText("CM & Spots", "광고 · 안내"),
      "scripts-latest": requestText("Back to Latest Scripts", "지금 이야기로 돌아가기"),
      "scripts-more": requestText("Load Older Scripts", "지난 이야기 더 보기"),
      "up-next-heading": requestText("Up Next", "다음 순서"),
      "replay-badge": requestText("PAST BROADCAST", "지난 방송"),
      "replay-back": requestText("Previous line", "이전 말"),
      "replay-next": requestText("Next line", "다음 말"),
      "replay-close": requestText("Back to live", "생방송으로 돌아가기"),
      "replay-heading": requestText("Past broadcasts", "지난 방송 다시 듣기"),
      "replay-about": requestText("Talk from the last seven days. Songs show their titles only.",
        "최근 7일 동안 방송에서 한 이야기입니다. 노래는 제목만 보여 드립니다."),
      "played-heading": requestText("Recently Played", "앞서 나온 노래"),
      "playlist-retry": requestText("Retry Playlist", "최근 노래 다시 불러오기"),
    };
    for (const [id, text] of Object.entries(labels)) {
      const el = $(id);
      if (el) el.textContent = text;
    }
    renderPlaylistControls();
    $("req-listener").placeholder = requestText("Listener", "청취자");
    requestQuery.placeholder = requestText("Song title or artist", "곡명 또는 가수 이름");
    $("req-note").placeholder = requestText("Say hello or share a story", "이 곡을 듣고 싶은 이유가 있나요?");
    updateRequestState();
  }

  function searchStatus(message = "", state = "") {
    if (!status) return;
    const chosen = !composing && selection?.value === requestQuery.value.trim()
      ? requestText(`Selected · ${selection.label}`, `선택한 곡 · ${selection.label}`) : "";
    status.textContent = [chosen, message].filter(Boolean).join(" · ");
    status.setAttribute?.("data-state", state || (chosen ? "selected" : ""));
  }

  function closeSearch() {
    discoverSeq += 1;
    window.clearTimeout(discoverTimer);
    discovering?.controller.abort();
    discovering = null;
    results.hidden = true;
    results.textContent = "";
    searchStatus();
  }

  function clearChoice() {
    selection = null;
    $("req-track-id").value = "";
    $("req-video").value = "";
  }

  if (!isMiniPopup) liveRoom = window.RadioLiveRoom?.bind({
    language: requestText,
    channel: () => activeChannel,
    interrupt() {
      const tuned = window.RadioPlayer?.isTuned();
      replay?.stop({ rejoin: false });
      if (tuned) toggleListening();
      return () => {
        if (tuned && !window.RadioPlayer.isTuned()) toggleListening();
      };
    },
    useDraft({ channel, query, note }) {
      if (channel !== activeChannel || readingNow || sendingRequest || composing) return;
      if ((requestQuery.value || $("req-note").value) && !window.confirm(requestText(
        "Replace the song and note already in the form?", "신청 화면에 쓰던 곡과 사연을 이 초안으로 바꿀까요?",
      ))) return;
      clearChoice();
      closeSearch();
      voiceDraftChannel = channel;
      requestQuery.value = query;
      $("req-note").value = note;
      updateRequestState(requestAction() === "submit" ? requestText(
        "Draft only. Review before sending.", "아직 보내지 않았어요. 내용을 확인하고 신청해 주세요.",
      ) : "");
      return () => requestQuery.focus();
    },
  });

  function chooseTrack(item, label) {
    closeSearch();
    const catalog = item.provider === "catalog" && item.id;
    const direct = ["spotify", "apple_music", "soundcloud"].includes(item.provider)
      && typeof item.ref === "string" && item.ref.trim();
    // A text result from Apple includes a song ID but its ref may only be a title.
    const apple = item.provider === "itunes" && /^[1-9][0-9]{0,19}$/.test(item.apple_song);
    requestQuery.value = direct || label;
    $("req-track-id").value = catalog ? item.id : "";
    const video = typeof item.video === "string" && VIDEO_RE.test(item.video) ? item.video : "";
    $("req-video").value = video;
    // Keep the title on screen. The DJ can look up a video ID directly,
    // whereas a title with an ID in parentheses becomes a free-text search.
    let query = requestQuery.value;
    if (apple) query = `https://music.apple.com/${stationCountry}/song/${item.apple_song}`;
    if (item.provider === "youtube" && video) query = video;
    selection = { label, value: requestQuery.value.trim(), query };
    updateRequestState();
    searchStatus();
  }

  async function findSongs(q, seq) {
    if (seq !== discoverSeq) return;
    const ctrl = new AbortController();
    discovering = { query: q, controller: ctrl };
    searchStatus(requestText("Searching…", "곡을 찾고 있습니다…"));
    try {
      const data = await fetchJson(`/discover?q=${encodeURIComponent(q)}&limit=6`, ctrl.signal);
      if (seq !== discoverSeq) return;
      if (!Array.isArray(data.items)) throw new Error("Invalid discovery response");
      if (!data.items.length) {
        searchStatus(requestText("No matches. Try the artist or paste a music link.",
          "검색 결과가 없습니다. 가수 이름으로 찾거나 음악 링크를 붙여 넣어 보세요."));
        return;
      }
      for (const item of data.items) {
        const label = `${item.artist} - ${item.title}`;
        const button = document.createElement("button");
        button.type = "button";
        button.className = "discover-item";
        button.textContent = label;
        if (item.store) {
          const store = document.createElement("small");
          store.textContent = item.store === "Catalog" ? requestText("Station catalog", "방송국 목록") : item.store;
          button.appendChild(store);
        }
        button.addEventListener("click", () => {
          if (seq === discoverSeq) chooseTrack(item, label);
        });
        results.appendChild(button);
      }
      results.hidden = false;
      searchStatus(requestText(`${data.items.length} results · Choose a track`, `검색 결과 ${data.items.length}곡 · 들을 곡을 골라 주세요`));
    } catch (err) {
      if (seq !== discoverSeq) return;
      searchStatus(err.status === 429
        ? requestText("Too many searches. Try again in a minute.", "검색이 많아 잠시 쉬고 있습니다. 1분 뒤 다시 시도해 주세요.")
        : requestText("Search failed. Try again or send the title directly.", "검색에 실패했습니다. 다시 검색하거나 곡명으로 신청해 주세요."), "error");
    } finally {
      if (discovering?.controller === ctrl) discovering = null;
    }
  }

  function search(immediate = false) {
    if (composing) return;
    const q = requestQuery.value.trim();
    if (selection?.value !== q) clearChoice();
    updateRequestState();
    if (discovering?.query === q) return;
    closeSearch();
    if (selection && !immediate) return;
    if (!q) {
      if (immediate) searchStatus(requestText("Enter a song or artist.", "곡명이나 가수 이름을 입력해 주세요."));
      return;
    }
    const seq = discoverSeq;
    if (immediate) return findSongs(q, seq);
    discoverTimer = window.setTimeout(() => findSongs(q, seq), 300);
  }

  configureRequests();
  for (const id of ["req-listener", "req-note"]) {
    $(id).addEventListener("input", () => updateRequestState());
  }
  $("req-listener").addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.defaultPrevented || event.isComposing || event.keyCode === 229) return;
    event.preventDefault();
    if (!event.repeat) requestQuery.focus();
  });
  requestQuery.addEventListener("compositionstart", () => {
    composing = true;
    closeSearch();
  });
  requestQuery.addEventListener("compositionend", () => {
    composing = false;
    search();
  });
  requestQuery.addEventListener("input", (event) => {
    if (!composing && !event?.isComposing) search();
  });
  requestQuery.addEventListener("keydown", (event) => {
    if (event.defaultPrevented || composing || event.isComposing || event.keyCode === 229) return;
    if (event.key === "Enter") {
      event.preventDefault();
      if (!event.repeat) search(true);
    } else if (event.key === "Escape") closeSearch();
  });
  $("req-search")?.addEventListener("click", () => search(true));

  async function submitRequest(action) {
    if (composing) return;
    if (requestAction() !== action) return updateRequestState();
    const checking = action === "lookup";
    const { entered, chosen, listener, payload, key } = requestDraft();
    if (!entered) {
      updateRequestState(requestText("Enter a song or artist.", "신청할 곡이나 가수 이름을 입력해 주세요."));
      return;
    }
    closeSearch();
    const changed = () => composing || chosen !== selection || entered !== requestQuery.value.trim()
      || listener !== $("req-listener").value.trim() || payload.note !== $("req-note").value.trim()
      || payload.channel !== activeChannel;
    let ticket = unconfirmedRequests.get(key);
    const unconfirmed = () => {
      unconfirmedRequests.set(key, ticket);
      return requestDraft().key !== key
        ? requestText("Previous request unconfirmed.", "앞선 신청의 접수 여부를 확인할 수 없습니다.") : "";
    };
    const submittedChannel = channelSeq;
    const submittedEpoch = readingEpoch;
    sendingRequest = checking ? "checking" : action === "retry" ? "retrying" : "sending";
    updateRequestState();
    let outcome = "";
    try {
      if (checking && !ticket) {
        ticket = await window.RadioRequestReceipts.lookup(key);
        if (!ticket) {
          if (readingLookup?.key === key) readingLookup = null;
          outcome = requestText("No pending ID for these details. No request was sent.",
            "이 내용으로 확인할 신청 번호가 없어 전송하지 않았어요.");
          return;
        }
      }
      if (!ticket && action === "submit") {
        try {
          ticket = await window.RadioRequestReceipts.reserve(key, payload.channel);
        } catch {
          outcome = requestText("Not sent. Check site storage permissions and reload the receiver.",
            "신청 번호를 확인하지 못해 보내지 않았어요. 사이트 저장 권한을 확인하고 새로고침해 주세요.");
          return;
        }
      }
      if (!ticket) return;
      if ((!checking && readingNow) || submittedChannel !== channelSeq) {
        outcome = requestText("The programme changed before sending.", "전송 전에 방송이 바뀌어 보내지 않았어요.");
        return;
      }
      const resp = await fetch("/request", {
        method: "POST",
        mode: "same-origin",
        redirect: "error",
        headers: { "Content-Type": "application/json" },
        credentials: "same-origin",
        body: JSON.stringify({ ...payload, submission_id: ticket.id, receipt_only: checking || undefined }),
      });
      const data = await resp.json();
      const receipt = resp.status === 201 && data?.accepted === true
        && typeof data.request_id === "string" && data.request_id.trim()
        && data.channel === payload.channel && typeof data.repeated === "boolean"
        && (!checking || data.repeated);
      const refused = resp.status >= 400 && resp.status < 500;
      const reading = resp.status === 409 && data?.reason === "reading_programme";
      const mismatch = resp.status === 409 && data?.reason === "submission_mismatch";
      let retained = false;
      if (receipt || mismatch) {
        unconfirmedRequests.delete(key);
        if (readingLookup?.key === key) readingLookup = null;
        try { await ticket.release(); } catch { retained = true; }
      }
      // Editing the next song does not change which programme refused this one.
      // A later channel or an already observed reopening supersedes that refusal.
      if (mismatch) {
        outcome = requestText("That ID belongs to different details. Review before making a new request.",
          "이전 접수 내역과 내용이 달라요. 새로 신청하기 전에 내용을 확인해 주세요.");
      } else if (receipt && data.repeated) {
        outcome = changed() || readingNow
          ? requestText("The earlier request was already received.", "앞선 신청은 이미 접수됐어요.")
          : requestText("Already received. Send again only for a new request.",
            "이미 접수된 신청입니다. 새로 신청하려면 한 번 더 눌러 주세요.");
      } else if (checking) {
        outcome = requestText("No receipt confirmed. No new request was sent.",
          "접수증을 확인하지 못했어요. 새 신청은 보내지 않았습니다.");
      } else if (!receipt && !refused) {
        outcome = unconfirmed();
      } else if (reading && submittedChannel === channelSeq
          && submittedEpoch === readingEpoch) {
        refusedThrough = onAirSeq;
        closeRequestsForReading(true);
      } else if (changed() || reading) {
        outcome = receipt
          ? requestText("Previous request sent.", "앞서 신청한 곡을 방송국에 보냈습니다.")
          : requestText("Previous request failed.", "앞선 신청을 보내지 못했습니다.");
      } else if (refused) {
        outcome = resp.status === 429
          ? requestText("Too many requests. Try again later.", "신청이 많습니다. 잠시 후 다시 신청해 주세요.")
          : requestText(data?.error || "Request failed", "신청하지 못했습니다. 곡명이나 링크를 확인해 주세요.");
      } else {
        outcome = requestText("Request sent to the studio!", "방송국에 신청곡을 보냈습니다.");
        voiceDraftChannel = null;
        requestQuery.value = "";
        $("req-note").value = "";
        clearChoice();
        closeSearch();
      }
      if (retained) outcome += " " + requestText("The browser could not clear the previous ID.",
        "브라우저에서 이전 신청 번호를 지우지 못했습니다.");
    } catch (_) {
      outcome = checking
        ? requestText("Could not check the receipt.", "접수증을 확인하지 못했어요.")
        : unconfirmed();
    } finally {
      sendingRequest = null;
      updateRequestState(outcome);
      if (ticket) inbox?.changed(payload.channel);
    }
  }
  $("request-form").addEventListener("submit", ev => {
    ev.preventDefault();
    return submitRequest("submit");
  });
  lookupRequest?.addEventListener("click", () => submitRequest("lookup"));
  retryRequest?.addEventListener("click", () => submitRequest("retry"));
  const appleBtn = $("apple-connect-btn");
  if (appleBtn) {
    appleBtn.addEventListener("click", async () => {
      if (!window.RadioPlayer || typeof window.RadioPlayer.connectAppleMusic !== "function") return;
      appleBtn.disabled = true;
      try {
        await window.RadioPlayer.connectAppleMusic();
        window.RadioPlayer?.syncAppleButton?.();
      } catch (_) {
        const isKo = window.RadioListening?.isKorean || /^ko([_-]|$)/i.test(document.documentElement?.lang || "");
        appleBtn.textContent = isKo ? "Apple Music 연결 실패" : "Apple Music Unavailable";
      } finally {
        appleBtn.disabled = false;
      }
    });
  }

  const spotifyBtn = $("spotify-sync-btn");
  if (spotifyBtn) {
    spotifyBtn.addEventListener("click", () => {
      window.RadioPlayer?.syncSoloist(activeChannel || undefined);
    });
  }

  for (const id of ["mini-player-btn", "dock-mini-btn"]) {
    const miniBtn = $(id);
    if (miniBtn) {
      miniBtn.addEventListener("pointerdown", () => {
        window.RadioPlayer?.primeMiniPlayer?.();
      });
      miniBtn.addEventListener("click", async () => {
        const res = await window.RadioPlayer?.openMiniPlayer?.(activeChannel || undefined);
        const mainMiniBtn = $("mini-player-btn");
        if (mainMiniBtn) {
          mainMiniBtn.setAttribute("aria-pressed", res?.active ? "true" : "false");
        }
        if (res?.stoppedOpener) {
          const tuneBtn = $("tune");
          if (tuneBtn) {
            tuneBtn.textContent = window.RadioListening?.tuneLabel?.(false) || "Tune In";
            tuneBtn.classList?.remove?.("is-tuned");
          }
        }
      });
    }
  }

  const dockCloseBtn = $("dock-close-btn");
  if (dockCloseBtn) {
    dockCloseBtn.addEventListener("click", () => {
      window.RadioPlayer?.undock?.();
    });
  }

  $("playlist-retry")?.addEventListener("click", () => {
    if (recentTracks.failure && !recentTracks.request) refreshPlaylist(null);
  });
  $("more").addEventListener("click", () => {
    if (playlistNextBefore !== null) refreshPlaylist(playlistNextBefore);
  });

  const scriptsLatestBtn = $("scripts-latest");
  if (scriptsLatestBtn) {
    scriptsLatestBtn.addEventListener("click", () => {
      resetScripts();
      refreshScripts(null);
    });
  }

  const scriptsMoreBtn = $("scripts-more");
  if (scriptsMoreBtn) {
    scriptsMoreBtn.addEventListener("click", () => {
      if (scriptCursor) refreshScripts(scriptCursor);
    });
  }

  document.querySelectorAll("[data-script-filter]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const nextFilter = btn.getAttribute("data-script-filter") || "all";
      if (nextFilter === scriptFilter) return;
      scriptFilter = nextFilter;
      resetScripts();
      document.querySelectorAll("[data-script-filter]").forEach((b) => {
        const active = (b.getAttribute("data-script-filter") || "all") === scriptFilter;
        b.classList.toggle("is-selected", active);
        b.setAttribute("aria-pressed", active ? "true" : "false");
      });
      refreshScripts(null);
    });
  });

  activeAbort = new AbortController();
  window.RadioPlayer?.setOnProviderRetry?.(() => refreshOnAir({ scheduled: true, cue: true }));
  if (window.RadioPlayer && typeof window.RadioPlayer.setOnTrackEnded === "function") {
    window.RadioPlayer.setOnTrackEnded((event) => {
      if (!latestSnapshot && onAirFailures >= ON_AIR_FAIL_STOP_THRESHOLD) clearNowPlaying();
      if (event?.discardSnapshot) {
        window.RadioStudioWatch?.observe(null);
        latestSnapshot = null;
        lastOnAir = null;
        cancelHandover();
        relaySource(false);
        $("np-title").textContent = "Tuning...";
        $("np-kind").textContent = "";
        $("np-speaker").textContent = "";
        $("np-text").hidden = true;
        $("ext-link").hidden = true;
        $("up-next-wrap").hidden = true;
        renderStage(null);
        updateProgress();
      } else if (event?.finishedVoiceId && event.finishedVoiceId === speechId(latestSnapshot?.data)) {
        // The station has already cut. Let its read deliver the next line
        // even if the previous recording finishes late on this device.
        const cut = currentCut(event.finishedVoiceId);
        if (cut) {
          cut.finished = true;
          return refreshOnAir({ scheduled: true });
        }
      }
      return refreshOnAir();
    });
  }
  if (window.RadioPlayer && typeof window.RadioPlayer.setOnPendingFlushed === "function") {
    window.RadioPlayer.setOnPendingFlushed((deferredData, extraDrift) => {
      if (deferredData && (!activeChannel || !deferredData.channel || deferredData.channel.id === activeChannel)) {
        renderOnAir(deferredData, undefined, extraDrift);
      }
    });
  }
  window.RadioPlayer?.setOnHandoff?.((data, extra) => renderOnAir(data, undefined, extra));
  window.RadioPlayer?.setOnToggleTune?.(() => toggleListening());
  refreshAll({ initial: true });
  if (isMiniPopup && window.RadioPlayer && !window.RadioPlayer.isTuned?.()) {
    try {
      const maybePromise = toggleListening();
      maybePromise?.catch?.(() => {});
    } catch (_) {}
  }
  window.setInterval(() => {
    // The device can exit without a station change. Check the first native
    // start on the next normal tick, then let regular snapshots follow it.
    const checkDevice = onAirReads.size === 0 && window.RadioPlayer?.takeSoloistCheck?.();
    if (checkDevice || !sseOpen || !lastOnAir || latestSnapshot?.data?.continuity
        || onAirFailures > 0 || (Date.now() - lastOnAirReceivedAt) >= 10000) {
      return refreshOnAir({ scheduled: true });
    }
    return undefined;
  }, 3000);
  window.setInterval(() => {
    refreshStation();
    refreshPlaylist(null);
    refreshScripts(null);
  }, 30000);
  window.setInterval(updateProgress, 1000);
  if (typeof document.addEventListener === "function") {
    document.addEventListener("visibilitychange", () => {
      reportRequest += 1;
      reportListening();
      if (document.visibilityState !== "visible" || pageSuspended || !window.RadioPlayer?.isTuned?.()) return;
      window.RadioPlayer.onVisible?.();
      refreshOnAir();
    });
  }
  if (typeof window.addEventListener === "function") {
    window.addEventListener("pagehide", () => {
      reportListening(true);
      pageSuspended = true;
      cancelAirReads();
      forgetPlayback();
      channelSeq += 1; // Ignore responses started before this page was cached.
      recentTracks.request = null;
      olderTracks.request = null;
      renderPlaylistControls();
      closeEvents();
      syncSseUi("polling");
    });
    window.addEventListener("pageshow", (event) => {
      if (!event.persisted || !pageSuspended) return;
      pageSuspended = false;
      // The player has already restored listening from the back/forward cache.
      reportListening();
      refreshAll();
    });
  }
})();
