import { useMemo } from 'react'
import { html } from '../../lib/html'
import { decisionConnections } from './connector-decision-model'
import type { DecisionControls } from './connector-decision-read'
import { questionHistoryHours } from './connector-questions'
import type { TimelineFilters, TimelineRow, TimelineSource } from './connector-timeline-model'
import { rememberedScope } from './connector-timeline-preferences'

// Count the same filtered records as the decision tab, before grouping and
// paging. A pending Gate request awaits either a person or the judge.
function countsOf(rows: readonly TimelineRow[]) {
  const counts = { waiting: 0, queued: 0, questions: 0, tools: 0, gate: 0 }
  for (const row of rows) {
    if (row.flow !== 'decision') continue
    if (row.outcome === 'waiting') counts.waiting++
    else if (row.decision.kind === 'ask') counts.questions++
    else if (row.decision.kind === 'settled') counts.tools++
    else if (row.decision.kind === 'resolved') counts.gate++
    else counts.queued++
  }
  return counts
}

// A completed question or a resolved Gate can carry Task and Goal scopes.
// Scope choices match by union. A missing row on the current page says
// nothing about the contents of an earlier page.
function allowsHistory(filters: TimelineFilters) {
  if (filters.period?.kind === 'failures' || filters.period?.kind === 'failure-turn') return false
  return !filters.scopes?.length || filters.scopes.some(key => {
    const group = rememberedScope(key)?.group
    return group === 'task' || group === 'goal'
  })
}

// groupDecisions keeps rejections under Gate or tool approvals unless the
// same Keeper has the provider attached. A receipt alone cannot own one.
function allowsRejectionService({ services, keepers, scopes, tool }: TimelineFilters, sources: readonly TimelineSource[]) {
  if (!services?.length || services.includes(decisionConnections.gate.providerId)) return true
  // Unmatched tool settlements have neither work scopes nor an operation key.
  if (!scopes?.length && !tool && services.includes(decisionConnections.approvals.providerId)) return true
  return sources.some(source => (!keepers?.length || keepers.includes(source.name))
    && source.connections.some(connection => services.includes(connection.providerId)))
}

function earlierCount(byKeeper: ReadonlyMap<string, number> | undefined, keepers?: readonly string[]) {
  if (!byKeeper) return 0
  const selected = keepers?.length ? new Set(keepers) : null
  let count = 0
  for (const [keeper, n] of byKeeper) if (!selected || selected.has(keeper)) count += n
  return count
}

export function DecisionCoverage({ controls, rows, filters, sources, questionsHidden, onHistory, onReject }: {
  readonly controls: DecisionControls
  readonly rows: readonly TimelineRow[]
  readonly filters: TimelineFilters
  readonly sources: readonly TimelineSource[]
  /** The list leaves every question out, so finding older ones would show nothing. */
  readonly questionsHidden: boolean
  readonly onHistory: () => void
  readonly onReject: () => void
}) {
  const counts = useMemo(() => countsOf(rows), [rows])
  const { asks, gate, history, includeEarlier, changingHistory, taskLinked } = controls
  const older = earlierCount(asks.page?.earlierByKeeper, filters.keepers)
  const scope = gate.page?.gateHistory
  const period = scope && (scope.windowMinutes % 60 === 0
    ? `${scope.windowMinutes / 60}시간` : `${scope.windowMinutes}분`)
  const partial = controls.incomplete || scope?.partial || !!history.page?.next
  const waitingIncomplete = controls.reads.some(read => read !== history && read.page?.issue)
  const narrowed = !!(filters.scopes?.length || filters.query || filters.from || filters.to
    || filters.hour !== undefined || filters.period || filters.outcome)
  const recent = `${questionHistoryHours}시간`
  const questionScope = includeEarlier ? '전체 기간' : '최근 ' + recent
  const allowed = allowsHistory(filters)
  const canFindQuestions = allowed && !questionsHidden && !filters.tool
    && (!filters.services?.length || filters.services.includes(decisionConnections.asks.providerId))
    && (!filters.outcome || filters.outcome === 'answered' || filters.outcome === 'withdrawn')
  const canReject = filters.outcome === 'rejected' || (allowed && !filters.outcome && allowsRejectionService(filters, sources))
  const count = (value: number) => value.toLocaleString() + '건'
  // Gate and tool refusals share a filter but only Gate has a server window.
  // A connection failure can leave no mapped rows even when Gate returned some.
  const gateMatch = scope && counts.gate < scope.returned
    ? counts.gate ? ' 중 ' + count(counts.gate) + ' 일치' : ' (필터 적용 전)'
    : ''
  const showHistory = canFindQuestions && (includeEarlier || older > 0 || changingHistory)
  if (!showHistory && !canReject && !Object.values(counts).some(Boolean)) return null
  if (filters.outcome !== 'rejected' && !showHistory && !controls.rows.length && !partial) return null
  return html`
    <div className="ct-decision-coverage" role="group" aria-label="결정 조회 범위">
      <details>
        <summary>결정 범위${controls.pending ? ' · 조회 중' : partial ? ' · 일부' : ''}</summary>
        ${!controls.pending && html`<div>
        <dl>
          <dt>응답 대기</dt><dd>${waitingIncomplete ? '조회 불완전' : count(counts.waiting) + ' · 기간 제한 없음'}</dd>
          ${counts.queued > 0 && html`<dt>판정 대기·진행</dt><dd>${count(counts.queued)}</dd>`}
          <dt>답변·철회</dt><dd>${asks.page?.issue ? '조회 불완전' : count(counts.questions) + ' · ' + questionScope}</dd>
          <dt>도구 결정</dt><dd>${history.page?.issue ? '조회 불완전' : count(counts.tools) + (history.page?.next ? ' · 이전 기록 있음' : '')}</dd>
          <dt>${scope?.scope === 'reject' ? 'Gate 거절' : 'Gate 결정'}</dt>
          <dd>${!scope || gate.page?.issue ? '조회 불완전' : count(counts.gate) + ' · 최근 ' + period + (scope.partial ? ' 중 일부' : '')}</dd>
        </dl>
        <p>각 목록을 조회한 시점 기준으로 현재 필터에 맞는 기록을 묶기 전에 셉니다. 질문 이력에는 답변하거나 철회한 시각을 씁니다.</p>
        </div>`}
      </details>
      ${canReject && html`
        <button type="button" aria-pressed=${filters.outcome === 'rejected'} onClick=${onReject}>거절만 보기</button>`}
      ${filters.outcome === 'rejected' && scope?.scope === 'reject' && html`
        <span role="status" className=${scope.partial ? 'ct-partial' : undefined}>
          ${gate.page?.coverage}${gateMatch}
        </span>`}
      ${showHistory && html`<span className="ct-question-window">
        <span>질문 이력 · ${questionScope}</span>
        ${!taskLinked && html`<button type="button" aria-pressed=${includeEarlier} aria-disabled=${asks.pending}
          onClick=${() => { if (!asks.pending) onHistory() }}>${changingHistory ? '질문 이력 조회 중…'
            : includeEarlier ? '질문 이력 ' + recent + '으로' : narrowed ? '과거 질문도 검색' : '과거 질문 ' + count(older) + ' 더 보기'}</button>`}
      </span>`}
    </div>`
}
