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

// /api/v1/play/room, for a read and for a message
export function validRoom(snapshot) {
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

// GET /api/v1/lane-addons/live
export function validLive(live) {
  if (live.state === 'no_machine') return true;
  return (live.state === 'changed' || live.state === 'unchanged')
    && Number.isInteger(live.change_count) && live.change_count >= 0
    && typeof live.incarnation === 'string' && live.incarnation.length > 0;
}
