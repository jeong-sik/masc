/** The rack names a worker. The browser inventory names shared connections,
 * including conflicts and unavailable workers. Only their intersection is actionable. */
import { useCallback, useEffect, useRef, useState } from 'react'
import { RefreshButton } from '../../components/primitives'
import {
  apiMutate, apiRequest, authSession, canAccessMemberWorkspace, isEpochCurrent,
  subscribeObserverReconnect, subscribeObserverResync, type ApiError,
} from '../../core'
import { html } from '../../lib/html'
import { formatDateTimeKo, formatTimeHms } from '../../lib/format-time'
import {
  expectOptionalRecordArrayField,
  expectRecordElements,
  expectRequiredArrayField,
  expectRequiredStringField,
  expectWireRecord,
  expectOptionalStringArrayField,
} from '../../lib/wire-decode'
import { readLaneAddons } from './addon-address'
import { browserConnection, isRunning, modulesOf, rackOf, type BrowserConnection, type BrowserWorker, type RackModule } from './addon-rack'
import type { BrowserClientRow, BrowserClientsPayload, BrowserTabRow, WorkspaceViewProps } from './types'
import { isRecord } from '../../lib/type-guards'

const CLIENTS_PATH = '/api/v1/dashboard/browser-lane/clients'
const READ_PATH = '/api/v1/dashboard/browser-lane/read'
const UNREADABLE_TABS = '브라우저가 보낸 탭 정보를 읽을 수 없습니다.'

function decodeInventory(raw: unknown): BrowserClientsPayload {
  const rec = expectWireRecord(raw, CLIENTS_PATH)
  const clients: BrowserClientRow[] = []
  for (const row of expectRecordElements(expectRequiredArrayField(rec, 'clients', CLIENTS_PATH), 'clients', CLIENTS_PATH)) {
    const connection = browserConnection(row)
    const { browser, version } = row
    if (connection === null || clients.some(({ clientId }) => clientId === connection.clientId)
      || typeof browser !== 'string' || typeof version !== 'string') {
      throw new Error('브라우저 연결 정보를 확인할 수 없습니다.')
    }
    clients.push({ clientId: connection.clientId, space: connection.space, browser, version })
  }
  if (typeof rec.inventoryComplete !== 'boolean') throw new Error('브라우저 목록의 완전성을 확인할 수 없습니다.')
  const inventoryIssues = expectOptionalRecordArrayField(rec, 'inventoryIssues', CLIENTS_PATH)
    .map((issue) => ({
      kind: expectRequiredStringField(issue, 'kind', CLIENTS_PATH),
      instanceId: typeof issue.instanceId === 'string' ? issue.instanceId : undefined,
      instances: expectOptionalStringArrayField(issue, 'instances', CLIENTS_PATH),
      space: typeof issue.space === 'string' ? issue.space : undefined,
      message: typeof issue.message === 'string' ? issue.message : undefined,
    }))
  return { clients, inventoryComplete: rec.inventoryComplete, inventoryIssues }
}

interface TabRead {
  readonly tabs: readonly BrowserTabRow[]
  readonly complete: boolean
  readonly readAt: number
}

function decodeTabs(raw: unknown, status: number, target: BrowserConnection): TabRead {
  const rec = expectWireRecord(raw, READ_PATH)
  if (status === 202 || rec.ok === false || rec.status === 'deferred') {
    throw new Error(typeof rec.error === 'string' ? rec.error
      : typeof rec.message === 'string' ? rec.message : '브라우저가 탭 읽기를 완료하지 못했습니다.')
  }
  const data = expectWireRecord(rec.data, READ_PATH)
  const space = data.browserSpace
  if (data.clientId !== target.clientId || (target.space === null
    ? space !== undefined : !isRecord(space) || space.id !== target.space.id)) {
    throw new Error('응답의 브라우저 연결이 선택한 작업 공간과 다릅니다.')
  }
  if (rec.ok !== true || rec.status != null
    || (data.complete !== undefined && typeof data.complete !== 'boolean')) throw new Error(UNREADABLE_TABS)
  // A full read normally omits both coverage fields. Unread tabs belong
  // to the same set of IDs and cannot overlap the rows we can display.
  const complete = data.complete !== false
  const unavailable = complete && data.unavailableTabs === undefined ? []
    : expectRecordElements(expectRequiredArrayField(data, 'unavailableTabs', READ_PATH), 'unavailableTabs', READ_PATH)
  if (complete && unavailable.length > 0) throw new Error(UNREADABLE_TABS)
  const ids = new Set<number>()
  const register = (id: unknown) => {
    if (typeof id !== 'number' || !Number.isSafeInteger(id) || id < 0 || ids.has(id)) throw new Error(UNREADABLE_TABS)
    ids.add(id)
    return id
  }
  for (const row of unavailable) {
    if (typeof row.error !== 'string') throw new Error(UNREADABLE_TABS)
    register(row.id)
  }
  const tabs = expectRecordElements(expectRequiredArrayField(data, 'tabs', READ_PATH), 'tabs', READ_PATH)
    .map(({ id, title, url, active }) => {
      if (typeof title !== 'string' || typeof url !== 'string' || typeof active !== 'boolean') {
        throw new Error(UNREADABLE_TABS)
      }
      return { id: register(id), title, url, active }
    })
  return { tabs, complete, readAt: Date.now() }
}

// The host can lose the connection before dispatch. A worker can also
// refuse it after the host selected it. Only a refusal for this exact
// connection invalidates its previous tab read.
function confirmsDisconnect(error: ApiError, clientId: string): boolean {
  const body = error.body
  if (error.status !== 503 || !isRecord(body) || body.ok !== false || !isRecord(body.data)) return false
  const data = body.data
  let refusal = data
  if ('reply' in data) {
    const { answer, browserSelection } = data
    if (data.reply !== 'issue' || !isRecord(answer) || answer.status !== 'selection_error'
      || !isRecord(browserSelection) || browserSelection.clientId !== clientId || !isRecord(answer.error)) return false
    refusal = answer.error
  }
  return refusal.error === 'selected_client_disconnected' && refusal.clientId === clientId
}

type Inspect = WorkspaceViewProps['onInspect']

const OUTCOME_LABEL = { returned: '응답', refused: '거절', partial: '일부 처리', unknown: '결과 미확인' } as const

function BrowserClient({ target, client, observedAt, epoch, stale, onRead, onInspect }: {
  readonly target: BrowserConnection
  readonly observedAt: number | null
  readonly client: BrowserClientRow | undefined
  readonly onRead: () => void
  readonly epoch: number
  readonly stale: boolean
  readonly onInspect: Inspect
}) {
  const pending = useRef<AbortController | null>(null)
  const [reading, setReading] = useState(false)
  const [result, setResult] = useState<TabRead | null>(null)
  const [error, setError] = useState<string | null>(null)
  useEffect(() => () => pending.current?.abort(), [])

  const read = async () => {
    if (stale || !client || pending.current || !isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    onRead()
    const request = new AbortController()
    pending.current = request
    setReading(true)
    setError(null)
    const answer = await apiMutate<TabRead>('POST', READ_PATH, { lane: 'live', clientId: client.clientId }, {
      signal: request.signal, decode: (raw, status) => decodeTabs(raw, status, target),
    })
    if (request.signal.aborted || !isEpochCurrent(epoch)) return
    pending.current = null
    setReading(false)
    if (answer.ok) setResult(answer.value)
    else {
      if (answer.error.status === 401 || answer.error.status === 403
        || confirmsDisconnect(answer.error, client.clientId)) setResult(null)
      setError(answer.error.message)
    }
  }

  const name = target.space?.name ?? client?.browser ?? target.clientId
  const inspect = ({ tabs, complete, readAt }: TabRead) => onInspect({
    title: `Browser Tabs · ${name}`,
    subtitle: `${formatTimeHms(readAt / 1000)} · ${complete ? '열린 탭' : '확인한 탭'} ${tabs.length}개`,
    kind: 'browser_tabs',
    data: tabs,
    render: () => html`
      <div className="addon-browser-list">
        ${tabs.map((tab) => html`
          <div key=${tab.id} className="wka-card">
            <strong>${tab.active ? '● ' : ''}${tab.title || '(제목 없음)'}</strong>
            <div className="mono">${tab.url}</div>
          </div>
        `)}
      </div>
    `,
  })

  return html`
    <article className="addon-browser-list" data-client-id=${target.clientId}>
      <div className="wka-h">
        <div>
          <h3>${name}</h3>
          <div className="addon-browser-meta" title=${target.clientId}>
            ${target.space && `공간 #${target.space.id} · `}${client ? `${client.browser} ${client.version}` : '연결 미확인'}
          </div>
        </div>
        <button type="button" className="btn-primary" disabled=${reading || stale || !client} aria-busy=${reading}
          onClick=${() => void read()}>${reading ? '읽는 중…' : 'Open Tabs 읽기'}</button>
      </div>
      ${error !== null && html`<div role="alert" className="ap-error">탭 읽기 실패 · ${error}</div>`}
      ${result !== null && html`
        <div className="wka-h">
          <span role="status" className="addon-browser-meta">
            ${formatTimeHms(result.readAt / 1000)}에 읽음 · ${result.complete ? '열린 탭' : '확인한 탭'} ${result.tabs.length}개
          </span>
          ${result.tabs.length > 0 && html`<button type="button" className="btn-ghost"
            onClick=${() => inspect(result)}>탭 상세 보기</button>`}
        </div>
        ${!result.complete && html`<div role="status">일부 탭은 정보를 읽지 못했습니다.</div>`}
        ${result.tabs.length > 0 && html`
          <ul className="addon-browser-tabs">
            ${result.tabs.map((tab) => html`
              <li key=${tab.id} title=${tab.url}>${tab.active && html`<strong>활성 · </strong>`}${tab.title || tab.url}</li>
            `)}
          </ul>
        `}
      `}
      ${observedAt !== null && html`
        <div className="addon-browser-meta">
          워커 관측 ${formatDateTimeKo(observedAt)}${target.pending !== null && ` · 대기·실행 중인 명령 ${target.pending}건`}
        </div>
      `}
      ${target.lastActivities && target.lastActivities.length > 0 && html`
        <details className="addon-browser-history">
          <summary>요청자별 마지막 명령</summary>
          <ul className="addon-browser-tabs">
            ${target.lastActivities.map((activity) => html`
              <li key=${JSON.stringify(activity.actor)}>
                <strong>${activity.actor ?? '요청자 미기록'}</strong>
                <span className="mono">${activity.action}</span> · ${OUTCOME_LABEL[activity.outcome]}
              </li>
            `)}
          </ul>
        </details>
      `}
    </article>
  `
}

interface Inventory {
  readonly data: BrowserClientsPayload | null
  readonly error: ApiError | null
  /** Null while reading. A different scope needs a new inventory even before its effect starts. */
  readonly settledScope: string | null
}

/** A new observation sequence alone does not change who is connected. */
function connectionSet(modules: readonly RackModule[]): string {
  return JSON.stringify(modules.flatMap((module) => {
    const { browser } = module
    return browser?.shared && isRunning(module)
      ? [JSON.stringify([browser.instanceId, browser.incarnation, browser.connections
          ?.map((c) => [c.clientId, c.space?.id] as const)
          .sort(([left], [right]) => left.localeCompare(right))])]
      : []
  }).sort())
}

type Issue = BrowserClientsPayload['inventoryIssues'][number]

function snapshotUnavailable({ kind }: Issue): boolean {
  return kind === 'unavailable' || kind === 'unreadable' || kind === 'unready'
}

function issueText(issue: Issue): string {
  switch (issue.kind) {
    case 'unavailable': return '이 워커의 연결을 확인하지 못했습니다.'
    case 'unreadable': return '워커가 보낸 연결 정보를 읽을 수 없습니다.'
    case 'unready': return '이 워커는 아직 준비되지 않았습니다.'
    case 'ego_space_missing': return `작업 공간 ${issue.space ?? ''}이 닫혔습니다.`
    case 'ego_end_unconfirmed': return `작업 공간 ${issue.space ?? ''}이 닫혔는지 확인하지 못했습니다.`
    case 'ego_user_owned_space': return `작업 공간 ${issue.space ?? ''}은 사용자가 제어하고 있습니다.`
    case 'duplicate_client': return '여러 워커가 같은 브라우저 연결을 보고했습니다.'
    case 'duplicate_ego_space': return '여러 워커가 같은 작업 공간을 보고했습니다.'
    default: return issue.message ?? issue.kind
  }
}

export function AddonBrowserPanel({ worker, modules, epoch, visible, rackUnavailable, onRead, onInspect, onCatalog }: {
  readonly visible: boolean
  readonly rackUnavailable: boolean
  readonly onRead: () => void
  readonly worker: BrowserWorker
  readonly modules: readonly RackModule[]
  readonly epoch: number
  readonly onInspect: Inspect
  readonly onCatalog: () => void
}) {
  const [inventory, setInventory] = useState<Inventory>({ data: null, error: null, settledScope: null })
  const request = useRef<AbortController | null>(null)
  const scope = connectionSet(modules)
  const reading = visible && inventory.settledScope !== scope
  const refresh = useCallback(async () => {
    if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    request.current?.abort()
    const ctrl = new AbortController()
    request.current = ctrl
    setInventory((previous) => previous.settledScope === null ? previous : { ...previous, settledScope: null })
    const reply = await apiRequest<BrowserClientsPayload>({
      method: 'GET', path: CLIENTS_PATH, envelope: 'ok_data', decode: decodeInventory, signal: ctrl.signal,
    })
    if (ctrl.signal.aborted || !isEpochCurrent(epoch)) return
    if (reply.ok) setInventory({ data: reply.value, error: null, settledScope: scope })
    else if (reply.error.kind !== 'aborted' && reply.error.kind !== 'epoch_stale') {
      setInventory((previous) => ({ data: reply.error.retryable ? previous.data : null, error: reply.error, settledScope: scope }))
    }
  }, [epoch, scope])
  useEffect(() => {
    if (!visible) return
    void refresh()
    const reconnect = subscribeObserverReconnect(refresh)
    const resync = subscribeObserverResync(refresh)
    return () => {
      request.current?.abort()
      reconnect()
      resync()
    }
  }, [refresh, visible])

  const refreshConnections = async () => {
    const previous = request.current
    const rack = await readLaneAddons('manual')
    if (rack.kind !== 'value' || previous?.signal.aborted || previous !== request.current) return
    // A change in membership already starts a read in the effect above.
    if (connectionSet(modulesOf(rackOf(rack.data, []))) === scope) await refresh()
  }

  const { data, error } = inventory
  const issues = data?.inventoryIssues.filter((issue) =>
    issue.instanceId === worker.instanceId || issue.instances?.includes(worker.instanceId)) ?? []
  // A worker that could not answer still has its committed observation. Keep
  // its last tab read visible, never actionable. A positive disconnect drops it.
  const unread = issues.some(snapshotUnavailable)
  const clients = (worker.connections ?? []).flatMap((target) => {
    const client = data?.clients.find((candidate) => candidate.clientId === target.clientId
      && candidate.space?.id === target.space?.id)
    return client || unread ? [{ target, client }] : []
  })

  return html`
    <section className="wka-card addon-browser-list" data-testid="browser-lane-section" aria-label="브라우저 연결">
      <div className="wka-h">
        <strong>브라우저 연결</strong>
        <${RefreshButton} label="연결 새로고침" onRefresh=${refreshConnections} reading=${reading} />
      </div>
      ${error?.status === 503 ? html`
        <div className="ap-error sev-warn" data-testid="browser-lane-503" role="status">
          브라우저 연결 불가 (HTTP 503) · ${error.message}
          <button type="button" className="btn-ghost" onClick=${onCatalog}>패키지 탐색</button>
        </div>
      ` : error !== null && html`<div className="ap-error" role="alert">브라우저 연결 조회 실패 · ${error.message}</div>`}
      ${reading && clients.length === 0 && html`<div role="status">브라우저 연결 확인 중…</div>`}
      ${!reading && data !== null && error !== null && html`<div role="status">이전에 확인한 연결입니다. 새로고침 후 다시 읽어 주세요.</div>`}
      ${issues.map((issue, i) => html`
        <div key=${i} className="ap-error sev-warn">
          <span role="alert">
            ${issueText(issue)}
            ${snapshotUnavailable(issue) && ' 탭을 읽으려면 ‘연결 새로고침’을 눌러 다시 확인하세요.'}
          </span>
          ${snapshotUnavailable(issue) && issue.message && html`
            <details className="addon-browser-history">
              <summary>오류 상세</summary>
              <span>${issue.message}</span>
            </details>
          `}
        </div>
      `)}
      ${data !== null && !data.inventoryComplete && issues.length === 0 && html`
        <div className="addon-browser-meta" role="status">일부 공유 연결은 확인하지 못했습니다.</div>
      `}
      ${!reading && data !== null && clients.length === 0 && issues.length === 0 && html`
        <div role="status">${worker.connections?.length === 0
          ? '이 워커가 보고한 연결이 없습니다.'
          : '이 워커에 해당하는 공유 연결을 확인하지 못했습니다. 연결을 새로고침해 주세요.'}</div>
      `}
      ${clients.map(({ target, client }) => html`
        <${BrowserClient} key=${JSON.stringify([worker.instanceId, worker.incarnation, target.clientId, target.space?.id])}
          target=${target} client=${client} observedAt=${worker.observedAt} epoch=${epoch}
          stale=${rackUnavailable || error !== null || unread}
          onRead=${onRead} onInspect=${onInspect} />
      `)}
      ${clients.length > 0 && html`
        <div className="addon-browser-meta">탭 목록을 요청하면 서버가 활성 탭의 본문도 읽습니다.</div>
      `}
    </section>
  `
}
