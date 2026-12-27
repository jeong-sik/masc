// Values a sheet writes out although its foundation has a name for them, or
// has none yet. The nearest name is told, so that the author can use it, and
// none where every name stands for another colour.
import { type Colour, distance, fromHex, fromRgb, toHex, toRgb } from './colour.ts'
import { cssColour, cssName } from './css.ts'
import type { Span, Value } from './expression.ts'
import type { Written } from './eyes/styles.ts'
import type { Values } from './values.ts'

/** What has the nearest value, and whether it would look the same in its place. */
export interface Nearest {
  /** More than one where they have the same value. Only the author knows which of them is meant. */
  readonly names: readonly [string, ...string[]]
  /** How much of its colour, from 0 to 1, where the value lets its ground through and the name does not. */
  readonly share?: number
  readonly same: boolean
}
/** `12% of ink`, or the name alone. */
export const partOf = (name: string, share: number | undefined): string => (share === undefined ? name : `${Math.round(share * 100)}% of ${name}`)
export interface Stray extends Written { readonly nearest: Nearest | undefined }

const inMs = (text: string): number | undefined => (/^\d*\.?\d+m?s$/.test(text) ? parseFloat(text) * (text.endsWith('ms') ? 1 : 1000) : undefined)

// The browser has turned every colour it could into rgb(); the rest are words.
const RGB = /^rgba?\(\s*(\d+)[, ]+(\d+)[, ]+(\d+)\s*(?:[,/]\s*(\d*\.?\d+)(%?)\s*)?\)$/
function colourOf(text: string): Colour | undefined {
  const m = RGB.exec(text)
  if (!m) return fromHex(text)
  const [, r, g, b, alpha = '1', percent] = m
  return fromRgb([Number(r) / 255, Number(g) / 255, Number(b) / 255], Number(alpha) / (percent ? 100 : 1))
}

// Distances below which two values look the same: in OKLab, in px, and in ms.
export const SAME_COLOUR = 0.02
const SAME_NUMBER = 0.01
// A paper with a tint of its own lies up to here from the white that is written out in its place. On 64 pages
// that models drew, 346 written colours looked like no name of their page. 176 of them had one nearer than
// this, and by eye few of the others were meant to be the name that was the nearest.
const NEAR_COLOUR = 0.07

export interface Named { readonly name: string; readonly colour: Colour }
interface Off { readonly name: string; readonly off: number; readonly value: string }
/** The nearest, and all others with its value. */
function first(some: readonly Off[]): Pick<Nearest, 'names'> & { readonly off: number } | undefined {
  const [one, ...others] = some.toSorted((a, b) => a.off - b.off)
  return one && { names: [one.name, ...new Set(others.filter(o => o.value === one.value && o.name !== one.name).map(o => o.name))], off: one.off }
}
/** One that lets its ground through is another colour than one that does not, but it can be a share of it. */
export function nearestColour(wanted: Colour, named: readonly Named[], alike: number): Nearest | undefined {
  const rgb = toRgb(wanted), among = (some: readonly Named[]) => first(some.map(({ name, colour }) => ({ name, off: distance(toRgb(colour), rgb), value: toHex(colour) })))
  const whole = among(named.filter(n => Math.abs(n.colour.a - wanted.a) < SAME_NUMBER)), solid = among(named.filter(n => n.colour.a > 1 - SAME_NUMBER))
  // A name for the colour itself comes before a share of another.
  if (whole && (whole.off < alike || !solid || whole.off <= solid.off)) return { names: whole.names, same: whole.off < alike }
  return solid && { names: solid.names, share: wanted.a, same: solid.off < alike }
}

const colourIn = (value: Value | undefined): Colour[] => (value?.kind === 'colour' || value?.kind === 'shadow' ? [value.colour] : [])
/** Names that are given one of their own values, as a part of a page needs that is shown by night in daylight. No name can stand in its place. */
const givenAgain = (values: Values) => new Set([...values].flatMap(([name, { light, dark }]) => [light, dark].flatMap(colourIn).map(colour => `${cssName(name)} ${cssColour(colour)}`)))

/** None where nothing has a name. */
export function strays(written: readonly Written[], values: Values): Stray[] {
  if (!values.size) return []
  const named = [...values].map(([name, settled]) => ({ name, ...settled })), again = givenAgain(values)
  // A space can be as wide as letters are high, and is no name for them.
  const sizes = named.filter(n => n.facet === 'scale')
  // A name that grows with the screen is as far away as its farther end.
  const far = ({ narrow, wide }: Span, size: number) => Math.max(Math.abs(narrow - size), Math.abs(wide - size))
  const sized = (size: number | undefined, unit: 'px' | 'ms', among: typeof named): Nearest | undefined => {
    if (size === undefined) return undefined
    const one = first(among.flatMap(({ name, light }) => (light.kind === 'number' && light.unit === unit ? [{ name, off: far(light, size), value: `${light.narrow} ${light.wide}` }] : [])))
    return one && { names: one.names, same: one.off < SAME_NUMBER }
  }
  const colours = named.flatMap(({ name, light, dark }) => [light, dark].flatMap(v => (v?.kind === 'colour' ? [{ name, colour: v.colour }] : [])))
  const near = (colour: Colour) => { const rgb = toRgb(colour); return colours.filter(c => distance(toRgb(c.colour), rgb) < NEAR_COLOUR) }
  const coloured = (colour: Colour | undefined) => colour && nearestColour(colour, near(colour), SAME_COLOUR)
  return written.filter(w => !again.has(`${w.property} ${w.value}`)).map(w => ({ ...w, nearest: w.sort === 'colour' ? coloured(colourOf(w.value)) : w.sort === 'size' ? sized(w.pixels, 'px', sizes) : w.sort === 'time' ? sized(inMs(w.value), 'ms', named) : undefined }))
}
