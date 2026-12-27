// Decisions as the lines of a foundation. A line says how its value is made of
// others where the author of the page made it so, or where a colour is another
// one that lets its ground through.
import { toHex } from '../colour.ts'
import { cssName } from '../css.ts'
import { namesIn, readValue, refuse, saysOwn, type Value } from '../expression.ts'
import { type Facet, FACETS } from '../foundation.ts'
import { beside } from './beside.ts'
import type { Decision } from './decisions.ts'
import type { Sort } from './decides.ts'
import type { Line, Said } from './draft.ts'
import type { Sheets } from './drawn.ts'
import { heldBy } from './kept.ts'
import { isOurs, type Statement } from './places.ts'
import { everyOne, type Reading, type Readings } from './readings.ts'
import { isMade, type Named, relation } from './relation.ts'
import { sharedAs } from './shared.ts'
import { cast, share, solid, textOf, tried } from './value.ts'

export const FACET: Readonly<Record<Sort, Facet>> = {
  colour: 'colour', face: 'type', weight: 'type', lead: 'type', track: 'type', size: 'scale', ratio: 'scale', space: 'space', measure: 'space', radius: 'shape', line: 'shape', shadow: 'shape', angle: 'shape', time: 'motion', curve: 'motion',
}

/** Black and white stand for themselves. A shadow is black for another reason than the words. */
const isEnd = (hex: string) => hex === '#000000' || hex === '#ffffff'
/** The names of colours that let nothing through, by what a screen shows of them. Where two names have the same colour, nothing tells which of them is meant. */
export function solids(decisions: readonly Decision[]): ReadonlyMap<string, string> {
  const all = decisions.flatMap(({ name, light }) => (light.kind === 'colour' && light.colour.a === 1 && !isEnd(toHex(light.colour)) ? [[toHex(light.colour), name] as const] : []))
  return new Map([...Map.groupBy(all, ([hex]) => hex).values()].filter(some => some.length === 1).flat())
}

/** A name in a value as a foundation writes it, and neither a unit nor a part of a colour. */
const WORD = /(?<![\w#."-])[a-z][a-z0-9-]*(?:\.[a-z0-9][a-z0-9-]*)*/g
/** `through` leads from a custom property without a line to the one that it says. */
export function linesOf(decisions: readonly Decision[], readings: Readings, { said: all, levelled }: Pick<Sheets, 'said' | 'levelled'>, through: (property: string) => string = property => property): Line[] {
  const called = new Map<string, Named>(decisions.flatMap(({ name, sort, choices: [{ own }] }) => (own === undefined ? [] : [[own, { name, sort }] as const]))), whole = solids(decisions), { wide, night } = readings
  const named = (property: string) => called.get(through(property)), nameOf = (name: string) => named(cssName(name))?.name
  /** How a value is made of others by the comment beside it. Whether that is so shows when it is worked out. */
  const noted = ({ region, declaration }: Statement): string | undefined => {
    const { made = '' } = beside(region.text, declaration) ?? {}, names = namesIn(tried(() => readValue(made)).is)
    return names.length && names.every(name => nameOf(name) !== undefined && cssName(name) !== declaration.property) ? made.replace(WORD, word => nameOf(word) ?? word) : undefined
  }
  const said = (one: Statement, value: Value, { comes }: Reading, dark: boolean): string => {
    const { region, declaration: { terms } } = one
    if (!isMade(terms)) return noted(one) ?? textOf(value)
    const { is, why } = tried(() => relation(terms, { source: region.text, comes, dark, named }))
    return is ?? noted(one) ?? refuse(why ?? '')
  }
  const made = ({ light, dark, choices: [{ by: [first, second] }] }: Decision): Said | undefined => {
    if (first && [first, second].some(one => one && (isMade(one.declaration.terms) || noted(one) !== undefined))) {
      const inLight = tried(() => said(first, light, wide, false)).is, inDark = tried(() => second && night && said(second, dark ?? light, night, true))
      // What is made of names follows them into the dark.
      if (inLight !== undefined && inDark.why === undefined) return { light: inLight, dark: inDark.is === inLight ? undefined : inDark.is }
    }
    const paint = light.kind === 'colour' || light.kind === 'shadow' ? light.colour : undefined, of = paint && paint.a < 1 ? whole.get(toHex(solid(paint))) : undefined
    if (!paint || of === undefined) return undefined
    const through = `alpha(${of}, ${share(paint.a)})`
    return { light: light.kind === 'shadow' ? cast(light, through) : through, dark: dark && textOf(dark) }
  }
  /** The reason that stands beside a custom property, first of all where it has its value on the wide screen. */
  const because = ({ choices: [{ own }] }: Decision): string | undefined =>
    (own === undefined ? [] : [wide, ...everyOne(readings)].flatMap(r => { const by = heldBy(all, r, own); return (by && beside(by.region.text, by.declaration)?.because) ?? [] }))[0]
  /** A browser draws every font by its own measures. What went out from here levels them, and says beside a list where it does not. */
  const meant = (value: Value, by: Statement | undefined): Value => (value.kind !== 'face' ? value : {
    ...value, own: by && isOurs(by) ? saysOwn(tried(() => readValue(beside(by.region.text, by.declaration)?.made ?? '')).is) : !value.families.some(family => levelled.has(family.toLowerCase())),
  })
  return decisions.map((d): Line => {
    const [day, night = day] = d.choices[0].by, one = { ...d, light: meant(d.light, day), dark: d.dark && meant(d.dark, night) }
    return { name: d.name, facet: FACET[d.sort], light: one.light, dark: one.dark, made: made(one), because: because(d) }
  }).sort(inOrder)
}
/** Whether its author made it of other names. */
export const wasMade = ({ choices: [{ by }] }: Decision): boolean => by.some(one => isMade(one.declaration.terms))

/** The facets in their order. In each the shared names come first, but sizes stand from the largest to the notes. */
function inOrder(a: Line, b: Line): number {
  const size = ({ light }: Line) => (light.kind === 'number' ? light.wide : 0), place = ({ name }: Line) => sharedAs(name)?.at ?? Infinity
  return FACETS.indexOf(a.facet) - FACETS.indexOf(b.facet) || (a.facet === 'scale' ? size(b) - size(a) : Math.sign(place(a) - place(b)) || 0)
}
