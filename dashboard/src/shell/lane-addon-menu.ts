/**
 * Lane Add-on menu groups (#56660).
 *
 * The server already carries `ui_category` on every declaration of
 * `GET /api/v1/lane-addons` (`configuration.declarations[]`, keyed by the
 * installation `id`, with its live `instance_id`). Until now no screen read
 * it: the rail menu was the fixed `WORKSPACE_NAV` list and the only reader of
 * the field was a test fixture.
 *
 * This module turns those declarations into menu groups so the Runtime →
 * Add-ons subtab can list each attached Add-on under its category and link
 * straight to `#/runtime/addons/<installation_id>`. It is display metadata
 * only — selection, authority and state stay on the Add-ons tab.
 */

import { signal, type ReadonlySignal } from '@preact/signals'
import { apiGet, authSession, canAccessMemberWorkspace, resourceCache, sessionEpoch } from '../core'
import { expectWireRecord } from '../lib/wire-decode'
import { decodeLaneAddonsPayload } from '../workspaces/runtime/addon-configuration'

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
  /** Declaration id; the installation address is `#/runtime/addons/<installation_id>`. */
  readonly installationId: string
  readonly instanceId: string | null
  readonly title: string
  readonly uiCategory: LaneAddonCategory | typeof LANE_ADDON_UNCATEGORIZED
  readonly enabled: boolean
  readonly live: boolean
}

export interface LaneAddonMenuGroup {
  readonly category: LaneAddonCategory | typeof LANE_ADDON_UNCATEGORIZED
  readonly label: string
  readonly entries: readonly LaneAddonMenuEntry[]
}

function readText(rec: Record<string, unknown>, key: string): string | null {
  const value = rec[key]
  return typeof value === 'string' && value.trim() !== '' ? value : null
}

function readCategory(value: unknown): LaneAddonCategory | typeof LANE_ADDON_UNCATEGORIZED {
  if (typeof value !== 'string') return LANE_ADDON_UNCATEGORIZED
  return (LANE_ADDON_CATEGORIES as readonly string[]).includes(value)
    ? (value as LaneAddonCategory)
    : LANE_ADDON_UNCATEGORIZED
}

/**
 * Reads `configuration.declarations[]` of `GET /api/v1/lane-addons`.
 * An absent or `null` configuration yields no entries; a malformed declaration
 * row is skipped rather than failing the whole menu.
 */
export function laneAddonMenuEntriesFromInspect(raw: unknown): LaneAddonMenuEntry[] {
  const ctx = 'GET /api/v1/lane-addons configuration'
  if (raw === null || raw === undefined) return []
  const rec = expectWireRecord(raw, ctx)
  const declarations = rec.declarations
  if (!Array.isArray(declarations)) return []
  const entries: LaneAddonMenuEntry[] = []
  for (const [idx, rawDeclaration] of declarations.entries()) {
    if (rawDeclaration === null || typeof rawDeclaration !== 'object') continue
    let declaration: Record<string, unknown>
    try {
      declaration = expectWireRecord(rawDeclaration, `${ctx} declarations[${idx}]`)
    } catch {
      continue
    }
    const installationId = readText(declaration, 'id')
    if (installationId === null) continue
    const instanceId = readText(declaration, 'instance_id')
    entries.push({
      installationId,
      instanceId,
      title: readText(declaration, 'title') ?? installationId,
      uiCategory: readCategory(declaration.ui_category),
      enabled: declaration.enabled === true,
      live: instanceId !== null,
    })
  }
  return entries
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
      label: category === LANE_ADDON_UNCATEGORIZED
        ? LANE_ADDON_UNCATEGORIZED_LABEL
        : LANE_ADDON_CATEGORY_LABELS[category],
      entries: bucket,
    })
  }
  return groups
}

export interface LaneAddonMenuState {
  readonly kind: 'loading' | 'value' | 'failed'
  readonly groups: readonly LaneAddonMenuGroup[]
  readonly error?: string
}

const LOADING: LaneAddonMenuState = Object.freeze({ kind: 'loading', groups: [] })

const menuSignal = signal<LaneAddonMenuState>(LOADING)
/** Menu groups for attached Lane Add-ons; `groups` is empty while loading or signed out. */
export const laneAddonMenu: ReadonlySignal<LaneAddonMenuState> = menuSignal

function publish(state: LaneAddonMenuState): void {
  menuSignal.value = state
}

function readMenu(payload: unknown): LaneAddonMenuState {
  const observed = expectWireRecord(payload, 'GET /api/v1/lane-addons')
  const configuration = observed.configuration
  return {
    kind: 'value',
    groups: groupLaneAddonMenuEntries(laneAddonMenuEntriesFromInspect(configuration)),
  }
}

/**
 * What the last start saw. Member access is part of it because the top bar
 * first renders while the session check is still `probing`, and that check
 * ends in `signed_in` without a new epoch.
 */
let started: { readonly epoch: number; readonly member: boolean } | null = null
let stopObserving: (() => void) | null = null

/**
 * Starts following the Add-on menu for the current session epoch. The read is
 * the same cached `/api/v1/lane-addons` resource the Add-ons tab observes, so
 * the rail adds no request of its own once that tab has loaded. Safe to call
 * on every render; it only (re)subscribes when the epoch or the session's
 * member access changes.
 */
export function startLaneAddonMenu(): void {
  const epoch = sessionEpoch.value
  const member = canAccessMemberWorkspace(authSession.value)
  if (started !== null && started.epoch === epoch && started.member === member) return
  stopObserving?.()
  stopObserving = null
  started = { epoch, member }
  publish(LOADING)
  if (!member) {
    publish({ kind: 'value', groups: [] })
    return
  }
  const observed = resourceCache.observe<unknown>('runtime:lane-addons')
  stopObserving = observed.subscribe((current) => {
    // The cache signal outlives this session observation. The route may
    // be hidden when the session changes, so check before publishing.
    if (sessionEpoch.peek() !== epoch || !canAccessMemberWorkspace(authSession.peek())) return
    if (current.kind === 'value') {
      try {
        publish(readMenu(current.data))
      } catch (error) {
        publish({ kind: 'failed', groups: [], error: error instanceof Error ? error.message : String(error) })
      }
    } else if (current.kind === 'failed') {
      publish({ kind: 'failed', groups: [], error: current.error.message })
    } else {
      publish(LOADING)
    }
  })
  // Same key, TTL and topics as the Add-ons tab so the two reads coalesce into
  // one request and both follow `lane_addon` invalidations.
  void resourceCache
    .fetch<unknown>(
      'runtime:lane-addons',
      (signal) => apiGet('/api/v1/lane-addons', { signal, decode: decodeLaneAddonsPayload }),
      { ttlMs: 15_000, topics: ['lane_addon', 'lane_addon_exports_changed'], reason: 'mount' },
    )
    .catch(() => {
      /* the observed failure state is already published above */
    })
}

/** Test seam: forget the followed epoch so the next start re-reads. */
export function resetLaneAddonMenuForTests(): void {
  stopObserving?.()
  stopObserving = null
  started = null
  publish(LOADING)
}
