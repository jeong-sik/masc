import { sameJson } from '../../lib/json-equality'
import { readInstantMs } from '../../lib/format-time'
import { asNonEmptyString } from '../../lib/json-coerce'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { WEEK_DAYS } from './schedule-calendar'
import { parseActorKind, readDefinition, readRepeat, scheduleStatus, type ScheduleRepeat, type ScheduleRow } from './schedule-observation'
import { parseScheduleStatus } from './schedule-status'
import { nextRuns } from './schedule-when'
import { calendarZone } from './schedule-zone'

export type ScheduleWriteKind = 'create' | 'edit' | 'cancel'

export interface ScheduleWritten {
  readonly scheduleId: string
  readonly scheduleInstanceId: string
  readonly recovered: boolean
  readonly timing: 'checked' | 'zone-unavailable' | 'calendar-disagrees' | 'cancelled'
}

type Fields = Readonly<Record<string, unknown>>
export interface ScheduleAuthor {
  readonly id: string
  readonly kind: 'human_operator' | 'automated_actor'
}

function byActor(value: unknown, actor: ScheduleAuthor): boolean {
  return text(actor.id) && isRecord(value) && value.id === actor.id && value.kind === actor.kind
}
type Timing = ScheduleWritten['timing']
type Previous = Pick<ScheduleRow, 'scheduleId' | 'scheduleInstanceId' | 'repeat' | 'nextDueAt' | 'dueAt' | 'expiresAtUnix'>

function text(value: unknown): value is string {
  return typeof value === 'string' && value !== '' && value === value.trim()
}

function instant(value: unknown): value is number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0
    && Number.isFinite(new Date(value * 1000).getTime())
}

function matchesPayload(args: Fields, payload: unknown): boolean {
  if (!isRecord(payload) || !isRecord(payload.body)) return false
  const body = payload.body
  const definition = readDefinition(payload.kind, body)
  if (definition?.kind === 'lane') {
    return text(args.installation_id) && body.installation_id === args.installation_id
      && isRecord(args.action) && sameJson(args.action, definition.action)
  }
  if (definition?.kind !== 'keeper' || !text(args.keeper_name) || body.keeper_name !== args.keeper_name
    || typeof args.message !== 'string' || !args.message.trim()
    || body.message !== args.message.replace(/^[ \t\n\r\f]+|[ \t\n\r\f]+$/g, '')) return false
  for (const key of ['title', 'urgency', 'delivery'] as const) {
    if ((body[key] ?? null) !== (args[key] ?? null)) return false
  }
  // A GitHub watch is sent as a URL and stored as the repository and run or commit.
  return ['until_github_run', 'until_github_checks'].every(key =>
    (args[key] ?? null) === (definition.watch?.field === key ? definition.watch.url : null))
}

function matchesCancellation(args: Fields, data: Fields, row: Fields): boolean {
  if (data.status !== 'ok' || row.status !== 'cancelled' || !instant(row.cancelled_at)
    || row.next_due_at !== null || !text(args.reason) || data.reason !== args.reason
    || !isRecord(row.cancellation) || row.cancellation.reason !== args.reason) return false
  const actor = data.cancelled_by
  const stored = row.cancellation.cancelled_by
  return isRecord(actor) && isRecord(stored) && text(actor.id) && parseActorKind(actor.kind) !== null
    && stored.id === actor.id && stored.kind === actor.kind
}

function matchesRule(args: Fields, rule: ScheduleRepeat): boolean {
  if (rule.kind !== args.recurrence_kind) return false
  switch (rule.kind) {
    case 'one_shot': return true
    case 'interval': return rule.seconds > 0 && rule.seconds === args.recurrence_interval_sec
    case 'daily': return rule.zone === args.recurrence_timezone && rule.hour === args.recurrence_hour
      && rule.minute === args.recurrence_minute && rule.second === args.recurrence_second
    case 'cron': return rule.zone === args.recurrence_timezone && rule.expression === args.recurrence_cron
  }
}

function checkCalendar(
  rule: Extract<ScheduleRepeat, { kind: 'daily' | 'cron' }>,
  from: string | null, afterMs: number, due: number,
): Timing | null {
  const zone = calendarZone(rule.zone)
  if (zone === null) return 'zone-unavailable'
  const times = nextRuns(rule.kind === 'daily'
    ? { kind: 'weekly', days: WEEK_DAYS, hours: [rule.hour], minute: rule.minute, second: rule.second, zone: rule.zone, from }
    : { ...rule, from }, afterMs, 1)
  if (times === null) return null
  if (times[0] === due * 1000) return 'checked'
  // Named zones can change between server and browser zone database releases.
  return zone.kind === 'region' ? 'calendar-disagrees' : null
}

// An edit without timing arguments keeps the ledger's next run and expiry.
// Explicit RFC 3339 instants are truncated to whole seconds by Tool_schedule.
function checkTime(args: Fields, prior: Previous | null, row: Fields): Timing | null {
  const rule = readRepeat(row.recurrence)
  if (row.recurrence_kind !== undefined && row.recurrence_kind !== rule?.kind) return null
  if (!rule || !instant(row.requested_at) || !instant(row.due_at) || row.next_due_at !== row.due_at) return null
  if (args.recurrence_kind === undefined) {
    if (!prior || !prior.repeat || !sameJson(rule, prior.repeat)) return null
    const before = readInstantMs(prior.nextDueAt ?? prior.dueAt)
    if (before === null || row.expires_at !== prior.expiresAtUnix) return null
    const elapsed = Math.floor(row.due_at) - Math.floor(before / 1000)
    if (elapsed === 0) return 'checked'
    // A run can advance a recurring schedule without replacing the instance.
    // Check membership in the rule, even when the runner skipped missed runs.
    if (elapsed < 0 || rule.kind === 'one_shot') return null
    if (rule.kind === 'interval') return rule.seconds > 0 && elapsed % rule.seconds === 0 ? 'checked' : null
    return checkCalendar(rule, null, row.due_at * 1000 - 1, row.due_at)
  }
  if (!matchesRule(args, rule) || row.expires_at !== (args.expires_at_unix ?? null)) return null
  if (typeof args.due_at_iso === 'string') {
    const explicit = readInstantMs(args.due_at_iso)
    return explicit !== null && Math.floor(explicit / 1000) === row.due_at ? 'checked' : null
  }
  if (rule.kind !== 'daily' && rule.kind !== 'cron') return null
  if (row.due_at <= row.requested_at) return null
  return checkCalendar(rule, asNonEmptyString(args.recurrence_start_date), row.requested_at * 1000, row.due_at)
}

export function scheduleReceipt(
  kind: ScheduleWriteKind, prior: Previous | null, args: Fields, response: unknown, author?: ScheduleAuthor,
): Result<ScheduleWritten, string> {
  const id = args.schedule_id
  const unconfirmed = err('예약 원장에서 이 요청의 결과를 확인하지 못했습니다. 다시 보내기 전에 예약을 확인하세요.'
    + (text(id) ? ' · ' + id : ''))
  if (!text(id) || !isRecord(response) || response.ok !== true || !isRecord(response.data)
    || response.error != null || response.error_code != null
    || (response.success !== undefined && response.success !== true)) return unconfirmed
  return savedSchedule(kind, prior, args, id, response.data, false, unconfirmed, author)
}

export function duplicateSchedule(args: Fields, response: unknown, author?: ScheduleAuthor): Result<ScheduleWritten, string> | null {
  const id = args.schedule_id
  if (!text(id) || !isRecord(response) || response.ok !== false || !isRecord(response.data)
    || (response.success !== undefined && response.success !== false)) return null
  const data = response.data
  if (data.status !== 'error' || data.error_kind !== 'schedule_already_exists' || data.schedule_id !== id) return null
  if (!text(data.existing_instance_id)) {
    return err('이미 사용한 예약 번호입니다. 새로 등록하기 전에 예약 이력을 확인하세요. · ' + id)
  }
  const review = err('이미 등록된 예약입니다. 현재 초안과 일치하는지 확인하지 못했습니다. 변경하려면 기존 예약을 수정하세요. · ' + id)
  if (!isRecord(data.existing) || data.existing.schedule_instance_id !== data.existing_instance_id) return review
  return savedSchedule('create', null, args, id, data.existing, true, review, author)
}

/** A read after a lost response can also see a row owned by another
 * account. The reader may be authorized to inspect both rows. */
export function observedSchedule(args: Fields, data: unknown, author: ScheduleAuthor): Result<ScheduleWritten, string> {
  const id = args.schedule_id
  const unknown = err('요청한 예약과 일치하는 등록 기록을 확인하지 못했습니다.')
  if (!text(id) || !isRecord(data)
    || 'error' in data || 'error_code' in data || ('ok' in data && data.ok !== true)
    || ('success' in data && data.success !== true)) return unknown
  const matched = savedSchedule('create', null, args, id, data, true, unknown, author)
  if (matched.ok || data.schedule_id !== id || !text(data.schedule_instance_id)
    || !byActor(data.scheduled_by, author) || !byActor(data.requested_by, author)) return matched
  const status = parseScheduleStatus(data.status)
  if (typeof status !== 'string') return unknown
  return err(`같은 번호와 작성자의 현재 예약 상태는 ${scheduleStatus(status)[0]}입니다. 최초 요청과 일치하는지는 확인하지 못했습니다. 예약 이력을 확인하세요.`)
}

function savedSchedule(
  kind: ScheduleWriteKind, prior: Previous | null, args: Fields, id: string, data: Fields,
  recovered: boolean, unconfirmed: Result<never, string>, author?: ScheduleAuthor,
): Result<ScheduleWritten, string> {
  const row = kind === 'cancel' ? data.schedule : data
  if (!isRecord(row) || row.schedule_id !== id || !text(row.schedule_instance_id)) return unconfirmed
  if (author && !byActor(row.requested_by, author)) return unconfirmed
  const instance = row.schedule_instance_id
  if (kind === 'create') {
    if (!author || !byActor(row.scheduled_by, author) || prior || !instant(row.created_at) || row.edited_at !== null
        || !Array.isArray(row.prior_instance_ids) || row.prior_instance_ids.length !== 0) return unconfirmed
  } else {
    if (!prior || id !== prior.scheduleId || !text(prior.scheduleInstanceId)
      || args.expected_schedule_instance_id !== prior.scheduleInstanceId) return unconfirmed
    if (kind === 'cancel') {
      if (instance !== prior.scheduleInstanceId || !matchesCancellation(args, data, row)) return unconfirmed
      return ok({ scheduleId: id, scheduleInstanceId: instance, recovered, timing: 'cancelled' })
    }
    // Only instances with a recorded wake appear in prior_instance_ids.
    if (instance === prior.scheduleInstanceId || !instant(row.edited_at)) return unconfirmed
  }
  if (row.status !== 'scheduled' || row.cancellation !== null || row.cancelled_at != null
    || !matchesPayload(args, row.payload)) return unconfirmed
  const timing = checkTime(args, prior, row)
  if (timing === null || (recovered && timing !== 'checked')) return unconfirmed
  return ok({ scheduleId: id, scheduleInstanceId: instance, recovered, timing })
}
