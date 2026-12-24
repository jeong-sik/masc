import { graphql } from 'relay-runtime'
import type {
  KeeperRosterNamesQuery,
  KeeperRosterNamesQuery$data,
} from '../__generated__/KeeperRosterNamesQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { fetchRelaySnapshot } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'

const keeperRosterNamesQuery = graphql`
  query KeeperRosterNamesQuery($withOwnership: Boolean!) {
    keepers {
      members {
        name
        observation @include(if: $withOwnership) {
          __typename
          ... on KeeperRosterReady {
            ownership {
              kind
              ownerAccountId
            }
          }
          ... on KeeperRosterUnreadable {
            ownership {
              kind
              ownerAccountId
            }
          }
        }
      }
    }
  }
`

export function mapRelayKeeperRosterNames(
  page: KeeperRosterNamesQuery$data['keepers'] | null | undefined,
): Result<readonly string[], ApiError> {
  if (!page || !Array.isArray(page.members as unknown)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_roster',
      message: 'Query.keepers 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  return ok(page.members.map(keeper => keeper.name))
}

type RosterOptions = { readonly signal?: AbortSignal; readonly timeoutMs?: number }

export function fetchKeeperRosterRowsGql(opts?: RosterOptions & { readonly withOwnership?: boolean }) {
  return fetchRelaySnapshot<KeeperRosterNamesQuery>(
    keeperRosterNamesQuery,
    { withOwnership: opts?.withOwnership ?? false },
    {
      signal: opts?.signal,
      timeoutMs: opts?.timeoutMs ?? DEFAULT_GET_TIMEOUT_MS,
    },
  )
}

export async function fetchKeeperRosterNamesGql(opts?: RosterOptions): Promise<Result<readonly string[], ApiError>> {
  const res = await fetchKeeperRosterRowsGql(opts)
  return res.ok ? mapRelayKeeperRosterNames(res.value.keepers) : res
}
