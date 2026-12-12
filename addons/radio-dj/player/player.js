const elements = Object.fromEntries(
  ['title', 'status', 'join', 'segment', 'track', 'player', 'authorize', 'play', 'pause', 'source']
    .map(id => [id, document.getElementById(id)]),
);
const session = location.hash.slice(1);
const client = crypto.randomUUID();
const scripts = new Map();
const terminal = {
  completed: '방송이 끝났습니다.',
  stopped: '방송을 중단했습니다.',
  failed: '플레이어에서 방송을 이어갈 수 없었습니다.',
  interrupted: '방송이 중단됐습니다.',
  receipt_unavailable: '방송 상태를 확인할 수 없습니다.',
};
let active = null;
let connected = false;
let connection = 0;
let musicKit = null;
let appleActions = Promise.resolve();
const bar = createPlaybar(request);

async function request(path, body) {
  const headers = { 'X-Radio-Session': session, 'X-Radio-Client': client };
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const response = await fetch(path, {
    method: body === undefined ? 'GET' : 'POST',
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(4000),
  });
  if (!response.ok) throw new Error((await response.json()).error);
  return response.json();
}

function loadScript(url) {
  if (!scripts.has(url)) {
    const loaded = new Promise((resolve, reject) => {
      const script = document.createElement('script');
      script.src = url;
      script.onload = resolve;
      script.onerror = () => reject(new Error('provider_script_unavailable'));
      document.head.append(script);
    });
    scripts.set(url, loaded);
    void loaded.catch(() => scripts.delete(url));
  }
  return scripts.get(url);
}

function closeTrack(track) {
  if (!track.closed) {
    track.closed = true;
    // If the SDK never confirms shutdown, release the lease and report an
    // uncertain outcome. Never advance the show from a timer.
    let timer;
    const unconfirmed = new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error('provider_stop_unconfirmed')), track.lease_ms);
    });
    track.closePromise = Promise.race([Promise.resolve().then(() => track.stop?.()), unconfirmed])
      .finally(() => clearTimeout(timer));
  }
  return track.closePromise;
}

async function finishTrack(track, outcome) {
  if (track.closed || active !== track) return;
  const generation = connection;
  await closeTrack(track);
  // Deliver any already-observed playback state before settling this segment.
  if (track.playing) await (outcome === 'ended' ? track.playing : track.playing.catch(() => {}));
  if (generation !== connection || active !== track) return;
  await request('/event', { index: track.index, event: outcome });
  if (generation === connection && active === track) elements.segment.hidden = true;
  // Keep the settled index until a different segment is offered.
}

function onPlayerEvent(track, name) {
  if (track.closed || active !== track) return;
  if (name === 'playing') {
    if (track.pauseWhenHidden && (document.hidden || track.inView === false)) {
      track.pauseWhenHidden();
      return;
    }
    if (track.reported === 'playing') return;
    track.reported = 'playing';
    elements.status.textContent = '재생 중입니다.';
    track.playing = (track.playing ?? Promise.resolve())
      .then(() => request('/event', { index: track.index, event: 'playing' }));
    void track.playing.catch(() => { if (active === track && !track.closed) void lostConnection(); });
  } else if (name === 'paused') {
    if (!track.playing || track.reported === 'paused') return;
    track.reported = 'paused';
    elements.status.textContent = '일시정지됐습니다.';
    track.playing = track.playing.then(() => request('/event', { index: track.index, event: 'paused' }));
    void track.playing.catch(() => { if (active === track && !track.closed) void lostConnection(); });
  } else if (name !== 'ended' || track.playing) {
    handle(() => finishTrack(track, name));
  }
}

async function showYouTube(track) {
  if (!window.YT?.Player) {
    const signal = AbortSignal.timeout(20000);
    const ready = new Promise((resolve, reject) => {
      window.onYouTubeIframeAPIReady = resolve;
      signal.addEventListener('abort', () => reject(signal.reason), { once: true });
    });
    await Promise.all([loadScript('https://www.youtube.com/iframe_api'), ready]);
  }
  if (track.closed || active !== track) return;
  track.inView = false;
  const wrap = document.createElement('div');
  elements.player.replaceChildren(wrap);
  const video = new YT.Player(wrap, {
    videoId: track.id,
    playerVars: { origin: location.origin, playsinline: 1 },
    events: {
      onReady: ({ target }) => {
        if (track.closed) return;
        visibility.observe(target.getIframe());
        elements.status.textContent = 'YouTube 플레이어에서 재생을 눌러 주세요.';
      },
      onStateChange: ({ data }) => {
        if (data === YT.PlayerState.PLAYING) onPlayerEvent(track, 'playing');
        if (data === YT.PlayerState.PAUSED) onPlayerEvent(track, 'paused');
        if (data === YT.PlayerState.ENDED) onPlayerEvent(track, 'ended');
      },
      onError: () => onPlayerEvent(track, 'failed'),
    },
  });
  const visibility = new IntersectionObserver(entries => {
    track.inView = entries.at(-1).intersectionRatio >= 0.5;
    if (!track.inView && track.reported === 'playing' && !track.closed) {
      video.pauseVideo();
    }
  }, { threshold: 0.5 });
  track.pauseWhenHidden = () => video.pauseVideo();
  track.stop = () => {
    visibility.disconnect();
    video.destroy();
  };
}

async function loadMusicKit() {
  if (window.MusicKit) return;
  const signal = AbortSignal.timeout(15000);
  const ready = new Promise((resolve, reject) => {
    document.addEventListener('musickitloaded', resolve, { once: true, signal });
    signal.addEventListener('abort', () => reject(signal.reason), { once: true });
  });
  await Promise.race([
    ready,
    loadScript('https://js-cdn.music.apple.com/musickit/v3/musickit.js').then(() => window.MusicKit ?? ready),
  ]);
}

function appleAction(action) {
  const next = appleActions.then(action);
  appleActions = next.catch(() => {});
  return next;
}

async function showAppleMusic(track) {
  const { developer_token: developerToken } = await request('/apple-token');
  await loadMusicKit();
  if (track.closed || active !== track) return;
  if (!musicKit) {
    musicKit = Promise.resolve()
      .then(() => MusicKit.configure({ developerToken, app: { name: 'Keeper Radio DJ', build: '1.0' } }))
      .then(() => MusicKit.getInstance())
      .catch(error => {
        musicKit = null;
        throw error;
      });
  }
  const music = await musicKit;
  if (track.closed || active !== track) return;
  const { playbackStateDidChange, mediaPlaybackError } = MusicKit.Events;
  const onStateChange = ({ state }) => {
    const { playing, paused, ended, completed } = MusicKit.PlaybackStates;
    if (state === playing) onPlayerEvent(track, 'playing');
    if (state === paused) onPlayerEvent(track, 'paused');
    if (state === ended || state === completed) onPlayerEvent(track, 'ended');
  };
  const onError = () => onPlayerEvent(track, 'failed');
  track.stop = () => {
    music.removeEventListener(playbackStateDidChange, onStateChange);
    if (mediaPlaybackError) music.removeEventListener(mediaPlaybackError, onError);
    return appleAction(() => music.stop());
  };
  music.addEventListener(playbackStateDidChange, onStateChange);
  if (mediaPlaybackError) music.addEventListener(mediaPlaybackError, onError);

  const onCurrentTrack = action => appleAction(() => {
    if (active === track && !track.closed) return action();
  });
  async function queueSong() {
    await onCurrentTrack(() => music.setQueue({ url: track.url }));
    if (track.closed || active !== track) return;
    elements.authorize.hidden = true;
    elements.play.hidden = false;
    elements.pause.hidden = false;
    elements.play.onclick = () => { void onCurrentTrack(() => music.play()).catch(onError); };
    elements.pause.onclick = () => { void onCurrentTrack(() => music.pause()).catch(onError); };
    elements.status.textContent = 'Apple Music 곡을 준비했습니다. 재생을 눌러 주세요.';
  }

  if (music.isAuthorized) {
    await queueSong();
  } else {
    elements.status.textContent = 'Apple Music 계정을 연결해 주세요.';
    elements.authorize.hidden = false;
    elements.authorize.onclick = () => {
      elements.authorize.disabled = true;
      void music.authorize().then(queueSong).catch(() => {
        if (active === track && !track.closed) elements.status.textContent = 'Apple Music 계정과 구독 상태를 확인해 주세요.';
      }).finally(() => { elements.authorize.disabled = false; });
    };
  }
}

function showTrack(segment) {
  const track = { ...segment, closed: false, playing: null, stop: null };
  active = track;
  elements.segment.hidden = false;
  elements.track.textContent = segment.title;
  elements.source.href = segment.url;
  elements.source.textContent = segment.provider === 'youtube' ? 'YouTube에서 열기' : 'Apple Music에서 열기';
  elements.authorize.hidden = true;
  elements.play.hidden = true;
  elements.pause.hidden = true;
  elements.status.textContent = '공식 플레이어를 불러오는 중입니다.';
  const prepare = segment.provider === 'youtube' ? showYouTube : showAppleMusic;
  void prepare(track).catch(() => onPlayerEvent(track, 'failed'));
}

async function refresh(generation) {
  if (!connected || generation !== connection) return;
  try {
    const selection = bar.beginRead();
    const state = await request('/state', selection.messageId ? { message_id: selection.messageId } : undefined);
    if (generation !== connection) return;
    elements.title.textContent = state.title;
    const segment = state.segment;
    bar.show(state.playbar, selection, !!segment, !!terminal[state.phase]);
    if (!segment) {
      if (active && !active.closed) await closeTrack(active);
      active = null;
      elements.segment.hidden = true;
      const host = state.playbar.current;
      elements.status.textContent = terminal[state.phase] ?? (host
        ? (host.kind === 'music' ? '이 Mac에서 재생 중입니다.' : '이 Mac에서 멘트를 준비하거나 읽고 있습니다.')
        : '다음 순서를 기다리는 중입니다.');
      if (terminal[state.phase]) connected = false;
    } else if (segment.stopping) {
      if (active && active.index === segment.index && !active.closed) {
        const track = active;
        elements.status.textContent = '플레이어 중지를 확인하는 중입니다.';
        // Keep the listener lease live while MusicKit finishes an earlier action.
        void finishTrack(track, 'stopped').catch(() => {
          if (generation === connection && active === track) void lostConnection();
        });
      } else if (!active || active.index !== segment.index) {
        await request('/event', { index: segment.index, event: 'stopped' });
      }
    } else if (active?.index !== segment.index && !document.hidden) {
      if (active && !active.closed) await closeTrack(active);
      showTrack(segment);
    }
  } catch {
    if (generation === connection) await lostConnection();
  } finally {
    if (connected && generation === connection) setTimeout(() => refresh(generation), 900);
  }
}

async function lostConnection() {
  connected = false;
  bar.disconnect();
  const generation = ++connection;
  const interrupted = active;
  elements.segment.hidden = true;
  elements.join.hidden = false;
  elements.join.disabled = true;
  elements.status.textContent = '방송 연결을 확인해 주세요.';
  // Rejoining must wait for the previous player to confirm it stopped.
  try {
    if (interrupted) await closeTrack(interrupted);
  } catch {
    if (generation === connection) elements.status.textContent = '플레이어 중지를 확인하지 못했습니다. 청취 페이지를 닫아 주세요.';
    return;
  }
  if (generation !== connection) return;
  active = null;
  elements.join.disabled = false;
}

function handle(work) {
  void Promise.resolve().then(work).catch(lostConnection);
}

elements.join.addEventListener('click', () => handle(async () => {
  const generation = connection;
  elements.join.disabled = true;
  await request('/join', {});
  if (generation !== connection) return;
  connected = true;
  elements.join.hidden = true;
  void refresh(++connection);
}));
window.addEventListener('hashchange', () => {
  if (location.hash.slice(1) !== session) location.reload();
});
window.addEventListener('pageshow', event => {
  if (event.persisted) void lostConnection();
});
document.addEventListener('visibilitychange', () => {
  if (document.hidden && active?.reported === 'playing' && !active.closed) active.pauseWhenHidden?.();
});
window.addEventListener('pagehide', () => {
  connected = false;
  bar.disconnect();
  connection += 1;
  if (active && !active.closed) void closeTrack(active).catch(() => {});
});
