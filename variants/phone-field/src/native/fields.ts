// What people fill in.
import type { LayoutBox } from '../eyes/layout.ts'
import type { Field, FieldKind, Placed } from './screen.ts'
import { colourOf, type Miss } from './styles.ts'
import { typeOf } from './words.ts'

const KINDS: Readonly<Record<string, FieldKind>> = { checkbox: 'check', radio: 'one of', range: 'range', color: 'other', file: 'other', date: 'other', time: 'other' }
/** The ends of a slider whose page does not say them. */
const FROM = 0, TO = 100
const numberIn = (value: string | undefined, usual: number): number => (value?.trim() && Number.isFinite(Number(value)) ? Number(value) : usual)

export const isField = ({ tag }: Pick<LayoutBox, 'tag'>): boolean => /^(input|select|textarea)$/.test(tag)
export function fieldOf({ tag, attributes, style }: LayoutBox, miss: Miss): Omit<Field, keyof Placed> {
  const { min, max, step, value = '', placeholder = '' } = attributes, kind: FieldKind = tag === 'textarea' ? 'long text' : tag === 'select' ? 'choice' : KINDS[attributes['type'] ?? 'text'] ?? 'text', from = numberIn(min, FROM), to = numberIn(max, TO)
  if (kind === 'range' && step !== undefined && step !== 'any') miss('the steps of a slider', `On the page it moves by ${step} at a time, and here it stops anywhere.`, 'approximated')
  const type = typeOf(style, undefined)
  return { is: 'field', kind, type, value, hint: placeholder, hintInk: colourOf(attributes['placeholder-color']) ?? type.ink, on: attributes['checked'] !== undefined, ...(kind === 'range' && to > from ? { ends: [from, to] as const } : {}) }
}
