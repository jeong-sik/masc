/**
 * Lazy Workspace Registry for Proposal A+ (All 8 Workspaces).
 *
 * - Re-exports the shared `WorkspaceViewProps` / `WorkspaceInspectPayload` contract.
 * - Lazily loads all 8 workspaces (`pulse`, `work`, `knowledge`, `keepers`,
 *   `runtime`, `infra`, `settings`, `account`) so first-load JS/CSS stays strictly
 *   bounded to the shell + vendor runtime.
 */

import { lazy } from '../lib/html'
import { whenLoadFailureShown } from '../lib/lazy-component'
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

const lazyCache = new Map<WorkspaceId, WorkspaceComponent>()
const pendingLoads = new Map<WorkspaceId, Promise<{ default: WorkspaceComponent }>>()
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

function loadWorkspaceOnce(id: WorkspaceId): Promise<{ default: WorkspaceComponent }> {
  let pending = pendingLoads.get(id)
  if (!pending) {
    const loadPromise = WORKSPACE_LOADERS[id].load().then(
      (mod) => mod,
      (error) => {
        if (pendingLoads.get(id) === loadPromise) {
          pendingLoads.delete(id)
        }
        throw error
      },
    )
    pending = loadPromise
    pendingLoads.set(id, pending)
  }
  return pending
}

/**
 * Starts loading a workspace chunk in parallel with auth probing without
 * mounting it. Shares the exact promise with `getWorkspaceComponent(id)` so
 * `WORKSPACE_LOADERS[id].load()` is invoked at most once. Transient rejections
 * clear `pendingLoads` automatically so a failed background preload never
 * poisons subsequent navigation to that workspace.
 */
export function preloadWorkspace(id: WorkspaceId): void {
  void loadWorkspaceOnce(id).catch(() => {})
}

export function getWorkspaceComponent(id: WorkspaceId): WorkspaceComponent {
  let cached = lazyCache.get(id)
  if (!cached) {
    const component = lazy(async () => {
      try {
        return await loadWorkspaceOnce(id)
      } catch (error) {
        const failure = new WorkspaceLoadError(error)
        // The failed entry is dropped once an error boundary shows the failure,
        // not here: React renders once more after an error, and that render
        // would find no entry, make a new one and load again.
        whenLoadFailureShown(failure, () => {
          if (lazyCache.get(id) === component) lazyCache.delete(id)
        })
        throw failure
      }
    }) as unknown as WorkspaceComponent
    cached = component
    lazyCache.set(id, cached)
  }
  return cached
}

export function resetWorkspaceRegistryForTests(): void {
  lazyCache.clear()
  pendingLoads.clear()
}
