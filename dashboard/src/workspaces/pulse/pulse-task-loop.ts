// How Tasks went round the submit–verdict loop over the page's time window.
//
// The server measures it from the task event log each time it is asked
// (GET /api/v1/dashboard/task-loop). This module decodes that answer, turns
// it into the rows the card shows, and draws the card. A verdict count on
// its own says how many; these rows say how long a submission waited, how
// often it came back rejected, and what its producer did next.

import { html } from '../../lib/html'
import { timeWindowDays, type TimeWindow } from '../../core/time-window'
import { formatObserved, type Observed } from '../../core/resource-cache'
import { formatDuration } from '../../lib/format-time'
import { isRecord } from '../../lib/type-guards'
import { tasksRouteForFilter } from '../../routes/work-tasks-view'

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

/** The request for the page's window. The server takes whole days and has no default. */
export function taskLoopPath(win: TimeWindow): string {
  return `/api/v1/dashboard/task-loop?days=${timeWindowDays(win)}`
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
  return { samples: count(value, 'samples'), p50S: seconds(value, 'p50_s'), p90S: seconds(value, 'p90_s') }
}

/**
 * The server's answer as a reading. An answer that says the event log could
 * not be read is thrown with the server's reason: an unread log is a failed
 * read here, never a loop of zeros.
 */
export function decodeTaskLoop(raw: unknown): TaskLoopReading {
  if (!isRecord(raw)) throw new Error('검증 루프 응답 형식이 잘못되었습니다.')
  if (raw.status === 'unreadable') {
    const reason = typeof raw.error === 'string' && raw.error !== '' ? raw.error : '이유 없음'
    throw new Error(`이벤트 기록을 읽지 못했습니다: ${reason}`)
  }
  if (raw.status !== 'ok') throw new Error('검증 루프 응답의 status 값을 확인할 수 없습니다.')
  const loop = raw.loop
  if (!isRecord(loop)) throw new Error('검증 루프 응답에 loop 가 없습니다.')
  const after = loop.after_rejection
  if (!isRecord(after)) throw new Error('검증 루프 응답에 after_rejection 이 없습니다.')
  return {
    windowDays: count(raw, 'window_days'),
    approved: count(loop, 'approved'),
    rejected: count(loop, 'rejected'),
    submitToVerdict: durations(loop, 'submit_to_verdict'),
    verdictsWithoutSubmission: count(loop, 'verdicts_without_submission'),
    rejectionToNextMove: durations(loop, 'rejection_to_next_move'),
    rejectionToResubmission: durations(loop, 'rejection_to_resubmission'),
    afterRejection: {
      resubmitted: count(after, 'resubmitted'),
      released: count(after, 'released'),
      cancelled: count(after, 'cancelled'),
      completed: count(after, 'completed'),
      unanswered: count(after, 'unanswered'),
    },
    unreadableRows: count(raw, 'unreadable_rows'),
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
export function taskLoopIsEmpty(reading: TaskLoopReading): boolean {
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
export function taskLoopNotes(reading: TaskLoopReading): readonly string[] {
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

export function PulseTaskLoopCard(props: {
  readonly loop: Observed<TaskLoopReading>
  readonly win: TimeWindow
  readonly onNavigate: (path: string) => void
}) {
  const { loop } = props
  const reading = loop.kind === 'value' ? loop.data : null
  return html`
    <section className="pulse-card" aria-label="검증 루프" data-testid="pulse-task-loop">
      <div className="pulse-card-head">
        <h2>검증 루프 <span className="pulse-pill" data-tone="info">${props.win}</span></h2>
        <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(tasksRouteForFilter('rejected'))}>
          반려된 Task →
        </button>
      </div>
      ${loop.kind === 'failed'
        ? html`<div className="ap-error" role="alert">검증 루프 조회 실패: ${loop.error.message}</div>`
        : reading === null
          ? html`<div className="pulse-empty">${formatObserved(loop)}</div>`
          : (() => {
              const unreadableNote = reading.unreadableRows > 0
                ? `이벤트 ${reading.unreadableRows}줄을 읽지 못해 빠졌습니다.`
                : null
              if (taskLoopIsEmpty(reading)) {
                return html`
                  <div className="pulse-empty" data-testid="pulse-task-loop-empty">판정 기록 없음</div>
                  ${unreadableNote !== null && html`
                    <div className="ap-error sev-warn" role="status" data-loop-note data-testid="pulse-task-loop-unreadable">
                      ${unreadableNote}
                    </div>
                  `}
                `
              }
              const rows = buildTaskLoopRows(reading)
              const primaryRows = rows.slice(0, 2)
              const detailRows = rows.slice(2)
              const detailNotes = taskLoopNotes(reading).filter((note) => note !== unreadableNote)
              return html`
                <div className="pulse-kv-grid">
                  ${primaryRows.map((row) => html`
                    <div className="pulse-kv" key=${row.id} data-loop-row=${row.id}>
                      <span className="pulse-kv-k">${row.label}</span>
                      <span className="pulse-kv-v">${row.value}</span>
                    </div>
                  `)}
                </div>
                ${unreadableNote !== null && html`
                  <div className="ap-error sev-warn" role="status" data-loop-note data-testid="pulse-task-loop-unreadable">
                    ${unreadableNote}
                  </div>
                `}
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
            })()}
    </section>
  `
}
