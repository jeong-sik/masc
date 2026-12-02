import { html } from 'htm/preact'
import type { RefObject } from 'preact'
import { KeeperBadge } from '../../components/keeper-badge'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { ShellIcon } from '../../shell/icons'
import {
  runStatus, scheduleStatus, scheduleTime, scheduleTimeParts, turnOutcome,
  type ScheduleDetail, type ScheduleLabel, type ScheduleProjection, type ScheduleRow, type ScheduleRun,
} from './schedule-observation'

export function ScheduleTime({ at }: { readonly at: string | null }) {
  return at ? html`<time class="tnum" dateTime=${at}>${scheduleTime(at)}</time>` : '—'
}

export function ScheduleClock({ at }: { readonly at: string | null }) {
  if (at === null) return html`<span class="wk-schedule-clock">—</span>`
  const { clock, date, zone } = scheduleTimeParts(at)
  return html`
    <time class="tnum wk-schedule-clock" dateTime=${at} title=${scheduleTime(at)}>
      <span class="wk-schedule-clock-value">${clock}</span>
      <span class="wk-schedule-clock-date"><span>${date}</span><span>${zone}</span></span>
    </time>
  `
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
    <div class="wk-schedule-summary">
      <dl class="wk-schedule-metrics">
        <div><dt>활성 예약</dt><dd>${active ?? '—'}</dd></div>
        <div data-tone="warn"><dt>예정 시각 도달</dt><dd>${due ?? '—'}</dd></div>
        <div data-tone="ok"><dt>보존된 전달 성공</dt><dd>${delivered ?? '—'}</dd></div>
        <div data-tone="err"><dt>보존된 전달 실패</dt><dd>${dispatchFailed ?? '—'}</dd></div>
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
  const [dispatchLabel, dispatchTone] = scheduleStatus(run.status)
  const outcome = usable ? r.outcome : null
  const outcomeTone = outcome === 'completed' ? 'ok' : outcome === 'failed' ? 'err' : 'info'
  type Event = readonly [label: string, at: string | null, tone: ScheduleLabel[1]]
  const events: readonly Event[] = [
    ['회차 예정', run.dueAt, 'idle'],
    ['전달 시도 시작', run.dispatchStartedAt, 'info'],
    [dispatchLabel, run.dispatchFinishedAt, dispatchTone],
    ['Keeper 턴 시작', usable ? r.turnStartedAt : null, 'info'],
    [turnOutcome(outcome), usable ? r.turnFinishedAt : null, outcomeTone],
    ['큐 처리 확인', usable ? r.ackAt : null, 'info'],
    ['큐 취소', usable ? r.cancelledAt : null, 'idle'],
  ]
  const observed = events
    .filter((event): event is readonly [string, string, ScheduleLabel[1]] => event[1] !== null)
    .sort((a, b) => a[1].localeCompare(b[1]))
  return html`
    <ol class="wk-schedule-timeline">
      ${observed.map(([label, at, tone]) => html`
        <li key=${label} data-tone=${tone}><span>${label}</span><${ScheduleTime} at=${at} /></li>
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
    <header class="wk-schedule-detail-head">
      <div class="wk-min-w-0">
        <h2>${row.summary ?? row.scheduleId}</h2>
        ${row.summary && html`<div class="mono wk-sub-id" title=${row.scheduleId}>${row.scheduleId}</div>`}
      </div>
      <${ScheduleBadge} label=${scheduleStatus(row.status)} />
    </header>
    <div class="wk-schedule-hero">
      <div class="wk-schedule-hero-content">
        <span class="wk-schedule-hero-label">${row.nextDueAt ? '다음 예정' : '기록된 예정 시각'}</span>
        <${ScheduleClock} at=${row.nextDueAt ?? row.dueAt} />
        ${row.recurrence && html`<span class="wk-schedule-hero-repeat">
          <${ShellIcon} name="refresh" size=${13} />${row.recurrence}
        </span>`}
      </div>
      <div class="wk-schedule-calendar" aria-hidden="true">
        <div class="wk-schedule-calendar-plane"><i></i><i></i><i></i></div>
      </div>
    </div>
    <dl class="wk-schedule-meta">
      <div>
        <dt>실행 대상</dt>
        <dd>${row.keeperName
          ? html`<${KeeperBadge} id=${row.keeperName} size="sm" />`
          : row.target ?? '—'}</dd>
      </div>
      <div>
        <dt>예약 요청 시각${row.requestedBy && ' · ' + row.requestedBy}</dt>
        <dd><${ScheduleTime} at=${row.requestedAt} /></dd>
      </div>
    </dl>
    ${row.hold && html`
      <p class="wk-notice wk-notice--info">${holdLabel(row.hold.kind)}
        ${row.hold.at && html` · <${ScheduleTime} at=${row.hold.at} /> 관측`}
      </p>
    `}
  `
}

export function SchedulePayload({ row, panelRef }: {
  readonly row: ScheduleRow
  readonly panelRef: RefObject<HTMLDivElement>
}) {
  if (row.message === null && row.action === undefined) return null
  return html`
    <div class="wk-schedule-payloads" ref=${panelRef} tabIndex="-1">
      ${row.message !== null && html`
        <section class="wk-schedule-payload">
          <h3><${ShellIcon} name="knowledge" size=${16} />예약 프롬프트</h3>
          <pre class="wk-schedule-prompt">${row.message}</pre>
        </section>
      `}
      ${row.action !== undefined && html`
        <section class="wk-schedule-payload">
          <h3><${ShellIcon} name="layers" size=${16} />예약 Lane 작업</h3>
          <${StructuredPayloadView} value=${row.action} />
        </section>
      `}
    </div>
  `
}

export function ScheduleRunHistory({ row, detail }: {
  readonly row: ScheduleRow
  readonly detail: ScheduleDetail | null
}) {
  const wakes = detail?.wakes ?? (row.lastWake ? [row.lastWake] : [])
  if (detail === null && wakes.length === 0) return null
  return html`
    <section class="wk-schedule-history">
      <h3><${ShellIcon} name="pulse" size=${16} />${detail ? '회차 원장' : '최근 회차'}</h3>
      ${detail && html`
        <p class="wk-schedule-coverage">
          현재 예약에 보존된 회차 ${wakes.length}건
          ${detail.retention !== null && ` · 종료 회차 최대 ${detail.retention}건 보존`}
        </p>
      `}
      ${wakes.map((wake, index) => html`
        <details class="wk-schedule-run" key=${wake.attemptId ?? index} open=${index === 0}>
          <summary>
            <span class="wk-schedule-run-time">
              <${ShellIcon} name="chevron" size=${14} />
              <${ScheduleTime} at=${wake.dueAt} />
            </span>
            <${ScheduleBadge} label=${runStatus(wake, index === 0 ? row.queueStatus : null)} />
          </summary>
          <${RunTimeline} run=${wake} />
        </details>
      `)}
    </section>
  `
}
