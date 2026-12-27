// Lines that run through words, such as the side of a box that a text has
// grown past. They are looked for in the picture without letters, where no
// stroke is taken for one. What a style strikes through has its line in the
// colour of its letters, and that is gone too.
import { fromRgb, type Rgb, toHex } from '../colour.ts'
import { inParts } from '../share.ts'
import { boundOf, MILLIONTHS, type Notes, type Sight } from './checks.ts'
import { apart, colourAt, type Lettered } from './ink.ts'
import type { Region } from './look.ts'
import type { Line } from './page.ts'
import type { Pixels } from './png.ts'
import { cutTo, isCovered, isInked, most, ratio } from './reading.ts'

const CLEAR = 4          // In px: so far above a line and below it, its ground shows again.
const SHOWS = 0.1        // Summed over three channels.
const MIDDLE = 0.25      // Of the height of the letters. What lies further down underlines them.
const BEHIND = 2         // In em, or as far as the words go.
const PAST = 0.5         // In em. What crosses a price out ends with it, or a little after it.
const GAP = 6            // In px. The dashes of a line of 2px stand 4 apart, and where another line crosses it nothing is thin either.
const DASHES = 1 / 3     // Of a dashed line, at the least.

/** Where a line goes on past the end of words, and which these are among the lines of the page. */
export interface Stretch { readonly line: number; readonly from: number; readonly to: number; readonly y: number }
export interface Struck extends Stretch {
  /** Its contrast with its ground. */
  readonly by: number
}

/** What is thin at a point, and its ground: it differs from what is above it and below it, and by twice as much as these from each other. */
const thinIn = (picture: Pixels, scale: number) => (column: number, row: number): readonly [ink: Rgb, on: Rgb] | undefined => {
  const off = Math.round(CLEAR * scale)
  if (column < 0 || column >= picture.width || row < off || row + off >= picture.height) return undefined
  const ink = colourAt(picture, [column, row]), above = colourAt(picture, [column, row - off]), below = colourAt(picture, [column, row + off])
  return Math.min(apart(ink, above), apart(ink, below)) > Math.max(SHOWS, 2 * apart(above, below)) ? [ink, above] : undefined
}

/** The lines that run through words and on past an end of them, each once for every row and end where it does. */
export function strikesIn(lines: readonly Line[], bare: Pixels, scale: number): Stretch[] {
  const thin = thinIn(bare, scale)
  /** Followed from inside of the words to one side, as far as it goes. */
  const pastEnd = (l: Line, row: number, side: 1 | -1): Omit<Stretch, 'line'> | undefined => {
    const { ink: { x, w }, size } = l, edge = side < 0 ? x : x + w, start = Math.floor((edge - side * Math.min(w, BEHIND * size)) * scale), y = row / scale
    let last = start
    for (let column = start; Math.abs(column - last) <= GAP * scale; column += side) if (thin(column, row)) last = column
    const end = (side < 0 ? last : last + 1) / scale, from = Math.min(edge, end), to = Math.max(edge, end)
    // Words that stand there can be crossed out together with these.
    const isThere = ({ ink: o }: Line) => o.y < y && o.y + o.h > y && o.x < to && o.x + o.w > from
    return (end - edge) * side < PAST * size || lines.some(o => o !== l && isThere(o)) ? undefined : { from, to, y }
  }
  return lines.flatMap((l, line) => {
    const { y, w, h } = l.ink, first = Math.floor((y + h * MIDDLE) * scale), rows = Math.ceil((y + h * (1 - MIDDLE)) * scale) - first
    if (l.withdrawn || l.drawn || l.chars < 2 || h > w) return []
    return Array.from({ length: rows }, (_, i) => ([-1, 1] as const).flatMap(side => pastEnd(l, first + i, side) ?? [])).flat().map(found => ({ line, ...found }))
  })
}

/** The part of the page that holds all of these, with their ground. */
export function around(all: readonly Stretch[]): Region | undefined {
  if (!all.length) return undefined
  const x = Math.floor(Math.min(...all.map(s => s.from))), y = Math.max(0, Math.min(...all.map(s => s.y)) - 2 * CLEAR)
  return { x, y, width: Math.ceil(Math.max(...all.map(s => s.to))) - x, height: Math.max(...all.map(s => s.y)) + 2 * CLEAR - y }
}

/** How strong they are in a picture of that part at its full size. At half of it a line of one pixel has half its strength. */
export function strengths(all: readonly Stretch[], near: Pixels, { x, y }: Region): Struck[] {
  const thin = thinIn(near, 1), hex = (colour: Rgb) => toHex(fromRgb(colour))
  const inRow = ({ from, to }: Stretch, row: number): number => {
    const wide = Math.ceil(to - from), found = Array.from({ length: wide }, (_, i) => thin(Math.floor(from) - x + i, row)).flatMap(is => (is ? [ratio(hex(is[0]), hex(is[1]))] : []))
    return found.length < wide * DASHES ? 0 : found.toSorted((a, b) => a - b)[found.length >> 1]!
  }
  return all.map(s => ({ ...s, by: Math.max(inRow(s, s.y - y), inRow(s, s.y - y + 1)) }))
}

/** The box that draws a line there, by one of its sides or by being as thin as one. What a style puts before an element or after it has no name. */
function ownerOf({ from, to, y }: Stretch, boxes: Sight['facts']['boxes']): string | undefined {
  const middle = (from + to) / 2, isThere = (side: number) => Math.abs(side - y) <= CLEAR
  return boxes.findLast(b => b.x <= middle && b.x + b.w >= middle && ((b.border[0] && isThere(b.y)) || (b.border[2] && isThere(b.y + b.h)) || (b.fill && b.h <= CLEAR && isThere(b.y))))?.at
}

export function measureStruck({ facts: { boxes }, lines, struck }: Sight, note: Notes): void {
  const isRead = (l: Lettered) => l.shown && l.within === 1 && !l.behind && !l.rolls && isInked(l) && !isCovered(l)
  const seen = struck.map(s => ({ ...s, l: lines[s.line]! })).filter(({ l }) => isRead(l))
  for (const here of Map.groupBy(seen, ({ l }) => JSON.stringify([l.at, note.meantAt('struck', l.by)])).values()) {
    const worst = most(here, one => one.by), { l, by } = worst, owner = ownerOf(worst, boxes)
    const whose = owner ? ` of ${owner}` : '', strong = `with a contrast of ${cutTo(by, 1)}; up to ${boundOf('struck')} it would count as ground`
    note('struck', inParts(by, MILLIONTHS), `${l.at} "${l.text}" is crossed by a line${whose} that goes on past it, ${strong}`, l.by, l.at)
  }
  if (lines.some(l => l.shown && !l.drawn)) note('struck', [0, 1], '', undefined)
}
