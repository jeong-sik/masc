import { Suspense, useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { ArrowLeft, Plus, RefreshCw } from 'lucide-react'
import { authSession, canAccessAdmin, canManageWorkspaceContent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { connectorSetupPath, connectorTimelinePath, connectorTimelineTarget } from '../../routes/paths'
import { currentRoute, KEEPER_TIMELINE, navigate } from '../../routes/router'
import { useConnectorPatchActivity } from './connector-patch-activity'
import { timelinePreferenceKey, useTimelinePreferences } from './connector-timeline-preferences'
import { ConnectorTimeline } from './connector-timeline'
import { receiptRow, timelineSources, type TimelineCall, type TimelineRow, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import { readConnectorCalls, timelinePageReader, type KeeperCalls, type TimelineReader } from './connector-timeline-read'
import { useExternalActivity } from './external-activity'
import { canAccessKeeperPrivateContent, isOperatorKeeper, keeperOwnershipKey } from './keeper-access'
import { identityConnectionsFailure, loadKeeperIdentityConnections, readKeeperIdentityConnections } from './keeper-identity-connections'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import type { KeeperListing } from './keepers-api'
import type { KeeperRosterItem } from './types'

const setup = createPreloadableLazy(() => import('./connector-setup').then(m => m.ConnectorSetup))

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
  readonly preferenceKey: string | null
  readonly toolScope: string
  readonly readers: readonly string[]
  readonly operators: readonly string[]
  readonly sourceNotice: ReactNode
  readonly unavailable: boolean
  readonly resolving: boolean
  readonly sources: readonly TimelineSource[]
  readonly partial?: string
  readonly retryRoster: () => void
  readonly back: () => void
  readonly onKeeper: (name: string) => void
}

export function KeeperConnectorTimeline(props: KeeperConnectorTimelineProps) {
  const session = authSession.value
  const read = readKeeperIdentityConnections()
  if (!canAccessAdmin(session)) return null
  // The initial roster establishes the observer and its ownership scope.
  // Do not start an unscoped read that will be thrown away on its arrival.
  if (props.loading && !props.error && !props.roster.length) {
    return html`<div className="kp-empty" role="status">
      Keeper 목록을 확인하고 있습니다…
      <button type="button" className="btn-ghost" onClick=${props.back}>Keeper 목록</button>
    </div>`
  }
  const failed = identityConnectionsFailure(read)
  const readers = props.roster.filter(k => !k.declaration && canAccessKeeperPrivateContent(k.ownership, session))
  const sources = timelineSources(readers, read.kind === 'value' && !failed && !props.error ? read.data.byKeeper : new Map(), session)
  const unavailable = !!props.error || !!failed
  const resolving = !unavailable && (props.loading || (readers.length > 0 && read.kind !== 'value'))
  const sourceNotice = unavailable ? html`<span role="alert">
    ${props.error ?? 'Keeper의 서비스 연결 정보를 읽지 못했습니다.'}
    <button type="button" onClick=${() => {
      if (props.error) props.retryRoster()
      if (failed) void loadKeeperIdentityConnections('manual')
    }}>다시 불러오기</button>
  </span>` : resolving ? html`<span role="status">Keeper의 서비스 연결을 확인하고 있습니다…</span>` : null
  const total = props.coverage?.total
  const partial = total !== undefined && total > props.roster.length
    ? `Keeper 목록 일부만 조회했습니다 (${props.roster.length.toLocaleString()}/${total.toLocaleString()}명).`
    : props.coverage?.truncated ? 'Keeper 목록 일부만 조회했습니다.' : undefined
  // The roster receives turn updates while the operator is reading. Only a
  // scope change invalidates the private rows and the mounted page cache.
  const scope = sources.map(s => JSON.stringify([
    s.name, keeperOwnershipKey(s.ownership),
    s.connections.map(c => JSON.stringify([c.providerId, c.providerLabel])).sort(),
  ])).sort()
  const owners = readers.map(k => JSON.stringify([k.name, keeperOwnershipKey(k.ownership)])).sort()
  const preferenceKey = timelinePreferenceKey(session)
  return html`<${ConnectedTimeline} key=${JSON.stringify([sessionEpoch.value, preferenceKey, owners])} preferenceKey=${preferenceKey} toolScope=${JSON.stringify(scope)}
    operators=${readers.filter(k => isOperatorKeeper(k.ownership)).map(k => k.name)}
    readers=${readers.map(k => k.name)} sourceNotice=${sourceNotice} unavailable=${unavailable} resolving=${resolving}
    sources=${sources} partial=${partial} onKeeper=${props.onKeeper} back=${props.back} retryRoster=${props.retryRoster} />`
}

interface Request {
  readonly scope: string
  readonly sources: readonly TimelineSource[]
  readonly limit: number
}

interface HistoryRead {
  readonly request: Request
  readonly pages: ReadonlyMap<string, KeeperCalls>
  readonly reader: TimelineReader
}

function ConnectedTimeline(props: ConnectedProps) {
  const target = connectorTimelineTarget(currentRoute.value.query)
  const [readers] = useState(() => new Set(props.readers))
  const preferences = useTimelinePreferences(props.preferenceKey)
  const direct = target?.kind === 'webhook' || (target?.kind === 'service' && target.service === 'webhook')
  const external = useExternalActivity(direct ? 'all' : preferences.view.webhooks)
  const patches = useConnectorPatchActivity()
  const patchRead = patches.read
  const patchIssue = patchRead.kind === 'failed' ? '패치 기록을 읽지 못했습니다.'
    : patchRead.kind === 'ready' ? patchRead.value.issue : null
  const receipts = useMemo(() => external.entries
    .filter(entry => entry.keeper === null || readers.has(entry.keeper))
    .map(receiptRow), [readers, external.entries])
  const [read, setRead] = useState<Request>(() => ({ scope: props.toolScope, sources: props.sources, limit: 50 }))
  const [history, setHistory] = useState<HistoryRead | null>(null)
  // Discard detached results before rendering. An attachment change replaces
  // just the tool reader. A switch or turn update keeps the current window.
  if (read.scope !== props.toolScope) {
    setRead({ scope: props.toolScope, sources: props.sources, limit: read.limit })
    setHistory(null)
  }
  const sources = read.sources
  const current = history?.request === read ? history : null
  const pages = current?.pages
  const pageReader = current?.reader
  const selection = useRef<TimelineFilters>({})
  const onSelection = useCallback((filters: TimelineFilters) => {
    selection.current = filters
  }, [])
  const render = useCallback((row: TimelineCall) => pageReader && html`
    <${KeeperToolCallInspector} entry=${row.entry} keeperName=${row.source.name}
      ownership=${row.source.ownership} timelineRead=${pageReader.read} />
  `, [pageReader])
  useEffect(() => {
    const ctrl = new AbortController()
    const reader = timelinePageReader(ctrl.signal)
    void readConnectorCalls(sources, read.limit, ctrl.signal, page => {
      if (ctrl.signal.aborted) return
      setHistory(previous => ({
        request: read, reader,
        pages: new Map(previous?.reader === reader ? previous.pages : undefined).set(page.name, page),
      }))
    }, undefined, () => selection.current)
    return () => ctrl.abort()
  }, [sources, read])
  const all = useMemo(() => sources.flatMap(source => {
    const page = pages?.get(source.name)
    return page ? [page] : []
  }), [sources, pages])
  const rows = useMemo<readonly TimelineRow[]>(() => [
    ...all.flatMap(page => page.rows), ...receipts,
    ...(patchRead.kind === 'ready' ? patchRead.value.rows : []),
  ], [all, receipts, patchRead])
  const issues = all.filter(page => page.failed || page.warning)
  const busy = all.length < sources.length
  const refresh = (limit: number) => {
    setHistory(null)
    setRead({ ...read, limit })
    void loadKeeperIdentityConnections('manual')
  }
  const adding = currentRoute.value.query.setup === 'add'
  const [coverageOpen, setCoverageOpen] = useState(false)
  const actions = html`
    ${canManageWorkspaceContent(authSession.value) && html`
      <button type="button" className="ct-add" aria-label="연결 추가" aria-haspopup="dialog"
        onClick=${() => navigate(connectorSetupPath(target), { replace: true })}>
        <${Plus} size=${15} aria-hidden="true" /><span>연결 추가</span>
      </button>
      ${adding && html`<${Suspense} fallback=${html`<span role="status">설정 여는 중…</span>`}>
        <${setup.Component} operators=${props.operators} onClose=${() => navigate(connectorTimelinePath(target), { replace: true })} />
      <//>`}
    `}
    <button type="button" disabled=${busy || !!external.pending || patchRead.kind === 'loading'} onClick=${() => { external.refresh(); patches.refresh(); refresh(read.limit) }} aria-label="새로고침" title="새로고침">
      <${RefreshCw} size=${14} aria-hidden="true" /><span>새로고침</span>
    </button>
    <button type="button" onClick=${props.back} aria-label="Keeper 목록" title="Keeper 목록">
      <${ArrowLeft} size=${14} aria-hidden="true" /><span>Keeper 목록</span>
    </button>
  `
  const notice = html`
    ${props.partial && html`<span className="ct-partial" role="status">${props.partial}
      <button type="button" onClick=${props.retryRoster}>목록 다시 확인</button>
    </span>`}
    ${props.sourceNotice}
    ${(sources.length > 0 || receipts.length > 0 || (patchRead.kind === 'ready' && patchRead.value.rows.length > 0))
      && html`<button className="ct-coverage-toggle" type="button" aria-expanded=${coverageOpen}
        onClick=${() => setCoverageOpen(!coverageOpen)}>조회 범위 ${coverageOpen ? '접기' : '보기'}</button>`}
    <span className="ct-coverage" data-visible=${coverageOpen || busy}>
      ${sources.length > 0 && html`
        <span role="status">도구 이력 ${all.filter(p => !p.failed).length}/${sources.length}명 ${busy ? '조회 중' : '조회'}</span>
        <span>Keeper당 최근 ${read.limit}건 기준</span>
      `}
      ${receipts.length > 0 && html`<span>수발신 ${receipts.length.toLocaleString()}건</span>`}
      ${patchRead.kind === 'ready' && patchRead.value.rows.length > 0 && html`
        <span>패치 · 케이블별 마지막 신호, 큐에 남은 사건, 전하지 않은 사건</span>`}
    </span>
    ${patchRead.kind === 'loading' && html`<span role="status">패치 조회 중…</span>`}
    ${patchIssue && html`<span role="alert" className="ct-partial">${patchIssue}
      <button type="button" onClick=${patches.refresh}>패치 다시 읽기</button>
    </span>`}
    ${external.pending && html`<span role="status">수발신 조회 중…</span>`}
    ${external.failed && html`<span role="alert" className="ct-partial">
      수발신 기록을 읽지 못했습니다.
      <button type="button" onClick=${external.requestMore}>수발신 다시 시도</button>
    </span>`}
    ${external.next && !external.failed && html`
      <button type="button" disabled=${!!external.pending} onClick=${external.requestMore}>이전 수발신 더 보기</button>
    `}
    ${!busy && all.some(page => page.full) && read.limit < 200 && html`
      <button type="button" onClick=${() => refresh(Math.min(read.limit + 50, 200))}>이전 호출 50건 더 확인</button>
    `}
    ${issues.length > 0 && html`<details>
      <summary>조회 실패 또는 일부 기록 · Keeper ${issues.length}명</summary>
      ${issues.map(page => html`<div key=${page.name}><bdi>${page.name}</bdi> · ${page.failed ? '조회 실패' : page.warning}</div>`)}
    </details>`}
  `
  return html`<${ConnectorTimeline} target=${target} preferences=${preferences} directWebhook=${direct}
    sources=${props.sources} rows=${rows} busy=${busy || !!external.pending || props.resolving || patchRead.kind === 'loading'}
    moreReceipts=${!!external.next} sourcesReady=${!props.resolving && !props.unavailable && !external.pending && !external.failed}
    incomplete=${!!props.partial || issues.length > 0 || props.unavailable || !!external.failed || !!patchIssue} notice=${notice}
    onResetTarget=${() => navigate(KEEPER_TIMELINE.path, { replace: true })}
    renderResult=${render} onSelection=${onSelection} onFilter=${pageReader?.focus}
    onKeeper=${props.onKeeper} actions=${actions} />`
}
