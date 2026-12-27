// What a page looks like while something happens to it. One element of each kind
// is put into a state, and told is what changes, how much of that is seen, and
// what goes wrong only then. The draft stays as it is.
import type { A11yCheck } from './a11y.ts'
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
import { allOf, type Drawing, type Frame, type Region, type Seen, TALLEST } from './eyes/look.ts'
import { readNodes } from './eyes/nodes.ts'
import { type Noticed, noticed } from './eyes/noticed.ts'
import type { Pixels } from './eyes/png.ts'
import { BEGINS, readWorn } from './eyes/worn.ts'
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
  /** Structured WCAG 2.4.11/2.4.13 focus indicator checks (present when state is 'focus'). */
  readonly focusChecks?: readonly A11yCheck[]
  /** The marks of others that can be so: of further kinds, and of those that are not drawn at rest. */
  readonly left: readonly string[]
  readonly unseen: readonly string[]
  /** Each of them at rest, and beside that in the state, at so much of its size on the page. */
  readonly picture: Sheet
}

export const FOCUS_CONTRAST_THRESHOLD = 3.0
export const FOCUS_CONTRAST_RULE = 'WCAG 2.2 2.4.11/2.4.13'

export interface FocusCheckInput {
  readonly mark: string
  readonly noticed: Noticed
  readonly moves?: readonly string[]
  readonly typed?: boolean
  readonly obscured?: boolean
}

/** Evaluates WCAG 2.2 2.4.11/2.4.13 focus indicator visibility and >= 3:1 non-text contrast. */
export function evaluateFocusIndicator({ mark, noticed: seen, moves = [], typed = false, obscured = false }: FocusCheckInput): A11yCheck {
  if (!Number.isFinite(seen.points) || !Number.isFinite(seen.contrast) || seen.points < 0 || seen.contrast < 1) {
    return {
      id: 'focus.contrast',
      rule: FOCUS_CONTRAST_RULE,
      status: 'unmeasurable',
      threshold: FOCUS_CONTRAST_THRESHOLD,
      at: mark,
      say: `focus indicator contrast at ${mark} could not be measured (${FOCUS_CONTRAST_RULE})`,
    }
  }
  const measured = Math.floor(seen.contrast * 100) / 100
  if (obscured) {
    return {
      id: 'focus.contrast',
      rule: FOCUS_CONTRAST_RULE,
      status: 'fail',
      threshold: FOCUS_CONTRAST_THRESHOLD,
      measured,
      at: mark,
      say: `focus indicator at ${mark} is obscured (${FOCUS_CONTRAST_RULE})`,
    }
  }
  if (seen.points === 0 && !moves.length) {
    return {
      id: 'focus.contrast',
      rule: FOCUS_CONTRAST_RULE,
      status: 'fail',
      threshold: FOCUS_CONTRAST_THRESHOLD,
      measured: 1,
      at: mark,
      say: typed
        ? `only the blinking caret shows focus at ${mark} (${FOCUS_CONTRAST_RULE})`
        : `no visible focus indicator at ${mark} (${FOCUS_CONTRAST_RULE})`,
    }
  }
  if (seen.contrast < FOCUS_CONTRAST_THRESHOLD && !moves.length) {
    return {
      id: 'focus.contrast',
      rule: FOCUS_CONTRAST_RULE,
      status: 'fail',
      threshold: FOCUS_CONTRAST_THRESHOLD,
      measured,
      at: mark,
      say: `focus indicator contrast at ${mark} is ${measured}:1, below ${FOCUS_CONTRAST_THRESHOLD}:1 (${FOCUS_CONTRAST_RULE})`,
    }
  }
  return {
    id: 'focus.contrast',
    rule: FOCUS_CONTRAST_RULE,
    status: 'pass',
    threshold: FOCUS_CONTRAST_THRESHOLD,
    measured,
    at: mark,
    say: `focus indicator at ${mark} meets ${FOCUS_CONTRAST_THRESHOLD}:1 at ${measured}:1 (${FOCUS_CONTRAST_RULE})`,
  }
}

/** Measures focus-ring contrast directly from resting and focused pixel buffers. */
export function focusRingContrast(
  before: Pixels,
  after: Pixels,
  line: number,
  mark: string,
  options: { readonly moves?: readonly string[]; readonly typed?: boolean; readonly obscured?: boolean } = {},
): A11yCheck {
  if (
    before.width <= 0 || before.height <= 0 || before.width !== after.width || before.height !== after.height
    || before.channels < 3 || after.channels < 3 || !Number.isFinite(line) || line <= 0
    || before.data.length < before.width * before.height * before.channels
    || after.data.length < after.width * after.height * after.channels
  ) {
    return {
      id: 'focus.contrast',
      rule: FOCUS_CONTRAST_RULE,
      status: 'unmeasurable',
      threshold: FOCUS_CONTRAST_THRESHOLD,
      at: mark,
      say: `focus indicator pixels at ${mark} are invalid or mismatched (${FOCUS_CONTRAST_RULE})`,
    }
  }
  return evaluateFocusIndicator({ mark, noticed: noticed(before, after, line), ...options })
}
/** There is no such element, or nothing there can be so but these, which are not drawn. */
export interface Nothing { readonly missing: boolean; readonly unseen: readonly string[] }

/** So many kinds of elements are tried at once. */
export const MOST = 24
/** In px around an element, enough for a ring and for what lies next to it. */
export const MARGIN = 24

/** What is told of two drafts and says nothing of one page. */
const OF_DRAFTS: ReadonlySet<Kind> = new Set(['page', 'name', 'wrote', 'rule', 'lost', 'pixels', 'made'])
/** What changes the look of a place, and not only where it lies. */
const LOOKS: ReadonlySet<Kind> = new Set(['shown', 'words', 'letters', 'colour', 'look'])
const NO_NAMES: ReadonlySet<string> = new Set()
type Changes = Pick<Framed, 'laid' | 'findings'>

/** The page at rest, to hold it in a state against. Where its lines break is not read again there, and its points are compared only where something changes. */
export const restOf = ({ seen, values, built }: Stage): Remembered => ({ ...remember({ seen }, values, built), lined: {} })
/** What came out otherwise in the second of two drawings of one page. */
export function compared(before: Remembered, after: Remembered): Framed {
  const framed = inFrame(before, after, { to: new Map(Object.keys(before.worn.looks).map(m => [m, m])) }, NO_NAMES)
  return { ...framed, findings: framed.findings.filter(f => !f.untold && !OF_DRAFTS.has(f.kind)) }
}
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

/** Where something looks otherwise. What the page itself wears is seen on all of it. */
export const reachOf = ({ laid, findings }: Changes, { width, height }: Pick<Region, 'width' | 'height'>): Box[] => findings.flatMap(({ kind, thing }): Box[] => {
  if (!thing || !LOOKS.has(kind)) return []
  return laid.page.includes(thing) ? [{ x: 0, y: 0, right: width, bottom: height }] : [thing.was, thing.is].flatMap(one => (one && reached(one, true)) ?? [])
})

/** Where to look: around the element and all that changes its look with it, as far as one screen shows that. */
function regionOf({ box, seat }: Able, changes: Changes, { width, height }: Frame, long: number): Region {
  const page = { width, height: long }, others = reachOf(changes, page)
  const around = (x: number, y: number, w: number, h: number): Box => ({ x: x - MARGIN, y: y - MARGIN, right: x + w + MARGIN, bottom: y + h + MARGIN })
  const itself = changes.laid.things.find(t => t.mark === seat)
  const own = spanned([around(box.x, box.y, box.width, box.height), ...[itself?.was?.node, itself?.is?.node].flatMap(n => (n ? [around(n.x, n.y, n.w, n.h)] : []))])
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
 * The marks of all that came out otherwise with these elements, by itself or by
 * the look of what holds it. What lies under a menu or in the shade of a dialog
 * did not, and the button that opened it lies there too.
 */
export function touched(own: readonly Pick<Able, 'mark' | 'seat'>[], { laid, findings }: Changes, state: State): string[] {
  const marks = (all: readonly Finding[]) => all.flatMap(f => f.thing?.mark ?? [])
  return [...marks(findings), ...withAll(laid, [...(state === 'open' ? [] : own.flatMap(({ mark, seat }) => [mark, seat])), ...marks(findings.filter(f => LOOKS.has(f.kind)))])]
}

/** Only one element at a time can be so, and with it what holds it. */
export const ONE_BY_ONE: ReadonlySet<State> = new Set(['hover', 'focus', 'pressed'])
const PALE: ReadonlySet<Check> = new Set(['contrast', 'contrast.large'])
/** The spaces in a row are uneven while one of its cards is lifted, nobody hears the title and the main part of a page behind an open dialog, and what cannot be used may be pale (WCAG 1.4.3). */
const allowed = (state: State, check: Check): boolean => check === 'uneven' || check === 'heading.first' || check === 'main' || (state === 'disabled' && PALE.has(check))
/** What goes wrong only in the state, at one of the marks that it touches or on the page as a whole, which has none. */
export function wrongIn(state: State, touches: readonly string[], before: readonly Measured[], after: readonly Measured[]): Measured[] {
  const there = new Set(['body', ...touches])
  return fresh(before, after, inPlace).filter(({ check, at }) => !allowed(state, check) && (at === undefined || there.has(at.split(' > ')[0]!)))
}

/** What can be in the state, down to `end`: of each kind one, or all. */
export const ableIn = ({ drawing, seen: { worn: { rules } } }: Stage, state: State, at: string | undefined, end: number, every: boolean) =>
  drawing.run(readAble, state, at ?? null, waitedOn(rules, state), rules.map(r => r.selector).join(' '), end, every, MARK, HELD)

export async function inState(stage: Stage, { state, at, scale: wanted }: Asked): Promise<States | Nothing> {
  const { browser, drawing, seen, dress, values, promises } = stage, { frame } = seen
  // None of the pictures is larger than a screen, and that has to find room in one.
  const scale = Math.min(wanted, TALLEST / Math.max(frame.width, frame.height))
  const found = await ableIn(stage, state, at, allOf(seen).height, false)
  if (!found?.able.length) return { missing: !found, unseen: found?.unseen ?? [] }
  const able = found.able.slice(0, MOST), hold = await holding(drawing), rest = restOf(stage)
  const lay = async (): Promise<void> => { await dress(frame); await drawing.settle() }
  const now = async (): Promise<Remembered> => {
    await lay()
    const nodes = await drawing.run(readNodes, MARK), worn = await drawing.run(readWorn, MARK, OF, OURS, BEGINS)
    return { ...rest, nodes, worn, long: lengthOf(frame, await drawing.run(() => document.documentElement.scrollHeight)) }
  }
  const shoot = async (region: Region) => ({ pixels: await drawing.pixels(region), picture: await drawing.picture(region, scale) })

  const held: (Omit<Tried, 'noticed'> & { readonly all: readonly Finding[]; readonly region: Region; readonly shot: Awaited<ReturnType<typeof shoot>> })[] = []
  for (const [i, one] of able.entries()) {
    const moves = await hold.put(state, [i]), then = await now(), changes = one.was ? compared(then, rest) : compared(rest, then), all = changes.findings
    const above = new Set(held.find(h => h.mark === one.around)?.all.map(said)), region = regionOf(one, changes, frame, Math.max(rest.long, then.long))
    held.push({ ...one, moves, all, changes: { ...changes, findings: all.filter(f => !above.has(said(f))) }, region, shot: await shoot(region) })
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
    const then = await drawing.see(frame)
    await hold.back()
    for (const [promise, say] of brokenNow(promises, values, seen, then, group.length === 1 || !ONE_BY_ONE.has(state))) if (!broken.has(promise)) broken.set(promise, say)
    flaws.push(...wrongIn(state, group.flatMap(one => touched([one], one.changes, state)), [...seen.measured, ...flaws], then.measured))
  }
  const { shown: [least, most], ...sheet } = await sets(browser, cells)
  const focusChecks = state === 'focus'
    ? tried.map(one => evaluateFocusIndicator({
      mark: one.mark, noticed: one.noticed, moves: one.moves, typed: one.typed,
      obscured: flaws.some(f => (f.check === 'covered' || f.check === 'covered.word') && f.at?.split(' > ')[0] === one.mark),
    }))
    : undefined
  return {
    tried, flaws, broken,
    ...(focusChecks === undefined ? {} : { focusChecks }),
    left: found.able.slice(MOST).map(a => a.mark), unseen: found.unseen,
    picture: { ...sheet, shown: [least * scale, most * scale] },
  }
}
