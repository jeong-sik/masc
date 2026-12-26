// Values a sheet writes out although its foundation has a name for them, or
// has none yet. The nearest name is told, so that the author can use it.
import { distance, fromHex, fromRgb, toRgb, type Colour } from './colour.ts'
import type { Span } from './expression.ts'
import type { Written } from './eyes/styles.ts'
import type { Values } from './values.ts'

export interface Stray extends Written {
  /** The name whose value lies nearest, and whether it would look the same in its place. */
  readonly nearest: { readonly name: string; readonly same: boolean } | undefined
}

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
const SAME_COLOUR = 0.02, SAME_NUMBER = 0.01

export function strays(written: readonly Written[], values: Values): Stray[] {
  const named = [...values].map(([name, { light, dark }]) => ({ name, light, dark }))
  const nearest = (offs: readonly { readonly name: string; readonly off: number }[], alike: number) => {
    const [first] = offs.toSorted((a, b) => a.off - b.off)
    return first && { name: first.name, same: first.off < alike }
  }
  // A name that grows with the screen is as far away as its farther end.
  const far = ({ narrow, wide }: Span, size: number) => Math.max(Math.abs(narrow - size), Math.abs(wide - size))
  const sized = (size: number | undefined, unit: 'px' | 'ms') =>
    (size === undefined ? undefined : nearest(named.flatMap(({ name, light }) => (light.kind === 'number' && light.unit === unit ? [{ name, off: far(light, size) }] : [])), SAME_NUMBER))
  // One that lets its ground through is another colour than one that does not.
  const coloured = (colour: Colour | undefined) =>
    (colour && nearest(named.flatMap(n => [n.light, n.dark].flatMap(v => (v?.kind === 'colour' && Math.abs(v.colour.a - colour.a) < SAME_NUMBER ? [{ name: n.name, off: distance(toRgb(v.colour), toRgb(colour)) }] : []))), SAME_COLOUR))
  return written.map(w => ({ ...w, nearest: w.sort === 'colour' ? coloured(colourOf(w.value)) : w.sort === 'size' ? sized(w.pixels, 'px') : w.sort === 'time' ? sized(inMs(w.value), 'ms') : undefined }))
}
