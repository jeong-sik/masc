import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { ArrowLeft, RefreshCw } from 'lucide-react'
import { authSession, canAccessAdmin, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { ConnectorTimeline } from './connector-timeline'
import { timelineSources, type TimelineCall, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import { readConnectorCalls, timelinePageReader, type KeeperCalls, type TimelineReader } from './connector-timeline-read'
import { keeperOwnershipKey } from './keeper-access'
import { identityConnectionsFailure, loadKeeperIdentityConnections, readKeeperIdentityConnections } from './keeper-identity-connections'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import type { KeeperListing } from './keepers-api'
import type { KeeperRosterItem } from './types'

export interface KeeperConnectorTimelineProps {
  readonly roster: readonly KeeperRosterItem[]
  readonly coverage?: Pick<KeeperListing, 'total' | 'truncated'>
  readonly loading: boolean
  readonly error?: string
  readonly retryRoster: () => void
  readonly back: () => void
  readonly onKeeper: (name: string) => void
}

interface ConnectedProps {
  readonly sources: readonly TimelineSource[]
  readonly partial?: string
  readonly back: () => void
  readonly onKeeper: (name: string) => void
}

export function KeeperConnectorTimeline(props: KeeperConnectorTimelineProps) {
  const session = authSession.value
  const read = readKeeperIdentityConnections()
  if (!canAccessAdmin(session)) return null
  const failed = identityConnectionsFailure(read)
  const sources = timelineSources(props.roster, read.kind === 'value' ? read.data.byKeeper : new Map(), session)
  const back = html`<button type="button" className="btn-ghost" onClick=${props.back}>Keeper 목록으로</button>`
  if (props.error || failed) {
    return html`<div className="kp-empty" role="alert">
      ${props.error ?? 'Keeper의 서비스 연결 정보를 읽지 못했습니다.'}
      <button type="button" className="btn-ghost" onClick=${() => {
        if (props.error) props.retryRoster()
        if (failed) void loadKeeperIdentityConnections('manual')
      }}>다시 불러오기</button>${back}
    </div>`
  }
  const total = props.coverage?.total
  const partial = total !== undefined && total > props.roster.length
    ? `Keeper 목록 일부만 조회했습니다 (${props.roster.length.toLocaleString()}/${total.toLocaleString()}명).`
    : props.coverage?.truncated ? 'Keeper 목록 일부만 조회했습니다.' : undefined
  if (!sources.length) {
    const busy = props.loading || (props.roster.length > 0 && read.kind !== 'value')
    return html`<div className="kp-empty" role="status">
      ${busy ? 'Keeper의 서비스 연결을 확인하고 있습니다…'
        : partial ? partial + ' 이 범위에서 확인된 연결이 없습니다.' : '조회할 수 있는 Keeper에 연결된 서비스가 없습니다.'}
      ${partial && !busy && html`<button type="button" className="btn-ghost" onClick=${props.retryRoster}>목록 다시 확인</button>`}
      ${!busy && html`<button type="button" className="btn-ghost"
        onClick=${() => void loadKeeperIdentityConnections('manual')}>연결 다시 확인</button>`}
      ${back}
    </div>`
  }
  // The roster receives turn updates while the operator is reading. Only a
  // scope change invalidates the private rows and the mounted page cache.
  const scope = sources.map(s => JSON.stringify([
    s.name, keeperOwnershipKey(s.ownership),
    s.connections.map(c => JSON.stringify([c.providerId, c.providerLabel])).sort(),
  ])).sort()
  return html`<${ConnectedTimeline} key=${JSON.stringify([sessionEpoch.value, scope])}
    sources=${sources} partial=${partial} onKeeper=${props.onKeeper} back=${props.back} />`
}

interface HistoryRead {
  readonly pages: ReadonlyMap<string, KeeperCalls>
  readonly reader: TimelineReader
}

function ConnectedTimeline(props: ConnectedProps) {
  // Keep the read scope stable. The UI gets the current switch state even
  // when an in-flight request was started while the service was still on.
  const [sources] = useState(() => props.sources)
  const [read, setRead] = useState({ limit: 50, generation: 0 })
  const [history, setHistory] = useState<HistoryRead | null>(null)
  const pages = history?.pages
  const pageReader = history?.reader
  const selection = useRef<TimelineFilters>({})
  const onFilter = useCallback((shown: readonly TimelineCall[], filters: TimelineFilters) => {
    selection.current = filters
    pageReader?.focus(shown)
  }, [pageReader])
  const render = useCallback((row: TimelineCall) => pageReader && html`
    <${KeeperToolCallInspector} entry=${row.entry} keeperName=${row.source.name}
      ownership=${row.source.ownership} timelineRead=${pageReader.read} />
  `, [pageReader])
  useEffect(() => {
    const ctrl = new AbortController()
    const reader = timelinePageReader(ctrl.signal)
    void readConnectorCalls(sources, read.limit, ctrl.signal, page => {
      setHistory(previous => ({
        reader,
        pages: new Map(previous?.reader === reader ? previous.pages : undefined).set(page.name, page),
      }))
    }, undefined, () => selection.current)
    return () => ctrl.abort()
  }, [sources, read])
  const all = useMemo(() => sources.flatMap(source => {
    const page = pages?.get(source.name)
    return page ? [page] : []
  }), [sources, pages])
  const rows = useMemo(() => all.flatMap(page => page.rows), [all])
  const issues = all.filter(page => page.failed || page.warning)
  const busy = all.length < sources.length
  const refresh = (limit: number) => {
    setHistory(null)
    setRead({ generation: read.generation + 1, limit })
    void loadKeeperIdentityConnections('manual')
  }
  const actions = html`
    <button type="button" disabled=${busy} onClick=${() => refresh(read.limit)} aria-label="새로고침" title="새로고침">
      <${RefreshCw} size=${14} aria-hidden="true" /><span>새로고침</span>
    </button>
    <button type="button" onClick=${props.back} aria-label="Keeper 목록" title="Keeper 목록">
      <${ArrowLeft} size=${14} aria-hidden="true" /><span>Keeper 목록</span>
    </button>
  `
  const notice = html`
    ${props.partial && html`<span className="ct-partial" role="status">${props.partial}</span>`}
    <span role="status">Keeper ${all.filter(p => !p.failed).length}/${sources.length}명 ${busy ? '조회 중' : '조회'}</span>
    <span>각 Keeper의 최근 도구 호출 ${read.limit}건 기준</span>
    ${!busy && all.some(page => page.full) && read.limit < 200 && html`
      <button type="button" onClick=${() => refresh(Math.min(read.limit + 50, 200))}>이전 호출 50건 더 확인</button>
    `}
    ${issues.length > 0 && html`<details>
      <summary>조회 실패 또는 일부 기록 · Keeper ${issues.length}명</summary>
      ${issues.map(page => html`<div key=${page.name}><bdi>${page.name}</bdi> · ${page.failed ? '조회 실패' : page.warning}</div>`)}
    </details>`}
  `
  return html`<${ConnectorTimeline} sources=${props.sources} rows=${rows} busy=${busy} incomplete=${!!props.partial || issues.length > 0} notice=${notice}
    renderResult=${render} onFilter=${onFilter} onKeeper=${props.onKeeper} actions=${actions} />`
}
