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
  query KeeperRosterNamesQuery {
    keepers {
      keepers {
        __typename
        ... on KeeperRosterReady {
          name
        }
        ... on KeeperRosterDeclared {
          name
        }
        ... on KeeperRosterUnreadable {
          name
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

export async function fetchKeeperRosterNamesGql(
  opts?: { readonly signal?: AbortSignal; readonly timeoutMs?: number },
): Promise<Result<readonly string[], ApiError>> {
  const res = await fetchRelaySnapshot<KeeperRosterNamesQuery>(
    keeperRosterNamesQuery,
    {},
    {
      signal: opts?.signal,
      timeoutMs: opts?.timeoutMs ?? DEFAULT_GET_TIMEOUT_MS,
    },
  )
  if (!res.ok) return res
  return mapRelayKeeperRosterNames(res.value.keepers)
}
