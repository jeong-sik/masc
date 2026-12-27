// By what one drawing stands on the skeleton of another, in words: the largest
// words, and then the largest things that stand at the same places in both.
// What is said of the two is said in their order, so that nobody has to name
// them: "716px and 805px wide (e11 and e12)".
import { px, quoted } from '../difference/say.ts'
import type { Pair, Titles } from './skeleton.ts'
import type { Rect, Thing, Things } from './things.ts'

/** So many parts of a reason are read, and they are made of so many pairs. */
const NAMED = 3, LOOKED_AT = 6
/** So many px off is the same place to the eye, and so many the same size. */
const EXACTLY = 8, SAME = 2
const WHOLE_WIDTH = 0.95, SAID = 24

const holds = (one: Rect, other: Rect): boolean =>
  other.x >= one.x - SAME && other.y >= one.y - SAME && other.x + other.w <= one.x + one.w + SAME && other.y + other.h <= one.y + one.h + SAME
/** What is around nearly everything says nothing of how a page is built. */
const NEARLY_ALL = 0.7
const isAround = (thing: Thing, { all, weight }: Things): boolean =>
  all.reduce((sum, t) => sum + (t !== thing && holds(thing.at, t.at) ? t.weight : 0), 0) >= NEARLY_ALL * (weight - thing.weight)

/** The heaviest pairs, of which none stands in another. */
function largest(one: Things, other: Things, pairs: readonly Pair[], titles: Titles | undefined): readonly Pair[] {
  const kept: Pair[] = [], nested = (a: Thing, b: Thing) => holds(a.at, b.at) || holds(b.at, a.at)
  for (const p of pairs) {
    if (kept.length === LOOKED_AT) break
    if (p.one === titles?.one || p.other === titles?.other || isAround(p.one, one) || isAround(p.other, other)) continue
    if (!kept.some(k => nested(k.one, p.one) || nested(k.other, p.other))) kept.push(p)
  }
  return kept
}

/** Boxes of one width are told together, and so are pictures and words. */
function grouped(pairs: readonly Pair[]): readonly (readonly [Pair, ...Pair[]])[] {
  const groups: [Pair, ...Pair[]][] = [], near = (a: Thing, b: Thing) => Math.abs(a.at.w - b.at.w) <= SAME
  for (const p of pairs) {
    const like = groups.find(([g]) => (p.one.letters ? g.one.letters : g.one.kind === p.one.kind && near(g.one, p.one) && near(g.other, p.other)))
    if (like) like.push(p); else groups.push([p])
  }
  return groups
}

const both = (one: string, other: string): string => (one === other ? one : `${one} and ${other}`)
const sizes = (one: number, other: number): string => (Math.abs(one - other) <= SAME ? `${px(other)}px` : `${px(one)}px and ${px(other)}px`)
const marks = ({ one, other }: Pick<Pair, 'one' | 'other'>): string => `(${both(one.mark, other.mark)})`
const said = ({ one, other }: Pick<Pair, 'one' | 'other'>): string => both(quoted(one.letters?.says ?? '', SAID), quoted(other.letters?.says ?? '', SAID))
const COUNTS = ['one', 'two', 'three', 'four', 'five', 'six']
const many = (n: number): string => COUNTS[n - 1] ?? String(n)
const isBeside = ({ at: a }: Thing, { at: b }: Thing): boolean =>
  (a.x + a.w <= b.x + SAME || b.x + b.w <= a.x + SAME) && Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y) >= Math.min(a.h, b.h) / 2

export function because(one: Things, other: Things, pairs: readonly Pair[], titles: Titles | undefined): string {
  const parts: string[] = []
  if (titles) {
    const exactly = titles.across * one.width <= EXACTLY && titles.down * one.screen <= EXACTLY
    parts.push(`the largest words at ${exactly ? '' : 'nearly '}the same place, ${said(titles)}, ${sizes(titles.one.letters.size, titles.other.letters.size)} ${marks(titles)}`)
  }
  let last: Pair | undefined
  for (const [p, ...more] of grouped(largest(one, other, pairs, titles)).slice(0, NAMED - parts.length)) {
    if (p.one.letters) { parts.push(`the words ${said(p)} ${more.length ? `and ${many(more.length)} more` : marks(p)}`); continue }
    const band = p.one.seen.w >= WHOLE_WIDTH && p.other.seen.w >= WHOLE_WIDTH, what = p.one.kind === 'picture' ? 'picture' : band ? 'band' : 'box'
    const wide = band ? 'over the whole width' : `${sizes(p.one.at.w, p.other.at.w)} wide`
    if (more.length) parts.push(`${many(more.length + 1)} ${what === 'box' ? 'boxes' : `${what}s`} ${wide}`)
    else {
      const next = last && isBeside(last.one, p.one) && isBeside(last.other, p.other)
      parts.push(`${next ? 'beside it ' : ''}a ${what} ${wide}${band ? `, ${sizes(p.one.at.h, p.other.at.h)} high` : ''} ${marks(p)}`)
    }
    last = p
  }
  return parts.join('; ')
}
