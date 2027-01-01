/**
 * Why a Keeper turn started, whether its preparation halted, and what the
 * Keeper waits on. Decoders for the turns read (`Query.keeperTurns`)
 * and the turn preview, plus the labels the Keeper view shows. The TUI shows
 * the same facts (lib/masc_tui/store/chat_transcript.ml).
 */

import type {
  KeeperTurnBreakdown,
  KeeperTurnPreparation,
  KeeperTurnWorkContext,
  KeeperWaitingHead,
  KeeperWaitingSummary,
  KeeperWaitingUnavailable,
} from './types'
import { isRecord } from '../../lib/type-guards'

function nonBlank(v: unknown): string | null {
  return typeof v === 'string' && v.trim() !== '' ? v.trim() : null
}

function unixToIso(v: unknown): string | null {
  if (typeof v !== 'number' || !Number.isFinite(v)) return null
  const date = new Date(v * 1000)
  return Number.isNaN(date.getTime()) ? null : date.toISOString()
}

function decodePreparationState(v: unknown): KeeperTurnPreparation['state'] | null {
  switch (v) {
    case 'active':
    case 'prepared':
    case 'rejected':
    case 'raised':
    case 'cancelled':
      return v
    default:
      return null
  }
}

/** Server `preparation_to_json`. An unreadable value is `null`. */
export function decodeTurnPreparation(raw: unknown): KeeperTurnPreparation | null {
  if (!isRecord(raw)) return null
  const phase = nonBlank(raw.phase)
  const state = decodePreparationState(raw.state)
  if (phase === null || state === null) return null
  const startedAt = raw.started_at_unix
  return { phase, state, started_at_unix: typeof startedAt === 'number' && Number.isFinite(startedAt) ? startedAt : null }
}

/** Server `work_context_to_json`. */
export function decodeTurnWorkContext(raw: unknown): KeeperTurnWorkContext | null {
  if (!isRecord(raw) || !Array.isArray(raw.start_reasons)) return null
  const reasons: string[] = []
  for (const reason of raw.start_reasons) {
    const text = nonBlank(reason)
    if (text === null) return null
    reasons.push(text)
  }
  if (raw.task_id !== null && raw.task_id !== undefined && nonBlank(raw.task_id) === null) return null
  return { task_id: nonBlank(raw.task_id), start_reasons: reasons }
}

const PREPARATION_PHASE_LABEL: Readonly<Record<string, string>> = {
  task: 'Task',
  world: '월드',
  context: '컨텍스트',
  prompt: '프롬프트',
  tools: '도구',
  skills: '스킬',
  addon_start_wait: 'Add-on 시작 대기',
  lane_inputs: 'Add-on 입력',
  workspace_memory: '공유 기억',
  wiki: 'Wiki',
}

/** The word for a preparation phase. A phase this table does not know is
 *  shown as the server wrote it. */
export function preparationPhaseLabel(phase: string): string {
  return PREPARATION_PHASE_LABEL[phase] ?? phase
}

export function preparationHaltedLabel(preparation: KeeperTurnPreparation): string {
  const phase = preparationPhaseLabel(preparation.phase)
  if (preparation.phase === 'addon_start_wait') {
    return preparation.state === 'cancelled' ? 'Add-on 대기 취소' : 'Add-on 대기 중단'
  }
  switch (preparation.state) {
    case 'rejected':
      return `${phase} 준비 거절`
    case 'raised':
      return `${phase} 준비 중 예외`
    case 'cancelled':
      return `${phase} 준비 취소`
    case 'active':
    case 'prepared':
      return `${phase} 준비`
  }
}

// Same words as the TUI's start_reason_label. A reason this table does not
// know is shown as the server wrote it.
const START_REASON_LABEL: Readonly<Record<string, string>> = {
  mention_pending: '멘션 도착',
  board_event_pending: 'Board 이벤트',
  scope_message_pending: '범위 메시지',
  bootstrap_stimulus_pending: '첫 실행',
  never_started: '첫 실행',
  tool_result_ready_pending: '도구 결과 도착',
  connector_attention_pending: '연동 이벤트',
  ask_answered_pending: '질문 답변 도착',
  hitl_resolved_pending: '도구 승인 결정',
  completion_authority_rejection_pending: '완료 증거 반려',
  task_outcome_pending: 'Task 결과 도착',
  task_cancellation_pending: 'Task 취소',
  workspace_message_pending: '작업 공간 메시지',
  work_event_pending: 'Patchbay 이벤트',
  deferred_runtime_lane_pending: '보류한 실행 재개',
  scheduled_autonomous_turn: '자율 실행 주기',
  scheduled_automation_due: '예약 작업 도래',
}

export function startReasonLabel(reason: string): string {
  return START_REASON_LABEL[reason] ?? reason
}

function decodeWaitingState(v: unknown): KeeperWaitingSummary['state'] | null {
  switch (v) {
    case 'idle':
    case 'busy':
    case 'waiting':
    case 'deferred':
      return v
    default:
      return null
  }
}

function decodeWaitingHead(raw: unknown): KeeperWaitingHead | null {
  if (!isRecord(raw)) return null
  const source = nonBlank(raw.source)
  const what = nonBlank(raw.what)
  const nextAction = nonBlank(raw.next_action)
  if (source === null || what === null || nextAction === null) return null
  return { source, what, next_action: nextAction, due_at: unixToIso(raw.due_at) }
}

function waitingDiagnostics(
  sources: unknown, count: number, holding: number,
): KeeperWaitingSummary['diagnostics'] {
  if (sources === undefined) return undefined
  if (!isRecord(sources)) return null
  let sum = 0
  for (const value of Object.values(sources)) {
    if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) return null
    sum += value
  }
  const errors = Number(sources.read_error ?? 0)
  const unavailable = Number(sources.observation_unavailable ?? 0)
  const restricted = Number(sources.runtime_quota_spent ?? 0)
  // The schedule source also includes due and running jobs.
  if (sum !== count || errors + unavailable + restricted > holding
    || count - holding > Number(sources.schedule_waiting ?? 0)) return null
  return { read_error: errors, observation_unavailable: unavailable, runtime_quota_spent: restricted }
}

/** The waiting of one Keeper from `Query.keeperTurns`. `null` for a Keeper the read did not cover or
 *  a body this dashboard cannot read. */
export function decodeWaitingSummary(raw: unknown): KeeperWaitingSummary | null {
  if (!isRecord(raw) || !Array.isArray(raw.waiting_heads)) return null
  const state = decodeWaitingState(raw.state)
  const count = raw.waiting_count
  if (state === null || typeof count !== 'number' || !Number.isInteger(count) || count < 0) return null
  const stateHoldingCount = raw.state_holding_count
  if (stateHoldingCount !== undefined && (
    typeof stateHoldingCount !== 'number' || !Number.isInteger(stateHoldingCount)
    || stateHoldingCount < 0 || stateHoldingCount > count
  )) return null
  const diagnostics = waitingDiagnostics(raw.sources, count, stateHoldingCount ?? count)
  const heads: KeeperWaitingHead[] = []
  for (const entry of raw.waiting_heads) {
    const head = decodeWaitingHead(entry)
    if (head === null) return null
    heads.push(head)
  }
  return {
    state,
    count,
    ...(stateHoldingCount === undefined ? {} : { state_holding_count: stateHoldingCount }),
    ...(diagnostics === undefined ? {} : { diagnostics }),
    primary_reason: heads[0]?.what ?? null,
    due_at: unixToIso(raw.due_at),
    heads,
  }
}

// The quota window can also cover a payment refusal. The row says which.
export const ROUTE_LIMIT_LABEL = '모델 제한'

// Only the server knows how many rows are future reservations. Older
// responses carry no such split, and heads are examples, not individual rows.
export function waitingBreakdown(summary: KeeperWaitingSummary, unit: '' | '건' = '') {
  const holding = summary.state_holding_count ?? (summary.state === 'idle' ? 0 : summary.count)
  // Null when the server's counts do not say how many rows wait for their time, or how many are work.
  const scheduled = summary.state_holding_count === undefined || summary.diagnostics === null
    ? null
    : summary.count - holding
  const errors = summary.diagnostics?.read_error ?? 0
  const unavailable = summary.diagnostics?.observation_unavailable ?? 0
  const restricted = summary.diagnostics?.runtime_quota_spent ?? 0
  // Heads are examples, never a count. A schedule remains schedule_waiting
  // when due or running. Only wait_until_due still describes a reservation.
  const workHeads: KeeperWaitingHead[] = []
  let unread = false, unobserved = false, limitHead = false
  for (const head of summary.heads) {
    switch (head.source) {
      case 'read_error': unread = !errors; break
      case 'observation_unavailable': unobserved = !unavailable; break
      case 'runtime_quota_spent': limitHead = !restricted; break
      default: if (head.next_action !== 'wait_until_due') workHeads.push(head)
    }
  }
  const pending = summary.diagnostics === null || unread || unobserved || limitHead
    ? null
    : holding - errors - unavailable - restricted
  const words: string[] = []
  if (errors || unread) words.push(errors ? `조회 오류 ${errors}${unit}` : '조회 오류')
  if (unavailable || unobserved) words.push(unavailable ? `관측 불가 ${unavailable}${unit}` : '관측 불가')
  if (restricted || limitHead) words.push(restricted ? `${ROUTE_LIMIT_LABEL} ${restricted}${unit}` : ROUTE_LIMIT_LABEL)
  if (summary.diagnostics === null) {
    if (summary.count) words.push(`목록 ${summary.count}건`)
  } else {
    if (pending) words.push(`대기 ${pending}${unit}`)
    if (scheduled) words.push(`예약 ${scheduled}${unit}`)
  }
  if (!words.length && summary.count) words.push(`목록 ${summary.count}건`)
  const diagnostic = errors || unread ? 'read_error'
    : unavailable || unobserved ? 'observation_unavailable'
      : restricted || limitHead ? 'runtime_quota_spent' : null
  return { holding, pending, scheduled, parts: words, diagnostic, workHeads }
}

export function waitingCountParts(summary: KeeperWaitingSummary): readonly string[] {
  return waitingBreakdown(summary).parts
}

export function waitingCounts(summary: KeeperWaitingSummary): string | null {
  return waitingCountParts(summary).join(' · ') || null
}

/** The turns read's `waiting_errors`: when it is not empty, no Keeper's
 *  waiting was read, so each is unknown rather than empty. */
export function decodeWaitingUnavailable(raw: unknown): KeeperWaitingUnavailable | null {
  if (!Array.isArray(raw) || raw.length === 0) return null
  const first: unknown = raw[0]
  return { unavailable: true, reason: isRecord(first) ? nonBlank(first.what) : null }
}

export function isWaitingUnavailable(
  waiting: KeeperWaitingSummary | KeeperWaitingUnavailable | null | undefined,
): waiting is KeeperWaitingUnavailable {
  return waiting !== null && waiting !== undefined && 'unavailable' in waiting
}

/** The facts in a waiting row's `detail` that tell the operator why it is
 *  blocked (server lib/server_keeper_waiting_inventory.ml). Other detail keys
 *  are identities and stay out. */
export function waitingRowDetailLines(detail: unknown): readonly string[] {
  if (!isRecord(detail)) return []
  const lines: string[] = []
  const rejection = nonBlank(detail.rejection_reason)
  if (rejection !== null) lines.push(`거절 이유: ${rejection}`)
  const cancelled = nonBlank(detail.cancelled_reason)
  if (cancelled !== null) lines.push(`취소 이유: ${cancelled}`)
  const stage = nonBlank(detail.failure_stage)
  const failure = nonBlank(detail.failure_detail)
  if (stage !== null || failure !== null) {
    lines.push(`종료 막힘: ${[stage, failure].filter((part) => part !== null).join(' · ')}`)
  }
  if (Array.isArray(detail.candidates)) {
    for (const candidate of detail.candidates) {
      if (!isRecord(candidate)) continue
      const runtime = nonBlank(candidate.runtime_id)
      if (runtime === null) continue
      const cause = nonBlank(candidate.cause)
      const label = cause === 'payment_refused' ? '결제 거절'
        : cause === 'provider_quota_refused' ? '한도 소진으로 요청 거절'
          : cause === 'usage_read' ? '사용량 조회로 한도 소진 확인' : cause
      const resets = nonBlank(candidate.resets_at)
      const resetAt = resets === null ? NaN : Date.parse(resets)
      lines.push([runtime, label, Number.isFinite(resetAt) ? `초기화 예정 ${new Date(resetAt).toLocaleString()}` : '초기화 시각 미확인']
        .filter((part) => part !== null)
        .join(' · '))
    }
  }
  return lines
}

/** `Keeper_turn_pulse.slot_seconds`. */
export const TURN_SLOT_SECONDS = 30 * 60

const SLOT_COUNTS = ['ok', 'rested', 'failed', 'scheduled', 'reacted', 'chat', 'own', 'unknown'] as const

export interface ValidatedTurnSlot {
  readonly starts_at: number
  readonly ok: number
  readonly rested: number
  readonly failed: number
  readonly scheduled: number
  readonly reacted: number
  readonly chat: number
  readonly own: number
  readonly unknown: number
}

/**
 * `recent_turns` as `Keeper_turn_pulse` counts it: since when it counts, and one slot per half hour
 * that had a turn, each with all 8 counts and as many causes as outcomes. Anything else is `null`,
 * so no total is made of a slot that is missing, off or counted twice.
 */
export function decodeValidatedTurnSlots(
  raw: unknown,
): { readonly known_since: number; readonly slots: ValidatedTurnSlot[] } | null {
  if (!isRecord(raw) || !Array.isArray(raw.slots)) return null
  const knownSince = raw.known_since
  if (typeof knownSince !== 'number' || !Number.isFinite(knownSince) || knownSince < 0) return null
  const slots: ValidatedTurnSlot[] = []
  const seen = new Set<number>()
  for (const slot of raw.slots) {
    if (!isRecord(slot)) return null
    const startsAt = slot.starts_at
    if (typeof startsAt !== 'number' || startsAt % TURN_SLOT_SECONDS !== 0 || seen.has(startsAt)) return null
    seen.add(startsAt)
    const counts: Partial<Record<(typeof SLOT_COUNTS)[number], number>> = {}
    for (const key of SLOT_COUNTS) {
      const value = slot[key]
      if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) return null
      counts[key] = value
    }
    const outcomes = (counts.ok ?? 0) + (counts.rested ?? 0) + (counts.failed ?? 0)
    const causes = (counts.scheduled ?? 0) + (counts.reacted ?? 0) + (counts.chat ?? 0)
      + (counts.own ?? 0) + (counts.unknown ?? 0)
    if (outcomes !== causes) return null
    slots.push({
      starts_at: startsAt,
      ok: counts.ok!,
      rested: counts.rested!,
      failed: counts.failed!,
      scheduled: counts.scheduled!,
      reacted: counts.reacted!,
      chat: counts.chat!,
      own: counts.own!,
      unknown: counts.unknown!,
    })
  }
  return { known_since: knownSince, slots }
}

export function sumTurnSlots(slots: readonly ValidatedTurnSlot[]): KeeperTurnBreakdown {
  const total: Record<(typeof SLOT_COUNTS)[number], number> = {
    ok: 0, rested: 0, failed: 0, scheduled: 0, reacted: 0, chat: 0, own: 0, unknown: 0,
  }
  for (const slot of slots) {
    for (const key of SLOT_COUNTS) total[key] += slot[key]
  }
  return {
    ok: total.ok,
    rested: total.rested,
    failed: total.failed,
    causes: {
      scheduled: total.scheduled,
      reacted: total.reacted,
      chat: total.chat,
      own: total.own,
      unknown: total.unknown,
    },
  }
}
