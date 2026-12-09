/**
 * What each provider takes (GET /api/v1/auth/integrations): how a person
 * connects it and which models they may check an account against. Quotas
 * names providers by it; Account → 제공자 계정 offers connections from it.
 * Both read the same cache entry.
 */

import { apiGet, resourceCache, type Observed } from '../../core'
import { decodeMultiAccountIntegrations, type MultiAccountIntegrationsResponse } from '../runtime/types'

export const INTEGRATIONS_KEY = 'runtime:auth-integrations'

export function loadIntegrations(reason: 'mount' | 'sse' | 'manual'): Promise<Observed<MultiAccountIntegrationsResponse>> {
  return resourceCache.fetch<MultiAccountIntegrationsResponse>(
    INTEGRATIONS_KEY,
    (signal) => apiGet<MultiAccountIntegrationsResponse>('/api/v1/auth/integrations', {
      signal,
      decode: decodeMultiAccountIntegrations,
    }),
    { ttlMs: 30_000, topics: ['provider_accounts', 'config'], reason },
  )
}
