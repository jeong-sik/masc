// What is written once and shown elsewhere by its id: a symbol, a gradient, a
// pattern, a mask, a filter. When it was changed, each place that shows it
// looks otherwise, though nothing was written there.
import type { Shared } from '../eyes/worn.ts'
import type { Remembered } from '../remember.ts'
import type { Causes } from './causes.ts'
import { decides } from './dressed.ts'
import { PAGE } from './keys.ts'
import type { Laid, One, Thing } from './laid.ts'
import { listed } from './say.ts'
import type { Wrote } from './wrote.ts'

/** What of all that an element shows by an id is another one now. */
export interface Other {
  /** What became of that which was written otherwise, such as "with #one drawn otherwise", and what it hangs on. */
  readonly drawn?: { readonly text: string; readonly hangs: ReadonlySet<string> }
  /** What it hangs on that something is only painted otherwise. */
  readonly painted?: ReadonlySet<string>
}

type ById = ReadonlyMap<string, Shared>
const byId = ({ worn }: Remembered): ById => new Map(worn.shared.map(s => [s.id, s]))
/** The ids of all that an element shows, with what these show themselves. */
function shownIn({ look: { shows = [] } }: One, all: ById): ReadonlySet<string> {
  const ids = new Set(shows)
  for (const id of ids) for (const more of all.get(id)?.shows ?? []) ids.add(more)
  return ids
}

/** Answers for an element that is drawn in both drawings, and nothing where all that it shows is as it was. */
export function shared({ before, after, things }: Laid, causes: Causes, { key }: Wrote): (thing: Thing) => Other | undefined {
  const old = byId(before), now = byId(after)
  const then = new Map(things.flatMap(t => (t.was ? [[t.was.mark, t] as const] : []))), there = new Map(things.flatMap(t => (t.is ? [[t.is.mark, t] as const] : [])))
  const known = new Map<Thing, Other | undefined>()
  const find = (thing: Thing): Other | undefined => {
    const { was, is } = thing
    if (!was?.node || !is?.node || !(was.look.shows && is.look.shows)) return undefined
    const became = { 'drawn otherwise': [] as string[], gone: [] as string[], 'there now': [] as string[] }
    const hangs = new Set<string>(), painted = new Set<string>(), still = shownIn(is, now)
    let isPainted = false, borrows = false
    // What it shows on one side only is told where that was written.
    for (const id of shownIn(was, old)) if (still.has(id)) {
      const had = old.get(id), has = now.get(id), home = (has && there.get(has.home)) ?? (had && then.get(had.home))
      borrows ||= !!has?.borrows
      // What stands in the element itself is told with its own strokes.
      if (home === thing) continue
      // In a page typed anew nobody can say which element was the home of it.
      if (had?.is !== has?.is) { became[!has ? 'gone' : had ? 'drawn otherwise' : 'there now'].push(`#${id}`); hangs.add((home && key(home)) ?? PAGE) }
      else if (had?.paints !== has?.paints) { isPainted = true; if (home) for (const k of causes.handed(home, decides('paints'))) painted.add(k) }
    }
    if (borrows && was.look.colour !== is.look.colour) { isPainted = true; for (const k of causes.handed(thing, decides('color'))) painted.add(k) }
    const text = Object.entries(became).flatMap(([what, ids]) => (ids.length ? [`with ${listed(ids)} ${what}`] : [])).join(' and ')
    return text || isPainted ? { ...(text ? { drawn: { text, hangs } } : {}), ...(isPainted ? { painted } : {}) } : undefined
  }
  return thing => {
    if (!known.has(thing)) known.set(thing, find(thing))
    return known.get(thing)
  }
}
