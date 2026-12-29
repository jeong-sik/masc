import type { Collaboration, CollaborationBranch } from '../../api/keeper-turn-collaboration'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { ForkIntakeDetails } from './patchbay-fork-intake'
import { delegateExecutions, overlapOfDelegates } from '../../patchbay/run-context'

const states: Record<CollaborationBranch['state'], string> = {
  QUEUED: '접수', RUNNING: '실행 중', SUCCEEDED: '작업 성공', FAILED: '작업 실패', CANCELLED: '취소',
  UNKNOWN: '작업 상태 미확인', '%future added value': '알 수 없는 상태',
}
const duration = (n: number) => n.toLocaleString('ko-KR', { maximumFractionDigits: 3 }) + '초'
const label = (ref: string) => ref.includes('#') ? ref.slice(ref.lastIndexOf('#')) : ref
type Visit = (keeper: string, ref: string) => void

function executionLabel(row: CollaborationBranch, visit: Visit) {
  const run = row.execution
  if (!run) return html`<strong>${row.peer}</strong>`
  return html`
    <button type="button" className="pb-btn" title=${run.turnRef}
      onClick=${() => visit(row.peer, run.turnRef)}>${row.peer} ${label(run.turnRef)} ↗</button>
  `
}

function PeerTimeline({ rows }: { readonly rows: Collaboration['branches'] }) {
  const summary = overlapOfDelegates(rows)
  const { observed, pending, zero, missing } = delegateExecutions(rows)
  const skipped = [
    pending ? '대기·실행 중인 작업 ' + pending + '건' : '',
    zero ? '시작과 끝이 같은 턴 ' + zero + '건' : '',
    missing ? '시간 미확인 작업 ' + missing + '건' : '',
  ].filter(Boolean)
  const note = skipped.length ? html`<p role="note">동시 실행 계산에서 제외 · ${skipped.join(' · ')}</p>` : null
  const first = observed[0]?.run.openedAt
  if (first === undefined) return note
  const span = Math.max(...observed.map(({ run }) => run.closedAt)) - first
  const at = (t: number) => span > 0 ? (t - first) * 100 / span + '%' : '0%'
  return html`
    <figure className="pb-swarm-time">
      <figcaption>확인된 실행 ${summary.count}턴 · 동시 실행 최대 ${summary.peak}턴 · 겹친 시간 ${duration(summary.overlapped)}</figcaption>
      ${observed.map(({ row, run }) => html`
        <div key=${row.peer + row.operationRef}>
          <span>${row.peer} ${label(run.turnRef)}</span>
          <span className="pb-context-track" title=${formatDateTimeKo(run.openedAt, true) + ' → ' + formatDateTimeKo(run.closedAt, true)}>
            <i style=${{ left: at(run.openedAt), width: span > 0 ? (run.closedAt - run.openedAt) * 100 / span + '%' : '0%' }} />
          </span>
          <span>${duration(run.closedAt - run.openedAt)}</span>
        </div>
      `)}
      <p>실행 시간 합 ${duration(summary.total)} · 한 턴 이상 실행한 시간 ${duration(summary.duration)}.
        여러 작업이 같은 턴에 묶이면 한 번만 셉니다.</p>
      ${note}
    </figure>
  `
}

export function Swarm({ keeper, refId, data, visit }: {
  readonly keeper: string
  readonly refId: string
  readonly data: Collaboration | null
  readonly visit: Visit
}) {
  return html`
    <section className="pb-swarm" aria-label="위임과 결과 수신">
      <header><strong>Swarm · 위임과 결과 수신</strong><span>${keeper} ${label(refId)}</span></header>
      ${!data ? html`<p role="note">이 턴의 위임 기록을 확인할 수 없습니다.</p>` : html`
        ${!data.branches.length && html`<p>조회 범위에서 확인된 위임과 수신 기록이 없습니다.</p>`}
        ${data.branches.map(row => {
          const sent = row.relation === 'DISPATCHED'
          return html`
            <article key=${JSON.stringify([row.relation, row.operationRef, row.peer])}>
              <div>
                <strong>${sent ? '위임' : '이전 위임의 답변'}</strong>
                <code title=${row.operationRef}>${row.operationRef.slice(0, 10)}</code>
                ${row.createdAt != null && html`<span>접수 ${formatDateTimeKo(row.createdAt, true)}</span>`}
              </div>
              <div>
                ${executionLabel(row, visit)}
                <span>${states[row.state]}</span>
                ${row.startedAt != null && html`<span>시작 ${formatDateTimeKo(row.startedAt, true)}</span>`}
                ${row.settledAt != null && html`<span>종료 ${formatDateTimeKo(row.settledAt, true)}</span>`}
                ${row.execution && row.execution.closedAt < row.execution.openedAt && html`<span>시각 역전</span>`}
              </div>
              <div>
                ${!sent ? html`<strong>이 턴이 결과를 받음</strong>`
                  : row.returns.length ? row.returns.map(back => html`
                    <button type="button" className="pb-btn" key=${back.turnRef} title=${back.turnRef}
                      onClick=${() => visit(keeper, back.turnRef)}>${keeper} ${label(back.turnRef)} 수신 ↗</button>
                    <span key=${back.turnRef + '.at'}>${formatDateTimeKo(back.openedAt, true)}</span>
                  `) : html`<span>결과 수신 미확인</span>`}
              </div>
            </article>
          `
        })}
        <${PeerTimeline} rows=${data.branches} />
        ${data.partial && html`<p role="note">읽지 못한 작업 또는 조회 범위 밖의 턴이 있어 일부 경로가 빠질 수 있습니다.</p>`}
      `}
      <${ForkIntakeDetails} keeper=${keeper} parent=${refId} visit=${visit} />
    </section>
  `
}
