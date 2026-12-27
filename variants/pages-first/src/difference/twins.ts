// Which page of one sheet is which of the other, and what was done to the
// pages themselves: which are new or gone, and which stand elsewhere. A sheet
// that names no pages is one.
import { few } from '../few.ts'
import { sizeOf } from '../frames.ts'
import { firstOf, pageIn } from '../page-name.ts'
import type { Remembered } from '../remember.ts'
import type { Finding } from './finding.ts'
import { PAGE } from './keys.ts'
import type { Marks } from './laid.ts'
import { moved } from './order.ts'

/** Two drawings of a page at one size. */
export interface Twin { readonly was: Remembered; readonly is: Remembered }
export interface Twins {
  /** For each page that is in both, its drawings at the sizes that both have. */
  readonly pages: readonly (readonly Twin[])[]
  /** A line for all pages that are new, one for those that are gone, and one for those that stand elsewhere. */
  readonly turned: readonly PageChange[]
}
export interface PageChange extends Pick<Finding, 'key'> {
  readonly say: string
  /** What was written instead perhaps. */
  readonly or: readonly string[]
}

type Name = string | undefined
const namesOf = ([one]: readonly Remembered[]): readonly Name[] => (one?.among.length ? one.among : [undefined])
const drawnOf = (all: readonly Remembered[], page: Name) => new Map(all.filter(({ frame }) => frame.page === page).map(one => [sizeOf(one.frame), one]))
const themselves = (names: readonly Name[]) => names.flatMap(name => name ?? [])

export function twins(before: readonly Remembered[], after: readonly Remembered[], marks: Marks | undefined): Twins {
  const old = namesOf(before), now = namesOf(after), came = new Map(marks?.map(([b, a]) => [a, b])), went = new Map(marks)
  const twin = new Map(now.filter(name => old.includes(name)).map((name): [Name, Name] => [name, name])), open = new Set(old.filter(name => !twin.has(name)))
  const take = (name: Name, was: Name) => { if (!twin.has(name) && open.delete(was)) twin.set(name, was) }
  // Under another name a page is still the element that holds it.
  for (const name of themselves(now)) { const mark = came.get(firstOf(name)); if (mark !== undefined) take(name, pageIn(mark)) }
  // The page of a sheet that names none has no element of its own. It is taken for the first one.
  if (!twin.size && (old[0] === undefined || now[0] === undefined)) take(now[0], old[0])

  const pages = [...twin].map(([name, was]) => { const drawn = drawnOf(before, was); return [...drawnOf(after, name)].flatMap(([size, is]): Twin[] => { const then = drawn.get(size); return then ? [{ was: then, is }] : [] }) })
  // That there is a page at all now is told of the first one.
  if ([...before, ...after].some(one => one.specimen)) return { pages, turned: [] }
  const fresh = themselves(now.filter(name => !twin.has(name))), gone = themselves([...open]), typed = marks ? [] : [PAGE]
  const kept = now.filter(name => twin.has(name)), places = kept.map(name => old.indexOf(twin.get(name))), left = moved(places, kept.map(() => 1)), strays = kept.filter((_, i) => left.has(i))
  const passed = kept.filter((_, j) => !left.has(j) && [...left].some(i => (j < i) !== (places[j]! < places[i]!)))
  const [first] = strays, ahead = first === undefined ? undefined : now[now.indexOf(first) - 1]
  const told = (names: readonly string[], say: (many: boolean) => string, key: (name: string) => string, or: readonly string[] = []): PageChange[] =>
    (names[0] === undefined ? [] : [{ key: key(names[0]), say: `the page${names.length > 1 ? 's' : ''} ${few(names)} ${say(names.length > 1)}`, or: [...typed, ...or] }])
  return { pages: pages.filter(all => all.length), turned: [
    ...told(fresh, many => (many ? 'are new' : 'is new'), firstOf),
    ...told(gone, many => (many ? 'are gone' : 'is gone'), name => went.get(firstOf(name)) ?? `was ${firstOf(name)}`),
    ...told(themselves(strays), many => (many ? 'stand elsewhere among the others now' : ahead === undefined ? 'comes first now' : `comes after ${ahead} now`), firstOf, themselves([...strays, ...passed]).map(firstOf)),
  ] }
}
