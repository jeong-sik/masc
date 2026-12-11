/**
 * Lanes → Add-ons: the Lane Add-on rack
 *
 * - 2-pane MasterDetail:
 *   Left = the rack: one module per declaration and per live worker, grouped by run
 *          (`addon-rack.ts`), or the list of retained records.
 *   Right = the picked module's facts, control, readings and action, then what belongs to
 *           the whole rack: open asks, package catalog/preview/attach, Machine streams, and
 *           Browser Lane clients & on-demand open tabs (HTTP 503 unattached state per #36).
 */

import { html } from '../../lib/html'
import {
  useEffect,
  useId,
  useRef,
  useState,
  type SyntheticEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import {
  apiGet,
  apiMutate,
  apiRequest,
  authSession,
  canAccessAdmin,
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
import { MasterDetail, RefreshButton, StructuredPayloadView, VirtualList } from '../../components/primitives'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import {
  expectOptionalArrayField,
  expectOptionalRecordArrayField,
  expectWireRecord,
} from '../../lib/wire-decode'
import { pushShellToast } from '../../shell/shell-state'
import { EMPTY_BINDING_TEXT, decodePackagePreview, parseBindingText, type PackagePreview } from './addon-attach'
import { decodeDeclarationReceipt, type DeclarationReceipt } from './addon-declaration'
import { AddonDeclarationCard } from './addon-declaration-card'
import { AddonSchedulesCard } from './addon-schedules-card'
import {
  type DetachTarget,
  attachedInstanceId,
  detachConfirmText,
  detachDeletesDeclaration,
  detachDeclarationOutcome,
} from './addon-detach'
import {
  buildInitialDeclarationToml,
  CARRIED_PACKAGES,
  declarationFileNameOf,
  groupCatalogPackages,
  isBrowserAddonSelection,
  isValidDeclarationFileName,
  scopeAsksForModule,
  suggestedInstallationId,
  visibleMachineStreamSources,
  type CarriedPackageName,
  type DeclarationPackageRef,
} from './addon-catalog'
import { inputCandidatesOf } from './addon-inputs'
import { configurationOf, rackOf, runMoveOf } from './addon-rack'
import { AddonModuleFacts, AddonRackView, shortIdentifier, type SubscriptionEditing } from './addon-rack-view'
import {
  decodeSubscriptionConfig,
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
import { actionSchemaOf, LaneAddonActionForm, LaneAddonReadings } from './addon-instance-detail'
import { isActiveMusicLane, musicCapability, refreshMusicInstallation, useMusicInstallation } from '../../api/music'
import { MachineSpectator, machineStreamSources, type MachineStreamSource } from './machine-spectator'
import { PlayInvitesPanel } from './play-invites-panel'
import { PlayRoomPanel } from './play-room-panel'
import type {
  BrowserClientRow,
  BrowserClientsPayload,
  BrowserTabRow,
  LaneAddonAskRow,
  LaneAddonAsksResponse,
  LaneAddonInstanceRow,
  LaneAddonsPayload,
  WorkspaceViewProps,
} from './types'
import { KEEPER_ADDON_SUBSCRIPTIONS_KEY, LANE_ADDONS_CACHE_KEY } from './types'
import { installationAddressOf, readLaneAddons } from './addon-address'
import { musicStudioPath } from '../../routes/paths'

function decodeLaneAddonAsksResponse(raw: unknown): LaneAddonAsksResponse {
  const ctx = 'GET /api/v1/lane-addons/asks'
  const rec = expectWireRecord(raw, ctx)
  const rawAsks = expectOptionalArrayField<unknown>(rec, 'asks', ctx)
  const asks = rawAsks.map((ask, idx) => {
    const askRec = expectWireRecord(ask, `${ctx} asks[${idx}]`)
    const questions = expectOptionalRecordArrayField<LaneAddonAskRow['questions'][number]>(
      askRec,
      'questions',
      `${ctx} asks[${idx}]`,
    )
    return { ...(askRec as unknown as LaneAddonAskRow), questions }
  })
  return { ...(rec as unknown as LaneAddonAsksResponse), asks }
}

function decodePackageCatalogPayload(raw: unknown): PackageCatalogPayload {
  const ctx = 'GET /api/v1/lane-addons/package-catalog'
  const rec = expectWireRecord(raw, ctx)
  return {
    ...(rec as unknown as PackageCatalogPayload),
    entries: expectOptionalRecordArrayField<PackageCatalogPayload['entries'][number]>(rec, 'entries', ctx),
  }
}

function decodeBrowserClientsPayload(raw: unknown): BrowserClientsPayload {
  const ctx = 'GET /api/v1/dashboard/browser-lane/clients'
  const rec = expectWireRecord(raw, ctx)
  return {
    ...(rec as unknown as BrowserClientsPayload),
    clients: expectOptionalRecordArrayField<BrowserClientRow>(rec, 'clients', ctx),
    inventoryIssues: expectOptionalRecordArrayField<BrowserClientsPayload['inventoryIssues'][number]>(
      rec,
      'inventoryIssues',
      ctx,
    ),
  }
}

function decodeBrowserTabsResponse(raw: unknown): readonly BrowserTabRow[] {
  const ctx = 'POST /api/v1/dashboard/browser-lane/read'
  const rec = expectWireRecord(raw, ctx)
  if (rec.ok === false || rec.status === 'deferred') {
    const detail = typeof rec.error === 'string' && rec.error.trim().length > 0
      ? rec.error.trim()
      : typeof rec.message === 'string' && rec.message.trim().length > 0
        ? rec.message.trim()
        : typeof rec.status === 'string' && rec.status.trim().length > 0
          ? `요청 보류됨 (${rec.status.trim()})`
          : '브라우저 탭 읽기가 완료되지 않았습니다.'
    throw new Error(detail)
  }
  if ('data' in rec && rec.data !== undefined) {
    const dataRec = expectWireRecord(rec.data, `${ctx} data`)
    return expectOptionalRecordArrayField<BrowserTabRow>(dataRec, 'tabs', ctx)
  }
  return expectOptionalRecordArrayField<BrowserTabRow>(rec, 'tabs', ctx)
}

type PackageCatalogEntry = PackageCatalogPayload['entries'][number]
type CatalogPackage = Extract<PackageCatalogEntry, { kind: 'package' }>
function catalogPackages(payload: PackageCatalogPayload): CatalogPackage[] {
  return payload.entries.filter((entry): entry is CatalogPackage => entry.kind === 'package')
}
function catalogIssues(payload: PackageCatalogPayload): Extract<PackageCatalogEntry, { kind: 'issue' }>[] {
  return payload.entries.filter((entry): entry is Extract<PackageCatalogEntry, { kind: 'issue' }> => entry.kind === 'issue')
}
/** Why the engine could not confirm the pinned image when the catalog was
 * listed, or null when it did, when the package runs no image, or when the
 * listing did not ask. The same answer keeps the package out of the installed
 * list and keeps Attach off (#57273). */
function catalogImageIssue(entry: CatalogPackage): string | null {
  const image = entry.image
  if (image === null || image === undefined || image.state !== 'unverified') return null
  return typeof image.detail === 'string' && image.detail.trim() !== '' ? image.detail : '이미지를 확인할 수 없습니다.'
}
function catalogReadyPackages(payload: PackageCatalogPayload): CatalogPackage[] {
  return catalogPackages(payload).filter((entry) => catalogImageIssue(entry) === null)
}
function catalogUnverifiedPackages(payload: PackageCatalogPayload): CatalogPackage[] {
  return catalogPackages(payload).filter((entry) => catalogImageIssue(entry) !== null)
}

/** Installed packages only: the route takes no directory, so a member with a
 * read token never enumerates workspace folder names (#56655). A package row
 * carries the engine's answer about its pinned image when the listing asked. */
interface PackageCatalogPayload {
  readonly root: string
  readonly entries: readonly (
    | { readonly kind: 'issue'; readonly path: string; readonly message: string }
    | {
        readonly kind: 'package'
        readonly manifest_path: string
        readonly id: string
        readonly title: string
        readonly revision: string
        readonly description: string | null
        readonly image?: { readonly state: 'available' | 'unverified'; readonly detail?: string } | null
      }
  )[]
}

type BrowserLaneState =
  | { readonly kind: 'loading' }
  | { readonly kind: 'unattached_503'; readonly reason: string }
  | { readonly kind: 'failed'; readonly message: string }
  | { readonly kind: 'ready'; readonly data: BrowserClientsPayload }

/**
 * What the detail pane is of while nothing is picked: the cards of the whole rack (asks, catalog, Machine
 * streams, Browser Lane). It is never `null`, so a narrow container can always open that pane.
 */
const WHOLE_RACK_KEY = ''
const DECLARATION_PATH = '/api/v1/lane-addons/declaration'
const SUBSCRIPTIONS_CACHE_KEY = 'runtime:lane-subscriptions'
const declaredRunKey = (epoch: number, sourcePath: string): string => `${epoch}:${sourcePath}`

interface CreateDeclarationDraft {
  readonly id: string
  readonly fileName: string
  readonly runId: string
  readonly source: DeclarationPackageRef
  readonly lastManifestPath: string
  readonly lastManifestBaseId: string | null
  readonly lastPackageName: CarriedPackageName
  readonly sourceText: string
  readonly idEditedByHand: boolean
  readonly fileNameEditedByHand: boolean
  readonly tomlEditedByHand: boolean
}

export function AddonsTab(props: WorkspaceViewProps) {
  const music = useMusicInstallation()
  const musicCap = musicCapability()
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canUseAddons = canAccessMemberWorkspace(session)
  const [spectator, setSpectator] = useState<MachineStreamSource | null>(null)
  const spectatorPanel = useRef<HTMLElement>(null)
  const spectatorOpener = useRef<HTMLButtonElement | null>(null)
  // D4: host-affecting mutations (attach, detach, ask-answer) are strictly Admin-only.
  const canAdminAddons = canAccessAdmin(session)

  const addonsObs = resourceCache.observe<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const asksObs = resourceCache.observe<LaneAddonAsksResponse>('runtime:lane-addons-asks').value
  const subscriptionsObs = resourceCache.observe<SubscriptionConfig>(SUBSCRIPTIONS_CACHE_KEY).value
  // A click picks a module in the rack, or a record in the past list.
  const [selectedModuleId, setSelectedModuleId] = useState<string | null>(null)
  const [subscriptionsSaving, setSubscriptionsSaving] = useState(false)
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
  // A declared install asks before Detach, because Detach deletes its declaration file (#57322).
  const [detachConfirm, setDetachConfirm] = useState<DetachTarget | null>(null)
  // A new instance address clears an earlier click choice so the address wins.
  useEffect(() => {
    setSelectedModuleId(null)
    setSelectedId(null)
    setAttachedSelectId(null)
    setCreatedSelectSourcePath(null)
    setDetachConfirm(null)
  }, [props.entityId])
  const [catalog, setCatalog] = useState<PackageCatalogPayload | null>(null)
  const [preview, setPreview] = useState<PackagePreview | null>(null)
  const [attachRunId, setAttachRunId] = useState('default')
  // `showPast` is derived on every render: a user toggle is an override that
  // lasts only while the same installation address stays open. The address
  // itself is re-read from the current `value` each time, so an instance that
  // turns retained (or a declaration whose `instance_id` becomes null after a
  // detach) moves the list without waiting for `kind` to change.
  const [pastOverride, setPastOverride] = useState<boolean | null>(null)
  useEffect(() => {
    setPastOverride(null)
  }, [props.entityId])
  // `#/lanes/addons/<installation_id>` names a declaration, not a worker
  // instance (#56660). Resolve it through `configuration.declarations[]`. After
  // a detach the declaration keeps `instance_id: null` while the worker's
  // record stays in `instances[]` as retained under the same `addon_id`, so the
  // address still reaches that record.
  const addressedInstanceId = (() => {
    const installationId = props.entityId
    if (!installationId || addonsObs.kind !== 'value') return undefined
    const declared = addonsObs.data?.configuration?.declarations?.find((d) => d.id === installationId)?.instance_id
    if (declared) return declared
    return addonsObs.data?.instances?.find((i) => i.addon_id === installationId)?.instance_id
  })()
  const addressedDeclared = props.entityId !== undefined && addonsObs.kind === 'value'
    ? addonsObs.data?.configuration?.declarations?.some((d) => d.id === props.entityId) ?? false
    : false
  const addressedRows = (() => {
    if (addressedInstanceId === undefined || addonsObs.kind !== 'value') return []
    return addonsObs.data?.instances?.filter((i) => i.instance_id === addressedInstanceId) ?? []
  })()
  // A retained installation named by the address is only listed under past
  // records, so open that list for it; an attached one returns to the live list.
  const addressedRetained = addressedRows.length > 0 ? addressedRows.every((i) => i.runtime_presence !== 'live') : undefined
  const showPast = pastOverride ?? addressedRetained ?? false
  const setShowPast = (next: boolean) => setPastOverride(next)
  const [bindingText, setBindingText] = useState(EMPTY_BINDING_TEXT)
  const askPromptId = useId()
  const [askAnswersByKey, setAskAnswersByKey] = useState<Readonly<Record<string, string>>>({})
  const [banner, setBanner] = useState<{ kind: 'err'; text: string } | null>(null)

  const [browserState, setBrowserState] = useState<BrowserLaneState>({ kind: 'loading' })
  const [tabsByClient, setTabsByClient] = useState<Readonly<Record<string, readonly BrowserTabRow[]>>>({})
  const [readingClient, setReadingClient] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const browserAbortRef = useRef<AbortController | null>(null)
  const catalogAbortRef = useRef<AbortController | null>(null)
  const previewAbortRef = useRef<AbortController | null>(null)

  const hasAddonMemberAccess = (): boolean => canAccessMemberWorkspace(authSession.peek())

  const hasAdminAddonAccess = (): boolean => canAccessAdmin(authSession.peek())

  const loadAddons = (
    reason: 'mount' | 'sse' | 'manual' = 'mount',
    // How the Keeper subscriptions are read along; null leaves them as they were read.
    subscriptionsReason: 'mount' | 'manual' | null = reason === 'sse' ? null : reason,
  ) => {
    if (!hasAddonMemberAccess()) return Promise.resolve()
    const startEpoch = currentSessionEpoch()
    return Promise.all([
      refreshMusicInstallation(startEpoch, reason),
      readLaneAddons(reason),
      resourceCache.fetch<LaneAddonAsksResponse>(
        'runtime:lane-addons-asks',
        (signal) => apiGet<LaneAddonAsksResponse>('/api/v1/lane-addons/asks', {
          signal,
          decode: decodeLaneAddonAsksResponse,
        }),
        { ttlMs: 15_000, topics: ['lane_addon', 'lane_addon_asks_changed'], reason },
      ),
      // The whole subscription configuration is the operator's to read. The server answers an inspect on the POST
      // route a save uses, and for each subscription it syncs the reader's cursor to disk under the lock the
      // Keepers' turns take: it is asked for when the tab opens, on a refresh by hand, after a save and when the
      // stream comes back, and not each time the Lanes change.
      subscriptionsReason !== null && hasAdminAddonAccess()
        ? resourceCache.fetch<SubscriptionConfig>(
            SUBSCRIPTIONS_CACHE_KEY,
            (signal) => apiMutate<SubscriptionConfig>('POST', SUBSCRIPTIONS_PATH, { operation: 'inspect' }, {
              signal,
              decode: decodeSubscriptionConfig,
            }),
            { ttlMs: 15_000, topics: [], reason: subscriptionsReason },
          )
        : Promise.resolve(),
    ]).then(() => {
      if (mountedRef.current && isEpochCurrent(startEpoch)) markViewSynced()
    })
  }

  const loadBrowserLane = async () => {
    if (!hasAddonMemberAccess()) return
    browserAbortRef.current?.abort()
    const ctrl = new AbortController()
    browserAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setBrowserState({ kind: 'loading' })
    const res = await apiRequest<BrowserClientsPayload>({
      method: 'GET',
      path: '/api/v1/dashboard/browser-lane/clients',
      envelope: 'ok_data',
      decode: decodeBrowserClientsPayload,
      signal: ctrl.signal,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) return
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      if (res.error.status === 503) {
        setBrowserState({
          kind: 'unattached_503',
          reason: res.error.message || '브라우저 레인 Add-on 이 아직 연결되지 않았습니다.',
        })
      } else {
        setBrowserState({ kind: 'failed', message: res.error.message })
      }
      return
    }
    setBrowserState({ kind: 'ready', data: res.value })
  }

  const loadCatalog = async () => {
    if (!hasAddonMemberAccess()) return
    catalogAbortRef.current?.abort()
    const ctrl = new AbortController()
    catalogAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const res = await apiGet<PackageCatalogPayload>('/api/v1/lane-addons/package-catalog', {
      signal: ctrl.signal,
      decode: decodePackageCatalogPayload,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) return
    if (res.ok) setCatalog(res.value)
    else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      setBanner({ kind: 'err', text: `패키지 카탈로그 조회 실패: ${res.error.message}` })
    }
  }

  useEffect(() => {
    mountedRef.current = true
    setSelectedModuleId(null)
    setSelectedId(null)
    setCreatedSelectSourcePath(null)
    createReqIdRef.current += 1
    createInFlightRef.current = false
    setCreateBusy(false)
    setCreateDraft(null)
    setCreateError(null)
    setSpectator(null)
    spectatorOpener.current = null
    setCatalog(null)
    setPreview(null)
    setTabsByClient({})
    setAskAnswersByKey({})
    setBanner(null)
    setReadingClient(null)
    setBrowserState({ kind: 'loading' })
    if (!canUseAddons) {
      browserAbortRef.current?.abort()
      catalogAbortRef.current?.abort()
      previewAbortRef.current?.abort()
      return () => {
        mountedRef.current = false
      }
    }
    void loadAddons('mount')
    void loadBrowserLane()

    const watchedTopics = new Set([
      'lanes',
      'lane_addon',
      'lane_addon_asks',
      'lane_addon_asks_changed',
      'lane_addon_exports_changed',
      'dataset_invalidation',
    ])
    let timer: ReturnType<typeof setTimeout> | null = null
    const scheduleRefresh = () => {
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(() => {
        timer = null
        if (!mountedRef.current || !isEpochCurrent(epoch)) return
        void loadAddons('sse')
        void loadBrowserLane()
      }, 350)
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => watchedTopics.has(topic))) {
        scheduleRefresh()
      }
    })
    const recover = () => {
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      resourceCache.invalidateTopic('lane_addon')
      // The stream was away: the server may have restarted, so the subscriptions are read again however lately
      // they were read.
      void loadAddons('sse', 'manual')
      void loadBrowserLane()
    }
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)

    return () => {
      mountedRef.current = false
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
      browserAbortRef.current?.abort()
      catalogAbortRef.current?.abort()
      previewAbortRef.current?.abort()
    }
  }, [epoch, canUseAddons])

  const instances: readonly LaneAddonInstanceRow[] =
    addonsObs.kind === 'value' && Array.isArray(addonsObs.data?.instances)
      ? addonsObs.data.instances
      : []
  const past = instances.filter((i) => i.runtime_presence !== 'live')
  const configuration = addonsObs.kind === 'value' ? addonsObs.data.configuration ?? null : null
  const rack = addonsObs.kind === 'value'
    ? rackOf({ ...addonsObs.data, configuration, instances }, asksObs.kind === 'value' ? asksObs.data.asks ?? [] : [])
    : null
  const modules = rack === null ? [] : [...rack.shared.flatMap((group) => group.modules), ...rack.solo, ...rack.unplaced]
  // null: not read (this session is not the operator's, or the read is out or failed). Not the same as none.
  const subscriptions = rack !== null && subscriptionsObs.kind === 'value' ? linkSubscriptions(rack, subscriptionsObs.data) : null
  // A save replaces the whole configuration and names the revision this render read. The configuration is read
  // again after it, also when it was refused: a refusal usually means the file moved since.
  const saveSubscriptions = async (config: SubscriptionConfig, next: readonly LaneSubscription[], done: string) => {
    if (!hasAdminAddonAccess()) return
    const startEpoch = currentSessionEpoch()
    setSubscriptionsSaving(true)
    try {
      const res = await apiMutate<SubscriptionConfig>('POST', SUBSCRIPTIONS_PATH, saveRequest(config, next), { decode: decodeSubscriptionConfig })
      // The answer belongs to the session that asked; another session reads its own configuration.
      if (!isEpochCurrent(startEpoch)) return
      // The Keepers workspace marks each Keeper's saved subscriptions from a read of its own, and the server
      // announces no save: that read is asked again the next time it is drawn. Also after a save that was
      // refused or whose answer was lost, since the file may have moved either way, and whether or not this
      // tab is still open when the answer comes.
      resourceCache.invalidateKey(KEEPER_ADDON_SUBSCRIPTIONS_KEY)
      if (!mountedRef.current) return
      if (res.ok) {
        setBanner(null)
        pushShellToast(done, 'success')
      } else {
        setBanner({ kind: 'err', text: `Keeper 구독 저장 실패: ${res.error.message}` })
      }
      // The controls stay held until the configuration is read again: a change made from the revision the page
      // still shows would be refused.
      await loadAddons('manual')
    } finally {
      // Also when the session changed meanwhile: the transport ends the request of the session before at that moment,
      // so its controls are let go before the new session can start a save of its own.
      if (mountedRef.current) setSubscriptionsSaving(false)
    }
  }
  const subscriptionEditing: SubscriptionEditing | null = canAdminAddons && subscriptionsObs.kind === 'value'
    ? {
        busy: subscriptionsSaving,
        subscribe: (subscription) => {
          const next = withSubscription(subscriptionsObs.data, subscription)
          if (next === null) setBanner({ kind: 'err', text: `Keeper ${subscription.keeperName} 는 이미 ${subscription.outputId} 를 구독하고 있습니다.` })
          else void saveSubscriptions(subscriptionsObs.data, next, `${subscription.keeperName} 구독 추가`)
        },
        unsubscribe: (subscription) =>
          void saveSubscriptions(subscriptionsObs.data, withoutSubscription(subscriptionsObs.data, subscription), `${subscription.keeperName} 구독 삭제`),
        move: (subscription, runId) =>
          void saveSubscriptions(subscriptionsObs.data, withSubscriptionMoved(subscriptionsObs.data, subscription, runId), `${subscription.keeperName} 구독을 ${runId} 로 옮김`),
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
  const selectedModule = showPast
    ? null
    : modules.find((module) => module.id === selectedModuleId)
      ?? (createdSelectSourcePath === null ? undefined : modules.find((module) => module.sourcePath === createdSelectSourcePath))
      ?? (attachedSelectId === null ? undefined : modules.find((module) => module.instance?.instance_id === attachedSelectId))
      ?? modules.find((module) => module.installationId === props.entityId)
      ?? modules.find((module) => module.instance !== null && module.instance.instance_id === addressedInstanceId)
      ?? modules.find((module) => module.live)
      ?? modules[0]
      ?? null
  const selectedDeclaredRun = selectedModule === null || selectedModule.sourcePath === null
    ? null
    : declaredRuns.get(declaredRunKey(epoch, selectedModule.sourcePath)) ?? null
  const selectedInstance = showPast
    ? past.find((i) => i.instance_id === selectedId)
      ?? past.find((i) => i.instance_id === addressedInstanceId)
      ?? past[0]
      ?? null
    : selectedModule?.instance ?? null
  const selectedAttached = selectedInstance?.runtime_presence === 'live'
  const selectedSchema = selectedAttached ? actionSchemaOf(selectedInstance?.action_schema) : null
  const selectedLiveMusicStudio = selectedInstance !== null
    && selectedInstance.addon_id === 'music-studio'
    && selectedInstance.runtime_presence === 'live'
    && (selectedInstance.phase?.kind === 'attached' || selectedInstance.phase?.kind === 'observing')
  const selectedActiveMusicLane = selectedLiveMusicStudio
    && selectedInstance !== null
    && music === 'active'
    && isActiveMusicLane(selectedInstance)
  const musicStudioAddress = selectedActiveMusicLane && selectedInstance !== null && addonsObs.kind === 'value'
    ? installationAddressOf(addonsObs.data, selectedInstance.instance_id)
    : undefined
  const musicDiagnostic = (() => {
    if (!selectedLiveMusicStudio || selectedActiveMusicLane || !selectedInstance || !musicCap) return null
    if (musicCap.state === 'absent') {
      return '서버 PATH에 masc-alphatex 동반 프로그램이 없어 Music Studio를 열 수 없습니다. scripts/install-alphatex.sh 를 실행한 뒤 다시 확인하세요.'
    }
    if (selectedInstance.revision !== musicCap.revision) {
      const workspacePath = musicCap.workspace?.base_path ?? '<workspace>'
      return `설치된 동반 프로그램(${musicCap.revision.slice(0, 12)})과 실행 중인 Lane 패키지(${selectedInstance.revision.slice(0, 12)}) 리비전이 달라 Music Studio가 비활성화되었습니다. scripts/install-music-studio-lane.py --base-path ${workspacePath} --update-existing 를 실행해 선언을 갱신하세요.`
    }
    if (musicCap.state === 'inactive') {
      return '이 인스턴스는 현재 워크스페이스의 활성 Music Studio Lane 조건(선언 ID·run_id "music-studio" 및 워크스페이스 매니페스트)과 일치하지 않습니다.'
    }
    return null
  })()
  const rows = addonsObs.kind === 'value' ? addonsObs.data.rows ?? [] : []
  // The engine's answer about each pinned image arrived with the catalog: a
  // package it could not confirm is not an installed package the Admin can
  // attach, so it is listed apart with its reason, read before Attach (#57273).
  const readyPackages = catalog ? catalogReadyPackages(catalog) : []
  const unverifiedPackages = catalog ? catalogUnverifiedPackages(catalog) : []

  const handlePreviewManifest = async (manifestPath: string) => {
    if (!hasAddonMemberAccess()) return
    previewAbortRef.current?.abort()
    const ctrl = new AbortController()
    previewAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const res = await apiGet<PackagePreview>(
      `/api/v1/lane-addons/package-preview?manifest_path=${encodeURIComponent(manifestPath)}`,
      { signal: ctrl.signal, decode: decodePackagePreview },
    )
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) return
    if (res.ok) {
      setPreview(res.value)
      setBindingText(EMPTY_BINDING_TEXT)
    }
    else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
      setBanner({ kind: 'err', text: `미리보기 실패: ${res.error.message}` })
    }
  }

  const handleAttach = async (target: PackagePreview) => {
    if (!hasAdminAddonAccess()) return
    // The catalog already asked the engine about this image and got a reason:
    // Attach would only send the request to be refused for that same reason.
    if (target.execution.imageIssue !== null) {
      setBanner({ kind: 'err', text: `Add-on Attach 불가: 이미지를 확인할 수 없음 · ${target.execution.imageIssue}` })
      return
    }
    const manifestPath = target.manifest_path
    const parsed = parseBindingText(bindingText)
    if (parsed.kind === 'invalid') {
      setBanner({ kind: 'err', text: `binding JSON 오류: ${parsed.reason}` })
      return
    }
    const startEpoch = currentSessionEpoch()
    const res = await apiMutate<unknown>('POST', '/api/v1/lane-addons/attach', {
      manifest_path: manifestPath,
      run_id: attachRunId.trim() || 'default',
      binding: parsed.binding,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setBanner({ kind: 'err', text: `Add-on Attach 실패: ${res.error.message}` })
      return
    }
    setBanner(null)
    const newInstanceId = attachedInstanceId(res.value)
    if (newInstanceId !== null) {
      setSelectedModuleId(null)
      setSelectedId(null)
      setCreatedSelectSourcePath(null)
      setAttachedSelectId(newInstanceId)
    }
    pushShellToast(`Add-on 연결됨 (${manifestPath}).`, 'success')
    setPreview((current) => current === target ? null : current)
    void loadAddons('manual')
    void loadBrowserLane()
  }

  const requestDetach = (instance: LaneAddonInstanceRow) => {
    const instanceId = instance.instance_id
    const target: DetachTarget = {
      instanceId,
      name: instance.title,
      sourcePath: selectedModule?.instance?.instance_id === instanceId ? selectedModule.sourcePath : null,
      ownedByDeclaration: configurationOf(instance) !== null,
    }
    if (detachDeletesDeclaration(target)) setDetachConfirm(target)
    else void handleDetach(instanceId)
  }

  const handleDetach = async (instanceId: string) => {
    if (!hasAdminAddonAccess()) return
    const startEpoch = currentSessionEpoch()
    const res = await apiMutate<unknown>('POST', '/api/v1/lane-addons/detach', { instance_id: instanceId })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setBanner({ kind: 'err', text: `Detach 실패: ${res.error.message}` })
      return
    }
    setBanner(null)
    setDetachConfirm(null)
    const declarationOutcome = detachDeclarationOutcome(res.value)
    pushShellToast(
      declarationOutcome === null || declarationOutcome === 'not_declared'
        ? `${instanceId} 연결 해제 요청 완료.`
        : `${instanceId} 연결 해제 요청 완료 (선언: ${declarationOutcome}).`,
      'success',
    )
    void loadAddons('manual')
  }

  const handleObserve = async (instanceId: string) => {
    if (!hasAddonMemberAccess()) return
    const startEpoch = currentSessionEpoch()
    const res = await apiMutate<unknown>('POST', '/api/v1/lane-addons/observe', { instance_id: instanceId })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setBanner({ kind: 'err', text: `관측 트리거 실패: ${res.error.message}` })
      return
    }
    void loadAddons('manual')
  }

  const handleInvokeAction = async (inst: LaneAddonInstanceRow, action: Record<string, unknown>) => {
    if (!hasAddonMemberAccess()) return
    const startEpoch = currentSessionEpoch()
    const requestId = `req-${Date.now()}`
    const res = await apiMutate<unknown>('POST', '/api/v1/lane-addons/actions', {
      instance_id: inst.instance_id,
      expected_incarnation: inst.incarnation,
      request_id: requestId,
      action,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setBanner({ kind: 'err', text: `액션 호출 실패: ${res.error.message}` })
      return
    }
    setBanner(null)
    pushShellToast(`액션 요청 접수됨 (${requestId}).`, 'success')
    props.onInspect({
      title: `Addon Action Receipt · ${inst.title}`,
      subtitle: requestId,
      kind: 'addon_action_receipt',
      data: res.value,
      render: () => html`
        <${StructuredPayloadView}
          value=${res.value}
          defaultCollapsed=${false}
          testId="addon-action-receipt-payload"
        />
      `,
    })
  }

  // Exact OCaml contract (lib/server/server_routes_http_routes_lane_addons.ml:692-713,808):
  // POST /api/v1/lane-addons/ask-answer with { declaration_id, ask_id, answers } requires CanAdmin
  const handleAnswerAddonAsk = async (ask: LaneAddonAskRow) => {
    if (!hasAdminAddonAccess()) return
    const submissions = (ask.questions ?? []).map((q, idx) => {
      const qid = q.id ?? q.question_id ?? `q-${idx}`
      const key = `${ask.ask_id}:${qid}`
      const text = (askAnswersByKey[key] ?? '').trim()
      return {
        question_id: qid,
        response: text.length > 0
          ? { kind: 'wrote' as const, text }
          : { kind: 'skipped' as const },
      }
    })
    if (submissions.length === 0) {
      setBanner({ kind: 'err', text: '응답할 질문 항목이 없습니다.' })
      return
    }
    const startEpoch = currentSessionEpoch()
    const res = await apiMutate<unknown>('POST', '/api/v1/lane-addons/ask-answer', {
      declaration_id: ask.declaration_id,
      ask_id: ask.ask_id,
      answers: submissions,
    })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setBanner({ kind: 'err', text: `Add-on 질문 응답 실패: ${res.error.message}` })
      return
    }
    setBanner(null)
    pushShellToast(`Add-on 질문 ${ask.ask_id} 응답이 기록되었습니다.`, 'success')
    void loadAddons('manual')
  }

  const handleReadOpenTabs = async (client: BrowserClientRow) => {
    if (!hasAddonMemberAccess()) return
    const startEpoch = currentSessionEpoch()
    setReadingClient(client.clientId)
    const res = await apiMutate<readonly BrowserTabRow[]>('POST', '/api/v1/dashboard/browser-lane/read', {
      lane: 'live',
      clientId: client.clientId,
    }, { decode: decodeBrowserTabsResponse })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    setReadingClient((cur) => (cur === client.clientId ? null : cur))
    if (!res.ok) {
      setBanner({ kind: 'err', text: `탭 읽기 실패 (${client.clientId}): ${res.error.message}` })
      return
    }
    const tabs = res.value
    setTabsByClient((prev) => ({ ...prev, [client.clientId]: tabs }))
    props.onInspect({
      title: `Browser Tabs · ${client.clientId}`,
      subtitle: `${tabs.length}개 열린 탭`,
      kind: 'browser_tabs',
      data: tabs,
      render: () => html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
          ${tabs.length === 0
            ? html`<div className="dtable-absent">열린 탭 없음</div>`
            : tabs.map((t) => html`
                <div key=${t.id} className="wka-card" style=${{ fontSize: 'var(--fs-12)' }}>
                  <div style=${{ fontWeight: 600 }}>${t.active ? '● ' : ''}${t.title || '(제목 없음)'}</div>
                  <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--info-fg)', wordBreak: 'break-all' }}>${t.url}</div>
                </div>
              `)}
        </div>
      `,
    })
  }

  // A catalog or preview still on its way must not reopen what was closed.
  const closeCatalog = () => {
    catalogAbortRef.current?.abort()
    previewAbortRef.current?.abort()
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

  const openCreateDeclaration = (
    options:
      | { readonly kind: 'carried'; readonly packageName?: CarriedPackageName }
      | { readonly kind: 'manifest_path'; readonly baseId: string; readonly manifestPath: string; readonly runId?: string },
  ) => {
    if (!hasAdminAddonAccess() || createBusy) return
    const runId = (options.kind === 'manifest_path' ? options.runId : undefined)?.trim() || selectedModule?.runId || 'default'
    const carriedPackage = options.kind === 'carried' ? (options.packageName ?? CARRIED_PACKAGES[0]) : CARRIED_PACKAGES[0]
    const source: DeclarationPackageRef = options.kind === 'manifest_path'
      ? { kind: 'manifest_path', manifestPath: options.manifestPath }
      : { kind: 'package', packageName: carriedPackage }
    const baseId = options.kind === 'manifest_path' ? options.baseId : carriedPackage
    const id = suggestedInstallationId(baseId, takenDeclarationIds)
    const lastPackageName: CarriedPackageName = options.kind === 'carried'
      ? (options.packageName ?? CARRIED_PACKAGES[0])
      : (CARRIED_PACKAGES.find((pkg) => pkg === options.baseId) ?? CARRIED_PACKAGES[0])
    setCreateError(null)
    setCreateDraft({
      id,
      fileName: declarationFileNameOf(id),
      runId,
      source,
      lastManifestPath: options.kind === 'manifest_path' ? options.manifestPath : '',
      lastManifestBaseId: options.kind === 'manifest_path' ? options.baseId : null,
      lastPackageName,
      sourceText: buildInitialDeclarationToml({ id, runId, source }),
      idEditedByHand: false,
      fileNameEditedByHand: false,
      tomlEditedByHand: false,
    })
  }

  const updateCreateDraft = (updater: (prev: CreateDeclarationDraft) => CreateDeclarationDraft) => {
    setCreateError(null)
    setCreateDraft((prev) => {
      if (prev === null) return null
      const next = updater(prev)
      if (next.tomlEditedByHand) return next
      return {
        ...next,
        sourceText: buildInitialDeclarationToml({ id: next.id, runId: next.runId, source: next.source }),
      }
    })
  }

  const closeCreateDeclaration = () => {
    if (createBusy) return
    setCreateDraft(null)
    setCreateError(null)
  }

  const createBlockedReason = (() => {
    if (createDraft === null) return null
    if (createBusy) return '선언을 만드는 중이에요.'
    if (!isValidDeclarationFileName(createDraft.fileName.trim())) {
      return '파일 이름은 슬래시 없는 .toml 파일이어야 해요 (예: my-addon.toml).'
    }
    if (!createDraft.tomlEditedByHand && createDraft.id.trim() === '') return '설치 id 를 적어 주세요.'
    if (
      !createDraft.tomlEditedByHand
      && createDraft.source.kind === 'manifest_path'
      && createDraft.source.manifestPath.trim() === ''
    ) {
      return 'manifest_path 를 적어 주세요.'
    }
    if (createDraft.sourceText.trim() === '') return '선언 TOML 원문이 비어 있어요.'
    return null
  })()

  const handleCreateDeclaration = async () => {
    if (!hasAdminAddonAccess() || createInFlightRef.current || createDraft === null || createBlockedReason !== null) return
    const fileName = createDraft.fileName.trim()
    const sourceText = createDraft.sourceText
    const startEpoch = currentSessionEpoch()
    const reqId = createReqIdRef.current + 1
    createReqIdRef.current = reqId
    createInFlightRef.current = true
    setCreateBusy(true)
    setCreateError(null)
    try {
      const res = await apiMutate<DeclarationReceipt>(
        'POST',
        DECLARATION_PATH,
        { mode: 'create', file_name: fileName, source_text: sourceText },
        { decode: decodeDeclarationReceipt },
      )
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || createReqIdRef.current !== reqId) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        setCreateError(res.error.message)
        return
      }
      const receipt = res.value
      const toastText = receipt.unconfirmed === null
        ? `${receipt.document.fileName} 선언 생성됨`
        : `${receipt.document.fileName} 선언 생성됨 (디스크 확인 보류: ${receipt.unconfirmed})`
      pushShellToast(toastText, 'success')
      setBanner(null)
      setCreateError(null)
      setCreateDraft(null)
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

  const selectedSource = machineStreamSources.find((source) => source.addonId === selectedInstance?.addon_id)
  const hasSelection = selectedModule !== null || selectedInstance !== null
  const showMachineStreamCard = !hasSelection || selectedSource !== undefined || spectator !== null
  const scopedMachineSources = visibleMachineStreamSources(hasSelection, machineStreamSources, selectedSource, spectator)
  const showBrowserLaneCard = !hasSelection || isBrowserAddonSelection(selectedModule, selectedInstance)
  const readyPackageGroups = groupCatalogPackages(readyPackages)
  const allAsks = asksObs.kind === 'value' ? asksObs.data.asks ?? [] : []
  const scopedAsks = scopeAsksForModule(allAsks, selectedModule?.installationId ?? null)

  const renderReadyPackageRow = (entry: CatalogPackage) => html`
    <div key=${entry.manifest_path} style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
      <span style=${{ fontSize: 'var(--fs-12)', display: 'flex', flexDirection: 'column', minWidth: 0 }}>
        <span className="mono" title=${entry.revision}>${entry.id} @ ${/^[0-9a-f]{24,64}$/i.test(entry.revision) ? `${entry.revision.slice(0, 12)}…` : entry.revision}</span>
        <span style=${{ color: 'var(--fg-2)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>${entry.title}</span>
        <span className="mono" title=${entry.manifest_path} style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>${entry.manifest_path}</span>
        ${preview?.manifest_path === entry.manifest_path && preview.execution.imageIssue && html`
          <span role="status" style=${{ color: 'var(--err-fg)', overflowWrap: 'anywhere' }}>
            이미지 확인 실패 · ${preview.execution.imageIssue}
          </span>
        `}
      </span>
      <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexShrink: 0 }}>
        ${canAdminAddons && html`
          <button
            type="button"
            className="btn-ghost"
            data-testid="addon-catalog-create-declaration"
            disabled=${createBusy}
            style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', whiteSpace: 'nowrap' }}
            onClick=${() => openCreateDeclaration({ kind: 'manifest_path', baseId: entry.id, manifestPath: entry.manifest_path })}
          >
            선언 만들기
          </button>
        `}
        <button type="button" className="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', whiteSpace: 'nowrap' }} onClick=${() => void handlePreviewManifest(entry.manifest_path)}>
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

  const masterPane = html`
    <div style=${{ padding: 'var(--sp-3)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}>
      <div className="wka-h">
        <h3>Add-on 랙 · 모듈 ${modules.length}</h3>
        <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
          ${canAdminAddons && html`
            <button
              type="button"
              className="btn-ghost"
              data-opens-detail
              data-testid="addon-new-declaration-btn"
              disabled=${createBusy}
              onClick=${() => openCreateDeclaration({ kind: 'carried' })}
            >
              + 새 선언
            </button>
          `}
          <button type="button" className="btn-ghost" data-opens-detail onClick=${() => void loadCatalog()}>패키지 탐색</button>
          <${RefreshButton} onRefresh=${() => loadAddons('manual')} />
        </div>
      </div>

      ${props.entityId && addonsObs.kind === 'value' && html`
        ${!addressedDeclared
          ? html`<div className="ap-error" role="alert" data-testid="addon-address-missing">
            주소의 Add-on 설치 <span className="mono">${props.entityId}</span> 를 찾을 수 없습니다. 떨어져 나갔거나 이 워크스페이스의 설치가 아닐 수 있어요.
          </div>`
          : html`<div className="dtable-absent" data-testid="addon-address-opened">
            주소로 연 설치 <span className="mono">${props.entityId}</span>
          </div>`}
      `}

      <div role="group" aria-label="보기" style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
        <button type="button" className="btn-ghost" aria-pressed=${!showPast} onClick=${() => setShowPast(false)}>랙</button>
        <button type="button" className="btn-ghost" aria-pressed=${showPast} onClick=${() => setShowPast(true)}>지난 기록 (${past.length})</button>
      </div>

      ${subscriptionsObs.kind === 'failed' && html`
        <div className="dtable-absent" role="status" data-testid="addon-subscriptions-unread">Keeper 구독을 읽지 못했습니다: ${subscriptionsObs.error.message}</div>
      `}

      ${addonsObs.kind === 'failed'
        ? html`<div className="ap-error" role="alert">Add-on 조회 실패: ${addonsObs.error.message}</div>`
        : !showPast
          ? rack === null
            ? html`<div className="dtable-absent">${addonsObs.kind === 'loading' ? '불러오는 중…' : '선언된 Add-on 이 없습니다.'}</div>`
            : html`<${AddonRackView} rack=${rack} configuration=${configuration} subscriptions=${subscriptions}
                subscriptionsReadAt=${subscriptionsObs.kind === 'value' ? subscriptionsObs.updatedAt : null}
                subscriptionEditing=${subscriptionEditing}
                selectedModuleId=${selectedModule?.id ?? null}
                onSelect=${(id: string) => {
                  setSelectedModuleId(id)
                  setCreatedSelectSourcePath(null)
                  setAttachedSelectId(null)
                }} />`
          : past.length === 0
            ? html`<div className="dtable-absent">${addonsObs.kind === 'loading' ? '불러오는 중…' : '지난 기록이 없습니다.'}</div>`
            : html`
            <${VirtualList}
              key="past"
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
                    style=${{
                      width: '100%',
                      marginBottom: 'var(--sp-2)',
                      textAlign: 'left',
                      padding: 'var(--sp-2)',
                      background: isSel ? 'var(--bg-4)' : 'var(--bg-2)',
                      border: '1px solid var(--line-1)',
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
    </div>
  `

  const previewCatalogEntry = preview !== null && catalog !== null
    ? catalogPackages(catalog).find((entry) => entry.manifest_path === preview.manifest_path) ?? null
    : null

  const detailPane = html`
    <div style=${{ padding: 'var(--sp-3)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}>
      ${canAdminAddons && createDraft !== null && html`
        <div className="wka-card" data-testid="addon-create-declaration-panel" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
          <div className="wka-h">
            <h3>새 선언 만들기</h3>
            <button type="button" className="btn-ghost" disabled=${createBusy} onClick=${closeCreateDeclaration}>취소</button>
          </div>
          <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 'var(--sp-2)', fontSize: 'var(--fs-12)' }}>
            <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
              <span>패키지 지정</span>
              <select
                aria-label="패키지 지정 방식"
                value=${createDraft.source.kind}
                disabled=${createBusy}
                onChange=${(e: SyntheticEvent) => {
                  const kind = (e.currentTarget as HTMLSelectElement).value === 'package' ? 'package' : 'manifest_path'
                  updateCreateDraft((prev) => {
                    if (kind === 'package') {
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
                      source: { kind: 'manifest_path', manifestPath: prev.lastManifestPath },
                    }
                  })
                }}
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
              >
                <option value="manifest_path">manifest_path (경로)</option>
                <option value="package">package (서버 내장)</option>
              </select>
            </label>
            ${createDraft.source.kind === 'package'
              ? html`
                  <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
                    <span>내장 패키지</span>
                    <select
                      aria-label="내장 패키지"
                      className="mono"
                      value=${createDraft.source.packageName}
                      disabled=${createBusy}
                      onChange=${(e: SyntheticEvent) => {
                        const selected = (e.currentTarget as HTMLSelectElement).value
                        const packageName = CARRIED_PACKAGES.find((pkg) => pkg === selected)
                        if (packageName === undefined) return
                        updateCreateDraft((prev) => {
                          const nextId = prev.idEditedByHand ? prev.id : suggestedInstallationId(packageName, takenDeclarationIds)
                          return {
                            ...prev,
                            id: nextId,
                            fileName: prev.fileNameEditedByHand ? prev.fileName : declarationFileNameOf(nextId),
                            lastPackageName: packageName,
                            source: { kind: 'package', packageName },
                          }
                        })
                      }}
                      style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                    >
                      ${CARRIED_PACKAGES.map((pkg) => html`<option key=${pkg} value=${pkg}>${pkg}</option>`)}
                    </select>
                  </label>
                `
              : html`
                  <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', gridColumn: 'span 2' }}>
                    <span>manifest_path</span>
                    <input
                      type="text"
                      className="mono"
                      list=${createManifestListId}
                      aria-label="매니페스트 경로"
                      placeholder="/path/to/lane.toml"
                      value=${createDraft.source.manifestPath}
                      disabled=${createBusy}
                      onInput=${(e: SyntheticEvent) => {
                        const manifestPath = (e.currentTarget as HTMLInputElement).value
                        updateCreateDraft((prev) => ({
                          ...prev,
                          lastManifestPath: manifestPath,
                          source: { kind: 'manifest_path', manifestPath },
                        }))
                      }}
                      style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                    />
                    <datalist id=${createManifestListId}>
                      ${readyPackages.map((entry) => html`<option key=${entry.manifest_path} value=${entry.manifest_path}></option>`)}
                    </datalist>
                  </label>
                `}
            <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
              <span>설치 id</span>
              <input
                type="text"
                className="mono"
                aria-label="설치 id"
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
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
              />
            </label>
            <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
              <span>파일 이름 (.toml)</span>
              <input
                type="text"
                className="mono"
                aria-label="선언 파일 이름"
                placeholder="my-addon.toml"
                value=${createDraft.fileName}
                disabled=${createBusy}
                onInput=${(e: SyntheticEvent) => {
                  const fileName = (e.currentTarget as HTMLInputElement).value
                  setCreateError(null)
                  setCreateDraft((prev) => (prev === null ? null : { ...prev, fileName, fileNameEditedByHand: true }))
                }}
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
              />
            </label>
            <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
              <span>run_id</span>
              <input
                type="text"
                className="mono"
                list=${createRunListId}
                aria-label="묶음 run_id"
                placeholder="default"
                value=${createDraft.runId}
                disabled=${createBusy}
                onInput=${(e: SyntheticEvent) => {
                  const runId = (e.currentTarget as HTMLInputElement).value
                  updateCreateDraft((prev) => ({ ...prev, runId }))
                }}
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
              />
              <datalist id=${createRunListId}>
                ${knownRunIds.map((runId) => html`<option key=${runId} value=${runId}></option>`)}
              </datalist>
            </label>
          </div>
          <label style=${{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: 'var(--fs-12)' }}>
            <span>선언 TOML</span>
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
                setCreateDraft((prev) => (prev === null ? null : { ...prev, sourceText, tomlEditedByHand: true }))
              }}
              style=${{ padding: 'var(--sp-2)', fontSize: 'var(--fs-11)', background: 'var(--bg-0)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)' }}
            />
          </label>
          ${createDraft.tomlEditedByHand && html`
            <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
              <span>TOML을 직접 수정했어요. 위 칸을 바꿔도 원문을 덮어쓰지 않아요.</span>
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
                    sourceText: buildInitialDeclarationToml({ id: prev.id, runId: prev.runId, source: prev.source }),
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
              ${!createBusy && createBlockedReason !== null ? createBlockedReason : '저장 후 서버 설정 패스가 적용되면 모듈에서 입력을 이을 수 있어요.'}
            </span>
            <button
              type="button"
              className="btn-primary"
              data-testid="addon-create-declaration-submit"
              disabled=${createBlockedReason !== null}
              title=${createBlockedReason ?? undefined}
              onClick=${() => void handleCreateDeclaration()}
            >
              ${createBusy ? '생성 중…' : '선언 생성'}
            </button>
          </div>
        </div>
      `}

      ${catalog && html`
        <div className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
          <div className="wka-h">
            <h3>설치된 패키지 (${readyPackages.length})</h3>
            <button type="button" className="btn-ghost" onClick=${closeCatalog}>닫기</button>
          </div>
          <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
            ${readyPackageGroups.map((group) => group.older.length === 0
              ? renderReadyPackageRow(group.primary)
              : html`
                  <div key=${group.id} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                    ${renderReadyPackageRow(group.primary)}
                    <details data-testid="addon-catalog-older-versions" style=${{ marginLeft: 'var(--sp-2)' }}>
                      <summary style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)', cursor: 'pointer' }}>
                        다른 판 (${group.older.length})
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
            <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', borderTop: '1px solid var(--line-1)', paddingTop: 'var(--sp-2)' }}>
              <div style=${{ fontSize: 'var(--fs-11)', fontWeight: 600 }}>이미지를 확인할 수 없는 패키지 (${unverifiedPackages.length})</div>
              ${unverifiedPackages.map((entry) => html`
                <div key=${entry.manifest_path} role="status" data-testid="addon-catalog-image-unverified" style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
                  <span style=${{ fontSize: 'var(--fs-12)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', minWidth: 0 }}>
                    <span className="mono" style=${{ overflowWrap: 'anywhere' }}>${entry.id} @ ${entry.revision} · ${entry.title}</span>
                    <span style=${{ color: 'var(--err-fg)', overflowWrap: 'anywhere' }}>⚠ 이미지를 확인할 수 없음 · ${catalogImageIssue(entry)}</span>
                    <span className="mono" style=${{ color: 'var(--fg-2)', overflowWrap: 'anywhere' }}>${entry.manifest_path}</span>
                  </span>
                  <button type="button" className="btn-ghost" style=${{ padding: 'var(--sp-0) var(--sp-1)', fontSize: 'var(--fs-11)', flexShrink: 0, whiteSpace: 'nowrap' }} onClick=${() => void handlePreviewManifest(entry.manifest_path)}>
                    미리보기
                  </button>
                </div>
              `)}
            </div>
          `}
          ${catalogIssues(catalog).length > 0 && html`
            <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', borderTop: '1px solid var(--line-1)', paddingTop: 'var(--sp-2)' }}>
              <div style=${{ fontSize: 'var(--fs-11)', fontWeight: 600 }}>거절된 매니페스트 (${catalogIssues(catalog).length})</div>
              ${catalogIssues(catalog).map((entry, idx) => html`<div key=${`i-${idx}`} style=${{ fontSize: 'var(--fs-11)', color: 'var(--err-fg)' }}>⚠ ${entry.path}: ${entry.message}</div>`)}
            </div>
          `}
          ${preview && html`
            <div style=${{ borderTop: '1px solid var(--line-1)', paddingTop: 'var(--sp-2)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
              <div style=${{ fontSize: 'var(--fs-12)', fontWeight: 600 }}>${preview.package.title} (${preview.execution.kind})</div>
              ${canAdminAddons
                ? html`
                    <label style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                      <span>binding (JSON)</span>
                      <textarea
                        rows=${4}
                        className="mono"
                        data-testid="addon-attach-binding"
                        value=${bindingText}
                        onInput=${(e: SyntheticEvent) => setBindingText((e.target as HTMLTextAreaElement).value)}
                        style=${{ padding: 'var(--sp-2)', fontSize: 'var(--fs-11)', background: 'var(--bg-0)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)' }}
                      />
                    </label>
                    ${preview.package.binding_schema !== null && html`
                      <details>
                        <summary style=${{ fontSize: 'var(--fs-12)', cursor: 'pointer' }}>binding_schema</summary>
                        <pre className="mono" style=${{ margin: 0, maxHeight: '320px', overflow: 'auto', padding: 'var(--sp-2)', fontSize: 'var(--fs-11)', background: 'var(--bg-0)', borderRadius: 'var(--radius-sm)' }}>${JSON.stringify(preview.package.binding_schema, null, 2)}</pre>
                      </details>
                    `}
                    <div style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center' }}>
                      <input
                        type="text"
                        value=${attachRunId}
                        onInput=${(e: SyntheticEvent) => setAttachRunId((e.target as HTMLInputElement).value)}
                        placeholder="run_id"
                        style=${{ flex: 1, minWidth: 0, padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                      />
                      ${preview.execution.imageIssue !== null && html`
                        <span role="alert" data-testid="addon-attach-image-unverified" style=${{ color: 'var(--err-fg)', fontSize: 'var(--fs-11)', overflowWrap: 'anywhere' }}>
                          이미지를 확인할 수 없어 Attach 할 수 없습니다 · ${preview.execution.imageIssue}
                        </span>
                      `}
                      <button
                        type="button"
                        className="btn-ghost"
                        data-testid="addon-preview-create-declaration"
                        disabled=${preview.execution.imageIssue !== null || createBusy}
                        title=${preview.execution.imageIssue === null ? undefined : '이미지를 확인할 수 없어 선언을 만들 수 없습니다'}
                        onClick=${() => openCreateDeclaration({
                          kind: 'manifest_path',
                          baseId: previewCatalogEntry?.id ?? 'addon',
                          manifestPath: preview.manifest_path,
                          runId: attachRunId,
                        })}
                      >
                        선언 만들기
                      </button>
                      <button
                        type="button"
                        className="btn-primary"
                        disabled=${preview.execution.imageIssue !== null}
                        title=${preview.execution.imageIssue === null ? undefined : '이미지를 확인할 수 없어 Attach 할 수 없습니다'}
                        onClick=${() => void handleAttach(preview)}
                      >
                        Attach
                      </button>
                    </div>
                  `
                : html`
                    <div className="dtable-absent" data-testid="addon-attach-admin-locked" role="status">
                      Add-on Attach/Detach는 관리자 전용입니다.
                    </div>
                  `}
            </div>
          `}
        </div>
      `}

      ${selectedModule !== null && rack !== null && html`
        <${AddonModuleFacts} module=${selectedModule} rack=${rack} subscriptions=${subscriptions} subscriptionEditing=${subscriptionEditing}
          pendingRun=${selectedDeclaredRun !== null && selectedDeclaredRun !== selectedModule.runId ? selectedDeclaredRun : null} />
      `}

      ${selectedModule !== null && rack !== null && selectedModule.sourcePath !== null && selectedModule.enabled !== null && canAdminAddons && html`
        <${AddonDeclarationCard}
          key=${`${epoch}:${selectedModule.id}`}
          sourcePath=${selectedModule.sourcePath}
          enabled=${selectedModule.enabled}
          listedRevision=${selectedModule.sourceRevision}
          lateSaves=${lateDeclarationSaves}
          run=${{
            applied: selectedModule.runId,
            known: knownRunIds,
            moveOf: (targetRun: string, fileRun: string | null) => runMoveOf(selectedModule, targetRun, rack, fileRun),
            onRead: (run: string | null) => {
              if (selectedModule.sourcePath === null) return
              const key = declaredRunKey(epoch, selectedModule.sourcePath)
              setDeclaredRuns((held) => (held.has(key) && held.get(key) === run ? held : new Map(held).set(key, run)))
            },
            subscribers: subscribedKeepers((subscriptions ?? []).filter((link) => link.moduleId === selectedModule.id && !link.runUnknown)),
          }}
          inputs=${{
            workerBinding: selectedModule.instance?.binding ?? null,
            candidatesOf: (runId: string) => inputCandidatesOf(selectedModule.installationId, runId, rack),
            visibility: selectedModule.wiring !== null && selectedModule.wiring.ok ? selectedModule.wiring.value.visibility : null,
          }}
          onSaved=${(cardGone: boolean) => {
            if (cardGone) setLateDeclarationSaves((count) => count + 1)
            void loadAddons('manual')
          }}
        />
      `}

      ${selectedModule !== null && selectedModule.installationId !== null && html`
        <${AddonSchedulesCard}
          key=${`schedules:${epoch}:${selectedModule.installationId}`}
          installationId=${selectedModule.installationId}
          canAdmin=${canAdminAddons}
        />
      `}

      ${selectedInstance && html`
        <div className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', background: 'var(--bg-2)' }}>
          <div className="wka-h" style=${{ flexWrap: 'wrap' }}>
            <h3>${selectedInstance.title} 제어</h3>
            <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
              ${musicStudioAddress !== undefined && html`
                <button type="button" className="btn-primary" onClick=${() => props.onNavigate(musicStudioPath(musicStudioAddress))}>Music Studio 열기</button>
              `}
              ${selectedSource && html`
                <button type="button" className="btn-ghost" onClick=${(event: ReactMouseEvent) => openSpectator(selectedSource, event.currentTarget as HTMLButtonElement)}>실시간 관전</button>
              `}
              ${selectedAttached && html`<button type="button" className="btn-ghost" onClick=${() => void handleObserve(selectedInstance.instance_id)}>관측</button>`}
              ${selectedAttached && canAdminAddons && html`
                <button type="button" className="btn-ghost" style=${{ color: 'var(--err-fg)' }} onClick=${() => requestDetach(selectedInstance)}>Detach</button>
              `}
            </div>
          </div>
          ${musicDiagnostic && html`
            <p role="status" data-testid="music-lane-diagnostic" style=${{ margin: 0, color: 'var(--warn-fg, var(--err-fg))', fontSize: 'var(--fs-xs)', overflowWrap: 'anywhere' }}>
              ${musicDiagnostic}
            </p>
          `}
          ${detachConfirm !== null && detachConfirm.instanceId === selectedInstance.instance_id && html`
            <div role="alertdialog" aria-label="Detach 확인" data-testid="addon-detach-confirm" className="wka-card"
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', borderColor: 'var(--err-fg)' }}>
              <div style=${{ color: 'var(--err-fg)', overflowWrap: 'anywhere' }}>${detachConfirmText(detachConfirm)}</div>
              <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
                <button type="button" className="btn-ghost" onClick=${() => setDetachConfirm(null)}>취소</button>
                <button type="button" className="btn-primary" style=${{ background: 'var(--err-fg)' }} onClick=${() => void handleDetach(detachConfirm.instanceId)}>Detach 확인</button>
              </div>
            </div>
          `}
          <${LaneAddonReadings} instance=${selectedInstance} rows=${rows} />
          ${selectedSchema
            ? html`<${LaneAddonActionForm}
                key=${`${epoch}:${selectedInstance.instance_id}:${selectedInstance.incarnation}`}
                schema=${selectedSchema}
                onSubmit=${(action: Record<string, unknown>) => void handleInvokeAction(selectedInstance, action)}
                onInvalid=${(message: string) => setBanner({ kind: 'err', text: `액션 입력 오류: ${message}` })}
              />`
            : html`<div className="dtable-absent">${selectedAttached ? '이 instance 는 action 을 광고하지 않습니다.' : '지난 기록에는 action 을 보낼 수 없습니다.'}</div>`}

          ${(selectedInstance.host_requests?.waiting?.length ?? 0) > 0 && html`
            <div style=${{ borderTop: '1px solid var(--line-1)', paddingTop: 'var(--sp-2)' }}>
              <div style=${{ fontSize: 'var(--fs-12)', fontWeight: 600, color: 'var(--warn-fg)', marginBottom: 'var(--sp-1)' }}>
                대기 중인 호스트 요청 (${selectedInstance.host_requests!.waiting!.length})
              </div>
              ${selectedInstance.host_requests!.waiting!.map((w) => html`
                <div key=${w.request_id} className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
                  ${w.request_id} · ${String(w.reason?.reason ?? 'waiting')}
                </div>
              `)}
            </div>
          `}
        </div>
      `}

      ${asksObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">Add-on 질문 조회 실패: ${asksObs.error.message}</div>
      `}

      ${asksObs.kind === 'value' && scopedAsks.visible.length > 0 && html`
        <div className="wka-card" data-testid="lane-addon-asks-panel" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', borderColor: 'var(--warn-border)' }}>
          <div className="wka-h">
            <h3>열린 Add-on 질문 (${scopedAsks.visible.length})</h3>
          </div>
          ${scopedAsks.visible.map((ask, askIndex) => html`
            <div key=${ask.ask_id} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
              <div style=${{ fontWeight: 600, fontSize: 'var(--fs-12)' }}>${ask.title}</div>
              <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                declaration=${ask.declaration_id} · ask=${ask.ask_id}
              </div>
              ${(ask.questions ?? []).map((q, qIdx) => {
                const qid = q.id ?? q.question_id ?? `q-${qIdx}`
                const key = `${ask.ask_id}:${qid}`
                const promptId = `${askPromptId}-${askIndex}-${qIdx}`
                return html`
                  <div key=${key} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', fontSize: 'var(--fs-12)' }}>
                    <div id=${promptId}>
                      <${MarkdownContent} text=${q.prompt ?? q.text ?? q.label ?? qid} />
                    </div>
                    ${canAdminAddons && html`
                      <input
                        type="text"
                        aria-labelledby=${promptId}
                        placeholder="응답 입력 (비우면 skipped)"
                        value=${askAnswersByKey[key] ?? ''}
                        onInput=${(e: SyntheticEvent) => setAskAnswersByKey((prev) => ({ ...prev, [key]: (e.target as HTMLInputElement).value }))}
                        style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                      />
                    `}
                  </div>
                `
              })}
              ${canAdminAddons
                ? html`
                    <button
                      type="button"
                      className="btn-primary"
                      style=${{ alignSelf: 'flex-start' }}
                      onClick=${() => void handleAnswerAddonAsk(ask)}
                    >
                      질문 응답 제출
                    </button>
                  `
                : html`
                    <div className="dtable-absent" data-testid="addon-ask-admin-locked" role="status">
                      Add-on 질문 응답 제출은 관리자 전용입니다.
                    </div>
                  `}
            </div>
          `)}
          ${scopedAsks.otherCount > 0 && html`
            <div className="dtable-absent" data-testid="lane-addon-other-asks-note" style=${{ fontSize: 'var(--fs-11)' }}>
              다른 모듈에 열린 질문 ${scopedAsks.otherCount}건이 있어요.
            </div>
          `}
        </div>
      `}

      ${asksObs.kind === 'value' && scopedAsks.visible.length === 0 && scopedAsks.otherCount > 0 && html`
        <div className="dtable-absent" data-testid="lane-addon-other-asks-note" style=${{ fontSize: 'var(--fs-11)' }}>
          다른 모듈에 열린 Add-on 질문 ${scopedAsks.otherCount}건이 있어요.
        </div>
      `}

      ${showMachineStreamCard && html`
        <section className="wka-card" aria-label="Machine 스트림" tabIndex=${-1} ref=${spectatorPanel}>
          <div className="wka-h" style=${{ flexWrap: 'wrap' }}>
            <h3>Machine 스트림</h3>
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

      ${showBrowserLaneCard && html`
        <div style=${{ display: 'contents' }} data-testid="browser-lane-section">
        <div className="wka-h">
          <h3>Browser Lane 클라이언트 & 온디맨드 탭</h3>
          <${RefreshButton} onRefresh=${() => loadBrowserLane()} />
        </div>

        ${browserState.kind === 'loading' && html`<div className="dtable-absent">Browser Lane 상태 확인 중…</div>`}

        ${browserState.kind === 'unattached_503' && html`
          <div
            className="wka-card"
            data-testid="browser-lane-503"
            role="status"
            style=${{ borderColor: 'var(--warn-border)', background: 'var(--warn-soft)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}
          >
            <div style=${{ fontWeight: 600, color: 'var(--warn-fg)' }}>
              ⚠ Browser Lane 미연결 (HTTP 503)
            </div>
            <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
              ${browserState.reason}
            </div>
            <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
              <button type="button" className="btn-ghost" onClick=${() => void loadCatalog()}>왼쪽 카탈로그에서 Add-on Attach</button>
              <${RefreshButton} label="다시 확인" onRefresh=${() => loadBrowserLane()} />
            </div>
          </div>
        `}

        ${browserState.kind === 'failed' && html`
          <div className="ap-error" role="alert">Browser Lane 조회 실패: ${browserState.message}</div>
        `}

        ${browserState.kind === 'ready' && (() => {
          const browserClients = browserState.data.clients
          const inventoryIssues = browserState.data.inventoryIssues
          return html`
          <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
            <div className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
              클라이언트 ${browserClients.length}개 · 인벤토리 ${browserState.data.inventoryComplete ? '완전' : '불완전'}
            </div>

            ${inventoryIssues.length > 0 && html`
              <div className="ap-error sev-warn" role="alert">
                ${inventoryIssues.map((iss, i) => html`
                  <div key=${i} className="mono" style=${{ fontSize: 'var(--fs-11)' }}>
                    [${iss.kind}] ${iss.message ?? iss.instanceId ?? ''}
                  </div>
                `)}
              </div>
            `}

            ${browserClients.length === 0
              ? html`<div className="dtable-absent">연결된 브라우저 클라이언트가 없습니다.</div>`
              : browserClients.map((client) => {
                  const tabs = tabsByClient[client.clientId]
                  return html`
                    <article key=${client.clientId} className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', background: 'var(--bg-2)' }}>
                      <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                        <div>
                          <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${client.browser} (${client.version})</div>
                          <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                            ${client.clientId} · ${client.transport} ${client.space ? `· space:${client.space.name}` : ''}
                          </div>
                        </div>
                        <button
                          type="button"
                          className="btn-primary"
                          style=${{ minWidth: '116px' }}
                          disabled=${readingClient === client.clientId}
                          onClick=${() => void handleReadOpenTabs(client)}
                        >
                          ${readingClient === client.clientId ? '읽는 중…' : 'Open Tabs 읽기'}
                        </button>
                      </div>
                      ${tabs && html`
                        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', borderTop: '1px solid var(--line-1)', paddingTop: 'var(--sp-1)' }}>
                          ${tabs.length === 0
                            ? html`<span className="dtable-absent" style=${{ fontSize: 'var(--fs-11)' }}>열린 탭 없음</span>`
                            : tabs.slice(0, 8).map((t) => html`
                                <div key=${t.id} style=${{ fontSize: 'var(--fs-11)', display: 'flex', gap: 'var(--sp-1)', minWidth: 0 }}>
                                  <span style=${{ color: t.active ? 'var(--ok-fg)' : 'var(--fg-3)' }}>${t.active ? '●' : '○'}</span>
                                  <span style=${{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>${t.title || t.url}</span>
                                </div>
                              `)}
                        </div>
                      `}
                    </article>
                  `
                })}
          </div>
        `
        })()}
        </div>
      `}
    </div>
  `

  return html`
    <div className="ov ov--split" data-testid="runtime-addons-tab">
      <header className="ov-head" style=${{ flexShrink: 0 }}>
        <div>
          <span className="ov-eyebrow">1 LANES · ADD-ONS</span>
          <h1>Lane Add-on 랙</h1>
        </div>
      </header>

      ${banner && html`
        <div
          role="alert"
          className="ap-error"
          style=${{ flexShrink: 0 }}
        >
          ${banner.text}
        </div>
      `}

      ${!canUseAddons
        ? html`
            <div className="wka-card" data-testid="addons-mode-notice" role="status" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
              Add-on 및 Browser Lane 제어는 워크스페이스 접근 권한이 있는 구성원(Admin/Worker) 세션에서만 사용할 수 있습니다.
            </div>
          `
        : html`
            <div style=${{ flex: '1 1 0%', minHeight: 0 }}>
              <${MasterDetail}
                splitId="runtime-addons-rack"
                masterLabel="Add-on 랙"
                detailLabel="고른 모듈과 랙 전체"
                defaultMasterWidth=${560}
                maxMasterWidth=${1100}
                selectionKey=${selectedModule?.id ?? selectedInstance?.instance_id ?? WHOLE_RACK_KEY}
                linkedKey=${props.entityId ?? null}
                master=${masterPane}
                detail=${detailPane}
              />
            </div>
          `}
    </div>
  `
}
