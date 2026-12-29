// Where the hand stays on the neck for a scale, and the order to play it in.
import { fretsOf } from './harmony.mjs'

const octave = 12
// One finger for each fret. A stretch to either side reaches the notes that no
// other string has: one fret in standard tuning, two under a dropped low string.
const span = 4, farthest = 2, firstFrets = 12

// The steps of one place, from its lowest note up. Every note of the scale in
// between is there once, on the string where the hand has to stretch least.
function stepsAt(first, low, cells, inScale) {
  const last = first + span - 1, byPitch = new Map()
  let top = low
  for (const cell of cells) {
    const stretch = Math.max(0, first - cell.fret, cell.fret - last), other = byPitch.get(cell.pitch)
    if (cell.pitch < low || stretch > farthest || !inScale(cell.pitch)) continue
    if (!stretch) top = Math.max(top, cell.pitch)
    if (!other || stretch < other.stretch || stretch === other.stretch && cell.fret < other.fret)
      byPitch.set(cell.pitch, { ...cell, stretch })
  }
  const steps = []
  for (let pitch = low; pitch <= top; pitch++) {
    if (!inScale(pitch)) continue
    const cell = byPitch.get(pitch)
    if (!cell) return null
    steps.push({ pitch, string: cell.string, fret: cell.fret })
  }
  return steps
}

const within = notes => {
  const classes = new Set(notes.map(note => note.pc))
  return pitch => classes.has(pitch % octave)
}

// Every place on a neck starts on a note of the scale on the lowest string.
// `home` is the one that starts on the tonic.
export function neckPlaces({ notes }, instrument) {
  const cells = fretsOf(instrument), inScale = within(notes)
  const lowest = instrument.tuning.indexOf(Math.min(...instrument.tuning)) + 1
  return cells.filter(({ string, fret, pitch }) => string === lowest && fret < firstFrets && inScale(pitch))
    .flatMap(({ fret, pitch }) => {
      const steps = stepsAt(fret, pitch, cells, inScale)
      if (!steps?.length) return []
      const frets = steps.map(step => step.fret)
      return [{ steps, from: Math.min(...frets), to: Math.max(...frets), home: pitch % octave === notes[0].pc }]
    })
}

// Keys have no places. Two octaves lie around the middle of the keyboard.
const middleC = 60
export function keyPlaces({ notes }, instrument) {
  const cells = fretsOf(instrument), inScale = within(notes), root = notes[0].pc
  const roots = cells.map(cell => cell.pitch).filter(pitch => pitch % octave === root)
  const low = roots.reduce((best, pitch) => Math.abs(pitch - middleC) < Math.abs(best - middleC) ? pitch : best, roots[0])
  const steps = cells.filter(({ pitch }) => pitch >= low && pitch <= low + 2 * octave && inScale(pitch))
  return steps.length ? [{ steps, from: steps[0].fret, to: steps.at(-1).fret, home: true }] : []
}

// From the lowest tonic to the next one, or all of the place where it has no two.
export function oneOctave(steps, { notes }) {
  const start = steps.findIndex(step => step.pitch % octave === notes[0].pc)
  const end = start < 0 ? -1 : steps.findIndex(step => step.pitch === steps[start].pitch + octave)
  return end < 0 ? steps : steps.slice(start, end + 1)
}

export const patterns = new Map([
  ['line', { name: '차례로', group: [0] }], ['thirds', { name: '3도씩 건너서', group: [0, 2] }],
  ['three', { name: '세 음씩', group: [0, 1, 2] }], ['four', { name: '네 음씩', group: [0, 1, 2, 3] }],
])
// Indexes of the steps, up and then down the same way.
export function practiceOrder(count, pattern) {
  const { group } = patterns.get(pattern), reach = group.at(-1)
  if (reach >= count) return practiceOrder(count, 'line')
  const up = Array.from({ length: count - reach }, (_, i) => group.map(step => i + step)).flat()
  const down = up.map(index => count - 1 - index)
  return [...up, ...down.slice(up.at(-1) === down[0] ? 1 : 0)]
}
