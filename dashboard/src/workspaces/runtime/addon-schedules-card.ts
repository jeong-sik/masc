/**
 * Lanes → Add-ons: Layer 3 per-module `예약` card (`lane:<installationId>`).
 *
 * Read the schedules on open. A study installation opens this card at first
 * to show whether it will actually ask on a schedule.
 * Admin sessions (`canAdmin`) may create (`masc_schedule_lane_act_create`), update active `lane`
 * schedules (`masc_schedule_lane_act_update`), and cancel non-terminal schedules (`masc_schedule_cancel`).
 */

import { html } from '../../lib/html'
import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { apiMutate, currentSessionEpoch, isEpochCurrent, resourceCache } from '../../core'
import { err, ok, type Result } from '../../lib/result'
import { pushShellToast } from '../../shell/shell-state'
import { scheduleCancelFailure } from '../work/schedule-cancel-failure'
import {
  holdLabel,
  isActiveScheduleStatus,
  laneSchedulePagePath,
  runStatus,
  scheduleKey,
  scheduleRepeatLabel,
  scheduleStatus,
  scheduleTime,
  type ScheduleLabel,
  type ScheduleProjection,
  type ScheduleRow,
} from '../work/schedule-observation'
import { loadSchedulePage, schedulePageKey, SCHEDULE_READS } from '../work/schedule-read'
import { useFollowedReads } from '../../core/followed-reads'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import type { StudyInstallation } from './study-control'
import { sessionEpoch } from '../../core/auth'
import { newWhenEdit, storedWhenEdit, whenEditArguments, type WhenEdit } from '../work/schedule-when'
import { ScheduleWhenEditor } from '../work/schedule-when-editor'
import { describePlan, storedPlan, studyAction, StudyPlanFields, studyTime, type StudyPlan } from './study-plan'
import { isRecord } from '../../lib/type-guards'

export const SCHEDULE_CREATE_TOOL_PATH = '/api/v1/tools/masc_schedule_lane_act_create'
export const SCHEDULE_UPDATE_TOOL_PATH = '/api/v1/tools/masc_schedule_lane_act_update'
export const SCHEDULE_CANCEL_TOOL_PATH = '/api/v1/tools/masc_schedule_cancel'

/** Parse and verify a Lane `action` JSON string is a JSON object (`{ ... }`). */
export function parseLaneActionJson(raw: string): Result<Record<string, unknown>, string> {
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch {
    return err('action JSON 형식을 확인하세요.')
  }
  return isRecord(parsed) ? ok(parsed) : err('action은 JSON 객체({ ... })여야 합니다.')
}

export function buildLaneScheduleCreateBody(
  installationId: string,
  scheduleIdText: string,
  actionText: string,
  time: WhenEdit,
  now: number,
): Result<Record<string, unknown>, string> {
  const action = parseLaneActionJson(actionText)
  if (!action.ok) return action
  const timing = whenEditArguments(time, now)
  if (!timing.ok) return timing
  const scheduleId = scheduleIdText.trim()
  return ok({
    installation_id: installationId,
    action: action.value,
    ...timing.value,
    ...(scheduleId === '' ? {} : { schedule_id: scheduleId }),
  })
}

export function buildLaneScheduleUpdateBody(
  row: Pick<ScheduleRow, 'scheduleId' | 'scheduleInstanceId'>,
  installationId: string,
  actionText: string,
  time: WhenEdit | null,
  now: number,
): Result<Record<string, unknown>, string> {
  const action = parseLaneActionJson(actionText)
  if (!action.ok) return action
  const timing = time === null ? ok({}) : whenEditArguments(time, now)
  if (!timing.ok) return timing
  return ok({
    schedule_id: row.scheduleId,
    ...(row.scheduleInstanceId === null ? {} : { expected_schedule_instance_id: row.scheduleInstanceId }),
    installation_id: installationId,
    action: action.value,
    ...timing.value,
  })
}

export function buildLaneScheduleCancelBody(
  row: Pick<ScheduleRow, 'scheduleId' | 'scheduleInstanceId'>,
  reason: string,
): Result<Record<string, unknown>, string> {
  const trimmed = reason.trim()
  if (trimmed === '') return err('취소 이유를 입력하세요.')
  return ok({
    schedule_id: row.scheduleId,
    ...(row.scheduleInstanceId === null ? {} : { expected_schedule_instance_id: row.scheduleInstanceId }),
    reason: trimmed,
  })
}

function canEditLaneSchedule(row: ScheduleRow): boolean {
  return row.definition?.kind === 'lane' && (row.status === 'scheduled' || row.status === 'due')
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

type ActiveForm =
  | { readonly kind: 'create'; readonly time: WhenEdit; readonly copiedFrom?: string }
  | { readonly kind: 'edit'; readonly row: ScheduleRow; readonly time: WhenEdit | null }
  | { readonly kind: 'cancel'; readonly row: ScheduleRow }

export interface AddonSchedulesCardProps {
  readonly installationId: string
  readonly canAdmin: boolean
  readonly onChanged?: () => void
  readonly studySchedule?: Extract<StudyInstallation, { kind: 'study' }>['schedule'] & { readonly plan: StudyPlan }
}

const INPUT_STYLE = {
  padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-border)',
  borderRadius: 'var(--radius-sm)',
} as const

export function AddonSchedulesCard({ installationId, canAdmin, studySchedule, onChanged }: AddonSchedulesCardProps) {
  const study = studySchedule !== undefined
  // The creator of an imported schedule can differ from the requester.
  // Offer a new operator request here and link to the original for inspection.
  const checkOwner = (row: ScheduleRow) => studySchedule?.operatorOnly === true
    && row.requestedByKind !== 'human_operator'
  const [open, setOpen] = useState(study)
  const [plan, setPlan] = useState<StudyPlan | null>(null)
  const url = laneSchedulePagePath(installationId)
  const read = resourceCache.observeKeepingLastValue<ScheduleProjection>(schedulePageKey(url)).value
  const projection = read.kind === 'value' ? read.data : null
  const refreshing = read.kind === 'loading' || (read.kind === 'value' && read.stale && !read.refreshError)
  const failure = read.kind === 'failed' ? read.error.message : read.kind === 'value' ? read.refreshError?.message
    : read.kind === 'loading' ? null : read.reason ?? '예약을 확인하지 못했습니다.'
  const [form, setForm] = useState<ActiveForm | null>(null)
  const [scheduleId, setScheduleId] = useState('')
  const [actionText, setActionText] = useState('')
  const [cancelReason, setCancelReason] = useState('')
  const [formError, setFormError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const mountedRef = useRef(true)
  const mutationInFlightRef = useRef(false)
  const mutationReqIdRef = useRef(0)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const follow = study || open
  const epoch = sessionEpoch.value
  useEffect(() => {
    if (follow) void loadSchedulePage(url, 'mount')
  }, [url, epoch, follow])
  useFollowedReads(SCHEDULE_READS, () => {
    if (follow) void loadSchedulePage(url, 'sse')
  })
  const handleToggle = (event: SyntheticEvent<HTMLDetailsElement>) => setOpen(event.currentTarget.open)

  // While a study draft is open, choosing a different schedule must not
  // discard its questions or time. Refreshing the ledger remains available.
  const canOpen = canAdmin && !busy && (!study || form === null)
  const proposal = studySchedule && studyAction(studySchedule.plan)
  const canCreate = canOpen && (!proposal || proposal.ok)
  const openCreate = () => {
    if (!canCreate) return
    setFormError(null)
    setScheduleId('')
    setActionText('{}')
    // Keep a snapshot. Later edits to the instant round cannot alter this request.
    setPlan(studySchedule?.plan ?? null)
    setForm({ kind: 'create', time: study ? studyTime(Date.now(), studySchedule.zone) : newWhenEdit(Date.now()) })
  }

  const openEdit = (row: ScheduleRow) => {
    if (!canOpen || checkOwner(row)) return
    setFormError(null)
    const action = row.definition?.kind === 'lane' ? row.definition.action : {}
    setPlan(study ? storedPlan(action) : null)
    setActionText(JSON.stringify(action, null, 2))
    setForm({ kind: 'edit', row, time: storedWhenEdit(row, Date.now()) })
  }

  const copyStudy = (row: ScheduleRow, saved: StudyPlan, time: WhenEdit) => {
    if (!canOpen) return
    setFormError(null)
    setScheduleId('')
    setPlan(saved)
    // Editing keeps the creator. A replacement has its own ID and must
    // explicitly send the timing even when the operator leaves it alone.
    setForm({ kind: 'create', copiedFrom: row.scheduleId, time: { ...time, stored: null, due: null } })
  }

  const openCancel = (row: ScheduleRow) => {
    if (!canOpen) return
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
      if (!isRecord(res.value) || res.value.ok !== true) {
        const detail = isRecord(res.value) && typeof res.value.message === 'string' && res.value.message.trim() !== ''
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
      onChanged?.()
      void loadSchedulePage(url, 'manual')
    } finally {
      if (mutationReqIdRef.current === reqId) {
        mutationInFlightRef.current = false
        if (mountedRef.current) setBusy(false)
      }
    }
  }

  const availableRows = projection?.state === 'available' ? projection.rows : []
  const existing = form?.kind === 'edit' || form?.kind === 'cancel' ? form.row : null
  const changed = existing !== null && read.kind === 'value' && projection?.state === 'available'
    && !availableRows.some(row => row.scheduleId === existing.scheduleId
      && row.scheduleInstanceId === existing.scheduleInstanceId && row.editedAt === existing.editedAt
      && (form?.kind === 'edit' ? canEditLaneSchedule(row) && !checkOwner(row) : row.status === 'scheduled' || row.status === 'due'))
  const unavailable = existing !== null && (read.kind !== 'value' || read.stale || projection?.state !== 'available' || changed)

  const submitForm = () => {
    if (!canAdmin || busy || unavailable || form === null) return
    if (form.kind === 'cancel') {
      const built = buildLaneScheduleCancelBody(form.row, cancelReason)
      if (!built.ok) {
        setFormError(built.error)
        return
      }
      void runMutation(SCHEDULE_CANCEL_TOOL_PATH, built.value, `예약 ${form.row.scheduleId} 취소됨`, form.row.scheduleId)
      return
    }
    if (form.kind === 'create' && form.copiedFrom === scheduleId.trim()) {
      setFormError('복사한 예약과 다른 ID를 쓰거나 비워 주세요.')
      return
    }
    const compose = plan && studyAction(plan)
    if (compose && !compose.ok) {
      setFormError(compose.error)
      return
    }
    const action = compose ? JSON.stringify(compose.value) : actionText
    const built = form.kind === 'create'
      ? buildLaneScheduleCreateBody(installationId, scheduleId, action, form.time, Date.now())
      : buildLaneScheduleUpdateBody(form.row, installationId, action, form.time, Date.now())
    if (!built.ok) {
      setFormError(built.error)
      return
    }
    if (form.kind === 'create') {
      void runMutation(SCHEDULE_CREATE_TOOL_PATH, built.value, `${installationId} 새 예약 등록됨`)
    } else {
      void runMutation(SCHEDULE_UPDATE_TOOL_PATH, built.value, `예약 ${form.row.scheduleId} 수정됨`)
    }
  }

  const reading = study ? availableRows.filter((row) => isActiveScheduleStatus(row.status)
    && row.definition?.kind === 'lane' && storedPlan(row.definition.action)) : []
  const planned = reading.filter(row => !checkOwner(row))
  const attention = planned.length !== reading.length
  const scheduleHint = () => {
    if (projection?.state === 'available' && projection.truncated) {
      return `최근 ${availableRows.length} / 전체 ${projection.totalCount}건 표시 중`
    }
    if (!study) return '이 설치에 연결된 활성·최근 Lane action 예약'
    return form ? '다른 예약을 열려면 먼저 저장하거나 닫으세요.' : null
  }
  const hint = scheduleHint()
  const proposing = study && canAdmin && !form
  const summaryCount = !study && projection?.state === 'available' ? ` (${availableRows.length})` : ''
  const studySummary = () => {
    if (failure || projection?.state === 'unavailable') return '예약 조회 실패'
    if (refreshing) return '예약 확인 중…'
    if (planned.length) return `예약 ${planned.length}개${attention ? ' · 실행 계정 확인' : ''}`
    if (attention) return '실행 계정 확인'
    return projection?.state === 'available' && projection.truncated ? '전체 예약 확인' : '출제 시간 설정'
  }

  const scheduleIdField = form?.kind === 'create' && html`
    <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: 'var(--fs-12)' }}>
      <span>schedule_id (선택)</span>
      <input
        type="text"
        className="mono"
        aria-label="예약 id"
        placeholder="비우면 서버가 생성"
        value=${scheduleId}
        disabled=${busy}
        onInput=${(e: SyntheticEvent<HTMLInputElement>) => {
          setFormError(null)
          setScheduleId(e.currentTarget.value)
        }}
        style=${INPUT_STYLE}
      />
    </label>
  `

  return html`
    <details
      className=${study ? 'wka-card study-timetable' : 'wka-card'}
      data-testid="addon-schedules-card"
      open=${open}
      onToggle=${handleToggle}
    >
      <summary style=${{ cursor: 'pointer', fontWeight: 600, fontSize: 'var(--fs-13)' }}>
        ${study ? '정기 출제' : '실행 예약'}${summaryCount}
        <span style=${{ fontWeight: 400, marginInlineStart: 'var(--sp-2)', color: 'var(--fg-2)' }}>
          ${study
            ? studySummary()
            : open ? `lane:${installationId}` : '정해진 시간에 할 작업 보기'}
        </span>
      </summary>
      ${open && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', marginTop: 'var(--sp-2)' }}>
          <div role=${proposing ? 'group' : undefined} aria-label=${proposing ? '새 예약' : undefined}
            style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <div>
              ${proposing && studySchedule && proposal && html`
                <div className="study-proposal">
                  <b>새 예약</b>
                  <span>${proposal.ok ? describePlan(studySchedule.plan) : proposal.error}</span>
                </div>
              `}
              ${hint && html`<span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${hint}</span>`}
            </div>
            <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
              ${canAdmin && html`
                <button
                  type="button"
                  className="btn-ghost"
                  data-testid="addon-schedule-new-btn"
                  disabled=${!canCreate}
                  onClick=${openCreate}
                >
                  ${study ? '출제 예약하기' : '새 예약 추가'}
                </button>
              `}
              <button
                type="button"
                className="btn-ghost"
                data-testid="addon-schedule-refresh-btn"
                disabled=${refreshing || busy}
                onClick=${() => void loadSchedulePage(url, 'manual')}
              >
                ${refreshing ? '불러오는 중…' : '새로고침'}
              </button>
            </div>
          </div>

          ${changed && html`<p role="alert">예약이 바뀌었습니다. 편집을 닫고 목록에서 현재 예약을 다시 선택하세요.</p>`}
          ${canAdmin && form !== null && (form.kind === 'create' || form.kind === 'edit') && html`
            <form
              key=${form.kind === 'edit' ? form.row.scheduleId : 'new'}
              data-testid="addon-schedule-form"
              onSubmit=${(event: SyntheticEvent) => {
                event.preventDefault()
                submitForm()
              }}
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--line-1)' }}
            >
              <div className="wka-h">
                <span style=${{ fontSize: 'var(--fs-12)', fontWeight: 600 }}>
                  ${form.kind === 'create' ? '새 예약 추가' : `예약 수정 · ${form.row.scheduleId}`}
                </span>
                <button type="button" className="btn-ghost" disabled=${busy} onClick=${closeForm}>닫기</button>
              </div>
              ${form.kind === 'create' && form.copiedFrom && html`
                <p>${form.copiedFrom}의 설정을 가져왔습니다. 시간과 문제 수를 확인하세요.
                  새 예약을 등록해도 원래 예약은 남습니다. 실행할 예약만 남기고 나머지는 취소하세요.</p>
              `}
              ${plan && html`
                <${StudyPlanFields} plan=${plan} disabled=${busy} scheduled
                  onChange=${(next: StudyPlan) => { setPlan(next); setFormError(null) }} />
                <details className="study-advanced">
                  <summary>고급 설정${form.kind === 'create' && scheduleId.trim() && ` · ${scheduleId.trim()}`}</summary>
                  ${scheduleIdField}
                  <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => {
                    const built = studyAction(plan)
                    if (!built.ok) { setFormError(built.error); return }
                    setActionText(JSON.stringify(built.value, null, 2))
                    setPlan(null)
                  }}>다른 작업을 JSON으로 예약</button>
                </details>
              `}
              ${!plan && scheduleIdField}
              ${!plan && html`<label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: 'var(--fs-12)' }}>
                <span>action (JSON 객체)</span>
                <textarea
                  rows=${4}
                  className="mono"
                  aria-label="예약 action JSON"
                  data-testid="addon-schedule-action-input"
                  value=${actionText}
                  disabled=${busy}
                  onInput=${(e: SyntheticEvent) => {
                    setFormError(null)
                    setActionText((e.currentTarget as HTMLTextAreaElement).value)
                  }}
                  style=${{ ...INPUT_STYLE, fontSize: 'var(--fs-11)', background: 'var(--bg-0)' }}
                />
              </label>`}
              ${form.time === null
                ? html`<p>저장된 반복 규칙을 읽지 못했습니다. 실행 시각은 그대로 둡니다.</p>`
                : html`
                  <${ScheduleWhenEditor} edit=${form.time} disabled=${busy}
                    onChange=${(time: WhenEdit) => {
                      setFormError(null)
                      setForm({ ...form, time })
                    }} />
                `}
              ${formError !== null && html`
                <div role="alert" className="ap-error" data-testid="addon-schedule-form-error" style=${{ overflowWrap: 'anywhere' }}>
                  ${formError}
                </div>
              `}
              <div style=${{ display: 'flex', justifyContent: 'flex-end', gap: 'var(--sp-1)' }}>
                <button type="button" className="btn-ghost" disabled=${busy} onClick=${closeForm}>취소</button>
                <button
                  type="submit"
                  className="btn-primary"
                  data-testid="addon-schedule-submit-btn"
                  disabled=${busy || unavailable}
                >
                  ${busy ? '저장 중…' : form.kind === 'create' ? '예약 등록' : '변경 저장'}
                </button>
              </div>
            </form>
          `}

          ${canAdmin && form !== null && form.kind === 'cancel' && html`
            <div
              data-testid="addon-schedule-cancel-form"
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--err-fg)' }}
            >
              <div style=${{ fontSize: 'var(--fs-12)', fontWeight: 600 }}>
                예약 취소 · <span className="mono">${form.row.scheduleId}</span>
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
                  disabled=${busy || unavailable}
                  onClick=${submitForm}
                >
                  ${busy ? '취소 중…' : '예약 취소 확인'}
                </button>
              </div>
            </div>
          `}

          ${read.kind === 'loading' && html`
            <div className="dtable-absent" data-testid="addon-schedules-loading">예약 불러오는 중…</div>
          `}
          ${failure && html`
            <div role="alert" className="ap-error" data-testid="addon-schedules-error">
              예약 조회 실패 · ${failure}
            </div>
          `}
          ${projection?.state === 'unavailable' && html`
            <div role="status" className="dtable-absent" data-testid="addon-schedules-unavailable">
              ${projection.reason}
            </div>
          `}
          ${projection?.state === 'available' && availableRows.length === 0 && (!study || !form) && html`
            <div className="dtable-absent" data-testid="addon-schedules-empty">${study ? '아직 출제 예약이 없습니다. 예약을 저장해야 정해진 시간에 문제가 옵니다.' : '이 모듈에 등록된 예약이 없습니다.'}</div>
          `}
          ${projection?.state === 'available' && availableRows.length > 0 && html`
            <div role=${study ? 'group' : undefined} aria-label=${study ? '저장된 예약' : undefined}
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              ${availableRows.map((row) => {
                const [statusLabel, statusTone] = scheduleStatus(row.status)
                const due = row.nextDueAt ?? row.dueAt
                const lastRun = row.lastWake === null ? null : runStatus(row.lastWake, row.queueStatus)
                const saved = study && row.definition?.kind === 'lane' ? storedPlan(row.definition.action) : null
                const actionSummary = saved ? describePlan(saved) : formatActionSummary(row)
                const repeat = scheduleRepeatLabel(row)
                const editable = canEditLaneSchedule(row) && !checkOwner(row)
                const cancellable = isActiveScheduleStatus(row.status)
                const running = row.status === 'running'
                const inspect = checkOwner(row) && (cancellable || row.status === 'failed')
                const copyTime = inspect && saved && canAdmin ? storedWhenEdit(row, Date.now()) : null
                return html`
                  <div
                    key=${scheduleKey(row)}
                    className=${saved ? 'study-entry' : undefined}
                    data-testid="addon-schedule-row"
                    data-schedule-id=${row.scheduleId}
                    style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-12)' }}
                  >
                    <div style=${{ display: 'flex', flexDirection: 'column', gap: '2px', minWidth: 0 }}>
                      ${saved && html`<strong className="study-scheduled-plan">${actionSummary}</strong>`}
                      <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)', alignItems: 'center' }}>
                        <span
                          data-testid="addon-schedule-status"
                          style=${{ fontSize: 'var(--fs-11)', fontWeight: 600, color: TONE_COLOR[statusTone] }}
                        >
                          ${statusLabel}
                        </span>
                        <span className="mono" style=${{ fontSize: 'var(--fs-11)' }}>${row.scheduleId}</span>
                        ${repeat && html`<span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>· ${repeat}</span>`}
                      </div>
                      <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)', display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
                        ${due !== null && html`<span className="mono">다음 실행: ${scheduleTime(due)}</span>`}
                        ${row.hold && html`<span>${holdLabel(row.hold.kind)}</span>`}
                        ${lastRun !== null && html`
                          <span style=${{ color: TONE_COLOR[lastRun[1]] }}>최근 회차: ${lastRun[0]}</span>
                        `}
                      </div>
                      ${inspect && html`
                        <div>
                          요청자 ${row.requestedBy ?? '미확인'} · 이 설치는 운영자가 만든 예약만 실행합니다.
                          설정을 수정해도 실행 계정은 바뀌지 않습니다.
                          ${row.scheduleInstanceId && html`<a className="btn-ghost"
                            href=${`#${scheduleHistoryRoute(null, row)}`}>기존 예약 확인</a>`}
                          ${copyTime && saved && html`
                            <button type="button" className="btn-ghost" disabled=${!canOpen}
                              aria-label=${`${row.scheduleId} 설정으로 새 예약`}
                              onClick=${() => copyStudy(row, saved, copyTime)}>내 권한으로 새 예약</button>
                          `}
                        </div>
                      `}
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
                      ${!saved && actionSummary !== null && html`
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
                            disabled=${!canOpen}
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
                            disabled=${!canOpen || running}
                            title=${running ? '전달 시도 중인 예약은 취소할 수 없습니다.' : undefined}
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
