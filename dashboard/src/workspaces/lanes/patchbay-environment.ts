import { Environment, RecordSource, Store } from 'relay-runtime'
import { getRelayEnvironment } from '../../core/relay-environment'

let cachedBaseEnv: Environment | null = null
let cachedPatchbayEnv: Environment | null = null

/**
 * Returns an epoch-scoped Relay `Environment` sharing `core/relay-environment`'s
 * network layer (`GET /graphql` with ETag 304 for reads, `POST /graphql` for
 * mutations) whose `getDataID` scopes non-`Node` `Patchbay*` records by parent
 * path. `PatchbayCable`, `PatchbayUtility`, `PatchbayInsert`, `PatchbayPatch`,
 * and `PatchbayGroup` carry local slug `id: String!` fields that may legitimately
 * repeat across patches or between a patch and a group.
 */
export function getPatchbayEnvironment(): Environment {
  const base = getRelayEnvironment()
  if (cachedPatchbayEnv !== null && cachedBaseEnv === base) {
    return cachedPatchbayEnv
  }
  cachedBaseEnv = base
  cachedPatchbayEnv = new Environment({
    network: base.getNetwork(),
    store: new Store(new RecordSource()),
    getDataID: () => undefined,
  })
  return cachedPatchbayEnv
}
