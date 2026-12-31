/** Work → 예약. The route owns the scope, the list owns its pagination. */
import { Fragment, useCallback, useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { signal } from '@preact/signals-react'
import { pruneSchedules, type DashboardSchedulePruneResponse } from '../../api/dashboard-schedule'
import { KeeperBadge } from '../../components/keeper-badge'
import { MasterDetail } from '../../components/primitives/master-detail'
import { VirtualList } from '../../components/primitives/virtual-list'
import {
  authSession, canAccessAdmin, canAccessMemberWorkspace, canWriteWorkspaceContent,
  isEpochCurrent, isSharedWorkspaceReadOnly, sessionEpoch,
} from '../../core/auth'
import { useLateRead } from '../../core/late-read'
import { markViewSynced } from '../../core/observer'
import { mutationOutbox } from '../../core/mutation-outbox'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { routedScheduleScope, schedulesRoute, type ScheduleViewScope } from '../../routes/work-tasks-view'
import type { WorkspaceViewProps } from '../types'
import { isMobileViewport, isPhoneOnItsSide, pushShellToast } from '../../shell/shell-state'
import { createButtonFace } from '../../components/common/list-head-buttons'
import { ReadState } from '../../components/common/read-state'
import { ScheduleActionDialog, scheduleDialogTrigger, useScheduleReturnFocus, type ScheduleDialog } from './schedule-editor'
import { ScheduleNotesPanel } from './schedule-notes-panel'
import {
  loadSchedulePage, schedulePageKey, scheduleReadTopics, SCHEDULE_READ_TTL_MS, SCHEDULE_READS,
} from './schedule-read'
import { scheduleReadOnlyNotice, scheduleRowChanges, scheduleWriteNotice, scheduleWriteTone, writeSchedule } from './schedule-write'
import {
  isTerminalSchedule, runStatus, scheduleDate,
  scheduleKey, schedulePagePath, scheduleRepeatLabel, scheduleStatus,
  type ScheduleDetail, type ScheduleProjection, type ScheduleRow,
} from './schedule-observation'
import { fetchScheduledAutomationDetail } from './schedule-relay'
import {
  ScheduleBadge, ScheduleClock, ScheduleOverview, SchedulePayload, ScheduleRunHistory, ScheduleScopeSummary,
} from './schedule-view'
import { useFollowedReads } from '../../core/followed-reads'
import './schedule.css'

type Selection = Pick<ScheduleRow, 'scheduleId' | 'scheduleInstanceId'>

// A write can settle after its dialog or the whole ledger has gone away.
// Only the currently mounted ledger may decide which page and detail to read.
const lateScheduleWrites = signal(0)

function matches(row: Selection, selected: Selection): boolean {
  return row.scheduleId === selected.scheduleId && row.scheduleInstanceId === selected.scheduleInstanceId
}

function scheduleMatchesSearch(row: ScheduleRow, normalizedSearch: string): boolean {
  const fields = [
    row.summary,
    row.scheduleId,
    row.scheduleInstanceId,
    row.keeperName,
    row.target,
    row.message,
    scheduleRepeatLabel(row),
    scheduleStatus(row.status)[0],
    runStatus(row.lastWake, row.queueStatus)[0],
    row.lastWake?.error,
  ]
  return fields.some((field) => field != null && field.toLowerCase().includes(normalizedSearch))
}

export function SchedulesTab({ onNavigate, route }: WorkspaceViewProps) {
  const { entityId, query } = route
  const scope = routedScheduleScope(query)
  const link = entityId && query.instance ? { scheduleId: entityId, scheduleInstanceId: query.instance } : null
  if (!link && (entityId !== undefined || query.instance !== undefined)) {
    return html`
      <div className="wk-detail-pad">
        <p role="alert">이 링크로는 어떤 예약을 열지 확인할 수 없습니다.</p>
        <button type="button" className="btn-ghost" onClick=${() => onNavigate(schedulesRoute(scope))}>예약 목록 열기</button>
      </div>
    `
  }
  return html`
    <${ScheduleLedger} key=${JSON.stringify(scope)} scope=${scope} link=${link}
      onNavigate=${onNavigate} />
  `
}

function ScheduleLedger({ scope, link, onNavigate }: {
  readonly scope: ScheduleViewScope
  readonly link: Selection | null
  readonly onNavigate: WorkspaceViewProps['onNavigate']
}) {
  const epoch = sessionEpoch.value
  const lateWrite = lateScheduleWrites.value
  const rootRef = useRef<HTMLDivElement>(null)
  const searchInputRef = useRef<HTMLInputElement>(null)
  useShortcutSearchTarget(rootRef)
  const [searchQuery, setSearchQuery] = useState('')
  const normalizedSearch = searchQuery.trim().toLowerCase()
  const handleSearchKeyDown = (e: ReactKeyboardEvent<HTMLInputElement>) => {
    if (!isDismissEscape(e)) return
    if (searchQuery !== '') {
      e.preventDefault()
      e.stopPropagation()
      setSearchQuery('')
    } else {
      e.currentTarget.blur()
    }
  }
  const schedulePayloadRef = useRef<HTMLDivElement>(null)
  const { activeOnly: schedulesActiveOnly, keeper: scheduleKeeper } = scope
  const [scheduleCursors, setScheduleCursors] = useState<readonly (string | null)[]>([null])
  const scheduleCursor = scheduleCursors.at(-1) ?? null
  const scheduleUrl = schedulePagePath(schedulesActiveOnly, scheduleKeeper, scheduleCursor)
  const scheduleCacheKey = schedulePageKey(scheduleUrl)
  const scheduleObs = resourceCache.observeKeepingLastValue<ScheduleProjection>(scheduleCacheKey).value
  const keeperTargets = new Set<string>()
  for (const activeOnly of [true, false]) {
    const rootKey = schedulePageKey(schedulePagePath(activeOnly, ''))
    const root = resourceCache.observe<ScheduleProjection>(rootKey).value
    if (root.kind === 'value' && root.data.state === 'available') {
      for (const keeper of root.data.keeperTargets) keeperTargets.add(keeper)
    }
  }
  if (scheduleKeeper) keeperTargets.add(scheduleKeeper)
  const scheduleLate = useLateRead(scheduleObs)
  const schedules = scheduleObs.kind === 'value' ? scheduleObs.data : null
  const schedulesCurrent = scheduleObs.kind === 'value' && !scheduleObs.stale
    && schedules?.state === 'available'

  // An explicit pick with a known instance gets its own URL. A default row
  // or a row without an instance stays local to this page.
  const [localSelection, setLocalSelection] = useState<Selection | null>(null)
  const selection = link ?? localSelection
  const select = (next: Selection | null) => {
    if (next?.scheduleInstanceId) {
      onNavigate(schedulesRoute(scope, next))
    } else {
      setLocalSelection(next)
      if (link) onNavigate(schedulesRoute(scope))
    }
  }
  const [scheduleDialog, setScheduleDialog] = useState<ScheduleDialog | null>(null)
  const rememberPane = useScheduleReturnFocus(scheduleDialog !== null)
  const [scheduleActionError, setScheduleActionError] = useState<string | null>(null)
  const [busyAction, setBusyAction] = useState<string | null>(null)
  const scheduleActionOwnerRef = useRef<{ readonly epoch: number; readonly action: string } | null>(null)

  useLayoutEffect(() => {
    scheduleActionOwnerRef.current = null
    setBusyAction(null)
    setScheduleDialog(null)
    setScheduleActionError(null)
    // Release ownership during the route or session-epoch commit. A write can
    // settle before passive effects run and must never mutate or navigate away
    // from the new selection or session.
    return () => {
      scheduleActionOwnerRef.current = null
    }
  }, [epoch, link?.scheduleId, link?.scheduleInstanceId])

  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const sharedReadOnly = isSharedWorkspaceReadOnly(session)
  const canWriteSchedules = canWriteWorkspaceContent(session)
  const canPruneSchedules = canAccessAdmin(session)

  const loadSchedules = useCallback(
    (reason: FetchReason) => loadSchedulePage(scheduleUrl, reason),
    [scheduleUrl],
  )
  useEffect(() => {
    if (!canReadMember) return
    void loadSchedules('mount')
  }, [loadSchedules, epoch, canReadMember, lateWrite])
  useEffect(() => {
    if (schedulesCurrent && schedules?.state === 'available') {
      const readStartedAt = resourceCache.readStartedAt(scheduleCacheKey)
      if (readStartedAt !== null) {
        const isUnfilteredComplete =
          !schedulesActiveOnly
          && scheduleKeeper === ''
          && scheduleCursor === null
          && schedules.nextCursor === null
          && !schedules.truncated
        mutationOutbox.reconcileDomain('schedule', 'not_applied', {
          actionKinds: ['schedule_create', 'schedule_edit', 'schedule_cancel', 'schedule_prune'],
          readStartedAt,
          ...(isUnfilteredComplete
            ? {}
            : { targetIds: ['all_terminal', ...schedules.rows.map((row) => row.scheduleId)] }),
        })
      }
      markViewSynced()
    }
  }, [scheduleObs, schedulesCurrent, schedules, scheduleCacheKey, schedulesActiveOnly, scheduleKeeper, scheduleCursor])

  // The linked instance may be on a later page. A missing or replaced
  // instance must never select the first row or another run with the same ID.
  const rows = schedules?.state === 'available' ? schedules.rows : []
  const filteredRows = normalizedSearch === ''
    ? rows
    : rows.filter((s) => scheduleMatchesSearch(s, normalizedSearch))
  const selectedSchedule = selection ? rows.find(row => matches(row, selection)) ?? null : rows[0] ?? null
  const target = selection ?? selectedSchedule
  // A newly inserted first row must not take over the detail being read.
  useEffect(() => {
    if (!selection && schedulesCurrent && selectedSchedule) {
      const { scheduleId, scheduleInstanceId } = selectedSchedule
      setLocalSelection({ scheduleId, scheduleInstanceId })
    }
  }, [schedulesCurrent, selectedSchedule, selection])
  const detailId = target?.scheduleId ?? null
  const detailInstance = target?.scheduleInstanceId ?? null
  const detailCacheKey = 'work:schedule-history:' + JSON.stringify([detailId, detailInstance])
  const scheduleDetailObs = resourceCache.observeKeepingLastValue<ScheduleDetail>(detailCacheKey).value
  const scheduleDetailLate = useLateRead(scheduleDetailObs)
  const scheduleDetail = scheduleDetailObs.kind === 'value' ? scheduleDetailObs.data : null
  const scheduleDetailCurrent = scheduleDetailObs.kind === 'value' && !scheduleDetailObs.stale && !scheduleDetailObs.refreshError
  const loadScheduleDetail = useCallback((reason: FetchReason): Promise<unknown> => {
    if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve()
    if (detailId === null || detailInstance === null) return Promise.resolve()
    return resourceCache.fetch(
      detailCacheKey,
      signal => fetchScheduledAutomationDetail(detailId, detailInstance, { signal }),
      { ttlMs: SCHEDULE_READ_TTL_MS, topics: scheduleReadTopics, reason },
    )
  }, [detailCacheKey, detailId, detailInstance])
  useEffect(() => {
    if (!canReadMember) return
    void loadScheduleDetail('mount')
  }, [loadScheduleDetail, epoch, canReadMember, lateWrite])

  useFollowedReads(SCHEDULE_READS, () => {
    void loadSchedules('sse')
    void loadScheduleDetail('sse')
  })

  const refresh = () => Promise.all([loadSchedules('manual'), loadScheduleDetail('manual')])
  const currentTarget = (row: ScheduleRow) => {
    const detail = resourceCache.peek<ScheduleDetail>(detailCacheKey)
    const page = resourceCache.peek<ScheduleProjection>(scheduleCacheKey)
    if (detail?.kind !== 'value' || detail.stale || detail.refreshError || !matches(row, detail.data.request)
      || page?.kind !== 'value' || page.stale || page.data.state !== 'available') return null
    return detail.data.request
  }
  const hasCurrentTarget = (row: ScheduleRow, action: ScheduleDialog['kind']) => {
    const latest = currentTarget(row)
    if (!latest) return false
    if (action === 'delete') return isTerminalSchedule(latest.status)
    return (action === 'edit' || action === 'cancel') && scheduleRowChanges(latest)[action]
  }

  const openScheduleDialog = (dialog: ScheduleDialog) => {
    const current = authSession.peek()
    const removesHistory = dialog.kind === 'delete' || dialog.kind === 'prune'
    if (removesHistory ? !canAccessAdmin(current) : !canWriteWorkspaceContent(current)) return
    rememberPane()
    setScheduleActionError(null)
    setScheduleDialog(dialog)
  }

  const handleScheduleAction = async (args: Record<string, unknown>) => {
    if (scheduleDialog === null || busyAction !== null || !isEpochCurrent(epoch)) return
    const cur = authSession.peek()
    const { kind } = scheduleDialog
    const row = 'row' in scheduleDialog ? scheduleDialog.row : null
    const instance = row?.scheduleInstanceId
    const removesHistory = kind === 'delete' || kind === 'prune'
    if (removesHistory ? !canAccessAdmin(cur) : !canWriteWorkspaceContent(cur)) return
    if (row && !instance) return
    if (row && !hasCurrentTarget(row, kind)) {
      setScheduleActionError('예약 정보가 변경됐거나 갱신 중입니다. 목록에서 다시 확인해 주세요.')
      return
    }
    const startEpoch = epoch
    if (scheduleActionOwnerRef.current?.epoch === startEpoch) return
    const action = 'schedule-' + kind
    const owner = { epoch: startEpoch, action }
    scheduleActionOwnerRef.current = owner
    setBusyAction(action)
    setScheduleActionError(null)
    const ownsAction = () =>
      scheduleActionOwnerRef.current === owner && isEpochCurrent(startEpoch)
    let saved: Selection | null = null
    try {
      let message: string
      let tone: 'success' | 'info' | 'warning' = 'success'
      if (removesHistory) {
        let receipt: DashboardSchedulePruneResponse
        if (kind === 'delete') {
          if (!row || !instance) throw new Error('삭제할 예약을 다시 확인하세요.')
          receipt = await pruneSchedules({ kind: 'selected', scheduleId: row.scheduleId, instanceId: instance })
        } else {
          receipt = await pruneSchedules({ kind: 'all_terminal' })
        }
        const { pruned_count: count, pruned_wake_count: wakes } = receipt
        if (kind === 'delete' && count !== 1) throw new Error('삭제된 예약이 없습니다. 현재 이력을 다시 확인하세요.')
        message = count > 0
          ? `완료된 예약 ${count}건을 정리했습니다.` + (wakes ? ` 실행 기록 ${wakes}건도 삭제했습니다.` : '')
          : wakes ? `예약이 남아 있지 않은 실행 기록 ${wakes}건을 정리했습니다.` : '정리할 완료된 예약이 없습니다.'
      } else {
        const written = await writeSchedule(kind, row, args)
        if (!written.ok) throw new Error(written.error)
        const { scheduleId, scheduleInstanceId } = written.value
        if (kind !== 'cancel') saved = { scheduleId, scheduleInstanceId }
        message = scheduleWriteNotice(kind, written.value)
        tone = scheduleWriteTone(written.value)
      }
      if (!ownsAction()) return
      setScheduleDialog(null)
      pushShellToast(message, tone)
    } catch (err) {
      if (!ownsAction()) return
      setScheduleActionError(err instanceof Error ? err.message : String(err))
    } finally {
      try {
        if (isEpochCurrent(startEpoch)) resourceCache.invalidateTopic('schedules')
        if (ownsAction()) {
          if (saved) {
            select(saved)
            await loadSchedules('manual')
          } else {
            await refresh()
          }
        } else if (isEpochCurrent(startEpoch)) {
          lateScheduleWrites.value += 1
        }
      } finally {
        if (scheduleActionOwnerRef.current === owner) {
          scheduleActionOwnerRef.current = null
          setBusyAction((prev) => (prev === action ? null : prev))
        }
      }
    }
  }

  const mobile = isMobileViewport.value
  const createFace = createButtonFace(mobile, false, '새 예약')
  const readState = html`
    <${ReadState}
      reads=${[{
        label: '예약 목록',
        observation: scheduleObs,
        late: scheduleLate,
        problem: schedules?.state === 'unavailable' ? schedules.reason : null,
      }]}
      onReread=${refresh}
    />
  `

  const masterPane = html`
    <div className="wk-pane-col">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.schedules)}</h1>

      <div className="wk-filter-bar">
        <div className="list-head-row">
          <div className="wk-chips wk-schedule-switch" role="group" aria-label="예약 범위 필터">
            <button
              type="button"
              className="wk-chip"
              aria-pressed=${schedulesActiveOnly}
              onClick=${() => onNavigate(schedulesRoute({ ...scope, activeOnly: true }))}
            >
              활성만
            </button>
            <button
              type="button"
              className="wk-chip"
              aria-pressed=${!schedulesActiveOnly}
              onClick=${() => onNavigate(schedulesRoute({ ...scope, activeOnly: false }))}
            >
              전체 이력
            </button>
          </div>
          <select
            className="wk-select wk-schedule-keeper"
            aria-label="예약 대상 Keeper"
            value=${scheduleKeeper}
            onChange=${(e: SyntheticEvent) => onNavigate(schedulesRoute({ ...scope, keeper: (e.currentTarget as HTMLSelectElement).value }))}
          >
            <option value="">모든 대상</option>
            ${[...keeperTargets].sort().map(name => html`<option key=${name} value=${name}>${name}</option>`)}
          </select>
          <input
            ref=${searchInputRef}
            type="search"
            enterKeyHint="search"
            data-shortcut-search="true"
            data-testid="schedules-search"
            className="wk-input wk-filter-search"
            aria-label="예약 검색"
            placeholder="예약 검색"
            title="제목, ID, 대상, 주기, 상태에서 찾습니다"
            value=${searchQuery}
            onInput=${(e: SyntheticEvent) => setSearchQuery((e.currentTarget as HTMLInputElement).value)}
            onKeyDown=${handleSearchKeyDown}
          />
          ${normalizedSearch !== '' && html`
            <span className="mono tnum" data-testid="schedules-filter-count" aria-live="polite" aria-atomic="true" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', whiteSpace: 'nowrap' }}>
              ${filteredRows.length} / ${rows.length}
            </span>
          `}
          ${canWriteSchedules && html`
            <button type="button" className=${createFace.className} aria-label=${createFace.ariaLabel} disabled=${busyAction !== null}
              ...${scheduleDialogTrigger(() => openScheduleDialog({ kind: 'create' }))}>${createFace.content}</button>
          `}
        </div>
      </div>

      ${schedules?.state === 'available' && html`<${Fragment}>
        <${ScheduleScopeSummary} page=${schedules} />
        ${schedules.truncated && html`
          <div className="wk-notice wk-notice--warn wk-inset" role="note">
            예약 목록이 표시 제한으로 일부만 표시됩니다 (${schedules.rows.length} / ${schedules.totalCount}건).
          </div>
        `}
        <${VirtualList}
          scrollParent=${isPhoneOnItsSide.value}
          key=${scheduleUrl}
          items=${filteredRows}
          estimateSize=${104}
          height="100%"
          ariaLabel="예약 자동화 목록"
          keyboardNavigation=${true}
          getItemKey=${scheduleKey}
          selectedKey=${selectedSchedule ? scheduleKey(selectedSchedule) : null}
          empty=${schedulesCurrent && html`
            <div className="wk-detail-pad">
              <span className="dtable-absent">${normalizedSearch !== '' && rows.length > 0 && filteredRows.length === 0
                ? '검색 조건에 맞는 예약이 없습니다.'
                : schedules.totalCount > 0
                  ? '이 페이지에 표시할 예약이 없습니다. 이전 페이지를 확인해 주세요.'
                  : schedulesActiveOnly ? '활성 예약이 없습니다.' : '기록된 예약 이력이 없습니다.'}</span>
              ${normalizedSearch !== '' && rows.length > 0 && filteredRows.length === 0 && html`
                <div className="wk-actions wk-mt-1">
                  <button
                    type="button"
                    className="btn-ghost wk-btn-compact"
                    data-testid="schedules-search-clear"
                    onClick=${() => {
                      setSearchQuery('')
                      queueMicrotask(() => {
                        if (searchInputRef.current?.isConnected) searchInputRef.current.focus()
                      })
                    }}
                  >
                    검색어 지우기
                  </button>
                </div>
              `}
            </div>
          `}
          renderItem=${(s: ScheduleRow, index: number) => {
            const at = s.nextDueAt ?? s.dueAt
            const day = scheduleDate(at)
            const previous = filteredRows[index - 1]
            const previousDay = scheduleDate(previous?.nextDueAt ?? previous?.dueAt ?? null)
            const repeat = scheduleRepeatLabel(s)
            return html`
            ${day && day !== previousDay && html`<div className="wk-schedule-day tnum">${day}</div>`}
            <div className="wk-schedule-list-item">
              <button
                type="button"
                className="wk-schedule-row"
                data-opens-detail
                aria-current=${selectedSchedule !== null && matches(s, selectedSchedule)}
                onClick=${() => select({ scheduleId: s.scheduleId, scheduleInstanceId: s.scheduleInstanceId })}
              >
                <${ScheduleClock} at=${at} />
                <span className="wk-schedule-row-body">
                  <span className="wk-schedule-row-title" title=${s.summary ?? s.scheduleId}>${s.summary ?? s.scheduleId}</span>
                  <span className="wk-schedule-row-meta">
                    ${s.keeperName ? html`<${KeeperBadge} id=${s.keeperName} />` : s.target}
                    <${ScheduleBadge} label=${runStatus(s.lastWake, s.queueStatus)} />
                  </span>
                  ${repeat && html`<span className="wk-schedule-recurrence" title=${repeat}>${repeat}</span>`}
                </span>
                <${ScheduleBadge} label=${scheduleStatus(s.status)} />
              </button>
            </div>
          `}}
        />
      <//>`}
      ${readState}
      ${/* The finished schedules it clears are in this view, and clearing them stays with a wide screen. */
        !mobile && !schedulesActiveOnly && canPruneSchedules && html`
        <div className="wk-actions wk-inset">
          <button
            type="button"
            className="btn-ghost"
            data-testid="prune-schedules-btn"
            disabled=${busyAction !== null}
            ...${scheduleDialogTrigger(() => openScheduleDialog({ kind: 'prune' }))}
          >
            완료된 예약 정리
          </button>
        </div>
      `}
      ${(scheduleCursors.length > 1 || (schedules?.state === 'available' && schedules.nextCursor)) && html`
        <nav className="wk-inset wk-schedule-pager" aria-label="예약 원장 페이지">
          <button type="button" className="btn-ghost" disabled=${scheduleCursors.length < 2}
            onClick=${() => {
              select(null)
              setScheduleCursors(scheduleCursors.slice(0, -1))
            }}>이전 페이지</button>
          <span>${scheduleCursors.length}쪽</span>
          <button type="button" className="btn-ghost"
            disabled=${!schedulesCurrent || schedules?.state !== 'available' || !schedules.nextCursor}
            onClick=${() => {
              if (schedules?.state === 'available' && schedules.nextCursor !== null) {
                select(null)
                setScheduleCursors([...scheduleCursors, schedules.nextCursor])
              }
            }}>다음 페이지</button>
        </nav>
      `}
    </div>
  `

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
      if (isEditableTarget(event.target)) return
      if (hasOpenModalDialog()) return
      if (filteredRows.length === 0) return

      const currentIdx = selectedSchedule ? filteredRows.findIndex((s) => matches(s, selectedSchedule)) : -1
      const inList = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
      if (event.code === 'KeyJ' || (!inList && event.key === 'ArrowDown')) {
        event.preventDefault()
        const next = filteredRows[Math.min(filteredRows.length - 1, currentIdx + 1)]
        if (next) select({ scheduleId: next.scheduleId, scheduleInstanceId: next.scheduleInstanceId })
        return
      }
      if (event.code === 'KeyK' || (!inList && event.key === 'ArrowUp')) {
        event.preventDefault()
        const next = filteredRows[currentIdx <= 0 ? 0 : currentIdx - 1]
        if (next) select({ scheduleId: next.scheduleId, scheduleInstanceId: next.scheduleInstanceId })
        return
      }
      if (event.key === 'Home') {
        event.preventDefault()
        const first = filteredRows[0]
        if (first) select({ scheduleId: first.scheduleId, scheduleInstanceId: first.scheduleInstanceId })
        return
      }
      if (event.key === 'End') {
        event.preventDefault()
        const last = filteredRows[filteredRows.length - 1]
        if (last) select({ scheduleId: last.scheduleId, scheduleInstanceId: last.scheduleInstanceId })
        return
      }
      if (event.key === 'Enter' && selectedSchedule
        && !(event.target instanceof Element && event.target.closest('button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'))) {
        event.preventDefault()
        select(selectedSchedule)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [filteredRows, selectedSchedule, select])

  const scheduleViewRow = scheduleDetail?.request ?? selectedSchedule
  const actionsDisabled = busyAction !== null || !schedulesCurrent || !scheduleDetailCurrent || !detailInstance
  const scheduleActions = scheduleViewRow && scheduleDetail && (canWriteSchedules || canPruneSchedules) && html`
    <div className="wk-actions wk-schedule-actions">
      ${canWriteSchedules && scheduleRowChanges(scheduleViewRow).cancel && html`
        ${scheduleRowChanges(scheduleViewRow).edit && html`
          <button type="button" className="btn-ghost"
            disabled=${actionsDisabled}
            ...${scheduleDialogTrigger(() => openScheduleDialog({ kind: 'edit', row: scheduleViewRow }))}>수정</button>
        `}
        <button type="button" className="btn-ghost wk-schedule-destructive"
          disabled=${actionsDisabled}
          ...${scheduleDialogTrigger(() => openScheduleDialog({ kind: 'cancel', row: scheduleViewRow }))}>예약 취소</button>
      `}
      ${canPruneSchedules && isTerminalSchedule(scheduleViewRow.status) && html`
        <button type="button" className="btn-ghost wk-schedule-destructive"
          disabled=${actionsDisabled}
          ...${scheduleDialogTrigger(() => openScheduleDialog({ kind: 'delete', row: scheduleViewRow }))}>실행 기록 삭제</button>
      `}
    </div>
  `
  const detailReadState = html`
    <${ReadState}
      reads=${[{ label: '회차 원장', observation: scheduleDetailObs, late: scheduleDetailLate }]}
      onReread=${() => loadScheduleDetail('manual')}
    />
  `
  const detailPane = scheduleViewRow
    ? html`
        <div className="wk-detail-pad wk-schedule-detail">
          ${schedulesCurrent && !selectedSchedule && html`
            <p className="wk-notice wk-notice--info" role="status">현재 목록에 없는 예약의 상세를 보고 있습니다.</p>
          `}
          <${ScheduleOverview} row=${scheduleViewRow} detail=${scheduleDetailCurrent ? scheduleDetail : null} actions=${scheduleActions} />
          ${(scheduleViewRow.message !== null || scheduleViewRow.action !== undefined) && html`
            <button type="button" className="btn-ghost wk-schedule-payload-jump"
              onClick=${() => {
                schedulePayloadRef.current?.focus({ preventScroll: true })
                schedulePayloadRef.current?.scrollIntoView({ block: 'start' })
              }}>${scheduleViewRow.message !== null ? '예약 프롬프트로 이동' : '예약 Lane 작업으로 이동'}
            </button>
          `}
          <div className="wk-schedule-content">
            <div className="wk-schedule-history-region">
              ${detailInstance !== null && detailReadState}
              <${ScheduleRunHistory} key=${scheduleKey(scheduleViewRow)} row=${scheduleViewRow} detail=${scheduleDetail} />
            </div>
            <${SchedulePayload} row=${scheduleViewRow} panelRef=${schedulePayloadRef} />
          </div>
          ${canReadMember && scheduleDetail && scheduleViewRow.scheduleInstanceId && html`
            <${ScheduleNotesPanel} key=${JSON.stringify([epoch, scheduleViewRow.scheduleId, scheduleViewRow.scheduleInstanceId])}
              epoch=${epoch} scheduleId=${scheduleViewRow.scheduleId} instance=${scheduleViewRow.scheduleInstanceId}
              current=${schedulesCurrent && scheduleDetailCurrent} canWrite=${canWriteSchedules}
              targetStillCurrent=${() => currentTarget(scheduleViewRow) !== null} />
          `}
          ${!canWriteSchedules && html`<div className="wk-notice wk-notice--info" data-testid="schedule-mode-notice" role="status">${scheduleReadOnlyNotice(sharedReadOnly)}</div>`}
        </div>
      `
    : selection && html`
        <div className="wk-detail-pad">
          ${detailInstance === null ? html`<p role="alert">현재 페이지에서 이 예약을 확인할 수 없습니다.</p>` : detailReadState}
        </div>
      `

  return html`
    <div ref=${rootRef} className="wk-pane-grow">
      ${scheduleDialog
        && ((scheduleDialog.kind === 'delete' || scheduleDialog.kind === 'prune') ? canPruneSchedules : canWriteSchedules)
        && html`
        <${ScheduleActionDialog} dialog=${scheduleDialog} keepers=${[...keeperTargets].sort()}
          defaultKeeper=${scheduleKeeper} busy=${busyAction !== null} error=${scheduleActionError}
          onSubmit=${handleScheduleAction} onClose=${() => setScheduleDialog(null)} />
      `}
      <${MasterDetail}
        splitId="work-schedules"
        className="wk-schedule-split"
        master=${masterPane}
        detail=${detailPane}
        hasSelection=${target !== null}
        selectionKey=${detailInstance ?? detailId}
        linkedKey=${link?.scheduleInstanceId ?? null}
        masterLabel="예약 목록"
        detailLabel="예약 상세"
        emptyDetail=${html`<div className="wk-detail-pad"><span className="dtable-absent">항목을 선택하세요.</span></div>`}
      />
    </div>
  `
}
