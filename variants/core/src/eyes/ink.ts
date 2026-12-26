// What the letters of a line stand on. The frame is drawn twice, the second
// time without its letters: where the two pictures differ stands a letter, and
// the second shows what is behind it. This holds over pictures, gradients and
// anything that lies across, where styles tell nothing.
import { distance, fromHex, fromRgb, type Rgb, toHex, toRgb } from '../colour.ts'
import type { Line, Meeting, Point } from './page.ts'
import { patchesOf, tally } from './palette.ts'
import type { Pixels } from './png.ts'
import { ratio } from './reading.ts'

export interface Lettered extends Line {
  /** Of the colours behind its letters, the one they are hardest to read on. */
  readonly under: string
  /** The colour that its letters come out in there. */
  readonly shows: string
  /** It is on the picture, and not past its end or scrolled away in a box. */
  readonly shown: boolean
  /** How much of its letters lies under something, from 0 to 1. Null where that cannot be told, as of letters in the colour of their ground. */
  readonly covered: number | null
}

/** Takes the letters out of the page. Runs inside it. */
export function hideLetters(): void {
  const s = document.createElement('style')
  s.id = 'without-letters'
  s.textContent = `*, ::before, ::after, ::first-letter, ::marker, ::placeholder { transition: none !important; -webkit-text-fill-color: transparent !important; -webkit-text-stroke-color: transparent !important; text-shadow: none !important; text-decoration-color: transparent !important; text-emphasis-color: transparent !important }
svg text, svg tspan, svg textPath { fill: transparent !important; stroke: transparent !important }`
  document.head.append(s)
}
export function showLetters(): void { document.getElementById('without-letters')?.remove() }

const CHANGED = 18      // Summed over three channels of 256 steps.
const FEWEST = 3        // Pixels that a letter changes, at half size.
const PART = 0.15       // A colour behind less of the letters is an edge or a speck.
const ALMOST = 0.03     // In OKLab, the same colour to the eye.

const differs = (shot: Pixels, bare: Pixels, column: number, row: number): boolean => {
  const a = (row * shot.width + column) * shot.channels, b = (row * bare.width + column) * bare.channels
  return Math.abs(shot.data[a]! - bare.data[b]!) + Math.abs(shot.data[a + 1]! - bare.data[b + 1]!) + Math.abs(shot.data[a + 2]! - bare.data[b + 2]!) > CHANGED
}

/** Whether both of two lines that meet can be seen there. One can lie behind a box of the other. */
export function bothShow({ ofUpper, ofLower }: Meeting, shot: Pixels, bare: Pixels, scale: number): boolean {
  const show = (points: readonly Point[]) => {
    const inside = points.map(([x, y]) => [Math.floor(x * scale), Math.floor(y * scale)] as const).filter(([x, y]) => x >= 0 && y >= 0 && x < shot.width && y < shot.height)
    return inside.filter(([x, y]) => differs(shot, bare, x, y)).length * 2 > inside.length
  }
  return show(ofUpper) && show(ofLower)
}

const blend = (ink: Rgb, under: Rgb, share: number): Rgb => [0, 1, 2].map(i => ink[i]! * share + under[i]! * (1 - share)) as unknown as Rgb

const ASTRAY = 0.1      // More letters than that between the letters: they were not set again as the page set them.

/** How much of the letters is not on the picture, though it should be. */
function coveredOf({ points, blanks }: Line, shot: Pixels, bare: Pixels, scale: number): number | null {
  const onPicture = (list: readonly Point[]) => list.map(([x, y]) => [Math.floor(x * scale), Math.floor(y * scale)] as const).filter(([x, y]) => x >= 0 && y >= 0 && x < shot.width && y < shot.height)
  const inside = onPicture(points), between = onPicture(blanks)
  if (between.filter(([x, y]) => differs(shot, bare, x, y)).length > between.length * ASTRAY) return null
  // A stroke can be thinner than a pixel of the picture, and then lies in one of two.
  const shows = ([x, y]: readonly [number, number]) => [[0, 0], [1, 0], [-1, 0], [0, 1], [0, -1]].some(([a, b]) => { const c = x + a!, r = y + b!; return c >= 0 && r >= 0 && c < shot.width && r < shot.height && differs(shot, bare, c, r) })
  return inside.length < FEWEST ? null : inside.filter(p => !shows(p)).length / inside.length
}

export function letters(line: Line, shot: Pixels, bare: Pixels, scale: number): Lettered {
  const { x, y, w, h } = line.ink, ink = toRgb(fromHex(line.colour)!)
  const x0 = Math.max(0, Math.floor(x * scale)), x1 = Math.min(shot.width, Math.ceil((x + w) * scale))
  const y0 = Math.max(0, Math.floor(y * scale)), y1 = Math.min(shot.height, Math.ceil((y + h) * scale))
  const all: number[] = [], behind: number[] = []
  for (let row = y0; row < y1; row++) for (let column = x0; column < x1; column++) {
    const b = (row * bare.width + column) * bare.channels, r = bare.data[b]!, g = bare.data[b + 1]!, blue = bare.data[b + 2]!
    all.push(r, g, blue)
    if (differs(shot, bare, column, row)) behind.push(r, g, blue)
  }
  const from = behind.length / 3 >= FEWEST ? behind : all
  if (!from.length || !line.within) return { ...line, under: line.colour, shows: line.colour, shown: false, covered: null }
  const grounds = patchesOf(tally({ width: from.length / 3, height: 1, channels: 3, data: Uint8Array.from(from) }), PART).map(p => {
    const under = toRgb(p.colour), shows = toHex(fromRgb(blend(ink, under, line.strength)))
    return { under: toHex(fromRgb(under)), shows, reads: ratio(shows, toHex(fromRgb(under))) }
  })
  const worst = grounds.reduce((a, b) => (b.reads < a.reads ? b : a))
  // Letters in the colour of their ground change nothing either; those are weak, not covered.
  const alike = distance(toRgb(fromHex(worst.shows)!), toRgb(fromHex(worst.under)!)) < ALMOST
  return { ...line, under: worst.under, shows: worst.shows, shown: true, covered: alike ? null : coveredOf(line, shot, bare, scale) }
}
