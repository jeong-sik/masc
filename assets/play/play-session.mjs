// The invitation this tab holds, what the page may still do with it, and the
// two ways it asks the server: [api] for a read, [mutate] for a write whose
// receipt outlives the page.

const SESSION_PATH = '/api/v1/play/session';

const SESSION_KEY = 'masc.play.invite';
const PENDING_KEY = 'masc.play.pending';
const DOCUMENT_KEY = 'masc.play.document';
const DEPARTURE_KEY = 'masc.play.departure';

function operationId() {
  return [...crypto.getRandomValues(new Uint8Array(16))].map(byte => byte.toString(16).padStart(2, '0')).join('');
}

let retainedDeparture = false;
let documentId = null;
const invitation = location.hash.slice(1);
let token = invitation;
let invitationConflict = false;
let unsettled = false;
try {
  const retained = sessionStorage.getItem(SESSION_KEY) || '';
  if (retained !== '') {
    token = retained;
    retainedDeparture = sessionStorage.getItem(DEPARTURE_KEY) === 'pending';
    invitationConflict = invitation !== '' && invitation !== retained;
  } else if (token !== '') {
    sessionStorage.setItem(SESSION_KEY, token);
    if (sessionStorage.getItem(DEPARTURE_KEY) !== null) sessionStorage.removeItem(DEPARTURE_KEY);
  }
  unsettled = token !== '' && sessionStorage.getItem(PENDING_KEY) !== null;
  if (token !== '') {
    const identity = operationId();
    sessionStorage.setItem(DOCUMENT_KEY, identity);
    documentId = identity;
  }
} catch (_) { /* Without durable operation receipts, this page only observes. */ }
history.replaceState(null, '', location.pathname + location.search);

// Opening an invitation again in this tab can be only a fragment navigation.
// Re-enter initialization after disconnect or for the same invitation. A new
// identity must not abandon a still-valid controller held by this connection.
window.addEventListener('hashchange', () => {
  const invitation = location.hash.slice(1);
  if (invitation === '') return;
  if (!ended && invitation !== token) {
    history.replaceState(null, '', location.pathname + location.search);
    setStatus('invitation', '새 초대를 열려면 현재 연결을 먼저 끊은 뒤 새 초대 링크를 다시 열어 주세요.');
    return;
  }
  location.reload();
});
// Restoring a document also restores its old JS heap. A newer document in
// this tab may have dispatched a write or changed the retained identity.
window.addEventListener('pageshow', event => { if (event.persisted) location.reload(); });

const el = (id) => document.getElementById(id);

let ended = false;
let authRejected = false;
let disconnecting = false;
let connected = null;
let departureConfirmed = false;
// Only opening the invitation explicitly asks to rejoin a departed seat.
// A reload may retain the bearer after confirmed departure if cleanup failed.
let initialConnectIntent = invitation !== '' && !invitationConflict;
let connecting = Promise.resolve();

const statusMessages = new Map();
const UNKNOWN_MESSAGE = '전송 결과를 확인하지 못해 초대 연결을 유지했습니다. 추가 입력과 연결 끊기를 멈췄습니다. 운영자에게 초대 회수를 요청한 뒤 새 링크를 새 탭에서 열어 주세요.';
const AUTH_ENDED_MESSAGE = '초대가 끝났거나 회수되었습니다. 운영자에게 새 링크를 받아 주세요.';
if (unsettled) setStatus('action', UNKNOWN_MESSAGE);
if (token !== '' && documentId === null) setStatus('storage', '탭 저장소를 사용할 수 없어 관전만 할 수 있습니다. 입력과 연결 끊기는 저장소를 허용한 뒤 새로고침해 주세요.');
if (invitationConflict) setStatus('invitation', '새 초대를 열려면 현재 연결을 먼저 끊은 뒤 새 초대 링크를 다시 열어 주세요.');
function setStatus(source, text) {
  if (text === '') statusMessages.delete(source);
  else statusMessages.set(source, text);
  el('status').textContent = [...statusMessages.values()].join(' ');
}

function setControlsEnabled(enabled, { targetSelection = enabled } = {}) {
  enabled = enabled && !authRejected;
  targetSelection = targetSelection && !authRejected;
  for (const node of document.querySelectorAll('#game-controls button, #game-controls input, #game-controls select')) {
    node.disabled = node.id === 'pass-to' ? !targetSelection : !enabled;
  }
  el('game-controls').hidden = viewMachine !== 'dos';
  el('machine-view').disabled = ended || authRejected || disconnecting;
  el('leave').disabled = ended || disconnecting;
  setRoomControls();
}

function documentCurrent() {
  return token !== '' && documentId !== null && sessionStorage.getItem(SESSION_KEY) === token
    && sessionStorage.getItem(DOCUMENT_KEY) === documentId;
}

function connectionSettled() {
  try {
    const pending = sessionStorage.getItem(PENDING_KEY);
    if (!documentCurrent()) {
      unsettled = true;
      setStatus('connection', '이 탭의 연결 정보가 바뀌었습니다. 페이지를 새로고침해 주세요.');
    }
    if (pending !== null) unsettled = true;
    if (unsettled) {
      setControlsEnabled(false);
      setStatus('action', UNKNOWN_MESSAGE);
      return false;
    }
    return true;
  } catch (_) {
    setControlsEnabled(false);
    setStatus('action', '브라우저에 연결 상태를 저장하지 못해 입력을 보내지 않았습니다. 이 사이트의 탭 저장소를 허용해 주세요.');
    return false;
  }
}

function end(text, { terminalAuth = false } = {}) {
  if (ended || !settleChatReceipt()) return;
  if (pendingChat !== null) {
    el('room-status').textContent = '대화 전송 결과가 확인되지 않아 초대와 전송 기록을 유지했습니다.';
    setControlsEnabled(false);
    return;
  }
  initialConnectIntent = false;
  const observationOnly = terminalAuth && documentId === null && !unsettled;
  // Check storage at the forget boundary too, including authentication
  // failures delivered to a restored document with an older cached state.
  if (!observationOnly && token !== '' && (!connectionSettled() || !roomConnectionCurrent(true))) return;
  if (!observationOnly && token !== '') {
    try {
      // The saved room draft also contains this bearer. Remove it first and
      // advance our CAS even if removing the invitation then fails.
      sessionStorage.removeItem(ROOM_DRAFT_KEY);
      roomDraftVersion = null;
      sessionStorage.removeItem(ROOM_CLIENTS_KEY);
      sessionStorage.removeItem(SESSION_KEY);
    } catch (_) {
      setStatus('disconnect', '탭에 저장된 초대 연결을 지우지 못했습니다. 연결 끊기를 다시 눌러 주세요.');
      setControlsEnabled(false);
      return;
    }
  }
  ended = true;
  // A stalled live read, and the seat or pad reads linked to its signal,
  // would otherwise stay open after the page says it has disconnected.
  stopFrames();
  sound.off();
  el('sound-toggle').disabled = true;
  if (!observationOnly) {
    try { sessionStorage.removeItem(DEPARTURE_KEY); sessionStorage.removeItem(DOCUMENT_KEY); } catch (_) { /* No bearer remains in storage. */ }
  }
  token = '';
  setStatus('disconnect', '');
  setStatus('invitation', '');
  setControlsEnabled(false);
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  el('turn').className = '';
  el('turn').textContent = text;
}

async function api(method, path, body, signal, current = () => true) {
  if (authRejected) return { status:401, json:null };
  const init = { method, headers: { Authorization: 'Bearer ' + token }, cache: 'no-store', credentials: 'omit' };
  if (signal) init.signal = signal;
  if (body !== undefined) {
    init.headers['Content-Type'] = 'application/json';
    init.body = JSON.stringify(body);
  }
  let response;
  try { response = await fetch(path, init); }
  catch (error) {
    if (method === 'GET' && !signal?.aborted) observationReadFailed();
    throw error;
  }
  let json = null;
  try { json = await response.json(); } catch (_) { json = null; }
  if (signal?.aborted) throw signal.reason;
  if (!current()) return { status:0, json:null };
  if (method === 'GET' && (response.status >= 500 || json === null)) observationReadFailed();
  // Authentication/read failures do not settle an earlier admitted write.
  if (response.status === 401 || response.status === 403) {
    authRejected = true;
    stopFrames();
    setControlsEnabled(false);
    if (!unsettled) end(AUTH_ENDED_MESSAGE, { terminalAuth:true });
  }
  return { status: response.status, json };
}

function participationClosed() {
  return connected === false && !initialConnectIntent;
}

async function mutate(path, body) {
  if (!connectionSettled()) return null;
  let pending;
  try {
    // Persist before dispatch: closing/reloading the document can lose its
    // response while the authenticated server operation is still pending.
    pending = JSON.stringify({ token, operation: operationId() });
    sessionStorage.setItem(PENDING_KEY, pending);
  } catch (_) {
    setStatus('action', '브라우저에 연결 상태를 저장하지 못해 입력을 보내지 않았습니다. 이 사이트의 탭 저장소를 허용해 주세요.');
    return null;
  }
  unsettled = true;
  setControlsEnabled(false);
  let authEnded = false;
  try {
    const r = await api('POST', path, body);
    const success = r.status >= 200 && r.status < 300 && r.json?.ok === true;
    // The request reader rejects an oversized body before route dispatch and
    // may answer text/plain. This response proves no mutation was admitted.
    const refusal = r.status === 413 || r.status === 429 || (r.status >= 400 && r.status < 600 && r.json &&
      (r.json.ok === false || typeof r.json.auth_error_code === 'string' ||
       (typeof r.json.code === 'string' && typeof r.json.error === 'string')));
    if (!success && !refusal) throw new Error('unconfirmed operation response');
    // A 401/403 refusal comes before any route changes state, so it ends this
    // bearer even when the acknowledgement below cannot reach storage.
    authEnded = refusal && (r.status === 401 || r.status === 403);
    // Only this operation's terminal response clears its marker. Seat/frame
    // reads are not ordered behind it, and cannot acknowledge it instead.
    if (!documentCurrent() || sessionStorage.getItem(PENDING_KEY) !== pending)
      throw new Error('connection or operation changed before acknowledgement');
    sessionStorage.removeItem(PENDING_KEY);
    unsettled = false;
    // This write's own 401/403, or a read rejected while it was in flight,
    // deferred the terminal cleanup until the marker above was cleared.
    if (authRejected) end(AUTH_ENDED_MESSAGE);
    return r;
  } catch (_) {
    // Without this the marker stays set, every later 401 read is skipped as
    // unsettled, and the rejected bearer polls forever.
    if (authEnded) { end(AUTH_ENDED_MESSAGE, { terminalAuth:true }); return null; }
    setStatus('action', UNKNOWN_MESSAGE);
    return null;
  }
}

// An abort of its own that also ends with [signal].
function linkedAbort(signal) {
  const abort = new AbortController();
  const cancel = () => {
    signal.removeEventListener('abort', cancel);
    abort.abort();
  };
  signal.addEventListener('abort', cancel, { once:true });
  if (signal.aborted) cancel();
  return { signal: abort.signal, cancel, unlink: () => signal.removeEventListener('abort', cancel) };
}
