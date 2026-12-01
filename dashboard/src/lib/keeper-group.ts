export type KeeperGroupName = string | null
export type KeeperGroupObservation = KeeperGroupName | undefined

export function keeperGroupName(value: unknown): KeeperGroupName {
  return typeof value === 'string' ? value.trim() || null : null
}

export function keeperGroupLabel(group: KeeperGroupObservation): string {
  if (group === undefined) return '그룹 미확인'
  return group ?? '그룹 없음'
}


export function compareKeeperGroupNames(a: KeeperGroupObservation, b: KeeperGroupObservation): number {
  if (a === b) return 0
  if (a === undefined || b === undefined) return a === undefined ? 1 : -1
  if (a === null || b === null) return a === null ? 1 : -1
  return a.localeCompare(b, 'ko')
}
