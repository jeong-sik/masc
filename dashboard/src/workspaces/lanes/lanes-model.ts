/**
 * Pure loose-coupling projection for `1 Lanes → Workflows`.
 *
 * Joins existing authoritative MASC records — Schedules (`masc.keeper_wake` |
 * `masc.lane_act`), Add-on Lane modules (`lane_output` cables & `run_id`),
 * Keeper subscriptions (with optional `wake`), Keepers (with live `turnDoing`),
 * Tasks (`assignee`), and Goals (`goal_task_links`) — into connected components
 * with zero shadow state and zero mandatory coupling. Any piece may be absent.
 */

import { isKeeperHealthFailing } from '../../api/keeper-diagnostics'
import { isKeeperPathResting } from '../keepers/keepers-api'
import type { KeeperRosterItem } from '../keepers/types'
import { turnDoing, TURN_RUNNING_PHRASE, type TurnDoing } from '../keepers/turn-doing'
import { modulesOf, type Rack, type RackModule } from '../runtime/addon-rack'
import {
  subscriptionPatches,
  subscriptionState,
  type SubscriptionConfig,
  type SubscriptionPatch,
} from '../runtime/addon-subscriptions'
import { isTerminalSchedule, scheduleKey, type ScheduleRow } from '../work/schedule-observation'
import type { GoalItem, TaskItem } from '../work/types'

export interface LaneKeeperNode {
  readonly name: string
  readonly roster: KeeperRosterItem | null
  readonly activeTurnDoing: TurnDoing | null
  readonly running: boolean
  readonly failing: boolean
  readonly resting: boolean
  readonly subscriptions: readonly SubscriptionPatch[]
  readonly activeTaskCount: number
  readonly awaitingVerificationCount: number
}

export interface LaneTaskCounts {
  readonly total: number
  readonly todo: number
  readonly inProgress: number
  readonly awaitingVerification: number
  readonly done: number
}

export interface LaneStageActivity {
  readonly triggerActive: boolean
  readonly addonActive: boolean
  readonly keeperActive: boolean
  readonly goalAttention: boolean
}

export interface WorkflowLaneCard {
  readonly id: string
  readonly title: string
  readonly runIds: readonly string[]
  readonly stageActivity: LaneStageActivity
  readonly schedules: readonly ScheduleRow[]
  readonly modules: readonly RackModule[]
  readonly keepers: readonly LaneKeeperNode[]
  readonly tasks: readonly TaskItem[]
  readonly taskCounts: LaneTaskCounts
  readonly goals: readonly GoalItem[]
}

export interface WorkflowLanesSnapshot {
  readonly lanes: readonly WorkflowLaneCard[]
  readonly unassignedGoals: readonly GoalItem[]
  readonly idleKeepers: readonly KeeperRosterItem[]
  readonly summary: {
    readonly laneCount: number
    readonly runningKeeperCount: number
    readonly pendingSignalCount: number
    readonly attentionGoalCount: number
  }
}

export interface BuildWorkflowLanesInput {
  readonly schedules: readonly ScheduleRow[]
  readonly rack: Rack | null
  readonly subscriptions: SubscriptionConfig | null
  readonly keepers: readonly KeeperRosterItem[]
  readonly goals: readonly GoalItem[]
  readonly tasks: readonly TaskItem[]
}

class DisjointSet {
  private readonly parent = new Map<string, string>()

  add(node: string): void {
    if (!this.parent.has(node)) this.parent.set(node, node)
  }

  find(node: string): string {
    this.add(node)
    let cur = node
    while (this.parent.get(cur) !== cur) {
      const next = this.parent.get(cur)!
      this.parent.set(cur, this.parent.get(next)!)
      cur = next
    }
    return cur
  }

  union(a: string, b: string): void {
    const ra = this.find(a)
    const rb = this.find(b)
    if (ra !== rb) this.parent.set(rb, ra)
  }

  groups(): Map<string, string[]> {
    const out = new Map<string, string[]>()
    for (const node of this.parent.keys()) {
      const root = this.find(node)
      const list = out.get(root) ?? []
      list.push(node)
      out.set(root, list)
    }
    return out
  }
}

const kSchedule = (id: string) => `sched:${id}`
const kRun = (id: string) => `run:${id}`
const kModule = (id: string) => `mod:${id}`
const kInstall = (id: string) => `inst:${id}`
const kKeeper = (name: string) => `keeper:${name}`
const kTask = (id: string) => `task:${id}`
const kGoal = (id: string) => `goal:${id}`

function isGoalOpen(goal: GoalItem): boolean {
  return goal.phase !== 'Completed' && goal.phase !== 'Dropped'
}

function isGoalNeedsAttention(goal: GoalItem): boolean {
  return goal.phase === 'Verifying' || goal.phase === 'Awaiting_confirmation' || goal.phase === 'Blocked'
}

function isScheduleActiveNow(row: ScheduleRow): boolean {
  const s = row.status?.toLowerCase()
  return s === 'due' || s === 'running' || row.queueStatus === 'matched_pending'
}

function summarizeKeeperTurn(roster: KeeperRosterItem | null): {
  readonly running: boolean
  readonly activeTurnDoing: TurnDoing | null
  readonly failing: boolean
  readonly resting: boolean
} {
  if (roster === null) {
    return { running: false, activeTurnDoing: null, failing: false, resting: false }
  }
  const active = roster.active_turn
  const running = active !== null
  const activeTurnDoing = active === null
    ? null
    : active.preview != null
      ? turnDoing(active.preview)
      : { phrase: TURN_RUNNING_PHRASE, sinceUnix: null, tone: 'info' as const }
  const failing = isKeeperHealthFailing(roster) || roster.failing_since != null
  const resting = isKeeperPathResting(roster) && !running
  return { running, activeTurnDoing, failing, resting }
}

function countTasks(tasks: readonly TaskItem[]): LaneTaskCounts {
  let todo = 0
  let inProgress = 0
  let awaitingVerification = 0
  let done = 0
  for (const task of tasks) {
    switch (task.status) {
      case 'Todo':
        todo += 1
        break
      case 'Claimed':
      case 'InProgress':
        inProgress += 1
        break
      case 'AwaitingVerification':
        awaitingVerification += 1
        break
      case 'Done':
        done += 1
        break
      case 'Cancelled':
        break
    }
  }
  return { total: todo + inProgress + awaitingVerification + done, todo, inProgress, awaitingVerification, done }
}

function deriveLaneTitle(
  goals: readonly GoalItem[],
  runIds: readonly string[],
  schedules: readonly ScheduleRow[],
  keepers: readonly LaneKeeperNode[],
  modules: readonly RackModule[],
): string {
  const firstGoal = goals[0]
  if (firstGoal) {
    return goals.length > 1 ? `${firstGoal.title} 외 ${goals.length - 1}개 목표` : firstGoal.title
  }
  const firstRun = runIds[0]
  if (firstRun) {
    return runIds.length > 1 ? `묶음 ${firstRun} 외 ${runIds.length - 1}` : `묶음 · ${firstRun}`
  }
  const titledSchedule = schedules.find(
    (s) => s.definition?.kind === 'keeper' && s.definition.title !== null && s.definition.title.trim() !== '',
  )
  if (titledSchedule?.definition?.kind === 'keeper' && titledSchedule.definition.title) {
    return titledSchedule.definition.title
  }
  if (keepers.length > 0) {
    const first = keepers[0]!.name
    return keepers.length > 1 ? `${first} 외 ${keepers.length - 1}명 흐름` : `${first} 작업 흐름`
  }
  if (modules.length > 0) {
    return modules[0]!.title
  }
  return schedules[0]?.scheduleId ?? '작업 흐름'
}

function compareBoolDesc(a: boolean, b: boolean): number {
  return a === b ? 0 : a ? -1 : 1
}

function compareLanes(a: WorkflowLaneCard, b: WorkflowLaneCard): number {
  return (
    compareBoolDesc(a.stageActivity.keeperActive, b.stageActivity.keeperActive)
    || compareBoolDesc(a.stageActivity.goalAttention, b.stageActivity.goalAttention)
    || compareBoolDesc(a.stageActivity.triggerActive, b.stageActivity.triggerActive)
    || compareBoolDesc(a.stageActivity.addonActive, b.stageActivity.addonActive)
    || compareBoolDesc(a.goals.some(isGoalOpen), b.goals.some(isGoalOpen))
    || a.title.localeCompare(b.title)
    || a.id.localeCompare(b.id)
  )
}

export function buildWorkflowLanes(input: BuildWorkflowLanesInput): WorkflowLanesSnapshot {
  const ds = new DisjointSet()
  const activeSchedules = input.schedules.filter((row) => !isTerminalSchedule(row.status))
  const modules = input.rack ? modulesOf(input.rack) : []
  // Require rack visibility metadata before interpreting operator-read subscription states
  // so operator-only modules are never falsely flagged as unread for a Keeper.
  const patches = input.rack && input.subscriptions
    ? subscriptionPatches(input.rack, input.subscriptions)
    : []
  const liveTasks = input.tasks.filter((task) => task.status !== 'Cancelled')

  const rosterByName = new Map(input.keepers.map((k) => [k.name, k]))
  const scheduleByKey = new Map(activeSchedules.map((s) => [scheduleKey(s), s]))
  const moduleById = new Map(modules.map((m) => [m.id, m]))
  const taskById = new Map(liveTasks.map((t) => [t.id, t]))
  const goalById = new Map(input.goals.map((g) => [g.id, g]))

  const participatingKeepers = new Set<string>()
  const linkedGoalIds = new Set<string>()

  // 1. Add-on modules & live/stopped intra-run lane_output cables.
  for (const mod of modules) {
    const mKey = kModule(mod.id)
    ds.add(mKey)
    if (mod.runId !== null) ds.union(mKey, kRun(mod.runId))
    if (mod.installationId !== null) ds.union(mKey, kInstall(mod.installationId))
  }
  for (const cable of input.rack?.cables ?? []) {
    if (cable.kind !== 'lane_output') continue
    if (cable.state !== 'connected' && cable.state !== 'producer_stopped') continue
    const toKey = kModule(cable.toModuleId)
    ds.add(toKey)
    if (cable.fromModuleId !== null) ds.union(toKey, kModule(cable.fromModuleId))
    else ds.union(toKey, kInstall(cable.installationId))
  }

  // 2. Keeper subscriptions (Addon output -> Keeper).
  for (const patch of patches) {
    const sub = patch.subscription
    const keeperKey = kKeeper(sub.keeperName)
    participatingKeepers.add(sub.keeperName)
    ds.add(keeperKey)
    if (patch.moduleId !== null) {
      ds.union(keeperKey, kModule(patch.moduleId))
    } else {
      // Stray subscription targeting a run where this installation does not live:
      // group by its declared run only, avoiding cross-run merging via kInstall.
      ds.union(keeperKey, kRun(sub.runId))
    }
  }

  // 3. Active Schedules (keeper_wake -> Keeper, lane_act -> Add-on installation).
  for (const [rowKey, row] of scheduleByKey) {
    const sKey = kSchedule(rowKey)
    ds.add(sKey)
    if (row.definition?.kind === 'keeper') {
      participatingKeepers.add(row.definition.keeper)
      ds.union(sKey, kKeeper(row.definition.keeper))
    } else if (row.definition?.kind === 'lane') {
      ds.union(sKey, kInstall(row.definition.installation))
    } else if (row.keeperName) {
      participatingKeepers.add(row.keeperName)
      ds.union(sKey, kKeeper(row.keeperName))
    }
  }

  // 4. Open Tasks -> assigned Keeper and/or open Goal.
  // Exclude historical Done tasks and closed goals from bridging Keepers across lanes.
  for (const task of taskById.values()) {
    if (task.status === 'Done') continue
    const assignee = task.assignee?.trim() ?? ''
    if (assignee === '') continue
    const goal = task.goalId !== null ? goalById.get(task.goalId) ?? null : null
    const tKey = kTask(task.id)
    participatingKeepers.add(assignee)
    ds.union(tKey, kKeeper(assignee))
    if (goal !== null && isGoalOpen(goal)) {
      linkedGoalIds.add(goal.id)
      ds.union(tKey, kGoal(goal.id))
    }
  }

  // Attach unassigned and Done tasks belonging to already-active open Goals so progress counts match.
  for (const task of taskById.values()) {
    if (task.goalId === null || !linkedGoalIds.has(task.goalId)) continue
    const assignee = task.assignee?.trim() ?? ''
    if (assignee === '' || task.status === 'Done') {
      ds.union(kTask(task.id), kGoal(task.goalId))
    }
  }

  // Keepers running an active turn with no schedule/subscription/task still appear as live lanes.
  for (const keeper of rosterByName.values()) {
    if (keeper.active_turn !== null && !participatingKeepers.has(keeper.name)) {
      participatingKeepers.add(keeper.name)
      ds.add(kKeeper(keeper.name))
    }
  }

  const patchesByKeeper = new Map<string, SubscriptionPatch[]>()
  for (const patch of patches) {
    const list = patchesByKeeper.get(patch.subscription.keeperName) ?? []
    list.push(patch)
    patchesByKeeper.set(patch.subscription.keeperName, list)
  }

  const lanes: WorkflowLaneCard[] = []
  for (const nodes of ds.groups().values()) {
    const schedules: ScheduleRow[] = []
    const groupModules: RackModule[] = []
    const keeperNames: string[] = []
    const tasks: TaskItem[] = []
    const goals: GoalItem[] = []
    const runIds = new Set<string>()

    for (const node of nodes) {
      if (node.startsWith('sched:')) {
        const s = scheduleByKey.get(node.slice(6))
        if (s) schedules.push(s)
      } else if (node.startsWith('mod:')) {
        const m = moduleById.get(node.slice(4))
        if (m) {
          groupModules.push(m)
          if (m.runId !== null) runIds.add(m.runId)
        }
      } else if (node.startsWith('run:')) {
        runIds.add(node.slice(4))
      } else if (node.startsWith('keeper:')) {
        keeperNames.push(node.slice(7))
      } else if (node.startsWith('task:')) {
        const t = taskById.get(node.slice(5))
        if (t) tasks.push(t)
      } else if (node.startsWith('goal:')) {
        const g = goalById.get(node.slice(5))
        if (g) goals.push(g)
      }
    }

    if (schedules.length === 0 && groupModules.length === 0 && keeperNames.length === 0 && tasks.length === 0) {
      continue
    }

    keeperNames.sort((a, b) => a.localeCompare(b))
    const keeperNodes: LaneKeeperNode[] = keeperNames.map((name) => {
      const roster = rosterByName.get(name) ?? null
      const turn = summarizeKeeperTurn(roster)
      const subs = patchesByKeeper.get(name) ?? []
      const owned = tasks.filter((t) => t.assignee?.trim() === name)
      const activeTaskCount = owned.filter((t) => t.status === 'Claimed' || t.status === 'InProgress').length
      const awaitingVerificationCount = owned.filter((t) => t.status === 'AwaitingVerification').length
      return {
        name,
        roster,
        activeTurnDoing: turn.activeTurnDoing,
        running: turn.running,
        failing: turn.failing,
        resting: turn.resting,
        subscriptions: subs,
        activeTaskCount,
        awaitingVerificationCount,
      }
    })

    goals.sort((a, b) => a.priority - b.priority || a.title.localeCompare(b.title))
    schedules.sort((a, b) => (a.nextDueAt ?? a.dueAt ?? '').localeCompare(b.nextDueAt ?? b.dueAt ?? ''))
    groupModules.sort((a, b) => a.id.localeCompare(b.id))
    const sortedRuns = [...runIds].sort((a, b) => a.localeCompare(b))

    const triggerActive = schedules.some(isScheduleActiveNow)
    const addonActive = groupModules.some((m) => m.openAsks > 0)
      || keeperNodes.some((k) => k.subscriptions.some((p) => subscriptionState(p) === 'unread'))
    const keeperActive = keeperNodes.some((k) => k.running)
    const goalAttention = goals.some(isGoalNeedsAttention)
      || tasks.some((t) => t.status === 'AwaitingVerification')

    const title = deriveLaneTitle(goals, sortedRuns, schedules, keeperNodes, groupModules)
    const idSeed = goals[0]
      ? `goal:${goals[0].id}`
      : sortedRuns[0] !== undefined
        ? `run:${sortedRuns[0]}`
        : keeperNames[0] !== undefined
          ? `keeper:${keeperNames[0]}`
          : groupModules[0]
            ? `mod:${groupModules[0].id}`
            : schedules[0]
              ? `sched:${scheduleKey(schedules[0])}`
              : `idx:${lanes.length}`

    lanes.push({
      id: `lane:${idSeed}`,
      title,
      runIds: sortedRuns,
      stageActivity: { triggerActive, addonActive, keeperActive, goalAttention },
      schedules,
      modules: groupModules,
      keepers: keeperNodes,
      tasks,
      taskCounts: countTasks(tasks),
      goals,
    })
  }

  lanes.sort(compareLanes)

  const uniqueGoals = [...goalById.values()]
  const uniqueKeepers = [...rosterByName.values()]
  const uniqueActiveSchedules = [...scheduleByKey.values()]

  const unassignedGoals = uniqueGoals
    .filter((g) => isGoalOpen(g) && !linkedGoalIds.has(g.id))
    .sort((a, b) => a.priority - b.priority || a.title.localeCompare(b.title))

  const idleKeepers = uniqueKeepers
    .filter((k) => !participatingKeepers.has(k.name))
    .sort((a, b) => a.name.localeCompare(b.name))

  const runningKeeperCount = uniqueKeepers.filter((k) => k.active_turn !== null).length
  const pendingSignalCount =
    uniqueActiveSchedules.filter(isScheduleActiveNow).length
    + patches.filter((p) => subscriptionState(p) === 'unread').length
    + modules.reduce((acc, m) => acc + m.openAsks, 0)
  const attentionGoalCount = uniqueGoals.filter(isGoalNeedsAttention).length

  return {
    lanes,
    unassignedGoals,
    idleKeepers,
    summary: {
      laneCount: lanes.length,
      runningKeeperCount,
      pendingSignalCount,
      attentionGoalCount,
    },
  }
}
