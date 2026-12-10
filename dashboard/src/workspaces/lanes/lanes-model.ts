/**
 * Pure loose-coupling projection for `1 Lanes → Workflows`.
 *
 * Joins existing authoritative MASC records — Schedules (`masc.keeper_wake` |
 * `masc.lane_act`, plus cross-Keeper directives via `requestedBy`), Add-on Lane
 * modules (`lane_output` cables & `run_id`), Keeper subscriptions (with optional
 * `wake`), Keepers (with live `turnDoing`, `work_context`, `open_activities`,
 * `waiting_summary`, and `group`), Tasks (`assignee`), and Goals (`goal_task_links`)
 * — into connected flow swimlanes with zero shadow state and zero mandatory coupling.
 * Any piece may be absent.
 */

import { isKeeperHealthFailing } from '../../api/keeper-diagnostics'
import type { Observed } from '../../core/resource-cache'
import { keeperGroupName } from '../../lib/keeper-group'
import { isKeeperPathResting, needsRosterAttention } from '../keepers/keepers-api'
import { isWaitingUnavailable, startReasonLabel } from '../keepers/turn-context'
import { listedOpenWork, turnDoing, TURN_RUNNING_PHRASE, type TurnDoing } from '../keepers/turn-doing'
import { openActivityReachLabel } from '../keepers/turn-open-work'
import type { KeeperRosterItem, KeeperWaitingHead } from '../keepers/types'
import { modulesOf, type Rack, type RackLamp, type RackModule } from '../runtime/addon-rack'
import {
  linkSubscriptions,
  subscriptionState,
  type SubscriptionConfig,
  type SubscriptionLink,
} from '../runtime/addon-subscriptions'
import { isActiveScheduleStatus, scheduleKey, type ScheduleRow } from '../work/schedule-observation'
import type { GoalItem, TaskItem } from '../work/types'

export type LaneActorKind = 'keeper' | 'external_agent' | 'unlisted_keeper' | 'unknown'

export type ExternalAgentConnection = 'connected' | 'disconnected' | 'unknown'

/** Closed sum distinguishing a hard/active fault blocking progress right now
 *  from a prior turn/attempt failure while the current turn is actively progressing. */
export type LaneKeeperFaultState = 'none' | 'active_fault' | 'recovering_turn'

export interface LaneAddonToolLink {
  readonly moduleId: string
  readonly installationId: string | null
  readonly moduleTitle: string
  readonly toolNames: readonly string[]
}

/** Non-roster, non-target assignee absent from live GraphQL `Query.mcpClients`
 *  (covering both disconnected historical external sessions and retired/removed former Keeper names)
 *  holding only goalless or closed-Goal open tasks. */
export interface DisconnectedExternalSession {
  readonly name: string
  readonly tasks: readonly TaskItem[]
  readonly activeTaskCount: number
}

export type AddonServiceRole =
  | 'every_keeper_tools'
  | 'one_keeper_tools'
  | 'browser_host_tools'
  | 'operator_tools'
  | 'unknown_scope_tools'
  | 'subscription_feed'
  | 'keeper_observation'
  | 'operator_observation'
  | 'shared_observation'
  | 'unknown_observation'

export interface LaneAddonServiceItem {
  readonly moduleId: string
  readonly installationId: string | null
  readonly title: string
  readonly lamp: RackLamp
  readonly live: boolean
  readonly workerHidden: boolean
  readonly toolsActive: boolean
  readonly role: AddonServiceRole
  readonly ownerKeeper: string | null
  readonly exportedToolCount: number
  readonly sampleTools: readonly string[]
  readonly subscribedKeepers: readonly string[]
  readonly subscriptionRunUnknown: boolean
  readonly hasUnavailableSubscription: boolean
  readonly unreadableSubscriberCount: number
  readonly activeCallerKeepers: readonly string[]
  readonly openAsks: number
  readonly observationSeq: number | null
  readonly issueReason: string | null
}

export type LaneFlowPulse = 'running' | 'blocked' | 'attention' | 'standby' | 'dormant'

export type LaneFilterLens = 'active' | 'blocked' | 'all'

export interface LaneInboundSchedule {
  readonly row: ScheduleRow
  readonly directedByKeeper: string | null
}

export interface LaneOutboundDirective {
  readonly toKeeper: string
  readonly row: ScheduleRow
}

export interface LaneModuleEdge {
  readonly fromModuleId: string | null
  readonly installationId: string
  readonly toModuleId: string
  readonly outputId: string | null
  readonly state: 'connected' | 'producer_stopped'
}

export interface LaneKeeperNode {
  readonly name: string
  readonly actorKind: LaneActorKind
  readonly externalConnection: ExternalAgentConnection | null
  readonly group: string | null
  readonly roster: KeeperRosterItem | null
  readonly activeTurnDoing: TurnDoing | null
  readonly running: boolean
  readonly faultState: LaneKeeperFaultState
  readonly failing: boolean
  readonly resting: boolean
  readonly offline: boolean
  readonly paused: boolean
  readonly runtimeLabel: string | null
  readonly sandboxLabel: string | null
  readonly activeReachLabel: string | null
  readonly whereSummary: readonly string[]
  readonly activeTurnStartedAtMs: number | null
  readonly turnStartReasons: readonly string[]
  readonly turnTaskId: string | null
  readonly turnTextTail: string | null
  readonly blockerText: string | null
  readonly addonToolLinks: readonly LaneAddonToolLink[]
  readonly queuedHoldingCount: number
  readonly needsOperatorStart: boolean
  readonly waitingHeads: readonly KeeperWaitingHead[]
  readonly waitingUnavailable: { readonly reason: string | null } | null
  readonly turns24h: number | null
  readonly inboundSchedules: readonly LaneInboundSchedule[]
  readonly outboundDirectives: readonly LaneOutboundDirective[]
  readonly assignedTasks: readonly TaskItem[]
  readonly subscriptions: readonly SubscriptionLink[]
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

/**
 * One thing that stops a flow, with what a reader opens to act on it: a Keeper in an active fault, a
 * Keeper an operator has to start, a Goal in `Blocked`, or an open Task whose rejection nobody answered.
 */
export type LaneBlocker =
  | { readonly kind: 'keeper_fault'; readonly keeper: string }
  | { readonly kind: 'keeper_needs_start'; readonly keeper: string }
  | { readonly kind: 'goal_blocked'; readonly goalId: string; readonly title: string }
  | { readonly kind: 'rejection_unanswered'; readonly taskId: string }

/** Provenance of `WorkflowLaneCard.title`; `'default'` is the defensive fallback in `deriveLaneTitle`. */
export type LaneTitleSource =
  | 'goal'
  | 'run'
  | 'group_fallback'
  | 'schedule_title'
  | 'keeper'
  | 'module'
  | 'schedule_id'
  | 'default'

export interface WorkflowLaneCard {
  readonly id: string
  readonly title: string
  readonly titleSource: LaneTitleSource
  readonly runIds: readonly string[]
  readonly groups: readonly string[]
  readonly flowPulse: LaneFlowPulse
  /** What stops the flow now. A flow is blocked exactly when this is not empty. */
  readonly blockers: readonly LaneBlocker[]
  readonly stageActivity: LaneStageActivity
  readonly schedules: readonly ScheduleRow[]
  readonly laneSchedules: readonly ScheduleRow[]
  readonly modules: readonly RackModule[]
  readonly moduleEdges: readonly LaneModuleEdge[]
  readonly keepers: readonly LaneKeeperNode[]
  readonly tasks: readonly TaskItem[]
  readonly unassignedTasks: readonly TaskItem[]
  readonly taskCounts: LaneTaskCounts
  readonly goals: readonly GoalItem[]
}

/**
 * The Keepers and groups the patchbay wires: every Keeper or group at either end of a cable of a patch
 * that is switched on (`lane-patch-reach.ts`). Such a Keeper stands by for the event its cable listens
 * to, so it belongs to a flow even while it holds no Task, schedule or turn.
 */
export interface PatchWiring {
  readonly keepers: ReadonlySet<string>
  readonly groups: ReadonlySet<string>
}

/**
 * Whether the turns behind the Keepers are read and current.
 *   live   — a turns read is held and no refresh failed after it.
 *   unseen — there is no read (loading, failed, absent) or the last refresh failed, so the value may be out of
 *            date. Keeper rows then carry no turn, which means "not read", not "no turn runs".
 */
export type TurnView = 'live' | 'unseen'

/**
 * The turn view of a turns read. `stale` on the cache entry is not what it keys on: an event that invalidates a
 * read marks it stale before anyone refetches it, which is routine and the value is still the latest read.
 */
export function turnViewOf(turns: Observed<unknown>): TurnView {
  return turns.kind === 'value' && turns.refreshError === undefined ? 'live' : 'unseen'
}

type ActivityFields = Pick<LaneKeeperNode, 'roster' | 'running' | 'resting' | 'offline' | 'paused' | 'needsOperatorStart'>

/**
 * Whether a Keeper takes a turn now. It is read apart from `failing`: a Keeper whose last turns failed
 * can be in a new turn, and one that never failed can be stopped.
 *   turning    — a turn is in flight.
 *   idle       — up, and no turn runs now (input may be queued for it).
 *   resting    — its runtime path rests until a release time that the provider states or MASC bounds.
 *   down       — not taking turns: offline, paused, or waiting for an operator to start it. The detail pill says which.
 *   unobserved — its turns are not seen: no roster row (an external agent, or the roster is not read yet),
 *                or the turns are not read now (`TurnView` `unseen`).
 */
export type LaneActivity = 'turning' | 'idle' | 'resting' | 'down' | 'unobserved'

export function keeperActivity(k: ActivityFields, turns: TurnView): LaneActivity {
  if (k.roster === null) return 'unobserved'
  // Without a turns read a row has no turn, and `running` and `offline` (which reads the turn) say nothing. What the
  // listing says by itself still holds: a paused Keeper, or one that waits for an operator, takes no turn.
  if (turns === 'unseen') return k.paused || k.needsOperatorStart ? 'down' : 'unobserved'
  if (k.running) return 'turning'
  if (k.needsOperatorStart || k.offline || k.paused) return 'down'
  if (k.resting) return 'resting'
  return 'idle'
}

/**
 * Where a schedule row stands against the clock:
 *   live    — its time came and a delivery runs or waits to run now.
 *   waiting — set for a later time; nothing moves yet.
 *   ended   — settled (delivered, failed, cancelled or expired).
 *   unknown — the status is missing or one this dashboard does not know.
 */
export type ScheduleDrive = 'live' | 'waiting' | 'ended' | 'unknown'

export function scheduleDrive(row: Pick<ScheduleRow, 'status' | 'queueStatus'>): ScheduleDrive {
  if (row.queueStatus === 'matched_pending') return 'live'
  switch (row.status) {
    case 'due':
    case 'running':
      return 'live'
    case 'scheduled':
      return 'waiting'
    case 'succeeded':
    case 'failed':
    case 'cancelled':
    case 'expired':
      return 'ended'
    default:
      return 'unknown'
  }
}

/**
 * Whether a held Task is attached to the running turn. A Claimed or InProgress Task keeps that status while its
 * Keeper is stopped or busy with another Task, so the status alone does not say the work moves. The turn carries
 * the Keeper's current Task from the turn's start, so `this_turn` says which Task the turn holds, not that it
 * has touched it.
 *   this_turn — its Keeper's running turn holds this Task.
 *   not_now   — its Keeper takes no turn, or the running turn holds another Task.
 *   unknown   — the running turn holds no Task, or the Keeper's turns are not seen.
 * null for a Task that is not held (Todo, AwaitingVerification, Done, Cancelled).
 */
export interface FoldedRows<T> {
  /** Every row, the ones that run now first. */
  readonly ordered: readonly T[]
  readonly visible: readonly T[]
  /** How many rows the fold hides. */
  readonly hidden: number
}

/**
 * Folds a Keeper's schedule rows past `limit` unless `expanded`. A row that is due or delivering leads, so a folded
 * list never hides what moves now; the other rows keep their order.
 */
export function foldSchedules<T extends { readonly row: Pick<ScheduleRow, 'status' | 'queueStatus'> }>(
  items: readonly T[],
  expanded: boolean,
  limit: number,
): FoldedRows<T> {
  const ordered = [
    ...items.filter((item) => scheduleDrive(item.row) === 'live'),
    ...items.filter((item) => scheduleDrive(item.row) !== 'live'),
  ]
  const visible = expanded ? ordered : ordered.slice(0, limit)
  return { ordered, visible, hidden: ordered.length - visible.length }
}

export type TaskDrive = 'this_turn' | 'not_now' | 'unknown'

export function taskDrive(
  task: Pick<TaskItem, 'id' | 'status'>,
  k: ActivityFields & Pick<LaneKeeperNode, 'turnTaskId'>,
  turns: TurnView,
): TaskDrive | null {
  if (task.status !== 'Claimed' && task.status !== 'InProgress') return null
  switch (keeperActivity(k, turns)) {
    case 'turning':
      return k.turnTaskId === null ? 'unknown' : k.turnTaskId === task.id ? 'this_turn' : 'not_now'
    case 'unobserved':
      return 'unknown'
    case 'idle':
    case 'resting':
    case 'down':
      return 'not_now'
  }
}

export interface TaskDriveCounts {
  /** Distinct held Tasks that a running turn holds (`this_turn`). */
  readonly moving: number
  /** Distinct held Tasks whose turn is not seen or names no Task (`unknown`). */
  readonly unknown: number
}

/** What a flow's Keepers do with the Tasks they hold, counted once per Task. */
export function countTaskDrives(keepers: readonly LaneKeeperNode[], turns: TurnView): TaskDriveCounts {
  const moving = new Set<string>()
  const unknown = new Set<string>()
  for (const k of keepers) {
    for (const task of k.assignedTasks) {
      switch (taskDrive(task, k, turns)) {
        case 'this_turn':
          moving.add(task.id)
          break
        case 'unknown':
          unknown.add(task.id)
          break
        case 'not_now':
        case null:
          break
      }
    }
  }
  for (const id of moving) unknown.delete(id)
  return { moving: moving.size, unknown: unknown.size }
}

/** The Goal footer's line about the Tasks a flow's turns hold: its LED light and its words. */
export function taskDriveSummary(counts: TaskDriveCounts): { readonly light: 'pulse' | 'dim' | 'unseen'; readonly text: string } {
  const { moving, unknown } = counts
  if (moving > 0) {
    return { light: 'pulse', text: `지금 턴이 잡은 Task ${moving}건${unknown > 0 ? ` · 확인 안 됨 ${unknown}건` : ''}` }
  }
  if (unknown > 0) return { light: 'unseen', text: `확인 안 됨 ${unknown}건` }
  return { light: 'dim', text: '지금 턴이 잡은 Task 없음' }
}

/** The order a flow's ACT lamp takes from its Keepers: one turning Keeper makes the flow turn. */
const LANE_ACTIVITY_RANK: Readonly<Record<LaneActivity, number>> = {
  turning: 0,
  idle: 1,
  resting: 2,
  down: 3,
  unobserved: 4,
}

/** A flow's ACT lamp: the most active of its Keepers' activities. null when the flow has no Keeper. */
export function laneActivity(keepers: readonly ActivityFields[], turns: TurnView): LaneActivity | null {
  let best: LaneActivity | null = null
  for (const k of keepers) {
    const activity = keeperActivity(k, turns)
    if (best === null || LANE_ACTIVITY_RANK[activity] < LANE_ACTIVITY_RANK[best]) best = activity
  }
  return best
}

export type SpotlightStatusKind =
  | 'running'
  | 'failing'
  | 'needs_start'
  | 'awaiting_verification'
  | 'queued'
  | 'working'

export interface SpotlightActor {
  readonly key: string
  readonly name: string
  readonly actorKind: LaneActorKind
  readonly laneId: string
  readonly laneTitle: string
  readonly group: string | null
  readonly statusKind: SpotlightStatusKind
  readonly faultState: LaneKeeperFaultState
  readonly statusLabel: string
  readonly tone: 'info' | 'bad' | 'warn' | 'ok'
  readonly activity: LaneActivity
  readonly startedAtMs: number | null
  /** Runtime, reach, sandbox and group, joined. The Patchbay Keeper card shows it whole. */
  readonly whereText: string
  /** The runtime, reach and sandbox parts of `whereText` alone. Observability reads the same facts better, so the Lanes list folds them. */
  readonly runtimeText: string | null
  readonly whatText: string
  readonly taskSummaryText: string | null
  /** Why the Keeper runs or waits. It never carries a failure; that is `faultText`. */
  readonly whyText: string | null
  /** The Keeper's blocker, or `직전 실패: …` while a turn recovers. Observability reads failures better, so the Lanes list folds it. */
  readonly faultText: string | null
  readonly activeTaskCount: number
  readonly awaitingVerificationCount: number
  readonly queuedHoldingCount: number
}

/** Partition invariant: `buildWorkflowLanes` models each Keeper as a single
 *  `DisjointSet` node (`keeper:<name>`), so every participating Keeper appears
 *  in `keepers` of at most one `WorkflowLaneCard` and is disjoint from `idleKeepers`. */
export interface WorkflowLanesSnapshot {
  readonly lanes: readonly WorkflowLaneCard[]
  readonly spotlight: readonly SpotlightActor[]
  readonly unassignedGoals: readonly GoalItem[]
  readonly idleKeepers: readonly KeeperRosterItem[]
  readonly disconnectedSessions: readonly DisconnectedExternalSession[]
  readonly addonServices: readonly LaneAddonServiceItem[]
  readonly summary: {
    readonly laneCount: number
    readonly activeFlowCount: number
    readonly blockedCount: number
    readonly attentionFlowCount: number
    readonly runningKeeperCount: number
    readonly pendingSignalCount: number
    readonly attentionGoalCount: number
    readonly hiddenAddonCount: number
    readonly liveAddonCount: number
    readonly refusedAddonCount: number
    readonly disconnectedSessionTaskCount: number
  }
}

export interface BuildWorkflowLanesInput {
  readonly schedules: readonly ScheduleRow[]
  readonly rack: Rack | null
  readonly subscriptions: SubscriptionConfig | null
  readonly keepers: readonly KeeperRosterItem[]
  readonly rosterKnown?: boolean
  readonly goalsKnown?: boolean
  readonly activeAgentNames?: ReadonlySet<string> | null
  readonly goals: readonly GoalItem[]
  readonly tasks: readonly TaskItem[]
  /** Whether the turns behind `keepers` are current; `live` when omitted. */
  readonly turns?: TurnView
  /** What the enabled patches wire; null or omitted while the patch list is not read. */
  readonly patchWiring?: PatchWiring | null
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
const kGroup = (name: string) => `group:${name}`
const kTask = (id: string) => `task:${id}`
const kGoal = (id: string) => `goal:${id}`

const TASK_STATUS_ORDER: Readonly<Record<TaskItem['status'], number>> = {
  InProgress: 0,
  AwaitingVerification: 1,
  Claimed: 2,
  Todo: 3,
  Done: 4,
  Cancelled: 5,
}

const SPOTLIGHT_ORDER: Readonly<Record<SpotlightStatusKind, number>> = {
  running: 0,
  failing: 1,
  needs_start: 2,
  awaiting_verification: 3,
  queued: 4,
  working: 5,
}

// Closed allowlists mirroring OCaml wire encodings (`keeper_tool_surface_ops.ml:302-309`,
// `keeper_execution_receipt.ml:49-58`, `keeper_status_bridge_blocker.ml:27-36`).
// `Disp_unknown` ("unknown") and any unrecognized/future wire values fail closed to `active_fault`.
const RECOVERABLE_KEEPER_FAILURE_CAUSES = new Set([
  'turn',
  'provider',
  'operator_interrupt',
])

const RECOVERABLE_OPERATOR_DISPOSITIONS = new Set([
  'pass',
  'fail_open_next_runtime',
  'retry_later',
  'pass_next_model',
  'user_cancelled',
  'skipped',
])

const RECOVERABLE_RUNTIME_BLOCKER_CLASSES = new Set([
  'turn_failures',
  'provider_runtime_error',
  'operator_interrupt',
])

export function collapseSingleLine(raw: string | null | undefined, maxLen = 140): string | null {
  if (typeof raw !== 'string') return null
  const normalized = raw.replace(/\s+/g, ' ').trim()
  if (normalized === '') return null
  if (normalized.length <= maxLen) return normalized
  return `${normalized.slice(0, maxLen - 1)}…`
}

/** Strips a leading `provider.` namespace (without eating model version dots like `gpt-5.4`)
 *  and a trailing 8-hex suffix (`_a1b2c3d4`). */
export function shortRuntimeLabel(runtimeId: string | null | undefined): string | null {
  if (typeof runtimeId !== 'string') return null
  const trimmed = runtimeId.trim()
  if (trimmed === '' || trimmed === 'unassigned') return null
  const withoutProvider = trimmed.replace(/^[a-z][a-z0-9_-]*\.(?=[a-zA-Z])/, '')
  const withoutHash = withoutProvider.replace(/_[0-9a-f]{8}$/i, '')
  return withoutHash || trimmed
}

function extractKeeperWakeTarget(row: ScheduleRow): string | null {
  if (row.definition?.kind === 'keeper') {
    const k = row.definition.keeper.trim()
    return k === '' ? null : k
  }
  if (row.definition?.kind === 'lane') return null
  const fallback = row.keeperName?.trim() ?? ''
  return fallback === '' ? null : fallback
}

function isGoalOpen(goal: GoalItem): boolean {
  return goal.phase !== 'Completed' && goal.phase !== 'Dropped'
}

function isGoalNeedsAttention(goal: GoalItem): boolean {
  return goal.phase === 'Verifying' || goal.phase === 'Awaiting_confirmation' || goal.phase === 'Blocked'
}

/**
 * Whether a flow waits on a verdict or a confirmation: a Goal in `Verifying` or `Awaiting_confirmation`,
 * or a Task awaiting verification. A `Blocked` Goal needs attention too; the card names it among its
 * blockers, so it is not counted here.
 */
export function laneAwaitsReview(card: Pick<WorkflowLaneCard, 'goals' | 'tasks'>): boolean {
  return (
    card.goals.some((g) => g.phase === 'Verifying' || g.phase === 'Awaiting_confirmation')
    || card.tasks.some((t) => t.status === 'AwaitingVerification')
  )
}

function isScheduleActiveNow(row: ScheduleRow): boolean {
  return scheduleDrive(row) === 'live'
}

function isKeeperOffline(roster: KeeperRosterItem): boolean {
  if (roster.active_turn !== null) return false
  if (!roster.keepalive_running) return true
  const h = roster.health.toLowerCase()
  const p = roster.phase.toLowerCase()
  const s = roster.status.toLowerCase()
  return h === 'offline' || p === 'offline' || p === 'stopped' || s === 'offline'
}

function summarizeWaiting(roster: KeeperRosterItem | null): {
  readonly queuedHoldingCount: number
  readonly needsOperatorStart: boolean
  readonly waitingHeads: readonly KeeperWaitingHead[]
  readonly waitingUnavailable: { readonly reason: string | null } | null
} {
  const ws = roster?.waiting_summary
  if (!ws) {
    return { queuedHoldingCount: 0, needsOperatorStart: false, waitingHeads: [], waitingUnavailable: null }
  }
  if (isWaitingUnavailable(ws)) {
    return {
      queuedHoldingCount: 0,
      needsOperatorStart: false,
      waitingHeads: [],
      waitingUnavailable: { reason: ws.reason },
    }
  }
  const queuedHoldingCount = ws.state_holding_count ?? (ws.state === 'idle' ? 0 : ws.count)
  const needsOperatorStart = ws.heads.some((head) => head.next_action === 'operator_start_keeper')
  const urgent: KeeperWaitingHead[] = []
  const deferred: KeeperWaitingHead[] = []
  for (const head of ws.heads) {
    if (head.next_action === 'wait_until_due') deferred.push(head)
    else urgent.push(head)
  }
  const waitingHeads =
    queuedHoldingCount === 0 && !needsOperatorStart
      ? urgent.slice(0, 3)
      : [...urgent, ...deferred].slice(0, 3)
  return {
    queuedHoldingCount,
    needsOperatorStart,
    waitingHeads,
    waitingUnavailable: null,
  }
}

function extractActiveReach(roster: KeeperRosterItem): string | null {
  const preview = roster.active_turn?.preview
  if (!preview) return null
  const lead = listedOpenWork(preview)
  if (lead === null) return null
  return openActivityReachLabel(lead.lead)
}

function extractBlockerText(roster: KeeperRosterItem): string | null {
  return (
    collapseSingleLine(roster.runtime_blocker_summary, 140)
    ?? collapseSingleLine(roster.directory_issue, 140)
    ?? collapseSingleLine(roster.active_turn?.preview?.last_failure, 140)
    ?? collapseSingleLine(roster.last_failure?.cause, 140)
  )
}

function extractActiveToolNames(roster: KeeperRosterItem | null): readonly string[] {
  const preview = roster?.active_turn?.preview
  if (!preview || preview.preparation !== null || preview.activity === 'failed' || preview.activity === 'preparing') {
    return []
  }
  const names = new Set<string>()
  for (const act of preview.open_activities ?? []) {
    if (act.kind === 'tool') {
      const trimmed = act.name.trim()
      if (trimmed !== '') names.add(trimmed)
    }
  }
  return [...names].sort((a, b) => a.localeCompare(b))
}

function isReadyAddonModule(mod: RackModule): boolean {
  return mod.live && mod.lamp === 'on'
}

/** Mirrors `Lane_addon_runtime.serves_public_tools` + `can_read`: browser host services
 *  never export tool names to Keepers; only ready `shared` or same-Keeper `keeper` workers do. */
function moduleToolsReachKeeper(mod: RackModule, keeperName: string): boolean {
  if (!isReadyAddonModule(mod) || mod.wiring === null || !mod.wiring.ok) return false
  if (mod.wiring.value.browserService) return false
  const vis = mod.wiring.value.visibility
  if (vis === null) return false
  return vis.kind === 'shared' || (vis.kind === 'keeper' && vis.keeper === keeperName)
}

function isKeeperPrivateModule(mod: RackModule): boolean {
  return mod.wiring !== null && mod.wiring.ok && mod.wiring.value.visibility?.kind === 'keeper'
}

function summarizeKeeperTurn(
  roster: KeeperRosterItem | null,
  actorKind: LaneActorKind,
  externalConnection: ExternalAgentConnection | null,
): {
  readonly running: boolean
  readonly activeTurnDoing: TurnDoing | null
  readonly faultState: LaneKeeperFaultState
  readonly failing: boolean
  readonly resting: boolean
  readonly offline: boolean
  readonly paused: boolean
  readonly runtimeLabel: string | null
  readonly sandboxLabel: string | null
  readonly activeReachLabel: string | null
  readonly whereSummary: readonly string[]
  readonly activeTurnStartedAtMs: number | null
  readonly turnStartReasons: readonly string[]
  readonly turnTaskId: string | null
  readonly turnTextTail: string | null
  readonly blockerText: string | null
} {
  if (roster === null) {
    return {
      running: false,
      activeTurnDoing: null,
      faultState: 'none',
      failing: false,
      resting: false,
      offline: false,
      paused: false,
      runtimeLabel: null,
      sandboxLabel: null,
      activeReachLabel: null,
      whereSummary:
        actorKind === 'external_agent'
          ? [externalConnection === 'disconnected' ? '외부 세션 또는 옛 Keeper' : '외부 세션']
          : [],
      activeTurnStartedAtMs: null,
      turnStartReasons: [],
      turnTaskId: null,
      turnTextTail: null,
      blockerText: null,
    }
  }
  const active = roster.active_turn
  const running = active !== null
  const preview = active?.preview ?? null
  const activeTurnDoing = active === null
    ? null
    : preview != null
      ? turnDoing(preview)
      : { phrase: TURN_RUNNING_PHRASE, sinceUnix: null, tone: 'info' as const }
  const hasPreviewPriorFailure =
    running && preview !== null && typeof preview.last_failure === 'string' && preview.last_failure.trim() !== ''
  const hasHealthFault = isKeeperHealthFailing(roster) || roster.failing_since != null || hasPreviewPriorFailure
  const hasCurrentTurnFault = running && (activeTurnDoing?.tone === 'bad' || preview?.activity === 'failed')
  const hasHardStructuralBlocker =
    Boolean(roster.directory_issue)
    || roster.status.trim().toLowerCase() === 'error'
    || (roster.last_failure !== null && !RECOVERABLE_KEEPER_FAILURE_CAUSES.has(roster.last_failure.cause))
    || (roster.operator_disposition != null && !RECOVERABLE_OPERATOR_DISPOSITIONS.has(roster.operator_disposition))
    || roster.operator_disposition_reason === 'runtime_exhausted'
    || (roster.runtime_blocker_class != null && !RECOVERABLE_RUNTIME_BLOCKER_CLASSES.has(roster.runtime_blocker_class))
  const faultState: LaneKeeperFaultState =
    !hasHealthFault && !hasCurrentTurnFault
      ? 'none'
      : running && preview !== null && !hasCurrentTurnFault && !hasHardStructuralBlocker
        ? 'recovering_turn'
        : 'active_fault'
  const failing = faultState === 'active_fault'
  const resting = isKeeperPathResting(roster) && !running
  const offline = isKeeperOffline(roster)
  const paused = roster.paused
  const runtimeLabel = shortRuntimeLabel(roster.runtime_id)
  const sandboxLabel = collapseSingleLine(roster.sandbox_profile, 48)
  const activeReachLabel = running ? extractActiveReach(roster) : null

  const rawWhere: string[] = []
  if (runtimeLabel !== null) rawWhere.push(runtimeLabel)
  if (activeReachLabel !== null) rawWhere.push(activeReachLabel)
  if (sandboxLabel !== null) rawWhere.push(`sandbox:${sandboxLabel}`)
  const whereSummary = [...new Set(rawWhere)]

  const activeTurnStartedAtMs =
    active !== null && Number.isFinite(active.started_at_unix) && active.started_at_unix > 0
      ? active.started_at_unix * 1000
      : null
  const rawReasons = active?.preview?.work_context?.start_reasons ?? []
  const turnStartReasons = [...new Set(rawReasons.map(startReasonLabel))]
  const turnTaskId = active?.preview?.work_context?.task_id ?? null
  const turnTextTail = running ? collapseSingleLine(active.preview?.text_tail, 140) : null
  const blockerText = faultState !== 'none' ? extractBlockerText(roster) : null

  return {
    running,
    activeTurnDoing,
    faultState,
    failing,
    resting,
    offline,
    paused,
    runtimeLabel,
    sandboxLabel,
    activeReachLabel,
    whereSummary,
    activeTurnStartedAtMs,
    turnStartReasons,
    turnTaskId,
    turnTextTail,
    blockerText,
  }
}

function compareOpenTasks(a: TaskItem, b: TaskItem): number {
  return (
    TASK_STATUS_ORDER[a.status] - TASK_STATUS_ORDER[b.status]
    || a.priority - b.priority
    || a.id.localeCompare(b.id)
  )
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

/**
 * A flow's Tasks in one phrase. A finished Task joins a flow only through an open Goal, so a ratio of
 * finished Tasks means something only on a flow that holds a Goal; any other flow says how many are open.
 */
export function laneTaskSummary(card: Pick<WorkflowLaneCard, 'goals' | 'taskCounts'>): string {
  const { total, done } = card.taskCounts
  if (total === 0) return '없음'
  return card.goals.length > 0 ? `${done}/${total} 완료` : `열린 ${total - done}`
}

function deriveLaneTitle(
  goals: readonly GoalItem[],
  runIds: readonly string[],
  groups: readonly string[],
  schedules: readonly ScheduleRow[],
  keepers: readonly LaneKeeperNode[],
  modules: readonly RackModule[],
): { readonly title: string; readonly titleSource: LaneTitleSource } {
  const firstGoal = goals[0]
  if (firstGoal) {
    return {
      title: goals.length > 1 ? `${firstGoal.title} 외 ${goals.length - 1}개 목표` : firstGoal.title,
      titleSource: 'goal',
    }
  }
  const firstRun = runIds[0]
  if (firstRun) {
    return {
      title: runIds.length > 1 ? `묶음 ${firstRun} 외 ${runIds.length - 1}` : `묶음 · ${firstRun}`,
      titleSource: 'run',
    }
  }
  if (groups.length === 1 && keepers.length > 1) {
    return { title: `${groups[0]} 그룹 흐름`, titleSource: 'group_fallback' }
  }
  const titledSchedule = schedules.find(
    (s) => s.definition?.kind === 'keeper' && s.definition.title !== null && s.definition.title.trim() !== '',
  )
  if (titledSchedule?.definition?.kind === 'keeper' && titledSchedule.definition.title) {
    return { title: titledSchedule.definition.title, titleSource: 'schedule_title' }
  }
  if (keepers.length > 0) {
    const first = keepers[0]!.name
    return {
      title: keepers.length > 1 ? `${first} 외 ${keepers.length - 1}명 흐름` : `${first} 작업 흐름`,
      titleSource: 'keeper',
    }
  }
  if (modules.length > 0) {
    return { title: modules[0]!.title, titleSource: 'module' }
  }
  if (schedules[0]) {
    return { title: schedules[0].scheduleId, titleSource: 'schedule_id' }
  }
  return { title: '작업 흐름', titleSource: 'default' }
}

function compareBoolDesc(a: boolean, b: boolean): number {
  return a === b ? 0 : a ? -1 : 1
}

export type NonUrgentKeeperActivityKind =
  | 'awaiting_verification'
  | 'queued'
  | 'working'
  | 'waiting_error'
  | 'resting'

function hasLiveActiveWork(k: LaneKeeperNode): boolean {
  return k.activeTaskCount > 0 && k.externalConnection !== 'disconnected'
}

/** Single-priority classification for non-urgent Keeper rows, aligned with `SPOTLIGHT_ORDER`
 *  (`awaiting_verification > queued > working`) plus degraded observation (`waiting_error > resting`). */
export function classifyNonUrgentKeeperActivity(k: LaneKeeperNode): NonUrgentKeeperActivityKind | null {
  if (k.awaitingVerificationCount > 0) return 'awaiting_verification'
  if (k.queuedHoldingCount > 0) return 'queued'
  if (hasLiveActiveWork(k)) return 'working'
  if (k.waitingUnavailable !== null) return 'waiting_error'
  if (k.resting) return 'resting'
  return null
}

function compareKeepersInLane(a: LaneKeeperNode, b: LaneKeeperNode): number {
  return (
    compareBoolDesc(a.running, b.running)
    || compareBoolDesc(a.failing, b.failing)
    || compareBoolDesc(a.faultState === 'recovering_turn', b.faultState === 'recovering_turn')
    || compareBoolDesc(a.needsOperatorStart, b.needsOperatorStart)
    || compareBoolDesc(a.awaitingVerificationCount > 0, b.awaitingVerificationCount > 0)
    || compareBoolDesc(a.queuedHoldingCount > 0, b.queuedHoldingCount > 0)
    || compareBoolDesc(hasLiveActiveWork(a), hasLiveActiveWork(b))
    || compareBoolDesc(a.waitingUnavailable !== null, b.waitingUnavailable !== null)
    || compareBoolDesc(a.resting, b.resting)
    || compareBoolDesc(a.outboundDirectives.length > 0, b.outboundDirectives.length > 0)
    || compareBoolDesc(a.externalConnection !== 'disconnected', b.externalConnection !== 'disconnected')
    || a.name.localeCompare(b.name)
  )
}

/** Every blocker of a flow, in the order the card lists them: Keepers, then Goals, then Tasks by id. */
function laneBlockers(
  keepers: readonly LaneKeeperNode[],
  goals: readonly GoalItem[],
  tasks: readonly TaskItem[],
): readonly LaneBlocker[] {
  return [
    ...keepers.filter((k) => k.failing).map((k) => ({ kind: 'keeper_fault' as const, keeper: k.name })),
    ...keepers.filter((k) => k.needsOperatorStart).map((k) => ({ kind: 'keeper_needs_start' as const, keeper: k.name })),
    ...goals.filter((g) => g.phase === 'Blocked').map((g) => ({ kind: 'goal_blocked' as const, goalId: g.id, title: g.title })),
    ...tasks
      .filter((t) => t.status !== 'Done' && t.unansweredRejection !== null)
      .map((t) => ({ kind: 'rejection_unanswered' as const, taskId: t.id }))
      .sort((a, b) => a.taskId.localeCompare(b.taskId, undefined, { numeric: true })),
  ]
}

function deriveFlowPulse(
  stageActivity: LaneStageActivity,
  hasBlocker: boolean,
  keepers: readonly LaneKeeperNode[],
  goals: readonly GoalItem[],
  tasks: readonly TaskItem[],
  schedules: readonly ScheduleRow[],
  modules: readonly RackModule[],
  cableWired: boolean,
): LaneFlowPulse {
  if (stageActivity.keeperActive) return 'running'
  if (hasBlocker) return 'blocked'
  if (
    stageActivity.goalAttention
    || stageActivity.addonActive
    || stageActivity.triggerActive
    || keepers.some((k) => k.queuedHoldingCount > 0 || hasLiveActiveWork(k) || k.resting)
  ) {
    return 'attention'
  }
  if (
    schedules.length > 0
    || cableWired
    || modules.some((m) => m.live)
    || goals.some(isGoalOpen)
    || tasks.some((t) => t.status === 'Todo')
    || keepers.some((k) => k.outboundDirectives.length > 0)
  ) {
    return 'standby'
  }
  return 'dormant'
}

export function matchesLaneLens(card: WorkflowLaneCard, lens: LaneFilterLens): boolean {
  switch (lens) {
    case 'all':
      return true
    case 'active':
      return card.flowPulse === 'running' || card.flowPulse === 'blocked' || card.flowPulse === 'attention'
    case 'blocked':
      return (
        card.blockers.length > 0
        || card.stageActivity.goalAttention
        || card.keepers.some((k) => k.queuedHoldingCount > 0 || k.resting || k.waitingUnavailable !== null)
      )
  }
}

export function matchesLaneQuery(card: WorkflowLaneCard, rawQuery: string): boolean {
  const q = rawQuery.trim().toLowerCase()
  if (q === '') return true
  if (card.title.toLowerCase().includes(q)) return true
  if (card.runIds.some((r) => r.toLowerCase().includes(q))) return true
  if (card.groups.some((g) => g.toLowerCase().includes(q))) return true
  if (
    card.keepers.some(
      (k) =>
        k.name.toLowerCase().includes(q)
        || (k.runtimeLabel?.toLowerCase().includes(q) ?? false)
        || (k.activeTurnDoing?.phrase.toLowerCase().includes(q) ?? false)
        || (k.blockerText?.toLowerCase().includes(q) ?? false)
        || k.inboundSchedules.some((inb) => inb.directedByKeeper?.toLowerCase().includes(q) ?? false)
        || k.outboundDirectives.some(
          (d) =>
            d.toKeeper.toLowerCase().includes(q)
            || d.row.scheduleId.toLowerCase().includes(q)
            || (d.row.summary?.toLowerCase().includes(q) ?? false)
            || (d.row.definition?.kind === 'keeper' && (d.row.definition.title?.toLowerCase().includes(q) ?? false)),
        ),
    )
  ) {
    return true
  }
  if (card.tasks.some((t) => t.id.toLowerCase().includes(q) || t.title.toLowerCase().includes(q))) return true
  if (card.goals.some((g) => g.id.toLowerCase().includes(q) || g.title.toLowerCase().includes(q))) return true
  if (
    card.schedules.some(
      (s) =>
        s.scheduleId.toLowerCase().includes(q)
        || (s.summary?.toLowerCase().includes(q) ?? false)
        || (s.definition?.kind === 'keeper' && (s.definition.title?.toLowerCase().includes(q) ?? false))
        || (s.definition?.kind === 'lane' && s.definition.installation.toLowerCase().includes(q)),
    )
  ) {
    return true
  }
  if (
    card.modules.some(
      (m) =>
        m.id.toLowerCase().includes(q)
        || m.title.toLowerCase().includes(q)
        || (m.runId?.toLowerCase().includes(q) ?? false)
        || (m.installationId?.toLowerCase().includes(q) ?? false)
        || m.reasons.some((r) => r.toLowerCase().includes(q))
        || (m.wiring !== null && m.wiring.ok && m.wiring.value.exportedTools.some((t) => t.toLowerCase().includes(q))),
    )
  ) {
    return true
  }
  return false
}

function compareLanes(a: WorkflowLaneCard, b: WorkflowLaneCard): number {
  return (
    compareBoolDesc(a.stageActivity.keeperActive, b.stageActivity.keeperActive)
    || compareBoolDesc(a.blockers.length > 0, b.blockers.length > 0)
    || compareBoolDesc(a.stageActivity.goalAttention, b.stageActivity.goalAttention)
    || compareBoolDesc(a.stageActivity.triggerActive, b.stageActivity.triggerActive)
    || compareBoolDesc(a.stageActivity.addonActive, b.stageActivity.addonActive)
    || compareBoolDesc(a.goals.some(isGoalOpen), b.goals.some(isGoalOpen))
    || compareBoolDesc(a.flowPulse === 'attention', b.flowPulse === 'attention')
    || a.title.localeCompare(b.title)
    || a.id.localeCompare(b.id)
  )
}

/**
 * The Keeper's blocker, or `직전 실패: …` while a turn recovers. Observability reads failures better than the
 * Lanes list does, so the list folds this text behind a detail button.
 */
export function keeperFaultText(k: {
  readonly blockerText: string | null
  readonly faultState: LaneKeeperFaultState
}): string | null {
  if (k.blockerText === null) return null
  return k.faultState === 'recovering_turn' ? `직전 실패: ${k.blockerText}` : k.blockerText
}

/**
 * The Keeper's runtime, reach and sandbox on one line, or null when none is known. Folded like `keeperFaultText`.
 * An external session has no runtime: its `whereSummary` names the kind of actor, which the list keeps in view.
 */
export function keeperRuntimeText(k: {
  readonly actorKind: LaneActorKind
  readonly whereSummary: readonly string[]
}): string | null {
  if (k.actorKind !== 'keeper') return null
  return k.whereSummary.length > 0 ? k.whereSummary.join(' · ') : null
}

function buildSpotlightActor(
  card: WorkflowLaneCard,
  k: LaneKeeperNode,
  taskById: ReadonlyMap<string, TaskItem>,
  turns: TurnView,
): SpotlightActor | null {
  let statusKind: SpotlightStatusKind | null = null
  let statusLabel = ''
  let tone: SpotlightActor['tone'] = 'info'

  if (k.running) {
    statusKind = 'running'
    statusLabel = k.failing
      ? '실행 중 · 오류'
      : k.faultState === 'recovering_turn'
        ? '실행 중 · 재시도'
        : '실행 중'
    tone = k.failing ? 'bad' : 'info'
  } else if (k.failing) {
    statusKind = 'failing'
    statusLabel = '차단'
    tone = 'bad'
  } else if (k.needsOperatorStart) {
    statusKind = 'needs_start'
    statusLabel = '기동 필요'
    tone = 'warn'
  } else {
    switch (classifyNonUrgentKeeperActivity(k)) {
      case 'awaiting_verification':
        statusKind = 'awaiting_verification'
        statusLabel = '검증 대기'
        tone = 'warn'
        break
      case 'queued':
        statusKind = 'queued'
        statusLabel = `대기 ${k.queuedHoldingCount}건`
        tone = 'warn'
        break
      case 'working': {
        statusKind = 'working'
        // A paused or offline Keeper keeps its Tasks InProgress, but nothing works them.
        const stopped = keeperActivity(k, turns) === 'down'
        statusLabel =
          k.actorKind === 'external_agent'
            ? '외부 에이전트'
            : k.actorKind === 'unlisted_keeper'
              ? '미등록 Keeper'
              : stopped
                ? '멈춘 채 Task 보유'
                : '작업 진행'
        tone =
          k.actorKind === 'external_agent'
            ? 'info'
            : k.actorKind === 'unlisted_keeper' || stopped
              ? 'warn'
              : 'ok'
        break
      }
      case 'waiting_error':
      case 'resting':
      case null:
        break
    }
  }

  if (statusKind === null) return null

  const firstAwaiting = k.assignedTasks.find((t) => t.status === 'AwaitingVerification') ?? null
  const firstAssigned = k.assignedTasks[0] ?? null
  const focusTask = k.turnTaskId ? (taskById.get(k.turnTaskId) ?? null) : null

  let whatText: string
  switch (statusKind) {
    case 'running':
      whatText = k.activeTurnDoing?.phrase ?? TURN_RUNNING_PHRASE
      break
    case 'failing':
      whatText = '상태 점검 필요'
      break
    case 'needs_start':
      whatText = k.waitingHeads[0]?.what ?? `오프라인 · 대기 ${k.queuedHoldingCount}건 누적`
      break
    case 'awaiting_verification':
      whatText = firstAwaiting
        ? `${firstAwaiting.id} · ${firstAwaiting.title}`
        : `검증 대기 ${k.awaitingVerificationCount}건`
      break
    case 'queued':
      whatText = k.waitingHeads[0]?.what ?? `대기열 ${k.queuedHoldingCount}건`
      break
    case 'working':
      whatText = firstAssigned
        ? `${firstAssigned.id} · ${firstAssigned.title}`
        : `진행 Task ${k.activeTaskCount}건`
      break
  }

  let taskSummaryText: string | null = null
  if (focusTask !== null) {
    taskSummaryText = `${focusTask.id} · ${focusTask.title}`
  } else if (k.turnTaskId !== null) {
    taskSummaryText = k.turnTaskId
  } else if (firstAssigned !== null && statusKind !== 'working' && statusKind !== 'awaiting_verification') {
    const rest = k.assignedTasks.length > 1 ? ` 외 ${k.assignedTasks.length - 1}건` : ''
    taskSummaryText = `${firstAssigned.id} · ${firstAssigned.title}${rest}`
  } else if (k.assignedTasks.length > 1) {
    taskSummaryText = `총 담당 ${k.assignedTasks.length}건`
  }

  let whyText: string | null = null
  if (k.turnStartReasons.length > 0) {
    whyText = k.turnStartReasons.join(' · ')
  } else if (k.running && k.turnTextTail !== null) {
    whyText = k.turnTextTail
  } else if ((k.queuedHoldingCount > 0 || k.needsOperatorStart) && k.waitingHeads[0] && statusKind !== 'queued' && statusKind !== 'needs_start') {
    whyText = `대기: ${k.waitingHeads[0].what}`
  } else if (k.running && k.queuedHoldingCount > 0) {
    whyText = `대기열 ${k.queuedHoldingCount}건`
  } else if (k.inboundSchedules[0]?.directedByKeeper) {
    whyText = `지령: ${k.inboundSchedules[0].directedByKeeper} →`
  }
  // The failure is read apart from the reason: the list folds it, and the Patchbay Keeper card joins it back.
  const faultText = keeperFaultText(k)
  const runtimeText = keeperRuntimeText(k)
  const whereParts = [...k.whereSummary]
  if (k.group !== null) whereParts.push(k.group)
  const whereText = whereParts.length > 0 ? whereParts.join(' · ') : '로컬'

  return {
    key: `${card.id}::${k.name}`,
    name: k.name,
    actorKind: k.actorKind,
    laneId: card.id,
    laneTitle: card.title,
    group: k.group,
    statusKind,
    faultState: k.faultState,
    statusLabel,
    tone,
    activity: keeperActivity(k, turns),
    startedAtMs: k.activeTurnStartedAtMs,
    whereText,
    runtimeText,
    whatText,
    taskSummaryText,
    whyText,
    faultText,
    activeTaskCount: k.activeTaskCount,
    awaitingVerificationCount: k.awaitingVerificationCount,
    queuedHoldingCount: k.queuedHoldingCount,
  }
}

export function buildWorkflowLanes(input: BuildWorkflowLanesInput): WorkflowLanesSnapshot {
  const rosterKnown = input.rosterKnown ?? true
  const goalsKnown = input.goalsKnown ?? true
  const turns = input.turns ?? 'live'
  const ds = new DisjointSet()
  const activeSchedules = input.schedules.filter((row) => isActiveScheduleStatus(row.status))
  const allModules = input.rack ? modulesOf(input.rack) : []
  // Require rack visibility metadata before interpreting operator-read subscription states
  // so operator-only modules are never falsely flagged as unread for a Keeper.
  // Each Add-on subscription beside the module it reads; a Patchbay patch is a different record.
  const subscriptionLinks = input.rack && input.subscriptions
    ? linkSubscriptions(input.rack, input.subscriptions)
    : []
  const liveTasks = input.tasks.filter((task) => task.status !== 'Cancelled')

  const activeLaneCables = (input.rack?.cables ?? []).filter(
    (cable): cable is Extract<Rack['cables'][number], { readonly kind: 'lane_output' }> & {
      readonly state: 'connected' | 'producer_stopped'
    } =>
      cable.kind === 'lane_output'
      && (cable.state === 'connected' || cable.state === 'producer_stopped'),
  )

  // Exclude undeclared detached/non-live Add-on corpses via upstream-only reachability:
  // seed from declared/live-attached/open-ask modules, active subscriptions, and lane_act
  // schedules lacking a seeded installation, then propagate only to upstream producers so
  // detached consumers cannot self-resurrect via their own lane_output bindings.
  const keptModuleIds = new Set<string>()
  for (const mod of allModules) {
    const isLiveAttached = mod.live && mod.instance?.phase.kind !== 'detached'
    if (mod.declared || isLiveAttached || mod.openAsks > 0) {
      keptModuleIds.add(mod.id)
    }
  }
  for (const link of subscriptionLinks) {
    if (link.moduleId !== null) keptModuleIds.add(link.moduleId)
  }
  for (const row of activeSchedules) {
    if (row.definition?.kind !== 'lane') continue
    const inst = row.definition.installation
    const hasSeeded = allModules.some((m) => m.installationId === inst && keptModuleIds.has(m.id))
    if (!hasSeeded) {
      for (const mod of allModules) {
        if (mod.installationId === inst) keptModuleIds.add(mod.id)
      }
    }
  }
  let changed = true
  while (changed) {
    changed = false
    for (const cable of activeLaneCables) {
      if (keptModuleIds.has(cable.toModuleId) && cable.fromModuleId !== null && !keptModuleIds.has(cable.fromModuleId)) {
        keptModuleIds.add(cable.fromModuleId)
        changed = true
      }
    }
  }

  const modules = allModules.filter((mod) => keptModuleIds.has(mod.id))
  const hiddenAddonCount = allModules.length - modules.length

  const rosterByName = new Map(input.keepers.map((k) => [k.name, k]))
  const scheduleByKey = new Map(activeSchedules.map((s) => [scheduleKey(s), s]))
  const moduleById = new Map(modules.map((m) => [m.id, m]))
  const keptLaneCables = activeLaneCables.filter(
    (cable) =>
      moduleById.has(cable.toModuleId)
      && (cable.fromModuleId === null || moduleById.has(cable.fromModuleId)),
  )
  const taskById = new Map(liveTasks.map((t) => [t.id, t]))
  const goalById = new Map(input.goals.map((g) => [g.id, g]))

  const waitingByKeeper = new Map<string, ReturnType<typeof summarizeWaiting>>()
  for (const keeper of rosterByName.values()) {
    waitingByKeeper.set(keeper.name, summarizeWaiting(keeper))
  }

  const participatingKeepers = new Set<string>()
  const keeperTargetNames = new Set<string>()
  const linkedGoalIds = new Set<string>()
  const inboundByKeeper = new Map<string, LaneInboundSchedule[]>()
  const outboundByKeeper = new Map<string, LaneOutboundDirective[]>()
  const distinctTargetsByRequester = new Map<string, Set<string>>()
  const distinctRequestersByTarget = new Map<string, Set<string>>()
  const crossKeeperPairKeys = new Set<string>()
  const crossKeeperDirectives: Array<{ readonly requester: string; readonly wakeTarget: string }> = []

  // Count modules per runId so solo Keeper-private modules do not override card titles
  // with `묶음 · <run>` or block Step 4.5 / Step 5 grouping across distinct private runs.
  const moduleCountByRun = new Map<string, number>()
  for (const mod of modules) {
    if (mod.runId !== null) {
      moduleCountByRun.set(mod.runId, (moduleCountByRun.get(mod.runId) ?? 0) + 1)
    }
  }
  const isSharedRunModule = (mod: RackModule): boolean =>
    mod.runId !== null && (!isKeeperPrivateModule(mod) || (moduleCountByRun.get(mod.runId) ?? 0) > 1)

  // 1. Add-on modules, Keeper-private ownership links, & live/stopped intra-run lane_output cables.
  for (const mod of modules) {
    const mKey = kModule(mod.id)
    ds.add(mKey)
    if (isSharedRunModule(mod) && mod.runId !== null) ds.union(mKey, kRun(mod.runId))
    if (mod.installationId !== null) ds.union(mKey, kInstall(mod.installationId))
    const vis = mod.wiring !== null && mod.wiring.ok ? mod.wiring.value.visibility : null
    if (vis !== null && vis.kind === 'keeper') {
      const owner = vis.keeper.trim()
      if (owner !== '') {
        keeperTargetNames.add(owner)
        if (rosterByName.has(owner) || !rosterKnown) {
          participatingKeepers.add(owner)
          ds.add(kKeeper(owner))
          ds.union(mKey, kKeeper(owner))
        }
      }
    }
  }
  for (const cable of keptLaneCables) {
    const toKey = kModule(cable.toModuleId)
    ds.add(toKey)
    if (cable.fromModuleId !== null) ds.union(toKey, kModule(cable.fromModuleId))
    else ds.union(toKey, kInstall(cable.installationId))
  }

  // 2. Keeper subscriptions (Addon output -> Keeper).
  for (const link of subscriptionLinks) {
    const sub = link.subscription
    const keeperKey = kKeeper(sub.keeperName)
    participatingKeepers.add(sub.keeperName)
    keeperTargetNames.add(sub.keeperName)
    ds.add(keeperKey)
    if (link.moduleId !== null) {
      ds.union(keeperKey, kModule(link.moduleId))
    } else {
      // Stray subscription targeting a run where this installation does not live:
      // group by its declared run only, avoiding cross-run merging via kInstall.
      ds.union(keeperKey, kRun(sub.runId))
    }
  }

  // 3. Active Schedules (keeper_wake -> Keeper, cross-Keeper directives, lane_act -> Add-on installation).
  for (const [rowKey, row] of scheduleByKey) {
    const sKey = kSchedule(rowKey)
    ds.add(sKey)
    const wakeTarget = extractKeeperWakeTarget(row)
    if (wakeTarget !== null) {
      participatingKeepers.add(wakeTarget)
      keeperTargetNames.add(wakeTarget)
      ds.union(sKey, kKeeper(wakeTarget))
      const requester = row.requestedBy?.trim() ?? ''
      const isCrossKeeper =
        row.requestedByKind === 'automated_actor'
        && requester !== ''
        && requester !== wakeTarget
        && rosterByName.has(requester)
        && rosterByName.has(wakeTarget)
      const directedByKeeper = isCrossKeeper ? requester : null
      const inbound = inboundByKeeper.get(wakeTarget) ?? []
      inbound.push({ row, directedByKeeper })
      inboundByKeeper.set(wakeTarget, inbound)
      if (isCrossKeeper) {
        participatingKeepers.add(requester)
        keeperTargetNames.add(requester)
        ds.add(kKeeper(requester))
        const outbound = outboundByKeeper.get(requester) ?? []
        outbound.push({ toKeeper: wakeTarget, row })
        outboundByKeeper.set(requester, outbound)
        const targets = distinctTargetsByRequester.get(requester) ?? new Set<string>()
        targets.add(wakeTarget)
        distinctTargetsByRequester.set(requester, targets)
        const requesters = distinctRequestersByTarget.get(wakeTarget) ?? new Set<string>()
        requesters.add(requester)
        distinctRequestersByTarget.set(wakeTarget, requesters)
        const pairKey = `${requester}\0${wakeTarget}`
        if (!crossKeeperPairKeys.has(pairKey)) {
          crossKeeperPairKeys.add(pairKey)
          crossKeeperDirectives.push({ requester, wakeTarget })
        }
      }
    } else if (row.definition?.kind === 'lane') {
      ds.union(sKey, kInstall(row.definition.installation))
    }
  }

  // 4. Open Tasks -> assigned Keeper (or external agent) and/or open Goal.
  // Exclude historical Done tasks and closed goals from bridging Keepers across lanes.
  // When live connected agent names are observed via GraphQL `Query.mcpClients`, separate
  // disconnected external sessions atomically (never splitting one session across the
  // main board and the dock) when none of their open tasks belong to an open/unknown Goal,
  // await verification, or carry an unanswered rejection.
  const activeAgentNames = input.activeAgentNames ?? null
  const isDisconnectedExternalAssignee = (name: string): boolean =>
    rosterKnown
    && !rosterByName.has(name)
    && !keeperTargetNames.has(name)
    && activeAgentNames !== null
    && !activeAgentNames.has(name)

  const assigneesRequiringBoard = new Set<string>()
  for (const task of taskById.values()) {
    if (task.status === 'Done') continue
    const assignee = task.assignee?.trim() ?? ''
    if (assignee === '') continue
    const goal = task.goalId !== null ? goalById.get(task.goalId) ?? null : null
    const mayHaveOpenGoal = task.goalId !== null && (!goalsKnown || (goal !== null && isGoalOpen(goal)))
    const needsImmediateReview = task.status === 'AwaitingVerification' || task.unansweredRejection !== null
    if (mayHaveOpenGoal || needsImmediateReview) {
      assigneesRequiringBoard.add(assignee)
    }
  }

  const disconnectedTasksBySession = new Map<string, TaskItem[]>()

  for (const task of taskById.values()) {
    if (task.status === 'Done') continue
    const assignee = task.assignee?.trim() ?? ''
    if (assignee === '') continue
    const goal = task.goalId !== null ? goalById.get(task.goalId) ?? null : null
    const hasOpenGoal = goal !== null && isGoalOpen(goal)
    if (isDisconnectedExternalAssignee(assignee) && !assigneesRequiringBoard.has(assignee)) {
      const list = disconnectedTasksBySession.get(assignee) ?? []
      list.push(task)
      disconnectedTasksBySession.set(assignee, list)
      continue
    }
    const tKey = kTask(task.id)
    participatingKeepers.add(assignee)
    ds.union(tKey, kKeeper(assignee))
    if (hasOpenGoal && goal !== null) {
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

  // Keepers running an active turn, holding queued waiting items, or needing attention
  // still appear as live lanes instead of disappearing into idleKeepers.
  for (const keeper of rosterByName.values()) {
    const waiting = waitingByKeeper.get(keeper.name)
    const hasQueue = (waiting?.queuedHoldingCount ?? 0) > 0 || (waiting?.needsOperatorStart ?? false)
    const needsAttention = needsRosterAttention(keeper) || keeper.failing_since != null
    if ((keeper.active_turn !== null || hasQueue || needsAttention) && !participatingKeepers.has(keeper.name)) {
      participatingKeepers.add(keeper.name)
      ds.add(kKeeper(keeper.name))
    }
  }

  // A Keeper an enabled patch cable names, by its own name or by its group, stands by for that cable's
  // event: it is part of a flow, not an idle Keeper waiting to be placed.
  const patchWiring = input.patchWiring ?? null
  const isCableWired = (name: string): boolean => {
    if (patchWiring === null) return false
    if (patchWiring.keepers.has(name)) return true
    const roster = rosterByName.get(name)
    const grp = roster ? keeperGroupName(roster.group) : null
    return grp !== null && patchWiring.groups.has(grp)
  }
  for (const keeper of rosterByName.values()) {
    if (!participatingKeepers.has(keeper.name) && isCableWired(keeper.name)) {
      participatingKeepers.add(keeper.name)
      ds.add(kKeeper(keeper.name))
    }
  }

  // Structural fan-out / fan-in directive hub participants (`out > 1` or `in > 1`).
  // Step 4.5 skips ungrouped components containing any hub participant so return or
  // adjacent 1:1 edges cannot pull a hub coordinator/worker into another card. Step 5
  // computes same-group star collisions (`step5HubIsolatedRoots`) separately so a lone
  // group liaison talking to an external hub still stays inside its `<group> 그룹 흐름`.
  const hubParticipantKeepers = new Set<string>()
  for (const { requester, wakeTarget } of crossKeeperDirectives) {
    const isFanOut = (distinctTargetsByRequester.get(requester)?.size ?? 0) > 1
    const isFanIn = (distinctRequestersByTarget.get(wakeTarget)?.size ?? 0) > 1
    if (isFanOut || isFanIn) {
      hubParticipantKeepers.add(requester)
      hubParticipantKeepers.add(wakeTarget)
    }
  }

  // 4.5 Join 1-to-1 ungrouped cross-Keeper directives without collapsing multi-target
  // fan-out hubs, different groups, distinct open Goals, or distinct Add-on run_ids.
  // Same-group directives are deferred to Step 5 so the group's Goals/runs check applies uniformly.
  const inspectComponents = () => {
    const meta = new Map<
      string,
      {
        readonly compGroups: Set<string>
        readonly compOpenGoals: Set<string>
        readonly compRuns: Set<string>
        readonly compHasHubParticipant: boolean
      }
    >()
    for (const [root, nodes] of ds.groups()) {
      const compGroups = new Set<string>()
      const compOpenGoals = new Set<string>()
      const compRuns = new Set<string>()
      let compHasHubParticipant = false
      for (const node of nodes) {
        if (node.startsWith('keeper:')) {
          const keeperName = node.slice(7)
          if (hubParticipantKeepers.has(keeperName)) compHasHubParticipant = true
          const roster = rosterByName.get(keeperName)
          const grp = roster ? keeperGroupName(roster.group) : null
          if (grp !== null) compGroups.add(grp)
        } else if (node.startsWith('goal:')) {
          compOpenGoals.add(node.slice(5))
        } else if (node.startsWith('run:')) {
          compRuns.add(node.slice(4))
        } else if (node.startsWith('mod:')) {
          const mod = moduleById.get(node.slice(4))
          if (mod && isSharedRunModule(mod) && mod.runId !== null) compRuns.add(mod.runId)
        }
      }
      meta.set(root, { compGroups, compOpenGoals, compRuns, compHasHubParticipant })
    }
    return meta
  }

  if (crossKeeperDirectives.length > 0) {
    const compMeta = inspectComponents()
    const tentative = new DisjointSet()
    for (const { requester, wakeTarget } of crossKeeperDirectives) {
      if ((distinctTargetsByRequester.get(requester)?.size ?? 0) !== 1) continue
      if ((distinctRequestersByTarget.get(wakeTarget)?.size ?? 0) !== 1) continue
      const rootA = ds.find(kKeeper(requester))
      const rootB = ds.find(kKeeper(wakeTarget))
      if (rootA === rootB) continue
      const metaA = compMeta.get(rootA)
      const metaB = compMeta.get(rootB)
      if (!metaA || !metaB) continue
      // Any grouped component (including same-group directives) is handled uniformly in Step 5.
      if (metaA.compGroups.size > 0 || metaB.compGroups.size > 0) continue
      // Keep ungrouped hub participants separated even when connected by a return or adjacent 1:1 edge.
      if (metaA.compHasHubParticipant || metaB.compHasHubParticipant) continue
      tentative.union(rootA, rootB)
    }
    for (const roots of tentative.groups().values()) {
      if (roots.length <= 1) continue
      const allGoals = new Set<string>()
      const allRuns = new Set<string>()
      for (const root of roots) {
        const meta = compMeta.get(root)
        if (!meta) continue
        for (const g of meta.compOpenGoals) allGoals.add(g)
        for (const r of meta.compRuns) allRuns.add(r)
      }
      if (allGoals.size <= 1 && allRuns.size <= 1) {
        const anchor = roots[0]!
        for (let i = 1; i < roots.length; i += 1) {
          ds.union(anchor, roots[i]!)
        }
      }
    }
  }

  // 5. Join single-group participating components without collapsing distinct open Goals,
  // distinct Add-on run_ids, fan-out/fan-in directive stars with >=2 distinct components
  // in the same group, or transitively snowballing across different groups. Non-hub
  // group members (including 1:1 same-group directives and lone group liaisons interacting
  // with external hubs) still merge into `<group> 그룹 흐름`.
  const step5Meta = inspectComponents()
  const step5HubIsolatedRoots = new Set<string>()
  const markStarIntraGroupCollisions = (participants: readonly string[]) => {
    const rootsByGroup = new Map<string, Set<string>>()
    for (const name of participants) {
      const root = ds.find(kKeeper(name))
      const meta = step5Meta.get(root)
      if (!meta || meta.compGroups.size !== 1) continue
      const [soleGroup] = meta.compGroups
      if (soleGroup === undefined) continue
      const set = rootsByGroup.get(soleGroup) ?? new Set<string>()
      set.add(root)
      rootsByGroup.set(soleGroup, set)
    }
    for (const roots of rootsByGroup.values()) {
      if (roots.size > 1) {
        for (const root of roots) step5HubIsolatedRoots.add(root)
      }
    }
  }
  for (const [requester, targets] of distinctTargetsByRequester) {
    if (targets.size > 1) markStarIntraGroupCollisions([requester, ...targets])
  }
  for (const [target, requesters] of distinctRequestersByTarget) {
    if (requesters.size > 1) markStarIntraGroupCollisions([target, ...requesters])
  }

  const compsByGroup = new Map<
    string,
    Array<{ readonly root: string; readonly compOpenGoals: Set<string>; readonly compRuns: Set<string> }>
  >()
  for (const [root, { compGroups, compOpenGoals, compRuns }] of step5Meta) {
    if (compGroups.size !== 1) continue
    const [soleGroup] = compGroups
    if (soleGroup === undefined) continue
    const list = compsByGroup.get(soleGroup) ?? []
    list.push({ root, compOpenGoals, compRuns })
    compsByGroup.set(soleGroup, list)
  }
  for (const [grp, comps] of compsByGroup) {
    if (comps.length <= 1) continue
    const allGoals = new Set<string>()
    const allRuns = new Set<string>()
    for (const comp of comps) {
      for (const g of comp.compOpenGoals) allGoals.add(g)
      for (const r of comp.compRuns) allRuns.add(r)
    }
    const nonHubComps = comps.filter((c) => !step5HubIsolatedRoots.has(c.root))
    const toMerge =
      allGoals.size <= 1 && allRuns.size <= 1
        ? nonHubComps
        : nonHubComps.filter((c) => c.compOpenGoals.size === 0 && c.compRuns.size === 0)
    if (toMerge.length > 1) {
      const anchor = toMerge[0]!.root
      for (let i = 1; i < toMerge.length; i += 1) {
        ds.union(anchor, toMerge[i]!.root)
      }
      ds.union(anchor, kGroup(grp))
    }
  }

  const subscriptionLinksByKeeper = new Map<string, SubscriptionLink[]>()
  for (const link of subscriptionLinks) {
    const list = subscriptionLinksByKeeper.get(link.subscription.keeperName) ?? []
    list.push(link)
    subscriptionLinksByKeeper.set(link.subscription.keeperName, list)
  }

  const readyToolModules = modules.filter(
    (m) => isReadyAddonModule(m) && m.wiring !== null && m.wiring.ok && m.wiring.value.exportedTools.length > 0,
  )
  const readyToolSetByModuleId = new Map<string, ReadonlySet<string>>(
    readyToolModules.map((m) => [m.id, new Set(m.wiring !== null && m.wiring.ok ? m.wiring.value.exportedTools : [])]),
  )
  const activeCallerKeepersByModuleId = new Map<string, Set<string>>()

  const resolveExternalConnection = (actorKind: LaneActorKind, name: string): ExternalAgentConnection | null => {
    if (actorKind !== 'external_agent') return null
    if (activeAgentNames === null) return 'unknown'
    return activeAgentNames.has(name) ? 'connected' : 'disconnected'
  }

  const lanes: WorkflowLaneCard[] = []
  for (const nodes of ds.groups().values()) {
    const schedules: ScheduleRow[] = []
    const groupModules: RackModule[] = []
    const keeperNames: string[] = []
    const tasks: TaskItem[] = []
    const goals: GoalItem[] = []
    const runIds = new Set<string>()
    const groupSet = new Set<string>()

    for (const node of nodes) {
      if (node.startsWith('sched:')) {
        const s = scheduleByKey.get(node.slice(6))
        if (s) schedules.push(s)
      } else if (node.startsWith('mod:')) {
        const m = moduleById.get(node.slice(4))
        if (m) {
          groupModules.push(m)
          if (isSharedRunModule(m) && m.runId !== null) runIds.add(m.runId)
        }
      } else if (node.startsWith('run:')) {
        runIds.add(node.slice(4))
      } else if (node.startsWith('group:')) {
        groupSet.add(node.slice(6))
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

    const sortedKeeperNames = [...keeperNames].sort((a, b) => a.localeCompare(b))
    const keeperNameSet = new Set(sortedKeeperNames)

    const compareSched = (a: ScheduleRow, b: ScheduleRow) =>
      (a.nextDueAt ?? a.dueAt ?? '').localeCompare(b.nextDueAt ?? b.dueAt ?? '')
      || a.scheduleId.localeCompare(b.scheduleId)

    schedules.sort(compareSched)
    const laneSchedules = schedules.filter((row) => {
      const target = extractKeeperWakeTarget(row)
      return target === null || !keeperNameSet.has(target)
    })

    const keeperNodes: LaneKeeperNode[] = sortedKeeperNames.map((name) => {
      const roster = rosterByName.get(name) ?? null
      const actorKind: LaneActorKind =
        roster !== null
          ? 'keeper'
          : !rosterKnown
            ? 'unknown'
            : keeperTargetNames.has(name)
              ? 'unlisted_keeper'
              : 'external_agent'
      const externalConnection = resolveExternalConnection(actorKind, name)
      const grp = roster ? keeperGroupName(roster.group) : null
      if (grp !== null) groupSet.add(grp)
      const turn = summarizeKeeperTurn(roster, actorKind, externalConnection)
      const activeTools = actorKind === 'keeper' ? extractActiveToolNames(roster) : []
      const addonToolLinks: LaneAddonToolLink[] = []
      if (activeTools.length > 0) {
        const matchedByModuleId = new Map<string, { readonly mod: RackModule; readonly tools: string[] }>()
        for (const tool of activeTools) {
          // Mirrors `Lane_addon_tool_export.isolate`: colliding tool names across 2+ ready modules
          // reaching the same Keeper are withheld from all of them, so link only unique providers.
          const providers = readyToolModules.filter(
            (mod) => moduleToolsReachKeeper(mod, name) && (readyToolSetByModuleId.get(mod.id)?.has(tool) ?? false),
          )
          if (providers.length !== 1) continue
          const mod = providers[0]!
          const entry = matchedByModuleId.get(mod.id) ?? { mod, tools: [] }
          entry.tools.push(tool)
          matchedByModuleId.set(mod.id, entry)
        }
        for (const { mod, tools } of matchedByModuleId.values()) {
          addonToolLinks.push({
            moduleId: mod.id,
            installationId: mod.installationId,
            moduleTitle: mod.title,
            toolNames: tools,
          })
          const callers = activeCallerKeepersByModuleId.get(mod.id) ?? new Set<string>()
          callers.add(name)
          activeCallerKeepersByModuleId.set(mod.id, callers)
        }
        addonToolLinks.sort((a, b) => a.moduleId.localeCompare(b.moduleId))
      }
      const waiting = waitingByKeeper.get(name) ?? {
        queuedHoldingCount: 0,
        needsOperatorStart: false,
        waitingHeads: [],
        waitingUnavailable: null,
      }
      const subs = subscriptionLinksByKeeper.get(name) ?? []
      const owned = tasks.filter((t) => t.assignee?.trim() === name)
      const assignedTasks = owned.filter((t) => t.status !== 'Done').sort(compareOpenTasks)
      const activeTaskCount = owned.filter((t) => t.status === 'Claimed' || t.status === 'InProgress').length
      const awaitingVerificationCount = owned.filter((t) => t.status === 'AwaitingVerification').length
      const inboundSchedules = [...(inboundByKeeper.get(name) ?? [])].sort((a, b) =>
        compareSched(a.row, b.row),
      )
      const outboundDirectives = [...(outboundByKeeper.get(name) ?? [])].sort(
        (a, b) => a.toKeeper.localeCompare(b.toKeeper) || compareSched(a.row, b.row),
      )
      return {
        name,
        actorKind,
        externalConnection,
        group: grp,
        roster,
        activeTurnDoing: turn.activeTurnDoing,
        running: turn.running,
        faultState: turn.faultState,
        failing: turn.failing,
        resting: turn.resting,
        offline: turn.offline,
        paused: turn.paused,
        runtimeLabel: turn.runtimeLabel,
        sandboxLabel: turn.sandboxLabel,
        activeReachLabel: turn.activeReachLabel,
        whereSummary: turn.whereSummary,
        activeTurnStartedAtMs: turn.activeTurnStartedAtMs,
        turnStartReasons: turn.turnStartReasons,
        turnTaskId: turn.turnTaskId,
        turnTextTail: turn.turnTextTail,
        blockerText: turn.blockerText,
        addonToolLinks,
        queuedHoldingCount: waiting.queuedHoldingCount,
        needsOperatorStart: waiting.needsOperatorStart,
        waitingHeads: waiting.waitingHeads,
        waitingUnavailable: waiting.waitingUnavailable,
        turns24h: roster?.turns_24h ?? null,
        inboundSchedules,
        outboundDirectives,
        assignedTasks,
        subscriptions: subs,
        activeTaskCount,
        awaitingVerificationCount,
      }
    })
    keeperNodes.sort(compareKeepersInLane)

    const unassignedTasks = tasks
      .filter((t) => t.status !== 'Done' && (t.assignee?.trim() ?? '') === '')
      .sort(compareOpenTasks)

    goals.sort((a, b) => a.priority - b.priority || a.title.localeCompare(b.title))
    groupModules.sort((a, b) => a.id.localeCompare(b.id))
    const groupModuleIds = new Set(groupModules.map((m) => m.id))
    const moduleEdges: LaneModuleEdge[] = keptLaneCables
      .filter((c) => groupModuleIds.has(c.toModuleId))
      .map((c) => ({
        fromModuleId: c.fromModuleId,
        installationId: c.installationId,
        toModuleId: c.toModuleId,
        outputId: c.outputId,
        state: c.state,
      }))
      .sort((a, b) =>
        (a.fromModuleId ?? a.installationId).localeCompare(b.fromModuleId ?? b.installationId)
        || a.toModuleId.localeCompare(b.toModuleId),
      )

    const sortedRuns = [...runIds].sort((a, b) => a.localeCompare(b))
    const sortedGroups = [...groupSet].sort((a, b) => a.localeCompare(b, 'ko'))

    const triggerActive =
      schedules.some(isScheduleActiveNow)
      || keeperNodes.some((k) => k.outboundDirectives.some((d) => isScheduleActiveNow(d.row)))
    const addonActive = groupModules.some((m) => m.openAsks > 0)
      || keeperNodes.some((k) => k.subscriptions.some((p) => subscriptionState(p) === 'unread'))
    const keeperActive = keeperNodes.some((k) => k.running)
    const goalAttention = goals.some(isGoalNeedsAttention)
      || tasks.some((t) => t.status === 'AwaitingVerification')
    const stageActivity: LaneStageActivity = { triggerActive, addonActive, keeperActive, goalAttention }
    const blockers = laneBlockers(keeperNodes, goals, tasks)
    const cableWired = sortedKeeperNames.some(isCableWired)
    const flowPulse = deriveFlowPulse(
      stageActivity,
      blockers.length > 0,
      keeperNodes,
      goals,
      tasks,
      schedules,
      groupModules,
      cableWired,
    )

    const { title, titleSource } = deriveLaneTitle(
      goals,
      sortedRuns,
      sortedGroups,
      schedules,
      keeperNodes,
      groupModules,
    )
    const idSeed = goals[0]
      ? `goal:${goals[0].id}`
      : sortedRuns[0] !== undefined
        ? `run:${sortedRuns[0]}`
        : sortedKeeperNames[0] !== undefined
          ? `keeper:${sortedKeeperNames[0]}`
          : groupModules[0]
            ? `mod:${groupModules[0].id}`
            : schedules[0]
              ? `sched:${scheduleKey(schedules[0])}`
              : `idx:${lanes.length}`

    lanes.push({
      id: `lane:${idSeed}`,
      title,
      titleSource,
      runIds: sortedRuns,
      groups: sortedGroups,
      flowPulse,
      blockers,
      stageActivity,
      schedules,
      laneSchedules,
      modules: groupModules,
      moduleEdges,
      keepers: keeperNodes,
      tasks,
      unassignedTasks,
      taskCounts: countTasks(tasks),
      goals,
    })
  }

  // Disambiguate `group_fallback` titles when they collide with any other card title
  // (another fallback group card from a stopped `runId === null` Add-on, or a
  // Goal/Schedule/Add-on sharing the same text) before sorting & Spotlight generation.
  const titleCounts = new Map<string, number>()
  for (const lane of lanes) {
    titleCounts.set(lane.title, (titleCounts.get(lane.title) ?? 0) + 1)
  }
  for (let i = 0; i < lanes.length; i += 1) {
    const lane = lanes[i]!
    if (lane.titleSource === 'group_fallback' && (titleCounts.get(lane.title) ?? 0) > 1 && lane.keepers.length > 0) {
      const lead = lane.keepers[0]!.name
      const suffix = lane.keepers.length > 1 ? `${lead} 외 ${lane.keepers.length - 1}명` : lead
      lanes[i] = { ...lane, title: `${lane.title} (${suffix})` }
    }
  }

  lanes.sort(compareLanes)

  const spotlight: SpotlightActor[] = []
  for (const card of lanes) {
    for (const k of card.keepers) {
      const entry = buildSpotlightActor(card, k, taskById, turns)
      if (entry !== null) spotlight.push(entry)
    }
  }
  spotlight.sort(
    (a, b) =>
      SPOTLIGHT_ORDER[a.statusKind] - SPOTLIGHT_ORDER[b.statusKind]
      || compareBoolDesc(a.faultState === 'active_fault', b.faultState === 'active_fault')
      || compareBoolDesc(a.faultState === 'recovering_turn', b.faultState === 'recovering_turn')
      || b.queuedHoldingCount - a.queuedHoldingCount
      || b.activeTaskCount - a.activeTaskCount
      || a.name.localeCompare(b.name),
  )

  const uniqueGoals = [...goalById.values()]
  const uniqueKeepers = [...rosterByName.values()]
  const uniqueActiveSchedules = [...scheduleByKey.values()]

  const unassignedGoals = uniqueGoals
    .filter((g) => isGoalOpen(g) && !linkedGoalIds.has(g.id))
    .sort((a, b) => a.priority - b.priority || a.title.localeCompare(b.title))

  const idleKeepers = uniqueKeepers
    .filter((k) => !participatingKeepers.has(k.name))
    .sort((a, b) => a.name.localeCompare(b.name))

  const disconnectedSessions: DisconnectedExternalSession[] = [...disconnectedTasksBySession.entries()]
    .map(([name, sessionTasks]) => {
      const sortedTasks = [...sessionTasks].sort(compareOpenTasks)
      const activeTaskCount = sortedTasks.filter((t) => t.status === 'Claimed' || t.status === 'InProgress').length
      return { name, tasks: sortedTasks, activeTaskCount }
    })
    .sort(
      (a, b) =>
        b.activeTaskCount - a.activeTaskCount
        || b.tasks.length - a.tasks.length
        || a.name.localeCompare(b.name),
    )

  const subSummaryByModuleId = new Map<
    string,
    {
      readonly readable: Set<string>
      readonly unreadable: Set<string>
      runUnknown: boolean
      hasUnavailable: boolean
    }
  >()
  for (const link of subscriptionLinks) {
    if (link.moduleId === null) continue
    const summary = subSummaryByModuleId.get(link.moduleId) ?? {
      readable: new Set<string>(),
      unreadable: new Set<string>(),
      runUnknown: false,
      hasUnavailable: false,
    }
    if (link.keeperMayRead === false) {
      summary.unreadable.add(link.subscription.keeperName)
    } else {
      summary.readable.add(link.subscription.keeperName)
      if (link.runUnknown) summary.runUnknown = true
      if (subscriptionState(link) === 'unavailable') summary.hasUnavailable = true
    }
    subSummaryByModuleId.set(link.moduleId, summary)
  }
  const addonServices: LaneAddonServiceItem[] = modules
    .map((mod): LaneAddonServiceItem => {
      const wiring = mod.wiring !== null && mod.wiring.ok ? mod.wiring.value : null
      const exportedTools = wiring?.exportedTools ?? []
      const subInfo = subSummaryByModuleId.get(mod.id)
      const subscribedKeepers = [...(subInfo?.readable ?? [])].sort((a, b) => a.localeCompare(b))
      const unreadableSubscriberCount = subInfo?.unreadable.size ?? 0
      const activeCallerKeepers = [...(activeCallerKeepersByModuleId.get(mod.id) ?? [])].sort((a, b) => a.localeCompare(b))
      const vis = wiring?.visibility ?? null
      const ownerKeeper = vis?.kind === 'keeper' ? vis.keeper : null
      const toolsActive = isReadyAddonModule(mod)
      let role: AddonServiceRole
      if (wiring !== null && exportedTools.length > 0) {
        if (wiring.browserService) role = 'browser_host_tools'
        else if (vis === null) role = 'unknown_scope_tools'
        else if (vis.kind === 'shared') role = 'every_keeper_tools'
        else if (vis.kind === 'keeper') role = 'one_keeper_tools'
        else role = 'operator_tools'
      } else if (subscribedKeepers.length > 0) {
        role = 'subscription_feed'
      } else if (vis === null) {
        role = 'unknown_observation'
      } else if (vis.kind === 'keeper') {
        role = 'keeper_observation'
      } else if (vis.kind === 'operator') {
        role = 'operator_observation'
      } else {
        role = 'shared_observation'
      }
      return {
        moduleId: mod.id,
        installationId: mod.installationId,
        title: mod.title,
        lamp: mod.lamp,
        live: mod.live,
        workerHidden: mod.workerHidden,
        toolsActive,
        role,
        ownerKeeper,
        exportedToolCount: exportedTools.length,
        sampleTools: exportedTools.slice(0, 3),
        subscribedKeepers,
        subscriptionRunUnknown: subInfo?.runUnknown ?? false,
        hasUnavailableSubscription: subInfo?.hasUnavailable ?? false,
        unreadableSubscriberCount,
        activeCallerKeepers,
        openAsks: mod.openAsks,
        observationSeq: mod.live ? (mod.instance?.observation_seq ?? null) : null,
        issueReason: collapseSingleLine(mod.reasons[0], 96),
      }
    })
    .sort(
      (a, b) =>
        compareBoolDesc(a.openAsks > 0, b.openAsks > 0)
        || compareBoolDesc(a.lamp === 'trouble', b.lamp === 'trouble')
        || compareBoolDesc(a.lamp === 'on', b.lamp === 'on')
        || b.activeCallerKeepers.length - a.activeCallerKeepers.length
        || b.exportedToolCount - a.exportedToolCount
        || a.title.localeCompare(b.title)
        || a.moduleId.localeCompare(b.moduleId),
    )

  const runningKeeperCount = uniqueKeepers.filter((k) => k.active_turn !== null).length
  const pendingSignalCount =
    uniqueActiveSchedules.filter(isScheduleActiveNow).length
    + subscriptionLinks.filter((link) => subscriptionState(link) === 'unread').length
    + modules.reduce((acc, m) => acc + m.openAsks, 0)
  const attentionGoalCount = uniqueGoals.filter(isGoalNeedsAttention).length
  const activeFlowCount = lanes.filter((card) => matchesLaneLens(card, 'active')).length
  const blockedCount = lanes.filter((card) => card.blockers.length > 0).length
  const attentionFlowCount = lanes.filter((card) => matchesLaneLens(card, 'blocked')).length
  const liveAddonCount = addonServices.filter((s) => s.lamp === 'on').length
  const refusedAddonCount = input.rack?.refusedFiles.length ?? 0
  const disconnectedSessionTaskCount = disconnectedSessions.reduce((acc, s) => acc + s.tasks.length, 0)

  return {
    lanes,
    spotlight,
    unassignedGoals,
    idleKeepers,
    disconnectedSessions,
    addonServices,
    summary: {
      laneCount: lanes.length,
      activeFlowCount,
      blockedCount,
      attentionFlowCount,
      runningKeeperCount,
      pendingSignalCount,
      attentionGoalCount,
      hiddenAddonCount,
      liveAddonCount,
      refusedAddonCount,
      disconnectedSessionTaskCount,
    },
  }
}
