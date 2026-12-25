/**
 * What `Lanes → 목록` says about each Keeper: the cards of its Keeper section, the ACT lamp every Keeper
 * shows in a flow row, and the counts in the section's head.
 *
 * Everything comes from records the server keeps: the roster with its turns, the Tasks, the Goals and the
 * Add-on rack. Nothing is grouped or named by guess. A Keeper gets a card when it runs a turn, is blocked,
 * waits for an operator to start it, holds Tasks, or has input queued; an idle Keeper has no card and is
 * counted in the head.
 */

import { isKeeperPathResting } from '../../api/keeper-diagnostics'
import type { Observed } from '../../core/resource-cache'
import { countActivity, type KeeperActivity } from '../../lib/keeper-activity'
import { keeperGroupName } from '../../lib/keeper-group'
import { isWaitingUnavailable, startReasonLabel, waitingBreakdown } from '../keepers/turn-context'
import { listedOpenWork, turnDoing, TURN_RUNNING_PHRASE, type TurnDoing } from '../keepers/turn-doing'
import { openActivityReachLabel } from '../keepers/turn-open-work'
import type { KeeperRosterItem } from '../keepers/types'
import { modulesOf, type Rack } from '../runtime/addon-rack'
import type { GoalItem, TaskItem } from '../work/types'

/** What the list and the Patchbay draw of a Goal. */
export type LanesGoal = Pick<GoalItem, 'id' | 'title' | 'phase'>

/** A fault that waits on a person or stops the attempt in view
 *  (`active_fault`), apart from one the Keeper's next attempt clears on its
 *  own (`retrying`). The server's `attention` decides the second. */
export type LaneKeeperFaultState = 'none' | 'active_fault' | 'retrying'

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

interface ActivityFields {
  readonly roster: KeeperRosterItem | null
  readonly running: boolean
  readonly resting: boolean
  readonly offline: boolean
  readonly paused: boolean
  readonly needsOperatorStart: boolean
}

/**
 * Whether a Keeper takes a turn now. It is read apart from `failing`: a Keeper whose last turns failed
 * can be in a new turn, and one that never failed can be stopped.
 *   turning    — a turn is in flight.
 *   idle       — up, and no turn runs now (input may be queued for it).
 *   resting    — its runtime path rests until a release time that the provider states or MASC bounds.
 *   down       — not taking turns: offline, paused, or waiting for an operator to start it. The detail pill says which.
 *   unobserved — its turns are not seen: no roster row (the roster is not read yet, or a patch names a Keeper
 *                the roster does not list), the turns are not read now (`TurnView` `unseen`), or the server left
 *                this Keeper out of them because the reader may not see it (`turn_unread`).
 */
export type LaneActivity = KeeperActivity

function canReadTurn(row: KeeperRosterItem, turns: TurnView): boolean {
  return turns === 'live' && row.turn_unread !== true
}

export function keeperActivity(k: ActivityFields, turns: TurnView): LaneActivity {
  if (k.roster === null) return 'unobserved'
  // Without a turns read a row has no turn, and `running` and `offline` (which reads the turn) say nothing. What the
  // listing says by itself still holds: a paused Keeper, or one that waits for an operator, takes no turn.
  if (!canReadTurn(k.roster, turns)) return k.paused || k.needsOperatorStart ? 'down' : 'unobserved'
  if (k.running) return 'turning'
  if (k.needsOperatorStart || k.offline || k.paused) return 'down'
  if (k.resting) return 'resting'
  return 'idle'
}

export type SpotlightStatusKind =
  | 'running'
  | 'failing'
  | 'needs_start'
  | 'awaiting_verification'
  | 'queued'
  | 'working'

/** One Keeper card of the list. The Patchbay Keeper card reads the same row (`patchbay-keeper-card.ts`). */
export interface SpotlightActor {
  readonly name: string
  readonly group: string | null
  readonly statusKind: SpotlightStatusKind
  readonly faultState: LaneKeeperFaultState
  readonly statusLabel: string
  readonly tone: 'info' | 'bad' | 'warn' | 'ok'
  readonly activity: LaneActivity
  readonly startedAtMs: number | null
  /** Runtime, reach, sandbox and group, joined. The Patchbay Keeper card shows it whole. */
  readonly whereText: string
  /** The newest words the running turn has written (the server's tail), uncut. */
  readonly lastWordsText: string | null
  /** Queued work and failed reads remain visible alongside the latest words. */
  readonly noteText: string | null
  /** Why the turn started. The list shows it on hover, not as a line. */
  readonly startReasonsText: string | null
  readonly whatText: string
  readonly taskSummaryText: string | null
  /** Why the Keeper runs or waits. It never carries a failure; that is `faultText`. */
  readonly whyText: string | null
  /** What a person has to act on, or why the attempt in view failed. A fault the next attempt clears has none. */
  readonly faultText: string | null
  readonly activeTaskCount: number
  readonly awaitingVerificationCount: number
  readonly queuedHoldingCount: number
}

export interface LanesListSummary {
  readonly runningKeeperCount: number
  /** Keepers whose turn the server did not say: the count above may leave some of them out. */
  readonly unreadTurnCount: number
  readonly keeperCount: number
  /** Goals that are being verified, wait for a confirmation, or are blocked. */
  readonly attentionGoalCount: number
  readonly troubleAddonTitles: readonly string[]
  readonly refusedAddonCount: number
}

export interface LanesListSnapshot {
  /** The Keepers with a card, most urgent first. */
  readonly keepers: readonly SpotlightActor[]
  /** The ACT lamp of every Keeper the roster lists, by name, whether or not it has a card. */
  readonly activityByKeeper: ReadonlyMap<string, LaneActivity>
  readonly summary: LanesListSummary
}

export interface BuildLanesListInput {
  readonly keepers: readonly KeeperRosterItem[]
  readonly tasks: readonly TaskItem[]
  readonly goals: readonly LanesGoal[]
  readonly rack: Rack | null
  /** Whether the turns behind `keepers` are current; `live` when omitted. */
  readonly turns?: TurnView
}

/** What one roster row says about its Keeper, read once. */
export interface KeeperFacts extends ActivityFields {
  readonly roster: KeeperRosterItem
  readonly activity: LaneActivity
  readonly name: string
  readonly group: string | null
  readonly activeTurnDoing: TurnDoing | null
  readonly faultState: LaneKeeperFaultState
  readonly failing: boolean
  readonly whereSummary: readonly string[]
  readonly activeTurnStartedAtMs: number | null
  readonly turnStartReasons: readonly string[]
  readonly turnTaskId: string | null
  readonly turnTextTail: string | null
  readonly blockerText: string | null
  readonly waiting: ReturnType<typeof waitingBreakdown> | null
  readonly waitingReason: string | null
  readonly assignedTasks: readonly TaskItem[]
  readonly activeTaskCount: number
  readonly awaitingVerificationCount: number
}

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

function isGoalNeedsAttention(goal: LanesGoal): boolean {
  return goal.phase === 'Verifying' || goal.phase === 'Awaiting_confirmation' || goal.phase === 'Blocked'
}

function summarizeWaiting(roster: KeeperRosterItem) {
  const ws = roster.waiting_summary
  if (!ws || isWaitingUnavailable(ws)) {
    return { waiting: null, needsOperatorStart: false, waitingReason: null }
  }
  // A failed read still deserves a card. Only the shared summary can say
  // how much of the inventory is work, a diagnostic or a future schedule.
  const waiting = waitingBreakdown(ws, '건')
  const { diagnostic, workHeads } = waiting
  const starter = workHeads.find(head => head.next_action === 'operator_start_keeper')
  // A queue message can precede its read error. Do not pair an error badge
  // with that message when the matching example is absent.
  const head = starter ?? (diagnostic ? ws.heads.find(h => h.source === diagnostic) : workHeads[0])
  return {
    waiting,
    needsOperatorStart: starter !== undefined,
    waitingReason: head?.what ?? null,
  }
}

function extractActiveReach(roster: KeeperRosterItem): string | null {
  const preview = roster.active_turn?.preview
  if (!preview) return null
  const lead = listedOpenWork(preview)
  if (lead === null) return null
  return openActivityReachLabel(lead.lead)
}

function compareOpenTasks(a: TaskItem, b: TaskItem): number {
  return (
    TASK_STATUS_ORDER[a.status] - TASK_STATUS_ORDER[b.status]
    || a.priority - b.priority
    || a.id.localeCompare(b.id)
  )
}

function compareBoolDesc(a: boolean, b: boolean): number {
  return a === b ? 0 : a ? -1 : 1
}

export function readKeeper(listed: KeeperRosterItem, ownTasks: readonly TaskItem[], turns: TurnView): KeeperFacts {
  // Suppress the old turn and its queue before deriving cards, clocks and counts.
  const roster = canReadTurn(listed, turns) ? listed : { ...listed, active_turn: null, waiting_summary: null }
  const active = roster.active_turn
  const running = active !== null
  const preview = active?.preview ?? null
  const activeTurnDoing = active === null
    ? null
    : preview != null
      ? turnDoing(preview)
      : { phrase: TURN_RUNNING_PHRASE, sinceUnix: null, tone: 'info' as const, fault: null }
  const turnFault = activeTurnDoing?.fault ?? null
  const faultState: LaneKeeperFaultState =
    roster.attention.state === 'blocked' || turnFault !== null
      ? 'active_fault'
      : roster.attention.state === 'retrying'
        ? 'retrying'
        : 'none'

  const rawWhere: string[] = []
  const activeReachLabel = running ? extractActiveReach(roster) : null
  if (activeReachLabel !== null) rawWhere.push(activeReachLabel)
  const sandboxLabel = collapseSingleLine(roster.sandbox_profile, 48)
  if (sandboxLabel !== null) rawWhere.push(`sandbox:${sandboxLabel}`)

  const rawReasons = active?.preview?.work_context?.start_reasons ?? []
  const facts = {
    name: roster.name,
    group: keeperGroupName(roster.group),
    roster,
    running,
    activeTurnDoing,
    faultState,
    failing: faultState === 'active_fault',
    resting: isKeeperPathResting(roster) && !running,
    offline: !running && !roster.keepalive_running,
    paused: roster.paused,
    ...summarizeWaiting(roster),
    whereSummary: [...new Set(rawWhere)],
    activeTurnStartedAtMs:
      active !== null && Number.isFinite(active.started_at_unix) && active.started_at_unix > 0
        ? active.started_at_unix * 1000
        : null,
    turnStartReasons: [...new Set(rawReasons.map(startReasonLabel))],
    turnTaskId: active?.preview?.work_context?.task_id ?? null,
    // The server already bounds the tail. Cutting it again here would drop the newest words.
    turnTextTail: running ? collapseSingleLine(active.preview?.text_tail, Number.POSITIVE_INFINITY) : null,
    // Only a fault a person acts on, or the attempt in view, has a sentence
    // here. A fault the next attempt clears is the provider's, said with it.
    blockerText: roster.attention.state === 'blocked'
      ? collapseSingleLine(roster.attention.summary, 140)
      : turnFault?.kind === 'attempt'
        ? collapseSingleLine(turnFault.detail, 140)
        : null,
    assignedTasks: ownTasks.filter((t) => t.status !== 'Done').sort(compareOpenTasks),
    activeTaskCount: ownTasks.filter((t) => t.status === 'Claimed' || t.status === 'InProgress').length,
    awaitingVerificationCount: ownTasks.filter((t) => t.status === 'AwaitingVerification').length,
  }
  return { ...facts, activity: keeperActivity(facts, turns) }
}

/** The Task of the running turn, else the first one the Keeper holds and how many more. */
export function keeperTaskText(k: KeeperFacts, taskById: ReadonlyMap<string, TaskItem>): string | null {
  if (k.turnTaskId !== null) {
    const task = taskById.get(k.turnTaskId)
    return task === undefined ? k.turnTaskId : `${task.id} · ${task.title}`
  }
  const first = k.assignedTasks[0]
  if (first === undefined) return null
  const rest = k.assignedTasks.length > 1 ? ` 외 ${k.assignedTasks.length - 1}건` : ''
  return `${first.id} · ${first.title}${rest}`
}

/** The status of a Keeper that runs no turn and is not blocked, in the order the cards rank it. */
function restingStatus(k: KeeperFacts): 'awaiting_verification' | 'queued' | 'working' | null {
  if (k.awaitingVerificationCount > 0) return 'awaiting_verification'
  if ((k.waiting?.holding ?? 0) > 0) return 'queued'
  if (k.activeTaskCount > 0) return 'working'
  return null
}

function cardOf(k: KeeperFacts, taskById: ReadonlyMap<string, TaskItem>): SpotlightActor | null {
  const waitingParts = k.waiting?.parts ?? []
  const queuedHoldingCount = k.waiting?.holding ?? 0
  let statusKind: SpotlightStatusKind
  let statusLabel: string
  let tone: SpotlightActor['tone']

  if (k.running) {
    statusKind = 'running'
    statusLabel = k.failing ? '실행 중 · 오류' : k.faultState === 'retrying' ? '실행 중 · 재시도' : '실행 중'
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
    const rest = restingStatus(k)
    if (rest === null) return null
    statusKind = rest
    switch (rest) {
      case 'awaiting_verification':
        statusLabel = '검증 대기'
        tone = 'warn'
        break
      case 'queued':
        statusLabel = waitingParts[0] ?? '대기 목록'
        tone = 'warn'
        break
      case 'working': {
        // A paused or offline Keeper keeps its Tasks InProgress, but nothing works them.
        const stopped = k.activity === 'down'
        statusLabel = stopped ? '멈춘 채 Task 보유' : '작업 진행'
        tone = stopped ? 'warn' : 'ok'
        break
      }
    }
  }

  const firstAwaiting = k.assignedTasks.find((t) => t.status === 'AwaitingVerification') ?? null
  const firstAssigned = k.assignedTasks[0] ?? null

  let whatText: string
  switch (statusKind) {
    case 'running':
      whatText = k.activeTurnDoing?.phrase ?? TURN_RUNNING_PHRASE
      break
    case 'failing':
      whatText = '상태 점검 필요'
      break
    case 'needs_start':
      whatText = k.waitingReason ?? '오프라인'
      break
    case 'awaiting_verification':
      whatText = firstAwaiting
        ? `${firstAwaiting.id} · ${firstAwaiting.title}`
        : `검증 대기 ${k.awaitingVerificationCount}건`
      break
    case 'queued':
      whatText = k.waitingReason ?? '대화에서 목록 확인'
      break
    case 'working':
      whatText = firstAssigned
        ? `${firstAssigned.id} · ${firstAssigned.title}`
        : `진행 Task ${k.activeTaskCount}건`
      break
  }

  // These two cards already name a Task as what the Keeper does.
  const namesTask = k.turnTaskId === null && (statusKind === 'working' || statusKind === 'awaiting_verification')
  const taskSummaryText = !namesTask
    ? keeperTaskText(k, taskById)
    : k.assignedTasks.length > 1 ? `총 담당 ${k.assignedTasks.length}건` : null

  const lastWordsText = k.running ? k.turnTextTail : null
  let noteText: string | null = null
  if (statusKind === 'queued') {
    // The badge already shows the first count. Keep the others with the card.
    noteText = waitingParts.slice(1).join(' · ') || null
  } else if (queuedHoldingCount > 0 || k.needsOperatorStart) {
    const reason = statusKind === 'needs_start' ? null : k.waitingReason
    noteText = [...waitingParts, reason].filter(Boolean).join(' · ') || null
  }
  const startReasonsText = k.turnStartReasons.length > 0 ? k.turnStartReasons.join(' · ') : null
  const context = startReasonsText ?? lastWordsText
  const whereParts = [...k.whereSummary]
  if (k.group !== null) whereParts.push(k.group)

  return {
    name: k.name,
    group: k.group,
    statusKind,
    faultState: k.faultState,
    statusLabel,
    tone,
    activity: k.activity,
    startedAtMs: k.activeTurnStartedAtMs,
    whereText: whereParts.length > 0 ? whereParts.join(' · ') : '로컬',
    lastWordsText,
    noteText,
    startReasonsText,
    whatText,
    taskSummaryText,
    // The failure is read apart from the reason: the list marks it, and the Patchbay Keeper card joins it back.
    whyText: [context, noteText].filter(Boolean).join(' · ') || null,
    faultText: k.blockerText,
    activeTaskCount: k.activeTaskCount,
    awaitingVerificationCount: k.awaitingVerificationCount,
    queuedHoldingCount,
  }
}

/** The Tasks that are not cancelled, by their id and by the Keeper that holds them. */
export function indexTasks(tasks: readonly TaskItem[]): {
  readonly byId: ReadonlyMap<string, TaskItem>
  readonly byAssignee: ReadonlyMap<string, readonly TaskItem[]>
} {
  const liveTasks = tasks.filter((task) => task.status !== 'Cancelled')
  const byAssignee = new Map<string, TaskItem[]>()
  for (const task of liveTasks) {
    const assignee = task.assignee?.trim() ?? ''
    if (assignee === '') continue
    const own = byAssignee.get(assignee)
    if (own === undefined) byAssignee.set(assignee, [task])
    else own.push(task)
  }
  return { byId: new Map(liveTasks.map((t) => [t.id, t])), byAssignee }
}

export function buildLanesList(input: BuildLanesListInput): LanesListSnapshot {
  const turns = input.turns ?? 'live'
  const { byId: taskById, byAssignee: tasksByAssignee } = indexTasks(input.tasks)

  const cards: SpotlightActor[] = []
  const activityByKeeper = new Map<string, LaneActivity>()
  for (const roster of input.keepers) {
    const facts = readKeeper(roster, tasksByAssignee.get(roster.name) ?? [], turns)
    activityByKeeper.set(roster.name, facts.activity)
    const card = cardOf(facts, taskById)
    if (card !== null) cards.push(card)
  }
  cards.sort(
    (a, b) =>
      SPOTLIGHT_ORDER[a.statusKind] - SPOTLIGHT_ORDER[b.statusKind]
      || compareBoolDesc(a.faultState === 'active_fault', b.faultState === 'active_fault')
      || compareBoolDesc(a.faultState === 'retrying', b.faultState === 'retrying')
      || b.queuedHoldingCount - a.queuedHoldingCount
      || b.activeTaskCount - a.activeTaskCount
      || a.name.localeCompare(b.name),
  )

  const counts = countActivity(activityByKeeper.values())
  const addonModules = input.rack === null ? [] : modulesOf(input.rack)
  return {
    keepers: cards,
    activityByKeeper,
    summary: {
      runningKeeperCount: counts.running,
      unreadTurnCount: counts.unread,
      keeperCount: input.keepers.length,
      attentionGoalCount: input.goals.filter(isGoalNeedsAttention).length,
      troubleAddonTitles: addonModules.filter((mod) => mod.lamp === 'trouble').map((mod) => mod.title),
      refusedAddonCount: input.rack?.refusedFiles.length ?? 0,
    },
  }
}
