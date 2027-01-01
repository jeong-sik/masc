/**
 * Lanes → Add-ons: Layer 3 per-module `예약` card (`lane:<installationId>`).
 *
 * Read the schedules on open. Study and palette installations open the
 * card at first to show whether they already run on a schedule.
 * Admin sessions (`canAdmin`) may create (`masc_schedule_lane_act_create`), update active `lane`
 * schedules (`masc_schedule_lane_act_update`), and cancel non-terminal schedules (`masc_schedule_cancel`).
 */

import { html } from '../../lib/html'
import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { currentSessionEpoch, isEpochCurrent, resourceCache } from '../../core'
import { accessLost } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { randomUuid } from '../../lib/uuid'
import { parseUniqueJson } from '../../lib/json-unique'
import { submitSchedule, scheduleWriteNotice, scheduleWriteTone } from '../work/schedule-write'
import { lookupScheduleCreation, pendingScheduleCreation, unknownRegistration } from '../work/schedule-lookup'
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
  type ScheduleLabel,
  type ScheduleProjection,
  type ScheduleRow,
} from '../work/schedule-observation'
import { ScheduleTime, scheduleDueLabel } from '../work/schedule-view'
import { loadSchedulePage, schedulePageKey, SCHEDULE_READS } from '../work/schedule-read'
import { useFollowedReads } from '../../core/followed-reads'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import type { StudyInstallation } from './study-control'
import { authSession, canManageWorkspaceContent, sessionEpoch } from '../../core/auth'
import { newWhenEdit, storedWhenEdit, whenEditArguments, type WhenEdit } from '../work/schedule-when'
import { hereZone } from '../work/schedule-zone'
import { ScheduleWhenEditor } from '../work/schedule-when-editor'
import { describePlan, storedPlan, studyAction, StudyPlanFields, studyTime, type StudyPlan } from './study-plan'
import { matchesPaletteSchedule, paletteAction, PaletteBriefField, readPaletteAction } from './theme-studio'
import { isRecord } from '../../lib/type-guards'

export const SCHEDULE_CREATE_TOOL_PATH = '/api/v1/tools/masc_schedule_lane_act_create'
export const SCHEDULE_UPDATE_TOOL_PATH = '/api/v1/tools/masc_schedule_lane_act_update'
export const SCHEDULE_CANCEL_TOOL_PATH = '/api/v1/tools/masc_schedule_cancel'

/** Parse and verify a Lane `action` JSON string is a JSON object (`{ ... }`). */
export function parseLaneActionJson(raw: string): Result<Record<string, unknown>, string> {
  let parsed: unknown
  try {
    parsed = parseUniqueJson(raw)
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
  if (!scheduleId) return err('예약 번호를 확인하세요.')
  return ok({
    installation_id: installationId,
    action: action.value,
    ...timing.value,
    schedule_id: scheduleId,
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
  if (!row.scheduleId.trim() || !row.scheduleInstanceId?.trim()) return err('수정할 예약 번호와 버전을 다시 확인하세요.')
  const timing = time === null ? ok({}) : whenEditArguments(time, now)
  if (!timing.ok) return timing
  return ok({
    schedule_id: row.scheduleId,
    expected_schedule_instance_id: row.scheduleInstanceId,
    installation_id: installationId,
    action: action.value,
    ...timing.value,
  })
}

export function buildLaneScheduleCancelBody(
  row: Pick<ScheduleRow, 'scheduleId' | 'scheduleInstanceId'>,
  reason: string,
): Result<Record<string, unknown>, string> {
  if (!row.scheduleId.trim() || !row.scheduleInstanceId?.trim()) return err('취소할 예약 번호와 버전을 다시 확인하세요.')
  const trimmed = reason.trim()
  if (trimmed === '') return err('취소 이유를 입력하세요.')
  return ok({
    schedule_id: row.scheduleId,
    expected_schedule_instance_id: row.scheduleInstanceId,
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

type ActionDraft =
  | { readonly kind: 'json'; readonly text: string }
  | { readonly kind: 'study'; readonly plan: StudyPlan }
  | { readonly kind: 'palette'; readonly brief: string }

type ActiveForm =
  | { readonly kind: 'create'; readonly generatedId: string; readonly time: WhenEdit; readonly copiedFrom?: string; readonly draft: ActionDraft }
  | { readonly kind: 'edit'; readonly row: ScheduleRow; readonly time: WhenEdit | null; readonly draft: ActionDraft }
  | { readonly kind: 'cancel'; readonly row: ScheduleRow }

type StudySchedule = Extract<StudyInstallation, { kind: 'study' }>['schedule'] & { readonly plan: StudyPlan }

export type AddonSchedulesCardProps = {
  readonly installationId: string
  readonly canAdmin: boolean
  readonly onChanged?: () => void
} & (
  | { readonly studySchedule?: StudySchedule; readonly paletteSchedule?: never }
  | { readonly paletteSchedule: { readonly operator: string; readonly canCompose: boolean }; readonly studySchedule?: never }
)

const INPUT_STYLE = {
  padding: 'var(--sp-1) var(--sp-2)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-edge-border)',
  borderRadius: 'var(--radius-sm)',
} as const

export function AddonSchedulesCard({ installationId, canAdmin, studySchedule, paletteSchedule, onChanged }: AddonSchedulesCardProps) {
  const study = studySchedule !== undefined
  const palette = paletteSchedule !== undefined
  const canCompose = !palette || paletteSchedule.canCompose
  const guided = study || palette
  // The creator of an imported schedule can differ from the requester.
  // Offer a new operator request here and link to the original for inspection.
  const checkOwner = (row: ScheduleRow) => studySchedule?.operatorOnly === true
    && row.requestedByKind !== 'human_operator'
  const [open, setOpen] = useState(guided)
  const url = laneSchedulePagePath(installationId)
  const read = resourceCache.observeKeepingLastValue<ScheduleProjection>(schedulePageKey(url)).value
  const projection = read.kind === 'value' ? read.data : null
  const refreshing = read.kind === 'loading' || (read.kind === 'value' && read.stale && !read.refreshError)
  const failure = read.kind === 'failed' ? read.error.message : read.kind === 'value' ? read.refreshError?.message
    : read.kind === 'loading' ? null : read.reason ?? '예약을 확인하지 못했습니다.'
  const [form, setForm] = useState<ActiveForm | null>(null)
  const [scheduleId, setScheduleId] = useState('')
  const [cancelReason, setCancelReason] = useState('')
  const [formError, setFormError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const mountedRef = useRef(true)
  const sent = useRef<{ form: ActiveForm; body: Record<string, unknown> } | null>(null)
  const checking = sent.current?.form === form && pendingScheduleCreation(sent.current.body.schedule_id)
  const draftLocked = busy || checking
  const mutationInFlightRef = useRef(false)
  const mutationReqIdRef = useRef(0)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const follow = guided || open
  const epoch = sessionEpoch.value
  useEffect(() => {
    if (follow) void loadSchedulePage(url, 'mount')
  }, [url, epoch, follow])
  useFollowedReads(SCHEDULE_READS, () => {
    if (follow) void loadSchedulePage(url, 'sse')
  })
  const handleToggle = (event: SyntheticEvent<HTMLDetailsElement>) => setOpen(event.currentTarget.open)

  // Opening a different schedule must not discard an unfinished guided draft.
  const paletteUnread = palette && (read.kind !== 'value' || read.stale || projection?.state !== 'available')
  const canOpen = canAdmin && !draftLocked && !paletteUnread && (!guided || form === null)
  const proposal = studySchedule && studyAction(studySchedule.plan)
  const canCreate = canOpen && canCompose && (!proposal || proposal.ok)
  const openCreate = () => {
    if (!canCreate) return
    setFormError(null)
    // Keep this number for lookup. Pruning can make it reusable.
    const generatedId = randomUuid()
    setScheduleId(palette ? generatedId : '')
    // Keep a snapshot. Later edits to the instant round cannot alter this request.
    const draft: ActionDraft = study ? { kind: 'study', plan: studySchedule.plan }
      : palette ? { kind: 'palette', brief: '' } : { kind: 'json', text: '{}' }
    const time = guided ? studyTime(Date.now(), studySchedule?.zone ?? hereZone()) : newWhenEdit(Date.now())
    setForm({ kind: 'create', generatedId, draft, time })
  }

  const openEdit = (row: ScheduleRow) => {
    if (!canOpen || !canCompose || checkOwner(row) || row.definition?.kind !== 'lane') return
    setFormError(null)
    const { action } = row.definition
    const time = storedWhenEdit(row, Date.now())
    if (palette) {
      const saved = readPaletteAction(action)
      if (saved.ok) setForm({ kind: 'edit', row, time, draft: { kind: 'palette', brief: saved.value.brief } })
      return
    }
    const plan = study && storedPlan(action)
    const draft: ActionDraft = plan ? { kind: 'study', plan } : { kind: 'json', text: JSON.stringify(action, null, 2) }
    setForm({ kind: 'edit', row, time, draft })
  }

  const copyStudy = (row: ScheduleRow, saved: StudyPlan, time: WhenEdit) => {
    if (!canOpen) return
    setFormError(null)
    setScheduleId('')
    // Editing keeps the creator. A replacement has its own ID and must
    // explicitly send the timing even when the operator leaves it alone.
    setForm({ kind: 'create', generatedId: randomUuid(), copiedFrom: row.scheduleId, time: { ...time, stored: null, due: null },
      draft: { kind: 'study', plan: saved } })
  }

  const openCancel = (row: ScheduleRow) => {
    if (!canOpen) return
    setFormError(null)
    setCancelReason('')
    setForm({ kind: 'cancel', row })
  }

  const closeForm = () => {
    if (busy) return
    sent.current = null
    setForm(null)
    setFormError(null)
  }

  const runMutation = async (
    submitted: ActiveForm,
    body: Record<string, unknown>,
    successToast: string,
  ) => {
    const path = submitted.kind === 'cancel' ? SCHEDULE_CANCEL_TOOL_PATH
      : submitted.kind === 'edit' ? SCHEDULE_UPDATE_TOOL_PATH : SCHEDULE_CREATE_TOOL_PATH
    if (!canAdmin || mutationInFlightRef.current || !isEpochCurrent(epoch) || (!canCompose && submitted.kind !== 'cancel')) return
    const authorized = () => {
      const session = authSession.peek()
      return !palette || (canManageWorkspaceContent(session) && session.kind === 'signed_in' && session.accountId === paletteSchedule.operator)
    }
    if (!authorized()) return
    const startEpoch = currentSessionEpoch()
    const reqId = mutationReqIdRef.current + 1
    const current = () => mountedRef.current && isEpochCurrent(startEpoch) && mutationReqIdRef.current === reqId && authorized()
    const prior = submitted.kind === 'create' ? null : submitted.row
    const creating = paletteSchedule && submitted.kind === 'create'
      ? { operator: paletteSchedule.operator, time: submitted.time } : null
    if (submitted.kind === 'create' && !checking) sent.current = { form: submitted, body }
    mutationReqIdRef.current = reqId
    mutationInFlightRef.current = true
    setBusy(true)
    setFormError(null)
    try {
      const written = checking
        ? await lookupScheduleCreation(body, path, paletteSchedule?.operator)
        : await submitSchedule(submitted.kind, prior, body, path, paletteSchedule?.operator)
      if (!current() || (!written.ok && written.error.kind === 'epoch_stale')) return
      if (written.ok) {
        const tone = scheduleWriteTone(written.value)
        const notice = tone === 'success' ? successToast : scheduleWriteNotice(submitted.kind, written.value)
        sent.current = null
        setForm(null)
        setFormError(null)
        setCancelReason('')
        pushShellToast(notice, tone)
        resourceCache.invalidateTopic('schedules')
        onChanged?.()
        void loadSchedulePage(url, 'manual')
        return
      }
      if (!accessLost(written.error) && written.error.kind !== 'csrf_rejected') {
        // The page can point us to a candidate. Check that exact instance
        // and both actors in the ledger before declaring recovery.
        resourceCache.invalidateTopic('schedules')
        const fresh = await loadSchedulePage(url, 'manual')
        if (!current()) return
        if (!checking && creating && pendingScheduleCreation(body.schedule_id)
          && fresh?.kind === 'value' && !fresh.stale && fresh.data.state === 'available') {
          const match = fresh.data.rows.find(row => matchesPaletteSchedule(row, creating.operator, body, creating.time))
          if (match?.scheduleInstanceId) {
            const found = await lookupScheduleCreation(body, path, creating.operator, match.scheduleInstanceId)
            if (!current()) return
            if (found.ok) {
              sent.current = null
              setForm(null)
              setFormError(null)
              pushShellToast(scheduleWriteNotice('create', found.value), 'info')
              onChanged?.()
              return
            }
          }
        }
      }
      setFormError(submitted.kind === 'create' && pendingScheduleCreation(body.schedule_id)
        ? unknownRegistration(body.schedule_id, written.error.message)
        : submitted.kind === 'cancel' ? scheduleCancelFailure(written.error, submitted.row.scheduleId)
        : written.error.message)
    } finally {
      if (mutationReqIdRef.current === reqId) {
        mutationInFlightRef.current = false
        if (mountedRef.current) setBusy(false)
      }
    }
  }

  const pageRows = projection?.state === 'available' ? projection.rows : []
  // A lane read can also contain schedules created by other actors. Keep
  // their requests out of the operator's palette editor and its summaries.
  const availableRows = palette ? pageRows.filter(row => row.requestedByKind === 'human_operator'
    && row.requestedBy === paletteSchedule.operator && row.definition?.kind === 'lane'
    && row.definition.installation === installationId) : pageRows
  const draft = form && form.kind !== 'cancel' ? form.draft : null
  const plan = draft?.kind === 'study' ? draft.plan : null
  const editDraft = (next: ActionDraft) => {
    if (!form || form.kind === 'cancel') return
    setFormError(null)
    setForm({ ...form, draft: next })
  }
  const existing = form?.kind === 'edit' || form?.kind === 'cancel' ? form.row : null
  const changed = existing !== null && read.kind === 'value' && projection?.state === 'available'
    && !availableRows.some(row => row.scheduleId === existing.scheduleId
      && row.scheduleInstanceId === existing.scheduleInstanceId && row.editedAt === existing.editedAt
      && (form?.kind === 'edit' ? canEditLaneSchedule(row) && !checkOwner(row) : row.status === 'scheduled' || row.status === 'due'))
  const alreadySaved = paletteSchedule && form?.kind === 'create' && pageRows.some(row => row.scheduleId === scheduleId
    && (!checking || !sent.current || !matchesPaletteSchedule(row, paletteSchedule.operator, sent.current.body, form.time)))
  const unavailable = paletteUnread || alreadySaved || (!canCompose && form?.kind !== 'cancel')
    || (existing !== null && (read.kind !== 'value' || read.stale || projection?.state !== 'available' || changed))

  const submitForm = () => {
    if (!canAdmin || busy || unavailable || form === null) return
    if (checking && sent.current?.form === form) {
      void runMutation(form, sent.current.body, '')
      return
    }
    if (form.kind === 'cancel') {
      const built = buildLaneScheduleCancelBody(form.row, cancelReason)
      if (!built.ok) {
        setFormError(built.error)
        return
      }
      void runMutation(form, built.value, `예약 ${form.row.scheduleId} 취소됨`)
      return
    }
    if (form.kind === 'create' && form.copiedFrom === scheduleId.trim()) {
      setFormError('복사한 예약과 다른 ID를 쓰거나 비워 주세요.')
      return
    }
    const { draft } = form
    let action: string
    if (draft.kind === 'json') action = draft.text
    else {
      const compose = draft.kind === 'study' ? studyAction(draft.plan) : paletteAction(draft.brief)
      if (!compose.ok) {
        setFormError(compose.error)
        return
      }
      action = JSON.stringify(compose.value)
    }
    const built = form.kind === 'create'
      ? buildLaneScheduleCreateBody(installationId, scheduleId.trim() || form.generatedId, action, form.time, Date.now())
      : buildLaneScheduleUpdateBody(form.row, installationId, action, form.time, Date.now())
    if (!built.ok) {
      setFormError(built.error)
      return
    }
    if (form.kind === 'create') {
      void runMutation(form, built.value, `${installationId} 새 예약 등록됨`)
    } else {
      void runMutation(form, built.value, `예약 ${form.row.scheduleId} 수정됨`)
    }
  }

  const reading = guided ? availableRows.filter((row) => isActiveScheduleStatus(row.status)
    && row.definition?.kind === 'lane' && (palette || storedPlan(row.definition.action))) : []
  const planned = reading.filter(row => !checkOwner(row))
  const attention = planned.length !== reading.length
  const scheduleHint = () => {
    if (projection?.state === 'available' && projection.truncated) {
      return palette ? `최근 ${pageRows.length}건 중 이 계정의 예약 ${availableRows.length}건을 표시합니다.`
        : `최근 ${pageRows.length} / 전체 ${projection.totalCount}건 표시 중`
    }
    if (!guided) return '이 설치에 연결된 활성·최근 Lane action 예약'
    if (palette && pageRows.length > availableRows.length) return `현재 계정이 이 설치에 만든 예약만 표시합니다. 제외한 예약 ${pageRows.length - availableRows.length}건`
    return form ? '다른 예약을 열려면 먼저 저장하거나 닫으세요.' : null
  }
  const hint = scheduleHint()
  const proposing = guided && canAdmin && !form
  const summaryCount = !guided && projection?.state === 'available' ? ` (${availableRows.length})` : ''
  const guidedSummary = () => {
    if (failure || projection?.state === 'unavailable') return '예약 조회 실패'
    if (refreshing) return '예약 확인 중…'
    if (palette) {
      if (projection?.state === 'available' && projection.truncated) return '최근 예약만 표시'
      return planned.length ? `내 예약 ${planned.length}개` : '진행 중인 내 예약 없음'
    }
    if (planned.length) return `예약 ${planned.length}개${attention ? ' · 실행 계정 확인' : ''}`
    if (attention) return '실행 계정 확인'
    return projection?.state === 'available' && projection.truncated ? '전체 예약 확인' : '출제 시간 설정'
  }

  const scheduleIdField = form?.kind === 'create' && html`
    <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
      <span>schedule_id (선택)</span>
      <input
        type="text"
        className="mono"
        aria-label="예약 id"
        placeholder="비우면 이 창의 예약 번호를 사용"
        value=${scheduleId}
        disabled=${draftLocked}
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
      className=${guided ? 'wka-card study-timetable' : 'wka-card'}
      data-testid="addon-schedules-card"
      open=${open}
      onToggle=${handleToggle}
    >
      <summary style=${{ cursor: 'pointer', fontWeight: 600, fontSize: 'var(--fs-13)' }}>
        ${study ? '정기 출제' : palette ? '팔레트 제작 예약' : '실행 예약'}${summaryCount}
        <span style=${{ fontWeight: 400, marginInlineStart: 'var(--sp-2)', color: 'var(--fg-2)' }}>
          ${guided
            ? guidedSummary()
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
                  ${study ? '출제 예약하기' : palette ? '팔레트 예약하기' : '새 예약 추가'}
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
          ${alreadySaved && !busy && html`<p role="alert">같은 번호의 예약이 이미 있습니다. 새 예약 창을 닫고 기존 예약을 확인하세요.</p>`}
          ${canAdmin && form !== null && (form.kind === 'create' || form.kind === 'edit') && html`
            <form
              key=${form.kind === 'edit' ? form.row.scheduleId : 'new'}
              data-testid="addon-schedule-form"
              onSubmit=${(event: SyntheticEvent) => {
                event.preventDefault()
                submitForm()
              }}
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--line-quiet)' }}
            >
              <div className="wka-h">
                <span style=${{ fontSize: 'var(--fs-12)', fontWeight: 600, overflowWrap: 'anywhere' }}>
                  ${form.kind === 'create' ? '새 예약 추가' : `예약 수정 · ${form.row.scheduleId}`}
                </span>
                <button type="button" className="btn-ghost" disabled=${busy} onClick=${closeForm}>닫기</button>
              </div>
              ${form.kind === 'create' && form.copiedFrom && html`
                <p>${form.copiedFrom}의 설정을 가져왔습니다. 시간과 문제 수를 확인하세요.
                  새 예약을 등록해도 원래 예약은 남습니다. 실행할 예약만 남기고 나머지는 취소하세요.</p>
              `}
              ${plan && html`
                <${StudyPlanFields} plan=${plan} disabled=${draftLocked} scheduled
                  onChange=${(next: StudyPlan) => editDraft({ kind: 'study', plan: next })} />
                <details className="study-advanced">
                  <summary>고급 설정${form.kind === 'create' && scheduleId.trim() && ` · ${scheduleId.trim()}`}</summary>
                  ${scheduleIdField}
                  <button type="button" className="btn-ghost" disabled=${draftLocked} onClick=${() => {
                    const built = studyAction(plan)
                    if (!built.ok) { setFormError(built.error); return }
                    editDraft({ kind: 'json', text: JSON.stringify(built.value, null, 2) })
                  }}>다른 작업을 JSON으로 예약</button>
                </details>
              `}
              ${draft?.kind === 'palette' && html`
                <${PaletteBriefField} brief=${draft.brief} disabled=${draftLocked || !canCompose}
                  onChange=${(brief: string) => editDraft({ kind: 'palette', brief })} />
              `}
              ${draft?.kind === 'json' && scheduleIdField}
              ${draft?.kind === 'json' && html`<label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                <span>action (JSON 객체)</span>
                <textarea
                  rows=${4}
                  className="mono"
                  aria-label="예약 action JSON"
                  data-testid="addon-schedule-action-input"
                  value=${draft.text}
                  disabled=${draftLocked}
                  onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => editDraft({ kind: 'json', text: e.currentTarget.value })}
                  style=${{ ...INPUT_STYLE, fontSize: 'var(--fs-11)', background: 'var(--bg-0)' }}
                />
              </label>`}
              ${form.time === null
                ? html`<p>저장된 반복 규칙을 읽지 못했습니다. 실행 시각은 그대로 둡니다.</p>`
                : html`
                  <${ScheduleWhenEditor} edit=${form.time} disabled=${draftLocked || !canCompose}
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
                  disabled=${busy || unavailable || (draft?.kind === 'palette' && !paletteAction(draft.brief).ok)}
                >
                  ${checking ? (busy ? '조회 중…' : '등록 결과 확인') : busy ? '저장 중…' : form.kind === 'create' ? '예약 등록' : '변경 저장'}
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
                예약 취소 · <span className="mono" style=${{ overflowWrap: 'anywhere' }}>${form.row.scheduleId}</span>
              </div>
              <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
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
          ${projection?.state === 'available' && availableRows.length === 0 && (!guided || !form)
            && (!palette || (!paletteUnread && !projection.truncated)) && html`
            <div className="dtable-absent" data-testid="addon-schedules-empty">${study
              ? '아직 출제 예약이 없습니다. 예약을 저장해야 정해진 시간에 문제가 옵니다.'
              : palette ? '아직 만든 예약이 없습니다. 예약을 저장해야 정해진 시간에 팔레트를 요청합니다.'
                : '이 모듈에 등록된 예약이 없습니다.'}</div>
          `}
          ${projection?.state === 'available' && availableRows.length > 0 && html`
            <div role=${guided ? 'group' : undefined} aria-label=${guided ? '저장된 예약' : undefined}
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              ${availableRows.map((row) => {
                const [statusLabel, statusTone] = scheduleStatus(row.status)
                const due = row.nextDueAt ?? row.dueAt
                const lastRun = row.lastWake === null ? null : runStatus(row.lastWake, row.queueStatus)
                const saved = study && row.definition?.kind === 'lane' ? storedPlan(row.definition.action) : null
                const request = palette && row.definition?.kind === 'lane' ? readPaletteAction(row.definition.action) : null
                const actionSummary = saved ? describePlan(saved) : request
                  ? request.ok ? request.value.brief : request.error : formatActionSummary(row)
                const repeat = scheduleRepeatLabel(row)
                const editable = canEditLaneSchedule(row) && !checkOwner(row) && (!request || request.ok)
                const cancellable = isActiveScheduleStatus(row.status)
                const running = row.status === 'running'
                const inspect = checkOwner(row) && (cancellable || row.status === 'failed')
                const copyTime = inspect && saved && canAdmin ? storedWhenEdit(row, Date.now()) : null
                return html`
                  <div
                    key=${scheduleKey(row)}
                    className=${saved || palette ? 'study-entry' : undefined}
                    data-testid="addon-schedule-row"
                    data-schedule-id=${row.scheduleId}
                    style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', fontSize: 'var(--fs-12)' }}
                  >
                    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-0)', minWidth: 0 }}>
                      ${(saved || palette) && html`<strong className="study-scheduled-plan" style=${{ overflowWrap: 'anywhere' }}>${actionSummary}</strong>`}
                      <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)', alignItems: 'center' }}>
                        <span
                          data-testid="addon-schedule-status"
                          style=${{ fontSize: 'var(--fs-11)', fontWeight: 600, color: TONE_COLOR[statusTone] }}
                        >
                          ${statusLabel}
                        </span>
                        <span className="mono" style=${{ fontSize: 'var(--fs-11)', overflowWrap: 'anywhere' }}>${row.scheduleId}</span>
                        ${repeat && html`<span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>· ${repeat}</span>`}
                      </div>
                      <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)', display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
                        ${due !== null && html`<span className="mono">${scheduleDueLabel(row)} <${ScheduleTime} at=${due} /></span>`}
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
                      ${!saved && !palette && actionSummary !== null && html`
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
                            disabled=${!canOpen || !canCompose || !row.scheduleInstanceId?.trim()}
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
                            disabled=${!canOpen || running || !row.scheduleInstanceId?.trim()}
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
