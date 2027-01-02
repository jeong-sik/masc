import { Fragment, Suspense, useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { ArrowLeft, Plus, RefreshCw, Server, UserRound, X } from 'lucide-react'
import { authSession, canAccessAdmin, canManageWorkspaceContent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { connectorSetupPath, connectorTimelinePath, connectorTimelineTarget, keeperPath, type ConnectorTimelineTarget } from '../../routes/paths'
import { navigate, type ResolvedRoute } from '../../routes/router'
import { ShellPart } from '../../shell/shell-part'
import { callNames, loadCallNames } from '../runtime/model-names'
import type { TimelineAccounts } from './connector-timeline-columns'
import { readPersonalCalls, usePersonalRoster } from './connector-personal'
import { useTimelineDecisions } from './connector-decision-read'
import { decisionGaps } from './connector-decision-model'
import { useConnectorPatchActivity } from './connector-patch-activity'
import { timelinePreferenceKey, useTimelinePreferences } from './connector-timeline-preferences'
import { useConnectorChanges, type ConnectorChanges } from './connector-change-feed'
import { ConnectorFeed } from './connector-feed'
import { ConnectorTimeline } from './connector-timeline'
import { groupDecisions, receiptRow, timelineSources, type TimelineCall, type TimelinePeriod, type TimelineRow, type TimelineFilters, type TimelineSource } from './connector-timeline-model'
import { readConnectorCalls, timelinePageReader, type KeeperCalls, type TimelineReader } from './connector-timeline-read'
import { useReceiptHistory, useTimelineActivity, type ChannelSelection } from './connector-activity-read'
import { earlierCalls, readCallRange, type EarlierCalls } from './connector-earlier-calls'
import { useUnreadReceipts, type ListReach } from './connector-stretch-read'
import { canShow, type Unread } from './connector-timeline-unread'
import { isActivityId } from './external-activity'
import { canAccessKeeperPrivateContent, isOperatorKeeper, isSignedInAccountMember, keeperOwnershipKey, type SignedInAccountSession } from './keeper-access'
import { identityConnectionsFailure, loadKeeperIdentityConnections, readKeeperIdentityConnections } from './keeper-identity-connections'
import { nextAccount } from './keeper-model-words'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import type { KeeperListing } from './keeper-roster-read'
import { KEEPER_TOOL_CALL_LIMIT as HISTORY_MAX, readKeeperToolCalls } from './keeper-tool-calls-read'
import type { KeeperRosterItem } from './types'
import { ConnectorOAuthSummary } from '../settings/connector-oauth-summary'

const setup = createPreloadableLazy(() => import('./connector-setup').then(m => m.ConnectorSetup))

export interface KeeperConnectorTimelineProps {
  /** The address the Keepers screen is drawn for. */
  readonly route: ResolvedRoute
  readonly roster: readonly KeeperRosterItem[]
  readonly coverage?: Pick<KeeperListing, 'total' | 'truncated'> & Partial<Pick<KeeperListing, 'observerInstance'>>
  readonly loading: boolean
  readonly error?: string
  readonly retryRoster: () => void
  readonly back: () => void
  readonly onKeeper: (name: string) => void
}

interface ConnectedProps {
  readonly route: ResolvedRoute
  readonly personal?: boolean
  readonly accountLabel: string
  readonly accounts: TimelineAccounts
  readonly changes?: ConnectorChanges
  readonly preferenceKey: string | null
  readonly toolScope: string
  readonly readers: readonly string[]
  /** Who the readers are and whom they belong to. Another value retires the rows read for the earlier ones. */
  readonly owners: string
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
  if (!isSignedInAccountMember(session)) return null
  if (props.route.query.scope === 'personal' || !canAccessAdmin(session)) {
    return html`<${PersonalTimeline} key=${JSON.stringify([sessionEpoch.value, timelinePreferenceKey(session)])}
      route=${props.route} session=${session} back=${props.back} />`
  }
  return html`<${OperatorTimeline} key=${JSON.stringify([sessionEpoch.value, timelinePreferenceKey(session)])}
    ...${props} session=${session} />`
}

// The workspace observer and session own the live requests. The child can
// still retire private decisions and cached tool pages by `owners`.
function OperatorTimeline(props: KeeperConnectorTimelineProps & { session: SignedInAccountSession }) {
  const { session } = props
  const read = readKeeperIdentityConnections()
  const failed = identityConnectionsFailure(read)
  const readers = props.roster.filter(k => !k.declaration && canAccessKeeperPrivateContent(k.ownership, session))
  const operators = readers.filter(k => isOperatorKeeper(k.ownership)).map(k => k.name)
  const known = read.kind === 'value' && !props.error && (!failed || failed.retryable)
    ? timelineSources(readers, read.data.byKeeper, session) : []
  const sources = failed ? [] : known
  const pending = !props.error && read.kind !== 'value' && (read.kind === 'loading' || failed?.retryable)
  const changes = useConnectorChanges(known, false, {
    observerInstance: props.coverage?.observerInstance,
    pendingOperators: pending ? new Set(operators) : undefined,
    stale: read.kind === 'value' && (!!failed || read.stale),
  })
  // The initial roster establishes the observer and its ownership scope.
  // Do not start an unscoped read that will be thrown away on its arrival.
  if (props.loading && !props.error && !props.roster.length) {
    return html`<div className="kp-empty" role="status">
      Keeper 목록을 확인하고 있습니다…
      <button type="button" className="btn-ghost" onClick=${props.back}>Keeper 목록</button>
    </div>`
  }
  const unavailable = !!props.error || !!failed
  const resolving = !unavailable && (props.loading || (readers.length > 0 && read.kind !== 'value'))
  const sourceNotice = unavailable ? html`<span className="ct-connection-issue">
    <span role="alert">${props.error ?? 'Keeper의 서비스 연결 정보를 읽지 못했습니다.'}</span>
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
  const names = callNames.value
  const nextAccounts = new Map(readers.flatMap((keeper) => {
    const account = nextAccount(names, keeper)
    return account ? [[keeper.name, account] as const] : []
  }))
  const accounts: TimelineAccounts = {
    ownership: new Map(readers.map(k => [k.name, k.ownership])),
    mine: session.displayName, operators: new Set(operators), nextAccounts,
    personal: new Map(readers.filter(k => k.ownership?.kind === 'person').map(k => [k.name, k.name])),
  }
  return html`<${ConnectedTimeline} owners=${JSON.stringify(owners)} route=${props.route} changes=${changes} preferenceKey=${preferenceKey} toolScope=${JSON.stringify(scope)}
    accountLabel=${session.displayName} operators=${operators} accounts=${accounts}
    readers=${readers.map(k => k.name)} sourceNotice=${sourceNotice} unavailable=${unavailable} resolving=${resolving}
    sources=${sources} partial=${partial} onKeeper=${props.onKeeper} back=${props.back} retryRoster=${props.retryRoster} />`
}

function PersonalTimeline({ route, session, back }: { route: ResolvedRoute; session: SignedInAccountSession; back: () => void }) {
  const { read, retry } = usePersonalRoster(session.accountId)
  const key = timelinePreferenceKey(session)
  if (read === 'loading') return html`<div className="kp-empty" role="status">개인 Keeper 확인 중…</div>`
  if (read === 'failed') return html`<div className="kp-empty">
    <span role="alert">개인 Keeper 목록을 읽지 못했습니다.</span> <button type="button" onClick=${retry}>다시 불러오기</button>
    <button type="button" onClick=${back}>Keeper 목록</button>
  </div>`
  const owners = [...read.names.entries()].sort()
  const scope = read.sources.map(s => [s.name, s.connections.map(c => [c.providerId, c.providerLabel])])
  const notice = read.connectionFailure ? html`<span className="ct-connection-issue"><span role="alert">개인 서비스 연결을 읽지 못했습니다.</span>
    <button type="button" onClick=${retry}>연결 다시 확인</button></span>` : null
  return html`<${ConnectedTimeline} owners=${JSON.stringify(owners)} route=${route} personal=${true}
    accountLabel=${session.displayName} preferenceKey=${key && key + '.personal'} toolScope=${JSON.stringify(scope)}
    accounts=${{ mine: session.displayName, operators: new Set(), personal: read.names, nextAccounts: new Map(),
      ownership: new Map([...read.names.keys()].map(name => [name, { kind: 'person', ownerAccountId: session.accountId }])) }}
    operators=${[]} readers=${[...read.names.keys()]} sourceNotice=${notice} unavailable=${read.connectionFailure}
    resolving=${false} sources=${read.sources} back=${back} retryRoster=${retry}
    onKeeper=${(name: string) => {
      const id = read.names.get(name)
      if (id) navigate(keeperPath(id, 'chat') + '?scope=personal')
    }} />`
}

interface Request {
  readonly scope: string
  readonly sources: readonly TimelineSource[]
  readonly limit: number
  // A summary period is read from the server, not filtered from the newest rows.
  readonly period?: TimelinePeriod
}

interface HistoryRead {
  readonly request: Request
  readonly pages: ReadonlyMap<string, KeeperCalls>
  readonly reader: TimelineReader
}

interface EarlierRead {
  readonly of: HistoryRead['pages']
  readonly ending?: number
  readonly calls: ReadonlyMap<string, EarlierCalls>
}

const noCalls: EarlierRead['calls'] = new Map()

/** The records with nothing picked, where a link to some of them is left. */
const RECORDS: ConnectorTimelineTarget = { kind: 'records' }

function timelineBody(props: ConnectedProps, target: ConnectorTimelineTarget | undefined) {
  const personal = props.personal === true
  const malformed = (what: string) => html`<div className="kp-empty"><span role="alert">${what} 링크가 올바르지 않습니다.</span>
    <a href=${'#' + connectorTimelinePath(RECORDS, personal)}>내 타임라인으로</a>
  </div>`
  switch (target?.kind) {
    case undefined:
      return html`<${ConnectorFeed} personal=${personal} keepers=${personal ? props.readers : null}
        connected=${props.sources.map(source => source.name)} seenKey=${props.preferenceKey && props.preferenceKey + '.seen'}
        nameOf=${(name: string) => props.accounts.personal.get(name) ?? name} onKeeper=${props.onKeeper}
        notice=${(props.partial || props.unavailable) && html`
          ${props.partial && html`<span role="status">${props.partial}
            <button type="button" onClick=${props.retryRoster}>목록 다시 확인</button></span>`}
          ${props.unavailable && props.sourceNotice}`}
        controls=${html`<${ScopeSwitch} personal=${personal} accountLabel=${props.accountLabel} />
          <${AddConnection} personal=${personal} />
          <button type="button" className="btn-ghost btn-compact" onClick=${props.back}><${ArrowLeft} size=${14} aria-hidden="true" />Keeper 목록</button>`} />`
    case 'services':
      // An account of one's own keeps its services on its Keeper's page.
      return personal ? malformed('서비스') : html`<${ConnectorOAuthSummary} key=${target.keeper ?? ''}
        keeperNames=${props.readers} canAdmin=${canAccessAdmin(authSession.value)}
        canManage=${canManageWorkspaceContent(authSession.value)} preferred=${target.keeper} />`
    case 'receipt':
      return isActivityId(target.id) ? html`<${ReceiptHistory} ...${props} key=${target.id} target=${target} />` : malformed('수발신 기록')
    case 'turn':
      if (!target.turnRef || !Number.isFinite(target.from) || !Number.isFinite(target.until)
        || target.from < 0 || target.from >= target.until) return malformed('턴 기록')
      if (personal && !props.readers.includes(target.keeper)) return html`<div className="kp-empty">
        <span role="alert">현재 계정에서 이 Keeper의 턴을 확인할 수 없습니다.</span>
        <a href=${'#' + connectorTimelinePath(RECORDS, personal)}>내 타임라인으로</a>
      </div>`
      return html`<${TimelineFeed} key=${JSON.stringify(target)} ...${props} requested=${target} />`
    default:
      return html`<${TimelineFeed} ...${props} requested=${target} />`
  }
}

function ConnectedTimeline(props: ConnectedProps) {
  const { query } = props.route
  const target = connectorTimelineTarget(query)
  const closeSetup = () => navigate(connectorTimelinePath(target, props.personal), { replace: true })
  const body = timelineBody(props, target)
  // Setup can be opened from the command palette on a personal or
  // unavailable link. Never replay its activity id in a wider scope.
  return html`
    <nav className="cf-tabs" aria-label="커넥터 타임라인 보기">
      <a href=${'#' + connectorTimelinePath(undefined, props.personal)} aria-current=${target ? undefined : 'page'}>피드</a>
      <a href=${'#' + connectorTimelinePath(RECORDS, props.personal)} aria-current=${target && target.kind !== 'services' ? 'page' : undefined}>기록</a>
      ${!props.personal && html`
        <a href=${'#' + connectorTimelinePath({ kind: 'services' })} aria-current=${target?.kind === 'services' ? 'page' : undefined}>서비스</a>
      `}
    </nav>
    ${/* The services are no private rows: the list offers the readers there are, and an opened account outlives a new Keeper. */
      target?.kind === 'services' ? body : html`<${Fragment} key=${props.owners}>${body}<//>`}
    ${query.setup === 'add' && canManageWorkspaceContent(authSession.value) && html`
      <${ShellPart} key=${'setup ' + props.owners} name="연결 추가" onFail=${closeSetup}>
        <${Suspense} fallback=${html`<span role="status">설정 여는 중…</span>`}>
          <${setup.Component} operators=${props.operators} onClose=${closeSetup} />
        <//>
      <//>
    `}
  `
}

type ReceiptTarget = Extract<ConnectorTimelineTarget, { kind: 'receipt' }>

// A linked receipt already identifies the source. Do not request tool
// results, approvals or patch activity just to reach an older delivery.
function ReceiptHistory({ target, personal = false, accounts, readers, onKeeper, partial,
  retryRoster }: ConnectedProps & { target: ReceiptTarget }) {
  const history = useReceiptHistory(target.id, personal)
  const rows = useMemo(() => history.entries
    .filter(entry => entry.keeper === null ? !personal : readers.includes(entry.keeper))
    .map(receiptRow), [history.entries, personal, readers])
  const found = rows[0]?.receipt.id === target.id
  const retry = () => {
    if (history.failed) history.requestMore()
    else {
      retryRoster()
      history.refresh()
    }
  }
  const actions = html`
    <a className="ct-return" href=${'#' + connectorTimelinePath(RECORDS, personal)}>
      <${ArrowLeft} size=${15} aria-hidden="true" />내 타임라인으로
    </a>
    <${AddConnection} personal=${personal} target=${target} />
  `
  const notice = html`
    ${partial && html`<span className="ct-partial" role="status">${partial}
      <button type="button" onClick=${retryRoster}>목록 다시 확인</button>
    </span>`}
    ${found && html`<span>선택한 기록부터 같은 연결의 이력을 수발신 시각 기준으로 보여줍니다.</span>`}
    ${history.pending ? html`<span role="status">수발신 조회 중…</span>`
      : history.failed || !found ? html`<span className="ct-partial">
        <span role="alert">${found ? '이전 수발신을 읽지 못했습니다.' : '현재 계정에서 선택한 수발신 기록을 확인할 수 없습니다.'}</span>
        <button type="button" onClick=${retry}>다시 확인</button>
      </span>`
      : history.next && html`<button type="button" onClick=${history.requestMore}>이전 수발신 더 보기</button>`}
  `
  return html`<${ConnectorTimeline} accounts=${accounts} personal=${personal} target=${target}
    sources=${[]} rows=${found ? rows : []} busy=${!!history.pending} moreReceipts=${!!history.next}
    notice=${notice} actions=${actions} onKeeper=${onKeeper} renderResult=${() => null} />`
}

function AddConnection({ personal, target }: { personal: boolean; target?: ConnectorTimelineTarget }) {
  if (personal || !canManageWorkspaceContent(authSession.value)) return null
  return html`<button type="button" className="ct-add" aria-label="연결 추가" aria-haspopup="dialog"
    onClick=${() => navigate(connectorSetupPath(target), { replace: true })}>
    <${Plus} size=${15} aria-hidden="true" /><span>연결 추가</span>
  </button>`
}

function ScopeSwitch({ personal, accountLabel, target }: {
  readonly personal: boolean
  readonly accountLabel: string
  readonly target?: ConnectorTimelineTarget
}) {
  return html`<div className="ct-scope-switch" role="group" aria-label="조회 계정">
    ${canAccessAdmin(authSession.value) && html`<button type="button" aria-pressed=${!personal}
      onClick=${() => personal && navigate(connectorTimelinePath(target))}><${Server} size=${14} aria-hidden="true" />서버 전체</button>`}
    <button type="button" aria-pressed=${personal} title=${accountLabel}
      onClick=${() => !personal && navigate(connectorTimelinePath(target, true))}><${UserRound} size=${14} aria-hidden="true" />내 계정</button>
  </div>`
}

// The records: every call, message, webhook, signal and decision, one by one.
function TimelineFeed(props: ConnectedProps & { requested: ConnectorTimelineTarget }) {
  const personal = props.personal === true
  const summaries = personal && !canAccessAdmin(authSession.value)
  const { requested } = props
  // Settings links only narrow the personal feed. Never use a URL to
  // expand the owned roster or choose a tool, patch, or operator reader.
  const target = requested.kind !== 'records' && (!personal || requested.kind === 'task' || requested.kind === 'webhook'
    || (requested.kind === 'turn' && props.readers.includes(requested.keeper))
    || (requested.kind === 'service' && (!requested.keeper || props.readers.includes(requested.keeper))))
    ? requested : undefined
  const [readers] = useState(() => new Set(props.readers))
  const preferences = useTimelinePreferences(props.preferenceKey)
  const direct = target?.kind === 'webhook' || (target?.kind === 'service' && target.service === 'webhook')
  const [channelSelection, setChannelSelection] = useState<ChannelSelection>('none')
  const visibility = direct ? 'all' : preferences.view.webhooks
  const external = useTimelineActivity(visibility, personal, channelSelection)
  // Only the folded list counts what it has not read. It says how far back.
  const [reach, setReach] = useState<ListReach>()
  const receiptRead = useUnreadReceipts(external.head, external.entries, visibility, personal, reach)
  const slackMentionChecks = useMemo(() => personal ? undefined
    : external.slackMentionChecks?.filter(check => props.accounts.operators.has(check.keeper)),
  [personal, external.slackMentionChecks, props.accounts.operators])
  const patches = useConnectorPatchActivity(!personal)
  const [rejections, setRejections] = useState(!target && preferences.view.filters?.outcome === 'rejected')
  const decisions = useTimelineDecisions(readers, personal, rejections ? 'reject' : 'all', target?.kind === 'task')
  const changes = props.changes
  const patchRead = patches.read
  const patchIssue = patchRead.kind === 'failed' ? '패치 기록을 읽지 못했습니다.'
    : patchRead.kind === 'ready' ? patchRead.value.issue : null
  const readable = useCallback(({ keeper }: { readonly keeper: string | null }) =>
    keeper === null ? !personal : readers.has(keeper), [readers, personal])
  const receipts = useMemo(() => receiptRead.entries.filter(readable).map(receiptRow), [readable, receiptRead.entries])
  const [read, setRead] = useState<Request>(() => ({
    scope: props.toolScope, sources: props.sources, limit: 50,
    period: target?.kind === 'turn' ? target : undefined,
  }))
  const [history, setHistory] = useState<HistoryRead | null>(null)
  // Discard detached results before rendering. An attachment change replaces
  // just the tool reader. A switch or turn update keeps the current window.
  if (read.scope !== props.toolScope) {
    setRead({ scope: props.toolScope, sources: props.sources, limit: read.limit, period: read.period })
    setHistory(null)
  }
  const sources = useMemo(() => {
    const period = read.period
    return period?.kind ? read.sources.filter(source => source.name === period.keeper) : read.sources
  }, [read.sources, read.period])
  const current = history?.request === read ? history : null
  const pages = current?.pages
  const pageReader = current?.reader
  const selection = useRef<TimelineFilters>({})
  const onSelection = useCallback((filters: TimelineFilters, channels: ChannelSelection) => {
    selection.current = filters
    setRejections(filters.outcome === 'rejected')
    setChannelSelection(channels)
    setRead(current => current.period === filters.period ? current : { ...current, period: filters.period })
  }, [])
  const render = useCallback((row: TimelineCall) => pageReader && html`
    <${KeeperToolCallInspector} entry=${row.entry} keeperName=${row.source.name}
      ownership=${row.source.ownership} timelineRead=${pageReader.read} />
  `, [pageReader])
  useEffect(() => {
    const ctrl = new AbortController()
    const reader = timelinePageReader(ctrl.signal)
    const period = read.period
    const readCalls = period
      ? (name: string, limit: number, signal?: AbortSignal) => readKeeperToolCalls(name, limit, signal, period)
      : undefined
    void readConnectorCalls(sources, read.limit, ctrl.signal, page => {
      if (ctrl.signal.aborted) return
      setHistory(previous => ({
        request: read, reader,
        pages: new Map(previous?.reader === reader ? previous.pages : undefined).set(page.name, page),
      }))
    }, readCalls, () => selection.current, summaries
      ? (source: TimelineSource, limit: number, signal: AbortSignal) => readPersonalCalls(source, limit, signal, period)
      : undefined)
    return () => ctrl.abort()
  }, [sources, read, summaries])
  const all = useMemo(() => sources.flatMap(source => {
    const page = pages?.get(source.name)
    return page ? [page] : []
  }), [sources, pages])
  const busy = all.length < sources.length
  // The newest page of a Keeper is read in any layout. Older calls are read for
  // the folded list alone, once the receipts have settled how far back it goes.
  const complete = !busy && !read.period ? pages : undefined
  const [earlierRead, setEarlierRead] = useState<EarlierRead | null>(null)
  const ending = reach?.until
  const earlier = reach && earlierRead && earlierRead.of === complete && earlierRead.ending === ending ? earlierRead.calls : noCalls
  const extender = useRef<ReturnType<typeof earlierCalls> | null>(null)
  useEffect(() => {
    if (!complete) return
    const ctrl = new AbortController()
    extender.current = earlierCalls(ctrl.signal, sources, complete, readCallRange(summaries), calls => {
      setEarlierRead(old => ({ of: complete, ending,
        calls: new Map(old?.of === complete && old.ending === ending ? old.calls : undefined).set(calls.name, calls) }))
    }, { ending, tellsStart: !summaries })
    return () => { ctrl.abort(); extender.current = null }
  }, [complete, sources, summaries, ending])
  const settledReach = receiptRead.settled ? reach : undefined
  useEffect(() => {
    const filters = settledReach?.filters
    extender.current?.want(settledReach?.from ?? Infinity, source => !!filters && canShow('tool', filters)
      && (!filters.keepers?.length || filters.keepers.includes(source.name))
      && (!filters.services?.length || source.connections.some(c => filters.services!.includes(c.providerId))))
  }, [complete, sources, summaries, settledReach])
  // The server keeps few decisions beside calls and receipts, so their pages
  // are read on until they reach as far back as the list does.
  const { page: settled, pending: settling, older: olderDecisions } = decisions.history
  const moreDecisions = !!settledReach && canShow('decision', settledReach.filters) && !settling && !!settled?.next && !settled.issue
    && (settled.reached ?? Infinity) > (settledReach.from ?? Infinity)
  useEffect(() => { if (moreDecisions) olderDecisions.current() }, [moreDecisions, settled, olderDecisions])
  const unread = useMemo<Unread>(() => {
    const gaps = decisionGaps(decisions.pages, new Set(sources.flatMap(source => source.connections.map(c => c.providerId))))
    // Whose calls are missing is not known until the connections are.
    if (props.resolving || props.unavailable) gaps.push({ kind: 'tool', until: Infinity })
    // The log begins at one moment for everyone. Until an answer says when, or
    // covers all the list shows, it is only known to hold the oldest call read.
    const newest = [...pages?.values() ?? []]
    const keptFrom = Math.max(...[...newest, ...earlier.values()].map(calls => calls.keptFrom ?? -Infinity))
    const heldFrom = Math.min(...newest.map(page => page.from ?? Infinity), ...Array.from(earlier.values(), calls => calls.answeredFrom ?? Infinity))
    const startUnknown = complete && !summaries && keptFrom === -Infinity && heldFrom > (reach?.from ?? -Infinity)
    const logFrom = startUnknown ? heldFrom : keptFrom
    for (const { name, connections } of sources) {
      const page = pages?.get(name)
      const before = earlier.get(name)
      const services = new Set(connections.map(c => c.providerId))
      const until = !page || page.failed ? Infinity
        : page.lost ? before?.answeredFrom ?? Infinity
          : page.full ? before?.from ?? page.from ?? Infinity : logFrom
      if (until > -Infinity) gaps.push({ kind: 'tool', until, keeper: name, services })
      for (const { from, until: end } of before?.lost ?? []) gaps.push({ kind: 'tool', from, until: end, keeper: name, services })
    }
    const ends = newest.flatMap(page => page.from ?? [])
    if (Number.isFinite(receiptRead.unread.readFrom)) ends.push(receiptRead.unread.readFrom)
    return { receipts: { ...receiptRead.unread, counts: receiptRead.unread.counts.filter(readable) }, gaps,
      newestEnd: ends.length ? Math.max(...ends) : undefined }
  }, [decisions.pages, props.resolving, props.unavailable, sources, pages, complete, summaries, reach?.from, earlier, receiptRead.unread, readable])
  const decisionRows = useMemo(() => groupDecisions(decisions.rows, sources), [decisions.rows, sources])
  const rows = useMemo<readonly TimelineRow[]>(() => [
    ...all.flatMap(page => page.rows), ...[...earlier.values()].flatMap(calls => calls.rows), ...receipts, ...decisionRows, ...(changes?.rows ?? []),
    ...(patchRead.kind === 'ready' ? patchRead.value.rows : patchRead.kind === 'loading' ? patchRead.previous?.rows ?? [] : []),
  ], [all, earlier, receipts, patchRead, decisionRows, changes?.rows])
  const issues = all.flatMap(({ name, failed, lost, warning }) => {
    const before = earlier.get(name)
    // The period the list shows was read for itself when the whole log lost calls.
    const issue = failed || before?.failed ? '조회 실패' : lost && before ? before.warning : warning ?? before?.warning
    return issue ? [{ name, issue }] : []
  })
  const failureLookup = read.period?.kind === 'failures' || read.period?.kind === 'failure-turn'
  const partialCalls = issues.length > 0 || sources.length === 0 || all.some(page => page.full)
  const clockReversed = all.some(page => page.clockReversed)
  const refresh = (limit: number) => {
    setHistory(null)
    setRead({ ...read, limit })
    if (personal) props.retryRoster()
    else {
      void loadKeeperIdentityConnections('manual')
      void loadCallNames('manual')
    }
  }
  const [coverageOpen, setCoverageOpen] = useState(false)
  const actions = html`
    <${AddConnection} personal=${personal} target=${target ?? RECORDS} />
    <button type="button" disabled=${busy || !!external.pending || patchRead.kind === 'loading'} onClick=${() => { external.refresh(); patches.refresh(); decisions.refresh(); refresh(read.limit) }} aria-label="새로고침" title="새로고침">
      <${RefreshCw} size=${14} aria-hidden="true" /><span>새로고침</span>
    </button>
    <button type="button" onClick=${props.back} aria-label="Keeper 목록" title="Keeper 목록">
      <${ArrowLeft} size=${14} aria-hidden="true" /><span>Keeper 목록</span>
    </button>
  `
  // A Task is the same one in both lists. Any other link may name what only this list has.
  const scopeSwitch = html`<${ScopeSwitch} personal=${personal} accountLabel=${props.accountLabel}
    target=${target?.kind === 'task' ? target : RECORDS} />`
  const notice = html`
    ${decisions.feedback && html`<span className="ct-feedback" data-tone=${decisions.feedback.ok ? 'ok' : 'warn'}>
      <span role=${decisions.feedback.ok ? 'status' : 'alert'}>${decisions.feedback.message}</span>
      <button type="button" onClick=${decisions.dismiss} aria-label="처리 알림 닫기"><${X} size=${14} /></button>
    </span>`}
    ${decisions.reads.map(read => read.page?.issue && html`<span key=${read.label} className="ct-partial">
      <span role="alert">${read.label} · ${read.page.issue}</span>
      <button type="button" disabled=${read.pending} onClick=${() => read.retry.current()}>${read.label} 다시 확인</button>
    </span>`)}
    ${props.partial && html`<span className="ct-partial" role="status">${props.partial}
      <button type="button" onClick=${props.retryRoster}>목록 다시 확인</button>
    </span>`}
    ${props.sourceNotice}
    ${changes && changes.feeds.length > 0 && html`<span className="ct-change-summary">
      MCP 알림 · 수신 중 ${changes.live}개
      ${changes.opening && ' · 승인 확인 중'}
      ${changes.feeds.some(feed => feed.ending) && ' · 종료된 구독 있음'}
      · 이 화면에 ${changes.rows.length.toLocaleString()}건
    </span>`}
    ${(decisions.rows.length > 0 || sources.length > 0 || receipts.length > 0 || (patchRead.kind === 'ready' && patchRead.value.rows.length > 0))
      && html`<button className="ct-coverage-toggle" type="button" aria-expanded=${coverageOpen}
        onClick=${() => setCoverageOpen(!coverageOpen)}>조회 범위 ${coverageOpen ? '접기' : '보기'}</button>`}
    <span className="ct-coverage" data-visible=${coverageOpen || busy}>
      <span>${personal ? props.accountLabel + ' · 개인 Keeper' : '운영 Keeper와 개인 Keeper · 공용 기록'}</span>
      ${summaries && html`<span>개인 도구 호출은 요약으로 표시됩니다.</span>`}
      ${decisions.reads.map(read => read.page?.coverage && !(rejections && read === decisions.gate)
        && html`<span key=${read.label}>${read.page.coverage}</span>`)}
      ${sources.length > 0 && html`
        <span role="status">도구 이력 ${all.filter(p => !p.failed).length}/${sources.length}명 ${busy ? '조회 중' : '조회'}</span>
        <span>${read.period?.kind === 'failures' ? '기간 내 커넥터 실패 ' : read.period?.kind ? '이 턴에서 ' : read.period ? '기간 안에서 ' : ''}Keeper당 최근 ${read.limit}건 기준</span>
      `}
      ${receipts.length > 0 && html`<span>수발신 ${receipts.length.toLocaleString()}건</span>`}
      ${patchRead.kind === 'ready' && patchRead.value.rows.length > 0 && html`
        <span>패치 · 케이블별 마지막 신호, 대기열에 남은 사건, 전하지 않은 사건</span>`}
    </span>
    ${patchRead.kind === 'loading' && html`<span role="status">패치 조회 중…</span>`}
    ${patchIssue && html`<span className="ct-partial"><span role="alert">${patchIssue}</span>
      <button type="button" onClick=${patches.refresh}>패치 다시 불러오기</button>
    </span>`}
    ${external.pending && html`<span role="status">수발신 조회 중…</span>`}
    ${external.failed && html`<span className="ct-partial">
      <span role="alert">수발신 기록을 읽지 못했습니다.</span>
      <button type="button" onClick=${external.requestMore}>수발신 다시 시도</button>
    </span>`}
    ${receiptRead.refused && html`<span className="ct-partial">
      <span role="alert">읽지 않은 수발신의 건수를 세지 못했습니다.</span>
      <button type="button" onClick=${receiptRead.retry}>다시 세기</button>
    </span>`}
    ${external.next && !external.failed && html`
      <button type="button" disabled=${!!external.pending} onClick=${external.requestMore}>이전 수발신 더 보기</button>
    `}
    ${decisions.history.page?.next && html`
      <button type="button" disabled=${decisions.history.pending}
        onClick=${() => decisions.history.older.current()}>이전 도구 결정 더 보기</button>
    `}
    ${clockReversed && html`<span className="ct-partial" role="status">
      턴이 시작보다 이른 시각에 끝나 일부 호출이 빠졌을 수 있습니다.
    </span>`}
    ${failureLookup && !busy && all.some(page => page.full) && read.limit < HISTORY_MAX && html`
      <span role="status" className="ct-partial">일부 조회 · 최근 ${read.limit}건만 불러왔습니다.</span>`}
    ${!busy && all.some(page => page.full) && read.limit < HISTORY_MAX && html`
      <button type="button" onClick=${() => refresh(Math.min(read.limit + 50, HISTORY_MAX))}>이전 호출 50건 더 확인</button>
    `}
    ${!busy && read.period && read.limit >= HISTORY_MAX && all.some(page => page.full) && html`
      <span role="status">이 기간은 Keeper당 ${HISTORY_MAX}건이 넘어 최근 ${HISTORY_MAX}건만 보입니다.</span>
    `}
    ${issues.length > 0 && html`<details>
      <summary>조회 실패 또는 일부 기록 · Keeper ${issues.length}명</summary>
      ${issues.map(({ name, issue }) => html`<div key=${name}><bdi>${name}</bdi> · ${issue}</div>`)}
    </details>`}
  `
  return html`<${ConnectorTimeline} accounts=${props.accounts} personal=${personal} summaries=${summaries} scopeSwitch=${scopeSwitch} changes=${changes} decisions=${decisions} target=${target} preferences=${preferences} directWebhook=${direct}
    sources=${props.sources} rows=${rows} unread=${unread} onReach=${setReach} busy=${busy || decisions.pending || !!external.pending || props.resolving || patchRead.kind === 'loading'}
    slackMentionChecks=${slackMentionChecks} refreshReceipts=${external.pending ? undefined : external.refresh}
    moreReceipts=${!!external.next} sourcesReady=${!props.resolving && !props.unavailable && !external.pending && !external.failed}
    incomplete=${!!props.partial || clockReversed || props.unavailable || (failureLookup ? partialCalls
      : decisions.incomplete || issues.length > 0 || !!external.failed || receiptRead.refused || !!patchIssue)} notice=${notice}
    onResetTarget=${() => navigate(connectorTimelinePath(RECORDS, personal), { replace: true })}
    renderResult=${render} onSelection=${onSelection} onFilter=${pageReader?.focus}
    onKeeper=${props.onKeeper} actions=${actions} />`
}
