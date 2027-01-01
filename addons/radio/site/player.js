/* Multi-channel, multi-source audio/video engine:
 * Web Audio AnalyserNode VU meter + Direct local/vault audio + YouTube + Spotify
 * Embed/IFrame API + Apple MusicKit JS v3 / Embed + SoundCloud Widget + Vault Video.
 */
(function () {
  "use strict";

  const VIDEO_RE = /^[A-Za-z0-9_-]{11}$/;
  const MEDIA_PATH_RE = /^\/media\/[0-9a-f]{64}$/;
  const TRACK_PATH_RE = /^\/track\/local:[A-Za-z0-9_-]{8,80}$/;
  const INTERVAL_PATH_RE = /^\/interval\/[0-9a-f]{64}\.mp3$/;
  const listening = window.RadioListening;
  const providers = window.RadioProviders;
  const voice = window.RadioVoice;
  let activeRoute = null;
  let intervalTimer = null;
  let refreshInterval = null;
  // The tones play on the station fader.
  const stationSignal = window.RadioStationAudio.ident(() => inputFor("station"));
  let joinClock = null;
  let pausedInterval = null;
  let directStartup = null;
  let gestureSeq = null;
  // The most of a song's opening that a late start may push past the station's
  // cut. It covers the protected end of a spoken line and one slow poll.
  const SONG_OPENING_LAG_SECONDS = 15;
  // How long the next item may wait for the ending of a song that began late.
  // The rest of the opening lag is left for the next song to load.
  const SONG_ENDING_SECONDS = 8;
  const SPOKEN_FETCH_SECONDS = 1;
  // A song that the station ends before its recording does goes quiet over this long.
  const CUT_SONG_FADE_SECONDS = 6;
  const FADE_STEP_MS = 100;
  // The clock rounds. Less than this missing from a recording is not a cut.
  const CUT_SONG_MISSING_SECONDS = 1;

  let tuned = false;
  let awaitingTuneAt = null;
  let muted = false;
  let volume = 0.85;
  const mixer = window.RadioMixer;
  const musicLevel = () => volume * (mixer?.gain("music") ?? 1);
  const inputFor = bus => mixer?.input(bus) || gainNode;
  let activeSegId = null;
  let activeKind = null;
  let activeSource = null;
  let activeDeckKey = null;
  let activeFallbackMeta = null;
  let hadLiveSegment = false;
  let onTrackEndedCb = null;
  let onProviderRetryCb = null;
  let onPendingFlushedCb = null;
  let onToggleTuneCb = null;
  let activeStageVideo = null;
  let activeStageYtId = null;
  let vaultVideoMuteOverride = false;
  let vaultLoadedHandler = null;
  let vaultPlaying = false;
  let cancelDirectLoad = null;
  let directInput = null;
  let directBus = "music";
  let directAudioPlaying = false;
  let directAudioActive = false;
  let directAnnounced = null;
  let seq = 0;

  let capabilities = { stage: false, apple_music: false, spotify_soloist: false, local_channel: null };
  let activeChannelId = null;

  let audioCtx = null;
  let gainNode = null;
  let analyser = null;
  let voiceSource = null;
  let voiceClock = null;
  let programmeDeck = null;
  let programmeCard = null;
  let pendingProgrammeExit = null;
  let observation = null;
  let continuousVoice = null;
  let completedVoiceSeq = null;
  let onHandoffCb = null;
  let voiceData = null;
  let voiceAbort = null;
  const nextLine = voice.nextLine(() => outputSilent());
  const decodedLines = voice.decodedLines();
  let voiceSpeechEndsAt = null;
  let voiceChannelId = null;
  let pendingAfterVoice = null;
  let voiceTailTimer = null;
  let voiceTailDue = 0;
  // The standalone player has no RadioListening selector. Give it the
  // same per-segment lifetime for failed alternatives.
  const standaloneFailures = new Set();

  let lastSyncOnAir = null;
  let missingRelay = null;
  let lastSyncAt = 0;
  let lastSyncExtraDrift = 0;
  let songCut = null;
  let fadeTimer = null;
  let fadedSong = false;
  const expiredSongCards = new WeakSet();

  let lastVideoVisible = null;
  // How far this listener's song runs behind the station. `opening` lasts
  // until the first note of a song that began while they were tuned in.
  let songLag = null;
  let songOnYouTube = false;
  let reportPause = null;
  const widgetHold = window.RadioEmbeds.widgetHold();
  const meter = window.RadioLevelMeter({ reading: meterReading, onFrame: () => mixer?.showCue() });
  const booth = document.getElementById("video-booth");
  const boothSlot = document.getElementById("video-booth-slot") || booth?.parentElement || null;
  const template = booth?.querySelector?.("template");
  if (template && !booth.shadowRoot) booth.attachShadow({ mode: "open" }).append(template.content);
  const dockBar = (booth?.shadowRoot || document).getElementById("dock-bar");
  const ytStage = (booth?.shadowRoot || document).getElementById("yt-stage");
  const ytMount = () => stageDoc().getElementById?.("yt-mount")
    || booth?.querySelector?.("#yt-mount")
    || (!booth && ytStage ? ytStage : null);
  const mini = window.RadioMini({
    booth, slot: boothSlot, dockBar, stage: ytStage, stageDoc,
    songCard: document.getElementById("spotify-stage"),
    now: () => ({
      tuned, muted, silent: outputSilent(), level: meter.level(), source: activeSource,
      segmentId: activeSegId, channelId: activeChannelId, onAir: lastSyncOnAir,
    }),
    position: part => playbackClock(part).position(),
    toggleTune: () => (onToggleTuneCb || window.RadioPlayer.toggleTune)(),
    toggleMute: () => window.RadioPlayer.toggleMute(),
    viewChanged: refreshVideoView,
    moved(win) {
      moveVideo(win);
      moveSpotify();
    },
    leave() {
      tuned = false;
      stopAll();
      rememberListening();
    },
  });
  const directElement = document.getElementById("direct-audio");
  let directAudio = directElement;
  const vaultVideo = document.getElementById("vault-video");
  const hearBtn = document.getElementById("hear");
  const spotify = window.RadioSpotify.player({
    hold: widgetHold, providers, desktopAllowed: canUseDesktop,
    now: () => ({ channel: activeChannelId, segment: activeSegId, silent: musicSilent() }),
    changed: () => drawSong(),
  });
  const embeds = window.RadioEmbeds.embeds({
    stage: document.getElementById("embed-stage"), hold: widgetHold, providers,
  });

  function clearPendingAfterVoice() {
    if (voiceTailTimer) {
      window.clearTimeout(voiceTailTimer);
      voiceTailTimer = null;
    }
    pendingAfterVoice = null;
  }

  const driftNow = () => (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;

  function syncAgain(options = { force: true }) {
    window.RadioPlayer.sync(lastSyncOnAir, driftNow(), options);
  }

  const drawSong = () => listening?.render(listening.slot(lastSyncOnAir));

  // What a song's player may ask of the receiver around it.
  const page = {
    now: () => ({
      seq, tuned, source: activeSource, channel: activeChannelId, segment: activeSegId,
      onAir: lastSyncOnAir, route: activeRoute, returning: awaitingFirstSnapshot,
    }),
    level: songOutput, fader: songLevel, isSilent: musicSilent, songPosition, openSongAt, openedAt,
    clock: (part, previous = null) => playbackClock(part, lastSyncAt, lastSyncExtraDrift, previous),
    draw: drawSong, syncAgain, retry: retryPlayer,
    // The button that starts a song which the browser did not let start.
    askForPress: requestGesture,
    isAsking: () => gestureSeq === seq,
    pressed() {
      gestureSeq = null;
      if (hearBtn) hearBtn.hidden = true;
    },
    offerSound() {
      if (hearBtn) hearBtn.hidden = false;
    },
    songStarted() { pausedInterval = null; },
    songEnded: flushPendingAfterVoice,
    trackEnded() {
      try { onTrackEndedCb?.(); } catch (_) {}
    },
    // The station's time for this song is over.
    endSlot: endSongSlot,
    retireSlot() { retireAudio(nextLine.isDue(lastSyncOnAir, true)); },
    isExpired: () => expiredSongCards.has(lastSyncOnAir),
    isHandingOver: () => pendingAfterVoice !== null,
    // The next poll chooses this song again, or what the station plays by then.
    dropSong() {
      activeDeckKey = null;
      activeSegId = null;
      activeKind = null;
      activeSource = null;
    },
    askStation() { onProviderRetryCb?.(); },
    // A video that plays instead of the song's own provider.
    isFallback: () => activeFallbackMeta !== null,
    useOriginal: useOriginalTrack,
    isChangingPlayer: () => Boolean(activeRoute
      && (activeFallbackMeta?.appleSong || listening?.holdOnPause(lastSyncOnAir))),
  };

  const apple = window.RadioApplePlayer.player({
    page, providers, embeds, listening,
    isOffered: () => capabilities.apple_music,
    isUnavailable: appleUnavailable,
    isRestoring: restoringEmbed,
    // The first poll after a tab return starts the song, not the lock.
    holdForReturn() {
      if (!awaitingFirstSnapshot || activeSource !== "apple_music") return false;
      resumeProvider = true;
      return true;
    },
    changed() {
      if (!tuned || !lastSyncOnAir || awaitingFirstSnapshot || youtube.isPaused()
          || (listening?.preferred === "youtube" && activeSource !== "apple_music")) return;
      syncAgain();
    },
    // Keep using the matching video on later polls until a new selection
    // or an explicit reconnect, without bouncing between failed players.
    refused(song, mySeq) {
      const seg = lastSyncOnAir?.playing;
      if (listening || mySeq !== seq || seg?.id !== activeSegId || seg.track?.apple_song !== song
          || !fallbackVideo(seg.track)) return retryPlayer(mySeq, song);
      standaloneFailures.add("apple:" + song);
      syncAgain({});
      return true;
    },
  });

  const youtube = window.RadioYouTube.player({
    page, providers, listening, mixer,
    view: {
      stage: ytStage, mount: ytMount, document: stageDoc, window: stageWin,
      dock: mini.syncDock, isVisible: videoVisible, refresh: refreshVideoView,
    },
  });

  function appleUnavailable(song) {
    return listening ? listening.appleUnavailable(song) : standaloneFailures.has("apple:" + song);
  }

  function alternateVideos(track) {
    if (!Array.isArray(track?.alternatives)) return [];
    return track.alternatives.filter(item => item?.source === "youtube"
      && typeof item.video === "string" && VIDEO_RE.test(item.video)).map(item => item.video);
  }

  function fallbackVideo(track) {
    return alternateVideos(track).find(id => !standaloneFailures.has(id)) ?? null;
  }

  // A relay can alternate a break and silence while the origin is down.
  // Carry just the listener's place on this channel. Only a fresh origin
  // poll can identify a voice eligible to play when the link returns.
  function beforeBreak(prior, now) {
    const anchor = prior?.beforeBreak || prior;
    const played = prior?.beforeBreak?.played ?? Boolean(prior && (completedVoiceSeq === seq
      || (voiceSource && (!voiceClock || audioCtx.currentTime > voiceClock.first))));
    return {
      now: awaitingFirstSnapshot ? now : anchor?.now ?? now,
      id: anchor?.id,
      url: anchor?.url,
      played,
      witnessed: !awaitingFirstSnapshot && !played && anchor?.witnessed,
      joined: !awaitingFirstSnapshot && !played ? anchor?.joined : null,
    };
  }

  function remainingVoiceTailSec(onAir) {
    if (!tuned || !onAir || onAir.state !== "live") return null;
    // Rejoin the producer immediately. The temporary break is not a live
    // introduction that should delay the returning song.
    if (lastSyncOnAir?.continuity && !onAir.continuity) return null;
    // A station credit can finish over a song only after a confirmed natural end.
    if (lastSyncOnAir?.playing?.music_after != null && onAir.finished_voice_ids?.[0] !== activeSegId) return null;
    const seg = onAir.playing || null;
    if (!seg || seg.kind !== "track" || seg.id === activeSegId) return null;
    if (!voiceSource || (activeKind !== "voice" && activeKind !== "spot")) return null;
    const nextCh = (onAir.channel && typeof onAir.channel.id === "string") ? onAir.channel.id : activeChannelId;
    const sameChannel = !voiceChannelId || !nextCh || voiceChannelId === nextCh;
    if (!sameChannel || !audioCtx || !Number.isFinite(audioCtx.currentTime) || voiceSpeechEndsAt === null) {
      return null;
    }
    const remSpeech = voiceSpeechEndsAt - audioCtx.currentTime;
    return (remSpeech > 0.15 && remSpeech <= 6.5) ? remSpeech : null;
  }

  function isCutShort(song) {
    return song?.kind === "track" && !song.programme_music
      && song.track?.seconds - (song.ends_at - song.started_at) > CUT_SONG_MISSING_SECONDS;
  }

  function secondsBeforeCut() {
    const song = lastSyncOnAir?.playing;
    if (!tuned || lastSyncOnAir?.continuity || song?.id !== activeSegId || !isCutShort(song)) return null;
    return song.ends_at - lastSyncOnAir.now - driftNow();
  }

  // The part of its level that the song on air keeps while it goes quiet.
  function songFade() {
    const left = secondsBeforeCut();
    return left === null ? 1 : Math.min(1, Math.max(0, left / CUT_SONG_FADE_SECONDS));
  }

  // Apart from the listener's own level, whose 0 means muted and stops players.
  function songLevel() {
    return musicLevel() * songFade();
  }

  function songOutput() {
    return musicOutput() * songFade();
  }

  function followFade() {
    window.clearTimeout(fadeTimer);
    fadeTimer = null;
    const left = secondsBeforeCut();
    if (left === null) {
      // The next song can use the same player. Give it the full level back.
      if (fadedSong) applySongLevel();
      fadedSong = false;
      return;
    }
    if (left <= 0) return;
    fadedSong = true;
    applySongLevel();
    fadeTimer = window.setTimeout(followFade,
      Math.max(FADE_STEP_MS, (left - CUT_SONG_FADE_SECONDS) * 1000));
  }

  // A song that took seconds to load has not reached its ending when the
  // station moves on. Nothing is owed to a song that was cut short: it has
  // gone quiet by then, and the next item starts on time.
  function remainingSongTailSec(onAir, drift) {
    const song = lastSyncOnAir?.playing;
    if (!tuned || awaitingFirstSnapshot || !onAir || onAir.continuity || lastSyncOnAir?.continuity
        || !["live", "waiting", "off_schedule"].includes(onAir.state) || onAir.channel?.id !== activeChannelId
        || song?.kind !== "track" || song.id !== activeSegId || onAir.playing?.id === song.id
        || isCutShort(song) || musicSilent()) return null;
    const next = onAir.playing;
    const over = onAir.now + drift - song.ends_at;
    if (!(over >= 0)) return null;
    let position = NaN;
    try {
      if (activeSource === "youtube") position = youtube.position();
      if (activeSource === "apple_music") position = apple.position();
    } catch (_) { return null; }
    let left = Math.min(song.duration - position, SONG_ENDING_SECONDS - over);
    // A spoken line can be fetched only while it is on air.
    if (next && next.kind !== "track") left = Math.min(left, next.remaining - drift - SPOKEN_FETCH_SECONDS);
    return left > 0.15 ? left : null;
  }

  function expiredTrack(seg, drift) {
    if (!seg || seg.kind !== "track") return false;
    if (Number.isFinite(seg.remaining)) return drift >= seg.remaining;
    return Number.isFinite(seg.duration) && (Number(seg.elapsed) || 0) + drift >= seg.duration;
  }

  // Re-enter the normal provider selection with the latest poll and clock.
  // A failed video must not restart a previous song or inherit stale offsets.
  function useOriginalTrack(mySeq) {
    const fallback = activeFallbackMeta;
    const seg = lastSyncOnAir?.playing;
    if (!tuned || mySeq !== seq || !fallback || seg?.id !== fallback.segId) return;
    activeFallbackMeta = null;
    const drift = driftNow();
    if (expiredTrack(seg, drift)) {
      retireAudio(nextLine.isDue(lastSyncOnAir, true));
      return;
    }
    changeAfterFailure(seg, fallback, drift);
  }

  function changeAfterFailure(seg, fallback, drift) {
    if (!listening && fallback) standaloneFailures.add(fallback.videoId);
    window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
    // An explicit Connect may still be awaiting consent for this exact song.
    // Link only this handoff, never a later tune-in to the same segment.
    if (fallback?.appleSong && activeSource === "apple_music" && activeSegId === fallback.segId
        && seg.track?.apple_song === fallback.appleSong) {
      fallback.appleSeq = seq;
    }
  }

  function flushPendingAfterVoice(expectedSeq) {
    const p = pendingAfterVoice;
    if (!p || expectedSeq !== seq) return false;
    const extra = p.extraDrift + Math.max(0, (performance.now() - p.receivedAt) / 1000);
    // The Web Audio clock can be suspended. Release the voice even on expiry.
    stopVoice();
    if (expiredTrack(p.onAir.playing, extra)) {
      stopAll();
      if (typeof onTrackEndedCb === "function") onTrackEndedCb({ discardSnapshot: true });
      return true;
    }
    // Stop also hands the receiver the newest snapshot for the next Tune In.
    if (typeof onPendingFlushedCb === "function") onPendingFlushedCb(p.onAir, extra);
    if (!tuned) return true;
    window.RadioPlayer.sync(p.onAir, extra, { force: true, observedDrift: p.observedDrift });
    return true;
  }

  // A listener who witnessed the handoff can finish a delayed introduction.
  // The server confirms natural completion, never infer it from the song title
  // or allow a skip, withdrawal, channel switch or stop to drain stale speech.
  function releaseTurn(turn) {
    if (turn.timer) window.clearTimeout(turn.timer);
    if (turn.confirm) turn.confirm(false);
    continuousVoice = null;
  }

  function finishHandoff(turn) {
    if (!turn || turn !== continuousVoice) return false;
    const pending = turn.next;
    if (pending?.ending && tuned && !awaitingFirstSnapshot && turn.seq === seq) {
      // The question ended locally before the station certified its answer.
      // Keep the one download without starting it. Repeated polls or the
      // source's ended callback must not extend this wait.
      if (!pending.held) {
        pending.held = true;
        if (turn.timer) window.clearTimeout(turn.timer);
        turn.timer = window.setTimeout(() => {
          if (turn !== continuousVoice || turn.next !== pending) return;
          pending.download.controller.abort();
          releaseTurn(turn);
          if (onTrackEndedCb) onTrackEndedCb();
        }, voice.fetchTimeoutMs);
      }
      return true;
    }
    releaseTurn(turn);
    // A pending handoff belongs to the old poll until the return poll
    // confirms it. Do not publish its card or start a stale recording.
    if (awaitingFirstSnapshot) {
      turn.next?.download?.controller.abort();
      return false;
    }
    if (!turn.next || !tuned || turn.seq !== seq) return false;
    const { data, received, drift, observedDrift, download, after } = turn.next;
    const extra = drift + (performance.now() - received) / 1000;
    stopVoice();
    if (!download && data.playing && extra >= data.playing.remaining) {
      if (onTrackEndedCb) onTrackEndedCb();
      return true;
    }
    if (onHandoffCb) onHandoffCb(data, extra);
    window.RadioPlayer.sync(data, extra, { force: true, download, observedDrift });
    if (after) {
      const elapsed = (performance.now() - after.received) / 1000;
      window.RadioPlayer.sync(after.data, after.drift + elapsed, { observedDrift: after.observedDrift });
    }
    return true;
  }

  function armHandoff(turn) {
    if (turn.timer) window.clearTimeout(turn.timer);
    // Bound an outstanding decode. Once the source starts, use its actual end.
    const remaining = turn.endsAt == null ? voice.fetchTimeoutMs
      : Math.max(0, turn.endsAt - audioCtx.currentTime) * 1000;
    turn.timer = window.setTimeout(() => finishHandoff(turn), Math.ceil(remaining) + 100);
  }

  function relayNotice(data) {
    return (data.state === "waiting" && !data.playing)
      || (data.state === "live" && data.playing?.kind === "spot" && data.playing.music_after == null);
  }

  function keepStationSpot(data, drift) {
    // A relay notice can be revoked before the client even fetches it.
    // Keep only an audible station spot inside its confirmed airtime.
    const spot = lastSyncOnAir?.playing;
    const holding = data?.continuity && !lastSyncOnAir?.continuity && !awaitingFirstSnapshot
      && data.channel?.id === activeChannelId && relayNotice(data)
      && spot?.kind === "spot" && spot.id === activeSegId && !spot.programme_music && spot.music_after == null
      && data.now >= spot.started_at && data.now + drift < spot.ends_at
      && voiceSource && voiceClock?.bus === "station" && audioCtx?.state === "running"
      && audioCtx.currentTime > voiceClock.first && audioCtx.currentTime < voiceClock.end
      && !outputSilent() && mixer?.gain("station") !== 0;
    if (!holding) return false;
    // A delayed decode can leave more audio than the slot permits. The
    // source's ended handler requests a fresh poll even when JS timers lag.
    const clock = playbackClock(spot);
    const left = Math.min(spot.ends_at - data.now - drift, clock.end - clock.position());
    if (left <= 0) return false;
    voiceClock.end = Math.min(voiceClock.end, audioCtx.currentTime + left);
    voiceSource.stop(voiceClock.end);
    return true;
  }

  function finishAudibleLine(turn, data) {
    // A late tick or a brief relay may interrupt the last words. This
    // exception protects only audio already audible past its slot.
    const line = lastSyncOnAir?.playing;
    if (!relayNotice(data) || awaitingFirstSnapshot || lastSyncOnAir?.continuity
        || line?.kind !== "voice" || line.id !== turn.id || !Number.isFinite(line.ends_at)
        || !Number.isFinite(data.now) || data.now < line.ends_at
        || !voiceSource || !voiceClock || mixer?.gain(voiceClock.bus) === 0
        || !(audioCtx.currentTime > voiceClock.first
          && audioCtx.currentTime < voiceClock.end)) return false;
    // Discard any intervening handoff, including a pending guest download.
    // Only a fresh origin response can authorise the next item. Without
    // one the source's own ended event requests a new poll.
    if (turn.timer) window.clearTimeout(turn.timer);
    turn.timer = null;
    turn.next?.download?.controller.abort();
    turn.next = null;
    turn.relay = true;
    return true;
  }

  function holdForVoice(data, drift, observedDrift) {
    const turn = continuousVoice;
    if (!turn || !data || data.channel?.id !== turn.channel
        || !["live", "waiting", "off_schedule"].includes(data.state)
        || audioCtx?.state !== "running" || outputSilent()) return false;
    if (data.continuity) return finishAudibleLine(turn, data);
    if (data.state === "waiting" && !data.playing && data.ending_voice_id === turn.id) {
      return finishAudibleLine(turn, data);
    }
    const snapshot = { data, received: performance.now(), drift, observedDrift };
    const previous = turn.next;
    const [last, before] = Array.isArray(data.finished_voice_ids) ? data.finished_voice_ids : [];
    if (previous?.download && last === turn.id && !previous.after
        && data.state === "waiting" && !data.playing && previous.data.playing.kind === "voice"
        && data.ending_voice_id === previous.data.playing.id
        && Number.isFinite(data.now) && data.now >= previous.data.playing.ends_at) {
      previous.ending = true;
      return true;
    }
    if (previous?.download && last === previous.data.playing.id) {
      // Both voices need fresh confirmation. Either participant can retract.
      if (before !== turn.id) return false;
      previous.after = snapshot;
      previous.ending = false;
      if (previous.held) return finishHandoff(turn);
      return true;
    }
    // A short reply may itself have finished during the relay. Both ends
    // are certified, but the retired reply must not play from stale data.
    if (last !== turn.id && !(turn.relay && before === turn.id)) return false;
    // A delayed announcement may still have music left after its slot.
    // Protect the words only. Keep a successor already buffered for handoff.
    if (!previous && turn.musicAt != null && audioCtx.currentTime >= turn.musicAt) return false;
    const seg = data.playing;
    const reuse = previous?.download && previous.data.playing.id === seg?.id
      && previous.data.playing.audio_url === seg.audio_url;
    if (previous?.download && !reuse) previous.download.controller.abort();
    // A voice is downloadable only while it is actually on air. Hold at most
    // one adjacent reply, never touch queued or withdrawn recordings.
    if (seg && (seg.kind === "voice" || seg.kind === "spot") && voice.isPath(seg.audio_url)) {
      snapshot.download = reuse ? previous.download
        : downloadVoice(seg.audio_url, playbackClock(seg, snapshot.received, snapshot.drift),
            window.RadioWeather?.nationalFor(seg) ? null : nextLine.follow(data, seg, snapshot.drift));
    }
    turn.next = snapshot;
    if (previous?.held) return finishHandoff(turn);
    if (turn.confirm) turn.confirm(true);
    if (!turn.timer) armHandoff(turn);
    return true;
  }

  function confirmHandoff(turn) {
    return new Promise(resolve => {
      turn.confirm = ok => {
        window.clearTimeout(turn.timer);
        turn.timer = null;
        turn.confirm = null;
        resolve(ok);
      };
      turn.timer = window.setTimeout(() => finishHandoff(turn), voice.fetchTimeoutMs);
      if (onTrackEndedCb) onTrackEndedCb();
    });
  }

  // Capture this response's airtime. Later polls can arrive before metadata or
  // decoding finishes and must not reset the clock for an in-flight start.
  function playbackClock(part, at = lastSyncAt, drift = lastSyncExtraDrift, previous = null) {
    const elapsed = Math.max(0, Number(part.elapsed) || 0);
    let initial = elapsed + drift;
    const end = Number.isFinite(part.remaining) ? elapsed + part.remaining
      : Number.isFinite(part.duration) ? part.duration : Infinity;
    const cut = part.ends_at ?? part.until;
    if (previous && Number.isFinite(previous.end) && Number.isFinite(end)) {
      // For the same recording a later response may be slower. Allow
      // only the station's actual change to the cut to extend the deck.
      const change = Number.isFinite(cut) && Number.isFinite(previous.cut)
        ? cut - previous.cut : end - previous.end;
      const remaining = (previous.deadline - at) / 1000 + change;
      initial = Math.max(initial, end - remaining);
    }
    return { end, cut, drift: initial - elapsed, deadline: at + (end - initial) * 1000,
      position: () => initial + (performance.now() - at) / 1000 };
  }

  function sameRecording(previous, videos, trackId, relay) {
    if (videos.length && previous.videos.size) return videos.some(id => previous.videos.has(id));
    // When only one poll offers a video, the catalog ID connects the
    // station signal to that recording. A relay can omit the offer.
    if (trackId && previous.trackId) return trackId === previous.trackId;
    return !videos.length && (!previous.videos.size || relay);
  }

  function embeddedRecording(track) {
    const spotifyId = window.RadioSpotify.trackId(track?.spotify_id || track?.spotify_uri);
    if (spotifyId) return `sp:${spotifyId}`;
    const cloud = window.RadioEmbeds.soundCloudPage(track?.soundcloud_url || (track?.source === "soundcloud" && track.url));
    return cloud ? `sc:${cloud}` : null;
  }

  // The app can offer the same card again after the deck has retired.
  // Keep just the station cut, never the discarded playback snapshot.
  function songDrift(onAir, at, drift) {
    const part = onAir?.playing;
    if (part?.kind !== "track" || !part.id || !Number.isFinite(part.ends_at)) {
      songCut = null;
      return drift;
    }
    const channel = onAir.channel?.id ?? activeChannelId;
    // A withheld embed or reordered alternatives can still play the same recording.
    const videos = alternateVideos(part.track);
    if (part.track?.video) videos.push(part.track.video);
    // An ordinary embedded song may acquire a speech offer later. Keep
    // the station deadline while its controller waits for a fresh poll.
    const track = part.track;
    const alternatives = Array.isArray(track?.alternatives) ? track.alternatives : [];
    const widgets = [track, ...alternatives].map(embeddedRecording).filter(Boolean);
    const trackId = track?.id ?? track?.apple_song ?? widgets[0];
    // Replacing an unused video cannot grant a retained widget a new cut.
    const retained = trackId && trackId === songCut?.trackId && widgets.includes(activeDeckKey);
    const same = songCut && songCut.channel === channel
      && songCut.id === part.id && (retained || sameRecording(songCut, videos, trackId, onAir.continuity));
    if (!same && !widgets.length && !videos.length && !Array.isArray(part.station_promos)) {
      songCut = null;
      return drift;
    }
    const clock = playbackClock(part, at, drift, same ? songCut : null);
    songCut = {
      channel, id: part.id, trackId: trackId ?? (same ? songCut.trackId : null),
      videos: same && !videos.length ? songCut.videos : new Set(videos),
      cut: clock.cut, end: clock.end, deadline: clock.deadline,
    };
    return clock.drift;
  }

  function gestureSilent() {
    return activeSource === "youtube" || waitingForVideoAudio() ? musicSilent() : outputSilent();
  }

  function requestGesture() {
    gestureSeq = seq;
    if (hearBtn) hearBtn.hidden = gestureSilent();
    if (activeSource === "youtube") {
      // A retry after unmuting needs a fresh iframe. Late blocked/error
      // events from this silent attempt carry no request ID.
      if (musicSilent()) youtube.forgetLoad();
      drawSong();
    }
  }

  function retryPlayer(mySeq, appleSong = null, terminal = false) {
    const seg = listening?.slot(lastSyncOnAir);
    if (!tuned || mySeq !== seq || activeKind !== "track" || !seg || seg.id !== activeSegId) return false;
    const drift = driftNow();
    const remaining = Number.isFinite(seg.remaining) ? seg.remaining : seg.duration - seg.elapsed;
    if (drift >= remaining ||
        !listening.failed(remaining - drift, appleSong, terminal, youtube.ownRetry()?.deferred)) return false;
    changeAfterFailure(seg, activeFallbackMeta, drift);
    return true;
  }

  function seekLive(media, clock, repeat = false) {
    let offset = clock.position();
    if (offset >= clock.end) return false;
    if (repeat && Number.isFinite(media.duration) && media.duration > 0) offset %= media.duration;
    if (offset >= media.duration) return false;
    try {
      media.currentTime = offset;
      return true;
    } catch (_) {
      return false;
    }
  }

  // A browser may resume the media deck just before visibilitychange.
  // Only move forward, once. Ordinary clock jitter must not restart playback.
  function catchUpMedia(media, clock, repeat = false) {
    let at = clock.position();
    if (at >= clock.end) return false;
    if (repeat && Number.isFinite(media.duration) && media.duration > 0) {
      at %= media.duration;
      return Math.abs(at - media.currentTime) <= 1 || seekLive(media, clock, true);
    }
    if (at >= media.duration) return false;
    return at - media.currentTime <= 1 || seekLive(media, clock);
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
      if (typeof analyser.getFloatTimeDomainData === "function") {
        voiceData = new Float32Array(analyser.fftSize);
      }
      gainNode.gain.value = muted ? 0 : volume;
      gainNode.connect(analyser);
      analyser.connect(audioCtx.destination);
      mixer?.attach(audioCtx, gainNode);
    }
    if (audioCtx.state !== "running") {
      audioCtx.resume().catch(() => {});
    }
    if (directElement && !directInput && typeof audioCtx.createMediaElementSource === "function") {
      try {
        const mediaNode = audioCtx.createMediaElementSource(directElement);
        mediaNode.connect(inputFor(directBus));
        directInput = mediaNode;
        directElement.muted = false;
        directElement.volume = 1;
      } catch (_) {}
    }
    return audioCtx;
  }

  function stopVoice() {
    mixer?.stopCue();
    clearPendingAfterVoice();
    voiceClock = null;
    programmeDeck = null;
    voiceSpeechEndsAt = null;
    voiceChannelId = null;
    if (continuousVoice?.next?.download) continuousVoice.next.download.controller.abort();
    if (continuousVoice) releaseTurn(continuousVoice);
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
      meter.refresh();
    }
  }

  function hasIntervalPosition() {
    // While a resumed file loads its metadata, only the previous playhead
    // knows how much of the announcement and music this listener heard.
    return directAudioPlaying || (directAnnounced?.once && directAnnounced.at > 0);
  }

  function intervalPosition() {
    if (!directAnnounced || !directAudioActive) return null;
    if (directAudioPlaying && Number.isFinite(directAudio.currentTime)) {
      directAnnounced.at = directAudio.currentTime;
    }
    return directAnnounced;
  }

  function stopSignal() {
    joinClock = null;
    stationSignal.stop();
  }

  function releaseDirectMedia() {
    cancelDirectLoad?.();
    if (directAudio !== directElement) {
      directAudio.dispose();
      directAudio = directElement;
    } else if (directElement) {
      directElement.loop = false;
      directElement.onended = null;
      directElement.onerror = null;
      try {
        directElement.pause();
        directElement.removeAttribute("src");
        directElement.load?.();
      } catch (_) {}
    }
  }

  function stopDirectAudio() {
    // A missed poll or a channel switch can retire the deck before its
    // queued ended event runs. The old segment still owns this completion.
    if (directAnnounced?.once && directAudioPlaying && directAudio.ended) {
      listening?.completeFallback(directAnnounced.channel, directAnnounced.id, directAnnounced.promoKey);
    }
    const wasActive = directAudioActive || stationSignal.isSounding();
    stopSignal();
    refreshInterval = null;
    directAudioActive = false;
    directAnnounced = null;
    if (directStartup) window.clearTimeout(directStartup);
    directStartup = null;
    if (intervalTimer) window.clearTimeout(intervalTimer);
    intervalTimer = null;
    directAudioPlaying = false;
    releaseDirectMedia();
    if (wasActive) meter.refresh();
  }

  function canUseDesktop() {
    return Boolean(capabilities.spotify_soloist
      && (!capabilities.local_channel || !activeChannelId || activeChannelId === capabilities.local_channel));
  }

  function stopTrackDecks() {
    activeFallbackMeta = null;
    stopDirectAudio();
    youtube.stop();
    spotify.stop();
    apple.stop();
    embeds.stop();
  }

  function waitingForVideoAudio() {
    return activeStageVideo?.blocked && !vaultVideoMuteOverride;
  }

  function stopVaultVideo() {
    if (waitingForVideoAudio() && hearBtn) hearBtn.hidden = true;
    activeStageVideo = null;
    vaultPlaying = false;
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

  function retireAudio(keepBuffer = false, videoRetry = null) {
    resumeProvider = false;
    widgetHold.forgetReturn();
    seq += 1;
    activeSegId = null;
    activeKind = null;
    activeSource = null;
    activeDeckKey = null;
    activeFallbackMeta = null;
    hadLiveSegment = false;
    observation = null;
    awaitingTuneAt = null;
    activeRoute = null;
    listening?.reset();
    standaloneFailures.clear();
    activeStageYtId = null;
    // The poll, a failed frame and a late onReady can all notice the cut.
    // A cached Tune In card can survive the deck even across a tab return.
    if (lastSyncOnAir && songCut && performance.now() >= songCut.deadline) {
      expiredSongCards.add(lastSyncOnAir);
    }
    lastSyncOnAir = null;
    if (!keepBuffer) nextLine.discard();
    songLag = null;
    youtube.keepRetry(videoRetry);
    stopVoice();
    stopTrackDecks();
    if (hearBtn) hearBtn.hidden = true;
  }

  function retireExpiredTrack(onAir) {
    // A user gesture can wake the tab before the interval's timer fires.
    const pendingCut = intervalTimer !== null;
    rememberIntervalCut();
    retireAudio(nextLine.isDue(onAir, true));
    if (pendingCut) onTrackEndedCb?.();
  }

  function stopAll(keepBuffer = false) {
    pausedInterval = null;
    apple.forgetEnding();
    // Stop can be followed by Tune In before the return poll finishes.
    // Keep rejecting the old card until sync receives its replacement.
    retireAudio(keepBuffer);
    if (!tuned) apple.release();
    stopVaultVideo();
    meter.refresh();
    mini.sync();
  }

  function endSongSlot() {
    if (flushPendingAfterVoice(seq)) return;
    retireAudio(nextLine.isDue(lastSyncOnAir, true));
    onTrackEndedCb?.();
  }

  function songPosition(clock) {
    return Math.max(0, clock.position() - (songLag?.id === activeSegId ? songLag.seconds : 0));
  }

  // Someone who heard the introduction hears the song from its first note.
  // Loading takes a few seconds, so this deck stays that far behind the
  // station. At the scheduled cut remainingSongTailSec gives them back.
  function openSongAt(position, clock) {
    if (!songLag?.opening || songLag.id !== activeSegId) return false;
    const behind = clock.position() - position;
    if (behind > SONG_OPENING_LAG_SECONDS) {
      songLag.opening = false;
      songLag.seconds = 0;
      return false;
    }
    songLag.seconds = Math.max(0, behind);
    return true;
  }

  // The first note sounded at `position`. The song stays this far behind.
  function openedAt(position, clock) {
    if (!openSongAt(position, clock)) return false;
    songLag.opening = false;
    return true;
  }

  function acceptVideoPress() {
    if (youtube.acceptPress()) activeDeckKey = null;
  }

  // Autoplay embeds have no gain control. Silence requires suspending them.
  function outputSilent() {
    return muted || volume === 0;
  }

  function musicOutput() {
    return muted ? 0 : musicLevel();
  }

  function musicSilent() {
    return musicOutput() === 0;
  }

  // A retained controller can receive a late progress event long after a
  // new poll shortened the recording. Follow the cut without replaying it.
  function widgetClock(clock) {
    let observed = lastSyncOnAir?.now;
    return {
      get end() { return clock.end; },
      position: () => clock.position(),
      observe(part) {
        const at = lastSyncOnAir?.now;
        if (Number.isFinite(observed) && Number.isFinite(at) && at <= observed) return;
        observed = at;
        clock = playbackClock(part, lastSyncAt, lastSyncExtraDrift, clock);
      },
    };
  }

  function playSpotify(id, start, mySeq, key, allowDesktop = true, restart = false) {
    stopVoice();
    stopDirectAudio();
    youtube.stop();
    apple.stop();
    embeds.stop();
    const onDesktop = allowDesktop && canUseDesktop();
    const clock = widgetClock(start);
    return spotify.play(id, {
      clock, key, onDesktop, restart,
      current: () => mySeq === seq && tuned && activeSource === "spotify"
        && !outputSilent() && (onDesktop || musicLevel() > 0) && clock.position() < clock.end,
      retry: () => retryPlayer(mySeq),
      previewed() {
        listening?.previewed("spotify");
        if (retryPlayer(mySeq)) return true;
        drawSong();
        return false;
      },
    });
  }

  // A grant can arrive while the matching video or station substitute is playing.
  // Hand off immediately to Apple Music at the newest broadcast offset.
  function resumeAuthorizedApple(mySeq, retry = false) {
    if (mySeq !== seq || !tuned || outputSilent() || !lastSyncOnAir || pendingAfterVoice
        || !apple.isReady() || apple.isPlaying() || apple.owns(mySeq)) return;
    if (listening?.preferred === "youtube") return;
    if (!retry && youtube.isPaused()) return;
    const embed = activeSource === "apple_music";
    const seg = lastSyncOnAir.playing;
    const hasAppleAlt = Boolean(seg && listening?.appleRetryTarget?.(apple.songs.withSong(seg)));
    const substitutePlaying = activeSource === "station" && Boolean(directAnnounced) && !directAnnounced.promoKey;
    const videoPlaying = activeSource === "youtube" && (Boolean(activeFallbackMeta?.appleSong) || hasAppleAlt);
    if (!embed && !retry && !videoPlaying && !(substitutePlaying && hasAppleAlt)) return;
    if (awaitingFirstSnapshot) {
      if (embed || videoPlaying) resumeProvider = true;
      return;
    }
    syncAgain();
    return true;
  }

  // A video plays for the song until Apple says that the listener has a grant.
  function askAppleDuringVideo(mySeq) {
    if (apple.isUnasked()) apple.configure().then(() => resumeAuthorizedApple(mySeq), () => {});
  }

  function restoringEmbed() {
    const item = lastSyncOnAir?.playing || lastSyncOnAir?.stage;
    return restoredItem !== null && restoredItem === item?.id
      && playbackClock(item).position() > 1;
  }

  function playAppleMusic(song, clock, mySeq, seconds = null) {
    stopVoice();
    stopDirectAudio();
    youtube.stop();
    spotify.stop();
    embeds.stop();
    // The station can move the cut without changing the selected song.
    const latest = () => {
      const live = lastSyncOnAir?.playing;
      return live && live.id === activeSegId ? playbackClock(live) : clock;
    };
    return apple.play(song, {
      seq: mySeq, clock: latest, seconds,
      isCurrent() {
        if (mySeq !== seq || !tuned || activeSource !== "apple_music" || outputSilent()) return false;
        const now = latest();
        return now.position() < now.end;
      },
    });
  }

  function playSoundCloud(page, start, mySeq) {
    stopVoice();
    stopDirectAudio();
    youtube.stop();
    spotify.stop();
    apple.stop();
    embeds.stop();
    const clock = widgetClock(start);
    return embeds.playSoundCloud(page, {
      clock, level: songOutput,
      current: () => mySeq === seq && tuned && activeSource === "soundcloud"
        && !outputSilent() && clock.position() < clock.end,
    });
  }

  function applyDirectVolume() {
    if (directAudio && directAudio === directElement) {
      try {
        const fade = directBus === "music" ? songFade() : 1;
        if (directInput) {
          directAudio.volume = fade;
          directAudio.muted = false;
        } else {
          const level = volume * (mixer?.gain(directBus) ?? 1);
          directAudio.volume = level * fade;
          directAudio.muted = muted || level === 0;
        }
      } catch (_) {}
    }
  }

  function applySongLevel() {
    const music = songOutput();
    applyDirectVolume();
    if (vaultVideo) {
      try {
        vaultVideo.volume = songLevel();
        vaultVideo.muted = musicSilent() || vaultVideoMuteOverride;
      } catch (_) {}
    }
    apple.setVolume(music);
    if (!outputSilent()) embeds.setVolume(music);
    youtube.applyVolume();
  }

  function applyVolume() {
    expireOfflineInterval();
    const eff = muted ? 0 : volume;
    if (gainNode && audioCtx) {
      gainNode.gain.setValueAtTime(eff, audioCtx.currentTime);
    }
    applySongLevel();
    if (outputSilent()) nextLine.discard();
    if (hearBtn && gestureSilent()) hearBtn.hidden = true;
    if (musicSilent()) {
      // Spotify desktop belongs to its app. A receiver fader must not
      // issue play or stop commands to an already synced device.
      if ((activeSource === "spotify" || spotify.isPlaying() || spotify.onDesktop())
          && (!spotify.onDesktop() || outputSilent())) spotify.stop();
      if (embeds.isShown() && (!embeds.hasWidget() || outputSilent())) embeds.stop();
    }
  }

  function mediaStalled(media, playing) {
    return !playing || media.paused || media.ended || media.readyState < 2;
  }

  function directStalled() {
    if (directAudio !== directElement) return directAudio.paused || audioCtx.state !== "running";
    return directAudioActive && (mediaStalled(directAudio, directAudioPlaying)
      || (directInput && audioCtx && audioCtx.state !== "running"));
  }

  function providerStalled() {
    if (widgetHold.isHeld()) return false;
    // The selected URI, ownership of a desktop sync and confirmed playback
    // are different states. Leave an unobservable manual iframe alone.
    if (activeSource === "spotify") return spotify.isStalled();
    if (activeSource === "youtube") return youtube.isStalled();
    if (activeSource === "apple_music") return apple.isStalled();
    if (activeSource === "soundcloud") return embeds.isStalled();
    return false;
  }

  function providerNeedsStart() {
    return activeSource === "spotify" || activeSource === "apple_music" || activeSource === "soundcloud";
  }

  function updateOutput(wasSilent) {
    applyVolume();
    if (outputSilent()) resumeProvider = false;
    if (!wasSilent || gestureSilent() || !tuned || !lastSyncOnAir) return;
    if (youtube.isPaused()) {
      if (gestureSeq === seq && hearBtn) hearBtn.hidden = false;
      return;
    }
    if (youtube.isAwaitingPress()) return requestGesture();
    if (awaitingFirstSnapshot) {
      resumeProvider = gestureSeq === seq || providerNeedsStart();
      return;
    }
    if (retryVaultVideo()) return;
    if (youtube.isWatchDue()) return youtube.checkBuffer();
    if (activeFallbackMeta?.appleSong && apple.isReady()) {
      resumeAuthorizedApple(seq);
    } else if (gestureSeq === seq || providerNeedsStart()) {
      syncAgain();
    }
  }

  function downloadVoice(url, clock, sealed) {
    return voice.download(url, sealed, () => tuned && clock.position() < clock.end);
  }

  function syncCue(data) {
    if (!mixer) return;
    const seg = data?.playing;
    const cue = seg?.backchannel;
    if (!cue || !tuned || awaitingFirstSnapshot || !voiceSource || voiceClock?.bus !== "host"
        || data.state !== "live" || seg.id !== activeSegId || data.channel?.id !== activeChannelId
        || !Number.isSafeInteger(cue.at_ms) || cue.at_ms < 0) {
      mixer.stopCue();
      return;
    }
    const start = voiceClock.timeAt(cue.at_ms / 1000);
    const channel = activeChannelId;
    mixer.scheduleCue(seg.id, cue, start, voiceClock.end, async signal => {
      const options = { credentials: "same-origin", cache: "no-store", signal };
      const check = await fetch("/on-air?ch=" + encodeURIComponent(channel) + "&cue=" + encodeURIComponent(seg.id), options);
      if (!check.ok || signal.aborted) return null;
      const live = await check.json();
      const part = live?.playing?.backchannel;
      if (signal.aborted || live?.channel?.id !== channel || live.state !== "live"
          || live.playing?.id !== seg.id || part?.at_ms !== cue.at_ms
          || part.duration !== cue.duration || part.window_closed) return null;
      if (!part.audio_url && Number.isFinite(live.playing.started_at) && Number.isFinite(live.now)) {
        const waitMs = Math.ceil((live.playing.started_at + part.at_ms / 1000 - live.now) * 1000);
        return waitMs > 0 ? { waitMs } : null;
      }
      if (!voice.isPath(part.audio_url)) return null;
      if (part.audio_base64) {
        const bytes = Uint8Array.from(atob(part.audio_base64), c => c.charCodeAt(0)).buffer;
        return { bytes, speaker: part.speaker, text: part.text };
      }
      const audio = await fetch(part.audio_url, options);
      return audio.ok ? { bytes: await audio.arrayBuffer(), speaker: part.speaker, text: part.text } : null;
    }, bytes => voice.decode(audioCtx, bytes));
  }

  // A theme is a live instrumental. Never scan it for words, stretch it
  // or protect its tail over a presenter. The station may move its exit
  // earlier while the recording is still downloading.
  function sameProgramme(card, channel, id) {
    return card?.channel === channel && card?.id === id;
  }

  function observeProgramme(data) {
    const part = data?.playing;
    if (!part?.programme_music || !data.channel) return;
    const channel = data.channel.id;
    const { id } = part;
    if (!sameProgramme(programmeCard, channel, id)) {
      programmeCard = { channel, id, end: Infinity };
    }
    if (sameProgramme(pendingProgrammeExit, channel, id)) {
      programmeCard.end = Math.min(programmeCard.end, pendingProgrammeExit.end);
      pendingProgrammeExit = null;
    }
    if (Number.isFinite(part.ends_at)) programmeCard.end = Math.min(programmeCard.end, part.ends_at);
  }

  function programmeSlot(part) {
    if (!part?.programme_music || !sameProgramme(programmeCard, activeChannelId, part.id)) return part;
    const end = programmeCard.end;
    if (!Number.isFinite(end) || !Number.isFinite(part.started_at)
        || end < part.started_at || end >= part.ends_at) return part;
    return { ...part, ends_at: end, remaining: end - part.started_at - part.elapsed };
  }

  function programmePlayback(initial, openingMark) {
    let clock = initial;
    let schedule;
    return {
      update(part) {
        const earlier = playbackClock(part, lastSyncAt, lastSyncExtraDrift, clock);
        if (earlier.end > clock.end) return;
        clock = earlier;
        schedule?.();
      },
      start(ctx, decoded, mySeq) {
        const live = Math.max(0, clock.position());
        if (live >= Math.min(clock.end, decoded.duration)) return;
        // Preserve the opening attack for listeners already tuned at the
        // boundary. The station's deadline still wins over the trailing notes.
        const offset = live < openingMark ? 0 : live;
        const at = ctx.currentTime;
        const src = ctx.createBufferSource();
        const level = ctx.createGain();
        const timeAt = position => at + position - offset;
        src.buffer = decoded;
        src.connect(level);
        level.connect(inputFor("music"));
        src.onended = () => {
          if (src !== voiceSource) return;
          completedVoiceSeq = mySeq;
          voiceSource = null;
          programmeDeck = null;
          voiceClock = null;
          meter.refresh();
          if (tuned && mySeq === seq) onTrackEndedCb?.();
        };
        voiceSource = src;
        voiceClock = { at, first: at, wall: performance.now(), bus: "music", timeAt, end: Infinity };
        schedule = () => {
          const now = ctx.currentTime;
          const end = Math.max(now, Math.min(timeAt(decoded.duration), timeAt(clock.end),
            now + clock.end - clock.position()));
          if (end >= voiceClock.end) return;
          // Finish the fade *before* the downbeat so a new attack cannot
          // mask the reply. Do not bring an existing fade back up.
          const levelNow = Math.min(1, Math.max(0, (voiceClock.end - now) / 0.1));
          level.gain.cancelScheduledValues(now);
          level.gain.setValueAtTime(levelNow, Math.max(now, end - 0.1));
          level.gain.linearRampToValueAtTime(0, end);
          src.stop(end);
          voiceClock.end = end;
        };
        src.start(at, offset);
        schedule();
        meter.refresh();
      },
    };
  }

  async function playVoice(url, clock, mySeq, isTransition, fromStart = false, prepared = null, buffered = null,
    { panelHandoff = false, musicIntro = null, bus = "music", national = null, instrumental = false } = {}) {
    if (!voice.isPath(url) && !MEDIA_PATH_RE.test(url)) return;
    stopTrackDecks();
    stopVoice();
    const ctx = ensureAudioContext();
    if (!ctx) return;
    if (instrumental) {
      const openingMark = fromStart && instrumental.kind === "opening" ? instrumental.talk_at : 0;
      programmeDeck = programmePlayback(clock, openingMark);
    }
    const rejoin = !instrumental && !fromStart && observation?.recovered && observation.id === activeSegId
      && observation.channel === activeChannelId ? observation.joined : null;
    // Keep a confirmed successor while a possible silent lead is decoding.
    // A skip, withdrawal or change of channel still cancels this turn.
    const checkLead = Number.isFinite(rejoin) && rejoin >= 0 && rejoin < voice.scanSeconds;
    let turn = !instrumental && (fromStart || checkLead)
      ? { seq: mySeq, id: activeSegId, channel: activeChannelId } : null;
    continuousVoice = turn;
    // Once the decode deadline has passed we are only waiting for proof
    // of the following voice. The old decode cannot start or reset its timer.
    const currentTurn = () => mySeq === seq && tuned
      && (!turn || (turn === continuousVoice && !turn.next?.held));
    async function decode(source, pending, sealed) {
      const cacheKey = `${activeSegId}:${source}`;
      const cached = decodedLines.get(cacheKey);
      if (cached) return cached;
      const download = pending || downloadVoice(source, clock, sealed);
      voiceAbort = download.controller;
      const buf = await download.bytes;
      if (voiceAbort === download.controller) voiceAbort = null;
      if (!currentTurn()) return null;
      if (!buf) {
        const err = new Error("Voice unavailable");
        err.status = download.controller.signal.reason;
        throw err;
      }
      const line = await voice.decode(ctx, buf);
      if (!currentTurn()) return null;
      decodedLines.keep(cacheKey, line);
      return line;
    }
    let decoded;
    try {
      decoded = await decode(url, prepared, national ? null : buffered);
    } catch (err) {
      if (!currentTurn()) return;
      if (!national || awaitingFirstSnapshot || clock.position() >= clock.end) throw err;
      if (!national.restore()) throw err;
      // Keep the national download alive when the next poll sees its restored URL.
      activeDeckKey = `voice:${national.url}`;
      decoded = await decode(national.url, null, buffered);
    }
    if (!decoded || !currentTurn()) return;

    // A tab may have returned during download, decryption or decoding.
    // Keep the decoded bytes but never start from an unconfirmed poll.
    if (awaitingFirstSnapshot) {
      if (turn) stopVoice();
      activeSegId = null;
      activeDeckKey = null;
      return;
    }
    const current = lastSyncOnAir?.playing || lastSyncOnAir?.stage;
    const restoring = restoredVoice !== null && restoredVoice === current?.id;
    if (restoring) clock = playbackClock(current);

    if (ctx.state !== "running") {
      if (turn && finishHandoff(turn)) return;
      if (hearBtn) hearBtn.hidden = false;
      if (mySeq === seq) {
        activeSegId = null;
        activeKind = null;
        activeSource = null;
        activeDeckKey = null;
      }
      if (typeof ctx.resume === "function") {
        ctx.resume().then(() => {
          if (mySeq === seq && tuned && ctx.state === "running" && lastSyncOnAir && lastSyncOnAir.state === "live") {
            if (hearBtn) hearBtn.hidden = true;
            syncAgain();
          }
        }, () => {});
      }
      return;
    }

    if (instrumental) {
      programmeDeck?.start(ctx, decoded, mySeq);
      return;
    }

    // The relay can take over before the first download has decoded. Only
    // the returned recording can tell us whether the listener joined in silence.
    const opening = checkLead ? voice.speechBounds(decoded, true) : null;
    if (checkLead && (restoring || !Number.isFinite(opening.firstSample)
        || rejoin * decoded.sampleRate > opening.firstSample)) {
      if (finishHandoff(turn)) return;
      turn = null;
    }
    const liveOffset = clock.position();
    if (liveOffset >= clock.end && !turn?.next) {
      if (!turn || !await confirmHandoff(turn)) return;
      if (turn !== continuousVoice || mySeq !== seq || !tuned || audioCtx.state !== "running") return;
    }
    let startOffset = liveOffset;
    let catchupRate = 1.0;
    let catchupSec = 0;
    const { onset, end: speechEnd, firstSample, lastSample } = musicIntro
      ? { onset: null, end: decoded.duration } : turn && opening ? opening : voice.speechBounds(decoded, Boolean(turn));
    // Handover can preserve the tail across music, but the next voice
    // or an idle station replaces this audio immediately.
    const canDeferTrack = lastSyncOnAir?.up_next?.[0]?.kind === "track";
    const maxCatchup = isTransition ? 6.0 : 5.5;
    if (turn && !restoring) {
      startOffset = Math.min(liveOffset, onset ?? 0);
    } else if (!restoring && musicIntro && musicIntro.joined < musicIntro.after) {
      // A tap in the silent lead can precede the first poll naming the
      // original. Protect the spoken credit, never speed up the music.
      const { onset: opening, firstSample } = voice.speechBounds(decoded, true);
      if (opening !== null && musicIntro.joined * decoded.sampleRate <= firstSample && opening < liveOffset
          && musicIntro.after - opening <= clock.end - liveOffset) {
        startOffset = opening;
      }
    } else if (!restoring && onset !== null && liveOffset > onset && (liveOffset - onset) <= maxCatchup) {
      const lag = liveOffset - onset;
      const remainingDur = Math.max(0, decoded.duration - onset);
      const airtime = clock.end - liveOffset;
      // A quick reply can fit in the remaining airtime at its natural speed,
      // even when less than one second remains after the download.
      if (panelHandoff && lastSample < Math.floor((onset + airtime) * decoded.sampleRate)) {
        startOffset = onset;
      } else if (remainingDur > lag + 1.0) {
        const span = Math.max(4, remainingDur - 0.8);
        const rate = 1 + Math.min(0.06, Math.max(0.03, lag / (span * 0.75)));
        const speedup = Math.min(lag, airtime * (rate - 1));
        if (canDeferTrack || lastSample < Math.floor((onset + airtime + speedup) * decoded.sampleRate)) {
          startOffset = onset;
          catchupRate = rate;
          catchupSec = lag / (rate - 1);
        }
      }
    }
    if (startOffset >= decoded.duration - 0.1) {
      if (turn) finishHandoff(turn);
      return;
    }
    const src = ctx.createBufferSource();
    src.buffer = decoded;
    const hasCtxClock = Number.isFinite(ctx.currentTime);
    const at = hasCtxClock ? ctx.currentTime : 0;
    if (catchupRate > 1.0 && src.playbackRate && typeof src.playbackRate.setValueAtTime === "function") {
      src.playbackRate.setValueAtTime(catchupRate, at);
      src.playbackRate.setValueAtTime(1.0, at + catchupSec);
    }
    if (!turn && hasCtxClock && Number.isFinite(decoded.duration)) {
      // Only the spoken part of a station recording may hold the next song.
      const targetEnd = Math.max(startOffset, musicIntro?.after ?? speechEnd);
      const remSpeechAudio = Math.max(0, targetEnd - startOffset);
      let speechPlaySec = remSpeechAudio;
      if (catchupRate > 1.0 && catchupSec > 0) {
        const audioDuringCatchup = catchupSec * catchupRate;
        speechPlaySec = remSpeechAudio <= audioDuringCatchup
          ? (remSpeechAudio / catchupRate)
          : (catchupSec + (remSpeechAudio - audioDuringCatchup));
      }
      voiceSpeechEndsAt = at + speechPlaySec;
      voiceChannelId = activeChannelId;
    } else {
      voiceSpeechEndsAt = null;
      voiceChannelId = null;
    }
    const end = turn ? speechEnd : decoded.duration;
    if (turn) {
      if (musicIntro) turn.musicAt = at + Math.min(end, musicIntro.after) - startOffset;
      turn.endsAt = turn.musicAt ?? at + end - startOffset;
      if (turn.next) armHandoff(turn);
    }
    src.connect(inputFor(bus));
    src.onended = () => {
      if (voiceSource === src) {
        mixer?.stopCue();
        completedVoiceSeq = mySeq;
        voiceSource = null;
        meter.refresh();
        if (finishHandoff(turn)) return;
        voiceSpeechEndsAt = null;
        voiceChannelId = null;
        if (pendingAfterVoice) {
          flushPendingAfterVoice(mySeq);
          return;
        }
        if (tuned && mySeq === seq && typeof onTrackEndedCb === "function") {
          const spoken = activeSegId && !instrumental && !musicIntro
            && (activeKind === "voice" || activeKind === "spot");
          try { onTrackEndedCb(spoken ? { finishedVoiceId: activeSegId } : undefined); } catch (_) {}
        }
      }
    };
    if (turn && end > startOffset) src.start(at, startOffset, end - startOffset);
    else src.start(at, startOffset);
    voiceSource = src;
    const timeAt = position => {
      const relative = position - startOffset;
      const fast = Math.min(Math.max(0, relative), catchupRate * catchupSec);
      return at + fast / catchupRate + (relative - fast);
    };
    // Starting a padded recording does not mean the first word has played.
    const first = Number.isFinite(firstSample) ? timeAt(firstSample / decoded.sampleRate) : at;
    voiceClock = hasCtxClock ? { at, first, wall: performance.now(), bus, timeAt, end: timeAt(end) } : null;
    syncCue(lastSyncOnAir);
    meter.refresh();
  }

  // A later poll may shorten or extend the cut while play() is pending.
  function scheduleCut(clock, finish, onClock) {
    refreshInterval = updated => {
      onClock?.(updated);
      if (intervalTimer) window.clearTimeout(intervalTimer);
      intervalTimer = null;
      if (!Number.isFinite(updated.end)) return;
      const timer = window.setTimeout(() => {
        if (timer === intervalTimer) finish();
      }, Math.max(0, Math.ceil((updated.end - updated.position()) * 1000)));
      intervalTimer = timer;
    };
    refreshInterval(clock);
  }

  function expireOfflineInterval() {
    if (directAnnounced && !lastSyncOnAir && !directAnnounced.withinSlot()) {
      retireExpiredTrack(null);
    }
  }

  function rememberIntervalCut() {
    // The timer or ended event can win the race with a real extension.
    // Keep only the interrupted cursor. The next card must offer the
    // same channel, slot and recording, and pass the prior clock check.
    if (hasIntervalPosition() && (directAudio !== directElement || !directAudioPlaying)
        && !directAudio.ended && directAnnounced?.once && !directAnnounced.withinSlot()) {
      pausedInterval = intervalPosition();
    }
  }

  function syncIntervalCut() {
    if (!tuned || !directAudioActive || directAudio === directElement || !directAnnounced?.once) return;
    // A suspended context stops the audio clock while the station keeps
    // advancing. Timers and the next on-air poll may still be queued.
    const clock = directAnnounced.clock();
    const left = clock.end - clock.position();
    if (left > 0) return directAudio.cutAfter(left);
    if (lastSyncOnAir) expiredSongCards.add(lastSyncOnAir);
    retireExpiredTrack(lastSyncOnAir);
  }

  function playStationSignal(clock, mySeq, once) {
    stopVoice();
    stopTrackDecks();
    const ctx = ensureAudioContext();
    const current = () => tuned && mySeq === seq && refreshInterval !== null;
    function clearGesture() {
      if (gestureSeq !== mySeq) return;
      gestureSeq = null;
      if (hearBtn) hearBtn.hidden = true;
    }
    function sound(updated) {
      clock = updated;
      const left = clock.end - clock.position();
      if (!ctx?.createOscillator || !(left > 0)) return;
      if (ctx.state !== "running") {
        stopSignal();
        if (gestureSeq !== mySeq) {
          requestGesture();
          ctx.resume().then(() => {
            if (current() && !awaitingFirstSnapshot && ctx.state === "running") sound(clock);
          }, () => {});
        }
        return;
      }
      clearGesture();
      if (once) joinClock = clock;
      stationSignal.play(ctx, left);
    }
    scheduleCut(clock, () => {
      if (!current()) return;
      if (once && lastSyncOnAir) expiredSongCards.add(lastSyncOnAir);
      stopDirectAudio();
      clearGesture();
      activeDeckKey = null;
      onTrackEndedCb?.();
    }, sound);
  }

  function playDirectAudio(url, clock, mySeq, route) {
    const musicAfter = route?.promo ? route.track.seconds : route?.substitute ? route.track.music_after : null;
    const repeat = INTERVAL_PATH_RE.test(url);
    if (!directAudio || (!TRACK_PATH_RE.test(url) && !MEDIA_PATH_RE.test(url) && !repeat)) return;
    stopVoice();
    youtube.stop();
    spotify.stop();
    apple.stop();
    embeds.stop();
    stopDirectAudio();
    const bus = route?.promo ? "station" : "music";
    if (directBus !== bus) {
      directBus = bus;
      if (directInput) {
        directInput.disconnect();
        directInput.connect(inputFor(bus));
      }
    }
    const ctx = ensureAudioContext();
    applyVolume();
    directAudioActive = true;
    if (repeat && Number.isFinite(musicAfter) && musicAfter > 0) {
      directAnnounced = route.resume ?? { id: activeSegId, channel: activeChannelId, key: activeRoute, at: 0 };
      directAnnounced.once = route.once;
      if (route.promo) {
        directAnnounced.promoKey = route.key;
        // A paused deck can outlive its selector. Resume only the retry
        // belonging to this exact feature of the same song and channel.
        if (youtube.ownRetry()?.idleBackup === route.key) directAnnounced.videoRetry = youtube.ownRetry();
      }
      directAnnounced.clock = () => clock;
      directAnnounced.withinSlot = () => Number.isFinite(clock.end) && clock.position() < clock.end;
    }
    function clearStartup() {
      if (directStartup) window.clearTimeout(directStartup);
      directStartup = null;
    }
    function finishInterval(recheck = false) {
      if (mySeq !== seq || !tuned || !directAudioActive) return;
      if (!lastSyncOnAir && !recheck) return retireExpiredTrack(null);
      rememberIntervalCut();
      stopDirectAudio();
      activeDeckKey = null;
      if (gestureSeq === mySeq) {
        gestureSeq = null;
        if (hearBtn) hearBtn.hidden = true;
      }
      if (recheck) {
        if (lastSyncOnAir) expiredSongCards.add(lastSyncOnAir);
        else listening?.reset();
        lastSyncOnAir = null;
        onTrackEndedCb?.({ discardSnapshot: true });
      } else onTrackEndedCb?.();
    }
    function finishFeature() {
      listening?.completeFallback(activeChannelId, activeSegId, directAnnounced.promoKey);
      // Get the current song and position before spending the original retry.
      if (route.promo && youtube.ownRetry()?.idleBackup === route.key) return finishInterval(true);
      if (!lastSyncOnAir || !retryPlayer(mySeq)) finishInterval();
    }
    function missedNotice() {
      // Metadata or play() can arrive after the last complete notice would fit.
      if (listening?.prefersStation && !route.promo) return window.RadioPlayer.reselect();
      // A gesture cannot make the notice fit. Try another source or refresh
      // the schedule so an extension can start this recording anew.
      if (!retryPlayer(mySeq)) finishInterval();
    }
    function failed(error) {
      if (mySeq !== seq || !tuned || !directAudioActive) return;
      // The relay cannot serve a fresh range. Keep the position until
      // the origin confirms this same file, instead of failing it for good.
      if (directAnnounced?.once && hasIntervalPosition() && directAnnounced.withinSlot()
          && (!lastSyncOnAir || lastSyncOnAir.continuity)) {
        pausedInterval = intervalPosition();
        return finishInterval();
      }
      if (directAnnounced && !lastSyncOnAir) return finishInterval();
      if (repeat && clock.position() >= clock.end) return finishInterval();
      if (route?.promo && directAudioPlaying && youtube.ownRetry()?.idleBackup === route.key) {
        listening.failed(clock.end - clock.position(), null, false, youtube.ownRetry().deferred);
        return finishInterval(true);
      }
      clearStartup();
      directAudioPlaying = false;
      if (directAudio !== directElement) releaseDirectMedia();
      // Autoplay permission says nothing about the recording. Keep it for the next gesture.
      if (error?.name === "NotAllowedError" || !retryPlayer(mySeq)) requestGesture();
    }
    if (route?.hasNext || route?.startupVideo) directStartup = window.setTimeout(failed, providers.readyMs);
    function followCut(updated) {
      clock = updated;
      if (directAudio !== directElement) directAudio.cutAfter(clock.end - clock.position());
    }
    if (repeat) scheduleCut(clock, finishInterval, followCut);

    // A range can load successfully but fail to decode at the first seek.
    // A second press would repeat the same seek. Read that station file
    // once from the beginning and start its decoded audio at live time.
    let recovering = false;
    function mediaFailed(error) {
      if (mySeq !== seq || !tuned || !directAudioActive || recovering || directAudio !== directElement) return;
      if (!TRACK_PATH_RE.test(url) || directAudioPlaying || !directInput || ctx?.state !== "running"
          || error?.name === "NotAllowedError" || !Number.isFinite(clock.end)
          || !window.RadioStationAudio.canRecover(directElement)) return failed(error);
      if (clock.position() >= clock.end) return finishInterval();
      recovering = true;
      releaseDirectMedia();
      if (!directStartup) directStartup = window.setTimeout(failed, providers.readyMs);
      scheduleCut(clock, finishInterval, followCut);
      bufferRecording();
    }
    const startPlay = async () => {
      if (mySeq !== seq || !tuned || !directAudioActive) return;
      const starting = directAudio;
      // The buffer is already decoded. A pending resume needs a listener
      // gesture, not a different file. Keep the station cut armed.
      if (starting !== directElement) clearStartup();
      if (directInput && ctx && ctx.state !== "running" && typeof ctx.resume === "function") {
        await Promise.race([
          ctx.resume().catch(() => {}),
          new Promise((resolve) => window.setTimeout(resolve, 1200)),
        ]);
        if (mySeq !== seq || !tuned || !directAudioActive || starting !== directAudio) return;
        if ((repeat || recovering) && clock.position() >= clock.end) return finishInterval();
        if (ctx.state !== "running") {
          requestGesture();
          if (starting !== directElement) return;
        }
      }
      if ((repeat || recovering) && clock.position() >= clock.end) return finishInterval();
      // An announced interlude belongs to this listener. Always start with
      // the disclosure, even if a failed provider used up part of the song.
      if (directAnnounced) {
        if (route.once && directAnnounced.at >= directAudio.duration) return finishFeature();
        const start = directAnnounced.at >= directAudio.duration ? musicAfter : directAnnounced.at;
        if (clock.end - clock.position() <= Math.max(0, musicAfter - start)) return missedNotice();
        if (!route.promo && directAudio.duration <= musicAfter) return failed();
        try { directAudio.currentTime = start; } catch (error) { failed(error); return; }
      } else if (!seekLive(directAudio, clock, repeat)) {
        if (clock.position() < clock.end) failed();
        return;
      }
      try {
        if (directAudio === directElement) await directAudio.play();
        else {
          directAudio.play();
          directAudio.cutAfter(clock.end - clock.position());
        }
        if (mySeq !== seq || !tuned || !directAudioActive || starting !== directAudio) return;
        clearStartup();
        const remaining = clock.end - clock.position();
        if (repeat && remaining <= 0) return finishInterval();
        if (directAudio.paused || directAudio.ended) return;
        // play() may have been held for the entire time the tab was hidden.
        if (directAnnounced) {
          if (remaining <= Math.max(0, musicAfter - directAudio.currentTime)) return missedNotice();
        } else if (!catchUpMedia(directAudio, clock, repeat)) {
          stopDirectAudio();
          return;
        }
        directAudioPlaying = true;
        // A short spoken feature gives a stalled video time to recover.
        // A substitute song or another recording has already taken its place.
        youtube.replacedBy(route?.promo ? route.key : null);
      } catch (error) {
        if (starting === directElement) mediaFailed(error);
        else if (starting === directAudio) failed(error);
        return;
      }
      meter.refresh();
    };
    const onEnded = () => {
      if (mySeq !== seq || !tuned || !directAudioActive) return;
      const remaining = clock.end - clock.position();
      if (repeat && remaining <= 0) return finishInterval();
      // An audio cut can precede the station timer. Keep the interrupted
      // position for the timer or an extension instead of completing the file.
      if (directAudio !== directElement && directAudio.cutReached) return;
      directAudioPlaying = false;
      clearStartup();
      if (directAnnounced && route.once) return finishFeature();
      // A long slot may need another pass, but the spoken notice belongs
      // only at the start. A truncated file must not trigger a tight loop.
      if (directAnnounced && directAudio.currentTime >= directAudio.duration - 0.1
          && directAudio.duration > musicAfter + 1) {
        directAnnounced.at = musicAfter;
        startPlay();
        return;
      }
      // Catalog duration is rounded to whole seconds. Ordinary EOF refreshes
      // the live timeline, a short or truncated rendition tries another route.
      if (directAnnounced && !lastSyncOnAir) return finishInterval();
      if (remaining > 1 && retryPlayer(mySeq)) return;
      // An early EOF does not move the scheduled cut or notify it twice.
      if (repeat && Number.isFinite(clock.end)) return;
      if (typeof onTrackEndedCb === "function") {
        try { onTrackEndedCb(); } catch (_) {}
      }
    };
    const canBuffer = directAnnounced?.once && directInput
      && window.RadioStationAudio.canBuffer(route.track.seconds);
    function bufferRecording() {
      const interval = new window.RadioStationAudio.Recording(ctx, {
        output: () => inputFor(bus),
        onRunning() {
          if (directAudio !== interval) return;
          if (!recovering) return syncIntervalCut();
          if (!catchUpMedia(interval, clock)) return finishInterval();
          interval.cutAfter(clock.end - clock.position());
        },
      });
      directAudio = interval;
      interval.onended = onEnded;
      interval.load(url).then(loaded => {
        if (directAudio !== interval || mySeq !== seq || !tuned) return;
        if (loaded) startPlay();
        else if (recovering) failed();
        else {
          releaseDirectMedia();
          stream(false);
        }
      }, error => {
        if (directAudio === interval) failed(error);
      });
    }
    // While waiting for metadata the listener might put the tab behind
    // another window. Never switch an element that has already started.
    function stream(watchVisibility) {
      directElement.loop = repeat && !directAnnounced;
      directElement.src = url;
      directElement.onended = onEnded;
      directElement.onerror = mediaFailed;
      if (directElement.readyState >= 1) return startPlay();
      function ready() {
        if (cancelDirectLoad !== cancel) return;
        cancel();
        startPlay();
      }
      function hidden() {
        if (cancelDirectLoad !== cancel || document.visibilityState !== "hidden"
            || directElement.readyState >= 1 || ctx.state !== "running") return;
        if (clock.position() >= clock.end) return finishInterval();
        releaseDirectMedia();
        bufferRecording();
      }
      function cancel() {
        directElement.removeEventListener("loadedmetadata", ready);
        if (watchVisibility) {
          document.removeEventListener?.("visibilitychange", hidden);
          ctx.removeEventListener?.("statechange", hidden);
        }
        cancelDirectLoad = null;
      }
      cancelDirectLoad = cancel;
      directElement.addEventListener("loadedmetadata", ready, { once: true });
      if (watchVisibility) {
        // The user's resume can settle after the only visibility change.
        document.addEventListener?.("visibilitychange", hidden);
        ctx.addEventListener?.("statechange", hidden);
      }
    }
    if (canBuffer && document.visibilityState === "hidden" && ctx.state === "running") bufferRecording();
    else stream(canBuffer);
  }

  function stageDoc() {
    return ytStage?.ownerDocument || document;
  }

  function stageWin() {
    return stageDoc().defaultView || window;
  }

  function moveVideo(targetWin) {
    // A frame prepared for the next song cannot follow the stage to another
    // window either: moving it reloads it.
    if (activeSource !== "youtube") return youtube.discard();
    // Moving the frame reloads it, so a song in its last seconds stops here
    // and the item that waits for its ending starts.
    if (pendingAfterVoice) {
      youtube.discard();
      flushPendingAfterVoice(seq);
      return;
    }
    if (tuned) youtube.moveTo(targetWin);
  }

  // Moving a card reloads it, so the song joins the station again there. A
  // song that the listener paused waits for their press on the card.
  function moveSpotify() {
    if (!tuned || activeSource !== "spotify" || spotify.onDesktop()) return;
    if (widgetHold.isPaused()) return spotify.reopen();
    // The card that was buffering is gone.
    widgetHold.release();
    if (awaitingFirstSnapshot) resumeProvider = true;
    else syncAgain();
  }

  // Whether the window that a service's player stands in shows. The mini
  // player can hold the video and Spotify's card.
  function cardVisible(provider) {
    if (provider === "spotify") return spotify.isVisible();
    return (provider === "youtube" ? stageDoc() : document).visibilityState !== "hidden";
  }

  function videoVisible() {
    if (!cardVisible("youtube")) return false;
    if (!ytStage?.getBoundingClientRect) return true;
    // The stage reserves the full frame size even before the API is ready.
    // Measure it in place, without scrolling the listener back to the dial.
    const hidden = ytStage.hidden;
    if (hidden) ytStage.hidden = false;
    const box = ytStage.getBoundingClientRect();
    if (hidden) ytStage.hidden = true;
    return frameVisible(box);
  }

  function frameVisible(box) {
    // Pinch zoom and a mobile keyboard can shrink or pan the visible
    // area without changing the layout viewport used by the observer.
    const win = stageWin();
    const view = win.visualViewport;
    const left = view?.offsetLeft ?? 0;
    const top = view?.offsetTop ?? 0;
    const width = Math.min(box.right, left + (view?.width ?? win.innerWidth)) - Math.max(box.left, left);
    const height = Math.min(box.bottom, top + (view?.height ?? win.innerHeight)) - Math.max(box.top, top);
    return box.width >= 200 && box.height >= 200
      && width > 0 && height > 0 && 2 * width * height > box.width * box.height;
  }

  function videoViewChanged() {
    const visible = videoVisible();
    const transitionedToVisible = lastVideoVisible === false && visible === true;
    lastVideoVisible = visible;
    if (activeSource === "station" && directAnnounced && !directAnnounced.promoKey
        && !listening?.prefersStation && transitionedToVisible) return true;
    if (activeSource !== "youtube" || youtube.isPaused() || gestureSeq === seq) return false;
    const offscreen = !visible;
    return offscreen !== youtube.isWaitingForView();
  }

  function refreshVideoView() {
    if (!tuned || !lastSyncOnAir || !videoViewChanged()) return;
    if (awaitingFirstSnapshot) {
      if (activeSource === "youtube" && !youtube.isWaitingForView()) youtube.waitForView();
      return;
    }
    syncAgain();
  }

  if (ytStage) {
    document.addEventListener?.("visibilitychange", () => {
      if (document.visibilityState === "hidden") refreshVideoView();
      else if (activeSource === "station" && directAnnounced && !directAnnounced.promoKey
          && !listening?.prefersStation) refreshVideoView();
    });
    window.visualViewport?.addEventListener("resize", refreshVideoView);
    // The page can move under a smaller visual viewport at normal zoom
    // too, for example when the on-screen keyboard covers part of it.
    window.addEventListener("scroll", refreshVideoView, { passive: true });
    window.visualViewport?.addEventListener("scroll", refreshVideoView);
    if (window.IntersectionObserver) {
      new window.IntersectionObserver(refreshVideoView, { threshold: [0, 0.5, 0.501, 1] }).observe(ytStage);
      if (boothSlot && boothSlot !== ytStage) {
        new window.IntersectionObserver((entries) => {
          const entry = entries && entries[entries.length - 1];
          if (entry && Number.isFinite(entry.intersectionRatio)) {
            mini.setSlotVisible(entry.intersectionRatio);
          }
          refreshVideoView();
        }, { threshold: [0, 0.5, 1] }).observe(boothSlot);
      }
    }
    if (window.ResizeObserver) new window.ResizeObserver(refreshVideoView).observe(ytStage);
  }

  function playYouTube(video, clock, mySeq, failed = () => youtube.failed(mySeq)) {
    if (!VIDEO_RE.test(video)) return;
    stopVoice();
    stopDirectAudio();
    spotify.stop();
    apple.stop();
    embeds.stop();
    youtube.play(video, clock, mySeq).catch(failed);
  }

  function playVaultVideo(stageId, url, clock, muteForSegmentAudio, keepTrackEmbed, force) {
    if (!vaultVideo || !MEDIA_PATH_RE.test(url)) return;
    const same = !force && activeStageVideo && activeStageVideo.id === stageId;
    if (waitingForVideoAudio() && (!same || muteForSegmentAudio) && hearBtn) hearBtn.hidden = true;
    vaultVideoMuteOverride = Boolean(muteForSegmentAudio);
    if (same) {
      if (waitingForVideoAudio() && hearBtn) hearBtn.hidden = musicSilent();
      try {
        vaultVideo.volume = musicLevel();
        vaultVideo.muted = muted || !musicLevel() || vaultVideoMuteOverride;
      } catch (_) {}
      return;
    }
    if (!keepTrackEmbed) {
      youtube.stop();
    }
    if (vaultLoadedHandler) {
      try { vaultVideo.removeEventListener("loadedmetadata", vaultLoadedHandler); } catch (_) {}
      vaultLoadedHandler = null;
    }
    vaultVideo.hidden = false;
    vaultVideo.src = url;
    vaultVideo.volume = musicLevel();
    vaultVideo.muted = muted || !musicLevel() || vaultVideoMuteOverride;
    startVaultVideo(stageId, clock);
  }

  function retryVaultVideo() {
    const stage = lastSyncOnAir?.stage;
    if (!tuned || awaitingFirstSnapshot || !stage || musicSilent() || !waitingForVideoAudio()) return false;
    if (stage.id !== activeStageVideo.id) return false;
    if (hearBtn) hearBtn.hidden = true;
    startVaultVideo(stage.id, playbackClock(stage));
    return true;
  }

  function startVaultVideo(stageId, clock) {
    // A visual-only poll retires audio callbacks. Keep ownership of this
    // play attempt independently until the stage changes or we try again.
    const attempt = { id: stageId, blocked: false };
    activeStageVideo = attempt;
    vaultPlaying = false;
    const current = () => tuned && activeStageVideo === attempt;
    const startPlay = async () => {
      if (vaultLoadedHandler === startPlay) vaultLoadedHandler = null;
      if (!current() || !seekLive(vaultVideo, clock)) return;
      try {
        await vaultVideo.play();
        if (!current()) return;
        if (!catchUpMedia(vaultVideo, clock)) stopVaultVideo();
        else vaultPlaying = true;
      } catch (_) {
        if (!current()) return;
        attempt.blocked = true;
        if (waitingForVideoAudio() && hearBtn) hearBtn.hidden = musicSilent();
      }
      meter.refresh();
    };
    if (vaultVideo.readyState >= 1) {
      startPlay();
    } else {
      vaultLoadedHandler = startPlay;
      vaultVideo.addEventListener("loadedmetadata", startPlay, { once: true });
    }
  }

  // A fulfilled play() can still be waiting for the next frame.
  function meterActive(media, playing) {
    return playing && media && !media.paused && !media.ended && media.readyState >= media.HAVE_FUTURE_DATA;
  }

  // What the level meter shows. An embed owns its output, so the listener's
  // volume slider says nothing about decoded audio, preview availability or
  // provider playback.
  function meterReading() {
    const direct = directAudio === directElement ? meterActive(directAudio, directAudioPlaying)
      : directAudioPlaying && !directAudio.paused;
    const measured = tuned && audioCtx && audioCtx.state === "running"
      && (voiceSource || stationSignal.isSounding() || (direct && directInput)) && analyser && voiceData;
    if (measured) analyser.getFloatTimeDomainData(voiceData);
    const source = ({
      youtube: youtube.isPlaying() && "YouTube", spotify: spotify.isPlaying() && "Spotify",
      apple_music: apple.isPlaying() && "Apple Music", soundcloud: embeds.isPlaying() && "SoundCloud",
    })[activeSource] || (direct && !directInput ? "Audio" : null)
      || (meterActive(vaultVideo, vaultPlaying) && !vaultVideo.muted && !outputSilent() ? "Video" : null);
    return { on: tuned, samples: measured ? voiceData : null, source, playing: Boolean(voiceSource || direct) };
  }

  directAudio?.addEventListener?.("timeupdate", () => {
    expireOfflineInterval();
    meter.refresh();
  });

  meter.showOnce();

  // Keep the script ready for the first Tune In on a YouTube song. A
  // picture, a spoken introduction or a future song is not that request.
  let preparedYouTube = false;
  function prepareYouTube(data) {
    if (preparedYouTube || !ytStage || !/^https?:$/.test(window.location?.protocol)
        || document.visibilityState === "hidden" || data?.state !== "live" || data.continuity
        || !["auto", "youtube"].includes(listening?.preferred)) return;
    const item = listening.slot(data);
    if (item?.kind !== "track" || item.track?.audio_url
        || typeof item.track?.video !== "string" || !VIDEO_RE.test(item.track.video)
        || (Number.isFinite(item.ends_at) && item.ends_at <= data.now)) return;
    // A failed preload must not make every station poll retry the SDK.
    // The player can still retry on demand when a listener tunes in.
    preparedYouTube = true;
    providers.youTube().catch(() => {});
  }

  // Keep only listener intent on this navigation entry. A restored document
  // always takes its audio, channel clock and offsets from a fresh /on-air.
  let returnFromCache = false;
  let awaitingFirstSnapshot = false;
  let snapshotBeforeReturn = null;
  let restoredItem = null;
  let restoredVoice = null;
  let resumeProvider = false;
  function rememberListening() {
    try {
      const state = { ...window.history.state };
      state.radioListening = { tuned, volume, muted };
      window.history.replaceState(state, "");
    } catch (_) {
      // Navigation state can be unavailable in a restricted embedding.
    }
  }

  function restoreListening(fromCache) {
    if (tuned) return;
    let listen = fromCache;
    if (!fromCache) {
      try {
        const nav = performance.getEntriesByType?.("navigation")?.[0]?.type;
        if (!document.wasDiscarded && nav !== "reload" && nav !== "back_forward") return;
        const saved = window.history.state?.radioListening;
        if (!saved || !Number.isFinite(saved.volume) || saved.volume < 0 || saved.volume > 1
            || typeof saved.muted !== "boolean" || typeof saved.tuned !== "boolean") return;
        listen = saved.tuned;
        volume = saved.volume;
        muted = saved.muted;
      } catch (_) { return; }
    }
    tuned = listen;
    awaitingFirstSnapshot = tuned;
    if (tuned) meter.start();
    const tune = document.getElementById("tune");
    if (tune && tuned) {
      tune.textContent = listening?.tuneLabel(true) || "Stop";
      tune.classList.add("is-tuned");
    }
    const slider = document.getElementById("volume");
    const percent = Math.round(100 * volume);
    if (slider) slider.value = String(percent);
    const label = document.getElementById("volume-pct");
    if (label) label.textContent = percent + "%";
    const mute = document.getElementById("mute");
    if (mute) {
      mute.classList.toggle("is-muted", muted);
      mute.textContent = muted ? "MUTE" : "VOL";
    }
  }

  window.addEventListener("pagehide", event => {
    returnFromCache = Boolean(event?.persisted && tuned);
    tuned = false;
    stopAll();
  });

  window.addEventListener("pageshow", event => {
    if (event?.persisted && returnFromCache) restoreListening(true);
    returnFromCache = false;
    const tuneBtn = document.getElementById("tune");
    if (tuneBtn && !tuned) {
      tuneBtn.textContent = listening?.tuneLabel(false) || "Tune In";
      tuneBtn.classList.remove("is-tuned");
    }
  });

  restoreListening(false);
  mixer?.onChange((bus, value, previous) => {
    if (bus === "music") {
      const suspended = previous === 0 && value > 0 && (
        (activeSource === "spotify" && !spotify.onDesktop())
        || (activeSource === "apple_music" && apple.isIdle())
        || (activeSource === "soundcloud" && !embeds.hasWidget())
        || (activeSource === "youtube" && !youtube.isPlaying() && (gestureSeq === seq || youtube.isWatchDue()))
        || waitingForVideoAudio()
      );
      updateOutput(suspended);
    } else if (bus === directBus && directAudioActive && !directInput) {
      applyDirectVolume();
    }
    meter.refresh();
  });

  window.RadioPlayer = {
    frameVisible,
    videoVisible,
    openMiniPlayer: mini.open,
    primeMiniPlayer: mini.prime,
    isMiniPlayerOpen: mini.isOpen,
    isDocked: mini.isDocked,
    undock: mini.undock,
    setMiniMode: mini.setPopup,
    suspendForReport() {
      // Detach the pause from its player. An old widget can finish
      // buffering and start itself even after a listener pressed Pause.
      if (activeSegId && (youtube.isPaused() || widgetHold.isPaused())) {
        reportPause = { channel: activeChannelId, id: activeSegId };
      }
      window.RadioPlayer.stop({ interrupted: true });
      // The pre-click status check may have just started a song. Its
      // unfinished iframe must not win a race with the returning player.
      youtube.dropUnfinished();
    },
    reportLevel() {
      return outputSilent() ? 0 : volume * (mixer?.gain("station") ?? 1);
    },
    refreshStalledMeter() {
      // Reuse the receiver's one-second progress tick for speech and embeds.
      if (tuned) meter.refreshStalled();
    },
    isTuned() {
      return tuned;
    },
    listeningState() {
      return { listening: tuned, source: activeSource ?? "idle", apple: apple.isReady() };
    },
    outputLevel() {
      return outputSilent() ? 0 : volume;
    },
    youtubePlayback() {
      if (activeSource !== "youtube" || !tuned || musicSilent()) return null;
      if (youtube.isWaitingForView()) return "offscreen";
      return youtube.isPlaying() ? "playing" : gestureSeq === seq ? "retry" : "waiting";
    },
    // Paused and finished players wait too, but nothing is on its way.
    songLoading() {
      return activeSource === "apple_music" ? apple.isStarting()
        : window.RadioPlayer.youtubePlayback() === "waiting" && youtube.isLoading();
    },
    // Why Apple Music is silent, or null while it is not.
    appleStopped() {
      if (activeSource !== "apple_music" || !apple.isStopped() || musicSilent()) return null;
      return apple.isElsewhere() ? "elsewhere" : "paused";
    },
    soloistEnded(id) {
      return tuned && activeSource === "spotify" && spotify.hasEnded(id);
    },
    soloistUncertain(id) {
      return activeSegId === id && spotify.isUncertain();
    },
    takeSoloistCheck: spotify.takeStartCheck,
    manualSpotify(id) {
      return spotify.isManual() && tuned && activeSource === "spotify" && activeSegId === id;
    },
    syncSoloist: spotify.syncAgain,
    reselect(chosen = false) {
      if (chosen) apple.claim(apple.isPreferred());
      if (tuned && listening?.slot(lastSyncOnAir)?.track && activeKind === "track") {
        acceptVideoPress();
        syncAgain({ force: chosen && apple.isStopped() });
      }
      // Another tab may have the player when this one no longer wants it.
      if (chosen && !apple.isPreferred() && activeSource !== "apple_music") apple.release();
    },
    setOnHandoff(fn) {
      onHandoffCb = typeof fn === "function" ? fn : null;
    },
    setOnTrackEnded(fn) {
      onTrackEndedCb = typeof fn === "function" ? fn : null;
    },
    setOnProviderRetry(fn) {
      onProviderRetryCb = typeof fn === "function" ? fn : null;
    },
    setOnPendingFlushed(fn) {
      onPendingFlushedCb = typeof fn === "function" ? fn : null;
    },
    setOnToggleTune(fn) {
      onToggleTuneCb = typeof fn === "function" ? fn : null;
    },
    shouldDefer(onAir) {
      return remainingVoiceTailSec(onAir) !== null;
    },
    isAppleMusicReady: apple.isReady,
    syncAppleButton: apple.showConnection,
    setCapabilities(caps) {
      if (caps && typeof caps === "object") {
        capabilities = {
          stage: Boolean(caps.stage),
          apple_music: Boolean(caps.apple_music),
          spotify_soloist: Boolean(caps.spotify_soloist),
          local_channel: typeof caps.local_channel === "string" ? caps.local_channel : null,
        };
        apple.offered(caps.country);
        if (spotify.onDesktop() && !canUseDesktop()) {
          spotify.stop();
          window.RadioPlayer.reselect();
        }
      }
    },
    async connectAppleMusic() {
      apple.claim(listening?.preferred !== "youtube" || activeSource === "apple_music");
      const mySeq = seq;
      const fallback = activeFallbackMeta;
      const pause = youtube.currentPause();
      const interval = directAnnounced ?? pausedInterval;
      const request = lastSyncOnAir ? listening?.appleRetryTarget(lastSyncOnAir) : interval?.appleTarget;
      const inst = await apple.configure();
      await inst.authorize();
      apple.showConnection();
      const sameInterval = interval && (interval === directAnnounced || interval === pausedInterval);
      const target = fallback?.appleSeq ?? (sameInterval ? seq : mySeq);
      let retry = false;
      // A stalled deck may have been retired on tab return. Only its own
      // surviving interval can take the grant across that sequence change.
      if (inst.isAuthorized && !lastSyncOnAir && sameInterval && request && request === interval.appleTarget) {
        interval.retryOnReturn = request;
      } else if (target === seq && inst.isAuthorized && pause === youtube.currentPause()) {
        retry = listening?.retryApple(lastSyncOnAir, request) ?? false;
        if (fallback?.appleSong || retry || activeSource === "youtube" || activeSource === "station") {
          youtube.forgetPause();
        }
        if (!listening && fallback?.appleSong) standaloneFailures.delete("apple:" + fallback.appleSong);
      }
      resumeAuthorizedApple(target, retry);
      return Boolean(inst.isAuthorized);
    },
    rememberListening,
    onVisible() {
      syncIntervalCut();
      // The song can end while the first poll after a tab return is in flight.
      // If the cut already passed, let the fresh response set the clock.
      if (!tuned || (songCut && performance.now() >= songCut.deadline)) songCut = null;
      if (!tuned) return;
      expireOfflineInterval();
      mixer?.stopCue();
      if (!awaitingFirstSnapshot) snapshotBeforeReturn = lastSyncOnAir ?? observation?.idle ?? null;
      widgetHold.tabReturned();
      awaitingFirstSnapshot = true;
      // An outro timer belongs to the poll that queued it. Only a fresh
      // snapshot can authorize a handover after the tab returns.
      clearPendingAfterVoice();
      // A running context does not prove that an individual deck is playing.
      // Retire stalled attempts separately. The app requests a new /on-air
      // so a late completion cannot resume the previous position or song.
      const suspended = audioCtx && audioCtx.state !== "running";
      if (activeStageVideo?.id && vaultVideo && mediaStalled(vaultVideo, vaultPlaying)) stopVaultVideo();
      const retryDirect = directStalled();
      // Invalidate an unfinished start as well as an already paused deck.
      // Initialization promises may still be reused by the next live item.
      // A pending desktop sync owns a separate player. Let it settle, then
      // retry a confirmed failure only on the fresh station response.
      const retryProvider = !spotify.onDesktop() && providerStalled();
      // A tab may already have resumed Web Audio after a long freeze.
      // Compare elapsed clocks, independent of the speech catch-up rate.
      const missedAudio = voiceClock && audioCtx &&
        (performance.now() - voiceClock.wall) / 1000 - (audioCtx.currentTime - voiceClock.at) > 1;
      const retrySignal = activeSource === "station" && !directAudioActive && suspended;
      if ((voiceSource && (suspended || missedAudio)) || retrySignal || retryDirect || retryProvider) {
        if (retryDirect) pausedInterval = intervalPosition();
        // The successor may already be buffered. Its channel, ID and live
        // key are rechecked by nextLine on the next poll.
        // Cancel stale starts before onReady. The fresh poll may adopt
        // the pending player, but it still counts as this slot's retry.
        const channel = observation?.channel;
        const heard = beforeBreak(observation);
        retireAudio(true, retryProvider ? youtube.ownRetry() : null);
        // No old clock crosses a suspended tab. Remember an interrupted
        // voice if the first fresh response is another emergency break.
        if (channel && heard.played) observation = { channel, beforeBreak: heard };
      }
      if (!suspended) return;
      if (audioCtx.state === "closed") {
        audioCtx = null;
        directInput = null;
      }
      ensureAudioContext();
    },
    toggleTune() {
      window.RadioReport?.session?.discardReturn?.();
      reportPause = null;
      tuned = !tuned;
      rememberListening();
      if (tuned) {
        // An absent or expired card delays the first sync until a fresh poll.
        spotify.forgetExit();
        apple.claim();
        awaitingTuneAt = performance.now();
        ensureAudioContext();
        meter.start();
        mini.prime();
      } else {
        flushPendingAfterVoice(seq);
        stopAll();
      }
      mini.sync();
      return tuned;
    },
    stop(options) {
      window.RadioReport?.session?.discardReturn?.();
      if (!options?.interrupted) {
        songCut = null;
        reportPause = null;
      }
      // Repeated failed polls can retire all media without losing the
      // cursor. A refusal, explicit stop or channel change still clears it.
      let resume = null;
      if (options?.interrupted) {
        // The browser can pause a buffer without delivering an error event.
        const cursor = pausedInterval || (hasIntervalPosition() && !directAudio.ended && intervalPosition());
        // A dropped poll can coincide with a scheduled cut. The cursor
        // alone cannot reopen it. A fresh offer and later cut are needed.
        if (cursor?.once && (cursor.withinSlot() || cursor.at > 0)) resume = cursor;
      }
      stopAll();
      pausedInterval = resume;
    },
    keepStationAudio(options) {
      // A range request can fail between the first two missed polls.
      // Detach a one-play file early. Other decks keep the normal grace.
      if (options?.grace && !directAnnounced?.once) return false;
      // Only the already-started, credited file has its own broadcast cut.
      // Forget the poll so a gesture cannot launch another source from it.
      if (!tuned || !directAnnounced?.withinSlot() || intervalTimer === null ||
          !hasIntervalPosition() || directAudio.ended) return false;
      // The first failed poll can arrive after the browser stopped buffering.
      // Detach the stale poll even then, so recovery can resume the same file.
      const playing = directAudioPlaying && !directAudio.paused && !directAudio.error;
      if (!playing && !directAnnounced.once) return false;
      // Compare the next origin sample with the position at the interruption.
      if (directAnnounced.once) intervalPosition();
      // Keep only the song key for an explicit Connect, never the stale poll.
      if (lastSyncOnAir) directAnnounced.appleTarget = listening?.appleRetryTarget(lastSyncOnAir);
      lastSyncOnAir = null;
      observation = null;
      nextLine.discard();
      stopVoice();
      stopVaultVideo();
      return playing;
    },
    setVolume(pct) {
      const wasSilent = outputSilent();
      const clamped = Math.max(0, Math.min(100, Number(pct) || 0));
      volume = clamped / 100;
      if (clamped > 0 && muted) muted = false;
      updateOutput(wasSilent);
      return { volume: clamped, muted };
    },
    toggleMute() {
      const wasSilent = outputSilent();
      muted = !muted;
      rememberListening();
      updateOutput(wasSilent);
      mini.sync();
      return muted;
    },
    unmuteNow() {
      reportPause = null;
      expireOfflineInterval();
      muted = false;
      apple.claim();
      rememberListening();
      const ctx = ensureAudioContext();
      applyVolume();
      // A blocked signal has no media element with its own retry control.
      const waitingForSignal = activeSource === "station" && !directAudioActive && gestureSeq === seq;
      if (hearBtn && !waitingForSignal) hearBtn.hidden = true;
      if (!pendingAfterVoice && retryVaultVideo()) return muted;
      const resumeSeq = seq;
      const pause = youtube.currentPause();
      const waiting = awaitingFirstSnapshot;
      acceptVideoPress();
      if (waiting && providerNeedsStart()) resumeProvider = true;
      const resync = () => {
        if (!tuned || gestureSilent() || waiting || awaitingFirstSnapshot || resumeSeq !== seq) return;
        if (flushPendingAfterVoice(resumeSeq)) return;
        if (!lastSyncOnAir || lastSyncOnAir.state !== "live") return;
        if (!lastSyncOnAir.playing && !lastSyncOnAir.stage) return;
        if (activeSource === "voice" && (voiceSource || continuousVoice || completedVoiceSeq === seq)) return;
        if (stationSignal.isSounding() && ctx?.state === "running") return;
        const drift = driftNow();
        const clock = playbackClock(lastSyncOnAir.playing || lastSyncOnAir.stage);
        if (clock.position() >= clock.end) {
          retireExpiredTrack(lastSyncOnAir);
          return;
        }
        if (activeStageVideo && vaultVideo && vaultVideo.paused) {
          activeStageVideo = null;
        }
        if (youtube.isPaused()) {
          if (pause !== youtube.currentPause()) return;
          youtube.forgetPause();
        }
        if (activeFallbackMeta?.appleSong && resumeAuthorizedApple(resumeSeq)) return;
        if (activeSource === "youtube" && youtube.isPlaying()) {
          if (lastSyncOnAir.stage && lastSyncOnAir.stage.visual_kind === "video") {
            window.RadioPlayer.sync(lastSyncOnAir, drift);
          }
          return;
        }
        // A manual retry owns its own callbacks, even for the same video.
        if (activeSource === "youtube") youtube.forgetLoad();
        youtube.keepRetry(null);
        activeSegId = null;
        activeKind = null;
        activeSource = null;
        activeDeckKey = null;
        activeStageYtId = null;
        window.RadioPlayer.sync(lastSyncOnAir, drift);
      };
      if (ctx && ctx.state !== "running" && typeof ctx.resume === "function") {
        ctx.resume().then(resync, () => {});
      } else {
        resync();
      }
      mini.sync();
      return muted;
    },
    musicExit(event) {
      if (!event || event.channel !== activeChannelId || typeof event.music_id !== "string"
          || !Number.isFinite(event.ends_at)) return;
      // Keep a cached Tune In card (or a signal behind a protected voice)
      // until its replacement is observed. A newer cue is not that card.
      const { music_id: id, channel } = event;
      if (!sameProgramme(programmeCard, channel, id)) {
        const prior = sameProgramme(pendingProgrammeExit, channel, id) ? pendingProgrammeExit.end : Infinity;
        pendingProgrammeExit = { channel, id, end: Math.min(prior, event.ends_at) };
        return;
      }
      programmeCard.end = Math.min(programmeCard.end, event.ends_at);
      const part = lastSyncOnAir?.playing;
      if (part?.id === id && id === activeSegId) programmeDeck?.update(programmeSlot(part));
    },
    sync(onAir, extraDriftSec, opts) {
      const res = syncImpl(onAir, extraDriftSec, opts);
      followFade();
      mini.sync();
      return res;
    },
  };

  function syncImpl(onAir, extraDriftSec, opts) {
      if (window.RadioReport?.session?.active()) return;
      if (expiredSongCards.has(onAir) || (awaitingFirstSnapshot && onAir && snapshotBeforeReturn === onAir)) return;
      // The next item already waits for this song's ending. Whatever asks to
      // start the song again, such as a hidden tab, gets that item instead.
      if (pendingAfterVoice && activeKind === "track" && onAir === lastSyncOnAir) {
        flushPendingAfterVoice(seq);
        return;
      }
      observeProgramme(onAir);
      const extraDrift = Math.max(0, Number(extraDriftSec) || 0);
      // Finishing the previous voice ages the playback clock, but the listener
      // already witnessed this poll, even if it showed a brief standby.
      const observedDrift = opts?.observedDrift ?? extraDrift;
      if (tuned && keepStationSpot(onAir, observedDrift)) return "deferred";
      if (tuned && (!awaitingFirstSnapshot || voiceSource) && holdForVoice(onAir, extraDrift, observedDrift)) {
        mixer?.finishCue(activeSegId);
        if (awaitingFirstSnapshot) {
          restoredItem = onAir.playing?.id ?? null;
          awaitingFirstSnapshot = false;
          snapshotBeforeReturn = null;
        }
        return "deferred";
      }
      const previous = observation;
      const receivedAt = performance.now();
      const tail = remainingVoiceTailSec(onAir) ?? (opts?.force ? null : remainingSongTailSec(onAir, extraDrift));
      if (tail !== null) {
        if (onAir.finished_voice_ids?.[0] === activeSegId) mixer?.finishCue(activeSegId);
        else mixer?.stopCue();
        // Keep the current stage and audio together. New polls can refresh the
        // next song, but cannot extend the timeout when Web Audio is suspended.
        pendingAfterVoice = { onAir, receivedAt, extraDrift, observedDrift };
        const due = receivedAt + tail * 1000;
        // A short line after a song can leave less time than the first poll did.
        if (voiceTailTimer && activeKind === "track" && due < voiceTailDue - 1) {
          window.clearTimeout(voiceTailTimer);
          voiceTailTimer = null;
        }
        if (!voiceTailTimer) {
          voiceTailDue = due;
          const deferSeq = seq;
          voiceTailTimer = window.setTimeout(() => {
            voiceTailTimer = null;
            flushPendingAfterVoice(deferSeq);
          }, Math.ceil(tail * 1000) + 60);
        }
        return "deferred";
      }
      clearPendingAfterVoice();
      // A poll received while stopped is cached below. Tune In can use
      // that same object once the pre-return snapshot has been excluded.
      const offlineInterval = directAnnounced && !lastSyncOnAir;
      const fresh = awaitingFirstSnapshot || onAir !== lastSyncOnAir;
      // The relay can keep answering polls after the media range stalls.
      // A buffering deck that advanced since the last poll gets another look
      // before we seek. Do not interrupt a file that keeps making progress.
      let checkDirect = offlineInterval;
      if (fresh && directAnnounced?.once && !onAir?.continuity && !directAudio.ended
          && (offlineInterval || lastSyncOnAir?.continuity || directAnnounced.checkBuffer)) {
        directAnnounced.checkBuffer = directAudio === directElement && directAudio.readyState < 2 && !directAudio.paused
          && !directAudio.error && directAudio.currentTime > directAnnounced.at;
        checkDirect = !directAnnounced.checkBuffer;
      }
      lastSyncExtraDrift = songDrift(onAir, receivedAt, extraDrift);
      lastSyncOnAir = onAir || null;
      lastSyncAt = receivedAt;
      const previousChannel = activeChannelId;
      activeChannelId = (onAir && onAir.channel && typeof onAir.channel.id === "string")
        ? onAir.channel.id
        : activeChannelId;
      if (!tuned) {
        prepareYouTube(onAir);
        return;
      }
      const tuneWait = awaitingTuneAt === null ? 0 : (receivedAt - awaitingTuneAt) / 1000;
      awaitingTuneAt = null;
      const stamp = onAir?.channel?.id && Number.isFinite(onAir.now)
        ? { channel: onAir.channel.id, now: onAir.now + observedDrift, id: onAir.playing?.id }
        : null;
      const prior = previous && stamp && previous.channel === stamp.channel ? previous : null;
      if (stamp && onAir.continuity && (onAir.state === "live" || onAir.state === "waiting")) {
        stamp.beforeBreak = beforeBreak(prior, stamp.now);
      }
      if (!onAir || onAir.state !== "live") {
        stopAll(nextLine.isDue(onAir));
        if (stamp && !onAir.playing && ["waiting", "off_schedule"].includes(onAir.state)) {
          // stopAll clears the active deck. Keep the idle poll so a cached
          // card cannot stand in for the first fresh response on tab return.
          observation = { ...stamp, idle: onAir };
          if (awaitingFirstSnapshot && observedDrift === 0
              && (!snapshotBeforeReturn || snapshotBeforeReturn.channel?.id === stamp.channel)) {
            awaitingFirstSnapshot = false;
            snapshotBeforeReturn = null;
            restoredItem = null;
            restoredVoice = null;
          }
        }
        return;
      }
      const seg = listening?.slot(onAir) || onAir.playing || null;
      spotify.observeExit(onAir.soloist_ended, seg ? `seg:${seg.id}` : `stage-sp:${onAir.stage?.id}`);
      const buffered = nextLine.follow(onAir, seg, lastSyncExtraDrift);
      const recovery = !onAir.continuity && seg?.kind === "voice" ? prior?.beforeBreak : null;
      const last = recovery && awaitingFirstSnapshot ? null : recovery || prior;
      const witnessed = Boolean(opts?.download || (last
        && (last.id === seg?.id ? last.witnessed : last.now <= seg?.started_at)));
      // Keep the first observed position through repeated polls, including
      // when a break interrupts decoding. A tab return is a new live join.
      if (stamp && !onAir.continuity && !awaitingFirstSnapshot && seg?.kind === "voice" && stamp.id === seg.id) {
        // A replacement recording in the same slot can have a different opening.
        stamp.url = seg.audio_url;
        const same = last?.id === seg.id && last.url === stamp.url;
        stamp.joined = same && Number.isFinite(last.joined) ? last.joined : seg.elapsed + observedDrift;
        stamp.recovered = same && Boolean(recovery || last.recovered);
      }
      observation = stamp && { ...stamp, witnessed };
      const stage = onAir.stage || null;
      const restoring = fresh && awaitingFirstSnapshot;
      const rejoinWidget = fresh && widgetHold.settleReturn(onAir, seg);
      // A click before the first fresh poll belongs to that exact pause.
      // PLAYING or another PAUSED replaces it before this handoff.
      if (restoring && youtube.takePressOnReturn()) {
        const id = seg ? seg.id : stage && `stage-yt:${stage.id}`;
        if (activeChannelId === previousChannel && id === activeSegId && !musicSilent()) youtube.startOver();
      }
      // A pause event may race the visibility change. Recheck on the first
      // response as well, without interrupting a deck that stayed healthy.
      // An extension after a scheduled stop needs a new buffer source at
      // the cut. Calling stop(later) cannot revive the previous source.
      const restartDirect = (directAudio !== directElement && directAudio.cutReached)
        || ((restoring || checkDirect) && (directStalled() || Boolean(directAudio?.error)));
      const restartProvider = (restoring || rejoinWidget) && !outputSilent()
        && ((resumeProvider && providerNeedsStart()) || providerStalled());
      if (restoring) {
        // A new line after the preceding live deck is a handoff, even if
        // its first snapshot is also the first poll after regaining focus.
        const previous = snapshotBeforeReturn?.playing;
        const handoff = !recovery && previous && previous.id === activeSegId && seg && seg.id !== previous.id;
        restoredVoice = handoff ? null : (seg || stage)?.id ?? null;
        resumeProvider = false;
        if (!restartDirect && directAudioPlaying && !directAnnounced && seg?.id === activeSegId
            && !catchUpMedia(directAudio, playbackClock(seg), directAudio.loop)) stopDirectAudio();
        if (vaultPlaying && stage?.id === activeStageVideo?.id
            && (vaultVideo.paused || vaultVideo.ended || !catchUpMedia(vaultVideo, playbackClock(stage)))) {
          stopVaultVideo();
        }
      }
      // A late-join rewind here would repeat words heard before the break,
      // including when the return poll is also the first one after focus.
      if (recovery?.played && recovery.id === seg.id) restoredVoice = seg.id;
      if (fresh && (awaitingFirstSnapshot || document.visibilityState === "hidden")) {
        // A plain embedded card has no live seek. Do not automatically start
        // it from zero partway through a restored programme.
        const item = seg || stage;
        // Autoplay can wait for Hear. Keep the join point through the
        // subsequent audio unlock, including a retry of this same poll.
        restoredItem = item?.id ?? null;
        awaitingFirstSnapshot = false;
        snapshotBeforeReturn = null;
      }
      if (reportPause) {
        const id = seg?.kind === "track" ? seg.id : !seg && stage && "stage-yt:" + stage.id;
        if (activeChannelId === reportPause.channel && id === reportPause.id) return requestGesture();
        reportPause = null;
      }
      const keepDevice = spotify.keepsDesktop();
      const force = !keepDevice && (restartDirect || restartProvider || Boolean(opts && opts.force)
        || videoViewChanged());
      // A single missed poll can coincide with a failed media request.
      // Retry that element alone, without disturbing a healthy overlay or song.
      const retryNetwork = fresh && opts?.retryNetwork;
      syncCue(onAir);
      const segHasVoice = Boolean(
        seg && (seg.kind === "voice" || seg.kind === "spot") && seg.audio_url
        && (voice.isPath(seg.audio_url) || MEDIA_PATH_RE.test(seg.audio_url))
      );
      const position = pausedInterval || intervalPosition();
      const announced = position && position.id === seg?.id && position.channel === activeChannelId ? position : null;
      const sameSong = seg?.id === activeSegId && activeChannelId === previousChannel;
      const retry = sameSong ? youtube.ownRetry() : announced?.videoRetry;
      if (!sameSong && retry) youtube.keepRetry(retry);
      if (!listening && !sameSong) standaloneFailures.clear();
      const paused = sameSong && (youtube.isPaused() || widgetHold.isHeld());
      const playing = youtube.isPlaying() || spotify.isPlaying() || apple.isPlaying() || embeds.isPlaying() || directAudioPlaying;
      const continuing = !restartDirect && directAnnounced && directAudioPlaying && !directAudio.paused && !directAudio.ended;
      const relay = onAir.continuity === true && seg && !Object.hasOwn(seg, "station_fallback");
      const relayFallback = relay && announced?.once && announced.withinSlot();
      const joining = sameSong && joinClock && stationSignal.isSounding()
        ? playbackClock(seg, lastSyncAt, lastSyncExtraDrift, joinClock) : null;
      // A manual player change can reuse this snapshot after the cut has cleared the tones.
      if (joining) lastSyncExtraDrift = joining.drift;
      const keepStation = joining || ((seg?.station_music_pending || seg?.station_fallback_pending || relayFallback)
        && (stationSignal.isSounding() || continuing));
      const effectiveSeg = apple.songs.withSong(seg);
      const route = listening?.choose(effectiveSeg, {
        channel: activeChannelId,
        videoVisible,
        cardVisible,
        deferredVideo: retry?.deferred,
        idleBackup: retry?.idleBackup,
        continuity: onAir.continuity === true,
        relayFallback,
        relaySignal: relay && joining !== null,
        drift: lastSyncExtraDrift,
        announced,
        playingRoute: sameSong && ((playing && !force) || keepStation) ? activeRoute : null,
        pausedRoute: paused ? activeRoute : null,
        heardRoute: sameSong && !force && spotify.hasSounded() ? activeRoute : null,
        apple: apple.isReady() && (!apple.isElsewhere() || listening?.preferred === "apple_music"),
        checkApple: apple.mayCheck(seg?.id),
        soloist: canUseDesktop(),
      });
      // A listener who chose one of these needs Apple Music only behind other windows.
      const covered = ["spotify", "youtube"].includes(listening?.preferred) && !cardVisible(listening.preferred);
      if (apple.isReady() && effectiveSeg?.kind === "track" && !apple.songs.hasSong(effectiveSeg)
          && (listening?.preferred === "apple_music"
            || ((apple.isPreferred() || covered) && !apple.isElsewhere()))) {
        apple.songs.find(seg).then(resolvedId => {
          if (!resolvedId || !tuned || activeSegId !== seg.id || !lastSyncOnAir || awaitingFirstSnapshot) return;
          // A card that sounds, or that shows by now, keeps the song.
          syncAgain({ force: !covered });
        }).catch(() => {});
      }
      // Keep the cursor until the provider reaches the live position. Only
      // the same approved file and notice can consume it after a failed start.
      if (announced) {
        announced.retryOnReturn = null;
        announced.startingApple = route?.provider === "apple_music" && route.connected && !apple.isPlaying() ? route.key : null;
      }
      const waitingForOrigin = relay && route?.waiting && announced?.once && announced.at > 0;
      pausedInterval = route?.checking || announced?.startingApple || waitingForOrigin ? announced : null;
      // Keep legacy tracks without a selector match, but never revive an
      // already failed original just because its substitute no longer fits.
      const tr = seg?.kind === "track" && !listening?.exhausted ? route?.track || seg.track : null;
      listening?.render(seg);
      const segHasYouTube = Boolean(tr && tr.video && VIDEO_RE.test(tr.video));
      const fallbackYt = listening ? null : fallbackVideo(tr);
      const spId = tr ? window.RadioSpotify.trackId(tr.spotify_id || tr.spotify_uri) : null;
      const apId = window.RadioAppleMusic.isSong(tr?.apple_song) ? tr.apple_song : null;
      const scUrl = tr ? window.RadioEmbeds.soundCloudPage(tr.soundcloud_url || tr.url) : null;
      const directUrl = tr && typeof tr.audio_url === "string" && (TRACK_PATH_RE.test(tr.audio_url) || MEDIA_PATH_RE.test(tr.audio_url)
          || (route?.substitute && INTERVAL_PATH_RE.test(tr.audio_url)))
        ? tr.audio_url
        : null;
      const useSpotifyFallbackYt = Boolean(spId && !canUseDesktop() && fallbackYt);
      const useAppleFallbackYt = Boolean(apId && fallbackYt
        && (!apple.isReady() || appleUnavailable(apId)));
      const segHasAudio = Boolean(
        segHasVoice || segHasYouTube || spId || apId || scUrl || directUrl || route?.signal || route?.checking || route?.waiting
      );
      const segHasEmbed = Boolean(segHasYouTube || spId || apId || scUrl);
      const stageAudioUrl = (!seg && stage && stage.audio_url && MEDIA_PATH_RE.test(stage.audio_url))
        ? stage.audio_url
        : null;
      const stageSpId = (!seg && !stageAudioUrl && stage)
        ? window.RadioSpotify.trackId(stage.spotify_uri)
        : null;
      const stageApId = (!seg && !stageAudioUrl && !stageSpId && window.RadioAppleMusic.isSong(stage?.apple_music))
        ? stage.apple_music
        : null;
      const stageStandaloneYt = (!seg && !stageAudioUrl && !stageSpId && !stageApId && stage && stage.show_video && stage.video && VIDEO_RE.test(stage.video))
        ? stage.video
        : null;
      const stageYtKey = (seg && !segHasAudio && stage && stage.show_video && stage.video && VIDEO_RE.test(stage.video))
        ? `${stage.id}:${stage.video}`
        : null;
      const muteVaultForAudio = Boolean(
        segHasAudio || stageAudioUrl || stageSpId || stageApId || stageStandaloneYt || stageYtKey
      );
      const keepEmbedForStageOrSeg = Boolean(
        segHasEmbed || stageSpId || stageApId || stageStandaloneYt || stageYtKey
      );

      if (stage && stage.visual_kind === "video" && stage.visual_url) {
        playVaultVideo(
          stage.id,
          stage.visual_url,
          playbackClock(stage),
          muteVaultForAudio,
          keepEmbedForStageOrSeg,
          force || (retryNetwork && Boolean(vaultVideo?.error)),
        );
      } else {
        stopVaultVideo();
      }

      if (!seg) {
        activeStageYtId = null;
        const previousDeck = activeDeckKey;
        activeDeckKey = null;
        activeFallbackMeta = null;
        if (stageAudioUrl) {
          const stKey = `stage-audio:${stage.id}`;
          if (!force && stKey === activeSegId) return;
          seq += 1;
          const mySeq = seq;
          activeSegId = stKey;
          activeKind = "stage_audio";
          activeSource = "vault";
          meter.start();
          const isTransition = hadLiveSegment;
          hadLiveSegment = true;
          playVoice(stageAudioUrl, playbackClock(stage), mySeq, isTransition).catch(() => {
            if (mySeq === seq) {
              activeSegId = null;
              activeKind = null;
              activeSource = null;
            }
          });
          return;
        }
        if (stageSpId) {
          const spKey = `stage-sp:${stage.id}`;
          activeDeckKey = `sp:${stageSpId}`;
          if (!force && spKey === activeSegId && previousChannel === activeChannelId && previousDeck === activeDeckKey) {
            if (fresh) spotify.observe(stage);
            return;
          }
          seq += 1;
          activeSegId = spKey;
          activeKind = "track";
          activeSource = "spotify";
          meter.start();
          playSpotify(stageSpId, playbackClock(stage), seq, spKey);
          return;
        }
        if (stageApId) {
          const apKey = `stage-am:${stage.id}`;
          if (!force && apKey === activeSegId) return;
          seq += 1;
          activeSegId = apKey;
          activeKind = "track";
          activeSource = "apple_music";
          meter.start();
          playAppleMusic(stageApId, playbackClock(stage), seq);
          return;
        }
        if (stageStandaloneYt) {
          const ytKey = `stage-yt:${stage.id}`;
          if (!force && ytKey === activeSegId) {
            youtube.observe(stage, restoring);
            return;
          }
          seq += 1;
          const mySeq = seq;
          activeSegId = ytKey;
          activeKind = "track";
          activeSource = "youtube";
          meter.start();
          playYouTube(stageStandaloneYt, playbackClock(stage), mySeq);
          return;
        }
        // A visual-only stage is still live. Retire pending audio callbacks
        // without stopping its video or discarding the current station.
        seq += 1;
        stopVoice();
        stopTrackDecks();
        activeSegId = null;
        activeKind = null;
        activeSource = null;
        return;
      }

      if (fresh && segHasVoice && sameSong && programmeDeck && seg.programme_music) {
        programmeDeck.update(programmeSlot(seg));
      }
      // Reconnects can arrive in the trailing silence after natural completion.
      if (segHasVoice && seg.id === activeSegId && activeChannelId === previous?.channel
          && (voiceSource || continuousVoice || completedVoiceSeq === seq)) return;
      // Preserve the cut across delayed polls and a new start for the same slot.
      const priorClock = announced?.once ? announced.clock()
        : sameSong && !restoring && Number.isFinite(seg.ends_at) && youtube.ownRetry()?.deferred ? youtube.clock() : null;
      const onceClock = joining || (priorClock ? playbackClock(seg, lastSyncAt, lastSyncExtraDrift, priorClock) : null);
      if (expiredTrack(seg, lastSyncExtraDrift) || (onceClock && onceClock.position() >= onceClock.end)) {
        // Keep the paused video in place when a late card expires.
        // A clock update for the same song must still respect the pause.
        if (paused && activeSource === "youtube" && youtube.video() && tr?.video === youtube.video()) {
          expiredSongCards.add(onAir);
          youtube.observe(seg, restoring);
          return;
        }
        // A forced resync may use a stale response while the next poll is pending.
        if (announced?.once && announced.at > 0) pausedInterval = announced;
        retireExpiredTrack(onAir);
        return;
      }

      const desiredDeckKey = segHasVoice ? `voice:${seg.audio_url}`
        : route?.signal ? `signal:${activeChannelId}`
        : directUrl ? `direct:${directUrl}`
        : segHasYouTube ? `yt:${tr.video}`
        : useSpotifyFallbackYt ? `yt-fb:${fallbackYt}`
        : spId ? `sp:${spId}`
        : useAppleFallbackYt ? `yt-fb:${fallbackYt}`
        : apId ? `am:${apId}`
        : scUrl ? `sc:${scUrl}`
        : stageYtKey ? `stage-yt:${stageYtKey}`
        : null;

      // MusicKit authorization can finish inside the first play request.
      // The next poll then has a connected route for the song already playing.
      const sameApplePlayer = route?.provider === "apple_music" && route.connected && apple.owns(seq);
      const retryDirect = retryNetwork && directAudioActive && Boolean(directAudio?.error);
      const retrySoloist = route?.retrySoloist && spotify.hasExited(`seg:${seg.id}`, spId);
      // A poll for the old cut can arrive after the audio stops but before
      // the timer. Only a longer slot needs a new source on this route.
      const waitingForCut = directAudio !== directElement && directAudio.cutReached
        && priorClock && onceClock && onceClock.deadline <= priorClock.deadline;
      if (!retrySoloist && !retryDirect && (!force || continuing || paused || keepStation || waitingForCut)
          && (!directAnnounced || directAnnounced.channel === activeChannelId)
          && sameSong && stageYtKey === activeStageYtId
          && desiredDeckKey === activeDeckKey && (activeRoute === (route?.key || null) || sameApplePlayer)) {
        activeRoute = route?.key || null;
        if (fresh && activeSource === "spotify") spotify.observe(seg);
        if (fresh && activeSource === "soundcloud") embeds.observe(seg);
        if (fresh && refreshInterval) refreshInterval(onceClock || playbackClock(seg));
        youtube.observe(stageYtKey ? stage : seg, restoring);
        return;
      }
      activeRoute = route?.key || null;
      const panelHandoff = seg.is_panel === true && ["voice", "track", "spot"].includes(activeKind)
        && activeSegId !== null && seg.id !== activeSegId;
      if (gestureSeq === seq && hearBtn) hearBtn.hidden = true;
      seq += 1;
      const mySeq = seq;
      activeSegId = seg.id;
      activeKind = seg.kind;
      if (songLag?.id !== seg.id) songLag = { id: seg.id, seconds: 0, opening: witnessed && !restoring };
      // Another player continues the song. It does not play the opening again.
      else if (playing || paused) songLag.opening = false;
      activeStageYtId = stageYtKey;
      activeDeckKey = desiredDeckKey;
      activeFallbackMeta = null;
      const clock = onceClock || playbackClock(programmeSlot(seg));
      meter.start();

      const clearOnError = () => {
        if (mySeq === seq) {
          activeSegId = null;
          activeKind = null;
          activeSource = null;
          activeDeckKey = null;
          activeFallbackMeta = null;
          activeStageYtId = null;
        }
      };

      const isTransition = hadLiveSegment;
      hadLiveSegment = true;
      if (segHasVoice) {
        activeSource = "voice";
        // Bind the original speaker before decoding. A later station poll
        // must never route a still-audible line through its successor's fader.
        const bus = seg.is_panel ? "panel" : seg.music_after != null ? "music"
          : (seg.kind === "spot" || seg.is_newsroom) ? "station" : "host";
        const musicIntro = seg.music_after == null ? null : {
          after: seg.music_after,
          joined: previous && stamp && previous.channel === stamp.channel && previous.id !== seg.id
            && Number.isFinite(seg.started_at) ? previous.now - seg.started_at : clock.position() - tuneWait,
        };
        const tunedBeforeOpening = seg.programme_music?.kind === "opening" && tuneWait > 0
          && seg.elapsed + lastSyncExtraDrift <= tuneWait;
        playVoice(seg.audio_url, clock, mySeq, isTransition, witnessed || tunedBeforeOpening, opts?.download, buffered, {
          panelHandoff, musicIntro, bus, national: window.RadioWeather?.nationalFor(seg),
          instrumental: seg.kind === "spot" && seg.programme_music,
        }).catch(err => {
          if (mySeq !== seq || finishHandoff(continuousVoice)) return;
          clearOnError();
          // A successful origin read retires the emergency notice for all
          // listeners. Ask for the new programme once, never replay the 404.
          if (err?.status === 404 && onAir.continuity && seg.kind === "spot" && missingRelay !== seg.id
              && tuned && !awaitingFirstSnapshot) {
            missingRelay = seg.id;
            onProviderRetryCb?.();
          }
        });
        // The last song's service is the best guess for the next one's.
        if (songOnYouTube) youtube.prepare();
      } else if (route?.checkApple) {
        // An existing MusicKit grant may need restoring on a fresh page.
        // Configuration checks consent but never requests it.
        activeSource = null;
        stopVoice();
        stopTrackDecks();
        const resume = () => {
          if (seq === mySeq && tuned && activeSegId === seg.id) window.RadioPlayer.reselect();
        };
        apple.check(seg.id).then(resume, resume);
      } else if (route?.signal) {
        activeSource = "station";
        playStationSignal(clock, mySeq, route.once);
      } else if (directUrl) {
        activeSource = route?.substitute ? "station" : tr.source || "local";
        playDirectAudio(directUrl, clock, mySeq, route);
      } else if (segHasYouTube) {
        activeSource = "youtube";
        youtube.settleDeferred(activeRoute);
        if (route?.fallbackVideo) activeFallbackMeta = { segId: seg.id, videoId: tr.video, appleSong: route.appleSong };
        playYouTube(tr.video, clock, mySeq);
        if (route?.appleSong) askAppleDuringVideo(mySeq);
      } else if (useSpotifyFallbackYt || useAppleFallbackYt) {
        activeSource = "youtube";
        const appleSong = useAppleFallbackYt && !useSpotifyFallbackYt ? apId : null;
        activeFallbackMeta = { segId: seg.id, videoId: fallbackYt, appleSong };
        playYouTube(fallbackYt, clock, mySeq, () => useOriginalTrack(mySeq));
        if (appleSong) askAppleDuringVideo(mySeq);
      } else if (spId) {
        activeSource = "spotify";
        playSpotify(spId, clock, mySeq, `seg:${seg.id}`, route?.primary !== false, retrySoloist);
      } else if (apId) {
        activeSource = "apple_music";
        const appleSeconds = tr?.source === "apple_music" && Number.isFinite(tr.seconds) ? tr.seconds : null;
        playAppleMusic(apId, clock, mySeq, appleSeconds);
      } else if (scUrl) {
        activeSource = "soundcloud";
        playSoundCloud(scUrl, clock, mySeq);
      } else if (stageYtKey && stage && stage.video) {
        activeKind = "track";
        activeSource = "youtube";
        playYouTube(stage.video, playbackClock(stage), mySeq);
      } else {
        activeSource = null;
        stopVoice();
        stopTrackDecks();
      }
      if (seg.kind === "track") songOnYouTube = activeSource === "youtube";
  }
})();
