// Findings become lines. Elements that did the same for the same reason share
// one, what the same elements did stands together, and what is the same in
// every frame is told once. What only follows is told shortly: a changed name
// says where it shows, and many ways to move or to grow are one line. For whoever
// looks at the pictures each line says its places, too.
import type { Changed, Spot } from '../protocol.ts'
import { type Finding, type Kind, KINDS, type Step, type Traced, type What } from './finding.ts'
import { type Laid, ROOTS, type Thing } from './laid.ts'
import { between, called, listed, marks, px, step } from './say.ts'

export interface Framed { readonly frame: string; readonly laid: Laid; readonly findings: readonly Finding[]; readonly trace: (key: string) => Traced }

/** What some elements did in one frame, for the same reason. */
interface Group {
  readonly kind: Kind
  /** That of the first. */
  readonly key: string
  readonly things: readonly Thing[]
  /** Those of them that did not only move or grow with something else. */
  readonly itself: readonly Thing[]
  readonly who: string
  readonly always: string
  readonly said: readonly string[]
  /** All findings that it speaks for, and those that they hang on. */
  readonly keys: readonly string[]
  readonly because: ReadonlySet<string>
  readonly rooted: boolean
}

const delta = (s: Step | undefined) => (s ? Math.round((s[1] - s[0]) * 10) / 10 : 0)

/** All of these go the same way, and nearly as far. */
const went = (steps: readonly number[], on: string, back: string): string[] => (steps[0] ? [`${steps[0] > 0 ? on : back} by ${between(steps)}`] : [])
function grew(all: readonly Step[], side: string, more: string, less: string): string[] {
  const [one] = all, by = all.map(delta)
  if (!one) return []
  // Those that were alike and are alike are told by what they are.
  return [all.every(s => step(s[0], s[1]) === step(one[0], one[1])) ? `${step(one[0], one[1])} ${side}` : `${between(by)} ${by[0]! > 0 ? more : less}`]
}

function said(whats: readonly What[]): readonly string[] {
  const [first] = whats
  if (!first || 'text' in first) return [first?.text ?? []].flat().filter(Boolean)
  if ('right' in first) {
    const all = whats.flatMap(w => ('right' in w ? [w] : []))
    return [`moved ${listed([...went(all.map(w => w.down), 'down', 'up'), ...went(all.map(w => w.right), 'right', 'left')])}`]
  }
  const all = whats.flatMap(w => ('text' in w || 'right' in w ? [] : [w]))
  return [listed([...grew(all.flatMap(w => (w.wide ? [w.wide] : [])), 'wide', 'wider', 'narrower'), ...grew(all.flatMap(w => (w.high ? [w.high] : [])), 'high', 'taller', 'less tall')])]
}

type Told = Finding & { readonly keys: readonly string[] }
const moves = (f: Finding) => f.kind === 'size' || f.kind === 'place'

/** Both ways of a move, and both sides of a box, are one. */
function joined(findings: readonly Finding[]): Told[] {
  const all = new Map<string, Told>()
  for (const f of findings) {
    if (f.untold) continue
    const id = moves(f) ? `${f.kind} ${f.thing?.mark ?? ''}` : `${all.size}`, known = all.get(id)
    if (!known) { all.set(id, { ...f, keys: [f.key, ...(f.speaks ?? [])] }); continue }
    const what: What = 'right' in known.what && 'right' in f.what ? { right: known.what.right + f.what.right, down: known.what.down + f.what.down } : { ...known.what, ...f.what }
    all.set(id, { ...known, keys: [...known.keys, f.key], what })
  }
  return [...all.values()]
}

/** How far it went to the right and down, or how much wider and higher it is. */
const stepsOf = (what: What): readonly number[] => ('text' in what ? [] : 'right' in what ? [what.right, what.down] : [delta(what.wide), delta(what.high)])
const farOf = ({ what }: Finding) => ('text' in what ? [what.enclosed ?? 0, what.always ?? '', what.text].flat().join(' ') : stepsOf(what).map(Math.round).join(' '))

/** A finding with its place among all, and all that was written that it leads back to. `pushed` is what moved or grew because something else did. */
type Led = Told & { readonly i: number; readonly because: readonly string[]; readonly roots: readonly string[]; readonly pushed: boolean }

/** Whether it says of something new where that lies, and not only what its words look like now. */
const isNew = ({ kind, thing }: Finding): boolean => !!thing && !thing.was && (kind === 'wrote' || kind === 'words')
/** Of all that is new, where it lies in each frame or that it is not drawn there. */
function spread(frames: readonly Framed[]): ReadonlyMap<string, string> {
  const all = new Map<string, string>()
  for (const { findings } of frames) for (const f of findings) if (f.thing && isNew(f)) all.set(f.thing.mark, `${all.get(f.thing.mark) ?? ''} ${farOf(f)}`)
  return all
}

/** Findings of which this is the same are told in one line. What is new shares one in every frame or in none, or it would be told in several. */
function alikeBy(f: Led, lies: ReadonlyMap<string, string>): string | number {
  if (!f.thing || f.kind === 'lost') return f.i
  // What came of a class for each of several that were given it is one line, so there each is only called itself. A box and what holds it grew for the same reason only by their names.
  const { mark } = f.thing, unnamed = ITS_OWN.has(f.kind) || f.roots.length === 1
  // What was written of several elements in the sheet is told in one line, and what was written of them in parts in another.
  const by = f.kind === 'wrote' && f.root ? !f.key.startsWith('<') : f.roots.map(key => (unnamed && key === mark ? 'itself' : key)).sort().join(' ')
  return `${f.kind} ${by} ${farOf(f)}${isNew(f) ? lies.get(mark) ?? '' : ''}`
}

/** Findings that are told together in one frame, in the order of the page. */
type Way = readonly Led[]
function waysOf({ findings, trace }: Framed, lies: ReadonlyMap<string, string>): ReadonlyMap<string | number, Way> {
  /** What was written and is no element: names with those made of them, and rules. An element that was written says its own place. */
  const given = new Set(findings.flatMap(f => (f.kind === 'made' || (f.root && !f.thing) ? [f.key] : [])))
  const all = joined(findings).map((f, i): Led => {
    const traces = f.keys.map(trace), because = traces.flatMap(t => [...t.because]), roots = [...new Set(traces.flatMap(t => [...t.roots]))].sort()
    return { ...f, i, because, roots, pushed: moves(f) && roots.length > 0 && !because.some(key => given.has(key)) }
  })
  return Map.groupBy(all, f => alikeBy(f, lies))
}

/** What an element says and wears is no matter of the frame, as its place and its lines are. */
const ITS_OWN: ReadonlySet<Kind> = new Set(['wrote', 'words', 'letters', 'colour', 'look'])
/**
 * A frame that does not draw an element finds nothing of it. The element is told
 * there all the same, with those that came out otherwise in the same way. Or
 * these would have another line in each frame, with other elements in it.
 */
function together(frames: readonly Framed[], found: readonly ReadonlyMap<string | number, Way>[]): readonly (readonly Way[])[] {
  const [one] = frames, { before, after } = one?.laid ?? {}, looks = (side: typeof before) => Object.keys(side?.worn.looks ?? {})
  /** The order of the text, and then those that are gone. */
  const order = new Map([...looks(after), ...looks(before).map(mark => `was ${mark}`)].map((mark, i) => [mark, i]))
  return found.map((here, i) => {
    const { things, page } = frames[i]!.laid, known = new Set([...page, ...things].map(t => t.mark))
    return [...here].map(([id, way]): Way => {
      if (typeof id === 'number' || !ITS_OWN.has(way[0]!.kind)) return way
      const more = new Map(found.flatMap(there => there.get(id) ?? []).flatMap(f => (f.thing && !known.has(f.thing.mark) ? [[f.thing.mark, f]] : [])))
      for (const { thing } of way) more.delete(thing!.mark)
      return more.size ? [...way, ...more.values()].sort((a, b) => placeIn(order, a.thing!.mark) - placeIn(order, b.thing!.mark)) : way
    })
  })
}

const grouped = (way: Way): Pick<Group, 'keys' | 'because' | 'rooted' | 'itself'> => ({
  keys: way.flatMap(f => f.keys), because: new Set(way.flatMap(f => f.because)), rooted: way.some(f => f.roots.length > 0), itself: way.flatMap(f => (f.pushed ? [] : f.thing ?? [])),
})
function groupOf(way: Way): Group {
  const first = way[0]!
  const group = {
    ...grouped(way), kind: first.kind, key: moves(first) ? `${first.thing!.mark} ${first.kind}` : first.key, things: way.flatMap(f => f.thing ?? []),
    who: first.who ?? '', always: 'text' in first.what ? first.what.always ?? '' : '', said: said(way.map(f => f.what)),
  }
  // Count only what came or went with each element. The quoted words may say the same thing.
  if (!('text' in first.what) || !first.what.enclosed) return group
  const n = first.what.enclosed
  return { ...group, always: `${group.always}, with ${n} element${n > 1 ? 's' : ''} in ${way.length > 1 ? 'each' : 'it'}` }
}

/** The order of the page. Those that the first frame does not have come last. */
type Order = ReadonlyMap<string, number>
const placeIn = (order: Order, mark: string) => order.get(mark) ?? order.size

/** More ways than these to have moved or grown in one frame are told by how many elements did, and by how far the furthest went. */
const FEW = 3
function groupsOf(frames: readonly Framed[], order: Order): readonly (readonly Group[])[] {
  const lies = spread(frames), ways = together(frames, frames.map(one => waysOf(one, lies))), groups = ways.map(all => all.filter(([f]) => !moves(f!)).map(groupOf))
  // What leads back to what was written is never told together with what nothing explains.
  for (const rooted of [true, false]) {
    const each = ways.map(all => all.filter(([f]) => moves(f!) && (f!.roots.length > 0) === rooted))
    if (each.every(all => all.length <= FEW)) { each.forEach((all, i) => groups[i]!.push(...all.map(groupOf))); continue }
    const flow = each.map(all => all.flat()), kinds = new Set(flow.flat().map(f => f.kind)), did = [...(kinds.has('place') ? ['moved'] : []), ...(kinds.has('size') ? ['changed size'] : [])].join(' or ')
    const things = [...new Map(flow.flat().map(f => [f.thing!.mark, f.thing!])).values()].sort((a, b) => placeIn(order, a.mark) - placeIn(order, b.mark))
    flow.forEach((all, i) => {
      const furthest = all.reduce((most, f) => Math.max(most, ...stepsOf(f.what).map(Math.abs)), 0)
      // Which ones they are, and where, helps only where their author has to look for a reason.
      if (all.length) groups[i]!.push({
        ...grouped(all), ...(rooted ? { itself: [] } : {}), kind: 'place', key: rooted ? 'page place' : `${things[0]!.mark} place`, things, who: rooted ? `${things.length} elements` : '', always: '',
        said: [did, `by up to ${px(furthest)}px`],
      })
    })
  }
  return groups
}

/** What the same elements did is told in one line. */
const TOGETHER: readonly Kind[] = ['words', 'lines', 'letters', 'colour', 'look', 'size', 'place']

interface Line extends Pick<Group, 'key' | 'kind' | 'things' | 'who' | 'always'> {
  /** The place of its first element on the page. */
  readonly at: number
  /** What is said of each kind in each frame. */
  readonly said: Map<Kind, Map<string, readonly string[]>>
  readonly because: Set<string>
  /** The marks of the elements that a changed name shows in. */
  readonly shown: Set<string>
  /** Of each frame, the marks of the elements that it is seen at. */
  readonly seen: Map<string, Set<string>>
}

/** The same in every frame, so that a line is found again in the next one. */
function idOf({ kind, key, things, who, always, said, rooted }: Group): string {
  const of = `${who} ${things.map(t => t.mark).join(' ')}`
  if (TOGETHER.includes(kind)) return `${of} ${rooted}`
  // What is said differs from frame to frame where something else tells which one it is.
  return `${kind} ${key} ${of} ${always} ${who || always || !things.length ? '' : said.join(' ')}`
}

/** What is the same in all frames first, and then each frame with what only it has. */
function phrased(said: Line['said'], frames: number): string {
  const kinds = [...said].sort((a, b) => KINDS.indexOf(a[0]) - KINDS.indexOf(b[0])), everywhere: string[] = [], own = new Map<string, string[]>()
  for (const [, byFrame] of kinds) {
    const same = byFrame.size === frames ? [...byFrame.values()].reduce((some, texts) => some.filter(text => texts.includes(text))) : []
    everywhere.push(...same)
    for (const [frame, texts] of byFrame) { const rest = texts.filter(text => !same.includes(text)); if (rest.length) own.set(frame, [...(own.get(frame) ?? []), ...rest]) }
  }
  const still = (text: string) => Number(text.endsWith('as before'))
  const alike = [...Map.groupBy(own, ([, texts]) => texts.join(', '))].sort((a, b) => still(a[0]) - still(b[0]))
  return [...(everywhere.length ? [everywhere.join(', ')] : []), ...alike.map(([text, all]) => `${text} at ${listed(all.map(([frame]) => frame))}`)].join('; ')
}

const NOWHERE: ReadonlySet<string> = new Set()
/** Where these lie in one of the drawings. What stands in another one of them is seen with that. */
function spotsOf({ frame, laid: { things, boxes: { holder } } }: Framed, marks: ReadonlySet<string>, side: 'was' | 'is'): Spot[] {
  const all = new Set(things.filter(t => marks.has(t.mark)))
  const isHeld = (thing: Thing): boolean => { for (let h = holder(thing, side); h; h = holder(h, side)) if (all.has(h)) return true; return false }
  return [...all].flatMap(t => { const node = t[side]?.node; return node?.w && node.h && !isHeld(t) ? [{ frame, x: node.x, y: node.y, width: node.w, height: node.h }] : [] })
}

const plural = (text: string) => text.replace(/^(is|was|says|has)\b/, verb => ({ is: 'are', was: 'were', says: 'say', has: 'have' })[verb] ?? verb)

/** What is said of the element `of` alone does not name it: that is for whoever tells of nothing but it. */
export function lines(frames: readonly Framed[], of?: string): Changed[] {
  const found = new Map<string, Line>(), speaks = new Map<string, Line>(), [one] = frames, order = new Map(one?.laid.things.map((t, i) => [t.mark, i]))
  const see = ({ seen }: Line, frame: string, things: readonly Thing[]) => { const marks = seen.get(frame) ?? new Set<string>(); for (const t of things) marks.add(t.mark); seen.set(frame, marks) }
  /** The order of the text before. In it stand those that are gone. */
  const then = new Map(Object.keys(one?.laid.before.worn.looks ?? {}).map((mark, i) => [mark, i])), groups = groupsOf(frames, order)
  const parted = frames.flatMap(({ frame }, i) => groups[i]!.map(group => {
    const id = idOf(group), at = order.get(group.things[0]?.mark ?? '') ?? found.size
    const line = found.get(id) ?? { ...group, at, said: new Map<Kind, Map<string, readonly string[]>>(), because: new Set<string>(), shown: new Set<string>(), seen: new Map<string, Set<string>>() }
    found.set(id, line)
    see(line, frame, group.itself)
    line.said.set(group.kind, (line.said.get(group.kind) ?? new Map<string, readonly string[]>()).set(frame, group.said))
    for (const key of group.keys) speaks.set(`${frame} ${key}`, line)
    return { frame, group, line }
  }))
  // What a line hangs on goes by the key of the line that speaks for it.
  for (const { frame, group, line } of parted) for (const b of group.because) {
    const key = speaks.get(`${frame} ${b}`)?.key ?? b
    if (key !== line.key) line.because.add(key)
  }
  for (const { frame, findings } of frames) for (const { shows = [], thing } of findings) for (const name of shows) {
    const line = speaks.get(`${frame} ${name}`)
    if (!thing || !line) continue
    line.shown.add(thing.mark)
    see(line, frame, [thing])
  }

  const named = (things: readonly Thing[]): string => {
    if (things.length === 1) return things[0]!.mark === of ? '' : called(things[0]!)
    const gone = things.every(t => !t.is), names = things.map(t => (gone ? t.was!.mark : t.mark))
    const told = marks(names, gone ? then : order)
    return /^\S+ to \S+$/.test(told) && !gone ? `${things.length} elements from ${told}` : `${things.length} elements (${told}${gone ? ' before' : ''})`
  }
  const shownOn = (all: ReadonlySet<string>): string => {
    const inIt = [...all].filter(mark => !ROOTS.includes(mark)).sort((a, b) => placeIn(order, a) - placeIn(order, b))
    return all.size ? `; on ${listed([...(inIt.length < all.size ? ['the page'] : []), ...(inIt.length ? [marks(inIt, order)] : [])])}` : ''
  }
  const first = (a: Line, b: Line) => KINDS.indexOf(a.kind) - KINDS.indexOf(b.kind) || a.at - b.at
  return [...found.values()].sort(first).map(({ key, kind, who, things, always, said, because, shown, seen }) => {
    const subject = who || (things.length ? named(things) : ''), whole = [always, phrased(said, frames.length)].filter(Boolean).join(kind === 'rule' ? '; ' : ': ')
    const [was, is] = (['was', 'is'] as const).map(side => frames.flatMap(one => spotsOf(one, seen.get(one.frame) ?? NOWHERE, side)))
    return {
      key, because: [...because], say: `${[subject, things.length > 1 ? plural(whole) : whole].filter(Boolean).join(' ')}${shownOn(shown)}`,
      ...(was?.length ? { was } : {}), ...(is?.length ? { is } : {}),
    }
  })
}
