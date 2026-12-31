/**
 * Config tab card: the active schedules that wake this Keeper.
 *
 * A schedule is a row of the schedule ledger, not a key of the Keeper's TOML,
 * so the Config tab had no place that showed it. This card reads the same
 * ledger page the schedule screen reads with its Keeper filter set, and opens
 * the same dialog to add, edit or cancel one. It offers a change on the rows
 * the schedule screen offers it on. Finished and cancelled schedules are in
 * the schedule screen's history, which the card links to with this Keeper
 * chosen.
 */

import { html } from '../../lib/html'
import { readFailureMessage } from '../../lib/read-failure'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import { useEffect, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { ReadAgain } from '../../components/common/read-state'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import {
  authSession, canAccessMemberWorkspace, canWriteWorkspaceContent, isEpochCurrent, isSharedWorkspaceReadOnly,
  sessionEpoch,
} from '../../core/auth'
import { useLateRead } from '../../core/late-read'
import { mutationOutbox } from '../../core/mutation-outbox'
import { followReads } from '../../core/observer-notice'
import { RETAINED_VALUE_NOTE, resourceCache, type Observed } from '../../core/resource-cache'
import { navigate } from '../../routes/router'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import { pushShellToast } from '../../shell/shell-state'
import { ScheduleActionDialog, scheduleDialogTrigger, useScheduleReturnFocus } from '../work/schedule-editor'
import {
  scheduleKey, schedulePagePath, scheduleRepeatLabel, scheduleStatus, type ScheduleProjection, type ScheduleRow,
} from '../work/schedule-observation'
import { loadSchedulePage, SCHEDULE_READS, schedulePageKey } from '../work/schedule-read'
import { ScheduleBadge, ScheduleTime, scheduleDueLabel } from '../work/schedule-view'
import {
  scheduleReadOnlyNotice, scheduleRowChanges, scheduleWriteNotice, scheduleWriteTone, writeSchedule, type ScheduleWriteKind, type ScheduleWritten,
} from '../work/schedule-write'
import './keeper-schedules-card.css'

/** The dialogs this card opens: the ones that change one schedule. */
type OpenDialog =
  | { readonly kind: 'create' }
  | { readonly kind: 'edit' | 'cancel'; readonly row: ScheduleRow }

/** A dialog and its write, held for the session that opened it. */
interface Editing {
  readonly epoch: number
  readonly dialog: OpenDialog
  readonly busy: boolean
  readonly error: string | null
}

/** The ledger page of the active schedules whose target is this Keeper. */
function keeperSchedulesUrl(keeperName: string): string {
  return schedulePagePath(true, keeperName)
}

/**
 * Keeps the page read while the card is shown. The cache marks the page stale
 * when the server announces a change; reading it again is this reader's part,
 * as it is for the other Keeper readers. It reads when the card opens, and
 * again, once per `WORK_READ_COALESCE_MS` however many reasons arrive in it,
 * when:
 * - the server announces a schedule or a Keeper queue change;
 * - the event stream comes back and may have missed announcements.
 * These reach a page whose last read failed too, which the cache has nothing
 * to mark stale on. A write from this card reads the page itself.
 *
 * A drop alone says nothing about the ledger, so the rows stay current and
 * keep their changes on offer. The stream that follows says whether it may
 * have missed announcements, and then every cached answer is stale and the
 * card reads. A change sent from rows read before the drop names the instance
 * it expects, and the server refuses it if the schedule moved on.
 *
 * A read that fails after one that succeeded keeps the rows, with the failure
 * beside them.
 */
function useKeeperSchedules(keeperName: string): Observed<ScheduleProjection> {
  const epoch = sessionEpoch.value
  const url = keeperSchedulesUrl(keeperName)
  const read = resourceCache.observeKeepingLastValue<ScheduleProjection>(schedulePageKey(url)).value
  useEffect(() => {
    void loadSchedulePage(url, 'mount')
    let timer: ReturnType<typeof setTimeout> | null = null
    const readSoon = () => {
      if (timer !== null) return
      timer = setTimeout(() => {
        timer = null
        if (isEpochCurrent(epoch)) void loadSchedulePage(url, 'sse')
      }, WORK_READ_COALESCE_MS)
    }
    // A notice this build knows has already marked the page stale, and a stream that may be behind has
    // marked every answer stale. A name it does not know marks no cached answer, so that read can be
    // answered from the cache until the page's fresh time passes.
    const stopFollowing = followReads(SCHEDULE_READS, readSoon)
    return () => {
      stopFollowing()
      if (timer !== null) clearTimeout(timer)
    }
  }, [url, epoch])
  return read
}

function ScheduleLine({ row, canWrite, current, onOpen }: {
  readonly row: ScheduleRow
  readonly canWrite: boolean
  readonly current: boolean
  readonly onOpen: (dialog: OpenDialog) => void
}) {
  const title = row.summary ?? row.scheduleId
  const changes = scheduleRowChanges(row)
  // A write names the instance it expects, read from a page that is up to date.
  const blocked = !current || !row.scheduleInstanceId?.trim()
  const badge = scheduleStatus(row.status)
  const showActions = canWrite && changes.cancel
  const due = scheduleDueLabel(row)
  const repeat = scheduleRepeatLabel(row)
  return html`
    <li className="kp-schedule" data-schedule-id=${row.scheduleId}>
      <details
        onToggle=${(event: SyntheticEvent<HTMLDetailsElement>) => {
          // The last row expands below the list's scroll edge.
          if (event.currentTarget.open) event.currentTarget.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
        }}
        onKeyDown=${(event: KeyboardEvent<HTMLDetailsElement>) => {
          const disclosure = event.currentTarget
          if (!disclosure.open || !isDismissEscape(event)) return
          event.preventDefault()
          event.stopPropagation()
          if (event.repeat) return
          disclosure.open = false
          disclosure.querySelector('summary')?.focus()
        }}>
        <summary onKeyDown=${preventRepeatedEnter}>
          <span className="kp-schedule-title">${title}</span>
          <span className="kp-schedule-time">
            <${ScheduleBadge} label=${row.status === 'scheduled' ? [due, badge[1]] : badge} />
            <span>
              ${row.status !== 'scheduled' && due} <${ScheduleTime} at=${row.nextDueAt ?? row.dueAt} />
            </span>
          </span>
          <${ShellIcon} name="chevron" size=${16} className="kp-schedule-chevron" />
        </summary>
        <div className="kp-schedule-info">
          ${repeat && html`<span className="kp-schedule-repeat">${repeat}</span>`}
          ${row.requestedBy && html`<span>등록 ${row.requestedBy}</span>`}
          ${showActions && html`
            <span className="kp-schedule-actions">
              ${changes.edit && html`
                <button type="button" className="btn-ghost" disabled=${blocked} aria-label=${`${title} 수정`}
                  ...${scheduleDialogTrigger(() => onOpen({ kind: 'edit', row }))}>수정</button>
              `}
              <button type="button" className="btn-ghost wk-schedule-destructive" disabled=${blocked}
                aria-label=${`${title} 예약 취소`}
                ...${scheduleDialogTrigger(() => onOpen({ kind: 'cancel', row }))}>예약 취소</button>
            </span>
          `}
        </div>
      </details>
    </li>
  `
}

function ScheduleList({ page, canWrite, onOpen }: {
  readonly page: Observed<ScheduleProjection>
  readonly canWrite: boolean
  readonly onOpen: (dialog: OpenDialog) => void
}) {
  switch (page.kind) {
    case 'loading':
      return html`<div className="kp-empty" role="status">예약을 읽는 중…</div>`
    case 'absent':
    case 'unreported':
      return html`<div className="kp-empty" role="status">${page.reason || '예약 정보를 받지 못했습니다.'}</div>`
    case 'failed':
      return html`<div className="ap-error" role="alert">예약 조회 실패: ${readFailureMessage(page.error)}</div>`
    case 'value': {
      const projection = page.data
      if (projection.state === 'unavailable') {
        return html`<div className="ap-error" role="alert">예약 조회 불가 · ${projection.reason}</div>`
      }
      const kept = page.refreshError && html`
        <div className="kp-notice" role="status" data-testid="keeper-schedules-kept">
          ${RETAINED_VALUE_NOTE}: ${readFailureMessage(page.refreshError)}
        </div>
      `
      if (projection.rows.length === 0) {
        return html`
          ${kept}
          <div className="kp-empty" role="status">이 Keeper를 깨우는 활성 예약이 없습니다.</div>
        `
      }
      const hidden = projection.totalCount - projection.rows.length
      return html`
        ${kept}
        <ul className="kp-schedules" aria-label="활성 예약">
          ${projection.rows.map((row) => html`
            <${ScheduleLine} key=${scheduleKey(row)} row=${row} canWrite=${canWrite} current=${!page.stale}
              onOpen=${onOpen} />
          `)}
        </ul>
        ${hidden > 0 && html`
          <div className="kp-roster-sub" role="note">
            활성 예약 ${projection.totalCount}건 중 ${projection.rows.length}건을 표시합니다. 나머지는 전체 이력에서 볼 수 있습니다.
          </div>
        `}
      `
    }
  }
}

/** What to tell the person after a write went through. A schedule this card
 *  sent to another Keeper is not in its list, so the notice says where it is. */
function writeNotice(kind: ScheduleWriteKind, args: Record<string, unknown>, keeperName: string, written: ScheduleWritten): string {
  const target = args.keeper_name
  return kind !== 'cancel' && typeof target === 'string' && target !== keeperName
    ? `${scheduleWriteNotice(kind, written)} 대상 Keeper(${target})가 달라 이 카드에는 보이지 않습니다.`
    : scheduleWriteNotice(kind, written)
}

export function KeeperSchedulesCard({ keeperName }: { readonly keeperName: string }) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canRead = canAccessMemberWorkspace(session)
  const canWrite = canWriteWorkspaceContent(session)
  const page = useKeeperSchedules(keeperName)
  const late = useLateRead(page, keeperName)
  const unanswered = page.kind === 'absent' || page.kind === 'unreported'
    || (page.kind === 'value' && page.data.state === 'unavailable')
  const [held, setHeld] = useState<Editing | null>(null)
  // A dialog opened under one session is not shown under the next, so a write
  // that outlives its session leaves no dialog waiting on it.
  const editing = held !== null && held.epoch === epoch ? held : null
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  const url = keeperSchedulesUrl(keeperName)
  const scheduleKeyName = schedulePageKey(url)
  const lastWrittenScheduleIdRef = useRef<string | null>(null)
  useEffect(() => {
    if (page.kind !== 'value' || page.stale || page.data.state !== 'available') return
    const readStartedAt = resourceCache.readStartedAt(scheduleKeyName)
    if (readStartedAt === null) return
    const targetIds = page.data.rows.map((row) => row.scheduleId)
    if (lastWrittenScheduleIdRef.current !== null) {
      targetIds.push(lastWrittenScheduleIdRef.current)
    }
    const cleared = mutationOutbox.reconcileDomain('schedule', 'not_applied', {
      actionKinds: ['schedule_create', 'schedule_edit', 'schedule_cancel', 'schedule_prune'],
      readStartedAt,
      targetIds,
    })
    if (cleared > 0) lastWrittenScheduleIdRef.current = null
  }, [page, scheduleKeyName])
  const rememberPane = useScheduleReturnFocus(editing !== null)
  const open = (dialog: OpenDialog) => {
    rememberPane()
    setHeld({ epoch, dialog, busy: false, error: null })
  }

  const submit = async (args: Record<string, unknown>) => {
    if (editing === null || editing.busy || !canWriteWorkspaceContent(authSession.peek())) return
    const started = editing
    const { kind } = started.dialog
    const settle = (next: Editing | null) => setHeld((prev) => (prev?.dialog === started.dialog ? next : prev))
    settle({ ...started, busy: true, error: null })
    const row = 'row' in started.dialog ? started.dialog.row : null
    lastWrittenScheduleIdRef.current = row?.scheduleId ?? (typeof args.schedule_id === 'string' ? args.schedule_id : null)
    const written = await writeSchedule(kind, row, args)
    const sameSession = isEpochCurrent(started.epoch)
    if (sameSession) {
      // The ledger may have changed even when the reply did not read as a
      // success, so every schedule page is out of date, and this one is read
      // now: a read that began before the write does not answer it.
      resourceCache.invalidateTopic('schedules')
      void loadSchedulePage(url, 'manual')
    }
    if (!mounted.current) return
    if (!written.ok) {
      settle({ ...started, busy: false, error: written.error })
      return
    }
    settle(null)
    if (sameSession) pushShellToast(writeNotice(kind, args, keeperName, written.value), scheduleWriteTone(written.value))
  }

  const count = page.kind === 'value' && page.data.state === 'available' ? page.data.totalCount : null

  return html`
    <section className="kp-card kp-schedule-card" tabIndex="-1" aria-label="이 Keeper의 예약" data-testid="keeper-schedules-card">
      <div className="kp-card-head">
        <div className="kp-pill-row">
          <h3>예약</h3>
          ${count !== null && html`<span className="kp-pill">활성 ${count}건</span>`}
        </div>
        <div className="kp-pill-row">
          ${canRead && html`<${ReadAgain} reads=${[unanswered ? { kind: 'failed' } : page]} late=${late} onReread=${() => loadSchedulePage(url, 'manual')} />`}
          ${canRead && html`
            <button type="button" className="btn-ghost" onClick=${() => navigate(scheduleHistoryRoute(keeperName))}>
              전체 이력
            </button>
          `}
          ${canWrite && html`
            <button type="button" className="btn-primary" ...${scheduleDialogTrigger(() => open({ kind: 'create' }))}>새 예약</button>
          `}
        </div>
      </div>
      ${canRead
        ? html`<${ScheduleList} page=${page} canWrite=${canWrite} onOpen=${open} />`
        : html`<div className="kp-empty" role="status">예약 조회는 작업 공간 구성원 로그인 후 사용할 수 있습니다.</div>`}
      ${canRead && !canWrite && html`
        <div className="kp-roster-sub" role="note" data-testid="keeper-schedules-read-only">
          ${scheduleReadOnlyNotice(isSharedWorkspaceReadOnly(session))}
        </div>
      `}
      ${editing !== null && html`
        <${ScheduleActionDialog}
          key=${editing.dialog.kind + ':' + ('row' in editing.dialog ? scheduleKey(editing.dialog.row) : '')}
          dialog=${editing.dialog} keepers=${[keeperName]} defaultKeeper=${keeperName}
          busy=${editing.busy} error=${editing.error}
          onSubmit=${submit} onClose=${() => setHeld(null)} />
      `}
    </section>
  `
}
