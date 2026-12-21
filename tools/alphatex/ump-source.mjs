import { unpackMidi } from './session-data.mjs'
import { chordVoicing } from './sequencer-project.mjs'
import { Chord, Note } from 'tonal'

const integer = (value, maximum, name) => {
  if (!Number.isSafeInteger(maximum) || !Number.isSafeInteger(value) || value < 0 || value > maximum) {
    throw new Error(`Invalid UMP ${name}`)
  }
  return value
}
const fields = (value, allowed) => value && typeof value === 'object' && !Array.isArray(value)
  && Object.keys(value).every(key => allowed.includes(key))
const sortRefs = rows => [...rows].sort((a, b) => a.packet - b.packet || a.word - b.word)
const cmpTick = (a, b) => {
  const ta = BigInt(a), tb = BigInt(b)
  return ta < tb ? -1 : ta > tb ? 1 : 0
}

export const umpAssetSha256 = asset => asset.kind === 'practice' ? asset.parts.events.sha256 : asset.parts.midi.sha256
export const isInsertedUmpId = id => typeof id === 'string' && /^ins-[1-9][0-9]*$/.test(id)
export const isEmptyUmpOverlay = ump => !ump || (!ump.notes.length && !ump.expressions?.length
  && !ump.timing?.length && !ump.clocks?.length && !ump.removed?.length && !ump.inserted?.length)

const CLOCK_SPECS = Object.freeze({
  1: { kind: 'jr-clock', status: 1, max: 0xffff, reservedMask: 0x0f0f0000 },
  2: { kind: 'jr-timestamp', status: 2, max: 0xffff, reservedMask: 0x0f0f0000 },
  3: { kind: 'dctpq', status: 3, max: 0xffff, reservedMask: 0x0f0f0000 },
  4: { kind: 'delta-clock', status: 4, max: 0xfffff, reservedMask: 0x0f000000 },
})
const CLOCK_BY_KIND = Object.freeze(
  Object.assign(Object.create(null), Object.fromEntries(Object.values(CLOCK_SPECS).map(spec => [spec.kind, spec]))),
)

export function umpClockInfo(words) {
  if (!Array.isArray(words) || words.length !== 1) return undefined
  const word = words[0]
  if ((word >>> 28) !== 0) return undefined
  const spec = CLOCK_SPECS[(word >>> 20) & 15]
  if (!spec) return undefined
  return { kind: spec.kind, status: spec.status, value: word & spec.max, max: spec.max,
    valid: (word & spec.reservedMask) === 0 }
}
export function umpClockMax(kind) {
  const spec = CLOCK_BY_KIND[kind]
  if (!spec) throw new Error(`Unknown embedded clock utility kind: ${kind}`)
  return spec.max
}
export function makeUmpClockWord(kind, value) {
  const spec = CLOCK_BY_KIND[kind]
  if (!spec) throw new Error(`Unknown embedded clock utility kind: ${kind}`)
  integer(value, spec.max, `${kind} value`)
  return [((spec.status << 20) | value) >>> 0]
}
function clockEvent(event) {
  const info = umpClockInfo(event?.words)
  if (!info || !info.valid) throw new Error('Select a native UMP Type-0 JR/DCTPQ/delta-clock utility message')
  return { event, info }
}

function buildOverlay(midiSha256, { notes = [], expressions = [], timing = [], clocks = [], removed = [], inserted = [] }) {
  return {
    schemaVersion: 1,
    midiSha256,
    notes: sortRefs(notes),
    ...(expressions.length ? { expressions: sortRefs(expressions) } : {}),
    ...(timing.length ? { timing: sortRefs(timing) } : {}),
    ...(clocks.length ? { clocks: sortRefs(clocks) } : {}),
    ...(removed.length ? { removed: sortRefs(removed) } : {}),
    ...(inserted.length ? { inserted: structuredClone(inserted) } : {}),
  }
}

function validateInsertedMessage(entry) {
  if (!fields(entry, ['id', 'hostTime', 'source', 'words'])
      || !['id', 'hostTime', 'source', 'words'].every(key => Object.hasOwn(entry, key))) {
    throw new Error('Invalid inserted UMP message')
  }
  if (!isInsertedUmpId(entry.id)) throw new Error('Invalid inserted UMP identity')
  hostTick(entry.hostTime)
  if (typeof entry.source !== 'string' || !entry.source) throw new Error('Invalid inserted UMP source')
  if (!Array.isArray(entry.words) || !entry.words.length) throw new Error('Inserted UMP message requires words')
  const messages = unpackMidi({ kind: 'midi', protocol: 2, source: entry.source,
    timestampOrigin: 'inserted', words: entry.words })
  if (messages.length !== 1) throw new Error('Each inserted UMP entry must contain one complete message')
  return messages[0]
}

export function validateUmpEdits(value, midiSha256) {
  if (value === undefined) return
  if (!fields(value, ['schemaVersion', 'midiSha256', 'notes', 'expressions', 'timing', 'clocks', 'removed', 'inserted'])
      || value.schemaVersion !== 1 || value.midiSha256 !== midiSha256 || !Array.isArray(value.notes)) {
    throw new Error('UMP edits disagree with their original MIDI source')
  }
  const identities = new Set()
  for (const edit of value.notes) {
    if (!fields(edit, ['packet', 'word', 'pitch', 'velocity']) || !Object.hasOwn(edit, 'packet') || !Object.hasOwn(edit, 'word')
        || !Object.hasOwn(edit, 'pitch') && !Object.hasOwn(edit, 'velocity')) throw new Error('Invalid UMP note edit')
    integer(edit.packet, Number.MAX_SAFE_INTEGER, 'packet identity'); integer(edit.word, Number.MAX_SAFE_INTEGER, 'word identity')
    for (const field of ['pitch', 'velocity']) if (Object.hasOwn(edit, field)) integer(edit[field], 65535, field)
    const id = `${edit.packet}:${edit.word}`
    if (identities.has(id)) throw new Error('Duplicate UMP note edit')
    identities.add(id)
  }
  if (Object.hasOwn(value, 'expressions') && !Array.isArray(value.expressions)) throw new Error('Invalid UMP expression edits')
  for (const edit of value.expressions ?? []) {
    if (!fields(edit, ['packet', 'word', 'value']) || !['packet', 'word', 'value'].every(key => Object.hasOwn(edit, key))) throw new Error('Invalid UMP expression edit')
    integer(edit.packet, Number.MAX_SAFE_INTEGER, 'packet identity'); integer(edit.word, Number.MAX_SAFE_INTEGER, 'word identity')
    integer(edit.value, 0xffffffff, 'expression value')
    const id = `${edit.packet}:${edit.word}`
    if (identities.has(id)) throw new Error('Duplicate UMP edit identity')
    identities.add(id)
  }
  if (Object.hasOwn(value, 'clocks') && !Array.isArray(value.clocks)) throw new Error('Invalid UMP clock edits')
  for (const edit of value.clocks ?? []) {
    if (!fields(edit, ['packet', 'word', 'value']) || !['packet', 'word', 'value'].every(key => Object.hasOwn(edit, key))) {
      throw new Error('Invalid UMP clock edit')
    }
    integer(edit.packet, Number.MAX_SAFE_INTEGER, 'packet identity'); integer(edit.word, Number.MAX_SAFE_INTEGER, 'word identity')
    integer(edit.value, 0xfffff, 'clock value')
    const id = `${edit.packet}:${edit.word}`
    if (identities.has(id)) throw new Error('Duplicate UMP edit identity')
    identities.add(id)
  }
  if (Object.hasOwn(value, 'timing') && !Array.isArray(value.timing)) throw new Error('Invalid UMP timing edits')
  const timed = new Set()
  for (const edit of value.timing ?? []) {
    if (!fields(edit, ['packet', 'word', 'hostTime']) || !['packet', 'word', 'hostTime'].every(key => Object.hasOwn(edit, key))) throw new Error('Invalid UMP timing edit')
    integer(edit.packet, Number.MAX_SAFE_INTEGER, 'packet identity'); integer(edit.word, Number.MAX_SAFE_INTEGER, 'word identity')
    hostTick(edit.hostTime)
    const id = `${edit.packet}:${edit.word}`
    if (timed.has(id)) throw new Error('Duplicate UMP timing edit')
    timed.add(id)
  }
  if (Object.hasOwn(value, 'removed') && !Array.isArray(value.removed)) throw new Error('Invalid UMP removals')
  const removed = new Set()
  for (const edit of value.removed ?? []) {
    if (!fields(edit, ['packet', 'word']) || !['packet', 'word'].every(key => Object.hasOwn(edit, key))) {
      throw new Error('Invalid UMP removal')
    }
    integer(edit.packet, Number.MAX_SAFE_INTEGER, 'packet identity'); integer(edit.word, Number.MAX_SAFE_INTEGER, 'word identity')
    const id = `${edit.packet}:${edit.word}`
    if (removed.has(id)) throw new Error('Duplicate UMP removal')
    if (identities.has(id) || timed.has(id)) throw new Error('Removed UMP event cannot carry other edits')
    removed.add(id)
  }
  if (Object.hasOwn(value, 'inserted') && !Array.isArray(value.inserted)) throw new Error('Invalid inserted UMP list')
  const insertedIds = new Set()
  for (const entry of value.inserted ?? []) {
    validateInsertedMessage(entry)
    if (insertedIds.has(entry.id)) throw new Error('Duplicate inserted UMP identity')
    insertedIds.add(entry.id)
  }
}

function hostTick(value) {
  if (typeof value !== 'string' || !/^(0|[1-9][0-9]*)$/.test(value) || BigInt(value) > 0xffffffffffffffffn) throw new Error('Use exact unsigned UInt64 host ticks')
  return BigInt(value)
}

// Packet index and word offset address immutable original messages, never a
// sorted display row, floating-point second or a MIDI1 note projection.
export function umpSourceEvents(packets) {
  const events = []
  packets.forEach((packet, index) => {
    if (typeof packet.hostTime !== 'string' || !/^(0|[1-9][0-9]*)$/.test(packet.hostTime)
        || BigInt(packet.hostTime) > 0xffffffffffffffffn || !packet.words?.length) throw new Error('Invalid UMP source host time or packet')
    let word = 0
    for (const message of unpackMidi(packet)) {
      const words = packet.words.slice(word, word + message.length / 4)
      events.push({ id: `${index}:${word}`, packet: index, word, hostTime: packet.hostTime, source: packet.source,
        type: message[0] >>> 4, group: message[0] & 15, status: message[1] >>> 4, channel: message[1] & 15, words })
      word += words.length
    }
  })
  return events
}
function noteOn(event) {
  if (event?.type !== 4 || event.status !== 9 || (event.words[0] >>> 8 & 255) > 127) throw new Error('Select a native MIDI2 NoteOn')
  return event
}
export function umpAttackFields(words) {
  noteOn({ type: words[0] >>> 28, status: words[0] >>> 20 & 15, words })
  const index = words[0] >>> 8 & 127, attribute = words[0] & 255
  return { index, attribute, velocity: words[1] >>> 16, pitch: attribute === 3 ? words[1] & 65535 : index * 512,
    basis: attribute === 3 ? 'absolute-attribute' : attribute === 0 ? 'key-index' : 'opaque-attribute' }
}
export function editUmpAttackWords(original, { pitch, velocity }) {
  const words = [...original]; umpAttackFields(words)
  if (pitch !== undefined) {
    integer(pitch, 65535, 'absolute pitch')
    const attribute = words[0] & 255
    if (![0, 3].includes(attribute)) throw new Error('Absolute pitch cannot overwrite manufacturer, Profile or unknown note attributes')
    if (attribute === 0 && (words[1] & 65535)) throw new Error('Invalid original MIDI2 no-attribute data')
    words[0] = ((words[0] & 0xffffff00) | 3) >>> 0
    words[1] = ((words[1] & 0xffff0000) | pitch) >>> 0
  }
  if (velocity !== undefined) { integer(velocity, 65535, 'velocity'); words[1] = (velocity * 65536 + (words[1] & 0xffff)) >>> 0 }
  return words
}
// UMP 1.1.2 sections 7.4.3, 7.4.4 and 7.4.12: these four
// per-note messages own one complete 32-bit data word. Keep their address
// word and order; do not guess which attack a persistent controller belongs to.
function expressionKind(event) {
  if (event?.type !== 4 || (event.words[0] >>> 8 & 255) > 127) return
  switch (event.status) {
    case 0: return 'registered-per-note'
    case 1: return 'assignable-per-note'
    case 6: return (event.words[0] & 255) === 0 ? 'per-note-pitch-bend' : undefined
    case 10: return (event.words[0] & 255) === 0 ? 'poly-pressure' : undefined
  }
}
function expression(event) {
  if (!expressionKind(event)) throw new Error('Select a native MIDI2 per-note controller, pitch bend or poly pressure message')
  return event
}
function followerKind(event) {
  if (event?.type !== 4 || (event.words[0] >>> 8 & 255) > 127) return false
  return event.status === 0 || event.status === 1
    || event.status === 6 && (event.words[0] & 255) === 0
    || event.status === 10 && (event.words[0] & 255) === 0
    || event.status === 15
}
function insertedEventRecord(entry) {
  const message = validateInsertedMessage(entry)
  return {
    id: entry.id,
    packet: null,
    word: null,
    hostTime: entry.hostTime,
    originalHostTime: entry.hostTime,
    source: entry.source,
    inserted: true,
    type: message[0] >>> 4,
    group: message[0] & 15,
    status: message[1] >>> 4,
    channel: message[1] & 15,
    words: [...entry.words],
  }
}

export function umpEditedEvents(packets, edits, midiSha256) {
  validateUmpEdits(edits, midiSha256)
  const originals = new Map(umpSourceEvents(packets).map(event => [event.id, { ...event, originalHostTime: event.hostTime }]))
  const changed = new Map(), removedIds = new Set()
  for (const entry of edits?.removed ?? []) {
    const id = `${entry.packet}:${entry.word}`
    if (!originals.has(id)) throw new Error('Unknown original UMP removal identity')
    removedIds.add(id)
  }
  function replace(event, words) {
    changed.set(event.id, { ...event, words })
  }
  for (const edit of edits?.notes ?? []) {
    const event = noteOn(originals.get(`${edit.packet}:${edit.word}`))
    replace(event, editUmpAttackWords(event.words, edit))
  }
  for (const edit of edits?.expressions ?? []) {
    const event = expression(originals.get(`${edit.packet}:${edit.word}`))
    replace(event, [event.words[0], edit.value])
  }
  for (const edit of edits?.clocks ?? []) {
    const { event, info } = clockEvent(originals.get(`${edit.packet}:${edit.word}`))
    replace(event, makeUmpClockWord(info.kind, edit.value))
  }
  const inserted = (edits?.inserted ?? []).map(insertedEventRecord)
  const timedSources = new Set()
  const timed = new Map()
  for (const edit of edits?.timing ?? []) {
    const event = originals.get(`${edit.packet}:${edit.word}`)
    if (!event) throw new Error('Unknown original UMP timing identity')
    timedSources.add(event.source)
    timed.set(event.id, edit.hostTime)
  }
  const activeOriginals = [...originals.values()]
    .filter(event => !removedIds.has(event.id))
    .map(event => ({ ...(changed.get(event.id) ?? event), hostTime: timed.get(event.id) ?? event.hostTime }))
  const active = [...activeOriginals, ...inserted]
  if ((edits?.removed?.length || edits?.inserted?.length) && !active.length) {
    throw new Error('Cannot remove every UMP event from the source')
  }
  // JR and delta clock utilities give following messages another timebase.
  // Host-clock editing cannot silently contradict that embedded schedule.
  const embeddedClocks = new Set(active.filter(event => umpClockInfo(event.words)).map(event => event.source))
  for (const source of timedSources) {
    if (embeddedClocks.has(source)) throw new Error('Embedded JR/delta-clock timing requires its own timing editor')
  }
  return active
}

const keyOfNoteEvent = event => event.type === 4 && (event.words[0] >>> 8 & 255) <= 127
  ? JSON.stringify([event.source, event.group, event.channel, event.words[0] >>> 8 & 127])
  : null

function orderActiveEvents(active) {
  const buckets = []
  const byTime = new Map()
  for (const [ordinal, event] of active.entries()) {
    const key = event.hostTime
    if (!byTime.has(key)) {
      const bucket = { hostTime: key, rows: [] }
      byTime.set(key, bucket)
      buckets.push(bucket)
    }
    byTime.get(key).rows.push({ event, ordinal })
  }
  buckets.sort((a, b) => cmpTick(a.hostTime, b.hostTime))
  const ordered = []
  for (const bucket of buckets) {
    if (!bucket.rows.some(row => row.event.inserted)) {
      bucket.rows.sort((a, b) => a.ordinal - b.ordinal)
      for (const row of bucket.rows) ordered.push(row)
      continue
    }
    const list = bucket.rows.filter(row => !row.event.inserted).sort((a, b) => a.ordinal - b.ordinal)
    const inserted = bucket.rows.filter(row => row.event.inserted).sort((a, b) => a.ordinal - b.ordinal)
    for (const row of inserted) {
      const key = keyOfNoteEvent(row.event)
      if (key !== null && row.event.status === 8) {
        const idx = list.findIndex(item => keyOfNoteEvent(item.event) === key && item.event.status === 9)
        if (idx >= 0) { list.splice(idx, 0, row); continue }
      } else if (key !== null && followerKind(row.event) && row.event.status !== 15) {
        const idx = list.findIndex(item => keyOfNoteEvent(item.event) === key && (item.event.status === 9 || item.event.status === 8))
        if (idx >= 0) { list.splice(idx, 0, row); continue }
      } else if (key !== null && row.event.status === 15) {
        const offIdx = list.findLastIndex(item => keyOfNoteEvent(item.event) === key && item.event.status === 8)
        if (offIdx >= 0) { list.splice(offIdx + 1, 0, row); continue }
      }
      list.push(row)
    }
    for (const row of list) ordered.push(row)
  }
  return ordered.map(row => row.event)
}

export function materializeUmp(packets, edits, midiSha256) {
  const events = umpEditedEvents(packets, edits, midiSha256)
  if (!edits?.timing?.length && !edits?.removed?.length && !edits?.inserted?.length) {
    const result = packets.map(packet => ({ ...packet, words: [...packet.words] }))
    for (const event of events) result[event.packet].words.splice(event.word, event.words.length, ...event.words)
    return result
  }
  // Stable original identity/order never comes from these derived packet rows.
  // Split complete messages only; equal-time ties keep original order and place
  // inserted messages cleanly relative to same-key NoteOff/NoteOn boundaries.
  return orderActiveEvents(events).map(event => {
    if (event.inserted) {
      return { kind: 'midi', protocol: 2, hostTime: event.hostTime, source: event.source,
        timestampOrigin: 'inserted', words: [...event.words] }
    }
    const original = packets[event.packet], result = { ...original, words: [...event.words], hostTime: event.hostTime }
    if (event.hostTime !== event.originalHostTime) {
      Object.assign(result, {
        timestampOrigin: 'authored',
        recordedHostTime: original.recordedHostTime ?? event.originalHostTime,
        recordedTimestampOrigin: original.recordedTimestampOrigin ?? original.timestampOrigin,
      })
    }
    return result
  })
}

export function umpSourceExpressions(packets, edits, midiSha256) {
  return sourceExpressions(umpEditedEvents(packets, edits, midiSha256))
}
function sourceExpressions(events) {
  return events.flatMap(event => {
    const kind = expressionKind(event)
    return kind ? [{ ...event, kind, index: event.words[0] >>> 8 & 127, value: event.words[1],
      ...([0, 1].includes(event.status) ? { controller: event.words[0] & 255 } : {}) }] : []
  })
}
export function umpSourceClocks(packets, edits, midiSha256) {
  return sourceClocks(umpEditedEvents(packets, edits, midiSha256))
}
function sourceClocks(events) {
  return events.flatMap(event => {
    const info = umpClockInfo(event.words)
    return info ? [{ ...event, kind: info.kind, clockStatus: info.status, value: info.value, max: info.max, valid: info.valid }] : []
  })
}
export function umpSourceNotes(packets, edits, midiSha256) {
  return sourceNotes(umpEditedEvents(packets, edits, midiSha256))
}
function sourceNotes(events) {
  return events.filter(event => event.type === 4 && event.status === 9).map(event => {
    return { ...event, ...umpAttackFields(event.words) }
  })
}
export function umpSourceView(packets, edits, midiSha256) {
  const events = umpEditedEvents(packets, edits, midiSha256)
  return { notes: sourceNotes(events), expressions: sourceExpressions(events), clocks: sourceClocks(events), events }
}
export function umpVariantAsset(asset, packets, ump) {
  materializeUmp(packets, ump, umpAssetSha256(asset))
  const variant = { ...asset, name: `${asset.name} UMP variant` }
  if (ump === undefined) delete variant.ump
  else variant.ump = structuredClone(ump)
  delete variant.selectedTake
  return variant
}

function activeEventMap(packets, current, midiSha256) {
  return new Map(umpEditedEvents(packets, current, midiSha256).map(event => [event.id, event]))
}

export function editUmpNotes(packets, current, midiSha256, changes) {
  validateUmpEdits(current, midiSha256)
  const notes = new Map((current?.notes ?? []).map(note => [`${note.packet}:${note.word}`, { ...note }]))
  const inserted = structuredClone(current?.inserted ?? [])
  const events = activeEventMap(packets, current, midiSha256)
  const seen = new Set()
  for (const change of changes) {
    if (seen.has(change.id)) throw new Error('Duplicate UMP note decision')
    seen.add(change.id)
    const event = noteOn(events.get(change.id))
    if (change.kind === 'reset') {
      if (event.inserted) throw new Error('Inserted UMP messages have no recorded baseline; use :remove-event instead')
      notes.delete(event.id)
    } else {
      if (change.kind !== 'note' || !fields(change, ['kind', 'id', 'pitch', 'velocity'])) throw new Error('Unknown UMP note decision')
      if (event.inserted) {
        const target = inserted.find(entry => entry.id === event.id)
        target.words = editUmpAttackWords(target.words, { pitch: change.pitch, velocity: change.velocity })
      } else {
        const next = { ...(notes.get(event.id) ?? { packet: event.packet, word: event.word }) }
        for (const field of ['pitch', 'velocity']) if (Object.hasOwn(change, field)) next[field] = change[field]
        notes.set(event.id, next)
      }
    }
  }
  const result = buildOverlay(midiSha256, {
    notes: [...notes.values()],
    expressions: current?.expressions ?? [],
    timing: current?.timing ?? [],
    clocks: current?.clocks ?? [],
    removed: current?.removed ?? [],
    inserted,
  })
  materializeUmp(packets, result, midiSha256)
  return result
}

export function editUmpExpressions(packets, current, midiSha256, changes) {
  validateUmpEdits(current, midiSha256)
  const expressions = new Map((current?.expressions ?? []).map(edit => [`${edit.packet}:${edit.word}`, { ...edit }]))
  const inserted = structuredClone(current?.inserted ?? [])
  const events = activeEventMap(packets, current, midiSha256), seen = new Set()
  for (const change of changes) {
    if (seen.has(change.id)) throw new Error('Duplicate UMP expression decision')
    seen.add(change.id)
    const event = expression(events.get(change.id))
    if (change.kind === 'reset') {
      if (event.inserted) throw new Error('Inserted UMP messages have no recorded baseline; use :remove-event instead')
      expressions.delete(event.id)
    } else {
      if (change.kind !== 'expression' || !fields(change, ['kind', 'id', 'value']) || !Object.hasOwn(change, 'value')) {
        throw new Error('Unknown UMP expression decision')
      }
      if (event.inserted) {
        integer(change.value, 0xffffffff, 'expression value')
        const target = inserted.find(entry => entry.id === event.id)
        target.words = [target.words[0], change.value]
      } else {
        expressions.set(event.id, { packet: event.packet, word: event.word, value: change.value })
      }
    }
  }
  const result = buildOverlay(midiSha256, {
    notes: current?.notes ?? [],
    expressions: [...expressions.values()],
    timing: current?.timing ?? [],
    clocks: current?.clocks ?? [],
    removed: current?.removed ?? [],
    inserted,
  })
  materializeUmp(packets, result, midiSha256)
  return result
}

export function editUmpClocks(packets, current, midiSha256, changes) {
  validateUmpEdits(current, midiSha256)
  const clocks = new Map((current?.clocks ?? []).map(edit => [`${edit.packet}:${edit.word}`, { ...edit }]))
  const inserted = structuredClone(current?.inserted ?? [])
  const originals = new Map(umpSourceEvents(packets).map(event => [event.id, event]))
  const events = activeEventMap(packets, current, midiSha256), seen = new Set()
  for (const change of changes) {
    if (seen.has(change.id)) throw new Error('Duplicate UMP clock decision')
    seen.add(change.id)
    const { event, info } = clockEvent(events.get(change.id))
    if (change.kind === 'reset') {
      if (event.inserted) throw new Error('Inserted UMP messages have no recorded baseline; use :remove-event instead')
      clocks.delete(event.id)
    } else {
      if (change.kind !== 'clock' || !fields(change, ['kind', 'id', 'value']) || !Object.hasOwn(change, 'value')) {
        throw new Error('Unknown UMP clock decision')
      }
      integer(change.value, info.max, `${info.kind} value`)
      if (event.inserted) {
        const target = inserted.find(entry => entry.id === event.id)
        target.words = makeUmpClockWord(info.kind, change.value)
      } else {
        const base = clockEvent(originals.get(event.id)).info
        if (change.value === base.value) clocks.delete(event.id)
        else clocks.set(event.id, { packet: event.packet, word: event.word, value: change.value })
      }
    }
  }
  const result = buildOverlay(midiSha256, {
    notes: current?.notes ?? [],
    expressions: current?.expressions ?? [],
    timing: current?.timing ?? [],
    clocks: [...clocks.values()],
    removed: current?.removed ?? [],
    inserted,
  })
  materializeUmp(packets, result, midiSha256)
  return result
}

export function editUmpTimes(packets, current, midiSha256, changes) {
  validateUmpEdits(current, midiSha256)
  const originals = new Map(umpSourceEvents(packets).map(event => [event.id, event]))
  const events = activeEventMap(packets, current, midiSha256)
  const timing = new Map((current?.timing ?? []).map(edit => [`${edit.packet}:${edit.word}`, { ...edit }]))
  const inserted = structuredClone(current?.inserted ?? []), seen = new Set()
  const activeClockSources = new Set([...events.values()].filter(event => umpClockInfo(event.words)).map(event => event.source))
  for (const change of changes) {
    if (!fields(change, ['kind', 'id', 'hostTime']) || !['time', 'reset'].includes(change.kind) || seen.has(change.id)) {
      throw new Error('Invalid UMP timing decision')
    }
    seen.add(change.id)
    const event = events.get(change.id)
    if (!event) throw new Error('Unknown original UMP timing identity')
    if (change.kind === 'reset') {
      if (event.inserted) throw new Error('Inserted UMP messages have no recorded baseline; use :remove-event instead')
      timing.delete(event.id)
    } else {
      hostTick(change.hostTime)
      if (activeClockSources.has(event.source)) {
        throw new Error('Embedded JR/delta-clock timing requires its own timing editor')
      }
      if (event.inserted) {
        const target = inserted.find(entry => entry.id === event.id)
        target.hostTime = change.hostTime
      } else {
        const original = originals.get(event.id)
        if (change.hostTime === original.hostTime) timing.delete(event.id)
        else timing.set(event.id, { packet: event.packet, word: event.word, hostTime: change.hostTime })
      }
    }
  }
  const result = buildOverlay(midiSha256, {
    notes: current?.notes ?? [],
    expressions: current?.expressions ?? [],
    timing: [...timing.values()],
    clocks: current?.clocks ?? [],
    removed: current?.removed ?? [],
    inserted,
  })
  materializeUmp(packets, result, midiSha256)
  return result
}

function nextInsertedId(inserted) {
  let max = 0n
  for (const entry of inserted) {
    const number = BigInt(entry.id.slice(4))
    if (number > max) max = number
  }
  return `ins-${max + 1n}`
}

export function insertUmpEvents(packets, current, midiSha256, entries) {
  validateUmpEdits(current, midiSha256)
  if (!Array.isArray(entries) || !entries.length) throw new Error('Provide at least one UMP message to insert')
  const originals = new Map(umpSourceEvents(packets).map(event => [event.id, event]))
  const timedSources = new Set((current?.timing ?? []).map(edit => originals.get(`${edit.packet}:${edit.word}`)?.source))
  const inserted = structuredClone(current?.inserted ?? []), ids = []
  for (const entry of entries) {
    const id = nextInsertedId(inserted)
    const candidate = { id, hostTime: entry.hostTime, source: entry.source, words: [...entry.words] }
    validateInsertedMessage(candidate)
    if (umpClockInfo(candidate.words) && timedSources.has(candidate.source)) {
      throw new Error('Remove host-time edits on this source before inserting embedded JR/delta-clock messages')
    }
    inserted.push(candidate)
    ids.push(id)
  }
  const result = buildOverlay(midiSha256, {
    notes: current?.notes ?? [],
    expressions: current?.expressions ?? [],
    timing: current?.timing ?? [],
    clocks: current?.clocks ?? [],
    removed: current?.removed ?? [],
    inserted,
  })
  materializeUmp(packets, result, midiSha256)
  return { ump: result, ids }
}

export function removeUmpEvents(packets, current, midiSha256, ids) {
  validateUmpEdits(current, midiSha256)
  if (!Array.isArray(ids) || !ids.length) throw new Error('Select at least one UMP event identity to remove')
  const events = activeEventMap(packets, current, midiSha256)
  const targetIds = new Set()
  for (const id of ids) {
    if (targetIds.has(id)) throw new Error('Duplicate UMP removal identity')
    if (!events.has(id)) throw new Error(`Unknown UMP event identity: ${id}`)
    targetIds.add(id)
  }
  const removed = new Map((current?.removed ?? []).map(edit => [`${edit.packet}:${edit.word}`, { ...edit }]))
  const notes = (current?.notes ?? []).filter(edit => !targetIds.has(`${edit.packet}:${edit.word}`))
  const expressions = (current?.expressions ?? []).filter(edit => !targetIds.has(`${edit.packet}:${edit.word}`))
  const clocks = (current?.clocks ?? []).filter(edit => !targetIds.has(`${edit.packet}:${edit.word}`))
  const timing = (current?.timing ?? []).filter(edit => !targetIds.has(`${edit.packet}:${edit.word}`))
  const inserted = (current?.inserted ?? []).filter(entry => !targetIds.has(entry.id))
  for (const id of targetIds) {
    const event = events.get(id)
    if (!event.inserted) removed.set(id, { packet: event.packet, word: event.word })
  }
  const result = buildOverlay(midiSha256, {
    notes, expressions, timing, clocks, removed: [...removed.values()], inserted,
  })
  materializeUmp(packets, result, midiSha256)
  return result
}

export function stripUmpClocks(packets, current, midiSha256, source) {
  const clocks = sourceClocks(umpEditedEvents(packets, current, midiSha256))
    .filter(event => source === undefined || event.source === source)
  if (!clocks.length) throw new Error(source === undefined ? 'No embedded JR/delta-clock messages to strip' : `No embedded JR/delta-clock messages on source ${source}`)
  return removeUmpEvents(packets, current, midiSha256, clocks.map(event => event.id))
}

export function umpPairVoices(events) {
  const ordered = orderActiveEvents(events)
  const active = new Map(), pending = new Map(), lastClosed = new Map(), voices = [], diagnostics = []
  const keyOf = event => JSON.stringify([event.source, event.group, event.channel, event.words[0] >>> 8 & 127])
  for (const event of ordered) {
    if (event.type !== 4 || (event.words[0] >>> 8 & 255) > 127) continue
    const key = keyOf(event)
    if (event.status === 9) {
      if (active.has(key)) {
        diagnostics.push({ kind: 'overlapping-attack', key, id: event.id })
        continue
      }
      const queued = pending.get(key) ?? [], preAttack = [], leftover = []
      for (const item of queued) {
        if (item.hostTime === event.hostTime) preAttack.push(item)
        else leftover.push(item)
      }
      for (const orphan of leftover) diagnostics.push({ kind: 'orphan-expression', key, id: orphan.id })
      pending.delete(key)
      active.set(key, { key, on: event, off: null, preAttack, mid: [] })
    } else if (event.status === 8) {
      const voice = active.get(key)
      if (!voice) {
        diagnostics.push({ kind: 'stray-note-off', key, id: event.id })
        continue
      }
      voice.off = event
      active.delete(key)
      const closed = {
        key,
        source: voice.on.source,
        group: voice.on.group,
        channel: voice.on.channel,
        index: voice.on.words[0] >>> 8 & 127,
        on: voice.on,
        off: voice.off,
        preAttack: voice.preAttack,
        mid: voice.mid,
        postRelease: [],
        followers: [...voice.preAttack, ...voice.mid],
        memberIds: [...voice.preAttack.map(e => e.id), voice.on.id, ...voice.mid.map(e => e.id), voice.off.id],
        startHostTime: voice.on.hostTime,
        endHostTime: voice.off.hostTime,
      }
      voices.push(closed)
      lastClosed.set(key, closed)
    } else if (followerKind(event)) {
      const voice = active.get(key)
      if (voice) voice.mid.push(event)
      else if (event.status === 15 && lastClosed.get(key)?.endHostTime === event.hostTime) {
        const closed = lastClosed.get(key)
        closed.postRelease.push(event)
        closed.followers.push(event)
        closed.memberIds.push(event.id)
      } else {
        if (!pending.has(key)) pending.set(key, [])
        pending.get(key).push(event)
      }
    }
  }
  for (const [key, voice] of active) {
    diagnostics.push({ kind: 'missing-note-off', key, id: voice.on.id })
  }
  for (const [key, list] of pending) {
    for (const orphan of list) diagnostics.push({ kind: 'orphan-expression', key, id: orphan.id })
  }
  return { voices, diagnostics }
}

export function umpVoiceForNote(packets, current, midiSha256, noteId) {
  const events = umpEditedEvents(packets, current, midiSha256)
  const target = noteOn(events.find(event => event.id === noteId))
  const key = JSON.stringify([target.source, target.group, target.channel, target.words[0] >>> 8 & 127])
  const { voices, diagnostics } = umpPairVoices(events)
  const scoped = diagnostics.filter(item => item.key === key)
  if (scoped.length) {
    throw new Error(`Ambiguous voice pairing (${scoped[0].kind}) on ${target.source} g${target.group + 1}/ch${target.channel + 1} index ${target.words[0] >>> 8 & 127}`)
  }
  const voice = voices.find(item => item.on.id === noteId)
  if (!voice) throw new Error('Could not pair a complete MIDI2 voice for the selected NoteOn')
  return voice
}

function verifyVoiceKeyEdit(packets, beforeVoices, nextUmp, midiSha256, voice, { removed = false } = {}) {
  const afterPaired = umpPairVoices(umpEditedEvents(packets, nextUmp, midiSha256))
  const scoped = afterPaired.diagnostics.filter(item => item.key === voice.key)
  if (scoped.length) {
    throw new Error(`Voice edit would make MIDI2 voice pairing ambiguous (${scoped[0].kind}) on ${voice.source} g${voice.group + 1}/ch${voice.channel + 1} index ${voice.index}`)
  }
  const expected = removed ? beforeVoices.filter(item => item.on.id !== voice.on.id) : beforeVoices
  const afterVoices = afterPaired.voices.filter(item => item.key === voice.key)
  const afterByOn = new Map(afterVoices.map(item => [item.on.id, item]))
  const intact = afterVoices.length === expected.length && expected.every(before => {
    const after = afterByOn.get(before.on.id)
    return after && after.off.id === before.off.id
      && after.memberIds.length === before.memberIds.length
      && after.memberIds.every((id, idx) => id === before.memberIds[idx])
  })
  if (!intact) {
    throw new Error(`Voice edit would alter MIDI2 voice pairing on ${voice.source} g${voice.group + 1}/ch${voice.channel + 1} index ${voice.index}`)
  }
  return nextUmp
}

export function editUmpVoiceTimes(packets, current, midiSha256, voice, changes) {
  const beforeVoices = umpPairVoices(umpEditedEvents(packets, current, midiSha256)).voices.filter(item => item.key === voice.key)
  const next = editUmpTimes(packets, current, midiSha256, changes)
  return verifyVoiceKeyEdit(packets, beforeVoices, next, midiSha256, voice)
}

export function removeUmpVoice(packets, current, midiSha256, voice) {
  const beforeVoices = umpPairVoices(umpEditedEvents(packets, current, midiSha256)).voices.filter(item => item.key === voice.key)
  const next = removeUmpEvents(packets, current, midiSha256, voice.memberIds)
  return verifyVoiceKeyEdit(packets, beforeVoices, next, midiSha256, voice, { removed: true })
}

export function editUmpNoteTime(packets, current, midiSha256, onID, offID, start, end) {
  if (hostTick(end) <= hostTick(start)) throw new Error('Note release must follow its attack')
  const events = activeEventMap(packets, current, midiSha256)
  const on = noteOn(events.get(onID)), off = events.get(offID)
  if (off?.type !== 4 || off.status !== 8 || on.source !== off.source || on.group !== off.group || on.channel !== off.channel
      || (on.words[0] >>> 8 & 255) !== (off.words[0] >>> 8 & 255)) throw new Error('Choose an explicit native MIDI2 NoteOff with the same source/group/channel/Note Index')
  return editUmpTimes(packets, current, midiSha256, [{ kind: 'time', id: onID, hostTime: start }, { kind: 'time', id: offID, hostTime: end }])
}
export function umpOnset(notes, id) {
  const selected = notes.find(note => note.id === id)
  if (!selected) throw new Error('Select a native MIDI2 note')
  return notes.filter(note => note.source === selected.source && note.group === selected.group && note.channel === selected.channel
    && note.hostTime === selected.hostTime).sort((a, b) => a.pitch - b.pitch
      || (a.packet ?? Number.MAX_SAFE_INTEGER) - (b.packet ?? Number.MAX_SAFE_INTEGER)
      || (a.word ?? Number.MAX_SAFE_INTEGER) - (b.word ?? Number.MAX_SAFE_INTEGER)
      || (a.inserted && b.inserted ? cmpTick(a.id.slice(4), b.id.slice(4)) : a.id.localeCompare(b.id)))
}
export function umpOnsetHarmony(notes, id) {
  return umpPitchHarmony(umpOnset(notes, id))
}
export function umpPitchHarmony(voices) {
  const pitches = voices.map(note => note.pitch)
  if (voices.some(note => note.basis === 'opaque-attribute')) return { kind: 'opaque-attribute', pitches, candidates: [] }
  if (pitches.some(value => value % 512)) return { kind: 'fractional-pitch', pitches, candidates: [] }
  return { kind: voices.every(note => note.basis === 'absolute-attribute') ? 'absolute-attribute' : 'key-index-candidates', pitches,
    candidates: Chord.detect(pitches.map(value => Note.fromMidi(value / 512))) }
}
export function revoiceUmpNotes(packets, current, midiSha256, id, symbol, options) {
  const notes = umpOnset(umpSourceNotes(packets, current, midiSha256), id)
  const pitches = chordVoicing(symbol, options)
  if (pitches.length !== notes.length) throw new Error('Voicing must match the exact onset voice count')
  return editUmpNotes(packets, current, midiSha256, notes.map((note, index) => ({ kind: 'note', id: note.id, pitch: pitches[index] * 512 })))
}

// Decimal MIDI-note units are exact Q7.9 values, not a rounded Number pitch.
export function absoluteUmpPitch(value) {
  const match = typeof value === 'string' && /^(\d+)(?:\.(\d+))?$/.exec(value)
  if (!match) throw new Error('Use a nonnegative absolute MIDI pitch in exact 1/512-semitone units')
  const divisor = 10n ** BigInt(match[2]?.length ?? 0)
  const scaled = (BigInt(match[1]) * divisor + BigInt(match[2] ?? '0')) * 512n
  if (scaled % divisor || scaled / divisor > 65535n) throw new Error('Absolute pitch must fit exact MIDI2 Pitch7.9')
  return Number(scaled / divisor)
}
