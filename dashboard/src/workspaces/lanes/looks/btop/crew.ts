/**
 * Who stands where: the most burdened huge, who works in the wall of gauges, who rests beside the flow that reaches
 * it, and everybody else asleep.
 *
 * Each of these is a list of places. A Keeper keeps its place in its list, and one that changes lists moves nobody.
 */

import { byWork, hold, placesOf, type Places } from '../kit/places'
import { MUCH_BACKLOG, type SceneFlow, type SceneKeeper } from '../scene'
import type { Reach } from './reach'

type Line = readonly (string | null)[]

export interface Crew {
  readonly big: Line
  readonly cells: Places
  /** Resting Keepers of the busiest flow. */
  readonly first: Line
  /** Resting Keepers of the other flows, and those who rest although work waits for them. */
  readonly others: Line
  readonly asleep: Line
}

/** How many places the wall has now. */
export interface Room { readonly cells: number; readonly first: number; readonly others: number }

const MOST_BIG = 3
/** A big Keeper stays big until its work falls under this. */
const STILL_MUCH = 15
/** Another one takes the place of the least of the big when it has this much more. */
const FAR_MORE = 1.25
/** So few at work can all be big. */
const FEW_AT_WORK = 3
const SPARE_BEDS = 3

const backlogOf = (keeper: SceneKeeper | undefined) => keeper?.backlog ?? 0
const works = (keeper: SceneKeeper) => keeper.activity === 'turning'

/** What is folded away is what matters least: first by the work that waits, then by what was delivered. */
const worthOf = (keeper: SceneKeeper | undefined, reached: readonly Reach[] | undefined) => backlogOf(keeper) * 1e6 + Math.max(0, ...(reached ?? []).map((r) => r.count ?? 0))

/** Everybody large, those a flow reaches first. A turn that starts or ends moves nobody. */
export function crewOfFew(keepers: readonly SceneKeeper[], reach: ReadonlyMap<string, readonly Reach[]>, order: readonly SceneFlow[], unix: number, held: Crew | null): Crew {
  const rank = (name: string) => { const at = order.findIndex((f) => f.id === reach.get(name)?.[0]?.flow.id); return at < 0 ? order.length : at }
  const names = [...keepers].sort((a, b) => rank(a.name) - rank(b.name) || byWork(a, b)).map((k) => k.name)
  return { big: hold(held?.big ?? [], names), cells: { at: [], ended: new Map(), sortedAt: unix }, first: [], others: [], asleep: [] }
}

function bigOnes(keepers: readonly SceneKeeper[], known: ReadonlyMap<string, SceneKeeper>, held: Line | null): Line {
  const busy = keepers.filter((k) => works(k) || backlogOf(k) > 0), few = busy.length <= FEW_AT_WORK
  const least = few ? 0 : MUCH_BACKLOG, stays = busy.length <= 2 * FEW_AT_WORK ? 0 : STILL_MUCH
  const place = held === null ? Array.from({ length: MOST_BIG }, () => null) : held
  const next: (string | null)[] = place.map((name) => busy.some((k) => k.name === name && (backlogOf(k) >= stays)) ? name : null)
  for (const keeper of busy.filter((k) => backlogOf(k) >= least && !next.includes(k.name)).sort(byWork)) {
    let at = next.indexOf(null)
    if (at < 0) {
      const loads = next.map((name) => name === null ? 0 : backlogOf(known.get(name))), lowest = Math.min(...loads)
      if (backlogOf(keeper) <= lowest * FAR_MORE) break
      at = loads.indexOf(lowest)
    }
    next[at] = keeper.name
  }
  return next
}

/** `room` is null when the wall is to be laid out anew: then the lists are as long as they need to be. */
export function crewOf(keepers: readonly SceneKeeper[], reach: ReadonlyMap<string, readonly Reach[]>, order: readonly SceneFlow[], unix: number, held: Crew | null, room: Room | null): Crew {
  const known = new Map(keepers.map((k) => [k.name, k])), rank = new Map(order.map((f, i) => [f.id, i]))
  const awake = (name: string) => (reach.get(name) ?? []).filter((r) => !r.silent)
  const rankOf = (name: string) => rank.get(awake(name)[0]?.flow.id ?? '') ?? order.length
  const countOf = (name: string) => awake(name)[0]?.count ?? 0

  const big = bigOnes(keepers, known, held?.big ?? null)
  const rest = keepers.filter((k) => !big.includes(k.name))
  // Who is reached by a flow comes first and gets the first column, next to the lines.
  const cells = placesOf(rest, unix, room === null ? null : held?.cells ?? null, {
    has: works, order: (a, b) => rankOf(a.name) - rankOf(b.name) || byWork(a, b),
  })
  const seated = new Set(room === null ? cells.at : cells.at.slice(0, room.cells))

  const idle = rest.filter((k) => !seated.has(k.name)), burdened = (name: string) => backlogOf(known.get(name)) > 0
  const byFlow = (a: string, b: string) => rankOf(a) - rankOf(b) || countOf(b) - countOf(a) || backlogOf(known.get(b)) - backlogOf(known.get(a)) || a.localeCompare(b)
  // Who sleeps goes on sleeping when a place beside a flow gets free: another one's turn moves nobody.
  const inBed = new Set(room === null ? [] : held?.asleep)
  const placed = idle.map((k) => k.name).filter((name) => burdened(name) || (awake(name).length > 0 && !inBed.has(name))).sort(byFlow)
  const isFirst = (name: string) => rankOf(name) === 0
  const line = (names: readonly string[], before: Line | undefined, most: number | undefined): Line => {
    if (room === null || before === undefined || most === undefined) return names
    const next = hold(before, names).slice(0, most)
    // Work that waits takes the place of somebody who has none.
    for (const name of names) {
      if (!burdened(name) || next.includes(name)) continue
      const loads = next.map((other) => other === null ? 0 : backlogOf(known.get(other))), least = Math.min(...loads)
      if (backlogOf(known.get(name)) > least * FAR_MORE) next[loads.indexOf(least)] = name
    }
    return next
  }
  const first = line(placed.filter(isFirst), held?.first, room?.first)
  const others = line(placed.filter((name) => !isFirst(name)), held?.others, room?.others)
  const standing = new Set([...first, ...others])
  const sleepers = idle.map((k) => k.name).filter((name) => !standing.has(name))
  const asleep = room === null || held === null ? [...sleepers, ...Array.from({ length: SPARE_BEDS }, () => null)] : hold(held.asleep, sleepers)
  return { big, cells, first, others, asleep }
}

/** Cuts the lists to the places the new wall has. Work that waits and many deliveries come before the rest. */
export function fitCrew(crew: Crew, keepers: readonly SceneKeeper[], reach: ReadonlyMap<string, readonly Reach[]>, room: Room): Crew {
  const known = new Map(keepers.map((k) => [k.name, k]))
  const worth = (name: string) => worthOf(known.get(name), reach.get(name))
  const cut = (line: Line, most: number): Line => {
    const names = line.flatMap((name) => name ?? []), kept = new Set([...names].sort((a, b) => worth(b) - worth(a)).slice(0, most))
    const stays = names.filter((name) => kept.has(name))
    return [...stays, ...Array.from({ length: Math.max(0, most - stays.length) }, () => null)]
  }
  const first = cut(crew.first, room.first), others = cut(crew.others, room.others)
  const cells = { ...crew.cells, at: [...crew.cells.at.slice(0, room.cells), ...Array.from({ length: Math.max(0, room.cells - crew.cells.at.length) }, () => null)] }
  const kept = new Set([...first, ...others, ...cells.at, ...crew.big])
  const left = [...crew.cells.at, ...crew.first, ...crew.others].flatMap((name) => name === null || kept.has(name) ? [] : [name])
  return { ...crew, cells, first, others, asleep: [...left, ...crew.asleep] }
}
