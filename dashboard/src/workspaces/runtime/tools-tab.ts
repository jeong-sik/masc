/**
 * Observability: the tools Keepers call and the MCP clients
 *
 * Sections, one drawn at a time (keeps DOM < 600):
 *   1. Calls (tool-calls.ts)
 *   2. Tools Catalog (GraphQL Query.dashboardTools via Relay)
 *   3. MCP Clients (GraphQL Query.mcpClients via Relay)
 *
 * Skills are read and edited in Knowledge (`knowledge/skills-tab.ts`).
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
import type { Result } from '../../lib/result'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { ReadAgain } from '../../components/common/read-state'
import { useFollowedReads } from '../../core/followed-reads'
import { READ_LATE_AFTER_MS, useStayedTrue } from '../../core/late-read'
import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { useStoreRead, type UnansweredRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import {
  authSession,
  canAccessMemberWorkspace,
  isEpochCurrent,
  markViewSynced,
  resourceCache,
  sessionEpoch,
  timeWindow,
} from '../../core'
import { DataTable, type DataTableColumn } from '../../components/primitives'
import { KeeperBadge } from '../../components/keeper-badge'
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
import { ToolCallsPanel, loadToolCalls } from './tool-calls'
import {
  TOOL_BOUNDARIES,
  ToolBoundaryBadge,
  toolBoundaryLabel,
  type ToolBoundary,
} from './tool-boundary-badge'
import {
  mcpClientsRead,
  preloadToolsTabMcpClients,
  readMcpClientsAfterChange,
} from './mcp-clients-reads'

type ToolsSubSection = 'calls' | 'catalog' | 'clients'

/** What the open sub-section shows. It reads again only when a notice names it. */
const SECTION_READS: Readonly<Record<ToolsSubSection, readonly ServerRead[]>> = {
  calls: ['tool_calls'],
  catalog: ['tool_catalog'],
  clients: ['mcp_clients'],
}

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
  readonly onRefresh: () => Promise<unknown>
}) {
  const late = useStayedTrue(props.refreshing, READ_LATE_AFTER_MS)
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
        <${ReadAgain}
          reads=${props.refreshError === null ? [] : [{ kind: 'failed' }]}
          late=${late}
          onReread=${props.onRefresh}
        />
      </div>
      ${props.refreshError !== null && html`
        <div className="ap-error" role="status" data-testid="mcp-clients-refresh-error">
          MCP 클라이언트 조회 불가 · 마지막 조회 결과 · ${props.refreshError}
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
                    <th scope="col" aria-sort=${sortDir === 'asc' ? 'ascending' : sortDir === 'desc' ? 'descending' : 'none'}>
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
  readonly onRefresh: () => Promise<unknown>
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
  const readAgain = () => mcpClientsRead.refresh('manual')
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
        borderBlock: '1px solid var(--line-quiet)',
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
  const epoch = sessionEpoch.value
  const [section, setSection] = useState<ToolsSubSection>('calls')
  const viewTabs = useManualTabs(section)
  const [search, setSearch] = useState('')
  const [boundaryFilter, setBoundaryFilter] = useState<'ALL' | ToolBoundary>('ALL')
  const [selectedToolName, setSelectedToolName] = useState<string | null>(null)
  const sortedToolRowsRef = useRef<readonly DashboardToolRow[]>([])
  const lastToolRowsRef = useRef<readonly DashboardToolRow[] | null>(null)
  const pendingScrollToolNameRef = useRef<string | null>(null)

  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => { mountedRef.current = false }
  }, [])

  const toolsObs = resourceCache.observe<DashboardToolsCatalog>(TOOLS_CATALOG_KEY).value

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
        { ttlMs: 20_000, topics: noticeNamesFor(SECTION_READS.catalog), reason },
      )
    }
    if (targetSection === 'clients') {
      // The sub-section reads when it mounts. Here only a change reads.
      return reason === 'sse' ? readMcpClientsAfterChange() : Promise.resolve(null)
    }
    return Promise.resolve(null)
  }

  useFollowedReads(SECTION_READS[section], () => {
    void loadSubSection(section, 'sse').then(() => {
      if (mountedRef.current && isEpochCurrent(epoch)) markViewSynced()
    })
  })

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

  return html`
    <div ref=${rootRef} className="ov" data-testid="runtime-tools-tab">
      <header className="ov-head">
        <div>
          <h1>${resolveCopy(NAV_SUBTAB_COPY.tools)}</h1>
        </div>
      </header>

      <div className="ap-viewseg" ...${viewTabs.list} aria-label="도구 화면 선택" style=${{ alignSelf: 'flex-start', flexWrap: 'wrap' }}>
        ${([
          ['calls', '호출'],
          ['catalog', '도구 목록'],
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
              enterKeyHint="search"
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
                border: '1px solid var(--input-edge-border)',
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

      ${section === 'clients' && canReadMember && html`
        <${ToolsMcpClientsSection} />
      `}
      </div>
    </div>
  `
}
