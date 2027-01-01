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

// GET /api/v1/lane-addons/live
export function validLive(live) {
  if (live.state === 'no_machine') return true;
  return (live.state === 'changed' || live.state === 'unchanged')
    && Number.isInteger(live.change_count) && live.change_count >= 0
    && typeof live.incarnation === 'string' && live.incarnation.length > 0;
}
