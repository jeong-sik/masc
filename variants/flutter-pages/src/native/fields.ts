// What people fill in.
import type { LayoutBox } from '../eyes/layout.ts'
import type { Field, FieldKind, Placed } from './screen.ts'
import { padOf } from './sizes.ts'
import { colourOf, type Miss } from './styles.ts'
import { typeOf } from './words.ts'

const KINDS: Readonly<Record<string, FieldKind>> = { checkbox: 'check', radio: 'one of', range: 'range', color: 'other', file: 'other', date: 'other', time: 'other' }
/** The ends of a slider whose page does not say them. */
const FROM = 0, TO = 100
const numberIn = (value: string | undefined, usual: number): number => (value?.trim() && Number.isFinite(Number(value)) ? Number(value) : usual)

/** How large a browser draws a box to tick, where nobody asks for another size. */
export const TICK = 13
/** It is as high as it is wide, whatever room it has. */
export const sideOf = ({ at }: Pick<Placed, 'at'>): number => (at ? Math.min(at.w, at.h) : TICK)

/** The colour of a slider in a browser, where its page does not say one. Every toolkit has another. */
const BLUE = '#0075ff'

/** How many lines a browser keeps free in a field for many, where its page does not say so. */
const ROWS = 2
/** How high a field for many lines is before anybody writes in it. A toolkit makes one as high as what stands in it. */
export function rowsHigh({ attributes, style }: Pick<LayoutBox, 'attributes' | 'style'>): number {
  const { top, bottom } = padOf(style), asked = Math.floor(numberIn(attributes['rows'], ROWS))
  return typeOf(style, undefined).lead * (asked > 0 ? asked : ROWS) + top + bottom
}

export const isField = ({ tag }: Pick<LayoutBox, 'tag'>): boolean => /^(input|select|textarea)$/.test(tag)
export function fieldOf({ tag, attributes, style }: LayoutBox, miss: Miss): Omit<Field, keyof Placed> {
  const { min, max, step, value = '', placeholder = '' } = attributes, kind: FieldKind = tag === 'textarea' ? 'long text' : tag === 'select' ? 'choice' : KINDS[attributes['type'] ?? 'text'] ?? 'text', from = numberIn(min, FROM), to = numberIn(max, TO)
  if (kind === 'range' && step !== undefined && step !== 'any') miss('the steps of a slider', `On the page it moves by ${step} at a time, and here it stops anywhere.`, 'approximated')
  if (kind === 'one of') miss('one of several to choose from', 'Each of them keeps by itself whether it is chosen. When one goes on, the others stay as they are.', 'approximated')
  if (attributes['type'] === 'password') miss('a field for a password', 'Everybody sees its letters while they are written. Each toolkit has a field of its own that hides them.', 'approximated')
  const type = typeOf(style, undefined), accent = kind === 'check' || kind === 'one of' ? colourOf(attributes['accent-color']) : kind === 'range' ? colourOf(attributes['accent-color']) ?? BLUE : undefined
  return { is: 'field', kind, type, value, hint: placeholder, hintInk: colourOf(attributes['placeholder-color']) ?? type.ink, on: attributes['checked'] !== undefined, ...(kind === 'range' && to > from ? { ends: [from, to] as const } : {}), ...(accent ? { accent } : {}) }
}
