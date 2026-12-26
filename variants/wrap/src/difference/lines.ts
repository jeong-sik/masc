// Findings become lines. Elements that did the same for the same reason share
// one, what the same elements did stands together, and what is the same in
// every frame is told once.
import type { Changed } from '../protocol.ts'
import { type Finding, type Kind, KINDS, type Step, type Traced, type What } from './finding.ts'
import type { Laid, Thing } from './laid.ts'
import { between, called, listed, marks, px, step } from './say.ts'

export interface Framed { readonly frame: string; readonly laid: Laid; readonly findings: readonly Finding[]; readonly trace: (key: string) => Traced }

/** What some elements did in one frame, for the same reason. */
interface Group {
  readonly kind: Kind
  /** That of the first. */
  readonly key: string
  readonly things: readonly Thing[]
  readonly who: string
  readonly always: string
  readonly said: string
  /** All findings that it speaks for, and those that they hang on. */
  readonly keys: readonly string[]
  readonly because: ReadonlySet<string>
  readonly rooted: boolean
}

/** More ways than these to have moved or grown are told as one, from the least to the most. */
const FEW = 3

const delta = (s: Step | undefined) => (s ? Math.round((s[1] - s[0]) * 10) / 10 : 0)

function went(steps: readonly number[], on: string, back: string): string[] {
  if (steps.every(s => px(s) === '0')) return []
  const way = steps.every(s => s >= 0) ? on : steps.every(s => s <= 0) ? back : `${on} or ${back}`
  return [`${way} by ${between(steps)}`]
}

/** Of several elements some can be as wide as they were, and others as high. Those have no step here. */
function grew(steps: readonly (Step | undefined)[], side: string, more: string, less: string): string[] {
  const own = steps.flatMap(s => (s ? [s] : [])), all = own.length === steps.length, by = own.map(delta), [one] = own
  if (!one) return []
  // Those that were alike and are alike are told by what they are.
  if (all && own.every(s => step(s[0], s[1]) === step(one[0], one[1]))) return [`${step(one[0], one[1])} ${side}`]
  const way = by.every(n => n > 0) ? more : by.every(n => n < 0) ? less : `${more} or ${less}`
  return [`${all ? '' : 'some '}${between(by)} ${way}`]
}

function said(whats: readonly What[]): string {
  const [first] = whats
  if (!first || 'text' in first) return first?.text ?? ''
  if ('right' in first) {
    const all = whats.flatMap(w => ('right' in w ? [w] : []))
    return `moved ${listed([...went(all.map(w => w.down), 'down', 'up'), ...went(all.map(w => w.right), 'right', 'left')])}`
  }
  const all = whats.flatMap(w => ('text' in w || 'right' in w ? [] : [w]))
  return listed([...grew(all.map(w => w.wide), 'wide', 'wider', 'narrower'), ...grew(all.map(w => w.high), 'high', 'taller', 'less tall')])
}

type Told = Finding & { readonly keys: readonly string[] }
const moves = (f: Finding) => f.kind === 'size' || f.kind === 'place'

/** Both ways of a move, and both sides of a box, are one. */
function joined(findings: readonly Finding[]): Told[] {
  const all = new Map<string, Told>()
  for (const f of findings) {
    if (f.untold) continue
    const id = moves(f) ? `${f.kind} ${f.thing?.mark ?? ''}` : `${all.size}`, known = all.get(id)
    if (!known) { all.set(id, { ...f, keys: [f.key] }); continue }
    const what: What = 'right' in known.what && 'right' in f.what ? { right: known.what.right + f.what.right, down: known.what.down + f.what.down } : { ...known.what, ...f.what }
    all.set(id, { ...known, keys: [...known.keys, f.key], what })
  }
  return [...all.values()]
}

/** How far it went to the right and down, or how much wider and higher it is. */
const stepsOf = (what: Exclude<What, { readonly text: string }>): readonly number[] => ('right' in what ? [what.right, what.down] : [delta(what.wide), delta(what.high)])
const wayOf = ({ what }: Finding) => ('text' in what ? '' : stepsOf(what).map(n => (Math.abs(n) < 0.5 ? 0 : Math.sign(n))).join(' '))
const farOf = ({ what }: Finding) => ('text' in what ? `${what.always ?? ''} ${what.text}` : stepsOf(what).map(Math.round).join(' '))

/** A finding with its place among all, and all that was written that it leads back to. */
type Led = Told & { readonly i: number; readonly because: readonly string[]; readonly roots: string }

/** Findings of which this is the same are told in one line. */
function alikeBy(f: Led): string | number {
  if (!f.thing || f.kind === 'lost') return f.i
  // What was written of several elements in the sheet is told in one line, and what was written of them in parts in another.
  const by = f.kind === 'wrote' && f.root ? !f.key.startsWith('<') : f.roots
  return `${f.kind} ${by} ${wayOf(f)} ${farOf(f)}`
}

/** More than a few ways to have moved become one, where they are the same by this. */
function fewer(ways: readonly (readonly Led[])[], by: (f: Led) => string): (readonly Led[])[] {
  const alike = Map.groupBy(ways, ([f]) => (f && moves(f) ? `${f.kind} ${f.roots} ${by(f)}` : f?.i))
  return [...alike.values()].flatMap((all): readonly (readonly Led[])[] => (all.length > FEW ? [all.flat()] : all))
}

function groupsOf({ findings, trace }: Framed): Group[] {
  const all = joined(findings).map((f, i): Led => {
    const traces = f.keys.map(trace)
    return { ...f, i, because: traces.flatMap(t => [...t.because]), roots: [...new Set(traces.flatMap(t => [...t.roots]))].sort().join(' ') }
  })
  // First those that went the same way, and then all.
  return fewer(fewer([...Map.groupBy(all, alikeBy).values()], wayOf), () => '').map((list): Group => {
    const ordered = list.toSorted((a, b) => a.i - b.i), first = ordered[0]!
    return {
      kind: first.kind,
      key: moves(first) ? `${first.thing!.mark} ${first.kind}` : first.key,
      things: ordered.flatMap(f => f.thing ?? []),
      who: first.who ?? '',
      always: 'text' in first.what ? first.what.always ?? '' : '',
      said: said(ordered.map(f => f.what)),
      keys: ordered.flatMap(f => f.keys),
      because: new Set(ordered.flatMap(f => f.because)),
      rooted: first.roots !== '',
    }
  })
}

/** What the same elements did is told in one line. */
const TOGETHER: readonly Kind[] = ['words', 'lines', 'letters', 'colour', 'look', 'size', 'place']

interface Line extends Pick<Group, 'key' | 'kind' | 'things' | 'who' | 'always'> {
  /** The place of its first element on the page. */
  readonly at: number
  /** What is said of each kind in each frame. */
  readonly said: Map<Kind, Map<string, string>>
  readonly because: Set<string>
}

/** The same in every frame, so that a line is found again in the next one. */
function idOf({ kind, key, things, who, always, said, rooted }: Group): string {
  const of = `${who} ${things.map(t => t.mark).join(' ')}`
  if (TOGETHER.includes(kind)) return `${of} ${rooted}`
  // What is said differs from frame to frame where something else tells which one it is.
  return `${kind} ${key} ${of} ${always} ${who || always || !things.length ? '' : said}`
}

/** What is the same in all frames first, and then each frame with what only it has. */
function phrased(said: Line['said'], frames: number): string {
  const kinds = [...said].sort((a, b) => KINDS.indexOf(a[0]) - KINDS.indexOf(b[0])), everywhere: string[] = [], own = new Map<string, string[]>()
  for (const [, byFrame] of kinds) {
    if (byFrame.size === frames && new Set(byFrame.values()).size === 1) { everywhere.push([...byFrame.values()][0]!); continue }
    for (const [frame, text] of byFrame) if (text) own.set(frame, [...(own.get(frame) ?? []), text])
  }
  const still = (text: string) => Number(text.endsWith('as before'))
  const alike = [...Map.groupBy(own, ([, texts]) => texts.join(', '))].sort((a, b) => still(a[0]) - still(b[0]))
  return [...(everywhere.some(Boolean) ? [everywhere.join(', ')] : []), ...alike.map(([text, all]) => `${text} at ${listed(all.map(([frame]) => frame))}`)].join('; ')
}

const plural = (text: string) => text.replace(/^(is|was|says|has)\b/, verb => ({ is: 'are', was: 'were', says: 'say', has: 'have' })[verb] ?? verb)

/** What is said of the element `of` alone does not name it: that is for whoever tells of nothing but it. */
export function lines(frames: readonly Framed[], of?: string): Changed[] {
  const found = new Map<string, Line>(), speaks = new Map<string, Line>(), [one] = frames, order = new Map(one?.laid.things.map((t, i) => [t.mark, i]))
  /** The order of the text before. In it stand those that are gone. */
  const then = new Map(Object.keys(one?.laid.before.worn.looks ?? {}).map((mark, i) => [mark, i]))
  const parted = frames.flatMap(framed => groupsOf(framed).map(group => {
    const { frame } = framed, id = idOf(group), at = order.get(group.things[0]?.mark ?? '') ?? found.size
    const line = found.get(id) ?? { ...group, at, said: new Map<Kind, Map<string, string>>(), because: new Set<string>() }
    found.set(id, line)
    line.said.set(group.kind, (line.said.get(group.kind) ?? new Map<string, string>()).set(frame, group.said))
    for (const key of group.keys) speaks.set(`${frame} ${key}`, line)
    return { frame, group, line }
  }))
  // What a line hangs on goes by the key of the line that speaks for it.
  for (const { frame, group, line } of parted) for (const b of group.because) {
    const key = speaks.get(`${frame} ${b}`)?.key ?? b
    if (key !== line.key) line.because.add(key)
  }

  const named = (things: readonly Thing[]): string => {
    if (things.length === 1) return things[0]!.mark === of ? '' : called(things[0]!)
    const gone = things.every(t => !t.is), names = things.map(t => (gone ? t.was!.mark : t.mark))
    const told = marks(names, gone ? then : order)
    return /^\S+ to \S+$/.test(told) && !gone ? `${things.length} elements from ${told}` : `${things.length} elements (${told}${gone ? ' before' : ''})`
  }
  const first = (a: Line, b: Line) => KINDS.indexOf(a.kind) - KINDS.indexOf(b.kind) || a.at - b.at
  return [...found.values()].sort(first).map(({ key, kind, who, things, always, said, because }) => {
    const subject = who || (things.length ? named(things) : ''), whole = [always, phrased(said, frames.length)].filter(Boolean).join(kind === 'rule' ? '; ' : ': ')
    return { key, because: [...because], say: [subject, things.length > 1 ? plural(whole) : whole].filter(Boolean).join(' ') }
  })
}
