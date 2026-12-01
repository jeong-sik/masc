import { apiGet } from '../core/transport'
import { isRecord } from '../lib/type-guards'
import type { DashboardShellGroup } from '../types/dashboard-execution'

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

export function fetchConfiguredKeeperGroups(signal?: AbortSignal) {
  return apiGet('/api/v1/dashboard/keeper-groups', {
    signal,
    decode: (raw) => {
      if (!isRecord(raw)
        || !Array.isArray(raw.configured_keeper_names)
        || !raw.configured_keeper_names.every((name): name is string => typeof name === 'string')) {
        throw new Error('Invalid configured Keeper inventory')
      }
      return {
        groups: decodeDashboardShellGroups(raw.groups),
        configuredKeeperNames: raw.configured_keeper_names,
      }
    },
  })
}
