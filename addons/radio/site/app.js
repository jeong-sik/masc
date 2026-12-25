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
  let playlistSeq = 0;
  let scriptRequest = null;
  let discoverSeq = 0;
  let activeAbort = null;
  const onAirReads = new Set();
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
      ? "LIVE PUSH"
      : (mode === "reconnecting" ? "RECONNECT" : "POLLING");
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
        back: $("report-back"), replay: $("report-replay"), message: $("report-message"), load: window.RadioPlayer.loadYouTubeAPI,
        readyMs: window.RadioPlayer.providerReadyMs, level: window.RadioPlayer.reportLevel,
        frameVisible: window.RadioPlayer.frameVisible, loaded: window.RadioPlayer.youtubeLoadedFraction,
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
    btn.textContent = isMuted ? "MUTE" : "VOL";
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
    if (typeof urlStr !== "string") return "Open link";
    try {
      const host = new URL(urlStr).hostname.toLowerCase();
      if (host === "youtube.com" || host.endsWith(".youtube.com") || host === "youtu.be") return "Open on YouTube";
      if (host === "music.apple.com") return "Open in Apple Music";
      if (host === "open.spotify.com") return "Open in Spotify";
      if (host === "soundcloud.com" || host === "www.soundcloud.com") return "Open on SoundCloud";
    } catch (_) {}
    return "Open link";
  }

  function clearNowPlaying(keepStationCredit = false) {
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
    $("live-state").textContent = "CONNECTING";
    $("show-title").textContent = "Tuning...";
    for (const id of ["channel-freq", "show-meta", "playlist", "shows", "schedule-heading"]) {
      const el = $(id);
      if (el) el.textContent = "";
    }
    $("more").hidden = true;
    clearNowPlaying();
    renderReactions({});
    syncSseUi("polling");
  }

  function cancelHandover() {
    if (handoverTimer) window.clearTimeout(handoverTimer.handle);
    handoverTimer = null;
  }

  function forgetPlayback() {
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
    window.RadioListening?.closePanel();
    window.RadioWeather?.configure(null);
    channelSeq += 1;
    onAirSeq += 1;
    stationSeq += 1;
    playlistSeq += 1;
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
    refreshAll();
  }

  function formatSlotHours(show) {
    if (!show || typeof show.start_hour !== "number" || typeof show.end_hour !== "number") return "";
    return `${String(show.start_hour).padStart(2, "0")}:00-${String(show.end_hour).padStart(2, "0")}:00`;
  }

  function channelScheduleLabel(mode, onSchedule) {
    if (mode === "scheduled") return onSchedule === false ? "Scheduled · Off Hours" : "Scheduled";
    if (mode === "on_demand") return "On-Demand";
    return "Continuous";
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
          sub.textContent = `Next ${nextHh} · ${ch.next_show.title}`;
        } else if (state === "off_schedule") {
          sub.textContent = "Off schedule";
        } else if (ch.schedule_mode === "on_demand") {
          sub.textContent = state === "waiting" ? "On-demand · Standby" : "On-demand";
        } else {
          sub.textContent = ch.credit || "Continuous";
        }
        const badgeClass = state === "live" ? " live" : (state === "waiting" ? " waiting" : "");
        badge.className = "ch-state-pill" + badgeClass;
        badge.textContent = {
          live: "ON AIR", waiting: "STANDBY", off_schedule: "OFF HRS", reconnecting: "RECONNECTING",
        }[state] || "OFF";
      }
      if (selected) activeDial = { id: ch.id, showState };
      if (selected && onAirFailures >= ON_AIR_FAIL_STOP_THRESHOLD) showState("reconnecting");
      else showState(selected && ch.id === lastOnAir?.channel?.id ? lastOnAir.state : ch.state);
      btn.appendChild(badge);

      btn.addEventListener("click", () => switchChannel(ch.id));
      bar.appendChild(btn);
    }
  }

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
        ? "On-demand channel (no fixed schedule)"
        : "Continuous broadcast";
      box.appendChild(empty);
      return;
    }
    for (const s of schedule) {
      const det = document.createElement("details");
      if (s.is_current) {
        det.className = "is-current";
        det.open = true;
      }
      const sum = document.createElement("summary");
      const hh = `${String(s.start_hour).padStart(2, "0")}:00-${String(s.end_hour).padStart(2, "0")}:00`;
      const panels = Array.isArray(s.panelist_credits) && s.panelist_credits.length
        ? ` · Panel: ${s.panelist_credits.join(", ")}`
        : "";
      if (s.is_current) {
        const nowTag = document.createElement("span");
        nowTag.className = "show-now-tag";
        nowTag.textContent = "NOW";
        sum.appendChild(nowTag);
      }
      const sumText = document.createElement("span");
      sumText.textContent = `${hh}  ${s.title}` + (s.credit ? ` · ${s.credit}` : "") + panels;
      sum.appendChild(sumText);
      det.appendChild(sum);
      if (Array.isArray(s.panelist_credits) && s.panelist_credits.length) {
        const pWrap = document.createElement("div");
        pWrap.className = "show-panels";
        for (const pName of s.panelist_credits) {
          const chip = document.createElement("span");
          chip.className = "panel-chip";
          chip.textContent = pName;
          pWrap.appendChild(chip);
        }
        det.appendChild(pWrap);
      }
      if (s.concept || s.topic || s.sound) {
        const desc = document.createElement("p");
        desc.className = "show-desc";
        desc.textContent = [s.concept, s.topic, s.sound].filter(Boolean).join(" / ");
        det.appendChild(desc);
      }
      box.appendChild(det);
    }
  }

  function renderPlaylist(items, append) {
    const ul = $("playlist");
    const moreBtn = $("more");
    if (!ul) return;
    if (append) {
      const existingIds = new Set(playlistItems.map((x) => x.id));
      for (const item of items) {
        if (!existingIds.has(item.id)) playlistItems.push(item);
      }
    } else if (playlistItems.length > 0) {
      const known = new Set(items.map((x) => x.id));
      const tail = playlistItems.filter((x) => !known.has(x.id));
      playlistItems = [...items, ...tail];
    } else {
      playlistItems = [...items];
    }

    ul.textContent = "";
    if (!playlistItems.length) {
      const li = document.createElement("li");
      li.className = "muted";
      li.textContent = "No tracks played on this channel yet";
      ul.appendChild(li);
    } else {
      for (const item of playlistItems) {
        const li = document.createElement("li");
        const left = document.createElement("span");
        const tr = item.track;
        if (tr && tr.video && VIDEO_RE.test(tr.video)) {
          const a = document.createElement("a");
          a.className = "ext-link";
          a.href = `https://www.youtube.com/watch?v=${tr.video}`;
          a.target = "_blank";
          a.rel = "noopener noreferrer";
          a.textContent = item.title || `${tr.artist} - ${tr.title}`;
          left.appendChild(a);
        } else if (tr && safeHttpsUrl(tr.url)) {
          const a = document.createElement("a");
          a.className = "ext-link";
          a.href = safeHttpsUrl(tr.url);
          a.target = "_blank";
          a.rel = "noopener noreferrer";
          a.textContent = item.title || `${tr.artist} - ${tr.title}`;
          left.appendChild(a);
        } else {
          left.textContent = item.title || "Track";
        }
        const right = document.createElement("span");
        right.className = "muted";
        right.textContent = item.started_at
          ? new Date(item.started_at * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })
          : "";
        li.appendChild(left);
        li.appendChild(right);
        ul.appendChild(li);
      }
    }
    if (moreBtn) moreBtn.hidden = !playlistNextBefore;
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
    if (seg.programme_music?.kind === "opening") return "OPENING";
    if (seg.programme_music?.kind === "signal") return "SIGNAL";
    if (seg.programme_music?.kind === "gap") return "MUSIC";
    if (seg.kind === "spot") return seg.is_newsroom ? "NEWSROOM SPOT" : spotLabel;
    if (seg.is_standby) return "STANDBY RELIEF";
    if (seg.is_newsroom) return "NEWSROOM";
    return seg.is_panel ? "PANEL" : hostLabel;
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
        ? "No CM or station spots aired on this channel yet"
        : (scriptFilter === "voice"
          ? "No DJ or panel scripts on this channel yet"
          : "No broadcast scripts recorded on this channel yet");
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

        const badge = document.createElement("span");
        badge.className = "script-badge";
        badge.textContent = item.source ? "NEWS" : speechLabel(item, "DJ", "CM / SPOT");
        meta.appendChild(badge);

        const speaker = document.createElement("span");
        speaker.className = "script-speaker";
        speaker.textContent = item.speaker || (isSpot ? "Station" : "Host");
        meta.appendChild(speaker);

        if (isSpot && item.title && item.title !== item.speaker) {
          const titleEl = document.createElement("span");
          titleEl.className = "script-title";
          titleEl.textContent = `· ${item.title}`;
          meta.appendChild(titleEl);
        }

        if (isLive) {
          const liveTag = document.createElement("span");
          liveTag.className = "script-live-tag";
          liveTag.textContent = "ON AIR";
          meta.appendChild(liveTag);
        }

        const timeEl = document.createElement("time");
        timeEl.className = "script-time";
        timeEl.textContent = Number.isFinite(item.started_at)
          ? new Date(item.started_at * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })
          : "";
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
        stageImg.alt = stage.title || "Broadcast visual";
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
    const remSec = (data.state === "live" && data.playing && Number.isFinite(data.playing.remaining))
      ? Math.max(0, data.playing.remaining - (handoffDrift || 0))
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
      ? Math.min(0x7fffffff, Math.ceil(remSec * 1000) + 180)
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
      if (!pageSuspended && plan.channelSeq === channelSeq) refreshOnAir({ scheduled: true, cue: true });
    }, waitMs);
  }

  function renderOnAir(data, syncOptions, handoffDrift) {
    if (data === latestSnapshot?.data) scheduleHandover(data, handoffDrift);
    if (handoffDrift === undefined && window.RadioPlayer
        && window.RadioPlayer.sync(data, 0, syncOptions) === "deferred") return;
    const firstObservation = lastOnAir === null;
    if (report) {
      const cue = data.report_excerpt;
      const label = cue?.current ? report.label(cue) : "";
      $("open-report").hidden = !label;
      $("open-report").textContent = label;
      if (lastOnAir?.report_excerpt?.segment_id !== cue?.segment_id) $("report-message").textContent = "";
    }
    lastOnAir = data;
    // Keep the selected dial on the same snapshot as the audible segment.
    if (activeDial?.id === data.channel.id) activeDial.showState(data.state);
    lastOnAirReceivedAt = Date.now() - (handoffDrift || 0) * 1000;

    const pill = $("live-pill");
    const stateEl = $("live-state");
    pill.classList.toggle("is-live", data.state === "live");
    pill.classList.toggle("is-waiting", data.state === "waiting");
    pill.classList.toggle("is-off-schedule", data.state === "off_schedule");
    stateEl.textContent = data.state === "live"
      ? "ON AIR"
      : (data.state === "off_schedule"
        ? "OFF SCHEDULE"
        : (data.state === "waiting" ? "STANDBY" : "OFF AIR"));

    const modeLabel = channelScheduleLabel(data.channel.schedule_mode, data.channel.on_schedule);
    $("channel-freq").textContent = `${data.channel.frequency} · ${data.channel.name} · ${modeLabel}`;
    if (data.show && data.show.title) {
      $("show-title").textContent = data.show.title;
    } else if (data.stage && data.stage.title) {
      $("show-title").textContent = data.stage.title;
    } else if (data.state === "off_schedule") {
      $("show-title").textContent = `${data.channel.name} (Off Schedule)`;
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
      metaParts.push(`Next broadcast: ${nextHh ? nextHh + " " : ""}${data.next_show.title}`);
    } else if (!metaParts.length && data.channel.description) {
      metaParts.push(data.channel.description);
    }
    $("show-meta").textContent = metaParts.join(" · ");
    currentSlotStart = (data.show && typeof data.show.start === "number") ? data.show.start : null;

    const extLink = $("ext-link");
    const npText = $("np-text");
    const npKindEl = $("np-kind");
    if (npKindEl && npKindEl.classList) {
      npKindEl.classList.remove("is-panel", "is-standby", "is-newsroom");
    }
    if (data.state === "live" && data.playing) {
      const seg = data.playing;
      const srcLabelMap = {
        youtube: "MUSIC · YOUTUBE",
        spotify: "MUSIC · SPOTIFY",
        apple_music: "MUSIC · APPLE",
        soundcloud: "MUSIC · SOUNDCLOUD",
        local: "MUSIC · LOCAL",
        vault: "MUSIC · VAULT",
      };
      const speech = speechLabel(seg, "HOST", "SPOT");
      const kindMap = {
        voice: speech,
        track: (seg.track && srcLabelMap[seg.track.source]) || "MUSIC",
        spot: speech,
      };
      npKindEl.textContent = kindMap[seg.kind] || "LIVE";
      if (npKindEl && npKindEl.classList) {
        npKindEl.classList.toggle("is-panel", Boolean(seg.is_panel));
        npKindEl.classList.toggle("is-standby", Boolean(seg.is_standby));
        npKindEl.classList.toggle("is-newsroom", Boolean(seg.is_newsroom));
      }
      $("np-speaker").textContent = seg.speaker || "";
      $("np-title").textContent = seg.title || (seg.track ? `${seg.track.artist} - ${seg.track.title}` : "On Air");

      if (seg.text) {
        npText.textContent = seg.text;
        npText.hidden = false;
      } else {
        npText.hidden = true;
      }

      if (seg.track && seg.track.video && VIDEO_RE.test(seg.track.video)) {
        extLink.href = `https://www.youtube.com/watch?v=${seg.track.video}`;
        extLink.textContent = "Open on YouTube";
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
      $("np-kind").textContent = (stage.mode || "STAGE").toUpperCase();
      $("np-speaker").textContent = (stage.chyron && stage.chyron.credit) || "";
      $("np-title").textContent = stage.title || "Live Stage";
      if (stage.subtitle) {
        npText.textContent = stage.subtitle;
        npText.hidden = false;
      } else {
        npText.hidden = true;
      }
      if (stage.video && VIDEO_RE.test(stage.video)) {
        extLink.href = `https://www.youtube.com/watch?v=${stage.video}`;
        extLink.textContent = "Open on YouTube";
        extLink.dataset.video = stage.video;
        extLink.hidden = false;
      } else if (stage.apple_music) {
        extLink.href = `https://music.apple.com/${stationCountry}/song/${stage.apple_music}`;
        extLink.textContent = "Open in Apple Music";
        delete extLink.dataset.video;
        extLink.hidden = false;
      } else if (stage.spotify_uri && stage.spotify_uri.startsWith("spotify:track:")) {
        extLink.href = `https://open.spotify.com/track/${stage.spotify_uri.split(":").pop()}`;
        extLink.textContent = "Open in Spotify";
        delete extLink.dataset.video;
        extLink.hidden = false;
      } else {
        delete extLink.dataset.video;
        extLink.hidden = true;
      }
    } else {
      $("np-kind").textContent = data.state === "off"
        ? "OFF AIR"
        : (data.state === "off_schedule" ? "OFF SCHEDULE" : "STANDBY");
      $("np-speaker").textContent = "";
      if (data.state === "off") {
        $("np-title").textContent = "Broadcast paused";
      } else if (data.state === "off_schedule") {
        const nextHh = formatSlotHours(data.next_show);
        $("np-title").textContent = data.next_show
          ? `Off schedule — Next: ${nextHh ? nextHh + " " : ""}${data.next_show.title}`
          : "No broadcast scheduled at this hour";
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
        const left = document.createElement("span");
        left.textContent = item.title || item.speaker || item.kind;
        const right = document.createElement("span");
        right.className = "muted";
        right.textContent = formatTime(item.duration);
        li.appendChild(left);
        li.appendChild(right);
        upList.appendChild(li);
      }
      upWrap.hidden = false;
    } else {
      upWrap.hidden = true;
    }

    renderStage(data);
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
      const schedHead = $("schedule-heading");
      if (schedHead) {
        schedHead.textContent = selectedObj ? `Schedule · ${selectedObj.name}` : "Channel Schedule";
      }
      renderSchedule(data.schedule, selectedObj ? selectedObj.schedule_mode : "");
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

  async function readOnAir({ scheduled = false, cue = false, segmentCue = false } = {}) {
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
      const data = await readAir(read);
      fetching = false;
      if (mySeq !== channelSeq || !onAirReads.has(read)) return;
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
      latestSnapshot = { data, receivedAt: Date.now() };
      report?.update(data.report_excerpt, data);
      if (report && previousReport?.segment_id !== data.report_excerpt?.segment_id && scriptItems.length) {
        renderScripts();
      }
      // Admission follows the station even while the player finishes an earlier voice.
      // A poll started before a refusal cannot reopen the form.
      if (read.seq > refusedThrough) closeRequestsForReading(data.show?.format === "reading");
      renderOnAir(data, recovery);
    } catch (err) {
      if (mySeq !== channelSeq || !onAirReads.has(read)) return;
      if (err && err.name === "AbortError") return;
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
        activeDial?.showState("reconnecting");
        if (scriptItems.length) renderScripts();
        if (!finishing) window.RadioPlayer?.stop({ interrupted });
        clearNowPlaying(finishing);
        const pill = $("live-pill");
        const stateEl = $("live-state");
        if (pill) {
          pill.classList.remove("is-live", "is-waiting", "is-off-schedule");
        }
        if (stateEl) stateEl.textContent = "RECONNECTING";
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
    const mySeq = channelSeq;
    const myPlaylistSeq = before ? playlistSeq : (playlistSeq += 1);
    const sig = activeAbort ? activeAbort.signal : undefined;
    try {
      const q = new URLSearchParams();
      if (activeChannel) q.set("ch", activeChannel);
      q.set("limit", String(PLAYLIST_PAGE_SIZE));
      if (before) q.set("before", String(before));
      const data = await fetchJson(`/playlist?${q.toString()}`, sig);
      if (mySeq !== channelSeq || (!before && myPlaylistSeq !== playlistSeq)) return;
      const hasMore = Array.isArray(data.items) && data.items.length >= PLAYLIST_PAGE_SIZE && Boolean(data.next_before);
      if (before) {
        playlistNextBefore = hasMore ? data.next_before : null;
        renderPlaylist(data.items, true);
      } else {
        if (!playlistItems.length) playlistNextBefore = hasMore ? data.next_before : null;
        renderPlaylist(data.items, false);
      }
    } catch (_) {}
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
      if (list && !scriptItems.length) list.textContent = "Could not load scripts. Retrying shortly.";
    } finally {
      if (request === scriptRequest) {
        scriptRequest = null;
        if (more) more.disabled = false;
        if (request.refreshAgain) refreshScripts(null);
      }
    }
  }

  async function refreshAll() {
    const mySeq = channelSeq;
    await refreshStation();
    if (mySeq !== channelSeq || pageSuspended) return;
    connectEvents();
    await Promise.all([refreshOnAir(), refreshPlaylist(null), refreshScripts(null)]);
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
    reportRequest += 1;
    if (!window.RadioPlayer) return;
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
  let readingNow = false;
  let readingEpoch = 0;
  let refusedThrough = 0;
  let sendingRequest = false;
  const readingText = () => requestText(
    "Requests are closed while the station reads a book.", "낭독 시간에는 신청을 받지 않습니다.",
  );
  // The form stays closed for the whole reading, so its notice outlives other messages.
  const restingFeedback = () => (readingNow ? readingText() : "");

  // A waiting request would hold back the reading, so the server refuses it too.
  function closeRequestsForReading(reading) {
    if (readingNow === reading) return;
    readingNow = reading;
    readingEpoch += 1;
    $("request-submit").disabled = reading || sendingRequest;
    $("req-feedback").textContent = restingFeedback();
  }

  function configureRequests(locale) {
    koreanRequests = /^ko([_-]|$)/i.test(locale || window.navigator?.language || "");
    const form = $("request-form");
    const lang = koreanRequests ? "ko" : "en";
    if (form.lang === lang) return;
    form.lang = lang;
    const labels = {
      "req-heading": requestText("Request a song", "신청곡과 사연"),
      "req-name-label": requestText("Your name", "이름"),
      "req-song-label": requestText("Song, artist or music link", "곡명, 가수 또는 음악 링크"),
      "req-search": requestText("Search", "검색"),
      "req-note-label": requestText("Message for the host (optional)", "DJ에게 남길 사연 (선택)"),
      "request-submit": requestText("Send request", "신청하기"),
    };
    for (const [id, text] of Object.entries(labels)) {
      const el = $(id);
      if (el) el.textContent = text;
    }
    $("req-listener").placeholder = requestText("Listener", "청취자");
    requestQuery.placeholder = requestText("Song title or artist", "곡명 또는 가수 이름");
    $("req-note").placeholder = requestText("Say hello or share a story", "이 곡을 듣고 싶은 이유가 있나요?");
    if (readingNow) $("req-feedback").textContent = readingText();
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
    if (discovering?.query === q) return;
    if (selection?.value !== q) clearChoice();
    closeSearch();
    if (selection && !immediate) return;
    $("req-feedback").textContent = restingFeedback();
    if (!q) {
      if (immediate) searchStatus(requestText("Enter a song or artist.", "곡명이나 가수 이름을 입력해 주세요."));
      return;
    }
    const seq = discoverSeq;
    if (immediate) return findSongs(q, seq);
    discoverTimer = window.setTimeout(() => findSongs(q, seq), 300);
  }

  configureRequests();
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

  $("request-form").addEventListener("submit", async (ev) => {
    ev.preventDefault();
    const submitBtn = $("request-submit");
    if (submitBtn.disabled || composing) return;
    const fb = $("req-feedback");
    const entered = requestQuery.value.trim();
    if (!entered) {
      fb.textContent = requestText("Enter a song or artist.", "신청할 곡이나 가수 이름을 입력해 주세요.");
      return;
    }
    const chosen = selection?.value === entered ? selection : null;
    const listener = $("req-listener").value.trim();
    const payload = {
      channel: activeChannel || undefined,
      listener: listener || requestText("Listener", "청취자"),
      query: chosen?.query || entered,
      note: $("req-note").value.trim(),
    };
    if (chosen && $("req-track-id").value) payload.track_id = $("req-track-id").value;
    if (chosen && $("req-video").value) payload.video = $("req-video").value;
    closeSearch();
    const changed = () => composing || chosen !== selection || entered !== requestQuery.value.trim()
      || listener !== $("req-listener").value.trim() || payload.note !== $("req-note").value.trim()
      || payload.channel !== (activeChannel || undefined);
    const submittedChannel = channelSeq;
    const submittedEpoch = readingEpoch;
    sendingRequest = true;
    submitBtn.disabled = true;
    fb.textContent = requestText("Sending…", "보내는 중…");
    let outcome = "";
    try {
      const resp = await fetch("/request", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        credentials: "same-origin",
        body: JSON.stringify(payload),
      });
      const data = await resp.json();
      // Editing the next song does not change which programme refused this one.
      // A later channel or an already observed reopening supersedes that refusal.
      if (data.reason === "reading_programme" && submittedChannel === channelSeq
          && submittedEpoch === readingEpoch) {
        refusedThrough = onAirSeq;
        closeRequestsForReading(true);
      } else if (changed() || data.reason === "reading_programme") {
        outcome = resp.ok
          ? requestText("Previous request sent.", "앞서 신청한 곡을 방송국에 보냈습니다.")
          : requestText("Previous request failed.", "앞선 신청을 보내지 못했습니다.");
      } else if (!resp.ok) {
        outcome = resp.status === 429
          ? requestText("Too many requests. Try again later.", "신청이 많습니다. 잠시 후 다시 신청해 주세요.")
          : requestText(data.error || "Request failed", "신청하지 못했습니다. 곡명이나 링크를 확인해 주세요.");
      } else {
        outcome = requestText("Request sent to the studio!", "방송국에 신청곡을 보냈습니다.");
        requestQuery.value = "";
        $("req-note").value = "";
        clearChoice();
        closeSearch();
      }
    } catch (_) {
      outcome = changed()
        ? requestText("Previous request unconfirmed.", "앞선 신청의 접수 여부를 확인할 수 없습니다.")
        : requestText("Request unconfirmed. Check your connection.", "접수 여부를 확인할 수 없습니다. 연결을 확인해 주세요.");
    } finally {
      sendingRequest = false;
      submitBtn.disabled = readingNow;
      fb.textContent = [outcome, restingFeedback()].filter(Boolean).join(" ");
    }
  });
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

  $("more").addEventListener("click", () => {
    if (playlistNextBefore) refreshPlaylist(playlistNextBefore);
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
        latestSnapshot = null;
        lastOnAir = null;
        cancelHandover();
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
  refreshAll();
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
