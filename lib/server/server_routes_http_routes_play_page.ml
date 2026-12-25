(** The page an invite link opens, and the seat it reads.

    [GET /play] is public: the page carries no data. It takes the bearer from
    the link's fragment, drops it from the address bar, and keeps it in
    the tab session for reload recovery. It loads nothing from elsewhere; a CSP with a fresh nonce
    lets only its own inline script and style run.

    [GET /api/v1/play/seat] answers who the bearer is and who holds the DOS
    controller; [GET /api/v1/play/participants] answers whom the controller
    can be handed to. Both need [CanPlayMachine] from a bearer. *)

open Server_auth
module Http = Http_server_eio

let seat_path = "/api/v1/play/seat"
let participants_path = "/api/v1/play/participants"
let session_path = "/api/v1/play/session"

(* The page holds a bearer, so the nonce that lets its
   script run comes from the CSPRNG draw of {!Csp_nonce}, the only maker of
   one. *)
let csp_header nonce =
  let source = Csp_nonce.source nonce in
  Printf.sprintf
    "default-src 'none'; script-src %s; style-src %s; connect-src 'self'; \
     img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    source source

let page_head =
  {play|<!doctype html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>masc · 같이 하기</title>
<style |play}

let page_style =
  {play|>
:root { color-scheme: dark; --bg:#111418; --panel:#1b2027; --ink:#e8ecf1; --dim:#9aa4b2; --mine:#2e7d4f; --line:#2c333d; }
* { box-sizing: border-box; }
body { margin:0; background:var(--bg); color:var(--ink); font:15px/1.5 system-ui, -apple-system, "Apple SD Gothic Neo", sans-serif; }
main { max-width:1120px; min-width:0; margin:0 auto; padding:12px 16px 32px; display:flex; flex-direction:column; gap:12px; overflow-wrap:anywhere; }
main > *, .row > *, #play-layout > *, #game-pane > *, #room-pane > * { min-width:0; max-width:100%; }
#play-layout { display:grid; grid-template-columns:minmax(0, 1.7fr) minmax(0, 1fr); gap:20px; }
#game-pane, #game-controls, #room-pane { display:flex; flex-direction:column; gap:12px; }
@media (max-width:800px) { #play-layout { grid-template-columns:minmax(0, 1fr); } }
#room-pane { border:1px solid var(--line); border-radius:8px; padding:12px; }
#room-messages { list-style:none; margin:0; padding:0; min-height:120px; max-height:460px; overflow:auto; }
#room-messages li { margin:0 0 14px; }
#room-messages p { margin:3px 0 0; white-space:pre-wrap; }
#room-members, #room-status, .room-meta, .room-note { font-size:13px; color:var(--dim); }
#room-members { margin:0; }
.room-meta { display:block; }
textarea { resize:vertical; min-width:0; width:100%; }
#turn { padding:10px 12px; border-radius:8px; background:var(--panel); font-weight:600; }
#turn.mine { background:var(--mine); }
#screen-wrap { background:#000; border-radius:8px; overflow:hidden; outline:none; }
#screen-wrap:focus { box-shadow: 0 0 0 2px var(--dim); }
canvas { display:block; width:100%; height:auto; image-rendering: pixelated; image-rendering: crisp-edges; }
#status { color:var(--dim); min-height:1.5em; }
#sound-status { color:var(--dim); font-size:13px; }
#agent, #agent a { color:var(--dim); font-size:13px; }
.row { display:flex; gap:8px; flex-wrap:wrap; align-items:center; }
button, input, select, textarea { font:inherit; color:var(--ink); background:var(--panel); border:1px solid var(--line); border-radius:6px; padding:8px 12px; }
button { cursor:pointer; min-width:44px; min-height:44px; }
button:disabled, input:disabled, select:disabled { opacity:.5; cursor:default; }
input { flex:1; min-width:0; }
select { flex:1 1 12em; width:0; text-overflow:ellipsis; }
#activity { margin:0; padding-left:1.2em; color:var(--dim); font-size:13px; }
h2 { font-size:13px; color:var(--dim); margin:4px 0; font-weight:600; }
[hidden] { display:none !important; }
#pad { display:flex; flex-direction:column; gap:10px; user-select:none; -webkit-user-select:none; touch-action:manipulation; container-type:inline-size; }
#pad .shoulders, #pad .body { display:flex; justify-content:space-between; align-items:center; gap:8px; }
#pad .dpad, #pad .face { flex:0 1 188px; min-width:0; aspect-ratio:1; display:grid; grid-template-columns:repeat(3, 1fr); grid-template-rows:repeat(3, 1fr); gap:4px; }
#pad .dpad button, #pad .face button { min-width:0; min-height:0; }
#pad .center { display:flex; flex-direction:column; gap:8px; }
/* The row is two 188px grids (60px cells), SELECT and START at 44px, and two
   8px gaps: 436px. A narrower pad -- a 375px phone leaves 343 -- puts SELECT
   and START under the grids, and the grids share the width. */
@container (max-width: 435px) {
  #pad .body { flex-wrap:wrap; }
  #pad .dpad, #pad .face { flex:1 1 0; max-width:188px; }
  #pad .center { order:1; flex:1 0 100%; flex-direction:row; justify-content:center; }
}
#pad button { font-size:13px; padding:4px; }
#pad [data-button="BTN_DPAD_UP"], #pad [data-button="BTN_NORTH"] { grid-column:2; grid-row:1; }
#pad [data-button="BTN_DPAD_LEFT"], #pad [data-button="BTN_WEST"] { grid-column:1; grid-row:2; }
#pad [data-button="BTN_DPAD_RIGHT"], #pad [data-button="BTN_EAST"] { grid-column:3; grid-row:2; }
#pad [data-button="BTN_DPAD_DOWN"], #pad [data-button="BTN_SOUTH"] { grid-column:2; grid-row:3; }
#pad .face button { border-radius:50%; }
</style>
</head>
<body>
<main>
  <div class="row"><strong>MASC · 같이 보기</strong>
    <select id="machine-view" aria-label="관전할 게임"><option value="dos">DOS</option><option value="msx">MSX</option></select>
    <button id="leave" type="button">연결 끊기</button></div>
  <div id="play-layout">
  <section id="game-pane" aria-label="게임 관전">
  <div id="turn">연결하는 중입니다</div>
  <div id="screen-wrap" tabindex="0" aria-label="게임 화면. 누르고 키보드로 조작합니다"><canvas id="screen" width="320" height="200"></canvas></div>
  <div class="row"><button id="sound-toggle" type="button">소리 켜기</button><button id="sound-resume" type="button" hidden>소리가 멈췄습니다 · 다시 켜기</button><span id="sound-status" role="status"></span></div>
  <div id="status"></div>
  <div id="game-controls">
  <div id="pad" hidden aria-label="masc 패드">
    <div class="shoulders"><button data-button="BTN_TL"></button><button data-button="BTN_TR"></button></div>
    <div class="body">
      <div class="dpad">
        <button data-button="BTN_DPAD_UP"></button><button data-button="BTN_DPAD_LEFT"></button>
        <button data-button="BTN_DPAD_RIGHT"></button><button data-button="BTN_DPAD_DOWN"></button>
      </div>
      <div class="center"><button data-button="BTN_SELECT"></button><button data-button="BTN_START"></button></div>
      <div class="face">
        <button data-button="BTN_NORTH"></button><button data-button="BTN_WEST"></button>
        <button data-button="BTN_EAST"></button><button data-button="BTN_SOUTH"></button>
      </div>
    </div>
  </div>
  <div class="row" id="keys">
    <button data-key="up">↑</button><button data-key="down">↓</button>
    <button data-key="left">←</button><button data-key="right">→</button>
    <button data-key="return">결정</button><button data-key="esc">취소</button>
    <button data-key="space">공백</button>
  </div>
  <div class="row">
    <input id="text" autocomplete="off" placeholder="숫자나 이름을 입력하세요">
    <button id="send-text">입력</button>
  </div>
  <div class="row">
    <select id="pass-to"></select>
    <button id="pass">차례 넘기기</button>
  </div>
  </div>
  <h2>최근 기록</h2>
  <ol id="activity"></ol>
  </section>
  <section id="room-pane" aria-label="공용 게임 대화">
    <h2>공용 게임 대화</h2>
    <p class="room-note">이 방에 보낸 말은 Keeper와 초대된 참여자 모두에게 보입니다.</p>
    <p id="room-members">참여자를 읽고 있습니다.</p>
    <div class="row"><button id="room-older" type="button" disabled>이전 대화</button><button id="room-latest" type="button" hidden>최근 대화</button></div>
    <ol id="room-messages" aria-label="대화 기록" aria-live="polite"></ol>
    <div id="room-status" role="status"></div>
    <textarea id="chat-text" rows="2" aria-label="공용 대화 입력" placeholder="함께 보는 사람에게 말을 남기세요. Enter로 전송, Shift+Enter로 줄바꿈"></textarea>
    <button id="chat-send" type="button">대화 보내기</button>
  </section>
  </div>
|play}

(* An agent that fetches the link reads this page without running its script.
   The line points it at the guide ([Server_routes_http_routes_play_guide]). *)
let agent_note =
  String.concat ""
    [ {play|  <p id="agent" lang="en">An AI agent handed this link joins by reading <a href="|play}
    ; Play_invite.agent_guide_path
    ; {play|">|play}
    ; Play_invite.agent_guide_path
    ; {play|</a>.</p>
</main>
<script |play}
    ]

let page_script =
  {play|
const STREAM_RETRY_MS = Number(document.getElementById('play-client').dataset.retryMs);
const EVENTS_PATH = '/api/v1/play/events';
const ACTIVITY_SHOWN = 8;
const LIVE_PATH = '/api/v1/lane-addons/live?source_kind=';
const SCREEN_PATH = '/api/v1/lane-addons/live/screen.png?source_kind=';
const SOUND_PATH = '/api/v1/lane-addons/live/sound.wav?';
const SEAT_PATH = '/api/v1/play/seat';
const PARTICIPANTS_PATH = '/api/v1/play/participants';
const SESSION_PATH = '/api/v1/play/session';
const PAD_PATH = '/api/v1/play/pad';
const ROOM_PATH = '/api/v1/play/room';

// A physical gamepad in the standard mapping (W3C Gamepad, "Remapping") ->
// the masc pad's buttons. Pads in any other mapping are not read.
const GAMEPAD_BUTTONS = {
  0: 'BTN_SOUTH', 1: 'BTN_EAST', 2: 'BTN_WEST', 3: 'BTN_NORTH',
  4: 'BTN_TL', 5: 'BTN_TR', 8: 'BTN_SELECT', 9: 'BTN_START',
  12: 'BTN_DPAD_UP', 13: 'BTN_DPAD_DOWN', 14: 'BTN_DPAD_LEFT', 15: 'BTN_DPAD_RIGHT'
};
const RELEASE_OPTION = '';

// Browser key -> the DOS lane's key names (masc_dos_press). Anything not
// listed and not a single character is not sent.
const KEY_NAMES = {
  ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right',
  Home: 'home', End: 'end', PageUp: 'pgup', PageDown: 'pgdn',
  Insert: 'insert', Delete: 'delete', Enter: 'return', Escape: 'esc',
  ' ': 'space', Backspace: 'backspace',
  F1: 'f1', F2: 'f2', F3: 'f3', F4: 'f4', F5: 'f5',
  F6: 'f6', F7: 'f7', F8: 'f8', F9: 'f9', F10: 'f10'
};

const SESSION_KEY = 'masc.play.invite';
const PENDING_KEY = 'masc.play.pending';
const DOCUMENT_KEY = 'masc.play.document';
const DEPARTURE_KEY = 'masc.play.departure';
let retainedDeparture = false;
function operationId() {
  return [...crypto.getRandomValues(new Uint8Array(16))].map(byte => byte.toString(16).padStart(2, '0')).join('');
}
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
const canvas = el('screen');
const ctx = canvas.getContext('2d');
let me = null;
let controller = null;
// Whose turn the server says it is, and whether it would let this guest move.
let whoseTurn = null;
let moveAllowed = false;
let controllerError = null;
let machine = false;
let since = null;
let observedActivityKey = null;
let latestSeatRequest = null;
let machineObservationRevision = 0;
let observedIncarnation = null;
let observedMachineState = 'unobserved';
let frameSeatRequest = null;
let framePadRequest = null;
let queuedInputs = 0;
let seatRefreshAfterInputs = false;
let handoffRead = null;
let participantsRead = null;
let ended = false;
let authRejected = false;
let disconnecting = false;
let connected = null;
let departureConfirmed = false;
// Only opening the invitation explicitly asks to rejoin a departed seat.
// A reload may retain the bearer after confirmed departure if cleanup failed.
let initialConnectIntent = invitation !== '' && !invitationConflict;
let connecting = Promise.resolve();
let joinInFlight = false;
let sending = Promise.resolve();
let textSending = false;
let viewMachine = 'dos';
let viewRevision = 0;
let frameTimer = null;
let frameAbort = null;
let frameRead = null;
let frameReadAgain = false;
function roomId() { return operationId(); }
// A new page gets a separate presence lease, including duplicated tabs.
const roomClient = roomId();
const roomClients = new Set([roomClient]);
let roomSending = Promise.resolve();
let roomBusy = false;
let chatSending = false;
let roomBefore = null;
let roomSnapshot = null;
let roomMessagesKey = null;
let pendingChat = null;
let settledChatRequest = null;
let roomReadAbort = null;
let roomReadRequest = null;
let roomDetached = false;
let roomDraftVersion = null;
const ROOM_DRAFT_KEY = 'masc.play.room.draft';
const ROOM_CLIENTS_KEY = 'masc.play.room.clients';
// The saves name the seat last reported (null: nothing loaded), and the one
// the pad on screen was read for (undefined: not read yet, or the last read
// failed). The pad is read again while the two differ.
let seatSavesName = null;
let padFor = undefined;
let padBound = new Set();
const gamepadHeld = new Set();
let gamepadLoop = false;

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
  soundOff();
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

function setRoomControls() {
  const closed = ended || authRejected || disconnecting || departureConfirmed || retainedDeparture || participationClosed() || roomDetached;
  el('chat-text').disabled = closed || documentId === null;
  el('chat-send').disabled = closed || documentId === null || chatSending || (!pendingChat && el('chat-text').value.trim() === '');
  el('chat-send').textContent = pendingChat ? '이전 전송 확인' : '대화 보내기';
  el('room-older').disabled = closed || roomBusy || !roomSnapshot || !roomSnapshot.has_more;
  el('room-latest').disabled = closed || roomBusy;
  el('room-latest').hidden = roomBefore === null;
}

// Public conversation remains available during an uncertain game write, but
// a restored document must not send as an identity or replace a draft that
// another document in this tab has superseded.
function roomConnectionCurrent(checkDraft = false) {
  if (ended || roomDetached) return false;
  try {
    if (documentCurrent()
        && (!checkDraft || sessionStorage.getItem(ROOM_DRAFT_KEY) === roomDraftVersion)) return true;
  } catch (_) { /* Without stored authority, preserve the existing draft. */ }
  roomDetached = true;
  el('room-status').textContent = '이 탭의 대화 또는 연결 정보를 확인하지 못했습니다. 새로고침해 주세요.';
  setRoomControls();
  return false;
}

function saveRoomDraft({ settlingRequest = null } = {}) {
  if (documentId === null) return false;
  if ((authRejected && (settlingRequest === null || settlingRequest !== settledChatRequest))
      || departureConfirmed || retainedDeparture || !roomConnectionCurrent(true)) return false;
  try {
    const saved = JSON.stringify({ token, text:el('chat-text').value, pending:pendingChat });
    sessionStorage.setItem(ROOM_DRAFT_KEY, saved);
    roomDraftVersion = saved;
    return true;
  } catch (_) {
    el('room-status').textContent = '대화 초안을 저장하지 못해 보내지 않았습니다. 이 사이트의 탭 저장소를 허용해 주세요.';
    return false;
  }
}

// Persist a definite terminal say receipt before forgetting its bearer. This
// exception to rejected-auth draft editing owns only that exact request and
// the current document/draft CAS. Storage failure keeps the receipt retryable.
function settleChatReceipt() {
  const request = settledChatRequest;
  if (request === null) return true;
  if (pendingChat !== request || !roomConnectionCurrent(true)) return false;
  pendingChat = null;
  if (!saveRoomDraft({ settlingRequest: request })) {
    pendingChat = request;
    return false;
  }
  settledChatRequest = null;
  return true;
}

function restoreRoomDraft() {
  try {
    const clients = JSON.parse(sessionStorage.getItem(ROOM_CLIENTS_KEY) || '[]');
    if (!Array.isArray(clients) || !clients.every(id => typeof id === 'string' && id !== ''))
      throw new Error('invalid saved room clients');
    for (const id of clients) roomClients.add(id);
  } catch (_) {
    // Presence cleanup is best effort; document and draft authority still
    // guard sends and atomic departure independently of this damaged ledger.
    el('room-status').textContent = '대화 접속 기록 일부를 읽지 못했습니다. 연결 끊기는 계속 사용할 수 있습니다.';
  }
  try {
    roomDraftVersion = sessionStorage.getItem(ROOM_DRAFT_KEY);
    const saved = JSON.parse(roomDraftVersion || 'null');
    if (!saved || saved.token !== token || typeof saved.text !== 'string') return;
    el('chat-text').value = saved.text;
    const p = saved.pending;
    if (p && typeof p.client_id === 'string' && typeof p.message_id === 'string'
        && typeof p.text === 'string' && (p.machine === 'msx' || p.machine === 'dos')) {
      pendingChat = p;
      roomClients.add(p.client_id);
    }
  } catch (_) { /* A malformed saved draft is not a message to send. */ }
}

function validRoom(snapshot) {
  const machine = value => value === 'msx' || value === 'dos';
  const speaker = value => value === 'keeper' || value === 'participant';
  return snapshot && typeof snapshot.viewer === 'string' && snapshot.viewer !== ''
    && typeof snapshot.has_more === 'boolean'
    && Array.isArray(snapshot.messages) && snapshot.messages.every(message =>
      Number.isSafeInteger(message.id) && message.id > 0 && Number.isFinite(message.at)
      && typeof message.who === 'string' && typeof message.text === 'string'
      && machine(message.machine) && speaker(message.speaker))
    && Array.isArray(snapshot.members) && snapshot.members.every(member =>
      typeof member.name === 'string' && Number.isFinite(member.seen_at)
      && machine(member.machine) && speaker(member.speaker));
}

function renderRoom(snapshot, showMessages = true) {
  el('room-members').textContent = snapshot.members.length === 0 ? '현재 참여한 사람이 없습니다.'
    : '참여 중 · ' + snapshot.members.map(member => member.name + ' (' + member.machine.toUpperCase() + ')').join(', ');
  if (!showMessages) return;
  roomSnapshot = snapshot;
  const messageKey = JSON.stringify([snapshot.viewer, roomBefore, snapshot.messages]);
  if (messageKey === roomMessagesKey) { setRoomControls(); return; }
  roomMessagesKey = messageKey;
  const list = el('room-messages');
  const atBottom = list.scrollHeight - list.clientHeight - list.scrollTop < 24;
  const previousTop = list.scrollTop;
  const viewportTop = list.getBoundingClientRect().top;
  const visible = atBottom ? null : [...list.children].find(item =>
    item.dataset.messageId && item.getBoundingClientRect().bottom > viewportTop);
  const anchor = visible ? { id:visible.dataset.messageId,
    offset:visible.getBoundingClientRect().top - viewportTop } : null;
  list.replaceChildren();
  for (const message of snapshot.messages) {
    const item = document.createElement('li');
    item.dataset.messageId = String(message.id);
    const meta = document.createElement('span');
    meta.className = 'room-meta';
    const mark = message.who === snapshot.viewer ? '▶' : message.speaker === 'keeper' ? '●' : '◀';
    meta.textContent = mark + ' ' + message.who + ' · ' + message.machine.toUpperCase()
      + ' · ' + new Date(message.at * 1000).toLocaleTimeString([], { hour:'2-digit', minute:'2-digit' });
    const body = document.createElement('p');
    body.textContent = message.text;
    item.append(meta, body);
    list.append(item);
  }
  if (snapshot.messages.length === 0) {
    const empty = document.createElement('li');
    empty.textContent = '아직 대화가 없습니다. 먼저 말을 걸어 보세요.';
    list.append(empty);
  }
  if (atBottom && roomBefore === null) list.scrollTop = list.scrollHeight;
  else if (anchor) {
    const retained = [...list.children].find(item => item.dataset.messageId === anchor.id);
    // Latest history rolls at 100 messages. Keep the actual row under the
    // reader; if it was evicted, begin at the oldest surviving message.
    list.scrollTop = retained ? list.scrollTop + retained.getBoundingClientRect().top
      - list.getBoundingClientRect().top - anchor.offset : 0;
  } else list.scrollTop = previousTop;
  setRoomControls();
}

function roomRequest(body) {
  const readRequest = roomReadRequest;
  const dispatch = () => {
    // Another document can replace this tab's draft before dispatch.
    // Recheck its authority at the public write boundary.
    if (ended || authRejected || disconnecting || departureConfirmed || retainedDeparture || participationClosed()) return null;
    const observationOnly = body.action === 'read' && documentId === null;
    if (!observationOnly && !roomConnectionCurrent(body.action === 'say')) return null;
    if (body.action === 'read' && readRequest !== roomReadRequest) return null;
    if (!observationOnly) {
      roomClients.add(body.client_id);
      // Record leases before dispatch so a reload without a pending chat still
      // knows every presence created by this tab when the user disconnects.
      sessionStorage.setItem(ROOM_CLIENTS_KEY, JSON.stringify([...roomClients]));
    }
    const abort = new AbortController();
    if (body.action === 'read') roomReadAbort = abort;
    // Observation has no client lease or storage ownership to renew.
    const request = observationOnly
      ? api('GET', ROOM_PATH + (body.before === undefined ? '' : '?before=' + encodeURIComponent(body.before)), undefined, abort.signal)
      : api('POST', ROOM_PATH, body, abort.signal);
    return request.finally(() => {
      if (roomReadAbort === abort) roomReadAbort = null;
    });
  };
  if (body.action === 'read') return Promise.resolve().then(dispatch);
  roomReadRequest = null;
  roomBusy = false;
  if (roomReadAbort) roomReadAbort.abort();
  roomSending = roomSending.catch(() => {}).then(dispatch);
  return roomSending;
}

function refreshRoom(replace = true) {
  if (ended || authRejected || disconnecting || departureConfirmed || retainedDeparture || participationClosed() || roomDetached) return;
  // A newer committed room change supersedes the prior observation only.
  if (roomBusy && !replace) return;
  if (roomReadAbort) roomReadAbort.abort();
  const request = {};
  roomReadRequest = request;
  roomBusy = true;
  setRoomControls();
  const before = roomBefore;
  // While reading an older page, keep it stable and renew presence separately.
  const body = { action:'read', client_id:roomClient, machine:viewMachine };
  if (before !== null) body.before = before;
  roomRequest(body).then(result => {
    if (ended || authRejected || departureConfirmed || request !== roomReadRequest || !result || (documentId !== null && !roomConnectionCurrent())) return;
    if (result.status === 200 && validRoom(result.json)) {
      renderRoom(result.json, before === roomBefore);
      if (!pendingChat) el('room-status').textContent = '';
    } else {
      el('room-status').textContent = '공용 대화를 읽지 못했습니다 (' + result.status + '). 다시 읽고 있습니다.';
      observationReadFailed();
    }
  }).catch(() => {
    if (!ended && !authRejected && !departureConfirmed && !roomDetached && request === roomReadRequest) {
      el('room-status').textContent = '공용 대화 연결이 끊겼습니다. 다시 읽고 있습니다.';
      observationReadFailed();
    }
  }).finally(() => {
    if (request !== roomReadRequest) return;
    roomBusy = false;
    setRoomControls();
  });
}

function sendChat() {
  if (documentId === null) return;
  if (settledChatRequest !== null) {
    settleChatReceipt();
    setRoomControls();
    return;
  }
  // An edited textarea is the next draft, not permission to abandon a send
  // whose outcome is still unknown. Reconcile that exact payload first.
  const text = pendingChat ? pendingChat.text : el('chat-text').value;
  if (ended || authRejected || disconnecting || departureConfirmed || retainedDeparture || participationClosed() || chatSending || text.trim() === '' || !roomConnectionCurrent(true)) return;
  if (new TextEncoder().encode(text).length > 4096) {
    el('room-status').textContent = '대화 한 번은 UTF-8 4096바이트까지 보낼 수 있습니다.';
    return;
  }
  if (!pendingChat) {
    pendingChat = { client_id:roomClient, message_id:roomId(), machine:viewMachine, text };
  } else {
    el('room-status').textContent = '이전 대화 전송을 먼저 확인합니다. 작성 중인 초안은 남겨 둡니다.';
  }
  const request = pendingChat;
  chatSending = true;
  if (!saveRoomDraft()) { chatSending = false; setRoomControls(); return; }
  setRoomControls();
  roomRequest({ action:'say', ...request }).then(result => {
    if (ended || departureConfirmed || !result || !roomConnectionCurrent(true)) return;
    if (result.status === 200 && validRoom(result.json)) {
      // Reads begun during this send cannot replace its acknowledged history.
      roomReadRequest = null;
      roomBusy = false;
      if (roomReadAbort) roomReadAbort.abort();
      settledChatRequest = request;
      if (el('chat-text').value === request.text) el('chat-text').value = '';
      roomBefore = null;
      renderRoom(result.json);
      el('room-messages').scrollTop = el('room-messages').scrollHeight;
      el('room-status').textContent = el('chat-text').value === '' ? ''
        : '이전 대화 전송을 확인했습니다. 작성 중인 초안은 따로 보낼 수 있습니다.';
    } else if (result.status >= 400 && result.status < 500) {
      settledChatRequest = request;
      el('room-status').textContent = (result.json && result.json.error) || '대화 전송이 거절되었습니다. 초안은 남겨 두었습니다.';
    } else {
      el('room-status').textContent = '전송 결과를 확인하지 못했습니다. 다시 보내면 같은 메시지를 확인합니다.';
    }
    if (!settleChatReceipt()) return;
    if (authRejected) end('초대가 끝났거나 회수되었습니다. 운영자에게 새 링크를 받아 주세요.', { terminalAuth:true });
    else saveRoomDraft();
  }).catch(() => {
    if (!ended && !departureConfirmed && !roomDetached) el('room-status').textContent = '전송 결과를 확인하지 못했습니다. 다시 보내면 같은 메시지를 확인합니다.';
  }).finally(() => {
    chatSending = false;
    setRoomControls();
  });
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

function canMove() {
  return moveAllowed && !authRejected && !retainedDeparture && viewMachine === 'dos' && documentId !== null && connected && !departureConfirmed && machine && controllerError === null && !ended && !disconnecting && !unsettled;
}

function renderTurn() {
  const turn = el('turn');
  // Choosing a target has no effect. Never transiently disable the native
  // picker when its refresh disables the actual handoff mutation button.
  const targetSelection = !retainedDeparture && viewMachine === 'dos' && documentId !== null && connected
    && !departureConfirmed && machine && !ended && !disconnecting && !unsettled;
  setControlsEnabled(canMove(), { targetSelection });
  if (departureConfirmed) {
    turn.className = '';
    turn.textContent = '조종 연결을 끊었습니다. 다시 참여하려면 초대 링크를 새로 열어 주세요.';
  } else if (!connected) {
    turn.className = '';
    turn.textContent = connected === false ? '조종 연결이 끊겨 있습니다.' : '조종 연결을 확인하고 있습니다.';
  } else if (viewMachine === 'msx') {
    turn.className = '';
    turn.textContent = 'MSX · 관전 중입니다. 공용 대화에 함께 참여할 수 있습니다.';
  } else if (!machine) {
    turn.className = '';
    turn.textContent = '지금 켜진 게임이 없습니다.';
  } else if (controllerError !== null) {
    turn.className = '';
    turn.textContent = '조종권을 확인하지 못했습니다. 다시 읽고 있습니다.';
  } else if (whoseTurn === 'nobody') {
    turn.className = '';
    turn.textContent = '조종권이 비어 있습니다. 먼저 누르는 사람이 가져갑니다.';
  } else if (whoseTurn === 'you') {
    turn.className = 'mine';
    turn.textContent = '내 차례입니다 (' + me + ')';
  } else if (whoseTurn === 'departed') {
    turn.className = '';
    turn.textContent = controller + ' 님이 떠났습니다. 먼저 누르는 사람이 이어받습니다.';
  } else {
    turn.className = '';
    turn.textContent = controller + ' 님 차례입니다';
  }
}

function renderPassTargets(participants) {
  const select = el('pass-to');
  const chosen = select.value;
  select.replaceChildren();
  for (const name of participants) {
    if (name === me) continue;
    const option = document.createElement('option');
    option.value = name;
    option.textContent = name;
    select.append(option);
  }
  const release = document.createElement('option');
  release.value = RELEASE_OPTION;
  release.textContent = '(아무에게도 주지 않고 내려놓기)';
  select.append(release);
  if ([...select.options].some((o) => o.value === chosen)) select.value = chosen;
}

// Retire the current seat read and the frame-owned read: neither may apply its
// snapshot, and their pending promises must not block later observations.
function retireSeatRead() {
  const request = latestSeatRequest;
  const frame = frameSeatRequest;
  latestSeatRequest = null;
  frameSeatRequest = null;
  frame?.cancel();
  request?.abort.abort();
}

async function refreshSeat(signal, authorityCurrent = () => true) {
  if (ended || disconnecting) return null;
  // Frame activity reads and idle participation refresh share this authority.
  // A newer read supersedes an older one and its transport.
  const previous = latestSeatRequest;
  const request = { abort: new AbortController() };
  latestSeatRequest = request;
  previous?.abort.abort();
  if (signal) {
    if (signal.aborted) request.abort.abort();
    else signal.addEventListener('abort', () => request.abort.abort(), { once:true });
  }
  const observedMachineRevision = machineObservationRevision;
  // Pending authority cannot authorize a move, even while live frames continue.
  controllerError = '자리 정보를 확인하고 있습니다.';
  renderTurn();
  const current = snapshot => latestSeatRequest === request && authorityCurrent(snapshot);
  let r;
  try {
    r = await api('GET', SEAT_PATH, undefined, request.abort.signal, current);
  } catch (_) {
    if (ended || request.abort.signal.aborted || !current()) return null;
    controllerError = '자리 정보를 읽지 못했습니다. 다시 시도하고 있습니다.';
    renderTurn();
    setStatus('seat', controllerError);
    return null;
  }
  if (ended || request.abort.signal.aborted || !current(r.json)) return null;
  // An invalidation received during this read owns a follow-up observation.
  // The older response cannot re-enable input before that observation lands.
  if (r.status !== 200 || !r.json || typeof r.json.machine !== 'boolean'
      || typeof r.json.connected !== 'boolean'
      || typeof r.json.name !== 'string'
      || !(r.json.controller === null || typeof r.json.controller === 'string')
      || !(r.json.machine ? ['nobody', 'you', 'departed', 'another'].includes(r.json.turn) : r.json.turn === null)
      || typeof r.json.can_move !== 'boolean'
      || !(r.json.controller_error === undefined || typeof r.json.controller_error === 'string')
      || !(r.json.saves_name === null || typeof r.json.saves_name === 'string')) {
    controllerError = '자리 정보를 읽지 못했습니다 (' + r.status + ')';
    renderTurn();
    setStatus('seat', controllerError);
    observationReadFailed();
    return null;
  }
  me = r.json.name;
  connected = r.json.connected;
  controllerError = r.json.controller_error ?? null;
  // Unload frames supersede machine projection, not participation authority.
  if (observedMachineRevision === machineObservationRevision) {
    controller = r.json.controller;
    whoseTurn = r.json.turn;
    moveAllowed = r.json.can_move;
    machine = r.json.machine;
    if (seatSavesName !== r.json.saves_name) retirePadRead();
    seatSavesName = r.json.saves_name;
  }
  if (participationClosed() && roomReadAbort) roomReadAbort.abort();
  setRoomControls();
  renderTurn();
  setStatus('seat', controllerError ?? '');
  // Keep explicit connect intent through transient reads and refused writes.
  // Only observed connection, successful reconnect, or ending it settles it.
  if (initialConnectIntent && controllerError === null && !disconnecting) {
    if (connected) {
      if (retainedDeparture) {
        sessionStorage.removeItem(DEPARTURE_KEY);
        retainedDeparture = false;
        setRoomControls();
        renderTurn();
      }
      initialConnectIntent = false;
    }
    else if (!joinInFlight && connectionSettled()) {
      joinInFlight = true;
      connecting = mutate(SESSION_PATH, { connected:true }).finally(() => { joinInFlight = false; });
      const joined = await connecting;
      if (!ended && joined?.status === 200 && joined.json?.ok === true && joined.json.connected === true) {
        if (retainedDeparture) sessionStorage.removeItem(DEPARTURE_KEY);
        retainedDeparture = false;
        initialConnectIntent = false;
        return refreshSeat();
      }
      // Only a settled transient refusal can request another observation.
      // Unknown writes retain their marker and cannot be retried by a read.
      if (joined?.status >= 500 && !unsettled) observationReadFailed();
    }
  }
  // Return this response's authority as well as rendering it. A concurrent
  // live response may change the shared projection before a caller resumes.
  return controllerError === null && observedMachineRevision === machineObservationRevision
    ? { name: r.json.name, machine: r.json.machine, controller: r.json.controller, connected: r.json.connected }
    : null;
}

// The handoff roster reads every credential, so a frame change does not carry
// it. A failed read keeps the previous options; pass itself is checked by the
// server against the current roster.
// Repeated invalidations share a healthy read and leave one follow-up read.
async function refreshParticipants() {
  if (ended || disconnecting) return;
  if (participantsRead !== null) { participantsRead.again = true; return participantsRead.promise; }
  const request = { abort:new AbortController(), again:false, promise:null };
  participantsRead = request;
  const current = () => participantsRead === request && !request.abort.signal.aborted;
  request.promise = (async () => {
    let r;
    try { r = await api('GET', PARTICIPANTS_PATH, undefined, request.abort.signal, current); }
    catch (_) { return; }
    if (ended || !current()) return;
    if (r.status !== 200 || !r.json || !Array.isArray(r.json.participants)
        || !r.json.participants.every(name => typeof name === 'string')) { observationReadFailed(); return; }
    renderPassTargets(r.json.participants);
  })().finally(() => {
    if (participantsRead !== request) return;
    participantsRead = null;
    if (request.again && !ended && !disconnecting) void refreshParticipants();
  });
  return request.promise;
}

// A pointer opening also focuses the select. Those events share one read of
// the seat and the roster; a later reopening still asks again even if the
// select never lost focus.
function refreshHandoffTargets() {
  if (ended || handoffRead !== null) return;
  handoffRead = Promise.all([refreshSeat(), refreshParticipants()])
    .finally(() => { handoffRead = null; });
}

function showPad(savesName, buttons) {
  const pad = el('pad');
  padFor = savesName;
  padBound = new Set(buttons.map((b) => b.button));
  for (const node of pad.querySelectorAll('button[data-button]')) {
    const binding = buttons.find((b) => b.button === node.dataset.button);
    node.hidden = binding === undefined;
    node.textContent = binding === undefined ? '' : binding.label;
    node.title = binding === undefined ? '' : binding.keys.join(' ');
  }
  pad.hidden = buttons.length === 0;
  el('keys').hidden = buttons.length !== 0;
  setStatus('pad', '');
}

// No machine, or a program with no layout: the plain keys row stays. Only
// an answer about a program settles the pad -- its layout (200) or that it
// has none (404) -- and it settles on the saves name that answer carries.
// Any other answer, or a read that throws, leaves it unsettled with the keys
// row showing, and a failed observation reconnects before reading it again.
function retirePadRead() {
  const request = framePadRequest;
  framePadRequest = null;
  request?.cancel();
}

async function syncPad(signal) {
  if (seatSavesName === padFor) return;
  if (seatSavesName === null) { showPad(null, []); return; }
  const savesName = seatSavesName;
  const incarnation = observedIncarnation;
  showPad(undefined, []);
  const r = await api('GET', PAD_PATH, undefined, signal);
  if (ended || signal?.aborted || seatSavesName === null) return;
  const named = r.json !== null && typeof r.json.saves_name === 'string' && r.json.saves_name === savesName;
  // A layout read for another program or machine cannot settle this pad.
  if (seatSavesName !== savesName || observedIncarnation !== incarnation
      || (r.json && typeof r.json.saves_name === 'string' && r.json.saves_name !== savesName)) {
    el('keys').hidden = true;
    setStatus('pad', '게임이 바뀌어 패드 배치를 다시 읽고 있습니다.');
    return;
  }
  if (r.status === 200 && named && Array.isArray(r.json.buttons)) showPad(r.json.saves_name, r.json.buttons);
  else if (r.status === 404 && named) showPad(r.json.saves_name, []);
  else {
    setStatus('pad', '패드 배치를 읽지 못했습니다 (' + r.status + '). 다시 읽고 있습니다.');
    observationReadFailed();
  }
}

// The saves name goes with the button: a program loaded since the pad was
// read is refused by the server rather than sent this layout's keys.
function padPress(button) {
  if (ended || !padBound.has(button)) return;
  send(PAD_PATH, { button, saves_name: padFor });
}

// Rising edges only, so a held button presses once.
function pollGamepads() {
  if (ended) return;
  for (const gamepad of navigator.getGamepads()) {
    if (!gamepad || gamepad.mapping !== 'standard') continue;
    for (const [index, button] of Object.entries(GAMEPAD_BUTTONS)) {
      const held = gamepad.index + ':' + index;
      const pressed = gamepad.buttons[index] !== undefined && gamepad.buttons[index].pressed;
      if (pressed && !gamepadHeld.has(held)) { gamepadHeld.add(held); padPress(button); }
      if (!pressed) gamepadHeld.delete(held);
    }
  }
  requestAnimationFrame(pollGamepads);
}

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

// Sound (RFC "The DOS and MSX viewers play the sound each move made", 5.5).
// It starts off: no AudioContext and no clip read. Only the sound button's
// click makes and resumes the context. A browser starts audio only inside a
// user gesture, and a click on the screen or a key is a move, not a request
// for sound.
const WAV_HEADER_BYTES = 44;
const WAV_FMT_CHUNK_BYTES = 16;
const WAV_FORMAT_PCM = 1;
const WAV_MONO = 1;
const WAV_BITS_PER_SAMPLE = 16;
const WAV_BYTES_PER_SAMPLE = WAV_BITS_PER_SAMPLE / 8;
// A signed 16-bit sample over this lands in [-1, 1), Web Audio's range.
const INT16_FULL_SCALE = 32768;
const SHA256_HEX = /^[0-9a-f]{64}$/;
const SOUND_FAILED = '소리를 받지 못했습니다.';
const SOUND_UNREADABLE = '소리 정보를 읽지 못했습니다.';
const SOUND_UNSUPPORTED = '이 브라우저에서는 소리를 낼 수 없습니다.';
let audio = null;
let clipNode = null;
let clipTurn = 0;
let clipRead = null;
let clipMark = null;

function hasExactly(record, keys) {
  const names = Object.keys(record).sort();
  return names.length === keys.length && names.every((name, index) => name === keys[index]);
}
function isCount(value) { return Number.isSafeInteger(value) && value >= 0; }
const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value);

// machine_live.sound is exactly off, silent with its range, or clip with its
// range and WAV. Any other shape, a missing sound included, is null, and the
// page says so.
function soundKind(sound) {
  if (!isRecord(sound)) return null;
  const ranged = () => isCount(sound.origin) && isCount(sound.first_sample) && isCount(sound.samples)
    && isCount(sound.rate) && sound.rate > 0;
  const rangeKeys = ['first_sample', 'kind', 'origin', 'rate', 'samples'];
  switch (sound.kind) {
    case 'off': return hasExactly(sound, ['kind']) ? 'off' : null;
    case 'silent': return hasExactly(sound, rangeKeys) && ranged() ? 'silent' : null;
    case 'clip': {
      const wav = sound.wav;
      return hasExactly(sound, [...rangeKeys, 'wav'].sort()) && ranged() && sound.samples > 0
        && isRecord(wav) && hasExactly(wav, ['sha256', 'uri']) && typeof wav.sha256 === 'string'
        && SHA256_HEX.test(wav.sha256) && wav.uri === 'lane-wav:' + wav.sha256 ? 'clip' : null;
    }
    default: return null;
  }
}

// The 44-byte header is read here rather than by decodeAudioData, which
// resamples to the context's rate: the clip keeps its own rate and sample
// count. Only mono 16-bit PCM whose sizes match the file is read.
function readWav(bytes) {
  if (bytes.byteLength < WAV_HEADER_BYTES) return null;
  const view = new DataView(bytes);
  const tag = at => String.fromCharCode(view.getUint8(at), view.getUint8(at + 1), view.getUint8(at + 2), view.getUint8(at + 3));
  const u16 = at => view.getUint16(at, true);
  const u32 = at => view.getUint32(at, true);
  const data = bytes.byteLength - WAV_HEADER_BYTES;
  const rate = u32(24);
  if (tag(0) !== 'RIFF' || tag(8) !== 'WAVE' || tag(12) !== 'fmt ' || tag(36) !== 'data'
      || u32(4) !== bytes.byteLength - 8 || u32(40) !== data
      || u32(16) !== WAV_FMT_CHUNK_BYTES || u16(20) !== WAV_FORMAT_PCM || u16(22) !== WAV_MONO
      || u16(34) !== WAV_BITS_PER_SAMPLE || u16(32) !== WAV_MONO * WAV_BYTES_PER_SAMPLE
      || rate === 0 || u32(28) !== rate * WAV_MONO * WAV_BYTES_PER_SAMPLE
      || data % WAV_BYTES_PER_SAMPLE !== 0) return null;
  return { rate, samples: data / WAV_BYTES_PER_SAMPLE, pcm: new DataView(bytes, WAV_HEADER_BYTES, data) };
}

function setSoundStatus(text) { el('sound-status').textContent = text; }
function followAudio(context) {
  if (audio === context) el('sound-resume').hidden = context.state === 'running';
}
function stopClip() {
  clipTurn += 1;
  if (clipRead) clipRead.abort();
  clipRead = null;
  if (clipNode) clipNode.stop();
  clipNode = null;
}
function soundOff() {
  stopClip();
  const context = audio;
  audio = null;
  clipMark = null;
  el('sound-toggle').textContent = '소리 켜기';
  el('sound-resume').hidden = true;
  setSoundStatus('');
  if (context) { context.onstatechange = null; context.close().catch(() => {}); }
}
el('sound-toggle').addEventListener('click', () => {
  if (ended) return;
  if (audio) { soundOff(); return; }
  let context;
  try { context = new AudioContext(); }
  catch (_) { setSoundStatus(SOUND_UNSUPPORTED); return; }
  audio = context;
  context.onstatechange = () => followAudio(context);
  // The label names what the next click does: a pressed state on a fixed
  // label showed no change, and a second click turned the sound off again.
  el('sound-toggle').textContent = '소리 끄기';
  setSoundStatus('');
  context.resume().then(() => followAudio(context), () => followAudio(context));
});
// A context the browser stopped is resumed only from this click.
el('sound-resume').addEventListener('click', () => {
  const context = audio;
  if (context) context.resume().then(() => followAudio(context), () => followAudio(context));
});

// The newest clip plays and stops the one before; an older read that ends
// later is dropped. Two answers leave nothing to play and nothing to report:
// 409 means the machine moved on and a newer frame is on its way, and 404
// means the mark's latest observation kept no sound (a re-observed tail can
// be silent). A mark already asked for is not asked again, so a frame read
// twice does not play twice.
function playClip(watched, live, signal) {
  const context = audio;
  const key = watched + '#' + live.incarnation + '#' + live.change_count;
  if (!context || context.state !== 'running' || clipMark === key) return;
  clipMark = key;
  if (clipRead) clipRead.abort();
  const turn = ++clipTurn;
  const reading = new AbortController();
  clipRead = reading;
  const stop = () => reading.abort();
  signal.addEventListener('abort', stop, { once:true });
  const newest = () => turn === clipTurn && audio === context;
  const query = new URLSearchParams({ source_kind: watched + '_capture',
    incarnation: live.incarnation, change_count: String(live.change_count) });
  fetch(SOUND_PATH + query, { signal: reading.signal,
    headers: { Authorization: 'Bearer ' + token }, cache: 'no-store', credentials: 'omit' })
    .then(async response => {
      if (!newest() || response.status === 409 || response.status === 404) return;
      const clip = response.ok && response.headers.get('content-type') === 'audio/wav'
        ? readWav(await response.arrayBuffer()) : null;
      if (!newest()) return;
      clipRead = null;
      if (clip === null) { setSoundStatus(SOUND_FAILED); return; }
      if (clip.samples === 0) return;
      const buffer = context.createBuffer(1, clip.samples, clip.rate);
      const channel = buffer.getChannelData(0);
      for (let index = 0; index < clip.samples; index += 1)
        channel[index] = clip.pcm.getInt16(index * WAV_BYTES_PER_SAMPLE, true) / INT16_FULL_SCALE;
      const node = context.createBufferSource();
      node.buffer = buffer;
      node.connect(context.destination);
      if (clipNode) clipNode.stop();
      clipNode = node;
      node.onended = () => { if (clipNode === node) clipNode = null; };
      node.start();
    })
    .catch(() => { if (newest() && !reading.signal.aborted) setSoundStatus(SOUND_FAILED); })
    .finally(() => signal.removeEventListener('abort', stop));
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
  stopClip();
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

function refreshFramePad(revision, signal) {
  if (viewMachine !== 'dos') return;
  if (seatSavesName === padFor) return;
  if (framePadRequest !== null) return;
  // A layout has its own binding and cancellation scope. Machine replacement
  // retires it; ordinary frame invalidations preserve a healthy pending read.
  const abort = new AbortController();
  const cancel = () => {
    signal.removeEventListener('abort', cancel);
    abort.abort();
  };
  signal.addEventListener('abort', cancel, { once:true });
  if (signal.aborted) cancel();
  const request = { cancel };
  framePadRequest = request;
  void syncPad(abort.signal).catch(() => {
    if (!ended && !abort.signal.aborted && revision === viewRevision && framePadRequest === request)
      setStatus('pad', '패드 배치를 읽지 못했습니다. 다시 읽고 있습니다.');
  }).finally(() => {
    signal.removeEventListener('abort', cancel);
    if (framePadRequest === request) framePadRequest = null;
  });
}

function refreshFrameSeat(revision, signal, authorityChanged = false, machineChanged = false, keeper = null) {
  if (ended || disconnecting) return;
  // Serialized input moves the activity feed itself. A read now would mark
  // authority pending, and the next queued key would fail canMove() and be
  // dropped. The queue's drain reads authority once instead. A changed
  // machine still retires authority at once.
  if (queuedInputs !== 0 && !machineChanged) {
    seatRefreshAfterInputs = true;
    return;
  }
  if (frameSeatRequest !== null) {
    if (!machineChanged) {
      if (authorityChanged) { frameSeatRequest.again = true; frameSeatRequest.invalidated = true; }
      if (keeper !== null) frameSeatRequest.keepers.add(keeper);
      return;
    }
    const retired = frameSeatRequest;
    frameSeatRequest = null;
    retired.cancel();
  }
  const abort = new AbortController();
  const cancel = () => {
    signal.removeEventListener('abort', cancel);
    abort.abort();
  };
  signal.addEventListener('abort', cancel, { once:true });
  if (signal.aborted) cancel();
  const request = { cancel, again:false, invalidated:false, keepers:new Set() };
  frameSeatRequest = request;
  void refreshSeat(abort.signal, snapshot => {
    if (request.invalidated) return false;
    if (snapshot && request.keepers.has(snapshot.controller)) { request.again = true; return false; }
    return true;
  }).then(authority => {
    if (ended || abort.signal.aborted || revision !== viewRevision || frameSeatRequest !== request) return;
    if (authority !== null) refreshFramePad(revision, signal);
  }).catch(() => {
    if (!ended && !abort.signal.aborted && revision === viewRevision && frameSeatRequest === request)
      setStatus('seat', '자리 정보를 읽지 못했습니다. 다시 시도하고 있습니다.');
  }).finally(() => {
    signal.removeEventListener('abort', cancel);
    if (frameSeatRequest !== request) return;
    frameSeatRequest = null;
    if (request.again && !ended && !abort.signal.aborted && revision === viewRevision)
      refreshFrameSeat(revision, signal, true);
  });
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
    if (!['no_machine','changed','unchanged'].includes(live.state)
        || (live.state !== 'no_machine'
          && !(Number.isInteger(live.change_count) && live.change_count >= 0
            && typeof live.incarnation === 'string' && live.incarnation.length > 0))) {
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
      // holds the picture back. A newer frame without a clip cuts the clip
      // before it, so only the newest move sounds. A note about one frame's
      // sound gives way to the next frame's.
      drawing = draw(live.screen, watched, signal,
        () => !ended && !signal.aborted && revision === viewRevision);
      const sound = soundKind(live.sound);
      const note = el('sound-status').textContent;
      setSoundStatus(sound === null ? SOUND_UNREADABLE : note === SOUND_UNSUPPORTED ? note : '');
      if (sound === 'clip') playClip(watched, live, signal);
      else stopClip();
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

function send(path, body) {
  if (viewMachine !== 'dos') return Promise.resolve(null);
  const inputView = viewRevision;
  queuedInputs += 1;
  sending = sending.then(async () => {
    if (inputView !== viewRevision || !canMove()) return null;
    const r = await mutate(path, body);
    if (ended || r === null) return null;
    const applied = r.status >= 200 && r.status < 300 && r.json && r.json.ok === true;
    if (!applied) setStatus('action', (r.json && (r.json.message || r.json.error)) || ('요청이 거절되었습니다 (' + r.status + ')'));
    else setStatus('action', '');
    // Defer our projection refresh until serialized input drains. Otherwise
    // its pending-authority state would silently discard the next queued key.
    seatRefreshAfterInputs = true;
    return applied ? r.json : null;
  }).catch(() => {
    setStatus('action', '요청 뒤 화면을 갱신하지 못했습니다. 다시 읽고 있습니다.');
    return null;
  }).finally(() => {
    queuedInputs -= 1;
    if (queuedInputs !== 0 || !seatRefreshAfterInputs) return;
    seatRefreshAfterInputs = false;
    // The write receipt settles input even if its follow-up projection stalls.
    if (!ended && !disconnecting) refreshSeat().catch(() => {
      if (!ended && !disconnecting)
        setStatus('seat', '요청 뒤 자리 정보를 읽지 못했습니다. 다시 읽고 있습니다.');
    });
  });
  return sending;
}

async function disconnect() {
  if (ended || disconnecting || !roomConnectionCurrent(true)) return;
  if (authRejected) {
    end('초대가 끝났거나 회수되었습니다. 운영자에게 새 링크를 받아 주세요.');
    return;
  }
  if (pendingChat !== null) {
    el('room-status').textContent = '대화 전송 결과를 확인한 뒤 연결을 끊을 수 있습니다. 이전 전송 확인을 눌러 같은 메시지를 확인해 주세요.';
    setRoomControls();
    return;
  }
  disconnecting = true;
  if (roomReadAbort) roomReadAbort.abort();
  initialConnectIntent = false;
  retireSeatRead();
  setControlsEnabled(false);
  setStatus('disconnect', '조종권을 확인하고 연결을 끊고 있습니다.');
  try {
    // A previously admitted move can acquire a formerly free controller.
    // Drain it before observing/releasing our seat, and admit no new moves.
    await connecting;
    await sending;
    await roomSending.catch(() => {});
    if (ended) return;
    if (unsettled) {
      setStatus('disconnect', '');
      setStatus('action', UNKNOWN_MESSAGE);
      return;
    }
    // Record intent before the server mutation. A crash or failed deletion
    // must not make an ordinary reload renew room presence after departure.
    sessionStorage.setItem(DEPARTURE_KEY, 'pending');
    retainedDeparture = true;
    const r = await mutate(SESSION_PATH, { connected:false });
    if (ended) return;
    if (r === null) { setStatus('disconnect', ''); return; }
    if (!(r.status >= 200 && r.status < 300 && r.json?.ok === true && r.json.connected === false)) {
      sessionStorage.removeItem(DEPARTURE_KEY);
      retainedDeparture = false;
      setStatus('disconnect', '서버의 연결 종료를 확인하지 못했습니다. 초대 연결을 유지했으니 다시 연결 끊기를 눌러 주세요.');
      return;
    }
    connected = false;
    departureConfirmed = true;
    // Presence cleanup is best effort and cannot delay a confirmed departure.
    // api captures this bearer synchronously before local storage is removed.
    for (const client_id of roomClients)
      void api('POST', ROOM_PATH, { action:'leave', client_id, machine:viewMachine }).catch(() => {});
    end('연결을 끊었습니다. 다시 들어오려면 받은 초대 링크를 열어 주세요.');
  } catch (_) {
    if (!ended) setStatus('disconnect', '조종권 반납 결과를 확인하지 못했습니다. 초대 연결을 유지했으니 다시 연결 끊기를 눌러 주세요.');
  } finally {
    disconnecting = false;
    if (!ended) renderTurn();
  }
}

function press(key) { send('/api/v1/dos/press', { keys: [key] }); }

// An input method hands keydown what it would type, not the key cap: with the
// Korean 2-set on, the Y key arrives as 「ㅛ」 or "Process". The machine reads a
// US keyboard, so such a key is named by where it sits, as a scan code is:
// KeyY is y, and Y with Shift. A shifted digit depends on the layout and is
// left alone.
function keyAtPosition(event) {
  // Enter, Escape and the arrows have a code named like their key; Space's key is ' '.
  const code = event.code === 'Space' ? ' ' : event.code;
  if (Object.prototype.hasOwnProperty.call(KEY_NAMES, code)) return KEY_NAMES[code];
  const letter = /^Key([A-Z])$/.exec(code || '');
  if (letter) return event.shiftKey ? letter[1] : letter[1].toLowerCase();
  const digit = /^Digit([0-9])$/.exec(code || '');
  return digit && !event.shiftKey ? digit[1] : null;
}

// The 2-set hands one Hangul compatibility jamo (ㄱ U+3131 .. ㆎ U+318E) per
// key. A key outside that and outside ASCII is a layout's own character
// (AZERTY's 「é」 on the 2 key, a dead key) and has no US key to stand for.
const HANGUL_JAMO = /^[ㄱ-ㆎ]$/;

function keyName(event) {
  if (event.key === 'Tab') return event.shiftKey ? 'backtab' : 'tab';
  if (Object.prototype.hasOwnProperty.call(KEY_NAMES, event.key)) return KEY_NAMES[event.key];
  if (event.ctrlKey || event.metaKey || event.altKey) return null;
  if (/^[!-~]$/.test(event.key)) return event.key;
  return event.key === 'Process' || HANGUL_JAMO.test(event.key) ? keyAtPosition(event) : null;
}

el('screen-wrap').addEventListener('keydown', (event) => {
  const name = keyName(event);
  if (name === null || ended) return;
  // A held key repeats every few tens of milliseconds while one press can run
  // the machine for about 170 ms, so repeats would queue without end. One
  // press per key down.
  if (event.repeat) { event.preventDefault(); return; }
  event.preventDefault();
  press(name);
});
el('screen-wrap').addEventListener('click', () => el('screen-wrap').focus());
for (const button of document.querySelectorAll('#keys button')) {
  button.addEventListener('click', () => press(button.dataset.key));
}
for (const button of document.querySelectorAll('#pad button[data-button]')) {
  button.addEventListener('click', () => padPress(button.dataset.button));
}
window.addEventListener('gamepadconnected', () => {
  if (gamepadLoop) return;
  gamepadLoop = true;
  requestAnimationFrame(pollGamepads);
});
el('send-text').addEventListener('click', () => {
  const text = el('text').value;
  if (text === '' || textSending) return;
  textSending = true;
  send('/api/v1/dos/type', { text }).then(result => {
    if (!result) return;
    const count = result.data?.keys_pressed;
    const encoder = new TextEncoder();
    if (!Number.isSafeInteger(count) || count < 0 || count > encoder.encode(text).length) {
      setStatus('action', '입력된 글자 수를 확인하지 못했습니다. 초안을 유지했으니 게임 화면을 확인해 주세요.');
      return;
    }
    let bytes = 0, offset = 0;
    for (const character of text) {
      const next = bytes + encoder.encode(character).length;
      if (next > count) break;
      bytes = next;
      offset += character.length;
    }
    if (bytes !== count) {
      setStatus('action', '입력이 글자 중간에서 멈췄습니다. 초안을 유지했으니 게임 화면을 확인해 주세요.');
      return;
    }
    if (el('text').value === text) el('text').value = text.slice(offset);
    if (offset < text.length) setStatus('action', '일부만 입력되었습니다. 남은 글자를 확인한 뒤 직접 보내 주세요.');
  }).finally(() => { textSending = false; });
});
el('text').addEventListener('keydown', (event) => { if (event.key === 'Enter') el('send-text').click(); });
// Invites and Keeper seats can change while the machine is idle. Refresh
// when choosing a handoff target; machine activity does not version this list.
el('pass-to').addEventListener('focus', refreshHandoffTargets);
el('pass-to').addEventListener('pointerdown', refreshHandoffTargets);
el('pass-to').addEventListener('keydown', event => {
  switch (event.key) {
    case 'ArrowDown': case 'ArrowUp': case 'Enter': case ' ': case 'F4':
      refreshHandoffTargets();
      break;
  }
});
el('pass').addEventListener('click', () => {
  const to = el('pass-to').value;
  send('/api/v1/dos/pass', to === RELEASE_OPTION ? {} : { to });
});
el('leave').addEventListener('click', disconnect);
el('machine-view').addEventListener('change', () => {
  const selected = el('machine-view').value;
  if (ended || disconnecting || (selected !== 'msx' && selected !== 'dos')) return;
  viewMachine = selected;
  viewRevision += 1;
  since = null;
  observedActivityKey = null;
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  setStatus('frame', '화면을 읽고 있습니다.');
  refreshRoom();
  renderTurn();
  restartFrames();
});
el('chat-send').addEventListener('click', sendChat);
el('chat-text').addEventListener('input', () => { saveRoomDraft(); setRoomControls(); });
el('chat-text').addEventListener('keydown', event => {
  if (event.key === 'Enter' && !event.shiftKey && !event.isComposing) {
    event.preventDefault();
    sendChat();
  }
});
el('room-older').addEventListener('click', () => {
  if (roomBusy || !roomSnapshot || !roomSnapshot.has_more || roomSnapshot.messages.length === 0) return;
  roomBefore = roomSnapshot.messages[0].id;
  refreshRoom();
});
el('room-latest').addEventListener('click', () => {
  roomBefore = null;
  refreshRoom();
});

restoreRoomDraft();
setControlsEnabled(false);
if (token === '') {
  end('링크에 초대 토큰이 없습니다. 받은 링크를 그대로 열어 주세요.');
} else {
  // Frame observation does not depend on controller authority being readable.
  restartFrames();
}
</script>
</body>
</html>
|play}

let page ~nonce =
  let attribute = Csp_nonce.attribute nonce in
  String.concat "" [ page_head; attribute; page_style; agent_note; attribute;
    " data-retry-ms=\""; string_of_int Server_mcp_transport_http_headers.sse_retry_ms;
    "\" id=\"play-client\" type=\"module\">\n"; Browser_sse_source.module_source; page_script ]

let serve_page _request reqd =
  let nonce = Csp_nonce.draw () in
  Http.Response.html
    ~headers:
      ([ ("referrer-policy", "no-referrer"); ("x-content-type-options", "nosniff") ]
      @ Csp_nonce.html_headers ~policy:(csp_header nonce))
    (page ~nonce) reqd


let nullable_json = function None -> `Null | Some value -> `String value

let turn_name : Machine_pad_laws.whose -> string = function
  | Nobodys -> "nobody"
  | Yours -> "you"
  | Left_behind -> "departed"
  | Anothers -> "another"

let refuse code message =
  Server_refusal.to_status_and_json (Server_refusal.make code message)

(* The gate admits every caller of these routes before the handler runs, so
   a missing caller is answered as a missing bearer. *)
let bearer_required () =
  refuse Server_refusal.Code.(Auth Masc_domain.Auth_error_code.Missing_token) "a bearer is required"

(* Every guest page reads the seat every few seconds and again on each
   machine activity, so it reads only the caller's participation and the
   observed holder. The handoff roster reads every seat and each one's
   participation; it has its own route, read when a page opens and when a
   player opens the handoff selector. *)
let seat_response ~config ~name =
  match Server_play_seat_observation.read ~config with
  | Error detail -> refuse Server_refusal.Code.(Play Machine_unavailable) detail
  | Ok observation ->
    (match Server_auth_context.current () with
     | None -> bearer_required ()
     | Some { Server_auth_context.caller; _ } ->
       (* As [POST /api/v1/dos/press] admits the same credential. *)
       let standing : Machine_pad_laws.standing =
         match Server_auth_context.effective_tool_role caller with
         | Masc_domain.Admin | Masc_domain.Player -> Checked_seat
         | Masc_domain.Worker -> Named_only in
       let game, saves_name = match observation with
         | Server_play_seat_observation.Seat_no_machine -> None, None
         | Server_play_seat_observation.Seat_machine { controller; saves_name } ->
           Some controller, saves_name in
       let answer = Play_participation.with_lock ~base_path:config.Workspace.base_path (fun lock ->
         Machine_pad_laws.screen_for
           (Keeper_machine_controller_authority.eyes ~lock ~config) standing name game) in
       (match answer with
        | Error detail | Ok (Machine_pad_laws.Not_shown detail) ->
          refuse Server_refusal.Code.(Play Keepers_unreadable) detail
        | Ok (Machine_pad_laws.Shown { here; turn_now; can_move }) ->
          `OK
          , `Assoc
              [ "name", `String name
              (* Named credentials can observe without joining a browser seat.
                 [can_move] still follows the named actor's participation. *)
              ; "connected", `Bool (match standing with Named_only -> true | Checked_seat -> here)
              ; "machine", `Bool (Option.is_some game)
              ; "controller", nullable_json (Option.join game)
              ; "turn", nullable_json (Option.map turn_name turn_now)
              ; "can_move", `Bool can_move
              ; "saves_name", nullable_json saves_name ]))

let participants_response ~config =
  match Play_seat.hand_to config with
  | Error detail -> refuse Server_refusal.Code.(Play Keepers_unreadable) detail
  | Ok participants ->
    `OK, `Assoc [ ("participants", `List (List.map (fun p -> `String p) participants)) ]

let decode_session_connected body =
  try match Yojson.Safe.from_string body with
    | `Assoc ["connected", `Bool connected] -> Ok connected
    | _ -> Error "expected exactly {connected: boolean}"
  with Yojson.Json_error _ -> Error "session body is not JSON"

let session_result_response ~connected = function
  | Ok () -> `OK, `Assoc ["ok", `Bool true; "connected", `Bool connected]
  | Error Keeper_dos_controller.Not_a_seat ->
    refuse Server_refusal.Code.(Play Not_a_seat)
      "a Worker credential is an agent's MCP client, not a play seat"
  | Error (Keeper_dos_controller.Participation_unavailable detail) ->
    refuse Server_refusal.Code.(Play Participation_unavailable) detail

let session_response ~config ~name ~role body =
  match decode_session_connected body with
  | Error detail -> refuse Server_refusal.Code.Invalid_request detail
  | Ok connected ->
    let participation = if connected then Play_participation.Connected else Departed in
    session_result_response ~connected
      (Keeper_dos_controller.set_participation_for_seat ~config ~who:name ~role participation)

let add_routes router =
  router
  |> Server_routes_http_routes_play_events.add_routes
  |> Server_route.get Server_route.Always_public play_page_path serve_page
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanPlayMachine) seat_path (fun state name request reqd ->
           let status, json = seat_response ~config:(Mcp_server.workspace_config state) ~name in
           respond_json_value_with_cors ~status request reqd json)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanPlayMachine) participants_path (fun state _name request reqd ->
           let status, json = participants_response ~config:(Mcp_server.workspace_config state) in
           respond_json_value_with_cors ~status request reqd json)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanPlayMachine) session_path (fun state name request reqd ->
           Http.Request.read_body_async reqd (fun body ->
             let status, json =
               match Server_auth_context.current () with
               | Some { Server_auth_context.caller; _ } ->
                 session_response
                   ~config:(Mcp_server.workspace_config state)
                   ~name
                   ~role:(Server_auth_context.effective_tool_role caller)
                   body
               | None -> bearer_required ()
             in
             respond_json_value_with_cors ~status request reqd json))
