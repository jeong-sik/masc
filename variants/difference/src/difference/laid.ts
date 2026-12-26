// Two drawings of one frame laid over each other: which element is which, and
// what holds what.
import type { Placed } from '../eyes/nodes.ts'
import type { Dress, Look } from '../eyes/worn.ts'
import type { Lined, Remembered } from '../remember.ts'
import { type Item, matched } from './match.ts'

/** The marks of elements that are in both texts, before and after. Those of a part that was changed begin with its name. */
export type Marks = readonly (readonly [string, string])[]

/** An element in one of the two drawings. */
export interface One {
  readonly mark: string
  readonly look: Look
  readonly dress: Dress
  /** Where it lies. An element that is not drawn lies nowhere. */
  readonly node: Placed | undefined
  readonly lined: Lined | undefined
}

/** An element that is in both texts or in one of them, and drawn in one of the drawings at least. */
export interface Thing {
  /** Its mark after the change, or `was e12` when it is gone. */
  readonly mark: string
  readonly was: One | undefined
  readonly is: One | undefined
}

export interface Laid {
  readonly before: Remembered
  readonly after: Remembered
  /** In the order of the text after the change, and then those that are gone. */
  readonly things: readonly Thing[]
  /** The page itself, which has no mark: its `html` and its `body`. */
  readonly page: readonly Thing[]
  /** What holds it now, or held it when it is gone from the drawing. In one of the drawings, when that is asked for. */
  holder(thing: Thing, side?: 'was' | 'is'): Thing | undefined
  /** What it holds or held. For undefined, what stands in the page itself. Where one was put into another that it held before, each is in the list of the other. */
  inside(thing: Thing | undefined): readonly Thing[]
}

/** The marks before with the marks after, for all that is drawn. What a part draws is named after the element that asked for it. */
function carried(before: Remembered, after: Remembered, marks: Marks): Map<string, string> {
  const now = new Map(marks), { looks } = before.worn
  /** Parts whose text was changed. In the others every element is where it was. */
  const touched = new Set(marks.flatMap(([mark]) => (mark.includes('/') ? [mark.split('/')[0]!] : [])))
  /** Where an element of the part that `at` asks for went in the text of that part. */
  const stepOf = (at: string, step: string): string | undefined => {
    const part = looks[at]?.of?.findLast(p => !touched.has(p) || now.has(`${p}/${step}`))
    if (part === undefined) return undefined
    return touched.has(part) ? now.get(`${part}/${step}`)?.split('/')[1] : step
  }
  return new Map(Object.keys(looks).flatMap((mark): [string, string][] => {
    const [first = '', ...steps] = mark.split('/')
    let to = now.get(first), at = first
    for (const step of steps) {
      const is = stepOf(at, step)
      to = to === undefined || is === undefined ? undefined : `${to}/${is}`
      at = `${at}/${step}`
    }
    return to !== undefined && after.worn.looks[to] ? [[mark, to]] : []
  }))
}

const items = (all: readonly Remembered[]): Item[] => {
  const nodes = new Map(all.flatMap(r => r.nodes.map(n => [n.mark, n])))
  return Object.entries(all[0]!.worn.looks).flatMap(([mark, look]) => {
    const n = nodes.get(mark)
    if (!n) return []
    const words = look.words ?? (n.words || (n.shows ?? '')), strokes = n.tag === 'svg' ? look.inner ?? '' : ''
    return [{ mark, tag: n.tag, within: n.within, words, kind: `${look.attributes['class'] ?? ''} ${strokes}` }]
  })
}
const written = ({ worn: { looks, rules }, nodes }: Remembered) =>
  JSON.stringify([Object.entries(looks).map(([mark, { attributes, given, words, inner }]) => [mark, attributes, given, words, inner]), nodes.map(n => n.words), rules])

export interface Paired {
  readonly to: ReadonlyMap<string, string>
  /** The sheet was typed anew, so that no edit says what was changed in it. So many of its elements were drawn, and are now. */
  readonly typed?: readonly [was: number, is: number]
}

/** Which element of the one text is which of the other. It is the same in every frame. */
export function paired(before: readonly Remembered[], after: readonly Remembered[], marks: Marks | undefined): Paired {
  const [was, is] = [before[0], after[0]]
  if (!was || !is) return { to: new Map() }
  if (marks) return { to: carried(was, is, marks) }
  // The same text stands for itself, also where two of its elements say the same.
  if (written(was) === written(is)) return { to: new Map(Object.keys(was.worn.looks).map(m => [m, m])) }
  const olds = items(before), news = items(after)
  return { to: matched(olds, news), typed: [olds.length, news.length] }
}

const ROOTS = ['html', 'body']

export function laid(before: Remembered, after: Remembered, to: ReadonlyMap<string, string>): Laid {
  const side = ({ nodes, worn: { looks, dresses }, lined }: Remembered) => {
    const placed = new Map(nodes.map(n => [n.mark, n]))
    return new Map(Object.entries(looks).map(([mark, look]): [string, One] => [mark, { mark, look, dress: dresses[look.dress]!, node: placed.get(mark), lined: lined[mark] }]))
  }
  const olds = side(before), news = side(after), from = new Map([...to].map(([b, a]) => [a, b])), rooted = ({ mark }: One) => ROOTS.includes(mark)
  const things = [
    ...[...news.values()].filter(o => !rooted(o)).map((is): Thing => ({ mark: is.mark, was: olds.get(from.get(is.mark) ?? ''), is })),
    ...[...olds.values()].filter(o => !rooted(o) && !to.has(o.mark)).map((was): Thing => ({ mark: `was ${was.mark}`, was, is: undefined })),
  ].filter(t => t.was?.node ?? t.is?.node)
  const then = new Map(things.flatMap(t => (t.was ? [[t.was.mark, t]] : []))), now = new Map(things.flatMap(t => (t.is ? [[t.is.mark, t]] : [])))
  const holder = (t: Thing, side: 'was' | 'is') => (side === 'is' ? now : then).get(t[side]?.node?.within ?? '')
  /**
   * These hold something now and have no box themselves, by `display: contents`.
   * What held one of them before can be what it holds now, and a walk from the
   * one to the other would never end.
   */
  const boxless = new Set(things.flatMap(t => { const h = holder(t, 'is'); return h && !h.is?.node ? [h] : [] }))
  const inside = new Map<Thing | undefined, Thing[]>()
  for (const t of things) for (const h of new Set((['is', 'was'] as const).flatMap(side => (t[side]?.node ? [holder(t, side)] : [])))) {
    const all = inside.get(h)
    if (all) all.push(t); else inside.set(h, [t])
  }
  return {
    before, after, things,
    page: ROOTS.flatMap(mark => { const was = olds.get(mark), is = news.get(mark); return was && is ? [{ mark, was, is }] : [] }),
    holder: (t, side = t.is?.node || boxless.has(t) ? 'is' : 'was') => holder(t, side),
    inside: t => inside.get(t) ?? [],
  }
}
