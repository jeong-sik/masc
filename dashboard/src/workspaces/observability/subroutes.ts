import { isEpochCurrent } from '../../core/auth'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { currentRoute } from '../../routes/router'
import type { WorkspaceViewProps } from '../types'

export type ObservabilitySubroute =
  | 'pulse'
  | 'quotas'
  | 'quotas-limits'
  | 'quotas-usage'
  | 'efficiency'
  | 'job-runs'
  | 'tools'
  | 'sandboxes'
  | 'disk'
  | 'logs'

export function normalizeObservabilitySubroute(raw: string): ObservabilitySubroute {
  switch (raw) {
    case 'quotas':
    case 'quotas-limits':
    case 'quotas-usage':
    case 'efficiency':
    case 'job-runs':
    case 'tools':
    case 'sandboxes':
    case 'disk':
    case 'logs':
      return raw
    default:
      return 'pulse'
  }
}

// The workspace registry imports this module, so it is in the entry bundle: a
// preload starts a tab's code without loading the workspace module first.
export const observabilityViews = {
  pulse: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('../pulse/index')).PulseWorkspace),
  runtime: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('../runtime/index')).RuntimeWorkspace),
  infra: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('../infra/index')).InfraWorkspace),
}

export type ObservabilityView = keyof typeof observabilityViews

export function observabilityViewOf(tab: ObservabilitySubroute): ObservabilityView {
  if (tab === 'pulse') return 'pulse'
  if (tab === 'sandboxes' || tab === 'disk' || tab === 'logs') return 'infra'
  return 'runtime'
}

/** The page still shows the Pulse tab. */
function onPulse(): boolean {
  const route = currentRoute.peek()
  return route.workspace === 'observability' && normalizeObservabilitySubroute(route.subroute) === 'pulse'
}

/**
 * Starts the code of a tab, and for a navigation to Pulse the tab's reads
 * beside it. `readEpoch` is the session the navigation found allowed to read,
 * or `null` when the preload reads nothing (`readEpochAtEvent` in
 * `workspaces/registry.ts`). The read module is loaded here, at the same time
 * as the tab's code, so the reads go out when their own module has arrived and
 * the other tabs never load it. A user who left Pulse before then mounts no
 * tab that would use them, and a session that changed meanwhile is not read
 * for.
 */
export function preloadObservabilitySubroute(subroute: string, readEpoch: number | null): Promise<void> {
  const tab = normalizeObservabilitySubroute(subroute)
  const code = observabilityViews[observabilityViewOf(tab)].preload()
  if (tab !== 'pulse' || readEpoch === null) return code
  const reads = import('../pulse/pulse-route-reads').then((module) => {
    if (onPulse() && isEpochCurrent(readEpoch)) module.preloadPulseTabReads()
  })
  return Promise.all([reads, code]).then(() => undefined)
}
