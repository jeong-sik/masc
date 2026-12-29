import type { PassageAttempt, PassageTurnHistory } from '../../patchbay/cable-passages'
import { formatDateTimeKo, unixSecondsToDate } from '../../lib/format-time'
import { html } from '../../lib/html'
import { connectorTimelinePath } from '../../routes/paths'
import { turnOutcomeLabel } from '../../workspaces/keepers/turn-outcome'

export function timeAfterDelivery(receivedAt: number, start: number): string | null {
  if (start < receivedAt) return null
  return `${(start - receivedAt).toLocaleString('ko-KR', { maximumFractionDigits: 3 })}초 후`
}

function attemptTime(at: number) {
  return html`<time dateTime=${unixSecondsToDate(at).toISOString()}>${formatDateTimeKo(at, true)}</time>`
}

function attemptLink(keeper: string, attempt: PassageAttempt) {
  const href = connectorTimelinePath({
    kind: 'turn', keeper, turnRef: attempt.ref, from: attempt.start, until: attempt.until,
  })
  return html`
    <li key=${attempt.ref}>
      ${attemptTime(attempt.start)}
      <span aria-hidden="true">→</span>
      ${attemptTime(attempt.end)}
      <a href=${'#' + href} aria-label=${`${turnOutcomeLabel(attempt.outcome)} 기록 ${attempt.ref}`}>
        ${turnOutcomeLabel(attempt.outcome)} 기록
      </a>
    </li>
  `
}

interface TurnDetailProps {
  readonly history: PassageTurnHistory | null
  readonly queued: boolean
  readonly receivedAt: number
}

export function PassageTurnDetail({ history, queued, receivedAt }: TurnDetailProps) {
  if (!history) return queued ? null : html`<span role="note">턴 기록 미확인</span>`
  const { attempts, boundary, running, keeper } = history
  const firstStart = attempts[0]?.start ?? running?.start ?? null
  const elapsed = firstStart === null ? null : timeAfterDelivery(receivedAt, firstStart)
  const unreadable = boundary === 'READ_ERROR'
  if (firstStart === null && boundary === 'LOG_START' && queued) return null
  return html`
    <div className="pb-passage-attempts">
      ${elapsed && html`<span>확인된 첫 시작 · 접수 ${elapsed}</span>`}
      ${attempts.length > 0 && html`
        <ol aria-label="신호를 받은 턴">
          ${attempts.map(attempt => attemptLink(keeper, attempt))}
        </ol>
      `}
      ${running !== null && html`<span>진행 중 · ${attemptTime(running.start)} 시작</span>`}
      ${unreadable && html`<span role="note">턴 기록을 읽다가 중단되어 이전 시도가 빠질 수 있습니다.</span>`}
      ${boundary === 'WINDOW_LIMIT' && html`<span role="note">최근 턴만 조회했습니다. 더 이른 시도는 확인되지 않았습니다.</span>`}
      ${firstStart === null && boundary === 'LOG_START' && html`<span role="note">수신 턴 기록 없음</span>`}
    </div>
  `
}
