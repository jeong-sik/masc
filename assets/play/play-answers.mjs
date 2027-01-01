// Whether an answer of the Play routes has the shape this page reads.

// GET /api/v1/play/seat
export function validSeat(seat) {
  return seat && typeof seat.machine === 'boolean'
    && typeof seat.connected === 'boolean'
    && typeof seat.name === 'string'
    && (seat.controller === null || typeof seat.controller === 'string')
    && (seat.machine ? ['nobody', 'you', 'departed', 'another'].includes(seat.turn) : seat.turn === null)
    && typeof seat.can_move === 'boolean'
    && (seat.controller_error === undefined || typeof seat.controller_error === 'string')
    && (seat.saves_name === null || typeof seat.saves_name === 'string');
}

// GET /api/v1/play/participants
export function validParticipants(roster) {
  return roster && Array.isArray(roster.participants)
    && roster.participants.every(name => typeof name === 'string');
}

// The count for a pad press belongs to the layout the guest saw.
function validPadButtons(buttons) {
  if (!Array.isArray(buttons)) return false;
  const names = new Set();
  for (const binding of buttons) {
    if (!binding || typeof binding.button !== 'string' || !binding.button
        || names.has(binding.button) || typeof binding.label !== 'string'
        || !Array.isArray(binding.keys) || !binding.keys.length
        || !binding.keys.every(key => typeof key === 'string' && key.length > 0)) return false;
    names.add(binding.button);
  }
  return true;
}

// Only a terminal reply to this write can retire its tab marker.
// A DOS worker can fail after running the machine, even with HTTP 400.
function playMutationResult(path, request, expectedKeys, { status, json }) {
  const unknown = { kind:'unknown', reason:'' };
  const refused = { kind:'refused' };
  const done = { kind:'done', notice:'' };
  const session = path === '/api/v1/play/session';
  const pad = path === '/api/v1/play/pad';
  if (!Number.isInteger(status)) return unknown;
  if (status !== 200) {
    if (status < 400 || status >= 600 || status === 408 || json?.ok === true) return unknown;
    if (json?.effect_disposition !== undefined) {
      return json.ok === false && json.effect_disposition === 'proven_pre_effect' ? refused : unknown;
    }
    // The body reader and rate gate can refuse before any handler runs.
    if (status === 413 || status === 429) return refused;
    if (!json) return unknown;
    const coded = typeof json.code === 'string' && typeof json.error === 'string';
    if (pad && coded && (status === 500 || status === 503)
        && ['machine_unavailable', 'screen_failed', 'layout_invalid'].includes(json.code)) return refused;
    if (status === 503 && coded && (json.code === 'not_initialized'
        // A new seat read precedes another explicit join. A departure can
        // fail after the write, when releasing the controller.
        || (session && request.connected && json.code === 'participation_unavailable'))) return refused;
    if (status < 500 && (coded || typeof json.auth_error_code === 'string'
        || (status === 409 && json.ok === false))) return refused;
    return unknown;
  }
  if (json?.ok !== true || 'effect_disposition' in json || 'error' in json || 'auth_error_code' in json) return unknown;
  if (session) return json.connected === request.connected ? done : unknown;
  const data = json.data;
  if (!data || typeof data !== 'object' || 'error' in data) return unknown;
  if (path === '/api/v1/dos/pass') return data.controller === (request.to ?? null) ? done : unknown;
  const count = data.keys_pressed;
  const notices = [];
  if (path === '/api/v1/dos/type') {
    const encoder = new TextEncoder();
    if (!Number.isSafeInteger(count) || count < 0 || count > encoder.encode(request.text).length)
      return { kind:'unknown', reason:'입력된 글자 수를 확인하지 못했습니다.' };
    let bytes = 0, offset = 0;
    for (const character of request.text) {
      if (bytes === count) break;
      bytes += encoder.encode(character).length;
      offset += character.length;
    }
    if (bytes !== count) return { kind:'unknown', reason:'입력이 글자 중간에서 멈췄습니다.' };
    done.remaining = request.text.slice(offset);
    if (done.remaining) notices.push('일부만 입력되었습니다. 남은 글자를 확인한 뒤 직접 보내 주세요.');
  } else {
    if (pad && (data.saves_name !== request.saves_name || json.revision !== request.expected_revision)) return unknown;
    if (!pad && path !== '/api/v1/dos/press') return unknown;
    const requested = pad ? expectedKeys : request.keys.length;
    if (!Number.isSafeInteger(requested) || !Number.isSafeInteger(count) || count < 1 || count > requested) return unknown;
    if (count < requested) notices.push('버튼의 키 중 일부만 입력되었습니다. 게임 화면을 확인하세요.');
  }
  if ((Array.isArray(data.unsaved) && data.unsaved.length) || data.autosave?.saved === false)
    notices.push('입력 후 저장에 실패했습니다.');
  else if (!Array.isArray(data.unsaved) || (data.autosave !== undefined && data.autosave?.saved !== true))
    notices.push('입력 후 저장 결과를 확인하지 못했습니다.');
  return { ...done, notice:notices.join(' ') };
}

// GET /api/v1/lane-addons/live
export function validLive(live) {
  if (live.state === 'no_machine') return true;
  return (live.state === 'changed' || live.state === 'unchanged')
    && Number.isInteger(live.change_count) && live.change_count >= 0
    && typeof live.incarnation === 'string' && live.incarnation.length > 0;
}
