/**
 * Which Keepers have a row, and which row.
 *
 * A Keeper keeps its row while it works or work waits for it, and a while longer, so that a list of sixty who start
 * and end turns all the time stands still. Who comes takes an empty row. Nobody else moves.
 */

import { byWork, whoStays } from '../kit/places'
import { MUCH_BACKLOG, type SceneKeeper } from '../scene'
import type { Rect } from './window'

/** A large row is given at `MUCH_BACKLOG` and taken back under this. */
const STILL_MUCH = 15
/** So many are large whatever it costs, and so many more while everybody else still has a row. */
const SURELY_LARGE = 3
const MOST_LARGE = 5
/** Seconds between two sortings of a list that has thinned out. */
const TIDY_EVERY = 600

export interface Seats {
  readonly large: readonly string[]
  /** Null is a row nobody has now. */
  readonly small: readonly (string | null)[]
  readonly columns: 1 | 2
  /** Keepers with work and without a row, because there are too many. */
  readonly choir: readonly string[]
  /** When the work of a Keeper that still has its row ended. */
  readonly ended: ReadonlyMap<string, number>
  readonly tidiedAt: number
  readonly room: { readonly w: number; readonly h: number }
}

const LARGE_ROW = 92
const LARGE_ROW_LOW = 76
const ONE_COLUMN_ROW = 38
const TWO_COLUMN_ROW = 40
/** Few Keepers get large faces. */
const HIGHEST_ROW = 84
/** In so small a workspace everybody has a row, and there is room for very large ones. */
const EVERYBODY = 8
const HIGHEST_OF_FEW = 168
/** A row of one column is drawn large from this height on. */
const LARGE_FROM = 76
/** Who has no row takes one from somebody whose work is less than this part of theirs. */
const CLEARLY_LESS = 0.8
/** Empty rows kept ready where there are two columns, so that the next few who come move nobody. */
const SPARE = 5

export const largeRow = (columns: 1 | 2, height: number): number => columns === 2 && height < 800 ? LARGE_ROW_LOW : LARGE_ROW

const smallRoom = (large: number, columns: 1 | 2, height: number): number => height - large * largeRow(columns, height)

function capacity(large: number, columns: 1 | 2, height: number): number {
  const room = smallRoom(large, columns, height)
  // The second column stands half a row lower, so that light can pass between two rows of the first.
  return columns === 1 ? Math.floor(room / ONE_COLUMN_ROW) : 2 * Math.floor((room - TWO_COLUMN_ROW / 2) / TWO_COLUMN_ROW)
}

/** `fed` are the Keepers that light reaches: they stand in the first column, where it need not pass anybody. */
export function seat(keepers: readonly SceneKeeper[], fed: ReadonlySet<string>, unix: number, room: Seats['room'], held: Seats | null): Seats {
  const known = new Map(keepers.map((k) => [k.name, k]))
  const seated = held === null ? [] : [...held.large, ...held.small.filter((name) => name !== null), ...held.choir]
  const { here, ended } = whoStays(keepers, seated, held?.ended ?? new Map(), unix, keepers.length <= EVERYBODY ? () => true : undefined)
  const names = new Set(here.map((k) => k.name))

  const backlog = (name: string) => known.get(name)?.backlog ?? 0
  const wasLarge = new Set(held?.large ?? [])
  // Whoever is large stays so until somebody else has clearly more.
  const weight = (k: SceneKeeper) => (k.backlog ?? 0) / (wasLarge.has(k.name) ? CLEARLY_LESS : 1)
  const much = here
    .filter((k) => backlog(k.name) >= (wasLarge.has(k.name) ? STILL_MUCH : MUCH_BACKLOG))
    .sort((a, b) => weight(b) - weight(a) || byWork(a, b))
    .slice(0, MOST_LARGE)
  while (much.length > SURELY_LARGE && here.length - much.length + SPARE > capacity(much.length, 2, room.h)) much.pop()
  const large = much.map((k) => k.name)
  // Large rows do not trade places while the amounts beside them grow and shrink.
  const kept = held?.large.filter((name) => large.includes(name)) ?? []
  const largeNow = held === null ? large : [...kept, ...large.filter((name) => !wasLarge.has(name))]

  const others = here.filter((k) => !largeNow.includes(k.name))
  const sameRoom = held !== null && held.room.w === room.w && held.room.h === room.h
  const empty = held === null ? 0 : held.small.filter((name) => name === null || !names.has(name)).length
  const thin = held !== null && empty * 3 > held.small.length && held.small.length > 6 && unix - held.tidiedAt >= TIDY_EVERY
  const single = capacity(largeNow.length, 1, room.h)
  const columns: 1 | 2 = others.length > single || (sameRoom && !thin && held.columns === 2) ? 2 : 1
  const most = capacity(largeNow.length, columns, room.h)
  const { waiting, choir } = share(others, most, new Set(held?.small.filter((name) => name !== null)))
  const last = choir.length > 0 ? most - 1 : most

  if (!sameRoom || thin || held.columns !== columns || held.small.length > most) {
    const sorted = [...waiting].sort(byWork)
    const size = Math.min(most, columns === 1 ? Math.min(waiting.length + 2, single) : waiting.length + SPARE)
    const small = columns === 1 ? sorted.map((k) => k.name) : twoColumns(sorted, fed, Math.ceil(size / 2) * 2)
    return { small: within([...small, ...Array.from({ length: Math.max(0, size - small.length) }, () => null)], last), choir, large: largeNow, columns, ended, tidiedAt: unix, room }
  }
  const stays = new Set(waiting.map((k) => k.name))
  const small: (string | null)[] = within(held.small.map((name) => name !== null && stays.has(name) ? name : null), last)
  for (const keeper of waiting) {
    if (small.includes(keeper.name)) continue
    const wished = small.findIndex((name, i) => name === null && (columns === 1 || (i % 2 === 0) === fed.has(keeper.name)))
    const free = wished >= 0 ? wished : small.indexOf(null)
    if (free < 0) small.push(keeper.name, ...Array.from({ length: Math.max(0, Math.min(columns === 1 ? 2 : SPARE, last - small.length - 1)) }, () => null))
    else small[free] = keeper.name
  }
  return { small, choir, large: largeNow, columns, ended, tidiedAt: held.tidiedAt, room }
}

/** Even places are the first column, odd ones the second. Who gets no light fills both to the same height. */
function twoColumns(sorted: readonly SceneKeeper[], fed: ReadonlySet<string>, size: number): (string | null)[] {
  const half = Math.ceil(Math.max(size, sorted.length) / 2), first: string[] = [], second: string[] = []
  for (const keeper of sorted) if (fed.has(keeper.name)) (first.length < half ? first : second).push(keeper.name)
  for (const keeper of sorted) if (!fed.has(keeper.name)) (first.length < second.length ? first : second).push(keeper.name)
  return Array.from({ length: half * 2 }, (_, i) => (i % 2 === 0 ? first : second)[Math.floor(i / 2)] ?? null)
}

/** The first `count` places. Who sat behind them takes a free one among them. */
function within(small: readonly (string | null)[], count: number): (string | null)[] {
  const over = small.slice(count).filter((name) => name !== null)
  return small.slice(0, count).map((name) => name ?? over.shift() ?? null)
}

/**
 * Who has a row when there are more than rows: those with the most work. The last row is then left to the others.
 * Who sits there already stays until somebody without a row has clearly more.
 */
function share(others: readonly SceneKeeper[], most: number, seated: ReadonlySet<string>): { readonly waiting: readonly SceneKeeper[]; readonly choir: readonly string[] } {
  if (others.length <= most) return { waiting: others, choir: [] }
  const weight = (k: SceneKeeper) => (k.backlog ?? 0) / (seated.has(k.name) ? CLEARLY_LESS : 1)
  const works = (k: SceneKeeper) => k.activity === 'turning' ? 1 : 0
  const ranked = [...others].sort((a, b) => weight(b) - weight(a) || Number(seated.has(b.name)) - Number(seated.has(a.name)) || works(b) - works(a) || byWork(a, b))
  const rows = new Set(ranked.slice(0, most - 1).map((k) => k.name))
  return { waiting: others.filter((k) => rows.has(k.name)), choir: ranked.slice(most - 1).sort(byWork).map((k) => k.name) }
}

export interface Row extends Rect {
  /** Null for the choir and for a row nobody has. */
  readonly keeper: string | null
  readonly choir: readonly string[]
  readonly large: boolean
  /** Whether light has to pass a row of the first column to get here. */
  readonly second: boolean
  readonly cy: number
  /** Diameter of the face. */
  readonly face: number
}

export function rowsOf(seats: Seats, room: Rect): Row[] {
  const { columns } = seats
  const high = largeRow(columns, room.h)
  const rows: Row[] = seats.large.map((keeper, i) => ({
    keeper, choir: [], large: true, second: false, x: room.x, y: room.y + i * high, w: room.w, h: high, cy: room.y + (i + 0.5) * high, face: high - 8,
  }))
  const top = room.y + seats.large.length * high, left = room.h - seats.large.length * high
  const places = seats.small.length + (seats.choir.length > 0 ? 1 : 0)
  const lines = Math.max(1, Math.ceil(places / columns))
  const h = Math.min(places <= EVERYBODY ? HIGHEST_OF_FEW : HIGHEST_ROW, left / (columns === 1 ? lines : lines + 0.5)), spacious = columns === 1 && h >= LARGE_FROM
  const gap = 18, w = columns === 1 ? room.w : (room.w - gap) / 2
  for (let i = 0; i < places; i++) {
    const column = columns === 1 ? 0 : i % 2, line = columns === 1 ? i : Math.floor(i / 2)
    const y = top + (line + column / 2) * h
    rows.push({
      keeper: seats.small[i] ?? null, choir: i === seats.small.length ? seats.choir : [], large: spacious, second: column === 1,
      x: room.x + column * (w + gap), y, w, h, cy: y + h / 2, face: spacious ? Math.min(116, h - 8) : Math.min(66, h - (columns === 1 ? 0 : 2)),
    })
  }
  return rows
}
