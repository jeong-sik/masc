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
import { Plus } from 'lucide-react'
import type { GateConnectorRow } from '../../api/schemas/gate-connectors'
import { IdentityMark } from '../../components/common/identity-mark'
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
import { CONNECTOR_TOPICS } from '../keepers/keeper-channel-bindings'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'
import { connectorSetupPath, connectorTimelinePath, keeperToolsPath, patchbayTriggersPath, ROUTE, settingsConnectorsPath, sharedStoragePath } from '../../routes/paths'
import { useStreamRefresh } from '../provider-credentials/stream-refresh'
import { channels, isChannel } from '../keepers/external-activity'
import { summarizeConnectorTile, type ConnectorTileMeta } from './connector-status'
import { ConnectorActivity, WebhookActivity, useLatestActivity } from './connector-activity'
import { ConnectorCheck } from './connector-check'
import { DiscordConnectorSection } from './connector-discord-section'
import { ConnectorOAuthSummary } from './connector-oauth-summary'
import { SimpleConnectorSection } from './connector-simple-section'
import { SlackConnectorSection } from './connector-slack-section'
import {
  fetchGateConnectorsApi,
  fetchConnectorRosterApi,
  type ConnectorRoster,
  type ConnectorSectionProps,
} from './connectors-shared'
import './connectors-panel.css'
import './connector-health.css'

const CONNECTOR_NOTICES: ReadonlySet<string> = new Set(CONNECTOR_TOPICS)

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

export function ConnectorsPanel(props: ConnectorsPanelProps): ReactElement {
  const epoch = sessionEpoch.value
  const session = authSession.value
  // Drop all private reads, diagnostics and open forms synchronously on a
  // caller or workspace change, including before the next effect can run.
  const scope = [epoch, canAccessMemberWorkspace(session), canAccessAdmin(session)].join('-')
  return html`<${ScopedConnectorPanel} key=${scope} ...${props} />`
}

function ScopedConnectorPanel({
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
    normalizedQueryConnector || channels[0]!,
  )
  const [loadState, setLoadState] = useState<ConnectorsLoadState>({ kind: 'loading', rows: null })
  const [roster, setRoster] = useState<(ConnectorRoster & { revision: number }) | null>(null)
  const [refreshNonce, setRefreshNonce] = useState<number>(0)
  const [activityRevision, refreshActivity] = useState(0)
  const keeperNames = roster?.names ?? []
  const privateNames = roster?.revision === activityRevision ? roster.privateNames : []
  const activity = useLatestActivity(canReadMember, !canAdmin, epoch, activityRevision)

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
    setSelectedId(normalizedQueryConnector || channels[0]!)
  }, [normalizedQueryConnector])

  const loadConnectors = useCallback(async (opts?: { readonly bumpNonce?: boolean }) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    // These are independent readers. A gate failure must not strand the
    // activity panel or leave a previous receipt visible after a refresh.
    if (opts?.bumpNonce) refreshActivity(n => n + 1)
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
    setRoster(null)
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
      setRoster(null)
      return undefined
    }
    const controller = new AbortController()
    keepersReqRef.current = controller
    const startEpoch = currentSessionEpoch()

    void fetchConnectorRosterApi(controller.signal).then((next) => {
      if (keepersReqRef.current !== controller || controller.signal.aborted) return
      keepersReqRef.current = null
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      setRoster({ ...next, revision: activityRevision })
    })

    return () => {
      controller.abort()
      if (keepersReqRef.current === controller) keepersReqRef.current = null
    }
  }, [canAdmin, epoch, activityRevision])

  useStreamRefresh(CONNECTOR_NOTICES, () => {
    void loadConnectors({ bumpNonce: true })
  })

  const rowsById = useMemo(() => {
    const map = new Map<string, GateConnectorRow>()
    for (const row of loadState.rows ?? []) {
      map.set(row.connector_id.toLowerCase(), row)
    }
    return map
  }, [loadState.rows])

  const loadingWithoutRows = loadState.kind === 'loading' && loadState.rows === null
  const loadFailedWithoutRows = loadState.kind === 'error' && loadState.rows === null

  const tiles = useMemo<readonly ConnectorTileMeta[]>(() => {
    const orderedIds: string[] = [...channels]
    for (const row of loadState.rows ?? []) {
      const lower = row.connector_id.toLowerCase()
      if (!orderedIds.includes(lower)) orderedIds.push(lower)
    }
    return orderedIds.map((id) =>
      summarizeConnectorTile(id, rowsById.get(id) ?? null, loadingWithoutRows, loadFailedWithoutRows),
    )
  }, [loadingWithoutRows, loadFailedWithoutRows, loadState.rows, rowsById])

  const activeTile = tiles.find((tile) => tile.id === selectedId) ?? tiles[0]!

  const handleSelectConnector = (id: string) => {
    setSelectedId(id)
    onNavigate?.(settingsConnectorsPath({ connector: id, keeper: preselectedKeeper }))
  }

  const handleMutated = useCallback(() => {
    // A successful write can outlive its editor or the entire panel; invalidate shared cache regardless.
    resourceCache.invalidateTopics(CONNECTOR_TOPICS)
    if (mountedRef.current) void loadConnectors({ bumpNonce: true })
  }, [loadConnectors])

  const connectedCount = tiles.filter((tile) => tile.tone === 'ok').length

  return html`
    <section
      className="set-card-b set-inspector conn-panel"
      aria-label="메신저와 외부 서비스"
      data-testid="settings-connectors-panel"
    >
      <div className="wka-h">
        <div className="kp-pill-row">
          <h2 className="conn-heading">메신저</h2>
          ${loadingWithoutRows
            ? html`<span className="kp-pill">확인 중…</span>`
            : loadFailedWithoutRows
            ? html`<span className="kp-pill" data-tone="warn" data-testid="connectors-summary-pill">조회 실패</span>`
            : html`
                <span
                  className="kp-pill"
                  data-tone=${connectedCount > 0 ? 'ok' : 'default'}
                  data-testid="connectors-summary-pill"
                >
                  ${loadState.kind === 'error' ? '이전 조회 · ' : ''}연결됨 ${connectedCount}/${tiles.length}
                </span>
              `}
          ${preselectedKeeper && html`
            <span className="kp-pill" data-tone="brass">대상 Keeper · ${preselectedKeeper}</span>
          `}
        </div>
        <div className="kp-pill-row">
          ${canManageWorkspaceContent(session) && html`
            <a className="conn-add" href=${'#' + connectorSetupPath({ kind: 'service', service: activeTile.id, keeper: preselectedKeeper })}>
              <${Plus} size=${15} aria-hidden="true" />연결 추가
            </a>`}
          <${RefreshButton}
            label="새로고침"
            reading=${loadState.kind === 'loading'}
            onRefresh=${() => loadConnectors({ bumpNonce: true })}
          />
        </div>
      </div>

      ${!canAdmin && html`
        <div className="conn-readonly-notice" role="status" data-testid="connectors-readonly-notice">
          현재 읽기 전용 모드입니다. 연결 추가·변경은 관리자만 할 수 있습니다.
        </div>
      `}

      <nav className="conn-shortcuts" aria-label="연결 바로가기">
        ${canAdmin && preselectedKeeper && html`
          <a href=${'#' + connectorTimelinePath({ kind: 'service', service: activeTile.id, keeper: preselectedKeeper })}>
            ${activeTile.displayName} 활동
          </a>
        `}
        ${canAdmin && html`
          <a href=${'#' + connectorTimelinePath({ kind: 'records' })}>전체 타임라인</a>
        `}
        ${canManageWorkspaceContent(session) && html`
          <a href=${'#' + sharedStoragePath()}>공유 스토리지</a>
          <a href=${'#' + patchbayTriggersPath()}>Webhook·기기 연결</a>
        `}
        ${privateNames.length > 0 && html`
          <button
            type="button"
            className="conn-shortcut"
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
            MCP 서비스 ↓
          </button>
        `}
        <a href=${'#' + (preselectedKeeper && privateNames.includes(preselectedKeeper)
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
                <${IdentityMark} providerId=${tile.id} providerLabel=${tile.displayName} />
                <span>${tile.displayName}</span>
              </span>
              <span className="conn-tile-state" data-tone=${tile.tone}>
                <span className=${`conn-dot ${tile.tone}`} aria-hidden="true" />${tile.label}
              </span>
              ${tile.meta && html`<span className="conn-tile-meta">${tile.meta}</span>`}
            </button>
          `
        })}
      </div>

      ${canReadMember && html`<${WebhookActivity} activity=${activity} personal=${!canAdmin}
        canManage=${canManageWorkspaceContent(session)} />`}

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
        ${canReadMember && isChannel(activeTile.id) && html`
          <div className="conn-health">
            <${ConnectorActivity} id=${activeTile.id} activity=${activity} personal=${!canAdmin} />
            ${canManageWorkspaceContent(session) && activeTile.row && html`
              <${ConnectorCheck} id=${activeTile.id} row=${activeTile.row} keeper=${preselectedKeeper}
                key=${JSON.stringify([activeTile.id, preselectedKeeper])} ready=${loadState.kind === 'ready'} revision=${refreshNonce} />
            `}
          </div>
        `}
        ${loadingWithoutRows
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
        <${ConnectorOAuthSummary} key=${JSON.stringify([epoch, preselectedKeeper])}
          keeperNames=${privateNames}
          canAdmin=${canAdmin}
          canManage=${canManageWorkspaceContent(session)}
          preferred=${preselectedKeeper}
          refreshNonce=${activityRevision}
        />
      </div>
    </section>
  `
}
