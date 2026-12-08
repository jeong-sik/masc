// How Tasks went round the submit–verdict loop over the page's time window.
//
// The server measures it from the task event log each time it is asked
// (GraphQL Query.taskLoop). This module loads and renders that answer via
// strict Relay 21 Client Hooks (`loadQuery` + `usePreloadedQuery` + nested
// `useFragment` data masking + non-suspending `fetchQuery` refresh).

import {
  Component,
  Suspense,
  startTransition,
  useCallback,
  useEffect,
  useRef,
  useState,
  type MutableRefObject,
  type ReactNode,
} from 'react'
import {
  RelayEnvironmentProvider,
  loadQuery,
  useFragment,
  usePreloadedQuery,
  type PreloadedQuery,
} from 'react-relay'
import { fetchQuery, graphql, type Environment } from 'relay-runtime'
import { html } from '../../lib/html'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { getRelayEnvironment } from '../../core/relay-environment'
import type { TimeWindow } from '../../core/time-window'
import { formatDuration } from '../../lib/format-time'
import { isRecord } from '../../lib/type-guards'
import { tasksRouteForFilter } from '../../routes/work-tasks-view'
import type {
  pulseTaskLoopQuery,
  TaskLoopWindow,
} from '../../__generated__/pulseTaskLoopQuery.graphql'
import type { pulseTaskLoopResult_result$key } from '../../__generated__/pulseTaskLoopResult_result.graphql'
import type { pulseTaskLoopPrimary_snapshot$key } from '../../__generated__/pulseTaskLoopPrimary_snapshot.graphql'
import type { pulseTaskLoopDetails_snapshot$key } from '../../__generated__/pulseTaskLoopDetails_snapshot.graphql'

const pulseTaskLoopQueryNode = graphql`
  query pulseTaskLoopQuery($window: TaskLoopWindow!) {
    taskLoop(window: $window) {
      ...pulseTaskLoopResult_result
    }
  }
`

const pulseTaskLoopResultFragment = graphql`
  fragment pulseTaskLoopResult_result on TaskLoopResult {
    __typename
    ... on TaskLoopSnapshot {
      windowDays
      generatedAt
      windowStart
      windowEnd
      approved
      rejected
      unreadableRows
      ...pulseTaskLoopPrimary_snapshot @alias(as: "primary")
      ...pulseTaskLoopDetails_snapshot @alias(as: "details")
    }
    ... on TaskLoopUnreadable {
      windowDays
      generatedAt
      error
    }
  }
`

const pulseTaskLoopPrimaryFragment = graphql`
  fragment pulseTaskLoopPrimary_snapshot on TaskLoopSnapshot {
    approved
    rejected
    submitToVerdict {
      samples
      p50Seconds
      p90Seconds
    }
  }
`

const pulseTaskLoopDetailsFragment = graphql`
  fragment pulseTaskLoopDetails_snapshot on TaskLoopSnapshot {
    verdictsWithoutSubmission
    unreadableRows
    rejectionToNextMove {
      samples
      p50Seconds
      p90Seconds
    }
    rejectionToResubmission {
      samples
      p50Seconds
      p90Seconds
    }
    afterRejection {
      resubmitted
      released
      cancelled
      completed
      unanswered
    }
  }
`

export interface TaskLoopDurations {
  readonly samples: number
  readonly p50S: number
  readonly p90S: number
}

/** What became of the window's rejections, by the next move of each Task. */
export interface TaskLoopAfterRejection {
  readonly resubmitted: number
  readonly released: number
  readonly cancelled: number
  readonly completed: number
  readonly unanswered: number
}

export interface TaskLoopReading {
  readonly windowDays: number
  readonly approved: number
  readonly rejected: number
  readonly submitToVerdict: TaskLoopDurations | null
  /** Verdicts whose submission is older than the days read: counted, not timed. */
  readonly verdictsWithoutSubmission: number
  readonly rejectionToNextMove: TaskLoopDurations | null
  readonly rejectionToResubmission: TaskLoopDurations | null
  readonly afterRejection: TaskLoopAfterRejection
  /** Rows of the event log that did not read and took no part. */
  readonly unreadableRows: number
}

/** Maps the page's time window to the closed GraphQL TaskLoopWindow enum. */
export function taskLoopWindowOf(win: TimeWindow): TaskLoopWindow {
  switch (win) {
    case '24h':
      return 'DAY'
    case '7d':
      return 'WEEK'
    case '30d':
      return 'MONTH'
  }
}

const preloadedTaskLoopByEnvironment = new WeakMap<
  Environment,
  Map<TaskLoopWindow, PreloadedQuery<pulseTaskLoopQuery>>
>()

/**
 * Starts (or reuses) the Relay `loadQuery` for `Query.taskLoop(window)` on the
 * active epoch's `Environment`. Keyed by `(Environment, TaskLoopWindow)` in a
 * `WeakMap` so `sessionEpoch` changes and `resetRelayEnvironmentForTest()` drop
 * stale references cleanly.
 */
export function preloadPulseTaskLoop(
  win: TimeWindow,
  environment: Environment = getRelayEnvironment(),
  options: { readonly force?: boolean } = {},
): PreloadedQuery<pulseTaskLoopQuery> {
  const gqlWindow = taskLoopWindowOf(win)
  let byWindow = preloadedTaskLoopByEnvironment.get(environment)
  if (!byWindow) {
    byWindow = new Map()
    preloadedTaskLoopByEnvironment.set(environment, byWindow)
  }
  const existing = byWindow.get(gqlWindow)
  if (!options.force && existing && !existing.isDisposed) {
    return existing
  }
  if (existing && !existing.isDisposed) {
    existing.dispose()
  }
  const next = loadQuery<pulseTaskLoopQuery>(
    environment,
    pulseTaskLoopQueryNode,
    { window: gqlWindow },
    {
      fetchPolicy: 'network-only',
      networkCacheConfig: {
        metadata: { timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      },
    },
  )
  byWindow.set(gqlWindow, next)
  return next
}

export function disposePreloadedPulseTaskLoop(
  win?: TimeWindow,
  environment: Environment = getRelayEnvironment(),
): void {
  const byWindow = preloadedTaskLoopByEnvironment.get(environment)
  if (!byWindow) return
  if (win !== undefined) {
    const gqlWindow = taskLoopWindowOf(win)
    const existing = byWindow.get(gqlWindow)
    if (existing) {
      byWindow.delete(gqlWindow)
      if (!existing.isDisposed) existing.dispose()
    }
    return
  }
  for (const ref of byWindow.values()) {
    if (!ref.isDisposed) ref.dispose()
  }
  byWindow.clear()
  preloadedTaskLoopByEnvironment.delete(environment)
}

function count(raw: Record<string, unknown>, key: string): number {
  const value = raw[key]
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    throw new Error(`검증 루프 응답의 ${key} 값을 읽을 수 없습니다.`)
  }
  return value
}

function seconds(raw: Record<string, unknown>, key: string): number {
  const value = raw[key]
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
    throw new Error(`검증 루프 응답의 ${key} 값을 읽을 수 없습니다.`)
  }
  return value
}

function durations(raw: Record<string, unknown>, key: string): TaskLoopDurations | null {
  const value = raw[key]
  if (value === null) return null
  if (!isRecord(value)) throw new Error(`검증 루프 응답의 ${key} 값을 읽을 수 없습니다.`)
  return {
    samples: count(value, 'samples'),
    p50S: seconds(value, 'p50Seconds'),
    p90S: seconds(value, 'p90Seconds'),
  }
}

/**
 * Projects a Relay `TaskLoopResult` union payload into a validated reading.
 * `TaskLoopUnreadable` throws with the server's reason so an unread event log
 * always surfaces as a failed read, never as a loop of zeros.
 */
export function mapRelayTaskLoop(raw: unknown): TaskLoopReading {
  if (!isRecord(raw)) throw new Error('검증 루프 응답 형식이 잘못되었습니다.')
  if (raw.__typename === 'TaskLoopUnreadable') {
    const reason = typeof raw.error === 'string' && raw.error !== '' ? raw.error : '이유 없음'
    throw new Error(`이벤트 기록을 읽지 못했습니다: ${reason}`)
  }
  if (raw.__typename !== 'TaskLoopSnapshot') {
    throw new Error('검증 루프 응답의 __typename 값을 확인할 수 없습니다.')
  }
  const after = raw.afterRejection
  if (!isRecord(after)) throw new Error('검증 루프 응답에 afterRejection 이 없습니다.')
  return {
    windowDays: count(raw, 'windowDays'),
    approved: count(raw, 'approved'),
    rejected: count(raw, 'rejected'),
    submitToVerdict: durations(raw, 'submitToVerdict'),
    verdictsWithoutSubmission: count(raw, 'verdictsWithoutSubmission'),
    rejectionToNextMove: durations(raw, 'rejectionToNextMove'),
    rejectionToResubmission: durations(raw, 'rejectionToResubmission'),
    afterRejection: {
      resubmitted: count(after, 'resubmitted'),
      released: count(after, 'released'),
      cancelled: count(after, 'cancelled'),
      completed: count(after, 'completed'),
      unanswered: count(after, 'unanswered'),
    },
    unreadableRows: count(raw, 'unreadableRows'),
  }
}

export interface TaskLoopRow {
  readonly id: 'verdicts' | 'submit_to_verdict' | 'rejection_to_next_move' | 'rejection_to_resubmission' | 'after_rejection'
  readonly label: string
  readonly value: string
}

const PERCENT = 100
const NOT_MEASURED = '—'

function durationsText(measured: TaskLoopDurations | null): string {
  if (measured === null) return NOT_MEASURED
  return `p50 ${formatDuration(measured.p50S)} · p90 ${formatDuration(measured.p90S)} (${measured.samples}건)`
}

/** Whether the window holds no verdict. A rejection is a verdict, so a window
 *  with nothing to follow up is one with no verdict at all. */
export function taskLoopIsEmpty(reading: Pick<TaskLoopReading, 'approved' | 'rejected'>): boolean {
  return reading.approved + reading.rejected === 0
}

export function buildTaskLoopRows(reading: TaskLoopReading): readonly TaskLoopRow[] {
  const verdicts = reading.approved + reading.rejected
  const rejectedShare = verdicts > 0 ? ` (반려 ${Math.round((reading.rejected / verdicts) * PERCENT)}%)` : ''
  const after = reading.afterRejection
  return [
    { id: 'verdicts', label: '판정', value: `승인 ${reading.approved} · 반려 ${reading.rejected}${rejectedShare}` },
    { id: 'submit_to_verdict', label: '제출 → 판정', value: durationsText(reading.submitToVerdict) },
    { id: 'rejection_to_next_move', label: '반려 → 다음 움직임', value: durationsText(reading.rejectionToNextMove) },
    { id: 'rejection_to_resubmission', label: '반려 → 재제출', value: durationsText(reading.rejectionToResubmission) },
    {
      id: 'after_rejection',
      label: '반려 뒤',
      value: `재제출 ${after.resubmitted} · 놓음 ${after.released} · 취소 ${after.cancelled} · 완료 ${after.completed} · 답 없음 ${after.unanswered}`,
    },
  ]
}

/** What the rows leave out, said in a sentence each. */
export function taskLoopNotes(reading: Pick<TaskLoopReading, 'afterRejection' | 'verdictsWithoutSubmission' | 'unreadableRows'>): readonly string[] {
  const notes: string[] = []
  // The waits are measured from rejections that were moved on from. One nobody
  // has answered yet has no wait to measure, however long it has sat.
  if (reading.afterRejection.unanswered > 0) {
    notes.push(`아직 답 없는 반려 ${reading.afterRejection.unanswered}건은 위 시간에 들어 있지 않습니다.`)
  }
  if (reading.verdictsWithoutSubmission > 0) {
    notes.push(`판정 ${reading.verdictsWithoutSubmission}건은 제출 기록이 이 기간보다 앞이라 시간을 재지 못했습니다.`)
  }
  if (reading.unreadableRows > 0) {
    notes.push(`이벤트 ${reading.unreadableRows}줄을 읽지 못해 빠졌습니다.`)
  }
  return notes
}

interface PulseTaskLoopErrorBoundaryProps {
  readonly onError: (reason: string) => void
  readonly children: ReactNode
}

interface PulseTaskLoopErrorBoundaryState {
  readonly errorReason: string | null
}

class PulseTaskLoopErrorBoundary extends Component<
  PulseTaskLoopErrorBoundaryProps,
  PulseTaskLoopErrorBoundaryState
> {
  override state: PulseTaskLoopErrorBoundaryState = { errorReason: null }

  static getDerivedStateFromError(error: unknown): PulseTaskLoopErrorBoundaryState {
    const reason = error instanceof Error && error.message.trim().length > 0
      ? error.message
      : '검증 루프 조회 실패'
    return { errorReason: reason }
  }

  override componentDidCatch(error: unknown) {
    const reason = error instanceof Error && error.message.trim().length > 0
      ? error.message
      : '검증 루프 조회 실패'
    this.props.onError(reason)
  }

  override render() {
    if (this.state.errorReason !== null) {
      return html`
        <div className="ap-error" role="alert" data-testid="pulse-task-loop-error">
          검증 루프 조회 실패: ${this.state.errorReason}
        </div>
      `
    }
    return this.props.children
  }
}

function PulseTaskLoopPrimary(props: {
  readonly snapshotRef: pulseTaskLoopPrimary_snapshot$key
}) {
  const data = useFragment(pulseTaskLoopPrimaryFragment, props.snapshotRef)
  const approved = count(data as unknown as Record<string, unknown>, 'approved')
  const rejected = count(data as unknown as Record<string, unknown>, 'rejected')
  const submitToVerdict = durations(data as unknown as Record<string, unknown>, 'submitToVerdict')
  const verdicts = approved + rejected
  const rejectedShare = verdicts > 0 ? ` (반려 ${Math.round((rejected / verdicts) * PERCENT)}%)` : ''
  const primaryRows: readonly TaskLoopRow[] = [
    { id: 'verdicts', label: '판정', value: `승인 ${approved} · 반려 ${rejected}${rejectedShare}` },
    { id: 'submit_to_verdict', label: '제출 → 판정', value: durationsText(submitToVerdict) },
  ]
  return html`
    <div className="pulse-kv-grid" data-testid="pulse-task-loop-primary">
      ${primaryRows.map((row) => html`
        <div className="pulse-kv" key=${row.id} data-loop-row=${row.id}>
          <span className="pulse-kv-k">${row.label}</span>
          <span className="pulse-kv-v">${row.value}</span>
        </div>
      `)}
    </div>
  `
}

function PulseTaskLoopDetails(props: {
  readonly snapshotRef: pulseTaskLoopDetails_snapshot$key
  readonly unreadableNote: string | null
}) {
  const data = useFragment(pulseTaskLoopDetailsFragment, props.snapshotRef)
  const raw = data as unknown as Record<string, unknown>
  const afterRaw = raw.afterRejection
  if (!isRecord(afterRaw)) throw new Error('검증 루프 응답에 afterRejection 이 없습니다.')
  const after: TaskLoopAfterRejection = {
    resubmitted: count(afterRaw, 'resubmitted'),
    released: count(afterRaw, 'released'),
    cancelled: count(afterRaw, 'cancelled'),
    completed: count(afterRaw, 'completed'),
    unanswered: count(afterRaw, 'unanswered'),
  }
  const rejectionToNextMove = durations(raw, 'rejectionToNextMove')
  const rejectionToResubmission = durations(raw, 'rejectionToResubmission')
  const verdictsWithoutSubmission = count(raw, 'verdictsWithoutSubmission')
  const unreadableRows = count(raw, 'unreadableRows')

  const detailRows: readonly TaskLoopRow[] = [
    { id: 'rejection_to_next_move', label: '반려 → 다음 움직임', value: durationsText(rejectionToNextMove) },
    { id: 'rejection_to_resubmission', label: '반려 → 재제출', value: durationsText(rejectionToResubmission) },
    {
      id: 'after_rejection',
      label: '반려 뒤',
      value: `재제출 ${after.resubmitted} · 놓음 ${after.released} · 취소 ${after.cancelled} · 완료 ${after.completed} · 답 없음 ${after.unanswered}`,
    },
  ]
  const detailNotes = taskLoopNotes({
    afterRejection: after,
    verdictsWithoutSubmission,
    unreadableRows,
  }).filter((note) => note !== props.unreadableNote)

  return html`
    <details className="ap-disclosure" data-testid="pulse-task-loop-details">
      <summary className="ap-disclosure-trigger">
        <span>반려·참고 상세${detailNotes.length > 0 ? ` (${detailNotes.length})` : ''}</span>
        <span aria-hidden="true">▸</span>
      </summary>
      <div className="ap-disclosure-body">
        <div className="pulse-kv-grid">
          ${detailRows.map((row) => html`
            <div className="pulse-kv" key=${row.id} data-loop-row=${row.id}>
              <span className="pulse-kv-k">${row.label}</span>
              <span className="pulse-kv-v">${row.value}</span>
            </div>
          `)}
        </div>
        ${detailNotes.map((note) => html`
          <div className="pulse-empty" data-loop-note key=${note}>${note}</div>
        `)}
      </div>
    </details>
  `
}

function PulseTaskLoopResultBody(props: {
  readonly resultRef: pulseTaskLoopResult_result$key
  readonly refreshError: string | null
}) {
  const result = useFragment(pulseTaskLoopResultFragment, props.resultRef)

  if (result.__typename === 'TaskLoopUnreadable') {
    const reason = typeof result.error === 'string' && result.error !== '' ? result.error : '이유 없음'
    throw new Error(`이벤트 기록을 읽지 못했습니다: ${reason}`)
  }
  if (result.__typename !== 'TaskLoopSnapshot') {
    throw new Error('검증 루프 응답의 __typename 값을 확인할 수 없습니다.')
  }

  const raw = result as unknown as Record<string, unknown>
  const approved = count(raw, 'approved')
  const rejected = count(raw, 'rejected')
  const unreadableRows = count(raw, 'unreadableRows')
  const unreadableNote = unreadableRows > 0
    ? `이벤트 ${unreadableRows}줄을 읽지 못해 빠졌습니다.`
    : null

  if (taskLoopIsEmpty({ approved, rejected })) {
    return html`
      ${props.refreshError !== null && html`
        <div className="ap-error" role="status" data-testid="pulse-task-loop-refresh-error">
          검증 루프 새로고침 실패: ${props.refreshError}
        </div>
      `}
      <div className="pulse-empty" data-testid="pulse-task-loop-empty">판정 기록 없음</div>
      ${unreadableNote !== null && html`
        <div className="ap-error sev-warn" role="status" data-loop-note data-testid="pulse-task-loop-unreadable">
          ${unreadableNote}
        </div>
      `}
    `
  }

  if (!result.primary || !result.details) {
    throw new Error('검증 루프 스냅샷 fragment 참조가 없습니다.')
  }

  return html`
    ${props.refreshError !== null && html`
      <div className="ap-error" role="status" data-testid="pulse-task-loop-refresh-error">
        검증 루프 새로고침 실패: ${props.refreshError}
      </div>
    `}
    <${PulseTaskLoopPrimary} snapshotRef=${result.primary} />
    ${unreadableNote !== null && html`
      <div className="ap-error sev-warn" role="status" data-loop-note data-testid="pulse-task-loop-unreadable">
        ${unreadableNote}
      </div>
    `}
    <${PulseTaskLoopDetails} snapshotRef=${result.details} unreadableNote=${unreadableNote} />
  `
}

function PulseTaskLoopReader(props: {
  readonly queryRef: PreloadedQuery<pulseTaskLoopQuery>
  readonly refreshError: string | null
  readonly onAnswered: (queryRef: PreloadedQuery<pulseTaskLoopQuery>) => void
}) {
  const data = usePreloadedQuery<pulseTaskLoopQuery>(pulseTaskLoopQueryNode, props.queryRef)
  const { onAnswered, queryRef } = props
  // Keyed on the read, not on its value: an answer equal to the previous one
  // leaves the fragment data unchanged, and the read has still finished.
  useEffect(() => {
    onAnswered(queryRef)
  }, [onAnswered, queryRef])
  return html`
    <${PulseTaskLoopResultBody}
      resultRef=${data.taskLoop}
      refreshError=${props.refreshError}
    />
  `
}

function PulseTaskLoopLoadingFallback() {
  return html`
    <div className="pulse-empty" data-testid="pulse-task-loop-loading">불러오는 중…</div>
  `
}

export type PulseTaskLoopRefreshMode = 'manual' | 'observer'

export function PulseTaskLoopCard(props: {
  readonly win: TimeWindow
  readonly onNavigate: (path: string) => void
  readonly refreshHandleRef?: MutableRefObject<((mode?: PulseTaskLoopRefreshMode) => void) | null>
}) {
  const { win, onNavigate, refreshHandleRef } = props
  const epoch = sessionEpoch.value
  const canReadMember = canAccessMemberWorkspace(authSession.value)
  const env = getRelayEnvironment()
  const gqlWindow = taskLoopWindowOf(win)

  const [refreshState, setRefreshState] = useState<{
    readonly env: Environment
    readonly refreshing: boolean
    readonly error: string | null
  }>(() => ({ env, refreshing: false, error: null }))
  const [boundaryVersion, setBoundaryVersion] = useState(0)
  const [activeQuery, setActiveQuery] = useState<{
    readonly env: Environment
    readonly window: TaskLoopWindow
    readonly win: TimeWindow
    readonly ref: PreloadedQuery<pulseTaskLoopQuery>
  } | null>(() => {
    if (!canReadMember) return null
    const existing = preloadedTaskLoopByEnvironment.get(env)?.get(gqlWindow)
    return existing && !existing.isDisposed ? { env, window: gqlWindow, win, ref: existing } : null
  })

  const mountedRef = useRef(true)
  const refreshSubRef = useRef<{ unsubscribe: () => void } | null>(null)
  const refreshingRef = useRef(false)
  // The read that has answered or failed. While the current read differs from
  // it, that read is still in flight.
  const settledQueryRef = useRef<PreloadedQuery<pulseTaskLoopQuery> | null>(null)
  const pendingRefreshRef = useRef(false)
  const boundaryFailedRef = useRef(false)
  const currentQueryRef = useRef<PreloadedQuery<pulseTaskLoopQuery> | null>(
    activeQuery?.ref ?? null,
  )
  const currentWindowRef = useRef<TaskLoopWindow | null>(activeQuery?.window ?? null)
  const committedQueryRef = useRef<{
    readonly env: Environment
    readonly window: TaskLoopWindow
    readonly ref: PreloadedQuery<pulseTaskLoopQuery>
  } | null>(null)

  const effectiveRefreshError = refreshState.env === env ? refreshState.error : null
  const displayedWin: TimeWindow = activeQuery && activeQuery.env === env ? activeQuery.win : win

  const effectiveQueryRef: PreloadedQuery<pulseTaskLoopQuery> | null = (() => {
    if (!canReadMember) return null
    if (activeQuery && activeQuery.env === env && !activeQuery.ref.isDisposed) {
      return activeQuery.ref
    }
    const existing = preloadedTaskLoopByEnvironment.get(env)?.get(gqlWindow)
    return existing && !existing.isDisposed ? existing : null
  })()

  // Post-commit cleanup: dispose the previous window's PreloadedQuery only after
  // startTransition finishes committing the new window so returning to an earlier
  // window (e.g. 24h -> 7d -> 24h) always triggers a fresh network-only fetch.
  useEffect(() => {
    const prev = committedQueryRef.current
    committedQueryRef.current = activeQuery
    if (prev && prev.ref !== activeQuery?.ref) {
      const byWindow = preloadedTaskLoopByEnvironment.get(prev.env)
      if (byWindow?.get(prev.window) === prev.ref) {
        byWindow.delete(prev.window)
      }
      if (!prev.ref.isDisposed) {
        prev.ref.dispose()
      }
    }
  }, [activeQuery])

  useEffect(() => {
    const recoveringFromError = boundaryFailedRef.current
    if (recoveringFromError) {
      boundaryFailedRef.current = false
      setBoundaryVersion((v) => v + 1)
    }
    refreshingRef.current = false
    pendingRefreshRef.current = false
    setRefreshState({ env, refreshing: false, error: null })
    if (!canReadMember) {
      currentQueryRef.current = null
      currentWindowRef.current = null
      setActiveQuery(null)
      return
    }
    const prevRef = currentQueryRef.current
    const prevWindow = currentWindowRef.current
    const switchingWindow = prevRef !== null && prevWindow !== null && prevWindow !== gqlWindow
    const existing = preloadedTaskLoopByEnvironment.get(env)?.get(gqlWindow)
    const nextRef = !switchingWindow && existing && !existing.isDisposed
      ? existing
      : preloadPulseTaskLoop(win, env, { force: switchingWindow })
    currentQueryRef.current = nextRef
    currentWindowRef.current = gqlWindow
    if (!recoveringFromError && prevRef !== null && prevRef !== nextRef && !prevRef.isDisposed) {
      // Smooth window switch: keep previous rows visible until the new window resolves.
      startTransition(() => {
        setActiveQuery({ env, window: gqlWindow, win, ref: nextRef })
      })
    } else {
      setActiveQuery({ env, window: gqlWindow, win, ref: nextRef })
    }
    return () => {
      refreshSubRef.current?.unsubscribe()
      refreshSubRef.current = null
      refreshingRef.current = false
      pendingRefreshRef.current = false
    }
  }, [env, win, gqlWindow, canReadMember])

  useEffect(() => {
    mountedRef.current = true
    boundaryFailedRef.current = false
    return () => {
      mountedRef.current = false
      refreshingRef.current = false
      pendingRefreshRef.current = false
      refreshSubRef.current?.unsubscribe()
      refreshSubRef.current = null
      disposePreloadedPulseTaskLoop(undefined, env)
      const current = currentQueryRef.current
      currentQueryRef.current = null
      currentWindowRef.current = null
      if (current && !current.isDisposed) {
        current.dispose()
      }
      const committed = committedQueryRef.current
      committedQueryRef.current = null
      if (committed && !committed.ref.isDisposed) {
        committed.ref.dispose()
      }
    }
  }, [env])

  const startRefreshFetch = useCallback((targetEnv: Environment, targetWindow: TaskLoopWindow) => {
    refreshSubRef.current?.unsubscribe()
    refreshSubRef.current = null
    const startEpoch = currentSessionEpoch()
    refreshingRef.current = true
    setRefreshState({ env: targetEnv, refreshing: true, error: null })

    const settle = (errorReason: string | null) => {
      refreshSubRef.current = null
      refreshingRef.current = false
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (pendingRefreshRef.current) {
        pendingRefreshRef.current = false
        queueMicrotask(() => {
          if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
          if (currentWindowRef.current !== targetWindow) return
          startRefreshFetch(getRelayEnvironment(), targetWindow)
        })
        return
      }
      setRefreshState({ env: targetEnv, refreshing: false, error: errorReason })
    }

    const observable = fetchQuery<pulseTaskLoopQuery>(
      targetEnv,
      pulseTaskLoopQueryNode,
      { window: targetWindow },
      {
        fetchPolicy: 'network-only',
        networkCacheConfig: {
          force: true,
          metadata: { timeoutMs: DEFAULT_GET_TIMEOUT_MS },
        },
      },
    )
    refreshSubRef.current = observable.subscribe({
      error: (err: unknown) => {
        const reason = err instanceof Error && err.message.trim().length > 0
          ? err.message
          : '검증 루프 조회 실패'
        settle(reason)
      },
      complete: () => {
        settle(null)
      },
    })
  }, [])

  const handleRefresh = useCallback((mode: PulseTaskLoopRefreshMode = 'manual') => {
    if (!canReadMember) return
    const targetEnv = getRelayEnvironment()

    if (boundaryFailedRef.current || currentQueryRef.current === null || currentQueryRef.current.isDisposed) {
      pendingRefreshRef.current = false
      refreshingRef.current = false
      boundaryFailedRef.current = false
      setRefreshState({ env: targetEnv, refreshing: false, error: null })
      const nextRef = preloadPulseTaskLoop(win, targetEnv, { force: true })
      currentQueryRef.current = nextRef
      currentWindowRef.current = gqlWindow
      setActiveQuery({ env: targetEnv, window: gqlWindow, win, ref: nextRef })
      setBoundaryVersion((v) => v + 1)
      return
    }

    if (currentQueryRef.current !== settledQueryRef.current) {
      pendingRefreshRef.current = true
      return
    }

    if (refreshingRef.current) {
      if (mode === 'observer') {
        pendingRefreshRef.current = true
        return
      }
      pendingRefreshRef.current = false
    }

    startRefreshFetch(targetEnv, gqlWindow)
  }, [canReadMember, gqlWindow, startRefreshFetch, win])

  const handleBoundaryError = useCallback(() => {
    settledQueryRef.current = currentQueryRef.current
    boundaryFailedRef.current = true
    disposePreloadedPulseTaskLoop(win, env)
    if (pendingRefreshRef.current) {
      pendingRefreshRef.current = false
      queueMicrotask(() => {
        if (!mountedRef.current) return
        handleRefresh('observer')
      })
      return
    }
  }, [env, handleRefresh, win])

  const handleAnswered = useCallback((answered: PreloadedQuery<pulseTaskLoopQuery>) => {
    const firstAnswer = settledQueryRef.current !== answered
    settledQueryRef.current = answered
    boundaryFailedRef.current = false
    if (firstAnswer && pendingRefreshRef.current) {
      pendingRefreshRef.current = false
      const startEpoch = currentSessionEpoch()
      const targetWindow = gqlWindow
      queueMicrotask(() => {
        if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
        if (currentWindowRef.current !== targetWindow) return
        startRefreshFetch(getRelayEnvironment(), targetWindow)
      })
    }
  }, [gqlWindow, startRefreshFetch])

  useEffect(() => {
    if (!refreshHandleRef) return
    refreshHandleRef.current = handleRefresh
    return () => {
      if (refreshHandleRef.current === handleRefresh) {
        refreshHandleRef.current = null
      }
    }
  }, [handleRefresh, refreshHandleRef])

  return html`
    <section className="pulse-card" aria-label="검증 루프" data-testid="pulse-task-loop">
      <div className="pulse-card-head">
        <h2>검증 루프 <span className="pulse-pill" data-tone="info">${displayedWin}</span></h2>
        <button type="button" className="btn-ghost" onClick=${() => onNavigate(tasksRouteForFilter('rejected'))}>
          반려된 Task →
        </button>
      </div>
      ${!canReadMember
        ? html`<div className="pulse-empty">워크스페이스 구성원만 조회할 수 있습니다.</div>`
        : html`
            <${RelayEnvironmentProvider} environment=${env}>
              <${PulseTaskLoopErrorBoundary}
                key=${`${epoch}:${boundaryVersion}`}
                onError=${handleBoundaryError}
              >
                <${Suspense} fallback=${html`<${PulseTaskLoopLoadingFallback} />`}>
                  ${effectiveQueryRef !== null
                    ? html`
                        <${PulseTaskLoopReader}
                          queryRef=${effectiveQueryRef}
                          refreshError=${effectiveRefreshError}
                          onAnswered=${handleAnswered}
                        />
                      `
                    : html`<${PulseTaskLoopLoadingFallback} />`}
                <//>
              <//>
            <//>
          `}
    </section>
  `
}
