// What a page looks like while something happens to it. One element of each kind
// is put into a state, and told is what changes, how much of that is seen, and
// what goes wrong only then. The draft stays as it is.
import { type Cell, sets, type Sheet } from './board.ts'
import type { Built } from './built.ts'
import { inFrame } from './difference/differ.ts'
import type { Finding, Kind } from './difference/finding.ts'
import type { Laid } from './difference/laid.ts'
import type { Framed } from './difference/lines.ts'
import { type Box, reached } from './difference/pixels.ts'
import { type Able, HELD, readAble, waitedOn } from './eyes/able.ts'
import type { Browser } from './eyes/browser.ts'
import type { Check, Measured } from './eyes/checks.ts'
import { holding } from './eyes/hold.ts'
import { type Drawing, type Frame, type Region, type Seen, TALLEST } from './eyes/look.ts'
import { readNodes } from './eyes/nodes.ts'
import { type Noticed, noticed } from './eyes/noticed.ts'
import { readWorn } from './eyes/worn.ts'
import { MARK, OF, OURS } from './expand.ts'
import type { Keep } from './foundation.ts'
import { lengthOf } from './frames.ts'
import { type Broken, brokenNow, fresh, inPlace } from './fresh.ts'
import type { State } from './protocol.ts'
import { remember, type Remembered } from './remember.ts'
import type { Values } from './values.ts'

export interface Asked {
  readonly state: State
  /** The mark of an element, or all of the page. */
  readonly at: string | undefined
  /** How large the elements are shown. */
  readonly scale: number
}

/** A page at rest, and what it takes to look at it again. */
export interface Stage {
  readonly browser: Browser
  readonly drawing: Drawing
  readonly seen: Seen
  /** Lays it out as it is now, with the fonts that it asks for now. */
  readonly dress: (frame: Frame) => Promise<void>
  readonly built: Built
  readonly values: Values
  /** What its foundation promises. */
  readonly promises: readonly Keep[]
  readonly lang: string
}

/** An element that was put into the state, or out of it where it is written so. */
export interface Tried extends Able {
  /** From how it is at rest to how it is in the state, without what the element around it brings about by itself. */
  readonly changes: Framed
  /** What of that is seen. */
  readonly noticed: Noticed
  /** The animations that begin with it, by their names. */
  readonly moves: readonly string[]
}

export interface States {
  readonly tried: readonly Tried[]
  /** What goes wrong only in the state. */
  readonly flaws: readonly Measured[]
  readonly broken: Broken
  /** The marks of others that can be so: of further kinds, and of those that are not drawn at rest. */
  readonly left: readonly string[]
  readonly unseen: readonly string[]
  /** Each of them at rest, and beside that in the state, at so much of its size on the page. */
  readonly picture: Sheet
}
/** There is no such element, or nothing there can be so but these, which are not drawn. */
export interface Nothing { readonly missing: boolean; readonly unseen: readonly string[] }

/** So many kinds of elements are tried at once. */
export const MOST = 24
/** In px around an element, enough for a ring and for what lies next to it. */
const MARGIN = 24

/** What is told of two drafts and says nothing of one page. */
const OF_DRAFTS: ReadonlySet<Kind> = new Set(['page', 'name', 'wrote', 'rule', 'lost', 'pixels', 'made'])
/** What changes the look of a place, and not only where it lies. */
const LOOKS: ReadonlySet<Kind> = new Set(['shown', 'words', 'letters', 'colour', 'look'])
const NO_NAMES: ReadonlySet<string> = new Set()
const said = ({ key, what }: Finding): string => `${key} ${JSON.stringify(what)}`

/** These elements and all that they hold. What holds an element stands before it in the list, and the page itself is not in it. */
function withAll({ things, text }: Laid, marks: Iterable<string>): Set<string> {
  const all = new Set(marks)
  for (const t of things) if (all.has(text.holder(t)?.mark ?? 'body')) all.add(t.mark)
  return all
}

export const spanned = (boxes: readonly Box[]): Box => ({
  x: Math.min(...boxes.map(b => b.x)), y: Math.min(...boxes.map(b => b.y)), right: Math.max(...boxes.map(b => b.right)), bottom: Math.max(...boxes.map(b => b.bottom)),
})

/** What of it lies on a page of this size, and a point of the page at least. */
export function clipped({ x, y, right, bottom }: Box, { width, height }: Pick<Region, 'width' | 'height'>): Region {
  const left = Math.min(Math.max(0, Math.floor(x)), width - 1), top = Math.min(Math.max(0, Math.floor(y)), height - 1)
  return { x: left, y: top, width: Math.max(1, Math.min(width, Math.ceil(right)) - left), height: Math.max(1, Math.min(height, Math.ceil(bottom)) - top) }
}

/** Where to look: around the element and all that changes its look with it, as far as one screen shows that. */
function regionOf({ box, seat }: Able, { laid, findings }: Framed, { width, height }: Frame, long: number): Region {
  const page = { width, height: long }
  const around = (x: number, y: number, w: number, h: number): Box => ({ x: x - MARGIN, y: y - MARGIN, right: x + w + MARGIN, bottom: y + h + MARGIN })
  const itself = laid.things.find(t => t.mark === seat)
  const own = spanned([around(box.x, box.y, box.width, box.height), ...[itself?.was?.node, itself?.is?.node].flatMap(n => (n ? [around(n.x, n.y, n.w, n.h)] : []))])
  const others = findings.flatMap(({ kind, thing }): Box[] => {
    if (!thing || !LOOKS.has(kind)) return []
    return laid.page.includes(thing) ? [{ x: 0, y: 0, right: width, bottom: long }] : [thing.was, thing.is].flatMap(one => (one && reached(one, true)) ?? [])
  })
  // A dialog can open far away from its button. What reaches further than a screen is seen as from the element on.
  const ways = [spanned([own, ...others]), ...(others.length ? [spanned(others)] : [])].map(way => clipped(way, page)), top = Math.max(0, Math.floor(own.y))
  return ways.find(r => r.height <= height) ?? clipped({ x: 0, y: top, right: width, bottom: top + height }, page)
}

/** Something else gives way to it, or comes or goes with it. */
function pushes({ mark, changes: { laid, findings } }: Tried): boolean {
  const own = withAll(laid, [mark])
  return findings.some(({ kind, thing }) => kind === 'shown' || ((kind === 'size' || kind === 'place') && thing && !own.has(thing.mark)))
}

/** Those that leave all else as it is are drawn together, but for one that stands in another. */
function groupsOf(tried: readonly Tried[], state: State): Tried[][] {
  const alone = (one: Tried) => state === 'open' || state === 'checked' || pushes(one)
  const above = ({ around }: Tried): readonly string[] => { const up = tried.find(t => t.mark === around); return up ? [up.mark, ...above(up)] : [] }
  const groups: Tried[][] = []
  for (const one of tried) {
    const up = above(one), group = alone(one) ? undefined : groups.find(all => !all.some(o => alone(o) || up.includes(o.mark)))
    if (group) group.push(one); else groups.push([one])
  }
  return groups
}

/**
 * The marks of all that came out otherwise, by itself or by the look of what
 * holds it. What lies under a menu or in the shade of a dialog did not, and the
 * button that opened it lies there too.
 */
function touched({ mark, seat, changes: { laid, findings } }: Tried, state: State): string[] {
  const marks = (all: readonly Finding[]) => all.flatMap(f => f.thing?.mark ?? [])
  return [...marks(findings), ...withAll(laid, [...(state === 'open' ? [] : [mark, seat]), ...marks(findings.filter(f => LOOKS.has(f.kind)))])]
}

/** Only one element at a time can be so, and with it what holds it. */
const ONE_BY_ONE: ReadonlySet<State> = new Set(['hover', 'focus', 'pressed'])
const PALE: ReadonlySet<Check> = new Set(['contrast', 'contrast.large'])
/** The spaces in a row are uneven while one of its cards is lifted, and what cannot be used may be pale (WCAG 1.4.3). */
const allowed = (state: State, check: Check): boolean => check === 'uneven' || (state === 'disabled' && PALE.has(check))

export async function inState({ browser, drawing, seen, dress, built, values, promises }: Stage, { state, at, scale: wanted }: Asked): Promise<States | Nothing> {
  const { frame, whole, worn: { rules } } = seen
  // None of the pictures is larger than a screen, and that has to find room in one.
  const scale = Math.min(wanted, TALLEST / Math.max(frame.width, frame.height))
  const found = await drawing.run(readAble, state, at ?? null, waitedOn(rules, state), rules.map(r => r.selector).join(' '), whole.height, MARK, HELD)
  if (!found?.able.length) return { missing: !found, unseen: found?.unseen ?? [] }
  const able = found.able.slice(0, MOST), hold = await holding(drawing)
  // Where its lines break is not read again in each state, and its points are compared only where something changes.
  const rest: Remembered = { ...remember({ seen }, values, built), lined: {} }, marks = { to: new Map(Object.keys(rest.worn.looks).map(m => [m, m])) }
  const lay = async (): Promise<void> => { await dress(frame); await drawing.settle() }
  const now = async (): Promise<Remembered> => {
    await lay()
    const nodes = await drawing.run(readNodes, MARK), worn = await drawing.run(readWorn, MARK, OF, OURS)
    return { ...rest, nodes, worn, long: lengthOf(frame, await drawing.run(() => document.documentElement.scrollHeight)) }
  }
  const shoot = async (region: Region) => ({ pixels: await drawing.pixels(region), picture: await drawing.picture(region, scale) })

  const held: (Omit<Tried, 'noticed'> & { readonly all: readonly Finding[]; readonly region: Region; readonly shot: Awaited<ReturnType<typeof shoot>> })[] = []
  for (const [i, one] of able.entries()) {
    const moves = await hold.put(state, [i]), then = await now(), framed = one.was ? inFrame(then, rest, marks, NO_NAMES) : inFrame(rest, then, marks, NO_NAMES)
    const all = framed.findings.filter(f => !f.untold && !OF_DRAFTS.has(f.kind)), above = new Set(held.find(h => h.mark === one.around)?.all.map(said))
    const region = regionOf(one, { ...framed, findings: all }, frame, Math.min(TALLEST, Math.max(rest.long, then.long)))
    held.push({ ...one, moves, all, changes: { ...framed, findings: all.filter(f => !above.has(said(f))) }, region, shot: await shoot(region) })
    await hold.back()
  }
  await lay()
  const tried: Tried[] = [], cells: [Cell, Cell][] = []
  for (const { shot, region, all: _, ...one } of held) {
    const still = await shoot(region), [before, after] = one.was ? [shot, still] : [still, shot], size = { width: region.width * scale, height: region.height * scale }
    tried.push({ ...one, noticed: noticed(before.pixels, after.pixels, one.box.width / 2) })
    cells.push([{ ...size, picture: before.picture, label: one.mark }, { ...size, picture: after.picture, label: state }])
  }

  const flaws: Measured[] = [], broken = new Map<string, string>()
  // The page at rest has shown those of what is written so.
  for (const group of groupsOf(tried.filter(t => !t.was && t.noticed.points), state)) {
    await hold.put(state, group.map(one => tried.indexOf(one)))
    await lay()
    // The page as a whole has no mark.
    const then = await drawing.see(frame), there = new Set(['body', ...group.flatMap(one => touched(one, state))])
    await hold.back()
    for (const [promise, say] of brokenNow(promises, values, seen, then, group.length === 1 || !ONE_BY_ONE.has(state))) if (!broken.has(promise)) broken.set(promise, say)
    flaws.push(...fresh([...seen.measured, ...flaws], then.measured, inPlace).filter(({ check, at }) => !allowed(state, check) && (at === undefined || there.has(at.split(' > ')[0]!))))
  }
  const { shown: [least, most], ...sheet } = await sets(browser, cells)
  return { tried, flaws, broken, left: found.able.slice(MOST).map(a => a.mark), unseen: found.unseen, picture: { ...sheet, shown: [least * scale, most * scale] } }
}
