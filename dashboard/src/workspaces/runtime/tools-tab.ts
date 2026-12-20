/**
 * Runtime L1 Tab 4: Tools, Skills & Plug-ins
 *
 * - Live 24h Tool Call & Failure Rate UPlotChart via acquireViewStream('runtime-tools')
 *   on /api/v1/tool-metrics/series/stream (snapshot on 7d | 30d).
 * - Unified Plug-in sub-sections (keeps DOM < 600):
 *   1. Tools Catalog (GraphQL Query.dashboardTools via Relay)
 *   2. Skills (catalog via GraphQL Query.skills; SKILL.md viewer/editor via /api/v1/skills/editor/*)
 *   3. Gate Connectors bind/unbind (/api/v1/gate/connectors*)
 *   4. Keeper OAuth Tools attach/switch/refresh/disconnect (/api/v1/keepers/oauth/*)
 *   5. MCP Clients (GraphQL Query.mcpClients via Relay)
 */

import { html } from '../../lib/html'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { fetchKeeperRosterNamesGql } from '../../api/keeper-roster-names'
import { readFailureMessage } from '../../lib/read-failure'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import {
  Suspense,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type ReactNode,
  type SyntheticEvent,
} from 'react'
import {
  RelayEnvironmentProvider,
  useFragment,
  usePreloadedQuery,
  type PreloadedQuery,
} from 'react-relay'
import { graphql } from 'relay-runtime'
import type { ToolsTabMcpClientsQuery } from '../../__generated__/ToolsTabMcpClientsQuery.graphql'
import type { ToolsTabMcpClients_snapshot$key } from '../../__generated__/ToolsTabMcpClients_snapshot.graphql'
import type { ToolsTabMcpClientRow_client$key } from '../../__generated__/ToolsTabMcpClientRow_client.graphql'
import type {
  ToolsTabSkillsQuery,
  ToolsTabSkillsQuery$data,
} from '../../__generated__/ToolsTabSkillsQuery.graphql'
import type {
  ToolsTabDashboardToolsQuery,
  ToolsTabDashboardToolsQuery$data,
} from '../../__generated__/ToolsTabDashboardToolsQuery.graphql'
import type {
  ToolsTabToolSeriesQuery,
  ToolsTabToolSeriesQuery$data,
} from '../../__generated__/ToolsTabToolSeriesQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { fetchConfiguredKeeperGroups } from '../../api/dashboard-shell-groups'
import { OAuthServiceList, hasOtherAccounts, heldUnderAnyAccount } from '../../components/common/oauth-service-list'
import { emptyOAuthClientFields, OAuthClientForm, OAuthConnectButton, useOAuthFocus, type OAuthClientDraft } from '../../components/common/oauth-client'
import { decodeOAuthClientSetup } from '../../lib/oauth-client-setup'
import { decodeProviderApps, registrationClientNames } from '../../lib/oauth-provider-apps'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { useStoreRead, type UnansweredRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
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
  setKeeperIdentitySwitch,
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
import { ChannelConnectionPill } from '../../components/common/channel-connection'
import { KeeperBadge } from '../../components/keeper-badge'
import { fetchGateConnectorsResponseGql } from '../../api/gate-connectors-read'
import type { GateConnectorsResponse } from '../../api/schemas/gate-connectors'
import { GateConnectorStatus } from './gate-connector-status'
import {
  BIND_BUTTON_LABEL,
  ConnectorBindForm,
  ConnectorBindingRows,
  bindRequestBody,
  bindShapeOf,
  canSubmitBind,
  emptyBindForm,
  type BindForm,
} from './connector-bindings'
import { keeperToolsPath, ROUTE } from '../../routes/paths'
import { SETTINGS_CONNECTORS } from '../../routes/router'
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
  type ToolMetricStat,
  type ToolMetricsSeriesPayload,
  type WorkspaceViewProps,
} from './types'
import { mapRelayAgentStatus } from './runtime-relay'
import { ToolQualityPanel, loadToolQuality } from './tool-quality'
import {
  TOOL_BOUNDARIES,
  ToolBoundaryBadge,
  parseToolBoundary,
  toolBoundaryLabel,
  type ToolBoundary,
} from './tool-boundary-badge'
import {
  MCP_CLIENTS_CHANGE_TOPICS,
  mcpClientsRead,
  preloadToolsTabMcpClients,
  readMcpClientsAfterChange,
} from './mcp-clients-reads'
import { followReads, noticeNamesFor } from '../../core/observer-notice'

type ToolsSubSection = 'catalog' | 'quality' | 'skills' | 'connectors' | 'oauth' | 'clients'

const GATE_CONNECTORS_KEY = 'runtime:gate-connectors'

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
          ? html`<${KeeperBadge} id=${client.keeperName} />`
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
}) {
  const data = usePreloadedQuery<ToolsTabMcpClientsQuery>(toolsTabMcpClientsQuery, props.queryRef)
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

const MCP_CLIENTS_UNNAMED_FAILURE = 'MCP 클라이언트 조회 실패'

function unansweredDetail(read: UnansweredRead): string {
  switch (read.kind) {
    case 'failed':
      return read.error.message
    case 'absent':
    case 'unreported':
      return read.reason ?? MCP_CLIENTS_UNNAMED_FAILURE
  }
}

function ToolsMcpClientsSection() {
  const opening = useStoreRead(mcpClientsRead)
  const readAgain = () => {
    void mcpClientsRead.refresh('manual')
  }
  const frame = (children: ReactNode) => html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
      ${children}
    </div>
  `
  const failure = (reason: string) => html`
    <div style=${{ display: 'flex', justifyContent: 'flex-end' }}>
      <button
        type="button"
        className="btn-ghost btn-compact"
        data-testid="mcp-clients-retry-btn"
        onClick=${readAgain}
      >
        다시 시도
      </button>
    </div>
    <div className="ap-error" role="alert" data-testid="mcp-clients-error">
      MCP 클라이언트 조회 실패: ${reason}
    </div>
  `
  switch (opening.kind) {
    case 'not_permitted':
      return null
    case 'reading':
      return frame(html`<${ToolsMcpClientsLoadingFallback} />`)
    case 'unreadable':
      return frame(failure(unansweredDetail(opening.read)))
    // The query reference reads the Relay store it was prepared on, so the
    // sub-section is given that store.
    case 'readable':
      return html`
        <${RelayEnvironmentProvider} environment=${opening.environment}>
          ${frame(html`
            <${StoreReadBoundary} read=${mcpClientsRead} unnamed=${MCP_CLIENTS_UNNAMED_FAILURE} fallback=${failure}>
              <${Suspense} fallback=${html`<${ToolsMcpClientsLoadingFallback} />`}>
                <${ToolsTabMcpClientsReader}
                  queryRef=${opening.queryRef}
                  refreshError=${opening.refreshError}
                  refreshing=${opening.refreshing}
                  onRefresh=${readAgain}
                />
              <//>
            <//>
          `)}
        <//>
      `
  }
}

const fetchGateConnectors = (signal: AbortSignal) =>
  fetchGateConnectorsResponseGql({ signal })

type OAuthTarget = { readonly keeper: string; readonly epoch: number }
type KeeperRoster = { readonly epoch: number; readonly names: readonly string[] }

// A submitted Keeper stays available when switching away and back. With no
// roster the picker remains a text field so another name can still be entered.
function withSubmittedKeeper(names: readonly string[], keeper: string): readonly string[] {
  return names.length > 0 && keeper && !names.includes(keeper) ? [keeper, ...names] : names
}

interface SkillSummaryItem {
  readonly identity: { readonly source_id: string; readonly package_id: string; readonly name: string }
  readonly content_revision: string
  readonly description: string
  readonly body_bytes: number | null
}

interface SkillsApiPayload {
  readonly state: string
  readonly snapshot?: {
    readonly snapshot_revision: string
    readonly skills: readonly SkillSummaryItem[]
    readonly rejections?: readonly unknown[]
  }
}

const toolsTabSkillsQuery = graphql`
  query ToolsTabSkillsQuery {
    skills {
      __typename
      ... on SkillCatalogReady {
        snapshotRevision
        surfaces {
          __typename
          ... on SkillInstructionSurface {
            reference {
              identity {
                sourceId
                packageId
                name
              }
              contentRevision
            }
            bodyBytes
          }
          ... on SkillUnavailableSurface {
            reference {
              identity {
                sourceId
                packageId
                name
              }
              contentRevision
            }
            error
          }
        }
        rejections {
          sourceId
          packageId
          kind
        }
      }
      ... on SkillCatalogUnready {
        state
      }
    }
  }
`

function mapSkillsCatalogData(
  data: ToolsTabSkillsQuery$data['skills'] | null | undefined,
): Result<SkillsApiPayload, ApiError> {
  if (!data) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_skills_catalog',
      message: 'Query.skills 응답이 비었습니다.',
      retryable: false,
    })
  }
  switch (data.__typename) {
    case 'SkillCatalogReady': {
      if (!Array.isArray(data.surfaces)) {
        return err({
          kind: 'decode',
          status: 200,
          code: 'invalid_skills_catalog',
          message: 'Query.skills: "surfaces" 는 배열이어야 합니다.',
          retryable: false,
        })
      }
      const skills: SkillSummaryItem[] = []
      for (const surface of data.surfaces) {
        switch (surface.__typename) {
          case 'SkillInstructionSurface':
            skills.push({
              identity: {
                source_id: surface.reference.identity.sourceId,
                package_id: surface.reference.identity.packageId,
                name: surface.reference.identity.name,
              },
              content_revision: surface.reference.contentRevision,
              description: '',
              body_bytes: surface.bodyBytes,
            })
            break
          case 'SkillUnavailableSurface':
            skills.push({
              identity: {
                source_id: surface.reference.identity.sourceId,
                package_id: surface.reference.identity.packageId,
                name: surface.reference.identity.name,
              },
              content_revision: surface.reference.contentRevision,
              description: surface.error,
              body_bytes: null,
            })
            break
          default: {
            const _: '%other' = surface.__typename
            return err({
              kind: 'decode',
              status: 200,
              code: 'invalid_skills_catalog',
              message: `알 수 없는 SkillSurface 분기: ${String(_)}`,
              retryable: false,
            })
          }
        }
      }
      return ok({
        state: 'ready',
        snapshot: {
          snapshot_revision: data.snapshotRevision,
          skills,
          rejections: data.rejections,
        },
      })
    }
    case 'SkillCatalogUnready': {
      let state: string
      switch (data.state) {
        case 'INVALID_WORKSPACE':
          state = 'invalid_workspace'
          break
        case 'NOT_REGISTERED':
          state = 'not_registered'
          break
        case 'UNINITIALIZED':
          state = 'uninitialized'
          break
        default: {
          const _: '%future added value' = data.state
          return err({
            kind: 'decode',
            status: 200,
            code: 'invalid_skills_catalog',
            message: `알 수 없는 SkillCatalogUnreadyState 값: ${String(_)}`,
            retryable: false,
          })
        }
      }
      return ok({ state })
    }
    default: {
      const _: '%other' = data.__typename
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_skills_catalog',
        message: `알 수 없는 SkillCatalog 분기: ${String(_)}`,
        retryable: false,
      })
    }
  }
}

async function fetchSkillsCatalog(signal: AbortSignal): Promise<Result<SkillsApiPayload, ApiError>> {
  const res = await fetchRelayQuery<ToolsTabSkillsQuery>(toolsTabSkillsQuery, {}, { signal })
  if (!res.ok) return res
  return mapSkillsCatalogData(res.value.skills)
}

const toolsTabToolSeriesQuery = graphql`
  query ToolsTabToolSeriesQuery(
    $bucket: ToolSeriesWidth!
    $sinceHours: Int
    $utcOffsetMin: Int
  ) {
    toolSeries(
      bucket: $bucket
      sinceHours: $sinceHours
      utcOffsetMin: $utcOffsetMin
    ) {
      generatedAt
      windowSince
      total {
        callCount
        failureCount
        failureClasses {
          dependencyUnavailable
          policyRejection
          runtimeFailure
          workflowRejection
          operatorCancelled
        }
        failureUnclassifiedCount
        deferredCount
        totalMs
        p50Ms
        p95Ms
        maxMs
      }
      buckets {
        start
        callCount
        failureCount
        failureClasses {
          dependencyUnavailable
          policyRejection
          runtimeFailure
          workflowRejection
          operatorCancelled
        }
        failureUnclassifiedCount
        deferredCount
        totalMs
        p50Ms
        p95Ms
        maxMs
      }
      topByTime {
        name
        usage {
          callCount
          failureCount
          failureClasses {
            dependencyUnavailable
            policyRejection
            runtimeFailure
            workflowRejection
            operatorCancelled
          }
          failureUnclassifiedCount
          deferredCount
          totalMs
          p50Ms
          p95Ms
          maxMs
        }
      }
    }
  }
`

type RelayToolsToolStat = ToolsTabToolSeriesQuery$data['toolSeries']['total']

function mapToolsToolStat(s: RelayToolsToolStat): ToolMetricStat {
  return {
    call_count: s.callCount,
    failure_count: s.failureCount,
    failure_classes: {
      dependency_unavailable: s.failureClasses.dependencyUnavailable,
      policy_rejection: s.failureClasses.policyRejection,
      runtime_failure: s.failureClasses.runtimeFailure,
      workflow_rejection: s.failureClasses.workflowRejection,
      operator_cancelled: s.failureClasses.operatorCancelled,
    },
    failure_unclassified_count: s.failureUnclassifiedCount,
    deferred_count: s.deferredCount,
    total_ms: s.totalMs,
    p50_ms: s.p50Ms ?? null,
    p95_ms: s.p95Ms ?? null,
    max_ms: s.maxMs ?? null,
  }
}

function mapToolsToolSeries(
  data: ToolsTabToolSeriesQuery$data['toolSeries'] | null | undefined,
  bucket: 'hour' | 'day',
): Result<ToolMetricsSeriesPayload, ApiError> {
  if (!data || !data.total || !Array.isArray(data.buckets) || !Array.isArray(data.topByTime)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_tool_series',
      message: 'Query.toolSeries: "buckets" 는 배열이어야 합니다.',
      retryable: false,
    })
  }
  return ok({
    generated_at: data.generatedAt,
    window: {
      since: data.windowSince,
      until: data.generatedAt,
      bucket,
      bucket_seconds: bucket === 'hour' ? 3600 : 86_400,
    },
    tool: null,
    total: mapToolsToolStat(data.total),
    buckets: data.buckets.map((b) => ({
      start: b.start,
      ...mapToolsToolStat(b),
    })),
    top_by_time: data.topByTime.map((row) => ({
      name: row.name,
      ...mapToolsToolStat(row.usage),
    })),
  })
}

interface KeeperOAuthProviderRow {
  readonly provider: string
  readonly provider_label?: string
  readonly client_group?: string
  readonly keywords?: readonly string[]
  readonly attached?: boolean
  readonly tools?: readonly string[]
  readonly enabled?: boolean
  readonly switch_problem?: string
  readonly problem?: string
  /** Every account holding a catalog; the row's own fields are default's. */
  readonly accounts?: readonly { readonly account: string; readonly problem?: string }[]
  readonly accounts_problem?: string
  /** Read through decodeProviderApps: the operator apps filed per account. */
  readonly apps?: unknown
  readonly apps_problem?: string
  readonly callback?: {
    readonly kind?: string
    readonly url?: string
    readonly problem?: string
  }
  /** Read through decodeOAuthClientSetup: this row is the server's JSON as sent. */
  readonly client_setup?: unknown
  readonly registration_client_names?: unknown
  readonly mcp_url?: string
}

const TOOL_SERIES_SPECS: readonly UPlotSeriesSpec[] = [
  { label: '도구 호출 수', colorToken: '--info-fg', width: 2, fillAlpha: 0.14 },
  { label: '실패 수', colorToken: '--err-fg', width: 2, fillAlpha: 0.1 },
]

const toolsTabDashboardToolsQuery = graphql`
  query ToolsTabDashboardToolsQuery {
    dashboardTools {
      __typename
      ... on DashboardToolsReady {
        tools {
          name
          description
          domain
          family
          boundary
        }
        usageByTool {
          name
          publicNames
          callCount
          deferredCount
          failureCount
          p95Ms
        }
      }
      ... on DashboardToolsWarming {
        staleReason
      }
    }
  }
`

export interface DashboardToolsCatalog {
  readonly rows: readonly DashboardToolRow[]
  readonly isWarming: boolean
}

const EMPTY_DASHBOARD_TOOLS_CATALOG: DashboardToolsCatalog = {
  rows: [],
  isWarming: false,
}

interface ToolUsageAggregate {
  calls: number
  failureCount: number
  deferredCount: number
  p95Ms: number | null
}

function addDashboardToolUsageEntry(
  map: Map<string, ToolUsageAggregate>,
  key: string,
  calls: number,
  failureCount: number,
  deferredCount: number,
  p95Ms: number | null,
): void {
  const existing = map.get(key)
  if (existing) {
    existing.calls += calls
    existing.failureCount += failureCount
    existing.deferredCount += deferredCount
    if (p95Ms !== null) {
      existing.p95Ms = existing.p95Ms === null ? p95Ms : Math.max(existing.p95Ms, p95Ms)
    }
  } else {
    map.set(key, { calls, failureCount, deferredCount, p95Ms })
  }
}

export function mapDashboardToolsCatalog(
  data: ToolsTabDashboardToolsQuery$data['dashboardTools'] | null | undefined,
): Result<DashboardToolsCatalog, ApiError> {
  if (!data) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_dashboard_tools',
      message: 'Query.dashboardTools 응답이 비어 있습니다.',
      retryable: false,
    })
  }
  switch (data.__typename) {
    case 'DashboardToolsWarming':
      return ok({ rows: [], isWarming: true })
    case 'DashboardToolsReady': {
      if (!Array.isArray(data.tools) || !Array.isArray(data.usageByTool)) {
        return err({
          kind: 'decode',
          status: 200,
          code: 'invalid_dashboard_tools',
          message: 'Query.dashboardTools: tools/usageByTool 는 배열이어야 합니다.',
          retryable: false,
        })
      }
      const usageMap = new Map<string, ToolUsageAggregate>()
      for (const entry of data.usageByTool) {
        if (!entry || typeof entry !== 'object') continue
        const calls = typeof entry.callCount === 'number' && Number.isFinite(entry.callCount)
          ? Math.max(0, entry.callCount)
          : 0
        const failureCount = typeof entry.failureCount === 'number' && Number.isFinite(entry.failureCount)
          ? Math.max(0, entry.failureCount)
          : 0
        const deferredCount = typeof entry.deferredCount === 'number' && Number.isFinite(entry.deferredCount)
          ? Math.max(0, entry.deferredCount)
          : 0
        const p95Ms = typeof entry.p95Ms === 'number' && Number.isFinite(entry.p95Ms) && calls > 0
          ? entry.p95Ms
          : null
        const keys = new Set<string>()
        if (typeof entry.name === 'string' && entry.name.trim()) {
          keys.add(entry.name.trim())
        }
        if (Array.isArray(entry.publicNames)) {
          for (const pub of entry.publicNames) {
            if (typeof pub === 'string' && pub.trim()) {
              keys.add(pub.trim())
            }
          }
        }
        for (const key of keys) {
          addDashboardToolUsageEntry(usageMap, key, calls, failureCount, deferredCount, p95Ms)
        }
      }
      const rows: DashboardToolRow[] = []
      for (const item of data.tools) {
        if (!item || typeof item !== 'object') continue
        const name = typeof item.name === 'string' ? item.name : 'unknown'
        const joined = usageMap.get(name)
        const calls = joined ? joined.calls : null
        const failureCount = joined ? joined.failureCount : 0
        const deferredCount = joined ? joined.deferredCount : 0
        const settledCalls = joined ? Math.max(0, joined.calls - joined.deferredCount) : 0
        const failureRate = joined && settledCalls > 0 ? (joined.failureCount / settledCalls) * 100 : null
        const p95Ms = joined ? joined.p95Ms : null
        let boundary: ToolBoundary
        try {
          boundary = parseToolBoundary(typeof item.boundary === 'string' ? item.boundary : '')
        } catch (error) {
          return err({
            kind: 'decode',
            status: 200,
            code: 'invalid_dashboard_tools',
            message: error instanceof Error ? error.message : '알 수 없는 도구 경계 값입니다.',
            retryable: false,
          })
        }
        rows.push({
          name,
          description: typeof item.description === 'string' && item.description.length > 0 ? item.description : null,
          calls,
          failure_count: failureCount,
          deferred_count: deferredCount,
          failure_rate: failureRate,
          p95_ms: p95Ms,
          domain: typeof item.domain === 'string' && item.domain.length > 0 ? item.domain : undefined,
          family: typeof item.family === 'string' && item.family.length > 0 ? item.family : undefined,
          boundary,
        })
      }
      return ok({ rows, isWarming: false })
    }
    default: {
      const _: '%other' = data.__typename
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_dashboard_tools',
        message: `알 수 없는 DashboardToolsResult 분기: ${String(_)}`,
        retryable: false,
      })
    }
  }
}

async function fetchDashboardToolsCatalog(signal: AbortSignal): Promise<Result<DashboardToolsCatalog, ApiError>> {
  const res = await fetchRelayQuery<ToolsTabDashboardToolsQuery>(toolsTabDashboardToolsQuery, {}, { signal })
  if (!res.ok) return res
  return mapDashboardToolsCatalog(res.value.dashboardTools)
}

export function ToolsTab({ onInspect, route }: WorkspaceViewProps) {
  const win = timeWindow.value
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canAdminTools = canAccessAdmin(session)
  const sseInstanceId = canReadMember ? observerSseInstanceId.value : null
  const epoch = sessionEpoch.value
  const openConnectors = route.query.section === 'connectors'
  const [section, setSection] = useState<ToolsSubSection>(openConnectors ? 'connectors' : 'catalog')
  const viewTabs = useManualTabs(section)
  const connectorRouteWasOpen = useRef(openConnectors)
  useEffect(() => {
    if (connectorRouteWasOpen.current === openConnectors) return
    connectorRouteWasOpen.current = openConnectors
    setSection(openConnectors ? 'connectors' : 'catalog')
  }, [openConnectors])
  const [search, setSearch] = useState('')
  const [boundaryFilter, setBoundaryFilter] = useState<'ALL' | ToolBoundary>('ALL')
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
  // An epoch change can render before the reset effect clears the old roster.
  // An empty selection in the same session must not pick the first name again.
  const [keeperRoster, setKeeperRoster] = useState<KeeperRoster>({ epoch, names: [] })
  const keeperOptions = keeperRoster.epoch === epoch ? keeperRoster.names : []
  const [oauthKeeperInput, setOauthKeeperInput] = useState({ value: '', editing: false })
  const oauthKeeper = oauthKeeperInput.value.trim()
  const [oauthProviders, setOauthProviders] = useState<readonly KeeperOAuthProviderRow[] | null>(null)
  const [oauthCallbackUrl, setOauthCallbackUrl] = useState<string | null>(null)
  const [oauthLoading, setOauthLoading] = useState(false)
  const [oauthReadError, setOauthReadError] = useState<string | null>(null)
  const [activeOAuthFlow, setActiveOAuthFlow] = useState<ActiveKeeperOAuthFlow | null>(null)
  const [clientDrawer, setClientDrawer] = useState<OAuthClientDraft | null>(null)
  const [clientBusy, setClientBusy] = useState(false)
  const oauthFocus = useOAuthFocus(oauthProviders, clientDrawer)
  const oauthFlowRef = useRef<KeeperOAuthFlowHandle | null>(null)

  const selectedOAuthTarget = useRef<OAuthTarget | null>(null)
  const keeperText = useRef<HTMLInputElement>(null)
  const focusPickerOnMount = useRef(false)
  const mountKeeperPicker = useCallback((picker: HTMLSelectElement | null) => {
    if (!picker || !focusPickerOnMount.current) return
    focusPickerOnMount.current = false
    if (document.activeElement === document.body) picker.focus()
  }, [])
  const oauthRead = useRef<AbortController | null>(null)
  const skillReadRef = useRef<AbortController | null>(null)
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

  const setOAuthKeeper = (name: string, editing = false) => {
    const keeper = name.trim()
    const previous = selectedOAuthTarget.current
    const sameSelection = keeper !== '' && previous?.keeper === keeper && previous.epoch === epoch
    if (!sameSelection) {
      // An edited prefix may itself name a different Keeper. Invalidate the
      // previous selection immediately, but wait for submit to select a new one.
      selectedOAuthTarget.current = editing ? null : { keeper, epoch }
      oauthFlowRef.current?.cancel()
      oauthRead.current?.abort()
      setActiveOAuthFlow(null)
      setClientDrawer(null)
      setClientBusy(false)
      setOauthProviders(null)
      setOauthCallbackUrl(null)
      // Clear the cancelled read before loadKeeperOAuth starts the next one.
      setOauthLoading(false)
      setOauthReadError(null)
      setBanner(null)
    }
    setOauthKeeperInput({ value: name, editing: editing && !sameSelection })
  }

  useEffect(() => {
    setOAuthKeeper('')
    setKeeperRoster({ epoch, names: [] })
    focusPickerOnMount.current = false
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
  const toolsObs = resourceCache.observe<DashboardToolsCatalog>('runtime:dashboard-tools').value
  const skillsObs = resourceCache.observe<SkillsApiPayload>('runtime:skills').value
  const connectorsObs = resourceCache.observe<GateConnectorsResponse>(GATE_CONNECTORS_KEY).value

  const utcOffsetMin = localUtcOffsetMin()

  const loadSeriesSnapshot = (reason: 'mount' | 'sse' | 'manual' = 'mount') => {
    if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(null)
    return resourceCache.fetch<ToolMetricsSeriesPayload>(
      seriesKey,
      async (signal) => {
        const res = await fetchRelayQuery<ToolsTabToolSeriesQuery>(
          toolsTabToolSeriesQuery,
          {
            bucket: bucket === 'hour' ? 'HOUR' : 'DAY',
            sinceHours,
            utcOffsetMin,
          },
          { signal },
        )
        if (!res.ok) return res
        return mapToolsToolSeries(res.value.toolSeries, bucket)
      },
      { ttlMs: 15_000, topics: ['tool_metrics', 'tools'], reason },
    )
  }

  const loadSubSection = (targetSection: ToolsSubSection, reason: 'mount' | 'sse' | 'manual' = 'mount') => {
    const cur = authSession.peek()
    if (!canAccessMemberWorkspace(cur)) return Promise.resolve(null)
    if (targetSection === 'catalog') {
      return resourceCache.fetch<DashboardToolsCatalog>(
        'runtime:dashboard-tools',
        fetchDashboardToolsCatalog,
        { ttlMs: 20_000, topics: ['tools', 'tool_metrics', 'skills', 'async_requests'], reason },
      )
    }
    if (targetSection === 'quality') {
      return loadToolQuality(win, reason)
    }
    if (targetSection === 'skills') {
      return resourceCache.fetch<SkillsApiPayload>(
        'runtime:skills',
        fetchSkillsCatalog,
        { ttlMs: 20_000, topics: ['skills', 'skill_usage', 'skill_activations'], reason },
      )
    }
    if (targetSection === 'connectors') {
      return resourceCache.fetch<GateConnectorsResponse>(
        GATE_CONNECTORS_KEY,
        fetchGateConnectors,
        { ttlMs: 15_000, topics: noticeNamesFor(['gate_connectors']), reason },
      )
    }
    if (targetSection === 'clients') {
      // The sub-section reads when it mounts. Here only a change reads.
      return reason === 'sse' ? readMcpClientsAfterChange() : Promise.resolve(null)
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
      'ide_presence',
      'clients',
      'dataset_invalidation',
    ])
    let timer: ReturnType<typeof setTimeout> | null = null
    let pendingTopics = new Set<string>()
    const refreshActive = (source: 'sse' | 'reconnect' | 'resync', topics?: ReadonlySet<string>) => {
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      const shouldRefreshSubSection =
        section !== 'clients'
        || source !== 'sse'
        || (topics !== undefined && Array.from(topics).some((topic) => MCP_CLIENTS_CHANGE_TOPICS.has(topic)))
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
    // The connector list follows the server's notice. The reconnect listener
    // below reads the shown section again when the stream may be behind.
    const stopFollowing = followReads(['gate_connectors'], (_due, cause) => {
      if (cause !== 'changed' || !mountedRef.current || !isEpochCurrent(epoch)) return
      resourceCache.invalidateKey(GATE_CONNECTORS_KEY)
      if (section !== 'connectors') return
      void loadSubSection('connectors', 'sse').then(() => {
        if (mountedRef.current && isEpochCurrent(epoch)) markViewSynced()
      })
    })
    const unsubReconnect = subscribeObserverReconnect(() => refreshActive('reconnect'))
    const unsubResync = subscribeObserverResync(() => refreshActive('resync'))
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      stopFollowing()
      unsubReconnect()
      unsubResync()
    }
  }, [section, win, epoch])

  // Lazy load active sub-section
  useEffect(() => {
    if (section !== 'oauth') {
      void loadSubSection(section, 'mount')
      return undefined
    } else if (section === 'oauth') {
      if (!canReadMember) return
      let cancelled = false
      void (async () => {
        let targetKeeper = selectedOAuthTarget.current?.keeper ?? ''
        if (keeperOptions.length === 0) {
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

          // Primary canonical roster read: GraphQL Query.keepers
          if (canReadMember) {
            const gateRes = await fetchKeeperRosterNamesGql({ timeoutMs: DEFAULT_GET_TIMEOUT_MS })
            if (cancelled) return
            if (gateRes.ok) {
              for (const name of gateRes.value) addName(name)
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
            setKeeperRoster({ epoch, names: withSubmittedKeeper(names, targetKeeper) })
            // A blank initial selection may default to the first Keeper.
            // A form being edited has no selection, even if the name matches.
            if (!selectedOAuthTarget.current) return
            // A late list must not take focus back from a different control.
            focusPickerOnMount.current = keeperText.current === document.activeElement
            if (!targetKeeper) {
              targetKeeper = names[0]!
              setOAuthKeeper(targetKeeper)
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
      { signal: request.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
    )
    if (request.signal.aborted || !isCurrentOAuthTarget(target)) return
    setOauthLoading(false)
    oauthFocus.capture()
    if (res.ok) {
      setOauthReadError(null)
      setOauthProviders(res.value.providers ?? [])
      setOauthCallbackUrl(typeof res.value.callback?.url === 'string' ? res.value.callback.url : null)
    } else {
      setOauthProviders(null)
      setOauthReadError(readFailureMessage(res.error))
    }
  }

  const oauthListMessage = oauthLoading
    ? '불러오는 중…'
    : !oauthKeeper || oauthKeeperInput.editing
      ? 'Keeper를 선택하거나 이름을 입력한 뒤 조회하세요.'
      : oauthProviders === null
        ? oauthReadError ?? 'OAuth 제공자를 불러오지 못했습니다. 다시 조회하세요.'
        : '연결 가능한 OAuth 제공자가 없습니다.'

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

  const decodedCatalog = toolsObs.kind === 'value' ? toolsObs.data : EMPTY_DASHBOARD_TOOLS_CATALOG
  const toolRows = useMemo(() => {
    const all = decodedCatalog.rows
    const byBoundary = boundaryFilter === 'ALL'
      ? all
      : all.filter((t) => t.boundary === boundaryFilter)
    const q = search.trim().toLowerCase()
    if (!q) return byBoundary
    return byBoundary.filter((t) => t.name.toLowerCase().includes(q) || (t.description ?? '').toLowerCase().includes(q))
  }, [decodedCatalog, search, boundaryFilter])

  const boundaryCounts = useMemo(() => {
    const counts: Record<ToolBoundary, number> = {
      INTERNAL_CORE: 0,
      PUBLIC_MCP: 0,
      SPAWNED_AGENT_MCP: 0,
      LANE_ADDON_EXPORT: 0,
    }
    for (const row of decodedCatalog.rows) {
      if (row.boundary) counts[row.boundary] += 1
    }
    return counts
  }, [decodedCatalog.rows])

  const toolColumns = useMemo<readonly DataTableColumn<DashboardToolRow>[]>(() => [
    {
      id: 'name',
      header: '도구 이름',
      width: '28%',
      sortable: true,
      sortValue: (r) => r.name,
      cell: (r) => html`<span className="mono" title=${r.name} style=${{ fontSize: 'var(--fs-12)' }}>${r.name}</span>`,
    },
    {
      id: 'boundary',
      header: '경계',
      width: '18%',
      sortable: true,
      sortValue: (r) => r.boundary ?? '',
      cell: (r) => (r.boundary ? html`<${ToolBoundaryBadge} boundary=${r.boundary} />` : '미보고'),
    },
    {
      id: 'desc',
      header: '설명',
      width: '14%',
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
      width: '13%',
      numeric: true,
      sortable: true,
      observed: (r) => toObservedNumber(r.calls, true),
      formatValue: (v) => formatCompactNumber(Number(v)),
    },
    {
      id: 'failRate',
      header: '실패율',
      width: '13%',
      numeric: true,
      sortable: true,
      observed: (r) => toObservedNumber(r.failure_rate, true),
      formatValue: (v) => formatPercent(Number(v)),
    },
    {
      id: 'p95',
      header: 'p95',
      width: '14%',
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
      fetchSkillsCatalog,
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
        GATE_CONNECTORS_KEY,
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
      GATE_CONNECTORS_KEY,
      fetchGateConnectors,
      { reason: 'manual' },
    )
  }

  // Keeper OAuth actions (synchronous popup + postMessage + attempt-status reads on change + GitHub device SSE)
  const handleOAuthAttach = (providerRow: KeeperOAuthProviderRow, registrationClientName?: string) => {
    if (!hasAdminToolsAccess()) return
    const keeper = oauthKeeper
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
      : startKeeperOAuthPopupFlow({ ...options, provider: providerRow.provider, registrationClientName })
  }

  const handleSaveOAuthClient = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!hasAdminToolsAccess() || !clientDrawer || clientBusy || !clientDrawer.clientId.trim()) return
    const target = selectedOAuthTarget.current
    setClientBusy(true)
    const res = await saveKeeperOAuthClient({
      provider: clientDrawer.provider,
      account: clientDrawer.account,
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
    oauthFocus.restoreAfterSave()
    setClientDrawer(null)
    if (oauthKeeper) void loadKeeperOAuth(oauthKeeper)
  }

  const handleOAuthSwitch = async (providerId: string, enabled: boolean) => {
    if (!hasAdminToolsAccess()) return
    const target = selectedOAuthTarget.current
    const res = await setKeeperIdentitySwitch(oauthKeeper, providerId, enabled)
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
  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)

  return html`
    <div ref=${rootRef} className="ov" data-testid="runtime-tools-tab">
      <header className="ov-head">
        <div>
          <h1>도구 · 스킬 · 연결</h1>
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
        heading="h2"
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
      <div className="ap-viewseg" ...${viewTabs.list} aria-label="플러그인 서피스 선택" style=${{ alignSelf: 'flex-start', flexWrap: 'wrap' }}>
        ${([
          ['catalog', 'Tools 카탈로그'],
          ['quality', '호출 품질'],
          ['skills', 'Skills (SKILL.md)'],
          ['connectors', 'Gate 커넥터'],
          ['oauth', 'Keeper OAuth'],
          ['clients', 'MCP 클라이언트'],
        ] as const).map(([id, label]) => html`
          <button
            key=${id}
            type="button"
            ...${viewTabs.tab(id)}
            className=${`ap-viewbtn ${section === id ? 'on' : ''}`}
            onClick=${() => {
              if (id === 'clients' && section !== 'clients' && canAccessMemberWorkspace(authSession.peek())) {
                preloadToolsTabMcpClients()
              }
              setSection(id)
            }}
          >
            ${label}
          </button>
        `)}
      </div>

      <div className="ap-tab-body" ...${viewTabs.panel}>
      ${section === 'catalog' && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
          <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)', alignItems: 'center' }}>
            <input
              type="search"
              data-shortcut-search="true"
              aria-label="도구 검색"
              placeholder="도구 이름 / 설명 검색…"
              value=${search}
              onInput=${(e: SyntheticEvent) => setSearch((e.target as HTMLInputElement).value)}
              style=${{ flex: '0 1 320px', minWidth: '200px', padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
            />
            <div role="group" aria-label="도구 경계 필터" style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
              <button
                type="button"
                data-testid="tool-boundary-filter-ALL"
                aria-pressed=${boundaryFilter === 'ALL' ? 'true' : 'false'}
                className=${boundaryFilter === 'ALL' ? 'btn-primary btn-compact' : 'btn-ghost btn-compact'}
                onClick=${() => setBoundaryFilter('ALL')}
              >
                전체 (${decodedCatalog.rows.length})
              </button>
              ${TOOL_BOUNDARIES.map((b) => html`
                <button
                  key=${b}
                  type="button"
                  data-testid=${`tool-boundary-filter-${b}`}
                  aria-pressed=${boundaryFilter === b ? 'true' : 'false'}
                  className=${boundaryFilter === b ? 'btn-primary btn-compact' : 'btn-ghost btn-compact'}
                  onClick=${() => setBoundaryFilter(b)}
                >
                  ${toolBoundaryLabel(b)} (${boundaryCounts[b]})
                </button>
              `)}
            </div>
          </div>
          ${catalogFamilies.length > 0 && html`
            <details className="ap-disclosure" data-testid="tools-catalog-secondary-details">
              <summary className="ap-disclosure-trigger">
                <span>카탈로그 분류 요약 (총 ${decodedCatalog.rows.length}개 · ${catalogFamilies.length}개 분류)</span>
                <span aria-hidden="true">▸</span>
              </summary>
              <div className="ap-disclosure-body" style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
                ${catalogFamilies.map(([fam, count]) => html`
                  <span key=${fam} className="kp-pill tnum">${fam} (${count})</span>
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
                  fetchSkillsCatalog,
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
                    <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', flexShrink: 0 }}>${s.body_bytes !== null ? `${s.body_bytes}B` : '오류'}</span>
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
          <div
            className="wka-card"
            data-testid="tools-connectors-settings-banner"
            style=${{
              display: 'flex',
              flexWrap: 'wrap',
              alignItems: 'center',
              justifyContent: 'space-between',
              gap: 'var(--sp-2)',
              borderColor: 'var(--info-border)',
              background: 'var(--info-soft)',
            }}
          >
            <span style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-1)' }}>
              설정에서 메신저 응답 조건을 바꾸고 최근 수발신 기록을 확인할 수 있습니다.
            </span>
            <a className="btn-ghost btn-sm" href=${`#${ROUTE.settingsConnectors}`}>
              ${SETTINGS_CONNECTORS.label} 열기 →
            </a>
          </div>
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
                        <${ChannelConnectionPill} state=${c.status} />
                      </div>
                      ${c.error && html`<div style=${{ fontSize: 'var(--fs-11)', color: 'var(--err-fg)' }}>${c.error}</div>`}
                      ${c.gateway && html`
                        <${GateConnectorStatus} gateway=${c.gateway} canAdmin=${canAdminTools} />
                      `}
                      ${c.bindings !== null && html`
                        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
                          <${ConnectorBindingRows}
                            bindings=${c.bindings}
                            targets=${c.targets}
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
                            ${BIND_BUTTON_LABEL[bindShapeOf(c)]}
                          </button>
                        `}
                      `}
                    </article>
                  `)}
                </div>
              `}
        </div>
      `}

      ${section === 'oauth' && canReadMember && keeperRoster.epoch === epoch && html`
        <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)' }}>
          <h2 className="ap-card-title" ref=${oauthFocus.heading} tabIndex=${-1}>OAuth 연결</h2>
          ${!canAdminTools && html`
            <div className="dtable-absent" data-testid="tools-oauth-admin-locked" role="status">
              관리자만 연결을 변경할 수 있습니다.
            </div>
          `}
          <form
            onSubmit=${(e: SyntheticEvent) => {
              e.preventDefault()
              if (!oauthKeeper || clientBusy || oauthLoading) return
              focusPickerOnMount.current = oauthKeeperInput.editing && keeperOptions.length > 0
              setOAuthKeeper(oauthKeeper)
              setKeeperRoster(current => current.epoch === epoch
                ? { epoch, names: withSubmittedKeeper(current.names, oauthKeeper) }
                : current)
              void loadKeeperOAuth(oauthKeeper)
            }}
            style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center', flexWrap: 'wrap' }}
          >
            <span>Keeper</span>
            ${keeperOptions.length > 0 && !oauthKeeperInput.editing
              ? html`
                  <select
                    className="ap-select"
                    aria-label="OAuth 대상 Keeper"
                    disabled=${clientBusy}
                    ref=${mountKeeperPicker}
                    value=${oauthKeeper}
                    onChange=${(e: SyntheticEvent) => {
                      if (clientBusy) return
                      const next = (e.target as HTMLSelectElement).value
                      setOAuthKeeper(next)
                      void loadKeeperOAuth(next)
                    }}
                  >
                    ${!oauthKeeper && html`<option value="" disabled>Keeper 선택</option>`}
                    ${keeperOptions.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
                  </select>
                `
              : html`
                  <input
                    type="text"
                    aria-label="OAuth 대상 Keeper"
                    ref=${keeperText}
                    readOnly=${clientBusy}
                    placeholder="Keeper 이름 입력…"
                    value=${oauthKeeperInput.value}
                    onInput=${(e: SyntheticEvent) => {
                      if (!clientBusy) setOAuthKeeper((e.target as HTMLInputElement).value, true)
                    }}
                    style=${{ padding: 'var(--sp-1) var(--sp-2)', background: 'var(--input-bg)', border: '1px solid var(--input-border)', borderRadius: 'var(--radius-sm)' }}
                  />
                `}
            <button type="submit" className="btn-primary" disabled=${clientBusy || !oauthKeeper}
              aria-disabled=${oauthLoading || undefined} aria-busy=${oauthLoading}>조회</button>
            ${oauthKeeperInput.editing && keeperOptions.length > 0 && html`
              <button type="button" className="btn-ghost" disabled=${clientBusy} onClick=${() => {
                focusPickerOnMount.current = true
                setOAuthKeeper('')
              }}>
                목록에서 선택
              </button>
            `}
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
                ${activeOAuthFlow.phase === 'awaiting_user' && activeOAuthFlow.registerInstead && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    data-testid="tools-oauth-register-instead"
                    onClick=${() => {
                      const registerInstead = activeOAuthFlow.registerInstead
                      if (!registerInstead) return
                      oauthFlowRef.current?.cancel()
                      oauthFlowRef.current = registerInstead()
                    }}
                  >
                    앱을 등록해 다시 로그인
                  </button>
                `}
                ${activeOAuthFlow.deviceCode && html`
                  <span className="mono" data-testid="tools-oauth-device-code" style=${{ padding: 'var(--sp-1) var(--sp-2)', borderRadius: 'var(--radius-sm)', background: 'var(--brass-soft)', color: 'var(--brass-1)', fontWeight: 700 }}>
                    ${activeOAuthFlow.deviceCode}
                  </span>
                `}
              </div>
            </div>
          `}

          ${canAdminTools && clientDrawer && html`
            <${OAuthClientForm}
              draft=${clientDrawer}
              busy=${clientBusy}
              focus=${oauthFocus}
              onClose=${() => setClientDrawer(null)}
              onEdit=${setClientDrawer}
              onSubmit=${handleSaveOAuthClient}
            />
          `}

          ${!oauthProviders?.length
            ? html`<div className="dtable-absent" role=${oauthReadError && !oauthLoading ? 'alert' : 'status'}>${oauthListMessage}</div>`
            : html`
              <${OAuthServiceList}
                key=${oauthKeeper}
                providers=${oauthProviders}
                renderActions=${canAdminTools ? (p: KeeperOAuthProviderRow) => html`
                    <div className="ap-service-actions">
                      ${p.provider !== 'github' && html`
                        <button
                          type="button"
                          className="btn-ghost"
                          disabled=${clientDrawer !== null}
                          aria-label=${`${p.provider_label ?? p.provider} 앱 설정`}
                          onClick=${(event: ReactMouseEvent<HTMLButtonElement>) => {
                            oauthFocus.opener.current = event.currentTarget
                            setClientDrawer({
                              provider: p.provider,
                              providerLabel: p.provider_label ?? p.provider,
                              clientGroup: p.client_group,
                              account: DEFAULT_ACCOUNT,
                              accountChoices: [...new Set([
                                DEFAULT_ACCOUNT,
                                ...(p.accounts ?? []).map(entry => entry.account),
                                ...decodeProviderApps(p.apps).map(app => app.account),
                              ])],
                              accountsProblem: p.apps_problem,
                              ...emptyOAuthClientFields(p.client_group),
                              callbackUrl: p.callback?.problem
                                ? null
                                : (p.callback?.url ?? oauthCallbackUrl),
                              callbackProblem: p.callback?.problem ?? null,
                              setup: decodeOAuthClientSetup(p.client_setup) ?? null,
                            })
                          }}
                        >
                          앱 설정
                        </button>
                      `}
                      ${!p.problem && (!heldUnderAnyAccount(p)
                        ? html`<${OAuthConnectButton} providerLabel=${p.provider_label ?? p.provider} showKeeperLabel=${!!p.mcp_url}
                            names=${registrationClientNames(p.registration_client_names)} apps=${decodeProviderApps(p.apps)}
                            onLogin=${(name?: string) => handleOAuthAttach(p, name)} />`
                        : html`
                            <button type="button" className="btn-ghost" disabled=${p.switch_problem != null}
                              aria-label=${`${p.provider_label ?? p.provider} ${p.enabled === false ? '켜기' : '끄기'}`}
                              onClick=${() => void handleOAuthSwitch(p.provider, p.enabled === false)}>
                              ${p.enabled === false ? '켜기' : '끄기'}
                            </button>
                            ${hasOtherAccounts(p)
                              ? html`
                                <a
                                  className="btn-ghost"
                                  aria-label=${`${p.provider_label ?? p.provider} 계정 관리 · Keeper 설정`}
                                  href=${'#' + keeperToolsPath(oauthKeeper, p.provider)}
                                >계정 관리 →</a>
                              `
                              : html`
                                <button type="button" className="btn-ghost" style=${{ color: 'var(--err-fg)' }} aria-label=${`${p.provider_label ?? p.provider} 연결 해제`}
                                  onClick=${() => void handleOAuthDisconnect(p.provider)}>
                                  연결 해제
                                </button>
                              `}
                          `)}
                    </div>
                ` : undefined}
              />
            `}
        </section>
      `}

      ${section === 'quality' && canReadMember && html`
        <${ToolQualityPanel} win=${win} />
      `}

      ${section === 'clients' && canReadMember && html`
        <${ToolsMcpClientsSection} />
      `}
      </div>
    </div>
  `
}
