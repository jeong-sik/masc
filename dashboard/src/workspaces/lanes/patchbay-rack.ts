/**
 * Native MASC Modular Workflow Patchbay (`Lanes -> 패치베이`, v5).
 *
 * - Strictly `<= 2` compact header bars (Bar 1 controls + metrics;
 *   Bar 2 single-row flow chips swapping in-place to Cable / Armed inspector).
 * - Zero raw code DSL inputs (structured Korean dropdown builders for Gate, Filter).
 * - Honest temporal signal flow: each cable is drawn in the one state `classifyCableTemporalState` gives it.
 * - Distinct A2 receptor (`↓ 받음`) vs emitter (`↑ 내보냄`) sockets + unified bidirectional
 *   Plugin cards (zero duplicate cards, zero cable-over-text overlap inside central corridor).
 * - 1-step Preset Keeper Role Assignment Sheet (`saveKeeperGroup -> setKeeperGroup -> savePatch`).
 */

import { PopoverMenu, type PopoverMenuControls } from '../../components/primitives/popover-menu'
import { useFocusScope } from '../../../design-system/headless-react/use-focus-scope'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { ShellIcon } from '../../shell/icons'
import { markViewSynced } from '../../core/observer'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { Webhook, Zap } from 'lucide-react'
import {
  fetchLaneAddonWebhooks,
  isDynamicWebhookPackage,
  POKE_ARMED_LABEL,
  pokeInboundWebhook,
  pokeReceiptLabel,
  webhookSelectionKey,
  signalTransportForBinding,
  protocolShortLabel,
  signalTransportLabelForPort,
  type WebhookBindingInventory,
  type WebhookDeclarationInventory,
  type WebhookInventoryPayload,
  type WebhookInventoryRead,
} from '../runtime/addon-webhooks'
import {
  PatchbayWebhooksDrawer,
  type PatchbayWebhooksDrawerTab,
} from './patchbay-webhooks-drawer'
import type { WizardPatchActionOutcome, WizardPatchActionTarget, WizardPatchTarget, WizardWireOutcome } from './patchbay-trigger-wizard'
import { addonSettingsPath, entityPath, ROUTE, type PatchbayPractice, type PatchbayTriggersRequest } from '../../routes/paths'
import {
  lazy,
  Suspense,
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type PointerEvent as ReactPointerEvent,
  type SetStateAction,
  type SyntheticEvent,
} from 'react'
import { dismissShellToast, pushShellToast } from '../../shell/shell-state'
import type { GoalItem } from '../work/types'
import { PresetRoles, presetRoster } from './patchbay-preset-roles'
import { FoldedDiagram, RackDiagram } from './patchbay-diagram-view'
import { CablePassageLog, PASSAGE_RECORD_FAILED } from './patchbay-cable-passages'
import {
  AI_COVER_EXHAUSTED_NOTE,
  isAiCoverQuotaExhausted,
  LaneHeadPopover,
  LaneHeadTile,
  tripAiCoverQuotaCircuitBreaker,
  type LaneHeadSize,
} from './lane-head-tile'
import {
  LANE_ARCHETYPE_META,
  parseLaneArchetype,
  resolvePatchIdentity,
  type LaneArchetype,
} from './lane-identity'
import {
  PatchbayCablesSvg,
  type GhostWireState,
  type JackShelf,
  type Point2D,
} from './patchbay-cables-svg'
import {
  KeeperNowCard,
  keeperCardFacts,
  wakeModeText,
  type InboundCables,
  type KeeperNowIndex,
} from './patchbay-keeper-card'
import type { KeeperTurnsObservation } from '../keepers/turn-elapsed'
import { KeeperChip } from './patchbay-keeper-progress'
import { ShelfMoreCue } from './patchbay-shelf-cue'
import { forgetUnsavedPatch, keepUnsavedPatch, unsavedPatch } from './patchbay-drafts'
import { usePatchbayLiveReread } from './patchbay-live'
import { loopOf, LoopNotice } from './patchbay-loop-notice'
import { useJackDrag } from './patchbay-jack-drag'
import {
  inJack,
  moduleAddrKey,
  outJack,
  parseModuleAddr,
  splitInJack,
  splitOutJack,
  validatePatchSlug,
  type InPortName,
} from './patchbay-address'
import {
  buildFlowSummaryChips,
  cableFlowStateLabel,
  cableTouches,
  canConnectJacks,
  createEmptyPatch,
  describeCableFlow,
  DOMAIN_SOURCES,
  encodeFilterExpr,
  encodeGateExpr,
  evaluateGateState,
  extractJackModuleKey,
  filterPatchByGoal,
  cableSignature,
  formatCableRecordKo,
  DEFAULT_GOAL_PHASE,
  GOAL_PHASE_OPTIONS,
  humanFilterLabel,
  humanGateLabel,
  humanToolName,
  APPROVAL_CLEAR_LABEL,
  GROUP_HAS_IDLE_LABEL,
  isGoalSource,
  isFusionSeat,
  newCable,
  nextFreePatchId,
  nextUniqueSlug,
  patchFromTemplate,
  templateDraftId,
  parseFilterExpr,
  parseGateExpr,
  cableDelivery,
  carriesGuest,
  parseInJack,
  parseOutJack,
  parseSwitchBranches,
  patchRequiresOperatorAuthority,
  portLabelOn,
  rejectReasonCode,
  removeUtilityFromPatch,
  removeWalkFromPatch,
  renderPatchToml,
  shortJackLabel,
  shortPortLabel,
  TOOL_RESULT_PORTS,
  utilityKindLabel,
  wakeOptionsFor,
  type GateEvalContext,
  type ParsedFilterKind,
  type ParsedGateKind,
  type PatchbayAddonPort,
  type PatchbayCable,
  type PatchbayCategoryFilter,
  type PatchbayControlKind,
  type PatchbayGroup,
  type PatchbayMemberStatus,
  type PatchbayOutJack,
  type PatchbayPatch,
  type PatchbayRefusedFile,
  type PatchbaySnapshot,
  type PatchbayTemplate,
  type PatchbayToolPort,
  type PatchbayUtility,
  type PatchbayWalk,
  SILENT_JACK_REASON,
  SILENT_JACK_WORD,
} from './patchbay-model'
import { usePresetOutputs } from './patchbay-preset-outputs'
import { IT_STUDIO_TEMPLATE_ID, PatchbayPracticeBar } from './patchbay-practice'
import {
  buildPresetPreviewGroups,
  findPatchbayPreset,
  PATCHBAY_PRESET_CATEGORIES,
  resolvePatchbayPresets,
  type PatchbayPreset,
} from './patchbay-presets'
import {
  applyWalkthroughStepAutofill,
  BASIC_HANDOFF_TRACK,
  buildWalkthroughSandboxGroups,
  createHandoffExample,
  createWalkthroughSandboxPatch,
  evaluateWalkthroughProgress,
  findWalkthroughTrack,
  HANDOFF_SOURCE,
  mergeWalkthroughTools,
  missingWalkthroughGroupIds,
  PATCHBAY_WALKTHROUGH_TRACKS,
  type WalkthroughPulseRequest,
  type WalkthroughTrack,
  type WalkthroughTrackId,
  WALKTHROUGH_AI_COVER_NOTE,
  walkthroughKeepBlockedCopy,
} from './patchbay-walkthrough'
import { defaultPatchbayTransport, type PatchbayTransport } from './patchbay-relay'
import { defaultRackMode, onShelf, rackScopeOf, unusedOnShelf, type RackMode } from './patchbay-rack-scope'
import { refusedReasonLabel } from './patchbay-refused-reason'
import { onlyReviews, WalkCard } from './patchbay-walk-card'
import { WalkCreateForm, WalkForm, type WalkChange } from './patchbay-walk-form'
import { walkLawText, walkRefusalsMessage, type WalkLaw, type WalkRefusal } from './patchbay-walk-law'
import {
  hiddenIn,
  hiddenModulesByPatch,
  moduleListItems,
  shownScope,
  withModuleHidden,
  withOnlyWired,
  withoutPatch,
} from './patchbay-hidden-modules'
import { ModuleSummaryLayer, useModuleSummary, type ModuleSummaryInput } from './patchbay-module-summary'
import {
  chipBlockedReasons,
  chipFlowState,
  drawnCableStates,
  inactiveOutput,
  jackRingsFor,
  PATCH_STATUS_SEPARATOR,
  patchStatusSentence,
  patchStatusTail,
  patchListLine,
  readPatchStatus,
} from './patchbay-rack-status'
import {
  traceCablePulse,
  traceSignalFlow,
  type SignalWave,
} from './patchbay-signal-flow'
import { cablesWithActivity, recordSavedPatch, useCableActivity } from './patchbay-cable-activity'
import type { SeatedKeeper, StageRoster } from './patchbay-stage-keepers'
import type { SeatOccupant } from './patchbay-stage-reseat'
import { PatchbayStageView } from './patchbay-stage-view'
import { PatchbayGroupChecks } from './patchbay-group-checks'
import { memberQualification, qualificationNote, qualificationRank } from './patchbay-group-qualification'
import { readKeeperIdentityConnections, useKeeperIdentityConnections } from '../keepers/keeper-identity-connections'
import './patchbay.css'

const CIRCLED_NUMS = ['①', '②', '③', '④', '⑤', '⑥', '⑦', '⑧', '⑨', '⑩', '⑪', '⑫'] as const
const VISIBLE_FLOW_CHIPS_DEFAULT = 4

const CATEGORY_TABS: readonly { readonly id: PatchbayCategoryFilter; readonly label: string }[] = [
  { id: 'all', label: '전체' },
  { id: 'goals', label: '목표' },
  { id: 'tools', label: '도구' },
  { id: 'plugins', label: 'Add-on' },
  { id: 'groups', label: '그룹' },
]

const GROUP_DEFAULT_OUT_PORTS: readonly string[] = [
  'task_submitted',
  'task_created',
  'verdict_approved',
  'verdict_rejected',
  'verdict_stopped',
  'approval_requested',
  'approval_approved',
  'approval_rejected',
  'all_idle',
]

const KEEPER_DEFAULT_OUT_PORTS: readonly string[] = [
  'turn_closed',
  'approval_requested',
  'approval_approved',
  'approval_rejected',
]

/** How a walk ends: with an answer, with its reviewer's refusal, or without either. */
const WALK_OUT_PORTS: readonly string[] = ['answered', 'blocked', 'failed']

/** A Keeper sends this when a Slack guest writes to it. A Keeper lists it once a cable plugs either of its guest jacks. */
const GUEST_MESSAGE_PORT = 'guest_message'

/** A check's endings. Only a group with check definitions, and its members, list these: a run starts nowhere else. */
const CHECK_OUT_PORTS: readonly string[] = ['check_passed', 'check_failed', 'check_stopped', 'check_invalid']

const FILTER_KIND_OPTIONS: readonly { readonly kind: Exclude<ParsedFilterKind, 'custom'>; readonly label: string }[] = [
  { kind: 'any', label: '모든 신호' },
  { kind: 'verdict_approved', label: '승인 판정만' },
  { kind: 'verdict_rejected', label: '반려 판정만' },
  { kind: 'has_ref_task', label: '작업 첨부됨' },
  { kind: 'has_ref_goal', label: '목표 첨부됨' },
  { kind: 'has_ref_verification', label: '검증 첨부됨' },
  { kind: 'has_ref_addon_output', label: 'Add-on 출력' },
  { kind: 'tool', label: '특정 도구' },
  { kind: 'goal', label: '특정 목표' },
]

const GATE_KIND_OPTIONS: readonly { readonly kind: Exclude<ParsedGateKind, 'custom'>; readonly label: string }[] = [
  { kind: 'always_open', label: '항상 통과' },
  { kind: 'group_has_idle', label: GROUP_HAS_IDLE_LABEL },
  { kind: 'approval_clear', label: APPROVAL_CLEAR_LABEL },
  { kind: 'goal_phase', label: '목표 단계 일치' },
  { kind: 'always_closed', label: '항상 차단' },
]

const CABLE_GATE_KIND_OPTIONS: readonly { readonly kind: Exclude<ParsedGateKind, 'custom'>; readonly label: string }[] = [
  { kind: 'always_open', label: '조건 없음' },
  { kind: 'group_has_idle', label: GROUP_HAS_IDLE_LABEL },
  { kind: 'approval_clear', label: APPROVAL_CLEAR_LABEL },
  { kind: 'goal_phase', label: '목표 단계 일치' },
  { kind: 'always_closed', label: '항상 차단' },
]

export interface PatchbayRackProps {
  /** The host mounts a separate rack for each practice address. */
  readonly practice?: PatchbayPractice | null
  readonly isAdmin: boolean
  readonly canWrite: boolean
  readonly goals?: readonly GoalItem[]
  readonly keeperNames?: readonly string[]
  readonly personalKeepers?: ReadonlySet<string>
  readonly refreshToken?: number
  readonly transport?: PatchbayTransport
  readonly initialSnapshot?: PatchbaySnapshot
  /** Optional clock override (Unix seconds) for deterministic temporal flow tests. */
  readonly nowSec?: number
  /** Notifies `WorkflowsTab` when Patchbay patches load or save so `목록` can name the patches on its cards. */
  readonly onSnapshotChange?: (snapshot: PatchbaySnapshot) => void
  /** The patch the page address names (`#/lanes?view=patchbay&patch=<id>`), read when the rack mounts. */
  readonly requestedPatchId?: string | null
  /** The saved patch the rack shows changed; null while it shows a draft not saved yet, a preset or a walkthrough. */
  readonly onShownPatchChange?: (patchId: string | null) => void
  /** What the list says each Keeper is doing, by name; null until the list has read every source it draws, the turns among them. */
  readonly keeperNow?: KeeperNowIndex | null
  /** When the list last read the Keepers' turns, for the time a running turn shows on its chip. */
  readonly turnsObservation?: KeeperTurnsObservation | null
  /** Optional pre-seeded Webhook declarations for deterministic tests. */
  readonly initialWebhookDeclarations?: readonly WebhookDeclarationInventory[]
  /** Deep-link request from `#/lanes?view=patchbay&triggers=<tab>[&install=<id>]` (e.g. Add-ons → Wizard). */
  readonly requestedTriggers?: PatchbayTriggersRequest | null
  /** Clears consumed trigger query params from the URL so closing the drawer never re-opens it. */
  readonly onConsumeRequestedTriggers?: () => void
}

type PortTone = 'orange' | 'blue' | 'ochre' | 'green'

// The Keepers page's dialog. A workspace starts with no Keeper and setup ends here, so the shelf makes the first one.
const LazyCreateKeeperModal = lazy(async () => ({
  default: (await import('../keepers/create-keeper-modal')).CreateKeeperModal,
}))

/** The key of a group member's status card. */
const memberCardKey = (groupId: string, name: string) => `${groupId}:${name}`
/** The key of the status card of a Keeper on the 개인 Keeper card. A group id is a slug, so no member key starts with `@`. */
const directCardKey = (name: string) => `@${name}`

/** A template's tile, drawn with the inputs the rack head uses once the template opens as a patch: the
 *  cover the template names, or else the poster of the id it opens under. */
function templateTile(patch: PatchbayPatch, size: LaneHeadSize) {
  const identity = resolvePatchIdentity(patch)
  return html`
    <${LaneHeadTile}
      archetype=${identity.archetype}
      seed=${patch.id}
      cover=${identity.cover}
      size=${size}
    />
  `
}

/** The kind the template names; nothing when it names none. */
function archetypeBadge(patch: PatchbayPatch) {
  const archetype = parseLaneArchetype(patch.archetype ?? null)
  return archetype === null
    ? null
    : html`<span className="pb-pop-badge" data-archetype=${archetype}>${LANE_ARCHETYPE_META[archetype].label}</span>`
}

/** The Keepers the cables send from or deliver to by name, in cable order, with repeats. */
function keepersWiredBy(cables: readonly PatchbayCable[]): readonly string[] {
  const names: string[] = []
  for (const c of cables) {
    const out = parseOutJack(c.fromJack)
    if (out?.owner.kind === 'keeper') names.push(out.owner.name)
    const inp = parseInJack(c.toJack)
    if (inp?.target.kind === 'keeper') names.push(inp.target.name)
  }
  return names
}
type OpenPopover = 'head' | 'preset' | 'walkthrough' | 'add' | 'filter' | 'modules' | null

/** The list summarizes stored activity without any transient pulse. */
const NO_PULSE: ReadonlySet<string> = new Set()

const REFRESH_KEPT_EDITS_NOTICE = '목록을 다시 읽었습니다. 저장하지 않은 변경은 그대로 두었습니다.'

/** Why a jack does not pick up a cable while the rack shows the patch in 보기. */
const VIEW_MODE_EDIT_NOTE = '보기 중입니다. 연결을 바꾸려면 「편집 시작」을 누르세요.'

/** Why a jack nothing rings shows no 통과 미리보기: a signal from it cannot happen. */
const SILENT_PULSE_NOTE = `${SILENT_JACK_REASON}. 통과 미리보기도 없습니다.`

type NewPatchForm = { readonly suggestion: string; readonly slug: string }

function hasNewPatchInput(form: NewPatchForm | null): boolean {
  return form !== null && form.slug !== form.suggestion
}

// A group belongs to the workspace. Closing the patch editor may hide its
// form, but only a cancel, a matching save or lost authority clears the input.
type GroupForm = {
  readonly open: boolean
  readonly fields: { readonly id: string; readonly name: string; readonly goals: string }
}

function hasGroupInput(fields: GroupForm['fields']): boolean {
  return !!(fields.id || fields.name || fields.goals)
}

function hideGroupForm(form: GroupForm | null): GroupForm | null {
  if (form === null || !form.open) return form
  return hasGroupInput(form.fields) ? { open: false, fields: form.fields } : null
}

/** A step that would replace the edited patch on the rack. It waits until the
 *  reader says what happens to the edits. */
type PendingMove =
  | { readonly kind: 'open'; readonly patchId: string }
  | { readonly kind: 'new'; readonly patch: PatchbayPatch }
  /** The id the template opens under is chosen when it is put on the rack. */
  | { readonly kind: 'template'; readonly template: PatchbayTemplate }
  | { readonly kind: 'revert' }

/** What the reader is asked before `move`, about the patch whose edits it
 *  would replace. */
function pendingMoveQuestion(move: PendingMove, patchName: string): string {
  switch (move.kind) {
    case 'revert':
      return `${patchName} 의 변경을 버리고 저장된 패치로 되돌리시겠습니까?`
    case 'open':
      return `${patchName} 에 저장하지 않은 변경이 있습니다. 다른 패치를 열기 전에 어떻게 하시겠습니까?`
    case 'new':
      return `${patchName} 에 저장하지 않은 변경이 있습니다. 새 패치를 만들기 전에 어떻게 하시겠습니까?`
    case 'template':
      return `${patchName} 에 저장하지 않은 변경이 있습니다. 템플릿을 새 패치로 열기 전에 어떻게 하시겠습니까?`
  }
}

interface BayPort {
  readonly jack: string
  /** The event word (턴 종료, 성공). With `owner`, the jack's name is `owner label`. */
  readonly label: string
  /** The Keeper or tool the jack belongs to, when one card holds jacks of many of them. */
  readonly owner?: string
  readonly tone: PortTone
  readonly wired: boolean
  readonly dir: 'in' | 'out'
}

function epochSecNow(): number {
  return Math.floor(Date.now() / 1000)
}

/** A disk failure on the server is not a fault in the patch, so the rack says so before the reason. */
export function storageFailureMessage(reason: string): string {
  return `서버 디스크 오류로 바뀐 것이 없습니다: ${reason}`
}

function circledIndex(index: number): string {
  return CIRCLED_NUMS[index - 1] ?? `${index}.`
}

function formatSlugTitle(slug: string): string {
  return slug
    .split(/[-_]+/)
    .filter(Boolean)
    .map((part) => (part.length <= 2 ? part.toUpperCase() : `${part[0]!.toUpperCase()}${part.slice(1)}`))
    .join(' ')
}

/** The button that opens or folds the jacks a card keeps behind it. */
function foldLabel(expanded: boolean, hidden: number): string {
  return expanded ? '접기' : `+${hidden} 잭`
}

const keeperKey = (name: string) => moduleAddrKey({ kind: 'keeper', name })
const walkKey = (id: string) => moduleAddrKey({ kind: 'walk', id })
const toolKey = (tool: PatchbayToolPort) => moduleAddrKey({ kind: 'tool', name: tool.toolName })
const addonKey = (addon: Pick<PatchbayAddonPort, 'runId' | 'installationId'>) =>
  moduleAddrKey({ kind: 'addon', runId: addon.runId, installationId: addon.installationId })

function wiredOutPortsFor(moduleKey: string, cables: readonly PatchbayCable[]): readonly string[] {
  const ports = cables.flatMap((cable) => {
    const from = splitOutJack(cable.fromJack)
    return from?.module === moduleKey ? [from.port] : []
  })
  return [...new Set(ports)]
}

function mergeUnique(base: readonly string[], extra: readonly string[]): readonly string[] {
  if (extra.length === 0) return base
  const out = [...base]
  for (const item of extra) {
    if (!out.includes(item)) out.push(item)
  }
  return out
}

/** A card lists a tool's events one by one, so `all`, which stands for every one of them, is left out. */
function defaultPortsForTool(tool: PatchbayToolPort): readonly string[] {
  return tool.outPorts.filter((port) => port !== 'all')
}

function mergeWiredTools(
  catalog: readonly PatchbayToolPort[],
  cables: readonly PatchbayCable[],
): readonly PatchbayToolPort[] {
  const byName = new Map(catalog.map((t) => [t.toolName, t]))
  for (const cable of cables) {
    const out = parseOutJack(cable.fromJack)
    if (out?.owner.kind !== 'tool') continue
    if (!byName.has(out.owner.name)) {
      byName.set(out.owner.name, {
        toolName: out.owner.name,
        category: 'wired',
        outPorts: TOOL_RESULT_PORTS,
      })
    }
  }
  return [...byName.values()]
}

function mergeWiredAddons(
  catalog: readonly PatchbayAddonPort[],
  cables: readonly PatchbayCable[],
): readonly PatchbayAddonPort[] {
  const byKey = new Map<string, {
    runId: string
    installationId: string
    outputs: Set<string>
    actions: Set<string>
    inPorts: Set<string>
    outPorts: Set<string>
    /** What the server offers. An Add-on known only from a cable has none, so whether its jacks ring is not known. */
    outJacks: PatchbayOutJack[]
  }>()
  const ensure = (runId: string, installationId: string) => {
    const key = `${runId}/${installationId}`
    let entry = byKey.get(key)
    if (!entry) {
      entry = {
        runId,
        installationId,
        outputs: new Set(),
        actions: new Set(),
        inPorts: new Set(['refresh']),
        outPorts: new Set(),
        outJacks: [],
      }
      byKey.set(key, entry)
    }
    return entry
  }

  for (const a of catalog) {
    const entry = ensure(a.runId, a.installationId)
    for (const o of a.outputs) entry.outputs.add(o)
    for (const act of a.actions) entry.actions.add(act)
    for (const ip of a.inPorts) entry.inPorts.add(ip)
    for (const op of a.outPorts) entry.outPorts.add(op)
    entry.outJacks.push(...a.outJacks)
  }

  for (const cable of cables) {
    const out = parseOutJack(cable.fromJack)
    if (out?.owner.kind === 'addon') {
      const entry = ensure(out.owner.runId, out.owner.installationId)
      if (out.port.kind === 'addon_output') entry.outputs.add(out.port.outputId)
      else if (out.port.kind === 'addon_action_completed') entry.actions.add(out.port.actionId)
      else if (out.port.kind === 'all') entry.outPorts.add('all')
    }
    const inp = parseInJack(cable.toJack)
    if (inp?.target.kind === 'addon') {
      const entry = ensure(inp.target.runId, inp.target.installationId)
      if (inp.port.kind === 'addon_act') {
        entry.actions.add(inp.port.actionId)
        entry.inPorts.add(`act:${inp.port.actionId}`)
      } else if (inp.port.kind === 'addon_refresh') {
        entry.inPorts.add('refresh')
      }
    }
  }

  return [...byKey.values()].map((e) => ({
    runId: e.runId,
    installationId: e.installationId,
    outputs: [...e.outputs],
    actions: [...e.actions],
    inPorts: [...e.inPorts],
    outPorts: [...e.outPorts],
    outJacks: e.outJacks,
  }))
}

function extractQuorumPorts(groupId: string, cables: readonly PatchbayCable[], preferredK: number): readonly number[] {
  const ks = new Set<number>()
  for (const cable of cables) {
    const to = parseInJack(cable.toJack)
    if (to?.target.kind !== 'group' || to.target.id !== groupId || to.port.kind !== 'group_quorum') continue
    if (Number.isSafeInteger(to.port.required) && to.port.required >= 1) ks.add(to.port.required)
  }
  ks.add(Math.max(1, preferredK))
  return [...ks].sort((a, b) => a - b)
}

function clonePatch(patch: PatchbayPatch): PatchbayPatch {
  return {
    ...patch,
    archetype: patch.archetype ?? null,
    cover: patch.cover ?? null,
    mounted: [...(patch.mounted ?? [])],
    bays: (patch.bays ?? []).map((bay) => ({ ...bay, modules: [...bay.modules] })),
    utilities: patch.utilities.map((u) => ({ ...u, branches: [...u.branches] })),
    walks: patch.walks.map((w) => ({ ...w, tools: [...w.tools] })),
    cables: patch.cables.map((c) => ({ ...c })),
  }
}

function mergeGroupAndRoleProgress(
  prevGroups: readonly PatchbayGroup[],
  createdGroups: readonly PatchbayGroup[],
  assignedPairs: readonly { readonly keeperName: string; readonly groupId: string }[],
): readonly PatchbayGroup[] {
  const baseGroups = [
    ...prevGroups,
    ...createdGroups.filter((cg) => !prevGroups.some((g) => g.id === cg.id)),
  ]
  const statusMap = new Map<string, PatchbayMemberStatus>()
  for (const g of baseGroups) {
    for (const m of g.members) statusMap.set(m.name, m.status)
  }
  const movedSet = new Map(assignedPairs.map((p) => [p.keeperName, p.groupId]))
  return baseGroups.map((g) => {
    const kept = g.members.filter((m) => !movedSet.has(m.name) || movedSet.get(m.name) === g.id)
    const additions = assignedPairs
      .filter((p) => p.groupId === g.id && !kept.some((m) => m.name === p.keeperName))
      .map((p) => ({ name: p.keeperName, status: statusMap.get(p.keeperName) ?? ('IDLE' as const) }))
    return additions.length > 0 || kept.length !== g.members.length
      ? { ...g, members: [...kept, ...additions] }
      : g
  })
}

/** The groups after `keeperName` was put in `groupId`, or taken out of every
 *  group when `groupId` is null. A Keeper is in one group at most. */
function moveKeeperBetweenGroups(
  groups: readonly PatchbayGroup[],
  keeperName: string,
  groupId: string | null,
): readonly PatchbayGroup[] {
  if (groupId !== null) return mergeGroupAndRoleProgress(groups, [], [{ keeperName, groupId }])
  return groups.map((g) =>
    g.members.some((m) => m.name === keeperName)
      ? { ...g, members: g.members.filter((m) => m.name !== keeperName) }
      : g,
  )
}

/** Why a Keeper cannot be put in a group, shown beside its name. */
const KEEPER_WITHOUT_PROFILE_NOTE = '설정 파일이 없어 그룹에 넣을 수 없음'

function formatPartialAppliedSuffix(createdCount: number, assignedCount: number): string {
  const parts: string[] = []
  if (createdCount > 0) parts.push(`그룹 생성 ${createdCount}개`)
  if (assignedCount > 0) parts.push(`Keeper 배정 ${assignedCount}명`)
  return parts.length > 0 ? ` — 이미 반영됨: ${parts.join(', ')}` : ''
}

function emptyThroughput(): PatchbaySnapshot['goalThroughput'] {
  return {
    linkedGoalIds: [],
  }
}

const DOMAIN_CARD_TITLE = '기본 이벤트'
const TOOLS_CARD_TITLE = '도구 실행'
const KEEPERS_CARD_TITLE = '직접 받은함'

/**
 * The jack as a reader names it: its module, then its event word. A card that holds many Keepers
 * or tools names each jack by its own Keeper or tool, so two cards never give one name to two jacks.
 */
function jackName(port: BayPort, module: string): string {
  return `${port.owner ?? module} ${port.label}`
}

function filterBayPorts(
  allPorts: readonly BayPort[],
  expanded: boolean,
  armedOutJack: string | null,
  isCompatibleIn: (jack: string) => boolean,
  keepOnePrimaryWhenEmpty: boolean,
  pinnedJack?: string | null,
): { readonly visible: readonly BayPort[]; readonly hiddenCount: number } {
  if (expanded) return { visible: allPorts, hiddenCount: 0 }
  const kept: BayPort[] = []
  for (const port of allPorts) {
    if (port.wired) {
      kept.push(port)
    } else if (armedOutJack !== null && port.dir === 'in' && isCompatibleIn(port.jack)) {
      kept.push(port)
    } else if (armedOutJack !== null && port.dir === 'out' && port.jack === armedOutJack) {
      kept.push(port)
    } else if (pinnedJack !== null && pinnedJack !== undefined && port.jack === pinnedJack) {
      kept.push(port)
    }
  }
  if (kept.length === 0 && keepOnePrimaryWhenEmpty && allPorts.length > 0) {
    kept.push(allPorts[0]!)
  }
  return {
    visible: kept,
    hiddenCount: Math.max(0, allPorts.length - kept.length),
  }
}

function isParsedGateKind(raw: string): raw is ParsedGateKind {
  return (
    raw === 'always_open'
    || raw === 'always_closed'
    || raw === 'approval_clear'
    || raw === 'group_has_idle'
    || raw === 'goal_phase'
    || raw === 'custom'
  )
}

function isParsedFilterKind(raw: string): raw is ParsedFilterKind {
  return (
    raw === 'any'
    || raw === 'verdict_approved'
    || raw === 'verdict_rejected'
    || raw === 'has_ref_task'
    || raw === 'has_ref_goal'
    || raw === 'has_ref_verification'
    || raw === 'has_ref_addon_output'
    || raw === 'tool'
    || raw === 'goal'
    || raw === 'custom'
  )
}

export function PatchbayRack(input: PatchbayRackProps) {
  const practice = input.practice ?? null
  const props = practice === null ? input : { ...input, isAdmin: false, canWrite: false }
  const transport = props.transport ?? defaultPatchbayTransport
  const [chassisEl, setChassisEl] = useState<HTMLDivElement | null>(null)
  const mountedRef = useRef(true)
  const waveSeqRef = useRef(0)
  const waveTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  const [clockSec, setClockSec] = useState(epochSecNow)
  const nowSec = props.nowSec ?? clockSec

  useEffect(() => {
    if (props.nowSec !== undefined) return undefined
    const id = setInterval(() => {
      if (mountedRef.current) setClockSec(epochSecNow())
    }, 10_000)
    return () => clearInterval(id)
  }, [props.nowSec])

  // Mutation results can update the editor while an observer read is in
  // flight. They cannot seed a new route or advance a pulse baseline.
  const [lastRead, setLastRead] = useState(() => ({
    epoch: currentSessionEpoch(), patches: props.initialSnapshot?.patches,
  }))
  const [snapshot, setSnapshotState] = useState<PatchbaySnapshot | null>(props.initialSnapshot ?? null)
  /** The snapshot changes only with what the server answered: a load, a change it announced, a save. An
   *  answer can carry a cable that rang after the clock's last tick, so the clock is read again with each
   *  one, and the rack never judges fresh data by an older now. */
  const setSnapshot = useCallback((next: SetStateAction<PatchbaySnapshot | null>) => {
    setClockSec(epochSecNow())
    if (typeof next !== 'function') setLastRead({ epoch: currentSessionEpoch(), patches: next?.patches })
    setSnapshotState(next)
  }, [])
  const onSnapshotChangeRef = useRef(props.onSnapshotChange)
  onSnapshotChangeRef.current = props.onSnapshotChange
  useEffect(() => {
    if (snapshot !== null) onSnapshotChangeRef.current?.(snapshot)
  }, [snapshot])
  const [loading, setLoading] = useState(props.initialSnapshot === undefined)
  const [loadError, setLoadError] = useState<string | null>(null)

  // The patch that was being edited when the rack was last left, read once per mount.
  const [restored] = useState(() => practice === null ? unsavedPatch() : undefined)
  const [activePresetId, setActivePresetId] = useState<string | null>(
    practice === 'it-studio' ? IT_STUDIO_TEMPLATE_ID : null,
  )
  const serverTemplates = snapshot?.templates ?? []
  const presets = useMemo(() => resolvePatchbayPresets(snapshot?.templates ?? []), [snapshot?.templates])
  const activePreset = useMemo<PatchbayPreset | null>(
    () => (activePresetId !== null ? findPatchbayPreset(presets, activePresetId) : null),
    [activePresetId, presets],
  )
  const [activeWalkthroughId, setActiveWalkthroughId] = useState<WalkthroughTrackId | null>(
    practice === 'course-1' || practice === 'example' ? BASIC_HANDOFF_TRACK.id : null,
  )
  const activeWalkthrough = useMemo<WalkthroughTrack | null>(
    () => (activeWalkthroughId !== null ? findWalkthroughTrack(activeWalkthroughId) : null),
    [activeWalkthroughId],
  )
  const inWalkthrough = activeWalkthrough !== null
  const canMutateWebhooks =
    props.isAdmin && props.canWrite && practice === null && activePreset === null && !inWalkthrough
  // The rack mounts each time the patchbay view opens, so the patch the address names
  // (`#/lanes?view=patchbay&patch=<id>`) is its first selection. A restored draft keeps the rack.
  const askedPatchIdRef = useRef(props.initialSnapshot === undefined ? (props.requestedPatchId ?? null) : null)
  const [selectedPatchId, setSelectedPatchId] = useState<string | null>(
    restored?.patch.id ?? props.requestedPatchId ?? props.initialSnapshot?.patches[0]?.id ?? null,
  )
  const [editableDraft, setDraft] = useState<PatchbayPatch | null>(() => {
    if (practice === 'course-1') return createWalkthroughSandboxPatch(BASIC_HANDOFF_TRACK, [])
    if (practice === 'example') return createHandoffExample()
    if (practice === 'it-studio') return null
    if (restored !== undefined) return clonePatch(restored.patch)
    const first = props.initialSnapshot?.patches.find((p) => p.id === props.requestedPatchId)
      ?? props.initialSnapshot?.patches[0]
    return first ? clonePatch(first) : null
  })
  // The read-only IT example always follows the server template, including its removal.
  const draft = practice === 'it-studio' ? activePreset?.patch ?? null : editableDraft
  const [isNewPatch, setIsNewPatch] = useState(restored?.isNew ?? false)
  const [dirty, setDirty] = useState(restored !== undefined)
  const [saving, setSaving] = useState(false)
  const [noticeText, setOpError] = useState<string | null>(null)
  const blockedToastRef = useRef<number | null>(null)
  const [confirmDelete, setConfirmDelete] = useState(false)
  const [pendingMove, setPendingMove] = useState<PendingMove | null>(null)
  const [openPopover, setOpenPopover] = useState<OpenPopover>(null)
  const popoverProps = (name: NonNullable<OpenPopover>) => ({
    fitViewport: true,
    open: openPopover === name,
    onOpenChange: (open: boolean) =>
      setOpenPopover((prev) => open ? name : prev === name ? null : prev),
    triggerIcon: name === 'head' ? undefined : html`<${ShellIcon} name="chevron" size=${12} />`,
  })
  const [aiGenerating, setAiGenerating] = useState(false)
  const [aiQuotaExhausted, setAiQuotaExhausted] = useState(() => isAiCoverQuotaExhausted())
  const [aiStatusNote, setAiStatusNote] = useState<string | null>(null)

  const [newPatchForm, setNewPatchForm] = useState<NewPatchForm | null>(null)
  const creatingPatch = newPatchForm !== null
  // The form owns the fields the user has typed. Untouched fields and wiring
  // still come from the latest copy of this particular patch.
  const [renaming, setRenaming] = useState<{
    readonly initial: Pick<PatchbayPatch, 'id' | 'name' | 'description'>
    readonly name?: string
    readonly description?: string
  } | null>(null)
  const renameBase = renaming !== null && draft?.id === renaming.initial.id ? draft : renaming?.initial
  const renameName = renaming?.name ?? renameBase?.name ?? ''
  const renameDescription = renaming?.description ?? renameBase?.description ?? ''
  const [showToml, setShowToml] = useState(false)
  // 'shelf' is the editing surface. 'stage' draws the same patch on the
  // stages the server laid out, and 'diagram' as a flowchart of those stages.
  const [rackView, setRackView] = useState<'shelf' | 'stage' | 'diagram'>('shelf')
  // Without a draft there is no view switch. Keep the first cable accessible.
  useLayoutEffect(() => { if (draft === null) setRackView('shelf') }, [draft])
  // The draft the server sent after a drop on the stages. It carries the
  // layout of that very document, so the stages draw it without asking again.
  const laidOutDraftRef = useRef<PatchbayPatch | null>(null)

  const [groupForm, setGroupForm] = useState<GroupForm | null>(null)
  // The id of the patch whose new-walk form is open. Opening a stored patch, going back to 보기 and Esc close it.
  const [walkFormFor, setWalkFormFor] = useState<string | null>(null)
  const [keeperCreateOpen, setKeeperCreateOpen] = useState(false)
  // A created Keeper replaces the slot whose button had the focus, once the rack reads it.
  const [focusKeepersCard, setFocusKeepersCard] = useState(false)
  const keepersTitleRef = useRef<HTMLHeadingElement>(null)
  const walkFormOpen = draft !== null && walkFormFor === draft.id
  // The walk laws the last save was refused for, with the draft that was sent. They are about that draft
  // only: once it is edited or another patch is opened, no strip shows them.
  const [walkRefusals, setWalkRefusals] = useState<{
    readonly draft: PatchbayPatch
    readonly refusals: readonly WalkRefusal[]
  } | null>(null)
  const newGroup = groupForm?.open ? groupForm.fields : null
  const creatingGroup = newGroup !== null
  // The rack alone fills the window (a CSS overlay, not the browser's Fullscreen API, so toasts stay visible).
  const [fullscreen, setFullscreen] = useState(false)
  // Both rack views show at most one Keeper status card.
  const keeperCardId = useId()
  const [openKeeperKey, setOpenKeeperKey] = useState<string | null>(null)

  // First-class Webhook declarations & inline drawer inside Patchbay.
  const webhookReadSeq = useRef(0)
  const [webhookInventory, setWebhookInventory] = useState<WebhookInventoryPayload & WebhookInventoryRead>({
    declarations: props.initialWebhookDeclarations ?? [], complete: false, id: 0,
  })
  const webhookDecls = webhookInventory.declarations
  const [webhookLoading, setWebhookLoading] = useState(false)
  const [webhookError, setWebhookError] = useState<string | null>(null)
  const [webhookDrawerOpen, setWebhookDrawerOpen] = useState(false)
  const [webhookDrawerTarget, setWebhookDrawerTarget] = useState<string | null>(null)
  const [webhookDrawerKeeper, setWebhookDrawerKeeper] = useState<string | null>(null)
  const [webhookDrawerTab, setWebhookDrawerTab] = useState<PatchbayWebhooksDrawerTab>('wizard')
  const [webhookDrawerChoice, setWebhookDrawerChoice] = useState<string>()
  const [webhookDrawerReqSeq, setWebhookDrawerReqSeq] = useState(0)
  const webhookAbortRef = useRef<AbortController | null>(null)
  const webhookInFlightRef = useRef(false)
  const savingInFlightRef = useRef(false)

  const refreshWebhookInventory = useCallback(async () => {
    if (!props.isAdmin || practice !== null) return
    const id = ++webhookReadSeq.current
    webhookAbortRef.current?.abort()
    const ctrl = new AbortController()
    webhookAbortRef.current = ctrl
    webhookInFlightRef.current = true
    const startEpoch = currentSessionEpoch()
    setWebhookLoading(true)
    try {
      const res = await fetchLaneAddonWebhooks(undefined, ctrl.signal)
      if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setWebhookInventory({ ...res.value, id })
        setWebhookError(null)
        return
      }
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      if (res.error.status === 401 || res.error.status === 403 || res.error.status === 404) {
        setWebhookInventory({ declarations: [], complete: true, id })
        setWebhookError(null)
        return
      }
      setWebhookError(res.error.message)
    } finally {
      if (webhookAbortRef.current === ctrl) {
        webhookInFlightRef.current = false
        if (mountedRef.current) setWebhookLoading(false)
      }
    }
  }, [props.isAdmin, practice])

  const [canvasPokeBusyKey, setCanvasPokeBusyKey] = useState<string | null>(null)
  // The poke button one more press sends. See pressCanvasPoke.
  const [armedPoke, setArmedPoke] = useState<{
    key: string
    source: string
    button: HTMLButtonElement
  } | null>(null)
  const canvasPokeArmedKey = armedPoke?.key ?? null
  // Removing a focused control need not fire blur. A refresh can also
  // reuse that control for a different output under the same binding ID.
  useLayoutEffect(() => {
    if (armedPoke && (!armedPoke.button.isConnected || armedPoke.button.disabled
      || !webhookDecls.some(decl => webhookSelectionKey(decl) === armedPoke.source))) setArmedPoke(null)
  })
  const canvasPokeGenRef = useRef(0)
  const canvasPokeInFlightRef = useRef(false)

  const epoch = sessionEpoch.value
  const lastSessionEpochRef = useRef(epoch)

  useEffect(() => {
    const handleEpochAdvance = (nextEpoch: number) => {
      if (lastSessionEpochRef.current === nextEpoch) return
      lastSessionEpochRef.current = nextEpoch
      webhookAbortRef.current?.abort()
      canvasPokeGenRef.current += 1
      canvasPokeInFlightRef.current = false
      setCanvasPokeBusyKey(null)
      setArmedPoke(null)
      setWebhookDrawerOpen(false)
      if (props.initialWebhookDeclarations === undefined) {
        setWebhookInventory({ declarations: [], complete: false, id: 0 })
      }
    }
    handleEpochAdvance(epoch)
    return sessionEpoch.subscribe(handleEpochAdvance)
  }, [epoch, props.initialWebhookDeclarations])

  useEffect(() => {
    if (!canMutateWebhooks) {
      canvasPokeGenRef.current += 1
      canvasPokeInFlightRef.current = false
      setCanvasPokeBusyKey(null)
      setArmedPoke(null)
      setWebhookDrawerOpen(false)
    }
  }, [canMutateWebhooks])

  useEffect(() => {
    if (!props.isAdmin || practice !== null) {
      webhookAbortRef.current?.abort()
      webhookInFlightRef.current = false
      canvasPokeGenRef.current += 1
      canvasPokeInFlightRef.current = false
      setCanvasPokeBusyKey(null)
      setArmedPoke(null)
      setWebhookDrawerOpen(false)
      if (props.initialWebhookDeclarations === undefined) {
        setWebhookInventory({ declarations: [], complete: false, id: 0 })
      }
      return undefined
    }
    if (props.initialWebhookDeclarations === undefined && transport === defaultPatchbayTransport) {
      void refreshWebhookInventory()
    }
    return () => {
      webhookAbortRef.current?.abort()
      webhookInFlightRef.current = false
    }
  }, [props.isAdmin, practice, epoch, props.initialWebhookDeclarations, transport, props.refreshToken, refreshWebhookInventory])

  const webhookDeclByKey = useMemo(() => {
    const map = new Map<string, WebhookDeclarationInventory>()
    for (const decl of webhookDecls) {
      map.set(addonKey(decl), decl)
    }
    return map
  }, [webhookDecls])

  const webhookSummaryStats = useMemo(() => {
    const relevant = webhookDecls.filter((d) => isDynamicWebhookPackage(d.packageId) || d.bindings.length > 0)
    let bindingsCount = 0
    let unreadyCount = 0
    for (const d of relevant) {
      bindingsCount += d.bindings.length
      if (!d.operatorAuthority) unreadyCount += Math.max(1, d.bindings.length)
      else unreadyCount += d.bindings.filter((b) => b.credentialStatus !== 'ready').length
    }
    return { installationCount: relevant.length, bindingsCount, unreadyCount }
  }, [webhookDecls])

  const openWebhookDrawer = useCallback((
    installationId?: string,
    tab?: PatchbayWebhooksDrawerTab,
    options?: { readonly skipIfInFlight?: boolean; readonly choiceId?: string; readonly keeper?: string | null },
  ) => {
    if (!canMutateWebhooks) return
    setWebhookDrawerTarget(installationId ?? null)
    setWebhookDrawerChoice(options?.choiceId)
    setWebhookDrawerKeeper(options?.keeper ?? null)
    setWebhookDrawerTab(tab ?? (installationId !== undefined ? 'webhooks' : 'wizard'))
    setWebhookDrawerReqSeq((n) => n + 1)
    setWebhookDrawerOpen(true)
    if (props.initialWebhookDeclarations === undefined && !(options?.skipIfInFlight && webhookInFlightRef.current)) {
      void refreshWebhookInventory()
    }
  }, [canMutateWebhooks, props.initialWebhookDeclarations, refreshWebhookInventory])

  const consumedTriggersKeyRef = useRef<string | null>(null)
  const onConsumeRequestedTriggersRef = useRef(props.onConsumeRequestedTriggers)
  onConsumeRequestedTriggersRef.current = props.onConsumeRequestedTriggers
  useEffect(() => {
    const req = props.requestedTriggers
    if (req === null || req === undefined) {
      consumedTriggersKeyRef.current = null
      return
    }
    if (!canMutateWebhooks) return
    const key = JSON.stringify([req.tab, req.installationId, req.choiceId, req.keeper])
    if (consumedTriggersKeyRef.current === key) return
    consumedTriggersKeyRef.current = key
    openWebhookDrawer(req.installationId ?? undefined, req.tab, {
      skipIfInFlight: true,
      choiceId: req.choiceId,
      keeper: req.keeper ?? null,
    })
    onConsumeRequestedTriggersRef.current?.()
  }, [props.requestedTriggers, canMutateWebhooks, openWebhookDrawer])

  // These fields have not yet reached the patch or its dirty flag. Only the
  // form's own submit or cancel should decide what happens to typed input.
  const formInput = useRef<HTMLInputElement>(null)
  const hasFormInput = (renaming !== null && (renameName !== renameBase?.name || renameDescription !== renameBase?.description))
    || hasNewPatchInput(newPatchForm)
    || (props.isAdmin && newGroup !== null && hasGroupInput(newGroup))
  useEffect(() => {
    if (props.isAdmin) return
    setGroupForm(null)
    setKeeperCreateOpen(false)
  }, [props.isAdmin])
  const keepFormBeforeMove = () => {
    if (!hasFormInput) return false
    setOpenPopover(null)
    formInput.current?.focus()
    const action = creatingPatch ? '만들기' : creatingGroup ? '그룹 저장' : '적용'
    pushShellToast(`입력한 내용이 있습니다. 먼저 「${action}」 또는 「취소」를 선택해 주세요.`, 'info')
    return true
  }

  const [focusedGoalId, setFocusedGoalId] = useState<string | null>(null)
  const [selectedGoalSource, setSelectedGoalSource] = useState(() => moduleAddrKey({ kind: 'domain', source: 'goals' }))
  const [category, setCategory] = useState<PatchbayCategoryFilter>('all')
  const [toolFilter, setToolFilter] = useState('')
  const [expandedStrips, setExpandedStrips] = useState<ReadonlySet<string>>(() => new Set())
  const [showAllFlows, setShowAllFlows] = useState(false)
  const [quorumByGroup, setQuorumByGroup] = useState<Readonly<Record<string, number>>>({})

  const [armedOutJack, setArmedOutJack] = useState<string | null>(null)
  // A cable in hand hides the module card: it would sit over the jacks being aimed at.
  const moduleSummary = useModuleSummary(armedOutJack !== null)
  const [pointer, setPointer] = useState<Point2D | null>(null)
  const [hoveredInJack, setHoveredInJack] = useState<string | null>(null)
  const [selectedCableId, setSelectedCableId] = useState<string | null>(null)
  const [hoveredCableId, setHoveredCableId] = useState<string | null>(null)
  useLayoutEffect(() => { setHoveredCableId(null) }, [epoch, draft?.id, activePresetId, activeWalkthroughId, rackView])
  const [hoveredFlowId, setHoveredFlowId] = useState<string | null>(null)
  const [pinnedFlowId, setPinnedFlowId] = useState<string | null>(null)
  const previewScope = useMemo(
    () => ({ epoch, practice, activePresetId, activeWalkthroughId }),
    [epoch, practice, activePresetId, activeWalkthroughId],
  )
  const [preview, setPreview] = useState<{
    readonly scope: typeof previewScope
    readonly patchId: string | null
    readonly wave: SignalWave
  } | null>(null)

  const [presetSheetOpen, setPresetSheetOpen] = useState(false)
  const presetDialog = useRef<HTMLDialogElement>(null)
  const presetPanel = useRef<HTMLDivElement>(null)
  const applyPresetButton = useRef<HTMLButtonElement>(null)
  const patchPicker = useRef<HTMLSelectElement>(null)
  const [presetConflictMode, setPresetConflictMode] = useState<'new' | 'overwrite'>('new')
  const [presetChoices, setPresetChoices] = useState<ReadonlyMap<string, string>>(new Map())
  const [presetProgress, setPresetProgress] = useState<string | null>(null)
  const [presetSheetError, setPresetSheetError] = useState<string | null>(null)
  const savedBeforePresetRef = useRef<{
    readonly patchId: string | null
    readonly draft: PatchbayPatch | null
    readonly dirty: boolean
    readonly isNew: boolean
  } | null>(null)

  const [pulsedCableIds, setPulsedCableIds] = useState<readonly string[]>([])
  const savedBeforeWalkthroughRef = useRef<{
    readonly patchId: string | null
    readonly draft: PatchbayPatch | null
    readonly dirty: boolean
    readonly isNew: boolean
    readonly expandedStrips: ReadonlySet<string>
    readonly category: PatchbayCategoryFilter
    readonly focusedGoalId: string | null
    readonly toolFilter: string
  } | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      canvasPokeGenRef.current += 1
      canvasPokeInFlightRef.current = false
      if (waveTimerRef.current !== null) clearTimeout(waveTimerRef.current)
    }
  }, [])

  const toggleStripExpanded = useCallback((stripKey: string) => {
    setExpandedStrips((prev) => {
      const next = new Set(prev)
      if (next.has(stripKey)) next.delete(stripKey)
      else next.add(stripKey)
      return next
    })
  }, [])

  const clearBar2Modes = useCallback(() => {
    setSelectedCableId(null)
    setPinnedFlowId(null)
    setArmedOutJack(null)
    setHoveredInJack(null)
    setPointer(null)
    // The server can withdraw a preview while the user is naming a different patch.
    setNewPatchForm((form) => hasNewPatchInput(form) ? form : null)
    setGroupForm(hideGroupForm)
    setPendingMove(null)
    setRenaming(null)
  }, [])

  // The load that follows a mount fills in the rack around a restored patch; it
  // does not replace it. A refresh after that reads the saved patches again,
  // and leaves a patch with unsaved edits as the reader has it.
  const restoredAwaitsFirstLoadRef = useRef(restored !== undefined && props.initialSnapshot === undefined)
  const editsOnRackRef = useRef(false)
  /** A draft the stored copy must not replace: unsaved edits, a patch never
   *  saved, a preset preview or a walkthrough. */
  const draftHeldRef = useRef(false)
  const selectedPatchIdRef = useRef(selectedPatchId)
  selectedPatchIdRef.current = selectedPatchId
  const syncFromSnapshot = useCallback((next: PatchbaySnapshot) => {
    const asked = askedPatchIdRef.current
    askedPatchIdRef.current = null
    if (restoredAwaitsFirstLoadRef.current) {
      restoredAwaitsFirstLoadRef.current = false
      setSnapshot(next)
      setLoadError(null)
      return
    }
    if (editsOnRackRef.current) {
      setSnapshot(next)
      setLoadError(null)
      pushShellToast(REFRESH_KEPT_EDITS_NOTICE, 'info')
      return
    }
    if (asked !== null && !next.patches.some((p) => p.id === asked)) {
      // An empty list opens nothing, so the notice says only what is missing.
      pushShellToast(
        next.patches.length > 0
          ? `패치 목록에 없는 패치입니다: ${asked}. 첫 패치를 열었습니다.`
          : `패치 목록에 없는 패치입니다: ${asked}.`,
        'error',
      )
    }
    const priorBeforePreset = savedBeforePresetRef.current
    const priorBeforeWalkthrough = savedBeforeWalkthroughRef.current
    savedBeforePresetRef.current = null
    savedBeforeWalkthroughRef.current = null
    setActivePresetId(null)
    setActiveWalkthroughId(null)
    setPulsedCableIds([])
    setPresetSheetOpen(false)
    setPresetConflictMode('new')
    setPresetSheetError(null)
    setPresetProgress(null)
    setSnapshot(next)
    setLoadError(null)
    const setAside = priorBeforePreset ?? priorBeforeWalkthrough
    if (setAside !== null && setAside.dirty && setAside.draft !== null) {
      // The refresh ends the preview. The edited patch it set aside comes back as it was.
      setSelectedPatchId(setAside.patchId)
      setDraft(setAside.draft)
      setIsNewPatch(setAside.isNew)
      setDirty(true)
      setConfirmDelete(false)
      clearBar2Modes()
      pushShellToast(REFRESH_KEPT_EDITS_NOTICE, 'info')
      return
    }
    const targetId =
      priorBeforePreset?.patchId ?? priorBeforeWalkthrough?.patchId ?? selectedPatchId
    const matched = (targetId !== null ? next.patches.find((p) => p.id === targetId) : undefined)
      ?? next.patches[0]
      ?? null
    setSelectedPatchId(matched?.id ?? null)
    setDraft(matched ? clonePatch(matched) : null)
    setIsNewPatch(false)
    setDirty(false)
    setConfirmDelete(false)
    clearBar2Modes()
  }, [selectedPatchId, clearBar2Modes, setSnapshot])

  // A change the server announces is read without a click. Unlike the
  // button, it leaves the rack as the reader has it and says nothing: a draft
  // the stored copy would replace stays, and so does what is selected. A saved
  // patch on the rack takes the stored copy, so its cables show what the
  // engine did last. A patch removed elsewhere gives way to the first one left.
  const syncFromAnnouncedChange = useCallback((next: PatchbaySnapshot) => {
    setSnapshot(next)
    setLoadError(null)
    if (restoredAwaitsFirstLoadRef.current || draftHeldRef.current || savingInFlightRef.current) return
    const shownId = selectedPatchIdRef.current
    const stored = shownId !== null ? next.patches.find((p) => p.id === shownId) : undefined
    if (stored !== undefined) {
      setDraft(clonePatch(stored))
      setDirty(false)
      return
    }
    const first = next.patches[0] ?? null
    setSelectedPatchId(first?.id ?? null)
    setDraft(first ? clonePatch(first) : null)
    setIsNewPatch(false)
    setDirty(false)
    setConfirmDelete(false)
    // Keep unsubmitted fields, even if a concurrent delete removed their
    // owner. The rename form will not apply them to the replacement patch.
    if (!hasFormInput) clearBar2Modes()
  }, [clearBar2Modes, hasFormInput, setSnapshot])

  // Use one reader for mount, manual refresh and observer frames. Otherwise
  // Relay can join a read after a receipt to a request sent before it.
  const requestedRead = useRef<'refresh' | { readonly takenId: string } | null>(null)
  const [refreshAfterPreset, setRefreshAfterPreset] = useState(false)
  const portsDuringApply = useRef<readonly PatchbayAddonPort[] | undefined>(undefined)
  const rereads = usePatchbayLiveReread(transport, (res) => {
    if (!mountedRef.current) return
    const request = requestedRead.current
    // Reads supply the port catalogue and templates. They never select a saved patch over a lesson.
    if (practice !== null) {
      requestedRead.current = null
      setLoading(false)
      setLoadError(res.ok ? null : res.error.message)
      if (res.ok) {
        setSnapshot(res.value)
        if (request === null) markViewSynced()
      }
      return
    }
    // A read between the group writes and the patch write is partial.
    // Never let it tear down the sheet and expose a different editable patch.
    if (presetSheetOpen && saving && (request === null || request === 'refresh')) {
      // Still honor a port withdrawal before the next write.
      if (res.ok) portsDuringApply.current = res.value.availableAddons
      requestedRead.current = null
      setLoading(false)
      setRefreshAfterPreset(true)
      return
    }
    if (request !== null) {
      requestedRead.current = null
      setLoading(false)
      if (request !== 'refresh') takeFreeId(request.takenId, res.ok ? res.value : null)
      else if (res.ok && (hasFormInput || savingInFlightRef.current)) syncFromAnnouncedChange(res.value)
      else if (res.ok) syncFromSnapshot(res.value)
      else setLoadError(res.error.message)
      return
    }
    if (res.ok) {
      syncFromAnnouncedChange(res.value)
      markViewSynced()
    } else setLoadError(res.error.message)
  }, false)

  useEffect(() => {
    if (saving || !refreshAfterPreset) return
    setRefreshAfterPreset(false)
    rereads.restart(0)
  }, [refreshAfterPreset, rereads, saving])

  const skipInitialFetchRef = useRef(props.initialSnapshot !== undefined)
  useEffect(() => {
    if (skipInitialFetchRef.current) {
      skipInitialFetchRef.current = false
      return
    }
    requestedRead.current ??= 'refresh'
    setLoading(true)
    rereads.restart(0)
  }, [props.refreshToken, transport, rereads])

  const handleCanvasPoke = useCallback(async (
    decl: WebhookDeclarationInventory,
    binding: WebhookBindingInventory,
  ) => {
    if (
      !props.isAdmin
      || !props.canWrite
      || practice !== null
      || activePresetId !== null
      || activeWalkthroughId !== null
      || !decl.enabled
      || !decl.operatorAuthority
    ) return
    if (binding.direction !== 'inbound' || binding.credentialStatus !== 'ready' || !binding.canProvision) return
    if (canvasPokeInFlightRef.current) return
    canvasPokeInFlightRef.current = true
    const pokeKey = `${decl.installationId}:${binding.id}`
    const startEpoch = currentSessionEpoch()
    const gen = ++canvasPokeGenRef.current
    setCanvasPokeBusyKey(pokeKey)
    try {
      const res = await pokeInboundWebhook({
        expectedSourceRevision: decl.sourceRevision,
        installationId: decl.installationId,
        bindingId: binding.id,
        payload: { trigger_kind: signalTransportForBinding(binding)?.id ?? binding.port, source: 'patchbay_canvas' },
      })
      if (!mountedRef.current || canvasPokeGenRef.current !== gen || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        pushShellToast(`${binding.id} 테스트 신호 전송 실패 · ${res.error.message}`, 'error')
        return
      }
      pushShellToast(`${decl.installationId}/${binding.id} (out.${binding.port}) · ${pokeReceiptLabel(res.value)} · ${res.value.eventId}`, 'success')
      rereads.restart(0)
    } finally {
      if (canvasPokeGenRef.current === gen) {
        canvasPokeInFlightRef.current = false
        if (mountedRef.current) setCanvasPokeBusyKey(null)
      }
    }
  }, [props.isAdmin, props.canWrite, practice, activePresetId, activeWalkthroughId, rereads])

  // A test signal reaches the active patch and can start a Keeper's work, so
  // the first press of a poke button only arms it and the second one sends.
  // `clickCount` is the click's `detail`: the second click of a double click
  // is the same press, so it neither arms nor sends.
  const pressCanvasPoke = useCallback((
    decl: WebhookDeclarationInventory,
    binding: WebhookBindingInventory,
    clickCount: number,
    button: HTMLButtonElement,
  ) => {
    if (clickCount > 1) return
    const pokeKey = `${decl.installationId}:${binding.id}`
    const source = webhookSelectionKey(decl)
    if (armedPoke?.key !== pokeKey || armedPoke.source !== source || armedPoke.button !== button) {
      setArmedPoke({ key: pokeKey, source, button })
      return
    }
    setArmedPoke(null)
    void handleCanvasPoke(decl, binding)
  }, [armedPoke, handleCanvasPoke])

  const disarmCanvasPoke = useCallback((pokeKey: string) => {
    setArmedPoke(armed => armed?.key === pokeKey ? null : armed)
  }, [])

  useEffect(() => {
    // A preset preview or a walkthrough shows a sandbox. The patch it set aside stays the one kept.
    if (practice !== null || activePresetId !== null || activeWalkthroughId !== null) return
    if (draft !== null && dirty) keepUnsavedPatch(draft, isNewPatch)
    else forgetUnsavedPatch()
  }, [draft, dirty, isNewPatch, activePresetId, activeWalkthroughId, practice])

  useEffect(() => {
    if (restored === undefined) return
    const asked = askedPatchIdRef.current
    pushShellToast(
      asked !== null && asked !== restored.patch.id
        ? `저장하지 않은 패치 ${restored.patch.name || restored.patch.id} 을 다시 열었습니다. 고른 패치는 열지 않았습니다. 패치 선택에서 고르면 저장할지 버릴지 묻습니다.`
        : `저장하지 않은 패치 ${restored.patch.name || restored.patch.id} 을 다시 열었습니다. 저장 버튼으로 반영할 수 있습니다.`,
      'info',
    )
  }, [restored])

  const closePresetSheet = useCallback(() => {
    if (saving) return
    setPresetSheetOpen(false)
    setPresetSheetError(null)
  }, [saving])

  const exitPresetPreview = useCallback(() => {
    const prev = savedBeforePresetRef.current
    savedBeforePresetRef.current = null
    setActivePresetId(null)
    setPresetSheetOpen(false)
    setPresetConflictMode('new')
    setPresetSheetError(null)
    setPresetProgress(null)
    setConfirmDelete(false)
    setHoveredFlowId(null)
    setOpError(null)
    clearBar2Modes()
    if (prev !== null) {
      setSelectedPatchId(prev.patchId)
      setDraft(prev.draft)
      setDirty(prev.dirty)
      setIsNewPatch(prev.isNew)
    }
  }, [clearBar2Modes])

  const exitWalkthrough = useCallback(() => {
    const prev = savedBeforeWalkthroughRef.current
    savedBeforeWalkthroughRef.current = null
    setActiveWalkthroughId(null)
    setPulsedCableIds([])
    setConfirmDelete(false)
    setHoveredFlowId(null)
    setOpError(null)
    clearBar2Modes()
    if (prev !== null) {
      setSelectedPatchId(prev.patchId)
      setDraft(prev.draft)
      setDirty(prev.dirty)
      setIsNewPatch(prev.isNew)
      setExpandedStrips(prev.expandedStrips)
      setCategory(prev.category)
      setFocusedGoalId(prev.focusedGoalId)
      setToolFilter(prev.toolFilter)
    }
  }, [clearBar2Modes])

  const keepWalkthroughPatch = useCallback(() => {
    if (!props.canWrite || draft === null) return
    savedBeforeWalkthroughRef.current = null
    setActiveWalkthroughId(null)
    setPulsedCableIds([])
    // The coach promises a switched-off draft, and the power switch also works in practice mode.
    setDraft((prev) => {
      if (prev === null) return null
      const next = { ...prev, enabled: false }
      return { ...next, toml: renderPatchToml(next) }
    })
    setIsNewPatch(true)
    setDirty(true)
    setConfirmDelete(false)
    setOpError(null)
    pushShellToast('연습 패치를 초안으로 남겼습니다. 저장 버튼으로 반영할 수 있습니다.', 'success')
  }, [props.canWrite, draft])

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      // A key something nearer the reader already handled, such as the module card's Esc, is not the rack's.
      // The Keeper create dialog closes on its own Escape, so the rack keeps its state while it is open.
      if (!isDismissEscape(event) || openPopover !== null || keeperCreateOpen) return
      if (presetSheetOpen) {
        // Keep Escape in this layer while the save is pending, including
        // the browser's default cancel action on a held key.
        event.preventDefault()
        if (!event.repeat) closePresetSheet()
        return
      }
      if (event.repeat) return
      if (event.target instanceof Element && event.target.getAttribute('aria-controls') === keeperCardId) {
        event.preventDefault()
        setOpenKeeperKey(null)
      } else if (armedOutJack !== null) {
        setArmedOutJack(null)
        setHoveredInJack(null)
        setPointer(null)
      } else if (confirmDelete) {
        setConfirmDelete(false)
      } else if (openKeeperKey !== null) {
        setOpenKeeperKey(null)
      } else if (selectedCableId !== null || pinnedFlowId !== null) {
        setSelectedCableId(null)
        setPinnedFlowId(null)
      } else if (renaming !== null) {
        setRenaming(null)
      } else if (creatingPatch) {
        setNewPatchForm(null)
      } else if (creatingGroup) {
        setGroupForm(null)
      } else if (walkFormOpen) {
        setWalkFormFor(null)
      } else if (practice !== null) {
        // Escape dismisses selections. Leaving a practice page is a navigation.
        return
      } else if (activePresetId !== null) {
        exitPresetPreview()
      } else if (activeWalkthroughId !== null) {
        exitWalkthrough()
      } else if (fullscreen) {
        setFullscreen(false)
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [
    openPopover,
    keeperCreateOpen,
    practice,
    presetSheetOpen,
    closePresetSheet,
    armedOutJack,
    confirmDelete,
    selectedCableId,
    pinnedFlowId,
    renaming,
    creatingPatch,
    creatingGroup,
    walkFormOpen,
    activePresetId,
    exitPresetPreview,
    activeWalkthroughId,
    exitWalkthrough,
    openKeeperKey,
    keeperCardId,
    fullscreen,
  ])

  const presetIds = new Set(presets.map((preset) => preset.id))
  const otherTemplates = serverTemplates.filter((template) => !presetIds.has(template.templateId))
  const showPresetSheet = presetSheetOpen && activePreset !== null
  useEffect(() => {
    const dialog = presetDialog.current
    if (!showPresetSheet || !dialog) return
    dialog.showModal()
    return () => {
      dialog.close()
      // Success replaces the preview, including the original Apply button.
      if (document.activeElement === document.body) {
        const target = applyPresetButton.current ?? patchPicker.current
        target?.focus({ preventScroll: true })
      }
    }
  }, [showPresetSheet])
  useFocusScope({ containerRef: presetPanel, active: showPresetSheet, initialFocus: 'container', restoreFocus: false })

  useEffect(() => {
    if (practice === null && activePresetId !== null && snapshot !== null && activePreset === null) {
      exitPresetPreview()
      setOpError('이 서버가 선택한 프리셋을 더 이상 제공하지 않습니다. 원래 패치로 돌아왔습니다.')
    }
  }, [practice, activePresetId, snapshot, activePreset, exitPresetPreview, setOpError])
  // Edits that a step to another patch would drop. A preset preview and a
  // walkthrough are sandboxes: the patch they set aside comes back on the way out.
  const editsOnRack = dirty && draft !== null && activePreset === null && !inWalkthrough
  editsOnRackRef.current = editsOnRack
  draftHeldRef.current = editsOnRack || isNewPatch || activePreset !== null || inWalkthrough
  const liveGroups = snapshot?.groups ?? []
  // RFC #59499 D2: a group that names services reads which Keepers hold them, from the read the Keepers
  // roster draws its marks from. A rack whose groups ask for nothing does not ask.
  useKeeperIdentityConnections(
    liveGroups.some((g) => g.requiredIdentities.length > 0)
    || (showPresetSheet && activePreset.groups.some((g) => g.requiredIdentities.length > 0)),
  )
  const identityRead = readKeeperIdentityConnections()
  const wizardGroups = useMemo(
    () => (snapshot?.groups ?? []).map((g) => ({ id: g.id, name: g.name })),
    [snapshot?.groups],
  )
  // A template update changes the practice example immediately. The ordinary
  // editor keeps its own draft, including the groups that draft still needs.
  const presetPreview = useMemo(
    () => (activePreset !== null ? buildPresetPreviewGroups(activePreset, liveGroups, draft?.cables) : null),
    [activePreset, liveGroups, draft?.cables],
  )
  const walkthroughPreview = useMemo(
    () => (activeWalkthrough !== null ? buildWalkthroughSandboxGroups(activeWalkthrough, liveGroups) : null),
    [activeWalkthrough, liveGroups],
  )
  // 「연습 패치 남기기」 is off while a group is missing: a patch kept without its groups is saved
  // but reaches no one, and the rack stops drawing cables to a group it does not have.
  const missingGroupIds = useMemo(
    () => (activeWalkthrough !== null ? missingWalkthroughGroupIds(draft, liveGroups) : []),
    [activeWalkthrough, draft, liveGroups],
  )
  const groups =
    presetPreview !== null
      ? presetPreview.groups
      : walkthroughPreview !== null
        ? walkthroughPreview.groups
        : liveGroups
  const roleByGroupId = presetPreview?.roleByGroupId ?? walkthroughPreview?.roleByGroupId ?? null
  const patches = snapshot?.patches ?? []
  // A save acknowledges one immutable draft and one navigation. The user
  // can edit or cancel, and the destination can change.
  const editor = { draft, pendingMove, hasFormInput, patches }
  const latestEditor = useRef(editor)
  latestEditor.current = editor
  useEffect(() => {
    if (pendingMove !== null && hasFormInput) setPendingMove(null)
  }, [hasFormInput, pendingMove])
  // A patch file that could not be read is not among `patches`, and still holds its id.
  const takenPatchIds = useMemo(
    () => [
      ...(snapshot?.patches ?? []).map((p) => p.id),
      ...(snapshot?.refusedPatches ?? []).map((f) => f.idOrFile),
    ],
    [snapshot?.patches, snapshot?.refusedPatches],
  )
  const throughput = snapshot?.goalThroughput ?? emptyThroughput()
  const utilities = draft?.utilities ?? []
  const walks = draft?.walks ?? []
  const savedPatchId = activePresetId === null && activeWalkthroughId === null && !isNewPatch ? draft?.id ?? null : null
  const savedShownPatch = savedPatchId === null ? null : patches.find((patch) => patch.id === savedPatchId) ?? null
  const savedShownCables = useMemo(() => savedShownPatch?.cables ?? [], [savedShownPatch])
  const cables = useMemo(() => {
    if (draft === null) return []
    if (savedPatchId === null) return draft.cables
    return cablesWithActivity(draft.cables, lastRead.epoch === epoch ? savedShownCables : [])
  }, [draft, savedPatchId, lastRead.epoch, epoch, savedShownCables])

  // 보기 shows what the patch does; 편집 shows every module to wire it. Each patch put on the rack
  // opens in its own default mode, and the reader's choice holds until another one is put there.
  const shownPatchKey = `${activePresetId ?? ''}|${activeWalkthroughId ?? ''}|${draft?.id ?? ''}`
  const shownDefaultMode = defaultRackMode({
    isNew: isNewPatch,
    sandbox: activePresetId !== null || activeWalkthroughId !== null,
    cableCount: cables.length,
    unsaved: dirty,
  })
  const [chosenMode, setChosenMode] = useState<{ readonly key: string; readonly mode: RackMode }>(
    () => ({ key: shownPatchKey, mode: shownDefaultMode }),
  )
  if (chosenMode.key !== shownPatchKey) setChosenMode({ key: shownPatchKey, mode: shownDefaultMode })
  const rackMode = practice === 'example' || practice === 'it-studio'
    ? 'view' : chosenMode.key === shownPatchKey ? chosenMode.mode : shownDefaultMode
  const viewing = rackMode === 'view'

  const workspaceKeeperNames = useMemo(() => {
    const set = new Set<string>()
    for (const name of snapshot?.configuredKeeperNames ?? []) {
      if (name.trim()) set.add(name.trim())
    }
    for (const name of props.keeperNames ?? []) {
      if (name.trim()) set.add(name.trim())
    }
    for (const g of liveGroups) {
      for (const m of g.members) set.add(m.name)
    }
    for (const u of snapshot?.unresolvedKeepers ?? []) {
      if (u.keeperName.trim()) set.add(u.keeperName.trim())
    }
    return [...set].sort((a, b) => a.localeCompare(b))
  }, [snapshot?.configuredKeeperNames, snapshot?.unresolvedKeepers, props.keeperNames, liveGroups])

  // The server moves a Keeper between groups by writing its profile file, so
  // only a Keeper that has one can be put in a group. `null` when the snapshot
  // does not say which Keepers have one: the server then answers for each.
  const keepersWithProfile = useMemo(
    () => (snapshot?.configuredKeeperNames === undefined ? null : new Set(snapshot.configuredKeeperNames)),
    [snapshot?.configuredKeeperNames],
  )
  const canJoinGroup = (keeperName: string) => keepersWithProfile === null || keepersWithProfile.has(keeperName)

  const groupNameById = useMemo(
    () => new Map(groups.map((g) => [g.id, g.name || formatSlugTitle(g.id)])),
    [groups],
  )
  const utilById = useMemo(
    () => new Map(utilities.map((u) => [u.id, u])),
    [utilities],
  )

  const isLocked = Boolean(
    draft !== null && patchRequiresOperatorAuthority(draft) && !props.isAdmin,
  )
  // For a bound preset the displayed jacks are examples, not an editable draft.
  const bindingPreview = activePreset !== null && activePreset.outputBinding !== null
  const isReadOnly = inWalkthrough ? draft === null : (!props.canWrite || isLocked || bindingPreview || draft === null)
  // With no patch yet, the first cable starts an unsaved one.
  const canStartDraft = draft === null && props.canWrite && !inWalkthrough && snapshot !== null && !loading
  const permitsEdit = !isReadOnly || canStartDraft
  const canBeginCable = permitsEdit && !viewing
  // 보기 changes neither the patch shape nor the server's groups: cables, modules, their settings and
  // group members stay as they are. The power switch and the save button still work; they finish what 편집 began.
  const shapeLocked = isReadOnly || viewing
  // What a walk may hold, when this caller may write one: only an operator saves a patch that declares a walk.
  // Null leaves every walk as a card that shows what it declares.
  const walkVocabulary = shapeLocked || !props.isAdmin || inWalkthrough ? null : snapshot?.walkVocabulary ?? null
  const editBlockedReason = canBeginCable
    ? null
    : bindingPreview
      ? '출력 예시입니다. 이 프리셋 적용에서 실제 출력을 고른 뒤 저장한 패치를 편집하세요.'
    : practice !== null
      ? '케이블을 선택해 신호 경로를 확인하세요. 코스 1에서 직접 연결할 수 있습니다.'
    : permitsEdit
      ? VIEW_MODE_EDIT_NOTE
      : !props.canWrite && !inWalkthrough
      ? '읽기 전용입니다. 연결을 바꾸려면 쓰기 권한이 필요합니다.'
      : isLocked
        ? '운영자 전용 패치입니다. 관리자만 연결을 바꿀 수 있습니다.'
        : loading
          ? '패치를 불러오는 중입니다.'
          : '패치를 불러오지 못했습니다. 새로고침 뒤 다시 시도해 주세요.'

  const draftId = draft?.id ?? null
  const draftEnabled = draft?.enabled ?? false
  const peerEnabledPatches = useMemo(
    () => (draftId !== null && draftEnabled ? patches.filter((p) => p.enabled && p.id !== draftId) : []),
    [draftId, draftEnabled, patches],
  )

  const unsavedCableIds = useMemo<ReadonlySet<string>>(() => {
    if (draft === null) return new Set()
    if (activePreset !== null) {
      const baseSigs = new Set(activePreset.patch.cables.map(cableSignature))
      const out = new Set<string>()
      for (const c of draft.cables) {
        if (!baseSigs.has(cableSignature(c))) out.add(c.id)
      }
      return out
    }
    const persisted = patches.find((p) => p.id === draft.id)
    if (isNewPatch || persisted === undefined) {
      return new Set(draft.cables.map((c) => c.id))
    }
    const savedSigs = new Set(persisted.cables.map(cableSignature))
    const out = new Set<string>()
    for (const c of draft.cables) {
      if (!savedSigs.has(cableSignature(c))) out.add(c.id)
    }
    return out
  }, [draft, activePreset, patches, isNewPatch])

  const goalPhases = useMemo(() => {
    const map = new Map<string, string>()
    for (const g of props.goals ?? []) map.set(g.id, g.phase)
    return map
  }, [props.goals])

  const goalTitleById = useMemo(() => {
    const map = new Map<string, string>()
    for (const g of props.goals ?? []) map.set(g.id, g.title)
    return map
  }, [props.goals])

  const goalFilterIds = useMemo(() => {
    const set = new Set<string>()
    if (activePreset === null) {
      for (const gid of throughput.linkedGoalIds) set.add(gid)
    }
    for (const g of groups) {
      for (const gid of g.goals) set.add(gid)
    }
    for (const g of props.goals ?? []) set.add(g.id)
    return [...set].sort()
  }, [activePreset, throughput.linkedGoalIds, groups, props.goals])

  // A group a preset preview or a walkthrough draws but the server does not have has no members, so "has an
  // idle member" has no answer for it. Leaving it out of the context makes its gates read as unknown, not closed.
  const previewOnlyGroupIds = presetPreview?.previewOnlyGroupIds ?? walkthroughPreview?.previewOnlyGroupIds
  const gateContext = useMemo<GateEvalContext>(
    () => ({
      groups: previewOnlyGroupIds === undefined ? groups : groups.filter((g) => !previewOnlyGroupIds.has(g.id)),
      goalPhases,
    }),
    [groups, goalPhases, previewOnlyGroupIds],
  )

  const goalScope = useMemo(
    () => filterPatchByGoal(draft === null ? null : { ...draft, cables }, groups, focusedGoalId),
    [draft, cables, groups, focusedGoalId],
  )

  const flowChips = useMemo(
    () => buildFlowSummaryChips(goalScope.visibleCables, groups, utilities),
    [goalScope.visibleCables, groups, utilities],
  )

  const activeFlowId = hoveredFlowId ?? pinnedFlowId
  const activeFlowChip = useMemo(
    () => (activeFlowId !== null ? flowChips.find((c) => c.id === activeFlowId) ?? null : null),
    [activeFlowId, flowChips],
  )

  const wiredModuleKeys = useMemo(() => rackScopeOf(cables), [cables])
  // The modules this reader hid from a saved patch's 보기. A preview, a walkthrough or a new patch opens in 편집.
  const hiddenRecord = hiddenModulesByPatch.value
  const hiddenModules = useMemo(() => {
    const hidden = savedPatchId === null ? new Set<string>() : new Set(hiddenIn(hiddenRecord, savedPatchId))
    // Reveal a selected cable without changing the reader's saved shelf preferences.
    const selected = draft?.cables.find((c) => c.id === selectedCableId)
    if (selected) {
      for (const key of rackScopeOf([selected])) hidden.delete(key)
    }
    return hidden
  }, [hiddenRecord, savedPatchId, draft, selectedCableId])
  // 보기 draws the cables' ends less the hidden ones; 편집 still marks every module the cables do not name.
  const shelfScope = useMemo(
    () => (viewing ? shownScope(wiredModuleKeys, hiddenModules) : wiredModuleKeys),
    [viewing, wiredModuleKeys, hiddenModules],
  )
  const hiddenOnShelf = [...hiddenModules].filter((key) => wiredModuleKeys.has(key)).length
  const moduleItems = useMemo(() => moduleListItems(wiredModuleKeys, groupNameById), [wiredModuleKeys, groupNameById])

  const focusedCableIds = useMemo<ReadonlySet<string> | null>(
    () => (activeFlowChip !== null ? new Set(activeFlowChip.cableIds) : null),
    [activeFlowChip],
  )

  const focusedSocketKeys = useMemo<ReadonlySet<string> | null>(() => {
    const targetIds = new Set<string>()
    if (activeFlowChip !== null) {
      for (const id of activeFlowChip.cableIds) targetIds.add(id)
    }
    if (hoveredCableId !== null) targetIds.add(hoveredCableId)
    if (selectedCableId !== null) targetIds.add(selectedCableId)
    if (targetIds.size === 0) return null
    const sockets = new Set<string>()
    for (const c of goalScope.visibleCables) {
      if (targetIds.has(c.id)) {
        sockets.add(c.fromJack)
        sockets.add(c.toJack)
      }
    }
    return sockets
  }, [activeFlowChip, hoveredCableId, selectedCableId, goalScope.visibleCables])

  // A focus on modules the reader hid from 보기 has nothing drawn to light, so it dims nothing either.
  const focusedModuleKeys = useMemo<ReadonlySet<string> | null>(() => {
    if (focusedSocketKeys === null) return null
    const mods = new Set<string>()
    for (const jack of focusedSocketKeys) {
      const k = extractJackModuleKey(jack)
      if (k !== null && !hiddenModules.has(k)) mods.add(k)
    }
    return mods.size === 0 ? null : mods
  }, [focusedSocketKeys, hiddenModules])

  const wiredJacks = useMemo(() => {
    const set = new Set<string>()
    for (const c of cables) {
      set.add(c.fromJack)
      set.add(c.toJack)
    }
    return set
  }, [cables])


  const allTools = useMemo(
    () => mergeWiredTools(mergeWalkthroughTools(snapshot?.availableTools ?? [], activeWalkthrough), cables),
    [snapshot?.availableTools, activeWalkthrough, cables],
  )

  const walkthroughProgress = useMemo(
    () => (activeWalkthrough !== null
      ? evaluateWalkthroughProgress(activeWalkthrough, {
          draft,
          armedOutJack,
          selectedCableId,
          openPopover,
          expandedStrips,
          pulsedCableIds,
        })
      : null),
    [activeWalkthrough, draft, armedOutJack, selectedCableId, openPopover, expandedStrips, pulsedCableIds],
  )
  const walkthroughTargetTestId = walkthroughProgress?.targetTestId ?? null
  const walkthroughTargetJack =
    walkthroughTargetTestId !== null && walkthroughTargetTestId.startsWith('pb-jack-')
      ? walkthroughTargetTestId.slice('pb-jack-'.length)
      : null

  // The tool search narrows the 편집 shelf. 보기 shows every wired tool whatever the search holds,
  // however the rack came to 보기, so a search never hides a cable there.
  const shownToolFilter = viewing ? '' : toolFilter
  const filteredTools = useMemo(() => {
    const q = shownToolFilter.trim().toLowerCase()
    const matched = q.length === 0
      ? allTools
      : allTools.filter(
          (t) => t.toolName.toLowerCase().includes(q) || t.category.toLowerCase().includes(q),
        )
    return [...matched].sort((a, b) => {
      const aw = wiredModuleKeys.has(toolKey(a)) ? 0 : 1
      const bw = wiredModuleKeys.has(toolKey(b)) ? 0 : 1
      if (aw !== bw) return aw - bw
      return a.toolName.localeCompare(b.toolName)
    })
  }, [allTools, shownToolFilter, wiredModuleKeys])

  const allAddons = useMemo(
    () => mergeWiredAddons(snapshot?.availableAddons ?? [], cables),
    [snapshot?.availableAddons, cables],
  )

  // Whether something rings each out jack, as the server answers it. A jack it does not offer stays unknown.
  // The saved patch on the rack answers for its own cables' jacks; a jack it does not name falls back on the snapshot.
  const producedByJack = useMemo(
    () => jackRingsFor(snapshot?.outJacks ?? [], savedShownCables),
    [snapshot?.outJacks, savedShownCables],
  )
  const goalSources = useMemo(() => {
    const sources = new Map<string, { address: string; id: string | null; jacks: Set<string>; offered: boolean }>()
    const add = (jack: string, offered: boolean) => {
      const out = parseOutJack(jack)
      if (out === null || !isGoalSource(out.owner)) return
      const address = moduleAddrKey(out.owner)
      const source = sources.get(address) ?? {
        address, id: out.owner.kind === 'goal' ? out.owner.id : null, jacks: new Set<string>(), offered,
      }
      source.jacks.add(jack)
      sources.set(address, source)
    }
    for (const { jack } of snapshot?.outJacks ?? []) add(jack, true)
    // A saved cable keeps its socket even when the Goal is absent from the current catalog.
    for (const cable of cables) add(cable.fromJack, false)
    return [...sources.values()]
  }, [snapshot?.outJacks, cables])
  const silentJacks = useMemo(
    () => new Set([...producedByJack].filter(([, rings]) => !rings).map(([jack]) => jack)),
    [producedByJack],
  )

  // Partition plugins so EACH plugin renders EXACTLY ONCE as a unified card (zero duplicates!).
  const { topAddons, botAddons } = useMemo(() => {
    const top: PatchbayAddonPort[] = []
    const bot: PatchbayAddonPort[] = []
    for (const addon of allAddons) {
      const key = addonKey(addon)
      const hasWiredOut = wiredOutPortsFor(key, cables).length > 0
      const hasWiredIn = cables.some((c) => splitInJack(c.toJack)?.module === key)
      if (activePreset !== null && !hasWiredOut && !hasWiredIn && armedOutJack === null) {
        continue
      }
      if (addon.outputs.length > 0 || hasWiredOut) {
        top.push(addon)
      } else {
        bot.push(addon)
      }
    }
    return { topAddons: top, botAddons: bot }
  }, [allAddons, cables, activePreset, armedOutJack])

  // The Keepers a cable of the patch plugs a guest jack of, and, while an operator edits, the Keepers a walk of
  // the patch borrows: the server takes a Keeper's guest message only into a walk the patch declares with that
  // Keeper. The server offers the jacks on every Keeper; listing them on each would put a socket no patch but a
  // guest patch uses beside every Keeper's 받은함.
  const guestKeeperNames = useMemo(() => {
    const names = new Set<string>()
    if (walkVocabulary !== null) for (const walk of walks) names.add(walk.keeper)
    for (const cable of cables) {
      const from = parseOutJack(cable.fromJack)
      if (from?.port.kind === 'guest_message' && from.owner.kind === 'keeper') names.add(from.owner.name)
      const to = parseInJack(cable.toJack)
      if (to?.port.kind === 'guest_reply' && to.target.kind === 'keeper') names.add(to.target.name)
    }
    return names
  }, [cables, walks, walkVocabulary])

  // Every Keeper a cable can reach by name: group members, the workspace's Keepers and those the cables name.
  const directKeepers = useMemo(() => {
    const names = new Set<string>([
      ...groups.flatMap((g) => g.members.map((m) => m.name)),
      ...workspaceKeeperNames,
      ...keepersWiredBy(cables),
    ])
    return [...names]
      .map((name) => ({ name, wired: wiredModuleKeys.has(keeperKey(name)) }))
      .sort((a, b) => {
        if (a.wired !== b.wired) return a.wired ? -1 : 1
        return a.name.localeCompare(b.name)
      })
  }, [groups, workspaceKeeperNames, cables, wiredModuleKeys])
  // The patchbay's read of each member's model turn. A Keeper in no group has none.
  const memberTurnByName = useMemo(
    () => new Map(groups.flatMap((g) => g.members.map((m) => [m.name, m.status] as const))),
    [groups],
  )

  const activeWave = useMemo(() => {
    if (preview?.scope !== previewScope || preview.patchId !== draftId) return null
    const routes = new Set(goalScope.visibleCables.map(cableSignature))
    return preview.wave.hops.every((hop) => routes.has(hop.route)) ? preview.wave : null
  }, [preview, previewScope, draftId, goalScope.visibleCables])
  useLayoutEffect(() => {
    if (preview !== null && activeWave === null) setPreview(null)
  }, [preview, activeWave])
  const observedPatch = practice === null && savedShownPatch?.enabled && draftEnabled
    && lastRead.epoch === epoch && loadError === null
    ? lastRead.patches?.find((patch) => patch.id === savedPatchId) ?? null : null
  const activity = useCableActivity(observedPatch, goalScope.visibleCables, epoch, activeWave)
  const { reachedJacks, reachedModules, observedIds } = activity
  const blockedUtils = useMemo(() => new Set(activeWave?.blockedUtilities ?? []), [activeWave])

  const moduleFlowTooltip = useCallback((moduleKey: string, fallback: string): string => {
    const lines = cables
      .filter((c) => extractJackModuleKey(c.fromJack) === moduleKey || extractJackModuleKey(c.toJack) === moduleKey)
      .map((c) => describeCableFlow(c, groupNameById, utilById))
    return lines.length > 0 ? `${fallback}\n${lines.join('\n')}` : fallback
  }, [cables, groupNameById, utilById])

  const triggerWave = useCallback((wave: SignalWave, patchId = draftId) => {
    setPreview({ scope: previewScope, patchId, wave })
    if (waveTimerRef.current !== null) clearTimeout(waveTimerRef.current)
    waveTimerRef.current = setTimeout(() => {
      if (mountedRef.current) setPreview(null)
    }, wave.totalDurationMs)
  }, [previewScope, draftId])

  // A preview counts only when the wave actually traversed a lesson cable. The flash
  // on connecting a new cable is separate and never completes the preview step.
  const previewSignal = useCallback((request: WalkthroughPulseRequest, nextDraft?: PatchbayPatch | null) => {
    const lines = nextDraft?.cables ?? goalScope.visibleCables
    const modules = nextDraft?.utilities ?? utilities
    const source = request.kind === 'jack' ? request.fromJack : lines.find((c) => c.id === request.cableId)?.fromJack
    if (source === undefined) return
    if (silentJacks.has(source)) {
      pushShellToast(SILENT_PULSE_NOTE, 'info')
      return
    }
    const options = { waveId: ++waveSeqRef.current, gateContext, silentJacks }
    const wave = request.kind === 'cable'
      ? traceCablePulse(request.cableId, lines, modules, options)
      : traceSignalFlow(source, lines, modules, options)
    triggerWave(wave, nextDraft?.id ?? draftId)
    if (walkthroughProgress !== null && !walkthroughProgress.allDone) {
      const passed = wave.hops.filter((hop) => !hop.blockedByGate)
      setPulsedCableIds(passed.map((hop) => hop.cableId))
      if (passed.length !== wave.hops.length) {
        pushShellToast('통과 조건에서 신호가 멈췄습니다. 케이블의 통과 조건을 확인하세요.', 'info')
      }
    }
  }, [silentJacks, goalScope.visibleCables, utilities, gateContext, triggerWave, walkthroughProgress, draftId])

  const handlePulseJack = useCallback((fromJack: string) => {
    previewSignal({ kind: 'jack', fromJack })
  }, [previewSignal])

  const exampleStarted = useRef(false)
  useEffect(() => {
    if (practice !== 'example' || chassisEl === null || exampleStarted.current) return
    exampleStarted.current = true
    handlePulseJack(HANDOFF_SOURCE)
  }, [practice, chassisEl, handlePulseJack])

  const mutateDraft = useCallback((updater: (prev: PatchbayPatch) => PatchbayPatch) => {
    setDraft((prev) => {
      if (prev === null) return null
      const next = updater(prev)
      return { ...next, toml: renderPatchToml(next) }
    })
    setDirty(true)
    setConfirmDelete(false)
    setOpError(null)
    setPulsedCableIds([])
  }, [])

  const handleStartWalkthrough = (track: WalkthroughTrack) => {
    if (keepFormBeforeMove()) return
    if (activeWalkthroughId === track.id) {
      exitWalkthrough()
      return
    }
    if (activeWalkthroughId === null) {
      const priorPreset = savedBeforePresetRef.current
      savedBeforePresetRef.current = null
      setActivePresetId(null)
      setPresetSheetOpen(false)
      setPresetConflictMode('new')
      setPresetSheetError(null)
      setPresetProgress(null)
      savedBeforeWalkthroughRef.current = {
        patchId: priorPreset !== null ? priorPreset.patchId : selectedPatchId,
        draft: priorPreset !== null ? priorPreset.draft : (draft ? clonePatch(draft) : null),
        dirty: priorPreset !== null ? priorPreset.dirty : dirty,
        isNew: priorPreset !== null ? priorPreset.isNew : isNewPatch,
        expandedStrips: new Set(expandedStrips),
        category,
        focusedGoalId,
        toolFilter,
      }
    }
    const sandbox = createWalkthroughSandboxPatch(track, patches.map((p) => p.id))
    setActiveWalkthroughId(track.id)
    setPulsedCableIds([])
    setSelectedPatchId(sandbox.id)
    setDraft(sandbox)
    setIsNewPatch(true)
    setDirty(false)
    setConfirmDelete(false)
    setCategory('all')
    setFocusedGoalId(null)
    setToolFilter('')
    setExpandedStrips(new Set())
    setHoveredFlowId(null)
    setOpError(null)
    clearBar2Modes()
  }

  const handleWalkthroughAutofill = () => {
    if (activeWalkthrough === null || draft === null) return
    const res = applyWalkthroughStepAutofill(activeWalkthrough, {
      draft,
      armedOutJack,
      selectedCableId,
      openPopover,
      expandedStrips,
      pulsedCableIds,
    })
    if (res.closePopover) setOpenPopover(null)
    if (res.expandStripKey !== undefined) {
      const key = res.expandStripKey
      setExpandedStrips((prev) => {
        if (prev.has(key)) return prev
        const next = new Set(prev)
        next.add(key)
        return next
      })
    }
    if (res.nextDraft !== null) {
      setDraft(res.nextDraft)
      setDirty(true)
      setConfirmDelete(false)
      setOpError(null)
      setPulsedCableIds([])
    }
    if (res.armedOutJack !== undefined) {
      setArmedOutJack(res.armedOutJack)
      setHoveredInJack(null)
      setPointer(null)
    }
    if (res.selectedCableId !== undefined) {
      setSelectedCableId(res.selectedCableId)
      setPinnedFlowId(null)
    }
    if (res.triggerPulse !== undefined) previewSignal(res.triggerPulse, res.nextDraft)
  }

  /** Puts a server template on the rack as a patch no one has saved yet. It
   *  stays off until the reader turns it on: its module names are role seats.
   *  `alsoTaken` are patch ids taken since this screen was drawn. */
  const openTemplate = (template: PatchbayTemplate, alsoTaken: readonly string[]) => {
    const opened = patchFromTemplate(template, [...takenPatchIds, ...alsoTaken])
    startNewPatch(opened)
    const hint = opened.utilities.some(isFusionSeat)
      ? '패널과 심판 배선을 고르고 결과를 받을 잭에 연결하세요.'
      : '모듈 이름은 역할 자리입니다. 실제 Keeper·그룹으로 바꾸고 켠 뒤 저장하세요.'
    pushShellToast(
      `템플릿 「${template.patch.name || template.templateId}」 을 꺼진 초안 ${opened.id} 로 열었습니다. ${hint}`,
      'info',
    )
  }

  /** The menu item is off for a reader who cannot write. Edits are asked
   *  about first, as before any other new patch. */
  const handleOpenTemplate = (template: PatchbayTemplate) => {
    if (keepFormBeforeMove()) return
    if (askBeforeReplacing({ kind: 'template', template })) return
    openTemplate(template, [])
  }

  const handleTogglePreset = (preset: PatchbayPreset) => {
    if (keepFormBeforeMove()) return
    if (activePresetId === preset.id) {
      exitPresetPreview()
      return
    }
    if (activePresetId === null) {
      const priorWalkthrough = savedBeforeWalkthroughRef.current
      savedBeforeWalkthroughRef.current = null
      setActiveWalkthroughId(null)
      setPulsedCableIds([])
      savedBeforePresetRef.current = priorWalkthrough !== null
        ? {
            patchId: priorWalkthrough.patchId,
            draft: priorWalkthrough.draft,
            dirty: priorWalkthrough.dirty,
            isNew: priorWalkthrough.isNew,
          }
        : {
            patchId: selectedPatchId,
            draft: draft ? clonePatch(draft) : null,
            dirty,
            isNew: isNewPatch,
          }
      if (priorWalkthrough !== null) {
        setExpandedStrips(priorWalkthrough.expandedStrips)
        setCategory(priorWalkthrough.category)
        setToolFilter(priorWalkthrough.toolFilter)
      }
    }
    setActivePresetId(preset.id)
    setSelectedPatchId(preset.patch.id)
    setDraft(clonePatch(preset.patch))
    setIsNewPatch(!patches.some((p) => p.id === preset.patch.id))
    setDirty(false)
    setConfirmDelete(false)
    setFocusedGoalId(null)
    setHoveredFlowId(null)
    setPresetSheetOpen(false)
    setPresetConflictMode('new')
    setPresetSheetError(null)
    setPresetProgress(null)
    setOpError(null)
    clearBar2Modes()
  }

  const openPresetRoleSheet = () => {
    if (activePreset === null || !props.canWrite || saving) return
    setPresetChoices(new Map())
    setPresetConflictMode('new')
    setPresetSheetError(null)
    setPresetProgress(null)
    setPresetSheetOpen(true)
  }

  const outputs = usePresetOutputs(
    showPresetSheet && props.isAdmin ? activePreset : null, snapshot?.availableAddons ?? [],
    epoch, saving, groups => setPresetChoices(previous =>
      new Map([...previous].filter(([, group]) => groups.has(group)))),
  )
  const outputBlocked = bindingPreview && (!outputs?.patch || outputs.stale)
  const presetHasConflict =
    activePreset !== null && patches.some((p) => p.id === activePreset.patch.id)
  const priorDraftId = savedBeforePresetRef.current?.dirty ? savedBeforePresetRef.current.draft?.id : undefined
  const protectsDraftId = activePreset !== null && activePreset.patch.id === priorDraftId
  const suggestedPresetId = useMemo(() => {
    if (activePreset === null) return ''
    const reserved = priorDraftId ? [...takenPatchIds, priorDraftId] : takenPatchIds
    return nextUniqueSlug(activePreset.patch.id, reserved)
  }, [activePreset, takenPatchIds, priorDraftId])
  const isDisabledCopy = protectsDraftId || (presetHasConflict && presetConflictMode === 'new')
  // The sheet and the save share one document. The Add-on jacks of a template that binds its
  // outputs are examples until the user chooses a running installation and its outputs.
  const presetPatch = ((): PatchbayPatch | null => {
    if (activePreset === null || outputBlocked) return null
    const raw = outputs?.patch ??
      (draft !== null && draft.id === activePreset.patch.id ? draft : activePreset.patch)
    if (!isDisabledCopy) return raw
    const base = raw.name.trim() || activePreset.patch.name || activePreset.patch.id
    const name = base.endsWith('(사본)') ? base : `${base} (사본)`
    return { ...raw, id: suggestedPresetId, name, enabled: false }
  })()
  const personal = (name: string) => bindingPreview && props.personalKeepers?.has(name)
  const roster = showPresetSheet && props.isAdmin && snapshot !== null
    ? presetRoster(liveGroups, snapshot.refusedGroups, outputs?.groups ?? activePreset.groups,
        workspaceKeeperNames, name => canJoinGroup(name) && !personal(name), presetChoices)
    : null
  const groupReadBlocked = props.isAdmin && (roster === null || roster.unread.length > 0)

  const applyGroupAndRoleProgressToSnapshot = (
    createdGroups: readonly PatchbayGroup[],
    assignedPairs: readonly { readonly keeperName: string; readonly groupId: string }[],
  ) => {
    if (createdGroups.length === 0 && assignedPairs.length === 0) return
    setSnapshot((prev) => (prev === null
      ? prev
      : { ...prev, groups: mergeGroupAndRoleProgress(prev.groups, createdGroups, assignedPairs) }))
  }

  const executeApplyPreset = async (assignKeepers: boolean) => {
    if (activePreset === null || presetPatch === null || !props.canWrite || saving || groupReadBlocked) return
    if (assignKeepers && roster?.invalid.length) return
    // All the sheet's controls become disabled during a write.
    presetPanel.current?.focus({ preventScroll: true })
    setSaving(true)
    setPresetSheetError(null)
    setOpError(null)
    const createdGroups: PatchbayGroup[] = []
    const assignedPairs: Array<{ readonly keeperName: string; readonly groupId: string }> = []

    const finishPresetApply = () => {
      // An older read can also finish *after* the write. Invalidate it
      // synchronously and replay it as a background update after rendering.
      const request = requestedRead.current
      if ((request === null || request === 'refresh') && rereads.cancelPending()) {
        requestedRead.current = null
        setLoading(false)
        setRefreshAfterPreset(true)
      }
      setSaving(false)
      setPresetProgress(null)
    }

    const failPresetApply = (baseMsg: string, toastPrefix?: string) => {
      applyGroupAndRoleProgressToSnapshot(createdGroups, assignedPairs)
      // A later external move must not turn an accepted assignment back
      // into a pending write on retry.
      if (assignedPairs.length > 0) {
        setPresetChoices(previous => {
          const next = new Map(previous)
          for (const { keeperName, groupId } of assignedPairs) {
            if (next.get(keeperName) === groupId) next.delete(keeperName)
          }
          return next
        })
      }
      finishPresetApply()
      const fullMsg = `${baseMsg}${formatPartialAppliedSuffix(createdGroups.length, assignedPairs.length)}`
      setPresetSheetError(fullMsg)
      setOpError(fullMsg)
      if (toastPrefix !== undefined) {
        pushShellToast(toastPrefix ? `${toastPrefix}: ${fullMsg}` : fullMsg, 'error')
      }
    }

    portsDuringApply.current = undefined
    const readyForWrite = () => {
      if (!outputs || outputs.stillCurrent(portsDuringApply.current)) return true
      setRefreshAfterPreset(true)
      failPresetApply('설치 또는 그 출력이 바뀌었거나 확인되지 않아 적용을 멈췄습니다. 연결과 배정을 다시 확인하세요.')
      return false
    }
    if (roster !== null) {
      const missingSpecs = roster.creating
      for (let i = 0; i < missingSpecs.length; i += 1) {
        if (!readyForWrite()) return
        const spec = missingSpecs[i]!
        setPresetProgress(`그룹 생성 중 (${i + 1}/${missingSpecs.length})…`)
        const gRes = await transport.saveGroup({
          id: spec.id,
          createOnly: true,
          name: spec.name,
          description: spec.description,
          instructions: spec.instructions,
          goals: spec.goals,
          requiredIdentities: spec.requiredIdentities,
          checks: spec.checks,
        })
        if (!mountedRef.current) return
        if (!gRes.ok) {
          failPresetApply(`${spec.name}: ${gRes.error.message}`)
          return
        }
        if (gRes.value.kind !== 'saved') {
          failPresetApply(`${spec.name}: ${gRes.value.reason}`)
          return
        }
        createdGroups.push(gRes.value.group)
      }

      if (assignKeepers) {
        const toAssign = roster.moves
        for (let i = 0; i < toAssign.length; i += 1) {
          if (!readyForWrite()) return
          const [keeperName, groupId] = toAssign[i]!
          if (transport.setKeeperGroup === undefined) {
            failPresetApply('Keeper 배정 API가 준비되지 않았습니다')
            return
          }
          setPresetProgress(`Keeper 배정 중 (${i + 1}/${toAssign.length})…`)
          const aRes = await transport.setKeeperGroup(keeperName, groupId)
          if (!mountedRef.current) return
          if (!aRes.ok) {
            failPresetApply(`${keeperName}: ${aRes.error.message}`)
            return
          }
          if (aRes.value.kind !== 'updated') {
            failPresetApply(`${keeperName}: ${aRes.value.reason}`)
            return
          }
          assignedPairs.push({ keeperName, groupId })
        }
      }
    }

    if (!readyForWrite()) return
    setPresetProgress('패치 저장 중…')
    const toml = renderPatchToml(presetPatch)
    // Only replacing a patch this screen lists may write over a stored one.
    const pRes = await transport.savePatch(presetPatch.id, toml, !presetHasConflict || isDisabledCopy)
    if (!mountedRef.current) return
    if (!pRes.ok) {
      failPresetApply(pRes.error.message, '프리셋 저장 오류')
      return
    }
    const presetSave = pRes.value
    switch (presetSave.kind) {
      case 'saved':
        break
      case 'already_exists':
        failPresetApply(
          `${presetSave.id} 은 이미 저장돼 있어 덮어쓰지 않았습니다. 새로고침으로 목록을 다시 읽은 뒤 적용해 주세요.`,
          '',
        )
        return
      case 'validation_failure':
      case 'authority_denied':
        failPresetApply(presetSave.reason, '')
        return
      case 'walk_refused':
        failPresetApply(walkRefusalsMessage(presetSave.refusals), '')
        return
      case 'storage_failure':
        failPresetApply(storageFailureMessage(presetSave.reason), '')
        return
      default: {
        const unhandled: never = presetSave
        return unhandled
      }
    }
    finishPresetApply()
    const savedPatch = presetSave.patch
    forgetUnwiredHidden(savedPatch)
    setSnapshot((prev) => {
      if (prev === null) return prev
      const updatedGroups = mergeGroupAndRoleProgress(prev.groups, createdGroups, assignedPairs)
      return { ...prev, groups: updatedGroups, patches: recordSavedPatch(prev.patches, savedPatch) }
    })
    if (savedBeforePresetRef.current?.dirty) {
      exitPresetPreview()
      pushShellToast(`${activePreset.shortLabel} 적용 완료 · 편집하던 패치로 돌아왔습니다.`, 'success')
      return
    }
    savedBeforePresetRef.current = null
    setActivePresetId(null)
    setPresetSheetOpen(false)
    setPresetConflictMode('new')
    setSelectedPatchId(savedPatch.id)
    setDraft(clonePatch(savedPatch))
    setIsNewPatch(false)
    setDirty(false)
    setConfirmDelete(false)
    pushShellToast(`프리셋 적용됨: ${activePreset.shortLabel}`, 'success')
  }

  /** Asks before a new patch replaces edits: those on the rack, or those a
   *  preview or a walkthrough set aside. True when the reader is being asked. */
  const askBeforeReplacing = (move: PendingMove): boolean => {
    const setAside = savedBeforePresetRef.current ?? savedBeforeWalkthroughRef.current
    if (setAside !== null && setAside.dirty && setAside.draft !== null) {
      // Leaving the preview or the walkthrough puts the edited patch back on
      // the rack, where it is asked about.
      if (activePresetId !== null) exitPresetPreview()
      if (activeWalkthroughId !== null) exitWalkthrough()
      setPendingMove(move)
      return true
    }
    if (editsOnRack) {
      setPendingMove(move)
      return true
    }
    return false
  }

  /** Asks first when opening another patch would drop edits on this one. */
  const handleSelectPatch = (patchId: string) => {
    if (keepFormBeforeMove()) return
    const setAside = savedBeforePresetRef.current ?? savedBeforeWalkthroughRef.current
    if (setAside !== null && setAside.dirty && setAside.draft !== null) {
      // Leaving the preview or the walkthrough puts the edited patch back on
      // the rack. Choosing that patch asks for no more; another one is asked about.
      const backOnRack = setAside.draft.id
      if (activePresetId !== null) exitPresetPreview()
      if (activeWalkthroughId !== null) exitWalkthrough()
      if (patchId !== backOnRack) setPendingMove({ kind: 'open', patchId })
      return
    }
    if (editsOnRack && patchId !== draft?.id) {
      setPendingMove({ kind: 'open', patchId })
      return
    }
    openStoredPatch(patchId)
  }

  const openStoredPatch = (patchId: string, stored = latestEditor.current.patches) => {
    const found = stored.find((p) => p.id === patchId)
    if (!found) {
      setOpError('열려던 패치가 목록에서 사라졌습니다. 다른 패치를 선택해 주세요.')
      return
    }
    savedBeforePresetRef.current = null
    savedBeforeWalkthroughRef.current = null
    setActivePresetId(null)
    setActiveWalkthroughId(null)
    setPulsedCableIds([])
    setPresetSheetOpen(false)
    setSelectedPatchId(found.id)
    setDraft(clonePatch(found))
    setIsNewPatch(false)
    setDirty(false)
    setConfirmDelete(false)
    setWalkFormFor(null)
    setHoveredFlowId(null)
    setOpError(null)
    clearBar2Modes()
  }

  /** Opens `patch` as a patch no one has saved yet. */
  const startNewPatch = (patch: PatchbayPatch) => {
    savedBeforePresetRef.current = null
    savedBeforeWalkthroughRef.current = null
    setActivePresetId(null)
    setActiveWalkthroughId(null)
    setPulsedCableIds([])
    setSelectedPatchId(patch.id)
    setDraft({ ...patch, toml: renderPatchToml(patch) })
    setIsNewPatch(true)
    setDirty(true)
    setConfirmDelete(false)
    setWalkFormFor(null)
    setNewPatchForm(null)
    setOpError(null)
    clearBar2Modes()
  }

  const handleCreatePatch = (event: SyntheticEvent) => {
    event.preventDefault()
    if (newPatchForm === null) return
    const slug = newPatchForm.slug.trim().toLowerCase()
    if (!validatePatchSlug(slug)) {
      setOpError('패치 ID는 영소문자·숫자·하이픈만 가능합니다')
      return
    }
    if (takenPatchIds.includes(slug)) {
      setOpError(`이미 존재하는 패치: ${slug}`)
      return
    }
    const patch = createEmptyPatch(slug, slug)
    if (askBeforeReplacing({ kind: 'new', patch })) {
      setNewPatchForm(null)
      return
    }
    startNewPatch(patch)
  }

  /** Carries out a step the reader was asked about. The edits on the rack are
   *  gone after it: saved first by the caller, or dropped. `alsoTaken` are
   *  patch ids taken since this screen was drawn: the id of a patch the
   *  caller has just saved. */
  const performMove = (move: PendingMove, alsoTaken: readonly string[]) => {
    setPendingMove(null)
    switch (move.kind) {
      case 'open':
        openStoredPatch(move.patchId)
        return
      case 'new':
        startNewPatch(move.patch)
        return
      case 'template':
        openTemplate(move.template, alsoTaken)
        return
      case 'revert': {
        const stored = patches.find((p) => p.id === draft?.id)
        if (stored === undefined) {
          setOpError('저장된 패치를 목록에서 찾지 못해 되돌리지 못했습니다. 새로고침한 뒤 다시 해 주세요.')
          return
        }
        setDraft(clonePatch(stored))
        setDirty(false)
        setConfirmDelete(false)
        setOpError(null)
        clearBar2Modes()
        return
      }
    }
  }

  const handleSaveThenMove = async (move: PendingMove) => {
    if (draft !== null && await handleSavePatch(move)) performMove(move, [draft.id])
  }

  // Hiding a module takes away what the reader had open in it: a member's card under a hidden group, and the
  // selected cable when one of its ends is hidden. Left set, they would come back unseen with the module.
  const forgetFocusInto = (moduleKey: string) => {
    const group = groups.find((g) => moduleAddrKey({ kind: 'group', id: g.id }) === moduleKey)
    if (group !== undefined && group.members.some((m) => memberCardKey(group.id, m.name) === openKeeperKey)) {
      setOpenKeeperKey(null)
    }
    const selected = cables.find((c) => c.id === selectedCableId)
    if (selected !== undefined && [selected.fromJack, selected.toJack].some((jack) => extractJackModuleKey(jack) === moduleKey)) {
      setSelectedCableId(null)
    }
  }

  // A saved patch keeps only the hidden modules its cables still name, so one wired again later is drawn.
  const forgetUnwiredHidden = (saved: PatchbayPatch) => {
    hiddenModulesByPatch.value = withOnlyWired(hiddenModulesByPatch.peek(), saved.id, rackScopeOf(saved.cables))
  }

  function takeFreeId(takenId: string, listed: PatchbaySnapshot | null) {
    setSaving(false)
    const usedIds = listed !== null
      ? [...listed.patches.map((p) => p.id), ...listed.refusedPatches.map((f) => f.idOrFile)]
      : takenPatchIds
    if (listed !== null) setSnapshot(listed)
    const freeId = nextFreePatchId(takenId, usedIds)
    setDraft((prev) => {
      if (prev === null) return prev
      const renamed = { ...prev, id: freeId, name: prev.name === takenId ? freeId : prev.name }
      return { ...renamed, toml: renderPatchToml(renamed) }
    })
    setSelectedPatchId(freeId)
    const notice = `${takenId} 은 이미 저장돼 있어 덮어쓰지 않았습니다. 초안 ID 를 ${freeId} 로 바꿨습니다. 저장을 다시 눌러 주세요.`
    setOpError(notice)
    pushShellToast(notice, 'error')
  }

  /** A successful write permits leaving only if the same draft and the
   *  reader's original choice to move are both still current. */
  const handleSavePatch = async (move?: PendingMove): Promise<boolean> => {
    if (draft === null || isReadOnly || inWalkthrough || saving || savingInFlightRef.current || keepFormBeforeMove()) return false
    savingInFlightRef.current = true
    setOpenPopover(null)
    setSaving(true)
    setOpError(null)
    setWalkRefusals(null)
    const toml = renderPatchToml(draft)
    let res
    try {
      res = await transport.savePatch(draft.id, toml, isNewPatch)
    } finally {
      savingInFlightRef.current = false
    }
    if (!mountedRef.current) return false
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      pushShellToast(`저장 오류: ${res.error.message}`, 'error')
      return false
    }
    switch (res.value.kind) {
      case 'already_exists': {
        // The id was taken after this screen last listed the patches, or by a
        // file it could not read. Nothing was written. The draft stays and
        // takes a free id, read from a fresh list.
        setSaving(true)
        requestedRead.current = { takenId: res.value.id }
        rereads.restart(0)
        return false
      }
      case 'saved': {
        const saved = res.value.patch
        forgetUnwiredHidden(saved)
        setSnapshot((prev) => {
          if (prev === null) return prev
          return { ...prev, patches: recordSavedPatch(prev.patches, saved) }
        })
        const current = latestEditor.current
        if (current.draft !== draft) {
          // The server owns the submitted version. Keep newer local edits,
          // including when this was the first save of a newly created patch.
          if (current.draft?.id === saved.id) {
            setIsNewPatch(false)
            pushShellToast('저장 요청 뒤에 바꾼 내용은 초안에 남아 있습니다.', 'info')
          }
          if (current.pendingMove === move) setPendingMove(null)
          return false
        }
        setDraft(clonePatch(saved))
        setSelectedPatchId(saved.id)
        setIsNewPatch(false)
        setDirty(false)
        setConfirmDelete(false)
        setPendingMove(null)
        pushShellToast(
          saved.enabled
            ? `저장됨: ${saved.name || saved.id}`
            : `${saved.name || saved.id} 저장됨 · 꺼져 있습니다. 패치 활성화 스위치를 켜고 저장하세요.`,
          'success',
        )
        return move === undefined || (current.pendingMove === move && !current.hasFormInput)
      }
      case 'validation_failure':
      case 'authority_denied':
        setOpError(res.value.reason)
        pushShellToast(res.value.reason, 'error')
        return false
      case 'walk_refused': {
        const message = walkRefusalsMessage(res.value.refusals)
        setWalkRefusals({ draft, refusals: res.value.refusals })
        setOpError(message)
        pushShellToast(message, 'error')
        return false
      }
      case 'storage_failure': {
        const message = storageFailureMessage(res.value.reason)
        setOpError(message)
        pushShellToast(message, 'error')
        return false
      }
      default: {
        const unhandled: never = res.value
        return unhandled
      }
    }
  }

  const handleDeletePatchClick = async () => {
    if (draft === null || isReadOnly || saving) return
    if (activePreset !== null) {
      exitPresetPreview()
      return
    }
    if (!confirmDelete) {
      setConfirmDelete(true)
      return
    }
    setConfirmDelete(false)
    if (isNewPatch) {
      const fallback = patches[0] ?? null
      setSelectedPatchId(fallback?.id ?? null)
      setDraft(fallback ? clonePatch(fallback) : null)
      setIsNewPatch(false)
      setDirty(false)
      return
    }
    setSaving(true)
    setOpError(null)
    const res = await transport.deletePatch(draft.id)
    if (!mountedRef.current) return
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      return
    }
    switch (res.value.kind) {
      case 'deleted': {
        const deletedId = res.value.id
        // A patch saved later under the same id starts with every module shown.
        hiddenModulesByPatch.value = withoutPatch(hiddenModulesByPatch.peek(), deletedId)
        const remaining = patches.filter((p) => p.id !== deletedId)
        setSnapshot((prev) => (prev ? { ...prev, patches: remaining } : prev))
        const next = remaining[0] ?? null
        setSelectedPatchId(next?.id ?? null)
        setDraft(next ? clonePatch(next) : null)
        setDirty(false)
        clearBar2Modes()
        pushShellToast(`삭제됨: ${deletedId}`, 'success')
        return
      }
      case 'not_found':
        setOpError(`찾을 수 없음: ${res.value.id}`)
        return
      case 'authority_denied':
      case 'validation_failure':
        setOpError(res.value.reason)
        return
      case 'storage_failure':
        setOpError(storageFailureMessage(res.value.reason))
        return
      default: {
        const unhandled: never = res.value
        return unhandled
      }
    }
  }

  const handleCreateGroup = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (!props.isAdmin || saving || newGroup === null) return
    const gid = newGroup.id.trim().toLowerCase()
    if (!validatePatchSlug(gid)) {
      setOpError('그룹 ID는 영소문자·숫자·하이픈만 가능합니다')
      return
    }
    const goalsList = newGroup.goals
      .split(',')
      .map((s) => s.trim())
      .filter((s) => s.length > 0)
    setSaving(true)
    setOpError(null)
    const res = await transport.saveGroup({
      id: gid,
      createOnly: true,
      name: newGroup.name.trim() || gid,
      description: '',
      instructions: '',
      goals: goalsList,
    })
    if (!mountedRef.current) return
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      return
    }
    if (res.value.kind === 'saved') {
      const saved = res.value.group
      setSnapshot((prev) => {
        if (!prev) return prev
        const exists = prev.groups.some((g) => g.id === saved.id)
        return {
          ...prev,
          groups: exists
            ? prev.groups.map((g) => (g.id === saved.id ? saved : g))
            : [...prev.groups, saved],
        }
      })
      // Clear only the submitted form. The user may have typed again or
      // opened another group before this response arrived.
      setGroupForm((current) => current?.fields === newGroup ? null : current)
      pushShellToast(`그룹 추가됨: ${saved.name || saved.id}`, 'success')
    } else {
      setOpError(res.value.reason)
    }
  }

  const handleDeleteGroup = async (groupId: string) => {
    if (!props.isAdmin || viewing || saving) return
    setSaving(true)
    setOpError(null)
    const res = await transport.deleteGroup(groupId)
    if (!mountedRef.current) return
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      return
    }
    switch (res.value.kind) {
      case 'deleted':
        setSnapshot((prev) => (prev ? { ...prev, groups: prev.groups.filter((g) => g.id !== groupId) } : prev))
        pushShellToast(`그룹 삭제됨: ${groupId}`, 'success')
        return
      case 'group_has_members':
        setOpError(`소속 Keeper가 남아 있습니다: ${res.value.members.join(', ')}`)
        return
      case 'not_found':
        setOpError(`찾을 수 없음: ${res.value.id}`)
        return
      case 'validation_failure':
      case 'authority_denied':
        setOpError(res.value.reason)
        return
    }
  }

  /** Puts a Keeper in a group, or takes it out of its group when `groupId` is null. */
  const handleMoveKeeper = async (keeperName: string, groupId: string | null) => {
    if (!props.isAdmin || viewing || saving || transport.setKeeperGroup === undefined) return
    setSaving(true)
    setOpError(null)
    const res = await transport.setKeeperGroup(keeperName, groupId)
    if (!mountedRef.current) return
    setSaving(false)
    if (!res.ok) {
      setOpError(res.error.message)
      return
    }
    switch (res.value.kind) {
      case 'updated':
        setSnapshot((prev) =>
          prev ? { ...prev, groups: moveKeeperBetweenGroups(prev.groups, keeperName, groupId) } : prev,
        )
        pushShellToast(
          groupId === null
            ? `${keeperName} 을 그룹에서 뺐습니다`
            : `${keeperName} 을 ${groupNameById.get(groupId) ?? groupId} 그룹에 넣었습니다`,
          'success',
        )
        return
      case 'group_not_found':
      case 'keeper_not_found':
      case 'validation_failure':
        setOpError(res.value.reason)
        return
    }
  }

  const handleAddUtility = (kind: PatchbayControlKind) => {
    if (shapeLocked || draft === null) return
    const prefix = kind === 'GATE' ? 'gate' : 'switch'
    const id = nextUniqueSlug(prefix, draft.utilities.map((u) => u.id))
    const util: PatchbayUtility = kind === 'GATE'
      ? { id, kind: 'GATE', gate: 'approval_clear', branches: [] }
      : { id, kind: 'SWITCH', gate: null, branches: ['ok=verdict:approved', 'fix=verdict:rejected'] }
    mutateDraft((prev) => ({ ...prev, utilities: [...prev.utilities, util] }))
  }

  const handleRemoveUtility = (utilityId: string) => {
    if (shapeLocked) return
    mutateDraft((prev) => removeUtilityFromPatch(prev, utilityId))
    if (selectedCableId !== null) {
      const sel = cables.find((c) => c.id === selectedCableId)
      if (sel && cableTouches(sel, moduleAddrKey({ kind: 'utility', id: utilityId }))) {
        setSelectedCableId(null)
        setPinnedFlowId(null)
      }
    }
  }

  const handleCreateWalk = (walk: PatchbayWalk) => {
    if (walkVocabulary === null) return
    mutateDraft((prev) => ({ ...prev, walks: [...prev.walks, walk] }))
    setWalkFormFor(null)
  }

  const handleChangeWalk = (walkId: string, change: WalkChange) => {
    if (walkVocabulary === null) return
    mutateDraft((prev) => ({ ...prev, walks: prev.walks.map((w) => (w.id === walkId ? { ...w, ...change } : w)) }))
  }

  const handleRemoveWalk = (walkId: string) => {
    if (walkVocabulary === null) return
    mutateDraft((prev) => removeWalkFromPatch(prev, walkId))
    if (selectedCableId !== null) {
      const sel = cables.find((c) => c.id === selectedCableId)
      if (sel && cableTouches(sel, walkKey(walkId))) {
        setSelectedCableId(null)
        setPinnedFlowId(null)
      }
    }
  }

  const handleUpdateUtilityGate = (utilityId: string, nextGate: string | null) => {
    if (shapeLocked) return
    mutateDraft((prev) => ({
      ...prev,
      utilities: prev.utilities.map((u) => (u.id === utilityId ? { ...u, gate: nextGate ?? 'true' } : u)),
    }))
  }

  const dropCableInHand = () => {
    setArmedOutJack(null)
    setHoveredInJack(null)
    setPointer(null)
  }

  /** 보기 puts down what only 편집 can finish: a cable in hand, an open builder, a pending delete. */
  const switchRackMode = (next: RackMode) => {
    if (next === 'view') {
      dropCableInHand()
      setOpenPopover(null)
      setConfirmDelete(false)
      setGroupForm(hideGroupForm)
      setWalkFormFor(null)
    }
    setChosenMode({ key: shownPatchKey, mode: next })
  }

  /** Picks up a cable at a 내보냄 jack. Holding a cable changes no patch.
   *  False when the rack cannot be edited; the reason is then shown. */
  const beginCable = (jack: string): boolean => {
    const reason = inactiveOutput(jack, producedByJack) ? SILENT_JACK_REASON : editBlockedReason
    if (reason !== null) {
      // A toast, and one at a time: the error line above the rack would push
      // the jacks down under the pointer between two clicks.
      if (blockedToastRef.current !== null) dismissShellToast(blockedToastRef.current)
      blockedToastRef.current = pushShellToast(reason, 'info')
      return false
    }
    if (keepFormBeforeMove()) return false
    setOpenPopover(null)
    setConfirmDelete(false)
    setSelectedCableId(null)
    setPinnedFlowId(null)
    setNewPatchForm(null)
    setGroupForm(hideGroupForm)
    setArmedOutJack(jack)
    setHoveredInJack(null)
    return true
  }

  const handleClickOutJack = (jack: string, shiftKey: boolean) => {
    if (shiftKey) {
      handlePulseJack(jack)
      return
    }
    if (armedOutJack === jack) {
      dropCableInHand()
      return
    }
    beginCable(jack)
  }

  /** Plugs a cable in. With no patch yet, the cable starts an unsaved one.
   *  False when the pair is refused; the reason is then shown. */
  const connectJacks = (fromJack: string, toJack: string): boolean => {
    if (!canBeginCable || inactiveOutput(fromJack, producedByJack)) return false
    const check = canConnectJacks(fromJack, toJack, utilities, cables, {
      isAdmin: props.isAdmin,
      peerEnabledPatches,
    })
    if (!check.ok) {
      setOpError(
        `${rejectReasonCode(check.reason)}: ${shortJackLabel(fromJack, groupNameById, utilById)} → ${shortJackLabel(toJack, groupNameById, utilById)}`,
      )
      return false
    }
    const added = newCable(cables, fromJack, toJack)
    const nextCables = [...cables, added]
    const slug = draft?.id ?? nextUniqueSlug('patch', takenPatchIds)
    if (draft === null) {
      startNewPatch({ ...createEmptyPatch(slug, slug), cables: [added] })
      pushShellToast(`${slug} 초안을 꺼진 채로 만들었습니다. 패치 활성화 스위치를 켜고 저장하세요.`, 'info')
    } else {
      mutateDraft((prev) => ({ ...prev, cables: [...prev.cables, added] }))
    }
    setArmedOutJack(null)
    setHoveredInJack(null)
    setPointer(null)
    setSelectedCableId(added.id)
    setPinnedFlowId(null)
    waveSeqRef.current += 1
    triggerWave(traceCablePulse(added.id, nextCables, utilities, { waveId: waveSeqRef.current, gateContext }), slug)
    return true
  }

  // Live snapshot of Patchbay state so async wizard wiring never reads stale render closures.
  const latestWizardWireCtxRef = useRef({
    draft,
    dirty,
    saving,
    isNewPatch,
    hasFormInput,
    takenPatchIds,
    peerEnabledPatches,
    utilities,
    cables,
    isLocked,
    inWalkthrough,
    activePreset,
    loading,
    snapshot,
    canWrite: props.canWrite,
    isAdmin: props.isAdmin,
    practice,
    gateContext,
  })
  latestWizardWireCtxRef.current = {
    draft,
    dirty,
    saving,
    isNewPatch,
    hasFormInput,
    takenPatchIds,
    peerEnabledPatches,
    utilities,
    cables,
    isLocked,
    inWalkthrough,
    activePreset,
    loading,
    snapshot,
    canWrite: props.canWrite,
    isAdmin: props.isAdmin,
    practice,
    gateContext,
  }

  const wizardPatch: WizardPatchTarget = loading ? { kind: 'loading' }
    : snapshot === null || loadError !== null || (draft === null && hasFormInput) ? { kind: 'unavailable' }
    : draft === null ? { kind: 'create', id: nextUniqueSlug('trigger-flow', takenPatchIds) }
    : {
        kind: dirty || isNewPatch || hasFormInput ? 'draft' : 'saved',
        id: draft.id, name: draft.name, enabled: draft.enabled,
      }

  /** Wires a cable created by the guided Trigger Setup Wizard into the live Patchbay patch. */
  const handleWizardWireCable = async (fromJack: string, toJack: string): Promise<WizardWireOutcome> => {
    const ctx = latestWizardWireCtxRef.current
    if (ctx.loading || ctx.snapshot === null) {
      return { state: 'skipped', reason: 'Patchbay 목록을 아직 불러오는 중이라 자동 케이블 연결을 건너뛰었습니다.' }
    }
    if (!ctx.isAdmin || !ctx.canWrite || ctx.isLocked || ctx.inWalkthrough || ctx.activePreset !== null || ctx.practice !== null) {
      return { state: 'skipped', reason: '읽기 전용 또는 미리보기 상태라 자동 케이블 연결을 건너뛰었습니다.' }
    }
    if (ctx.saving || savingInFlightRef.current) {
      return { state: 'failed', message: '다른 패치 저장이 진행 중입니다. 잠시 뒤 다시 시도해 주세요.' }
    }
    if (ctx.draft === null && ctx.hasFormInput) {
      return { state: 'skipped', reason: '입력 중인 폼이 있어 자동 케이블 연결을 건너뛰었습니다.' }
    }
    if (ctx.draft !== null && ctx.cables.some((c) => c.fromJack === fromJack && c.toJack === toJack)) {
      const savedPatch = ctx.snapshot.patches.find((p) => p.id === ctx.draft!.id)
      const persisted = !ctx.isNewPatch
        && Boolean(savedPatch?.cables.some((c) => c.fromJack === fromJack && c.toJack === toJack))
      return {
        state: 'already_wired',
        patchId: ctx.draft.id,
        patchName: ctx.draft.name || ctx.draft.id,
        patchEnabled: persisted ? savedPatch!.enabled : ctx.draft.enabled,
        unsavedDraft: !persisted,
        fromJack,
        toJack,
      }
    }
    const check = canConnectJacks(fromJack, toJack, ctx.utilities, ctx.cables, {
      isAdmin: ctx.isAdmin,
      peerEnabledPatches: ctx.peerEnabledPatches,
    })
    if (!check.ok) {
      return { state: 'failed', message: rejectReasonCode(check.reason) }
    }
    const added = newCable(ctx.cables, fromJack, toJack)
    const nextCables = [...ctx.cables, added]

    // Never silently save unrelated unsaved edits.
    if (ctx.draft !== null && (ctx.dirty || ctx.isNewPatch || ctx.hasFormInput)) {
      mutateDraft((prev) => ({ ...prev, cables: [...prev.cables, added] }))
      setSelectedCableId(added.id)
      setPinnedFlowId(null)
      waveSeqRef.current += 1
      triggerWave(traceCablePulse(added.id, nextCables, ctx.utilities, { waveId: waveSeqRef.current, gateContext: ctx.gateContext }))
      return {
        state: 'draft_added',
        patchId: ctx.draft.id,
        patchName: ctx.draft.name || ctx.draft.id,
        fromJack,
        toJack,
      }
    }

    const creatingNew = ctx.draft === null
    const baseDraft = ctx.draft
    const candidate: PatchbayPatch = creatingNew
      ? (() => {
          const slug = nextUniqueSlug('trigger-flow', ctx.takenPatchIds)
          const empty = createEmptyPatch(slug, slug)
          return {
            ...empty,
            enabled: true,
            cables: [added],
            operatorAuthority: patchRequiresOperatorAuthority({ ...empty, cables: [added] }),
          }
        })()
      : (() => {
          const cloned = clonePatch(ctx.draft!)
          const appended = [...cloned.cables, added]
          return {
            ...cloned,
            cables: appended,
            operatorAuthority: patchRequiresOperatorAuthority({ ...cloned, cables: appended }),
          }
        })()

    savingInFlightRef.current = true
    const cancelPendingReread = () => {
      const request = requestedRead.current
      if ((request === null || request === 'refresh') && rereads.cancelPending()) {
        requestedRead.current = null
        setLoading(false)
      }
    }
    cancelPendingReread()
    const startEpoch = currentSessionEpoch()
    setSaving(true)
    setOpError(null)
    try {
      const toml = renderPatchToml(candidate)
      const res = await transport.savePatch(candidate.id, toml, creatingNew)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) {
        return { state: 'failed', message: '세션이 변경되어 케이블 저장 결과를 반영하지 않았습니다.' }
      }
      if (!res.ok) {
        return { state: 'failed', message: res.error.message }
      }
      switch (res.value.kind) {
        case 'saved': {
          // Abort any overlapping pre-save reread before releasing the save guard.
          cancelPendingReread()
          const saved = res.value.patch
          forgetUnwiredHidden(saved)
          setSnapshot((prev) => {
            if (prev === null) return prev
            return { ...prev, patches: recordSavedPatch(prev.patches, saved) }
          })
          const cur = latestWizardWireCtxRef.current
          if (
            !cur.dirty
            && !cur.isNewPatch
            && cur.activePreset === null
            && !cur.inWalkthrough
            && (cur.draft === baseDraft || cur.draft?.id === (baseDraft?.id ?? saved.id))
          ) {
            const fresh = clonePatch(saved)
            laidOutDraftRef.current = fresh
            setDraft(fresh)
            setSelectedPatchId(saved.id)
            setIsNewPatch(false)
            setDirty(false)
            setSelectedCableId(added.id)
            setPinnedFlowId(null)
            waveSeqRef.current += 1
            triggerWave(traceCablePulse(added.id, saved.cables, saved.utilities, {
              waveId: waveSeqRef.current,
              gateContext: cur.gateContext,
            }), saved.id)
          }
          return {
            state: 'saved',
            patchId: saved.id,
            patchName: saved.name || saved.id,
            patchEnabled: saved.enabled,
            fromJack,
            toJack,
          }
        }
        case 'already_exists': {
          rereads.restart(0)
          return {
            state: 'failed',
            message: `패치 ID "${res.value.id}" 가 이미 존재해 목록을 새로고침했습니다. 패치베이에서 직접 연결해 주세요.`,
          }
        }
        case 'validation_failure':
        case 'authority_denied':
          return { state: 'failed', message: res.value.reason }
        case 'walk_refused':
          return { state: 'failed', message: walkRefusalsMessage(res.value.refusals) }
        case 'storage_failure':
          return { state: 'failed', message: storageFailureMessage(res.value.reason) }
        default: {
          const unhandled: never = res.value
          return unhandled
        }
      }
    } finally {
      savingInFlightRef.current = false
      if (mountedRef.current) setSaving(false)
    }
  }

  /** Saves an unsaved draft or turns on a disabled saved patch directly from Step 3 of the Trigger Wizard. */
  const handleWizardFinalizePatch = async (
    mode: 'save_draft' | 'activate',
    target: WizardPatchActionTarget,
  ): Promise<WizardPatchActionOutcome> => {
    const ctx = latestWizardWireCtxRef.current
    if (!ctx.isAdmin || !ctx.canWrite || ctx.isLocked || ctx.inWalkthrough || ctx.activePreset !== null || ctx.practice !== null) {
      return { ok: false, message: '읽기 전용 상태에서는 패치를 변경할 수 없습니다.' }
    }
    if (ctx.draft === null) {
      return { ok: false, message: '현재 열린 패치가 없습니다.' }
    }
    if (target.patchId !== undefined && ctx.draft.id !== target.patchId) {
      return { ok: false, message: '패치베이에서 다른 패치로 전환되었습니다. 해당 패치를 연 뒤 저장·활성화해 주세요.' }
    }
    if (!ctx.draft.cables.some((c) => c.fromJack === target.fromJack && c.toJack === target.toJack)) {
      return { ok: false, message: '현재 패치에서 방금 연결한 케이블이 제거되었거나 되돌려졌습니다.' }
    }
    if (ctx.hasFormInput) {
      return { ok: false, message: '열려 있는 패치 이름·그룹 입력 폼을 먼저 적용하거나 취소해 주세요.' }
    }
    if (mode === 'activate' && (ctx.dirty || ctx.isNewPatch)) {
      return { ok: false, message: '저장되지 않은 패치 변경 사항이 있습니다. 먼저 패치를 저장해 주세요.' }
    }
    if (ctx.saving || savingInFlightRef.current) {
      return { ok: false, message: '다른 패치 저장이 진행 중입니다. 잠시 뒤 다시 시도해 주세요.' }
    }
    const baseDraft = ctx.draft
    const creatingNew = mode === 'save_draft' && ctx.isNewPatch
    const candidate: PatchbayPatch = mode === 'activate'
      ? { ...clonePatch(baseDraft), enabled: true }
      : clonePatch(baseDraft)
    savingInFlightRef.current = true
    const cancelPendingReread = () => {
      const request = requestedRead.current
      if ((request === null || request === 'refresh') && rereads.cancelPending()) {
        requestedRead.current = null
        setLoading(false)
      }
    }
    cancelPendingReread()
    const startEpoch = currentSessionEpoch()
    setSaving(true)
    setOpError(null)
    try {
      const toml = renderPatchToml(candidate)
      const res = await transport.savePatch(candidate.id, toml, creatingNew)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) {
        return { ok: false, message: '세션이 변경되어 패치 저장 결과를 반영하지 않았습니다.' }
      }
      if (!res.ok) {
        return { ok: false, message: res.error.message }
      }
      switch (res.value.kind) {
        case 'saved': {
          cancelPendingReread()
          const saved = res.value.patch
          forgetUnwiredHidden(saved)
          setSnapshot((prev) => {
            if (prev === null) return prev
            const exists = prev.patches.some((p) => p.id === saved.id)
            const nextPatches = exists
              ? prev.patches.map((p) => (p.id === saved.id ? saved : p))
              : [...prev.patches, saved]
            return { ...prev, patches: nextPatches }
          })
          const cur = latestWizardWireCtxRef.current
          if (cur.draft === baseDraft && cur.activePreset === null && !cur.inWalkthrough) {
            const fresh = clonePatch(saved)
            laidOutDraftRef.current = fresh
            setDraft(fresh)
            setSelectedPatchId(saved.id)
            setIsNewPatch(false)
            setDirty(false)
            setConfirmDelete(false)
            setPendingMove(null)
          } else if (cur.draft?.id === saved.id) {
            setIsNewPatch(false)
          }
          return { ok: true, patchId: saved.id, patchName: saved.name || saved.id, patchEnabled: saved.enabled }
        }
        case 'already_exists':
          rereads.restart(0)
          return { ok: false, message: `패치 ID "${res.value.id}" 가 이미 존재해 목록을 새로고침했습니다.` }
        case 'validation_failure':
        case 'authority_denied':
          return { ok: false, message: res.value.reason }
        case 'walk_refused':
          return { ok: false, message: walkRefusalsMessage(res.value.refusals) }
        case 'storage_failure':
          return { ok: false, message: storageFailureMessage(res.value.reason) }
        default: {
          const unhandled: never = res.value
          return unhandled
        }
      }
    } finally {
      savingInFlightRef.current = false
      if (mountedRef.current) setSaving(false)
    }
  }

  const handleClickInJack = (toJack: string) => {
    if (armedOutJack !== null) connectJacks(armedOutJack, toJack)
  }

  const updateSelectedCable = (patchFields: Partial<PatchbayCable>) => {
    if (shapeLocked || selectedCableId === null) return
    mutateDraft((prev) => ({
      ...prev,
      cables: prev.cables.map((c) => (c.id === selectedCableId ? { ...c, ...patchFields } : c)),
    }))
  }

  const handleUnplugSelected = () => {
    if (shapeLocked || selectedCableId === null) return
    const target = selectedCableId
    mutateDraft((prev) => ({
      ...prev,
      cables: prev.cables.filter((c) => c.id !== target),
    }))
    setSelectedCableId(null)
    setPinnedFlowId(null)
  }

  const trackPointer = (clientX: number, clientY: number) => {
    if (chassisEl === null) return
    const rect = chassisEl.getBoundingClientRect()
    setPointer({ x: clientX - rect.left, y: clientY - rect.top })
  }

  const handleChassisPointerMove = (event: ReactPointerEvent<HTMLDivElement>) => {
    if (armedOutJack !== null) trackPointer(event.clientX, event.clientY)
  }

  const jackDrag = useJackDrag(armedOutJack, {
    onStart: (fromJack, clientX, clientY) => {
      if (!beginCable(fromJack)) return false
      trackPointer(clientX, clientY)
      return true
    },
    onMove: trackPointer,
    onDrop: (fromJack, toJack) => {
      // A cable released over nothing, or over a jack that refuses it, is put down.
      if (toJack === null || !connectJacks(fromJack, toJack)) dropCableInHand()
    },
    onCancel: dropCableInHand,
  })

  const selectedCable = selectedCableId !== null
    ? cables.find((c) => c.id === selectedCableId) ?? null
    : null
  // The picked cable as the saved patch has it: its passage lines are read by the saved cable, not the draft's.
  const savedSelectedCable = selectedCableId !== null
    ? savedShownCables.find((c) => c.id === selectedCableId)
    : undefined
  const hoveredCable = hoveredCableId !== null
    ? cables.find((c) => c.id === hoveredCableId) ?? null
    : null
  const ghostWire = useMemo<GhostWireState | null>(() => {
    if (armedOutJack === null) return null
    const compat = hoveredInJack !== null
      ? canConnectJacks(armedOutJack, hoveredInJack, utilities, cables, {
          isAdmin: props.isAdmin,
          peerEnabledPatches,
        }).ok
      : true
    return {
      fromJack: armedOutJack,
      pointer,
      snappedInJack: hoveredInJack !== null && compat ? hoveredInJack : null,
      compatible: compat,
    }
  }, [armedOutJack, hoveredInJack, pointer, utilities, cables, props.isAdmin, peerEnabledPatches])

  const isCompatibleTarget = useCallback(
    (toJack: string) =>
      armedOutJack !== null
      && canConnectJacks(armedOutJack, toJack, utilities, cables, {
        isAdmin: props.isAdmin,
        peerEnabledPatches,
      }).ok,
    [armedOutJack, utilities, cables, props.isAdmin, peerEnabledPatches],
  )

  const stripDimmed = (moduleKeys: readonly string[]): boolean => {
    if (goalScope.activeModuleKeys !== null && !moduleKeys.some((k) => goalScope.activeModuleKeys!.has(k))) {
      return true
    }
    if (focusedModuleKeys !== null && !moduleKeys.some((k) => focusedModuleKeys.has(k))) {
      return true
    }
    return false
  }

  // Only the empty hands-on lesson limits the palette. Worked examples use the
  // normal view shelf so every endpoint named by the server can be drawn.
  const handoffOnly = practice === 'course-1'
  const showDomain = category === 'all' || category === 'goals'
  const showTools = !handoffOnly && (category === 'all' || category === 'tools')
  const showPlugins = !handoffOnly && (category === 'all' || category === 'plugins')
  const showGroups = category === 'all' || category === 'groups' || category === 'goals'

  // The modules each shelf draws: every one in 편집, the cables' ends in 보기.
  const domainSources = useMemo(() => {
    const sources = DOMAIN_SOURCES.map(({ source, ports }) => ({
      address: moduleAddrKey({ kind: 'domain', source }), ports,
    }))
    // A saved sub-board is a separate cable endpoint. It has no new outputs.
    for (const address of wiredModuleKeys) {
      const owner = parseModuleAddr(address)
      if (owner?.kind === 'domain' && owner.source === 'board' && owner.subBoard !== undefined) {
        sources.push({ address, ports: [] })
      }
    }
    return sources
  }, [wiredModuleKeys])
  const shelfSources = onShelf(rackMode, shelfScope, domainSources, d => d.address)
  const shelfGoalSources = onShelf(rackMode, shelfScope, goalSources, (goal) => goal.address)
  const fusionPorts = useMemo(() => {
    const profiles = new Map<string, Set<string>>()
    const ports = (id: string) => {
      const existing = profiles.get(id)
      if (existing) return existing
      const outputs = new Set<string>()
      profiles.set(id, outputs)
      return outputs
    }
    for (const address of draft?.mounted ?? []) {
      const owner = parseModuleAddr(address)
      if (owner?.kind === 'fusion') ports(owner.id)
    }
    for (const output of snapshot?.outJacks ?? []) {
      const out = parseOutJack(output.jack)
      if (out?.owner.kind === 'fusion') ports(out.owner.id).add(out.portName)
    }
    for (const cable of cables) {
      const out = parseOutJack(cable.fromJack)
      const input = parseInJack(cable.toJack)
      if (out?.owner.kind === 'fusion') ports(out.owner.id).add(out.portName)
      if (input?.target.kind === 'fusion') ports(input.target.id)
    }
    return [...profiles]
  }, [draft?.mounted, snapshot?.outJacks, cables])
  const shelfFusions = onShelf(rackMode, shelfScope, fusionPorts, ([id]) => moduleAddrKey({ kind: 'fusion', id }))
  const scheduleIds = useMemo(() => {
    const ids = new Set<string>()
    for (const address of draft?.mounted ?? []) {
      const owner = parseModuleAddr(address)
      if (owner?.kind === 'schedule') ids.add(owner.id)
    }
    for (const cable of cables) {
      const owner = parseOutJack(cable.fromJack)?.owner
      if (owner?.kind === 'schedule') ids.add(owner.id)
    }
    return [...ids]
  }, [draft?.mounted, cables])
  const shelfSchedules = category === 'all'
    ? onShelf(rackMode, shelfScope, scheduleIds, (id) => moduleAddrKey({ kind: 'schedule', id }))
    : []
  const shelfTopAddons = onShelf(rackMode, shelfScope, topAddons, addonKey)
  const shelfBotAddons = onShelf(rackMode, shelfScope, botAddons, addonKey)
  const shelfTools = onShelf(rackMode, shelfScope, filteredTools, toolKey)
  const shelfUtilities = onShelf(rackMode, shelfScope, utilities, (u) => moduleAddrKey({ kind: 'utility', id: u.id }))
  // A walk that only reviews shows in the card of the walk it reviews. The server lets no cable onto it in a patch
  // that is switched on; one a cable touches all the same (a patch switched off is not held to that) keeps its jacks.
  // While an operator edits, every walk has a strip of its own, since each has a form.
  const shelfWalks = onShelf(
    rackMode,
    shelfScope,
    walks.filter((w) => walkVocabulary !== null || !onlyReviews(w, walks) || wiredModuleKeys.has(walkKey(w.id))),
    (w) => walkKey(w.id),
  )
  const startingWalk = walkVocabulary !== null && walkFormOpen
  // An operator who edits always has a place on the shelf to start a walk, as the empty 제어 모듈 card shows where a
  // control goes. It stays after the first walk: a walk that answers a guest needs a second one to review it.
  // With no operator Keeper to borrow, no walk can be made, so the place is not offered.
  const walkSlot = walkVocabulary !== null && walkVocabulary.hostKeepers.length > 0
    && draft !== null && !viewing && !startingWalk
  const shelfGroups = onShelf(rackMode, shelfScope, groups, (g) => moduleAddrKey({ kind: 'group', id: g.id }))
  const shelfKeepers = onShelf(rackMode, shelfScope, directKeepers, (k) => keeperKey(k.name))
  // With no Keeper anywhere the rack reads one (a declaration, a group, a cable, the roster), the 개인 Keeper card
  // is not drawn, and the shelf offers a place to make the first one. A snapshot not read yet names no Keeper, so
  // the place waits for it. Making a Keeper writes the workspace's configuration: an operator who administers it.
  const firstKeeperSlot = props.isAdmin && !viewing
    && (category === 'all' || category === 'groups')
    && snapshot !== null && !loading && directKeepers.length === 0
  const unusedCard = (keys: readonly string[]) => (unusedOnShelf(rackMode, shelfScope, keys) ? 'true' : 'false')
  const domainOnShelf = showDomain && (shelfSources.length > 0 || shelfGoalSources.length > 0)
  // In 편집 the tools card stays when no tool matches the search, to say so.
  const toolsOnShelf = showTools && (!viewing || shelfTools.length > 0)
  const renderKeepers =
    !handoffOnly && (category === 'all' || category === 'groups')
    && shelfKeepers.length > 0
  useEffect(() => {
    if (!focusKeepersCard || !renderKeepers) return
    keepersTitleRef.current?.focus()
    setFocusKeepersCard(false)
  }, [focusKeepersCard, renderKeepers])
  // A card stays open only while its chip is drawn: a member's while the shelves draw its group's card, a Keeper's
  // in no group while the 개인 Keeper card draws it on the shelves. When a refresh, a preview, a hidden module, the
  // category or the view drops the chip, the key is cleared here, so the card does not come back unseen and Esc
  // has no unseen state. The stages read their own layout, so on the stages every group's members and every
  // Keeper a cable names count as drawn (a member's own card there is its member's).
  // The flowchart draws no Keeper card.
  const memberNames = new Set(groups.flatMap((g) => g.members.map((m) => m.name)))
  const cardsDrawn = (() => {
    switch (rackView) {
      case 'stage':
        return { groups, keepers: keepersWiredBy(draft?.cables ?? []).filter((name) => !memberNames.has(name)) }
      case 'shelf':
        return {
          groups: showGroups ? shelfGroups : [],
          keepers: renderKeepers ? shelfKeepers.filter((k) => k.wired).map((k) => k.name) : [],
        }
      case 'diagram':
        return { groups: [], keepers: [] }
    }
  })()
  const drawnKeeperCardKeys = new Set([
    ...cardsDrawn.groups.flatMap((g) => g.members.map((m) => memberCardKey(g.id, m.name))),
    ...cardsDrawn.keepers.map(directCardKey),
  ])
  if (openKeeperKey !== null && !drawnKeeperCardKeys.has(openKeeperKey)) setOpenKeeperKey(null)

  /* ── Structured Korean Gate Builder Helper (Zero Raw Code DSL) ───── */
  const renderGateBuilder = (
    rawGate: string | null,
    onChange: (next: string | null) => void,
    opts: { readonly idPrefix: string; readonly optional: boolean; readonly disabled: boolean; readonly compact: boolean },
  ) => {
    const parsed = parseGateExpr(rawGate)
    const kindOptions = opts.optional ? CABLE_GATE_KIND_OPTIONS : GATE_KIND_OPTIONS
    const defaultGroupId = groups[0]?.id ?? ''
    const defaultGoalId = goalFilterIds[0] ?? ''
    const showNegate = parsed.kind === 'group_has_idle' || parsed.kind === 'approval_clear' || parsed.kind === 'goal_phase'

    const handleKindChange = (nextRaw: string) => {
      if (!isParsedGateKind(nextRaw)) return
      onChange(
        encodeGateExpr(
          {
            kind: nextRaw,
            negated: nextRaw === 'always_open' || nextRaw === 'always_closed' ? false : parsed.negated,
            groupId: parsed.groupId || defaultGroupId,
            goalId: parsed.goalId || defaultGoalId,
            phase: parsed.phase || DEFAULT_GOAL_PHASE,
            raw: parsed.raw,
          },
          opts.optional,
        ),
      )
    }

    return html`
      <div className=${`pb-dsl-builder ${opts.compact ? 'pb-dsl-builder--compact' : 'pb-dsl-builder--stack'}`}>
        <select
          className="pb-dsl-select"
          data-testid=${`${opts.idPrefix}-kind`}
          aria-label="통과 조건 종류"
          disabled=${opts.disabled}
          value=${parsed.kind}
          title=${rawGate ?? '항상 통과'}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) => handleKindChange(e.currentTarget.value)}
        >
          ${kindOptions.map((opt) => html`
            <option key=${opt.kind} value=${opt.kind}>${opt.label}</option>
          `)}
          ${parsed.kind === 'custom' && html`
            <option value="custom">사용자 지정 조건</option>
          `}
        </select>

        ${parsed.kind === 'group_has_idle' && html`
          <select
            className="pb-dsl-select"
            data-testid=${`${opts.idPrefix}-group`}
            aria-label="대상 그룹"
            disabled=${opts.disabled}
            value=${parsed.groupId}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
              onChange(encodeGateExpr({ ...parsed, groupId: e.currentTarget.value }, opts.optional))}
          >
            ${!groups.some((g) => g.id === parsed.groupId) && parsed.groupId && html`
              <option value=${parsed.groupId}>${parsed.groupId}</option>
            `}
            ${groups.map((g) => html`
              <option key=${g.id} value=${g.id}>${g.name || g.id}</option>
            `)}
          </select>
        `}

        ${parsed.kind === 'goal_phase' && html`
          <select
            className="pb-dsl-select"
            data-testid=${`${opts.idPrefix}-goal`}
            aria-label="대상 목표"
            disabled=${opts.disabled}
            value=${parsed.goalId}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
              onChange(encodeGateExpr({ ...parsed, goalId: e.currentTarget.value }, opts.optional))}
          >
            ${!goalFilterIds.includes(parsed.goalId) && parsed.goalId && html`
              <option value=${parsed.goalId}>${goalTitleById.get(parsed.goalId) ?? parsed.goalId}</option>
            `}
            ${goalFilterIds.length === 0 && !parsed.goalId && html`
              <option value="">목표 없음</option>
            `}
            ${goalFilterIds.map((gid) => html`
              <option key=${gid} value=${gid}>${goalTitleById.get(gid) ?? gid}</option>
            `)}
          </select>
          <select
            className="pb-dsl-select"
            data-testid=${`${opts.idPrefix}-phase`}
            aria-label="목표 단계"
            disabled=${opts.disabled}
            value=${parsed.phase}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
              onChange(encodeGateExpr({ ...parsed, phase: e.currentTarget.value }, opts.optional))}
          >
            ${GOAL_PHASE_OPTIONS.map((p) => html`
              <option key=${p.value} value=${p.value}>${p.label}</option>
            `)}
          </select>
        `}

        ${parsed.kind === 'custom' && html`
          <span className="pb-custom-badge" title=${parsed.raw}>복합 조건</span>
        `}

        ${showNegate && html`
          <button
            type="button"
            className="pb-neg-btn"
            data-testid=${`${opts.idPrefix}-neg`}
            disabled=${opts.disabled}
            aria-pressed=${parsed.negated}
            title="조건을 반대로 적용합니다"
            onClick=${() => onChange(encodeGateExpr({ ...parsed, negated: !parsed.negated }, opts.optional))}
          >
            ${parsed.negated ? '조건 반전됨' : '조건 반전'}
          </button>
        `}
      </div>
    `
  }

  // The owner line may be cut short; the event line under it stays whole, so jacks of one long name differ.
  const renderPortLabel = (port: BayPort, module: string) => html`
    <span className="pb-port-label" title=${jackName(port, module)}>
      ${port.owner !== undefined && html`<span className="pb-port-owner">${port.owner}</span>`}
      <span className="pb-port-event">${port.label}</span>
    </span>
  `

  /* ── A2 Distinct Physical `↓ 받음` (IN) vs `↑ 내보냄` (OUT) Sockets ─ */
  const renderPortSocket = (port: BayPort, shelf: JackShelf, module: string) => {
    const name = jackName(port, module)
    const isFlashing = reachedJacks.has(port.jack)
    const isSocketFocused = focusedSocketKeys !== null && focusedSocketKeys.has(port.jack)
    const isSocketDimmed = focusedSocketKeys !== null && !isSocketFocused

    if (port.dir === 'out') {
      const isArmed = armedOutJack === port.jack
      // The server says nothing rings this jack: a cable from it waits for a signal that does not come.
      const canWire = canBeginCable && !inactiveOutput(port.jack, producedByJack)
      const isSilent = silentJacks.has(port.jack)
      const previewOnly = practice !== null && viewing && !isSilent && port.wired
      const silentNote = isSilent ? ` · ${SILENT_JACK_REASON}` : ''
      const pulseHint = isSilent ? '' : ', Shift+클릭 또는 더블클릭으로 통과 미리보기'
      const tip = previewOnly
        ? `내보냄 · ${name} · 통과 미리보기`
        : canWire
        ? `내보냄 · ${name}${silentNote} · 받음 잭으로 끌거나 눌러 연결${pulseHint}`
        : `내보냄 · ${name}${silentNote}${isSilent ? '' : ' · Shift+클릭 또는 더블클릭으로 통과 미리보기'}`
      const isWalkthroughTarget = walkthroughTargetTestId === `pb-jack-${port.jack}`
      const buttonEl = html`
        <button
          type="button"
          className="pb-sock pb-sock--out"
          data-pb-jack=${port.jack}
          data-pb-dir="out"
          data-pb-shelf=${shelf}
          data-testid=${`pb-jack-${port.jack}`}
          data-tone=${port.tone}
          data-wired=${port.wired ? 'true' : 'false'}
          data-armed=${isArmed ? 'true' : 'false'}
          data-silent=${isSilent ? 'true' : 'false'}
          data-flashing=${isFlashing ? 'true' : 'false'}
          data-focused=${isSocketFocused ? 'true' : 'false'}
          data-readonly=${canWire || previewOnly ? 'false' : 'true'}
          data-walkthrough-target=${isWalkthroughTarget ? 'true' : undefined}
          aria-disabled=${canWire || previewOnly ? undefined : 'true'}
          aria-pressed=${previewOnly ? undefined : isArmed}
          aria-label=${previewOnly ? tip : isSilent ? `내보냄 ${name}, ${SILENT_JACK_WORD}` : `내보냄 ${name}`}
          title=${tip}
          onPointerDown=${previewOnly ? undefined : (e: ReactPointerEvent<HTMLButtonElement>) => jackDrag.press(port.jack, e)}
          onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
            e.stopPropagation()
            handleClickOutJack(port.jack, previewOnly || e.shiftKey)
          }}
          onDoubleClick=${previewOnly ? undefined : (e: ReactMouseEvent<HTMLButtonElement>) => {
            e.stopPropagation()
            handlePulseJack(port.jack)
          }}
        >
          <span className="pb-sock-emitter" aria-hidden="true"></span>
        </button>
      `
      const labelEl = renderPortLabel(port, module)
      return html`
        <div
          key=${port.jack}
          className="pb-port pb-port--out"
          data-shelf=${shelf}
          data-wired=${port.wired ? 'true' : 'false'}
          data-dimmed=${isSocketDimmed ? 'true' : 'false'}
        >
          ${shelf === 'top' ? html`${labelEl}${buttonEl}` : html`${buttonEl}${labelEl}`}
        </div>
      `
    }

    const compat = armedOutJack !== null
      ? canConnectJacks(armedOutJack, port.jack, utilities, cables, {
          isAdmin: props.isAdmin,
          peerEnabledPatches,
        })
      : null
    const compatAttr = compat === null ? 'idle' : compat.ok ? 'yes' : 'no'
    const reasonText = compat !== null && !compat.ok ? ` (${rejectReasonCode(compat.reason)})` : ''
    const isWalkthroughTarget = walkthroughTargetTestId === `pb-jack-${port.jack}`
    const buttonEl = html`
      <button
        type="button"
        className="pb-sock pb-sock--in"
        data-pb-jack=${port.jack}
        data-pb-dir="in"
        data-pb-shelf=${shelf}
        data-testid=${`pb-jack-${port.jack}`}
        data-tone=${port.tone}
        data-wired=${port.wired ? 'true' : 'false'}
        data-compat=${compatAttr}
        data-flashing=${isFlashing ? 'true' : 'false'}
        data-focused=${isSocketFocused ? 'true' : 'false'}
        data-walkthrough-target=${isWalkthroughTarget ? 'true' : undefined}
        disabled=${!canBeginCable || armedOutJack === null}
        aria-label=${`받음 ${name}${reasonText}`}
        title=${`받음 · ${name}${reasonText}`}
        onPointerEnter=${() => {
          if (armedOutJack !== null) setHoveredInJack(port.jack)
        }}
        onPointerLeave=${() => {
          if (hoveredInJack === port.jack) setHoveredInJack(null)
        }}
        onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
          e.stopPropagation()
          handleClickInJack(port.jack)
        }}
      >
        <span className="pb-sock-cup" aria-hidden="true"></span>
      </button>
    `
    const labelEl = renderPortLabel(port, module)
    return html`
      <div
        key=${port.jack}
        className="pb-port pb-port--in"
        data-shelf=${shelf}
        data-wired=${port.wired ? 'true' : 'false'}
        data-compat=${compatAttr}
        data-dimmed=${isSocketDimmed || compatAttr === 'no' ? 'true' : 'false'}
      >
        ${shelf === 'top' ? html`${labelEl}${buttonEl}` : html`${buttonEl}${labelEl}`}
      </div>
    `
  }

  const renderJackBay = (
    shelf: JackShelf,
    module: string,
    inPorts: readonly BayPort[],
    outPorts: readonly BayPort[],
  ) => {
    const hasIn = inPorts.length > 0
    const hasOut = outPorts.length > 0
    const showSplit = hasIn && hasOut
    const inCaption = html`<span className="pb-bay-dir pb-bay-dir--in" aria-hidden="true">↓ 받음</span>`
    const outCaption = html`<span className="pb-bay-dir pb-bay-dir--out" aria-hidden="true">↑ 내보냄</span>`

    return html`
      <div className=${`pb-bay pb-bay--${shelf}`} data-split=${showSplit ? 'true' : 'false'}>
        ${hasIn && html`
          <div className="pb-bay-group pb-bay-group--in" aria-label="받음 잭">
            ${shelf === 'top' && inCaption}
            <div className="pb-bay-row">${inPorts.map((p) => renderPortSocket(p, shelf, module))}</div>
            ${shelf === 'bot' && inCaption}
          </div>
        `}
        ${hasOut && html`
          <div className="pb-bay-group pb-bay-group--out" aria-label="내보냄 잭">
            ${shelf === 'top' && outCaption}
            <div className="pb-bay-row">${outPorts.map((p) => renderPortSocket(p, shelf, module))}</div>
            ${shelf === 'bot' && outCaption}
          </div>
        `}
      </div>
    `
  }

  /* ── Strip Renderers ─────────────────────────────────────────────── */

  // The module cards drawn this render say here what they send out and take in, for the card a hover opens.
  const summaryModules = new Map<string, ModuleSummaryInput>()

  const inPort = (moduleKey: string, port: InPortName, label: string, tone: PortTone): BayPort => {
    const jack = inJack(moduleKey, port)
    return { jack, label, tone, wired: wiredJacks.has(jack), dir: 'in' }
  }
  const outPort = (moduleKey: string, port: string, label: string, tone: PortTone): BayPort => {
    const jack = outJack(moduleKey, port)
    return { jack, label, tone, wired: wiredJacks.has(jack), dir: 'out' }
  }

  const renderDomainStrip = () => {
    const stripKey = 'domain'
    const isExpanded = expandedStrips.has(stripKey)
    const goalOptions = shelfGoalSources.filter((source) => source.offered)
    const selected = goalOptions.find((source) => source.address === selectedGoalSource) ?? goalOptions[0]
    const domainKeys = [...shelfSources.map((d) => d.address), ...shelfGoalSources.map((s) => s.address)]
    const allPorts: BayPort[] = []
    for (const dom of shelfSources) {
      const key = dom.address
      for (const port of mergeUnique(dom.ports, wiredOutPortsFor(key, cables))) {
        const shown = outPort(key, port, shortJackLabel(outJack(key, port)), 'orange')
        if (shown.wired || !inactiveOutput(shown.jack, producedByJack)) allPorts.push(shown)
      }
    }
    for (const source of shelfGoalSources) {
      for (const jack of source.jacks) {
        const wired = wiredJacks.has(jack)
        if (!wired && (viewing || source !== selected) && jack !== armedOutJack) continue
        allPorts.push({ jack, label: shortJackLabel(jack), tone: 'orange', wired, dir: 'out' })
      }
    }
    const { visible, hiddenCount } = filterBayPorts(
      allPorts,
      isExpanded,
      armedOutJack,
      isCompatibleTarget,
      true,
      walkthroughTargetJack,
    )
    const wiredCount = allPorts.filter((p) => p.wired).length
    return html`
      <article
        className="pb-strip-card pb-strip-card--top"
        data-testid="pb-mod-domain"
        data-dimmed=${stripDimmed(domainKeys) ? 'true' : 'false'}
        data-unused=${unusedCard(domainKeys)}
      >
        <div className="pb-strip-body" data-pb-zone="top-control">
          <div className="pb-strip-kicker-row">
            <span className="pb-kicker">도메인</span>
            ${(hiddenCount > 0 || isExpanded) && html`
              <button
                type="button"
                className="pb-more-btn"
                data-testid="pb-expand-domain"
                onClick=${() => toggleStripExpanded(stripKey)}
              >
                ${foldLabel(isExpanded, hiddenCount)}
              </button>
            `}
          </div>
          <h2 className="pb-strip-title">${DOMAIN_CARD_TITLE}</h2>
          ${!viewing && goalOptions.length > 1 && html`
            <label>목표 신호원
              <select
                className="pb-select"
                value=${selected?.address}
                onChange=${(ev: SyntheticEvent<HTMLSelectElement>) => {
                  setSelectedGoalSource(ev.currentTarget.value)
                  setExpandedStrips((prev) => new Set(prev).add(stripKey))
                }}
              >
                ${goalOptions.map(({ address, id }) => {
                  const title = id === null ? undefined : goalTitleById.get(id)
                  const name = title && title !== id ? `${title} (${id})` : id ?? '모든 목표'
                  return html`<option key=${address} value=${address}>${name}</option>`
                })}
              </select>
            </label>
          `}
          <p className="pb-strip-sub">
            ${wiredCount > 0 ? `연결 ${wiredCount}개` : '작업 · 검증 · 산출물'}
          </p>
        </div>
        ${renderJackBay('top', DOMAIN_CARD_TITLE, [], visible)}
      </article>
    `
  }

  const renderFusionStrip = ([id, outputs]: [string, Set<string>]) => {
    const address = moduleAddrKey({ kind: 'fusion', id })
    const input = inPort(address, 'deliberate', shortPortLabel('deliberate'), 'blue')
    const out = [...outputs].map((port) => outPort(address, port, shortPortLabel(port), 'blue'))
    return html`
      <article key=${address} className="pb-strip-card pb-strip-card--top" data-testid=${`pb-mod-${address}`}
        data-unused=${unusedCard([address])} data-dimmed=${stripDimmed([address]) ? 'true' : 'false'}>
        <div className="pb-strip-body"><span className="pb-kicker">Fusion</span><h2 className="pb-strip-title">${id}</h2></div>
        ${renderJackBay('top', `Fusion ${id}`, [input], out)}
      </article>`
  }

  // The reason in words, and under it the server's own sentence on what it found: the code is the title.
  const renderRefusedFile = (kind: 'patch' | 'template' | 'group', f: PatchbayRefusedFile) => html`
    <div key=${`${kind}-${f.idOrFile}`} data-testid=${`pb-fault-${kind}-${f.idOrFile}`} title=${f.reason}>
      ${kind === 'template' ? '템플릿 ' : ''}${f.idOrFile} · ${refusedReasonLabel(f.reason)}
      ${f.detail !== null && html`<span className="pb-fault-detail">${f.detail}</span>`}
    </div>
  `

  const renderWalkStrip = (walk: PatchbayWalk) => {
    const address = walkKey(walk.id)
    const input = inPort(address, 'run', portLabelOn('walk', 'run'), 'blue')
    const out = WALK_OUT_PORTS.map((port) => outPort(address, port, portLabelOn('walk', port), 'blue'))
    // A walk that only reviews is run by the walk it reviews and takes no cable, so its strip offers no jack
    // unless a cable already touches one.
    const takesCables = !onlyReviews(walk, walks) || wiredModuleKeys.has(address)
    // A walk another names as its reviewer is in use though no cable touches it.
    const reviews = walks.some((other) => other.id !== walk.id && other.review === walk.id)
    const refusedFor: readonly WalkLaw[] = walkRefusals !== null && walkRefusals.draft === draft
      ? [...new Set(walkRefusals.refusals.flatMap((refusal) =>
        refusal.about.kind === 'walk' && refusal.about.walk === walk.id ? [refusal.law] : []))]
      : []
    return html`
      <article key=${address} className="pb-strip-card pb-strip-card--top" data-testid=${`pb-mod-${address}`}
        data-unused=${reviews ? 'false' : unusedCard([address])} data-dimmed=${stripDimmed([address]) ? 'true' : 'false'}>
        <div className="pb-strip-body">
          <div className="pb-strip-kicker-row">
            <h2 className="pb-strip-title">${walk.id}</h2>
            ${walkVocabulary !== null && html`
              <button
                type="button"
                className="pb-icon-x"
                aria-label=${`walk ${walk.id} 제거`}
                title="walk 제거"
                data-testid=${`pb-walk-remove-${walk.id}`}
                onClick=${() => handleRemoveWalk(walk.id)}
              >
                ×
              </button>
            `}
          </div>
          ${walkVocabulary === null
            ? html`<${WalkCard} walk=${walk} walks=${walks} />`
            : html`
              <${WalkForm}
                walk=${walk}
                walks=${walks}
                vocabulary=${walkVocabulary}
                onChange=${(change: WalkChange) => handleChangeWalk(walk.id, change)}
              />
            `}
          ${refusedFor.length > 0 && html`
            <ul className="pb-walk-refusals" data-testid=${`pb-walk-refusals-${walk.id}`}>
              ${refusedFor.map((law) => html`<li key=${law}>${walkLawText(law)}</li>`)}
            </ul>
          `}
        </div>
        ${takesCables && renderJackBay('top', `walk ${walk.id}`, [input], out)}
      </article>`
  }

  const renderScheduleStrip = (id: string) => {
    const address = moduleAddrKey({ kind: 'schedule', id })
    const outputs = ['tick', 'all'].map((port) => outPort(address, port, shortPortLabel(port), 'blue'))
    return html`
      <article key=${address} className="pb-strip-card pb-strip-card--top" data-testid=${`pb-mod-${address}`}
        data-unused=${unusedCard([address])} data-dimmed=${stripDimmed([address]) ? 'true' : 'false'}>
        <div className="pb-strip-body"><span className="pb-kicker">예약</span><h2 className="pb-strip-title">${id}</h2></div>
        ${renderJackBay('top', `예약 ${id}`, [], outputs)}
      </article>`
  }

  /** Unified bidirectional Plugin / Webhook card (renders ONCE per installation, zero duplicates!). */
  const renderUnifiedAddonStrip = (addon: PatchbayAddonPort, shelf: JackShelf) => {
    const key = addonKey(addon)
    // A saved cable can point at a removed installation or at a previous run.
    // A practice, preview or template address must not open a live installation.
    const installed = practice === null && activePreset === null && !inWalkthrough
      ? snapshot?.availableAddons.find(item => item.runId === addon.runId && item.installationId === addon.installationId)
      : undefined
    const isExpanded = expandedStrips.has(key)
    const webhookDecl = webhookDeclByKey.get(key) ?? null
    const isWebhookAddon = webhookDecl !== null && (isDynamicWebhookPackage(webhookDecl.packageId) || webhookDecl.bindings.length > 0)
    const isPureWebhook = webhookDecl !== null && isDynamicWebhookPackage(webhookDecl.packageId)
    const inboundByPort = new Map<string, WebhookBindingInventory>()
    const outboundByPort = new Map<string, WebhookBindingInventory>()
    if (webhookDecl !== null) {
      for (const b of webhookDecl.bindings) {
        if (b.direction === 'inbound' && !inboundByPort.has(b.port)) inboundByPort.set(b.port, b)
        if (b.direction === 'outbound' && !outboundByPort.has(b.port)) outboundByPort.set(b.port, b)
      }
    }

    const inputActions = addon.actions.filter((name) => addon.inPorts.includes(`act:${name}`))
    const refresh = inPort(key, 'refresh', '새로고침', 'blue')
    const allIn: BayPort[] = [
      ...(!isPureWebhook || refresh.wired ? [refresh] : []),
      ...inputActions.map((act) => {
        const bound = outboundByPort.get(act)
        const label = bound !== undefined
          ? `발신: ${act} · ${protocolShortLabel(bound.protocol)}`
          : isPureWebhook
            ? `발신: ${act}`
            : `실행: ${act}`
        return inPort(key, `act:${act}`, label, 'blue')
      }),
    ]

    const baseOutNames = [
      ...addon.outputs,
      ...addon.actions.map((act) => `action_completed:${act}`),
    ]
    const allOutNames = mergeUnique(
      baseOutNames.length > 0 ? baseOutNames : (isExpanded ? ['all'] : []),
      wiredOutPortsFor(key, cables),
    )
    const allOut = allOutNames.map((port) => {
      const bound = inboundByPort.get(port)
      const signalLabel = signalTransportLabelForPort(port)
      const label = bound !== undefined
        ? `수신: ${port} · ${signalLabel ?? protocolShortLabel(bound.protocol)}`
        : shortPortLabel(port)
      return outPort(key, port, label, 'blue')
    })

    const hasAnyWired = allIn.some((p) => p.wired) || allOut.some((p) => p.wired)
    const showWebhookPorts = isWebhookAddon && (allIn.length + allOut.length <= 8)
    const inFiltered = filterBayPorts(allIn, isExpanded || showWebhookPorts, armedOutJack, isCompatibleTarget, !hasAnyWired && shelf === 'bot')
    const outFiltered = filterBayPorts(allOut, isExpanded || showWebhookPorts, armedOutJack, isCompatibleTarget, !hasAnyWired && shelf === 'top')
    const hiddenCount = inFiltered.hiddenCount + outFiltered.hiddenCount
    const isBidirectional = allIn.length > 0 && allOut.length > 0
    const webhookProtocols = webhookDecl !== null
      ? [...new Set(webhookDecl.bindings.map((b) => protocolShortLabel(b.protocol)))]
      : []
    const webhookUnready = webhookDecl !== null
      ? webhookDecl.bindings.filter((b) => b.credentialStatus !== 'ready').length
      : 0
    const kickerText = isWebhookAddon
      ? (isBidirectional ? 'Webhook · 양방향' : allOut.length > 0 ? 'Webhook · 수신' : 'Webhook · 발신')
      : (isBidirectional ? 'Add-on · 양방향' : 'Add-on')
    // Two runs can install the same Add-on, so its summary and its jacks name it by both.
    const addonName = `${addon.installationId} (${addon.runId})`
    summaryModules.set(key, {
      kicker: isWebhookAddon ? 'Webhook' : 'Add-on',
      title: addonName,
      description: isWebhookAddon && webhookDecl !== null
        ? `Webhook 연결 ${webhookDecl.bindings.length}건 (${webhookProtocols.join(', ') || '미구성'})`
        : null,
      outPorts: allOut,
      inPorts: allIn,
      outJacks: addon.outJacks,
    })

    const bodyEl = html`
      <div className="pb-strip-body" data-pb-zone=${shelf === 'top' ? 'top-control' : 'bot-voice'}>
        <div className="pb-strip-kicker-row">
          <span className="pb-kicker">
            ${isWebhookAddon && html`<${Webhook} size=${12} aria-hidden="true" /> `}
            ${kickerText}
          </span>
          ${(hiddenCount > 0 || isExpanded) && html`
            <button
              type="button"
              className="pb-more-btn"
              data-testid=${`pb-expand-addon-${addon.runId}-${addon.installationId}`}
              onClick=${() => toggleStripExpanded(key)}
            >
              ${foldLabel(isExpanded, hiddenCount)}
            </button>
          `}
        </div>
        <h2 className="pb-strip-title" title=${addonName}>${installed?.title?.trim() || addon.installationId}</h2>
        <p className="pb-strip-sub">${installed?.title && installed.title !== addon.installationId ? addonName : addon.runId}</p>
        ${installed && html`
          <div className="pb-install-links">
            <a href=${`#${entityPath(ROUTE.lanesAddons, installed.installationId)}`}
              aria-label=${`${addonName} 작업 열기`}>작업 열기</a>
            ${props.isAdmin && html`<a href=${`#${addonSettingsPath(installed.installationId)}`}
              aria-label=${`${addonName} 플러그인 설정`}>설정</a>`}
            ${installed.enabled === false && html`<span>꺼짐</span>`}
          </div>
        `}
        ${isWebhookAddon && webhookDecl !== null && html`
          <div className="pb-wh-card-meta">
            ${!webhookDecl.operatorAuthority
              ? html`<span className="pb-wh-badge" data-tone="warn">권한 필요</span>`
              : webhookUnready > 0
                ? html`<span className="pb-wh-badge" data-tone="err">키 점검 ${webhookUnready}</span>`
                : webhookDecl.bindings.length > 0
                  ? html`<span className="pb-wh-badge" data-tone="ok">준비됨 ${webhookDecl.bindings.length}</span>`
                  : html`<span className="pb-wh-badge" data-tone="idle">연결 없음</span>`}
            ${webhookProtocols.slice(0, 3).map((label) => html`
              <span key=${label} className="pb-wh-proto-tag">${label}</span>
            `)}
          </div>
          ${canMutateWebhooks && html`
            <div className="pb-wh-card-actions">
              <button
                type="button"
                className="pb-wh-card-btn"
                data-testid=${`pb-webhook-manage-${addon.installationId}`}
                onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                  e.stopPropagation()
                  openWebhookDrawer(addon.installationId, 'webhooks')
                }}
              >
                Webhook 관리
              </button>
              ${webhookDecl.enabled && webhookDecl.operatorAuthority && webhookDecl.bindings
                .filter((b) => b.direction === 'inbound' && b.credentialStatus === 'ready' && b.canProvision)
                .slice(0, 2)
                .map((readyBinding, _idx, arr) => {
                  const pokeKey = `${webhookDecl.installationId}:${readyBinding.id}`
                  const isPoking = canvasPokeBusyKey === pokeKey
                  const isArmed = canvasPokeArmedKey === pokeKey
                  return html`
                    <button
                      key=${readyBinding.id}
                      type="button"
                      className="pb-wh-card-btn pb-wh-card-btn--poke"
                      data-testid=${`pb-canvas-poke-${webhookDecl.installationId}-${readyBinding.id}`}
                      disabled=${canvasPokeBusyKey !== null}
                      title=${`${readyBinding.id} (out.${readyBinding.port}) 테스트 · 활성 패치에서 실제 작업이 시작될 수 있습니다`}
                      onMouseDown=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                        // Safari clears focus when a button is pressed, which would
                        // disarm it before the click that should send. The press
                        // leaves focus alone, and the click focuses the button.
                        e.preventDefault()
                      }}
                      onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                        e.stopPropagation()
                        e.currentTarget.focus({ preventScroll: true })
                        pressCanvasPoke(webhookDecl, readyBinding, e.detail, e.currentTarget)
                      }}
                      onKeyDown=${preventRepeatedEnter}
                      onBlur=${() => disarmCanvasPoke(pokeKey)}
                    >
                      <${Zap} size=${11} aria-hidden="true" />
                      ${isPoking ? '전송 중...' : isArmed ? POKE_ARMED_LABEL : arr.length === 1 ? '테스트 신호 보내기' : `${readyBinding.id} 테스트`}
                    </button>
                  `
                })}
            </div>
          `}
        `}
        ${inputActions.length > 0 && !props.isAdmin && html`
          <span className="pb-subtle-note">액션 연결은 운영자 전용</span>
        `}
      </div>
    `
    const bayEl = renderJackBay(shelf, addonName, inFiltered.visible, outFiltered.visible)

    return html`
      <article
        key=${`addon-${key}`}
        className=${`pb-strip-card pb-strip-card--${shelf} pb-strip-card--addon ${isWebhookAddon ? 'pb-strip-card--webhook' : ''}`}
        data-testid=${`pb-mod-addon-${addon.runId}-${addon.installationId}`}
        data-dimmed=${stripDimmed([key]) ? 'true' : 'false'}
        data-unused=${unusedCard([key])}
        data-pulsed=${reachedModules.has(key) ? 'true' : 'false'}
        ...${moduleSummary.triggerProps(key, shelf)}
      >
        ${shelf === 'top' ? html`${bodyEl}${bayEl}` : html`${bayEl}${bodyEl}`}
      </article>
    `
  }

  const renderToolsStrip = () => {
    const stripKey = 'tools'
    const isFiltering = shownToolFilter.trim().length > 0
    const isExpanded = expandedStrips.has(stripKey) || isFiltering
    const toolKeys = allTools.map(toolKey)
    const allPorts: BayPort[] = []
    for (const tool of shelfTools) {
      const key = toolKey(tool)
      const owner = humanToolName(tool.toolName)
      for (const port of mergeUnique(defaultPortsForTool(tool), wiredOutPortsFor(key, cables))) {
        const shown = outPort(key, port, shortPortLabel(port), 'ochre')
        if (port === 'called' && !shown.wired && inactiveOutput(shown.jack, producedByJack)) continue
        allPorts.push({ ...shown, owner })
      }
    }
    const { visible, hiddenCount } = filterBayPorts(
      allPorts,
      isExpanded,
      armedOutJack,
      isCompatibleTarget,
      true,
      walkthroughTargetJack,
    )
    const wiredToolCount = toolKeys.filter((key) => wiredModuleKeys.has(key)).length
    return html`
      <article
        className="pb-strip-card pb-strip-card--top pb-strip-card--tools"
        data-testid="pb-mod-tools"
        data-dimmed=${stripDimmed(toolKeys) ? 'true' : 'false'}
        data-unused=${unusedCard(toolKeys)}
      >
        <div className="pb-strip-body" data-pb-zone="top-control">
          <div className="pb-strip-kicker-row">
            <h2 className="pb-tool-title">${TOOLS_CARD_TITLE}</h2>
            ${(hiddenCount > 0 || expandedStrips.has(stripKey)) && html`
              <button
                type="button"
                className="pb-more-btn"
                data-testid="pb-expand-tools"
                data-walkthrough-target=${walkthroughTargetTestId === 'pb-expand-tools' ? 'true' : undefined}
                onClick=${() => toggleStripExpanded(stripKey)}
              >
                ${foldLabel(expandedStrips.has(stripKey), hiddenCount)}
              </button>
            `}
          </div>
          <details className="pb-tool-info" onClick=${(e: ReactMouseEvent<HTMLDetailsElement>) => e.stopPropagation()}>
            <summary>연결 ${wiredToolCount}/${allTools.length}<span className="sr-only"> · 도구 설명</span></summary>
            <p>도구 선택은 Keeper 자율입니다. 연결한 출력에서 실행 결과만 받습니다.</p>
          </details>
          ${!viewing && (expandedStrips.has(stripKey) || isFiltering) && html`
            <input
              type="search"
              className="pb-quiet-input"
              data-testid="pb-tool-filter"
              aria-label="도구 검색"
              placeholder="도구 이름 검색…"
              value=${toolFilter}
              onInput=${(e: SyntheticEvent<HTMLInputElement>) => setToolFilter(e.currentTarget.value)}
            />
          `}
        </div>
        ${visible.length > 0
          ? renderJackBay('top', TOOLS_CARD_TITLE, [], visible)
          : html`<div className="pb-bay pb-bay--top"><span className="pb-empty-note">일치하는 도구 없음</span></div>`}
      </article>
    `
  }

  const renderUtilityStrip = (util: PatchbayUtility) => {
    const key = moduleAddrKey({ kind: 'utility', id: util.id })
    const isExpanded = expandedStrips.has(key)
    const isBlocked = blockedUtils.has(util.id)
    const gateState = util.kind === 'GATE' ? evaluateGateState(util.gate, gateContext) : 'open'
    const branches = util.kind === 'SWITCH' ? parseSwitchBranches(util) : []
    const allIn: BayPort[] = util.kind === 'FUSION_INPUT' ? []
      : [inPort(key, 'trigger', '입력', util.kind === 'GATE' ? 'green' : 'blue')]

    const allOut: BayPort[] = util.kind === 'FUSION_OUTPUT' ? [] : util.kind === 'SWITCH'
      ? branches.map(({ name }) => outPort(key, `branch:${name}`, shortPortLabel(`branch:${name}`), 'blue'))
      : [outPort(key, 'fire', '통과', 'green')]

    const inFiltered = filterBayPorts(allIn, isExpanded, armedOutJack, isCompatibleTarget, true, walkthroughTargetJack)
    const outFiltered = filterBayPorts(allOut, isExpanded, armedOutJack, isCompatibleTarget, true, walkthroughTargetJack)
    const hiddenCount = inFiltered.hiddenCount + outFiltered.hiddenCount
    // The id is the name the patch gives the module; the kicker above it says what kind it is.
    const title = 'fusionMember' in util ? util.fusionMember : 'fusionPreset' in util ? util.fusionPreset : util.id
    const tip = moduleFlowTooltip(key, `${utilityKindLabel(util.kind)} ${title}`)

    return html`
      <article
        key=${util.id}
        className=${`pb-strip-card pb-strip-card--top pb-strip-card--${util.kind.toLowerCase()}`}
        data-testid=${`pb-mod-util-${util.id}`}
        data-unused=${unusedCard([key])}
        data-dimmed=${stripDimmed([key]) ? 'true' : 'false'}
        data-pulsed=${reachedModules.has(key) ? 'true' : 'false'}
        data-blocked=${isBlocked ? 'true' : 'false'}
        title=${tip}
      >
        <div className="pb-strip-body" data-pb-zone="top-control">
          <div className="pb-strip-kicker-row">
            <span className="pb-kicker">${utilityKindLabel(util.kind)}</span>
            <div className="pb-strip-head-actions">
              ${(hiddenCount > 0 || isExpanded) && html`
                <button
                  type="button"
                  className="pb-more-btn"
                  data-testid=${`pb-expand-util-${util.id}`}
                  onClick=${() => toggleStripExpanded(key)}
                >
                  ${foldLabel(isExpanded, hiddenCount)}
                </button>
              `}
              ${!shapeLocked && html`
                <button
                  type="button"
                  className="pb-icon-x"
                  aria-label=${`${title} 제거`}
                  title="모듈 제거"
                  onClick=${() => handleRemoveUtility(util.id)}
                >
                  ×
                </button>
              `}
            </div>
          </div>

          <h2 className="pb-strip-title">${title}</h2>

          ${util.kind === 'GATE' && html`
            <div className="pb-gate-status" data-state=${gateState}>
              <span className="pb-dot" data-state=${gateState === 'open' ? 'idle' : gateState === 'closed' ? 'off' : 'warn'} aria-hidden="true"></span>
              <span>${gateState === 'open' ? '통과 가능' : gateState === 'closed' ? '차단됨' : '동적 확인'}</span>
            </div>
            ${shapeLocked
              ? html`<p className="pb-strip-sub" title=${util.gate ?? ''}>${humanGateLabel(util.gate, groupNameById)}</p>`
              : renderGateBuilder(
                  util.gate,
                  (next) => handleUpdateUtilityGate(util.id, next),
                  { idPrefix: `pb-gate-${util.id}`, optional: false, disabled: false, compact: false },
                )}
          `}

          ${util.kind === 'SWITCH' && html`
            <div className="pb-branch-list">
              ${branches.map((br) => html`
                <span key=${br.name} className="pb-branch-item" title=${`${br.name}=${br.filter}`}>
                  <span className="pb-branch-name">${shortPortLabel(`branch:${br.name}`)}</span>
                  <span className="pb-branch-cond">${humanFilterLabel(br.filter)}</span>
                </span>
              `)}
            </div>
          `}
        </div>

        ${renderJackBay('top', title, inFiltered.visible, outFiltered.visible)}
      </article>
    `
  }

  // A press on a Keeper chip is not a press on empty rack: the chassis would drop an armed out jack and the
  // selection. A popover is still an outside click for it, so close it.
  const toggleKeeperCard = (e: ReactMouseEvent<HTMLButtonElement>, key: string) => {
    e.stopPropagation()
    moduleSummary.dismiss()
    if (openPopover !== null) setOpenPopover(null)
    setOpenKeeperKey((open) => (open === key ? null : key))
  }
  /** The cables of the patch on the rack that wake a module (a member's group, or a Keeper in no group), for a
   *  Keeper's status card. A walk's answer to the Keeper's guest ends at the Keeper's jack and wakes no one. */
  const inboundCables = (moduleKey: string): InboundCables =>
    draft === null
      ? { kind: 'no_patch' }
      : {
          kind: 'patch',
          enabled: draft.enabled,
          lines: cables
            .filter((c) => splitInJack(c.toJack)?.module === moduleKey && cableDelivery(c)?.kind === 'keeper')
            .map((c) => ({
              id: c.id,
              flowText: describeCableFlow(c, groupNameById, utilById),
              wakeText: wakeModeText(c.wake),
              activityText: formatCableRecordKo(c, nowSec),
            })),
        }
  const groupAddressOf = (group: PatchbayGroup) => moduleAddrKey({ kind: 'group', id: group.id })
  // Who the Keepers on the stages are, by the address of their cards.
  const stageRoster: StageRoster = {
    groups: new Map(groups.map((g) => [groupAddressOf(g), g])),
    // A member's own card is its member's; a Keeper in no group is seated by the name its cables call.
    keepers: new Map<string, SeatedKeeper>([
      ...keepersWiredBy(draft?.cables ?? []).map((name) => {
        const address = keeperKey(name)
        return [address, { kind: 'direct', name, address }] as const
      }),
      ...groups.flatMap((g) =>
        g.members.map((m) => [keeperKey(m.name), { kind: 'member', group: g, member: m }] as const),
      ),
    ]),
    keeperNow: props.keeperNow,
    turnsObservation: props.turnsObservation ?? null,
    openKeeperKey,
    keeperCardId,
    onToggleKeeper: (key: string) => {
      if (openPopover !== null) setOpenPopover(null)
      setOpenKeeperKey((open) => (open === key ? null : key))
    },
    inboundFor: inboundCables,
    groupAddressOf,
    memberKeyOf: (group, member) => memberCardKey(group.id, member.name),
    directKeyOf: directCardKey,
  }

  // Who can take a seat on the stages: the Keepers the server has a profile
  // for, and the groups, under the names their cards carry. Undefined while
  // the snapshot does not say which Keepers there are: no card is then called
  // an empty seat.
  const groupLabel = (group: PatchbayGroup): string => {
    const name = groupNameById.get(group.id) ?? group.id
    // Two groups of one name are told apart by their ids.
    return groups.some((other) => other.id !== group.id && groupNameById.get(other.id) === name) ? `${name} (${group.id})` : name
  }
  const seatOccupants: readonly SeatOccupant[] | undefined =
    keepersWithProfile === null
      ? undefined
      : [
          ...[...keepersWithProfile].map((name) => ({
            address: keeperKey(name),
            label: name,
            kind: 'keeper' as const,
          })),
          ...groups.map((g) => ({ address: groupAddressOf(g), label: groupLabel(g), kind: 'group' as const })),
        ]

  const renderGroupStrip = (group: PatchbayGroup) => {
    const key = groupAddressOf(group)
    const isExpanded = expandedStrips.has(key)
    const preferredK = quorumByGroup[group.id] ?? 2
    const quorumKs = extractQuorumPorts(group.id, cables, preferredK)
    const duty = roleByGroupId?.get(group.id) || group.description || ''
    const openMember = group.members.find((m) => memberCardKey(group.id, m.name) === openKeeperKey) ?? null

    const allIn = [
      ...(['dispatch_one', 'route_owner', 'broadcast'] as const).map((port) => inPort(key, port, shortPortLabel(port), 'orange')),
      ...quorumKs.map((k) => inPort(key, `quorum:${k}`, `${k}명 합동`, 'blue')),
    ]

    const offeredOut = group.checks.length > 0 ? [...GROUP_DEFAULT_OUT_PORTS, ...CHECK_OUT_PORTS] : GROUP_DEFAULT_OUT_PORTS
    const allOut = mergeUnique(offeredOut, wiredOutPortsFor(key, cables))
      .map((port) => outPort(key, port, shortPortLabel(port), 'orange'))

    const hasAnyWired = allIn.some((p) => p.wired) || allOut.some((p) => p.wired)
    const inFiltered = filterBayPorts(allIn, isExpanded, armedOutJack, isCompatibleTarget, !hasAnyWired, walkthroughTargetJack)
    const outFiltered = filterBayPorts(allOut, isExpanded, armedOutJack, isCompatibleTarget, !hasAnyWired, walkthroughTargetJack)
    const hiddenCount = inFiltered.hiddenCount + outFiltered.hiddenCount
    const showQuorumStepper = !shapeLocked && (isExpanded || inFiltered.visible.some((p) => parseInJack(p.jack)?.port.kind === 'group_quorum'))
    const titleText = group.name || formatSlugTitle(group.id)

    // The Keepers an admin can put in this group or take out of it. Only a
    // stored group takes members: a preset preview and a walkthrough show
    // groups that are not there yet.
    const takesMembers =
      props.isAdmin
      && !viewing
      && transport.setKeeperGroup !== undefined
      && activePreset === null
      && !inWalkthrough
      && liveGroups.some((g) => g.id === group.id)
    // Keepers that hold every service the group names come first; the others say what they lack. The
    // operator still picks any of them.
    const qualificationOf = (name: string) =>
      memberQualification(group.requiredIdentities, identityRead, name)
    const joins = !takesMembers
      ? []
      : workspaceKeeperNames
          .filter((name) => !group.members.some((m) => m.name === name))
          .map((name) => ({ name, qualification: qualificationOf(name) }))
          .sort((a, b) => qualificationRank(a.qualification) - qualificationRank(b.qualification))
          .map(({ name, qualification }) => {
            const from = liveGroups.find((g) => g.members.some((m) => m.name === name))
            const blocked = canJoinGroup(name) ? null : KEEPER_WITHOUT_PROFILE_NOTE
            const note = qualificationNote(qualification)
            const seated = from !== undefined
              ? `${name} (지금 ${from.name || formatSlugTitle(from.id)})`
              : name
            return {
              key: `join:${name}`,
              keeperName: name,
              groupId: group.id as string | null,
              blocked,
              label: blocked !== null
                ? `${name} · ${blocked}`
                : note !== null
                  ? `${seated} · ${note}`
                  : seated,
            }
          })
    const leaves = !takesMembers
      ? []
      : group.members.map((m) => ({
          key: `leave:${m.name}`,
          keeperName: m.name,
          groupId: null as string | null,
          blocked: null as string | null,
          label: m.name,
        }))
    const memberMoves = takesMembers && joins.length + leaves.length > 0 ? [...joins, ...leaves] : null
    // A group the server read shows its checks once it defines one or a run of it is on record. Stopping a
    // run is the operator's, on a stored group, like moving its members.
    const checkRuns = group.checkRuns
    const showsChecks = checkRuns !== null
      && (group.checks.length > 0 || (checkRuns.kind === 'listing' && checkRuns.runs.length > 0))
    const stopsRuns = props.isAdmin
      && !viewing
      && activePreset === null
      && !inWalkthrough
      && liveGroups.some((g) => g.id === group.id)
      ? transport.cancelCheckRun ?? null
      : null
    summaryModules.set(key, {
      kicker: '그룹',
      title: titleText,
      description: duty === '' ? null : duty,
      outPorts: allOut,
      inPorts: allIn,
      outJacks: group.outJacks,
    })

    return html`
      <article
        key=${group.id}
        className="pb-strip-card pb-strip-card--bot pb-strip-card--group"
        data-testid=${`pb-mod-group-${group.id}`}
        data-dimmed=${stripDimmed([key]) ? 'true' : 'false'}
        data-unused=${unusedCard([key])}
        data-pulsed=${reachedModules.has(key) ? 'true' : 'false'}
        ...${moduleSummary.triggerProps(key, 'bot')}
      >
        ${renderJackBay('bot', titleText, inFiltered.visible, outFiltered.visible)}

        <div className="pb-strip-body" data-pb-zone="bot-voice">
          <div className="pb-strip-kicker-row">
            <span className="pb-kicker">그룹</span>
            <div className="pb-strip-head-actions">
              ${(hiddenCount > 0 || isExpanded) && html`
                <button
                  type="button"
                  className="pb-more-btn"
                  data-testid=${`pb-expand-group-${group.id}`}
                  onClick=${() => toggleStripExpanded(key)}
                >
                  ${foldLabel(isExpanded, hiddenCount)}
                </button>
              `}
              ${memberMoves !== null && html`
                <select
                  className="pb-select pb-member-move"
                  data-testid=${`pb-group-keepers-${group.id}`}
                  aria-label=${`${titleText} 그룹에 Keeper 넣기·빼기`}
                  value=""
                  disabled=${saving}
                  onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
                    const move = memberMoves.find((m) => m.key === e.currentTarget.value)
                    if (move !== undefined && move.blocked === null) void handleMoveKeeper(move.keeperName, move.groupId)
                  }}
                >
                  <option value="">Keeper 넣기·빼기</option>
                  ${joins.length > 0 && html`
                    <optgroup label="이 그룹에 넣기">
                      ${joins.map((m) => html`
                        <option key=${m.key} value=${m.key} disabled=${m.blocked !== null}>${m.label}</option>
                      `)}
                    </optgroup>
                  `}
                  ${leaves.length > 0 && html`
                    <optgroup label="이 그룹에서 빼기">
                      ${leaves.map((m) => html`<option key=${m.key} value=${m.key}>${m.label}</option>`)}
                    </optgroup>
                  `}
                </select>
              `}
              ${props.isAdmin && !viewing && group.members.length === 0 && activePreset === null && !inWalkthrough && html`
                <button
                  type="button"
                  className="pb-icon-x"
                  disabled=${saving}
                  aria-label=${`${titleText} 그룹 삭제`}
                  title="그룹 삭제"
                  onClick=${() => void handleDeleteGroup(group.id)}
                >
                  ×
                </button>
              `}
            </div>
          </div>

          <h2 className="pb-strip-title">${titleText}</h2>
          ${duty && html`
            <p className="pb-strip-sub pb-role-sub" title=${group.instructions || duty}>${duty}</p>
          `}

          <div className="pb-member-list" aria-label=${`${titleText} 구성원`}>
            ${group.members.length === 0
              ? html`<span className="pb-empty-note">배정된 Keeper 없음</span>`
              : group.members.map((member) => {
                  const memberKey = memberCardKey(group.id, member.name)
                  const note = qualificationNote(qualificationOf(member.name))
                  const noteId = `${keeperCardId}-qualification-${memberKey}`
                  const chip = html`
                    <${KeeperChip}
                      keeperCardId=${keeperCardId}
                      key=${member.name}
                      name=${member.name}
                      testId=${`pb-member-${memberKey}`}
                      facts=${keeperCardFacts(member.name, props.keeperNow)}
                      turn=${member.status}
                      observation=${props.turnsObservation ?? null}
                      expanded=${openKeeperKey === memberKey}
                      onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => toggleKeeperCard(e, memberKey)}
                      describedBy=${note === null ? null : noteId}
                    />
                  `
                  // The note stays beside its own chip when the list wraps, so it is never read as the next one's.
                  return note === null
                    ? chip
                    : html`
                      <span key=${member.name} className="pb-member-with-note">
                        ${chip}
                        <span
                          id=${noteId}
                          className="pb-member-qualification"
                          data-testid=${`pb-member-qualification-${memberKey}`}
                        >${note}</span>
                      </span>
                    `
                })}
          </div>

          ${openMember !== null && html`
            <${KeeperNowCard}
              id=${keeperCardId}
              name=${openMember.name}
              facts=${keeperCardFacts(openMember.name, props.keeperNow)}
              turn=${openMember.status}
              inboundTo="group"
              inbound=${inboundCables(key)}
              onClose=${() => setOpenKeeperKey(null)}
            />
          `}

          ${showsChecks && checkRuns !== null && html`
            <${PatchbayGroupChecks}
              groupTitle=${titleText}
              checks=${group.checks}
              runs=${checkRuns}
              nowSec=${nowSec}
              cancel=${stopsRuns}
            />
          `}

          ${(group.goals.length > 0 || showQuorumStepper) && html`
            <div className="pb-strip-foot">
              ${group.goals.map((gid) => html`
                <button
                  key=${gid}
                  type="button"
                  className="pb-goal-option"
                  aria-pressed=${focusedGoalId === gid}
                  title=${goalTitleById.get(gid) ?? gid}
                  onClick=${() => setFocusedGoalId((prev) => (prev === gid ? null : gid))}
                >
                  ${goalTitleById.get(gid) ?? gid}
                </button>
              `)}
              ${showQuorumStepper && html`
                <span className="pb-quorum-ctrl">
                  <span>합동 ${preferredK}명</span>
                  <button
                    type="button"
                    className="pb-step-btn"
                    aria-label=${`${titleText} 합동 인원 줄이기`}
                    disabled=${preferredK <= 1}
                    onClick=${() => setQuorumByGroup((p) => ({ ...p, [group.id]: Math.max(1, (p[group.id] ?? 2) - 1) }))}
                  >−</button>
                  <button
                    type="button"
                    className="pb-step-btn"
                    aria-label=${`${titleText} 합동 인원 늘리기`}
                    onClick=${() => setQuorumByGroup((p) => ({ ...p, [group.id]: (p[group.id] ?? 2) + 1 }))}
                  >+</button>
                </span>
              `}
            </div>
          `}
        </div>
      </article>
    `
  }

  const renderKeepersStrip = () => {
    const stripKey = 'keepers'
    const isExpanded = expandedStrips.has(stripKey)
    const keeperKeys = shelfKeepers.map((k) => keeperKey(k.name))
    // The Keepers this patch calls by name get a chip with what they do now; the rest are only jacks to plug into.
    const wiredShelfKeepers = shelfKeepers.filter((k) => k.wired)
    const openDirectKeeper = wiredShelfKeepers.find((k) => directCardKey(k.name) === openKeeperKey)
    const allIn = shelfKeepers.flatMap((k) => {
      const inbox = inPort(keeperKey(k.name), 'inbox', k.name, 'orange')
      return guestKeeperNames.has(k.name)
        ? [inbox, { ...inPort(keeperKey(k.name), 'guest_reply', shortPortLabel('guest_reply'), 'orange'), owner: k.name }]
        : [inbox]
    })
    const startsChecks = new Set(groups.filter((g) => g.checks.length > 0).flatMap((g) => g.members.map((m) => m.name)))
    const allOut: BayPort[] = []
    for (const k of shelfKeepers) {
      const key = keeperKey(k.name)
      const offeredOut = [
        ...KEEPER_DEFAULT_OUT_PORTS,
        ...(startsChecks.has(k.name) ? CHECK_OUT_PORTS : []),
        ...(guestKeeperNames.has(k.name) ? [GUEST_MESSAGE_PORT] : []),
      ]
      for (const port of mergeUnique(offeredOut, wiredOutPortsFor(key, cables))) {
        allOut.push({ ...outPort(key, port, shortPortLabel(port), 'orange'), owner: k.name })
      }
    }
    // Every Keeper's 받은함 is a place a cable can go, so none is folded away.
    const outFiltered = filterBayPorts(allOut, isExpanded, armedOutJack, isCompatibleTarget, false)
    const hiddenCount = outFiltered.hiddenCount
    return html`
      <article
        className="pb-strip-card pb-strip-card--bot pb-strip-card--keepers"
        data-testid="pb-mod-keepers"
        data-dimmed=${stripDimmed(keeperKeys) ? 'true' : 'false'}
        data-unused=${unusedCard(keeperKeys)}
      >
        ${renderJackBay('bot', KEEPERS_CARD_TITLE, allIn, outFiltered.visible)}
        <div className="pb-strip-body" data-pb-zone="bot-voice">
          <div className="pb-strip-kicker-row">
            <span className="pb-kicker">개인 Keeper</span>
            ${(hiddenCount > 0 || isExpanded) && html`
              <button
                type="button"
                className="pb-more-btn"
                data-testid="pb-expand-keepers"
                onClick=${() => toggleStripExpanded(stripKey)}
              >
                ${foldLabel(isExpanded, hiddenCount)}
              </button>
            `}
          </div>
          <h2 ref=${keepersTitleRef} className="pb-strip-title" tabIndex=${-1}>${KEEPERS_CARD_TITLE}</h2>
          <p className="pb-strip-sub">${viewing ? `이 패치가 부르는 ${directKeepers.filter((k) => k.wired).length}명` : `${directKeepers.length}명 등록`}</p>
          ${wiredShelfKeepers.length > 0 && html`
            <div className="pb-member-list" aria-label="이 패치가 부르는 개인 Keeper">
              ${wiredShelfKeepers.map((k) => html`
                <${KeeperChip}
                  keeperCardId=${keeperCardId}
                  key=${k.name}
                  name=${k.name}
                  testId=${`pb-direct-keeper-${k.name}`}
                  facts=${keeperCardFacts(k.name, props.keeperNow)}
                  turn=${memberTurnByName.get(k.name) ?? null}
                  observation=${props.turnsObservation ?? null}
                  expanded=${openKeeperKey === directCardKey(k.name)}
                  onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => toggleKeeperCard(e, directCardKey(k.name))}
                  describedBy=${null}
                />
              `)}
            </div>
          `}
          ${openDirectKeeper !== undefined && html`
            <${KeeperNowCard}
              id=${keeperCardId}
              name=${openDirectKeeper.name}
              facts=${keeperCardFacts(openDirectKeeper.name, props.keeperNow)}
              turn=${memberTurnByName.get(openDirectKeeper.name) ?? null}
              inboundTo="keeper"
              inbound=${inboundCables(keeperKey(openDirectKeeper.name))}
              onClose=${() => setOpenKeeperKey(null)}
            />
          `}
        </div>
      </article>
    `
  }

  /* ── Metrics & Layout Signature ──────────────────────────────────── */

  const faultsCount =
    (snapshot?.passageReadError ? 1 : 0)
    + (snapshot?.refusedGroups.length ?? 0)
    + (snapshot?.refusedPatches.length ?? 0)
    + (snapshot?.refusedTemplates.length ?? 0)
    + (snapshot?.unresolvedKeepers.length ?? 0)

  const patchIdentity = useMemo(
    () => (draft !== null ? resolvePatchIdentity(draft) : null),
    [draft],
  )
  const fullscreenButton = useRef<HTMLButtonElement>(null)
  const showHead = draft !== null && patchIdentity !== null
  const showAdd = (props.canWrite || inWalkthrough) && !viewing
  const showModules = viewing && rackView === 'shelf' && savedPatchId !== null && moduleItems.length > 0
  // A live snapshot can remove a trigger while its popup owns focus.
  // Release Escape to the rack without stealing focus from another control.
  useLayoutEffect(() => {
    if ((openPopover === 'modules' && !showModules)
      || (openPopover === 'head' && !showHead)
      || (openPopover === 'add' && !showAdd)) {
      setOpenPopover(null)
      if (document.activeElement === document.body) fullscreenButton.current?.focus()
    }
  }, [openPopover, showModules, showHead, showAdd])

  // The address names the saved patch the rack shows, so back, a reload and a copied link return to it.
  // The browser history is outside the rack, so an effect keeps it in step once the patches are read.
  const shownSavedPatchId =
    activePresetId === null && activeWalkthroughId === null && !isNewPatch
    && selectedPatchId !== null && patches.some((p) => p.id === selectedPatchId)
      ? selectedPatchId
      : null
  const patchesRead = snapshot !== null
  const onShownPatchChangeRef = useRef(props.onShownPatchChange)
  onShownPatchChangeRef.current = props.onShownPatchChange
  useEffect(() => {
    if (patchesRead) onShownPatchChangeRef.current?.(shownSavedPatchId)
  }, [patchesRead, shownSavedPatchId])
  // Each cable's state as the overlay draws it. The chips name it, the 상태 sentence and the head tile count it.
  const cableStates = useMemo(
    () => drawnCableStates(cables, { utilities, gateContext, nowSec, producedByJack }, observedIds),
    [cables, utilities, gateContext, nowSec, producedByJack, observedIds],
  )

  // Each other saved patch's state, said in the patch list the way the 상태 row says it for the open one.
  const patchListStatus = useMemo(() => {
    const lines = new Map<string, string>()
    const outJacks = snapshot?.outJacks ?? []
    const liveContext: GateEvalContext = { groups: liveGroups, goalPhases }
    const liveNames = new Map(liveGroups.map((g) => [g.id, g.name || formatSlugTitle(g.id)]))
    for (const p of patches) {
      // Each saved patch answers for its own cables' jacks, as the open one does on the rack.
      const rings = jackRingsFor(outJacks, p.cables)
      const states = drawnCableStates(
        p.cables,
        { utilities: p.utilities, gateContext: liveContext, nowSec, producedByJack: rings },
        NO_PULSE,
      )
      const parts = readPatchStatus({ enabled: p.enabled, cables: p.cables, states, utilities: p.utilities, groupNameById: liveNames, nowSec })
      lines.set(p.id, patchListLine(parts))
    }
    return lines
  }, [patches, snapshot?.outJacks, liveGroups, goalPhases, nowSec])

  const expandedSig = [...expandedStrips].sort().join(',')
  // A changed jack can replace a socket without resizing either module.
  const wiredJackSignature = useMemo(() => JSON.stringify([...wiredJacks]), [wiredJacks])
  const layoutSignature = [
    rackMode,
    wiredJackSignature,
    // In 보기 the shelves hold the modules the cables name; a cable added elsewhere adds a card to measure.
    viewing ? [...shelfScope].sort().join(',') : '',
    activePresetId ?? '',
    draft?.id ?? '',
    draft?.archetype ?? '',
    draft?.cover ?? '',
    category,
    focusedGoalId ?? 'all',
    expandedSig,
    shownToolFilter,
    showAllFlows ? '1' : '0',
    armedOutJack ?? '',
    JSON.stringify(utilities.map((u) => [u.id, u.branches])),
    groups.map((g) => `${g.id}:${g.members.length}:${quorumByGroup[g.id] ?? 2}`).join(','),
    JSON.stringify(allAddons.map((a) => [a.runId, a.installationId, a.outputs, a.actions])),
    selectedCableId ?? '',
  ].join('|')

  // What the patch is doing, in words, from the states the cables are drawn in, a new dispatch included.
  const statusInput = draft === null
    ? null
    : { enabled: draft.enabled, cables, states: cableStates, utilities, groupNameById, nowSec }
  const patchStatus = statusInput === null ? null : readPatchStatus(statusInput)
  // The loop the server named for the document on the rack. An edit made on this screen is a document the server
  // has not answered for, so the shelf says nothing of it until a save does. The stage view asks the server about
  // each edit and shows the loop of what it draws.
  const shelfLoop = rackView === 'shelf' && (!dirty || draft === laidOutDraftRef.current) ? loopOf(draft) : null

  const activeFilterCount = (category !== 'all' ? 1 : 0) + (focusedGoalId !== null ? 1 : 0)
  const visibleFlowChips = showAllFlows ? flowChips : flowChips.slice(0, VISIBLE_FLOW_CHIPS_DEFAULT)
  const hiddenFlowCount = Math.max(0, flowChips.length - visibleFlowChips.length)

  const inspectedCableForMeta = activeFlowChip
    ? cables.find((c) => c.id === activeFlowChip.primaryCableId) ?? null
    : hoveredCable
  const hoveredActivity = inspectedCableForMeta ? formatCableRecordKo(inspectedCableForMeta, nowSec) : null

  /* ── Bar 2 (Swapping Context Bar: Flow Chips OR Active Inspector) ── */
  const handleRename = (event: SyntheticEvent) => {
    event.preventDefault()
    if (renaming === null) return
    if (draft?.id !== renaming.initial.id) {
      setOpError('이름을 바꾸던 패치가 사라졌습니다. 입력을 복사하고 취소해 주세요.')
      return
    }
    const name = renameName.trim()
    if (name === '') {
      setOpError('패치 이름을 적어 주세요')
      return
    }
    const description = renameDescription.trim()
    mutateDraft((prev) => ({ ...prev, name, description }))
    setOpError(null)
    setRenaming(null)
  }

  const renderBar2 = () => {
    if (renaming !== null) {
      return html`
        <form className="pb-bar2 pb-bar2--active" data-testid="patchbay-rename-form" onKeyDown=${preventRepeatedEnter} onSubmit=${handleRename}>
          <span className="pb-bar-label">패치 이름</span>
          <input
            type="text"
            className="pb-quiet-input"
            ref=${formInput}
            data-testid="patchbay-rename-name"
            aria-label="패치 이름"
            value=${renameName}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setRenaming({ ...renaming, name: e.currentTarget.value })}
          />
          <input
            type="text"
            className="pb-quiet-input"
            data-testid="patchbay-rename-description"
            aria-label="패치 설명"
            placeholder="설명 (선택)"
            value=${renameDescription}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setRenaming({ ...renaming, description: e.currentTarget.value })}
          />
          <span className="pb-route-text mono" title="패치 ID 는 저장한 뒤 바꿀 수 없습니다">ID ${renaming.initial.id}</span>
          <button type="submit" className="pb-btn pb-btn--primary">적용</button>
          <button type="button" className="pb-btn" onClick=${() => setRenaming(null)}>취소</button>
        </form>
      `
    }
    if (newPatchForm !== null) {
      return html`
        <form className="pb-bar2 pb-bar2--active" onKeyDown=${preventRepeatedEnter} onSubmit=${handleCreatePatch}>
          <span className="pb-bar-label">새 패치</span>
          <input
            type="text"
            className="pb-quiet-input mono"
            ref=${formInput}
            data-testid="patchbay-new-patch-input"
            aria-label="패치 ID"
            value=${newPatchForm.slug}
            placeholder="build-loop"
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setNewPatchForm({ ...newPatchForm, slug: e.currentTarget.value })}
          />
          <button type="submit" className="pb-btn pb-btn--primary">만들기</button>
          <button type="button" className="pb-btn" onClick=${() => setNewPatchForm(null)}>취소</button>
        </form>
      `
    }

    if (newGroup !== null && props.isAdmin) {
      return html`
        <form className="pb-bar2 pb-bar2--active" data-testid="pb-group-form" onKeyDown=${preventRepeatedEnter} onSubmit=${(e: SyntheticEvent) => void handleCreateGroup(e)}>
          <span className="pb-bar-label">새 그룹</span>
          <input
            type="text"
            className="pb-quiet-input mono"
            ref=${formInput}
            aria-label="그룹 ID"
            placeholder="reviewers"
            value=${newGroup.id}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setGroupForm({ open: true, fields: { ...newGroup, id: e.currentTarget.value } })}
          />
          <input
            type="text"
            className="pb-quiet-input"
            aria-label="그룹 이름"
            placeholder="코드 리뷰 그룹"
            value=${newGroup.name}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setGroupForm({ open: true, fields: { ...newGroup, name: e.currentTarget.value } })}
          />
          <input
            type="text"
            className="pb-quiet-input mono"
            aria-label="연결 목표 ID"
            placeholder="g-1, g-2"
            value=${newGroup.goals}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => setGroupForm({ open: true, fields: { ...newGroup, goals: e.currentTarget.value } })}
          />
          <button type="submit" className="pb-btn pb-btn--primary" disabled=${saving}>그룹 저장</button>
          <button type="button" className="pb-btn" onClick=${() => setGroupForm(null)}>취소</button>
        </form>
      `
    }

    if (armedOutJack !== null) {
      return html`
        <div className="pb-bar2 pb-bar2--armed" data-testid="patchbay-armed-strip">
          <span className="pb-dot" data-state="busy" aria-hidden="true"></span>
          <span className="pb-bar-label">연결 대상 선택</span>
          <span className="pb-route-text">
            ${shortJackLabel(armedOutJack, groupNameById, utilById)}
            <span aria-hidden="true"> → </span>
            ${hoveredInJack !== null
              ? shortJackLabel(hoveredInJack, groupNameById, utilById)
              : '받음(↓) 잭에 놓거나 클릭하세요'}
          </span>
          <div className="pb-bar2-right">
            <button
              type="button"
              className="pb-btn pb-btn--pulse"
              data-testid="pb-armed-pulse"
              onClick=${() => handlePulseJack(armedOutJack)}
            >
              통과 미리보기
            </button>
            <button
              type="button"
              className="pb-btn"
              onClick=${() => {
                setArmedOutJack(null)
                setHoveredInJack(null)
                setPointer(null)
              }}
            >
              취소
            </button>
          </div>
        </div>
      `
    }

    if (selectedCable !== null) {
      const target = parseInJack(selectedCable.toJack)?.target
      const internalSeat = target?.kind === 'utility' && isFusionSeat(utilById.get(target.id))
      // The server refuses a filter or a gate on a guest cable, so the strip offers neither.
      const takesCondition = !internalSeat && !carriesGuest(selectedCable)
      const wakesKeeper = cableDelivery(selectedCable)?.kind === 'keeper'
      const parsedFilter = parseFilterExpr(selectedCable.whenFilter)
      const activityMeta = formatCableRecordKo(selectedCable, nowSec)
      return html`
        <div className="pb-bar2 pb-bar2--active pb-cable-strip" data-testid="patchbay-cable-strip"
          role="region" aria-label="선택한 연결 설정">
          <span className="pb-route-text" title=${`${selectedCable.fromJack} → ${selectedCable.toJack}`}>
            ${describeCableFlow(selectedCable, groupNameById, utilById)}
          </span>
          ${activityMeta && html`
            <span className="pb-activity-meta" data-testid="pb-cable-activity">${activityMeta}</span>
          `}
          ${wakesKeeper && html`<div className="pb-seg-group" role="group" aria-label="전달 시점">
            ${wakeOptionsFor(selectedCable).map((opt) => html`
              <button
                key=${opt.mode}
                type="button"
                className="pb-seg-item"
                data-testid=${`pb-wake-${opt.mode}`}
                data-walkthrough-target=${walkthroughTargetTestId === `pb-wake-${opt.mode}` ? 'true' : undefined}
                disabled=${shapeLocked}
                aria-pressed=${selectedCable.wake === opt.mode}
                onClick=${() => updateSelectedCable({ wake: opt.mode })}
              >
                ${opt.label}
              </button>
            `)}
          </div>`}
          ${takesCondition && html`<label className="pb-field">
            <span>필터 조건</span>
            <select
              className="pb-dsl-select"
              data-testid="pb-cable-when-kind"
              aria-label="필터 조건"
              disabled=${shapeLocked}
              value=${parsedFilter.kind}
              title=${selectedCable.whenFilter}
              onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
                const v = e.currentTarget.value
                if (!isParsedFilterKind(v)) return
                const defaultVal = v === 'tool'
                  ? (allTools[0]?.toolName ?? '')
                  : v === 'goal'
                    ? (goalFilterIds[0] ?? '')
                    : ''
                updateSelectedCable({
                  whenFilter: encodeFilterExpr({ kind: v, value: defaultVal, raw: parsedFilter.raw }),
                })
              }}
            >
              ${FILTER_KIND_OPTIONS.map((opt) => html`
                <option key=${opt.kind} value=${opt.kind}>${opt.label}</option>
              `)}
              ${parsedFilter.kind === 'custom' && html`
                <option value="custom">사용자 지정 필터</option>
              `}
            </select>
            ${parsedFilter.kind === 'tool' && html`
              <select
                className="pb-dsl-select"
                data-testid="pb-cable-when-value"
                aria-label="필터 도구"
                disabled=${shapeLocked}
                value=${parsedFilter.value}
                onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
                  updateSelectedCable({ whenFilter: encodeFilterExpr({ ...parsedFilter, value: e.currentTarget.value }) })}
              >
                ${allTools.map((t) => html`
                  <option key=${t.toolName} value=${t.toolName}>${humanToolName(t.toolName)}</option>
                `)}
              </select>
            `}
            ${parsedFilter.kind === 'goal' && html`
              <select
                className="pb-dsl-select"
                data-testid="pb-cable-when-value"
                aria-label="필터 목표"
                disabled=${shapeLocked}
                value=${parsedFilter.value}
                onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
                  updateSelectedCable({ whenFilter: encodeFilterExpr({ ...parsedFilter, value: e.currentTarget.value }) })}
              >
                ${goalFilterIds.map((gid) => html`
                  <option key=${gid} value=${gid}>${goalTitleById.get(gid) ?? gid}</option>
                `)}
              </select>
            `}
          </label>
          <div className="pb-field">
            <span>통과 조건</span>
            ${renderGateBuilder(
              selectedCable.gate,
              (next) => updateSelectedCable({ gate: next }),
              { idPrefix: 'pb-cable-gate', optional: true, disabled: shapeLocked, compact: true },
            )}
          </div>`}
          ${wakesKeeper && html`<button
            type="button"
            className="pb-btn pb-btn--sm"
            data-testid="pb-cable-excl"
            data-walkthrough-target=${walkthroughTargetTestId === 'pb-cable-excl' ? 'true' : undefined}
            disabled=${shapeLocked}
            aria-pressed=${selectedCable.excludeActor}
            title="작업을 일으킨 Keeper 본인은 대상에서 제외합니다"
            onClick=${() => updateSelectedCable({ excludeActor: !selectedCable.excludeActor })}
          >
            작성자 본인 제외
          </button>`}
          ${savedPatchId !== null && savedSelectedCable !== undefined && transport.cablePassages !== undefined && html`
            <${CablePassageLog}
              key=${JSON.stringify([savedPatchId, savedSelectedCable.id, savedSelectedCable.fromJack, savedSelectedCable.toJack])}
              patchId=${savedPatchId}
              cableId=${savedSelectedCable.id}
              fromJack=${savedSelectedCable.fromJack}
              toJack=${savedSelectedCable.toJack}
              recordOldestAt=${snapshot?.passageOldestAt ?? null}
              unreadableLines=${snapshot?.passageUnreadableLines ?? null}
              read=${transport.cablePassages}
              nowSec=${nowSec}
            />
          `}
          <div className="pb-bar2-right">
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--pulse"
              data-testid="pb-cable-pulse"
              data-walkthrough-target=${walkthroughTargetTestId === 'pb-cable-pulse' ? 'true' : undefined}
              onClick=${() => previewSignal({ kind: 'cable', cableId: selectedCable.id })}
            >
              통과 미리보기
            </button>
            ${!shapeLocked && html`
              <button
                type="button"
                className="pb-btn pb-btn--sm pb-btn--danger"
                data-testid="pb-cable-unplug"
                onClick=${handleUnplugSelected}
              >
                연결 해제
              </button>
            `}
            <button
              type="button"
              className="pb-icon-x"
              aria-label="설정 닫기"
              onClick=${() => {
                setSelectedCableId(null)
                setPinnedFlowId(null)
              }}
            >×</button>
          </div>
        </div>
      `
    }

    return html`
      <div
        className=${`pb-bar2 pb-bar2--flows ${showAllFlows ? 'pb-bar2--expanded' : ''}`}
        data-testid="pb-flow-summary"
        role="region"
        aria-label="이 패치가 하는 일"
      >
        <span className="pb-bar-label">이 패치가 하는 일</span>
        <div className="pb-flows">
          ${flowChips.length === 0
            ? html`<span className="pb-empty-note">아직 연결된 케이블이 없습니다</span>`
            : visibleFlowChips.map((chip) => {
                const isPinned = pinnedFlowId === chip.id
                const isHovered = hoveredFlowId === chip.id
                const primaryCable = cables.find((c) => c.id === chip.primaryCableId)
                const actTip = primaryCable ? formatCableRecordKo(primaryCable, nowSec) : null
                const chipState = chipFlowState(chip.cableIds, cableStates)
                const chipTip = [
                  chip.detail,
                  ...(statusInput === null ? [] : chipBlockedReasons(chip.cableIds, statusInput)),
                  ...(actTip ? [actTip] : []),
                ].join(PATCH_STATUS_SEPARATOR)
                return html`
                  <button
                    key=${chip.id}
                    type="button"
                    className="pb-flow-btn"
                    data-testid=${`pb-flow-chip-${chip.index}`}
                    data-signal=${chip.signal}
                    data-state=${chipState}
                    data-active=${isPinned || isHovered ? 'true' : 'false'}
                    aria-pressed=${isPinned}
                    title=${chipTip}
                    onMouseEnter=${() => setHoveredFlowId(chip.id)}
                    onMouseLeave=${() => setHoveredFlowId((cur) => (cur === chip.id ? null : cur))}
                    onClick=${() => {
                      if (isPinned) {
                        setPinnedFlowId(null)
                        setSelectedCableId(null)
                      } else {
                        setArmedOutJack(null)
                        // The cable strip replaces this chip row under the pointer, so its
                        // mouseleave never comes; a kept hover would hold the highlight after Esc.
                        setHoveredFlowId(null)
                        setPinnedFlowId(chip.id)
                        setSelectedCableId(chip.primaryCableId)
                      }
                    }}
                  >
                    <span className="pb-flow-num">${circledIndex(chip.index)}</span>
                    <span className="pb-flow-text">
                      <span className="pb-flow-end">${chip.from}</span>
                      <span className="pb-flow-arrow">${' → '}</span>
                      <span className="pb-flow-end">${chip.to}</span>
                    </span>
                    <span className="pb-flow-state" data-testid=${`pb-flow-chip-state-${chip.index}`}>${cableFlowStateLabel(chipState)}</span>
                  </button>
                `
              })}
          ${hiddenFlowCount > 0 && !showAllFlows && html`
            <button
              type="button"
              className="pb-flows-toggle"
              data-testid="pb-flows-more"
              onClick=${() => setShowAllFlows(true)}
            >
              +${hiddenFlowCount} 더보기
            </button>
          `}
          ${showAllFlows && flowChips.length > VISIBLE_FLOW_CHIPS_DEFAULT && html`
            <button
              type="button"
              className="pb-flows-toggle"
              data-testid="pb-flows-less"
              onClick=${() => setShowAllFlows(false)}
            >
              접기
            </button>
          `}
        </div>
        <span
          className="pb-activity-meta pb-flow-activity"
          data-testid="pb-flow-activity"
          title=${hoveredActivity ?? undefined}
        >${hoveredActivity}</span>
        <div className="pb-bar2-right">
          ${activePreset !== null && practice === null && html`
            ${props.canWrite && !viewing && html`
              <button
                type="button"
                className="pb-btn pb-btn--sm pb-btn--primary"
                ref=${applyPresetButton}
                data-testid="pb-preset-apply"
                aria-haspopup="dialog"
                disabled=${saving}
                onKeyDown=${preventRepeatedEnter}
                onClick=${openPresetRoleSheet}
              >
                이 프리셋 적용
              </button>
            `}
            <button
              type="button"
              className="pb-btn pb-btn--sm"
              data-testid="pb-preset-exit"
              disabled=${saving}
              onClick=${exitPresetPreview}
            >
              닫기
            </button>
          `}
        </div>
      </div>
    `
  }

  const handleGeneratePatchAiCover = async () => {
    if (
      draft === null
      || patchIdentity === null
      || isReadOnly
      || inWalkthrough
      || !props.isAdmin
      || !snapshot?.aiCoverAvailable
      || aiQuotaExhausted
      || isAiCoverQuotaExhausted()
      || aiGenerating
      || transport.generateLaneCover === undefined
    ) {
      return
    }
    setAiGenerating(true)
    setAiStatusNote(null)
    const targetPatchId = draft.id
    const res = await transport.generateLaneCover({
      title: draft.name.trim() || draft.id,
      archetype: patchIdentity.archetype,
    })
    if (!mountedRef.current) return
    setAiGenerating(false)
    if (latestEditor.current.draft?.id !== targetPatchId) return
    if (!res.ok) {
      const msg = res.error.message.trim() || '일시적 통신 오류로 생성하지 못했습니다. 다시 시도하세요.'
      setAiStatusNote(msg)
      return
    }
    switch (res.value.kind) {
      case 'generated': {
        const nextUrl = res.value.coverUrl
        mutateDraft((prev) => (prev.id === targetPatchId ? { ...prev, cover: nextUrl } : prev))
        setAiStatusNote(null)
        pushShellToast('AI 커버가 생성되었습니다. 저장을 눌러 반영하세요.', 'success')
        return
      }
      case 'unavailable':
        tripAiCoverQuotaCircuitBreaker()
        setAiQuotaExhausted(true)
        setAiStatusNote(AI_COVER_EXHAUSTED_NOTE)
        return
      case 'validation_failure':
        setAiStatusNote(res.value.reason)
        return
    }
  }

  // The picker is narrow; its closed face cuts a long name, so the whole name is its tooltip.
  const pickedPatchName = activePreset !== null
    ? `${activePreset.shortLabel} (미리보기)`
    : draft !== null ? draft.name || draft.id : undefined

  // A new patch starts beside the patch list it adds to, in 보기 too: a saved patch with cables
  // opens in 보기, where the 추가 menu of 편집 is not drawn.
  const newPatchControl = props.canWrite && !inWalkthrough && html`
    <button
      type="button"
      className="pb-btn"
      data-testid="patchbay-new-patch-btn"
      disabled=${saving}
      onClick=${() => {
        setOpenPopover(null)
        if (keepFormBeforeMove()) return
        clearBar2Modes()
        const suggested = nextUniqueSlug('patch', takenPatchIds)
        setNewPatchForm({ suggestion: suggested, slug: suggested })
      }}
    >
      + 새 패치
    </button>
  `

  // The save button sits in 편집, and in 상태 while 보기 holds edits not saved yet.

  const saveControls = draft !== null && html`
    <button
      type="button"
      className=${`pb-btn ${dirty ? 'pb-btn--primary' : ''}`}
      data-testid="patchbay-save-btn"
      disabled=${inWalkthrough || activePreset !== null || isReadOnly || saving || (!dirty && !isNewPatch)}
      title=${inWalkthrough
        ? '연습 모드에서는 서버에 저장되지 않습니다. 완료 후 연습 패치 남기기를 누르세요.'
        : activePreset !== null
          ? '미리보기는 「이 프리셋 적용」으로 저장합니다. 필요한 그룹을 같이 만듭니다.'
          : undefined}
      onClick=${() => void handleSavePatch()}
    >
      ${saving ? '저장 중…' : dirty ? '저장 *' : '저장'}
    </button>
  `

  const practiceReady = snapshot !== null && draft !== null
  const practiceBar = practice === null ? null : html`
    <${PatchbayPracticeBar}
      practice=${practice}
      cableCount=${cables.length}
      ready=${practiceReady}
      lessonCard=${practice === 'it-studio' ? activePreset : null}
    />
  `
  if (practice !== null && !practiceReady) {
    return html`
      <section className="pb-root" aria-label="패치베이 실습">
        ${practiceBar}
        ${loading ? html`<p role="status">실습을 불러오는 중입니다.</p>` : html`
          <p className="pb-alert" role="alert" data-testid="patchbay-error">
            ${loadError ?? `이 서버의 템플릿 메뉴에 ${IT_STUDIO_TEMPLATE_ID}가 없습니다.`}
          </p>
        `}
      </section>
    `
  }

  return html`
    <section
      className="pb-root"
      data-testid="patchbay-rack-root"
      data-fullscreen=${fullscreen ? 'true' : 'false'}
      aria-label="패치베이"
      onClick=${() => {
        if (openPopover !== null) setOpenPopover(null)
      }}
    >
      ${practiceBar ?? html`
      <header className="pb-header" data-testid="patchbay-efficiency-strip">
        <div className="pb-header-state" role="group" aria-label="상태" data-testid="pb-bar-state">
          <div className="pb-header-line">
            ${showHead && html`
              <div className="pb-pop-anchor" onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}>
                <${PopoverMenu}
                  ...${popoverProps('head')}
                  triggerClassName="pb-lane-head"
                  triggerTestId="pb-lane-head-btn"
                  popoverClassName="lh-popover"
                  popoverTestId="pb-lane-head-popover"
                  role="dialog"
                  ariaLabel="패치 종류 · 대표 헤드 설정"
                  triggerTitle=${patchIdentity.archetype !== null ? LANE_ARCHETYPE_META[patchIdentity.archetype].label : '패치 종류 선택'}
                  triggerData=${{ 'data-archetype': patchIdentity.archetype ?? undefined }}
                  triggerLabel=${html`
                    <${LaneHeadTile}
                      archetype=${patchIdentity.archetype}
                      seed=${draft.id}
                      cover=${patchIdentity.cover}
                      size="pb-flagship"
                      live=${patchStatus !== null && patchStatus.enabled && patchStatus.flowingCount > 0}
                      tone=${patchStatus !== null && patchStatus.blockedCount > 0 ? 'warn' : 'idle'}
                    />
                    ${patchIdentity.archetype !== null && html`
                      <span className="pb-lane-head-arch" data-archetype=${patchIdentity.archetype}>
                        ${LANE_ARCHETYPE_META[patchIdentity.archetype].label}
                      </span>
                    `}
                  `}
                >
                  ${({ close }: PopoverMenuControls) => html`
                    <${LaneHeadPopover}
                      testId="pb-lane-head-popover"
                      currentArchetype=${patchIdentity.archetype}
                      currentCover=${patchIdentity.cover}
                      seed=${draft.id}
                      disabled=${isReadOnly}
                      isAdmin=${props.isAdmin}
                      aiCoverAvailable=${Boolean(snapshot?.aiCoverAvailable)}
                      aiQuotaExhausted=${aiQuotaExhausted || isAiCoverQuotaExhausted()}
                      aiGenerating=${aiGenerating}
                      aiStatusNote=${inWalkthrough ? WALKTHROUGH_AI_COVER_NOTE : aiStatusNote}
                      onGenerateAiCover=${transport.generateLaneCover !== undefined && !inWalkthrough
                        ? () => { void handleGeneratePatchAiCover() }
                        : undefined}
                      onSelectArchetype=${(nextArch: LaneArchetype | null) =>
                        mutateDraft((prev) => ({ ...prev, archetype: nextArch }))}
                      onSelectCover=${(nextCover: string | null) =>
                        mutateDraft((prev) => ({ ...prev, cover: nextCover }))}
                      onReset=${() =>
                        mutateDraft((prev) => ({ ...prev, archetype: null, cover: null }))}
                      onClose=${close}
                    />
                  `}
                <//>
              </div>
            `}

            <div className="pb-select-wrap">
              <select
                className="pb-select"
                ref=${patchPicker}
                data-testid="patchbay-patch-select"
                aria-label="패치 선택"
                title=${pickedPatchName}
                value=${activePreset !== null ? `__preset__:${activePreset.id}` : (selectedPatchId ?? '')}
                disabled=${saving || (patches.length === 0 && !isNewPatch && activePreset === null)}
                onChange=${(e: SyntheticEvent<HTMLSelectElement>) => handleSelectPatch(e.currentTarget.value)}
              >
                ${activePreset !== null && html`
                  <option value=${`__preset__:${activePreset.id}`}>${activePreset.shortLabel} (미리보기)</option>
                `}
                ${isNewPatch && activePreset === null && draft !== null && html`
                  <option value=${draft.id}>${draft.name || draft.id} *</option>
                `}
                ${patches.length === 0 && !isNewPatch && activePreset === null && html`
                  <option value="">패치 없음</option>
                `}
                ${patches.map((p) => {
                  // The patch on the rack is listed under the name the reader gave it, saved or not.
                  const onRack = draft !== null && activePreset === null && !isNewPatch && p.id === draft.id
                  const shown = onRack ? draft : p
                  // The 상태 row beside the list already says how the open patch is doing.
                  const status = onRack ? undefined : patchListStatus.get(p.id)
                  return html`
                    <option key=${p.id} value=${p.id}>
                      ${shown.name || shown.id}${patchRequiresOperatorAuthority(p) ? ' (운영자 전용)' : ''}${status === undefined ? '' : `${PATCH_STATUS_SEPARATOR}${status}`}
                    </option>
                  `
                })}
              </select>
            </div>
            ${newPatchControl}

            ${patchStatus !== null && html`
              <p
                className="pb-status-line"
                data-testid="pb-status-line"
                data-blocked=${patchStatus.blockedCount > 0 ? 'true' : 'false'}
                title=${patchStatusSentence(patchStatus)}
              >
                <button
                  type="button"
                  role="switch"
                  aria-checked=${patchStatus.enabled}
                  aria-label="패치 활성화"
                  aria-description="저장하면 적용됩니다."
                  className="pb-btn pb-power-switch"
                  data-testid="patchbay-toggle-enabled"
                  data-active=${patchStatus.enabled ? 'true' : 'false'}
                  disabled=${isReadOnly || saving}
                  title="활성화 상태는 저장하면 적용됩니다."
                  onClick=${() => mutateDraft((p) => ({ ...p, enabled: !p.enabled }))}
                >
                  <span className="pb-power-track" aria-hidden="true"></span>
                  <span data-testid="patchbay-power-state">${patchStatus.power}</span>
                </button>
                <span className="pb-status-detail">
                  <span className="pb-status-rest">${`${PATCH_STATUS_SEPARATOR}${patchStatusTail(patchStatus)}`}</span>
                  <span className="pb-activity-label" role="status" data-testid="pb-activity">
                    ${observedIds.size > 0 && html`<strong data-activity="observed" title="엔진이 케이블로 신호를 보낸 기록입니다. Keeper의 실행 여부는 별도로 확인하세요.">통과 기록 갱신</strong>`}
                    ${activeWave !== null && html`<strong data-activity="preview">배선 미리보기</strong>`}
                  </span>
                </span>
              </p>
            `}
            ${editsOnRack && html`
              <span className="pb-unsaved-tag" data-testid="patchbay-unsaved-tag" role="status">저장 안 한 변경</span>
            `}
            ${viewing && editsOnRack && saveControls}
            ${isLocked && html`
              <span
                className="pb-lock-tag"
                data-testid="patchbay-lock-badge"
                title="운영자만 편집·저장할 수 있는 패치입니다"
              >
                운영자 전용
              </span>
            `}
          </div>
        </div>
        <div className="pb-header-tools">
          <div className="pb-tool-group" role="group" aria-label="설정" data-testid="pb-group-settings">
            ${draft !== null && html`
              <button
                type="button"
                className="pb-btn pb-btn--quiet"
                data-testid="patchbay-rename-btn"
                disabled=${isReadOnly || saving || activePreset !== null || inWalkthrough}
                title="패치 이름과 설명을 바꿉니다"
                onClick=${() => {
                  if (keepFormBeforeMove()) return
                  clearBar2Modes()
                  const { id, name, description } = draft
                  setRenaming({ initial: { id, name, description } })
                }}
              >
                이름
              </button>
            `}
            <div className="pb-pop-anchor" onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}>
              <${PopoverMenu}
                ...${popoverProps('preset')}
                triggerClassName="pb-btn"
                triggerDisabled=${saving}
                triggerTestId="pb-preset-menu-btn"
                popoverClassName="pb-popover pb-popover--presets"
                popoverTestId="pb-preset-deck"
                triggerLabel="프리셋"
                ariaLabel="프리셋"
                triggerPressed=${activePreset !== null}
              >
                ${({ close }: PopoverMenuControls) => html`
                  ${snapshot === null && html`<p role="status">${loadError ?? '서버 템플릿을 불러오는 중입니다.'}</p>`}
                  ${snapshot !== null && serverTemplates.length === 0 && html`<p data-testid="pb-presets-empty">이 서버가 제공하는 템플릿이 없습니다.</p>`}
                  ${snapshot?.refusedTemplates.map((file) => html`<p key=${file.idOrFile} role="alert">${file.idOrFile}: ${file.detail}</p>`)}
                  ${otherTemplates.length > 0 && html`
                    <div className="pb-preset-cat" data-testid="pb-template-list">
                      <div className="pb-preset-cat-head">서버 템플릿 · 꺼진 초안</div>
                      ${otherTemplates.map((template) => html`
                        <button
                          key=${template.templateId}
                          type="button"
                          role="menuitem"
                          tabIndex=${-1}
                          className="pb-pop-item pb-pop-item--preset"
                          data-testid=${`pb-template-${template.templateId}`}
                          disabled=${!props.canWrite || saving}
                          title=${props.canWrite ? undefined : '템플릿을 열려면 쓰기 권한이 필요합니다'}
                          onClick=${() => { close(); handleOpenTemplate(template) }}
                        >
                          ${templateTile({ ...template.patch, id: templateDraftId(template, takenPatchIds) }, 'thumb')}
                          <span className="pb-pop-preset-copy">
                            <span className="pb-pop-title-row">
                              <span className="pb-pop-title">${template.patch.name || template.templateId}</span>
                              <span className="pb-pop-badge pb-pop-badge--count">${template.patch.cables.length}선</span>
                              ${archetypeBadge(template.patch)}
                            </span>
                            <span className="pb-pop-desc" title=${template.patch.description}>${template.patch.description.split(/(?<=[.!?。])\s+/, 1)[0]}</span>
                          </span>
                        </button>
                      `)}
                    </div>
                  `}
                  ${PATCHBAY_PRESET_CATEGORIES.map((cat) => {
                    const items = presets.filter((preset) => preset.category === cat.id)
                    if (items.length === 0) return null
                    return html`
                      <div key=${cat.id} className="pb-preset-cat" data-testid=${`pb-preset-cat-${cat.id}`}>
                        <div className="pb-preset-cat-head">${cat.label}</div>
                        ${items.map((preset) => {
                          return html`
                            <button
                              key=${preset.id}
                              type="button"
                              role="menuitem"
                              tabIndex=${-1}
                              className="pb-pop-item pb-pop-item--preset"
                              data-testid=${`pb-preset-${preset.id}`}
                              data-selected=${activePresetId === preset.id ? 'true' : 'false'}
                              onClick=${() => { close(); handleTogglePreset(preset) }}
                            >
                              ${templateTile(preset.patch, 'thumb')}
                              <span className="pb-pop-preset-copy">
                                <span className="pb-pop-title-row">
                                  <span className="pb-pop-title">${preset.shortLabel}</span>
                                  <span className="pb-pop-badge pb-pop-badge--count">${preset.patch.cables.length}선</span>
                                  ${archetypeBadge(preset.patch)}
                                </span>
                                <span className="pb-pop-desc">${preset.summary}</span>
                              </span>
                            </button>
                          `
                        })}
                      </div>
                    `
                  })}
                `}
              <//>
            </div>

            ${draft !== null && html`
              <button
                type="button"
                className="pb-btn pb-btn--quiet"
                data-testid="patchbay-toml-btn"
                aria-pressed=${showToml}
                onClick=${() => setShowToml((v) => !v)}
              >
                TOML
              </button>
            `}
            <div className="pb-pop-anchor" onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}>
              <${PopoverMenu}
                ...${popoverProps('walkthrough')}
                triggerClassName="pb-btn"
                triggerDisabled=${saving}
                triggerTestId="pb-walkthrough-menu-btn"
                popoverClassName="pb-popover pb-popover--walkthrough"
                popoverTestId="pb-walkthrough-deck"
                triggerLabel="따라해보기"
                ariaLabel="따라해보기"
                triggerPressed=${inWalkthrough}
              >
                ${({ close }: PopoverMenuControls) => html`
                  <div className="pb-preset-cat-head">연습 중에는 저장되지 않습니다.</div>
                  ${PATCHBAY_WALKTHROUGH_TRACKS.map((track) => html`
                    <button
                      key=${track.id}
                      type="button"
                      role="menuitem"
                      tabIndex=${-1}
                      className="pb-pop-item pb-pop-item--preset"
                      data-testid=${`pb-walkthrough-${track.id}`}
                      data-selected=${activeWalkthroughId === track.id ? 'true' : 'false'}
                      onClick=${() => { close(); handleStartWalkthrough(track) }}
                    >
                      <${LaneHeadTile}
                        archetype=${track.archetype}
                        seed=${track.id}
                        cover=${track.cover}
                        size="thumb"
                      />
                      <span className="pb-pop-preset-copy">
                        <span className="pb-pop-title-row">
                          <span className="pb-pop-title">${track.title}</span>
                          <span className="pb-pop-badge pb-pop-badge--count">${track.durationLabel}</span>
                        </span>
                        <span className="pb-pop-desc">${track.summary}</span>
                      </span>
                    </button>
                  `)}
                `}
              <//>
            </div>

          </div>
          <div className="pb-tool-group" role="group" aria-label="편집" data-testid="pb-group-edit">
            ${draft !== null && html`
              <button
                type="button"
                className="pb-btn"
                data-testid="pb-mode-toggle"
                data-mode=${rackMode}
                disabled=${inWalkthrough}
                title=${inWalkthrough
                  ? '따라해보기는 편집에서 진행합니다'
                  : viewing
                    ? '모든 모듈을 펼치고 연결을 바꿉니다'
                    : '이 패치가 쓰는 모듈만 봅니다'}
                onClick=${() => switchRackMode(viewing ? 'edit' : 'view')}
              >
                ${viewing ? '편집 시작' : '보기로 돌아가기'}
              </button>
            `}
            ${showAdd && html`
              <div className="pb-pop-anchor" onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}>
                <${PopoverMenu}
                  ...${popoverProps('add')}
                  triggerClassName="pb-btn"
                  triggerTestId="pb-add-menu-btn"
                  popoverClassName="pb-popover"
                  popoverTestId="pb-add-menu"
                  triggerLabel="추가"
                  ariaLabel="추가"
                  triggerData=${{ 'data-walkthrough-target': walkthroughTargetTestId === 'pb-add-menu-btn' ? 'true' : undefined }}
                >
                  ${({ close }: PopoverMenuControls) => html`
                    <button
                      type="button"
                      role="menuitem"
                      tabIndex=${-1}
                      className="pb-pop-item"
                      data-testid="pb-add-gate"
                      disabled=${isReadOnly}
                      onClick=${() => { close(); handleAddUtility('GATE') }}
                    >
                      <span className="pb-pop-title">통과 조건</span>
                      <span className="pb-pop-desc">그룹 대기·승인·목표 단계 확인</span>
                    </button>
                    <button
                      type="button"
                      role="menuitem"
                      tabIndex=${-1}
                      className="pb-pop-item"
                      data-testid="pb-add-switch"
                      disabled=${isReadOnly}
                      onClick=${() => { close(); handleAddUtility('SWITCH') }}
                    >
                      <span className="pb-pop-title">판정 분기</span>
                      <span className="pb-pop-desc">승인·반려에 따라 경로 분리</span>
                    </button>
                    ${walkVocabulary !== null && draft !== null && html`
                      <button
                        type="button"
                        role="menuitem"
                        tabIndex=${-1}
                        className="pb-pop-item"
                        data-testid="pb-add-walk"
                        onClick=${() => {
                          close()
                          // A walk is written on the shelf, so the form opens there from the other two views as well.
                          setRackView('shelf')
                          setWalkFormFor(draft.id)
                        }}
                      >
                        <span className="pb-pop-title">walk</span>
                        <span className="pb-pop-desc">운영 Keeper를 빌려 정해 둔 도구와 지시문으로 답하기</span>
                      </button>
                    `}
                    ${props.isAdmin && !inWalkthrough && html`
                      <div className="pb-pop-sep" role="separator"></div>
                      <button
                        type="button"
                        role="menuitem"
                        tabIndex=${-1}
                        className="pb-pop-item"
                        data-testid="pb-add-group"
                        onClick=${() => {
                          close()
                          if (keepFormBeforeMove()) return
                          clearBar2Modes()
                          setGroupForm((form) => ({
                            open: true,
                            fields: form?.fields ?? { id: '', name: '', goals: '' },
                          }))
                        }}
                      >
                        <span className="pb-pop-title">${groupForm?.open === false ? '그룹 초안 계속' : '새 그룹'}</span>
                      </button>
                    `}
                  `}
                <//>
              </div>
            `}

            ${!viewing && editsOnRack && !isNewPatch && !isReadOnly && html`
              <button
                type="button"
                className="pb-btn pb-btn--quiet"
                data-testid="patchbay-revert-btn"
                disabled=${saving}
                title="저장된 패치로 되돌립니다"
                onClick=${() => setPendingMove({ kind: 'revert' })}
              >
                변경 버리기
              </button>
            `}
            ${!viewing && saveControls}
            ${!viewing && !isReadOnly && activePreset === null && !inWalkthrough && html`
              <button
                type="button"
                className=${`pb-btn ${confirmDelete ? 'pb-btn--danger-solid' : 'pb-btn--danger pb-btn--quiet'}`}
                data-testid="patchbay-delete-btn"
                data-confirm=${confirmDelete ? 'true' : 'false'}
                disabled=${saving}
                onClick=${() => void handleDeletePatchClick()}
              >
                ${confirmDelete ? '삭제 확인' : '삭제'}
              </button>
              ${confirmDelete && html`
                <button
                  type="button"
                  className="pb-btn pb-btn--quiet"
                  data-testid="patchbay-delete-cancel"
                  onClick=${() => setConfirmDelete(false)}
                >
                  취소
                </button>
              `}
            `}
          </div>
          <div className="pb-tool-group pb-tool-group--view" role="group" aria-label="보기" data-testid="pb-group-view">
            <div className="pb-pop-anchor" onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}>
              <${PopoverMenu}
                ...${popoverProps('filter')}
                triggerClassName="pb-btn pb-btn--quiet"
                triggerTestId="pb-filter-menu-btn"
                popoverClassName="pb-popover pb-popover--wide"
                triggerLabel=${activeFilterCount > 0 ? `분류 (${activeFilterCount})` : '분류'}
                ariaLabel=${activeFilterCount > 0 ? `분류 (${activeFilterCount})` : '분류'}
                role="dialog"
                align="right"
                triggerPressed=${activeFilterCount > 0}
              >
                ${() => html`
                  <div className="pb-pop-section">
                    <span className="pb-bar-label">모듈 분류</span>
                    <div className="pb-pop-chips">
                      ${CATEGORY_TABS.map((tab) => html`
                        <button
                          key=${tab.id}
                          type="button"
                          className="pb-seg-item"
                          data-testid=${`pb-cat-${tab.id}`}
                          aria-pressed=${category === tab.id}
                          onClick=${() => setCategory(tab.id)}
                        >
                          ${tab.label}
                        </button>
                      `)}
                    </div>
                  </div>
                  ${goalFilterIds.length > 0 && html`
                    <div className="pb-pop-section">
                      <span className="pb-bar-label">목표별 집중</span>
                      <div className="pb-pop-chips">
                        <button
                          type="button"
                          className="pb-seg-item"
                          aria-pressed=${focusedGoalId === null}
                          onClick=${() => setFocusedGoalId(null)}
                        >
                          모든 목표
                        </button>
                        ${goalFilterIds.map((gid) => html`
                          <button
                            key=${gid}
                            type="button"
                            className="pb-seg-item"
                            data-testid=${`pb-goal-chip-${gid}`}
                            aria-pressed=${focusedGoalId === gid}
                            title=${goalTitleById.get(gid) ?? gid}
                            onClick=${() => setFocusedGoalId((prev) => (prev === gid ? null : gid))}
                          >
                            ${goalTitleById.get(gid) ?? gid}
                          </button>
                        `)}
                      </div>
                    </div>
                  `}
                `}
              <//>
            </div>

            ${showModules && html`
              <div className="pb-pop-anchor" onClick=${(e: ReactMouseEvent<HTMLDivElement>) => e.stopPropagation()}>
                <${PopoverMenu}
                  ...${popoverProps('modules')}
                  triggerClassName="pb-btn pb-btn--quiet"
                  triggerTestId="pb-modules-menu-btn"
                  popoverClassName="pb-popover pb-popover--wide pb-popover--modules"
                  popoverTestId="pb-modules-menu"
                  triggerLabel=${hiddenOnShelf > 0 ? `모듈 (숨김 ${hiddenOnShelf})` : '모듈'}
                  ariaLabel=${hiddenOnShelf > 0 ? `모듈 (숨김 ${hiddenOnShelf})` : '모듈'}
                  triggerTitle="이 패치에서 표시할 모듈을 선택합니다. 이 브라우저에만 저장됩니다."
                  align="right"
                  triggerPressed=${hiddenOnShelf > 0}
                >
                  ${({ close }: PopoverMenuControls) => html`
                    <span className="pb-bar-label">표시할 모듈</span>
                    ${moduleItems.map((item) => {
                      const shown = !hiddenModules.has(item.key)
                      return html`
                        <button
                          key=${item.key}
                          type="button"
                          role="menuitemcheckbox"
                          tabIndex=${-1}
                          className="pb-pop-item pb-pop-item--check"
                          data-testid=${`pb-module-toggle-${item.key}`}
                          aria-checked=${shown}
                          title=${item.label}
                          onClick=${() => {
                            hiddenModulesByPatch.value = withModuleHidden(
                              hiddenModulesByPatch.peek(),
                              savedPatchId,
                              wiredModuleKeys,
                              item.key,
                              shown,
                            )
                            if (shown) forgetFocusInto(item.key)
                          }}
                        >
                          <span className="pb-pop-check-mark" aria-hidden="true">${shown ? '✓' : ''}</span>
                          <span className="pb-pop-title">${item.label}</span>
                        </button>
                      `
                    })}
                    ${hiddenOnShelf > 0 && html`
                      <div className="pb-pop-sep" role="separator"></div>
                      <button
                        type="button"
                        role="menuitem"
                        tabIndex=${-1}
                        className="pb-pop-item"
                        data-testid="pb-modules-show-all"
                        onClick=${() => {
                          close()
                          hiddenModulesByPatch.value = withoutPatch(hiddenModulesByPatch.peek(), savedPatchId)
                        }}
                      >
                        <span className="pb-pop-title">모두 보이기</span>
                      </button>
                    `}
                  `}
                <//>
              </div>
            `}
            ${draft !== null && html`
              <div className="pb-seg-group" role="group" aria-label="랙 보기" data-testid="pb-view-toggle">
                <button
                  type="button"
                  className="pb-seg-item"
                  data-testid="pb-view-shelf"
                  aria-pressed=${rackView === 'shelf'}
                  title="모듈 선반에서 잭을 잇습니다"
                  onClick=${() => setRackView('shelf')}
                >
                  선반
                </button>
                <button
                  type="button"
                  className="pb-seg-item"
                  data-testid="pb-view-stage"
                  aria-pressed=${rackView === 'stage'}
                  title="신호가 지나는 순서대로 모듈을 한 장씩 봅니다"
                  onClick=${() => {
                    // A cable held over the shelf has no socket to land on here.
                    setArmedOutJack(null)
                    setHoveredInJack(null)
                    setPointer(null)
                    setRackView('stage')
                  }}
                >
                  신호 단
                </button>
                <button
                  type="button"
                  className="pb-seg-item"
                  data-testid="pb-view-diagram"
                  aria-pressed=${rackView === 'diagram'}
                  title="같은 단을 상자와 화살표로 그린 흐름도로 봅니다"
                  onClick=${() => {
                    // The picture marks no cable, so a cable picked elsewhere is put down.
                    setArmedOutJack(null)
                    setHoveredInJack(null)
                    setPointer(null)
                    setSelectedCableId(null)
                    setRackView('diagram')
                  }}
                >
                  그림
                </button>
              </div>
            `}
            ${canMutateWebhooks && html`
              <button
                type="button"
                className="pb-btn pb-btn--sm pb-btn--quiet pb-webhooks-btn"
                data-testid="pb-webhooks-btn"
                aria-expanded=${webhookDrawerOpen}
                title="Patchbay 안에서 모든 Webhook 수신·발신 연결과 서명 키를 관리합니다"
                onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                  e.stopPropagation()
                  if (webhookDrawerOpen) setWebhookDrawerOpen(false)
                  else openWebhookDrawer(undefined, 'wizard')
                }}
              >
                <${Webhook} size=${14} aria-hidden="true" />
                <span>트리거 · Webhook</span>
                ${webhookSummaryStats.bindingsCount > 0 && html`
                  <span
                    className="pb-wh-btn-count"
                    data-tone=${webhookSummaryStats.unreadyCount > 0 ? 'err' : 'ok'}
                  >${webhookSummaryStats.bindingsCount}</span>
                `}
              </button>
            `}
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--quiet pb-fullscreen-btn"
              ref=${fullscreenButton}
              data-testid="pb-fullscreen-toggle"
              aria-pressed=${fullscreen}
              title=${fullscreen ? '랙 전체화면을 닫습니다 (Esc)' : '랙만 화면 가득 보입니다 (Esc 로 닫습니다)'}
              onClick=${(e: ReactMouseEvent<HTMLButtonElement>) => {
                e.stopPropagation()
                setFullscreen((on) => !on)
              }}
            >
              ${fullscreen ? '전체화면 닫기' : '전체화면'}
            </button>
          </div>
        </div>
      </header>
      `}

      ${renderBar2()}

      ${canMutateWebhooks && html`
        <${PatchbayWebhooksDrawer}
          open=${webhookDrawerOpen}
          initialTab=${webhookDrawerTab}
          initialChoiceId=${webhookDrawerChoice}
          tabRequestSeq=${webhookDrawerReqSeq}
          declarations=${webhookDecls}
          inventoryRead=${webhookInventory}
          loading=${webhookLoading}
          error=${webhookError}
          selectedInstallationId=${webhookDrawerTarget}
          preferredKeeper=${webhookDrawerKeeper}
          keepers=${workspaceKeeperNames}
          groups=${wizardGroups}
          wirePatch=${wizardPatch}
          onSelectInstallation=${(id: string) => setWebhookDrawerTarget(id)}
          onWireCable=${handleWizardWireCable}
          onSaveDraftPatch=${(target: WizardPatchActionTarget) => handleWizardFinalizePatch('save_draft', target)}
          onActivatePatch=${(target: WizardPatchActionTarget) => handleWizardFinalizePatch('activate', target)}
          onClose=${() => setWebhookDrawerOpen(false)}
          onRefreshAll=${() => {
            void refreshWebhookInventory()
            rereads.restart(0)
            return webhookReadSeq.current
          }}
        />
      `}

      ${pendingMove !== null && editsOnRack && draft !== null && html`
        <div className="pb-bar2 pb-bar2--active" role="group" aria-label="저장하지 않은 변경" data-testid="patchbay-unsaved-ask">
          <span className="pb-bar-label">저장하지 않은 변경</span>
          <span className="pb-route-text pb-route-text--whole">
            ${pendingMoveQuestion(pendingMove, draft.name || draft.id)}
          </span>
          <div className="pb-bar2-right">
          ${pendingMove.kind !== 'revert' && !isReadOnly && html`
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              data-testid="patchbay-unsaved-save"
              disabled=${saving}
              onClick=${() => void handleSaveThenMove(pendingMove)}
            >
              ${saving ? '저장 중…' : '저장하고 계속'}
            </button>
          `}
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--danger"
            data-testid="patchbay-unsaved-discard"
            disabled=${saving}
            onClick=${() => performMove(pendingMove, [])}
          >
            ${pendingMove.kind === 'revert' ? '버리기' : '버리고 계속'}
          </button>
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            data-testid="patchbay-unsaved-cancel"
            onClick=${() => setPendingMove(null)}
          >
            ${saving ? '이동 취소' : '취소'}
          </button>
          </div>
        </div>
      `}

      ${(loadError !== null || noticeText !== null) && !presetSheetOpen && html`
        <div className="pb-alert" role="alert" data-testid="patchbay-error">
          <span>${noticeText ?? loadError}</span>
          ${noticeText !== null && html`
            <button type="button" className="pb-icon-x" aria-label="닫기" onClick=${() => setOpError(null)}>×</button>
          `}
        </div>
      `}

      ${shelfLoop !== null && draft !== null && html`
        <${LoopNotice} patch=${draft} steps=${shelfLoop} groupNameById=${groupNameById} />
      `}

      ${showToml && draft !== null && html`
        <pre className="pb-toml-drawer mono" data-testid="patchbay-toml-preview">${renderPatchToml(draft)}</pre>
      `}

      ${showPresetSheet && html`
        <dialog
          ref=${presetDialog}
          className="pb-sheet-backdrop"
          role="dialog"
          aria-modal="true"
          aria-label="프리셋 적용 및 Keeper 배정"
          onCancel=${(e: SyntheticEvent) => {
            e.preventDefault()
            closePresetSheet()
          }}
          onClick=${(e: ReactMouseEvent<HTMLDialogElement>) => {
            if (e.target === e.currentTarget) closePresetSheet()
          }}
        >
          <div
            ref=${presetPanel}
            className="pb-role-sheet"
            data-testid="pb-preset-sheet"
            tabIndex=${-1}
          >
            <header className="pb-sheet-head">
              <div className="pb-sheet-head-lead">
                ${templateTile(activePreset.patch, 'flagship')}
                <div>
                  <div className="pb-sheet-title-row">
                    <h2 className="pb-sheet-title">${activePreset.shortLabel} 적용</h2>
                    ${groupReadBlocked || (roster && roster.groups.length)
                      ? html`
                          <span className="pb-pop-badge">
                            ${groupReadBlocked
                              ? '그룹 확인 필요'
                              : roster && roster.creating.length ? `그룹 ${roster.creating.length}개 생성` : '기존 그룹 사용'}
                          </span>
                        `
                      : archetypeBadge(activePreset.patch)}
                  </div>
                  ${!props.isAdmin && html`<p className="pb-sheet-sub">${activePreset.outputBinding !== null
                    ? '설치의 출력을 연결하려면 관리자 권한이 필요합니다.'
                    : '운영자만 그룹과 배정을 바꿀 수 있어 패치만 저장합니다.'}</p>`}
                </div>
              </div>
              <button
                type="button"
                className="pb-icon-x"
                disabled=${saving}
                aria-label="닫기"
                onClick=${closePresetSheet}
              >×</button>
            </header>

            <${FoldedDiagram}
              name=${activePreset.shortLabel}
              className="pb-sheet-diagram"
              testId="pb-preset-diagram"
              draw=${() => presetPatch === null ? html`
                <p className="pb-diagram-note" role="status">${outputs?.stale
                  ? '설치 상태를 다시 읽으면 그림이 보입니다.'
                  : '설치와 출력 연결을 고르면 그림이 보입니다.'}</p>
              ` : html`
                <${RackDiagram}
                  key=${bindingPreview ? renderPatchToml(presetPatch) : presetPatch.id}
                  patch=${presetPatch}
                  edited=${bindingPreview || isDisabledCopy || (presetPatch === draft && dirty && draft !== laidOutDraftRef.current)}
                  viewDraft=${transport.viewDraft}
                  groupNameById=${new Map([
                    ...activePreset.groups.map((g): [string, string] => [g.id, g.name]),
                    ...groupNameById,
                  ])}
                />
              `}
            />

            ${protectsDraftId && html`
              <p className="pb-sheet-conflict">
                편집 중인 패치를 유지하고 꺼진 사본(${suggestedPresetId})을 저장합니다.
              </p>
            `}
            ${presetHasConflict && !protectsDraftId && html`
              <div
                className="pb-sheet-conflict"
                role="radiogroup"
                aria-label="기존 패치 ID 충돌 해결"
                data-testid="pb-preset-conflict-box"
              >
                <p className="pb-sheet-conflict-title">
                  이미 저장된 '${activePreset.patch.id}' 패치가 있습니다.
                </p>
                <div className="pb-conflict-options">
                  <label className="pb-conflict-opt" data-selected=${presetConflictMode === 'new' ? 'true' : 'false'}>
                    <input
                      type="radio"
                      name="pb-preset-conflict-mode"
                      value="new"
                      data-testid="pb-preset-mode-new"
                      checked=${presetConflictMode === 'new'}
                      disabled=${saving}
                      onChange=${() => setPresetConflictMode('new')}
                    />
                    <span className="pb-conflict-copy">
                      <span className="pb-conflict-label">
                        새 패치 ID로 꺼진 사본 저장 (<code className="mono">${suggestedPresetId}</code>)
                      </span>
                      <span className="pb-conflict-hint">
                        기존 패치와 중복 실행되지 않도록 꺼진 채로 저장됩니다. 연결을 확인한 뒤 패치 활성화 스위치를 켜고 저장하세요.
                      </span>
                    </span>
                  </label>
                  <label className="pb-conflict-opt" data-selected=${presetConflictMode === 'overwrite' ? 'true' : 'false'}>
                    <input
                      type="radio"
                      name="pb-preset-conflict-mode"
                      value="overwrite"
                      data-testid="pb-preset-mode-overwrite"
                      checked=${presetConflictMode === 'overwrite'}
                      disabled=${saving}
                      onChange=${() => setPresetConflictMode('overwrite')}
                    />
                    <span className="pb-conflict-copy">
                      <span className="pb-conflict-label">
                        기존 패치(<code className="mono">${activePreset.patch.id}</code>) 덮어쓰기
                      </span>
                      <span className="pb-conflict-hint">
                        기존 패치 설정을 이 프리셋 초기 구성으로 교체합니다.
                      </span>
                    </span>
                  </label>
                </div>
              </div>
            `}

            ${outputs?.controls}
            ${roster !== null && roster.groups.length > 0 && html`
              <${PresetRoles}
                roster=${roster}
                saving=${saving || outputBlocked}
                disabledNote=${(name: string) => personal(name)
                  ? '이 일반 패치의 신호는 개인 Keeper에게 가지 않습니다.' : KEEPER_WITHOUT_PROFILE_NOTE}
                qualificationOf=${(requires: readonly string[], name: string) =>
                  memberQualification(requires, identityRead, name)}
                onChange=${setPresetChoices}
              />
            `}

            ${presetSheetError !== null && html`
              <div className="pb-alert" role="alert" data-testid="pb-preset-sheet-error">
                <span>${presetSheetError}</span>
              </div>
            `}

            <footer className="pb-sheet-foot">
              ${presetProgress && html`<span className="pb-sheet-progress" role="status">${presetProgress}</span>`}
              <div className="pb-sheet-actions">
                <button
                  type="button"
                  className="pb-btn"
                  disabled=${saving}
                  onClick=${closePresetSheet}
                >
                  취소
                </button>
                ${roster !== null && roster.moves.length > 0 && html`
                  <button
                    type="button"
                    className="pb-btn"
                    data-testid="pb-preset-sheet-skip"
                    disabled=${saving || groupReadBlocked || outputBlocked}
                    onClick=${() => void executeApplyPreset(false)}
                  >
                    배정 없이 적용
                  </button>
                `}
                <button
                  type="button"
                  className="pb-btn pb-btn--primary"
                  data-testid="pb-preset-sheet-submit"
                  disabled=${saving || groupReadBlocked || outputBlocked || (roster !== null && roster.invalid.length > 0)}
                  onClick=${() => void executeApplyPreset(props.isAdmin)}
                >
                  ${saving ? '적용 중…' : (roster !== null && roster.moves.length > 0 ? `${roster.moves.length}명 배정 후 적용` : '패치 적용')}
                </button>
              </div>
            </footer>
          </div>
        </dialog>
      `}

      ${activeWalkthrough !== null && walkthroughProgress !== null && (() => {
        const activeStep =
          walkthroughProgress.activeStepIndex !== null
            ? activeWalkthrough.steps[walkthroughProgress.activeStepIndex] ?? null
            : null
        const doneCount = walkthroughProgress.completedSteps.filter(Boolean).length
        const replay = practice === 'example' || (practice === 'course-1' && walkthroughProgress.allDone)
        return html`
          <section
            className="pb-walkthrough-coach"
            data-testid="pb-walkthrough-coach"
            data-track-id=${activeWalkthrough.id}
            data-done=${walkthroughProgress.allDone ? 'true' : 'false'}
            aria-label="패치베이 따라해보기 안내"
          >
            <div className="pb-wt-top">
              <div className="pb-wt-head">
                ${practice === null && html`<span className="pb-wt-tag">연습 · 미저장</span>`}
                <strong className="pb-wt-title">${activeWalkthrough.title}</strong>
                <span className="pb-wt-count mono tnum">${doneCount}/${activeWalkthrough.steps.length}</span>
              </div>
              <ol className="pb-wt-pills" aria-label="실습 단계">
                ${activeWalkthrough.steps.map((step, idx) => {
                  const isDone = walkthroughProgress.completedSteps[idx] === true
                  const isCurrent = walkthroughProgress.activeStepIndex === idx
                  const state = isDone ? 'done' : isCurrent ? 'active' : 'todo'
                  return html`
                    <li
                      key=${step.id}
                      className="pb-wt-pill"
                      data-testid=${`pb-wt-step-${idx + 1}`}
                      data-state=${state}
                      aria-current=${isCurrent ? 'step' : undefined}
                    >
                      <span className="pb-wt-pill-num" aria-hidden="true">${isDone ? '✓' : idx + 1}</span>
                      <span>${step.title}</span>
                    </li>
                  `
                })}
              </ol>
              <div className="pb-wt-actions">
                ${(replay || !walkthroughProgress.allDone) && html`
                  <button
                    type="button"
                    className=${`pb-btn pb-btn--sm ${replay ? 'pb-btn--pulse' : 'pb-btn--primary'}`}
                    data-testid=${replay ? 'pb-practice-pulse' : 'pb-walkthrough-autofill'}
                    onClick=${replay ? () => handlePulseJack(HANDOFF_SOURCE) : handleWalkthroughAutofill}
                  >
                    ${replay ? '신호 다시 보기' : '이 단계 자동 실행'}
                  </button>
                `}
                ${walkthroughProgress.allDone && props.canWrite && html`
                  <button
                    type="button"
                    className="pb-btn pb-btn--sm pb-btn--primary"
                    data-testid="pb-walkthrough-keep"
                    disabled=${missingGroupIds.length > 0}
                    onClick=${keepWalkthroughPatch}
                  >
                    연습 패치 남기기
                  </button>
                `}
                ${practice === null && html`<button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  data-testid="pb-walkthrough-exit"
                  onClick=${exitWalkthrough}
                >
                  연습 종료
                </button>`}
              </div>
            </div>
            <div className="pb-wt-copy" role="status" aria-atomic="true">
              ${practice === 'example'
                ? html`
                    <p className="pb-wt-instr" data-testid="pb-wt-instruction">
                      <strong>완성 예시</strong> 새 작업은 구현 그룹으로 갑니다. 구현자가 결과를 제출하면 작성자를 제외한 리뷰어에게 전달됩니다.
                    </p>
                  `
                : activeStep !== null
                ? html`
                    <p className="pb-wt-instr" data-testid="pb-wt-instruction">
                      <strong>${(walkthroughProgress.activeStepIndex ?? 0) + 1}단계.</strong> ${activeStep.instruction}
                    </p>
                    <p className="pb-wt-why">${activeStep.rationale}</p>
                  `
                : html`
                    <p className="pb-wt-instr" data-testid="pb-wt-instruction">
                      <strong>완료!</strong> ${activeWalkthrough.shortLabel} 배선과 신호 경로를 확인했습니다.
                    </p>
                    <p
                      className="pb-wt-why"
                      data-testid=${props.canWrite && missingGroupIds.length > 0 ? 'pb-walkthrough-keep-blocked' : undefined}
                    >
                      ${practice === 'course-1'
                        ? '「신호 다시 보기」로 경로를 확인하거나 「서버 템플릿」에서 더 많은 그룹을 잇는 방법을 살펴보세요.'
                        : props.canWrite
                        ? missingGroupIds.length > 0
                          ? walkthroughKeepBlockedCopy(missingGroupIds, props.isAdmin)
                          : '「연습 패치 남기기」를 누르면 꺼진 채로 저장 전 초안에 남고, 「연습 종료」를 누르면 이전 작업 상태로 돌아갑니다.'
                        : '「연습 종료」를 누르면 이전 작업 상태로 돌아갑니다. 읽기 전용 세션에서는 저장 없이 실습만 진행됩니다.'}
                    </p>
                  `}
            </div>
          </section>
        `
      })()}

      ${rackView === 'stage' && html`
        <${PatchbayStageView}
          patch=${draft}
          edited=${dirty && draft !== laidOutDraftRef.current}
          viewDraft=${transport.viewDraft}
          groupNameById=${groupNameById}
          selectedCableId=${selectedCableId}
          hoveredCableId=${hoveredCableId}
          onHoverCable=${setHoveredCableId}
          activity=${activity}
          onOpenTriggerWizard=${canMutateWebhooks
            ? () => openWebhookDrawer(webhookDrawerTarget ?? undefined, 'wizard')
            : undefined}
          dock=${transport.dock}
          dockTargets=${transport.dockTargets}
          roster=${stageRoster}
          fusionAvailable=${props.isAdmin && snapshot?.outJacks.some(({ jack }) => parseOutJack(jack)?.owner.kind === 'fusion')}
          reseat=${transport.reseat}
          seatOccupants=${seatOccupants}
          webhookByAddress=${webhookDeclByKey}
          onOpenWebhookDrawer=${canMutateWebhooks
            ? (installationId: string) => openWebhookDrawer(installationId, 'webhooks')
            : undefined}
          onPokeWebhook=${canMutateWebhooks ? pressCanvasPoke : undefined}
          pokingWebhookKey=${canvasPokeBusyKey}
          armedPokeWebhookKey=${canvasPokeArmedKey}
          onPokeWebhookBlur=${disarmCanvasPoke}
          connectBlockedReason=${editBlockedReason
            ?? (activePreset !== null
              ? '프리셋 미리보기에서는 선반에서 잇습니다.'
              : inWalkthrough
                ? '따라해보기에서는 선반에서 잇습니다.'
                : null)}
          onDocked=${(patch: PatchbayPatch, what: string) => {
            const next = clonePatch(patch)
            laidOutDraftRef.current = next
            setDraft(next)
            setDirty(true)
            setSelectedCableId(null)
            setOpError(null)
            pushShellToast(`${what}. 저장 버튼으로 반영할 수 있습니다.`, 'success')
          }}
          onSelectCable=${(id: string) => {
            setOpenPopover(null)
            setPinnedFlowId(null)
            setSelectedCableId((prev) => (prev === id ? null : id))
          }}
        />
      `}
      ${rackView === 'diagram' && html`
        <${RackDiagram}
          patch=${draft}
          edited=${dirty && draft !== laidOutDraftRef.current}
          viewDraft=${transport.viewDraft}
          groupNameById=${groupNameById}
          states=${cableStates}
        />
      `}
      ${rackView === 'shelf' && html`
      <div
        className="pb-chassis"
        data-testid="patchbay-chassis"
        data-loading=${loading ? 'true' : 'false'}
        data-patching=${armedOutJack !== null ? 'true' : 'false'}
        ref=${setChassisEl}
        onPointerMove=${handleChassisPointerMove}
        onClickCapture=${(e: ReactMouseEvent<HTMLDivElement>) => {
          if (jackDrag.isClickAfterDrag()) e.stopPropagation()
        }}
        onClick=${() => {
          if (openPopover !== null) setOpenPopover(null)
          if (armedOutJack !== null) {
            setArmedOutJack(null)
            setHoveredInJack(null)
            setPointer(null)
          } else if (selectedCableId !== null || pinnedFlowId !== null) {
            setSelectedCableId(null)
            setPinnedFlowId(null)
          }
          if (confirmDelete) setConfirmDelete(false)
        }}
      >
        <div className="pb-shelf pb-shelf--top" data-pb-shelf-scroll="top" aria-label="신호원 · Add-on · 논리 제어">
          <${ShelfMoreCue} edge="start" />
          ${(domainOnShelf || shelfSchedules.length > 0 || (showPlugins && (shelfFusions.length > 0 || shelfTopAddons.length > 0)) || toolsOnShelf) && html`
            <div className="pb-zone pb-zone--top pb-zone--sources" data-testid="pb-zone-sources">
              <div className="pb-zone-head">
                <span>신호원 · Add-on</span>
              </div>
              <div className="pb-zone-cards">
                ${domainOnShelf && renderDomainStrip()}
                ${shelfSchedules.map(renderScheduleStrip)}
                ${showPlugins && shelfFusions.map(renderFusionStrip)}
                ${showPlugins && shelfTopAddons.map((a) => renderUnifiedAddonStrip(a, 'top'))}
                ${toolsOnShelf && renderToolsStrip()}
              </div>
            </div>
          `}

          ${(shelfWalks.length > 0 || startingWalk || walkSlot) && html`
            <div className="pb-zone pb-zone--top pb-zone--logic" data-testid="pb-zone-walks">
              <div className="pb-zone-head">
                <span>walk</span>
              </div>
              <div className="pb-zone-cards">
                ${shelfWalks.map(renderWalkStrip)}
                ${startingWalk && html`
                  <${WalkCreateForm}
                    key=${walkFormFor}
                    suggestedId=${nextUniqueSlug('walk', walks.map((w) => w.id))}
                    takenIds=${walks.map((w) => w.id)}
                    hostKeepers=${walkVocabulary.hostKeepers}
                    onCreate=${handleCreateWalk}
                    onCancel=${() => setWalkFormFor(null)}
                  />
                `}
                ${walkSlot && html`
                  <div className="pb-strip-card pb-strip-card--top pb-strip-card--empty" data-testid="pb-walk-blank">
                    <div className="pb-strip-body" data-pb-zone="top-control">
                      <span className="pb-kicker">walk</span>
                      ${walks.length === 0
                        ? html`
                            <h2 className="pb-strip-title">비어 있음</h2>
                            <p className="pb-strip-sub">운영 Keeper를 빌려 한 번 답합니다</p>
                            <p className="pb-strip-sub">Slack 손님에게 답할 walk를 여기서 만듭니다</p>
                          `
                        : html`<p className="pb-strip-sub">검토하는 walk도 여기서 만듭니다</p>`}
                      <button
                        type="button"
                        className="pb-btn pb-btn--sm"
                        data-testid="pb-walk-blank-create"
                        onClick=${() => setWalkFormFor(draft.id)}
                      >
                        walk 만들기
                      </button>
                    </div>
                  </div>
                `}
              </div>
            </div>
          `}

          ${((practice === null && !viewing) || shelfUtilities.length > 0) && html`
          <div className="pb-zone pb-zone--top pb-zone--logic" data-testid="pb-zone-logic">
            <div className="pb-zone-head">
              <span>논리 제어</span>
            </div>
            <div className="pb-zone-cards">
              ${shelfUtilities.length === 0
                ? html`
                    <div className="pb-strip-card pb-strip-card--top pb-strip-card--empty" data-testid="pb-util-blank">
                      <div className="pb-strip-body" data-pb-zone="top-control">
                        <span className="pb-kicker">제어 모듈</span>
                        <h2 className="pb-strip-title">비어 있음</h2>
                        <p className="pb-strip-sub">상단 + 추가에서 조건·분기 선택</p>
                      </div>
                    </div>
                  `
                : shelfUtilities.map(renderUtilityStrip)}
            </div>
          </div>
          `}

          ${practice === null && faultsCount > 0 && html`
            <div className="pb-zone pb-zone--top pb-zone--fault" data-testid="pb-zone-faults">
              <div className="pb-zone-head">
                <span>설정 점검</span>
              </div>
              <div className="pb-zone-cards">
                <article className="pb-strip-card pb-strip-card--top pb-strip-card--fault" data-testid="pb-mod-faults">
                  <div className="pb-strip-body" data-pb-zone="top-control">
                    <span className="pb-kicker">설정 오류</span>
                    <h2 className="pb-strip-title">${faultsCount}건 확인 필요</h2>
                    <div className="pb-fault-list mono">
                      ${snapshot?.passageReadError && html`<div title=${snapshot.passageReadError}>${PASSAGE_RECORD_FAILED} · ${snapshot.passageReadError}</div>`}
                      ${snapshot?.refusedPatches.map((f) => renderRefusedFile('patch', f))}
                      ${snapshot?.refusedTemplates.map((f) => renderRefusedFile('template', f))}
                      ${snapshot?.refusedGroups.map((f) => renderRefusedFile('group', f))}
                      ${snapshot?.unresolvedKeepers.map((u) => html`
                        <div key=${`uk-${u.keeperName}`} title=${u.detail ?? u.groupRef}>${u.keeperName} · ${u.status}</div>
                      `)}
                    </div>
                  </div>
                </article>
              </div>
            </div>
          `}
          <${ShelfMoreCue} edge="end" />
        </div>

        <div className="pb-corridor" data-pb-corridor="true" aria-hidden="true">
          ${goalScope.visibleCables.length === 0 && html`
            <span className="pb-corridor-hint" data-testid="pb-corridor-hint">
              ${editBlockedReason ?? '내보냄(↑) 잭에서 받음(↓) 잭으로 끌어다 놓거나, 차례로 눌러 연결하세요'}
            </span>
          `}
        </div>

        <div className="pb-shelf pb-shelf--bot" data-pb-shelf-scroll="bot" aria-label="그룹 · Keeper">
          <${ShelfMoreCue} edge="start" />
          ${((showGroups && shelfGroups.length > 0) || (showPlugins && shelfBotAddons.length > 0) || renderKeepers
            || firstKeeperSlot) && html`
            <div className="pb-zone pb-zone--bot pb-zone--voices" data-testid="pb-zone-voices">
              <div className="pb-zone-cards">
                ${showGroups && shelfGroups.map(renderGroupStrip)}
                ${showPlugins && shelfBotAddons.map((a) => renderUnifiedAddonStrip(a, 'bot'))}
                ${renderKeepers && renderKeepersStrip()}
                ${firstKeeperSlot && html`
                  <div className="pb-strip-card pb-strip-card--bot pb-strip-card--empty" data-testid="pb-keeper-blank">
                    <div className="pb-strip-body" data-pb-zone="bot-voice">
                      <span className="pb-kicker">개인 Keeper</span>
                      <h2 className="pb-strip-title">비어 있음</h2>
                      <p className="pb-strip-sub">만든 Keeper가 여기 놓이고, 케이블로 일을 받습니다</p>
                      <button
                        type="button"
                        className="pb-btn pb-btn--sm"
                        data-testid="pb-keeper-blank-create"
                        onClick=${() => setKeeperCreateOpen(true)}
                      >
                        + Keeper 만들기
                      </button>
                    </div>
                  </div>
                `}
              </div>
              <div className="pb-zone-head pb-zone-head--bot">
                <span>그룹 · Keeper</span>
              </div>
            </div>
          `}
          <${ShelfMoreCue} edge="end" />
        </div>

        <${PatchbayCablesSvg}
          chassisEl=${chassisEl}
          cables=${goalScope.visibleCables}
          utilities=${utilities}
          groupNameById=${groupNameById}
          gateContext=${gateContext}
          producedByJack=${producedByJack}
          nowSec=${nowSec}
          selectedCableId=${selectedCableId}
          hoveredCableId=${hoveredCableId}
          focusedCableIds=${focusedCableIds}
          unsavedCableIds=${unsavedCableIds}
          ghostWire=${ghostWire}
          activity=${activity}
          layoutSignature=${layoutSignature}
          onSelectCable=${(id: string) => {
            setOpenPopover(null)
            setArmedOutJack(null)
            setPinnedFlowId(null)
            setSelectedCableId((prev) => (prev === id ? null : id))
          }}
          onHoverCable=${setHoveredCableId}
        />
      </div>
      `}
      ${keeperCreateOpen && html`
        <${Suspense} fallback=${null}>
          <${LazyCreateKeeperModal}
            onClose=${() => setKeeperCreateOpen(false)}
            onCreated=${() => {
              setKeeperCreateOpen(false)
              setFocusKeepersCard(true)
            }}
          />
        <//>
      `}
      <${ModuleSummaryLayer}
        shown=${moduleSummary.shown}
        modules=${summaryModules}
        ctx=${{ cables, states: cableStates, groupNameById, utilById }}
        onDismiss=${moduleSummary.dismiss}
      />
    </section>
  `
}
