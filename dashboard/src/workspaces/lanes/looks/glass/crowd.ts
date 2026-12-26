/** The Keepers who have no row, asleep under the rows, where there is room for their faces. */

import { hold } from '../kit/places'
import type { SceneKeeper } from '../scene'
import type { Rect } from './window'

export interface Sleeping {
  readonly keeper: string
  /** Middle of the face. */
  readonly x: number
  readonly y: number
}

export interface Crowd {
  readonly faces: readonly Sleeping[]
  /** From one face to the next. A hand finds a face everywhere in it. */
  readonly pitch: { readonly x: number; readonly y: number }
  readonly size: number
  /** Whether the names have room under the faces. */
  readonly named: boolean
}

export interface HeldCrowd { readonly at: readonly (string | null)[]; readonly columns: number; readonly room: Rect }

/** Faces smaller than this say less than the flames do. */
const SMALLEST = 32
const LARGEST = 104
const NAMED = 74
/** A name under a face needs more width than the face. */
const WIDE = 1.12

function columnsFor(count: number, { w, h }: Rect): number {
  let best = 1, size = 0
  for (let columns = 1; columns <= count; columns++) {
    const side = Math.min(w / columns / WIDE, h / Math.ceil(count / columns), LARGEST)
    if (side > size) { size = side; best = columns }
  }
  return best
}

/** `room` is what the rows leave free. */
export function crowdIn(keepers: readonly SceneKeeper[], seated: ReadonlySet<string>, room: Rect, held: HeldCrowd | null): { readonly crowd: Crowd | null; readonly held: HeldCrowd | null } {
  const names = keepers.flatMap((k) => seated.has(k.name) ? [] : [k.name])
  if (names.length === 0 || room.h < SMALLEST) return { crowd: null, held: null }
  const same = held !== null && held.room.w === room.w && Math.abs(held.room.h - room.h) < 1
  const at = same ? hold(held.at, names) : names
  const columns = same ? held.columns : columnsFor(at.length, room), lines = Math.ceil(at.length / columns)
  const side = Math.min(room.w / columns / WIDE, room.h / lines, LARGEST), named = side >= NAMED
  if (side < SMALLEST) return { crowd: null, held: null }
  const pitch = { x: side * WIDE, y: side }
  const faces = at.flatMap((keeper, i): Sleeping[] => keeper === null ? [] : [{
    keeper, x: room.x + (i % columns + 0.5) * pitch.x, y: room.y + (Math.floor(i / columns) + 0.5) * pitch.y - (named ? 9 : 0),
  }])
  return { crowd: { faces, pitch, size: side - (named ? 24 : 4), named }, held: { at, columns, room } }
}
