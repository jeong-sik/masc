// The foundation as CSS custom properties. `title.size` is var(--title-size).
import { type Colour, fine, fitted, toHex } from './colour.ts'
import type { Face, Span, Value } from './expression.ts'
import { dashed, type Foundation } from './foundation.ts'
import { screenOf, type Settled, type Values } from './values.ts'

export const plain = (n: number): string => String(fine(n))

export const cssName = (name: string): string => `--${dashed(name)}`

/** Words that nobody can end a comment with, nor the page that the styles are written into. */
export const comment = (text: string): string => `/* ${text.replaceAll('*/', '* /').replaceAll('</', '< /')} */`

/** A colour that sRGB has no room for is written as the one that fits. A browser would cut off each channel by itself and show another lightness. */
export function cssColour(colour: Colour): string {
  const { l, c, h, a } = fitted(colour), body = `${plain(l)} ${plain(c)} ${plain(h)}`
  return `oklch(${body}${a < 1 ? ` / ${plain(a)}` : ''})`
}

/**
 * A length grows in a straight line from the narrowest screen to the widest, and
 * stops there. It is written by what it gains between the two, so that it comes to
 * both ends exactly: a browser cuts 55.9998px down to 55.98px, where 56px was decided.
 */
function fluid(span: Span, screen: Span): string {
  const narrow = fine(span.narrow), wide = fine(span.wide), gains = wide - narrow
  const grown = `${narrow}px ${gains < 0 ? '-' : '+'} (100vw - ${plain(screen.narrow)}px) * ${plain(Math.abs(gains))} / ${plain(screen.wide - screen.narrow)}`
  return `clamp(${Math.min(narrow, wide)}px, ${span.narrow === screen.narrow && span.wide === screen.wide ? '100vw' : grown}, ${Math.max(narrow, wide)}px)`
}

const quoted = (family: string) => (/^[a-z-]+$/.test(family) ? family : `"${family}"`)

export function cssValue(value: Value, screen: Span): string {
  switch (value.kind) {
    case 'number': return value.narrow === value.wide ? `${plain(value.narrow)}${value.unit}` : fluid(value, screen)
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

/** CSS has no word for fonts that keep their own measures. It stands beside the value as a foundation says it, for whoever reads the page again. */
const beside = (value: Value): string => (value.kind === 'face' && value.own ? ` ${comment(`own(${value.families.map((family, i) => (i ? quoted(family) : `"${family}"`)).join(', ')})`)}` : '')

/** `:root` for a light screen, and what changes for a dark one. */
export function toCss(foundation: Foundation, values: Values): string {
  const screen = screenOf(values), all = listed(foundation, values)
  const block = (rows: readonly (readonly [string, Value])[], indent: string) =>
    rows.map(([name, value]) => `${indent}${cssName(name)}: ${cssValue(value, screen)};${beside(value)}`).join('\n')
  const light = block(all.map(({ name, settled }) => [name, settled.light] as const), '  ')
  const dark = all.flatMap(({ name, settled }) => (settled.dark ? [[name, settled.dark] as const] : []))
  return `:root {\n  color-scheme: ${schemeOf(values)};\n${light}\n}\n` +
    (dark.length ? `@media (prefers-color-scheme: dark) {\n  :root {\n${block(dark, '    ')}\n  }\n}\n` : '')
}

/** Its families as a person reads them. */
export const sayFace = ({ families, own }: Face): string => (own ? `own(${families.join(', ')})` : families.join(', '))
/** One value as a person reads it. */
export function describe(value: Value): string {
  switch (value.kind) {
    case 'number': return value.narrow === value.wide ? `${plain(value.narrow)}${value.unit}` : `${plain(value.narrow)}${value.unit}..${plain(value.wide)}${value.unit}`
    case 'colour': return `${toHex(value.colour)} ${cssColour(value.colour)}`
    case 'face': return sayFace(value)
    case 'curve': return `curve(${value.points.map(plain).join(', ')})`
    case 'shadow': return `shadow(${[value.x, value.y, value.blur].map(describe).join(', ')}, ${toHex(value.colour)})`
  }
}
