import type { PassageTurnHistory, WaitOverlap } from '../../patchbay/cable-passages'
import { formatTimeHms } from '../../lib/format-time'
import { html } from '../../lib/html'
import { turnOutcomeLabel } from '../keepers/turn-outcome'
import type { Turn } from './patchbay-turn-events'
import './patchbay-wait.css'

const names: Record<WaitOverlap['activity'], string> = {
  SCHEDULED: '예약 작업', TOOL_RESULT: '도구 결과', APPROVAL: '승인 결정', CONNECTOR: '커넥터 입력',
  PATCHBAY: '패치 신호', COLLABORATION: '협업', BOARD: '게시판', TASK: '작업 상태', OTHER: '기타 입력',
  NO_STIMULUS: '입력 기록 없음', MIXED: '복수 입력',
}

export function seconds(value: number) {
  return `${value.toLocaleString('ko-KR', { maximumFractionDigits: 3 })}초`
}

// Intersect with the selected interval. Even if the clock moved back
// between two turns, no instant is counted twice in the summary.
export function waitBreakdown(start: number, end: number, items: readonly WaitOverlap[]) {
  if (!Number.isFinite(start) || !Number.isFinite(end) || end < start) return null
  const rows = items.flatMap(({ activity, turn }) => {
    const from = Math.max(turn.start, start)
    const to = Math.min(turn.end, end)
    return to > from ? [{ from, to, activity, turn }] : []
  }).sort((a, b) => a.from - b.from)
  let edge = start
  let occupied = 0
  for (const { from, to } of rows) {
    occupied += Math.max(0, to - Math.max(from, edge))
    edge = Math.max(edge, to)
  }
  const total = end - start
  return { total, rows, occupied: Math.min(total, occupied), other: Math.max(0, total - occupied) }
}

export function WaitBreakdown({ received, turn, history }: {
  readonly received: number
  readonly turn: Turn
  readonly history: PassageTurnHistory
}) {
  const index = turn.closed ? history.attempts.findIndex(a => a.ref === turn.ref) : history.attempts.length
  const previous = history.attempts[index - 1]
  const start = previous?.end ?? received
  const wait = waitBreakdown(start, turn.start, history.overlaps ?? [])
  const runtime = turn.closed && turn.closed.end >= turn.start ? turn.closed.end - turn.start : null
  if (!wait || start < received || (previous && previous.end < previous.start)) {
    return html`<p role="note">기록 시각이 역전되어 대기를 계산하지 않았습니다.</p>`
  }
  const { total, occupied, other, rows } = wait
  const duration = total + (runtime ?? 0)
  const width = (span: number) => duration > 0 ? span * 100 / duration + '%' : '0%'
  return html`
    <section className="pb-wait" aria-label="전달과 처리 시간">
      <header>
        <strong>${previous ? '재시도 대기' : '전달부터 시작까지'} ${seconds(total)}</strong>
        <span>${previous ? '앞선 시도 종료' : '전달'} ${formatTimeHms(start)} → 시작 ${formatTimeHms(turn.start)}</span>
        <strong>턴 처리 ${runtime === null ? turn.closed ? '시간 역전' : '진행 중' : seconds(runtime)}</strong>
      </header>
      <div className="pb-wait-bar" aria-hidden="true">
        ${rows.map(({ from, to, turn }) => html`
          <i key=${turn.ref} data-part="busy" style=${{ left: width(from - start), width: width(to - from) }} />
        `)}
        ${runtime !== null && html`<i data-part="run" style=${{ left: width(total), width: width(runtime) }} />`}
      </div>
      <div className="pb-wait-key">
        <span data-part="busy">다른 턴과 겹침 ${seconds(occupied)}</span>
        <span>겹침 미확인 ${seconds(other)}</span>
        <span data-part="run">선택한 턴</span>
      </div>
      ${rows.length > 0 && html`
        <details open>
          <summary>겹친 턴 ${rows.length}건 · ${names[rows[0]!.activity]}${rows.length > 1 ? ' 등' : ''}</summary>
          <table aria-label="대기 중 겹친 턴">
            <thead><tr><th>입력과 결과</th><th>대기와 겹친 구간</th><th>시간</th></tr></thead>
            <tbody>
              ${rows.map(({ from, to, turn, activity }) => html`
                <tr key=${turn.ref}>
                  <th scope="row">${names[activity]} <span>${turnOutcomeLabel(turn.outcome)}</span></th>
                  <td>${formatTimeHms(from)} → ${formatTimeHms(to)}</td><td>${seconds(to - from)}</td>
                </tr>
              `)}
            </tbody>
          </table>
          <p>같은 Keeper에서 시간이 겹친 기록입니다. 중복 구간은 한 번만 세며 지연 원인은 확정할 수 없습니다.</p>
        </details>
      `}
      ${history.boundary !== 'LOG_START' && html`<p role="note">조회 범위 밖의 이전 시도와 겹친 턴은 빠질 수 있습니다.</p>`}
    </section>
  `
}
