// What can be shown of a foundation, read from its lines alone: which colours
// are painted and how much of each, which words stand on what, and what was
// said of each. What no line says is left out.
import type { Decided } from '../carry/decided.ts'
import { type Colour, contrast, distance, fromRgb, toHex, toRgb } from '../colour.ts'
import { cssName, schemeOf } from '../css.ts'
import type { Expression, Span } from '../expression.ts'
import type { Foundation, Keep } from '../foundation.ts'
import { screenOf } from '../values.ts'
import { isLarge, type Style, type Styles, stylesOf } from './styles.ts'

export type Side = 'light' | 'dark'
const SIDES: readonly Side[] = ['light', 'dark']

/** What was said of a name, or of a promise, which goes by its own text. */
export interface Reason { readonly of: string; readonly words: string }

/** A colour, on a light screen and on a dark one. */
export interface Paint {
  readonly name: string
  readonly light: Colour
  readonly dark: Colour
  /** It is another one in the dark. */
  readonly changes: boolean
  /** The part of a picture that it takes, from 0 to 1, where that is known: at most so much, or at least. */
  readonly share: number | undefined
  readonly isLeast: boolean
  /** Why it is so, and why it takes no more. */
  readonly reasons: readonly Reason[]
}

/** Words in one colour on another. */
export interface Pair {
  readonly ink: Paint
  readonly on: Paint
  /** The contrast that was promised or asked for, and why. */
  readonly least: number | undefined
  readonly reasons: readonly Reason[]
}

export interface Facts {
  readonly decided: Decided
  readonly screen: Span
  /** All colours, in the order written. */
  readonly paints: readonly Paint[]
  /** What the sheet stands on: the paper, or where no line decides that the ground of the strongest contrast that is promised. */
  readonly ground: Paint | undefined
  /** The colours that are painted on it. */
  readonly areas: readonly Paint[]
  /** Those that only words have. */
  readonly inks: readonly Paint[]
  readonly pairs: readonly Pair[]
  readonly styles: Styles
  /** Something is another colour in the dark. */
  readonly night: boolean
}

export const PAPER = 'paper', RULE = 'rule'
const ACCENT = 'accent'
/** Shared names that say by themselves what they stand on. */
const STANDS: Readonly<Record<string, string>> = { 'ink': PAPER, 'ink.soft': PAPER, 'accent.ink': ACCENT }
/** WCAG 2.2, 1.4.3: for words of any size, and for large ones. */
const READS = 4.5, READS_LARGE = 3
/** A colour that calls and has no promise takes little. */
const LITTLE = 0.03

export const reasonsFor = (of: string, words: string | undefined): Reason[] => (words === undefined ? [] : [{ of, words }])

function shareOf(name: string, keep: Keep | undefined): Pick<Paint, 'share' | 'isLeast'> {
  if (!keep) return { share: name === ACCENT ? LITTLE : undefined, isLeast: false }
  return Number.isFinite(keep.high) ? { share: keep.high / 100, isLeast: false } : { share: keep.low / 100, isLeast: true }
}

function paintsIn({ read: { definitions, promises }, values }: Decided): Paint[] {
  return definitions.flatMap(({ name, because }) => {
    const own = values.get(name), keep = promises.find(p => p.measure === 'area' && p.of[0] === name)
    if (own?.light.kind !== 'colour') return []
    const light = own.light.colour, dark = own.dark?.kind === 'colour' ? own.dark.colour : light
    return [{ name, light, dark, changes: toHex(dark) !== toHex(light), ...shareOf(name, keep), reasons: [...reasonsFor(name, because), ...(keep ? reasonsFor(keep.text, keep.because) : [])] }]
  })
}

const nameIn = (expression: Expression | undefined): string | undefined => (expression?.kind === 'name' ? expression.name : undefined)
const numberIn = (expression: Expression | undefined): number | undefined => (expression?.kind === 'value' && expression.value.kind === 'number' ? expression.value.narrow : undefined)

function pairsIn({ definitions, promises }: Foundation, paints: readonly Paint[]): Pair[] {
  const known = new Map(paints.map(p => [p.name, p])), found = new Map<string, Pair>()
  const add = (ink: string | undefined, on: string | undefined, least?: number, reasons: readonly Reason[] = []) => {
    const one = known.get(ink ?? ''), other = known.get(on ?? '')
    if (!one || !other || one === other) return
    const key = `${ink} ${on}`, before = found.get(key)
    found.set(key, { ink: one, on: other, least: least === undefined ? before?.least : Math.max(least, before?.least ?? 0), reasons: [...before?.reasons ?? [], ...reasons] })
  }
  for (const { measure, of: [ink, on], low, text, because } of promises) if (measure === 'contrast') add(ink, on, Number.isFinite(low) ? low : undefined, reasonsFor(text, because))
  for (const { name, value } of definitions) {
    if (value.kind !== 'call') continue
    if (value.name === 'over') add(name, nameIn(value.inputs[0]))
    if (value.name === 'clear') add(name, nameIn(value.inputs[1]), numberIn(value.inputs[2]))
  }
  for (const [ink, on] of Object.entries(STANDS)) add(ink, on)
  return [...found.values()]
}

export function factsOf(decided: Decided): Facts {
  const { read, values } = decided, paints = paintsIn(decided), pairs = pairsIn(read, paints), grounds = new Set(pairs.map(p => p.on))
  const ground = paints.find(p => p.name === PAPER) ?? pairs.toSorted((a, b) => (b.least ?? 0) - (a.least ?? 0)).find(p => p.least !== undefined)?.on
  const picked = new Set(read.definitions.filter(d => d.value.kind === 'call' && d.value.name === 'over').map(d => d.name))
  const isInk = (p: Paint) => p !== ground && p.share === undefined && !grounds.has(p) && (Object.hasOwn(STANDS, p.name) || picked.has(p.name) || pairs.some(x => x.ink === p && (x.least ?? 0) >= READS))
  return {
    decided, screen: screenOf(values), paints, ground, pairs, styles: stylesOf(decided), night: paints.some(p => p.changes),
    inks: paints.filter(isInk), areas: paints.filter(p => p !== ground && p.name !== RULE && !isInk(p)),
  }
}

/** The ground and what is painted on it. */
export const painted = ({ ground, areas }: Facts): Paint[] => [...(ground ? [ground] : []), ...areas]

/** What is said on a colour: of itself, or of one that words have there. Some are only named. */
export interface Said { readonly of: Paint; readonly reasons: readonly Reason[] }
/** The colour itself comes first. What only words have is told where they stand first of all: on the ground of the sheet, if they do. */
export function saidOn({ pairs, inks, ground }: Facts, on: Paint): Said[] {
  const homeOf = (ink: Paint) => (pairs.find(p => p.ink === ink && p.on === ground) ?? pairs.find(p => p.ink === ink))?.on
  const others = pairs.filter(p => p.on === on).map(({ ink, reasons }) => {
    const isHome = inks.includes(ink) && homeOf(ink) === on
    return { of: ink, reasons: [...(isHome ? ink.reasons : []), ...reasons], isHome }
  })
  return [{ of: on, reasons: on.reasons }, ...others.filter(s => s.isHome || s.reasons.length)]
}

/** All that is said of a colour that is too small for words, to be told on the ground beside it. */
export const saidOf = ({ pairs, ground }: Facts, of: Paint): Said => ({ of, reasons: [...of.reasons, ...pairs.flatMap(p => (p.ink === of && p.on === ground ? p.reasons : []))] })

/** Every reason, in the order written. */
export const allReasons = ({ decided: { read: { definitions, promises } } }: Facts): Reason[] =>
  [...definitions.flatMap(d => reasonsFor(d.name, d.because)), ...promises.flatMap(p => reasonsFor(p.text, p.because))]

// -- What is seen of a colour, and which words read on it. --

/** One that lets its ground through, as it looks there. */
function laid(colour: Colour, ground: Colour): Colour {
  if (colour.a >= 1) return colour
  const [r, g, b] = toRgb(colour), [x, y, z] = toRgb(ground), over = (top: number, under: number) => top * colour.a + under * (1 - colour.a)
  return fromRgb([over(r, x), over(g, y), over(b, z)])
}
const WHITE: Colour = { l: 1, c: 0, h: 0, a: 1 }, BLACK: Colour = { l: 0, c: 0, h: 0, a: 1 }
/** What Chromium puts behind a page that has no ground of its own. It is dark only where the page says that it can be. */
const BARE: Readonly<Record<Side, Colour>> = { light: WHITE, dark: { l: 0.18, c: 0, h: 0, a: 1 } }
function seenOn({ ground, decided: { values } }: Facts, on: Paint | undefined, side: Side): Colour {
  const under = ground?.[side] ?? BARE[schemeOf(values) === 'light dark' ? side : 'light']
  return on ? laid(on[side], under) : under
}

/** Nearer to its ground than this in OKLab, a colour reads as a hole in it. */
const APART = 0.04
export const standsOut = (facts: Facts, paint: Paint): boolean => SIDES.every(side => distance(toRgb(seenOn(facts, paint, side)), toRgb(seenOn(facts, undefined, side))) >= APART)

export const contrastOn = (facts: Facts, ink: Paint, on: Paint | undefined, side: Side): number => contrast(ink[side], seenOn(facts, on, side))
/** Whether words of this style can be read in one colour on another, by day and by night. */
export const reads = (facts: Facts, ink: Paint, on: Paint | undefined, style: Style): boolean => SIDES.every(side => contrastOn(facts, ink, on, side) >= (isLarge(style) ? READS_LARGE : READS))

/** The colour of the words on another one, as CSS: by a name of the foundation, or black or white where it has none that reads. */
export function inkOn(facts: Facts, on: Paint | undefined, side: Side): string {
  const under = seenOn(facts, on, side), solid = facts.paints.filter(p => p[side].a >= 1)
  const best = (some: readonly Paint[]) => some.map(p => ({ p, by: contrast(p[side], under) })).filter(({ by }) => by >= READS).toSorted((a, b) => b.by - a.by)[0]?.p
  const own = new Set(facts.pairs.filter(p => p.on === on).map(p => p.ink.name)).add('ink')
  const found = best(solid.filter(p => own.has(p.name))) ?? best(solid)
  return found ? `var(${cssName(found.name)})` : contrast(WHITE, under) > contrast(BLACK, under) ? 'white' : 'black'
}
