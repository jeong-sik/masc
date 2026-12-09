/**
 * Runtime → Add-ons: Layer 3 per-module `일정` card (`lane:<installationId>`).
 *
 * Wraps the card in a collapsed `<details>` and fetches `GET /api/v1/dashboard/scheduled-automation`
 * strictly when opened (plus manual refresh and post-mutation reload), keeping 0 mount fetches.
 * Admin sessions (`canAdmin`) may create (`masc_schedule_lane_act_create`), update active `lane`
 * schedules (`masc_schedule_lane_act_update`), and cancel non-terminal schedules (`masc_schedule_cancel`).
 */

import { html } from '../../lib/html'
import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { apiGet, apiMutate, currentSessionEpoch, isEpochCurrent, resourceCache } from '../../core'
import { err, ok, type Result } from '../../lib/result'
import { isJsonRecord } from '../../lib/wire-decode'
import { pushShellToast } from '../../shell/shell-state'
import { scheduleCancelFailure } from '../work/schedule-cancel-failure'
import {
  decodeSchedulesResponse,
  isActiveScheduleStatus,
  laneSchedulePagePath,
  runStatus,
  scheduleKey,
  scheduleStatus,
  scheduleTime,
  type ScheduleLabel,
  type ScheduleProjection,
  type ScheduleRepeat,
  type ScheduleRow,
} from '../work/schedule-observation'

export const SCHEDULE_CREATE_TOOL_PATH = '/api/v1/tools/masc_schedule_lane_act_create'
export const SCHEDULE_UPDATE_TOOL_PATH = '/api/v1/tools/masc_schedule_lane_act_update'
export const SCHEDULE_CANCEL_TOOL_PATH = '/api/v1/tools/masc_schedule_cancel'

const RECURRENCE_KINDS = ['one_shot', 'interval', 'daily', 'cron'] as const
export type LaneScheduleRecurrenceKind = (typeof RECURRENCE_KINDS)[number]

const DUE_MODES = ['relative', 'iso', 'auto'] as const
export type LaneScheduleDueMode = (typeof DUE_MODES)[number]

export interface ScheduleTimingDraft {
  readonly recurrenceKind: LaneScheduleRecurrenceKind
  readonly dueMode: LaneScheduleDueMode
  readonly dueInSec: string
  readonly dueAtIso: string
  readonly intervalSec: string
  readonly dailyHour: string
  readonly dailyMinute: string
  readonly dailySecond: string
  readonly cronExpr: string
  readonly timezone: string
}

export interface LaneScheduleFormDraft extends ScheduleTimingDraft {
  readonly scheduleId: string
  readonly actionText: string
  readonly changeTiming: boolean
}

const DEFAULT_CREATE_DRAFT: LaneScheduleFormDraft = {
  scheduleId: '',
  actionText: '{}',
  changeTiming: true,
  recurrenceKind: 'one_shot',
  dueMode: 'relative',
  dueInSec: '60',
  dueAtIso: '',
  intervalSec: '3600',
  dailyHour: '9',
  dailyMinute: '0',
  dailySecond: '0',
  cronExpr: '',
  timezone: 'Asia/Seoul',
}

const NON_NEG_DIGITS = /^\d+$/
const RFC3339_OFFSET = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(Z|[+-](\d{2}):(\d{2}))$/

function parseIntInRange(raw: string, min: number, max: number): number | null {
  const trimmed = raw.trim()
  if (!NON_NEG_DIGITS.test(trimmed)) return null
  const value = Number(trimmed)
  return Number.isSafeInteger(value) && value >= min && value <= max ? value : null
}

function parseRfc3339Offset(raw: string): string | null {
  const trimmed = raw.trim()
  const match = RFC3339_OFFSET.exec(trimmed)
  if (match === null) return null
  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  const hour = Number(match[4])
  const minute = Number(match[5])
  const second = Number(match[6])
  if (month < 1 || month > 12 || hour > 23 || minute > 59 || second > 59) return null
  const maxDay = new Date(Date.UTC(year, month, 0)).getUTCDate()
  if (day < 1 || day > maxDay) return null
  if (match[7] !== 'Z') {
    const offHour = Number(match[8])
    const offMin = Number(match[9])
    if (offHour > 23 || offMin > 59) return null
  }
  return Number.isFinite(Date.parse(trimmed)) ? trimmed : null
}

/** Parse and verify a Lane `action` JSON string is a JSON object (`{ ... }`). */
export function parseLaneActionJson(raw: string): Result<Record<string, unknown>, string> {
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch {
    return err('action JSON 형식을 확인해 주세요.')
  }
  return isJsonRecord(parsed) ? ok(parsed) : err('action 은 JSON 객체({ ... })여야 해요.')
}

/** Build validated due + recurrence arguments matching `masc_schedule_lane_act_{create,update}.toml`. */
export function buildLaneScheduleTiming(draft: ScheduleTimingDraft): Result<Record<string, unknown>, string> {
  const kind = draft.recurrenceKind
  const calendar = kind === 'daily' || kind === 'cron'
  const args: Record<string, unknown> = { recurrence_kind: kind }

  if (draft.dueMode === 'relative') {
    const seconds = parseIntInRange(draft.dueInSec, 1, Number.MAX_SAFE_INTEGER)
    if (seconds === null) return err('due_in_sec 은 1 이상의 정수여야 해요.')
    args.due_in_sec = seconds
  } else if (draft.dueMode === 'iso') {
    const iso = parseRfc3339Offset(draft.dueAtIso)
    if (iso === null) return err('due_at_iso 는 Z 또는 +09:00 오프셋이 포함된 RFC 3339 시각이어야 해요.')
    args.due_at_iso = iso
  } else if (!calendar) {
    return err('한 번/간격 반복 일정에는 due_in_sec 또는 due_at_iso 가 필요해요.')
  }

  switch (kind) {
    case 'one_shot':
      return ok(args)
    case 'interval': {
      const intervalSec = parseIntInRange(draft.intervalSec, 1, Number.MAX_SAFE_INTEGER)
      if (intervalSec === null) return err('반복 간격(초)은 1 이상의 정수여야 해요.')
      args.recurrence_interval_sec = intervalSec
      return ok(args)
    }
    case 'daily': {
      const hour = parseIntInRange(draft.dailyHour, 0, 23)
      const minute = parseIntInRange(draft.dailyMinute, 0, 59)
      const second = draft.dailySecond.trim() === '' ? 0 : parseIntInRange(draft.dailySecond, 0, 59)
      const zone = draft.timezone.trim()
      if (hour === null || minute === null || second === null) {
        return err('매일 실행 시각은 시(0~23)·분(0~59)·초(0~59) 정수여야 해요.')
      }
      if (zone === '') return err('반복 시간대를 적어 주세요 (예: Asia/Seoul 또는 +09:00).')
      args.recurrence_hour = hour
      args.recurrence_minute = minute
      args.recurrence_second = second
      args.recurrence_timezone = zone
      return ok(args)
    }
    case 'cron': {
      const cron = draft.cronExpr.trim()
      const zone = draft.timezone.trim()
      if (cron === '') return err('5-field Cron 식을 적어 주세요 (예: 0 9 * * 1-5).')
      if (zone === '') return err('반복 시간대를 적어 주세요 (예: Asia/Seoul 또는 +09:00).')
      args.recurrence_cron = cron
      args.recurrence_timezone = zone
      return ok(args)
    }
  }
}

export function buildLaneScheduleCreateBody(
  installationId: string,
  draft: LaneScheduleFormDraft,
): Result<Record<string, unknown>, string> {
  const action = parseLaneActionJson(draft.actionText)
  if (!action.ok) return action
  const timing = buildLaneScheduleTiming(draft)
  if (!timing.ok) return timing
  const scheduleId = draft.scheduleId.trim()
  return ok({
    installation_id: installationId,
    action: action.value,
    ...timing.value,
    ...(scheduleId === '' ? {} : { schedule_id: scheduleId }),
  })
}

export function buildLaneScheduleUpdateBody(
  row: Pick<ScheduleRow, 'scheduleId' | 'scheduleInstanceId' | 'expiresAt' | 'expiresAtUnix'>,
  installationId: string,
  draft: LaneScheduleFormDraft,
): Result<Record<string, unknown>, string> {
  const action = parseLaneActionJson(draft.actionText)
  if (!action.ok) return action
  const body: Record<string, unknown> = {
    schedule_id: row.scheduleId,
    ...(row.scheduleInstanceId === null ? {} : { expected_schedule_instance_id: row.scheduleInstanceId }),
    installation_id: installationId,
    action: action.value,
  }
  if (draft.changeTiming) {
    const timing = buildLaneScheduleTiming(draft)
    if (!timing.ok) return timing
    Object.assign(body, timing.value)
    // `masc_schedule_lane_act_update` clears stored expiry when timing changes omit `expires_at_unix`.
    const expiry = row.expiresAtUnix ?? (row.expiresAt === null ? null : Date.parse(row.expiresAt) / 1000)
    if (expiry !== null && Number.isFinite(expiry)) body.expires_at_unix = expiry
  }
  return ok(body)
}

export function buildLaneScheduleCancelBody(
  row: Pick<ScheduleRow, 'scheduleId' | 'scheduleInstanceId'>,
  reason: string,
): Result<Record<string, unknown>, string> {
  const trimmed = reason.trim()
  if (trimmed === '') return err('취소 이유를 적어 주세요.')
  return ok({
    schedule_id: row.scheduleId,
    ...(row.scheduleInstanceId === null ? {} : { expected_schedule_instance_id: row.scheduleInstanceId }),
    reason: trimmed,
  })
}

function canEditLaneSchedule(row: ScheduleRow): boolean {
  return row.definition?.kind === 'lane' && (row.status === 'scheduled' || row.status === 'due')
}

function editDraftFromRow(row: ScheduleRow): LaneScheduleFormDraft {
  const action = row.definition?.kind === 'lane' ? row.definition.action : {}
  const repeat = row.repeat
  const recurrenceKind: LaneScheduleRecurrenceKind = repeat?.kind ?? 'one_shot'
  const dueAtIso = row.nextDueAt ?? row.dueAt ?? ''
  const dueMode: LaneScheduleDueMode = dueAtIso !== '' ? 'iso' : (recurrenceKind === 'daily' || recurrenceKind === 'cron' ? 'auto' : 'relative')
  return {
    ...DEFAULT_CREATE_DRAFT,
    actionText: JSON.stringify(action, null, 2),
    changeTiming: false,
    recurrenceKind,
    dueMode,
    dueAtIso,
    intervalSec: repeat?.kind === 'interval' ? String(repeat.seconds) : DEFAULT_CREATE_DRAFT.intervalSec,
    dailyHour: repeat?.kind === 'daily' ? String(repeat.hour) : DEFAULT_CREATE_DRAFT.dailyHour,
    dailyMinute: repeat?.kind === 'daily' ? String(repeat.minute) : DEFAULT_CREATE_DRAFT.dailyMinute,
    dailySecond: repeat?.kind === 'daily' ? String(repeat.second) : DEFAULT_CREATE_DRAFT.dailySecond,
    cronExpr: repeat?.kind === 'cron' ? repeat.expression : '',
    timezone: repeat?.kind === 'daily' || repeat?.kind === 'cron' ? repeat.zone : DEFAULT_CREATE_DRAFT.timezone,
  }
}

function formatRepeat(repeat: ScheduleRepeat | null): string {
  if (repeat === null || repeat.kind === 'one_shot') return '한 번'
  switch (repeat.kind) {
    case 'interval':
      return `${repeat.seconds}초마다`
    case 'daily': {
      const hh = String(repeat.hour).padStart(2, '0')
      const mm = String(repeat.minute).padStart(2, '0')
      const ss = String(repeat.second).padStart(2, '0')
      return `매일 ${hh}:${mm}:${ss} (${repeat.zone})`
    }
    case 'cron':
      return `cron ${repeat.expression} (${repeat.zone})`
  }
}

function formatActionSummary(row: ScheduleRow): string | null {
  if (row.definition?.kind === 'lane') return JSON.stringify(row.definition.action)
  if (row.action !== undefined) return JSON.stringify(row.action)
  return row.summary
}

const TONE_COLOR: Readonly<Record<ScheduleLabel[1], string>> = {
  idle: 'var(--fg-2)',
  info: 'var(--info-fg)',
  ok: 'var(--ok-fg)',
  warn: 'var(--warn-fg)',
  err: 'var(--err-fg)',
}

type LoadState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'loaded'; readonly projection: ScheduleProjection }

type ActiveForm =
  | { readonly kind: 'create' }
  | { readonly kind: 'edit'; readonly row: ScheduleRow }
  | { readonly kind: 'cancel'; readonly row: ScheduleRow }

export interface AddonSchedulesCardProps {
  readonly installationId: string
  readonly canAdmin: boolean
}

const INPUT_STYLE = {
  padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-border)',
  borderRadius: 'var(--radius-sm)',
} as const

export function AddonSchedulesCard({ installationId, canAdmin }: AddonSchedulesCardProps) {
  const [open, setOpen] = useState(false)
  const [loadState, setLoadState] = useState<LoadState>({ kind: 'idle' })
  const [refreshing, setRefreshing] = useState(false)
  const [form, setForm] = useState<ActiveForm | null>(null)
  const [draft, setDraft] = useState<LaneScheduleFormDraft>(DEFAULT_CREATE_DRAFT)
  const [cancelReason, setCancelReason] = useState('')
  const [formError, setFormError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const mountedRef = useRef(true)
  const hasLoadedRef = useRef(false)
  const loadAbortRef = useRef<AbortController | null>(null)
  const mutationInFlightRef = useRef(false)
  const mutationReqIdRef = useRef(0)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [])

  const loadSchedules = async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    hasLoadedRef.current = true
    setRefreshing(true)
    setLoadState((prev) => (prev.kind === 'idle' || prev.kind === 'failed' ? { kind: 'loading' } : prev))
    const res = await apiGet<ScheduleProjection>(laneSchedulePagePath(installationId, false), {
      signal: ctrl.signal,
      decode: decodeSchedulesResponse,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) return
    setRefreshing(false)
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      hasLoadedRef.current = false
      setLoadState({ kind: 'failed', message: res.error.message })
      return
    }
    setLoadState({ kind: 'loaded', projection: res.value })
  }

  const handleToggle = (event: SyntheticEvent) => {
    const nextOpen = (event.currentTarget as HTMLDetailsElement).open
    setOpen(nextOpen)
    if (nextOpen && !hasLoadedRef.current) void loadSchedules()
  }

  const openCreate = () => {
    if (!canAdmin || busy) return
    setFormError(null)
    setDraft(DEFAULT_CREATE_DRAFT)
    setForm({ kind: 'create' })
  }

  const openEdit = (row: ScheduleRow) => {
    if (!canAdmin || busy) return
    setFormError(null)
    setDraft(editDraftFromRow(row))
    setForm({ kind: 'edit', row })
  }

  const openCancel = (row: ScheduleRow) => {
    if (!canAdmin || busy) return
    setFormError(null)
    setCancelReason('')
    setForm({ kind: 'cancel', row })
  }

  const closeForm = () => {
    if (busy) return
    setForm(null)
    setFormError(null)
  }

  const runMutation = async (
    path: string,
    body: Record<string, unknown>,
    successToast: string,
    cancelScheduleId: string | null = null,
  ) => {
    if (!canAdmin || mutationInFlightRef.current) return
    const startEpoch = currentSessionEpoch()
    const reqId = mutationReqIdRef.current + 1
    mutationReqIdRef.current = reqId
    mutationInFlightRef.current = true
    setBusy(true)
    setFormError(null)
    try {
      const res = await apiMutate<unknown>('POST', path, body)
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || mutationReqIdRef.current !== reqId) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        const message = cancelScheduleId !== null
          ? scheduleCancelFailure(res.error, cancelScheduleId)
          : res.error.message
        setFormError(message)
        return
      }
      if (!isJsonRecord(res.value) || res.value.ok !== true) {
        const detail = isJsonRecord(res.value) && typeof res.value.message === 'string' && res.value.message.trim() !== ''
          ? res.value.message
          : '원장이 반환한 저장 결과를 확인할 수 없습니다.'
        setFormError(detail)
        return
      }
      setForm(null)
      setFormError(null)
      setCancelReason('')
      pushShellToast(successToast, 'success')
      resourceCache.invalidateTopic('schedules')
      void loadSchedules()
    } finally {
      if (mutationReqIdRef.current === reqId) {
        mutationInFlightRef.current = false
        if (mountedRef.current) setBusy(false)
      }
    }
  }

  const submitForm = () => {
    if (!canAdmin || busy || form === null) return
    if (form.kind === 'cancel') {
      const built = buildLaneScheduleCancelBody(form.row, cancelReason)
      if (!built.ok) {
        setFormError(built.error)
        return
      }
      void runMutation(SCHEDULE_CANCEL_TOOL_PATH, built.value, `일정 ${form.row.scheduleId} 취소됨`, form.row.scheduleId)
      return
    }
    const built = form.kind === 'create'
      ? buildLaneScheduleCreateBody(installationId, draft)
      : buildLaneScheduleUpdateBody(form.row, installationId, draft)
    if (!built.ok) {
      setFormError(built.error)
      return
    }
    if (form.kind === 'create') {
      void runMutation(SCHEDULE_CREATE_TOOL_PATH, built.value, `${installationId} 새 일정 등록됨`)
    } else {
      void runMutation(SCHEDULE_UPDATE_TOOL_PATH, built.value, `일정 ${form.row.scheduleId} 수정됨`)
    }
  }

  const updateRecurrenceKind = (raw: string) => {
    const nextKind = RECURRENCE_KINDS.find((known) => known === raw)
    if (nextKind === undefined) return
    setFormError(null)
    setDraft((prev) => ({
      ...prev,
      recurrenceKind: nextKind,
      dueMode: prev.dueMode === 'auto' && nextKind !== 'daily' && nextKind !== 'cron' ? 'relative' : prev.dueMode,
    }))
  }

  const updateDueMode = (raw: string) => {
    const nextMode = DUE_MODES.find((known) => known === raw)
    if (nextMode === undefined) return
    setFormError(null)
    setDraft((prev) => ({ ...prev, dueMode: nextMode }))
  }

  const projection = loadState.kind === 'loaded' ? loadState.projection : null
  const availableRows = projection?.state === 'available' ? projection.rows : []
  const summaryCount = projection?.state === 'available' ? ` (${availableRows.length})` : ''
  const isCalendar = draft.recurrenceKind === 'daily' || draft.recurrenceKind === 'cron'

  return html`
    <details
      className="wka-card"
      data-testid="addon-schedules-card"
      open=${open}
      onToggle=${handleToggle}
    >
      <summary style=${{ cursor: 'pointer', fontWeight: 600, fontSize: 'var(--fs-13)' }}>
        일정${summaryCount} · <span className="mono" style=${{ fontWeight: 400, color: 'var(--fg-2)' }}>lane:${installationId}</span>
      </summary>
      ${open && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', marginTop: 'var(--sp-2)' }}>
          <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
              ${projection?.state === 'available' && projection.truncated
                ? `최근 ${availableRows.length} / 전체 ${projection.totalCount}건 표시 중`
                : '이 설치에 연결된 활성·최근 Lane action 일정'}
            </span>
            <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
              ${canAdmin && html`
                <button
                  type="button"
                  className="btn-ghost"
                  data-testid="addon-schedule-new-btn"
                  disabled=${busy}
                  onClick=${openCreate}
                >
                  새 일정 추가
                </button>
              `}
              <button
                type="button"
                className="btn-ghost"
                data-testid="addon-schedule-refresh-btn"
                disabled=${refreshing || busy}
                onClick=${() => void loadSchedules()}
              >
                ${refreshing ? '불러오는 중…' : '새로고침'}
              </button>
            </div>
          </div>

          ${canAdmin && form !== null && (form.kind === 'create' || form.kind === 'edit') && html`
            <div
              data-testid="addon-schedule-form"
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--line-1)' }}
            >
              <div className="wka-h">
                <span style=${{ fontSize: 'var(--fs-12)', fontWeight: 600 }}>
                  ${form.kind === 'create' ? '새 일정 추가' : `일정 수정 · ${form.row.scheduleId}`}
                </span>
                <button type="button" className="btn-ghost" disabled=${busy} onClick=${closeForm}>닫기</button>
              </div>
              ${form.kind === 'create' && html`
                <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: 'var(--fs-12)' }}>
                  <span>schedule_id (선택)</span>
                  <input
                    type="text"
                    className="mono"
                    aria-label="일정 id"
                    placeholder="비우면 서버가 생성"
                    value=${draft.scheduleId}
                    disabled=${busy}
                    onInput=${(e: SyntheticEvent) => {
                      const scheduleId = (e.currentTarget as HTMLInputElement).value
                      setFormError(null)
                      setDraft((prev) => ({ ...prev, scheduleId }))
                    }}
                    style=${INPUT_STYLE}
                  />
                </label>
              `}
              <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: 'var(--fs-12)' }}>
                <span>action (JSON 객체)</span>
                <textarea
                  rows=${4}
                  className="mono"
                  aria-label="일정 action JSON"
                  data-testid="addon-schedule-action-input"
                  value=${draft.actionText}
                  disabled=${busy}
                  onInput=${(e: SyntheticEvent) => {
                    const actionText = (e.currentTarget as HTMLTextAreaElement).value
                    setFormError(null)
                    setDraft((prev) => ({ ...prev, actionText }))
                  }}
                  style=${{ ...INPUT_STYLE, fontSize: 'var(--fs-11)', background: 'var(--bg-0)' }}
                />
              </label>
              ${form.kind === 'edit' && html`
                <label style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                  <input
                    type="checkbox"
                    aria-label="시각과 반복 규칙 수정"
                    checked=${draft.changeTiming}
                    disabled=${busy}
                    onChange=${(e: SyntheticEvent) => {
                      const changeTiming = (e.currentTarget as HTMLInputElement).checked
                      setFormError(null)
                      setDraft((prev) => ({ ...prev, changeTiming }))
                    }}
                  />
                  <span>시각·반복 규칙도 바꾸기 (끄면 기존 시각·반복·만료 유지)</span>
                </label>
              `}
              ${draft.changeTiming && html`
                <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(140px, 1fr))', gap: 'var(--sp-2)', fontSize: 'var(--fs-12)' }}>
                  <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                    <span>반복 종류</span>
                    <select
                      aria-label="반복 종류"
                      value=${draft.recurrenceKind}
                      disabled=${busy}
                      onChange=${(e: SyntheticEvent) => updateRecurrenceKind((e.currentTarget as HTMLSelectElement).value)}
                      style=${INPUT_STYLE}
                    >
                      <option value="one_shot">one_shot (한 번)</option>
                      <option value="interval">interval (간격)</option>
                      <option value="daily">daily (매일)</option>
                      <option value="cron">cron</option>
                    </select>
                  </label>
                  <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                    <span>첫 실행 시각</span>
                    <select
                      aria-label="첫 실행 시각 방식"
                      value=${draft.dueMode}
                      disabled=${busy}
                      onChange=${(e: SyntheticEvent) => updateDueMode((e.currentTarget as HTMLSelectElement).value)}
                      style=${INPUT_STYLE}
                    >
                      <option value="relative">due_in_sec (초 후)</option>
                      <option value="iso">due_at_iso (RFC 3339)</option>
                      ${isCalendar && html`<option value="auto">반복 규칙으로 자동 계산</option>`}
                    </select>
                  </label>
                  ${draft.dueMode === 'relative' && html`
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                      <span>due_in_sec</span>
                      <input
                        type="text"
                        className="mono"
                        aria-label="due_in_sec"
                        placeholder="60"
                        value=${draft.dueInSec}
                        disabled=${busy}
                        onInput=${(e: SyntheticEvent) => {
                          const dueInSec = (e.currentTarget as HTMLInputElement).value
                          setFormError(null)
                          setDraft((prev) => ({ ...prev, dueInSec }))
                        }}
                        style=${INPUT_STYLE}
                      />
                    </label>
                  `}
                  ${draft.dueMode === 'iso' && html`
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', gridColumn: 'span 2' }}>
                      <span>due_at_iso</span>
                      <input
                        type="text"
                        className="mono"
                        aria-label="due_at_iso"
                        placeholder="2026-12-08T09:00:00+09:00"
                        value=${draft.dueAtIso}
                        disabled=${busy}
                        onInput=${(e: SyntheticEvent) => {
                          const dueAtIso = (e.currentTarget as HTMLInputElement).value
                          setFormError(null)
                          setDraft((prev) => ({ ...prev, dueAtIso }))
                        }}
                        style=${INPUT_STYLE}
                      />
                    </label>
                  `}
                  ${draft.recurrenceKind === 'interval' && html`
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                      <span>반복 간격 (초)</span>
                      <input
                        type="text"
                        className="mono"
                        aria-label="반복 간격 (초)"
                        placeholder="3600"
                        value=${draft.intervalSec}
                        disabled=${busy}
                        onInput=${(e: SyntheticEvent) => {
                          const intervalSec = (e.currentTarget as HTMLInputElement).value
                          setFormError(null)
                          setDraft((prev) => ({ ...prev, intervalSec }))
                        }}
                        style=${INPUT_STYLE}
                      />
                    </label>
                  `}
                  ${draft.recurrenceKind === 'daily' && html`
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                      <span>시 (0~23)</span>
                      <input
                        type="text"
                        className="mono"
                        aria-label="매일 시"
                        value=${draft.dailyHour}
                        disabled=${busy}
                        onInput=${(e: SyntheticEvent) => {
                          const dailyHour = (e.currentTarget as HTMLInputElement).value
                          setFormError(null)
                          setDraft((prev) => ({ ...prev, dailyHour }))
                        }}
                        style=${INPUT_STYLE}
                      />
                    </label>
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                      <span>분 (0~59)</span>
                      <input
                        type="text"
                        className="mono"
                        aria-label="매일 분"
                        value=${draft.dailyMinute}
                        disabled=${busy}
                        onInput=${(e: SyntheticEvent) => {
                          const dailyMinute = (e.currentTarget as HTMLInputElement).value
                          setFormError(null)
                          setDraft((prev) => ({ ...prev, dailyMinute }))
                        }}
                        style=${INPUT_STYLE}
                      />
                    </label>
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                      <span>초 (0~59)</span>
                      <input
                        type="text"
                        className="mono"
                        aria-label="매일 초"
                        value=${draft.dailySecond}
                        disabled=${busy}
                        onInput=${(e: SyntheticEvent) => {
                          const dailySecond = (e.currentTarget as HTMLInputElement).value
                          setFormError(null)
                          setDraft((prev) => ({ ...prev, dailySecond }))
                        }}
                        style=${INPUT_STYLE}
                      />
                    </label>
                  `}
                  ${draft.recurrenceKind === 'cron' && html`
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', gridColumn: 'span 2' }}>
                      <span>Cron (5-field)</span>
                      <input
                        type="text"
                        className="mono"
                        aria-label="Cron 식"
                        placeholder="0 9 * * 1-5"
                        value=${draft.cronExpr}
                        disabled=${busy}
                        onInput=${(e: SyntheticEvent) => {
                          const cronExpr = (e.currentTarget as HTMLInputElement).value
                          setFormError(null)
                          setDraft((prev) => ({ ...prev, cronExpr }))
                        }}
                        style=${INPUT_STYLE}
                      />
                    </label>
                  `}
                  ${isCalendar && html`
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                      <span>시간대 (고정 오프셋)</span>
                      <input
                        type="text"
                        className="mono"
                        aria-label="반복 시간대"
                        placeholder="Asia/Seoul 또는 +09:00"
                        value=${draft.timezone}
                        disabled=${busy}
                        onInput=${(e: SyntheticEvent) => {
                          const timezone = (e.currentTarget as HTMLInputElement).value
                          setFormError(null)
                          setDraft((prev) => ({ ...prev, timezone }))
                        }}
                        style=${INPUT_STYLE}
                      />
                    </label>
                  `}
                </div>
              `}
              ${formError !== null && html`
                <div role="alert" className="ap-error" data-testid="addon-schedule-form-error" style=${{ overflowWrap: 'anywhere' }}>
                  ${formError}
                </div>
              `}
              <div style=${{ display: 'flex', justifyContent: 'flex-end', gap: 'var(--sp-1)' }}>
                <button type="button" className="btn-ghost" disabled=${busy} onClick=${closeForm}>취소</button>
                <button
                  type="button"
                  className="btn-primary"
                  data-testid="addon-schedule-submit-btn"
                  disabled=${busy}
                  onClick=${submitForm}
                >
                  ${busy ? '저장 중…' : form.kind === 'create' ? '일정 등록' : '변경 저장'}
                </button>
              </div>
            </div>
          `}

          ${canAdmin && form !== null && form.kind === 'cancel' && html`
            <div
              data-testid="addon-schedule-cancel-form"
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--err-fg)' }}
            >
              <div style=${{ fontSize: 'var(--fs-12)', fontWeight: 600 }}>
                일정 취소 · <span className="mono">${form.row.scheduleId}</span>
              </div>
              <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: 'var(--fs-12)' }}>
                <span>취소 이유 (필수)</span>
                <input
                  type="text"
                  aria-label="취소 이유"
                  data-testid="addon-schedule-cancel-reason"
                  placeholder="예: 운영자 수동 중단"
                  value=${cancelReason}
                  disabled=${busy}
                  onInput=${(e: SyntheticEvent) => {
                    setFormError(null)
                    setCancelReason((e.currentTarget as HTMLInputElement).value)
                  }}
                  style=${INPUT_STYLE}
                />
              </label>
              ${formError !== null && html`
                <div role="alert" className="ap-error" data-testid="addon-schedule-form-error" style=${{ overflowWrap: 'anywhere' }}>
                  ${formError}
                </div>
              `}
              <div style=${{ display: 'flex', justifyContent: 'flex-end', gap: 'var(--sp-1)' }}>
                <button type="button" className="btn-ghost" disabled=${busy} onClick=${closeForm}>닫기</button>
                <button
                  type="button"
                  className="btn-primary"
                  data-testid="addon-schedule-cancel-confirm-btn"
                  style=${{ background: 'var(--err-fg)' }}
                  disabled=${busy}
                  onClick=${submitForm}
                >
                  ${busy ? '취소 중…' : '일정 취소 확인'}
                </button>
              </div>
            </div>
          `}

          ${loadState.kind === 'loading' && html`
            <div className="dtable-absent" data-testid="addon-schedules-loading">일정 불러오는 중…</div>
          `}
          ${loadState.kind === 'failed' && html`
            <div role="alert" className="ap-error" data-testid="addon-schedules-error">
              일정 조회 실패: ${loadState.message}
            </div>
          `}
          ${projection?.state === 'unavailable' && html`
            <div role="status" className="dtable-absent" data-testid="addon-schedules-unavailable">
              ${projection.reason}
            </div>
          `}
          ${projection?.state === 'available' && availableRows.length === 0 && html`
            <div className="dtable-absent" data-testid="addon-schedules-empty">이 모듈에 등록된 일정이 없어요.</div>
          `}
          ${projection?.state === 'available' && availableRows.length > 0 && html`
            <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              ${availableRows.map((row) => {
                const [statusLabel, statusTone] = scheduleStatus(row.status)
                const due = row.nextDueAt ?? row.dueAt
                const lastRun = row.lastWake === null ? null : runStatus(row.lastWake, row.queueStatus)
                const actionSummary = formatActionSummary(row)
                const editable = canEditLaneSchedule(row)
                const cancellable = isActiveScheduleStatus(row.status)
                const running = row.status === 'running'
                return html`
                  <div
                    key=${scheduleKey(row)}
                    data-testid="addon-schedule-row"
                    data-schedule-id=${row.scheduleId}
                    style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-12)' }}
                  >
                    <div style=${{ display: 'flex', flexDirection: 'column', gap: '2px', minWidth: 0 }}>
                      <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)', alignItems: 'center' }}>
                        <span
                          data-testid="addon-schedule-status"
                          style=${{ fontSize: 'var(--fs-11)', fontWeight: 600, color: TONE_COLOR[statusTone] }}
                        >
                          ${statusLabel}
                        </span>
                        <span className="mono" style=${{ fontSize: 'var(--fs-11)' }}>${row.scheduleId}</span>
                        <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
                          · ${row.recurrence ?? formatRepeat(row.repeat)}
                        </span>
                      </div>
                      <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)', display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
                        ${due !== null && html`<span className="mono">다음 실행: ${scheduleTime(due)}</span>`}
                        ${lastRun !== null && html`
                          <span style=${{ color: TONE_COLOR[lastRun[1]] }}>최근 회차: ${lastRun[0]}</span>
                        `}
                      </div>
                      ${row.lastWake?.error && html`
                        <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--err-fg)', overflowWrap: 'anywhere' }}>
                          ${row.lastWake.error}
                        </div>
                      `}
                      ${row.cancellation?.reason && html`
                        <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)', overflowWrap: 'anywhere' }}>
                          취소 사유: ${row.cancellation.reason}
                        </div>
                      `}
                      ${actionSummary !== null && html`
                        <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', overflowWrap: 'anywhere' }}>
                          ${actionSummary}
                        </div>
                      `}
                    </div>
                    ${canAdmin && (editable || cancellable) && html`
                      <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexShrink: 0 }}>
                        ${editable && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            data-testid="addon-schedule-edit-btn"
                            aria-label=${`${row.scheduleId} 수정`}
                            disabled=${busy}
                            style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', whiteSpace: 'nowrap' }}
                            onClick=${() => openEdit(row)}
                          >
                            수정
                          </button>
                        `}
                        ${cancellable && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            data-testid="addon-schedule-cancel-btn"
                            aria-label=${`${row.scheduleId} 취소`}
                            disabled=${busy || running}
                            title=${running ? '전달 시도 중인 일정은 취소할 수 없어요.' : undefined}
                            style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', color: 'var(--err-fg)', whiteSpace: 'nowrap' }}
                            onClick=${() => openCancel(row)}
                          >
                            취소
                          </button>
                        `}
                      </div>
                    `}
                  </div>
                `
              })}
            </div>
          `}
        </div>
      `}
    </details>
  `
}
