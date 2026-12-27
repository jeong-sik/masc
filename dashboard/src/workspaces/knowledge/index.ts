/**
 * `3 Knowledge` Workspace Entry (`dashboard/src/workspaces/knowledge/index.ts`)
 *
 * L1 subroutes: `board | wiki | artifacts | memory | skills`.
 */

import { html } from '../../lib/html'
import { Suspense } from 'react'
import './knowledge.css'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { registerSubroutePreloader } from '../subroute-preloaders'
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
const skillsTab = createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./skills-tab')).SkillsTab)

export function preloadKnowledgeSubroute(subroute: KnowledgeSubroute | string): Promise<void> {
  switch (normalizeKnowledgeSubroute(subroute)) {
    case 'wiki':
      return wikiTab.preload()
    case 'artifacts':
      return artifactsTab.preload()
    case 'memory':
      return memoryTab.preload()
    case 'skills':
      return skillsTab.preload()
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

  return html`
    <section className="kn-root" aria-label="지식 작업 공간">
      <div className="kn-body">
        ${activeTab === 'board' && html`<${BoardTab} ...${props} />`}
        ${activeTab !== 'board' && html`
          <${Suspense} fallback=${null}>
            ${activeTab === 'wiki' && html`<${wikiTab.Component} ...${props} />`}
            ${activeTab === 'artifacts' && html`<${artifactsTab.Component} ...${props} />`}
            ${activeTab === 'memory' && html`<${memoryTab.Component} ...${props} />`}
            ${activeTab === 'skills' && html`<${skillsTab.Component} ...${props} />`}
          <//>
        `}
      </div>
    </section>
  `
}
