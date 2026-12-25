/** Stones of seals. White is what prints. 답장쓰기 is cut in the plain even strokes of the oldest Hangul types. */

import { randomOf } from '../kit/seeds'
import { sheet } from '../kit/sheets'
import { FONT } from './faces'

const SIZE = 256
const UNITS = 72
type Cut = readonly (readonly [number, number])[]
const LETTERS: readonly { readonly lines: readonly Cut[]; readonly ring?: true }[] = [
  { lines: [[[3, 4.5], [13.5, 4.5]], [[13.5, 12.5], [4, 12.5], [4, 4.5]], [[19.5, 1.5], [19.5, 15]], [[19.5, 8.3], [25, 8.3]], [[5.5, 16.5], [5.5, 24.8], [20, 24.8], [20, 16.5]], [[5.5, 20.7], [20, 20.7]]] },
  { lines: [[[2.5, 4.5], [14.5, 4.5]], [[8.5, 4.5], [3, 13.6]], [[8.5, 4.5], [14, 13.6]], [[19.5, 1.5], [19.5, 15]], [[19.5, 8.3], [25, 8.3]]], ring: true },
  { lines: [[[6.8, 3], [2, 15]], [[6.8, 3], [11.6, 15]], [[18.8, 3], [14.4, 15]], [[18.8, 3], [24, 15]], [[1, 21.3], [25, 21.3]]] },
  { lines: [[[3, 4.5], [14, 4.5], [14, 22.5]], [[21, 1.5], [21, 25]]] },
]

/** What a question asks for, and the mark on a flow of somebody else (남) or of everybody (공용). */
export type Stone = 'answer' | '남' | '공'

export function stoneOf(which: Stone): OffscreenCanvas {
  const { canvas, context: g } = sheet(UNITS, UNITS, SIZE / UNITS), r = randomOf(which)
  const line = (points: Cut) => { g.beginPath(); for (const [x, y] of points) g.lineTo(x, y) }
  g.fillStyle = '#000'
  g.fillRect(0, 0, UNITS, UNITS)
  g.fillStyle = '#fff'
  line(([[6, 5], [30, 4], [52, 5], [66, 6], [67, 28], [66, 50], [67, 65], [44, 67], [22, 66], [5, 67], [4, 44], [5, 22]] as const).map(([x, y]) => [x + (r() - 0.5) * 1.4, y + (r() - 0.5) * 1.4] as const))
  g.fill()
  g.fillStyle = g.strokeStyle = '#000'
  for (let i = 0; i < 16; i++) {
    const side = Math.floor(r() * 4), u = 5 + r() * 62
    g.beginPath()
    g.arc(side === 1 ? 67 : side === 3 ? 4.5 : u, side === 0 ? 4.5 : side === 2 ? 67 : u, 0.6 + r() * 1.3, 0, 7)
    g.fill()
  }
  if (which !== 'answer') {
    g.font = FONT.seal(UNITS * 0.8)
    g.textAlign = 'center'
    g.textBaseline = 'middle'
    g.fillText(which, UNITS / 2, UNITS * 0.52)
    return canvas
  }
  g.lineWidth = 3.1
  for (const [i, { lines, ring }] of LETTERS.entries()) {
    g.save()
    g.translate(9.2 + (i % 2) * 28.2, 9 + Math.floor(i / 2) * 28.4)
    for (const points of lines) { line(points); g.stroke() }
    if (ring === true) { g.beginPath(); g.arc(12.6, 20.6, 4.4, 0, 7); g.stroke() }
    g.restore()
  }
  return canvas
}
