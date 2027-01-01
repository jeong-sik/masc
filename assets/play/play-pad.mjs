// The buttons a program declares, and a physical gamepad that presses them.

const PAD_PATH = '/api/v1/play/pad';

// A physical gamepad in the standard mapping (W3C Gamepad, "Remapping") ->
// the masc pad's buttons. Pads in any other mapping are not read.
const GAMEPAD_BUTTONS = {
  0: 'BTN_SOUTH', 1: 'BTN_EAST', 2: 'BTN_WEST', 3: 'BTN_NORTH',
  4: 'BTN_TL', 5: 'BTN_TR', 8: 'BTN_SELECT', 9: 'BTN_START',
  12: 'BTN_DPAD_UP', 13: 'BTN_DPAD_DOWN', 14: 'BTN_DPAD_LEFT', 15: 'BTN_DPAD_RIGHT'
};

// The saves name the seat last reported (null: nothing loaded), and the one
// the pad on screen was read for (undefined: not read yet, or the last read
// failed). The pad is read again while the two differ.
let seatSavesName = null;
let padFor = undefined;
let padBound = new Map();
let framePadRequest = null;
const gamepadHeld = new Set();
let gamepadLoop = false;

function showPad(savesName, buttons, revision) {
  const pad = el('pad');
  padFor = savesName;
  padBound = new Map(buttons.map((b) => [b.button, { revision, count:b.keys.length }]));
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
  if (r.status === 200 && named && typeof r.json.revision === 'string'
      && /^[0-9a-f]{64}$/.test(r.json.revision) && validPadButtons(r.json.buttons))
    showPad(r.json.saves_name, r.json.buttons, r.json.revision);
  else if (r.status === 404 && named) showPad(r.json.saves_name, []);
  else {
    setStatus('pad', '패드 배치를 읽지 못했습니다 (' + r.status + '). 다시 읽고 있습니다.');
    observationReadFailed();
  }
}

function refreshFramePad(revision, signal) {
  if (viewMachine !== 'dos') return;
  if (seatSavesName === padFor) return;
  if (framePadRequest !== null) return;
  // A layout has its own binding and cancellation scope. Machine replacement
  // retires it; ordinary frame invalidations preserve a healthy pending read.
  const linked = linkedAbort(signal);
  const request = { cancel: linked.cancel };
  framePadRequest = request;
  void syncPad(linked.signal).catch(() => {
    if (!ended && !linked.signal.aborted && revision === viewRevision && framePadRequest === request)
      setStatus('pad', '패드 배치를 읽지 못했습니다. 다시 읽고 있습니다.');
  }).finally(() => {
    linked.unlink();
    if (framePadRequest === request) framePadRequest = null;
  });
}

// A layout can change even when its program and the key count do not.
function padPress(button) {
  const binding = padBound.get(button);
  if (ended || !binding) return;
  send(PAD_PATH, { button, saves_name:padFor, expected_revision:binding.revision }, binding.count);
}

function padRejected(view, request, code) {
  if (view !== viewRevision || viewMachine !== 'dos' || request.saves_name !== padFor
      || request.expected_revision !== padBound.get(request.button)?.revision
      || !['layout_changed', 'layout_invalid', 'no_layout', 'unbound', 'program_changed'].includes(code)) return;
  retirePadRead();
  showPad(undefined, []);
  if (frameAbort && !frameAbort.signal.aborted) refreshFramePad(view, frameAbort.signal);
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
