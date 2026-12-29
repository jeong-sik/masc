import { expressionMessage, expressionEvent } from './midi-expression.mjs'

export const midiPortCount = 128

// Studio's page plays the bytes this module writes, so nothing here needs Node
// or a package.
const utf8 = text => new TextEncoder().encode(text)
const viewOf = bytes => new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
function join(parts) {
  const bytes = new Uint8Array(parts.reduce((length, part) => length + part.length, 0))
  let offset = 0
  for (const part of parts) { bytes.set(part, offset); offset += part.length }
  return bytes
}
function toBase64(bytes) {
  let binary = ''
  for (const byte of bytes) binary += String.fromCharCode(byte)
  return btoa(binary)
}
function fromBase64(text) {
  let binary
  // atob also reads spaces and missing padding. A document keeps one spelling.
  try { binary = atob(text) } catch { throw new Error('Invalid canonical MIDI source bytes') }
  if (btoa(binary) !== text) throw new Error('Invalid canonical MIDI source bytes')
  const bytes = new Uint8Array(binary.length)
  for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index)
  return bytes
}

// The original file is immutable provenance. Edits address source events, rather
// than reducing a MIDI performance to the phrase editor's note-only schema.
const MAX_DELTA = 0x0fffffff
const integer = (value, name, min = 0, max = Number.MAX_SAFE_INTEGER) => {
  if (!Number.isSafeInteger(value) || value < min || value > max) throw new Error(`Invalid ${name}`)
  return value
}
export const channelBytes = bytes => {
  if (!Array.isArray(bytes) || !bytes.length) throw new Error('Invalid MIDI channel message')
  for (const byte of bytes) integer(byte, 'MIDI byte', 0, 255)
  const status = bytes[0]
  if (status < 0x80 || status >= 0xf0 || bytes.length !== ([0xc0, 0xd0].includes(status & 0xf0) ? 2 : 3)
      || bytes.slice(1).some(byte => byte >= 128)) throw new Error('Invalid MIDI channel message')
  return bytes
}
const tempoData = data => {
  if (!Array.isArray(data) || data.length !== 3) throw new Error('MIDI tempo needs three bytes')
  data.forEach(byte => integer(byte, 'tempo byte', 0, 255))
  if (!(data[0] * 65536 + data[1] * 256 + data[2])) throw new Error('MIDI tempo must be positive')
  return data
}
export function tempoEvent(event) {
  if (event?.kind !== 'meta' || event.type !== 0x51) return null
  const data = tempoData(event.data), micros = data[0] * 65536 + data[1] * 256 + data[2]
  return { kind: 'tempo', id: event.id, track: event.track, tick: event.tick, micros, value: 60e6 / micros }
}
export function tempoBytes(value) {
  if (!Number.isFinite(value) || value <= 0) throw new Error('Tempo BPM must be positive and finite')
  // SMF Set Tempo stores positive 24-bit microseconds per quarter note.
  // Round to the nearest representable microsecond, as JZZ.MIDI.smfBPM does.
  const micros = Math.round(60e6 / value)
  if (micros < 1 || micros > 0xffffff) throw new Error(`A MIDI file cannot hold a tempo of ${value} BPM. Its slowest is 3.6.`)
  return [micros >> 16, (micros >> 8) & 255, micros & 255]
}
const meterData = data => {
  if (!Array.isArray(data) || data.length !== 4) throw new Error('MIDI time signature needs four bytes')
  data.forEach(byte => integer(byte, 'time-signature byte', 0, 255))
  integer(data[0], 'time-signature numerator', 1, 255)
  return data
}
export function meterEvent(event) {
  // Unrecognized original metadata remains opaque and round-trips unchanged.
  if (event?.kind !== 'meta' || event.type !== 0x58 || !Array.isArray(event.data) || event.data.length !== 4
      || event.data.some(byte => !Number.isInteger(byte) || byte < 0 || byte > 255) || !event.data[0]) return null
  const [numerator, power, clocks, notated32nds] = event.data
  return { kind: 'meter', id: event.id, track: event.track, tick: event.tick,
    numerator, denominator: 2 ** power, clocks, notated32nds }
}
export function meterBytes({ numerator, denominator, clocks = 24, notated32nds = 8 }) {
  const power = Math.log2(denominator)
  if (!Number.isInteger(power) || power < 0 || power > 255 || 2 ** power !== denominator) throw new Error('Time-signature denominator must be a power of two')
  return meterData([numerator, power, clocks, notated32nds])
}
function editableMetadata(type, data) {
  switch (type) {
    case 0x51: return tempoData(data)
    case 0x58: return meterData(data)
    default: throw new Error('Only Set Tempo and Time Signature metadata can be edited')
  }
}
const tag = (bytes, offset) => String.fromCharCode(...bytes.subarray(offset, offset + 4))
function chunks(bytes, start, end, littleEndian = false, padded = false) {
  const result = []
  let offset = start
  while (offset < end) {
    if (offset + 8 > end) throw new Error('Truncated MIDI container chunk header')
    const length = viewOf(bytes).getUint32(offset + 4, littleEndian)
    const finish = offset + 8 + length, next = finish + (padded ? length % 2 : 0)
    if (next > end) throw new Error('Truncated MIDI container chunk')
    result.push({ type: tag(bytes, offset), bytes: bytes.subarray(offset, next), data: bytes.subarray(offset + 8, finish) })
    offset = next
  }
  return result
}
function trackEvents(data, track) {
  let position = 0, tick = 0, running = null, ended = false, port = 0
  const events = []
  function byte() {
    if (position >= data.length) throw new Error('Truncated MIDI event')
    return data[position++]
  }
  function variable() {
    let value = 0
    for (let n = 0; n < 4; n++) {
      const next = byte(); value = value * 128 + (next & 127)
      if (next < 128) return value
    }
    throw new Error('MIDI variable-length value exceeds four bytes')
  }
  function payload(length) {
    if (position + length > data.length) throw new Error('Truncated MIDI payload')
    const value = [...data.subarray(position, position + length)]; position += length
    return value
  }
  while (position < data.length) {
    if (ended) throw new Error('Events follow MIDI end-of-track')
    tick += variable(); integer(tick, 'MIDI absolute tick')
    let status = byte(), event
    if (status === 0xff) {
      running = null
      const type = byte()
      if (type >= 128) throw new Error('Invalid MIDI meta type')
      const bytes = payload(variable())
      event = { kind: 'meta', type, data: bytes }
      if (type === 0x2f) {
        if (bytes.length) throw new Error('Invalid MIDI end-of-track')
        ended = true
      }
      if (type === 0x21) {
        if (bytes.length !== 1 || bytes[0] >= midiPortCount) throw new Error('Invalid MIDI port meta event')
        port = bytes[0]
      }
    } else if (status === 0xf0 || status === 0xf7) {
      running = null
      event = { kind: 'sysex', status, data: payload(variable()) }
    } else {
      if (status < 128) {
        if (running === null) throw new Error('MIDI data has no running status')
        position--; status = running
      }
      if (status < 0x80 || status >= 0xf0) throw new Error('Invalid channel status in MIDI track')
      running = status
      const bytes = channelBytes([status, ...payload([0xc0, 0xd0].includes(status & 0xf0) ? 1 : 2)])
      event = { kind: 'channel', bytes }
    }
    events.push({ id: `${track}:${events.length}`, track, tick, port, ...event })
  }
  if (!ended) throw new Error('MIDI track has no end-of-track')
  return events
}
function parse(bytes) {
  let container = null, data = bytes
  if (tag(bytes, 0) === 'RIFF') {
    if (bytes.length < 12 || viewOf(bytes).getUint32(4, true) !== bytes.length - 8 || tag(bytes, 8) !== 'RMID') throw new Error('Invalid RIFF MIDI container')
    container = chunks(bytes, 12, bytes.length, true, true)
    const sources = container.filter(chunk => chunk.type === 'data')
    if (sources.length !== 1) throw new Error('RIFF MIDI requires one data chunk')
    data = sources[0].data
  }
  const parts = chunks(data, 0, data.length)
  const header = parts[0]
  if (header?.type !== 'MThd' || header.data.length < 6) throw new Error('Invalid MIDI header')
  const fields = viewOf(header.data), format = fields.getUint16(0), count = fields.getUint16(2), division = fields.getUint16(4)
  if (![0, 1, 2].includes(format) || !count || format === 0 && count !== 1) throw new Error('Invalid MIDI format or track count')
  let timing
  if (division & 0x8000) {
    const fps = 256 - (division >> 8), ticksPerFrame = division & 255
    if (![24, 25, 29, 30].includes(fps) || !ticksPerFrame) throw new Error('Invalid MIDI SMPTE division')
    timing = { kind: 'smpte', frameCode: fps, numerator: fps === 29 ? 30000 : fps, denominator: fps === 29 ? 1001 : 1, ticksPerFrame }
  } else {
    if (!division) throw new Error('Invalid MIDI PPQ division')
    timing = { kind: 'ppq', ppq: division }
  }
  const tracks = []
  for (const chunk of parts.slice(1)) if (chunk.type === 'MTrk') tracks.push(trackEvents(chunk.data, tracks.length))
  if (tracks.length !== count) throw new Error('MIDI header and actual track counts differ')
  return { bytes, container, parts, format, timing, tracks }
}
function validateSourceHeader(source) {
  if (source?.schemaVersion !== 1 || source.kind !== 'midi-source' || typeof source.name !== 'string' || !source.name.trim()
      || typeof source.original !== 'string' || !Array.isArray(source.changes) || !Array.isArray(source.insertions)) throw new Error('Invalid MIDI source document')
  if (source.notation !== undefined) {
    const notation = source.notation
    if (notation?.kind !== 'alphatex' || typeof notation.source !== 'string' || !notation.source.trim()
        || Object.keys(notation).some(key => !['kind', 'source', 'tracks'].includes(key))) throw new Error('Invalid original score notation')
    if (notation.tracks !== undefined && (!Array.isArray(notation.tracks) || !notation.tracks.length
        || new Set(notation.tracks).size !== notation.tracks.length
        || notation.tracks.some(index => !Number.isSafeInteger(index) || index < 0))) throw new Error('Invalid original score track selection')
  }
}
function original(source) {
  validateSourceHeader(source)
  return parse(fromBase64(source.original))
}
const struckKey = ({ kind, bytes }) => kind === 'channel' && [0x80, 0x90].includes(bytes[0] & 0xf0)
  ? (bytes[0] & 15) * 128 + bytes[1] : undefined
const strikes = ([status, , velocity]) => (status & 0xf0) === 0x90 && velocity > 0

const isPort = event => event.kind === 'meta' && event.type === 0x21

// An edit can end a note on the tick its key is struck again. A release written
// after that attack ends the new note too, in most synthesizers. Where an edit
// touched one of them, the releases of the notes that sound go before the attack.
// They keep their order, and so every note its release.
function releaseFirst(track, edited) {
  const sounding = new Map()
  let port = 0
  for (let index = 0; index < track.length; index++) {
    const event = track[index], key = struckKey(event)
    if (isPort(event)) port = event.data[0]
    if (key === undefined) continue
    const lane = port + ' ' + key, held = sounding.get(lane) ?? 0
    if (held && strikes(event.bytes)) {
      const releases = []
      let next = index + 1
      for (; releases.length < held && track[next]?.tick === event.tick && !isPort(track[next]); next++) {
        if (struckKey(track[next]) === key && !strikes(track[next].bytes)) releases.push(track[next])
      }
      if (releases.length && [event, ...releases].some(edited)) {
        const others = track.slice(index, next).filter(other => !releases.includes(other))
        for (const [place, moved] of [...releases, ...others].entries()) track[index + place] = moved
      }
    }
    sounding.set(lane, strikes(track[index].bytes) ? held + 1 : Math.max(0, held - 1))
  }
}
// Explicit permutations can move controllers across a port event. Record
// their routes before applying that track's orders, without indexing others.
function orderTrack(track, trackIndex, end, orderedGroups) {
  const baselinePorts = new Map()
  let baselinePort = 0
  for (const event of track) {
    if (event.kind === 'meta' && event.type === 0x21) baselinePort = event.data[0]
    baselinePorts.set(event.id, baselinePort)
  }
  const ordered = []
  for (let start = 0; start < track.length;) {
    let finish = start + 1
    while (finish < track.length && track[finish].tick === track[start].tick) finish++
    const group = track.slice(start, finish), key = `${trackIndex}:${track[start].tick}`, order = orderedGroups.get(key)
    if (order) {
      const movable = group.filter(event => event !== end), byID = new Map(movable.map(event => [event.id, event]))
      if (order.events.length !== movable.length || order.events.some(id => !byID.has(id))) throw new Error('MIDI order must name every non-end event at its track and tick')
      const reordered = order.events.map(id => byID.get(id))
      const protectedIDs = values => values.filter(event => !expressionEvent(event)).map(event => event.id)
      const expected = protectedIDs(movable), actual = protectedIDs(reordered)
      if (expected.length !== actual.length || expected.some((id, index) => id !== actual[index])) throw new Error('MIDI expression order cannot reorder notes, metadata or SysEx')
      for (const event of reordered) ordered.push(event)
      if (group.includes(end)) ordered.push(end)
      orderedGroups.delete(key)
    } else for (const event of group) ordered.push(event)
    start = finish
  }
  return { ordered, baselinePorts }
}
// `asStored` leaves the events of a tick in the order a document stores.
function materialize(source, { asStored = false, tickOf } = {}, parsed = original(source)) {
  const orders = source.orders === undefined ? [] : source.orders
  if (!Array.isArray(orders)) throw new Error('Invalid MIDI event orders')
  // trackEvents already checked the deltas, port changes and final end
  // marker. With no edits or clock remapping the file is in playing order.
  if (!tickOf && !orders.length && !source.changes.length && !source.insertions.length) return parsed
  const orderedGroups = new Map(), orderedTracks = new Set()
  for (const order of orders) {
    integer(order?.track, 'ordered MIDI track', 0, parsed.tracks.length - 1); integer(order.tick, 'ordered MIDI tick')
    if (Object.keys(order).some(key => !['track', 'tick', 'events'].includes(key)) || !Array.isArray(order.events)
        || order.events.length < 2 || order.events.some(id => typeof id !== 'string') || new Set(order.events).size !== order.events.length) {
      throw new Error('MIDI order requires a unique event permutation')
    }
    const key = `${order.track}:${order.tick}`
    if (orderedGroups.has(key)) throw new Error('Duplicate MIDI event order')
    orderedGroups.set(key, order)
    orderedTracks.add(order.track)
  }
  const changed = new Map(), touched = new Set()
  for (const patch of source.changes) {
    // trackEvents assigns the original track and ordinal as the event ID.
    // Check the full ID too: "00:1" and "0:1:2" are not aliases of "0:1".
    const id = patch?.id
    const [track, ordinal] = typeof id === 'string' ? id.split(':', 2) : []
    const event = parsed.tracks[Number(track)]?.[Number(ordinal)]
    if (!event || event.id !== id || !(event.kind === 'channel' || event.kind === 'meta' && [0x51, 0x58].includes(event.type)) || changed.has(id)) throw new Error('Invalid or duplicate MIDI source edit')
    touched.add(event.track)
    if (patch.removed === true) {
      if (Object.keys(patch).some(key => !['id', 'removed'].includes(key))) throw new Error('Removed MIDI event cannot also change')
      changed.set(patch.id, null)
    } else {
      const field = event.kind === 'channel' ? 'bytes' : 'data'
      if (Object.keys(patch).some(key => !['id', 'tick', field].includes(key))) throw new Error('Unknown MIDI source edit field')
      const payload = event.kind === 'channel' ? channelBytes(patch.bytes) : editableMetadata(event.type, patch.data)
      changed.set(patch.id, { ...event, tick: integer(patch.tick, 'edited MIDI tick'), [field]: [...payload] })
    }
  }
  const tracks = parsed.tracks.slice()
  for (const index of touched) {
    const track = []
    for (const event of tracks[index]) {
      const replacement = changed.get(event.id)
      if (replacement !== null) track.push(replacement ?? event)
    }
    tracks[index] = track
  }
  // Original IDs are numeric pairs, inserted IDs are in their own namespace.
  const inserted = new Set()
  for (const event of source.insertions) {
    const meta = event?.kind === 'meta'
    if (typeof event?.id !== 'string' || !event.id.startsWith('new:') || inserted.has(event.id)
        || Object.keys(event).some(key => !(meta ? ['id', 'track', 'tick', 'kind', 'type', 'data'] : ['id', 'track', 'tick', 'bytes']).includes(key))) throw new Error('Invalid inserted MIDI event')
    inserted.add(event.id)
    integer(event.track, 'inserted MIDI track', 0, tracks.length - 1)
    touched.add(event.track)
    const payload = meta ? { kind: 'meta', data: [...editableMetadata(event.type, event.data)] } : { kind: 'channel', bytes: [...channelBytes(event.bytes)] }
    tracks[event.track].push({ ...event, ...payload, tick: integer(event.tick, 'inserted MIDI tick'), port: 0 })
  }
  // Stable ordering retains original same-tick controller/note order. Inserted
  // events follow existing events at that tick and precede the end marker.
  for (const [trackIndex, track] of tracks.entries()) {
    // Original events already have their stable order, port and end marker.
    // A timing transform, unlike a local edit, can affect any track.
    const reorder = orderedTracks.has(trackIndex)
    if (!tickOf && !reorder && !touched.has(trackIndex)) continue
    // Apply Studio's non-note clock before the stable sort. Sorting keys
    // and controllers separately would lose their order at the same tick.
    if (tickOf) for (const event of track) event.tick = integer(tickOf(event), 'MIDI event tick')
    const end = track.find(event => event.kind === 'meta' && event.type === 0x2f)
    for (const event of track) end.tick = Math.max(end.tick, event.tick)
    track.sort((a, b) => a.tick - b.tick || Number(a === end) - Number(b === end))
    const { ordered, baselinePorts } = reorder ? orderTrack(track, trackIndex, end, orderedGroups) : { ordered: track }
    if (!asStored && touched.has(trackIndex)) releaseFirst(ordered, event => changed.has(event.id) || inserted.has(event.id))
    tracks[trackIndex] = ordered
    let port = 0
    for (const event of ordered) {
      if (event.kind === 'meta' && event.type === 0x21) port = event.data[0]
      if (event.kind === 'channel' && baselinePorts && port !== baselinePorts.get(event.id)) throw new Error('MIDI event order changes its source port')
      if (event.kind === 'channel' && changed.has(event.id) && port !== event.port) {
        throw new Error('MIDI edit changes the original source port; explicit route edits are not supported')
      }
      event.port = port
    }
  }
  if (orderedGroups.size) throw new Error('MIDI order has no matching source events')
  return { ...parsed, tracks }
}
export function importMidiSource(bytes, { name = 'Imported MIDI', notation, sound } = {}) {
  if (!(bytes instanceof Uint8Array)) throw new Error('MIDI import requires bytes')
  const source = { schemaVersion: 1, kind: 'midi-source', name, original: toBase64(bytes), changes: [], insertions: [], ...(notation === undefined ? {} : { notation: structuredClone(notation) }), ...(sound === undefined ? {} : { sound: structuredClone(sound) }) }
  materialize(source)
  return source
}
export function validateMidiSource(source) { materialize(source); return source }
function vlq(value) {
  integer(value, 'MIDI delta', 0, MAX_DELTA)
  const bytes = [value & 127]
  while ((value = Math.floor(value / 128))) bytes.unshift((value & 127) | 128)
  return bytes
}
function chunk(type, data, littleEndian = false, padded = false) {
  const header = new Uint8Array(8)
  header.set(utf8(type))
  viewOf(header).setUint32(4, integer(data.length, 'MIDI chunk length', 0, 0xffffffff), littleEndian)
  return join([header, data, ...(padded && data.length % 2 ? [Uint8Array.of(0)] : [])])
}
function headerChunk(format, tracks, division) {
  const data = new Uint8Array(6), fields = viewOf(data)
  fields.setUint16(0, format); fields.setUint16(2, tracks); fields.setUint16(4, division)
  return chunk('MThd', data)
}
function* encodedEvents(events) {
  let previous = 0
  for (const event of events) {
    let delta = integer(event.tick - previous, 'MIDI delta')
    // SMF deltas are 28-bit VLQs, not absolute tick limits. Empty sequencer
    // metadata preserves longer gaps without a wire message or tempo change.
    while (delta > MAX_DELTA) {
      yield Uint8Array.from([...vlq(MAX_DELTA), 0xff, 0x7f, 0]); delta -= MAX_DELTA
    }
    previous = event.tick
    const message = event.kind === 'channel' ? event.bytes
      : [...(event.kind === 'meta' ? [0xff, event.type] : [event.status]), ...vlq(event.data.length), ...event.data]
    yield Uint8Array.from([...vlq(delta), ...message])
  }
}
function encodeTrack(events) { return chunk('MTrk', join([...encodedEvents(events)])) }
// Match performanceMidi: muting a lane takes away its keys, including
// note-on with zero velocity. Timing, pedal, setup and SysEx still play.
function encodeAudibleTrack(events, muted) {
  if (!muted) return encodeTrack(events)
  return encodeTrack(events.filter(event => {
    if (event.kind !== 'channel') return true
    const status = event.bytes[0], type = status & 0xf0
    return (type !== 0x80 && type !== 0x90) || !(muted & (1 << (status & 15)))
  }))
}
// A track on a channel of its own can be edited as a one-track SMF.
// Its ordinal event IDs are the same apart from the track prefix. A shared
// channel can release a note in a different track, so leave those files whole.
function indexIndependentTracks(source) {
  const { format, timing, tracks } = original(source)
  if (format !== 1 || timing.kind !== 'ppq' || tracks.length < 2) return
  const owners = new Map()
  let end = 0
  for (const [index, track] of tracks.entries()) {
    end = Math.max(end, track.at(-1).tick)
    for (const event of track) {
      if (isPort(event)) return
      if (event.kind === 'meta' && event.type === 0x51) tempoEvent(event)
      if (event.kind !== 'channel') continue
      const channel = event.bytes[0] & 15
      if (owners.has(channel) && owners.get(channel) !== index) return
      owners.set(channel, index)
    }
  }
  const header = headerChunk(1, tracks.length, timing.ppq)
  const single = headerChunk(0, 1, timing.ppq)
  const originalTracks = tracks.map(encodeTrack)
  // Keep one muted rendering per track. The full first track with a
  // padded end must survive mute and solo too. Never cache an edit.
  const mutedTracks = new Map()
  let paddedFirst
  function variant(index, mask, pad) {
    const prior = mask ? mutedTracks.get(index) : paddedFirst
    if (prior?.mask === mask && prior.pad === pad) return prior.bytes
    const events = parse(join([single, originalTracks[index]])).tracks[0]
    if (pad) events.at(-1).tick = pad
    const bytes = encodeAudibleTrack(events, mask)
    if (mask) mutedTracks.set(index, { mask, pad, bytes })
    else paddedFirst = { mask, pad, bytes }
    return bytes
  }
  return {
    encode(edits, lasts, audible) {
      const changes = new Map(), named = new Set()
      for (const edit of edits) {
        // Structural changes and edits referring to an earlier round must
        // still go through the complete document.
        if (edit?.kind !== 'change' || edit.nextId !== undefined || named.has(edit.id) || typeof edit.id !== 'string') return
        const [index, ordinal] = edit.id.split(':', 2).map(Number)
        if (!originalTracks[index] || edit.id !== index + ':' + ordinal) return
        named.add(edit.id)
        if (!changes.has(index)) changes.set(index, [])
        const { tick, ...values } = edit
        changes.get(index).push({ ...values, id: '0:' + ordinal, start: tick })
      }
      // Different lanes within a single MTrk can be soloed separately.
      const muted = new Map()
      for (const [channel, index] of owners) {
        if (!audible(index, channel)) muted.set(index, (muted.get(index) ?? 0) | (1 << channel))
      }
      // All edits are relative to the saved file, including after undo.
      // Never transfer a cached buffer or apply a delta to the previous mix.
      const output = originalTracks.slice()
      let horizon = end, first
      for (const [index, local] of changes) {
        const track = importMidiSource(join([single, originalTracks[index]]))
        const updated = materialize(editMidiSourceNotes(track, local)).tracks[0]
        horizon = Math.max(horizon, updated.at(-1).tick)
        if (index === 0) first = updated
        else output[index] = encodeAudibleTrack(updated, muted.get(index))
      }
      // The editor may round a short final bar up. As in performanceMidi,
      // extend only the first end marker, and only beyond the edited song.
      const tail = lasts > horizon ? lasts : 0
      if (first) {
        if (tail) first.at(-1).tick = tail
        output[0] = encodeAudibleTrack(first, muted.get(0))
      } else if (tail && !muted.has(0)) output[0] = variant(0, 0, tail)
      for (const [index, mask] of muted) {
        if (!changes.has(index)) output[index] = variant(index, mask, index === 0 ? tail : 0)
      }
      return join([header, ...output])
    },
  }
}
// Cache just the canonical MTrk chunks for one pristine file. A project save
// can replace patches without changing its original bytes, so check the
// envelope on every request. Undefined asks the caller for a full render.
export function independentMidiTracks() {
  let original, independent
  return (source, edits, lasts, audible) => {
    validateSourceHeader(source)
    if (source.original !== original) original = independent = undefined
    if (source.notation !== undefined || source.changes.length || source.insertions.length ||
        (source.orders !== undefined && !(Array.isArray(source.orders) && !source.orders.length))) return
    if (original === undefined) {
      independent = indexIndependentTracks(source)
      original = source.original
    }
    return independent?.encode(edits, lasts, audible)
  }
}
function fallbackTrackNamePrefix(events, name) {
  if (typeof name !== 'string' || !name || events.some(event => event.kind === 'meta' && event.type === 3)) return null
  const label = { kind: 'meta', tick: 0, type: 3, data: utf8(name) }
  return join([...encodedEvents([label])])
}

export function midiSourceFromEvents(events, { ppq, ...options } = {}) {
  return midiSourceFromTracks([events], { ppq, ...options })
}
export function midiSourceFromTracks(tracks, { ppq, ...options } = {}) {
  integer(ppq, 'MIDI PPQ', 1, 0x7fff)
  if (!Array.isArray(tracks)) throw new Error('MIDI source needs tracks')
  integer(tracks.length, 'MIDI track count', 1, 0xffff)
  for (const events of tracks) {
    if (!Array.isArray(events)) throw new Error('MIDI source needs ordered events')
    for (const event of events) {
      integer(event.tick, 'MIDI absolute tick')
      if (event.kind === 'channel') channelBytes(event.bytes)
      else if (event.kind === 'meta') {
        integer(event.type, 'MIDI meta type', 0, 127)
        if (!Array.isArray(event.data)) throw new Error('MIDI metadata needs bytes')
        event.data.forEach(byte => integer(byte, 'MIDI meta byte', 0, 255))
      } else if (event.kind === 'sysex') {
        if (![0xf0, 0xf7].includes(event.status) || !Array.isArray(event.data)) throw new Error('Invalid MIDI exclusive event')
        event.data.forEach(byte => integer(byte, 'MIDI exclusive byte', 0, 255))
      } else throw new Error('Unknown MIDI source event')
    }
  }
  return importMidiSource(join([headerChunk(tracks.length === 1 ? 0 : 1, tracks.length, ppq), ...tracks.map(encodeTrack)]), options)
}


// New SMF documents share the provenance editor's raw-event encoder. It emits
// explicit statuses across metadata/SysEx and retains F7 escape packet bytes.
export async function encodeMidiFile({ division, tracks, extraChunks = [], fallbackTrackNames }, { checkpoint } = {}) {
  integer(division, 'MIDI PPQ division', 1, 0x7fff)
  integer(tracks.length, 'MIDI track count', 1, 0xffff)
  const parts = [headerChunk(1, tracks.length, division)]
  for (const [index, events] of tracks.entries()) {
    const prefix = fallbackTrackNamePrefix(events, fallbackTrackNames?.[index])
    const bytes = prefix ? [prefix] : []
    for (const event of encodedEvents(events)) {
      if (checkpoint != null) await checkpoint()
      bytes.push(event)
    }
    parts.push(chunk('MTrk', join(bytes)))
  }
  return join([...parts, ...extraChunks.map(value => chunk(value.type, value.data))])
}
export function exportMidiSource(source, options) {
  return encodeSource(source, materialize(source), options)
}
function encodeSource(source, parsed, { additionalTracks = [], fallbackTrackNames } = {}) {
  if (!fallbackTrackNames?.length && !additionalTracks.length && !source.changes.length && !source.insertions.length && !source.orders?.length) return Uint8Array.from(parsed.bytes)
  const touched = new Set([...source.insertions.map(event => event.track), ...(source.orders ?? []).map(order => order.track)])
  for (const patch of source.changes) touched.add(Number(patch.id.split(':')[0]))
  let index = 0
  const parts = parsed.parts.map(part => {
    if (part.type !== 'MTrk') return part.bytes
    const track = index++
    const events = parsed.tracks[track]
    const prefix = fallbackTrackNamePrefix(events, fallbackTrackNames?.[track])
    if (!touched.has(track) && !prefix) return part.bytes
    const data = touched.has(track) ? join([...encodedEvents(events)]) : part.data
    return chunk('MTrk', prefix ? join([prefix, data]) : data)
  })
  if (additionalTracks.length) {
    if (parsed.format === 2 && parsed.tracks.length > 1) throw new Error('Choose a single performance before adding parts')
    const count = integer(parsed.tracks.length + additionalTracks.length, 'MIDI track count', 1, 65535)
    const header = parsed.parts[0].data.slice(), fields = viewOf(header)
    fields.setUint16(0, 1); fields.setUint16(2, count)
    parts[0] = chunk('MThd', header)
    for (const track of additionalTracks) parts.push(encodeTrack(track))
  }
  const smf = join(parts)
  if (!parsed.container) return smf
  return chunk('RIFF', join([utf8('RMID'), ...parsed.container.map(part => part.type === 'data' ? chunk('data', smf, true, true) : part.bytes)]), true)
}
// A selected performance for synchronous PPQ hosts. Original bytes and
// provenance remain in the document and exportMidiSource().
export function exportMidiSourcePattern(source, options = {}) {
  const parsed = materialize(source), performance = midiSourcePattern(source, options)
  let tracks = parsed.format === 2 ? [parsed.tracks[performance.pattern]] : parsed.tracks
  let division = parsed.timing.ppq
  if (parsed.timing.kind === 'smpte') {
    const timing = parsed.timing
    // One quarter per second (1001/1000 for drop-frame) preserves every
    // source tick. SMPTE ignores the source tempo events.
    division = (timing.frameCode === 29 ? 30 : timing.frameCode) * timing.ticksPerFrame
    const tempo = timing.frameCode === 29 ? 1001000 : 1000000
    tracks = tracks.map(events => events.filter(event => event.kind !== 'meta' || event.type !== 0x51))
    tracks = [[{ tick: 0, kind: 'meta', type: 0x51, data: [tempo >> 16, (tempo >> 8) & 255, tempo & 255] },
      { tick: performance.ticks, kind: 'meta', type: 0x2f, data: [] }], ...tracks]
  }
  return join([headerChunk(tracks.length === 1 ? 0 : 1, tracks.length, division), ...tracks.map(encodeTrack)])
}
export function midiSourcePattern(source, { pattern, tickOf } = {}) {
  return patternOf(materialize(source, { tickOf }), pattern)
}
function patternOf(parsed, pattern) {
  if (parsed.format === 2 && parsed.tracks.length > 1 && pattern === undefined) throw new Error('Select a format-2 MIDI pattern explicitly')
  const selected = pattern ?? 0
  integer(selected, 'MIDI pattern', 0, parsed.format === 2 ? parsed.tracks.length - 1 : 0)
  const events = (parsed.format === 2 ? parsed.tracks[selected] : parsed.tracks.flat())
    .sort((a, b) => a.tick - b.tick || a.track - b.track)
  let tick = 0, seconds = 0, micros = 500000
  const diagnostics = [], active = new Map(), notes = []
  for (const event of events) {
    seconds = parsed.timing.kind === 'ppq' ? seconds + (event.tick - tick) / parsed.timing.ppq * micros / 1e6
      : event.tick * parsed.timing.denominator / parsed.timing.numerator / parsed.timing.ticksPerFrame
    event.seconds = seconds; tick = event.tick
    if (event.kind === 'meta' && event.type === 0x51) micros = tempoEvent(event).micros
    if (event.kind !== 'channel') continue
    const [status, key, velocity] = event.bytes, type = status & 0xf0, channel = status & 15
    const identity = `${event.port}:${channel}:${key}`
    if (type === 0x90 && velocity > 0) {
      const held = active.get(identity) ?? []
      if (held.length) diagnostics.push({ kind: 'overlapping-key', event: event.id })
      held.push(event); active.set(identity, held)
    } else if (type === 0x80 || type === 0x90 && velocity === 0) {
      const held = active.get(identity), on = held?.shift()
      if (!on) { diagnostics.push({ kind: 'unmatched-note-off', event: event.id }); continue }
      notes.push({ id: on.id, off: event.id, track: on.track, port: on.port, channel, pitch: key, velocity: on.bytes[2],
        start: on.tick, duration: event.tick - on.tick, seconds: on.seconds, durationSeconds: event.seconds - on.seconds })
    }
  }
  for (const held of active.values()) for (const event of held) diagnostics.push({ kind: 'unclosed-note', event: event.id })
  return { format: parsed.format, timing: parsed.timing, patterns: parsed.format === 2 ? parsed.tracks.length : 1,
    pattern: selected, events, notes, diagnostics, ticks: tick, seconds }
}
const trackName = new TextDecoder('utf-8', { ignoreBOM: true })
// Each track and channel the file came with events on, in the order they play,
// whatever has been edited since.
export function midiSourceLanes(source) {
  return lanesOf(original(source))
}
function lanesOf(parsed) {
  const events = parsed.tracks.flat().filter(({ kind }) => kind === 'channel')
  const lanes = new Map()
  for (const { track, bytes } of events.sort((a, b) => a.tick - b.tick || a.track - b.track)) {
    const lane = { track, channel: bytes[0] & 15 }
    lanes.set(lane.track + ' ' + lane.channel, lane)
  }
  return [...lanes.values()]
}
export function midiSourceInfo(source) {
  return infoOf(materialize(source))
}
function infoOf(parsed) {
  return { format: parsed.format, timing: parsed.timing, patterns: parsed.format === 2 ? parsed.tracks.length : 1,
    tracks: parsed.tracks.map((events, index) => ({ index,
      name: trackName.decode(Uint8Array.from(events.find(event => event.kind === 'meta' && event.type === 3)?.data ?? [])) || `Track ${index + 1}` })) }
}
// Read the original lanes before applying removals. The editor needs them
// even for an emptied track. Each read owns its events, including the
// computed playback times. Nothing is cached on a mutable source document.
export function midiSourceProjection(source) {
  const file = original(source)
  const lanes = lanesOf(file)
  const parsed = materialize(source, {}, file)
  return { lanes, info: infoOf(parsed), performance: patternOf(parsed) }
}
export function editMidiSourceNote(source, edit = {}) { return editMidiSourceNotes(source, [edit], { pattern: edit.pattern }) }

// File events retain their positions relative to simultaneous controls.
// A tie can join the attack and release of two different original notes,
// so recover the two event IDs of the deleted performance independently.
export function removedSourceNotes(source, pattern) {
  const removed = new Set(source.changes.filter(edit => edit.removed).map(edit => edit.id))
  const attacks = new Map(), releases = new Map()
  if (removed.size < 2) return { attacks, releases }
  const raw = midiSourcePattern({ ...source, changes: [], insertions: [], orders: undefined }, { pattern })
  const events = new Map(raw.events.map(e => [e.id, e]))
  for (const note of raw.notes) {
    if (removed.has(note.id)) attacks.set(note.id, { note, on: events.get(note.id) })
    if (removed.has(note.off)) releases.set(note.off, events.get(note.off))
  }
  return { attacks, releases }
}

export function editMidiSourceNotes(source, edits, { pattern } = {}) {
  const info = materialize(source), performance = patternOf(info, pattern)
  const notes = new Map(performance.notes.map(note => [note.id, note]))
  const { next, insert, place, finish } = sourcePatch(source)
  const events = new Map(performance.events.map(event => [event.id, event])), ports = performance.events.filter(isPort)
  const targets = new Map()
  let removed
  for (const edit of edits) {
    const { id, kind = 'change', pitch, velocity, start, duration } = edit
    if (kind === 'insert') {
      const track = integer(edit.track, 'MIDI insertion track', 0, info.tracks.length - 1)
      if (info.format === 2 && track !== performance.pattern) throw new Error('Insert into the selected MIDI pattern')
      const channel = integer(edit.channel, 'MIDI insertion channel', 0, 15)
      const key = integer(pitch, 'MIDI note pitch', 0, 127), vel = integer(velocity, 'MIDI note velocity', 1, 127)
      const at = integer(start, 'MIDI note start'), end = integer(at + integer(duration, 'MIDI note duration', 0), 'MIDI note end')
      const release = edit.release ?? { kind: 'note-off', velocity: 0 }
      let releaseBytes
      switch (release.kind) {
        case 'note-off': releaseBytes = [0x80 | channel, key, integer(release.velocity, 'MIDI release velocity', 0, 127)]; break
        case 'note-on-zero': releaseBytes = [0x90 | channel, key, 0]; break
        default: throw new Error('Unknown MIDI note release form')
      }
      const on = insert(track, at, [0x90 | channel, key, vel], id), off = insert(track, end, releaseBytes)
      // Insertions follow existing same-tick metadata, so the active port at
      // their start is the source route they must retain through their note-off.
      const port = ports.findLast(event => event.track === track && event.tick <= at)?.data[0] ?? 0
      targets.set(on, { off, port }); continue
    }
    if (kind === 'restore') removed ??= removedSourceNotes(source, pattern)
    const restored = kind === 'restore' ? removed.attacks.get(id) : undefined
    const note = kind === 'restore' ? restored?.note : notes.get(id)
    if (!note || targets.has(id)) throw new Error('No unique paired MIDI note selected')
    const on = restored?.on ?? events.get(note.id)
    const off = restored ? removed.releases.get(edit.off) : events.get(note.off)
    if (!off || off.port !== note.port || (off.bytes[0] & 15) !== note.channel)
      throw new Error('The original MIDI release is not available on this route')
    if (kind === 'tie') {
      const second = notes.get(edit.nextId)
      if (!second || targets.has(second.id) || note.track !== second.track || note.port !== second.port
          || note.channel !== second.channel || note.pitch !== second.pitch || !note.duration || !second.duration
          || note.start + note.duration !== second.start) throw new Error('Tie two adjacent notes on the same track, MIDI port, channel and pitch')
      const end = second.start + second.duration
      if (performance.notes.some(n => n !== note && n !== second && n.pitch === note.pitch && n.channel === note.channel && n.port === note.port
          && n.start < end && (n.start + n.duration > note.start || n.start === note.start))) {
        throw new Error('Cannot tie overlapping notes on the same MIDI key')
      }
      // Keep the outer events in place, including the final release velocity,
      // encoding, track and order relative to controllers at the same tick.
      place(off, { removed: true }); place(events.get(second.id), { removed: true })
      targets.set(id, { off: second.off, port: note.port }); targets.set(second.id, null)
    } else if (kind === 'remove') { place(on, { removed: true }); place(off, { removed: true }); targets.set(id, null) }
    else if (kind === 'change' || kind === 'restore') {
      const key = integer(pitch ?? note.pitch, 'MIDI note pitch', 0, 127), vel = integer(velocity ?? note.velocity, 'MIDI note velocity', 1, 127)
      const at = integer(start ?? note.start, 'MIDI note start'), length = integer(duration ?? note.duration, 'MIDI note duration', 0)
      const end = integer(at + length, 'MIDI note end')
      place(on, { tick: at, bytes: [on.bytes[0], key, vel] })
      place(off, { tick: end, bytes: [off.bytes[0], key, off.bytes[2]] })
      targets.set(id, { off: off.id, port: note.port })
    } else throw new Error('Unknown MIDI note edit')
  }
  // Reject unrepresentable deltas and edits that would silently pair the changed
  // key with a different source note-off or move it across a source port change.
  finish()
  const checked = materialize(next)
  encodeSource(next, checked)
  const pairs = new Map(patternOf(checked, pattern).notes.map(note => [note.id, note]))
  for (const [on, expected] of targets) {
    if (expected !== null && (pairs.get(on)?.off !== expected.off || pairs.get(on)?.port !== expected.port)) {
      throw new Error('MIDI edit changes note-off pairing or source port')
    }
  }
  return next
}

function sourcePatch(source) {
  const next = structuredClone(source), used = new Set(next.insertions.map(event => event.id))
  const changes = new Map(next.changes.map(event => [event.id,event]))
  const insertions = new Map(next.insertions.map(event => [event.id,event]))
  let number = 1
  const detach = id => {
    if (!next.orders) return
    next.orders = next.orders.map(order => ({ ...order, events: order.events.filter(event => event !== id) })).filter(order => order.events.length > 1)
    if (!next.orders.length) delete next.orders
  }
  const append = (id, track, tick) => {
    const order = next.orders?.find(order => order.track === track && order.tick === tick)
    if (order) order.events.push(id)
  }
  const add = (track, tick, payload, requestedId) => {
    let id = requestedId
    if (id === undefined) {
      while (used.has(`new:${number}`)) number++
      id = `new:${number++}`
    } else if (typeof id !== 'string' || !id.startsWith('new:') || id.length === 4 || used.has(id)) {
      throw new Error('Expected a unique new MIDI insertion ID')
    }
    used.add(id)
    insertions.set(id,{ id, track, tick, ...payload }); append(id, track, tick); return id
  }
  const insert = (track, tick, bytes, id) => add(track, tick, { bytes }, id)
  const insertMeta = (track, tick, type, data) => add(track, tick, { kind: 'meta', type, data })
  const place = (event, value) => {
    if (value.removed || value.tick !== event.tick || changes.get(event.id)?.removed) {
      detach(event.id)
      if (!value.removed) append(event.id, event.track, value.tick)
    }
    if (insertions.has(event.id)) {
      if (value.removed) insertions.delete(event.id)
      else insertions.set(event.id,{ id: event.id, track: event.track,
        ...(event.kind === 'meta' ? { kind: 'meta', type: event.type } : {}), ...value })
    } else {
      changes.delete(event.id)
      changes.set(event.id,{ id: event.id, ...value })
    }
  }
  const finish = () => {
    next.changes = [...changes.values()]
    next.insertions = [...insertions.values()]
    if (!next.orders) return
    // Retimed/inserted notes and metadata retain their natural mutual order.
    // Expressions keep the explicit slots in the reconciled permutation.
    const natural = materialize({ ...next, orders: undefined }, { asStored: true })
    for (const order of next.orders) {
      const group = natural.tracks[order.track].filter(event => event.tick === order.tick && !(event.kind === 'meta' && event.type === 0x2f))
      const byID = new Map(group.map(event => [event.id, event]))
      const protectedIDs = group.filter(event => !expressionEvent(event)).map(event => event.id)
      let index = 0
      order.events = order.events.map(id => expressionEvent(byID.get(id)) ? id : protectedIDs[index++])
    }
  }
  return { next, insert, insertMeta, place, finish }
}

export function editMidiSourceTempos(source, edits, { pattern } = {}) {
  const performance = midiSourcePattern(source, { pattern }), events = new Map(performance.events.map(event => [event.id, event]))
  const { next, insertMeta, place, finish } = sourcePatch(source), used = new Set()
  for (const edit of edits) {
    if (edit.kind === 'insert') {
      const track = performance.format === 2 ? performance.pattern : 0
      insertMeta(track, integer(edit.tick, 'tempo tick'), 0x51, tempoBytes(edit.value))
      continue
    }
    const event = events.get(edit.id), value = tempoEvent(event)
    if (!value || used.has(edit.id)) throw new Error('Select a unique tempo event in this pattern')
    used.add(edit.id)
    if (edit.kind === 'remove') place(event, { removed: true })
    else if (edit.kind === 'change') place(event, { tick: integer(edit.tick ?? event.tick, 'tempo tick'), data: edit.value === undefined ? [...event.data] : tempoBytes(edit.value) })
    else throw new Error('Unknown MIDI tempo edit')
  }
  finish(); exportMidiSource(next); midiSourcePattern(next, { pattern })
  return next
}

export function editMidiSourceMeters(source, edits, { pattern } = {}) {
  const performance = midiSourcePattern(source, { pattern }), events = new Map(performance.events.map(event => [event.id, event]))
  const { next, insertMeta, place, finish } = sourcePatch(source), used = new Set()
  for (const edit of edits) {
    if (edit.kind === 'insert') {
      insertMeta(performance.format === 2 ? performance.pattern : 0, integer(edit.tick, 'meter tick'), 0x58, meterBytes(edit.value))
      continue
    }
    const event = events.get(edit.id), value = meterEvent(event)
    if (!value || used.has(edit.id)) throw new Error('Select a unique time-signature event in this pattern')
    used.add(edit.id)
    if (edit.kind === 'remove') place(event, { removed: true })
    else if (edit.kind === 'change') place(event, { tick: integer(edit.tick ?? event.tick, 'meter tick'), data: meterBytes({ ...value, ...edit.value }) })
    else throw new Error('Unknown MIDI time-signature edit')
  }
  finish(); exportMidiSource(next); midiSourcePattern(next, { pattern })
  return next
}

// A complete same-tick permutation has no dangling anchors or cycles. Edits
// reconcile membership; only this explicit operation changes relative order.
export function orderMidiSourceExpression(source, { id, before }, { pattern } = {}) {
  const performance = midiSourcePattern(source, { pattern }), selected = performance.events.find(event => event.id === id)
  if (!expressionEvent(selected)) throw new Error('Select an expression event in this MIDI pattern')
  const beside = event => event.track === selected.track && event.tick === selected.tick && !(event.kind === 'meta' && event.type === 0x2f)
  const group = performance.events.filter(beside)
  const next = structuredClone(source), remaining = (next.orders ?? []).filter(order => order.track !== selected.track || order.tick !== selected.tick)
  if (before !== null) {
    const target = group.find(event => event.id === before)
    if (!target || target.id === id) throw new Error('Choose another non-end event at the same track and tick')
    // A release that plays before the attack of its key can be stored after it.
    const after = new Set(group.slice(group.indexOf(target)).map(event => event.id))
    const events = materialize(source, { asStored: true }).tracks[selected.track].filter(event => beside(event) && event.id !== id).map(event => event.id)
    events.splice(events.findIndex(event => after.has(event)), 0, id)
    remaining.push({ track: selected.track, tick: selected.tick, events })
  }
  if (remaining.length) next.orders = remaining
  else delete next.orders
  exportMidiSource(next)
  return next
}

export function editMidiSourceExpressions(source, edits, { pattern } = {}) {
  const performance = midiSourcePattern(source, { pattern }), info = midiSourceInfo(source)
  const events = new Map(performance.events.map(event => [event.id, event]))
  const { next, insert, place, finish } = sourcePatch(source), targets = new Map()
  for (const edit of edits) {
    const { id, kind } = edit
    if (kind === 'insert') {
      const track = integer(edit.track, 'MIDI insertion track', 0, info.tracks.length - 1)
      if (info.format === 2 && track !== performance.pattern) throw new Error('Insert into the selected MIDI pattern')
      insert(track, integer(edit.tick, 'expression tick'), expressionMessage(edit.message)); continue
    }
    const event = events.get(id), message = expressionEvent(event)
    if (!message || targets.has(id)) throw new Error('Select a unique expression event in this pattern')
    if (kind === 'remove') { place(event, { removed: true }); targets.set(id, null) }
    else if (kind === 'change') {
      place(event, { tick: integer(edit.tick ?? event.tick, 'expression tick'), bytes: expressionMessage(edit.message ?? message) })
      targets.set(id, event.port)
    } else throw new Error('Unknown MIDI expression edit')
  }
  finish(); exportMidiSource(next)
  const changed = new Map(midiSourcePattern(next, { pattern }).events.map(event => [event.id, event]))
  for (const [id, port] of targets) {
    if (port !== null && changed.get(id)?.port !== port) {
      throw new Error('MIDI expression move changes its source port')
    }
  }
  return next
}
