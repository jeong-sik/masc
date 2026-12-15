import { graphql } from 'relay-runtime'
import type {
  KeeperRosterNamesQuery,
  KeeperRosterNamesQuery$data,
} from '../__generated__/KeeperRosterNamesQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { fetchRelaySnapshot } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { isRecord } from '../lib/type-guards'

const keeperRosterNamesQuery = graphql`
  query KeeperRosterNamesQuery($withOwnership: Boolean!) {
    keepers {
      keepers {
        __typename
        ... on KeeperRosterReady {
          name
          ownership @include(if: $withOwnership) {
            kind
            ownerAccountId
          }
        }
        ... on KeeperRosterDeclared {
          name
        }
        ... on KeeperRosterUnreadable {
          name
          ownership @include(if: $withOwnership) {
            kind
            ownerAccountId
          }
        }
      }
    }
  }
`

export function mapRelayKeeperRosterNames(
  page: KeeperRosterNamesQuery$data['keepers'] | null | undefined,
): Result<readonly string[], ApiError> {
  if (!page || !Array.isArray(page.keepers as unknown)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_roster',
      message: 'Query.keepers 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  const seen = new Set<string>()
  const names: string[] = []
  for (const row of page.keepers) {
    if (!isRecord(row)) {
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_keeper_roster',
        message: 'Query.keepers: Keeper 행 형식이 잘못되었습니다.',
        retryable: false,
      })
    }
    let rawName: string
    switch (row.__typename) {
      case 'KeeperRosterReady':
      case 'KeeperRosterDeclared':
      case 'KeeperRosterUnreadable':
        rawName = row.name
        break
      default: {
        const unknownRow: '%other' = row.__typename
        return err({
          kind: 'decode',
          status: 200,
          code: 'invalid_keeper_roster',
          message: `Query.keepers: 알 수 없는 KeeperRosterRow 분기: ${String(unknownRow)}`,
          retryable: false,
        })
      }
    }
    const trimmed = typeof rawName === 'string' ? rawName.trim() : ''
    if (trimmed && !seen.has(trimmed)) {
      seen.add(trimmed)
      names.push(trimmed)
    }
  }
  return ok(names)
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
