// Two drawings of one frame laid over each other: which element is which, and
// what holds what.
import type { Placed } from '../eyes/nodes.ts'
import type { Dress, Look } from '../eyes/worn.ts'
import { markOf, readMark } from '../parts/sheet.ts'
import type { Lined, Remembered } from '../remember.ts'
import { type Item, matched } from './match.ts'

/** The marks of elements that are in both texts, before and after. Those of a part that was changed begin with its name. */
export type Marks = readonly (readonly [string, string])[]

/** An element in one of the two drawings. */
export interface One {
  readonly mark: string
  readonly tag: string
  /** The mark of what holds it. */
  readonly within: string | undefined
  readonly look: Look
  readonly dress: Dress
  /** Where it lies. An element that is not drawn lies nowhere. */
  readonly node: Placed | undefined
  readonly lined: Lined | undefined
}

/** An element that is in both texts or in one of them. It is new, or drawn in one of the drawings at least, or holds something that is or that is shown elsewhere, as symbols are. */
export interface Thing {
  /** Its mark after the change, or `was e12` when it is gone. */
  readonly mark: string
  readonly was: One | undefined
  readonly is: One | undefined
}

/** What holds what. */
export interface Tree {
  /** What holds it now, or held it when it is not there any more. In one of the drawings, when that is asked for. */
  holder(thing: Thing, side?: 'was' | 'is'): Thing | undefined
  /** What it holds or held. For undefined, what stands in the page itself. Where one was put into another that it held before, each is in the list of the other. */
  inside(thing: Thing | undefined): readonly Thing[]
}

export interface Laid {
  readonly before: Remembered
  readonly after: Remembered
  /** In the order of the text after the change, and then those that are gone. */
  readonly things: readonly Thing[]
  /** The page itself, which has no mark: its `html` and its `body`. */
  readonly page: readonly Thing[]
  /** Those of them in which something is written that is shown elsewhere by its id, such as a symbol. */
  readonly homes: ReadonlySet<Thing>
  /** As it is written: who hands on letters and colours, and who was moved where. */
  readonly text: Tree
  /** As it is drawn: who gives room to whom. What has no box is passed by, such as by `display: contents`. */
  readonly boxes: Tree
}

/** The marks of all that is drawn, that stands for a part, or that is given to one. */
const known = ({ worn: { looks }, built: { places } }: Remembered): ReadonlySet<string> =>
  new Set([...Object.keys(looks), ...Object.entries(places).flatMap(([mark, { fills, draws }]) => [mark, ...draws, ...Object.values(fills).flatMap(marks => marks ?? [])])])

/**
 * The marks of one drawing with those of the other, for all that is in both texts, drawn or not. What a part draws is
 * named after its place. On a sheet of parts that is a cell, and what the page writes in it has its own mark before that.
 */
function carried(from: Remembered, to: Remembered, marks: Marks): [string, string][] {
  const other = new Map(marks), [here, there] = [from.built, to.built], seen = known(to)
  const told = new Set(marks.flatMap(([mark]) => (mark.includes('/') ? [mark.split('/')[0]!] : []))), kept = new Set(Object.keys(here.parts).filter(part => JSON.stringify(here.parts[part]) === JSON.stringify(there.parts[part])))
  /** Where an element of a part went in its text. Nothing is told of a part whose text is as it was, or has none of its elements left. */
  const goes = (part: string, step: string, at: string): string | undefined =>
    told.has(part) ? other.get(`${part}/${step}`)?.split('/')[1] : kept.has(part) || seen.has(`${at}/${step}`) ? step : undefined
  return [...known(from)].flatMap((mark): [string, string][] => {
    const [first = '', ...steps] = mark.split('/'), [written = '', cell] = first.split('@'), now = other.get(written)
    let at = first, went = to.spots?.[first] ? first : cell === undefined ? now : now && `${now}@${cell}`
    for (const step of steps) {
      const { part } = here.places[at]!, next: string | undefined = went !== undefined && there.places[went]?.part === part ? goes(part, step, went) : undefined
      went = next && `${went}/${next}`
      at = `${at}/${step}`
    }
    return went === undefined ? [] : [[mark, went]]
  })
}

const items = (all: readonly Remembered[]): Item[] => {
  const nodes = new Map(all.flatMap(r => r.nodes.map(n => [n.mark, n]))), { looks } = all[0]!.worn
  /** What is drawn in one of the frames, and all that hold it. */
  const seen = new Set(nodes.keys())
  for (const mark of seen) { const above = (nodes.get(mark) ?? looks[mark]?.bare)?.within; if (above !== undefined) seen.add(above) }
  return Object.entries(looks).flatMap(([mark, look]) => {
    const n = nodes.get(mark), at = n ?? look.bare
    if (!at || !seen.has(mark)) return []
    const words = look.words ?? (n?.words || (n?.shows ?? '')), strokes = at.tag === 'svg' ? look.inner ?? '' : ''
    return [{ mark, tag: at.tag, within: at.within, words, kind: `${look.attributes['class'] ?? ''} ${strokes}` }]
  })
}
const written = ({ worn: { looks, rules }, built, nodes }: Remembered) =>
  JSON.stringify([Object.entries(looks).map(([mark, { attributes, words, inner }]) => [mark, attributes, words, inner]), nodes.map(n => n.words), built, rules])

/** The cell that something on a sheet of parts stands in. A page has none. */
export const cellOf = ({ mark }: { readonly mark: string }): string => { const read = readMark(mark); return read ? markOf(read) : '' }

export interface Paired {
  /** By their marks before, the marks after of all that is in both texts. One that is not drawn can be among them. */
  readonly to: ReadonlyMap<string, string>
  /** The sheet was typed anew, so that no edit says what was changed in it. So many of its elements were drawn or held something that was, and so many are and do now. */
  readonly typed?: readonly [was: number, is: number]
}

/** Which element of the one text is which of the other. It is the same in every frame. */
export function paired(before: readonly Remembered[], after: readonly Remembered[], marks: Marks | undefined): Paired {
  const [was, is] = [before[0], after[0]]
  if (!was || !is) return { to: new Map() }
  // Nobody wrote the elements of a specimen, so none of them went on into the other text.
  if (was.specimen || is.specimen) return { to: new Map(), typed: [items(before).length, items(after).length] }
  // Something can be in both texts and drawn after the change alone.
  if (marks) return { to: new Map([...carried(was, is, marks), ...carried(is, was, marks.map(([b, a]) => [a, b])).map(([a, b]): [string, string] => [b, a])]) }
  // The same text stands for itself, also where two of its elements say the same.
  if (written(was) === written(is)) return { to: new Map(Object.keys(was.worn.looks).map(m => [m, m])) }
  const olds = items(before), news = items(after), theirs = Map.groupBy(news, cellOf)
  // What a part draws is looked for in no other part.
  return { to: new Map([...Map.groupBy(olds, cellOf)].flatMap(([cell, all]) => [...matched(all, theirs.get(cell) ?? [])])), typed: [olds.length, news.length] }
}

/** The page itself. */
export const ROOTS = ['html', 'body']
const SIDES = ['is', 'was'] as const

/**
 * What holds each of these marks. One can stand at several places, as where a
 * part shows a slot twice or a browser opens an element again, and then two can
 * hold each other. The last one on such a way stands in the page itself, so
 * that whoever goes from one to what holds it comes to an end.
 */
function holders(within: ReadonlyMap<string, string | undefined>): ReadonlyMap<string, string> {
  const held = new Map<string, string>(), met = new Set<string>()
  for (const mark of within.keys()) {
    const way = new Set<string>()
    let at: string | undefined = mark
    while (at !== undefined && !met.has(at)) {
      const above: string | undefined = within.get(at)
      met.add(at)
      way.add(at)
      if (above !== undefined && !way.has(above)) held.set(at, above)
      at = above
    }
  }
  return held
}

export function laid(before: Remembered, after: Remembered, { to, typed }: Paired): Laid {
  const side = ({ nodes, worn: { looks, dresses }, lined }: Remembered) => {
    const placed = new Map(nodes.map(n => [n.mark, n])), held = holders(new Map(Object.entries(looks).map(([mark, look]) => [mark, (placed.get(mark) ?? look.bare)?.within])))
    return new Map(Object.entries(looks).map(([mark, look]): [string, One] => {
      const node = placed.get(mark), { tag } = node ?? look.bare ?? { tag: mark }
      return [mark, { mark, tag, within: held.get(mark), look, dress: dresses[look.dress]!, node, lined: lined[mark] }]
    }))
  }
  const olds = side(before), news = side(after), from = new Map([...to].map(([b, a]) => [a, b])), rooted = ({ mark }: One) => ROOTS.includes(mark)
  const all = [
    ...[...news.values()].filter(o => !rooted(o)).map((is): Thing => ({ mark: is.mark, was: olds.get(from.get(is.mark) ?? ''), is })),
    ...[...olds.values()].filter(o => !rooted(o) && !news.has(to.get(o.mark) ?? '')).map((was): Thing => ({ mark: `was ${was.mark}`, was, is: undefined })),
  ]
  const then = new Map(all.flatMap(t => (t.was ? [[t.was.mark, t]] : []))), now = new Map(all.flatMap(t => (t.is ? [[t.is.mark, t]] : [])))
  const up = (t: Thing, side: 'was' | 'is') => (side === 'is' ? now : then).get(t[side]?.within ?? '')
  // Of a sheet that was typed anew nobody knows which elements are new, but for those that are drawn.
  const homes = new Set([...before.worn.shared.flatMap(s => then.get(s.home) ?? []), ...after.worn.shared.flatMap(s => now.get(s.home) ?? [])])
  const kept = new Set(all.filter(t => t.was?.node ?? t.is?.node ?? (typed ? t.was && t.is && homes.has(t) : !t.was || homes.has(t))))
  for (const t of kept) for (const side of SIDES) { const h = up(t, side); if (h) kept.add(h) }
  const things = all.filter(t => kept.has(t))

  /** Of those that `there` counts. A walk up goes on in the old drawing until it finds one that counts in the new one, and stays in that, so it ends. */
  const tree = (there: (one: One | undefined) => boolean): Tree => {
    const holder: Tree['holder'] = (t, side = there(t.is) ? 'is' : 'was') => {
      let h = up(t, side)
      while (h && !there(h[side])) h = up(h, side)
      return h
    }
    const inside = new Map<Thing | undefined, Thing[]>()
    for (const t of things) for (const h of new Set(SIDES.flatMap(side => (there(t[side]) ? [holder(t, side)] : [])))) {
      const held = inside.get(h)
      if (held) held.push(t); else inside.set(h, [t])
    }
    return { holder, inside: t => inside.get(t) ?? [] }
  }
  return {
    before, after, things, homes,
    page: ROOTS.flatMap(mark => { const was = olds.get(mark), is = news.get(mark); return was && is ? [{ mark, was, is }] : [] }),
    text: tree(one => !!one), boxes: tree(one => !!one?.node),
  }
}
