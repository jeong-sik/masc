/**
 * `3 Knowledge` Workspace Entry (`dashboard/src/workspaces/knowledge/index.ts`)
 *
 * L1 subroutes: `board | wiki | artifacts | memory`.
 *
 * While the account server reads a shared source, the workspace says it is read
 * only, and Memory, which would show this server's own records, is not mounted
 * (RFC accounts-read-a-running-installation 3.6).
 */

import { html } from 'htm/preact'
import { Suspense } from 'preact/compat'
import './knowledge.css'
import { authSession, isReadingSharedSource } from '../../core/auth'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { registerSubroutePreloader } from '../registry'
import { BoardTab } from './board-tab'
import {
  DocumentPageViewerHost,
  DocumentPageViewerModal,
  DocumentPreviewCard,
  closeDocumentPageViewer,
  openDocumentPageViewer,
} from './document-page-viewer'
import {
  normalizeKnowledgeSubroute,
  type KnowledgeSubroute,
  type WorkspaceInspectPayload,
  type WorkspaceViewProps,
} from './types'

const wikiTab = createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./wiki-tab')).WikiTab)
const artifactsTab = createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./artifacts-tab')).ArtifactsTab)
const memoryTab = createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./memory-tab')).MemoryTab)

export function preloadKnowledgeSubroute(subroute: KnowledgeSubroute | string): Promise<void> {
  switch (normalizeKnowledgeSubroute(subroute)) {
    case 'wiki':
      return wikiTab.preload()
    case 'artifacts':
      return artifactsTab.preload()
    case 'memory':
      return memoryTab.preload()
    default:
      return Promise.resolve()
  }
}

registerSubroutePreloader('knowledge', (subroute) => {
  void preloadKnowledgeSubroute(subroute).catch(() => {})
})

export type { WorkspaceInspectPayload, WorkspaceViewProps, KnowledgeSubroute }
export * from './types'
export {
  BoardTab,
  DocumentPageViewerHost,
  DocumentPageViewerModal,
  DocumentPreviewCard,
  closeDocumentPageViewer,
  openDocumentPageViewer,
}

export function KnowledgeWorkspace(props: WorkspaceViewProps) {
  const activeTab = normalizeKnowledgeSubroute(props.subroute)
  const shared = isReadingSharedSource(authSession.value)

  return html`
    <section class="kn-root" aria-label="Knowledge workspace">
      ${shared && html`
        <div class="kn-notice kn-notice--info" role="note">
          다른 설치를 읽기 전용으로 보는 중입니다.
        </div>
      `}
      <div class="kn-body">
        ${activeTab === 'board' && html`<${BoardTab} ...${props} />`}
        ${activeTab !== 'board' && html`
          <${Suspense} fallback=${null}>
            ${activeTab === 'wiki' && html`<${wikiTab.Component} ...${props} />`}
            ${activeTab === 'artifacts' && html`<${artifactsTab.Component} ...${props} />`}
            ${activeTab === 'memory' && (shared
              ? html`<div class="kn-notice kn-notice--info" role="note">
                  다른 설치를 읽는 동안에는 이 서버의 Memory 를 보여 주지 않습니다.
                </div>`
              : html`<${memoryTab.Component} ...${props} />`)}
          <//>
        `}
      </div>
    </section>
  `
}
