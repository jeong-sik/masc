/**
 * The list of Keepers: search, the order of the list, and the way to a new Keeper above one line for each Keeper.
 * By group, every group has a heading, and a Keeper changes its group by being dragged there or through its menu.
 */

import {
  Fragment,
  type DragEvent as ReactDragEvent,
  type FocusEvent as ReactFocusEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { Columns2, PanelLeftClose, Pin, PinOff, Settings, X } from 'lucide-react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { kSlot } from '../../components/keeper-badge'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { useToggleToolbar } from '../../components/primitives/use-manual-tabs'
import { VirtualList, type VirtualListHandle } from '../../components/primitives/virtual-list'
import { authSession, canAccessAdmin } from '../../core/auth'
import { NO_MODEL_SETTINGS } from '../../api/keeper-diagnostics'
import { useLateRead } from '../../core/late-read'
import { RETAINED_VALUE_NOTE, type Observed } from '../../core/resource-cache'
import { formatTimeHmMs } from '../../lib/format-time'
import { html } from '../../lib/html'
import { compareKeeperGroupNames, type KeeperGroupName } from '../../lib/keeper-group'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { listNavDelta } from '../../lib/list-keyboard-shortcuts'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { ROUTE } from '../../routes/paths'
import { ShellIcon } from '../../shell/icons'
import { ShellPart } from '../../shell/shell-part'
import { isMobileViewport } from '../../shell/shell-state'
import { dragged, dragProps, letGo } from '../models/dragging'
import { SettingsLink } from '../settings/settings-link'
import { withObservedTurn, type FleetTurnPreviews } from './fleet-turn-previews'
import { canAdminOperatorKeeper } from './keeper-access'
import {
  addonMarksOf,
  addonSubscriptionsFailure,
  loadKeeperAddonSubscriptions,
  readKeeperAddonSubscriptions,
  readLaneAddonDeclarations,
} from './keeper-addon-subscriptions'
import {
  channelBindingsFailure,
  channelsOf,
  loadKeeperChannelBindings,
  readKeeperChannelBindings,
} from './keeper-channel-bindings'
import { GroupDropPlaces, KeeperGroupMenu, NEW_GROUP_KEY, NewGroupForm } from './keeper-group-menu'
import { useGroupMoves, type GroupDestination, type GroupMoveTransport, type KeeperGroupChange } from './keeper-group-moves'
import {
  identityConnectionsFailure,
  identityConnectionsOf,
  loadKeeperIdentityConnections,
  readKeeperIdentityConnections,
} from './keeper-identity-connections'
import { closedRosterGroups, groupedLines, keeperLine, rosterGroupKey, type RosterLine } from './keeper-roster-groups'
import { KeeperGroupHeading } from './keeper-roster-heading'
import { KeeperRosterRow } from './keeper-roster-row'
import { filterAndSortRoster } from './keeper-roster-view'
import { SPLIT_WALL_MAX_PINS, SPLIT_WALL_MIN_PINS } from './keeper-split-wall-state'
import type { KeeperTurnsObservation } from './turn-elapsed'
import type { KeeperRosterItem, RosterMode } from './types'

const createKeeperModal = createPreloadableLazy(async () => (await import('./create-keeper-modal')).CreateKeeperModal)
const keeperGroupSettings = createPreloadableLazy(async () => (await import('./keeper-group-settings')).KeeperGroupSettings)

export interface KeeperRosterProps {
  readonly scopeSlot?: ReactNode
  readonly readNotice?: ReactNode
  /** Drawn under the list, inside the roster. */
  readonly footerSlot?: ReactNode
  readonly roster: Observed<readonly KeeperRosterItem[]>
  readonly turnsObservation: KeeperTurnsObservation | null
  /** What each Keeper's turn has sent since the turns snapshot. A row lays it
   *  over its own Keeper when it is drawn, so a preview redraws the rows on
   *  screen and leaves the order of the list alone. */
  readonly turnPreviews?: FleetTurnPreviews
  readonly selectedKeeper: string | null
  readonly onSelectKeeper: (name: string) => void
  readonly onCreatedKeeper: (name: string) => void
  /** Reads the list after an acknowledged assignment or group creation. */
  readonly onGroupsChanged: (change: KeeperGroupChange) => Promise<unknown>
  /** Test seam. A move goes through the Patchbay's transport by default. */
  readonly moveTransport?: GroupMoveTransport
  readonly collapsed?: boolean
  readonly onCollapseRoster?: () => void
  readonly pinnedKeepers?: readonly string[]
  readonly splitWallActive?: boolean
  readonly onTogglePinKeeper?: (name: string) => void
  readonly onToggleSplitWall?: () => void
  readonly onClearPinnedKeepers?: () => void
  readonly onPreloadSplitWall?: () => void
}

const ROSTER_MODES: readonly { readonly mode: RosterMode; readonly label: string }[] = [
  { mode: 'companies', label: '그룹' },
  { mode: 'attention', label: '주의' },
  { mode: 'wall24h', label: '24시간' },
]

const NO_KEEPERS: readonly KeeperRosterItem[] = []
const NONE_CLOSED: readonly string[] = []

/** How tall a line is before it is measured. */
const HEADING_HEIGHT = 30
const ROW_HEIGHT = 46

const lineKey = (line: RosterLine) => line.key

export function KeeperRoster(props: KeeperRosterProps) {
  const { turnsObservation, selectedKeeper, onSelectKeeper, collapsed } = props
  const session = authSession.value
  const adminLocked = !canAccessAdmin(session)
  const mobile = isMobileViewport.value
  const [mode, setMode] = useState<RosterMode>('companies')
  const modeBar = useToggleToolbar(mode)
  const [query, setQuery] = useState('')
  const [createOpen, setCreateOpen] = useState(false)
  const [settingsOf, setSettingsOf] = useState<string | null>(null)
  /** The Keeper a new group is being named for. */
  const [naming, setNaming] = useState<string | null>(null)
  /** The group under the pointer while a Keeper is dragged. */
  const [over, setOver] = useState<string | null>(null)
  const moves = useGroupMoves(props.onGroupsChanged, props.moveTransport)
  const rosterRef = useRef<HTMLElement>(null)
  const rosterListRef = useRef<VirtualListHandle | null>(null)
  const createButtonRef = useRef<HTMLButtonElement>(null)
  useShortcutSearchTarget(rosterRef)

  const closeCreate = () => {
    setCreateOpen(false)
    const opener = createButtonRef.current
    if (opener?.getClientRects().length === 0) {
      opener.closest('.kp-root')?.querySelector<HTMLElement>('.kp-stage')?.focus({ preventScroll: true })
    }
  }

  useEffect(() => {
    if (adminLocked && createOpen) setCreateOpen(false)
  }, [adminLocked, createOpen])

  const listed = props.roster.kind === 'value' ? props.roster.data : NO_KEEPERS
  const { bound } = moves
  // One on its way to another group stands there already.
  const items = useMemo(
    () => bound.size === 0 ? listed : listed.map((keeper) => bound.has(keeper.name) ? { ...keeper, group: bound.get(keeper.name) } : keeper),
    [listed, bound],
  )
  const groups = useMemo((): readonly KeeperGroupName[] => {
    const named = items.flatMap(({ group }) => group === undefined ? [] : [group])
    return [...new Set<KeeperGroupName>([null, ...named])].sort(compareKeeperGroupNames)
  }, [items])
  const identityConnections = readKeeperIdentityConnections()
  const identityFailure = identityConnectionsFailure(identityConnections)
  const channelBindings = readKeeperChannelBindings()
  const channelFailure = channelBindingsFailure(channelBindings)
  const unreadConnectors = channelBindings.kind === 'value' ? channelBindings.data.unread : []
  // A refresh that failed keeps the last answer, and that answer can name connectors it could not read:
  // both are said, so the failure does not hide which connector's marks were already missing.
  const channelNotices = [
    ...(channelFailure === null
      ? []
      : [`${channelBindings.kind === 'value' ? `묶인 채널 표시 · ${RETAINED_VALUE_NOTE}` : '묶인 채널 표시 읽기 실패'}: ${channelFailure.message}`]),
    ...unreadConnectors.map((connector) => `${connector.displayName} 묶인 채널 읽기 실패: ${connector.reason}`),
  ]
  const addonSubscriptions = readKeeperAddonSubscriptions()
  const addonFailure = addonSubscriptionsFailure(addonSubscriptions)
  const addonDeclarations = readLaneAddonDeclarations()

  const visible = useMemo(
    () => filterAndSortRoster(items, mode, query),
    [items, mode, query],
  )
  const pinnedSet = useMemo(() => new Set(props.pinnedKeepers ?? []), [props.pinnedKeepers])
  const pinnedCount = pinnedSet.size
  const pinLimitReached = pinnedCount >= SPLIT_WALL_MAX_PINS
  const closed = closedRosterGroups.value
  const isSearching = query.trim() !== ''
  const lines = useMemo(() => mode === 'companies' && !mobile
    // A search looks into the closed groups too.
    ? groupedLines(visible, isSearching ? NONE_CLOSED : closed, selectedKeeper)
    : visible.map((keeper) => keeperLine(keeper)), [visible, mode, mobile, isSearching, closed, selectedKeeper])

  useEffect(() => {
    if (typeof window === 'undefined') return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event, {
        arrows: 'outside-vlist', homeEnd: 'always', extraContainerSelector: '[role="toolbar"]',
      })
      if (action === null || action === 'enter') return
      const rows = lines.flatMap((line, at) => line.kind === 'keeper' ? [{ name: line.key, at }] : [])
      if (rows.length === 0) return
      if (collapsed === true) return
      const root = rosterRef.current
      if (!root) return
      if (root.closest('[data-roster-collapsed="true"]') !== null) return
      if (typeof window.getComputedStyle === 'function' && window.getComputedStyle(root).display === 'none') return
      if (isMobileViewport.peek() && root.closest('[data-keeper-pane="detail"]') !== null) return
      event.preventDefault()
      const last = rows.length - 1
      const focusedName = props.splitWallActive && document.activeElement instanceof HTMLElement
        ? document.activeElement.getAttribute('data-keeper')
        : null
      const anchorName = focusedName ?? selectedKeeper
      const here = anchorName ? rows.findIndex(({ name }) => name === anchorName) : -1
      const next = rows[action === 'home' ? 0 : action === 'end' ? last : Math.max(0, Math.min(last, here + action))]
      if (next) {
        if (!props.splitWallActive) onSelectKeeper(next.name)
        rosterListRef.current?.scrollToIndex(next.at)
        rosterListRef.current?.focusIndex(next.at)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [lines, selectedKeeper, onSelectKeeper, collapsed, props.splitWallActive])

  // Keys choose as they go through the list. A pointer chooses with its click, and a line can be dragged without that.
  // While Split Wall is open, keyboard focus traversal (Tab / j / k / arrows) never closes Split Wall;
  // explicit click or Enter on a row still selects and opens that Keeper.
  const isByKey = useRef(false)
  const chooseByKey = ({ target, relatedTarget }: ReactFocusEvent) => {
    if (props.splitWallActive) return
    const name = target instanceof HTMLElement ? target.dataset.keeper : undefined
    if (name === undefined || name === selectedKeeper || !isByKey.current) return
    if (relatedTarget instanceof Element && relatedTarget.closest('.kp-roster-list')) onSelectKeeper(name)
  }

  const heldName = dragged.value?.kind === 'keeper' ? dragged.value.name : null
  const held = heldName === null ? undefined : items.find(({ name }) => name === heldName)
  // The line that was taken can have left the list by the time it is dropped, and then it never hears the end of the
  // drag. No pointer moves while something is dragged, so the next move says that it is over too.
  useEffect(() => {
    if (heldName === null) return
    const ends = ['dragend', 'drop', 'pointermove'] as const
    for (const end of ends) document.addEventListener(end, letGo)
    return () => { for (const end of ends) document.removeEventListener(end, letGo) }
  }, [heldName])

  /** Resolve only the group the row still represents. Unknown keys are never ungrouping requests. */
  const groupUnder = (event: ReactDragEvent) => {
    const at = event.target instanceof Element ? event.target : event.target instanceof Node ? event.target.parentElement : null
    const key = at?.closest('[data-group-key]')?.getAttribute('data-group-key') ?? null
    if (held === undefined || key === null || key === rosterGroupKey(held.group)) return null
    if (key === NEW_GROUP_KEY) return { kind: 'new', key } as const
    const group = groups.find((item) => rosterGroupKey(item) === key)
    return group === undefined ? null : { kind: 'existing', key, group } as const
  }
  const draggedOver = (event: ReactDragEvent) => {
    const target = groupUnder(event)
    setOver(target?.key ?? null)
    if (target === null) return
    event.preventDefault()
    event.dataTransfer.dropEffect = 'move'
  }
  const dropped = (event: ReactDragEvent) => {
    const target = groupUnder(event)
    setOver(null)
    if (target === null || held === undefined) return
    event.preventDefault()
    letGo()
    if (target.kind === 'new') setNaming(held.name)
    else void moves.move(held, target)
  }

  // A line that goes to another place in the list loses the focus its menu had. The line takes it, or the heading of a
  // group that is closed.
  const landing = useRef<string | null>(null)
  const moveFromMenu = (name: string, destination: GroupDestination): string | null => {
    const keeper = items.find((item) => item.name === name)
    if (!keeper) return '목록에서 사라진 Keeper입니다.'
    if (!canAdminOperatorKeeper(keeper.ownership, session)) return '이 Keeper의 그룹을 바꿀 권한이 없습니다.'
    if (bound.has(name)) return '이미 다른 그룹으로 옮기는 중입니다.'
    if (keeper.group === destination.group) return '이미 이 그룹에 속해 있습니다.'
    landing.current = name
    void moves.move(keeper, destination)
    return null
  }
  useLayoutEffect(() => {
    const name = landing.current
    const going = name === null ? undefined : bound.get(name)
    if (name === null || going === undefined) return
    landing.current = null
    const row = lines.findIndex(({ key }) => key === name)
    const at = row >= 0 ? row : lines.findIndex(({ key }) => key === rosterGroupKey(going))
    if (at < 0) return
    rosterListRef.current?.scrollToIndex(at)
    if (document.activeElement === document.body) rosterListRef.current?.focusIndex(at)
  }, [bound, lines])

  // By group the list opens where the Keeper on display stands. The other orders and a search open at their first line,
  // which is what they are asked for, and so does a phone, which has no Keeper on display beside the list.
  const order = isSearching ? 'search' : mode
  const openedFor = useRef<typeof order | null>(null)
  useLayoutEffect(() => {
    if (openedFor.current === order || lines.length === 0) return
    openedFor.current = order
    const shown = order === 'companies' && !mobile ? lines.findIndex(({ key }) => key === selectedKeeper) : -1
    rosterListRef.current?.scrollToIndex(Math.max(0, shown), { align: shown < 0 ? 'start' : 'center' })
  }, [order, lines, selectedKeeper, mobile])

  /** What a line has for the group it stands in. */
  const inGroup = (key: string | null, group: string | null | undefined) => key === null ? {} : {
    className: typeof group === 'string' ? `kp-roster-grouped kb-slot-${kSlot(group)}` : 'kp-roster-grouped',
    'data-group-key': key,
    'data-drop': held !== undefined && over === key ? 'true' : undefined,
  }

  const late = useLateRead(props.roster)
  const lateHint = late && props.roster.kind === 'value' && !props.roster.refreshError
    ? `목록을 다시 읽는 중입니다 · ${formatTimeHmMs(props.roster.updatedAt)} 조회 결과`
    : null
  const count = props.roster.kind === 'value' ? items.length : null
  const lateSpinner = lateHint !== null && html`
    <span className="kp-roster-late" title=${lateHint}>
      <${InlineSpinner} size="sm" tone="muted" ariaLabel=${lateHint} testId="keeper-roster-late" />
    </span>
  `
  // The first Keeper is asked for in words. After that the button is an icon, and its name is its label.
  const isFirst = count === 0 && !mobile
  const createButton = !adminLocked && html`
    <button
      ref=${createButtonRef}
      type="button"
      className=${isFirst ? 'btn-primary' : 'btn-ghost btn-icon'}
      aria-label=${isFirst ? undefined : 'Keeper 만들기'}
      title=${isFirst || mobile ? undefined : 'Keeper 만들기'}
      onClick=${() => setCreateOpen(true)}
    >
      ${isFirst ? '+ Keeper 만들기' : html`<${ShellIcon} name="plus" size=${mobile ? 22 : 18} />`}
    </button>
  `
  const handleSearchKeyDown = (e: ReactKeyboardEvent<HTMLInputElement>) => {
    const first = isSearching && isUnmodifiedKeyDown(e) ? lines.findIndex(({ kind }) => kind === 'keeper') : -1
    const hit = lines[first]
    if (hit !== undefined && e.key === 'Enter') {
      e.preventDefault()
      // What is typed next is for the Keeper that opens, and not for the search.
      e.currentTarget.blur()
      onSelectKeeper(hit.key)
      return
    }
    if (hit !== undefined && e.key === 'ArrowDown') {
      e.preventDefault()
      rosterListRef.current?.focusIndex(first)
      return
    }
    if (!isDismissEscape(e)) return
    if (query !== '') {
      e.preventDefault()
      e.stopPropagation()
      setQuery('')
    } else {
      e.currentTarget.blur()
    }
  }
  const matchCount = query.trim() !== '' && count !== null && html`
    <div className="mono tnum" data-testid="keeper-roster-match-count" aria-live="polite" aria-atomic="true" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
      ${visible.length} / ${count}
    </div>
  `
  return html`
    <${Fragment}>
    <aside
      ref=${rosterRef}
      className="kp-roster"
      aria-label="Keeper 로스터"
      aria-hidden=${collapsed ? 'true' : undefined}
      tabIndex="-1"
      onKeyDownCapture=${() => { isByKey.current = true }}
      onPointerDownCapture=${() => { isByKey.current = false }}
      onFocus=${chooseByKey}
      onDragEnter=${draggedOver}
      onDragOver=${draggedOver}
      onDragLeave=${(event: ReactDragEvent) => {
        // It is also heard on the way from one line to the next, and Safari does not say where to. The pointer does.
        const list = event.currentTarget.getBoundingClientRect()
        const isInside = event.clientX >= list.left && event.clientX < list.right && event.clientY >= list.top && event.clientY < list.bottom
        if (!isInside) setOver(null)
      }}
      onDrop=${dropped}
    >
      <div className="kp-roster-head">
        ${props.scopeSlot}
        <h2 className="sr-only">Keepers${count !== null && ` (${count})`}</h2>
        <div className="kp-roster-find">
          <input
            type="search"
            className="kp-input"
            data-shortcut-search="true"
            placeholder=${count !== null ? `Keeper ${count}개 검색` : 'Keeper 검색'}
            aria-label="Keeper 검색"
            title=${mobile ? undefined : '이름, 그룹, 모델 순서로 찾습니다'}
            value=${query}
            onInput=${(e: SyntheticEvent) => setQuery((e.currentTarget as HTMLInputElement).value)}
            onKeyDown=${handleSearchKeyDown}
          />
          ${lateSpinner}
          ${mobile && html`
            <select
              className="ap-select kp-roster-sort"
              aria-label="로스터 정렬"
              value=${mode}
              onChange=${(e: SyntheticEvent) => {
                const picked = ROSTER_MODES.find(option => option.mode === (e.currentTarget as HTMLSelectElement).value)
                if (picked) setMode(picked.mode)
              }}
            >
              ${ROSTER_MODES.map(option => html`<option key=${option.mode} value=${option.mode}>${option.label}</option>`)}
            </select>
          `}
          ${createButton}
        </div>
        ${!mobile && html`
          <div className="kp-roster-order">
            <div className="kp-modes" ...${modeBar.list} aria-label="로스터 정렬 모드">
              ${ROSTER_MODES.map(option => html`
                <button
                  key=${option.mode}
                  type="button"
                  className="kp-mode-btn"
                  ...${modeBar.toggle(option.mode)}
                  onClick=${() => setMode(option.mode)}
                >
                  ${option.label}
                </button>
              `)}
            </div>
            <${SettingsLink} page="keepers" className="btn-ghost btn-sm btn-icon" icon=${html`<${Settings} size=${15} aria-hidden="true" />`} />
            ${props.onCollapseRoster && html`
              <button
                type="button"
                className="btn-ghost btn-sm btn-icon"
                data-testid="keeper-roster-collapse-btn"
                aria-expanded=${true}
                aria-label="목록 접기 (Alt+B)"
                title="목록 접기 (Alt+B)"
                onClick=${props.onCollapseRoster}
              >
                <${PanelLeftClose} size=${15} aria-hidden="true" />
              </button>
            `}
          </div>
        `}
        ${props.onToggleSplitWall && pinnedCount > 0 && html`
          <div className="kp-roster-wall-bar" data-testid="keeper-split-wall-bar">
            <button
              type="button"
              className=${props.splitWallActive ? 'btn-primary btn-sm kp-roster-wall-toggle' : 'btn-ghost btn-sm kp-roster-wall-toggle'}
              data-testid="keeper-split-wall-toggle"
              aria-pressed=${Boolean(props.splitWallActive)}
              disabled=${pinnedCount < SPLIT_WALL_MIN_PINS}
              title=${pinnedCount < SPLIT_WALL_MIN_PINS
                ? `Keeper를 ${SPLIT_WALL_MIN_PINS}개 이상 고정하면 분할 월이 열립니다`
                : props.splitWallActive
                  ? '단일 Keeper 화면으로 돌아가기'
                  : '고정한 Keeper를 분할 월로 보기'}
              onPointerEnter=${props.onPreloadSplitWall}
              onPointerDown=${props.onPreloadSplitWall}
              onFocus=${props.onPreloadSplitWall}
              onClick=${props.onToggleSplitWall}
            >
              <${Columns2} size=${14} aria-hidden="true" />
              <span>
                ${props.splitWallActive
                  ? `분할 월 종료 (${pinnedCount})`
                  : pinnedCount >= SPLIT_WALL_MIN_PINS
                    ? `분할 월 열기 (${pinnedCount})`
                    : `분할 고정 ${pinnedCount}/${SPLIT_WALL_MAX_PINS} · 1개 더 고정`}
              </span>
            </button>
            ${props.onClearPinnedKeepers && html`
              <button
                type="button"
                className="btn-ghost btn-sm btn-icon kp-roster-wall-clear"
                data-testid="keeper-split-wall-clear"
                aria-label="분할 고정 모두 해제"
                title="분할 고정 모두 해제"
                onClick=${props.onClearPinnedKeepers}
              >
                <${X} size=${13} aria-hidden="true" />
              </button>
            `}
          </div>
        `}
        ${matchCount}
        ${held !== undefined && html`<${GroupDropPlaces} over=${over} takesNone=${held.group !== null} />`}
        ${naming !== null && html`
          <${NewGroupForm}
            key=${naming}
            keeper=${naming}
            onCreate=${(group: string) => {
              const refusal = moveFromMenu(naming, { kind: 'findOrCreate', group })
              if (refusal === null) setNaming(null)
              return refusal
            }}
            onClose=${() => {
              setNaming(null)
              rosterListRef.current?.focusIndex(lines.findIndex(({ key }) => key === naming))
            }}
          />
        `}
      </div>

      ${props.readNotice}
      ${items.some((k) => k.runtime_path_rest?.status === 'not_loaded') && html`
        <div className="kp-notice" data-tone="bad" role="status" data-testid="keeper-runtime-not-loaded">
          ${NO_MODEL_SETTINGS}${!adminLocked && html` <a className="kp-models-link" href=${`#${ROUTE.models}`}>모델 화면에서 고치기</a>`}
        </div>
      `}
      ${identityFailure !== null && html`
        <div className="kp-notice kp-identity-unread" role="status" data-testid="keeper-identity-unread">
          <span>
            ${identityConnections.kind === 'value'
              ? `연결된 서비스 표시 · ${RETAINED_VALUE_NOTE}`
              : '연결된 서비스 표시 읽기 실패'}: ${identityFailure.message}
          </span>
          <${RefreshButton} targetLabel="연결된 서비스" label="다시 불러오기" onRefresh=${() => loadKeeperIdentityConnections('manual')} />
        </div>
      `}
      ${channelNotices.length > 0 && html`
        <div className="kp-notice kp-identity-unread" role="status" data-testid="keeper-channels-unread">
          <span>${channelNotices.join(' · ')}</span>
          <${RefreshButton} targetLabel="채널" label="다시 불러오기" onRefresh=${() => loadKeeperChannelBindings('manual')} />
        </div>
      `}
      ${addonFailure !== null && html`
        <div className="kp-notice kp-identity-unread" role="status" data-testid="keeper-addons-unread">
          <span>
            ${addonSubscriptions.kind === 'value'
              ? `저장된 Add-on 구독 표시 · ${RETAINED_VALUE_NOTE}`
              : '저장된 Add-on 구독 표시 읽기 실패'}: ${addonFailure.message}
          </span>
          <${RefreshButton} targetLabel="Add-on 구독" label="다시 불러오기" onRefresh=${() => loadKeeperAddonSubscriptions('manual')} />
        </div>
      `}
      ${props.roster.kind === 'value' && html`
        <${VirtualList}
          navRef=${rosterListRef}
          selectedKey=${selectedKeeper}
          className="kp-roster-list"
          items=${lines}
          estimateSize=${(index: number) => lines[index]?.kind === 'group' ? HEADING_HEIGHT : ROW_HEIGHT}
          height="100%"
          ariaLabel="Keeper 목록"
          keyboardNavigation=${true}
          getItemKey=${lineKey}
          empty=${html`<div className="kp-empty">${items.length === 0 ? '아직 Keeper가 없습니다' : '일치하는 Keeper 없음'}</div>`}
          renderItem=${(line: RosterLine) => {
            if (line.kind === 'group') {
              return html`<${KeeperGroupHeading} group=${line.group} onSettings=${setSettingsOf} ...${inGroup(line.key, line.group.group)} />`
            }
            const { keeper } = line
            const isMoving = bound.has(keeper.name)
            const mayMove = mode === 'companies' && !mobile && !isMoving && canAdminOperatorKeeper(keeper.ownership, session)
            const drag = dragProps({ kind: 'keeper', name: keeper.name }, keeper.name, mayMove)
            const isPinned = pinnedSet.has(keeper.name)
            return html`
              <${KeeperRosterRow}
                ...${inGroup(line.groupKey, keeper.group)}
                ...${drag}
                data-held=${heldName === keeper.name ? 'true' : undefined}
                data-moving=${isMoving ? 'true' : undefined}
                keeper=${withObservedTurn(keeper, props.turnPreviews?.get(keeper.name))}
                mode=${mode}
                inlineGroup=${line.groupKey === null}
                selected=${selectedKeeper === keeper.name}
                turnsObservation=${turnsObservation}
                channels=${channelsOf(channelBindings, keeper.name)}
                services=${identityConnectionsOf(identityConnections, keeper.name)}
                addons=${addonMarksOf(addonSubscriptions, keeper.name, addonDeclarations)}
                onSelect=${onSelectKeeper}
              />
              ${mayMove && html`
                <${KeeperGroupMenu}
                  keeper=${keeper}
                  groups=${groups}
                  drag=${drag}
                  onPick=${(group: KeeperGroupName) => moveFromMenu(keeper.name, { kind: 'existing', group })}
                  onNewGroup=${() => setNaming(keeper.name)}
                />
              `}
              ${props.onTogglePinKeeper && html`
                <span
                  className="kp-roster-pin-wrap"
                  data-pinned=${isPinned ? 'true' : 'false'}
                  data-group-key=${line.groupKey ?? undefined}
                >
                  <button
                    type="button"
                    className="kp-roster-pin"
                    data-testid=${`keeper-pin-btn-${keeper.name}`}
                    data-pin-keeper=${keeper.name}
                    aria-pressed=${isPinned}
                    aria-label=${isPinned ? `${keeper.name} 분할 고정 해제` : `${keeper.name} 분할 월에 고정`}
                    title=${isPinned
                      ? '분할 고정 해제'
                      : pinLimitReached
                        ? `최대 ${SPLIT_WALL_MAX_PINS}개까지 고정할 수 있습니다`
                        : '분할 월에 고정 (2~4개)'}
                    disabled=${!isPinned && pinLimitReached}
                    onPointerEnter=${props.onPreloadSplitWall}
                    onPointerDown=${props.onPreloadSplitWall}
                    onFocus=${props.onPreloadSplitWall}
                    onClick=${() => props.onTogglePinKeeper?.(keeper.name)}
                  >
                    <${isPinned ? PinOff : Pin} size=${13} aria-hidden="true" />
                  </button>
                </span>
              `}
            `
          }}
        />
      `}
      ${props.footerSlot}
    </aside>

      ${settingsOf !== null && html`
        <${ShellPart} name="그룹 설정" resetKey=${settingsOf} onFail=${() => setSettingsOf(null)}>
          <${keeperGroupSettings.Component} key=${settingsOf} groupId=${settingsOf} onClose=${() => setSettingsOf(null)} />
        <//>
      `}

      ${!adminLocked && createOpen && html`
        <${ShellPart} name="Keeper 만들기" onFail=${closeCreate}>
          <${createKeeperModal.Component}
            onClose=${closeCreate}
            onCreated=${(name: string) => {
              closeCreate()
              props.onCreatedKeeper(name)
            }}
          />
        <//>
      `}
    <//>
  `
}
