import { postObservation, type ObservationProgress } from './observation'
import { asNonEmptyString, asRecord, asSafeInt } from '../../../lib/json-coerce'
import { isSourceGroup, type SourceGroup } from '../../../lib/world-memory-sources'
import type { TaskStatus } from '../../work/types'
import { relatedMemory } from './current-memory'
import { participants, PLACES_IN_ORDER, trail, type District, type Place, type RecordView, type Scene } from './scene'

export type Mode = 'observe' | 'imagine'
export type Selection = {
  readonly place: Place
  /** An individual stops on that exact record. A place shows its lead story. */
  readonly key: string | null
  /** Without an explicit follow, pin the first available memory on entry. */
  readonly follow?: true
  /** A comparison pins both endpoints. Do not silently slide it forward. */
  readonly compareTo?: string
  readonly collection?: false
} | {
  /** Read the chosen memory range without making its first row the subject. */
  readonly place: 'memory'
  readonly key: null
  readonly compareTo?: never
  readonly collection: true
  /** Explicit result membership, independent of later edits to the list filter. */
  readonly matches?: readonly string[]
}

export const WHOLE_MEMORY = { place: 'memory', key: null, collection: true } as const satisfies Selection

export function sameSelection(a: Selection | null, b: Selection | null) {
  if (!a || !b) return a === b
  if (a.place !== b.place || a.key !== b.key || a.compareTo !== b.compareTo) return false
  if (a.collection || b.collection) {
    if (!a.collection || !b.collection) return false
    if (!a.matches || !b.matches) return a.matches === b.matches
    const keys = new Set(a.matches)
    return keys.size === b.matches.length && b.matches.every(key => keys.has(key))
  }
  return a.key !== null || a.follow === b.follow
}

export function findFocus(scene: Scene, pick: Selection | null) {
  if (!pick || pick.collection) return null
  const rows = scene[pick.place].records
  return (pick.key === null ? rows[0] : rows.find(item => item.key === pick.key)) ?? null
}

/** Only a later revision of this same claim is eligible. The order of log
 * timestamps, matching titles and intervening edge events are irrelevant. */
export function laterChange(scene: Scene, focus: RecordView, target?: string) {
  const claim = focus.memory
  if (!claim) return null
  let latest: RecordView | null = null
  let revision = claim.revision
  for (const row of scene.memory.records) {
    if (target && row.key !== target) continue
    if (row.memory?.factId === claim.factId && row.memory.revision > revision) {
      revision = row.memory.revision
      latest = row
    }
  }
  return latest
}

/** A historical question only sees the chosen change. A comparison needs
 * both pinned records in the current read, even during a manual refresh. */
export function evidence(scene: Scene, pick: Selection | null): RecordView[] {
  if (pick?.collection) {
    if (!pick.matches) return [...scene.memory.records]
    const byKey = index(scene.memory)
    const chosen: RecordView[] = []
    for (const key of pick.matches) {
      const row = byKey.get(key)
      if (!row) return []
      chosen.push(row)
    }
    return [...chosen, ...relatedMemory(scene, chosen)]
  }
  if (pick) {
    const focus = findFocus(scene, pick)
    if (!focus) return []
    if (pick.compareTo) {
      const after = laterChange(scene, focus, pick.compareTo)
      return after ? [focus, after] : []
    }
    return [...trail(scene, focus), ...participants(scene, focus), ...relatedMemory(scene, [focus])]
  }
  return PLACES_IN_ORDER.flatMap(place => scene[place].records)
}

/** Capture the scope of this question alongside its evidence. A later
 * refresh of the map cannot change the scope of an earlier report. */
function omissions(scene: Scene, place: Place | undefined) {
  return PLACES_IN_ORDER.flatMap(kind => {
    if (place && kind !== place) {
      const relevant = (place === 'turn' && (kind === 'task' || kind === 'goal'))
        || (place === 'task' && (kind === 'goal' || kind === 'turn'))
        || (place === 'goal' && kind === 'task')
      if (!relevant) return []
    }
    const district = scene[kind]
    const readGap = district.state !== 'ready' || !!district.readGap
    const outsideView = !!district.outsideView
    return readGap || outsideView ? [{ kind, readGap, outsideView }] : []
  })
}

export function recordCaption(row: RecordView) {
  return row.editions ? `${row.line} · ${row.editions}` : row.line
}

function excerpt(row: RecordView) {
  return [
    recordCaption(row),
    row.before && `이전 문장 «${row.before}»`,
    row.opposing && `충돌하는 주장 «${row.opposing}»`,
    row.detail,
  ].filter(Boolean).join(' · ')
}

export function description(row: RecordView) {
  return [row.at === null ? null : new Date(row.at).toJSON(), row.title, excerpt(row)].filter(Boolean).join(' · ')
}

function sameObservation(a: RecordView, b: RecordView) {
  return a.state === b.state && a.version === b.version
}

export function sameRecord(a: RecordView, b: RecordView) {
  if (a.place !== b.place || a.key !== b.key || a.next !== b.next) return false
  // A running turn's activity is a dated observation. Its task link can change
  // the question's subject, while opening or closing a tool does not.
  return a.place === 'turn' || sameObservation(a, b)
}

// The six reads are immutable and refresh independently. Compare changed
// reads by identity and version, without re-sorting a room on every token.
const indexes = new WeakMap<Pick<District, 'records'>, ReadonlyMap<string, RecordView>>()
function index(district: Pick<District, 'records'>) {
  let rows = indexes.get(district)
  if (!rows) {
    rows = new Map(district.records.map(row => [row.key, row]))
    indexes.set(district, rows)
  }
  return rows
}

export function sameScene(previous: Scene, scene: Scene) {
  return PLACES_IN_ORDER.every(place => {
    const before = previous[place]
    const now = scene[place]
    if (before === now) return true
    if (before.state !== now.state || before.readGap !== now.readGap || before.outsideView !== now.outsideView
      || before.records.length !== now.records.length) return false
    const rows = index(now)
    // Opening a tool warrants another edition, even though a question or
    // dated report about this same turn can stay on screen.
    return before.records.every(row => {
      const current = rows.get(row.key)
      return current && sameObservation(current, row) && current.next === row.next
    })
  })
}

type Turn = Extract<RecordView, { place: 'turn' }>
export interface ReportTurns {
  readonly ended: ReadonlySet<string>
  readonly changed: ReadonlyMap<string, Turn>
}

/** Null withdraws the report. A dated reference to a finished turn can
 * stay, but that turn is no longer a destination on the live map. Only
 * a fresh observation can accompany the original activity. */
export function reportTurns(scene: Scene, selected: readonly RecordView[]): ReportTurns | null {
  // The draft can quote every selected record, including uncited ones.
  const ended = new Set<string>()
  const changed = new Map<string, Turn>()
  for (const row of selected) {
    const district = scene[row.place]
    const read = district.reportRead ?? (district.state === 'ready' ? district : null)
    if (!read) return null
    const visible = index(read).get(row.key)
    if (visible && sameRecord(visible, row)) {
      if (visible.place === 'turn' && district.state === 'ready' && !sameObservation(visible, row)) {
        changed.set(row.key, visible)
      }
      continue
    }
    // A successful read for this Keeper can establish that the prior turn
    // is no longer active. A missing or failed Keeper read cannot.
    if (!visible && row.place === 'turn' && read.observedKeepers?.has(row.keeper)) {
      ended.add(row.key)
    } else {
      return null
    }
  }
  return { ended, changed }
}

export interface Story {
  readonly text: string
  readonly model: string
  readonly reviewer: string
  readonly selectors: readonly string[]
  readonly selected: readonly RecordView[]
  readonly sources: readonly RecordView[]
  readonly reviewedMemory: readonly RecordView[]
  readonly editionsUnconfirmed: boolean
  readonly classifications: ReadonlyMap<RecordView, SourceGroup>
}

function positions(raw: unknown, rows: readonly RecordView[]) {
  if (!Array.isArray(raw) || raw.length === 0 || new Set(raw).size !== raw.length) {
    throw new Error('선택한 기록의 출처를 확인할 수 없습니다.')
  }
  return raw.map(value => {
    const n = asSafeInt(value)
    const row = n !== null ? rows[n - 1] : undefined
    if (!row) throw new Error('해설이 이 장면에 없는 기록을 가리킵니다.')
    return row
  })
}

// A selected change can still be in the log even though its relationship
// to the current edition changed before the server admitted the question.
function checkEditions(raw: unknown, rows: readonly RecordView[], selected: readonly RecordView[]) {
  const pending = new Set(selected.filter(row => row.memory))
  if (raw === undefined) return pending.size === 0
  const changed = () => new Error('해설에 쓰인 판과 화면의 판을 대조할 수 없습니다. 기억을 다시 읽고 질문해 주세요.')
  if (!Array.isArray(raw)) throw changed()
  for (const value of raw) {
    const edition = asRecord(value)
    const n = asSafeInt(edition?.n)
    const row = n === null ? undefined : rows[n - 1]
    if (!edition || !row?.memory || !pending.delete(row) || row.memory.revision !== edition.revision
      || row.memory.currentRevision !== edition.current_revision) throw changed()
  }
  if (pending.size) throw changed()
  return true
}

// Older observers supplied no classifications. A server that does send
// them must cover exactly the selected current facts, including any
// uncited neighbours. Never attach today's grouping to a past change.
function sourceGroups(raw: unknown, rows: readonly RecordView[], selected: readonly RecordView[]) {
  const result = new Map<RecordView, SourceGroup>()
  if (raw === undefined) return result
  const invalid = () => new Error('해설의 출처 분류와 기억을 대조할 수 없습니다. 다시 읽고 질문해 주세요.')
  if (!Array.isArray(raw)) throw invalid()
  const pending = new Set(selected.filter(row => row.place === 'memory' && 'fact_id' in row.address))
  for (const item of raw) {
    const entry = asRecord(item)
    const n = asSafeInt(entry?.n)
    const row = n === null ? undefined : rows[n - 1]
    if (!entry || row?.place !== 'memory' || !('fact_id' in row.address) || !pending.delete(row)
      || row.address.revision !== entry.revision || !isSourceGroup(entry.curator_sources)) throw invalid()
    result.set(row, entry.curator_sources)
  }
  if (pending.size) throw invalid()
  return result
}

function readStory(raw: unknown, rows: readonly RecordView[], pick: Selection | null, matches?: number): Story {
  const value = asRecord(raw)
  const text = asNonEmptyString(value?.text)
  const model = asNonEmptyString(value?.runtime_id)
  const reviewer = asNonEmptyString(value?.reviewer_runtime_id)
  const selectors = value?.selector_runtime_ids
  if (!text || !model || !reviewer || !Array.isArray(selectors) || selectors.some(item => !asNonEmptyString(item))
    || (pick ? selectors.length !== 0 : selectors.length === 0)) {
    throw new Error('근거를 검토한 해설을 확인할 수 없습니다.')
  }
  const selected = positions(value?.selected, rows)
  const sources = positions(value?.sources, rows)
  const scope = new Set(selected)
  if (sources.some(row => !scope.has(row)) || (pick && sources.every(row => row !== rows[0]))) {
    throw new Error('선택한 기록의 출처를 확인할 수 없습니다.')
  }
  if (pick?.compareTo && sources.every(row => row !== rows[1])) throw new Error('비교할 두 변경을 모두 인용한 해설을 받지 못했습니다.')
  if (matches !== undefined) {
    const cited = new Set(sources)
    if (!rows.slice(0, matches).some(row => cited.has(row))) {
      throw new Error('선택한 검색 결과를 인용한 해설을 받지 못했습니다.')
    }
  }
  if (pick && selected.length !== rows.length) throw new Error('선택한 기록 일부가 해설에서 빠졌습니다.')
  // An older server does not say which uncited memories reached the
  // reviewer. Only show a set explicitly confirmed by the server.
  const checked = value?.reviewed_memory
  const reviewedMemory = checked === undefined || (Array.isArray(checked) && !checked.length)
    ? [] : positions(checked, rows)
  if (checked !== undefined) {
    const cited = new Set(sources)
    const remaining = selected.filter(row => row.place === 'memory' && !cited.has(row))
    const expected = new Set(remaining)
    if (reviewedMemory.length !== expected.size || reviewedMemory.some(row => !expected.delete(row))) {
      throw new Error('인용 외에 검토한 기억을 확인할 수 없습니다.')
    }
  }
  const editionsUnconfirmed = !checkEditions(value?.memory_editions, rows, selected)
  const classifications = sourceGroups(value?.memory_classifications, rows, selected)
  return { text, model, reviewer, selectors, selected, sources, reviewedMemory, editionsUnconfirmed, classifications }
}

// Task_status_tag on the server. Goal phases already use the same spelling
// as Patchbay signals apart from case.
const taskStatus: Record<TaskStatus, string> = {
  Todo: 'todo', Claimed: 'claimed', InProgress: 'in_progress',
  AwaitingVerification: 'awaiting_verification', Done: 'done', Cancelled: 'cancelled',
}

export function materials(scene: Scene, pick: Selection | null) {
  const focus = pick?.collection ? null : pick
  const matches = pick?.collection ? pick.matches?.length : undefined
  return {
    rows: evidence(scene, pick), focus, matches, gaps: omissions(scene, pick?.place),
    memoryPeriod: focus || matches !== undefined ? undefined : scene.memory.memoryPeriod,
  }
}

export function narrate({ rows, focus, matches, gaps, memoryPeriod }: ReturnType<typeof materials>,
  theme: string, mode: Mode, question: string | null, signal: AbortSignal,
  report: (progress: ObservationProgress) => void) {
  const numbers = new Map(rows.map((row, i) => [row.key, i + 1]))
  const outside = gaps.flatMap(gap => gap.outsideView ? [{ kind: gap.kind, read_gap: gap.readGap }] : [])
  return postObservation({
    mode, theme, question, focus: focus ? 1 : null, incomplete: gaps.map(gap => gap.kind),
    ...(outside.length > 0 && { outside_view: outside }),
    ...(matches !== undefined && { memory_matches: matches }),
    memory_range: memoryPeriod && { ...memoryPeriod.bounds, missing_evidence: memoryPeriod.missing },
    ...(focus?.compareTo && { compare_to: 2 }),
    evidence: rows.map(row => row.place === 'memory' ? { kind: row.place, ...row.address } : ({
      kind: row.place, state: row.place === 'task' ? taskStatus[row.state] : row.state.toLowerCase(),
      title: row.title, text: excerpt(row),
      actor: row.actor, at: row.at === null ? null : Math.trunc(row.at),
      ref: row.publicRef, next: row.next ? numbers.get(row.next) : undefined,
    })),
  }, signal, report, raw => readStory(raw, rows, focus, matches))
}
