// What the letters of a line stand on. The frame is drawn three times: as it
// is, without its letters, and with all of them in one loud colour. Where the
// last two differ stands a letter, be it ever so pale, and the second shows
// what is behind it. This holds over pictures, gradients and anything that
// lies across, where styles tell nothing. Letters that cast a shadow are read
// against that too, from a fourth picture of the shadows alone.
import { distance, fromHex, fromRgb, type Rgb, toHex, toRgb } from '../colour.ts'
import { boundOf, HIDDEN } from './checks.ts'
import type { Line, Meeting, Point, Writing } from './page.ts'
import type { Patch } from './palette.ts'
import type { Pixels } from './png.ts'
import { ratio } from './reading.ts'
import type { Tint } from './setting.ts'

/** One frame, drawn three times. */
export interface Thrice {
  readonly shot: Pixels
  readonly bare: Pixels
  /** Without its letters, and with the shadows that they cast. None where no letter casts one. */
  readonly shade: Pixels | undefined
  readonly painted: Pixels
  /** The colour of the letters in the last one. */
  readonly loud: string
  /** Pixels of the pictures in one of the page. */
  readonly scale: number
}

/** A place on the page, the colour that is seen there, and whether a letter lies on top. */
export interface Blot { readonly at: Point; readonly colour: string; readonly inked: boolean }

/** What the pictures tell of words. */
export interface Read {
  /** The colour behind their letters, where they are hardest to read. */
  readonly under: string
  /** The colour that the letters come out in there. */
  readonly shows: string
  /** All of the letters stand on one colour. */
  readonly plain: boolean
  /** They are on the picture, and not past its end or scrolled away in a box. */
  readonly shown: boolean
  /** They stand there, and none of their letters changes it. */
  readonly absent: boolean
  /** How much of the letters lies under something, from 0 to 1. Null where that cannot be told. */
  readonly covered: number | null
  /** The same for the two letters that are worst off. In a long line a whole word is only a small part. */
  readonly hidden: number | null
  /** A place where something lies over them: the middle one, where they are worst off. */
  readonly over: Blot | undefined
  /** One where they lie on top, but in the colour of what is behind them, and how much of them does. */
  readonly sunk: (Blot & { readonly part: number }) | undefined
  /** The letters come out much weaker than they are written, or in another colour, as under a veil or a filter. */
  readonly veiled: boolean
}
export interface Lettered extends Line, Read {}

/** Draws every letter of the page in this colour, and its shadow or none. Runs inside it. */
export function paintLetters(colour: string, shadows: boolean): void {
  const ID = 'painted-letters', s = document.getElementById(ID) ?? document.head.appendChild(Object.assign(document.createElement('style'), { id: ID }))
  // A rule for first letters sets each of them by itself, which moves its line by the
  // rounding of a pixel. Where two ways to share out the words of a heading are equally
  // good, that turns one into the other. Without a rule they look like the words around them.
  const first = [...document.querySelectorAll('style')].some(own => own.textContent?.includes(':first-letter')) ? '::first-letter, ' : ''
  s.textContent = `*, ::before, ::after, ${first}::marker, ::placeholder { transition: none !important; ${shadows ? '' : 'text-shadow: none !important;'}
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
const ASTRAY = 0.1      // More letters than that between the letters: they were not set again quite as the page set them.
const LOST_WORD = boundOf('covered.word')
const EMOJI = /\p{Emoji_Presentation}|\ufe0f/u   // Drawn in colours of their own, whatever is written.
const BLUR = 1          // Pixels by which a letter can reach out of its box.
const VEILED = 0.5      // Of 7,996 lines with nothing over them, on 51 pages, none came out by less than 0.60.
const MORE = 1.25       // Times all that its colour can change a point: a letter that does more is not drawn in it.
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
function pixelsIn({ x, y, w, h }: Writing['ink'], { bare, scale }: Thrice, more = 0): Spot[] {
  const left = Math.max(0, Math.floor(x * scale) - more), wide = Math.min(bare.width, Math.ceil((x + w) * scale) + more) - left
  const top = Math.max(0, Math.floor(y * scale) - more), high = Math.min(bare.height, Math.ceil((y + h) * scale) + more) - top
  return wide > 0 && high > 0 ? Array.from({ length: wide * high }, (_, i): Spot => [left + (i % wide), top + Math.floor(i / wide)]) : []
}
export const colourAt = ({ width, channels, data }: Pixels, [column, row]: Spot): Rgb => {
  const i = (row * width + column) * channels
  return [data[i]! / 255, data[i + 1]! / 255, data[i + 2]! / 255]
}
const minus = (a: Rgb, b: Rgb): Rgb => [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
const blend = (a: Rgb, b: Rgb, share: number): Rgb => [a[0] * share + b[0] * (1 - share), a[1] * share + b[1] * (1 - share), a[2] * share + b[2] * (1 - share)]
export const apart = (a: Rgb, b: Rgb): number => Math.abs(a[0] - b[0]) + Math.abs(a[1] - b[1]) + Math.abs(a[2] - b[2])

/** What a colour comes out in on this ground. */
export const laidOn = ({ colour, strength }: Tint, ground: string): string => toHex(fromRgb(blend(toRgb(fromHex(colour)!), toRgb(fromHex(ground)!), strength)))

type Is = (s: Spot) => boolean
const letterIn = ({ painted, bare }: Thrice): Is => s => apart(colourAt(painted, s), colourAt(bare, s)) > CHANGED
/** A stroke can be thinner than a pixel of the picture, and then lies in one of two. */
const around = ({ bare }: Thrice, is: Is): Is => ([x, y]) => ([[0, 0], [1, 0], [-1, 0], [0, 1], [0, -1]] as const).some(([a, b]) => isOn([x + a, y + b], bare) && is([x + a, y + b]))

/** Of several colours, a shadow or an emoji nobody knows what a point of a letter comes out in. */
const isOneInk = (line: Writing) => line.tints.length === 1 && !line.cast && !EMOJI.test(line.text)

/** Tells where a letter of this line stands. What changes the picture towards another colour than that of the line is a
 *  letter of another one that lies over it. In the colour of its ground a letter changes nothing, and `unseen` is the answer. */
function ownOf(line: Writing, drawn: Thrice, unseen: boolean): Is {
  const isLetter = letterIn(drawn), { shot, bare, painted } = drawn, [{ colour, strength }] = line.tints
  if (!isOneInk(line)) return isLetter
  const ink = toRgb(fromHex(colour)!), loud = toRgb(fromHex(drawn.loud)!)
  return s => {
    if (!isLetter(s)) return false
    const ground = colourAt(bare, s), towards = minus(ink, ground), came = minus(colourAt(shot, s), ground), far = Math.hypot(...towards)
    const filled = Math.hypot(...minus(colourAt(painted, s), ground)) / Math.hypot(...minus(loud, ground)), whole = far * strength * Math.min(1, filled)
    if (whole < UNSURE) return unseen
    const along = (came[0] * towards[0] + came[1] * towards[1] + came[2] * towards[2]) / far, aside = Math.sqrt(Math.max(0, Math.hypot(...came) ** 2 - along ** 2))
    return along > whole * LEAST && aside < along * SLANT + UNSURE
  }
}

/** Whether both of two lines that meet can be seen there. One can lie behind a box of the other, or under its letters. */
export function bothShow({ upper, lower, ofUpper, ofLower }: Meeting, lines: readonly Line[], drawn: Thrice): boolean {
  const show = (line: Line | undefined, points: readonly Point[]) => {
    if (!line || line.rolls) return false
    // Letters that are cut out of a picture have no colour to look for.
    const spots = spotsOf(points, drawn), is = line.filled ? letterIn(drawn) : ownOf(line, drawn, false)
    return spots.filter(around(drawn, is)).length * 2 > spots.length
  }
  return show(lines[upper], ofUpper) && show(lines[lower], ofLower)
}

const UNKNOWN = { covered: null, hidden: null, over: undefined, sunk: undefined }
export function letters<W extends Writing>(line: W, drawn: Thrice): W & Read {
  const box = pixelsIn(line.view, drawn)
  if (!line.within || !box.length) return { ...line, ...UNKNOWN, under: line.colour, shows: line.colour, plain: true, shown: false, absent: false, veiled: false }
  const along = line.ink.w >= line.ink.h ? 0 : 1, wide = line.size * STRETCH * drawn.scale
  const { seen, gone, covered, hidden, over, sunk } = coverOf(line, drawn, along, wide), whole = spotsOf(line.points, drawn).length === line.points.length
  // An outline changes the picture too, beside the letters that were counted.
  const turned = gone === null || !whole || line.tints.length > 1 || EMOJI.test(line.text) ? undefined : comesOut(line, seen, gone, covered === null, drawn)
  // A line that could not be set again is read wherever a letter stands in its box, and one without a letter by the box.
  const inked = seen.length >= FEWEST ? seen : box.filter(letterIn(drawn)), spots = inked.length >= FEWEST ? inked : box
  const on = (ground: Pixels) => hardest(turned ? [turned] : line.tints, spots, ground, along, wide)
  const read = on(drawn.bare) ?? { under: line.colour, shows: line.colour, plain: true }, shaded = line.cast && drawn.shade ? on(drawn.shade) : undefined
  // A dark shadow lifts white letters off a bright picture. One that does not help is only beside them.
  const best = shaded && ratio(shaded.shows, shaded.under) > ratio(read.shows, read.under) ? shaded : read
  // As much as may not lie under something may not go down in its ground either.
  const worst = sunk && sunk.part > HIDDEN ? { under: sunk.colour, shows: laidOn(line.tints[0], sunk.colour) } : undefined
  return { ...line, ...best, ...worst, shown: true, absent: !inked.length, covered, hidden, over, sunk, veiled: !!turned }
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

/** How much of the ink that some points of a line stand for is not on the picture between two places along it. */
function missing(line: Writing, drawn: Thrice, along: 0 | 1): (points: number, from?: number, to?: number) => number {
  const { bare, painted, scale } = drawn, loud = toRgb(fromHex(drawn.loud)!), each = (line.area * scale ** 2) / (line.points.length + line.mixed.length)
  const inks = pixelsIn(line.view, drawn, BLUR).filter(ownOf(line, drawn, false)).map(s => { const on = colourAt(bare, s); return { at: s[along], ink: apart(colourAt(painted, s), on) / apart(loud, on) } })
  return (points, from = -Infinity, to = Infinity) => Math.max(0, 1 - inks.reduce((sum, { at, ink }) => (at >= from && at <= to ? sum + ink : sum), 0) / (each * points))
}

interface Cover extends Pick<Read, 'covered' | 'hidden' | 'over' | 'sunk'> { readonly seen: readonly Spot[]; readonly gone: number | null }
/** The points of a line where its letters show, and how much of them is not on the picture. Something lies over that
 *  much, unless the line is drawn in another colour than it is written in, or beside its points: then nobody knows. */
function coverOf(line: Writing, drawn: Thrice, along: 0 | 1, wide: number): Cover {
  const isLetter = letterIn(drawn), isOwn = ownOf(line, drawn, true), own = spotsOf(line.points, drawn), mixed = spotsOf(line.mixed, drawn), between = spotsOf(line.blanks, drawn)
  const inked = own.filter(around(drawn, isLetter))
  // A small dot has less ink than one pixel of the picture holds, and blur leaves of it now more and now less.
  if (line.rolls || own.length < FEWEST || line.area * drawn.scale ** 2 < 1) return { ...UNKNOWN, seen: inked, gone: null }
  // What cannot be told apart from another line is as its surroundings are.
  const away = (some: readonly Spot[], [x, y]: Spot) => Math.min(...some.map(([a, b]) => Math.hypot(a - x, b - y)))
  const share = (seen: readonly Spot[]) => {
    const there = new Set(seen), lost = own.filter(s => !there.has(s)), under = lost.length ? mixed.filter(s => away(lost, s) < away(seen, s)) : []
    return (lost.length + under.length) / (own.length + mixed.length)
  }
  // Under letters that cannot be set again, a line can be left with next to nothing of its colour.
  const ours = inked.filter(around(drawn, isOwn))
  if (ours.length < (line.crossed ? FEWEST : own.length * STRANGE) && inked.length * 2 > own.length) return { ...UNKNOWN, seen: inked, gone: share(inked) }
  const there = new Set(ours), all = own.map(spot => ({ at: spot[along], spot, lost: !there.has(spot) }))
  const parts = stretches(all, wide).map(here => ({ here, lost: here.filter(s => s.lost).length / here.length }))
  let covered = share(ours), hidden = Math.max(0, ...parts.map(p => p.lost))
  if (covered > HIDDEN || hidden > LOST_WORD) {
    // A page can set letters a little beside these points. Then points are lost, and the ink is not.
    const lacks = missing(line, drawn, along)
    covered = Math.min(covered, lacks(own.length + mixed.length))
    hidden = Math.max(0, ...parts.map(({ here, lost }) => Math.min(lost, lacks(here.length, here[0]!.at, here.at(-1)!.at))))
  }
  const isAstray = between.filter(line.crossed ? isOwn : isLetter).length > between.length * ASTRAY
  if (isAstray && (line.crossed || covered > HIDDEN || hidden > LOST_WORD)) return { ...UNKNOWN, seen: inked, gone: null }
  const middle = (some: readonly Spot[]): Blot | undefined => {
    const spot = some.toSorted((a, b) => a[along] - b[along])[some.length >> 1]
    return spot && { at: [spot[0] / drawn.scale, spot[1] / drawn.scale], colour: toHex(fromRgb(colourAt(drawn.shot, spot))), inked: isLetter(spot) }
  }
  const [{ colour, strength }] = line.tints, ink = toRgb(fromHex(colour)!), isSunk = (s: Spot) => Math.hypot(...minus(ink, colourAt(drawn.bare, s))) * strength < UNSURE
  const down = isOneInk(line) ? ours.filter(isSunk) : [], sunk = middle(down), { here } = parts.reduce((a, b) => (b.lost > a.lost ? b : a), { here: all, lost: 0 })
  return { seen: ours, gone: covered, covered, hidden, over: middle(here.filter(s => s.lost).map(s => s.spot)), sunk: sunk && { ...sunk, part: down.length / own.length } }
}

/** What letters come out in, where that is not what they are written in. No style tells what a veil or a filter makes of
 *  them. The picture does: by how much they change it, on as much of it as they cover. */
function comesOut(line: Writing, seen: readonly Spot[], gone: number, isOther: boolean, drawn: Thrice): Tint | undefined {
  const { shot, bare, scale } = drawn, [{ colour, strength }] = line.tints, ink = toRgb(fromHex(colour)!)
  const box = pixelsIn(line.view, drawn, BLUR), inked = line.area * scale ** 2 * (1 - gone)
  const sum = (spots: readonly Spot[], of: (s: Spot) => number) => spots.reduce((all, s) => all + of(s), 0), change = (s: Spot) => apart(colourAt(shot, s), colourAt(bare, s))
  const written = (strength * sum(seen, s => apart(ink, colourAt(bare, s)))) / seen.length
  // A shadow changes more too.
  if (!line.cast && (isOther || sum(seen, change) / seen.length > written * MORE + CHANGED)) {
    const one = (i: 0 | 1 | 2) => Math.min(1, Math.max(0, sum(seen, s => colourAt(bare, s)[i]) / seen.length + sum(box, s => colourAt(shot, s)[i] - colourAt(bare, s)[i]) / inked))
    return { colour: toHex(fromRgb([one(0), one(1), one(2)])), strength: 1 }
  }
  // Of letters in the colour of their ground nobody can tell how much is left.
  const part = written > CHANGED ? sum(box, change) / (inked * written) : 1
  return part < VEILED ? { colour, strength: strength * part } : undefined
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
