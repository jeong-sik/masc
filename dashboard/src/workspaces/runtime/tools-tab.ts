/**
 * Runtime L1 Tab 4: Tools, Skills & Plug-ins
 *
 * - Live 24h Tool Call & Failure Rate UPlotChart via acquireViewStream('runtime-tools')
 *   on /api/v1/tool-metrics/series/stream (snapshot on 7d | 30d).
 * - Unified Plug-in sub-sections (keeps DOM < 600):
 *   1. Tools Catalog (/api/v1/dashboard/tools)
 *   2. Skills (SKILL.md viewer/editor + preview/save/refresh via /api/v1/skills*)
 *   3. Gate Connectors bind/unbind (/api/v1/gate/connectors*)
 *   4. Keeper OAuth Tools attach/switch/refresh/disconnect (/api/v1/keepers/oauth/*)
 *   5. MCP Clients (GraphQL Query.mcpClients via Relay)
 */

import { html } from '../../lib/html'
import {
  Component,
  Suspense,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type MutableRefObject,
  type ReactNode,
  type SyntheticEvent,
} from 'react'
import {
  RelayEnvironmentProvider,
  loadQuery,
  useFragment,
  usePreloadedQuery,
  type PreloadedQuery,
} from 'react-relay'
import { fetchQuery, graphql, type Environment } from 'relay-runtime'
import type { ToolsTabMcpClientsQuery } from '../../__generated__/ToolsTabMcpClientsQuery.graphql'
import type { ToolsTabMcpClients_snapshot$key } from '../../__generated__/ToolsTabMcpClients_snapshot.graphql'
import type { ToolsTabMcpClientRow_client$key } from '../../__generated__/ToolsTabMcpClientRow_client.graphql'
import { fetchConfiguredKeeperGroups } from '../../api/dashboard-shell-groups'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { getRelayEnvironment } from '../../core/relay-environment'
import type uPlot from 'uplot'
import {
  acquireViewStream,
  apiGet,
  authSession,
  apiMutate,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  disconnectKeeperOAuth,
  extractObserverTopics,
  isEpochCurrent,
  markViewSynced,
  observerSseInstanceId,
  resourceCache,
  saveKeeperOAuthClient,
  sessionEpoch,
  startKeeperGithubDeviceFlow,
  startKeeperOAuthPopupFlow,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  timeWindow,
  type ActiveKeeperOAuthFlow,
  type KeeperOAuthFlowHandle,
} from '../../core'
import { DataTable, RefreshButton, SplitHandle, UPlotChart, useSplitSize, type DataTableColumn, type UPlotSeriesSpec } from '../../components/primitives'
import { KeeperBadge } from '../../components/keeper-badge'
import {
  parseGateConnectorsResponse,
  type GateConnectorsResponse,
} from '../../api/schemas/gate-connectors'
import { GateConnectorStatus } from './gate-connector-status'
import { ConnectorBindForm, ConnectorBindingRows, bindRequestBody, canSubmitBind, emptyBindForm, type BindForm } from './connector-bindings'
import { currentRoute } from '../../routes/router'
import { pushShellToast } from '../../shell/shell-state'
import {
  decodeToolMetricsSeriesPayload,
  formatCompactNumber,
  formatIsoTime,
  formatMs,
  formatPercent,
  localUtcOffsetMin,
  openViewSseStream,
  snapshotUnavailableReason,
  toObservedNumber,
  type DashboardToolRow,
  type ToolMetricsSeriesPayload,
  type WorkspaceViewProps,
} from './types'
import { mapRelayAgentStatus } from './runtime-relay'

type ToolsSubSection = 'catalog' | 'skills' | 'connectors' | 'oauth' | 'clients'

const toolsTabMcpClientsQuery = graphql`
  query ToolsTabMcpClientsQuery {
    mcpClients {
      ...ToolsTabMcpClients_snapshot
    }
  }
`

const toolsTabMcpClientsSnapshotFragment = graphql`
  fragment ToolsTabMcpClients_snapshot on McpClientsSnapshot {
    generatedAt
    readFailures
    clients {
      id
      name
      ...ToolsTabMcpClientRow_client
    }
  }
`

const toolsTabMcpClientRowFragment = graphql`
  fragment ToolsTabMcpClientRow_client on McpClient {
    id
    name
    agentType
    keeperName
    keeperId
    status
    source
    currentTask
    sessionBoundAt
    lastSeen
    capabilities
  }
`

const preloadedMcpClientsByEnvironment = new WeakMap<
  Environment,
  PreloadedQuery<ToolsTabMcpClientsQuery>
>()

/**
 * Starts (or reuses) the Relay `loadQuery` for `Query.mcpClients` on the active
 * epoch's `Environment`. Keyed by `Environment` identity in a `WeakMap` so
 * `sessionEpoch` changes and `resetRelayEnvironmentForTest()` drop stale refs.
 */
export function preloadToolsTabMcpClients(
  environment: Environment = getRelayEnvironment(),
  options: { readonly force?: boolean } = {},
): PreloadedQuery<ToolsTabMcpClientsQuery> {
  const existing = preloadedMcpClientsByEnvironment.get(environment)
  if (!options.force && existing && !existing.isDisposed) {
    return existing
  }
  if (existing && !existing.isDisposed) {
    existing.dispose()
  }
  const next = loadQuery<ToolsTabMcpClientsQuery>(
    environment,
    toolsTabMcpClientsQuery,
    {},
    {
      fetchPolicy: 'network-only',
      networkCacheConfig: {
        metadata: { timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      },
    },
  )
  preloadedMcpClientsByEnvironment.set(environment, next)
  return next
}

function validateMcpClientSource(source: string): void {
  switch (source) {
    case 'AGENT_RECORD':
    case 'WORKSPACE_STATE':
    case 'KEEPER_REGISTRY':
      return
    default:
      throw new Error(`알 수 없는 McpClientSource 값: ${source}`)
  }
}

interface ToolsMcpClientsErrorBoundaryProps {
  readonly onError: (reason: string) => void
  readonly children: ReactNode
}

interface ToolsMcpClientsErrorBoundaryState {
  readonly errorReason: string | null
}

class ToolsMcpClientsErrorBoundary extends Component<
  ToolsMcpClientsErrorBoundaryProps,
  ToolsMcpClientsErrorBoundaryState
> {
  override state: ToolsMcpClientsErrorBoundaryState = { errorReason: null }

  static getDerivedStateFromError(error: unknown): ToolsMcpClientsErrorBoundaryState {
    const reason = error instanceof Error && error.message.trim().length > 0
      ? error.message
      : 'MCP 클라이언트 조회 실패'
    return { errorReason: reason }
  }

  override componentDidCatch(error: unknown) {
    const reason = error instanceof Error && error.message.trim().length > 0
      ? error.message
      : 'MCP 클라이언트 조회 실패'
    this.props.onError(reason)
  }

  override render() {
    if (this.state.errorReason !== null) {
      return html`
        <div className="ap-error" role="alert" data-testid="mcp-clients-error">
          MCP 클라이언트 조회 실패: ${this.state.errorReason}
        </div>
      `
    }
    return this.props.children
  }
}

function ToolsTabMcpClientRow(props: {
  readonly clientRef: ToolsTabMcpClientRow_client$key
}) {
  const client = useFragment(toolsTabMcpClientRowFragment, props.clientRef)
  validateMcpClientSource(client.source)
  const status = mapRelayAgentStatus(client.status)

  return html`
    <tr data-testid="mcp-client-row" data-client-id=${client.id}>
      <td className="mono" title=${client.agentType ? `${client.name} (${client.agentType})` : client.name}>
        ${client.name}
      </td>
      <td>
        ${client.keeperName
          ? html`<${KeeperBadge} id=${client.keeperName} size="sm" />`
          : html`<span className="dtable-absent">없음</span>`}
      </td>
      <td>${status}</td>
      <td className="dtable-num">
        <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
          ${formatIsoTime(client.lastSeen)}
        </span>
      </td>
    </tr>
  `
}

function ToolsTabMcpClientsBody(props: {
  readonly snapshotRef: ToolsTabMcpClients_snapshot$key
  readonly refreshError: string | null
  readonly refreshing: boolean
  readonly onRefresh: () => void
}) {
  const snapshot = useFragment(toolsTabMcpClientsSnapshotFragment, props.snapshotRef)
  const [sortDir, setSortDir] = useState<'none' | 'asc' | 'desc'>('none')

  const orderedClients = useMemo(() => {
    if (sortDir === 'none') return snapshot.clients
    const copy = [...snapshot.clients]
    copy.sort((a, b) => {
      const cmp = a.name.localeCompare(b.name)
      return sortDir === 'asc' ? cmp : -cmp
    })
    return copy
  }, [snapshot.clients, sortDir])

  const toggleSort = () => {
    setSortDir((prev) => (prev === 'none' ? 'asc' : prev === 'asc' ? 'desc' : 'none'))
  }

  return html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }} data-testid="mcp-clients-body">
      <div className="wka-h">
        <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
          MCP 클라이언트 (${snapshot.clients.length}) · 갱신 ${formatIsoTime(snapshot.generatedAt)}
        </span>
        <button
          type="button"
          className="btn-ghost btn-compact"
          data-testid="mcp-clients-refresh-btn"
          disabled=${props.refreshing}
          onClick=${props.onRefresh}
        >
          ${props.refreshing ? '새로고침 중…' : '새로고침'}
        </button>
      </div>
      ${props.refreshError !== null && html`
        <div className="ap-error" role="status" data-testid="mcp-clients-refresh-error">
          MCP 클라이언트 새로고침 실패: ${props.refreshError}
        </div>
      `}
      ${snapshot.readFailures.length > 0 && html`
        <div className="ap-error" role="alert" data-testid="mcp-clients-read-failures">
          일부 클라이언트 소스를 읽지 못했습니다: ${snapshot.readFailures.join('; ')}
        </div>
      `}
      ${orderedClients.length === 0
        ? html`<div className="wka-card dtable-absent" data-testid="mcp-clients-empty">연결된 MCP 클라이언트가 없습니다.</div>`
        : html`
            <div className="dtable-scroll ap-scroll-shadow" style=${{ maxHeight: '400px' }}>
              <table className="dtable" aria-label="MCP 클라이언트 목록" data-testid="mcp-clients-table">
                <thead>
                  <tr>
                    <th scope="col">
                      <button type="button" className="dtable-sort-btn" onClick=${toggleSort}>
                        <span className="dtable-sort-label">클라이언트</span>
                        <span aria-hidden="true">${sortDir === 'asc' ? '▴' : sortDir === 'desc' ? '▾' : ''}</span>
                      </button>
                    </th>
                    <th scope="col">바인딩 Keeper</th>
                    <th scope="col">상태</th>
                    <th scope="col" className="dtable-num">최근 관측</th>
                  </tr>
                </thead>
                <tbody>
                  ${orderedClients.map((client) => html`
                    <${ToolsTabMcpClientRow} key=${client.id} clientRef=${client} />
                  `)}
                </tbody>
              </table>
            </div>
          `}
    </div>
  `
}

function ToolsTabMcpClientsReader(props: {
  readonly queryRef: PreloadedQuery<ToolsTabMcpClientsQuery>
  readonly refreshError: string | null
  readonly refreshing: boolean
  readonly onRefresh: () => void
  readonly onAnswered: (queryRef: PreloadedQuery<ToolsTabMcpClientsQuery>) => void
}) {
  const data = usePreloadedQuery<ToolsTabMcpClientsQuery>(toolsTabMcpClientsQuery, props.queryRef)
  const { onAnswered, queryRef } = props
  useEffect(() => {
    onAnswered(queryRef)
  }, [onAnswered, queryRef])
  return html`
    <${ToolsTabMcpClientsBody}
      snapshotRef=${data.mcpClients}
      refreshError=${props.refreshError}
      refreshing=${props.refreshing}
      onRefresh=${props.onRefresh}
    />
  `
}

function ToolsMcpClientsLoadingFallback() {
  return html`
    <div className="wka-card dtable-absent" data-testid="mcp-clients-loading">
      불러오는 중…
    </div>
  `
}

type McpClientsRefreshMode = 'manual' | 'observer'

function ToolsMcpClientsSection(props: {
  readonly refreshHandleRef: MutableRefObject<((mode?: McpClientsRefreshMode) => void) | null>
}) {
  const epoch = sessionEpoch.value
  const env = getRelayEnvironment()

  const [refreshState, setRefreshState] = useState<{
    readonly env: Environment
    readonly refreshing: boolean
    readonly error: string | null
  }>(() => ({ env, refreshing: false, error: null }))
  const [boundaryState, setBoundaryState] = useState<{
    readonly env: Environment
    readonly failed: boolean
  }>(() => ({ env, failed: false }))
  const [boundaryVersion, setBoundaryVersion] = useState(0)
  const [activeQuery, setActiveQuery] = useState<{
    readonly env: Environment
    readonly ref: PreloadedQuery<ToolsTabMcpClientsQuery>
  } | null>(() => {
    const existing = preloadedMcpClientsByEnvironment.get(env)
    return existing && !existing.isDisposed ? { env, ref: existing } : null
  })

  const mountedRef = useRef(true)
  const refreshSubRef = useRef<{ unsubscribe: () => void } | null>(null)
  const refreshingRef = useRef(false)
  // The read that has answered or failed. While the current read differs from
  // it, that read is still in flight. This section mounts when its sub-tab is
  // opened, often after the preload has answered, so the answer is reported
  // before the mount effect below runs.
  const settledQueryRef = useRef<PreloadedQuery<ToolsTabMcpClientsQuery> | null>(null)
  const pendingRefreshRef = useRef(false)
  const boundaryFailedRef = useRef(false)
  const currentQueryRef = useRef<PreloadedQuery<ToolsTabMcpClientsQuery> | null>(
    activeQuery?.ref ?? null,
  )

  const effectiveRefreshing = refreshState.env === env ? refreshState.refreshing : false
  const effectiveRefreshError = refreshState.env === env ? refreshState.error : null
  const effectiveBoundaryFailed = boundaryState.env === env ? boundaryState.failed : false
  boundaryFailedRef.current = effectiveBoundaryFailed

  const effectiveQueryRef: PreloadedQuery<ToolsTabMcpClientsQuery> | null = (() => {
    if (activeQuery && activeQuery.env === env && !activeQuery.ref.isDisposed) {
      return activeQuery.ref
    }
    const existing = preloadedMcpClientsByEnvironment.get(env)
    return existing && !existing.isDisposed ? existing : null
  })()

  useEffect(() => {
    mountedRef.current = true
    refreshingRef.current = false
    pendingRefreshRef.current = false
    boundaryFailedRef.current = false
    setRefreshState({ env, refreshing: false, error: null })
    setBoundaryState({ env, failed: false })
    const existing = preloadedMcpClientsByEnvironment.get(env)
    const ref = existing && !existing.isDisposed
      ? existing
      : preloadToolsTabMcpClients(env)
    currentQueryRef.current = ref
    setActiveQuery({ env, ref })
    return () => {
      mountedRef.current = false
      refreshingRef.current = false
      pendingRefreshRef.current = false
      refreshSubRef.current?.unsubscribe()
      refreshSubRef.current = null
      const cached = preloadedMcpClientsByEnvironment.get(env)
      if (cached) {
        preloadedMcpClientsByEnvironment.delete(env)
        if (!cached.isDisposed) {
          cached.dispose()
        }
      }
      const current = currentQueryRef.current
      currentQueryRef.current = null
      if (current && !current.isDisposed) {
        current.dispose()
      }
    }
  }, [env])

  const startRefreshFetch = useCallback((targetEnv: Environment) => {
    refreshSubRef.current?.unsubscribe()
    refreshSubRef.current = null
    const startEpoch = currentSessionEpoch()
    refreshingRef.current = true
    setRefreshState({ env: targetEnv, refreshing: true, error: null })

    const settle = (errorReason: string | null) => {
      refreshSubRef.current = null
      refreshingRef.current = false
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (pendingRefreshRef.current) {
        pendingRefreshRef.current = false
        // Defer past Relay's synchronous complete/error -> finally() requestCache cleanup
        // so the follow-up fetchQuery starts a brand-new network request instead of
        // replaying the just-settled cachedRequest.
        queueMicrotask(() => {
          if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
          startRefreshFetch(getRelayEnvironment())
        })
        return
      }
      setRefreshState({ env: targetEnv, refreshing: false, error: errorReason })
    }

    const observable = fetchQuery<ToolsTabMcpClientsQuery>(
      targetEnv,
      toolsTabMcpClientsQuery,
      {},
      {
        fetchPolicy: 'network-only',
        networkCacheConfig: {
          force: true,
          metadata: { timeoutMs: DEFAULT_GET_TIMEOUT_MS },
        },
      },
    )
    refreshSubRef.current = observable.subscribe({
      error: (err: unknown) => {
        const reason = err instanceof Error && err.message.trim().length > 0
          ? err.message
          : 'MCP 클라이언트 조회 실패'
        settle(reason)
      },
      complete: () => {
        settle(null)
      },
    })
  }, [])

  const handleRefresh = useCallback((mode: McpClientsRefreshMode = 'manual') => {
    const targetEnv = getRelayEnvironment()

    if (boundaryFailedRef.current || currentQueryRef.current === null || currentQueryRef.current.isDisposed) {
      pendingRefreshRef.current = false
      refreshingRef.current = false
      boundaryFailedRef.current = false
      setRefreshState({ env: targetEnv, refreshing: false, error: null })
      setBoundaryState({ env: targetEnv, failed: false })
      const nextRef = preloadToolsTabMcpClients(targetEnv, { force: true })
      currentQueryRef.current = nextRef
      setActiveQuery({ env: targetEnv, ref: nextRef })
      setBoundaryVersion((v) => v + 1)
      return
    }

    if (currentQueryRef.current !== settledQueryRef.current) {
      pendingRefreshRef.current = true
      return
    }

    if (refreshingRef.current) {
      if (mode === 'observer') {
        pendingRefreshRef.current = true
        return
      }
      pendingRefreshRef.current = false
    }

    startRefreshFetch(targetEnv)
  }, [startRefreshFetch])

  const handleBoundaryError = useCallback(() => {
    settledQueryRef.current = currentQueryRef.current
    boundaryFailedRef.current = true
    if (pendingRefreshRef.current) {
      pendingRefreshRef.current = false
      handleRefresh('observer')
      return
    }
    setBoundaryState({ env, failed: true })
  }, [env, handleRefresh])

  const handleAnswered = useCallback((answered: PreloadedQuery<ToolsTabMcpClientsQuery>) => {
    const firstAnswer = settledQueryRef.current !== answered
    settledQueryRef.current = answered
    boundaryFailedRef.current = false
    setBoundaryState((prev) => (prev.env === env && !prev.failed ? prev : { env, failed: false }))
    if (firstAnswer && pendingRefreshRef.current) {
      pendingRefreshRef.current = false
      handleRefresh('observer')
    }
  }, [env, handleRefresh])

  useEffect(() => {
    props.refreshHandleRef.current = handleRefresh
    return () => {
      if (props.refreshHandleRef.current === handleRefresh) {
        props.refreshHandleRef.current = null
      }
    }
  }, [handleRefresh, props.refreshHandleRef])

  const handleManualRefresh = useCallback(() => {
    handleRefresh('manual')
  }, [handleRefresh])

  return html`
    <${RelayEnvironmentProvider} environment=${env}>
      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
        ${effectiveBoundaryFailed && html`
          <div style=${{ display: 'flex', justifyContent: 'flex-end' }}>
            <button
              type="button"
              className="btn-ghost btn-compact"
              data-testid="mcp-clients-retry-btn"
              onClick=${handleManualRefresh}
            >
              다시 시도
            </button>
          </div>
        `}
        <${ToolsMcpClientsErrorBoundary}
          key=${`${epoch}:${boundaryVersion}`}
          onError=${handleBoundaryError}
        >
          <${Suspense} fallback=${html`<${ToolsMcpClientsLoadingFallback} />`}>
            ${effectiveQueryRef !== null
              ? html`
                  <${ToolsTabMcpClientsReader}
                    queryRef=${effectiveQueryRef}
                    refreshError=${effectiveRefreshError}
                    refreshing=${effectiveRefreshing}
                    onRefresh=${handleManualRefresh}
                    onAnswered=${handleAnswered}
                  />
                `
              : html`<${ToolsMcpClientsLoadingFallback} />`}
          <//>
        <//>
      </div>
    <//>
  `
}

const fetchGateConnectors = (signal: AbortSignal) =>
  apiGet<GateConnectorsResponse>('/api/v1/gate/connectors', { signal, decode: parseGateConnectorsResponse })

type OAuthTarget = { readonly keeper: string; readonly epoch: number }

interface SkillSummaryItem {
  readonly identity: { readonly source_id: string; readonly package_id: string; readonly name: string }
  readonly content_revision: string
  readonly description: string
  readonly body_bytes: number
}

interface SkillsApiPayload {
  readonly state: string
  readonly snapshot?: {
    readonly snapshot_revision: string
    readonly skills: readonly SkillSummaryItem[]
    readonly rejections?: readonly unknown[]
  }
}

interface KeeperOAuthProviderRow {
  readonly provider: string
  readonly provider_label?: string
  readonly attached?: boolean
  readonly tools?: readonly string[]
  readonly enabled?: boolean
  readonly switch_problem?: string
  readonly problem?: string
  readonly callback?: {
    readonly kind?: string
    readonly url?: string
    readonly problem?: string
  }
}

const TOOL_SERIES_SPECS: readonly UPlotSeriesSpec[] = [
  { label: '도구 호출 수', colorToken: '--info-fg', width: 2, fillAlpha: 0.14 },
  { label: '실패 수', colorToken: '--err-fg', width: 2, fillAlpha: 0.1 },
]

interface ToolUsageAggregate {
  calls: number
  successCount: number
  hasSuccessCount: boolean
  failureCount: number
  deferredCount: number
  hasDeferredCount: boolean
  p95Ms: number | null
}

function addToolUsageEntry(map: Map<string, ToolUsageAggregate>, key: string, entry: Record<string, unknown>): void {
  const calls = typeof entry.call_count === 'number' && Number.isFinite(entry.call_count)
    ? entry.call_count
    : typeof entry.calls === 'number' && Number.isFinite(entry.calls)
      ? entry.calls
      : 0
  const hasSuccessCount = typeof entry.success_count === 'number' && Number.isFinite(entry.success_count)
  const successCount = hasSuccessCount ? (entry.success_count as number) : 0
  const failureCount = typeof entry.failure_count === 'number' && Number.isFinite(entry.failure_count)
    ? entry.failure_count
    : 0
  const hasDeferredCount = typeof entry.deferred_count === 'number' && Number.isFinite(entry.deferred_count)
  const deferredCount = hasDeferredCount ? (entry.deferred_count as number) : 0
  const p95Ms = typeof entry.p95_ms === 'number' && Number.isFinite(entry.p95_ms) && calls > 0
    ? entry.p95_ms
    : null
  const existing = map.get(key)
  if (existing) {
    existing.calls += calls
    existing.successCount += successCount
    existing.hasSuccessCount = existing.hasSuccessCount && hasSuccessCount
    existing.failureCount += failureCount
    existing.deferredCount += deferredCount
    existing.hasDeferredCount = existing.hasDeferredCount && hasDeferredCount
    if (p95Ms !== null) {
      existing.p95Ms = existing.p95Ms === null ? p95Ms : Math.max(existing.p95Ms, p95Ms)
    }
  } else {
    map.set(key, {
      calls,
      successCount,
      hasSuccessCount,
      failureCount,
      deferredCount,
      hasDeferredCount,
      p95Ms,
    })
  }
}

function buildUsageMap(toolUsage: unknown): Map<string, ToolUsageAggregate> {
  const map = new Map<string, ToolUsageAggregate>()
  if (!toolUsage || typeof toolUsage !== 'object' || Array.isArray(toolUsage)) return map
  const rec = toolUsage as Record<string, unknown>
  const rows = Array.isArray(rec.by_tool)
    ? rec.by_tool
    : Array.isArray(rec.top_20)
      ? rec.top_20
      : []
  for (const raw of rows) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) continue
    const entry = raw as Record<string, unknown>
    const internalName = typeof entry.name === 'string' && entry.name.trim() ? entry.name.trim() : null
    if (internalName) addToolUsageEntry(map, internalName, entry)
    if (Array.isArray(entry.public_names)) {
      for (const pub of entry.public_names) {
        if (typeof pub === 'string' && pub.trim() && pub.trim() !== internalName) {
          addToolUsageEntry(map, pub.trim(), entry)
        }
      }
    }
  }
  return map
}

export function decodeToolsCatalogPayload(raw: unknown): {
  readonly rows: readonly DashboardToolRow[]
  readonly isWarming: boolean
} {
  if (!raw || typeof raw !== 'object') return { rows: [], isWarming: false }
  const rec = raw as Record<string, unknown>
  const isWarming = rec.is_warming === true
  const inventory = rec.tool_inventory && typeof rec.tool_inventory === 'object' && !Array.isArray(rec.tool_inventory)
    ? (rec.tool_inventory as Record<string, unknown>)
    : null
  const list = inventory && Array.isArray(inventory.tools)
    ? inventory.tools
    : Array.isArray(rec.tools)
      ? rec.tools
      : Array.isArray(rec.entries)
        ? rec.entries
        : Array.isArray(raw)
          ? raw
          : []
  const usageMap = buildUsageMap(rec.tool_usage)
  const rows = list
    .filter((item): item is Record<string, unknown> => typeof item === 'object' && item !== null)
    .map((item) => {
      const name = typeof item.name === 'string' ? item.name : String(item.tool ?? 'unknown')
      const joined = usageMap.get(name)
      const inlineCalls = typeof item.calls === 'number'
        ? item.calls
        : typeof item.call_count === 'number'
          ? item.call_count
          : null
      const calls = inlineCalls ?? (joined ? joined.calls : null)
      const failureCount = typeof item.failure_count === 'number'
        ? item.failure_count
        : (joined ? joined.failureCount : 0)
      const hasInlineDeferred = typeof item.deferred_count === 'number' && Number.isFinite(item.deferred_count)
      const deferredCount = hasInlineDeferred
        ? (item.deferred_count as number)
        : (joined ? joined.deferredCount : 0)
      const hasInlineSuccess = typeof item.success_count === 'number' && Number.isFinite(item.success_count)
      const successCount = hasInlineSuccess
        ? (item.success_count as number)
        : (joined ? joined.successCount : 0)
      const hasDeferred = hasInlineDeferred || Boolean(joined?.hasDeferredCount)
      const hasSuccess = hasInlineSuccess || Boolean(joined?.hasSuccessCount)
      const inlineFailureRate = typeof item.failure_rate === 'number'
        ? item.failure_rate
        : typeof item.failure_rate_pct === 'number'
          ? item.failure_rate_pct
          : null
      const settledCalls = hasDeferred && calls !== null
        ? Math.max(0, calls - deferredCount)
        : hasSuccess
          ? successCount + failureCount
          : calls !== null
            ? Math.max(0, calls - deferredCount)
            : 0
      const failureRate = inlineFailureRate
        ?? ((joined || inlineCalls !== null) && settledCalls > 0 ? (failureCount / settledCalls) * 100 : null)
      const p95Ms = typeof item.p95_ms === 'number'
        ? item.p95_ms
        : (joined ? joined.p95Ms : null)
      return {
        name,
        description: typeof item.description === 'string' ? item.description : null,
        calls,
        failure_count: failureCount,
        deferred_count: deferredCount,
        failure_rate: failureRate,
        p95_ms: p95Ms,
        domain: typeof item.domain === 'string' ? item.domain : undefined,
        family: typeof item.family === 'string'
          ? item.family
          : typeof item.category === 'string'
            ? item.category
            : undefined,
      }
    })
  return { rows, isWarming }
}

export function ToolsTab({ onInspect }: WorkspaceViewProps) {
  const win = timeWindow.value
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canAdminTools = canAccessAdmin(session)
  const sseInstanceId = canReadMember ? observerSseInstanceId.value : null
  const epoch = sessionEpoch.value
  const openConnectors = currentRoute.value.query.section === 'connectors'
  const [section, setSection] = useState<ToolsSubSection>(openConnectors ? 'connectors' : 'catalog')
  const connectorRouteWasOpen = useRef(openConnectors)
  useEffect(() => {
    if (connectorRouteWasOpen.current === openConnectors) return
    connectorRouteWasOpen.current = openConnectors
    setSection(openConnectors ? 'connectors' : 'catalog')
  }, [openConnectors])
  const [search, setSearch] = useState('')
  const [liveSeries, setLiveSeries] = useState<ToolMetricsSeriesPayload | null>(null)
  const [streamLive, setStreamLive] = useState(false)
  const [streamDecodeError, setStreamDecodeError] = useState<string | null>(null)
  const [banner, setBanner] = useState<{ kind: 'err'; text: string } | null>(null)

  // Skills editor state
  const skillsSplitRef = useRef<HTMLDivElement>(null)
  const { size: skillsListWidth, setSize: setSkillsListWidth } = useSplitSize({
    id: 'runtime-skills',
    defaultSize: 320,
    min: 240,
    max: 520,
  })
  const [selectedSkill, setSelectedSkill] = useState<SkillSummaryItem | null>(null)
  const [skillSource, setSkillSource] = useState('')
  const [skillReading, setSkillReading] = useState(true)
  const [skillAccess, setSkillAccess] = useState<'read_only' | 'read_write'>('read_only')
  const [skillPreviewNote, setSkillPreviewNote] = useState<string | null>(null)
  const [skillBusy, setSkillBusy] = useState(false)

  // Connector bind form state
  const [bindTarget, setBindTarget] = useState<BindForm | null>(null)
  const [bindSubmitting, setBindSubmitting] = useState(false)
  const bindingRequest = useRef<BindForm | null>(null)
  const bindEpoch = useRef(epoch)
  const activeBind = section === 'connectors' && canAdminTools && bindEpoch.current === epoch ? bindTarget : null

  // Keeper OAuth state (real keeper selector + auto popup/poll + GitHub device flow + client app drawer)
  const [keeperOptions, setKeeperOptions] = useState<readonly string[]>([])
  const [oauthKeeper, setOauthKeeper] = useState('')
  const [oauthProviders, setOauthProviders] = useState<readonly KeeperOAuthProviderRow[]>([])
  const [oauthCallbackUrl, setOauthCallbackUrl] = useState<string | null>(null)
  const [oauthLoading, setOauthLoading] = useState(false)
  const [activeOAuthFlow, setActiveOAuthFlow] = useState<ActiveKeeperOAuthFlow | null>(null)
  const [clientDrawer, setClientDrawer] = useState<{
    readonly provider: string
    readonly providerLabel: string
    readonly clientId: string
    readonly clientSecret: string
    readonly scopes: string
    readonly callbackUrl: string | null
    readonly callbackProblem: string | null
  } | null>(null)
  const [clientBusy, setClientBusy] = useState(false)
  const oauthFlowRef = useRef<KeeperOAuthFlowHandle | null>(null)

  const selectedOAuthTarget = useRef<OAuthTarget | null>(null)
  const oauthRead = useRef<AbortController | null>(null)
  const skillReadRef = useRef<AbortController | null>(null)
  const mcpClientsRefreshRef = useRef<((mode?: McpClientsRefreshMode) => void) | null>(null)
  const mountedRef = useRef(true)
  const selectedSkillKeyRef = useRef('')

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      skillReadRef.current?.abort()
    }
  }, [])

  const isCurrentOAuthTarget = (target: OAuthTarget | null) =>
    target !== null && target === selectedOAuthTarget.current && target.epoch === sessionEpoch.peek()

  const selectOAuthKeeper = (name: string) => {
    const keeper = name.trim()
    const previous = selectedOAuthTarget.current
    if (!previous || previous.keeper !== keeper || previous.epoch !== epoch) {
      selectedOAuthTarget.current = { keeper, epoch }
      oauthFlowRef.current?.cancel()
      oauthRead.current?.abort()
      setActiveOAuthFlow(null)
      setClientDrawer(null)
      setClientBusy(false)
      setOauthProviders([])
      setOauthCallbackUrl(null)
      setOauthLoading(false)
      setBanner(null)
    }
    setOauthKeeper(name)
  }

  useEffect(() => {
    selectOAuthKeeper('')
    setKeeperOptions([])
    return () => {
      selectedOAuthTarget.current = null
      oauthFlowRef.current?.cancel()
      oauthRead.current?.abort()
    }
  }, [epoch])

  useEffect(() => {
    if (canAdminTools) return
    skillReadRef.current?.abort()
    oauthFlowRef.current?.cancel()
    setSelectedSkill(null)
    setSkillSource('')
    setSkillPreviewNote(null)
    setSkillBusy(false)
    setActiveOAuthFlow(null)
    setClientDrawer(null)
    setClientBusy(false)
  }, [canAdminTools])

  useEffect(() => {
    if (canAdminTools && bindEpoch.current === epoch) return
    bindEpoch.current = epoch
    bindingRequest.current = null
    setBindSubmitting(false)
    setBindTarget(null)
  }, [canAdminTools, epoch])

  const sinceHours = win === '24h' ? 24 : win === '7d' ? 168 : 720
  const bucket = win === '24h' ? 'hour' : 'day'
  const seriesKey = `runtime:tools-series:${win}`

  const seriesObs = resourceCache.observe<ToolMetricsSeriesPayload>(seriesKey).value
  const toolsObs = resourceCache.observe<unknown>('runtime:dashboard-tools').value
  const skillsObs = resourceCache.observe<SkillsApiPayload>('runtime:skills').value
  const connectorsObs = resourceCache.observe<GateConnectorsResponse>('runtime:gate-connectors').value

  const utcOffsetMin = localUtcOffsetMin()

  const loadSeriesSnapshot = (reason: 'mount' | 'sse' | 'manual' = 'mount') => {
    if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(null)
    return resourceCache.fetch<ToolMetricsSeriesPayload>(
      seriesKey,
      (signal) => apiGet<ToolMetricsSeriesPayload>(
        `/api/v1/tool-metrics/series?since_hours=${sinceHours}&bucket=${bucket}&utc_offset_min=${utcOffsetMin}`,
        { signal, decode: decodeToolMetricsSeriesPayload },
      ),
      { ttlMs: 15_000, topics: ['tool_metrics', 'tools'], reason },
    )
  }

  const loadSubSection = (targetSection: ToolsSubSection, reason: 'mount' | 'sse' | 'manual' = 'mount') => {
    const cur = authSession.peek()
    if (!canAccessMemberWorkspace(cur)) return Promise.resolve(null)
    if (targetSection === 'catalog') {
      return resourceCache.fetch<unknown>(
        'runtime:dashboard-tools',
        (signal) => apiGet<unknown>('/api/v1/dashboard/tools', { signal }),
        { ttlMs: 20_000, topics: ['tools', 'tool_metrics', 'skills', 'async_requests'], reason },
      )
    }
    if (targetSection === 'skills') {
      return resourceCache.fetch<SkillsApiPayload>(
        'runtime:skills',
        (signal) => apiGet<SkillsApiPayload>('/api/v1/skills', { signal }),
        { ttlMs: 20_000, topics: ['skills', 'skill_usage', 'skill_activations'], reason },
      )
    }
    if (targetSection === 'connectors') {
      return resourceCache.fetch<GateConnectorsResponse>(
        'runtime:gate-connectors',
        fetchGateConnectors,
        { ttlMs: 15_000, topics: ['connectors', 'gate', 'gate_connector_changed'], reason },
      )
    }
    if (targetSection === 'clients') {
      if (reason === 'sse') {
        mcpClientsRefreshRef.current?.('observer')
      } else if (reason === 'manual') {
        mcpClientsRefreshRef.current?.('manual')
      }
      return Promise.resolve(null)
    }
    return Promise.resolve(null)
  }

  // Snapshot load for tool series across 24h | 7d | 30d
  useEffect(() => {
    setLiveSeries(null)
    if (!canReadMember) return
    void loadSeriesSnapshot('mount')
  }, [win, epoch, canReadMember])

  // Live SSE for 24h tool series once observer x-masc-sse-instance-id is populated (strict 2+1 SSE)
  useEffect(() => {
    setStreamDecodeError(null)
    if (win !== '24h' || !sseInstanceId) {
      setStreamLive(false)
      return
    }
    const handle = acquireViewStream('runtime-tools', (signal) => {
      openViewSseStream(
        `/api/v1/tool-metrics/series/stream?since_hours=24&bucket=hour&utc_offset_min=${utcOffsetMin}`,
        signal,
        (frame) => {
          if (frame.data && typeof frame.data === 'object') {
            const payload = frame.data as Record<string, unknown>
            if (typeof payload.error === 'string' && payload.error.trim().length > 0) {
              setStreamLive(false)
              setBanner({ kind: 'err', text: `도구 지표 스트림 오류: ${payload.error}` })
              return
            }
            if ('buckets' in payload) {
              try {
                const decoded = decodeToolMetricsSeriesPayload(frame.data)
                setLiveSeries(decoded)
                setStreamDecodeError(null)
                setStreamLive(true)
              } catch (error) {
                setStreamDecodeError(error instanceof Error ? error.message : String(error))
              }
            }
          }
        },
        (st) => {
          setStreamLive(st === 'open')
        },
      )
    })
    return () => {
      handle.release()
    }
  }, [win, sseInstanceId, epoch])

  // Observer SSE refresh for warming catalog completion, skills, connectors, and clients
  useEffect(() => {
    const watchedTopics = new Set([
      'tools',
      'tool_metrics',
      'skills',
      'async_requests',
      'skill_usage',
      'skill_activations',
      'gate_connector_changed',
      'gate',
      'connectors',
      'ide_presence',
      'clients',
      'dataset_invalidation',
    ])
    const mcpClientTopics = new Set(['clients', 'ide_presence', 'dataset_invalidation'])
    let timer: ReturnType<typeof setTimeout> | null = null
    let pendingTopics = new Set<string>()
    const refreshActive = (source: 'sse' | 'reconnect' | 'resync', topics?: ReadonlySet<string>) => {
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      const shouldRefreshSubSection =
        section !== 'clients'
        || source !== 'sse'
        || (topics !== undefined && Array.from(topics).some((topic) => mcpClientTopics.has(topic)))
      void Promise.all([
        loadSeriesSnapshot('sse'),
        shouldRefreshSubSection ? loadSubSection(section, 'sse') : Promise.resolve(null),
      ]).then(() => {
        if (mountedRef.current && isEpochCurrent(epoch)) markViewSynced()
      })
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      const matched = extractObserverTopics(frame).filter((topic) => watchedTopics.has(topic))
      if (matched.length > 0) {
        for (const topic of matched) pendingTopics.add(topic)
        if (timer !== null) clearTimeout(timer)
        timer = setTimeout(() => {
          timer = null
          const topics = pendingTopics
          pendingTopics = new Set<string>()
          refreshActive('sse', topics)
        }, 400)
      }
    })
    const unsubReconnect = subscribeObserverReconnect(() => refreshActive('reconnect'))
    const unsubResync = subscribeObserverResync(() => refreshActive('resync'))
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [section, win, epoch])

  // Lazy load active sub-section
  useEffect(() => {
    if (section !== 'oauth') {
      void loadSubSection(section, 'mount')
    } else if (section === 'oauth') {
      if (!canReadMember) return
      let cancelled = false
      void (async () => {
        let targetKeeper = selectedOAuthTarget.current?.keeper ?? ''
        if (keeperOptions.length === 0 || !targetKeeper) {
          const seen = new Set<string>()
          const names: string[] = []
          const addName = (raw: unknown) => {
            if (typeof raw !== 'string') return
            const t = raw.trim()
            if (t && !seen.has(t)) {
              seen.add(t)
              names.push(t)
            }
          }

          // Primary canonical roster endpoint: GET /api/v1/gate/keepers
          if (canReadMember) {
            const gateRes = await apiGet<{ readonly keepers?: readonly { readonly name?: string }[] }>('/api/v1/gate/keepers')
            if (cancelled) return
            if (gateRes.ok && Array.isArray(gateRes.value.keepers)) {
              for (const k of gateRes.value.keepers) addName(k?.name)
            }
          }

          // Configured names can be discovered even when their group is unreadable.
          if (names.length === 0) {
            const configured = await fetchConfiguredKeeperGroups()
            if (cancelled) return
            if (configured.ok) configured.value.configuredKeeperNames.forEach(addName)
          }

          targetKeeper = selectedOAuthTarget.current?.keeper ?? ''
          if (names.length > 0) {
            setKeeperOptions(names)
            if (!targetKeeper || !names.includes(targetKeeper)) {
              targetKeeper = names[0]!
              selectOAuthKeeper(targetKeeper)
            }
          }
        }
        if (!cancelled && targetKeeper) {
          void loadKeeperOAuth(targetKeeper)
        }
      })()
      return () => {
        cancelled = true
      }
    }
    return undefined
  }, [section, epoch, canReadMember])

  const loadKeeperOAuth = async (keeperName: string) => {
    if (!canAccessMemberWorkspace(authSession.peek())) return
    const target = selectedOAuthTarget.current
    if (!target?.keeper || target.keeper !== keeperName.trim() || !isCurrentOAuthTarget(target)) return
    oauthRead.current?.abort()
    const request = new AbortController()
    oauthRead.current = request
    setOauthLoading(true)
    const res = await apiGet<{
      readonly providers?: readonly KeeperOAuthProviderRow[]
      readonly callback?: { readonly url?: string }
    }>(
      `/api/v1/keepers/oauth/attached-tools?keeper=${encodeURIComponent(target.keeper)}`,
      { signal: request.signal },
    )
    if (request.signal.aborted || !isCurrentOAuthTarget(target)) return
    setOauthLoading(false)
    if (res.ok) {
      setOauthProviders(res.value.providers ?? [])
      setOauthCallbackUrl(typeof res.value.callback?.url === 'string' ? res.value.callback.url : null)
    } else {
      setOauthProviders([])
      setBanner({ kind: 'err', text: `OAuth 도구 조회 실패: ${res.error.message}` })
    }
  }

  const activeSeries = !canReadMember
    ? null
    : (win === '24h' && sseInstanceId && liveSeries)
      ? liveSeries
      : (seriesObs.kind === 'value' ? seriesObs.data : null)
  const live = canReadMember && win === '24h' && sseInstanceId !== null && streamLive
  const snapshotError = canReadMember && !activeSeries ? snapshotUnavailableReason(seriesObs) : null
  const seriesSource = !canReadMember ? '○ MEMBER ONLY'
    : live ? '● LIVE SSE (tool-metrics)'
    : snapshotError ? '○ UNAVAILABLE'
    : seriesObs.kind === 'loading' && !activeSeries ? '◐ LOADING'
    : `○ SNAPSHOT (${win})`


  const chartData = useMemo<uPlot.AlignedData>(() => {
    if (!activeSeries) return [[], [], []]
    const buckets = activeSeries.buckets ?? []
    return [
      buckets.map((b) => b.start),
      buckets.map((b) => b.call_count),
      buckets.map((b) => b.failure_count),
    ]
  }, [activeSeries])

  const decodedCatalog = useMemo(
    () => (toolsObs.kind === 'value' ? decodeToolsCatalogPayload(toolsObs.data) : { rows: [] as readonly DashboardToolRow[], isWarming: false }),
    [toolsObs],
  )
  const toolRows = useMemo(() => {
    const all = decodedCatalog.rows
    const q = search.trim().toLowerCase()
    if (!q) return all
    return all.filter((t) => t.name.toLowerCase().includes(q) || (t.description ?? '').toLowerCase().includes(q))
  }, [decodedCatalog, search])

  const toolColumns = useMemo<readonly DataTableColumn<DashboardToolRow>[]>(() => [
    {
      id: 'name',
      header: '도구 이름',
      width: '34%',
      sortable: true,
      sortValue: (r) => r.name,
      cell: (r) => html`<span className="mono" title=${r.name} style=${{ fontSize: 'var(--fs-12)' }}>${r.name}</span>`,
    },
    {
      id: 'desc',
      header: '설명',
      width: '18%',
      cell: (r) => {
        const description = r.description
        return description ? html`
          <button type="button" className="btn-ghost btn-compact" aria-label=${`${r.name} 설명 읽기`} onClick=${() => onInspect({
            title: r.name,
            kind: 'tool-description',
            render: () => html`<${MarkdownContent} text=${description} />`,
          })}>설명 읽기</button>
        ` : '없음'
      },
    },
    {
      id: 'calls',
      header: '호출 수',
      width: '16%',
      numeric: true,
      sortable: true,
      observed: (r) => toObservedNumber(r.calls, true),
      formatValue: (v) => formatCompactNumber(Number(v)),
    },
    {
      id: 'failRate',
      header: '실패율',
      width: '16%',
      numeric: true,
      sortable: true,
      observed: (r) => toObservedNumber(r.failure_rate, true),
      formatValue: (v) => formatPercent(Number(v)),
    },
    {
      id: 'p95',
      header: 'p95',
      width: '16%',
      numeric: true,
      sortable: true,
      observed: (r) => toObservedNumber(r.p95_ms, true),
      formatValue: (v) => formatMs(Number(v)),
    },
  ], [onInspect])

  const catalogFamilies = useMemo(() => {
    const counts = new Map<string, number>()
    for (const r of decodedCatalog.rows) {
      const key = r.family ?? r.domain ?? '기타'
      counts.set(key, (counts.get(key) ?? 0) + 1)
    }
    return [...counts.entries()].sort((a, b) => b[1] - a[1])
  }, [decodedCatalog.rows])

  // Skills editor handlers
  const skillKey = (s: SkillSummaryItem | null): string =>
    s ? `${s.identity.source_id}:${s.identity.package_id}:${s.identity.name}` : ''
  selectedSkillKeyRef.current = skillKey(selectedSkill)

  const hasAdminToolsAccess = (): boolean => canAccessAdmin(authSession.peek())

  const handleOpenSkill = async (skill: SkillSummaryItem) => {
    if (!hasAdminToolsAccess()) return
    skillReadRef.current?.abort()
    const ctrl = new AbortController()
    skillReadRef.current = ctrl
    const startEpoch = sessionEpoch.peek()
    const targetKey = skillKey(skill)
    setSelectedSkill(skill)
    setSkillReading(true)
    setSkillSource('')
    setSkillPreviewNote(null)
    setSkillBusy(true)
    const res = await apiMutate<{ readonly source_text?: string; readonly access?: 'read_only' | 'read_write' }>(
      'POST',
      '/api/v1/skills/editor/read',
      { reference: { identity: skill.identity, content_revision: skill.content_revision } },
      { signal: ctrl.signal },
    )
    if (!mountedRef.current || ctrl.signal.aborted || sessionEpoch.peek() !== startEpoch || selectedSkillKeyRef.current !== targetKey) return
    setSkillBusy(false)
    if (!res.ok) {
      setBanner({ kind: 'err', text: `SKILL.md 읽기 실패: ${res.error.message}` })
      setSkillSource('')
      return
    }
    setSkillSource(res.value.source_text ?? '')
    setSkillAccess(res.value.access ?? 'read_only')
  }

  const handlePreviewSkill = async () => {
    if (!hasAdminToolsAccess() || !selectedSkill) return
    const startEpoch = sessionEpoch.peek()
    const targetKey = skillKey(selectedSkill)
    setSkillBusy(true)
    const res = await apiMutate<{ readonly preview?: { readonly diagnostics?: readonly string[] } }>(
      'POST',
      '/api/v1/skills/editor/preview',
      {
        reference: { identity: selectedSkill.identity, content_revision: selectedSkill.content_revision },
        source_text: skillSource,
      },
    )
    if (!mountedRef.current || sessionEpoch.peek() !== startEpoch || selectedSkillKeyRef.current !== targetKey) return
    setSkillBusy(false)
    if (!res.ok) {
      setSkillPreviewNote(`검증 오류: ${res.error.message}`)
      return
    }
    const diags = res.value.preview?.diagnostics ?? []
    setSkillPreviewNote(diags.length === 0 ? '검증 통과 (경고 0건)' : `진단: ${diags.join(' · ')}`)
  }

  const handleSaveSkill = async () => {
    if (!hasAdminToolsAccess() || !selectedSkill) return
    const startEpoch = sessionEpoch.peek()
    const savedKey = skillKey(selectedSkill)
    setSkillBusy(true)
    const res = await apiMutate<{ readonly status?: string }>(
      'POST',
      '/api/v1/skills/editor/save',
      {
        reference: { identity: selectedSkill.identity, content_revision: selectedSkill.content_revision },
        source_text: skillSource,
      },
    )
    if (!mountedRef.current || sessionEpoch.peek() !== startEpoch) return
    setSkillBusy(false)
    if (!res.ok) {
      setBanner({
        kind: 'err',
        text: res.error.kind === 'conflict_cas'
          ? '스킬 리비전 충돌 (409) — 스킬 목록을 새로고침 후 다시 편집하세요.'
          : `스킬 저장 실패: ${res.error.message}`,
      })
      return
    }
    setBanner(null)
    pushShellToast(`SKILL.md 저장 완료 (${res.value.status ?? 'saved'}).`, 'success')
    const refreshed = await resourceCache.fetch<SkillsApiPayload>(
      'runtime:skills',
      (signal) => apiGet<SkillsApiPayload>('/api/v1/skills', { signal }),
      { reason: 'manual' },
    )
    if (!mountedRef.current || sessionEpoch.peek() !== startEpoch) return
    if (refreshed.kind === 'value') {
      const updated = refreshed.data.snapshot?.skills?.find((item) => skillKey(item) === savedKey)
      if (updated) {
        setSelectedSkill((cur) => (skillKey(cur) === savedKey ? updated : cur))
      }
    }
  }

  // Gate connector bind / unbind (D4: Admin-only host-affecting mutations)
  const handleConnectorBind = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (bindingRequest.current || !hasAdminToolsAccess() || !bindTarget || !canSubmitBind(bindTarget)) return
    const startEpoch = currentSessionEpoch()
    const target = bindTarget
    bindingRequest.current = target
    setBindSubmitting(true)
    const active = () => mountedRef.current && isEpochCurrent(startEpoch) && bindingRequest.current === target
    try {
      const res = await apiMutate<unknown>(
        'POST',
        `/api/v1/gate/connector/bind?name=${encodeURIComponent(target.connectorId)}`,
        bindRequestBody(target),
      )
      if (!active()) return
      if (!res.ok) {
        setBanner({ kind: 'err', text: `커넥터 바인딩 실패: ${res.error.message}` })
        return
      }
      setBanner(null)
      pushShellToast(`${target.connectorId} 바인딩 완료.`, 'success')
      setBindTarget((draft) => draft === target ? null : draft)
      void resourceCache.fetch<GateConnectorsResponse>(
        'runtime:gate-connectors',
        fetchGateConnectors,
        { reason: 'manual' },
      )
    } finally {
      if (active()) {
        bindingRequest.current = null
        setBindSubmitting(false)
      }
    }
  }

  // The body carries the keeper shown on the row (see unbindRequestBody).
  const handleConnectorUnbind = async (
    connectorId: string,
    label: string,
    body: Record<string, string>,
  ) => {
    if (!hasAdminToolsAccess()) return
    const startEpoch = currentSessionEpoch()
    const res = await apiMutate<unknown>(
      'POST',
      `/api/v1/gate/connector/unbind?name=${encodeURIComponent(connectorId)}`,
      body,
    )
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setBanner({ kind: 'err', text: `바인딩 해제 실패: ${res.error.message}` })
    } else {
      setBanner(null)
      pushShellToast(`${connectorId} ${label} 해제됨.`, 'success')
    }
    void resourceCache.fetch<GateConnectorsResponse>(
      'runtime:gate-connectors',
      fetchGateConnectors,
      { reason: 'manual' },
    )
  }

  // Keeper OAuth actions (synchronous popup + postMessage + attempt-status reads on change + GitHub device SSE)
  const handleOAuthAttach = (providerRow: KeeperOAuthProviderRow) => {
    if (!hasAdminToolsAccess()) return
    const keeper = oauthKeeper.trim()
    if (!keeper) {
      setBanner({ kind: 'err', text: '먼저 대상 Keeper를 선택하세요.' })
      return
    }
    const target = selectedOAuthTarget.current
    if (!target || target.keeper !== keeper || !isCurrentOAuthTarget(target)) return
    oauthFlowRef.current?.cancel()
    setBanner(null)
    const label = providerRow.provider_label ?? providerRow.provider
    const options = {
      keeper,
      providerLabel: label,
      onUpdate: (state: ActiveKeeperOAuthFlow) => {
        if (isCurrentOAuthTarget(target)) setActiveOAuthFlow(state)
      },
      onSettled: (ok: boolean) => {
        if (ok && isCurrentOAuthTarget(target)) void loadKeeperOAuth(keeper)
      },
    }
    oauthFlowRef.current = providerRow.provider === 'github'
      ? startKeeperGithubDeviceFlow(options)
      : startKeeperOAuthPopupFlow({ ...options, provider: providerRow.provider })
  }

  const handleSaveOAuthClient = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!hasAdminToolsAccess() || !clientDrawer || !clientDrawer.clientId.trim()) return
    const target = selectedOAuthTarget.current
    setClientBusy(true)
    const res = await saveKeeperOAuthClient({
      provider: clientDrawer.provider,
      clientId: clientDrawer.clientId,
      clientSecret: clientDrawer.clientSecret,
      scopes: clientDrawer.scopes,
    })
    if (!isCurrentOAuthTarget(target)) return
    setClientBusy(false)
    if (!res.ok) {
      setBanner({ kind: 'err', text: `OAuth 앱 등록 실패: ${res.error.message}` })
      return
    }
    setBanner(null)
    pushShellToast(`${clientDrawer.providerLabel} OAuth 앱이 등록되었습니다. 이제 바로 연결할 수 있습니다.`, 'success')
    setClientDrawer(null)
    if (oauthKeeper.trim()) void loadKeeperOAuth(oauthKeeper)
  }

  const handleOAuthSwitch = async (providerId: string, enabled: boolean) => {
    if (!hasAdminToolsAccess()) return
    const target = selectedOAuthTarget.current
    const res = await apiMutate<unknown>(
      'POST',
      `/api/v1/keepers/${encodeURIComponent(oauthKeeper)}/identity-switch`,
      { provider: providerId, enabled },
    )
    if (!isCurrentOAuthTarget(target)) return
    if (!res.ok) {
      setBanner({ kind: 'err', text: `스위치 전환 실패: ${res.error.message}` })
      return
    }
    void loadKeeperOAuth(oauthKeeper)
  }

  const handleOAuthDisconnect = async (providerId: string) => {
    if (!hasAdminToolsAccess()) return
    const target = selectedOAuthTarget.current
    const res = await disconnectKeeperOAuth(oauthKeeper, providerId)
    if (!isCurrentOAuthTarget(target)) return
    if (!res.ok) {
      setBanner({ kind: 'err', text: `OAuth 연결 해제 실패: ${res.error.message}` })
      return
    }
    setBanner(null)
    pushShellToast(`${oauthKeeper} · ${providerId} 연결이 해제되었습니다.`, 'success')
    void loadKeeperOAuth(oauthKeeper)
  }

  const skillsList = skillsObs.kind === 'value' ? (skillsObs.data.snapshot?.skills ?? []) : []
  const connectorsList = connectorsObs.kind === 'value' ? connectorsObs.data.connectors : []

  return html`
    <div className="ov" data-testid="runtime-tools-tab">
      <header className="ov-head">
        <div>
          <span className="ov-eyebrow">5 RUNTIME · TOOLS, SKILLS & PLUG-INS</span>
          <h1>도구 시계열 · 스킬(SKILL.md) · 커넥터 · OAuth · MCP</h1>
        </div>
        <span
          className="mono"
          data-testid="tools-stream-badge"
          style=${{
            padding: 'var(--sp-0) var(--sp-2)',
            borderRadius: 'var(--radius-pill)',
            fontSize: 'var(--fs-11)',
            border: `1px solid ${live ? 'var(--ok-border)' : 'var(--line-2)'}`,
            background: live ? 'var(--ok-soft)' : 'var(--bg-2)',
            color: live ? 'var(--ok-fg)' : 'var(--fg-2)',
          }}
        >
          ${seriesSource}
        </span>
      </header>

      ${banner && html`
        <div role="alert" className="ap-error">
          ${banner.text}
        </div>
      `}
      ${streamDecodeError && html`
        <div role="alert" className="ap-error">
          실시간 도구 시계열 디코드 오류: ${streamDecodeError}
        </div>
      `}

      <!-- 24h Tool Call & Failure Rate Chart -->
      <${UPlotChart}
        id="runtime-tools-series"
        title="도구 호출 & 실패 시계열"
        subtitle=${activeSeries?.total
          ? html`<span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
              총 ${formatCompactNumber(activeSeries.total.call_count)}회 · 실패 ${activeSeries.total.failure_count} · p95 ${activeSeries.total.p95_ms !== null ? formatMs(activeSeries.total.p95_ms) : '미보고'}
            </span>`
          : undefined}
        data=${chartData}
        series=${TOOL_SERIES_SPECS}
        height=${185}
        syncCrosshair=${true}
        emptyLabel=${!canReadMember ? '워크스페이스 구성원(Admin/Worker)만 도구 호출 시계열을 조회할 수 있습니다.'
          : snapshotError ? `도구 호출 시계열 조회 실패: ${snapshotError}`
          : seriesObs.kind === 'loading' ? '도구 호출 시계열 불러오는 중…'
          : '도구 호출 시계열 데이터 없음'}
      />

      <!-- Plug-in Surface Switcher -->
      <div className="ap-viewseg" role="tablist" aria-label="플러그인 서피스 선택" style=${{ alignSelf: 'flex-start', flexWrap: 'wrap' }}>
        ${([
          ['catalog', 'Tools 카탈로그'],
          ['skills', 'Skills (SKILL.md)'],
          ['connectors', 'Gate 커넥터'],
          ['oauth', 'Keeper OAuth'],
          ['clients', 'MCP 클라이언트'],
        ] as const).map(([id, label]) => html`
          <button
            key=${id}
            type="button"
            role="tab"
            aria-selected=${section === id}
            className=${`ap-viewbtn ${section === id ? 'on' : ''}`}
            onClick=${() => {
              if (id === 'clients' && section !== 'clients' && canReadMember) {
                preloadToolsTabMcpClients(getRelayEnvironment())
              }
              setSection(id)
            }}
          >
            ${label}
          </button>
        `)}
      </div>

      ${section === 'catalog' && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
          <input
            type="search"
            aria-label="도구 검색"
            placeholder="도구 이름 / 설명 검색…"
            value=${search}
            onInput=${(e: SyntheticEvent) => setSearch((e.target as HTMLInputElement).value)}
            style=${{ maxWidth: '320px', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
          />
          ${catalogFamilies.length > 0 && html`
            <details className="ap-disclosure" data-testid="tools-catalog-secondary-details">
              <summary className="ap-disclosure-trigger">
                <span>카탈로그 분류 요약 (총 ${decodedCatalog.rows.length}개 · ${catalogFamilies.length}개 분류)</span>
                <span aria-hidden="true">▸</span>
              </summary>
              <div className="ap-disclosure-body" style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
                ${catalogFamilies.map(([fam, count]) => html`
                  <span key=${fam} className="kp-pill mono tnum">${fam} (${count})</span>
                `)}
              </div>
            </details>
          `}
          ${toolsObs.kind === 'failed' && html`
            <div className="ap-error" role="alert">도구 카탈로그 조회 실패: ${toolsObs.error.message}</div>
          `}
          <${DataTable}
            data=${toolRows}
            columns=${toolColumns}
            getRowId=${(r: DashboardToolRow) => r.name}
            virtualizeThreshold=${30}
            maxHeight=${400}
            caption="도구 카탈로그"
            emptyLabel=${toolsObs.kind === 'failed'
              ? `도구 카탈로그 조회 실패: ${toolsObs.error.message}`
              : toolsObs.kind === 'loading'
                ? '도구 불러오는 중…'
                : decodedCatalog.isWarming
                  ? '도구 카탈로그 준비 중…'
                  : '등록된 도구가 없습니다.'}
          />
        </div>
      `}

      ${section !== 'catalog' && !canReadMember && html`
        <div className="wka-card" data-testid="tools-section-mode-notice" role="status" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          워크스페이스 구성원(Admin/Worker)만 플러그인 탭(Skills · Gate 커넥터 · Keeper OAuth · MCP 클라이언트)을 조회할 수 있습니다.
        </div>
      `}

      ${section === 'skills' && canReadMember && html`
        <div
          ref=${skillsSplitRef}
          className="rt-skills-split"
          style=${{ '--skills-list-w': `${skillsListWidth}px` } as Record<string, string>}
        >
          <div className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
            <div className="wka-h">
              <h3>스킬 목록 (${skillsList.length})</h3>
              <${RefreshButton}
                onRefresh=${() => resourceCache.fetch<SkillsApiPayload>(
                  'runtime:skills',
                  (signal) => apiGet<SkillsApiPayload>('/api/v1/skills', { signal }),
                  { reason: 'manual' },
                )}
              />
            </div>
            ${skillsObs.kind === 'failed'
              ? html`<div className="ap-error" role="alert">스킬 목록 조회 실패: ${skillsObs.error.message}</div>`
              : skillsList.length === 0
                ? html`<div className="dtable-absent">${skillsObs.kind === 'loading' ? '스킬 불러오는 중…' : '발행된 스킬이 없습니다.'}</div>`
                : skillsList.map((s) => html`
                  <button
                    key=${`${s.identity.source_id}:${s.identity.package_id}:${s.identity.name}`}
                    type="button"
                    className="btn-ghost"
                    disabled=${!canAdminTools}
                    style=${{
                      justifyContent: 'space-between',
                      textAlign: 'left',
                      background: skillKey(selectedSkill) === skillKey(s) ? 'var(--bg-4)' : undefined,
                      minWidth: 0,
                    }}
                    onClick=${() => void handleOpenSkill(s)}
                  >
                    <span className="mono" title=${s.identity.name} style=${{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', minWidth: 0 }}>${s.identity.name}</span>
                    <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', flexShrink: 0 }}>${s.body_bytes}B</span>
                  </button>
                `)}
          </div>

          <${SplitHandle}
            id="runtime-skills"
            orientation="vertical"
            value=${skillsListWidth}
            defaultSize=${320}
            min=${240}
            max=${520}
            cssVar="--skills-list-w"
            targetRef=${skillsSplitRef}
            onChange=${setSkillsListWidth}
            label="스킬 목록 너비 조절"
          />

          <div className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
            <div className="wka-h">
              <h3>${selectedSkill ? `SKILL.md · ${selectedSkill.identity.name}` : 'SKILL.md 뷰어 / 편집기'}</h3>
              ${canAdminTools && selectedSkill && html`
                <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
                  <button type="button" className="btn-ghost" aria-pressed=${!skillReading} onClick=${() => setSkillReading(value => !value)}>
                    ${skillReading ? '원문' : '읽기'}
                  </button>
                  <button type="button" className="btn-ghost" disabled=${skillBusy} onClick=${handlePreviewSkill}>미리보기 검증</button>
                  <button type="button" className="btn-primary" disabled=${skillBusy || skillAccess !== 'read_write'} onClick=${handleSaveSkill}>저장</button>
                </div>
              `}
            </div>
            ${!canAdminTools
              ? html`<div className="dtable-absent" data-testid="tools-skills-admin-locked" role="status">SKILL.md 본문 조회 및 편집은 관리자 전용입니다.</div>`
              : html`
                  ${skillPreviewNote && html`<div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--info-fg)' }}>${skillPreviewNote}</div>`}
                  ${selectedSkill
                    ? skillReading
                      ? html`<${MarkdownContent} text=${skillSource} document />`
                      : html`
                        <textarea
                          rows=${14}
                          readOnly=${skillAccess !== 'read_write'}
                          value=${skillSource}
                          onInput=${(e: SyntheticEvent) => setSkillSource((e.target as HTMLTextAreaElement).value)}
                          className="mono"
                          style=${{ width: '100%', padding: 'var(--sp-2)', fontSize: 'var(--fs-12)', background: 'var(--bg-0)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)' }}
                        />
                      `
                    : html`<div className="dtable-absent">왼쪽에서 스킬을 선택하면 SKILL.md 본문을 불러옵니다.</div>`}
                `}
          </div>
        </div>
      `}

      ${section === 'connectors' && canReadMember && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)' }}>
          ${activeBind && html`
            <${ConnectorBindForm}
              form=${activeBind}
              epoch=${epoch}
              submitting=${bindSubmitting}
              onChange=${setBindTarget}
              onSubmit=${handleConnectorBind}
              onCancel=${() => setBindTarget(null)}
            />
          `}

          ${connectorsObs.kind === 'failed'
            ? html`<div className="ap-error" role="alert">Gate 커넥터 조회 실패: ${connectorsObs.error.message}</div>`
            : connectorsList.length === 0
              ? html`<div className="wka-card dtable-absent">${connectorsObs.kind === 'loading' ? '커넥터 불러오는 중…' : '등록된 Gate 커넥터가 없습니다.'}</div>`
              : html`
                <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(300px, 1fr))', gap: 'var(--sp-3)' }}>
                  ${connectorsList.map((c) => html`
                    <article key=${c.connector_id} className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
                      <div className="wka-h">
                        <h3>${c.display_name} (${c.channel})</h3>
                        <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: c.connected ? 'var(--ok-fg)' : 'var(--warn-fg)' }}>
                          ${c.connected ? 'connected' : c.status}
                        </span>
                      </div>
                      ${c.error && html`<div style=${{ fontSize: 'var(--fs-11)', color: 'var(--err-fg)' }}>${c.error}</div>`}
                      ${c.gateway && html`<${GateConnectorStatus} gateway=${c.gateway} />`}
                      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                        <${ConnectorBindingRows}
                          row=${c}
                          canUnbind=${canAdminTools}
                          onUnbind=${(label: string, body: Record<string, string>) => void handleConnectorUnbind(c.connector_id, label, body)}
                        />
                      </div>
                      ${canAdminTools && html`
                        <button
                          type="button"
                          className="btn-ghost"
                          style=${{ alignSelf: 'flex-start' }}
                          onClick=${() => setBindTarget(emptyBindForm(c))}
                        >
                          ${c.targets !== null ? '+ 채널·서버 바인딩' : '+ 채널 바인딩'}
                        </button>
                      `}
                    </article>
                  `)}
                </div>
              `}
        </div>
      `}

      ${section === 'oauth' && canReadMember && html`
        <div className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)' }}>
          ${!canAdminTools && html`
            <div className="dtable-absent" data-testid="tools-oauth-admin-locked" role="status">
              OAuth 앱 설정·연결·스위치·해제는 관리자 전용입니다. 현재 연결 상태만 조회할 수 있습니다.
            </div>
          `}
          <form
            onSubmit=${(e: SyntheticEvent) => {
              e.preventDefault()
              void loadKeeperOAuth(oauthKeeper)
            }}
            style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center', flexWrap: 'wrap' }}
          >
            <label style=${{ fontSize: 'var(--fs-12)' }}>Keeper:</label>
            ${keeperOptions.length > 0
              ? html`
                  <select
                    aria-label="OAuth 대상 Keeper"
                    value=${oauthKeeper}
                    onChange=${(e: SyntheticEvent) => {
                      const next = (e.target as HTMLSelectElement).value
                      selectOAuthKeeper(next)
                      void loadKeeperOAuth(next)
                    }}
                    style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                  >
                    ${keeperOptions.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
                  </select>
                `
              : html`
                  <input
                    type="text"
                    aria-label="OAuth 대상 Keeper"
                    placeholder="Keeper 이름 입력…"
                    value=${oauthKeeper}
                    onInput=${(e: SyntheticEvent) => selectOAuthKeeper((e.target as HTMLInputElement).value)}
                    style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                  />
                `}
            <button type="submit" className="btn-primary" disabled=${oauthLoading || !oauthKeeper.trim()}>조회</button>
          </form>

          ${activeOAuthFlow && html`
            <div
              data-testid="tools-oauth-active-flow"
              role="status"
              style=${{
                display: 'flex',
                flexDirection: 'column',
                gap: 'var(--sp-2)',
                padding: 'var(--sp-3)',
                borderRadius: 'var(--radius-sm)',
                border: `1px solid ${activeOAuthFlow.phase === 'failed' ? 'var(--err-border)' : activeOAuthFlow.phase === 'completed' ? 'var(--ok-border)' : 'var(--info-border)'}`,
                background: activeOAuthFlow.phase === 'failed' ? 'var(--err-soft)' : activeOAuthFlow.phase === 'completed' ? 'var(--ok-soft)' : 'var(--info-soft)',
              }}
            >
              <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)' }}>
                <strong style=${{ fontSize: 'var(--fs-12)' }}>
                  ${activeOAuthFlow.providerLabel} · ${activeOAuthFlow.phase}
                </strong>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => {
                    oauthFlowRef.current?.cancel()
                    setActiveOAuthFlow(null)
                  }}
                >
                  닫기
                </button>
              </div>
              <div style=${{ fontSize: 'var(--fs-12)' }}>${activeOAuthFlow.message}</div>
              <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                ${activeOAuthFlow.authorizeUrl && html`
                  <a
                    href=${activeOAuthFlow.authorizeUrl}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="btn-primary"
                    data-testid="tools-oauth-authorize-link"
                  >
                    OAuth 인증 페이지 열기 ↗
                  </a>
                `}
                ${activeOAuthFlow.deviceCode && html`
                  <span className="mono" data-testid="tools-oauth-device-code" style=${{ padding: 'var(--sp-1) var(--sp-2)', borderRadius: 'var(--radius-sm)', background: 'var(--brass-soft)', color: 'var(--brass-1)', fontWeight: 700 }}>
                    ${activeOAuthFlow.deviceCode}
                  </span>
                `}
              </div>
            </div>
          `}

          ${clientDrawer && html`
            <form
              data-testid="tools-oauth-client-form"
              onSubmit=${handleSaveOAuthClient}
              style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-3)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--brass-border)', background: 'var(--bg-1)' }}
            >
              <div className="wka-h">
                <strong style=${{ fontSize: 'var(--fs-12)' }}>내 OAuth 앱 등록 · ${clientDrawer.providerLabel}</strong>
                <button type="button" className="btn-ghost" onClick=${() => setClientDrawer(null)}>닫기</button>
              </div>
              ${clientDrawer.callbackUrl && html`
                <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)', overflowWrap: 'anywhere' }}>
                  Callback URL: ${clientDrawer.callbackUrl}
                </div>
              `}
              ${!clientDrawer.callbackUrl && clientDrawer.callbackProblem && html`
                <div className="mono" data-testid="tools-oauth-callback-problem" style=${{ fontSize: 'var(--fs-11)', color: 'var(--err-fg)', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--err-soft)', borderRadius: 'var(--radius-sm)', overflowWrap: 'anywhere' }}>
                  Callback 오류: ${clientDrawer.callbackProblem}
                </div>
              `}
              <input
                type="text"
                aria-label="OAuth Client ID"
                placeholder="Client ID (필수)"
                required
                value=${clientDrawer.clientId}
                onInput=${(e: SyntheticEvent) => {
                  const clientId = (e.target as HTMLInputElement).value
                  setClientDrawer((cur) => (cur ? { ...cur, clientId } : null))
                }}
                className="mono"
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
              />
              <input
                type="password"
                aria-label="OAuth Client Secret"
                placeholder="Client Secret (공개 PKCE 앱이면 비워두세요)"
                value=${clientDrawer.clientSecret}
                onInput=${(e: SyntheticEvent) => {
                  const clientSecret = (e.target as HTMLInputElement).value
                  setClientDrawer((cur) => (cur ? { ...cur, clientSecret } : null))
                }}
                className="mono"
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
              />
              <input
                type="text"
                aria-label="OAuth Scopes"
                placeholder="Scopes (선택, 공백 구분)"
                value=${clientDrawer.scopes}
                onInput=${(e: SyntheticEvent) => {
                  const scopes = (e.target as HTMLInputElement).value
                  setClientDrawer((cur) => (cur ? { ...cur, scopes } : null))
                }}
                className="mono"
                style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
              />
              <div style=${{ display: 'flex', gap: 'var(--sp-2)' }}>
                <button type="submit" className="btn-primary" disabled=${clientBusy}>
                  ${clientBusy ? '저장 중…' : 'OAuth 앱 저장'}
                </button>
              </div>
            </form>
          `}

          ${oauthProviders.length === 0
            ? html`<div className="dtable-absent">${oauthLoading ? '불러오는 중…' : '연결 가능한 OAuth 제공자가 없습니다.'}</div>`
            : oauthProviders.map((p) => html`
                <div key=${p.provider} style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', padding: 'var(--sp-2)', border: '1px solid var(--line-1)', borderRadius: 'var(--radius-sm)', flexWrap: 'wrap' }}>
                  <div>
                    <div style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${p.provider_label ?? p.provider}</div>
                    <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                      ${p.problem
                        ? `오류: ${p.problem}`
                        : p.attached
                          ? `연결됨 · 도구 ${p.tools?.length ?? 0}개 · ${p.switch_problem ? `스위치 오류: ${p.switch_problem}` : (p.enabled === false ? '꺼짐' : '켜짐')}`
                          : '미연결'}
                    </div>
                  </div>
                  ${canAdminTools && html`
                    <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
                      ${p.provider !== 'github' && html`
                        <button
                          type="button"
                          className="btn-ghost"
                          onClick=${() => setClientDrawer({
                            provider: p.provider,
                            providerLabel: p.provider_label ?? p.provider,
                            clientId: '',
                            clientSecret: '',
                            scopes: '',
                            callbackUrl: p.callback?.problem
                              ? null
                              : (p.callback?.url ?? oauthCallbackUrl),
                            callbackProblem: p.callback?.problem ?? null,
                          })}
                        >
                          앱 설정
                        </button>
                      `}
                      ${!p.problem && (!p.attached
                        ? html`<button type="button" className="btn-primary" onClick=${() => handleOAuthAttach(p)}>OAuth 연결</button>`
                        : html`
                            <button type="button" className="btn-ghost" onClick=${() => void handleOAuthSwitch(p.provider, p.enabled === false)}>
                              ${p.enabled === false ? '켜기' : '끄기'}
                            </button>
                            <button type="button" className="btn-ghost" style=${{ color: 'var(--err-fg)' }} onClick=${() => void handleOAuthDisconnect(p.provider)}>
                              연결 해제
                            </button>
                          `)}
                    </div>
                  `}
                </div>
              `)}
        </div>
      `}

      ${section === 'clients' && canReadMember && html`
        <${ToolsMcpClientsSection} refreshHandleRef=${mcpClientsRefreshRef} />
      `}
    </div>
  `
}
