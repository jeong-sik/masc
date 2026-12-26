// How Tasks went round the submit–verdict loop over the page's time window.
//
// The server measures it from the task event log each time it is asked
// (GraphQL Query.taskLoop). The answer lives in the Relay store and is read
// by `pulse-task-loop-reads.ts`; this module draws it through
// `usePreloadedQuery` and nested `useFragment` data masking.

import { Suspense, useMemo, useState } from 'react'
import {
  RelayEnvironmentProvider,
  useFragment,
  usePreloadedQuery,
  type PreloadedQuery,
} from 'react-relay'
import { graphql } from 'relay-runtime'
import { html } from '../../lib/html'
import { sessionEpoch } from '../../core/auth'
import { storeReadOpening, useStoreRead, type UnansweredRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import { TIME_WINDOWS, type TimeWindow } from '../../core/time-window'
import { PERIOD_WORDS, PeriodSwitch } from '../../components/common/period-switch'
import { formatDuration } from '../../lib/format-time'
import { tasksRouteForFilter } from '../../routes/work-tasks-view'
import type { pulseTaskLoopQuery } from '../../__generated__/pulseTaskLoopQuery.graphql'
import type { pulseTaskLoopResult_result$key } from '../../__generated__/pulseTaskLoopResult_result.graphql'
import type {
  pulseTaskLoopPrimary_snapshot$data,
  pulseTaskLoopPrimary_snapshot$key,
} from '../../__generated__/pulseTaskLoopPrimary_snapshot.graphql'
import type {
  pulseTaskLoopDetails_snapshot$data,
  pulseTaskLoopDetails_snapshot$key,
} from '../../__generated__/pulseTaskLoopDetails_snapshot.graphql'
import { taskLoopReadOf } from './pulse-task-loop-reads'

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

export interface TaskLoopRow {
  readonly id: 'verdicts' | 'submit_to_verdict' | 'rejection_to_next_move' | 'rejection_to_resubmission' | 'after_rejection'
  readonly label: string
  readonly value: string
}

const PERCENT = 100
const NOT_MEASURED = '—'

function durationsText(measured: pulseTaskLoopPrimary_snapshot$data['submitToVerdict']): string {
  if (!measured) return NOT_MEASURED
  return `p50 ${formatDuration(measured.p50Seconds)} · p90 ${formatDuration(measured.p90Seconds)} (${measured.samples}건)`
}

/** Whether the window holds no verdict. A rejection is a verdict, so a window
 *  with nothing to follow up is one with no verdict at all. */
export function taskLoopIsEmpty(reading: Pick<pulseTaskLoopPrimary_snapshot$data, 'approved' | 'rejected'>): boolean {
  return reading.approved + reading.rejected === 0
}

/** What the rows leave out, said in a sentence each. */
export function taskLoopNotes(reading: Pick<pulseTaskLoopDetails_snapshot$data, 'afterRejection' | 'verdictsWithoutSubmission'>): readonly string[] {
  const notes: string[] = []
  // The waits are measured from rejections that were moved on from. One nobody
  // has answered yet has no wait to measure, however long it has sat.
  if (reading.afterRejection.unanswered > 0) {
    notes.push(`아직 답 없는 반려 ${reading.afterRejection.unanswered}건은 위 시간에 들어 있지 않습니다.`)
  }
  if (reading.verdictsWithoutSubmission > 0) {
    notes.push(`판정 ${reading.verdictsWithoutSubmission}건은 제출 기록이 이 기간보다 앞이라 시간을 재지 못했습니다.`)
  }
  return notes
}

function PulseTaskLoopPrimary(props: {
  readonly snapshotRef: pulseTaskLoopPrimary_snapshot$key
}) {
  const { approved, rejected, submitToVerdict } = useFragment(pulseTaskLoopPrimaryFragment, props.snapshotRef)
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
}) {
  const data = useFragment(pulseTaskLoopDetailsFragment, props.snapshotRef)
  const after = data.afterRejection
  const detailRows: readonly TaskLoopRow[] = [
    { id: 'rejection_to_next_move', label: '반려 → 다음 움직임', value: durationsText(data.rejectionToNextMove) },
    { id: 'rejection_to_resubmission', label: '반려 → 재제출', value: durationsText(data.rejectionToResubmission) },
    {
      id: 'after_rejection',
      label: '반려 뒤',
      value: `재제출 ${after.resubmitted} · 놓음 ${after.released} · 취소 ${after.cancelled} · 완료 ${after.completed} · 답 없음 ${after.unanswered}`,
    },
  ]
  const detailNotes = taskLoopNotes(data)

  return html`
    <details className="ap-disclosure" data-testid="pulse-task-loop-details">
      <summary className="ap-disclosure-trigger">
        <span>반려·참고 상세${detailNotes.length > 0 ? ` (${detailNotes.length})` : ''}</span>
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
    throw new Error(`이벤트 기록을 읽지 못했습니다: ${result.error}`)
  }
  if (result.__typename !== 'TaskLoopSnapshot') {
    throw new Error('검증 루프 응답의 __typename 값을 확인할 수 없습니다.')
  }

  const unreadableNote = result.unreadableRows > 0
    ? `이벤트 ${result.unreadableRows}줄을 읽지 못해 빠졌습니다.`
    : null

  if (taskLoopIsEmpty(result)) {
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
    <${PulseTaskLoopDetails} snapshotRef=${result.details} />
  `
}

function PulseTaskLoopReader(props: {
  readonly queryRef: PreloadedQuery<pulseTaskLoopQuery>
  readonly refreshError: string | null
}) {
  const data = usePreloadedQuery<pulseTaskLoopQuery>(pulseTaskLoopQueryNode, props.queryRef)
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

const TASK_LOOP_UNNAMED_FAILURE = '검증 루프 조회 실패'

function unansweredDetail(read: UnansweredRead): string {
  switch (read.kind) {
    case 'failed':
      return read.error.message
    case 'absent':
    case 'unreported':
      return read.reason ?? TASK_LOOP_UNNAMED_FAILURE
  }
}

function taskLoopFailure(reason: string) {
  return html`
    <div className="ap-error" role="alert" data-testid="pulse-task-loop-error">
      검증 루프 조회 실패: ${reason}
    </div>
  `
}

export function PulseTaskLoopCard(props: {
  readonly win: TimeWindow
  readonly onNavigate: (path: string) => void
}) {
  const { win, onNavigate } = props
  const epoch = sessionEpoch.value
  const selected = taskLoopReadOf(win)
  const answersAtSelection = useMemo(() => selected.answers.peek(), [selected])
  const requested = useStoreRead(selected)
  const [shown, setShown] = useState<TimeWindow>(win)
  // Keep the previous window while the chosen one has only a stale answer
  // from a previous visit. Once the chosen window answers, show it even if
  // another change has queued the next read. Continuous changes may keep
  // that read refreshing indefinitely. A window that is open from the start
  // (`shown === win`) draws what the store holds, stale or not, while it is
  // read again, as the Goals tab does. A read of the chosen window that fails
  // ends the wait: its stale figures are drawn under its own title, with the
  // failure.
  const waitingForAnswer = requested.kind === 'readable' && requested.refreshing
    && selected.answers.value === answersAtSelection
  const settled = requested.kind !== 'reading' && !waitingForAnswer
  if (settled && shown !== win) setShown(win)
  const showing = settled || shown === win ? win : shown
  const read = taskLoopReadOf(showing)
  const opening = showing === win ? requested : storeReadOpening(read)

  const body = () => {
    switch (opening.kind) {
      case 'not_permitted':
        return html`<div className="pulse-empty">워크스페이스 구성원만 조회할 수 있습니다.</div>`
      case 'reading':
        return html`<${PulseTaskLoopLoadingFallback} />`
      case 'unreadable':
        return taskLoopFailure(unansweredDetail(opening.read))
      // The query reference reads the Relay store it was prepared on, so the
      // card is given that store.
      case 'readable':
        return html`
          <${RelayEnvironmentProvider} environment=${opening.environment}>
            <${StoreReadBoundary}
              key=${`${epoch}:${showing}`}
              read=${read}
              unnamed=${TASK_LOOP_UNNAMED_FAILURE}
              fallback=${taskLoopFailure}
            >
              <${Suspense} fallback=${html`<${PulseTaskLoopLoadingFallback} />`}>
                <${PulseTaskLoopReader}
                  queryRef=${opening.queryRef}
                  refreshError=${opening.refreshError}
                />
              <//>
            <//>
          <//>
        `
    }
  }

  return html`
    <section className="pulse-card" aria-label="검증 루프" data-testid="pulse-task-loop" data-period=${showing}>
      <div className="pulse-card-head">
        <h2>검증 루프 ${showing !== win && html`<span className="pulse-pill" data-tone="info">${PERIOD_WORDS[showing]} 기록</span>`}</h2>
        <${PeriodSwitch} choices=${TIME_WINDOWS} of="검증 루프" />
        <button type="button" className="btn-ghost" onClick=${() => onNavigate(tasksRouteForFilter('rejected'))}>
          반려된 Task →
        </button>
      </div>
      ${body()}
    </section>
  `
}
