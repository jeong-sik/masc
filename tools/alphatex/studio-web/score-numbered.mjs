import { scoredPerformance } from '../studio-clock.mjs'
import { scaleOf } from './harmony.mjs'
import { customScale } from './scale-formula.mjs'

// Key signatures in fifths, from seven flats to seven sharps.
export const keyNames = [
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
    const tonic = event.data.length === 2 && keyNames[minor]?.[fifths + 7]
    const key = tonic ? { tonic, scale: minor ? 'minor' : 'major' } : null
    changes.push({ tick: event.tick, key })
  }
  keySignatures.set(song.midi, { clock, changes })
  return changes
}

// Section ends restore the key that would be in effect at that tick,
// including MIDI changes that occurred while the section was active.
export function activeKeys(song, sections = song.sheet?.sections ?? []) {
  const changes = new Map([[0, {}]])
  function at(tick) {
    if (!changes.has(tick)) changes.set(tick, {})
    return changes.get(tick)
  }
  for (const { tick, key } of signatures(song)) at(tick).signature = key
  for (const section of sections) {
    at(section.startTick).section = section
    at(section.endTick).section = null
  }
  let signature = { tonic: 'C', scale: 'major' }, section = null, inFile = false
  return [...changes].sort(([a], [b]) => a - b).map(([tick, row]) => {
    if (row.signature !== undefined) {
      signature = row.signature
      inFile = true
    }
    if (row.section !== undefined) section = row.section
    return { tick, key: section ?? signature, fromFile: !section && inFile }
  })
}

// A GP master bar only stores major or minor. Other scales remain in
// the section caption, leaving the original MIDI signature alone.
export function writtenKeyChanges(song, endTick) {
  const sections = (song.sheet?.sections ?? []).filter(s => s.scale === 'major' || s.scale === 'minor')
  const result = []
  for (const { tick, key } of activeKeys(song, sections)) {
    if (tick >= endTick) break
    if (!key) throw new Error(tick + '틱의 MIDI 조표를 읽을 수 없습니다. 이 구간의 장조나 단조를 지정하세요.')
    const minor = key.scale === 'minor' ? 1 : 0
    const names = keyNames[minor]
    let index = names.indexOf(key.tonic)
    if (index < 0) {
      // E.g. GP cannot write eight sharps for G-sharp major. Use the
      // equivalent A-flat major, keeping the chosen name in the caption.
      const root = scaleOf(key).notes[0].pc
      index = names.findIndex(tonic => scaleOf({ tonic, scale: key.scale }).notes[0].pc === root)
    }
    const fifths = index - 7
    const previous = result.at(-1)
    if (!previous || previous.fifths !== fifths || previous.minor !== minor)
      result.push({ tick, fifths, minor })
  }
  return result
}

// A number denotes a scale degree, never the index of a pitch in a
// pentatonic collection. Use its parent scale for the missing degrees.
export const parentScale = new Map([
  ['minor pentatonic', 'minor'], ['minor blues', 'minor'],
  ['major pentatonic', 'major'], ['major blues', 'major'], ['whole tone', 'major'], ['altered', 'major'],
])
function degreeKey({ tonic, scale }) {
  const reference = customScale(scale) ? 'major' : parentScale.get(scale) ?? scale
  const { notes } = scaleOf({ tonic, scale: reference })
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
  const changes = activeKeys(song, sections)
  const cache = new Map()
  return tick => {
    const current = changes.findLast(row => row.tick <= tick)?.key
    if (!current) return null
    if (!cache.has(current)) cache.set(current, degreeKey(current))
    return cache.get(current)
  }
}
