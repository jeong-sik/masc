// The values that the style sheets of a page write out, and what each is on
// every screen. A size and the one that a narrow screen has in its place are one
// decision, where all that wears the one wears the other there.
import type { Value } from '../expression.ts'
import type { Stays } from './choices.ts'
import { courseOf, type Gone } from './course.ts'
import type { Place, Statement } from './places.ts'
import { byDay, everyOne, type Reading, type Readings } from './readings.ts'
import { isDecision, tried, valueOf } from './value.ts'
import { givenBy } from './wearing.ts'

/** The places that give one property to an element, on each screen. */
type Way = readonly (Place | undefined)[]

export function writtenOut(said: readonly Statement[], readings: Readings, stay: Stays[]): ReadonlyMap<Place, Gone> {
  const day = byDay(readings), widths = day.map(r => r.width), all = everyOne(readings), values = new Map<Place, readonly Value[]>()
  for (const { places } of said) for (const place of places) {
    // What is made of names follows them already.
    if (place.names.length) continue
    const { is = [], why } = tried(() => all.flatMap(r => valueOf(place.sort, place.text, r.comes) ?? []))
    if (why !== undefined) stay.push({ what: place.text, sort: place.sort, why })
    else if (is.length === all.length && is.every(value => isDecision(place.sort, value))) values.set(place, is)
  }
  // The colour of a shadow goes with it.
  for (const { places } of said) for (const { from, to } of places.filter(p => p.sort === 'shadow' && values.has(p))) for (const other of places) if (other.sort === 'colour' && other.from >= from && other.to <= to) values.delete(other)

  const courses = new Map<Place, Gone>(), ways = waysOf(said, all.map(r => r.wearers), values)
  const ran = (some: readonly Value[]) => courseOf(some.slice(0, day.length), widths, some[day.length])
  for (const some of kindred(values.keys(), ways)) {
    const goes = ways.filter(way => way.some(p => p && some.has(p))).map(way => way.flatMap((p, at) => (p ? values.get(p)?.[at] : undefined) ?? [])), [first, ...others] = goes
    const isOne = first?.length === all.length && others.every(other => JSON.stringify(other) === JSON.stringify(first)), together = isOne ? ran(first) : undefined
    if (together?.stairs) { const [place] = some; stay.push({ what: together.stairs, sort: place?.sort, why: together.why }); continue }
    for (const place of some) {
      const one = together?.is ? together : ran(values.get(place) ?? [])
      if (one.is) courses.set(place, one.is); else stay.push({ what: place.text, sort: place.sort, why: one.why })
    }
  }
  return courses
}

/** Every way that a property of an element goes over the screens, each once. */
function waysOf(said: readonly Statement[], screens: readonly Reading['wearers'][], known: ReadonlyMap<Place, unknown>): Way[] {
  const ways = new Map<string, (Place | undefined)[]>(), numbers = new Map([...known.keys()].map((place, i) => [place, i]))
  screens.forEach((wearers, at) => {
    for (const w of wearers.values()) for (const property of Object.keys(w.won)) {
      const [place, other] = givenBy(said, w, property), key = `${w.id} ${property}`
      if (!place || other || !known.has(place)) continue
      const way: (Place | undefined)[] = ways.get(key) ?? screens.map(() => undefined)
      way[at] = place
      ways.set(key, way)
    }
  })
  return [...new Map([...ways.values()].map(way => [way.map(p => p && numbers.get(p)).join(), way])).values()]
}

/** Places that stand in for each other on one way or another. */
function kindred(places: Iterable<Place>, ways: readonly Way[]): Set<ReadonlySet<Place>> {
  const kin = new Map<Place, ReadonlySet<Place>>([...places].map(p => [p, new Set([p])]))
  for (const way of ways) { const some = new Set(way.flatMap(p => (p ? [...kin.get(p) ?? []] : []))); for (const p of some) kin.set(p, some) }
  return new Set(kin.values())
}
