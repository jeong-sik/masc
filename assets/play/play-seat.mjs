// Who holds the DOS controller, and whether this guest may move.

const SEAT_PATH = '/api/v1/play/seat';
const PARTICIPANTS_PATH = '/api/v1/play/participants';
const RELEASE_OPTION = '';

let me = null;
let controller = null;
// Whose turn the server says it is, and whether it would let this guest move.
let whoseTurn = null;
let moveAllowed = false;
let controllerError = null;
let machine = false;
let latestSeatRequest = null;
let machineObservationRevision = 0;
let frameSeatRequest = null;
let handoffRead = null;
let participantsRead = null;
let joinInFlight = false;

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
  if (r.status !== 200 || !validSeat(r.json)) {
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
    if (r.status !== 200 || !validParticipants(r.json)) { observationReadFailed(); return; }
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
  const linked = linkedAbort(signal);
  const request = { cancel: linked.cancel, again:false, invalidated:false, keepers:new Set() };
  frameSeatRequest = request;
  void refreshSeat(linked.signal, snapshot => {
    if (request.invalidated) return false;
    if (snapshot && request.keepers.has(snapshot.controller)) { request.again = true; return false; }
    return true;
  }).then(authority => {
    if (ended || linked.signal.aborted || revision !== viewRevision || frameSeatRequest !== request) return;
    if (authority !== null) refreshFramePad(revision, signal);
  }).catch(() => {
    if (!ended && !linked.signal.aborted && revision === viewRevision && frameSeatRequest === request)
      setStatus('seat', '자리 정보를 읽지 못했습니다. 다시 시도하고 있습니다.');
  }).finally(() => {
    linked.unlink();
    if (frameSeatRequest !== request) return;
    frameSeatRequest = null;
    if (request.again && !ended && !linked.signal.aborted && revision === viewRevision)
      refreshFrameSeat(revision, signal, true);
  });
}
