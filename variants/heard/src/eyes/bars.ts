// Bars beside their numbers. Nothing in a page says that a box is a bar, so a
// chart is told by its looks: boxes, or rectangles of a drawing, that are as
// thick as each other, begin on one line and follow one after the other. Nothing
// says what they count either. So they are held against each other, and only
// where a number stands at every one of them.
import { inParts } from '../share.ts'
import { MILLIONTHS, type Notes, type Sight } from './checks.ts'
import type { Lettered } from './ink.ts'
import { most } from './reading.ts'
import { alike, holdersOf } from './whose.ts'

const FEWEST = 3        // Of two bars that keep no scale nobody can tell which one is wrong.
const ODD = 3           // One bar in so many can be off. With more of them nobody can tell whose scale is right.
const SAME = 1          // In px. Sides that differ by no more are in line.
const THIN = 3          // In px. What is thinner is a line.
const SLACK = 1.5       // In px. Both ends of a bar are rounded.
const REACH = 0.45      // Of the space between two bars. Half way nobody can tell whose a number is.
const CLOSE = 3         // In px. Parts of one bar stand no further apart.
const YEARS = 1.1       // The last year of a chart is not so many times the first.

type Area = Lettered['ink']
interface Strip extends Area { readonly at: string }
interface Words extends Area { readonly by: string; readonly text: string }
/** A number, as exact as it is written, and what it counts. */
interface Amount { readonly value: number; readonly step: number; readonly unit: string }
interface Bar extends Strip {
  /** `before` tells of one that stands where the names of bars do. */
  readonly says: readonly (Amount & { readonly text: string; readonly before: boolean })[]
  /** What the words on it leave of its length. */
  readonly room: number
}

const end = ({ x, w }: Area) => x + w, foot = ({ y, h }: Area) => y + h, sum = (all: readonly number[]) => all.reduce((a, b) => a + b, 0)
const near = (one: number, other: number) => Math.abs(one - other) <= SAME
/** What stands upright, laid on its side. So every bar goes to the right from where it begins, and the next one lies below it. */
const laid = <A extends Area>(a: A): A => ({ ...a, x: -foot(a), y: a.x, w: a.h, h: a.w })
/** A box without a colour, a side or a shadow is there for its gradient. */
const isFilled = ({ fill, on, border, shadow, inline }: Sight['facts']['boxes'][number]) =>
  !inline && (fill === null ? !shadow && !border.some(Boolean) : on === null || !alike(fill, on))

/** The only number of a text. */
function amountIn(text: string): Amount | undefined {
  const [, before = '', digits = '', after = ''] = /^(\D*)(\d+(?:[.,]\d+)*)(\D*)$/.exec(text) ?? []
  const plain = /^\d{1,3}(?:,\d{3})+(?:\.\d+)?$/.test(digits) ? digits.replaceAll(',', '') : digits.replace(',', '.'), [, parts = ''] = plain.split('.')
  // A date has more points than one, 1.200 is a little more than one or more than a thousand, and Q3 counts nothing.
  if (!/^\d+(?:\.\d+)?$/.test(plain) || /^[1-9]\d{0,2}\.\d{3}$/.test(digits) || /\p{L}$/u.test(before)) return undefined
  return { value: Number(plain), step: 10 ** -parts.length, unit: `${/[^\p{L}\s]*(?=\s?$)/u.exec(before)?.[0]} ${/^\s?(\S*)/.exec(after)?.[1]}` }
}

/** The words of each row of a block as one. The unit of a number often has letters of its own. */
const rowsIn = (lines: readonly Lettered[]): Words[] => [...Map.groupBy(lines, l => `${l.block} ${l.row}`).values()].map(row => {
  const inks = row.map(l => l.ink), x = Math.min(...inks.map(i => i.x)), y = Math.min(...inks.map(i => i.y))
  return { by: row[0]!.by, text: row.map(l => l.text).join(' '), x, y, w: Math.max(...inks.map(end)) - x, h: Math.max(...inks.map(foot)) - y }
})

interface Chart { readonly by: string | undefined; readonly strips: readonly Strip[] }
/** The strips of each chart in their order, and the element that holds them. */
function chartsIn(all: readonly Strip[], nodes: Sight['nodes']): Chart[] {
  const groups: [Strip, ...Strip[]][] = [], differ = (some: readonly Strip[]) => some.length >= FEWEST && some.some(s => !near(s.w, some[0]!.w))
  for (const s of all.filter(s => s.h >= THIN)) {
    const own = groups.find(([one]) => near(one.x, s.x) && near(one.h, s.h))
    if (own) own.push(s); else groups.push([s])
  }
  return groups.flatMap((group): Chart[] => {
    // Of two at one place the later is a bar, and lies on its track.
    const tops = group.filter((s, i) => !group.slice(i + 1).some(o => near(o.y, s.y))).toSorted((a, b) => a.y - b.y)
    if (!differ(tops)) return []
    // Two charts can begin on one line. A strip belongs to the nearest element that holds another one too.
    const holders = tops.map(s => [...holdersOf(s.at, nodes)]), holdsMore = (mark: string, i: number) => holders.some((others, k) => k !== i && others.includes(mark))
    return [...Map.groupBy(tops, (_, i) => holders[i]!.find(mark => holdsMore(mark, i)))].flatMap(([by, own]) => {
      // Where others lie on a track, a track alone is a bar of no length.
      const tracked = own.filter(s => group.some(o => o !== s && near(o.y, s.y))), strips = tracked.length ? tracked : own
      return differ(strips) && strips.every((s, i) => !i || s.y >= foot(strips[i - 1]!) - SAME) ? [{ by, strips }] : []
    })
  })
}

/** Each strip with the numbers that stand at it. */
const barsOf = ({ by, strips }: Chart, words: readonly Words[], nodes: Sight['nodes']): Bar[] => strips.map((s, i) => {
  const space = (k: number) => strips[k + 1]!.y - foot(strips[k]!), from = s.y - REACH * space(Math.max(0, i - 1)), to = foot(s) + REACH * space(Math.min(i, strips.length - 2))
  const here = words.filter(w => w.y + w.h / 2 >= from && w.y + w.h / 2 <= to && (by === undefined || holdersOf(w.by, nodes).has(by)))
  const says = here.flatMap(({ x, text }) => { const is = amountIn(text); return is ? [{ ...is, text, before: x < s.x - SAME }] : [] })
  return { ...s, says, room: s.w - sum(here.filter(w => w.x >= s.x - SAME && end(w) <= end(s) + SAME).map(w => w.w)) }
})

/** Whether they only tell bars from each other: ranks and hours go up in even steps, and years by hardly anything. */
function areNames(values: readonly number[]): boolean {
  const all = values.toSorted((a, b) => a - b), steps = new Set(all.slice(1).map((value, i) => Math.round((value - all[i]!) * MILLIONTHS)))
  return steps.size === 1 || all.at(-1)! < all[0]! * YEARS
}

function measureChart(bars: readonly Bar[], strips: readonly Strip[], note: Notes): void {
  const rooms = bars.map(b => b.room), longest = Math.max(...bars.map(b => b.w))
  // A label is as long as its words, whatever they count.
  if (Math.max(...rooms) - Math.min(...rooms) <= CLOSE) return
  const isShared = (unit: string) => bars.every(b => b.says.some(n => n.unit === unit)), barsIn = (all: readonly { readonly bar: Bar }[]) => new Set(all.map(m => m.bar))
  /** Each number that all of them have in this unit, with the scales that it allows. */
  const marks = bars.flatMap(bar => bar.says.filter(n => n.value > 0 && isShared(n.unit))
    .map(n => ({ bar, n, low: (bar.w - SLACK) / (n.value + n.step / 2), high: (bar.w + SLACK) / (n.value - n.step / 2) })))
  if (!marks.length) return
  const kept = most(marks.map(({ n, low }) => marks.filter(m => m.n.unit === n.unit && m.low <= low && low <= m.high)), all => barsIn(all).size)
  const sharing = barsIn(kept), odd = bars.filter(b => !sharing.has(b))
  if (!odd.length) note('bars', [0, 1], '', undefined)
  if (sharing.size >= FEWEST && odd.length * ODD <= bars.length) {
    const scale = sum(kept.map(m => m.bar.w)) / sum(kept.map(m => m.n.value)), { unit } = kept[0]!.n
    for (const { at, w, says } of odd) {
      const { text, value } = most(says.filter(n => n.unit === unit), n => -Math.abs(n.value * scale - w)), asked = value * scale
      note('bars', inParts(Math.abs(asked - w) / longest, MILLIONTHS), `${at}, the bar of "${text}", is ${Math.round(w)}px long; on the scale of the others it would be ${Math.round(asked)}px`, at)
    }
    return
  }
  // Without a scale nothing is wrong but a longer bar that stands for less, and only where nothing else can be meant by a number.
  const lone = bars.flatMap(b => { const [n, ...more] = b.says.filter(n => !n.before); return n && !more.length ? [{ ...b, n }] : [] })
  const isStacked = strips.some(s => bars.some(b => near(s.y, b.y) && near(s.h, b.h) && Math.abs(s.x - end(b)) <= CLOSE))
  if (lone.length < bars.length || new Set(lone.map(b => b.n.unit)).size > 1 || isStacked || areNames(lone.map(b => b.n.value))) return
  const pairs = lone.flatMap(a => lone.filter(b => a.w > b.w && a.n.value < b.n.value).map(b => ({ a, b, off: (a.w - (a.n.value * b.w) / b.n.value) / longest })))
  if (!pairs.length) return
  const { a, b, off } = most(pairs, p => p.off)
  note('bars', inParts(off, MILLIONTHS), `${a.at}, the bar of "${a.n.text}", is ${Math.round(a.w)}px long, and ${b.at}, that of "${b.n.text}", only ${Math.round(b.w)}px`, a.at)
}

export function measureBars({ facts, lines, nodes }: Sight, note: Notes): void {
  const strips: readonly Strip[] = [...facts.boxes.filter(isFilled), ...facts.rects], words = rowsIn(lines.filter(l => l.shown && !l.rolls && !facts.blocks[l.block]!.vertical))
  for (const [all, said] of [[strips, words], [strips.map(laid), words.map(laid)]] as const) {
    for (const chart of chartsIn(all, nodes)) measureChart(barsOf(chart, said, nodes), all, note)
  }
}
