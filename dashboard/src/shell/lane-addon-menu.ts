/**
 * Lane Add-on menu groups (#56660).
 *
 * The server already carries `uiCategory` on every declaration of
 * `Query.laneAddons` (`configuration.declarations[]`, keyed by the
 * installation `declarationId`, with its live `instanceId`). Until now no screen read
 * it: the rail menu was the fixed `WORKSPACE_NAV` list and the only reader of
 * the field was a test fixture.
 *
 * This module turns those declarations into menu groups so the Lanes →
 * Add-ons subtab can list each attached Add-on under its category and link
 * straight to `#/lanes/addons/<installation_id>`. It is display metadata
 * only — selection, authority and state stay on the Add-ons tab.
 */

import { computed, type ReadonlySignal } from '@preact/signals-react'
import { resourceCache } from '../core/resource-cache'
import {
  LANE_ADDONS_CACHE_KEY,
  isServingWorker,
  type LaneAddonConfiguration,
  type LaneAddonsPayload,
} from '../workspaces/runtime/lane-addons-types'

/** Mirrors `Lane_addon_category.t` on the server; the wire form is the string. */
export const LANE_ADDON_CATEGORIES = [
  'memory_judgment',
  'browser',
  'external_communications',
  'voice_media',
  'execution_environment',
  'analysis',
] as const

export type LaneAddonCategory = (typeof LANE_ADDON_CATEGORIES)[number]

export const LANE_ADDON_CATEGORY_LABELS: Readonly<Record<LaneAddonCategory, string>> = Object.freeze({
  memory_judgment: '기억 · 판정',
  browser: '브라우저',
  external_communications: '외부 연락',
  voice_media: '음성 · 미디어',
  execution_environment: '실행 환경',
  analysis: '분석',
})

/** Add-ons whose package declares no `ui_category` still get a menu entry. */
export const LANE_ADDON_UNCATEGORIZED = 'uncategorized' as const
export const LANE_ADDON_UNCATEGORIZED_LABEL = '기타'

export interface LaneAddonMenuEntry {
  /** Declaration id; the installation address is `#/lanes/addons/<installation_id>`. */
  readonly installationId: string
  readonly instanceId: string | null
  readonly title: string
  readonly uiCategory: LaneAddonCategoryOrNone
  readonly enabled: boolean
  readonly live: boolean
}

export interface LaneAddonMenuGroup {
  readonly category: LaneAddonCategoryOrNone
  readonly label: string
  readonly entries: readonly LaneAddonMenuEntry[]
}

/** A declared category, or the bucket of the Add-ons that declare none. */
export type LaneAddonCategoryOrNone = LaneAddonCategory | typeof LANE_ADDON_UNCATEGORIZED

/** The wire `ui_category` as a category this build knows; absent or unknown is the "none" bucket. */
export function readLaneAddonCategory(value: string | null): LaneAddonCategoryOrNone {
  if (value === null) return LANE_ADDON_UNCATEGORIZED
  return (LANE_ADDON_CATEGORIES as readonly string[]).includes(value)
    ? (value as LaneAddonCategory)
    : LANE_ADDON_UNCATEGORIZED
}

export function laneAddonCategoryLabel(category: LaneAddonCategoryOrNone): string {
  return category === LANE_ADDON_UNCATEGORIZED ? LANE_ADDON_UNCATEGORIZED_LABEL : LANE_ADDON_CATEGORY_LABELS[category]
}

/**
 * One entry per declaration of the decoded `configuration` of
 * `Query.laneAddons`, in server order. A null configuration, which the
 * server reports before it has read the folder, yields no entries. A missing
 * or blank title shows the declaration id.
 */
export function laneAddonMenuEntries(configuration: LaneAddonConfiguration | null, serving?: ReadonlySet<string>): LaneAddonMenuEntry[] {
  if (configuration === null) return []
  return configuration.declarations.map((declaration) => ({
    installationId: declaration.id,
    instanceId: declaration.instance_id,
    title: declaration.title === null || declaration.title.trim() === '' ? declaration.id : declaration.title,
    uiCategory: readLaneAddonCategory(declaration.ui_category),
    enabled: declaration.enabled,
    live: declaration.enabled && declaration.instance_id !== null && serving?.has(declaration.instance_id) === true,
  }))
}

/**
 * Groups entries in the server's category order, then the uncategorized tail.
 * Within a group entries keep server order; an empty group is omitted.
 */
export function groupLaneAddonMenuEntries(
  entries: readonly LaneAddonMenuEntry[],
): LaneAddonMenuGroup[] {
  const groups: LaneAddonMenuGroup[] = []
  const byCategory = new Map<LaneAddonMenuEntry['uiCategory'], LaneAddonMenuEntry[]>()
  for (const entry of entries) {
    const bucket = byCategory.get(entry.uiCategory) ?? []
    bucket.push(entry)
    byCategory.set(entry.uiCategory, bucket)
  }
  const ordered: readonly (LaneAddonMenuEntry['uiCategory'])[] = [
    ...LANE_ADDON_CATEGORIES,
    LANE_ADDON_UNCATEGORIZED,
  ]
  for (const category of ordered) {
    const bucket = byCategory.get(category)
    if (!bucket || bucket.length === 0) continue
    groups.push({
      category,
      label: laneAddonCategoryLabel(category),
      entries: bucket,
    })
  }
  return groups
}

const NO_GROUPS: readonly LaneAddonMenuGroup[] = Object.freeze([])

/**
 * Menu groups of the shared `Query.laneAddons` read in the resource
 * cache. The Add-on views send the request and decode the answer through
 * `readLaneAddons`: the Add-ons tab, the Music Studio, the Music opener, the
 * Logs tab's installation box, and the Keepers workspace once a Keeper
 * subscribes to an Add-on. The route gate and the server decide who
 * may read it, and the cache drops the read when the session epoch changes.
 * The menu sends no request and checks no access of its own, so it lists
 * groups only while that read holds a value.
 */
export const laneAddonMenu: ReadonlySignal<readonly LaneAddonMenuGroup[]> = computed(
  (): readonly LaneAddonMenuGroup[] => {
    const observed = resourceCache.observe<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
    switch (observed.kind) {
      case 'value': {
        const serving = observed.refreshError ? undefined
          : new Set(observed.data.instances.filter(isServingWorker).map(instance => instance.instance_id))
        return groupLaneAddonMenuEntries(laneAddonMenuEntries(observed.data.configuration, serving))
      }
      case 'loading':
      case 'absent':
      case 'unreported':
      case 'failed':
        return NO_GROUPS
    }
  },
)
