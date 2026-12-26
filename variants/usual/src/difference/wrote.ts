// What the author of a sheet wrote otherwise in its elements: what is new, gone
// or moved, and which words and attributes are other ones. Styles are told by
// `causes.ts`.
import type { Placed } from '../eyes/nodes.ts'
import type { Look } from '../eyes/worn.ts'
import { PAGE, partKey } from './causes.ts'
import type { Finding } from './finding.ts'
import type { Laid, One, Thing } from './laid.ts'
import { moved } from './order.ts'
import { called, listed, pieces, px, quoted, sized } from './say.ts'

export interface Wrote {
  readonly findings: readonly Finding[]
  /** What an element hangs on where its markup is another: itself, the part that draws it, or the page. None where it is as it was. */
  key(thing: Thing): string | undefined
  /** The same where that can need another room. Styles are followed on their own. */
  room(thing: Thing): string | undefined
  /** Whether it was moved in the page. */
  moving(thing: Thing): boolean
  /** Whether one that is told to have moved past it stayed perhaps, and it was moved itself. */
  swapped(thing: Thing): boolean
  /** What was written of an element, or else around it and in it, for rules that count and look around. Or anywhere, for one that looks so far. */
  around(thing: Thing, anywhere: boolean): readonly string[]
}

type Both = Thing & { readonly was: NonNullable<Thing['was']>; readonly is: NonNullable<Thing['is']> }
type Attributes = Readonly<Record<string, string>>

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

/** Out of sight for good, or until somebody opens it. Whoever writes such an element knows that nothing of it is drawn. */
const shut = ({ tag, look: { attributes } }: One): boolean =>
  tag === 'datalist' || attributes['type'] === 'hidden' || 'hidden' in attributes || 'popover' in attributes || (/^(details|dialog|select)$/.test(tag) && !('open' in attributes))

const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)
const wordsOf = (look: Look, node: Placed | undefined) => look.words ?? node?.words ?? ''
const isBoth = (t: Thing | undefined): t is Both => !!t?.was && !!t.is

export function wroteIn({ before, things, page, text: { holder, inside } }: Laid, typed: boolean): Wrote {
  const marked = (side: 'was' | 'is') => new Map(things.flatMap(t => { const one = t[side]; return one ? [[one.mark, t] as const] : [] }))
  const byMark = { was: marked('was'), is: marked('is') }, findings: Finding[] = []
  /** The element whose part draws this one, or drew it when it is gone. The outermost one of a part stands for the element that asked for it. */
  const askedBy = ({ is, was }: Thing) => {
    const mark = (is ?? was)!.mark, at = mark.lastIndexOf('/')
    return at < 0 ? undefined : byMark[is ? 'is' : 'was'].get(mark.slice(0, at))
  }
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
  const order = new Map(Object.keys(before.worn.looks).map((mark, i) => [mark, i]))
  /** What holds an element in both texts, past what was put around it or taken from around it. */
  const holderIn = (t: Thing, side: 'was' | 'is') => { let h = holder(t, side); while (h && !isBoth(h)) h = holder(h, side); return h }
  const heldBy = (t: Thing, side: 'was' | 'is'): Thing[] => {
    const all = [t]
    for (const o of all) all.push(...inside(o).filter(c => holder(c, side) === o))
    return all.slice(1)
  }
  /** What came or went with it. What only got another holder is not counted. */
  const inIt = (t: Thing, side: 'was' | 'is') => { const n = heldBy(t, side).filter(o => !isBoth(o)).length; return n ? `, with ${n} element${n > 1 ? 's' : ''} in it` : '' }
  const waits = (t: Thing | undefined): boolean => { for (let h = t; h; h = holder(h, 'is')) if (h.is && shut(h.is)) return true; return false }
  const movers = new Map<Thing, readonly Thing[]>()
  for (const [, all] of Map.groupBy(things.filter(isBoth), t => holderIn(t, 'is'))) {
    const stays = (t: Thing) => holderIn(t, 'was') === holderIn(t, 'is'), stayed = all.filter(stays)
    for (const t of all) if (!stays(t)) movers.set(t, [])
    const places = stayed.map(t => order.get(t.was.mark)!), gone = moved(places, stayed.map(t => 1 + heldBy(t, 'is').length))
    // When as few others could have moved instead, nobody can tell which did.
    for (const i of gone) movers.set(stayed[i]!, stayed.filter((_, j) => !gone.has(j) && (j < i) !== (places[j]! < places[i]!)))
  }
  for (const t of things) {
    if (isBoth(t)) continue
    const { is } = t, above = holder(t), by = put(t)
    // What is in something new or gone is told with it.
    const along = above && !isBoth(above) && !above.is === !is ? other.get(above) : undefined
    other.set(t, along ?? (by === PAGE ? t.mark : by))
    if (along !== undefined) findings.push({ key: t.mark, kind: 'wrote', thing: t, untold: true, hangs: [along], what: { text: '' } })
    else if (!is) findings.push({ ...told(t, by), what: { always: `is gone${inIt(t, 'was')}`, text: '' } })
    else if (is.node || !waits(t)) {
      const at = is.node ? `${sized(is.node.w, is.node.h)} at x ${px(is.node.x)}, y ${px(is.node.y)}` : heldBy(t, 'is').some(o => o.is?.node) ? 'without a box' : 'not drawn'
      findings.push({ ...told(t, by), what: { always: 'is new', text: `${at}${inIt(t, 'is')}` } })
    }
  }
  const swapped = new Set<Thing>()
  for (const [t, passed] of movers) {
    roomy.add(t)
    const by = put(t), [one, ...more] = passed, or = by === t.mark ? passed : []
    other.set(t, by === PAGE ? t.mark : by)
    for (const o of or) swapped.add(o)
    const past = passed.length > 2 ? `${passed.length} others` : listed(passed.map(called))
    const text = !one ? 'was moved in the page' : or.length && !more.length ? `and ${called(one)} changed places` : `was moved past ${past}`
    findings.push({ ...told(t, by), or: or.map(o => o.mark), what: { text } })
  }

  // -- What stands in those that were there and still are. --
  for (const t of things) {
    if (!isBoth(t)) continue
    const { was, is } = t, by = writer(t)
    const named = (one: typeof was) => Object.entries(one.look.attributes).filter(([name]) => !UNFELT.test(name))
    const [said, says] = [wordsOf(was.look, was.node), wordsOf(is.look, is.node)], worded = !!was.node && !!is.node && said !== says
    const text = [
      ...attributes(was.look.given ?? {}, is.look.given ?? {}),
      ...(was.tag !== is.tag ? [`is a ${is.tag}, was a ${was.tag}`] : []),
      ...attributes(was.look.attributes, is.look.attributes),
      ...(worded ? [words(said, says)] : []),
      ...(was.look.inner !== is.look.inner && !worded ? [is.tag === 'svg' ? 'is drawn with other strokes' : 'has other markup inside that has no mark'] : []),
    ].join('; ')
    if (!text) continue
    other.set(t, by === PAGE ? t.mark : by)
    if (worded || was.look.inner !== is.look.inner || was.tag !== is.tag || !same(named(was), named(is))) roomy.add(t)
    findings.push({ ...told(t, by), what: { text } })
  }
  for (const t of page) {
    const text = isBoth(t) && attributes(t.was.look.attributes, t.is.look.attributes).join('; ')
    if (!text) continue
    other.set(t, PAGE)
    findings.push({ key: PAGE, kind: 'page', root: true, hangs: [], what: { text: `its ${t.mark} tag: ${text}` } })
  }

  return {
    findings, key: t => other.get(t), room: t => (roomy.has(t) || !isBoth(t) ? other.get(t) : undefined), moving: t => movers.has(t), swapped: t => swapped.has(t),
    around(t, anywhere) {
      const own = other.get(t)
      if (own !== undefined) return [own]
      if (anywhere) return [...other.values(), PAGE]
      const near = new Set<Thing>(), within = new Set(inside(t))
      // `+` and `~` look at those beside it and beside all that hold it.
      for (let o: Thing | undefined = t; o; o = holder(o)) for (const n of [o, ...inside(holder(o))]) near.add(n)
      for (const c of within) for (const i of inside(c)) within.add(i)
      return [...[...near, ...within].flatMap(o => other.get(o) ?? []), PAGE]
    },
  }
}
