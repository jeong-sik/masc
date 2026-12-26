// Decisions as the lines of a foundation. A line says how its value is made of
// others where the author of the page made it so, or where a colour is another
// one that lets its ground through.
import { toHex } from '../colour.ts'
import { Refusal, type Value } from '../expression.ts'
import { type Facet, FACETS } from '../foundation.ts'
import type { Reading, Readings } from './choices.ts'
import type { Decision } from './decisions.ts'
import type { Sort } from './decides.ts'
import type { Line, Said } from './draft.ts'
import type { Statement } from './places.ts'
import { isMade, relation } from './relation.ts'
import { SHARED } from './roles.ts'
import { cast, share, solid, textOf } from './value.ts'

const FACET: Readonly<Record<Sort, Facet>> = {
  colour: 'colour', face: 'type', weight: 'type', lead: 'type', track: 'type', size: 'scale', ratio: 'scale', space: 'space', measure: 'space', radius: 'shape', line: 'shape', shadow: 'shape', time: 'motion', curve: 'motion',
}

/** Black and white stand for themselves. A shadow is black for another reason than the words. */
const isEnd = (hex: string) => hex === '#000000' || hex === '#ffffff'
/** The names of colours that let nothing through, by what a screen shows of them. Where two names have the same colour, nothing tells which of them is meant. */
export function solids(decisions: readonly Decision[]): ReadonlyMap<string, string> {
  const all = decisions.flatMap(({ name, light }) => (light.kind === 'colour' && light.colour.a === 1 && !isEnd(toHex(light.colour)) ? [[toHex(light.colour), name] as const] : []))
  return new Map([...Map.groupBy(all, ([hex]) => hex).values()].filter(some => some.length === 1).flat())
}

export function linesOf(decisions: readonly Decision[], readings: Readings): Line[] {
  const called = new Map(decisions.flatMap(({ name, choices: [{ own }] }) => (own === undefined ? [] : [[own, name] as const]))), whole = solids(decisions), [, wide, night] = readings
  const said = ({ region, declaration: { terms } }: Statement, value: Value, { comes }: Reading, dark: boolean): string =>
    (isMade(terms) ? relation(terms, { source: region.text, comes, dark, named: property => called.get(property) }) : textOf(value))
  const made = ({ light, dark, choices: [{ by: [first, second] }] }: Decision): Said | undefined => {
    if (first && [first, second].some(one => one && isMade(one.declaration.terms))) {
      try {
        const inLight = said(first, light, wide, false), inDark = second && night && said(second, dark ?? light, night, true)
        // What is made of names follows them into the dark.
        return { light: inLight, dark: inDark === inLight ? undefined : inDark }
      } catch (problem) { if (!(problem instanceof Refusal)) throw problem }
    }
    const paint = light.kind === 'colour' || light.kind === 'shadow' ? light.colour : undefined, of = paint && paint.a < 1 ? whole.get(toHex(solid(paint))) : undefined
    if (!paint || of === undefined) return undefined
    const through = `alpha(${of}, ${share(paint.a)})`
    return { light: light.kind === 'shadow' ? cast(light, through) : through, dark: dark && textOf(dark) }
  }
  return decisions.map((d): Line => ({ name: d.name, facet: FACET[d.sort], light: d.light, dark: d.dark, made: made(d) })).sort(inOrder)
}
/** Whether its author made it of other names. */
export const wasMade = ({ choices: [{ by }] }: Decision): boolean => by.some(one => isMade(one.declaration.terms))

/** The facets in their order. In each the shared names come first, but sizes stand from the largest to the notes. */
function inOrder(a: Line, b: Line): number {
  const size = ({ light }: Line) => (light.kind === 'number' ? light.wide : 0), place = ({ name }: Line) => { const at = SHARED.findIndex(shared => shared === name); return at < 0 ? SHARED.length : at }
  return FACETS.indexOf(a.facet) - FACETS.indexOf(b.facet) || (a.facet === 'scale' ? size(b) - size(a) : place(a) - place(b))
}
