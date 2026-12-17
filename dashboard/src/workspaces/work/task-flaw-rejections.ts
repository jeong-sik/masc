// A Task's rejections that named flaws, in the Task's detail.
//
// A verifier that rejects with flaws names each one: a short id and one line
// on what is wrong. The server compares each rejection with the chain's
// baseline, the latest earlier rejection that came first or shrank, and
// stores the result with the rejection. A rejection whose flaws did not
// shrink rings verdict_stopped on a patch. Here it shows the baseline's flaws
// and marks each of its own flaws the baseline did not have.

import { html } from '../../lib/html'
import { formatRelativeTime } from '../../lib/format-time'
import type { CompletionAuthorityKind, TaskFlawProgress, TaskFlawRejection, TaskFlawRejections } from './types'

interface ProgressBadge {
  readonly label: string
  readonly tone: string
}

function progressBadge(progress: TaskFlawProgress): ProgressBadge {
  switch (progress.kind) {
    case 'first': return { label: '첫 반려', tone: 'wk-badge--info' }
    case 'shrunk': return { label: '결함 줄어듦', tone: 'wk-badge--ok' }
    case 'not_shrinking': return { label: '결함 줄지 않음', tone: 'wk-badge--err' }
  }
}

function authorityLabel(kind: CompletionAuthorityKind): string {
  switch (kind) {
    case 'system_llm_agent': return '에이전트'
    case 'human_operator': return '운영자'
  }
}

function FlawRejectionRow({ row }: { readonly row: TaskFlawRejection }) {
  const badge = progressBadge(row.progress)
  const baseline = row.progress.kind === 'not_shrinking' ? row.progress.previous : null
  const baselineIds = new Set(baseline?.map((flaw) => flaw.id))
  return html`
    <li data-testid="task-flaw-rejection">
      <div>
        <span className=${`wk-badge ${badge.tone}`}>${badge.label}</span>
        ${' '}<span className="mono">${row.verificationId}</span>
        ${` · ${authorityLabel(row.authorityKind)} ${row.authorityActor} · `}
        <span title=${row.rejectedAt}>${formatRelativeTime(row.rejectedAt)}</span>
      </div>
      <ul>
        ${row.flaws.map((flaw) => html`
          <li key=${flaw.id}>
            <span className="mono">${flaw.id}</span>${` ${flaw.description}`}
            ${baseline !== null && !baselineIds.has(flaw.id)
              && html` <span className="wk-badge wk-badge--warn" data-testid="task-flaw-new">새 결함</span>`}
          </li>
        `)}
      </ul>
      ${baseline !== null && html`
        <div data-testid="task-flaw-baseline">
          기준 반려의 결함: <span className="mono">${baseline.map((flaw) => flaw.id).join(', ')}</span>
        </div>
      `}
    </li>
  `
}

/** Nothing while no rejection named flaws. */
export function TaskFlawRejectionsSection({ rejections }: { readonly rejections: TaskFlawRejections }) {
  if (rejections.kind === 'unreadable') {
    return html`
      <div className="wk-notice wk-notice--warn" role="note" data-testid="task-flaw-rejections-unreadable">
        이 Task의 결함 반려 기록을 읽을 수 없습니다. 원본 검사에서 값을 확인하세요.
      </div>
    `
  }
  if (rejections.rows.length === 0) return null
  return html`
    <section className="wk-section" aria-label="결함 반려" data-testid="task-flaw-rejections">
      <h3 className="wk-section-title">결함 반려</h3>
      <ol className="wk-prose">
        ${rejections.rows.map((row) => html`<${FlawRejectionRow} key=${row.verificationId} row=${row} />`)}
      </ol>
    </section>
  `
}
