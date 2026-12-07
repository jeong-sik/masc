import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet } from '../../core/transport'
import { decodeLaneAddonsPayload } from './addon-configuration'
import {
  LANE_ADDONS_CACHE_KEY,
  LANE_ADDONS_CACHE_OPTIONS,
  LANE_ADDONS_PATH,
  type LaneAddonsPayload,
} from './types'

/** Reads `GET /api/v1/lane-addons` into the entry every Add-on view shares. */
export function readLaneAddons(reason: FetchReason): Promise<Observed<LaneAddonsPayload>> {
  return resourceCache.fetch<LaneAddonsPayload>(
    LANE_ADDONS_CACHE_KEY,
    (signal) => apiGet<LaneAddonsPayload>(LANE_ADDONS_PATH, { signal, decode: decodeLaneAddonsPayload }),
    { ...LANE_ADDONS_CACHE_OPTIONS, reason },
  )
}

/**
 * The Add-on address of one worker, `#/runtime/addons/<installation_id>`. The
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
