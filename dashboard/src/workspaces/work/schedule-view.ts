import { html } from 'htm/preact'
import { KeeperBadge } from '../../components/keeper-badge'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import {
  runStatus, scheduleStatus, scheduleTime, turnOutcome,
  type ScheduleDetail, type ScheduleLabel, type ScheduleProjection, type ScheduleRow, type ScheduleRun,
} from './schedule-observation'

export function ScheduleTime({ at }: { readonly at: string | null }) {
  return at ? html`<time class="tnum" dateTime=${at}>${scheduleTime(at)}</time>` : '—'
}

export function ScheduleBadge({ label }: { readonly label: ScheduleLabel }) {
  const [text, tone] = label
  return html`<span class=${`wk-badge wk-badge--${tone}`}>${text}</span>`
}

export function ScheduleScopeSummary({ page }: {
  readonly page: Extract<ScheduleProjection, { state: 'available' }>
}) {
  const { active, due, delivered, dispatchFailed } = page.counts
  const recent = page.rows.map(row => row.lastWake?.reaction)
  const completed = recent.filter(reaction =>
    reaction?.outcome === 'completed' &&
    (reaction.status === 'matched_turn_finished' || reaction.status === 'matched_consumed_ack')).length
  const started = recent.filter(reaction => reaction?.status === 'matched_turn_started').length
  const failed = recent.filter(reaction =>
    reaction?.outcome === 'failed' &&
    (reaction.status === 'matched_turn_finished' || reaction.status === 'matched_consumed_ack')).length
  return html`
    <div class="wk-inset wk-schedule-summary">
      <dl class="wk-schedule-metrics">
        <div><dt>활성 예약</dt><dd>${active ?? '—'}</dd></div>
        <div><dt>예정 시각 도달</dt><dd>${due ?? '—'}</dd></div>
        <div><dt>보존된 전달 성공</dt><dd>${delivered ?? '—'}</dd></div>
        <div><dt>보존된 전달 실패</dt><dd>${dispatchFailed ?? '—'}</dd></div>
      </dl>
      ${page.rows.length > 0 && html`
        <p>이 페이지의 예약 ${page.rows.length}건 · 턴 시작만 관측 ${started} · 턴 완료 ${completed} · 턴 실패 ${failed}</p>
      `}
    </div>
  `
}

function RunTimeline({ run }: { readonly run: ScheduleRun }) {
  const r = run.reaction
  const usable = r !== null && (r.status === 'matched_consumed_ack' || r.status === 'matched_turn_started'
    || r.status === 'matched_turn_finished' || r.status === 'matched_terminal_cancelled')
  const events = [
    ['회차 예정', run.dueAt],
    ['전달 시도 시작', run.dispatchStartedAt],
    [scheduleStatus(run.status)[0], run.dispatchFinishedAt],
    ['Keeper 턴 시작', usable ? r.turnStartedAt : null],
    [turnOutcome(usable ? r.outcome : null), usable ? r.turnFinishedAt : null],
    ['큐 처리 확인', usable ? r.ackAt : null],
    ['큐 취소', usable ? r.cancelledAt : null],
  ] as const
  const observed = events.filter((event): event is readonly [string, string] => event[1] !== null)
    .sort((a, b) => a[1].localeCompare(b[1]))
  return html`
    <ol class="wk-schedule-timeline">
      ${observed.map(([label, at]) => html`
        <li key=${label}><span>${label}</span><${ScheduleTime} at=${at} /></li>
      `)}
    </ol>
    ${run.error && html`<p class="wk-notice wk-notice--err">${run.error}</p>`}
    ${r?.reason && html`<p class="wk-notice wk-notice--warn">${r.reason}</p>`}
  `
}

function holdLabel(kind: string): string {
  switch (kind) {
    case 'previous_occurrence_unconsumed': return '이전 회차 처리 대기'
    default: return kind
  }
}

export function ScheduleOverview({ row }: { readonly row: ScheduleRow }) {
  return html`
    <div class="wk-section-head">
      <div class="wk-min-w-0">
        ${row.summary && html`<div class="mono wk-sub-id">${row.scheduleId}</div>`}
        <h2 class="wk-heading">${row.summary ?? row.scheduleId}</h2>
      </div>
      <${ScheduleBadge} label=${scheduleStatus(row.status)} />
    </div>
    <div class="wk-kv-grid">
      <div class="wk-kv">
        <span class="wk-kv-k">대상</span>
        <span class="wk-kv-v">${row.keeperName
          ? html`<${KeeperBadge} id=${row.keeperName} size="sm" />`
          : row.target ?? '—'}</span>
      </div>
      <div class="wk-kv">
        <span class="wk-kv-k">예약 요청 시각${row.requestedBy && ' · ' + row.requestedBy}</span>
        <span class="wk-kv-v"><${ScheduleTime} at=${row.requestedAt} /></span>
      </div>
      <div class="wk-kv">
        <span class="wk-kv-k">${row.nextDueAt ? '다음 예정' : '기록된 예정 시각'}</span>
        <span class="wk-kv-v"><${ScheduleTime} at=${row.nextDueAt ?? row.dueAt} /></span>
      </div>
      ${row.recurrence && html`
        <div class="wk-kv"><span class="wk-kv-k">반복 규칙</span><span class="wk-kv-v">${row.recurrence}</span></div>
      `}
    </div>
    ${row.hold && html`
      <p class="wk-notice wk-notice--info">${holdLabel(row.hold.kind)}
        ${row.hold.at && html` · <${ScheduleTime} at=${row.hold.at} /> 관측`}
      </p>
    `}
    ${row.message !== null && html`
      <section>
        <h3 class="wk-section-title">예약 프롬프트</h3>
        <pre class="wk-schedule-prompt">${row.message}</pre>
      </section>
    `}
    ${row.action !== undefined && html`
      <section>
        <h3 class="wk-section-title">예약 Lane 작업</h3>
        <${StructuredPayloadView} value=${row.action} />
      </section>
    `}
  `
}

export function ScheduleRunHistory({ row, detail }: {
  readonly row: ScheduleRow
  readonly detail: ScheduleDetail | null
}) {
  const wakes = detail?.wakes ?? (row.lastWake ? [row.lastWake] : [])
  if (detail === null && wakes.length === 0) return null
  return html`
    <section>
      <h3 class="wk-section-title">${detail ? '회차 원장' : '최근 회차'}</h3>
      ${detail && html`
        <p class="wk-schedule-coverage">
          현재 예약에 보존된 회차 ${wakes.length}건
          ${detail.retention !== null && ` · 종료 회차 최대 ${detail.retention}건 보존`}
        </p>
      `}
      ${wakes.map((wake, index) => html`
        <details class="wk-schedule-run" key=${wake.attemptId ?? index} open=${index === 0}>
          <summary>
            <${ScheduleTime} at=${wake.dueAt} />
            <${ScheduleBadge} label=${runStatus(wake, index === 0 ? row.queueStatus : null)} />
          </summary>
          <${RunTimeline} run=${wake} />
        </details>
      `)}
    </section>
  `
}
