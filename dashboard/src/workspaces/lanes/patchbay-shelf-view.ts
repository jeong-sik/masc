/** How the reader looks at the shelves: what is filtered, which cards are open, which goal is in focus. None of it is part of the patch. */

import { useCallback, useState } from 'react'
import { moduleAddrKey } from '../../lib/patchbay-address'
import type { PatchbayCategoryFilter } from '../../patchbay/patchbay-model'

/** How many members a group's 합동 jack asks for until the reader changes it. */
const DEFAULT_QUORUM = 2

/** The part of the view a walkthrough sets aside and gives back. */
export interface ShelfViewSetting {
  readonly expanded: ReadonlySet<string>
  readonly category: PatchbayCategoryFilter
  readonly focusedGoalId: string | null
  readonly toolFilter: string
}

const WHOLE_SHELF: ShelfViewSetting = {
  expanded: new Set(), category: 'all', focusedGoalId: null, toolFilter: '',
}

export interface ShelfView extends ShelfViewSetting {
  /** Puts the shelf as `setting` says, or shows all of it with every card folded. */
  readonly show: (setting?: ShelfViewSetting) => void
  readonly setCategory: (category: PatchbayCategoryFilter) => void
  /** Null shows every goal. */
  readonly focusGoal: (goalId: string | null) => void
  readonly toggleGoal: (goalId: string) => void
  readonly setToolFilter: (query: string) => void
  readonly toggleCard: (cardKey: string) => void
  readonly openCard: (cardKey: string) => void
  /** The goal source whose jacks the domain card lists. */
  readonly goalSource: string
  readonly selectGoalSource: (address: string) => void
  readonly quorumOf: (groupId: string) => number
  readonly stepQuorum: (groupId: string, by: 1 | -1) => void
}

export function useShelfView(): ShelfView {
  const [setting, setSetting] = useState<ShelfViewSetting>(WHOLE_SHELF)
  const [goalSource, selectGoalSource] = useState(() => moduleAddrKey({ kind: 'domain', source: 'goals' }))
  const [quorumByGroup, setQuorumByGroup] = useState<Readonly<Record<string, number>>>({})

  const show = useCallback((next: ShelfViewSetting = WHOLE_SHELF) => setSetting({
    expanded: next.expanded, category: next.category, focusedGoalId: next.focusedGoalId, toolFilter: next.toolFilter,
  }), [])
  const focusGoal = useCallback((focusedGoalId: string | null) => setSetting((prev) => ({ ...prev, focusedGoalId })), [])

  return {
    ...setting,
    show,
    setCategory: (category) => setSetting((prev) => ({ ...prev, category })),
    focusGoal,
    toggleGoal: (goalId) => setSetting((prev) => ({
      ...prev, focusedGoalId: prev.focusedGoalId === goalId ? null : goalId,
    })),
    setToolFilter: (toolFilter) => setSetting((prev) => ({ ...prev, toolFilter })),
    toggleCard: (cardKey) => setSetting((prev) => {
      const expanded = new Set(prev.expanded)
      if (expanded.has(cardKey)) expanded.delete(cardKey)
      else expanded.add(cardKey)
      return { ...prev, expanded }
    }),
    openCard: (cardKey) => setSetting((prev) => (
      prev.expanded.has(cardKey) ? prev : { ...prev, expanded: new Set(prev.expanded).add(cardKey) }
    )),
    goalSource,
    selectGoalSource,
    quorumOf: (groupId) => quorumByGroup[groupId] ?? DEFAULT_QUORUM,
    stepQuorum: (groupId, by) => setQuorumByGroup((prev) => ({
      ...prev, [groupId]: Math.max(1, (prev[groupId] ?? DEFAULT_QUORUM) + by),
    })),
  }
}
