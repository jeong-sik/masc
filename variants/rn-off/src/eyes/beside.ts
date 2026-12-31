// What stands beside what, where a look tells that nobody meant it: two
// columns that read as one line, a line that runs into the margin, a number
// alone in the digits of a column, and a line of the ground between two
// surfaces that nearly touch. All of it can be wanted, so it is told only
// where the rest of the page does otherwise.
import { inParts } from '../share.ts'
import { boundOf, type Check, MILLIONTHS, type Notes, type Sight } from './checks.ts'
import type { Lettered } from './ink.ts'
import type { Placed } from './nodes.ts'
import { few, goesOn } from './reading.ts'
import { alike } from './whose.ts'

const SAME = 1          // Sides that differ by no more are in line.
type Area = Lettered['ink']
type Box = Sight['facts']['boxes'][number]
const end = ({ x, w }: Pick<Area, 'x' | 'w'>) => x + w, foot = ({ y, h }: Pick<Area, 'y' | 'h'>) => y + h, tenth = (n: number) => Math.round(n * 10) / 10
const holds = (box: Area, it: Area) => box.x <= it.x + SAME && box.y <= it.y + SAME && end(box) >= end(it) - SAME && foot(box) >= foot(it) - SAME
const inLine = (one: number, other: number) => Math.abs(one - other) <= SAME
/** Its sides can be seen. */
const isSeen = (b: Box) => b.shadow || b.border.some(Boolean) || (b.fill !== null && (b.on === null || !alike(b.fill, b.on)))

const NEAR = 2          // In spaces between two words: with more between them nobody takes two columns for one.
interface Pair { readonly a: Lettered; readonly b: Lettered; readonly gap: number; readonly space: number }
/** Words that begin two columns and stand close in one row, while others hold the columns apart. */
function mergedIn(words: readonly Lettered[], { blocks, boxes }: Sight['facts']): Pair[] {
  const FEWEST = 2
  /** With what follows in the same row in letters of another kind, such as the unit of a price. */
  const endOf = ({ block, row }: Lettered) => blocks[block]!.rows[row]!.right
  const inRow = ({ ink: a }: Lettered, { ink: b }: Lettered) => Math.min(foot(a), foot(b)) - Math.max(a.y, b.y) >= Math.min(a.h, b.h) / 2
  const spaceOf = (a: Lettered, b: Lettered) => Math.max(a.space, b.space)
  return words.flatMap(a => words.filter(b => b.x >= endOf(a) - SAME && b.x < endOf(a) + NEAR * spaceOf(a, b) && b.block !== a.block && inRow(a, b)).flatMap(b => {
    // A price and its unit belong together, and so does whatever else stands so in this row alone.
    const others = words.filter(o => inLine(o.x, b.x) && !inRow(o, b)).flatMap(o => {
      const before = words.filter(l => inLine(l.x, a.x) && inRow(l, o) && endOf(l) <= o.x + SAME)
      return before.length ? [o.x - Math.max(...before.map(endOf))] : []
    })
    const space = spaceOf(a, b), isColumn = others.length >= FEWEST && others.some(far => far > NEAR * space)
    // A side that can be seen between them keeps them apart.
    return !isColumn || boxes.some(box => isSeen(box) && holds(box, a.ink) !== holds(box, b.ink)) ? [] : [{ a, b, gap: Math.max(0, b.x - endOf(a)), space }]
  }))
}

/** How wide the right margin is that a line runs into. Few lines are as long as their room, so the left side shows it: other things begin as far from there. */
function marginOf(own: Lettered, words: readonly Lettered[], { boxes, figures, width }: Sight['facts']): number | undefined {
  const KEEP = 3, starts = [...words.filter(l => l.block !== own.block), ...boxes.filter(isSeen), ...figures].map(o => o.x)
  return own.past.map(edge => width - edge).find(wide => starts.filter(x => inLine(x, wide)).length >= KEEP)
}
interface Past { readonly l: Lettered; readonly wide: number; readonly by: number }
/** The lines that run into the right margin. What leaves the screen is told as that. */
const pastIn = (words: readonly Lettered[], facts: Sight['facts']): Past[] => words.flatMap(l => {
  const wide = l.past.length ? marginOf(l, words, facts) : undefined, by = end(l.ink) - facts.width + (wide ?? 0)
  return wide === undefined || by > wide ? [] : [{ l, wide, by }]
})

/** Numbers that digits of one width pull apart, and that stand in no column, for which such digits are made. */
export function apartIn<T extends Pick<Lettered, 'x' | 'y' | 'w' | 'size' | 'digits'>>(words: readonly T[]): T[] {
  const NEXT = 4          // In sizes of the letters: what is further up or down is in another place.
  const isNext = (a: T, b: T) => a !== b && b.digits !== null && a.size === b.size && Math.abs(a.y - b.y) < NEXT * a.size && (inLine(a.x, b.x) || inLine(end(a), end(b)))
  return words.filter(l => l.digits === 'apart' && !words.some(o => isNext(l, o)))
}

type Marked = Pick<Placed, 'mark' | 'x' | 'y' | 'w' | 'h'>
interface Seam { readonly a: Marked; readonly b: Marked; readonly long: number; readonly thick: number }
/** Two surfaces that would touch, but for one pixel of what is behind both of them. Where others stand as close, a line between the things of a row is meant. */
function seamsIn({ facts: { boxes, page }, nodes }: Sight): Seam[] {
  const THICK = 4, LONG = 24, MOST = 0.9, ROUNDED = 0.2, MEANT = 2
  const by = new Map(boxes.map(b => [b.at, b]))
  const surfaces = nodes.flatMap(n => { const box = by.get(n.mark), fill = box?.fill ?? null; return fill !== null || n.behind || n.tag === 'img' ? [{ ...n, fill, cast: !!box?.shadow }] : [] })
  type Surface = (typeof surfaces)[number]
  // The places of two that are turned overlap or touch where they themselves stand apart.
  const plain = surfaces.filter(s => !s.cast && !s.turned && s.w >= THICK && s.h >= THICK)
  const sides = (a: Surface, b: Surface, down: boolean): readonly [from: number, to: number] => (down ? [foot(a), b.y] : [end(a), b.x])
  /** Places and sizes come in tenths, each rounded for itself. So two that touch can seem a little apart, and two that somebody set apart by two pixels a little closer. */
  const isOff = (a: Surface, b: Surface, down: boolean) => { const [from, to] = sides(a, b, down); return to - from > ROUNDED && to - from < MEANT - ROUNDED }
  const between = (a: Surface, b: Surface, down: boolean): Seam[] => {
    const from = down ? Math.max(a.x, b.x) : Math.max(a.y, b.y), long = (down ? Math.min(end(a), end(b)) : Math.min(foot(a), foot(b))) - from
    if (long < LONG || long < MOST * (down ? Math.min(a.w, b.w) : Math.min(a.h, b.h))) return []
    const around = surfaces.findLast(s => holds(s, a) && holds(s, b)), ground = around ? around.fill : page
    if ([a, b].some(({ fill }) => fill !== null && ground !== null && alike(fill, ground))) return []
    // A line that is drawn there is no ground.
    const gap: Area = down ? { x: from, y: foot(a), w: long, h: b.y - foot(a) } : { x: end(a), y: from, w: b.x - end(a), h: long }
    const isDrawn = boxes.some(o => o.at !== a.mark && o.at !== b.mark && !(holds(o, a) && holds(o, b)) && o.x < end(gap) && gap.x < end(o) && o.y < foot(gap) && gap.y < foot(o))
    // A browser draws from one whole pixel to another.
    const [first, last] = sides(a, b, down)
    return isDrawn ? [] : [{ a, b, long: Math.round(long), thick: Math.round(last) - Math.round(first) }]
  }
  return [true, false].flatMap(down => { const all = plain.flatMap(a => plain.filter(b => isOff(a, b, down)).flatMap(b => between(a, b, down))); return all.length === 1 ? all.filter(s => s.thick === 1) : [] })
}

export function measureBeside(sight: Sight, note: Notes): void {
  const { facts, lines, nodes } = sight, words = lines.filter(l => l.shown && !l.drawn && !l.rolls && !facts.blocks[l.block]!.vertical)
  /** Either of two can be meant to stand so. */
  const asked = (check: Check, one: string, other: string) => (note.meantAt(check, one) === undefined && note.meantAt(check, other) !== undefined ? other : one)

  const merged = mergedIn(words, facts), closeness = ({ gap, space }: Pair) => gap / space
  for (const here of Map.groupBy(merged, ({ a, b }) => JSON.stringify([Math.round(a.x), Math.round(b.x), note.meantAt('columns', asked('columns', a.by, b.by))])).values()) {
    const worst = here.reduce((one, other) => (closeness(other) < closeness(one) ? other : one)), { a, b, gap, space } = worst
    const say = `"${a.text}" at ${a.at} and "${b.text}" at ${b.at} read as one line: their columns are ${tenth(gap)}px apart there, and two words ${tenth(space)}px`
    note('columns', inParts(closeness(worst), MILLIONTHS), say, asked('columns', a.by, b.by), a.at)
  }
  if (words.length && !merged.length) note('columns', [NEAR, 1], '', undefined)

  // No line of a page that is wider than its screen has the room that was meant for it.
  if (!goesOn(facts)) {
    const past = pastIn(words, facts), share = ({ l, by }: Past) => by / l.size
    for (const here of Map.groupBy(past, ({ l, wide }) => JSON.stringify([wide, note.meantAt('margin', l.by)])).values()) {
      const worst = here.reduce((one, other) => (share(other) > share(one) ? other : one)), { l, wide, by } = worst
      const others = [...new Set(here.filter(one => share(one) > boundOf('margin')).map(one => one.l.at))].filter(at => at !== l.at)
      const so = others.length ? `; so ${others.length > 1 ? 'do' : 'does'} ${few(others)}` : ''
      note('margin', inParts(share(worst), MILLIONTHS), `"${l.text}" at ${l.at} runs ${tenth(by)}px into the right margin, which is as wide as the left one, ${tenth(wide)}px${so}`, l.by, l.at)
    }
    if (words.length > past.length) note('margin', [0, 1], '', undefined)
  }

  const apart = apartIn(words)
  for (const [first, ...rest] of Map.groupBy(apart, l => note.meantAt('digits', l.by)).values()) {
    if (!first) continue
    const others = [...new Set(rest.map(l => l.at))].filter(at => at !== first.at), so = others.length ? `; so ${others.length > 1 ? 'are' : 'is'} ${few(others)}` : ''
    note('digits', [1, 1], `"${first.text}" at ${first.at} is pulled apart: in this font tabular-nums makes a comma and a point as wide as a digit, and a number alone needs no tabular-nums${so}`, first.by, first.at)
  }
  if (words.length && !apart.length) note('digits', [0, 1], '', undefined)

  const seams = seamsIn(sight)
  /** With the first words that stand on it. */
  const called = (it: Marked) => { const on = words.find(l => holds(it, l.ink)); return on ? `${it.mark} "${on.text}"` : it.mark }
  for (const { a, b, long } of seams) note('seam', [1, 1], `${called(a)} and ${called(b)} nearly touch: a line of what is behind them shows between them, 1px thick and ${long}px long`, asked('seam', a.mark, b.mark), a.mark)
  if (nodes.length && !seams.length) note('seam', [0, 1], '', undefined)
}
