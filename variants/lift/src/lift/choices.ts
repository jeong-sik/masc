// What the author of a page chose: every value that its sheet writes out or
// keeps in a custom property, what it comes to at each width, and the elements
// and words that wear it.
import { Refusal, type Value } from '../expression.ts'
import { namesIn, OF_WORDS, refersTo, type Sort } from './decides.ts'
import type { Place, Statement } from './places.ts'
import { type Comes, isDecision, joined, same, sortsOf, valueOf } from './value.ts'
import type { Dressed, Wearer } from './won.ts'

/** The page as it was laid out once. */
export interface Reading extends Omit<Dressed, 'wearers'> { readonly width: number; readonly wearers: ReadonlyMap<string, Wearer>; readonly comes: Comes }
/** On the narrow screen, on the wide one, and on the wide one in the dark where the page is another one there. */
export type Readings = readonly [Reading, Reading, ...Reading[]]

/** An element that was given a value, or whose words took it on from an element around. */
export interface Worn { readonly reading: number; readonly by: Wearer; readonly property: string; readonly given: boolean }

/** What a value is in the light at both widths, and in the dark where that is another. */
export interface Course { readonly light: Value; readonly dark: Value | undefined }
export interface Choice extends Course {
  readonly sort: Sort
  /** The custom property that keeps it, or none where it is written out. */
  readonly own: string | undefined
  /** The declarations that gave it to the page in the light and in the dark, where the same did so at both widths. */
  readonly by: readonly Statement[]
  readonly places: readonly Place[]
  readonly worn: readonly Worn[]
}
/** What stays in the sheet as it is, and why. */
export interface Stays { readonly what: string; readonly sort: Sort | undefined; readonly why: string }
export interface Chosen { readonly made: readonly Choice[]; readonly stay: readonly Stays[] }

const UNTOLD = 'they are no single colour, face, length, time, curve or shadow'
const STEPPED = 'they change with the width of the screen, and a foundation changes only lengths in px so'
const PARTLY = 'the rule that gives them is not for the page alone, or not for every screen and theme'
const MISSING = 'they are empty, or made of others that are not here'

/** One custom property that is made of another one. */
interface Link { readonly name: string; readonly of: string; readonly alone: boolean }
/** A custom property in small letters, with a dash between its words. */
export const spaced = (property: string): string => property.replace(/^--/, '').replace(/([a-z\d])([A-Z])/g, '$1-$2').toLowerCase()
/** What custom properties are named after, where no value uses them. */
const AFTER: readonly (readonly [RegExp, Sort])[] = [
  [/line-?height|leading/, 'lead'], [/letter-?spacing|tracking/, 'track'], [/(?:^|-)(?:font|text)-(?:.*-)?size|^(?:text|title|heading|h[1-6]|fs|step)(?:-|$)/, 'size'], [/weight/, 'weight'], [/font-family/, 'face'],
  [/radius/, 'radius'], [/(?:border|outline|stroke)-width/, 'line'], [/(?:^|-)(?:max-)?width/, 'measure'],
]

function courseOf([narrow, wide, night]: readonly Value[]): Course | undefined {
  const light = narrow && wide && joined(narrow, wide)
  return light && { light, dark: night && !same(night, wide) ? night : undefined }
}
const WIDTHS = /^@media (?:(?:only )?screen and )?\([^()]*\bwidth\b[^()]*\)(?: and \([^()]*\bwidth\b[^()]*\))*$/i
/** Whether a rule asks for nothing but a width of the screen. */
export const ofWidth = (rule: string): boolean => WIDTHS.test(rule)
/** The statement that gave a custom property to the whole page. */
export const heldBy = (said: readonly Statement[], { held }: Reading, property: string): Statement | undefined => said[(held[property] ?? 0) - 1]

/** `isRoot` tells whether a declaration gives a custom property to the whole page, and to nothing else. */
export function choices(said: readonly Statement[], readings: Readings, isRoot: (one: Statement) => boolean): Chosen {
  const stay: Stays[] = [], every = said.flatMap(s => s.places)
  /** A value at each reading. Undefined where it is not one of this sort, or says nothing. */
  const each = (sort: Sort, text: (r: Reading) => string): readonly Value[] | undefined => {
    const all = readings.flatMap(r => valueOf(sort, text(r), r.comes) ?? [])
    return all.length === readings.length ? all : undefined
  }
  /** The same, or why a foundation cannot hold it. */
  const tried = <T>(work: () => T): { readonly is: T; readonly why?: never } | { readonly is?: never; readonly why: string } => {
    try { return { is: work() } } catch (problem) { if (problem instanceof Refusal) return { why: problem.message }; throw problem }
  }

  // -- Who wears what. --
  const worn = new Map<Place, Worn[]>(), wear = (place: Place, by: Worn) => { const list = worn.get(place); if (list) list.push(by); else worn.set(place, [by]) }
  const deciding = (w: Wearer, property: string) => said[(w.won[property] ?? 0) - 1]
  const setting = (w: Wearer, property: string) => deciding(w, property)?.places.filter(p => p.sets.includes(property)) ?? []
  readings.forEach(({ wearers }, reading) => {
    for (const w of wearers.values()) {
      for (const property of Object.keys(w.won)) for (const place of setting(w, property)) wear(place, { reading, by: w, property, given: true })
      if (!w.chars || !w.shown) continue
      for (const property of OF_WORDS) {
        let from: Wearer | undefined = w
        while (from && (!deciding(from, property) || passesOn(deciding(from, property)))) { const up: Wearer | undefined = wearers.get(from.parent ?? ''); from = up && follows(from, up, property) ? up : undefined }
        if (from && from !== w) for (const place of setting(from, property)) wear(place, { reading, by: w, property, given: false })
      }
    }
  })

  // -- Values that are written out. What is made of names follows them already. --
  const values = new Map<Place, readonly Value[]>()
  for (const place of every) {
    if (place.names.length) continue
    const { is, why } = tried(() => each(place.sort, () => place.text))
    if (why !== undefined) stay.push({ what: place.text, sort: place.sort, why })
    else if (is?.every(value => isDecision(place.sort, value))) values.set(place, is)
  }
  // The colour of a shadow goes with it.
  for (const { places } of said) for (const { from, to } of places.filter(p => p.sort === 'shadow' && values.has(p))) for (const other of places) if (other.sort === 'colour' && other.from >= from && other.to <= to) values.delete(other)
  /** What an element was given at each reading, where each time one written value gave it. */
  const along = (id: string, property: string): readonly Value[] | undefined => {
    const all = readings.flatMap(({ wearers }, i) => { const w = wearers.get(id), [place, other] = w ? setting(w, property) : []; return (place && !other ? values.get(place)?.[i] : undefined) ?? [] })
    return all.length === readings.length ? all : undefined
  }
  const courses = new Map<Place, Course>()
  for (const [place, own] of values) {
    // Two values that always come together, such as a size and the one that a narrow screen has in its place, are one decision.
    const ways = new Map((worn.get(place) ?? []).filter(w => w.given).map(w => { const way = along(w.by.id, w.property); return [JSON.stringify(way), way] as const })), [way] = ways.values()
    const course = (ways.size === 1 && way ? courseOf(way) : undefined) ?? courseOf(own.slice(0, 2))
    if (course) courses.set(place, course)
    else stay.push({ what: place.text, sort: place.sort, why: STEPPED })
  }
  // One for a width in between, where the value now runs in a line, follows it too.
  const kin = ({ declaration: { selectors, property, within }, sets }: Place) => JSON.stringify([selectors, property, sets, within.filter(rule => !ofWidth(rule))])
  const running = new Map([...courses].filter(([place, { light }]) => worn.has(place) && light.kind === 'number' && light.narrow !== light.wide).map(([place, course]) => [kin(place), course]))
  const made = [...courses].map(([place, course]): Choice => ({ sort: place.sort, ...(!worn.has(place) && place.declaration.within.some(ofWidth) ? running.get(kin(place)) : undefined) ?? course, own: undefined, by: [], places: [place], worn: worn.get(place) ?? [] }))

  // -- Values that a custom property keeps for the whole page. --
  const owned = new Map<string, readonly Statement[]>()
  for (const property of new Set(readings.flatMap(r => Object.keys(r.held)))) {
    const all = readings.flatMap(r => { const s = heldBy(said, r, property); return s && isRoot(s) ? [s] : [] })
    if (all.length === readings.length) owned.set(property, all); else stay.push({ what: property, sort: undefined, why: PARTLY })
  }
  const links = [...owned].flatMap(([name, all]) => all.flatMap(({ declaration: { terms } }) => namesIn(terms).map((of): Link => ({ name, of, alone: terms.length === 1 && refersTo(terms[0]) === of }))))
  /** By custom property, the places that say it, the others that are made of it, and of these the ones that say it and nothing more. */
  const direct = Map.groupBy(every, p => p.refers), makes = Map.groupBy(links, l => l.of), says = Map.groupBy(links.filter(l => l.alone), l => l.of)
  /** The places that a property gives a value, also by way of others. */
  const uses = (property: string, by: ReadonlyMap<string, readonly Link[]>): Place[] => {
    const all = new Set([property])
    for (const one of all) for (const { name } of by.get(one) ?? []) all.add(name)
    return [...all].flatMap(one => direct.get(one) ?? [])
  }
  for (const [property, all] of owned) {
    const text = (r: Reading) => r.rooted[property] ?? '', [narrow, wide, night] = all, called = spaced(property)
    const sorts = [...Map.groupBy(uses(property, makes), p => p.sort)].sort((a, b) => b[1].length - a[1].length).map(([sort]) => sort), named = AFTER.flatMap(([name, sort]) => (name.test(called) ? [sort] : []))
    const refused: string[] = [], likely = new Set<Sort>([...sorts, ...named, ...sortsOf(text(readings[1]), readings[1].comes), ...(makes.has(property) ? ['ratio' as const] : [])])
    const [found] = [...likely].flatMap(sort => { const { is, why } = tried(() => each(sort, text)); if (why !== undefined) refused.push(why); return is ? [{ sort, course: courseOf(is) }] : [] })
    // The browser gives no text where one that it is made of has none.
    if (!found?.course) { stay.push({ what: property, sort: found?.sort ?? sorts[0], why: found ? STEPPED : refused[0] ?? (text(readings[1]) ? UNTOLD : MISSING) }); continue }
    made.push({
      sort: found.sort, ...found.course, own: property, by: narrow && narrow === wide ? [wide, ...(night ? [night] : [])] : [],
      places: direct.get(property) ?? [], worn: uses(property, says).flatMap(p => worn.get(p) ?? []),
    })
  }
  return { made, stay }
}

const passesOn = (one: Statement | undefined): boolean => { const [first, more] = one?.declaration.terms ?? []; return !more && first?.kind === 'word' && /^(?:inherit|unset)$/i.test(first.text) }

/** Whether an element takes this from the one around it. Lines are spaced by the size of their words. */
function follows(inner: Wearer, outer: Wearer, property: string): boolean {
  const one = inner.styles[property], other = outer.styles[property]
  if (property !== 'line-height' || one === other) return one === other
  const lead = (w: Wearer) => parseFloat(w.styles['line-height'] ?? '') / parseFloat(w.styles['font-size'] ?? '')
  return Math.abs(lead(inner) - lead(outer)) < 0.01
}
