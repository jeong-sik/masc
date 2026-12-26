/**
 * `⌘T` Queue & Context Read-Only Quick-Peek Content.
 *
 * Rendered inside the single shell-hosted `QuickPeekDrawer` (`[⤢]` wide expand).
 * Strictly read-only — links to `/work/inbox` or `/keepers` for actions.
 */

import { resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import { type ReactElement, useCallback, useEffect, useRef, useState } from 'react'
import { InlineSpinner } from '../components/common/inline-spinner'
import { MarkdownContent } from '../components/common/markdown-renderer'
import { graphql } from 'relay-runtime'
import { authSession, canAccessMemberWorkspace, canManageWorkspaceContent, isEpochCurrent, sessionEpoch } from '../core/auth'
import { extractObserverTopics, subscribeObserverFrames } from '../core/observer'
import { fetchRelayQuery } from '../core/relay-environment'
import { formatObserved, resourceCache } from '../core/resource-cache'
import type { ApiError } from '../core/transport'
import { ok, type Result } from '../lib/result'
import type { QueueContextOverlayShellQuery } from '../__generated__/QueueContextOverlayShellQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { readFailureMessage } from '../lib/read-failure'
import { formatTimestampKo } from '../lib/format-time'
import { navigate } from '../routes/router'
import {
  closeActiveOverlay,
  effectiveHitlSourceStatus,
  formatInboxPendingCount,
  inboxPendingCount,
  inboxUncheckedSources,
  pendingAddonAsks,
  pendingApprovals,
  pendingAsks,
  pendingGateApprovals,
  pendingGoalConfirmations,
  pendingVerifications,
  refreshPendingHitl,
  uncheckedHitlStatusLabel,
  type HitlSourceState,
} from './shell-state'
import { VerificationMeta } from './verification-meta'
import { ROUTE, inboxItemPath } from '../routes/paths'
import { addonAsks, addonAskKey } from '../api/addon-asks'
import { menuPath, openScreenLabel } from '../routes/screen-name'
import { addonAskKey } from '../workspaces/runtime/addon-asks-read'
import type { ScheduleRow } from '../workspaces/work/schedule-observation'
import { fetchScheduledAutomationPage } from '../workspaces/work/schedule-relay'
import { asFiniteNumber } from '../lib/json-coerce'

interface ShellQueueSummary {
  readonly keepers: number | null
  readonly tasks: number | null
  readonly agents: number | null
  readonly pendingApprovals: number
  readonly pendingAsks: number
}

interface QuickPeekSchedule {
  readonly id: string
  readonly summary: string
  readonly summaryIsProse: boolean
  readonly keeper: string | null
  readonly dueAt: string | null
  readonly status: string
}

const SHELL_CACHE_KEY = 'shell:queue-context'
const SCHEDULE_TOPICS = [
  'schedules',
  'schedule_store_changed',
  'scheduled_automation_changed',
  'scheduled_automation',
]

interface QuickPeekAvailableSchedules {
  readonly state: 'available'
  readonly rows: readonly QuickPeekSchedule[]
  readonly totalCount: number
  readonly truncated: boolean
  readonly observedAt: number
}

interface QuickPeekScheduleState {
  readonly epoch: number
  readonly sample: QuickPeekAvailableSchedules | null
  readonly loading: boolean
  readonly error: string | null
}

const queueContextOverlayShellQuery = graphql`
  query QueueContextOverlayShellQuery {
    dashboardShell {
      counts {
        keepers
        tasks
        agents
      }
    }
  }
`

async function fetchQueueContextShellSummary(
  signal: AbortSignal,
): Promise<Result<ShellQueueSummary, ApiError>> {
  const res = await fetchRelayQuery<QueueContextOverlayShellQuery>(
    queueContextOverlayShellQuery,
    {},
    { signal },
  )
  if (!res.ok) return res
  const counts = res.value.dashboardShell?.counts
  return ok({
    keepers: asFiniteNumber(counts?.keepers),
    tasks: asFiniteNumber(counts?.tasks),
    agents: asFiniteNumber(counts?.agents),
    pendingApprovals: pendingApprovals.peek().length,
    pendingAsks: pendingAsks.peek().length,
  })
}

const MAX_QPEEK_PREVIEW = 10
const MAX_SCHEDULE_PREVIEW = 5

function quickPeekScheduleFromRow(row: ScheduleRow): QuickPeekSchedule {
  const summary = row.summary
  const rawDue = row.nextDueAt ?? row.dueAt
  return {
    id: row.scheduleId,
    summary: summary ?? row.scheduleId,
    summaryIsProse: summary !== null
      && (row.payloadKind === 'masc.keeper_wake' || row.definition?.kind === 'keeper'),
    keeper: row.keeperName ?? row.target,
    dueAt: rawDue ? rawDue.replace(/\.000Z$/, 'Z') : null,
    status: typeof row.status === 'string' ? row.status : row.status?.raw ?? '미보고',
  }
}

export function QueueContextOverlayBody(): ReactElement {
  const session = authSession.value
  const canAccess = canAccessMemberWorkspace(session)
  const epoch = sessionEpoch.value
  const approvals = pendingApprovals.value
  const asks = pendingAsks.value
  const addonRead = addonAsks.value
  const invitations = canManageWorkspaceContent(session) && addonRead.kind === 'value' ? addonRead.data.asks : []
  const gates = pendingGateApprovals.value
  const goalConfirms = pendingGoalConfirmations.value
  const verifications = pendingVerifications.value
  const totalHitl = inboxPendingCount.value
  const sourceStatus = effectiveHitlSourceStatus.value
  const inboxUnchecked = inboxUncheckedSources.value
  const observed = resourceCache.observe<ShellQueueSummary>(SHELL_CACHE_KEY).value
  const [scheduleState, setScheduleState] = useState<QuickPeekScheduleState>(() => ({
    epoch,
    sample: null,
    loading: false,
    error: null,
  }))
  const scheduleAbortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      scheduleAbortRef.current?.abort()
      scheduleAbortRef.current = null
    }
  }, [])

  const currentScheduleState = scheduleState.epoch === epoch
    ? scheduleState
    : { epoch, sample: null, loading: false, error: null }
  const schedules = currentScheduleState.sample
  const schedulesLoading = currentScheduleState.loading
  const schedulesError = currentScheduleState.error
  const scheduleRows = schedules ? schedules.rows.slice(0, MAX_SCHEDULE_PREVIEW) : []
  const lastSchedules = schedules !== null && (schedulesLoading || schedulesError !== null)
  const scheduleCount = schedules
    ? `${schedules.totalCount}${lastSchedules ? ' · 마지막 확인' : ''}`
    : schedulesError ? '조회 실패' : '…'

  const sectionCountLabel = (count: number, st: HitlSourceState): string => {
    if (st.kind === 'ok') return String(count)
    const status = uncheckedHitlStatusLabel(st)
    return count > 0 ? `${count} · ${status}` : status
  }

  const loadSchedules = useCallback(async (targetEpoch: number) => {
    scheduleAbortRef.current?.abort()
    const ctrl = new AbortController()
    scheduleAbortRef.current = ctrl
    setScheduleState((cur) => ({
      epoch: targetEpoch,
      sample: cur.epoch === targetEpoch ? cur.sample : null,
      loading: true,
      error: cur.epoch === targetEpoch ? cur.error : null,
    }))
    const res = await fetchScheduledAutomationPage(
      { activeOnly: true, payloadTarget: null, cursor: null },
      { signal: ctrl.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
    )
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(targetEpoch)) return
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      setScheduleState((cur) => ({
        epoch: targetEpoch,
        sample: cur.epoch === targetEpoch ? cur.sample : null,
        loading: false,
        error: readFailureMessage(res.error),
      }))
      return
    }
    if (res.value.state === 'unavailable') {
      const reason = res.value.reason
      setScheduleState((cur) => ({
        epoch: targetEpoch,
        sample: cur.epoch === targetEpoch ? cur.sample : null,
        loading: false,
        error: reason,
      }))
      return
    }
    setScheduleState({
      epoch: targetEpoch,
      sample: {
        state: 'available',
        rows: res.value.rows.map(quickPeekScheduleFromRow),
        totalCount: res.value.totalCount,
        truncated: res.value.truncated,
        observedAt: Date.now(),
      },
      loading: false,
      error: null,
    })
  }, [])
  const loadSchedulesRef = useRef(loadSchedules)
  loadSchedulesRef.current = loadSchedules

  useEffect(() => {
    if (!canAccess) {
      scheduleAbortRef.current?.abort()
      scheduleAbortRef.current = null
      setScheduleState({ epoch, sample: null, loading: false, error: null })
      return
    }
    void resourceCache.fetch(
      SHELL_CACHE_KEY,
      (signal) => fetchQueueContextShellSummary(signal),
      { ttlMs: 10_000, topics: ['workspace_dataset_changed', 'keeper_heartbeat'], reason: 'mount' },
    )
    void loadSchedules(epoch)
    void refreshPendingHitl()
    return () => {
      scheduleAbortRef.current?.abort()
      scheduleAbortRef.current = null
    }
  }, [canAccess, epoch, loadSchedules])

  useEffect(() => {
    if (!canAccess) return
    let disposed = false
    let reloadQueued = false
    const unsub = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (!topics.some((t) => SCHEDULE_TOPICS.includes(t))) return
      if (reloadQueued) return
      reloadQueued = true
      queueMicrotask(() => {
        reloadQueued = false
        if (disposed || !mountedRef.current || !isEpochCurrent(epoch)) return
        void loadSchedulesRef.current(epoch)
      })
    })
    return () => {
      disposed = true
      unsub()
    }
  }, [canAccess, epoch])

  const formatMetric = (value: number | null | undefined): string => {
    if (observed.kind !== 'value') return formatObserved(observed)
    return value === null || value === undefined ? '미보고' : String(value)
  }

  return html`
    <div className="ap-qpeek-stack" data-testid="queue-context-overlay">
      ${!canAccess
        ? html`<p className="ap-muted">${session.kind === 'signed_in' && session.role === 'player'
            ? '플레이어 세션에서는 작업 공간 대기열과 컨텍스트 요약을 조회할 수 없습니다.'
            : '인증 후 활성 대기열과 컨텍스트 요약을 표시합니다.'}</p>`
        : html`
            <div className="ap-mini-kpis">
              <div className="ap-mini-kpi">
                <span className="ap-mini-kpi-k">Keepers</span>
                <strong className="ap-mini-kpi-v tnum">${formatMetric(observed.kind === 'value' ? observed.data.keepers : null)}</strong>
              </div>
              <div className="ap-mini-kpi">
                <span className="ap-mini-kpi-k">Task</span>
                <strong className="ap-mini-kpi-v tnum">${formatMetric(observed.kind === 'value' ? observed.data.tasks : null)}</strong>
              </div>
              <div className="ap-mini-kpi">
                <span className="ap-mini-kpi-k">승인 · 질문</span>
                <strong className="ap-mini-kpi-v tnum">
                  ${formatInboxPendingCount(totalHitl, inboxUnchecked.length > 0)}
                </strong>
                ${verifications.length > 0 && html`
                  <span className="ap-mini-kpi-sub tnum">검증 ${verifications.length}</span>
                `}
                ${sourceStatus.verification.kind !== 'ok' && html`
                  <span className="ap-mini-kpi-sub">
                    검증 ${uncheckedHitlStatusLabel(sourceStatus.verification)}
                  </span>
                `}
              </div>
              <div className="ap-mini-kpi">
                <span className="ap-mini-kpi-k">예약</span>
                <strong className="ap-mini-kpi-v tnum">
                  ${scheduleCount}
                </strong>
              </div>
            </div>

            <section className="ap-qpeek-section">
              <header className="ap-qpeek-section-head">
                <h3>도구 승인 대기 (${sectionCountLabel(approvals.length, sourceStatus.approvals)})</h3>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => { closeActiveOverlay(); navigate(ROUTE.workInbox) }}
                >
                  ${openScreenLabel(ROUTE.workInbox)}
                </button>
              </header>
              ${sourceStatus.approvals.kind === 'failed' && html`
                <p className="ap-error" role="alert">도구 승인 조회 실패: ${sourceStatus.approvals.message}</p>
              `}
              ${approvals.length === 0
                ? (sourceStatus.approvals.kind === 'ok'
                    ? html`<p className="ap-muted">대기 중인 도구 승인 요청이 없습니다.</p>`
                    : null)
                : html`
                    <ul className="ap-qpeek-list">
                      ${approvals.slice(0, MAX_QPEEK_PREVIEW).map((item) => html`
                        <li key=${item.approvalId} className="ap-qpeek-card" title=${`req=${item.approvalId} · rev=${item.revision}`}>
                          <div className="ap-qpeek-card-top">
                            <strong>${item.keeper}</strong>
                            <code className="mono">${item.tool || item.toolCallId}</code>
                          </div>
                          ${item.question && html`<${MarkdownContent} class="ap-qpeek-card-text" text=${item.question} />`}
                        </li>
                      `)}
                    </ul>
                    ${approvals.length > MAX_QPEEK_PREVIEW && html`
                      <p className="ap-muted">상위 ${MAX_QPEEK_PREVIEW}건 표시 (전체 ${approvals.length}건)</p>
                    `}
                  `}
            </section>

            ${invitations.length > 0 && html`
              <section className="ap-qpeek-section">
                <header className="ap-qpeek-section-head">
                  <h3>Add-on 질문 (${invitations.length})</h3>
                  <button type="button" className="btn-ghost" onClick=${() => { closeActiveOverlay(); navigate(ROUTE.workInbox) }}>
                    ${openScreenLabel(ROUTE.workInbox)}
                  </button>
                </header>
                <ul className="ap-qpeek-list">
                  ${invitations.slice(0, MAX_QPEEK_PREVIEW).map((ask) => html`
                    <li key=${addonAskKey(ask)} className="ap-qpeek-card">
                      <button type="button" className="btn-ghost"
                        onClick=${() => { closeActiveOverlay(); navigate(inboxItemPath('addon_ask', addonAskKey(ask))) }}>
                        ${ask.title} · ${ask.declaration_id} · ${ask.questions.length}개
                      </button>
                    </li>`)}
                </ul>
              </section>
            `}
            <section className="ap-qpeek-section">
              <header className="ap-qpeek-section-head">
                <h3>열린 Keeper 질문 (${sectionCountLabel(asks.length, sourceStatus.asks)})</h3>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => { closeActiveOverlay(); navigate(ROUTE.keepers) }}
                >
                  ${openScreenLabel(ROUTE.keepers)} →
                </button>
              </header>
              ${sourceStatus.asks.kind === 'failed' && html`
                <p className="ap-error" role="alert">Keeper 질문 조회 실패: ${sourceStatus.asks.message}</p>
              `}
              ${asks.length === 0
                ? (sourceStatus.asks.kind === 'ok'
                    ? html`<p className="ap-muted">대기 중인 Keeper 질문이 없습니다.</p>`
                    : null)
                : html`
                    <ul className="ap-qpeek-list">
                      ${asks.slice(0, MAX_QPEEK_PREVIEW).map((ask) => html`
                        <li key=${ask.askId} className="ap-qpeek-card" title=${ask.askId}>
                          <div className="ap-qpeek-card-top">
                            <strong>${ask.keeper}</strong>
                          </div>
                          <${MarkdownContent} class="ap-qpeek-card-text" text=${ask.prompt} />
                        </li>
                      `)}
                    </ul>
                    ${asks.length > MAX_QPEEK_PREVIEW && html`
                      <p className="ap-muted">상위 ${MAX_QPEEK_PREVIEW}건 표시 (전체 ${asks.length}건)</p>
                    `}
                  `}
            </section>

            ${(addonAsks.length > 0 || sourceStatus.addon_asks.kind !== 'ok') && html`
              <section className="ap-qpeek-section">
                <header className="ap-qpeek-section-head">
                  <h3>Open Add-on Asks (${sectionCountLabel(addonAsks.length, sourceStatus.addon_asks)})</h3>
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => { closeActiveOverlay(); navigate(ROUTE.workInbox) }}
                  >
                    ${openScreenLabel(ROUTE.workInbox)}
                  </button>
                </header>
                ${sourceStatus.addon_asks.kind === 'failed' && html`
                  <p className="ap-error" role="alert">Add-on 질문 조회 실패: ${sourceStatus.addon_asks.message}</p>
                `}
                ${addonAsks.length > 0 && html`
                  <ul className="ap-qpeek-list">
                    ${addonAsks.slice(0, MAX_QPEEK_PREVIEW).map((ask) => html`
                      <li key=${addonAskKey(ask)} className="ap-qpeek-card" title=${ask.ask_id}>
                        <div className="ap-qpeek-card-top">
                          <strong>${ask.title}</strong>
                        </div>
                        ${ask.questions[0] && html`<${MarkdownContent} class="ap-qpeek-card-text" text=${ask.questions[0].prompt} />`}
                      </li>
                    `)}
                  </ul>
                  ${addonAsks.length > MAX_QPEEK_PREVIEW && html`
                    <p className="ap-muted">상위 ${MAX_QPEEK_PREVIEW}건 표시 (전체 ${addonAsks.length}건)</p>
                  `}
                `}
              </section>
            `}

            ${(gates.length > 0 || sourceStatus.gate.kind !== 'ok') && html`
              <section className="ap-qpeek-section">
                <header className="ap-qpeek-section-head">
                  <h3>채널 Gate 승인 (${sectionCountLabel(gates.length, sourceStatus.gate)})</h3>
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => { closeActiveOverlay(); navigate(ROUTE.workInbox) }}
                  >
                    ${openScreenLabel(ROUTE.workInbox)}
                  </button>
                </header>
                ${sourceStatus.gate.kind === 'failed' && html`
                  <p className="ap-error" role="alert">채널 Gate 조회 실패: ${sourceStatus.gate.message}</p>
                `}
                ${gates.length > 0 && html`
                  <ul className="ap-qpeek-list">
                    ${gates.slice(0, MAX_QPEEK_PREVIEW).map((gate) => html`
                      <li key=${gate.id} className="ap-qpeek-card" title=${`phase=${gate.phase}`}>
                        <div className="ap-qpeek-card-top">
                          <strong>${gate.keeper}</strong>
                          <code className="mono">${gate.toolName}</code>
                        </div>
                        ${gate.waitingSec !== null && html`
                          <div className="ap-qpeek-card-meta tnum">
                            대기 ${Math.round(gate.waitingSec)}s
                          </div>
                        `}
                      </li>
                    `)}
                  </ul>
                  ${gates.length > MAX_QPEEK_PREVIEW && html`
                    <p className="ap-muted">상위 ${MAX_QPEEK_PREVIEW}건 표시 (전체 ${gates.length}건)</p>
                  `}
                `}
              </section>
            `}

            ${(goalConfirms.length > 0 || sourceStatus.planning.kind !== 'ok') && html`
              <section className="ap-qpeek-section">
                <header className="ap-qpeek-section-head">
                  <h3>Goal 완료 확인 (${sectionCountLabel(goalConfirms.length, sourceStatus.planning)})</h3>
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => { closeActiveOverlay(); navigate(ROUTE.workInbox) }}
                  >
                    ${openScreenLabel(ROUTE.workInbox)}
                  </button>
                </header>
                ${sourceStatus.planning.kind === 'failed' && html`
                  <p className="ap-error" role="alert">Goal 확인 대기열 조회 실패: ${sourceStatus.planning.message}</p>
                `}
                ${goalConfirms.length > 0 && html`
                  <ul className="ap-qpeek-list">
                    ${goalConfirms.slice(0, MAX_QPEEK_PREVIEW).map((goal) => html`
                      <li key=${goal.goalId} className="ap-qpeek-card">
                        <div className="ap-qpeek-card-top">
                          <strong>${goal.title}</strong>
                          <span className="mono ap-muted">${goal.goalId}</span>
                        </div>
                      </li>
                    `)}
                  </ul>
                  ${goalConfirms.length > MAX_QPEEK_PREVIEW && html`
                    <p className="ap-muted">상위 ${MAX_QPEEK_PREVIEW}건 표시 (전체 ${goalConfirms.length}건)</p>
                  `}
                `}
              </section>
            `}

            ${(verifications.length > 0 || sourceStatus.verification.kind !== 'ok') && html`
              <section className="ap-qpeek-section">
                <header className="ap-qpeek-section-head">
                  <h3>검증 대기 (${sectionCountLabel(verifications.length, sourceStatus.verification)})</h3>
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => { closeActiveOverlay(); navigate(ROUTE.workTasks) }}
                  >
                    ${openScreenLabel(ROUTE.workTasks)} →
                  </button>
                </header>
                ${sourceStatus.verification.kind === 'failed' && html`
                  <p className="ap-error" role="alert">검증 대기열 조회 실패 · ${sourceStatus.verification.message}</p>
                  ${verifications.length > 0 && html`<p className="ap-muted">마지막으로 읽은 검증 대기열을 표시합니다.</p>`}
                `}
                ${(sourceStatus.verification.kind === 'partial' || sourceStatus.verification.kind === 'recovered') && html`
                  <p className="ap-muted" role="status">${sourceStatus.verification.message}</p>
                `}
                ${verifications.length > 0 && html`
                  <ul className="ap-qpeek-list">
                    ${verifications.slice(0, MAX_QPEEK_PREVIEW).map((v) => html`
                      <li key=${v.requestId} className="ap-qpeek-card">
                        <div className="ap-qpeek-card-top">
                          <strong>${v.title}</strong>
                          <span className="mono ap-muted">${v.taskId}</span>
                        </div>
                        <${VerificationMeta} item=${v} />
                      </li>
                    `)}
                  </ul>
                  ${verifications.length > MAX_QPEEK_PREVIEW && html`
                    <p className="ap-muted">조회한 ${verifications.length}건 중 ${MAX_QPEEK_PREVIEW}건 표시</p>
                  `}
                `}
              </section>
            `}

            <section className="ap-qpeek-section">
              <header className="ap-qpeek-section-head">
                <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', minWidth: 0 }}>
                  <h3>Upcoming Schedules (<span className="tnum">${scheduleCount}</span>)</h3>
                  ${schedulesLoading && schedules && html`
                    <span className="ap-muted" role="status" style=${{ fontSize: 'var(--fs-11)', display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
                      <${InlineSpinner} size="xs" /> 예약 갱신 중…
                    </span>
                  `}
                  ${!schedulesLoading && schedules && lastSchedules && html`
                    <span className="ap-muted tnum" style=${{ fontSize: 'var(--fs-11)' }}>
                      마지막 확인 · <time dateTime=${new Date(schedules.observedAt).toISOString()}>
                        ${formatTimestampKo(schedules.observedAt / 1000)}
                      </time>
                    </span>
                  `}
                </div>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => { closeActiveOverlay(); navigate(ROUTE.workSchedules) }}
                >
                  예약 열기 →
                </button>
              </header>
              ${schedulesLoading && !schedules && html`
                <p className="ap-muted" role="status">
                  <${InlineSpinner} /> 예약 불러오는 중…
                </p>
              `}
              ${schedulesError && html`<p className="ap-error" role="alert">예약 조회 실패 · ${schedulesError}</p>`}
              ${!schedules && !schedulesLoading && !schedulesError && html`
                <p className="ap-muted">예약 조회 대기 중</p>
              `}
              ${schedules && schedules.totalCount === 0 && html`
                <p className="ap-muted">${lastSchedules ? '마지막 조회에 활성 예약이 없었습니다.' : '활성 예약 자동화가 없습니다.'}</p>
              `}
              ${scheduleRows.length > 0 && html`
                <ul className="ap-qpeek-list">
                  ${scheduleRows.map((s) => html`
                    <li key=${s.id} className="ap-qpeek-card">
                      <div className="ap-qpeek-card-top">
                        <strong>${s.keeper ?? s.id}</strong>
                        <span className="mono ap-muted">${s.status}</span>
                      </div>
                      ${s.summaryIsProse
                        ? html`<${MarkdownContent} class="ap-qpeek-card-text" text=${s.summary} />`
                        : html`<p className="ap-qpeek-card-text">${s.summary}</p>`}
                      ${s.dueAt && html`<div className="ap-qpeek-card-meta mono">due=${s.dueAt}</div>`}
                    </li>
                  `)}
                </ul>
              `}
              ${schedules && (schedules.truncated || scheduleRows.length < schedules.totalCount) && html`
                <p className="ap-muted">표시 제한으로 일부 예약만 표시됩니다. 전체 목록은 「${resolveCopy(menuPath(ROUTE.workSchedules))}」에서 확인하세요.</p>
              `}
            </section>
          `}
    </div>
  `
}
