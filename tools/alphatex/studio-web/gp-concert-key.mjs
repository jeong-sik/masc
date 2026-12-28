import { scaleOf, tonics } from './harmony.mjs'
import { children } from './gp-tree.mjs'

// GPIF stores the concert key on each master bar. alphaTab has already
// transposed the signatures in the individual parts. Keep one key object
// per spelling so adjacent bars can share a harmony analysis.
const signatures = new Map(['major', 'minor'].map(scale => {
  const keys = new Map()
  for (const tonic of tonics) {
    const key = Object.freeze({ tonic, scale })
    const { notes } = scaleOf(key)
    const fifths = notes.reduce((sum, note) => sum + note.delta, 0)
    if (Math.abs(fifths) <= 7) {
      const pitches = Object.freeze(notes.map(note => note.pc))
      keys.set(fifths, Object.freeze({ key, fifths, pitches }))
    }
  }
  return [scale, keys]
}))

export function signatureFor(scale, fifths) {
  return signatures.get(scale)?.get(fifths) ?? null
}

function value(parent, tag) {
  const nodes = children(parent, tag)
  return nodes.length === 1 && !nodes[0].firstElementChild ? nodes[0].textContent.trim() : ''
}

export function concertSignature(master) {
  const marks = children(master, 'Key')
  if (marks.length !== 1) return null
  const count = value(marks[0], 'AccidentalCount')
  if (!/^[+-]?\d+$/u.test(count)) return null
  return signatureFor(value(marks[0], 'Mode').toLowerCase(), Number(count))
}
