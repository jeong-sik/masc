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
 *
 * The rack puts the pieces together. The patch and its writes live in the `patchbay-rack-*` hooks, what is
 * drawn of it in the shelves, the bars and the stage view.
 */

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
} from 'react'
import { sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import type { PatchbayPractice, PatchbayTriggersRequest } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import { readKeeperIdentityConnections, useKeeperIdentityConnections } from '../keepers/keeper-identity-connections'
import type { KeeperTurnsObservation } from '../keepers/turn-elapsed'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import type { GoalItem } from '../work/types'
import { resolvePatchIdentity } from './lane-identity'
import { addonCard, addonSummary } from './patchbay-addon-strip'
import { useAiCover } from './patchbay-ai-cover'
import { ApprovalRules } from './patchbay-approval-rules'
import { cablesWithActivity, useCableActivity } from './patchbay-cable-activity'
import { useCableConnection } from './patchbay-cable-connection'
import { useCableFocus } from './patchbay-cable-focus'
import { useCableHighlight } from './patchbay-cable-highlight'
import { CableStrip } from './patchbay-cable-strip'
import { PatchbayCablesSvg } from './patchbay-cables-svg'
import { useCanvasPoke } from './patchbay-canvas-poke'
import { RackDiagram } from './patchbay-diagram-view'
import { forgetUnsavedPatch, keepUnsavedPatch, unsavedPatch, type UnsavedPatch } from './patchbay-drafts'
import { editRights } from './patchbay-edit-rights'
import { ArmedBar, FlowBar } from './patchbay-flow-bar'
import { NewGroupBar, NewPatchBar, RenameBar } from './patchbay-form-bars'
import { memberQualification } from './patchbay-group-qualification'
import { groupWrites } from './patchbay-group-writes'
import {
  DeleteButtons,
  ModeButton,
  RackViewButtons,
  SaveButton,
  WebhooksButton,
  type RackView,
} from './patchbay-header-buttons'
import { hiddenIn, hiddenModulesByPatch, moduleListItems, withModuleHidden, withoutPatch } from './patchbay-hidden-modules'
import type { RackJacks } from './patchbay-jack-bay'
import type { KeeperNowIndex } from './patchbay-keeper-card'
import {
  directKeeperNames,
  inboundCablesTo,
  keeperCardKeys,
  seatOccupantsOf,
  stageRosterOf,
  wiredKeeperNames,
  type KeeperCards,
} from './patchbay-keeper-cards'
import { loopOf, LoopNotice } from './patchbay-loop-notice'
import {
  buildFlowSummaryChips,
  cableSignature,
  extractJackModuleKey,
  filterPatchByGoal,
  formatCableRecordKo,
  formatCableWorkKo,
  nextUniqueSlug,
  parseOutJack,
  renderPatchToml,
  shortJackLabel,
  type GateEvalContext,
  type PatchbayAddonPort,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbaySnapshot,
} from './patchbay-model'
import { moduleEdits } from './patchbay-module-edits'
import { ModuleSummaryLayer, useModuleSummary, type ModuleSummaryInput } from './patchbay-module-summary'
import { LaneHeadMenu, PatchPicker, PatchStatusLine } from './patchbay-patch-bar'
import { IT_STUDIO_TEMPLATE_ID, PatchbayPracticeBar } from './patchbay-practice'
import { usePresetApplication, usePresetSheetState } from './patchbay-preset-apply'
import { PresetSheet } from './patchbay-preset-sheet'
import { useRackDraft, type PatchOnRack } from './patchbay-rack-draft'
import { useRackEscape } from './patchbay-rack-escape'
import { useRackForms } from './patchbay-rack-forms'
import { useRackGroups } from './patchbay-rack-groups'
import { addonKey, clonePatch, groupKey, groupNames, memberCardKey, type PendingMove } from './patchbay-rack-helpers'
import { useSnapshotLanding } from './patchbay-rack-landing'
import {
  AddMenu,
  FilterMenu,
  ModulesMenu,
  PresetMenu,
  useOpenMenu,
  WalkthroughMenu,
} from './patchbay-rack-menus'
import { useRackMode } from './patchbay-rack-mode'
import { rackMoves, useRackExits } from './patchbay-rack-moves'
import { useRackSandbox } from './patchbay-rack-sandbox'
import { usePatchSaves, type LatestRack } from './patchbay-rack-save'
import { rackScopeOf, type RackMode } from './patchbay-rack-scope'
import { BottomShelf, TopShelf, type BottomShelfProps, type TopShelfProps } from './patchbay-rack-shelves'
import { useRackSnapshot } from './patchbay-rack-snapshot'
import { drawnCableStates, jackRingsFor, patchListLines, readPatchStatus } from './patchbay-rack-status'
import { useRackSync } from './patchbay-rack-sync'
import { useRackWrites } from './patchbay-rack-writes'
import { groupCard, groupSeats, groupSummary } from './patchbay-receiver-strips'
import { defaultPatchbayTransport, type PatchbayTransport } from './patchbay-relay'
import { useShelfModules, workspaceKeepers, type ShelfModules } from './patchbay-shelf-modules'
import { useShelfView, type ShelfView } from './patchbay-shelf-view'
import { useRequestPreview, useSignalPreview } from './patchbay-signal-preview'
import { PatchbayStageView } from './patchbay-stage-view'
import type { WizardPatchActionTarget } from './patchbay-trigger-wizard'
import { UnsavedAsk } from './patchbay-unsaved-ask'
import { BASIC_HANDOFF_TRACK, createHandoffExample, createWalkthroughSandboxPatch, HANDOFF_SOURCE } from './patchbay-walkthrough'
import { WalkthroughCoach } from './patchbay-walkthrough-coach'
import { useWalkthroughRun } from './patchbay-walkthrough-run'
import { useWebhookInventory } from './patchbay-webhook-inventory'
import { PatchbayWebhooksDrawer } from './patchbay-webhooks-drawer'
import { useWizardWiring } from './patchbay-wizard-wiring'
import './patchbay.css'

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

// The Keepers page's dialog. A workspace starts with no Keeper and setup ends here, so the shelf makes the first one.
const LazyCreateKeeperModal = lazy(async () => ({
  default: (await import('../keepers/create-keeper-modal')).CreateKeeperModal,
}))

const NO_GROUPS: readonly PatchbayGroup[] = []
const NO_PATCHES: readonly PatchbayPatch[] = []
const NO_CABLES: readonly PatchbayCable[] = []
const NO_UTILITIES: PatchbayPatch['utilities'] = []
const NO_NAMES: readonly string[] = []
const NO_GOALS: readonly GoalItem[] = []

/** What the rack opens with. The rack mounts each time the patchbay view opens, so the patch the address names is
 *  its first selection. A restored draft keeps the rack. */
function firstOnRack(
  { initialSnapshot, requestedPatchId }: PatchbayRackProps,
  practice: PatchbayPractice | null,
  restored: UnsavedPatch | undefined,
): PatchOnRack {
  const listed = initialSnapshot?.patches ?? NO_PATCHES
  const drawn = (): PatchbayPatch | null => {
    switch (practice) {
      case 'course-1':
        return createWalkthroughSandboxPatch(BASIC_HANDOFF_TRACK, [])
      case 'example':
        return createHandoffExample()
      case 'it-studio':
        return null
      case null: {
        const patch = restored?.patch ?? listed.find((p) => p.id === requestedPatchId) ?? listed[0]
        return patch === undefined ? null : clonePatch(patch)
      }
    }
  }
  return {
    patchId: restored?.patch.id ?? requestedPatchId ?? listed[0]?.id ?? null,
    draft: drawn(),
    dirty: restored !== undefined,
    isNew: restored?.isNew ?? false,
  }
}

/** Changes whenever a card or a jack of the shelves can move, so the cables are measured again. */
function layoutSignature(input: {
  readonly mode: RackMode
  readonly wiredJacks: ReadonlySet<string>
  readonly shelf: ShelfModules
  readonly presetId: string | null
  readonly draft: PatchbayPatch | null
  readonly view: ShelfView
  readonly showsAllFlows: boolean
  readonly armedOutJack: string | null
  readonly selectedCableId: string | null
  readonly groups: readonly PatchbayGroup[]
}): string {
  const { mode, shelf, draft, view } = input
  const viewing = mode === 'view'
  return [
    mode,
    // A changed jack can replace a socket without resizing either module.
    JSON.stringify([...input.wiredJacks]),
    // In 보기 the shelves hold the modules the cables name; a cable added elsewhere adds a card to measure.
    viewing ? [...shelf.scope].sort().join(',') : '',
    input.presetId ?? '',
    draft?.id ?? '',
    draft?.archetype ?? '',
    draft?.cover ?? '',
    view.category,
    view.focusedGoalId ?? 'all',
    [...view.expanded].sort().join(','),
    viewing ? '' : view.toolFilter,
    input.showsAllFlows ? '1' : '0',
    input.armedOutJack ?? '',
    JSON.stringify((draft?.utilities ?? NO_UTILITIES).map((u) => [u.id, u.branches])),
    input.groups.map((g) => `${g.id}:${g.members.length}:${view.quorumOf(g.id)}`).join(','),
    JSON.stringify(shelf.allAddons.map((a) => [a.runId, a.installationId, a.outputs, a.actions])),
    input.selectedCableId ?? '',
  ].join('|')
}

export function PatchbayRack(input: PatchbayRackProps) {
  const practice = input.practice ?? null
  const props = practice === null ? input : { ...input, isAdmin: false, canWrite: false }
  const { isAdmin, canWrite, goals = NO_GOALS } = props
  const transport = props.transport ?? defaultPatchbayTransport
  const epoch = sessionEpoch.value
  const [chassisEl, setChassisEl] = useState<HTMLDivElement | null>(null)
  const mountedRef = useRef(true)

  /* ── What the server said, and the patch on the rack ── */

  const store = useRackSnapshot({
    initial: props.initialSnapshot, nowSec: props.nowSec, onChange: props.onSnapshotChange, mountedRef,
  })
  const { snapshot, lastRead, nowSec, loading, loadError } = store
  const patches = snapshot?.patches ?? NO_PATCHES
  const liveGroups = snapshot?.groups ?? NO_GROUPS
  const sandbox = useRackSandbox({
    templates: snapshot?.templates,
    initialPresetId: practice === 'it-studio' ? IT_STUDIO_TEMPLATE_ID : null,
    initialWalkthroughId: practice === 'course-1' || practice === 'example' ? BASIC_HANDOFF_TRACK.id : null,
  })
  const { preset, presetId, walkthrough, walkthroughId } = sandbox
  const inWalkthrough = walkthrough !== null
  // A practice, preview or template address must not open a live installation, or move its members.
  const onLivePatch = practice === null && preset === null && !inWalkthrough
  const canMutateWebhooks = isAdmin && canWrite && onLivePatch

  // The patch that was being edited when the rack was last left, read once per mount.
  const [restored] = useState(() => practice === null ? unsavedPatch() : undefined)
  const askedPatchIdRef = useRef(props.initialSnapshot === undefined ? (props.requestedPatchId ?? null) : null)
  const desk = useRackDraft(
    () => firstOnRack(props, practice, restored),
    // The read-only IT example always follows the server template, including its removal.
    practice === 'it-studio' ? preset?.patch ?? null : undefined,
  )
  const { draft, dirty } = desk
  const draftId = draft?.id ?? null
  const draftEnabled = draft?.enabled ?? false
  const utilities = draft?.utilities ?? NO_UTILITIES
  // Edits that a step to another patch would drop. A preset preview and a
  // walkthrough are sandboxes: the patch they set aside comes back on the way out.
  const editsOnRack = dirty && draft !== null && preset === null && !inWalkthrough
  const takenPatchIds = useMemo(
    () => [
      ...(snapshot?.patches ?? []).map((p) => p.id),
      // A patch file that could not be read is not among the patches, and still holds its id.
      ...(snapshot?.refusedPatches ?? []).map((f) => f.idOrFile),
    ],
    [snapshot?.patches, snapshot?.refusedPatches],
  )

  /* ── What the reader has open ── */

  const [rackView, setRackView] = useState<RackView>('shelf')
  // Without a draft there is no view switch. Keep the first cable accessible.
  useLayoutEffect(() => { if (draft === null) setRackView('shelf') }, [draft])
  const [showToml, setShowToml] = useState(false)
  const [showAllFlows, setShowAllFlows] = useState(false)
  // The rack alone fills the window (a CSS overlay, not the browser's Fullscreen API, so toasts stay visible).
  const [fullscreen, setFullscreen] = useState(false)
  const closeFullscreen = useCallback(() => setFullscreen(false), [])
  // Both rack views show at most one Keeper status card.
  const keeperCardId = useId()
  const [openKeeperKey, setOpenKeeperKey] = useState<string | null>(null)
  const closeKeeperCard = useCallback(() => setOpenKeeperKey(null), [])
  // A created Keeper replaces the slot whose button had the focus, once the rack reads it.
  const [focusKeepersCard, setFocusKeepersCard] = useState(false)
  const keepersTitleRef = useRef<HTMLHeadingElement>(null)
  const applyPresetRef = useRef<HTMLButtonElement>(null)
  const patchPickerRef = useRef<HTMLSelectElement>(null)
  const fullscreenButtonRef = useRef<HTMLButtonElement>(null)
  const menu = useOpenMenu()
  const writes = useRackWrites()
  const { saving } = writes
  const webhooks = useWebhookInventory({
    isAdmin,
    practice,
    canMutate: canMutateWebhooks,
    epoch,
    initialDeclarations: props.initialWebhookDeclarations,
    transport,
    refreshToken: props.refreshToken,
    requested: props.requestedTriggers,
    onConsumeRequested: props.onConsumeRequestedTriggers,
    mountedRef,
  })
  const forms = useRackForms({ isAdmin, draft, closePopover: menu.close })
  const view = useShelfView()
  const focus = useCableFocus([epoch, draft?.id, presetId, walkthroughId, rackView].join('|'))
  const { armedOutJack, selectedCableId, dropCable, selectCable } = focus
  // A cable in hand hides the module card: it would sit over the jacks being aimed at.
  const moduleSummary = useModuleSummary(armedOutJack !== null)
  useEffect(() => {
    mountedRef.current = true
    return () => { mountedRef.current = false }
  }, [])

  /* ── Steps between patches, reads and writes ── */

  const presetSheet = usePresetSheetState(saving)
  const exits = useRackExits({ desk, sandbox, focus, forms, view, writes, resetPresetSheet: presetSheet.reset })
  const { pendingMove, dropMove, exitPreset, exitWalkthrough } = exits
  const latest: LatestRack = { draft, pendingMove, hasFormInput: forms.hasInput, patches }
  const latestRef = useRef(latest)
  latestRef.current = latest
  const landing = useSnapshotLanding({
    store,
    desk,
    sandbox,
    writes,
    awaitsFirstLoad: restored !== undefined && props.initialSnapshot === undefined,
    askedPatchIdRef,
    editsOnRack,
    holdsInput: forms.hasInput,
    takenPatchIds,
    closePresetSheet: presetSheet.reset,
    putAwayBars: exits.putAwayBars,
  })
  const sync = useRackSync({
    transport,
    mountedRef,
    store,
    refreshToken: props.refreshToken,
    startsRead: props.initialSnapshot === undefined,
    practising: practice !== null,
    saving,
    writeInFlightRef: writes.inFlightRef,
    applyingPreset: presetSheet.opened && saving,
    holdsInput: forms.hasInput,
    draft,
    ...landing,
  })
  const poke = useCanvasPoke({
    declarations: webhooks.inventory.declarations,
    canMutate: canMutateWebhooks,
    sandboxed: sandbox.chosen,
    epoch,
    mountedRef,
    onDelivered: sync.readNow,
  })

  useEffect(() => {
    // A preset preview or a walkthrough shows a sandbox. The patch it set aside stays the one kept.
    if (practice !== null || sandbox.chosen) return
    if (draft !== null && dirty) keepUnsavedPatch(draft, desk.isNew)
    else forgetUnsavedPatch()
  }, [draft, dirty, desk.isNew, sandbox.chosen, practice])
  useEffect(() => {
    if (restored === undefined) return
    const asked = askedPatchIdRef.current
    const name = restored.patch.name || restored.patch.id
    pushShellToast(
      asked !== null && asked !== restored.patch.id
        ? `저장하지 않은 패치 ${name} 을 다시 열었습니다. 고른 패치는 열지 않았습니다. 패치 선택에서 고르면 저장할지 버릴지 묻습니다.`
        : `저장하지 않은 패치 ${name} 을 다시 열었습니다. 저장 버튼으로 반영할 수 있습니다.`,
      'info',
    )
  }, [restored])
  const walkFormOpen = draft !== null && forms.walkFor === draft.id
  useRackEscape({
    yields: menu.name !== null || forms.creatingKeeper,
    presetSheet,
    keeperCard: { id: keeperCardId, open: openKeeperKey !== null, close: closeKeeperCard },
    focus,
    desk,
    forms,
    walkFormOpen,
    practising: practice !== null,
    leaveSandbox: presetId !== null ? exitPreset : walkthroughId !== null ? exitWalkthrough : null,
    fullscreen,
    closeFullscreen,
  })
  const { setNotice } = writes
  useEffect(() => {
    if (practice === null && presetId !== null && snapshot !== null && preset === null) {
      exitPreset()
      setNotice('이 서버가 선택한 프리셋을 더 이상 제공하지 않습니다. 원래 패치로 돌아왔습니다.')
    }
  }, [practice, presetId, snapshot, preset, exitPreset, setNotice])
  const sheetPreset = presetSheet.opened ? preset : null
  // RFC #59499 D2: a group that names services reads which Keepers hold them, from the read the Keepers
  // roster draws its marks from. A rack whose groups ask for nothing does not ask.
  useKeeperIdentityConnections(
    [...liveGroups, ...(sheetPreset?.groups ?? [])].some((g) => g.requiredIdentities.length > 0),
  )
  const identityRead = readKeeperIdentityConnections()
  useEffect(() => {
    if (pendingMove !== null && forms.hasInput) dropMove()
  }, [forms.hasInput, pendingMove, dropMove])

  const moves = rackMoves({
    desk,
    sandbox,
    focus,
    forms,
    view,
    writes,
    sync,
    exits,
    resetPresetSheet: presetSheet.reset,
    editsOnRack,
    latestRef,
    takenPatchIds,
  })
  const edit = (updater: (prev: PatchbayPatch) => PatchbayPatch) => {
    desk.edit(updater)
    setNotice(null)
    sandbox.forgetPulses()
  }

  /* ── What the patch is made of ── */

  const { groups, roleByGroupId, previewOnlyGroupIds, missingGroupIds } = useRackGroups(sandbox, liveGroups, draft)
  const savedPatchId = !sandbox.chosen && !desk.isNew ? draftId : null
  const savedShownPatch = savedPatchId === null ? null : patches.find((patch) => patch.id === savedPatchId) ?? null
  const savedShownCables = savedShownPatch?.cables ?? NO_CABLES
  const cables = useMemo(() => {
    if (draft === null) return NO_CABLES
    if (savedPatchId === null) return draft.cables
    return cablesWithActivity(draft.cables, lastRead.epoch === epoch ? savedShownCables : NO_CABLES)
  }, [draft, savedPatchId, lastRead.epoch, epoch, savedShownCables])
  const shown = useRackMode({
    shownKey: `${presetId ?? ''}|${walkthroughId ?? ''}|${draftId ?? ''}`,
    patch: { isNew: desk.isNew, sandbox: sandbox.chosen, cableCount: cables.length, unsaved: dirty },
    viewOnly: practice === 'example' || practice === 'it-studio',
  })
  const viewing = shown.mode === 'view'
  const rights = editRights({
    draft, preset, inWalkthrough, practice, viewing, isAdmin, canWrite, patchesRead: snapshot !== null, loading,
  })
  const canBeginCable = rights.blockedReason === null
  // What a walk may hold, when this caller may write one: only an operator saves a patch that declares a walk.
  // Null leaves every walk as a card that shows what it declares.
  const walkVocabulary = rights.shapeLocked || !isAdmin || inWalkthrough ? null : snapshot?.walkVocabulary ?? null
  const peerEnabledPatches = useMemo(
    () => (draftId !== null && draftEnabled ? patches.filter((p) => p.enabled && p.id !== draftId) : NO_PATCHES),
    [draftId, draftEnabled, patches],
  )
  const unsavedCableIds = useMemo<ReadonlySet<string>>(() => {
    if (draft === null) return new Set()
    const stored = desk.isNew ? undefined : patches.find((p) => p.id === draft.id)
    const saved = new Set((preset?.patch ?? stored)?.cables.map(cableSignature))
    return new Set(draft.cables.filter((c) => !saved.has(cableSignature(c))).map((c) => c.id))
  }, [draft, preset, patches, desk.isNew])
  const groupNameById = useMemo(() => groupNames(groups), [groups])
  const utilById = useMemo(() => new Map(utilities.map((u) => [u.id, u])), [utilities])

  const goalPhases = useMemo(() => new Map(goals.map((g) => [g.id, g.phase])), [goals])
  const goalTitleById = useMemo(() => new Map(goals.map((g) => [g.id, g.title])), [goals])
  const linkedGoalIds = snapshot?.goalThroughput.linkedGoalIds ?? NO_NAMES
  const goalFilterIds = useMemo(() => [...new Set([
    ...(preset === null ? linkedGoalIds : NO_NAMES),
    ...groups.flatMap((g) => g.goals),
    ...goals.map((g) => g.id),
  ])].sort(), [preset, linkedGoalIds, groups, goals])
  const gateChoices = { groups, goalFilterIds, goalTitleById }
  // A group a preset preview or a walkthrough draws but the server does not have has no members, so "has an
  // idle member" has no answer for it. Leaving it out of the context makes its gates read as unknown, not closed.
  const gateContext = useMemo<GateEvalContext>(
    () => ({
      groups: previewOnlyGroupIds === undefined ? groups : groups.filter((g) => !previewOnlyGroupIds.has(g.id)),
      goalPhases,
    }),
    [groups, goalPhases, previewOnlyGroupIds],
  )
  const goalScope = useMemo(
    () => filterPatchByGoal(draft === null ? null : { ...draft, cables }, groups, view.focusedGoalId),
    [draft, cables, groups, view.focusedGoalId],
  )
  const { visibleCables } = goalScope
  const flowChips = useMemo(
    () => buildFlowSummaryChips(visibleCables, groups, utilities),
    [visibleCables, groups, utilities],
  )

  /* ── Which modules the shelves hold ── */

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
  const moduleItems = useMemo(() => moduleListItems(wiredModuleKeys, groupNameById), [wiredModuleKeys, groupNameById])
  const highlight = useCableHighlight({ focus, chips: flowChips, cables, goalScope, hiddenModules })
  const wiredJacks = useMemo(() => new Set(cables.flatMap((c) => [c.fromJack, c.toJack])), [cables])
  const workspaceKeeperNames = useMemo(
    () => workspaceKeepers(snapshot, props.keeperNames ?? NO_NAMES, liveGroups),
    [snapshot, props.keeperNames, liveGroups],
  )
  const wizardGroups = useMemo(() => liveGroups.map((g) => ({ id: g.id, name: g.name })), [liveGroups])
  // The server moves a Keeper between groups by writing its profile file, so
  // only a Keeper that has one can be put in a group. `null` when the snapshot
  // does not say which Keepers have one: the server then answers for each.
  const keepersWithProfile = useMemo(
    () => (snapshot?.configuredKeeperNames === undefined ? null : new Set(snapshot.configuredKeeperNames)),
    [snapshot?.configuredKeeperNames],
  )
  const canJoinGroup = (keeperName: string) => keepersWithProfile === null || keepersWithProfile.has(keeperName)
  // Only the empty hands-on lesson limits the palette. Worked examples use the
  // normal view shelf so every endpoint named by the server can be drawn.
  const shelf = useShelfModules({
    snapshot,
    draft,
    cables,
    wiredModuleKeys,
    hiddenModules,
    groups,
    keeperNames: workspaceKeeperNames,
    rackMode: shown.mode,
    category: view.category,
    toolFilter: view.toolFilter,
    walkthrough,
    handoffOnly: practice === 'course-1',
    writesWalks: walkVocabulary !== null,
    wiredAddonsOnly: preset !== null && armedOutJack === null,
  })

  /* ── Signals: previews, and the passes the server recorded ── */

  const lesson = useWalkthroughRun({ sandbox, desk, focus, menu, view, writes })
  const pointedTestId = lesson.progress?.targetTestId ?? null
  // Whether something rings each out jack, as the server answers it. A jack it does not offer stays unknown.
  // The saved patch on the rack answers for its own cables' jacks; a jack it does not name falls back on the snapshot.
  const producedByJack = useMemo(
    () => jackRingsFor(snapshot?.outJacks ?? [], savedShownCables),
    [snapshot?.outJacks, savedShownCables],
  )
  const silentJacks = useMemo(
    () => new Set([...producedByJack].filter(([, rings]) => !rings).map(([jack]) => jack)),
    [producedByJack],
  )
  const preview = useSignalPreview({
    epoch, practice, presetId, walkthroughId, patchId: draftId, cables: visibleCables, mountedRef,
  })
  const observedPatch = practice === null && savedShownPatch?.enabled && draftEnabled
    && lastRead.epoch === epoch && loadError === null
    ? lastRead.patches?.find((patch) => patch.id === savedPatchId) ?? null : null
  const activity = useCableActivity(observedPatch, visibleCables, epoch, preview.wave)
  // Only the last read says who works now, so a rack that lost the server lights no cable.
  const workByCable = useMemo(() => {
    const said = new Map<string, string>()
    if (observedPatch === null) return said
    for (const cable of cables) {
      const work = formatCableWorkKo(cable, nowSec)
      if (work !== null) said.set(cable.id, work)
    }
    return said
  }, [observedPatch, cables, nowSec])
  const requestPreview = useRequestPreview({
    preview,
    patchId: draftId,
    cables: visibleCables,
    utilities,
    gateContext,
    silentJacks,
    progress: lesson.progress,
    onPulsed: sandbox.setPulsedCableIds,
  })
  const previewJack = useCallback((fromJack: string) => requestPreview({ kind: 'jack', fromJack }), [requestPreview])
  const exampleStarted = useRef(false)
  useEffect(() => {
    if (practice !== 'example' || chassisEl === null || exampleStarted.current) return
    exampleStarted.current = true
    previewJack(HANDOFF_SOURCE)
  }, [practice, chassisEl, previewJack])

  /* ── What the reader can do to the patch, the groups and a preset ── */

  const presetApplication = usePresetApplication({
    sheet: presetSheet,
    store,
    desk,
    sandbox,
    writes,
    sync,
    transport,
    mountedRef,
    epoch,
    isAdmin,
    canWrite,
    keeperNames: workspaceKeeperNames,
    personalKeepers: props.personalKeepers,
    canJoinGroup,
    takenPatchIds,
    exitPreset,
  })
  const saves = usePatchSaves({
    transport,
    mountedRef,
    latestRef,
    store,
    desk,
    focus,
    forms,
    writes,
    sync,
    exits,
    canChange: !rights.readOnly,
    inPreset: preset !== null,
    inWalkthrough,
    closePopover: menu.close,
    startNew: moves.startNew,
  })
  const saveThenMove = async (move: PendingMove) => {
    if (draft !== null && await saves.save(move)) moves.perform(move, [draft.id])
  }
  const groupChanges = groupWrites({ transport, mountedRef, store, writes, forms, isAdmin, viewing, groupNameById })
  const modules = moduleEdits({
    draft,
    cables,
    focus,
    locked: rights.shapeLocked,
    writesWalks: walkVocabulary !== null,
    edit,
    closeWalkForm: forms.closeWalk,
  })
  const connection = useCableConnection({
    desk,
    focus,
    forms,
    preview,
    cables,
    utilities,
    gateContext,
    isAdmin,
    peerEnabledPatches,
    takenPatchIds,
    producedByJack,
    blockedReason: rights.blockedReason,
    groupNameById,
    utilById,
    chassisEl,
    edit,
    startNew: moves.startNew,
    closePopover: menu.close,
    onRefused: setNotice,
  })
  const wizard = useWizardWiring({
    rack: {
      snapshot,
      loading,
      loadError,
      draft,
      dirty,
      isNew: desk.isNew,
      saving,
      hasFormInput: forms.hasInput,
      cables,
      utilities,
      gateContext,
      peerEnabledPatches,
      takenPatchIds,
      isAdmin,
      inSandbox: preset !== null || inWalkthrough,
      writable: canMutateWebhooks && !rights.operatorOnly,
    },
    transport,
    mountedRef,
    store,
    desk,
    focus,
    writes,
    sync,
    exits,
    preview,
    edit,
  })
  const identity = useMemo(() => (draft !== null ? resolvePatchIdentity(draft) : null), [draft])
  const cover = useAiCover({
    draft,
    identity,
    canEdit: isAdmin && !rights.readOnly,
    inWalkthrough,
    available: Boolean(snapshot?.aiCoverAvailable),
    transport,
    mountedRef,
    currentPatchId: () => latestRef.current.draft?.id,
    onCover: (patchId, url) => edit((prev) => (prev.id === patchId ? { ...prev, cover: url } : prev)),
  })

  /** 보기 puts down what only 편집 can finish: a cable in hand, an open builder, a pending delete. */
  const switchMode = (next: RackMode) => {
    if (next === 'view') {
      dropCable()
      menu.close()
      desk.dropDelete()
      forms.putAwayNewGroup()
      forms.closeWalk()
    }
    shown.choose(next)
  }
  const showRackView = (next: RackView) => {
    // A cable held over the shelf has no socket to land on in the other views.
    if (next !== 'shelf') dropCable()
    // The picture marks no cable, so a cable picked elsewhere is put down.
    if (next === 'diagram') focus.deselectCable()
    setRackView(next)
  }
  const applyRename = () => {
    const { rename } = forms
    if (rename === null) return
    if (draft?.id !== rename.patchId) {
      setNotice('이름을 바꾸던 패치가 사라졌습니다. 입력을 복사하고 취소해 주세요.')
      return
    }
    const name = rename.name.trim()
    if (name === '') {
      setNotice('패치 이름을 적어 주세요')
      return
    }
    edit((prev) => ({ ...prev, name, description: rename.description.trim() }))
    forms.closeRename()
  }
  // Hiding a module takes away what the reader had open in it: a member's card under a hidden group, and the
  // selected cable when one of its ends is hidden. Left set, they would come back unseen with the module.
  const setModuleHidden = (patchId: string, moduleKey: string, hidden: boolean) => {
    hiddenModulesByPatch.value = withModuleHidden(hiddenModulesByPatch.peek(), patchId, wiredModuleKeys, moduleKey, hidden)
    if (!hidden) return
    const group = groups.find((g) => groupKey(g.id) === moduleKey)
    if (group !== undefined && group.members.some((m) => memberCardKey(group.id, m.name) === openKeeperKey)) {
      closeKeeperCard()
    }
    const selected = highlight.selectedCable
    if (selected !== null && [selected.fromJack, selected.toJack].some((jack) => extractJackModuleKey(jack) === moduleKey)) {
      focus.deselectCable()
    }
  }

  /* ── The cards of the shelves ── */

  // With no Keeper anywhere the rack reads one (a declaration, a group, a cable, the roster), the 개인 Keeper card
  // is not drawn, and the shelf offers a place to make the first one. A snapshot not read yet names no Keeper, so
  // the place waits for it. Making a Keeper writes the workspace's configuration: an operator who administers it.
  const firstKeeperSlot = isAdmin && !viewing
    && (view.category === 'all' || view.category === 'groups')
    && snapshot !== null && !loading && shelf.directKeepers.length === 0
  const drawsKeepers = shelf.keepers.length > 0
  useEffect(() => {
    if (!focusKeepersCard || !drawsKeepers) return
    keepersTitleRef.current?.focus()
    setFocusKeepersCard(false)
  }, [focusKeepersCard, drawsKeepers])
  // A card stays open only while its chip is drawn: a member's while the shelves draw its group's card, a Keeper's
  // in no group while the 개인 Keeper card draws it on the shelves. When a refresh, a preview, a hidden module, the
  // category or the view drops the chip, the key is cleared here, so the card does not come back unseen and Esc
  // has no unseen state. The stages read their own layout, so on the stages every group's members and every
  // Keeper a cable names count as drawn (a member's own card there is its member's).
  // The flowchart draws no Keeper card.
  const drawnKeeperCards = (() => {
    switch (rackView) {
      case 'stage':
        return keeperCardKeys(groups, directKeeperNames(groups, draft?.cables ?? NO_CABLES))
      case 'shelf':
        return keeperCardKeys(shelf.groups, wiredKeeperNames(shelf.keepers))
      case 'diagram':
        return keeperCardKeys([], [])
    }
  })()
  if (openKeeperKey !== null && !drawnKeeperCards.has(openKeeperKey)) setOpenKeeperKey(null)

  const jacks: RackJacks = {
    armed: armedOutJack,
    wired: wiredJacks,
    reached: activity.reachedJacks,
    focused: highlight.jacks,
    producedByJack,
    silent: silentJacks,
    canBeginCable,
    pressPreviews: practice !== null && viewing,
    walkthroughTarget: pointedTestId,
    checkTarget: (toJack) => (armedOutJack === null ? null : connection.check(armedOutJack, toJack)),
    onPressOut: connection.drag.press,
    onClickOut: (jack, shiftKey) => {
      if (shiftKey) previewJack(jack)
      else if (armedOutJack === jack) dropCable()
      else connection.begin(jack)
    },
    onPulse: previewJack,
    onEnterIn: (jack) => { if (armedOutJack !== null) focus.setHoveredInJack(jack) },
    onLeaveIn: (jack) => { if (focus.hoveredInJack === jack) focus.setHoveredInJack(null) },
    onClickIn: (jack) => { if (armedOutJack !== null) connection.connect(armedOutJack, jack) },
  }
  const keeperCards: KeeperCards = {
    cardId: keeperCardId,
    openKey: openKeeperKey,
    keeperNow: props.keeperNow,
    turnsObservation: props.turnsObservation ?? null,
    inboundFor: (moduleKey) => inboundCablesTo(moduleKey, { draft, cables, groupNameById, utilById, nowSec }),
    // A popover is still an outside click for a Keeper chip, so it closes.
    onToggle: (key) => {
      menu.close()
      setOpenKeeperKey((open) => (open === key ? null : key))
    },
    onClose: closeKeeperCard,
  }
  const addonCardOf = (addon: PatchbayAddonPort) =>
    addonCard(addon, webhooks.byModule.get(addonKey(addon)) ?? null, cables, wiredJacks, view.expanded.has(addonKey(addon)))
  const groupCardOf = (group: PatchbayGroup) =>
    groupCard(group, roleByGroupId?.get(group.id), view.quorumOf(group.id), cables, wiredJacks)
  // The modules whose summary opens on hover, as the shelves draw them.
  const summaryModules = new Map<string, ModuleSummaryInput>(rackView !== 'shelf' ? [] : [
    ...[...shelf.topAddons, ...shelf.botAddons].map((addon) => {
      const card = addonCardOf(addon)
      return [card.key, addonSummary(addon, card)] as const
    }),
    ...shelf.groups.map((group) => {
      const card = groupCardOf(group)
      return [card.key, groupSummary(group, card)] as const
    }),
  ])
  const changesGroups = isAdmin && !viewing && preset === null && !inWalkthrough
  // Only a stored group takes members: a preset preview and a walkthrough show groups that are not there yet.
  const changesGroup = (group: PatchbayGroup) => changesGroups && liveGroups.some((g) => g.id === group.id)
  const qualificationOf = (required: readonly string[], name: string) => memberQualification(required, identityRead, name)
  const walkFormShown = walkVocabulary !== null && walkFormOpen
  const canWireChannels = canBeginCable && !inWalkthrough && (isAdmin || draft?.owned === true)
  const shelfCommon = {
    modules: shelf,
    jacks,
    view,
    viewing,
    cables,
    isDimmed: highlight.isDimmed,
    reached: activity.reachedModules,
    summaryTriggerFor: moduleSummary.triggerProps,
    addons: {
      cardOf: addonCardOf,
      // A saved cable can point at a removed installation or at a previous run.
      installedOf: (addon: PatchbayAddonPort) => (onLivePatch
        ? snapshot?.availableAddons.find((item) => item.runId === addon.runId && item.installationId === addon.installationId)
        : undefined) ?? null,
      isAdmin,
      webhookControls: canMutateWebhooks
        ? { poke, onManage: (installationId: string) => webhooks.openDrawer(installationId, 'webhooks') }
        : null,
    },
    goalTitleById,
  }
  const topShelf: TopShelfProps = {
    ...shelfCommon,
    walks: {
      all: draft?.walks ?? [],
      vocabulary: walkVocabulary,
      formFor: walkFormShown ? forms.walkFor : null,
      // An operator who edits always has a place on the shelf to start a walk, as the empty 제어 모듈 card shows where a
      // control goes. It stays after the first walk: a channel answer may use another walk for review.
      // With no operator Keeper to borrow, no walk can be made, so the place is not offered.
      offersNew: walkVocabulary !== null && walkVocabulary.hostKeepers.length > 0
        && draft !== null && !viewing && !walkFormShown,
      refusedFor: (walkId) => [...new Set(saves.walkRefusals.flatMap((refusal) =>
        refusal.about.kind === 'walk' && refusal.about.walk === walkId ? [refusal.law] : []))],
      onOpenForm: () => forms.openWalk(draftId),
      onCloseForm: forms.closeWalk,
      onCreate: modules.addWalk,
      onChange: modules.changeWalk,
      onRemove: modules.removeWalk,
    },
    controls: {
      showsEmpty: practice === null && !viewing,
      gateContext,
      groupNameById,
      utilById,
      gateChoices: rights.shapeLocked ? null : gateChoices,
      blocked: preview.blockedUtilities,
      onGate: modules.setControlGate,
      onRemove: modules.removeControl,
    },
    faultsOf: practice === null ? snapshot : null,
  }
  const bottomShelf: BottomShelfProps = {
    ...shelfCommon,
    nowSec,
    groups: {
      cardOf: groupCardOf,
      qualificationOf,
      saving,
      seatsOf: (group) => (transport.setKeeperGroup !== undefined && changesGroup(group)
        ? groupSeats(group, liveGroups, workspaceKeeperNames, canJoinGroup, qualificationOf)
        : null),
      onMoveKeeper: (keeperName, groupId) => void groupChanges.moveKeeper(keeperName, groupId),
      onDelete: changesGroups ? (groupId) => void groupChanges.remove(groupId) : null,
      // Stopping a run is the operator's, on a stored group, like moving its members.
      cancelCheckRunOf: (group) => (changesGroup(group) ? transport.cancelCheckRun ?? null : null),
      stepsQuorum: !rights.shapeLocked,
    },
    allGroups: groups,
    keeperCards: {
      ...keeperCards,
      onToggle: (key) => {
        moduleSummary.dismiss()
        keeperCards.onToggle(key)
      },
    },
    channelWiring: !canWireChannels ? 'none' : isAdmin ? 'operator' : 'owner',
    keepersTitleRef,
    onCreateFirstKeeper: firstKeeperSlot ? () => forms.setCreatingKeeper(true) : null,
  }

  /* ── The header, and what the address says ── */

  const showAdd = (canWrite || inWalkthrough) && !viewing
  const showModules = viewing && rackView === 'shelf' && savedPatchId !== null && moduleItems.length > 0
  // A live snapshot can remove a trigger while its popup owns focus.
  // Release Escape to the rack without stealing focus from another control.
  const openMenu = menu.name
  const closeMenu = menu.close
  const triggerGone = (openMenu === 'modules' && !showModules)
    || (openMenu === 'head' && draft === null)
    || (openMenu === 'add' && !showAdd)
  useLayoutEffect(() => {
    if (!triggerGone) return
    closeMenu()
    if (document.activeElement === document.body) fullscreenButtonRef.current?.focus()
  }, [triggerGone, closeMenu])

  // The address names the saved patch the rack shows, so back, a reload and a copied link return to it.
  // The browser history is outside the rack, so an effect keeps it in step once the patches are read.
  const shownSavedPatchId = !sandbox.chosen && !desk.isNew && patches.some((p) => p.id === desk.patchId)
    ? desk.patchId
    : null
  const patchesRead = snapshot !== null
  const onShownPatchChangeRef = useRef(props.onShownPatchChange)
  onShownPatchChangeRef.current = props.onShownPatchChange
  useEffect(() => {
    if (patchesRead) onShownPatchChangeRef.current?.(shownSavedPatchId)
  }, [patchesRead, shownSavedPatchId])

  // Each cable's state as the overlay draws it. The chips name it, the 상태 sentence and the head tile count it.
  const cableStates = useMemo(
    () => drawnCableStates(cables, { utilities, gateContext, nowSec, producedByJack }, activity.observedIds),
    [cables, utilities, gateContext, nowSec, producedByJack, activity.observedIds],
  )
  // Each other saved patch's state, said in the patch list the way the 상태 row says it for the open one.
  const outJacks = snapshot?.outJacks
  const statusByPatch = useMemo(
    () => patchListLines({ patches, outJacks: outJacks ?? [], groups: liveGroups }, goalPhases, nowSec),
    [patches, outJacks, liveGroups, goalPhases, nowSec],
  )
  // What the patch is doing, in words, from the states the cables are drawn in, a new dispatch included.
  const statusInput = draft === null
    ? null
    : { enabled: draft.enabled, cables, states: cableStates, utilities, groupNameById, nowSec }
  const patchStatus = statusInput === null ? null : readPatchStatus(statusInput)
  // The document on the rack is one the server has not laid out.
  const edited = dirty && draft !== desk.laidOutRef.current
  // The loop the server named for the document on the rack. An edit made on this screen is a document the server
  // has not answered for, so the shelf says nothing of it until a save does. The stage view asks the server about
  // each edit and shows the loop of what it draws.
  const shelfLoop = rackView === 'shelf' && !edited ? loopOf(draft) : null

  const practiceBar = practice === null ? null : html`
    <${PatchbayPracticeBar}
      practice=${practice}
      cableCount=${cables.length}
      ready=${snapshot !== null && draft !== null}
      lessonCard=${practice === 'it-studio' ? preset : null}
    />
  `
  if (practice !== null && (snapshot === null || draft === null)) {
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

  // The save button sits in 편집, and in 상태 while 보기 holds edits not saved yet.
  const saveButton = draft !== null && html`
    <${SaveButton}
      dirty=${dirty}
      saving=${saving}
      disabled=${inWalkthrough || preset !== null || rights.readOnly || saving || (!dirty && !desk.isNew)}
      note=${inWalkthrough
        ? '연습 모드에서는 서버에 저장되지 않습니다. 완료 후 연습 패치 남기기를 누르세요.'
        : preset !== null
          ? '미리보기는 「이 프리셋 적용」으로 저장합니다. 필요한 그룹을 같이 만듭니다.'
          : undefined}
      onSave=${() => void saves.save()}
    />
  `

  const header = html`
    <header className="pb-header" data-testid="patchbay-efficiency-strip">
      <div className="pb-header-state" role="group" aria-label="상태" data-testid="pb-bar-state">
        <div className="pb-header-line">
          ${draft !== null && identity !== null && html`
            <${LaneHeadMenu}
              menu=${menu}
              patch=${draft}
              identity=${identity}
              status=${patchStatus}
              readOnly=${rights.readOnly}
              isAdmin=${isAdmin}
              cover=${cover}
              onChange=${(fields: Partial<PatchbayPatch>) => edit((prev) => ({ ...prev, ...fields }))}
            />
          `}
          <${PatchPicker}
            pickerRef=${patchPickerRef}
            patches=${patches}
            draft=${draft}
            isNew=${desk.isNew}
            selectedId=${desk.patchId}
            preset=${preset}
            statusById=${statusByPatch}
            saving=${saving}
            onSelect=${moves.select}
          />
          ${canWrite && !inWalkthrough && html`
            <button
              type="button"
              className="pb-btn"
              data-testid="patchbay-new-patch-btn"
              disabled=${saving}
              onClick=${() => {
                menu.close()
                if (forms.keepBeforeMove()) return
                exits.putAwayBars()
                const suggestion = nextUniqueSlug('patch', takenPatchIds)
                forms.setNewPatch({ suggestion, slug: suggestion })
              }}
            >
              + 새 패치
            </button>
          `}
          ${patchStatus !== null && html`
            <${PatchStatusLine}
              status=${patchStatus}
              locked=${rights.readOnly || saving}
              onTogglePower=${() => edit((prev) => ({ ...prev, enabled: !prev.enabled }))}
              observed=${activity.observedIds.size > 0}
              previewing=${preview.wave !== null}
            />
          `}
          ${editsOnRack && html`
            <span className="pb-unsaved-tag" data-testid="patchbay-unsaved-tag" role="status">저장 안 한 변경</span>
          `}
          ${viewing && editsOnRack && saveButton}
          ${rights.operatorOnly && html`
            <span
              className="pb-lock-tag"
              data-testid="patchbay-lock-badge"
              title="운영자만 편집·저장할 수 있는 패치입니다"
            >
              운영자 전용
            </span>
          `}
        </div>
        ${draft !== null && draft.description.trim() !== '' && html`
          <p className="pb-patch-desc" data-testid="patchbay-description">${draft.description}</p>
        `}
      </div>
      <div className="pb-header-tools">
        <div className="pb-tool-group" role="group" aria-label="설정" data-testid="pb-group-settings">
          ${draft !== null && html`
            <button
              type="button"
              className="pb-btn pb-btn--quiet"
              data-testid="patchbay-rename-btn"
              disabled=${rights.readOnly || saving || preset !== null || inWalkthrough}
              title="패치 이름과 설명을 바꿉니다"
              onClick=${() => {
                if (forms.keepBeforeMove()) return
                exits.putAwayBars()
                forms.openRename(draft)
              }}
            >
              이름
            </button>
          `}
          <${PresetMenu}
            menu=${menu}
            snapshot=${snapshot}
            loadError=${loadError}
            presets=${sandbox.presets}
            activePresetId=${presetId}
            takenPatchIds=${takenPatchIds}
            canWrite=${canWrite}
            saving=${saving}
            onOpenTemplate=${moves.openTemplate}
            onTogglePreset=${moves.togglePreset}
          />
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
          <${WalkthroughMenu}
            menu=${menu}
            activeId=${walkthroughId}
            saving=${saving}
            onStart=${moves.startWalkthrough}
          />
        </div>
        <div className="pb-tool-group" role="group" aria-label="편집" data-testid="pb-group-edit">
          ${draft !== null && html`
            <${ModeButton} mode=${shown.mode} inWalkthrough=${inWalkthrough} onSwitch=${switchMode} />
          `}
          ${showAdd && html`
            <${AddMenu}
              menu=${menu}
              readOnly=${rights.readOnly}
              pointedAt=${pointedTestId === 'pb-add-menu-btn'}
              onAddControl=${modules.addControl}
              onAddWalk=${walkVocabulary !== null && draft !== null
                ? () => {
                    // A walk is written on the shelf, so the form opens there from the other two views as well.
                    setRackView('shelf')
                    forms.openWalk(draft.id)
                  }
                : null}
              onAddGroup=${isAdmin && !inWalkthrough
                ? () => {
                    if (forms.keepBeforeMove()) return
                    exits.putAwayBars()
                    forms.openNewGroup()
                  }
                : null}
              holdsGroupDraft=${forms.holdsGroupDraft}
            />
          `}
          ${editsOnRack && html`
            <button
              type="button"
              className="pb-btn pb-btn--quiet"
              data-testid="patchbay-revert-btn"
              disabled=${saving}
              title="변경을 버리기 전에 초안을 복사할 수 있습니다"
              onClick=${() => exits.ask({ kind: 'revert' })}
            >
              변경 버리기
            </button>
          `}
          ${!viewing && saveButton}
          ${!viewing && !rights.readOnly && preset === null && !inWalkthrough && html`
            <${DeleteButtons}
              confirming=${desk.confirmsDelete}
              saving=${saving}
              onPress=${() => void saves.remove()}
              onCancel=${desk.dropDelete}
            />
          `}
        </div>
        <div className="pb-tool-group pb-tool-group--view" role="group" aria-label="보기" data-testid="pb-group-view">
          <${FilterMenu} menu=${menu} view=${view} goalIds=${goalFilterIds} goalTitleById=${goalTitleById} />
          ${showModules && html`
            <${ModulesMenu}
              menu=${menu}
              items=${moduleItems}
              hidden=${hiddenModules}
              hiddenCount=${[...hiddenModules].filter((key) => wiredModuleKeys.has(key)).length}
              onSetHidden=${(moduleKey: string, hidden: boolean) => setModuleHidden(savedPatchId, moduleKey, hidden)}
              onShowAll=${() => { hiddenModulesByPatch.value = withoutPatch(hiddenModulesByPatch.peek(), savedPatchId) }}
            />
          `}
          ${draft !== null && html`<${RackViewButtons} view=${rackView} onShow=${showRackView} />`}
          ${canMutateWebhooks && html`<${WebhooksButton} webhooks=${webhooks} />`}
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet pb-fullscreen-btn"
            ref=${fullscreenButtonRef}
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
  `

  // The second bar: a form being filled in, the cable in hand, the picked cable, or what the patch does.
  const secondBar = () => {
    const { rename, newPatch, newGroup, inputRef } = forms
    if (rename !== null) {
      return html`
        <${RenameBar}
          inputRef=${inputRef}
          form=${rename}
          onName=${(name: string) => forms.typeRename({ name })}
          onDescription=${(description: string) => forms.typeRename({ description })}
          onSubmit=${applyRename}
          onCancel=${forms.closeRename}
        />
      `
    }
    if (newPatch !== null) {
      return html`
        <${NewPatchBar}
          inputRef=${inputRef}
          slug=${newPatch.slug}
          onSlug=${(slug: string) => forms.setNewPatch({ ...newPatch, slug })}
          onSubmit=${moves.createFromForm}
          onCancel=${() => forms.setNewPatch(null)}
        />
      `
    }
    if (newGroup !== null && isAdmin) {
      return html`
        <${NewGroupBar}
          inputRef=${inputRef}
          fields=${newGroup}
          saving=${saving}
          onFields=${forms.typeNewGroup}
          onSubmit=${() => void groupChanges.create()}
          onCancel=${forms.closeNewGroup}
        />
      `
    }
    if (armedOutJack !== null) {
      return html`
        <${ArmedBar}
          from=${shortJackLabel(armedOutJack, groupNameById, utilById)}
          to=${focus.hoveredInJack === null ? null : shortJackLabel(focus.hoveredInJack, groupNameById, utilById)}
          onPreview=${() => previewJack(armedOutJack)}
          onDrop=${dropCable}
        />
      `
    }
    const { selectedCable, inspectedCable } = highlight
    if (selectedCable !== null) {
      const savedCable = savedShownCables.find((c) => c.id === selectedCable.id)
      return html`
        <${CableStrip}
          cable=${selectedCable}
          locked=${rights.shapeLocked}
          walks=${draft?.walks ?? []}
          tools=${shelf.allTools}
          writers=${snapshot?.outsideTextPolicy?.writers ?? NO_NAMES}
          gateChoices=${gateChoices}
          groupNameById=${groupNameById}
          utilById=${utilById}
          nowSec=${nowSec}
          passages=${savedPatchId !== null && savedCable !== undefined && transport.cablePassages !== undefined
            ? {
                patchId: savedPatchId,
                cable: savedCable,
                oldestAt: snapshot?.passageOldestAt ?? null,
                unreadableLines: snapshot?.passageUnreadableLines ?? null,
                read: transport.cablePassages,
              }
            : null}
          walkthroughTarget=${pointedTestId}
          onChange=${modules.changePickedCable}
          onPreview=${() => requestPreview({ kind: 'cable', cableId: selectedCable.id })}
          onUnplug=${modules.unplugPickedCable}
          onClose=${() => selectCable(null)}
        />
      `
    }
    return html`
      <${FlowBar}
        chips=${flowChips}
        cables=${cables}
        states=${cableStates}
        status=${statusInput}
        nowSec=${nowSec}
        focus=${focus}
        showsAll=${showAllFlows}
        onShowAll=${setShowAllFlows}
        record=${inspectedCable !== null ? formatCableRecordKo(inspectedCable, nowSec) : null}
        preset=${preset !== null && practice === null
          ? {
              saving,
              applyRef: applyPresetRef,
              onApply: canWrite && !viewing ? () => { if (!saving) presetSheet.open() } : null,
              onExit: exitPreset,
            }
          : null}
      />
    `
  }

  return html`
    <section
      className="pb-root"
      data-testid="patchbay-rack-root"
      data-fullscreen=${fullscreen ? 'true' : 'false'}
      aria-label="패치베이"
      onClick=${menu.close}
    >
      ${practiceBar ?? header}

      ${secondBar()}

      ${canMutateWebhooks && html`
        <${PatchbayWebhooksDrawer}
          open=${webhooks.drawer.open}
          initialTab=${webhooks.drawer.tab}
          initialChoiceId=${webhooks.drawer.choiceId}
          tabRequestSeq=${webhooks.drawer.requestSeq}
          declarations=${webhooks.inventory.declarations}
          inventoryRead=${webhooks.inventory}
          loading=${webhooks.loading}
          error=${webhooks.error}
          selectedInstallationId=${webhooks.drawer.target}
          preferredKeeper=${webhooks.drawer.keeper}
          keepers=${workspaceKeeperNames}
          groups=${wizardGroups}
          wirePatch=${wizard.target}
          onSelectInstallation=${webhooks.selectInstallation}
          onWireCable=${wizard.wire}
          onSaveDraftPatch=${(target: WizardPatchActionTarget) => wizard.finalize('save_draft', target)}
          onActivatePatch=${(target: WizardPatchActionTarget) => wizard.finalize('activate', target)}
          onClose=${webhooks.closeDrawer}
          onRefreshAll=${() => {
            const readId = webhooks.refresh()
            sync.readNow()
            return readId
          }}
        />
      `}

      ${pendingMove !== null && editsOnRack && html`
        <${UnsavedAsk}
          move=${pendingMove}
          patch=${draft}
          canSave=${!rights.readOnly}
          saving=${saving}
          onSave=${() => void saveThenMove(pendingMove)}
          onDiscard=${() => moves.perform(pendingMove, [])}
          onCancel=${dropMove}
        />
      `}

      ${(loadError !== null || writes.notice !== null) && !presetSheet.opened && html`
        <div className="pb-alert" role="alert" data-testid="patchbay-error">
          <span>${writes.notice ?? loadError}</span>
          ${writes.notice !== null && html`
            <button type="button" className="pb-icon-x" aria-label="닫기" onClick=${() => setNotice(null)}>×</button>
          `}
        </div>
      `}

      ${shelfLoop !== null && draft !== null && html`
        <${LoopNotice} patch=${draft} steps=${shelfLoop} groupNameById=${groupNameById} />
      `}

      ${!inWalkthrough && draft && snapshot?.outsideTextPolicy && html`
        <${ApprovalRules}
          key=${draft.id}
          rules=${draft.outsideText ?? []}
          policy=${snapshot.outsideTextPolicy}
          keepers=${snapshot.configuredKeeperNames ?? []}
          enabled=${draft.enabled}
          editable=${isAdmin && !rights.shapeLocked && !draft.owned}
          onChange=${(outsideText: PatchbayPatch['outsideText']) =>
            edit((prev) => ({
              ...prev, outsideText,
              clearedOutsideText: preset === null && outsideText?.length === 0 && (prev.outsideText?.length ?? 0) > 0,
            }))}
        />
      `}

      ${showToml && draft !== null && html`
        <pre className="pb-toml-drawer mono" data-testid="patchbay-toml-preview">${renderPatchToml(draft)}</pre>
      `}

      ${sheetPreset !== null && presetApplication.plan !== null && html`
        <${PresetSheet}
          preset=${sheetPreset}
          sheet=${presetSheet}
          plan=${presetApplication.plan}
          application=${presetApplication}
          saving=${saving}
          isAdmin=${isAdmin}
          draftEdited=${edited}
          viewDraft=${transport.viewDraft}
          groupNameById=${groupNameById}
          qualificationOf=${qualificationOf}
          focusAfter=${() => applyPresetRef.current ?? patchPickerRef.current}
        />
      `}

      ${walkthrough !== null && lesson.progress !== null && html`
        <${WalkthroughCoach}
          track=${walkthrough}
          progress=${lesson.progress}
          practice=${practice}
          isAdmin=${isAdmin}
          canWrite=${canWrite}
          missingGroupIds=${missingGroupIds}
          onReplay=${() => previewJack(HANDOFF_SOURCE)}
          onRunStep=${() => lesson.runStep(requestPreview)}
          onKeep=${() => { if (canWrite && draft !== null) moves.keepLesson(draft) }}
          onExit=${exitWalkthrough}
        />
      `}

      ${rackView === 'stage' && html`
        <${PatchbayStageView}
          patch=${draft}
          edited=${edited}
          viewDraft=${transport.viewDraft}
          groupNameById=${groupNameById}
          selectedCableId=${selectedCableId}
          hoveredCableId=${focus.hoveredCableId}
          onHoverCable=${focus.setHoveredCableId}
          activity=${activity}
          workByCable=${workByCable}
          onOpenTriggerWizard=${canMutateWebhooks
            ? () => webhooks.openDrawer(webhooks.drawer.target ?? undefined, 'wizard')
            : undefined}
          dock=${transport.dock}
          dockTargets=${transport.dockTargets}
          roster=${stageRosterOf(groups, draft?.cables ?? NO_CABLES, keeperCards)}
          fusionAvailable=${isAdmin && snapshot?.outJacks.some(({ jack }) => parseOutJack(jack)?.owner.kind === 'fusion')}
          reseat=${transport.reseat}
          seatOccupants=${seatOccupantsOf(groups, keepersWithProfile, groupNameById)}
          webhookByAddress=${webhooks.byModule}
          onOpenWebhookDrawer=${canMutateWebhooks
            ? (installationId: string) => webhooks.openDrawer(installationId, 'webhooks')
            : undefined}
          onPokeWebhook=${canMutateWebhooks ? poke.press : undefined}
          pokingWebhookKey=${poke.busyKey}
          armedPokeWebhookKey=${poke.armedKey}
          onPokeWebhookBlur=${poke.disarm}
          connectBlockedReason=${rights.blockedReason
            ?? (preset !== null
              ? '프리셋 미리보기에서는 선반에서 잇습니다.'
              : inWalkthrough
                ? '따라해보기에서는 선반에서 잇습니다.'
                : null)}
          onDocked=${(patch: PatchbayPatch, what: string) => {
            if (draft?.id !== patch.id) return
            const next = clonePatch({
              ...patch, revision: draft.revision, editBase: draft.editBase, clearedOutsideText: draft.clearedOutsideText,
            })
            desk.laidOutRef.current = next
            desk.replace(next)
            focus.deselectCable()
            setNotice(null)
            pushShellToast(`${what}. 저장 버튼으로 반영할 수 있습니다.`, 'success')
          }}
          onSelectCable=${(id: string) => {
            menu.close()
            focus.toggleCable(id)
          }}
        />
      `}
      ${rackView === 'diagram' && html`
        <${RackDiagram}
          patch=${draft}
          edited=${edited}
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
        onPointerMove=${(e: ReactPointerEvent<HTMLDivElement>) => {
          if (armedOutJack !== null) connection.trackPointer(e.clientX, e.clientY)
        }}
        onClickCapture=${(e: ReactMouseEvent<HTMLDivElement>) => {
          if (connection.drag.isClickAfterDrag()) e.stopPropagation()
        }}
        onClick=${() => {
          menu.close()
          if (armedOutJack !== null) dropCable()
          else if (selectedCableId !== null || focus.pinnedFlowId !== null) selectCable(null)
          desk.dropDelete()
        }}
      >
        <${TopShelf} ...${topShelf} />

        <div className="pb-corridor" data-pb-corridor="true" aria-hidden="true">
          ${visibleCables.length === 0 && html`
            <span className="pb-corridor-hint" data-testid="pb-corridor-hint">
              ${rights.blockedReason ?? '내보냄(↑) 잭에서 받음(↓) 잭으로 끌어다 놓거나, 차례로 눌러 연결하세요'}
            </span>
          `}
        </div>

        <${BottomShelf} ...${bottomShelf} />

        <${PatchbayCablesSvg}
          chassisEl=${chassisEl}
          cables=${visibleCables}
          utilities=${utilities}
          groupNameById=${groupNameById}
          gateContext=${gateContext}
          producedByJack=${producedByJack}
          nowSec=${nowSec}
          selectedCableId=${selectedCableId}
          hoveredCableId=${focus.hoveredCableId}
          focusedCableIds=${highlight.cableIds}
          unsavedCableIds=${unsavedCableIds}
          ghostWire=${connection.ghostWire}
          activity=${activity}
          workByCable=${workByCable}
          layoutSignature=${layoutSignature({
            mode: shown.mode,
            wiredJacks,
            shelf,
            presetId,
            draft,
            view,
            showsAllFlows: showAllFlows,
            armedOutJack,
            selectedCableId,
            groups,
          })}
          onSelectCable=${(id: string) => {
            menu.close()
            focus.disarm()
            focus.toggleCable(id)
          }}
          onHoverCable=${focus.setHoveredCableId}
        />
      </div>
      `}
      ${forms.creatingKeeper && html`
        <${Suspense} fallback=${null}>
          <${LazyCreateKeeperModal}
            onClose=${() => forms.setCreatingKeeper(false)}
            onCreated=${() => {
              forms.setCreatingKeeper(false)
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
