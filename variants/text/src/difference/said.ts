// What can be read in an element, with the words of the elements in it, and who
// said that before. Words that only went into another element, such as a line
// of a title that got a `span` of its own, are neither gone nor new.
import type { Remembered } from '../remember.ts'
import type { Laid, One, Thing } from './laid.ts'

/** Stands between the words of two boxes, as `eyes/said.ts` writes them. */
const APART = '\n'
const isLetter = (sign: string | undefined): boolean => sign !== ' ' && sign !== APART

/** All that can be read in an element that is drawn. */
export const textIn = ({ worn: { text } }: Remembered, { look: { holds } }: One): string => (holds ? text.slice(...holds).trim() : '')

/** Whether two texts say the same. Nobody sees whether a space stands where a box ends. */
export function alike(one: string, other: string): boolean {
  let i = 0, j = 0
  while (i < one.length || j < other.length) {
    if (one[i] === other[j]) { i++; j++ }
    else if (one[i] === APART) { i++; if (other[j] === ' ') j++ }
    else if (other[j] === APART) { j++; if (one[i] === ' ') i++ }
    else return false
  }
  return true
}

/** Two texts without the boxes that say the same at both ends. */
export function apart(one: string, other: string): readonly [one: string, other: string] {
  const [a, b] = [one.split(APART), other.split(APART)], most = Math.min(a.length, b.length)
  let start = 0, end = 0
  while (start < most && a[start] === b[start]) start++
  while (end < most - start && a.at(-1 - end) === b.at(-1 - end)) end++
  const left = (all: readonly string[]) => all.slice(start, all.length - end).join(' ')
  return [left(a), left(b)]
}

/** Who said the words before that an element says itself now. Nobody knows where what holds it says something else than it did. */
export function sayers({ before, after, things, text: { holder, inside } }: Laid): (thing: Thing) => One | undefined {
  const olds = new Map(things.flatMap(({ was }) => (was ? [[was.mark, was] as const] : [])))
  const spans = Object.entries(before.worn.looks).flatMap(([mark, { holds }]) => (holds ? [{ mark, from: holds[0], to: holds[1] }] : []))
  const [had, has] = [before.worn.text, after.worn.text], kept = new Map<Thing, boolean>()
  const says = (t: Thing, was: One, is: One): boolean => { const same = kept.get(t) ?? alike(textIn(before, was), textIn(after, is)); kept.set(t, same); return same }
  return thing => {
    let around: Thing | undefined = thing
    while (around && !(around.was && around.is)) around = holder(around, 'is')
    const { was, is } = around ?? {}, then = was?.look.holds, now = is?.look.holds, own = thing.is?.look.holds
    if (!around || !was || !is || !then || !now || !own || !says(around, was, is)) return undefined
    const next = (at: number): number => { while (at < own[1] && !isLetter(has[at])) at++; return at }
    let first = next(own[0])
    for (const c of inside(thing)) { const held = c.is?.look.holds; if (held && held[0] <= first && first < held[1]) first = next(held[1]) }
    // As many letters stand before it in what holds both as stood before it then.
    let left = 0, at = then[0]
    for (let i = now[0]; i < first; i++) if (isLetter(has[i])) left++
    while (at < then[1] && !(isLetter(had[at]) && !left--)) at++
    if (first === own[1] || at === then[1]) return undefined
    // They stand in the order of the page, so the last one of them holds no other.
    const sayer = spans.findLast(({ from, to }) => from <= at && at < to)
    return sayer && olds.get(sayer.mark)
  }
}
