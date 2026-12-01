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
