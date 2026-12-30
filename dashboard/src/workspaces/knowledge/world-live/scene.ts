import type { Observed } from '../../../core/resource-cache'
import { unreadBoardNote } from '../../../lib/board-sources'
import { TASK_STATUS_COPY } from '../../../lib/copy'
import { formatTimestampKo, readInstantMs } from '../../../lib/format-time'
import { entityPath, keeperPath, ROUTE } from '../../../routes/paths'
import { worldMemoryEventHref, worldMemoryReplyHref } from '../../../routes/world-memory-link'
import { observedTurn } from '../../keepers/fleet-turn-previews'
import { TURN_RUNNING_PHRASE, turnDoing } from '../../keepers/turn-doing'
import type { TurnActivity } from '../../keepers/types'
import type { PulseCandleDigest } from '../../pulse/types'
import type { RunningTurnsRead } from '../../runtime/use-running-turns'
import type { ExecutionTasks, PlanningTasks } from '../../work/task-sources'
import { formatMilliCandles, goalPhaseLabel, type GoalPhase, type TaskStatus } from '../../work/types'
import { labelForWorldEdgeKind, type WorldEdgeKind } from '../memory-graph-model'
import {
  missingRelation, recordedStatement, RELATION_GAP_NOTICE, WORLD_MEMORY_CHANGE_LABELS,
  type WorldMemoryHistory, type WorldMemoryLogEntry,
} from '../world-memory-chronology-model'
import { worldMemoryHash } from '../world-memory-location'
import type { Square } from './world-board'

export const PLACES = {
  turn: 'Keeper', board: 'Board', memory: '월드 메모리', task: 'Task', goal: 'Goal', candle: 'Candle',
} as const
export type Place = keyof typeof PLACES
export type MemoryScope = 'changes' | 'current'
type MemoryAddress = { readonly seq: number } | { readonly fact_id: string; readonly revision: number }
export type MemoryPeer = {
  readonly key: string
  readonly revision: number
  readonly kind: WorldEdgeKind
  readonly seq: number
  readonly fromHere: boolean
  readonly reason?: string
}
export const PLACES_IN_ORDER = Object.keys(PLACES) as Place[]

interface SourceState {
  turn: TurnActivity | 'running'
  task: TaskStatus
  goal: GoalPhase
  board: 'PUBLIC' | 'INTERNAL'
  memory: WorldMemoryLogEntry['kind'] | WorldEdgeKind | 'current'
  candle: PulseCandleDigest['policy_configuration']
}

/** State comes from the read, never from the translated line. Keys and
 * versions stay in the browser. Only public references go to the model. */
export type RecordView = {
  [P in Place]: { readonly place: P; readonly state: SourceState[P] }
    & (P extends 'turn' ? { readonly keeper: string } : unknown)
    & (P extends 'memory' ? { readonly address: MemoryAddress; readonly peers?: readonly MemoryPeer[] } : unknown)
}[Place] & {
  readonly key: string
  readonly version: string
  readonly actor?: string | null
  readonly publicRef?: string
  readonly title: string
  readonly line: string
  readonly before?: string | null
  readonly opposing?: string
  readonly detail?: string | null
  readonly at: number | null
  readonly href: string
  /** Sequence only. Personal review data never becomes question material. */
  readonly reviewSeq?: number
  /** The entry that wrote this current version, independent of the period. */
  readonly changeHref?: string
  /** A precise revision for an answer, or its current neighbour on the graph. */
  readonly versionHref?: string
  readonly editions?: string
  readonly graphHref?: string
  readonly next?: string
  /** Claim identity stays here, even if two sentences are identical. */
  readonly memory?: {
    readonly factId: string
    readonly revision: number
    readonly currentRevision: number | null
    readonly retracted: boolean
  }
  readonly replaces?: string
}

interface MemoryPeriod {
  readonly bounds: { readonly from_unix: number; readonly to_unix: number }
  readonly first: number | null
  readonly last: number | null
  readonly missing: number
}

export function observedChanges(period: MemoryPeriod) {
  const { first, last } = period
  if (first === null || last === null) return '이 기간에 읽을 수 있는 변경 기록이 없습니다.'
  return first === last ? `확인한 변경 시각 · ${formatTimestampKo(first)}`
    : `확인한 첫 변경 · ${formatTimestampKo(first)} · 마지막 변경 · ${formatTimestampKo(last)}`
}

export interface District {
  readonly onlyAdditions?: boolean
  readonly memoryScope?: MemoryScope
  /** The interval belongs to the diff, the observed times to this reader's retained rows. */
  readonly memoryPeriod?: MemoryPeriod
  readonly records: readonly RecordView[]
  readonly note: string | null
  readonly state: 'loading' | 'unavailable' | 'ready' | 'stale'
  /** Both can be true. A successful page read is not an exhaustive one. */
  readonly readGap?: boolean
  readonly outsideView?: boolean
  readonly observedKeepers?: ReadonlySet<string>
  /** A dated work observation can stay on screen. Only records from the
   * current read can open a destination or become new evidence. */
  readonly reportRead?: Pick<District, 'records' | 'observedKeepers'>
}
export type Scene = Readonly<Record<Place, District>>

/** Render only. Board and memory can become private and have no reportRead.
 * Do not pass this projection to the guide or use it to bind questions. */
export function readingScene(scene: Scene): Scene {
  function display(district: District) {
    return district.reportRead ? { ...district, records: district.reportRead.records } : district
  }
  return { ...scene, turn: display(scene.turn), task: display(scene.task), goal: display(scene.goal) }
}

export const ready = (records: readonly RecordView[], note: string | null = null,
  { readGap = false, outsideView = false }: Pick<District, 'readGap' | 'outsideView'> = {}): District =>
  ({ records, note, state: 'ready', readGap, outsideView })
export function unread(state: Exclude<District['state'], 'ready'>): District {
  return { records: [], note: null, state }
}

function district<T>(obs: Observed<T>, build: (data: T) => District): District {
  if (obs.kind !== 'value') return unread(obs.kind === 'loading' ? 'loading' : 'unavailable')
  if (obs.refreshError) return unread('unavailable')
  if (obs.stale) return unread('stale')
  return build(obs.data)
}

function liveDistrict<T>(obs: Observed<T>, build: (data: T) => District): District {
  if (obs.kind === 'value' && obs.stale && !obs.refreshError) {
    const prior = build(obs.data)
    if (prior.state === 'ready') return { ...unread('stale'), note: prior.note, reportRead: prior }
    return prior
  }
  return district(obs, build)
}

function recent(a: RecordView, b: RecordView) {
  return (b.at ?? 0) - (a.at ?? 0) || a.key.localeCompare(b.key)
}

export function keepers({ turns, previews }: RunningTurnsRead): District {
  return liveDistrict(turns, rows => {
    const records: RecordView[] = []
    const observedKeepers = new Set<string>()
    let missing = 0
    for (const [name, row] of rows) {
      if (row.status === 'unavailable') { missing++; continue }
      observedKeepers.add(name)
      if (!row.active) continue
      const turn = observedTurn(row.active, previews.get(name))
      const preview = turn.preview
      const task = preview?.work_context?.task_id
      // Token arrival times, stream tails and prefill counters are not changes of activity.
      const open = preview?.open_activities?.map(item => item.kind === 'response'
        ? [item.kind, item.channel] : [item.kind, item.name, item.stage, item.tool_use_id])
      records.push({
        key: JSON.stringify(['turn', name, turn.turn_ref ?? turn.started_at_unix]),
        state: preview?.activity ?? 'running',
        version: JSON.stringify([task, preview?.preparation?.phase, preview?.preparation?.state, open]),
        place: 'turn', keeper: name, title: name, line: preview ? turnDoing(preview).phrase : TURN_RUNNING_PHRASE,
        at: (preview?.updated_at_unix ?? turn.started_at_unix) * 1000,
        href: `#${keeperPath(name, 'chat')}`,
        ...(task && { next: `task:${task}`, detail: `턴 시작 시 Task · ${task}` }),
      })
    }
    return {
      ...ready(records.sort(recent), missing ? `Keeper ${missing}명의 활동은 확인하지 못했습니다.` : null, { readGap: missing > 0 }),
      observedKeepers,
    }
  })
}

export function tasks(obs: Observed<ExecutionTasks>): District {
  return liveDistrict(obs, data => {
    if (data.retained) return unread('stale')
    const records = data.tasks.map((task): RecordView => ({
      key: `task:${task.id}`, place: 'task', title: task.title,
      state: task.status, publicRef: task.id, actor: task.assignee,
      version: JSON.stringify([task.title, task.assignee, task.goalId, task.updatedAt ?? task.createdAt]),
      line: [task.id, TASK_STATUS_COPY[task.status].ko, task.assignee].filter(Boolean).join(' · '),
      at: readInstantMs(task.updatedAt ?? task.createdAt),
      href: `#${entityPath(ROUTE.workTasks, task.id)}`,
      ...(task.goalId && { next: `goal:${task.goalId}`, detail: `Goal · ${task.goalId}` }),
    }))
    const note = [
      data.omitted > 0 && `현재 목록에 포함되지 않은 Task가 ${data.omitted}건 있습니다.`,
      data.unreadable > 0 && `응답에서 읽지 못한 Task가 ${data.unreadable}건 있습니다.`,
    ].filter(Boolean).join(' ') || null
    return ready(records.sort(recent), note, { readGap: data.unreadable > 0, outsideView: data.omitted > 0 })
  })
}

export function goals(obs: Observed<PlanningTasks>): District {
  return liveDistrict(obs, data => ready(data.goals.map(goal => ({
    key: `goal:${goal.id}`, place: 'goal', title: goal.title,
    state: goal.phase, publicRef: goal.id, version: goal.title,
    line: `${goal.id} · ${goalPhaseLabel(goal.phase)}`, at: null,
    href: `#${entityPath(ROUTE.workGoals, goal.id)}`,
  }))))
}

export function board(obs: Observed<Square>): District {
  return district(obs, ({ posts, unreadableSources, hasNextPage }) => ready(posts.map((post): RecordView => ({
    key: `board:${post.id}`, place: 'board', title: post.title,
    state: post.visibility, actor: post.author,
    version: JSON.stringify([post.title, post.author, post.updated, post.replies, post.reply]),
    line: `${post.author} · 댓글 ${post.replies}개`,
    detail: post.reply && `${post.reply.author}의 댓글 · ${post.reply.text}`,
    at: post.updated * 1000, href: `#${entityPath(ROUTE.knowledgeBoard, post.id)}`,
  })).sort(recent), unreadBoardNote(unreadableSources), {
    readGap: unreadableSources.length > 0, outsideView: hasNextPage,
  }))
}

export function candle(obs: Observed<PulseCandleDigest>, opening: string | null): District {
  return district(obs, data => {
    if (data.ledger_state === 'missing') return ready([], '아직 Candle 원장이 없습니다.')
    const policy = { off: '설정 없음', disabled: '중지', enabled: '사용 중' }[data.policy_configuration]
    const delta = opening === null ? null : BigInt(data.circulating_milli) - BigInt(opening)
    const change = delta === null || delta === 0n ? null
      : `첫 관측 대비 유통량 ${delta > 0n ? '+' : ''}${formatMilliCandles(delta.toString())}`
    return ready([{
      key: 'candle', place: 'candle', title: `유통 ${formatMilliCandles(data.circulating_milli)} Candle`,
      state: data.policy_configuration,
      version: JSON.stringify([data.issued_milli, data.burned_milli, data.circulating_milli, data.total_events, delta?.toString()]),
      line: `발행 ${formatMilliCandles(data.issued_milli)} · 소각 ${formatMilliCandles(data.burned_milli)}`,
      detail: [change, `정책 ${policy}`, `원장 기록 ${data.total_events}건`].filter(Boolean).join(' · '),
      at: null, href: `#${ROUTE.workCandle}`,
    }])
  })
}

function change(event: WorldMemoryLogEntry): RecordView {
  const { factId, revision, seq, relation, currentClaimId } = event
  const currentRevision = currentClaimId === factId ? event.currentRevision ?? null : null
  const label = relation ? labelForWorldEdgeKind(relation.kind) : WORLD_MEMORY_CHANGE_LABELS[event.kind]
  return {
    key: `memory:${seq}`, place: 'memory', address: { seq }, reviewSeq: seq,
    state: relation?.kind ?? event.kind, publicRef: `r${seq}`, actor: event.authorKeeper,
    version: JSON.stringify([factId, revision, event.timestampSec, event.authorKeeper, currentClaimId,
      revision === null ? null : currentRevision,
      event.claimLabel, event.previousClaimText, event.summary, relation]),
    ...(revision !== null && { memory: { factId, revision, currentRevision, retracted: event.kind === 'retracted' } }),
    ...(relation?.retiredPredecessorId && { replaces: relation.retiredPredecessorId }),
    title: recordedStatement(event) ?? label,
    line: [`r${seq}`, label, event.authorKeeper, event.timestampSec === null ? '기록 시각 미상' : null].filter(Boolean).join(' · '),
    ...(relation?.kind === 'contradicts'
      ? { opposing: relation.resultTitle }
      : { before: relation?.sourceTitle ?? event.previousClaimText }),
    detail: missingRelation(event) ? RELATION_GAP_NOTICE
      : relation?.reason ?? (event.claimLabel && event.summary !== event.claimLabel ? event.summary : null),
    at: event.timestampSec === null ? null : event.timestampSec * 1000,
    href: worldMemoryEventHref(seq),
    ...(revision !== null && revision > 0 && {
      editions: currentRevision === null
        ? `기록 당시 ${revision}판 · 현재 판 확인 불가`
        : currentRevision === revision
          ? `기록 당시 ${revision}판 · 현재도 같은 판`
          : `당시 ${revision}판 · 현재 ${currentRevision}판`,
    }),
    ...(revision !== null && revision > 0 && event.kind !== 'retracted' && {
      versionHref: worldMemoryReplyHref({ factId, revision, updatedSeq: seq }),
    }),
    ...(currentClaimId && { graphHref: worldMemoryHash({ kind: 'claim', id: currentClaimId }) }),
  }
}

export function archive(history: WorldMemoryHistory, sequence?: number): District {
  const { events, missingEvidence, rangeStartSec, rangeEndSec } = history
  let first: number | null = null
  let last: number | null = null
  let gaps = 0
  for (const event of events) {
    if (event.timestampSec !== null) {
      if (first === null || event.timestampSec < first) first = event.timestampSec
      if (last === null || event.timestampSec > last) last = event.timestampSec
    }
    if (missingRelation(event)) gaps++
  }
  const memoryPeriod = rangeStartSec === null || rangeEndSec === null ? undefined : {
    bounds: { from_unix: rangeStartSec, to_unix: rangeEndSec },
    first, last, missing: missingEvidence,
  }
  const notes = []
  const missingPeriod = !memoryPeriod && sequence === undefined
  if (missingPeriod) notes.push('변경 기록의 조회 기간을 확인할 수 없습니다.')
  if (missingEvidence) notes.push(sequence === undefined
    ? `이 기간에 근거가 남지 않은 변경 ${missingEvidence}건이 있습니다.` : '이 기록의 원문 근거를 더 이상 확인할 수 없습니다.')
  if (gaps) notes.push(`관계 ${gaps}건은 기록 당시의 두 문장을 확인할 수 없습니다.`)
  const readGap = missingPeriod || missingEvidence > 0 || gaps > 0
  return { ...ready(events.map(change), notes.join(' ') || null, { readGap }), memoryPeriod }
}

/** Follow only the explicit turn → Task → Goal references. No title or author matching. */
export function trail(scene: Scene, start: RecordView): RecordView[] {
  const links = [start]
  for (const place of ['task', 'goal'] as const) {
    const next = links.at(-1)?.next
    if (!next) break
    const linked = scene[place].records.find(row => row.key === next)
    if (linked) links.push(linked)
  }
  return links
}

/** A Task knows which turns started with it, even when the assignee changed.
 * A Goal knows its Tasks. Neither relation requires matching prose. */
export function participants(scene: Scene, focus: RecordView) {
  if (focus.place === 'task') return scene.turn.records.filter(row => row.next === focus.key)
  if (focus.place === 'goal') return scene.task.records.filter(row => row.next === focus.key)
  return []
}
