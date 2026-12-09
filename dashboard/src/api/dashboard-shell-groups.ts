import { graphql } from 'relay-runtime'
import { fetchRelayQuery } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { isRecord } from '../lib/type-guards'
import type { DashboardShellGroup } from '../types/dashboard-execution'
import type { DashboardShellGroupsQuery } from '../__generated__/DashboardShellGroupsQuery.graphql'

const dashboardShellGroupsQuery = graphql`
  query DashboardShellGroupsQuery {
    keeperGroups {
      __typename
      ... on KeeperGroupsSnapshot {
        groups {
          name
          keepers
        }
        configuredKeeperNames
      }
      ... on KeeperGroupsUnavailable {
        detail
      }
    }
  }
`

export function decodeDashboardShellGroups(raw: unknown): readonly DashboardShellGroup[] {
  if (!Array.isArray(raw)) throw new Error('Invalid Dashboard shell groups')
  return raw.map((row) => {
    if (!isRecord(row)
      || !(row.group === null || (typeof row.group === 'string' && row.group.trim().length > 0))
      || typeof row.keeper_count !== 'number'
      || !Array.isArray(row.keepers)
      || row.keeper_count !== row.keepers.length
      || !row.keepers.every((keeper): keeper is string => typeof keeper === 'string' && keeper.trim().length > 0)) {
      throw new Error('Invalid Dashboard shell group')
    }
    return { group: row.group, keeper_count: row.keeper_count, keepers: row.keepers }
  })
}

export async function fetchConfiguredKeeperGroups(signal?: AbortSignal): Promise<
  Result<
    {
      readonly groups: readonly DashboardShellGroup[]
      readonly configuredKeeperNames: readonly string[]
    },
    ApiError
  >
> {
  const res = await fetchRelayQuery<DashboardShellGroupsQuery>(
    dashboardShellGroupsQuery,
    {},
    signal ? { signal } : {},
  )
  if (!res.ok) return res
  const keeperGroups = res.value.keeperGroups
  if (keeperGroups.__typename === 'KeeperGroupsUnavailable') {
    return err({
      kind: 'decode',
      status: 200,
      code: 'keeper_groups_unavailable',
      message: keeperGroups.detail,
      retryable: true,
    })
  }
  if (keeperGroups.__typename !== 'KeeperGroupsSnapshot') {
    return err({
      kind: 'decode',
      status: 200,
      code: 'keeper_groups_unavailable',
      message: `KeeperGroupsResult has unknown typename ${JSON.stringify(keeperGroups.__typename)}`,
      retryable: true,
    })
  }
  const groups: DashboardShellGroup[] = []
  for (const row of keeperGroups.groups) {
    if (
      row.name === undefined
      || (row.name !== null && row.name.trim().length === 0)
      || !row.keepers.every((keeper) => keeper.trim().length > 0)
    ) {
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_keeper_group',
        message: 'Invalid Dashboard shell group',
        retryable: false,
      })
    }
    groups.push({
      group: row.name,
      keeper_count: row.keepers.length,
      keepers: row.keepers,
    })
  }
  return ok({
    groups,
    configuredKeeperNames: keeperGroups.configuredKeeperNames,
  })
}
