import { isJsonRecord } from '../../lib/wire-decode'
import { modelIdentity, type ModelIdentityIndex } from './addon-role-plan'

const schema = 'masc.lane.workshop-checks.v1'
export interface CheckPointer {
  readonly schema: typeof schema
  readonly revision: string
  readonly draft: boolean
  readonly models: boolean
}
const digest = (x: unknown): x is string => typeof x === 'string' && /^[a-f0-9]{64}$/.test(x)
const line = (x: unknown): x is string => typeof x === 'string' && !!x.trim() && !/\p{Cc}/u.test(x)
const count = (x: unknown): x is number => typeof x === 'number' && Number.isSafeInteger(x) && x >= 0
const finite = (x: unknown): x is number => typeof x === 'number' && Number.isFinite(x)
function one<const T extends readonly string[]>(x: unknown, list: T): x is T[number] {
  return typeof x === 'string' && list.includes(x)
}
export function checkPointer(x: unknown): CheckPointer | undefined {
  if (!isJsonRecord(x) || x.schema !== schema || !digest(x.revision) || typeof x.draft !== 'boolean'
    || typeof x.models !== 'boolean' || (!x.draft && !x.models)) return
  return { schema, revision: x.revision, draft: x.draft, models: x.models }
}

type Rect = readonly [number, number, number, number]
export interface Layout {
  readonly size: readonly [number, number]
  readonly main: Rect
  readonly furniture: readonly Rect[]
  readonly overlap: readonly [number, number] | null
}
interface Finding {
  readonly id: string
  readonly step: string
  readonly title: string
  readonly tip: string
  readonly viewport: string | null
  readonly actions: readonly string[]
  readonly labels?: readonly (string | null)[]
  readonly layout: Layout | null
}
export interface Change {
  readonly change: 'new' | 'found' | 'repeated' | 'cleared' | 'missing'
  readonly before: Finding | null
  readonly after: Finding | null
}
export interface Scan {
  readonly review_tip?: string
  readonly frames?: Readonly<Record<string, string>>
  readonly source: string
  readonly steps: number
  readonly ok: boolean
  readonly faults: number
  readonly spread: { readonly passed: number; readonly total: number } | null
}
interface Movement {
  readonly viewport: string
  readonly total: number
  readonly before: number
  readonly after: number
}
export interface Comparison {
  readonly movements?: readonly Movement[]
  readonly previous: Scan | null
  readonly current: Scan
  readonly changes: readonly Change[]
}

function box(x: unknown): x is Rect {
  if (!Array.isArray(x) || x.length !== 4) return false
  const [left, top, right, bottom] = x
  return finite(left) && finite(top) && finite(right) && finite(bottom) && right >= left && bottom >= top
    && finite(right - left) && finite(bottom - top)
}
function layout(x: unknown): x is Layout {
  return isJsonRecord(x) && Array.isArray(x.size) && x.size.length === 2 && x.size.every(n => finite(n) && n > 0)
    && finite(x.size[0] / x.size[1]) && box(x.main) && Array.isArray(x.furniture) && x.furniture.every(box)
    && (x.overlap === null || (Array.isArray(x.overlap) && x.overlap.length === 2 && x.overlap.every(n => finite(n) && n >= 0)))
}
function finding(x: unknown): x is Finding {
  return isJsonRecord(x) && digest(x.id) && line(x.title) && line(x.step) && line(x.tip)
    && (x.viewport === null || (line(x.viewport) && /^[1-9]\d*x[1-9]\d*$/.test(x.viewport)))
    && Array.isArray(x.actions) && x.actions.every(line) && (x.layout === null || layout(x.layout))
    && (x.labels === undefined || (Array.isArray(x.labels) && x.labels.length === x.actions.length
      && x.labels.every(v => v === null || line(v))))
}
function change(x: unknown): x is Change {
  if (!isJsonRecord(x)) return false
  if (x.change === 'found') return x.before === null && finding(x.after)
  if (x.change === 'missing') return finding(x.before) && x.after === null
  return one(x.change, ['new', 'repeated', 'cleared']) && finding(x.before) && finding(x.after)
    && x.before.id === x.after.id && x.before.viewport === x.after.viewport && x.before.step === x.after.step
}
function scan(x: unknown): Scan | null {
  if (!isJsonRecord(x) || !digest(x.source) || !count(x.steps) || !x.steps || !count(x.faults)
    || x.ok !== (x.faults === 0)) return null
  const s = x.spread
  let spread: Scan['spread'] = null
  if (s !== null) {
    if (!isJsonRecord(s) || !count(s.total) || !s.total || !count(s.passed) || s.passed > s.total
      || s.total - s.passed > x.faults) return null
    spread = { total: s.total, passed: s.passed }
  }
  // A retained screenshot is optional. Its absence cannot erase a measured issue or a vote.
  const frames: Record<string, string> = {}
  if (isJsonRecord(x.frames)) for (const [size, id] of Object.entries(x.frames)) {
    if (/^[1-9]\d*x[1-9]\d*$/.test(size) && digest(id)) frames[size] = id
  }
  return { source: x.source, steps: x.steps, ok: x.ok, faults: x.faults, spread,
    ...(line(x.review_tip) ? { review_tip: x.review_tip } : {}),
    ...(Object.keys(frames).length ? { frames } : {}) }
}
// Supplemental layout measurements cannot remove a recorded finding or vote.
function movements(x: unknown, prior: Scan | null, current: Scan) {
  if (!prior?.spread || !current.spread || prior.source === current.source || !Array.isArray(x) ||
    !x.length || x.length > Math.min(prior.spread.total, current.spread.total)) return
  const rows: Movement[] = []
  const seen = new Set<string>()
  for (const row of x) {
    if (!isJsonRecord(row) || !line(row.viewport) || !/^[1-9]\d*x[1-9]\d*$/.test(row.viewport)
      || !row.viewport.split('x').every(n => Number.isSafeInteger(Number(n))) || seen.has(row.viewport)
      || !count(row.total) || !count(row.before) || !count(row.after) ||
      row.before > row.total || row.after >= row.before) return
    seen.add(row.viewport)
    rows.push({ viewport: row.viewport, before: row.before, after: row.after, total: row.total })
  }
  return rows
}
function comparison(x: unknown): Comparison | null {
  if (!isJsonRecord(x) || !Array.isArray(x.changes) || !x.changes.every(change)) return null
  const current = scan(x.current), prior = scan(x.previous)
  if (!current || (x.previous !== null && !prior)) return null
  const before = x.changes.filter(c => c.before && c.change !== 'new').length
  const after = x.changes.filter(c => c.after && c.change !== 'cleared').length
  if (before !== (prior?.faults ?? 0) || after !== current.faults || (!prior && x.changes.some(c => c.change !== 'found'))) return null
  const positions = movements(x.movements, prior, current)
  return { previous: prior, current, changes: x.changes, ...(positions ? { movements: positions } : {}) }
}

export interface Vote {
  readonly comparable?: true
  readonly role: 'direction' | 'reader' | 'editor'
  readonly model: string | null
  readonly slot: string | null
  readonly plate: string | null
  readonly width: number | null
  readonly verdict: 'accept' | 'revise' | 'partial' | 'pending' | 'blocked'
  readonly note: string | null
}
export interface Review {
  readonly revision: string
  readonly revises?: string
  readonly required?: unknown
  readonly stage: 'design' | 'storyboard' | 'page'
  readonly decision: 'accept' | 'revise' | 'cross_check' | 'pending' | 'blocked'
  readonly keeper: 'accept' | 'revise' | 'missing' | null
  readonly archived: boolean
  readonly retries: number
  readonly votes: readonly Vote[]
}

function vote(x: unknown): x is Vote {
  return isJsonRecord(x) && one(x.role, ['direction', 'reader', 'editor']) &&
    one(x.verdict, ['accept', 'revise', 'partial', 'pending', 'blocked'])
    && [x.model, x.slot, x.plate, x.note].every(v => v === null || line(v))
    && (x.width === null || (count(x.width) && x.width > 0))
    && (x.verdict === 'pending' ? x.slot === null : x.verdict === 'blocked' || x.slot !== null)
}

const seat = (v: Pick<Vote, 'plate' | 'width' | 'model' | 'role'>) =>
  JSON.stringify([v.plate, v.width, v.model, v.role])

// Derive coverage from the worker's frozen order, independent of the returned
// rows. A whole width, plate, role or reviewer can otherwise vanish unnoticed.
export function matchesOrder(required: unknown, votes: readonly Vote[], identities?: ModelIdentityIndex) {
  if (!votes.length || !Array.isArray(required) || required.length !== votes.length) return false
  // One model gets one vote per role and view, even at different efforts.
  // Still require the exact model ID when matching each vote to its order.
  const distinct = new Set(votes.map(v => seat({ ...v, model: v.model && modelIdentity(v.model, identities) })))
  if (distinct.size !== votes.length) return false
  // Each named voter owns disjoint connections within its own role. A
  // fallback may change between views, but a slot cannot change reviewer.
  const owners = new Map<string, string>()
  const answered = new Set<string>()
  for (const { role, slot, model, plate, width } of votes) {
    if (!slot) continue
    const target = JSON.stringify([role, slot, plate, width])
    if (answered.has(target)) return false
    answered.add(target)
    if (!model) continue
    const key = JSON.stringify([role, slot])
    if (owners.has(key) && owners.get(key) !== model) return false
    owners.set(key, model)
  }
  const missing = new Set(votes.map(seat))
  for (const row of required) {
    if (!isJsonRecord(row) || !one(row.role, ['reader', 'editor', 'direction'])
      || (row.plate !== null && !line(row.plate)) || (row.model !== null && !line(row.model))
      || (row.width !== null && !count(row.width)) ||
      !missing.delete(seat({ plate: row.plate, width: row.width, model: row.model, role: row.role }))) return false
  }
  return missing.size === 0
}

// Compare only an explicit feedback link whose two original orders are
// available. Never match by delivery order or an inferred model name.
export function previousVotes(panel: Review, history: readonly Review[], identities?: ModelIdentityIndex): ReadonlyMap<Vote, Vote> {
  const result = new Map<Vote, Vote>()
  if (!digest(panel.revises) || panel.archived || panel.revision === panel.revises
    || !matchesOrder(panel.required, panel.votes, identities)) return result
  const previous = history.filter(r => r.revision === panel.revises)
  const prior = previous[0]
  if (!prior || previous.length !== 1 || prior.archived || prior.stage !== panel.stage
    || history.filter(r => r.revision === panel.revision).length !== 1
    || history.indexOf(prior) >= history.indexOf(panel)
    || !(prior.decision === 'revise' || prior.keeper === 'revise' || prior.keeper === 'missing')
    || !matchesOrder(prior.required, prior.votes, identities)) return result
  const confirmed = (v: Vote) => v.model && v.slot && v.verdict !== 'pending' && v.verdict !== 'blocked'
  const earlier = new Map(prior.votes.filter(confirmed).map(v => [seat(v), v]))
  for (const v of panel.votes) {
    const before = earlier.get(seat(v))
    if (before && confirmed(v) && (panel.stage !== 'page' || v.comparable === true)) result.set(v, before)
  }
  return result
}

// A page review covers the same plate/width targets for each reader and editor.
// A model can answer through different slots. A blocked request without a slot has no answer.
function completePage(votes: readonly Vote[]) {
  const readers = new Map<string | null, Set<string>>()
  const editors = new Map<string | null, Set<string>>()
  const targets = new Set<string>()
  for (const v of votes) {
    if (!v.plate || !v.width || !v.slot || v.role === 'direction' || v.verdict === 'pending') return false
    if (v.verdict === 'blocked' && v.role !== 'editor') return false
    const roster = v.role === 'reader' ? readers : editors
    const target = JSON.stringify([v.plate, v.width])
    const seen = roster.get(v.model) ?? new Set<string>()
    if (seen.has(target)) return false
    seen.add(target)
    roster.set(v.model, seen)
    targets.add(target)
  }
  if (![readers, editors].every(roster => roster.size > 0 && (roster.size === 1 || !roster.has(null))
    && [...roster.values()].every(seen => seen.size === targets.size))) return false
  // An independent review may resolve an objection by a solo reviewer. It cannot outvote a team.
  return votes.every(v => v.verdict === 'accept' || (v.role === 'reader' ? readers : editors).size === 1)
}

function review(x: unknown, identities?: ModelIdentityIndex): x is Review {
  if (!isJsonRecord(x) || !digest(x.revision) || !one(x.stage, ['design', 'storyboard', 'page'])
    || !one(x.decision, ['accept', 'revise', 'cross_check', 'pending', 'blocked'])
    || (x.keeper !== null && !one(x.keeper, ['accept', 'revise', 'missing']))
    || typeof x.archived !== 'boolean' || !count(x.retries) || !Array.isArray(x.votes) || !x.votes.every(vote)) return false
  if (x.stage !== 'page' && (x.keeper !== null || x.decision === 'cross_check')) return false
  const resolved = x.decision === 'accept' || x.decision === 'cross_check'
  if (x.keeper !== null && !resolved) return false
  if (x.keeper === 'accept' && x.archived) return false
  if (x.keeper === 'missing' && x.decision !== 'cross_check') return false
  if (resolved && (x.stage === 'page' || x.required !== undefined) && !matchesOrder(x.required, x.votes, identities)) return false
  if (x.stage === 'page' && resolved && !completePage(x.votes)) return false
  if (x.decision === 'cross_check' && !x.votes.some(v => v.verdict !== 'accept')) return false
  if (x.decision === 'accept' && (!x.votes.length || x.votes.some(v => v.verdict !== 'accept'))) return false
  return x.votes.every(v => {
    if (x.stage !== 'page') return v.role === 'direction' && v.plate === null && v.width === null
    return v.role !== 'direction' && (v.verdict === 'blocked' || (!!v.plate && !!v.width))
  })
}

const phases = ['inspecting', 'recording', 'cancelling', 'record_unknown', 'changed', 'unavailable', 'ready', 'edit', 'history'] as const
export interface Evidence {
  readonly phase: typeof phases[number]
  readonly owner: { readonly keeper: string; readonly model: string | null; readonly session: string } | null
  readonly scan: Comparison | null
  readonly panels: readonly Review[]
  readonly panels_unavailable: boolean
  readonly omitted: number
}

/** One bad count or stale run must not turn a missing check into an approval. */
export function decodeEvidence(x: unknown, run: string, expected: CheckPointer, identities?: ModelIdentityIndex): Evidence | null {
  const actual = checkPointer(x)
  if (!actual || actual.revision !== expected.revision || actual.draft !== expected.draft || actual.models !== expected.models
    || !isJsonRecord(x) || x.run !== run || !one(x.phase, phases)
    || !count(x.omitted)
    || typeof x.panels_unavailable !== 'boolean' || !Array.isArray(x.panels) || !x.panels.every(item => review(item, identities))) return null
  const report = comparison(x.scan)
  if ((x.scan !== null && !report) || expected.draft !== (!!report || x.phase !== 'history') ||
    expected.models !== (!!x.panels.length || x.panels_unavailable) || (x.panels_unavailable && x.panels.length)
    || (x.omitted && !x.panels.length) || (x.phase === 'ready' && !report?.current.ok)
    || (x.phase === 'edit' && report?.current.ok !== false)) return null
  const target = x.owner
  let owner: Evidence['owner'] = null
  if (target != null) {
    if (!isJsonRecord(target) || !line(target.keeper) || (target.model !== null && !line(target.model))
      || !one(target.session, ['build', 'repair-gate', 'repair-review'])
      || !one(x.phase, ['edit', 'ready', 'unavailable', 'changed'])) return null
    owner = { keeper: target.keeper, model: target.model, session: target.session }
  }
  return { phase: x.phase, owner, scan: report, panels: x.panels, panels_unavailable: x.panels_unavailable, omitted: x.omitted }
}
