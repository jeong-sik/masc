import {
  parseQueueStatus, parseReactionStatus, parseScheduleStatus, type QueueStatus, type ReactionStatus,
  type ScheduleStatus, type UnknownStatus,
} from './schedule-status'
import { repeatWords } from './schedule-words'
import { type ScheduleFailureItem } from './types'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { isRecord } from '../../lib/type-guards'
import { asNonBlankStrings, asNonEmptyString, asSafeInt } from '../../lib/json-coerce'

const schedulePath = '/api/v1/dashboard/scheduled-automation'
export const scheduleFailuresPath = schedulePath + '/failures'

function pagePath(activeOnly: boolean, target: string | null, cursor?: string | null): string {
  const params = new URLSearchParams({ active_only: String(activeOnly) })
  if (target) params.set('payload_target', target)
  if (cursor) params.set('cursor', cursor)
  return schedulePath + '?' + params
}

export function schedulePagePath(activeOnly: boolean, keeper: string, cursor?: string | null): string {
  return pagePath(activeOnly, keeper ? 'keeper:' + keeper : null, cursor)
}

export function laneSchedulePagePath(installationId: string): string {
  return pagePath(false, 'lane:' + installationId)
}

function timestamp(raw: unknown, seconds: unknown): string | null {
  const parsed = typeof raw === 'string' ? Date.parse(raw) : NaN
  const ms = Number.isFinite(parsed) ? parsed : typeof seconds === 'number' ? seconds * 1000 : NaN
  const date = new Date(ms)
  return Number.isFinite(date.getTime()) ? date.toISOString() : null
}

const dateFormat = new Intl.DateTimeFormat('sv-SE', { dateStyle: 'short' })
const dateTimeFormat = new Intl.DateTimeFormat('sv-SE', {
  year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', second: '2-digit',
  hourCycle: 'h23', timeZoneName: 'shortOffset',
})

export function scheduleDate(at: string | null): string | null {
  return at === null ? null : dateFormat.format(new Date(at))
}

export function scheduleTime(at: string): string {
  return dateTimeFormat.format(new Date(at))
}

/**
 * How a schedule repeats, in the words its row shows. A one-shot does not
 * repeat and says nothing; a rule the dashboard could not read keeps the
 * server's own summary.
 */
export function scheduleRepeatLabel(row: Pick<ScheduleRow, 'repeat' | 'recurrence'>): string | null {
  return row.repeat === null ? row.recurrence ?? '반복 규칙 미확인' : repeatWords(row.repeat)
}

export function scheduleTimeParts(at: string) {
  const parts = dateTimeFormat.formatToParts(new Date(at))
  const part = (type: Intl.DateTimeFormatPartTypes) => parts.find(entry => entry.type === type)?.value
  return {
    date: [part('year'), part('month'), part('day')].join('-'),
    clock: [part('hour'), part('minute'), part('second')].join(':'),
    zone: part('timeZoneName'),
  }
}

interface ScheduleReaction {
  readonly status: ReactionStatus | UnknownStatus
  readonly turnStartedAt: string | null
  readonly turnFinishedAt: string | null
  readonly ackAt: string | null
  readonly cancelledAt: string | null
  readonly outcome: string | null
  readonly reason: string | null
}

export interface ScheduleRun {
  readonly attemptId: string | null
  readonly status: ScheduleStatus | UnknownStatus | null
  readonly settlement: string | null
  readonly dueAt: string | null
  readonly dispatchStartedAt: string | null
  readonly dispatchFinishedAt: string | null
  readonly receipt: string | null
  readonly reaction: ScheduleReaction | null
  readonly error: string | null
}

export type ScheduleRepeat =
  | { readonly kind: 'one_shot' }
  | { readonly kind: 'interval'; readonly seconds: number }
  | { readonly kind: 'daily'; readonly hour: number; readonly minute: number; readonly second: number; readonly zone: string }
  | { readonly kind: 'cron'; readonly expression: string; readonly zone: string }

export type ScheduleDefinition =
  | { readonly kind: 'keeper'; readonly keeper: string; readonly message: string; readonly title: string | null
      readonly urgency: string | null; readonly delivery: string | null
      readonly watch: { readonly field: 'until_github_run' | 'until_github_checks'; readonly url: string } | null }
  | { readonly kind: 'lane'; readonly installation: string; readonly action: Record<string, unknown> }

/** Mirrors `Schedule_contract_values.actor_kind_to_string`. */
export type ScheduleActorKind = 'human_operator' | 'automated_actor' | 'system'

export function parseActorKind(raw: unknown): ScheduleActorKind | null {
  switch (raw) {
    case 'human_operator':
    case 'automated_actor':
    case 'system':
      return raw
    default:
      return null
  }
}

/** Why the runner left a due run unsent. Mirrors `Schedule_runner.hold_reason_to_json`,
 *  with what an unstarted target waits for as a kind of its own. */
export type ScheduleHoldKind =
  | 'waiting_until'
  | 'previous_occurrence_unconsumed'
  | 'target_intake_fenced'
  | 'target_unread'
  | 'no_worker'
  | 'in_queue'
  | 'target_not_started'

function parseHoldKind({ kind, wait }: Record<string, unknown>): ScheduleHoldKind | null {
  switch (kind) {
    case 'waiting_until':
    case 'previous_occurrence_unconsumed':
    case 'target_intake_fenced':
      return kind
    case 'target_not_started':
      return wait === 'target_unread' || wait === 'no_worker' || wait === 'in_queue' ? wait : kind
    default:
      return null
  }
}

export interface ScheduleRow {
  readonly scheduleId: string
  readonly scheduleInstanceId: string | null
  readonly status: ScheduleStatus | UnknownStatus | null
  readonly dueAt: string | null
  readonly nextDueAt: string | null
  readonly requestedAt: string | null
  readonly requestedBy: string | null
  readonly requestedByKind?: ScheduleActorKind | null
  readonly createdAt: string | null
  readonly editedAt: string | null
  readonly expiresAt: string | null
  readonly expiresAtUnix: number | null
  readonly cancellation: { readonly at: string | null; readonly by: string | null; readonly reason: string | null } | null
  readonly recurrence: string | null
  readonly repeat: ScheduleRepeat | null
  readonly definition: ScheduleDefinition | null
  readonly payloadKind?: string | null
  readonly keeperName: string | null
  readonly target: string | null
  readonly summary: string | null
  readonly message: string | null
  readonly action: unknown
  readonly lastWake: ScheduleRun | null
  readonly queueStatus: QueueStatus | UnknownStatus | null
  readonly hold: { readonly kind: ScheduleHoldKind; readonly at: string | null } | null
}

export function scheduleKey(row: ScheduleRow): string {
  return row.scheduleInstanceId ?? row.scheduleId
}

function unixInstant(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : null
}

interface ScheduleCounts {
  readonly active: number | null
  readonly due: number | null
  readonly delivered: number | null
  readonly terminalWithoutSuccess: number | null
}

export type ScheduleProjection =
  | { readonly state: 'available'; readonly rows: readonly ScheduleRow[]; readonly totalCount: number;
      readonly truncated: boolean; readonly nextCursor: string | null; readonly keeperTargets: readonly string[];
      readonly counts: ScheduleCounts }
  | { readonly state: 'unavailable'; readonly reason: string }

export interface ScheduleDetail {
  readonly request: ScheduleRow
  readonly wakes: readonly ScheduleRun[]
  readonly priorWakes: readonly ScheduleRun[]
  readonly retention: number | null
}

function readRepeat(raw: unknown): ScheduleRepeat | null {
  if (!isRecord(raw)) return null
  const zone = asNonEmptyString(raw.timezone)
  switch (raw.kind) {
    case 'one_shot': return { kind: 'one_shot' }
    case 'interval': {
      const seconds = asSafeInt(raw.interval_sec)
      return seconds !== null ? { kind: 'interval', seconds } : null
    }
    case 'daily': {
      const hour = asSafeInt(raw.hour)
      const minute = asSafeInt(raw.minute)
      const second = asSafeInt(raw.second)
      return hour !== null && minute !== null && second !== null && zone
        ? { kind: 'daily', hour, minute, second, zone } : null
    }
    case 'cron': {
      const expression = asNonEmptyString(raw.expression)
      return expression && zone ? { kind: 'cron', expression, zone } : null
    }
    default: return null
  }
}

function readWatch(body: Record<string, unknown>): Extract<ScheduleDefinition, { kind: 'keeper' }>['watch'] | undefined {
  const run = body.until_github_run
  const checks = body.until_github_checks
  if (run == null && checks == null) return null
  if (isRecord(run) && checks == null) {
    const repo = asNonEmptyString(run.repo)
    const id = asSafeInt(run.run_id)
    const attempt = asSafeInt(run.run_attempt)
    if (!repo || id === null || (run.run_attempt != null && attempt === null)) return undefined
    return { field: 'until_github_run', url: `https://github.com/${repo}/actions/runs/${id}${attempt === null ? '' : '/attempts/' + attempt}` }
  }
  if (isRecord(checks) && run == null) {
    const repo = asNonEmptyString(checks.repo)
    const sha = asNonEmptyString(checks.sha)
    return repo && sha ? { field: 'until_github_checks', url: `https://github.com/${repo}/commit/${sha}` } : undefined
  }
  return undefined
}

function readDefinition(kind: unknown, body: Record<string, unknown> | null): ScheduleDefinition | null {
  if (body === null) return null
  if (kind === 'masc.lane_act') {
    const installation = asNonEmptyString(body.installation_id)
    return installation && isRecord(body.action) ? { kind: 'lane', installation, action: body.action } : null
  }
  if (kind !== 'masc.keeper_wake') return null
  const keeper = asNonEmptyString(body.keeper_name)
  const watch = readWatch(body)
  const delivery = asNonEmptyString(body.delivery)
  const urgency = asNonEmptyString(body.urgency)
  if (!keeper || typeof body.message !== 'string' || watch === undefined
      || (delivery !== null && delivery !== 'queue' && delivery !== 'receipt' && delivery !== 'patchbay')
      || (urgency !== null && !['low', 'normal', 'immediate'].includes(urgency))) return null
  return { kind: 'keeper', keeper, message: body.message, title: asNonEmptyString(body.title), watch, delivery, urgency }
}

function readReaction(raw: unknown): ScheduleReaction | null {
  if (!isRecord(raw)) return null
  return {
    status: parseReactionStatus(raw.projection_status),
    turnStartedAt: timestamp(raw.turn_started_recorded_at_iso, raw.turn_started_recorded_at),
    turnFinishedAt: timestamp(raw.turn_finished_recorded_at_iso, raw.turn_finished_recorded_at),
    ackAt: timestamp(raw.event_queue_ack_recorded_at_iso, raw.event_queue_ack_recorded_at),
    cancelledAt: timestamp(raw.event_queue_cancelled_recorded_at_iso, raw.event_queue_cancelled_recorded_at),
    outcome: asNonEmptyString(raw.turn_finished_disposition),
    reason: asNonEmptyString(raw.reason),
  }
}

function readScheduleStatus(raw: unknown): ScheduleStatus | UnknownStatus | null {
  const text = asNonEmptyString(raw)
  return text === null ? null : parseScheduleStatus(text)
}

function readRun(raw: Record<string, unknown>, reaction: unknown, receipt: unknown): ScheduleRun {
  return {
    attemptId: asNonEmptyString(raw.attempt_id),
    status: readScheduleStatus(raw.status),
    settlement: asNonEmptyString(raw.settlement_kind),
    dueAt: timestamp(raw.due_at_iso, raw.due_at),
    dispatchStartedAt: timestamp(raw.started_at_iso, raw.started_at),
    dispatchFinishedAt: timestamp(raw.finished_at_iso, raw.finished_at),
    receipt: isRecord(receipt) ? asNonEmptyString(receipt.kind) : null,
    reaction: readReaction(reaction),
    error: asNonEmptyString(raw.error),
  }
}

function readSchedule(r: unknown): ScheduleRow | null {
  if (!isRecord(r)) return null
  const scheduleId = asNonEmptyString(r.schedule_id)
  if (!scheduleId) return null
  const payload = isRecord(r.payload) ? r.payload : null
  const body = isRecord(payload?.body) ? payload.body : null
  const actor = isRecord(r.requested_by) ? r.requested_by : null
  const cancellation = isRecord(r.cancellation) ? r.cancellation : null
  const canceller = isRecord(cancellation?.cancelled_by) ? cancellation.cancelled_by : null
  const hold = isRecord(r.runner_hold) ? r.runner_hold : null
  const holdKind = isRecord(hold?.reason) ? parseHoldKind(hold.reason) : null
  return {
    scheduleId,
    scheduleInstanceId: asNonEmptyString(r.schedule_instance_id),
    status: readScheduleStatus(r.status),
    dueAt: timestamp(r.due_at_iso, r.due_at),
    nextDueAt: timestamp(r.next_due_at_iso, r.next_due_at),
    requestedAt: timestamp(r.requested_at_iso, r.requested_at),
    requestedBy: asNonEmptyString(actor?.id),
    requestedByKind: parseActorKind(actor?.kind),
    createdAt: timestamp(r.created_at_iso, r.created_at),
    editedAt: timestamp(r.edited_at_iso, r.edited_at),
    expiresAt: timestamp(r.expires_at_iso, r.expires_at),
    expiresAtUnix: unixInstant(r.expires_at),
    cancellation: r.status === 'cancelled' ? {
      at: timestamp(r.cancelled_at_iso, r.cancelled_at), by: asNonEmptyString(canceller?.id),
      reason: asNonEmptyString(cancellation?.reason),
    } : null,
    recurrence: asNonEmptyString(r.recurrence_summary) ?? asNonEmptyString(r.recurrence_kind),
    repeat: readRepeat(r.recurrence),
    definition: readDefinition(payload?.kind, body),
    keeperName: asNonEmptyString(r.payload_keeper_name),
    target: asNonEmptyString(r.payload_target),
    summary: asNonEmptyString(r.payload_summary),
    message: payload?.kind === 'masc.keeper_wake' && typeof body?.message === 'string' ? body.message : null,
    action: payload?.kind === 'masc.lane_act' ? body?.action : undefined,
    lastWake: isRecord(r.last_wake) ? readRun(r.last_wake, r.keeper_reaction_evidence, r.dispatch_receipt) : null,
    queueStatus: isRecord(r.keeper_queue_evidence) ? parseQueueStatus(r.keeper_queue_evidence.projection_status) : null,
    hold: holdKind ? { kind: holdKind, at: timestamp(hold?.observed_at_iso, hold?.observed_at) } : null,
  }
}

export function decodeSchedulesResponse(raw: unknown): ScheduleProjection {
  if (!isRecord(raw)) return { state: 'unavailable', reason: '예약 목록 응답 형식이 잘못되었습니다.' }
  const error = asNonEmptyString(raw.schedule_store_read_error) ?? asNonEmptyString(raw.cursor_error)
  if (error) return { state: 'unavailable', reason: error }
  if (raw.schedule_store_known === false || raw.status !== 'ok' || !Array.isArray(raw.requests)) {
    return { state: 'unavailable', reason: '예약 원장을 읽지 못했습니다.' }
  }
  const rows = raw.requests.map(readSchedule).filter((r): r is ScheduleRow => r !== null)
  const fsm = isRecord(raw.fsm) ? raw.fsm : null
  const counts = isRecord(raw.counts) ? raw.counts : null
  const wakes = isRecord(raw.wake_counts) ? raw.wake_counts : null
  return {
    state: 'available', rows, totalCount: asSafeInt(raw.request_count) ?? rows.length,
    truncated: raw.truncated === true, nextCursor: asNonEmptyString(raw.next_cursor),
    keeperTargets: Array.isArray(raw.keeper_targets)
      ? asNonBlankStrings(raw.keeper_targets)
      : rows.flatMap((row) => row.keeperName === null ? [] : [row.keeperName]),
    counts: {
      active: asSafeInt(fsm?.active_count), due: asSafeInt(counts?.due),
      delivered: asSafeInt(wakes?.succeeded), terminalWithoutSuccess: asSafeInt(wakes?.failed),
    },
  }
}

export function decodeScheduleFailures(raw: unknown): ScheduleFailureItem[] {
  if (!isRecord(raw)) throw new Error('예약 실패 목록 응답 형식이 잘못되었습니다.')
  const error = asNonEmptyString(raw.schedule_store_read_error)
  if (error || raw.status !== 'ok' || raw.schedule_store_known !== true) {
    throw new Error(error ?? '예약 원장을 읽지 못했습니다.')
  }
  // A fleet page can never prove the absence of failures beyond its cursor.
  if (raw.schema !== 'masc.dashboard.schedule_failures.v1' || !Array.isArray(raw.requests)
      || raw.truncated === true || raw.next_cursor != null) {
    throw new Error('전체 예약 실패 목록을 확인할 수 없습니다.')
  }
  // Every row is a failure. Dropping even one would make a partial read
  // look complete, including when a successful dispatch lost its turn evidence.
  return raw.requests.map((value: unknown) => {
    const row = readSchedule(value)
    const wakeStatus = row?.lastWake?.status
    if (!row?.scheduleInstanceId || typeof row.status !== 'string' || row.status === 'cancelled'
        || !row.lastWake || (wakeStatus !== 'running' && wakeStatus !== 'succeeded' && wakeStatus !== 'failed')) {
      throw new Error('예약 실패 기록의 식별자 또는 상태를 확인할 수 없습니다.')
    }
    const failure = scheduleFailureDetail(row.lastWake)
    if (failure === null) throw new Error('예약 실패의 근거를 확인할 수 없습니다.')
    return {
      scheduleId: row.scheduleId,
      scheduleInstanceId: row.scheduleInstanceId,
      attemptId: row.lastWake.attemptId,
      summary: row.summary,
      target: row.target,
      error: failure.reason,
      failedAt: failure.at,
      failureLabel: failure.label,
    }
  })
}

export function decodeScheduleDetail(raw: unknown, scheduleId: string, instanceId: string): ScheduleDetail {
  if (!isRecord(raw)) throw new Error('회차 원장 응답 형식이 잘못되었습니다.')
  if (raw.status === 'not_found') throw new Error('이 예약은 현재 원장에 없습니다. 목록을 다시 읽어 주세요.')
  if (raw.status !== 'found') throw new Error(asNonEmptyString(raw.reason) ?? '회차 원장을 읽지 못했습니다.')
  const request = readSchedule(raw.request)
  if (raw.schedule_id !== scheduleId || request?.scheduleId !== scheduleId || request.scheduleInstanceId !== instanceId) {
    throw new Error('예약이 바뀌었습니다. 목록을 다시 읽어 주세요.')
  }
  if (!Array.isArray(raw.wakes)) throw new Error('응답에 회차 원장이 없습니다.')
  const wakes = raw.wakes.map((wake, index) => {
    if (!isRecord(wake) || wake.schedule_id !== scheduleId || wake.schedule_instance_id !== instanceId) {
      throw new Error('회차의 예약 식별자가 일치하지 않습니다.')
    }
    // The request's latest observation still supplies the reaction on servers
    // that publish only raw history rows.
    const run = readRun(wake, wake.keeper_reaction_evidence, wake.dispatch_receipt)
    return index === 0 && wake.keeper_reaction_evidence === undefined && request.lastWake
      ? { ...run, reaction: request.lastWake.reaction, receipt: request.lastWake.receipt }
      : run
  })
  const priorWakes = Array.isArray(raw.prior_wakes) ? raw.prior_wakes.map(wake => {
    if (!isRecord(wake) || wake.schedule_id !== scheduleId || !asNonEmptyString(wake.schedule_instance_id)
        || wake.schedule_instance_id === instanceId) throw new Error('이전 회차의 예약 식별자가 일치하지 않습니다.')
    return readRun(wake, wake.keeper_reaction_evidence, wake.dispatch_receipt)
  }) : []
  return { request, wakes, priorWakes, retention: asSafeInt(raw.wake_retention_per_schedule) }
}

type Tone = 'idle' | 'info' | 'ok' | 'warn' | 'err'
export type ScheduleLabel = readonly [text: string, tone: Tone]
type ScheduleReading = readonly [text: BilingualCopy, tone: Tone]

function localLabel([words, tone]: ScheduleReading): ScheduleLabel {
  return [resolveCopy(words), tone]
}

export function isTerminalSchedule(status: ScheduleStatus | UnknownStatus | null): boolean {
  return status === 'succeeded' || status === 'failed' || status === 'cancelled' || status === 'expired'
}

/** Known-live statuses only. An unrecognized status is not active work:
 *  action gates (cancel, active lists) must not offer it as live. */
export function isActiveScheduleStatus(status: ScheduleStatus | UnknownStatus | null): boolean {
  return status === 'scheduled' || status === 'due' || status === 'running'
}

export function observedKeeperReaction(run: ScheduleRun): ScheduleReaction | null {
  const reaction = run.reaction
  if (reaction === null) return null
  const status = reaction.status
  if (typeof status !== 'string') return null
  switch (status) {
    case 'matched_consumed_ack':
    case 'matched_turn_started':
    case 'matched_turn_finished':
    case 'matched_terminal_cancelled': return reaction
    case 'conflicting_terminal_evidence':
    case 'matched_stimulus':
    case 'not_found':
    case 'quarantined':
    case 'read_error':
    case 'missing_stimulus_id':
    case 'invalid_stimulus_id':
    case 'unrecognized_receipt': return null
    default: {
      const _exhaustive: never = status
      return _exhaustive
    }
  }
}

function scheduleFailureDetail(run: ScheduleRun) {
  const reaction = observedKeeperReaction(run)
  if (reaction?.outcome === 'failed'
      && (reaction.status === 'matched_turn_finished' || reaction.status === 'matched_consumed_ack')) {
    return { label: { ko: 'Keeper 턴 실패', en: 'Keeper turn failed' }, at: reaction.turnFinishedAt, reason: reaction.reason }
  }
  const [label, tone] = dispatchReading(run)
  if (tone === 'err') {
    return { label, at: run.dispatchFinishedAt, reason: run.error }
  }
  return null
}

export function scheduleRunFailure(run: ScheduleRun) {
  const failure = scheduleFailureDetail(run)
  return failure === null ? null : { ...failure, label: resolveCopy(failure.label) }
}

export function latestScheduleObservation(run: ScheduleRun): string | null {
  const reaction = observedKeeperReaction(run)
  return [run.dispatchStartedAt, run.dispatchFinishedAt, reaction?.turnStartedAt,
    reaction?.turnFinishedAt, reaction?.ackAt, reaction?.cancelledAt]
    .reduce<string | null>((latest, at) => at && (latest === null || at > latest) ? at : latest, null)
}

export function scheduleStatus(status: ScheduleStatus | UnknownStatus | null): ScheduleLabel {
  return localLabel(scheduleReading(status))
}

function scheduleReading(status: ScheduleStatus | UnknownStatus | null): ScheduleReading {
  switch (status) {
    case 'scheduled': return [{ ko: '예정', en: 'Scheduled' }, 'idle']
    case 'due': return [{ ko: '예정 시각 도달', en: 'Due' }, 'warn']
    case 'running': return [{ ko: '전달 시도 중', en: 'Delivering' }, 'info']
    case 'succeeded': return [{ ko: '전달 성공', en: 'Delivered' }, 'ok']
    case 'failed': return [{ ko: '전달 실패', en: 'Delivery failed' }, 'err']
    case 'cancelled': return [{ ko: '취소', en: 'Cancelled' }, 'idle']
    case 'expired': return [{ ko: '만료', en: 'Expired' }, 'idle']
    default: return [{ ko: '상태 미확인', en: 'Status unknown' }, 'idle']
  }
}

/** What a due schedule waits for, from the `kind` of its `hold`. */
export function holdLabel(kind: ScheduleHoldKind): string {
  switch (kind) {
    case 'waiting_until': return '예약 전달 시각 대기'
    case 'previous_occurrence_unconsumed': return '이전 회차 처리 대기'
    case 'target_intake_fenced': return 'Keeper 종료가 끝날 때까지 대기'
    case 'target_unread': return 'Add-on 선언 읽기 대기'
    case 'no_worker': return 'Add-on 워커 대기'
    case 'in_queue': return 'Add-on에서 차례 대기'
    case 'target_not_started': return 'Add-on 시작 대기'
  }
}

export function dispatchOutcome(run: ScheduleRun): ScheduleLabel {
  return localLabel(dispatchReading(run))
}

function dispatchReading(run: ScheduleRun): ScheduleReading {
  switch (run.settlement) {
    case 'cancelled_schedule': return [{ ko: '회차 취소', en: 'Run cancelled' }, 'idle']
    case 'orphaned_attempt': return [{ ko: '회차 정리', en: 'Orphaned run cleared' }, 'idle']
    case 'process_interrupted': return [{ ko: '전달 중단', en: 'Delivery interrupted' }, 'err']
    default: return scheduleReading(run.status)
  }
}

export function turnOutcome(outcome: string | null): string {
  switch (outcome) {
    case 'completed': return '턴 완료'
    case 'checkpointed': return '체크포인트 저장'
    case 'input_required': return '입력 대기'
    case 'cancelled': return '턴 취소'
    case 'skipped': return '턴 건너뜀'
    case 'failed': return '턴 실패'
    case 'rested': return '모델 휴식'
    default: return '턴 종료'
  }
}

const MISSING_STATUS_TEXT = '값 없음'

function unknownStatusText(status: UnknownStatus): string {
  return status.raw ?? MISSING_STATUS_TEXT
}

// What one evidence axis says about a wake. A result is an outcome the axis
// observed. A problem means the axis could not tell, and silent means it has
// nothing to add. Results from either axis show before problems.
type AxisReading =
  | { readonly kind: 'result'; readonly label: ScheduleLabel }
  | { readonly kind: 'problem'; readonly label: ScheduleLabel }
  | { readonly kind: 'silent' }

const SILENT_AXIS: AxisReading = { kind: 'silent' }

function axisResult(label: ScheduleLabel): AxisReading {
  return { kind: 'result', label }
}

function axisProblem(text: string): AxisReading {
  return { kind: 'problem', label: [text, 'warn'] }
}

function reactionAxis(reaction: ScheduleReaction): AxisReading {
  const status = reaction.status
  if (typeof status !== 'string') return axisProblem(`알 수 없는 반응 상태 · ${unknownStatusText(status)}`)
  switch (status) {
    case 'matched_consumed_ack': {
      const outcome = reaction.outcome
      if (outcome === null) return axisResult(['대기열 처리 확인', 'info'])
      return axisResult([turnOutcome(outcome), outcome === 'failed' ? 'err' : outcome === 'completed' ? 'ok' : 'info'])
    }
    case 'matched_terminal_cancelled': return axisResult(['대기열에서 취소', 'idle'])
    case 'matched_turn_finished':
      return axisResult([turnOutcome(reaction.outcome), reaction.outcome === 'failed' ? 'err' : 'info'])
    case 'matched_turn_started': return axisResult(['턴 시작 관측', 'info'])
    case 'conflicting_terminal_evidence': return axisResult(['종료 기록 충돌', 'warn'])
    case 'quarantined': return axisProblem('반응 기록 해석 실패')
    case 'read_error': return axisProblem('반응 기록 조회 실패')
    case 'missing_stimulus_id': return axisProblem('반응 추적 불가 · ID 없음')
    case 'invalid_stimulus_id': return axisProblem('반응 추적 불가 · ID 오류')
    case 'unrecognized_receipt': return axisProblem('전달 영수증 해석 실패')
    case 'matched_stimulus':
    case 'not_found': return SILENT_AXIS
    default: {
      const _exhaustive: never = status
      return _exhaustive
    }
  }
}

function queueAxis(queueStatus: QueueStatus | UnknownStatus): AxisReading {
  if (typeof queueStatus !== 'string') return axisProblem(`알 수 없는 대기열 상태 · ${unknownStatusText(queueStatus)}`)
  switch (queueStatus) {
    case 'matched_pending': return axisResult(['Keeper 대기열 대기', 'warn'])
    case 'matched_terminal_completed': return axisResult(['대기열 처리 확인', 'ok'])
    case 'matched_terminal_cancelled':
    case 'withdrawn_at_cancel':
    case 'retained_terminal_wake': return axisResult(['대기열에서 취소', 'idle'])
    case 'terminal_projection_pending': return axisResult(['대기열 종료 기록 반영 중', 'info'])
    case 'transfer_projection_pending': return axisResult(['다른 Keeper로 옮기는 중', 'info'])
    case 'evidence_invalid': return axisProblem('대기열 기록 불일치')
    case 'read_error': return axisProblem('대기열 조회 실패')
    case 'unrecognized_receipt': return axisProblem('전달 영수증 해석 실패')
    case 'not_found': return SILENT_AXIS
    default: {
      const _exhaustive: never = queueStatus
      return _exhaustive
    }
  }
}

export function runStatus(run: ScheduleRun | null, queueStatus?: QueueStatus | UnknownStatus | null): ScheduleLabel {
  if (run === null) return ['회차 기록 없음', 'idle']
  if (run.status === 'failed' || run.status === 'running') return dispatchOutcome(run)
  const reaction = run.reaction === null ? SILENT_AXIS : reactionAxis(run.reaction)
  const queue = queueStatus == null ? SILENT_AXIS : queueAxis(queueStatus)
  if (reaction.kind === 'result') return reaction.label
  if (queue.kind === 'result') return queue.label
  if (reaction.kind === 'problem') return reaction.label
  if (queue.kind === 'problem') return queue.label
  if (run.receipt === 'masc.lane_act.handed_over') return ['레인 인계', 'info']
  if (run.receipt === 'masc.keeper_receipt.delivered') return ['예약 영수증 전달', 'info']
  if (run.receipt === 'masc.patchbay.tick_emitted') return ['Patchbay 예약 신호 전달', 'info']
  if (run.status === 'succeeded') return ['전달 성공 · 턴 확인 전', 'info']
  return ['회차 상태 미확인', 'idle']
}
