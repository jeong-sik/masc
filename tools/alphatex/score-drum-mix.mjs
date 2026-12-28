import { controllers } from './score-mix.mjs'

export const neutralDrum = Object.freeze({ volume: 100, pan: 0, mute: false, solo: false })
export const defaultDrumMix = Object.freeze({ mono: false, rows: Object.freeze([]) })
const control = 0xb0, center = 64, maximum = 127
const clamp = value => Math.max(0, Math.min(maximum, Math.round(value)))
const level = (value, row) => clamp(value * row.volume / neutralDrum.volume)
const balance = (value, row, mono) => mono ? center : clamp(value + row.pan)

function adjusted(controls, row, mono) {
  if (!mono && row.volume === neutralDrum.volume && row.pan === neutralDrum.pan) return controls
  return controls.map(event => {
    if (event.type !== control) return event
    const [number, before] = event.data
    const after = number === controllers.volume ? level(before, row) :
      number === controllers.pan ? balance(before, row, mono) : before
    return before === after ? event : { ...event, data: [number, after] }
  })
}

// alphaTab sets both controllers at tick zero. Compare the outputs for every
// distinct input value, not just the opening mix. Two clipped settings can
// separate on a later fade, or stay equal and share a single drum port.
function signatureFor(controls, mono) {
  const volumes = new Set(), pans = new Set()
  for (const { type, data: [number, value] } of controls) {
    if (type !== control) continue
    if (number === controllers.volume) volumes.add(value)
    if (number === controllers.pan) pans.add(value)
  }
  return row => [...Array.from(volumes, value => level(value, row)),
    ...Array.from(pans, value => balance(value, row, mono))].join(',')
}

export function drumStrips(rows) {
  const solo = rows.some(row => row.solo)
  const byKey = new Map(rows.map(row => [row.key, row]))
  return key => {
    const row = byKey.get(key) ?? neutralDrum
    return row.mute || solo && !row.solo ? null : row
  }
}

export function drumLanes(notes, controls, { mono, rows } = defaultDrumMix) {
  const strip = drumStrips(rows)
  const signature = rows.length ? signatureFor(controls, mono) : () => ''
  const groups = new Map(), routes = new Map(), lanes = []
  for (const note of notes) {
    const row = strip(note.key)
    if (!row) continue
    if (!routes.has(note.key)) {
      const id = signature(row)
      if (!groups.has(id)) groups.set(id, { lanes: [], controls: adjusted(controls, row, mono) })
      routes.set(note.key, { group: groups.get(id), ends: [] })
    }
    // Notes arrive in attack order after timing edits. A different key can
    // use any lane in the group, but its own previous strike must be off.
    const { group, ends } = routes.get(note.key)
    let index = ends.findIndex(off => off <= note.on)
    if (index < 0) index = ends.length
    ends[index] = note.off
    if (index === group.lanes.length) {
      const lane = { notes: [], controls: group.controls }
      group.lanes.push(lane)
      lanes.push(lane)
    }
    group.lanes[index].notes.push(note)
  }
  // Retain one channel for an empty or muted kit so it remains a track in MIDI.
  return lanes.length ? lanes : [{ notes: [], controls: adjusted(controls, neutralDrum, mono) }]
}
