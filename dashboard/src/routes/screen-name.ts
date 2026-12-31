import { NAV_ACCESS_COPY, resolveCopy, type BilingualCopy } from '../lib/copy'
import { settingsPageTitleOf } from '../workspaces/settings/settings-page-titles'
import {
  ACCOUNT_SUBROUTES,
  isKeeperDetail,
  isKeeperTimeline,
  isSubtabActive,
  OBSERVABILITY_SUBROUTES,
  resolveRoute,
  WORKSPACE_NAV_BY_ID,
  type ResolvedRoute,
} from './router'

function menuCopy(route: ResolvedRoute): BilingualCopy | undefined {
  if (route.workspace === 'settings') return settingsPageTitleOf(route)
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
  return resolveCopy(menuCopy(route) ?? WORKSPACE_NAV_BY_ID[route.workspace].labelCopy)
}

/** The words on a button that opens a screen. */
export function openScreenLabel(path: string): string {
  const name = screenName(resolveRoute(path))
  return resolveCopy({ ko: `${name} 열기`, en: `Open ${name}` })
}

/** Where the menu keeps a screen, for a sentence that sends a person there: 「내 계정 · 구성원 → 내 모델 계정」. */
export function menuPath(path: string): BilingualCopy {
  const route = resolveRoute(path)
  const trunk = WORKSPACE_NAV_BY_ID[route.workspace].labelCopy
  const screen = menuCopy(route)
  return screen ? { ko: `${trunk.ko} → ${screen.ko}`, en: `${trunk.en} → ${screen.en}` } : trunk
}
