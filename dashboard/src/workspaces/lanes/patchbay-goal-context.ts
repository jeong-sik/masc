/** The goals the rack can name, and what the gates of its cables are read against. */

import { useMemo } from 'react'
import type { LanesGoal } from './lanes-model'
import type { GateEvalContext, PatchbayGroup } from '../../patchbay/patchbay-model'

export interface GoalContext {
  readonly goalPhases: ReadonlyMap<string, string>
  readonly goalTitleById: ReadonlyMap<string, string>
  /** The goals the filter and a gate offer, in order. */
  readonly goalFilterIds: readonly string[]
  readonly gateContext: GateEvalContext
}

export function useGoalContext(input: {
  readonly goals: readonly LanesGoal[]
  /** The goals the workspace's patches serve. A preset preview serves none of them. */
  readonly linkedGoalIds: readonly string[]
  readonly groups: readonly PatchbayGroup[]
  /** The groups a preview draws and the workspace does not have. */
  readonly previewOnlyGroupIds: ReadonlySet<string> | undefined
}): GoalContext {
  const { goals, linkedGoalIds, groups, previewOnlyGroupIds } = input
  const goalPhases = useMemo(() => new Map(goals.map((g) => [g.id, g.phase])), [goals])
  const goalTitleById = useMemo(() => new Map(goals.map((g) => [g.id, g.title])), [goals])
  const goalFilterIds = useMemo(() => [...new Set([
    ...linkedGoalIds,
    ...groups.flatMap((g) => g.goals),
    ...goals.map((g) => g.id),
  ])].sort(), [linkedGoalIds, groups, goals])
  // A group a preset preview or a walkthrough draws but the server does not have has no members, so "has an
  // idle member" has no answer for it. Leaving it out of the context makes its gates read as unknown, not closed.
  const gateContext = useMemo<GateEvalContext>(
    () => ({
      groups: previewOnlyGroupIds === undefined ? groups : groups.filter((g) => !previewOnlyGroupIds.has(g.id)),
      goalPhases,
    }),
    [groups, goalPhases, previewOnlyGroupIds],
  )
  return { goalPhases, goalTitleById, goalFilterIds, gateContext }
}
