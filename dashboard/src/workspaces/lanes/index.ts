import { html } from '../../lib/html'
import { Suspense } from 'react'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { MUSIC_STUDIO_SEGMENT, ROUTE } from '../../routes/paths'
import { WorkspaceLoading } from '../workspace-loading'
import type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'

const AddonsView = createPreloadableLazy<WorkspaceViewProps>(
  async () => (await import('../runtime/addons-tab')).AddonsTab,
)
const MusicStudio = createPreloadableLazy<{ installationId: string }>(
  async () => (await import('../runtime/music-studio')).MusicStudio,
)

export type { WorkspaceInspectPayload, WorkspaceViewProps }

export type LanesSubroute = 'workflows' | 'addons'

export function normalizeLanesSubroute(raw: string): LanesSubroute {
  return raw === 'addons' ? 'addons' : 'workflows'
}

export async function preloadLanesSubroute(subroute: string): Promise<void> {
  if (normalizeLanesSubroute(subroute) === 'addons') {
    await AddonsView.preload()
  }
}

function WorkflowsPlaceholder(props: WorkspaceViewProps) {
  return html`
    <section className="ap-card" data-workspace="lanes" data-testid="lanes-workflows-root">
      <header>
        <h1 className="ap-card-title">Lanes · 작업 흐름과 도달</h1>
        <p className="ap-muted">
          Schedule, Add-on 모듈, Keeper, Goal/Task를 느슨하게 이어 실행 상태와 도달을 확인합니다.
        </p>
      </header>
      <div className="ap-placeholder-actions">
        <button type="button" className="btn-primary" onClick=${() => props.onNavigate(ROUTE.lanesAddons)}>
          Add-on 모듈 랙 열기
        </button>
        <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.workGoals)}>
          Goals 보기
        </button>
        <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.keepers)}>
          Keepers 보기
        </button>
      </div>
    </section>
  `
}

export function LanesWorkspace(props: WorkspaceViewProps) {
  const active = normalizeLanesSubroute(props.subroute)
  if (active === 'addons') {
    return html`
      <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
        ${props.entityTab === MUSIC_STUDIO_SEGMENT && props.entityId !== undefined
          ? html`<${MusicStudio.Component} installationId=${props.entityId} />`
          : html`<${AddonsView.Component} ...${props} subroute="addons" />`}
      <//>
    `
  }
  return html`<${WorkflowsPlaceholder} ...${props} />`
}

export default LanesWorkspace
