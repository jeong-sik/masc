/**
 * Workspace 2: `4 Keepers` (`/keepers`, `/keepers/:name/{chat,memory,portrait-candle,work-sandbox,config}`)
 *
 * Flattened 2-Pane Workspace:
 * - Left 260px virtualized Keeper Roster (`Companies | Attention | 24h Wall`, search,
 *   32px portrait + fixed kSigil, status dot, runtime, Ctx % pill, `+ Keeper 만들기`)
 * - Right Active Keeper Detail:
 *   - 48px `portrait.png` Hero with Candle Brass 14% halo + lifecycle controls
 *   - Entity Tabs: `Chat` (+ Opt-In Right Debug Companion `⌘.`), `Memory`,
 *     `Portrait & Candle`, `Work & Sandbox`, `Files`, `Config`, `Prompt`.
 */

import { useToggleToolbar } from '../../components/primitives/use-manual-tabs'
import { NAV_ACCESS_COPY, resolveCopy } from '../../lib/copy'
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
import { currentRoute, isKeeperTimeline, KEEPER_TIMELINE, keeperScreenCopy, parseKeeperEntityTab, type KeeperEntityTab } from '../../routes/router'
import { isMobileViewport } from '../../shell/shell-state'
import { registerSubroutePreloader } from '../registry'
import type { WorkspaceViewProps } from '../types'
import { canAccessKeeperPrivateContent, isSignedInAccountMember } from './keeper-access'
import { keeperRowName, parseKeeperTurnPreviewEvent } from './keeper-observer-events'
import { sameKeeperListingScope } from './keeper-roster-pages'
import {
  type KeeperListing,
  type KeeperRosterRead,
  type KeeperRosterSource,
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
import { keeperTurnsObservation } from './turn-elapsed'
import { KeeperDeletionRecords } from './keeper-deletion-records'
import { KeeperHeader, type KeeperHeaderProps } from './keeper-header'
import { KeeperChatTab } from './keeper-chat-tab'
import { prepareWardrobeRequest, keeperChatDraftScope, useWorkspaceChatDraft } from './keeper-chat-draft'
import type { KeeperConfigTabProps } from './keeper-config-tab'
import type { KeeperMemoryTabProps } from './keeper-memory-tab'
import type { KeeperPortraitCandleTabProps } from './keeper-portrait-candle-tab'
import { KeeperGroupBar, type KeeperGroupFilter } from './keeper-group-bar'
import { PersonalKeepersWorkspace } from './personal-keepers-workspace'
import { clampSplitSize, SplitHandle, useSplitSize } from '../../components/primitives/split-handle'
import { loadCallNames } from '../runtime/model-names'
import { ModelsFollower } from './model-parts'
import { useKeeperAddonSubscriptions } from './keeper-addon-subscriptions'
import { useKeeperChannelBindings } from './keeper-channel-bindings'
import { connectorTimeline } from './connector-timeline-entry'
import { useKeeperIdentityConnections } from './keeper-identity-connections'
import type { KeeperOwnership, KeeperRosterItem } from './types'
import { isEditableTarget, isImeComposing } from '../../lib/keyboard'
import './keepers.css'
import './keeper-ux.css'
import { ROUTE, keeperPath } from '../../routes/paths'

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

function parseKeepersScope(raw: string | undefined): KeepersScope | null {
  if (raw === 'operator' || raw === 'personal') return raw
  return null
}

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

export function preloadKeeperEntityTab(tab: KeeperEntityTab | string): Promise<void> {
  switch (parseKeeperEntityTab(tab)) {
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
  const [openingTimeline, setOpeningTimeline] = useState(false)
  const epoch = sessionEpoch.value
  const mobile = isMobileViewport.value
  const workspaceRef = useRef<HTMLDivElement>(null)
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
  const turnsObservation = keeperTurnsObservation(turns)
  const [localSelectedName, setLocalSelectedName] = useState<string | null>(props.entityId ?? null)
  const [selectedGroup, setSelectedGroup] = useState<KeeperGroupFilter>(null)
  const [groupsRevision, setGroupsRevision] = useState(0)
  const [deletionsRevision, setDeletionsRevision] = useState(0)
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
  useEffect(() => {
    if (mobile || timelineOpen || !isOperatorScope) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (!event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
      if (event.code !== 'KeyB') return
      if (isEditableTarget(event.target)) return
      if (document.querySelector('[role="dialog"][aria-modal="true"]')) return
      event.preventDefault()
      toggleRosterCollapsed()
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [mobile, timelineOpen, isOperatorScope, toggleRosterCollapsed])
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
    const turns = queueSource('turns', async () => {
      if (await refreshSource('turns', 'sse') === 'scope_changed' && current()) refreshGroups()
    })
    const list = queueSource('listing', async (name) => {
      const before = resourceCache.peek<KeeperListing>(keeperRosterSources.listing)
      const outcome = await refreshSource('listing', 'sse', name)
      if (!current()) return
      if (outcome === 'scope_changed') {
        refreshGroups()
        return
      }
      const after = resourceCache.peek<KeeperListing>(keeperRosterSources.listing)
      if (after?.kind !== 'value' || after.refreshError) return
      if (before?.kind === 'value' && !sameKeeperListingScope(before.data, after.data)) {
        refreshGroups()
      } else if (needsTurnRefresh(before, after.data)) {
        // A row signal can introduce/remove a Keeper, including at the page boundary.
        // Its control token and waiting inventory come from the turns census.
        resourceCache.invalidateKey(keeperRosterSources.turns)
        turns()
      }
    })
    let groupsScheduled = false
    const refreshGroups = () => {
      if (groupsScheduled) return
      groupsScheduled = true
      queueMicrotask(() => {
        groupsScheduled = false
        if (current()) setGroupsRevision(revision => revision + 1)
      })
    }
    const refreshMembership = () => {
      resourceCache.invalidateKey(keeperRosterSources.listing)
      resourceCache.invalidateKey(keeperRosterSources.turns)
      refreshGroups()
      list()
      turns()
    }
    const unsub = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (topics.includes(keeperRosterSources.listing)) list()
      else if (topics.includes('keeper_row_changed')) list(keeperRowName(frame.data))
      if (topics.includes(keeperRosterSources.turns)) turns()
      if (topics.includes('keeper_roster_changed')) refreshGroups()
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
      const event = parseKeeperTurnPreviewEvent(frame.event, frame.data)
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

  // A phone has no group bar, so it applies no group filter: one left from a
  // wider window would hide Keepers with no way to clear it.
  const groupFilter = mobile ? null : selectedGroup
  const filteredRoster = useMemo(() => {
    if (!groupFilter || roster.kind !== 'value') return roster
    return {
      ...roster,
      data: roster.data.filter((k) => k.group === groupFilter.group),
    }
  }, [roster, groupFilter])

  const activeKeeper = useMemo<KeeperRosterItem | null>(() => {
    if (rosterItems.length === 0) return null
    const wanted = props.entityId ?? localSelectedName
    if (wanted) {
      const exact = rosterItems.find((k) => k.name === wanted)
      if (exact) return exact
      // Entity route with explicit keeper id must not fall back to first roster row
      // (wrong keeper would hide the requested error detail during load window).
      if (props.entityId) return null
    }
    return rosterItems[0] ?? null
  }, [rosterItems, props.entityId, localSelectedName])

  const draftSelection = isOperatorScope && session.kind === 'signed_in'
    && (activeTab === 'chat' || activeTab === 'portrait-candle')
    ? JSON.stringify([epoch, session.workspaceId, session.accountId, props.entityId ?? localSelectedName]) : null
  const draftScope = draftSelection === null ? null : keeperChatDraftScope(activeKeeper, session, epoch)
  const composerDraft = useWorkspaceChatDraft(listing, draftSelection, draftScope)

  const rosterReadError = keeperReadError(roster)

  const retryListing = async () => {
    const before = resourceCache.peek<KeeperListing>(keeperRosterSources.listing)
    const outcome = await refreshSource('listing', 'manual')
    if (currentSessionEpoch() !== epoch) return
    if (outcome === 'scope_changed') {
      setGroupsRevision(previous => previous + 1)
      return
    }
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
      setLocalSelectedName(name)
      props.onNavigate(keeperPath(name, activeTab))
    },
    [props, activeTab],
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
    prepareWardrobeRequest(composerDraft, request)
    handleSelectTab('chat')
  }

  const refreshGroupMembership = useCallback(() => {
    setGroupsRevision((revision) => revision + 1)
    void refreshRoster('manual')
  }, [refreshRoster])

  const handleCreatedKeeper = useCallback(
    (name: string) => {
      setLocalSelectedName(name)
      refreshGroupMembership()
      props.onNavigate(keeperPath(name, 'chat'))
    },
    [props, refreshGroupMembership],
  )

  const handleDeletedKeeper = useCallback(() => {
    setLocalSelectedName(null)
    setDeletionsRevision((revision) => revision + 1)
    refreshGroupMembership()
    props.onNavigate(ROUTE.keepers)
  }, [props, refreshGroupMembership])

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
        <section className="kp-stage" aria-label="Keeper 워크스페이스">
          <div className="kp-scroll-pane">
            <div className="kp-card" data-testid="keepers-mode-notice" role="status">
              <h3>Keepers Workspace</h3>
              <p className="kp-roster-sub">
                현재 세션 상태에서는 Keeper 목록을 조회할 수 없습니다. 워크스페이스 멤버 계정으로 로그인 후 이용하세요.
              </p>
            </div>
          </div>
        </section>
      </div>
    `
  }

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
            title="워크스페이스 공용 Operator Fleet"
            onClick=${() => handleSelectScope('operator')}
          >
            Operator
          </button>
          <button
            type="button"
            ...${scopeBar.toggle('personal')}
            className="kp-mode-btn"
            data-testid="keepers-scope-personal"
            title="내 계정이 소유한 개인 Keeper"
            onClick=${() => handleSelectScope('personal')}
          >
            Personal
          </button>
        </div>
    `}
  `

  if (!timelineOpen && scope === 'personal' && signedInAccount !== null) {
    return html`
      <div className="kp-workspace-shell" data-workspace="keepers" data-keepers-scope="personal">
        <${PersonalKeepersWorkspace}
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
      </div>
    `
  }

  // Resolve the optional timeline chunk on intent. The regular roster
  // remains interactive while the first navigation loads its component.
  const openTimeline = async () => {
    const origin = currentRoute.peek()
    setOpeningTimeline(true)
    try {
      await connectorTimeline.preload()
    } catch {
      // Normal navigation gives the workspace error boundary its retry path.
    } finally {
      setOpeningTimeline(false)
    }
    // The last click wins. `origin` is the router's address at the click, not this screen's, so a click on a
    // screen kept on display while the next one loads still opens the timeline; a move made while the code
    // loaded cancels it.
    if (origin === currentRoute.peek() && epoch === currentSessionEpoch() && canAccessMemberWorkspace(authSession.peek())) {
      props.onNavigate(KEEPER_TIMELINE.path)
    }
  }

  if (timelineOpen) {
    return html`
      <div ref=${workspaceRef} className="kp-workspace-shell" data-workspace="keepers" data-keepers-scope=${personalTimeline ? 'personal' : 'operator'}>
        ${followsModels && html`<${ModelsFollower} />`}
        <section className="kp-scroll-pane ct-pane" aria-label=${personalTimeline ? '내 계정 커넥터' : '워크스페이스 커넥터'}>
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
  const noticeInDetail = mobile ? Boolean(props.entityId) : activeKeeper === null
  const turnUnavailable = (keeper: KeeperRosterItem) => turnRows !== null
    && (turnRows.get(keeper.name)?.status === 'unavailable' || missingTurn(keeper, turnRows))
  const selectedUnavailable = activeKeeper !== null && turnUnavailable(activeKeeper)
  // A row omitted from a successful read is still unknown to the header.
  // An explicit failure can be retried even when the roster alone cannot
  // establish that the reader normally sees this turn.
  const needsRetry = (keeper: KeeperRosterItem) => turnUnavailable(keeper)
    && (turnRows?.has(keeper.name) || canAccessKeeperPrivateContent(keeper.ownership, session))
  const visibleUnavailable = (activeKeeper !== null && (!mobile || noticeInDetail) && needsRetry(activeKeeper))
    || (!noticeInDetail && filteredRoster.kind === 'value' && filteredRoster.data.some(needsRetry))
  const readNotice = html`<${KeeperRosterNotice} roster=${roster} turns=${turns}
    unavailable=${visibleUnavailable} retryRoster=${retryListing} retryTurns=${() => refreshSource('turns', 'manual')} />`
  return html`
    <div ref=${workspaceRef} className="kp-workspace-shell" data-workspace="keepers" data-keepers-scope="operator" data-keeper-pane=${props.entityId ? 'detail' : 'list'}>
      ${followsModels && html`<${ModelsFollower} />`}
      <!-- A phone keeps the list: groups, group assignment and the connector timeline
           (in the More sheet) stay on wider screens. -->
      ${!mobile && html`
        <${KeeperGroupBar}
          keepers=${rosterItems}
          groupsRevision=${groupsRevision}
          selectedGroup=${selectedGroup}
          onSelectGroup=${setSelectedGroup}
          activeKeeper=${activeKeeper}
          onSelectKeeper=${handleSelectKeeper}
          onGroupAssigned=${refreshGroupMembership}
          connectorAction=${isMember && html`
            <button type="button" className="btn-ghost btn-compact" disabled=${openingTimeline}
              onPointerEnter=${() => void connectorTimeline.preload().catch(() => {})}
              onFocus=${() => void connectorTimeline.preload().catch(() => {})}
              onClick=${openTimeline}>
              ${openingTimeline ? '타임라인 여는 중…' : resolveCopy(NAV_ACCESS_COPY.connectorTimeline)}
            </button>
          `}
        />
      `}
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
          footerSlot=${canAccessAdmin(session) && !mobile && html`
            <${KeeperDeletionRecords} key=${`deletions:${epoch}`} revision=${deletionsRevision} />
          `}
          turnPreviews=${fleetTurnPreviews}
          roster=${filteredRoster}
          turnsObservation=${turnsObservation}
          selectedKeeper=${activeKeeper?.name ?? null}
          onSelectKeeper=${handleSelectKeeper}
          onCreatedKeeper=${handleCreatedKeeper}
          collapsed=${!mobile && rosterCollapsed}
          onCollapseRoster=${!mobile ? toggleRosterCollapsed : undefined}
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

        <section className="kp-stage" aria-label="Keeper 워크스페이스" tabIndex="-1">
        ${noticeInDetail && readNotice}
        ${!activeKeeper
          ? html`
              <div className="kp-scroll-pane">
                ${!mobile && rosterCollapsed && html`
                  <button
                    type="button"
                    className="btn-ghost btn-sm kp-roster-expand-btn"
                    data-testid="keeper-roster-expand-btn"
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
                      ? `Keeper 목록에서 ${props.entityId}를 찾을 수 없습니다.`
                      : !canAccessAdmin(session)
                        ? '목록에서 Keeper를 고르세요.'
                        : roster.data.length === 0
                          ? '「+ Keeper 만들기」를 눌러 첫 Keeper를 만드세요.'
                          : '목록에서 Keeper를 고르거나 「+ Keeper 만들기」로 새로 만드세요.'}
                  </div>
                `}
                ${props.entityId && html`<a className="btn-ghost" href="#/keepers">목록으로 돌아가기</a>`}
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
                onDeleted=${handleDeletedKeeper}
                compact=${mobile && activeTab === 'chat'}
                rosterCollapsed=${!mobile && rosterCollapsed}
                onToggleRoster=${toggleRosterCollapsed}
              />

              <div className="kp-body" id=${panelId} role=${props.entityId ? undefined : 'tabpanel'}
                aria-labelledby=${props.entityId ? undefined : `${panelId}-tab-${activeTab}`}>
                <h2 className="sr-only">${resolveCopy(keeperScreenCopy(activeTab, props.route.query))}</h2>
                ${activeTab === 'chat' && html`
                  <${KeeperChatTab}
                    key=${draftScope ?? `chat:${epoch}:${activeKeeper.name}`}
                    composerDraft=${composerDraft}
                    keeper=${activeKeeper}
                    turnSnapshot=${turns}
                    onInspect=${props.onInspect}
                    onSelectKeeper=${handleSelectKeeper}
                    onMutated=${() => void refreshRoster('manual')}
                  />
                `}
                ${activeTab !== 'chat' && html`
                  <${Suspense} fallback=${null}>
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
                `}
              </div>
            `}
      </section>
      </div>
    </div>
  `
}

export default KeepersWorkspace
