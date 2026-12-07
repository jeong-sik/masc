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
import { keeperGroupName } from '../../lib/keeper-group'
import { isKeeperPathResting, needsRosterAttention } from '../keepers/keepers-api'
import { isWaitingUnavailable, startReasonLabel } from '../keepers/turn-context'
import { listedOpenWork, turnDoing, TURN_RUNNING_PHRASE, type TurnDoing } from '../keepers/turn-doing'
import { openActivityReachLabel } from '../keepers/turn-open-work'
import type { KeeperRosterItem, KeeperWaitingHead } from '../keepers/types'
import { modulesOf, type Rack, type RackModule } from '../runtime/addon-rack'
import {
  subscriptionPatches,
  subscriptionState,
  type SubscriptionConfig,
  type SubscriptionPatch,
} from '../runtime/addon-subscriptions'
import { isTerminalSchedule, scheduleKey, type ScheduleRow } from '../work/schedule-observation'
import type { GoalItem, TaskItem } from '../work/types'

export type LaneActorKind = 'keeper' | 'external_agent' | 'unlisted_keeper' | 'unknown'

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
  readonly group: string | null
  readonly roster: KeeperRosterItem | null
  readonly activeTurnDoing: TurnDoing | null
  readonly running: boolean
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
  readonly queuedHoldingCount: number
  readonly needsOperatorStart: boolean
  readonly waitingHeads: readonly KeeperWaitingHead[]
  readonly waitingUnavailable: { readonly reason: string | null } | null
  readonly turns24h: number | null
  readonly inboundSchedules: readonly LaneInboundSchedule[]
  readonly outboundDirectives: readonly LaneOutboundDirective[]
  readonly assignedTasks: readonly TaskItem[]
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

/** Provenance of `WorkflowLaneCard.title`; `'default'` is the defensive fallback in `deriveLaneTitle`. */
export type LaneTitleSource =
  | 'goal'
  | 'run'
  | 'team_fallback'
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
  readonly hasBlocker: boolean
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
  readonly statusLabel: string
  readonly tone: 'info' | 'bad' | 'warn' | 'ok'
  readonly startedAtMs: number | null
  readonly whereText: string
  readonly whatText: string
  readonly taskSummaryText: string | null
  readonly whyText: string | null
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
  readonly summary: {
    readonly laneCount: number
    readonly activeFlowCount: number
    readonly blockedCount: number
    readonly attentionFlowCount: number
    readonly runningKeeperCount: number
    readonly pendingSignalCount: number
    readonly attentionGoalCount: number
    readonly hiddenAddonCount: number
  }
}

export interface BuildWorkflowLanesInput {
  readonly schedules: readonly ScheduleRow[]
  readonly rack: Rack | null
  readonly subscriptions: SubscriptionConfig | null
  readonly keepers: readonly KeeperRosterItem[]
  readonly rosterKnown?: boolean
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

function collapseSingleLine(raw: string | null | undefined, maxLen = 140): string | null {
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

function isScheduleActiveNow(row: ScheduleRow): boolean {
  const s = row.status?.toLowerCase()
  return s === 'due' || s === 'running' || row.queueStatus === 'matched_pending'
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

function summarizeKeeperTurn(roster: KeeperRosterItem | null, actorKind: LaneActorKind): {
  readonly running: boolean
  readonly activeTurnDoing: TurnDoing | null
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
      failing: false,
      resting: false,
      offline: false,
      paused: false,
      runtimeLabel: null,
      sandboxLabel: null,
      activeReachLabel: null,
      whereSummary: actorKind === 'external_agent' ? ['외부 세션'] : [],
      activeTurnStartedAtMs: null,
      turnStartReasons: [],
      turnTaskId: null,
      turnTextTail: null,
      blockerText: null,
    }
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
  const blockerText = failing ? extractBlockerText(roster) : null

  return {
    running,
    activeTurnDoing,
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
    return { title: `${groups[0]} 팀 흐름`, titleSource: 'team_fallback' }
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

/** Single-priority classification for non-urgent Keeper rows, aligned with `SPOTLIGHT_ORDER`
 *  (`awaiting_verification > queued > working`) plus degraded observation (`waiting_error > resting`). */
export function classifyNonUrgentKeeperActivity(k: LaneKeeperNode): NonUrgentKeeperActivityKind | null {
  if (k.awaitingVerificationCount > 0) return 'awaiting_verification'
  if (k.queuedHoldingCount > 0) return 'queued'
  if (k.activeTaskCount > 0) return 'working'
  if (k.waitingUnavailable !== null) return 'waiting_error'
  if (k.resting) return 'resting'
  return null
}

function compareKeepersInLane(a: LaneKeeperNode, b: LaneKeeperNode): number {
  return (
    compareBoolDesc(a.running, b.running)
    || compareBoolDesc(a.failing, b.failing)
    || compareBoolDesc(a.needsOperatorStart, b.needsOperatorStart)
    || compareBoolDesc(a.awaitingVerificationCount > 0, b.awaitingVerificationCount > 0)
    || compareBoolDesc(a.queuedHoldingCount > 0, b.queuedHoldingCount > 0)
    || compareBoolDesc(a.activeTaskCount > 0, b.activeTaskCount > 0)
    || compareBoolDesc(a.waitingUnavailable !== null, b.waitingUnavailable !== null)
    || compareBoolDesc(a.resting, b.resting)
    || compareBoolDesc(a.outboundDirectives.length > 0, b.outboundDirectives.length > 0)
    || a.name.localeCompare(b.name)
  )
}

function hasLaneBlocker(
  keepers: readonly LaneKeeperNode[],
  goals: readonly GoalItem[],
  tasks: readonly TaskItem[],
): boolean {
  return (
    keepers.some((k) => k.failing || k.needsOperatorStart)
    || goals.some((g) => g.phase === 'Blocked')
    || tasks.some((t) => t.status !== 'Done' && t.unansweredRejection !== null)
  )
}

function deriveFlowPulse(
  stageActivity: LaneStageActivity,
  hasBlocker: boolean,
  keepers: readonly LaneKeeperNode[],
  goals: readonly GoalItem[],
  tasks: readonly TaskItem[],
  schedules: readonly ScheduleRow[],
  modules: readonly RackModule[],
): LaneFlowPulse {
  if (stageActivity.keeperActive) return 'running'
  if (hasBlocker) return 'blocked'
  if (
    stageActivity.goalAttention
    || stageActivity.addonActive
    || stageActivity.triggerActive
    || keepers.some((k) => k.queuedHoldingCount > 0 || k.activeTaskCount > 0 || k.resting)
  ) {
    return 'attention'
  }
  if (
    schedules.length > 0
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
        card.hasBlocker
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
        || (m.installationId?.toLowerCase().includes(q) ?? false),
    )
  ) {
    return true
  }
  return false
}

function compareLanes(a: WorkflowLaneCard, b: WorkflowLaneCard): number {
  return (
    compareBoolDesc(a.stageActivity.keeperActive, b.stageActivity.keeperActive)
    || compareBoolDesc(a.hasBlocker, b.hasBlocker)
    || compareBoolDesc(a.stageActivity.goalAttention, b.stageActivity.goalAttention)
    || compareBoolDesc(a.stageActivity.triggerActive, b.stageActivity.triggerActive)
    || compareBoolDesc(a.stageActivity.addonActive, b.stageActivity.addonActive)
    || compareBoolDesc(a.goals.some(isGoalOpen), b.goals.some(isGoalOpen))
    || compareBoolDesc(a.flowPulse === 'attention', b.flowPulse === 'attention')
    || a.title.localeCompare(b.title)
    || a.id.localeCompare(b.id)
  )
}

function buildSpotlightActor(
  card: WorkflowLaneCard,
  k: LaneKeeperNode,
  taskById: ReadonlyMap<string, TaskItem>,
): SpotlightActor | null {
  let statusKind: SpotlightStatusKind | null = null
  let statusLabel = ''
  let tone: SpotlightActor['tone'] = 'info'

  if (k.running) {
    statusKind = 'running'
    statusLabel = k.failing ? '실행 중 · 오류' : '실행 중'
    tone = k.failing || k.activeTurnDoing?.tone === 'bad' ? 'bad' : 'info'
  } else if (k.failing) {
    statusKind = 'failing'
    statusLabel = '오류 · 차단'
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
      case 'working':
        statusKind = 'working'
        statusLabel =
          k.actorKind === 'external_agent'
            ? '외부 에이전트'
            : k.actorKind === 'unlisted_keeper'
              ? '미등록 Keeper'
              : '작업 진행'
        tone =
          k.actorKind === 'external_agent'
            ? 'info'
            : k.actorKind === 'unlisted_keeper'
              ? 'warn'
              : 'ok'
        break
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
      whatText = k.blockerText ?? '상태 점검 필요'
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
      whatText = k.waitingHeads[0]?.what ?? `대기 큐 ${k.queuedHoldingCount}건`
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
    whyText = `대기 큐 ${k.queuedHoldingCount}건`
  } else if (k.inboundSchedules[0]?.directedByKeeper) {
    whyText = `지령: ${k.inboundSchedules[0].directedByKeeper} →`
  }
  if (k.running && k.failing && k.blockerText !== null && (whyText === null || !whyText.includes(k.blockerText))) {
    whyText = whyText === null ? k.blockerText : `${whyText} · ${k.blockerText}`
  }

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
    statusLabel,
    tone,
    startedAtMs: k.activeTurnStartedAtMs,
    whereText,
    whatText,
    taskSummaryText,
    whyText,
    activeTaskCount: k.activeTaskCount,
    awaitingVerificationCount: k.awaitingVerificationCount,
    queuedHoldingCount: k.queuedHoldingCount,
  }
}

export function buildWorkflowLanes(input: BuildWorkflowLanesInput): WorkflowLanesSnapshot {
  const rosterKnown = input.rosterKnown ?? true
  const ds = new DisjointSet()
  const activeSchedules = input.schedules.filter((row) => !isTerminalSchedule(row.status))
  const allModules = input.rack ? modulesOf(input.rack) : []
  // Require rack visibility metadata before interpreting operator-read subscription states
  // so operator-only modules are never falsely flagged as unread for a Keeper.
  const patches = input.rack && input.subscriptions
    ? subscriptionPatches(input.rack, input.subscriptions)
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
  for (const patch of patches) {
    if (patch.moduleId !== null) keptModuleIds.add(patch.moduleId)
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

  // 1. Add-on modules & live/stopped intra-run lane_output cables.
  for (const mod of modules) {
    const mKey = kModule(mod.id)
    ds.add(mKey)
    if (mod.runId !== null) ds.union(mKey, kRun(mod.runId))
    if (mod.installationId !== null) ds.union(mKey, kInstall(mod.installationId))
  }
  for (const cable of keptLaneCables) {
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
    keeperTargetNames.add(sub.keeperName)
    ds.add(keeperKey)
    if (patch.moduleId !== null) {
      ds.union(keeperKey, kModule(patch.moduleId))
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

  // Structural fan-out / fan-in directive hub participants (`out > 1` or `in > 1`).
  // Step 4.5 skips ungrouped components containing any hub participant so return or
  // adjacent 1:1 edges cannot pull a hub coordinator/worker into another card. Step 5
  // computes same-group star collisions (`step5HubIsolatedRoots`) separately so a sole
  // team liaison talking to an external hub still stays inside its `<group> 팀 흐름`.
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
  // fan-out hubs, different team groups, distinct open Goals, or distinct Add-on run_ids.
  // Same-group directives are deferred to Step 5 so the team's Goals/runs check applies uniformly.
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
          if (mod?.runId !== null && mod?.runId !== undefined) compRuns.add(mod.runId)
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
  // in the same group, or transitively snowballing across different team groups. Non-hub
  // teammates (including 1:1 same-group directives and sole team liaisons interacting with
  // external hubs) still merge into `<group> 팀 흐름`.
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
    const groupSet = new Set<string>()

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
      const grp = roster ? keeperGroupName(roster.group) : null
      if (grp !== null) groupSet.add(grp)
      const turn = summarizeKeeperTurn(roster, actorKind)
      const waiting = waitingByKeeper.get(name) ?? {
        queuedHoldingCount: 0,
        needsOperatorStart: false,
        waitingHeads: [],
        waitingUnavailable: null,
      }
      const subs = patchesByKeeper.get(name) ?? []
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
        group: grp,
        roster,
        activeTurnDoing: turn.activeTurnDoing,
        running: turn.running,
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
    const hasBlocker = hasLaneBlocker(keeperNodes, goals, tasks)
    const flowPulse = deriveFlowPulse(stageActivity, hasBlocker, keeperNodes, goals, tasks, schedules, groupModules)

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
      hasBlocker,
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

  // Disambiguate `team_fallback` titles when they collide with any other card title
  // (another fallback team card from a stopped `runId === null` Add-on, or a
  // Goal/Schedule/Add-on sharing the same text) before sorting & Spotlight generation.
  const titleCounts = new Map<string, number>()
  for (const lane of lanes) {
    titleCounts.set(lane.title, (titleCounts.get(lane.title) ?? 0) + 1)
  }
  for (let i = 0; i < lanes.length; i += 1) {
    const lane = lanes[i]!
    if (lane.titleSource === 'team_fallback' && (titleCounts.get(lane.title) ?? 0) > 1 && lane.keepers.length > 0) {
      const lead = lane.keepers[0]!.name
      const suffix = lane.keepers.length > 1 ? `${lead} 외 ${lane.keepers.length - 1}명` : lead
      lanes[i] = { ...lane, title: `${lane.title} (${suffix})` }
    }
  }

  lanes.sort(compareLanes)

  const spotlight: SpotlightActor[] = []
  for (const card of lanes) {
    for (const k of card.keepers) {
      const entry = buildSpotlightActor(card, k, taskById)
      if (entry !== null) spotlight.push(entry)
    }
  }
  spotlight.sort(
    (a, b) =>
      SPOTLIGHT_ORDER[a.statusKind] - SPOTLIGHT_ORDER[b.statusKind]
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

  const runningKeeperCount = uniqueKeepers.filter((k) => k.active_turn !== null).length
  const pendingSignalCount =
    uniqueActiveSchedules.filter(isScheduleActiveNow).length
    + patches.filter((p) => subscriptionState(p) === 'unread').length
    + modules.reduce((acc, m) => acc + m.openAsks, 0)
  const attentionGoalCount = uniqueGoals.filter(isGoalNeedsAttention).length
  const activeFlowCount = lanes.filter((card) => matchesLaneLens(card, 'active')).length
  const blockedCount = lanes.filter((card) => card.hasBlocker).length
  const attentionFlowCount = lanes.filter((card) => matchesLaneLens(card, 'blocked')).length

  return {
    lanes,
    spotlight,
    unassignedGoals,
    idleKeepers,
    summary: {
      laneCount: lanes.length,
      activeFlowCount,
      blockedCount,
      attentionFlowCount,
      runningKeeperCount,
      pendingSignalCount,
      attentionGoalCount,
      hiddenAddonCount,
    },
  }
}
