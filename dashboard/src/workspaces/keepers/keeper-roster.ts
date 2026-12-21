import { PanelLeftClose } from 'lucide-react'
import { useToggleToolbar } from '../../components/primitives/use-manual-tabs'
import { keeperGroupLabel } from '../../lib/keeper-group'
/**
 * Left 260px Virtualized Keeper Roster + `+ Create Keeper` (`target=keeper_create`) Schema Drawer.
 */

import { html, lazy } from '../../lib/html'
import {
  Fragment,
  type FocusEvent as ReactFocusEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
  Suspense,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { scrollVlistIndexIntoView } from '../../lib/vlist-scroll'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { isWaitingUnavailable, waitingCounts } from './turn-context'
import { KeeperTurnElapsed, type KeeperTurnsObservation } from './turn-elapsed'
import { authSession, canAccessAdmin } from '../../core/auth'
import { ShellIcon } from '../../shell/icons'
import { isMobileViewport } from '../../shell/shell-state'
import { useLateRead } from '../../core/late-read'
import { formatObserved, RETAINED_VALUE_NOTE, type Observed } from '../../core/resource-cache'
import { formatTimeHmMs } from '../../lib/format-time'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { KeeperBadge } from '../../components/keeper-badge'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { VirtualList, type VirtualListHandle } from '../../components/primitives/virtual-list'
import {
  contextPillTone,
  filterAndSortRoster,
  formatContextDetail,
  isKeeperPathResting,
  needsRosterAttention,
  observeRosterContextPct,
} from './keepers-api'
import { KEEPER_RETRYING_LABEL } from '../../api/keeper-diagnostics'
import { withObservedTurn, type FleetTurnPreviews } from './fleet-turn-previews'
import { TURN_RUNNING_PHRASE, turnDoing, turnDoingBrief } from './turn-doing'
import { otherCallsLabel } from './turn-open-work'
import { readSetupInventory, runtimeWithAccount } from '../runtime/setup-inventory-read'
import { KeeperAddonChips } from './keeper-addon-chips'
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
import { KeeperChannelChips } from './keeper-channel-chips'
import { KeeperIdentityChips } from './keeper-identity-chips'
import {
  identityConnectionsFailure,
  identityConnectionsOf,
  loadKeeperIdentityConnections,
  readKeeperIdentityConnections,
} from './keeper-identity-connections'
import { keeperHealthLabel } from './keeper-health'
import { COMMON_COPY } from '../../lib/copy'
import type {
  KeeperDeclaration,
  KeeperPreparationRequirement,
  KeeperRosterItem,
  RosterMode,
} from './types'

const LazyCreateKeeperModal = lazy(async () => ({
  default: (await import('./create-keeper-modal')).CreateKeeperModal,
}))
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
  readonly collapsed?: boolean
  readonly onCollapseRoster?: () => void
}

const WAITING_UNREAD_LABEL = '대기 목록 읽기 실패'
const WAITING_UNREAD_MARKER = '대기 ?'

/**
 * How many marks a row shares between the channels a Keeper is bound through and the services it is
 * attached to. Every channel is drawn, one mark per connector, and the services take what is left, one
 * slot at least. So a row draws one mark more than this only when a Keeper is bound through as many
 * connectors as there are slots and is attached to a service as well.
 */
const ROSTER_MARK_SLOTS = 4

/**
 * How many of the Add-ons a Keeper has saved subscriptions to a row draws, after the channels and the services and
 * beside their slots. The rest are counted; the header has room for more of them.
 */
const ROSTER_ADDON_SLOTS = 1

// A Keeper declared in config that has never started (#55725).
const NOT_STARTED_LABEL = '시작 안 함'
const PREPARATION_WORDS: Readonly<Record<KeeperPreparationRequirement, string>> = {
  declaration_invalid: '선언 수정 필요',
  runtime_check_required: '모델 연결 확인',
  sandbox_check_required: '샌드박스 확인',
}

function preparationWords(declaration: KeeperDeclaration): string {
  return declaration.requirements.map((requirement) => PREPARATION_WORDS[requirement]).join(' · ')
}

function waitingWords(k: KeeperRosterItem): string | null {
  if (isWaitingUnavailable(k.waiting_summary)) return WAITING_UNREAD_LABEL
  const summary = k.waiting_summary
  if (!summary) return null
  return waitingCounts(summary)
}

// A tool name gives way at its front and keeps this many characters of its
// end: of a qualified name such as `mcp__server__tool` the end tells one call
// from another.
const TOOL_NAME_KEPT_TAIL = 12
// The least room a tool name is given before what follows it on the line is
// left out: the kept end and an ellipsis in front of it.
const TOOL_NAME_LEAST_ROOM = `${TOOL_NAME_KEPT_TAIL + 2}ch`

function frontAndKeptEnd(name: string): readonly [front: string, keptEnd: string] {
  const chars = [...name]
  return chars.length > TOOL_NAME_KEPT_TAIL
    ? [chars.slice(0, -TOOL_NAME_KEPT_TAIL).join(''), chars.slice(-TOOL_NAME_KEPT_TAIL).join('')]
    : [name, '']
}

function healthDotTone(k: KeeperRosterItem): 'ok' | 'warn' | 'bad' | 'brass' | 'idle' {
  if (k.declaration) return k.declaration.requirements.includes('declaration_invalid') ? 'bad' : 'idle'
  if (needsRosterAttention(k)) return 'bad'
  if (isKeeperPathResting(k) || k.paused) return 'warn'
  if (k.active_turn) return 'brass'
  if (k.keepalive_running) return 'ok'
  return 'idle'
}

const ROSTER_MODES: readonly { readonly mode: RosterMode; readonly label: string }[] = [
  { mode: 'companies', label: '그룹' },
  { mode: 'attention', label: '주의' },
  { mode: 'wall24h', label: '24시간' },
]

export function KeeperRoster(props: KeeperRosterProps) {
  const turnsObservation = props.turnsObservation
  const adminLocked = !canAccessAdmin(authSession.value)
  const [mode, setMode] = useState<RosterMode>('companies')
  const modeBar = useToggleToolbar(mode)
  const [query, setQuery] = useState('')
  const [createOpen, setCreateOpen] = useState(false)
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

  const items: readonly KeeperRosterItem[] = props.roster.kind === 'value' ? props.roster.data : []
  const setupInventory = readSetupInventory()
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
  const { selectedKeeper, onSelectKeeper, collapsed } = props
  useEffect(() => {
    if (typeof window === 'undefined') return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
      if (isEditableTarget(event.target)) return
      if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"], dialog[open]') !== null) return
      if (visible.length === 0) return
      if (collapsed === true) return
      const root = rosterRef.current
      if (!root) return
      if (root.closest('[data-roster-collapsed="true"]') !== null) return
      if (typeof window.getComputedStyle === 'function' && window.getComputedStyle(root).display === 'none') return
      if (isMobileViewport.peek() && root.closest('[data-keeper-pane="detail"]') !== null) return
      if (event.target instanceof Element && event.target.closest('[role="tablist"], [role="toolbar"], [role="menu"], [role="listbox"], [role="radiogroup"]') !== null) return
      const inVlist = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
      const currentIdx = selectedKeeper ? visible.findIndex((k) => k.name === selectedKeeper) : -1
      const vlist = root.querySelector<HTMLElement>('.vlist')
      if (event.code === 'KeyJ' || event.key === 'j' || (!inVlist && event.key === 'ArrowDown')) {
        event.preventDefault()
        const nextIdx = currentIdx < 0 ? 0 : Math.min(visible.length - 1, currentIdx + 1)
        const next = visible[nextIdx]
        if (next) {
          onSelectKeeper(next.name)
          scrollVlistIndexIntoView(vlist, nextIdx, visible.length, 60, 480)
          rosterListRef.current?.focusIndex(nextIdx)
        }
        return
      }
      if (event.code === 'KeyK' || event.key === 'k' || (!inVlist && event.key === 'ArrowUp')) {
        event.preventDefault()
        const nextIdx = currentIdx <= 0 ? 0 : currentIdx - 1
        const next = visible[nextIdx]
        if (next) {
          onSelectKeeper(next.name)
          scrollVlistIndexIntoView(vlist, nextIdx, visible.length, 60, 480)
          rosterListRef.current?.focusIndex(nextIdx)
        }
        return
      }
      if (event.key === 'Home') {
        event.preventDefault()
        const first = visible[0]
        if (first) {
          onSelectKeeper(first.name)
          scrollVlistIndexIntoView(vlist, 0, visible.length, 60, 480)
          rosterListRef.current?.focusIndex(0)
        }
        return
      }
      if (event.key === 'End') {
        event.preventDefault()
        const lastIdx = visible.length - 1
        const last = visible[lastIdx]
        if (last) {
          onSelectKeeper(last.name)
          scrollVlistIndexIntoView(vlist, lastIdx, visible.length, 60, 480)
          rosterListRef.current?.focusIndex(lastIdx)
        }
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [visible, selectedKeeper, onSelectKeeper, collapsed])
  const getRosterKey = useCallback((k: KeeperRosterItem) => k.name, [])

  const mobile = isMobileViewport.value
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
  const createButton = !adminLocked && html`
    <button
      ref=${createButtonRef}
      type="button"
      className=${mobile ? 'btn-ghost btn-icon' : 'btn-primary'}
      aria-label=${mobile ? 'Keeper 만들기' : undefined}
      onClick=${() => setCreateOpen(true)}
    >
      ${mobile ? html`<${ShellIcon} name="plus" size=${22} />` : '+ Keeper 만들기'}
    </button>
  `
  const handleSearchKeyDown = (e: ReactKeyboardEvent<HTMLInputElement>) => {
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
    <div className="mono tnum" data-testid="keeper-roster-match-count" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
      ${visible.length} / ${count}
    </div>
  `
  // A phone keeps the title for screen readers and puts search, sort and create in one row.
  const search = (placeholder: string) => html`
    <input
      type="search"
      className="kp-input"
      data-shortcut-search="true"
      placeholder=${placeholder}
      aria-label="Keeper 검색"
      value=${query}
      onInput=${(e: SyntheticEvent) => setQuery((e.currentTarget as HTMLInputElement).value)}
      onKeyDown=${handleSearchKeyDown}
    />
  `

  return html`
    <${Fragment}>
    <aside ref=${rosterRef} className="kp-roster" aria-label="Keeper 로스터" aria-hidden=${props.collapsed ? 'true' : undefined} tabIndex="-1">
      <div className="kp-roster-head">
        ${props.scopeSlot}
        ${mobile ? html`
          <h2 className="sr-only">Keepers${count !== null && ` (${count})`}</h2>
          <div className="kp-roster-find">
            ${search(count !== null ? `Keeper ${count}개 검색` : 'Keeper 검색')}
            ${lateSpinner}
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
            ${createButton}
          </div>
          ${matchCount}
        ` : html`
          <div className="kp-roster-top">
            <h2 className="kp-roster-title">
              <span className="kp-roster-title-text" title=${count !== null ? `Keepers (${count})` : undefined}>
                Keepers${count !== null && html` <span className="tnum">(${count})</span>`}
              </span>
              ${lateSpinner}
            </h2>
            <div className="kp-roster-title-actions">
              ${props.onCollapseRoster && html`
                <button
                  type="button"
                  className="btn-ghost btn-sm kp-roster-collapse-btn"
                  data-testid="keeper-roster-collapse-btn"
                  aria-label="목록 접기 (Alt+B)"
                  title="목록 접기 (Alt+B)"
                  onClick=${props.onCollapseRoster}
                >
                  <${PanelLeftClose} size=${15} aria-hidden="true" />
                </button>
              `}
              ${createButton}
            </div>
          </div>

          ${search('Keeper, 그룹, 런타임 검색…')}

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
          ${matchCount}
        `}
      </div>

      ${props.readNotice}
      ${identityFailure !== null && html`
        <div className="kp-notice kp-identity-unread" role="status" data-testid="keeper-identity-unread">
          <span>
            ${identityConnections.kind === 'value'
              ? `연결된 서비스 표시 · ${RETAINED_VALUE_NOTE}`
              : '연결된 서비스 표시 읽기 실패'}: ${identityFailure.message}
          </span>
          <${RefreshButton} targetLabel="연결된 서비스" label="다시 읽기" onRefresh=${() => loadKeeperIdentityConnections('manual')} />
        </div>
      `}
      ${channelNotices.length > 0 && html`
        <div className="kp-notice kp-identity-unread" role="status" data-testid="keeper-channels-unread">
          <span>${channelNotices.join(' · ')}</span>
          <${RefreshButton} targetLabel="채널" label="다시 읽기" onRefresh=${() => loadKeeperChannelBindings('manual')} />
        </div>
      `}
      ${addonFailure !== null && html`
        <div className="kp-notice kp-identity-unread" role="status" data-testid="keeper-addons-unread">
          <span>
            ${addonSubscriptions.kind === 'value'
              ? `저장된 Add-on 구독 표시 · ${RETAINED_VALUE_NOTE}`
              : '저장된 Add-on 구독 표시 읽기 실패'}: ${addonFailure.message}
          </span>
          <${RefreshButton} targetLabel="Add-on 구독" label="다시 읽기" onRefresh=${() => loadKeeperAddonSubscriptions('manual')} />
        </div>
      `}
      ${props.roster.kind === 'value' && html`
              <${VirtualList}
                navRef=${rosterListRef}
                selectedKey=${props.selectedKeeper}
                className="kp-roster-list"
                items=${visible}
                estimateSize=${60}
                height="100%"
                ariaLabel="Keeper 목록"
                keyboardNavigation=${true}
                getItemKey=${getRosterKey}
                empty=${html`<div className="kp-empty">일치하는 Keeper 없음</div>`}
                renderItem=${(listed: KeeperRosterItem) => {
                  const k = withObservedTurn(listed, props.turnPreviews?.get(listed.name))
                  const declaration = k.declaration ?? null
                  const ctxObs = observeRosterContextPct(k)
                  const ctxDetail = formatContextDetail(k)
                  const ctxLabel = ctxObs.kind === 'value' ? ctxDetail.label : formatObserved(ctxObs, (v) => `${v}%`)
                  const resting = isKeeperPathResting(k)
                  const failing = needsRosterAttention(k)
                  const selected = props.selectedKeeper === k.name
                  const waitingUnread = isWaitingUnavailable(k.waiting_summary)
                  const waitingUnreadTitle = waitingUnread && k.waiting_summary.reason
                    ? `${WAITING_UNREAD_LABEL}: ${k.waiting_summary.reason}`
                    : WAITING_UNREAD_LABEL
                  const waiting = waitingWords(k)
                  const waitingCount = waitingUnread ? null : waiting
                  const inactive = k.paused ? COMMON_COPY.paused.ko : !k.keepalive_running ? '자동 실행 꺼짐' : null
                  // A warning or a rest is said before a turn. A row in a turn says
                  // what the turn is doing, how much waits, and the runtime its
                  // attempt calls now rather than the lane it was given.
                  const turn = !failing && !resting ? k.active_turn : null
                  const turnPreview = turn?.preview ?? null
                  const doing = turn ? turnDoingBrief(turnPreview) : null
                  const runtime = runtimeWithAccount(setupInventory, turnPreview?.runtime_id ?? k.runtime_id)
                  const settled = waiting === null ? runtime : `${waiting} · ${runtime}`
                  // A fault the next attempt clears is one word here; its cause is
                  // the provider's, shown with the provider.
                  const blockedSummary = k.attention.state === 'blocked' ? k.attention.summary : null
                  const retrying = k.attention.state === 'retrying'
                  // A Keeper that has never started says what it still needs.
                  const subLine = declaration
                    ? preparationWords(declaration)
                    : blockedSummary !== null
                      ? `⚠ ${blockedSummary}`
                      : resting
                        ? `⏸ 휴식 · ${runtimeWithAccount(setupInventory, k.runtime_path_rest?.runtime_id ?? k.runtime_id)}`
                        : turn
                          ? `${turnPreview ? turnDoing(turnPreview).phrase : TURN_RUNNING_PHRASE} · ${settled}`
                          : [inactive, retrying ? KEEPER_RETRYING_LABEL : null, settled].filter((part) => part !== null).join(' · ')
                  // How long the turn has run comes first on the state line (#55073).
                  // It stands before the state, kept whole, and the state is laid
                  // out in the room that is left: inside the turn's line it would be
                  // a part that pushes words that do not fit beside it off the line.
                  const elapsed = turnsObservation && k.active_turn && k.active_turn.started_at_unix > 0
                    ? html`<span className="kp-roster-sub kp-roster-elapsed" data-roster-elapsed><${KeeperTurnElapsed}
                        startedAt=${k.active_turn.started_at_unix * 1000}
                        observedAt=${turnsObservation.observedAt}
                        live=${!turnsObservation.stale}
                      />${' · '}</span>`
                    : null
                  const actionableDisposition =
                    k.operator_disposition && k.operator_disposition !== 'pass'
                      ? k.operator_disposition
                      : null
                  const channels = channelsOf(channelBindings, k.name)
                  const services = identityConnectionsOf(identityConnections, k.name)
                  const addons = addonMarksOf(addonSubscriptions, k.name, addonDeclarations)
                  const rightSub = declaration
                    ? NOT_STARTED_LABEL
                    : mode === 'wall24h'
                      ? (k.turns_24h_breakdown && k.turns_24h_breakdown.failed > 0
                          ? `성공 ${k.turns_24h_breakdown.ok} · 실패 ${k.turns_24h_breakdown.failed}`
                          : k.turns_24h !== null
                            ? `${k.turns_24h}턴`
                            : '없음')
                      : mode === 'attention' && failing
                        ? `⚠ ${actionableDisposition ?? keeperHealthLabel(k.health)}`
                        : mode === 'attention' && resting
                          ? '⏸ 휴식'
                          : k.group === null
                            ? null
                            : keeperGroupLabel(k.group)
                  return html`
                    <button
                      type="button"
                      className="kp-roster-row"
                      data-keeper=${k.name}
                      data-selected=${selected ? 'true' : 'false'}
                      aria-current=${selected ? 'true' : undefined}
                      onClick=${() => props.onSelectKeeper(k.name)}
                      onFocus=${(e: ReactFocusEvent<HTMLButtonElement>) => {
                        if (!selected && e.relatedTarget instanceof HTMLElement && e.currentTarget.closest('.vlist')?.contains(e.relatedTarget)) {
                          props.onSelectKeeper(k.name)
                        }
                      }}
                    >
                      <span className="kp-roster-avatar">
                        <${KeeperBadge}
                          id=${k.name}
                          size="md"
                          variant="sigil"
                          portrait=${true}
                          beat=${k.active_turn !== null}
                        />
                        <span className="kp-status-dot" data-tone=${healthDotTone(k)} />
                      </span>
                      <span className="kp-roster-text">
                        <span className="kp-roster-line">
                          <span className="kp-roster-name" title=${k.name}>${k.name}</span>
                          ${(channels.length > 0 || services.length > 0 || addons.length > 0) && html`
                            <span className="kp-roster-marks">
                              <${KeeperChannelChips} channels=${channels} />
                              <${KeeperIdentityChips}
                                connections=${services}
                                slots=${Math.max(1, ROSTER_MARK_SLOTS - channels.length)}
                              />
                              <${KeeperAddonChips} addons=${addons} slots=${ROSTER_ADDON_SLOTS} />
                            </span>
                          `}
                          ${declaration === null && html`
                            <span className="kp-pill" data-ctx="true" data-tone=${contextPillTone(ctxObs)} title=${ctxDetail.tooltip}>
                              Ctx ${ctxLabel}
                            </span>
                          `}
                        </span>
                        <span className="kp-roster-line">
                          <span className="kp-roster-state" data-in-turn=${doing !== null ? 'true' : undefined}>
                            ${elapsed}
                            ${doing === null
                              ? html`<span className="kp-roster-sub" data-roster-state title=${subLine}>${subLine}</span>`
                              : html`
                                  <span
                                    className="kp-roster-sub kp-roster-turn"
                                    data-roster-state
                                    data-waiting-unread=${waitingUnread ? 'true' : undefined}
                                    title=${subLine}
                                  >
                                    ${waitingUnread && html`<span className="kp-roster-waiting-unread" title=${waitingUnreadTitle}>${`${WAITING_UNREAD_MARKER} · `}</span>`}
                                    ${doing.kind === 'words'
                                      ? html`<span className="kp-roster-words">${doing.words}</span>`
                                      : (([front, keptEnd]) => html`
                                          <span
                                            className="kp-roster-tool"
                                            style=${{ flexBasis: waitingUnread ? (doing.otherCalls > 0 ? '6ch' : '0') : TOOL_NAME_LEAST_ROOM }}
                                          >
                                            <span className="kp-roster-tool-front">${front}</span>
                                            ${keptEnd !== '' && html`<span>${keptEnd}</span>`}
                                          </span>
                                          ${doing.otherCalls > 0 && html`<span>${` ${otherCallsLabel(doing.otherCalls)}`}</span>`}
                                        `)(frontAndKeptEnd(doing.name))}
                                    ${waitingCount !== null && html`<span className="kp-roster-waiting">${` · ${waitingCount}`}</span>`}
                                  </span>
                                `}
                          </span>
                          ${rightSub !== null && html`<span className="kp-roster-sub kp-roster-side" title=${rightSub}>${rightSub}</span>`}
                        </span>
                      </span>
                    </button>
                  `
                }}
              />
            `}
      ${props.footerSlot}
    </aside>

      ${!adminLocked && createOpen && html`
        <${Suspense} fallback=${null}>
          <${LazyCreateKeeperModal}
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
