/**
 * Pure typed client model for the Eurorack Modular Patchbay (`Query.patchbay`).
 *
 * Mirrors the closed-sum signal algebra and strict TOML contract in
 * `lib/patchbay/patchbay_signal.mli` and `lib/patchbay/patchbay_toml.mli`
 * without relying on unsafe wire casts or silent unknown-value fallbacks.
 */

import {
  normalizeLaneCover,
  parseLaneArchetype,
  type LaneArchetype,
} from './lane-identity'
import { GOAL_PHASES, type GoalPhase } from '../work/types'

export type { LaneArchetype }

export type PatchbayWakeMode = 'STEER' | 'NOW' | 'AT_TICK' | 'CARRY'

export type PatchbayControlKind = 'JOIN' | 'GATE' | 'SWITCH'
export type FusionUtilityKind = 'FUSION_INPUT' | 'FUSION_PANEL' | 'FUSION_JUDGE' | 'FUSION_FINAL' | 'FUSION_OUTPUT'
export type PatchbayUtilityKind = PatchbayControlKind | FusionUtilityKind

export type PatchbayMemberStatus = 'IDLE' | 'BUSY'

export type PatchbayUnresolvedStatus =
  | 'MISSING_GROUP'
  | 'INVALID_REFERENCE'
  | 'UNREADABLE_GROUP'

export type PatchbayDomainSource =
  | 'tasks'
  | 'goals'
  | 'verifier'
  | 'board'

export type PatchbayPayloadRefKind =
  | 'task'
  | 'goal'
  | 'verification'
  | 'fusion_run'
  | 'addon_output'
  | 'board_post'
  | 'schedule_occurrence'

export type PatchbaySignalKind =
  | 'trigger'
  | 'gate'
  | 'join'
  | 'stalled'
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

export interface PatchbayInboxItem {
  readonly eventId: string
  readonly patchId?: string
  readonly subjectKey: string
  readonly cableId: string
  readonly actor: string | null
}

export interface PatchbayGroup {
  readonly id: string
  readonly name: string
  readonly description: string
  readonly instructions: string
  readonly goals: readonly string[]
  readonly members: readonly PatchbayGroupMember[]
  readonly inboxDepth: number
  readonly inboxItems: readonly PatchbayInboxItem[]
  /** The group's 내보냄 jacks the server offers. A group the server did not send, as in a preview, offers none. */
  readonly outJacks: readonly PatchbayOutJack[]
}

export interface PatchbayRefusedFile {
  readonly idOrFile: string
  readonly reason: string
  readonly detail: string | null
}

export interface PatchbayUnresolvedKeeper {
  readonly keeperName: string
  readonly groupRef: string
  readonly status: PatchbayUnresolvedStatus
  readonly detail: string | null
}

export interface PatchbayJoinProgress {
  readonly subjectKey: string
  readonly arrivedSlots: readonly string[]
  readonly requiredSlots: readonly string[]
  readonly arrivedCount: number
  readonly requiredCount: number
}

interface PatchbayUtilityFields {
  readonly id: string
  readonly slots: readonly string[]
  readonly gate: string | null
  readonly branches: readonly string[]
  readonly joinProgress: readonly PatchbayJoinProgress[]
}

type FusionSeatBinding =
  | { readonly kind: 'FUSION_PANEL' | 'FUSION_JUDGE'; readonly fusionPreset: string; readonly fusionMember: string }
  | { readonly kind: 'FUSION_INPUT' | 'FUSION_FINAL' | 'FUSION_OUTPUT'; readonly fusionPreset: string }

export type PatchbayUtility = PatchbayUtilityFields & ({ readonly kind: PatchbayControlKind } | FusionSeatBinding)

export function isFusionSeat(utility: PatchbayUtility | undefined): utility is PatchbayUtilityFields & FusionSeatBinding {
  return utility !== undefined && 'fusionPreset' in utility
}

export interface PatchbayCable {
  readonly id: string
  readonly fromJack: string
  readonly toJack: string
  readonly wake: PatchbayWakeMode
  readonly whenFilter: string
  readonly excludeActor: boolean
  readonly gate: string | null
  readonly lastDigest: string | null
  readonly lastSubjectKey?: string | null
  readonly lastFiredAt?: number | null
  /**
   * The server's answer for a saved cable: whether anything can ring its sending jack inside this
   * patch. Absent on a cable not saved yet.
   */
  readonly fromJackProduced?: boolean
}

// A routing edit invalidates both a saved observation and a preview.
export function cableSignature(cable: PatchbayCable): string {
  const { id, fromJack, toJack, wake, whenFilter, excludeActor, gate } = cable
  return JSON.stringify([id, fromJack, toJack, wake, whenFilter, excludeActor, gate])
}

export interface PatchbayInsert {
  readonly id: string
  readonly scope: string
  readonly point: string
  readonly addon: string | null
  readonly gate: string | null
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
  | 'FUSION'
  | 'BOARD'
  | 'SCHEDULE'
  | 'ADDON'
  | 'TOOL'
  | 'UTILITY'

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

export interface PatchbayPatch {
  readonly id: string
  readonly name: string
  readonly description: string
  readonly enabled: boolean
  readonly operatorAuthority: boolean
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
  readonly toml: string
  readonly utilities: readonly PatchbayUtility[]
  readonly cables: readonly PatchbayCable[]
  readonly inserts: readonly PatchbayInsert[]
}

export interface PatchbayToolPort {
  readonly toolName: string
  readonly category: string
  readonly outPorts: readonly string[]
}

export interface PatchbayAddonPort {
  readonly runId: string
  readonly installationId: string
  readonly outputs: readonly string[]
  readonly actions: readonly string[]
  readonly inPorts: readonly string[]
  readonly outPorts: readonly string[]
  readonly outJacks: readonly PatchbayOutJack[]
}

/** A 내보냄 jack the server offers, and whether something on the server rings it. */
export interface PatchbayOutJack {
  readonly jack: string
  readonly produced: boolean
}

export interface PatchbayGoalThroughput {
  readonly linkedGoalIds: readonly string[]
}

/** A patch the server ships as a starting point. It is not a stored patch:
 *  opening one makes an unsaved patch under a free id. Its module names are
 *  role seats, and it ships switched off. */
export interface PatchbayTemplate {
  readonly templateId: string
  readonly patch: PatchbayPatch
}

/** A wake a saved cable asked for that the Keeper it names has not taken yet (`Query.patchbayQueuedWakes`). */
export interface PatchbayQueuedWake {
  readonly patchId: string
  readonly cableId: string
  readonly scheduleId: string
  readonly keeperName: string
  /** Unix seconds: when the wake entered the Keeper's queue. */
  readonly queuedAt: number
}

/** A Keeper whose queue the server could not read. Its wakes are missing from the list, not known to be taken. */
export interface PatchbayUnreadKeeperQueue {
  readonly keeperName: string
  readonly detail: string
}

/** What the server answered about queued wakes. */
export type PatchbayQueuedWakesOutcome =
  | {
      readonly kind: 'queued'
      /** Longest waiting first. */
      readonly wakes: readonly PatchbayQueuedWake[]
      readonly unreadQueues: readonly PatchbayUnreadKeeperQueue[]
    }
  /** The server could not read the schedule ledger, which says which cable asked for a wake. */
  | { readonly kind: 'unreadable'; readonly detail: string }

/** What a snapshot's reader learned about queued wakes in the round that read the snapshot. */
export type PatchbayQueuedWakesRead =
  | PatchbayQueuedWakesOutcome
  /** The request itself failed. */
  | { readonly kind: 'failed'; readonly message: string }

export interface PatchbayPendingDelivery {
  /** Captured during selection, before a group chose its Keeper. */
  readonly fromJack: string | null
  readonly toJack: string | null
  readonly plannedAt: number
  readonly deliveryId: string
  readonly patchId: string
  readonly cableId: string
  readonly eventId: string
  readonly target: string
  readonly status: 'READY' | 'RECEIVER_REFUSED' | 'AWAITING_RECEIPT' | 'OUTCOME_UNKNOWN'
    | 'AUTHORITY_UNVERIFIED' | 'AUTHORITY_UNAVAILABLE' | 'AUTHORITY_CHANGED' | 'WORKER_NOT_READY' | 'REQUEST_TARGET_CONFLICT'
  readonly detail: string | null
}

export interface PatchbaySnapshot {
  readonly groups: readonly PatchbayGroup[]
  readonly refusedGroups: readonly PatchbayRefusedFile[]
  readonly unresolvedKeepers: readonly PatchbayUnresolvedKeeper[]
  readonly patches: readonly PatchbayPatch[]
  readonly refusedPatches: readonly PatchbayRefusedFile[]
  /** The templates the server ships. */
  readonly templates: readonly PatchbayTemplate[]
  /** Template files the server could not read. */
  readonly refusedTemplates: readonly PatchbayRefusedFile[]
  readonly availableTools: readonly PatchbayToolPort[]
  readonly availableAddons: readonly PatchbayAddonPort[]
  /** Every out jack the server offers on this rack, with whether something rings it. */
  readonly outJacks: readonly PatchbayOutJack[]
  readonly configuredKeeperNames?: readonly string[]
  readonly aiCoverAvailable?: boolean
  readonly goalThroughput: PatchbayGoalThroughput
  readonly stateError: string | null
  /** Null without an operator reading of loaded state. An empty list is a confirmed empty queue. */
  readonly pendingDeliveries: readonly PatchbayPendingDelivery[] | null
  /** Absent when the reader did not ask which wakes are still queued (`withQueuedWakes`). */
  readonly queuedWakes?: PatchbayQueuedWakesRead
}

export type ParsedModuleAddr =
  | { readonly kind: 'keeper'; readonly name: string }
  | { readonly kind: 'group'; readonly id: string }
  | { readonly kind: 'goal'; readonly id: string }
  | { readonly kind: 'addon'; readonly runId: string; readonly installationId: string }
  | { readonly kind: 'domain'; readonly source: Exclude<PatchbayDomainSource, 'board'> }
  | { readonly kind: 'domain'; readonly source: 'board'; readonly subBoard?: string }
  | { readonly kind: 'utility'; readonly id: string }
  | { readonly kind: 'tool'; readonly name: string }
  | { readonly kind: 'fusion'; readonly id: string }
  | { readonly kind: 'schedule'; readonly id: string }

export type ParsedOutPort =
  | { readonly kind: 'all' }
  | { readonly kind: 'board_event'; readonly event: 'post_published' | 'comment_published' | 'upvoted' }
  | { readonly kind: 'goal_event'; readonly event: GoalPhase | 'phase_changed' | 'criterion_reviewed' }
  | { readonly kind: 'task_submitted' }
  | { readonly kind: 'task_created' }
  | { readonly kind: 'task_claimed' | 'task_started' | 'task_done' | 'task_cancelled' }
  | { readonly kind: 'verdict_approved' }
  | { readonly kind: 'verdict_rejected' }
  | { readonly kind: 'turn_closed' }
  | { readonly kind: 'group_all_idle' }
  | { readonly kind: 'stalled' }
  | { readonly kind: 'fusion_settled' | 'fusion_degraded' }
  | { readonly kind: 'utility_fire' }
  | { readonly kind: 'switch_branch'; readonly branch: string }
  | { readonly kind: 'tool_called' }
  | { readonly kind: 'tool_succeeded' }
  | { readonly kind: 'tool_failed' }
  | { readonly kind: 'schedule_tick' }
  | { readonly kind: 'addon_output'; readonly outputId: string }
  | { readonly kind: 'addon_action_completed'; readonly actionId: string }

export type ParsedInPort =
  | { readonly kind: 'keeper_inbox' }
  | { readonly kind: 'group_dispatch_one' }
  | { readonly kind: 'group_route_owner' }
  | { readonly kind: 'group_broadcast' }
  | { readonly kind: 'group_quorum'; readonly required: number }
  | { readonly kind: 'utility_slot'; readonly slot: string }
  | { readonly kind: 'utility_trigger' }
  | { readonly kind: 'fusion_deliberate' }
  | { readonly kind: 'addon_refresh' }
  | { readonly kind: 'addon_act'; readonly actionId: string }

export interface ParsedOutJack {
  readonly raw: string
  readonly owner: ParsedModuleAddr
  readonly port: ParsedOutPort
}

export interface ParsedInJack {
  readonly raw: string
  readonly target: ParsedModuleAddr
  readonly port: ParsedInPort
}

export type JackRejectReason =
  | 'invalid_from_jack'
  | 'invalid_to_jack'
  | 'output_only_target'
  | 'incompatible_module_port'
  | 'invalid_quorum'
  | 'undeclared_utility'
  | 'undeclared_join_slot'
  | 'undeclared_switch_branch'
  | 'duplicate_cable'
  | 'combinational_cycle'
  | 'turnless_addon_cycle'
  | 'conflicting_tool_filter'
  | 'incompatible_payload_ref'
  | 'operator_authority_required'

export type JackCompatibility =
  | { readonly ok: true }
  | { readonly ok: false; readonly reason: JackRejectReason }

export const PATCH_SLUG_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/
export const PATCH_SLUG_MAX_LEN = 64

export const ALL_PAYLOAD_REF_KINDS: readonly PatchbayPayloadRefKind[] = [
  'task',
  'goal',
  'verification',
  'fusion_run',
  'addon_output',
  'board_post',
  'schedule_occurrence',
]

export const DOMAIN_SOURCES: readonly {
  readonly source: PatchbayDomainSource
  readonly ports: readonly string[]
}[] = [
  { source: 'tasks', ports: ['task_submitted', 'task_created', 'task_claimed', 'task_started', 'task_done', 'task_cancelled', 'all'] },
  { source: 'verifier', ports: ['verdict_approved', 'verdict_rejected'] },
  { source: 'board', ports: ['all'] },
]

export const WAKE_OPTIONS: readonly { readonly mode: PatchbayWakeMode; readonly label: string; readonly toml: string }[] = [
  { mode: 'NOW', label: '즉시 깨움', toml: 'now' },
  { mode: 'STEER', label: '진행 중인 턴에 알림', toml: 'steer' },
  { mode: 'AT_TICK', label: '주기마다 모아서', toml: 'at_tick' },
  { mode: 'CARRY', label: '다음 턴에 동봉', toml: 'carry' },
]

export const FILTER_PRESETS: readonly string[] = [
  'any',
  'verdict:approved',
  'verdict:rejected',
  'has_ref:task',
  'has_ref:goal',
  'has_ref:verification',
  'has_ref:addon_output',
  'has_ref:board_post',
  'has_ref:schedule_occurrence',
]

export function validatePatchSlug(raw: string): boolean {
  return raw.length > 0 && raw.length <= PATCH_SLUG_MAX_LEN && PATCH_SLUG_RE.test(raw)
}

function isBlank(value: string): boolean {
  return value.trim().length === 0
}

function parseDomainSource(raw: string): PatchbayDomainSource | null {
  switch (raw) {
    case 'tasks':
    case 'goals':
    case 'verifier':
    case 'board':
      return raw
    default:
      return null
  }
}

export function parsePayloadRefKind(raw: string): PatchbayPayloadRefKind | null {
  switch (raw) {
    case 'task':
    case 'goal':
    case 'verification':
    case 'fusion_run':
    case 'addon_output':
    case 'board_post':
    case 'schedule_occurrence':
      return raw
    default:
      return null
  }
}

// Keep the raw schedule ID in the model. Only the dot-tagged form decodes
// escapes, so the literal ID "radio%2Eam" cannot alias "radio.am".
function scheduleComponent(id: string): string {
  return /[.\x00-\x20\x7f]/.test(id) ? `.${encodeURIComponent(id).replaceAll('.', '%2E')}` : id
}

function parseScheduleComponent(component: string): ParsedModuleAddr | null {
  try {
    const id = component.startsWith('.') ? decodeURIComponent(component.slice(1)) : component
    if (/^[ \t\r\n\f]*$/.test(id) || scheduleComponent(id) !== component) return null
    return { kind: 'schedule', id }
  } catch (error) {
    if (error instanceof URIError) return null
    throw error
  }
}

export function parseModuleAddr(raw: string): ParsedModuleAddr | null {
  const colon = raw.indexOf(':')
  if (colon <= 0) return null
  const prefix = raw.slice(0, colon)
  const rest = raw.slice(colon + 1)
  if (prefix === 'schedule') return parseScheduleComponent(rest)
  if (isBlank(rest)) return null
  switch (prefix) {
    case 'keeper':
      return rest === '.' || rest === '..' || /[ \t\r\n/]/.test(rest)
        ? null : { kind: 'keeper', name: rest }
    case 'fusion':
      return validatePatchSlug(rest) ? { kind: 'fusion', id: rest } : null
    case 'group':
      return validatePatchSlug(rest) ? { kind: 'group', id: rest } : null
    case 'goal':
      return /^[ \t\r\n\f]|[ \t\r\n\f]$/.test(rest) ? null : { kind: 'goal', id: rest }
    case 'addon': {
      const slash = rest.indexOf('/')
      if (slash <= 0 || rest.indexOf('/', slash + 1) >= 0) return null
      const runId = rest.slice(0, slash)
      const installationId = rest.slice(slash + 1)
      if (isBlank(runId) || isBlank(installationId)) return null
      return { kind: 'addon', runId, installationId }
    }
    case 'board':
      return validatePatchSlug(rest) ? { kind: 'domain', source: 'board', subBoard: rest } : null
    case 'domain': {
      const source = parseDomainSource(rest)
      return source !== null ? { kind: 'domain', source } : null
    }
    case 'utility':
      return { kind: 'utility', id: rest }
    case 'tool':
      return { kind: 'tool', name: rest }
    default:
      return null
  }
}

export function moduleAddrKey(addr: ParsedModuleAddr): string {
  switch (addr.kind) {
    case 'keeper':
      return `keeper:${addr.name}`
    case 'group':
      return `group:${addr.id}`
    case 'goal':
      return `goal:${addr.id}`
    case 'fusion':
      return `fusion:${addr.id}`
    case 'addon':
      return `addon:${addr.runId}/${addr.installationId}`
    case 'domain':
      return addr.source === 'board' && addr.subBoard !== undefined
        ? `board:${addr.subBoard}`
        : `domain:${addr.source}`
    case 'utility':
      return `utility:${addr.id}`
    case 'tool':
      return `tool:${addr.name}`
    case 'schedule':
      return `schedule:${scheduleComponent(addr.id)}`
  }
}

export function splitJackMarker(raw: string, marker: '.out.' | '.in.'): readonly [string, string] | null {
  const idx = raw.lastIndexOf(marker)
  if (idx <= 0) return null
  const addrRaw = raw.slice(0, idx)
  const portRaw = raw.slice(idx + marker.length)
  if (isBlank(addrRaw) || isBlank(portRaw)) return null
  return [addrRaw, portRaw]
}

export function isGoalSource(owner: ParsedModuleAddr): boolean {
  return owner.kind === 'goal' || (owner.kind === 'domain' && owner.source === 'goals')
}

export function parseOutJack(raw: string): ParsedOutJack | null {
  const split = splitJackMarker(raw, '.out.')
  if (split === null) return null
  const [ownerRaw, portRaw] = split
  const owner = parseModuleAddr(ownerRaw)
  if (owner === null) return null

  if (isGoalSource(owner)) {
    if (portRaw === 'all') return { raw, owner, port: { kind: 'all' } }
    if (portRaw === 'phase_changed' || portRaw === 'criterion_reviewed') {
      return { raw, owner, port: { kind: 'goal_event', event: portRaw } }
    }
    const phase = GOAL_PHASE_OPTIONS.find((option) => option.value === portRaw)
    return phase ? { raw, owner, port: { kind: 'goal_event', event: phase.phase } } : null
  }

  if (owner.kind === 'fusion') {
    switch (portRaw) {
      case 'all': return { raw, owner, port: { kind: 'all' } }
      case 'settled': return { raw, owner, port: { kind: 'fusion_settled' } }
      case 'degraded': return { raw, owner, port: { kind: 'fusion_degraded' } }
      default: return null
    }
  }
  if (owner.kind === 'tool') {
    switch (portRaw) {
      case 'all':
        return { raw, owner, port: { kind: 'all' } }
      case 'called':
        return { raw, owner, port: { kind: 'tool_called' } }
      case 'succeeded':
        return { raw, owner, port: { kind: 'tool_succeeded' } }
      case 'failed':
        return { raw, owner, port: { kind: 'tool_failed' } }
      default:
        return null
    }
  }

  if (owner.kind === 'schedule') {
    switch (portRaw) {
      case 'all':
        return { raw, owner, port: { kind: 'all' } }
      case 'tick':
        return { raw, owner, port: { kind: 'schedule_tick' } }
      default:
        return null
    }
  }

  if (owner.kind === 'addon') {
    if (portRaw === 'all') return { raw, owner, port: { kind: 'all' } }
    if (portRaw.startsWith('action_completed:')) {
      const actionId = portRaw.slice('action_completed:'.length)
      return isBlank(actionId) ? null : { raw, owner, port: { kind: 'addon_action_completed', actionId } }
    }
    return { raw, owner, port: { kind: 'addon_output', outputId: portRaw } }
  }

  if (owner.kind === 'utility') {
    if (portRaw === 'fire') return { raw, owner, port: { kind: 'utility_fire' } }
    if (portRaw.startsWith('branch:')) {
      const branch = portRaw.slice('branch:'.length)
      return isBlank(branch) ? null : { raw, owner, port: { kind: 'switch_branch', branch } }
    }
    return null
  }

  if (owner.kind === 'domain') {
    if (portRaw === 'all') return { raw, owner, port: { kind: 'all' } }
    switch (owner.source) {
      case 'tasks':
        switch (portRaw) {
          case 'task_submitted':
          case 'task_created':
          case 'task_claimed':
          case 'task_started':
          case 'task_done':
          case 'task_cancelled':
            return { raw, owner, port: { kind: portRaw } }
          default:
            return null
        }
      case 'verifier':
        if (portRaw === 'verdict_approved') return { raw, owner, port: { kind: 'verdict_approved' } }
        if (portRaw === 'verdict_rejected') return { raw, owner, port: { kind: 'verdict_rejected' } }
        return null
      case 'board':
        return portRaw === 'post_published' || portRaw === 'comment_published' || portRaw === 'upvoted'
          ? { raw, owner, port: { kind: 'board_event', event: portRaw } }
          : null
      case 'goals':
        return null
    }
  }

  switch (portRaw) {
    case 'all':
      return { raw, owner, port: { kind: 'all' } }
    case 'task_submitted':
      return { raw, owner, port: { kind: 'task_submitted' } }
    case 'task_created':
      return { raw, owner, port: { kind: 'task_created' } }
    case 'verdict_approved':
      return { raw, owner, port: { kind: 'verdict_approved' } }
    case 'verdict_rejected':
      return { raw, owner, port: { kind: 'verdict_rejected' } }
    case 'turn_closed':
      return { raw, owner, port: { kind: 'turn_closed' } }
    case 'all_idle':
      return owner.kind === 'group'
        ? { raw, owner, port: { kind: 'group_all_idle' } }
        : null
    case 'stalled':
      return { raw, owner, port: { kind: 'stalled' } }
    default:
      return null
  }
}

export function parseInJack(raw: string): ParsedInJack | null {
  const split = splitJackMarker(raw, '.in.')
  if (split === null) return null
  const [targetRaw, portRaw] = split
  const target = parseModuleAddr(targetRaw)
  if (target === null) return null

  if (target.kind === 'tool' || target.kind === 'domain' || target.kind === 'goal' || target.kind === 'schedule') {
    return null
  }

  if (target.kind === 'fusion') {
    return portRaw === 'deliberate' ? { raw, target, port: { kind: 'fusion_deliberate' } } : null
  }

  if (portRaw === 'inbox') return { raw, target, port: { kind: 'keeper_inbox' } }
  if (portRaw === 'dispatch_one') return { raw, target, port: { kind: 'group_dispatch_one' } }
  if (portRaw === 'route_owner') return { raw, target, port: { kind: 'group_route_owner' } }
  if (portRaw === 'broadcast') return { raw, target, port: { kind: 'group_broadcast' } }
  if (portRaw.startsWith('quorum:')) {
    const numRaw = portRaw.slice('quorum:'.length)
    if (!/^-?\d+$/.test(numRaw)) return null
    const required = Number.parseInt(numRaw, 10)
    return { raw, target, port: { kind: 'group_quorum', required } }
  }
  if (portRaw.startsWith('slot:')) {
    const slot = portRaw.slice('slot:'.length)
    return isBlank(slot) ? null : { raw, target, port: { kind: 'utility_slot', slot } }
  }
  if (portRaw === 'trigger') return { raw, target, port: { kind: 'utility_trigger' } }
  if (portRaw === 'refresh') return { raw, target, port: { kind: 'addon_refresh' } }
  if (portRaw.startsWith('act:')) {
    const actionId = portRaw.slice('act:'.length)
    return isBlank(actionId) ? null : { raw, target, port: { kind: 'addon_act', actionId } }
  }
  return null
}

/** Only a Keeper or a group interprets wake timing. Use this same decision
 * on the wire, in the editor and when opening a cable's wake log. */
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
    case 'utility_slot': return { kind: 'port', label: '합류 입력' }
    case 'utility_trigger': return { kind: 'port', label: '신호 입력' }
    case 'fusion_deliberate': return { kind: 'port', label: shortPortLabel('deliberate') }
    case 'addon_refresh': return { kind: 'port', label: shortPortLabel('refresh') }
    case 'addon_act': return { kind: 'port', label: '실행 요청' }
  }
}

export function producedRefKinds(port: ParsedOutPort): readonly PatchbayPayloadRefKind[] {
  switch (port.kind) {
    case 'board_event':
      return ['board_post']
    case 'goal_event':
      return ['goal']
    case 'task_submitted':
    case 'task_created':
    case 'task_claimed':
    case 'task_started':
    case 'task_done':
    case 'task_cancelled':
      return ['task', 'goal']
    case 'verdict_approved':
    case 'verdict_rejected':
      return ['verification', 'task', 'goal']
    case 'fusion_settled':
    case 'fusion_degraded':
      return ['fusion_run']
    case 'addon_output':
      return ['addon_output']
    case 'schedule_tick':
      return ['schedule_occurrence']
    case 'group_all_idle':
      return []
    case 'turn_closed':
    case 'stalled':
    case 'all':
    case 'utility_fire':
    case 'switch_branch':
    case 'tool_called':
    case 'tool_succeeded':
    case 'tool_failed':
    case 'addon_action_completed':
      return ALL_PAYLOAD_REF_KINDS
  }
}

export function requiredRefKinds(port: ParsedInPort): readonly PatchbayPayloadRefKind[] {
  switch (port.kind) {
    case 'keeper_inbox':
    case 'group_dispatch_one':
    case 'group_route_owner':
    case 'group_broadcast':
    case 'group_quorum':
    case 'utility_slot':
    case 'utility_trigger':
    case 'fusion_deliberate':
    case 'addon_refresh':
    case 'addon_act':
      return []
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
  readonly kind: 'utility' | 'addon' | 'fusion'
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
    case 'fusion':
      return { kind: 'fusion', key: `f:${addr.id}` }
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

function canReach(
  startKey: string,
  targetKey: string,
  adj: ReadonlyMap<string, readonly string[]>,
): boolean {
  const visited = new Set<string>()
  const stack: string[] = [startKey]
  while (stack.length > 0) {
    const cur = stack.pop()!
    if (cur === targetKey) return true
    if (visited.has(cur)) continue
    visited.add(cur)
    for (const next of adj.get(cur) ?? []) {
      if (!visited.has(next)) stack.push(next)
    }
  }
  return false
}

function pushAdjEdge(adj: Map<string, string[]>, fromKey: string, toKey: string): void {
  const list = adj.get(fromKey) ?? []
  list.push(toKey)
  adj.set(fromKey, list)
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

export function hasAddonActCable(cables: readonly Pick<PatchbayCable, 'toJack'>[]): boolean {
  return cables.some((c) => parseInJack(c.toJack)?.port.kind === 'addon_act')
}

export function patchRequiresOperatorAuthority(
  patch: Pick<PatchbayPatch, 'operatorAuthority' | 'inserts' | 'cables'> & Partial<Pick<PatchbayPatch, 'utilities'>>,
): boolean {
  return patch.operatorAuthority || patch.inserts.length > 0 || patch.utilities?.some(isFusionSeat) === true
    || hasAddonActCable(patch.cables) || patch.cables.some((cable) => parseInJack(cable.toJack)?.port.kind === 'fusion_deliberate')
}

export interface ConnectJackOptions {
  readonly isAdmin?: boolean
  readonly peerEnabledPatches?: readonly PatchbayPatch[]
}

/**
 * Pure closed-sum jack compatibility checker mirroring `Patchbay_signal.validate_graph`,
 * `Patchbay_first_class.validate_turnless_cycles`, and `Patchbay_toml.authorize_write`.
 *
 * Feedback cycles crossing async Keeper/Group turn boundaries (`keeper:`, `group:`)
 * are allowed (governed by Sample & Hold), while 0-delay utility loops and turnless
 * `addon:` / `utility:` cycles (including across enabled peer patches via shared
 * `addon:` vertices) are rejected. Connecting to `addon:...in.act:<action>` requires
 * operator authority (`isAdmin`).
 */
export function canConnectJacks(
  fromJack: string,
  toJack: string,
  utilities: readonly PatchbayUtility[] = [],
  existingCables: readonly PatchbayCable[] = [],
  whenFilter = 'any',
  options?: ConnectJackOptions,
): JackCompatibility {
  const from = parseOutJack(fromJack)
  if (from === null) {
    return { ok: false, reason: 'invalid_from_jack' }
  }

  const toSplit = splitJackMarker(toJack, '.in.')
  if (toSplit === null) {
    return { ok: false, reason: 'invalid_to_jack' }
  }
  const rawTarget = parseModuleAddr(toSplit[0])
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
  if (from.owner.kind === 'schedule' && (to.target.kind !== 'keeper' || to.port.kind !== 'keeper_inbox')) {
    return { ok: false, reason: 'incompatible_module_port' }
  }

  const utilById = new Map(utilities.map((u) => [u.id, u]))

  const sourceSeat = from.owner.kind === 'utility' ? utilById.get(from.owner.id) : undefined
  const targetSeat = to.target.kind === 'utility' ? utilById.get(to.target.id) : undefined
  if (isFusionSeat(sourceSeat) || isFusionSeat(targetSeat)) {
    if (options?.isAdmin === false) return { ok: false, reason: 'operator_authority_required' }
    if (!isFusionSeat(sourceSeat) || !isFusionSeat(targetSeat) || sourceSeat.fusionPreset !== targetSeat.fusionPreset
      || sourceSeat.id === targetSeat.id || whenFilter !== 'any') return { ok: false, reason: 'incompatible_module_port' }
    const judge = targetSeat.kind === 'FUSION_JUDGE' || targetSeat.kind === 'FUSION_FINAL'
    const allowed = sourceSeat.kind === 'FUSION_INPUT' ? targetSeat.kind === 'FUSION_PANEL'
      : sourceSeat.kind === 'FUSION_PANEL' ? judge
      : (sourceSeat.kind === 'FUSION_JUDGE' || sourceSeat.kind === 'FUSION_FINAL') && (judge || targetSeat.kind === 'FUSION_OUTPUT')
    if (!allowed) return { ok: false, reason: 'incompatible_module_port' }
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
    case 'fusion':
      if (options?.isAdmin === false) return { ok: false, reason: 'operator_authority_required' }
      if (producedRefKinds(from.port).length === 0) return { ok: false, reason: 'incompatible_payload_ref' }
      break
    case 'keeper':
      if (to.port.kind !== 'keeper_inbox') {
        return { ok: false, reason: 'incompatible_module_port' }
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
      if (util.kind === 'JOIN') {
        if (to.port.kind !== 'utility_slot') {
          return { ok: false, reason: 'incompatible_module_port' }
        }
        if (!util.slots.includes(to.port.slot)) {
          return { ok: false, reason: 'undeclared_join_slot' }
        }
      } else if (to.port.kind !== 'utility_trigger') {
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

  if (existingCables.some((c) => c.fromJack === fromJack && c.toJack === toJack)) {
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

  const produced = producedRefKinds(from.port)
  const required = requiredRefKinds(to.port)
  for (const req of required) {
    if (!produced.includes(req)) {
      return { ok: false, reason: 'incompatible_payload_ref' }
    }
  }
  const trimmedFilter = whenFilter.trim()
  if (from.owner.kind === 'tool' && trimmedFilter.startsWith('tool:')) {
    const filterTool = trimmedFilter.slice('tool:'.length)
    if (!isBlank(filterTool) && filterTool !== from.owner.name) {
      return { ok: false, reason: 'conflicting_tool_filter' }
    }
  }
  if (trimmedFilter.startsWith('has_ref:')) {
    const refKind = parsePayloadRefKind(trimmedFilter.slice('has_ref:'.length))
    if (refKind !== null && !produced.includes(refKind)) {
      return { ok: false, reason: 'incompatible_payload_ref' }
    }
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
    case 'undeclared_join_slot':
      return '미등록 합류 항목'
    case 'undeclared_switch_branch':
      return '미등록 분기'
    case 'duplicate_cable':
      return '이미 연결됨'
    case 'combinational_cycle':
      return '즉시 순환 금지'
    case 'turnless_addon_cycle':
      return 'Add-on 즉시 순환 금지'
    case 'conflicting_tool_filter':
      return '도구 필터 불일치'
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
  if (from?.port.kind === 'stalled') return 'stalled'

  const utilById = new Map(utilities.map((u) => [u.id, u]))
  if (to?.target.kind === 'utility' && utilById.get(to.target.id)?.kind === 'JOIN') return 'join'
  if (from?.owner.kind === 'utility' && utilById.get(from.owner.id)?.kind === 'JOIN') return 'join'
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

function splitTopLevelCommas(expr: string): readonly string[] | null {
  const out: string[] = []
  let depth = 0
  let start = 0
  for (let i = 0; i < expr.length; i += 1) {
    const ch = expr[i]
    if (ch === '(') depth += 1
    else if (ch === ')') {
      depth -= 1
      if (depth < 0) return null
    } else if (ch === ',' && depth === 0) {
      out.push(expr.slice(start, i))
      start = i + 1
    }
  }
  if (depth !== 0) return null
  out.push(expr.slice(start))
  return out
}

export interface GateEvalContext {
  readonly groups: readonly PatchbayGroup[]
  readonly goalPhases?: ReadonlyMap<string, string>
}

export function evaluateGateState(raw: string | null, ctx: GateEvalContext): PatchbayGateState {
  if (raw === null) return 'open'
  const expr = raw.trim()
  if (expr.length === 0 || expr === 'true') return 'open'
  if (expr === 'false') return 'closed'
  if (expr === 'approval_clear') return 'open'

  if (expr.startsWith('not(') && expr.endsWith(')')) {
    const inner = evaluateGateState(expr.slice(4, -1), ctx)
    if (inner === 'open') return 'closed'
    if (inner === 'closed') return 'open'
    return 'dynamic'
  }

  if (expr.startsWith('all(') && expr.endsWith(')')) {
    const parts = splitTopLevelCommas(expr.slice(4, -1))
    if (parts === null || parts.length === 0) return 'dynamic'
    let sawDynamic = false
    for (const part of parts) {
      const state = evaluateGateState(part, ctx)
      if (state === 'closed') return 'closed'
      if (state === 'dynamic') sawDynamic = true
    }
    return sawDynamic ? 'dynamic' : 'open'
  }

  if (expr.startsWith('group_has_idle:')) {
    const gid = expr.slice('group_has_idle:'.length).trim()
    const group = ctx.groups.find((g) => g.id === gid)
    if (group === undefined) return 'dynamic'
    return group.members.some((m) => m.status === 'IDLE') ? 'open' : 'closed'
  }

  if (expr.startsWith('goal_phase:')) {
    const rest = expr.slice('goal_phase:'.length)
    const eq = rest.indexOf('=')
    if (eq <= 0) return 'dynamic'
    const goalId = rest.slice(0, eq).trim()
    const expected = rest.slice(eq + 1).trim().toLowerCase()
    const actual = ctx.goalPhases?.get(goalId)
    if (actual === undefined) return 'dynamic'
    return actual.toLowerCase() === expected ? 'open' : 'closed'
  }

  return 'dynamic'
}

export function wakeOptionsFor(cable: Pick<PatchbayCable, 'fromJack' | 'toJack'>): typeof WAKE_OPTIONS {
  const from = parseOutJack(cable.fromJack)
  const to = parseInJack(cable.toJack)
  if (from?.owner.kind === 'addon' && from.port.kind === 'addon_output'
      && to?.target.kind === 'keeper' && to.port.kind === 'keeper_inbox') return WAKE_OPTIONS
  return WAKE_OPTIONS.filter(option => option.mode !== 'STEER')
}

export function wakeModeToToml(mode: PatchbayWakeMode): 'steer' | 'now' | 'at_tick' | 'carry' {
  switch (mode) {
    case 'STEER':
      return 'steer'
    case 'NOW':
      return 'now'
    case 'AT_TICK':
      return 'at_tick'
    case 'CARRY':
      return 'carry'
  }
}

export function wakeModeFromToml(raw: string): PatchbayWakeMode | null {
  switch (raw) {
    case 'steer':
    case 'STEER':
      return 'STEER'
    case 'now':
    case 'NOW':
      return 'NOW'
    case 'at_tick':
    case 'AT_TICK':
      return 'AT_TICK'
    case 'carry':
    case 'CARRY':
      return 'CARRY'
    default:
      return null
  }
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
 * - Forces `operator_authority = true` whenever `patch.inserts` is non-empty
 *   or any cable targets `addon:...in.act:<action>`.
 * - Emits strictly allowed keys per utility kind (`join` -> `slots`, `gate` -> `gate`, `switch` -> `branches`).
 */
export function renderPatchToml(patch: PatchbayPatch): string {
  const effectiveAuthority = patchRequiresOperatorAuthority(patch)
  const archetype = parseLaneArchetype(patch.archetype ?? null)
  const cover = normalizeLaneCover(patch.cover ?? null)
  const lines: string[] = [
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
      case 'JOIN':
        lines.push('kind = "join"')
        lines.push(`slots = ${renderTomlStringArray(util.slots)}`)
        break
      case 'GATE':
        lines.push('kind = "gate"')
        lines.push(`gate = ${quoteTomlString(util.gate?.trim() || 'true')}`)
        break
      case 'FUSION_INPUT':
      case 'FUSION_PANEL':
      case 'FUSION_JUDGE':
      case 'FUSION_FINAL':
      case 'FUSION_OUTPUT':
        lines.push(`kind = ${quoteTomlString(util.kind.toLowerCase())}`)
        lines.push(`preset = ${quoteTomlString(util.fusionPreset)}`)
        if ('fusionMember' in util) lines.push(`seat = ${quoteTomlString(util.fusionMember)}`)
        break
      case 'SWITCH':
        lines.push('kind = "switch"')
        lines.push(`branches = ${renderTomlStringArray(util.branches)}`)
        break
    }
  }

  for (const cable of patch.cables) {
    lines.push('')
    lines.push('[[cables]]')
    lines.push(`id = ${quoteTomlString(cable.id)}`)
    lines.push(`from = ${quoteTomlString(cable.fromJack)}`)
    lines.push(`to = ${quoteTomlString(cable.toJack)}`)
    lines.push(`wake = ${quoteTomlString(wakeModeToToml(cable.wake))}`)
    lines.push(`when = ${quoteTomlString(cable.whenFilter.trim() || 'any')}`)
    lines.push(`exclude_actor = ${cable.excludeActor ? 'true' : 'false'}`)
    if (cable.gate !== null && cable.gate.trim().length > 0) {
      lines.push(`gate = ${quoteTomlString(cable.gate.trim())}`)
    }
  }

  for (const ins of patch.inserts) {
    lines.push('')
    lines.push('[[inserts]]')
    lines.push(`id = ${quoteTomlString(ins.id)}`)
    lines.push(`scope = ${quoteTomlString(ins.scope)}`)
    lines.push(`point = ${quoteTomlString(ins.point)}`)
    if (ins.addon !== null && ins.addon.trim().length > 0) {
      lines.push(`addon = ${quoteTomlString(ins.addon.trim())}`)
    }
    if (ins.gate !== null && ins.gate.trim().length > 0) {
      lines.push(`gate = ${quoteTomlString(ins.gate.trim())}`)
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
  const address = `utility:${utilityId}`
  const jackPrefix = `${address}.`
  return {
    ...patch,
    utilities: patch.utilities.filter((u) => u.id !== utilityId),
    cables: patch.cables.filter(
      (c) => !c.fromJack.startsWith(jackPrefix) && !c.toJack.startsWith(jackPrefix),
    ),
    mounted: (patch.mounted ?? []).filter((m) => m !== address),
    bays: (patch.bays ?? [])
      .map((bay) => ({ ...bay, modules: bay.modules.filter((m) => m !== address) }))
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

/**
 * Filter visible cables & highlighted module addresses when focusing a single Goal.
 */
export function filterPatchByGoal(
  patch: PatchbayPatch | null,
  groups: readonly PatchbayGroup[],
  goalId: string | null,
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
      moduleKeys.add(`group:${g.id}`)
      for (const m of g.members) moduleKeys.add(`keeper:${m.name}`)
    }
  }

  const cables = patch?.cables ?? []
  const goalToken = `goal:${goalId}`
  // Fixed-point expansion across cables connected to matching groups/goal filters.
  let changed = true
  while (changed) {
    changed = false
    for (const cable of cables) {
      const srcKey = extractJackModuleKey(cable.fromJack)
      const dstKey = extractJackModuleKey(cable.toJack)
      const touchesGoal =
        srcKey === goalToken
        || cable.whenFilter === goalToken
        || (cable.gate !== null && cable.gate.includes(`goal_phase:${goalId}=`))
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
    const srcKey = extractJackModuleKey(cable.fromJack)
    const dstKey = extractJackModuleKey(cable.toJack)
    return (
      cable.whenFilter === goalToken
      || (srcKey !== null && moduleKeys.has(srcKey))
      || (dstKey !== null && moduleKeys.has(dstKey))
    )
  })

  return { activeGroupIds: groupIds, activeModuleKeys: moduleKeys, visibleCables }
}

/**
 * The unsaved patch a template opens as: the template's own document under
 * an id no patch holds, switched off. The template's id is kept when it is
 * free. A template names role seats, so the patch stays off until the reader
 * has put modules in them and turns it on. The layout and the stored text
 * belong to the template's document and are left behind.
 */
export function patchFromTemplate(template: PatchbayTemplate, takenIds: Iterable<string>): PatchbayPatch {
  const taken = [...takenIds]
  const id = taken.includes(template.templateId) ? nextUniqueSlug(template.templateId, taken) : template.templateId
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
    case 'FUSION_INPUT': return 'Fusion 입력'
    case 'FUSION_PANEL': return 'Panel'
    case 'FUSION_JUDGE': return '1차 Judge'
    case 'FUSION_FINAL': return '최종 Judge'
    case 'FUSION_OUTPUT': return 'Fusion 결과'
    case 'JOIN':
      return '합류 대기'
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
      return '보드'
  }
}

export function humanFilterLabel(filter: string): string {
  switch (filter.trim()) {
    case '':
    case 'any':
      return '모든 신호'
    case 'verdict:approved':
      return '승인 판정만'
    case 'verdict:rejected':
      return '반려 판정만'
    case 'has_ref:task':
      return '작업 참조 포함'
    case 'has_ref:goal':
      return '목표 참조 포함'
    case 'has_ref:verification':
      return '검증 참조 포함'
    case 'has_ref:addon_output':
      return 'Add-on 출력 포함'
    case 'has_ref:board_post':
      return '보드 글 포함'
    case 'has_ref:schedule_occurrence':
      return '예약 회차 참조 포함'
    default:
      return filter
  }
}

/** The 통과 조건 that waits until no approval is pending: one name in every list and sentence. */
export const APPROVAL_CLEAR_LABEL = '승인 대기 없을 때'

/** The 통과 조건 that waits for an idle member, before the group is picked. */
export const GROUP_HAS_IDLE_LABEL = '그룹에 쉬는 Keeper 있을 때'

export function humanGateLabel(
  raw: string | null,
  groupNameById?: ReadonlyMap<string, string>,
): string {
  if (raw === null) return '항상 통과'
  const expr = raw.trim()
  if (expr === '' || expr === 'true') return '항상 통과'
  if (expr === 'false') return '항상 차단'
  if (expr === 'approval_clear') return APPROVAL_CLEAR_LABEL
  if (expr.startsWith('group_has_idle:')) {
    const gid = expr.slice('group_has_idle:'.length).trim()
    const name = groupNameById?.get(gid) ?? gid
    return `${name}에 쉬는 Keeper 있을 때`
  }
  if (expr.startsWith('not(') && expr.endsWith(')')) {
    return `제외: ${humanGateLabel(expr.slice(4, -1), groupNameById)}`
  }
  if (expr.startsWith('goal_phase:')) {
    const rest = expr.slice('goal_phase:'.length)
    const eq = rest.indexOf('=')
    if (eq > 0) return `목표 ${rest.slice(0, eq)}가 ${goalPhaseLabelKo(rest.slice(eq + 1))} 단계일 때`
  }
  return expr
}

export function shortPortLabel(port: string): string {
  switch (port) {
    case 'post_published': return '게시글 발행'
    case 'comment_published': return '댓글 발행'
    case 'upvoted': return '추천'
    case 'deliberate': return '심의 요청'
    case 'settled': return '심의 완료'
    case 'degraded': return '심의 미완료'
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
    case 'turn_closed':
      return '턴 종료'
    case 'tick':
      return '예약 시각 도래'
    case 'all_idle':
      return '전원 대기'
    case 'stalled':
      return '정체'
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
    case 'dispatch_one':
      return '쉬는 Keeper 1명'
    case 'route_owner':
      return '원 작성자'
    case 'broadcast':
      return '그룹 전체'
    case 'trigger':
      return '입력'
    case 'refresh':
      return '새로고침'
    default:
      if (port.startsWith('quorum:')) return `${port.slice('quorum:'.length)}명 합동`
      if (port.startsWith('slot:')) return humanTokenLabel(port.slice('slot:'.length))
      if (port.startsWith('branch:')) return humanTokenLabel(port.slice('branch:'.length))
      if (port.startsWith('act:')) return `실행: ${port.slice('act:'.length)}`
      if (port.startsWith('action_completed:')) return `완료: ${port.slice('action_completed:'.length)}`
      return humanTokenLabel(port)
  }
}

export function humanModuleTitle(
  addr: ParsedModuleAddr,
  groupNameById?: ReadonlyMap<string, string>,
  utilById?: ReadonlyMap<string, PatchbayUtility>,
): string {
  switch (addr.kind) {
    case 'fusion':
      return `Fusion ${addr.id}`
    case 'domain':
      return addr.source === 'board' && addr.subBoard !== undefined
        ? `보드 ${addr.subBoard}`
        : domainSourceLabel(addr.source)
    case 'goal':
      return `목표 ${addr.id}`
    case 'group':
      return groupNameById?.get(addr.id) ?? addr.id
    case 'keeper':
      return addr.name
    case 'tool':
      return addr.name.replace(/^(masc_|music_)/, '').replace(/_/g, ' ')
    case 'schedule':
      return addr.id
    case 'addon':
      return addr.installationId
    case 'utility': {
      const util = utilById?.get(addr.id)
      return util ? utilityKindLabel(util.kind) : addr.id
    }
  }
}

export function shortJackLabel(
  jack: string,
  groupNameById?: ReadonlyMap<string, string>,
  utilById?: ReadonlyMap<string, PatchbayUtility>,
): string {
  const out = parseOutJack(jack)
  if (out !== null) {
    const portSuffix = jack.slice(jack.lastIndexOf('.out.') + 5)
    const mod = humanModuleTitle(out.owner, groupNameById, utilById)
    if (out.port.kind === 'goal_event') {
      const event = out.port.event
      const label = event === 'criterion_reviewed' ? '성공조건 심사'
        : event === 'phase_changed' ? '단계 변경' : GOAL_PHASE_LABELS[event]
      return `${mod} · ${label}`
    }
    const port = shortPortLabel(portSuffix)
    if (out.owner.kind === 'domain') {
      if (portSuffix === 'all') return `${mod} 전체`
      return out.owner.source === 'board' ? `${mod} · ${port}` : port
    }
    return `${mod} · ${port}`
  }
  const inp = parseInJack(jack)
  if (inp !== null) {
    const portSuffix = jack.slice(jack.lastIndexOf('.in.') + 4)
    const mod = humanModuleTitle(inp.target, groupNameById, utilById)
    const port = shortPortLabel(portSuffix)
    if (inp.target.kind === 'group') return `${mod} (${port})`
    if (inp.target.kind === 'utility' && portSuffix === 'trigger') return mod
    return `${mod} · ${port}`
  }
  return jack
}

export function describeCableFlow(
  cable: PatchbayCable,
  groupNameById: ReadonlyMap<string, string>,
  utilById: ReadonlyMap<string, PatchbayUtility>,
): string {
  const fromText = shortJackLabel(cable.fromJack, groupNameById, utilById)
  const toText = shortJackLabel(cable.toJack, groupNameById, utilById)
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
    const suffix = jack.slice(jack.lastIndexOf('.out.') + 5)
    const port = shortPortLabel(suffix)
    if (out.owner.kind === 'domain') return shortJackLabel(jack)
    if (out.owner.kind === 'utility') {
      const util = utilById.get(out.owner.id)
      if (util?.kind === 'JOIN') return `${util.slots.map(humanTokenLabel).join('+')} 합류`
      if (util?.kind === 'SWITCH') return `${port} 분기`
      return '조건 통과'
    }
    if (out.owner.kind === 'tool') return `${humanModuleTitle(out.owner)} ${port}`
    if (out.owner.kind === 'addon') return `${out.owner.installationId} ${port}`
    if (suffix === 'all') return `${humanModuleTitle(out.owner, groupNameById)} 결과`
    // Many Keepers or groups can send the same event to one place; the sender tells their chips apart.
    return `${humanModuleTitle(out.owner, groupNameById)} ${port}`
  }

  const compactTo = (jack: string): string => {
    const inp = parseInJack(jack)
    if (inp === null) return jack
    const suffix = jack.slice(jack.lastIndexOf('.in.') + 4)
    const port = shortPortLabel(suffix)
    if (inp.target.kind === 'group') {
      const name = groupNameById.get(inp.target.id) ?? inp.target.id
      if (inp.port.kind === 'group_route_owner') return `${name} (원 작성자)`
      if (inp.port.kind === 'group_quorum') return `${name} (${inp.port.required}명 합동)`
      if (inp.port.kind === 'group_broadcast') return `${name} (그룹 전체)`
      return `${name} (쉬는 Keeper 1명)`
    }
    if (inp.target.kind === 'utility') {
      const util = utilById.get(inp.target.id)
      if (util?.kind === 'JOIN') return `합류 (${port})`
      return util ? utilityKindLabel(util.kind) : inp.target.id
    }
    if (inp.target.kind === 'addon') return `${inp.target.installationId} ${port}`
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
        const to = compactTo(nextCable.toJack)
        chips.push({
          id: `${cable.id}+${nextCable.id}`,
          index: chips.length + 1,
          label: `${from} → ${to}`,
          from,
          to,
          detail: `${describeCableFlow(cable, groupNameById, utilById)} → ${shortJackLabel(nextCable.toJack, groupNameById, utilById)}`,
          primaryCableId: cable.id,
          cableIds: [cable.id, nextCable.id],
          signal: classifyCableSignal(cable, utilities),
        })
        continue
      }
    }

    consumed.add(cable.id)
    const from = compactFrom(cable.fromJack)
    const to = compactTo(cable.toJack)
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
    utilities: [],
    cables: [],
    inserts: [],
  }
  return { ...base, toml: renderPatchToml(base) }
}

/* ── Honest 4-State Temporal Signal Flow Classifier ─────────────────── */

export const LIVE_SIGNAL_WINDOW_SEC = 45

export type CableFlowState = 'live' | 'warm' | 'standby' | 'silent' | 'blocked' | 'stalled'

export interface TemporalFlowContext {
  readonly nowSec: number
  readonly hasNewDispatch: boolean
  readonly groups: readonly PatchbayGroup[]
  /** The server says nothing rings the cable's sending jack. False when it says something does, or says nothing. */
  readonly fromJackSilent: boolean
}

function isTargetBusyOnSubject(
  toJack: string,
  subjectKey: string | null,
  groups: readonly PatchbayGroup[],
): boolean {
  if (subjectKey === null || subjectKey.trim().length === 0) return false
  const parsed = parseInJack(toJack)
  if (parsed === null) return false
  if (parsed.target.kind === 'group') {
    const groupId = parsed.target.id
    const group = groups.find((g) => g.id === groupId)
    if (group === undefined) return false
    const hasBusy = group.members.some((m) => m.status === 'BUSY')
    if (!hasBusy) return false
    return group.inboxItems.some((it) => it.subjectKey === subjectKey)
  }
  if (parsed.target.kind === 'keeper') {
    const keeperName = parsed.target.name
    for (const g of groups) {
      if (
        g.members.some((m) => m.name === keeperName && m.status === 'BUSY')
        && g.inboxItems.some((it) => it.subjectKey === subjectKey)
      ) {
        return true
      }
    }
  }
  return false
}

/**
 * Classifies a cable's honest visual flow state without 24/7 fake moving dots:
 * - `blocked`: closed Gate condition.
 * - `live`: new dispatch, fired within `LIVE_SIGNAL_WINDOW_SEC`,
 *   or target Group/Keeper is `BUSY` with `lastSubjectKey` in-flight.
 * - `stalled`: `.out.stalled` cable with an observed stall record.
 * - `warm`: has prior firing history (`lastFiredAt`, `lastDigest`, or `lastSubjectKey`),
 *   rendered as a crisp static curve with NO moving beads.
 * - `silent`: never passed, and the server says nothing rings its sending jack, so no first signal comes.
 * - `standby`: connected, awaiting its first signal.
 */
export function classifyCableTemporalState(
  cable: Pick<PatchbayCable, 'toJack' | 'lastDigest' | 'lastSubjectKey' | 'lastFiredAt'>,
  kind: PatchbaySignalKind,
  gateState: PatchbayGateState,
  ctx: TemporalFlowContext,
): CableFlowState {
  const hasHistory = cableHasPassed(cable)
  // A jack nothing rings holds no signal for a gate to stop, so opening the gate would not help.
  if (ctx.fromJackSilent && !hasHistory) return 'silent'
  if (kind === 'gate' && gateState === 'closed') return 'blocked'
  if (ctx.hasNewDispatch) return 'live'

  const firedAt = typeof cable.lastFiredAt === 'number' && Number.isFinite(cable.lastFiredAt)
    ? cable.lastFiredAt
    : null
  const subject = cable.lastSubjectKey != null && cable.lastSubjectKey.trim().length > 0
    ? cable.lastSubjectKey.trim()
    : null

  if (kind === 'stalled' && hasHistory) return 'stalled'

  if (firedAt !== null) {
    const ageSec = ctx.nowSec - firedAt
    if (ageSec >= -5 && ageSec <= LIVE_SIGNAL_WINDOW_SEC) return 'live'
  }
  if (isTargetBusyOnSubject(cable.toJack, subject, ctx.groups)) return 'live'
  if (hasHistory) return 'warm'
  return 'standby'
}

/** Whether the server kept a record of a signal passing the cable. The 통과 이력 of the drawing reads this. */
export function cableHasPassed(cable: Pick<PatchbayCable, 'lastDigest' | 'lastSubjectKey' | 'lastFiredAt'>): boolean {
  return (typeof cable.lastFiredAt === 'number' && Number.isFinite(cable.lastFiredAt))
    || cable.lastDigest !== null
    || (cable.lastSubjectKey != null && cable.lastSubjectKey.trim().length > 0)
}

/** What a cable or a jack is called when the server says nothing rings its sending jack. */
export const SILENT_JACK_WORD = '울리지 않음'
/** Why such a cable waits for nothing, in a sentence. */
export const SILENT_JACK_REASON = '이 잭은 지금 울릴 수 없어요'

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
    case 'blocked':
      return '차단됨'
    case 'stalled':
      return '정체'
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

export function formatLastActivityKo(
  cable: Pick<PatchbayCable, 'lastDigest' | 'lastSubjectKey' | 'lastFiredAt'>,
  nowSec: number,
): string | null {
  const subject = cable.lastSubjectKey != null && cable.lastSubjectKey.trim().length > 0
    ? cable.lastSubjectKey.trim()
    : null
  const rel = formatRelativeTimeKo(cable.lastFiredAt, nowSec)
  if (subject !== null && rel !== null) return `마지막 통과: ${subject} · ${rel}`
  if (subject !== null) return `마지막 통과: ${subject}`
  if (rel !== null) return `마지막 통과: ${rel}`
  if (cable.lastDigest !== null) return '통과 이력 있음'
  return null
}

/* ── Zero-DSL Structured Korean Dropdown Codecs (Gate / Filter / Hook) ─ */

const GOAL_PHASE_LABELS: Record<GoalPhase, string> = {
  Executing: '실행 중',
  Verifying: '검증 중',
  Awaiting_confirmation: '확인 대기',
  Blocked: '차단됨',
  Paused: '일시 정지',
  Completed: '완료',
  Dropped: '중단',
}

/** Goal jacks and gate conditions use the same lowercase wire phases. */
export const GOAL_PHASE_OPTIONS = GOAL_PHASES.map((phase) => ({
  phase, value: phase.toLowerCase(), label: GOAL_PHASE_LABELS[phase],
}))

export const DEFAULT_GOAL_PHASE = 'executing'

function goalPhaseLabelKo(phase: string): string {
  const match = GOAL_PHASE_OPTIONS.find((opt) => opt.value.toLowerCase() === phase.trim().toLowerCase())
  return match?.label ?? phase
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
  const trimmed = (raw ?? '').trim()
  if (trimmed === '' || trimmed === 'true') {
    return { kind: 'always_open', negated: false, groupId: '', goalId: '', phase: DEFAULT_GOAL_PHASE, raw: trimmed }
  }
  if (trimmed === 'false') {
    return { kind: 'always_closed', negated: false, groupId: '', goalId: '', phase: DEFAULT_GOAL_PHASE, raw: trimmed }
  }
  let body = trimmed
  let negated = false
  if (body.startsWith('not(') && body.endsWith(')')) {
    const inner = body.slice(4, -1).trim()
    const parts = splitTopLevelCommas(inner)
    if (parts !== null && parts.length === 1) {
      body = inner
      negated = true
    }
  }
  if (body === 'approval_clear') {
    return { kind: 'approval_clear', negated, groupId: '', goalId: '', phase: DEFAULT_GOAL_PHASE, raw: trimmed }
  }
  if (body.startsWith('group_has_idle:')) {
    const groupId = body.slice('group_has_idle:'.length).trim()
    if (groupId.length > 0 && !groupId.includes(')') && !groupId.includes(',')) {
      return { kind: 'group_has_idle', negated, groupId, goalId: '', phase: DEFAULT_GOAL_PHASE, raw: trimmed }
    }
  }
  if (body.startsWith('goal_phase:')) {
    const rest = body.slice('goal_phase:'.length)
    const eq = rest.indexOf('=')
    if (eq > 0 && !rest.includes(')') && !rest.includes(',')) {
      const goalId = rest.slice(0, eq).trim()
      const phase = rest.slice(eq + 1).trim()
      if (goalId.length > 0 && phase.length > 0) {
        return { kind: 'goal_phase', negated, groupId: '', goalId, phase, raw: trimmed }
      }
    }
  }
  return { kind: 'custom', negated: false, groupId: '', goalId: '', phase: DEFAULT_GOAL_PHASE, raw: trimmed }
}

export function encodeGateExpr(expr: ParsedGateExpr, optional = false): string | null {
  let core: string
  switch (expr.kind) {
    case 'always_open':
      return optional && !expr.negated ? null : (expr.negated ? 'false' : 'true')
    case 'always_closed':
      return expr.negated ? 'true' : 'false'
    case 'approval_clear':
      core = 'approval_clear'
      break
    case 'group_has_idle': {
      const gid = expr.groupId.trim()
      if (gid.length === 0) return optional ? null : 'true'
      core = `group_has_idle:${gid}`
      break
    }
    case 'goal_phase': {
      const goalId = expr.goalId.trim()
      const phase = expr.phase.trim() || DEFAULT_GOAL_PHASE
      if (goalId.length === 0) return optional ? null : 'true'
      core = `goal_phase:${goalId}=${phase}`
      break
    }
    case 'custom': {
      const custom = expr.raw.trim()
      return custom.length === 0 ? (optional ? null : 'true') : custom
    }
  }
  return expr.negated ? `not(${core})` : core
}

export type ParsedFilterKind =
  | 'any'
  | 'verdict_approved'
  | 'verdict_rejected'
  | 'has_ref_task'
  | 'has_ref_goal'
  | 'has_ref_verification'
  | 'has_ref_addon_output'
  | 'tool'
  | 'goal'
  | 'custom'

export interface ParsedFilterExpr {
  readonly kind: ParsedFilterKind
  readonly value: string
  readonly raw: string
}

export function parseFilterExpr(raw: string): ParsedFilterExpr {
  const trimmed = raw.trim()
  switch (trimmed) {
    case '':
    case 'any':
      return { kind: 'any', value: '', raw: 'any' }
    case 'verdict:approved':
      return { kind: 'verdict_approved', value: '', raw: trimmed }
    case 'verdict:rejected':
      return { kind: 'verdict_rejected', value: '', raw: trimmed }
    case 'has_ref:task':
      return { kind: 'has_ref_task', value: '', raw: trimmed }
    case 'has_ref:goal':
      return { kind: 'has_ref_goal', value: '', raw: trimmed }
    case 'has_ref:verification':
      return { kind: 'has_ref_verification', value: '', raw: trimmed }
    case 'has_ref:addon_output':
      return { kind: 'has_ref_addon_output', value: '', raw: trimmed }
    default:
      if (trimmed.startsWith('tool:')) {
        return { kind: 'tool', value: trimmed.slice('tool:'.length).trim(), raw: trimmed }
      }
      if (trimmed.startsWith('goal:')) {
        return { kind: 'goal', value: trimmed.slice('goal:'.length).trim(), raw: trimmed }
      }
      return { kind: 'custom', value: trimmed, raw: trimmed }
  }
}

export function encodeFilterExpr(expr: ParsedFilterExpr): string {
  switch (expr.kind) {
    case 'any':
      return 'any'
    case 'verdict_approved':
      return 'verdict:approved'
    case 'verdict_rejected':
      return 'verdict:rejected'
    case 'has_ref_task':
      return 'has_ref:task'
    case 'has_ref_goal':
      return 'has_ref:goal'
    case 'has_ref_verification':
      return 'has_ref:verification'
    case 'has_ref_addon_output':
      return 'has_ref:addon_output'
    case 'tool':
      return expr.value.trim().length > 0 ? `tool:${expr.value.trim()}` : 'any'
    case 'goal':
      return expr.value.trim().length > 0 ? `goal:${expr.value.trim()}` : 'any'
    case 'custom':
      return expr.raw.trim() || 'any'
  }
}

export type HookPointKind =
  | 'before_tool'
  | 'after_tool'
  | 'before_turn'
  | 'after_turn'
  | 'before_transition'
  | 'custom'

export const HOOK_POINT_OPTIONS: readonly { readonly kind: Exclude<HookPointKind, 'custom'>; readonly label: string; readonly needsTool: boolean }[] = [
  { kind: 'before_tool', label: '도구 실행 전', needsTool: true },
  { kind: 'after_tool', label: '도구 실행 후', needsTool: true },
  { kind: 'before_turn', label: '턴 시작 전', needsTool: false },
  { kind: 'before_transition', label: '상태 변경 전', needsTool: false },
]

export interface ParsedHookPoint {
  readonly kind: HookPointKind
  readonly toolName: string
  readonly raw: string
}

export function parseHookPoint(raw: string): ParsedHookPoint {
  const trimmed = raw.trim()
  if (trimmed === 'before_tool' || trimmed === 'before_tool:*') {
    return { kind: 'before_tool', toolName: '*', raw: trimmed }
  }
  if (trimmed === 'after_tool' || trimmed === 'after_tool:*') {
    return { kind: 'after_tool', toolName: '*', raw: trimmed }
  }
  if (trimmed.startsWith('before_tool:')) {
    const toolName = trimmed.slice('before_tool:'.length).trim()
    return { kind: 'before_tool', toolName: toolName || '*', raw: trimmed }
  }
  if (trimmed.startsWith('after_tool:')) {
    const toolName = trimmed.slice('after_tool:'.length).trim()
    return { kind: 'after_tool', toolName: toolName || '*', raw: trimmed }
  }
  if (trimmed === 'before_turn' || trimmed === 'after_turn' || trimmed === 'before_transition') {
    return { kind: trimmed, toolName: '', raw: trimmed }
  }
  return { kind: 'custom', toolName: '', raw: trimmed }
}

export function encodeHookPoint(parsed: ParsedHookPoint): string {
  switch (parsed.kind) {
    case 'before_tool': {
      const t = parsed.toolName.trim()
      return t.length > 0 && t !== '*' ? `before_tool:${t}` : 'before_tool'
    }
    case 'after_tool': {
      const t = parsed.toolName.trim()
      return t.length > 0 && t !== '*' ? `after_tool:${t}` : 'after_tool'
    }
    case 'before_turn':
    case 'after_turn':
    case 'before_transition':
      return parsed.kind
    case 'custom':
      return parsed.raw.trim() || 'before_turn'
  }
}

export function humanHookPointLabel(raw: string): string {
  const p = parseHookPoint(raw)
  const cleanTool = (name: string) => (name === '*' || name === '' ? '모든 도구' : name.replace(/^(masc_|music_)/, '').replace(/_/g, ' '))
  switch (p.kind) {
    case 'before_tool':
      return `도구 실행 전 · ${cleanTool(p.toolName)}`
    case 'after_tool':
      return `도구 실행 후 · ${cleanTool(p.toolName)}`
    case 'before_turn':
      return '턴 시작 전'
    case 'after_turn':
      return '턴 종료 후'
    case 'before_transition':
      return '상태 변경 전'
    case 'custom':
      return p.raw || '사용자 지정 시점'
  }
}

export function humanHookScopeLabel(
  scope: string,
  groupNameById?: ReadonlyMap<string, string>,
): string {
  const trimmed = scope.trim()
  if (trimmed === 'all' || trimmed === 'workspace' || trimmed === '*' || trimmed === '') return '전체 워크스페이스'
  if (trimmed.startsWith('group:')) {
    const gid = trimmed.slice('group:'.length)
    return groupNameById?.get(gid) ?? gid
  }
  if (trimmed.startsWith('tool:')) {
    return `도구 · ${trimmed.slice('tool:'.length).replace(/^(masc_|music_)/, '').replace(/_/g, ' ')}`
  }
  if (trimmed.startsWith('keeper:')) {
    return `Keeper · ${trimmed.slice('keeper:'.length)}`
  }
  return trimmed
}
