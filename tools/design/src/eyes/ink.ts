// What the letters of a line stand on. The frame is drawn three times: as it
// is, without its letters, and with all of them in one loud colour. Where the
// last two differ stands a letter, be it ever so pale, and the second shows
// what is behind it. This holds over pictures, gradients and anything that
// lies across, where styles tell nothing.
import { distance, fromHex, fromRgb, type Rgb, toHex, toRgb } from '../colour.ts'
import type { Line, Meeting, Point } from './page.ts'
import type { Patch } from './palette.ts'
import type { Pixels } from './png.ts'
import { ratio } from './reading.ts'
import type { Tint } from './setting.ts'

/** One frame, drawn three times. */
export interface Thrice {
  readonly shot: Pixels
  readonly bare: Pixels
  readonly painted: Pixels
  /** Pixels of the pictures in one of the page. */
  readonly scale: number
}

export interface Lettered extends Line {
  /** The colour behind its letters, where they are hardest to read. */
  readonly under: string
  /** The colour that its letters come out in there. */
  readonly shows: string
  /** It is on the picture, and not past its end or scrolled away in a box. */
  readonly shown: boolean
  /** How much of its letters lies under something, from 0 to 1. Null where that cannot be told. */
  readonly covered: number | null
  /** Its letters come out much weaker than they are written, as under a veil or a filter. */
  readonly veiled: boolean
}

/** Draws every letter of the page in this colour. Runs inside it. */
export function paintLetters(colour: string): void {
  const ID = 'painted-letters', s = document.getElementById(ID) ?? document.head.appendChild(Object.assign(document.createElement('style'), { id: ID }))
  s.textContent = `*, ::before, ::after, ::first-letter, ::marker, ::placeholder { transition: none !important; text-shadow: none !important;
  -webkit-text-fill-color: ${colour} !important; -webkit-text-stroke-color: transparent !important;
  text-decoration-color: transparent !important; text-emphasis-color: transparent !important }
svg text, svg tspan, svg textPath { fill: ${colour} !important; stroke: transparent !important }`
}
export function showLetters(): void { document.getElementById('painted-letters')?.remove() }

const LOUD = ['#ff00ff', '#00ff00'] as const, UNLIKE = 0.2
/** A colour that shows on everything in the picture. */
export const loudOn = (palette: readonly Patch[]): string =>
  LOUD.find(loud => palette.every(p => distance(toRgb(fromHex(loud)!), toRgb(p.colour)) > UNLIKE)) ?? LOUD[0]

const CHANGED = 0.07    // Summed over three channels.
const FEWEST = 3        // Points that tell something of a line.
const ASTRAY = 0.1      // More letters than that between the letters: they were not set again as the page set them.
const EMOJI = /\p{Emoji_Presentation}|\ufe0f/u   // Drawn in colours of their own, whatever is written.
const BLUR = 1          // Pixels by which a letter can reach out of its box.
const VEILED = 0.5      // Of 7,996 lines with nothing over them, on 51 pages, none came out by less than 0.60.
const STRETCH = 2       // In em. Whoever cannot read two letters loses the word.
const SPARSE = 0.4      // A stretch with fewer letters than that is mostly the space between two words.
const LOST = 0.25       // A word is gone with a quarter of its strokes, as where it stands half on a bar of its own colour.

type Spot = readonly [column: number, row: number]
const isOn = ([column, row]: Spot, { width, height }: Pixels) => column >= 0 && row >= 0 && column < width && row < height
const spotsOf = (points: readonly Point[], { bare, scale }: Thrice): Spot[] =>
  points.map(([x, y]): Spot => [Math.floor(x * scale), Math.floor(y * scale)]).filter(s => isOn(s, bare))
/** The pixels of a box, and so many more on each side. */
function pixelsIn({ x, y, w, h }: Line['ink'], { bare, scale }: Thrice, more = 0): Spot[] {
  const left = Math.max(0, Math.floor(x * scale) - more), wide = Math.min(bare.width, Math.ceil((x + w) * scale) + more) - left
  const top = Math.max(0, Math.floor(y * scale) - more), high = Math.min(bare.height, Math.ceil((y + h) * scale) + more) - top
  return wide > 0 && high > 0 ? Array.from({ length: wide * high }, (_, i): Spot => [left + (i % wide), top + Math.floor(i / wide)]) : []
}
const colourAt = ({ width, channels, data }: Pixels, [column, row]: Spot): Rgb => {
  const i = (row * width + column) * channels
  return [data[i]! / 255, data[i + 1]! / 255, data[i + 2]! / 255]
}
const mixed = (a: Rgb, b: Rgb, share: number): Rgb => [a[0] * share + b[0] * (1 - share), a[1] * share + b[1] * (1 - share), a[2] * share + b[2] * (1 - share)]
const apart = (a: Rgb, b: Rgb) => Math.abs(a[0] - b[0]) + Math.abs(a[1] - b[1]) + Math.abs(a[2] - b[2])
const isLetter = ({ painted, bare }: Thrice, s: Spot) => apart(colourAt(painted, s), colourAt(bare, s)) > CHANGED

/** Whether both of two lines that meet can be seen there. One can lie behind a box of the other. */
export function bothShow({ ofUpper, ofLower }: Meeting, drawn: Thrice): boolean {
  const show = (points: readonly Point[]) => { const spots = spotsOf(points, drawn); return spots.filter(s => isLetter(drawn, s)).length * 2 > spots.length }
  return show(ofUpper) && show(ofLower)
}

export function letters(line: Line, drawn: Thrice): Lettered {
  const box = pixelsIn(line.view, drawn)
  if (!line.within || !box.length) return { ...line, under: line.colour, shows: line.colour, shown: false, covered: null, veiled: false }
  const { seen, covered } = coverOf(line, drawn), whole = spotsOf(line.points, drawn).length === line.points.length
  // An outline changes the picture too, beside the letters that were counted.
  const part = covered === null || !whole || line.tints.length > 1 || EMOJI.test(line.text) ? 1 : comesOut(line, seen, covered, drawn), veiled = part < VEILED
  // A line that could not be set again is read wherever a letter stands in its box, and one without a letter by the box.
  const inked = () => { const spots = box.filter(s => isLetter(drawn, s)); return spots.length >= FEWEST ? spots : box }
  const along = line.ink.w >= line.ink.h ? 0 : 1, tints = veiled ? line.tints.map(({ colour, strength }) => ({ colour, strength: strength * part })) : line.tints
  const read = hardest(tints, seen.length >= FEWEST ? seen : inked(), drawn.bare, along, line.size * STRETCH * drawn.scale) ?? { under: line.colour, shows: line.colour }
  return { ...line, ...read, shown: true, covered, veiled }
}

/** The points of a line where its letters show, and how much of them lies under something. */
function coverOf(line: Line, drawn: Thrice): { readonly seen: readonly Spot[]; readonly covered: number | null } {
  // A stroke can be thinner than a pixel of the picture, and then lies in one of two.
  const shows = ([x, y]: Spot) => ([[x, y], [x + 1, y], [x - 1, y], [x, y + 1], [x, y - 1]] as const).some(s => isOn(s, drawn.bare) && isLetter(drawn, s))
  const own = spotsOf(line.points, drawn), mixed = spotsOf(line.mixed, drawn), between = spotsOf(line.blanks, drawn)
  const seen = own.filter(shows), lost = own.filter(s => !shows(s))
  if (own.length < FEWEST || between.filter(s => isLetter(drawn, s)).length > between.length * ASTRAY) return { seen, covered: null }
  // What cannot be told apart from another line is as its surroundings are.
  const away = (some: readonly Spot[], [x, y]: Spot) => Math.min(...some.map(([a, b]) => Math.hypot(a - x, b - y)))
  const under = lost.length ? mixed.filter(s => away(lost, s) < away(seen, s)) : []
  return { seen, covered: (lost.length + under.length) / (own.length + mixed.length) }
}

/** How much of the colour that a line is written in comes out. No style tells what a veil over it takes away. The
 *  picture does: by how much its letters change it, against how much they would in the colour that is written. */
function comesOut(line: Line, seen: readonly Spot[], covered: number, drawn: Thrice): number {
  const { shot, bare, scale } = drawn, [{ colour, strength }] = line.tints, ink = toRgb(fromHex(colour)!)
  const written = (strength * seen.reduce((sum, s) => sum + apart(ink, colourAt(bare, s)), 0)) / seen.length
  const came = pixelsIn(line.view, drawn, BLUR).reduce((sum, s) => sum + apart(colourAt(shot, s), colourAt(bare, s)), 0)
  return came / (line.area * scale ** 2 * (1 - covered) * written)
}

/** What is behind the letters in the stretch of a line that is hardest to read, and what they come out in there. Letters
 *  in the colour of their ground are read by their outline. */
function hardest(tints: readonly Tint[], spots: readonly Spot[], bare: Pixels, along: 0 | 1, wide: number): { readonly under: string; readonly shows: string } | undefined {
  const inks = tints.map(({ colour, strength }) => ({ ink: toRgb(fromHex(colour)!), strength })), known = new Map<string, { under: string; shows: string; reads: number }>()
  const behind = (spot: Spot) => {
    const ground = colourAt(bare, spot), under = toHex(fromRgb(ground))
    let is = known.get(under)
    if (!is) {
      const each = inks.map(({ ink, strength }) => { const shows = toHex(fromRgb(mixed(ink, ground, strength))); return { under, shows, reads: ratio(shows, under) } })
      is = each.reduce((a, b) => (b.reads > a.reads ? b : a))
      known.set(under, is)
    }
    return is
  }
  const all = spots.map(s => ({ at: s[along], ...behind(s) })).sort((a, b) => a.at - b.at), first = all[0], last = all.at(-1)
  if (!first || !last) return undefined
  const weak = (some: typeof all) => some.toSorted((a, b) => a.reads - b.reads)[Math.floor(some.length * LOST)]!
  const least = Math.max(FEWEST, (all.length * wide * SPARSE) / (last.at - first.at + 1))
  let worst = weak(all)
  for (let from = first.at; from <= last.at - wide / 2; from += Math.max(1, wide / 4)) {
    const here = all.filter(s => s.at >= from && s.at < from + wide)
    if (here.length < least) continue
    const one = weak(here)
    if (one.reads < worst.reads) worst = one
  }
  return worst
}
