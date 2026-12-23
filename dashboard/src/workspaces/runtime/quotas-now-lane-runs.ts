/**
 * Quotas · 지금, under the turns: the Exact lane runs open now (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D13). One row
 * per run: the lane, who asked or what it reviews, and when it started.
 * Oldest first, so a new run joins at the bottom and the rows above keep
 * their place. Only an Admin reads the run list; another session sees no
 * block.
 */

import { html } from '../../lib/html'
import { useMemo } from 'react'
import { formatObserved, type Observed } from '../../core'
import { resolveCopy } from '../../lib/copy'
import { formatRelativeSec } from '../../lib/format-time'
import type { LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'
import { useNowMs } from '../keepers/turn-elapsed'
import {
  formatQuotaClock,
  formatQuotaInstant,
  freshnessText,
  tabFreshness,
} from './quotas-freshness'
import { readNotice } from './quotas-overview-parts'
import {
  LANE_RUNS_RUNTIME_NOTE,
  LANE_RUNS_UNCOUNTED_NOTE,
  NO_REQUESTER,
  runningLaneRunsView,
  type RunningLaneRunRow,
} from './running-lane-runs-view'
import './quotas-now-running.css'

export interface NowLaneRunsProps {
  readonly runs: Observed<LaneRunsResponse>
}

function LaneRunLine(props: { readonly row: RunningLaneRunRow; readonly nowSec: number }) {
  const { row, nowSec } = props
  return html`
    <li className="qo-now-lane-run" data-testid=${`qo-now-lane-run-${row.runId}`}>
      <span className="qo-now-lane-run-lane">${resolveCopy(row.job)}</span>
      <span className="qo-now-lane-run-requester">${row.requester ?? NO_REQUESTER}</span>
      <span className="qo-now-turn-moved tnum" title=${formatQuotaInstant(row.startedAt, nowSec)}>
        ${formatQuotaClock(row.startedAt, nowSec)} 시작
        <span className="qo-now-turn-ago"> (${formatRelativeSec(Math.max(0, Math.round(nowSec - row.startedAt)))})</span>
      </span>
    </li>
  `
}

export function NowLaneRuns(props: NowLaneRunsProps) {
  const { runs } = props
  const view = useMemo(() => (runs.kind === 'value' ? runningLaneRunsView(runs.data) : null), [runs])
  // "n분 전" moves while a run is open.
  const nowSec = useNowMs(view !== null && view.rows.length > 0) / 1000
  // A session that is not Admin reads no run list.
  if (runs.kind === 'absent') return null
  // A failed re-read keeps the last rows and says so above them, with the
  // last success; a failure with nothing kept says ✕ (D11). Both carry the
  // reason. The words are the tab head's, for this read alone. The head
  // already alerts a kept value's failure, so here it is a status, said once.
  const failure = runs.kind === 'failed' || (runs.kind === 'value' && runs.refreshError !== undefined)
    ? freshnessText(tabFreshness([runs]), nowSec)
    : null

  return html`
    <section className="qo-section qo-now-lane-runs" data-testid="qo-now-lane-runs" aria-label="지금 도는 내부 작업">
      <header className="qo-head">
        <h2>내부 작업</h2>
        ${view !== null && html`
          <div className="qo-aside">
            <span className="qo-now-running-head tnum" data-testid="qo-now-lane-runs-head">도는 것 ${view.total}</span>
          </div>
        `}
      </header>
      ${runs.kind === 'loading' && readNotice({ kind: 'unread', text: freshnessText({ kind: 'unread' }, nowSec) })}
      ${failure !== null && runs.kind === 'failed' && readNotice({ kind: 'failed', message: failure })}
      ${failure !== null && runs.kind === 'value' && html`
        <p className="qo-note qo-note-failed" role="status" data-testid="qo-now-lane-runs-kept-failure">${failure}</p>
      `}
      ${runs.kind === 'unreported' && readNotice({ kind: 'unread', text: formatObserved(runs) })}
      ${view !== null && html`
        ${view.older > 0 && html`
          <p className="qo-now-note" data-testid="qo-now-lane-runs-older">더 오래된 작업 ${view.older}</p>
        `}
        ${view.rows.length > 0 && html`
          <ul className="qo-now-lane-run-rows" data-testid="qo-now-lane-runs-list" role="list">
            ${view.rows.map((row) => html`<${LaneRunLine} key=${row.key} row=${row} nowSec=${nowSec} />`)}
          </ul>
        `}
        <p className="qo-now-note" data-testid="qo-now-lane-runs-runtime">${LANE_RUNS_RUNTIME_NOTE}</p>
        <p className="qo-now-note" data-testid="qo-now-lane-runs-uncounted">${LANE_RUNS_UNCOUNTED_NOTE}</p>
      `}
    </section>
  `
}
