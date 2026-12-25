/** The lines of the list by group: a heading for each group, and its Keepers under it while it is open. */

import type { KeeperGroupObservation } from '../../lib/keeper-group'
import { persistentSignal } from '../../lib/persisted-ui-signal'
import { needsRosterAttention } from './keeper-roster-view'
import type { KeeperRosterItem } from './types'

export interface RosterGroup {
  readonly key: string
  readonly group: KeeperGroupObservation
  readonly size: number
  /** How many are in a turn now. */
  readonly working: number
  /** How many go no further until a person does something. */
  readonly stuck: number
  readonly open: boolean
}

export type RosterLine =
  | { readonly kind: 'group'; readonly key: string; readonly group: RosterGroup }
  /** `groupKey` is null in a list that is not by group. */
  | { readonly kind: 'keeper'; readonly key: string; readonly groupKey: string | null; readonly keeper: KeeperRosterItem }

/** The groups a person closed, by key. The browser keeps them. */
export const closedRosterGroups = persistentSignal<readonly string[]>({
  key: 'masc:keepers:roster-groups-closed:v1',
  defaultValue: [],
  deserialize: (raw) => {
    const parsed: unknown = JSON.parse(raw)
    return Array.isArray(parsed) ? parsed.filter((key): key is string => typeof key === 'string') : []
  },
})

export function toggleRosterGroup(key: string): void {
  const closed = closedRosterGroups.peek()
  closedRosterGroups.value = closed.includes(key) ? closed.filter((other) => other !== key) : [...closed, key]
}

/** A Keeper's line has its name for a key. No name has a colon in it, so no group's key is one. */
export function rosterGroupKey(group: KeeperGroupObservation): string {
  if (group === undefined) return '::unread'
  return group === null ? '::none' : `:${group}`
}

export function keeperLine(keeper: KeeperRosterItem, groupKey: string | null = null): RosterLine {
  return { kind: 'keeper', key: keeper.name, groupKey, keeper }
}

/**
 * `keepers` stand in the order of their groups. The Keeper on display is listed under its group's heading even when
 * the group is closed, so what the page shows can always be found in the list.
 */
export function groupedLines(
  keepers: readonly KeeperRosterItem[],
  closed: readonly string[],
  selected: string | null,
): readonly RosterLine[] {
  const members = new Map<string, KeeperRosterItem[]>()
  for (const keeper of keepers) {
    const key = rosterGroupKey(keeper.group)
    const group = members.get(key)
    if (group) group.push(keeper)
    else members.set(key, [keeper])
  }
  return [...members].flatMap(([key, group]): readonly RosterLine[] => {
    const open = !closed.includes(key)
    return [
      {
        kind: 'group',
        key,
        group: {
          key,
          group: group[0]?.group,
          size: group.length,
          working: group.filter((keeper) => keeper.active_turn !== null).length,
          stuck: group.filter(needsRosterAttention).length,
          open,
        },
      },
      ...group.filter((keeper) => open || keeper.name === selected).map((keeper) => keeperLine(keeper, key)),
    ]
  })
}
