// What people fill in.
import type { LayoutBox } from '../eyes/layout.ts'
import { inkOf } from './plain-svg.ts'
import { type Drawing, EMPTY, type Field, type FieldKind, FILLS, type Free, NOWHERE, type Placed, PLAINLY, type Sides, type Stack } from './screen.ts'
import { padOf } from './sizes.ts'
import { colourOf, edgeWidths, type Miss } from './styles.ts'
import { typeOf } from './words.ts'

const KINDS: Readonly<Record<string, FieldKind>> = { password: 'password', checkbox: 'check', radio: 'one of', range: 'range', color: 'other', file: 'other', date: 'other', time: 'other' }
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
export function rowsHigh({ attributes, style, tall }: Pick<LayoutBox, 'attributes' | 'style' | 'tall'>): number {
  const { top, bottom } = padOf(style), asked = Math.floor(numberIn(attributes['rows'], ROWS))
  return typeOf(style, tall).lead * (asked > 0 ? asked : ROWS) + top + bottom
}

/** A browser draws a list itself, unless the page says that it has no look. It keeps so much more free in it, with its arrow in the room at the right. */
const isDrawnThere = ({ offers, attributes }: LayoutBox): boolean => offers !== undefined && attributes['appearance'] !== 'none'
const AROUND: Sides = { top: 1, right: 16, bottom: 1, left: 4 }
/** What something keeps free inside, with the width of its edges. */
export function roomIn(box: LayoutBox): Sides {
  const own = padOf(box.style)
  return isDrawnThere(box) ? { top: own.top + AROUND.top, right: own.right + AROUND.right, bottom: own.bottom + AROUND.bottom, left: own.left + AROUND.left } : own
}
/** The arrow that a browser draws in a list, 4 px from its edge and in the colour of its words. */
export function arrowOf(box: LayoutBox): Free | undefined {
  if (!isDrawnThere(box)) return undefined
  const { top, right, bottom, left } = edgeWidths(box.style), { ink } = typeOf(box.style, undefined), means = { silent: true } as const
  const arrow: Drawing = { ...PLAINLY, called: 'arrow', is: 'drawing', svg: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 8" width="10" height="8"><path d="M1 2l4 4 4-4" fill="none" ${inkOf('stroke', ink)} stroke-width="2"/></svg>`, width: { is: 'fixed', px: 10 }, height: { is: 'fixed', px: 8 }, apart: { ...NOWHERE, right: 3 }, means }
  const room: Stack = { ...PLAINLY, ...EMPTY, is: 'row', along: 'end', across: 'center', kids: [arrow], width: FILLS, height: FILLS, through: 'all', means }
  return { from: { top: { px: top }, right: { px: right }, bottom: { px: bottom }, left: { px: left } }, held: false, node: room }
}

export const isField = ({ tag }: Pick<LayoutBox, 'tag'>): boolean => /^(input|select|textarea)$/.test(tag)
export function fieldOf({ tag, attributes, style, offers, tall }: LayoutBox, miss: Miss): Omit<Field, keyof Placed> {
  const { min, max, step, value = '', placeholder = '' } = attributes, kind: FieldKind = tag === 'textarea' ? 'long text' : tag === 'select' ? (offers ? 'choice' : 'other') : KINDS[attributes['type'] ?? 'text'] ?? 'text', from = numberIn(min, FROM), to = numberIn(max, TO)
  if (kind === 'range' && step !== undefined && step !== 'any') miss('the steps of a slider', `On the page it moves by ${step} at a time, and here it stops anywhere.`, 'approximated')
  if (tag === 'select' && !offers) miss('a list that lies open', 'Only the first that is chosen of it is here, and nothing else that it offers.')
  if (offers && attributes['grouped'] !== undefined) miss('the names of groups in a list', 'All that it offers stands in one list.')
  const among = kind === 'one of' ? attributes['among'] : undefined, type = typeOf(style, tall), accent = kind === 'check' || kind === 'one of' ? colourOf(attributes['accent-color']) : kind === 'range' ? colourOf(attributes['accent-color']) ?? BLUE : undefined
  return { is: 'field', kind, type, value, hint: placeholder, hintInk: colourOf(attributes['placeholder-color']) ?? type.ink, on: attributes['checked'] !== undefined, ...(among === undefined ? {} : { among }), ...(kind === 'range' && to > from ? { ends: [from, to] as const } : {}), ...(accent ? { accent } : {}), ...(offers ? { offers: offers.map(text => ({ text })) } : {}) }
}
