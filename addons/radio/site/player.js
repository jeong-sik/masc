/* Multi-channel, multi-source audio/video engine:
 * Web Audio AnalyserNode VU meter + Direct local/vault audio + YouTube + Spotify
 * Embed/IFrame API + Apple MusicKit JS v3 / Embed + SoundCloud Widget + Vault Video.
 */
(function () {
  "use strict";

  const VIDEO_RE = /^[A-Za-z0-9_-]{11}$/;
  const SPOTIFY_ID_RE = /^[A-Za-z0-9]{22}$/;
  const APPLE_SONG_RE = /^[1-9][0-9]{0,19}$/;
  const VOICE_PATH_RE = /^\/voice\/[A-Za-z0-9_-]{8,80}\.mp3$/;
  const MEDIA_PATH_RE = /^\/media\/[0-9a-f]{64}$/;
  const TRACK_PATH_RE = /^\/track\/local:[A-Za-z0-9_-]{8,80}$/;
  const INTERVAL_PATH_RE = /^\/interval\/[0-9a-f]{64}\.mp3$/;
  const listening = window.RadioListening;
  let activeRoute = null;
  let intervalTimer = null;
  let refreshInterval = null;
  let signalTones = [];
  let joinClock = null;
  let pausedInterval = null;
  let directStartup = null;
  let gestureSeq = null;
  const LED_COUNT = 24;
  const VOICE_FETCH_TIMEOUT_MS = 12000;
  const VOICE_CACHE_MAX = 4;
  const PROVIDER_READY_MS = 8000;
  const UNSTARTED_VIDEO_MS = 3000;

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
  let nextVoice = null;
  let voiceSpeechEndsAt = null;
  let voiceChannelId = null;
  let pendingAfterVoice = null;
  let voiceTailTimer = null;
  const voiceBufferCache = Object.create(null);
  const voiceCacheOrder = [];
  // The standalone player has no RadioListening selector. Give it the
  // same per-segment lifetime for failed alternatives.
  const standaloneFailures = new Set();

  let lastSyncOnAir = null;
  let missingRelay = null;
  let lastSyncAt = 0;
  let lastSyncExtraDrift = 0;
  let songCut = null;
  const expiredSongCards = new WeakSet();

  let ytApiPromise = null;
  let ytInitPromise = null;
  let cancelYouTubeInit = null;
  let ytPlayer = null;
  let ytLoadSeq = null;
  let ytLoadKey = null;
  let ytPlaying = false;
  let ytWaitingForView = false;
  let lastVideoVisible = null;
  let ytVideoId = null;
  let ytClock = null;
  let ytJoining = false;
  let ytLastSeek = null;
  let ytBufferWatch = null;
  let ytBufferPause = null;
  let ytPlayedSeq = null;
  let ytReturnSeq = null;
  let ytBufferedSeq = null;
  let ytRetry = null;

  let spApiPromise = null;
  const spotifyPolicyError = new Error("Spotify controller blocked by policy");
  let spApiFailure = null;
  let spPlaying = false;
  let spManual = false;
  let spotifyRequest = null;
  let spSoloist = null;
  let endedSoloistId = null;
  // The card can be unmounted on mute or cache entry. Keep the last
  // confirmed exit across those changes for this document's lifetime.
  let endedSoloist = null;
  let spCommands = Promise.resolve();
  const soloistUnknown = Symbol("Soloist response lost");

  let mkApiPromise = null;
  let mkInitPromise = null;
  let mkInstance = null;
  let mkListenerBound = null;
  let appleCheckedFor = null;
  let mkPlaying = false;
  let mkQueueChange = null;
  let mkOwner = null;
  let mkNaturalEndSeq = null;
  let mkFailedSeq = null;
  const BROWSER_APPLE_CACHE_MAX = 64;
  const browserAppleCache = new Map();
  const browserAppleResolved = new Map();
  const browserAppleSeconds = new Map();
  const browserAppleInflight = new Map();
  const CROSS_SERVICE_MAX_DELTA_SECONDS = 5;
  const YOUTUBE_CATALOG_MAX_DELTA_SECONDS = 15;
  const ISRC_MAX_DELTA_SECONDS = 15;
  const YOUTUBE_EXTENDED_TAIL_MAX_DELTA_SECONDS = 45;
  const EDITION_PATTERNS = [
    /(?:\blive\b|\bunplugged\b|라이브)/i,
    /(?:\bcover\b|커버)/i,
    /(?:\bkaraoke\b|\bmr\s*(?:[\)\]\}/\-–—,]|\b(?:ver|version|track|only|inst|instrumental)\b|제거|버전|반주|포함|$)|노래방)/i,
    /(?:\bremix\b|리믹스)/i,
    /(?:\bacoustic\b|어쿠스틱)/i,
    /(?:\binstrumental\b|\binst\.?\b|반주)/i,
    /(?:\bsped\s+up\b|\bnightcore\b|\bslowed\b)/i,
  ];
  const UNPLUGGED_RE = /\bunplugged\b/i;
  const DERIVATIVE_ONLY_RE = /(?:\bcover\b|커버|\bkaraoke\b|\bmr\s*(?:[\)\]\}/\-–—,]|\b(?:ver|version|track|only|inst|instrumental)\b|제거|버전|반주|포함|$)|노래방|\bsped\s+up\b|\bnightcore\b|\bslowed\b)/i;
  const NOISE_BRACKET_RE = /[\(\[\{]\s*(?:official(?:\s+(?:music\s+)?video|\s+audio|\s+lyric(?:\s+video)?|\s+visualizer|\s+m\/?v)?|m\/?v|audio|lyrics?|lyric\s+video|visualizer|hd|hq|4k|(?:feat|ft)\.?\s+[^\)\]\}]+|(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?|(?:theme\s+)?from\s+[^\)\]\}]+|original(?:\s+12["”']?|\s+album|\s+single)?\s+(?:mix|version)|(?:album|single|radio)\s+version(?:\s*\/\s*(?:mono|stereo))?|mtv\s+unplugged(?:\s+in\s+[^\)\]\}]*)?|mixed)\s*[\)\]\}]/gi;
  const ARTIST_BRACKET_PAIRS = { "(": ")", "[": "]", "{": "}" };
  const ARTIST_SINGLE_NOISE_WORDS = new Set(["official", "oficial", "vevo"]);
  const ARTIST_OFFICIAL_SUFFIX_WORDS = new Set(["channel", "music", "youtube"]);
  const CJK_HANGUL_RE = /[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uac00-\ud7af]/;
  const FEAT_PREFIX_RE = /^(?:feat|ft)\.?\s/i;
  const FEAT_ARTIST_RE = /\b(?:feat|ft)\.?\s+([^\)\]\}\(\[\{]+)/i;
  const NON_NOISE_STANDALONE_TITLE_RE = /^(?:(?:theme\s+)?from|(?:feat|ft)\.?)\s+/i;
  const OUTER_QUOTE_PAIRS = [['"', '"'], ["\u201c", "\u201d"], ["'", "'"], ["\u300c", "\u300d"], ["\u300e", "\u300f"]];
  const DASH_QUALIFIER_RE = /(^|\S)\s+[-–—]\s+(?:(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?|(?:theme\s+)?from\s+.+|original(?:\s+12["”']?|\s+album|\s+single)?\s+(?:mix|version)|(?:album|single|radio)\s+version(?:\s*\/\s*(?:mono|stereo))?|mtv\s+unplugged(?:\s+in\s+.+)?)$/i;
  const LIVE_DASH_TAIL_RE = /(^|\S)\s+[-–—]\s+(?:live(?:\s+acoustic)?|acoustic|unplugged|mtv\s+unplugged)(?:\s+(?:at|in)\s+.+)?$/i;
  const FEAT_TAIL_RE = /(^|\S)\s+(?:feat|ft)\.?\s+.+$/i;
  const ARTIST_SEP_RE = /(?:[,&/]|\b(?:feat|ft)\b\.?)/i;
  const NON_WORD_RE = /[^\p{L}\p{N}\s]+/gu;

  let scApiPromise = null;
  let scWidget = null;
  let scClock = null;
  let scPlaying = false;
  // Only a controller that actually played this selection can hold it.
  // Neither a cold widget nor a pending desktop sync owns a pause.
  let heldWidget = null;
  let reportPause = null;
  let awaitingWidgetPause = false;

  function holdWidget(owner, buffering = false) {
    // A hidden tab can deliver its first pause after it becomes visible.
    // A later play or buffer followed by a pause is a new listener choice.
    heldWidget = { owner, buffering, awaitingOffer: awaitingWidgetPause };
    awaitingWidgetPause = false;
  }

  let meterRaf = null;
  let lastMeterFrame = -Infinity;
  let peakLevel = 0;
  let smoothedLevel = 0;

  const canvas = document.getElementById("vu-meter");
  const vuModeEl = document.getElementById("vu-mode");
  const vuDbEl = document.getElementById("vu-db");
  const booth = document.getElementById("video-booth");
  const boothSlot = document.getElementById("video-booth-slot") || booth?.parentElement || null;
  const template = booth?.querySelector?.("template");
  if (template && !booth.shadowRoot) booth.attachShadow({ mode: "open" }).append(template.content);
  const dockBar = (booth?.shadowRoot || document).getElementById("dock-bar");
  const ytStage = (booth?.shadowRoot || document).getElementById("yt-stage");
  const ytMount = () => stageDoc().getElementById?.("yt-mount")
    || booth?.querySelector?.("#yt-mount")
    || (!booth && ytStage ? ytStage : null);
  let pipWindow = null;
  let pipBadgeEl = null;
  let pipTitleEl = null;
  let pipStatusEl = null;
  let pipVuCanvas = null;
  let pipTuneBtn = null;
  let pipMuteBtn = null;
  let pipUiTimer = null;
  let sysPipCanvas = null;
  let sysPipVideo = null;
  let sysPipStream = null;
  let sysPipTimer = null;
  let sysPipActive = false;
  let sysPipListenersBound = false;
  let isPopupMini = false;
  let dockDismissedFor = null;
  let slotVisibleRatio = 1;
  const spotifyStage = document.getElementById("spotify-stage");
  const spotifySync = document.getElementById("spotify-sync-btn");
  const embedStage = document.getElementById("embed-stage");
  const directElement = document.getElementById("direct-audio");
  let directAudio = directElement;
  const vaultVideo = document.getElementById("vault-video");
  const hearBtn = document.getElementById("hear");

  function safeSoundCloudUrl(raw) {
    if (typeof raw !== "string") return null;
    try {
      const u = new URL(raw);
      const host = u.hostname.toLowerCase();
      if (u.protocol !== "https:" || (host !== "soundcloud.com" && host !== "www.soundcloud.com")) return null;
      const parts = u.pathname.split("/").filter(Boolean);
      if (parts.length !== 2) return null;
      return `https://soundcloud.com/${parts[0]}/${parts[1]}`;
    } catch (_) {
      return null;
    }
  }

  function extractSpotifyId(raw) {
    if (typeof raw !== "string") return null;
    const s = raw.trim();
    if (SPOTIFY_ID_RE.test(s)) return s;
    if (s.startsWith("spotify:track:")) {
      const id = s.slice("spotify:track:".length);
      return SPOTIFY_ID_RE.test(id) ? id : null;
    }
    return null;
  }

  function getCachedVoiceBuffer(url) {
    return Object.prototype.hasOwnProperty.call(voiceBufferCache, url)
      ? voiceBufferCache[url]
      : null;
  }

  function setCachedVoiceBuffer(url, decoded) {
    if (!url || !decoded) return;
    if (!Object.prototype.hasOwnProperty.call(voiceBufferCache, url)) {
      voiceCacheOrder.push(url);
      while (voiceCacheOrder.length > VOICE_CACHE_MAX) {
        const oldest = voiceCacheOrder.shift();
        if (oldest) delete voiceBufferCache[oldest];
      }
    }
    voiceBufferCache[url] = decoded;
  }

  function clearPendingAfterVoice() {
    if (voiceTailTimer) {
      window.clearTimeout(voiceTailTimer);
      voiceTailTimer = null;
    }
    pendingAfterVoice = null;
  }

  function isAppleMusicReady() {
    return Boolean(capabilities.apple_music && mkInstance && mkInstance.isAuthorized);
  }

  function syncAppleButton() {
    const btn = document.getElementById("apple-connect-btn");
    if (!btn) return;
    btn.hidden = !capabilities.apple_music;
    const ready = isAppleMusicReady();
    const isKo = listening?.isKorean
      || /^ko([_-]|$)/i.test(document.documentElement?.lang || window.navigator?.language || "");
    btn.setAttribute("aria-pressed", String(ready));
    btn.textContent = ready
      ? (isKo ? "Apple Music 연결됨" : "Apple Music Connected")
      : (isKo ? "Apple Music 연결" : "Connect Apple Music");
  }

  function setBounded(map, key, value) {
    if (map.has(key)) map.delete(key);
    map.set(key, value);
    while (map.size > BROWSER_APPLE_CACHE_MAX) {
      const oldest = map.keys().next().value;
      map.delete(oldest);
    }
  }

  function normKey(text) {
    if (typeof text !== "string") return "";
    return text.normalize("NFKC").toLowerCase().replace(NON_WORD_RE, " ").replace(/\s+/g, " ").trim();
  }

  function stripTitleNoise(text) {
    if (typeof text !== "string") return "";
    return normKey(
      text
        .replace(NOISE_BRACKET_RE, " ")
        .replace(DASH_QUALIFIER_RE, "$1")
        .replace(FEAT_TAIL_RE, "$1")
    );
  }

  function editionMarkerSet(text) {
    const out = new Set();
    if (typeof text !== "string" || !text) return out;
    EDITION_PATTERNS.forEach((re, i) => { if (re.test(text)) out.add(i); });
    return out;
  }

  function editionsCompatible(refText, candText) {
    const mr = editionMarkerSet(refText);
    const mc = editionMarkerSet(candText);
    if (mr.size === mc.size && [...mr].every(x => mc.has(x))) return true;
    if (UNPLUGGED_RE.test(refText || "") || UNPLUGGED_RE.test(candText || "")) {
      const ok = s => (s.size === 1 && s.has(0)) || (s.size === 2 && s.has(0) && s.has(4));
      return ok(mr) && ok(mc);
    }
    return false;
  }

  function findTrailingBracketStart(text) {
    let end = text.length;
    while (end > 0 && /\s/.test(text[end - 1])) end -= 1;
    if (end === 0 || !")]}".includes(text[end - 1])) return -1;
    for (let i = end - 2; i >= 0; i -= 1) {
      const ch = text[i];
      if (")]}".includes(ch)) return -1;
      if ("([{".includes(ch)) return i;
    }
    return -1;
  }

  function stripTrailingBracket(text) {
    const start = findTrailingBracketStart(text);
    return start >= 0 ? text.slice(0, start).trim() : text.trim();
  }

  function splitArtistTokens(text) {
    const out = [];
    for (const chunk of String(text || "").split(ARTIST_SEP_RE)) {
      const words = chunk.trim().split(/\s+/).filter(Boolean);
      if (!words.length) continue;
      let buf = [];
      for (let i = 0; i < words.length; i += 1) {
        if (buf.length && i + 1 < words.length && words[i].toLowerCase() === "x") {
          out.push(buf.join(" "));
          buf = [];
          continue;
        }
        buf.push(words[i]);
      }
      if (buf.length) out.push(buf.join(" "));
    }
    return out;
  }

  function coreTitleKey(text, stripLiveTags = false) {
    if (typeof text !== "string") return "";
    let cleaned = text
      .replace(NOISE_BRACKET_RE, " ")
      .replace(DASH_QUALIFIER_RE, "$1")
      .replace(FEAT_TAIL_RE, "$1")
      .trim();
    if (stripLiveTags) cleaned = cleaned.replace(LIVE_DASH_TAIL_RE, "$1").trim();
    for (;;) {
      const start = findTrailingBracketStart(cleaned);
      if (start < 0) break;
      const marks = editionMarkerSet(cleaned.slice(start));
      const canStrip = marks.size === 0
        || (stripLiveTags && [...marks].every(i => i === 0 || i === 4));
      if (!canStrip) break;
      cleaned = cleaned.slice(0, start).trim();
    }
    return normKey(cleaned);
  }

  function prevWordToken(text, end) {
    let i = end;
    while (i > 0 && /\s/.test(text[i - 1])) i -= 1;
    if (i === 0) return null;
    const tokEnd = i;
    while (i > 0 && /[\p{L}\p{N}_]/u.test(text[i - 1])) i -= 1;
    if (i === tokEnd) return null;
    return [text.slice(i, tokEnd).toLowerCase(), i, tokEnd];
  }

  function cleanArtistLabel(text) {
    const raw = String(text || "").trim();
    let end = raw.length;
    while (end > 0) {
      while (end > 0 && /\s/.test(raw[end - 1])) end -= 1;
      const tok = prevWordToken(raw, end);
      if (!tok) break;
      const [word, wStart] = tok;
      if (ARTIST_SINGLE_NOISE_WORDS.has(word)) {
        end = wStart;
        continue;
      }
      if (word === "topic") {
        let j = wStart;
        while (j > 0 && /\s/.test(raw[j - 1])) j -= 1;
        if (j > 0 && raw[j - 1] === "-") {
          end = j - 1;
          continue;
        }
      }
      if (ARTIST_OFFICIAL_SUFFIX_WORDS.has(word)) {
        const prev = prevWordToken(raw, wStart);
        if (prev && (prev[0] === "official" || prev[0] === "oficial")) {
          end = prev[1];
          continue;
        }
        if (word === "channel" && prev && prev[0] === "artist") {
          const prev2 = prevWordToken(raw, prev[1]);
          if (prev2 && (prev2[0] === "official" || prev2[0] === "oficial")) {
            end = prev2[1];
            continue;
          }
        }
      }
      break;
    }
    return raw.slice(0, end).trim();
  }

  function splitArtistBrackets(text) {
    const raw = String(text || "").trim();
    const baseParts = [];
    const aliases = [];
    const noCloser = new Set();
    let i = 0;
    while (i < raw.length) {
      const ch = raw[i];
      const closer = ARTIST_BRACKET_PAIRS[ch];
      if (closer && !noCloser.has(closer)) {
        const end = raw.indexOf(closer, i + 1);
        if (end !== -1) {
          const alias = cleanArtistLabel(raw.slice(i + 1, end));
          if (alias) aliases.push(alias);
          baseParts.push(" ");
          i = end + 1;
          continue;
        }
        noCloser.add(closer);
      }
      baseParts.push(ch);
      i += 1;
    }
    return [baseParts.join(""), aliases];
  }

  function artistAliases(text) {
    return splitArtistBrackets(text)[1];
  }

  function escapeRegExp(text) {
    return String(text || "").replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  }

  function isPureTitleNoise(text) {
    const s = String(text || "").trim();
    if (!s) return false;
    if (NON_NOISE_STANDALONE_TITLE_RE.test(s.replace(/^[\(\[\{]+/, "").trim())) return false;
    return stripTitleNoise(`(${s})`) === "" || stripTitleNoise(` - ${s}`) === "";
  }

  function extractFeatArtist(text) {
    const m = String(text || "").match(FEAT_ARTIST_RE);
    if (!m) return "";
    return cleanArtistLabel(m[1]);
  }

  function unwrapLeadingQuotedTitle(text) {
    const raw = String(text || "").trim();
    if (!raw) return "";
    for (const [opener, closer] of OUTER_QUOTE_PAIRS) {
      if (raw.startsWith(opener)) {
        let searchFrom = opener.length;
        let endIdx = -1;
        for (;;) {
          const candEnd = raw.indexOf(closer, searchFrom);
          if (candEnd === -1) break;
          const after = candEnd + closer.length;
          if (after === raw.length || /\s/.test(raw[after]) || "([{,.;:!?".includes(raw[after])) {
            endIdx = candEnd;
            break;
          }
          searchFrom = after;
        }
        if (endIdx > opener.length) {
          const inner = raw.slice(opener.length, endIdx).trim();
          const tail = raw.slice(endIdx + closer.length).trim();
          if (inner) return `${inner} ${tail}`.trim();
        }
        break;
      }
    }
    return raw;
  }

  function matchLeadingPrefixEnd(text, prefix, prefixLower) {
    const plen = prefix.length;
    if (plen === 0) return null;
    if (plen <= text.length && prefixLower.length === plen && text.slice(0, plen).toLowerCase() === prefixLower) {
      return plen;
    }
    const re = new RegExp(`^${escapeRegExp(prefix)}`, "i");
    const m = text.match(re);
    return m ? m[0].length : null;
  }

  function consumeLeadingPrefixSep(text, pos) {
    const n = text.length;
    if (pos >= n) return null;
    let j = pos;
    while (j < n && /\s/.test(text[j])) j += 1;
    if (j < n && (text[j] === ":" || text[j] === "/")) {
      j += 1;
      while (j < n && /\s/.test(text[j])) j += 1;
      return j < n ? text.slice(j) : null;
    }
    if (j > pos && j < n && "-\u2013\u2014".includes(text[j])) {
      let k = j + 1;
      while (k < n && /\s/.test(text[k])) k += 1;
      if (k > j + 1 && k < n) return text.slice(k);
    }
    if (j > pos && j < n && ("\"'\u201c\u300c\u300e".includes(text[j]) || !"([{".includes(text[j]))) {
      return text.slice(j);
    }
    if (j === pos && j < n && "\"\u201c\u300c\u300e".includes(text[j])) {
      return text.slice(j);
    }
    return null;
  }

  function stripLeadingArtist(artist, title) {
    const rawTitle = String(title || "").trim();
    if (!rawTitle) return "";
    const prefixes = [];
    const seenPrefixKeys = new Set();
    const [withoutBrackets, aliases] = splitArtistBrackets(artist);
    const base = cleanArtistLabel(withoutBrackets);
    const full = cleanArtistLabel(artist);
    for (const cand of [full, base, ...aliases]) {
      const cleanedCand = String(cand || "").trim();
      if (cleanedCand) {
        const key = normKey(cleanedCand);
        if (key && !seenPrefixKeys.has(key)) {
          seenPrefixKeys.add(key);
          prefixes.push(cleanedCand);
        }
      }
      for (const chunk of splitArtistTokens(cleanedCand)) {
        const part = cleanArtistLabel(chunk);
        const pkey = normKey(part);
        if (pkey.length >= 2 && !seenPrefixKeys.has(pkey)) {
          seenPrefixKeys.add(pkey);
          prefixes.push(part);
        }
      }
    }
    if (!prefixes.length) return rawTitle;
    const rawNoiseKey = stripTitleNoise(rawTitle);
    if (rawNoiseKey && seenPrefixKeys.has(rawNoiseKey)) return rawTitle;
    prefixes.sort((a, b) => b.length - a.length);
    const prefixEntries = prefixes.map(p => [p, p.toLowerCase()]);
    let cur = rawTitle;
    let strippedAny = false;
    const maxSteps = Math.min(Math.max(1, prefixEntries.length), 12);
    for (let step = 0; step < maxSteps; step += 1) {
      let matchedRest = null;
      for (const [prefix, prefixLower] of prefixEntries) {
        const end = matchLeadingPrefixEnd(cur, prefix, prefixLower);
        if (end === null) continue;
        const rest = consumeLeadingPrefixSep(cur, end);
        if (rest) {
          matchedRest = rest;
          break;
        }
      }
      if (matchedRest === null) break;
      cur = matchedRest.trim();
      strippedAny = true;
      if (!cur) return rawTitle;
    }
    if (!strippedAny) return rawTitle;
    const unwrapped = unwrapLeadingQuotedTitle(cur);
    const cleaned = unwrapped.replace(NOISE_BRACKET_RE, " ").replace(/\s+/g, " ").trim();
    if (cleaned && normKey(cleaned)) return cleaned;
    return rawTitle;
  }

  function extractBilingualInnerTitle(text) {
    if (typeof text !== "string") return null;
    const cleaned = text.trim();
    let pos = 0;
    for (;;) {
      const openIdx = cleaned.indexOf("(", pos);
      if (openIdx <= 0) return null;
      const outer = cleaned.slice(0, openIdx).trim();
      if (!outer || !/^[\x00-\x7f]+$/.test(outer)) return null;
      let depth = 0;
      let closeIdx = -1;
      for (let i = openIdx; i < cleaned.length; i += 1) {
        if (cleaned[i] === "(") depth += 1;
        else if (cleaned[i] === ")") {
          depth -= 1;
          if (depth === 0) { closeIdx = i; break; }
        }
      }
      if (closeIdx === -1) return null;
      const innerRaw = cleaned.slice(openIdx + 1, closeIdx).trim();
      pos = closeIdx + 1;
      if (!innerRaw || FEAT_PREFIX_RE.test(innerRaw)) continue;
      if (!CJK_HANGUL_RE.test(innerRaw) || editionMarkerSet(innerRaw).size > 0) continue;
      let inner = stripTrailingBalancedParens(innerRaw);
      inner = inner.replace(NOISE_BRACKET_RE, " ").replace(FEAT_TAIL_RE, "$1").trim();
      for (;;) {
        let next = stripTrailingBracket(inner);
        if (next === inner) next = stripTrailingBalancedParens(inner);
        if (next === inner) break;
        inner = next;
      }
      inner = inner.replace(/\s+/g, " ").trim();
      if (inner && CJK_HANGUL_RE.test(inner)) return inner;
    }
  }

  function stripTrailingBalancedParens(text) {
    let cleaned = String(text || "").trim();
    while (cleaned.endsWith(")")) {
      let depth = 0;
      let openIdx = -1;
      for (let i = cleaned.length - 1; i >= 0; i -= 1) {
        if (cleaned[i] === ")") depth += 1;
        else if (cleaned[i] === "(") {
          depth -= 1;
          if (depth === 0) { openIdx = i; break; }
        }
      }
      if (openIdx <= 0) break;
      cleaned = cleaned.slice(0, openIdx).trim();
    }
    return cleaned;
  }

  function cleanFallbackTitle(text) {
    let cleaned = String(text || "")
      .replace(NOISE_BRACKET_RE, " ")
      .replace(DASH_QUALIFIER_RE, "$1")
      .trim();
    for (;;) {
      let next = stripTrailingBracket(cleaned);
      if (next === cleaned) next = stripTrailingBalancedParens(cleaned);
      if (next === cleaned) break;
      cleaned = next;
    }
    return cleaned.replace(/\s+/g, " ").trim();
  }

  function artistParts(text) {
    const [withoutBrackets, aliases] = splitArtistBrackets(text);
    const parts = [];
    for (const cand of [cleanArtistLabel(withoutBrackets), ...aliases]) {
      for (const chunk of splitArtistTokens(cand)) {
        const norm = normKey(cleanArtistLabel(chunk));
        if (norm) parts.push(norm);
      }
    }
    return parts;
  }

  function artistMatches(ref, cand) {
    const nr = normKey(cleanArtistLabel(ref));
    const nc = normKey(cleanArtistLabel(cand));
    if (!nr || !nc) return false;
    if (nr === nc) return true;
    const pr = new Set(artistParts(ref));
    const pc = artistParts(cand);
    return pc.some(part => pr.has(part));
  }

  function isCrossScriptAlias(primary, alias) {
    const pNorm = normKey(primary);
    const aNorm = normKey(alias);
    if (!pNorm || !aNorm || pNorm === aNorm) return false;
    const pCjk = CJK_HANGUL_RE.test(pNorm);
    const aCjk = CJK_HANGUL_RE.test(aNorm);
    const pAscii = /^[\x00-\x7f]+$/.test(pNorm);
    const aAscii = /^[\x00-\x7f]+$/.test(aNorm);
    return (pCjk && aAscii) || (aCjk && pAscii);
  }

  function hasAppleSong(seg) {
    if (!seg?.track) return false;
    const list = [seg.track, ...(Array.isArray(seg.track.alternatives) ? seg.track.alternatives : [])];
    return list.some(item => typeof item?.apple_song === "string" && APPLE_SONG_RE.test(item.apple_song));
  }

  function withBrowserApple(seg) {
    if (!seg?.track || !seg.id) return seg;
    const resolvedId = browserAppleResolved.get(seg.id);
    if (!resolvedId || !APPLE_SONG_RE.test(resolvedId)) return seg;
    const alts = Array.isArray(seg.track.alternatives) ? seg.track.alternatives : [];
    if (seg.track.apple_song === resolvedId || alts.some(a => a?.apple_song === resolvedId)) return seg;
    const resolvedSeconds = browserAppleSeconds.get(seg.id);
    const added = {
      id: `apple:${resolvedId}`,
      source: "apple_music",
      apple_song: resolvedId,
      artist: seg.track.artist || "",
      title: seg.track.title || "",
      seconds: Number.isFinite(resolvedSeconds) && resolvedSeconds > 0
        ? resolvedSeconds
        : (Number.isFinite(seg.track.seconds) ? seg.track.seconds : seg.duration),
    };
    return { ...seg, track: { ...seg.track, alternatives: [...alts, added] } };
  }

  async function resolveBrowserAppleSong(seg, { excludeSongId = null } = {}) {
    if (!seg?.track || seg.kind !== "track" || !seg.id) return null;
    if (!isAppleMusicReady() || typeof mkInstance?.api?.music !== "function") return null;
    const pref = listening?.preferred || "auto";
    if (pref !== "auto" && pref !== "apple_music") return null;
    const cacheKey = excludeSongId ? `${seg.id}:alt:${excludeSongId}` : seg.id;
    if (browserAppleCache.has(cacheKey)) return browserAppleCache.get(cacheKey);
    if (browserAppleInflight.has(cacheKey)) return browserAppleInflight.get(cacheKey);

    const storefront = (typeof mkInstance.storefrontId === "string" && /^[a-z]{2}$/i.test(mkInstance.storefrontId))
      ? mkInstance.storefrontId.toLowerCase() : "kr";
    const segSeconds = Number.isFinite(seg.track.seconds) && seg.track.seconds > 0
      ? seg.track.seconds
      : (Number.isFinite(seg.duration) && seg.duration > 0 ? seg.duration : null);

    const work = (async () => {
      let resolved = null;
      let resolvedSeconds = null;
      const rawIsrc = typeof seg.track.isrc === "string" ? seg.track.isrc.replace(/-/g, "").trim().toUpperCase() : "";
      if (/^[A-Z0-9]{12}$/.test(rawIsrc)) {
        try {
          const resp = await mkInstance.api.music(`/v1/catalog/${storefront}/songs`, { "filter[isrc]": rawIsrc });
          const items = resp?.data?.data || resp?.data || [];
          for (const item of Array.isArray(items) ? items : []) {
            const sid = String(item?.id || "");
            const attrs = item?.attributes;
            if (!APPLE_SONG_RE.test(sid) || sid === excludeSongId || !attrs?.playParams) continue;
            if (segSeconds !== null && Number.isFinite(attrs.durationInMillis)
                && Math.abs(attrs.durationInMillis / 1000 - segSeconds) > ISRC_MAX_DELTA_SECONDS) continue;
            resolved = sid;
            if (Number.isFinite(attrs.durationInMillis) && attrs.durationInMillis > 0) {
              resolvedSeconds = attrs.durationInMillis / 1000;
            }
            break;
          }
        } catch (_) {}
      }
      if (!resolved) {
        let refArtist = typeof seg.track.artist === "string" ? seg.track.artist.trim() : "";
        let refTitle = typeof seg.track.title === "string" ? seg.track.title.trim() : "";
        const channelLabel = typeof seg.track.channel === "string" ? seg.track.channel.trim() : "";
        const isTopic = / - Topic$/i.test(channelLabel);
        const isYouTube = seg.track.source === "youtube";
        const rawChannelArtist = (isYouTube && channelLabel && !isTopic) ? cleanArtistLabel(channelLabel) : "";
        const rawChanKey = rawChannelArtist ? normKey(rawChannelArtist) : "";
        const channelArtist = (rawChannelArtist && rawChanKey !== "unknown artist" && rawChanKey !== "spotify" && rawChanKey !== "soundcloud") ? rawChannelArtist : "";
        if (isYouTube && !isTopic && refArtist && refTitle && isPureTitleNoise(refTitle) && stripTitleNoise(refArtist)) {
          const featArtist = extractFeatArtist(refArtist);
          if (channelArtist || featArtist) {
            refTitle = unwrapLeadingQuotedTitle(refArtist);
            refArtist = featArtist || channelArtist;
          }
        }
        const channelAlias = (channelArtist && isCrossScriptAlias(refArtist, channelArtist)) ? channelArtist : "";
        if (refArtist && refTitle && segSeconds !== null && !DERIVATIVE_ONLY_RE.test(refTitle)) {
          const effectiveTitle = stripLeadingArtist(refArtist, refTitle);
          const [artistWithoutBrackets, aliases] = splitArtistBrackets(refArtist);
          const cleanArtistBase = cleanArtistLabel(artistWithoutBrackets) || cleanArtistLabel(refArtist);
          const aliasOrArtist = aliases[0] || cleanArtistBase || refArtist;
          const swappedArtist = (isYouTube && !isTopic)
            ? cleanArtistLabel(refTitle.replace(NOISE_BRACKET_RE, " "))
            : "";
          const swappedTitle = (isYouTube && !isTopic) ? cleanArtistLabel(refArtist) : "";
          const cleanBaseTitle = cleanFallbackTitle(effectiveTitle);
          const innerTitle = extractBilingualInnerTitle(refTitle) || extractBilingualInnerTitle(effectiveTitle);
          const artistSplitParts = splitArtistTokens(cleanArtistBase);
          const rawTerms = [`${refArtist} ${refTitle}`];
          if (cleanBaseTitle) rawTerms.push(`${aliasOrArtist} ${cleanBaseTitle}`);
          if (innerTitle) rawTerms.push(`${aliasOrArtist} ${innerTitle}`);
          if (effectiveTitle && effectiveTitle !== refTitle) rawTerms.push(`${aliasOrArtist} ${effectiveTitle}`);
          if (channelAlias) rawTerms.push(`${channelAlias} ${cleanBaseTitle || effectiveTitle || refTitle}`);
          if (artistSplitParts.length >= 2) {
            rawTerms.push(`${artistSplitParts[artistSplitParts.length - 1]} ${cleanBaseTitle || effectiveTitle || refTitle}`);
            rawTerms.push(`${artistSplitParts[0]} ${cleanBaseTitle || effectiveTitle || refTitle}`);
          }
          if (swappedArtist && swappedTitle && normKey(swappedArtist) !== normKey(swappedTitle)) {
            rawTerms.push(`${swappedArtist} ${swappedTitle}`);
          }
          const seenTerms = new Set();
          const terms = [];
          for (const term of rawTerms) {
            const key = term.toLowerCase().replace(/\s+/g, " ").trim();
            if (!key || seenTerms.has(key)) continue;
            seenTerms.add(key);
            terms.push(term);
            if (terms.length >= 5) break; // primary + up to 4 fallback terms
          }
          const refExact = stripTitleNoise(refTitle);
          const refEffectiveExact = stripTitleNoise(effectiveTitle);
          const refCore = coreTitleKey(refTitle);
          const refEffectiveCore = coreTitleKey(effectiveTitle);
          const refInnerNorm = innerTitle ? stripTitleNoise(innerTitle) : "";
          const refLiveCore = coreTitleKey(refTitle, true);
          const refEffectiveLiveCore = coreTitleKey(effectiveTitle, true);
          const refHasEdition = editionMarkerSet(refTitle).size > 0;
          const pickBest = list => {
            if (!list.length) return null;
            list.sort((a, b) => (a.rank - b.rank) || (a.delta - b.delta));
            return list[0];
          };
          const swappedTitleNorm = swappedTitle ? stripTitleNoise(swappedTitle) : "";
          const scoreCandidates = (items, { tier1, tier2, swappedHits, skipExclude = true }) => {
            for (const item of Array.isArray(items) ? items : []) {
              const sid = String(item?.id || "");
              const attrs = item?.attributes;
              if (!APPLE_SONG_RE.test(sid) || (skipExclude && sid === excludeSongId) || !attrs?.playParams) continue;
              if (!Number.isFinite(attrs.durationInMillis)) continue;
              const candTitle = attrs.name || "";
              const seconds = attrs.durationInMillis > 0 ? attrs.durationInMillis / 1000 : null;
              const isrc = typeof attrs.isrc === "string" ? attrs.isrc.replace(/-/g, "").trim().toUpperCase() : "";
              const delta = Math.abs(attrs.durationInMillis / 1000 - segSeconds);
              const primaryArtistMatch = artistMatches(refArtist, attrs.artistName || "");
              const channelArtistMatch = !primaryArtistMatch && Boolean(channelAlias)
                && isCrossScriptAlias(refArtist, channelAlias)
                && artistMatches(channelAlias, attrs.artistName || "");
              if (editionsCompatible(refTitle, candTitle) && (primaryArtistMatch || channelArtistMatch)) {
                const candExact = stripTitleNoise(candTitle);
                const candCore = coreTitleKey(candTitle);
                const candInner = extractBilingualInnerTitle(candTitle);
                const exactTitle = Boolean((refExact && candExact === refExact) || (refEffectiveExact && candExact === refEffectiveExact));
                if (delta <= YOUTUBE_CATALOG_MAX_DELTA_SECONDS && exactTitle) {
                  (primaryArtistMatch ? tier1 : tier2).push({ rank: 0, delta, id: sid, seconds, isrc });
                  continue;
                }
                if (delta <= CROSS_SERVICE_MAX_DELTA_SECONDS) {
                  const coreMatch = Boolean((refCore && refCore === candCore) || (refEffectiveCore && refEffectiveCore === candCore));
                  const innerMatch = Boolean(
                    (refInnerNorm && candExact === refInnerNorm)
                    || (candInner && (refExact === stripTitleNoise(candInner) || refEffectiveExact === stripTitleNoise(candInner)))
                  );
                  if (coreMatch || innerMatch) {
                    (primaryArtistMatch ? tier1 : tier2).push({ rank: 1, delta, id: sid, seconds, isrc });
                    continue;
                  }
                }
                if (primaryArtistMatch && delta <= YOUTUBE_EXTENDED_TAIL_MAX_DELTA_SECONDS) {
                  if (exactTitle) {
                    tier2.push({ rank: 0, delta, id: sid, seconds, isrc });
                  } else if (refHasEdition) {
                    const candLiveCore = coreTitleKey(candTitle, true);
                    if ((refLiveCore && refLiveCore === candLiveCore) || (refEffectiveLiveCore && refEffectiveLiveCore === candLiveCore)) {
                      tier2.push({ rank: 1, delta, id: sid, seconds, isrc });
                    }
                  }
                }
              } else if (
                swappedArtist && swappedTitleNorm && normKey(swappedArtist) !== normKey(swappedTitle)
                && delta <= YOUTUBE_CATALOG_MAX_DELTA_SECONDS
                && editionsCompatible(`${swappedTitle} ${refTitle}`, candTitle)
                && artistMatches(swappedArtist, attrs.artistName || "")
                && stripTitleNoise(candTitle) === swappedTitleNorm
              ) {
                swappedHits.push({ rank: 0, delta, id: sid, seconds, isrc });
              }
            }
          };
          const tier2 = [];
          const swappedHits = [];
          for (const term of terms) {
            const tier1 = [];
            try {
              const resp = await mkInstance.api.music(`/v1/catalog/${storefront}/search`, {
                types: "songs", term, limit: 5,
              });
              const items = resp?.data?.results?.songs?.data || resp?.results?.songs?.data || [];
              scoreCandidates(items, { tier1, tier2, swappedHits });
            } catch (_) {}
            const best1 = pickBest(tier1);
            if (best1) {
              resolved = best1.id;
              resolvedSeconds = best1.seconds;
              break;
            }
          }
          if (!resolved) {
            const bestSwapped = pickBest(swappedHits);
            if (bestSwapped) {
              resolved = bestSwapped.id;
              resolvedSeconds = bestSwapped.seconds;
            }
          }
          if (!resolved) {
            const best2 = pickBest(tier2);
            if (best2) {
              resolved = best2.id;
              resolvedSeconds = best2.seconds;
            }
          }
          if (!resolved && storefront !== "us") {
            const usTerm = `${aliasOrArtist} ${cleanBaseTitle || effectiveTitle || refTitle}`.trim();
            if (usTerm) {
              try {
                const usResp = await mkInstance.api.music("/v1/catalog/us/search", {
                  types: "songs", term: usTerm, limit: 5,
                });
                const usItems = usResp?.data?.results?.songs?.data || usResp?.results?.songs?.data || [];
                const usTier1 = [];
                const usTier2 = [];
                const usSwapped = [];
                scoreCandidates(usItems, { tier1: usTier1, tier2: usTier2, swappedHits: usSwapped, skipExclude: false });
                const usHit = pickBest(usTier1) || pickBest(usSwapped) || pickBest(usTier2);
                const usIsrc = usHit?.isrc || "";
                if (/^[A-Z0-9]{12}$/.test(usIsrc)) {
                  const targetResp = await mkInstance.api.music(`/v1/catalog/${storefront}/songs`, { "filter[isrc]": usIsrc });
                  const targetItems = targetResp?.data?.data || targetResp?.data || [];
                  for (const item of Array.isArray(targetItems) ? targetItems : []) {
                    const sid = String(item?.id || "");
                    const attrs = item?.attributes;
                    if (!APPLE_SONG_RE.test(sid) || sid === excludeSongId || !attrs?.playParams) continue;
                    const itemIsrc = typeof attrs.isrc === "string" ? attrs.isrc.replace(/-/g, "").trim().toUpperCase() : "";
                    if (itemIsrc !== usIsrc) continue;
                    if (segSeconds !== null && Number.isFinite(attrs.durationInMillis)
                        && Math.abs(attrs.durationInMillis / 1000 - segSeconds) > ISRC_MAX_DELTA_SECONDS) continue;
                    resolved = sid;
                    if (Number.isFinite(attrs.durationInMillis) && attrs.durationInMillis > 0) {
                      resolvedSeconds = attrs.durationInMillis / 1000;
                    }
                    break;
                  }
                }
              } catch (_) {}
            }
          }
        }
      }
      setBounded(browserAppleCache, cacheKey, resolved);
      if (resolved) {
        setBounded(browserAppleResolved, seg.id, resolved);
        if (Number.isFinite(resolvedSeconds) && resolvedSeconds > 0) {
          setBounded(browserAppleSeconds, seg.id, resolvedSeconds);
        } else {
          browserAppleSeconds.delete(seg.id);
        }
      }
      return resolved;
    })().finally(() => {
      browserAppleInflight.delete(cacheKey);
    });
    browserAppleInflight.set(cacheKey, work);
    return work;
  }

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
    const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
    if (expiredTrack(seg, drift)) {
      retireAudio(awaitingHandoff(lastSyncOnAir, true));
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

  const SPEECH_SCAN_SECONDS = 4.5;
  function speechBounds(decoded, preserveQuiet) {
    const sr = decoded.sampleRate;
    const duration = decoded.duration;
    let first = Infinity;
    let last = -1;
    if (Number.isFinite(sr) && sr > 0 && typeof decoded.getChannelData === "function") {
      for (let channel = 0; channel < (decoded.numberOfChannels || 1); channel++) {
        const samples = decoded.getChannelData(channel);
        if (!samples) continue;
        const limit = Math.min(samples.length, Math.floor(sr * SPEECH_SCAN_SECONDS), first);
        for (let i = 0; i < limit; i++) {
          if (preserveQuiet ? samples[i] !== 0 : Math.abs(samples[i]) >= 0.003) {
            first = i;
            break;
          }
        }
        for (let i = samples.length - 1; i > last; i--) {
          if (preserveQuiet ? samples[i] !== 0 : Math.abs(samples[i]) >= 0.003) {
            last = i;
            break;
          }
        }
      }
    }
    return {
      onset: Number.isFinite(first) ? Math.max(0, first / sr - 0.08) : null,
      end: last < 0 ? duration : Math.min(duration, preserveQuiet ? (last + 1) / sr + 0.08 : last / sr + 0.15),
      firstSample: first,
      lastSample: last,
    };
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
        }, VOICE_FETCH_TIMEOUT_MS);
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
    const remaining = turn.endsAt == null ? VOICE_FETCH_TIMEOUT_MS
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
    if (seg && (seg.kind === "voice" || seg.kind === "spot") && VOICE_PATH_RE.test(seg.audio_url)) {
      snapshot.download = reuse ? previous.download
        : downloadVoice(seg.audio_url, playbackClock(seg, snapshot.received, snapshot.drift),
            window.RadioWeather?.nationalFor(seg) ? null : updateVoiceBuffer(data, seg, snapshot.drift));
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
      turn.timer = window.setTimeout(() => finishHandoff(turn), VOICE_FETCH_TIMEOUT_MS);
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
    const spotify = extractSpotifyId(track?.spotify_id || track?.spotify_uri);
    if (spotify) return `sp:${spotify}`;
    const cloud = safeSoundCloudUrl(track?.soundcloud_url || (track?.source === "soundcloud" && track.url));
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
      if (musicSilent()) ytLoadKey = null;
      listening?.render(listening.slot(lastSyncOnAir));
    }
  }

  function retryPlayer(mySeq, appleSong = null, terminal = false) {
    const seg = listening?.slot(lastSyncOnAir);
    if (!tuned || mySeq !== seq || activeKind !== "track" || !seg || seg.id !== activeSegId) return false;
    const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
    const remaining = Number.isFinite(seg.remaining) ? seg.remaining : seg.duration - seg.elapsed;
    if (drift >= remaining ||
        !listening.failed(remaining - drift, appleSong, terminal, currentYouTubeRetry()?.deferred)) return false;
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
      refreshVisibleMeter();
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
    for (const { tone } of signalTones) {
      tone.stop();
      tone.disconnect();
    }
    signalTones = [];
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
    const wasActive = directAudioActive || signalTones.length > 0;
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
    if (wasActive) refreshVisibleMeter();
  }

  function stopYouTube() {
    clearYouTubeBufferWatch();
    ytWaitingForView = false;
    ytClock = null;
    ytJoining = false;
    ytLastSeek = null;
    ytVideoId = null;
    ytLoadKey = null;
    ytPlaying = false;
    if (ytPlayer && typeof ytPlayer.stopVideo === "function") {
      try {
        ytPlayer.stopVideo();
      } catch (_) {}
    }
    if (ytStage) ytStage.hidden = true;
    updateDockState();
  }

  async function providerReady(promise) {
    let timer;
    const timeout = new Promise((_, reject) => {
      timer = window.setTimeout(() => reject(new Error("Player startup timed out")), PROVIDER_READY_MS);
    });
    try {
      return await Promise.race([promise, timeout]);
    } finally {
      window.clearTimeout(timer);
    }
  }

  // Stop and sync mutate the same desktop player. Serialize the requests,
  // including explicit controls, so a delayed stop cannot undo a later tune.
  function sendSoloist(path, payload, stillWanted = () => true) {
    spCommands = spCommands.then(async () => {
      if (!stillWanted()) return;
      const abort = new AbortController();
      try {
        return await providerReady(fetch(path, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          credentials: "same-origin",
          signal: abort.signal,
          body: JSON.stringify(payload),
        }).then(response => response.ok ? response.json() : false));
      } catch (_) {
        abort.abort();
        // The device may have started before the reply was lost.
        return soloistUnknown;
      }
    });
    return spCommands;
  }

  function canUseDesktop() {
    return Boolean(capabilities.spotify_soloist
      && (!capabilities.local_channel || !activeChannelId || activeChannelId === capabilities.local_channel));
  }

  function setDesktopOwner(owner) {
    spSoloist = owner;
    if (spotifySync) spotifySync.hidden = !owner;
    if (spotifyStage) spotifyStage.inert = Boolean(owner);
  }

  function sameSoloistExit(key, uri) {
    return endedSoloist?.channel === activeChannelId && endedSoloist.key === key && endedSoloist.uri === uri;
  }

  function releaseSoloistCard() {
    spPlaying = false;
    setDesktopOwner(null);
    if (musicSilent()) stopSpotify();
    else endedSoloistId = activeSegId;
  }

  function syncDesktop(owner, force) {
    const { channel, uri, key, clock, current } = owner;
    owner.pending = (owner.pending || 0) + 1;
    return sendSoloist("/spotify/sync", { uri, key, force }, () => {
      // A queued click may outlive both the selected recording and the channel.
      if (owner !== spSoloist || !current() || !canUseDesktop()
          || activeChannelId !== channel || clock.position() >= clock.end) return false;
      owner.sent = true;
      return true;
    }).then(result => {
      if (owner === spSoloist && current()) {
        const synced = result?.synced === true && result.uri === uri;
        if (result === soloistUnknown || synced) {
          const uncertain = result === soloistUnknown;
          if (uncertain !== owner.uncertain) {
            owner.uncertain = uncertain;
            listening?.render(listening.slot(lastSyncOnAir));
          }
        }
        // Keep responsibility for stopping this device at the next handoff.
        // A later refusal does not settle a previous ambiguous launch.
        if (owner.uncertain) {
          // An old poll can still report the previous child's exit after a
          // replacement was requested. It says nothing about this launch.
          spPlaying = false;
          owner.attempt = null;
          owner.checkStart = false;
          return false;
        }
        if (sameSoloistExit(key, uri)) {
          if (synced) endedSoloist = null;
          else if (owner.pending === 1) {
            // A rejected user retry must leave the previous controls usable.
            releaseSoloistCard();
            listening?.render(listening.slot(lastSyncOnAir));
            return result;
          }
        }
        if (synced || !owner.attempt) {
          spPlaying = synced;
          owner.attempt = synced && result.mode === "native" && typeof result.attempt_id === "string"
            ? result.attempt_id : null;
        }
        owner.checkStart = Boolean(owner.attempt);
      }
      return result === soloistUnknown ? false : result;
    }).finally(() => { owner.pending -= 1; });
  }

  function observeSoloistExit(onAir, seg) {
    const owner = spSoloist;
    if (!owner?.attempt || owner.pending || owner.attempt !== onAir.soloist_ended
        || activeChannelId !== owner.channel || !owner.current()) return;
    const key = seg ? `seg:${seg.id}` : `stage-sp:${onAir.stage?.id}`;
    if (key !== owner.key) return;
    // The managed child has already exited. Release the existing iframe.
    // Do not send a late stop or start the recording over on refocus.
    endedSoloist = { channel: owner.channel, key, uri: owner.uri };
    releaseSoloistCard();
  }

  function discardSpotifyController(ctrl) {
    try { ctrl?.pause(); } catch (_) {}
    try { ctrl?.destroy?.(); } catch (_) {}
  }

  function showSpotifyPrompt(visible) {
    if (spManual === visible) return;
    spManual = visible;
    listening?.render(listening.slot(lastSyncOnAir));
  }

  function clearSpotifyFrame() {
    const request = spotifyRequest;
    if (heldWidget?.owner === request) heldWidget = null;
    spotifyRequest = null;
    spPlaying = false;
    request?.cancel?.();
    discardSpotifyController(request?.ctrl);
    const mount = document.getElementById("spotify-player");
    if (mount) mount.textContent = "";
    if (endedSoloistId !== null || spManual) {
      endedSoloistId = null;
      spManual = false;
      listening?.render(listening.slot(lastSyncOnAir));
    }
  }

  function stopSpotify() {
    const owner = spSoloist;
    setDesktopOwner(null);
    clearSpotifyFrame();
    if (spotifyStage) spotifyStage.hidden = true;
    if (owner?.sent) sendSoloist("/spotify/stop", owner.channel ? { channel: owner.channel } : {});
  }

  function stopAppleMusic() {
    mkOwner = null;
    mkPlaying = false;
    if (mkQueueChange) mkQueueChange.abandoned = true;
    if (mkInstance && typeof mkInstance.stop === "function") {
      try { mkInstance.stop(); } catch (_) {}
    }
  }

  function stopEmbed() {
    scPlaying = false;
    scClock = null;
    if (scWidget) {
      const widget = scWidget;
      if (heldWidget?.owner === widget) heldWidget = null;
      scWidget = null;
      try { widget.pause(); } catch (_) {}
      const events = window.SC.Widget.Events;
      for (const name of [events.READY, events.PLAY_PROGRESS, events.PAUSE, events.FINISH, events.ERROR]) {
        try { widget.unbind(name); } catch (_) {}
      }
    }
    if (embedStage) {
      embedStage.textContent = "";
      embedStage.hidden = true;
    }
  }

  function stopTrackDecks() {
    activeFallbackMeta = null;
    stopDirectAudio();
    stopYouTube();
    stopSpotify();
    stopAppleMusic();
    stopEmbed();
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

  function retireAudio(keepBuffer = false, pendingYouTubeRetry = null) {
    resumeProvider = false;
    awaitingWidgetPause = false;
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
    if (!keepBuffer) discardNextVoice();
    ytRetry = pendingYouTubeRetry;
    stopVoice();
    stopTrackDecks();
    if (hearBtn) hearBtn.hidden = true;
  }

  function retireExpiredTrack(onAir) {
    // A user gesture can wake the tab before the interval's timer fires.
    const pendingCut = intervalTimer !== null;
    rememberIntervalCut();
    retireAudio(awaitingHandoff(onAir, true));
    if (pendingCut) onTrackEndedCb?.();
  }

  function stopAll(keepBuffer = false) {
    pausedInterval = null;
    mkNaturalEndSeq = null;
    mkFailedSeq = null;
    // Stop can be followed by Tune In before the return poll finishes.
    // Keep rejecting the old card until sync receives its replacement.
    retireAudio(keepBuffer);
    stopVaultVideo();
    refreshVisibleMeter();
    syncPipUi();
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
    if (ytStage) {
      const doc = stageDoc();
      const container = ytMount();
      if (container && !doc.getElementById?.("yt-player")) {
        const mount = doc.createElement("div");
        mount.id = "yt-player";
        container.textContent = "";
        container.appendChild(mount);
      }
    }
  }

  function differentVideo(player) {
    if (!ytVideoId) return false;
    try {
      const video = player?.getVideoData?.()?.video_id;
      return Boolean(video && video !== ytVideoId);
    } catch (_) { return false; }
  }

  function refreshYouTubeClock(source, restoring) {
    if (activeSource !== "youtube" || ytWaitingForView) return;
    observeVideoStartup(ytPlayer);
    // A delayed poll of this song cannot extend its scheduled cut.
    const previous = !restoring && Number.isFinite(source.ends_at) ? ytClock : null;
    ytClock = playbackClock(source, lastSyncAt, lastSyncExtraDrift, previous);
    if (restoring) {
      ytJoining = true;
      catchUpYouTube();
      checkYouTubeBuffer();
    }
  }

  function finishYouTubeSlot() {
    retireAudio(awaitingHandoff(lastSyncOnAir, true));
    onTrackEndedCb?.();
  }

  // Every PLAYING, including the end of a buffered seek, must still have
  // airtime. Only startup and a fresh return may move the listener.
  function catchUpYouTube() {
    if (!ytClock || !ytPlaying || !ytPlayer || ytLoadSeq !== seq || activeSource !== "youtube") return;
    const at = ytClock.position();
    if (at >= ytClock.end) return finishYouTubeSlot();
    if (!ytJoining) return;
    ytJoining = false;
    if (awaitingFirstSnapshot || document.visibilityState === "hidden") return;
    try {
      const position = ytPlayer.getCurrentTime?.();
      if (!Number.isFinite(position) || at - position <= 1) return;
      // The provider can still report the old position for a seek just
      // issued by PLAYING. Use the same one-second tolerance as the deck.
      const now = performance.now();
      if (ytLastSeek && Math.abs(ytLastSeek.at - at) <= 1 && now - ytLastSeek.when <= 1000) return;
      ytLastSeek = { at, when: now, pending: true };
      ytPlayer.seekTo(at, true);
    } catch (_) {
      ytLastSeek = null;
      ytPlaying = false;
      requestGesture();
    }
  }

  function currentYouTubeRetry() {
    return ytRetry && ytRetry.channel === activeChannelId && ytRetry.id === activeSegId ? ytRetry : null;
  }

  function awaitingYouTubeClick() {
    return activeSource === "youtube" && gestureSeq === seq && currentYouTubeRetry()?.replace;
  }

  function acceptYouTubeClick() {
    // Keep the old deck until the returning tab confirms this pause.
    // A newer PAUSED or PLAYING supersedes the click on either control.
    if (awaitingFirstSnapshot && ytBufferPause?.seq === seq && gestureSeq === seq) {
      if (!musicSilent()) ytBufferPause.retryOnReturn = true;
      return;
    }
    if (!awaitingYouTubeClick()) return;
    ytRetry = null;
    ytLoadKey = null;
    activeDeckKey = null;
  }

  function canRecoverYouTube(mySeq) {
    if (mySeq !== seq || !tuned || activeSource !== "youtube" || !ytClock) return false;
    if (ytClock.position() < ytClock.end) return true;
    // A late player error cannot cancel a pause on this video.
    if (ytBufferPause?.seq === seq && expiredSongCards.has(lastSyncOnAir)) return false;
    finishYouTubeSlot();
    return false;
  }

  function retryYouTubeAtLiveTime({ replace, refresh }) {
    ytRetry = { channel: activeChannelId, id: activeSegId, replace };
    if (replace) ytLoadKey = null;
    activeDeckKey = null;
    activeSegId = null;
    activeKind = null;
    activeSource = null;
    // The next observation may be a different song or a presenter.
    // Ask now instead of leaving a dead frame until the periodic poll.
    if (refresh && !awaitingFirstSnapshot && document.visibilityState !== "hidden") {
      onProviderRetryCb?.();
    }
  }

  function youtubeFailed(mySeq, errorCode) {
    // A provider error can invalidate a recording even when the listener muted it.
    if (!canRecoverYouTube(mySeq) || !activeSegId || keepYouTubePause()) return;
    const retried = currentYouTubeRetry();
    const slot = listening?.slot(lastSyncOnAir);
    // If playback never began, Automatic can take the next usable route
    // immediately. Keep the live-position retry for a song already heard.
    const retryOriginal = errorCode === 5 && !retried && !musicSilent() && slot?.id === activeSegId
      && (Object.hasOwn(slot, "station_fallback") || slot.station_fallback_pending);
    const defer = retryOriginal && ytPlayedSeq !== mySeq && !awaitingFirstSnapshot
      && document.visibilityState !== "hidden" && listening.canSwitchAutomatically?.(ytClock.end - ytClock.position());
    if (defer) ytRetry = { channel: activeChannelId, id: activeSegId, replace: true, deferred: activeRoute };
    const refused = errorCode === 100 || errorCode === 101 || errorCode === 150;
    if ((!retryOriginal || defer) && retryPlayer(mySeq, null, refused)) return;
    if (!listening && activeFallbackMeta && (errorCode === 101 || errorCode === 150 || retried)) {
      useOriginalTrack(mySeq);
      return;
    }
    if (!musicSilent() && !retried) {
      // An HTML5 failure can leave the iframe unusable even before the
      // first PLAYING. BUFFERING may have reverted to UNSTARTED and its
      // timer may have expired. Keep the same one-retry budget per song.
      const replace = errorCode === 5 && (ytPlayedSeq === mySeq || ytBufferedSeq === mySeq);
      retryYouTubeAtLiveTime({ replace, refresh: errorCode === 5 });
    } else {
      requestGesture();
    }
  }

  function youtubeLoadedFraction(player) {
    try {
      const fraction = player.getVideoLoadedFraction?.();
      if (Number.isFinite(fraction) && fraction >= 0 && fraction <= 1) return fraction;
    } catch (_) {}
    return 0;
  }

  function youtubeWaiting(state) {
    const states = window.YT.PlayerState;
    return state === states.BUFFERING || state === states.UNSTARTED;
  }

  function pausedBeforePlayback() {
    return ytBufferPause?.seq === seq &&
      (ytBufferPause.phase === "starting" || ytBufferPause.phase === "loading");
  }

  function keepYouTubePause(interruptedSeek = false) {
    if (ytBufferPause?.seq !== seq) return false;
    if (pausedBeforePlayback() || interruptedSeek) requestGesture();
    return true;
  }

  function youtubeBlocked(mySeq) {
    if (ytPlaying || !canRecoverYouTube(mySeq) || keepYouTubePause()) return;
    clearYouTubeBufferWatch();
    if (musicSilent() || !retryPlayer(mySeq)) requestGesture();
  }

  function clearYouTubeBufferWatch() {
    if (ytBufferWatch) window.clearTimeout(ytBufferWatch.timer);
    if (ytBufferWatch?.idle) window.clearTimeout(ytBufferWatch.idle.timer);
    ytBufferWatch = null;
  }

  // Count only uninterrupted UNSTARTED time. A zero-byte buffer can
  // return to UNSTARTED without moving the original eight-second deadline.
  function observeVideoStartup(player, state) {
    const watch = ytBufferWatch;
    if (!watch?.idlePossible || watch.player !== player || watch.timer === null) return;
    if (youtubeLoadedFraction(player) > 0 || (state !== undefined && !youtubeWaiting(state))) {
      watch.idlePossible = false;
      return;
    }
    if (state === window.YT.PlayerState.BUFFERING) {
      if (watch.idle) window.clearTimeout(watch.idle.timer);
      watch.idle = null;
      return;
    }
    if (state === undefined || watch.idle || currentYouTubeRetry()) return;
    const idle = {};
    watch.idle = idle;
    idle.timer = window.setTimeout(() => {
      if (watch !== ytBufferWatch || watch.idle !== idle || !watch.idlePossible || watch.timer === null) return;
      // Keep any evidence of media progress, even when the backup is
      // muted. Otherwise only another empty buffer can renew this timer.
      let loaded;
      try { loaded = player.getVideoLoadedFraction(); } catch (_) { return; }
      if (loaded !== 0) {
        watch.idlePossible = false;
        return;
      }
      if (watch.mySeq !== seq || player !== ytPlayer
          || !tuned || activeSource !== "youtube" || !ytClock || awaitingFirstSnapshot || ytBufferPause?.seq === seq
          || ytPlayedSeq === seq || gestureSeq === seq || musicSilent() || !videoVisible()
          || currentYouTubeRetry() || differentVideo(player)) return;
      const backup = listening?.idleVideoBackup?.(activeRoute, ytClock.end - ytClock.position());
      if (!backup || mixer?.gain(backup.bus) === 0) return;
      try {
        if (player.getPlayerState() !== window.YT.PlayerState.UNSTARTED
            || player.isMuted() || player.getVolume?.() === 0) return;
      } catch (_) { return; }
      const retry = { channel: activeChannelId, id: activeSegId, replace: true, deferred: activeRoute, idleBackup: backup.key };
      ytRetry = retry;
      if (!retryPlayer(watch.mySeq) && ytRetry === retry) ytRetry = null;
    }, UNSTARTED_VIDEO_MS);
  }

  // The initial offset can appear before any media arrives. Only use the
  // playhead as a second progress signal after the first PLAYING.
  function watchYouTubeBuffer(player, mySeq, phase = "rebuffering", warned = phase === "checking") {
    let at = null;
    if (phase === "rebuffering" || phase === "interrupted" || phase === "checking") {
      try { at = player.getCurrentTime(); } catch (_) { return; }
      if (!Number.isFinite(at)) return;
    }
    // Before loadVideoById the same iframe can still report the previous attempt.
    const loaded = phase === "starting" ? 0 : youtubeLoadedFraction(player);
    const watch = { player, mySeq, phase, at, loaded, warned, idlePossible: phase === "starting" };
    ytBufferWatch = watch;
    watch.timer = window.setTimeout(() => {
      if (ytBufferWatch !== watch) return;
      watch.timer = null;
      checkYouTubeBuffer();
    }, PROVIDER_READY_MS);
  }

  function youtubeBufferAdvanced({ player, loaded, at }) {
    if (youtubeLoadedFraction(player) > loaded) return true;
    if (at === null) return false;
    try {
      const position = player.getCurrentTime();
      return Number.isFinite(position) && position !== at;
    } catch (_) { return false; }
  }

  function checkYouTubeBuffer() {
    // Keep an expired observation until unmute or the first fresh snapshot.
    // A pause, stop or new song cancels it, even while deferred.
    if (!ytBufferWatch || ytBufferWatch.timer !== null || awaitingFirstSnapshot) return;
    const watch = ytBufferWatch;
    const { player, mySeq, at } = watch;
    if (at !== null && musicSilent()) return;
    ytBufferWatch = null;
    if (player !== ytPlayer || !canRecoverYouTube(mySeq)) return;
    if (watch.phase === "checking") {
      // The shared player can send an old error while a new song is fine.
      // Neither PLAYING nor ENDED on an error proves that audio advanced.
      try {
        const state = player.getPlayerState();
        if (state === window.YT.PlayerState.PAUSED || !videoVisible()) return;
        const position = player.getCurrentTime();
        if (!Number.isFinite(position)) return;
        if (state === window.YT.PlayerState.ENDED) {
          // The last tick can land after the error. Compare it to the
          // recording's end, not the observation made before that tick.
          const duration = player.getDuration?.();
          if (duration > 0 && position >= duration) return;
        } else if (position !== at) {
          if (!youtubeWaiting(state)) return;
          ytPlaying = false;
          return watchYouTubeBuffer(player, mySeq, "rebuffering", watch.warned);
        }
      } catch (_) { return; }
      ytPlaying = false;
    } else {
      if (ytPlaying) return;
      if (at !== null) {
        try {
          if (!youtubeWaiting(player.getPlayerState())) return;
        } catch (_) { return; }
      }
      if (youtubeBufferAdvanced(watch)) {
        return watchYouTubeBuffer(player, mySeq, at === null ? "loading" : "rebuffering", watch.warned);
      }
    }
    // PAUSED then BUFFERING can be a seek. Offer a retry without switching players.
    if (keepYouTubePause(ytLastSeek?.pending)) return;
    // A transferred iframe cannot attribute a bare provider error. Once
    // playback stalls, retry at live time in the listener-approved frame.
    if (ytReturnSeq === mySeq && ytPlayedSeq === mySeq && at !== null && !currentYouTubeRetry()
        && !musicSilent() && videoVisible() && !differentVideo(player)) {
      return retryYouTubeAtLiveTime({ replace: false, refresh: true });
    }
    if (musicSilent() || !retryPlayer(mySeq)) requestGesture();
  }

  function youtubeStateChanged(p, ev) {
    const YT = window.YT;
    if (p !== ytPlayer || ytLoadSeq !== seq || ytWaitingForView) {
      if (ev.data === YT.PlayerState.PLAYING) {
        try { p.stopVideo(); } catch (_) {}
      }
      return;
    }
    if (differentVideo(ev?.target)) return;
    observeVideoStartup(p, ev.data);
    const isPlaying = ev.data === YT.PlayerState.PLAYING;
    // A confirmed resume supersedes the previous pause or prompt even
    // when the tab hid between pressing Play and this callback.
    if (isPlaying && tuned && activeSource === "youtube") {
      ytBufferPause = null;
      gestureSeq = null;
      if (hearBtn) hearBtn.hidden = true;
    }
    if (isPlaying && (!tuned || activeSource !== "youtube" || !videoVisible())) {
      ytPlaying = false;
      try {
        if (typeof p.stopVideo === "function") p.stopVideo();
      } catch (_) {}
      refreshVideoView();
      return;
    }
    // A block or timeout can retire the watch before a user pauses.
    const initialBuffer = ytBufferedSeq === seq && ytPlayedSeq !== seq;
    // A pause during a source handoff wins over a later authorization.
    const changingPlayer = activeRoute && (activeFallbackMeta?.appleSong || listening?.holdOnPause(lastSyncOnAir));
    if (ev.data === YT.PlayerState.PAUSED
        && (initialBuffer || ytBufferPause?.seq === seq || ytLastSeek?.pending || ytBufferWatch ||
            (ytPlaying && (document.visibilityState === "visible" || changingPlayer)))) {
      const prior = ytBufferPause?.seq === seq ? ytBufferPause : null;
      const phase = ytBufferWatch?.phase ?? prior?.phase ?? (initialBuffer ? "loading" : undefined);
      ytBufferPause = { seq: ytLoadSeq, phase };
      if (prior?.retryOnReturn || (ytBufferWatch?.warned && pausedBeforePlayback())) requestGesture();
      // Supersede a choice waiting for the first poll after focus.
      // The saved preference still applies to the next song.
      listening?.cancelPendingSelection?.();
    }
    // UNSTARTED and BUFFERING may alternate. State changes alone
    // neither cancel the watch nor buy the player a fresh interval.
    if (ev.data === YT.PlayerState.BUFFERING) ytBufferedSeq = ytLoadSeq;
    const waiting = youtubeWaiting(ev.data);
    if (waiting) {
      // An error can precede the actual stall by one clock update. Start
      // the buffering observation at the transition, once per interruption.
      const checking = ytBufferWatch?.phase === "checking";
      if (checking) clearYouTubeBufferWatch();
      if (!ytBufferWatch && (checking || ytPlaying || ytLastSeek)) {
        const idle = ev.data === YT.PlayerState.UNSTARTED && !ytLastSeek?.pending;
        watchYouTubeBuffer(p, ytLoadSeq, idle ? "interrupted" : "rebuffering", checking);
      }
      if (ytBufferWatch?.phase === "interrupted" && ev.data === YT.PlayerState.BUFFERING) {
        ytBufferWatch.phase = "rebuffering";
      }
      if (!ytBufferWatch && pausedBeforePlayback()) watchYouTubeBuffer(p, ytLoadSeq, "loading");
      if (ytBufferWatch?.phase === "starting") ytBufferWatch.phase = "loading";
    } else if (ev.data === YT.PlayerState.ENDED && ytBufferWatch?.warned && ytBufferWatch.at !== null) {
      // Keep the same deadline through BUFFERING → error → ENDED.
      ytBufferWatch.phase = "checking";
    } else if (isPlaying || ev.data === YT.PlayerState.PAUSED || ev.data === YT.PlayerState.ENDED) {
      clearYouTubeBufferWatch();
    }
    ytPlaying = isPlaying;
    if (ytLastSeek) {
      if (waiting) {
        // Some players acknowledge a seek before buffering it.
        if (performance.now() - ytLastSeek.when <= 1000) ytLastSeek.pending = true;
        return;
      }
      ytLastSeek.pending = false;
    }
    if (ytPlaying) {
      ytPlayedSeq = ytLoadSeq;
      if (p.isMuted && p.isMuted() && !musicSilent() && hearBtn) {
        hearBtn.hidden = false;
      }
      catchUpYouTube();
      if (p === ytPlayer && ytLoadSeq === seq) listening?.render(listening.slot(lastSyncOnAir));
    } else if (ev.data === YT.PlayerState.ENDED && tuned && activeSource === "youtube") {
      if (typeof onTrackEndedCb === "function") {
        try { onTrackEndedCb(); } catch (_) {}
      }
    }
  }

  function ensureYouTubePlayer(targetWin = stageWin()) {
    if (ytPlayer) return Promise.resolve(ytPlayer);
    if (ytInitPromise) return ytInitPromise;
    const pending = loadYouTubeAPI().then((YT) => new Promise((resolve, reject) => {
      if (pending !== ytInitPromise) return reject(new Error("YouTube initialization retired"));
      const doc = targetWin?.document || stageDoc();
      const container = ytMount();
      let target = doc.getElementById?.("yt-player") || null;
      if (!target && container) {
        target = doc.createElement("div");
        target.id = "yt-player";
        container.textContent = "";
        container.appendChild(target);
      }
      if (!target) {
        ytInitPromise = null;
        reject(new Error("Missing yt-player mount"));
        return;
      }
      let settled = false;
      let p = null;
      function fail(message) {
        if (settled) return;
        settled = true;
        window.clearTimeout(initTimer);
        cancelYouTubeInit = null;
        resetYouTubeMount(p);
        reject(new Error(message));
      }
      const initTimer = window.setTimeout(() => fail("YouTube player ready timed out"), 10000);
      cancelYouTubeInit = () => fail("YouTube initialization retired");
      const PlayerCtor = targetWin?.YT?.Player || YT.Player;

      p = new PlayerCtor(target, {
        width: "100%",
        height: "100%",
        playerVars: {
          autoplay: 0,
          controls: 1,
          rel: 0,
          modestbranding: 1,
          playsinline: 1,
          origin: window.location.origin,
        },
        events: {
          onReady: () => {
            if (settled) return;
            settled = true;
            window.clearTimeout(initTimer);
            cancelYouTubeInit = null;
            ytPlayer = p;
            // The replacement is itself the song's one playback retry.
            if (!ytRetry?.replace) ytRetry = null;
            applyVolume();
            resolve(p);
          },
          onStateChange: ev => youtubeStateChanged(p, ev),
          onAutoplayBlocked: () => {
            if (p === ytPlayer) youtubeBlocked(ytLoadSeq);
          },
          onError: (ev) => {
            if ((settled && (p !== ytPlayer || ytLoadSeq !== seq)) || differentVideo(ev?.target)) return;
            clearYouTubeBufferWatch();
            ytPlaying = false;
            if (!settled) return fail("YouTube player init error");
            youtubeFailed(ytLoadSeq, ev?.data);
          },
        },
      });
    })).catch((err) => {
      if (ytInitPromise === pending) {
        ytInitPromise = null;
        cancelYouTubeInit = null;
      }
      throw err;
    });
    ytInitPromise = pending;
    return pending;
  }

  function loadSpotifyAPI() {
    if (window.SpotifyIframeApi) return Promise.resolve(window.SpotifyIframeApi);
    if (spApiFailure) return Promise.reject(spApiFailure);
    if (spApiPromise) return spApiPromise;
    spApiPromise = new Promise((resolve, reject) => {
      let settled = false;
      const prev = window.onSpotifyIframeApiReady;
      const tag = document.createElement("script");
      function cleanup() {
        settled = true;
        tag.onerror = null;
        if (window.onSpotifyIframeApiReady === ready) window.onSpotifyIframeApiReady = prev;
        window.clearTimeout(timer);
        document.removeEventListener?.("securitypolicyviolation", blocked);
      }
      function ready(api) {
        if (settled) return;
        cleanup();
        window.SpotifyIframeApi = api;
        resolve(api);
        if (typeof prev === "function") {
          try { prev(api); } catch (_) {}
        }
      }
      function failed(reason) {
        if (settled) return;
        cleanup();
        spApiFailure = reason === spotifyPolicyError ? reason : new Error("Spotify IFrame API unavailable");
        reject(spApiFailure);
      }
      function blocked(event) {
        // The loader can succeed while its controller fails during script
        // evaluation. Keep the station policy and offer the official card.
        if (!event.isTrusted || event.disposition !== "enforce" ||
            event.effectiveDirective !== "script-src" || event.blockedURI !== "eval") return;
        let origin;
        try { origin = new URL(event.sourceFile).origin; } catch (_) { return; }
        if (["https://embed-cdn.spotifycdn.com", "https://open.spotifycdn.com", "https://open.spotify.com"].includes(origin)) {
          failed(spotifyPolicyError);
        }
      }
      const timer = window.setTimeout(failed, PROVIDER_READY_MS);
      document.addEventListener?.("securitypolicyviolation", blocked);
      window.onSpotifyIframeApiReady = ready;
      tag.src = "https://open.spotify.com/embed/iframe-api/v1";
      tag.async = true;
      tag.onerror = failed;
      try { document.head.appendChild(tag); } catch (_) { failed(); }
    });
    return spApiPromise;
  }

  // Autoplay embeds have no gain control. Silence requires suspending them.
  function outputSilent() {
    return muted || volume === 0;
  }

  function musicSilent() {
    return muted || musicLevel() === 0;
  }

  function mountSpotifyFallbackIframe(spotifyId) {
    if (!spotifyStage) return;
    let mount = document.getElementById("spotify-player");
    if (!mount) {
      mount = document.createElement("div");
      mount.id = "spotify-player";
      spotifyStage.appendChild(mount);
    }
    mount.textContent = "";
    const iframe = document.createElement("iframe");
    iframe.className = "embed-iframe";
    iframe.height = "152";
    iframe.title = "Spotify";
    iframe.allow = "autoplay; clipboard-write; encrypted-media; fullscreen; picture-in-picture";
    iframe.src = `https://open.spotify.com/embed/track/${spotifyId}?utm_source=generator`;
    mount.appendChild(iframe);
    showSpotifyPrompt(!spSoloist);
  }

  // READY has no track identifier. Give each selection its own controller,
  // including when a different song takes over during initialization.
  function spotifyController(api, request, uri) {
    const mount = document.getElementById("spotify-player");
    const target = document.createElement("div");
    mount.appendChild(target);
    return providerReady(new Promise((resolve, reject) => {
      request.cancel = () => resolve(null);
      api.createController(target, { uri, width: "100%", height: 152 }, ctrl => {
        if (request !== spotifyRequest) {
          discardSpotifyController(ctrl);
          return;
        }
        request.ctrl = ctrl;
        try {
          const observe = (ev, started) => {
            const data = ev?.data;
            if (!request.current()) {
              if (request === spotifyRequest) spPlaying = false;
              if (started || data?.isPaused === false) {
                try { ctrl.pause(); } catch (_) {}
              }
              return;
            }
            if (data?.playingURI !== uri) return;
            const finished = Number.isFinite(data.duration) && data.duration > 0
              && Number.isFinite(data.position) && data.position >= data.duration;
            const playing = started || (!finished && data.isPaused === false && !data.isBuffering);
            if (playing || finished) heldWidget = null;
            else if (spPlaying && (data.isPaused || data.isBuffering)) {
              holdWidget(request, Boolean(data.isBuffering));
            } else if (heldWidget?.owner === request && data.isBuffering) {
              heldWidget.buffering = true;
            } else if (heldWidget?.owner === request && heldWidget.buffering && data.isPaused) {
              // A pause after the initial buffering event supersedes a
              // queued rejoin. Repeated buffering alone leaves it intact.
              holdWidget(request);
            }
            spPlaying = playing;
          };
          ctrl.addListener("playback_started", ev => observe(ev, true));
          ctrl.addListener("playback_update", ev => observe(ev, false));
          ctrl.addListener("ready", () => resolve(ctrl));
        } catch (err) { reject(err); }
      });
    }));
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

  async function playSpotify(spotifyId, clock, mySeq, syncKey, allowDesktop = true, retrySoloist = false) {
    if (!SPOTIFY_ID_RE.test(spotifyId)) return;
    stopVoice();
    stopDirectAudio();
    stopYouTube();
    stopAppleMusic();
    stopEmbed();
    const desktop = allowDesktop && canUseDesktop();
    const current = () => mySeq === seq && tuned && activeSource === "spotify"
      && !outputSilent() && (desktop || musicLevel() > 0) && clock.position() < clock.end;
    if (!current()) {
      stopSpotify();
      return;
    }
    const uri = `spotify:track:${spotifyId}`;
    const key = syncKey || uri;
    if (desktop && !retrySoloist && sameSoloistExit(key, uri)) {
      if (musicSilent()) return stopSpotify();
      if (endedSoloistId === activeSegId) return;
      stopSpotify();
      if (spotifyStage) spotifyStage.hidden = false;
      mountSpotifyFallbackIframe(spotifyId);
      endedSoloistId = activeSegId;
      listening?.render(listening.slot(lastSyncOnAir));
      return;
    }
    if (spSoloist && !desktop) stopSpotify();
    else clearSpotifyFrame();
    if (spotifyStage) spotifyStage.hidden = false;

    if (desktop) {
      const owner = {
        channel: activeChannelId, uri, key, clock, current,
        sent: Boolean(spSoloist?.sent), uncertain: Boolean(spSoloist?.uncertain),
      };
      setDesktopOwner(owner);
      mountSpotifyFallbackIframe(spotifyId);
      const result = await syncDesktop(owner, false);
      if (result === false && !owner.uncertain && spSoloist === owner && current()) retryPlayer(mySeq);
      return;
    }

    // A delayed script, READY or policy event can outlive the cut seen
    // on a newer poll. Updating the clock never replays an active player.
    clock = widgetClock(clock);
    const request = {
      current: () => spotifyRequest === request && current(),
      observe: clock.observe,
    };
    spotifyRequest = request;
    try {
      spPlaying = false;
      const api = await loadSpotifyAPI();
      if (request !== spotifyRequest) return;
      if (!current()) {
        stopSpotify();
        return;
      }
      const ctrl = await spotifyController(api, request, uri);
      if (request !== spotifyRequest) return;
      if (!current()) {
        stopSpotify();
        return;
      }
      const offset = Math.floor(clock.position());
      if (offset > 0) ctrl.seek?.(offset);
      ctrl.play();
    } catch (err) {
      if (request !== spotifyRequest) return;
      if (!current()) {
        stopSpotify();
        return;
      }
      clearSpotifyFrame();
      // A policy failure concerns the controller. The chosen recording
      // is still available through Spotify's independent player.
      if (err !== spotifyPolicyError && retryPlayer(mySeq)) return;
      mountSpotifyFallbackIframe(spotifyId);
    }
  }

  function loadMusicKitAPI() {
    if (window.MusicKit) return Promise.resolve(window.MusicKit);
    if (mkApiPromise) return mkApiPromise;
    mkApiPromise = new Promise((resolve, reject) => {
      let settled = false;
      const cleanup = () => {
        window.clearTimeout(timer);
        if (typeof document.removeEventListener === "function") {
          try { document.removeEventListener("musickitloaded", onReady); } catch (_) {}
        }
      };
      const onReady = () => {
        if (!settled && window.MusicKit) {
          settled = true;
          cleanup();
          resolve(window.MusicKit);
        }
      };
      const timer = window.setTimeout(() => {
        if (!settled) {
          settled = true;
          cleanup();
          mkApiPromise = null;
          reject(new Error("MusicKit load timed out"));
        }
      }, 10000);
      if (typeof document.addEventListener === "function") {
        document.addEventListener("musickitloaded", onReady, { once: true });
      }
      const tag = document.createElement("script");
      tag.src = "https://js-cdn.music.apple.com/musickit/v3/musickit.js";
      tag.async = true;
      tag.onload = onReady;
      tag.onerror = () => {
        if (!settled) {
          settled = true;
          cleanup();
          mkApiPromise = null;
          reject(new Error("MusicKit script failed"));
        }
      };
      document.head.appendChild(tag);
    });
    return mkApiPromise;
  }

  async function ensureMusicKitConfigured() {
    if (mkInstance) return mkInstance;
    if (mkInitPromise) return mkInitPromise;
    const setup = new AbortController();
    const configure = async () => {
      const resp = await fetch("/apple-token", { credentials: "same-origin", signal: setup.signal });
      if (!resp.ok) throw new Error("Apple Music token unavailable");
      const data = await resp.json();
      if (!data || typeof data.token !== "string") throw new Error("Invalid Apple Music token");
      const MusicKit = await loadMusicKitAPI();
      if (setup.signal.aborted) throw new Error("MusicKit setup expired");
      return MusicKit.configure({
        developerToken: data.token,
        app: { name: document.title || "MASC Radio", build: "1.0" },
      });
    };
    // Bound the shared setup itself. A late configure result must never
    // replace a newer instance or hold the Connect button indefinitely.
    mkInitPromise = providerReady(configure()).then(instance => {
      mkInstance = instance;
      if (mkListenerBound !== instance && typeof instance?.addEventListener === "function") {
        mkListenerBound = instance;
        try {
          instance.addEventListener("authorizationStatusDidChange", () => {
            syncAppleButton();
            if (tuned && lastSyncOnAir && !awaitingFirstSnapshot
                && ytBufferPause?.seq !== seq && listening?.preferred !== "youtube") {
              const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
              window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
            }
          });
          instance.addEventListener("playbackStateDidChange", () => {
            if (activeSource === "apple_music" && mkOwner === seq && mkPlaying) {
              const st = instance.playbackState;
              const dur = instance.currentPlaybackDuration;
              const live = lastSyncOnAir?.playing || lastSyncOnAir?.stage;
              const pos = live ? playbackClock(live).position() : NaN;
              if (st === 10 || st === 5
                  || (Number.isFinite(dur) && dur > 0 && Number.isFinite(pos)
                    && pos >= dur - 1.5 && instance.isPlaying === false)) {
                mkNaturalEndSeq = seq;
              }
            }
          });
        } catch (_) {}
      }
      applyVolume();
      syncAppleButton();
      return instance;
    }).finally(() => {
      setup.abort();
      mkInitPromise = null;
    });
    return mkInitPromise;
  }

  // A grant can arrive while the matching video or station substitute is playing.
  // Hand off immediately to Apple Music at the newest broadcast offset.
  function resumeAuthorizedApple(mySeq, retry = false) {
    if (mySeq !== seq || !tuned || outputSilent() || !lastSyncOnAir || pendingAfterVoice
        || !isAppleMusicReady() || mkPlaying || mkOwner === mySeq) return;
    if (listening?.preferred === "youtube") return;
    if (!retry && ytBufferPause?.seq === seq) return;
    const embed = activeSource === "apple_music";
    const seg = lastSyncOnAir.playing;
    const hasAppleAlt = Boolean(seg && listening?.appleRetryTarget?.(withBrowserApple(seg)));
    const substitutePlaying = activeSource === "station" && Boolean(directAnnounced) && !directAnnounced.promoKey;
    const videoPlaying = activeSource === "youtube" && (Boolean(activeFallbackMeta?.appleSong) || hasAppleAlt);
    if (!embed && !retry && !videoPlaying && !(substitutePlaying && hasAppleAlt)) return;
    if (awaitingFirstSnapshot) {
      if (embed || videoPlaying) resumeProvider = true;
      return;
    }
    const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
    window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
    return true;
  }

  function restoringEmbed() {
    const item = lastSyncOnAir?.playing || lastSyncOnAir?.stage;
    return restoredItem !== null && restoredItem === item?.id
      && playbackClock(item).position() > 1;
  }

  function mountAppleEmbedIframe(songId) {
    if (!embedStage || musicSilent()) return;
    embedStage.textContent = "";
    const iframe = document.createElement("iframe");
    iframe.className = "embed-iframe";
    iframe.height = "175";
    iframe.allow = "autoplay *; encrypted-media *; fullscreen *; clipboard-write";
    iframe.sandbox = "allow-forms allow-popups allow-same-origin allow-scripts allow-top-navigation-by-user-activation";
    const canStart = !restoringEmbed();
    if (!canStart) embedStage.textContent = "현재 곡의 재생 위치는 Apple Music 연결 후 맞출 수 있습니다.";
    iframe.src = "https://embed.music.apple.com/us/song/" + songId + (canStart ? "?autoplay=1" : "");
    embedStage.appendChild(iframe);
    embedStage.hidden = false;
  }

  async function playAppleMusic(songId, clock, mySeq, triedStorefrontFallback = false, appleSeconds = null) {
    if (!APPLE_SONG_RE.test(songId)) return;
    stopVoice();
    stopDirectAudio();
    stopYouTube();
    stopSpotify();
    stopEmbed();

    // The station can move the cut without changing the selected song.
    const latestClock = () => {
      const live = lastSyncOnAir?.playing;
      return live && live.id === activeSegId ? playbackClock(live) : clock;
    };
    const current = () => {
      if (mySeq !== seq || !tuned || activeSource !== "apple_music" || outputSilent()) return false;
      const latest = latestClock();
      return latest.position() < latest.end;
    };
    if (!current()) {
      stopAppleMusic();
      return;
    }
    if (Number.isFinite(appleSeconds) && appleSeconds > 0 && latestClock().position() >= appleSeconds - 0.5) {
      mkNaturalEndSeq = mySeq;
      stopAppleMusic();
      return;
    }
    // A new tab may already have a MusicKit grant. Only the explicit
    // Connect action can request one from the listener.
    if (capabilities.apple_music && !mkInstance) {
      try { await ensureMusicKitConfigured(); } catch (_) {}
      if (!current()) return;
    }
    mkPlaying = false;
    let mkAttemptFailed = false;
    if (isAppleMusicReady() && !appleUnavailable(songId)) {
      mkOwner = mySeq;
      const superseded = () => {
        if (current() && mkOwner === mySeq) {
          if (capabilities.apple_music && mkInstance.isAuthorized) return false;
          stopAppleMusic();
          window.RadioPlayer.reselect();
          return true;
        }
        // The same MusicKit instance may already be playing a newer song.
        if (mkOwner === null || mkOwner === mySeq) stopAppleMusic();
        return true;
      };
      try {
        // Serialize queue mutations, but don't let a pending play or seek hold
        // up the next song. Drop intermediate selections before changing queue.
        if (mkQueueChange) {
          // A stopped, unresponsive SDK must not block the new song. Use its
          // embed until the pending queue mutation has actually settled.
          if (mkQueueChange.abandoned) {
            if (!restoringEmbed()) {
              throw new Error("MusicKit queue still busy");
            }
            // An unseekable card cannot resume this song. Once the previous
            // queue mutation settles, retry the current selection just once.
            mountAppleEmbedIframe(songId);
            await mkQueueChange.settled;
            if (mkOwner !== mySeq || !current() || awaitingFirstSnapshot || !lastSyncOnAir) return;
            const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
            window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
            return;
          }
          await providerReady(mkQueueChange.settled);
          if (superseded()) return;
        }
        const change = Promise.resolve(mkInstance.setQueue({ song: songId }));
        const release = () => { mkQueueChange = null; };
        mkQueueChange = { settled: change.then(release, release), abandoned: false };
        await providerReady(change);
        if (superseded()) return;
        applyVolume();
        const playing = Promise.resolve(mkInstance.play());
        try {
          await providerReady(playing);
        } catch (err) {
          // A timed-out SDK can still start after the video has resumed.
          // Leave a later Apple selection alone.
          playing.then(() => { if (mkOwner === null) stopAppleMusic(); }, () => {});
          throw err;
        }
        if (superseded()) return;
        const offsetSec = latestClock().position();
        if (offsetSec > 1 && typeof mkInstance.seekToTime === "function") {
          await providerReady(mkInstance.seekToTime(Math.floor(offsetSec)));
          if (superseded()) return;
        }
        pausedInterval = null;
        mkPlaying = true;
        mkFailedSeq = null;
        return;
      } catch (_) {
        if (superseded()) return;
        mkAttemptFailed = isAppleMusicReady();
        stopAppleMusic();
        const seg = lastSyncOnAir?.playing;
        if (!triedStorefrontFallback && seg?.id === activeSegId && isAppleMusicReady()) {
          const fallbackId = await resolveBrowserAppleSong(seg, { excludeSongId: songId });
          if (fallbackId && fallbackId !== songId && current()) {
            return playAppleMusic(fallbackId, latestClock(), mySeq, true, appleSeconds);
          }
        }
        // Authorization does not guarantee playback for this recording.
        // Keep using the matching video on later polls until a new selection
        // or an explicit reconnect, without bouncing between failed players.
        if (!listening && seg?.id === activeSegId && seg.track?.apple_song === songId && fallbackVideo(seg.track)) {
          standaloneFailures.add("apple:" + songId);
          const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
          window.RadioPlayer.sync(lastSyncOnAir, drift);
          return;
        }
        if (retryPlayer(mySeq, songId)) return;
      }
    }
    if (current()) {
      if (mkAttemptFailed) mkFailedSeq = mySeq;
      if (mkPlaying || mkOwner !== null) stopAppleMusic();
      mountAppleEmbedIframe(songId);
    }
  }

  function loadSoundCloudAPI() {
    if (window.SC?.Widget) return Promise.resolve(window.SC.Widget);
    if (!scApiPromise) {
      const loaded = new Promise((resolve, reject) => {
        const tag = document.createElement("script");
        tag.src = "https://w.soundcloud.com/player/api.js";
        tag.async = true;
        tag.onload = () => window.SC?.Widget ? resolve(window.SC.Widget) : reject(new Error("No Widget API"));
        tag.onerror = () => reject(new Error("SoundCloud script failed"));
        document.head.appendChild(tag);
      });
      scApiPromise = providerReady(loaded).catch(err => {
        scApiPromise = null;
        throw err;
      });
    }
    return scApiPromise;
  }

  async function playSoundCloud(scUrl, initialClock, mySeq) {
    const safe = safeSoundCloudUrl(scUrl);
    if (!safe || !embedStage) return;
    stopVoice();
    stopDirectAudio();
    stopYouTube();
    stopSpotify();
    stopAppleMusic();
    stopEmbed();
    const clock = widgetClock(initialClock);
    scClock = clock;
    const current = () => mySeq === seq && tuned && activeSource === "soundcloud"
      && !outputSilent() && clock.position() < clock.end;
    if (!current()) return;
    // Install the message listener before a cached iframe can emit READY.
    const Widget = await loadSoundCloudAPI().catch(() => null);
    if (!current() || (!Widget && musicSilent())) return;
    const iframe = document.createElement("iframe");
    iframe.className = "embed-iframe";
    iframe.height = "166";
    iframe.allow = "autoplay";
    iframe.src = `https://w.soundcloud.com/player/?url=${encodeURIComponent(safe)}&auto_play=false&visual=false`;
    embedStage.appendChild(iframe);
    embedStage.hidden = false;
    // Keep the native controls usable even if the Widget API is unavailable.
    if (!Widget) return;
    try {
      const widget = Widget(iframe);
      scWidget = widget;
      const { READY, PLAY_PROGRESS, PAUSE, FINISH, ERROR } = Widget.Events;
      const owns = () => widget === scWidget && current();
      let started = false;
      widget.bind(PLAY_PROGRESS, () => {
        if (widget !== scWidget) return;
        if (!current()) {
          stopEmbed();
          return;
        }
        heldWidget = null;
        scPlaying = true;
      });
      for (const event of [PAUSE, FINISH, ERROR]) {
        widget.bind(event, () => {
          if (widget !== scWidget) return;
          if (event !== PAUSE) heldWidget = null;
          else if (scPlaying && owns()) holdWidget(widget);
          scPlaying = false;
        });
      }
      widget.bind(READY, () => {
        if (started || !owns()) return;
        started = true;
        try {
          widget.setVolume(Math.round(musicLevel() * 100));
          widget.seekTo(Math.floor(clock.position() * 1000));
          widget.play();
        } catch (_) {}
      });
    } catch (_) {
      if (musicSilent()) stopEmbed();
    }
  }

  function applyDirectVolume() {
    if (directAudio && directAudio === directElement) {
      try {
        if (directInput) {
          directAudio.volume = 1;
          directAudio.muted = false;
        } else {
          directAudio.volume = volume * (mixer?.gain(directBus) ?? 1);
          directAudio.muted = muted || directAudio.volume === 0;
        }
      } catch (_) {}
    }
  }

  function applyVolume() {
    expireOfflineInterval();
    const eff = muted ? 0 : volume;
    const music = muted ? 0 : musicLevel();
    if (gainNode && audioCtx) {
      gainNode.gain.setValueAtTime(eff, audioCtx.currentTime);
    }
    applyDirectVolume();
    if (vaultVideo) {
      try {
        vaultVideo.volume = musicLevel();
        vaultVideo.muted = music === 0 || vaultVideoMuteOverride;
      } catch (_) {}
    }
    if (mkInstance) {
      try { mkInstance.volume = music; } catch (_) {}
    }
    if (scWidget && !outputSilent()) {
      try { scWidget.setVolume(Math.round(music * 100)); } catch (_) {}
    }
    if (ytPlayer) {
      try {
        if (typeof ytPlayer.setVolume === "function") {
          ytPlayer.setVolume(Math.round(musicLevel() * 100));
        }
        if (!music && typeof ytPlayer.mute === "function") {
          ytPlayer.mute();
        } else if (music && typeof ytPlayer.unMute === "function") {
          ytPlayer.unMute();
        }
      } catch (_) {}
    }
    if (outputSilent()) discardNextVoice();
    if (hearBtn && gestureSilent()) hearBtn.hidden = true;
    if (musicSilent()) {
      // Spotify desktop belongs to its app. A receiver fader must not
      // issue play or stop commands to an already synced device.
      if ((activeSource === "spotify" || spPlaying || spSoloist) && (!spSoloist || outputSilent())) stopSpotify();
      if (embedStage && !embedStage.hidden && (!scWidget || outputSilent())) stopEmbed();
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
    if (heldWidget) return false;
    // The selected URI, ownership of a desktop sync and confirmed playback
    // are different states. Leave an unobservable manual iframe alone.
    if (activeSource === "spotify") {
      return Boolean(spotifyRequest || spSoloist) && !spPlaying && !spSoloist?.pending && !spSoloist?.uncertain;
    }
    // A bare initial PAUSED can be an idle iframe. Once loading begins
    // keep its observation and any pause across a return.
    if (activeSource === "youtube") {
      // Keep the replacement's first start and any explicit retry prompt.
      // Once it plays, ordinary tab recovery applies again.
      const starting = ytLoadSeq === seq && ytPlayedSeq !== seq;
      if (currentYouTubeRetry()?.replace && (starting || gestureSeq === seq)) return false;
      // UNSTARTED after playback can be a stopped iframe. Recover at the
      // live position on return unless data arrived or buffering resumed.
      const idle = ytBufferWatch?.phase === "interrupted" && !youtubeBufferAdvanced(ytBufferWatch);
      return !ytPlaying && (!ytBufferWatch || ytBufferWatch.phase === "starting" || idle)
        && (ytBufferPause?.seq !== seq || (ytBufferPause.phase === "starting" && gestureSeq !== seq))
        && (!ytLastSeek?.pending || gestureSeq === seq);
    }
    if (activeSource === "apple_music") {
      if (mkNaturalEndSeq === seq) return false;
      if (mkFailedSeq === seq) return true;
      return Boolean(mkInitPromise) || (mkOwner !== null && (!mkPlaying || mkInstance?.isPlaying === false));
    }
    if (activeSource === "soundcloud") return !scPlaying && Boolean(scWidget || embedStage?.hidden);
    return false;
  }

  function providerNeedsStart() {
    return activeSource === "spotify" || activeSource === "apple_music" || activeSource === "soundcloud";
  }

  function updateOutput(wasSilent) {
    applyVolume();
    if (outputSilent()) resumeProvider = false;
    if (!wasSilent || gestureSilent() || !tuned || !lastSyncOnAir) return;
    if (ytBufferPause?.seq === seq) {
      if (gestureSeq === seq && hearBtn) hearBtn.hidden = false;
      return;
    }
    if (awaitingYouTubeClick()) return requestGesture();
    if (awaitingFirstSnapshot) {
      resumeProvider = gestureSeq === seq || providerNeedsStart();
      return;
    }
    if (retryVaultVideo()) return;
    if (ytBufferWatch?.timer === null) return checkYouTubeBuffer();
    if (activeFallbackMeta?.appleSong && isAppleMusicReady()) {
      resumeAuthorizedApple(seq);
    } else if (gestureSeq === seq || providerNeedsStart()) {
      const drift = ((performance.now() - lastSyncAt) / 1000) + lastSyncExtraDrift;
      window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
    }
  }

  function discardNextVoice() {
    if (!nextVoice) return;
    nextVoice.controller.abort();
    nextVoice = null;
  }

  async function preloadVoice(entry) {
    const timer = window.setTimeout(() => entry.controller.abort(), VOICE_FETCH_TIMEOUT_MS);
    try {
      const resp = await fetch(`/voice-buffer/${entry.id}?ch=${encodeURIComponent(entry.channel)}`, {
        credentials: "same-origin", cache: "no-store", signal: entry.controller.signal,
      });
      if (!resp.ok || nextVoice !== entry) return;
      const data = await resp.arrayBuffer();
      if (nextVoice === entry && !entry.controller.signal.aborted && data.byteLength > 28) {
        entry.data = data;
      }
    } catch (_) {
      // The live voice path remains available. A subsequent poll of the same
      // candidate must not keep retrying this speculative download.
    } finally {
      window.clearTimeout(timer);
    }
  }

  // A poll from onended can reach the server between the last sample and
  // the clock committing its successor. Retain only the sealed bytes of the
  // same candidate, never the expired playing state or an old decryption key.
  function awaitingHandoff(onAir, expired = false) {
    if (!onAir || !nextVoice || !nextVoice.data || outputSilent() || !onAir.channel
        || onAir.channel.id !== nextVoice.channel || performance.now() > nextVoice.until) return false;
    if (onAir.state !== "waiting" && !(onAir.state === "live" && onAir.playing
        && onAir.playing.id === nextVoice.after && (expired || onAir.playing.remaining === 0))) return false;
    const first = onAir.up_next && onAir.up_next[0];
    return first ? first.id === nextVoice.id : nextVoice.station;
  }

  function updateVoiceBuffer(onAir, seg, drift = lastSyncExtraDrift) {
    const channel = onAir.channel && onAir.channel.id;
    const eligible = channel && seg && !outputSilent() && window.crypto && window.crypto.subtle
      && !(window.navigator && window.navigator.connection && window.navigator.connection.saveData);
    const active = eligible && nextVoice && nextVoice.data && nextVoice.channel === channel
      && nextVoice.id === seg.id && VOICE_PATH_RE.test(seg.audio_url)
      && typeof seg.buffer_key === "string" && /^[a-f0-9]{64}$/.test(seg.buffer_key)
      ? { ...nextVoice, key: seg.buffer_key } : null;
    const id = eligible && onAir.next_voice_id;
    if (nextVoice && (id !== nextVoice.id || channel !== nextVoice.channel) && !awaitingHandoff(onAir)) {
      discardNextVoice();
    }
    if (!nextVoice && typeof id === "string" && /^[a-f0-9]{64}$/.test(id) && id !== seg.id) {
      const remaining = Math.max(0, (Number(seg.remaining) || 0) - drift);
      nextVoice = {
        id, channel, after: seg.id, station: Array.isArray(onAir.up_next) && !onAir.up_next.length,
        until: performance.now() + (remaining + 2) * 1000,
        controller: new AbortController(), data: null,
      };
      preloadVoice(nextVoice);
    }
    return active;
  }

  async function openVoice(entry) {
    const keyBytes = Uint8Array.from(entry.key.match(/../g), hex => parseInt(hex, 16));
    const key = await window.crypto.subtle.importKey("raw", keyBytes, "AES-GCM", false, ["decrypt"]);
    const additionalData = new TextEncoder().encode(`${entry.channel}/${entry.id}`);
    return window.crypto.subtle.decrypt({
      name: "AES-GCM", iv: new Uint8Array(entry.data, 0, 12), additionalData,
    }, key, new Uint8Array(entry.data, 12));
  }

  function downloadVoice(url, clock, buffered) {
    const controller = new AbortController();
    const { signal } = controller;
    async function read() {
      const timer = window.setTimeout(() => controller.abort(), VOICE_FETCH_TIMEOUT_MS);
      try {
        const response = await fetch(url, { credentials: "same-origin", signal });
        if (response.ok) return await response.arrayBuffer();
        if (response.status >= 400 && response.status < 500) controller.abort(response.status);
      } catch (_) {
        // A short network interruption can recover before the next live event.
      } finally {
        window.clearTimeout(timer);
      }
      return null;
    }
    const active = () => !signal.aborted && tuned && clock.position() < clock.end;
    const first = buffered
      ? openVoice(buffered).catch(() => signal.aborted ? null : read())
      : read();
    const bytes = first.then(async result => {
      if (result || !active()) return result;
      // Include a prefetched reply in this one retry, using its own airtime.
      await new Promise(resolve => {
        const timer = window.setTimeout(done, 250);
        function done() {
          signal.removeEventListener("abort", done);
          window.clearTimeout(timer);
          resolve();
        }
        signal.addEventListener("abort", done, { once: true });
      });
      return active() ? read() : null;
    });
    return { controller, bytes };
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
      if (!VOICE_PATH_RE.test(part.audio_url)) return null;
      if (part.audio_base64) {
        const bytes = Uint8Array.from(atob(part.audio_base64), c => c.charCodeAt(0)).buffer;
        return { bytes, speaker: part.speaker, text: part.text };
      }
      const audio = await fetch(part.audio_url, options);
      return audio.ok ? { bytes: await audio.arrayBuffer(), speaker: part.speaker, text: part.text } : null;
    }, bytes => decodeAudioCompat(audioCtx, bytes));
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
          refreshVisibleMeter();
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
        refreshVisibleMeter();
      },
    };
  }

  async function playVoice(url, clock, mySeq, isTransition, fromStart = false, prepared = null, buffered = null,
    { panelHandoff = false, musicIntro = null, bus = "music", national = null, instrumental = false } = {}) {
    if (!VOICE_PATH_RE.test(url) && !MEDIA_PATH_RE.test(url)) return;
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
    const checkLead = Number.isFinite(rejoin) && rejoin >= 0 && rejoin < SPEECH_SCAN_SECONDS;
    let turn = !instrumental && (fromStart || checkLead)
      ? { seq: mySeq, id: activeSegId, channel: activeChannelId } : null;
    continuousVoice = turn;
    // Once the decode deadline has passed we are only waiting for proof
    // of the following voice. The old decode cannot start or reset its timer.
    const currentTurn = () => mySeq === seq && tuned
      && (!turn || (turn === continuousVoice && !turn.next?.held));
    async function decode(source, pending, sealed) {
      const cacheKey = `${activeSegId}:${source}`;
      const cached = getCachedVoiceBuffer(cacheKey);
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
      const voice = await decodeAudioCompat(ctx, buf);
      if (!currentTurn()) return null;
      setCachedVoiceBuffer(cacheKey, voice);
      return voice;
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
            const drift = ((performance.now() - lastSyncAt) / 1000) + lastSyncExtraDrift;
            window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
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
    const opening = checkLead ? speechBounds(decoded, true) : null;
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
      ? { onset: null, end: decoded.duration } : turn && opening ? opening : speechBounds(decoded, Boolean(turn));
    // Handover can preserve the tail across music, but the next voice
    // or an idle station replaces this audio immediately.
    const canDeferTrack = lastSyncOnAir?.up_next?.[0]?.kind === "track";
    const maxCatchup = isTransition ? 6.0 : 5.5;
    if (turn && !restoring) {
      startOffset = Math.min(liveOffset, onset ?? 0);
    } else if (!restoring && musicIntro && musicIntro.joined < musicIntro.after) {
      // A tap in the silent lead can precede the first poll naming the
      // original. Protect the spoken credit, never speed up the music.
      const { onset: opening, firstSample } = speechBounds(decoded, true);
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
        refreshVisibleMeter();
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
    refreshVisibleMeter();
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
    let until = 0;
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
        until = 0;
        if (gestureSeq !== mySeq) {
          requestGesture();
          ctx.resume().then(() => {
            if (current() && !awaitingFirstSnapshot && ctx.state === "running") sound(clock);
          }, () => {});
        }
        return;
      }
      clearGesture();
      const start = ctx.currentTime;
      const end = start + left;
      if (start >= until) stopSignal();
      if (once) joinClock = clock;
      if (!signalTones.length) {
        // A quiet G–C–E radio ident on the station fader.
        const notes = [392, 523.25, 659.25];
        for (const [index, frequency] of notes.entries()) {
          const at = start + index * left / (notes.length * 2);
          const tone = ctx.createOscillator();
          const level = ctx.createGain();
          tone.frequency.value = frequency;
          level.gain.value = 0;
          level.gain.setValueAtTime(0, at);
          level.gain.linearRampToValueAtTime(0.045, at + Math.min(0.08, (end - at) / 2));
          tone.connect(level);
          level.connect(inputFor("station"));
          tone.start(at);
          signalTones.push({ tone, gain: level.gain });
        }
      } else if (until === end) return;
      // The audio clock can reach an old cut before the JS timer fires.
      // Only expired notes need a new start. Retarget live notes in place.
      for (const { tone, gain } of signalTones) {
        if (until > start) gain.cancelScheduledValues(Math.min(until, end));
        gain.linearRampToValueAtTime(0, end);
        tone.stop(end);
      }
      until = end;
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

  // Chromium can defer the first media element load until the tab is
  // visible again. The listener already started the station's Web Audio
  // context. Use that context only for bounded, one-play station files.
  class StationInterval {
    constructor(ctx, bus) {
      this.ctx = ctx;
      this.bus = bus;
      this.controller = new AbortController();
      this.source = null;
      this.offset = 0;
      this.endNotified = false;
      this.until = Infinity;
      this.onState = () => {
        if (directAudio === this && ctx.state === "running") syncIntervalCut();
      };
    }

    async load(url) {
      const { signal } = this.controller;
      const response = await fetch(url, { credentials: "same-origin", cache: "no-store", redirect: "error", signal });
      if (!response.ok) throw new Error("Station interval unavailable");
      const size = Number(response.headers?.get("Content-Length"));
      if (!(size > 0 && size <= 8 * 1024 * 1024)) {
        this.controller.abort();
        return false;
      }
      const bytes = await response.arrayBuffer();
      if (signal.aborted) return false;
      if (bytes.byteLength !== size) throw new Error("Incomplete station interval");
      this.buffer = await decodeAudioCompat(this.ctx, bytes);
      return !signal.aborted && this.buffer.duration <= 300;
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
    set currentTime(offset) { this.offset = offset; }

    play() {
      const node = this.ctx.createBufferSource();
      this.source = node;
      node.buffer = this.buffer;
      node.connect(inputFor(this.bus));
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

  function playDirectAudio(url, clock, mySeq, route) {
    const musicAfter = route?.promo ? route.track.seconds : route?.substitute ? route.track.music_after : null;
    const repeat = INTERVAL_PATH_RE.test(url);
    if (!directAudio || (!TRACK_PATH_RE.test(url) && !MEDIA_PATH_RE.test(url) && !repeat)) return;
    stopVoice();
    stopYouTube();
    stopSpotify();
    stopAppleMusic();
    stopEmbed();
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
        if (currentYouTubeRetry()?.idleBackup === route.key) directAnnounced.videoRetry = ytRetry;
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
      if (route.promo && currentYouTubeRetry()?.idleBackup === route.key) return finishInterval(true);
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
      if (route?.promo && directAudioPlaying && currentYouTubeRetry()?.idleBackup === route.key) {
        listening.failed(clock.end - clock.position(), null, false, ytRetry.deferred);
        return finishInterval(true);
      }
      clearStartup();
      directAudioPlaying = false;
      if (directAudio !== directElement) releaseDirectMedia();
      // Autoplay permission says nothing about the recording. Keep it for the next gesture.
      if (error?.name === "NotAllowedError" || !retryPlayer(mySeq)) requestGesture();
    }
    if (route?.hasNext || route?.startupVideo) directStartup = window.setTimeout(failed, PROVIDER_READY_MS);
    if (repeat) scheduleCut(clock, finishInterval, updated => {
      clock = updated;
      if (directAudio !== directElement) directAudio.cutAfter(clock.end - clock.position());
    });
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
        if (repeat && clock.position() >= clock.end) return finishInterval();
        if (ctx.state !== "running") {
          requestGesture();
          if (starting !== directElement) return;
        }
      }
      if (repeat && clock.position() >= clock.end) return finishInterval();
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
        if (mySeq !== seq || !tuned || !directAudioActive) return;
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
        if (ytRetry?.deferred && !(route?.promo && ytRetry.idleBackup === route.key)) ytRetry = null;
      } catch (error) {
        if (directAudioActive) failed(error);
        return;
      }
      refreshVisibleMeter();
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
      && route.track.seconds > 0 && route.track.seconds <= 300;
    function bufferInterval() {
      const interval = new StationInterval(ctx, bus);
      directAudio = interval;
      interval.onended = onEnded;
      interval.load(url).then(loaded => {
        if (directAudio !== interval || mySeq !== seq || !tuned) return;
        if (loaded) startPlay();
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
      directElement.onerror = failed;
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
        bufferInterval();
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
    if (canBuffer && document.visibilityState === "hidden" && ctx.state === "running") bufferInterval();
    else stream(canBuffer);
  }

  function stageDoc() {
    return ytStage?.ownerDocument || document;
  }

  function stageWin() {
    return stageDoc().defaultView || window;
  }

  function currentTrackLabel() {
    const seg = lastSyncOnAir?.playing;
    if (seg?.title) return seg.title;
    const tr = seg?.track;
    return [tr?.artist, tr?.title].filter(Boolean).join(" – ") || document.title || "Live Radio";
  }

  function formatMmSs(sec) {
    const s = Math.max(0, Math.floor(Number.isFinite(sec) ? sec : 0));
    const m = Math.floor(s / 60);
    const r = s % 60;
    return `${m}:${String(r).padStart(2, "0")}`;
  }

  function currentPipMeta() {
    const seg = lastSyncOnAir?.playing || lastSyncOnAir?.stage || null;
    const ch = lastSyncOnAir?.channel;
    const chName = ch?.name || ch?.id || activeChannelId || "MASC Radio";
    const tr = seg?.track || null;
    const title = tr?.title || seg?.title || currentTrackLabel();
    const sub = tr?.artist || seg?.speaker || ch?.show || "";
    const pos = seg ? Math.max(0, playbackClock(seg).position()) : 0;
    const total = seg && Number.isFinite(seg.duration) && seg.duration > 0
      ? seg.duration
      : (tr && Number.isFinite(tr.seconds) && tr.seconds > 0 ? tr.seconds : 0);
    const sourceLabel = ({
      youtube: "YouTube", spotify: "Spotify", apple_music: "Apple Music",
      soundcloud: "SoundCloud", voice: "Voice", station: "Station",
      local: "Local", vault: "Vault",
    })[activeSource] || (tuned ? "LIVE" : "STANDBY");
    const badge = tuned ? (activeSource ? `LIVE · ${sourceLabel}` : "LIVE") : "STANDBY";
    return { chName, title, sub, pos, total, badge, sourceLabel };
  }

  function wrapCanvasLines(ctx2d, text, maxWidth, maxLines) {
    const raw = String(text || "").trim();
    if (!raw) return [""];
    const measure = typeof ctx2d.measureText === "function"
      ? s => ctx2d.measureText(s).width
      : s => s.length * 14;
    const words = raw.split(/\s+/);
    const lines = [];
    let current = "";
    const pushCharWrapped = token => {
      for (const ch of token) {
        const next = current + ch;
        if (current && measure(next) > maxWidth) {
          lines.push(current);
          current = ch;
          if (lines.length >= maxLines) return;
        } else {
          current = next;
        }
      }
    };
    for (const word of words) {
      if (lines.length >= maxLines) break;
      const candidate = current ? `${current} ${word}` : word;
      if (!current && measure(word) > maxWidth) {
        pushCharWrapped(word);
      } else if (measure(candidate) <= maxWidth) {
        current = candidate;
      } else {
        lines.push(current);
        current = "";
        if (lines.length >= maxLines) break;
        if (measure(word) > maxWidth) pushCharWrapped(word);
        else current = word;
      }
    }
    if (lines.length < maxLines && current) lines.push(current);
    return lines.slice(0, maxLines);
  }

  function updateMediaSession(meta) {
    const ms = window.navigator?.mediaSession;
    if (!ms) return;
    try {
      if (typeof window.MediaMetadata === "function") {
        ms.metadata = new window.MediaMetadata({
          title: meta.title,
          artist: meta.sub || meta.chName,
          album: meta.chName,
        });
      }
      ms.playbackState = tuned ? "playing" : "paused";
      if (typeof ms.setActionHandler === "function") {
        ms.setActionHandler("play", () => {
          if (!tuned) {
            if (typeof onToggleTuneCb === "function") onToggleTuneCb();
            else window.RadioPlayer?.toggleTune?.();
          }
        });
        ms.setActionHandler("pause", () => {
          if (tuned) {
            if (typeof onToggleTuneCb === "function") onToggleTuneCb();
            else window.RadioPlayer?.toggleTune?.();
          }
        });
      }
    } catch (_) {}
  }

  function drawVuBars(ctx2d, x0, y0, w, h, bars, gap) {
    const barW = (w - gap * (bars + 1)) / bars;
    const nowSec = performance.now() / 1000;
    const active = tuned && !muted && !outputSilent();
    const baseLevel = active ? (smoothedLevel > 0.01 ? smoothedLevel : 0.44) : 0;
    for (let i = 0; i < bars; i += 1) {
      const wave = active
        ? (smoothedLevel > 0.01 ? 1 : (0.42 + 0.58 * Math.abs(Math.sin(nowSec * 3.8 + i * 0.55))))
        : 0;
      const lvl = Math.max(0.08, Math.min(1, baseLevel * wave));
      const barH = Math.round(lvl * h);
      const x = x0 + gap + i * (barW + gap);
      const y = y0 + h - barH;
      ctx2d.fillStyle = !active ? "#1f2937" : (i >= bars - 4 ? "#e04f4f" : i >= bars - 9 ? "#e2a84b" : "#4ec07a");
      ctx2d.fillRect(x, y, Math.max(2, barW), barH);
    }
  }

  function drawPipVuCanvas() {
    if (!pipVuCanvas) return;
    const hideForYt = activeSource === "youtube" && Boolean(ytStage && !ytStage.hidden);
    pipVuCanvas.hidden = hideForYt;
    if (hideForYt || typeof pipVuCanvas.getContext !== "function") return;
    const ctx2d = pipVuCanvas.getContext("2d");
    if (!ctx2d) return;
    const w = pipVuCanvas.width || 320;
    const h = pipVuCanvas.height || 72;
    ctx2d.clearRect?.(0, 0, w, h);
    ctx2d.fillStyle = "#0b0f17";
    ctx2d.fillRect(0, 0, w, h);
    const meta = currentPipMeta();
    drawVuBars(ctx2d, 0, 6, w, h - 30, 24, 3);
    const frac = meta.total > 0 ? Math.max(0, Math.min(1, meta.pos / meta.total)) : 0;
    const barY = h - 18;
    ctx2d.fillStyle = "#263042";
    ctx2d.fillRect(8, barY, w - 16, 4);
    ctx2d.fillStyle = "#e2a84b";
    ctx2d.fillRect(8, barY, Math.round((w - 16) * frac), 4);
    ctx2d.fillStyle = "#98a2b3";
    ctx2d.font = "10px ui-monospace, SFMono-Regular, Menlo, monospace";
    ctx2d.fillText?.(`${formatMmSs(meta.pos)} / ${meta.total > 0 ? formatMmSs(meta.total) : "--:--"}`, 8, h - 3);
  }

  function canUseSystemVideoPip() {
    if (typeof document.createElement !== "function") return false;
    const c = sysPipCanvas || document.createElement("canvas");
    const v = sysPipVideo || document.createElement("video");
    const hasCanvas = Boolean(c && typeof c.getContext === "function" && typeof c.captureStream === "function");
    const hasVideoPip = Boolean(
      v && (
        typeof v.requestPictureInPicture === "function"
        || (typeof v.webkitSupportsPresentationMode === "function" && v.webkitSupportsPresentationMode("picture-in-picture"))
      )
    );
    return hasCanvas && hasVideoPip;
  }

  function isSystemPipOpen() {
    if (sysPipActive) return true;
    if (sysPipVideo && document.pictureInPictureElement === sysPipVideo) return true;
    if (sysPipVideo && sysPipVideo.webkitPresentationMode === "picture-in-picture") return true;
    return false;
  }

  function syncMiniButtonState() {
    const miniBtn = document.getElementById("mini-player-btn");
    if (miniBtn && typeof miniBtn.setAttribute === "function") {
      const open = Boolean((pipWindow && !pipWindow.closed) || isSystemPipOpen());
      miniBtn.setAttribute("aria-pressed", open ? "true" : "false");
    }
  }

  function stopSystemPipTimer() {
    if (sysPipTimer !== null) {
      window.clearInterval?.(sysPipTimer);
      sysPipTimer = null;
    }
  }

  function startSystemPipTimer() {
    stopSystemPipTimer();
    if (typeof window.setInterval === "function") {
      sysPipTimer = window.setInterval(() => {
        drawSystemPipCard();
      }, 250);
    }
  }

  function ensureSystemPipElements() {
    if (!sysPipCanvas) {
      sysPipCanvas = document.createElement("canvas");
      sysPipCanvas.width = 640;
      sysPipCanvas.height = 360;
    }
    if (!sysPipVideo) {
      sysPipVideo = document.createElement("video");
      sysPipVideo.className = "pip-proxy-video";
      sysPipVideo.muted = true;
      sysPipVideo.playsInline = true;
      sysPipVideo.setAttribute?.("playsinline", "");
      sysPipVideo.width = 320;
      sysPipVideo.height = 180;
      if (typeof document.body?.appendChild === "function") {
        document.body.appendChild(sysPipVideo);
      }
    }
    if (!sysPipListenersBound && typeof sysPipVideo.addEventListener === "function") {
      sysPipListenersBound = true;
      sysPipVideo.addEventListener("leavepictureinpicture", () => {
        stopSystemPipTimer();
        sysPipActive = false;
        syncMiniButtonState();
      });
      sysPipVideo.addEventListener("webkitpresentationmodechanged", () => {
        if (sysPipVideo?.webkitPresentationMode === "picture-in-picture") {
          sysPipActive = true;
          startSystemPipTimer();
        } else {
          stopSystemPipTimer();
          sysPipActive = false;
        }
        syncMiniButtonState();
      });
    }
  }

  function drawSystemPipCard() {
    if (!sysPipCanvas || typeof sysPipCanvas.getContext !== "function") return;
    const ctx2d = sysPipCanvas.getContext("2d");
    if (!ctx2d) return;
    const w = sysPipCanvas.width || 640;
    const h = sysPipCanvas.height || 360;
    const meta = currentPipMeta();
    ctx2d.clearRect?.(0, 0, w, h);
    ctx2d.fillStyle = "#0b0f17";
    ctx2d.fillRect(0, 0, w, h);
    ctx2d.fillStyle = tuned ? "#e04f4f" : "#2a303d";
    ctx2d.fillRect(0, 0, w, 6);
    // Live pill badge
    ctx2d.fillStyle = tuned ? "rgba(224, 79, 79, 0.25)" : "rgba(152, 162, 179, 0.16)";
    ctx2d.fillRect(28, 28, 210, 30);
    ctx2d.fillStyle = tuned ? "#ff9a9a" : "#98a2b3";
    ctx2d.font = "bold 14px ui-monospace, SFMono-Regular, Menlo, monospace";
    ctx2d.fillText?.(meta.badge, 40, 48);
    // Channel name
    ctx2d.fillStyle = "#e2a84b";
    ctx2d.font = "600 18px -apple-system, BlinkMacSystemFont, sans-serif";
    ctx2d.fillText?.(String(meta.chName || ""), 28, 92);
    // Wrapped track/segment title
    ctx2d.fillStyle = "#eceff4";
    ctx2d.font = "700 30px -apple-system, BlinkMacSystemFont, sans-serif";
    const lines = wrapCanvasLines(ctx2d, meta.title, w - 56, 2);
    lines.forEach((line, idx) => ctx2d.fillText?.(line, 28, 134 + idx * 38));
    // Artist / speaker
    ctx2d.fillStyle = "#98a2b3";
    ctx2d.font = "500 20px -apple-system, BlinkMacSystemFont, sans-serif";
    ctx2d.fillText?.(String(meta.sub || ""), 28, 134 + Math.max(1, lines.length) * 38 + 4);
    // VU bars
    drawVuBars(ctx2d, 28, 238, w - 56, 56, 28, 4);
    // Progress bar + elapsed/total time
    const frac = meta.total > 0 ? Math.max(0, Math.min(1, meta.pos / meta.total)) : 0;
    ctx2d.fillStyle = "#263042";
    ctx2d.fillRect(28, 310, w - 56, 8);
    ctx2d.fillStyle = "#e2a84b";
    ctx2d.fillRect(28, 310, Math.round((w - 56) * frac), 8);
    ctx2d.fillStyle = "#cbd5e1";
    ctx2d.font = "16px ui-monospace, SFMono-Regular, Menlo, monospace";
    const timeText = `${formatMmSs(meta.pos)} / ${meta.total > 0 ? formatMmSs(meta.total) : "--:--"}`;
    ctx2d.fillText?.(timeText, 28, 342);
    updateMediaSession(meta);
  }

  function primeSystemPip() {
    if (window.documentPictureInPicture?.requestWindow) return false;
    if (!canUseSystemVideoPip()) return false;
    ensureSystemPipElements();
    drawSystemPipCard();
    if (!sysPipStream) {
      sysPipStream = sysPipCanvas.captureStream(15);
      sysPipVideo.srcObject = sysPipStream;
    }
    try { sysPipVideo.play?.()?.catch?.(() => {}); } catch (_) {}
    return true;
  }

  function syncPipUi() {
    if (pipWindow && !pipWindow.closed) {
      const meta = currentPipMeta();
      const isKo = listening?.isKorean;
      if (pipBadgeEl) {
        pipBadgeEl.textContent = meta.badge;
        pipBadgeEl.className = tuned ? "pip-badge" : "pip-badge is-standby";
      }
      if (pipTitleEl) pipTitleEl.textContent = currentTrackLabel();
      if (pipStatusEl) {
        const statusEl = document.getElementById("listening-status");
        pipStatusEl.textContent = statusEl?.textContent || (tuned ? "LIVE" : "");
      }
      if (pipTuneBtn) {
        pipTuneBtn.textContent = tuned ? (isKo ? "정지" : "Stop") : (isKo ? "듣기" : "Tune In");
      }
      if (pipMuteBtn) {
        pipMuteBtn.textContent = muted ? (isKo ? "음소거 해제" : "Unmute") : (isKo ? "음소거" : "Mute");
      }
      drawPipVuCanvas();
    }
    if (isSystemPipOpen()) {
      drawSystemPipCard();
    }
  }

  function updateDockState() {
    if (!booth) return false;
    const shouldDock = Boolean(
      tuned && activeSource === "youtube" && !pipWindow && !isPopupMini
      && dockDismissedFor !== activeSegId && slotVisibleRatio < 0.5
    );
    booth.classList?.toggle?.("is-docked", shouldDock);
    boothSlot?.classList?.toggle?.("has-docked", shouldDock);
    if (dockBar) dockBar.hidden = !shouldDock;
    const dockTitle = stageDoc().getElementById?.("dock-title");
    if (dockTitle && shouldDock) dockTitle.textContent = currentTrackLabel();
    syncPipUi();
    return shouldDock;
  }

  function remountYouTubeForWindow(targetWin) {
    if (!tuned || activeSource !== "youtube" || !ytVideoId || !ytClock) return;
    const offset = Math.max(0, Math.floor(ytClock.position()));
    if (ytPlayer) {
      const old = ytPlayer;
      ytPlayer = null;
      ytLoadSeq = null;
      ytLoadKey = null;
      ytInitPromise = null;
      resetYouTubeMount(old);
    }
    const mySeq = seq;
    const vid = ytVideoId;
    const prevClock = ytClock;
    const clock = { ...prevClock, position: () => Math.max(offset, prevClock.position()) };
    playYouTube(vid, clock, mySeq, targetWin).catch(() => youtubeFailed(mySeq));
  }

  function restoreFromPip() {
    const win = pipWindow;
    if (!win) return;
    if (pipUiTimer !== null) {
      window.clearInterval?.(pipUiTimer);
      pipUiTimer = null;
    }
    pipWindow = null;
    pipBadgeEl = null;
    pipTitleEl = null;
    pipStatusEl = null;
    pipVuCanvas = null;
    pipTuneBtn = null;
    pipMuteBtn = null;
    if (booth && boothSlot && booth.parentElement !== boothSlot) {
      boothSlot.appendChild(booth);
    }
    updateDockState();
    syncMiniButtonState();
    remountYouTubeForWindow(window);
  }

  function closeMiniPlayer() {
    restoreFromPip();
    if (sysPipVideo) {
      if (document.pictureInPictureElement === sysPipVideo && typeof document.exitPictureInPicture === "function") {
        try { document.exitPictureInPicture()?.catch?.(() => {}); } catch (_) {}
      } else if (sysPipVideo.webkitPresentationMode === "picture-in-picture"
          && typeof sysPipVideo.webkitSetPresentationMode === "function") {
        try { sysPipVideo.webkitSetPresentationMode("inline"); } catch (_) {}
      }
    }
    stopSystemPipTimer();
    sysPipActive = false;
    syncMiniButtonState();
  }

  async function openMiniPlayer(channel) {
    if (pipWindow && !pipWindow.closed) {
      try { pipWindow.focus?.(); } catch (_) {}
      return { mode: "pip", active: true, stoppedOpener: false };
    }
    if (typeof window.documentPictureInPicture?.requestWindow === "function" && booth) {
      let win = null;
      try {
        win = await window.documentPictureInPicture.requestWindow({ width: 360, height: 380 });
      } catch (_) {
        win = null;
      }
      if (win) {
        pipWindow = win;
        const doc = win.document;
        if (doc.head && doc.createElement) {
          const link = doc.createElement("link");
          link.rel = "stylesheet";
          link.href = new URL("/dial.css", window.location?.origin || "http://127.0.0.1").href;
          doc.head.appendChild(link);
        }
        if (doc.body) doc.body.className = "pip-body";
        const shell = doc.createElement("div");
        shell.className = "pip-shell";
        const head = doc.createElement("div");
        head.className = "pip-head";
        pipBadgeEl = doc.createElement("span");
        pipBadgeEl.className = "pip-badge";
        pipTitleEl = doc.createElement("p");
        pipTitleEl.className = "pip-title";
        pipStatusEl = doc.createElement("p");
        pipStatusEl.className = "pip-status";
        head.appendChild(pipBadgeEl);
        head.appendChild(pipTitleEl);
        head.appendChild(pipStatusEl);
        shell.appendChild(head);
        booth.classList?.remove?.("is-docked");
        boothSlot?.classList?.remove?.("has-docked");
        if (dockBar) dockBar.hidden = true;
        shell.appendChild(booth);
        pipVuCanvas = doc.createElement("canvas");
        pipVuCanvas.className = "pip-vu";
        pipVuCanvas.width = 320;
        pipVuCanvas.height = 72;
        shell.appendChild(pipVuCanvas);
        const actions = doc.createElement("div");
        actions.className = "pip-actions";
        const isKo = listening?.isKorean;
        pipTuneBtn = doc.createElement("button");
        pipTuneBtn.type = "button";
        pipTuneBtn.className = "btn-secondary";
        pipTuneBtn.addEventListener?.("click", () => {
          if (typeof onToggleTuneCb === "function") onToggleTuneCb();
          else window.RadioPlayer?.toggleTune?.();
          syncPipUi();
        });
        pipMuteBtn = doc.createElement("button");
        pipMuteBtn.type = "button";
        pipMuteBtn.className = "btn-secondary";
        pipMuteBtn.addEventListener?.("click", () => {
          window.RadioPlayer?.toggleMute?.();
          syncPipUi();
        });
        const backBtn = doc.createElement("button");
        backBtn.type = "button";
        backBtn.className = "btn-secondary";
        backBtn.textContent = isKo ? "탭으로 돌아가기" : "Return to tab";
        backBtn.addEventListener?.("click", () => {
          restoreFromPip();
          try { win.close?.(); } catch (_) {}
        });
        actions.appendChild(pipTuneBtn);
        actions.appendChild(pipMuteBtn);
        actions.appendChild(backBtn);
        shell.appendChild(actions);
        doc.body?.appendChild?.(shell);
        syncPipUi();
        if (pipUiTimer !== null) window.clearInterval?.(pipUiTimer);
        if (typeof window.setInterval === "function") {
          pipUiTimer = window.setInterval(syncPipUi, 250);
        }
        doc.addEventListener?.("visibilitychange", refreshVideoView);
        win.addEventListener?.("resize", refreshVideoView);
        win.addEventListener?.("scroll", refreshVideoView, { passive: true });
        win.addEventListener?.("pagehide", restoreFromPip, { once: true });
        syncMiniButtonState();
        remountYouTubeForWindow(win);
        return { mode: "pip", active: true, stoppedOpener: false };
      }
    }
    if (canUseSystemVideoPip()) {
      if (isSystemPipOpen()) {
        if (sysPipVideo) {
          if (document.pictureInPictureElement === sysPipVideo && typeof document.exitPictureInPicture === "function") {
            try { document.exitPictureInPicture()?.catch?.(() => {}); } catch (_) {}
          } else if (sysPipVideo.webkitPresentationMode === "picture-in-picture"
              && typeof sysPipVideo.webkitSetPresentationMode === "function") {
            try { sysPipVideo.webkitSetPresentationMode("inline"); } catch (_) {}
          }
        }
        stopSystemPipTimer();
        sysPipActive = false;
        syncMiniButtonState();
        return { mode: "video-pip", active: false, stoppedOpener: false };
      }
      try {
        ensureSystemPipElements();
        drawSystemPipCard();
        if (!sysPipStream) {
          sysPipStream = sysPipCanvas.captureStream(15);
          sysPipVideo.srcObject = sysPipStream;
        }
        if (sysPipVideo.paused !== false) {
          try { await sysPipVideo.play?.(); } catch (_) {}
        }
        if (typeof sysPipVideo.requestPictureInPicture === "function") {
          await sysPipVideo.requestPictureInPicture();
        } else {
          sysPipVideo.webkitSetPresentationMode("picture-in-picture");
        }
        sysPipActive = true;
        startSystemPipTimer();
        syncMiniButtonState();
        return { mode: "video-pip", active: true, stoppedOpener: false };
      } catch (_) {
        stopSystemPipTimer();
        sysPipActive = false;
      }
    }
    const ch = encodeURIComponent(channel || activeChannelId || "main");
    const popupUrl = `/?mini=1&ch=${ch}`;
    const popup = window.open?.(popupUrl, "masc-radio-mini", "popup=yes,width=380,height=420");
    if (popup) {
      tuned = false;
      stopAll();
      rememberListening();
      return { mode: "popup", stoppedOpener: true };
    }
    return { mode: "blocked", stoppedOpener: false };
  }

  function videoVisible() {
    if (stageDoc().visibilityState === "hidden") return false;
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

  function waitForVideoView() {
    stopYouTube();
    ytWaitingForView = true;
    if (ytStage) ytStage.hidden = false;
    listening?.render(listening.slot(lastSyncOnAir));
  }

  function videoViewChanged() {
    const visible = videoVisible();
    const transitionedToVisible = lastVideoVisible === false && visible === true;
    lastVideoVisible = visible;
    if (activeSource === "station" && directAnnounced && !directAnnounced.promoKey
        && !listening?.prefersStation && transitionedToVisible) return true;
    if (activeSource !== "youtube" || ytBufferPause?.seq === seq || gestureSeq === seq) return false;
    const offscreen = !visible;
    return offscreen !== ytWaitingForView;
  }

  function refreshVideoView() {
    if (!tuned || !lastSyncOnAir || !videoViewChanged()) return;
    if (awaitingFirstSnapshot) {
      if (activeSource === "youtube" && !ytWaitingForView) waitForVideoView();
      return;
    }
    const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
    window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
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
            slotVisibleRatio = entry.intersectionRatio;
            updateDockState();
          }
          refreshVideoView();
        }, { threshold: [0, 0.5, 1] }).observe(boothSlot);
      }
    }
    if (window.ResizeObserver) new window.ResizeObserver(refreshVideoView).observe(ytStage);
  }

  async function playYouTube(videoId, clock, mySeq, targetWin = stageWin()) {
    if (!VIDEO_RE.test(videoId)) return;
    const retry = currentYouTubeRetry();
    ytRetry = retry;
    clearYouTubeBufferWatch();
    stopVoice();
    stopDirectAudio();
    stopSpotify();
    stopAppleMusic();
    stopEmbed();
    if (!videoVisible()) return waitForVideoView();
    ytWaitingForView = false;
    if (ytStage) ytStage.hidden = false;
    updateDockState();
    // YouTube error and blocked events carry no load ID. Give consecutive
    // songs distinct iframe owners so late events cannot fail the next song.
    const loadKey = JSON.stringify([activeChannelId, activeSegId, videoId]);
    if (ytPlayer && ytLoadSeq !== null && ytLoadKey !== loadKey) {
      const old = ytPlayer;
      ytPlayer = null;
      ytLoadSeq = null;
      ytInitPromise = null;
      resetYouTubeMount(old);
    }
    ytPlaying = false;
    ytClock = clock;
    ytJoining = true;
    ytLastSeek = null;
    listening?.render(listening.slot(lastSyncOnAir));
    // A returned frame is already ready. Claim it synchronously for this
    // exact song so a second sync cannot inherit an initialization promise.
    const returned = !ytPlayer && !ytInitPromise && !retry?.initializing
      && window.RadioReport?.session?.takePlayer?.(videoId, lastSyncOnAir);
    let p;
    if (returned) {
      p = ytPlayer = returned.player;
      ytReturnSeq = mySeq;
      ytLoadKey = loadKey;
      ytLoadSeq = mySeq;
      returned.notify = event => {
        // A retry can reuse this frame again. A delayed end from its
        // previous attempt must not clear the current startup watchdog.
        if (event.data === window.YT.PlayerState.ENDED && ytPlayedSeq !== ytLoadSeq) return;
        youtubeStateChanged(p, event);
      };
      returned.check = (lost, state) => {
        if (p !== ytPlayer || ytLoadSeq !== seq || !canRecoverYouTube(seq) || keepYouTubePause()) return;
        if (!lost && ytBufferWatch) ytBufferWatch.warned = true;
        if (ytPlayedSeq !== seq) return;
        if (lost) {
          clearYouTubeBufferWatch();
          ytPlaying = false;
          if (!currentYouTubeRetry() && !musicSilent() && videoVisible()) {
            return retryYouTubeAtLiveTime({ replace: true, refresh: true });
          }
          if (musicSilent() || !retryPlayer(seq)) requestGesture();
        } else if (!ytBufferWatch || (state === window.YT.PlayerState.ENDED && ytBufferWatch.phase !== "checking")) {
          clearYouTubeBufferWatch();
          watchYouTubeBuffer(p, seq, "checking");
        }
      };
    } else {
      // A tab return can retire this caller while its replacement frame
      // initializes. The next poll must inherit the failure as well as success.
      const ready = retry?.initializing || ensureYouTubePlayer(targetWin);
      if (retry?.replace) retry.initializing = ready;
      p = await ready;
      if (retry?.replace) retry.initializing = null;
    }
    if (mySeq !== seq || !tuned || activeSource !== "youtube" || !ytClock) return;
    if (!videoVisible()) return refreshVideoView();
    const offset = ytClock.position();
    if (offset >= ytClock.end) {
      retireAudio(awaitingHandoff(lastSyncOnAir, true));
      return;
    }
    applyVolume();
    ytVideoId = videoId;
    ytPlaying = false;
    ytLoadSeq = mySeq;
    ytLoadKey = loadKey;
    watchYouTubeBuffer(p, mySeq, "starting");
    p.loadVideoById({ videoId, startSeconds: Math.floor(offset) });
    if (mySeq !== seq || !tuned) return;
    if (!muted && musicLevel() && typeof p.unMute === "function") {
      p.unMute();
    }
    if (typeof p.playVideo === "function") {
      try { p.playVideo(); } catch (_) {}
    }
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
      stopYouTube();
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
      refreshVisibleMeter();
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

  function drawMeter() {
    if (!canvas) return;
    const ctx2d = canvas.getContext("2d");
    if (!ctx2d) return;

    let rms = null;
    const direct = directAudio === directElement ? meterActive(directAudio, directAudioPlaying)
      : directAudioPlaying && !directAudio.paused;
    const measured = tuned && audioCtx && audioCtx.state === "running"
      && (voiceSource || signalTones.length || (direct && directInput)) && analyser && voiceData;
    if (measured) {
      analyser.getFloatTimeDomainData(voiceData);
      let sumSq = 0;
      for (const sample of voiceData) sumSq += sample * sample;
      rms = Math.sqrt(sumSq / voiceData.length);
    }

    // An embed owns its output. The listener's volume slider says nothing
    // about decoded audio, preview availability or provider playback.
    const source = ({
      youtube: ytPlaying && "YouTube", spotify: spPlaying && "Spotify",
      apple_music: mkPlaying && "Apple Music", soundcloud: scPlaying && "SoundCloud",
    })[activeSource] || (direct && !directInput ? "Audio" : null)
      || (meterActive(vaultVideo, vaultPlaying) && !vaultVideo.muted && !outputSilent() ? "Video" : null);
    const modeText = !tuned ? "VU OFF" : measured ? "VU LIVE"
      : source || (voiceSource || direct ? "Audio" : "VU IDLE");
    const db = rms > 0 ? 20 * Math.log10(rms) : -Infinity;
    const dbText = rms === null ? (tuned && source ? "EXTERNAL" : "—")
      : Number.isFinite(db) ? Math.round(db) + " dBFS" : "−∞ dBFS";
    const level = Math.max(0, Math.min(1, (db + 48) / 48));
    smoothedLevel = measured ? smoothedLevel * 0.65 + level * 0.35 : 0;
    peakLevel = measured ? Math.max(smoothedLevel, peakLevel - 0.014) : 0;
    if (peakLevel < 0.001) peakLevel = 0;
    if (smoothedLevel < 0.001) smoothedLevel = 0;

    if (vuModeEl && vuModeEl.textContent !== modeText) vuModeEl.textContent = modeText;
    if (vuDbEl && vuDbEl.textContent !== dbText) vuDbEl.textContent = dbText;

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

    return true;
  }

  // A restored window may get a single frame while the deck is still
  // paused. Media events can repaint without starting another frame loop.
  function refreshVisibleMeter() {
    if (document.visibilityState === "visible") drawMeter();
  }

  directAudio?.addEventListener?.("timeupdate", () => {
    expireOfflineInterval();
    refreshVisibleMeter();
  });

  function renderMeterFrame() {
    mixer?.showCue();
    if (!drawMeter()) return;
    lastMeterFrame = performance.now();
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

  renderMeterFrame();

  // Pre-load YouTube IFrame API script in real browsers so first Tune In click plays immediately
  if (!listening?.prefersStation && ytStage && window.location && /^https?:$/.test(window.location.protocol || "")) {
    loadYouTubeAPI().catch(() => {});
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
    if (tuned) startMeterLoop();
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
        (activeSource === "spotify" && !spSoloist)
        || (activeSource === "apple_music" && mkOwner === null)
        || (activeSource === "soundcloud" && !scWidget)
        || (activeSource === "youtube" && !ytPlaying && (gestureSeq === seq || ytBufferWatch?.timer === null))
        || waitingForVideoAudio()
      );
      updateOutput(suspended);
    } else if (bus === directBus && directAudioActive && !directInput) {
      applyDirectVolume();
    }
    refreshVisibleMeter();
  });

  window.RadioPlayer = {
    loadYouTubeAPI,
    providerReadyMs: PROVIDER_READY_MS,
    youtubeLoadedFraction,
    frameVisible,
    videoVisible,
    openMiniPlayer,
    primeMiniPlayer: primeSystemPip,
    closeMiniPlayer,
    isMiniPlayerOpen: () => Boolean((pipWindow && !pipWindow.closed) || isSystemPipOpen()),
    isDocked: () => Boolean(booth?.classList?.contains?.("is-docked")),
    undock() {
      dockDismissedFor = activeSegId;
      updateDockState();
    },
    setMiniMode(on) {
      isPopupMini = Boolean(on);
      updateDockState();
    },
    setSlotRatio(ratio) {
      if (Number.isFinite(ratio)) slotVisibleRatio = ratio;
      updateDockState();
    },
    suspendForReport() {
      // Detach the pause from its player. An old widget can finish
      // buffering and start itself even after a listener pressed Pause.
      if (activeSegId && (ytBufferPause?.seq === seq || (heldWidget && !heldWidget.buffering))) {
        reportPause = { channel: activeChannelId, id: activeSegId };
      }
      window.RadioPlayer.stop({ interrupted: true });
      // The pre-click status check may have just started a song. Its
      // unfinished iframe must not win a race with the returning player.
      if (ytLoadSeq === null || !ytPlayer) {
        cancelYouTubeInit?.();
        ytInitPromise = null;
        if (ytPlayer) resetYouTubeMount(ytPlayer);
      }
    },
    reportLevel() {
      return outputSilent() ? 0 : volume * (mixer?.gain("station") ?? 1);
    },
    refreshStalledMeter() {
      // Reuse the receiver's one-second progress tick for speech and embeds.
      if (tuned && performance.now() - lastMeterFrame >= 1000) refreshVisibleMeter();
    },
    isTuned() {
      return tuned;
    },
    listeningState() {
      return { listening: tuned, source: activeSource ?? "idle", apple: isAppleMusicReady() };
    },
    outputLevel() {
      return outputSilent() ? 0 : volume;
    },
    youtubePlayback() {
      if (activeSource !== "youtube" || !tuned || musicSilent()) return null;
      if (ytWaitingForView) return "offscreen";
      return ytPlaying ? "playing" : gestureSeq === seq ? "retry" : "waiting";
    },
    soloistEnded(id) {
      return tuned && activeSource === "spotify" && endedSoloistId !== null && endedSoloistId === id;
    },
    soloistUncertain(id) {
      return activeSegId === id && Boolean(spSoloist?.uncertain);
    },
    takeSoloistCheck() {
      if (!spSoloist?.checkStart || spSoloist.pending || !spSoloist.current()) return false;
      spSoloist.checkStart = false;
      return true;
    },
    manualSpotify(id) {
      return spManual && tuned && activeSource === "spotify" && activeSegId === id;
    },
    syncSoloist(channel) {
      if (!spSoloist || (channel && channel !== spSoloist.channel)) return Promise.resolve(false);
      return syncDesktop(spSoloist, true);
    },
    reselect() {
      if (!tuned || !listening?.slot(lastSyncOnAir)?.track || activeKind !== "track") return;
      acceptYouTubeClick();
      const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
      window.RadioPlayer.sync(lastSyncOnAir, drift);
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
    isAppleMusicReady,
    syncAppleButton,
    setCapabilities(caps) {
      if (caps && typeof caps === "object") {
        capabilities = {
          stage: Boolean(caps.stage),
          apple_music: Boolean(caps.apple_music),
          spotify_soloist: Boolean(caps.spotify_soloist),
          local_channel: typeof caps.local_channel === "string" ? caps.local_channel : null,
        };
        syncAppleButton();
        if (capabilities.apple_music && !mkInstance && !mkInitPromise) {
          ensureMusicKitConfigured().then(() => {
            syncAppleButton();
            if (tuned && isAppleMusicReady() && lastSyncOnAir && !awaitingFirstSnapshot
                && ytBufferPause?.seq !== seq && listening?.preferred !== "youtube") {
              const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
              window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
            }
          }).catch(() => {});
        }
        if (spSoloist && !canUseDesktop()) {
          stopSpotify();
          window.RadioPlayer.reselect();
        }
      }
    },
    async connectAppleMusic() {
      const mySeq = seq;
      const fallback = activeFallbackMeta;
      const pause = ytBufferPause;
      const interval = directAnnounced ?? pausedInterval;
      const request = lastSyncOnAir ? listening?.appleRetryTarget(lastSyncOnAir) : interval?.appleTarget;
      const inst = await ensureMusicKitConfigured();
      await inst.authorize();
      syncAppleButton();
      const sameInterval = interval && (interval === directAnnounced || interval === pausedInterval);
      const target = fallback?.appleSeq ?? (sameInterval ? seq : mySeq);
      let retry = false;
      // A stalled deck may have been retired on tab return. Only its own
      // surviving interval can take the grant across that sequence change.
      if (inst.isAuthorized && !lastSyncOnAir && sameInterval && request && request === interval.appleTarget) {
        interval.retryOnReturn = request;
      } else if (target === seq && inst.isAuthorized && pause === ytBufferPause) {
        retry = listening?.retryApple(lastSyncOnAir, request) ?? false;
        if (fallback?.appleSong || retry || activeSource === "youtube" || activeSource === "station") {
          ytBufferPause = null;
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
      awaitingWidgetPause = !heldWidget;
      if (heldWidget) heldWidget.awaitingOffer = true;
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
      const retryProvider = !spSoloist && providerStalled();
      // A tab may already have resumed Web Audio after a long freeze.
      // Compare elapsed clocks, independent of the speech catch-up rate.
      const missedAudio = voiceClock && audioCtx &&
        (performance.now() - voiceClock.wall) / 1000 - (audioCtx.currentTime - voiceClock.at) > 1;
      const retrySignal = activeSource === "station" && !directAudioActive && suspended;
      if ((voiceSource && (suspended || missedAudio)) || retrySignal || retryDirect || retryProvider) {
        if (retryDirect) pausedInterval = intervalPosition();
        // The successor may already be buffered. Its channel, ID and live
        // key are rechecked by updateVoiceBuffer on the next poll.
        // Cancel stale starts before onReady. The fresh poll may adopt
        // the pending player, but it still counts as this slot's retry.
        const channel = observation?.channel;
        const heard = beforeBreak(observation);
        retireAudio(true, retryProvider ? currentYouTubeRetry() : null);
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
        endedSoloist = null;
        awaitingTuneAt = performance.now();
        if (spApiFailure) {
          spApiFailure = null;
          spApiPromise = null;
        }
        ensureAudioContext();
        startMeterLoop();
        if (!window.documentPictureInPicture?.requestWindow && canUseSystemVideoPip()) {
          primeSystemPip();
        }
      } else {
        flushPendingAfterVoice(seq);
        stopAll();
      }
      syncPipUi();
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
      discardNextVoice();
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
      syncPipUi();
      return muted;
    },
    unmuteNow() {
      reportPause = null;
      expireOfflineInterval();
      muted = false;
      rememberListening();
      const ctx = ensureAudioContext();
      applyVolume();
      // A blocked signal has no media element with its own retry control.
      const waitingForSignal = activeSource === "station" && !directAudioActive && gestureSeq === seq;
      if (hearBtn && !waitingForSignal) hearBtn.hidden = true;
      if (!pendingAfterVoice && retryVaultVideo()) return muted;
      const resumeSeq = seq;
      const pause = ytBufferPause;
      const waiting = awaitingFirstSnapshot;
      acceptYouTubeClick();
      if (waiting && providerNeedsStart()) resumeProvider = true;
      const resync = () => {
        if (!tuned || gestureSilent() || waiting || awaitingFirstSnapshot || resumeSeq !== seq) return;
        if (flushPendingAfterVoice(resumeSeq)) return;
        if (!lastSyncOnAir || lastSyncOnAir.state !== "live") return;
        if (!lastSyncOnAir.playing && !lastSyncOnAir.stage) return;
        if (activeSource === "voice" && (voiceSource || continuousVoice || completedVoiceSeq === seq)) return;
        if (signalTones.length && ctx?.state === "running") return;
        const drift = ((performance.now() - lastSyncAt) / 1000) + lastSyncExtraDrift;
        const clock = playbackClock(lastSyncOnAir.playing || lastSyncOnAir.stage);
        if (clock.position() >= clock.end) {
          retireExpiredTrack(lastSyncOnAir);
          return;
        }
        if (activeStageVideo && vaultVideo && vaultVideo.paused) {
          activeStageVideo = null;
        }
        if (ytBufferPause?.seq === resumeSeq) {
          if (pause !== ytBufferPause) return;
          ytBufferPause = null;
        }
        if (activeFallbackMeta?.appleSong && resumeAuthorizedApple(resumeSeq)) return;
        if (activeSource === "youtube" && ytPlayer && ytPlaying) {
          if (lastSyncOnAir.stage && lastSyncOnAir.stage.visual_kind === "video") {
            window.RadioPlayer.sync(lastSyncOnAir, drift);
          }
          return;
        }
        // A manual retry owns its own callbacks, even for the same video.
        if (activeSource === "youtube") ytLoadKey = null;
        ytRetry = null;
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
      syncPipUi();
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
      syncPipUi();
      return res;
    },
  };

  function syncImpl(onAir, extraDriftSec, opts) {
      if (window.RadioReport?.session?.active()) return;
      if (expiredSongCards.has(onAir) || (awaitingFirstSnapshot && onAir && snapshotBeforeReturn === onAir)) return;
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
      const remSpeech = remainingVoiceTailSec(onAir);
      if (remSpeech !== null) {
        if (onAir.finished_voice_ids?.[0] === activeSegId) mixer?.finishCue(activeSegId);
        else mixer?.stopCue();
        // Keep the current stage and audio together. New polls can refresh the
        // next song, but cannot extend the timeout when Web Audio is suspended.
        pendingAfterVoice = { onAir, receivedAt, extraDrift, observedDrift };
        if (!voiceTailTimer) {
          const deferSeq = seq;
          voiceTailTimer = window.setTimeout(() => {
            voiceTailTimer = null;
            flushPendingAfterVoice(deferSeq);
          }, Math.ceil(remSpeech * 1000) + 60);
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
      if (!tuned) return;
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
        stopAll(awaitingHandoff(onAir));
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
      observeSoloistExit(onAir, seg);
      const buffered = updateVoiceBuffer(onAir, seg);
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
      // A relay or a pending check cannot establish whether a speech
      // alternative exists. Only a fresh origin poll can settle this return.
      let rejoinWidget = false;
      if (fresh) awaitingWidgetPause = false;
      if (fresh && heldWidget?.awaitingOffer) {
        heldWidget.awaitingOffer = Boolean(onAir.continuity || seg?.station_fallback_pending || seg?.station_music_pending);
        if (!heldWidget.awaitingOffer && !Object.hasOwn(seg || {}, "station_fallback")) {
          heldWidget = null;
          rejoinWidget = true;
        }
      }
      // A click before the first fresh poll belongs to that exact pause.
      // PLAYING or another PAUSED replaces it before this handoff.
      if (restoring && ytBufferPause?.seq === seq && ytBufferPause.retryOnReturn) {
        ytBufferPause.retryOnReturn = false;
        const id = seg ? seg.id : stage && `stage-yt:${stage.id}`;
        if (activeChannelId === previousChannel && id === activeSegId && !musicSilent()) {
          ytBufferPause = null;
          ytLoadKey = null;
          ytRetry = null;
          clearYouTubeBufferWatch();
        }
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
      const keepDevice = spSoloist?.uncertain && activeChannelId === spSoloist.channel && spSoloist.current();
      const force = !keepDevice && (restartDirect || restartProvider || Boolean(opts && opts.force)
        || videoViewChanged());
      // A single missed poll can coincide with a failed media request.
      // Retry that element alone, without disturbing a healthy overlay or song.
      const retryNetwork = fresh && opts?.retryNetwork;
      syncCue(onAir);
      const segHasVoice = Boolean(
        seg && (seg.kind === "voice" || seg.kind === "spot") && seg.audio_url
        && (VOICE_PATH_RE.test(seg.audio_url) || MEDIA_PATH_RE.test(seg.audio_url))
      );
      const position = pausedInterval || intervalPosition();
      const announced = position && position.id === seg?.id && position.channel === activeChannelId ? position : null;
      const sameSong = seg?.id === activeSegId && activeChannelId === previousChannel;
      const retry = sameSong ? currentYouTubeRetry() : announced?.videoRetry;
      if (!sameSong && retry) ytRetry = retry;
      if (!listening && !sameSong) standaloneFailures.clear();
      const paused = sameSong && (ytBufferPause?.seq === seq || Boolean(heldWidget));
      const playing = ytPlaying || spPlaying || mkPlaying || scPlaying || directAudioPlaying;
      const continuing = !restartDirect && directAnnounced && directAudioPlaying && !directAudio.paused && !directAudio.ended;
      const relay = onAir.continuity === true && seg && !Object.hasOwn(seg, "station_fallback");
      const relayFallback = relay && announced?.once && announced.withinSlot();
      const joining = sameSong && joinClock && signalTones.length
        ? playbackClock(seg, lastSyncAt, lastSyncExtraDrift, joinClock) : null;
      // A manual player change can reuse this snapshot after the cut has cleared the tones.
      if (joining) lastSyncExtraDrift = joining.drift;
      const keepStation = joining || ((seg?.station_music_pending || seg?.station_fallback_pending || relayFallback)
        && (signalTones.length || continuing));
      const effectiveSeg = withBrowserApple(seg);
      const route = listening?.choose(effectiveSeg, {
        channel: activeChannelId,
        videoVisible,
        deferredVideo: retry?.deferred,
        idleBackup: retry?.idleBackup,
        continuity: onAir.continuity === true,
        relayFallback,
        relaySignal: relay && joining !== null,
        drift: lastSyncExtraDrift,
        announced,
        playingRoute: sameSong && ((playing && !force) || keepStation) ? activeRoute : null,
        pausedRoute: paused ? activeRoute : null,
        apple: Boolean(capabilities.apple_music && mkInstance?.isAuthorized),
        checkApple: Boolean(capabilities.apple_music && !mkInstance && (mkInitPromise || appleCheckedFor !== seg?.id)),
        soloist: canUseDesktop(),
      });
      if (isAppleMusicReady() && effectiveSeg?.kind === "track" && !hasAppleSong(effectiveSeg)
          && (listening?.preferred === "auto" || listening?.preferred === "apple_music")) {
        resolveBrowserAppleSong(seg).then(resolvedId => {
          if (resolvedId && tuned && activeSegId === seg.id && lastSyncOnAir && !awaitingFirstSnapshot) {
            const drift = (performance.now() - lastSyncAt) / 1000 + lastSyncExtraDrift;
            window.RadioPlayer.sync(lastSyncOnAir, drift, { force: true });
          }
        }).catch(() => {});
      }
      // Keep the cursor until the provider reaches the live position. Only
      // the same approved file and notice can consume it after a failed start.
      if (announced) {
        announced.retryOnReturn = null;
        announced.startingApple = route?.provider === "apple_music" && route.connected && !mkPlaying ? route.key : null;
      }
      const waitingForOrigin = relay && route?.waiting && announced?.once && announced.at > 0;
      pausedInterval = route?.checking || announced?.startingApple || waitingForOrigin ? announced : null;
      // Keep legacy tracks without a selector match, but never revive an
      // already failed original just because its substitute no longer fits.
      const tr = seg?.kind === "track" && !listening?.exhausted ? route?.track || seg.track : null;
      listening?.render(seg);
      const segHasYouTube = Boolean(tr && tr.video && VIDEO_RE.test(tr.video));
      const fallbackYt = listening ? null : fallbackVideo(tr);
      const spId = tr ? extractSpotifyId(tr.spotify_id || tr.spotify_uri) : null;
      const apId = tr && typeof tr.apple_song === "string" && APPLE_SONG_RE.test(tr.apple_song) ? tr.apple_song : null;
      const scUrl = tr ? safeSoundCloudUrl(tr.soundcloud_url || tr.url) : null;
      const directUrl = tr && typeof tr.audio_url === "string" && (TRACK_PATH_RE.test(tr.audio_url) || MEDIA_PATH_RE.test(tr.audio_url)
          || (route?.substitute && INTERVAL_PATH_RE.test(tr.audio_url)))
        ? tr.audio_url
        : null;
      const useSpotifyFallbackYt = Boolean(spId && !canUseDesktop() && fallbackYt);
      const useAppleFallbackYt = Boolean(apId && fallbackYt
        && (!isAppleMusicReady() || appleUnavailable(apId)));
      const segHasAudio = Boolean(
        segHasVoice || segHasYouTube || spId || apId || scUrl || directUrl || route?.signal || route?.checking || route?.waiting
      );
      const segHasEmbed = Boolean(segHasYouTube || spId || apId || scUrl);
      const stageAudioUrl = (!seg && stage && stage.audio_url && MEDIA_PATH_RE.test(stage.audio_url))
        ? stage.audio_url
        : null;
      const stageSpId = (!seg && !stageAudioUrl && stage)
        ? extractSpotifyId(stage.spotify_uri)
        : null;
      const stageApId = (!seg && !stageAudioUrl && !stageSpId && stage && typeof stage.apple_music === "string" && APPLE_SONG_RE.test(stage.apple_music))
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
          startMeterLoop();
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
            if (fresh) spotifyRequest?.observe(stage);
            return;
          }
          seq += 1;
          activeSegId = spKey;
          activeKind = "track";
          activeSource = "spotify";
          startMeterLoop();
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
          startMeterLoop();
          playAppleMusic(stageApId, playbackClock(stage), seq);
          return;
        }
        if (stageStandaloneYt) {
          const ytKey = `stage-yt:${stage.id}`;
          if (!force && ytKey === activeSegId) {
            refreshYouTubeClock(stage, restoring);
            return;
          }
          seq += 1;
          const mySeq = seq;
          activeSegId = ytKey;
          activeKind = "track";
          activeSource = "youtube";
          startMeterLoop();
          playYouTube(stageStandaloneYt, playbackClock(stage), mySeq).catch(() => youtubeFailed(mySeq));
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
        : sameSong && !restoring && Number.isFinite(seg.ends_at) && ytRetry?.deferred ? ytClock : null;
      const onceClock = joining || (priorClock ? playbackClock(seg, lastSyncAt, lastSyncExtraDrift, priorClock) : null);
      if (expiredTrack(seg, lastSyncExtraDrift) || (onceClock && onceClock.position() >= onceClock.end)) {
        // Keep the paused video in place when a late card expires.
        // A clock update for the same song must still respect the pause.
        if (paused && activeSource === "youtube" && ytVideoId && tr?.video === ytVideoId) {
          expiredSongCards.add(onAir);
          refreshYouTubeClock(seg, restoring);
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
      const sameApplePlayer = route?.provider === "apple_music" && route.connected && mkOwner === seq;
      const retryDirect = retryNetwork && directAudioActive && Boolean(directAudio?.error);
      const retrySoloist = route?.retrySoloist && sameSoloistExit(`seg:${seg.id}`, `spotify:track:${spId}`);
      // A poll for the old cut can arrive after the audio stops but before
      // the timer. Only a longer slot needs a new source on this route.
      const waitingForCut = directAudio !== directElement && directAudio.cutReached
        && priorClock && onceClock && onceClock.deadline <= priorClock.deadline;
      if (!retrySoloist && !retryDirect && (!force || continuing || paused || keepStation || waitingForCut)
          && (!directAnnounced || directAnnounced.channel === activeChannelId)
          && sameSong && stageYtKey === activeStageYtId
          && desiredDeckKey === activeDeckKey && (activeRoute === (route?.key || null) || sameApplePlayer)) {
        activeRoute = route?.key || null;
        if (fresh && activeSource === "spotify") spotifyRequest?.observe(seg);
        if (fresh && activeSource === "soundcloud") scClock?.observe(seg);
        if (fresh && refreshInterval) refreshInterval(onceClock || playbackClock(seg));
        refreshYouTubeClock(stageYtKey ? stage : seg, restoring);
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
      activeStageYtId = stageYtKey;
      activeDeckKey = desiredDeckKey;
      activeFallbackMeta = null;
      const clock = onceClock || playbackClock(programmeSlot(seg));
      startMeterLoop();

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
      } else if (route?.checkApple) {
        // An existing MusicKit grant may need restoring on a fresh page.
        // Configuration checks consent but never requests it.
        activeSource = null;
        stopVoice();
        stopTrackDecks();
        appleCheckedFor = seg.id;
        const resume = () => {
          if (seq === mySeq && tuned && activeSegId === seg.id) window.RadioPlayer.reselect();
        };
        ensureMusicKitConfigured().then(resume, resume);
      } else if (route?.signal) {
        activeSource = "station";
        playStationSignal(clock, mySeq, route.once);
      } else if (directUrl) {
        activeSource = route?.substitute ? "station" : tr.source || "local";
        playDirectAudio(directUrl, clock, mySeq, route);
      } else if (segHasYouTube) {
        activeSource = "youtube";
        if (ytRetry?.deferred) {
          if (ytRetry.deferred === activeRoute) delete ytRetry.deferred;
          else ytRetry = null;
        }
        if (route?.fallbackVideo) activeFallbackMeta = { segId: seg.id, videoId: tr.video, appleSong: route.appleSong };
        playYouTube(tr.video, clock, mySeq).catch(() => youtubeFailed(mySeq));
        if (route?.appleSong && capabilities.apple_music && !mkInstance) {
          ensureMusicKitConfigured().then(() => resumeAuthorizedApple(mySeq), () => {});
        }
      } else if (useSpotifyFallbackYt || useAppleFallbackYt) {
        activeSource = "youtube";
        const appleSong = useAppleFallbackYt && !useSpotifyFallbackYt ? apId : null;
        activeFallbackMeta = { segId: seg.id, videoId: fallbackYt, appleSong };
        playYouTube(fallbackYt, clock, mySeq).catch(() => useOriginalTrack(mySeq));
        if (appleSong && capabilities.apple_music && !mkInstance) {
          ensureMusicKitConfigured().then(() => resumeAuthorizedApple(mySeq), () => {});
        }
      } else if (spId) {
        activeSource = "spotify";
        playSpotify(spId, clock, mySeq, `seg:${seg.id}`, route?.primary !== false, retrySoloist);
      } else if (apId) {
        activeSource = "apple_music";
        const appleSeconds = tr?.source === "apple_music" && Number.isFinite(tr.seconds) ? tr.seconds : null;
        playAppleMusic(apId, clock, mySeq, false, appleSeconds);
      } else if (scUrl) {
        activeSource = "soundcloud";
        playSoundCloud(scUrl, clock, mySeq);
      } else if (stageYtKey && stage && stage.video) {
        activeKind = "track";
        activeSource = "youtube";
        playYouTube(stage.video, playbackClock(stage), mySeq).catch(() => youtubeFailed(mySeq));
      } else {
        activeSource = null;
        stopVoice();
        stopTrackDecks();
      }
  }
})();
