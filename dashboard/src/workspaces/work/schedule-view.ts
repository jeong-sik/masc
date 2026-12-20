import { html } from '../../lib/html'
import { type ReactNode, type RefObject, useState } from 'react'
import { KeeperBadge } from '../../components/keeper-badge'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { ShellIcon } from '../../shell/icons'
import {
  dispatchOutcome, isTerminalSchedule, latestScheduleObservation, observedKeeperReaction, runStatus,
  scheduleRepeatLabel, scheduleRunFailure, scheduleStatus, scheduleTime, scheduleTimeParts, turnOutcome,
  type ScheduleDetail, type ScheduleLabel, type ScheduleProjection, type ScheduleRow, type ScheduleRun,
} from './schedule-observation'
// The badge and clock styles, so a screen outside Work can draw them.
import './work.css'
import './schedule.css'

export function ScheduleTime({ at }: { readonly at: string | null }) {
  return at ? html`<time className="tnum" dateTime=${at}>${scheduleTime(at)}</time>` : '—'
}

export function ScheduleClock({ at }: { readonly at: string | null }) {
  if (at === null) return html`<span className="wk-schedule-clock">—</span>`
  const { clock, date, zone } = scheduleTimeParts(at)
  return html`
    <time className="tnum wk-schedule-clock" dateTime=${at} title=${scheduleTime(at)}>
      <span className="wk-schedule-clock-value">${clock}</span>
      <span className="wk-schedule-clock-date"><span>${date}</span><span>${zone}</span></span>
    </time>
  `
}

export function ScheduleBadge({ label }: { readonly label: ScheduleLabel }) {
  const [text, tone] = label
  const icon = tone === 'ok' ? 'check' : tone === 'err' ? 'x' : tone === 'warn' ? 'alert' : tone === 'info' ? 'pulse' : null
  return html`<span className=${`wk-badge wk-badge--${tone}`}>${icon && html`<${ShellIcon} name=${icon} size=${11} />`}${text}</span>`
}

export function ScheduleScopeSummary({ page }: {
  readonly page: Extract<ScheduleProjection, { state: 'available' }>
}) {
  const { active, due, delivered, terminalWithoutSuccess } = page.counts
  return html`
    <div className="wk-schedule-summary">
      <dl className="wk-schedule-metrics">
        <div><dt>활성 예약</dt><dd>${active ?? '—'}</dd></div>
        <div data-tone="warn"><dt>예정 시각 도달</dt><dd>${due ?? '—'}</dd></div>
        <div data-tone="ok"><dt>보존된 전달 성공</dt><dd>${delivered ?? '—'}</dd></div>
        <div data-tone="idle"><dt>보존된 실패·취소·정리</dt><dd>${terminalWithoutSuccess ?? '—'}</dd></div>
      </dl>
    </div>
  `
}

function RunTimeline({ run }: { readonly run: ScheduleRun }) {
  const r = observedKeeperReaction(run)
  const [dispatchLabel, dispatchTone] = dispatchOutcome(run)
  const observationReason = run.reaction?.reason
  const outcome = r?.outcome ?? null
  const outcomeTone = outcome === 'completed' ? 'ok' : outcome === 'failed' ? 'err' : 'info'
  type Event = readonly [label: string, at: string | null, tone: ScheduleLabel[1]]
  const events: readonly Event[] = [
    ['회차 예정', run.dueAt, 'idle'],
    ['전달 시도 시작', run.dispatchStartedAt, 'info'],
    [dispatchLabel, run.dispatchFinishedAt, dispatchTone],
    ['Keeper 턴 시작', r?.turnStartedAt ?? null, 'info'],
    [turnOutcome(outcome), r?.turnFinishedAt ?? null, outcomeTone],
    ['큐 처리 확인', r?.ackAt ?? null, 'info'],
    ['큐 취소', r?.cancelledAt ?? null, 'idle'],
  ]
  const observed = events
    .filter((event): event is readonly [string, string, ScheduleLabel[1]] => event[1] !== null)
    .sort((a, b) => a[1].localeCompare(b[1]))
  return html`
    <ol className="wk-schedule-timeline">
      ${observed.map(([label, at, tone]) => html`
        <li key=${label} data-tone=${tone}><span>${label}</span><${ScheduleTime} at=${at} /></li>
      `)}
    </ol>
    ${run.error && html`
      <p className=${dispatchTone === 'err' ? 'wk-notice wk-notice--err' : 'wk-notice'}>${run.error}</p>
    `}
    ${observationReason && html`<p className="wk-notice wk-notice--warn">${observationReason}</p>`}
  `
}

function holdLabel(kind: string): string {
  switch (kind) {
    case 'waiting_until': return '예약 전달 시각 대기'
    case 'previous_occurrence_unconsumed': return '이전 회차 처리 대기'
    default: return kind
  }
}

function queueStatusForRun(row: ScheduleRow, run: ScheduleRun): ScheduleRow['queueStatus'] {
  return row.lastWake === run || (run.attemptId !== null && row.lastWake?.attemptId === run.attemptId)
    ? row.queueStatus : null
}

function ScheduleResults({ row, detail }: {
  readonly row: ScheduleRow
  readonly detail: ScheduleDetail | null
}) {
  const current = detail?.wakes ?? (row.lastWake ? [row.lastWake] : [])
  const previous = detail?.priorWakes ?? []
  const byRecent = [
    ...current.map(run => ({ run, previous: false })),
    ...previous.map(run => ({ run, previous: true })),
  ].sort((a, b) => (b.run.dispatchStartedAt ?? b.run.dueAt ?? '')
    .localeCompare(a.run.dispatchStartedAt ?? a.run.dueAt ?? ''))
  const latest = byRecent[0]
  const lastObservedAt = latest ? latestScheduleObservation(latest.run) : null
  const failure = byRecent.flatMap(observation => {
    const failure = scheduleRunFailure(observation.run)
    return failure ? [{ ...failure, previous: observation.previous }] : []
  }).sort((a, b) => (b.at ?? '').localeCompare(a.at ?? ''))[0]
  return html`
    <div className="wk-schedule-results">
      <section className="wk-schedule-result">
        <h3>최근 회차</h3>
        ${latest ? html`
          <${ScheduleBadge} label=${runStatus(latest.run, queueStatusForRun(row, latest.run))} />
          ${lastObservedAt && html`<${ScheduleTime} at=${lastObservedAt} />`}
          ${latest.previous && html`<small>이전 설정의 실행</small>`}
        ` : html`<span className="wk-schedule-result-note">${detail ? '보존된 회차 없음' : '확인된 최근 회차 없음'}</span>`}
      </section>
      <section className="wk-schedule-result" data-tone=${failure ? 'err' : undefined}>
        <h3>최근 실패</h3>
        ${failure ? html`
          <${ScheduleBadge} label=${[failure.label, 'err']} />
          ${failure.at && html`<${ScheduleTime} at=${failure.at} />`}
          <p>${failure.reason ?? '실패 사유 기록 없음'}</p>
          ${failure.previous && html`<small>이전 설정의 실행</small>`}
        ` : html`<span className="wk-schedule-result-note">${detail ? '보존된 실패 기록 없음' : '확인된 실패 기록 없음'}</span>`}
      </section>
    </div>
  `
}

/** What the time shown for a schedule (`nextDueAt ?? dueAt`) is the time of. */
export function scheduleDueLabel(row: ScheduleRow): string {
  if (isTerminalSchedule(row.status)) return '마지막 예정 시각'
  const watch = row.definition?.kind === 'keeper' ? row.definition.watch : null
  return watch ? 'GitHub 완료 대기 마감' : row.nextDueAt ? '다음 예정' : '현재 회차 예정 시각'
}

export function ScheduleOverview({ row, detail, actions }: {
  readonly row: ScheduleRow
  readonly detail: ScheduleDetail | null
  readonly actions: ReactNode
}) {
  const watch = row.definition?.kind === 'keeper' ? row.definition.watch : null
  const terminal = isTerminalSchedule(row.status)
  const repeat = scheduleRepeatLabel(row)
  return html`
    <header className="wk-schedule-detail-head">
      <div className="wk-min-w-0">
        <h2>${row.summary ?? row.scheduleId}</h2>
        ${row.summary && html`<div className="mono wk-sub-id" title=${row.scheduleId}>${row.scheduleId}</div>`}
      </div>
      <div className="wk-schedule-detail-controls">
        <${ScheduleBadge} label=${scheduleStatus(row.status)} />
        ${actions}
      </div>
    </header>
    <div className="wk-schedule-hero">
      <div className="wk-schedule-hero-content">
        <span className="wk-schedule-hero-label">${scheduleDueLabel(row)}</span>
        <${ScheduleClock} at=${row.nextDueAt ?? row.dueAt} />
        ${terminal && html`<span className="wk-schedule-hero-repeat">다음 예정 없음</span>`}
        ${repeat && html`<span className="wk-schedule-hero-repeat">
          <${ShellIcon} name="refresh" size=${13} />${repeat}
        </span>`}
      </div>
      <div className="wk-schedule-calendar" aria-hidden="true">
        <div className="wk-schedule-calendar-plane"><i></i><i></i><i></i></div>
      </div>
    </div>
    <dl className="wk-schedule-meta">
      <div>
        <dt>실행 대상</dt>
        <dd>${row.keeperName
          ? html`<${KeeperBadge} id=${row.keeperName} size="sm" />`
          : row.target ?? '—'}</dd>
      </div>
      <div>
        <dt>최초 등록${row.requestedBy && ' · ' + row.requestedBy}</dt>
        <dd>${row.createdAt ? html`<${ScheduleTime} at=${row.createdAt} />` : '등록 시각 기록 없음'}</dd>
      </div>
      ${row.editedAt && html`<div><dt>마지막 수정</dt><dd><${ScheduleTime} at=${row.editedAt} /></dd></div>`}
      ${row.createdAt === null && row.requestedAt && html`
        <div><dt>기록된 요청 시각</dt><dd><${ScheduleTime} at=${row.requestedAt} /></dd></div>
      `}
      ${row.expiresAt && html`<div><dt>만료 시각</dt><dd><${ScheduleTime} at=${row.expiresAt} /></dd></div>`}
      ${watch && !terminal && html`
        <div><dt>조기 실행 조건</dt><dd><a href=${watch.url} target="_blank" rel="noopener noreferrer">
          ${watch.field === 'until_github_run' ? 'GitHub 실행 완료' : 'GitHub 체크 완료'}</a></dd></div>
      `}
      ${row.cancellation && html`
        <div><dt>취소${row.cancellation.by && ' · ' + row.cancellation.by}</dt>
          <dd><${ScheduleTime} at=${row.cancellation.at} />${row.cancellation.reason && html`<br /><span>${row.cancellation.reason}</span>`}</dd></div>
      `}
    </dl>
    <${ScheduleResults} row=${row} detail=${detail} />
    ${row.hold && html`
      <p className="wk-notice wk-notice--info">${holdLabel(row.hold.kind)}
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
    <div className="wk-schedule-payloads" ref=${panelRef} tabIndex="-1">
      ${row.message !== null && html`
        <section className="wk-schedule-payload">
          <h3><${ShellIcon} name="knowledge" size=${16} />예약 프롬프트</h3>
          <pre className="wk-schedule-prompt">${row.message}</pre>
        </section>
      `}
      ${row.action !== undefined && html`
        <section className="wk-schedule-payload">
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
  const [failureOnly, setFailureOnly] = useState(false)
  const current = detail?.wakes ?? (row.lastWake ? [row.lastWake] : [])
  const previous = detail?.priorWakes ?? []
  if (detail === null && current.length === 0) return null
  const groups = previous.length === 0
    ? [{ label: null, prior: false, wakes: current }]
    : [{ label: '현재 설정', prior: false, wakes: current }, { label: '이전 설정', prior: true, wakes: previous }]
  const shown = groups.map(group => ({
    ...group, wakes: failureOnly ? group.wakes.filter(wake => scheduleRunFailure(wake) !== null) : group.wakes,
  }))
  const count = current.length + previous.length
  return html`
    <section className="wk-schedule-history">
      <header className="wk-schedule-history-head">
        <h3><${ShellIcon} name="pulse" size=${16} />${detail ? '회차 원장' : '최근 회차'}</h3>
        ${detail && count > 0 && html`
          <div className="wk-chips wk-schedule-switch" role="group" aria-label="회차 원장 필터">
            <button type="button" className="wk-chip" aria-pressed=${!failureOnly} onClick=${() => setFailureOnly(false)}>전체</button>
            <button type="button" className="wk-chip" aria-pressed=${failureOnly} onClick=${() => setFailureOnly(true)}>실패만</button>
          </div>
        `}
      </header>
      ${detail && html`
        <p className="wk-schedule-coverage">
          보존된 실행 기록 ${count}건
          ${detail.retention !== null && ` · 종료 회차 최대 ${detail.retention}건 보존`}
        </p>
      `}
      ${shown.every(group => group.wakes.length === 0) && html`
        <p className="wk-schedule-result-note">${failureOnly ? '보존된 실패 없음' : '보존된 회차 없음'}</p>
      `}
      ${shown.filter(group => group.wakes.length > 0).map(group => html`
        <div className="wk-schedule-run-group" key=${group.label ?? 'runs'}>
          ${group.label && html`<h4>${group.label}</h4>`}
          ${group.wakes.map((wake, index) => {
            const label = runStatus(wake, queueStatusForRun(row, wake))
            return html`
              <details className="wk-schedule-run" data-tone=${label[1]} key=${wake.attemptId ?? index}
                open=${index === 0 && (!group.prior || failureOnly || current.length === 0)}>
                <summary>
                  <span className="wk-schedule-run-time">
                    <${ShellIcon} name="chevron" size=${14} />
                    <${ScheduleTime} at=${wake.dueAt} />
                  </span>
                  <${ScheduleBadge} label=${label} />
                </summary>
                <${RunTimeline} run=${wake} />
              </details>
            `
          })}
        </div>
      `)}
    </section>
  `
}
