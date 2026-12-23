// first blocks of the wood block in FluidSynth and in ours: level of each block
import { writeSync } from 'node:fs'
export function blocks(theirs, own, frame) {
  const l = (x, b) => { let e = 0; for (let i = 2 * (frame + b * 64); i < 2 * (frame + (b + 1) * 64); i++) e += x[i] ** 2; return (10 * Math.log10(e / 128 + 1e-12)).toFixed(1) }
  for (let b = -2; b < 14; b++) writeSync(1, `block ${b} ${l(theirs, b)} ${l(own, b)}\n`)
  for (let from = 0; from < 128; from += 32) { const s = []; for (let i = from; i < from + 32; i++) s.push(`${theirs[2 * (frame + i)].toFixed(5)}/${own[2 * (frame + i)].toFixed(5)}`); writeSync(1, s.join(' ') + '\n') }
}
