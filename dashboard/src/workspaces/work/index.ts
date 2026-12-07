/**
 * `2 Work` Workspace Entry (`dashboard/src/workspaces/work/index.ts`)
 *
 * L1 subroutes: `goals | tasks | inbox | candle`.
 */

import { html } from '../../lib/html'
import { Suspense, useMemo } from 'react'
import { RelayEnvironmentProvider } from 'react-relay'
import './work.css'
import { sessionEpoch } from '../../core/auth'
import { observerConnected } from '../../core/observer'
import { currentRoute } from '../../routes/router'
import { routedTaskFilter } from '../../routes/work-tasks-view'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { READ_LATE_AFTER_MS, useStayedTrue } from '../../core/late-read'
import { WorkspaceLoading } from '../workspace-loading'
import { startGoalsTabReads, useGoalsTabReads, type UnansweredRead } from './goals-tab-reads'
import { useWorkTaskSources } from './task-sources'
import { workTabs } from './subroutes'
import {
  normalizeWorkSubroute,
  type WorkSubroute,
  type WorkspaceInspectPayload,
  type WorkspaceViewProps,
} from './types'

export { preloadWorkSubroute } from './subroutes'

export type { WorkspaceInspectPayload, WorkspaceViewProps, WorkSubroute }
export * from './types'

function unansweredReadDetail(read: UnansweredRead): string | null {
  switch (read.kind) {
    case 'failed':
      return read.error.message
    case 'absent':
    case 'unreported':
      return read.reason === undefined ? null : read.reason
  }
}

/** The first Goal list read did not answer, so there is no list to show. */
function GoalsUnreadable(props: { readonly read: UnansweredRead }) {
  const detail = unansweredReadDetail(props.read)
  return html`
    <div className="wk-detail-pad">
      <div className="wk-notice wk-notice--err" role="alert">
        목표 목록 조회 불가${detail === null ? '' : ` · ${detail}`}
      </div>
      <${RefreshButton} onRefresh=${() => startGoalsTabReads('manual')} />
    </div>
  `
}

/**
 * The tab has no answer yet. A first read that stays out is offered again:
 * it has no time limit of its own.
 */
function GoalsReading(props: { readonly firstRead: 'not_started' | 'out' }) {
  const late = useStayedTrue(props.firstRead === 'out', READ_LATE_AFTER_MS)
  return html`
    <${WorkspaceLoading} />
    ${late ? html`
      <div className="wk-detail-pad">
        <${RefreshButton} onRefresh=${() => startGoalsTabReads('manual')} />
      </div>
    ` : null}
  `
}

export function GoalsTab(props: WorkspaceViewProps) {
  const opening = useGoalsTabReads()
  switch (opening.kind) {
    case 'reading':
      return html`<${GoalsReading} firstRead=${opening.firstRead} />`
    case 'not_permitted':
      return html`
        <div className="wk-detail-pad">
          <div className="wk-notice wk-notice--err" role="alert">이 계정은 목표 목록을 읽을 수 없습니다.</div>
        </div>
      `
    case 'unreadable':
      return html`<${GoalsUnreadable} read=${opening.read} />`
    // The query reference reads the Relay store it was prepared on, so the
    // tab is given that store.
    case 'readable':
      return html`
        <${RelayEnvironmentProvider} environment=${opening.environment}>
          <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
            <${workTabs.goals.Component} ...${props} queryRef=${opening.queryRef} />
          <//>
        <//>
      `
  }
}

export function WorkWorkspace(props: WorkspaceViewProps) {
  const activeTab = normalizeWorkSubroute(props.subroute)
  const tasksSelected = activeTab === 'tasks'
  const epoch = sessionEpoch.value
  // A fresh Observer handshake invalidates reads that preceded it. Choose one
  // owner for this visit. The tab still reads on mount when the stream is offline.
  const readsOwnedByWorkspace = useMemo(
    () => tasksSelected && routedTaskFilter(currentRoute.peek().query.view) !== 'schedules' && observerConnected.peek(),
    [tasksSelected, epoch],
  )
  useWorkTaskSources(readsOwnedByWorkspace)

  return html`
    <section className="wk-root" aria-label="Work workspace">
      <div className="wk-body">
        ${activeTab === 'goals' ? html`<${GoalsTab} key=${epoch} ...${props} />` : html`
          <${Suspense} fallback=${null}>
            ${activeTab === 'tasks' && html`<${workTabs.tasks.Component} ...${props} readsOwnedByWorkspace=${readsOwnedByWorkspace} />`}
            ${activeTab === 'inbox' && html`<${workTabs.inbox.Component} ...${props} />`}
            ${activeTab === 'candle' && html`<${workTabs.candle.Component} ...${props} />`}
          <//>
        `}
      </div>
    </section>
  `
}
