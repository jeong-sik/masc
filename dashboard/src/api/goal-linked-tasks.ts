import type { PulseGoalRow_goal$data } from '../__generated__/PulseGoalRow_goal.graphql'

export type GoalTaskSummary = PulseGoalRow_goal$data['linkedTaskSummary']

export type GoalTaskCounts =
  | {
      readonly kind: 'counted'
      readonly total: number
      readonly done: number
      readonly awaiting_verification: number
      /** A lost roster leaves Task counts intact. Only [] confirms no matching Keepers. */
      readonly keeper_names: readonly string[] | null
    }
  | { readonly kind: 'uncounted'; readonly detail: string }

export function linkedTasks(raw: GoalTaskSummary): GoalTaskCounts {
  if (raw.__typename === 'GoalLinkedTasksUncounted') return { kind: 'uncounted', detail: raw.detail }
  if (raw.__typename !== 'GoalLinkedTasksCounted') {
    return { kind: 'uncounted', detail: '이 화면이 모르는 응답입니다.' }
  }
  const { total, done, awaitingVerification, keeperNames } = raw
  if (![total, done, awaitingVerification].every((n) => Number.isSafeInteger(n) && n >= 0)
    || done + awaitingVerification > total) {
    return { kind: 'uncounted', detail: '연결된 Task 수와 상태별 집계가 맞지 않습니다.' }
  }
  const known = Array.isArray(keeperNames) && keeperNames.length <= total
    && keeperNames.every((name) => typeof name === 'string' && name.length > 0 && name === name.trim())
    && new Set(keeperNames).size === keeperNames.length
  return {
    kind: 'counted',
    total,
    done,
    awaiting_verification: awaitingVerification,
    keeper_names: known ? keeperNames : null,
  }
}
