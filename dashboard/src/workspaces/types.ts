/**
 * Shared Workspace View Contract for MASC Web Dashboard Renewal (Proposal A+).
 *
 * All 8 workspaces (`pulse`, `work`, `knowledge`, `keepers`, `runtime`, `infra`,
 * `settings`, `account`) implement `WorkspaceViewProps` and pass read-only
 * inspector payloads via `onInspect` to the single shell-hosted `QuickPeekDrawer`.
 */

import type { ReactNode, ComponentType } from 'react'

export type WorkspaceId =
  | 'lanes'
  | 'work'
  | 'keepers'
  | 'knowledge'
  | 'observability'
  | 'settings'
  | 'account'

export interface WorkspaceInspectPayload {
  title: string
  subtitle?: string
  kind: string
  data?: unknown
  render?: () => ReactNode
}

export interface WorkspaceViewProps {
  subroute: string
  entityId?: string
  entityTab?: string
  onNavigate: (path: string) => void
  onInspect: (payload: WorkspaceInspectPayload) => void
}

export type WorkspaceComponent = ComponentType<WorkspaceViewProps>

/** What started the preload of a subroute. */
export type SubroutePreloadCause =
  /** The route moved to the subroute: its screen is about to render. */
  | 'navigation'
  /** A pointer or the keyboard focus reached a link to the subroute. */
  | 'link_reached'

export interface WorkspaceLoaderEntry {
  readonly id: WorkspaceId
  readonly title: string
  readonly load: () => Promise<{ readonly default: WorkspaceComponent }>
  readonly preloadSubroute?: (subroute: string, cause: SubroutePreloadCause) => Promise<void>
}
