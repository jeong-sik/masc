// Holds a page against itself as it was before its values had names, and says
// what came of it.
import type { Pixels } from '../eyes/png.ts'
import type { Shown } from './drawn.ts'
import { listed, tell, type Told } from './told.ts'
import type { Wearer } from './won.ts'

/** Colours are rounded once more on the way, and nobody sees a point that is off by so little. */
const UNSEEN = 3
/** The points that differ in the rows that both pictures have, by how much of 255 at most, and from which row to which somebody can see it. */
interface Apart { readonly points: number; readonly most: number; readonly of: number; readonly from: number; readonly to: number }

function apart(a: Pixels, b: Pixels): Apart {
  const of = a.width * Math.min(a.height, b.height)
  let points = 0, most = 0, from = Infinity, to = 0
  for (let i = 0; i < of; i++) {
    let by = 0
    for (let c = 0; c < 3; c++) by = Math.max(by, Math.abs((a.data[i * a.channels + c] ?? 0) - (b.data[i * b.channels + c] ?? 0)))
    if (by) { points++; most = Math.max(most, by) }
    if (by > UNSEEN) { const row = Math.floor(i / a.width); from = Math.min(from, row); to = row + 1 }
  }
  return { points, most, of, from, to }
}

export interface Held {
  /** Where the page was drawn again, and whether it is the same there. */
  readonly say: string
  /** What somebody can see, and what nobody can. */
  readonly far: readonly Told[]
  readonly near: readonly Told[]
}

export function heldAgainst(before: readonly Shown[], after: readonly Shown[]): Held {
  const all = before.map(({ at, height: was, pixels }, i) => {
    const again = after[i]
    // To pass over it would say that the page is the same there.
    if (again?.at !== at) throw new Error(`the page was not drawn again at ${at}`)
    return { at, was, is: again.height, ...apart(pixels, again.pixels) }
  })
  const grown = all.filter(({ was, is }) => was !== is), seen = all.filter(({ most }) => most > UNSEEN), least = Math.max(0, ...all.filter(({ most }) => most <= UNSEEN).map(({ most }) => most))
  const on = (some: typeof all) => listed(some.map(({ at }) => at)), others = all.filter(one => grown.includes(one) || seen.includes(one))
  return {
    say: `The page was drawn again with these names in it at ${on(all)}. ${others.length ? `It is another picture at ${on(others)}, so look at it there before you go on from it.` : 'It is the same picture.'}`,
    far: [
      ...grown.map(({ at, was, is }) => tell(`the page at ${at}`, 'approximated', `It is ${is}px tall, and was ${was}px.`)),
      ...seen.map(({ at, points, of, most, from, to }) => tell(`the picture at ${at}`, 'approximated', `${points} of ${of} points differ from the original, by ${most} of 255 at most. What can be seen of it lies between ${from}px and ${to}px from the top.`)),
    ],
    near: least ? [tell('the picture', 'approximated', `Colours are rounded once more on the way, so some points differ from the original by ${least} of 255.`)] : [],
  }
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
