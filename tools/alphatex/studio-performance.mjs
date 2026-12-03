import { importDawproject } from './dawproject.mjs'
import * as alphaTab from '@coderline/alphatab'
import { basename, extname } from 'node:path'
import { editMidiSourceNotes, encodeMidiFile, exportMidiSource, importMidiSource, meterEvent, midiSourceFromEvents, midiSourceInfo, midiSourcePattern, tempoEvent } from './midi-source.mjs'

const endTrack = tick => ({ tick, kind: 'meta', type: 0x2f, data: [] })

export function blankBacking() {
  return exportMidiSource(midiSourceFromEvents([endTrack(0)], { ppq: 960 }))
}

export async function importBacking(name, original) {
  const extension = extname(name).toLowerCase()
  if (extension === '.dawproject') return importDawproject(name, original)
  if (['.mid', '.midi', '.rmi', '.rmid'].includes(extension)) {
    const source = importMidiSource(original)
    const info = midiSourceInfo(source)
    if (info.timing.kind !== 'ppq' || (info.format === 2 && info.patterns > 1)) {
      throw new Error('Use the MIDI source editor for SMPTE timing or independent format-2 patterns')
    }
    return { kind: 'midi', title: basename(name, extension) || name, bytes: original }
  }
  if (!['.gp', '.gp3', '.gp4', '.gp5', '.gpx'].includes(extension)) throw new Error('Choose a Guitar Pro, Standard MIDI or DAWproject file')
  const settings = new alphaTab.Settings()
  const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(original, settings)
  const midi = new alphaTab.midi.MidiFile()
  midi.format = alphaTab.midi.MidiFileFormat.MultiTrack
  const handler = new alphaTab.midi.AlphaSynthMidiFileHandler(midi, true)
  const generator = new alphaTab.midi.MidiFileGenerator(score, settings, handler)
  generator.generate()
  return { kind: 'gp', title: score.title || basename(name, extension), bytes: midi.toBinary(),
    trackNames: score.tracks.map(track => track.name), bars: generator.tickLookup.masterBars.map(bar => ({
      tick: bar.start, end: bar.end, index: bar.masterBar.index,
    })) }
}

export function applySourceEdits(kind, source, edits) {
  if (!Array.isArray(edits)) throw new Error('Source edits must be a list')
  if (!edits.length) return source
  if (!['midi', 'dawproject'].includes(kind)) throw new Error('Source edits require an editable MIDI track')
  // Each edit observes the result of the previous edit, including IDs assigned
  // to inserted notes. Only the final validated document is published.
  return edits.reduce((draft, { tick, ...edit }) =>
    editMidiSourceNotes(draft, [{ ...edit, start: tick }]), source)
}

function number(value, name, min, max = Number.MAX_SAFE_INTEGER) {
  if (!Number.isSafeInteger(value) || value < min || value > max) throw new Error('Invalid ' + name)
  return value
}
function label(value, name) {
  if (typeof value !== 'string' || !value.trim()) throw new Error('Missing ' + name)
  return value
}

export function normalizeParts(parts) {
  if (!Array.isArray(parts)) throw new Error('Expected a list of MIDI parts')
  const ids = new Set()
  return parts.map(part => {
    const { id, name, channel, notes, program } = part
    label(id, 'part ID')
    if (ids.has(id) || id.startsWith('track-')) throw new Error('Choose a unique MIDI part ID')
    ids.add(id)
    label(name, 'part name')
    number(channel, 'MIDI channel', 0, 15)
    if (program !== undefined) number(program, 'MIDI program', 0, 127)
    if (!Array.isArray(notes)) throw new Error('Expected MIDI part notes')
    for (const flag of ['muted', 'solo']) if (part[flag] !== undefined && typeof part[flag] !== 'boolean') throw new Error('Invalid MIDI track ' + flag)
    return { id, name, channel, ...(part.muted === undefined ? {} : { muted: part.muted }), ...(part.solo === undefined ? {} : { solo: part.solo }), ...(program === undefined ? {} : { program }), notes: notes.map(note => {
      const { tick, duration, pitch, velocity } = note
      number(tick, 'note tick', 0); number(duration, 'note duration', 1)
      number(tick + duration, 'note end', 1)
      number(pitch, 'note pitch', 0, 127); number(velocity, 'note velocity', 1, 127)
      return { ...(note.id === undefined ? {} : { id: label(note.id, 'note ID') }), tick, duration, pitch, velocity }
    }) }
  })
}

function trackId(kind, index, channel) {
  return kind === 'gp' ? 'track-' + index : 'track-' + index + '-' + channel
}

export function describePerformance(doc, source) {
  const info = midiSourceInfo(source), performance = midiSourcePattern(source)
  const tracks = new Map(), tempos = [], meters = [], ports = new Map()
  const addTrack = (index, channel) => {
    const id = trackId(doc.kind, index, channel)
    if (!tracks.has(id)) tracks.set(id, { id, index, name: doc.trackNames?.[index] || info.tracks[index].name,
      channel, channels: [], notes: [] })
    const track = tracks.get(id)
    if (!track.channels.includes(channel)) track.channels.push(channel)
    return track
  }
  for (const event of performance.events) {
    const tempo = tempoEvent(event), meter = meterEvent(event)
    if (tempo) tempos.push({ tick: event.tick, bpm: tempo.value })
    if (meter) meters.push({ tick: event.tick, numerator: meter.numerator, denominator: meter.denominator })
    if (event.kind === 'meta' && event.type === 0x21) {
      if (!ports.has(event.track)) ports.set(event.track, [])
      ports.get(event.track).push({ tick: event.tick, port: event.port })
    }
    if (event.kind === 'channel') {
      const channel = event.bytes[0] & 15, track = addTrack(event.track, channel)
      if (event.tick === 0 && (event.bytes[0] & 0xf0) === 0xc0) track.program = event.bytes[1]
    }
  }
  for (const note of performance.notes) {
    const track = addTrack(note.track, note.channel)
    track.notes.push({ id: note.id, track: note.track, tick: note.start, duration: note.duration,
      port: note.port, channel: note.channel, pitch: note.pitch, velocity: note.velocity })
  }
  for (const track of tracks.values()) {
    if (ports.has(track.index)) track.ports = ports.get(track.index)
  }
  if (!tempos.length || tempos[0].tick > 0) tempos.unshift({ tick: 0, bpm: 120 })
  if (!meters.length || meters[0].tick > 0) meters.unshift({ tick: 0, numerator: 4, denominator: 4 })
  return { ...(doc.warnings ? { warnings: doc.warnings } : {}), ppq: info.timing.ppq, ticks: performance.ticks, tempos, meters, tracks: [...tracks.values()], bars: doc.bars ?? [] }
}

// MIDI 1.0 shares program and key state within a port/channel. Preserve all
// imported overlaps; reject only ambiguous new parts on the same destination.
export function validatePartRoutes(parts, backingTracks) {
  const channels = new Map()
  const onChannel = channel => {
    if (!channels.has(channel)) channels.set(channel, { programs: new Set(), source: false, keys: new Map() })
    return channels.get(channel)
  }
  const insert = (source, channel, note) => {
    const { keys } = onChannel(channel)
    if (!keys.has(note.pitch)) keys.set(note.pitch, [])
    keys.get(note.pitch).push({ tick: note.tick, end: note.tick + note.duration, source })
  }
  for (const track of backingTracks) {
    for (const channel of track.channels) onChannel(channel).source = true
    // New Studio parts play on MIDI port zero. Other source ports have
    // independent key state even when their channel and pitch coincide.
    for (const note of track.notes) if ((note.port ?? 0) === 0) insert(true, note.channel, note)
  }
  for (const part of parts) {
    const route = onChannel(part.channel)
    if (part.program !== undefined) {
      if (route.source || (route.programs.size && !route.programs.has(part.program))) {
        throw new Error('Choose a free MIDI channel for a part with its own instrument')
      }
      route.programs.add(part.program)
    }
    for (const note of part.notes) insert(false, part.channel, note)
  }
  for (const { keys } of channels.values()) for (const spans of keys.values()) {
    spans.sort((a, b) => a.tick - b.tick)
    let end = -1, addedEnd = -1
    for (const span of spans) {
      if (span.end > span.tick && span.tick < (span.source ? addedEnd : end)) {
        throw new Error('Overlapping notes on the same MIDI channel and key need separate channels')
      }
      end = Math.max(end, span.end)
      if (!span.source) addedEnd = Math.max(addedEnd, span.end)
    }
  }
}

function partEvents(part) {
  const events = [{ tick: 0, kind: 'meta', type: 3, data: [...Buffer.from(part.name)] }]
  if (part.program !== undefined) events.push({ tick: 0, kind: 'channel', bytes: [0xc0 | part.channel, part.program] })
  const notes = []
  for (const { tick, duration, pitch, velocity } of part.notes) {
    notes.push({ tick, kind: 'channel', bytes: [0x90 | part.channel, pitch, velocity] },
      { tick: tick + duration, kind: 'channel', bytes: [0x80 | part.channel, pitch, 0] })
  }
  notes.sort((a, b) => a.tick - b.tick || a.bytes[0] - b.bytes[0])
  return [...events, ...notes, endTrack(notes.at(-1)?.tick ?? 0)]
}

export async function performanceMidi(doc, source, parts, audibleTracks) {
  if (audibleTracks === undefined && parts.some(part => part.solo)) audibleTracks = parts.filter(part => part.solo && !part.muted).map(part => part.id)
  // Existing GP projects store score track names separately from their generated backing.mid.
  const fallbackTrackNames = doc.kind === 'gp' ? doc.trackNames : undefined
  if (audibleTracks === undefined) {
    return Buffer.from(exportMidiSource(source, { fallbackTrackNames, additionalTracks: parts.filter(part => !part.muted).map(partEvents) }))
  }
  if (audibleTracks !== undefined && (!Array.isArray(audibleTracks) || audibleTracks.some(id => typeof id !== 'string'))) {
    throw new Error('Expected a list of audible track IDs')
  }
  const audible = audibleTracks === undefined ? null : new Set(audibleTracks)
  const info = midiSourceInfo(source), performance = midiSourcePattern(source)
  const tracks = info.tracks.map(() => []), silentNoteEvents = new Set()
  // SMF1 permits key releases on a different track from their attacks.
  const soundingNoteEvents = new Set()
  if (audible) for (const note of performance.notes) {
    const target = audible.has(trackId(doc.kind, note.track, note.channel)) ? soundingNoteEvents : silentNoteEvents
    target.add(note.id); target.add(note.off)
  }
  for (const event of performance.events) {
    if (silentNoteEvents.has(event.id)) continue
    if (audible && event.kind === 'channel' && !soundingNoteEvents.has(event.id)) {
      const status = event.bytes[0] & 0xf0
      if ((status === 0x80 || status === 0x90) && !audible.has(trackId(doc.kind, event.track, event.bytes[0] & 15))) continue
    }
    tracks[event.track].push(event)
  }
  // Muting changes what sounds, not where the arrangement or its loop ends.
  // Source tracks already carry their own EOT; retain added parts' silent tail
  // on one track when the longest part is omitted from an audition.
  let horizon = performance.ticks
  for (const part of parts) {
    for (const note of part.notes) horizon = Math.max(horizon, note.tick + note.duration)
    if (audible.has(part.id)) tracks.push(partEvents(part))
  }
  if (horizon > performance.ticks) tracks[0][tracks[0].length - 1] = endTrack(horizon)
  return encodeMidiFile({ division: info.timing.ppq, tracks, fallbackTrackNames })
}
