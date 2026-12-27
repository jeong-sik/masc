// Finds a text in a page by what the names there come to. Whoever takes a value
// from a picture, or knows the page from before it was brought in, writes 18px
// where it has var(--lead-size).
import { type Colour, fine, fromHex, fromRgb, toHex } from './colour.ts'
import { cssName, cssValue } from './css.ts'
import type { Value } from './expression.ts'
import type { Span } from './syntax.ts'
import { screenOf, type Values } from './values.ts'

const NAME = String.raw`--[\w\u0080-\uffff-]+`
const PIECE = new RegExp([
  // Space and quotes say nothing here, and neither does the space that an import has a gradient run in.
  String.raw`(?<nothing>[\s"']+|(?<=\()in srgb,|in srgb(?=,))`,
  String.raw`(?<last>;(?=[;\s]*[}"']))`,
  String.raw`rgb\(from var\((?<base>${NAME})\) r g b / (?<share>[\d.]+)%\)`,
  String.raw`var\(\s*(?<name>${NAME})\s*(?:\)|(?=,))`,
  String.raw`(?<colour>#[\da-f]{3,8}(?![\w-])|(?:rgba?|oklch)\([^()]*\))`,
  String.raw`(?<number>-?(?:\d*\.)?\d+)(?<unit>px|em|rem|%|ms|s|deg|)(?![\w.%-])`,
  String.raw`[\w\u0080-\uffff-]+|[^]`,
].join('|'), 'gi')
const piecesOf = (text: string) => [...text.matchAll(PIECE)].filter(piece => piece.groups?.nothing === undefined)
type Piece = ReturnType<typeof piecesOf>[number]

/** A colour of a style, where it takes no browser to read it. */
function colourOf(text: string): Colour | undefined {
  if (text.startsWith('#')) return fromHex(text)
  const [x, y, z, a = 1] = (text.match(/[\d.]+%?/g) ?? []).map(part => parseFloat(part) / (part.endsWith('%') ? 100 : 1))
  if (x === undefined || y === undefined || z === undefined) return undefined
  return /^rgb/i.test(text) ? fromRgb([x / 255, y / 255, z / 255], a) : { l: x, c: y, h: z, a }
}
/** Units that a foundation does not have, in one that it has. */
const IN: Readonly<Record<string, readonly [times: number, unit: string]>> = { rem: [16, 'px'], s: [1000, 'ms'] }

/** A piece as it is written, and in one way what can be written in several. */
function plain(piece: Piece): string {
  const { name, colour, number, unit = '' } = piece.groups ?? {}, is = colour === undefined ? undefined : colourOf(colour)
  if (name !== undefined) return `var(${name})`
  if (is) return toHex(is)
  if (number === undefined) return piece[0]
  const [times, as] = IN[unit.toLowerCase()] ?? [1, unit.toLowerCase()], amount = fine(Number(number) * times)
  return amount ? `${amount}${as}` : '0'
}
/** Each name reads as this too, since one that the page had before can have any other now. */
const SOME = 'var()'
const anyName = (piece: Piece): string => (piece.groups?.name === undefined ? plain(piece) : SOME)
/** A text by its pieces, with a space after each. */
const inLine = (pieces: readonly Piece[], read = plain): string => pieces.map(piece => `${read(piece)} `).join('')

interface Read extends Span { readonly reads: readonly string[]; /** A semicolon after which a rule or its attribute ends. It can be left out. */ readonly isLast: boolean }

/** The pieces of a page, each with all that it reads as. A value that changes with the screen or in the dark is any of those that it has. */
function readIn(source: string, values: Values): Read[] {
  const screen = screenOf(values), worth = new Map([...values].map(([name, { light, dark = light }]) => [cssName(name), [light, dark]]))
  const ends = (value: Value): Value[] => (value.kind === 'number' ? [{ ...value, wide: value.narrow }, { ...value, narrow: value.wide }] : [value])
  const whole = new Map([...worth].map(([name, both]) => [name, both.flatMap(ends).map(value => inLine(piecesOf(cssValue(value, screen))))]))
  const sheer = (base: string, a: number) => (worth.get(base) ?? []).flatMap(value => (value.kind === 'colour' ? [`${toHex({ ...value.colour, a })} `] : []))
  return piecesOf(source).map(piece => {
    const { base, share, name, last } = piece.groups ?? {}, more = name !== undefined ? [`${SOME} `, ...whole.get(name) ?? []] : base !== undefined ? sheer(base, Number(share) / 100) : []
    return { from: piece.index, to: piece.index + piece[0].length, reads: [`${plain(piece)} `, ...more], isLast: last !== undefined }
  })
}

/** Pieces that are held against each other. No page of 78 took more than 1.2 times what it has, and a million letters have 260,000. A text that is alike all through could take the square of that. */
const MOST = 2e6

/** The stretches that read as this. None where it takes too long to know all of them. */
function reading(wanted: string, has: readonly Read[]): Span[] {
  const found: Span[] = []
  let left = MOST
  for (const [start, { from }] of has.entries()) {
    let at = 0
    for (let i = start; i < has.length && at < wanted.length; i++) {
      if (!left--) return []
      const { to, reads, isLast } = has[i]!, read = reads.find(one => wanted.startsWith(one, at))
      if (read === undefined) { if (isLast && at) continue; break }
      at += read.length
      if (at === wanted.length) found.push({ from, to })
    }
  }
  return found
}

/**
 * The texts in a page that read as `old` does once their names are spelled out.
 * The names in `old` are those of the page, and any others where that leads
 * nowhere.
 */
export function spelled(source: string, old: string, values: Values): ReadonlySet<string> {
  const has = readIn(source, values), asked = piecesOf(old).filter(piece => piece.groups?.last === undefined), named = reading(inLine(asked), has)
  // Quotes say nothing here, but an edit that begins or ends with one has to name the one that is there.
  const opens = /^\s*["']/.test(old), closes = /["']\s*$/.test(old)
  const whole = ({ from, to }: Span) => source.slice(opens && /["']/.test(source.charAt(from - 1)) ? from - 1 : from, closes ? to + /^(?:[;\s]*["'])?/.exec(source.slice(to))![0].length : to)
  return new Set((named.length ? named : reading(inLine(asked, anyName), has)).map(whole))
}
