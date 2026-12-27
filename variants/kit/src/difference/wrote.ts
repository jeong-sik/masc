// What the author of a sheet wrote otherwise in its elements: what is new, gone
// or moved, and which words and attributes are other ones. Styles are told by
// `causes.ts`.
import type { Finding } from './finding.ts'
import { PAGE, partKey } from './keys.ts'
import type { Laid, One, Paired, Thing } from './laid.ts'
import { moved } from './order.ts'
import { alike, apart, textIn } from './said.ts'
import { called, compared, listed, pieces, px, quoted, sized } from './say.ts'
import { writerOf } from './writer.ts'

export interface Wrote {
  readonly findings: readonly Finding[]
  /** What an element hangs on where its markup is another: itself, the part that draws it, or the page. None where it is as it was. */
  key(thing: Thing): string | undefined
  /** The same where that can need another room. Styles are followed on their own. */
  room(thing: Thing): string | undefined
  /** Whether it was moved in the page. */
  moving(thing: Thing): boolean
  /** The element of the sheet that asks for another part, or for one or none, where it is this one or this one is given to it. */
  relaid(thing: Thing): string | undefined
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
    if (after === undefined) return `${said} is gone, was ${short(before)}`
    const [had, has] = compared(before, after, MOST)
    return `${said} is ${short(has)}, was ${short(had)}`
  })
}

/** What it says, as somebody reads that: with the words of the elements in it. */
function words(was: string, is: string): string {
  if (alike(was, is)) return 'says the same, split otherwise into elements'
  const [had, has] = apart(was, is), [before, after] = pieces(had, has)
  return !had ? `says ${short(has)}` : !has ? `no longer says ${short(had)}` : `says ${short(after)}, was ${short(before)}`
}

/** Attributes that need no room themselves. What a class or a style asks for is followed through its declarations. */
const UNFELT = /^(style|class|id|href|title|role|rel|target|name|for|alt|aria-.*|data-.*)$/

/** Out of sight for good, or until somebody opens it. Whoever writes such an element knows that nothing of it is drawn. */
const shut = ({ tag, look: { attributes } }: One): boolean =>
  tag === 'datalist' || attributes['type'] === 'hidden' || 'hidden' in attributes || 'popover' in attributes || (/^(details|dialog|select)$/.test(tag) && !('open' in attributes))

const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)
const wordsOf = ({ look, node }: One) => look.words ?? node?.words ?? look.bare?.words ?? ''
const isBoth = (t: Thing | undefined): t is Both => !!t?.was && !!t.is

export function wroteIn(both: Laid, which: Paired): Wrote {
  const { before, after, things, page, text: { holder, inside } } = both, typed = which.typed !== undefined, writer = writerOf(both, which)
  const findings: Finding[] = [], places = { was: before.built.places, is: after.built.places }, marked = new Set(things.map(t => t.mark))
  /** How an element is told that `by` wrote otherwise. */
  const told = (t: Thing, by: string): Pick<Finding, 'key' | 'kind' | 'root' | 'hangs' | 'thing'> => {
    if (by === PAGE) return { key: t.mark, kind: 'wrote', thing: t, hangs: [PAGE] }
    // A sheet that is typed anew comes with its parts. A place whose part is nothing but a slot has no element that could tell of it.
    if (by === t.mark || !marked.has(by)) return { key: by, kind: 'wrote', thing: t, root: true, hangs: typed ? [PAGE] : [] }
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
  const enclosed = (t: Thing, side: 'was' | 'is') => heldBy(t, side).filter(o => !isBoth(o)).length
  const waits = (t: Thing | undefined): boolean => { for (let h = t; h; h = holder(h, 'is')) if (h.is && shut(h.is)) return true; return false }
  const movers = new Map<Thing, readonly Thing[]>()
  for (const [above, all] of Map.groupBy(things.filter(isBoth), t => holderIn(t, 'is'))) {
    // A part need not have an element of its own around what is given to it, so this can go elsewhere and still have the same holder. What went with its holder is told with that.
    const along = above && writer.regave(above)
    const stays = (t: Thing) => { const by = writer.regave(t); return holderIn(t, 'was') === holderIn(t, 'is') && (by === undefined || by === along) }, stayed = all.filter(stays)
    for (const t of all) if (!stays(t)) movers.set(t, [])
    const places = stayed.map(t => order.get(t.was.mark)!), gone = moved(places, stayed.map(t => 1 + heldBy(t, 'is').length))
    // When as few others could have moved instead, nobody can tell which did.
    for (const i of gone) movers.set(stayed[i]!, stayed.filter((_, j) => !gone.has(j) && (j < i) !== (places[j]! < places[i]!)))
  }
  for (const t of things) {
    if (isBoth(t)) continue
    const { is } = t, above = holder(t), along = above && !isBoth(above) && !above.is === !is ? other.get(above) : undefined
    // What is in something new or gone is told with it.
    if (along !== undefined) { other.set(t, along); findings.push({ key: t.mark, kind: 'wrote', thing: t, untold: true, hangs: [along], what: { text: '' } }); continue }
    const by = writer.brought(t)
    other.set(t, by === PAGE ? t.mark : by)
    if (!is) findings.push({ ...told(t, by), what: { always: 'is gone', text: '', enclosed: enclosed(t, 'was') } })
    else if (is.node || !waits(t)) {
      const at = is.node ? `${sized(is.node.w, is.node.h)}${after.spots ? '' : ` at x ${px(is.node.x)}, y ${px(is.node.y)}`}` : heldBy(t, 'is').some(o => o.is?.node) ? 'without a box' : 'not drawn'
      findings.push({ ...told(t, by), what: { always: 'is new', text: at, enclosed: enclosed(t, 'is') } })
    }
  }
  const swapped = new Set<Thing>()
  for (const [t, passed] of movers) {
    roomy.add(t)
    const { by, or } = writer.moved(t, passed), [one, ...more] = passed
    other.set(t, by === PAGE ? t.mark : by)
    if (or.length) for (const o of passed) swapped.add(o)
    const past = passed.length > 2 ? `${passed.length} others` : listed(passed.map(called))
    const text = !one ? 'was moved in the page' : or.length && !more.length ? `and ${called(one)} changed places` : `was moved past ${past}`
    findings.push({ ...told(t, by), or, what: { text } })
  }

  // -- What stands in those that were there and still are. --
  for (const t of things) {
    if (!isBoth(t)) continue
    const { was, is } = t, [asked, asks] = [places.was[was.mark], places.is[is.mark]]
    const given = [...(asked && asks && asked.part !== asks.part ? [`is ${partKey(asks.part)}, was ${partKey(asked.part)}`] : []), ...attributes(asked?.given ?? {}, asks?.given ?? {})]
    // One that lost all its words, or had none, can be drawn on one side alone. Of others that are not drawn nothing is told.
    const [said, says] = [wordsOf(was), wordsOf(is)], worded = said !== says && (was.node && is.node ? true : !!(was.node ?? is.node) && !(said && says))
    const stands = [
      ...(was.tag !== is.tag ? [`is <${is.tag}>, was <${was.tag}>`] : []),
      ...attributes(was.look.attributes, is.look.attributes),
      // Nobody reads what is not drawn, so its own words tell there.
      ...(worded ? [was.node && is.node ? words(textIn(before, was), textIn(after, is)) : words(said, says)] : []),
      ...(was.look.inner !== is.look.inner && !worded ? [is.tag === 'svg' ? 'is drawn with other strokes' : 'has other markup inside that has no mark'] : []),
    ]
    if (!given.length && !stands.length) continue
    const by = given.length ? writer.gives(t) : undefined, { by: its, or } = stands.length ? writer.stands(t) : { by, or: [] }
    // Where another one wrote what the part makes of it, the two are told apart.
    const all = by === undefined || by === its ? [{ by: its!, or, text: [...given, ...stands] }] : [{ by, or: [], text: given }, { by: its!, or, text: stands }]
    other.set(t, its === PAGE ? t.mark : its!)
    const named = (one: typeof was) => Object.entries(one.look.attributes).filter(([name]) => !UNFELT.test(name))
    // Symbols that stand somewhere unseen need no room there.
    const isSeen = is.tag !== 'svg' || !!(was.node ?? is.node)
    if (isSeen && (worded || was.look.inner !== is.look.inner || was.tag !== is.tag || !same(named(was), named(is)))) roomy.add(t)
    for (const one of all) findings.push({ ...told(t, one.by), or: one.or, what: { text: one.text.join('; ') } })
  }
  for (const t of page) {
    const text = isBoth(t) && attributes(t.was.look.attributes, t.is.look.attributes).join('; ')
    if (!text) continue
    other.set(t, PAGE)
    findings.push({ key: PAGE, kind: 'page', root: true, hangs: [], what: { text: `its ${t.mark} tag: ${text}` } })
  }

  // Of an element that only goes to another slot now, or draws nothing itself, nothing is told. What hangs on it names it all the same.
  const keys = new Set(findings.map(f => f.key))
  return {
    findings: findings.map(f => (f.kind === 'words' ? { ...f, or: [...f.or ?? [], ...[...f.hangs].filter(key => !keys.has(key))] } : f)),
    key: t => other.get(t), room: t => (roomy.has(t) || !isBoth(t) ? other.get(t) : undefined), moving: t => movers.has(t), swapped: t => swapped.has(t),
    // A part that asks for another one does so at many places, and nobody knows what a page typed anew asked for there before.
    relaid(t) { const by = writer.relaid(t); return by?.startsWith('<') ? undefined : by },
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
