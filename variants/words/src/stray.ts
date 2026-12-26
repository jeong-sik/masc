// Values a sheet writes out although its foundation has a name for them, or
// has none yet. The nearest name is told, so that the author can use it.
import { distance, fromHex, fromRgb, toRgb, type Colour } from './colour.ts'
import type { Span } from './expression.ts'
import type { Written } from './eyes/styles.ts'
import type { Values } from './values.ts'

export interface Stray extends Written {
  /** The name whose value lies nearest, and how near: 0 is the same. */
  readonly nearest: { readonly name: string; readonly off: number } | undefined
}

const inPixels = (text: string): number | undefined => {
  // `em` depends on the element's own font size, so it cannot be turned into a fixed px count.
  const m = /^(\d*\.?\d+)(px|rem)$/.exec(text.trim())
  return m ? Number(m[1]) * (m[2] === 'px' ? 1 : 16) : undefined
}
const inMs = (text: string): number | undefined => {
  const m = /^(\d*\.?\d+)(ms|s)$/.exec(text.trim())
  return m ? Number(m[1]) * (m[2] === 'ms' ? 1 : 1000) : undefined
}

// The browser has turned every colour it could into rgb()/rgba(); the rest are hex or words.
const RGB = /^rgba?\(\s*(\d+(?:\.\d+)?)\s*(?:,\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)(?:\s*,\s*(\d*\.?\d+%?))?|\s+(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)(?:\s*\/\s*(\d*\.?\d+%?))?)\s*\)$/i
const ALPHA_STEP = 1 / 255 + 1e-4

const alphaOf = (text: string | undefined): number => {
  if (text === undefined) return 1
  const raw = text.endsWith('%') ? parseFloat(text) / 100 : Number(text)
  return Math.min(1, Math.max(0, raw))
}

export const colourOf = (text: string): Colour | undefined => {
  const trimmed = text.trim(), m = RGB.exec(trimmed)
  if (!m) return fromHex(trimmed)
  const r = Number(m[1]), g = Number(m[2] ?? m[5]), b = Number(m[3] ?? m[6]), a = alphaOf(m[4] ?? m[7])
  if (r > 255 || g > 255 || b > 255) return undefined
  return fromRgb([r / 255, g / 255, b / 255], a)
}

export function strays(written: readonly Written[], values: Values): Stray[] {
  const named = [...values].map(([name, { light, dark }]) => ({ name, light, dark }))
  return written.map(w => {
    const near = (offs: { name: string; off: number }[]) => offs.sort((a, b) => a.off - b.off)[0]
    if (w.sort === 'colour') {
      const colour = colourOf(w.value)
      if (!colour) return { ...w, nearest: undefined }
      // Colours with different transparency never match: a translucent shadow is not opaque ink.
      return {
        ...w,
        nearest: near(named.flatMap(n => [n.light, n.dark].flatMap(v =>
          (v?.kind === 'colour' && Math.abs(v.colour.a - colour.a) <= ALPHA_STEP
            ? [{ name: n.name, off: distance(toRgb(v.colour), toRgb(colour)) }]
            : [])))),
      }
    }
    const [unit, size] = w.sort === 'size' ? ['px', inPixels(w.value)] as const : w.sort === 'time' ? ['ms', inMs(w.value)] as const : ['', undefined] as const
    if (size === undefined) return { ...w, nearest: undefined }
    // A fluid range only matches when both ends equal the written value.
    const off = ({ narrow, wide }: Span) => Math.max(Math.abs(narrow - size), Math.abs(wide - size))
    return { ...w, nearest: near(named.flatMap(({ name, light }) => (light.kind === 'number' && light.unit === unit ? [{ name, off: off(light) }] : []))) }
  })
}
