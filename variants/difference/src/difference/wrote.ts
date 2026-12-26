// What the author of a sheet wrote otherwise in its elements: what is new, gone
// or moved, and which words and attributes are other ones. Styles are told by
// `causes.ts`.
import type { Placed } from '../eyes/nodes.ts'
import type { Look } from '../eyes/worn.ts'
import { PAGE, partKey } from './causes.ts'
import type { Finding } from './finding.ts'
import type { Laid, Thing } from './laid.ts'
import { called, listed, pieces, px, quoted, sized } from './say.ts'

export interface Wrote {
  readonly findings: readonly Finding[]
  /** What an element hangs on where its markup is another: itself, the part that draws it, or the page. None where it is as it was. */
  key(thing: Thing): string | undefined
  /** The same where that can need another room. Styles are followed on their own. */
  room(thing: Thing): string | undefined
  /** Whether it was moved in the page. */
  moving(thing: Thing): boolean
  /** Whether it changed places with one that is told to have moved, and may be the one that did. */
  swapped(thing: Thing): boolean
  /** What was written of an element, or else around it and in it, for rules that count and look around. */
  around(thing: Thing): readonly string[]
}

type Both = Thing & { readonly was: NonNullable<Thing['was']>; readonly is: NonNullable<Thing['is']> }
type Attributes = Readonly<Record<string, string>>

/** Those that have to move so that the others can stay in their order: as little as can be, by what each weighs. */
function moved(places: readonly number[], weights: readonly number[]): Set<number> {
  const best: number[] = [], back: number[] = []
  places.forEach((place, i) => {
    let longest = -1
    for (let j = 0; j < i; j++) if (places[j]! < place && (longest < 0 || best[j]! > best[longest]!)) longest = j
    best[i] = weights[i]! + (longest < 0 ? 0 : best[longest]!)
    back[i] = longest
  })
  const all = new Set(places.keys())
  for (let i = best.indexOf(Math.max(...best)); i >= 0; i = back[i]!) all.delete(i)
  return all
}

const MOST = 48
const short = (text: string) => quoted(text, MOST)

/** What of some attributes is other. */
function attributes(was: Attributes, is: Attributes): string[] {
  return [...new Set([...Object.keys(was), ...Object.keys(is)])].filter(name => was[name] !== is[name]).map(name => {
    const [before, after] = [was[name], is[name]], said = name || 'its words'
    if (before?.startsWith('data:') || after?.startsWith('data:')) return 'shows another picture'
    if (before === undefined) return after ? `${said} is ${short(after)}` : `${said} is new`
    return after === undefined ? `${said} is gone, was ${short(before)}` : `${said} is ${short(after)}, was ${short(before)}`
  })
}

function words(was: string, is: string): string {
  const [before, after] = pieces(was, is)
  return !was ? `says ${short(is)}` : !is ? `no longer says ${short(was)}` : `says ${short(after)}, was ${short(before)}`
}

/** Attributes that need no room themselves. What a class or a style asks for is followed through its declarations. */
const UNFELT = /^(style|class|id|href|title|role|rel|target|name|for|alt|aria-.*|data-.*)$/

const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)
const wordsOf = (look: Look, node: Placed | undefined) => look.words ?? node?.words ?? ''
const isBoth = (t: Thing | undefined): t is Both => !!t?.was && !!t.is

export function wroteIn(laid: Laid, typed: boolean): Wrote {
  const byMark = new Map(laid.things.flatMap(t => (t.is ? [[t.is.mark, t] as const] : []))), findings: Finding[] = []
  /** The element whose part draws this one. The outermost one of a part stands for the element that asked for it. */
  const askedBy = ({ is, was }: Thing) => { const mark = (is ?? was)!.mark, at = mark.lastIndexOf('/'); return at < 0 ? undefined : byMark.get(mark.slice(0, at)) }
  const partOf = (t: Thing | undefined) => (t?.is ?? t?.was)?.look.of?.at(-1)
  const given = (t: Thing | undefined): t is Both => isBoth(t) && !same(t.was.look.given, t.is.look.given)
  /** Who put it where it is: the part that it is drawn by, or the sheet. */
  const put = (t: Thing): string => { const part = partOf(askedBy(t)); return part === undefined ? (typed ? PAGE : t.mark) : partKey(part) }
  /** Who gave a part what it draws. An outer part hands on what it was given itself. */
  const giver = (t: Thing): string => { const outer = askedBy(t); return given(outer) ? giver(outer) : put(t) }
  /** Who wrote what stands in it. */
  const writer = (t: Thing): string => { const part = partOf(t); return part === undefined || given(t) ? giver(t) : partKey(part) }
  /** How an element is told that `by` wrote otherwise. */
  const told = (t: Thing, by: string): Pick<Finding, 'key' | 'kind' | 'root' | 'hangs' | 'thing'> => {
    if (by === PAGE) return { key: t.mark, kind: 'wrote', thing: t, hangs: [PAGE] }
    // A sheet that is typed anew comes with its parts.
    if (by === t.mark || by.startsWith('<')) return { key: by, kind: 'wrote', thing: t, root: true, hangs: typed ? [PAGE] : [] }
    // What a part makes of what another element gave it only followed.
    return { key: `${t.mark} words`, kind: 'words', thing: t, hangs: [by] }
  }
  const other = new Map<Thing, string>(), roomy = new Set<Thing>()

  // -- What is new, gone and moved. --
  const order = new Map(Object.keys(laid.before.worn.looks).map((mark, i) => [mark, i]))
  /** What holds an element in both texts, past what was put around it or taken from around it. */
  const holderIn = (t: Thing, side: 'was' | 'is') => { let h = laid.holder(t, side); while (h && !isBoth(h)) h = laid.holder(h, side); return h }
  /** How many elements are in it. */
  const holds = (t: Thing, side: 'was' | 'is'): number => {
    const all = [t]
    for (const o of all) all.push(...laid.inside(o).filter(c => laid.holder(c, side) === o))
    return all.length - 1
  }
  const inIt = (t: Thing, side: 'was' | 'is') => { const n = holds(t, side); return n ? `, with ${n} element${n > 1 ? 's' : ''} in it` : '' }
  const movers = new Map<Thing, readonly Thing[]>(), drawn = laid.things.filter(t => t.was?.node && t.is?.node)
  for (const [, all] of Map.groupBy(drawn, t => holderIn(t, 'is'))) {
    const stays = (t: Thing) => holderIn(t, 'was') === holderIn(t, 'is'), stayed = all.filter(stays)
    for (const t of all) if (!stays(t)) movers.set(t, [])
    const places = stayed.map(t => order.get(t.was!.mark)!), gone = moved(places, stayed.map(t => 1 + holds(t, 'is')))
    // When as few others could have moved instead, nobody can tell which did.
    for (const i of gone) movers.set(stayed[i]!, stayed.filter((_, j) => !gone.has(j) && (j < i) !== (places[j]! < places[i]!)))
  }
  for (const t of laid.things) {
    if (isBoth(t)) continue
    const { is, was } = t, above = laid.holder(t), by = put(t)
    // What is in something new or gone is told with it.
    const along = above && !isBoth(above) && !above.is === !is ? other.get(above) : undefined
    other.set(t, along ?? (by === PAGE ? t.mark : by))
    if (along !== undefined) findings.push({ key: t.mark, kind: 'wrote', thing: t, untold: true, hangs: [along], what: { text: '' } })
    else if (is?.node) findings.push({ ...told(t, by), what: { always: 'is new', text: `${sized(is.node.w, is.node.h)} at x ${px(is.node.x)}, y ${px(is.node.y)}${inIt(t, 'is')}` } })
    else findings.push({ ...told(t, by), what: { always: `is gone${was?.node ? inIt(t, 'was') : ''}`, text: '' } })
  }
  const swapped = new Set<Thing>()
  for (const [t, passed] of movers) {
    roomy.add(t)
    const by = put(t), [one, ...more] = passed
    other.set(t, by === PAGE ? t.mark : by)
    if (one && !more.length && by === t.mark) {
      swapped.add(one)
      findings.push({ ...told(t, by), or: [one.mark], what: { text: `and ${called(one)} changed places` } })
      continue
    }
    const past = passed.length > 2 ? `${passed.length} others` : listed(passed.map(called))
    findings.push({ ...told(t, by), what: { text: one ? `was moved past ${past}` : 'was moved in the page' } })
  }

  // -- What stands in those that were there and still are. --
  for (const t of laid.things) {
    if (!isBoth(t)) continue
    const { was, is } = t, by = writer(t)
    const named = (one: typeof was) => Object.entries(one.look.attributes).filter(([name]) => !UNFELT.test(name))
    const [said, says] = [wordsOf(was.look, was.node), wordsOf(is.look, is.node)], worded = !!was.node && !!is.node && said !== says, [tag, now] = [was.node?.tag, is.node?.tag]
    const text = [
      ...attributes(was.look.given ?? {}, is.look.given ?? {}),
      ...(tag && now && tag !== now ? [`is a ${now}, was a ${tag}`] : []),
      ...attributes(was.look.attributes, is.look.attributes),
      ...(worded ? [words(said, says)] : []),
      ...(was.look.inner !== is.look.inner && !worded ? [(now ?? tag) === 'svg' ? 'is drawn with other strokes' : 'has other markup inside that has no mark'] : []),
    ].join('; ')
    if (!text) continue
    other.set(t, by === PAGE ? t.mark : by)
    if (worded || was.look.inner !== is.look.inner || tag !== now || !same(named(was), named(is))) roomy.add(t)
    findings.push({ ...told(t, by), what: { text } })
  }
  for (const t of laid.page) {
    const text = isBoth(t) && attributes(t.was.look.attributes, t.is.look.attributes).join('; ')
    if (!text) continue
    other.set(t, PAGE)
    findings.push({ key: PAGE, kind: 'page', root: true, hangs: [], what: { text: `its ${t.mark} tag: ${text}` } })
  }

  return {
    findings, key: t => other.get(t), room: t => (roomy.has(t) || !isBoth(t) ? other.get(t) : undefined), moving: t => movers.has(t), swapped: t => swapped.has(t),
    around(t) {
      const own = other.get(t)
      if (own !== undefined) return [own]
      const near = new Set<Thing>(), within = new Set(laid.inside(t))
      // `+` and `~` look at those beside it and beside all that hold it.
      for (let o: Thing | undefined = t; o; o = laid.holder(o)) for (const n of [o, ...laid.inside(laid.holder(o))]) near.add(n)
      for (const c of within) for (const i of laid.inside(c)) within.add(i)
      return [...[...near, ...within].flatMap(o => other.get(o) ?? []), PAGE]
    },
  }
}
