import { drumChannel, fretsOf, scaleNames, scaleOf } from './harmony.mjs'
import { steps } from './scale-formula.mjs'
import { scaleLabel } from './scale-names.mjs'

const octave = steps.length
const middleC = 60
const roots = scaleOf({ tonic: 'C', scale: steps.join(' ') }).notes.map(tone => tone.name)
const korean = new Map([
  ['major', '장음계 메이저'], ['minor', '단음계 마이너'], ['dorian', '도리안'],
  ['mixolydian', '믹솔리디안'], ['lydian', '리디안'], ['phrygian', '프리지안'], ['locrian', '로크리안'],
  ['harmonic minor', '화성 단음계 하모닉 마이너'], ['melodic minor', '가락 단음계 멜로딕 마이너'],
  ['pentatonic', '펜타토닉 오음음계'], ['blues', '블루스'], ['whole tone', '온음음계 홀톤'], ['altered', '얼터드'],
])
const search = scaleNames.map(name => ({
  name, words: [name, scaleLabel(name), ...[...korean].filter(([key]) => name.includes(key)).map(([, label]) => label)].join(' '),
}))

export function scaleCounts(tracks, range) {
  const counts = Array(octave).fill(0)
  let total = 0, distinct = 0
  for (const track of tracks) {
    if (track.channel === drumChannel) continue
    for (const { channel, duration, tick, pitch } of track.notes) {
      if (channel === drumChannel || !(duration > 0) || tick >= range.endTick || tick + duration <= range.startTick) continue
      const index = pitch % octave
      if (!counts[index]) distinct++
      counts[index]++
      total++
    }
  }
  return { counts, total, distinct }
}

export function fitScale({ counts, total }, scale) {
  let hits = 0, used = 0
  for (const tone of scale.notes) {
    hits += counts[tone.pc]
    if (counts[tone.pc]) used++
  }
  return { scale, hits, used, unused: scale.notes.length - used, total }
}

export function findScales(pool, tonic, query, spelling) {
  const terms = query.toLowerCase().trim().split(/\s+/u)
  // Show each sounding root once. In an existing section use its written
  // tonic for that pitch class, including accidentals that cross an octave.
  const choices = tonic ? [tonic] : roots.map((name, pc) => pc === spelling?.pc ? spelling.name : name)
  const found = []
  for (const { name, words } of search) {
    if (!terms.every(part => words.includes(part))) continue
    for (const root of choices)
      found.push(fitScale(pool, scaleOf({ tonic: root, scale: name })))
  }
  if (!pool.total) return found
  return found.sort((a, b) => b.hits - a.hits || b.used - a.used || a.unused - b.unused ||
    pool.counts[b.scale.notes[0].pc] - pool.counts[a.scale.notes[0].pc])
}

export function outsideScale({ counts }, scale) {
  const inside = new Set(scale.notes.map(note => note.pc))
  return counts.flatMap((count, pc) => count && !inside.has(pc) ? [{ name: roots[pc], count }] : [])
}

export function scaleSteps({ notes }) {
  const root = notes[0].pc
  const offsets = notes.map(tone => (tone.pc - root + octave) % octave)
  const gaps = offsets.map((offset, i) => (offsets[i + 1] ?? octave) - offset)
  return { root, offsets, gaps }
}

// Play an ascending octave in the same range as the current note. A scale
// that would jump a missing pitch on a short or unusual tuning is unavailable.
export function playableOctave(scale, instrument, anchor = middleC) {
  const { root, offsets } = scaleSteps(scale)
  const pitches = new Set(fretsOf(instrument).map(value => value.pitch))
  const starts = [...pitches].filter(pitch => pitch % octave === root)
    .sort((a, b) => Math.abs(a - anchor) - Math.abs(b - anchor) || a - b)
  for (const start of starts) {
    const run = [...offsets, octave].map(offset => start + offset)
    if (run.every(pitch => pitches.has(pitch))) return run
  }
  return null
}
