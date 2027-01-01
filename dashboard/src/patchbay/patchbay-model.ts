/**
 * Pure typed client model for the Eurorack Modular Patchbay (`Query.patchbay`).
 *
 * Mirrors the closed-sum signal algebra and strict TOML contract in
 * `lib/patchbay/patchbay_signal.mli` and `lib/patchbay/patchbay_toml.mli`
 * without relying on unsafe wire casts or silent unknown-value fallbacks.
 */

import type { PlanExample } from '../api/patchbay-plan-wire'
import { declaresGuestList, writerFilterLabel } from './patchbay-writer-filter'
import { channelFilterLabel, isChannelFilter, NO_CHANNEL_YET, type ChannelNames } from './patchbay-channel-filter'
import { effectFilterLabel, isEffectFilter } from './patchbay-effect-filter'
import { GOAL_PHASES, parseCanonicalGoalPhase, type CanonicalGoalPhase as GoalPhase } from '../lib/goal-phase-tone'
import {
  inJack,
  isBlank,
  moduleAddrKey,
  outJack,
  panelPorts,
  parseModuleAddr,
  splitInJack,
  splitOutJack,
  type ParsedModuleAddr,
  type PatchbayDomainSource,
} from '../lib/patchbay-address'
import { followCableGoals, unreadGroupGoals, type FilterGoal } from './patchbay-goal-links'
import { gateLeaves, gateText, parseGate, type Gate } from './patchbay-gate'
import { isUndeliveredFault, undeliveredText, type CableUndeliveredReason } from '../lib/patchbay-delivery'
import { PATCH_SLUG_MAX_LEN, validatePatchSlug } from '../lib/patchbay-slug'
import { GOAL_PHASE_COPY } from '../lib/copy'
import { formatDurationCompound } from '../lib/format-time'

/** The optional archetype stored in the patch TOML. */
export type LaneArchetype = 'goal' | 'pipeline' | 'watch' | 'solo'

type WakeOption = (typeof WAKE_OPTIONS)[number]
export type PatchbayWakeMode = WakeOption['mode']

export type PatchbayControlKind = 'GATE' | 'SWITCH'
export type PanelStepKind = 'MODEL' | 'COLLECT' | 'COMPARE'
export type PanelUtilityKind = 'PANEL_INPUT' | PanelStepKind | 'PANEL_OUTPUT'
export type PatchbayUtilityKind = PatchbayControlKind | PanelUtilityKind

export type PatchbayMemberStatus = 'IDLE' | 'BUSY' | 'STOPPED'

export type PatchbayUnresolvedStatus =
  | 'MISSING_GROUP'
  | 'INVALID_REFERENCE'
  | 'UNREADABLE_GROUP'

export type PatchbaySignalKind =
  | 'trigger'
  | 'gate'
  | 'tool'
  | 'addon'

export type PatchbayCategoryFilter =
  | 'all'
  | 'goals'
  | 'tools'
  | 'plugins'
  | 'groups'

export type PatchbayGateState = 'open' | 'closed' | 'dynamic'

export interface PatchbayGroupMember {
  readonly name: string
  readonly status: PatchbayMemberStatus
}

/** A named check the group file defines (`[check.<name>]`). A field left out is one a template leaves for the
 *  operator; a member's start of that check is refused until it is set. */
export interface PatchbayGroupCheck {
  readonly name: string
  /** The checker box: a `[exec.ssh.endpoints.<name>]` name of runtime.toml. */
  readonly runner: string | null
  /** The harness bundle's content address in the operator config folder. */
  readonly harnessSha256: string | null
  readonly timeoutSec: number | null
  readonly argv: readonly string[]
  /** Every step name a failed verdict may name. */
  readonly steps: readonly string[]
}

export type PatchbayCheckRunCanceller = 'KEEPER' | 'OPERATOR'

/** How an ended run ended. Only PASSED, FAILED and STOPPED are verdicts. */
export type PatchbayCheckRunEnding =
  | 'PASSED'
  | 'FAILED'
  | 'STOPPED'
  | 'NO_VERDICT'
  | 'TIMED_OUT'
  | 'BOX_FAILED'
  | 'COMMAND_UNREACHED'
  | 'CANCELLED_BY_KEEPER'
  | 'CANCELLED_BY_OPERATOR'
  | 'INTERRUPTED'
  | 'RUN_RAISED'

/** A failure's steps beside the earlier failures of its chain: the runs of the same Task, definition and
 *  paths since they last passed. */
export type PatchbayCheckRunProgress =
  | 'FIRST'
  | 'SHRUNK'
  /** The run ended STOPPED for this. */
  | 'NOT_SHRINKING'
  /** The check run record did not read whole, so the server compared the steps with nothing. */
  | 'UNREAD'

export type PatchbayCheckRunStatus =
  /** `stopRequestedBy` is who asked the run to stop. It keeps running until its box stops it. */
  | { readonly kind: 'running'; readonly stopRequestedBy: PatchbayCheckRunCanceller | null }
  | {
      readonly kind: 'ended'
      readonly endedAt: number
      readonly ending: PatchbayCheckRunEnding
      /** The steps the command failed at. Empty unless the run ended FAILED, or STOPPED because they did not shrink. */
      readonly failedSteps: readonly string[]
      /** Null when `failedSteps` is empty. */
      readonly progress: PatchbayCheckRunProgress | null
      /** The sentence the Keeper that started the run read when it ended. Null when the reader may not read
       *  that Keeper. */
      readonly sentence: string | null
    }

export interface PatchbayCheckRun {
  readonly id: string
  readonly check: string
  readonly keeper: string
  readonly task: string
  readonly runner: string
  /** The submitted paths. Null when the reader may not read the Keeper that started the run. */
  readonly artifacts: readonly string[] | null
  readonly startedAt: number
  readonly timeoutSec: number
  readonly status: PatchbayCheckRunStatus
}

/** A group's runs as the server read them: every running run and the last ended run of each check, newest
 *  first. A server without a check service says so instead of listing no runs. `endVerified` is false when
 *  the server's startup could not confirm the record's last line, so the newest run may be missing. */
export type PatchbayCheckRuns =
  | {
    readonly kind: 'listing'
    readonly runs: readonly PatchbayCheckRun[]
    readonly unreadableRows: number
    readonly endVerified: boolean
  }
  | { readonly kind: 'unavailable'; readonly reason: string }

export interface PatchbayGroup {
  readonly id: string
  readonly name: string
  readonly description: string
  readonly instructions: string
  readonly goals: readonly string[]
  /** Identity service ids a member should be connected to (`[requires].identity` of the group file). Shown, never enforced. */
  readonly requiredIdentities: readonly string[]
  readonly members: readonly PatchbayGroupMember[]
  /** The group's 내보냄 jacks the server offers. A group the server did not send, as in a preview, offers none. */
  readonly outJacks: readonly PatchbayOutJack[]
  /** The group file's check definitions. A group the server did not send, as in a preview, has none. */
  readonly checks: readonly PatchbayGroupCheck[]
  /** Null for a group the server did not send, as in a preview: no server read its runs. */
  readonly checkRuns: PatchbayCheckRuns | null
}

export interface PatchbayRefusedFile {
  readonly idOrFile: string
  readonly reason: string
  readonly detail: string | null
}

/** A missing entry is conclusive only when the directory and this group's file could be read. */
export function groupFileUnread(refused: readonly PatchbayRefusedFile[], id: string): boolean {
  return refused.some(file => file.reason === 'dir_error' || file.idOrFile === id)
}

/** Why a guest's message opens no turn of a Keeper, by the patches as they stand now. */
export type PatchbayShutGuestPathReason = 'NOT_WIRED' | 'TURNED_OFF' | 'NOT_VOUCHED' | 'WRITER_FILTERED'

/** A Keeper that has Slack guests and answers none of them now. The server lists it to whoever may change its guests. */
export interface PatchbayShutGuestPath {
  readonly keeperName: string
  readonly reason: PatchbayShutGuestPathReason
  /** The patch that wires the path; null when none does. */
  readonly patchId: string | null
}

export interface PatchbayUnresolvedKeeper {
  readonly keeperName: string
  readonly groupRef: string
  readonly status: PatchbayUnresolvedStatus
  readonly detail: string | null
}

interface PatchbayUtilityFields {
  readonly id: string
  readonly gate: string | null
  readonly branches: readonly string[]
}

/** A model called by this patch. An omitted order follows the workspace's default. */
export interface PatchbayModelSeat {
  readonly order: string | null
  readonly instructions: string
  readonly webTools: boolean
  readonly maxOutputTokens: number | null
  readonly timeoutS: number | null
}

type PanelSeatBinding =
  | { readonly kind: 'PANEL_INPUT' | 'PANEL_OUTPUT'; readonly panelPreset: string }
  | { readonly kind: 'MODEL' | 'COMPARE'; readonly panelPreset: string; readonly modelSeat: PatchbayModelSeat }
  | { readonly kind: 'COLLECT'; readonly panelPreset: string; readonly minAnswered: number }

export type PatchbayUtility = PatchbayUtilityFields & ({ readonly kind: PatchbayControlKind } | PanelSeatBinding)

export const verdictBranch = { approved: 'ok', rejected: 'fix' } as const

export function verdictSwitch(id: string): PatchbayUtility {
  return { id, kind: 'SWITCH', gate: null,
    branches: [`${verdictBranch.approved}=verdict:approved`, `${verdictBranch.rejected}=verdict:rejected`] }
}

export type ModelUtility = Extract<PatchbayUtility, { readonly kind: 'MODEL' | 'COMPARE' }>
export type CollectUtility = Extract<PatchbayUtility, { readonly kind: 'COLLECT' }>
export type PanelStep = ModelUtility | CollectUtility

// The server reads these counts back through GraphQL Int.
const MAX_GRAPHQL_INT = 2_147_483_647

export function panelStepProblem(
  utility: PanelStep,
): { field: keyof PatchbayModelSeat | 'minAnswered'; reason: string } | null {
  if (utility.kind === 'COLLECT') {
    return Number.isInteger(utility.minAnswered) && utility.minAnswered > 0 && utility.minAnswered <= MAX_GRAPHQL_INT
      ? null
      : { field: 'minAnswered', reason: `최소 응답 수는 1부터 ${MAX_GRAPHQL_INT}까지의 정수로 적어 주세요.` }
  }
  const seat = utility.modelSeat
  if (isBlank(seat.instructions)) return { field: 'instructions', reason: '지시문을 적어 주세요.' }
  if (seat.maxOutputTokens !== null && (!Number.isInteger(seat.maxOutputTokens)
    || seat.maxOutputTokens < 1 || seat.maxOutputTokens > MAX_GRAPHQL_INT)) {
    return { field: 'maxOutputTokens', reason: `최대 출력 토큰 수는 1부터 ${MAX_GRAPHQL_INT}까지의 정수로 적어 주세요.` }
  }
  if (seat.timeoutS !== null && (!Number.isFinite(seat.timeoutS) || seat.timeoutS <= 0)) {
    return { field: 'timeoutS', reason: '답을 기다리는 시간은 0보다 길어야 합니다.' }
  }
  return null
}

export function isPanelSeat(utility: PatchbayUtility | undefined): utility is PatchbayUtilityFields & PanelSeatBinding {
  switch (utility?.kind) {
    case 'PANEL_INPUT':
    case 'MODEL':
    case 'COLLECT':
    case 'COMPARE':
    case 'PANEL_OUTPUT': return true
    case 'GATE':
    case 'SWITCH':
    case undefined: return false
  }
}

export function isModelUtility(utility: PatchbayUtility): utility is ModelUtility {
  return utility.kind === 'MODEL' || utility.kind === 'COMPARE'
}

/** Disabled drafts can contain just part of a model graph. Keep every existing jack when completing one. */
export function missingPanelBoundaries(preset: string, utilities: readonly PatchbayUtility[]) {
  return (['PANEL_INPUT', 'PANEL_OUTPUT'] as const).filter((kind) =>
    !utilities.some((u) => isPanelSeat(u) && u.kind === kind && u.panelPreset === preset))
}

/** A draft may have no boundaries yet. Removing its last utility would also
 * remove the external dock, so require confirmation for the whole flow. */
export function utilityRemoval(
  utility: PatchbayUtility,
  utilities: Iterable<PatchbayUtility>,
): 'module' | 'boundary' | 'last-step' {
  if (!isPanelSeat(utility)) return 'module'
  if (utility.kind === 'PANEL_INPUT' || utility.kind === 'PANEL_OUTPUT') return 'boundary'
  for (const other of utilities) {
    if (other.id !== utility.id && isPanelSeat(other) && other.panelPreset === utility.panelPreset) return 'module'
  }
  return 'last-step'
}

export interface PatchbayCable {
  readonly id: string
  readonly fromJack: string
  readonly toJack: string
  readonly wake: PatchbayWakeMode
  readonly whenFilter: string
  readonly excludeActor: boolean
  readonly gate: string | null
  /** The members of the group at `toJack` that the cable reaches, each named once. Null or absent means every
   *  member. The order says nothing. */
  readonly members?: readonly string[] | null
  /** The walk that reviews a connector answer before it is posted. Null or absent means the answer goes straight to
   *  the channel. */
  readonly review?: string | null
  /** The patch's judge of the tool calls the cable carries. Null or absent until one is chosen; the server saves no
   *  tool cable without one. */
  readonly judge?: string | null
  readonly lastSubjectKey?: string | null
  readonly lastFiredAt?: number | null
  /**
   * The server's answer for a saved cable: whether anything can ring its sending jack inside this
   * patch. Absent on a cable not saved yet.
   */
  readonly fromJackProduced?: boolean
  /**
   * The server's count of the rows this cable added that a Keeper's queue still holds. Null when the server
   * could not read the passage record, or a queue the cable added a row to. Absent on a cable not saved yet.
   */
  readonly waiting?: PatchbayCableWaiting | null
  /**
   * The running turns that took a row this cable added. Empty when no turn did, null when the server
   * could not tell, and absent on a cable not saved yet.
   */
  readonly turns?: readonly PatchbayCableTurn[] | null
  /**
   * The deliveries the cable did not make, as the passage record has them: one entry for each reason that has a
   * line. Null when the server could not read the record. Absent on a cable not saved yet.
   */
  readonly undelivered?: readonly PatchbayUndelivered[] | null
  /**
   * The half hours of the last day in which the cable delivered, oldest first. Empty when it delivered nothing,
   * null when the server could not read the record. Absent on a cable not saved yet.
   */
  readonly recentDeliveries?: readonly PatchbayDeliverySlot[] | null
}

export interface PatchbayDeliverySlot {
  /** Unix seconds: the start of a half hour, as in a Keeper's `recent_turns`. */
  readonly startsAt: number
  readonly deliveredCount: number
}

// A routing edit invalidates both a saved observation and a preview.
export function cableSignature(cable: PatchbayCable): string {
  const { id, fromJack, toJack, wake, whenFilter, excludeActor, gate, members, review, judge } = cable
  return JSON.stringify([
    id, fromJack, toJack, wake, whenFilter, excludeActor, gate, memberKey({ members }), review ?? null, judge ?? null,
  ])
}

/** The same text for the same members, however they are ordered. Null for every member. */
export function memberKey({ members }: Pick<PatchbayCable, 'members'>): string | null {
  return members ? JSON.stringify([...members].sort()) : null
}

/** Whether a cable into a group reaches the member of this name. */
export function reaches({ members }: Pick<PatchbayCable, 'members'>, name: string): boolean {
  return !members || members.includes(name)
}

/** Of a group's members, the ones a cable into the group reaches. */
export function reachedMembers<Member extends Pick<PatchbayGroupMember, 'name'>>(
  cable: Pick<PatchbayCable, 'members'>,
  members: readonly Member[],
): readonly Member[] {
  return members.filter(({ name }) => reaches(cable, name))
}

/** The cable with its other end at `toJack`. The members it names belong to one group, so they stay behind when
 *  that group does. */
export function repointed(cable: PatchbayCable, toJack: string): PatchbayCable {
  const moved = { ...cable, toJack }
  return cable.members && splitInJack(toJack)?.module !== splitInJack(cable.toJack)?.module
    ? { ...moved, members: null } : moved
}

export interface PatchbayUndelivered {
  readonly reason: CableUndeliveredReason
  /** Unix seconds: the newest line with this reason. */
  readonly lastAt: number
}

/** The rows a cable added to Keeper queues that a queue still holds. A row leaves when the turn that took it ends. */
export interface PatchbayCableWaiting {
  readonly rowCount: number
  /** Unix seconds: when the oldest of them was added. Null when none waits. */
  readonly oldestAt: number | null
}

/** A running turn that took a row a cable added. */
export interface PatchbayCableTurn {
  readonly keeperName: string
  /** Unix seconds. */
  readonly startedAt: number
}

/** A stage the operator pinned: one `[[bays]]` table of the patch TOML. */
export interface PatchbayBayPin {
  readonly bayId: string
  readonly title: string
  readonly modules: readonly string[]
}

export type PatchbayModuleKind =
  | 'KEEPER'
  | 'GROUP'
  | 'GOAL'
  | 'TASKS'
  | 'VERIFIER'
  | 'PANEL'
  | 'BOARD'
  | 'SCHEDULE'
  | 'ADDON'
  | 'TOOL'
  | 'UTILITY'
  | 'WALK'

/** How the server routes a cable between two cards: on to a later stage,
 *  between two cards of one stage, or back to an earlier stage. */
export type PatchbayCableGeometry = 'FORWARD' | 'INTRA_BAY' | 'FEEDBACK'

/** One module of the patch as one card: its address, and its place in a stage. */
export interface PatchbayPlacedModule {
  readonly address: string
  readonly kind: PatchbayModuleKind
  readonly slotIndex: number
}

/** One stage of the rack, left to right. `pinned` stages come from `[[bays]]`. */
export interface PatchbayStageBay {
  readonly index: number
  readonly bayId: string
  readonly title: string
  readonly pinned: boolean
  readonly modules: readonly PatchbayPlacedModule[]
}

/** Where a cable leaves and arrives: the stage and the slot of each card. */
export interface PatchbayRoutedCable {
  readonly cableId: string
  readonly geometry: PatchbayCableGeometry
  readonly fromBay: number
  readonly fromSlot: number
  readonly toBay: number
  readonly toSlot: number
}

export interface PatchbayRackLayout {
  readonly bays: readonly PatchbayStageBay[]
  readonly cables: readonly PatchbayRoutedCable[]
}

/** A walk the patch declares: one `[[walks]]` table. The host can run it;
 * this model carries no run state. */
export interface PatchbayWalk {
  readonly id: string
  /** The Operator Keeper whose persona and runtime the walk borrows. */
  readonly keeper: string
  /** Tool names, in the order declared. */
  readonly tools: readonly string[]
  /** The value of the walk's `memory` key as the server read it: `none` or `digest`. */
  readonly memory: string
  /** The id of the walk that reviews this walk's answers; `null` when it names none. */
  readonly review: string | null
  /** The host names of the sites its tools may open. Empty for a walk that opens none. */
  readonly sites: readonly string[]
  /** The model order it runs on, by name. Null is that of its Keeper. */
  readonly runtime: string | null
  readonly instructions: string
}

/** A model that judges tool calls for its patch. It is no Keeper: it reads its own instructions and the call. */
export interface PatchbayJudge {
  readonly id: string
  /** The model order it asks, by name. Null is the default order. */
  readonly order: string | null
  readonly instructions: string
}

export interface PatchbayOutsideTextRule {
  readonly keeper: string
  readonly writers: readonly string[]
  readonly ask: readonly string[]
}

/** The server evaluates both mutations for the current reader. A patch without a personal owner
 *  may be shared or require operator authority, as its document specifies. */
export interface PatchbayAccess {
  readonly editable: boolean
  readonly deletable: boolean
  readonly owner: { readonly id: string; readonly mine: boolean } | null
}

export function patchOwnerLabel(access: PatchbayAccess | undefined): string | null {
  const owner = access?.owner
  if (!owner) return null
  return owner.mine ? '내 패치' : `소유자 ${owner.id}`
}

export interface PatchbayPatch {
  readonly id: string
  /** Revision of a document read from the server. A local file has none. */
  readonly revision?: string
  readonly name: string
  readonly description: string
  readonly enabled: boolean
  readonly operatorAuthority: boolean
  /** Local drafts have no server decision yet. */
  readonly access?: PatchbayAccess
  readonly archetype?: LaneArchetype | null
  readonly cover?: string | null
  /** `[patch].mounted`: module addresses kept on the rack. Absent means none. */
  readonly mounted?: readonly string[]
  /** `[[bays]]`: the pinned stages as stored. Absent means none. */
  readonly bays?: readonly PatchbayBayPin[]
  /** The stages and cable routes the server worked out for the document it
   *  sent. It is not kept in step with edits made on this screen: an edited
   *  patch is laid out again by `viewDraft`. Absent on a patch the server has
   *  not laid out. */
  readonly layout?: PatchbayRackLayout
  /**
   * The deliveries that keep one another going with no Keeper choosing a step, when a cable of this patch is
   * among them: the server's answer for the document it sent, with the groups' members as they were then. A save
   * of that document is refused for it. Like `layout`, it is not kept in step with edits made on this screen.
   * Null when no cable of the patch is on such a loop. Absent on a patch the server has not answered for.
   */
  readonly selfRunningLoop?: readonly PatchbayLoopStep[] | null
  readonly toml: string
  readonly utilities: readonly PatchbayUtility[]
  /** `[[walks]]` as stored, in the order declared. */
  readonly walks: readonly PatchbayWalk[]
  /** `[[judges]]` as stored, in the order declared. Absent means none. */
  readonly judges?: readonly PatchbayJudge[]
  readonly outsideText?: readonly PatchbayOutsideTextRule[]
  /** Shared only by edits of this file, including across a return to Rack.
   *  The last accepted save advances the base. Observer reads never do. */
  readonly editBase?: { current: (Pick<PatchbayPatch, 'id' | 'revision'> & PatchAuthoritySource) | null }
  readonly clearedOutsideText?: boolean
  readonly clearedJudges?: boolean
  readonly cables: readonly PatchbayCable[]
}

/** One delivery of a self-running loop. It follows the end of the work the step before it started. */
export interface PatchbayLoopStep {
  /** The cable can belong to another patch that is on. */
  readonly patchId: string
  readonly cableId: string
  /** The Keeper whose turn the delivery opens. Null when it runs an Add-on action or a panel deliberation. */
  readonly keeperName: string | null
}

export interface PatchbayToolPort {
  readonly toolName: string
  readonly category: string
  readonly outPorts: readonly string[]
}

/** The two ways a tool call ends. They are the ports drawn for a tool the server's list does not name. */
export const TOOL_RESULT_PORTS: readonly string[] = ['succeeded', 'failed']
/** How the port of an Add-on's requests for a model's answer begins. The output's name follows. */
export const ADDON_REQUEST_PORT = 'exact:'

/** The jacks the Add-on's requests for a model's answer leave from. */
export const addonRequestPorts = (addon: PatchbayAddonPort) =>
  addon.outPorts.filter((port) => port.startsWith(ADDON_REQUEST_PORT))

export interface PatchbayAddonPort {
  readonly runId: string
  readonly installationId: string
  /** Only a declared installation has an address. Cables can outlive it. */
  readonly title?: string
  readonly enabled?: boolean
  readonly outputs: readonly string[]
  readonly actions: readonly string[]
  readonly inPorts: readonly string[]
  readonly outPorts: readonly string[]
  readonly outJacks: readonly PatchbayOutJack[]
}

/** One Goal ID field can be tested against one ID or a group's current set. */
export type SignalFilter = Exclude<ParsedFilterKind, 'any' | 'custom' | 'group_goals'>

export function signalFieldForFilter(kind: SignalFilter | 'group_goals'): SignalFilter {
  return kind === 'group_goals' ? 'goal' : kind
}

export interface SignalFields {
  readonly canNameActor: boolean
  readonly filters: readonly SignalFilter[]
  /** A named tool or goal remains fixed even across utility connections. */
  readonly tools?: readonly string[]
  readonly goals?: readonly string[]
}

export type LocalOutput =
  | 'PANEL_ALL' | 'PANEL_SETTLED' | 'PANEL_DEGRADED'
  | 'WALK_ANSWERED' | 'WALK_BLOCKED' | 'WALK_FAILED'

/** The full workspace query includes the signal fields. A shelf listing
 * only needs the address and availability. Missing fields mean unknown. */
export interface PatchbayOutJack {
  readonly jack: string
  readonly produced: boolean
  readonly signalCases?: readonly SignalFields[]
  readonly exampleInput?: PlanExample['context'] | null
}

export interface PatchbayGoalThroughput {
  readonly linkedGoalIds: readonly string[]
}

/** A patch the server ships as a starting point. It is not a stored patch:
 *  opening one makes an unsaved patch under a free id. Its module names are
 *  role seats, and it ships switched off. */
/** A group a folder template carries, as saving it would store it. */
export interface PatchbayTemplateGroup {
  readonly id: string
  readonly name: string
  readonly description: string
  readonly instructions: string
  readonly goals: readonly string[]
  readonly requiredIdentities: readonly string[]
  /** The checks the group file defines, in file order. A template leaves out
   *  the runner and the harness: the operator chooses them after applying. */
  readonly checks: readonly PatchbayGroupCheck[]
}

/** The template menu's sections, in the order the menu shows them. */
export type PatchbayTemplateCategory = 'starter' | 'tools_addons' | 'operations' | 'pipeline'

/** Where a template's Lane Add-on outputs come from when it is applied: `chosen_installation` takes
 *  them from one running installation the operator chooses, and the rack shows the template read-only. */
export type PatchbayTemplateOutputBinding = 'chosen_installation'

/** The card a folder template carries in card.toml for the template menu. */
export interface PatchbayTemplateCard {
  /** The template's place in the menu, smaller first. Cards with the same order go by template id. */
  readonly order: number
  readonly category: PatchbayTemplateCategory
  readonly shortLabel: string
  readonly summary: string
  readonly outputBinding: PatchbayTemplateOutputBinding | null
}

export interface PatchbayTemplate {
  readonly templateId: string
  readonly patch: PatchbayPatch
  /** Empty for a template that is a patch alone. */
  readonly groups: readonly PatchbayTemplateGroup[]
  /** Null for a template that is a patch alone. The menu lists it with the server's other templates. */
  readonly card: PatchbayTemplateCard | null
}

/** What a `[[walks]]` table may hold, as the server's walk laws list it. */
export interface PatchbayWalkVocabulary {
  /** Every name a walk's `tools` may hold. */
  readonly tools: readonly string[]
  /** Those of `tools` that open only the walk's `sites`, and need at least one. */
  readonly siteTools: readonly string[]
  /** Every value a walk's `memory` may take. */
  readonly memories: readonly string[]
  /** The Keepers a walk may borrow: the Operator Keepers. Empty for a caller who is not an operator. */
  readonly hostKeepers: readonly string[]
}

export interface PatchbaySnapshot {
  readonly groups: readonly PatchbayGroup[]
  readonly refusedGroups: readonly PatchbayRefusedFile[]
  readonly unresolvedKeepers: readonly PatchbayUnresolvedKeeper[]
  readonly patches: readonly PatchbayPatch[]
  readonly refusedPatches: readonly PatchbayRefusedFile[]
  readonly shutGuestPaths: readonly PatchbayShutGuestPath[]
  /** The templates the server ships. */
  readonly templates: readonly PatchbayTemplate[]
  /** Template files the server could not read. */
  readonly refusedTemplates: readonly PatchbayRefusedFile[]
  readonly availableTools: readonly PatchbayToolPort[]
  readonly availableAddons: readonly PatchbayAddonPort[]
  /** Every out jack the server offers on this rack, with whether something rings it. */
  readonly outJacks: readonly PatchbayOutJack[]
  readonly localSignals?: ReadonlyMap<LocalOutput, readonly SignalFields[]>
  readonly configuredKeeperNames?: readonly string[]
  readonly outsideTextPolicy?: {
    readonly readable: boolean
    readonly problems: readonly string[]
    readonly writers: readonly string[]
    readonly effects: readonly string[]
  }
  readonly walkVocabulary?: PatchbayWalkVocabulary
  readonly aiCoverAvailable?: boolean
  readonly goalThroughput: PatchbayGoalThroughput
  /** Why the server could not read the passage record the cables' last passes and queued rows come from; null when it read it. */
  readonly passageReadError: string | null
  /** The Keepers whose queue the server could not read: a row a cable added to one may wait without a count. */
  readonly passageUnreadQueues: readonly string[]
  /** Unix seconds: the oldest line the passage record holds. Null when it holds none, or was not read. */
  readonly passageOldestAt: number | null
  /** The passage record's lines the server could not read; no count includes them. Null when it did not read it. */
  readonly passageUnreadableLines: number | null
}

export type ParsedOutPort =
  | { readonly kind: 'all' }
  | { readonly kind: 'board_event'; readonly event: 'post_published' | 'comment_published' | 'upvoted' }
  | { readonly kind: 'goal_event'; readonly event: GoalPhase | 'phase_changed' | 'criterion_reviewed' | 'measured' }
  | { readonly kind: 'task_submitted' }
  | { readonly kind: 'task_created' }
  | { readonly kind: 'task_claimed' | 'task_started' | 'task_done' | 'task_cancelled' }
  | { readonly kind: 'verdict_approved' }
  | { readonly kind: 'verdict_rejected' }
  | { readonly kind: 'verdict_stopped' }
  | { readonly kind: 'turn_closed' }
  | { readonly kind: 'approval_requested' }
  | { readonly kind: 'approval_approved' }
  | { readonly kind: 'approval_rejected' }
  | { readonly kind: 'check_passed' | 'check_failed' | 'check_stopped' | 'check_invalid' }
  | { readonly kind: 'group_all_idle' }
  | { readonly kind: 'panel_settled' | 'panel_degraded' }
  | { readonly kind: 'utility_fire' }
  | { readonly kind: 'switch_branch'; readonly branch: string }
  | { readonly kind: 'tool_called' }
  | { readonly kind: 'tool_succeeded' }
  | { readonly kind: 'tool_failed' }
  | { readonly kind: 'schedule_tick' }
  | { readonly kind: 'addon_output'; readonly outputId: string }
  /** The add-on asks for an answer to this exact output. */
  | { readonly kind: 'addon_exact'; readonly outputId: string }
  | { readonly kind: 'addon_action_completed'; readonly actionId: string }
  | { readonly kind: 'walk_answered' | 'walk_blocked' | 'walk_failed' }
  /** A message reached the Keeper through a connector. */
  | { readonly kind: 'connector_message' }
  /** A channel turn produced an answer, subject to the configured review. */
  | { readonly kind: 'connector_answer' }
  /** Someone else's channel post called the owner of the Keeper's Slack app. */
  | { readonly kind: 'owner_mention' }
  /** The Keeper's tool call reached the Gate and has not run. */
  | { readonly kind: 'tool_input' }

export type ParsedInPort =
  | { readonly kind: 'keeper_inbox' }
  | { readonly kind: 'group_dispatch_one' }
  | { readonly kind: 'group_route_owner' }
  | { readonly kind: 'group_broadcast' }
  | { readonly kind: 'group_quorum'; readonly required: number }
  | { readonly kind: 'utility_trigger' }
  | { readonly kind: 'panel_deliberate' }
  | { readonly kind: 'addon_refresh' }
  | { readonly kind: 'addon_act'; readonly actionId: string }
  | { readonly kind: 'walk_run' }
  /** A channel message starts a Keeper turn. */
  | { readonly kind: 'connector_turn' }
  /** The Keeper's answer returns to the originating conversation. */
  | { readonly kind: 'connector_reply' }
  /** The Keeper's tool call runs. */
  | { readonly kind: 'tool_run' }

export interface ParsedOutJack {
  readonly raw: string
  readonly owner: ParsedModuleAddr
  /** The port as the jack writes it, for `shortPortLabel`. */
  readonly portName: string
  readonly port: ParsedOutPort
}

export interface ParsedInJack {
  readonly raw: string
  readonly target: ParsedModuleAddr
  readonly portName: string
  readonly port: ParsedInPort
}

export type JackRejectReason =
  | 'invalid_from_jack'
  | 'invalid_to_jack'
  | 'output_only_target'
  | 'incompatible_module_port'
  | 'invalid_quorum'
  | 'undeclared_utility'
  | 'undeclared_panel'
  | 'input_already_connected'
  | 'undeclared_switch_branch'
  | 'duplicate_cable'
  | 'combinational_cycle'
  | 'turnless_addon_cycle'
  | 'incompatible_payload_ref'
  | 'operator_authority_required'

export type JackCompatibility =
  | { readonly ok: true }
  | { readonly ok: false; readonly reason: JackRejectReason }

export const DOMAIN_SOURCES: readonly {
  readonly source: PatchbayDomainSource
  readonly ports: readonly string[]
}[] = [
  { source: 'tasks', ports: ['task_submitted', 'task_created', 'task_claimed', 'task_started', 'task_done', 'task_cancelled', 'all'] },
  { source: 'verifier', ports: ['verdict_approved', 'verdict_rejected', 'verdict_stopped'] },
  { source: 'board', ports: ['all'] },
]

// Editor order and labels live here. Relay checks both directions of
// the mapping against its generated enum at the transport boundary.
export const WAKE_OPTIONS = [
  { mode: 'NOW', label: '즉시 깨움', toml: 'now' },
  { mode: 'STEER', label: '진행 중인 턴에 알림', toml: 'steer' },
  { mode: 'AT_TICK', label: '주기마다 모아서', toml: 'at_tick' },
  { mode: 'CARRY', label: '다음 턴에 동봉', toml: 'carry' },
] as const

export function isGoalSource(owner: ParsedModuleAddr): boolean {
  return owner.kind === 'goal' || (owner.kind === 'domain' && owner.source === 'goals')
}

export function parseOutJack(raw: string): ParsedOutJack | null {
  const parts = splitOutJack(raw)
  if (parts === null) return null
  const owner = parseModuleAddr(parts.module)
  if (owner === null) return null
  const port = parseOutPort(owner, parts.port)
  return port === null ? null : { raw, owner, portName: parts.port, port }
}

function parseOutPort(owner: ParsedModuleAddr, name: string): ParsedOutPort | null {
  if (isGoalSource(owner)) {
    if (name === 'all') return { kind: 'all' }
    if (name === 'phase_changed' || name === 'criterion_reviewed' || name === 'measured') {
      return { kind: 'goal_event', event: name }
    }
    const phase = GOAL_PHASE_OPTIONS.find((option) => option.value === name)
    return phase ? { kind: 'goal_event', event: phase.phase } : null
  }

  if (owner.kind === 'panel') {
    switch (name) {
      case 'all': return { kind: 'all' }
      case panelPorts.settled: return { kind: 'panel_settled' }
      case panelPorts.degraded: return { kind: 'panel_degraded' }
      default: return null
    }
  }
  if (owner.kind === 'tool') {
    switch (name) {
      case 'all':
        return { kind: 'all' }
      case 'called':
        return { kind: 'tool_called' }
      case 'succeeded':
        return { kind: 'tool_succeeded' }
      case 'failed':
        return { kind: 'tool_failed' }
      default:
        return null
    }
  }

  if (owner.kind === 'schedule') {
    switch (name) {
      case 'all':
        return { kind: 'all' }
      case 'tick':
        return { kind: 'schedule_tick' }
      default:
        return null
    }
  }

  if (owner.kind === 'walk') {
    switch (name) {
      case 'answered':
        return { kind: 'walk_answered' }
      case 'blocked':
        return { kind: 'walk_blocked' }
      case 'failed':
        return { kind: 'walk_failed' }
      default:
        return null
    }
  }

  if (owner.kind === 'addon') {
    if (name === 'all') return { kind: 'all' }
    if (name.startsWith('action_completed:')) {
      const actionId = name.slice('action_completed:'.length)
      return isBlank(actionId) ? null : { kind: 'addon_action_completed', actionId }
    }
    if (name.startsWith(ADDON_REQUEST_PORT)) {
      const outputId = name.slice(ADDON_REQUEST_PORT.length)
      return isBlank(outputId) ? null : { kind: 'addon_exact', outputId }
    }
    return { kind: 'addon_output', outputId: name }
  }

  if (owner.kind === 'utility') {
    if (name === 'fire') return { kind: 'utility_fire' }
    if (name.startsWith('branch:')) {
      const branch = name.slice('branch:'.length)
      return isBlank(branch) ? null : { kind: 'switch_branch', branch }
    }
    return null
  }

  if (owner.kind === 'domain') {
    if (name === 'all') return { kind: 'all' }
    switch (owner.source) {
      case 'tasks':
        switch (name) {
          case 'task_submitted':
          case 'task_created':
          case 'task_claimed':
          case 'task_started':
          case 'task_done':
          case 'task_cancelled':
            return { kind: name }
          default:
            return null
        }
      case 'verifier':
        if (name === 'verdict_approved') return { kind: 'verdict_approved' }
        if (name === 'verdict_rejected') return { kind: 'verdict_rejected' }
        if (name === 'verdict_stopped') return { kind: 'verdict_stopped' }
        return null
      case 'board':
        return name === 'post_published' || name === 'comment_published' || name === 'upvoted'
          ? { kind: 'board_event', event: name }
          : null
      case 'goals':
        return null
    }
  }

  switch (name) {
    case 'all':
      return { kind: 'all' }
    case 'task_submitted':
      return { kind: 'task_submitted' }
    case 'task_created':
      return { kind: 'task_created' }
    case 'verdict_approved':
      return { kind: 'verdict_approved' }
    case 'verdict_rejected':
      return { kind: 'verdict_rejected' }
    case 'verdict_stopped':
      return { kind: 'verdict_stopped' }
    case 'turn_closed':
      return { kind: 'turn_closed' }
    case 'approval_requested':
      return { kind: 'approval_requested' }
    case 'approval_approved':
      return { kind: 'approval_approved' }
    case 'approval_rejected':
      return { kind: 'approval_rejected' }
    case 'check_passed':
    case 'check_failed':
    case 'check_stopped':
    case 'check_invalid':
      return { kind: name }
    case 'all_idle':
      return owner.kind === 'group'
        ? { kind: 'group_all_idle' }
        : null
    case 'connector_message':
    case 'connector_answer':
    case 'owner_mention':
    case 'tool_input':
      return owner.kind === 'keeper' ? { kind: name } : null
    default:
      return null
  }
}

export function parseInJack(raw: string): ParsedInJack | null {
  const parts = splitInJack(raw)
  if (parts === null) return null
  const target = parseModuleAddr(parts.module)
  if (target === null) return null
  const port = parseInPort(target, parts.port)
  return port === null ? null : { raw, target, portName: parts.port, port }
}

function parseInPort(target: ParsedModuleAddr, name: string): ParsedInPort | null {
  if (target.kind === 'tool' || target.kind === 'domain' || target.kind === 'goal' || target.kind === 'schedule') {
    return null
  }

  if (target.kind === 'panel') {
    return name === panelPorts.input ? { kind: 'panel_deliberate' } : null
  }

  if (target.kind === 'walk') {
    return name === 'run' ? { kind: 'walk_run' } : null
  }

  if (name === 'inbox') return { kind: 'keeper_inbox' }
  if (name === 'connector_turn' || name === 'connector_reply' || name === 'tool_run') {
    return target.kind === 'keeper' ? { kind: name } : null
  }
  if (name === 'dispatch_one') return { kind: 'group_dispatch_one' }
  if (name === 'route_owner') return { kind: 'group_route_owner' }
  if (name === 'broadcast') return { kind: 'group_broadcast' }
  if (name.startsWith('quorum:')) {
    const numRaw = name.slice('quorum:'.length)
    if (!/^-?\d+$/.test(numRaw)) return null
    const required = Number.parseInt(numRaw, 10)
    return { kind: 'group_quorum', required }
  }
  if (name === 'trigger') return { kind: 'utility_trigger' }
  if (name === 'refresh') return { kind: 'addon_refresh' }
  if (name.startsWith('act:')) {
    const actionId = name.slice('act:'.length)
    return isBlank(actionId) ? null : { kind: 'addon_act', actionId }
  }
  return null
}

/** A port the module no longer offers still counts when removing the module. */
export function cableTouches(cable: Pick<PatchbayCable, 'fromJack' | 'toJack'>, addresses: ReadonlySet<string>): boolean {
  const from = splitOutJack(cable.fromJack)
  const to = splitInJack(cable.toJack)
  return (from !== null && addresses.has(from.module)) || (to !== null && addresses.has(to.module))
}

/**
 * null means the output is not known to name an actor. A fresh wire may skip the
 * sender only when the event can actually identify one. Default to skipping
 * them for a single group seat, unless the operator has chosen otherwise.
 */
export function actorExclusion(fields: SignalFields | null, toJack: string | null, chosen: boolean | null): boolean | null {
  if (!fields?.canNameActor) return null
  if (chosen !== null) return chosen
  const port = toJack === null ? null : parseInJack(toJack)?.port.kind
  return port === 'group_dispatch_one' || port === 'group_route_owner'
}

/** The cable a person gets by plugging two jacks together, before they change anything on it. */
export function newCable(
  existing: readonly PatchbayCable[],
  fromJack: string,
  toJack: string,
  settings?: { readonly fields: SignalFields | null; readonly excludeActor?: boolean | null },
): PatchbayCable {
  return {
    id: nextUniqueSlug('cable', existing.map((c) => c.id)),
    fromJack,
    toJack,
    wake: 'NOW',
    whenFilter: bringsOwnerMentions({ fromJack }) ? NO_CHANNEL_YET : 'any',
    excludeActor: actorExclusion(settings?.fields ?? null, toJack, settings?.excludeActor ?? null) ?? false,
    gate: null,
    lastSubjectKey: null,
    lastFiredAt: null,
  }
}

/** Only a Keeper or a group interprets wake timing. The wire and the
 * editor use this same decision. */
export function cableDelivery(cable: Pick<PatchbayCable, 'toJack'>):
  | { kind: 'keeper' }
  | { kind: 'port'; label: string }
  | null {
  const jack = parseInJack(cable.toJack)
  if (jack === null) return null
  switch (jack.port.kind) {
    case 'keeper_inbox':
    case 'group_dispatch_one':
    case 'group_route_owner':
    case 'group_broadcast':
    case 'group_quorum':
      return { kind: 'keeper' }
    case 'utility_trigger': return { kind: 'port', label: '신호 입력' }
    case 'panel_deliberate': return { kind: 'port', label: shortPortLabel(panelPorts.input) }
    case 'addon_refresh': return { kind: 'port', label: shortPortLabel('refresh') }
    case 'addon_act': return { kind: 'port', label: '실행 요청' }
    case 'walk_run': return { kind: 'port', label: portLabelOn('walk', 'run') }
    case 'connector_turn': return { kind: 'port', label: shortPortLabel('connector_turn') }
    case 'connector_reply': return { kind: 'port', label: shortPortLabel('connector_reply') }
    case 'tool_run': return { kind: 'port', label: shortPortLabel('tool_run') }
  }
}

/**
 * Whether an event from this port can point at a stored record. A deliberation reads the record
 * its event points at, so a panel takes no cable from a port that can point at none
 * (`Patchbay_first_class.produced_ref_kinds`, `required_refs_of_in_port`). The server checks the
 * rest of a cable's references when it saves the patch.
 */
function carriesPayloadRef(port: ParsedOutPort): boolean {
  switch (port.kind) {
    case 'group_all_idle':
    // A block or a failure stored no answer, and a connector or tool cable carries no stored record.
    case 'walk_blocked':
    case 'walk_failed':
    case 'connector_message':
    case 'connector_answer':
    case 'owner_mention':
    case 'tool_input':
      return false
    case 'walk_answered':
    case 'board_event':
    case 'goal_event':
    case 'task_submitted':
    case 'task_created':
    case 'task_claimed':
    case 'task_started':
    case 'task_done':
    case 'task_cancelled':
    case 'approval_requested':
    case 'approval_approved':
    case 'approval_rejected':
    case 'verdict_approved':
    case 'verdict_rejected':
    case 'verdict_stopped':
    case 'check_passed':
    case 'check_failed':
    case 'check_stopped':
    case 'check_invalid':
    case 'panel_settled':
    case 'panel_degraded':
    case 'addon_output':
    case 'addon_exact':
    case 'schedule_tick':
    case 'turn_closed':
    case 'all':
    case 'utility_fire':
    case 'switch_branch':
    case 'tool_called':
    case 'tool_succeeded':
    case 'tool_failed':
    case 'addon_action_completed':
      return true
  }
}

export function parseSwitchBranchNames(utility: PatchbayUtility): readonly string[] {
  return utility.branches.flatMap((entry) => {
    const eq = entry.indexOf('=')
    if (eq <= 0) return []
    const name = entry.slice(0, eq).trim()
    return name.length > 0 ? [name] : []
  })
}

export function parseSwitchBranches(utility: PatchbayUtility): readonly { readonly name: string; readonly filter: string }[] {
  return utility.branches.flatMap((entry) => {
    const eq = entry.indexOf('=')
    if (eq <= 0) return []
    const name = entry.slice(0, eq).trim()
    const filter = entry.slice(eq + 1).trim()
    return name.length > 0 ? [{ name, filter: filter || 'any' }] : []
  })
}

interface TurnlessNode {
  readonly kind: 'utility' | 'addon' | 'panel' | 'walk'
  readonly key: string
}

const CANDIDATE_PATCH_SCOPE = 'c'

function peerPatchScope(patchId: string): string {
  return `p:${patchId}`
}

function turnlessNodeOf(addr: ParsedModuleAddr, scope: string): TurnlessNode | null {
  switch (addr.kind) {
    case 'utility':
      // Scope utilities per patch with length-prefix so candidate and peer IDs
      // never collide with each other or with shared add-on vertices.
      return { kind: 'utility', key: `u:${scope.length}:${scope}:${addr.id}` }
    case 'panel':
      return { kind: 'panel', key: `f:${scope.length}:${scope}:${addr.id}` }
    case 'walk':
      // A walk is the patch's own, as a utility is, and runs without a Keeper turn.
      return { kind: 'walk', key: `w:${scope.length}:${scope}:${addr.id}` }
    case 'addon':
      // Add-ons are shared across enabled peer patches; length-prefix runId.
      return { kind: 'addon', key: `a:${addr.runId.length}:${addr.runId}:${addr.installationId}` }
    case 'keeper':
    case 'group':
    case 'goal':
    case 'tool':
    case 'schedule':
    case 'domain':
      return null
  }
}

function reachableFrom(
  startKey: string,
  adj: ReadonlyMap<string, readonly string[]>,
  stopAt?: string,
): Set<string> {
  const visited = new Set<string>()
  const stack: string[] = [startKey]
  while (stack.length > 0) {
    const cur = stack.pop()!
    if (visited.has(cur)) continue
    visited.add(cur)
    if (cur === stopAt) break
    for (const next of adj.get(cur) ?? []) {
      if (!visited.has(next)) stack.push(next)
    }
  }
  return visited
}

function canReach(startKey: string, targetKey: string, adj: ReadonlyMap<string, readonly string[]>) {
  return reachableFrom(startKey, adj, targetKey).has(targetKey)
}

function pushAdjEdge(adj: Map<string, string[]>, fromKey: string, toKey: string): void {
  const list = adj.get(fromKey) ?? []
  list.push(toKey)
  adj.set(fromKey, list)
}

/** Isolate each flow and its internal cables. A connected path and a
 * collector's directly wired responses answer separate questions. */
export function panelWirings(
  utilities: readonly PatchbayUtility[],
  cables: readonly PatchbayCable[],
) {
  type Group = {
    seats: Array<PatchbayUtilityFields & PanelSeatBinding>
    inside: PatchbayCable[]
    edges: Map<string, string[]>
    reverse: Map<string, string[]>
  }
  const groups = new Map<string, Group>()
  const owner = new Map<string, Group>()
  for (const seat of utilities) {
    if (!isPanelSeat(seat)) continue
    const group: Group = groups.get(seat.panelPreset) ?? { seats: [], inside: [], edges: new Map(), reverse: new Map() }
    group.seats.push(seat)
    groups.set(seat.panelPreset, group)
    owner.set(seat.id, group)
  }
  if (!groups.size) return []
  for (const cable of cables) {
    const from = parseOutJack(cable.fromJack)
    const to = parseInJack(cable.toJack)
    if (from?.owner.kind !== 'utility' || from.port.kind !== 'utility_fire'
      || to?.target.kind !== 'utility' || to.port.kind !== 'utility_trigger') continue
    const group = owner.get(from.owner.id)
    if (!group || owner.get(to.target.id) !== group) continue
    group.inside.push(cable)
    pushAdjEdge(group.edges, from.owner.id, to.target.id)
    pushAdjEdge(group.reverse, to.target.id, from.owner.id)
  }
  return Array.from(groups, ([preset, { seats, inside, edges, reverse }]) => {
    const input = seats.find(s => s.kind === 'PANEL_INPUT')
    const output = seats.find(s => s.kind === 'PANEL_OUTPUT')
    const onPath = new Set<string>()
    if (input && output) {
      const contributing = reachableFrom(output.id, reverse)
      for (const id of reachableFrom(input.id, edges)) if (contributing.has(id)) onPath.add(id)
    }
    // The last declared call need not be the one feeding the output. A
    // disconnected or ambiguous draft has no single result to advertise.
    const upstream = output && reverse.get(output.id)
    const source = upstream?.length === 1 ? seats.find(step => step.id === upstream[0]) : undefined
    const terminal = source && onPath.has(source.id) && (isModelUtility(source) || source.kind === 'COLLECT')
      ? source : null
    return { preset, seats, inside, input, output, onPath, terminal }
  })
}

/** Only direct model and comparison outputs count towards this collector's minimum. */
export function collectionInputs(
  collector: CollectUtility,
  utilities: readonly PatchbayUtility[],
  cables: readonly PatchbayCable[],
): { answers: string[]; original: boolean } {
  const target = inJack(moduleAddrKey({ kind: 'utility', id: collector.id }), 'trigger')
  const byJack = new Map(utilities.filter(isPanelSeat)
    .filter((u) => u.panelPreset === collector.panelPreset)
    .map((u): [string, typeof u] => [outJack(moduleAddrKey({ kind: 'utility', id: u.id }), 'fire'), u]))
  const answers = new Set<string>()
  let original = false
  for (const cable of cables) {
    if (cable.toJack !== target) continue
    const source = byJack.get(cable.fromJack)
    if (!source) continue
    if (source.kind === 'PANEL_INPUT') original = true
    if (isModelUtility(source)) answers.add(source.id)
  }
  return { answers: [...answers], original }
}

function addScopedTurnlessEdges(
  cables: readonly PatchbayCable[],
  scope: string,
  allAdj: Map<string, string[]>,
  utilAdj: Map<string, string[]> | null,
): void {
  for (const cable of cables) {
    const src = parseOutJack(cable.fromJack)
    const dst = parseInJack(cable.toJack)
    if (src === null || dst === null) continue
    const srcNode = turnlessNodeOf(src.owner, scope)
    const dstNode = turnlessNodeOf(dst.target, scope)
    if (srcNode === null || dstNode === null) continue
    pushAdjEdge(allAdj, srcNode.key, dstNode.key)
    if (utilAdj !== null && srcNode.kind === 'utility' && dstNode.kind === 'utility') {
      pushAdjEdge(utilAdj, srcNode.key, dstNode.key)
    }
  }
}

function detectTurnlessCycle(
  fromAddr: ParsedModuleAddr,
  toAddr: ParsedModuleAddr,
  existingCables: readonly PatchbayCable[],
  peerEnabledPatches: readonly PatchbayPatch[] = [],
): 'combinational_cycle' | 'turnless_addon_cycle' | null {
  const fromNode = turnlessNodeOf(fromAddr, CANDIDATE_PATCH_SCOPE)
  const toNode = turnlessNodeOf(toAddr, CANDIDATE_PATCH_SCOPE)
  if (fromNode === null || toNode === null) return null

  const crossesSharedModule = fromNode.kind !== 'utility' || toNode.kind !== 'utility'
  if (fromNode.key === toNode.key) {
    return crossesSharedModule ? 'turnless_addon_cycle' : 'combinational_cycle'
  }

  const allAdj = new Map<string, string[]>()
  const utilAdj = crossesSharedModule ? null : new Map<string, string[]>()
  addScopedTurnlessEdges(existingCables, CANDIDATE_PATCH_SCOPE, allAdj, utilAdj)
  for (const peer of peerEnabledPatches) {
    if (!peer.enabled) continue
    addScopedTurnlessEdges(peer.cables, peerPatchScope(peer.id), allAdj, null)
  }

  if (utilAdj !== null && canReach(toNode.key, fromNode.key, utilAdj)) {
    return 'combinational_cycle'
  }
  if (canReach(toNode.key, fromNode.key, allAdj)) {
    return 'turnless_addon_cycle'
  }
  return null
}

export type PatchAuthoritySource = Pick<PatchbayPatch, 'operatorAuthority' | 'cables'>
  & Partial<Pick<PatchbayPatch, 'access' | 'utilities' | 'walks' | 'judges' | 'outsideText'>>

/** As the server's `Patchbay_toml.needs_operator_authority`: a walk, a judge, a model graph, or a cable into a port
 *  that acts for a Keeper or an Add-on. A connector path is written as
 *  an operator's unless the patch belongs to a person: the server then asks whether the Keeper is theirs. Posts that
 *  call an app's owner reach a Keeper through an operator's patch only, and so do a Keeper's tool calls their judge. */
export function patchRequiresOperatorAuthority(patch: PatchAuthoritySource): boolean {
  return patch.operatorAuthority || patch.utilities?.some(isPanelSeat) === true
    || (patch.outsideText?.length ?? 0) > 0
    || (patch.walks !== undefined && patch.walks.length > 0)
    || (patch.judges?.length ?? 0) > 0
    || patch.cables.some((cable) => {
      if (bringsOwnerMentions(cable) || judgesToolCalls(cable) || declaresGuestList(cable.whenFilter)) return true
      const port = parseInJack(cable.toJack)?.port
      if (port === undefined) return false
      return inPortNeedsOperatorAuthority(port.kind) || (isConnectorInPort(port) && patch.access?.owner == null)
    })
}

/** A jack of a Keeper's connector path. */
export function isConnectorOutPort(port: ParsedOutPort): boolean {
  return port.kind === 'connector_message' || port.kind === 'connector_answer'
}

export function isConnectorInPort(port: ParsedInPort): boolean {
  return port.kind === 'connector_turn' || port.kind === 'connector_reply'
}

/** Patchbay_signal limits guest lists to the message → turn direction.
 * Patchbay_walks requires a single Keeper for the enabled path. */
function matchConnector(from: ParsedOutJack, to: ParsedInJack) {
  if (from.owner.kind !== 'keeper' || to.target.kind !== 'keeper' || from.owner.name !== to.target.name) return null
  if (from.port.kind === 'connector_message' && to.port.kind === 'connector_turn') {
    return { kind: 'message' as const, keeper: from.owner.name }
  }
  if (from.port.kind === 'connector_answer' && to.port.kind === 'connector_reply') {
    return { kind: 'answer' as const, keeper: from.owner.name }
  }
  return null
}

export function connectorRoute(cable: Pick<PatchbayCable, 'fromJack' | 'toJack'>) {
  const from = parseOutJack(cable.fromJack)
  const to = parseInJack(cable.toJack)
  return from && to ? matchConnector(from, to) : null
}

export function hasGuestMentions(cable: Pick<PatchbayCable, 'fromJack' | 'toJack' | 'whenFilter'>): boolean {
  return connectorRoute(cable)?.kind === 'message' && declaresGuestList(cable.whenFilter)
}

/** Both directions carry the original message writer, including the Keeper's answer. */
export function carriesConnector(cable: Pick<PatchbayCable, 'fromJack' | 'toJack'>): boolean {
  const from = parseOutJack(cable.fromJack)
  const to = parseInJack(cable.toJack)
  return (from !== null && isConnectorOutPort(from.port)) || (to !== null && isConnectorInPort(to.port))
}

/** A cable that brings the Keeper the channel posts that call its app's owner. */
export function bringsOwnerMentions(cable: Pick<PatchbayCable, 'fromJack'>): boolean {
  return parseOutJack(cable.fromJack)?.port.kind === 'owner_mention'
}

/** A cable that takes a Keeper's tool calls to their judge before they run. */
export function judgesToolCalls(cable: Pick<PatchbayCable, 'fromJack' | 'toJack'>): boolean {
  return parseOutJack(cable.fromJack)?.port.kind === 'tool_input' || parseInJack(cable.toJack)?.port.kind === 'tool_run'
}

/** As `Patchbay_first_class.requires_operator_authority_in_port`: these ports act for a Keeper or an Add-on. */
function inPortNeedsOperatorAuthority(kind: ParsedInPort['kind']): boolean {
  return kind === 'addon_act' || kind === 'panel_deliberate' || kind === 'walk_run' || kind === 'tool_run'
}

export interface ConnectJackOptions {
  readonly isAdmin?: boolean
  readonly owned?: boolean
  readonly peerEnabledPatches?: readonly PatchbayPatch[]
}

/** Accepted sources for each internal input, as in Panel_seat_graph.accepts. */
const modelInputs: Readonly<Record<PanelUtilityKind, readonly PanelUtilityKind[]>> = {
  PANEL_INPUT: [],
  MODEL: ['PANEL_INPUT', 'MODEL', 'COLLECT', 'COMPARE'],
  COLLECT: ['PANEL_INPUT', 'MODEL', 'COMPARE'],
  COMPARE: ['COLLECT'],
  PANEL_OUTPUT: ['MODEL', 'COLLECT', 'COMPARE'],
}

/**
 * Pure closed-sum jack compatibility checker mirroring `Patchbay_signal.validate_graph`,
 * `Patchbay_first_class.validate_turnless_cycles`, and `Patchbay_toml.authorize_write`.
 *
 * It rejects 0-delay utility loops and turnless `addon:` / `utility:` cycles (including
 * across enabled peer patches via shared `addon:` vertices). It does not reject a cycle
 * through a Keeper or a group (`keeper:`, `group:`): whether that cycle runs by itself
 * depends on the groups' members, and the server answers that when it saves the patch
 * (`PatchbayPatch.selfRunningLoop`). Connecting to `addon:...in.act:<action>` requires
 * operator authority (`isAdmin`).
 *
 * A cable is drawn without a `when` filter, so this check reads none. The server checks
 * a cable's filter when it reads or saves the patch (`validate_filter_refs`,
 * `validate_tool_filter`).
 */
export function canConnectJacks(
  fromJack: string,
  toJack: string,
  utilities: readonly PatchbayUtility[] = [],
  existingCables: readonly PatchbayCable[] = [],
  options?: ConnectJackOptions,
): JackCompatibility {
  const from = parseOutJack(fromJack)
  if (from === null) {
    return { ok: false, reason: 'invalid_from_jack' }
  }

  const toParts = splitInJack(toJack)
  const rawTarget = toParts === null ? null : parseModuleAddr(toParts.module)
  if (rawTarget === null) {
    return { ok: false, reason: 'invalid_to_jack' }
  }
  if (rawTarget.kind === 'tool' || rawTarget.kind === 'domain' || rawTarget.kind === 'goal' || rawTarget.kind === 'schedule') {
    return { ok: false, reason: 'output_only_target' }
  }

  const to = parseInJack(toJack)
  if (to === null) {
    return { ok: false, reason: 'invalid_to_jack' }
  }
  if (isConnectorOutPort(from.port) || isConnectorInPort(to.port)) {
    if (!matchConnector(from, to)) {
      return { ok: false, reason: 'incompatible_module_port' }
    }
    // The server verifies that an owned patch and its Keeper have the same owner.
    if (options?.isAdmin === false && !options.owned) return { ok: false, reason: 'operator_authority_required' }
  }
  if (from.port.kind === 'owner_mention') {
    if (to.port.kind !== 'keeper_inbox' || from.owner.kind !== 'keeper' || to.target.kind !== 'keeper'
      || from.owner.name !== to.target.name) return { ok: false, reason: 'incompatible_module_port' }
    if (options?.isAdmin === false) return { ok: false, reason: 'operator_authority_required' }
  }
  if (from.port.kind === 'tool_input' || to.port.kind === 'tool_run') {
    if (from.port.kind !== 'tool_input' || to.port.kind !== 'tool_run' || from.owner.kind !== 'keeper'
      || to.target.kind !== 'keeper' || from.owner.name !== to.target.name) {
      return { ok: false, reason: 'incompatible_module_port' }
    }
    if (options?.isAdmin === false) return { ok: false, reason: 'operator_authority_required' }
  }
  if (from.owner.kind === 'schedule' && (to.target.kind !== 'keeper' || to.port.kind !== 'keeper_inbox')) {
    return { ok: false, reason: 'incompatible_module_port' }
  }

  const utilById = new Map(utilities.map((u) => [u.id, u]))

  for (const address of [from.owner, to.target]) {
    if (address.kind === 'panel' && !utilities.some((u) => isPanelSeat(u) && u.panelPreset === address.id)) {
      return { ok: false, reason: 'undeclared_panel' }
    }
  }
  const sourceSeat = from.owner.kind === 'utility' ? utilById.get(from.owner.id) : undefined
  const targetSeat = to.target.kind === 'utility' ? utilById.get(to.target.id) : undefined
  if (isPanelSeat(sourceSeat) || isPanelSeat(targetSeat)) {
    if (options?.isAdmin === false) return { ok: false, reason: 'operator_authority_required' }
    if (!isPanelSeat(sourceSeat) || !isPanelSeat(targetSeat) || sourceSeat.panelPreset !== targetSeat.panelPreset
      || sourceSeat.id === targetSeat.id) return { ok: false, reason: 'incompatible_module_port' }
    const target = targetSeat.kind
    if (!modelInputs[target].includes(sourceSeat.kind)) return { ok: false, reason: 'incompatible_module_port' }
    if (target !== 'COLLECT' && existingCables.some((c) => c.toJack === toJack && c.fromJack !== fromJack)) {
      return { ok: false, reason: 'input_already_connected' }
    }
  }

  if (from.owner.kind === 'utility') {
    const util = utilById.get(from.owner.id)
    if (util === undefined) return { ok: false, reason: 'undeclared_utility' }
    if (util.kind === 'SWITCH') {
      if (from.port.kind !== 'switch_branch') {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      if (!parseSwitchBranchNames(util).includes(from.port.branch)) {
        return { ok: false, reason: 'undeclared_switch_branch' }
      }
    } else if (from.port.kind !== 'utility_fire') {
      return { ok: false, reason: 'incompatible_module_port' }
    }
  }

  switch (to.target.kind) {
    case 'panel':
      if (options?.isAdmin === false) return { ok: false, reason: 'operator_authority_required' }
      if (!carriesPayloadRef(from.port)) return { ok: false, reason: 'incompatible_payload_ref' }
      break
    case 'keeper':
      if (!isConnectorInPort(to.port) && to.port.kind !== 'keeper_inbox' && to.port.kind !== 'tool_run') {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      break
    case 'walk':
      if (options?.isAdmin === false) return { ok: false, reason: 'operator_authority_required' }
      // A walk reads the record its event points at.
      if (!carriesPayloadRef(from.port)) {
        return { ok: false, reason: 'incompatible_payload_ref' }
      }
      break
    case 'group':
      if (to.port.kind === 'group_quorum') {
        if (!Number.isSafeInteger(to.port.required) || to.port.required < 1) {
          return { ok: false, reason: 'invalid_quorum' }
        }
      } else if (
        to.port.kind !== 'group_dispatch_one'
        && to.port.kind !== 'group_route_owner'
        && to.port.kind !== 'group_broadcast'
      ) {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      break
    case 'addon':
      if (to.port.kind !== 'addon_refresh' && to.port.kind !== 'addon_act') {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      if (to.port.kind === 'addon_act' && options?.isAdmin === false) {
        return { ok: false, reason: 'operator_authority_required' }
      }
      break
    case 'utility': {
      const util = utilById.get(to.target.id)
      if (util === undefined) return { ok: false, reason: 'undeclared_utility' }
      if (to.port.kind !== 'utility_trigger') {
        return { ok: false, reason: 'incompatible_module_port' }
      }
      break
    }
    case 'tool':
    case 'domain':
    case 'goal':
    case 'schedule':
      return { ok: false, reason: 'output_only_target' }
  }

  // The dock draws these before the writer or effect is chosen. Only the
  // server sees every enabled patch and can reject overlapping selections.
  const hasInputFilter = isConnectorOutPort(from.port) || from.port.kind === 'tool_input'
  if (!hasInputFilter && existingCables.some((c) => c.fromJack === fromJack && c.toJack === toJack)) {
    return { ok: false, reason: 'duplicate_cable' }
  }

  const cycleReason = detectTurnlessCycle(
    from.owner,
    to.target,
    existingCables,
    options?.peerEnabledPatches ?? [],
  )
  if (cycleReason !== null) {
    return { ok: false, reason: cycleReason }
  }

  return { ok: true }
}

export function rejectReasonCode(reason: JackRejectReason): string {
  switch (reason) {
    case 'invalid_from_jack':
      return '잘못된 내보냄 잭'
    case 'invalid_to_jack':
      return '잘못된 받음 잭'
    case 'output_only_target':
      return '출력 전용 모듈'
    case 'incompatible_module_port':
      return '잭 형식 불일치'
    case 'invalid_quorum':
      return '합동 인원 1명 이상'
    case 'undeclared_utility':
      return '미등록 제어 모듈'
    case 'undeclared_panel':
      return '이 패치에 없는 모델 흐름'
    case 'input_already_connected':
      return '입력은 하나만 연결 가능'
    case 'undeclared_switch_branch':
      return '미등록 분기'
    case 'duplicate_cable':
      return '이미 연결됨'
    case 'combinational_cycle':
      return '즉시 순환 금지'
    case 'turnless_addon_cycle':
      return 'Add-on·walk 즉시 순환 금지'
    case 'incompatible_payload_ref':
      return '참조 데이터 불일치'
    case 'operator_authority_required':
      return '운영자 전용 액션'
  }
}

export function classifyCableSignal(
  cable: Pick<PatchbayCable, 'fromJack' | 'toJack' | 'gate'>,
  utilities: readonly PatchbayUtility[] = [],
): PatchbaySignalKind {
  const from = parseOutJack(cable.fromJack)
  const to = parseInJack(cable.toJack)

  const utilById = new Map(utilities.map((u) => [u.id, u]))
  if (
    (cable.gate !== null && cable.gate.trim().length > 0)
    || (to?.target.kind === 'utility' && utilById.get(to.target.id)?.kind === 'GATE')
    || (from?.owner.kind === 'utility' && utilById.get(from.owner.id)?.kind === 'GATE')
  ) {
    return 'gate'
  }
  if (from?.owner.kind === 'tool') return 'tool'
  if (from?.owner.kind === 'addon' || to?.target.kind === 'addon') return 'addon'
  return 'trigger'
}

export interface GateEvalContext {
  readonly groups: readonly PatchbayGroup[]
  readonly goalPhases?: ReadonlyMap<string, string>
  /** Event previews have no approval receipt. */
  readonly approvalClear?: PatchbayGateState
}

export function evaluateGateState(raw: string | null, ctx: GateEvalContext): PatchbayGateState {
  const gate = parseGate(raw)
  return gate === null ? 'dynamic' : gateState(gate, ctx)
}

function gateState(gate: Gate, ctx: GateEvalContext): PatchbayGateState {
  switch (gate.kind) {
    case 'const':
      return gate.open ? 'open' : 'closed'
    case 'approval_clear':
      return ctx.approvalClear ?? 'open'
    case 'not': {
      const inner = gateState(gate.gate, ctx)
      if (inner === 'dynamic') return 'dynamic'
      return inner === 'open' ? 'closed' : 'open'
    }
    case 'all': {
      const states = gate.gates.map((item) => gateState(item, ctx))
      if (states.includes('closed')) return 'closed'
      return states.includes('dynamic') ? 'dynamic' : 'open'
    }
    case 'group_has_idle': {
      const group = ctx.groups.find((g) => g.id === gate.groupId)
      if (group === undefined) return 'dynamic'
      return group.members.some((m) => m.status === 'IDLE') ? 'open' : 'closed'
    }
    case 'goal_phase': {
      const actual = ctx.goalPhases?.get(gate.goalId)
      if (actual === undefined) return 'dynamic'
      return actual.toLowerCase() === gate.phase.toLowerCase() ? 'open' : 'closed'
    }
  }
}

export function wakeOptionsFor(cable: Pick<PatchbayCable, 'fromJack' | 'toJack'>): readonly WakeOption[] {
  // The host delivers such a post at once.
  if (bringsOwnerMentions(cable)) return WAKE_OPTIONS.filter(option => option.mode === 'NOW')
  const from = parseOutJack(cable.fromJack)
  const to = parseInJack(cable.toJack)
  if (from?.owner.kind === 'addon' && from.port.kind === 'addon_output'
      && to?.target.kind === 'keeper' && to.port.kind === 'keeper_inbox') return WAKE_OPTIONS
  return WAKE_OPTIONS.filter(option => option.mode !== 'STEER')
}

function wakeOption(mode: PatchbayWakeMode): WakeOption {
  const option = WAKE_OPTIONS.find(entry => entry.mode === mode)
  if (!option) throw new Error(`Unknown PatchbayWakeMode: ${mode}`)
  return option
}

export function wakeModeText(mode: PatchbayWakeMode): string {
  return wakeOption(mode).label
}

export function wakeModeToToml(mode: PatchbayWakeMode): Lowercase<PatchbayWakeMode> {
  return wakeOption(mode).toml
}

export function quoteTomlString(value: string): string {
  let out = '"'
  for (let i = 0; i < value.length; i += 1) {
    const ch = value[i]!
    const code = ch.charCodeAt(0)
    switch (ch) {
      case '\\':
        out += '\\\\'
        break
      case '"':
        out += '\\"'
        break
      case '\b':
        out += '\\b'
        break
      case '\t':
        out += '\\t'
        break
      case '\n':
        out += '\\n'
        break
      case '\f':
        out += '\\f'
        break
      case '\r':
        out += '\\r'
        break
      default:
        if (code < 0x20 || code === 0x7f) {
          out += `\\u${code.toString(16).padStart(4, '0')}`
        } else {
          out += ch
        }
    }
  }
  return `${out}"`
}

function renderTomlStringArray(items: readonly string[]): string {
  return `[${items.map(quoteTomlString).join(', ')}]`
}

/**
 * Render canonical TOML 1.0 accepted by `Patchbay_toml.parse_toml ~id`.
 *
 * Invariants preserved:
 * - Never emits `id` inside `[patch]` (id comes from filename / mutation arg).
 * - Forces `operator_authority = true` whenever any cable targets `addon:...in.act:<action>`.
 * - Emits strictly allowed keys per utility kind (`gate` -> `gate`, `switch` -> `branches`).
 */
export function renderPatchToml(patch: PatchbayPatch): string {
  // The server refuses a save that leaves out the rules or the judges it has stored, unless the text says they are
  // none. A deliberate removal belongs to the same revision as the whole save.
  const base = patch.editBase?.current
  const stored = base?.id === patch.id && base.revision ? base : null
  const cleared = [
    ...(patch.clearedOutsideText && patch.outsideText?.length === 0 && (stored?.outsideText?.length ?? 0) > 0
      ? ['outside_text = []'] : []),
    ...(patch.clearedJudges && patch.judges?.length === 0 && (stored?.judges?.length ?? 0) > 0 ? ['judges = []'] : []),
  ]
  const effectiveAuthority = patchRequiresOperatorAuthority(patch)
  const archetype = patch.archetype ?? null
  const cover = patch.cover ?? null
  const lines: string[] = [
    ...(cleared.length > 0 ? [...cleared, ''] : []),
    '[patch]',
    `name = ${quoteTomlString(patch.name.trim() || patch.id)}`,
    `description = ${quoteTomlString(patch.description)}`,
    `enabled = ${patch.enabled ? 'true' : 'false'}`,
    `operator_authority = ${effectiveAuthority ? 'true' : 'false'}`,
  ]
  if (archetype !== null) {
    lines.push(`archetype = ${quoteTomlString(archetype)}`)
  }
  if (cover !== null) {
    lines.push(`cover = ${quoteTomlString(cover)}`)
  }
  // The editor draws neither yet, so it writes back what it read: a save that
  // left them out would drop the cards and pinned stages from the file.
  const mounted = patch.mounted ?? []
  if (mounted.length > 0) {
    lines.push(`mounted = ${renderTomlStringArray(mounted)}`)
  }
  for (const bay of patch.bays ?? []) {
    lines.push('')
    lines.push('[[bays]]')
    lines.push(`id = ${quoteTomlString(bay.bayId)}`)
    lines.push(`title = ${quoteTomlString(bay.title)}`)
    lines.push(`modules = ${renderTomlStringArray(bay.modules)}`)
  }

  for (const util of patch.utilities) {
    lines.push('')
    lines.push('[[utilities]]')
    lines.push(`id = ${quoteTomlString(util.id)}`)
    switch (util.kind) {
      case 'GATE':
        lines.push('kind = "gate"')
        lines.push(`gate = ${quoteTomlString(util.gate?.trim() || 'true')}`)
        break
      case 'PANEL_INPUT':
      case 'MODEL':
      case 'COLLECT':
      case 'COMPARE':
      case 'PANEL_OUTPUT':
        lines.push(`kind = ${quoteTomlString(util.kind.toLowerCase())}`)
        lines.push(`preset = ${quoteTomlString(util.panelPreset)}`)
        if (util.kind === 'COLLECT') lines.push(`min_answered = ${util.minAnswered}`)
        if (isModelUtility(util)) {
          const { order, instructions, webTools, maxOutputTokens, timeoutS } = util.modelSeat
          if (order !== null) lines.push(`order = ${quoteTomlString(order)}`)
          lines.push(`instructions = ${quoteTomlString(instructions)}`, `web_tools = ${webTools}`)
          if (maxOutputTokens !== null) lines.push(`max_output_tokens = ${maxOutputTokens}`)
          if (timeoutS !== null) {
            // A large whole number of seconds still has to read back as a float, outside TOML's integer range.
            const seconds = Number.isInteger(timeoutS) && !Number.isSafeInteger(timeoutS) ? timeoutS.toExponential() : timeoutS
            lines.push(`timeout_s = ${seconds}`)
          }
        }
        break
      case 'SWITCH':
        lines.push('kind = "switch"')
        lines.push(`branches = ${renderTomlStringArray(util.branches)}`)
        break
    }
  }

  for (const rule of patch.outsideText ?? []) {
    lines.push('', '[[outside_text]]')
    lines.push(`keeper = ${quoteTomlString(rule.keeper)}`)
    lines.push(`writers = ${renderTomlStringArray(rule.writers)}`)
    lines.push(`ask = ${renderTomlStringArray(rule.ask)}`)
  }

  // Every walk is written, one the editor did not touch too: a save that left
  // one out would drop it from the file.
  for (const walk of patch.walks) {
    lines.push('')
    lines.push('[[walks]]')
    lines.push(`id = ${quoteTomlString(walk.id)}`)
    lines.push(`keeper = ${quoteTomlString(walk.keeper)}`)
    lines.push(`tools = ${renderTomlStringArray(walk.tools)}`)
    lines.push(`memory = ${quoteTomlString(walk.memory)}`)
    // A walk saved without this line is no longer reviewed.
    if (walk.review !== null) lines.push(`review = ${quoteTomlString(walk.review)}`)
    if (walk.sites.length > 0) lines.push(`sites = ${renderTomlStringArray(walk.sites)}`)
    if (walk.runtime !== null) lines.push(`runtime = ${quoteTomlString(walk.runtime)}`)
    lines.push(`instructions = ${quoteTomlString(walk.instructions)}`)
  }

  for (const judge of patch.judges ?? []) {
    lines.push('', '[[judges]]')
    lines.push(`id = ${quoteTomlString(judge.id)}`)
    if (judge.order !== null) lines.push(`order = ${quoteTomlString(judge.order)}`)
    lines.push(`instructions = ${quoteTomlString(judge.instructions)}`)
  }

  for (const cable of patch.cables) {
    lines.push('')
    lines.push('[[cables]]')
    lines.push(`id = ${quoteTomlString(cable.id)}`)
    lines.push(`from = ${quoteTomlString(cable.fromJack)}`)
    lines.push(`to = ${quoteTomlString(cable.toJack)}`)
    lines.push(`wake = ${quoteTomlString(wakeModeToToml(cable.wake))}`)
    const when = cable.whenFilter.trim()
    lines.push(`when = ${quoteTomlString(carriesConnector(cable) ? when : when || 'any')}`)
    lines.push(`exclude_actor = ${cable.excludeActor ? 'true' : 'false'}`)
    if (cable.members) lines.push(`members = ${renderTomlStringArray(cable.members)}`)
    // A connector answer cable says who reviews it, "" for no one; the server refuses one that does not say. A tool
    // cable with no judge yet writes "" too, and the server's refusal says what is missing. A name left on any
    // other cable is written too, so the server refuses it instead of the save dropping it.
    const reviewer = cable.review ?? null
    const judge = cable.judge ?? null
    const sends = parseOutJack(cable.fromJack)?.port.kind
    if (reviewer !== null || sends === 'connector_answer') lines.push(`review = ${quoteTomlString(reviewer ?? '')}`)
    if (judge !== null || sends === 'tool_input') lines.push(`judge = ${quoteTomlString(judge ?? '')}`)
    if (cable.gate !== null && cable.gate.trim().length > 0) {
      lines.push(`gate = ${quoteTomlString(cable.gate.trim())}`)
    }
  }

  lines.push('')
  return lines.join('\n')
}

/**
 * Removes a utility with everything that names it: its cables, and its card in
 * `mounted` and in the pinned bays. The server refuses a patch that places a
 * utility it does not declare, and a pinned bay must keep at least one module,
 * so a bay left with none is removed too.
 */
export function removeUtilityFromPatch(patch: PatchbayPatch, utilityId: string): PatchbayPatch {
  const removed = patch.utilities.find((u) => u.id === utilityId)
  if (removed === undefined || utilityRemoval(removed, patch.utilities) !== 'module') return patch
  return withoutModules(patch, new Set([moduleAddrKey({ kind: 'utility', id: utilityId })]))
}

/** A panel has an external dock and a utility for each seat inside it. */
export function panelModuleKeys(patch: PatchbayPatch, preset: string): ReadonlySet<string> {
  const keys = new Set<string>()
  for (const seat of patch.utilities) {
    if (isPanelSeat(seat) && seat.panelPreset === preset) keys.add(moduleAddrKey({ kind: 'utility', id: seat.id }))
  }
  if (keys.size > 0) keys.add(moduleAddrKey({ kind: 'panel', id: preset }))
  return keys
}

export function removePanelFromPatch(patch: PatchbayPatch, preset: string): PatchbayPatch {
  const addresses = panelModuleKeys(patch, preset)
  return addresses.size === 0 ? patch : withoutModules(patch, addresses)
}

/**
 * Removes a walk as `removeUtilityFromPatch` removes a utility. A walk or a connector answer cable that names it as
 * its reviewer keeps the name: the walk's form, or the cable's strip, says the patch no longer declares it, and
 * the operator chooses what reviews it. Dropping the name would send the Keeper's answers unchecked.
 */
export function removeWalkFromPatch(patch: PatchbayPatch, walkId: string): PatchbayPatch {
  return withoutModules(patch, new Set([moduleAddrKey({ kind: 'walk', id: walkId })]))
}

function withoutModules(patch: PatchbayPatch, addresses: ReadonlySet<string>): PatchbayPatch {
  const keep = (address: string) => !addresses.has(address)
  return {
    ...patch,
    utilities: patch.utilities.filter((u) => keep(moduleAddrKey({ kind: 'utility', id: u.id }))),
    walks: patch.walks.filter((w) => keep(moduleAddrKey({ kind: 'walk', id: w.id }))),
    cables: patch.cables.filter((c) => !cableTouches(c, addresses)),
    mounted: (patch.mounted ?? []).filter(keep),
    bays: (patch.bays ?? [])
      .map((bay) => ({ ...bay, modules: bay.modules.filter(keep) }))
      .filter((bay) => bay.modules.length > 0),
  }
}

export function extractJackModuleKey(jack: string): string | null {
  const out = parseOutJack(jack)
  if (out !== null) return moduleAddrKey(out.owner)
  const inp = parseInJack(jack)
  if (inp !== null) return moduleAddrKey(inp.target)
  return null
}

/** Explicit Goal filters take precedence over the goals of either endpoint.
 * An empty selection is distinct from a cable with no Goal filter. */
export function cableGoalFilters(
  patch: PatchbayPatch, byGroup: ReadonlyMap<string, readonly string[]>,
  refused: readonly PatchbayRefusedFile[],
): ReadonlyMap<PatchbayCable, readonly FilterGoal[]> {
  const targets = (raw: string): readonly FilterGoal[] | undefined => {
    const filter = parseFilterExpr(raw)
    if (filter.kind === 'goal') return [filter.value]
    if (filter.kind === 'group_goals') {
      if (groupFileUnread(refused, filter.value)) return [unreadGroupGoals]
      return byGroup.get(filter.value) ?? []
    }
    return undefined
  }
  const branches = new Map<string, readonly FilterGoal[]>()
  for (const utility of patch.utilities) {
    if (utility.kind !== 'SWITCH') continue
    const address = moduleAddrKey({ kind: 'utility', id: utility.id })
    for (const branch of parseSwitchBranches(utility)) {
      const goals = targets(branch.filter)
      if (goals) branches.set(outJack(address, `branch:${branch.name}`), goals)
    }
  }
  const selections = new Map<PatchbayCable, readonly FilterGoal[]>()
  for (const cable of patch.cables) {
    const branch = branches.get(cable.fromJack)
    const filter = targets(cable.whenFilter)
    if (!branch && !filter) continue
    const source = parseOutJack(cable.fromJack)?.owner
    if (source?.kind === 'goal') {
      const possible = filter?.includes(source.id) || filter?.includes(unreadGroupGoals)
      selections.set(cable, possible ? [source.id] : [])
    } else if (branch && filter) {
      // A Task can point at several Goals and satisfy two different conditions.
      selections.set(cable, branch.length && filter.length ? [...branch, ...filter] : [])
    } else {
      selections.set(cable, branch ?? filter ?? [])
    }
  }
  return selections
}

/** Filter visible cables & highlighted module addresses when focusing a single Goal. */
export function filterPatchByGoal(
  patch: PatchbayPatch | null,
  groups: readonly PatchbayGroup[],
  goalId: string | null,
  refused: readonly PatchbayRefusedFile[] = [],
): {
  readonly activeGroupIds: ReadonlySet<string>
  readonly activeModuleKeys: ReadonlySet<string> | null
  readonly visibleCables: readonly PatchbayCable[]
} {
  if (goalId === null) {
    return {
      activeGroupIds: new Set(groups.map((g) => g.id)),
      activeModuleKeys: null,
      visibleCables: patch?.cables ?? [],
    }
  }

  const groupIds = new Set<string>()
  const moduleKeys = new Set<string>()
  for (const g of groups) {
    if (g.goals.includes(goalId)) {
      groupIds.add(g.id)
      moduleKeys.add(moduleAddrKey({ kind: 'group', id: g.id }))
      for (const m of g.members) moduleKeys.add(moduleAddrKey({ kind: 'keeper', name: m.name }))
    }
  }

  const cables = patch?.cables ?? []
  const goalKey = moduleAddrKey({ kind: 'goal', id: goalId })
  const selections = patch && cableGoalFilters(patch, new Map(groups.map(g => [g.id, g.goals])), refused)
  // A deferred match stays visible down its own utility path. It does not
  // establish membership, or make the recipient's other cables relevant.
  const uncertain = selections && refused.length ? followCableGoals(cables, selections) : null
  // Fixed-point expansion across cables connected to matching groups/goal filters.
  let changed = true
  while (changed) {
    changed = false
    for (const cable of cables) {
      const selected = selections?.get(cable)
      if (selected && !selected.includes(goalId)) continue
      const srcKey = extractJackModuleKey(cable.fromJack)
      const dstKey = extractJackModuleKey(cable.toJack)
      const touchesGoal =
        srcKey === goalKey
        || selected !== undefined
        || gateLeaves(cable.gate).some((leaf) => leaf.kind === 'goal_phase' && leaf.goalId === goalId)
        || (srcKey !== null && moduleKeys.has(srcKey))
        || (dstKey !== null && moduleKeys.has(dstKey))
      if (!touchesGoal) continue
      if (srcKey !== null && !moduleKeys.has(srcKey)) {
        moduleKeys.add(srcKey)
        changed = true
      }
      if (dstKey !== null && !moduleKeys.has(dstKey)) {
        moduleKeys.add(dstKey)
        changed = true
      }
    }
  }

  const visibleCables = cables.filter((cable) => {
    const selected = selections?.get(cable)
    if (uncertain?.get(cable)?.includes(unreadGroupGoals)) return true
    if (selected) return selected.includes(goalId)
    const srcKey = extractJackModuleKey(cable.fromJack)
    const dstKey = extractJackModuleKey(cable.toJack)
    return (
      (srcKey !== null && moduleKeys.has(srcKey))
      || (dstKey !== null && moduleKeys.has(dstKey))
    )
  })

  return { activeGroupIds: groupIds, activeModuleKeys: moduleKeys, visibleCables }
}

/** Preview and opening must use the same free id, including the seed for a generated cover. */
export function templateDraftId(template: PatchbayTemplate, takenIds: Iterable<string>): string {
  const taken = [...takenIds]
  return taken.includes(template.templateId) ? nextUniqueSlug(template.templateId, taken) : template.templateId
}

/**
 * The unsaved patch a template opens as: the template's own document under
 * an id no patch holds, switched off. The template's id is kept when it is
 * free. A template names role seats, so the patch stays off until the reader
 * has put modules in them and turns it on. The layout and the stored text
 * belong to the template's document and are left behind.
 */
export function patchFromTemplate(template: PatchbayTemplate, takenIds: Iterable<string>): PatchbayPatch {
  const id = templateDraftId(template, takenIds)
  const { layout: _layout, ...document } = template.patch
  const opened: PatchbayPatch = { ...document, id, enabled: false }
  return { ...opened, toml: renderPatchToml(opened) }
}

export function nextUniqueSlug(prefix: string, existing: Iterable<string>): string {
  const taken = new Set(existing)
  const cleanPrefix = prefix
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'item'
  for (let n = 1; ; n += 1) {
    const suffix = `-${n}`
    const stem = cleanPrefix.slice(0, PATCH_SLUG_MAX_LEN - suffix.length).replace(/-+$/, '')
    const candidate = stem + suffix
    if (!taken.has(candidate)) return candidate
  }
}

/** The id for a new patch whose own id `takenId` turned out to be used: the
 *  next free number under the same name. An id that ends in a number keeps
 *  its name and takes the next number (`patch-1` becomes `patch-2`); any other
 *  id gets a number (`release` becomes `release-1`). */
export function nextFreePatchId(takenId: string, existing: Iterable<string>): string {
  const cut = takenId.lastIndexOf('-')
  const tail = cut > 0 ? takenId.slice(cut + 1) : ''
  const numbered = tail !== '' && [...tail].every((ch) => ch >= '0' && ch <= '9')
  const name = numbered ? takenId.slice(0, cut) : takenId
  return nextUniqueSlug(name, [...existing, takenId])
}

function humanTokenLabel(token: string): string {
  switch (token) {
    case 'build':
      return '빌드'
    case 'qa':
      return 'QA'
    case 'docs':
      return '문서'
    case 'review':
      return '리뷰'
    case 'ci':
      return 'CI'
    case 'proof':
      return '교열'
    case 'layout':
      return '조판'
    case 'phrase':
      return '프레이즈'
    case 'edit':
      return '편집'
    case 'ok':
      return '승인'
    case 'fix':
      return '수정'
    case 'bounce':
      return '바운스'
    case 'remix':
      return '리믹스'
    case 'summary':
      return '요약'
    case 'impl':
      return '구현'
    case 'verify':
      return '검증'
    case 'recheck':
      return '재점검'
    case 'alert':
      return '경보'
    case 'audit':
      return '감사'
    default:
      return token
  }
}

export function utilityKindLabel(kind: PatchbayUtilityKind): string {
  switch (kind) {
    case 'PANEL_INPUT': return '원문 입력'
    case 'MODEL': return '모델 호출'
    case 'COLLECT': return '응답 수집'
    case 'COMPARE': return '응답 비교'
    case 'PANEL_OUTPUT': return '결과 출력'
    case 'GATE':
      return '통과 조건'
    case 'SWITCH':
      return '판정 분기'
  }
}

export function domainSourceLabel(source: PatchbayDomainSource): string {
  switch (source) {
    case 'tasks':
      return '작업'
    case 'goals':
      return '목표'
    case 'verifier':
      return '검증'
    case 'board':
      return 'Board'
  }
}

export function humanFilterLabel(filter: string, channelNames?: ChannelNames): string {
  const { kind, value } = parseFilterExpr(filter)
  switch (kind) {
    case 'any': return '모든 신호'
    case 'verdict_approved': return '승인 판정만'
    case 'verdict_rejected': return '반려 판정만'
    case 'goal': return value ? `목표 ${value} 범위` : filter
    case 'group_goals': return `${value} 그룹이 참조하는 목표`
    case 'tool': return value ? `도구 ${value}만` : filter
    case 'custom':
      if (isEffectFilter(filter)) return effectFilterLabel(filter)
      return isChannelFilter(filter) ? channelFilterLabel(filter, channelNames) : writerFilterLabel(filter, channelNames)
    default: return referenceLabels[kind]
  }
}

/** Pass the signal only if no approval is pending when it arrives. */
export const APPROVAL_CLEAR_LABEL = '승인 대기 없을 때'

/** Test for an idle member before picking a recipient. */
export const GROUP_HAS_IDLE_LABEL = '그룹에 쉬는 Keeper 있을 때'

export function humanGateLabel(
  raw: string | null,
  groupNameById?: ReadonlyMap<string, string>,
): string {
  const gate = parseGate(raw)
  return gate === null ? (raw ?? '').trim() : gateLabel(gate, groupNameById)
}

function gateLabel(gate: Gate, groupNameById?: ReadonlyMap<string, string>): string {
  switch (gate.kind) {
    case 'const':
      return gate.open ? '항상 통과' : '항상 차단'
    case 'approval_clear':
      return APPROVAL_CLEAR_LABEL
    case 'group_has_idle':
      return `${groupNameById?.get(gate.groupId) ?? gate.groupId}에 쉬는 Keeper 있을 때`
    case 'goal_phase':
      return `목표 ${gate.goalId}가 ${goalPhaseLabelKo(gate.phase)} 단계일 때`
    case 'not':
      return `제외: ${gateLabel(gate.gate, groupNameById)}`
    case 'all':
      return gateText(gate)
  }
}

export function shortPortLabel(port: string): string {
  switch (port) {
    case 'post_published': return '게시글 발행'
    case 'comment_published': return '댓글 발행'
    case 'upvoted': return '추천'
    case panelPorts.input: return '심의 요청'
    case panelPorts.settled: return '심의 완료'
    case panelPorts.degraded: return '심의 미완료'
    case 'task_submitted':
      return '작업 제출'
    case 'task_created':
      return '작업 생성'
    case 'task_claimed':
      return '작업 배정'
    case 'task_started':
      return '작업 시작'
    case 'task_done':
      return '작업 완료'
    case 'task_cancelled':
      return '작업 취소'
    case 'verdict_approved':
      return '검증 승인'
    case 'verdict_rejected':
      return '검증 반려'
    case 'verdict_stopped':
      return '결함이 줄지 않은 반려'
    case 'turn_closed':
      return '턴 종료'
    case 'tick':
      return '예약 시각 도래'
    case 'approval_requested':
      return '도구 승인 요청'
    case 'approval_approved':
      return '도구 승인 허용'
    case 'approval_rejected':
      return '도구 승인 거절'
    case 'check_passed':
      return '검사 통과'
    case 'check_failed':
      return '검사 실패'
    case 'check_stopped':
      return '검사 멈춤'
    case 'check_invalid':
      return '검사 판정 없음'
    case 'all_idle':
      return '전원 대기'
    case 'all':
      return '모든 이벤트'
    case 'fire':
      return '통과'
    case 'called':
      return '실행'
    case 'succeeded':
      return '성공'
    case 'failed':
      return '실패'
    case 'inbox':
      return '받은함'
    case 'connector_message':
      return '채널 메시지'
    case 'connector_answer':
      return '채널 답변'
    case 'owner_mention':
      return '주인을 부른 채널 글'
    case 'tool_input':
      return '도구 호출'
    case 'tool_run':
      return '도구 실행'
    case 'connector_turn':
      return '채널 턴'
    case 'connector_reply':
      return '채널로 답장'
    case 'dispatch_one':
      return '구성원 1명'
    case 'route_owner':
      return '담당자 우선'
    case 'broadcast':
      return '그룹 전체'
    case 'trigger':
      return '입력'
    case 'refresh':
      return '새로고침'
    default:
      if (port.startsWith('quorum:')) return `${port.slice('quorum:'.length)}명 합동`
      if (port.startsWith('branch:')) return humanTokenLabel(port.slice('branch:'.length))
      if (port.startsWith('act:')) return `실행: ${port.slice('act:'.length)}`
      if (port.startsWith('action_completed:')) return `완료: ${port.slice('action_completed:'.length)}`
      if (port.startsWith(ADDON_REQUEST_PORT)) return `요청: ${port.slice(ADDON_REQUEST_PORT.length)}`
      return humanTokenLabel(port)
  }
}

/** A walk's ports by what the walk did. The names are common words: a goal has a `blocked` phase and an Add-on names
 *  its outputs itself, so they read this way on a walk only. */
function walkPortLabel(port: string): string | null {
  switch (port) {
    case 'run': return '실행'
    case 'answered': return '답함'
    case 'blocked': return '검토에서 막힘'
    default: return null
  }
}

/** A port's name as the module that owns it means it; `owner` is null when the module's address does not parse. */
export function portLabelOn(owner: ParsedModuleAddr['kind'] | null, port: string): string {
  return (owner === 'walk' ? walkPortLabel(port) : null) ?? shortPortLabel(port)
}

/** A tool's name as a card shows it. Only the host's own `masc_` is dropped: an Add-on's prefix says whose tool it is. */
export function humanToolName(toolName: string): string {
  return toolName.replace(/^masc_/, '').replace(/_/g, ' ')
}

export function humanModuleTitle(
  addr: ParsedModuleAddr,
  groupNameById?: ReadonlyMap<string, string>,
  utilById?: ReadonlyMap<string, PatchbayUtility>,
): string {
  switch (addr.kind) {
    case 'panel':
      return `모델 흐름 ${addr.id}`
    case 'domain':
      return addr.source === 'board' && addr.subBoard !== undefined
        ? `Board ${addr.subBoard}`
        : domainSourceLabel(addr.source)
    case 'goal':
      return `목표 ${addr.id}`
    case 'group':
      return groupNameById?.get(addr.id) ?? addr.id
    case 'keeper':
      return addr.name
    case 'tool':
      return humanToolName(addr.name)
    case 'schedule':
    case 'walk':
      return addr.id
    case 'addon':
      return addr.installationId
    case 'utility': {
      const util = utilById?.get(addr.id)
      if (isPanelSeat(util)) return `${utilityKindLabel(util.kind)} ${util.id}`
      return util ? utilityKindLabel(util.kind) : addr.id
    }
  }
}

/** The event an 내보냄 jack sends, without the module's name. */
export function outEventLabel(out: ParsedOutJack): string {
  // Add-ons own these identifiers. An output named "task_done" is not a Tasks event.
  if (out.port.kind === 'addon_output') return out.port.outputId
  if (out.port.kind === 'addon_exact') return `${out.port.outputId} 요청`
  if (out.port.kind === 'addon_action_completed') return `${out.port.actionId} 완료`
  if (out.port.kind !== 'goal_event') return portLabelOn(out.owner.kind, out.portName)
  const event = out.port.event
  if (event === 'measured') return '측정 기록 변경'
  return event === 'criterion_reviewed' ? '성공조건 심사'
    : event === 'phase_changed' ? '단계 변경' : goalPhaseLabelKo(event)
}

export function shortJackLabel(
  jack: string,
  groupNameById?: ReadonlyMap<string, string>,
  utilById?: ReadonlyMap<string, PatchbayUtility>,
): string {
  const out = parseOutJack(jack)
  if (out !== null) {
    const mod = humanModuleTitle(out.owner, groupNameById, utilById)
    const port = outEventLabel(out)
    if (out.owner.kind === 'domain' && out.port.kind !== 'goal_event') {
      if (out.port.kind === 'all') return `${mod} 전체`
      return out.owner.source === 'board' ? `${mod} · ${port}` : port
    }
    return `${mod} · ${port}`
  }
  const inp = parseInJack(jack)
  if (inp !== null) {
    const mod = humanModuleTitle(inp.target, groupNameById, utilById)
    const port = portLabelOn(inp.target.kind, inp.portName)
    if (inp.target.kind === 'group') {
      // A delivery instruction is not a headcount. This label can appear
      // right next to a server decision saying the group has no members.
      const delivery = inp.port.kind === 'group_dispatch_one' ? '구성원 1명에게 배정'
        : inp.port.kind === 'group_quorum' ? `${inp.port.required}명에게 배정`
        : port
      return `${mod} (${delivery})`
    }
    if (inp.target.kind === 'utility' && inp.port.kind === 'utility_trigger') return mod
    return `${mod} · ${port}`
  }
  return jack
}

/** Who takes what a cable carries. The jack alone reads as the whole group, also on a cable that names members of it. */
export function receiverLabel(
  { toJack, members }: Pick<PatchbayCable, 'toJack' | 'members'>,
  groupNameById?: ReadonlyMap<string, string>,
  utilById?: ReadonlyMap<string, PatchbayUtility>,
): string {
  const to = members ? parseInJack(toJack) : null
  if (!members || to?.target.kind !== 'group') return shortJackLabel(toJack, groupNameById, utilById)
  const names = [...members].sort()
  const who = names.length > 2 ? `${names[0]} 외 ${names.length - 1}명` : names.join(', ')
  const taking = to.port.kind === 'group_broadcast' ? names.length : to.port.kind === 'group_quorum' ? to.port.required : 1
  const delivery = names.length <= taking ? who
    : to.port.kind === 'group_route_owner' ? `${portLabelOn('group', to.portName)} · ${who}`
    : `${who} 중 ${taking}명에게 배정`
  return `${humanModuleTitle(to.target, groupNameById, utilById)} (${delivery})`
}

export function describeCableFlow(
  cable: PatchbayCable,
  groupNameById: ReadonlyMap<string, string>,
  utilById: ReadonlyMap<string, PatchbayUtility>,
): string {
  const fromText = shortJackLabel(cable.fromJack, groupNameById, utilById)
  const toText = receiverLabel(cable, groupNameById, utilById)
  return `${fromText} → ${toText}`
}

export interface FlowSummaryChip {
  readonly id: string
  readonly index: number
  readonly label: string
  /** The two ends of `label`, so a long name on one side does not push the other out of the chip. */
  readonly from: string
  readonly to: string
  readonly detail: string
  readonly primaryCableId: string
  readonly cableIds: readonly string[]
  readonly signal: PatchbaySignalKind
}

/**
 * Derive concise, plain-Korean at-a-glance workflow summary chips for a patch.
 * Collapses single-hop `GATE` passthrough pairs (`A -> gate -> B`) into one readable
 * end-to-end chip while keeping every cable covered for hover/click path isolation.
 */
export function buildFlowSummaryChips(
  cables: readonly PatchbayCable[],
  groups: readonly PatchbayGroup[],
  utilities: readonly PatchbayUtility[],
): readonly FlowSummaryChip[] {
  const groupNameById = new Map(groups.map((g) => [g.id, g.name || g.id]))
  const utilById = new Map(utilities.map((u) => [u.id, u]))
  const consumed = new Set<string>()
  const chips: FlowSummaryChip[] = []

  const incomingByUtil = new Map<string, PatchbayCable[]>()
  const outgoingByUtil = new Map<string, PatchbayCable[]>()
  for (const cable of cables) {
    const inp = parseInJack(cable.toJack)
    if (inp?.target.kind === 'utility') {
      const list = incomingByUtil.get(inp.target.id) ?? []
      list.push(cable)
      incomingByUtil.set(inp.target.id, list)
    }
    const out = parseOutJack(cable.fromJack)
    if (out?.owner.kind === 'utility') {
      const list = outgoingByUtil.get(out.owner.id) ?? []
      list.push(cable)
      outgoingByUtil.set(out.owner.id, list)
    }
  }

  const compactFrom = (jack: string): string => {
    const out = parseOutJack(jack)
    if (out === null) return jack
    const port = portLabelOn(out.owner.kind, out.portName)
    if (out.owner.kind === 'domain') return shortJackLabel(jack)
    if (out.owner.kind === 'utility') {
      const util = utilById.get(out.owner.id)
      if (util?.kind === 'SWITCH') return `${port} 분기`
      return '조건 통과'
    }
    if (out.owner.kind === 'tool') return `${humanModuleTitle(out.owner)} ${port}`
    if (out.owner.kind === 'addon') return `${out.owner.installationId} ${port}`
    if (out.port.kind === 'all') return `${humanModuleTitle(out.owner, groupNameById)} 결과`
    // Many Keepers or groups can send the same event to one place; the sender tells their chips apart.
    return `${humanModuleTitle(out.owner, groupNameById)} ${port}`
  }

  const compactTo = (cable: PatchbayCable): string => {
    const inp = parseInJack(cable.toJack)
    if (inp === null) return cable.toJack
    const port = portLabelOn(inp.target.kind, inp.portName)
    if (inp.target.kind === 'group') return receiverLabel(cable, groupNameById)
    if (inp.target.kind === 'utility') {
      const util = utilById.get(inp.target.id)
      return util ? utilityKindLabel(util.kind) : inp.target.id
    }
    if (inp.target.kind === 'addon') return `${inp.target.installationId} ${port}`
    // A channel turn, its reply and a tool call do not go through the Keeper's inbox, so the Keeper's name alone
    // would read as a wake by it.
    if (isConnectorInPort(inp.port) || inp.port.kind === 'tool_run') return `${humanModuleTitle(inp.target, groupNameById, utilById)} ${port}`
    return humanModuleTitle(inp.target, groupNameById, utilById)
  }

  for (const cable of cables) {
    if (consumed.has(cable.id)) continue
    const inp = parseInJack(cable.toJack)
    // Collapse 1-to-1 GATE passthrough (`src -> gate -> dst`) into one readable flow chip.
    if (inp?.target.kind === 'utility') {
      const util = utilById.get(inp.target.id)
      const ins = incomingByUtil.get(inp.target.id) ?? []
      const outs = outgoingByUtil.get(inp.target.id) ?? []
      if (util?.kind === 'GATE' && ins.length === 1 && outs.length === 1 && !consumed.has(outs[0]!.id)) {
        const nextCable = outs[0]!
        consumed.add(cable.id)
        consumed.add(nextCable.id)
        const from = compactFrom(cable.fromJack)
        const to = compactTo(nextCable)
        chips.push({
          id: `${cable.id}+${nextCable.id}`,
          index: chips.length + 1,
          label: `${from} → ${to}`,
          from,
          to,
          detail: `${describeCableFlow(cable, groupNameById, utilById)} → ${receiverLabel(nextCable, groupNameById, utilById)}`,
          primaryCableId: cable.id,
          cableIds: [cable.id, nextCable.id],
          signal: classifyCableSignal(cable, utilities),
        })
        continue
      }
    }

    consumed.add(cable.id)
    const from = compactFrom(cable.fromJack)
    const to = compactTo(cable)
    chips.push({
      id: cable.id,
      index: chips.length + 1,
      label: `${from} → ${to}`,
      from,
      to,
      detail: describeCableFlow(cable, groupNameById, utilById),
      primaryCableId: cable.id,
      cableIds: [cable.id],
      signal: classifyCableSignal(cable, utilities),
    })
  }

  return chips
}

export function createEmptyPatch(id: string, name?: string): PatchbayPatch {
  const base: PatchbayPatch = {
    id,
    name: name?.trim() || id,
    description: '',
    // A new patch starts switched off: saving it wires nothing up until the
    // reader turns it on.
    enabled: false,
    operatorAuthority: false,
    archetype: null,
    cover: null,
    toml: '',
    walks: [],
    utilities: [],
    cables: [],
  }
  return { ...base, toml: renderPatchToml(base) }
}

/* ── Honest Temporal Signal Flow Classifier ─────────────────────────── */

export const LIVE_SIGNAL_WINDOW_SEC = 45

export type CableFlowState = 'live' | 'warm' | 'standby' | 'silent' | 'undelivered' | 'blocked' | 'unknown'

export interface TemporalFlowContext {
  readonly nowSec: number
  readonly hasNewDispatch: boolean
  /** The server says nothing rings the cable's sending jack. False when it says something does, or says nothing. */
  readonly fromJackSilent: boolean
}

/**
 * What the passage record says of a cable. `unread` when the server could not read the record: then neither the
 * cable's deliveries nor the ones it did not make are known. A cable not saved yet has no line in the record.
 */
export type CableRecord =
  | { readonly kind: 'unread' }
  | {
      readonly kind: 'read'
      /** Unix seconds of the newest delivery. Null when the record holds none. */
      readonly lastDeliveredAt: number | null
      readonly undelivered: readonly PatchbayUndelivered[]
    }

type ReadCableRecord = Extract<CableRecord, { readonly kind: 'read' }>

export function cableRecordOf(cable: Pick<PatchbayCable, 'lastFiredAt' | 'undelivered'>): CableRecord {
  // The server leaves a saved cable's passage out only when it could not read the record.
  if (cable.undelivered === null) return { kind: 'unread' }
  return {
    kind: 'read',
    lastDeliveredAt: lastDeliveredAt(cable),
    undelivered: cable.undelivered === undefined ? [] : cable.undelivered,
  }
}

/**
 * Classifies a cable's honest visual flow state without 24/7 fake moving dots:
 * - `silent`: never passed, no fault on record, and the server says nothing rings its sending jack, so no first
 *   signal comes.
 * - `blocked`: closed Gate condition.
 * - `live`: a new dispatch was observed, or the cable fired within `LIVE_SIGNAL_WINDOW_SEC` (45s).
 * - `unknown`: the server could not read the passage record (`cableRecordOf`).
 * - `undelivered`: at the newest event the cable did not deliver in full, a delivery was not made for a fault
 *   (`isUndeliveredFault`), and the cable has delivered nothing since (`newestUndelivered`). A closed condition
 *   is not a fault, so a cable it held is drawn by its deliveries.
 * - `warm`: has prior firing history (`lastFiredAt`), rendered as a crisp static curve with NO moving beads.
 * - `standby`: connected, awaiting its first signal.
 */
export function classifyCableTemporalState(
  cable: Pick<PatchbayCable, 'lastFiredAt' | 'undelivered'>,
  kind: PatchbaySignalKind,
  gateState: PatchbayGateState,
  ctx: TemporalFlowContext,
): CableFlowState {
  const record = cableRecordOf(cable)
  const faulted = record.kind === 'read' && newestUndeliveredOf(record).some((one) => isUndeliveredFault(one.reason))
  // A jack nothing rings holds no signal for a gate to stop, so opening the gate would not help. A fault on record
  // says that a signal did come, and it is what the reader can fix, so it is not hidden here.
  if (record.kind === 'read' && ctx.fromJackSilent && record.lastDeliveredAt === null && !faulted) return 'silent'
  if (kind === 'gate' && gateState === 'closed') return 'blocked'
  if (ctx.hasNewDispatch) return 'live'
  switch (record.kind) {
    case 'unread':
      return 'unknown'
    case 'read': {
      if (faulted) return 'undelivered'
      if (record.lastDeliveredAt === null) return 'standby'
      const ageSec = ctx.nowSec - record.lastDeliveredAt
      return ageSec >= -5 && ageSec <= LIVE_SIGNAL_WINDOW_SEC ? 'live' : 'warm'
    }
  }
}

/** Unix seconds of the cable's newest delivery in the passage record. Null when the record holds none. */
function lastDeliveredAt(cable: Pick<PatchbayCable, 'lastFiredAt'>): number | null {
  return typeof cable.lastFiredAt === 'number' && Number.isFinite(cable.lastFiredAt) ? cable.lastFiredAt : null
}

function newestUndeliveredOf(record: ReadCableRecord): readonly PatchbayUndelivered[] {
  if (record.undelivered.length === 0) return []
  const newest = Math.max(...record.undelivered.map((one) => one.lastAt))
  if (record.lastDeliveredAt !== null && newest < record.lastDeliveredAt) return []
  return record.undelivered.filter((one) => one.lastAt === newest)
}

/**
 * The deliveries the cable did not make at the newest event that it failed to deliver in full, by reason. Empty
 * when the record holds none for the cable, or when the cable has delivered since. Null when the server did not
 * read the record.
 *
 * The lines of one event carry one time. So the reasons with the newest time are those of one event, and a
 * delivery at that time is of the same event. An event the receiver already held leaves no time here, so it does
 * not count as a delivery since.
 */
export function newestUndelivered(
  cable: Pick<PatchbayCable, 'lastFiredAt' | 'undelivered'>,
): readonly PatchbayUndelivered[] | null {
  const record = cableRecordOf(cable)
  switch (record.kind) {
    case 'unread':
      return null
    case 'read':
      return newestUndeliveredOf(record)
  }
}

/** What a cable is called when it did not make a delivery and has made none since. */
export const UNDELIVERED_WORD = '전하지 않음'
/** What a cable or a jack is called when the server says nothing rings its sending jack. */
export const SILENT_JACK_WORD = '출력 없음'
/** Why such a cable waits for nothing, in a sentence. */
export const SILENT_JACK_REASON = '이 잭에서는 지금 출력이 발생하지 않습니다'
const SILENT_REQUEST_REASON = '이 요청에 모델 표가 있거나, Add-on이 꺼져 있거나, 모델 설정을 읽지 못해 패치로 오지 않습니다'

export function silentJackReason(jack: string): string {
  return parseOutJack(jack)?.port.kind === 'addon_exact' ? SILENT_REQUEST_REASON : SILENT_JACK_REASON
}
/** What a cable is called when the server could not read the passage record. */
export const PASSAGE_UNREAD_WORD = '통과 기록 모름'

export function cableFlowStateLabel(state: CableFlowState): string {
  switch (state) {
    case 'live':
      return '최근 활동'
    case 'warm':
      return '통과 이력'
    case 'standby':
      return '첫 신호 대기'
    case 'silent':
      return SILENT_JACK_WORD
    case 'undelivered':
      return UNDELIVERED_WORD
    case 'blocked':
      return '차단됨'
    case 'unknown':
      return PASSAGE_UNREAD_WORD
  }
}

export function formatRelativeTimeKo(
  firedAtSec: number | null | undefined,
  nowSec: number,
): string | null {
  if (typeof firedAtSec !== 'number' || !Number.isFinite(firedAtSec)) return null
  const diff = Math.max(0, Math.floor(nowSec - firedAtSec))
  if (diff < 5) return '방금 전'
  if (diff < 60) return `${diff}초 전`
  const mins = Math.floor(diff / 60)
  if (mins < 60) return `${mins}분 전`
  const hours = Math.floor(mins / 60)
  if (hours < 24) return `${hours}시간 전`
  return `${Math.floor(hours / 24)}일 전`
}

/** The cable's newest delivery: the server reads its time and its subject from one line of the passage record. */
export function formatLastActivityKo(
  cable: Pick<PatchbayCable, 'fromJack' | 'lastSubjectKey' | 'lastFiredAt'>,
  nowSec: number,
): string | null {
  const rel = formatRelativeTimeKo(cable.lastFiredAt, nowSec)
  if (rel === null) return null
  // A channel post's subject is its record's id, which tells a reader nothing.
  const subject = bringsOwnerMentions(cable) ? '' : cable.lastSubjectKey?.trim() ?? ''
  return subject.length > 0 ? `마지막 통과: ${subject} · ${rel}` : `마지막 통과: ${rel}`
}

/** `지금 작업 중: builder(12분째)`. Null when no running turn took a row the cable added, or none could be read. */
export function formatCableWorkKo(cable: Pick<PatchbayCable, 'turns'>, nowSec: number): string | null {
  const turns = cable.turns ?? []
  if (turns.length === 0) return null
  const workers = turns.map((turn) =>
    `${turn.keeperName}(${formatDurationCompound(Math.max(0, nowSec - turn.startedAt))}째)`)
  return `지금 작업 중: ${workers.join(', ')}`
}

/**
 * `전하지 않음: 받을 구성원이 없음(5분 전)`. A closed condition is said here too, though the cable is not drawn
 * 전하지 않음 for it. Null when the cable has delivered since, has no such line, or the record was not read.
 */
export function formatUndeliveredKo(
  cable: Pick<PatchbayCable, 'lastFiredAt' | 'undelivered'>,
  nowSec: number,
): string | null {
  const newest = newestUndelivered(cable)
  const first = newest?.[0]
  if (newest === null || first === undefined) return null
  const reasons = newest.map((one) => undeliveredText(one.reason)).join(', ')
  const rel = formatRelativeTimeKo(first.lastAt, nowSec)
  return `${UNDELIVERED_WORD}: ${reasons}${rel === null ? '' : `(${rel})`}`
}

/**
 * What the passage record says of a cable in one line: the delivery it did not make, then its newest delivery.
 * When the server could not read the record, the line says that instead.
 */
export function formatCableRecordKo(
  cable: Pick<PatchbayCable, 'fromJack' | 'lastSubjectKey' | 'lastFiredAt' | 'undelivered'>,
  nowSec: number,
): string | null {
  if (cableRecordOf(cable).kind === 'unread') return PASSAGE_UNREAD_WORD
  const parts = [formatUndeliveredKo(cable, nowSec), formatLastActivityKo(cable, nowSec)]
    .filter((part): part is string => part !== null)
  return parts.length === 0 ? null : parts.join(' · ')
}

/* ── Zero-DSL Structured Korean Dropdown Codecs (Gate / Filter) ──────── */

export const GOAL_PHASE_OPTIONS = GOAL_PHASES.map((phase) => ({
  phase, value: phase.toLowerCase(), label: GOAL_PHASE_COPY[phase].ko,
}))

export const DEFAULT_GOAL_PHASE = 'executing'

function goalPhaseLabelKo(phase: string): string {
  const known = parseCanonicalGoalPhase(phase)
  return known === null ? phase : GOAL_PHASE_COPY[known].ko
}

export type ParsedGateKind =
  | 'always_open'
  | 'always_closed'
  | 'approval_clear'
  | 'group_has_idle'
  | 'goal_phase'
  | 'custom'

export interface ParsedGateExpr {
  readonly kind: ParsedGateKind
  readonly negated: boolean
  readonly groupId: string
  readonly goalId: string
  readonly phase: string
  readonly raw: string
}

export function parseGateExpr(raw: string | null): ParsedGateExpr {
  const gate = parseGate(raw)
  const form = (kind: ParsedGateKind, held: Partial<ParsedGateExpr> = {}): ParsedGateExpr => ({
    kind, negated: false, groupId: '', goalId: '', phase: DEFAULT_GOAL_PHASE, raw: (raw ?? '').trim(), ...held,
  })
  if (gate?.kind === 'const') return form(gate.open ? 'always_open' : 'always_closed')
  const negated = gate?.kind === 'not'
  const held = gate?.kind === 'not' ? gate.gate : gate
  switch (held?.kind) {
    case 'approval_clear':
      return form('approval_clear', { negated })
    case 'group_has_idle':
      return form('group_has_idle', { negated, groupId: held.groupId })
    case 'goal_phase':
      return form('goal_phase', { negated, goalId: held.goalId, phase: held.phase })
    // The editor has no controls for these, so it shows the text as it is.
    case 'const':
    case 'not':
    case 'all':
    case undefined:
      return form('custom')
  }
}

/** null clears an optional gate. An incomplete choice must not clear it. */
export function encodeGateExpr(expr: ParsedGateExpr, optional = false): string | null | undefined {
  const unset = optional ? null : 'true'
  const text = (gate: Gate) => gateText(expr.negated ? { kind: 'not', gate } : gate)
  switch (expr.kind) {
    case 'always_open':
      return expr.negated ? 'false' : unset
    case 'always_closed':
      return expr.negated ? 'true' : 'false'
    case 'approval_clear':
      return text({ kind: 'approval_clear' })
    case 'group_has_idle': {
      const groupId = expr.groupId.trim()
      return groupId === '' ? undefined : text({ kind: 'group_has_idle', groupId })
    }
    case 'goal_phase': {
      const goalId = expr.goalId.trim()
      const phase = expr.phase.trim()
      return goalId && phase ? text({ kind: 'goal_phase', goalId, phase }) : undefined
    }
    case 'custom':
      return expr.raw.trim() || undefined
  }
}

/** One codec for the picker's typed reference kinds and the stored TOML. */
export const referenceExpressions = {
  has_ref_task: 'has_ref:task',
  has_ref_goal: 'has_ref:goal',
  has_ref_verification: 'has_ref:verification',
  has_ref_addon_output: 'has_ref:addon_output',
  has_ref_exact_request: 'has_ref:exact_request',
  has_ref_board_post: 'has_ref:board_post',
  has_ref_panel_run: 'has_ref:panel_run',
  has_ref_schedule_occurrence: 'has_ref:schedule_occurrence',
  has_ref_walk_result: 'has_ref:walk_result',
  has_ref_check: 'has_ref:check',
} as const

type ReferenceFilter = keyof typeof referenceExpressions

export const referenceLabels: Record<ReferenceFilter, string> = {
  has_ref_task: '작업 참조 포함',
  has_ref_goal: '목표 참조 포함',
  has_ref_verification: '검증 참조 포함',
  has_ref_addon_output: 'Add-on 출력 포함',
  has_ref_exact_request: 'Add-on 요청 포함',
  has_ref_board_post: '게시판 원글 포함',
  has_ref_panel_run: '심의 기록 포함',
  has_ref_schedule_occurrence: '예약 회차 참조 포함',
  has_ref_walk_result: '탐색 답변 포함',
  has_ref_check: '검사 참조 포함',
}

function referenceFilter(text: string): ReferenceFilter | undefined {
  for (const kind in referenceExpressions) {
    if (isReferenceFilter(kind) && referenceExpressions[kind] === text) return kind
  }
  return undefined
}

function isReferenceFilter(kind: string): kind is ReferenceFilter {
  return Object.hasOwn(referenceExpressions, kind)
}

export type ParsedFilterKind =
  | 'any'
  | 'verdict_approved'
  | 'verdict_rejected'
  | ReferenceFilter
  | 'tool'
  | 'goal'
  | 'group_goals'
  | 'custom'

export interface ParsedFilterExpr {
  readonly kind: ParsedFilterKind
  readonly value: string
  readonly raw: string
}

const groupGoalsPrefix = 'group_goals:'

export function parseFilterExpr(raw: string): ParsedFilterExpr {
  const trimmed = raw.trim()
  const kind = referenceFilter(trimmed)
  if (kind) return { kind, value: '', raw: trimmed }
  switch (trimmed) {
    case '':
    case 'any':
      return { kind: 'any', value: '', raw: 'any' }
    case 'verdict:approved':
      return { kind: 'verdict_approved', value: '', raw: trimmed }
    case 'verdict:rejected':
      return { kind: 'verdict_rejected', value: '', raw: trimmed }
    default:
      if (trimmed.startsWith('tool:')) {
        return { kind: 'tool', value: trimmed.slice('tool:'.length).trim(), raw: trimmed }
      }
      if (trimmed.startsWith('goal:')) {
        return { kind: 'goal', value: trimmed.slice('goal:'.length).trim(), raw: trimmed }
      }
      if (trimmed.startsWith(groupGoalsPrefix)) {
        const id = trimmed.slice(groupGoalsPrefix.length)
        if (validatePatchSlug(id)) return { kind: 'group_goals', value: id, raw: trimmed }
      }
      return { kind: 'custom', value: trimmed, raw: trimmed }
  }
}

/** Only an explicit "all signals" choice may broaden a filter to any. */
export function encodeFilterExpr(expr: ParsedFilterExpr): string | null {
  if (isReferenceFilter(expr.kind)) return referenceExpressions[expr.kind]
  switch (expr.kind) {
    case 'any':
      return 'any'
    case 'verdict_approved':
      return 'verdict:approved'
    case 'verdict_rejected':
      return 'verdict:rejected'
    case 'tool':
      return expr.value.trim().length > 0 ? `tool:${expr.value.trim()}` : null
    case 'goal':
      return expr.value.trim().length > 0 ? `goal:${expr.value.trim()}` : null
    case 'group_goals':
      return validatePatchSlug(expr.value) ? groupGoalsPrefix + expr.value : null
    case 'custom':
      return expr.raw.trim() || null
  }
}
