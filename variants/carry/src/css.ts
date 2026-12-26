// The foundation as CSS custom properties. `title.size` is var(--title-size).
import { type Colour, toHex } from './colour.ts'
import type { Span, Value } from './expression.ts'
import { dashed, type Foundation } from './foundation.ts'
import { screenOf, type Settled, type Values } from './values.ts'

const DIGITS = 4
/** A number without the noise of arithmetic. */
export const plain = (n: number): string => String(Number(n.toFixed(DIGITS)))

export const cssName = (name: string): string => `--${dashed(name)}`

export function cssColour({ l, c, h, a }: Colour): string {
  const body = `${plain(l)} ${plain(c)} ${plain(h)}`
  return `oklch(${body}${a < 1 ? ` / ${plain(a)}` : ''})`
}

/** Grows in a straight line from the narrowest screen to the widest, and stops there. */
function fluid({ unit, narrow, wide }: Span, screen: Span): string {
  const slope = (wide - narrow) / (screen.wide - screen.narrow)
  const start = narrow - slope * screen.narrow
  const low = Math.min(narrow, wide), high = Math.max(narrow, wide)
  return `clamp(${plain(low)}${unit}, ${plain(start)}${unit} ${slope < 0 ? '-' : '+'} ${plain(Math.abs(slope) * 100)}vw, ${plain(high)}${unit})`
}

const quoted = (family: string) => (/^[a-z-]+$/.test(family) ? family : `"${family}"`)

export function cssValue(value: Value, screen: Span): string {
  switch (value.kind) {
    case 'number':
      if (value.narrow === value.wide) return `${plain(value.narrow)}${value.unit}`
      // CSS has no length per screen width for a bare number, so it takes the wide one.
      return value.unit === 'px' ? fluid(value, screen) : `${plain(value.wide)}${value.unit}`
    case 'colour': return cssColour(value.colour)
    case 'face': return value.families.map(quoted).join(', ')
    case 'curve': return `cubic-bezier(${value.points.map(plain).join(', ')})`
    case 'shadow': return `${[value.x, value.y, value.blur].map(length => cssValue(length, screen)).join(' ')} ${cssColour(value.colour)}`
  }
}

export interface Resolved { readonly name: string; readonly settled: Settled }
const listed = (foundation: Foundation, values: Values): Resolved[] =>
  foundation.definitions.flatMap(({ name }) => { const settled = values.get(name); return settled ? [{ name, settled }] : [] })

/** Fields and scroll bars take the side that the paper is on, or both where the dark has values of its own. */
export function schemeOf(values: Values): 'light dark' | 'light' | 'dark' {
  if (values.values().some(({ dark }) => dark)) return 'light dark'
  const paper = values.get('paper')?.light
  return paper?.kind === 'colour' && paper.colour.l < 0.5 ? 'dark' : 'light'
}

/** `:root` for a light screen, and what changes for a dark one. */
export function toCss(foundation: Foundation, values: Values): string {
  const screen = screenOf(values), all = listed(foundation, values)
  const block = (rows: readonly (readonly [string, Value])[], indent: string) =>
    rows.map(([name, value]) => `${indent}${cssName(name)}: ${cssValue(value, screen)};`).join('\n')
  const light = block(all.map(({ name, settled }) => [name, settled.light] as const), '  ')
  const dark = all.flatMap(({ name, settled }) => (settled.dark ? [[name, settled.dark] as const] : []))
  return `:root {\n  color-scheme: ${schemeOf(values)};\n${light}\n}\n` +
    (dark.length ? `@media (prefers-color-scheme: dark) {\n  :root {\n${block(dark, '    ')}\n  }\n}\n` : '')
}

/** One value as a person reads it. */
export function describe(value: Value): string {
  switch (value.kind) {
    case 'number': return value.narrow === value.wide ? `${plain(value.narrow)}${value.unit}` : `${plain(value.narrow)}${value.unit}..${plain(value.wide)}${value.unit}`
    case 'colour': return `${toHex(value.colour)} ${cssColour(value.colour)}`
    case 'face': return value.families.join(', ')
    case 'curve': return `curve(${value.points.map(plain).join(', ')})`
    case 'shadow': return `shadow(${[value.x, value.y, value.blur].map(describe).join(', ')}, ${toHex(value.colour)})`
  }
}
