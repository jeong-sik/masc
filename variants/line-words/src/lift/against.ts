// Holds a page against itself as it was before its values had names.
import type { Pixels } from '../eyes/png.ts'
import type { Wearer } from './won.ts'

/** How two pictures differ: the points that do, and by how much of 255 at most. */
export interface Apart { readonly points: number; readonly most: number; readonly of: number }

export function apart(a: Pixels, b: Pixels): Apart {
  const of = a.width * a.height
  if (a.width !== b.width || a.height !== b.height) return { points: Math.max(of, b.width * b.height), most: 255, of }
  let points = 0, most = 0
  for (let i = 0, k = 0; i < a.data.length; i += a.channels, k += b.channels) {
    let by = 0
    for (let c = 0; c < 3; c++) by = Math.max(by, Math.abs((a.data[i + c] ?? 0) - (b.data[k + c] ?? 0)))
    if (by) { points++; most = Math.max(most, by) }
  }
  return { points, most, of }
}

const NUMBER = /-?\d+(?:\.\d+)?(?:e-?\d+)?/g
/** A browser lays out in steps of a 64th of a pixel. */
const NEAR = 0.02
function alike(a: string, b: string): boolean {
  if (a === b) return true
  const one = a.match(NUMBER) ?? [], other = b.match(NUMBER) ?? []
  return a.replace(NUMBER, '#') === b.replace(NUMBER, '#') && one.every((n, i) => Math.abs(Number(n) - Number(other[i])) < NEAR)
}

/** What an element was told to wear, and does no longer wear: the property, and the element as it was. */
export interface Change { readonly was: Wearer; readonly property: string }

export const changesOf = (before: ReadonlyMap<string, Wearer>, after: ReadonlyMap<string, Wearer>): Change[] =>
  [...before.values()].flatMap(was => Object.entries(was.styles).flatMap(([property, style]) => (alike(style, after.get(was.id)?.styles[property] ?? '') ? [] : [{ was, property }])))
