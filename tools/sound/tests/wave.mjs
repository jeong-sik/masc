// first blocks of the wood block in FluidSynth and in ours: level of each block
import { readFileSync } from 'node:fs'
export function blocks(theirs, own, frame) {
  const l = (x, b) => { let e = 0; for (let i = 2 * (frame + b * 64); i < 2 * (frame + (b + 1) * 64); i++) e += x[i] ** 2; return (10 * Math.log10(e / 128 + 1e-12)).toFixed(1) }
  for (let b = -2; b < 14; b++) console.log('block', b, l(theirs, b), l(own, b))
  const s = []; for (let i = 0; i < 40; i++) s.push(`${theirs[2 * (frame + i)].toFixed(5)}/${own[2 * (frame + i)].toFixed(5)}`); console.log(s.join(' '))
}
