// The sharps or flats that a key puts at the start of the staff, counted in
// fifths from C: G major is 1, F major is -1.
import { scaleOf } from './harmony.mjs'
import { scaleLabel } from './scale-names.mjs'
import { keyNames, parentScale } from './score-numbered.mjs'

const sharps = ['F', 'C', 'G', 'D', 'A', 'E', 'B']
const flats = sharps.toReversed()
// Where they stand, in steps from the bottom line of a treble staff.
const sharpDegrees = [8, 5, 9, 6, 3, 7, 4], flatDegrees = [4, 7, 3, 6, 2, 5, 1]
const most = sharps.length

// Whether a letter is raised or lowered under the signature.
export const alteration = (fifths, letter) =>
  sharps.indexOf(letter) < fifths ? 1 : flats.indexOf(letter) < -fifths ? -1 : 0

// These raise single notes of a minor key, whose signature stays that of the minor.
const signedAs = new Map([...parentScale, ['harmonic minor', 'minor'], ['melodic minor', 'minor']])
const fewestFirst = [0, ...sharps.flatMap((_, i) => [i + 1, -i - 1])]
// Every note head asks for its key, and there are only so many keys.
const counted = new Map()
export function fifthsOf({ tonic, scale }) {
  const name = tonic + ' ' + scale
  if (!counted.has(name)) {
    const { notes } = scaleOf({ tonic, scale: signedAs.get(scale) ?? scale })
    const fit = fifths => notes.filter(({ name, delta }) => alteration(fifths, name[0]) === delta).length
    counted.set(name, fewestFirst.reduce((best, fifths) => fit(fifths) > fit(best) ? fifths : best))
  }
  return counted.get(name)
}

// The signs to draw. Going back to no sharps or flats, naturals take them away.
export function signsFor(fifths, before = 0) {
  const shown = fifths || before
  return (shown > 0 ? sharpDegrees : flatDegrees).slice(0, Math.abs(shown))
    .map(degree => ({ degree, alter: Math.sign(fifths) }))
}

const written = tonic => tonic.replace('b', '♭').replace('#', '♯')
export const signCount = fifths => fifths ? ' · ' + (fifths < 0 ? '♭' : '♯') + Math.abs(fifths) : ''
export function keyLabel({ tonic, scale }) {
  const mode = scale === 'major' ? '장조' : scale === 'minor' ? '단조' : ' ' + scaleLabel(scale)
  return written(tonic) + mode
}
// Every major and minor key, those with few sharps or flats first.
export const signedKeys = ['major', 'minor'].map((scale, minor) => fewestFirst.map(fifths => {
  const key = { tonic: keyNames[minor][fifths + most], scale }
  return { ...key, fifths, label: keyLabel(key) + signCount(fifths) }
}))
