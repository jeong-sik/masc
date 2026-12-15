import {
  useCallback,
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
} from 'react'
import type { GateConnectorRow } from '../../api/schemas/gate-connectors'
import { ErrorState, LoadingState } from '../../components/common/feedback-state'
import { RefreshButton } from '../../components/primitives/refresh-button'
import {
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'
import { connectorTimelinePath, keeperToolsPath, patchbayTriggersPath, ROUTE, settingsConnectorsPath, sharedStoragePath } from '../../routes/paths'
import { useStreamRefresh } from '../provider-credentials/stream-refresh'
import { DiscordConnectorSection, discordConfigInvalidReason, isDiscordDisabled } from './connector-discord-section'
import { ConnectorOAuthSummary } from './connector-oauth-summary'
import { isSimpleConnectorDisabled, SimpleConnectorSection } from './connector-simple-section'
import { isSlackDisabled, slackConfigInvalidReason, SlackConnectorSection } from './connector-slack-section'
import {
  fetchGateConnectorsApi,
  fetchKeeperRosterNamesApi,
  type ConnectorSectionProps,
} from './connectors-shared'
import './connectors-panel.css'

const CANONICAL_CONNECTOR_ORDER = ['slack', 'discord', 'telegram', 'imessage'] as const

const CANONICAL_DISPLAY_NAMES: Readonly<Record<string, string>> = {
  slack: 'Slack',
  discord: 'Discord',
  telegram: 'Telegram',
  imessage: 'iMessage',
}

const CONNECTOR_SSE_TOPICS: ReadonlySet<string> = new Set([
  'gate_connector_changed',
])

type ConnectorDotTone = 'ok' | 'warn' | 'idle'

interface ConnectorTileMeta {
  readonly id: string
  readonly displayName: string
  readonly tone: ConnectorDotTone
  readonly meta: string
  readonly row: GateConnectorRow | null
}

function summarizeConnectorTile(
  id: string,
  row: GateConnectorRow | null,
  loadFailedWithoutRows: boolean,
): ConnectorTileMeta {
  const displayName = row?.display_name ?? CANONICAL_DISPLAY_NAMES[id] ?? id
  if (row === null) {
    if (loadFailedWithoutRows) {
      return {
        id,
        displayName,
        tone: 'warn',
        meta: '상태 확인 불가',
        row: null,
      }
    }
    return {
      id,
      displayName,
      tone: 'idle',
      meta: id === 'imessage' ? 'macOS 전용 · 미등록' : '미등록',
      row: null,
    }
  }

  if (row.connector_id === 'slack') {
    if (isSlackDisabled(row)) {
      return { id, displayName, tone: 'warn', meta: '설정에서 꺼짐', row }
    }
    if (slackConfigInvalidReason(row) !== null) {
      return { id, displayName, tone: 'warn', meta: '설정 오류', row }
    }
    const keeperApps = row.gateway?.slackApps?.apps.filter((app) => app.kind === 'keeper') ?? []
    const connectedKeeperApps = keeperApps.filter((app) => app.phase === 'open' && app.connected)
    const bindingsUnreadable =
      row.bindings.kind === 'unreadable' || row.directMessages?.rows.kind === 'unreadable'
    const channelCount = row.bindings.kind === 'read' ? row.bindings.rows.length : 0
    const dmCount = row.directMessages?.rows.kind === 'read' ? row.directMessages.rows.rows.length : 0
    const sharedCount = channelCount + dmCount
    const sharedHealthy = row.status === 'connected' && !bindingsUnreadable
    const isConnected = sharedHealthy || connectedKeeperApps.length > 0
    const hasWarn = !isConnected
      && (keeperApps.length > 0
        || row.connected
        || bindingsUnreadable
        || row.status === 'stale'
        || row.status === 'disconnected'
        || Boolean(row.gateway?.bot_token_present)
        || Boolean(row.error.trim()))
    const tone: ConnectorDotTone = isConnected ? 'ok' : hasWarn ? 'warn' : 'idle'

    let meta: string
    if (!isConnected && bindingsUnreadable) {
      meta = '연결 목록 확인 필요'
    } else if (!isConnected && row.status === 'stale') {
      meta = '응답 지연'
    } else if (!isConnected && row.connected) {
      meta = '연결 확인 필요'
    } else if (keeperApps.length > 0 && sharedCount > 0) {
      meta = `전용 봇 ${keeperApps.length} · 공용 연결 ${sharedCount}`
    } else if (keeperApps.length > 0) {
      meta = `전용 봇 ${keeperApps.length}개`
    } else if (sharedCount > 0) {
      meta = `공용 연결 ${sharedCount}개`
    } else if (isConnected) {
      meta = '연결됨 · 바인딩 없음'
    } else if (row.gateway && !row.gateway.bot_token_present && row.gateway.app_token_present === false) {
      meta = '앱 토큰 미설정'
    } else {
      meta = '미설정'
    }
    return { id, displayName, tone, meta, row }
  }

  if (row.connector_id === 'discord') {
    if (isDiscordDisabled(row)) {
      return { id, displayName, tone: 'warn', meta: '설정에서 꺼짐', row }
    }
    if (discordConfigInvalidReason(row) !== null) {
      return { id, displayName, tone: 'warn', meta: '설정 오류', row }
    }
    // Gateway connectivity does not imply that the connector can read its targets.
    if (row.bindings.kind === 'unreadable') {
      return { id, displayName, tone: 'warn', meta: '연결 목록 확인 필요', row }
    }
    if (row.status === 'stale' || (row.status === 'offline' && row.connected)) {
      const meta = row.status === 'stale' ? '응답 지연' : '연결 확인 필요'
      return { id, displayName, tone: 'warn', meta, row }
    }
    const guildCount = row.gateway?.directory?.guild_count ?? 0
    const targetCount = row.targets?.length ?? row.bindings.rows.length
    const isConnected = row.status === 'connected'
    const hasToken = row.credential_source === 'file' || row.credential_source === 'env'
      ? true
      : row.credential_source === 'none'
        ? false
        : Boolean(row.gateway?.bot_token_present ?? row.bot_token_present)
    const tone: ConnectorDotTone = isConnected
      ? 'ok'
      : hasToken || row.error.trim()
        ? 'warn'
        : 'idle'

    let meta: string
    if (isConnected && guildCount > 0) {
      meta = `서버 ${guildCount}곳 · 연결 ${targetCount}개`
    } else if (isConnected) {
      meta = `연결됨 · 연결 ${targetCount}개`
    } else if (!hasToken) {
      meta = '봇 토큰 미설정'
    } else if (targetCount > 0) {
      meta = `끊김 · 연결 ${targetCount}개`
    } else {
      meta = '끊김'
    }
    return { id, displayName, tone, meta, row }
  }

  if (row.connector_id === 'telegram') {
    if (isSimpleConnectorDisabled(row)) {
      return { id, displayName, tone: 'warn', meta: '설정에서 꺼짐', row }
    }
    const bindCount = row.bindings.kind === 'read' ? row.bindings.rows.length : 0
    const healthyConnected = row.status === 'connected'
    const hasToken = row.credential_source === 'file' || row.credential_source === 'env'
      ? true
      : row.credential_source === 'none'
        ? false
        : Boolean(row.bot_token_present)
    const trimmedError = row.error.trim()
    const isMissingTelegramToken =
      row.binding_store_read_ok
      && !hasToken
      && (trimmedError === '' || /TELEGRAM_BOT_TOKEN.*not configured/i.test(trimmedError))
    const hasOperationalError = !row.binding_store_read_ok || (trimmedError !== '' && !isMissingTelegramToken)
    const tone: ConnectorDotTone = healthyConnected
      ? 'ok'
      : hasOperationalError || hasToken || row.connected || row.status === 'disconnected' || row.status === 'stale'
        ? 'warn'
        : 'idle'
    const meta = healthyConnected
      ? bindCount > 0
        ? `연결됨 · 대화방 ${bindCount}개`
        : '연결됨 · 대화방 없음'
      : row.status === 'stale'
        ? '응답 지연'
        : row.status === 'disconnected'
          ? '끊김'
          : row.connected
            ? '응답 불가 · 확인 필요'
            : hasOperationalError
              ? '확인 필요'
              : hasToken
                ? '끊김'
                : '봇 토큰 미설정'
    return { id, displayName, tone, meta, row }
  }

  if (row.connector_id === 'imessage') {
    if (isSimpleConnectorDisabled(row)) {
      return { id, displayName, tone: 'warn', meta: '설정에서 꺼짐', row }
    }
    const bindCount = row.bindings.kind === 'read' ? row.bindings.rows.length : 0
    const healthyConnected = row.status === 'connected'
    const hasWarn = !healthyConnected
      && (row.connected
        || row.status === 'stale'
        || row.status === 'disconnected'
        || row.error.trim() !== ''
        || !row.binding_store_read_ok)
    const tone: ConnectorDotTone = healthyConnected ? 'ok' : hasWarn ? 'warn' : 'idle'
    const meta = healthyConnected
      ? bindCount > 0
        ? `연결됨 · 대화방 ${bindCount}개`
        : '연결됨'
      : row.status === 'stale'
        ? '응답 지연'
        : row.status === 'disconnected'
          ? '끊김'
          : row.connected
            ? '응답 불가 · 확인 필요'
            : !row.binding_store_read_ok || row.error.trim() !== ''
              ? '권한·설정 확인 필요'
              : 'macOS 전용 · 꺼짐'
    return { id, displayName, tone, meta, row }
  }

  if (row.enabled === false) {
    return { id, displayName, tone: 'warn', meta: '설정에서 꺼짐', row }
  }

  const bindCount = row.bindings.kind === 'read' ? row.bindings.rows.length : 0
  const isConnected = row.status === 'connected'
  const needsAttention = !isConnected
    && (row.connected
      || row.bindings.kind === 'unreadable'
      || Boolean(row.error.trim())
      || row.status === 'disconnected'
      || row.status === 'stale')
  const tone: ConnectorDotTone = isConnected ? 'ok' : needsAttention ? 'warn' : 'idle'
  const meta = isConnected
    ? `연결됨 · 연결 ${bindCount}개`
    : needsAttention
      ? '확인 필요'
      : row.status
  return { id, displayName, tone, meta, row }
}

function renderConnectorDetail(sectionProps: ConnectorSectionProps): ReactElement {
  let body: ReactElement
  switch (sectionProps.row.connector_id) {
    case 'slack':
      body = html`<${SlackConnectorSection} ...${sectionProps} />`
      break
    case 'discord':
      body = html`<${DiscordConnectorSection} ...${sectionProps} />`
      break
    default:
      body = html`<${SimpleConnectorSection} key=${sectionProps.row.connector_id} ...${sectionProps} />`
      break
  }
  return html`
    <div className="conn-detail-stack" data-testid=${`connector-detail-${sectionProps.row.connector_id}`}>
      ${body}
    </div>
  `
}

type ConnectorsLoadState =
  | { readonly kind: 'loading'; readonly rows: readonly GateConnectorRow[] | null }
  | { readonly kind: 'ready'; readonly rows: readonly GateConnectorRow[] }
  | { readonly kind: 'error'; readonly error: string; readonly rows: readonly GateConnectorRow[] | null }

export interface ConnectorsPanelProps {
  readonly connector?: string
  readonly keeper?: string
  readonly onNavigate?: (path: string) => void
}

export function ConnectorsPanel({
  connector,
  keeper,
  onNavigate,
}: ConnectorsPanelProps): ReactElement {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canAdmin = canAccessAdmin(session)
  const tabIdPrefix = useId()
  const oauthSummaryRef = useRef<HTMLDivElement | null>(null)

  const normalizedQueryConnector = (connector ?? '').trim().toLowerCase()
  const preselectedKeeper = (keeper ?? '').trim() || undefined

  const [selectedId, setSelectedId] = useState<string>(
    normalizedQueryConnector || CANONICAL_CONNECTOR_ORDER[0],
  )
  const [loadState, setLoadState] = useState<ConnectorsLoadState>({ kind: 'loading', rows: null })
  const [keeperNames, setKeeperNames] = useState<readonly string[]>([])
  const [refreshNonce, setRefreshNonce] = useState<number>(0)

  const mountedRef = useRef(true)
  const connectorsReqRef = useRef<AbortController | null>(null)
  const keepersReqRef = useRef<AbortController | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      connectorsReqRef.current?.abort()
      connectorsReqRef.current = null
      keepersReqRef.current?.abort()
      keepersReqRef.current = null
    }
  }, [])

  useEffect(() => {
    setSelectedId(normalizedQueryConnector || CANONICAL_CONNECTOR_ORDER[0])
  }, [normalizedQueryConnector])

  const loadConnectors = useCallback(async (opts?: { readonly bumpNonce?: boolean }) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    connectorsReqRef.current?.abort()
    const controller = new AbortController()
    connectorsReqRef.current = controller
    const startEpoch = currentSessionEpoch()

    setLoadState((prev) => ({ kind: 'loading', rows: prev.rows }))

    const res = await fetchGateConnectorsApi(controller.signal)
    if (connectorsReqRef.current !== controller || controller.signal.aborted) return
    connectorsReqRef.current = null
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return

    if (res.ok) {
      setLoadState({ kind: 'ready', rows: res.value })
      if (opts?.bumpNonce) {
        setRefreshNonce((n) => n + 1)
      }
    } else {
      setLoadState((prev) => ({
        kind: 'error',
        error: res.error.message,
        rows: prev.rows,
      }))
    }
  }, [])

  useEffect(() => {
    setLoadState({ kind: 'loading', rows: null })
    setKeeperNames([])
    if (!canReadMember) return undefined
    void loadConnectors()
    return () => {
      connectorsReqRef.current?.abort()
      connectorsReqRef.current = null
    }
  }, [canReadMember, epoch, loadConnectors])

  useEffect(() => {
    keepersReqRef.current?.abort()
    keepersReqRef.current = null
    if (!canAdmin) {
      setKeeperNames([])
      return undefined
    }
    const controller = new AbortController()
    keepersReqRef.current = controller
    const startEpoch = currentSessionEpoch()

    void fetchKeeperRosterNamesApi(controller.signal).then((names) => {
      if (keepersReqRef.current !== controller || controller.signal.aborted) return
      keepersReqRef.current = null
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      setKeeperNames(names)
    })

    return () => {
      controller.abort()
      if (keepersReqRef.current === controller) keepersReqRef.current = null
    }
  }, [canAdmin, epoch])

  useStreamRefresh(CONNECTOR_SSE_TOPICS, () => {
    void loadConnectors({ bumpNonce: true })
  })

  const rowsById = useMemo(() => {
    const map = new Map<string, GateConnectorRow>()
    for (const row of loadState.rows ?? []) {
      map.set(row.connector_id.toLowerCase(), row)
    }
    return map
  }, [loadState.rows])

  const loadFailedWithoutRows = loadState.kind === 'error' && loadState.rows === null

  const tiles = useMemo<readonly ConnectorTileMeta[]>(() => {
    const orderedIds: string[] = [...CANONICAL_CONNECTOR_ORDER]
    for (const row of loadState.rows ?? []) {
      const lower = row.connector_id.toLowerCase()
      if (!orderedIds.includes(lower)) orderedIds.push(lower)
    }
    return orderedIds.map((id) =>
      summarizeConnectorTile(id, rowsById.get(id) ?? null, loadFailedWithoutRows),
    )
  }, [loadFailedWithoutRows, loadState.rows, rowsById])

  const activeTile = tiles.find((tile) => tile.id === selectedId) ?? tiles[0]!

  const handleSelectConnector = (id: string) => {
    setSelectedId(id)
    onNavigate?.(settingsConnectorsPath({ connector: id, keeper: preselectedKeeper }))
  }

  const handleMutated = useCallback(() => {
    // A successful write can outlive its editor or the entire panel; invalidate shared cache regardless.
    resourceCache.invalidateTopics(['gate_connector_changed'])
    if (mountedRef.current) void loadConnectors({ bumpNonce: true })
  }, [loadConnectors])

  const connectedCount = tiles.filter((tile) => tile.tone === 'ok').length

  return html`
    <section
      className="set-card-b set-inspector conn-panel"
      aria-label="메신저 커넥터 상세"
      data-testid="settings-connectors-panel"
    >
      <div className="wka-h">
        <div className="kp-pill-row">
          ${loadFailedWithoutRows
            ? html`<span className="kp-pill" data-tone="warn" data-testid="connectors-summary-pill">조회 실패</span>`
            : html`
                <span
                  className="kp-pill"
                  data-tone=${connectedCount > 0 ? 'ok' : 'default'}
                  data-testid="connectors-summary-pill"
                >
                  연결됨 ${connectedCount}/${tiles.length}
                </span>
              `}
          ${preselectedKeeper && html`
            <span className="kp-pill" data-tone="brass">대상 Keeper · ${preselectedKeeper}</span>
          `}
        </div>
        <${RefreshButton}
          label="새로고침"
          reading=${loadState.kind === 'loading'}
          onRefresh=${() => loadConnectors({ bumpNonce: true })}
        />
      </div>

      ${!canAdmin && html`
        <div className="conn-readonly-notice" role="status" data-testid="connectors-readonly-notice">
          현재 읽기 전용 모드입니다. 연결 추가·변경은 관리자만 할 수 있습니다.
        </div>
      `}

      <nav className="conn-shortcuts" aria-label="연결 바로가기">
        <span>대화방에서 Keeper와 메시지를 주고받습니다.</span>
        ${canAdmin && html`
          <a href=${'#' + connectorTimelinePath({ kind: 'service', service: activeTile.id, keeper: preselectedKeeper })}>
            ${activeTile.displayName} 활동
          </a>
          <a href=${'#' + connectorTimelinePath()}>
            커넥터 타임라인
          </a>
        `}
        ${canManageWorkspaceContent(session) && html`
          <a href=${'#' + sharedStoragePath()}>Google Workspace · 스토리지</a>
          <a href=${'#' + patchbayTriggersPath()}>Webhook·기기 연결</a>
        `}
        ${keeperNames.length > 0 && html`
          <button
            type="button"
            className="btn-ghost"
            onClick=${() => {
              const target = oauthSummaryRef.current
              if (!target) return
              const reducedMotion = typeof window !== 'undefined'
                && typeof window.matchMedia === 'function'
                && window.matchMedia('(prefers-reduced-motion: reduce)').matches
              target.scrollIntoView?.({ behavior: reducedMotion ? 'auto' : 'smooth', block: 'start' })
              target.focus?.({ preventScroll: true })
            }}
          >
            외부 OAuth · Google Workspace ↓
          </button>
        `}
        <a href=${'#' + (preselectedKeeper && keeperNames.includes(preselectedKeeper)
          ? keeperToolsPath(preselectedKeeper) : ROUTE.keepers)}>Keeper 외부 도구</a>
      </nav>

      <div
        className="conn-strip"
        role="tablist"
        aria-label="메신저 선택"
        onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, '[role="tab"]', 'horizontal')}
      >
        ${tiles.map((tile) => {
          const isSelected = activeTile.id === tile.id
          return html`
            <button
              key=${tile.id}
              id=${`${tabIdPrefix}-tab-${tile.id}`}
              type="button"
              role="tab"
              className="conn-tile"
              data-connector-tab=${tile.id}
              aria-selected=${isSelected ? 'true' : 'false'}
              aria-controls=${`${tabIdPrefix}-panel`}
              tabIndex=${isSelected ? 0 : -1}
              onClick=${() => handleSelectConnector(tile.id)}
            >
              <span className="conn-tile-top">
                <span>${tile.displayName}</span>
                <span className=${`conn-dot ${tile.tone}`} aria-hidden="true" />
              </span>
              <span className="conn-tile-meta">${tile.meta}</span>
            </button>
          `
        })}
      </div>

      ${loadState.kind === 'error' && html`
        <${ErrorState} message=${`커넥터 상태를 불러오지 못했습니다: ${loadState.error}`} />
      `}

      <div
        id=${`${tabIdPrefix}-panel`}
        role="tabpanel"
        aria-labelledby=${`${tabIdPrefix}-tab-${activeTile.id}`}
        data-testid="connector-active-panel"
        data-connector-id=${activeTile.id}
      >
        ${loadState.kind === 'loading' && loadState.rows === null
          ? html`<${LoadingState}>커넥터 상태를 불러오는 중…<//>`
          : loadFailedWithoutRows
            ? html`
                <div className="conn-block" data-testid="connector-load-error-panel">
                  <div className="conn-block-title">
                    <div className="kp-pill-row">
                      <h3>${activeTile.displayName} 연결 상태</h3>
                      <span className="kp-pill" data-tone="warn">확인 불가</span>
                    </div>
                  </div>
                  <p className="conn-desc">
                    서버에서 커넥터 목록을 불러오지 못해 ${activeTile.displayName} 상태를 확인할 수 없습니다. 위 <strong>새로고침</strong>으로 다시 시도하세요.
                  </p>
                </div>
              `
            : activeTile.row !== null
            ? renderConnectorDetail({
                row: activeTile.row,
                canAdmin,
                keeperNames,
                preselectedKeeper,
                refreshNonce,
                onMutated: handleMutated,
              })
            : html`
                <div className="conn-block" data-testid=${`connector-unregistered-${activeTile.id}`}>
                  <div className="conn-block-title">
                    <div className="kp-pill-row">
                      <h3>${activeTile.displayName} 연결 상태</h3>
                      <span className="kp-pill">미등록</span>
                    </div>
                  </div>
                  <p className="conn-desc">
                    이 서버에서 ${activeTile.displayName} 커넥터 상태가 아직 보고되지 않았습니다.
                  </p>
                </div>
              `}
      </div>

      <div ref=${oauthSummaryRef} tabIndex=${-1}>
        <${ConnectorOAuthSummary}
          keeperNames=${keeperNames}
          canAdmin=${canAdmin}
          canManageStorage=${canManageWorkspaceContent(session)}
          refreshNonce=${refreshNonce}
        />
      </div>
    </section>
  `
}
