// The values that a page or a style sheet keeps in its custom properties, what
// each is for, and what each is on every screen.
import type { Choice, Stays } from './choices.ts'
import { courseOf } from './course.ts'
import { namesIn, refersTo, type Sort } from './decides.ts'
import { type Place, PRIVATE, type Statement } from './places.ts'
import { byDay, everyOne, pictured, type Reading, type Readings } from './readings.ts'
import { sharedAs } from './shared.ts'
import { sortsOf, tried, valueOf } from './value.ts'
import type { Worn } from './wearing.ts'

/** What a style sheet says of its custom properties besides their values. */
export interface Known {
  /** Whether a declaration gives a custom property to the whole page, and to nothing else. */
  isWhole(one: Statement): boolean
  /** What a custom property is for, where its name says so by a rule. */
  sortOf(property: string): Sort | undefined
  /** Whether something is styled with a custom property. Of one that is idle nothing is told here. */
  isUsed(property: string): boolean
}

const UNTOLD = 'they are no single colour, face, length, angle, time, curve or shadow'
const PARTLY = 'the rule that gives them is not for the page alone, or not for every screen and theme'
const MISSING = 'they are empty, or made of others that are not here'
const INSIDE = 'by their names they are for the style sheet alone'

/** A custom property in small letters, with a dash between its words. */
export const spaced = (property: string): string => property.replace(/^--/, '').replace(/([a-z\d])([A-Z])/g, '$1-$2').toLowerCase()
const AFTER: readonly (readonly [RegExp, Sort])[] = [
  [/line-?height|leading/, 'lead'], [/letter-?spacing|tracking/, 'track'], [/(?:^|-)(?:font|text)-(?:.*-)?size|^(?:text|title|heading|h[1-6]|fs|step)(?:-|$)/, 'size'], [/weight/, 'weight'], [/font-family/, 'face'],
  [/radius|(?:^|-)rounded(?:-|$)/, 'radius'], [/(?:border|outline|stroke)-width/, 'line'], [/(?:^|-)(?:max-)?width/, 'measure'],
]
/** What a value is for by its name, where nothing uses it. */
export function namedAfter(name: string): Sort[] {
  const called = spaced(name)
  return [sharedAs(called)?.sort ?? [], AFTER.flatMap(([word, sort]) => (word.test(called) ? [sort] : []))].flat()
}

/** The statement that gave a custom property to the whole page. */
export const heldBy = (said: readonly Statement[], { held }: Reading, property: string): Statement | undefined => said[(held[property] ?? 0) - 1]

/** One custom property that is made of another one. */
interface Link { readonly name: string; readonly of: string; readonly alone: boolean }

export function keptIn(said: readonly Statement[], readings: Readings, worn: ReadonlyMap<Place, readonly Worn[]>, { isWhole, sortOf, isUsed }: Known, stay: Stays[]): Choice[] {
  const { wide } = readings, day = byDay(readings), widths = day.map(r => r.width), every = everyOne(readings), seen = pictured(readings), owned = new Map<string, readonly Statement[]>()
  const left = (property: string, sort: Sort | undefined, why: string, more = '') => { if (isUsed(property)) stay.push({ what: `${property}${more}`, sort, why }) }
  for (const property of new Set(seen.flatMap(r => Object.keys(r.held)))) {
    const all = seen.flatMap(r => { const s = heldBy(said, r, property); return s && isWhole(s) ? [s] : [] })
    if (all.length === seen.length) owned.set(property, all); else left(property, undefined, PARTLY)
  }
  const links = [...owned].flatMap(([name, all]) => all.flatMap(({ declaration: { terms } }) => namesIn(terms).map((of): Link => ({ name, of, alone: terms.length === 1 && refersTo(terms[0]) === of }))))
  /** By custom property, the places that say it, the others that are made of it, and of these the ones that say it and nothing more. */
  const direct = Map.groupBy(said.flatMap(s => s.places), p => p.refers), makes = Map.groupBy(links, l => l.of), says = Map.groupBy(links.filter(l => l.alone), l => l.of)
  /** A property, and what it gives its value to. */
  const reaches = (property: string, by: ReadonlyMap<string, readonly Link[]>): Set<string> => {
    const all = new Set([property])
    for (const one of all) for (const { name } of by.get(one) ?? []) all.add(name)
    return all
  }
  const placesOf = (properties: Iterable<string>): Place[] => [...properties].flatMap(one => direct.get(one) ?? [])

  return [...owned].flatMap(([property, all]): Choice[] => {
    if (property.startsWith(PRIVATE)) { left(property, undefined, INSIDE); return [] }
    const text = (r: Reading) => r.rooted[property] ?? '', alike = reaches(property, says)
    const used = [...Map.groupBy(placesOf(reaches(property, makes)), p => p.sort)].sort((a, b) => b[1].length - a[1].length).map(([sort]) => sort)
    const likely = new Set<Sort>([...used, ...[...alike].flatMap(one => sortOf(one) ?? []), ...namedAfter(property), ...sortsOf(text(wide), wide.comes), ...(makes.has(property) ? ['ratio' as const] : [])])
    const whys: string[] = [], [first, second, third] = all
    for (const sort of likely) {
      const { is = [], why } = tried(() => every.flatMap(r => valueOf(sort, text(r), r.comes) ?? []))
      if (why !== undefined) whys.push(why)
      if (is.length < every.length) continue
      const ran = courseOf(is.slice(0, day.length), widths, is[day.length])
      if (!ran.is) { left(property, sort, ran.why, ran.stairs && ` (${ran.stairs})`); return [] }
      return [{ ...ran.is, sort, own: property, by: second && first === second ? [second, ...(third ? [third] : [])] : [], places: direct.get(property) ?? [], worn: placesOf(alike).flatMap(p => worn.get(p) ?? []), idle: !isUsed(property) }]
    }
    // The browser gives no text where one that it is made of has none.
    left(property, used[0], whys[0] ?? (text(wide) ? UNTOLD : MISSING))
    return []
  })
}
