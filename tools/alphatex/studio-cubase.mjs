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
const drumChannel = 9
const uncolored = '#929395'
const meta = (tick, type, data) => ({ tick, kind: 'meta', type, data })
const tempoData = bpm => {
  const micros = Math.round(60e6 / bpm)
  return [micros >> 16, (micros >> 8) & 255, micros & 255]
}

function transport(doc, end, warnings) {
  const events = []
  const points = doc.tempo.points
  points.forEach((point, i) => {
    const next = points[i + 1]
    if (next?.ramp) {
      warnings.add('Tempo ramps play as a step every sixteenth note.')
      const last = Math.round(next.tick)
      for (let tick = Math.round(point.tick); tick < last; tick += rampStep) {
        const to = Math.min(tick + rampStep, last)
        const seconds = secondsAtTick(doc.tempo, to) - secondsAtTick(doc.tempo, tick)
        events.push(meta(tick, 0x51, tempoData(60 * (to - tick) / ticksPerQuarter / seconds)))
      }
    } else events.push(meta(Math.round(point.tick), 0x51, tempoData(point.bpm)))
  })
  for (const { tick, numerator, denominator } of doc.signatures) {
    events.push(meta(tick, 0x58, [numerator, Math.log2(denominator), 24, 8]))
  }
  events.sort((a, b) => a.tick - b.tick)
  events.push(meta(end, 0x2f, []))
  return events
}

// A track's notes as Cubase plays them: from parts that are not muted, within
// each part's window, at whole ticks. Notes of one pitch that overlap go to a
// further layer, as a MIDI track cannot hold them on one channel.
function noteLayers(track, warnings) {
  const notes = []
  for (const part of track.events) {
    if (part.type !== 'midi-part' || part.muted || !part.notes) continue
    for (const note of part.notes) {
      if (note.start < part.offset || note.start >= part.offset + part.length) continue
      const on = Math.round(part.start - part.offset + note.start)
      const off = Math.max(on + 1, Math.round(part.start - part.offset + note.start + note.length))
      if (note.velocity === 0) warnings.add('Notes of velocity 0 play at velocity 1.')
      notes.push({ on, off, pitch: note.pitch, velocity: Math.max(1, note.velocity) })
    }
  }
  notes.sort((a, b) => a.on - b.on || a.pitch - b.pitch)
  const layers = []
  for (const note of notes) {
    let layer = layers.find(l => (l.until.get(note.pitch) ?? -1) <= note.on)
    if (!layer) layers.push(layer = { notes: [], until: new Map() })
    layer.notes.push(note)
    layer.until.set(note.pitch, note.off)
  }
  if (layers.length > 1) warnings.add('Overlapping notes of one pitch are kept on further layers of their track.')
  return layers.map(l => l.notes)
}

function noteTracks(doc, warnings) {
  const out = []
  let channel = 0
  const nextChannel = () => {
    if (channel === drumChannel) channel++
    if (channel > 15) throw new Error('Cubase project: its MIDI tracks need more than sixteen channels')
    return channel++
  }
  for (const track of doc.tracks) {
    for (const [layer, notes] of noteLayers(track, warnings).entries()) {
      const ch = track.kind === 'Drums' ? drumChannel : nextChannel()
      const name = (track.name || track.kind) + (layer ? ` (${layer + 1})` : '')
      const events = notes.flatMap(n => [
        { tick: n.on, kind: 'channel', bytes: [0x90 | ch, n.pitch, n.velocity] },
        { tick: n.off, kind: 'channel', bytes: [0x80 | ch, n.pitch, 64] },
      ])
      events.sort((a, b) => a.tick - b.tick || a.bytes[0] - b.bytes[0])
      out.push({ name, events, end: events.at(-1).tick })
    }
  }
  return out
}

const decibels = gain => gain > 0 ? Math.round(2000 * Math.log10(gain)) / 100 : null
const round = (value, places = 3) => Math.round(value * 10 ** places) / 10 ** places

function color(doc, index) {
  if (index === undefined) return null
  return index === null ? null : doc.eventColors?.[index] ?? null
}

function eventSummary(doc, event, index, at = event.start) {
  const base = { index, type: event.type, start_tick: round(at), muted: event.muted }
  if (event.type === 'audio') {
    const period = event.clip.secondsPerSample, start = secondsAtTick(doc.tempo, at)
    const fade = f => f ? round(f.length * period) : 0
    return { ...base, end_tick: round(tickAtSeconds(doc.tempo, start + event.length * period)),
      name: event.name || event.clip.name, clip: event.clip.name, file: event.clip.file, offset_s: round(event.offset * period),
      ...(event.volume === undefined ? {} : { volume_db: decibels(event.volume), fade_in_s: fade(event.fadeIn), fade_out_s: fade(event.fadeOut) }),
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

// What the arrangement holds besides notes: tracks with their events,
// markers, colors and how much of the project was read.
export function cubaseArrangement(doc) {
  const tracks = doc.tracks.map((track, index) => ({
    index, name: track.name, kind: track.kind, depth: track.depth,
    color: track.colorIndex === undefined && doc.eventColors ? uncolored : color(doc, track.colorIndex),
    events: track.events.filter(e => e.type !== 'marker' && e.type !== 'range').map((e, i) => eventSummary(doc, e, i)),
  }))
  const markers = doc.tracks.flatMap(t => t.events.filter(e => e.type === 'marker' || e.type === 'range'))
    .map(m => ({ start_tick: round(m.start), ...(m.type === 'range' ? { end_tick: round(m.start + m.length) } : {}), name: m.name }))
    .sort((a, b) => a.start_tick - b.start_tick)
  return { ppq: ticksPerQuarter, tracks, markers, complete: { track_list: doc.trackListComplete, timeline: doc.timelineComplete } }
}

export async function importCubase(name, original) {
  const doc = inspectCubaseProject(new Uint8Array(original.buffer, original.byteOffset, original.byteLength), name)
  if (!doc.tempo || !doc.signatures) throw new Error('Cubase project: its tempo or time signatures could not be read')
  const warnings = new Set()
  if (!doc.trackListComplete) warnings.add('Some tracks of the Cubase project could not be read.')
  else if (!doc.timelineComplete) warnings.add('Some events of the Cubase project could not be read.')
  const music = noteTracks(doc, warnings)
  const end = Math.ceil(Math.max(doc.signatures.at(-1).tick, doc.tempo.points.at(-1).tick, ...music.map(t => t.end)))
  const tracks = [transport(doc, end, warnings),
    ...music.map(t => [meta(0, 3, [...Buffer.from(t.name)]), ...t.events, meta(t.end, 0x2f, [])])]
  return { kind: 'cubase', title: basename(name, extname(name)) || name, warnings: [...warnings],
    bytes: await encodeMidiFile({ division: ticksPerQuarter, tracks }), arrangement: cubaseArrangement(doc) }
}
