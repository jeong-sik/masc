import { commitMutation, Environment, RecordSource, Store, type GraphQLTaggedNode, type MutationParameters } from 'relay-runtime'
import { currentSessionEpoch, isEpochCurrent } from '../core/auth'
import { getRelayEnvironment, RelayTransportError } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'

let cachedBaseEnv: Environment | null = null
let cachedPatchbayEnv: Environment | null = null

/**
 * Returns an epoch-scoped Relay `Environment` sharing `core/relay-environment`'s
 * network layer (`GET /graphql` with ETag 304 for reads, `POST /graphql` for
 * mutations) whose `getDataID` scopes non-`Node` `Patchbay*` records by parent
 * path. `PatchbayCable`, `PatchbayUtility`, `PatchbayPatch`, and `PatchbayGroup`
 * carry local slug `id: String!` fields that may legitimately repeat across
 * patches or between a patch and a group.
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

export function failClosedDecode(message: string, cause?: unknown): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'decode_failed',
    message,
    retryable: false,
    ...(cause !== undefined ? { cause } : {}),
  }
}

export function commitPatchbayMutation<TMutation extends MutationParameters>(
  mutation: GraphQLTaggedNode,
  variables: TMutation['variables'],
): Promise<Result<TMutation['response'], ApiError>> {
  const startEpoch = currentSessionEpoch()
  const environment = getPatchbayEnvironment()
  return new Promise<Result<TMutation['response'], ApiError>>((resolvePromise) => {
    commitMutation<TMutation>(environment, {
      mutation,
      variables,
      onCompleted(response, errors) {
        if (!isEpochCurrent(startEpoch)) {
          resolvePromise(
            err({
              kind: 'epoch_stale',
              status: null,
              code: 'epoch_stale',
              message: 'Session changed during mutation',
              retryable: false,
            }),
          )
          return
        }
        if (errors && errors.length > 0) {
          resolvePromise(
            err({
              kind: 'server',
              status: 200,
              code: 'graphql_error',
              message: errors[0]?.message ?? 'GraphQL mutation error',
              retryable: false,
            }),
          )
          return
        }
        resolvePromise(ok(response))
      },
      onError(error) {
        if (error instanceof RelayTransportError) {
          resolvePromise(err(error.apiError))
          return
        }
        resolvePromise(
          err({
            kind: 'decode',
            status: null,
            code: 'relay_error',
            message: error.message,
            retryable: false,
            cause: error,
          }),
        )
      },
    })
  })
}
