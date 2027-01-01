// Drive the public receiver against deferred browser events, without real playback.

const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

// In the order of the page.
const scripts = [
  "listening", "mixer", "provider_apis", "voice_files", "station_audio", "level_meter", "embeds", "spotify",
  "apple_music", "apple_player", "youtube_frame", "youtube_player", "mini", "player",
].map(name =>
  new vm.Script(fs.readFileSync(require.resolve(`../../radio/site/${name}.js`), "utf8")));

const SPOTIFY = "https://open.spotify.com";

const flush = () => new Promise(resolve => setImmediate(resolve));

function media() {
  return {
    HAVE_FUTURE_DATA: 3, readyState: 1, duration: 180, currentTime: 0, plays: [],
    play() { this.plays.push(this.currentTime); return Promise.resolve(); },
    pause() {}, load() { this.currentTime = 0; }, removeAttribute() {},
    addEventListener(event, fn) { this[event] = fn; },
    removeEventListener(event) { delete this[event]; },
  };
}

function mount() {
  return {
    children: [], hidden: true,
    set textContent(value) { if (!value) this.children = []; },
    appendChild(child) {
      this.children.push(child);
      child.appendedTo?.(this);
    },
  };
}

// Frames and the messages that they exchange with the page. `card` plays
// inside each Spotify card that the page controls.
function frames(card) {
  const heard = new Set();
  const say = event => [...heard].forEach(listener => listener(event));
  function create() {
    let parent, player;
    const frame = mount();
    const commands = {
      seek: ({ timestamp }) => player.seek?.(timestamp),
      play: () => player.play(),
      pause: () => player.pause(),
    };
    return Object.assign(frame, {
      contentWindow: {
        postMessage(message, origin) {
          assert.equal(origin, SPOTIFY);
          if (player) commands[message.command]?.(message);
        },
      },
      appendedTo(element) {
        parent = element;
        const [, id] = this.src?.match(/\/embed\/track\/(\w+)\?utm_source=iframe-api$/) || [];
        if (!id || !card) return;
        card.createController(mount(), { uri: "spotify:track:" + id }, controller => {
          player = controller;
          for (const type of ["playback_started", "playback_update", "ready"]) {
            controller.addListener?.(type, event =>
              say({ source: frame.contentWindow, origin: SPOTIFY, data: { type, payload: event?.data } }));
          }
        });
      },
      remove() {
        parent.children = parent.children.filter(child => child !== frame);
        player?.destroy?.();
      },
    });
  }
  return { heard, say, create };
}

function receiver({ SpotifyCard, ...overrides } = {}, options = {}) {
  const { onDecode = () => {} } = options;
  const { heard, say, create } = frames(SpotifyCard);
  let now = 0;
  let context;
  const audio = media();
  const video = media();
  const embed = mount();
  let sample = 0;
  let frame;
  let lit = 0;
  const led = {
    clearRect() { lit = 0; },
    fillRect() { if (this.fillStyle !== "#1c212c") lit += 1; },
  };
  const elements = {
    "vu-meter": { getContext: () => led, width: 240, height: 20 },
    "vu-db": {}, "vu-mode": {},
    hear: mount(), "direct-audio": audio, "vault-video": video, "embed-stage": embed,
    "spotify-sync-btn": mount(), "spotify-stage": mount(), "spotify-player": mount(), "yt-player": mount(),
    ...options.display,
  };
  const decodes = [];
  const starts = [];
  const signals = [];
  const browser = {
    document: {
      getElementById: id => elements[id] || null, createElement: tag => tag === "iframe" ? create() : mount(),
      wasDiscarded: options.discarded, visibilityState: options.visibility,
      ...options.document,
    },
    performance: { now: () => now * 1000 },
    AbortController, URL, clearTimeout,
    // A song still loading when its test ends must not hold the run open until
    // the player gives up on it.
    setTimeout: (fn, ms) => setTimeout(fn, ms).unref(),
    setInterval() { return 0; }, clearInterval() {},
    requestAnimationFrame(fn) { frame = fn; return 1; }, addEventListener() {},
    fetch: async () => ({ ok: true, arrayBuffer: async () => new ArrayBuffer(1) }),
    AudioContext: class {
      constructor() { context = this; }
      state = "running";
      currentTime = now;
      createGain() {
        return {
          gain: {
            events: [], cancelScheduledValues() { this.events = []; },
            setValueAtTime(v, t) { this.value = v; this.events.push([v, t]); },
            setTargetAtTime(v) { this.value = v; },
            linearRampToValueAtTime(v, t) { this.events.push([v, t]); },
          },
          connect(node) { this.to = node; },
        };
      }
      createAnalyser() { return { connect() {}, getFloatTimeDomainData(data) { data.fill(sample); } }; }
      createMediaElementSource() { return { connect(node) { audio.to = node; }, disconnect() { audio.to = null; } }; }
      decodeAudioData(buf, resolve) { decodes.push(resolve); onDecode(buf); }
      createOscillator() {
        return {
          frequency: {}, connect(node) { this.to = node; },
          start(at) { this.at = at; signals.push(this); },
          stop(at) { this.until = at; }, disconnect() { this.disconnected = true; },
        };
      }
      createBufferSource() {
        const rates = [];
        return {
          playbackRate: { setValueAtTime(rate, at) { rates.push([rate, at]); } },
          start(at, offset) { starts.push({ offset, rates, source: this }); this.at = at; },
          stop(at) { this.until = at; this.stopped = at == null; }, connect(node) { this.to = node; }, disconnect() { this.disconnected = true; },
        };
      }
    },
  };
  Object.assign(browser, overrides);
  const { addEventListener, removeEventListener } = browser;
  browser.addEventListener = (name, listener, ...rest) =>
    name === "message" ? heard.add(listener) : addEventListener(name, listener, ...rest);
  browser.removeEventListener = (name, listener, ...rest) =>
    name === "message" ? heard.delete(listener) : removeEventListener?.(name, listener, ...rest);
  browser.window = browser;
  for (const script of scripts) script.runInNewContext(browser);
  const radio = browser.RadioPlayer;
  if (options.tune !== false) radio.toggleTune();
  function readMeter(value) {
    sample = value;
    frame();
    return { value: elements["vu-db"].textContent, mode: elements["vu-mode"].textContent, lit };
  }
  return { browser, radio, context, signals, mixer: browser.RadioMixer, elements, listening: browser.RadioListening, audio, video, embed, decodes, starts, readMeter, spotifyFrame: elements["spotify-player"], heard, say,
    signal() { frame(); return elements["vu-mode"].textContent; },
    advance(seconds) {
      now += seconds;
      if (context?.state === "running") context.currentTime += seconds;
    } };
}

function speech(duration) {
  const samples = new Float32Array(duration * 1000).fill(0.2, 1000, duration * 1000 - 900);
  return { duration, sampleRate: 1000, getChannelData: () => samples };
}

const voice = (duration, elapsed) => ({
  id: "intro", kind: "voice", duration, elapsed, audio_url: "/voice/voice_sample01.mp3",
});

const song = elapsed => ({
  id: "song", kind: "track", elapsed, track: { audio_url: "/track/local:sample01" },
});

const stage = elapsed => ({
  id: "screen", elapsed, visual_kind: "video", visual_url: "/media/" + "a".repeat(64),
});

function conversation(overlap = true) {
  const playing = voice(16, 0);
  if (overlap) playing.backchannel = {
    speaker: "Guest", text: "아하.", at_ms: 2800, duration: 0.6, audio_url: "/voice/guest_back01.mp3",
  };
  return { state: "live", channel: { id: "main" }, playing };
}

const station = (now, part, finished = null, ch = "main") => ({
  state: part ? "live" : "waiting", channel: { id: ch }, now,
  playing: part ? { ...part, started_at: now - part.elapsed } : null,
  finished_voice_ids: Array.isArray(finished) ? finished : (finished ? [finished] : []),
});

const programme = (elapsed, end = 52, kind = "signal") => ({
  ...voice(end, elapsed), kind: "spot", id: "music", ends_at: 10 + end,
  remaining: end - elapsed, audio_url: "/voice/theme-123456789.mp3",
  programme_music: kind === "signal" ? { kind, beat_seconds: .75 } : { kind, talk_at: 3.5 },
});

const bridge = (now, id = "relay", ch = "main") => ({
  ...station(now, { ...voice(10, 0), kind: "spot", id, audio_url: "/voice/station_relay01.mp3" }, null, ch),
  continuity: true,
});

const track = (id, details) => ({
  state: "live", playing: { id, kind: "track", elapsed: 2, duration: 120, track: details },
});

const declaredVideo = video => [{ source: "youtube", id: video, video }];

const spotify = id => track(id, { spotify_id: id.repeat(22) });

const apple = id => track(id, { apple_song: id });

function videoReceiver(options = {}) {
  const loads = [], seeks = [], stops = [], created = [], destroyed = [], volumes = [];
  let at = 0, loaded = 0, events, reportedVideo, state = -1;
  function signal(data) {
    state = data;
    events.onStateChange({ data });
  }
  const receiverState = receiver({
    ...options.timers,
    location: { origin: "http://localhost" },
    YT: {
      PlayerState: { UNSTARTED: -1, PLAYING: 1, PAUSED: 2, BUFFERING: 3, ENDED: 0 },
      Player: class {
        constructor(el, opts) {
          events = opts.events;
          this.events = events;
          created.push(events);
          if (!options.delayReady) queueMicrotask(events.onReady);
        }
        destroy() { destroyed.push(this.events); }
        isMuted() { return this.muted === true; }
        mute() { this.muted = true; }
        unMute() { this.muted = false; }
        setVolume(level) { volumes.push(level); }
        loadVideoById({ startSeconds }) { loads.push(startSeconds); }
        stopVideo() { stops.push(at); }
        getCurrentTime() { return at; }
        getVideoLoadedFraction() { return loaded; }
        getPlayerState() { return state; }
        getVideoData() { return { video_id: reportedVideo }; }
        seekTo(seconds, ahead) {
          seeks.push([seconds, ahead]);
          // Some players post a second state change after accepting a seek.
          for (const data of options.seekEvents || [1]) signal(data);
        }
      },
    },
  }, options);
  return {
    ...receiverState, loads, seeks, stops, created, destroyed, volumes,
    ready() { events.onReady(); },
    playing(seconds) { at = seconds; signal(1); },
    buffer() { signal(3); },
    loaded(fraction) { loaded = fraction; },
    unstarted() { signal(-1); },
    cued() { signal(5); },
    reportVideo(id) { reportedVideo = id; },
    pause() { signal(2); },
    ended() { signal(0); },
    blocked() { events.onAutoplayBlocked(); },
    position(seconds) { at = seconds; },
    failed(data = 5) { events.onError({ data }); },
    get events() { return events; },
  };
}

function viewReceiver(t, opts = {}) {
  let top = 0;
  let width = 360;
  const handlers = new Set();
  const stage = { ...mount(), getBoundingClientRect: () => ({
    width, height: 200, left: 10, right: 10 + width, top, bottom: top + 200,
  }) };
  const r = videoReceiver({
    display: { "yt-stage": stage, "listening-status": {}, "np-title": {}, "np-kind": {}, "np-text": {} },
    document: {
      addEventListener(name, fn) { if (name === "visibilitychange") handlers.add(fn); },
      removeEventListener(name, fn) { if (name === "visibilitychange") handlers.delete(fn); },
    },
    visibility: "visible", ...opts,
    timers: { innerWidth: 390, innerHeight: 700, ...opts.timers },
  });
  t.after(() => r.radio.stop());
  return { ...r, move(y) { top = y; }, resize(w) { width = w; }, hide() {
    r.browser.document.visibilityState = "hidden";
    for (const fn of [...handlers]) fn();
  }, show() {
    r.browser.document.visibilityState = "visible";
    for (const fn of [...handlers]) fn();
    r.radio.onVisible();
  } };
}

const onScreenSong = () => ({ source: "youtube", video: "X".repeat(11), title: "Wake Up" });

// The station's own clock: a twelve-second introduction, then a song.
const songSlot = { id: "opening-song", kind: "track", started_at: 112, ends_at: 292, duration: 180 };

const introducedAt = now => ({
  state: "live", channel: { id: "main" }, now, up_next: [{ id: songSlot.id, kind: "track" }],
  playing: { ...voice(12, now - 100), started_at: 100, ends_at: 112, remaining: 112 - now },
});

const songAt = now => ({
  state: "live", channel: { id: "main" }, now, up_next: [],
  playing: { ...songSlot, elapsed: now - 112, remaining: 292 - now, track: onScreenSong() },
});

const nextLine = (now, duration, startedAt = now) => ({
  state: "live", channel: { id: "main" }, now, up_next: [],
  playing: { ...voice(duration, now - startedAt), id: "next-line", started_at: startedAt,
    ends_at: startedAt + duration, remaining: startedAt + duration - now },
});

function timedVideoView(t) {
  const timers = new Map();
  const r = viewReceiver(t, { timers: {
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  } });
  // Snapshot callbacks too, so tests can fire a late callback after cancellation.
  function until(ms) {
    const due = [...timers].filter(([, delay]) => delay <= ms);
    return async () => {
      r.advance(ms / 1000);
      for (const [fn] of due) {
        timers.delete(fn);
        fn();
      }
      await flush();
    };
  }
  return { ...r, until };
}

const soundCloud = name => track(name, { soundcloud_url: "https://soundcloud.com/band/" + name });

function tabSession(saved, options = {}) {
  const listeners = {};
  const history = {
    state: saved, replaceState(next) { this.state = next; },
  };
  const args = {
    history,
    sessionStorage: options.sessionStorage,
    performance: { now: () => 0, getEntriesByType: () => [{ type: options.type || "navigate" }] },
    addEventListener(name, fn) { listeners[name] = fn; },
  };
  return { ...receiver(args, { tune: false, discarded: options.discarded }), history, listeners };
}

const original = {
  title: "바람의 결", audio_url: "/interval/" + "a".repeat(64) + ".mp3", seconds: 180,
};

const withOriginal = snap => ({
  ...snap, playing: { ...snap.playing, station_music: original, remaining: 118 },
});

function checkingSong(remaining, extra) {
  const state = announcedSong(remaining, { ...extra, station_music_pending: true });
  delete state.playing.announced_interval;
  return state;
}

function announcedSong(remaining, extra = {}) {
  const song = apple("111");
  return { ...song, playing: { ...song.playing, elapsed: 120 - remaining, remaining,
    announced_interval: { ...original, manual_only: false, music_after: 6 }, ...extra } };
}

function timedReceiver(options = {}) {
  const timers = new Map();
  return {
    ...receiver({
      ...options,
      setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
      clearTimeout(fn) { timers.delete(fn); },
    }),
    timers,
    fire(ms) {
      const timer = [...timers.keys()].find(fn => timers.get(fn) === ms);
      assert.ok(timer, "expected timer at " + ms);
      timers.delete(timer);
      timer();
    },
  };
}

function ordinary(remaining = 90, extra = {}) {
  const item = announcedSong(remaining, extra);
  item.playing.station_fallback = item.playing.announced_interval;
  delete item.playing.announced_interval;
  return item;
}

function withPromos(remaining = 78, extra = {}) {
  const station_promos = [["b", 24], ["c", 23], ["d", 24], ["e", 23]].map(([tag, seconds]) => ({
    title: "Listening " + tag, seconds, audio_url: "/interval/" + tag.repeat(64) + ".mp3",
  }));
  const data = ordinary(remaining);
  data.channel = { id: "main" };
  Object.assign(data.playing, { station_promos, ...extra });
  return data;
}

function relaySong(remaining, extra) {
  const snapshot = ordinary(remaining, extra);
  // The public receiver remembers the song and its clock, never a fallback offer.
  delete snapshot.playing.station_fallback;
  return { ...snapshot, continuity: true };
}

// Spotify's card in the page. `report` is what the latest card says it plays.
function spotifyCards() {
  let tell;
  const opened = [], played = [], seeks = [];
  return {
    opened, played, seeks,
    card: {
      createController(_mount, { uri }, done) {
        opened.push(uri);
        done({
          play() { played.push(uri); }, pause() {}, seek(at) { seeks.push(at); },
          addListener(event, fn) {
            if (event === "ready") fn();
            if (event === "playback_update") {
              tell = state => fn({ data: { playingURI: uri, isPaused: false, duration: 180000, ...state } });
            }
          },
        });
      },
    },
    report: state => tell(state),
  };
}

module.exports = {
  flush, media, mount, receiver, speech, voice, song, stage, conversation, station, programme, bridge, track,
  declaredVideo, spotify, apple, videoReceiver, viewReceiver, onScreenSong, introducedAt, songAt, nextLine,
  timedVideoView, soundCloud, tabSession, original, withOriginal, checkingSong, announcedSong, timedReceiver,
  ordinary, withPromos, relaySong, spotifyCards,
};
