// What a style of a page says, as numbers, colours and lists.
import { type Colour, contrast, fromHex, type Hex } from '../colour.ts'
import type { Style } from '../eyes/layout.ts'
import type { Outcome } from '../loss.ts'
import type { Part, Sides } from './screen.ts'

/** Tells of what no toolkit is given as it was. */
export type Miss = (what: string, say: string, outcome?: Outcome) => void

export const px = (value: string | undefined): number => { const n = parseFloat(value ?? ''); return Number.isFinite(n) ? n : 0 }
export const isPx = (value: string | undefined): boolean => value !== undefined && /^-?[\d.]+px$/.test(value)
/** `50%`, and what is written as `calc(50% - 8px)`. */
export function partIn(value: string): Part | undefined {
  const [, share, , sign, more] = /^(?:calc\()?(-?[\d.]+)%( ([+-]) ([\d.]+)px)?\)?$/.exec(value) ?? [], and = more === undefined ? 0 : Number(more) * (sign === '-' ? -1 : 1)
  return share === undefined ? undefined : { is: 'part', of: Number(share) / 100, ...(and ? { and } : {}) }
}

const CLEAR = /^#[\da-f]{6}00$/
export const isHex = (value: string): value is Hex => /^#([\da-f]{6}|[\da-f]{8})$/.test(value)
/** None for one that shows nothing. */
export const colourOf = (value: string | undefined): Hex | undefined => (value !== undefined && isHex(value) && !CLEAR.test(value) ? value : undefined)

/** What a phone writes over a screen by itself, such as the time, is white there. */
export const isDark = (ground: Hex): boolean => { const [under, white, black] = [ground, '#ffffff', '#000000'].map(colour => fromHex(colour)!) as [Colour, Colour, Colour]; return contrast(white, under) > contrast(black, under) }

/** Cuts a list at its commas, but not at those inside brackets or in what is quoted. */
export function listed(value: string, at = ','): string[] {
  const all: string[] = []
  let deep = 0, from = 0, isQuoted = false
  for (let i = 0; i < value.length; i++) {
    const c = value[i]
    if (c === '\\') i++
    else if (c === '"') isQuoted = !isQuoted
    else if (isQuoted) continue
    else if (c === '(') deep++
    else if (c === ')') deep--
    else if (c === at && !deep) { all.push(value.slice(from, i).trim()); from = i + 1 }
  }
  return [...all, value.slice(from).trim()].filter(Boolean)
}

/** How wide its edges are, seen or not. */
export const edgeWidths = (style: Style): Sides => {
  const one = (side: string) => (style[`border-${side}-style`] === undefined ? 0 : px(style[`border-${side}-width`]))
  return { top: one('top'), right: one('right'), bottom: one('bottom'), left: one('left') }
}
