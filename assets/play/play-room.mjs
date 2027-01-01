// The conversation every viewer of the machines shares.

const ROOM_PATH = '/api/v1/play/room';
const ROOM_DRAFT_KEY = 'masc.play.room.draft';
const ROOM_CLIENTS_KEY = 'masc.play.room.clients';

// A new page gets a separate presence lease, including duplicated tabs.
const roomClient = operationId();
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

function roomClosed() {
  return ended || authRejected || disconnecting
    || departureConfirmed || retainedDeparture || participationClosed();
}

function setRoomControls() {
  const closed = roomClosed() || roomDetached;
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
    if (roomClosed()) return null;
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
  if (roomClosed() || roomDetached) return;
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
  const retry = pendingChat !== null;
  const text = pendingChat ? pendingChat.text : el('chat-text').value;
  if (roomClosed() || chatSending || text.trim() === '' || !roomConnectionCurrent(true)) return;
  if (new TextEncoder().encode(text).length > 4096) {
    el('room-status').textContent = '대화 한 번은 UTF-8 4096바이트까지 보낼 수 있습니다.';
    return;
  }
  if (!pendingChat) {
    pendingChat = { client_id:roomClient, message_id:operationId(), machine:viewMachine, text };
  } else {
    el('room-status').textContent = '이전 대화 전송을 먼저 확인합니다. 작성 중인 초안은 남겨 둡니다.';
  }
  const request = pendingChat;
  chatSending = true;
  if (!saveRoomDraft()) { chatSending = false; setRoomControls(); return; }
  setRoomControls();
  roomRequest({ action:'say', ...request }).then(result => {
    if (ended || departureConfirmed || !result || !roomConnectionCurrent(true)) return;
    if (result.status === 200 && validRoom(result.json) && roomMessageConfirmed(result.json, request)) {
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
    } else if (result.status >= 400 && result.status < 500 && result.status !== 408
               && (!retry || result.status === 409)) {
      settledChatRequest = request;
      el('room-status').textContent = (result.json && result.json.error) || '대화 전송이 거절되었습니다. 초안은 남겨 두었습니다.';
    } else {
      el('room-status').textContent = '전송 결과를 확인하지 못했습니다. 다시 보내면 같은 메시지를 확인합니다.';
    }
    if (!settleChatReceipt()) return;
    if (authRejected) end(AUTH_ENDED_MESSAGE, { terminalAuth:true });
    else saveRoomDraft();
  }).catch(() => {
    if (!ended && !departureConfirmed && !roomDetached) el('room-status').textContent = '전송 결과를 확인하지 못했습니다. 다시 보내면 같은 메시지를 확인합니다.';
  }).finally(() => {
    chatSending = false;
    setRoomControls();
  });
}
