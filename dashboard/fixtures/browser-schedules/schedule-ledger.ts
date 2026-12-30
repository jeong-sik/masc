// This in-memory ledger uses the preview to return the first run after an
// edit. It never executes jobs.
import { readInstantMs } from '../../src/lib/format-time'
import { randomUuid } from '../../src/lib/uuid'
import { WEEK_DAYS } from '../../src/workspaces/work/schedule-calendar'
import { nextRuns, type WeeklyWhen, type CronWhen } from '../../src/workspaces/work/schedule-when'
import {
  gqlScheduledAutomationDetailData,
  gqlScheduledAutomationNotFoundData,
  gqlScheduledAutomationPageData,
  gqlScheduleRequestFromRest,
} from '../../src/test-support/gate-graphql'
import { clock, schedules } from './examples'
import { isRecord } from '../../src/lib/type-guards'
import { asNonEmptyString } from '../../src/lib/json-coerce'

function initialRows(): Entry[] {
  const now = new Date()
  const timezone = Intl.DateTimeFormat().resolvedOptions().timeZone
  return schedules.map<Entry>(([keeper, title, hour, minute, state], index) => {
    const cancelled = state === 'cancelled'
    const at = new Date(now)
    at.setDate(at.getDate() + (cancelled ? -1 : 1))
    at.setHours(hour, minute, 0, 0)
    return {
      schedule_id: 'example-' + index,
      schedule_instance_id: 'initial-' + index,
      status: cancelled ? 'cancelled' : 'scheduled',
      payload_summary: title,
      payload_keeper_name: keeper,
      payload_target: 'keeper:' + keeper,
      payload: { kind: 'masc.keeper_wake', body: { keeper_name: keeper, title, message: '완료한 사항과 확인이 필요한 항목을 정리해 주세요.' } },
      due_at_iso: at.toISOString(),
      next_due_at_iso: cancelled ? null : at.toISOString(),
      recurrence_summary: dailySummary(hour, minute, 0, timezone),
      recurrence: { kind: 'daily', hour, minute, second: 0, timezone },
    }
  })
}

type Entry = {
  schedule_id: string
  schedule_instance_id: string
  status: 'scheduled' | 'cancelled'
  cancelled_at_iso?: string
  cancellation?: { reason: string; cancelled_by?: { id: string; kind: string } }
  payload_summary: string
  payload_keeper_name: string
  payload_target: string
  payload: { kind: string; body: Record<string, unknown> }
  due_at_iso: string | null
  next_due_at_iso: string | null
  recurrence_summary: string
  recurrence: Record<string, unknown>
}

const initial = initialRows()

export function hasInitialSchedule(id: string | undefined, instance: string | undefined): boolean {
  return initial.some(row => row.schedule_id === id && row.schedule_instance_id === instance)
}

function scheduleOrder(a: Entry, b: Entry): number {
  if (a.status !== b.status) return a.status === 'scheduled' ? -1 : 1
  const left = readInstantMs(a.due_at_iso) ?? Infinity
  const right = readInstantMs(b.due_at_iso) ?? Infinity
  if (left !== right) return left - right
  if (a.schedule_id === b.schedule_id) return 0
  return a.schedule_id < b.schedule_id ? -1 : 1
}

function dailySummary(hour: number, minute: number, second: number, zone: string) {
  return '매일 ' + clock(hour, minute) + ':' + String(second).padStart(2, '0') + ' ' + zone
}

function firstRun(when: WeeklyWhen | CronWhen, now: number) {
  const [first] = nextRuns(when, now, 1) ?? []
  return first === undefined ? null : new Date(first).toISOString()
}

function timing(args: Record<string, unknown>, now: number) {
  const kind = args.recurrence_kind
  const timezone = asNonEmptyString(args.recurrence_timezone)
  const from = asNonEmptyString(args.recurrence_start_date)
  const due = asNonEmptyString(args.due_at_iso)
  if (from && due) return null
  switch (kind) {
    case 'daily': {
      if (!timezone) return null
      const hour = Number(args.recurrence_hour)
      const minute = Number(args.recurrence_minute)
      const second = Number(args.recurrence_second)
      const next_due_at_iso = due ?? firstRun({
        kind: 'weekly', days: WEEK_DAYS, hours: [hour], minute, second, zone: timezone, from,
      }, now)
      if (!next_due_at_iso) return null
      return { next_due_at_iso, recurrence_summary: dailySummary(hour, minute, second, timezone),
        recurrence: { kind, timezone, hour, minute, second } }
    }
    case 'cron': {
      const expression = asNonEmptyString(args.recurrence_cron)
      if (!timezone || !expression) return null
      const next_due_at_iso = due ?? firstRun({ kind, expression, zone: timezone, from }, now)
      if (!next_due_at_iso) return null
      return { next_due_at_iso, recurrence_summary: 'Cron ' + expression + ' ' + timezone,
        recurrence: { kind, timezone, expression } }
    }
    case 'interval':
      return { next_due_at_iso: due, recurrence_summary: String(args.recurrence_interval_sec) + '초마다',
        recurrence: { kind, interval_sec: args.recurrence_interval_sec } }
    case 'one_shot':
      return { next_due_at_iso: due, recurrence_summary: '한 번', recurrence: { kind } }
    default: return null
  }
}

export function scheduleLedger() {
  const rows = initial.map(row => ({ ...row }))

  /** The answer to `ScheduledAutomationPageQuery`. */
  function page(vars: Record<string, unknown>) {
    const target = asNonEmptyString(vars.payloadTarget)
    const scoped = rows.filter(row => !target || row.payload_target === target)
    const active = scoped.filter(row => row.status === 'scheduled')
    const requests = (vars.activeOnly === true ? active : scoped).sort(scheduleOrder)
    return Response.json({ data: gqlScheduledAutomationPageData(requests.map(gqlScheduleRequestFromRest), {
      activeOnlySelector: vars.activeOnly === true, payloadTargetSelector: target,
      keeperTargets: [...new Set(rows.map(row => row.payload_keeper_name))],
      fsm: { activeCount: active.length },
    }) })
  }

  /** The answer to `ScheduledAutomationDetailQuery`. */
  function detail(vars: Record<string, unknown>) {
    const id = String(vars.scheduleId)
    const row = rows.find(item => item.schedule_id === id)
    return Response.json({ data: row
      ? gqlScheduledAutomationDetailData(gqlScheduleRequestFromRest(row))
      : gqlScheduledAutomationNotFoundData(id) })
  }

  function write(op: 'create' | 'update' | 'cancel', args: unknown) {
    const invalid = () => Response.json({ error: '예약 입력을 확인하세요.' }, { status: 400 })
    if (!isRecord(args)) return invalid()
    const row = op === 'create' ? undefined : rows.find(item => item.schedule_id === args.schedule_id)
    if (op !== 'create' && (!row || row.status !== 'scheduled' || row.schedule_instance_id !== args.expected_schedule_instance_id)) {
      return Response.json({ error: '대상이 바뀌었습니다. 예약을 다시 확인하세요.' }, { status: 409 })
    }
    if (op === 'cancel' && row) {
      const reason = asNonEmptyString(args.reason)
      if (!reason) return invalid()
      row.status = 'cancelled'
      row.cancelled_at_iso = new Date().toISOString()
      const cancelled_by = { id: 'preview', kind: 'human_operator' }
      row.cancellation = { reason, cancelled_by }
      row.next_due_at_iso = null
      const schedule = { ...row, next_due_at: null, cancelled_at: Date.parse(row.cancelled_at_iso) / 1000 }
      return Response.json({ ok: true, data: { status: 'ok', schedule, reason, cancelled_by } })
    }
    const keeper = asNonEmptyString(args.keeper_name)
    const message = asNonEmptyString(args.message)
    const title = asNonEmptyString(args.title)
    const now = Date.now()
    const rule = row && args.recurrence_kind === undefined ? row : timing(args, now)
    if (!keeper || !message || !rule) return invalid()
    // An older history entry must not reach a new edit after a reset.
    const schedule_instance_id = randomUuid()
    const schedule_id = row?.schedule_id ?? asNonEmptyString(args.schedule_id) ?? randomUuid()
    if (!row && rows.some(item => item.schedule_id === schedule_id)) {
      return Response.json({ ok: false, data: { status: 'error', error_kind: 'schedule_already_exists', schedule_id } }, { status: 400 })
    }
    const saved: Entry = {
      schedule_id, schedule_instance_id, status: 'scheduled',
      payload_summary: title ?? message, payload_keeper_name: keeper, payload_target: 'keeper:' + keeper,
      payload: { kind: 'masc.keeper_wake', body: { keeper_name: keeper, title, message, delivery: args.delivery } },
      due_at_iso: rule.next_due_at_iso, next_due_at_iso: rule.next_due_at_iso,
      recurrence: rule.recurrence, recurrence_summary: rule.recurrence_summary,
    }
    if (row) Object.assign(row, saved)
    else rows.push(saved)
    const due_at = saved.due_at_iso ? Math.floor(Date.parse(saved.due_at_iso) / 1000) : null
    return Response.json({ ok: true, data: {
      ...saved, requested_at: now / 1000, created_at: now / 1000, edited_at: row ? now / 1000 : null,
      due_at, next_due_at: due_at, cancellation: null, prior_instance_ids: [], expires_at: null,
    } }, { status: row ? 200 : 201 })
  }

  return { page, detail, write }
}
