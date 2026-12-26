// Values a sheet writes out although its foundation has a name for them, or
// has none yet. The nearest name is told, so that the author can use it.
import { distance, fromHex, toRgb, type Colour } from './colour.ts'
import type { Span } from './expression.ts'
import type { Written } from './eyes/styles.ts'
import type { Values } from './values.ts'

export interface Stray extends Written {
  /** The name whose value lies nearest, and how near: 0 is the same. */
  readonly nearest: { readonly name: string; readonly off: number } | undefined
}

const PLAIN = /^-?\d*\.?\d+(px|ms|s|em)?$/
const inPixels = (text: string): number | undefined => {
  const m = /^(\d*\.?\d+)(px|rem|em)$/.exec(text.trim())
  return m ? Number(m[1]) * (m[2] === 'px' ? 1 : 16) : undefined
}
const inMs = (text: string) => (PLAIN.test(text) ? parseFloat(text) * (text.endsWith('ms') ? 1 : 1000) : undefined)

// The browser has turned every colour it could into rgb(); the rest are words.
const RGB = /^rgba?\(\s*(\d+)[, ]+(\d+)[, ]+(\d+)/
export const colourOf = (text: string): Colour | undefined => {
  const m = RGB.exec(text)
  const hex = m ? `#${[m[1], m[2], m[3]].map(v => Number(v).toString(16).padStart(2, '0')).join('')}` : text
  return fromHex(hex)
}

export function strays(written: readonly Written[], values: Values): Stray[] {
  const named = [...values].map(([name, { light, dark }]) => ({ name, light, dark }))
  return written.map(w => {
    const near = (offs: { name: string; off: number }[]) => offs.sort((a, b) => a.off - b.off)[0]
    if (w.sort === 'colour') {
      const colour = colourOf(w.value)
      if (!colour) return { ...w, nearest: undefined }
      return { ...w, nearest: near(named.flatMap(n => [n.light, n.dark].flatMap(v => (v?.kind === 'colour' ? [{ name: n.name, off: distance(toRgb(v.colour), toRgb(colour)) }] : [])))) }
    }
    const [unit, size] = w.sort === 'size' ? ['px', inPixels(w.value)] as const : w.sort === 'time' ? ['ms', inMs(w.value)] as const : ['', undefined] as const
    if (size === undefined) return { ...w, nearest: undefined }
    const off = ({ narrow, wide }: Span) => Math.min(Math.abs(narrow - size), Math.abs(wide - size))
    return { ...w, nearest: near(named.flatMap(({ name, light }) => (light.kind === 'number' && light.unit === unit ? [{ name, off: off(light) }] : []))) }
  })
}
