/**
 * Which Keepers have a place of their own, and which place.
 *
 * A Keeper keeps its place while it works or work waits for it, and a while longer. Who comes takes a free place, and
 * nobody else moves: sixty Keepers start and end turns all the time, and a list that sorted itself each time could not
 * be read.
 */

import { isPresent, MUCH_BACKLOG, type SceneKeeper } from '../scene'

/** Visual sizing only. A large queue keeps its space across small changes in the reported count. */
const KEEP_LARGE = 15
export function needsQueueSpace(keeper: SceneKeeper | null, alreadyLarge = false): boolean {
  return keeper?.backlog != null && keeper.backlog >= (alreadyLarge ? KEEP_LARGE : MUCH_BACKLOG)
}

/** How long a place stays with a Keeper after its last work. */
const LINGER_SEC = 120
/** Time between two sortings of places that have thinned out. */
const TIDY_EVERY_SEC = 600
/** Free places kept ready, so that the next who come move nobody. */
const SPARE = 2
/** So few places are never sorted again: there is nothing to gain. */
const FEW = 6

export interface Places {
  /** Null is a place nobody has now. */
  readonly at: readonly (string | null)[]
  /** When the work of those ended who still have their place. While somebody is in it, the clock alone changes the places. */
  readonly ended: ReadonlyMap<string, number>
  readonly sortedAt: number
}

export interface PlaceRules {
  /** Who has a place. Without it: who works, or has work waiting. */
  readonly has?: (keeper: SceneKeeper) => boolean
  /** Without it: most work first. */
  readonly order?: (a: SceneKeeper, b: SceneKeeper) => number
  /** The place a Keeper would like when it comes. It takes the free one nearest to it. */
  readonly wish?: (keeper: string) => number | null
  /** A hand holds something: nobody is sorted now. */
  readonly steady?: boolean
}

/** Most waiting work first, then the longest turn, then by name. */
export function byWork(a: SceneKeeper, b: SceneKeeper): number {
  return (b.backlog ?? 0) - (a.backlog ?? 0) || (a.turnStartedAt ?? Infinity) - (b.turnStartedAt ?? Infinity) || a.name.localeCompare(b.name)
}

/** Who has a place now: those with work, and for a while those of `seated` whose work ended. */
export function whoStays(
  keepers: readonly SceneKeeper[], seated: Iterable<string>, ended: ReadonlyMap<string, number>, unix: number, has: (keeper: SceneKeeper) => boolean = isPresent,
): { readonly here: readonly SceneKeeper[]; readonly ended: ReadonlyMap<string, number> } {
  const known = new Map(keepers.map((k) => [k.name, k])), still = new Map<string, number>()
  for (const name of seated) {
    const keeper = known.get(name)
    if (keeper === undefined || has(keeper)) continue
    const since = ended.get(name) ?? unix
    if (unix - since < LINGER_SEC) still.set(name, since)
  }
  return { here: keepers.filter((k) => has(k) || still.has(k.name)), ended: still }
}

/** Who stays keeps the place, who comes takes the free one nearest to the wish, else the first. More places are made only when none is free. */
export function hold(held: readonly (string | null)[], names: readonly string[], wish: PlaceRules['wish'] = () => null): (string | null)[] {
  const here = new Set(names)
  const next = held.map((name) => name !== null && here.has(name) ? name : null)
  for (const name of names) {
    if (next.includes(name)) continue
    const free = next.flatMap((other, i) => other === null ? [i] : []), wished = wish(name)
    const place = wished === null ? free[0] : free.reduce<number | undefined>((best, i) => best === undefined || Math.abs(i - wished) < Math.abs(best - wished) ? i : best, undefined)
    if (place === undefined) next.push(name)
    else next[place] = name
  }
  return next
}

/** `held` is the last answer. Null sorts everybody: at first, and when the look has another size or shape. */
export function placesOf(keepers: readonly SceneKeeper[], unix: number, held: Places | null, rules: PlaceRules = {}): Places {
  const { here, ended } = whoStays(keepers, held?.at.filter((name) => name !== null) ?? [], held?.ended ?? new Map(), unix, rules.has)
  const names = here.map((k) => k.name)
  const empty = held === null ? 0 : held.at.length - held.at.filter((name) => name !== null && names.includes(name)).length
  const thin = held !== null && held.at.length > FEW && empty * 3 > held.at.length && unix - held.sortedAt >= TIDY_EVERY_SEC
  if (held === null || (thin && rules.steady !== true)) {
    const sorted = [...here].sort(rules.order ?? byWork).map((k) => k.name)
    return { at: [...sorted, ...Array.from({ length: SPARE }, () => null)], ended, sortedAt: unix }
  }
  return { at: hold(held.at, names, rules.wish), ended, sortedAt: held.sortedAt }
}
