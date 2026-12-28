import { chordIn, fretsOf, hearingAt, readChordDefinition, tonics } from './harmony.mjs'

const octave = 12
const handWidth = 4
const fingers = 4
const tone = ({ pitch }) => pitch % octave
const byString = (a, b) => a.string - b.string
const byFret = (a, b) => a.fret - b.fret || byString(a, b)
const bit = note => 1 << tone(note)

export function chordRequest(symbol, omit = new Set()) {
  const { parts, core: chord, chord: played } = readChordDefinition(symbol)
  const bass = played.notes[0]
  const missing = chord.notes.filter(n => n.pc !== bass.pc && omit.has(n.pc))
  const tones = chord.notes.filter(n => !missing.includes(n))
  if (!tones.some(n => n.pc === bass.pc)) tones.push(bass)
  return { symbol, chord, tones, missing, bass, parts }
}

// A lower fret, including an open string, breaks a barre. A higher
// fret can be stopped by a second finger on top of the first.
function fingering(notes) {
  const held = new Map(), groups = []
  for (const { string, fret } of notes) {
    for (const at of held.keys()) if (at > fret) held.delete(at)
    if (!fret) continue
    if (!held.has(fret)) {
      const group = { fret, string, strings: [] }
      held.set(fret, group)
      groups.push(group)
    }
    held.get(fret).strings.push(string)
  }
  return groups.sort(byFret)
}

export function inspectShape(positions, request) {
  const notes = positions.toSorted(byString)
  const groups = fingering(notes)
  const low = groups[0]?.fret ?? 0, high = groups.at(-1)?.fret ?? 0
  const ordered = notes.toSorted((a, b) => a.pitch - b.pitch)
  const pcs = new Set(ordered.map(tone))
  const exact = request && pcs.size === request.tones.length && request.tones.every(n => pcs.has(n.pc)) &&
    (request.bass.pc === tone(ordered[0]) || request.chord.notes.some(n => n.pc === request.bass.pc))
  const chord = exact ? request.chord : chordIn(pcs)
  const bass = !notes.length ? null : exact && request.bass.pc === tone(ordered[0])
    ? request.bass : hearingAt({ chord, tensions: [] }, ordered[0].pitch)
  const inversion = chord ? chord.notes.findIndex(n => n.pc === bass.pc) : null
  // The spelled third or fifth can have a double accidental. The slash
  // grammar accepts single accidentals, so use an enharmonic bass there.
  const slash = bass && (tonics.includes(bass.name) ? bass.name : hearingAt({ tensions: [] }, bass.pc).name)
  return {
    notes, groups, low, high, bass, inversion,
    symbol: chord ? chord.symbol + (inversion === 0 ? '' : '/' + slash) : null,
    omitted: exact ? request.missing : [],
    duplicate: new Set(notes.map(n => n.pitch)).size !== notes.length,
  }
}

export function fretSequence({ tuning }, notes) {
  const shape = Array(tuning.length).fill('×')
  for (const { string, fret } of notes) shape[tuning.length - string] = fret
  return shape.join(' ')
}

// Keep one representative per hand position and bass pitch. Assign each
// pitch class once before considering octave doublings. The lowest pitch
// decides the inversion even when the tuning crosses between strings.
function assign(rows, required, first) {
  const available = Array(rows.length + 1).fill(0)
  for (let i = rows.length - 1; i >= 0; i--) {
    available[i] = rows[i].reduce((mask, note) => mask | bit(note), available[i + 1])
  }
  const blocked = new Set()
  function choose(i, left, barres, free) {
    if (!left) return []
    if ((left & available[i]) !== left) return null
    const key = [i, left, barres, free].join(':')
    if (blocked.has(key)) return null
    for (const note of rows[i]) {
      if (!(left & bit(note))) continue
      const pressing = note.fret ? 1 << (note.fret - first) : 0
      const spend = pressing && !(barres & pressing) ? 1 : 0
      if (spend > free) continue
      const next = pressing ? pressing | (barres & (pressing - 1)) : 0
      const rest = choose(i + 1, left ^ bit(note), next, free - spend)
      if (rest) return [note, ...rest]
    }
    const rest = choose(i + 1, left, barres, free)
    if (!rest) blocked.add(key)
    return rest
  }
  return choose(0, required, 0, fingers)
}

function doubled(core, choices, bottom) {
  let shape = core
  for (const note of choices.toSorted(byFret)) {
    if (note.pitch <= bottom || shape.some(n => n.string === note.string || n.pitch === note.pitch)) continue
    const next = [...shape, note].sort(byString)
    if (fingering(next).length <= fingers) shape = next
  }
  return shape
}

export function chordShapes(instrument, request, { open = true, double = true } = {}) {
  const { tones, bass } = request
  if (tones.length > instrument.tuning.length) return []
  const mask = tones.reduce((required, n) => required | (1 << n.pc), 0)
  const options = fretsOf(instrument).filter(p => (mask & bit(p)) && (open || p.fret))
  const last = Math.max(1, instrument.frets - instrument.capo - handWidth + 1)
  const shapes = new Map()
  for (let first = 1; first <= last; first++) {
    const window = options.filter(n => !n.fret || (n.fret >= first && n.fret < first + handWidth))
    const bassPitches = new Set(window.filter(n => tone(n) === bass.pc).map(n => n.pitch))
    for (const bottom of bassPitches) {
      const rows = instrument.tuning.map(() => [])
      for (const n of window) {
        if (tone(n) === bass.pc ? n.pitch === bottom : n.pitch > bottom) rows[n.string - 1].push(n)
      }
      const core = assign(rows, mask, first)
      if (!core) continue
      const positions = double ? doubled(core, window, bottom) : core
      const sequence = fretSequence(instrument, positions)
      if (!shapes.has(sequence)) shapes.set(sequence, inspectShape(positions, request))
    }
  }
  return [...shapes.values()].sort((a, b) => a.high - b.high || b.notes.length - a.notes.length ||
    a.groups.length - b.groups.length || b.low - a.low)
}
