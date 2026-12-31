import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { fetchLaneAddonsRelay } from './lane-addons-relay'
import {
  LANE_ADDONS_CACHE_KEY,
  LANE_ADDONS_CACHE_OPTIONS,
  LANE_ADDONS_RETAINED_CACHE_KEY,
  type LaneAddonsPayload,
} from './lane-addons-types'

/** Reads `Query.laneAddons(includeRetained)` via Relay into the shared cache entry.
 *  Defaults to live-only (`includeRetained: false`); pass `{ includeRetained: true }`
 *  for retained detached/failed history under a separate cache key. */
export function readLaneAddons(
  reason: FetchReason,
  opts?: { readonly includeRetained?: boolean },
): Promise<Observed<LaneAddonsPayload>> {
  const includeRetained = opts?.includeRetained ?? false
  const cacheKey = includeRetained ? LANE_ADDONS_RETAINED_CACHE_KEY : LANE_ADDONS_CACHE_KEY
  return resourceCache.fetch<LaneAddonsPayload>(
    cacheKey,
    (signal) => fetchLaneAddonsRelay({ signal, includeRetained }),
    { ...LANE_ADDONS_CACHE_OPTIONS, reason },
  )
}

/**
 * The Add-on address of one worker, `#/lanes/addons/<installation_id>`. The
 * address names a declaration, not a worker instance (#56660), so a worker a
 * declaration holds is reached through that declaration's id. A worker no
 * declaration holds is reached through its own `addon_id`, the key the
 * Add-ons tab falls back to when it resolves an address.
 */
export function installationAddressOf(payload: LaneAddonsPayload, instanceId: string): string | undefined {
  const declared = payload.configuration?.declarations.find((d) => d.instance_id === instanceId)?.id
  if (declared) return declared
  return payload.instances.find((i) => i.instance_id === instanceId)?.addon_id
}
