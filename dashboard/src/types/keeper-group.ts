import type { KeeperGroupName } from '../lib/keeper-group'

export interface DashboardShellGroup {
  readonly group: KeeperGroupName
  readonly keeper_count: number
  readonly keepers: readonly string[]
}
