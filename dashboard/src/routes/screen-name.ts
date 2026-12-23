import { NAV_ACCESS_COPY, resolveCopy, type BilingualCopy } from '../lib/copy'
import { settingsPageOf } from '../workspaces/settings/settings-catalog'
import {
  ACCOUNT_SUBROUTES,
  isKeeperDetail,
  isKeeperTimeline,
  isSubtabActive,
  OBSERVABILITY_SUBROUTES,
  WORKSPACE_NAV_BY_ID,
  type ResolvedRoute,
} from './router'

function menuCopy(route: ResolvedRoute): BilingualCopy | undefined {
  if (route.workspace === 'settings') return settingsPageOf(route)?.title
  const segment = route.workspace === 'observability' ? OBSERVABILITY_SUBROUTES
    : route.workspace === 'account' ? ACCOUNT_SUBROUTES
      : []
  const nav = WORKSPACE_NAV_BY_ID[route.workspace]
  return segment.find((item) => item.id === route.subroute)?.labelCopy
    ?? nav.subtabs.find((tab) => isSubtabActive(tab, route.subroute))?.labelCopy
}

/** What the open screen is called: the name on the menu entry that opens it, or the Keeper's own name. */
export function screenName(route: ResolvedRoute): string {
  if (isKeeperDetail(route)) return route.entityId!
  if (isKeeperTimeline(route)) return resolveCopy(NAV_ACCESS_COPY.connectorTimeline)
  const nav = WORKSPACE_NAV_BY_ID[route.workspace]
  const copy = menuCopy(route) ?? nav.labelCopy
  return copy ? resolveCopy(copy) : nav.label
}
