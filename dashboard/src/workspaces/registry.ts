/**
 * Lazy Workspace Registry for Proposal A+ (All 8 Workspaces).
 *
 * - Re-exports the shared `WorkspaceViewProps` / `WorkspaceInspectPayload` contract.
 * - Lazily loads all 8 workspaces (`pulse`, `work`, `knowledge`, `keepers`,
 *   `runtime`, `infra`, `settings`, `account`) so first-load JS/CSS stays strictly
 *   bounded to the shell + vendor runtime.
 */

import { authSession, canAccessMemberWorkspace, currentSessionEpoch, isEpochCurrent } from '../core/auth'
import { createPreloadableLazy, type PreloadableLazy } from '../lib/lazy-component'
import { KEEPER_TIMELINE, currentRoute, type ResolvedRoute } from '../routes/router'
import { addonView } from './lanes/addon-route'
import { connectorTimeline } from './keepers/connector-timeline-entry'
import { preloadObservabilitySubroute } from './observability/subroutes'
import { preloadWorkSubroute } from './work/subroutes'
import type {
  SubroutePreloadCause,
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

/**
 * The session a navigation found allowed to read, by its epoch, or `null`
 * when the preload reads nothing. It is judged at the event, before the
 * workspace's module arrives (lesson 2 of
 * docs/rfc/RFC-a-client-asks-by-name-and-the-shape-is-written-once.md). A page
 * load preloads while the session is still probed; such a screen reads when it
 * mounts, after the sign-in answer. A link that a pointer or the focus reaches
 * gets `null`, so Observability loads only the code for it: the screen may never
 * open, and Pulse sends 15 reads. Work's Goals and Lanes' Workflows judge the
 * session themselves and read on such a link too.
 */
function readEpochAtEvent(cause: SubroutePreloadCause): number | null {
  switch (cause) {
    case 'link_reached':
      return null
    case 'navigation':
      return canAccessMemberWorkspace(authSession.peek()) ? currentSessionEpoch() : null
  }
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
    preloadSubroute: (subroute: string, cause: SubroutePreloadCause) =>
      preloadObservabilitySubroute(subroute, readEpochAtEvent(cause)),
    load: async () => {
      const mod = await import('./observability/index')
      return { default: mod.ObservabilityWorkspace }
    },
  },
  models: {
    id: 'models',
    title: '6 Models',
    preloadSubroute: async (_subroute: string, cause: SubroutePreloadCause) => {
      const readEpoch = readEpochAtEvent(cause)
      if (readEpoch === null) return
      const { modelsRead } = await import('./models/models-read')
      if (currentRoute.peek().workspace === 'models' && isEpochCurrent(readEpoch)) void modelsRead.refresh('mount')
    },
    load: async () => {
      const mod = await import('./models/index')
      return { default: mod.ModelsWorkspace }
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

type Entry = Pick<ResolvedRoute, 'workspace' | 'subroute' | 'entityId' | 'entityTab'>

/** Resolve the actual chunk before importing the workspace. Studio and
 * the rack share a subroute, but only one is about to render. */
export function entryPreloader(target: Entry): WorkspaceLoaderEntry['preloadSubroute'] {
  if (target.workspace === 'lanes' && target.subroute === 'addons') return addonView(target).preload
  return WORKSPACE_LOADERS[target.workspace].preloadSubroute
}

export function preloadEntrySubroute(id: WorkspaceId, subroute: string, cause: SubroutePreloadCause): void {
  void entryPreloader({ workspace: id, subroute })?.(subroute, cause).catch(() => {})
}

/** A pointer or the keyboard focus reached a link to the subroute. */
export function preloadWorkspaceSubroute(id: WorkspaceId, subroute: string): void {
  preloadEntrySubroute(id, subroute, 'link_reached')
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
