// A Cubase project as a Studio library source. The CPR itself is kept as it
// is; from it come the backing MIDI that Studio plays and Keepers read as
// tracks, and a summary of the arrangement for everything MIDI cannot hold.
import { basename, extname } from 'node:path'
import { encodeMidiFile } from './midi-source.mjs'
import { inspectCubaseProject } from './studio-web/cubase-project.mjs'
import { secondsAtTick, tickAtSeconds, ticksPerQuarter } from './studio-web/cubase-timeline.mjs'

// Standard MIDI files have no tempo ramps and place events at whole ticks.
// A ramp is played as a step at every sixteenth, each step lasting exactly as
// long as the ramp does there; a tempo change between ticks moves to the
// nearest tick.
const rampStep = ticksPerQuarter / 4
// What one conversion may produce. The largest of 205 local projects ends
// before tick 400,000 and converts to about 10,000 events.
const maxTick = 2 ** 24
const maxEvents = 200000
// Source tracks take channels from the top down, past those the project's
// added parts use, so parts added from the bottom up keep theirs when the
// CPR is put in again. Channel 10 (9 from zero) is General MIDI drums.
const drumChannel = 9
// Parts added in Studio or by a Keeper play on MIDI port 0, drum parts on
// channel 10 too. The source's drums play on port 1, whose key state is its
// own, so an added drum part never collides with the kit it plays along to.
const drumPort = 1
const channelOrder = [15, 14, 13, 12, 11, 10, 8, 7, 6, 5, 4, 3, 2, 1, 0]
const maxPorts = 4
const uncolored = '#929395'
const meta = (tick, type, data) => ({ tick, kind: 'meta', type, data })
const refuse = message => { throw new Error('Cubase project: ' + message) }

function tempoData(bpm) {
  const micros = Math.round(60e6 / bpm)
  if (!(micros >= 1 && micros <= 0xffffff)) refuse(`a tempo of ${bpm} BPM cannot be written as MIDI`)
  return [micros >> 16, (micros >> 8) & 255, micros & 255]
}
function meterData({ numerator, denominator }) {
  if (numerator > 255) refuse(`a ${numerator}/${denominator} time signature cannot be written as MIDI`)
  return [numerator, Math.log2(denominator), 24, 8]
}

// Tempo and meter up to `end`; a ramp's steps stop there too.
function transport(doc, end, warnings) {
  const events = []
  const points = doc.tempo.points
  points.forEach((point, i) => {
    const next = points[i + 1], at = Math.round(point.tick)
    if (at > end) return
    if (next?.ramp) {
      warnings.add('Tempo ramps play as a step every sixteenth note.')
      const last = Math.min(Math.round(next.tick), end)
      for (let tick = at; tick < last; tick += rampStep) {
        const to = Math.min(tick + rampStep, last)
        const seconds = secondsAtTick(doc.tempo, to) - secondsAtTick(doc.tempo, tick)
        events.push(meta(tick, 0x51, tempoData(60 * (to - tick) / ticksPerQuarter / seconds)))
        if (events.length > maxEvents) refuse('its tempo ramps are too long to convert')
      }
    } else events.push(meta(at, 0x51, tempoData(point.bpm)))
  })
  for (const signature of doc.signatures) if (signature.tick <= end) events.push(meta(signature.tick, 0x58, meterData(signature)))
  events.sort((a, b) => a.tick - b.tick)
  events.push(meta(end, 0x2f, []))
  return events
}

// A track's notes as Cubase plays them: from parts that are not muted, within
// each part's window, at whole ticks.
function playedNotes(track, warnings, count) {
  const notes = []
  for (const part of track.events) {
    if (part.type !== 'midi-part' || part.muted || !part.notes) continue
    for (const note of part.notes) {
      if (note.start < part.offset || note.start >= part.offset + part.length) continue
      const on = Math.round(part.start - part.offset + note.start)
      const off = Math.max(on + 1, Math.round(part.start - part.offset + note.start + note.length))
      if (off > maxTick) refuse('it places notes too late to convert')
      if (++count.notes * 2 > maxEvents) refuse('it has too many notes to convert')
      if (note.velocity === 0) warnings.add('Notes of velocity 0 play at velocity 1.')
      notes.push({ on, off, pitch: note.pitch, velocity: Math.max(1, note.velocity) })
    }
  }
  return notes.sort((a, b) => a.on - b.on || a.pitch - b.pitch)
}

// Notes of one pitch that overlap go to a further layer, as one channel holds
// one note per pitch. Each pitch remembers the first layer free for it.
function layered(notes, limit) {
  const layers = [], until = new Map()
  for (const note of notes) {
    const ends = until.get(note.pitch) ?? []
    let layer = ends.findIndex(end => end <= note.on)
    if (layer === -1) layer = ends.length
    if (layer >= limit) refuse('its overlapping notes need more MIDI channels than four ports hold')
    ends[layer] = note.off
    until.set(note.pitch, ends)
    ;(layers[layer] ??= []).push(note)
  }
  return layers
}

// The first layer has the name of its track, the others a number after it. When
// the project is imported again a track is known by its name, so no layer gets
// that of another track.
function* namesOfLayers(name, taken) {
  yield name
  for (let number = 2; ; number++) if (!taken.has(`${name} (${number})`)) yield `${name} (${number})`
}

// Drum tracks share the drum channel, where a note-off ends the oldest note of
// its pitch. A drum note ends where the next one of its pitch starts, so no
// two overlap; at the same tick a later track must not end an earlier one.
function trimDrums(tracks, warnings) {
  const all = tracks.flatMap(({ index, notes }) => notes.map(note => ({ note, track: index })))
  all.sort((a, b) => a.note.on - b.note.on || a.track - b.track)
  const last = new Map()
  for (const entry of all) {
    const { note } = entry, before = last.get(note.pitch)
    if (before && before.note.off > note.on) {
      warnings.add('Overlapping drum notes of one pitch end where the next one starts.')
      before.note.off = Math.max(before.note.on + 1, note.on - (before.track > entry.track ? 1 : 0))
    }
    last.set(note.pitch, entry)
  }
}

function noteTracks(doc, warnings, reserved) {
  const count = { notes: 0 }
  const routes = []
  for (let port = 0; port < maxPorts; port++) {
    for (const channel of channelOrder) if (port > 0 || !reserved.has(channel)) routes.push({ port, channel })
  }
  const out = [], drums = []
  const nameOf = track => track.name || track.kind
  const names = new Set(doc.tracks.map(nameOf))
  for (const [index, track] of doc.tracks.entries()) {
    const notes = playedNotes(track, warnings, count)
    if (!notes.length) continue
    const name = nameOf(track)
    if (track.kind === 'Drums') { drums.push({ index, name, notes }); continue }
    const layers = layered(notes, routes.length - out.length)
    if (layers.length > 1) warnings.add('Overlapping notes of one pitch are kept on further layers of their track.')
    const layerNames = namesOfLayers(name, names)
    for (const [layer, layerNotes] of layers.entries()) {
      out.push({ index, name: layerNames.next().value, notes: layerNotes, route: routes[out.length], layer })
    }
  }
  if (drums.length) {
    trimDrums(drums, warnings)
    for (const drum of drums) out.push({ ...drum, route: { port: drumPort, channel: drumChannel } })
  }
  return out.map(({ name, notes, route: { port, channel }, layer = 0 }) => {
    const events = notes.flatMap(n => [
      { tick: n.on, kind: 'channel', bytes: [0x90 | channel, n.pitch, n.velocity] },
      { tick: n.off, kind: 'channel', bytes: [0x80 | channel, n.pitch, 64] },
    ])
    events.sort((a, b) => a.tick - b.tick || a.bytes[0] - b.bytes[0])
    const head = [meta(0, 3, [...Buffer.from(name)]), ...(port ? [meta(0, 0x21, [port])] : [])]
    return { events: [...head, ...events], end: Math.max(...events.map(e => e.tick)), layer }
  })
}

const decibels = gain => gain > 0 ? Math.round(2000 * Math.log10(gain)) / 100 : null
const round = (value, places = 3) => Math.round(value * 10 ** places) / 10 ** places

function color(doc, index) {
  if (index === undefined) return null
  return index === null ? null : doc.eventColors?.[index] ?? null
}

// `indexOf` gives the index this summary lists an event of the same list
// at, which counts no markers.
function eventSummary(doc, event, index, at = event.start, indexOf = i => i) {
  // Of overlapping audio, only the one on the highest layer sounds; null
  // where the layer could not be read.
  const base = { index, type: event.type, start_tick: round(at), muted: event.muted, layer: event.layer }
  if (event.type === 'audio') {
    const period = event.clip.secondsPerSample, start = secondsAtTick(doc.tempo, at)
    const fade = f => f ? round(f.length * period) : 0
    const crossfadeFrom = event.crossfadeFrom === undefined ? -1 : indexOf(event.crossfadeFrom)
    return { ...base, end_tick: round(tickAtSeconds(doc.tempo, start + event.length * period)),
      name: event.name || event.clip.name, clip: event.clip.name, file: event.clip.file, offset_s: round(event.offset * period),
      ...(event.volume === undefined ? {} : { volume_db: decibels(event.volume), fade_in_s: fade(event.fadeIn), fade_out_s: fade(event.fadeOut) }),
      // The index of the earlier event of its list it crossfades from: both
      // sound where they overlap. Omit when the referenced slot is not listed.
      ...(crossfadeFrom >= 0 ? { crossfade_from: crossfadeFrom } : {}),
      color: color(doc, event.colorIndex) }
  }
  const end = { end_tick: round(at + event.length) }
  if (event.type === 'midi-part') return { ...base, ...end, name: event.name, note_count: event.notes?.length ?? null }
  if (event.type === 'audio-part') {
    return { ...base, ...end, name: event.name,
      events: event.events.map((inner, i) => eventSummary(doc, inner, i, at - event.offset + inner.start)) }
  }
  return { ...base, ...end, name: event.name }
}

const listed = track => track.events.filter(e => e.type !== 'marker' && e.type !== 'range')

// What the arrangement holds besides notes: tracks with their events,
// markers, colors and how much of the project was read.
export function cubaseArrangement(doc) {
  const tracks = doc.tracks.map((track, index) => ({
    index, name: track.name, kind: track.kind, depth: track.depth,
    color: track.colorIndex === undefined && doc.eventColors ? uncolored : color(doc, track.colorIndex),
    events: listed(track).map((e, i, events) => eventSummary(doc, e, i, e.start, from => events.indexOf(track.events[from]))),
  }))
  const markers = doc.tracks.flatMap(t => t.events.filter(e => e.type === 'marker' || e.type === 'range'))
    .map(m => ({ start_tick: round(m.start), ...(m.type === 'range' ? { end_tick: round(m.start + m.length) } : {}), name: m.name }))
    .sort((a, b) => a.start_tick - b.start_tick)
  return { ppq: ticksPerQuarter, tracks, markers, complete: { track_list: doc.trackListComplete, timeline: doc.timelineComplete } }
}

// The audio files a CPR's clips name, once each, with the period the clips
// count frames at. The host reads only these. Worked out from the stored CPR
// when needed: reading one takes 34 ms at most over 205 local projects.
export function cubaseAudioFiles(original) {
  const doc = inspectCubaseProject(new Uint8Array(original.buffer, original.byteOffset, original.byteLength), 'project.cpr')
  const files = new Map()
  const add = ({ folder, file, secondsPerSample }) => {
    const key = folder + '\0' + file
    if (!files.has(key)) files.set(key, { folder, file, seconds_per_sample: secondsPerSample })
  }
  for (const track of doc.tracks) for (const event of track.events) {
    if (event.type === 'audio') add(event.clip)
    if (event.type === 'audio-part') for (const inner of event.events) add(inner.clip)
  }
  return [...files.values()]
}

// `reserved` holds the channels the project's added parts use.
export async function importCubase(name, original, { reserved = [] } = {}) {
  const doc = inspectCubaseProject(new Uint8Array(original.buffer, original.byteOffset, original.byteLength), name)
  if (!doc.tempo || !doc.signatures) refuse('its tempo or time signatures could not be read')
  const warnings = new Set()
  if (!doc.trackListComplete) warnings.add('Some tracks of the Cubase project could not be read.')
  else if (!doc.timelineComplete) warnings.add('Some events of the Cubase project could not be read.')
  const music = noteTracks(doc, warnings, new Set([...reserved, drumChannel]))
  const arrangement = cubaseArrangement(doc)
  // The tempo map is written up to where the last note, event or signature
  // ends; a tempo point past that changes nothing heard.
  const eventEnds = arrangement.tracks.flatMap(t => t.events.flatMap(e => [e.end_tick, ...(e.events ?? []).map(i => i.end_tick)]))
  const end = Math.ceil(Math.max(doc.signatures.at(-1).tick, ...music.map(t => t.end), ...eventEnds.filter(Number.isFinite)))
  if (end > maxTick) refuse('it ends too late to convert')
  const tracks = [transport(doc, end, warnings), ...music.map(t => [...t.events, meta(t.end, 0x2f, [])])]
  return { kind: 'cubase', title: basename(name, extname(name)) || name, warnings: [...warnings],
    // How many MIDI tracks back each one's first layer is. The first MIDI track holds the tempo map.
    layers: [0, ...music.map(t => t.layer)],
    bytes: await encodeMidiFile({ division: ticksPerQuarter, tracks }) }
}

// The arrangement of a stored CPR.
export function cubaseProjectArrangement(original) {
  return cubaseArrangement(inspectCubaseProject(new Uint8Array(original.buffer, original.byteOffset, original.byteLength), 'project.cpr'))
}
