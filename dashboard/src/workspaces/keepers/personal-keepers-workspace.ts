/**
 * Personal Keepers Workspace (`Manage_own_keeper`, Admin & Worker).
 *
 * Connects strictly to the owner-scoped Personal Keeper routes:
 * - `GET /api/v1/auth/keepers`
 * - `POST /api/v1/auth/keepers`
 * - `POST /api/v1/auth/keepers/assign`
 * - `POST /api/v1/auth/keepers/readers`
 * - GraphQL `providerAccounts`, read again when the observer names the list
 * - `GET/POST/DELETE /api/v1/auth/keepers/conversation*`
 * - `POST /api/v1/auth/keepers/turn`
 * - Shared Observer SSE (`GET /api/v1/auth/events`) via `core/observer`
 */

import { KeeperDetailTabs } from './keeper-detail-tabs'
import { useKeeperCreateFocus } from './use-keeper-create-focus'
import { useBackdropPress } from '../../lib/backdrop-press'
import { NAV_ACCESS_COPY, currentUiLang, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { focusNavigationControl, isDismissEscape } from '../../lib/keyboard'
import { listNavDelta } from '../../lib/list-keyboard-shortcuts'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import {
  type ReactNode,
  type KeyboardEvent as ReactKeyboardEvent,
  type RefObject,
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type SyntheticEvent,
} from 'react'
import { useFocusScope } from '../../lib/use-focus-scope'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { kSigil } from '../../components/keeper-badge'
import {
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
} from '../../core/auth'
import {
  markViewSynced,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { accessLost } from '../../core/transport'
import {
  KEEPER_TIMELINE, keeperScreenCopy,
  parseKeeperEntityTab,
  type KeeperEntityTab,
} from '../../routes/router'
import { ShellIcon } from '../../shell/icons'
import { isMobileViewport, pushShellToast } from '../../shell/shell-state'
import type { WorkspaceViewProps } from '../types'
import {
  isSignedInAccountMember,
  type SignedInAccountSession,
} from './keeper-access'
import { PersonalKeeperChatPanel } from './personal-keeper-chat'
import { chatPictureChoice } from './keeper-chat-picture'
import { askedName } from '../provider-credentials/account-facts'
import { INTEGRATIONS_KEY, loadIntegrations } from '../provider-credentials/integrations-read'
import { useFollowedReads } from '../../core/followed-reads'
import { PROVIDER_ACCOUNTS_READS } from '../account/provider-accounts-read'
import type { MultiAccountIntegrationsResponse } from '../runtime/types'
import { heldRuntime, menuChoices, offeredRuntime, runtimeList, type RuntimeMenu } from './personal-runtime-choices'
import { heldWords, menuWords } from './personal-runtime-words'
import {
  assignPersonalKeeperRuntimeApi,
  createPersonalKeeperApi,
  decodePersonalKeeperObserverFrame,
  fetchPersonalKeepersApi,
  fetchPersonalProviderAccountsApi,
  formatPersonalKeeperError,
  type PersonalKeeperActivation,
  PERSONAL_KEEPER_INSTRUCTIONS_MAX_BYTES,
  PERSONAL_KEEPERS_READS,
  setPersonalKeeperReadersApi,
  utf8ByteLength,
  validatePersonalKeeperName,
  type MadePersonalKeeper,
  type PersonalKeeper,
  type PersonalKeeperObserverSignal,
  type PersonalKeeperReaders,
  type PersonalProviderAccountsData,
  type PersonalRuntimeOption,
} from './personal-keepers-wire'
import { ROUTE, keeperPath } from '../../routes/paths'
import { menuPath, openScreenLabel } from '../../routes/screen-name'

/** Where a person keeps their own subscriptions and keys, as the menu says it. */
const MY_ACCOUNTS = menuPath(ROUTE.accountProviders)

const PERSONAL_QUERY = { scope: 'personal' }

export interface PersonalKeepersWorkspaceProps extends WorkspaceViewProps {
  readonly session: SignedInAccountSession
  readonly scopeSlot?: ReactNode
  readonly workspaceRef?: RefObject<HTMLDivElement>
  readonly onSwitchToOperatorFleet?: () => void
}

async function loadProviderNames(): Promise<void> {
  if (!isSignedInAccountMember(authSession.peek())) return
  await loadIntegrations('mount')
}

export function PersonalKeepersWorkspace(props: PersonalKeepersWorkspaceProps) {
  const { session } = props
  const activeTab: KeeperEntityTab = parseKeeperEntityTab(props.entityTab)
  const panelId = useId()

  const [keepers, setKeepers] = useState<readonly PersonalKeeper[]>([])
  const [keepersLoading, setKeepersLoading] = useState(true)
  const [keepersError, setKeepersError] = useState<string | null>(null)

  const [providerData, setProviderData] = useState<PersonalProviderAccountsData | null>(null)
  const [providerError, setProviderError] = useState<string | null>(null)

  const [query, setQuery] = useState('')
  const [localSelectedId, setLocalSelectedId] = useState<string | null>(props.entityId ?? null)
  const [createOpen, setCreateOpen] = useState(false)

  const [selectedRuntimeDraft, setSelectedRuntimeDraft] = useState('')
  const [assignBusy, setAssignBusy] = useState(false)
  const [assignErrorState, setAssignErrorState] = useState<{
    readonly keeperId: string
    readonly message: string
  } | null>(null)

  const [readersBusy, setReadersBusy] = useState(false)
  const [readersErrorState, setReadersErrorState] = useState<{
    readonly keeperId: string
    readonly message: string
  } | null>(null)

  const [observerSignal, setObserverSignal] = useState<PersonalKeeperObserverSignal | null>(null)
  const [conversationRefreshTick, setConversationRefreshTick] = useState(0)

  const mountedRef = useRef(true)
  const rosterRef = useRef<HTMLElement>(null)
  const stageRef = useRef<HTMLElement>(null)
  useShortcutSearchTarget(rosterRef)
  // Read by the observer subscription, which outlives a render.
  const keeperIdOfEngineRef = useRef<ReadonlyMap<string, string>>(new Map())
  const activeKeeperIdRef = useRef<string | null>(null)
  const listAbortRef = useRef<AbortController | null>(null)
  const providerAbortRef = useRef<AbortController | null>(null)
  const assignAbortRef = useRef<AbortController | null>(null)
  const readersAbortRef = useRef<AbortController | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      listAbortRef.current?.abort('unmount')
      providerAbortRef.current?.abort('unmount')
      assignAbortRef.current?.abort('unmount')
      readersAbortRef.current?.abort('unmount')
    }
  }, [])

  useEffect(() => {
    if (props.entityId) {
      setLocalSelectedId(props.entityId)
    }
  }, [props.entityId])

  const loadKeepers = useCallback(async () => {
    if (!isSignedInAccountMember(authSession.peek())) return
    listAbortRef.current?.abort('superseded')
    const ctrl = new AbortController()
    listAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setKeepersLoading(true)
    const res = await fetchPersonalKeepersApi(ctrl.signal)
    if (
      !mountedRef.current
      || !isEpochCurrent(startEpoch)
      || ctrl.signal.aborted
      || !isSignedInAccountMember(authSession.peek())
    ) {
      return
    }
    setKeepersLoading(false)
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      // The last list stays, and with it the open chat and the message typed in it.
      if (accessLost(res.error)) setKeepers([])
      setKeepersError(formatPersonalKeeperError(res.error, 'list'))
      return
    }
    setKeepers(res.value)
    setKeepersError(null)
    markViewSynced()
  }, [])

  const loadProviderAccounts = useCallback(async () => {
    if (!isSignedInAccountMember(authSession.peek())) return
    providerAbortRef.current?.abort('superseded')
    const ctrl = new AbortController()
    providerAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const res = await fetchPersonalProviderAccountsApi(ctrl.signal)
    if (
      !mountedRef.current
      || !isEpochCurrent(startEpoch)
      || ctrl.signal.aborted
      || !isSignedInAccountMember(authSession.peek())
    ) {
      return
    }
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      setProviderData(null)
      setProviderError(formatPersonalKeeperError(res.error, 'list'))
      return
    }
    setProviderData(res.value)
    setProviderError(null)
  }, [])

  const refreshAll = useCallback(async () => {
    await Promise.all([loadKeepers(), loadProviderAccounts(), loadProviderNames()])
  }, [loadKeepers, loadProviderAccounts])

  useEffect(() => {
    void refreshAll()
  }, [refreshAll])
  useFollowedReads(PERSONAL_KEEPERS_READS, () => void loadKeepers())
  // The Runtimes a Keeper can be put on come from this list.
  useFollowedReads(PROVIDER_ACCOUNTS_READS, () => void loadProviderAccounts())

  // Subscribe cleanly to shared `GET /api/v1/auth/events` keeper chat/preview events.
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    let disposed = false

    const flush = () => {
      timer = null
      if (disposed || !isSignedInAccountMember(authSession.peek())) return
      setConversationRefreshTick((n) => n + 1)
    }

    const refreshConversation = () => {
      if (disposed || timer !== null) return
      timer = setTimeout(flush, 450)
    }

    const unsubFrames = subscribeObserverFrames((frame) => {
      if (disposed || !isSignedInAccountMember(authSession.peek())) return
      // An Admin's stream also carries the Keepers they operate: only the
      // person's own Keepers decode, and only the shown one rereads its chat.
      const decoded = decodePersonalKeeperObserverFrame(frame, keeperIdOfEngineRef.current)
      if (!decoded) return
      if (decoded.keeperId !== activeKeeperIdRef.current) return
      setObserverSignal(decoded)
      if (decoded.refreshConversation) refreshConversation()
    })
    const unsubResync = subscribeObserverResync(refreshConversation)
    const unsubReconnect = subscribeObserverReconnect(refreshConversation)

    return () => {
      disposed = true
      unsubFrames()
      unsubResync()
      unsubReconnect()
      if (timer !== null) clearTimeout(timer)
    }
  }, [])

  const runtimes = providerData?.runtimes ?? []
  const integrationsObs = resourceCache.observe<MultiAccountIntegrationsResponse>(INTEGRATIONS_KEY).value
  // The names in the list are in the language of the screen.
  const lang = currentUiLang()
  const runtimeView = useMemo(
    () => runtimeList(providerData, integrationsObs.kind === 'value' ? integrationsObs.data.integrations ?? [] : null),
    [providerData, integrationsObs, lang],
  )
  const runtimeById = useMemo(() => {
    const map = new Map<string, PersonalRuntimeOption>()
    for (const rt of runtimes) map.set(rt.runtime_id, rt)
    return map
  }, [runtimes])

  const filteredKeepers = useMemo(() => {
    const q = query.trim().toLowerCase()
    if (!q) return keepers
    return keepers.filter((k) => {
      const rt = k.runtime_id ? runtimeById.get(k.runtime_id) : null
      return (
        k.keeper_id.toLowerCase().includes(q)
        || (k.runtime_id?.toLowerCase().includes(q) ?? false)
        || (rt ? askedName(rt).toLowerCase().includes(q) : false)
        || (rt?.integration_id?.toLowerCase().includes(q) ?? false)
      )
    })
  }, [keepers, query, runtimeById])

  const activeKeeper = useMemo<PersonalKeeper | null>(() => {
    if (keepers.length === 0) return null
    const wanted = props.entityId ?? localSelectedId
    if (wanted) {
      const exact = keepers.find((k) => k.keeper_id === wanted)
      if (exact) return exact
      // Explicit entityId not owned by this account must never fall back to another keeper.
      if (props.entityId) return null
    }
    return keepers[0] ?? null
  }, [keepers, props.entityId, localSelectedId])

  keeperIdOfEngineRef.current = useMemo(
    () => new Map(keepers.map((k) => [k.engine_name, k.keeper_id])),
    [keepers],
  )
  activeKeeperIdRef.current = activeKeeper?.keeper_id ?? null

  const stageScrollKey = `${activeKeeper?.keeper_id ?? ''}\0${activeTab}`
  const prevStageScrollKeyRef = useRef(stageScrollKey)
  useLayoutEffect(() => {
    if (prevStageScrollKeyRef.current === stageScrollKey) return
    prevStageScrollKeyRef.current = stageScrollKey
    if (stageRef.current) stageRef.current.scrollTop = 0
  }, [stageScrollKey])

  useEffect(() => {
    setSelectedRuntimeDraft(activeKeeper?.runtime_id ?? '')
    setAssignErrorState(null)
  }, [activeKeeper?.keeper_id, activeKeeper?.runtime_id])

  const handleSelectKeeper = useCallback(
    (keeperId: string) => {
      setLocalSelectedId(keeperId)
      props.onNavigate(`${keeperPath(keeperId, activeTab)}?scope=personal`)
    },
    [props, activeTab],
  )

  const entityId = props.entityId
  useEffect(() => {
    if (typeof window === 'undefined') return
    const onKeyDown = (event: KeyboardEvent) => {
      const inRosterList = event.target instanceof Element && Boolean(event.target.closest('.kp-roster-list'))
      const action = listNavDelta(event, {
        arrows: inRosterList ? 'never' : 'always', homeEnd: 'always', extraContainerSelector: '[role="toolbar"]',
      })
      if (action === null || action === 'enter') return
      if (filteredKeepers.length === 0) return
      const root = rosterRef.current
      if (!root) return
      if (typeof window.getComputedStyle === 'function' && window.getComputedStyle(root).display === 'none') return
      if (isMobileViewport.peek() && Boolean(entityId)) return
      const lastIdx = filteredKeepers.length - 1
      const currentIdx = activeKeeper ? filteredKeepers.findIndex((k) => k.keeper_id === activeKeeper.keeper_id) : -1
      const next = filteredKeepers[action === 'home' ? 0
        : action === 'end' ? lastIdx
          : Math.max(0, Math.min(lastIdx, currentIdx + action))]
      if (!next) return
      event.preventDefault()
      handleSelectKeeper(next.keeper_id)
      for (const btn of root.querySelectorAll<HTMLElement>('[data-keeper]')) {
        if (btn.getAttribute('data-keeper') === next.keeper_id) {
          btn.scrollIntoView?.({ block: 'nearest' })
          break
        }
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [filteredKeepers, activeKeeper, entityId, handleSelectKeeper])

  const handleSelectTab = useCallback(
    (tab: KeeperEntityTab) => {
      if (!activeKeeper) return
      props.onNavigate(`${keeperPath(activeKeeper.keeper_id, tab)}?scope=personal`)
    },
    [props, activeKeeper],
  )

  const handleCreatedKeeper = useCallback(
    (keeperId: string) => {
      setCreateOpen(false)
      setLocalSelectedId(keeperId)
      void loadKeepers()
      props.onNavigate(`${keeperPath(keeperId, 'chat')}?scope=personal`)
    },
    [props, loadKeepers],
  )

  const handleAssignRuntime = async (keeperId: string, runtimeId: string | null) => {
    if (assignBusy || !runtimeId || !isSignedInAccountMember(authSession.peek())) return
    assignAbortRef.current?.abort('superseded')
    const ctrl = new AbortController()
    assignAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setAssignBusy(true)
    setAssignErrorState(null)
    const res = await assignPersonalKeeperRuntimeApi(keeperId, runtimeId, 'change', ctrl.signal)
    if (
      !mountedRef.current
      || !isEpochCurrent(startEpoch)
      || ctrl.signal.aborted
      || !isSignedInAccountMember(authSession.peek())
    ) {
      return
    }
    setAssignBusy(false)
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      setAssignErrorState({ keeperId, message: formatPersonalKeeperError(res.error, 'assign') })
      if (res.error.kind === 'server' || res.error.kind === 'network' || res.error.kind === 'decode') {
        void loadKeepers()
      }
      return
    }
    setKeepers((prev) =>
      prev.map((item) =>
        item.keeper_id === res.value.keeper_id
          ? { ...item, runtime_id: res.value.runtime_id }
          : item,
      ),
    )
    setAssignErrorState(null)
    const held = heldRuntime(res.value.runtime_id, runtimeView)
    const name = held.kind === 'offered' ? held.label : res.value.runtime_id
    pushShellToast(
      res.value.record === 'existing'
        ? resolveCopy({ ko: `${res.value.keeper_id}의 모델은 이미 ${name}입니다.`, en: `${res.value.keeper_id} is already on ${name}.` })
        : resolveCopy({ ko: `${res.value.keeper_id}의 모델을 ${name}(으)로 바꿨습니다.`, en: `${res.value.keeper_id} is now on ${name}.` }),
      'success',
    )
  }

  const handleSetReaders = async (keeperId: string, readers: PersonalKeeperReaders) => {
    if (readersBusy || !isSignedInAccountMember(authSession.peek())) return
    readersAbortRef.current?.abort('superseded')
    const ctrl = new AbortController()
    readersAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setReadersBusy(true)
    setReadersErrorState(null)
    const res = await setPersonalKeeperReadersApi(keeperId, readers, ctrl.signal)
    if (
      !mountedRef.current
      || !isEpochCurrent(startEpoch)
      || ctrl.signal.aborted
      || !isSignedInAccountMember(authSession.peek())
    ) {
      return
    }
    setReadersBusy(false)
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
      setReadersErrorState({ keeperId, message: formatPersonalKeeperError(res.error, 'readers') })
      if (res.error.kind === 'server' || res.error.kind === 'network' || res.error.kind === 'decode') {
        void loadKeepers()
      }
      return
    }
    setKeepers((prev) =>
      prev.map((item) =>
        item.keeper_id === res.value.keeper_id ? { ...item, readers: res.value.readers } : item,
      ),
    )
    setReadersErrorState(null)
    const shared = res.value.readers === 'shared_pool'
    pushShellToast(
      res.value.record === 'existing'
        ? `${res.value.keeper_id}: ${shared ? '이미 공유 풀에 있습니다.' : '이미 나만 읽습니다.'}`
        : `${res.value.keeper_id}: ${shared ? '공유 풀에 넣었습니다.' : '공유 풀에서 뺐습니다.'}`,
      'success',
    )
  }

  const readersError =
    readersErrorState !== null && activeKeeper !== null && readersErrorState.keeperId === activeKeeper.keeper_id
      ? readersErrorState.message
      : null

  const assignedRuntime = activeKeeper?.runtime_id
    ? runtimeById.get(activeKeeper.runtime_id) ?? null
    : null
  const activeWords = activeKeeper === null ? null : heldWords(heldRuntime(activeKeeper.runtime_id, runtimeView))
  const assignError =
    assignErrorState !== null && activeKeeper !== null && assignErrorState.keeperId === activeKeeper.keeper_id
      ? assignErrorState.message
      : null

  const retryRoster = (event: ReactMouseEvent) => {
    const button = event.currentTarget
    if (button instanceof HTMLElement && document.activeElement === button) {
      button.closest<HTMLElement>('.kp-stage')?.focus({ preventScroll: true })
    }
    void refreshAll()
  }

  const listFailure = keepersError && html`
    <div className="kp-scroll-pane">
      <div className="ap-error" role="alert" data-testid="ma-keepers-list-error">${keepersError}</div>
      <div className="kp-lifecycle-bar">
        <button type="button" className="btn-ghost" onClick=${retryRoster}>목록 다시 불러오기</button>
        ${props.entityId && html`
          <a
            className="btn-ghost"
            href="#/keepers?scope=personal"
            onClick=${(ev: ReactMouseEvent) => {
              ev.preventDefault()
              props.onNavigate(`${ROUTE.keepers}?scope=personal`)
            }}
          >목록으로 돌아가기</a>
        `}
      </div>
    </div>
  `

  function renderEmptyDetail() {
    if (keepersLoading) return html`<div className="kp-empty" role="status">개인 Keeper 목록 불러오는 중…</div>`
    if (keepersError) return props.entityId ? listFailure : null
    if (!props.entityId) return html`<div className="kp-empty">표시할 개인 Keeper를 선택하거나 새 Keeper를 만드세요.</div>`
    return html`
      <div className="kp-scroll-pane">
        <div className="kp-card" data-testid="ma-keeper-not-found" role="status">
          <h3>개인 Keeper를 찾을 수 없습니다: ${props.entityId}</h3>
          <p className="kp-roster-sub kp-wrap-text">
            현재 계정(<code className="mono">${session.accountId}</code>)이 소유한 개인 Keeper 목록에 해당 Keeper가 없습니다.
          </p>
          <div className="kp-lifecycle-bar">
            <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(`${ROUTE.keepers}?scope=personal`)}>
              목록으로 돌아가기
            </button>
            <button type="button" className="btn-primary" onClick=${() => setCreateOpen(true)}>
              + 새 Keeper 만들기
            </button>
          </div>
        </div>
      </div>
    `
  }

  const renderRuntimeAssignmentSection = (keeper: PersonalKeeper, testIdPrefix: string) => {
    const held = heldWords(heldRuntime(keeper.runtime_id, runtimeView))
    const menu = menuWords(runtimeView.menu)
    const choice = offeredRuntime(runtimeView.menu, selectedRuntimeDraft)
    return html`
    <div className="kp-ma-runtime-bar" data-testid=${`${testIdPrefix}-runtime-bar`}>
      <select
        className="kp-input kp-ma-runtime-select"
        aria-label=${resolveCopy({ ko: '개인 Keeper의 모델', en: 'Model of the personal Keeper' })}
        data-testid=${`${testIdPrefix}-runtime-select`}
        disabled=${assignBusy || runtimeView.menu.kind === 'empty'}
        value=${choice ?? (selectedRuntimeDraft === keeper.runtime_id ? selectedRuntimeDraft : '')}
        onChange=${(e: SyntheticEvent) => {
          setSelectedRuntimeDraft((e.currentTarget as HTMLSelectElement).value)
          if (assignErrorState) setAssignErrorState(null)
        }}
      >
        <option value="">${menu.placeholder}</option>
        ${held.option !== null && html`
          <option value=${held.option.runtimeId} disabled>${held.option.text}</option>
        `}
        ${menuChoices(runtimeView.menu).map((choice) => html`
          <option key=${choice.runtimeId} value=${choice.runtimeId}>${choice.label}</option>
        `)}
      </select>
      <button
        type="button"
        className="btn-primary"
        data-testid=${`${testIdPrefix}-assign-btn`}
        disabled=${assignBusy || choice === null || choice === keeper.runtime_id}
        onClick=${() => void handleAssignRuntime(keeper.keeper_id, choice)}
      >
        ${assignBusy
          ? html`<${InlineSpinner} size="xs" /> 연결 중…`
          : keeper.runtime_id ? resolveCopy({ ko: '모델 바꾸기', en: 'Change model' }) : resolveCopy({ ko: '모델 연결', en: 'Connect model' })}
      </button>
      ${menu.connect && html`
        <button
          type="button"
          className="btn-ghost"
          onClick=${() => props.onNavigate(ROUTE.accountProviders)}
        >
          ${openScreenLabel(ROUTE.accountProviders)}
        </button>
      `}
      ${held.reason !== null && html`
        <p
          className="kp-roster-sub kp-wrap-text"
          style=${{ flexBasis: '100%', margin: 0 }}
          role="note"
          data-testid=${`${testIdPrefix}-runtime-held-reason`}
        >${held.reason}</p>
      `}
    </div>
  `
  }

  const mobile = isMobileViewport.value
  const compactChat = mobile && activeTab === 'chat'
  // The count is unknown until a list was read.
  const count = keepers.length === 0 && (keepersLoading || keepersError) ? null : keepers.length
  // The first Keeper is asked for in words, as in the operator's list.
  const isFirst = count === 0 && !mobile
  const createButton = html`
    <button
      type="button"
      className=${isFirst ? 'btn-primary' : 'btn-ghost btn-icon'}
      aria-label=${isFirst ? undefined : 'Keeper 만들기'}
      title=${isFirst || mobile ? undefined : 'Keeper 만들기'}
      data-testid="ma-create-keeper-btn"
      onClick=${() => setCreateOpen(true)}
    >
      ${isFirst ? '+ Create Keeper' : html`<${ShellIcon} name="plus" size=${mobile ? 22 : 18} />`}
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
    <div className="mono tnum" data-testid="personal-keeper-match-count" aria-live="polite" aria-atomic="true" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
      ${filteredKeepers.length} / ${count}
    </div>
  `
  return html`
    <div
      ref=${props.workspaceRef}
      className="kp-root"
      data-workspace="keepers"
      data-keeper-pane=${props.entityId ? 'detail' : 'list'}
      data-keepers-scope="personal"
      data-testid="ma-personal-keepers-workspace"
    >
      <!-- Left 260px Personal Keeper Roster -->
      <aside ref=${rosterRef} className="kp-roster" aria-label="개인 Keeper 목록" tabIndex="-1">
        <div className="kp-roster-head">
          ${props.scopeSlot}
          <h2 className="sr-only">개인 Keeper${count !== null && ` (${count})`}</h2>
          <div className="kp-roster-find">
            <input
              type="search"
              className="kp-input"
              data-shortcut-search="true"
              placeholder=${count !== null ? `개인 Keeper ${count}개 검색` : '개인 Keeper 검색'}
              aria-label="개인 Keeper 검색"
              value=${query}
              onInput=${(e: SyntheticEvent) => setQuery((e.currentTarget as HTMLInputElement).value)}
              onKeyDown=${handleSearchKeyDown}
            />
            ${!mobile && html`
              <button type="button" className="btn-ghost btn-icon"
                aria-label=${resolveCopy(NAV_ACCESS_COPY.connectorTimeline)}
                title=${resolveCopy(NAV_ACCESS_COPY.connectorTimeline)}
                onClick=${() => props.onNavigate(KEEPER_TIMELINE.personal)}><${ShellIcon} name="timeline" size=${16} /></button>
            `}
            ${createButton}
          </div>
          ${matchCount}
        </div>

        ${keepersError && activeKeeper !== null && html`
          <div className="kp-notice kp-read-notice" data-tone="warn" data-testid="ma-keepers-list-error">
            <span role="status">마지막 목록 · 갱신 실패 · ${keepersError}</span>
            <button type="button" className="btn-ghost" onClick=${retryRoster}>목록 다시 불러오기</button>
          </div>
        `}
        ${keepersLoading && keepers.length === 0
          ? html`<div className="kp-empty" role="status">개인 Keeper 목록 불러오는 중…</div>`
          : keepersError && keepers.length === 0
            ? !props.entityId && listFailure
            : filteredKeepers.length === 0
              ? html`
                  <div className="kp-empty" data-testid="ma-keepers-empty">
                    ${keepers.length === 0
                      ? mobile
                        ? '소유한 개인 Keeper가 없습니다. + 버튼으로 새 Keeper를 만드세요.'
                        : '소유한 개인 Keeper가 없습니다. "+ 새 Keeper 만들기"로 새 Keeper를 만드세요.'
                      : '검색 조건에 일치하는 개인 Keeper가 없습니다.'}
                  </div>
                `
              : html`
                  <div className="kp-roster-list" role="list" aria-label="개인 Keeper 목록"
                    aria-keyshortcuts="ArrowUp ArrowDown Home End"
                    onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, '.kp-roster-row', 'vertical')}>
                    ${filteredKeepers.map((k) => {
                      const selected = activeKeeper?.keeper_id === k.keeper_id
                      const held = heldWords(heldRuntime(k.runtime_id, runtimeView))
                      return html`
                        <div key=${k.keeper_id} role="listitem">
                          <button
                            type="button"
                            className="kp-roster-row"
                            data-keeper=${k.keeper_id}
                            data-selected=${selected ? 'true' : 'false'}
                            aria-current=${selected ? 'true' : undefined}
                            onClick=${() => handleSelectKeeper(k.keeper_id)}
                          >
                            <span className="kp-roster-avatar">
                              <span className="kp-hero-portrait-sigil kp-ma-roster-sigil" aria-hidden="true">
                                ${kSigil(k.keeper_id)}
                              </span>
                              <span
                                className="kp-status-dot"
                                data-tone=${held.tone}
                              />
                            </span>
                            <span className="kp-roster-info">
                              <span className="kp-roster-name" title=${k.keeper_id}>${k.keeper_id}</span>
                              <span className="kp-roster-sub" title=${held.line}>${held.line}</span>
                            </span>
                            <span className="kp-roster-right">
                              <span className="kp-pill" data-tone=${held.tone}>
                                ${held.badge}
                              </span>
                            </span>
                          </button>
                        </div>
                      `
                    })}
                  </div>
                `}
      </aside>

      <!-- Right Stage -->
      <section ref=${stageRef} className="kp-stage" aria-label="개인 Keeper 작업 공간" tabIndex="-1">
        ${!activeKeeper
          ? renderEmptyDetail()
          : html`
              <header className="kp-hero" data-compact=${compactChat} data-testid="ma-keeper-header">
                <div className="kp-hero-top">
                  <div className="kp-hero-id">
                    <div className="kp-hero-portrait-ring">
                      <span className="kp-hero-portrait-sigil" aria-label=${activeKeeper.keeper_id}>
                        ${kSigil(activeKeeper.keeper_id)}
                      </span>
                    </div>

                    <div className="kp-hero-text">
                      <h1 className=${compactChat ? 'kp-hero-name sr-only' : 'kp-hero-name'} title=${activeKeeper.keeper_id}>${activeKeeper.keeper_id}</h1>
                      <div className="kp-pill-row">
                        <span className="kp-pill" data-tone="info">개인 Keeper</span>
                        ${activeWords !== null && html`
                          <span className="kp-pill" data-tone=${activeWords.tone} data-testid="ma-keeper-runtime-pill">
                            ${activeWords.pill}
                          </span>
                        `}
                        ${activeKeeper.readers === 'shared_pool' && html`
                          <span className="kp-pill" data-tone="warn" data-testid="ma-keeper-readers-pill">공유 풀</span>
                        `}
                      </div>
                    </div>
                  </div>

                  ${renderRuntimeAssignmentSection(activeKeeper, 'ma-header')}
                </div>

                ${assignError && html`
                  <div className="ap-error" role="alert" data-testid="ma-assign-error">${assignError}</div>
                `}
                ${providerError && html`
                  <div className="ap-error" role="alert" data-testid="ma-provider-accounts-error">
                    ${resolveCopy({ ko: `내 모델 목록을 읽지 못했습니다: ${providerError}`, en: `Your models could not be read: ${providerError}` })}
                  </div>
                `}

                <${KeeperDetailTabs} activeTab=${activeTab} query=${PERSONAL_QUERY} panelId=${panelId} onSelectTab=${handleSelectTab} />
              </header>

              <div className="kp-body" id=${panelId} role=${props.entityId ? undefined : 'tabpanel'}
                aria-labelledby=${props.entityId ? undefined : `${panelId}-tab-${activeTab}`}>
                <h2 className="sr-only">${resolveCopy(keeperScreenCopy(activeTab, PERSONAL_QUERY))}</h2>
                ${activeTab === 'chat' && html`
                  <${PersonalKeeperChatPanel}
                    key=${`ma-chat:${activeKeeper.keeper_id}`}
                    keeper=${activeKeeper}
                    assignedRuntime=${assignedRuntime}
                    observerSignal=${observerSignal?.keeperId === activeKeeper.keeper_id ? observerSignal : null}
                    externalRefreshTick=${conversationRefreshTick}
                    picture=${chatPictureChoice(activeKeeper.keeper_id, { ...props.route.query, ...PERSONAL_QUERY }, props.onNavigate)}
                    onNavigate=${props.onNavigate}
                  />
                `}

                ${activeTab === 'config' && html`
                  <div className="kp-scroll-pane" data-keeper-tab="config">
                    <section className="kp-card" aria-label=${resolveCopy({ ko: '개인 Keeper의 모델 연결', en: 'Model of the personal Keeper' })}>
                      <div className="kp-card-head">
                        <h3>${resolveCopy({ ko: '이 Keeper의 모델', en: 'Model of this Keeper' })}</h3>
                        <button
                          type="button"
                          className="btn-ghost"
                          onClick=${() => props.onNavigate(ROUTE.accountProviders)}
                        >
                          ${openScreenLabel(ROUTE.accountProviders)}
                        </button>
                      </div>
                      <p className="kp-roster-sub kp-wrap-text">
                        ${resolveCopy({ ko: '개인 Keeper는 내가 연결한 계정의 모델로 답합니다.', en: 'A personal Keeper answers with a model of an account you connected.' })}
                      </p>
                      ${renderRuntimeAssignmentSection(activeKeeper, 'ma-config')}
                    </section>

                    <section
                      className="kp-card"
                      aria-label="개인 Keeper를 읽는 사람"
                      data-testid="ma-readers-card"
                      data-readers=${activeKeeper.readers}
                    >
                      <div className="kp-card-head">
                        <h3>누가 읽습니까</h3>
                      </div>
                      <p className="kp-roster-sub kp-wrap-text" data-testid="ma-readers-state">
                        ${activeKeeper.readers === 'shared_pool'
                          ? '공유 풀에 들어 있습니다. 작업 공간 상태를 읽을 수 있는 모두가 이 Keeper를 읽습니다.'
                          : '나만 읽습니다.'}
                      </p>
                      <p className="kp-roster-sub kp-wrap-text">
                        공유 풀에 넣으면 작업 공간 상태를 읽을 수 있는 모두가 이 Keeper의 대화, 실행 기록, 도구 결과, 기억, 이 Keeper만 쓰는 Add-on의 기록을 원문 그대로 읽습니다.
                        도구 결과에 시크릿이 섞여 있으면 그것도 보입니다. 공유 풀은 읽기만 합니다. 턴은 계속 나만 보냅니다.
                      </p>
                      <div className="kp-lifecycle-bar">
                        <button
                          type="button"
                          className=${activeKeeper.readers === 'shared_pool' ? 'btn-ghost' : 'btn-primary'}
                          data-testid="ma-readers-btn"
                          disabled=${readersBusy}
                          onClick=${() => void handleSetReaders(
                            activeKeeper.keeper_id,
                            activeKeeper.readers === 'shared_pool' ? 'owner_only' : 'shared_pool',
                          )}
                        >
                          ${readersBusy
                            ? html`<${InlineSpinner} size="xs" /> 바꾸는 중…`
                            : activeKeeper.readers === 'shared_pool' ? '공유 풀에서 빼기' : '공유 풀에 넣기'}
                        </button>
                      </div>
                      ${readersError && html`
                        <div className="ap-error" role="alert" data-testid="ma-readers-error">${readersError}</div>
                      `}
                    </section>

                    <section
                      className="kp-card"
                      data-testid="ma-keeper-operator-only-tab"
                      data-tab="config"
                      role="status"
                    >
                      <div className="kp-card-head">
                        <h3>설정 파일, 시크릿 · 외부 도구 (운영 Keeper 전용)</h3>
                      </div>
                      <p className="kp-roster-sub kp-wrap-text">
                        Keeper TOML 설정, 쓰기 전용 시크릿 환경변수, 로그인한 서비스의 도구는 운영 Keeper에서 관리합니다.
                        ${resolveCopy({ ko: `내 구독과 API 키는 「${MY_ACCOUNTS.ko}」에서 관리하세요.`, en: `Your subscriptions and API keys are in ${MY_ACCOUNTS.en}.` })}
                      </p>
                      <div className="kp-lifecycle-bar">
                        <button
                          type="button"
                          className="btn-primary"
                          onClick=${() => handleSelectTab('chat')}
                        >
                          대화로 돌아가기
                        </button>
                        ${props.onSwitchToOperatorFleet && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            onClick=${props.onSwitchToOperatorFleet}
                          >
                            운영 Keeper 보기 →
                          </button>
                        `}
                      </div>
                    </section>
                  </div>
                `}

                ${(activeTab === 'memory' || activeTab === 'portrait-candle' || activeTab === 'work-sandbox' || activeTab === 'files' || activeTab === 'prompt') && html`
                  <${OperatorFleetTabNotice}
                    keeperId=${activeKeeper.keeper_id}
                    tab=${activeTab}
                    onBackToChat=${() => handleSelectTab('chat')}
                    onNavigate=${props.onNavigate}
                    onSwitchToOperatorFleet=${props.onSwitchToOperatorFleet}
                  />
                `}
              </div>
            `}
      </section>

      ${createOpen && html`
        <${CreatePersonalKeeperModal}
          existingIds=${keepers.map((k) => k.keeper_id)}
          menu=${runtimeView.menu}
          onClose=${() => setCreateOpen(false)}
          onCreated=${handleCreatedKeeper}
          onUncertainCreate=${() => void loadKeepers()}
          onNavigate=${props.onNavigate}
        />
      `}
    </div>
  `
}

interface OperatorFleetTabDetails {
  readonly description: string
  /** A screen this session can open for the nearest workspace-wide view, when one exists. */
  readonly secondary: { readonly label: string; readonly path: string } | null
}

function operatorFleetTabDetails(tab: 'memory' | 'portrait-candle' | 'work-sandbox' | 'files' | 'prompt'): OperatorFleetTabDetails {
  switch (tab) {
    case 'memory':
      return {
        description:
          '개인 Keeper의 기억은 소유자 전용 개인 컨텍스트로 관리되며, 운영 Keeper 기억 관리는 운영 Keeper 화면에서 확인할 수 있습니다.',
        secondary: { label: openScreenLabel(ROUTE.knowledgeMemory), path: ROUTE.knowledgeMemory },
      }
    case 'portrait-candle':
      return {
        description:
          `초상화 장신구 상점은 운영 Keeper 대상입니다. 작업 공간 전체 Candle 원장은 「${resolveCopy(menuPath(ROUTE.workCandle))}」에서 볼 수 있습니다.`,
        secondary: { label: openScreenLabel(ROUTE.workCandle), path: ROUTE.workCandle },
      }
    case 'work-sandbox':
      return {
        description:
          `다음 턴에 전할 말·도구 통계·샌드박스 세부 제어는 운영 Keeper에서 제공합니다. 작업 공간 Task는 「${resolveCopy(menuPath(ROUTE.workTasks))}」에서 확인할 수 있습니다.`,
        secondary: { label: openScreenLabel(ROUTE.workTasks), path: ROUTE.workTasks },
      }
    case 'files':
      return {
        description:
          'Keeper 작업 폴더 탐색과 언어 서버(LSP) 조회는 운영 Keeper 대상이며 운영 Keeper 화면에서 볼 수 있습니다.',
        secondary: null,
      }
    case 'prompt':
      return {
        description:
          '턴별 프롬프트 캡처와 제공자 요청 조회는 운영 Keeper 화면에서 확인할 수 있습니다.',
        secondary: null,
      }
  }
}

function OperatorFleetTabNotice(props: {
  readonly keeperId: string
  readonly tab: 'memory' | 'portrait-candle' | 'work-sandbox' | 'files' | 'prompt'
  readonly onBackToChat: () => void
  readonly onNavigate: (path: string) => void
  readonly onSwitchToOperatorFleet?: () => void
}) {
  const details = operatorFleetTabDetails(props.tab)
  const secondary = details.secondary

  return html`
    <div className="kp-scroll-pane" data-keeper-tab=${props.tab}>
      <section
        className="kp-card"
        data-testid="ma-keeper-operator-only-tab"
        data-tab=${props.tab}
        role="status"
      >
        <div className="kp-card-head">
          <h3>${resolveCopy(keeperScreenCopy(props.tab, PERSONAL_QUERY))} · ${props.keeperId}</h3>
          <span className="kp-pill" data-tone="info">운영 Keeper</span>
        </div>
        <p className="kp-roster-sub kp-wrap-text">${details.description}</p>
        <div className="kp-lifecycle-bar">
          <button type="button" className="btn-primary" onClick=${props.onBackToChat}>
            대화로 돌아가기
          </button>
          ${props.onSwitchToOperatorFleet && html`
            <button type="button" className="btn-ghost" onClick=${props.onSwitchToOperatorFleet}>
              운영 Keeper 보기 →
            </button>
          `}
          ${secondary !== null && html`
            <button
              type="button"
              className="btn-ghost"
              onClick=${() => props.onNavigate(secondary.path)}
            >
              ${secondary.label}
            </button>
          `}
        </div>
      </section>
    </div>
  `
}

function personalKeeperSaved({ keeper_id: name, outcome }: MadePersonalKeeper): string {
  switch (outcome) {
    case 'created':
      return resolveCopy({ ko: `개인 Keeper "${name}"를 만들었습니다.`, en: `Created the personal Keeper "${name}".` })
    case 'completed':
      return resolveCopy({
        ko: `"${name}"에 빠진 설정을 저장했습니다. 모델 연결은 그대로입니다.`,
        en: `Saved the missing settings for "${name}". Its model connection is unchanged.`,
      })
    case 'existing':
      return resolveCopy({
        ko: `기존 개인 Keeper "${name}"를 열었습니다. 모델 연결은 그대로입니다.`,
        en: `Opened the existing personal Keeper "${name}". Its model connection is unchanged.`,
      })
  }
}

interface CreatePersonalKeeperModalProps {
  readonly existingIds: readonly string[]
  readonly menu: RuntimeMenu
  readonly onClose: () => void
  readonly onCreated: (keeperId: string) => void
  readonly onUncertainCreate: () => void
  readonly onNavigate: (path: string) => void
}

function CreatePersonalKeeperModal(props: CreatePersonalKeeperModalProps) {
  const id = useId()
  const [keeperName, setKeeperName] = useState('')
  // The owner list includes names recorded before the settings were saved.
  const listed = props.existingIds.includes(keeperName.trim())
  const [instructions, setInstructions] = useState('')
  const [activation, setActivation] = useState<PersonalKeeperActivation>('on_demand')
  const instructionBytes = utf8ByteLength(instructions)
  const excessBytes = instructionBytes - PERSONAL_KEEPER_INSTRUCTIONS_MAX_BYTES
  const tooLong = excessBytes > 0
  const size = instructionBytes.toLocaleString(currentUiLang())
  const limit = PERSONAL_KEEPER_INSTRUCTIONS_MAX_BYTES.toLocaleString(currentUiLang())
  const [runtimeId, setRuntimeId] = useState('')
  const firstModel = listed ? null : offeredRuntime(props.menu, runtimeId)
  const menuRef = useRef(props.menu)
  menuRef.current = props.menu
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [nameError, setNameError] = useState<string | null>(null)
  const focus = useKeeperCreateFocus(error)
  const modalRef = useRef<HTMLDivElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)
  const submitAbortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const onCloseRef = useRef(props.onClose)
  onCloseRef.current = props.onClose
  const menu = menuWords(props.menu)

  const backdrop = useBackdropPress(props.onClose)
  useFocusScope({
    containerRef: modalRef,
    active: true,
    initialFocus: () => inputRef.current,
  })

  useEffect(() => {
    mountedRef.current = true
    queueMicrotask(() => inputRef.current?.focus())
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (event.key === 'Escape') {
        event.preventDefault()
        event.stopPropagation()
        onCloseRef.current()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => {
      mountedRef.current = false
      submitAbortRef.current?.abort('modal_unmount')
      window.removeEventListener('keydown', onKeyDown)
    }
  }, [])

  const handleSubmit = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (busy || tooLong || !isSignedInAccountMember(authSession.peek())) return
    const check = validatePersonalKeeperName(keeperName, props.existingIds)
    if (!check.ok) {
      setNameError(check.error)
      inputRef.current?.focus()
      return
    }
    submitAbortRef.current?.abort('superseded')
    const ctrl = new AbortController()
    submitAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    focus.pending()
    setBusy(true)
    setError(null)

    const madeRes = await createPersonalKeeperApi(check.value, instructions, activation, ctrl.signal)
    if (
      !mountedRef.current
      || !isEpochCurrent(startEpoch)
      || ctrl.signal.aborted
      || !isSignedInAccountMember(authSession.peek())
    ) {
      return
    }
    if (!madeRes.ok) {
      setBusy(false)
      if (madeRes.error.kind !== 'aborted' && madeRes.error.kind !== 'epoch_stale') {
        setError(formatPersonalKeeperError(madeRes.error, 'create'))
        if (
          madeRes.error.kind === 'server'
          || madeRes.error.kind === 'network'
          || madeRes.error.kind === 'decode'
        ) {
          props.onUncertainCreate()
        }
      }
      return
    }

    // The account list can change before creation finishes. A new roster
    // entry alone need not cancel our choice, since it can be our own write.
    const initial = madeRes.value.outcome === 'created' ? firstModel : null
    let notice: string | null = null
    if (initial !== null && offeredRuntime(menuRef.current, initial) === null) {
      notice = resolveCopy({
        ko: '선택한 모델이 목록에서 사라져 연결하지 않았습니다.',
        en: 'The chosen model is no longer offered and was not connected.',
      })
    } else if (initial !== null) {
      const assignRes = await assignPersonalKeeperRuntimeApi(madeRes.value.keeper_id, initial, 'initial', ctrl.signal)
      if (
        !mountedRef.current
        || !isEpochCurrent(startEpoch)
        || ctrl.signal.aborted
        || !isSignedInAccountMember(authSession.peek())
      ) {
        return
      }
      if (!assignRes.ok) {
        const reason = formatPersonalKeeperError(assignRes.error, 'assign')
        notice = assignRes.error.code === 'runtime_already_assigned'
          ? reason
          : resolveCopy({
              ko: `모델을 연결하지 못했습니다. ${reason}`,
              en: `Could not connect the chosen model. ${reason}`,
            })
      }
    }

    setBusy(false)
    const saved = personalKeeperSaved(madeRes.value)
    if (notice !== null) pushShellToast(`${saved} ${notice}`, 'info')
    else pushShellToast(saved, 'success')
    props.onCreated(madeRes.value.keeper_id)
  }

  return html`
    <div
      ref=${modalRef}
      className="kp-modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="새 개인 Keeper 생성"
      data-testid="ma-create-keeper-modal"
      ...${backdrop}
    >
      <form className="kp-modal kp-create-form" noValidate onSubmit=${(e: SyntheticEvent) => void handleSubmit(e)}>
        <div className="kp-card-head">
          <h3>새 개인 Keeper 생성</h3>
          <button type="button" className="btn-ghost" onClick=${props.onClose}>닫기</button>
        </div>

        <div className="kp-create-fields kp-personal-fields">
          <label className="kp-kv-box">
            <span className="kp-kv-k">개인 Keeper 이름</span>
            <span id=${`${id}-hint`} className="kp-roster-sub">필수 · 영문 소문자, 숫자, 기호 . _ -</span>
            <input
              ref=${inputRef}
              type="text"
              className="kp-input"
              aria-label="개인 Keeper 이름"
              required
              aria-invalid=${nameError ? true : undefined}
              aria-describedby=${nameError ? `${id}-error ${id}-hint` : `${id}-hint`}
              placeholder="e.g. my-code-reviewer"
              disabled=${busy}
              value=${keeperName}
              onInput=${(e: SyntheticEvent) => {
                setKeeperName((e.currentTarget as HTMLInputElement).value)
                if (nameError) setNameError(null)
                if (error) setError(null)
              }}
            />
          </label>

          <label className="kp-kv-box">
            <span className="kp-kv-k">${resolveCopy({ ko: '처음에 쓸 모델 (선택)', en: 'First model (optional)' })}</span>
            <select
              className="kp-input"
              aria-label=${resolveCopy({ ko: '처음에 쓸 모델', en: 'First model' })}
              disabled=${busy || listed || props.menu.kind === 'empty'}
              value=${firstModel ?? ''}
              onChange=${(e: SyntheticEvent) => setRuntimeId((e.currentTarget as HTMLSelectElement).value)}
            >
              <option value="">${listed
                ? resolveCopy({ ko: '현재 연결 유지', en: 'Keep current connection' })
                : resolveCopy({ ko: '지정 안 함 (생성 후 연결)', en: 'Connect later' })}</option>
              ${menuChoices(props.menu).map((choice) => html`
                <option key=${choice.runtimeId} value=${choice.runtimeId}>${choice.label}</option>
              `)}
            </select>
          </label>

          ${listed && html`
            <div id=${`${id}-listed`} className="kp-notice" data-tone="info" role="status">
              ${resolveCopy({
                ko: '목록에 있는 이름입니다. 설정이 없으면 아래 내용으로 저장합니다. 기존 설정과 모델 연결은 바꾸지 않습니다.',
                en: 'This name is on your list. If settings are missing, the choices below will be saved. Existing settings and model connections stay unchanged.',
              })}
            </div>
          `}
          <fieldset className="kp-kv-box kp-personal-activation" disabled=${busy}
            aria-describedby=${`${id}-activation-hint`}>
            <legend className="kp-kv-k">${resolveCopy({ ko: '실행 방식', en: 'When to run' })}</legend>
            <div className="flex flex-wrap gap-x-4">
              ${(['on_demand', 'autonomous'] as const).map(mode => html`
                <label key=${mode} className="inline-flex items-center gap-2 py-2">
                  <input type="radio" name=${`${id}-activation`} value=${mode}
                    checked=${activation === mode}
                    onChange=${() => { setActivation(mode); setError(null) }} />
                  ${mode === 'on_demand'
                    ? resolveCopy({ ko: '부를 때만', en: 'On demand' })
                    : resolveCopy({ ko: '스스로 시작', en: 'Also on its own' })}
                </label>
              `)}
            </div>
            <span id=${`${id}-activation-hint`} className="kp-roster-sub">
              ${resolveCopy({
                ko: '기본은 내 메시지나 패치가 올 때만 일합니다. ‘스스로 시작’을 고르면 모델을 연결한 뒤 부르지 않아도 내 구독을 씁니다. 만든 뒤에는 바꿀 수 없습니다.',
                en: 'By default, your messages and patches wake this Keeper. Once you connect a model, automatic turns also use your subscription. You cannot change this choice later.',
              })}
            </span>
          </fieldset>

          <label className="kp-kv-box kp-personal-instructions">
            <span className="kp-kv-k flex flex-wrap items-baseline justify-between gap-x-2">
              <span>${resolveCopy({ ko: '개별 지시문 (선택)', en: 'Instructions (optional)' })}</span>
              <span id=${`${id}-instructions-size`} className="tnum" data-testid="ma-instructions-size">
                ${resolveCopy({ ko: `${size} / ${limit}바이트`, en: `${size} / ${limit} bytes` })}
              </span>
            </span>
            ${tooLong && html`
              <span id=${`${id}-instructions-error`} className="kp-instructions-error" role="alert">
                ${resolveCopy({
                  ko: `지시문을 ${excessBytes.toLocaleString('ko')}바이트 이상 줄여 주세요.`,
                  en: `Shorten the instructions by at least ${excessBytes.toLocaleString('en')} ${excessBytes === 1 ? 'byte' : 'bytes'}.`,
                })}
              </span>
            `}
            <textarea
              className="kp-textarea"
              rows=${3}
              aria-label=${resolveCopy({ ko: '개별 지시문', en: 'Instructions' })}
              aria-describedby=${`${id}-instructions-size ${id}-instructions-hint`}
              aria-errormessage=${tooLong ? `${id}-instructions-error` : undefined}
              aria-invalid=${tooLong || undefined}
              disabled=${busy}
              value=${instructions}
              onInput=${(e: SyntheticEvent) => {
                setInstructions((e.currentTarget as HTMLTextAreaElement).value)
                if (error) setError(null)
              }}
            />
            <span id=${`${id}-instructions-hint`} className="kp-roster-sub">
              ${resolveCopy({
                ko: '지시문은 첫 대화부터 적용되며 저장 후 바꿀 수 없습니다. 계정 보호를 위해 개인 대화에는 Claude Code만 씁니다.',
                en: 'Instructions apply from the first conversation and cannot be changed later. Personal chat only uses Claude Code to protect other accounts.',
              })}
            </span>
          </label>

          ${!listed && props.menu.kind === 'empty' && !menu.connect && html`
            <div className="kp-notice" data-tone="info" role="note">${menu.placeholder}. ${resolveCopy({ ko: '모델은 만든 뒤에 연결합니다.', en: 'Connect a model after making the Keeper.' })}</div>
          `}
          ${!listed && menu.connect && html`
            <div className="kp-notice" data-tone="info" role="note">
              ${menu.placeholder}. ${resolveCopy({ ko: `만든 뒤 「${MY_ACCOUNTS.ko}」에서 계정을 연결하고 검증하세요.`, en: `After making the Keeper, connect and check an account in ${MY_ACCOUNTS.en}.` })}
              <button
                type="button"
                className="btn-ghost"
                onClick=${() => {
                  props.onClose()
                  props.onNavigate(ROUTE.accountProviders)
                }}
              >
                ${openScreenLabel(ROUTE.accountProviders)}
              </button>
            </div>
          `}
        </div>
        ${(nameError || error) && html`
          <div id=${`${id}-error`} className="ap-error" ...${focus.alert} data-testid="ma-create-keeper-error">${nameError ?? error}</div>
        `}
        <div className="kp-lifecycle-bar" ...${focus.actions}>
          <button type="button" className="btn-ghost" disabled=${busy} onClick=${props.onClose}>
            취소
          </button>
          <button
            type="submit"
            className="btn-primary"
            data-testid="ma-create-keeper-submit"
            aria-describedby=${listed ? `${id}-listed` : undefined}
            disabled=${busy || tooLong}
          >
            ${busy && html`<${InlineSpinner} size="xs" />`}
            ${listed
              ? resolveCopy({ ko: '설정 확인 또는 복구', en: 'Check or restore settings' })
              : resolveCopy({ ko: '개인 Keeper 생성', en: 'Create personal Keeper' })}
          </button>
        </div>
      </form>
    </div>
  `
}
