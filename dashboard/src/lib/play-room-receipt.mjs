// Shared by the guest page and the dashboard. The server sends the newest
// page on a say, even when a retry names a message older than that page.
export function validRoom(snapshot) {
  const machine = value => value === 'msx' || value === 'dos';
  const speaker = value => value === 'keeper' || value === 'participant';
  return !!snapshot && typeof snapshot === 'object' && !('error' in snapshot)
    && (!('ok' in snapshot) || snapshot.ok === true)
    && typeof snapshot.viewer === 'string' && snapshot.viewer.trim() !== ''
    && typeof snapshot.has_more === 'boolean'
    && Array.isArray(snapshot.messages) && snapshot.messages.every((message, index, rows) =>
      message && Number.isSafeInteger(message.id) && message.id > 0
      && (index === 0 || message.id > rows[index - 1].id)
      && Number.isFinite(message.at) && Number.isFinite(new Date(message.at * 1000).getTime())
      && typeof message.who === 'string' && typeof message.text === 'string'
      && machine(message.machine) && speaker(message.speaker))
    && Array.isArray(snapshot.members) && snapshot.members.every(member =>
      member && typeof member.name === 'string' && Number.isFinite(member.seen_at)
      && machine(member.machine) && speaker(member.speaker));
}

// Call after validRoom has checked the enclosing snapshot.
export function roomMessageConfirmed(snapshot, request) {
  const sent = snapshot.posted;
  if (!sent || sent.who !== snapshot.viewer || sent.client_id !== request.client_id
      || sent.message_id !== request.message_id || sent.text !== request.text
      || sent.machine !== request.machine || !Number.isSafeInteger(sent.row_id)
      || sent.row_id <= 0) return false;
  const rows = snapshot.messages;
  if (snapshot.has_more && rows.length > 0 && sent.row_id < rows[0].id) return true;
  return rows.some(row => row.id === sent.row_id && row.who === sent.who
    && row.text === sent.text && row.machine === sent.machine);
}
