import { useState } from 'react'
import { html } from '../../lib/html'
import { keeperSlackBotPath } from '../../routes/paths'
import { calendarDay, type TimelineFilters } from './connector-timeline-model'
import { clock } from './connector-timeline-labels'
import { mentionFailures, type SlackMentionCheck } from './external-activity'

function stamp(seconds: number) {
  const at = new Date(seconds * 1000)
  return html`<time dateTime=${at.toISOString()}>${calendarDay(at)} ${clock.format(at)}</time>`
}

// These checks precede a receipt, so they have no message, source,
// operation, outcome or turn to match. Never turn them into timeline rows.
export function SlackMentionChecks({ checks, filters, refresh }: {
  checks?: readonly SlackMentionCheck[]
  filters: TimelineFilters
  refresh?: () => void
}) {
  // A first-page refresh discards the old observations before reading.
  // Keep only the disclosure preference across that gap.
  const [expanded, setExpanded] = useState(false)
  if (!checks?.length || filters.query?.trim() || filters.tool || filters.outcome || filters.scopes?.length || filters.period
    || (filters.flow && filters.flow !== 'in')
    || (filters.services?.length && !filters.services.includes('slack'))) return null
  const shown = checks.filter(check => {
    if (filters.keepers?.length && !filters.keepers.includes(check.keeper)) return false
    const at = new Date(check.failedAt * 1000)
    const day = calendarDay(at)
    return (!filters.from || day >= filters.from) && (!filters.to || day <= filters.to)
      && (filters.hour === undefined || at.getHours() === filters.hour)
  }).sort((a, b) => b.failedAt - a.failedAt)
  if (!shown.length) return null
  const recovered = shown.every(check => check.receivedAt !== null)
  return html`<details className="ct-mention-checks" data-recovered=${recovered ? 'true' : 'false'}
    open=${expanded} onToggle=${(event: { currentTarget: HTMLDetailsElement }) => setExpanded(event.currentTarget.open)}>
    <summary>Slack 멘션 · ${recovered ? '재접수 확인' : '채널 확인 실패'}</summary>
    <div className="ct-mention-body">
      ${shown.map(check => html`<div className="ct-mention-event" key=${check.keeper}>
        <span><strong>${check.keeper}</strong> · ${stamp(check.failedAt)}</span>
        <span>${mentionFailures[check.reason]}</span>
        ${check.receivedAt === null
          ? html`<span>이 시도는 접수되지 않았습니다.</span>
            <a href=${'#' + keeperSlackBotPath(check.keeper)}>Slack 봇 설정</a>`
          : html`<span>같은 멘션 접수 · ${stamp(check.receivedAt)}. 답변 여부는 수발신 기록에서 확인하세요.</span>`}
      </div>`)}
      <div className="ct-mention-actions">
        ${!recovered && html`<button type="button" disabled=${!refresh} onClick=${() => {
          setExpanded(true)
          refresh?.()
        }}>수발신 새로고침</button>`}
        <span>Patchbay 허용 목록을 통과한 멘션 중 앱마다 마지막 채널 확인 실패 1건만 표시합니다. 앱을 다시 연결하면 지워집니다.</span>
      </div>
    </div>
  </details>`
}
