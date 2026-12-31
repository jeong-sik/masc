/** The shell resolves a route to its lazy screen and the reads that screen can preload. */

import { authSession, canAccessMemberWorkspace, currentSessionEpoch, isEpochCurrent } from '../core/auth'
import { timeWindow } from '../core/time-window'
import { createPreloadableLazy, type PreloadableLazy } from '../lib/lazy-component'
import { memorySurface } from './knowledge/world-memory-location'
import { LANES_VIEW_QUERY, patchbayPracticeOf } from '../routes/paths'
import { KEEPER_TIMELINE, currentRoute, parseKeeperEntityTab, type ResolvedRoute } from '../routes/router'
import { preloadRegisteredSubroute } from './subroute-preloaders'
import { AddonRoute, addonView } from './runtime/addon-route'
import { connectorTimeline } from './keepers/connector-timeline-entry'
import { preloadObservabilitySubroute } from './observability/subroutes'
import { preloadWorkSubroute } from './work/subroutes'
import type {
  SubroutePreloadCause,
  WorkspaceComponent,
  WorkspaceId,
  WorkspaceLoaderEntry,
  WorkspaceViewProps,
} from './types'

export type {
  WorkspaceComponent,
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
    preloadSubroute: async (_subroute: string, cause: SubroutePreloadCause) => {
      const route = currentRoute.peek()
      const inPatchbay =
        cause === 'navigation'
        && route.workspace === 'lanes'
        && route.query[LANES_VIEW_QUERY] === 'patchbay'
      const practice = inPatchbay ? patchbayPracticeOf(route.query) : null
      const tasks: Promise<unknown>[] = [
        import('./lanes/workflows-tab-reads').then((mod) => {
          mod.preloadWorkflowsTabReads()
        }),
      ]
      if (inPatchbay && practice === 'manual') {
        tasks.push(
          import('./lanes/patchbay-manual'),
          import('./lanes/workflows-tab').then((mod) => mod.preloadPatchbayManualPage()),
        )
      } else if (inPatchbay && practice !== 'invalid') {
        tasks.push(
          import('./lanes/patchbay-rack'),
          import('./lanes/workflows-tab').then((mod) => mod.preloadPatchbayRack()),
        )
      }
      await Promise.all(tasks)
    },
    load: async () => {
      const mod = await import('./lanes/workflows-tab')
      return { default: mod.WorkflowsTab }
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
    preloadSubroute: async (subroute: string, cause: SubroutePreloadCause) => {
      if (subroute === KEEPER_TIMELINE.id) {
        await connectorTimeline.preload()
        return
      }
      if (cause !== 'navigation') return
      const route = currentRoute.peek()
      if (route.workspace !== 'keepers') return
      if (route.query.scope === 'personal') {
        await Promise.all([
          import('./keepers/personal-keepers-workspace'),
          import('./keepers/index').then((mod) => mod.preloadPersonalKeepersWorkspace()),
        ])
        return
      }
      if (!route.entityId && route.query.view === 'wall') {
        await Promise.all([
          import('./keepers/keeper-split-wall'),
          import('./keepers/index').then((mod) => mod.preloadKeeperSplitWall()),
        ])
        return
      }
      const tab = parseKeeperEntityTab(route.entityTab)
      if (tab === 'chat') {
        await Promise.all([
          import('./keepers/keeper-chat-tab'),
          import('./keepers/index').then((mod) => mod.preloadKeeperEntityTab('chat')),
        ])
        return
      }
      await import('./keepers/index').then((mod) => mod.preloadKeeperEntityTab(tab))
    },
    load: async () => {
      const route = currentRoute.peek()
      const preloadChat =
        route.workspace !== 'keepers'
        || (route.subroute !== KEEPER_TIMELINE.id
          && route.query.scope !== 'personal'
          && !(!route.entityId && route.query.view === 'wall')
          && parseKeeperEntityTab(route.entityTab) === 'chat')
      const [mod] = await Promise.all([
        import('./keepers/index'),
        preloadChat ? import('./keepers/keeper-chat-tab').catch(() => undefined) : Promise.resolve(),
      ])
      if (preloadChat) void mod.preloadKeeperEntityTab('chat').catch(() => {})
      return { default: mod.KeepersWorkspace }
    },
  },
  knowledge: {
    id: 'knowledge',
    title: '4 Knowledge',
    preloadSubroute: async (subroute: string, cause: SubroutePreloadCause) => {
      const readEpoch = subroute === 'memory' ? readEpochAtEvent(cause) : null
      if (readEpoch === null) return
      const { worldMemoryDiffReads } = await import('./knowledge/world-memory-diff-reads')
      const route = currentRoute.peek()
      if (route.workspace !== 'knowledge' || route.subroute !== 'memory' || !isEpochCurrent(readEpoch)) return
      if (memorySurface(route) !== 'analysis') return
      void worldMemoryDiffReads[timeWindow.peek()].refresh('mount')
    },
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
const patchbayCourse = createPreloadableLazy<WorkspaceViewProps>(async () =>
  (await import('./lanes/course')).PatchbayCourse)

type Entry = Pick<ResolvedRoute, 'workspace' | 'subroute' | 'entityId' | 'entityTab'>

/** Choose the screen and its imports together. An Add-on address keeps its
 * navigation group, even though neither the rack nor Studio needs Workflows. */
export function workspaceEntry(target: Entry): {
  readonly Component: WorkspaceComponent
  readonly preloadWorkspace?: () => Promise<void>
  readonly preloadSubroute: WorkspaceLoaderEntry['preloadSubroute']
} {
  if (target.workspace === 'lanes' && target.subroute === 'addons') {
    return { Component: AddonRoute, preloadSubroute: addonView(target).preload }
  }
  if (target.workspace === 'lanes' && target.subroute === 'course') {
    // The teaching roster is bundled. A lesson never needs the live workflow or rack reads.
    return { Component: patchbayCourse.Component, preloadWorkspace: patchbayCourse.preload, preloadSubroute: undefined }
  }
  // The settings page under the Models menu is drawn by the settings, with the edits that wait there.
  if (target.workspace === 'models' && target.subroute === 'answers') {
    const settings = workspaceView('settings')
    return { Component: settings.Component, preloadWorkspace: settings.preload, preloadSubroute: WORKSPACE_LOADERS.settings.preloadSubroute }
  }
  const view = workspaceView(target.workspace)
  return {
    Component: view.Component,
    preloadWorkspace: view.preload,
    preloadSubroute: WORKSPACE_LOADERS[target.workspace].preloadSubroute,
  }
}

export function preloadEntrySubroute(id: WorkspaceId, subroute: string, cause: SubroutePreloadCause): void {
  void workspaceEntry({ workspace: id, subroute }).preloadSubroute?.(subroute, cause).catch(() => {})
}

/** A pointer or the keyboard focus reached a link to the subroute. */
export function preloadWorkspaceSubroute(id: WorkspaceId, subroute: string): void {
  preloadEntrySubroute(id, subroute, 'link_reached')
  preloadRegisteredSubroute(id, subroute)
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
    view = createPreloadableLazy(async () => (await WORKSPACE_LOADERS[id].load()).default)
    workspaceViews.set(id, view)
  }
  return view
}

/** Starts loading a workspace's code without mounting it, for example while the session is probed. */
export function preloadWorkspace(id: WorkspaceId): void {
  void workspaceView(id).preload().catch(() => {})
}

export function resetWorkspaceRegistryForTests(): void {
  workspaceViews.clear()
}
