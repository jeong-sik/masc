/** Numbers, lengths of time and names, cut to the room they have. */

import { sheet } from './sheets'

/** Width of a text in CSS pixels, in a CSS font. */
export type Measure = (text: string, font: string) => number

/** The CSS font of a text at a size. */
export type FontAt = (size: number) => string

export interface Sizes { readonly from: number; readonly to: number }

/** Measures with the fonts of the page, on a canvas nobody sees. */
export function measuring(): Measure {
  const { context } = sheet(1, 1)
  return (text, font) => {
    context.font = font
    return context.measureText(text).width
  }
}

export const amount = (n: number): string => n.toLocaleString('ko-KR')

export interface KnownSum { readonly n: number; readonly least: boolean }

/** Adds up what is known. `least` when a part is not, so that the sum may be larger. Null when nothing is known. */
export function sumOf(parts: readonly (number | null)[]): KnownSum | null {
  const known = parts.filter((n) => n !== null)
  return known.length === 0 && parts.length > 0 ? null : { n: known.reduce((a, b) => a + b, 0), least: known.length < parts.length }
}

export const sumText = (sum: KnownSum | null): string =>
  sum === null ? '모름' : `${amount(sum.n)}${sum.least ? '+' : ''}`

export interface Span { readonly n: number; readonly unit: string }

/** A length of time in its largest whole unit, rounded down. */
export function spanOf(seconds: number): Span {
  const s = Math.max(0, Math.floor(seconds))
  if (s < 60) return { n: s, unit: '초' }
  if (s < 3600) return { n: Math.floor(s / 60), unit: '분' }
  if (s < 86400) return { n: Math.floor(s / 3600), unit: '시간' }
  return { n: Math.floor(s / 86400), unit: '일' }
}

/** Where the last part of a Keeper name begins: what tells it from the others of its family. */
export function tailStart(name: string): number {
  return Math.max(name.lastIndexOf('-'), name.lastIndexOf('_'), name.lastIndexOf('.')) + 1
}

/** The longest beginning (or, from the end, the longest ending) that fits with an ellipsis. */
function cut(text: string, fits: (candidate: string) => boolean, keepEnd: boolean): string {
  const letters = [...text]
  let low = 0, high = letters.length
  while (low < high) {
    const middle = Math.ceil((low + high) / 2)
    const part = keepEnd ? `…${letters.slice(letters.length - middle).join('')}` : `${letters.slice(0, middle).join('').trimEnd()}…`
    if (fits(part)) low = middle
    else high = middle - 1
  }
  return keepEnd ? `…${letters.slice(letters.length - low).join('')}` : `${letters.slice(0, low).join('').trimEnd()}…`
}

export interface FittedName {
  readonly size: number
  /** What it shares with others of its family, drawn dimmer. */
  readonly head: string
  readonly tail: string
}

/** A Keeper name on one line: smaller first, then without its middle, because its ending tells it apart. */
export function fitName(name: string, room: number, sizes: Sizes, font: FontAt, measure: Measure): FittedName {
  const at = tailStart(name)
  const wide = measure(name, font(sizes.from))
  if (wide <= room) return { size: sizes.from, head: name.slice(0, at), tail: name.slice(at) }
  const size = Math.max(sizes.to, Math.floor(sizes.from * room / wide * 2) / 2)
  const fits = (text: string) => measure(text, font(size)) <= room
  if (fits(name)) return { size, head: name.slice(0, at), tail: name.slice(at) }
  const tail = name.slice(at)
  if (at > 0 && fits(`${name.slice(0, 1)}…${tail}`)) {
    return { size, head: cut(name.slice(0, at), (head) => fits(head + tail), false), tail }
  }
  return { size, head: '', tail: cut(tail, fits, true) }
}

export interface FittedLines { readonly size: number; readonly lines: readonly string[] }

/** The name of a flow: one line, else two broken where they come out most even, then smaller, then an ellipsis. */
export function fitLines(text: string, room: number, sizes: Sizes, most: 1 | 2, font: FontAt, measure: Measure): FittedLines {
  const width = (part: string, size: number) => measure(part, font(size))
  const one = width(text, sizes.from)
  if (one <= room) return { size: sizes.from, lines: [text] }
  const whole = sizes.from * room / one, oneSize = Math.max(sizes.to, whole)
  if (most === 1 || (whole >= sizes.to && whole >= sizes.from * 0.82)) {
    return { size: oneSize, lines: [width(text, oneSize) <= room ? text : cut(text, (part) => width(part, oneSize) <= room, false)] }
  }
  const halves = halvesOf(text, (part) => width(part, sizes.from))
  const widest = Math.max(width(halves[0], sizes.from), width(halves[1], sizes.from))
  const size = Math.max(sizes.to, Math.min(sizes.from, sizes.from * room / widest))
  const fits = (part: string) => width(part, size) <= room
  if (halves.every(fits)) return { size, lines: halves }
  // Too long for both lines: the first takes all it can, and only the end is lost.
  const first = longestStart(text, fits), rest = text.slice(first.length).trimStart()
  return { size, lines: [first, fits(rest) ? rest : cut(rest, fits, false)] }
}

/** As many whole words as fit, or as many letters when the first word alone is too long. */
function longestStart(text: string, fits: (part: string) => boolean): string {
  const ends = [...text.matchAll(/ /g)].map(({ index }) => index).filter((end) => fits(text.slice(0, end)))
  const last = ends.at(-1)
  return last === undefined ? cut(text, fits, false).slice(0, -1) : text.slice(0, last)
}

function halvesOf(text: string, width: (part: string) => number): readonly [string, string] {
  let best: readonly [string, string] | null = null, bestWidth = Infinity
  for (const { index } of text.matchAll(/[ ·/-]/g)) {
    const at = text[index] === ' ' ? index : index + 1
    const pair = [text.slice(0, at).trimEnd(), text.slice(at).trimStart()] as const
    if (pair[0] === '' || pair[1] === '') continue
    const widest = Math.max(width(pair[0]), width(pair[1]))
    if (widest < bestWidth) { best = pair; bestWidth = widest }
  }
  if (best !== null) return best
  const letters = [...text], middle = Math.ceil(letters.length / 2)
  return [letters.slice(0, middle).join(''), letters.slice(middle).join('')]
}
