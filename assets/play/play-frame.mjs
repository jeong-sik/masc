// The machine on screen: the change stream, the frame it announces, and what
// each frame moves on the page.

const STREAM_RETRY_MS = Number(document.getElementById('play-client').dataset.retryMs);
const EVENTS_PATH = '/api/v1/play/events';
const LIVE_PATH = '/api/v1/lane-addons/live?source_kind=';
const SCREEN_PATH = '/api/v1/lane-addons/live/screen.png?source_kind=';
const SOUND_PATH = '/api/v1/lane-addons/live/sound.wav?';
const ACTIVITY_SHOWN = 8;

const canvas = el('screen');
const ctx = canvas.getContext('2d');

let viewMachine = 'dos';
let viewRevision = 0;
let since = null;
let observedActivityKey = null;
let observedIncarnation = null;
let observedMachineState = 'unobserved';
let frameTimer = null;
let frameAbort = null;
let frameRead = null;
let frameReadAgain = false;

const sound = createClipPlayer({
  toggle: el('sound-toggle'), resume: el('sound-resume'), status: el('sound-status'),
  closed: () => ended,
  fetchClip: (query, signal) => fetch(SOUND_PATH + query, { signal,
    headers: { Authorization: 'Bearer ' + token }, cache: 'no-store', credentials: 'omit' }),
});

// Whether the frame was drawn; a frame that was not says why in the status.
// The frame JSON names a PNG. The picture comes from the screen route and the
// browser decodes it (#49804). The route answers the machine's current
// screen, which can be a newer frame than this JSON; it is drawn as it is.
// Both steps wait, so nothing is painted once current() says this read's view
// has moved on.
async function draw(screen, watched, signal, current) {
  if (!screen || screen.format !== 'png') {
    setStatus('frame', '이 화면 형식은 아직 그릴 수 없습니다');
    return false;
  }
  let picture;
  try {
    const response = await fetch(SCREEN_PATH + watched + '_capture', { signal,
      headers: { Authorization: 'Bearer ' + token }, cache: 'no-store', credentials: 'omit' });
    if (!response.ok) throw new Error('screen ' + response.status);
    const body = await response.blob();
    if (body.type !== 'image/png') throw new Error('screen is not image/png');
    picture = await createImageBitmap(body);
  } catch (_) {
    if (current()) setStatus('frame', '화면을 읽지 못했습니다. 다시 읽고 있습니다.');
    return false;
  }
  try {
    if (!current()) return false;
    if (canvas.width !== picture.width || canvas.height !== picture.height) {
      canvas.width = picture.width;
      canvas.height = picture.height;
    }
    ctx.drawImage(picture, 0, 0);
    return true;
  } finally { picture.close(); }
}

function renderActivity(activity) {
  const list = el('activity');
  list.replaceChildren();
  for (const entry of activity.slice(0, ACTIVITY_SHOWN)) {
    const item = document.createElement('li');
    item.textContent = entry.who + ' · ' + entry.action;
    list.append(item);
  }
}

function stopFrames() {
  if (frameAbort) frameAbort.abort();
  sound.stop();
  if (frameTimer !== null) clearTimeout(frameTimer);
  frameTimer = null;
  frameRead = null;
  frameReadAgain = false;
  frameSeatRequest = null;
  framePadRequest = null;
  const participants = participantsRead;
  participantsRead = null;
  participants?.abort.abort();
}

// Only transport/read failures reconnect. An idle healthy stream sends no GETs.
function observationReadFailed() {
  if (ended || authRejected || disconnecting || frameTimer !== null) return;
  setStatus('connection', '상태를 읽지 못했습니다. 관측 연결을 다시 열고 있습니다.');
  frameTimer = setTimeout(() => { frameTimer = null; restartFrames(); }, STREAM_RETRY_MS);
}

function refreshObservedFrame(revision, abort) {
  if (frameRead !== null) { frameReadAgain = true; return; }
  const request = {};
  frameRead = request;
  void readFrame(revision, abort.signal).catch(() => {
    if (!abort.signal.aborted && revision === viewRevision) observationReadFailed();
  }).finally(() => {
    if (frameRead !== request) return;
    frameRead = null;
    if (!abort.signal.aborted && revision === viewRevision && frameReadAgain) {
      frameReadAgain = false;
      refreshObservedFrame(revision, abort);
    }
  });
}

function observed(change, revision, abort, keeper) {
  if (ended || abort.signal.aborted || revision !== viewRevision) return;
  switch (change) {
    case 'snapshot':
      since = null;
      refreshRoom();
      refreshParticipants();
      refreshFrameSeat(revision, abort.signal, true);
      refreshObservedFrame(revision, abort);
      break;
    case 'machine': refreshObservedFrame(revision, abort); break;
    case 'seats':
      refreshFrameSeat(revision, abort.signal, true);
      refreshParticipants();
      break;
    case 'room': refreshRoom(); break;
    case 'keeper':
      if (typeof keeper !== 'string' || keeper.length === 0) throw new Error('invalid Play keeper');
      refreshParticipants();
      if (controller === keeper || frameSeatRequest !== null)
        refreshFrameSeat(revision, abort.signal, false, false, keeper);
      break;
    default: throw new Error('invalid Play observation');
  }
}

async function observe(revision, abort) {
  const current = () => !ended && !abort.signal.aborted && revision === viewRevision;
  const query = new URLSearchParams({ machine:viewMachine });
  if (documentId !== null && !retainedDeparture) query.set('client_id', roomClient);
  try {
    const response = await fetch(EVENTS_PATH + '?' + query, {
      headers:{ Authorization:'Bearer ' + token, Accept:'text/event-stream' },
      credentials:'omit', cache:'no-store', signal:abort.signal
    });
    if (!current()) return;
    if (response.status === 401 || response.status === 403) {
      authRejected = true;
      stopFrames();
      end(AUTH_ENDED_MESSAGE, { terminalAuth:true });
      return;
    }
    if (!isSseResponse(response)) throw new Error('Play stream unavailable');
    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    const parse = createSseParser((event, data) => {
      if (!current()) return;
      if (event === 'unavailable') throw new Error('Play observation unavailable');
      if (event === 'play') {
        const change = JSON.parse(data);
        observed(change.change, revision, abort, change.keeper);
      }
    });
    try {
      while (current()) {
        const { done, value } = await reader.read();
        if (done) throw new Error('Play stream closed');
        parse(decoder.decode(value, { stream:true }));
      }
    } finally { void reader.cancel().catch(() => {}); }
  } catch (_) { if (current()) observationReadFailed(); }
}

function restartFrames() {
  stopFrames();
  if (ended || authRejected || departureConfirmed) return;
  const abort = new AbortController();
  frameAbort = abort;
  void observe(viewRevision, abort);
}

async function readFrame(revision, signal) {
  if (ended || signal.aborted || revision !== viewRevision) return;
  const watched = viewMachine;
  const query = since === null ? '' : '&since=' + since.count + '&incarnation=' + encodeURIComponent(since.incarnation);
  const r = await api('GET', LIVE_PATH + watched + '_capture' + query, undefined, signal);
  if (ended || signal.aborted || revision !== viewRevision) return;
  if (r.status !== 200 || !r.json) {
    setStatus('connection', '연결이 잠시 끊겼습니다. 다시 시도하고 있습니다.');
    observationReadFailed();
  } else {
    setStatus('connection', '');
    const live = r.json;
    if (!validLive(live)) {
      observationReadFailed();
      return;
    }
    let seatAuthorityChanged = false;
    let drawing = null;
    if (live.state === 'no_machine') {
      since = null;
      if (watched === 'dos') {
        if (observedMachineState !== 'absent' || observedIncarnation !== null || machine) {
          retireSeatRead();
          seatAuthorityChanged = true;
        }
        observedIncarnation = null;
        observedMachineState = 'absent';
        retirePadRead();
        machineObservationRevision += 1;
        machine = false;
        controller = null;
        whoseTurn = null;
        moveAllowed = false;
        seatSavesName = null;
      }
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      setStatus('frame', '지금 켜진 게임이 없습니다.');
      renderTurn();
      if (watched === 'dos') showPad(null, []);
    } else if (live.state === 'changed') {
      if (watched === 'dos') {
        observedMachineState = 'present';
        if (observedIncarnation !== live.incarnation) {
          retireSeatRead();
          seatAuthorityChanged = true;
          controllerError = '게임이 바뀌어 자리 정보를 다시 확인하고 있습니다.';
          renderTurn();
          observedIncarnation = live.incarnation;
          retirePadRead();
          showPad(undefined, []);
        }
      }
      // Reading and decoding the picture wait; the seat and activity below
      // do not wait for them. The clip follows with its own read and never
      // holds the picture back.
      drawing = draw(live.screen, watched, signal,
        () => !ended && !signal.aborted && revision === viewRevision);
      sound.followFrame(watched, live, signal);
    }
    const activity = live.activity || [];
    renderActivity(activity);
    // Machine activity prompts a seat read; failed reads remain pending.
    // Opening the handoff selector refreshes participants independently.
    const key = activity.length === 0 ? '' : JSON.stringify(activity[0]) + '#' + activity.length;
    // Session changes can happen in another tab without any machine activity.
    // Keep observing participation even with a free controller or MSX selected.
    const activityChanged = watched === 'dos' && key !== observedActivityKey
      && (observedActivityKey !== null || key !== '');
    if (watched === 'dos') observedActivityKey = key;
    if (activityChanged || seatAuthorityChanged)
      refreshFrameSeat(revision, signal, activityChanged || seatAuthorityChanged, seatAuthorityChanged);
    if (watched === 'dos') refreshFramePad(revision, signal);
    if (drawing === null) return;
    const drawn = await drawing;
    if (ended || signal.aborted || revision !== viewRevision) return;
    if (drawn) {
      since = { count: live.change_count, incarnation: live.incarnation };
      setStatus('frame', '');
    } else observationReadFailed();
  }
}
