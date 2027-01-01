/**
 * Lanes → Add-ons: the Lane Add-on rack
 *
 * - 2-pane MasterDetail:
 *   Left = the rack: one module per declaration and per live worker, grouped by run
 *          (`addon-rack.ts`), or the list of retained records.
 *   Right = the selected module and its connections, readings and controls,
 *           plus the rack's open asks, package catalog, preview and attach form.
 */

import '../../styles/features/addon-rack.css'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { ShellPart } from '../../shell/shell-part'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { canRestoreFocus } from '../../lib/focus-scope'
import { isDismissEscape, isEditableTarget, isImeComposing, preventRepeatedEnter } from '../../lib/keyboard'
import {
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useId,
  useMemo,
  useReducer,
  useRef,
  useState,
  type SyntheticEvent,
  type FocusEvent as ReactFocusEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import {
  apiGet,
  apiMutate,
  authSession,
  canManageWorkspaceContent,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  extractObserverTopics,
  isEpochCurrent,
  markViewSynced,
  resourceCache,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core'
import { addonAsks, addonAskKey, readLaneAddonAsks, watchAddonAsks } from './addon-asks-read'
import { MasterDetail, RefreshButton, StructuredPayloadView, VirtualList } from '../../components/primitives'
import type { VirtualListHandle } from '../../components/primitives/virtual-list'
import { pushShellToast } from '../../shell/shell-state'
import { EMPTY_BINDING_TEXT, decodePackagePreview, parseBindingText, previewUrl, type PackagePreview } from './addon-attach'
import { RegistrationPreview, SnapshotRegistration } from './addon-registration-preview'
import { writeDeclaration } from './addon-declaration-api'
import { AddonBrowserPanel } from './addon-browser-panel'
import { AddonDeclarationCard } from './addon-declaration-card'
import {
  RESTART_CONFIRM_LINES,
  RESTART_PATH,
  canRestart,
  restartConfirmTitle,
  restartRequestOf,
  restartWaitingText,
  type RestartTarget,
} from './addon-restart'
import { mediaCandidate } from './addon-media'
import { AddonPlaybar } from './addon-playbar'
import { AddonRadioVoices } from './addon-radio-voices'
import { AddonCompute } from './addon-compute'
import { radioVoiceCandidate } from './radio-voices'
import { SharedStoragePanel } from '../settings/shared-storage-panel'
import { designStudioAt } from '../design-board/design-studio'
import { boardOfAsk } from '../design-board/design-ask'
import { AddonAskCard } from './addon-asks'
import { waitingAskCards } from './addon-ask-focus'
import { newStudyInstall, installationProblem, QUIZ_PACKAGE, StudyInstallFields, type StudyInstall } from './study-install'
import { StudyControl, studyInstallation } from './study-control'
import { offersFileVersions } from './study-file-versions'
import { StudyInvite } from './study-invite'
import { PaletteModels, readPaletteAction } from './theme-studio'
import { canComposePalette, isLivePaletteStudio, isPrivatePaletteSource, THEME_STUDIO_PACKAGE } from './theme-studio-contract'
import { AddonSchedulesCard } from './addon-schedules-card'
import { attachedWorker, detachedWorker, observeQueued, restartQueued } from './addon-worker-receipt'
import { useWorkerNotices } from './addon-worker-notices'
import {
  buildInitialDeclarationToml,
  DEFAULT_RUN_ID,
  decodePackageCatalogPayload,
  declarationFileNameOf,
  declarationInput,
  groupCatalogPackages,
  isValidDeclarationFileName,
  matchesPackagePreview,
  scopeAsksForModule,
  suggestedInstallationId,
  visibleMachineStreamSources,
  VST_PHRASE_PACKAGE,
  type DeclarationChoices,
  type DeclarationPackageRef,
  type InitialSnapshot,
  type CatalogPackage,
  type PackageCatalogPayload,
} from './addon-catalog'
import { inputCandidatesOf, snapshotPathProblem } from './addon-inputs'
import { configurationOf, isRunning, modulesOf, rackOf, runMoveOf, type Rack, type RackModule } from './addon-rack'
import { AddonModuleFacts, AddonRackView, shortIdentifier, type SubscriptionEditing } from './addon-rack-view'
import {
  hasOpenModalDialog,
  KBD_NAV_CONTAINER_SELECTOR,
  listStepOrOpen,
  nextNavIndex,
} from '../../lib/list-keyboard-shortcuts'
import { matchesSearchQuery, useShortcutSearchTarget } from '../../lib/shortcut-search'
import {
  decodeSubscriptionConfig,
  decodeSubscriptionWrite,
  saveRequest,
  subscribedKeepers,
  linkSubscriptions,
  SUBSCRIPTIONS_PATH,
  withSubscription,
  withSubscriptionMoved,
  withSubscriptionWake,
  withoutSubscription,
  type LaneSubscription,
  type SubscriptionConfig,
} from './addon-subscriptions'
import { actionSchemaOf, actionTitle, actionVariants, currentPages, LaneAddonActionForm, LaneAddonReadings } from './addon-instance-detail'
import { AddonPage } from './addon-page'
import { InstallationRowActions } from './study-row-actions'
import { catalogOf } from './addon-workshop-contract'
import { libraryOf } from './addon-library'
import { AddonWorkshop, DecisionPreview, matchesAnswerWorker, observedWorkshop, workshopDecisions } from './addon-workshop'
import { AddonHostStatus } from './addon-host-status'
import { AddonOverview, AddonSection, purposeOf } from './addon-overview'
import { AddonSetup } from './addon-setup'
import { canWriteWorkspaceContent } from '../../core/auth'
import { workshopEndpoint } from './addon-workshop-request'
import { carriesReviewConsent, costNote, isReviewScope, isWorkshopCommand, submissionNote, workshopOffer, workshopRuns } from './addon-workshop-model'
import { AddonInstallationLogs } from './addon-installation-logs'
import { impactTarget } from './addon-impact'
import { ImpactChanges, InstalledChanges } from './addon-impact-view'
import { isActiveMusicLane, missingForMusic, musicCapability, refreshMusicInstallation, useMusicInstallation } from '../../api/music'
import { MachineSpectator, machineStreamSources, type MachineStreamSource } from './machine-spectator'
import { PlayInvitesPanel } from './play-invites-panel'
import { PlayRoomPanel } from './play-room-panel'
import type {
  LaneAddonDeclaration,
  LaneAddonInstanceRow,
  LaneAddonsPayload,
  WorkspaceViewProps,
} from './types'
import { isServingWorker, KEEPER_ADDON_SUBSCRIPTIONS_KEY, LANE_ADDONS_CACHE_KEY, LANE_ADDONS_RETAINED_CACHE_KEY } from './types'
import { installationAddressOf, readLaneAddons } from './addon-address'
import { ADDON_SETTINGS_VIEW, addonSettingsPath, designBoardPath, entityPath, musicStudioPath, patchbayPath, ROUTE } from '../../routes/paths'
import { isRecord } from '../../lib/type-guards'
import { actionBook, ActionReceipts, postAction, type ActionResult } from './addon-action-receipts'
import { randomUuid } from '../../lib/uuid'

const addonPatchTargets = createPreloadableLazy(async () => (await import('./addon-patch-targets')).AddonPatchTargets)

function catalogReadyPackages(payload: PackageCatalogPayload): CatalogPackage[] {
  return payload.packages.filter(entry => entry.imageIssue === null)
}

function privateStudio(declaration: LaneAddonDeclaration): boolean {
  return declaration.package?.id === THEME_STUDIO_PACKAGE && isPrivatePaletteSource(declaration)
}

/**
 * What the detail pane is of while nothing is picked: the cards of the whole rack (asks, catalog, Machine
 * streams). It is never `null`, so a narrow container can always open that pane.
 */
const WHOLE_RACK_KEY = ''
const SUBSCRIPTIONS_CACHE_KEY = 'runtime:lane-subscriptions'

function readSubscriptions(reason: 'mount' | 'manual' | 'sse') {
  if (!canManageWorkspaceContent(authSession.peek())) return Promise.resolve()
  return resourceCache.fetch<SubscriptionConfig>(
    SUBSCRIPTIONS_CACHE_KEY,
    (signal) => apiMutate<SubscriptionConfig>('POST', SUBSCRIPTIONS_PATH, { operation: 'inspect' }, {
      signal,
      decode: decodeSubscriptionConfig,
    }),
    { ttlMs: 15_000, topics: [], reason },
  )
}

interface CreateDeclarationDraft extends DeclarationChoices {
  readonly edited: boolean
  readonly fileName: string
  readonly lastManifestPath: string
  readonly lastManifestBaseId: string | null
  readonly lastPackageName: string | null
  readonly sourceText: string
  readonly idEditedByHand: boolean
  readonly fileNameEditedByHand: boolean
  readonly tomlEditedByHand: boolean
}

function matchesRackModule(module: RackModule, query: string): boolean {
  const connections = module.browser?.connections
  const spaceName = connections?.length === 1 ? connections[0]?.space?.name ?? null : null
  return matchesSearchQuery(query, [
    module.id,
    module.title,
    purposeOf(module),
    module.installationId,
    module.runId,
    module.uiCategory,
    module.sourcePath,
    spaceName,
  ])
}

function showPackagePanel(heading: HTMLHeadingElement | null) {
  heading?.focus({ preventScroll: true })
  heading?.scrollIntoView?.({ block: 'start' })
}

function filterRack(rack: Rack, query: string): Rack {
  const trimmed = query.trim()
  if (trimmed === '') return rack
  const shared = rack.shared
    .map((group) => ({ ...group, modules: group.modules.filter((m) => matchesRackModule(m, trimmed)) }))
    .filter((group) => group.modules.length > 0)
  const solo = rack.solo.filter((m) => matchesRackModule(m, trimmed))
  const unplaced = rack.unplaced.filter((m) => matchesRackModule(m, trimmed))
  const visibleIds = new Set([
    ...shared.flatMap((group) => group.modules.map((m) => m.id)),
    ...solo.map((m) => m.id),
    ...unplaced.map((m) => m.id),
  ])
  const refusedFiles = rack.refusedFiles.filter((file) =>
    matchesSearchQuery(trimmed, [file.sourcePath, ...file.reasons]),
  )
  const cables = rack.cables.filter((cable) => visibleIds.has(cable.toModuleId))
  return { shared, solo, unplaced, refusedFiles, cables }
}

export function AddonsTab(props: WorkspaceViewProps) {
  const musicCap = musicCapability()
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canUseAddons = canAccessMemberWorkspace(session)
  const rootRef = useRef<HTMLDivElement>(null)
  const pastListRef = useRef<VirtualListHandle | null>(null)
  const [spectator, setSpectator] = useState<MachineStreamSource | null>(null)
  const spectatorPanel = useRef<HTMLElement>(null)
  const spectatorOpener = useRef<HTMLButtonElement | null>(null)
  const [detailVisible, setDetailVisible] = useState(false)
  const workshopPanel = useRef<HTMLDetailsElement>(null)
  // A retryable failure may leave the last view on screen. It authorizes no controls.
  const addonsObs = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const retainedObs = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_RETAINED_CACHE_KEY).value
  const rackError = addonsObs.kind === 'value' ? addonsObs.refreshError : undefined
  const isAdmin = canManageWorkspaceContent(session)
  const canAdminAddons = isAdmin && !rackError
  const asksObs = addonAsks.value
  const subscriptionsObs = resourceCache.observe<SubscriptionConfig>(SUBSCRIPTIONS_CACHE_KEY).value
  // A click picks a module in the rack, or a record in the past list.
  const [selectedModuleId, setSelectedModuleId] = useState<string | null>(null)
  const [addonFilter, setAddonFilter] = useState('')
  const [diagram, setDiagram] = useState(false)
  const [kbdModuleId, setKbdModuleId] = useState<string | null>(null)
  const [subscriptionsSaving, setSubscriptionsSaving] = useState(false)
  const [subscriptionNotice, setSubscriptionNotice] = useState<{ publishedRevision?: string; failure?: string }>({})
  const subscriptionsSavingRef = useRef<symbol | null>(null)
  const subscribedWorkers = useRef<ReadonlySet<string> | null>(null)
  const [impactRead, refreshImpact] = useReducer((request: number) => request + 1, 0)
  /** Declaration saves answered after their card was gone: the card that is drawn then reads its file again. */
  const [lateDeclarationSaves, setLateDeclarationSaves] = useState(0)
  // The run each declaration file names, as its card last read it, by session and path: a card that is gone may still
  // be answered, and what it read is of its own file. The list states the run the server applied; the two differ
  // until the server applies a file that names another run.
  const [declaredRuns, setDeclaredRuns] = useState<ReadonlyMap<string, string | null>>(new Map())
  const [selectedId, setSelectedId] = useState<string | null>(null)
  // After a successful Attach the panel follows the new instance, not the first live module (#57322).
  const [attachedSelectId, setAttachedSelectId] = useState<string | null>(null)
  // After creating a declaration file, follow its module by sourcePath once the rack reloads (#57275).
  const [createdSelectSourcePath, setCreatedSelectSourcePath] = useState<string | null>(null)
  const [createDraft, setCreateDraft] = useState<CreateDeclarationDraft | null>(null)
  const [createBusy, setCreateBusy] = useState(false)
  const [createError, setCreateError] = useState<string | null>(null)
  const createInFlightRef = useRef(false)
  const createReqIdRef = useRef(0)
  const createRunListId = useId()
  const createManifestListId = useId()
  const createRunsOnHostHintId = useId()
  const createVstPathHintId = useId()
  // A restart request cannot be withdrawn, so the tab asks first (RFC §3.6).
  const [restartConfirm, setRestartConfirm] = useState<RestartTarget | null>(null)
  const restartBtnRef = useRef<HTMLButtonElement>(null)
  const restoreRestartFocusRef = useRef(false)
  const filterInputRef = useRef<HTMLInputElement>(null)
  // The ref stops a second click before the disabled button renders.
  const restartSendingRef = useRef<symbol | null>(null)
  const [restartSending, setRestartSending] = useState<string | null>(null)
  const detachSendingRef = useRef<Map<string, symbol>>(new Map())
  const [detachSending, setDetachSending] = useState<ReadonlySet<string>>(() => new Set())
  const observingRef = useRef<Map<string, symbol>>(new Map())
  const [observingIds, setObservingIds] = useState<ReadonlySet<string>>(() => new Set())
  useEffect(() => {
    if (restartConfirm !== null || !restoreRestartFocusRef.current) return
    restoreRestartFocusRef.current = false
    if (restartBtnRef.current?.isConnected && canRestoreFocus(restartBtnRef.current)) {
      restartBtnRef.current.focus()
    }
  }, [restartConfirm])
  const [catalog, setCatalog] = useState<PackageCatalogPayload | null>(null)
  const [catalogPending, setCatalogPending] = useState(false)
  const [preview, setPreview] = useState<PackagePreview | null>(null)
  const formHeading = useRef<HTMLHeadingElement>(null)
  const catalogHeading = useRef<HTMLHeadingElement>(null)
  const previewHeading = useRef<HTMLHeadingElement>(null)
  const creating = createDraft !== null
  useEffect(() => { if (creating) showPackagePanel(formHeading.current) }, [creating])
  useEffect(() => { if (preview) showPackagePanel(previewHeading.current) }, [preview])
  useEffect(() => { if (catalog) showPackagePanel(catalogHeading.current) }, [catalog])
  const [previewRunChoice, setPreviewRunChoice] = useState<string | null>(null)
  const attachingRef = useRef<symbol | null>(null)
  const [attaching, setAttaching] = useState<PackagePreview | null>(null)
  const launchContext = useRef(0)
  // `showPast` is derived on every render: a user toggle is an override that
  // lasts only while the same installation address stays open. The address
  // itself is re-read from the current `value` each time, so an instance that
  // turns retained (or a declaration whose `instance_id` becomes null after a
  // detach) moves the list without waiting for `kind` to change.
  const [pastOverride, setPastOverride] = useState<boolean | null>(null)
  // A rack pick leaves the URL alone. Only navigating to that installation
  // again should override the pick. Refreshing the rack keeps the route.
  const linkRequest = props.entityId === undefined ? undefined : props.route
  const settingsLink = linkRequest?.query.view === ADDON_SETTINGS_VIEW && linkRequest.entityId === props.entityId
  const [previousLink, setPreviousLink] = useState({ id: props.entityId, linkRequest })
  if (previousLink.id !== props.entityId || previousLink.linkRequest !== linkRequest) {
    setPreviousLink({ id: props.entityId, linkRequest })
    setSelectedModuleId(null)
    setSelectedId(null)
    setAttachedSelectId(null)
    setCreatedSelectSourcePath(null)
    setRestartConfirm(null)
    setPastOverride(null)
    setAddonFilter('')
    setKbdModuleId(null)
  }
  const setShowPast = (next: boolean) => setPastOverride(next)
  const [bindingText, setBindingText] = useState(EMPTY_BINDING_TEXT)
  const workerNotices = useWorkerNotices(epoch, isAdmin, canWriteWorkspaceContent(session))
  const [banner, setBanner] = useState<{ kind: 'err'; text: string } | null>(null)

  const mountedRef = useRef(true)
  const wantRetainedRef = useRef(false)
  const catalogAbortRef = useRef<AbortController | null>(null)
  const previewAbortRef = useRef<AbortController | null>(null)
  const verifiedPreview = useRef<PackagePreview | null>(null)
  const [previewPending, setPreviewPending] = useState(false)

  const hasAddonMemberAccess = (): boolean => canAccessMemberWorkspace(authSession.peek())

  const hasAdminAddonAccess = (): boolean => canManageWorkspaceContent(authSession.peek())

  const loadAddons = (
    reason: 'mount' | 'sse' | 'manual' = 'mount',
    // How the Keeper subscriptions are read along; null leaves them as they were read.
    subscriptionsReason: 'mount' | 'manual' | null = reason === 'sse' ? null : reason,
  ) => {
    if (!hasAddonMemberAccess()) return Promise.resolve()
    const startEpoch = currentSessionEpoch()
    return Promise.all([
      reason === 'manual' && selectedLiveMusicStudio ? refreshMusicInstallation(startEpoch, reason) : Promise.resolve(),
      readLaneAddons(reason),
      wantRetainedRef.current ? readLaneAddons(reason, { includeRetained: true }) : Promise.resolve(),
      readLaneAddonAsks(reason),
      // The whole subscription configuration is the operator's to read. The server answers an inspect on the POST
      // route a save uses, and for each subscription it syncs the reader's cursor to disk under the lock the
      // Keepers' turns take: it is asked for when the tab opens, on a refresh by hand, after a save and when the
      // stream comes back. A replacement worker also needs one fresh reading below.
      subscriptionsReason !== null ? readSubscriptions(subscriptionsReason) : Promise.resolve(),
    ]).then(() => {
      if (mountedRef.current && isEpochCurrent(startEpoch)) markViewSynced()
    })
  }

  const loadCatalog = async (purpose: 'browse' | 'register' = 'browse') => {
    if (!hasAddonMemberAccess()) return
    if (purpose === 'register' && (catalog || createDraft)) {
      openCreateDeclaration(catalog ? readyPackages : createDraft?.packages ?? [])
      return
    }
    closeCatalog()
    const context = registrationContext.current
    setCatalogPending(true)
    const ctrl = new AbortController()
    catalogAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    // This list keeps a package whose pinned image the engine lacks apart and
    // Attach off for it (#57273), so it asks the engine about every image.
    const res = await apiGet<PackageCatalogPayload>('/api/v1/lane-addons/package-catalog?images=check', {
      signal: ctrl.signal,
      decode: decodePackageCatalogPayload,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) return
    setCatalogPending(false)
    if (purpose === 'register' && context !== registrationContext.current) {
      pushShellToast('선택이 바뀌어 등록을 취소했습니다.', 'info')
      return
    }
    if (res.ok) {
      if (purpose === 'register') registerAfterRead.current(catalogReadyPackages(res.value))
      else setCatalog(res.value)
    } else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      setBanner({ kind: 'err', text: `패키지 카탈로그 조회 실패: ${res.error.message}` })
      if (purpose === 'register') registerAfterRead.current([])
    }
  }

  useEffect(() => {
    mountedRef.current = true
    setSelectedModuleId(null)
    setSelectedId(null)
    setAddonFilter('')
    setKbdModuleId(null)
    setCreatedSelectSourcePath(null)
    createReqIdRef.current += 1
    createInFlightRef.current = false
    setCreateBusy(false)
    setCreateDraft(null)
    setCreateError(null)
    setSpectator(null)
    spectatorOpener.current = null
    setCatalog(null)
    setCatalogPending(false)
    setPreview(null)
    verifiedPreview.current = null
    setPreviewPending(false)
    attachingRef.current = null
    setAttaching(null)
    restartSendingRef.current = null
    setRestartSending(null)
    detachSendingRef.current.clear()
    setDetachSending(new Set())
    observingRef.current.clear()
    setObservingIds(new Set())
    subscriptionsSavingRef.current = null
    subscribedWorkers.current = null
    setSubscriptionsSaving(false)
    setSubscriptionNotice({})
    setBanner(null)
    if (!canUseAddons) {
      catalogAbortRef.current?.abort()
      previewAbortRef.current?.abort()
      return () => {
        mountedRef.current = false
      }
    }
    void loadAddons('mount')

    const watchedTopics = new Set([
      'lane_addon',
      'lane_addon_asks',
      'lane_addon_asks_changed',
      'lane_addon_exports_changed',
    ])
    let timer: ReturnType<typeof setTimeout> | null = null
    let due = false
    let reading = false
    let stopped = false
    const refreshWhenReady = () => {
      if (reading || !due || stopped || !isEpochCurrent(epoch)) return
      due = false
      reading = true
      void loadAddons('sse').finally(() => {
        reading = false
        refreshWhenReady()
      })
    }
    // The first notice starts the clock. Let a slow read publish its answer
    // before asking for all changes that arrived while it was out.
    const scheduleRefresh = () => {
      if (timer !== null || due) return
      timer = setTimeout(() => {
        timer = null
        due = true
        refreshWhenReady()
      }, 350)
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => watchedTopics.has(topic)) && needsRackRead(frame.data)) {
        scheduleRefresh()
      }
    })
    const recover = () => {
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      resourceCache.invalidateTopic('lane_addon')
      // The stream was away: the server may have restarted, so the subscriptions are read again however lately
      // they were read.
      void loadAddons('sse', 'manual')
    }
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)
    const stopFollowing = watchAddonAsks()

    return () => {
      stopped = true
      mountedRef.current = false
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
      stopFollowing()
      catalogAbortRef.current?.abort()
      previewAbortRef.current?.abort()
    }
  }, [epoch, canUseAddons])

  const instances: readonly LaneAddonInstanceRow[] =
    addonsObs.kind === 'value' && Array.isArray(addonsObs.data?.instances)
      ? addonsObs.data.instances
      : []
  const retainedInstances: readonly LaneAddonInstanceRow[] =
    retainedObs.kind === 'value' && Array.isArray(retainedObs.data?.instances)
      ? retainedObs.data.instances
      : []
  const pastSource = retainedObs.kind === 'value' ? retainedInstances : instances
  const past = useMemo(
    () => pastSource.filter((i) => i.runtime_presence !== 'live'),
    [pastSource],
  )
  const allKnownInstances: readonly LaneAddonInstanceRow[] = useMemo(() => {
    if (retainedInstances.length === 0) return instances
    const liveIds = new Set(instances.map((i) => i.instance_id))
    return [...instances, ...retainedInstances.filter((i) => !liveIds.has(i.instance_id))]
  }, [instances, retainedInstances])
  const configuration = addonsObs.kind === 'value' ? addonsObs.data.configuration ?? null : null
  const payload = addonsObs.kind === 'value' ? addonsObs.data : null
  const asks = canUseAddons && asksObs.kind === 'value' && (isAdmin || !asksObs.stale)
    ? asksObs.data.asks : undefined
  const rack = useMemo(() => payload === null ? null : rackOf({
    ...payload,
    configuration: payload.configuration ?? null,
    instances: Array.isArray(payload.instances) ? payload.instances : [],
    rows: payload.rows ?? [],
  }, asks ?? []), [payload, asks])
  const modules = rack === null ? [] : modulesOf(rack)
  const trimmedAddonFilter = addonFilter.trim()
  const addonFilterActive = trimmedAddonFilter !== ''
  const filteredRack = useMemo(
    () => (rack === null ? null : filterRack(rack, trimmedAddonFilter)),
    [rack, trimmedAddonFilter],
  )
  const visibleModules = useMemo(
    () => (filteredRack === null ? [] : modulesOf(filteredRack)),
    [filteredRack],
  )
  // After detach the declaration has no live instance. The rack already
  // resolves its record by owner and revision. Several installations can
  // share one package, so only use addon_id (then retained instance_id) for an
  // undeclared worker.
  const addressedDeclaration = configuration?.declarations.find((d) => d.id === props.entityId)
  const addressedDeclared = addressedDeclaration !== undefined
  const liveHasAddressed = props.entityId === undefined
    ? true
    : addressedDeclaration !== undefined
      ? addressedDeclaration.instance_id !== null
        && instances.some((i) => i.instance_id === addressedDeclaration.instance_id)
      : instances.some((i) => i.addon_id === props.entityId || i.instance_id === props.entityId)
  const needsRetainedForLink = props.entityId !== undefined
    && addonsObs.kind === 'value'
    && !liveHasAddressed
  const addressedInstanceId = (() => {
    if (props.entityId === undefined) return undefined
    if (!addressedDeclaration) {
      return allKnownInstances.find((i) => i.instance_id === props.entityId)?.instance_id
        ?? allKnownInstances.find((i) => i.addon_id === props.entityId)?.instance_id
    }
    return addressedDeclaration.instance_id
      ?? modules.find((m) => m.declared && m.id === addressedDeclaration.id)?.instance?.instance_id
      ?? allKnownInstances.filter((i) => {
        const cfg = configurationOf(i)
        return cfg?.id === addressedDeclaration.id && cfg.revision === addressedDeclaration.desired_revision
      }).at(-1)?.instance_id
  })()
  const addressedRows = addressedInstanceId === undefined
    ? []
    : allKnownInstances.filter((i) => i.instance_id === addressedInstanceId)
  const addressedRetained = addressedRows.length > 0 && addressedRows.every((i) => i.runtime_presence !== 'live')
  // null: not read (this session is not the operator's, or the read is out or failed). Not the same as none.
  const subscriptionConfig = canAdminAddons && subscriptionsObs.kind === 'value' ? subscriptionsObs.data : null
  // Only a successful reread can supersede an unconfirmed publication.
  // Forget it permanently, even if the same contents are later published again.
  useLayoutEffect(() => {
    const published = subscriptionNotice.publishedRevision
    if (!published || subscriptionsSaving || !canAdminAddons || subscriptionsObs.kind !== 'value'
        || subscriptionsObs.stale || subscriptionsObs.refreshError || subscriptionsObs.data.sourceRevision === published) return
    setSubscriptionNotice(previous => {
      if (previous.publishedRevision !== published) return previous
      return previous.failure ? { failure: previous.failure } : {}
    })
  }, [canAdminAddons, subscriptionNotice.publishedRevision, subscriptionsObs, subscriptionsSaving])
  const subscriptions = useMemo(() => rack && subscriptionConfig ? linkSubscriptions(rack, subscriptionConfig) : null,
    [rack, subscriptionConfig])
  useEffect(() => {
    if (!subscriptions || subscriptionsSaving || subscriptionsObs.kind !== 'value' || subscriptionsObs.stale) return
    const previous = subscribedWorkers.current
    const current = new Set<string>()
    let needsRead = false
    for (const link of subscriptions) {
      const id = link.liveInstanceId
      if (id === null) continue
      current.add(id)
      // On mount, only a mismatched reading proves a cached answer is old.
      // A later attachment can also follow an unavailable reading in the gap.
      if (!previous?.has(id) && (link.workerChanged || (previous !== null && link.reading?.kind === 'unavailable'))) needsRead = true
    }
    // An inspect that still reports the predecessor must not trigger another one.
    subscribedWorkers.current = current
    if (needsRead && isEpochCurrent(epoch) && hasAdminAddonAccess()) {
      resourceCache.invalidateKey(SUBSCRIPTIONS_CACHE_KEY)
      void readSubscriptions('sse')
    }
  }, [epoch, subscriptions, subscriptionsObs, subscriptionsSaving])
  // A save replaces the whole configuration and names the revision this render read. The configuration is read
  // again after it, also when it was refused: a refusal usually means the file moved since.
  const saveSubscriptions = async (config: SubscriptionConfig, next: readonly LaneSubscription[], done: string) => {
    if (!isEpochCurrent(epoch) || !hasAdminAddonAccess() || subscriptionsSavingRef.current !== null) return
    const token = Symbol('subscriptions-save')
    subscriptionsSavingRef.current = token
    const startEpoch = currentSessionEpoch()
    setSubscriptionsSaving(true)
    try {
      const res = await apiMutate('POST', SUBSCRIPTIONS_PATH, saveRequest(config, next), { decode: decodeSubscriptionWrite })
      // The answer belongs to the session that asked; another session reads its own configuration.
      if (!isEpochCurrent(startEpoch)) return
      // The Keepers workspace marks each Keeper's saved subscriptions from a read of its own, and the server
      // announces no save: that read is asked again the next time it is drawn. Also after a save that was
      // refused or whose answer was lost, since the file may have moved either way, and whether or not this
      // tab is still open when the answer comes.
      resourceCache.invalidateKey(KEEPER_ADDON_SUBSCRIPTIONS_KEY)
      if (!mountedRef.current || subscriptionsSavingRef.current !== token || !hasAdminAddonAccess()) return
      refreshImpact()
      if (res.ok && res.value.durability === 'durable') {
        setSubscriptionNotice({})
        pushShellToast(done, 'success')
      } else if (res.ok) {
        setSubscriptionNotice({ publishedRevision: res.value.revision })
      } else {
        const refused = ['unauthorized', 'forbidden', 'csrf_rejected', 'validation', 'not_found', 'conflict_cas'].includes(res.error.kind)
        const summary = refused ? '구독을 저장하지 못했습니다.' : '구독 저장 여부를 확인하지 못했습니다.'
        setSubscriptionNotice(previous => ({ ...previous, failure: `${summary} ${res.error.message}` }))
      }
      // The controls stay held until the configuration is read again: a change made from the revision the page
      // still shows would be refused.
      await loadAddons('manual')
    } finally {
      if (isEpochCurrent(startEpoch) && subscriptionsSavingRef.current === token) {
        subscriptionsSavingRef.current = null
        if (mountedRef.current) setSubscriptionsSaving(false)
      }
    }
  }
  const subscriptionEditing: SubscriptionEditing | null = canAdminAddons && subscriptionsObs.kind === 'value'
    ? {
        busy: subscriptionsSaving,
        subscribe: (subscription) => {
          const next = withSubscription(subscriptionsObs.data, subscription)
          if (next === null) setSubscriptionNotice(previous => ({
            ...previous, failure: `Keeper ${subscription.keeperName}은(는) 이미 ${subscription.outputId}을(를) 구독하고 있습니다.`,
          }))
          else void saveSubscriptions(subscriptionsObs.data, next, `${subscription.keeperName} 구독 추가`)
        },
        unsubscribe: (subscription) =>
          void saveSubscriptions(subscriptionsObs.data, withoutSubscription(subscriptionsObs.data, subscription), `${subscription.keeperName} 구독 삭제`),
        move: (subscription, runId) =>
          void saveSubscriptions(subscriptionsObs.data, withSubscriptionMoved(subscriptionsObs.data, subscription, runId), `${subscription.keeperName} 구독을 ${runId}(으)로 옮김`),
        setWake: (subscription, wake) =>
          void saveSubscriptions(
            subscriptionsObs.data,
            withSubscriptionWake(subscriptionsObs.data, subscription, wake),
            `${subscription.keeperName} 구독 깨우기 ${wake ? '켜짐' : '꺼짐'}`,
          ),
      }
    : null
  // The rack holds every declared module and every live worker; a retained
  // record is reached from the past list. An explicit click wins; otherwise
  // the address names the module (#56660), then the first live one.
  const pickedModule = modules.find((module) => module.id === selectedModuleId)
  // Moving the addressed worker to history must not close another module
  // the user has since opened. Picking the addressed row still follows it.
  const followsAddress = pickedModule === undefined || pickedModule.installationId === props.entityId
    || pickedModule.instance?.instance_id === addressedInstanceId
  // A settings link names the declaration. Its last worker can be in history,
  // and a deleted installation must never fall through to another file.
  // An inactive private installation can still have a paid schedule to cancel.
  const showPast = pastOverride ?? (!settingsLink && followsAddress && addressedRetained
    && !(canAdminAddons && addressedDeclaration && privateStudio(addressedDeclaration)))
  useShortcutSearchTarget(rootRef, canUseAddons && !showPast)
  const linkedModule = modules.find((module) => module.installationId === props.entityId && (!settingsLink || module.declared))
  const picked = selectedModuleId !== null || createdSelectSourcePath !== null || attachedSelectId !== null
  const selectedModule = showPast
    ? null
    : pickedModule
      ?? (createdSelectSourcePath === null ? undefined : modules.find((module) => module.sourcePath === createdSelectSourcePath))
      ?? (attachedSelectId === null ? undefined : modules.find((module) => module.instance?.instance_id === attachedSelectId))
      ?? (settingsLink && picked ? undefined : linkedModule)
      ?? (settingsLink ? null
        : modules.find((module) => module.instance !== null && module.instance.instance_id === addressedInstanceId)
          ?? modules.find((module) => module.live)
          ?? modules[0]
          ?? null)
  const activeSelectedModuleId = selectedModule?.id ?? null
  const selectedInstance = showPast
    ? past.find((i) => i.instance_id === selectedId)
      ?? past.find((i) => i.instance_id === addressedInstanceId)
      ?? past[0]
      ?? null
    : selectedModule?.instance ?? null
  const selectedPastInstanceId = showPast ? selectedInstance?.instance_id ?? null : null
  useEffect(() => {
    if (!canUseAddons) return undefined
    const items = showPast ? past : visibleModules
    if (items.length === 0) return undefined
    const onKeyDown = (event: KeyboardEvent) => {
      const currentIdx = showPast
        ? (selectedPastInstanceId === null ? -1 : past.findIndex((inst) => inst.instance_id === selectedPastInstanceId))
        : (activeSelectedModuleId === null ? -1 : visibleModules.findIndex((module) => module.id === activeSelectedModuleId))
      const action = listStepOrOpen(event)
      let nextIdx = -1
      if (action === -1 || action === 1) {
        nextIdx = nextNavIndex(currentIdx, items.length, action)
      } else {
        if (event.defaultPrevented || isImeComposing(event)) return
        if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
        if (isEditableTarget(event.target)) return
        if (hasOpenModalDialog()) return
        if (event.target instanceof Element && event.target.closest(KBD_NAV_CONTAINER_SELECTOR)) return
        const inVlist = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
        if (event.key === 'Home') nextIdx = 0
        else if (event.key === 'End') nextIdx = items.length - 1
        else if (!inVlist && event.key === 'ArrowDown') nextIdx = nextNavIndex(currentIdx, items.length, 1)
        else if (!inVlist && event.key === 'ArrowUp') nextIdx = nextNavIndex(currentIdx, items.length, -1)
        else return
      }
      if (showPast) {
        const nextInst = past[nextIdx]
        if (nextInst === undefined) return
        event.preventDefault()
        setSelectedId(nextInst.instance_id)
        pastListRef.current?.scrollToIndex(nextIdx)
        pastListRef.current?.focusIndex(nextIdx)
        return
      }
      const nextModule = visibleModules[nextIdx]
      if (nextModule === undefined) return
      event.preventDefault()
      setSelectedModuleId(nextModule.id)
      setKbdModuleId(nextModule.id)
      setCreatedSelectSourcePath(null)
      setAttachedSelectId(null)
      const scope = rootRef.current
      if (scope !== null) {
        const panels = scope.querySelectorAll<HTMLElement>('.rack-module[data-module-id]')
        for (const panel of panels) {
          if (panel.dataset.moduleId === nextModule.id) {
            if (scope.contains(document.activeElement) && document.activeElement?.closest('.rack-module')
              && getComputedStyle(panel).visibility !== 'hidden') {
              panel.focus({ preventScroll: true })
            }
            panel.scrollIntoView?.({ block: 'nearest' })
            break
          }
        }
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [canUseAddons, showPast, visibleModules, activeSelectedModuleId, past, selectedPastInstanceId])
  // A late read made in file-editing mode must not populate a settings link.
  const declarationKey = selectedModule?.sourcePath
    ? JSON.stringify([epoch, selectedModule.id, selectedModule.sourcePath, settingsLink]) : null
  const selectedDeclaredRun = declarationKey === null ? null : declaredRuns.get(declarationKey) ?? null
  // The link names an installation. Only its resolved record can satisfy
  // that link in the past list, where rows are otherwise keyed by worker.
  const selectedPastKey = showPast && addressedDeclared && selectedInstance !== null
    && selectedInstance.instance_id === addressedInstanceId
    ? addressedDeclaration.id : selectedInstance?.instance_id
  const selectedAttached = selectedInstance?.runtime_presence === 'live'
  // A request waits only on a worker that is not being retired and whose
  // declaration is not off: either way the pass ends the worker, not restarts it.
  const restartRequest = selectedAttached && selectedInstance !== null && selectedInstance.stopping === false
    && selectedModule?.enabled !== false ? restartRequestOf(selectedInstance) : null
  // The rack can fall back to another module for browsing. Never bind
  // private controls to that fallback when a specific target was lost.
  const explicitTarget = selectedModuleId !== null ? selectedModule?.id === selectedModuleId
    : createdSelectSourcePath !== null ? selectedModule?.sourcePath === createdSelectSourcePath
      : attachedSelectId !== null ? selectedInstance?.instance_id === attachedSelectId
        : null
  // A stopped declaration can still have grants to revoke. Media controls
  // additionally require the addressed declaration's current instance.
  // An add-on ID alone can refer to several workers, or be the ID of a removed
  // installation. It is useful for browsing, never for choosing a mutation target.
  const exactWorker = !addressedDeclared && !settingsLink && props.entityId !== undefined
    && props.entityId === selectedInstance?.instance_id
  const selectionMatches = !showPast && (explicitTarget ?? (props.entityId === undefined || exactWorker
    || (addressedDeclared && selectedModule?.installationId === props.entityId)))
  // A question stays open when its installation is switched off or removed. The address of that installation then leads to
  // a past record or to another module, and its questions stand beside that until the reader picks something here.
  const asksOfAddress = !selectionMatches && addonsObs.kind === 'value' && props.entityId !== undefined
    && explicitTarget === null && selectedId === null && pastOverride === null
  const scopedAsks = scopeAsksForModule(asks ?? [], selectedModule === null && !showPast && selectionMatches
    ? { kind: 'rack' }
    : { kind: 'module', installationId: (asksOfAddress ? props.entityId : selectedModule?.installationId) ?? null })
  const shownAsks = selectionMatches || asksOfAddress ? scopedAsks.visible : []
  const playerTarget = selectionMatches && selectedModule !== null && selectedInstance !== null
    && (explicitTarget !== null || props.entityId === undefined || exactWorker
      || addressedDeclaration?.instance_id === selectedInstance.instance_id)
  const currentWorker = (id: string) => playerTarget && !rackError && isEpochCurrent(epoch)
    && selectedInstance?.instance_id === id && selectedAttached
  useEffect(() => {
    setRestartConfirm(null)
  }, [epoch, selectedInstance?.instance_id, selectedInstance?.incarnation, playerTarget, !!rackError])
  const selectedSchema = selectedAttached ? actionSchemaOf(selectedInstance?.action_schema) : null
  const offer = workshopOffer(selectedSchema)
  const candidateSchema = offer ? offer.otherActions : selectedSchema
  const unsupportedConsent = carriesReviewConsent(candidateSchema)
  const advancedSchema = unsupportedConsent ? null : candidateSchema
  const routesThroughHost = selectedModule?.isWebhookPackage === true ||
    (selectedInstance?.package?.action_tool != null && (selectedModule?.webhookActions.includes(selectedInstance.package.action_tool) ?? false))
  const workshopTarget = !routesThroughHost && playerTarget
  const workshopUnavailable = !canWriteWorkspaceContent(session) ? '읽기 전용 공간에서는 이전 작업만 확인할 수 있습니다.'
    : rackError ? '연결 상태를 새로 읽지 못했습니다. 목록을 새로고침하세요.'
    : selectedModule?.enabled === false ? 'Add-on이 꺼져 있습니다. 연결과 설정에서 켤 수 있습니다.'
    : !workshopTarget || !selectedInstance || !isServingWorker(selectedInstance) || restartRequest !== null
      ? '지금은 의뢰를 받지 못합니다. Add-on 상태를 확인해 주세요.' : null
  const settingsFirst = settingsLink && selectedModule === linkedModule
  const workshopVisible = !!offer && workshopTarget && !settingsFirst
  const commandUnavailable = !canWriteWorkspaceContent(session) ? '읽기 전용 공간에서는 실행할 수 없습니다.'
    : !workshopTarget || !selectedInstance || !isServingWorker(selectedInstance)
      || selectedModule?.enabled === false || restartRequest !== null
      ? '실행할 Add-on이 준비되지 않았습니다. 목록에서 대상을 다시 확인하세요.' : null
  const selectedLiveMusicStudio = playerTarget && !rackError && detailVisible && selectedInstance !== null
    && selectedInstance.addon_id === 'music-studio' && isServingWorker(selectedInstance)
  const music = useMusicInstallation(true, selectedLiveMusicStudio)
  const selectedActiveMusicLane = selectedLiveMusicStudio
    && selectedInstance !== null
    && music === 'active'
    && isActiveMusicLane(selectedInstance)
  const musicStudioAddress = selectedActiveMusicLane && selectedInstance !== null && addonsObs.kind === 'value'
    ? installationAddressOf(addonsObs.data, selectedInstance.instance_id)
    : undefined
  const selectedInstallation = selectedInstance !== null && addonsObs.kind === 'value'
    ? installationAddressOf(addonsObs.data, selectedInstance.instance_id)
    : undefined
  const selectedDesignBoard = selectedInstallation !== undefined && addonsObs.kind === 'value'
    && designStudioAt(addonsObs.data, selectedInstallation) !== undefined ? designBoardPath(selectedInstallation) : undefined
  const musicDiagnostic = (() => {
    if (!selectedLiveMusicStudio || selectedActiveMusicLane || !selectedInstance || !musicCap) return null
    if (musicCap.state === 'absent') {
      return missingForMusic(musicCap.missing)
    }
    if (musicCap.state === 'inactive') {
      const songs = `${musicCap.workspace?.masc_root ?? '<workspace>/.masc'}/music/projects`
      return `이 워커는 이 작업 공간의 곡을 맡고 있지 않아 Music Studio를 열 수 없습니다. 선언의 id와 run_id는 "music-studio"로, 패키지는 package = "music-studio"로, 곡 폴더는 arguments = ["--project-root", "${songs}"]로 적으세요.`
    }
    return null
  })()
  const rows = addonsObs.kind === 'value' ? addonsObs.data.rows ?? [] : []
  const study = useMemo(() => canAdminAddons && playerTarget && selectedModule?.installationId && selectedInstance
    ? studyInstallation(selectedInstance, selectedModule.installationId, rows) : null,
  [canAdminAddons, playerTarget, selectedModule?.installationId, selectedInstance, rows])
  // The engine's answer about each pinned image arrived with the catalog: a
  // package it could not confirm is not an installed package the Admin can
  // attach, so it is listed apart with its reason, read before Attach (#57273).
  const readyPackages = catalog ? catalogReadyPackages(catalog) : []
  const unverifiedPackages = catalog?.packages.filter((entry) => entry.imageIssue !== null) ?? []
  const previewCatalogEntry = preview !== null && catalog !== null
    ? catalog.packages.find((entry) => matchesPackagePreview(entry, preview)) ?? null
    : null
  // Even an empty records list requires an operator-owned declaration.
  const palettePreview = previewCatalogEntry?.carried === THEME_STUDIO_PACKAGE
  const attachRunId = previewRunChoice ?? previewCatalogEntry?.registration?.run_id ?? DEFAULT_RUN_ID

  // A late receipt can refresh the rack, but it must not change a later choice.
  useLayoutEffect(() => {
    launchContext.current++
  }, [epoch, props.entityId, linkRequest, showPast, selectedModuleId, selectedId, selectedModule?.id,
    attachedSelectId, createdSelectSourcePath, catalog, preview, attachRunId, bindingText, creating, rackError])

  const handlePreviewManifest = async (entry: CatalogPackage) => {
    if (!hasAddonMemberAccess()) return
    launchContext.current++
    const manifestPath = entry.manifest_path
    if (preview?.manifest_path !== manifestPath) setPreviewRunChoice(null)
    previewAbortRef.current?.abort()
    verifiedPreview.current = null
    setPreview(null)
    setPreviewPending(true)
    setBanner(null)
    const ctrl = new AbortController()
    previewAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const res = await apiGet<PackagePreview>(
      previewUrl(manifestPath),
      { signal: ctrl.signal, decode: decodePackagePreview },
    )
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) return
    setPreviewPending(false)
    if (res.ok && !matchesPackagePreview(entry, res.value)) {
      setBanner({ kind: 'err', text: '선택한 패키지와 미리보기가 다릅니다. 목록을 다시 확인하세요.' })
    } else if (res.ok) {
      // The engine inspected this exact file again. Keep its answer when the
      // operator previews another version or opens a new registration.
      const { imageIssue } = res.value.execution
      if (entry.imageIssue !== imageIssue) {
        setCatalog(current => current && ({
          ...current,
          packages: current.packages.map(item => item === entry ? { ...item, imageIssue } : item),
        }))
      }
      verifiedPreview.current = res.value
      setPreview(res.value)
      setBindingText(EMPTY_BINDING_TEXT)
    }
    else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      setBanner({ kind: 'err', text: `미리보기 실패: ${res.error.message}` })
    }
  }

  const handleAttach = async (target: PackagePreview) => {
    if (!hasAdminAddonAccess() || !canAdminAddons || !isEpochCurrent(epoch)
      || verifiedPreview.current !== target || attachingRef.current !== null || previewAbortRef.current?.signal.aborted) return
    // The catalog already asked the engine about this image and got a reason:
    // Attach would only send the request to be refused for that same reason.
    if (target.execution.imageIssue !== null) {
      setBanner({ kind: 'err', text: `실행 이미지를 확인할 수 없습니다. ${target.execution.imageIssue}` })
      return
    }
    const manifestPath = target.manifest_path
    const parsed = parseBindingText(bindingText)
    if (parsed.kind === 'invalid') {
      setBanner({ kind: 'err', text: `binding JSON 오류: ${parsed.reason}` })
      return
    }
    const token = Symbol()
    const context = launchContext.current
    const controller = previewAbortRef.current
    attachingRef.current = token
    setAttaching(target)
    try {
      const runId = attachRunId.trim() || DEFAULT_RUN_ID
      const res = await apiMutate('POST', '/api/v1/lane-addons/attach', {
        manifest_path: manifestPath,
        expected_execution_revision: target.execution_revision,
        run_id: runId,
        binding: parsed.binding,
      }, { decode: attachedWorker(target, runId, parsed.binding) })
      if (!mountedRef.current || !isEpochCurrent(epoch) || attachingRef.current !== token || !hasAdminAddonAccess()) return
      const current = context === launchContext.current && controller === previewAbortRef.current && !controller?.signal.aborted
      // This route also returns 400 for runtime failures after work began.
      const rejected = !res.ok && ['unauthorized', 'forbidden', 'csrf_rejected', 'not_found', 'conflict_cas'].includes(res.error.kind)
      // A new Attach allocates a new instance. Never reuse the approval after
      // losing a reply, even when the user has since opened another preview.
      if (!rejected && verifiedPreview.current === target) {
        verifiedPreview.current = null
        setPreview(null)
      }
      if (!res.ok) {
        const message = rejected
          ? `${target.package.title} 실행 거절 · ${res.error.message}`
          : `${target.package.title} 실행 결과를 확인하지 못했습니다. 다시 실행하기 전에 워커 목록을 확인하세요. ${res.error.message}`
        if (current) setBanner({ kind: 'err', text: message })
        else pushShellToast(message, 'error')
        if (!rejected) await loadAddons('manual', null)
        return
      }
      if (current) {
        setBanner(null)
        setSelectedModuleId(null)
        setSelectedId(null)
        setCreatedSelectSourcePath(null)
        setAttachedSelectId(res.value)
      }
      pushShellToast(`${target.package.title} 실행을 요청했습니다.`, 'success')
      void loadAddons('manual')
    } finally {
      if (attachingRef.current === token) {
        attachingRef.current = null
        if (mountedRef.current) setAttaching(null)
      }
    }
  }

  // Detach also deletes the declaration that holds the worker, so it is offered only where there is none.
  const undeclaredWorker = selectedAttached && selectedInstance !== null && configurationOf(selectedInstance) === null

  const handleDetach = async (instanceId: string) => {
    if (!hasAdminAddonAccess() || !selectedInstance || !undeclaredWorker || !currentWorker(instanceId)
      || detachSendingRef.current.has(instanceId)) return
    const token = Symbol('detach')
    detachSendingRef.current.set(instanceId, token)
    setDetachSending((prev) => new Set(prev).add(instanceId))
    const startEpoch = currentSessionEpoch()
    try {
      const res = await apiMutate('POST', '/api/v1/lane-addons/detach', { instance_id: instanceId },
        { decode: detachedWorker(selectedInstance) })
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || detachSendingRef.current.get(instanceId) !== token || !hasAdminAddonAccess()) return
      workerNotices.report(selectedInstance, 'detach', res.ok
        ? res.value
        : `종료 결과를 확인하지 못했습니다. ${res.error.message}`)
      if (res.ok && res.value === null) pushShellToast(`${instanceId} 연결을 해제했습니다.`, 'success')
      await loadAddons('manual', res.ok ? 'manual' : null)
    } finally {
      if (isEpochCurrent(startEpoch) && detachSendingRef.current.get(instanceId) === token) {
        detachSendingRef.current.delete(instanceId)
        if (mountedRef.current) {
          setDetachSending((prev) => {
            if (!prev.has(instanceId)) return prev
            const next = new Set(prev)
            next.delete(instanceId)
            return next
          })
        }
      }
    }
  }

  const handleRestart = async (instanceId: string) => {
    if (!hasAdminAddonAccess() || !selectedInstance || !currentWorker(instanceId) || !canRestart(selectedInstance)
      || restartConfirm?.incarnation !== selectedInstance.incarnation || restartRequest !== null || restartSendingRef.current !== null) return
    const token = Symbol('restart')
    restartSendingRef.current = token
    setRestartSending(instanceId)
    const startEpoch = currentSessionEpoch()
    try {
      const res = await apiMutate('POST', RESTART_PATH, { instance_id: instanceId },
        { decode: restartQueued(selectedInstance) })
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || restartSendingRef.current !== token || !hasAdminAddonAccess()) return
      // Even an unreadable reply may have queued this restart. Retire only its confirmation.
      setRestartConfirm((current) => current === restartConfirm ? null : current)
      workerNotices.report(selectedInstance, 'restart', res.ok
        ? null
        : `재시작 접수를 확인하지 못했습니다. ${res.error.message}`)
      if (res.ok) pushShellToast(`${instanceId} 다시 시작을 요청했습니다.`, 'success')
      await loadAddons('manual', res.ok ? 'manual' : null)
    } finally {
      if (isEpochCurrent(startEpoch) && restartSendingRef.current === token) {
        restartSendingRef.current = null
        if (mountedRef.current) setRestartSending(null)
      }
    }
  }

  const handleObserve = async (instanceId: string) => {
    if (!canWriteWorkspaceContent(authSession.peek()) || !selectedInstance || !currentWorker(instanceId)
      || restartRequest !== null || observingRef.current.has(instanceId)) return
    const token = Symbol('observe')
    observingRef.current.set(instanceId, token)
    setObservingIds((prev) => new Set(prev).add(instanceId))
    const startEpoch = currentSessionEpoch()
    try {
      const res = await apiMutate('POST', '/api/v1/lane-addons/observe', { instance_id: instanceId },
        { decode: observeQueued(selectedInstance) })
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || observingRef.current.get(instanceId) !== token || !canWriteWorkspaceContent(authSession.peek())) return
      workerNotices.report(selectedInstance, 'observe', res.ok
        ? null
        : `관측 접수를 확인하지 못했습니다. ${res.error.message}`)
      await loadAddons('manual', res.ok ? 'manual' : null)
    } finally {
      if (isEpochCurrent(startEpoch) && observingRef.current.get(instanceId) === token) {
        observingRef.current.delete(instanceId)
        if (mountedRef.current) {
          setObservingIds((prev) => {
            if (!prev.has(instanceId)) return prev
            const next = new Set(prev)
            next.delete(instanceId)
            return next
          })
        }
      }
    }
  }

  const selectedWorker = useRef<string | null>(null)
  useLayoutEffect(() => {
    selectedWorker.current = !commandUnavailable && !rackError && selectedInstance ? selectedInstance.instance_id : null
  })
  const sendAction = async (inst: LaneAddonInstanceRow, action: Record<string, unknown>, via: 'form' | 'study'): Promise<ActionResult> => {
    if (commandUnavailable) return { kind: 'refused', reason: commandUnavailable }
    if (!canWriteWorkspaceContent(authSession.peek()) || !currentWorker(inst.instance_id)) {
      return { kind: 'refused', reason: '실행할 Add-on이 바뀌었습니다. 목록에서 대상을 다시 확인하세요.' }
    }
    if (inst.addon_id === THEME_STUDIO_PACKAGE) {
      if (!hasAdminAddonAccess() || !paletteSchedule) {
        return { kind: 'refused', reason: '운영자 전용 설치에서만 팔레트를 요청할 수 있습니다.' }
      }
      if (!paletteSchedule.canCompose) return { kind: 'refused', reason: '이 설치에서는 팔레트를 요청할 수 없습니다.' }
      const request = readPaletteAction(action)
      if (!request.ok) return { kind: 'refused', reason: request.error }
    }
    if (unsupportedConsent || isReviewScope(action.confirm)) {
      return { kind: 'refused', reason: '외부 검토와 제출은 질문 작업실에서 범위를 확인한 뒤 의뢰하세요.' }
    }
    const workshop = workshopOffer(actionSchemaOf(inst.action_schema))
    if (workshop?.controls && workshop.planning && isWorkshopCommand(action.kind)) {
      return { kind: 'refused', reason: '이 작업은 작업실에서 진행 상황과 비용을 확인한 뒤 요청하세요.' }
    }
    const scope = workshop?.scope
    if (scope && action.kind === 'abandon'
      && !window.confirm(`${inst.title} · ${String(action.run ?? '')} 작업을 중단하고 실패로 기록하시겠습니까?`)) return { kind: 'dropped' }
    if (scope && (action.kind === 'ask' || action.kind === 'open')) {
      if (action.kind === 'ask' || workshopUnavailable || !isEpochCurrent(epoch)) {
        return { kind: 'refused', reason: '현재 Add-on의 질문 작업실에서 의뢰 범위를 확인해 주세요.' }
      }
      if (!window.confirm(`${inst.title} · 새 작업을 여시겠습니까?\n${String(action.topic ?? '')}\n\n${costNote}\n${submissionNote(scope)}`)) return { kind: 'dropped' }
    }
    const allowed = () => mountedRef.current && isEpochCurrent(epoch) && selectedWorker.current === inst.instance_id
    // StudyControl owns the round, including reading the same id and explicitly starting a new round.
    const result = via === 'study'
      ? await postAction({ instance_id: inst.instance_id, expected_incarnation: inst.incarnation, request_id: `req-${randomUuid()}` }, action)
      : await actionBook(inst)?.send(inst, action, allowed)
    if (!result || !allowed()) return { kind: 'dropped' }
    if (result.kind === 'accepted') {
      setBanner(null)
      if (result.recovered) pushShellToast('이전 요청의 영수증을 확인했습니다. 새 요청은 보내지 않았습니다.', 'info')
    }
    return result
  }

  const inspectAction = (title: string, requestId: string, receipt: unknown) => {
    props.onInspect({
      title: `실행 내역 · ${title}`,
      subtitle: requestId,
      kind: 'addon_action_receipt',
      data: receipt,
      render: () => html`
        <${StructuredPayloadView} value=${receipt} defaultCollapsed=${false} testId="addon-action-receipt-payload" />
      `,
    })
  }
  const handleInvokeAction = async (inst: LaneAddonInstanceRow, action: Record<string, unknown>) => {
    const result = await sendAction(inst, action, 'form')
    if (result.kind === 'refused') setBanner({ kind: 'err', text: result.reason })
    if (result.kind === 'unconfirmed') setBanner({ kind: 'err', text: `접수 여부 미확인 · ${result.requestId}. 작업 요청 기록에서 결과를 확인하세요.` })
    if (result.kind === 'accepted') inspectAction(inst.title, result.requestId, result.receipt)
  }
  const handleRowAction = async (inst: LaneAddonInstanceRow, action: Record<string, unknown>) => {
    const result = await sendAction(inst, action, 'form')
    switch (result.kind) {
      case 'accepted':
        if (isRecord(result.receipt) && result.receipt.state === 'failed_before_effect') return '실행 전에 실패했습니다. 요청 기록을 확인한 뒤 수정하세요.'
        if (isRecord(result.receipt) && result.receipt.state === 'outcome_unknown') return `실행 결과 불명 · ${result.requestId}. 작업 요청 기록에서 결과를 확인하세요.`
        return null
      case 'refused': return result.reason
      case 'dropped': return '요청을 확인하고 있습니다. 작업 요청 기록을 확인하세요.'
      case 'unconfirmed': return `접수 여부 미확인 · ${result.requestId}. 같은 내용으로 다시 누르면 기존 요청을 먼저 확인하고 필요하면 원래 ID로 접수를 다시 요청합니다.`
    }
  }

  // A catalog or preview still on its way must not reopen what was closed.
  const closeCatalog = () => {
    launchContext.current++
    catalogAbortRef.current?.abort()
    setCatalogPending(false)
    previewAbortRef.current?.abort()
    verifiedPreview.current = null
    setPreviewPending(false)
    setCatalog(null)
    setPreview(null)
  }

  const knownRunIds = [...new Set(modules.flatMap((module) => (module.runId === null ? [] : [module.runId])))]
  const takenDeclarationIds = [
    ...new Set([
      ...(configuration?.declarations?.map((decl) => decl.id) ?? []),
      ...(configuration?.issues?.flatMap((issue) => (issue.id ? [issue.id] : [])) ?? []),
      ...modules.flatMap((module) => (module.installationId === null ? [] : [module.installationId])),
    ]),
  ]

  const openCreateDeclaration = (packages: readonly CatalogPackage[], entry?: CatalogPackage, group = '') => {
    if (!hasAdminAddonAccess() || createBusy || createInFlightRef.current) return
    if (createDraft?.edited && !window.confirm('작성 중인 등록 설정을 버리고 다른 설정을 여시겠습니까?')) {
      showPackagePanel(formHeading.current)
      return
    }
    const choice = entry ?? packages.find(item => item.carried !== undefined)
    const source: DeclarationPackageRef = choice?.carried === undefined
      ? { kind: 'manifest_path', manifestPath: choice?.manifest_path ?? '', runsOnHost: false }
      : { kind: 'package', packageName: choice.carried }
    const id = suggestedInstallationId(choice?.carried ?? choice?.id ?? '', takenDeclarationIds)
    const choices: DeclarationChoices = {
      study: newStudyInstall(), vstSnapshotPath: '',
      id, source, packages, runId: group.trim() || null,
      inheritedRunId: selectedModule?.runId || DEFAULT_RUN_ID,
    }
    setCreateError(null)
    setCreateDraft({
      ...choices,
      edited: false,
      fileName: declarationFileNameOf(id),
      lastManifestPath: source.kind === 'manifest_path' ? source.manifestPath : '',
      lastManifestBaseId: source.kind === 'manifest_path' ? choice?.id ?? null : null,
      lastPackageName: choice?.carried ?? packages.find(item => item.carried !== undefined)?.carried ?? null,
      sourceText: buildInitialDeclarationToml(declarationInput(choices)),
      idEditedByHand: false,
      fileNameEditedByHand: false,
      tomlEditedByHand: false,
    })
  }

  // A rack refresh can pick a default module while the catalogue is loading.
  // Only an explicit choice cancels the request. Use the latest taken ids.
  const registrationContext = useRef(0)
  const registerAfterRead = useRef(openCreateDeclaration)
  useLayoutEffect(() => { registerAfterRead.current = openCreateDeclaration })
  useLayoutEffect(() => {
    registrationContext.current++
  }, [props.entityId, linkRequest, selectedModuleId, selectedId, pastOverride])

  const updateCreateDraft = (updater: (prev: CreateDeclarationDraft) => CreateDeclarationDraft) => {
    setCreateError(null)
    setCreateDraft((prev) => {
      if (prev === null) return null
      const next = { ...updater(prev), edited: true }
      if (next.tomlEditedByHand) return next
      return {
        ...next,
        sourceText: buildInitialDeclarationToml(declarationInput(next)),
      }
    })
  }

  const closeCreateDeclaration = () => {
    if (createBusy) return
    setCreateDraft(null)
    setCreateError(null)
  }

  const creatingQuiz = createDraft?.source.kind === 'package' && createDraft.source.packageName === QUIZ_PACKAGE
  const creatingVst = createDraft?.source.kind === 'package' && createDraft.source.packageName === VST_PHRASE_PACKAGE
  const createBlockedReason = (() => {
    if (createDraft === null) return null
    if (createBusy) return '선언을 생성하는 중입니다.'
    if (!isValidDeclarationFileName(createDraft.fileName.trim())) {
      return '파일 이름은 슬래시 없는 .toml 파일이어야 합니다 (예: my-addon.toml).'
    }
    if (!createDraft.tomlEditedByHand && createDraft.id.trim() === '') return '설치 id를 입력하세요.'
    if (
      !createDraft.tomlEditedByHand
      && createDraft.source.kind === 'manifest_path'
      && createDraft.source.manifestPath.trim() === ''
    ) {
      return 'Add-on 설명 파일(lane.toml)의 경로를 입력하세요.'
    }
    if (creatingVst && !createDraft.tomlEditedByHand && !createDraft.vstSnapshotPath.trim()) {
      return 'VST 스냅샷 파일(snapshot.json) 경로를 입력하세요.'
    }
    if (creatingQuiz && !createDraft.tomlEditedByHand) return installationProblem(createDraft.study)
    if (!createDraft.tomlEditedByHand && createDraft.source.kind === 'manifest_path' && createDraft.source.snapshot) {
      const snapshot = createDraft.source.snapshot
      if (!snapshot.sourceId.trim()) return '파일에 적힌 스냅샷 소스 ID를 입력하세요.'
      const problem = snapshotPathProblem(snapshot.path)
      if (problem) return problem
    }
    if (createDraft.sourceText.trim() === '') return '선언 TOML 원문이 비어 있습니다.'
    return null
  })()

  const handleCreateDeclaration = async () => {
    if (!hasAdminAddonAccess() || createInFlightRef.current || createDraft === null || createBlockedReason !== null) return
    const fileName = createDraft.fileName.trim()
    const sourceText = createDraft.sourceText
    const context = launchContext.current
    const startEpoch = currentSessionEpoch()
    const reqId = createReqIdRef.current + 1
    createReqIdRef.current = reqId
    createInFlightRef.current = true
    setCreateBusy(true)
    setCreateError(null)
    try {
      const receipt = await writeDeclaration({ mode: 'create', fileName, sourceText })
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || createReqIdRef.current !== reqId || receipt.kind === 'stale') return
      if (receipt.kind === 'refused') {
        setCreateError(receipt.error.message)
        return
      }
      if (receipt.kind !== 'confirmed') {
        setCreateError(receipt.message)
        void loadAddons('manual')
        return
      }
      pushShellToast(`${receipt.document.fileName} 선언 생성됨`, 'success')
      setCreateError(null)
      setCreateDraft(null)
      if (context !== launchContext.current) {
        void loadAddons('manual')
        return
      }
      setBanner(null)
      closeCatalog()
      setShowPast(false)
      setSelectedModuleId(null)
      setSelectedId(null)
      setAttachedSelectId(null)
      setCreatedSelectSourcePath(receipt.document.sourcePath)
      void loadAddons('manual')
    } finally {
      if (createReqIdRef.current === reqId) {
        createInFlightRef.current = false
        if (mountedRef.current) setCreateBusy(false)
      }
    }
  }

  const selectedSource = playerTarget && selectedAttached && !rackError ? machineStreamSources.find((source) => source.addonId === selectedInstance.addon_id) : undefined
  const hasSelection = selectedModule !== null || selectedInstance !== null
  const showMachineStreamCard = (addonsObs.kind === 'value' && !showPast && !hasSelection) || selectedSource !== undefined || spectator !== null
  const scopedMachineSources = visibleMachineStreamSources(hasSelection, machineStreamSources, selectedSource, spectator)
  const browser = playerTarget && selectedModule !== null && isRunning(selectedModule) && selectedModule.enabled !== false
    ? selectedModule.browser : null
  // A commit for a known, running non-browser worker changes its readings.
  // While viewing a browser, keep the shared cache invalidated, and read those
  // rows when selected. New workers, lifecycle changes and asks still refresh.
  const needsRackRead = useEffectEvent((data: unknown) => {
    if (rackError || browser === null || !isRecord(data) || data.type !== 'workspace_dataset_changed'
      || data.dataset !== 'lane_addons' || typeof data.instance_id !== 'string') return true
    const changed = modules.find((item) => item.instance?.instance_id === data.instance_id)
    return changed === undefined || !isRunning(changed) || changed.browser !== null
  })
  useEffect(() => {
    wantRetainedRef.current = showPast || needsRetainedForLink
    if (canUseAddons && (showPast || needsRetainedForLink)) {
      void readLaneAddons('mount', { includeRetained: true })
    }
  }, [canUseAddons, showPast, needsRetainedForLink])

  useEffect(() => {
    const cached = resourceCache.peek<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY)
    if (canUseAddons && cached?.kind === 'value' && cached.stale) void readLaneAddons('sse')
    const retainedCached = resourceCache.peek<LaneAddonsPayload>(LANE_ADDONS_RETAINED_CACHE_KEY)
    if (canUseAddons && (showPast || needsRetainedForLink) && retainedCached?.kind === 'value' && retainedCached.stale) {
      void readLaneAddons('sse', { includeRetained: true })
    }
  }, [canUseAddons, selectedModule?.id, showPast, needsRetainedForLink])

  const readyPackageGroups = groupCatalogPackages(readyPackages)
  const registered = (packageId: string) => (configuration?.declarations ?? []).filter(declaration => {
    const owner = declaration.package?.id ?? instances.find(item => item.instance_id === declaration.instance_id)?.addon_id
    return owner === packageId
  })
  const draftSource = createDraft?.tomlEditedByHand ? null : createDraft?.source
  const draftPackage = createDraft?.packages.find(entry => draftSource?.kind === 'package'
    ? entry.carried === draftSource.packageName : entry.manifest_path === draftSource?.manifestPath.trim())
  const samePackage = draftPackage ? registered(draftPackage.id) : []
  const otherAddress = createDraft && !createDraft.tomlEditedByHand ? declarationInput(createDraft).otherAddress : null
  const workshopCatalog = offer?.planning && selectedInstance ? catalogOf(selectedInstance.instance_id, rows) : null
  const observedRuns = selectionMatches && workshopVisible && selectedInstance && !rackError
    ? workshopRuns(selectedInstance.instance_id, rows, !workshopUnavailable && observedWorkshop(selectedInstance.instance_id, payload?.coverage)
      ? selectedInstance : undefined)
    : []
  const decisions = selectionMatches && workshopVisible && selectedInstance && selectedModule?.installationId && !rackError
    ? workshopDecisions(selectedModule.installationId, scopedAsks.visible, observedRuns, selectedInstance)
    : undefined

  const renderReadyPackageRow = (entry: CatalogPackage) => html`
    <div key=${entry.manifest_path} className="la-package">
      <span style=${{ fontSize: 'var(--fs-12)', display: 'flex', flexDirection: 'column', minWidth: 0 }}>
        <strong>${entry.title}</strong>
        ${entry.description && html`<span>${entry.description}</span>`}
        ${entry.carried && html`<small>서버 내장 · ${entry.carried}</small>`}
        <span className="mono" title=${entry.revision}>${entry.id} @ ${/^[0-9a-f]{24,64}$/i.test(entry.revision) ? `${entry.revision.slice(0, 12)}…` : entry.revision}</span>
        ${registered(entry.id).length > 0 && html`<small>같은 패키지 ID로 ${registered(entry.id).length}개 등록됨</small>`}
        <span className="mono" title=${entry.manifest_path} style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>${entry.manifest_path}</span>
      </span>
      <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexShrink: 0 }}>
        ${canAdminAddons && html`
          <button
            type="button"
            className="btn-ghost"
            data-testid="addon-catalog-create-declaration"
            disabled=${createBusy}
            style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', whiteSpace: 'nowrap' }}
            onClick=${() => openCreateDeclaration(readyPackages, entry)}
          >
            등록 설정
          </button>
        `}
        <button type="button" className="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', whiteSpace: 'nowrap' }} onClick=${() => void handlePreviewManifest(entry)}>
          미리보기
        </button>
      </div>
    </div>
  `

  const openSpectator = (source: MachineStreamSource, opener: HTMLButtonElement) => {
    spectatorOpener.current = opener
    setSpectator(source)
    spectatorPanel.current?.focus()
  }

  const closeSpectator = () => {
    setSpectator(null)
    const opener = spectatorOpener.current
    if (opener?.isConnected) opener.focus()
    else spectatorPanel.current?.focus()
    spectatorOpener.current = null
  }

  const workerName = browser?.connections?.length === 1 ? browser.connections[0]?.space?.name : undefined
  const masterPane = html`
    <div className="rack-list">
      <div className="wka-h">
        <h2>Add-on</h2>
        <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
          ${canAdminAddons && html`
            <button
              type="button"
              className="btn-ghost"
              data-opens-detail
              data-testid="addon-new-declaration-btn"
              title="설치된 패키지를 이 작업 공간에 등록합니다"
              disabled=${createBusy}
              onClick=${() => void loadCatalog('register')}
            >
              + 등록
            </button>
          `}
          <button type="button" className="btn-ghost" title="사용할 수 있는 기능과 설치 위치를 확인합니다" data-opens-detail onClick=${() => void loadCatalog()}>패키지 탐색</button>
          <${RefreshButton} onRefresh=${() => { refreshImpact(); return loadAddons('manual') }} />
        </div>
      </div>

      ${props.entityId && addonsObs.kind === 'value' && html`
        ${exactWorker ? null : !addressedDeclared
          ? (needsRetainedForLink && retainedObs.kind === 'loading'
            ? html`<div className="dtable-absent" role="status" data-testid="addon-address-loading">
                보관된 Add-on 이력을 확인하는 중…
              </div>`
            : needsRetainedForLink && retainedObs.kind === 'failed'
              ? html`<div className="ap-error" role="alert" data-testid="addon-retained-error">
                  과거 이력 조회 실패: ${retainedObs.error.message}
                </div>`
              : addressedRetained
                ? html`<div className="wka-h" data-testid="addon-address-opened">
                    <h3>보관 이력 대상 · <span className="mono">${props.entityId}</span></h3>
                  </div>`
                : html`<div className="ap-error" role="alert" data-testid="addon-address-missing">
                    주소의 Add-on 설치 <span className="mono">${props.entityId}</span>을(를) 찾을 수 없습니다. 분리되었거나 이 작업 공간의 설치가 아닐 수 있습니다.
                  </div>`)
          : html`<div className="wka-h" data-testid="addon-address-opened"
              data-target-visible=${detailVisible && selectedModule?.installationId === addressedDeclaration.id}>
            <h3>원래 열었던 항목 · <span className="mono">${addressedDeclaration.id}</span></h3>
            <button type="button" className="btn-ghost" data-opens-detail
              aria-label=${`${addressedDeclaration.id} 다시 열기`}
              onClick=${() => props.onNavigate(settingsLink ? addonSettingsPath(addressedDeclaration.id)
                : entityPath(ROUTE.lanesAddons, addressedDeclaration.id))}>다시 열기</button>
          </div>`}
      `}

      <div className="la-views" role="group" aria-label="보기">
        <button type="button" className="btn-ghost" aria-pressed=${!showPast && !diagram} onClick=${() => { setDiagram(false); setShowPast(false) }}>현재</button>
        <button type="button" className="btn-ghost" aria-pressed=${!showPast && diagram} onClick=${() => { setDiagram(true); setShowPast(false) }}>연결도</button>
        <button type="button" className="btn-ghost" aria-pressed=${showPast} onClick=${() => setShowPast(true)}>
          ${retainedObs.kind === 'value' || past.length > 0 ? `과거 분리·실패 이력 (${past.length})` : '과거 분리·실패 이력'}
        </button>
      </div>
      ${!showPast && diagram && html`<p className="la-diagram-hint">${rackError
        ? '최신 상태를 읽지 못해 연결선을 숨겼습니다.'
        : '화살표는 결과를 받는 쪽을 가리킵니다. 항목을 선택하면 연결이 강조됩니다. 점선은 연결 상태를 확인하세요.'}</p>`}

      ${subscriptionsObs.kind === 'failed' && html`
        <div className="dtable-absent" role="status" data-testid="addon-subscriptions-unread">Keeper 구독을 읽지 못했습니다: ${subscriptionsObs.error.message}</div>
      `}

      ${!showPast && rack !== null && (modules.length > 0 || rack.refusedFiles.length > 0 || addonFilterActive) && html`
        <div
          data-testid="addon-filter-bar"
          style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', minWidth: 0, flexWrap: 'wrap' }}
        >
          <input
            ref=${filterInputRef}
            type="search"
            enterKeyHint="search"
            className="ap-input"
            data-shortcut-search="true"
            data-testid="addon-filter-input"
            aria-label="모듈 필터"
            placeholder="이름이나 용도로 찾기 (/)"
            value=${addonFilter}
            style=${{ flex: '1 1 160px', minWidth: 0 }}
            onInput=${(event: SyntheticEvent<HTMLInputElement>) => {
              setAddonFilter(event.currentTarget.value)
            }}
            onKeyDown=${(event: SyntheticEvent<HTMLInputElement> & { readonly nativeEvent: KeyboardEvent }) => {
              if (!isDismissEscape(event.nativeEvent)) return
              event.nativeEvent.preventDefault()
              event.stopPropagation()
              event.nativeEvent.stopPropagation()
              if (addonFilter !== '') setAddonFilter('')
              event.currentTarget.blur()
            }}
          />
          ${addonFilterActive && html`
            <button
              type="button"
              className="btn-ghost"
              data-testid="addon-filter-clear"
              style=${{ flex: 'none', whiteSpace: 'nowrap' }}
              onClick=${() => {
                setAddonFilter('')
                filterInputRef.current?.focus()
              }}
            >지우기</button>
          `}
          <span
            data-testid="addon-filter-count"
            role="status"
            aria-live="polite"
            style=${{ flex: 'none', whiteSpace: 'nowrap', fontSize: 'var(--fs-11)', color: 'var(--fg-3)', fontVariantNumeric: 'tabular-nums' }}
          >${addonFilterActive ? `${visibleModules.length} / ${modules.length}` : `${modules.length}개`}</span>
        </div>
      `}

      ${addonsObs.kind === 'failed'
        ? html`<div className="ap-error" role="alert">Add-on 조회 실패: ${addonsObs.error.message}</div>`
        : !showPast
          ? filteredRack === null
            ? html`<div className="dtable-absent">${addonsObs.kind === 'loading' ? '불러오는 중…' : '선언된 Add-on이 없습니다.'}</div>`
            : html`<${AddonRackView} rack=${filteredRack} configuration=${configuration} subscriptions=${subscriptions}
                completeRack=${rack ?? undefined} diagram=${diagram} stale=${!!rackError}
                subscriptionsReadAt=${subscriptionsObs.kind === 'value' ? subscriptionsObs.updatedAt : null}
                subscriptionEditing=${selectionMatches ? subscriptionEditing : null}
                onDeclarationRemoved=${canAdminAddons ? () => void loadAddons('manual') : null}
                allowQuestions=${canWriteWorkspaceContent(session) && !rackError}
                selectedModuleId=${selectedModule?.id ?? null}
                kbdActiveModuleId=${kbdModuleId}
                filterActive=${addonFilterActive}
                onClearFilter=${() => {
                  setAddonFilter('')
                  filterInputRef.current?.focus()
                }}
                onSelect=${(id: string) => {
                  const next = modules.find(module => module.id === id)
                  if (settingsLink && next?.installationId && workshopOffer(actionSchemaOf(next.instance?.action_schema))) {
                    props.onNavigate(entityPath(ROUTE.lanesAddons, next.installationId))
                    return
                  }
                  setSelectedModuleId(id)
                  setKbdModuleId(null)
                  setCreatedSelectSourcePath(null)
                  setAttachedSelectId(null)
                }} />`
          : html`
            ${retainedObs.kind === 'value' && retainedObs.refreshError !== undefined && html`
              <div className="ap-error" role="alert" data-testid="addon-retained-error">
                과거 이력을 갱신하지 못해 이전 기록을 표시합니다. ${retainedObs.refreshError.message}
              </div>
            `}
            ${past.length === 0
              ? retainedObs.kind === 'failed'
                ? html`<div className="ap-error" role="alert" data-testid="addon-retained-error">과거 이력 조회 실패: ${retainedObs.error.message}</div>`
                : addonsObs.kind === 'loading' || retainedObs.kind === 'loading'
                  ? html`<div className="dtable-absent" role="status">불러오는 중…</div>`
                  : html`<div className="dtable-absent">지난 기록이 없습니다.</div>`
              : html`
            <${VirtualList}
              key="past"
              navRef=${pastListRef}
              selectedKey=${selectedInstance?.instance_id ?? null}
              keyboardNavigation=${true}
              getItemKey=${(inst: LaneAddonInstanceRow) => inst.instance_id}
              items=${past}
              estimateSize=${64}
              height=${Math.min(520, Math.max(120, past.length * 68))}
              ariaLabel="Add-on 인스턴스 목록"
              renderItem=${(inst: LaneAddonInstanceRow) => {
                const isSel = selectedInstance?.instance_id === inst.instance_id
                return html`
                  <button
                    type="button"
                    data-instance-id=${inst.instance_id}
                    aria-pressed=${isSel}
                    data-opens-detail
                    onClick=${() => setSelectedId(inst.instance_id)}
                    onFocus=${(e: ReactFocusEvent<HTMLButtonElement>) => {
                      if (!isSel && e.relatedTarget instanceof HTMLElement && e.currentTarget.closest('.vlist')?.contains(e.relatedTarget)) {
                        setSelectedId(inst.instance_id)
                      }
                    }}
                    style=${{
                      width: '100%',
                      marginBottom: 'var(--sp-2)',
                      textAlign: 'left',
                      padding: 'var(--sp-2)',
                      background: isSel ? 'var(--bg-4)' : 'var(--bg-2)',
                      border: '1px solid var(--line-quiet)',
                      borderRadius: 'var(--radius-sm)',
                      cursor: 'pointer',
                      display: 'flex',
                      justifyContent: 'space-between',
                      alignItems: 'center',
                      gap: 'var(--sp-2)',
                    }}
                  >
                    <div style=${{ minWidth: 0 }}>
                      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${inst.title}</div>
                      <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }} title=${`${inst.instance_id} · seq ${inst.observation_seq}`}>
                        ${shortIdentifier(inst.instance_id)} · 관측 ${inst.rows_count}건
                      </div>
                    </div>
                    <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: inst.runtime_presence === 'live' ? 'var(--ok-fg)' : 'var(--fg-3)' }} title=${`${inst.runtime_presence ?? 'retained'} / ${inst.phase?.kind ?? 'unknown'}`}>
                      ${inst.runtime_presence === 'live' ? '실행 중' : '보관됨'}
                    </span>
                  </button>
                `
              }}
            />
          `}
          `}
    </div>
  `

  const inspected = !rackError && selectionMatches && selectedModule?.declared
    ? configuration?.declarations.find(declaration => declaration.id === selectedModule.installationId)
    : undefined
  const target = inspected ? impactTarget(inspected) : null
  // Only explicit null identifies a manual attach. A missing owner may mean we cannot read it.
  const manual = selectedAttached && selectedModule?.installationId === null && selectedInstance?.configuration === null
  const owner = selectedInstance ? configurationOf(selectedInstance) : null
  const linkedWorker = target !== null && !!inspected && inspected.enabled && selectedInstance !== null
    && inspected.application.kind === 'applied' && inspected.application.instance_id === selectedInstance.instance_id
    && inspected.instance_id === selectedInstance.instance_id && inspected.applied_revision === target.desired_revision
    && owner?.id === inspected.id && owner.revision === target.desired_revision
  const serving = linkedWorker && isServingWorker(selectedInstance)
  const palettePackage = inspected?.package?.id === THEME_STUDIO_PACKAGE || selectedInstance?.addon_id === THEME_STUDIO_PACKAGE
  const paletteSchedule = canAdminAddons && session.kind === 'signed_in' && inspected && privateStudio(inspected)
    ? { operator: session.accountId, canCompose: playerTarget && selectedSchema !== null && selectedInstance !== null
      && isLivePaletteStudio(inspected, selectedInstance) && canComposePalette(selectedInstance) }
    : undefined
  const canSendCommand = !palettePackage || paletteSchedule?.canCompose
  const pages = !rackError && selectionMatches && selectedInstance && (manual || serving)
    ? currentPages(selectedInstance, rows) : []
  // Replace the panel when the installation or its live page changes. A peer
  // edit or an explicit reread only invalidates the connections inside it.
  const installationKey = [epoch, target, inspected?.instance_id, inspected?.applied_revision, selectedInstance?.incarnation, pages]
  const impactKey = target && configuration && JSON.stringify([
    ...installationKey, impactRead, configuration.complete,
    configuration.declarations.map(item => [item.id, item.source_revision, item.desired_revision]),
  ])
  const historyMatches = showPast && selectedInstance?.runtime_presence === 'retained'
    && (selectedId !== null ? selectedId === selectedInstance.instance_id
      : props.entityId === undefined || props.entityId === selectedInstance.instance_id
        || (addressedDeclared && owner?.id === props.entityId && addressedInstanceId === selectedInstance.instance_id))
  const manualLogs = manual || (historyMatches && selectedInstance.configuration === null)
  const logId = manualLogs ? selectedInstance?.instance_id : historyMatches ? owner?.id : selectedModule?.installationId
  const selectedLogRun = selectedInstance && (manualLogs || historyMatches || linkedWorker)
    ? selectedInstance.instance_id : null
  const moduleFacts = !rackError && selectionMatches && selectedModule !== null && rack !== null && html`
    <${AddonModuleFacts} module=${selectedModule} rack=${rack} subscriptions=${subscriptions} subscriptionEditing=${subscriptionEditing}
      pendingRun=${selectedDeclaredRun !== null && selectedDeclaredRun !== selectedModule.runId ? selectedDeclaredRun : null} />
  `

  // The operator can choose records before turning the quiz on. A past
  // worker can still be on the rack but no longer holds a live grant.
  const studyRecords = isRecord(inspected?.package?.presentation?.study) || (study?.kind === 'study' && serving)
  const declarationCard = selectionMatches && selectedModule !== null && rack !== null && selectedModule.sourcePath !== null && selectedModule.enabled !== null && canAdminAddons && html`
    <${AddonDeclarationCard}
      key=${declarationKey}
      sourcePath=${selectedModule.sourcePath}
      installationId=${selectedModule.installationId ?? undefined}
      impactTarget=${target}
      impactKey=${impactKey}
      isWebhookPackage=${selectedModule.isWebhookPackage}
      studyRecords=${studyRecords}
      studyFileVersions=${studyRecords && offersFileVersions(inspected?.package)}
      guided=${true}
      settingsLink=${settingsLink}
      enabled=${selectedModule.enabled}
      listedRevision=${selectedModule.sourceRevision}
      lateSaves=${lateDeclarationSaves}
      run=${{
        applied: selectedModule.runId,
        known: knownRunIds,
        moveOf: (targetRun: string, fileRun: string | null) => runMoveOf(selectedModule, targetRun, rack, fileRun),
        onRead: (run: string | null) => {
          if (declarationKey === null) return
          setDeclaredRuns((held) => (held.get(declarationKey) === run ? held : new Map(held).set(declarationKey, run)))
        },
        subscribers: subscribedKeepers((subscriptions ?? []).filter((link) => link.moduleId === selectedModule.id && !link.runUnknown)),
      }}
      inputs=${{
        workerBinding: selectedModule.live ? selectedModule.instance?.binding ?? null : null,
        candidatesOf: (runId: string) => inputCandidatesOf(selectedModule.installationId, runId, rack),
        visibility: selectedModule.wiring !== null && selectedModule.wiring.ok ? selectedModule.wiring.value.visibility : null,
      }}
      onSaved=${(cardGone: boolean) => {
        if (cardGone) setLateDeclarationSaves((count) => count + 1)
        void loadAddons('manual')
      }}
    />
  `

  const guide = !rackError && selectionMatches && selectedModule && html`
    <${AddonSetup} key=${JSON.stringify([epoch, workshopEndpoint.value, selectedModule.id, selectedInstance?.incarnation])} module=${selectedModule}
      epoch=${epoch} admin=${canAdminAddons} settings=${settingsFirst} workshop=${!!offer && !routesThroughHost}
      outlets=${!routesThroughHost ? workshopCatalog?.outlets : undefined} />
  `
  const observeButton = !rackError && playerTarget && selectedInstance && isServingWorker(selectedInstance)
    && canWriteWorkspaceContent(session) && restartRequest === null && selectedModule?.enabled !== false && html`
      <button type="button" className="btn-ghost" title="이 Add-on에 최신 정보를 요청합니다"
        disabled=${observingIds.has(selectedInstance.instance_id)}
        aria-busy=${observingIds.has(selectedInstance.instance_id)}
        onClick=${() => void handleObserve(selectedInstance.instance_id)}>${observingIds.has(selectedInstance.instance_id) ? '갱신하는 중…' : '상태 갱신'}</button>
    `
  function showSettings() {
    const panel = workshopPanel.current
    if (!panel) return
    panel.open = true
    panel.querySelector('summary')?.focus()
    panel.scrollIntoView?.({ block: 'nearest' })
  }
  const examples = advancedSchema && selectedInstance && actionVariants(advancedSchema)
    ?.map(actionTitle).filter(title => title !== null).slice(0, 3)
  const commands = !rackError && workshopTarget && selectedInstance && advancedSchema && canSendCommand && html`
    <${AddonSection} key=${`commands:${selectedInstance.instance_id}`} title=${offer ? '제작 관리 명령' : '작업 실행'}
      hint=${offer ? '기존 작업의 배정과 검수를 관리하거나 세부 조건으로 의뢰합니다.'
        : examples?.length ? examples.join(' · ') : 'Add-on에 보낼 요청을 작성합니다.'}>
      <${LaneAddonActionForm} key=${JSON.stringify([epoch, selectedInstance.instance_id, selectedInstance.incarnation])}
        schema=${advancedSchema} unavailable=${commandUnavailable}
        onSubmit=${(action: Record<string, unknown>) => handleInvokeAction(selectedInstance, action)}
        onInvalid=${(message: string) => setBanner({ kind: 'err', text: `입력값을 확인하세요. ${message}` })} />
    <//>
  `
  // Lead with the active tool. If its worker or settings are unavailable,
  // keep the installation details visible for diagnosis.
  const studying = study?.kind === 'study' && serving
  const inWorkshopSettings = workshopVisible && !!guide
  const guided = studying || paletteSchedule !== undefined
  const infoInSettings = inWorkshopSettings || (guided && !!guide)
  const openGuidedSettings = guided && settingsFirst
  const schedules = study?.kind !== 'study' && !rackError && selectionMatches && selectedModule?.installationId
    && (!palettePackage || paletteSchedule !== undefined) && html`
      <div className="la-schedule">
        <${AddonSchedulesCard} key=${JSON.stringify(['schedules', epoch, selectedModule.installationId, paletteSchedule?.operator])}
          installationId=${selectedModule.installationId} canAdmin=${canAdminAddons} paletteSchedule=${paletteSchedule}
          onChanged=${refreshImpact} />
      </div>
    `
  // A second queue above the editor moves the field whenever a model resumes.
  // Keep unmatched waits and host failures visible, even with an older worker.
  const waits = selectedInstance?.host_requests?.waiting
  const queueInSettings = inWorkshopSettings && !selectedInstance?.host_requests?.issue
    && Array.isArray(waits) && waits.length > 0
    && observedRuns.filter(run => run.progress.modelWait).length === waits.length
  // A refresh marks both previous values stale. Keep the focused button and
  // card mounted, but never navigate on that reading until both are current.
  const askCards = playerTarget && selectedInstance && canAdminAddons
    && addonsObs.kind === 'value' && asksObs.kind === 'value' && !asksObs.refreshError
    ? { targets: waitingAskCards(selectedInstance, shownAsks), refreshing: addonsObs.stale || asksObs.stale }
    : undefined
  const queue = !rackError && selectedInstance && html`
    <${AddonHostStatus} instance=${selectedInstance} askCards=${askCards} refresh=${() => void loadAddons('manual')}
      retryBinding=${playerTarget && canWriteWorkspaceContent(session) && restartRequest === null
        && selectedModule?.enabled !== false ? () => void handleObserve(selectedInstance.instance_id) : undefined}
      retrying=${observingIds.has(selectedInstance.instance_id)} />`
  const installationInfo = html`
    ${canAdminAddons && (selectionMatches || historyMatches) && logId && html`
      <${AddonInstallationLogs} key=${JSON.stringify([epoch, selectedPastInstanceId, manualLogs, logId])}
        installationId=${logId} manual=${manualLogs} selectedInstanceId=${selectedLogRun} />
    `}
    ${detailVisible && target && html`
      <${InstalledChanges} key=${JSON.stringify(installationKey)} target=${target} wiring=${impactKey}
        serving=${serving} pages=${pages} />
    `}
    ${inspected && !target && html`<p className="la-notice">설치 버전을 확인할 수 없어 기능과 연결을 표시할 수 없습니다.</p>`}
  `
  const preferences = html`
    ${(guide || declarationCard || settingsFirst) && html`
      <${AddonSection} panel=${workshopPanel} key=${JSON.stringify(['settings', epoch, selectedModule?.id, settingsFirst])}
        title="연결과 설정" hint=${canAdminAddons && declarationCard
          ? infoInSettings ? '담당자 연결, 설치 상태와 로그를 확인하고 사용 여부를 바꿉니다.'
            : '사용 여부를 바꾸거나 다음 작업을 받을 담당자를 확인합니다.'
          : '다음 작업을 받을 담당자와 연결된 경로를 확인합니다.'}
        opened=${settingsFirst || selectedModule?.lamp === 'trouble' || selectedModule?.enabled === false}>
        ${guide}
        ${infoInSettings && installationInfo}
        ${queueInSettings && queue}
        ${settingsFirst && !isAdmin ? html`<div role="status">Add-on 설정은 관리자만 열 수 있습니다.</div>` : declarationCard}
      <//>
    `}
  `
  const asksPanel = asksObs.kind === 'value' && shownAsks.length > 0 && html`
    <div className="wka-card" data-testid="lane-addon-asks-panel" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', borderColor: 'var(--warn-border)' }}>
      <div className="wka-h">
        <h2>열린 Add-on 질문 (${shownAsks.length})</h2>
      </div>
      ${!isAdmin && html`
        <div className="dtable-absent" data-testid="addon-ask-admin-locked" role="status">공유된 질문을 읽을 수 있습니다. 답은 운영자만 보낼 수 있습니다.</div>
      `}
      ${shownAsks.map((ask) => {
        const key = addonAskKey(ask)
        const anchor = askCards?.targets.get(ask.ask_id)?.anchor
        if (ask.study) return html`
          <${StudyInvite} key=${key} ask=${ask} anchor=${anchor} disabled=${!canAdminAddons || asksObs.stale} />
        `
        const decision = decisions?.get(ask.ask_id)
        const replacing = decisions && selectedInstance && !matchesAnswerWorker(ask, selectedInstance)
        const preview = replacing ? html`
          <p role="status">질문을 받을 워커가 바뀌었습니다. 작업실을 다시 확인한 뒤 답해 주세요.
            <button type="button" className="lw-link" onClick=${() => void loadAddons('manual')}>다시 확인</button>
          </p>` : decision && selectedInstance && offer && html`
          <${DecisionPreview} key=${JSON.stringify([epoch, selectedInstance.incarnation, decision.run.id])} run=${decision.run} original=${decision.original}
            target=${{ epoch, instance: selectedInstance, offer, catalog: workshopCatalog, library: libraryOf(selectedInstance.instance_id, rows),
              enabled: canUseAddons && workshopUnavailable === null && observedWorkshop(selectedInstance.instance_id, payload?.coverage),
              refresh: () => void loadAddons('manual') }} />`
        return html`
          <${AddonAskCard}
            key=${key} anchor=${decision?.anchor ?? anchor} preview=${preview} reply=${decision?.reply}
            ask=${ask}
            canAnswer=${canAdminAddons && !replacing}
            ownScreen=${boardOfAsk(ask)}
            onRecorded=${(notice: string | null) => {
              if (mountedRef.current && isEpochCurrent(epoch)) setBanner(notice === null ? null : { kind: 'err', text: notice })
            }}
          />
        `
      })}
      ${scopedAsks.otherCount > 0 && html`
        <div className="dtable-absent" data-testid="lane-addon-other-asks-note" style=${{ fontSize: 'var(--fs-11)' }}>
          다른 모듈에 열린 질문 ${scopedAsks.otherCount}건이 있습니다.
        </div>
      `}
    </div>
  `
  const detailPane = html`
    <div className="la-detail">
      ${catalogPending && html`<p role="status" className="la-instructions">등록할 패키지를 확인하고 있습니다.</p>`}
      ${canAdminAddons && createDraft !== null && html`
        <div className="wka-card" data-testid="addon-create-declaration-panel" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
          <div className="wka-h">
            <h2 tabIndex=${-1} ref=${formHeading}>Add-on 등록</h2>
            <button type="button" className="btn-ghost" disabled=${createBusy} onClick=${closeCreateDeclaration}>취소</button>
          </div>
          <p className="la-instructions">패키지를 선택하면 설치 ID와 파일 이름을 채웁니다. 다른 Add-on과 결과를 주고받으려면 같은 실행 그룹을 선택하세요.</p>
          ${otherAddress && html`
            <p className="la-notice la-existing" role="status">
              기본 연결을 쓰려면 설치 ID는 ${draftPackage?.carried}, 실행 그룹은 ${otherAddress.run_id}로 지정하세요.
              ${otherAddress.arguments.length > 0 && '다른 주소를 쓰면 실행 인자를 직접 입력해야 합니다.'}
            </p>
          `}
          ${samePackage.length > 0 && html`
            <p className="la-notice la-existing" role="status">이미 등록된 설치 ID는 ${samePackage.map(d => d.id).join(', ')}입니다. 새로 등록하면 같은 이름의 도구가 겹칠 수 있습니다.</p>
          `}
          ${createDraft.lastPackageName === null && html`
            <p className="la-notice la-existing" role="status">
              이 작업 공간에는 쓸 수 있는 서버 내장 패키지가 없습니다. 서버가 도는 컴퓨터의 작업 공간 폴더에서 <code className="mono">masc carried-addon-setup --declared</code> 명령을 실행하고 <b>+ 등록</b>을 다시 누르세요.
            </p>
          `}
          <div className="la-creation">
            <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              <span>패키지 지정</span>
              <select
                className="ap-select"
                aria-label="패키지 지정 방식"
                value=${createDraft.source.kind}
                disabled=${createBusy}
                onChange=${(e: SyntheticEvent) => {
                  const kind = (e.currentTarget as HTMLSelectElement).value === 'package' ? 'package' : 'manifest_path'
                  updateCreateDraft((prev) => {
                    if (kind === 'package') {
                      if (prev.lastPackageName === null) return prev
                      const nextId = prev.idEditedByHand ? prev.id : suggestedInstallationId(prev.lastPackageName, takenDeclarationIds)
                      return {
                        ...prev,
                        id: nextId,
                        fileName: prev.fileNameEditedByHand ? prev.fileName : declarationFileNameOf(nextId),
                        source: { kind: 'package', packageName: prev.lastPackageName },
                      }
                    }
                    const nextId = !prev.idEditedByHand && prev.lastManifestBaseId !== null
                      ? suggestedInstallationId(prev.lastManifestBaseId, takenDeclarationIds)
                      : prev.id
                    return {
                      ...prev,
                      id: nextId,
                      fileName: prev.fileNameEditedByHand ? prev.fileName : declarationFileNameOf(nextId),
                      source: { kind: 'manifest_path', manifestPath: prev.lastManifestPath, runsOnHost: false },
                    }
                  })
                }}
              >
                <option value="manifest_path">파일 경로로 찾기</option>
                <option value="package" disabled=${createDraft.lastPackageName === null}>서버 내장 패키지</option>
              </select>
            </label>
            ${createDraft.source.kind === 'package'
              ? html`
                  <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                    <span>내장 패키지</span>
                    <select
                      aria-label="내장 패키지"
                      className="ap-select mono"
                      value=${createDraft.source.packageName}
                      disabled=${createBusy}
                      onChange=${(e: SyntheticEvent) => {
                        const selected = (e.currentTarget as HTMLSelectElement).value
                        if (!createDraft.packages.some(entry => entry.carried === selected)) return
                        updateCreateDraft((prev) => {
                          const nextId = prev.idEditedByHand ? prev.id : suggestedInstallationId(selected, takenDeclarationIds)
                          return {
                            ...prev,
                            id: nextId,
                            fileName: prev.fileNameEditedByHand ? prev.fileName : declarationFileNameOf(nextId),
                            lastPackageName: selected,
                            source: { kind: 'package', packageName: selected },
                          }
                        })
                      }}
                    >
                      ${createDraft.packages.map(({ carried }) => carried && html`<option key=${carried} value=${carried}>${carried}</option>`)}
                    </select>
                  </label>
                `
              : html`
                  <label className="la-manifest" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                    <span>설명 파일 경로 (lane.toml)</span>
                    <input
                      type="text"
                      className="mono"
                      list=${createManifestListId}
                      aria-label="매니페스트 경로"
                      spellCheck=${false}
                      autoCapitalize="off"
                      placeholder="/path/to/lane.toml"
                      value=${createDraft.source.manifestPath}
                      disabled=${createBusy}
                      onInput=${(e: SyntheticEvent) => {
                        const manifestPath = (e.currentTarget as HTMLInputElement).value
                        updateCreateDraft((prev) => ({
                          ...prev,
                          lastManifestPath: manifestPath,
                          lastManifestBaseId: prev.packages.find(entry => entry.manifest_path === manifestPath)?.id ?? null,
                          // The operator allowed the file named before, not this one.
                          source: { kind: 'manifest_path', manifestPath, runsOnHost: false },
                        }))
                      }}
                      style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-edge-border)', borderRadius: 'var(--radius-sm)' }}
                    />
                    <datalist id=${createManifestListId}>
                      ${createDraft.packages.filter((entry) => entry.carried === undefined).map((entry) => html`<option key=${entry.manifest_path} value=${entry.manifest_path}></option>`)}
                    </datalist>
                  </label>
                  <div style=${{ gridColumn: '1 / -1' }}>
                    <label style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
                      <input
                        type="checkbox"
                        data-testid="addon-create-runs-on-host"
                        aria-describedby=${createRunsOnHostHintId}
                        checked=${createDraft.source.runsOnHost}
                        disabled=${createBusy}
                        onChange=${(e: SyntheticEvent) => {
                          const runsOnHost = (e.currentTarget as HTMLInputElement).checked
                          updateCreateDraft((prev) => prev.source.kind === 'manifest_path'
                            ? { ...prev, source: { ...prev.source, runsOnHost } }
                            : prev)
                        }}
                      />
                      <span>이 컴퓨터에서 직접 실행하도록 허용</span>
                    </label>
                    <p id=${createRunsOnHostHintId} className="la-instructions">컨테이너 없이 실행하는 패키지(host_process)는 이 칸을 켜야 시작합니다. 켜면 이 설명 파일이 가리키는 프로그램이 서버를 켠 사람의 권한으로 실행됩니다. Keeper가 고칠 수 없는 파일일 때만 켜세요.</p>
                  </div>
                `}
            <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              <span>설치 ID</span>
              <input
                type="text"
                className="mono"
                aria-label="설치 id"
                spellCheck=${false}
                autoCapitalize="off"
                placeholder="my-addon"
                value=${createDraft.id}
                disabled=${createBusy}
                onInput=${(e: SyntheticEvent) => {
                  const id = (e.currentTarget as HTMLInputElement).value
                  updateCreateDraft((prev) => ({
                    ...prev,
                    id,
                    idEditedByHand: true,
                    fileName: prev.fileNameEditedByHand ? prev.fileName : declarationFileNameOf(id),
                  }))
                }}
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-edge-border)', borderRadius: 'var(--radius-sm)' }}
              />
            </label>
            <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              <span>파일 이름 (.toml)</span>
              <input
                type="text"
                className="mono"
                aria-label="선언 파일 이름"
                spellCheck=${false}
                autoCapitalize="off"
                placeholder="my-addon.toml"
                value=${createDraft.fileName}
                disabled=${createBusy}
                onInput=${(e: SyntheticEvent) => {
                  const fileName = (e.currentTarget as HTMLInputElement).value
                  setCreateError(null)
                  setCreateDraft((prev) => (prev === null ? null : { ...prev, edited: true, fileName, fileNameEditedByHand: true }))
                }}
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-edge-border)', borderRadius: 'var(--radius-sm)' }}
              />
            </label>
            <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              <span>실행 그룹</span>
              <input
                type="text"
                className="mono"
                list=${createRunListId}
                aria-label="묶음 run_id"
                spellCheck=${false}
                autoCapitalize="off"
                placeholder=${DEFAULT_RUN_ID}
                value=${declarationInput(createDraft).runId}
                disabled=${createBusy}
                onInput=${(e: SyntheticEvent) => {
                  const runId = (e.currentTarget as HTMLInputElement).value
                  updateCreateDraft((prev) => ({ ...prev, runId }))
                }}
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-edge-border)', borderRadius: 'var(--radius-sm)' }}
              />
              <datalist id=${createRunListId}>
                ${knownRunIds.map((runId) => html`<option key=${runId} value=${runId}></option>`)}
              </datalist>
            </label>
          </div>
          ${draftSource && html`<${RegistrationPreview} epoch=${epoch} source=${draftSource} entry=${draftPackage} preview=${preview} />`}
          ${creatingVst && !createDraft.tomlEditedByHand && html`
            <label className="ap-field">
              <span>VST 스냅샷 파일 경로</span>
              <input className="ap-input mono" type="text" placeholder="/…/snapshot.json" required
                aria-describedby=${createVstPathHintId}
                spellCheck=${false} autoCapitalize="off" autoCorrect="off"
                value=${createDraft.vstSnapshotPath} disabled=${createBusy}
                onInput=${(e: SyntheticEvent) => {
                  const vstSnapshotPath = (e.currentTarget as HTMLInputElement).value
                  updateCreateDraft(prev => ({ ...prev, vstSnapshotPath }))
                }}
              />
            </label>
            <small id=${createVstPathHintId} className="la-instructions">
              상대 경로는 선언 파일이 있는 폴더에서 시작합니다. ~는 홈 폴더로 바뀌지 않습니다.
            </small>
          `}
          ${draftSource?.kind === 'manifest_path' && draftSource.manifestPath.trim() && html`
            <${SnapshotRegistration} value=${draftSource.snapshot} disabled=${createBusy}
              change=${(snapshot: InitialSnapshot | undefined) => updateCreateDraft(prev =>
                prev.source.kind === 'manifest_path' && prev.source.manifestPath === draftSource.manifestPath
                  ? { ...prev, source: { ...prev.source, snapshot } } : prev)} />
          `}
          ${creatingQuiz && !createDraft.tomlEditedByHand && html`
            <${StudyInstallFields} settings=${createDraft.study} disabled=${createBusy}
              onChange=${(study: StudyInstall) => updateCreateDraft((prev) => ({ ...prev, study }))} />
          `}
          <details className="la-source">
          <summary>고급 설정 · 자동으로 만든 설정 파일 확인 및 수정</summary>
          <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
            <span>등록할 설정 (TOML)</span>
            <textarea
              rows=${8}
              className="mono"
              aria-label="새 선언 TOML"
              data-testid="addon-create-declaration-toml"
              value=${createDraft.sourceText}
              disabled=${createBusy}
              onInput=${(e: SyntheticEvent) => {
                const sourceText = (e.currentTarget as HTMLTextAreaElement).value
                setCreateError(null)
                setCreateDraft((prev) => (prev === null ? null : { ...prev, edited: true, sourceText, tomlEditedByHand: true }))
              }}
              style=${{ padding: 'var(--sp-2)', fontSize: 'var(--fs-11)', background: 'var(--bg-0)', border: '1px solid var(--input-edge-border)', borderRadius: 'var(--radius-sm)' }}
            />
          </label>
          </details>
          ${createDraft.tomlEditedByHand && html`
            <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
              <span>직접 수정한 TOML을 저장합니다. 위 항목에 따른 자동 입력과 미리보기는 중지했습니다.</span>
              <button
                type="button"
                className="btn-ghost"
                disabled=${createBusy}
                style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', whiteSpace: 'nowrap' }}
                onClick=${() => {
                  setCreateError(null)
                  setCreateDraft((prev) => (prev === null ? null : {
                    ...prev,
                    tomlEditedByHand: false,
                    sourceText: buildInitialDeclarationToml(declarationInput(prev)),
                  }))
                }}
              >
                초안 다시 채우기
              </button>
            </div>
          `}
          ${createError !== null && html`
            <div role="alert" className="ap-error" data-testid="addon-create-declaration-error" style=${{ overflowWrap: 'anywhere' }}>
              ${createError}
            </div>
          `}
          <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
              ${!createBusy && createBlockedReason !== null ? createBlockedReason
                : draftSource?.kind === 'manifest_path' && draftSource.snapshot
                  ? '꺼진 상태로 등록합니다. 입력 파일을 확인한 뒤 켜세요.'
                  : '설정 파일을 저장합니다. 서버가 읽고 나면 자동으로 실행될 수 있습니다.'}
            </span>
            <button
              type="button"
              className="btn-primary"
              data-testid="addon-create-declaration-submit"
              disabled=${createBlockedReason !== null}
              title=${createBlockedReason ?? undefined}
              onClick=${() => void handleCreateDeclaration()}
            >
              ${createBusy ? '등록 중…' : '설정 저장 및 등록'}
            </button>
          </div>
        </div>
      `}

      ${catalog && html`
        <div className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
          <div className="wka-h">
            <h2 tabIndex=${-1} ref=${catalogHeading}>설치된 패키지 (${readyPackageGroups.length})</h2>
            <button type="button" className="btn-ghost" onClick=${closeCatalog}>닫기</button>
          </div>
          <p className="la-instructions">등록하지 않은 패키지와 이전 버전도 표시합니다.${canAdminAddons && ' 미리보기에서 세부 정보를 확인하거나 등록 없이 실행할 수 있습니다.'}</p>
          <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
            ${readyPackageGroups.map((group) => group.older.length === 0
              ? renderReadyPackageRow(group.primary)
              : html`
                  <div key=${group.id} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                    ${renderReadyPackageRow(group.primary)}
                    <details data-testid="addon-catalog-older-versions" style=${{ marginLeft: 'var(--sp-2)' }}>
                      <summary style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)', cursor: 'pointer' }}>
                        다른 버전 (${group.older.length})
                      </summary>
                      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', marginTop: 'var(--sp-1)' }}>
                        ${group.older.map(renderReadyPackageRow)}
                      </div>
                    </details>
                  </div>
                `)}
            ${readyPackages.length === 0 ? html`<div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>설치된 패키지가 없습니다.</div>` : ''}
          </div>
          ${unverifiedPackages.length > 0 && html`
            <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', borderTop: '1px solid var(--line-quiet)', paddingTop: 'var(--sp-2)' }}>
              <div style=${{ fontSize: 'var(--fs-11)', fontWeight: 600 }}>이미지를 확인할 수 없는 패키지 (${unverifiedPackages.length})</div>
              ${unverifiedPackages.map((entry) => html`
                <div key=${entry.manifest_path} role="status" data-testid="addon-catalog-image-unverified" style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
                  <span style=${{ fontSize: 'var(--fs-12)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', minWidth: 0 }}>
                    <strong>${entry.title}</strong>
                    <span className="mono" style=${{ overflowWrap: 'anywhere' }}>${entry.id} @ ${entry.revision}</span>
                    <span style=${{ color: 'var(--err-fg)', overflowWrap: 'anywhere' }}>⚠ 이미지를 확인할 수 없음 · ${entry.imageIssue}</span>
                    <span className="mono" style=${{ color: 'var(--fg-2)', overflowWrap: 'anywhere' }}>${entry.manifest_path}</span>
                  </span>
                  <button type="button" className="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', flexShrink: 0, whiteSpace: 'nowrap' }} onClick=${() => void handlePreviewManifest(entry)}>
                    미리보기
                  </button>
                </div>
              `)}
            </div>
          `}
          ${catalog.issues.length > 0 && html`
            <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', borderTop: '1px solid var(--line-quiet)', paddingTop: 'var(--sp-2)' }}>
              <div style=${{ fontSize: 'var(--fs-11)', fontWeight: 600 }}>거절된 매니페스트 (${catalog.issues.length})</div>
              ${catalog.issues.map((entry, idx) => html`<div key=${`i-${idx}`} style=${{ fontSize: 'var(--fs-11)', color: 'var(--err-fg)' }}>⚠ ${entry.path}: ${entry.message}</div>`)}
            </div>
          `}
          ${previewPending && html`<p role="status" className="la-instructions">선택한 패키지의 실행 조건을 확인하고 있습니다.</p>`}
          ${preview && html`
            <div style=${{ borderTop: '1px solid var(--line-quiet)', paddingTop: 'var(--sp-2)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
              <h3 tabIndex=${-1} ref=${previewHeading}>미리보기 · ${preview.package.title} (${preview.execution.kind})</h3>
              <${ImpactChanges} mode="preview" impact=${preview.impact} />
              ${canAdminAddons
                ? html`
                    ${palettePreview ? html`
                      <p className="la-instructions">팔레트는 운영자 전용으로 등록한 뒤 만들 수 있습니다. 작업 공간의 기록은 읽지 않습니다.</p>
                    ` : html`
                    <p className="la-instructions">등록하면 설정 파일과 메뉴가 생깁니다. 등록 없이 실행하면 워커만 시작합니다.</p>
                    <details className="la-source" key=${preview.manifest_path}>
                    <summary>실행에 사용할 입력 · ${bindingText === EMPTY_BINDING_TEXT ? '기본 설정' : '직접 수정한 값 사용'}</summary>
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                      <span>입력 연결 (JSON) · 등록 없이 실행할 때만 적용</span>
                      <textarea
                        rows=${4}
                        className="mono"
                        data-testid="addon-attach-binding"
                        disabled=${attaching === preview}
                        value=${bindingText}
                        onInput=${(e: SyntheticEvent) => setBindingText((e.target as HTMLTextAreaElement).value)}
                        style=${{ padding: 'var(--sp-2)', fontSize: 'var(--fs-11)', background: 'var(--bg-0)', border: '1px solid var(--input-edge-border)', borderRadius: 'var(--radius-sm)' }}
                      />
                    </label>
                    ${preview.package.binding_schema !== null && html`
                      <details>
                        <summary style=${{ fontSize: 'var(--fs-12)', cursor: 'pointer' }}>지원하는 입력 형식 보기</summary>
                        <pre className="mono" style=${{ margin: 0, maxHeight: '320px', overflow: 'auto', padding: 'var(--sp-2)', fontSize: 'var(--fs-11)', background: 'var(--bg-0)', borderRadius: 'var(--radius-sm)' }}>${JSON.stringify(preview.package.binding_schema, null, 2)}</pre>
                      </details>
                    `}
                    </details>
                    `}
                    <div className="la-toolbar">
                      <span>실행 그룹</span>
                      <input
                        type="text"
                        value=${attachRunId}
                        disabled=${attaching === preview}
                        onInput=${(e: SyntheticEvent) => setPreviewRunChoice((e.target as HTMLInputElement).value)}
                        aria-label=${palettePreview ? '등록할 그룹' : '바로 실행할 그룹'} placeholder=${DEFAULT_RUN_ID}
                        style=${{ flex: 1, minWidth: 0, padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-edge-border)', borderRadius: 'var(--radius-sm)' }}
                      />
                      ${preview.execution.imageIssue !== null && html`
                        <span role="alert" data-testid="addon-attach-image-unverified" style=${{ color: 'var(--err-fg)', fontSize: 'var(--fs-11)', overflowWrap: 'anywhere' }}>
                          실행 이미지를 확인할 수 없습니다 · ${preview.execution.imageIssue}
                        </span>
                      `}
                      <button
                        type="button"
                        className="btn-ghost"
                        data-testid="addon-preview-create-declaration"
                        disabled=${!previewCatalogEntry || preview.execution.imageIssue !== null || createBusy}
                        title=${preview.execution.imageIssue === null ? undefined : '이미지를 확인할 수 없어 선언을 만들 수 없습니다'}
                        onClick=${() => verifiedPreview.current === preview && previewCatalogEntry && readyPackages.includes(previewCatalogEntry)
                          && openCreateDeclaration(readyPackages, previewCatalogEntry,
                            previewRunChoice === null && previewCatalogEntry.registration ? '' : attachRunId.trim() || DEFAULT_RUN_ID)}
                      >
                        등록 설정
                      </button>
                      ${!palettePreview && html`<button
                        type="button"
                        className="btn-primary"
                        disabled=${attaching !== null || preview.execution.imageIssue !== null}
                        title=${preview.execution.imageIssue === null ? undefined : '실행 이미지를 확인할 수 없습니다'}
                        onClick=${() => void handleAttach(preview)}
                      >
                        ${attaching ? '실행 요청 중…' : '등록 없이 실행'}
                      </button>`}
                    </div>
                  `
                : !isAdmin && html`
                    <div className="dtable-absent" data-testid="addon-attach-admin-locked" role="status">
                      Add-on 등록과 실행은 관리자만 할 수 있습니다.
                    </div>
                  `}
            </div>
          `}
        </div>
      `}

      ${settingsLink && !showPast && selectedModule === null && addonsObs.kind === 'value' && !rackError && html`
        <div className="wka-card" role="status">
          <bdi className="mono">${selectedModuleId ?? attachedSelectId ?? (createdSelectSourcePath ? '새 선언' : props.entityId)}</bdi>
          설정을 찾을 수 없습니다. 목록에서 설치를 다시 선택하세요.
        </div>
      `}
      ${asksOfAddress && asksPanel}
      ${!selectionMatches && !showPast && selectedModule && html`
        <p className="la-notice" role="status">원래 선택한 대상을 찾지 못해 아래 항목은 미리보기만 가능합니다. 작업하려면 목록에서 대상을 선택하세요.</p>
      `}
      ${selectedModule && rack && !workshopVisible && html`
        <${AddonOverview} module=${selectedModule} rack=${rack} rows=${rows} stale=${!!rackError}
          title=${workerName} settings=${settingsFirst} actions=${!rackError && selectedInstance && html`
            <div className="la-toolbar">
              ${serving && pages.map(({ label, address }, index) => html`
                <${AddonPage} key=${JSON.stringify([address, index])} label=${label} address=${address} current shortcut />
              `)}
              ${musicStudioAddress !== undefined && html`
                <button type="button" className="btn-primary" onClick=${() => props.onNavigate(musicStudioPath(musicStudioAddress))}>Music Studio 열기</button>
              `}
              ${selectedDesignBoard !== undefined && html`<a className="btn-primary" href=${`#${selectedDesignBoard}`}>디자인 보드 열기</a>`}
              ${selectedSource && html`
                <button type="button" className="btn-ghost" onClick=${(event: ReactMouseEvent) => openSpectator(selectedSource, event.currentTarget as HTMLButtonElement)}>실시간 관전</button>
              `}
              ${spectator !== null && html`<button type="button" className="btn-ghost" onClick=${closeSpectator}>관전 닫기</button>`}
              ${observeButton}
              ${guide && !settingsFirst && html`<button type="button" className="btn-ghost" onClick=${showSettings}>연결과 설정 ↓</button>`}
            </div>`} />
      `}
      ${showPast && selectedInstance && html`
        <header className="la-overview">
          <span className="la-topline">지난 실행</span>
          <h2>${selectedInstance.title}</h2>
          <p>지난 기록에서는 작업을 실행할 수 없습니다.</p>
        </header>
      `}
      ${!infoInSettings && installationInfo}
      ${!rackError && selectionMatches && selectedModule?.installationId === null && html`
        <p className="la-instructions">${manual
          ? '등록 없이 실행한 워커입니다. 등록 메뉴에 추가되지 않으며 실행 ID로 로그를 읽습니다.'
          : '이 워커의 설치 정보를 확인할 수 없습니다.'}</p>
        ${manual && pages.map(({ label, address }, index) => html`
          <p key=${index} className="la-instructions">${label} · <${AddonPage} label=${label} address=${address} current /></p>
        `)}
        ${moduleFacts}
      `}
      ${!rackError && selectedInstance && html`
          ${restartRequest !== null && html`
            <p role="status" data-testid="addon-restart-waiting" style=${{ margin: 0, fontSize: 'var(--fs-12)', overflowWrap: 'anywhere' }}>
              ${restartWaitingText(restartRequest)}
            </p>
          `}
          ${musicDiagnostic && html`
            <p role="status" data-testid="music-lane-diagnostic" style=${{ margin: 0, color: 'var(--warn-fg, var(--err-fg))', fontSize: 'var(--fs-12)', overflowWrap: 'anywhere' }}>
              ${musicDiagnostic}
            </p>
          `}
          ${!queueInSettings && queue}
      `}
      ${!rackError && selectionMatches && selectedInstance && canWriteWorkspaceContent(session) && html`
        <${ActionReceipts} instance=${selectedInstance}
          inspect=${(id: string, receipt: unknown) => inspectAction(selectedInstance.title, id, receipt)} />`}
      ${openGuidedSettings && preferences}
      ${palettePackage && canAdminAddons && playerTarget && (manual || serving) && !paletteSchedule && html`
        <p className="la-notice" role="alert">운영자 전용 설치를 확인할 수 없습니다.
          등록 설정의 <code>[binding]</code>에 <code>sources = []</code>와 <code>records = []</code>를 모두 적어 주세요.</p>
      `}
      ${paletteSchedule && inspected && html`
        <${PaletteModels} key=${JSON.stringify([epoch, inspected.id, inspected.applied_revision])}
          installationId=${inspected.id} outputs=${paletteSchedule.canCompose ? selectedInstance?.package?.exact_outputs : undefined} />
        ${schedules}
      `}
      ${study?.kind === 'unreadable' && html`<div role="alert" className="la-notice">${study.message}</div>`}
      ${study?.kind === 'study' && selectedInstance && html`
        <${StudyControl} study=${study} instance=${selectedInstance} unavailable=${commandUnavailable}
          send=${(action: Record<string, unknown>) => sendAction(selectedInstance, action, 'study')}
          refresh=${() => void loadAddons('manual')} canAdmin=${canAdminAddons} onChanged=${refreshImpact} />
      `}
      ${selectionMatches && asksPanel}

      ${selectionMatches && asksObs.kind === 'value' && scopedAsks.visible.length === 0 && scopedAsks.otherCount > 0 && html`
        <div className="dtable-absent" data-testid="lane-addon-other-asks-note" style=${{ fontSize: 'var(--fs-11)' }}>
          다른 모듈에 열린 Add-on 질문 ${scopedAsks.otherCount}건이 있습니다.
        </div>
      `}

      ${workshopVisible && selectedInstance && offer && html`
        <${AddonWorkshop} key=${JSON.stringify([epoch, workshopEndpoint.value, selectedInstance.instance_id, selectedInstance.incarnation, offer.scope])}
          instance=${selectedInstance} epoch=${epoch} offer=${offer} rows=${rows} decisions=${decisions} coverage=${payload?.coverage}
          wiring=${selectedModule?.installationId && selectedModule.runId
            ? { installationId: selectedModule.installationId, runId: selectedModule.runId } : undefined}
          enabled=${canUseAddons && workshopUnavailable === null} unavailable=${workshopUnavailable}
          refresh=${() => void loadAddons('manual')} showSettings=${showSettings} />
      `}
      ${canAdminAddons && detailVisible && selectionMatches && selectedModule?.installationId && selectedModule.live
        && selectedModule.wiring?.ok
        && (selectedModule.wiring.value.outputs.length > 0 || selectedModule.webhookOutputs.length > 0) && html`
        <${ShellPart} name="담당자 연결" resetKey=${selectedModule.installationId}>
          <${addonPatchTargets.Component} module=${selectedModule} />
        <//>
      `}
      ${settingsFirst && !openGuidedSettings && preferences}
      ${canAdminAddons && detailVisible && playerTarget && selectedInstance && mediaCandidate(selectedInstance) && html`
        <${AddonPlaybar} key=${JSON.stringify([epoch, selectedInstance.instance_id, selectedInstance.incarnation])}
          instance=${selectedInstance} epoch=${epoch} />
      `}

      ${browser !== null && selectedModule !== null && (browser.shared
        ? html`<${AddonBrowserPanel} key=${epoch} worker=${browser} modules=${modules} epoch=${epoch}
            visible=${detailVisible} rackUnavailable=${rackError !== undefined}
            onRead=${() => setSelectedModuleId(selectedModule.id)}
            onInspect=${props.onInspect} onCatalog=${() => void loadCatalog()} />`
        : html`<div role="status">브라우저 탭은 공유 워커에서만 확인할 수 있습니다.</div>`)}

      ${canUseAddons && asksObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">Add-on 질문 조회 실패: ${asksObs.error.message}</div>
      `}

      ${showMachineStreamCard && html`
        <section className="wka-card" aria-label="Machine 스트림" tabIndex=${-1} ref=${spectatorPanel}>
          <div className="wka-h" style=${{ flexWrap: 'wrap' }}>
            <h2>Machine 스트림</h2>
            <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
              <div role="group" aria-label="출력 소스" style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
                ${scopedMachineSources.map((source) => html`
                  <button key=${source.id} type="button" className="btn-ghost" aria-pressed=${spectator === source}
                    onClick=${(event: ReactMouseEvent) => {
                      if (spectator === null) spectatorOpener.current = event.currentTarget as HTMLButtonElement
                      setSpectator(source)
                    }}>${source.label}</button>
                `)}
              </div>
              ${spectator !== null && html`<button type="button" className="btn-ghost" onClick=${closeSpectator}>관전 닫기</button>`}
            </div>
          </div>
          ${spectator !== null && html`<${MachineSpectator} key=${epoch + ':' + spectator.id} source=${spectator} epoch=${epoch} />`}
          ${spectator !== null && html`<${PlayRoomPanel} key=${epoch + ':room'} machine=${spectator.id} label=${spectator.label} epoch=${epoch} />`}
          ${canAdminAddons && html`<${PlayInvitesPanel} key=${epoch + ':invites'} epoch=${epoch} />`}
        </section>
      `}
      ${isAdmin && detailVisible && playerTarget && selectedInstance && radioVoiceCandidate(selectedInstance) && html`
        <${AddonRadioVoices} key=${JSON.stringify([epoch, selectedInstance.instance_id, selectedInstance.incarnation])}
          instance=${selectedInstance} epoch=${epoch} unavailable=${!!rackError} />
      `}
      ${canAdminAddons && detailVisible && !rackError && selectedInstance?.addon_id === 'compute'
        && isServingWorker(selectedInstance) && html`
        <${AddonCompute} key=${JSON.stringify([epoch, selectedInstance.instance_id, selectedInstance.incarnation])}
          instance=${selectedInstance} epoch=${epoch} />
      `}

      ${!rackError && selectedInstance && routesThroughHost && html`
        <div className="rack-webhook-route-hint" data-testid="addon-webhook-action-hint">
          발신 Webhook은 <a href=${'#' + patchbayPath()}>Patchbay</a>에서 연결합니다.
          보낼 이벤트를 <span className="mono">in.act:${selectedInstance.package?.action_tool ?? 'send'}</span>에 연결하세요.
          서명은 서버가 맡습니다. 여기서는 직접 발신할 수 없습니다.
        </div>
      `}
      ${unsupportedConsent && !routesThroughHost && html`<p className="la-notice" role="alert">
        외부 검토와 제출에 필요한 동의 형식을 읽을 수 없어 직접 실행을 막았습니다. 워커 버전을 확인하세요.
      </p>`}
      ${!offer && workshopTarget && selectedInstance && advancedSchema && canSendCommand && html`
        <${InstallationRowActions} study=${study} key=${`rows:${JSON.stringify([epoch, selectedInstance.instance_id, selectedInstance.incarnation])}`}
          instance=${selectedInstance} schema=${advancedSchema} rows=${rows}
          unavailable=${rackError ? '연결 상태를 새로 읽지 못했습니다. 목록을 새로고침하세요.' : commandUnavailable}
          send=${(action: Record<string, unknown>) => handleRowAction(selectedInstance, action)} />
      `}
      ${!offer && commands}
      ${!settingsFirst && preferences}
      ${!palettePackage && schedules}
      ${(selectedModule || selectedInstance) && html`
        <details className="la-more" key=${JSON.stringify(['more', epoch, selectedModule?.id, selectedInstance?.instance_id])}
          open=${showPast || selectedModule?.lamp === 'trouble'}>
          <summary>고급 설정과 실행 기록</summary>
          ${workshopVisible && observeButton && html`<div className="la-toolbar">
            ${observeButton}<span>Add-on에서 최신 작업과 문서 목록을 읽어옵니다.</span>
          </div>`}
          ${offer && commands}
          ${!rackError && selectedInstance && (browser === null || selectedInstance.package?.presentation?.description
              || selectedInstance.package?.presentation?.readings?.length) && html`
            <${AddonSection} key=${`readings:${selectedInstance.instance_id}`} title="상태 자세히 보기"
              hint="Add-on이 마지막으로 보고한 수치와 시각을 확인합니다." opened=${showPast}>
              <${LaneAddonReadings} instance=${selectedInstance} rows=${rows} pages=${pages} />
            <//>
          `}
          ${canAdminAddons && selectionMatches && selectedModule?.installationId && selectedModule.storageRevision && html`
            <${AddonSection} key=${`permissions:${selectedModule.id}`} title="파일 접근 권한" hint="이 Add-on이 사용할 공유 폴더를 선택합니다.">
              <${SharedStoragePanel} key=${JSON.stringify([epoch, selectedModule.id, selectedModule.storageRevision])}
                workerState=${JSON.stringify([selectedModule.enabled, selectedModule.application,
                  selectedModule.live, selectedModule.instance?.incarnation, isRunning(selectedModule)])}
                addon=${{ installationId: selectedModule.installationId, workerRevision: selectedModule.storageRevision }} />
            <//>
          `}
          ${moduleFacts && selectedModule?.installationId && html`
            <${AddonSection} key=${`technical:${selectedModule.id}`} title="연결 상세와 구독"
              hint="입력과 출력, Keeper에게 전달되는 정보, 설치 정보를 봅니다.">
              ${moduleFacts}
            <//>
          `}
          ${canAdminAddons && playerTarget && selectedInstance && ((canRestart(selectedInstance) && restartRequest === null) || undeclaredWorker) && html`
            <${AddonSection} key=${`manage:${selectedInstance.instance_id}`}
              title=${undeclaredWorker ? '워커 종료' : '다시 시작'} hint="진행 중인 작업에 영향을 줄 수 있습니다.">
              <div className="la-admin">
                ${canRestart(selectedInstance) && html`<section>
                  <p>이 Add-on만 멈춘 뒤 저장된 설정으로 다시 시작합니다.</p>
                  <button ref=${restartBtnRef} type="button" className="btn-ghost"
                    onClick=${() => setRestartConfirm({ instanceId: selectedInstance.instance_id, incarnation: selectedInstance.incarnation, name: selectedInstance.title })}>다시 시작</button>
                </section>`}
                ${restartConfirm !== null && restartConfirm.instanceId === selectedInstance.instance_id
                  && restartConfirm.incarnation === selectedInstance.incarnation
                  && canRestart(selectedInstance) && html`
                  <div role="alertdialog" aria-label="다시 시작 확인" data-testid="addon-restart-confirm" className="wka-card"
                    style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}
                    onKeyDown=${(event: SyntheticEvent & { readonly nativeEvent: KeyboardEvent }) => {
                      if (!isDismissEscape(event.nativeEvent) || restartSending !== null) return
                      event.nativeEvent.preventDefault()
                      event.stopPropagation()
                      event.nativeEvent.stopPropagation()
                      restoreRestartFocusRef.current = true
                      setRestartConfirm(null)
                    }}>
                    <div style=${{ fontWeight: 600, overflowWrap: 'anywhere' }}>${restartConfirmTitle(restartConfirm)}</div>
                    <ul style=${{ margin: 0, paddingLeft: 'var(--sp-4)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                      ${RESTART_CONFIRM_LINES.map((line) => html`<li key=${line}>${line}</li>`)}
                    </ul>
                    <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
                      <button type="button" className="btn-ghost" autoFocus=${true}
                        disabled=${restartSending !== null}
                        onClick=${() => {
                          restoreRestartFocusRef.current = true
                          setRestartConfirm(null)
                        }}>취소</button>
                      <button type="button" className="btn-primary" disabled=${restartSending !== null}
                        aria-busy=${restartSending !== null}
                        onClick=${() => void handleRestart(restartConfirm.instanceId)}>다시 시작 확인</button>
                    </div>
                  </div>
                `}
                ${undeclaredWorker && html`<section>
                  <p>이 워커에는 등록 파일이 없습니다. 누르면 현재 실행이 바로 종료됩니다.</p>
                  <button type="button" className="btn-ghost" style=${{ color: 'var(--err-fg)' }}
                    disabled=${detachSending.has(selectedInstance.instance_id)}
                    aria-busy=${detachSending.has(selectedInstance.instance_id)}
                    onKeyDown=${preventRepeatedEnter}
                    onClick=${() => void handleDetach(selectedInstance.instance_id)}>${detachSending.has(selectedInstance.instance_id) ? '종료하는 중…' : '지금 종료'}</button>
                </section>`}
              </div>
            <//>
          `}

        </details>
      `}

    </div>
  `

  return html`
    <div ref=${rootRef} className="ov ov--split" data-testid="runtime-addons-tab">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.addons)}</h1>

      ${rackError && html`
        <div className="ap-error wka-h">
          <span role="alert">모듈 목록을 갱신하지 못해 이전 정보를 표시합니다. ${rackError.message}</span>
          <${RefreshButton} label="모듈 목록 다시 불러오기" onRefresh=${() => loadAddons('manual')} />
        </div>
      `}
      ${workerNotices.messages}
      ${banner && html`
        <div
          role="alert"
          className="ap-error"
          style=${{ flexShrink: 0 }}
        >
          ${banner.text}
        </div>
      `}
      ${isAdmin && (subscriptionNotice.publishedRevision || subscriptionNotice.failure) && html`
        <div className="ap-error wka-h" style=${{ flexShrink: 0 }}>
          <span role="alert">
            ${subscriptionNotice.failure && html`<span>${subscriptionNotice.failure}</span>`}
            ${subscriptionNotice.publishedRevision && html`<span>
              구독 변경이 적용됐지만 디스크 반영을 확인하지 못했습니다. 다음 저장이 성공하면 그때의 구독 설정이 디스크에 반영됩니다.
            </span>`}
          </span>
          ${subscriptionNotice.publishedRevision && subscriptionConfig?.sourceRevision === subscriptionNotice.publishedRevision
            && subscriptionsObs.kind === 'value' && !subscriptionsObs.stale && !subscriptionsObs.refreshError
            && html`<button type="button" className="btn-ghost" disabled=${subscriptionsSaving}
              onClick=${() => void saveSubscriptions(subscriptionConfig, subscriptionConfig.entries.map(row => row.subscription),
                '현재 구독을 다시 저장했습니다.')}>현재 구독 다시 저장</button>`}
        </div>
      `}

      ${!canUseAddons
        ? html`
            <div className="wka-card" data-testid="addons-mode-notice" role="status" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
              Add-on과 Browser Lane을 제어하려면 Admin 또는 Worker 권한이 필요합니다.
            </div>
          `
        : html`
            <div style=${{ flex: '1 1 0%', minHeight: 0 }}>
              <${MasterDetail}
                splitId="runtime-addons-rack"
                masterLabel="목록"
                detailLabel="상세"
                defaultMasterWidth=${416}
                maxMasterWidth=${1100}
                selectionKey=${(asksOfAddress && shownAsks.length > 0 ? props.entityId : selectedModule?.id ?? selectedPastKey) ?? WHOLE_RACK_KEY}
                detailWithoutPick=${true}
                onDetailVisibilityChange=${setDetailVisible}
                linkedKey=${props.entityId ?? null}
                linkRequest=${linkRequest}
                master=${masterPane}
                detail=${detailPane}
              />
            </div>
          `}
    </div>
  `
}
