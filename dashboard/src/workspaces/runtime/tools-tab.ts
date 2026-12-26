/**
 * Observability: the tools Keepers call, the skills they read and the MCP clients
 *
 * Sections, one drawn at a time (keeps DOM < 600):
 *   1. Calls (tool-calls.ts)
 *   2. Tools Catalog (GraphQL Query.dashboardTools via Relay)
 *   3. Skills (catalog via GraphQL Query.skills; SKILL.md viewer/editor via /api/v1/skills/editor/*)
 *   4. MCP Clients (GraphQL Query.mcpClients via Relay)
 *
 * Messengers are connected in Settings, and a Keeper's own services in that
 * Keeper's settings.
 */

import { html } from '../../lib/html'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { isDismissEscape } from '../../lib/keyboard'
import {
  KBD_INTERACTIVE_ENTER_SELECTOR,
  shouldIgnoreListShortcut as shouldIgnoreSharedListShortcut,
} from '../../lib/list-keyboard-shortcuts'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import {
  Suspense,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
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
} from '../../__generated__/ToolsTabDashboardToolsQuery.graphql'
import {
  EMPTY_DASHBOARD_TOOLS_CATALOG,
  TOOLS_CATALOG_KEY,
  mapDashboardToolsCatalog,
  type DashboardToolRow,
  type DashboardToolsCatalog,
} from './tools-catalog'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { Schema } from '../../lib/wire-schema'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { useStoreRead, type UnansweredRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import {
  authSession,
  apiMutate,
  canAccessAdmin,
  canAccessMemberWorkspace,
  extractObserverTopics,
  isEpochCurrent,
  markViewSynced,
  resourceCache,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  timeWindow,
} from '../../core'
import { DataTable, RefreshButton, SplitHandle, useSplitSize, type DataTableColumn } from '../../components/primitives'
import { KeeperBadge } from '../../components/keeper-badge'
import { pushShellToast } from '../../shell/shell-state'
import {
  formatCompactNumber,
  formatIsoTime,
  formatMs,
  formatPercent,
  localUtcOffsetMin,
  toObservedNumber,
  type WorkspaceViewProps,
} from './types'
import { mapRelayAgentStatus } from './runtime-relay'
import { SkillRejections, type SkillRejectionRow } from './skill-rejections'
import { ToolCallsPanel, loadToolCalls } from './tool-calls'
import {
  TOOL_BOUNDARIES,
  ToolBoundaryBadge,
  toolBoundaryLabel,
  type ToolBoundary,
} from './tool-boundary-badge'
import {
  MCP_CLIENTS_CHANGE_TOPICS,
  mcpClientsRead,
  preloadToolsTabMcpClients,
  readMcpClientsAfterChange,
} from './mcp-clients-reads'
import { decodeFailed } from '../../core/transport'

type ToolsSubSection = 'calls' | 'catalog' | 'skills' | 'clients'

function shouldIgnoreListShortcut(event: KeyboardEvent): boolean {
  return shouldIgnoreSharedListShortcut(event, { extraContainerSelector: '[role="toolbar"]' })
}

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
    currentTask
    sessionBoundAt
    lastSeen
    capabilities
  }
`

function ToolsTabMcpClientRow(props: {
  readonly clientRef: ToolsTabMcpClientRow_client$key
}) {
  const client = useFragment(toolsTabMcpClientRowFragment, props.clientRef)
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

interface SkillSummaryItem {
  readonly identity: { readonly source_id: string; readonly package_id: string; readonly name: string }
  readonly content_revision: string
  readonly description: string
  readonly body_bytes: number | null
}

interface SkillsApiPayload {
  readonly snapshot: {
    readonly snapshot_revision: string
    readonly skills: readonly SkillSummaryItem[]
    readonly rejections: readonly SkillRejectionRow[]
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
          diagnostics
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
    return err(decodeFailed('Query.skills 응답이 비었습니다.', 'invalid_skills_catalog'))
  }
  switch (data.__typename) {
    case 'SkillCatalogReady': {
      if (!Array.isArray(data.surfaces)) {
        return err(decodeFailed('Query.skills: "surfaces"는 배열이어야 합니다.', 'invalid_skills_catalog'))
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
            return err(decodeFailed(`알 수 없는 SkillSurface 분기: ${String(_)}`, 'invalid_skills_catalog'))
          }
        }
      }
      return ok({
        snapshot: {
          snapshot_revision: data.snapshotRevision,
          skills,
          rejections: data.rejections,
        },
      })
    }
    case 'SkillCatalogUnready': {
      switch (data.state) {
        case 'INVALID_WORKSPACE':
          return err({
            kind: 'server',
            status: 200,
            code: 'skill_catalog_unready',
            message: '서버의 작업 폴더가 올바르지 않아 스킬을 읽을 수 없습니다.',
            retryable: false,
          })
        case 'NOT_REGISTERED':
        case 'UNINITIALIZED':
          return err({
            kind: 'server',
            status: 200,
            code: 'skill_catalog_unready',
            message: '서버가 스킬 목록을 아직 만들지 않았습니다. runtime.toml을 읽은 뒤에 만듭니다.',
            retryable: true,
          })
        default: {
          const _: '%future added value' = data.state
          return err(decodeFailed(`알 수 없는 SkillCatalogUnreadyState 값: ${String(_)}`, 'invalid_skills_catalog'))
        }
      }
    }
    default: {
      const _: '%other' = data.__typename
      return err(decodeFailed(`알 수 없는 SkillCatalog 분기: ${String(_)}`, 'invalid_skills_catalog'))
    }
  }
}

async function fetchSkillsCatalog(signal: AbortSignal): Promise<Result<SkillsApiPayload, ApiError>> {
  const res = await fetchRelayQuery<ToolsTabSkillsQuery>(toolsTabSkillsQuery, {}, { signal })
  if (!res.ok) return res
  return mapSkillsCatalogData(res.value.skills)
}

const refreshSkills = () =>
  resourceCache.fetch<SkillsApiPayload>('runtime:skills', fetchSkillsCatalog, { reason: 'manual' })

/**
 * What became of a save (`POST /api/v1/skills/editor/save`). After `saved_but_unpublished` the text was written
 * to SKILL.md, but the catalog that Keepers read does not hold it, and `reason` says why.
 */
const SkillSaveSchema = Schema.Union(
  Schema.Struct({ status: Schema.Literal('unchanged') }),
  Schema.Struct({ status: Schema.Literal('saved_and_published') }),
  Schema.Struct({ status: Schema.Literal('saved_but_unpublished'), reason: Schema.String }),
)
const decodeSkillSave = Schema.decodeUnknownSync(SkillSaveSchema)

/** A Skill whose last save is not live, with the server's reason. */
interface UnpublishedSkill {
  readonly key: string
  readonly name: string
  readonly reason: string
}

const withoutSkill = (key: string) => (skills: readonly UnpublishedSkill[]) =>
  skills.filter((skill) => skill.key !== key)

const toolsTabDashboardToolsQuery = graphql`
  query ToolsTabDashboardToolsQuery {
    dashboardTools {
      tools {
        name
        backendToolName
        description
        domain
        family
        boundary
        usage {
          callCount
          deferredCount
          failureCount
          durationObservedCount
          p95Ms
        }
      }
    }
  }
`

async function fetchDashboardToolsCatalog(signal: AbortSignal): Promise<Result<DashboardToolsCatalog, ApiError>> {
  const res = await fetchRelayQuery<ToolsTabDashboardToolsQuery>(toolsTabDashboardToolsQuery, {}, { signal })
  if (!res.ok) return res
  return mapDashboardToolsCatalog(res.value.dashboardTools)
}

function ToolObservation({ name, backend }: Pick<DashboardToolRow, 'name' | 'backend'>) {
  const catalog = resourceCache.observe<DashboardToolsCatalog>(TOOLS_CATALOG_KEY).value
  if (catalog.kind === 'failed') return html`<p role="alert">${catalog.error.message}</p>`
  if (catalog.kind === 'loading') return html`<p role="status">도구 목록을 불러오는 중입니다.</p>`
  if (catalog.kind !== 'value') return html`<p>현재 도구 목록을 확인할 수 없습니다.</p>`
  const row = catalog.data.rows.find(entry => entry.name === name && entry.backend === backend)
  if (!row) return html`<p>도구 등록이 변경되었습니다. 목록에서 다시 선택하세요.</p>`
  const rate = row.failure_rate === null ? '미보고' : formatPercent(row.failure_rate)
  return html`
    <section style=${{ display: 'grid', gap: 'var(--sp-4)', minWidth: 0 }}>
      <div>
        <h3 style=${{ overflowWrap: 'anywhere', marginBottom: 'var(--sp-3)' }}>${name}</h3>
        <div className="ap-eyebrow">실행 도구</div>
        <div className="mono" style=${{ overflowWrap: 'anywhere' }}>${row.backend}</div>
        ${row.name !== row.backend && html`
          <p style=${{ marginTop: 'var(--sp-2)', color: 'var(--fg-2)' }}>
            ${row.name}의 호출은 이 실행 도구의 통계에 포함됩니다.
          </p>
        `}
      </div>
      <dl className="ap-kv-grid" style=${{
        gridTemplateColumns: 'repeat(2, minmax(0, 1fr))',
        paddingBlock: 'var(--sp-3)',
        borderBlock: '1px solid var(--line-2)',
      }}>
        <div><dt>누적 호출</dt><dd>${row.calls ?? '미보고'}</dd></div>
        <div><dt>결과 유보</dt><dd>${row.deferred_count ?? '미보고'}</dd></div>
        <div><dt>실패</dt><dd>${row.failure_count ?? '미보고'}</dd></div>
        <div><dt>실패율 (유보 제외)</dt><dd>${rate}</dd></div>
        <div><dt>지연 시간 표본</dt><dd>${row.duration_observed_count ?? '미보고'}</dd></div>
        <div><dt>p95</dt><dd>${row.p95_ms === null ? '미보고' : formatMs(row.p95_ms)}</dd></div>
      </dl>
      ${row.description && html`<${MarkdownContent} text=${row.description} />`}
    </section>
  `
}

export function ToolsTab({ onInspect }: WorkspaceViewProps) {
  const win = timeWindow.value
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canAdminTools = canAccessAdmin(session)
  const epoch = sessionEpoch.value
  const [section, setSection] = useState<ToolsSubSection>('calls')
  const viewTabs = useManualTabs(section)
  const [search, setSearch] = useState('')
  const [boundaryFilter, setBoundaryFilter] = useState<'ALL' | ToolBoundary>('ALL')
  const [selectedToolName, setSelectedToolName] = useState<string | null>(null)
  const sortedToolRowsRef = useRef<readonly DashboardToolRow[]>([])
  const lastToolRowsRef = useRef<readonly DashboardToolRow[] | null>(null)
  const pendingScrollToolNameRef = useRef<string | null>(null)
  /** What went wrong last, and the Skill it is about. */
  const [banner, setBanner] = useState<{ skill: string; text: string } | null>(null)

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
  const [unpublishedSkills, setUnpublishedSkills] = useState<readonly UnpublishedSkill[]>([])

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

  useEffect(() => {
    if (canAdminTools) return
    skillReadRef.current?.abort()
    setSelectedSkill(null)
    setSkillSource('')
    setSkillPreviewNote(null)
    setSkillBusy(false)
    setUnpublishedSkills([])
  }, [canAdminTools])

  const toolsObs = resourceCache.observe<DashboardToolsCatalog>(TOOLS_CATALOG_KEY).value
  const skillsObs = resourceCache.observe<SkillsApiPayload>('runtime:skills').value

  const loadSubSection = (targetSection: ToolsSubSection, reason: 'mount' | 'sse' = 'mount') => {
    const cur = authSession.peek()
    if (!canAccessMemberWorkspace(cur)) return Promise.resolve(null)
    if (targetSection === 'calls') {
      return loadToolCalls(win, reason)
    }
    if (targetSection === 'catalog') {
      return resourceCache.fetch<DashboardToolsCatalog>(
        TOOLS_CATALOG_KEY,
        fetchDashboardToolsCatalog,
        { ttlMs: 20_000, topics: ['tools', 'tool_metrics', 'skills', 'async_requests'], reason },
      )
    }
    if (targetSection === 'skills') {
      return resourceCache.fetch<SkillsApiPayload>(
        'runtime:skills',
        fetchSkillsCatalog,
        { ttlMs: 20_000, topics: ['skills', 'skill_usage', 'skill_activations'], reason },
      )
    }
    if (targetSection === 'clients') {
      // The sub-section reads when it mounts. Here only a change reads.
      return reason === 'sse' ? readMcpClientsAfterChange() : Promise.resolve(null)
    }
    return Promise.resolve(null)
  }

  // Observer SSE refresh for the catalog, skills and clients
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
      if (!shouldRefreshSubSection) return
      void loadSubSection(section, 'sse').then(() => {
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

  // Lazy load active sub-section. The chart's hours follow the viewer's clock,
  // so a new UTC offset is a new read.
  const utcOffsetMin = localUtcOffsetMin()
  useEffect(() => {
    void loadSubSection(section, 'mount')
  }, [section, win, epoch, canReadMember, utcOffsetMin])

  const decodedCatalog = toolsObs.kind === 'value' ? toolsObs.data : EMPTY_DASHBOARD_TOOLS_CATALOG
  const toolRows = useMemo(() => {
    const all = decodedCatalog.rows
    const byBoundary = boundaryFilter === 'ALL'
      ? all
      : all.filter((t) => t.boundary === boundaryFilter)
    const q = search.trim().toLowerCase()
    if (!q) return byBoundary
    return byBoundary.filter((t) => t.name.toLowerCase().includes(q)
      || t.backend.toLowerCase().includes(q) || t.description?.toLowerCase().includes(q))
  }, [decodedCatalog, search, boundaryFilter])

  if (lastToolRowsRef.current !== toolRows) {
    lastToolRowsRef.current = toolRows
    sortedToolRowsRef.current = toolRows
  }

  const handleSortedToolRowsChange = useCallback((rows: readonly DashboardToolRow[]) => {
    sortedToolRowsRef.current = rows
  }, [])

  const openToolInspector = useCallback((row: DashboardToolRow) => {
    onInspect({
      title: '도구 관측과 설명',
      kind: 'tool-description',
      render: () => html`<${ToolObservation} name=${row.name} backend=${row.backend} />`,
    })
  }, [onInspect])

  const boundaryCounts = useMemo(() => {
    const counts = new Map<ToolBoundary, number>()
    for (const { boundary } of decodedCatalog.rows) counts.set(boundary, (counts.get(boundary) ?? 0) + 1)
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
      sortValue: (r) => r.boundary,
      cell: (r) => html`<${ToolBoundaryBadge} boundary=${r.boundary} />`,
    },
    {
      id: 'desc',
      header: '상세',
      width: '14%',
      cell: (row) => html`
        <button
          type="button"
          className="btn-ghost btn-compact"
          aria-label=${`${row.name} 관측과 설명`}
          onClick=${() => {
            setSelectedToolName(row.name)
            openToolInspector(row)
          }}
        >상세</button>
      `,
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
  ], [openToolInspector])

  const catalogFamilies = useMemo(() => {
    const counts = new Map<string, number>()
    for (const r of decodedCatalog.rows) {
      const key = r.family ?? r.domain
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
      setBanner({ skill: targetKey, text: `SKILL.md 읽기 실패: ${res.error.message}` })
      setSkillSource('')
      return
    }
    // The server opens a SKILL.md only while the catalog holds the same text: what opened is live.
    setUnpublishedSkills(withoutSkill(targetKey))
    setBanner((cur) => (cur?.skill === targetKey ? null : cur))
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
    const res = await apiMutate(
      'POST',
      '/api/v1/skills/editor/save',
      {
        reference: { identity: selectedSkill.identity, content_revision: selectedSkill.content_revision },
        source_text: skillSource,
      },
      { decode: decodeSkillSave },
    )
    if (!mountedRef.current || sessionEpoch.peek() !== startEpoch) return
    setSkillBusy(false)
    if (!res.ok) {
      const { kind, message } = res.error
      if (kind === 'conflict_cas') {
        setBanner({ skill: savedKey, text: '스킬 리비전 충돌 (409) — 스킬 목록을 새로고침 후 다시 편집하세요.' })
      } else if (kind === 'network' || kind === 'timeout' || kind === 'decode' || kind === 'server' || kind === 'aborted') {
        // The file may have changed. Read the list without advancing the revision under the draft.
        setBanner({
          skill: savedKey,
          text: `'${selectedSkill.identity.name}' 스킬의 저장 결과를 확인하지 못했습니다. 편집한 글을 먼저 복사해 두세요. 스킬 목록을 새로고침하고 다시 열어 확인하세요. ${message}`,
        })
        void refreshSkills()
      } else {
        setBanner({ skill: savedKey, text: `스킬 저장 실패: ${message}` })
      }
      return
    }
    setBanner(null)
    const save = res.value
    switch (save.status) {
      case 'unchanged':
        setUnpublishedSkills(withoutSkill(savedKey))
        pushShellToast('SKILL.md에 이미 같은 내용이 있습니다.', 'success')
        break
      case 'saved_and_published':
        setUnpublishedSkills(withoutSkill(savedKey))
        pushShellToast('SKILL.md를 저장했습니다.', 'success')
        break
      case 'saved_but_unpublished':
        setUnpublishedSkills((cur) => [
          ...withoutSkill(savedKey)(cur),
          { key: savedKey, name: selectedSkill.identity.name, reason: save.reason },
        ])
        break
    }
    const refreshed = await refreshSkills()
    if (!mountedRef.current || sessionEpoch.peek() !== startEpoch) return
    // The list then names another text of this Skill. A save on top of that one would replace it unread.
    if (save.status === 'saved_but_unpublished') return
    if (refreshed.kind === 'value') {
      const updated = refreshed.data.snapshot.skills.find((item) => skillKey(item) === savedKey)
      if (updated) {
        setSelectedSkill((cur) => (skillKey(cur) === savedKey ? updated : cur))
      }
    }
  }

  const skillsList = skillsObs.kind === 'value' ? skillsObs.data.snapshot.skills : []
  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)

  useEffect(() => {
    if (selectedToolName !== null && !toolRows.some((r) => r.name === selectedToolName)) {
      setSelectedToolName(null)
      pendingScrollToolNameRef.current = null
    }
  }, [toolRows, selectedToolName])

  useEffect(() => {
    if (section !== 'catalog' || selectedToolName === null || pendingScrollToolNameRef.current !== selectedToolName) return
    const scrollSelected = () => {
      const rowEl = rootRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
      if (!rowEl) return false
      pendingScrollToolNameRef.current = null
      rowEl.scrollIntoView?.({ block: 'nearest' })
      return true
    }
    if (scrollSelected()) return
    const frameId = window.requestAnimationFrame(() => {
      if (pendingScrollToolNameRef.current !== selectedToolName) return
      scrollSelected()
    })
    return () => window.cancelAnimationFrame(frameId)
  }, [section, selectedToolName])

  useEffect(() => {
    if (section !== 'catalog') return
    const onKeyDown = (event: KeyboardEvent) => {
      if (shouldIgnoreListShortcut(event)) return
      const rows = sortedToolRowsRef.current
      if (rows.length === 0) return
      if (event.key === 'Enter') {
        if (selectedToolName === null) return
        if (event.target instanceof Element && event.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return
        const selectedRow = rows.find((r) => r.name === selectedToolName)
        if (!selectedRow) return
        event.preventDefault()
        openToolInspector(selectedRow)
        return
      }
      const inVlist = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
      const currentIdx = selectedToolName === null
        ? -1
        : rows.findIndex((r) => r.name === selectedToolName)
      let nextIdx: number | null = null
      if (event.code === 'KeyJ' || event.key === 'j' || (!inVlist && event.key === 'ArrowDown')) {
        nextIdx = currentIdx < 0 ? 0 : Math.min(rows.length - 1, currentIdx + 1)
      } else if (event.code === 'KeyK' || event.key === 'k' || (!inVlist && event.key === 'ArrowUp')) {
        nextIdx = currentIdx <= 0 ? 0 : currentIdx - 1
      } else if (event.key === 'Home') {
        nextIdx = 0
      } else if (event.key === 'End') {
        nextIdx = rows.length - 1
      }
      if (nextIdx === null) return
      const next = rows[nextIdx]
      if (!next) return
      event.preventDefault()
      if (next.name === selectedToolName) {
        const rowEl = rootRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
        rowEl?.scrollIntoView?.({ block: 'nearest' })
        return
      }
      pendingScrollToolNameRef.current = next.name
      setSelectedToolName(next.name)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [section, selectedToolName, openToolInspector])

  useEffect(() => {
    if (section !== 'skills' || !canReadMember || !canAdminTools || skillsList.length === 0) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (shouldIgnoreListShortcut(event)) return
      const currentKey = selectedSkill ? skillKey(selectedSkill) : ''
      const currentIdx = currentKey
        ? skillsList.findIndex((s) => skillKey(s) === currentKey)
        : -1
      let nextIdx: number | null = null
      if (event.code === 'KeyJ' || event.key === 'j' || event.key === 'ArrowDown') {
        nextIdx = currentIdx < 0 ? 0 : Math.min(skillsList.length - 1, currentIdx + 1)
      } else if (event.code === 'KeyK' || event.key === 'k' || event.key === 'ArrowUp') {
        nextIdx = currentIdx <= 0 ? 0 : currentIdx - 1
      } else if (event.key === 'Home') {
        nextIdx = 0
      } else if (event.key === 'End') {
        nextIdx = skillsList.length - 1
      }
      if (nextIdx === null) return
      const nextSkill = skillsList[nextIdx]
      if (!nextSkill) return
      event.preventDefault()
      const nextKey = skillKey(nextSkill)
      const buttons = rootRef.current?.querySelectorAll<HTMLButtonElement>('button[data-skill-key]')
      const targetBtn = buttons ? Array.from(buttons).find((btn) => btn.dataset.skillKey === nextKey) : undefined
      targetBtn?.scrollIntoView?.({ block: 'nearest' })
      if (nextKey !== currentKey) {
        void handleOpenSkill(nextSkill)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [section, canReadMember, canAdminTools, skillsList, selectedSkill])

  return html`
    <div ref=${rootRef} className="ov" data-testid="runtime-tools-tab">
      <header className="ov-head">
        <div>
          <h1>${resolveCopy(NAV_SUBTAB_COPY.tools)}</h1>
        </div>
      </header>

      ${unpublishedSkills.map(({ key, name, reason }) => html`
        <div key=${key} role="alert" className="ap-error sev-warn">
          ${`'${name}' 스킬을 파일에 저장했지만 아직 적용되지 않았습니다. Keeper는 이 내용을 읽지 않습니다. 다시 열면 다른 사람이 고친 글이 보일 수 있으니 편집한 글을 먼저 복사해 두세요. 원인을 해결하고 masc-tui에서 /skill refresh를 실행하세요. 스킬 목록을 새로고침한 뒤 스킬을 다시 여세요. 원인: ${reason}`}
        </div>
      `)}
      ${banner && html`
        <div role="alert" className="ap-error">
          ${banner.text}
        </div>
      `}
      <div className="ap-viewseg" ...${viewTabs.list} aria-label="도구 화면 선택" style=${{ alignSelf: 'flex-start', flexWrap: 'wrap' }}>
        ${([
          ['calls', '호출'],
          ['catalog', '도구 목록'],
          ['skills', '스킬'],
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
      ${section === 'calls' && canReadMember && html`
        <${ToolCallsPanel} win=${win} />
      `}

      ${section === 'catalog' && canReadMember && html`
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }}>
          <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)', alignItems: 'center' }}>
            <input
              type="search"
              data-shortcut-search="true"
              aria-label="도구 검색"
              placeholder="도구 이름, 실행 도구, 설명 검색…"
              value=${search}
              onInput=${(e: SyntheticEvent) => setSearch((e.target as HTMLInputElement).value)}
              onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
                if (!isDismissEscape(e)) return
                if (search !== '') {
                  e.preventDefault()
                  e.stopPropagation()
                  setSearch('')
                } else if (boundaryFilter !== 'ALL') {
                  e.preventDefault()
                  e.stopPropagation()
                  setBoundaryFilter('ALL')
                } else {
                  e.currentTarget.blur()
                }
              }}
              style=${{
                flex: '0 1 320px',
                minWidth: '200px',
                minHeight: 'var(--btn-h, 32px)',
                padding: 'var(--sp-1) var(--sp-2)',
                fontSize: 'var(--fs-12)',
                background: 'var(--input-bg)',
                border: '1px solid var(--input-border)',
                borderRadius: 'var(--field-radius, var(--radius-md))',
              }}
            />
            <div role="group" aria-label="도구 경계 필터" style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)', alignItems: 'center' }}>
              <button
                type="button"
                data-testid="tool-boundary-filter-ALL"
                aria-pressed=${boundaryFilter === 'ALL' ? 'true' : 'false'}
                className=${boundaryFilter === 'ALL' ? 'btn-primary btn-compact' : 'btn-ghost btn-compact'}
                style=${{ minHeight: 'var(--btn-h, 32px)' }}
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
                  style=${{ minHeight: 'var(--btn-h, 32px)' }}
                  onClick=${() => setBoundaryFilter(b)}
                >
                  ${toolBoundaryLabel(b)} (${boundaryCounts.get(b) ?? 0})
                </button>
              `)}
            </div>
            ${(search.trim() !== '' || boundaryFilter !== 'ALL') && html`
              <span
                className="mono tnum"
                data-testid="tools-catalog-match-count"
                role="status"
                aria-live="polite"
                style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}
              >
                ${toolRows.length} / ${decodedCatalog.rows.length}
              </span>
            `}
          </div>
          ${catalogFamilies.length > 0 && html`
            <details className="ap-disclosure" data-testid="tools-catalog-secondary-details">
              <summary className="ap-disclosure-trigger">
                <span>카탈로그 분류 요약 (총 ${decodedCatalog.rows.length}개 · ${catalogFamilies.length}개 분류)</span>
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
            selectedRowId=${selectedToolName}
            onSortedRowsChange=${handleSortedToolRowsChange}
            onRowClick=${(row: DashboardToolRow) => {
              setSelectedToolName(row.name)
              openToolInspector(row)
            }}
            virtualizeThreshold=${30}
            maxHeight=${400}
            caption="도구 카탈로그"
            emptyLabel=${toolsObs.kind === 'failed'
              ? `도구 카탈로그 조회 실패: ${toolsObs.error.message}`
              : toolsObs.kind === 'loading'
                ? '도구 불러오는 중…'
                : '등록된 도구가 없습니다.'}
          />
        </div>
      `}

      ${!canReadMember && html`
        <div className="wka-card" data-testid="tools-section-mode-notice" role="status" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          작업 공간 구성원(Admin/Worker)만 볼 수 있습니다.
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
              <h3>스킬 목록${skillsObs.kind === 'value' ? ` (${skillsList.length})` : ''}</h3>
              <${RefreshButton} onRefresh=${refreshSkills} />
            </div>
            ${skillsObs.kind === 'value' && html`
              <${SkillRejections} rows=${skillsObs.data.snapshot.rejections} />
            `}
            ${skillsObs.kind === 'failed'
              ? html`<div className="ap-error" role="alert">스킬 목록 조회 실패: ${skillsObs.error.message}</div>`
              : skillsList.length === 0
                ? html`<div className="dtable-absent">${skillsObs.kind === 'loading' ? '스킬 불러오는 중…' : '발행된 스킬이 없습니다.'}</div>`
                : skillsList.map((s) => html`
                  <button
                    key=${`${s.identity.source_id}:${s.identity.package_id}:${s.identity.name}`}
                    data-skill-key=${skillKey(s)}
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

      ${section === 'clients' && canReadMember && html`
        <${ToolsMcpClientsSection} />
      `}
      </div>
    </div>
  `
}
