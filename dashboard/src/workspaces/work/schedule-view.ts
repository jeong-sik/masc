import { html } from 'htm/preact'
import type { ComponentChildren, RefObject } from 'preact'
import { useState } from 'preact/hooks'
import { KeeperBadge } from '../../components/keeper-badge'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { ShellIcon } from '../../shell/icons'
import {
  dispatchOutcome, isTerminalSchedule, latestScheduleObservation, observedKeeperReaction, runStatus,
  scheduleRunFailure, scheduleStatus, scheduleTime, scheduleTimeParts, turnOutcome,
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
  const icon = tone === 'ok' ? 'check' : tone === 'err' ? 'x' : tone === 'warn' ? 'alert' : tone === 'info' ? 'pulse' : null
  return html`<span class=${`wk-badge wk-badge--${tone}`}>${icon && html`<${ShellIcon} name=${icon} size=${11} />`}${text}</span>`
}

export function ScheduleScopeSummary({ page }: {
  readonly page: Extract<ScheduleProjection, { state: 'available' }>
}) {
  const { active, due, delivered, terminalWithoutSuccess } = page.counts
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
        <div data-tone="idle"><dt>보존된 실패·취소·정리</dt><dd>${terminalWithoutSuccess ?? '—'}</dd></div>
      </dl>
      ${page.rows.length > 0 && html`
        <p>이 페이지의 예약 ${page.rows.length}건 · 턴 시작만 관측 ${started} · 턴 완료 ${completed} · 턴 실패 ${failed}</p>
      `}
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
    <ol class="wk-schedule-timeline">
      ${observed.map(([label, at, tone]) => html`
        <li key=${label} data-tone=${tone}><span>${label}</span><${ScheduleTime} at=${at} /></li>
      `)}
    </ol>
    ${run.error && html`
      <p class=${dispatchTone === 'err' ? 'wk-notice wk-notice--err' : 'wk-notice'}>${run.error}</p>
    `}
    ${observationReason && html`<p class="wk-notice wk-notice--warn">${observationReason}</p>`}
  `
}

function holdLabel(kind: string): string {
  switch (kind) {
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
    <div class="wk-schedule-results">
      <section class="wk-schedule-result">
        <h3>최근 회차</h3>
        ${latest ? html`
          <${ScheduleBadge} label=${runStatus(latest.run, queueStatusForRun(row, latest.run))} />
          ${lastObservedAt && html`<${ScheduleTime} at=${lastObservedAt} />`}
          ${latest.previous && html`<small>이전 설정의 실행</small>`}
        ` : html`<span class="wk-schedule-result-note">${detail ? '보존된 회차 없음' : '확인된 최근 회차 없음'}</span>`}
      </section>
      <section class="wk-schedule-result" data-tone=${failure ? 'err' : undefined}>
        <h3>최근 실패</h3>
        ${failure ? html`
          <${ScheduleBadge} label=${[failure.label, 'err']} />
          ${failure.at && html`<${ScheduleTime} at=${failure.at} />`}
          <p>${failure.reason ?? '실패 사유 기록 없음'}</p>
          ${failure.previous && html`<small>이전 설정의 실행</small>`}
        ` : html`<span class="wk-schedule-result-note">${detail ? '보존된 실패 기록 없음' : '확인된 실패 기록 없음'}</span>`}
      </section>
    </div>
  `
}

export function ScheduleOverview({ row, detail, actions }: {
  readonly row: ScheduleRow
  readonly detail: ScheduleDetail | null
  readonly actions: ComponentChildren
}) {
  const watch = row.definition?.kind === 'keeper' ? row.definition.watch : null
  const terminal = isTerminalSchedule(row.status)
  return html`
    <header class="wk-schedule-detail-head">
      <div class="wk-min-w-0">
        <h2>${row.summary ?? row.scheduleId}</h2>
        ${row.summary && html`<div class="mono wk-sub-id" title=${row.scheduleId}>${row.scheduleId}</div>`}
      </div>
      <div class="wk-schedule-detail-controls">
        <${ScheduleBadge} label=${scheduleStatus(row.status)} />
        ${actions}
      </div>
    </header>
    <div class="wk-schedule-hero">
      <div class="wk-schedule-hero-content">
        <span class="wk-schedule-hero-label">${terminal ? '마지막 예정 시각'
          : watch ? 'GitHub 완료 대기 마감' : row.nextDueAt ? '다음 예정' : '현재 회차 예정 시각'}</span>
        <${ScheduleClock} at=${row.nextDueAt ?? row.dueAt} />
        ${terminal && html`<span class="wk-schedule-hero-repeat">다음 예정 없음</span>`}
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
    <section class="wk-schedule-history">
      <header class="wk-schedule-history-head">
        <h3><${ShellIcon} name="pulse" size=${16} />${detail ? '회차 원장' : '최근 회차'}</h3>
        ${detail && count > 0 && html`
          <div class="wk-chips wk-schedule-switch" role="group" aria-label="회차 원장 필터">
            <button type="button" class="wk-chip" aria-pressed=${!failureOnly} onClick=${() => setFailureOnly(false)}>전체</button>
            <button type="button" class="wk-chip" aria-pressed=${failureOnly} onClick=${() => setFailureOnly(true)}>실패만</button>
          </div>
        `}
      </header>
      ${detail && html`
        <p class="wk-schedule-coverage">
          보존된 실행 기록 ${count}건
          ${detail.retention !== null && ` · 종료 회차 최대 ${detail.retention}건 보존`}
        </p>
      `}
      ${shown.every(group => group.wakes.length === 0) && html`
        <p class="wk-schedule-result-note">${failureOnly ? '보존된 실패 없음' : '보존된 회차 없음'}</p>
      `}
      ${shown.filter(group => group.wakes.length > 0).map(group => html`
        <div class="wk-schedule-run-group" key=${group.label ?? 'runs'}>
          ${group.label && html`<h4>${group.label}</h4>`}
          ${group.wakes.map((wake, index) => {
            const label = runStatus(wake, queueStatusForRun(row, wake))
            return html`
              <details class="wk-schedule-run" data-tone=${label[1]} key=${wake.attemptId ?? index}
                open=${index === 0 && (!group.prior || failureOnly || current.length === 0)}>
                <summary>
                  <span class="wk-schedule-run-time">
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
