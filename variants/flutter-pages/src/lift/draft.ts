// Puts the lines of decisions together into a foundation. What a line comes to
// is computed as for any other foundation, and held against what the browser
// made of the page. A relation that comes to something else gives way to the
// plain value, and a line that cannot be read at all is handed back.
import { write } from '../cross.ts'
import { type Definition, type Facet, type Foundation, type Keep, needs, readRow, SCREEN } from '../foundation.ts'
import { refuse } from '../expression.ts'
import { orderOf } from '../order.ts'
import { settle, type Settled, type Values } from '../values.ts'
import type { Course } from './course.ts'
import { tellAll, type Told } from './told.ts'
import { same, textOf } from './value.ts'

export interface Said { readonly light: string; readonly dark: string | undefined }
export interface Line extends Course {
  readonly name: string
  readonly facet: Facet
  /** How it is made of other names, where it is. */
  readonly made: Said | undefined
  /** In the words of its author. */
  readonly because: string | undefined
}
export interface Drafted {
  readonly read: Foundation
  readonly values: Values
  /** Lines whose value stands there although they were made of others. */
  readonly plainly: ReadonlySet<Line>
  readonly refused: ReadonlyMap<Line, string>
}
export interface Head { readonly name: string; readonly about: string | undefined; /** Between which widths of the screen a range runs. */ readonly screen: string }

const isDefinition = (made: Definition | Keep): made is Definition => 'value' in made
const ranges = ({ light }: Course) => light.kind === 'number' && light.narrow !== light.wide

/** Whether a line comes to what the page came to, in the light and in the dark. */
const agrees = ({ light, dark }: Course, settled: Settled | undefined): boolean =>
  settled !== undefined && same(settled.light, light) && same(settled.dark ?? settled.light, dark ?? light)

export function draft({ name, about, screen }: Head, lines: readonly Line[]): Drafted {
  const plainly = new Set<Line>(), refused = new Map<Line, string>()
  for (;;) {
    const left = lines.filter(l => !refused.has(l)), wrong = new Map<Line, string>(), definitions: Definition[] = []
    if (left.some(ranges)) {
      const { made } = readRow(`${SCREEN} = ${screen}`, 0, undefined)
      if (made && isDefinition(made)) definitions.push({ ...made, because: left.find(l => l.name === SCREEN)?.because })
    }
    left.forEach((line, i) => {
      if (line.name === SCREEN) return
      const { light, dark } = (plainly.has(line) ? undefined : line.made) ?? { light: textOf(line.light), dark: line.dark && textOf(line.dark) }
      const { made, wrong: why } = readRow(`${line.name} = ${light}${dark === undefined ? '' : ` | dark: ${dark}`}`, i + 1, line.facet)
      if (made && isDefinition(made)) definitions.push({ ...made, because: line.because }); else wrong.set(line, why ?? 'it is no value')
    })
    const read: Foundation = { name, about: about?.replace(/["\s]+/g, ' ').trim() || undefined, definitions, promises: [], unmeasurable: [] }, of = (one: string) => left.filter(l => l.name === one)
    if (!wrong.size) {
      const order = orderOf(needs(read))
      if (order.kind === 'missing') for (const line of of(order.name)) wrong.set(line, `it needs ${order.wanted}, which is not here`)
      else if (order.kind === 'circle') for (const line of order.names.flatMap(of)) wrong.set(line, `it is made of itself, by way of ${order.names.join(', ')}`)
      else {
        const settled = settle(read, order.names)
        if (!settled.ok) for (const { line, why } of settled.problems) { const one = left[line - 1]; if (one) wrong.set(one, why) }
        else for (const line of left) if (!agrees(line, settled.value.values.get(line.name))) wrong.set(line, 'it comes to something else')
        if (settled.ok && !wrong.size) return { ...settled.value, plainly, refused }
      }
    }
    if (!wrong.size) refuse(`these lines make no foundation: ${write(read)}`)
    for (const [line, why] of wrong) if (line.made && !plainly.has(line)) plainly.add(line); else refused.set(line, why)
  }
}

/** A foundation that promises these things as well, such as `contrast(ink, paper) >= 7`. One that it cannot promise, since it has no such colour, is told. */
export function promising(read: Foundation, promises: readonly string[]): { readonly read: Foundation; readonly told: readonly Told[] } {
  const order = orderOf(needs(read)), rows = promises.map(text => readRow(`keep ${text}`, 0, undefined))
  const settled = settle({ ...read, promises: rows.flatMap(({ made }) => (made && !isDefinition(made) ? [made] : [])) }, order.kind === 'ordered' ? order.names : [])
  const kept: readonly Keep[] = settled.ok ? settled.value.read.promises : [], vain = rows.filter(({ made }) => !kept.some(promise => promise === made)).map(({ text }) => text)
  return { read: { ...read, promises: kept }, told: tellAll(vain, 'dropped', 'These are no promises, or not about colours of this foundation that let nothing through.') }
}
