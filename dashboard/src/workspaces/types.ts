/**
 * Shared Workspace View Contract for MASC Web Dashboard Renewal (Proposal A+).
 *
 * All 8 workspaces (`pulse`, `work`, `knowledge`, `keepers`, `runtime`, `infra`,
 * `settings`, `account`) implement `WorkspaceViewProps` and pass read-only
 * inspector payloads via `onInspect` to the single shell-hosted `QuickPeekDrawer`.
 */

import type { ReactNode, ComponentType } from 'react'
import type { ResolvedRoute } from '../routes/router'

export type WorkspaceId =
  | 'lanes'
  | 'work'
  | 'keepers'
  | 'knowledge'
  | 'observability'
  | 'models'
  | 'settings'
  | 'account'

export interface WorkspaceInspectPayload {
  title: string
  subtitle?: string
  kind: string
  /** Names the item where others may have the same title and subtitle: the drawer starts anew for each item. */
  itemId?: string
  data?: unknown
  render?: () => ReactNode
}

export interface WorkspaceViewProps {
  /**
   * The address this screen is drawn for. The shell follows the router at
   * once, but after a move to another screen the host keeps drawing this one
   * with its own address until the next screen can be drawn. A screen reads
   * the address from here and not from the router, so while it stays on
   * display it is not drawn again for the address the dashboard is moving to.
   */
  route: ResolvedRoute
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
