// What the guest does: keys, text, handoff, leaving, choosing a machine and
// speaking. It starts the page, so it comes last.

let queuedInputs = 0;
let seatRefreshAfterInputs = false;
let sending = Promise.resolve();
let textSending = false;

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
    end(AUTH_ENDED_MESSAGE);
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
