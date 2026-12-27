// What a text of CSS without names comes to as a value that a foundation can
// hold, and how a foundation writes it.
import { type Colour, cut, fromHex, fromRgb, toHex } from '../colour.ts'
import { plain } from '../css.ts'
import { Refusal, refuse, type Span, type Unit, type Value } from '../expression.ts'
import { deep, parted, type Term, termsOf } from '../syntax.ts'
import { type Come, type Comes, withParts } from './ask.ts'
import type { Sort } from './decides.ts'

// Why a foundation cannot hold some values, told of all of them at once.
const MEASURED = 'a foundation measures in px, em, %, ms and deg, and they follow something else, such as the letters or the height of the screen'
const TOGETHER = 'they mix lengths that follow different things, such as % and px'
const SEVERAL = 'each holds several values in one'
const FALLS = 'a shadow of a foundation is a single one, has a colour, falls outside its box and is not spread'
const CURVED = 'a curve of a foundation is made of four numbers'

/** What a piece of work comes to, or why a foundation cannot hold it. */
export function tried<T>(work: () => T): { readonly is: T; readonly why?: never } | { readonly is?: never; readonly why: string } {
  try { return { is: work() } } catch (problem) { if (problem instanceof Refusal) return { why: problem.message }; throw problem }
}
const number = (value: number, unit: Unit): Span => ({ kind: 'number', unit, narrow: value, wide: value })

// -- Colours. --

const OKLAB = /^oklab\((\S+) (\S+) (\S+?)(?: \/ (\S+))?\)$/, TURN = 360, GREY = 1e-4
/** A colour as Chromium writes it. A part that a colour does not have is 0. */
function colourOf(text: string | undefined): Colour | undefined {
  const m = OKLAB.exec(text ?? '')
  if (!m) return undefined
  const part = (at: number, otherwise: number) => { const is = m[at]; return is === undefined ? otherwise : is === 'none' ? 0 : Number(is) }
  const l = part(1, 0), x = part(2, 0), y = part(3, 0), a = part(4, 1), c = Math.hypot(x, y)
  return { l, c: c < GREY ? 0 : c, h: c < GREY ? 0 : ((Math.atan2(y, x) * 180) / Math.PI + TURN) % TURN, a }
}

/** Whether a colour is written as one of the old ones, which a browser keeps in 8 bits. */
export const isOld = (text: string): boolean => !/^(?:oklch|oklab|lch|lab|color|color-mix|light-dark)\(|^\w+\(\s*from\b/i.test(text)

const BITS = 255, OLD = /^rgba?\((\d+), (\d+), (\d+)(?:, ([\d.]+))?\)$/
/** The colour that a text comes to, as a screen shows it. */
function paintOf(come: Come): Colour | undefined {
  const read = colourOf(come.colour), colour = read && cut(read)
  if (!colour) return undefined
  // Through OKLab and back an old one can end a step beside its own 8 bits.
  const [old, red, green, blue, a = '1'] = OLD.exec(come.kept ?? '') ?? []
  if (old) return fromRgb([Number(red) / BITS, Number(green) / BITS, Number(blue) / BITS], Number(a))
  return colour === read ? colour : { ...(fromHex(toHex(solid(colour))) ?? colour), a: colour.a }
}
/** Whether a text has a colour in it that looks another way on a screen of sRGB. */
export const isVivid = (text: string, comes: Comes): boolean => withParts(text).some(part => { const colour = colourOf(comes(part).colour); return colour !== undefined && apart(colour, cut(colour)) >= ALIKE })

/** How far apart two colours are in OKLab, without what they let through. */
function apart(one: Colour, other: Colour): number {
  const turn = ((one.h - other.h) * Math.PI) / 180
  return Math.sqrt((one.l - other.l) ** 2 + Math.max(0, one.c ** 2 + other.c ** 2 - 2 * one.c * other.c * Math.cos(turn)))
}
/** Less than a step of 8 bits is wide, and more than the digits of a browser leave out. */
const EXACT = 2e-4, ALIKE = 1e-3
export const solid = (colour: Colour): Colour => ({ ...colour, a: 1 })
/** As a person writes a share. */
export const share = (part: number): string => `${Number((part * 100).toFixed(2))}%`

function paintText(colour: Colour): string {
  const hex = toHex(solid(colour)), exact = fromHex(hex)
  const text = exact && apart(exact, colour) < EXACT ? hex : `oklch(${plain(colour.l)} ${plain(colour.c)} ${plain(colour.h)})`
  return colour.a < 1 ? `alpha(${text}, ${share(colour.a)})` : text
}

// -- Numbers. --

export const OWN: readonly Unit[] = ['', 'px', 'em', '%', 'ms', 'deg']
/** What a browser calculates. Any other function gives no number. */
const SUMS = new Set(['calc', 'min', 'max', 'clamp', 'round', 'mod', 'rem', 'abs', 'sign', 'pow', 'sqrt', 'hypot', 'env'])
/** Units that hang on nothing but the width of the screen and the text of the page itself. */
const OF_THE_PAGE = new Set(['', 'px', 'rem', 'pt', 'pc', 'in', 'cm', 'mm', 'q', 'vw', 'svw', 'lvw', 'dvw', 'vi', 'svi', 'lvi', 'dvi'])

function numberOf([term, more]: readonly Term[], { number: n, length, share: part, time }: Come): Span | undefined {
  if (!term || (term.kind !== 'number' && !(term.kind === 'call' && SUMS.has(term.name)))) return undefined
  if (more) return refuse(SEVERAL)
  const unit = term.kind === 'number' ? OWN.find(u => u === term.unit) : undefined
  if (term.kind === 'number' && unit !== undefined) return number(term.value, unit)
  if (time) return number(parseFloat(time) * 1000, 'ms')
  if (n) return number(parseFloat(n), '')
  if (part) return number(parseFloat(part), '%')
  const units = new Set([...deep([term])].flatMap(t => (t.kind === 'number' ? [t.unit] : [])))
  if (length && [...units].every(one => OF_THE_PAGE.has(one))) return number(parseFloat(length), 'px')
  if (length || term.kind === 'number') return refuse(MEASURED)
  // Of a function that says nothing to a browser either, nothing is known.
  return units.has('%') ? refuse(TOGETHER) : undefined
}
const WEIGHTS: Readonly<Record<string, number>> = { normal: 400, bold: 700 }

// -- Faces, curves and shadows. --

export const GENERIC: ReadonlySet<string> = new Set(['serif', 'sans-serif', 'monospace', 'cursive', 'fantasy', 'system-ui', 'ui-serif', 'ui-sans-serif', 'ui-monospace', 'ui-rounded', 'math', 'emoji', 'fangsong'])
/** Words that take a value from elsewhere. */
const TAKEN_ON = /^(?:inherit|initial|unset|revert|revert-layer)$/i

/** Families from the first choice to the last. */
function faceOf(terms: readonly Term[]): Value | undefined {
  const families = parted(terms, ',').map(part => {
    const [first, more] = part
    if (first?.kind === 'string' && !more) return first.text.slice(1, -1)
    const words = part.flatMap(t => (t.kind === 'word' ? [t.text] : []))
    return words.length && words.length === part.length ? words.join(' ') : ''
  })
  // A browser draws every font by its own measures.
  return families.some(f => !f || TAKEN_ON.test(f)) ? undefined : { kind: 'face', families, own: true }
}
/** Any words could be the names of families. These surely are. */
const areFamilies = (terms: readonly Term[]) => terms.some(t => t.kind === 'string' || (t.kind === 'word' && GENERIC.has(t.text.toLowerCase())))

type Points = readonly [number, number, number, number]
/** The curves that CSS Easing 1 has names for. */
const CURVES: Readonly<Record<string, Points>> = { linear: [0, 0, 1, 1], ease: [0.25, 0.1, 0.25, 1], 'ease-in': [0.42, 0, 1, 1], 'ease-out': [0, 0, 0.58, 1], 'ease-in-out': [0.42, 0, 0.58, 1] }

function curveOf([term, more]: readonly Term[]): Value | undefined {
  if (!term || more) return undefined
  const named = term.kind === 'word' ? CURVES[term.text.toLowerCase()] : undefined
  if (named) return { kind: 'curve', points: named }
  if (term.kind !== 'call' || !['cubic-bezier', 'steps', 'linear'].includes(term.name)) return undefined
  const [a, b, c, d, ...others] = parted(term.inside, ',').map(([n]) => (n?.kind === 'number' ? n.value : undefined))
  return a === undefined || b === undefined || c === undefined || d === undefined || others.length ? refuse(CURVED) : { kind: 'curve', points: [a, b, c, d] }
}

function shadowOf(terms: readonly Term[], text: string, comes: Comes): Value | undefined {
  // One word is none, or takes a shadow from elsewhere.
  if (terms.length === 1 && terms[0]?.kind === 'word') return undefined
  const lengths: Span[] = [], colours: Colour[] = []
  for (const term of terms) {
    const own = text.slice(term.from, term.to), come = comes(own), colour = paintOf(come), length = come.length === undefined ? undefined : numberOf([term], come)
    if (colour) colours.push(colour)
    else if (length) lengths.push(length.wide === 0 ? number(0, 'px') : length.unit === 'px' ? length : refuse(MEASURED))
    else return refuse(FALLS)
  }
  const [x, y, blur = number(0, 'px'), spread] = lengths, [colour, other] = colours
  return !x || !y || !colour || other || (spread && spread.wide !== 0) ? refuse(FALLS) : { kind: 'shadow', x, y, blur, colour }
}

// -- Any of them. --

const KIND: Readonly<Record<Sort, Value['kind']>> = {
  colour: 'colour', face: 'face', shadow: 'shadow', curve: 'curve', size: 'number', ratio: 'number', weight: 'number', lead: 'number', track: 'number', space: 'number', measure: 'number', radius: 'number', line: 'number', angle: 'number', time: 'number',
}
/** The units of each sort of number. A nought has every unit. */
const IN: Readonly<Partial<Record<Sort, readonly Unit[]>>> = {
  size: ['px', 'em'], ratio: [''], weight: [''], lead: ['', 'px', 'em', '%'], track: ['px', 'em'], space: ['px', 'em', '%'], measure: ['px', 'em', '%'], radius: ['px', 'em', '%'], line: ['px', 'em'], angle: ['deg'], time: ['ms'],
}

/**
 * The value of a text as one of this sort. Undefined where it is none, or says
 * nothing of its own, such as auto. One of the sort that a foundation cannot
 * hold is refused.
 */
export function valueOf(sort: Sort, text: string, comes: Comes): Value | undefined {
  const terms = termsOf(text), [first] = terms
  if (!first) return undefined
  switch (KIND[sort]) {
    case 'colour': { const colour = terms.length === 1 ? paintOf(comes(text)) : undefined; return colour && { kind: 'colour', colour } }
    case 'face': return faceOf(terms)
    case 'curve': return curveOf(terms)
    case 'shadow': return shadowOf(terms, text, comes)
    case 'number': {
      const weight = sort === 'weight' && first.kind === 'word' ? WEIGHTS[first.text.toLowerCase()] : undefined
      const value = weight === undefined ? numberOf(terms, comes(text)) : number(weight, '')
      return value && (value.wide === 0 || IN[sort]?.includes(value.unit)) ? value : undefined
    }
  }
}

/** The sorts that a value can be of by its look alone, where nothing says what it is for. */
export function sortsOf(text: string, comes: Comes): Sort[] {
  const terms = termsOf(text), [first] = terms, { colour, time } = comes(text), parts = terms.map(t => comes(text.slice(t.from, t.to)))
  if (colour) return ['colour']
  if (time) return ['time']
  if (first?.kind === 'number' && first.unit === 'deg') return ['angle']
  if (areFamilies(terms)) return ['face']
  return parts.some(c => c.colour) && parts.filter(c => c.length).length > 1 ? ['shadow'] : ['curve', 'space']
}

/** In ms, as long as a fast screen shows one picture. Whoever switches movement off writes a time such as 0.01ms, so that its end is still told. */
const PICTURE = 1000 / 120
/** Whether somebody decided a value that is written out. Nothing, what nobody can see, a share of what is around it and a nudge back are no decisions. */
export function isDecision(sort: Sort, value: Value): boolean {
  if (value.kind === 'colour') return value.colour.a > 0
  if (value.kind !== 'number') return true
  const { unit, wide } = value
  return unit !== '%' && !(sort === 'size' && unit === 'em') && (sort === 'track' ? wide !== 0 : wide > (sort === 'time' ? PICTURE : 0))
}

const CLOSE = 0.005
/** Whether two values look the same. */
export function same(a: Value, b: Value): boolean {
  switch (a.kind) {
    case 'number': return b.kind === 'number' && (a.unit === b.unit || (a.narrow === 0 && a.wide === 0 && b.narrow === 0)) && Math.abs(a.narrow - b.narrow) < CLOSE && Math.abs(a.wide - b.wide) < CLOSE
    case 'colour': return b.kind === 'colour' && apart(a.colour, b.colour) < ALIKE && Math.abs(a.colour.a - b.colour.a) < ALIKE
    case 'face': return b.kind === 'face' && a.families.join().toLowerCase() === b.families.join().toLowerCase()
    case 'curve': return b.kind === 'curve' && a.points.every((p, i) => p === b.points[i])
    case 'shadow': return b.kind === 'shadow' && same(a.x, b.x) && same(a.y, b.y) && same(a.blur, b.blur) && same({ kind: 'colour', colour: a.colour }, { kind: 'colour', colour: b.colour })
  }
}
/** One value that is the first on the narrowest screen and the second on the widest. Only a length in px can change so. */
export function joined(narrow: Value, wide: Value): Value | undefined {
  if (same(narrow, wide)) return wide
  return narrow.kind === 'number' && wide.kind === 'number' && narrow.unit === 'px' && wide.unit === 'px' ? { ...wide, narrow: narrow.narrow } : undefined
}

/** A shadow whose colour is written so. */
export const cast = ({ x, y, blur }: Extract<Value, { readonly kind: 'shadow' }>, colour: string): string => `shadow(${[x, y, blur].map(textOf).join(', ')}, ${colour})`

/** A value as a foundation writes it. */
export function textOf(value: Value): string {
  switch (value.kind) {
    case 'number': { const one = (n: number) => `${plain(n)}${value.unit}`; return value.narrow === value.wide ? one(value.wide) : `${one(value.narrow)}..${one(value.wide)}` }
    case 'colour': return paintText(value.colour)
    // The first one stands in quotes, or it would be read as a name.
    case 'face': { const list = value.families.map((f, i) => (i && GENERIC.has(f.toLowerCase()) ? f.toLowerCase() : `"${f}"`)).join(', '); return value.own ? `own(${list})` : list }
    case 'curve': return `curve(${value.points.map(plain).join(', ')})`
    case 'shadow': return cast(value, paintText(value.colour))
  }
}
