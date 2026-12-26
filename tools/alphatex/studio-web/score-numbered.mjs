import { scoredPerformance } from '../studio-clock.mjs'
import { scaleOf } from './harmony.mjs'

// Key signatures in fifths, from seven flats to seven sharps.
const roots = [
  ['Cb', 'Gb', 'Db', 'Ab', 'Eb', 'Bb', 'F', 'C', 'G', 'D', 'A', 'E', 'B', 'F#', 'C#'],
  ['Ab', 'Eb', 'Bb', 'F', 'C', 'G', 'D', 'A', 'E', 'B', 'F#', 'C#', 'G#', 'D#', 'A#'],
]
const octave = 12, middleC = 60
const keySignatures = new WeakMap()

function signatures(song) {
  if (!song.midi) return []
  const clock = song.sheet?.clock
  const cached = keySignatures.get(song.midi)
  if (cached && cached.clock === clock) return cached.changes
  const changes = []
  for (const event of scoredPerformance(song.midi, song.sheet).events) {
    if (event.kind !== 'meta' || event.type !== 0x59) continue
    const [byte, minor] = event.data, fifths = byte > 127 ? byte - 256 : byte
    const tonic = event.data.length === 2 && roots[minor]?.[fifths + 7]
    const key = tonic ? { tonic, scale: minor ? 'minor' : 'major' } : null
    changes.push({ tick: event.tick, key })
  }
  keySignatures.set(song.midi, { clock, changes })
  return changes
}

// A number denotes a scale degree, never the index of a pitch in a
// pentatonic collection. Use its parent scale for the missing degrees.
const parentScale = new Map([
  ['minor pentatonic', 'minor'], ['minor blues', 'minor'],
  ['major pentatonic', 'major'], ['major blues', 'major'], ['whole tone', 'major'], ['altered', 'major'],
])
function degreeKey({ tonic, scale }) {
  const { notes } = scaleOf({ tonic, scale: parentScale.get(scale) ?? scale })
  const root = notes[0].pc
  const center = middleC + (tonic === 'Cb' ? -1 : tonic === 'B#' ? octave : root)
  const pitches = notes.map(note => center + (note.pc - root + octave) % octave)
  function describe(pitch) {
    // At a chromatic step a natural letter takes precedence, e.g. in
    // E-flat major an E natural raises the tonic rather than lowering F.
    let best
    for (const [i, base] of pitches.entries()) {
      const shift = Math.round((pitch - base) / octave)
      const diff = pitch - base - shift * octave
      const written = Math.abs(notes[i].delta + diff)
      if (!best || Math.abs(diff) < Math.abs(best.diff) || Math.abs(diff) === Math.abs(best.diff) && written < best.written)
        best = { number: i + 1, shift, diff, written }
    }
    return best
  }
  return {
    tonic, scale, center, describe,
    pitch(number, reference) { return pitches[number - 1] + describe(reference).shift * octave },
  }
}

export function numberedKeys(song, sections = song.sheet?.sections ?? []) {
  const changes = signatures(song)
  const initial = { tonic: 'C', scale: 'major' }
  const cache = new Map()
  return tick => {
    const explicit = sections.find(s => s.startTick <= tick && tick < s.endTick)
    const change = changes.findLast(row => row.tick <= tick)
    const current = explicit ?? (change ? change.key : initial)
    if (!current) return null
    if (!cache.has(current)) cache.set(current, degreeKey(current))
    return cache.get(current)
  }
}
