/**
 * A cable that starts at one Goal, as a lane card's patchbay band words it: the Goal by its title and
 * the event that rings the cable by name.
 *
 * Only the server says that a jack is a Goal's (`lanes-patch-links.ts`); the patchbay parsers read no
 * Goal jack. So a cable the rack handed over is not worded here, and the band draws its jack as written.
 */

import type { LaneCableFields, LaneCableOutPort } from './lanes-patch-links'
import { goalPhaseLabelKo, shortPortLabel } from './patchbay-model'

/** The events a Goal's jack can carry: every one the server's enum names for a Goal, and `ALL`. */
type GoalOutPort = Extract<LaneCableOutPort, 'ALL' | `GOAL_${string}`>

/**
 * What each Goal event is called on a cable row. A phase is called what the rack calls it in a gate
 * (`GOAL_PHASE_OPTIONS`), and `ALL` what the rack calls it on any jack.
 */
const GOAL_PORT_LABEL: Readonly<Record<GoalOutPort, string>> = {
  ALL: shortPortLabel('all'),
  GOAL_PHASE_CHANGED: '단계 바뀜',
  GOAL_EXECUTING: goalPhaseLabelKo('executing'),
  GOAL_VERIFYING: goalPhaseLabelKo('verifying'),
  GOAL_AWAITING_CONFIRMATION: goalPhaseLabelKo('awaiting_confirmation'),
  GOAL_COMPLETED: goalPhaseLabelKo('completed'),
  GOAL_BLOCKED: goalPhaseLabelKo('blocked'),
  GOAL_PAUSED: goalPhaseLabelKo('paused'),
  GOAL_DROPPED: goalPhaseLabelKo('dropped'),
  GOAL_CRITERION_REVIEWED: '기준 검토',
}

/**
 * The title of every Goal the list holds, by id: the Goals on the lane cards and the active Goals no lane
 * holds yet. A Goal the list does not hold, such as a closed one, has no title here.
 */
export function goalTitlesById(
  lanes: readonly { readonly goals: readonly GoalTitle[] }[],
  unassignedGoals: readonly GoalTitle[],
): ReadonlyMap<string, string> {
  const titles = new Map<string, string>()
  for (const goal of unassignedGoals) titles.set(goal.id, goal.title)
  for (const lane of lanes) {
    for (const goal of lane.goals) titles.set(goal.id, goal.title)
  }
  return titles
}

interface GoalTitle {
  readonly id: string
  readonly title: string
}

/** A cable's source when it is one Goal: the Goal as the list names it and the event that rings the cable. */
export interface LaneCableGoalSource {
  readonly goalId: string
  /** The Goal's title, or its id when the list holds no such Goal. */
  readonly name: string
  readonly event: string
}

/**
 * The Goal a cable starts at, or null when its source is not one Goal. The patchbay parsers read no
 * Goal jack, so only the server's answer says so; a cable the rack handed over, and an event this table
 * does not name, are drawn from the jack as written.
 */
export function laneCableGoalSource(
  cable: Pick<LaneCableFields, 'ends' | 'fromPort'>,
  goalTitleOf: (goalId: string) => string | null,
): LaneCableGoalSource | null {
  const source = cable.ends?.source
  if (source === undefined || source.kind !== 'goal' || cable.fromPort === undefined) return null
  const labels: Readonly<Partial<Record<LaneCableOutPort, string>>> = GOAL_PORT_LABEL
  const event = labels[cable.fromPort]
  if (event === undefined) return null
  return { goalId: source.goalId, name: goalTitleOf(source.goalId) ?? source.goalId, event }
}
