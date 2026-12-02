/**
 * Workspace 2: `4 Keepers` (`/keepers`, `/keepers/:name/{chat,memory,portrait-candle,work-sandbox,config}`)
 *
 * Flattened 2-Pane Workspace:
 * - Left 260px virtualized Keeper Roster (`Companies | Attention | 24h Wall`, search,
 *   32px portrait + fixed kSigil, status dot, runtime, Ctx % pill, `+ Create Keeper`)
 * - Right Active Keeper Detail:
 *   - 48px `portrait.png` Hero with Candle Brass 14% halo + lifecycle controls
 *   - 5 Entity Tabs: `Chat` (+ Opt-In Right Debug Companion `⌘.`), `Memory`,
 *     `Portrait & Candle`, `Work & Sandbox`, `Config`.
 */

import { html } from 'htm/preact'
import { Suspense } from 'preact/compat'
import { computed, useSignal, type ReadonlySignal } from '@preact/signals'
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { authSession, currentSessionEpoch, isSingleUserMember, sessionEpoch } from '../../core/auth'
import { extractObserverTopics, markViewSynced, observerConnected, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { parseKeeperEntityTab, type KeeperEntityTab } from '../../routes/router'
import { isMobileViewport } from '../../shell/shell-state'
import { registerSubroutePreloader } from '../registry'
import type { WorkspaceViewProps } from '../types'
import {
  KEEPER_ROSTER_OBSERVER_TOPICS,
  loadKeeperRoster,
  parseKeeperTurnPreviewEvent,
  readKeeperRosterSources,
} from './keepers-api'
import {
  NO_FLEET_TURN_PREVIEWS,
  retainFleetTurnPreview,
  withObservedTurn,
  type FleetTurnPreviews,
} from './fleet-turn-previews'
import { KeeperRoster, type KeeperRosterProps } from './keeper-roster'
import { KeeperHeader, type KeeperHeaderProps } from './keeper-header'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperGroupBar, type KeeperGroupFilter } from './keeper-group-bar'
import { PersonalKeepersWorkspace } from './personal-keepers-workspace'
import { SplitHandle, useSplitSize } from '../../components/primitives/split-handle'
import { loadSetupInventory } from '../runtime/setup-inventory-read'
import type { KeeperRosterItem } from './types'
import './keepers.css'

const keeperMemoryTab = createPreloadableLazy<{ readonly keeperName: string }>(
  async () => (await import('./keeper-memory-tab')).KeeperMemoryTab,
)
const keeperPortraitCandleTab = createPreloadableLazy<{
  readonly keeper: KeeperRosterItem
  readonly onMutated: () => void
}>(async () => (await import('./keeper-portrait-candle-tab')).KeeperPortraitCandleTab)
const keeperWorkSandboxTab = createPreloadableLazy<{
  readonly keeperName: string
  readonly onNavigate: WorkspaceViewProps['onNavigate']
  readonly onInspect: WorkspaceViewProps['onInspect']
}>(async () => (await import('./keeper-work-sandbox-tab')).KeeperWorkSandboxTab)
const keeperConfigTab = createPreloadableLazy<{
  readonly keeperName: string
  readonly onMutated: () => void
}>(async () => (await import('./keeper-config-tab')).KeeperConfigTab)
const keeperPromptTab = createPreloadableLazy<{
  readonly keeperName: string
}>(async () => (await import('./keeper-prompt-tab')).KeeperPromptTab)

export function preloadKeeperEntityTab(tab: KeeperEntityTab | string): Promise<void> {
  switch (parseKeeperEntityTab(tab)) {
    case 'memory':
      return keeperMemoryTab.preload()
    case 'portrait-candle':
      return keeperPortraitCandleTab.preload()
    case 'work-sandbox':
      return keeperWorkSandboxTab.preload()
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
  const isSingleUser = isSingleUserMember(session)
  const epoch = sessionEpoch.value
  const mobile = isMobileViewport.value
  const workspaceRef = useRef<HTMLDivElement>(null)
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
  const roster = useMemo(() => {
    if (listing.kind !== 'value' || turns.kind !== 'value') return listing
    return {
      ...listing,
      data: listing.data.map((keeper) => {
        const turn = turns.data.get(keeper.name)
        return turn
          ? {
              ...keeper,
              active_turn: turn.active,
              chat_control_token: turn.chat_control_token,
              waiting_summary: turn.waiting,
            }
          : keeper
      }),
    }
  }, [listing, turns])
  // The merged roster carries the listing's read time, so the running-turn
  // rows' own read time and freshness travel beside it.
  const turnsObservation = turns.kind === 'value'
    ? { observedAt: turns.updatedAt, live: !turns.stale }
    : null
  const [localSelectedName, setLocalSelectedName] = useState<string | null>(props.entityId ?? null)
  const [selectedGroup, setSelectedGroup] = useState<KeeperGroupFilter>(null)
  const [groupsRevision, setGroupsRevision] = useState(0)
  const kpRootRef = useRef<HTMLDivElement>(null)
  const { size: rosterWidth, setSize: setRosterWidth } = useSplitSize({
    id: 'keepers-roster',
    defaultSize: 260,
    min: 200,
    max: 440,
  })
  const rosterRead = useRef<ReturnType<typeof loadKeeperRoster> | null>(null)
  const activeTab: KeeperEntityTab = parseKeeperEntityTab(props.entityTab)

  useEffect(() => {
    if (props.entityId) {
      setLocalSelectedName(props.entityId)
    }
  }, [props.entityId])

  const refreshRoster = useCallback(async (reason: 'mount' | 'sse' | 'manual') => {
    if (!isSingleUserMember(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    // Wait for any superseded read before starting a replacement snapshot.
    if (reason === 'sse' && rosterRead.current) await rosterRead.current
    if (currentSessionEpoch() !== startEpoch) return
    const read = loadKeeperRoster(reason)
    rosterRead.current = read
    await read
    if (rosterRead.current === read) rosterRead.current = null
    if (currentSessionEpoch() !== startEpoch) return
    markViewSynced()
  }, [])

  useEffect(() => {
    if (!isSingleUser) return
    void refreshRoster('mount')
    // The roster and header name each runtime's account from this read.
    void loadSetupInventory('mount')
  }, [epoch, isSingleUser, refreshRoster])

  useEffect(() => {
    if (!isSingleUser) return
    let timer: ReturnType<typeof setTimeout> | null = null
    let pending = false
    let running = false
    let disposed = false
    let membershipChanged = false
    const schedule = () => {
      if (disposed) return
      pending = true
      if (running || timer !== null) return
      timer = setTimeout(() => {
        timer = null
        pending = false
        if (membershipChanged) {
          membershipChanged = false
          setGroupsRevision((revision) => revision + 1)
        }
        running = true
        void refreshRoster('sse').finally(() => {
          running = false
          if (pending) schedule()
        })
      }, 450)
    }
    const refreshMembership = () => {
      membershipChanged = true
      schedule()
    }
    const unsub = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (topics.includes('keeper_roster_changed')) refreshMembership()
      else if (topics.some((topic) => KEEPER_ROSTER_OBSERVER_TOPICS.includes(topic))) schedule()
    })
    const unsubResync = subscribeObserverResync(refreshMembership)
    const unsubReconnect = subscribeObserverReconnect(refreshMembership)
    let wasConnected = observerConnected.peek()
    const unsubConnection = observerConnected.subscribe((connected) => {
      if (connected && !wasConnected) refreshMembership()
      wasConnected = connected
    })
    return () => {
      disposed = true
      unsub()
      unsubResync()
      unsubReconnect()
      unsubConnection()
      if (timer) clearTimeout(timer)
    }
  }, [isSingleUser, refreshRoster])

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

  const filteredRoster = useMemo(() => {
    if (!selectedGroup || roster.kind !== 'value') return roster
    return {
      ...roster,
      data: roster.data.filter((k) => k.group === selectedGroup.group),
    }
  }, [roster, selectedGroup])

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

  const rosterReadError = roster.kind === 'failed'
    ? roster.error.message
    : roster.kind === 'absent' || roster.kind === 'unreported'
      ? roster.reason ?? 'Keeper 목록을 조회할 수 없습니다.'
      : roster.kind === 'value' ? roster.refreshError?.message : undefined

  const retryDetailRoster = (event: MouseEvent) => {
    const button = event.currentTarget
    if (button instanceof HTMLElement && document.activeElement === button) {
      button.closest<HTMLElement>('.kp-stage')?.focus({ preventScroll: true })
    }
    void refreshRoster('manual')
  }

  const handleSelectKeeper = useCallback(
    (name: string) => {
      setLocalSelectedName(name)
      props.onNavigate(`/keepers/${encodeURIComponent(name)}/${activeTab}`)
    },
    [props, activeTab],
  )

  const handleSelectTab = useCallback(
    (tab: KeeperEntityTab) => {
      if (!activeKeeper) return
      props.onNavigate(`/keepers/${encodeURIComponent(activeKeeper.name)}/${tab}`)
    },
    [props, activeKeeper],
  )

  const refreshGroupMembership = useCallback(() => {
    setGroupsRevision((revision) => revision + 1)
    void refreshRoster('manual')
  }, [refreshRoster])

  const handleCreatedKeeper = useCallback(
    (name: string) => {
      setLocalSelectedName(name)
      refreshGroupMembership()
      props.onNavigate(`/keepers/${encodeURIComponent(name)}/chat`)
    },
    [props, refreshGroupMembership],
  )

  const handleDeletedKeeper = useCallback(() => {
    setLocalSelectedName(null)
    refreshGroupMembership()
    props.onNavigate('/keepers')
  }, [props, refreshGroupMembership])

  if (session.kind === 'multi_account_signed_in') {
    return html`
      <${PersonalKeepersWorkspace}
        key=${`ma:${epoch}:${session.accountId}`}
        workspaceRef=${workspaceRef}
        session=${session}
        subroute=${props.subroute}
        entityId=${props.entityId}
        entityTab=${props.entityTab}
        onNavigate=${props.onNavigate}
        onInspect=${props.onInspect}
      />
    `
  }

  if (!isSingleUser) {
    return html`
      <div class="kp-root" data-workspace="keepers">
        <section class="kp-stage" aria-label="Keeper 워크스페이스">
          <div class="kp-scroll-pane">
            <div class="kp-card" data-testid="keepers-mode-notice" role="status">
              <h3>Keepers Workspace</h3>
              <p class="kp-roster-sub">
                현재 세션 상태에서는 Keeper 목록을 조회할 수 없습니다. 호스트 운영자 세션 또는 계정 로그인 후 이용하세요.
              </p>
            </div>
          </div>
        </section>
      </div>
    `
  }

  return html`
    <div ref=${workspaceRef} class="kp-workspace-shell" data-workspace="keepers" data-keeper-pane=${props.entityId ? 'detail' : 'list'}>
      <${KeeperGroupBar}
        keepers=${rosterItems}
        groupsRevision=${groupsRevision}
        selectedGroup=${selectedGroup}
        onSelectGroup=${setSelectedGroup}
        activeKeeper=${activeKeeper}
        onSelectKeeper=${handleSelectKeeper}
        onGroupAssigned=${refreshGroupMembership}
      />
      <div
        ref=${kpRootRef}
        class="kp-root"
        data-resizable="true"
        style=${{ '--kp-roster-w': `${rosterWidth}px` } as Record<string, string>}
      >
        <${ObservedKeeperRoster}
          turnPreviews=${fleetTurnPreviews}
          roster=${filteredRoster}
          turnsObservation=${turnsObservation}
          selectedKeeper=${activeKeeper?.name ?? null}
          onSelectKeeper=${handleSelectKeeper}
          onCreatedKeeper=${handleCreatedKeeper}
        />

        <${SplitHandle}
          id="keepers-roster"
          orientation="vertical"
          value=${rosterWidth}
          defaultSize=${260}
          min=${200}
          max=${440}
          cssVar="--kp-roster-w"
          targetRef=${kpRootRef}
          onChange=${setRosterWidth}
          label="Keeper 로스터 너비 조절"
        />

        <section class="kp-stage" aria-label="Keeper 워크스페이스" tabIndex="-1">
        ${!activeKeeper
          ? html`
              <div class="kp-scroll-pane">
                ${rosterReadError !== undefined
                  ? html`
                      <div class="ap-error" role="alert">
                        ${rosterReadError}
                      </div>
                      <button type="button" class="btn-ghost" onClick=${retryDetailRoster}>목록 다시 불러오기</button>
                    `
                  : html`
                      <div class="kp-empty" role="status">
                        ${roster.kind === 'loading'
                          ? 'Keeper 목록 불러오는 중…'
                          : props.entityId
                            ? `Keeper 목록에서 ${props.entityId}를 찾을 수 없습니다.`
                            : '표시할 Keeper를 선택하거나 "+ Create Keeper"로 새로 만드세요.'}
                      </div>
                    `}
                ${props.entityId && html`<a class="btn-ghost" href="#/keepers">목록으로 돌아가기</a>`}
              </div>
            `
          : html`
              <${ObservedKeeperHeader}
                key=${`hdr:${epoch}:${activeKeeper.name}`}
                turnPreviews=${fleetTurnPreviews}
                keeper=${activeKeeper}
                turnStatus=${turns.kind}
                activeTab=${activeTab}
                onSelectTab=${handleSelectTab}
                onLifecycleMutated=${() => void refreshRoster('manual')}
                onDeleted=${handleDeletedKeeper}
              />

              <div class="kp-body">
                ${activeTab === 'chat' && html`
                  <${KeeperChatTab}
                    key=${`chat:${epoch}:${activeKeeper.name}`}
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
                        keeperName=${activeKeeper.name}
                      />
                    `}
                    ${activeTab === 'portrait-candle' && html`
                      <${keeperPortraitCandleTab.Component}
                        key=${`pc:${epoch}:${activeKeeper.name}`}
                        keeper=${activeKeeper}
                        onMutated=${() => void refreshRoster('manual')}
                      />
                    `}
                    ${activeTab === 'work-sandbox' && html`
                      <${keeperWorkSandboxTab.Component}
                        key=${`ws:${epoch}:${activeKeeper.name}`}
                        keeperName=${activeKeeper.name}
                        onNavigate=${props.onNavigate}
                        onInspect=${props.onInspect}
                      />
                    `}
                    ${activeTab === 'config' && html`
                      <${keeperConfigTab.Component}
                        key=${`cfg:${epoch}:${activeKeeper.name}`}
                        keeperName=${activeKeeper.name}
                        onMutated=${() => void refreshRoster('manual')}
                      />
                    `}
                    ${activeTab === 'prompt' && html`
                      <${keeperPromptTab.Component}
                        key=${`prompt:${epoch}:${activeKeeper.name}`}
                        keeperName=${activeKeeper.name}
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
