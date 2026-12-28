import { signatureFor } from './gp-concert-key.mjs'
import { scaleOf } from './harmony.mjs'

const octave = 12
const natural = new Map(scaleOf(signatureFor('major', 0).key).notes.map(n => [n.name, n.pc]))
const signs = new Map([['', 0], ['#', 1], ['b', -1], ['x', 2], ['bb', -2]])
const pc = n => (n % octave + octave) % octave
const letters = new Map([...natural].map(([name, pitch]) => [pitch, name]))
const byKey = new Map()

export const knownSpelling = (step, sign) => natural.has(step) && signs.has(sign)

// Major and its relative minor spell the same seven pitch classes.
// Fill chromatic notes first, then let the actual key supply Cb or B#.
function inKey(fifths) {
  if (byKey.has(fifths)) return byKey.get(fifths)
  const signature = signatureFor('major', fifths)
  if (!signature) throw new Error('기보 조표의 올림표나 내림표 수를 확인하세요.')
  const names = new Map()
  for (const [step, tone] of natural) {
    const sign = fifths < 0 ? 'b' : '#'
    names.set(pc(tone + signs.get(sign)), { step, sign })
  }
  for (const [step, tone] of natural) names.set(tone, { step, sign: '' })
  for (const { name, pc: tone } of scaleOf(signature.key).notes)
    names.set(tone, { step: name[0], sign: name.slice(1) })
  byKey.set(fifths, names)
  return names
}

export function spellPitch(display, fifths, { concert, written } = {}) {
  // Keep an explicit spelling only if it still names this pitch.
  const same = p => p && pc(natural.get(p.step) + signs.get(p.sign)) === pc(display)
  const { step, sign } = same(written) ? written : same(concert) ? concert : inKey(fifths).get(pc(display))
  const height = (display - natural.get(step) - signs.get(sign)) / octave
  return { step, sign, height }
}

export function writtenPitch(display, fifths, forced) {
  const step = forced === undefined ? undefined : letters.get(pc(display - forced))
  if (step) return { step, alter: forced, octave: Math.floor((display - forced) / octave) - 1 }
  const value = spellPitch(display, fifths)
  return { step: value.step, alter: signs.get(value.sign), octave: value.height - 1 }
}
