/**
 * Native MASC Modular Workflow Patchbay (`Lanes -> 패치베이`, v5).
 *
 * - The deck holds both the editable wiring and the shared approval circuit.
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
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type PointerEvent as ReactPointerEvent,
} from 'react'
import { authSession, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { canRestoreFocus } from '../../lib/focus-scope'
import { html } from '../../lib/html'
import { settingsPagePath } from '../settings/settings-page-titles'
import { createPreloadableLazy } from '../../lib/lazy-component'
import type { PatchbayPractice, PatchbayTriggersRequest } from '../../routes/paths'
import { ShellPart } from '../../shell/shell-part'
import { pushShellToast } from '../../shell/shell-state'
import { isSignedInAccountMember } from '../keepers/keeper-access'
import { readKeeperIdentityConnections, useKeeperIdentityConnections } from '../keepers/keeper-identity-connections'
import type { KeeperTurnsObservation } from '../keepers/turn-elapsed'
import type { WebhookDeclarationInventory } from '../runtime/addon-webhooks'
import { resolvePatchIdentity } from './lane-identity'
import type { LanesGoal } from './lanes-model'
import { addonCard, addonSummary } from './patchbay-addon-strip'
import { useAiCover } from './patchbay-ai-cover'
import { ApprovalRules, useApprovalEntry } from './patchbay-approval-rules'
import type { InspectSavedScope } from './patchbay-saved-approvals'
import { PatchbayApprovalRoute, savedApprovalPath } from './patchbay-approval-route'
import { signalReader } from '../../patchbay/patchbay-output-fields'
import { useCableConnection } from './patchbay-cable-connection'
import { useCableFocus } from './patchbay-cable-focus'
import { useCableHighlight } from './patchbay-cable-highlight'
import { CableStrip, SavedCableLog } from './patchbay-cable-strip'
import { RunGuide } from '../../components/patchbay/patchbay-run-order'
import { PatchbayCablesSvg } from './patchbay-cables-svg'
import { connectionsInCategory } from './patchbay-connected-layout'
import { RackShelf, type WiringOverlay } from './patchbay-connected-shelf'
import { WirePicker } from './patchbay-wire-picker'
import { useCanvasPoke } from './patchbay-canvas-poke'
import { RackDiagram } from './patchbay-diagram-view'
import { currentPatchEdit, editRights, storedTarget } from './patchbay-edit-rights'
import { ArmedBar, FlowBar } from './patchbay-flow-bar'
import { FormBar } from './patchbay-form-bars'
import { useGoalContext } from './patchbay-goal-context'
import { memberQualification } from './patchbay-group-qualification'
import { groupWrites } from './patchbay-group-writes'
import { guestsLostWarning } from './patchbay-guest-path'
import type { SaveButtonProps } from './patchbay-header-buttons'
import { moduleListItems, useHiddenShelf } from './patchbay-hidden-modules'
import type { RackJacks } from './patchbay-jack-bay'
import type { KeeperNowIndex } from './patchbay-keeper-card'
import {
  drawnKeeperCards,
  inboundCablesTo,
  seatOccupantsOf,
  stageRosterOf,
  useKeepersTitleFocus,
  useOpenKeeperCard,
  type KeeperCards,
} from './patchbay-keeper-cards'
import { Judges, useJudgeEntry } from './patchbay-judges'
import { SplitFromCable, ToolWiring, type StartToolSplit } from './patchbay-tool-wiring'
import type { ToolConnection } from '../../patchbay/patchbay-tool-branch'
import { ModelSeats } from './patchbay-model-seats'
import { loopOf, LoopNotice } from './patchbay-loop-notice'
import { filterPatchByGoal } from '../../patchbay/patchbay-goal-links'
import {
  buildFlowSummaryChips,
  cableDelivery,
  cableSignature,
  describeCableFlow,
  extractJackModuleKey,
  formatCableRecordKo,
  judgesToolCalls,
  isPanelSeat,
  renderPatchToml,
  shortJackLabel,
  type PanelStepKind,
  type PatchbayAddonPort,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayControlKind,
  type PatchbayJudge,
  type PatchbayPatch,
  type PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import { moduleEdits } from './patchbay-module-edits'
import { ModuleSummaryLayer, useModuleSummary, type ModuleSummaryInput } from './patchbay-module-summary'
import { IT_STUDIO_TEMPLATE_ID, PatchbayPracticeBar } from './patchbay-practice'
import { usePresetApplication, usePresetSheetState } from './patchbay-preset-apply'
import { PresetSheet } from './patchbay-preset-sheet'
import { PatchPlanAction } from './patchbay-plan-sheet'
import { ReviewVersions } from './patchbay-review-sheet'
import { DraftBar } from './patchbay-draft-bar'
import { comparableReplacement, ConflictActions } from './patchbay-revision-conflict'
import { rememberBeforePlan } from './patchbay-revisions'
import { savedPassageRoute, useRackCables } from './patchbay-rack-cables'
import { useRackDraft, type DraftChange } from './patchbay-rack-draft'
import { useRackEscape } from './patchbay-rack-escape'
import { useRackForms } from './patchbay-rack-forms'
import { useRackGroups } from './patchbay-rack-groups'
import { EditTools, PatchState, SettingsTools, ViewTools } from './patchbay-rack-header'
import {
  addonKey,
  clonePatch,
  groupNames,
  NO_CABLES,
  NO_PATCHES,
  NO_UTILITIES,
  type PendingMove,
} from './patchbay-rack-helpers'
import { useSnapshotLanding } from './patchbay-rack-landing'
import { useOpenMenu } from './patchbay-rack-menus'
import { useRackMode } from './patchbay-rack-mode'
import { rackMoves, useRackExits } from './patchbay-rack-moves'
import { namingSteps } from './patchbay-rack-naming'
import { firstOnRack, useKeptEdits, useRestoredPatch, useShownPatchReport } from './patchbay-rack-restore'
import { useRackSandbox } from './patchbay-rack-sandbox'
import { usePatchSaves, type LatestRack } from './patchbay-rack-save'
import { rackScopeOf, type RackMode, type RackView } from './patchbay-rack-scope'
import { BottomShelf, shelfJacks, TopShelf, type BottomShelfProps, type TopShelfProps } from './patchbay-rack-shelves'
import { useRackSignals } from './patchbay-rack-signals'
import { PreviewBranches, TracePicker, useInspectorRoom, WiringGuide } from './patchbay-rack-workspace'
import { useRackSnapshot } from './patchbay-rack-snapshot'
import { drawnCableStates, patchListLines, readPatchStatus } from './patchbay-rack-status'
import { useRackSync } from './patchbay-rack-sync'
import { useRackWrites } from './patchbay-rack-writes'
import { groupCard, groupSeats, groupSummary } from './patchbay-receiver-strips'
import { defaultPatchbayTransport, type PatchbayTransport } from '../../patchbay/patchbay-relay'
import { shelfLayoutSignature } from './patchbay-shelf-layout'
import { useShelfModules, workspaceKeepers } from './patchbay-shelf-modules'
import { useShelfView } from './patchbay-shelf-view'
import { slackChannelKeeper, slackChannelNames, useSlackAppChannels } from './patchbay-slack-channels'
import { PatchbayStageView } from './patchbay-stage-view'
import type { WizardPatchActionTarget } from './patchbay-wizard-wire'
import { UnsavedAsk } from './patchbay-unsaved-ask'
import { PatchbayManualButton } from './patchbay-manual'
import { practiceTrack, walkthroughSignals, walkthroughSource } from './patchbay-walkthrough'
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
  readonly goals?: readonly LanesGoal[]
  readonly keeperNames?: readonly string[]
  readonly personalKeepers?: ReadonlySet<string>
  readonly refreshToken?: number
  /** The host refreshes the Keeper cards and requests a rack snapshot together. */
  readonly refreshPatchbay?: () => Promise<void>
  readonly transport?: PatchbayTransport
  readonly initialSnapshot?: PatchbaySnapshot
  /** Optional clock override (Unix seconds) for deterministic temporal flow tests. */
  readonly nowSec?: number
  /** Notifies `WorkflowsTab` when Patchbay patches load or save so `목록` can name the patches on its cards. */
  readonly onSnapshotChange?: (snapshot: PatchbaySnapshot) => void
  /** The patch the page address names (`#/lanes?view=patchbay&patch=<id>`), read when the rack mounts. */
  readonly requestedPatchId?: string | null
  readonly requestedRecipe?: { readonly id: string; readonly close: () => void } | null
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
const createKeeperModal = createPreloadableLazy(async () => (await import('../keepers/create-keeper-modal')).CreateKeeperModal)
const recipes = createPreloadableLazy(async () => (await import('./recipes/sheet')).RecipeSheet)

const NO_GROUPS: readonly PatchbayGroup[] = []
const NO_NAMES: readonly string[] = []
const NO_GOALS: readonly LanesGoal[] = []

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
  const { snapshot, nowSec, loading, loadError } = store
  const patches = snapshot?.patches ?? NO_PATCHES
  const liveGroups = practice === 'course-2' ? NO_GROUPS : snapshot?.groups ?? NO_GROUPS
  const sandbox = useRackSandbox({
    templates: snapshot?.templates,
    initialPresetId: practice === 'it-studio' ? IT_STUDIO_TEMPLATE_ID : null,
    initialWalkthroughId: practiceTrack(practice)?.id ?? null,
  })
  const { preset, presetId, walkthrough, walkthroughId } = sandbox
  const inWalkthrough = walkthrough !== null
  // A practice, preview or template address must not open a live installation, or move its members.
  const onLivePatch = practice === null && preset === null && !inWalkthrough
  const canMutateWebhooks = isAdmin && canWrite && onLivePatch
  const writes = useRackWrites()
  const { saving } = writes

  const restored = useRestoredPatch(practice)
  const askedPatchIdRef = useRef(props.initialSnapshot === undefined ? (props.requestedPatchId ?? null) : null)
  const desk = useRackDraft(
    () => firstOnRack({
      practice, restored, initialSnapshot: props.initialSnapshot, requestedPatchId: props.requestedPatchId,
    }),
    // The read-only IT example always follows the server template, including its removal.
    practice === 'it-studio' ? preset?.patch ?? null : undefined,
    // A pending save can still advance the base, even if the operator
    // has already put a setting back to its original value.
    onLivePatch && !saving && store.lastRead.epoch === epoch ? patches : undefined,
  )
  const { draft, dirty } = desk
  const draftId = draft?.id ?? null
  const documentKey = JSON.stringify([epoch, presetId, walkthroughId, desk.documentNumber])
  const ruleEntry = useApprovalEntry(
    documentKey, restored?.patch.id === draftId ? restored?.pending?.rule : undefined,
  )
  const judgeEntry = useJudgeEntry(documentKey, restored?.patch.id === draftId ? restored?.pending?.judge : undefined)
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
  const [guideAt, setGuideAt] = useState<string | null>(null)
  const [traceAt, setTraceAt] = useState<string | null>(null)
  const rackPanelRef = useRef<HTMLDivElement>(null)
  const rackTitleRef = useRef<HTMLHeadingElement>(null)
  const tracePickerRef = useRef<HTMLSelectElement>(null)
  const focusTracePicker = useRef(false)
  const inspectorFocus = useRef<string | null>(null)
  const splitFromCable = useRef<StartToolSplit | null>(null)
  const cableInspectorRef = useRef<HTMLElement>(null)
  const cableSettingsRef = useRef<HTMLDivElement>(null)
  const focusDiscardOnReturn = useRef(false)
  const undoButton = useRef<HTMLButtonElement>(null)
  const moveToUndo = useRef(false)
  const pendingCableFocus = useRef<{ readonly scene: string; readonly cableId: string } | null>(null)
  const approvalRulesRef = useRef<HTMLDetailsElement>(null)
  const savedScopeRef = useRef<InspectSavedScope>(null)
  const approvalRouteRef = useRef<HTMLElement>(null)
  const approvalStepRef = useRef<HTMLButtonElement>(null)
  // The rack alone fills the window (a CSS overlay, not the browser's Fullscreen API, so toasts stay visible).
  const [fullscreen, setFullscreen] = useState(false)
  const closeFullscreen = useCallback(() => setFullscreen(false), [])
  const keeperCard = useOpenKeeperCard()
  const applyPresetRef = useRef<HTMLButtonElement>(null)
  const recipeTrigger = useRef<HTMLButtonElement>(null)
  const [recipeEpoch, setRecipeEpoch] = useState<number | null>(null)
  const browsing = (recipeEpoch === epoch || !!props.requestedRecipe)
    && onLivePatch && snapshot !== null && store.lastRead.epoch === epoch
  const closeRecipes = () => {
    setRecipeEpoch(null)
    props.requestedRecipe?.close()
  }
  const patchPickerRef = useRef<HTMLSelectElement>(null)
  const fullscreenButtonRef = useRef<HTMLButtonElement>(null)
  const menu = useOpenMenu()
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
  const wiring = useRackCables({ desk, preset, inSandbox: sandbox.chosen, patches, lastRead: store.lastRead, epoch })
  const { savedPatchId, cables } = wiring
  const stored = onLivePatch && store.lastRead.epoch === epoch ? wiring.savedPatch : null
  const approvalPath = useMemo(() => stored && savedApprovalPath(stored, patches), [stored, patches])
  // A newer read can change permissions while the rack holds a dirty draft. Keep the
  // revision it started from, but use the latest authority for that saved patch.
  const target = savedPatchId === null ? null : storedTarget(wiring.savedPatch)
  const viewOnly = target?.block != null
  const shown = useRackMode({
    // An address can name the patch before the first read. Its arrival
    // keeps the same document number, but must choose its own opening mode.
    shownKey: draft === null ? null : documentKey,
    patch: {
      isNew: desk.isNew, sandbox: sandbox.chosen, cableCount: cables.length,
      unsaved: dirty || ruleEntry.pending !== undefined || judgeEntry.pending !== undefined,
    },
    viewOnly: viewOnly || practice === 'example' || practice === 'it-studio',
  })
  const viewing = shown.mode === 'view'
  const rights = editRights({
    draft, target, preset, inWalkthrough, practice, viewing, isAdmin, canWrite, patchesRead: snapshot !== null, loading,
  })
  const owned = rights.access?.owner != null
  const editsRules = isAdmin && !rights.readOnly && !owned && !inWalkthrough && snapshot?.outsideTextPolicy != null
  const canEditRules = editsRules && !viewing
  const hasPendingRule = canEditRules && ruleEntry.pending !== undefined
  const forms = useRackForms({
    isAdmin, draft, closePopover: menu.close, hasPendingRule,
    pendingJudge: judgeEntry.pending ? judgeEntry.focus : undefined,
  })
  const view = useShelfView()
  // Picks from the wizard can arrive after a write. Read the current trace
  // scope even when the picker was invoked by an older render.
  const cablePickPolicy = useRef<(id: string) => void>(() => {})
  const onPickCable = useCallback((id: string) => cablePickPolicy.current(id), [])
  const rackScene = [epoch, draftId, presetId, walkthroughId, rackView, shown.connected].join('|')
  const focus = useCableFocus(rackScene, onPickCable)
  const { armedOutJack, selectedCableId, dropCable, selectCable } = focus
  useLayoutEffect(() => {
    if (!moveToUndo.current || selectedCableId !== null) return
    moveToUndo.current = false
    if (undoButton.current) undoButton.current.focus({ preventScroll: true })
    else rackTitleRef.current?.focus()
  }, [selectedCableId])
  const closeCableSettings = useCallback((returnFocus: boolean) => {
    if (returnFocus && selectedCableId !== null) {
      pendingCableFocus.current = { scene: rackScene, cableId: selectedCableId }
    }
    selectCable(null)
  }, [rackScene, selectCable, selectedCableId])
  const dismissCableSettings = useCallback(() => {
    const settings = cableSettingsRef.current
    const inspector = cableInspectorRef.current
    const active = settings?.ownerDocument.activeElement ?? null
    const fromOpener = active !== null && active.hasAttribute('data-pb-cable-settings-opener')
      && rackPanelRef.current?.contains(active) === true
    closeCableSettings(active !== null && (active === inspector || settings?.contains(active) === true || fromOpener))
  }, [closeCableSettings])
  useLayoutEffect(() => {
    const pending = pendingCableFocus.current
    if (selectedCableId !== null || pending === null) return undefined
    pendingCableFocus.current = null
    if (pending.scene !== rackScene) return undefined
    // Remeasurement can remove the wire if deselecting hides an endpoint again.
    const frame = window.requestAnimationFrame(() => {
      const rack = rackPanelRef.current
      if (rack === null || rack.ownerDocument.activeElement !== rack.ownerDocument.body) return
      const wire = rack.querySelector<SVGElement>(`[data-pb-wire="${CSS.escape(pending.cableId)}"]`)
      wire?.focus()
      if (wire === null || rack.ownerDocument.activeElement !== wire) rackTitleRef.current?.focus()
    })
    return () => window.cancelAnimationFrame(frame)
  }, [rackScene, selectedCableId])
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
  const leavePreset = () => { if (!forms.keepEntry()) exitPreset() }
  const latest: LatestRack = {
    draft, pendingMove, hasFormInput: forms.hasInput, hasPendingEntry: forms.hasPendingEntry, patches,
  }
  const latestRef = useRef(latest)
  latestRef.current = latest
  const landing = useSnapshotLanding({
    store,
    desk,
    sandbox,
    writes,
    awaitsFirstLoad: restored !== undefined && restored.pending?.patchEdited !== false
      && props.initialSnapshot === undefined,
    askedPatchIdRef,
    editsOnRack,
    holdsInput: forms.hasInput,
    holdsJudge: judgeEntry.pending !== undefined,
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

  useKeptEdits({
    practice, desk, inSandbox: sandbox.chosen, restored, pendingRule: ruleEntry.pending,
    pendingJudge: judgeEntry.pending,
    snapshot, requestedPatchId: props.requestedPatchId,
  })
  const walkFormOpen = draft !== null && forms.walkFor === draft.id
  useRackEscape({
    yields: menu.name !== null || forms.creatingKeeper || browsing,
    presetSheet,
    keeperCard: { id: keeperCard.cardId, open: keeperCard.openKey !== null, close: keeperCard.close },
    focus,
    dismissCableSettings,
    desk,
    forms,
    walkFormOpen,
    practising: practice !== null,
    leaveSandbox: presetId !== null ? leavePreset : walkthroughId !== null ? exitWalkthrough : null,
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
  const edit = (change: DraftChange) => {
    desk.edit(change)
    setNotice(null)
    sandbox.forgetPulses()
  }

  /* ── What the patch is made of ── */

  const { groups, roleByGroupId, previewOnlyGroupIds, missingGroupIds } = useRackGroups(sandbox, liveGroups, draft)
  const canBeginCable = rights.blockedReason === null
  const sceneOf = (patchId: string | null) => JSON.stringify([epoch, patchId, presetId, walkthroughId])
  const deckScene = sceneOf(draftId)
  const offersGuide = onLivePatch && (draft === null ? canBeginCable : !rights.readOnly)
  const guiding = offersGuide && guideAt === deckScene && rackView === 'shelf' && canBeginCable
  const offersConnected = onLivePatch && rackView === 'shelf' && shown.canFocus && !guiding && !walkFormOpen
  const connected = offersConnected && shown.connected
  const offersTrace = onLivePatch && wiring.savedCables.length > 0 && transport.cablePassages !== undefined
  const tracing = offersTrace && traceAt === deckScene
  if (guideAt !== null && guideAt !== deckScene) setGuideAt(null)
  if (traceAt !== null && (!offersTrace || traceAt !== deckScene)) setTraceAt(null)
  useLayoutEffect(() => {
    if (tracing && focusTracePicker.current) {
      focusTracePicker.current = false
      tracePickerRef.current?.focus({ preventScroll: true })
    }
  }, [tracing])
  const renameLocked = rights.readOnly || saving || preset !== null || inWalkthrough
  // What a walk may hold, when this caller may write one: only an operator saves a patch that declares a walk.
  // Null leaves every walk as a card that shows what it declares.
  const walkVocabulary = rights.shapeLocked || !isAdmin || inWalkthrough ? null : snapshot?.walkVocabulary ?? null
  const peerEnabledPatches = useMemo(
    () => (draftId !== null && draft?.enabled ? patches.filter((p) => p.enabled && p.id !== draftId) : NO_PATCHES),
    [draftId, draft?.enabled, patches],
  )
  const groupNameById = useMemo(() => groupNames(groups), [groups])
  const utilById = useMemo(() => new Map(utilities.map((u) => [u.id, u])), [utilities])

  const { goalPhases, goalTitleById, goalFilterIds, gateContext } = useGoalContext({
    goals,
    linkedGoalIds: (preset === null ? snapshot?.goalThroughput.linkedGoalIds : undefined) ?? NO_NAMES,
    groups,
    previewOnlyGroupIds,
  })
  const refusedGroups = snapshot?.refusedGroups
  const gateChoices = { groups, goalFilterIds, goalTitleById, refusedGroups }
  const slackChannels = useSlackAppChannels(cables)
  const channelNamesFor = useMemo(() => slackChannelNames(slackChannels), [slackChannels])

  const goalScope = useMemo(() => {
    const scoped = filterPatchByGoal(draft === null ? null : { ...draft, cables }, { groups, refusedGroups }, view.focusedGoalId)
    return connected
      ? { ...scoped, visibleCables: connectionsInCategory(scoped.visibleCables, view.category) }
      : scoped
  }, [draft, cables, groups, refusedGroups, view.focusedGoalId, connected, view.category])
  const { visibleCables } = goalScope
  const flowChips = useMemo(
    () => buildFlowSummaryChips(visibleCables, groups, utilities),
    [visibleCables, groups, utilities],
  )

  /* ── Which modules the shelves hold ── */

  const wiredModuleKeys = useMemo(() => rackScopeOf(cables), [cables])
  const hiddenShelf = useHiddenShelf({ savedPatchId, cables, wired: wiredModuleKeys, selectedCableId })
  const drawnConnections = useMemo(() => {
    if (!connected || !viewing || hiddenShelf.modules.size === 0) return visibleCables
    const hidden = (jack: string) => {
      const key = extractJackModuleKey(jack)
      return key !== null && hiddenShelf.modules.has(key)
    }
    return visibleCables.filter(cable => !hidden(cable.fromJack) && !hidden(cable.toJack))
  }, [connected, viewing, visibleCables, hiddenShelf.modules])
  const moduleItems = useMemo(() => moduleListItems(wiredModuleKeys, groupNameById), [wiredModuleKeys, groupNameById])
  const highlight = useCableHighlight({ focus, chips: flowChips, cables, goalScope, hiddenModules: hiddenShelf.modules })
  const wiredJacks = useMemo(() => new Set(cables.flatMap((c) => [c.fromJack, c.toJack])), [cables])
  const workspaceKeeperNames = useMemo(
    () => workspaceKeepers(snapshot, props.keeperNames ?? NO_NAMES, liveGroups),
    [snapshot, props.keeperNames, liveGroups],
  )
  const wizardGroups = useMemo(() => liveGroups.map((g) => ({ id: g.id, name: g.name })), [liveGroups])
  // A Keeper is in one group at most, so its name finds the group.
  const groupByKeeper = useMemo(
    () => new Map(liveGroups.flatMap((g) => g.members.map((m) => [m.name, g] as const))),
    [liveGroups],
  )
  // The server moves a Keeper between groups by writing its profile file, so
  // only a Keeper that has one can be put in a group. `null` when the snapshot
  // does not say which Keepers have one: the server then answers for each.
  const keepersWithProfile = useMemo(
    () => (snapshot?.configuredKeeperNames === undefined ? null : new Set(snapshot.configuredKeeperNames)),
    [snapshot?.configuredKeeperNames],
  )
  const canJoinGroup = (keeperName: string) => keepersWithProfile === null || keepersWithProfile.has(keeperName)
  // The two hands-on lessons limit the palette. Worked examples use the
  // normal view shelf so every endpoint named by the server can be drawn.
  const shelf = useShelfModules({
    snapshot,
    draft,
    cables,
    wiredModuleKeys,
    hiddenModules: hiddenShelf.modules,
    groups,
    keeperNames: workspaceKeeperNames,
    rackMode: shown.mode,
    // In the connected layout the category filters wires. Search still offers the full shelf.
    category: connected ? 'all' : view.category,
    toolFilter: connected ? '' : view.toolFilter,
    walkthrough,
    lessonOnly: practice === 'course-1' || practice === 'course-2',
    writesWalks: walkVocabulary !== null,
    wiredAddonsOnly: preset !== null && armedOutJack === null,
  })

  /* ── Signals: previews, and the passes the server recorded ── */

  const lesson = useWalkthroughRun({ sandbox, desk, focus, menu, view, writes })
  const pointedTestId = lesson.progress?.targetTestId ?? null
  const {
    producedByJack, silentJacks, activity, workByCable, preview, requestPreview, previewJack,
  } = useRackSignals({
    epoch,
    practice,
    store,
    draft,
    sandbox,
    wiring,
    visibleCables,
    gateContext,
    progress: lesson.progress,
    drawn: chassisEl !== null,
    mountedRef,
  })

  const previewStops = useMemo(() => {
    const stops = preview.stoppedCables
    if (stops.size === 0 || visibleCables === cables) return stops
    const visible = new Set(visibleCables.map(c => c.id))
    return new Map([...stops].filter(([id]) => visible.has(id)))
  }, [preview.stoppedCables, visibleCables, cables])

  /* ── What the reader can do to the patch, the groups and a preset ── */

  const presetApplication = usePresetApplication({
    goalTitles: goalTitleById,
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
    canDelete: rights.canDelete,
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
  const readSignal = useMemo(() => signalReader(inWalkthrough ? walkthroughSignals : snapshot), [inWalkthrough, snapshot])
  const connection = useCableConnection({
    readSignal,
    desk,
    focus,
    forms,
    preview,
    cables,
    utilities,
    gateContext,
    isAdmin,
    owned,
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
    onConnected: (patchId) => {
      if (guiding) setGuideAt(sceneOf(patchId))
      if (connected) {
        view.setCategory('all')
        view.focusGoal(null)
      }
    },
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
      owned,
      inSandbox: preset !== null || inWalkthrough,
      writable: canMutateWebhooks && !saves.conflict && (draft === null || !rights.readOnly),
      conflict: saves.conflict !== null,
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
    onConflict: saves.onWizardConflict,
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
      if (forms.keepEntry()) return
      setGuideAt(null)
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
    if (next !== 'shelf') {
      dropCable()
      setGuideAt(null)
    }
    // The picture marks no cable, so a cable picked elsewhere is put down.
    if (next === 'diagram') focus.deselectCable()
    setRackView(next)
  }
  const closeGuide = () => {
    setGuideAt(null)
    dropCable()
  }
  const openShelves = () => {
    menu.close()
    shown.showConnected(false, 'edit')
    view.setCategory('all')
    view.setToolFilter('')
    view.focusGoal(null)
    showRackView('shelf')
  }
  const openGuide = () => {
    if (forms.keepBeforeMove({ keepsEntries: true })) return
    menu.close()
    selectCable(null)
    setTraceAt(null)
    switchMode('edit')
    openShelves()
    setGuideAt(deckScene)
  }
  const focusGuideJack = (direction: 'out' | 'in') => {
    const address = direction === 'out' ? '[data-pb-dir="out"][data-readonly="false"]'
      : '[data-pb-dir="in"][data-compat="yes"]:enabled'
    const jack = chassisEl?.querySelector<HTMLButtonElement>(address)
    if (jack) jack.focus()
    else pushShellToast(direction === 'out' ? '현재 랙에 선택할 내보냄 잭이 없습니다.' : '현재 랙에 연결할 수 있는 받음 잭이 없습니다.', 'info')
  }
  const openApprovalRules = () => {
    const details = approvalRulesRef.current
    if (details) details.open = true
    return details
  }
  const inspectBotScope = (keeper: string) => {
    if (savedScopeRef.current && openApprovalRules()) savedScopeRef.current(keeper, 'bot')
  }
  const showApprovalRules = () => {
    const details = openApprovalRules()
    if (details === null) return
    if (viewing && editsRules) switchMode('edit')
    details.querySelector('summary')?.focus()
  }
  const focusInspector = useCallback(() => {
    const panel = cableInspectorRef.current
    if (!panel) return
    // On a phone the form can be taller than the screen. Start at the two ends of the cable.
    panel.scrollTop = 0
    panel.focus({ preventScroll: true })
    panel.scrollIntoView?.({ block: 'start', inline: 'nearest', behavior: 'instant' })
  }, [])
  const showCableInspector = (id: string) => {
    if (rackView === 'diagram') showRackView('shelf')
    dropCable()
    if (selectedCableId === id && cableInspectorRef.current) focusInspector()
    else inspectorFocus.current = id
    selectCable(id)
  }
  const inspectPatchCable = (id: string) => {
    setTraceAt(null)
    setGuideAt(null)
    view.focusGoal(null)
    view.setCategory('all')
    showCableInspector(id)
  }
  const showReply = (saved: PatchbayCable) => {
    const cable = visibleCables.find(candidate =>
      candidate.id === saved.id && candidate.fromJack === saved.fromJack && candidate.toJack === saved.toJack)
    if (!cable) return undefined
    return {
      draft: cableSignature(cable) !== cableSignature(saved),
      open: () => {
        closeGuide()
        setTraceAt(null)
        showCableInspector(saved.id)
      },
    }
  }
  const naming = namingSteps({
    forms, draft, takenPatchIds, edit, putAwayBars: exits.putAwayBars, onRefused: setNotice,
  })
  // A picked cable is put down when one of its ends is hidden. Left set, it would come back unseen with the module.
  const setModuleHidden = (moduleKey: string, hidden: boolean) => {
    hiddenShelf.setHidden(moduleKey, hidden)
    const picked = highlight.selectedCable
    if (hidden && picked !== null && [picked.fromJack, picked.toJack].some((jack) => extractJackModuleKey(jack) === moduleKey)) {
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
  const keepersTitle = useKeepersTitleFocus(shelf.keepers.length > 0)
  keeperCard.keepOnly(connected ? new Set() : drawnKeeperCards(rackView, groups, draft?.cables ?? NO_CABLES, shelf))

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
    onEnterIn: focus.enterInJack,
    onLeaveIn: focus.leaveInJack,
    onClickIn: (jack) => { if (armedOutJack !== null) connection.connect(armedOutJack, jack) },
  }
  const keeperCards: KeeperCards = {
    cardId: keeperCard.cardId,
    openKey: keeperCard.openKey,
    keeperNow: props.keeperNow,
    turnsObservation: props.turnsObservation ?? null,
    inboundFor: (moduleKey) => inboundCablesTo(moduleKey, { draft, cables, groupNameById, utilById, nowSec }),
    // A popover is still an outside click for a Keeper chip, so it closes.
    onToggle: (key) => {
      menu.close()
      keeperCard.toggle(key)
    },
    onClose: keeperCard.close,
  }
  const addonCardOf = (addon: PatchbayAddonPort, expanded = view.expanded.has(addonKey(addon))) =>
    addonCard(addon, webhooks.byModule.get(addonKey(addon)) ?? null, cables, wiredJacks, expanded)
  const groupCardOf = (group: PatchbayGroup) =>
    groupCard(group, roleByGroupId?.get(group.id), view.quorumOf(group.id), cables, wiredJacks)
  // The modules whose summary opens on hover, as the shelves draw them.
  const summaryModules = new Map<string, ModuleSummaryInput>(connected || rackView !== 'shelf' ? [] : [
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
  const canWireChannels = canBeginCable && !inWalkthrough && (isAdmin || owned)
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
      stopped: preview.stoppedUtilities,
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
        ? groupSeats(group, groupByKeeper, workspaceKeeperNames, canJoinGroup, qualificationOf)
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
    keepersTitleRef: keepersTitle.titleRef,
    keeperApproval: approvalPath && transport.approvalRoute ? {
      keepers: new Set(approvalPath.sources.map(({ rule }) => rule.keeper)),
      open: () => approvalRouteRef.current?.focus(),
    } : undefined,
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

  useShownPatchReport({
    patchesRead: snapshot !== null,
    shownSavedPatchId: wiring.savedPatch?.id ?? null,
    onChange: props.onShownPatchChange,
  })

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

  const traceChoices = useMemo(() => {
    if (!tracing) return []
    const savedById = new Map(wiring.savedCables.map(cable => [cable.id, cable]))
    return visibleCables.flatMap(cable => {
      const saved = savedById.get(cable.id)
      return saved?.fromJack === cable.fromJack && saved.toJack === cable.toJack
        ? [{ id: cable.id, label: describeCableFlow(cable, groupNameById, utilById) }]
        : []
    })
  }, [tracing, wiring.savedCables, visibleCables, groupNameById, utilById])
  const outsideTrace = tracing && selectedCableId !== null && !traceChoices.some(cable => cable.id === selectedCableId)
  const selected = outsideTrace ? null : highlight.selectedCable
  // An explicit selection of a draft wire opens its editor. A scope change by
  // itself only closes the now-hidden record and cancels the read.
  useLayoutEffect(() => {
    cablePickPolicy.current = (id) => {
      if (tracing && !traceChoices.some(cable => cable.id === id)) setTraceAt(null)
    }
  }, [tracing, traceChoices])
  const toggleRackCable = (id: string) => {
    menu.close()
    dropCable()
    inspectorFocus.current = null
    focus.toggleCable(id)
  }
  const guideTarget = connection.target
  const inspecting = onLivePatch && !forms.naming && armedOutJack === null && selected !== null
  useInspectorRoom(cableInspectorRef, inspecting, fullscreen)
  useLayoutEffect(() => {
    if (outsideTrace) {
      inspectorFocus.current = null
      selectCable(null)
    } else if (inspecting && inspectorFocus.current === selected?.id) {
      inspectorFocus.current = null
      focusInspector()
    } else if (inspecting && cableInspectorRef.current) {
      // A newly selected cable does not inherit the previous cable's scroll into its history.
      cableInspectorRef.current.scrollTop = 0
    }
  }, [outsideTrace, inspecting, selected?.id, selectCable, focusInspector])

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
      <section className="pb-root" aria-label="Patchbay 실습">
        ${practiceBar}
        ${loading ? html`<p role="status">실습을 불러오는 중입니다.</p>` : html`
          <p className="pb-alert" role="alert" data-testid="patchbay-error">
            ${loadError ?? `이 서버의 템플릿 메뉴에 ${IT_STUDIO_TEMPLATE_ID}가 없습니다.`}
          </p>
        `}
      </section>
    `
  }

  const save: SaveButtonProps | null = draft === null ? null : {
    dirty,
    saving,
    disabled: inWalkthrough || preset !== null || rights.readOnly || saves.conflict !== null || saving || (!dirty && !desk.isNew),
    note: saves.conflict ? '버전이 달라 저장할 수 없습니다. 초안을 복사하고 저장본을 다시 열어 주세요.'
      : inWalkthrough
        ? '연습 모드에서는 서버에 저장되지 않습니다. 완료 후 연습 패치 남기기를 누르세요.'
        : preset !== null
          ? '미리보기는 「이 프리셋 적용」으로 저장합니다. 필요한 그룹을 같이 만듭니다.'
          : undefined,
    onSave: async event => {
      const origin = event.currentTarget
      const keyboard = event.detail === 0
      if (await saves.save() && keyboard && canRestoreFocus(origin)) rackTitleRef.current?.focus()
    },
  }
  const session = authSession.value
  const canPlan = onLivePatch && canWrite && snapshot !== null && (draft === null || !rights.readOnly)
  const paused = saving || forms.hasInput || pendingMove !== null || (loading && draft === null)
  const canEditOperatorModules = isAdmin && !rights.shapeLocked && !owned
  const toolPolicy = onLivePatch && editsRules && snapshot?.outsideTextPolicy?.readable
    && snapshot.outsideTextPolicy.effects.length > 0 && shelf.directKeepers.length > 0
    ? snapshot.outsideTextPolicy : null
  const wiringPause = loading ? '패치 목록을 읽고 있습니다.'
    : loadError !== null ? '패치 목록을 읽지 못했습니다. 새로고침해 주세요.'
    : saving ? '저장을 마친 뒤 연결할 수 있습니다.'
    : pendingMove !== null ? '먼저 패치 이동 여부를 선택하세요.'
    : hasPendingRule ? '입력 중인 승인 규칙을 패치에 추가하거나 취소하세요.'
    : forms.naming ? '이름 입력을 마치거나 취소하세요.'
    : walkFormOpen ? '열려 있는 walk를 만들거나 취소하세요.'
    : armedOutJack !== null ? '먼저 들고 있는 케이블을 연결하거나 내려놓으세요.'
    : null
  const toolScope = draft && toolPolicy ? {
    patch: draft, peers: peerEnabledPatches, keepers: shelf.directKeepers.map(k => k.name),
    effects: toolPolicy.effects, pause: wiringPause, entry: judgeEntry, fromCable: splitFromCable, inspect: inspectPatchCable,
  } : null
  const replaceDraft = (next: PatchbayPatch, cause: 'plan' | 'restore') => {
    if (writes.inFlightRef.current || latestRef.current.draft !== draft || paused || !canPlan) return
    menu.close()
    desk.dropDelete()
    // The summary and the selected cable both belong to the document
    // being replaced. A stale pin would consume the first click on it.
    focus.clear()
    if (draft === null) moves.startNew(next)
    else {
      if (cause === 'plan') rememberBeforePlan(draft)
      switchMode('edit')
      desk.replace(next)
    }
    if (cause === 'restore') pushShellToast('비교 기준으로 되돌렸습니다.', 'info')
    setNotice(cause === 'restore' ? null
      : next.enabled ? '초안에 반영했습니다. 저장하면 켜진 패치에 변경이 적용됩니다.'
        : '초안에 반영했습니다. 연결을 확인한 뒤 켜고 저장하세요. 첫 신호는 케이블에서 확인할 수 있습니다.')
  }
  const planner = canPlan && isSignedInAccountMember(session) && transport.planner && transport.viewDraft ? html`
    <${PatchPlanAction}
      key=${JSON.stringify([epoch, session.accountId, draftId])}
      account=${session.accountId} epoch=${epoch}
      draft=${draft} isNew=${desk.isNew} stored=${wiring.savedPatch} groups=${groupNameById}
      goals=${goals} taken=${takenPatchIds}
      catalog=${{ keepers: workspaceKeeperNames, groups: liveGroups, tools: snapshot?.availableTools.map(t => t.toolName) ?? [] }}
      planner=${transport.planner} view=${transport.viewDraft}
      disabled=${paused}
      onOpen=${() => { menu.close(); desk.dropDelete() }}
      apply=${(next: PatchbayPatch) => replaceDraft(next, 'plan')}
    />
  ` : null
  // Move the existing review and save controls together. During a move the
  // unsaved question owns the decision to save and continue instead.
  const conflict = saves.conflict
  const confirmDiscard = conflict !== null && pendingMove?.kind === 'revert'
  // A refused delete can be the only action on a clean, read-only patch.
  // A failed refresh must still leave a way to ask for the listing again.
  const showDraftBar = onLivePatch && (pendingMove === null || confirmDiscard)
    && (conflict !== null || (editsOnRack && !rights.readOnly))
  const question = pendingMove !== null && editsOnRack && html`
    <${UnsavedAsk}
      move=${pendingMove} patch=${draft} canSave=${!conflict && !rights.readOnly}
      saving=${saving} focusOnOpen=${confirmDiscard}
      onSave=${() => void saveThenMove(pendingMove)}
      onDiscard=${() => moves.perform(pendingMove, [])}
      onCancel=${() => {
        focusDiscardOnReturn.current = confirmDiscard
        dropMove()
      }} />
  `
  const disconnected = desk.unplugged
  const undo = showDraftBar && !conflict && draft && disconnected && !paused && !rights.shapeLocked
    && currentPatchEdit(draft, desk.isNew, stored) ? {
      cable: disconnected,
      button: undoButton,
      restore: () => {
        if (!isEpochCurrent(epoch) || writes.inFlightRef.current || latestRef.current.draft !== draft) return
        edit({ kind: 'undoUnplug' })
        inspectPatchCable(disconnected.id)
      },
    } : null
  const notice = writes.notice
  const alert = (loadError !== null || notice !== null) && !presetSheet.opened && html`
    <div className="pb-alert" data-testid="patchbay-error">
      <span role="alert">${notice?.message ?? loadError}</span>
      ${notice !== null && html`
        <button type="button" className="pb-icon-x" aria-label="닫기" onClick=${() => setNotice(null)}>×</button>
      `}
    </div>
  `
  const atSave = showDraftBar && notice?.kind === 'saveFailure'
  const review = canPlan && draft !== null && html`
    <${ReviewVersions}
      key=${JSON.stringify([epoch, draft.id])} epoch=${epoch}
      draft=${draft} stored=${stored} dirty=${dirty} isNew=${desk.isNew}
      groups=${groupNameById} disabled=${paused} preferSaved=${showDraftBar}
      conflict=${conflict !== null}
      compare=${!conflict && showDraftBar && !paused && !loading && loadError === null && store.lastRead.epoch === epoch
        && isSignedInAccountMember(session) && transport.rehearse ? {
          snapshot, trial: { kind: 'server', account: session.accountId, rehearse: transport.rehearse,
            revision: stored?.revision ?? null },
        } : undefined}
      focusRack=${() => rackTitleRef.current?.focus()}
      apply=${(next: PatchbayPatch) => replaceDraft(next, 'restore')}
    />
  `
  const recovery = confirmDiscard ? question : conflict && draft && showDraftBar && html`
    <${ConflictActions} operation=${conflict} draft=${draft} focusDiscard=${focusDiscardOnReturn}
      status=${loading ? 'reading' : loadError !== null ? 'failed' : stored === null ? 'missing'
        : editsOnRack && canPlan && comparableReplacement(draft, stored) ? 'ready' : 'unavailable'}
      review=${review} read=${sync.readForComparison}
      reopen=${editsOnRack ? () => { if (!forms.keepEntry()) exits.ask({ kind: 'revert' }) } : null} />
  `
  const header = html`
    <header className="pb-header" data-testid="patchbay-efficiency-strip">
      <${PatchState}
        menu=${menu}
        desk=${desk}
        patches=${patches}
        preset=${preset}
        identity=${identity}
        status=${patchStatus}
        statusById=${statusByPatch}
        rights=${rights}
        isAdmin=${isAdmin}
        saving=${saving}
        cover=${cover}
        pickerRef=${patchPickerRef}
        onSelect=${moves.select}
        draftActions=${html`
          ${onLivePatch && html`
            <button type="button" className="pb-btn" ref=${recipeTrigger}
              data-testid="pb-recipes-open" aria-haspopup="dialog" disabled=${snapshot === null || paused || store.lastRead.epoch !== epoch}
              onClick=${() => { menu.close(); desk.dropDelete(); setRecipeEpoch(epoch) }}>
              업무 조합 · 마법사
            </button>
          `}
          ${planner}
          ${!showDraftBar && !conflict && review}
        `}
        onNewPatch=${canWrite && !inWalkthrough
          ? () => {
              menu.close()
              naming.openNewPatch()
            }
          : null}
        onChange=${edit}
        observed=${activity.observedIds.size > 0}
        previewing=${preview.wave !== null}
        unsaved=${editsOnRack}
        offerCopy=${editsOnRack && rights.unlisted && pendingMove === null && !conflict}
        save=${viewing && editsOnRack && !showDraftBar ? save : null}
      />
      <div className="pb-header-tools">
        <${SettingsTools}
          menu=${menu}
          hasPatch=${draft !== null}
          renameLocked=${renameLocked}
          onRename=${naming.openRename}
          snapshot=${snapshot}
          loadError=${loadError}
          sandbox=${sandbox}
          takenPatchIds=${takenPatchIds}
          canWrite=${canWrite}
          saving=${saving}
          moves=${moves}
          showsToml=${showToml}
          onToggleToml=${() => setShowToml((v) => !v)}
        />
        <${EditTools}
          menu=${menu}
          mode=${draft !== null && !viewOnly ? shown.mode : null}
          inWalkthrough=${inWalkthrough}
          onSwitchMode=${switchMode}
          add=${showAdd
            ? {
                readOnly: rights.readOnly,
                pointedAt: pointedTestId === 'pb-add-menu-btn',
                onAddControl: (kind: PatchbayControlKind) => {
                  if (connected) openShelves()
                  modules.addControl(kind)
                },
                onAddWalk: walkVocabulary !== null && draft !== null
                  ? () => {
                      // A walk is written on the shelf, so the form opens there from the other two views as well.
                      openShelves()
                      forms.openWalk(draft.id)
                    }
                  : null,
                onAddGroup: isAdmin && !inWalkthrough ? () => {
                  if (connected) openShelves()
                  naming.openNewGroup()
                } : null,
                holdsGroupDraft: forms.holdsGroupDraft,
              }
            : null}
          saving=${saving}
          onRevert=${editsOnRack ? () => { if (!forms.keepEntry()) exits.ask({ kind: 'revert' }) } : null}
          save=${viewing || showDraftBar ? null : save}
          confirmsDelete=${desk.confirmsDelete}
          deleteWarning=${guestsLostWarning(wiring.savedPatch)}
          onDelete=${!conflict && rights.canDelete && (!viewing || viewOnly)
            ? () => void saves.remove()
            : null}
          onCancelDelete=${desk.dropDelete}
        />
        <${ViewTools}
          menu=${menu}
          view=${view}
          goalIds=${goalFilterIds}
          goalTitleById=${goalTitleById}
          modules=${showModules
            ? {
                items: moduleItems,
                hidden: hiddenShelf.modules,
                hiddenCount: hiddenShelf.count,
                onSetHidden: setModuleHidden,
                onShowAll: hiddenShelf.showAll,
              }
            : null}
          rackView=${draft !== null ? rackView : null}
          onShowView=${showRackView}
          webhooks=${canMutateWebhooks ? webhooks : null}
          fullscreen=${fullscreen}
          fullscreenRef=${fullscreenButtonRef}
          onToggleFullscreen=${() => setFullscreen((on) => !on)}
        />
      </div>
    </header>
  `

  // A trace and the settings panel share one log. Opening a different
  // route always replaces the reader, including a change of either jack.
  const route = selected && savedPassageRoute(wiring, selected, epoch)
  const passages = route && transport.cablePassages ? {
    ...route,
    savedRevision: wiring.savedPatch?.revision ?? null,
    oldestAt: snapshot?.passageOldestAt ?? null,
    unreadableLines: snapshot?.passageUnreadableLines ?? null,
    read: transport.cablePassages,
    evidence: cableDelivery(route.cable)?.kind === 'keeper' ? transport.passageEvidence : undefined,
  } : null
  const beginTrace = (cable: PatchbayCable | null) => {
    if (forms.keepBeforeMove({ keepsEntries: true })) return
    closeGuide()
    if (rackView === 'diagram') showRackView('shelf')
    focusTracePicker.current = true
    setTraceAt(deckScene)
    if (cable) selectCable(cable.id)
  }
  const routes = offersTrace && !dirty && !guiding && !tracing && !forms.naming && armedOutJack === null
    ? (selected ? [selected] : visibleCables).filter(cable => cableDelivery(cable)?.kind === 'keeper')
    : []
  const guideCable = routes.length === 1 ? routes[0]! : null

  // A form, the cable in hand, the selected cable, or the flows on the rack.
  const secondBar = () => {
    if (forms.naming) {
      return html`
        <${FormBar}
          forms=${forms}
          saving=${saving}
          onRename=${renameLocked ? null : naming.applyRename}
          onCreatePatch=${moves.createFromForm}
          onCreateGroup=${() => void groupChanges.create()}
        />
      `
    }
    if (armedOutJack !== null) {
      return html`
        <${ArmedBar}
          from=${shortJackLabel(armedOutJack, groupNameById, utilById)}
          to=${guideTarget === null ? null : shortJackLabel(guideTarget.jack, groupNameById, utilById)}
          onPreview=${() => previewJack(armedOutJack)}
          onDrop=${dropCable}
        />
      `
    }
    const selectedCable = selected
    if (selectedCable !== null) {
      const keeper = slackChannelKeeper(selectedCable)
      return html`
        <${CableStrip}
          cable=${selectedCable}
          fields=${readSignal(selectedCable.fromJack, { cables, utilities }, selectedCable.whenFilter)}
          settingsRef=${cableSettingsRef}
          otherPatches=${!onLivePatch || !draft || store.lastRead.epoch !== epoch ? undefined
            : loadError !== null ? { kind: 'failed' }
            : loading || !snapshot ? { kind: 'loading' }
            : { kind: 'ready', snapshot, currentId: draft.id }}
          inspector=${!inspecting || !draft || !save ? undefined
            : rights.readOnly || viewOnly ? { kind: 'locked', reason: rights.blockedReason }
            : viewing ? { kind: 'view', edit: () => {
                cableInspectorRef.current?.focus({ preventScroll: true })
                switchMode('edit')
              } }
            : { kind: 'edit', save, enabled: draft.enabled }}
          locked=${rights.shapeLocked}
          walks=${draft?.walks ?? []}
          judges=${draft?.judges ?? []}
          tools=${shelf.allTools}
          writers=${snapshot?.outsideTextPolicy?.writers ?? NO_NAMES}
          effects=${snapshot?.outsideTextPolicy?.effects ?? NO_NAMES}
          toolSplit=${toolScope && html`<${SplitFromCable} key=${JSON.stringify([documentKey, selectedCable.id])}
            cable=${selectedCable} scope=${toolScope} />`}
          canListSlackGuests=${isAdmin && !owned && !inWalkthrough}
          slackChannels=${slackChannels.get(keeper ?? '')}
          replySettings=${keeper === null ? undefined : {
            keeper, cables, inspect: inspectPatchCable,
            inspectBotScope: onLivePatch && snapshot?.configuredKeeperNames?.includes(keeper)
              && snapshot.outsideTextPolicy?.writers.includes('bot') ? inspectBotScope : undefined,
          }}
          channelNames=${channelNamesFor(selectedCable)}
          gateChoices=${gateChoices}
          groupNameById=${groupNameById}
          utilById=${utilById}
          nowSec=${nowSec}
          passages=${tracing ? null : passages}
          walkthroughTarget=${pointedTestId}
          onChange=${modules.changePickedCable}
          onPreview=${() => requestPreview({ kind: 'cable', cableId: selectedCable.id })}
          onUnplug=${() => {
            moveToUndo.current = true
            modules.unplugPickedCable()
          }}
          onClose=${() => closeCableSettings(true)}
        />
      `
    }
    return flowBar()
  }

  const flowBar = () => {
    const { inspectedCable } = highlight
    return html`
      <${FlowBar}
        chips=${flowChips}
        inspect=${inspecting ? focusInspector : undefined}
        cables=${cables}
        states=${cableStates}
        channelNamesFor=${channelNamesFor}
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
              onApply: canWrite && !viewing ? () => { if (!saving && !forms.keepEntry()) presetSheet.open() } : null,
              onExit: leavePreset,
            }
          : null}
      />
    `
  }

  const shelfCanvas = (overlay?: WiringOverlay) => html`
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
      ${overlay?.cards ?? html`
        <${TopShelf} ...${topShelf} />

        <div className="pb-corridor" data-pb-corridor="true" aria-hidden="true">
          ${visibleCables.length === 0 && html`
            <span className="pb-corridor-hint" data-testid="pb-corridor-hint">
              ${rights.blockedReason ?? '내보냄(↑) 잭에서 받음(↓) 잭으로 끌어다 놓거나, 차례로 눌러 연결하세요'}
            </span>
          `}
        </div>

        <${BottomShelf} ...${bottomShelf} />
      `}

      <${PatchbayCablesSvg}
        chassisEl=${chassisEl}
        cables=${drawnConnections}
        utilities=${utilities}
        groupNameById=${groupNameById}
        gateContext=${gateContext}
        producedByJack=${producedByJack}
        nowSec=${nowSec}
        selectedCableId=${selectedCableId}
        hoveredCableId=${focus.hoveredCableId}
        focusedCableIds=${highlight.cableIds}
        unsavedCableIds=${wiring.unsavedIds}
        ghostWire=${connection.ghostWire}
        activity=${activity}
        previewStops=${previewStops}
        workByCable=${workByCable}
        horizontal=${overlay?.shape}
        layoutSignature=${overlay?.layoutKey ?? shelfLayoutSignature({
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
        onSelectCable=${toggleRackCable}
        onInspectCable=${showCableInspector}
        onHoverCable=${focus.setHoveredCableId}
      />
    </div>
  `

  const picker = connected && canBeginCable && html`
    <${WirePicker}
      menu=${menu}
      jacks=${jacks}
      label=${(jack: string) => shortJackLabel(jack, groupNameById, utilById)}
      begin=${connection.begin}
      connect=${connection.connect}
      drop=${dropCable}
      openShelves=${() => {
        openShelves()
        rackTitleRef.current?.focus()
      }}
      options=${(direction: 'in' | 'out') => shelfJacks(direction, topShelf, bottomShelf, snapshot?.outJacks ?? [])}
    />
  `

  return html`
    <section
      className="pb-root"
      data-testid="patchbay-rack-root"
      data-fullscreen=${fullscreen ? 'true' : 'false'}
      aria-label="Patchbay"
      onClick=${menu.close}
    >
      ${practiceBar ?? header}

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

      ${!confirmDiscard && question}

      ${!atSave && alert}

      ${shelfLoop !== null && draft !== null && html`
        <${LoopNotice} patch=${draft} steps=${shelfLoop} groupNameById=${groupNameById} />
      `}

      ${showToml && draft !== null && html`
        ${isAdmin && !inWalkthrough && preset === null && !owned && html`
          <div><a href=${'#' + settingsPagePath('workflow')} target="_blank" rel="noopener">
            저장된 패치와 반복 예약을 워크플로 TOML에서 편집 ↗</a></div>
        `}
        <pre className="pb-toml-drawer mono" tabIndex=${0} role="region" aria-label="패치 TOML 미리보기" data-testid="patchbay-toml-preview">${renderPatchToml(draft)}</pre>
      `}

      ${browsing && html`
        <${ShellPart} name="업무 조합" onFail=${closeRecipes}>
          <${recipes.Component}
            key=${props.requestedRecipe?.id} initialId=${props.requestedRecipe?.id}
            epoch=${epoch} snapshot=${snapshot} draft=${draft} isNew=${desk.isNew}
            account=${isSignedInAccountMember(session) ? session.accountId : null}
            rehearse=${transport.rehearse} keeperNow=${props.keeperNow}
            refresh=${{
              read: props.refreshPatchbay ?? sync.refresh,
              busy: loading || saving || pendingMove !== null, stale: loadError !== null,
            }}
            canAppend=${canPlan} canWrite=${canWrite} isAdmin=${isAdmin} taken=${takenPatchIds}
            blocked=${loadError ?? (paused || loading || store.lastRead.epoch !== epoch ? '현재 작업과 목록을 확인하고 있습니다.' : null)}
            close=${closeRecipes} focusAfter=${() => recipeTrigger.current}
            apply=${(next: PatchbayPatch, append: boolean) => {
              if (writes.inFlightRef.current || latestRef.current.draft !== draft || paused || !canWrite) return
              closeRecipes()
              if (append) replaceDraft(next, 'plan')
              else moves.openRecipe(next)
              if (append || !editsOnRack) openShelves()
            }}
          />
        <//>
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
          onReplay=${() => previewJack(walkthroughSource(walkthrough))}
          onRunStep=${() => lesson.runStep(requestPreview)}
          onKeep=${() => { if (canWrite && draft !== null) moves.keepLesson(draft) }}
          onExit=${exitWalkthrough}
        />
      `}

      <div className="pb-deck">
        <div className="pb-deck-layout" data-inspector=${inspecting ? 'true' : undefined}>
          <div className="pb-deck-rack" ref=${rackPanelRef}>
            <header className="pb-deck-head">
              <div className="pb-deck-legend">
                <h2 ref=${rackTitleRef} tabIndex=${-1}>배선 랙</h2>
                <span>패치 케이블</span>
                ${onLivePatch && approvalPath && transport.approvalRoute && html`<span>서버 공용 승인</span>`}
              </div>
              <span className="pb-deck-picture" aria-hidden="true"></span>
              <div className="pb-deck-actions">
                <${PatchbayManualButton} cable=${selected} practice=${practice}
                  tracing=${tracing} guiding=${guiding}
                  approvalOnly=${!forms.naming && cables.length === 0 && (draft?.outsideText?.length ?? 0) > 0} />
                ${offersConnected && viewing && html`
                  <button type="button" className="pb-btn" data-testid="pb-view-horizontal" aria-pressed=${connected}
                    onClick=${() => shown.showConnected(!connected)}>좌우 배선</button>
                `}
                ${offersConnected && !viewing && html`
                  <div className="pb-seg-group" role="group" aria-label="편집할 모듈">
                    <button type="button" className="pb-seg-item" data-testid="pb-connected-only" aria-pressed=${connected}
                      onClick=${() => {
                        if (connected || forms.keepBeforeMove({ keepsEntries: true })) return
                        dropCable()
                        shown.showConnected(true)
                      }}>연결된 모듈만</button>
                    <button type="button" className="pb-seg-item" data-testid="pb-all-modules" aria-pressed=${!connected}
                      onClick=${() => { if (connected) openShelves() }}>전체 모듈</button>
                  </div>
                `}
                ${offersGuide && html`
                  <button type="button" className="pb-btn" aria-expanded=${guiding}
                    onClick=${guiding ? closeGuide : openGuide}>한 가닥 잇기</button>
                `}
                ${offersTrace && html`
                  <button type="button" className="pb-btn" aria-expanded=${tracing}
                    onClick=${() => {
                      if (tracing) {
                        setTraceAt(null)
                        selectCable(null)
                      } else beginTrace(null)
                    }}>신호 추적</button>
                `}
                ${preview.clearResult !== null && html`<button type="button" className="pb-btn pb-btn--quiet"
                  onClick=${() => {
                    rackTitleRef.current?.focus({ preventScroll: true })
                    preview.clearResult?.()
                  }}>미리보기 표시 지우기</button>`}
              </div>
            </header>
            <span className="sr-only" role="status" aria-label="신호 미리보기 알림" aria-atomic="true">
              ${previewStops.size > 1 && preview.originJack && rackView !== 'diagram'
                ? `${shortJackLabel(preview.originJack, groupNameById, utilById)} 미리보기가 연결 ${previewStops.size}개에서 멈췄습니다. 랙 아래에서 이유를 선택하세요.`
                : ''}
            </span>
            ${guiding && html`
              <${WiringGuide}
                source=${armedOutJack === null ? null : shortJackLabel(armedOutJack, groupNameById, utilById)}
                receiver=${guideTarget === null ? null : {
                  label: shortJackLabel(guideTarget.jack, groupNameById, utilById),
                  compatibility: guideTarget.compatibility,
                }}
                cable=${selected}
                onFocusJack=${focusGuideJack}
                onInspect=${focusInspector}
                onDrop=${dropCable}
                onDismiss=${closeGuide}
              />
            `}
            ${tracing && html`
              <${TracePicker} choices=${traceChoices}
                picked=${selected?.id ?? null}
                pickerRef=${tracePickerRef}
                onPick=${(id: string) => {
                  if (rackView === 'diagram') showRackView('shelf')
                  dropCable()
                  selectCable(id)
                }}
              />
            `}
            ${tracing && inspecting && passages && html`
              <div className="pb-trace-log">
                <${SavedCableLog} passages=${passages} startOpen=${true} groupNameById=${groupNameById}
                  utilById=${utilById} channelNames=${channelNamesFor(passages.cable)} nowSec=${nowSec} />
              </div>
            `}
            ${inspecting ? flowBar() : (!guiding || armedOutJack === null) && secondBar()}
            ${stored && routes.length > 0 && html`
              <${RunGuide} cable=${guideCable} enabled=${stored.enabled}
                groups=${groupNameById} utilities=${utilById}
                names=${guideCable ? channelNamesFor(guideCable) : undefined}
                onTrace=${() => beginTrace(guideCable)}
                policyRef=${approvalStepRef}
                onPolicy=${approvalPath && transport.approvalRoute ? () => approvalRouteRef.current?.focus() : undefined} />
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
                previewStops=${previewStops}
                workByCable=${workByCable}
                onOpenTriggerWizard=${canMutateWebhooks
                  ? () => webhooks.openDrawer(webhooks.drawer.target ?? undefined, 'wizard')
                  : undefined}
                dock=${transport.dock}
                dockTargets=${transport.dockTargets}
                roster=${stageRosterOf(groups, draft?.cables ?? NO_CABLES, keeperCards)}
                panelAvailable=${isAdmin && utilities.some(isPanelSeat)}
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
                    ...patch, revision: draft.revision, editBase: draft.editBase,
                    clearedOutsideText: draft.clearedOutsideText, clearedJudges: draft.clearedJudges,
                  })
                  desk.laidOutRef.current = next
                  desk.replace(next)
                  focus.deselectCable()
                  setNotice(null)
                  pushShellToast(`${what}. 저장 버튼으로 반영할 수 있습니다.`, 'success')
                }}
                onSelectCable=${toggleRackCable}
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
              <${RackShelf}
                documentKey=${documentKey} connected=${connected}
                cables=${drawnConnections} groups=${groupNameById} utilities=${utilById}
                jacks=${jacks} canvas=${shelfCanvas} onPick=${toggleRackCable} picker=${picker}
                showHidden=${visibleCables.length > 0 && drawnConnections.length === 0 ? hiddenShelf.showAll : null}
                onClearFilters=${() => { view.setCategory('all'); view.focusGoal(null) }}
              />
            `}
            ${rackView !== 'diagram' && previewStops.size > 1 && html`
              <${PreviewBranches} picked=${selectedCableId} onPick=${toggleRackCable}
                choices=${visibleCables.flatMap(cable => {
                  const stop = previewStops.get(cable.id)
                  return stop === undefined ? [] : [{
                    id: cable.id, label: describeCableFlow(cable, groupNameById, utilById), stop,
                  }]
                })} />
            `}
          </div>
          ${inspecting && html`
            <aside className="pb-deck-inspector" ref=${cableInspectorRef} tabIndex=${-1} aria-label="선택한 연결">
              ${secondBar()}
            </aside>
          `}
          <div className="pb-deck-support">
            ${stored && approvalPath && transport.approvalRoute && html`
              <${PatchbayApprovalRoute}
                key=${JSON.stringify([epoch, stored.id, isAdmin])}
                sources=${approvalPath.sources}
                patch=${stored}
                partial=${snapshot !== null && (snapshot.refusedPatches.length > 0 || (snapshot.outsideTextPolicy?.problems.length ?? 0) > 0)}
                state=${loading ? 'loading' : loadError !== null || !snapshot?.outsideTextPolicy?.readable
                  ? 'unreadable' : approvalPath.enabled ? 'enabled' : 'off'}
                edited=${dirty}
                isAdmin=${isAdmin}
                read=${transport.approvalRoute}
                refreshToken=${props.refreshToken}
                routeRef=${approvalRouteRef}
                returnToOrder=${routes.length > 0 ? () => approvalStepRef.current?.focus() : undefined}
                editsRules=${editsRules}
                replyAction=${showReply}
                onShowRules=${snapshot?.outsideTextPolicy && draft && (editsRules
                  || (draft.outsideText?.length ?? 0) > 0 || (snapshot.configuredKeeperNames?.length ?? 0) > 0)
                  ? showApprovalRules : undefined}
              />
            `}

            ${judgeEntry.pending && (!canEditOperatorModules || (judgeEntry.pending.wiring && !toolPolicy)) && html`
              <div className="pb-approval pb-approval-row" role="status" data-testid="pb-judge-held">
                <p>작성 중인 심판을 보관하고 있습니다. ${rights.unlisted && snapshot && !loading && loadError === null
                  ? '원본 패치가 현재 목록에 없습니다. 다른 패치로 옮기려면 심판 작성을 취소하세요.'
                  : '편집 권한과 작업 목록을 다시 확인하면 계속 쓸 수 있습니다.'}</p>
                <button type="button" ref=${judgeEntry.opener} onClick=${judgeEntry.clear}>심판 작성 취소</button>
              </div>
            `}
            ${toolScope && html`
              <${ToolWiring}
                key=${`tools:${documentKey}`}
                ...${toolScope}
                preferred=${approvalPath?.sources.length === 1 ? approvalPath.sources[0]!.rule.keeper : undefined}
                startEditing=${viewing ? () => switchMode('edit') : undefined}
                connect=${(request: ToolConnection) => connection.connectTool(request, inspectPatchCable)}
              />
            `}

            ${!inWalkthrough && draft && snapshot?.outsideTextPolicy && html`
              <${ApprovalRules}
                key=${documentKey}
                entry=${ruleEntry}
                pendingField=${forms.pendingRuleField}
                detailsRef=${approvalRulesRef}
                inspectRef=${savedScopeRef}
                rules=${draft.outsideText ?? []}
                policy=${snapshot.outsideTextPolicy}
                saved=${onLivePatch ? {
                  patches: snapshot.patches,
                  hasRefusals: snapshot.refusedPatches.length > 0,
                  read: loading ? 'loading' : loadError === null ? 'loaded' : 'failed',
                } : undefined}
                keepers=${snapshot.configuredKeeperNames ?? []}
                enabled=${draft.enabled}
                editable=${canEditRules}
                onChange=${(outsideText: PatchbayPatch['outsideText']) =>
                  edit((prev) => ({
                    ...prev, outsideText,
                    clearedOutsideText: preset === null && outsideText?.length === 0 && (prev.outsideText?.length ?? 0) > 0,
                  }))}
              />
            `}

            ${!inWalkthrough && draft && ((draft.judges?.length ?? 0) > 0 || cables.some(judgesToolCalls)
              || judgeEntry.value?.wiring === null) && html`
              <${Judges}
                key=${`judges:${draft.id}`}
                entry=${onLivePatch ? judgeEntry : undefined}
                judges=${draft.judges ?? []}
                wiring=${{
                  cables: visibleCables,
                  state: dirty || preset !== null ? 'draft' : draft.enabled ? 'enabled' : 'off',
                  inspect: showCableInspector,
                }}
                editable=${canEditOperatorModules}
                onChange=${(judges: readonly PatchbayJudge[]) =>
                  edit((prev) => ({
                    ...prev, judges,
                    clearedJudges: preset === null && judges.length === 0 && (prev.judges?.length ?? 0) > 0,
                  }))}
              />
            `}

            ${!inWalkthrough && draft && (canEditOperatorModules || utilities.some(isPanelSeat)) && html`
              <${ModelSeats}
                key=${`panel:${draft.id}`}
                utilities=${utilities}
                cables=${draft.cables}
                editable=${canEditOperatorModules}
                onChange=${modules.changeStep}
                onCreate=${(preset: string) => {
                  openShelves()
                  modules.completeBoundaries(preset)
                }}
                onAdd=${(preset: string, kind: PanelStepKind, id: string) => {
                  openShelves()
                  modules.addStep(preset, kind, id)
                }}
                onRemove=${modules.removeControl}
                onRemovePanel=${modules.removePanel}
              />
            `}

          </div>
        </div>
      </div>

      ${showDraftBar && draft && save && html`
        <${DraftBar} draft=${draft} stored=${stored} isNew=${desk.isNew} refreshCount=${landing.refreshCount} save=${save} review=${review}
          groups=${groupNameById} utilities=${utilById} undo=${undo} recovery=${recovery} feedback=${atSave && alert} />
      `}
      ${forms.creatingKeeper && html`
        <${ShellPart} name="Keeper 만들기" onFail=${() => forms.setCreatingKeeper(false)}>
          <${createKeeperModal.Component}
            onClose=${() => forms.setCreatingKeeper(false)}
            onCreated=${() => {
              forms.setCreatingKeeper(false)
              keepersTitle.request()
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
