// What can be shown of a foundation, read from its lines alone: which colours
// are painted and how much of each, which words stand on what, which sizes go
// with which letters. What no line says is left out.
import { type Colour, contrast, fromRgb, toHex, toRgb } from '../src/colour.ts'
import { plain } from '../src/css.ts'
import type { Expression, Span, Value } from '../src/expression.ts'
import type { Definition, Foundation, Keep } from '../src/foundation.ts'
import { screenOf, type Values } from '../src/values.ts'

export type Side = 'light' | 'dark'

/** A colour, on a light screen and on a dark one. */
export interface Paint {
  readonly name: string
  readonly because: string | undefined
  readonly light: Colour
  readonly dark: Colour
  /** The dark has a value of its own. */
  readonly changes: boolean
  /** How much of a picture its promise speaks of, from 0 to 1. */
  readonly share: number | undefined
}

/** Words in one colour on another. */
export interface Pair {
  readonly ink: string
  readonly ground: string
  /** The contrast that was promised or asked for. */
  readonly least: number | undefined
}

/** A size of words, with what else is decided about words of that name. */
export interface Style {
  readonly name: string
  readonly span: Span
  readonly because: string | undefined
  readonly face: string | undefined
  readonly weight: string | undefined
  readonly lead: string | undefined
  readonly track: string | undefined
  /** As a number, where one is decided. */
  readonly heavy: number | undefined
}

export interface Facts {
  readonly foundation: Foundation
  readonly values: Values
  readonly screen: Span
  /** All colours, in the order written. */
  readonly paints: readonly Paint[]
  readonly paper: Paint | undefined
  /** The colours that are painted on the paper, without those that only words and lines have. */
  readonly areas: readonly Paint[]
  readonly pairs: readonly Pair[]
  /** The largest first. */
  readonly styles: readonly Style[]
  readonly night: boolean
}

/** Shared names that say by themselves what they stand on. */
const STANDS: Readonly<Record<string, string>> = { 'ink': 'paper', 'ink.soft': 'paper', 'accent.ink': 'accent' }
const RULE = 'rule', ACCENT = 'accent', PAPER = 'paper'
/** WCAG 2.2, 1.4.3: for words of any size, and for large ones. */
export const READS = 4.5, READS_LARGE = 3
/** A colour that calls and has no promise takes little. */
const LITTLE = 0.03

const nameOf = (expression: Expression | undefined): string | undefined => (expression?.kind === 'name' ? expression.name : undefined)
const numberOf = (expression: Expression | undefined): number | undefined =>
  expression?.kind === 'value' && expression.value.kind === 'number' ? expression.value.narrow : undefined

function pairsIn({ definitions, promises }: Foundation): Pair[] {
  const known = new Set(definitions.map(d => d.name)), found = new Map<string, Pair>()
  const add = (ink: string | undefined, ground: string | undefined, least?: number) => {
    if (ink === undefined || ground === undefined || ink === ground || !known.has(ink) || !known.has(ground)) return
    const key = `${ink} ${ground}`, before = found.get(key)?.least
    found.set(key, { ink, ground, least: least === undefined ? before : Math.max(least, before ?? 0) })
  }
  for (const { measure, of, low } of promises) if (measure === 'contrast') add(of[0], of[1], Number.isFinite(low) ? low : undefined)
  for (const { name, value } of definitions) {
    if (value.kind !== 'call') continue
    if (value.name === 'over') add(name, nameOf(value.inputs[0]))
    if (value.name === 'clear') add(name, nameOf(value.inputs[1]), numberOf(value.inputs[2]))
  }
  for (const [ink, ground] of Object.entries(STANDS)) add(ink, ground)
  return [...found.values()]
}

/** What a promise about an area speaks of: the most, the least, or the middle of both. */
function shareOf(promises: readonly Keep[], name: string): number | undefined {
  const keep = promises.find(p => p.measure === 'area' && p.of[0] === name)
  if (!keep) return name === ACCENT ? LITTLE : undefined
  const { low, high } = keep
  return (Number.isFinite(low) && Number.isFinite(high) ? (low + high) / 2 : Number.isFinite(high) ? high : low) / 100
}

function stylesIn(definitions: readonly Definition[], values: Values): Style[] {
  const written = new Map(definitions.map(d => [d.name, d]))
  const sized = definitions.filter(d => d.facet === 'scale').flatMap(d => { const v = values.get(d.name)?.light; return v?.kind === 'number' && v.unit === 'px' && v.narrow > 0 ? [{ d, span: v }] : [] })
    .sort((a, b) => b.span.wide - a.span.wide)
  return sized.map(({ d, span }, i): Style => {
    const own = d.name.replace(/\.size$/, ''), stem = i === 0 && !written.has('title.size') && !written.has(`${own}.face`) ? 'title' : own
    const part = (kind: string) => (written.has(`${stem}.${kind}`) ? `${stem}.${kind}` : written.has(`${own}.${kind}`) ? `${own}.${kind}` : undefined)
    const weight = part('weight')
    // Whoever takes the weight of other words takes their letters too.
    const lender = nameOf(weight === undefined ? undefined : written.get(weight)?.value)?.replace(/\.weight$/, '.face')
    const heavy = weight === undefined ? undefined : values.get(weight)?.light
    return {
      name: d.name, span, because: d.because, weight, lead: part('lead'), track: part('track'),
      face: part('face') ?? (lender !== undefined && written.has(lender) ? lender : undefined),
      heavy: heavy?.kind === 'number' ? heavy.narrow : undefined,
    }
  })
}

export function factsOf(foundation: Foundation, values: Values): Facts {
  const { definitions, promises } = foundation, pairs = pairsIn(foundation)
  const paints = definitions.flatMap(({ name, because }): Paint[] => {
    const { light, dark } = values.get(name) ?? {}
    return light?.kind === 'colour' ? [{ name, because, light: light.colour, dark: dark?.kind === 'colour' ? dark.colour : light.colour, changes: dark?.kind === 'colour', share: shareOf(promises, name) }] : []
  })
  const grounds = new Set(pairs.map(p => p.ground))
  const picked = new Set(definitions.filter(d => d.value.kind === 'call' && d.value.name === 'over').map(d => d.name))
  const isInk = ({ name, share }: Paint) => share === undefined && !grounds.has(name) &&
    (name in STANDS || picked.has(name) || pairs.some(p => p.ink === name && (p.least ?? 0) >= READS))
  return {
    foundation, values, screen: screenOf(values), paints, pairs, paper: paints.find(p => p.name === PAPER),
    areas: paints.filter(p => p.name !== PAPER && p.name !== RULE && !isInk(p)),
    styles: stylesIn(definitions, values), night: paints.some(p => p.changes),
  }
}

// -- What is seen of a colour, and which words read on it. --

/** One that lets its ground through, as it looks there. */
export function laid(colour: Colour, ground: Colour): Colour {
  if (colour.a >= 1) return colour
  const top = toRgb(colour), under = toRgb(ground), one = (i: 0 | 1 | 2) => top[i] * colour.a + under[i] * (1 - colour.a)
  return fromRgb([one(0), one(1), one(2)])
}
const WHITE: Colour = { l: 1, c: 0, h: 0, a: 1 }, BLACK: Colour = { l: 0, c: 0, h: 0, a: 1 }
export const paperOn = ({ paper }: Facts, side: Side): Colour => paper?.[side] ?? WHITE

/** Words on a ground: the name of their colour, or black or white where the foundation has none that reads. */
export interface Ink { readonly name: string | undefined; readonly css: string; readonly contrast: number }

export function inkOn(facts: Facts, ground: Paint, side: Side): Ink {
  const under = laid(ground[side], paperOn(facts, side)), at = (p: Paint) => contrast(p[side], under)
  const best = (some: readonly Paint[]) => some.map(p => ({ p, reads: at(p) })).sort((a, b) => b.reads - a.reads)[0]
  const own = new Set([...facts.pairs.filter(p => p.ground === ground.name).map(p => p.ink), 'ink'])
  const solid = facts.paints.filter(p => p[side].a >= 1), first = best(solid.filter(p => own.has(p.name)))
  const found = first && first.reads >= READS ? first : best(solid)
  if (found && found.reads >= READS) return { name: found.p.name, css: `var(--${found.p.name.replaceAll('.', '-')})`, contrast: found.reads }
  const white = contrast(WHITE, under), black = contrast(BLACK, under)
  return { name: undefined, css: white > black ? 'white' : 'black', contrast: Math.max(white, black) }
}

// -- As a person reads it. --

const percent = (n: number) => `${plain(Math.round(n * 1000) / 10)}%`
export const sayColour = ({ a, ...colour }: Colour): string => `${toHex({ ...colour, a: 1 })}${a < 1 ? ` ${percent(a)}` : ''}`
const HUNDREDTHS = 100
const short = (n: number) => plain(Math.round(n * HUNDREDTHS) / HUNDREDTHS)
export const saySpan = ({ narrow, wide, unit }: Span): string => (narrow === wide ? `${short(narrow)}${unit}` : `${short(narrow)}..${short(wide)}${unit}`)
export function say(value: Value): string {
  switch (value.kind) {
    case 'number': return saySpan(value)
    case 'colour': return sayColour(value.colour)
    case 'face': return value.families.join(', ')
    case 'curve': return `curve(${value.points.map(short).join(', ')})`
    case 'shadow': return `shadow(${[value.x, value.y, value.blur].map(saySpan).join(', ')}, ${sayColour(value.colour)})`
  }
}
/** Cut, so that a contrast that falls short never reads as one that does not. */
export const sayContrast = (n: number): string => (Math.floor(n * 10) / 10).toFixed(1)
