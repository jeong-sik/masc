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
  /** The colour of the letters in the last one. */
  readonly loud: string
  /** Pixels of the pictures in one of the page. */
  readonly scale: number
}

export interface Lettered extends Line {
  /** The colour behind its letters, where they are hardest to read. */
  readonly under: string
  /** The colour that its letters come out in there. */
  readonly shows: string
  /** All of its letters stand on one colour. */
  readonly plain: boolean
  /** It is on the picture, and not past its end or scrolled away in a box. */
  readonly shown: boolean
  /** How much of its letters lies under something, from 0 to 1. Null where that cannot be told. */
  readonly covered: number | null
  /** The same for the two letters of it that are worst off. In a long line a whole word is only a small part. */
  readonly hidden: number | null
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
// How the change that a letter makes to the picture tells whose it is, as lengths in the cube of colours.
const UNSURE = 0.03     // Less than this tells nothing.
const LEAST = 0.25      // Of the change that the colour of the line would make.
const SLANT = 0.5       // To the side for each step along: red over black on white makes 0.7, black itself next to nothing.
const STRANGE = 0.2     // With fewer letters in its own colour, and most in another, a line is not drawn as it is written.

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
const minus = (a: Rgb, b: Rgb): Rgb => [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
const blend = (a: Rgb, b: Rgb, share: number): Rgb => [a[0] * share + b[0] * (1 - share), a[1] * share + b[1] * (1 - share), a[2] * share + b[2] * (1 - share)]
const apart = (a: Rgb, b: Rgb) => Math.abs(a[0] - b[0]) + Math.abs(a[1] - b[1]) + Math.abs(a[2] - b[2])

/** What a colour comes out in on this ground. */
export const laidOn = ({ colour, strength }: Tint, ground: string): string => toHex(fromRgb(blend(toRgb(fromHex(colour)!), toRgb(fromHex(ground)!), strength)))

type Is = (s: Spot) => boolean
const letterIn = ({ painted, bare }: Thrice): Is => s => apart(colourAt(painted, s), colourAt(bare, s)) > CHANGED
/** A stroke can be thinner than a pixel of the picture, and then lies in one of two. */
const around = ({ bare }: Thrice, is: Is): Is => ([x, y]) => ([[0, 0], [1, 0], [-1, 0], [0, 1], [0, -1]] as const).some(([a, b]) => isOn([x + a, y + b], bare) && is([x + a, y + b]))

/** Tells where a letter of this line stands. What changes the picture towards another colour than that of the line is a
 *  letter of another one that lies over it. */
function ownOf(line: Line, drawn: Thrice): Is {
  const isLetter = letterIn(drawn), { shot, bare, painted } = drawn, [{ colour, strength }] = line.tints
  // Of these nobody knows what they come out in.
  if (line.tints.length > 1 || line.cast || EMOJI.test(line.text)) return isLetter
  const ink = toRgb(fromHex(colour)!), loud = toRgb(fromHex(drawn.loud)!)
  return s => {
    if (!isLetter(s)) return false
    const ground = colourAt(bare, s), towards = minus(ink, ground), came = minus(colourAt(shot, s), ground), far = Math.hypot(...towards)
    const filled = Math.hypot(...minus(colourAt(painted, s), ground)) / Math.hypot(...minus(loud, ground)), whole = far * strength * Math.min(1, filled)
    if (whole < UNSURE) return true
    const along = (came[0] * towards[0] + came[1] * towards[1] + came[2] * towards[2]) / far, aside = Math.sqrt(Math.max(0, Math.hypot(...came) ** 2 - along ** 2))
    return along > whole * LEAST && aside < along * SLANT + UNSURE
  }
}

/** Whether both of two lines that meet can be seen there. One can lie behind a box of the other, or under its letters. */
export function bothShow({ upper, lower, ofUpper, ofLower }: Meeting, lines: readonly Line[], drawn: Thrice): boolean {
  const show = (line: Line | undefined, points: readonly Point[]) => {
    const spots = spotsOf(points, drawn)
    return !!line && !line.rolls && spots.filter(around(drawn, ownOf(line, drawn))).length * 2 > spots.length
  }
  return show(lines[upper], ofUpper) && show(lines[lower], ofLower)
}

export function letters(line: Line, drawn: Thrice): Lettered {
  const box = pixelsIn(line.view, drawn)
  if (!line.within || !box.length) return { ...line, under: line.colour, shows: line.colour, plain: true, shown: false, covered: null, hidden: null, veiled: false }
  const along = line.ink.w >= line.ink.h ? 0 : 1, wide = line.size * STRETCH * drawn.scale
  const { seen, gone, covered, hidden } = coverOf(line, drawn, along, wide), whole = spotsOf(line.points, drawn).length === line.points.length
  // An outline changes the picture too, beside the letters that were counted.
  const part = gone === null || !whole || line.tints.length > 1 || EMOJI.test(line.text) ? 1 : comesOut(line, seen, gone, drawn), veiled = part < VEILED
  // A line that could not be set again is read wherever a letter stands in its box, and one without a letter by the box.
  const inked = () => { const spots = box.filter(letterIn(drawn)); return spots.length >= FEWEST ? spots : box }
  const tints = veiled ? line.tints.map(({ colour, strength }) => ({ colour, strength: strength * part })) : line.tints
  const read = hardest(tints, seen.length >= FEWEST ? seen : inked(), drawn.bare, along, wide) ?? { under: line.colour, shows: line.colour, plain: true }
  return { ...line, ...read, shown: true, covered, hidden, veiled }
}

/** The stretches of a line that are so wide and hold enough of its letters to tell something, from its first letter to its last. */
function stretches<T extends { readonly at: number }>(all: readonly T[], wide: number): T[][] {
  const down = all.toSorted((a, b) => a.at - b.at), first = down[0]?.at ?? 0, last = down.at(-1)?.at ?? 0
  const least = Math.max(FEWEST, (down.length * wide * SPARSE) / (last - first + 1)), end = Math.max(first, last - wide + 1), found: T[][] = []
  for (let from = first; ; from = Math.min(end, from + Math.max(1, wide / 4))) {
    const here = down.filter(s => s.at >= from && s.at < from + wide)
    if (here.length >= least) found.push(here)
    if (from >= end) return found
  }
}

/** The points of a line where its letters show, and how much of them is not on the picture. Something lies over that
 *  much, unless the line is not drawn in the colour that it is written in: then nobody knows. */
function coverOf(line: Line, drawn: Thrice, along: 0 | 1, wide: number): { readonly seen: readonly Spot[]; readonly gone: number | null; readonly covered: number | null; readonly hidden: number | null } {
  const isLetter = letterIn(drawn), own = spotsOf(line.points, drawn), mixed = spotsOf(line.mixed, drawn), between = spotsOf(line.blanks, drawn)
  const inked = own.filter(around(drawn, isLetter))
  if (line.rolls || own.length < FEWEST || between.filter(isLetter).length > between.length * ASTRAY) return { seen: inked, gone: null, covered: null, hidden: null }
  // What cannot be told apart from another line is as its surroundings are.
  const away = (some: readonly Spot[], [x, y]: Spot) => Math.min(...some.map(([a, b]) => Math.hypot(a - x, b - y)))
  const share = (seen: readonly Spot[]) => {
    const there = new Set(seen), lost = own.filter(s => !there.has(s)), under = lost.length ? mixed.filter(s => away(lost, s) < away(seen, s)) : []
    return (lost.length + under.length) / (own.length + mixed.length)
  }
  const ours = inked.filter(around(drawn, ownOf(line, drawn)))
  if (ours.length < own.length * STRANGE && inked.length * 2 > own.length) return { seen: inked, gone: share(inked), covered: null, hidden: null }
  const covered = share(ours), there = new Set(ours), all = own.map(s => ({ at: s[along], lost: !there.has(s) }))
  return { seen: ours, gone: covered, covered, hidden: Math.max(0, ...stretches(all, wide).map(here => here.filter(s => s.lost).length / here.length)) }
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
function hardest(tints: readonly Tint[], spots: readonly Spot[], bare: Pixels, along: 0 | 1, wide: number): Pick<Lettered, 'under' | 'shows' | 'plain'> | undefined {
  const inks = tints.map(({ colour, strength }) => ({ ink: toRgb(fromHex(colour)!), strength })), known = new Map<string, { under: string; shows: string; reads: number }>()
  const behind = (spot: Spot) => {
    const ground = colourAt(bare, spot), under = toHex(fromRgb(ground))
    let is = known.get(under)
    if (!is) {
      const each = inks.map(({ ink, strength }) => { const shows = toHex(fromRgb(blend(ink, ground, strength))); return { under, shows, reads: ratio(shows, under) } })
      is = each.reduce((a, b) => (b.reads > a.reads ? b : a))
      known.set(under, is)
    }
    return is
  }
  const all = spots.map(s => ({ at: s[along], ...behind(s) }))
  if (!all.length) return undefined
  const weak = (some: typeof all) => some.toSorted((a, b) => a.reads - b.reads)[Math.floor(some.length * LOST)]!
  const { under, shows } = [all, ...stretches(all, wide)].map(weak).reduce((a, b) => (b.reads < a.reads ? b : a))
  return { under, shows, plain: known.size === 1 }
}
