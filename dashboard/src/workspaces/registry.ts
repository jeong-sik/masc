/**
 * Lazy Workspace Registry for Proposal A+ (All 8 Workspaces).
 *
 * - Re-exports the shared `WorkspaceViewProps` / `WorkspaceInspectPayload` contract.
 * - Lazily loads all 8 workspaces (`pulse`, `work`, `knowledge`, `keepers`,
 *   `runtime`, `infra`, `settings`, `account`) so first-load JS/CSS stays strictly
 *   bounded to the shell + vendor runtime.
 */

import { createPreloadableLazy, type PreloadableLazy } from '../lib/lazy-component'
import { KEEPER_TIMELINE } from '../routes/router'
import { connectorTimeline } from './keepers/connector-timeline-entry'
import { preloadWorkSubroute } from './work/subroutes'
import type {
  WorkspaceComponent,
  WorkspaceId,
  WorkspaceInspectPayload,
  WorkspaceLoaderEntry,
  WorkspaceViewProps,
} from './types'

export type {
  WorkspaceComponent,
  WorkspaceId,
  WorkspaceInspectPayload,
  WorkspaceLoaderEntry,
  WorkspaceViewProps,
}

export const WORKSPACE_LOADERS: Readonly<Record<WorkspaceId, WorkspaceLoaderEntry>> = Object.freeze({
  lanes: {
    id: 'lanes',
    title: '1 Lanes',
    preloadSubroute: async (subroute: string) => {
      const mod = await import('./lanes/index')
      await mod.preloadLanesSubroute(subroute)
    },
    load: async () => {
      const mod = await import('./lanes/index')
      return { default: mod.LanesWorkspace }
    },
  },
  work: {
    id: 'work',
    title: '2 Work',
    preloadSubroute: preloadWorkSubroute,
    load: async () => {
      const mod = await import('./work/index')
      return { default: mod.WorkWorkspace }
    },
  },
  keepers: {
    id: 'keepers',
    title: '3 Keepers',
    preloadSubroute: async (subroute: string) => {
      if (subroute === KEEPER_TIMELINE.id) await connectorTimeline.preload()
    },
    load: async () => {
      const mod = await import('./keepers/index')
      return { default: mod.KeepersWorkspace }
    },
  },
  knowledge: {
    id: 'knowledge',
    title: '4 Knowledge',
    load: async () => {
      const mod = await import('./knowledge/index')
      return { default: mod.KnowledgeWorkspace }
    },
  },
  observability: {
    id: 'observability',
    title: '5 Observability',
    preloadSubroute: async (subroute: string) => {
      const mod = await import('./observability/index')
      await mod.preloadObservabilitySubroute(subroute)
    },
    load: async () => {
      const mod = await import('./observability/index')
      return { default: mod.ObservabilityWorkspace }
    },
  },
  settings: {
    id: 'settings',
    title: 'Settings',
    load: async () => {
      const mod = await import('./settings/index')
      return { default: mod.SettingsWorkspace }
    },
  },
  account: {
    id: 'account',
    title: 'Account',
    load: async () => {
      const mod = await import('./account/index')
      return { default: mod.AccountWorkspace }
    },
  },
})

const workspaceViews = new Map<WorkspaceId, PreloadableLazy<WorkspaceViewProps>>()
const subroutePreloaders = new Map<WorkspaceId, (subroute: string) => void>()

export function registerSubroutePreloader(
  id: WorkspaceId,
  preloader: (subroute: string) => void,
): void {
  subroutePreloaders.set(id, preloader)
}

export function preloadEntrySubroute(id: WorkspaceId, subroute: string): void {
  void WORKSPACE_LOADERS[id].preloadSubroute?.(subroute).catch(() => {})
}

export function preloadWorkspaceSubroute(id: WorkspaceId, subroute: string): void {
  preloadEntrySubroute(id, subroute)
  subroutePreloaders.get(id)?.(subroute)
}

export class WorkspaceLoadError extends Error {
  constructor(cause: unknown) {
    super(cause instanceof Error ? cause.message : String(cause), { cause })
  }
}

// One loader per workspace for its whole life. A view whose code has arrived
// renders at once. A `React.lazy` view suspends on its first render even then,
// and React holds a revealed boundary until 300ms after its fallback appeared,
// so every effect in the view, and every read it starts, would wait as well.
// A failed load is not kept: the next preload, or the next render after the
// error boundary has shown the failure, loads again.
function workspaceView(id: WorkspaceId): PreloadableLazy<WorkspaceViewProps> {
  let view = workspaceViews.get(id)
  if (!view) {
    view = createPreloadableLazy(async () => {
      try {
        return (await WORKSPACE_LOADERS[id].load()).default
      } catch (error) {
        throw new WorkspaceLoadError(error)
      }
    })
    workspaceViews.set(id, view)
  }
  return view
}

/** Starts loading a workspace's code without mounting it, for example while the session is probed. */
export function preloadWorkspace(id: WorkspaceId): void {
  void workspaceView(id).preload().catch(() => {})
}

export function getWorkspaceComponent(id: WorkspaceId): WorkspaceComponent {
  return workspaceView(id).Component
}

export function resetWorkspaceRegistryForTests(): void {
  workspaceViews.clear()
}
