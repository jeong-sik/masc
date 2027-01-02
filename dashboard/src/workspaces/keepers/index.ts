/**
 * Workspace 2: `4 Keepers` (`/keepers`, `/keepers/:name/{chat,memory,portrait-candle,work-sandbox,config}`)
 *
 * Flattened 2-Pane Workspace:
 * - Left 260px virtualized Keeper Roster: search, the order of the list (`그룹 | 주의 | 24시간`),
 *   a heading for each group, and two lines for each Keeper
 * - Right Active Keeper Detail:
 *   - 48px `portrait.png` Hero with Candle Brass 14% halo + lifecycle controls
 *   - Entity Tabs: `Chat` (+ Opt-In Right Debug Companion `⌘.`), `Memory`,
 *     `Portrait & Candle`, `Work & Sandbox`, `Files`, `Config`, `Prompt`.
 */

import { useToggleToolbar } from '../../components/primitives/use-manual-tabs'
import { resolveCopy } from '../../lib/copy'
import { chatPictureChoice } from './keeper-chat-picture'
import { html } from '../../lib/html'
import {
  Suspense,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useId,
  useRef,
  useState,
  type FocusEvent as ReactFocusEvent,
  type RefObject,
} from 'react'
import { computed, useSignal, type ReadonlySignal } from '@preact/signals-react'
import {
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  sessionEpoch,
} from '../../core/auth'
import { extractObserverTopics, keeperRosterSources, markViewSynced, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { isKeeperTimeline, keeperScreenCopy, keeperSegmentOf, navigate, parseKeeperEntityTab, type KeeperEntityTab } from '../../routes/router'
import { isMobileViewport, pushShellToast } from '../../shell/shell-state'
import { registerSubroutePreloader } from '../subroute-preloaders'
import type { WorkspaceViewProps } from '../types'
import { canAccessKeeperPrivateContent, isSignedInAccountMember } from './keeper-access'
import { keeperEvent, parseKeeperTurnPreviewEvent } from './keeper-observer-events'
import type { KeeperGroupChange } from './keeper-group-moves'
import { sameKeeperListingScope } from './keeper-roster-pages'
import {
  type KeeperListing,
  type KeeperRosterRead,
  type KeeperRosterSource,
  acceptSavedKeeperGroup,
  loadKeeperRosterSource,
  readKeeperRosterSources,
} from './keeper-roster-read'
import {
  NO_FLEET_TURN_PREVIEWS,
  retainFleetTurnPreview,
  withObservedTurn,
  type FleetTurnPreviews,
} from './fleet-turn-previews'
import { KeeperRoster, type KeeperRosterProps } from './keeper-roster'
import { keeperReadError, KeeperRosterNotice } from './keeper-roster-notice'
import { filterAndSortRoster } from './keeper-roster-view'
import { useKeeperTurnsObservation } from './turn-elapsed'
import { KeeperDeletionRecords } from './keeper-deletion-records'
import { deletionRequests } from './keeper-deletion-drafts'
import { KeeperHeader, type KeeperHeaderProps } from './keeper-header'
import type { KeeperChatTabProps } from './keeper-chat-tab'
import {
  parseSplitWallLayout,
  SPLIT_WALL_MAX_PINS,
  SPLIT_WALL_MIN_PINS,
  SPLIT_WALL_VIEW,
  splitWallPath,
  splitWallStorageKey,
  useSplitWallState,
  type SplitWallLayout,
} from './keeper-split-wall-state'
import { keeperChatDraft, keeperChatDraftScope, prepareWardrobeRequest } from './keeper-chat-draft'
import type { KeeperConfigTabProps } from './keeper-config-tab'
import type { KeeperMemoryTabProps } from './keeper-memory-tab'
import type { KeeperPortraitCandleTabProps } from './keeper-portrait-candle-tab'
import type { PersonalKeepersWorkspaceProps } from './personal-keepers-workspace'
import { clampSplitSize, SplitHandle, useSplitSize } from '../../components/primitives/split-handle'
import { loadCallNames } from '../runtime/model-names'
import { ModelsFollower } from './model-parts'
import { useKeeperAddonSubscriptions } from './keeper-addon-subscriptions'
import { useKeeperChannelBindings } from './keeper-channel-bindings'
import { connectorTimeline } from './connector-timeline-entry'
import { useKeeperIdentityConnections } from './keeper-identity-connections'
import type { KeeperOwnership, KeeperRosterItem } from './types'
import { useShortcutHandler } from '../../core/shortcut-dispatcher'
import './keepers.css'
import './keeper-ux.css'
import { ROUTE, keeperCausalWaterfallPath, keeperPath } from '../../routes/paths'

const ROSTER_COLLAPSED_STORAGE_KEY = 'masc:keeper-roster-collapsed:v1'

function readRosterCollapsed(): boolean {
  try {
    return typeof window !== 'undefined' && window.localStorage.getItem(ROSTER_COLLAPSED_STORAGE_KEY) === '1'
  } catch {
    return false
  }
}

function writeRosterCollapsed(collapsed: boolean): void {
  try {
    if (typeof window !== 'undefined') {
      window.localStorage.setItem(ROSTER_COLLAPSED_STORAGE_KEY, collapsed ? '1' : '0')
    }
  } catch { /* ignore storage errors */ }
}

export type KeepersScope = 'operator' | 'personal'

const ROSTER_MIN = 200
const ROSTER_MAX = 440
const DETAIL_MIN = 260
const SPLIT_WALL_PATH = splitWallPath()

function parseKeepersScope(raw: string | undefined): KeepersScope | null {
  if (raw === 'operator' || raw === 'personal') return raw
  return null
}

const keeperChatTab = createPreloadableLazy<KeeperChatTabProps>(
  async () => (await import('./keeper-chat-tab')).KeeperChatTab,
)
const personalKeepersWorkspace = createPreloadableLazy<PersonalKeepersWorkspaceProps>(
  async () => (await import('./personal-keepers-workspace')).PersonalKeepersWorkspace,
)
const keeperSplitWall = createPreloadableLazy(
  async () => (await import('./keeper-split-wall')).KeeperSplitWall,
)
const keeperMemoryTab = createPreloadableLazy<KeeperMemoryTabProps>(
  async () => (await import('./keeper-memory-tab')).KeeperMemoryTab,
)
const keeperPortraitCandleTab = createPreloadableLazy<KeeperPortraitCandleTabProps>(
  async () => (await import('./keeper-portrait-candle-tab')).KeeperPortraitCandleTab,
)
const keeperWorkSandboxTab = createPreloadableLazy<{
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
  readonly onNavigate: WorkspaceViewProps['onNavigate']
  readonly onInspect: WorkspaceViewProps['onInspect']
}>(async () => (await import('./keeper-work-sandbox-tab')).KeeperWorkSandboxTab)
const keeperFilesTab = createPreloadableLazy<{
  readonly keeperName: string
}>(async () => (await import('./keeper-files-tab')).KeeperFilesTab)
const keeperConfigTab = createPreloadableLazy<KeeperConfigTabProps>(
  async () => (await import('./keeper-config-tab')).KeeperConfigTab,
)
const keeperPromptTab = createPreloadableLazy<{
  readonly keeperName: string
  readonly ownership?: KeeperOwnership
}>(async () => (await import('./keeper-prompt-tab')).KeeperPromptTab)

export function preloadPersonalKeepersWorkspace(): Promise<void> {
  return personalKeepersWorkspace.preload()
}

export function preloadKeeperSplitWall(): Promise<void> {
  return keeperSplitWall.preload()
}

export function preloadKeeperEntityTab(tab: KeeperEntityTab | string): Promise<void> {
  switch (parseKeeperEntityTab(tab)) {
    case 'chat':
      return keeperChatTab.preload()
    case 'memory':
      return keeperMemoryTab.preload()
    case 'portrait-candle':
      return keeperPortraitCandleTab.preload()
    case 'work-sandbox':
      return keeperWorkSandboxTab.preload()
    case 'files':
      return keeperFilesTab.preload()
    case 'config':
      return keeperConfigTab.preload()
    case 'prompt':
      return keeperPromptTab.preload()
    default:
      return Promise.resolve()
  }
}

function ScopeFocusRestore({ scopeRef }: { readonly scopeRef: RefObject<HTMLDivElement | null> }) {
  useLayoutEffect(() => {
    if (document.activeElement === document.body) {
      scopeRef.current?.querySelector<HTMLButtonElement>('[aria-pressed="true"]')?.focus()
    }
  }, [scopeRef])
  return null
}

registerSubroutePreloader('keepers', (tab) => {
  void preloadKeeperEntityTab(tab).catch(() => {})
})

interface ObservedTurns {
  readonly turnPreviews: ReadonlySignal<FleetTurnPreviews>
}

function missingTurn(keeper: KeeperRosterItem, rows: ReadonlyMap<string, unknown>) {
  return !keeper.declaration && keeper.phase === 'running' && !keeper.paused && !rows.has(keeper.name)
}

function needsTurnRefresh(before: Observed<KeeperListing> | undefined, after: KeeperListing) {
  if (before?.kind === 'value') {
    return before.data.rows.length !== after.rows.length
      || before.data.rows.some((row, i) => row.name !== after.rows[i]?.name)
  }
  // A census can predate the first successful listing. Reconcile its gaps
  // once on recovery, before deciding which gaps need a manual retry.
  const { turns } = readKeeperRosterSources()
  return turns.kind === 'value' && !turns.stale && after.rows.some(row => missingTurn(row, turns.data))
}

// The roster with the previews the fleet's turns have sent since the turns
// snapshot. It is a component of its own, so a preview redraws the rows on
// screen and not the tab beside them.
function ObservedKeeperRoster({ turnPreviews, ...rest }: Omit<KeeperRosterProps, 'turnPreviews'> & ObservedTurns) {
  return html`<${KeeperRoster} ...${rest} turnPreviews=${turnPreviews.value} />`
}

// The header with its Keeper's turn as the stream last described it. It is a
// component of its own and follows its own Keeper's previews, so a preview
// redraws the header of the Keeper it is about and nothing else.
function ObservedKeeperHeader({ turnPreviews, keeper, ...rest }: KeeperHeaderProps & ObservedTurns) {
  const name = keeper.name
  const received = useMemo(() => computed(() => turnPreviews.value.get(name)), [turnPreviews, name])
  return html`<${KeeperHeader} ...${rest} keeper=${withObservedTurn(keeper, received.value)} />`
}
export function KeepersWorkspace(props: WorkspaceViewProps) {
  const session = authSession.value
  const isMember = canAccessMemberWorkspace(session)
  const signedInAccount = isSignedInAccountMember(session) ? session : null
  const { route } = props
  const routeScope = parseKeepersScope(route.query.scope)
  const [selectedScope, setSelectedScope] = useState<KeepersScope>(() => routeScope ?? 'operator')
  const prevRouteRef = useRef(route)
  const scopeRef = useRef<HTMLDivElement>(null)
  const restoreScopeFocus = useRef(false)
  const changeScope = useCallback((next: KeepersScope) => {
    restoreScopeFocus.current = scopeRef.current?.contains(document.activeElement) === true
    setSelectedScope(next)
  }, [])
  useEffect(() => {
    if (prevRouteRef.current !== route) {
      prevRouteRef.current = route
      changeScope(routeScope ?? 'operator')
    }
  }, [route, routeScope, changeScope])
  const scope: KeepersScope = selectedScope === 'personal' && signedInAccount !== null
    ? 'personal'
    : 'operator'
  const timelineOpen = isMember && isKeeperTimeline(route)
  const personalTimeline = timelineOpen && (routeScope === 'personal' || !canAccessAdmin(session))
  const isOperatorScope = isMember && (timelineOpen ? !personalTimeline : scope === 'operator')
  // The roster, the header and the timeline name the account that answers next.
  const followsModels = isOperatorScope && canAccessAdmin(session)
  const epoch = sessionEpoch.value
  const mobile = isMobileViewport.value
  const workspaceRef = useRef<HTMLDivElement>(null)
  const stageRef = useRef<HTMLElement>(null)
  const panelId = useId()
  const scopeBar = useToggleToolbar(scope)
  // The two scopes mount different roster trees. Keep the keyboard on the
  // selected switch when activation replaces the button that held focus.
  useLayoutEffect(() => {
    if (!restoreScopeFocus.current) return
    restoreScopeFocus.current = false
    scopeRef.current?.querySelector<HTMLButtonElement>('[aria-pressed="true"]')?.focus()
  }, [scope])
  const lastFocus = useRef<{ control: HTMLElement; workspace: HTMLDivElement; epoch: number } | null>(null)

  useLayoutEffect(() => {
    const noteFocus = (event: FocusEvent) => {
      const control = event.target
      const workspace = workspaceRef.current
      lastFocus.current = workspace && control instanceof HTMLElement
        && (workspace.contains(control) || control.closest('[data-keeper-detail-nav]'))
        ? { control, workspace, epoch }
        : null
    }
    const noteBlur = (event: FocusEvent) => {
      const previous = lastFocus.current
      if (!previous || previous.control !== event.target) return
      queueMicrotask(() => {
        // The reader left a visible control, or the browser removed focus from a hidden one.
        if (lastFocus.current === previous && previous.control.getClientRects().length > 0) {
          lastFocus.current = null
        }
      })
    }
    document.addEventListener('focusin', noteFocus)
    document.addEventListener('focusout', noteBlur)
    return () => {
      document.removeEventListener('focusin', noteFocus)
      document.removeEventListener('focusout', noteBlur)
    }
  }, [epoch])

  useLayoutEffect(() => {
    const previous = lastFocus.current
    const workspace = workspaceRef.current
    if (!previous || previous.workspace !== workspace || previous.epoch !== epoch) return
    if (previous.control.getClientRects().length > 0) return
    const active = document.activeElement
    if (active !== previous.control && active !== document.body) return
    const target = props.entityId
      ? workspace.querySelector<HTMLElement>('.kp-stage')
      : workspace.querySelector<HTMLElement>('.kp-roster-row[data-selected="true"]')
        ?? workspace.querySelector<HTMLElement>('.kp-roster')
    target?.focus({ preventScroll: true })
  }, [epoch, mobile, props.entityId])

  const { roster: listing, turns } = readKeeperRosterSources()
  const listedRows = listing.kind === 'value' ? listing.data.rows : null
  const turnRows = turns.kind === 'value' ? turns.data : null
  const joinedRows = useMemo(() => listedRows && turnRows && listedRows.map((keeper) => {
    const turn = turnRows.get(keeper.name)
    return turn ? {
      ...keeper,
      active_turn: turn.active,
      chat_control_token: turn.chat_control_token,
      waiting_summary: turn.waiting,
    } : keeper
  }), [listedRows, turnRows])
  const roster = useMemo(() => listing.kind === 'value'
    ? { ...listing, data: joinedRows ?? listing.data.rows } : listing, [listing, joinedRows])
  // The merged roster carries the listing's read time, so the running-turn
  // rows' own read time and freshness travel beside it.
  const turnsObservation = useKeeperTurnsObservation(turns)
  const [localSelectedName, setLocalSelectedName] = useState<string | null>(props.entityId ?? null)
  const kpRootRef = useRef<HTMLDivElement>(null)
  const [rosterCollapsed, setRosterCollapsed] = useState<boolean>(() => readRosterCollapsed())
  const rosterCollapsedRef = useRef(rosterCollapsed)
  rosterCollapsedRef.current = rosterCollapsed
  const pendingRosterFocusRef = useRef<'expand' | 'collapse' | null>(null)
  const toggleRosterCollapsed = useCallback(() => {
    const next = !rosterCollapsedRef.current
    const active = document.activeElement
    const root = kpRootRef.current
    if (next) {
      pendingRosterFocusRef.current = (
        active === document.body
        || (active instanceof Node && (root?.querySelector('.kp-roster')?.contains(active) ?? false))
      )
        ? 'expand'
        : null
    } else {
      pendingRosterFocusRef.current = (
        active === document.body
        || (active instanceof Element && active.closest('[data-testid="keeper-roster-expand-btn"]') !== null)
      )
        ? 'collapse'
        : null
    }
    rosterCollapsedRef.current = next
    writeRosterCollapsed(next)
    setRosterCollapsed(next)
  }, [])
  useLayoutEffect(() => {
    const intent = pendingRosterFocusRef.current
    if (intent === null) return
    const root = kpRootRef.current
    if (intent === 'expand') {
      if (mobile) {
        pendingRosterFocusRef.current = null
        return
      }
      if (rosterCollapsed) {
        pendingRosterFocusRef.current = null
        const target = root?.querySelector<HTMLElement>('[data-testid="keeper-roster-expand-btn"]')
          ?? root?.querySelector<HTMLElement>('.kp-stage')
        target?.focus({ preventScroll: true })
      }
    } else if (!rosterCollapsed || mobile) {
      pendingRosterFocusRef.current = null
      const target = root?.querySelector<HTMLElement>('[data-testid="keeper-roster-collapse-btn"]')
        ?? root?.querySelector<HTMLElement>('.kp-roster')
      target?.focus({ preventScroll: true })
    }
  }, [rosterCollapsed, mobile])
  useShortcutHandler(
    'workspace',
    (event) => {
      if (!event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return false
      if (event.code !== 'KeyB') return false
      event.preventDefault()
      toggleRosterCollapsed()
      return true
    },
    {
      id: 'keepers:roster-focus-toggle',
      enabled: !mobile && !timelineOpen && isOperatorScope,
    },
  )
  // Reserve space for the header controls and editor. The splitter, its
  // keyboard steps and the grid must all start at the same visible width.
  const [rosterMax, setRosterMax] = useState(ROSTER_MAX)
  useLayoutEffect(() => {
    const root = kpRootRef.current
    if (!root || !isOperatorScope || mobile) return
    const handle = root.querySelector<HTMLElement>(':scope > .split-handle')
    if (!handle) return
    const measure = () => {
      if (root.clientWidth === 0) return
      const available = root.clientWidth - handle.offsetWidth - DETAIL_MIN
      setRosterMax(clampSplitSize(available, ROSTER_MIN, ROSTER_MAX, ROSTER_MAX))
    }
    measure()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(measure)
    observer.observe(root)
    return () => observer.disconnect()
  }, [isOperatorScope, mobile, timelineOpen])
  const { size: rosterWidth, setSize: setRosterWidth } = useSplitSize({
    id: 'keepers-roster',
    defaultSize: 260,
    min: ROSTER_MIN,
    max: rosterMax,
  })
  const reads = useRef<Record<KeeperRosterSource, Promise<KeeperRosterRead> | null>>({ listing: null, turns: null })
  const activeTab: KeeperEntityTab = parseKeeperEntityTab(props.entityTab)

  useEffect(() => {
    if (props.entityId) {
      setLocalSelectedName(props.entityId)
    }
  }, [props.entityId])

  const refreshSource = useCallback(async (
    source: KeeperRosterSource, reason: 'mount' | 'manual' | 'sse', name: string | null = null,
  ) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return 'settled' as const
    const startEpoch = currentSessionEpoch()
    const read = loadKeeperRosterSource(source, reason, name)
    reads.current[source] = read
    const outcome = await read.finally(() => {
      if (reads.current[source] === read) reads.current[source] = null
    })
    if (currentSessionEpoch() === startEpoch && !reads.current.listing && !reads.current.turns) markViewSynced()
    return outcome
  }, [])
  const refreshRoster = useCallback((reason: 'mount' | 'manual') =>
    Promise.all([refreshSource('listing', reason), refreshSource('turns', reason)]), [refreshSource])

  useEffect(() => {
    if (!isOperatorScope) return
    void refreshRoster('mount')
    // The roster and the header name models and accounts from this. A session that may not see accounts reads nothing.
    void loadCallNames('mount')
  }, [epoch, isOperatorScope, refreshRoster])

  // The roster and the header mark each Keeper's attached services from one read.
  useKeeperIdentityConnections(isOperatorScope)
  // And the channels each Keeper is bound through from another.
  useKeeperChannelBindings(isOperatorScope)
  // And the Add-ons each Keeper subscribes to from a third.
  useKeeperAddonSubscriptions(isOperatorScope)

  useEffect(() => {
    if (!isOperatorScope) return
    let disposed = false
    const current = () => !disposed && currentSessionEpoch() === epoch
    // Each source waits only for its own outstanding request. Frames delivered
    // together fold into one read; changes arriving during it get a fresh read.
    const queueSource = (source: KeeperRosterSource, load: (name: string | null) => Promise<unknown>) => {
      let running = false
      let pending: { name: string | null } | null = null
      return (name: string | null = null) => {
        pending = { name: pending === null || pending.name === name ? name : null }
        if (running) return
        running = true
        queueMicrotask(async () => {
          try {
            while (current() && pending !== null) {
              if (reads.current[source]) await reads.current[source]
              if (!current()) return
              const target = pending.name
              pending = null
              await load(target)
            }
          } finally {
            running = false
          }
        })
      }
    }
    const turns = queueSource('turns', () => refreshSource('turns', 'sse'))
    const list = queueSource('listing', async (name) => {
      const before = resourceCache.peek<KeeperListing>(keeperRosterSources.listing)
      const outcome = await refreshSource('listing', 'sse', name)
      if (!current() || outcome === 'scope_changed') return
      const after = resourceCache.peek<KeeperListing>(keeperRosterSources.listing)
      if (after?.kind !== 'value' || after.refreshError) return
      if (before?.kind === 'value' && !sameKeeperListingScope(before.data, after.data)) return
      if (needsTurnRefresh(before, after.data)) {
        // A row signal can introduce/remove a Keeper, including at the page boundary.
        // Its control token and waiting inventory come from the turns census.
        resourceCache.invalidateKey(keeperRosterSources.turns)
        turns()
      }
    })
    const refreshMembership = () => {
      resourceCache.invalidateKey(keeperRosterSources.listing)
      resourceCache.invalidateKey(keeperRosterSources.turns)
      list()
      turns()
    }
    const unsub = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (topics.includes(keeperRosterSources.listing)) list()
      else if (topics.includes('keeper_row_changed')) list(keeperEvent(frame.data)?.keeper)
      if (topics.includes(keeperRosterSources.turns)) turns()
    })
    const unsubResync = subscribeObserverResync(refreshMembership)
    const unsubReconnect = subscribeObserverReconnect(refreshMembership)
    return () => {
      disposed = true
      unsub()
      unsubResync()
      unsubReconnect()
    }
  }, [epoch, isOperatorScope, refreshSource])

  // The turns snapshot is read again only when a turn begins or ends. What a
  // turn does in between arrives here. A preview is kept across a gap in the
  // stream: it is laid over a turn only when it carries that turn's own owner
  // key and a revision past the snapshot's, and the server keys each turn anew.
  const fleetTurnPreviews = useSignal<FleetTurnPreviews>(NO_FLEET_TURN_PREVIEWS)
  useEffect(() => {
    // A preview belongs to the session that received it.
    fleetTurnPreviews.value = NO_FLEET_TURN_PREVIEWS
    return subscribeObserverFrames((frame) => {
      const event = parseKeeperTurnPreviewEvent(frame.data)
      if (!event) return
      fleetTurnPreviews.value = retainFleetTurnPreview(fleetTurnPreviews.peek(), event.keeperName, {
        ownerKey: event.ownerKey,
        preview: event.preview,
        receivedAt: Date.now(),
        live: true,
      })
    })
  }, [epoch, fleetTurnPreviews])

  const rosterItems: readonly KeeperRosterItem[] = roster.kind === 'value' ? roster.data : []
  const visibleKeeperNames = useMemo<ReadonlySet<string>>(
    () => new Set(rosterItems.map((item) => item.name)),
    [rosterItems],
  )

  const splitWallKey = splitWallStorageKey(session, scope)
  const authoritativeNames = useMemo<ReadonlySet<string> | null>(() => {
    if (listing.kind !== 'value' || listing.data.truncated !== false) return null
    return new Set(listing.data.rows.map((k) => k.name))
  }, [listing])
  const splitWall = useSplitWallState(splitWallKey, authoritativeNames)
  const {
    togglePin: toggleSplitWallPin,
    unpin: unpinSplitWallKeeper,
    setActive: setSplitWallActiveState,
    setLayout: setSplitWallLayoutState,
    applyPreset: applySplitWallPreset,
    openGraphKeeper,
    setPaneKind: setSplitWallPaneKindState,
    clearPins: clearSplitWallPinsState,
  } = splitWall
  const routeWall = !props.entityId && route.query.view === SPLIT_WALL_VIEW
  const routePreset = routeWall ? parseSplitWallLayout(route.query.preset) : null
  const [localWallOpen, setLocalWallOpen] = useState(routeWall)
  const wallRouteSig = `${route.path}\0${props.entityId ?? ''}\0${props.entityTab ?? ''}\0${route.query.view ?? ''}\0${route.query.preset ?? ''}\0${route.query.scope ?? ''}`
  const prevWallRouteSigRef = useRef(wallRouteSig)
  useEffect(() => {
    if (routePreset !== null) {
      setSplitWallLayoutState(routePreset)
    }
  }, [routePreset, setSplitWallLayoutState])
  useEffect(() => {
    if (prevWallRouteSigRef.current === wallRouteSig) return
    prevWallRouteSigRef.current = wallRouteSig
    setLocalWallOpen(routeWall)
    setSplitWallActiveState(routeWall)
  }, [wallRouteSig, routeWall, setSplitWallActiveState])
  useEffect(() => {
    if (routeWall && splitWall.state.pinned.length < SPLIT_WALL_MIN_PINS && listing.kind === 'value') {
      setLocalWallOpen(false)
      navigate(ROUTE.keepers, { replace: true })
    }
  }, [routeWall, splitWall.state.pinned.length, listing.kind])
  const splitWallActive =
    !props.entityId
    && splitWall.state.pinned.length >= SPLIT_WALL_MIN_PINS
    && (routeWall || localWallOpen)

  /** The Keeper on display while none is chosen: the first of the list at that time. It stays while the list changes. */
  const [unchosenName, setUnchosenName] = useState<string | null>(null)
  const activeKeeper = useMemo<KeeperRosterItem | null>(() => {
    const wanted = props.entityId ?? localSelectedName
    if (wanted) {
      const exact = rosterItems.find((k) => k.name === wanted)
      if (exact) return exact
      // Entity route with explicit keeper id must not fall back to first roster row
      // (wrong keeper would hide the requested error detail during load window).
      if (props.entityId) return null
    }
    return rosterItems.find((k) => k.name === unchosenName) ?? filterAndSortRoster(rosterItems, 'companies', '')[0] ?? null
  }, [rosterItems, props.entityId, localSelectedName, unchosenName])
  if (!props.entityId && activeKeeper !== null && activeKeeper.name !== localSelectedName && activeKeeper.name !== unchosenName) {
    setUnchosenName(activeKeeper.name)
  }

  const activeSegment = keeperSegmentOf(activeTab, route.query)
  const stageScrollKey = `${splitWallActive ? 'wall' : activeKeeper?.name ?? ''}\0${activeTab}\0${activeSegment ?? ''}`
  const prevStageScrollKeyRef = useRef(stageScrollKey)
  useLayoutEffect(() => {
    if (prevStageScrollKeyRef.current === stageScrollKey) return
    prevStageScrollKeyRef.current = stageScrollKey
    if (stageRef.current) stageRef.current.scrollTop = 0
  }, [stageScrollKey])

  const draftScope = keeperChatDraftScope(activeKeeper, session, epoch)

  const rosterReadError = keeperReadError(roster)

  const retryListing = async () => {
    const before = resourceCache.peek<KeeperListing>(keeperRosterSources.listing)
    const outcome = await refreshSource('listing', 'manual')
    if (currentSessionEpoch() !== epoch) return
    if (outcome === 'scope_changed') return
    const after = resourceCache.peek<KeeperListing>(keeperRosterSources.listing)
    if (after?.kind !== 'value' || after.refreshError) return
    // A good or pending turn census can outlive a failed listing. It is
    // hidden until that listing confirms the workspace again.
    const census = resourceCache.peek(keeperRosterSources.turns)
    if ((before?.kind !== 'value' && census?.kind === 'failed') || needsTurnRefresh(before, after.data)) {
      await refreshSource('turns', 'manual')
    }
  }

  const handleSelectKeeper = useCallback(
    (name: string) => {
      setLocalWallOpen(false)
      setSplitWallActiveState(false)
      setLocalSelectedName(name)
      props.onNavigate(keeperPath(name, activeTab))
    },
    [setSplitWallActiveState, props, activeTab],
  )

  const handleTogglePinKeeper = useCallback(
    (name: string) => {
      const prevCount = splitWall.state.pinned.length
      const outcome = toggleSplitWallPin(name)
      if (outcome === 'limit_reached') {
        pushShellToast(`분할 월은 최대 ${SPLIT_WALL_MAX_PINS}개의 Keeper까지 고정할 수 있습니다.`, 'info')
        return
      }
      if (outcome === 'pinned' && prevCount < SPLIT_WALL_MIN_PINS && prevCount + 1 >= SPLIT_WALL_MIN_PINS) {
        setLocalWallOpen(true)
        props.onNavigate(SPLIT_WALL_PATH)
      } else if (outcome === 'unpinned' && prevCount - 1 < SPLIT_WALL_MIN_PINS) {
        setLocalWallOpen(false)
        if (routeWall) navigate(ROUTE.keepers, { replace: true })
      }
    },
    [splitWall.state.pinned.length, toggleSplitWallPin, props, routeWall],
  )

  const handleUnpinKeeperFromWall = useCallback(
    (name: string) => {
      const remaining = splitWall.state.pinned.filter((item) => item !== name).length
      unpinSplitWallKeeper(name)
      if (remaining < SPLIT_WALL_MIN_PINS) {
        setLocalWallOpen(false)
        if (routeWall) navigate(ROUTE.keepers, { replace: true })
      }
    },
    [splitWall.state.pinned, unpinSplitWallKeeper, routeWall],
  )

  const handleToggleSplitWall = useCallback(() => {
    if (splitWallActive) {
      setLocalWallOpen(false)
      setSplitWallActiveState(false)
      if (routeWall) props.onNavigate(ROUTE.keepers)
    } else if (splitWall.state.pinned.length >= SPLIT_WALL_MIN_PINS) {
      setLocalWallOpen(true)
      setSplitWallActiveState(true)
      props.onNavigate(SPLIT_WALL_PATH)
    }
  }, [splitWallActive, setSplitWallActiveState, routeWall, props, splitWall.state.pinned.length])

  const handleExitSplitWall = useCallback(() => {
    setLocalWallOpen(false)
    setSplitWallActiveState(false)
    if (routeWall) props.onNavigate(ROUTE.keepers)
  }, [setSplitWallActiveState, routeWall, props])

  const handleClearPinnedKeepers = useCallback(() => {
    setLocalWallOpen(false)
    clearSplitWallPinsState()
    if (routeWall) navigate(ROUTE.keepers, { replace: true })
  }, [clearSplitWallPinsState, routeWall])

  const handleChangeSplitWallLayout = useCallback(
    (nextLayout: SplitWallLayout, candidates: readonly string[]) => {
      applySplitWallPreset(nextLayout, candidates)
      if (routeWall) {
        navigate(splitWallPath(nextLayout), { replace: true })
      }
    },
    [applySplitWallPreset, routeWall],
  )

  const handleGraphKeeper = useCallback(
    (from: string, name: string) => {
      const next = openGraphKeeper(from, name)
      if (routeWall && next !== splitWall.state.layout) navigate(splitWallPath(next), { replace: true })
    },
    [openGraphKeeper, routeWall, splitWall.state.layout],
  )

  const handleOpenFullChatFromWall = useCallback(
    (name: string) => {
      setLocalWallOpen(false)
      setSplitWallActiveState(false)
      setLocalSelectedName(name)
      props.onNavigate(keeperPath(name, 'chat'))
    },
    [setSplitWallActiveState, props],
  )

  const handleOpenKeeperTurn = useCallback(
    (name: string, turnRef: string) => {
      if (!visibleKeeperNames.has(name)) return
      setLocalWallOpen(false)
      setSplitWallActiveState(false)
      setLocalSelectedName(name)
      props.onNavigate(keeperCausalWaterfallPath(name, turnRef))
    },
    [visibleKeeperNames, setSplitWallActiveState, props],
  )

  const handleSelectTab = useCallback(
    (tab: KeeperEntityTab) => {
      if (!activeKeeper) return
      props.onNavigate(keeperPath(activeKeeper.name, tab))
    },
    [props, activeKeeper],
  )

  const openWardrobeChatDraft = (request: string) => {
    if (!draftScope || draftScope !== keeperChatDraftScope(activeKeeper, authSession.peek(), currentSessionEpoch())) return
    prepareWardrobeRequest(keeperChatDraft(draftScope), request)
    handleSelectTab('chat')
  }

  const handleCreatedKeeper = useCallback(
    (name: string) => {
      setLocalWallOpen(false)
      setSplitWallActiveState(false)
      setLocalSelectedName(name)
      void refreshRoster('manual')
      props.onNavigate(keeperPath(name, 'chat'))
    },
    [setSplitWallActiveState, props, refreshRoster],
  )

  const handleDeletedKeeper = useCallback((names: readonly string[]) => {
    void refreshRoster('manual')
    const current = props.entityId ?? localSelectedName
    if (current && names.includes(current)) {
      setLocalSelectedName(null)
      if (props.entityId) props.onNavigate(ROUTE.keepers)
    }
  }, [props, localSelectedName, refreshRoster])

  const handleSelectScope = useCallback((nextScope: KeepersScope) => {
    if (nextScope === scope) return
    changeScope(nextScope)
    setLocalSelectedName(null)
    if (nextScope === 'personal') {
      props.onNavigate(`${ROUTE.keepers}?scope=personal`)
    } else {
      props.onNavigate(ROUTE.keepers)
    }
  }, [props, scope, changeScope])

  if (!isMember) {
    return html`
      <div className="kp-root" data-workspace="keepers">
        <section className="kp-stage" aria-label="Keeper 작업 공간">
          <div className="kp-scroll-pane">
            <div className="kp-card" data-testid="keepers-mode-notice" role="status">
              <h3>Keepers</h3>
              <p className="kp-roster-sub">
                현재 세션 상태에서는 Keeper 목록을 조회할 수 없습니다. 작업 공간 구성원 계정으로 로그인한 뒤 이용하세요.
              </p>
            </div>
          </div>
        </section>
      </div>
    `
  }

  const personalToggle = scopeBar.toggle('personal')
  const preloadPersonal = () => { void personalKeepersWorkspace.preload().catch(() => {}) }
  const scopeSwitcher = html`
    ${!mobile && html`
      <button type="button" className="sr-only"
        onClick=${() => workspaceRef.current?.querySelector<HTMLElement>('.kp-stage')?.focus()}>
        Keeper 목록을 건너뛰고 상세로 이동
      </button>
    `}
    ${signedInAccount !== null && html`
        <div ref=${scopeRef} className="kp-modes kp-scope-modes" ...${scopeBar.list} aria-label="Keeper 소유 범위" data-testid="keepers-scope-switcher">
          <button
            type="button"
            ...${scopeBar.toggle('operator')}
            className="kp-mode-btn"
            data-testid="keepers-scope-operator"
            title="작업 공간 공용 운영 Keeper"
            onClick=${() => handleSelectScope('operator')}
          >
            운영 Keeper
          </button>
          <button
            type="button"
            ...${personalToggle}
            className="kp-mode-btn"
            data-testid="keepers-scope-personal"
            title="내 계정이 소유한 개인 Keeper"
            onPointerEnter=${preloadPersonal}
            onPointerDown=${preloadPersonal}
            onFocus=${(event: ReactFocusEvent<HTMLButtonElement>) => {
              personalToggle.onFocus(event)
              preloadPersonal()
            }}
            onClick=${() => handleSelectScope('personal')}
          >
            개인 Keeper
          </button>
        </div>
    `}
  `

  if (!timelineOpen && scope === 'personal' && signedInAccount !== null) {
    return html`
      <div className="kp-workspace-shell" data-workspace="keepers" data-keepers-scope="personal">
        <${Suspense} fallback=${html`
          <div ref=${workspaceRef} className="kp-root">
            <aside className="kp-roster">
              <div className="kp-roster-head">${scopeSwitcher}</div>
            </aside>
            <section className="kp-stage" aria-label="개인 Keeper 작업 공간">
              <div className="kp-scroll-pane">
                <p className="kp-empty" role="status">개인 Keeper 화면을 여는 중…</p>
              </div>
            </section>
          </div>
        `}>
          <${personalKeepersWorkspace.Component}
            key=${`ma:${epoch}:${signedInAccount.accountId}`}
            workspaceRef=${workspaceRef}
            scopeSlot=${scopeSwitcher}
            session=${signedInAccount}
            route=${route}
            subroute=${props.subroute}
            entityId=${props.entityId}
            entityTab=${props.entityTab}
            onNavigate=${props.onNavigate}
            onInspect=${props.onInspect}
            onSwitchToOperatorFleet=${() => handleSelectScope('operator')}
          />
          <${ScopeFocusRestore} scopeRef=${scopeRef} />
        <//>
      </div>
    `
  }

  if (timelineOpen) {
    return html`
      <div ref=${workspaceRef} className="kp-workspace-shell" data-workspace="keepers" data-keepers-scope=${personalTimeline ? 'personal' : 'operator'}>
        ${followsModels && html`<${ModelsFollower} />`}
        <section className="kp-scroll-pane ct-pane" aria-label=${personalTimeline ? '내 계정 커넥터' : '작업 공간 커넥터'}>
          <${Suspense} fallback=${html`<p role="status">커넥터 타임라인 여는 중…</p>`}>
            <${connectorTimeline.Component}
              key=${personalTimeline ? JSON.stringify(['personal', epoch, signedInAccount?.accountId])
                : listing.kind === 'value' ? JSON.stringify(listing.data.observerInstance ?? null) : 'pending'}
              route=${route}
              roster=${rosterItems} loading=${roster.kind === 'loading'} error=${rosterReadError}
              coverage=${listing.kind === 'value' ? listing.data : undefined}
              retryRoster=${() => void retryListing()}
              back=${() => props.onNavigate(personalTimeline ? ROUTE.keepers + '?scope=personal' : ROUTE.keepers)}
              onKeeper=${(name: string) => props.onNavigate(keeperPath(name, 'chat'))} />
          <//>
        </section>
      </div>
    `
  }

  // One announcement and retry action in a pane the operator can reach.
  const noticeInDetail = mobile
    ? (splitWallActive || Boolean(props.entityId))
    : (rosterCollapsed || (!splitWallActive && activeKeeper === null))
  const turnUnavailable = (keeper: KeeperRosterItem) => turnRows !== null
    && (turnRows.get(keeper.name)?.status === 'unavailable' || missingTurn(keeper, turnRows))
  const selectedUnavailable = activeKeeper !== null && turnUnavailable(activeKeeper)
  // A row omitted from a successful read is still unknown to the header.
  // An explicit failure can be retried even when the roster alone cannot
  // establish that the reader normally sees this turn.
  const needsRetry = (keeper: KeeperRosterItem) => turnUnavailable(keeper)
    && (turnRows?.has(keeper.name) || canAccessKeeperPrivateContent(keeper.ownership, session))
  const visibleUnavailable = (activeKeeper !== null && (!mobile || noticeInDetail) && needsRetry(activeKeeper))
    || (!noticeInDetail && roster.kind === 'value' && roster.data.some(needsRetry))
  const readNotice = html`<${KeeperRosterNotice} roster=${roster} turns=${turns}
    unavailable=${visibleUnavailable} retryRoster=${retryListing} retryTurns=${() => refreshSource('turns', 'manual')} />`
  const awaitingDeletion = deletionRequests.value.some(item => item.keeper === props.entityId)
  const deletionsInDetail = mobile ? (splitWallActive || Boolean(props.entityId)) : rosterCollapsed
  const deletions = canAccessAdmin(session) && html`
    <${KeeperDeletionRecords} key=${`deletions:${epoch}`}
      roster=${roster.kind === 'value' ? rosterItems : undefined}
      onCompleted=${handleDeletedKeeper} />
  `
  return html`
    <div ref=${workspaceRef} className="kp-workspace-shell" data-workspace="keepers" data-keepers-scope="operator" data-keeper-pane=${splitWallActive || props.entityId ? 'detail' : 'list'}>
      ${followsModels && html`<${ModelsFollower} />`}
      <div
        ref=${kpRootRef}
        className="kp-root"
        data-resizable="true"
        data-roster-collapsed=${!mobile && rosterCollapsed ? 'true' : undefined}
        style=${{ '--kp-roster-w': `${rosterWidth}px` } as Record<string, string>}
      >
        <${ObservedKeeperRoster}
          scopeSlot=${scopeSwitcher}
          readNotice=${!noticeInDetail && readNotice}
          footerSlot=${!deletionsInDetail && deletions}
          turnPreviews=${fleetTurnPreviews}
          roster=${roster}
          turnsObservation=${turnsObservation}
          selectedKeeper=${activeKeeper?.name ?? null}
          onSelectKeeper=${handleSelectKeeper}
          onCreatedKeeper=${handleCreatedKeeper}
          onGroupsChanged=${(change: KeeperGroupChange) => {
            if (change.kind === 'updated' && listing.kind === 'value') acceptSavedKeeperGroup(epoch, listing.data, change)
            return refreshSource('listing', 'manual')
          }}
          collapsed=${!mobile && rosterCollapsed}
          onCollapseRoster=${!mobile ? toggleRosterCollapsed : undefined}
          pinnedKeepers=${splitWall.state.pinned}
          splitWallActive=${splitWallActive}
          onTogglePinKeeper=${handleTogglePinKeeper}
          onToggleSplitWall=${handleToggleSplitWall}
          onClearPinnedKeepers=${handleClearPinnedKeepers}
          onPreloadSplitWall=${() => { void keeperSplitWall.preload().catch(() => {}) }}
        />

        <${SplitHandle}
          id="keepers-roster"
          orientation="vertical"
          value=${rosterWidth}
          defaultSize=${260}
          min=${ROSTER_MIN}
          max=${rosterMax}
          cssVar="--kp-roster-w"
          targetRef=${kpRootRef}
          onChange=${(next: number) => { if (next !== rosterWidth) setRosterWidth(next) }}
          label="Keeper 로스터 너비 조절"
        />

        <section ref=${stageRef} className="kp-stage" aria-label="Keeper 작업 공간" tabIndex="-1">
        ${deletionsInDetail && deletions}
        ${noticeInDetail && readNotice}
        ${splitWallActive
          ? html`
              <${Suspense} fallback=${html`<div className="kp-scroll-pane"><p className="kp-empty" role="status">분할 월을 여는 중…</p></div>`}>
                <${keeperSplitWall.Component}
                  key=${`${splitWallKey}:${epoch}`}
                  pinnedNames=${splitWall.state.pinned}
                  rosterItems=${rosterItems}
                  rosterStatus=${roster.kind}
                  rosterTruncated=${listing.kind === 'value' && listing.data.truncated !== false}
                  rosterError=${rosterReadError ?? null}
                  onRetryRoster=${() => void retryListing()}
                  turnPreviews=${fleetTurnPreviews}
                  turnsObservation=${turnsObservation}
                  turnSnapshot=${turns}
                  layout=${splitWall.state.layout}
                  paneKinds=${splitWall.state.paneKinds}
                  onPaneKindChange=${setSplitWallPaneKindState}
                  onNavigate=${props.onNavigate}
                  rosterCollapsed=${!mobile && rosterCollapsed}
                  onToggleRoster=${toggleRosterCollapsed}
                  onLayoutChange=${handleChangeSplitWallLayout}
                  onOpenGraphKeeper=${handleGraphKeeper}
                  onUnpinKeeper=${handleUnpinKeeperFromWall}
                  onOpenFullChat=${handleOpenFullChatFromWall}
                  onExitSplitWall=${handleExitSplitWall}
                  onMutated=${() => void refreshRoster('manual')}
                />
              <//>
            `
          : !activeKeeper
          ? html`
              <div className="kp-scroll-pane">
                ${!mobile && rosterCollapsed && html`
                  <button
                    type="button"
                    className="btn-ghost btn-sm kp-roster-expand-btn"
                    data-testid="keeper-roster-expand-btn"
                    aria-expanded=${false}
                    aria-label="목록 펼치기 · Keeper 전환 (Alt+B)"
                    title="목록 펼치기 (Alt+B)"
                    onClick=${toggleRosterCollapsed}
                  >
                    <span>목록 펼치기 · Keeper 전환</span>
                  </button>
                `}
                ${roster.kind === 'value' && rosterReadError === undefined && html`
                  <div className="kp-empty" role="status">
                    ${props.entityId
                      ? awaitingDeletion
                        ? `${props.entityId} · 삭제 기록에서 정리 상태를 확인하세요.`
                        : `Keeper 목록에서 ${props.entityId}를 찾을 수 없습니다.`
                      : !canAccessAdmin(session)
                        ? '목록에서 Keeper를 고르세요.'
                        : roster.data.length === 0
                          ? '「+ Keeper 만들기」를 눌러 첫 Keeper를 만드세요.'
                          : '목록에서 Keeper를 고르거나 「+」로 새로 만드세요.'}
                  </div>
                `}
                ${props.entityId && html`
                  <div className="kp-lifecycle-bar"><a className="btn-ghost" href="#/keepers">목록으로 돌아가기</a></div>
                `}
              </div>
            `
          : html`
              <${ObservedKeeperHeader}
                key=${`hdr:${epoch}:${activeKeeper.name}`}
                turnPreviews=${fleetTurnPreviews}
                keeper=${activeKeeper}
                turnStatus=${selectedUnavailable ? 'unreported' : turns.kind}
                panelId=${panelId}
                activeTab=${activeTab}
                query=${route.query}
                onSelectTab=${handleSelectTab}
                onLifecycleMutated=${() => void refreshRoster('manual')}
                compact=${/* One that never started has no chat to make room for, and is started from here. */ mobile && activeTab === 'chat' && !activeKeeper.declaration}
                rosterCollapsed=${!mobile && rosterCollapsed}
                onToggleRoster=${toggleRosterCollapsed}
              />

              <div className="kp-body" id=${panelId} role=${props.entityId ? undefined : 'tabpanel'}
                aria-labelledby=${props.entityId ? undefined : `${panelId}-tab-${activeTab}`}>
                <h2 className="sr-only">${resolveCopy(keeperScreenCopy(activeTab, props.route.query))}</h2>
                <${Suspense} fallback=${null}>
                  ${activeTab === 'chat' && html`
                    <${keeperChatTab.Component}
                      key=${draftScope ?? `chat:${epoch}:${activeKeeper.name}`}
                      keeper=${activeKeeper}
                      visibleKeepers=${visibleKeeperNames}
                      turnSnapshot=${turns}
                      picture=${chatPictureChoice(activeKeeper.name, route.query, props.onNavigate)}
                      onInspect=${props.onInspect}
                      onSelectKeeper=${handleSelectKeeper}
                      onOpenKeeperTurn=${handleOpenKeeperTurn}
                      onMutated=${() => void refreshRoster('manual')}
                    />
                  `}
                  ${activeTab === 'memory' && html`
                    <${keeperMemoryTab.Component}
                      key=${`mem:${epoch}:${activeKeeper.name}`}
                      route=${route}
                      keeperName=${activeKeeper.name}
                      ownership=${activeKeeper.ownership}
                    />
                  `}
                  ${activeTab === 'portrait-candle' && html`
                    <${keeperPortraitCandleTab.Component}
                      key=${`pc:${epoch}:${activeKeeper.name}`}
                      route=${route}
                      keeper=${activeKeeper}
                      onOpenChatDraft=${draftScope ? openWardrobeChatDraft : undefined}
                      onMutated=${() => void refreshRoster('manual')}
                    />
                  `}
                  ${activeTab === 'work-sandbox' && html`
                    <${keeperWorkSandboxTab.Component}
                      key=${`ws:${epoch}:${activeKeeper.name}`}
                      keeperName=${activeKeeper.name}
                      ownership=${activeKeeper.ownership}
                      onNavigate=${props.onNavigate}
                      onInspect=${props.onInspect}
                    />
                  `}
                  ${activeTab === 'files' && html`
                    <${keeperFilesTab.Component}
                      key=${`files:${epoch}:${activeKeeper.name}`}
                      keeperName=${activeKeeper.name}
                    />
                  `}
                  ${activeTab === 'config' && html`
                    <${keeperConfigTab.Component}
                      key=${`cfg:${epoch}:${activeKeeper.name}`}
                      route=${route}
                      keeperName=${activeKeeper.name}
                      ownership=${activeKeeper.ownership}
                      onMutated=${() => void refreshRoster('manual')}
                    />
                  `}
                  ${activeTab === 'prompt' && html`
                    <${keeperPromptTab.Component}
                      key=${`prompt:${epoch}:${activeKeeper.name}`}
                      keeperName=${activeKeeper.name}
                      ownership=${activeKeeper.ownership}
                    />
                  `}
                <//>
              </div>
            `}
      </section>
      </div>
    </div>
  `
}
