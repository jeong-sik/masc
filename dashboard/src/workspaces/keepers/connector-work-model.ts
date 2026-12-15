import type { ConnectorTimelineTarget } from '../../routes/paths'
import type { GoalItem, GoalPhase, TaskItem, TaskStatus } from '../work/types'
import { newestFirst, rowKeeper, type TimelineRow } from './connector-timeline-model'
import { workGoalId } from './connector-timeline-scope'

export const workKinds = { task: '작업', goal: 'Goal', patch: '패치', other: '미연결' }
export type WorkKind = keyof typeof workKinds
type Task = Pick<TaskItem, 'id' | 'title' | 'status' | 'goalId' | 'assignee'>
type Goal = Pick<GoalItem, 'id' | 'title' | 'phase'>
export interface WorkCatalog {
  tasks: ReadonlyMap<string, Task>
  goals: ReadonlyMap<string, Goal>
}

const taskStates = {
  Todo: '시작 전', Claimed: '배정', InProgress: '진행 중',
  AwaitingVerification: '검토 대기', Done: '완료', Cancelled: '취소',
} satisfies Record<TaskStatus, string>
const goalStates = {
  Executing: '진행 중', Verifying: '검증 중', Awaiting_confirmation: '확인 대기',
  Blocked: '진행 막힘', Paused: '일시 정지', Completed: '완료', Dropped: '중단',
} satisfies Record<GoalPhase, string>

export interface WorkRef { kind: WorkKind; id: string }
export interface WorkGroup extends WorkRef {
  key: string
  title: string
  state: string | null
  assignee: string | null
  rows: TimelineRow[]
  latest: TimelineRow
  waiting: number
  attention: number
  fromCurrentTask: number
  keepers: Set<string>
  related: Set<string>
}

export function workTarget(target?: ConnectorTimelineTarget): WorkRef | null {
  return target?.kind === 'task' || target?.kind === 'goal' || target?.kind === 'patch'
    ? { kind: target.kind, id: target.id } : null
}

export const workKey = (kind: WorkKind, id: string) => JSON.stringify([kind, id])

function makeGroup({ kind, id }: WorkRef, row: TimelineRow, catalog: WorkCatalog): WorkGroup {
  const task = kind === 'task' ? catalog.tasks.get(id) : null
  const goal = kind === 'goal' ? catalog.goals.get(id) : null
  const title = task?.title ?? goal?.title ?? (row.flow === 'patch' ? row.patchName : kind === 'other' ? '연결 정보가 없는 활동' : id)
  return {
    kind, id, title, key: workKey(kind, id), latest: row, rows: [],
    state: task ? taskStates[task.status] : goal ? goalStates[goal.phase] : null,
    assignee: task?.assignee ?? null,
    waiting: 0, attention: 0, fromCurrentTask: 0, keepers: new Set(), related: new Set(),
  }
}

// The Task link in today's work catalog is useful when the log only has a
// Task id. Never rewrite an event's own Goal, or infer a relationship from
// an assignee, cable endpoint, timestamp, tool argument or result body.
export function indexWork(rows: readonly TimelineRow[], catalog: WorkCatalog) {
  const groups = new Map<string, WorkGroup>()
  const add = (kind: WorkKind, id: string, row: TimelineRow) => {
    const key = workKey(kind, id)
    const item = groups.get(key) ?? makeGroup({ kind, id }, row, catalog)
    groups.set(key, item)
    item.rows.push(row)
    if (newestFirst(row, item.latest) < 0) item.latest = row
    if (row.outcome === 'waiting') item.waiting++
    if (['failed', 'attention', 'malformed', 'unsettled', 'expired', 'interrupted'].includes(row.outcome)) item.attention++
    const keeper = rowKeeper(row)
    if (keeper) item.keepers.add(keeper)
    return item
  }
  for (const row of rows) {
    if (row.flow === 'patch') {
      add('patch', row.patchId, row)
      continue
    }
    const task = row.scopes.find(s => s.group === 'task')?.label
    const recordedGoal = row.scopes.find(s => s.group === 'goal')?.label
    // A suppressed or unrecognizable recorded Goal must not be reassigned
    // to a different Goal just because the Task moved in the meantime.
    const inherit = task && (row.flow !== 'decision' || !row.goalSpecified)
    const goal = recordedGoal ?? (inherit ? workGoalId(catalog.tasks.get(task)?.goalId) : null)
    if (task) {
      const group = add('task', task, row)
      if (goal) group.related.add(workKey('goal', goal))
    }
    if (goal) {
      const group = add('goal', goal, row)
      if (task) group.related.add(workKey('task', task))
      if (!recordedGoal) group.fromCurrentTask++
    }
    if (!task && !goal) add('other', '', row)
  }
  const ordered = [...groups.values()].sort((a, b) =>
    Number(b.waiting > 0) - Number(a.waiting > 0) || newestFirst(a.latest, b.latest) || Number(a.kind !== 'task') - Number(b.kind !== 'task') || a.key.localeCompare(b.key))
  return { groups, ordered }
}
